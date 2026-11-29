#!/bin/bash
# Measure VRAM and decode throughput across N_CPU_MOE / CTX.
#
# Why this exists: docs/hardware.md says a 16 GB card "does not fit" and
# recommends -ngl 99 for a 32 GB card, but gives no --n-cpu-moe value. On an
# RTX 5070 Ti the Q4_K_M weights are 21.66 GiB, so full offload dies with
# "cudaMalloc failed: out of memory". This script finds the real boundary.
#
#   ./scripts/sweep-vram.sh                      # defaults below
#   GIGACHAT_IMAGE=localhost/gigachat4-llamacpp:latest ./scripts/sweep-vram.sh
#
# Harness notes (both bugs found the hard way on rootless Podman 5.8.7):
#   - `podman ps --format '{{.Names}}'` truncates names -> use `podman container exists`
#   - reusing a name right after `podman rm -f` can hand back an empty bind mount,
#     so every case gets a fresh name plus a settle delay.
set -uo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"
load_env

MODEL_DIR="${MODEL_DIR:-$HOME/workspace/models/gigachat4}"
# The env file may carry an absolute MODEL_FILE; inside the mount we need the
# path relative to MODEL_DIR, or a filename relative to /models.
if [[ "${MODEL_FILE:-}" == "$MODEL_DIR"/* ]]; then
  MODEL_FILE="${MODEL_FILE#"$MODEL_DIR"/}"
fi
MODEL_FILE="${MODEL_FILE:-GigaChat4-37B-A4B-Q4_K_M/GigaChat4-37B-A4B-Q4_K_M.gguf}"
IMG="${GIGACHAT_IMAGE:-localhost/gigachat4-llamacpp:latest}"
CTX_LIST="${CTX_LIST:-16384}"
MOE_LIST="${MOE_LIST:-24 20 16 12 8}"

if ! command -v nvidia-smi >/dev/null 2>&1; then
  die "nvidia-smi not found - this sweep needs a GPU on the host"
fi

n=0
run_case() {
  local moe="$1" ctx="$2"
  n=$((n+1))
  local name="gc-sweep-${n}-$$"
  local port=$((8500 + n))

  podman run -d --name "$name" \
    --device nvidia.com/gpu=all --security-opt label=disable \
    -v "$MODEL_DIR:/models:ro" -p "127.0.0.1:${port}:8080" \
    -e MODEL_DIR=/models -e MODEL_FILE="$MODEL_FILE" -e MODEL_ALIAS=gigachat4 \
    -e HOST=0.0.0.0 -e PORT=8080 -e CTX="$ctx" -e NP=1 -e NGL=99 -e N_CPU_MOE="$moe" \
    -e KV_CACHE_TYPE=q8_0 -e FLASH_ATTN=on -e SPEC_TYPE=draft-mtp -e SPEC_DRAFT_N_MAX=3 \
    "$IMG" >/dev/null 2>&1

  local ok=0
  for _ in $(seq 1 120); do
    curl -sf "http://127.0.0.1:${port}/health" >/dev/null 2>&1 && { ok=1; break; }
    podman container exists "$name" || break
    sleep 2
  done

  if [ "$ok" -eq 1 ]; then
    local vram free tps
    vram=$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits)
    free=$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits)
    tps=$(curl -sf "http://127.0.0.1:${port}/v1/chat/completions" \
      -H 'Content-Type: application/json' \
      -d '{"model":"gigachat4","messages":[{"role":"user","content":"Write a 120-word paragraph about the history of the MoE architecture."}],"max_tokens":160,"temperature":0.3}' \
      | jq -r '.timings.predicted_per_second // "n/a"')
    printf 'N_CPU_MOE=%-3s CTX=%-7s OK    VRAM=%sMiB free=%sMiB decode=%s tok/s\n' \
      "$moe" "$ctx" "$vram" "$free" "$tps"
  else
    printf 'N_CPU_MOE=%-3s CTX=%-7s FAIL  ' "$moe" "$ctx"
    podman logs --tail 15 "$name" 2>&1 \
      | grep -iE 'out of memory|unable to allocate|model not found' | head -1
    echo
  fi

  podman rm -f "$name" >/dev/null 2>&1
  sleep 4
}

log "image: $IMG"
log "model: $MODEL_DIR/$MODEL_FILE"
for ctx in $CTX_LIST; do
  for moe in $MOE_LIST; do
    run_case "$moe" "$ctx"
  done
done

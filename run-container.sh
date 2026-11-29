#!/bin/bash
# Start the container with the compose defaults, without compose.
#
#   ./run-container.sh              # host port 8080
#   HOST_PORT=8090 ./run-container.sh
#   MODEL_DIR=/data/models/gigachat4 HOST_PORT=8090 ./run-container.sh
#
# Same knob names as .env.container.example, so values set in .env and one-off
# shell overrides both work.
set -euo pipefail
REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# Load .env if present, without clobbering already-exported variables.
if [[ -f "$REPO_ROOT/.env" ]]; then
  while IFS= read -r kv; do
    name="${kv%%=*}"
    [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    if [[ -z "${!name+x}" ]]; then
      # SC2163: exporting the whole KEY=VALUE pair is intentional.
      # shellcheck disable=SC2163
      export "$kv"
    fi
  done < <(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$REPO_ROOT/.env")
fi

MODEL_HOST="${MODEL_DIR:-$HOME/workspace/models/gigachat4}"
MODEL_FILE_IN="${MODEL_FILE:-GigaChat4-37B-A4B-Q4_K_M/GigaChat4-37B-A4B-Q4_K_M.gguf}"
# MODEL_FILE is relative to the mount; strip the host prefix if it was absolute.
if [[ "$MODEL_FILE_IN" == "$MODEL_HOST"/* ]]; then
  MODEL_FILE_IN="${MODEL_FILE_IN#"$MODEL_HOST"/}"
fi
case "$MODEL_FILE_IN" in
  /models/*) MODEL_FILE_IN="${MODEL_FILE_IN#/models/}" ;;
esac

HOST_PORT="${HOST_PORT:-8080}"
IMAGE="${GIGACHAT_IMAGE:-localhost/gigachat4-llamacpp:latest}"

if [[ ! -f "$MODEL_HOST/$MODEL_FILE_IN" ]]; then
  echo "ERROR: model not found at $MODEL_HOST/$MODEL_FILE_IN" >&2
  echo "       set MODEL_DIR and MODEL_FILE (see .env.container.example)" >&2
  exit 1
fi

if ! podman image exists "$IMAGE" 2>/dev/null; then
  echo "ERROR: image $IMAGE not built yet. Run:" >&2
  echo "       podman build --format docker -t gigachat4-llamacpp:latest ." >&2
  exit 1
fi

podman rm -f gigachat4 >/dev/null 2>&1 || true
sleep 3

podman run -d --name gigachat4 \
  --device nvidia.com/gpu=all \
  --security-opt label=disable \
  -v "$MODEL_HOST:/models:ro" \
  -p "${HOST_BIND:-127.0.0.1}:${HOST_PORT}:8080" \
  -e MODEL_DIR=/models \
  -e MODEL_FILE="$MODEL_FILE_IN" \
  -e MODEL_ALIAS="${MODEL_ALIAS:-gigachat4}" \
  -e HOST=0.0.0.0 \
  -e PORT=8080 \
  ${API_KEY:+-e API_KEY="$API_KEY"} \
  -e CTX="${CTX:-16384}" \
  -e NP="${NP:-1}" \
  ${CTX_TOTAL:+-e CTX_TOTAL="$CTX_TOTAL"} \
  -e NGL="${NGL:-99}" \
  -e N_CPU_MOE="${N_CPU_MOE:-16}" \
  -e KV_CACHE_TYPE="${KV_CACHE_TYPE:-q8_0}" \
  -e FLASH_ATTN="${FLASH_ATTN:-on}" \
  -e SPLIT_MODE="${SPLIT_MODE:-layer}" \
  -e SPEC_TYPE="${SPEC_TYPE:-draft-mtp}" \
  -e SPEC_DRAFT_N_MAX="${SPEC_DRAFT_N_MAX:-3}" \
  -e REASONING_FORMAT="${REASONING_FORMAT:-deepseek}" \
  -e WEBUI="${WEBUI:-off}" \
  -e EXTRA_ARGS="${EXTRA_ARGS:-}" \
  "$IMAGE"

echo "started; API on http://${HOST_BIND:-127.0.0.1}:${HOST_PORT}/v1"

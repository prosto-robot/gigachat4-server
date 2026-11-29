#!/usr/bin/env bash
# 03 - download the GGUF weights.
#
#   ./scripts/03-download-model.sh                 # Q4_K_M (default)
#   ./scripts/03-download-model.sh Q6_K
#   ./scripts/03-download-model.sh Q8_0
#
# Sizes (ai-sage/GigaChat4-37B-A4B-GGUF):
#   Q4_K_M  23.3 GB  (21.66 GiB)  <- fits a 32 GB GPU
#   Q6_K    31.5 GB  (29.32 GiB)  <- needs 48 GB
#   Q8_0    40.7 GB  (37.94 GiB)  <- needs 48 GB
#   BF16    76.6 GB  (71.32 GiB)  <- needs 80 GB / two GPUs
#
# A public HF token is only needed to accept the model's terms of use.
# Put it in .env as HF_TOKEN - never commit it.
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"
load_env

QUANT="${1:-$MODEL_QUANT}"
NEED_GIB=$(( $(case "$QUANT" in
  Q4_K_M) echo 26 ;; Q6_K) echo 34 ;; Q8_0) echo 44 ;; BF16) echo 80 ;;
  *) echo 26 ;; esac) ))

require_cmd hf

FREE="$(free_gib "$MODEL_DIR")"
log "target dir $MODEL_DIR - ${FREE:-?} GiB free, need ~${NEED_GIB} GiB"
if [[ -n "${FREE:-}" ]] && (( FREE < NEED_GIB )); then
  die "not enough free space on $MODEL_DIR (${FREE} GiB < ${NEED_GIB} GiB). Free up disk or point MODEL_DIR elsewhere."
fi

if [[ -n "${HF_TOKEN:-}" ]]; then
  export HF_TOKEN
  log "using HF_TOKEN from env for an authenticated download"
else
  warn "no HF_TOKEN set - the download will fail if the repo requires accepting terms"
fi

log "downloading $MODEL_REPO : $QUANT"
hf download "$MODEL_REPO" \
  --include "GigaChat4-37B-A4B-$QUANT/*.gguf" \
  --local-dir "$MODEL_DIR"

FILE="$MODEL_DIR/GigaChat4-37B-A4B-$QUANT/GigaChat4-37B-A4B-$QUANT.gguf"
[[ -f "$FILE" ]] || die "expected file not found after download: $FILE"

log "downloaded: $FILE ($(du -h "$FILE" | cut -f1))"

# The MTP drafter is what makes --spec-type draft-mtp work. Check it is there.
if command -v llama-gguf >/dev/null 2>&1; then
  llama-gguf "$FILE" 2>/dev/null | grep -qi 'mtp' \
    && log "MTP draft head present in the file" \
    || warn "no MTP tensors found - leave MTP=off in .env"
fi

cat <<EOF

Update .env to use this quant:
  MODEL_QUANT=$QUANT
  MODEL_FILE=$FILE

next: ./scripts/04-run.sh
EOF

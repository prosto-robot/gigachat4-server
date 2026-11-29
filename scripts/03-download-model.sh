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

# NOTE: a `case` inside `$( ... )` inside `$(( ))` is NOT valid arithmetic.
# bash parses the case body as command words and the whole script dies with
# "<N>: command not found" before anything is downloaded. Assign first, then
# do the integer conversion.
case "$QUANT" in
  Q4_K_M) NEED_GIB=26 ;;
  Q6_K)   NEED_GIB=34 ;;
  Q8_0)   NEED_GIB=44 ;;
  BF16)   NEED_GIB=80 ;;
  *)      NEED_GIB=26 ;;
esac

# `hf` is installed into ~/.local/bin by pip3 --user and is not on PATH by
# default (PEP-668 systems refuse a plain install, see docs/troubleshooting.md).
if ! command -v hf >/dev/null 2>&1 && [[ -x "$HOME/.local/bin/hf" ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi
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
# llama-gguf is built into $BUILD_DIR/bin by 02-build-llama.sh and is never
# installed system-wide, so probe the build tree as well as PATH.
GGUF_TOOL="$BUILD_DIR/bin/llama-gguf"
if [[ ! -x "$GGUF_TOOL" ]] && command -v llama-gguf >/dev/null 2>&1; then
  GGUF_TOOL="$(command -v llama-gguf)"
fi
if [[ -x "$GGUF_TOOL" ]]; then
  "$GGUF_TOOL" "$FILE" 2>/dev/null | grep -qi 'mtp' \
    && log "MTP draft head present in the file" \
    || warn "no MTP tensors found - leave MTP=off in .env"
else
  warn "llama-gguf not built yet - skipping the MTP tensor check"
fi

cat <<EOF

Update .env to use this quant:
  MODEL_QUANT=$QUANT
  MODEL_FILE=$FILE

next: ./scripts/04-run.sh
EOF

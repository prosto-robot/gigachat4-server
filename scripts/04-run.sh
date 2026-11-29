#!/usr/bin/env bash
# 04 - start the OpenAI-compatible server in the foreground.
#
#   ./scripts/04-run.sh
#
# Everything is driven by .env. For production use the systemd unit instead
# (see install.sh); this script is what that unit execs.
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"
load_env

SERVER="$BUILD_DIR/bin/llama-server"
[[ -x "$SERVER" ]] || die "llama-server not built. Run ./scripts/02-build-llama.sh first."
[[ -f "$MODEL_FILE" ]] || die "model file not found: $MODEL_FILE. Run ./scripts/03-download-model.sh"

if have_gpu; then
  AVAIL_MIB=$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits | head -1)
  log "GPU free memory: ${AVAIL_MIB} MiB"
  # Q4_K_M needs ~24-26 GiB of VRAM at 32K context.
  if (( AVAIL_MIB < 24576 )) && [[ "$MODEL_QUANT" == "Q4_K_M" ]] && (( NGL > 60 )); then
    warn "less than 24 GiB free on the GPU - another model is probably loaded."
    warn "Stop it, or lower NGL / raise N_CPU_MOE in .env so experts go to RAM."
  fi
fi

ARGS=(
  -m "$MODEL_FILE"
  --host "$HOST" --port "$PORT"
  -c "$CTX" -np "$PARALLEL"
  -ctk "$CTK" -ctv "$CTV"
  -fa "$FLASH_ATTN"
  -ngl "$NGL"
  --jinja                       # chat template + tool calling + structured output
)

if (( N_CPU_MOE > 0 )); then
  if supports_flag "$SERVER" "--n-cpu-moe"; then
    ARGS+=(--n-cpu-moe "$N_CPU_MOE")
  else
    warn "--n-cpu-moe is not supported by this build; ignoring N_CPU_MOE=$N_CPU_MOE"
  fi
fi

if [[ "$MTP" == "on" ]]; then
  if supports_flag "$SERVER" "--spec-type"; then
    ARGS+=(--spec-type draft-mtp)
    if supports_flag "$SERVER" "--spec-draft-n-max"; then
      ARGS+=(--spec-draft-n-max "$MTP_DRAFT")
    else
      warn "--spec-draft-n-max missing; MTP depth stays at the build default"
    fi
  else
    warn "this llama.cpp build has no --spec-type; running without speculative decoding"
  fi
fi

if is_real_key; then
  ARGS+=(--api-key "$API_KEY")
elif [[ "$HOST" != "127.0.0.1" && "$HOST" != "localhost" ]]; then
  warn "binding to $HOST with NO API key - anyone on the network can use this endpoint"
fi

log "starting: $SERVER ${ARGS[*]}"
log "API: http://$HOST:$PORT/v1  (OpenAI-compatible)"
exec "$SERVER" "${ARGS[@]}"

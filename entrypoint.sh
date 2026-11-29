#!/bin/sh
# Build the llama-server command line from environment variables.
# Every knob has a default; the defaults are the best measured config on a
# 32 GB card, lowered where a 16 GB card cannot hold the weights (see
# docs/hardware.md and README "Tuning").
#
# Variables are normalised to concrete values up front, because the script runs
# under `set -u` and `${X:-d}` inside a `case` does not make a later bare `$X`
# safe.
set -eu

: "${MODEL_FILE:?MODEL_FILE must be set (GGUF filename inside MODEL_DIR)}"

MODEL_DIR="${MODEL_DIR:-/models}"
MODEL="${MODEL_DIR%/}/${MODEL_FILE}"
if [ ! -f "$MODEL" ]; then
    echo "ERROR: model not found at $MODEL" >&2
    echo "       check MODEL_DIR (mount) and MODEL_FILE in .env" >&2
    exit 1
fi

# --- normalise -------------------------------------------------------------
HOST=${HOST:-0.0.0.0}
PORT=${PORT:-8080}
MODEL_ALIAS=${MODEL_ALIAS:-gigachat4}
NGL=${NGL:-99}
N_CPU_MOE=${N_CPU_MOE:-0}
FLASH_ATTN=${FLASH_ATTN:-on}
SPLIT_MODE=${SPLIT_MODE:-layer}
NP=${NP:-1}
CTX=${CTX:-32768}
KV_CACHE_TYPE=${KV_CACHE_TYPE:-q8_0}
SPEC_TYPE=${SPEC_TYPE:-draft-mtp}
SPEC_DRAFT_N_MAX=${SPEC_DRAFT_N_MAX:-3}
REASONING_FORMAT=${REASONING_FORMAT:-deepseek}
WEBUI=${WEBUI:-off}
API_KEY=${API_KEY:-}
EXTRA_ARGS=${EXTRA_ARGS:-}

# -c is the TOTAL KV pool shared by all slots, not per slot.
CTX_TOTAL=${CTX_TOTAL:-$(( CTX * NP ))}

# --- assemble --------------------------------------------------------------
ARGS="-m $MODEL --alias $MODEL_ALIAS"
ARGS="$ARGS --host $HOST --port $PORT"
ARGS="$ARGS -ngl $NGL -fa $FLASH_ATTN -sm $SPLIT_MODE"
ARGS="$ARGS -c $CTX_TOTAL -np $NP"
ARGS="$ARGS --jinja --reasoning-format $REASONING_FORMAT"

# KV cache quantisation: q8_0 is the quality/speed sweet spot, q4_0 is fastest
# and cheapest on memory; f16/off/none disables it.
case "$KV_CACHE_TYPE" in
    f16|off|none) ;;
    *) ARGS="$ARGS -ctk $KV_CACHE_TYPE -ctv $KV_CACHE_TYPE" ;;
esac

# Routed experts kept in system RAM. Required when the weights exceed VRAM
# (e.g. 23.3 GB Q4_K_M on a 16 GB card).
if [ "$N_CPU_MOE" -gt 0 ]; then
    ARGS="$ARGS --n-cpu-moe $N_CPU_MOE"
fi

# MTP speculative decoding using the checkpoint's built-in nextn head.
if [ "$SPEC_TYPE" != "none" ]; then
    ARGS="$ARGS --spec-type $SPEC_TYPE --spec-draft-n-max $SPEC_DRAFT_N_MAX"
fi

if [ "$WEBUI" != "on" ]; then
    ARGS="$ARGS --no-webui"
fi
if [ -n "$API_KEY" ]; then
    ARGS="$ARGS --api-key $API_KEY"
fi
if [ -n "$EXTRA_ARGS" ]; then
    ARGS="$ARGS $EXTRA_ARGS"
fi

echo "=== llama-server: $ARGS"
# shellcheck disable=SC2086
exec /opt/llama/llama-server $ARGS

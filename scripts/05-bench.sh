#!/usr/bin/env bash
# 05 - smoke test + quick throughput measurement against a running server.
#
#   ./scripts/05-bench.sh
#
# Prints tokens/second for decode and prompt processing, and checks that the
# chat template, tool calling and Russian output all work.
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"
load_env

BASE="http://$HOST:$PORT"
AUTH=()
if is_real_key; then AUTH=(-H "Authorization: Bearer $API_KEY"); fi

curl -sf "${AUTH[@]}" "$BASE/health" >/dev/null || die "server not answering on $BASE - start it with ./scripts/04-run.sh"

log "1/4 model listing"
curl -sf "${AUTH[@]}" "$BASE/v1/models" | head -c 400; echo

log "2/4 Russian smoke test"
curl -sf "${AUTH[@]}" "$BASE/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "gigachat4",
    "messages": [{"role": "user", "content": "Одним предложением: что такое токенизация в LLM?"}],
    "max_tokens": 96,
    "temperature": 0.2
  }' | jq -r '.choices[0].message.content'

log "3/4 tool-calling test (needs --jinja)"
curl -sf "${AUTH[@]}" "$BASE/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "gigachat4",
    "messages": [{"role": "user", "content": "What is the weather in Amsterdam right now?"}],
    "tools": [{"type":"function","function":{"name":"get_weather","description":"Get current weather for a city","parameters":{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}}}],
    "tool_choice": "auto",
    "max_tokens": 128
  }' | jq -c '.choices[0].message | {content, tool_calls: (.tool_calls | length)}'

log "4/4 throughput (llama-bench, if the binary was built)"
BENCH="$BUILD_DIR/bin/llama-bench"
if [[ -x "$BENCH" ]]; then
  "$BENCH" -m "$MODEL_FILE" -ngl "$NGL" -fa 1 -n 128,1024 -p 512 -r 3 2>/dev/null \
    || warn "llama-bench failed (the server may still hold the GPU - stop it first)"
else
  warn "$BENCH not built - run: cmake --build $BUILD_DIR --target llama-bench"
fi

cat <<EOF

Reference points for Q4_K_M, single stream:
  8x H100 80GB      150.4 tok/s   (213.3 with MTP-3)
  2x EPYC 9474F     16.8 tok/s    (25.0 with MTP-3)
  RTX 5090 32GB     not published - expect roughly 150-250 tok/s by bandwidth math
EOF

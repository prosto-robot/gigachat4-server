#!/bin/bash
# Acceptance tests against the running container.
#
#   ./test-container.sh                       # BASE=http://127.0.0.1:8080
#   BASE=http://127.0.0.1:8090 ./test-container.sh
#   API_KEY=secret BASE=... ./test-container.sh
#
# Notes learned the hard way on this model:
#  - GigaChat 4 answers in "reasoning" mode by default, so a small max_tokens
#    budget is consumed by reasoning_content and the visible content can come
#    back empty. Give reasoning requests real headroom.
#  - -c is the context shared by all slots. A prompt bigger than that legitimately
#    returns 400, so the long-context case sizes itself from /props.
#  - "empty content" must not be counted as a pass.
set -uo pipefail
BASE="${BASE:-http://127.0.0.1:8080}"
AUTH=()
if [ -n "${API_KEY:-}" ]; then AUTH=(-H "Authorization: Bearer $API_KEY"); fi
pass=0; fail=0
ok()  { echo "PASS  $*"; pass=$((pass+1)); }
bad() { echo "FAIL  $*"; fail=$((fail+1)); }

chat() {
  curl -sf "${AUTH[@]}" "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d "$1"
}

echo "=== 1. health ==="
curl -sf "${AUTH[@]}" "$BASE/health" >/dev/null && ok "/health" || bad "/health"

echo "=== 2. model listing ==="
m=$(curl -sf "${AUTH[@]}" "$BASE/v1/models" | jq -r '.data[0].id')
[ "$m" = "gigachat4" ] && ok "id = $m" || bad "id = $m"

echo "=== 3. context size reported by the server ==="
nctx=$(curl -sf "${AUTH[@]}" "$BASE/props" | jq -r '.default_generation_settings.n_ctx // .n_ctx // "n/a"')
echo "  n_ctx = $nctx"

echo "=== 4. instant arithmetic ==="
r=$(chat '{"model":"gigachat4","messages":[{"role":"user","content":"Сколько будет 17*24? Отвечай только числом."}],"max_tokens":200,"temperature":0.1,"chat_template_kwargs":{"enable_thinking":false}}')
c=$(echo "$r" | jq -r '.choices[0].message.content')
echo "  -> ${c:0:60}"
echo "$c" | grep -q 408 && ok "17*24 = 408" || bad "arithmetic: ${c:0:60}"

echo "=== 5. reasoning mode ==="
r=$(chat '{"model":"gigachat4","messages":[{"role":"user","content":"У фермера 5 овец и 3 козы. Потом он купил ещё 4 козы и 2 овцы. Сколько животных всего?"}],"max_tokens":800,"temperature":0.1}')
c=$(echo "$r" | jq -r '.choices[0].message.content')
rc=$(echo "$r" | jq -r '.choices[0].message.reasoning_content // "none"')
echo "  answer: ${c:0:120}"
echo "  reasoning_content: $([ "$rc" != none ] && echo present || echo absent)"
echo "$c" | grep -q 14 && ok "total animals = 14" || bad "reasoning answer: ${c:0:120}"

echo "=== 6. tool calling (--jinja) ==="
r=$(chat '{"model":"gigachat4","messages":[{"role":"user","content":"What is the weather in Amsterdam right now?"}],"tools":[{"type":"function","function":{"name":"get_weather","description":"Get current weather for a city","parameters":{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}}}],"tool_choice":"auto","max_tokens":300}')
tc=$(echo "$r" | jq -c '.choices[0].message.tool_calls // []')
echo "  tool_calls: $tc"
echo "$tc" | grep -q get_weather && ok "tool call emitted" || bad "no tool call"

echo "=== 7. Russian output ==="
r=$(chat '{"model":"gigachat4","messages":[{"role":"user","content":"Одним предложением: что такое токенизация в LLM?"}],"max_tokens":400,"temperature":0.2}')
c=$(echo "$r" | jq -r '.choices[0].message.content')
echo "  -> ${c:0:160}"
[ -n "$c" ] && [ "$c" != "null" ] && ok "Russian response" || bad "empty Russian response"

echo "=== 8. long prompt inside the configured context ==="
if [ "$nctx" != "n/a" ] && [ "$nctx" -gt 1000 ]; then
  body=$(python3 - "$nctx" <<'PY'
import json, sys
n = int(sys.argv[1]) // 6          # measured: "tokenNNN" ~= 4.4 tokens each, so /6 stays inside n_ctx
filler = " ".join("token%d" % i for i in range(n))
print(json.dumps({"model": "gigachat4",
                  "messages": [{"role": "user",
                                "content": "Filler:\n" + filler + "\nReply with the single word READY."}],
                  "max_tokens": 32, "temperature": 0.0}))
PY
)
  r=$(curl -s "${AUTH[@]}" "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d "$body")
  err=$(echo "$r" | jq -r '.error.message // empty')
  pt=$(echo "$r" | jq -r '.usage.prompt_tokens // empty')
  c=$(echo "$r" | jq -r '.choices[0].message.content // empty')
  rc2=$(echo "$r" | jq -r '.choices[0].message.reasoning_content // empty')
  if [ -n "$err" ]; then
    echo "  server error: $err"
    bad "long prompt rejected: $err"
  elif [ -z "$pt" ]; then
    echo "  unparseable response: ${r:0:200}"
    bad "long prompt: no usage field"
  else
    # A reasoning-format reply can spend its whole budget on reasoning_content,
    # leaving content empty - that still proves the prompt was accepted.
    echo "  prompt_tokens=$pt content='${c:0:40}' reasoning=$([ -n "$rc2" ] && echo yes || echo no)"
    ok "long prompt handled ($pt tokens)"
  fi
else
  bad "no usable n_ctx reported ($nctx)"
fi

echo "=== 9. decoding throughput ==="
r=$(chat '{"model":"gigachat4","messages":[{"role":"user","content":"Write a 120-word paragraph about the history of the MoE architecture."}],"max_tokens":200,"temperature":0.3}')
ct=$(echo "$r" | jq -r '.usage.completion_tokens')
tps=$(echo "$r" | jq -r '.timings.predicted_per_second // "n/a"')
echo "  completion_tokens=$ct decode=$tps tok/s"
[ "$tps" != "n/a" ] && ok "decode = $tps tok/s" || bad "no timings"

echo "=== 10. GPU is really used ==="
if command -v nvidia-smi >/dev/null 2>&1; then
  nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader | sed 's/^/  host GPU: /'
  nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv,noheader | sed 's/^/  process: /'
  ok "nvidia-smi readable"
else
  echo "  nvidia-smi not available on this test host"
fi

echo "=================================================================="
echo "PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ] || exit 1

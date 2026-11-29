# gigachat4-server

Self-contained build and run kit for **GigaChat 4 37B-A4B** (Sber's open-weight
MoE) behind an OpenAI-compatible API, served by llama.cpp on a single
workstation GPU.

The `gigachat4` architecture is **not in mainline llama.cpp yet** - support
lives in [pull request #32767](https://github.com/ggml-org/llama.cpp/pull/32767).
This repo pins the exact commit the model card was benchmarked against, checks
that the built binary really contains the support, and gives you a systemd unit
plus a secret scanner.

**Target hardware:** one 32 GB GPU (RTX 5090 class). Everything else is
documented in [`docs/hardware.md`](docs/hardware.md).

---

## TL;DR

```bash
git clone https://github.com/prosto-robot/gigachat4-server.git
cd gigachat4-server

sudo ./scripts/01-install-deps.sh      # toolchain + CUDA toolkit + hf CLI
     ./scripts/02-build-llama.sh       # llama.cpp @ PR #32767, verified
     ./scripts/03-download-model.sh    # 23.3 GB Q4_K_M
cp .env.example .env                   # then edit: HOST, PORT, API_KEY
     ./scripts/04-run.sh               # http://127.0.0.1:8080/v1
     ./scripts/05-bench.sh             # smoke test + tok/s
sudo ./install.sh                      # systemd unit, auto-start on boot
```

Or `make deps build model run bench`.

---

## What is in the box

```
gigachat4-server/
├── README.md
├── LICENSE                       MIT - covers these scripts only
├── .env.example                  every knob, documented
├── .gitignore                    weights, .env, build trees
├── Makefile                      deps / build / model / run / bench / scan / lint
├── install.sh                    systemd install (creates a service user)
├── scripts/
│   ├── lib.sh                    shared helpers
│   ├── 01-install-deps.sh        apt/dnf packages, CUDA toolkit, hf CLI
│   ├── 02-build-llama.sh         fetch PR #32767, build CUDA, verify arch
│   ├── 03-download-model.sh      GGUF download with a disk-space preflight
│   ├── 04-run.sh                 assemble flags from .env, exec llama-server
│   └── 05-bench.sh               Russian + tool-call smoke test, llama-bench
├── systemd/
│   └── gigachat4.service         hardened unit
├── docs/
│   ├── hardware.md               quant table, KV math, bandwidth ceilings
│   ├── benchmarks.md             upstream numbers + how to read them
│   ├── troubleshooting.md        the failure modes and their fixes
│   └── license.md                three different licences, do not mix them up
└── tools/
    └── secret-scan.sh            pre-push check for tokens and private paths
```

---

## The model, in one table

| | GigaChat 4 37B-A4B | GigaChat 4 708B-A41B |
|---|---|---|
| Total / active params | 37B / ~4B | 708B / 41B |
| Layers | 32 (24 GatedDeltaNet + 8 MLA/DSA) | 64 (48 + 16) |
| Context | 1 048 576 | 1 048 576 |
| Modes | instant + reasoning, one checkpoint | same |
| Licence | **Noncommercial, individuals** | **MIT** |
| Hardware here | one 32 GB GPU | 2 x 8 H100 - not this project |

Architecture notes that matter operationally:

- **MoE with 4B active** - decode is bandwidth-bound, not compute-bound, which
  is why a CPU can run it at all and why a 32 GB card flies.
- **Only 8 of 32 layers grow a KV cache** - a 1M-token context costs ~4.8 GiB
  at q8_0 instead of tens of GiB. Long context is genuinely affordable here.
- **Built-in MTP head** - speculative decoding, ~1.4-1.5x for one user.

---

## API

OpenAI-compatible. With `API_KEY` set:

```bash
curl http://127.0.0.1:8080/v1/chat/completions \
  -H "Authorization: Bearer $API_KEY" \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "gigachat4",
    "messages": [{"role": "user", "content": "Объясни, что такое MoE, в двух предложениях"}],
    "max_tokens": 128
  }'
```

Point any OpenAI SDK at it:

```python
from openai import OpenAI
client = OpenAI(base_url="http://127.0.0.1:8080/v1", api_key="...")
r = client.chat.completions.create(
    model="gigachat4",
    messages=[{"role": "user", "content": "hello"}],
)
print(r.choices[0].message.content)
```

Tool calling and structured output work through `--jinja`, which the run script
always passes.

---

## Tuning cheat-sheet

| Goal | Change in `.env` |
|---|---|
| Single interactive user, max speed | `MTP=on`, `PARALLEL=1` |
| Shared endpoint, many concurrent | `MTP=off`, `PARALLEL=4`, `CTX=65536` |
| Long-document QA | `CTX=262144`, keep `-ctk/-ctv q8_0` |
| GPU too small | `NGL=20`, `N_CPU_MOE=33` (experts to RAM) |
| Maximum quality, 48 GB card | `MODEL_QUANT=Q8_0` |
| Expose to the LAN | `HOST=0.0.0.0` **and** a real `API_KEY` |

---

## Security

- `.env` holds the only real secret and is git-ignored. `.env.example` ships a
  placeholder.
- `install.sh` generates a random `API_KEY` on first run and prints it once.
- `tools/secret-scan.sh` greps the tree (or the staged diff) for GitHub/OpenAI/
  AWS/HF token shapes, private keys, home directories, LAN addresses, MAC
  addresses and serial numbers. **Run `make scan` before every push.**
- The systemd unit runs as a dedicated system user with `NoNewPrivileges`,
  `PrivateTmp` and `ProtectSystem=full`.
- Default bind is `127.0.0.1`. The run script warns loudly if you bind to a
  routable address without a key.

---

## Known limitations

1. **Unmerged engine code.** The pinned commit is a PR, not a release. It can
   change; re-verify after any llama.cpp update.
2. **No vision.** GigaChat 4 37B is text-only. It does not replace a
   vision-capable model in a mixed fleet.
3. **Licence.** The 37B weights are non-commercial. Fine for a personal lab,
   not for a product. See [`docs/license.md`](docs/license.md).
4. **Benchmarks are vendor-reported.** No independent reproduction existed at
   the time of writing.
5. **One model per GPU.** If you run several inference services on one card,
   they must take turns.

---

## Credits

- Model and GGUF weights: Sber / `ai-sage` on Hugging Face, technical report at
  `salute-developers/gigachat4`.
- Inference engine: `ggml-org/llama.cpp`, GigaChat4 support via PR #32767.
- Packaging, scripts and documentation: **Qwen**.

## Licence

Scripts, unit file and documentation in this repository: MIT - see
[`LICENSE`](LICENSE). Model weights are **not** MIT: see
[`docs/license.md`](docs/license.md).

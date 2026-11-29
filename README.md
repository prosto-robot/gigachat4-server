# gigachat4-server

Self-contained build and run kit for **GigaChat 4 37B-A4B** (Sber's open-weight
MoE) behind an OpenAI-compatible API, served by llama.cpp on a single
workstation GPU.

The `gigachat4` architecture is **not in mainline llama.cpp yet** - support
lives in [pull request #32767](https://github.com/ggml-org/llama.cpp/pull/32767).
This repo pins the exact commit the model card was benchmarked against, checks
that the built binary really contains the support, and gives you either a
systemd unit (bare metal) or a container image with a compose file and a
rootless-Podman quadlet.

**Target hardware:** one 32 GB GPU (RTX 5090 class) for full offload; a 16 GB
card works with the experts in system RAM, see
[`docs/hardware.md`](docs/hardware.md).

---

## TL;DR - container path (recommended, no sudo)

```bash
git clone https://github.com/prosto-robot/gigachat4-server.git
cd gigachat4-server

# 1. weights on the host (23.3 GB, one-off)
export PATH="$HOME/.local/bin:$PATH"
mkdir -p ~/workspace/models/gigachat4
hf download ai-sage/GigaChat4-37B-A4B-GGUF \
  --include "GigaChat4-37B-A4B-Q4_K_M/*.gguf" \
  --local-dir ~/workspace/models/gigachat4

# 2. config + build
cp .env.container.example .env        # set MODEL_DIR to the host path above
podman build --format docker -t gigachat4-llamacpp:latest .

# 3. run + verify
HOST_PORT=8080 ./run-container.sh
./test-container.sh
```

Full container instructions: [`README.container.md`](README.container.md).

## TL;DR - bare-metal path (needs sudo)

```bash
git clone https://github.com/prosto-robot/gigachat4-server.git
cd gigachat4-server

sudo ./scripts/01-install-deps.sh      # toolchain + CUDA toolkit + hf CLI
     ./scripts/02-build-llama.sh       # llama.cpp @ PR #32767, verified
     ./scripts/03-download-model.sh    # 23.3 GB Q4_K_M
cp .env.example .env                   # then edit: HOST, PORT, API_KEY, N_CPU_MOE
     ./scripts/04-run.sh               # http://127.0.0.1:8080/v1
     ./scripts/05-bench.sh             # smoke test + tok/s
sudo ./install.sh                      # systemd unit, auto-start on boot
# undo everything except the weights:
sudo ./uninstall.sh                    # --purge-model also deletes the GGUF
```

Or `make deps build model run bench`, and `make uninstall` to reverse it.

See [Removal](#removal) before you run the uninstaller - it keeps the 23 GB
weights and backs up the API key unless you ask it not to.

---

## What is in the box

```
gigachat4-server/
├── README.md
├── README.container.md           container build/run instructions + troubleshooting
├── LICENSE                       MIT - covers these scripts only
├── .env.example                  bare-metal knobs, documented
├── .env.container.example        container knobs, documented
├── .gitignore                    weights, .env, build trees
├── Makefile                      deps / build / model / run / bench / scan / lint
├── install.sh                    systemd install (creates a service user)
├── uninstall.sh                  the mirror image: service, dirs, containers
├── Dockerfile                    multi-stage CUDA build, pinned PR commit
├── entrypoint.sh                 env -> llama.cpp flags (container entrypoint)
├── docker-compose.yaml           GPU reservation, read-only model mount, ports
├── run-container.sh              plain podman/docker equivalent of the compose run
├── test-container.sh             acceptance tests against the live server
├── scripts/
│   ├── lib.sh                    shared helpers
│   ├── 01-install-deps.sh        apt/dnf packages, CUDA toolkit, hf CLI
│   ├── 02-build-llama.sh         fetch PR #32767, build CUDA, verify arch
│   ├── 03-download-model.sh      GGUF download with a disk-space preflight
│   ├── 04-run.sh                 assemble flags from .env, exec llama-server
│   ├── 05-bench.sh               Russian + tool-call smoke test, llama-bench
│   └── sweep-vram.sh             measured N_CPU_MOE / CTX VRAM boundary table
├── systemd/
│   ├── gigachat4.service         hardened unit (bare metal)
│   └── gigachat4.container       rootless Podman quadlet (container path)
├── docs/
│   ├── hardware.md               quant table, KV math, 16 GB boundary, ceilings
│   ├── benchmarks.md             upstream numbers + how to read them
│   ├── troubleshooting.md        the failure modes and their fixes
│   ├── build-log.md              what was actually built/verified, and every error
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

**Reasoning mode caveat:** GigaChat 4 answers in reasoning mode by default, so a
small `max_tokens` budget is spent on `reasoning_content` and the visible
`content` can come back empty. Either give real headroom or send
`"chat_template_kwargs": {"enable_thinking": false}` for instant answers.

---

## Tuning cheat-sheet

| Goal | Change in `.env` |
|---|---|
| Single interactive user, max speed | `MTP=on`, `NP=1` |
| Shared endpoint, many concurrent | `SPEC_TYPE=none`, `NP=4`, `CTX=65536` |
| Long-document QA | `CTX=262144`, keep KV `q8_0` |
| **16 GB card** (RTX 5070 Ti etc.) | `N_CPU_MOE=16`, `CTX=16384` (measured boundary) |
| 24 GB card | `N_CPU_MOE=33`, short context |
| Maximum quality, 48 GB card | `MODEL_QUANT=Q8_0` |
| Expose to the LAN | `HOST_BIND=0.0.0.0` **and** a real `API_KEY` |

---

## Removal

`uninstall.sh` is the mirror image of `install.sh`. It removes the unit, the
installed tree, the log directory, the service user, the `gigachat4` container
and the container image — and nothing else.

```bash
sudo ./uninstall.sh                  # ask once, then remove
sudo ./uninstall.sh -y               # no prompt
./uninstall.sh --dry-run             # print the plan, change nothing
sudo ./uninstall.sh --purge-model    # also delete the ~23 GB weights
```

What it deliberately keeps by default:

- **the GGUF weights** (`MODEL_DIR`, ~23 GB) — expensive to re-download;
- **the API key** — copied to `/root/gigachat4-env-backup.<timestamp>` (mode
  600) before the directory is deleted, and printed once;
- **the image** if you pass `--keep-image`;
- **the user** if you pass `--keep-user`;
- **$LOG_DIR** if you pass `--keep-logs`.

Safety rails, because a typo here is destructive:

- refuses `/`, `/opt`, `/usr`, `/var`, `/home`, `/etc`, `/boot` and your own `$HOME`;
- refuses a directory that looks like a git checkout (`--force-dir` to override);
- refuses a directory that does not contain this project's scripts;
- refuses `--purge-model` on a directory with no `.gguf` files;
- refuses `userdel` if the account does not look like the system account
  `install.sh` created (non-system uid, real shell, different home) —
  `--force-user` to override;
- aborts instead of hanging when there is no TTY for the confirmation prompt;
- without root, the privileged steps are skipped and reported, so a rootless
  container/image cleanup still works (`--container-only`).

Partial scopes: `--system-only` (unit, dirs, user) and `--container-only`
(container, image, quadlet). `--prune-cache` additionally runs
`podman system prune`, which affects build layers of other images too.

It is idempotent: a second run reports "already gone" instead of failing.

---

## Security

- `.env` holds the only real secret and is git-ignored. `.env.example` ships a
  placeholder.
- `install.sh` generates a random `API_KEY` on first run and prints it once.
- `tools/secret-scan.sh` greps the tree (or the staged diff) for GitHub/OpenAI/
  AWS/HF token shapes, private keys, home directories, LAN addresses, MAC
  addresses and serial numbers. **Run `make scan` before every push.**
- The bare-metal systemd unit runs as a dedicated system user with
  `NoNewPrivileges`, `PrivateTmp` and `ProtectSystem=full`.
- Default bind is `127.0.0.1`. The run script warns loudly if you bind to a
  routable address without a key.

---

## Known limitations

1. **Unmerged engine code.** The pinned commit is a PR, not a release. It can
   change; re-verify after any llama.cpp update. Do not rebase onto master -
   the MTP path breaks there.
2. **No vision.** GigaChat 4 37B is text-only. It does not replace a
   vision-capable model in a mixed fleet.
3. **Licence.** The 37B weights are non-commercial. Fine for a personal lab,
   not for a product. See [`docs/license.md`](docs/license.md).
4. **Benchmarks are vendor-reported.** No independent reproduction existed at
   the time of writing. The 16 GB figures in `docs/hardware.md` are our own
   measurements.
5. **One model per GPU.** If you run several inference services on one card,
   they must take turns.
6. **16 GB cards are slow.** Experts in RAM means decode is limited by system
   memory bandwidth: ~70 tok/s one stream, not the 5090 numbers.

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

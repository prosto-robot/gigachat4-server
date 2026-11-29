# Troubleshooting

## "unknown architecture" / "ggml_new_tensor: unsupported type" on load

The build does not contain GigaChat4 support.

```bash
cd "$LLAMA_DIR"
git rev-parse --short HEAD          # must be 0541e50e2f or a descendant
strings build-cuda/bin/llama-server | grep -i gigachat4
```

If the grep is empty, the checkout landed on the wrong commit. Re-run
`scripts/02-build-llama.sh`; it pins `LLAMA_COMMIT` from `.env`.

## Server starts, answers 400 on /v1/chat/completions

`--jinja` is missing. Without it the chat template is not applied and tool
calling is unavailable. `scripts/04-run.sh` always passes it; check if you
hand-rolled the command.

## CUDA out of memory at load

Something else already owns the GPU - only one model fits at a time on a 32 GB
card.

```bash
nvidia-smi --query-compute-apps=pid,used_memory --format=csv
sudo systemctl stop <other-inference-service>
```

If you genuinely need to share, lower `NGL` (e.g. 20) and raise `N_CPU_MOE` so
the routed experts live in system RAM. Expect a large speed drop.

## Loads fine, but decode is slow (10-30 tok/s) on a 32 GB card

Almost always one of:

1. Experts are offloaded to RAM - check the startup log for how many tensors
   stayed on the CPU. Set `N_CPU_MOE=0` and `NGL=99`.
2. Another process is eating memory bandwidth. On a machine where a big MoE
   keeps its experts in a RAM cache, co-locating anything memory-hungry makes
   both models slow.
3. KV cache in fp16 with a huge context. Use `-ctk q8_0 -ctv q8_0`.

## `hf download` returns 401 / "Accept of lead terms required"

Create a read-only fine-grained token on Hugging Face, accept the model terms in
the browser, then put the token in `.env` (never in the repo):

```bash
HF_TOKEN=hf_xxx...   # in .env only
```

## `pip3 install --user huggingface_hub` fails with "externally-managed-environment"

PEP-668. Use:

```bash
pip3 install --user --break-system-packages "huggingface_hub[cli]"
export PATH="$HOME/.local/bin:$PATH"   # hf is not on PATH by default
```

## `nvcc` not found although the CUDA toolkit is installed

The toolkit package installs to `/usr/local/cuda-<version>` and does not touch
PATH. `scripts/02-build-llama.sh` probes the usual locations; to do it manually:

```bash
export PATH=/usr/local/cuda-13.1/bin:$PATH
```

## Build fails on `sm_120` / "unsupported GPU architecture"

The CUDA toolkit is older than the GPU. Blackwell consumer cards (compute
capability 12.0) need CUDA 12.8+; use 13.x where available. `CMAKE_CUDA_ARCHITECTURES=native`
in the build script picks the right one automatically.

## systemd: status=203/EXEC

The script is not executable or a mandatory-access-control layer (SELinux)
blocks it.

```bash
chmod +x /opt/gigachat4/scripts/04-run.sh
sudo restorecon -Rv /opt/gigachat4        # SELinux only
```

On SELinux machines, files under a non-standard prefix often need a label:

```bash
sudo semanage fcontext -a -t bin_t '/opt/gigachat4/scripts/.*'
sudo restorecon -Rv /opt/gigachat4
```

## systemd: "no space left on device" during download

`hf` writes to `~/.cache/huggingface` before moving into `--local-dir`. Point
the cache at the big filesystem:

```bash
export HF_HUB_CACHE=/mnt/bigdata/hf-cache
```

## How do I confirm the real KV cache size?

Read the log, not the docs:

```bash
./scripts/04-run.sh 2>&1 | grep -iE 'KV|buffer|context'
```

## Updating when the PR merges

Once GigaChat4 support lands in a llama.cpp release, edit `.env`:

```
LLAMA_COMMIT=<new release tag>
```

and re-run `02-build-llama.sh`. The script already prefers `master` when the
pinned commit is an ancestor of it.

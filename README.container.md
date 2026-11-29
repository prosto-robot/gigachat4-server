# Container build and run

Two ways to get GigaChat 4 serving behind an OpenAI-compatible API:

1. **Bare metal** - `scripts/01..05` (the original kit). Needs sudo for the
   package install, writes to `/opt`, and installs a systemd unit.
2. **Container** - `Dockerfile` + `docker-compose.yaml` + `entrypoint.sh`.
   No sudo, no `/opt`, the weights stay on the host and are mounted read-only.

The container path is the one that was actually built and verified end-to-end
on Fedora 44 with rootless Podman 5.8.7, an RTX 5070 Ti (16 GB) and driver
615.71.09. The bare-metal path was only partially exercised (no sudo on that
box), so treat `docs/build-log.md` as the record of what was really tested.

## 1. Prerequisites

* NVIDIA driver installed on the host (the image contains the *CUDA runtime*,
  not the driver).
* Docker or Podman with GPU access. On Fedora/RHEL the NVIDIA container toolkit
  provides the CDI spec at `/run/cdi/nvidia.yaml`, which is what
  `--device nvidia.com/gpu=all` (Podman) and the `deploy.resources` GPU
  reservation (Docker) use.
* ~25 GB free for the Q4_K_M weights, plus ~1 GB for the runtime image
  (the 13.1.0 build here came out at 2.48 GB, with ~8.8 GB of build layers
  cached).
* `hf` CLI (`pip3 install --user --break-system-packages "huggingface_hub[cli]"`)
  to download the GGUF.

## 2. Download the weights (host side, once)

```bash
export PATH="$HOME/.local/bin:$PATH"
mkdir -p ~/workspace/models/gigachat4
hf download ai-sage/GigaChat4-37B-A4B-GGUF \
  --include "GigaChat4-37B-A4B-Q4_K_M/*.gguf" \
  --local-dir ~/workspace/models/gigachat4
```

Result: `GigaChat4-37B-A4B-Q4_K_M/GigaChat4-37B-A4B-Q4_K_M.gguf`,
23 253 070 016 bytes. The model licence is *Noncommercial License for
Individuals 1.0* - read `docs/license.md` before deploying.

## 3. Configure

```bash
cp .env.container.example .env
# edit MODEL_DIR (absolute host path) and, if you expose the port, API_KEY
```

`MODEL_DIR` is a **host** path; it is bind-mounted read-only at `/models` inside
the container. `MODEL_FILE` is relative to that directory.

## 4. Build

```bash
podman build --format docker -t gigachat4-llamacpp:latest .
# or: docker build -t gigachat4-llamacpp:latest .
# or: docker compose build
```

`--format docker` matters on Podman: the default OCI format silently drops the
image `HEALTHCHECK`. Build time was ~5 minutes with `BUILD_PARALLEL=12` on a
16-core host (CUDA compilation dominates).

## 5. Run

```bash
docker compose up -d          # or podman-compose, or the quadlet below
./scripts/test-container.sh   # acceptance tests
```

The compose file interpolates every knob, so both `.env` and one-off overrides
work:

```bash
CTX=8192 KV_CACHE_TYPE=q4_0 docker compose up -d
```

## 6. GPU memory budget - the important part

`docs/hardware.md` recommends `-ngl 99` on a 32 GB card. On a **16 GB** card the
Q4_K_M weights alone are 21.66 GiB, so full offload fails:

```
ggml_backend_cuda_buffer_type_alloc_buffer: allocating 21993.85 MiB on device 0: cudaMalloc failed: out of memory
```

The fix is to keep the routed experts in system RAM with `--n-cpu-moe`.
Measured on RTX 5070 Ti (16303 MiB), Q4_K_M, ctx 16384:

| N_CPU_MOE | VRAM used | decode |
|---|---|---|
| 24 | 8595 MiB | 53 tok/s |
| 20 | 11117 MiB | 53 tok/s |
| **16** | **13639 MiB** | **74 tok/s** |
| 12 | CUDA OOM | - |
| 8 | CUDA OOM | - |

So the container default is `N_CPU_MOE=16`. On a 32 GB card keep `N_CPU_MOE=0`.
Context still fits: 32768 -> 13819 MiB, 65536 -> 14179 MiB.

Decode speed is bandwidth-bound on the ~4B active parameters, so don't expect
the 5090 numbers from `docs/benchmarks.md`.

## 7. API check

```bash
curl http://127.0.0.1:8080/v1/chat/completions \
  -H "Authorization: Bearer $API_KEY" \
  -H 'Content-Type: application/json' \
  -d '{"model":"gigachat4","messages":[{"role":"user","content":"17*24?"}],"max_tokens":64}'
```

Points for Open WebUI: Admin Settings -> Connections -> OpenAI API, base URL
`http://<host>:8080/v1`, model id `gigachat4`.

## 8. systemd (rootless Podman quadlet)

`systemd/gigachat4.container` is a quadlet. Install it as the service user:

```bash
mkdir -p ~/.config/containers/systemd
cp systemd/gigachat4.container ~/.config/containers/systemd/
systemctl --user daemon-reload
systemctl --user start gigachat4
```

Set `HOST_BIND=0.0.0.0` **and** `API_KEY` if anything outside the host should
reach it.

## 9. Removing the container setup

The same `uninstall.sh` covers this path (it also removes the quadlet, the
container and the image). Non-root cleanup of just the container side:

```bash
./uninstall.sh --container-only              # container + image + quadlet
./uninstall.sh --container-only --dry-run    # print the plan first
sudo ./uninstall.sh                          # also the bare-metal leftovers
```

The weights under `MODEL_DIR` are kept unless you add `--purge-model`, and the
API key in `.env` is backed up to `$HOME` (or `/root`) before anything is
deleted.

## 10. Why the image is built this way

* **Pinned llama.cpp commit** (`0541e50e2f...`, PR #32767). GigaChat4 support is
  not in any llama.cpp release yet. Do not rebase onto master: upstream changed
  the recurrent rollback and `--spec-type draft-mtp` breaks.
* **CUDA driver stub symlink.** `ggml-cuda` links the driver API
  (`CUDA::cuda_driver`). The build container has no driver; `find_library(cuda)`
  misses the stub because it lives in `lib64/stubs/`, and the executable link
  line does not see that directory either. Symlinking the stub into
  `/usr/local/cuda/lib64` and `/usr/lib/x86_64-linux-gnu` mirrors what a bare
  metal host has, and the real `libcuda.so.1` is injected at runtime by CDI.
* **No cuBLAS copy from the builder.** The `nvidia/cuda:13.1.0-runtime` image
  already ships `libcublas.so.13.2.0.9` / `libcublasLt.so.13.2.0.9`. The build
  asserts this instead of assuming it.
* **`LD_LIBRARY_PATH` keeps the CUDA dirs.** Overriding it to `/opt/llama`
  only would make `llama-server` fail to find `libcudart`.
* **Runtime guard, not `--version`.** `llama-server --version` cannot work at
  build time (no `libcuda.so.1` yet), so the guard checks `ldd` output and
  ignores only the driver library.

## 10. Troubleshooting the container path

| Symptom | Cause / fix |
|---|---|
| `exiting due to model loading error` right at start | model file path wrong, or empty bind mount - check `MODEL_FILE` is relative to `MODEL_DIR` |
| `allocating 21993.85 MiB ... out of memory` | full offload on a 16 GB card - set `N_CPU_MOE` |
| `HEALTHCHECK is not supported for OCI image format` | build with `podman build --format docker` |
| container `Up (starting)` forever | model load takes a few seconds; `start-period=180s` covers it |
| `permission denied` reading `/models` | SELinux; run with `--security-opt label=disable` (or relabel the mount with `:z`) |
| `docker compose up` ignores `KV_CACHE_TYPE=q4_0` | use `environment:` interpolation, not `env_file` (this repo does) |
| decode far below `docs/benchmarks.md` | experts in RAM + 16 GB card - expected |

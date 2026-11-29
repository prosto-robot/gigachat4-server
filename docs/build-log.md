# Build & run log

Record of what was actually executed, what broke, and what changed. Environment:

| Item | Value |
|---|---|
| Host | `fedora`, Fedora 44, kernel 7.2.7-200.fc44.x86_64 |
| GPU | RTX 5070 Ti, 16303 MiB, driver 615.71.09, compute cap 12.0 |
| CUDA toolkit on host | 13.4 (`/usr/local/cuda-13.4`), `nvcc` NOT on PATH |
| Container runtime | rootless Podman 5.8.7 (Docker 29.7.2 installed but the socket is root-owned, so unusable as this user) |
| NVIDIA container toolkit | 1.20.1, CDI spec at `/run/cdi/nvidia.yaml` |
| User | `llm_agent_ro` - **no sudo** (read-only allowlist only) |
| Checkout | `$HOME/workspace/gigachat4-server` |
| Weights | `$HOME/workspace/models/gigachat4` (23 253 070 016 bytes) |

## What ran, in order

1. Clone: `git clone https://github.com/prosto-robot/gigachat4-server` - clean,
   HEAD `89fcf28`.
2. `hf download ai-sage/GigaChat4-37B-A4B-GGUF` - 23.3 GB in ~10 min (~45 MB/s),
   size matches the model card exactly.
3. `podman build --format docker -t gigachat4-llamacpp:latest` - success,
   image **2.48 GB**, build ~5 min at `BUILD_PARALLEL=12`.
4. `run-container.sh` with GPU + read-only model mount - server loads and
   listens; 13639 MiB VRAM.
5. `test-container.sh` - **9/9 PASS** (health, /v1/models, arithmetic,
   reasoning + reasoning_content, tool calling, Russian, 12563-token prompt,
   decode 71 tok/s, GPU visible from the host).

## Errors found, and what was done

### 1. `scripts/03-download-model.sh` crashes under `set -euo pipefail` (real bug, fixed)

`NEED_GIB=$(( $(case "$QUANT" in ... esac) ))` — a `case` inside a command
substitution inside `$(( ))` is parsed by bash as a command word, so the file
dies before the download starts:

```
scripts/03-download-model.sh: line 40: 26: command not found
rc=127
```

This affects the whole bare-metal path on any bash, not just Fedora. Fixed by
replacing the arithmetic with a plain `case` that assigns a variable.

### 2. `scripts/01-install-deps.sh` — Fedora package list is wrong (fixed)

* `pkgconf-python3` **does not exist** on Fedora (`rpm -q --whatprovides`:
  "no package provides pkgconf-python3"). The real names are `pkgconf` /
  `pkgconf-pkg-config`.
* `python3` + `python3-pip` are correct, but `python3-devel` was never listed
  and `pip3 install --user` works without it.
* The script also tells the user to install CUDA from RPM Fusion/NVIDIA's repo,
  yet on this host the toolkit is already present at `/usr/local/cuda-13.4` and
  `02-build-llama.sh` only probes for 13.1/13.0/12.8/12.6 — it would miss 13.4.

### 3. `scripts/02-build-llama.sh` — nvcc probe list is narrow (fixed)

`/usr/local/cuda-13.4/bin/nvcc` exists here but the loop stops at 13.1/13.0.
Fix: probe `/usr/local/cuda*` with a glob instead of a hard-coded list.

### 4. `docs/hardware.md` says "16 GB does not fit" but the kit defaults to `-ngl 99` (fixed in the container path)

The bare-metal `.env.example` ships `NGL=99 N_CPU_MOE=0`. On a 16 GB card that
is fatal:

```
ggml_backend_cuda_buffer_type_alloc_buffer: allocating 21993.85 MiB on device 0: cudaMalloc failed: out of memory
llama_model_load: error loading model: unable to allocate CUDA0 buffer
```

The docs mention `--n-cpu-moe` but never give a value. Measured boundary on
RTX 5070 Ti: `N_CPU_MOE=16` -> 13639 MiB OK, `N_CPU_MOE=12` -> CUDA OOM.
The compose defaults therefore use `N_CPU_MOE=16` and `CTX=16384`.

### 5. `03-download-model.sh` never puts `hf` on PATH (fixed)

`hf` lands in `~/.local/bin`, which Fedora does not add to PATH. `load_env`
does not help, so the script fails with `required command not found: hf`
unless the caller exports PATH first.

### 6. `--webui` vs `--no-webui` — probed, not assumed

The upstream binary in the pinned commit accepts `--no-webui` (the deprecated
alias `--webui off` also works). `entrypoint.sh` uses `--no-webui` only when
the UI is off, which is the default.

### 7. `HEALTHCHECK` silently dropped by Podman (documented, fixed in README)

```
level=warning msg="HEALTHCHECK is not supported for OCI image format and will be ignored. Must use `docker` format"
```

The first build used Podman's default OCI format, so the image had no
healthcheck (confirmed via `podman inspect`: `Config.Healthcheck` was null).
Rebuilding with `--format docker` made the healthcheck real - the container
reports `Up (healthy)` and its first probe at start-period was the expected
`curl: (7) Failed to connect` before the server bound the port.

### 8. Container default port collides with an existing service (environment issue, worked around)

On this host port 8080 is already bound by `netflow2ng` (`ss -ltnp` ->
`users:(("netflow2ng",pid=2906))`), so the default `HOST_BIND=127.0.0.1:8080`
fails. Tests ran on `HOST_PORT=8090`. Nothing in the repo is wrong; the compose
default stays 8080 and `HOST_PORT` is the override.

### 9. Rootless Podman: `podman ps --format '{{.Names}}'` truncates names (test-harness bug, fixed)

My sweep script used name matching against the table output and broke out of the
readiness loop instantly, then reported "FAILED" for containers that were
actually fine. Replaced with `podman container exists`.

### 10. Recycling a container name right after `podman rm -f` can yield a stale bind mount (sweep-harness bug, fixed)

A handful of sweep runs started with an **empty** `/models` inside the new
container (`ERROR: model not found at /models/...`), while the same command on a
fresh name worked. 8 back-to-back probes on fresh names all found the file.
Mitigation in `scripts/sweep-vram.sh`: unique names, a settle delay, and a mount
check before measuring. Not a repository bug - a Podman rootless race.

### 11. Reasoning mode eats the token budget (test design, fixed)

GigaChat 4 defaults to reasoning mode. With `max_tokens: 64` the visible
`content` came back **empty** while `reasoning_content` held the answer. My
first acceptance run therefore reported a false FAIL on arithmetic, and a later
version falsely PASSed an empty long-context reply. Tests now either pass
`chat_template_kwargs.enable_thinking=false` or give real headroom, and empty
content is no longer counted as a pass.

### 12. `tokenNNN` filler is ~4.4 tokens per word, not ~2 (test design, fixed)

A "5000 words" prompt measured 23915 tokens and tripped the 16384-token context
limit with a legitimate 400:

```
request (23915 tokens) exceeds the available context size (8192 tokens), try increasing it
```

The long-context test now sizes itself from `/props` (`n_ctx`), which reported
16384 for the default config.

### 13. `03-download-model.sh` uses a hard-coded path guess for the MTP check (minor)

`command -v llama-gguf` is checked, but the tool is built as
`build-cuda/bin/llama-gguf`, never installed system-wide, so the MTP
verification silently never runs. Left as-is with a note; the MTP head is
confirmed at runtime instead (`common_speculative_init_result: creating MTP
draft context`).

### 14. `.env.example` paths are `/opt/...`, unusable without sudo (documented)

`GIGACHAT_HOME=/opt/gigachat4`, `MODEL_DIR=/opt/models/gigachat4`. On this host
`/opt` is root-owned and `touch /opt/test` fails, so the whole bare-metal path is
blocked for a non-root user. The container path avoids this entirely
(`~/.local/share/containers` storage, host-side model dir).

## Changes made to the repository

| File | Change |
|---|---|
| `scripts/03-download-model.sh` | fix `NEED_GIB` arithmetic (was a hard crash); add `PATH` hint for `hf` |
| `scripts/01-install-deps.sh` | fix Fedora package names (`pkgconf`, drop `pkgconf-python3`); install CUDA only if absent |
| `scripts/02-build-llama.sh` | probe any `/usr/local/cuda*` for `nvcc` |
| `Dockerfile` | new: multi-stage CUDA build, pinned PR commit, driver-stub symlink, no cuBLAS copy, runtime `ldd` guard |
| `entrypoint.sh` | new: env -> llama.cpp flags, `N_CPU_MOE`, KV quant, MTP |
| `docker-compose.yaml` | new: GPU reservation, read-only model mount, interpolated env knobs |
| `.env.container.example` | new: documented container defaults tuned for a 16 GB card |
| `run-container.sh` | new: plain Podman/Docker equivalent of the compose run |
| `test-container.sh` | new: acceptance tests |
| `scripts/sweep-vram.sh` | new: measured VRAM/tok-s table for `N_CPU_MOE` |
| `systemd/gigachat4.container` | new: rootless Podman quadlet |
| `README.container.md` | new: container build/run instructions and troubleshooting |
| `.gitignore` | add `.env`, build logs |

## Known limits of this run

* No sudo on the host, so `install.sh`, the systemd unit, and the package
  installs were **not** executed; they were only reviewed and fixed textually.
* The bare-metal build (`scripts/02`) was not run to completion here - the
  container build is the verified path.
* Throughput numbers are for one stream on a 16 GB card with experts in RAM;
  they are not comparable to the 8x H100 figures in `docs/benchmarks.md`.

### 15. `uninstall.sh` — new (this request)

`install.sh` created `/opt/gigachat4`, `/var/log/gigachat4`, the system account
`gigachat` (uid 962, `/usr/sbin/nologin`) and `/etc/systemd/system/gigachat4.service`
(enabled, inactive). Without an uninstaller those artefacts stay forever.
`uninstall.sh` is the mirror image, and covers the container path too.

Tested on fedora (`test-uninstall.sh`): **15/15 PASS**, no root and no
destructive step outside a throwaway prefix.

Real behaviour observed:
- `./uninstall.sh --container-only -y` as a non-root user: container and image
  removed (`Untagged ... Deleted ae54463c2fd5`), GPU dropped back to 15 MiB.
- `./uninstall.sh -y` as non-root: container side completed, privileged parts
  skipped and reported:
  `gigachat4.service (needs root)`, `/opt/gigachat4 and /var/log/gigachat4
  (needs root)`, `user gigachat (needs root)`.
- Without a TTY the confirmation prompt aborts instead of hanging (found by
  the test: `read -r -p` blocked forever under `ssh ... | tail`).

Guards verified: `/`, `/opt`, `/usr`, `/var`, `/home`, `/etc`, `/boot`, own
`$HOME`; git checkouts; directories without this project's scripts;
`--purge-model` on a directory with no `.gguf`; `userdel` on an account that
does not look like the one `install.sh` created; unknown options.

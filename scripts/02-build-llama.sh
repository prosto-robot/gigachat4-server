#!/usr/bin/env bash
# 02 - build llama.cpp with GigaChat4 support.
#
#   ./scripts/02-build-llama.sh            # CUDA build (default)
#   ./scripts/02-build-llama.sh --cpu      # CPU-only build
#
# The `gigachat4` architecture is not merged into mainline llama.cpp yet, so
# this fetches the open pull request and checks out the exact commit the model
# card was benchmarked against. If the PR has been merged by the time you read
# this, the script detects that and uses the release tag instead.
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"
load_env

BUILD_TARGETS=(llama-server llama-cli llama-bench)
CMAKE_FLAGS=(-DCMAKE_BUILD_TYPE=Release)

if [[ "${1:-}" == "--cpu" ]]; then
  CMAKE_FLAGS+=(-DGGML_CUDA=OFF -DGGML_NATIVE=ON)
  BUILD_DIR="$LLAMA_DIR/build-cpu"
  log "CPU-only build"
else
  # The CUDA toolkit installs nvcc under /usr/local/cuda-* but does not put it
  # on PATH. Probe every /usr/local/cuda* directory instead of a hard-coded
  # list - a host with 13.4 would otherwise be missed.
  if ! command -v nvcc >/dev/null 2>&1; then
    for c in /usr/local/cuda /usr/local/cuda-*; do
      if [[ -x "$c/bin/nvcc" ]]; then
        export PATH="$c/bin:$PATH"
        export CUDAHOME="$c"
        log "found nvcc at $c/bin/nvcc"
        break
      fi
    done
  fi
  command -v nvcc >/dev/null 2>&1 || die "nvcc not found. Run 01-install-deps.sh, or use --cpu."
  nvcc --version | tail -1
  CMAKE_FLAGS+=(-DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES="native")
  BUILD_DIR="${BUILD_DIR:-$LLAMA_DIR/build-cuda}"
fi

mkdir -p "$(dirname "$LLAMA_DIR")"

if [[ ! -d "$LLAMA_DIR/.git" ]]; then
  log "cloning $LLAMA_REPO"
  git clone --filter=blob:none "$LLAMA_REPO" "$LLAMA_DIR"
fi

cd "$LLAMA_DIR"

# Has the PR landed on master? If yes, plain master is enough.
if git fetch -q origin master && git merge-base --is-ancestor "$LLAMA_COMMIT" origin/master 2>/dev/null; then
  log "GigaChat4 commit $LLAMA_COMMIT is already on master - using master"
  git checkout -q master
  git pull -q --ff-only
else
  log "GigaChat4 support still in PR #$LLAMA_PR - fetching it"
  git fetch -q origin "pull/$LLAMA_PR/head:gigachat4-pr"
  git checkout -q "$LLAMA_COMMIT"
fi

log "HEAD is now: $(git rev-parse --short HEAD) - $(git log -1 --pretty=%s | cut -c1-70)"

log "configuring ($BUILD_DIR)"
cmake -S . -B "$BUILD_DIR" "${CMAKE_FLAGS[@]}"

JOBS="$(nproc)"
# On big-cores boxes (e.g. 64C/128T) ninja is fine with nproc, but cap it so the
# machine stays usable and the NVMe does not thrash.
if (( JOBS > 32 )); then JOBS=32; fi

log "building ${BUILD_TARGETS[*]} with $JOBS jobs (a few minutes)"
cmake --build "$BUILD_DIR" -j "$JOBS" --target "${BUILD_TARGETS[@]}"

BIN="$BUILD_DIR/bin/llama-server"
[[ -x "$BIN" ]] || die "build finished but $BIN is missing"

log "verifying the binary knows the gigachat4 architecture"
if strings "$BIN" | grep -qi 'gigachat4'; then
  log "OK - gigachat4 support present in $BIN"
else
  die "this build does NOT contain gigachat4 support. Check that the checkout landed on $LLAMA_COMMIT."
fi

log "done. next: ./scripts/03-download-model.sh"

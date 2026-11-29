# syntax=docker/dockerfile:1
#
# llama.cpp + GigaChat 4 (37B-A4B) with CUDA, built from scratch.
#
# GigaChat4 support is NOT in any llama.cpp release yet - it lives in upstream
# PR #32767. The exact commit the official GGUF benchmarks used is pinned below.
# Do NOT "just rebase onto master": upstream replaced recurrent rollback with
# rs_replay and --spec-type draft-mtp crashes until gigachat4 is added to that
# per-arch list.
#
# The weights are NOT baked into this image. Only the engine lives here; the
# GGUF is mounted read-only at runtime (see MODEL_DIR in .env).
#
#   podman build -t gigachat4-llamacpp:latest .
#   docker build -t gigachat4-llamacpp:latest .

ARG CUDA_VERSION=13.1.0
ARG BASE_OS=ubuntu24.04

# ---------------------------------------------------------------------------
# Stage 1 - build
# ---------------------------------------------------------------------------
FROM nvidia/cuda:${CUDA_VERSION}-devel-${BASE_OS} AS builder

ARG CUDA_VERSION
ARG LLAMA_CPP_REPO=https://github.com/ggml-org/llama.cpp.git
ARG LLAMA_CPP_PR=32767
ARG LLAMA_CPP_COMMIT=0541e50e2fd463b376a3332fd891243aa5ce9c6a
# 120 = Blackwell consumer (RTX 50xx, compute capability 12.0).
# cmake promotes it to 120a automatically. Use "native" only if the build host
# has the target GPU attached.
ARG CUDA_ARCH=120
ARG BUILD_PARALLEL=8

RUN apt-get update && apt-get install -y --no-install-recommends \
        git ca-certificates cmake build-essential libcurl4-openssl-dev \
    && rm -rf /var/lib/apt/lists/*

# ggml-cuda always links CUDA::cuda_driver (driver API: cuMemCreate/cuMemMap for
# VMM) unless GGML_CUDA_NO_VMM is set. A build container has no real driver,
# which breaks the link in two places:
#   1. find_library(cuda) misses it (the toolkit ships only a stub under
#      lib/stubs/), so ggml-cuda.so gets unresolved cu* symbols;
#   2. even after that, llama-server links libggml-cuda.so directly and ld must
#      resolve its DT_NEEDED libcuda.so.1 - with no -L to the stub directory on
#      the *executable* link line this dies with "undefined reference to
#      cuMemRelease".
# On a bare-metal host the driver package provides /usr/lib/.../libcuda.so{,.1},
# which is why the same build works outside Docker. Mirror that layout with the
# stub; the real libcuda.so.1 is injected at runtime by the NVIDIA container
# toolkit (CDI).
RUN STUB=/usr/local/cuda/lib64/stubs/libcuda.so; \
    ln -sf "$STUB" /usr/local/cuda/lib64/libcuda.so; \
    ln -sf "$STUB" /usr/lib/x86_64-linux-gnu/libcuda.so; \
    ln -sf "$STUB" /usr/lib/x86_64-linux-gnu/libcuda.so.1; \
    ldconfig

WORKDIR /src
RUN git clone ${LLAMA_CPP_REPO} llama.cpp \
    && cd llama.cpp \
    && git fetch --depth 1 origin pull/${LLAMA_CPP_PR}/head \
    && git checkout ${LLAMA_CPP_COMMIT} \
    && git log --oneline -1

WORKDIR /src/llama.cpp
RUN cmake -S . -B build \
        -DCMAKE_BUILD_TYPE=Release \
        -DGGML_CUDA=ON \
        -DCMAKE_CUDA_ARCHITECTURES=${CUDA_ARCH} \
        -DLLAMA_CURL=ON \
        -DLLAMA_USE_PREBUILT_UI=OFF \
    && cmake --build build --config Release --parallel ${BUILD_PARALLEL} \
        --target llama-server

# ---------------------------------------------------------------------------
# Stage 2 - runtime (slim; no toolchain, no sources)
# ---------------------------------------------------------------------------
FROM nvidia/cuda:${CUDA_VERSION}-runtime-${BASE_OS} AS runtime

ARG CUDA_VERSION

RUN apt-get update && apt-get install -y --no-install-recommends \
        libgomp1 libcurl4 zlib1g libzstd1 ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

# llama.cpp builds shared libs next to the binary - take all of them.
# Flattened into /opt/llama so the binary is /opt/llama/llama-server and the
# .so files sit on LD_LIBRARY_PATH below.
COPY --from=builder /src/llama.cpp/build/bin/ /opt/llama/

# The runtime image already ships cudart + cuBLAS + cuBLASLt under
# /usr/local/cuda/lib64 (checked on nvidia/cuda:13.1.0-runtime-ubuntu24.04:
# libcublas.so.13.2.0.9 and libcublasLt.so.13.2.0.9 are present), so nothing
# needs to be copied from the builder. Verify, do not assume.
RUN ldconfig -p | grep -E 'libcublasLt\.so|libcudart\.so' || \
    { echo 'ERROR: cuBLAS/cudart missing in the runtime image' >&2; exit 1; }

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh && ldconfig

# Keep the CUDA lib dirs from the base image: dropping them makes
# llama-server fail to find cudart at runtime.
ENV LD_LIBRARY_PATH=/opt/llama:/usr/local/lib:/usr/local/cuda/lib64:/usr/local/nvidia/lib64
ENV MODEL_DIR=/models
ENV PORT=8080

# Fail the build, not the container, if the binary path is wrong or a library
# was not copied. libcuda.so.1 is excluded on purpose: the driver library is
# injected by the NVIDIA container toolkit at runtime and cannot exist at build
# time, so "llama-server --version" is not a usable smoke test here.
RUN test -x /opt/llama/llama-server; \
    missing=$(ldd /opt/llama/llama-server | awk '/not found/{print $1}' | grep -v '^libcuda\.so' || true); \
    if [ -n "$missing" ]; then echo "ERROR: unresolved libraries: $missing" >&2; exit 1; fi; \
    echo "runtime libs OK"

EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=10s --start-period=180s --retries=3 \
    CMD curl -fsS "http://127.0.0.1:${PORT}/health" || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

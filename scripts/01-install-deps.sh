#!/usr/bin/env bash
# 01 - install build dependencies (Debian/Ubuntu and RHEL/Fedora families).
#
#   sudo ./scripts/01-install-deps.sh
#
# Installs: compiler toolchain, cmake, git, curl, and the CUDA toolkit needed
# to build llama.cpp with GGML_CUDA=ON. The NVIDIA *driver* is NOT installed
# here - install it separately, it must match your kernel.
#
# Note: the CUDA toolkit is only needed for GPU inference. On a CPU-only box
# run with --cpu and skip CUDA entirely.
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"

WANT_CPU=0
if [[ "${1:-}" == "--cpu" ]]; then WANT_CPU=1; fi

if have_gpu; then
  log "NVIDIA GPU detected: $(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null | head -1)"
  log "driver: $(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -1)"
else
  warn "no NVIDIA GPU visible - building CPU-only unless you install a driver"
  WANT_CPU=1
fi

if [[ -f /etc/os-release ]]; then
  # shellcheck disable=SC1091
  source /etc/os-release
  ID_LIKE="${ID_LIKE:-}"
else
  die "cannot detect the OS (/etc/os-release missing)"
fi

log "distro: $ID ${VERSION_ID:+$VERSION_ID}"

BASE_PKGS=(build-essential cmake git curl libcurl4-openssl-dev libomp-dev pkg-config python3 python3-pip)

case "$ID $ID_LIKE" in
  *debian*|*ubuntu*)
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y "${BASE_PKGS[@]}"
    if [[ $WANT_CPU -eq 0 ]]; then
      # cuda-toolkit-13-1 lives in Ubuntu's multiverse; no NVIDIA apt repo needed.
      # nvcc is NOT added to PATH by the package - see 02-build-llama.sh.
      apt-get install -y cuda-toolkit-13-1 || {
        warn "cuda-toolkit-13-1 unavailable, trying nvidia-cuda-toolkit"
        apt-get install -y nvidia-cuda-toolkit
      }
    fi
    ;;
  *fedora*|*rhel*|*centos*)
    # NOTE: `pkgconf-python3` does not exist on Fedora (verified: rpm -q
    # --whatprovides pkgconf-python3 -> "no package provides pkgconf-python3").
    # The correct providers are pkgconf / pkgconf-pkg-config. Same for the
    # Debian side: pkg-config is fine.
    dnf install -y gcc gcc-c++ make cmake git curl libcurl-devel libomp-devel \
                   pkgconf pkgconf-pkg-config python3 python3-pip
    if [[ $WANT_CPU -eq 0 ]]; then
      dnf install -y nvtop 2>/dev/null || true
      # The toolkit may already be present (e.g. /usr/local/cuda-13.4). Only
      # point at a repo when nvcc is genuinely missing.
      if ! command -v nvcc >/dev/null 2>&1 && ! compgen -G '/usr/local/cuda*/bin/nvcc' >/dev/null; then
        warn "nvcc not found. On Fedora install the CUDA toolkit from RPM Fusion"
        warn "or NVIDIA's repo, e.g. 'sudo dnf install cuda-toolkit-13-1'."
      fi
    fi
    ;;
  *)
    die "unsupported distro '$ID'. Install manually: gcc/g++, cmake >= 3.22, git, libcurl, CUDA toolkit."
    ;;
esac

log "installing the huggingface_hub CLI (needed by 03-download-model.sh)"
# PEP-668 externally-managed systems reject a plain --user install.
pip3 install --user --break-system-packages -q "huggingface_hub[cli]" 2>/dev/null \
  || pip3 install --user -q "huggingface_hub[cli]" \
  || warn "pip install failed - install 'hf' manually"

log "done."
log "next: ./scripts/02-build-llama.sh"

#!/usr/bin/env bash
# Shared helpers for gigachat4-server scripts. Sourced, not executed.
# shellcheck shell=bash

set -euo pipefail

C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'; C_OFF=$'\033[0m'

log()  { printf '%s[gigachat4]%s %s\n' "$C_GRN" "$C_OFF" "$*"; }
warn() { printf '%s[gigachat4] WARN:%s %s\n' "$C_YEL" "$C_OFF" "$*"; }
die()  { printf '%s[gigachat4] ERROR:%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

# Resolve the repo root from wherever this file lives.
REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

# Load configuration.
#
# Precedence, highest first:
#   1. variables already present in the environment  (e.g. CTX=8192 ./04-run.sh)
#   2. $GIGACHAT_ENV, or <repo>/.env if it exists
#   3. <repo>/.env.example as a last-resort fallback
#
# Implementation: source the chosen file in a subshell, then import only the
# variables the caller has not already set. This keeps a checked-in example
# file from silently overriding a deliberate one-off override.
load_env() {
  local env_file="${GIGACHAT_ENV:-$REPO_ROOT/.env}"
  local src

  if [[ -f "$env_file" ]]; then
    src="$env_file"
    log "config: $env_file"
  else
    src="$REPO_ROOT/.env.example"
    warn "no .env at $env_file - falling back to .env.example"
    warn "run: cp .env.example .env, then edit it (set API_KEY before exposing the port)"
  fi

  [[ -f "$src" ]] || die "config file not found: $src"

  local kv name
  # SC1090: the config file is user-supplied by design.
  # SC2163: exporting the whole KEY=VALUE pair is intentional.
  # shellcheck disable=SC1090,SC2163
  while IFS= read -r kv; do
    name="${kv%%=*}"
    [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    if [[ -z "${!name+set}" ]]; then
      export "$kv"
    fi
  done < <(set -a; source "$src" >/dev/null 2>&1; env | grep -E '^[A-Za-z_][A-Za-z0-9_]*=' || true)

  export REPO_ROOT
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

# True when API_KEY holds a real value rather than a documentation placeholder.
is_real_key() {
  [[ -n "${API_KEY:-}" ]] || return 1
  case "${API_KEY,,}" in
    change-me*|replace-me*|changeme*|your-*|example*|none|null|placeholder*) return 1 ;;
  esac
  return 0
}

# True when the llama-server binary documents the given flag. llama.cpp has
# renamed speculative-decoding options across revisions, and the GigaChat4
# support is an unmerged PR, so probe the binary instead of assuming.
supports_flag() {
  local bin="$1" flag="$2"
  [[ -x "$bin" ]] || return 1
  "$bin" --help 2>&1 | grep -qF -- "$flag"
}

# True when an NVIDIA GPU is visible.
have_gpu() { command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; }

# Free space on the filesystem that holds (or will hold) $1, in whole GiB.
free_gib() {
  local probe="$1"
  while [[ ! -e "$probe" && "$probe" != "/" ]]; do
    probe="$(dirname -- "$probe")"
  done
  df -BG --output=avail "$probe" 2>/dev/null | tail -1 | tr -dc '0-9'
}

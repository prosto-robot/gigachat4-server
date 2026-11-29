#!/usr/bin/env bash
# Secret / privacy scanner. Run before every push.
#
#   ./tools/secret-scan.sh            # scan tracked files in the working tree
#   ./tools/secret-scan.sh --staged   # scan what is about to be committed
#
# Looks for: credential-shaped strings, private keys, and anything that would
# leak a private environment - usernames, home directories, internal hostnames,
# RFC1918 addresses, MAC addresses, serial numbers.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

MODE="${1:-tree}"
FAIL=0
SELF="tools/secret-scan.sh"

list_files() {
  if [[ "$MODE" == "--staged" ]]; then
    git diff --cached --name-only --diff-filter=ACM 2>/dev/null
  else
    git ls-files 2>/dev/null || find . -type f -not -path './.git/*'
  fi
}

FILES="$(list_files | sed 's|^\./||' | grep -v -x "$SELF" || true)"
if [[ -z "$FILES" ]]; then
  echo "nothing to scan"
  exit 0
fi

# scan <label> <ERE pattern> [extra grep args...]
# Patterns are matched case-insensitively by default; pass -i off via -s to
# make it case-sensitive where a case-sensitive match matters.
scan() {
  local label="$1" pattern="$2"; shift 2
  local hits
  hits="$(echo "$FILES" | xargs grep -nIiE "$@" -e "$pattern" 2>/dev/null || true)"
  # Drop obvious placeholders - they are documentation, not leaks.
  hits="$(echo "$hits" | grep -viE 'replace-me|your[-_]?token|your[-_]?key|example|changeme|redacted|<[^>]*>' || true)"
  if [[ -n "${hits//[[:space:]]/}" ]]; then
    echo
    echo "FAIL  $label"
    echo "$hits" | head -20 | sed 's/^/      /'
    FAIL=1
  else
    echo "ok    $label"
  fi
}

echo "scanning $(echo "$FILES" | wc -l) files ($MODE)"
echo "----------------------------------------------------------------"

# --- credentials -----------------------------------------------------------
scan "GitHub token (ghp_/gho_/ghu_/ghs_/ghr_)"      '\bgh[pousr]_[A-Za-z0-9]{20,}'
scan "GitHub fine-grained token"                    'github_pat_[A-Za-z0-9_]{20,}'
scan "OpenAI-style key"                             '\bsk-[A-Za-z0-9_-]{16,}'
scan "AWS access key id"                            '\bAKIA[0-9A-Z]{16}\b'
scan "Slack token"                                  '\bxox[baprs]-[A-Za-z0-9-]{10,}'
scan "Hugging Face token"                           '\bhf_[A-Za-z0-9]{20,}'
scan "Google API key"                               '\bAIza[0-9A-Za-z_-]{30,}'
scan "private key block"                            'BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY'
scan "hard-coded bearer value"                      'authorization: ?bearer ?[a-z0-9._-]{20,}'
scan "credential assignment with a literal value"   '(password|passwd|secret|token|api_?key)[[:space:]]*[:=][[:space:]]*[A-Za-z0-9/+_.-]{16,}'

# --- private environment ---------------------------------------------------
scan "home directory of a real user"   '/home/[a-z][a-z0-9._-]{2,}/'
scan "Windows user path"               '[A-Za-z]:.Users.'
scan "RFC1918 / LAN address"           '\b(10\.[0-9]{1,3}|192\.168\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]{1,3}\.[0-9]{1,3}\b'
scan "MAC address"                     '\b([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b'
scan "internal .lan/.local hostname"   '\b[a-z0-9-]+\.(lan|local|internal|corp)\b'
scan "serial-number-shaped string"     '\b[A-Z]{2}[0-9]{6,8}\b'
scan "cloud / object storage URL"      '(s3\.amazonaws\.com|gs://|azureedge\.net|drive\.google\.com)'

echo "----------------------------------------------------------------"
if [[ $FAIL -eq 0 ]]; then
  echo "CLEAN - no secrets or private paths found"
  exit 0
else
  echo "FOUND PROBLEMS - fix them before pushing"
  echo "note: a hit inside a doc example is acceptable only if it is obviously fake"
  exit 1
fi

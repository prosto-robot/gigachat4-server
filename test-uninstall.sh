#!/bin/bash
# Safe test harness for uninstall.sh.
#
# Nothing here touches /opt, /var/log, real systemd units or the real image:
# destructive cases run in a throwaway HOME/prefix, and privileged cases are
# only exercised in --dry-run or as a non-root user. Every invocation is
# non-interactive (with -y or --dry-run), because uninstall.sh refuses to
# prompt when stdin is not a TTY.
set -uo pipefail
REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SB=$(mktemp -d /tmp/gc-uninstall-test.XXXXXX)
echo "sandbox: $SB"

pass=0; fail=0
ok()  { echo "PASS  $*"; pass=$((pass+1)); }
bad() { echo "FAIL  $*"; fail=$((fail+1)); }

run() {  # run <extra args...> with HOME + overrides
  ( cd "$REPO" && HOME="$SB" INSTALL_DIR="${INSTALL_DIR:-$SB/inst}" \
      LOG_DIR="${LOG_DIR:-$SB/logs}" MODEL_DIR="${MODEL_DIR:-$SB/models}" \
      timeout 60 ./uninstall.sh "$@" 2>&1 )
}

# --- 1. dry-run: no observable change to the target paths -------------------
before=$(find "$SB/inst" "$SB/logs" "$SB/models" 2>/dev/null | sort)
out=$(run --dry-run); rc=$?
after=$(find "$SB/inst" "$SB/logs" "$SB/models" 2>/dev/null | sort)
if [ "$rc" -eq 0 ] && [ "$before" = "$after" ]; then ok "dry-run: rc=0, targets unchanged"; else bad "dry-run changed targets (rc=$rc)"; fi

# --- 2. unrelated directory is refused ------------------------------------
mkdir -p "$SB/inst"
echo x > "$SB/inst/unrelated.txt"
out=$(run --dry-run)
if echo "$out" | grep -q "does not contain the gigachat4 scripts"; then ok "guard: unrelated dir flagged"; else bad "guard: unrelated dir not flagged"; fi
rm -rf "$SB/inst"

# --- 3. refuses root-ish paths --------------------------------------------
out=$(cd "$REPO" && INSTALL_DIR=/opt MODEL_DIR="$SB/models" timeout 60 ./uninstall.sh --dry-run 2>&1)
echo "$out" | grep -q "refusing to remove /opt" && ok "guard: refuses /opt" || bad "guard: /opt not refused"
out=$(cd "$REPO" && INSTALL_DIR=/usr MODEL_DIR="$SB/models" timeout 60 ./uninstall.sh --dry-run 2>&1)
echo "$out" | grep -q "refusing to remove /usr" && ok "guard: refuses /usr" || bad "guard: /usr not refused"

# --- 4. a git checkout is refused ----------------------------------------
mkdir -p "$SB/inst/.git" "$SB/inst/scripts"
touch "$SB/inst/scripts/lib.sh"
out=$(run --dry-run)
echo "$out" | grep -q "looks like a git checkout" && ok "guard: refuses a .git tree" || bad "guard: .git tree not refused"
rm -rf "$SB/inst/.git" "$SB/inst/scripts"

# --- 5. --purge-model refuses a GGUF-less directory ----------------------
mkdir -p "$SB/models/empty"
out=$(run --container-only --purge-model --dry-run)
echo "$out" | grep -q "holds no .gguf files" && ok "guard: no-.gguf model dir left alone" || bad "guard: no-.gguf dir not protected"

# --- 6. without a TTY the prompt aborts instead of hanging ----------------
out=$(cd "$REPO" && INSTALL_DIR="/tmp/gc-does-not-exist" LOG_DIR="/tmp/gc-nologs" \
      MODEL_DIR="$SB/models" timeout 30 ./uninstall.sh --system-only 2>&1); rc=$?
if [ "$rc" -ne 0 ] && echo "$out" | grep -q "no TTY"; then ok "guard: no-TTY prompt aborts (rc=$rc)"; else bad "no-TTY prompt did not abort (rc=$rc)"; fi
out=$(cd "$REPO" && INSTALL_DIR="/tmp/gc-does-not-exist" LOG_DIR="/tmp/gc-nologs" \
      MODEL_DIR="$SB/models" timeout 30 ./uninstall.sh --system-only -y 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "-y bypasses the prompt" || bad "-y still failed (rc=$rc)"

# --- 7. non-root: privileged steps are skipped, not hard-failing ---------
out=$(run -y); rc=$?
if [ "$rc" -eq 0 ] && echo "$out" | grep -q "privileged steps were skipped"; then ok "non-root: skips privileged steps, rc=0"; else bad "non-root run failed (rc=$rc)"; fi

# --- 8. non-root container-only is allowed -------------------------------
out=$(run --container-only --dry-run); rc=$?
[ "$rc" -eq 0 ] && ok "container-only allowed without root" || bad "container-only blocked without root (rc=$rc)"

# --- 9. unknown option ---------------------------------------------------
out=$(cd "$REPO" && timeout 30 ./uninstall.sh --nonsense 2>&1); rc=$?
if [ "$rc" -ne 0 ] && echo "$out" | grep -q "unknown option"; then ok "guard: unknown option rejected"; else bad "unknown option accepted"; fi

# --- 10. --help ----------------------------------------------------------
out=$(cd "$REPO" && timeout 30 ./uninstall.sh --help 2>&1); rc=$?
[ "$rc" -eq 0 ] && echo "$out" | grep -q -- "--purge-model" && ok "--help lists options" || bad "--help broken (rc=$rc)"

# --- 11. the repo .env is backed up (mode 600) ---------------------------
if [ -e "$REPO/.env" ]; then
  mkdir -p "$SB/home"
  ( cd "$REPO" && HOME="$SB/home" ./uninstall.sh --container-only --keep-image -y >/dev/null 2>&1 )
  bak=$(ls "$SB/home"/gigachat4-env-backup.* 2>/dev/null | head -1)
  if [ -n "$bak" ]; then
    mode=$(stat -c %a "$bak")
    [ "$mode" = "600" ] && ok "repo .env backed up, mode 600" || bad "backup mode $mode"
  else
    bad "no .env backup written"
  fi
else
  echo "SKIP  repo .env backup: no $REPO/.env"
fi

# --- 12. MODEL_DIR discovered from the installed .env -------------------
mkdir -p "$SB/inst2/scripts" "$SB/fake-weights"
touch "$SB/inst2/scripts/lib.sh"
printf 'MODEL_DIR=%s\nAPI_KEY=abc\n' "$SB/fake-weights" > "$SB/inst2/.env"
out=$(cd "$REPO" && HOME="$SB" INSTALL_DIR="$SB/inst2" timeout 60 ./uninstall.sh --container-only --dry-run 2>&1)
echo "$out" | grep -q "$SB/fake-weights" && ok "MODEL_DIR resolved from installed .env" || bad "MODEL_DIR not resolved"

# --- 13. fallback when nothing carries MODEL_DIR ------------------------
mkdir -p "$SB/inst3/scripts"
touch "$SB/inst3/scripts/lib.sh"
out=$(cd "$REPO" && HOME="$SB" INSTALL_DIR="$SB/inst3" timeout 60 ./uninstall.sh --container-only --dry-run 2>&1)
echo "$out" | grep -q "workspace/models/gigachat4" && ok "MODEL_DIR falls back to the HOME default" || bad "MODEL_DIR fallback missing"

rm -rf "$SB"
echo "=================================================================="
echo "PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ] || exit 1

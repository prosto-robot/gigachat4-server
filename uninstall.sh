#!/usr/bin/env bash
# One-shot uninstaller: the mirror image of install.sh.
#
#   sudo ./uninstall.sh              # remove service + directories, keep weights
#   sudo ./uninstall.sh --purge-model # also delete the 23 GB GGUF tree
#   ./uninstall.sh --dry-run         # print the plan, change nothing (no root)
#
# Removes what install.sh created, and also what the container path created
# (run-container.sh / docker compose / the quadlet):
#
#   - gigachat4.service  : stopped, disabled, unit file deleted, state reset
#   - gigachat4 quadlet  : user-scope unit removed (if installed)
#   - gigachat4 container: removed (rootless as SUDO_USER, and rootful)
#   - the container image (unless --keep-image)
#   - $INSTALL_DIR and $LOG_DIR
#   - the service user created by install.sh (unless --keep-user)
#
# Deliberately KEPT by default: the GGUF weights (~23 GB, expensive to
# re-download) and a chmod 600 backup of .env with the API key.
#
# Idempotent: running it twice is fine; the second run just reports "nothing
# to do". Nothing here touches other inference services or other Podman images.
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/scripts/lib.sh"

# --- configuration (same names as install.sh) --------------------------------
SERVICE_USER="${SERVICE_USER:-gigachat}"
INSTALL_DIR="${INSTALL_DIR:-/opt/gigachat4}"
LOG_DIR="${LOG_DIR:-/var/log/gigachat4}"
IMAGE="${IMAGE:-localhost/gigachat4-llamacpp:latest}"
CONTAINER_NAME="${CONTAINER_NAME:-gigachat4}"

# --- flags -------------------------------------------------------------------
DRY="${DRY:-0}"
ASSUME_YES=0
KEEP_LOGS=0
KEEP_USER=0
KEEP_IMAGE=0
PURGE_MODEL=0
PRUNE_CACHE=0
FORCE_DIR=0
FORCE_USER=0
MODE=all
ENV_BACKUP_DIR=/root

usage() {
  cat <<'EOF'
Usage: sudo ./uninstall.sh [options]

Removes the gigachat4 service, its directories, its containers and (unless
kept) the container image. The GGUF weights are kept unless --purge-model.

Options
  -y, --yes            do not ask for confirmation
  -n, --dry-run        print the plan and change nothing (no root needed)
  -h, --help           show this help
      --system-only    bare-metal systemd install only
      --container-only container / image / quadlet only
      --keep-logs      keep LOG_DIR
      --keep-user      keep the service user
      --keep-image     keep the container image
      --purge-model    also delete MODEL_DIR (the ~23 GB weights)
      --prune-cache    podman system prune after removing the image
      --force-dir      delete INSTALL_DIR even if it does not look like ours
      --force-user     delete the user even if it looks like a real account
      --env-backup DIR write the .env backup to DIR (default /root)

Environment overrides: SERVICE_USER, INSTALL_DIR, LOG_DIR, MODEL_DIR, IMAGE,
CONTAINER_NAME, CONTAINER_USER, DRY=1
EOF
}

while (($#)); do
  case "$1" in
    -y|--yes)          ASSUME_YES=1 ;;
    -n|--dry-run)      DRY=1 ;;
    -h|--help)         usage; exit 0 ;;
    --system-only)     MODE=system ;;
    --container-only)  MODE=container ;;
    --keep-logs)       KEEP_LOGS=1 ;;
    --keep-user)       KEEP_USER=1 ;;
    --keep-image)      KEEP_IMAGE=1 ;;
    --purge-model)     PURGE_MODEL=1 ;;
    --prune-cache)     PRUNE_CACHE=1 ;;
    --force-dir)       FORCE_DIR=1 ;;
    --force-user)      FORCE_USER=1 ;;
    --env-backup)
      [[ -n "${2:-}" ]] || die "--env-backup needs a directory"
      ENV_BACKUP_DIR="$2"; shift ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
  shift
done

# --- helpers -----------------------------------------------------------------
say() { printf '  %s\n' "$*"; }

# In dry-run mode we still want the guards to fire, but we cannot inspect
# directories we do not own and must not abort the whole plan for a missing
# root. These helpers make a dry-run "pretend to have root".
pretend_root() { ((DRY)); }

# Read a single knob out of an env file, without sourcing it.
env_get() {
  local file="$1" key="$2"
  [[ -r "$file" ]] || return 1
  grep -m1 -E "^${key}=" "$file" 2>/dev/null | cut -d= -f2- || return 1
}

# MODEL_DIR is not known until we read an env file. install.sh does not
# persist it anywhere else, so look in the installed tree and the checkout.
resolve_model_dir() {
  [[ -n "${MODEL_DIR:-}" ]] && return 0
  local v
  v="$(env_get "$INSTALL_DIR/.env" MODEL_DIR || true)"
  [[ -z "$v" ]] && v="$(env_get "$HERE/.env" MODEL_DIR || true)"
  [[ -z "$v" ]] && v="$HOME/workspace/models/gigachat4"
  MODEL_DIR="$v"
}
resolve_model_dir

# Run a command, or only print it in dry-run mode.
do_cmd() {
  local desc="$1"; shift
  if ((DRY)); then
    say "[dry-run] $desc"
    say "          $*"
    return 0
  fi
  log "$desc"
  "$@"
}

# Run a shell snippet, or only print it.
do_shell() {
  local desc="$1" script="$2"
  if ((DRY)); then
    say "[dry-run] $desc"
    printf '          %s\n' "$script"
    return 0
  fi
  log "$desc"
  bash -euo pipefail -c "$script"
}

# Podman may be rootless. When running as root via sudo, act as the caller;
# when already non-root, that caller is us.
if [[ -n "${CONTAINER_USER:-}" ]]; then
  :
elif [[ $EUID -ne 0 ]]; then
  CONTAINER_USER="$(id -un)"
else
  CONTAINER_USER="${SUDO_USER:-}"
fi
podman_as() {
  if [[ -n "$CONTAINER_USER" && "$CONTAINER_USER" != "$(id -un)" ]] && id -u "$CONTAINER_USER" >/dev/null 2>&1; then
    sudo -u "$CONTAINER_USER" podman "$@"
  else
    podman "$@"
  fi
}
podman_present() { command -v podman >/dev/null 2>&1; }
# In dry-run mode, do not touch podman at all: even `podman container exists`
# initialises rootless storage under $HOME, which would make --dry-run
# non-observable.
has_container() { ((DRY)) && return 1; podman_present && podman_as container exists "$CONTAINER_NAME" >/dev/null 2>&1; }
has_image() { ((DRY)) && return 1; podman_present && podman_as image exists "$IMAGE" >/dev/null 2>&1; }
has_unit() {
  # list-unit-files indents its output, so do not anchor the pattern.
  systemctl list-unit-files gigachat4.service 2>/dev/null | grep -qE 'gigachat4\.service' \
    || systemctl list-unit-files 2>/dev/null | grep -qE 'gigachat4\.service'
}
looks_like_ours() {
  local d="$1"
  [[ -e "$d/scripts/lib.sh" || -e "$d/scripts/04-run.sh" || -e "$d/.env.example" ]]
}

# --- preflight ---------------------------------------------------------------
# Root is needed only for the privileged parts: the unit file in
# /etc/systemd, /opt, /var/log and userdel. Everything else is done as the
# caller. Privileged steps are skipped loudly rather than aborting the whole
# run, so a rootless install can still be cleaned up.
HAVE_ROOT=0
if [[ $EUID -eq 0 ]]; then HAVE_ROOT=1; fi
SKIPPED=()
if ((EUID == 0)) && [[ -n "${SUDO_USER:-}" ]]; then
  warn "running as root via sudo; rootless Podman state belongs to $SUDO_USER and is handled as that user"
fi

# Never allow a destructive target that is obviously not ours.
assert_not_root_path() {
  local d="$1"
  case "$d" in
    ""|"/"|"/opt"|"/usr"|"/var"|"/home"|"/etc"|"/boot")
      die "refusing to remove $d - that is not an install directory" ;;
  esac
  if [[ "$d" == "$HOME" || "$d" == "$HOME/" ]]; then
    die "refusing to remove your home directory: $d"
  fi
}

log "plan: mode=$MODE user=$SERVICE_USER dir=$INSTALL_DIR logs=$LOG_DIR model=$MODEL_DIR"
((DRY)) && warn "DRY RUN - nothing will be changed"

# One confirmation covers the whole plan.
if ((!DRY && !ASSUME_YES)); then
  printf '\nRemove: %s, %s, container+image "gigachat4", user "%s".\n' \
    "$INSTALL_DIR" "$LOG_DIR" "$SERVICE_USER"
  printf 'Weights at %s are kept%s.\n' "$MODEL_DIR" "$( ((PURGE_MODEL)) && echo ' - EXCEPT --purge-model was given' || echo '')"
  # Without a TTY (piped, CI, nohup) reading would block forever, so abort
  # instead of hanging.
  if [[ ! -t 0 ]]; then
    die "no TTY for the confirmation prompt - re-run with -y/--yes, or --dry-run"
  fi
  read -r -p 'Continue? [y/N] ' ans
  [[ "$ans" == "y" || "$ans" == "Y" || "$ans" == "yes" ]] || die "aborted"
fi

# --- 1. systemd service -------------------------------------------------------
if [[ "$MODE" == "all" || "$MODE" == "system" ]]; then
  log "section: systemd unit"
  if ((HAVE_ROOT == 0)) && ! pretend_root; then
    warn "not root - skipping unit removal; run 'sudo ./uninstall.sh' to finish it"
    SKIPPED+=("gigachat4.service (needs root)")
  elif ! pretend_root; then
    if has_unit; then
      do_cmd "stop gigachat4.service" systemctl stop gigachat4.service || warn "stop failed"
      do_cmd "disable gigachat4.service" systemctl disable gigachat4.service || warn "disable failed"
    else
      log "gigachat4.service is not installed"
    fi

    for u in /etc/systemd/system/gigachat4.service \
             /usr/lib/systemd/system/gigachat4.service \
             /etc/systemd/system/gigachat4.service.d; do
      if [[ -e "$u" ]]; then
        do_cmd "remove $u" rm -rf -- "$u"
      fi
    done

    do_cmd "reload the unit database" systemctl daemon-reload || warn "daemon-reload failed"
    do_cmd "clear failed state" systemctl reset-failed gigachat4.service || true
  fi
fi

# --- 2. containers / quadlet --------------------------------------------------
if [[ "$MODE" == "all" || "$MODE" == "container" ]]; then
  log "section: containers and image"
  if ! podman_present; then
    warn "podman not installed - skipping containers"
  else
    # User-scope quadlet (rootless) and its generated unit.
    if [[ -n "$CONTAINER_USER" ]] && id -u "$CONTAINER_USER" >/dev/null 2>&1; then
      qdir="$(sudo -u "$CONTAINER_USER" sh -c 'printf %s "${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd"' 2>/dev/null || true)"
      qunit="$qdir/gigachat4.container"
      if [[ -n "$qdir" && -e "$qunit" ]]; then
        do_shell "stop and remove the user quadlet" \
          "sudo -u '$CONTAINER_USER' systemctl --user stop gigachat4.service 2>/dev/null || true
           rm -f -- '$qunit'
           sudo -u '$CONTAINER_USER' systemctl --user daemon-reload 2>/dev/null || true
           rm -f -- '${XDG_RUNTIME_DIR:-}'/systemd/generator/gigachat4.service 2>/dev/null || true"
      fi
    else
      warn "no CONTAINER_USER resolved; rootless quadlets are not visible from root"
    fi

    if has_container; then
      do_cmd "remove container $CONTAINER_NAME" podman_as rm -f "$CONTAINER_NAME" || warn "container removal failed"
    else
      log "container $CONTAINER_NAME not found"
    fi

    # A rootful container with the same name can exist next to the rootless one.
    if ((EUID == 0)) && podman container exists "$CONTAINER_NAME" >/dev/null 2>&1; then
      do_cmd "remove rootful container $CONTAINER_NAME" podman rm -f "$CONTAINER_NAME" || warn "rootful removal failed"
    fi

    if ((!KEEP_IMAGE)); then
      if has_image; then
        do_cmd "remove image $IMAGE" podman_as rmi "$IMAGE" || warn "image removal failed"
      else
        log "image $IMAGE not found"
      fi
    else
      log "keeping image $IMAGE"
    fi

    if ((PRUNE_CACHE)); then
      do_cmd "prune podman build cache (also affects other images)" podman_as system prune -f || warn "prune failed"
    fi
  fi
fi

# --- 3. .env backup -----------------------------------------------------------
# The API key is the only unrecoverable thing here, so back it up before the
# directory (or the repo checkout's own .env) disappears.
log "section: configuration"
env_backup_one() {
  local src="$1"
  [[ -r "$src" ]] || { warn "cannot read $src (permission) - skipping backup"; return 0; }
  if ((DRY)); then
    say "[dry-run] back up $src to $ENV_BACKUP_DIR/gigachat4-env-backup.<timestamp> (chmod 600)"
    return 0
  fi
  mkdir -p -- "$ENV_BACKUP_DIR"
  local stamp bak
  stamp="$(date +%Y%m%d-%H%M%S)"
  bak="$ENV_BACKUP_DIR/gigachat4-env-backup.$stamp"
  install -m 600 -- "$src" "$bak"
  log "saved API key/config from $src to $bak (mode 600)"
  local key
  key="$(grep -m1 -E '^API_KEY=' "$bak" | cut -d= -f2- || true)"
  if [[ -n "$key" ]]; then
    warn "API_KEY was: $key"
    warn "keep it if clients still need it; nothing serves it any more"
  fi
}

# Default backup location: root can use /root; a normal user needs $HOME.
if [[ "$ENV_BACKUP_DIR" == "/root" ]] && ((EUID != 0)); then
  ENV_BACKUP_DIR="$HOME"
fi

backed=0
if [[ -e "$INSTALL_DIR/.env" ]]; then env_backup_one "$INSTALL_DIR/.env"; backed=1; fi
if [[ -e "$HERE/.env" ]]; then env_backup_one "$HERE/.env"; backed=1; fi
((backed)) || log "no .env files found to back up"

# --- 4. directories -----------------------------------------------------------
if [[ "$MODE" == "all" || "$MODE" == "system" ]]; then
  log "section: directories"
  if ((HAVE_ROOT == 0)) && ! pretend_root; then
    warn "not root - skipping directory removal (needs root to delete files owned by $SERVICE_USER)"
    SKIPPED+=("$INSTALL_DIR and $LOG_DIR (needs root)")
  elif [[ -e "$INSTALL_DIR" ]]; then
    assert_not_root_path "$INSTALL_DIR"
    if [[ -d "$INSTALL_DIR/.git" ]]; then
      ((FORCE_DIR)) || die "$INSTALL_DIR looks like a git checkout - refusing. Use --force-dir if you really mean it."
    fi
    if ! looks_like_ours "$INSTALL_DIR"; then
      warn "$INSTALL_DIR does not contain the gigachat4 scripts - it may be something else"
      ((FORCE_DIR)) || die "refusing to delete $INSTALL_DIR without --force-dir"
    fi
    do_cmd "remove installed tree $INSTALL_DIR" rm -rf -- "$INSTALL_DIR"
  else
    log "$INSTALL_DIR already gone"
  fi

  if ((HAVE_ROOT == 0)) && ! pretend_root; then
    : # already reported above
  elif ((KEEP_LOGS)); then
    log "keeping logs in $LOG_DIR"
  elif [[ -e "$LOG_DIR" ]]; then
    do_cmd "remove log directory $LOG_DIR" rm -rf -- "$LOG_DIR"
  else
    log "$LOG_DIR already gone"
  fi
fi

# --- 5. model weights ---------------------------------------------------------
if ((PURGE_MODEL)); then
  log "section: model weights"
  if [[ -e "$MODEL_DIR" ]]; then
    # Only delete a tree that actually holds a GigaChat GGUF.
    if compgen -G "$MODEL_DIR/**/*.gguf" >/dev/null 2>&1 || compgen -G "$MODEL_DIR/*.gguf" >/dev/null 2>&1; then
      do_cmd "remove weights $MODEL_DIR" rm -rf -- "$MODEL_DIR"
    else
      warn "$MODEL_DIR holds no .gguf files - leaving it alone"
    fi
  else
    log "$MODEL_DIR already gone"
  fi
else
  log "keeping weights in $MODEL_DIR (use --purge-model to delete ~23 GB)"
fi

# --- 6. service user ----------------------------------------------------------
if [[ "$MODE" == "all" || "$MODE" == "system" ]]; then
  log "section: service user"
  if ((HAVE_ROOT == 0)) && ! pretend_root; then
    warn "not root - skipping userdel for $SERVICE_USER"
    SKIPPED+=("user $SERVICE_USER (needs root)")
  elif ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
    log "user $SERVICE_USER already removed"
  elif ((KEEP_USER)); then
    log "keeping user $SERVICE_USER"
  else
    rec="$(getent passwd "$SERVICE_USER" || true)"
    uid="$(printf '%s\n' "$rec" | cut -d: -f3)"
    home="$(printf '%s\n' "$rec" | cut -d: -f6)"
    shl="$(printf '%s\n' "$rec" | cut -d: -f7)"

    if pgrep -u "$SERVICE_USER" >/dev/null 2>&1; then
      warn "user $SERVICE_USER still has running processes"
      if ((!DRY)); then
        do_cmd "stop those processes" bash -c "pkill -TERM -u '$SERVICE_USER' || true"
      fi
    fi

    systemish=1
    ((uid >= 1000)) && systemish=0
    case "$shl" in /usr/sbin/nologin|/sbin/nologin|/bin/false|/usr/bin/false) ;; *) systemish=0 ;; esac
    [[ "$home" == "$INSTALL_DIR" ]] || systemish=0

    if ((systemish == 0)) && ((FORCE_USER == 0)); then
      warn "user $SERVICE_USER does not look like the account install.sh created (uid=$uid shell=$shl home=$home)"
      warn "keeping it. Use --force-user to remove anyway."
    else
      do_cmd "remove user $SERVICE_USER" userdel "$SERVICE_USER" || warn "userdel failed"
    fi
  fi
fi

# --- 7. verification ----------------------------------------------------------
if ((!DRY)); then
  echo
  log "verification"
  if has_unit; then warn "unit still listed: gigachat4.service (needs root)"; else say "unit: removed"; fi
  if [[ -e "$INSTALL_DIR" ]]; then warn "directory still present: $INSTALL_DIR"; else say "dir: removed"; fi
  if [[ -e "$LOG_DIR" ]] && ((!KEEP_LOGS)); then warn "log dir still present: $LOG_DIR"; else say "logs: $( ((KEEP_LOGS)) && echo kept || echo removed)"; fi
  if id -u "$SERVICE_USER" >/dev/null 2>&1; then say "user: kept ($SERVICE_USER)"; else say "user: removed"; fi
  if podman_present; then
    if has_container; then warn "container still present: $CONTAINER_NAME"; else say "container: removed"; fi
    if ((!KEEP_IMAGE)) && has_image; then warn "image still present: $IMAGE"; else say "image: $( ((KEEP_IMAGE)) && echo kept || echo removed)"; fi
  fi
  if [[ -e "$MODEL_DIR" ]]; then say "weights: kept ($MODEL_DIR)"; else say "weights: removed"; fi
  if command -v nvidia-smi >/dev/null 2>&1; then
    say "GPU now: $(nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader 2>/dev/null || echo unknown)"
  fi
  if ((${#SKIPPED[@]})); then
    echo
    warn "privileged steps were skipped - re-run with sudo:"
    for s in "${SKIPPED[@]}"; do say "- $s"; done
  fi
  echo
  log "done. Reinstall with: sudo ./install.sh (or run-container.sh for the container path)"
fi

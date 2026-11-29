#!/usr/bin/env bash
# One-shot installer: creates the service user, copies the unit, enables it.
#
#   sudo ./install.sh
#
# Idempotent. Run it AFTER 01..03 have succeeded, or it will only set up the
# unit and the first start will fail with a clear message.
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/scripts/lib.sh"

[[ $EUID -eq 0 ]] || die "run as root: sudo ./install.sh"

SERVICE_USER="${SERVICE_USER:-gigachat}"
INSTALL_DIR="${INSTALL_DIR:-/opt/gigachat4}"
UNIT=/etc/systemd/system/gigachat4.service

log "installing to $INSTALL_DIR as user $SERVICE_USER"

if ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
  useradd --system --home-dir "$INSTALL_DIR" --shell /usr/sbin/nologin "$SERVICE_USER"
  log "created system user $SERVICE_USER"
else
  log "user $SERVICE_USER already exists"
fi

mkdir -p "$INSTALL_DIR" /var/log/gigachat4
chown -R "$SERVICE_USER:$SERVICE_USER" "$INSTALL_DIR" /var/log/gigachat4

# Copy the repo contents (skip the git dir and any weights).
if [[ "$(readlink -f "$HERE")" != "$(readlink -f "$INSTALL_DIR")" ]]; then
  for item in scripts systemd .env.example Makefile README.md; do
    [[ -e "$HERE/$item" ]] && cp -a "$HERE/$item" "$INSTALL_DIR/"
  done
  log "copied project files into $INSTALL_DIR"
fi

if [[ ! -f "$INSTALL_DIR/.env" ]]; then
  cp "$HERE/.env.example" "$INSTALL_DIR/.env"
  # Generate a key so a LAN bind is never accidentally open on first boot.
  KEY="$(head -c 24 /dev/urandom | base64 | tr -d '/+=')"
  sed -i "s|^API_KEY=.*|API_KEY=$KEY|" "$INSTALL_DIR/.env"
  chmod 600 "$INSTALL_DIR/.env"
  chown "$SERVICE_USER:$SERVICE_USER" "$INSTALL_DIR/.env"
  log "created $INSTALL_DIR/.env with a freshly generated API_KEY"
  log "the key is: $KEY"
  log "keep it private - clients need it as 'Authorization: Bearer ...'"
fi

sed "s|/opt/gigachat4|$INSTALL_DIR|g" "$HERE/systemd/gigachat4.service" > "$UNIT"
systemctl daemon-reload
systemctl enable gigachat4.service
log "unit installed and enabled: $UNIT"

cat <<EOF

Next steps
  1. check the config:   sudo -u $SERVICE_USER cat $INSTALL_DIR/.env
  2. start it:           sudo systemctl start gigachat4
  3. follow the log:     tail -f /var/log/gigachat4/server.log
  4. test it:            ./scripts/05-bench.sh
EOF

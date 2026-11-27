#!/bin/bash
#
# Script:   setup-app-check-v1-20261102.sh
# Author:   SteelByte
# Date:     2026-11-02
# Purpose:  Stage 2C: install the weekly notify-only update check.
#             docker  on VM 201: container images against Docker Hub
#             caddy   on VM 200: Caddy against its latest GitHub release
#           Installs app-update-check-v1-20261102.py (from this folder) as
#           /usr/local/sbin/app-update-check.py, a service and a timer
#           (Mondays 09:00, or at the next boot if the machine was off),
#           checks the Wazuh agent already reads the patch event file, and
#           runs the check once as the test. Nothing is pulled or upgraded.
# Usage:    sudo bash setup-app-check-v1-20261102.sh caddy       (VM 200)
#           su - -c "bash /home/****/setup-app-check-v1-20261102.sh docker"   (VM 201)
#

# ---------------- Variables ----------------
MODE="${1:-}"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
CHECK_SRC="$SRC_DIR/app-update-check-v1-20261102.py"
CHECK_BIN="/usr/local/sbin/app-update-check.py"
UNIT_DIR="/etc/systemd/system"
EVENT_FILE="/var/log/homelab-patch/patch.json"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
LOG_FILE="/var/log/setup-app-check.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
case "$MODE" in
    docker) command -v docker > /dev/null || fail "docker mode needs Docker on this machine" ;;
    caddy)  command -v caddy > /dev/null || fail "caddy mode needs Caddy on this machine" ;;
    *) echo "Usage: $0 docker | caddy"; exit 1 ;;
esac
[ -f "$CHECK_SRC" ] || fail "$CHECK_SRC is missing; copy it next to this script"
command -v python3 > /dev/null || fail "python3 is missing"
grep -qF "$EVENT_FILE" "$OSSEC_CONF" 2>/dev/null || fail "the Wazuh agent does not read $EVENT_FILE yet (run setup-patch first)"

# ---------------- 1. The check ----------------
install -m 755 "$CHECK_SRC" "$CHECK_BIN" || fail "could not install $CHECK_BIN"
python3 -m py_compile "$CHECK_BIN" || fail "$CHECK_BIN does not compile"
log "OK 1: $CHECK_BIN installed"

# ---------------- 2. Weekly timer ----------------
cat > "$UNIT_DIR/app-update-check.service" <<UNIT
[Unit]
Description=Weekly notify-only update check ($MODE), report to Wazuh
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/bin/python3 $CHECK_BIN $MODE
TimeoutStartSec=10min
UNIT
cat > "$UNIT_DIR/app-update-check.timer" <<'UNIT'
[Unit]
Description=Weekly notify-only update check, Mondays at 09:00

[Timer]
OnCalendar=Mon *-*-* 09:00:00
Persistent=true

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now app-update-check.timer > /dev/null 2>&1 || fail "could not enable app-update-check.timer"
log "OK 2: app-update-check.timer on, next: $(systemctl show app-update-check.timer -p NextElapseUSecRealtime --value)"
log "OK 3: the Wazuh agent already reads $EVENT_FILE"

# ---------------- 4. Test run ----------------
systemctl start app-update-check.service
LAST="$(tail -n 1 "$EVENT_FILE")"
if printf '%s' "$LAST" | grep -qE '"status":"app-(ready|pending|current)"'; then
    log "OK 4: test event written: $LAST"
else
    fail "the test check did not finish cleanly; last event: $LAST (see /var/log/homelab-patch/app-update-check.log)"
fi
log "DONE: $(hostname) checks $MODE updates weekly; nothing is ever pulled or installed automatically."
exit 0

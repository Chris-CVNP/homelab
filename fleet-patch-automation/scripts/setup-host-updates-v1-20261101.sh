#!/bin/bash
#
# Script:   setup-host-updates-v1-20261101.sh
# Author:   SteelByte
# Date:     2026-11-01
# Purpose:  Stage 2B on a Proxmox host (R320 or R730). Hosts never install
#           updates by themselves; this only tells you when updates are
#           ready. On the 1st of every month at 09:00 (or at the next boot
#           if the host was off), host-update-check.sh:
#             1. refreshes the package lists (apt-get update),
#             2. downloads every waiting update WITHOUT installing it,
#             3. writes one event to /var/log/homelab-patch/patch.json:
#                host-ready   updates downloaded       (rule 100766, push)
#                host-current nothing waiting          (rule 100760, logged)
#                failed       update or download error (rule 100762, push)
#           The detail names the key Proxmox packages, says when a new
#           kernel is included (reboot after installing), and warns when
#           wazuh-agent is in the list (the agent must never be newer than
#           the manager on VM 202).
#           This script installs the check, a systemd timer, makes sure the
#           Wazuh agent reads the event file (backup and restore on
#           failure), then runs the check once as the test.
# Usage:    bash setup-host-updates-v1-20261101.sh       (as root on the host)
#

# ---------------- Variables ----------------
CHECK_BIN="/usr/local/sbin/host-update-check.sh"
UNIT_DIR="/etc/systemd/system"
EVENT_FILE="/var/log/homelab-patch/patch.json"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP_DIR="/var/backups/homelab-patch"
LOG_FILE="/var/log/setup-host-updates.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

bak_path() {
    echo "$BACKUP_DIR/$(echo "$1" | tr '/' '_').bak-$STAMP"
}

# Point the host's Wazuh agent at the event file (the R320 already has it
# from the CT 240 relay; the R730 does not yet).
wazuh_localfile() {
    if ! systemctl list-unit-files wazuh-agent.service 2>/dev/null | grep -q wazuh-agent; then
        fail "no wazuh-agent on this host"
    fi
    if grep -qF "$EVENT_FILE" "$OSSEC_CONF"; then
        log "OK 3: wazuh-agent already reads $EVENT_FILE"
        return 0
    fi
    mkdir -p "$BACKUP_DIR"
    cp -p "$OSSEC_CONF" "$(bak_path "$OSSEC_CONF")" || fail "could not back up $OSSEC_CONF"
    python3 - "$OSSEC_CONF" "$EVENT_FILE" <<'PY' || fail "could not add the localfile block to $OSSEC_CONF"
import sys
path, event = sys.argv[1], sys.argv[2]
text = open(path).read()
block = "  <localfile>\n    <log_format>json</log_format>\n    <location>" + event + "</location>\n  </localfile>\n"
i = text.rfind("</ossec_config>")
if i < 0:
    sys.exit(2)
open(path, "w").write(text[:i] + block + text[i:])
PY
    systemctl restart wazuh-agent
    sleep 8
    if [ "$(grep -cF "$EVENT_FILE" "$OSSEC_CONF")" -eq 1 ] && systemctl is-active --quiet wazuh-agent; then
        log "OK 3: wazuh-agent reads $EVENT_FILE and is active (backup $(bak_path "$OSSEC_CONF"))"
    else
        cp -p "$(bak_path "$OSSEC_CONF")" "$OSSEC_CONF"
        systemctl restart wazuh-agent
        fail "wazuh-agent did not come back with the new localfile, $OSSEC_CONF restored"
    fi
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
command -v pveversion > /dev/null || fail "this is not a Proxmox host"
mkdir -p "$(dirname "$EVENT_FILE")"
touch "$EVENT_FILE"; chmod 640 "$EVENT_FILE"

# ---------------- 1. The check ----------------
cat > "$CHECK_BIN" <<'CHECK'
#!/bin/bash
#
# Script:   host-update-check.sh   (installed by setup-host-updates-v1-20261101.sh)
# Author:   SteelByte
# Date:     2026-11-01
# Purpose:  Monthly on a Proxmox host: refresh package lists, download the
#           waiting updates without installing them, and report to Wazuh.
#           Install by hand afterwards: apt full-upgrade
# Usage:    host-update-check.sh   (started by host-update-check.timer)
#

# ---------------- Variables ----------------
EVENT_FILE="/var/log/homelab-patch/patch.json"
LOG_FILE="/var/log/homelab-patch/host-update-check.log"
KEY_PKGS='^(proxmox-ve|pve-manager|proxmox-kernel-[0-9].*|qemu-server|pve-qemu-kvm|pve-container|zfsutils-linux|wazuh-agent)$'
export DEBIAN_FRONTEND=noninteractive

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

event() {
    printf '{"homelab_patch":{"host":"%s","status":"%s","mode":"manual","upgraded":0,"pending":%d,"detail":"%s"}}\n' \
        "$(hostname)" "$1" "$2" "$(printf '%s' "$3" | tr -d '"\\' | tr '\n' ' ' | cut -c 1-400)" >> "$EVENT_FILE"
    log "EVENT: $1, $2 pending: $3"
}

# ---------------- Main ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
OUT="$(apt-get update -q 2>&1)"
RC=$?
if [ $RC -ne 0 ] || printf '%s\n' "$OUT" | grep -qE '^(E:|Err:)'; then
    event failed 0 "host update check: apt-get update failed: $(printf '%s\n' "$OUT" | grep -E '^(E:|Err:)' | head -n 1)"
    exit 1
fi
LIST="$(apt list --upgradable 2>/dev/null | grep '/' | cut -d/ -f1)"
COUNT="$(printf '%s\n' "$LIST" | grep -c .)"
if [ "$COUNT" -eq 0 ]; then
    event host-current 0 "no updates waiting"
    exit 0
fi
if ! apt-get -d -y -q full-upgrade >> "$LOG_FILE" 2>&1; then
    event failed "$COUNT" "host update check: $COUNT updates waiting but the download failed, see $LOG_FILE"
    exit 1
fi
KEYS="$(printf '%s\n' "$LIST" | grep -E "$KEY_PKGS" | head -n 8 | tr '\n' ' ' | sed 's/ $//')"
DETAIL="$COUNT updates downloaded, nothing installed. Install by hand: apt full-upgrade."
[ -n "$KEYS" ] && DETAIL="$DETAIL Includes: $KEYS."
printf '%s\n' "$LIST" | grep -qE '^proxmox-kernel-[0-9]' && DETAIL="$DETAIL New kernel: reboot after installing."
if printf '%s\n' "$LIST" | grep -qx 'wazuh-agent'; then
    DETAIL="$DETAIL wazuh-agent is in the list: do not install it before the manager on VM 202 (apt-mark hold wazuh-agent)."
fi
event host-ready "$COUNT" "$DETAIL"
exit 0
CHECK
chmod 755 "$CHECK_BIN"
bash -n "$CHECK_BIN" || fail "$CHECK_BIN has a syntax error"
log "OK 1: $CHECK_BIN installed"

# ---------------- 2. Monthly timer ----------------
cat > "$UNIT_DIR/host-update-check.service" <<'UNIT'
[Unit]
Description=Monthly Proxmox host update check (download only, report to Wazuh)
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/host-update-check.sh
TimeoutStartSec=45min
UNIT
cat > "$UNIT_DIR/host-update-check.timer" <<'UNIT'
[Unit]
Description=Monthly Proxmox host update check, 1st of the month at 09:00

[Timer]
OnCalendar=*-*-01 09:00:00
Persistent=true

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now host-update-check.timer > /dev/null 2>&1 || fail "could not enable host-update-check.timer"
log "OK 2: host-update-check.timer on, next: $(systemctl show host-update-check.timer -p NextElapseUSecRealtime --value)"

# ---------------- 3. Wazuh agent ----------------
wazuh_localfile

# ---------------- 4. Test run ----------------
log "RUNNING 4: the check now (downloads can take a few minutes)"
systemctl start host-update-check.service
LAST="$(tail -n 1 "$EVENT_FILE")"
if printf '%s' "$LAST" | grep -qE '"status":"(host-ready|host-current)"'; then
    log "OK 4: test event written: $LAST"
else
    fail "the test check did not write a host-ready or host-current event; last line: $LAST (see /var/log/homelab-patch/host-update-check.log)"
fi
log "DONE: $(hostname) checks for updates monthly; nothing is ever installed automatically."
exit 0

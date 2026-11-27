#!/bin/bash
#
# Script:   install-r730-retention.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  R730 part of Stage 1 (nightly backups).
#           1. Installs homelab-backup-retention.sh and its daily 00:45 timer.
#           2. Adds rrsync -no-del to the R320 guest-backup key, so the R320
#              can add guest backups but can never delete them.
#           3. Ships the backup event file to Wazuh (agent localfile).
#           4. Takes the first snapshots and writes one test event (1 push).
#           Every changed file is backed up first; a failed step restores it.
# Usage:    bash /root/install-r730-retention.sh    (run as root on the R730)
#

# ---------------- Variables ----------------
EXPECTED_HOST="****-hv01"
SRC_SCRIPT="/root/homelab-backup-retention.sh"
DEST_SCRIPT="/usr/local/sbin/homelab-backup-retention.sh"
UNIT_DIR="/etc/systemd/system"
GUEST_KEY_CMD='command="/usr/bin/rrsync -wo /tank/backup/r320-guests"'
GUEST_KEY_NEW='command="/usr/bin/rrsync -wo -no-del /tank/backup/r320-guests"'
OSSEC_CONF="/var/ossec/etc/ossec.conf"
EVENT_FILE="/var/log/homelab-backup/backup.json"
STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_FILE="/var/log/install-r730-retention.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if [ ! -f "$SRC_SCRIPT" ] || ! bash -n "$SRC_SCRIPT"; then
    log "ERROR: $SRC_SCRIPT is missing or has a syntax error. Nothing was changed."
    exit 1
fi

# ---------------- 1. Script and timer ----------------
install -m 750 -o root -g root "$SRC_SCRIPT" "$DEST_SCRIPT"
cat > "$UNIT_DIR/homelab-backup-retention.service" <<EOF
[Unit]
Description=Homelab backup retention (snapshots and archive pruning) before the R320 push

[Service]
Type=oneshot
ExecStart=$DEST_SCRIPT run
EOF
cat > "$UNIT_DIR/homelab-backup-retention.timer" <<'EOF'
[Unit]
Description=Daily homelab backup retention at 00:45

[Timer]
OnCalendar=*-*-* 00:45:00
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
if systemctl enable --now homelab-backup-retention.timer > /dev/null 2>&1; then
    log "OK 1: $DEST_SCRIPT installed, timer enabled ($(systemctl show -p NextElapseUSecRealtime --value homelab-backup-retention.timer))"
else
    log "ERROR 1: could not enable homelab-backup-retention.timer"
    exit 1
fi

# ---------------- 2. No-delete for the guest key ----------------
KEY_FILE="$(grep -lF "$GUEST_KEY_CMD" /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys 2>/dev/null | head -n 1)"
if grep -qF "$GUEST_KEY_NEW" /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys 2>/dev/null; then
    log "OK 2: guest key already has -no-del"
elif [ -z "$KEY_FILE" ]; then
    log "ERROR 2: no authorized_keys line with $GUEST_KEY_CMD found. Steps 3 and 4 skipped."
    exit 1
elif ! /usr/bin/rrsync -h 2>&1 | grep -q -- '-no-del'; then
    log "ERROR 2: this rrsync does not list a -no-del option. Key left unchanged. Steps 3 and 4 skipped."
    exit 1
else
    cp -p "$KEY_FILE" "$KEY_FILE.bak-$STAMP"
    sed -i "s#rrsync -wo /tank/backup/r320-guests\"#rrsync -wo -no-del /tank/backup/r320-guests\"#" "$KEY_FILE"
    if [ "$(grep -cF "$GUEST_KEY_NEW" "$KEY_FILE")" -eq 1 ] && [ "$(wc -l < "$KEY_FILE")" -eq "$(wc -l < "$KEY_FILE.bak-$STAMP")" ]; then
        log "OK 2: -no-del added to the guest key in $KEY_FILE (backup $KEY_FILE.bak-$STAMP)"
    else
        cp -p "$KEY_FILE.bak-$STAMP" "$KEY_FILE"
        log "ERROR 2: edit did not verify, $KEY_FILE restored. Steps 3 and 4 skipped."
        exit 1
    fi
fi

# ---------------- 3. Wazuh agent reads the event file ----------------
mkdir -p "$(dirname "$EVENT_FILE")"
touch "$EVENT_FILE"
chmod 640 "$EVENT_FILE"
if grep -qF "$EVENT_FILE" "$OSSEC_CONF"; then
    log "OK 3: $OSSEC_CONF already reads $EVENT_FILE"
else
    cp -p "$OSSEC_CONF" "$OSSEC_CONF.bak-$STAMP"
    python3 - "$OSSEC_CONF" "$EVENT_FILE" <<'PY'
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
    sleep 5
    if [ "$(grep -cF "$EVENT_FILE" "$OSSEC_CONF")" -eq 1 ] && systemctl is-active --quiet wazuh-agent; then
        log "OK 3: wazuh-agent reads $EVENT_FILE and is active (backup $OSSEC_CONF.bak-$STAMP)"
    else
        cp -p "$OSSEC_CONF.bak-$STAMP" "$OSSEC_CONF"
        systemctl restart wazuh-agent
        log "ERROR 3: agent change did not verify, $OSSEC_CONF restored. Step 4 skipped."
        exit 1
    fi
fi

# ---------------- 4. First run and test event ----------------
if "$DEST_SCRIPT" run > /dev/null; then
    log "OK 4: first retention run finished, snapshots taken"
else
    log "ERROR 4: first retention run reported errors, see /var/log/homelab-backup-retention.log"
    exit 1
fi
sleep 2
"$DEST_SCRIPT" test > /dev/null
log "OK 4: test event written. Expect 1 push: Backup alert test from $(hostname)"
"$DEST_SCRIPT" status
log "DONE: R730 part of Stage 1 installed."
exit 0

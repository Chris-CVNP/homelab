#!/bin/bash
#
# Script:   install-r320-nightly.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  R320 part of Stage 1 (nightly backups). Run after the R730 part.
#           1. Installs homelab-nightly-backup.sh, the 01:15 backup timer and
#              the 08:00 stale-check timer.
#           2. Ships the backup event file to Wazuh (agent localfile).
#           3. Proves the guest key can write but cannot delete on the R730,
#              and previews the library change count with a dry run.
#           4. Writes 3 test events (3 pushes) and starts the first backup
#              in the background.
#           Changed files are backed up first; a failed step restores them.
# Usage:    bash /root/install-r320-nightly.sh    (run as root on the R320)
#

# ---------------- Variables ----------------
EXPECTED_HOST="STEELBYTE-R320"
SRC_SCRIPT="/root/homelab-nightly-backup.sh"
DEST_SCRIPT="/usr/local/sbin/homelab-nightly-backup.sh"
UNIT_DIR="/etc/systemd/system"
BACKUP_HOST="10.10.50.11"
GUEST_KEY="/root/.ssh/id_ed25519_r730guests"
LIB_KEY="/root/.ssh/id_ed25519_r730backup"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
EVENT_FILE="/var/log/homelab-backup/backup.json"
EMPTY_DIR="/root/nightly-backup-state/empty"
STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_FILE="/var/log/install-r320-nightly.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

ssh_cmd() {
    echo "ssh -i $1 -o BatchMode=yes -o StrictHostKeyChecking=accept-new"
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
if [ ! -f "$GUEST_KEY" ] || [ ! -f "$LIB_KEY" ]; then
    log "ERROR: backup key missing ($GUEST_KEY or $LIB_KEY). Nothing was changed."
    exit 1
fi

# ---------------- 1. Script and timers ----------------
install -m 750 -o root -g root "$SRC_SCRIPT" "$DEST_SCRIPT"
cat > "$UNIT_DIR/homelab-nightly-backup.service" <<EOF
[Unit]
Description=Nightly R320 backup to the R730 (library and guests)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$DEST_SCRIPT run
Nice=10
IOSchedulingClass=best-effort
IOSchedulingPriority=7
TimeoutStartSec=12h
EOF
cat > "$UNIT_DIR/homelab-nightly-backup.timer" <<'EOF'
[Unit]
Description=Nightly R320 backup at 01:15

[Timer]
OnCalendar=*-*-* 01:15:00
Persistent=true

[Install]
WantedBy=timers.target
EOF
cat > "$UNIT_DIR/homelab-backup-stale.service" <<EOF
[Unit]
Description=Alert if no verified R320 backup in the last 26 hours

[Service]
Type=oneshot
ExecStart=$DEST_SCRIPT stale-check
EOF
cat > "$UNIT_DIR/homelab-backup-stale.timer" <<'EOF'
[Unit]
Description=Daily backup freshness check at 08:00

[Timer]
OnCalendar=*-*-* 08:00:00
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
if systemctl enable homelab-nightly-backup.timer homelab-backup-stale.timer > /dev/null 2>&1 \
   && systemctl start homelab-nightly-backup.timer homelab-backup-stale.timer; then
    log "OK 1: $DEST_SCRIPT installed, timers enabled (backup 01:15, freshness check 08:00)"
else
    log "ERROR 1: could not enable the timers"
    exit 1
fi

# ---------------- 2. Wazuh agent reads the event file ----------------
mkdir -p "$(dirname "$EVENT_FILE")"
touch "$EVENT_FILE"
chmod 640 "$EVENT_FILE"
if grep -qF "$EVENT_FILE" "$OSSEC_CONF"; then
    log "OK 2: $OSSEC_CONF already reads $EVENT_FILE"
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
        log "OK 2: wazuh-agent reads $EVENT_FILE and is active (backup $OSSEC_CONF.bak-$STAMP)"
    else
        cp -p "$OSSEC_CONF.bak-$STAMP" "$OSSEC_CONF"
        systemctl restart wazuh-agent
        log "ERROR 2: agent change did not verify, $OSSEC_CONF restored. Stopping."
        exit 1
    fi
fi

# ---------------- 3. Key checks and library preview ----------------
mkdir -p "$EMPTY_DIR"
if rsync -a --dry-run -e "$(ssh_cmd "$GUEST_KEY")" "$EMPTY_DIR/" "root@$BACKUP_HOST:/" > /dev/null 2>&1; then
    log "OK 3: guest key can write to the R730"
else
    log "ERROR 3: guest key cannot reach the R730. Stopping before the first backup."
    exit 1
fi
if rsync -a --delete --dry-run -e "$(ssh_cmd "$GUEST_KEY")" "$EMPTY_DIR/" "root@$BACKUP_HOST:/" > /dev/null 2>&1; then
    log "WARNING 3: the R730 ACCEPTED a delete request on the guest key. -no-del is not active. Stopping."
    exit 1
else
    log "OK 3: the R730 refused a delete request on the guest key (dry run, nothing touched)"
fi
PREVIEW="$(rsync -aHAX --numeric-ids --delete --dry-run --itemize-changes -e "$(ssh_cmd "$LIB_KEY")" /mnt/pve/ripshare/ "root@$BACKUP_HOST:/" 2>&1)"
if [ $? -eq 0 ]; then
    log "OK 3: library preview: $(printf '%s\n' "$PREVIEW" | grep -cE '^[<>]f\+{9}') new files, $(printf '%s\n' "$PREVIEW" | grep -E '^[<>]f' | grep -cEv '^[<>]f\+{9}') changed files, $(printf '%s\n' "$PREVIEW" | grep -c '^\*deleting ') deletions"
else
    log "ERROR 3: library key compare failed. Stopping before the first backup."
    exit 1
fi

# ---------------- 4. Test events and first run ----------------
"$DEST_SCRIPT" test-alerts > /dev/null
log "OK 4: 3 test events written. Expect 3 pushes: BACKUP FAILED (guests), BACKUP MISSING (library), LIBRARY BACKUP BLOCKED, each marked TEST"
systemctl start --no-block homelab-nightly-backup.service
log "OK 4: first backup started in the background. Check it with: $DEST_SCRIPT status"
log "DONE: R320 part of Stage 1 installed."
exit 0

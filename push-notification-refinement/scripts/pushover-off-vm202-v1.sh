#!/bin/bash
# ==========================================================
# Script:  pushover-off-vm202-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 202 (wazuh), run as root
# Purpose: Temporarily stop all Wazuh push notifications by
#          moving every <integration> block whose name contains
#          "pushover" out of ossec.conf into a root-only save
#          file. Alerts are still detected, logged and indexed.
#          Undo with pushover-on-vm202-v1.sh. Prints no secrets.
# ==========================================================

CONF="/var/ossec/etc/ossec.conf"
SAVE="/root/pushover-integrations.saved"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="/root/ossec.conf.bak-$STAMP"
LOG_FILE="/root/pushover-off-$STAMP.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

restore() {
    cp -a "$BACKUP" "$CONF"
    systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1
    log "ERROR: $1. ossec.conf restored from $BACKUP, manager restarted."
    exit 1
}

if [ "$(hostname)" != "wazuh" ]; then
    echo "ERROR: run this on VM 202 (hostname wazuh). Nothing changed."
    exit 1
fi
if [ -e "$SAVE" ]; then
    log "ERROR: $SAVE already exists, pushes look already off. Nothing changed."
    exit 1
fi

cp -a "$CONF" "$BACKUP" && chmod 600 "$BACKUP" && log "Backup: $BACKUP"

COUNT=$(python3 - "$CONF" "$SAVE" <<'PY'
import re, sys, os
conf, save = sys.argv[1], sys.argv[2]
text = open(conf).read()
pat = re.compile(r'[ \t]*<integration>.*?</integration>[ \t]*\n?', re.S)
moved = [m.group(0) for m in pat.finditer(text)
         if re.search(r'<name>[^<]*pushover[^<]*</name>', m.group(0), re.I)]
for blk in moved:
    text = text.replace(blk, '', 1)
if moved:
    fd = os.open(save, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, 'w') as f:
        f.write(''.join(moved))
    open(conf, 'w').write(text)
print(len(moved))
PY
)
if [ -z "$COUNT" ] || [ "$COUNT" -eq 0 ]; then
    rm -f "$BACKUP"
    log "ERROR: no pushover integration block found. Nothing changed."
    exit 1
else
    log "Moved $COUNT pushover integration block(s) to $SAVE (root only, not printed)"
fi

if /var/ossec/bin/wazuh-analysisd -t >>"$LOG_FILE" 2>&1; then
    log "Manager configuration test passed"
else
    rm -f "$SAVE"
    restore "configuration test failed"
fi
if systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1 && sleep 15 && systemctl is-active --quiet wazuh-manager; then
    log "wazuh-manager restarted and active"
else
    rm -f "$SAVE"
    restore "manager did not come back active"
fi
if grep -qiE '<name>[^<]*pushover[^<]*</name>' "$CONF"; then
    log "WARNING: a pushover integration is still in ossec.conf"
else
    log "No pushover integration left in ossec.conf: pushes are OFF"
fi
OTHERS=$(awk '/<integration>/{f=1} f && /<name>/{gsub(/.*<name>|<\/name>.*/,""); printf "%s ", $0} /<\/integration>/{f=0}' "$CONF")
log "Integrations still active (names only): ${OTHERS:-none}"
log "DONE. Turn pushes back on with pushover-on-vm202-v1.sh. Log: $LOG_FILE"

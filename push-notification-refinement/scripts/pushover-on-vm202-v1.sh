#!/bin/bash
# ==========================================================
# Script:  pushover-on-vm202-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 202 (wazuh), run as root
# Purpose: Turn Wazuh push notifications back on by putting the
#          pushover integration block(s) saved by
#          pushover-off-vm202-v1.sh back into ossec.conf, in
#          their own <ossec_config> section. Prints no secrets.
# ==========================================================

CONF="/var/ossec/etc/ossec.conf"
SAVE="/root/pushover-integrations.saved"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="/root/ossec.conf.bak-$STAMP"
LOG_FILE="/root/pushover-on-$STAMP.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

restore() {
    cp -a "$BACKUP" "$CONF"
    systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1
    log "ERROR: $1. ossec.conf restored from $BACKUP, manager restarted. $SAVE kept."
    exit 1
}

if [ "$(hostname)" != "wazuh" ]; then
    echo "ERROR: run this on VM 202 (hostname wazuh). Nothing changed."
    exit 1
fi
if [ ! -s "$SAVE" ]; then
    log "ERROR: $SAVE not found or empty. Nothing changed."
    exit 1
fi

cp -a "$CONF" "$BACKUP" && chmod 600 "$BACKUP" && log "Backup: $BACKUP"
{
    echo ""
    echo "<!-- Pushover integration restored by pushover-on-vm202-v1.sh $STAMP -->"
    echo "<ossec_config>"
    cat "$SAVE"
    echo "</ossec_config>"
} >> "$CONF"
log "Restored $(grep -c '<integration>' "$SAVE") integration block(s) (not printed)"

if /var/ossec/bin/wazuh-analysisd -t >>"$LOG_FILE" 2>&1; then
    log "Manager configuration test passed"
else
    restore "configuration test failed"
fi
if systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1 && sleep 15 && systemctl is-active --quiet wazuh-manager; then
    log "wazuh-manager restarted and active"
else
    restore "manager did not come back active"
fi
if grep -qiE '<name>[^<]*pushover[^<]*</name>' "$CONF" && pgrep -f wazuh-integratord >/dev/null; then
    rm -f "$SAVE"
    log "Pushover integration back in ossec.conf and wazuh-integratord running: pushes are ON. Save file removed."
else
    restore "pushover integration missing or wazuh-integratord not running"
fi
log "DONE. Log: $LOG_FILE"

#!/bin/bash
# Script:  check-wazuh-dashboard.sh
# Author:  SteelByte
# Date:    2026-10-06
# Purpose: Read-only check of why the Wazuh dashboard reports "not ready"
# Usage:   sudo bash check-wazuh-dashboard.sh

LOG_FILE="/var/log/check-wazuh-dashboard.log"
SERVICES="wazuh-indexer wazuh-dashboard wazuh-manager filebeat"
INDEXER_LOG_DIR="/var/log/wazuh-indexer"

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo"
    exit 1
fi

log "=== Service states ==="
for SVC in $SERVICES; do
    log "$SVC: $(systemctl is-active "$SVC")"
done

log "=== Disk ==="
df -h / /var | tee -a "$LOG_FILE"

log "=== Memory ==="
free -h | tee -a "$LOG_FILE"

log "=== Out-of-memory kills, last 3 days ==="
journalctl -k --since "-3 days" --no-pager | grep -iE "out of memory|oom-kill" | tail -5 | tee -a "$LOG_FILE"

log "=== Indexer service, last 15 lines ==="
journalctl -u wazuh-indexer -n 15 --no-pager | grep -vi "password" | cut -c1-300 | tee -a "$LOG_FILE"

log "=== Indexer log errors, last 15 ==="
if ls "$INDEXER_LOG_DIR"/*.log >/dev/null 2>&1; then
    grep -ihE "error|exception|watermark|read-only" "$INDEXER_LOG_DIR"/*.log | grep -vi "password" | tail -15 | cut -c1-300 | tee -a "$LOG_FILE"
else
    log "ERROR: no log files found in $INDEXER_LOG_DIR"
fi

log "=== Dashboard service, last 15 lines ==="
journalctl -u wazuh-dashboard -n 15 --no-pager | grep -vi "password" | cut -c1-300 | tee -a "$LOG_FILE"

log "=== Done ==="

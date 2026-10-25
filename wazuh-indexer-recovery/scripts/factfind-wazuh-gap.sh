#!/bin/bash
# Script:  factfind-wazuh-gap.sh
# Author:  SteelByte
# Date:    2026-10-06
# Purpose: Read-only fact-finding for alert recovery and indexer-down alerting
# Usage:   sudo bash factfind-wazuh-gap.sh

LOG_FILE="/var/log/factfind-wazuh-gap.log"
CERT_DIR="/etc/wazuh-indexer/certs"
ALERT_DIR="/var/ossec/logs/alerts"
MANIFEST="/usr/share/filebeat/module/wazuh/alerts/manifest.yml"
RULES="/var/ossec/etc/rules/local_rules.xml"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
WAZUH_PY="/var/ossec/framework/python/bin/python3"

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo"
    exit 1
fi

log "=== Service states ==="
for SVC in wazuh-indexer wazuh-dashboard wazuh-manager filebeat; do
    log "$SVC: $(systemctl is-active "$SVC")"
done
log "Indexer start timeout: $(systemctl show wazuh-indexer -p TimeoutStartUSec --value)"

log "=== Indexer cert file names ==="
ls "$CERT_DIR"/* 2>&1 | tee -a "$LOG_FILE"

log "=== Alert indices present ==="
if [ -f "$CERT_DIR/admin.pem" ] && [ -f "$CERT_DIR/admin-key.pem" ]; then
    curl -s -k --cert "$CERT_DIR/admin.pem" --key "$CERT_DIR/admin-key.pem" \
        "https://127.0.0.1:9200/_cat/indices/wazuh-alerts-*?v&s=index" | tail -15 | tee -a "$LOG_FILE"
else
    log "ERROR: admin.pem or admin-key.pem not found in $CERT_DIR"
fi

log "=== Alert files on disk ==="
ls -lh "$ALERT_DIR"/*.json "$ALERT_DIR"/2026/*/* 2>&1 | grep -v "\.sum$" | tail -25 | tee -a "$LOG_FILE"

log "=== Filebeat manifest ==="
cat "$MANIFEST" 2>&1 | tee -a "$LOG_FILE"

log "=== Wazuh python ==="
"$WAZUH_PY" --version 2>&1 | tee -a "$LOG_FILE"

log "=== Rule IDs in the 1004xx range ==="
grep -n 'rule id="1004' "$RULES" | tee -a "$LOG_FILE"

log "=== Rules 100400 to 100404, full text ==="
sed -n '/rule id="100400"/,/rule id="100405"/p' "$RULES" | tee -a "$LOG_FILE"

log "=== Command checks in ossec.conf ==="
grep -n -B3 -A8 "<command>" "$OSSEC_CONF" \
    | sed -E 's#<(api_key|hook_url)>[^<]*#<\1>MASKED#' | tee -a "$LOG_FILE"

log "=== Done ==="

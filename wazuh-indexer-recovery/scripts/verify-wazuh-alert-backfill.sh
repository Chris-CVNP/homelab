#!/bin/bash
# Script:  verify-wazuh-alert-backfill.sh
# Author:  SteelByte
# Date:    2026-10-06
# Purpose: Read-only. Compare the alerts stored on disk for each October day
#          against the number indexed, to show whether any day is short.
# Usage:   sudo bash verify-wazuh-alert-backfill.sh

LOG_FILE="/var/log/verify-wazuh-alert-backfill.log"
CERT_DIR="/etc/wazuh-indexer/certs"
ALERT_DIR="/var/ossec/logs/alerts"
YEAR="2026"
MONTH_NAME="Oct"
MONTH_NUM="10"
INDEX_PREFIX="wazuh-alerts-4.x-"
INDEXER_URL="https://127.0.0.1:9200"

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo"
    exit 1
fi

if [ ! -f "$CERT_DIR/admin.pem" ] || [ ! -f "$CERT_DIR/admin-key.pem" ]; then
    log "ERROR: admin certificate files not found in $CERT_DIR"
    exit 1
fi

FILES=$(ls "$ALERT_DIR/$YEAR/$MONTH_NAME"/ossec-alerts-*.json.gz 2>/dev/null)
if [ -z "$FILES" ]; then
    log "ERROR: no compressed alert files found in $ALERT_DIR/$YEAR/$MONTH_NAME"
    exit 1
fi

SHORT_DAYS=0
log "=== Alerts on disk vs alerts indexed, $MONTH_NAME $YEAR ==="

for F in $FILES; do
    DAY=$(basename "$F" | sed -E 's/ossec-alerts-([0-9]+)\.json\.gz/\1/')
    INDEX="${INDEX_PREFIX}${YEAR}.${MONTH_NUM}.${DAY}"
    ON_DISK=$(zcat "$F" | wc -l)
    INDEXED=$(curl -s -k --cert "$CERT_DIR/admin.pem" --key "$CERT_DIR/admin-key.pem" \
        "$INDEXER_URL/_cat/count/$INDEX?h=count" | tr -d '[:space:]')

    if ! [[ "$INDEXED" =~ ^[0-9]+$ ]]; then
        INDEXED=0
    fi

    if [ "$INDEXED" -ge "$ON_DISK" ]; then
        log "$MONTH_NAME $DAY: on disk $ON_DISK, indexed $INDEXED, COMPLETE"
    else
        log "$MONTH_NAME $DAY: on disk $ON_DISK, indexed $INDEXED, SHORT by $((ON_DISK - INDEXED))"
        SHORT_DAYS=$((SHORT_DAYS + 1))
    fi
done

if [ "$SHORT_DAYS" -eq 0 ]; then
    log "RESULT: every day is complete. No recovery needed."
else
    log "RESULT: $SHORT_DAYS day(s) short. Recovery needed for the days marked SHORT."
fi

log "=== Done ==="

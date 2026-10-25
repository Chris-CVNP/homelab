#!/bin/bash
# Script:  fix-wazuh-indexer-timeout.sh
# Author:  SteelByte
# Date:    2026-10-06
# Purpose: Raise the wazuh-indexer systemd start timeout and start the service
# Usage:   sudo bash fix-wazuh-indexer-timeout.sh

LOG_FILE="/var/log/fix-wazuh-indexer-timeout.log"
SERVICE="wazuh-indexer"
DROPIN_DIR="/etc/systemd/system/${SERVICE}.service.d"
DROPIN_FILE="${DROPIN_DIR}/startup-timeout.conf"
TIMEOUT_SEC="300"
INDEXER_PORT="9200"

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo"
    exit 1
fi

log "Timeout before: $(systemctl show "$SERVICE" -p TimeoutStartUSec --value)"

if [ -f "$DROPIN_FILE" ]; then
    cp -p "$DROPIN_FILE" "${DROPIN_FILE}.bak-$(date +%Y%m%d-%H%M%S)"
    log "Existing drop-in backed up"
fi

mkdir -p "$DROPIN_DIR"
printf '[Service]\nTimeoutStartSec=%s\n' "$TIMEOUT_SEC" > "$DROPIN_FILE"

if systemctl daemon-reload; then
    log "Timeout after: $(systemctl show "$SERVICE" -p TimeoutStartUSec --value)"
else
    log "ERROR: daemon-reload failed"
    exit 1
fi

systemctl reset-failed "$SERVICE"
log "Starting $SERVICE (can take a few minutes)"

if systemctl start "$SERVICE"; then
    log "$SERVICE: $(systemctl is-active "$SERVICE")"
else
    log "ERROR: $SERVICE did not start. Drop-in left in place. Last 20 lines:"
    journalctl -u "$SERVICE" -n 20 --no-pager | grep -vi "password" | cut -c1-300 | tee -a "$LOG_FILE"
    exit 1
fi

if ss -ltn | grep -q ":${INDEXER_PORT} "; then
    log "Indexer is listening on port $INDEXER_PORT"
else
    log "ERROR: nothing listening on port $INDEXER_PORT"
    exit 1
fi

log "Done. Refresh the dashboard in about a minute."

#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-switch-to-syslog-listener.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6I, manager side. Let the Wazuh syslog
#           listener (UDP 514) accept the Cisco 3850 (10.10.20.2) as
#           well as pfSense.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-switch-to-syslog-listener.sh
# Notes:    Backs up ossec.conf, adds one allowed-ips line, validates
#           with wazuh-remoted -t, restarts the manager. Restores the
#           backup if any step fails. Never prints ossec.conf.
#

# ---------------- Variables ----------------
CONF_FILE="/var/ossec/etc/ossec.conf"
CONF_BACKUP="/root/ossec.conf.bak-$(date +%Y%m%d-%H%M%S)"
REMOTED="/var/ossec/bin/wazuh-remoted"
LOG_FILE="/var/log/add-switch-to-syslog-listener.log"
OLD_LINE="<allowed-ips>10.10.50.1</allowed-ips>"
NEW_LINE="<allowed-ips>10.10.20.2</allowed-ips>"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    if cp -p "$CONF_BACKUP" "$CONF_FILE"; then
        log "OK: restored $CONF_FILE from $CONF_BACKUP"
    else
        log "ERROR: could not restore. The backup is at $CONF_BACKUP"
    fi
    systemctl restart wazuh-manager
    exit 1
}

# ---------------- Main ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if [ ! -f "$CONF_FILE" ] || [ ! -x "$REMOTED" ]; then
    log "ERROR: $CONF_FILE or $REMOTED not found. Nothing changed."
    exit 1
fi

if grep -qF "$NEW_LINE" "$CONF_FILE"; then
    log "OK: the switch is already allowed. Nothing to do."
    exit 0
fi

if [ "$(grep -cF "$OLD_LINE" "$CONF_FILE")" -ne 1 ]; then
    log "ERROR: expected exactly one pfSense allowed-ips line in $CONF_FILE. Nothing changed."
    exit 1
fi

if cp -p "$CONF_FILE" "$CONF_BACKUP"; then
    log "OK: backed up to $CONF_BACKUP"
else
    log "ERROR: could not back up $CONF_FILE. Nothing changed."
    exit 1
fi

if sed -i "s#^\( *\)$OLD_LINE#&\n\1$NEW_LINE#" "$CONF_FILE" && grep -qF "$NEW_LINE" "$CONF_FILE"; then
    log "OK: added 10.10.20.2 to the syslog listener"
else
    fail "could not add the line"
fi

if "$REMOTED" -t > /dev/null 2>&1; then
    log "OK: wazuh-remoted -t accepted the change"
else
    fail "wazuh-remoted -t rejected the change"
fi

log "Restarting wazuh-manager. This can take several minutes."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and is active"
else
    fail "wazuh-manager did not come back up"
fi

log "DONE: the syslog listener now accepts pfSense (10.10.50.1) and the switch (10.10.20.2)."
exit 0

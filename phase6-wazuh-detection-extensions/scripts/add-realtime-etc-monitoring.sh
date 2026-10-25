#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-realtime-etc-monitoring.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6C, agent side. Make the Wazuh agent on
#           VM 200 report changes under /etc in real time instead of at
#           the 12 hour scan, so the success indicator rules (passwd,
#           shadow, sudoers, Caddy, CrowdSec files) push within seconds.
# Usage:    Run as root on VM 200 (media server, Caddy, CrowdSec):
#             sudo bash add-realtime-etc-monitoring.sh
# Notes:    Backs up the agent ossec.conf, splits the stock line that
#           lists /etc so /etc gets realtime, validates with
#           wazuh-syscheckd -t, restarts the agent. Restores the backup
#           if any step fails. Never prints ossec.conf.
#

# ---------------- Variables ----------------
CONF_FILE="/var/ossec/etc/ossec.conf"
CONF_BACKUP="/root/ossec.conf.bak-$(date +%Y%m%d-%H%M%S)"
SYSCHECKD="/var/ossec/bin/wazuh-syscheckd"
LOG_FILE="/var/log/add-realtime-etc-monitoring.log"
OLD_LINE="<directories>/etc,/usr/bin,/usr/sbin</directories>"
NEW_LINE_1='<directories realtime="yes">/etc</directories>'
NEW_LINE_2="<directories>/usr/bin,/usr/sbin</directories>"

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
    systemctl restart wazuh-agent
    exit 1
}

# ---------------- Main ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if [ ! -f "$CONF_FILE" ] || [ ! -x "$SYSCHECKD" ] || ! systemctl list-unit-files wazuh-agent.service > /dev/null 2>&1; then
    log "ERROR: the Wazuh agent was not found on this machine. Nothing changed."
    exit 1
fi

if grep -qF "$NEW_LINE_1" "$CONF_FILE"; then
    log "OK: /etc is already monitored in real time. Nothing to do."
    exit 0
fi

if [ "$(grep -cF "$OLD_LINE" "$CONF_FILE")" -ne 1 ]; then
    log "ERROR: expected exactly one stock /etc directories line in $CONF_FILE. Nothing changed."
    exit 1
fi

if cp -p "$CONF_FILE" "$CONF_BACKUP"; then
    log "OK: backed up to $CONF_BACKUP"
else
    log "ERROR: could not back up $CONF_FILE. Nothing changed."
    exit 1
fi

if sed -i "s#^\( *\)$OLD_LINE#\1$NEW_LINE_1\n\1$NEW_LINE_2#" "$CONF_FILE" && grep -qF "$NEW_LINE_1" "$CONF_FILE" && grep -qF "$NEW_LINE_2" "$CONF_FILE"; then
    log "OK: /etc set to real-time monitoring"
else
    fail "could not change the directories line"
fi

if "$SYSCHECKD" -t > /dev/null 2>&1; then
    log "OK: wazuh-syscheckd -t accepted the change"
else
    fail "wazuh-syscheckd -t rejected the change"
fi

systemctl restart wazuh-agent
sleep 5
if systemctl is-active --quiet wazuh-agent; then
    log "OK: wazuh-agent restarted and is active"
else
    fail "wazuh-agent did not come back up"
fi

log "DONE: /etc on this machine is monitored in real time. Wait 2 minutes for the first scan before testing."
exit 0

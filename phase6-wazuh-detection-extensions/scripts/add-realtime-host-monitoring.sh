#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-realtime-host-monitoring.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6L, machine side. Works on every Linux
#           machine that runs Wazuh (the manager and the agents).
#           1. Real-time file monitoring of SSH authorized keys, the SSH
#              server settings, cron, and systemd units, so the 6L rules
#              push within seconds.
#           2. Installs net-tools if netstat is missing, because Wazuh's
#              built-in listening-port check uses netstat and reports
#              nothing without it.
# Usage:    Run as root on each Linux machine:
#             bash add-realtime-host-monitoring.sh
# Notes:    Backs up ossec.conf, appends one block, validates with
#           wazuh-syscheckd -t, restarts Wazuh on this machine. Restores
#           the backup if any step fails. Never prints ossec.conf.
#

# ---------------- Variables ----------------
CONF_FILE="/var/ossec/etc/ossec.conf"
CONF_BACKUP="/root/ossec.conf.bak-$(date +%Y%m%d-%H%M%S)"
SYSCHECKD="/var/ossec/bin/wazuh-syscheckd"
LOG_FILE="/var/log/add-realtime-host-monitoring.log"
MARKER="add-realtime-host-monitoring.sh"
SERVICE=""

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
    systemctl restart "$SERVICE"
    exit 1
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: real-time host monitoring on $(hostname)"

if systemctl cat wazuh-manager.service > /dev/null 2>&1; then
    SERVICE="wazuh-manager"
elif systemctl cat wazuh-agent.service > /dev/null 2>&1; then
    SERVICE="wazuh-agent"
fi

if [ -n "$SERVICE" ] && [ -f "$CONF_FILE" ] && [ -x "$SYSCHECKD" ]; then
    log "OK: Wazuh found on this machine (service $SERVICE)"
else
    log "ERROR: Wazuh was not found on this machine. Nothing was changed."
    exit 1
fi

if grep -q "$MARKER" "$CONF_FILE"; then
    log "OK: real-time host monitoring is already in place. Nothing to do."
    exit 0
fi

# ---------------- netstat for the listening-port check ----------------
if command -v netstat > /dev/null; then
    log "OK: netstat is present"
else
    if DEBIAN_FRONTEND=noninteractive apt-get install -y net-tools > /dev/null 2>&1 && command -v netstat > /dev/null; then
        log "OK: installed net-tools (netstat was missing, so the listening-port check was reporting nothing)"
    else
        log "WARNING: netstat is missing and net-tools could not be installed. The listening-port alert will not work on this machine."
    fi
fi

# ---------------- Back up and append ----------------
if cp -p "$CONF_FILE" "$CONF_BACKUP"; then
    log "OK: backed up to $CONF_BACKUP"
else
    log "ERROR: could not back up $CONF_FILE. Nothing was changed."
    exit 1
fi

if cat >> "$CONF_FILE" << 'EOF_CONF'

<!-- Added 2026-10-04 by add-realtime-host-monitoring.sh (Phase 6 extension 6L).
     Real-time monitoring of SSH keys, SSH server settings, cron, and systemd units.
     Paths that do not exist on a machine are skipped by Wazuh. -->
<ossec_config>
  <syscheck>
    <directories realtime="yes">/root/.ssh,/home/*/.ssh</directories>
    <directories realtime="yes">/etc/ssh,/etc/cron.d,/etc/cron.daily,/etc/cron.hourly,/var/spool/cron,/etc/systemd/system</directories>
  </syscheck>
</ossec_config>
EOF_CONF
then
    log "OK: real-time monitoring appended to $CONF_FILE"
else
    fail "could not write to $CONF_FILE"
fi

# ---------------- Validate and restart ----------------
if "$SYSCHECKD" -t > /dev/null 2>&1; then
    log "OK: wazuh-syscheckd -t accepted the change"
else
    fail "wazuh-syscheckd -t rejected the change"
fi

log "Restarting $SERVICE. On the manager this can take a minute."
systemctl restart "$SERVICE"
sleep 5
if systemctl is-active --quiet "$SERVICE"; then
    log "OK: $SERVICE restarted and is active"
else
    fail "$SERVICE did not come back up"
fi

log "DONE: real-time host monitoring is on for $(hostname). Wait 2 minutes for the first scan before testing."
exit 0

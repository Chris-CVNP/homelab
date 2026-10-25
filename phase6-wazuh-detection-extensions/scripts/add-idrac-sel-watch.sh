#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-idrac-sel-watch.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6K, hardware part, host side. Send new
#           entries from the server's hardware event log (the iDRAC
#           System Event Log) to Wazuh. Read locally with ipmitool, so it
#           needs no iDRAC license and no iDRAC network connection.
#           1. Installs the helper /usr/local/sbin/check-idrac-sel.sh.
#           2. Has the Wazuh agent run it every 5 minutes.
# Usage:    Run as root on the Proxmox host (R320):
#             bash add-idrac-sel-watch.sh
# Notes:    Needs ipmitool (already installed). Backs up the agent
#           ossec.conf, appends one block, validates with
#           wazuh-logcollector -t, restarts the agent. Undoes everything
#           if any step fails. Never prints ossec.conf.
#

# ---------------- Variables ----------------
CONF_FILE="/var/ossec/etc/ossec.conf"
CONF_BACKUP="/root/ossec.conf.bak-$(date +%Y%m%d-%H%M%S)"
LOGCOLLECTOR="/var/ossec/bin/wazuh-logcollector"
HELPER="/usr/local/sbin/check-idrac-sel.sh"
STATE_DIR="/var/lib/idrac-sel-watch"
LOG_FILE="/var/log/add-idrac-sel-watch.log"
MARKER="add-idrac-sel-watch.sh"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

undo() {
    log "ERROR: $1"
    if [ -f "$CONF_BACKUP" ]; then
        if cp -p "$CONF_BACKUP" "$CONF_FILE"; then
            log "OK: restored $CONF_FILE from $CONF_BACKUP"
        else
            log "ERROR: could not restore. The backup is at $CONF_BACKUP"
        fi
        systemctl restart wazuh-agent
    fi
    rm -rf "$HELPER" "$STATE_DIR"
    log "OK: removed the helper and its state"
    exit 1
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: hardware event log watch"

if [ -f "$CONF_FILE" ] && [ -x "$LOGCOLLECTOR" ] && command -v ipmitool > /dev/null && [ -e /dev/ipmi0 ]; then
    log "OK: Wazuh agent, ipmitool, and /dev/ipmi0 found"
else
    log "ERROR: the Wazuh agent, ipmitool, or /dev/ipmi0 is missing. Nothing was changed."
    exit 1
fi

if grep -q "$MARKER" "$CONF_FILE" && [ -x "$HELPER" ]; then
    log "OK: the hardware event log watch is already in place. Nothing to do."
    exit 0
fi

if grep -q "$MARKER" "$CONF_FILE" || [ -e "$HELPER" ]; then
    log "ERROR: part of this change already exists. Nothing was changed."
    exit 1
fi

# ---------------- Install the helper ----------------
if cat > "$HELPER" << 'EOF_HELPER'
#!/bin/bash
#
# Script:   check-idrac-sel.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Print new entries from the hardware event log since the last
#           run. Run by the Wazuh agent every 5 minutes.
# Output:   sel-usage N            percent of the log in use (every run)
#           sel-new <entry>        one line per new entry
#           sel-reset ...          the log got shorter (cleared or reset)
#           sel-error ...          the log could not be read
#

# ---------------- Variables ----------------
STATE_FILE="/var/lib/idrac-sel-watch/entries"
MAX_NEW=20

# ---------------- Main ----------------
INFO="$(timeout 30 ipmitool sel info 2> /dev/null)"
ENTRIES="$(echo "$INFO" | awk -F: '/^Entries/ { gsub(/ /, "", $2); print $2 }')"
PERCENT="$(echo "$INFO" | awk -F: '/^Percent Used/ { gsub(/[ %]/, "", $2); print $2 }')"

if ! [[ "$ENTRIES" =~ ^[0-9]+$ ]]; then
    echo "sel-error could not read the hardware event log"
    exit 1
fi

if ! [[ "$PERCENT" =~ ^[0-9]+$ ]]; then
    PERCENT=0
fi

LAST="$(cat "$STATE_FILE" 2> /dev/null)"
echo "$ENTRIES" > "$STATE_FILE"
echo "sel-usage $PERCENT"

if ! [[ "$LAST" =~ ^[0-9]+$ ]]; then
    exit 0
fi

if [ "$ENTRIES" -gt "$LAST" ]; then
    NEW=$((ENTRIES - LAST))
    if [ "$NEW" -gt "$MAX_NEW" ]; then
        NEW="$MAX_NEW"
    fi
    timeout 240 ipmitool sel elist last "$NEW" 2> /dev/null | sed 's/  */ /g; s/^ //; s/ $//' | while read -r LINE; do
        echo "sel-new $LINE"
    done
elif [ "$ENTRIES" -lt "$LAST" ]; then
    echo "sel-reset entries went from $LAST to $ENTRIES"
fi
exit 0
EOF_HELPER
then
    chmod 750 "$HELPER"
    mkdir -p "$STATE_DIR"
    log "OK: helper installed at $HELPER"
else
    undo "could not write $HELPER"
fi

FIRST="$("$HELPER" 2>&1)"
if echo "$FIRST" | grep -qE '^sel-usage [0-9]+$'; then
    log "OK: helper first run read the hardware event log (${FIRST#sel-usage } percent used)"
else
    undo "helper first run returned '$FIRST'"
fi

# ---------------- Back up and append to ossec.conf ----------------
if cp -p "$CONF_FILE" "$CONF_BACKUP"; then
    log "OK: backed up to $CONF_BACKUP"
else
    undo "could not back up $CONF_FILE"
fi

if cat >> "$CONF_FILE" << 'EOF_CONF'

<!-- Added 2026-10-04 by add-idrac-sel-watch.sh (Phase 6 extension 6K).
     Reports new hardware event log entries every 5 minutes. -->
<ossec_config>
  <localfile>
    <log_format>command</log_format>
    <command>/usr/local/sbin/check-idrac-sel.sh</command>
    <alias>idrac-sel</alias>
    <frequency>300</frequency>
  </localfile>
</ossec_config>
EOF_CONF
then
    log "OK: command appended to $CONF_FILE"
else
    undo "could not write to $CONF_FILE"
fi

# ---------------- Validate and restart ----------------
if "$LOGCOLLECTOR" -t > /dev/null 2>&1; then
    log "OK: wazuh-logcollector -t accepted the change"
else
    undo "wazuh-logcollector -t rejected the change"
fi

systemctl restart wazuh-agent
sleep 5
if systemctl is-active --quiet wazuh-agent; then
    log "OK: wazuh-agent restarted and is active"
else
    undo "wazuh-agent did not come back up"
fi

log "DONE: the hardware event log is checked every 5 minutes."
exit 0

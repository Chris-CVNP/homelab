#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   fix-wazuh-rule-100600.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6J fix. The live test showed the Windows
#           "Security log cleared" event (1102) lands on stock rule 63103
#           (level 5), not 60117, so rule 100600 never fired. This makes
#           100600 a child of both.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash fix-wazuh-rule-100600.sh
# Notes:    Backs up local_rules.xml, changes one line, validates with
#           wazuh-analysisd -t, restarts the manager. Restores the backup
#           if any step fails.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/fix-wazuh-rule-100600.log"
OLD_SID="<if_sid>60117</if_sid>"
NEW_SID="<if_sid>60117,63103</if_sid>"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    if cp -p "$RULES_BACKUP" "$RULES_FILE"; then
        log "OK: restored $RULES_FILE from $RULES_BACKUP"
    else
        log "ERROR: could not restore. The backup is at $RULES_BACKUP"
    fi
    systemctl restart wazuh-manager
    exit 1
}

# ---------------- Main ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if [ ! -f "$RULES_FILE" ] || [ ! -x "$ANALYSISD" ]; then
    log "ERROR: $RULES_FILE or $ANALYSISD not found. Nothing changed."
    exit 1
fi

if grep -qF "$NEW_SID" "$RULES_FILE"; then
    log "OK: rule 100600 already follows both stock rules. Nothing to do."
    exit 0
fi

if [ "$(sed -n '/rule id="100600"/,/<\/rule>/p' "$RULES_FILE" | grep -cF "$OLD_SID")" -ne 1 ]; then
    log "ERROR: rule 100600 with its original parent was not found. Nothing changed."
    exit 1
fi

if cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up to $RULES_BACKUP"
else
    log "ERROR: could not back up $RULES_FILE. Nothing changed."
    exit 1
fi

if sed -i "/rule id=\"100600\"/,/<\/rule>/ s#$OLD_SID#$NEW_SID#" "$RULES_FILE" && grep -qF "$NEW_SID" "$RULES_FILE"; then
    log "OK: rule 100600 now follows stock rules 60117 and 63103"
else
    fail "could not change rule 100600"
fi

if "$ANALYSISD" -t > /dev/null 2>&1; then
    log "OK: wazuh-analysisd -t accepted the ruleset"
else
    fail "wazuh-analysisd -t rejected the ruleset"
fi

log "Restarting wazuh-manager. This can take several minutes."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and is active"
else
    fail "wazuh-manager did not come back up"
fi

log "DONE: rule 100600 fixed. Test it with a real log clear."
exit 0

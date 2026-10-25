#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   tune-wazuh-rule-100504.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6L tuning. The live test showed one crontab
#           edit sends several pushes from rule 100504, because the
#           crontab command writes temporary files (tmp.XXXXXX) next to
#           the real crontab. Rule 100506 logs those temporary files
#           without pushing. The real crontab file still pushes.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash tune-wazuh-rule-100504.sh
# Notes:    Backs up local_rules.xml, appends one rule, validates with
#           wazuh-analysisd -t, restarts the manager. Restores the backup
#           if any step fails.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/tune-wazuh-rule-100504.log"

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

if grep -q 'rule id="100506"' "$RULES_FILE"; then
    log "OK: rule 100506 is already in place. Nothing to do."
    exit 0
fi

if ! grep -q 'rule id="100504"' "$RULES_FILE"; then
    log "ERROR: rule 100504 is not in $RULES_FILE. Nothing changed."
    exit 1
fi

if cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up to $RULES_BACKUP"
else
    log "ERROR: could not back up $RULES_FILE. Nothing changed."
    exit 1
fi

if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Added 2026-10-04 by tune-wazuh-rule-100504.sh (Phase 6 extension 6L tuning). -->
<group name="local,syscheck,linux_host,">

  <rule id="100506" level="3">
    <if_sid>100504</if_sid>
    <field name="file">^/var/spool/cron/crontabs/tmp.</field>
    <description>Linux: temporary file written by the crontab command: $(file). Logged only.</description>
  </rule>

</group>
EOF_RULES
then
    log "OK: rule 100506 appended"
else
    fail "could not write to $RULES_FILE"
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

log "DONE: crontab temporary files no longer push."
exit 0

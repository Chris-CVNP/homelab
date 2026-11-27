#!/bin/bash
#
# Script:   fix-quiet-window-apparmor-v1-20261119.sh
# Author:   SteelByte
# Date:     2026-11-19
# Host:     VM 202 (Wazuh manager, hostname wazuh). Run as root.
# Purpose:  1. Rule 100459 (R320 guest config changes during the nightly
#              backup, logged only) never matched: the Wazuh rule engine runs
#              on UTC (alert timestamps are +0000) and the window was written
#              in Central time. Window changes from 01:10-02:45 to 06:10-08:45
#              (UTC), which covers the 01:15 backup in CST and CDT.
#           2. New rule 100653 (logged only): the CIS Ubuntu 24.04 check 35538
#              "Ensure all AppArmor Profiles are in enforce or complain mode"
#              going from passed to failed. It flips every 12 hours because
#              Ubuntu 24.04 ships about 90 stock profiles in unconfined mode
#              (browsers, Steam, etc.); no process is unconfined. Every other
#              security check still pushes through rule 100651.
#           Backs up the rules, checks the config, restarts the manager, and
#           restores automatically if anything fails.
#           Editing the rules file sends one expected push from your own
#           "Wazuh files changed" alert (unless the push limit holds it).
# Usage:    bash /home/****/fix-quiet-window-apparmor-v1-20261119.sh
#

# ---------------- Variables ----------------
EXPECTED_HOST="wazuh"
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
ALERTS_DIR="/var/ossec/logs/alerts"
STAMP="$(date '+%Y%m%d-%H%M%S')"
RULES_BAK="/root/local_rules.xml.bak-window-apparmor-$STAMP"
LOG_FILE="/var/log/fix-push-notifications.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore_and_exit() {
    log "FAILED: $1"
    cp -p "$RULES_BAK" "$RULES_FILE"
    systemctl restart wazuh-manager
    log "RESTORED: $RULES_FILE put back from $RULES_BAK and the manager restarted."
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if [ "$(grep -c '<time>01:10-02:45</time>' "$RULES_FILE")" != "1" ]; then
    log "ERROR: rule 100459 window not found exactly once. Nothing was changed."
    exit 1
fi
if grep -q 'rule id="100653"' "$RULES_FILE" || ! grep -q '<rule id="100651" level="10">' "$RULES_FILE"; then
    log "ERROR: rule 100653 already exists or 100651 is not as expected. Nothing was changed."
    exit 1
fi
FOUND=$({ zcat "$ALERTS_DIR"/2026/Nov/ossec-alerts-*.json.gz 2>/dev/null; cat "$ALERTS_DIR/alerts.json"; } | python3 -I -c '
import sys,json
n=0
for l in sys.stdin:
    try: a=json.loads(l)
    except Exception: continue
    c=a.get("data",{}).get("sca",{}).get("check",{})
    if a.get("rule",{}).get("id")=="100651" and str(c.get("id"))=="35538": n+=1
print(n)')
if [ "${FOUND:-0}" -gt 0 ]; then
    log "OK: $FOUND past 100651 alerts carry sca.check.id 35538 (the field the new rule matches)."
else
    log "ERROR: no 100651 alert with sca.check.id 35538 found; field name not confirmed. Nothing was changed."
    exit 1
fi

# ---------------- Backup and edit ----------------
if cp -p "$RULES_FILE" "$RULES_BAK"; then
    log "OK: backup saved to $RULES_BAK"
else
    log "ERROR: backup failed. Nothing was changed."
    exit 1
fi
if sed -i 's|<time>01:10-02:45</time>|<time>06:10-08:45</time>|' "$RULES_FILE" && cat >> "$RULES_FILE" <<'XMLEOF'

<!-- Ubuntu 24.04 stock unconfined AppArmor profiles, added 2026-11-19 by fix-quiet-window-apparmor-v1-20261119.sh. Logged only (no push). -->
<group name="local,push_tuning,">

  <rule id="100653" level="3">
    <if_sid>100651</if_sid>
    <field name="sca.check.id">^35538$</field>
    <description>Wazuh: AppArmor profile check failed again (Ubuntu 24.04 stock unconfined profiles, accepted, logged only)</description>
  </rule>

</group>
XMLEOF
then
    log "OK: 100459 window set to 06:10-08:45 (UTC); rule 100653 added."
else
    restore_and_exit "could not edit the rules file."
fi
if "$ANALYSISD" -t > /tmp/window-apparmor-test.txt 2>&1; then
    log "OK: wazuh-analysisd -t config check passed."
else
    tail -n 5 /tmp/window-apparmor-test.txt | tee -a "$LOG_FILE"
    restore_and_exit "wazuh-analysisd -t config check failed."
fi
if systemctl restart wazuh-manager && sleep 15 && systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and active."
else
    restore_and_exit "wazuh-manager did not come back up."
fi
rm -f /tmp/window-apparmor-test.txt
log "DONE: backup window fixed and AppArmor check logged only. Backup: $RULES_BAK"
exit 0

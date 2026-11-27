#!/bin/bash
#
# Script:   add-veeam-desktop-rules-v1-20261108.sh
# Author:   SteelByte
# Date:     2026-11-08
# Purpose:  VM 202: Wazuh rules for the desktop's Veeam Agent results
#           (event 190 "Backup Job Finished", 191 "Backup Job Retry" in the
#           "Veeam Agent" log), placed after rule 100612 in the desktop range.
#             100613 level 12: backup finished with Error   (push)
#             100614 level 10: backup finished with Warning, or a retry (push)
#             100615 level 3:  backup finished with Success (logged only)
#           Backup of local_rules.xml, configuration test (wazuh-analysisd -t),
#           manager restart; the original rules come back automatically on any
#           failure. wazuh-logtest cannot replay Windows event channel events
#           with the stock rule 60000, so the end-to-end test is a real test
#           event written on the desktop afterwards.
# Usage:    sudo bash /home/****/add-veeam-desktop-rules-v1-20261108.sh    (on VM 202)
#

# ---------------- Variables ----------------
EXPECTED_HOST="wazuh"
RULES="/var/ossec/etc/rules/local_rules.xml"
STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP="/root/local_rules.xml.bak-$STAMP"
LOG_FILE="/var/log/add-veeam-desktop-rules.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

restore() {
    cp -p "$BACKUP" "$RULES" && chown root:wazuh "$RULES" 2>/dev/null
    systemctl restart wazuh-manager
    log "ROLLBACK: $RULES put back from $BACKUP and the manager restarted"
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root (sudo bash ...)."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
for R in 100613 100614 100615; do
    grep -q "id=\"$R\"" "$RULES" && fail "rule $R already exists. Nothing was changed."
done
grep -q 'id="100612"' "$RULES" || fail "rule 100612 not found. Nothing was changed."

# ---------------- 1. Backup ----------------
cp -p "$RULES" "$BACKUP" || fail "could not back up $RULES. Nothing was changed."
log "OK 1: backup $BACKUP"

# ---------------- 2. Add the rules after 100612 ----------------
if ! python3 -I - "$RULES" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
i = s.find('<rule id="100612"')
j = s.find("</rule>\n", i)
if i < 0 or j < 0:
    print("STOP: end of rule 100612 not found"); sys.exit(1)
j += len("</rule>\n")
add = '''
  <rule id="100613" level="12">
    <if_sid>60011</if_sid>
    <field name="win.system.providerName">^Veeam Agent$</field>
    <field name="win.system.eventID">^190$</field>
    <options>no_full_log</options>
    <description>DESKTOP BACKUP FAILED (Veeam): $(win.system.message)</description>
  </rule>

  <rule id="100614" level="10">
    <if_sid>60010</if_sid>
    <field name="win.system.providerName">^Veeam Agent$</field>
    <field name="win.system.eventID">^190$|^191$</field>
    <options>no_full_log</options>
    <description>Desktop backup warning or retry (Veeam): $(win.system.message)</description>
  </rule>

  <rule id="100615" level="3">
    <if_sid>60009</if_sid>
    <field name="win.system.providerName">^Veeam Agent$</field>
    <field name="win.system.eventID">^190$</field>
    <options>no_full_log</options>
    <description>Desktop backup OK (Veeam): $(win.system.message)</description>
  </rule>
'''
s = s[:j] + add + s[j:]
open(p, "w", encoding="utf-8").write(s)
print("ADDED")
PY
then
    restore
    fail "could not add the rules; the original is back in place"
fi
chown root:wazuh "$RULES" 2>/dev/null
log "OK 2: rules 100613 to 100615 added after 100612"

# ---------------- 3. Configuration test ----------------
if ! /var/ossec/bin/wazuh-analysisd -t >/dev/null 2>&1; then
    /var/ossec/bin/wazuh-analysisd -t 2>&1 | tail -n 5 | tee -a "$LOG_FILE"
    restore
    fail "the configuration test failed (see above); the original rules are back in place"
fi
log "OK 3: wazuh-analysisd configuration test passed"

# ---------------- 4. Restart ----------------
if ! systemctl restart wazuh-manager || ! systemctl is-active --quiet wazuh-manager; then
    restore
    fail "wazuh-manager did not restart with the new rules; the original rules are back in place"
fi
log "DONE: rules 100613 to 100615 live, wazuh-manager restarted. Backup $BACKUP. Next: the desktop step and its test event."
exit 0

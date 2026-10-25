#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-windows-desktop-rules.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6J, manager side. Push rules for the
#           Windows desktop agent (STEELBYTE-DESKTOP).
#             100600 level 12  Security log cleared (event 1102)
#             100601 level 12  audit policy changed (4719)
#             100602 level 12  user account created (4720)
#             100603 level 12  user added to a local group (4732)
#             100604 level 10  scheduled task created (4698)
#             100605 level 3   ... under \Microsoft\ (Windows' own tasks)
#             100606 level 10  new service installed (7045)
#             100607 level 3   ... Microsoft Defender driver updates
#           Also keeps the desktop being switched off from pushing:
#             100408 level 3   desktop agent disconnected (logged only)
#             100409 level 3   desktop agent stopped (logged only)
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-windows-desktop-rules.sh
# Notes:    Backs up local_rules.xml, appends, validates with
#           wazuh-analysisd -t, tests the two agent rules with
#           wazuh-logtest, restarts the manager. Restores the backup if
#           any step fails. Windows event rules cannot be fed to
#           wazuh-logtest; they are tested with real events afterwards.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/add-windows-desktop-rules.log"
FAILED=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    if cp -p "$RULES_BACKUP" "$RULES_FILE"; then
        log "OK: restored $RULES_FILE from $RULES_BACKUP"
    else
        log "ERROR: restore failed. The backup is $RULES_BACKUP"
    fi
}

# run_test EXPECTED_ID LABEL LINE
run_test() {
    local got
    got=$(printf '%s\n' "$3" | "$LOGTEST" 2>&1 | grep -o "id: '[0-9]*'" | tail -1 | grep -o '[0-9]*')
    if [ "$got" = "$1" ]; then
        log "PASS: $2 -> rule $got"
    else
        log "FAIL: $2 -> expected rule $1, got '${got:-no rule}'"
        FAILED=$((FAILED + 1))
    fi
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: Windows desktop rules"

if [ -f "$RULES_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: rules file and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100600"' "$RULES_FILE"; then
    log "OK: the Windows desktop rules are already in place. Nothing to do."
    exit 0
fi

if ! grep -q 'rule id="100401"' "$RULES_FILE"; then
    log "ERROR: rules 100400 and 100401 (watch-the-watchers) are not in $RULES_FILE. Nothing was changed."
    exit 1
fi

if grep -qE 'rule id="(1006[0-4][0-9]|100408|100409)"' "$RULES_FILE"; then
    log "ERROR: a rule ID this script uses already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100600 to 100649, 100408, and 100409 are free"
fi

# ---------------- Back up ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up to $RULES_BACKUP"
else
    log "ERROR: could not back up. Nothing was changed."
    exit 1
fi

# ---------------- Append the rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Windows desktop rules, added 2026-10-04 by add-windows-desktop-rules.sh (Phase 6 extension 6J).
     Levels: 12 urgent, 10 push, below 10 logged only. Parents are the stock Windows rules. -->
<group name="windows,local,windows_desktop,">

  <rule id="100600" level="12">
    <if_sid>60117</if_sid>
    <description>Windows: the SECURITY LOG was CLEARED on $(win.system.computer). Attackers do this to hide their tracks.</description>
    <options>no_full_log</options>
  </rule>

  <rule id="100601" level="12">
    <if_sid>60112</if_sid>
    <field name="win.system.eventID">^4719$</field>
    <description>Windows: the AUDIT POLICY was changed on $(win.system.computer). This can switch off logging.</description>
    <options>no_full_log</options>
  </rule>

  <rule id="100602" level="12">
    <if_sid>60109</if_sid>
    <field name="win.system.eventID">^4720$</field>
    <description>Windows: a NEW USER ACCOUNT was created on $(win.system.computer): $(win.eventdata.targetUserName), by $(win.eventdata.subjectUserName).</description>
    <options>no_full_log</options>
  </rule>

  <rule id="100603" level="12">
    <if_sid>60144</if_sid>
    <description>Windows: a user was ADDED TO A LOCAL GROUP on $(win.system.computer): group $(win.eventdata.targetUserName), by $(win.eventdata.subjectUserName).</description>
    <options>no_full_log</options>
  </rule>

  <rule id="100604" level="10">
    <if_sid>60228</if_sid>
    <description>Windows: a SCHEDULED TASK was created on $(win.system.computer): $(win.eventdata.taskName), by $(win.eventdata.subjectUserName).</description>
    <options>no_full_log</options>
  </rule>

  <rule id="100605" level="3">
    <if_sid>100604</if_sid>
    <field name="win.eventdata.taskName" type="pcre2">^\\Microsoft\\</field>
    <description>Windows: scheduled task created under \Microsoft\ (Windows' own tasks): $(win.eventdata.taskName)</description>
    <options>no_full_log</options>
  </rule>

  <rule id="100606" level="10">
    <if_sid>61138</if_sid>
    <description>Windows: a NEW SERVICE was installed on $(win.system.computer): $(win.eventdata.serviceName) running $(win.eventdata.imagePath)</description>
    <options>no_full_log</options>
  </rule>

  <rule id="100607" level="3">
    <if_sid>100606</if_sid>
    <field name="win.eventdata.imagePath" type="pcre2">(?i)\\Microsoft\\Windows Defender\\</field>
    <description>Windows: Microsoft Defender driver service installed (routine definition update): $(win.eventdata.serviceName)</description>
    <options>no_full_log</options>
  </rule>

</group>

<!-- The desktop is switched off and put to sleep in normal use, so its agent
     going quiet is logged, not pushed. Children of the 6D rules 100400 and 100401. -->
<group name="ossec,monitoring_health,">

  <rule id="100408" level="3">
    <if_sid>100400</if_sid>
    <match>'STEELBYTE-DESKTOP</match>
    <description>Wazuh: the desktop agent disconnected (desktop off or asleep). Logged only.</description>
  </rule>

  <rule id="100409" level="3">
    <if_sid>100401</if_sid>
    <match>'STEELBYTE-DESKTOP</match>
    <description>Wazuh: the desktop agent stopped (desktop shutting down). Logged only.</description>
  </rule>

</group>
EOF_RULES
then
    log "OK: rules appended to $RULES_FILE"
else
    log "ERROR: could not write to $RULES_FILE"
    restore
    exit 1
fi

# ---------------- Validate ----------------
if "$ANALYSISD" -t > /dev/null 2>&1; then
    log "OK: wazuh-analysisd -t accepted the ruleset"
else
    log "ERROR: wazuh-analysisd -t rejected the ruleset"
    restore
    exit 1
fi

# ---------------- Test the agent rules (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."
run_test 100408 "desktop agent disconnected (no push)" "ossec: Agent disconnected: 'STEELBYTE-DESKTOP-any'."
run_test 100409 "desktop agent stopped (no push)" "ossec: Agent stopped: 'STEELBYTE-DESKTOP->any'."
run_test 100400 "a server agent disconnected (still pushes)" "ossec: Agent disconnected: 'GLPI-01-any'."
run_test 100401 "a server agent stopped (still pushes)" "ossec: Agent stopped: 'GLPI-01->any'."

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 4 rule tests passed"
fi

# ---------------- Restart the manager ----------------
log "Restarting wazuh-manager. This can take several minutes."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and is active"
else
    log "ERROR: wazuh-manager did not come back up. Restoring the backup and restarting."
    restore
    systemctl restart wazuh-manager
    if systemctl is-active --quiet wazuh-manager; then
        log "OK: wazuh-manager is active again on the old file"
    else
        log "ERROR: wazuh-manager is still down. Check: journalctl -u wazuh-manager"
    fi
    exit 1
fi

log "DONE: rules 100600 to 100607, 100408, and 100409 are live."
exit 0

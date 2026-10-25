#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-watchers-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Watch the watchers (Phase 6 extension 6D), manager side.
#           1. Push when a Wazuh agent disconnects, is stopped, or is
#              removed (children of stock rules 504, 506, 505).
#           2. Push when the CrowdSec engine or firewall bouncer on VM 200
#              is not running (reads the service check the VM 200 agent
#              sends once add-crowdsec-service-check.sh is installed).
#           3. Monitor Wazuh's own rules, decoders, integrations, and the
#              files directly in /var/ossec/etc in real time, and push
#              when any of them is added, changed, or deleted.
#           Rule IDs 100400 to 100405.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-watchers-wazuh-rules.sh
# Notes:    Backs up local_rules.xml and ossec.conf, appends to both,
#           validates with wazuh-analysisd -t and wazuh-syscheckd -t,
#           tests the rules with wazuh-logtest, then restarts the manager.
#           Restores both files automatically if any step fails. Never
#           prints ossec.conf, and file content diffs are left off, so
#           the Pushover key in ossec.conf is never copied anywhere.
#

# ---------------- Variables ----------------
RULES_DIR="/var/ossec/etc/rules"
RULES_FILE="$RULES_DIR/local_rules.xml"
CONF_FILE="/var/ossec/etc/ossec.conf"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BACKUP="/root/local_rules.xml.bak-$STAMP"
CONF_BACKUP="/root/ossec.conf.bak-$STAMP"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
SYSCHECKD="/var/ossec/bin/wazuh-syscheckd"
LOG_FILE="/var/log/add-watchers-wazuh-rules.log"
MARKER="add-watchers-wazuh-rules.sh"
FAILED=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    if cp -p "$RULES_BACKUP" "$RULES_FILE" && cp -p "$CONF_BACKUP" "$CONF_FILE"; then
        log "OK: restored $RULES_FILE and $CONF_FILE from the backups"
    else
        log "ERROR: restore failed. Backups are $RULES_BACKUP and $CONF_BACKUP"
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

log "START: watch-the-watchers rules and file monitoring"

if [ -f "$RULES_FILE" ] && [ -f "$CONF_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ] && [ -x "$SYSCHECKD" ]; then
    log "OK: rules file, ossec.conf, and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager is active"
else
    log "ERROR: wazuh-manager is not active. Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100400"' "$RULES_FILE" && grep -q "$MARKER" "$CONF_FILE"; then
    log "OK: the rules and the file monitoring are already in place. Nothing to do."
    exit 0
fi

if grep -rqE 'rule id="1004[0-4][0-9]"' "$RULES_DIR" || grep -q "$MARKER" "$CONF_FILE"; then
    log "ERROR: a rule ID from 100400 to 100449 or part of this change already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100400 to 100449 are free and ossec.conf has not had this change"
fi

# ---------------- Back up both files ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP" && cp -p "$CONF_FILE" "$CONF_BACKUP"; then
    log "OK: backed up to $RULES_BACKUP and $CONF_BACKUP"
else
    log "ERROR: could not back up. Nothing was changed."
    exit 1
fi

# ---------------- Append the rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Watch-the-watchers rules, added 2026-10-04 by add-watchers-wazuh-rules.sh (Phase 6 extension 6D).
     Levels: 12 urgent, 10 normal push, below 10 logged only. -->
<group name="ossec,monitoring_health,">

  <rule id="100400" level="10">
    <if_sid>504</if_sid>
    <description>Wazuh: an AGENT has DISCONNECTED. A monitored machine stopped reporting for 15 minutes. It may be off, offline, or its agent may have been killed.</description>
  </rule>

  <rule id="100401" level="10">
    <if_sid>506</if_sid>
    <description>Wazuh: an AGENT was STOPPED on a monitored machine. Expected during a reboot or an agent restart you did yourself. Otherwise investigate.</description>
  </rule>

  <rule id="100402" level="10">
    <if_sid>505</if_sid>
    <description>Wazuh: an AGENT was REMOVED from the manager.</description>
  </rule>

  <!-- CrowdSec service check sent by the VM 200 agent every 5 minutes.
       Line format: ossec: output: 'crowdsec-services': <service> <state> -->
  <rule id="100403" level="1">
    <if_sid>530</if_sid>
    <match>^ossec: output: 'crowdsec-services':</match>
    <description>CrowdSec service check result.</description>
  </rule>

  <rule id="100404" level="10" ignore="3600">
    <if_sid>100403</if_sid>
    <match type="pcre2"> (?!active$)\S+$</match>
    <description>CrowdSec: the ENGINE or the FIREWALL BOUNCER on VM 200 is NOT RUNNING. Attacks are not being detected or blocked. One push per hour while it stays down.</description>
  </rule>

</group>

<group name="local,syscheck,monitoring_health,">

  <rule id="100405" level="10">
    <if_sid>550,553,554</if_sid>
    <field name="file">^/var/ossec/etc/|^/var/ossec/integrations/</field>
    <description>Wazuh: one of its OWN rule, decoder, configuration, or integration files was added, changed, or deleted: $(file)</description>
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

# ---------------- Append the file monitoring to ossec.conf ----------------
if cat >> "$CONF_FILE" << 'EOF_CONF'

<!-- Added 2026-10-04 by add-watchers-wazuh-rules.sh (Phase 6 extension 6D).
     Real-time monitoring of Wazuh's own files. recursion_level 0 on /var/ossec/etc
     watches the files directly in it (ossec.conf, client.keys, internal options)
     without descending into shared, which the manager rewrites itself.
     report_changes is deliberately not set: ossec.conf holds the Pushover key. -->
<ossec_config>
  <syscheck>
    <directories realtime="yes">/var/ossec/etc/rules,/var/ossec/etc/decoders,/var/ossec/etc/lists,/var/ossec/integrations</directories>
    <directories realtime="yes" recursion_level="0">/var/ossec/etc</directories>
  </syscheck>
</ossec_config>
EOF_CONF
then
    log "OK: file monitoring appended to $CONF_FILE"
else
    log "ERROR: could not write to $CONF_FILE"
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

if "$SYSCHECKD" -t > /dev/null 2>&1; then
    log "OK: wazuh-syscheckd -t accepted the file monitoring settings"
else
    log "ERROR: wazuh-syscheckd -t rejected the file monitoring settings"
    restore
    exit 1
fi

# ---------------- Test the rules (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."
run_test 100400 "agent disconnected" "ossec: Agent disconnected: 'GLPI-01-any'."
run_test 100401 "agent stopped" "ossec: Agent stopped: 'GLPI-01->any'."
run_test 100402 "agent removed" "ossec: Agent removed: 'GLPI-01-any'."
run_test 100403 "CrowdSec engine running (no push)" "ossec: output: 'crowdsec-services': crowdsec active"
run_test 100404 "CrowdSec engine stopped" "ossec: output: 'crowdsec-services': crowdsec inactive"
run_test 100404 "firewall bouncer failed" "ossec: output: 'crowdsec-services': crowdsec-firewall-bouncer failed"
run_test 100403 "firewall bouncer running (no push)" "ossec: output: 'crowdsec-services': crowdsec-firewall-bouncer active"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 7 rule tests passed"
fi

# ---------------- Restart the manager ----------------
log "Restarting wazuh-manager. This can take several minutes."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and is active"
else
    log "ERROR: wazuh-manager did not come back up. Restoring the backups and restarting."
    restore
    systemctl restart wazuh-manager
    if systemctl is-active --quiet wazuh-manager; then
        log "OK: wazuh-manager is active again on the old files"
    else
        log "ERROR: wazuh-manager is still down. Check: journalctl -u wazuh-manager"
    fi
    exit 1
fi

log "DONE: rules 100400 to 100405 are live and Wazuh's own files are monitored. The file rule (100405) cannot be tested with wazuh-logtest; test it with a real file change."
exit 0

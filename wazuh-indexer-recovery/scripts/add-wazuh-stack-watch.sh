#!/bin/bash
# Script:  add-wazuh-stack-watch.sh
# Author:  SteelByte
# Date:    2026-10-06
# Purpose: Watch-the-watchers addition. Checks the Wazuh indexer, dashboard,
#          and Filebeat on VM 202 every 5 minutes and pushes an alert when
#          any of them is not running (rules 100410 and 100411).
#          Backs up both files, tests the rules, and restores on any failure.
# Usage:   sudo bash add-wazuh-stack-watch.sh

LOG_FILE="/var/log/add-wazuh-stack-watch.log"
RULES="/var/ossec/etc/rules/local_rules.xml"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BAK="/root/local_rules.xml.bak-${STAMP}"
CONF_BAK="/root/ossec.conf.bak-${STAMP}"
ALIAS="wazuh-stack-services"
LOGTEST="/var/ossec/bin/wazuh-logtest"
TEST_DOWN="ossec: output: '${ALIAS}': wazuh-indexer failed"
TEST_UP="ossec: output: '${ALIAS}': wazuh-indexer active"
TEST_STARTING="ossec: output: '${ALIAS}': wazuh-indexer activating"

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    log "Restoring both files from backup"
    cp -p "$RULES_BAK" "$RULES"
    cp -p "$CONF_BAK" "$OSSEC_CONF"
}

rule_for() {
    echo "$1" | "$LOGTEST" 2>&1 | grep -oE "id: '[0-9]+'" | head -1 | grep -oE "[0-9]+"
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo"
    exit 1
fi

if grep -q 'rule id="100410"' "$RULES" || grep -q "<alias>${ALIAS}</alias>" "$OSSEC_CONF"; then
    log "ERROR: rule 100410 or the ${ALIAS} check already exists. Nothing changed."
    exit 1
fi

if cp -p "$RULES" "$RULES_BAK" && cp -p "$OSSEC_CONF" "$CONF_BAK"; then
    log "Backups: $RULES_BAK and $CONF_BAK"
else
    log "ERROR: backup failed. Nothing changed."
    exit 1
fi

cat >> "$RULES" <<'EOF'

<!-- Added 2026-10-06 by add-wazuh-stack-watch.sh.
     Wazuh stack service check run on VM 202 every 5 minutes.
     Line format: ossec: output: 'wazuh-stack-services': <service> <state> -->
<group name="local,monitoring_health,">

  <rule id="100410" level="1">
    <if_sid>530</if_sid>
    <match>^ossec: output: 'wazuh-stack-services':</match>
    <description>Wazuh stack service check result.</description>
  </rule>

  <rule id="100411" level="10" ignore="3600">
    <if_sid>100410</if_sid>
    <match type="pcre2"> (?!active$|activating$)\S+$</match>
    <description>Wazuh: the INDEXER, DASHBOARD, or FILEBEAT on VM 202 is NOT RUNNING. Alerts still push, but the dashboard is not being fed. One push per hour while it stays down.</description>
  </rule>

</group>
EOF

cat >> "$OSSEC_CONF" <<'EOF'

<!-- Added 2026-10-06 by add-wazuh-stack-watch.sh.
     State of the Wazuh indexer, dashboard, and Filebeat every 5 minutes. -->
<ossec_config>
  <localfile>
    <log_format>command</log_format>
    <command>for s in wazuh-indexer wazuh-dashboard filebeat; do echo "$s $(systemctl is-active $s)"; done</command>
    <alias>wazuh-stack-services</alias>
    <frequency>300</frequency>
  </localfile>
</ossec_config>
EOF

log "Rules and service check added. Testing."

FAIL=0
GOT=$(rule_for "$TEST_DOWN")
if [ "$GOT" = "100411" ]; then log "PASS: failed state fires 100411"; else log "FAIL: failed state gave rule '$GOT', expected 100411"; FAIL=1; fi

GOT=$(rule_for "$TEST_UP")
if [ "$GOT" = "100410" ]; then log "PASS: active state stays at 100410"; else log "FAIL: active state gave rule '$GOT', expected 100410"; FAIL=1; fi

GOT=$(rule_for "$TEST_STARTING")
if [ "$GOT" = "100410" ]; then log "PASS: activating state stays at 100410"; else log "FAIL: activating state gave rule '$GOT', expected 100410"; FAIL=1; fi

if [ "$FAIL" -ne 0 ]; then
    restore
    log "ERROR: rule test failed. Files restored, manager not restarted."
    exit 1
fi

log "Restarting wazuh-manager"
if systemctl restart wazuh-manager && [ "$(systemctl is-active wazuh-manager)" = "active" ]; then
    log "wazuh-manager: active"
else
    restore
    systemctl restart wazuh-manager
    log "ERROR: manager did not restart cleanly. Files restored. Manager now: $(systemctl is-active wazuh-manager)"
    exit 1
fi

log "Done. Rules 100410 and 100411 are live. First check runs within 5 minutes."

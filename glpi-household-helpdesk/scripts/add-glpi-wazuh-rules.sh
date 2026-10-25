#!/bin/bash
#
# Script:   add-glpi-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-03
# Purpose:  Add the Wazuh rules that turn GLPI ticket notifier lines into
#           level 10 alerts, which the existing custom-pushover
#           integration sends to the phone. Rule IDs 100710 to 100712.
# Usage:    Run as root on the Wazuh manager (VM 202):
#           sudo bash /root/add-glpi-wazuh-rules.sh
# Notes:    Backs up local_rules.xml, appends the rules, tests them with
#           wazuh-logtest against a sample line, and only then restarts
#           the manager. Restores the backup automatically if the test
#           fails or the manager does not come back up. Safe to run again.
#

# ---------------- Variables ----------------
RULES_DIR="/var/ossec/etc/rules"
RULES_FILE="$RULES_DIR/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOGTEST="/var/ossec/bin/wazuh-logtest"
LOG_FILE="/var/log/add-glpi-wazuh-rules.log"
SAMPLE_TICKET='{"glpi": {"program": "glpi-ticket-notify", "event": "ticket_created", "ticket_id": "999", "title": "Sample ticket for rule test", "type": "Incident", "created_by": "sampleuser", "created_by_name": "Sample User", "requester": "sampleuser", "created": "2026-10-03 15:00:00"}}'
SAMPLE_ERROR='{"glpi":{"program":"glpi-ticket-notify","event":"notifier_error","detail":"sample failure for rule test"}}'

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    if cp -p "$RULES_BACKUP" "$RULES_FILE"; then
        log "OK: restored $RULES_FILE from $RULES_BACKUP"
    else
        log "ERROR: could not restore $RULES_FILE. The backup is at $RULES_BACKUP"
    fi
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: add GLPI ticket rules to Wazuh"

if [ -f "$RULES_FILE" ] && [ -x "$LOGTEST" ]; then
    log "OK: $RULES_FILE and wazuh-logtest found"
else
    log "ERROR: $RULES_FILE or $LOGTEST not found. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager is active"
else
    log "ERROR: wazuh-manager is not active. Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100711"' "$RULES_FILE"; then
    log "OK: GLPI rules are already in $RULES_FILE. Nothing to do."
    exit 0
fi

if grep -rqE 'rule id="10071[0-2]"' "$RULES_DIR"; then
    log "ERROR: a rule ID from 100710 to 100712 is already used in $RULES_DIR. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100710 to 100712 are free"
fi

# ---------------- Back up, then append the rules ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up rules to $RULES_BACKUP"
else
    log "ERROR: could not back up $RULES_FILE. Nothing was changed."
    exit 1
fi

if cat >> "$RULES_FILE" << 'EOF_RULES'

<group name="local,glpi,">
  <rule id="100710" level="3">
    <decoded_as>json</decoded_as>
    <field name="glpi.program">^glpi-ticket-notify$</field>
    <description>GLPI ticket notifier event: $(glpi.event)</description>
  </rule>
  <rule id="100711" level="10">
    <if_sid>100710</if_sid>
    <field name="glpi.event">^ticket_created$</field>
    <description>New GLPI ticket #$(glpi.ticket_id) from $(glpi.created_by): $(glpi.title)</description>
    <group>glpi_ticket,</group>
  </rule>
  <rule id="100712" level="10">
    <if_sid>100710</if_sid>
    <field name="glpi.event">^notifier_error$</field>
    <description>GLPI ticket notifier failed on VM 201: $(glpi.detail)</description>
    <group>glpi_notifier_error,</group>
  </rule>
</group>
EOF_RULES
then
    log "OK: rules appended"
else
    log "ERROR: could not append the rules"
    restore
    exit 1
fi

# ---------------- Test the rules before restarting anything ----------------
TEST_TICKET=$(echo "$SAMPLE_TICKET" | "$LOGTEST" 2>&1)
if echo "$TEST_TICKET" | grep -q "id: '100711'" && echo "$TEST_TICKET" | grep -q "level: '10'"; then
    log "OK: sample ticket line matched rule 100711 at level 10"
    echo "$TEST_TICKET" | grep -E "description:" | tail -1
else
    log "ERROR: sample ticket line did not match rule 100711 at level 10. wazuh-logtest said:"
    echo "$TEST_TICKET" | tail -25
    restore
    exit 1
fi

TEST_ERROR=$(echo "$SAMPLE_ERROR" | "$LOGTEST" 2>&1)
if echo "$TEST_ERROR" | grep -q "id: '100712'"; then
    log "OK: sample failure line matched rule 100712"
else
    log "ERROR: sample failure line did not match rule 100712. wazuh-logtest said:"
    echo "$TEST_ERROR" | tail -25
    restore
    exit 1
fi

# ---------------- Restart the manager so the rules go live ----------------
log "Restarting wazuh-manager. This can take several minutes."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and is active"
else
    log "ERROR: wazuh-manager did not come back up. Restoring the backup and restarting."
    restore
    systemctl restart wazuh-manager
    if systemctl is-active --quiet wazuh-manager; then
        log "OK: wazuh-manager is active again on the old rules"
    else
        log "ERROR: wazuh-manager is still down. Check: journalctl -u wazuh-manager"
    fi
    exit 1
fi

log "DONE: GLPI rules 100710 to 100712 are live."
exit 0

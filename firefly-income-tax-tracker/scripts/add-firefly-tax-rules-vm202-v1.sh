#!/bin/bash
# ==========================================================
# Script:  add-firefly-tax-rules-vm202-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 202 (wazuh), run as root
# Purpose: Add rules 100740-100746 for the VM 205 tax set-aside
#          events (JSON lines with a firefly_tax object). Set-
#          aside notices, due-date reminders, errors and the
#          year-end rates warning are level 10 (push); baseline
#          and recovered are level 3 (logged only). Backs up
#          local_rules.xml, checks each rule with wazuh-logtest,
#          restarts the manager, restores on any failure.
# ==========================================================

RULES="/var/ossec/etc/rules/local_rules.xml"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="/root/local_rules.xml.bak-$STAMP"
LOG_FILE="/root/add-firefly-tax-rules-$STAMP.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

restore() {
    cp -a "$BACKUP" "$RULES"
    systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1
    log "ERROR: $1. local_rules.xml restored from $BACKUP, manager restarted."
    exit 1
}

if [ "$(hostname)" != "wazuh" ]; then
    echo "ERROR: run this on VM 202 (hostname wazuh). Nothing changed."
    exit 1
fi
if grep -qE 'rule id="1007(4[0-9])"' "$RULES"; then
    log "ERROR: a rule in 100740-100749 already exists. Nothing changed."
    exit 1
fi
cp -a "$RULES" "$BACKUP" && log "Backup: $BACKUP"

cat >> "$RULES" <<'XML'

<!-- Added by add-firefly-tax-rules-vm202-v1.sh: VM 205 tax set-aside events. -->
<group name="firefly_tax,">
  <rule id="100740" level="0">
    <decoded_as>json</decoded_as>
    <field name="firefly_tax.event" type="pcre2">.+</field>
    <description>Firefly III tax set-aside event</description>
  </rule>
  <rule id="100741" level="10">
    <if_sid>100740</if_sid>
    <field name="firefly_tax.event" type="pcre2">^setaside$</field>
    <description>Tax set-aside: received $(firefly_tax.amount). Set aside federal $(firefly_tax.fed_setaside) and MN $(firefly_tax.mn_setaside). Year total so far: federal $(firefly_tax.fed_ytd), MN $(firefly_tax.mn_ytd). Next due $(firefly_tax.next_due).</description>
  </rule>
  <rule id="100742" level="10">
    <if_sid>100740</if_sid>
    <field name="firefly_tax.event" type="pcre2">^reminder$</field>
    <description>Estimated tax due $(firefly_tax.due): still to pay federal $(firefly_tax.fed_owed), MN $(firefly_tax.mn_owed). Safe-harbor installment: federal $(firefly_tax.fed_safe_harbor), MN $(firefly_tax.mn_safe_harbor).</description>
  </rule>
  <rule id="100743" level="10">
    <if_sid>100740</if_sid>
    <field name="firefly_tax.event" type="pcre2">^error$</field>
    <description>Tax set-aside check failed on VM 205: $(firefly_tax.message)</description>
  </rule>
  <rule id="100744" level="3">
    <if_sid>100740</if_sid>
    <field name="firefly_tax.event" type="pcre2">^recovered$</field>
    <description>Tax set-aside check working again: $(firefly_tax.message)</description>
  </rule>
  <rule id="100745" level="10">
    <if_sid>100740</if_sid>
    <field name="firefly_tax.event" type="pcre2">^rates_outdated$</field>
    <description>Tax set-aside: $(firefly_tax.message)</description>
  </rule>
  <rule id="100746" level="3">
    <if_sid>100740</if_sid>
    <field name="firefly_tax.event" type="pcre2">^baseline$</field>
    <description>Tax set-aside: $(firefly_tax.message)</description>
  </rule>
</group>
XML
log "Rules 100740-100746 appended"

PASS=0
check() {
    local want="$1" line="$2" out
    out=$(echo "$line" | /var/ossec/bin/wazuh-logtest 2>&1)
    if grep -q "id: '$want'" <<< "$out"; then
        log "PASS logtest $want"
        PASS=$((PASS + 1))
    else
        log "FAIL logtest $want"
        echo "$out" | tail -n 15 >> "$LOG_FILE"
    fi
}
# shellcheck disable=SC2016  # dollar signs in the test lines are literal
check 100741 '{"firefly_tax": {"event": "setaside", "amount": "$100.00", "fed_setaside": "$20.00", "mn_setaside": "$5.00", "fed_ytd": "$20.00", "mn_ytd": "$5.00", "next_due": "Jan 15, 2027"}}'
# shellcheck disable=SC2016
check 100742 '{"firefly_tax": {"event": "reminder", "due": "Jan 15, 2027", "fed_owed": "$20.00", "mn_owed": "$5.00", "fed_safe_harbor": "$0.00", "mn_safe_harbor": "$0.00"}}'
check 100743 '{"firefly_tax": {"event": "error", "message": "logtest check"}}'
check 100744 '{"firefly_tax": {"event": "recovered", "message": "logtest check"}}'
check 100745 '{"firefly_tax": {"event": "rates_outdated", "message": "logtest check"}}'
check 100746 '{"firefly_tax": {"event": "baseline", "message": "logtest check"}}'
if [ "$PASS" -ne 6 ]; then
    restore "only $PASS of 6 logtest checks passed (details in $LOG_FILE)"
else
    log "All 6 logtest checks passed"
fi

if systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1 && sleep 15 && systemctl is-active --quiet wazuh-manager; then
    log "wazuh-manager restarted and active"
else
    restore "manager did not come back active"
fi
log "DONE. Log: $LOG_FILE"

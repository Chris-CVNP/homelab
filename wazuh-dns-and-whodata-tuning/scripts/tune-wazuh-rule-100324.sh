#!/bin/bash
#
# Script:      tune-wazuh-rule-100324.sh
# Author:      SteelByte
# Date:        2026-10-09
# Runs on:     VM 202 (Wazuh manager), as root (sudo bash)
# Purpose:     Stop the DNS tunneling push (rule 100324) from firing on the
#              Windows TPM attestation lookup. Windows asks Microsoft for an
#              attestation key certificate at a name shaped like
#              <vendor>-keyid-<40 hex>-v2.microsoftaik.azure.net, which is long
#              enough to trip 100324. Adds child rule 100328 (level 3, logged
#              only) for that exact shape under that exact domain. Rule 100324
#              itself is not edited and still pushes for everything else.
# Safety:      Backs up the rules file, validates, tests with wazuh-logtest
#              before the restart, and restores the backup on any failure.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BACKUP="/root/local_rules.xml.bak-${STAMP}"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOGTEST="/var/ossec/bin/wazuh-logtest"
LOG_FILE="/var/log/tune-wazuh-rule-100324.log"
PARENT_ID="100324"
NEW_ID="100328"
PRE="Oct  9 11:05:13 unbound[22487]: [22487:5] info:"
HEX="0123456789abcdef0123456789abcdef01234567"
LONG="aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeeeeeeeeffffffffff"
FAILED=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    if cp -p "$RULES_BACKUP" "$RULES_FILE"; then
        log "OK: restored $RULES_FILE from $RULES_BACKUP"
    else
        log "ERROR: could not restore $RULES_FILE. The backup is $RULES_BACKUP"
    fi
}

run_test() {
    local expected="$1" name="$2" line="$3" out
    out="$(echo "$line" | "$LOGTEST" 2>&1)"
    if echo "$out" | grep -q "id: '${expected}'"; then
        log "PASS: $name (rule $expected)"
    else
        log "FAIL: $name (expected rule $expected)"
        FAILED=$((FAILED + 1))
    fi
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this with sudo."
    exit 1
else
    log "START: tune-wazuh-rule-100324.sh"
fi

if grep -q "rule id=\"${NEW_ID}\"" "$RULES_FILE"; then
    log "OK: rule $NEW_ID already exists. Nothing to do."
    exit 0
else
    log "OK: rule ID $NEW_ID is free"
fi

if grep -q "rule id=\"${PARENT_ID}\"" "$RULES_FILE"; then
    log "OK: parent rule $PARENT_ID found"
else
    log "ERROR: parent rule $PARENT_ID not found in $RULES_FILE. Nothing was changed."
    exit 1
fi

# ---------------- Back up ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up to $RULES_BACKUP"
else
    log "ERROR: could not back up. Nothing was changed."
    exit 1
fi

# ---------------- Append the rule ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Tuning for DNS rule 100324, added 2026-10-09 by tune-wazuh-rule-100324.sh.
     Windows TPM attestation looks up <vendor>-keyid-<40 hex>-v<n>.microsoftaik.azure.net
     (Microsoft attestation key certificate service). Logged only. -->
<group name="pfsense,dns,">

  <rule id="100328" level="3">
    <if_sid>100324</if_sid>
    <match type="pcre2">(?i)info: [\d.]+ [a-z]{3,4}-keyid-[0-9a-f]{40}-v\d{1,2}\.microsoftaik\.azure\.net\. \S+ IN$</match>
    <description>DNS: $(srcip) looked up the Microsoft TPM attestation service ($(dns_query)). Normal Windows behavior. Logged only.</description>
  </rule>

</group>
EOF_RULES
then
    log "OK: rule $NEW_ID appended to $RULES_FILE"
else
    log "ERROR: could not write to $RULES_FILE"
    restore
    exit 1
fi

# ---------------- Validate ----------------
if "$ANALYSISD" -t > /dev/null 2>&1; then
    log "OK: wazuh-analysisd -t accepted the rules"
else
    log "ERROR: wazuh-analysisd -t rejected the rules"
    restore
    exit 1
fi

# ---------------- Test (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."
run_test "$NEW_ID" "the lookup from this morning" "$PRE 10.10.65.11 intc-keyid-${HEX}-v2.microsoftaik.azure.net. A IN"
run_test "$NEW_ID" "same lookup, mixed case, laptop" "$PRE 10.10.65.10 INTC-KeyId-${HEX}-v2.microsoftaik.azure.net. AAAA IN"
run_test "$PARENT_ID" "long random name on another domain still pushes" "$PRE 10.10.65.11 ${LONG}.t.example.com. TXT IN"
run_test "$PARENT_ID" "look-alike with the Microsoft name in the middle still pushes" "$PRE 10.10.65.11 intc-keyid-${HEX}-v2.microsoftaik.azure.net.example.com. A IN"
run_test "$PARENT_ID" "long random name under microsoftaik that is not the keyid shape still pushes" "$PRE 10.10.65.11 ${LONG}.microsoftaik.azure.net. A IN"
run_test "100323" "ordinary lookup (no alert)" "$PRE 10.10.65.11 phar.gu-web.net. A IN"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 6 tests passed"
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

log "DONE: rule $NEW_ID is live. Rule $PARENT_ID is unchanged. Backup: $RULES_BACKUP"
exit 0

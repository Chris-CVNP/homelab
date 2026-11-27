#!/bin/bash
#
# Script:   add-rip-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Add Wazuh rules 100490 to 100494 for rip pipeline events from
#           VM 204 (/var/log/homelab-rip/rip.json). Backs up local_rules.xml,
#           checks every new rule with wazuh-logtest, restarts the manager,
#           and restores the backup automatically if anything fails.
#             100490  base, any rip event (logged)
#             100491  ok (logged)
#             100492  failed, any stage (push, level 10)
#             100493  added to the library (push, level 10)
#             100494  test event (push, level 10)
# Usage:    sudo bash add-rip-wazuh-rules.sh    (run on VM 202, Wazuh manager)
#

# ---------------- Variables ----------------
EXPECTED_HOST="wazuh"
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
LOGTEST="/var/ossec/bin/wazuh-logtest"
STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP_FILE="/root/local_rules.xml.bak-$STAMP"
LOG_FILE="/var/log/add-rip-wazuh-rules.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore_and_exit() {
    log "FAILED: $1"
    cp -p "$BACKUP_FILE" "$RULES_FILE"
    systemctl restart wazuh-manager
    log "RESTORED: $RULES_FILE put back from $BACKUP_FILE and the manager restarted."
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if grep -qE 'id="10049[0-4]"' "$RULES_FILE"; then
    log "ERROR: a rule id between 100490 and 100494 already exists in $RULES_FILE. Nothing was changed."
    exit 1
fi

# ---------------- Install ----------------
if cp -p "$RULES_FILE" "$BACKUP_FILE"; then
    log "OK: backup saved to $BACKUP_FILE"
else
    log "ERROR: could not back up $RULES_FILE. Nothing was changed."
    exit 1
fi

cat >> "$RULES_FILE" <<'EOF'

<!-- Rip pipeline events (rip-verify.sh and rip-encode.sh on VM 204) -->
<group name="homelab_rip,">
  <rule id="100490" level="3">
    <decoded_as>json</decoded_as>
    <field name="homelab_rip.status">\.+</field>
    <description>Rip event: $(homelab_rip.host) $(homelab_rip.stage) $(homelab_rip.status)</description>
  </rule>
  <rule id="100491" level="3">
    <if_sid>100490</if_sid>
    <field name="homelab_rip.status">^ok$</field>
    <description>Rip $(homelab_rip.stage) OK, job $(homelab_rip.job): $(homelab_rip.detail)</description>
  </rule>
  <rule id="100492" level="10">
    <if_sid>100490</if_sid>
    <field name="homelab_rip.status">^failed$</field>
    <description>RIP $(homelab_rip.stage) FAILED, job $(homelab_rip.job): $(homelab_rip.detail)</description>
  </rule>
  <rule id="100493" level="10">
    <if_sid>100491</if_sid>
    <field name="homelab_rip.stage">^library$</field>
    <description>Added to the library: $(homelab_rip.detail)</description>
  </rule>
  <rule id="100494" level="10">
    <if_sid>100490</if_sid>
    <field name="homelab_rip.status">^test$</field>
    <description>Rip alert test from $(homelab_rip.host): $(homelab_rip.detail)</description>
  </rule>
</group>
EOF
log "OK: rules 100490 to 100494 appended to $RULES_FILE"

# ---------------- Test with wazuh-logtest ----------------
FAILS=0
for CASE in "verify:ok:100491:3" "encode:failed:100492:10" "library:ok:100493:10" "encode:test:100494:10"; do
    STAGE="${CASE%%:*}"; REST="${CASE#*:}"
    STATUS="${REST%%:*}"; EXPECT="${REST#*:}"
    LINE="{\"homelab_rip\":{\"host\":\"RipEncode-01\",\"job\":\"20261030-180354\",\"stage\":\"$STAGE\",\"status\":\"$STATUS\",\"detail\":\"logtest check\"}}"
    if echo "$LINE" | "$LOGTEST" -q -U "${EXPECT}:json" > /dev/null 2>&1; then
        log "PASS: $STAGE $STATUS matched rule ${EXPECT%%:*}"
    else
        log "FAIL: $STAGE $STATUS did not match rule ${EXPECT%%:*}"
        FAILS=$((FAILS + 1))
    fi
done
if [ "$FAILS" -ne 0 ]; then
    restore_and_exit "$FAILS logtest check(s) failed."
fi

# ---------------- Restart ----------------
systemctl restart wazuh-manager
sleep 10
if systemctl is-active --quiet wazuh-manager; then
    log "DONE: all 4 logtest checks passed and wazuh-manager is active with rules 100490 to 100494."
else
    restore_and_exit "wazuh-manager is not active after the restart."
fi
exit 0

#!/bin/bash
#
# Script:   add-patch-wazuh-rules-v2-20261031.sh
# Author:   SteelByte
# Date:     2026-10-31
# Purpose:  Add Wazuh rules 100760 to 100765 for the daily patch reports
#           (/var/log/homelab-patch/patch.json on each guest). Backs up
#           local_rules.xml, checks every rule with wazuh-logtest, restarts
#           the manager, and restores the backup if anything fails.
#           v2: moved from 100500-100505, which were already in use.
#             100760  base, any patch event (logged)
#             100761  ok (logged)
#             100762  failed (push, level 10)
#             100763  stale, no nightly run in 26 hours (push, level 10)
#             100764  reboot needed (push, level 10)
#             100765  test (push, level 10)
# Usage:    sudo bash add-patch-wazuh-rules-v2-20261031.sh    (run on VM 202)
#

# ---------------- Variables ----------------
EXPECTED_HOST="wazuh"
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
LOGTEST="/var/ossec/bin/wazuh-logtest"
STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP_FILE="/root/local_rules.xml.bak-$STAMP"
LOG_FILE="/var/log/add-patch-wazuh-rules.log"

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
if grep -qE 'id="10076[0-5]"' "$RULES_FILE"; then
    log "ERROR: a rule id between 100760 and 100765 already exists in $RULES_FILE. Nothing was changed."
    exit 1
fi

# ---------------- Install ----------------
cp -p "$RULES_FILE" "$BACKUP_FILE" || { log "ERROR: could not back up $RULES_FILE. Nothing was changed."; exit 1; }
log "OK: backup saved to $BACKUP_FILE"
cat >> "$RULES_FILE" <<'XML'

<!-- Daily patch reports (patch-report.sh on each guest, relayed for CT 240) -->
<group name="homelab_patch,">
  <rule id="100760" level="3">
    <decoded_as>json</decoded_as>
    <field name="homelab_patch.status">\.+</field>
    <description>Patch report: $(homelab_patch.host) $(homelab_patch.status)</description>
  </rule>
  <rule id="100761" level="3">
    <if_sid>100760</if_sid>
    <field name="homelab_patch.status">^ok$</field>
    <description>Patched OK on $(homelab_patch.host): $(homelab_patch.detail)</description>
  </rule>
  <rule id="100762" level="10">
    <if_sid>100760</if_sid>
    <field name="homelab_patch.status">^failed$</field>
    <description>PATCHING FAILED on $(homelab_patch.host): $(homelab_patch.detail)</description>
  </rule>
  <rule id="100763" level="10">
    <if_sid>100760</if_sid>
    <field name="homelab_patch.status">^stale$</field>
    <description>PATCHING STOPPED on $(homelab_patch.host): $(homelab_patch.detail)</description>
  </rule>
  <rule id="100764" level="10">
    <if_sid>100760</if_sid>
    <field name="homelab_patch.status">^reboot$</field>
    <description>REBOOT NEEDED on $(homelab_patch.host): $(homelab_patch.detail)</description>
  </rule>
  <rule id="100765" level="10">
    <if_sid>100760</if_sid>
    <field name="homelab_patch.status">^test$</field>
    <description>Patch alert test from $(homelab_patch.host): $(homelab_patch.detail)</description>
  </rule>
</group>
XML
log "OK: rules 100760 to 100765 appended to $RULES_FILE"

# ---------------- Test with wazuh-logtest ----------------
FAILS=0
for CASE in "ok:100761:3" "failed:100762:10" "stale:100763:10" "reboot:100764:10" "test:100765:10"; do
    STATUS="${CASE%%:*}"
    EXPECT="${CASE#*:}"
    LINE="{\"homelab_patch\":{\"host\":\"logtest\",\"status\":\"$STATUS\",\"mode\":\"auto\",\"upgraded\":0,\"pending\":0,\"detail\":\"logtest check\"}}"
    if echo "$LINE" | "$LOGTEST" -q -U "${EXPECT}:json" > /dev/null 2>&1; then
        log "PASS: status $STATUS matched rule ${EXPECT%%:*}"
    else
        log "FAIL: status $STATUS did not match rule ${EXPECT%%:*}"
        FAILS=$((FAILS + 1))
    fi
done
[ "$FAILS" -eq 0 ] || restore_and_exit "$FAILS logtest check(s) failed."

# ---------------- Restart ----------------
systemctl restart wazuh-manager
sleep 10
if systemctl is-active --quiet wazuh-manager; then
    log "DONE: all 5 logtest checks passed and wazuh-manager is active with rules 100760 to 100765."
else
    restore_and_exit "wazuh-manager is not active after the restart."
fi
exit 0

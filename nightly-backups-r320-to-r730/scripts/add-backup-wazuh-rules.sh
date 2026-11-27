#!/bin/bash
#
# Script:   add-backup-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Add Wazuh rules 100480 to 100485 for homelab backup events
#           (nightly R320 backup to the R730 and R730 retention).
#           Backs up local_rules.xml, checks every new rule with
#           wazuh-logtest, restarts the manager, and restores the backup
#           automatically if any check or the restart fails.
#             100480  base, any backup event (logged)
#             100481  ok (logged)
#             100482  failed (push, level 10)
#             100483  stale, no verified backup in time (push, level 10)
#             100484  guard, library push refused for mass change (push, level 12)
#             100485  test event (push, level 10)
# Usage:    sudo bash add-backup-wazuh-rules.sh    (run on VM 202, Wazuh manager)
#

# ---------------- Variables ----------------
EXPECTED_HOST="wazuh"
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
LOGTEST="/var/ossec/bin/wazuh-logtest"
STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP_FILE="/root/local_rules.xml.bak-$STAMP"
LOG_FILE="/var/log/add-backup-wazuh-rules.log"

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
if grep -qE 'id="10048[0-5]"' "$RULES_FILE"; then
    log "ERROR: a rule id between 100480 and 100485 already exists in $RULES_FILE. Nothing was changed."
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

<!-- Homelab backup events (homelab-nightly-backup.sh on the R320, homelab-backup-retention.sh on the R730) -->
<group name="homelab_backup,">
  <rule id="100480" level="3">
    <decoded_as>json</decoded_as>
    <field name="homelab_backup.status">\.+</field>
    <description>Homelab backup event: $(homelab_backup.host) $(homelab_backup.job) $(homelab_backup.status)</description>
  </rule>
  <rule id="100481" level="3">
    <if_sid>100480</if_sid>
    <field name="homelab_backup.status">^ok$</field>
    <description>Backup OK on $(homelab_backup.host), $(homelab_backup.job): $(homelab_backup.detail)</description>
  </rule>
  <rule id="100482" level="10">
    <if_sid>100480</if_sid>
    <field name="homelab_backup.status">^failed$</field>
    <description>BACKUP FAILED on $(homelab_backup.host), $(homelab_backup.job): $(homelab_backup.detail)</description>
  </rule>
  <rule id="100483" level="10">
    <if_sid>100480</if_sid>
    <field name="homelab_backup.status">^stale$</field>
    <description>BACKUP MISSING on $(homelab_backup.host), $(homelab_backup.job): $(homelab_backup.detail)</description>
  </rule>
  <rule id="100484" level="12">
    <if_sid>100480</if_sid>
    <field name="homelab_backup.status">^guard$</field>
    <description>LIBRARY BACKUP BLOCKED on $(homelab_backup.host): $(homelab_backup.detail)</description>
  </rule>
  <rule id="100485" level="10">
    <if_sid>100480</if_sid>
    <field name="homelab_backup.status">^test$</field>
    <description>Backup alert test from $(homelab_backup.host): $(homelab_backup.detail)</description>
  </rule>
</group>
EOF
log "OK: rules 100480 to 100485 appended to $RULES_FILE"

# ---------------- Test with wazuh-logtest ----------------
FAILS=0
for CASE in "ok:100481:3" "failed:100482:10" "stale:100483:10" "guard:100484:12" "test:100485:10"; do
    STATUS="${CASE%%:*}"
    EXPECT="${CASE#*:}"
    LINE="{\"homelab_backup\":{\"host\":\"STEELBYTE-R320\",\"job\":\"guests\",\"status\":\"$STATUS\",\"detail\":\"logtest check\"}}"
    if echo "$LINE" | "$LOGTEST" -q -U "${EXPECT}:json" > /dev/null 2>&1; then
        log "PASS: status $STATUS matched rule ${EXPECT%%:*}"
    else
        log "FAIL: status $STATUS did not match rule ${EXPECT%%:*}"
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
    log "DONE: all 5 logtest checks passed and wazuh-manager is active with rules 100480 to 100485."
else
    restore_and_exit "wazuh-manager is not active after the restart."
fi
exit 0

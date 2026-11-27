#!/bin/bash
#
# Script:   add-host-update-rule-v1-20261101.sh
# Author:   SteelByte
# Date:     2026-11-01
# Purpose:  Stage 2B: add Wazuh rule 100766, a push when a Proxmox host's
#           monthly check finds updates downloaded and ready to install by
#           hand. It hangs off rule 100760 (patch reports). A host with no
#           updates stays at 100760 (logged, no push); a failed check uses
#           the existing 100762 (push). Backs up local_rules.xml, checks with
#           wazuh-logtest, restarts the manager, restores on any failure.
# Usage:    sudo bash add-host-update-rule-v1-20261101.sh    (run on VM 202)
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
if grep -q 'id="100766"' "$RULES_FILE"; then
    log "OK: rule 100766 is already in $RULES_FILE. Nothing to do."
    exit 0
fi
if ! grep -q 'id="100760"' "$RULES_FILE"; then
    log "ERROR: rule 100760 (patch reports) is missing, 100766 depends on it. Nothing was changed."
    exit 1
fi

# ---------------- Install ----------------
cp -p "$RULES_FILE" "$BACKUP_FILE" || { log "ERROR: could not back up $RULES_FILE. Nothing was changed."; exit 1; }
log "OK: backup saved to $BACKUP_FILE"
cat >> "$RULES_FILE" <<'XML'

<!-- Proxmox host monthly update check (host-update-check.sh on the R320 and R730) -->
<group name="homelab_patch,">
  <rule id="100766" level="10">
    <if_sid>100760</if_sid>
    <field name="homelab_patch.status">^host-ready$</field>
    <description>HOST UPDATES READY on $(homelab_patch.host): $(homelab_patch.detail)</description>
  </rule>
</group>
XML
log "OK: rule 100766 appended to $RULES_FILE"

# ---------------- Test with wazuh-logtest ----------------
FAILS=0
for CASE in "host-ready:100766:10" "host-current:100760:3" "failed:100762:10"; do
    STATUS="${CASE%%:*}"
    EXPECT="${CASE#*:}"
    LINE="{\"homelab_patch\":{\"host\":\"logtest\",\"status\":\"$STATUS\",\"mode\":\"manual\",\"upgraded\":0,\"pending\":5,\"detail\":\"logtest check\"}}"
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
    log "DONE: all 3 logtest checks passed and wazuh-manager is active with rule 100766."
else
    restore_and_exit "wazuh-manager is not active after the restart."
fi
exit 0

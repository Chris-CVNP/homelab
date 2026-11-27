#!/bin/bash
#
# Script:   add-rip-ssh-exception-v1-20261102.sh
# Author:   SteelByte
# Date:     2026-11-02
# Purpose:  Every library upload from VM 204 is an SSH login as root on the
#           R320 (the write-only rrsync key), so rule 100230 "LOGIN from an
#           UNEXPECTED SOURCE" pushed 5 alerts per rip job. New rule 100768
#           (child of 100230) logs those at level 3 instead, but ONLY when
#           all three match: user root, source 10.10.50.204, and the library
#           key's own fingerprint. Any other key or user from VM 204, or any
#           other source, still pushes at level 12. Backs up
#           local_rules.xml, checks both cases with wazuh-logtest, restarts
#           the manager, restores on any failure.
# Usage:    bash /home/****/add-rip-ssh-exception-v1-20261102.sh SHA256:<library key fingerprint>   (as root on VM 202)
#

# ---------------- Variables ----------------
EXPECTED_HOST="wazuh"
FP="${1:-}"
SRC_IP="10.10.50.204"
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
    echo "ERROR: run as root."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if ! printf '%s' "$FP" | grep -qE '^SHA256:[A-Za-z0-9+/]{43}$'; then
    echo "ERROR: give the library key fingerprint (SHA256:... from the R320). Nothing was changed."
    exit 1
fi
if grep -q 'id="100768"' "$RULES_FILE"; then
    log "OK: rule 100768 is already in $RULES_FILE. Nothing to do."
    exit 0
fi
if ! grep -q 'id="100230"' "$RULES_FILE"; then
    log "ERROR: rule 100230 is missing, 100768 depends on it. Nothing was changed."
    exit 1
fi

# ---------------- Install ----------------
cp -p "$RULES_FILE" "$BACKUP_FILE" || { log "ERROR: could not back up $RULES_FILE. Nothing was changed."; exit 1; }
log "OK: backup saved to $BACKUP_FILE"
cat >> "$RULES_FILE" <<XML

<!-- VM 204 rip library uploads: root login with the write-only rrsync key only -->
<group name="sshd,homelab_rip,">
  <rule id="100768" level="3">
    <if_sid>100230</if_sid>
    <user>^root\$</user>
    <srcip>$SRC_IP</srcip>
    <match>$FP</match>
    <description>SSH: VM 204 rip library upload to the R320 (write-only rrsync key, logged only)</description>
  </rule>
</group>
XML
log "OK: rule 100768 appended to $RULES_FILE"

# ---------------- Test with wazuh-logtest ----------------
FAILS=0
OTHER_FP="SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
for CASE in "$FP:100768:3:library key from VM 204" "$OTHER_FP:100230:12:any other key from VM 204"; do
    KEY="${CASE%%:*}:$(printf '%s' "$CASE" | cut -d: -f2)"
    EXPECT="$(printf '%s' "$CASE" | cut -d: -f3-4)"
    WHAT="$(printf '%s' "$CASE" | cut -d: -f5)"
    LINE="Nov  2 11:29:01 STEELBYTE-R320 sshd[4242]: Accepted publickey for root from $SRC_IP port 51234 ssh2: ED25519 $KEY"
    if echo "$LINE" | "$LOGTEST" -q -U "${EXPECT}:sshd" > /dev/null 2>&1; then
        log "PASS: $WHAT matched rule ${EXPECT%%:*} (level ${EXPECT##*:})"
    else
        log "FAIL: $WHAT did not match rule ${EXPECT%%:*} (level ${EXPECT##*:})"
        FAILS=$((FAILS + 1))
    fi
done
[ "$FAILS" -eq 0 ] || restore_and_exit "$FAILS logtest check(s) failed."

# ---------------- Restart ----------------
systemctl restart wazuh-manager
sleep 10
if systemctl is-active --quiet wazuh-manager; then
    log "DONE: both logtest checks passed and wazuh-manager is active with rule 100768."
else
    restore_and_exit "wazuh-manager is not active after the restart."
fi
exit 0

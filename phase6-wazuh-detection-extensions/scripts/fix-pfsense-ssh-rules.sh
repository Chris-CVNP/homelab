#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   fix-pfsense-ssh-rules.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6G. pfSense 2.9 logs SSH logins from the
#           program sshd-session, not sshd, and a refused key shows as
#           "Connection reset by authenticating user". Rules 100341 and
#           100343 are corrected to match the real lines, and rule 100345
#           is added for sshguard blocking an address.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash fix-pfsense-ssh-rules.sh
# Notes:    Backs up local_rules.xml, changes two match lines, appends one
#           rule, validates, tests against the real pfSense lines, then
#           restarts the manager. Restores the backup if any step fails.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/fix-pfsense-ssh-rules.log"
export NEW_OK='    <match type="pcre2">^sshd(?:-session)?\[\d+\]: Accepted \S+ for \S+ from </match>'
export NEW_FAIL='    <match type="pcre2">^sshd(?:-session)?\[\d+\]: (?:Failed \S+ for |Invalid user |Connection (?:closed|reset) by (?:authenticating|invalid) user |Disconnected from (?:authenticating|invalid) user )</match>'
FAILED=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    if cp -p "$RULES_BACKUP" "$RULES_FILE"; then
        log "OK: restored $RULES_FILE from $RULES_BACKUP"
    else
        log "ERROR: could not restore. The backup is at $RULES_BACKUP"
    fi
    exit 1
}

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

# ---------------- Main ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if grep -q 'rule id="100345"' "$RULES_FILE"; then
    log "OK: the SSH rule fix is already in place. Nothing to do."
    exit 0
fi

if ! grep -q 'rule id="100341"' "$RULES_FILE" || ! grep -q 'rule id="100343"' "$RULES_FILE"; then
    log "ERROR: rules 100341 and 100343 are not in $RULES_FILE. Nothing changed."
    exit 1
fi

if cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up rules to $RULES_BACKUP"
else
    log "ERROR: could not back up $RULES_FILE. Nothing changed."
    exit 1
fi

NEWRULES=$(mktemp)
if awk '
    /<rule id="100341"/ { blk = "ok" }
    /<rule id="100343"/ { blk = "fail" }
    /<\/rule>/ { if (blk != "") { print; blk = ""; next } }
    blk == "ok" && /<match / { print ENVIRON["NEW_OK"]; next }
    blk == "fail" && /<match / { print ENVIRON["NEW_FAIL"]; next }
    { print }' "$RULES_FILE" > "$NEWRULES" \
    && [ "$(grep -c 'sshd(?:-session)?' "$NEWRULES")" -eq 2 ] && cat "$NEWRULES" > "$RULES_FILE"; then
    log "OK: rules 100341 and 100343 now match sshd and sshd-session"
    rm -f "$NEWRULES"
else
    rm -f "$NEWRULES"
    fail "could not update rules 100341 and 100343"
fi

if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Added 2026-10-04 by fix-pfsense-ssh-rules.sh (Phase 6 extension 6G). -->
<group name="pfsense,pfsense_custom,">

  <rule id="100345" level="10" ignore="300">
    <match type="pcre2">^sshguard\[\d+\]: Blocking </match>
    <description>pfSense: sshguard BLOCKED an address after repeated failed logins to the firewall (SSH or web UI). One push per 5 minutes.</description>
    <group>authentication_failed,</group>
  </rule>

</group>
EOF_RULES
then
    log "OK: rule 100345 appended"
else
    fail "could not write to $RULES_FILE"
fi

if "$ANALYSISD" -t > /dev/null 2>&1; then
    log "OK: wazuh-analysisd -t accepted the ruleset"
else
    fail "wazuh-analysisd -t rejected the ruleset"
fi

log "Testing with wazuh-logtest against the real pfSense lines."
run_test 100342 "real SSH login from the desktop" \
    "Oct  4 21:06:17 sshd-session[53828]: Accepted publickey for admin from 10.10.65.11 port 22724 ssh2: ED25519 SHA256:sjbknO9N8Kt2bYOotuDw9WUar1tJ4qO7BML14+AZei8"
run_test 100344 "real refused SSH login" \
    "Oct  4 21:02:21 sshd-session[35703]: Connection reset by authenticating user admin 10.10.65.11 port 44480 [preauth]"
run_test 100341 "SSH login from an unexpected address" \
    "Oct  4 21:06:17 sshd-session[53828]: Accepted publickey for admin from 10.10.65.110 port 22724 ssh2: ED25519 SHA256:sjbknO9N8Kt2bYOotuDw9WUar1tJ4qO7BML14+AZei8"
run_test 100345 "sshguard block (wording from sshguard documentation)" \
    "Oct  4 21:02:25 sshguard[89851]: Blocking \"10.10.65.50/32\" for 120 secs (3 attacks in 4 secs, after 1 abuses over 4 secs.)"

if [ "$FAILED" -gt 0 ]; then
    fail "$FAILED test(s) failed. Nothing was put into service."
fi

log "Restarting wazuh-manager."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "DONE: wazuh-manager restarted. pfSense SSH rules match the real lines."
    exit 0
else
    log "ERROR: wazuh-manager did not come back up. Restoring and restarting."
    cp -p "$RULES_BACKUP" "$RULES_FILE"
    systemctl restart wazuh-manager
    exit 1
fi

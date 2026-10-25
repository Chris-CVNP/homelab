#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-linux-platform-rules.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extensions 6L (Linux host behavior) and 6N (Wazuh
#           platform), manager side.
#           6L, rule IDs 100500 to 100504:
#             100500 level 10  listening ports changed (stock rule 533)
#             100501 level 10  a crontab was changed (stock rule 2832)
#             100502 level 12  user added to a privileged group
#             100503 level 12  an authorized_keys file added, changed, or
#                              deleted
#             100504 level 10  group, cron, systemd unit, or SSH server
#                              file added, changed, or deleted
#           6N, rule IDs 100650 to 100652:
#             100650 level 10  Wazuh active response blocked a host
#             100651 level 10  a security configuration check went from
#                              passed to failed (stock rule 19011)
#             100652 level 10  an agent's event queue is full
#           Already handled by stock rules, so not repeated here:
#           untrusted kernel module loaded (5132, 5133, level 11, pushes),
#           agent event queue flooded (204, level 12, pushes), and system
#           clock changed (40705, level 5, logged only).
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-linux-platform-rules.sh
# Notes:    Backs up local_rules.xml, appends, validates with
#           wazuh-analysisd -t, tests with wazuh-logtest, restarts the
#           manager. Restores the backup if any step fails. File rules
#           and JSON-based rules cannot be fed to wazuh-logtest; they are
#           tested with real events afterwards.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/add-linux-platform-rules.log"
H="Oct  4 23:00:00 wazuh"
FAILED=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    if cp -p "$RULES_BACKUP" "$RULES_FILE"; then
        log "OK: restored $RULES_FILE from $RULES_BACKUP"
    else
        log "ERROR: restore failed. The backup is $RULES_BACKUP"
    fi
}

# run_test EXPECTED_ID LABEL LINE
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

# no_push_test UNWANTED_ID LABEL LINE (passes when the line does not reach that rule)
no_push_test() {
    local got
    got=$(printf '%s\n' "$3" | "$LOGTEST" 2>&1 | grep -o "id: '[0-9]*'" | tail -1 | grep -o '[0-9]*')
    if [ "$got" != "$1" ]; then
        log "PASS: $2 -> not rule $1 (got '${got:-no rule}')"
    else
        log "FAIL: $2 -> reached rule $1 and would push"
        FAILED=$((FAILED + 1))
    fi
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: Linux host behavior and Wazuh platform rules"

if [ -f "$RULES_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: rules file and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100500"' "$RULES_FILE" && grep -q 'rule id="100650"' "$RULES_FILE"; then
    log "OK: the rules are already in place. Nothing to do."
    exit 0
fi

if grep -qE 'rule id="(1005[0-4][0-9]|1006[5-9][0-9])"' "$RULES_FILE"; then
    log "ERROR: a rule ID from 100500 to 100549 or 100650 to 100699 already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100500 to 100549 and 100650 to 100699 are free"
fi

# ---------------- Back up ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up to $RULES_BACKUP"
else
    log "ERROR: could not back up. Nothing was changed."
    exit 1
fi

# ---------------- Append the rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Linux host behavior rules, added 2026-10-04 by add-linux-platform-rules.sh (Phase 6 extension 6L).
     Levels: 12 urgent, 10 push, below 10 logged only. -->
<group name="local,linux_host,">

  <rule id="100500" level="10">
    <if_sid>533</if_sid>
    <description>Linux: the LISTENING PORTS changed on a monitored machine. A service started or stopped listening on the network.</description>
  </rule>

  <rule id="100501" level="10">
    <if_sid>2832</if_sid>
    <description>Linux: a CRONTAB was changed on a monitored machine. Scheduled jobs are a common way to keep access.</description>
  </rule>

  <rule id="100502" level="12">
    <program_name>^usermod$|^gpasswd$</program_name>
    <match type="pcre2">to (?:shadow )?group '?(?:sudo|adm|root|wheel|docker|lxd|shadow|disk)\b|members of group (?:sudo|adm|root|wheel|docker|lxd|shadow|disk) set</match>
    <description>Linux: a user was ADDED TO A PRIVILEGED GROUP on a monitored machine.</description>
  </rule>

</group>

<group name="local,syscheck,linux_host,">

  <rule id="100503" level="12">
    <if_sid>550,553,554</if_sid>
    <field name="file">/.ssh/authorized_keys</field>
    <description>Linux: an SSH AUTHORIZED KEYS file was added, changed, or deleted: $(file). A new key means a new way in.</description>
  </rule>

  <rule id="100504" level="10">
    <if_sid>550,553,554</if_sid>
    <field name="file">^/etc/group$|^/etc/gshadow$|^/etc/cron|^/var/spool/cron/|^/etc/systemd/system/|^/etc/ssh/sshd_config</field>
    <description>Linux: a GROUP, CRON, SYSTEMD UNIT, or SSH SERVER file was added, changed, or deleted: $(file)</description>
  </rule>

</group>

<!-- Wazuh platform rules, added 2026-10-04 by add-linux-platform-rules.sh (Phase 6 extension 6N). -->
<group name="local,wazuh_platform,">

  <rule id="100650" level="10">
    <if_sid>601,651</if_sid>
    <description>Wazuh: ACTIVE RESPONSE blocked a host. Automation took action on its own.</description>
  </rule>

  <rule id="100651" level="10">
    <if_sid>19011</if_sid>
    <description>Wazuh: a SECURITY CHECK went from PASSED to FAILED: $(sca.check.title) ($(sca.policy))</description>
  </rule>

  <rule id="100652" level="10">
    <if_sid>203</if_sid>
    <description>Wazuh: an AGENT EVENT QUEUE is FULL. Events from that machine may be lost.</description>
  </rule>

</group>
EOF_RULES
then
    log "OK: rules appended to $RULES_FILE"
else
    log "ERROR: could not write to $RULES_FILE"
    restore
    exit 1
fi

# ---------------- Validate ----------------
if "$ANALYSISD" -t > /dev/null 2>&1; then
    log "OK: wazuh-analysisd -t accepted the ruleset"
else
    log "ERROR: wazuh-analysisd -t rejected the ruleset"
    restore
    exit 1
fi

# ---------------- Test the rules (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."
run_test 100501 "crontab changed" "$H crontab[4242]: (adminuser) REPLACE (adminuser)"
run_test 100501 "root crontab changed" "$H crontab[4242]: (root) REPLACE (root)"
run_test 100502 "added to sudo with usermod" "$H usermod[4243]: add 'intruder' to group 'sudo'"
run_test 100502 "added to sudo with gpasswd" "$H gpasswd[4244]: user intruder added by root to group sudo"
run_test 100502 "added to docker" "$H usermod[4245]: add 'intruder' to shadow group 'docker'"
no_push_test 100502 "added to an ordinary group (no push)" "$H usermod[4246]: add 'adminuser' to group 'games'"
no_push_test 100502 "look-alike group name (no push)" "$H gpasswd[4247]: user bob added by root to group sudoku"
no_push_test 100502 "clock change is left to stock rule 40705 (no push)" "$H systemd[1]: Time has been changed"
run_test 100652 "agent event queue full" "wazuh: Agent buffer: 'full'."
no_push_test 100652 "agent event queue back to normal (no push)" "wazuh: Agent buffer: 'normal'."
run_test 100230 "SSH rule from 6C still works" "$H sshd[4321]: Accepted password for root from 203.0.113.50 port 40022 ssh2"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 11 rule tests passed"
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

log "DONE: rules 100500 to 100504 and 100650 to 100652 are live."
exit 0

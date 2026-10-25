#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-service-shell-cpu-rules-v2.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6L part 2, manager side.
#             100510 level 5   a service account (web server, database,
#                              and so on) ran a shell or a network tool.
#                              OBSERVATION STAGE: logged only. Raise to
#                              level 12 after a few days if the only
#                              entries are real tests.
#             100513 level 5   the same for Python, which stock rule 92600
#                              catches first (found by testing on the
#                              real engine). Logged only.
#             100511 level 1   CPU load check result (not stored)
#             100512 level 10  15-minute CPU load at or above 90 percent
#                              of the machine's cores (one push per hour)
#           Built on stock audit rule 80792 and command rule 530.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-service-shell-cpu-rules-v2.sh
# Notes:    Backs up local_rules.xml, appends, validates with
#           wazuh-analysisd -t, tests with wazuh-logtest, restarts the
#           manager. Restores the backup if any step fails.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/add-service-shell-cpu-rules.log"
A1='type=SYSCALL msg=audit(1759635000.123:4567): arch=c000003e syscall=59 success=yes exit=0 a0=55d0c8 a1=55d0d0 a2=55d0e8 a3=8 items=2 ppid=1200 pid=4455 auid=4294967295 uid=33 gid=33 euid=33 suid=33 fsuid=33 egid=33 sgid=33 fsgid=33 tty=(none) ses=4294967295 comm='
A2=' subj=unconfined key="audit-wazuh-c"'
C="ossec: output: 'cpu-load15':"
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

# no_match_test UNWANTED_ID LABEL LINE (passes when the line does not reach that rule)
no_match_test() {
    local got
    got=$(printf '%s\n' "$3" | "$LOGTEST" 2>&1 | grep -o "id: '[0-9]*'" | tail -1 | grep -o '[0-9]*')
    if [ "$got" != "$1" ]; then
        log "PASS: $2 -> not rule $1 (got '${got:-no rule}')"
    else
        log "FAIL: $2 -> reached rule $1"
        FAILED=$((FAILED + 1))
    fi
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: service account shell and CPU load rules"

if [ -f "$RULES_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: rules file and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100510"' "$RULES_FILE"; then
    log "OK: the rules are already in place. Nothing to do."
    exit 0
fi

if grep -qE 'rule id="10051[0-9]"' "$RULES_FILE"; then
    log "ERROR: a rule ID from 100510 to 100519 already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100510 to 100519 are free"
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

<!-- Service account shell and CPU load rules, added 2026-10-04 by add-service-shell-cpu-rules.sh
     (Phase 6 extension 6L part 2). Levels: 12 urgent, 10 push, below 10 logged only. -->
<group name="local,linux_host,audit,">

  <rule id="100510" level="5">
    <if_sid>80792</if_sid>
    <field name="audit.exe" type="pcre2">/(?:sh|bash|dash|zsh|ksh|nc|ncat|netcat|nc\.openbsd|nc\.traditional|socat|curl|wget|perl|ruby|busybox)$</field>
    <description>Linux: a SERVICE ACCOUNT (uid $(audit.euid)) ran a shell or network tool: $(audit.exe). Observation stage, logged only.</description>
  </rule>

  <!-- Python is caught first by stock rule 92600 (0850-audit_rules.xml), so it needs its own child there. -->
  <rule id="100513" level="5">
    <if_sid>92600</if_sid>
    <field name="audit.key">^audit-wazuh-c$</field>
    <description>Linux: a SERVICE ACCOUNT (uid $(audit.euid)) ran Python: $(audit.exe). Observation stage, logged only.</description>
  </rule>

</group>

<group name="ossec,local,linux_host,">

  <rule id="100511" level="1">
    <if_sid>530</if_sid>
    <match>^ossec: output: 'cpu-load15':</match>
    <description>CPU load check result.</description>
  </rule>

  <rule id="100512" level="10" ignore="3600">
    <if_sid>100511</if_sid>
    <match type="pcre2">'cpu-load15': (?:9\d|[1-9]\d{2,})$</match>
    <description>Linux: SUSTAINED HIGH CPU on a monitored machine. The 15-minute load is at or above 90 percent of its cores. One push per hour.</description>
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
run_test 100510 "web server account runs a shell" "${A1}\"sh\" exe=\"/usr/bin/dash\"${A2}"
run_test 100510 "web server account runs bash" "${A1}\"bash\" exe=\"/usr/bin/bash\"${A2}"
run_test 100510 "web server account runs curl" "${A1}\"curl\" exe=\"/usr/bin/curl\"${A2}"
run_test 100513 "web server account runs python" "${A1}\"python3\" exe=\"/usr/bin/python3.13\"${A2}"
no_match_test 100510 "web server account runs php (normal)" "${A1}\"php\" exe=\"/usr/bin/php8.4\"${A2}"
no_match_test 100510 "program whose name only ends in sh (normal)" "${A1}\"ssh\" exe=\"/usr/bin/ssh\"${A2}"
run_test 100511 "CPU load 12 percent (no push)" "$C 12"
run_test 100511 "CPU load 9 percent (no push)" "$C 9"
run_test 100511 "CPU load 89 percent (no push)" "$C 89"
run_test 100512 "CPU load 95 percent" "$C 95"
run_test 100512 "CPU load 140 percent" "$C 140"
run_test 100460 "hardware log check still works" "ossec: output: 'idrac-sel': sel-usage 68"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 12 rule tests passed"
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

log "DONE: rules 100510 to 100513 are live."
exit 0

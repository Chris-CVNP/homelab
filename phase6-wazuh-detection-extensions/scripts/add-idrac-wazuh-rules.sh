#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-idrac-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6K, hardware part, manager side. Rules for
#           the hardware event log lines sent by check-idrac-sel.sh on
#           the Proxmox host.
#             100460 level 1   any hardware log check line (not stored)
#             100461 level 10  new hardware event
#             100462 level 12  new event ASSERTED for power, drive, fan,
#                              temperature, voltage, memory, processor,
#                              battery, watchdog, or chassis intrusion
#             100463 level 10  hardware event log 90 percent full or more
#                              (one push per day)
#             100464 level 10  hardware event log cleared or reset
#             100465 level 10  hardware event log could not be read
#                              (one push per hour)
#           Decoder ossec-idrac-sel puts the event text in the push.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-idrac-wazuh-rules.sh
# Notes:    Backs up local_rules.xml and local_decoder.xml, appends to
#           both, validates with wazuh-analysisd -t, tests with
#           wazuh-logtest against real event lines, restarts the manager.
#           Restores both files if any step fails.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
DEC_FILE="/var/ossec/etc/decoders/local_decoder.xml"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BACKUP="/root/local_rules.xml.bak-$STAMP"
DEC_BACKUP="/root/local_decoder.xml.bak-$STAMP"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/add-idrac-wazuh-rules.log"
P="ossec: output: 'idrac-sel':"
FAILED=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    if cp -p "$RULES_BACKUP" "$RULES_FILE" && cp -p "$DEC_BACKUP" "$DEC_FILE"; then
        log "OK: restored $RULES_FILE and $DEC_FILE from the backups"
    else
        log "ERROR: restore failed. Backups are $RULES_BACKUP and $DEC_BACKUP"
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

# field_test LABEL LINE TEXT_THAT_MUST_APPEAR
field_test() {
    if printf '%s\n' "$2" | "$LOGTEST" 2>&1 | grep -qF "$3"; then
        log "PASS: $1 -> $3"
    else
        log "FAIL: $1 -> the decoder did not produce $3"
        FAILED=$((FAILED + 1))
    fi
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: hardware event log rules"

if [ -f "$RULES_FILE" ] && [ -f "$DEC_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: rules file, decoder file, and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100460"' "$RULES_FILE" && grep -q 'decoder name="ossec-idrac-sel"' "$DEC_FILE"; then
    log "OK: the hardware event log rules are already in place. Nothing to do."
    exit 0
fi

if grep -qE 'rule id="10046[0-9]"' "$RULES_FILE" || grep -q 'ossec-idrac-sel' "$DEC_FILE"; then
    log "ERROR: part of this change already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100460 to 100469 are free"
fi

# ---------------- Back up both files ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP" && cp -p "$DEC_FILE" "$DEC_BACKUP"; then
    log "OK: backed up to $RULES_BACKUP and $DEC_BACKUP"
else
    log "ERROR: could not back up. Nothing was changed."
    exit 1
fi

# ---------------- Append the decoder ----------------
if cat >> "$DEC_FILE" << 'EOF_DEC'

<!-- Hardware event log lines from check-idrac-sel.sh, added 2026-10-04 by
     add-idrac-wazuh-rules.sh (Phase 6 extension 6K). Child of the stock ossec decoder.
     Line: ossec: output: 'idrac-sel': sel-new 2b9 | 03/18/2026 | 10:46:33 AM CDT | Physical Security Intrusion | General Chassis intrusion () | Asserted -->
<decoder name="ossec-idrac-sel">
  <parent>ossec</parent>
  <type>ossec</type>
  <prematch offset="after_parent">^output: 'idrac-sel': sel-new </prematch>
  <regex offset="after_prematch">^(\.+)</regex>
  <order>extra_data</order>
</decoder>
EOF_DEC
then
    log "OK: decoder appended to $DEC_FILE"
else
    log "ERROR: could not write to $DEC_FILE"
    restore
    exit 1
fi

# ---------------- Append the rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Server hardware event log rules, added 2026-10-04 by add-idrac-wazuh-rules.sh (Phase 6 extension 6K).
     Levels: 12 urgent, 10 push, below 10 logged only. -->
<group name="ossec,hardware,local,">

  <rule id="100460" level="1">
    <if_sid>530</if_sid>
    <match>^ossec: output: 'idrac-sel':</match>
    <description>Server hardware event log check result.</description>
  </rule>

  <rule id="100461" level="10">
    <if_sid>100460</if_sid>
    <match>: sel-new </match>
    <description>Server hardware (R320): new hardware event: $(extra_data)</description>
  </rule>

  <rule id="100462" level="12">
    <if_sid>100461</if_sid>
    <match type="pcre2">(?i)\| [^|]*(?:power|drive|disk|fan|temperature|voltage|memory|processor|battery|watchdog|intrusion|critical)[^|]*\|.*\| Asserted$</match>
    <description>Server hardware (R320): HARDWARE PROBLEM or CHASSIS OPENED: $(extra_data)</description>
  </rule>

  <rule id="100463" level="10" ignore="86400">
    <if_sid>100460</if_sid>
    <match type="pcre2">: sel-usage (?:9\d|100)$</match>
    <description>Server hardware (R320): the hardware event log is 90 percent full or more. When it is full, new hardware events are not recorded. One push per day.</description>
  </rule>

  <rule id="100464" level="10">
    <if_sid>100460</if_sid>
    <match>: sel-reset </match>
    <description>Server hardware (R320): the hardware event log was CLEARED or reset.</description>
  </rule>

  <rule id="100465" level="10" ignore="3600">
    <if_sid>100460</if_sid>
    <match>: sel-error </match>
    <description>Server hardware (R320): the hardware event log could NOT be read. Hardware alerts are blind. One push per hour.</description>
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
    log "OK: wazuh-analysisd -t accepted the decoder and rules"
else
    log "ERROR: wazuh-analysisd -t rejected the decoder or rules"
    restore
    exit 1
fi

# ---------------- Test (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."
field_test "event text decoded" "$P sel-new 2b9 | 03/18/2026 | 10:46:33 AM CDT | Physical Security Intrusion | General Chassis intrusion () | Asserted" "Physical Security Intrusion | General Chassis intrusion () | Asserted'"
run_test 100460 "routine check (no push)" "$P sel-usage 68"
run_test 100462 "chassis opened" "$P sel-new 2b9 | 03/18/2026 | 10:46:33 AM CDT | Physical Security Intrusion | General Chassis intrusion () | Asserted"
run_test 100461 "chassis closed" "$P sel-new 2ba | 03/18/2026 | 10:46:38 AM CDT | Physical Security Intrusion | General Chassis intrusion () | Deasserted"
run_test 100462 "power supply failure" "$P sel-new 2bb | 10/04/2026 | 10:46:38 PM CDT | Power Supply #0x63 | Failure detected () | Asserted"
run_test 100462 "drive fault" "$P sel-new 2bc | 10/04/2026 | 10:46:38 PM CDT | Drive Slot / Bay #0xa0 | Drive Fault () | Asserted"
run_test 100461 "unclassified event" "$P sel-new 2b4 | 03/11/2026 | 03:48:53 AM CDT | Unknown #0x27 | | Asserted"
run_test 100463 "event log 95 percent full" "$P sel-usage 95"
run_test 100460 "event log 9 percent full (no push)" "$P sel-usage 9"
run_test 100464 "event log cleared" "$P sel-reset entries went from 698 to 0"
run_test 100465 "event log unreadable" "$P sel-error could not read the hardware event log"
run_test 100403 "CrowdSec service check still works (no push)" "ossec: output: 'crowdsec-services': crowdsec active"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 12 tests passed"
fi

# ---------------- Restart the manager ----------------
log "Restarting wazuh-manager. This can take several minutes."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and is active"
else
    log "ERROR: wazuh-manager did not come back up. Restoring the backups and restarting."
    restore
    systemctl restart wazuh-manager
    if systemctl is-active --quiet wazuh-manager; then
        log "OK: wazuh-manager is active again on the old files"
    else
        log "ERROR: wazuh-manager is still down. Check: journalctl -u wazuh-manager"
    fi
    exit 1
fi

log "DONE: hardware event log rules 100460 to 100465 are live."
exit 0

#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-proxmox-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6K, Proxmox part. Push rules for the
#           Proxmox host, built on the stock Proxmox VE rules (87200).
#             100450 level 10  web UI or API login FAILED (one per 5 min)
#             100457 level 0   tasks started from the host command line
#                              (qm, pct, pvesh, vzdump, pvescheduler)
#             100451 level 3   any task started (logged only)
#             100452 level 12  destructive task: VM or container
#                              destroyed, rolled back, restored over, or
#                              a snapshot deleted
#             100453 level 10  VM or container created, cloned,
#                              snapshotted, stopped, shut down, rebooted,
#                              reset, suspended, migrated, or moved
#             100454 level 10  host root shell opened in the web UI
#             100456 level 10  a task ended with an error
#           Decoders pvedaemon-task and pve-cli read the task type, guest
#           ID, and user out of the task line.
#           Changes to users, API tokens, and permissions are already
#           covered by rule 100100 (/etc/pve file changes).
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-proxmox-wazuh-rules.sh
# Notes:    Backs up local_rules.xml and local_decoder.xml, appends to
#           both, validates with wazuh-analysisd -t, tests with
#           wazuh-logtest against real lines from the host, restarts the
#           manager. Restores both files if any step fails.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
DEC_FILE="/var/ossec/etc/decoders/local_decoder.xml"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BACKUP="/root/local_rules.xml.bak-$STAMP"
DEC_BACKUP="/root/local_decoder.xml.bak-$STAMP"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/add-proxmox-wazuh-rules.log"
D="Oct 04 22:30:55 STEELBYTE-R320 pvedaemon[2413]: <root@pam>"
U="UPID:STEELBYTE-R320:002B331F:04480BC2:6ABC5C29"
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

log "START: Proxmox rules"

if [ -f "$RULES_FILE" ] && [ -f "$DEC_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: rules file, decoder file, and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100450"' "$RULES_FILE" && grep -q 'decoder name="pvedaemon-task"' "$DEC_FILE"; then
    log "OK: the Proxmox rules are already in place. Nothing to do."
    exit 0
fi

if grep -qE 'rule id="1004[5-9][0-9]"' "$RULES_FILE" || grep -qE 'pvedaemon-task|pve-cli' "$DEC_FILE"; then
    log "ERROR: part of this change already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100450 to 100499 are free"
fi

# ---------------- Back up both files ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP" && cp -p "$DEC_FILE" "$DEC_BACKUP"; then
    log "OK: backed up to $RULES_BACKUP and $DEC_BACKUP"
else
    log "ERROR: could not back up. Nothing was changed."
    exit 1
fi

# ---------------- Append the decoders ----------------
if cat >> "$DEC_FILE" << 'EOF_DEC'

<!-- Proxmox task lines, added 2026-10-04 by add-proxmox-wazuh-rules.sh (Phase 6 extension 6K).
     Format: <user> starting task UPID:node:pid:pstart:start:type:guest:user:
     pvedaemon is the stock decoder (web UI and API). pve-cli covers the same
     task lines written by the host command-line tools. -->
<decoder name="pvedaemon-task">
  <parent>pvedaemon</parent>
  <prematch> task UPID:</prematch>
  <regex type="pcre2" offset="after_prematch">^[^:]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:([a-z_]+):([^:]*):([^:]+):</regex>
  <order>pve_task, pve_guest, pve_user</order>
</decoder>

<decoder name="pve-cli">
  <program_name>^qm$|^pct$|^pvesh$|^vzdump$|^pvescheduler$</program_name>
</decoder>

<decoder name="pve-cli-task">
  <parent>pve-cli</parent>
  <prematch> task UPID:</prematch>
  <regex type="pcre2" offset="after_prematch">^[^:]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:([a-z_]+):([^:]*):([^:]+):</regex>
  <order>pve_task, pve_guest, pve_user</order>
</decoder>
EOF_DEC
then
    log "OK: decoders appended to $DEC_FILE"
else
    log "ERROR: could not write to $DEC_FILE"
    restore
    exit 1
fi

# ---------------- Append the rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Proxmox rules, added 2026-10-04 by add-proxmox-wazuh-rules.sh (Phase 6 extension 6K).
     Levels: 12 urgent, 10 push, below 10 logged only. -->
<group name="syslog,proxmox-ve,local,">

  <rule id="100450" level="10" ignore="300">
    <if_sid>87201</if_sid>
    <description>Proxmox: web UI or API LOGIN FAILED for $(user) from $(srcip). One push per 5 minutes.</description>
  </rule>

  <rule id="100457" level="0">
    <decoded_as>pve-cli</decoded_as>
    <description>Proxmox command-line tool messages grouped.</description>
  </rule>

  <rule id="100451" level="3">
    <if_sid>87200,100457</if_sid>
    <match>> starting task UPID:</match>
    <description>Proxmox: task started: $(pve_task) on guest $(pve_guest) by $(pve_user).</description>
  </rule>

  <rule id="100452" level="12">
    <if_sid>100451</if_sid>
    <match type="pcre2">:(?:qmdestroy|vzdestroy|qmrollback|vzrollback|qmdelsnapshot|vzdelsnapshot|qmrestore|vzrestore):[^:]*:[^:]+:$</match>
    <description>Proxmox: DESTRUCTIVE action $(pve_task) on guest $(pve_guest) by $(pve_user). A VM or container was destroyed, rolled back, restored over, or had a snapshot deleted.</description>
  </rule>

  <rule id="100453" level="10">
    <if_sid>100451</if_sid>
    <match type="pcre2">:(?:qmcreate|vzcreate|qmclone|vzclone|qmsnapshot|vzsnapshot|qmtemplate|vztemplate|qmstop|vzstop|qmshutdown|vzshutdown|qmreboot|vzreboot|qmreset|qmsuspend|vzsuspend|qmigrate|vzmigrate|qmmove|move_volume):[^:]*:[^:]+:$</match>
    <description>Proxmox: $(pve_task) on guest $(pve_guest) by $(pve_user). A VM or container was created, cloned, snapshotted, stopped, or moved.</description>
  </rule>

  <rule id="100454" level="10">
    <if_sid>100451</if_sid>
    <match type="pcre2">:vncshell:[^:]*:[^:]+:$</match>
    <description>Proxmox: a HOST ROOT SHELL was opened in the web UI by $(pve_user).</description>
  </rule>

  <rule id="100456" level="10">
    <if_sid>87200,100457</if_sid>
    <match type="pcre2">> end task UPID:[^:]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:(?!vnc|spice)[a-z_]+:[^:]*:[^:]+: (?!OK$).+$</match>
    <description>Proxmox: a task FAILED: $(pve_task) on guest $(pve_guest) by $(pve_user).</description>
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
    log "OK: wazuh-analysisd -t accepted the decoders and rules"
else
    log "ERROR: wazuh-analysisd -t rejected the decoders or rules"
    restore
    exit 1
fi

# ---------------- Test (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."
field_test "task type decoded" "$D starting task $U:qmsnapshot:101:root@pam:" "pve_task: 'qmsnapshot'"
field_test "guest ID decoded" "$D starting task $U:qmsnapshot:101:root@pam:" "pve_guest: '101'"
field_test "user decoded" "$D starting task $U:qmsnapshot:101:root@pam:" "pve_user: 'root@pam'"
run_test 87203 "successful login (stock rule, no push)" "$D successful auth for user 'root@pam'"
run_test 100450 "failed login" "Oct 04 22:30:55 STEELBYTE-R320 pvedaemon[2413]: authentication failure; rhost=::ffff:10.10.65.11 user=root@pam msg=Authentication failure"
run_test 100453 "snapshot taken" "$D starting task $U:qmsnapshot:101:root@pam:"
run_test 100453 "VM stopped" "$D starting task $U:qmstop:200:root@pam:"
run_test 100453 "snapshot taken from the command line" "Oct 04 22:30:55 STEELBYTE-R320 qm[40112]: <root@pam> starting task $U:qmsnapshot:201:root@pam:"
run_test 100452 "snapshot deleted" "$D starting task $U:qmdelsnapshot:101:root@pam:"
run_test 100452 "VM destroyed" "$D starting task $U:qmdestroy:105:root@pam:"
run_test 100452 "VM rolled back" "$D starting task $U:qmrollback:201:root@pam:"
run_test 100454 "host shell opened in the web UI" "$D starting task $U:vncshell::root@pam:"
run_test 100451 "VM console opened (no push)" "$D starting task $U:vncproxy:202:root@pam:"
run_test 100451 "VM started (no push)" "$D starting task $U:qmstart:200:root@pam:"
no_push_test 100456 "task ended OK (no push)" "$D end task $U:qmsnapshot:101:root@pam: OK"
run_test 100456 "task failed" "$D end task $U:qmstart:201:root@pam: VM 201 already running"
no_push_test 100456 "console task ended with an error (no push)" "$D end task $U:vncproxy:202:root@pam: connection timed out"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 17 tests passed"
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

log "DONE: Proxmox rules 100450 to 100457 are live."
exit 0

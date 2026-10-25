#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-success-indicator-rules.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6C, manager side. Level 12 pushes for signs
#           that an attack worked, on any agent.
#             100230 level 12  SSH login from a source that is not one of
#                              the admin devices
#             100231 level 3   SSH login from an admin device (logged only)
#             100232 level 12  new local user created
#             100233 level 12  passwd, shadow, sudoers, Caddy, or CrowdSec
#                              file added, changed, or deleted
#             100234 level 3   CrowdSec hub files (updated nightly by
#                              crowdsec-hubupdate.timer; logged only)
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-success-indicator-rules.sh
# Notes:    Backs up local_rules.xml, appends, validates with
#           wazuh-analysisd -t, tests with wazuh-logtest, restarts the
#           manager. Restores the backup if any step fails. The file
#           rules (100233, 100234) cannot be tested with wazuh-logtest;
#           they are tested with real file changes afterwards.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/add-success-indicator-rules.log"
SSH_PRE="Oct  4 22:00:00 Ubuntu-RIP-01 sshd[4321]: Accepted"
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

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: success indicator rules"

if [ -f "$RULES_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: rules file and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100230"' "$RULES_FILE"; then
    log "OK: the success indicator rules are already in place. Nothing to do."
    exit 0
fi

if grep -qE 'rule id="1002[3-5][0-9]"' "$RULES_FILE"; then
    log "ERROR: a rule ID from 100230 to 100259 already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100230 to 100259 are free"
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

<!-- Success indicator rules, added 2026-10-04 by add-success-indicator-rules.sh (Phase 6 extension 6C).
     Admin devices: desktop 10.10.65.11, laptop 10.10.65.10, WireGuard laptop 192.0.2.2, WireGuard iPhone 192.0.2.4. -->
<group name="local,success_indicator,authentication_success,">

  <rule id="100230" level="12">
    <if_sid>5715</if_sid>
    <description>SSH: LOGIN from an UNEXPECTED SOURCE. User $(dstuser) logged in from $(srcip), which is not one of your admin devices.</description>
  </rule>

  <rule id="100231" level="3">
    <if_sid>100230</if_sid>
    <match type="pcre2"> from (?:10\.10\.65\.1[01]|10\.10\.55\.[24]) port </match>
    <description>SSH: login from one of your own admin devices ($(srcip)).</description>
  </rule>

</group>

<group name="local,success_indicator,adduser,">

  <rule id="100232" level="12">
    <if_sid>5902</if_sid>
    <description>A NEW LOCAL USER was created on a monitored machine. If you did not just create it, treat it as a break-in.</description>
  </rule>

</group>

<group name="local,syscheck,success_indicator,">

  <rule id="100233" level="12">
    <if_sid>550,553,554</if_sid>
    <field name="file">^/etc/passwd$|^/etc/shadow$|^/etc/sudoers$|^/etc/sudoers.d/|^/etc/caddy/|^/etc/crowdsec/</field>
    <description>A LOGIN, SUDO, CADDY, or CROWDSEC file was added, changed, or deleted: $(file)</description>
  </rule>

  <rule id="100234" level="3">
    <if_sid>100233</if_sid>
    <field name="file">^/etc/crowdsec/hub/</field>
    <description>CrowdSec hub file updated (nightly hub update): $(file)</description>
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
run_test 100231 "SSH login from the desktop (no push)" "$SSH_PRE publickey for adminuser from 10.10.65.11 port 51234 ssh2: ED25519 SHA256:abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG"
run_test 100231 "SSH login from the laptop (no push)" "$SSH_PRE publickey for adminuser from 10.10.65.10 port 51234 ssh2"
run_test 100231 "SSH login from the WireGuard iPhone (no push)" "$SSH_PRE publickey for adminuser from 192.0.2.4 port 51234 ssh2"
run_test 100230 "SSH login from the internet" "$SSH_PRE password for root from 203.0.113.50 port 40022 ssh2"
run_test 100230 "SSH login from another server" "$SSH_PRE publickey for adminuser from 10.10.50.10 port 40022 ssh2"
run_test 100230 "SSH login from a look-alike address" "$SSH_PRE password for adminuser from 10.10.65.110 port 40022 ssh2"
run_test 100230 "SSH login from the GLPI-only WireGuard peer" "$SSH_PRE password for adminuser from 192.0.2.5 port 40022 ssh2"
run_test 100232 "new local user" "Oct  4 22:00:00 Ubuntu-RIP-01 useradd[5555]: new user: name=intruder, UID=1001, GID=1001, home=/home/intruder, shell=/bin/bash, from=/dev/pts/1"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 8 rule tests passed"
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

log "DONE: rules 100230 to 100234 are live."
exit 0

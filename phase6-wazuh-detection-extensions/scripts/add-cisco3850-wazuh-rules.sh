#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-cisco3850-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Pre-stage the Cisco Catalyst 3850 alert rules on the Wazuh
#           manager before the switch syslog feed exists (Phase 6
#           extension 6F). Adds rule IDs 100350 to 100362 as children of
#           the stock Cisco IOS rules (4700 to 4724).
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-cisco3850-wazuh-rules.sh
# Notes:    Backs up local_rules.xml, appends the rules, validates the
#           whole ruleset with wazuh-analysisd -t, tests the rules with
#           wazuh-logtest, and only then restarts the manager. Restores
#           the backup automatically if validation, a required test, or
#           the restart fails. Safe to run again. The rules stay idle
#           until the switch has a logging host (6I). The login rules
#           also need "login on-success log" and "login on-failure log"
#           on the switch, which are not configured yet.
#

# ---------------- Variables ----------------
RULES_DIR="/var/ossec/etc/rules"
RULES_FILE="$RULES_DIR/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/add-cisco3850-wazuh-rules.log"
STAMP="*Oct  1 17:58:11.950:"
REQUIRED_FAILED=0
INFO_FAILED=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    if cp -p "$RULES_BACKUP" "$RULES_FILE"; then
        log "OK: restored $RULES_FILE from $RULES_BACKUP"
    else
        log "ERROR: could not restore $RULES_FILE. The backup is at $RULES_BACKUP"
    fi
}

# run_test KIND EXPECTED_ID LABEL LINE [SECOND_LINE]
# KIND is required or info. With a second line, both go to one logtest
# session and the rule matched by the second line is the one checked.
run_test() {
    local kind="$1" want="$2" label="$3" got
    if [ -n "$5" ]; then
        got=$(printf '%s\n%s\n' "$4" "$5" | "$LOGTEST" 2>&1 | grep -o "id: '[0-9]*'" | tail -1 | grep -o '[0-9]*')
    else
        got=$(printf '%s\n' "$4" | "$LOGTEST" 2>&1 | grep -o "id: '[0-9]*'" | tail -1 | grep -o '[0-9]*')
    fi
    if [ "$got" = "$want" ]; then
        log "PASS ($kind): $label -> rule $got"
    elif [ "$kind" = "required" ]; then
        log "FAIL (required): $label -> expected rule $want, got '${got:-no rule}'"
        REQUIRED_FAILED=$((REQUIRED_FAILED + 1))
    else
        log "CHECK (info): $label -> expected rule $want, got '${got:-no rule}'"
        INFO_FAILED=$((INFO_FAILED + 1))
    fi
}

# rule_for LINE: print the rule ID wazuh-logtest picks for one line.
rule_for() {
    printf '%s\n' "$1" | "$LOGTEST" 2>&1 | grep -o "id: '[0-9]*'" | tail -1 | grep -o '[0-9]*'
}

# run_either EXPECTED_ID LABEL MESSAGE
# Required test. The message is tried the way the switch stores it and the
# way it sends it to a syslog host (with a message counter in front).
# Passing in either form passes the test; both results are logged.
run_either() {
    local want="$1" label="$2" plain wire
    plain=$(rule_for "$STAMP $3")
    wire=$(rule_for "108: $STAMP $3")
    if [ "$plain" = "$want" ] || [ "$wire" = "$want" ]; then
        log "PASS (required): $label -> buffer format rule '${plain:-none}', syslog format rule '${wire:-none}'"
    else
        log "FAIL (required): $label -> expected rule $want, got buffer '${plain:-none}', syslog '${wire:-none}'"
        REQUIRED_FAILED=$((REQUIRED_FAILED + 1))
    fi
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: pre-stage Cisco 3850 rules in Wazuh"

if [ -f "$RULES_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: $RULES_FILE, wazuh-logtest, and wazuh-analysisd found"
else
    log "ERROR: $RULES_FILE, $LOGTEST, or $ANALYSISD not found. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager is active"
else
    log "ERROR: wazuh-manager is not active. Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100350"' "$RULES_FILE"; then
    log "OK: the Cisco 3850 rules are already in $RULES_FILE. Nothing to do."
    exit 0
fi

if grep -rqE 'rule id="1003[5-9][0-9]"' "$RULES_DIR"; then
    log "ERROR: a rule ID from 100350 to 100399 is already in $RULES_DIR. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100350 to 100399 are free"
fi

# ---------------- Back up, then append the rules ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up rules to $RULES_BACKUP"
else
    log "ERROR: could not back up $RULES_FILE. Nothing was changed."
    exit 1
fi

if cat >> "$RULES_FILE" << 'EOF_RULES'
<!-- Cisco Catalyst 3850 rules, pre-staged 2026-10-04 by add-cisco3850-wazuh-rules.sh (Phase 6 extension 6F).
     Children of the stock Cisco IOS rules (4700 grouping, 4712 to 4716 by severity,
     4721 config change, 4722 login success, 4724 login failure).
     Levels: 12 urgent, 10 normal push, below 10 logged only.
     A rule with an ignore time pushes at most once per window; inside the window
     wazuh-analysisd alerts on the parent rule instead, so the event is still recorded. -->
<group name="syslog,cisco_ios,cisco_3850_custom,">

  <!-- Logins. The switch only writes these lines once "login on-failure log" and
       "login on-success log" are configured. -->
  <rule id="100350" level="10" ignore="300">
    <if_sid>4724</if_sid>
    <description>Cisco 3850: FAILED login to the switch. One push per 5 minutes; every failure is in the Wazuh log.</description>
    <group>authentication_failed,</group>
  </rule>

  <rule id="100351" level="12">
    <if_sid>4722</if_sid>
    <description>Cisco 3850: switch login from an UNEXPECTED device. The source is not the desktop, the laptop, or a WireGuard admin peer. If this was not you, investigate now.</description>
    <group>authentication_success,</group>
  </rule>

  <rule id="100352" level="10">
    <if_sid>100351</if_sid>
    <match type="pcre2">\[Source: (?:10\.10\.65\.1[01]|10\.10\.55\.[24])\]</match>
    <description>Cisco 3850: switch login from one of your own admin devices.</description>
    <group>authentication_success,</group>
  </rule>

  <!-- Configuration changes -->
  <rule id="100353" level="10" ignore="600">
    <if_sid>4721</if_sid>
    <description>Cisco 3850: the switch CONFIGURATION was changed. One push per 10 minutes; every change is in the Wazuh log.</description>
    <group>config_changed,</group>
  </rule>

  <rule id="100354" level="12">
    <if_sid>4721</if_sid>
    <field name="cisco.mnemonic">^CONFIG_P$</field>
    <description>Cisco 3850: the switch was configured PROGRAMMATICALLY (not from a terminal). This is one of the indicators Cisco lists for the web UI exploit CVE-2023-20198. Investigate now.</description>
    <group>config_changed,</group>
  </rule>

  <!-- HTTPS web interface login -->
  <rule id="100355" level="12">
    <if_sid>4715</if_sid>
    <field name="cisco.facility">^SEC_LOGIN$</field>
    <field name="cisco.mnemonic">^WEBLOGIN_SUCCESS$</field>
    <description>Cisco 3850: someone logged in to the switch WEB INTERFACE. The switch is past end of support and cannot be patched against web UI exploits. If this was not you, investigate now.</description>
    <group>authentication_success,</group>
  </rule>

  <!-- Access list denials. Needs the log keyword on the deny line of the management access list. -->
  <rule id="100356" level="5">
    <if_sid>4716</if_sid>
    <field name="cisco.facility">^SEC$</field>
    <field name="cisco.mnemonic">^IPACCESSLOG</field>
    <match>denied</match>
    <description>Cisco 3850: an access list denied a connection.</description>
  </rule>

  <rule id="100357" level="10" ignore="600">
    <if_sid>100356</if_sid>
    <description>Cisco 3850: an ACCESS LIST on the switch DENIED a connection, such as a device outside the management list trying to reach the switch. One push per 10 minutes.</description>
  </rule>

  <!-- Reload and restart -->
  <rule id="100358" level="10">
    <if_sid>4715</if_sid>
    <field name="cisco.facility">^SYS$</field>
    <field name="cisco.mnemonic">^RELOAD$|^RESTART$</field>
    <description>Cisco 3850: the switch was RELOADED or has RESTARTED.</description>
  </rule>

  <!-- Uplinks: Gi1/0/1 trunk to pfSense, Gi1/0/45 and Gi1/0/47 to the R320 -->
  <rule id="100359" level="10" ignore="300">
    <if_sid>4713</if_sid>
    <field name="cisco.facility">^LINK$</field>
    <match type="pcre2">Interface GigabitEthernet1/0/(?:1|45|47), changed state to down</match>
    <description>Cisco 3850: an UPLINK went DOWN (Gi1/0/1 to pfSense, or Gi1/0/45 or Gi1/0/47 to the R320). One push per 5 minutes.</description>
  </rule>

  <!-- Layer 2 attack indicators -->
  <rule id="100360" level="10" ignore="600">
    <if_sid>4714</if_sid>
    <field name="cisco.mnemonic">^MACFLAP_NOTIF$</field>
    <description>Cisco 3850: a MAC address is flapping between two ports. Possible spoofing or a loop. One push per 10 minutes.</description>
  </rule>

  <rule id="100361" level="10" ignore="600">
    <if_sid>4712</if_sid>
    <field name="cisco.mnemonic">^PSECURE_VIOLATION</field>
    <description>Cisco 3850: PORT SECURITY violation, an unknown device was plugged in to a protected port. One push per 10 minutes.</description>
  </rule>

  <rule id="100362" level="12" ignore="600">
    <if_sid>4700</if_sid>
    <field name="cisco.facility">^DHCP_SNOOPING$</field>
    <field name="cisco.mnemonic">UNTRUSTED_PORT</field>
    <description>Cisco 3850: a ROGUE DHCP SERVER answered on a port that is not the pfSense trunk. Investigate now. One push per 10 minutes.</description>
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

# ---------------- Validate the whole ruleset ----------------
if VALIDATE=$("$ANALYSISD" -t 2>&1); then
    log "OK: wazuh-analysisd -t accepted the ruleset"
else
    log "ERROR: wazuh-analysisd -t rejected the ruleset:"
    echo "$VALIDATE" | tail -15 | tee -a "$LOG_FILE"
    restore
    exit 1
fi

# ---------------- Test the rules (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."

# Required: real line wording and timestamp format from this switch's log buffer.
run_either 100359 "R320 uplink Gi1/0/45 down" "%LINK-3-UPDOWN: Interface GigabitEthernet1/0/45, changed state to down"
run_either 100359 "pfSense trunk Gi1/0/1 down" "%LINK-3-UPDOWN: Interface GigabitEthernet1/0/1, changed state to down"
run_either 4713 "access point port Gi1/0/17 down stays on the stock rule" "%LINK-3-UPDOWN: Interface GigabitEthernet1/0/17, changed state to down"
run_either 4713 "uplink coming up stays on the stock rule" "%LINK-3-UPDOWN: Interface GigabitEthernet1/0/45, changed state to up"

# Informational: wording from Cisco and Wazuh documentation. This switch has not produced these lines yet.
W="108: $STAMP"
run_test info 100350 "failed login" \
    "$W %SEC_LOGIN-4-LOGIN_FAILED: Login failed [user: switchadmin] [Source: 10.10.65.50] [localport: 22] [Reason: Login Authentication Failed] at 19:00:00 UTC Sun Oct 4 2026"
run_test info 100352 "login from the desktop" \
    "$W %SEC_LOGIN-5-LOGIN_SUCCESS: Login Success [user: switchadmin] [Source: 10.10.65.11] [localport: 22] at 19:00:00 UTC Sun Oct 4 2026"
run_test info 100351 "login from an unexpected address" \
    "$W %SEC_LOGIN-5-LOGIN_SUCCESS: Login Success [user: switchadmin] [Source: 10.10.65.110] [localport: 22] at 19:00:00 UTC Sun Oct 4 2026"
run_test info 100353 "configuration change" \
    "$W %SYS-5-CONFIG_I: Configured from console by switchadmin on vty0 (10.10.65.11)"
run_test info 100354 "programmatic configuration (CVE-2023-20198 indicator)" \
    "$W %SYS-5-CONFIG_P: Configured programmatically by process SEP_webui_wsma_http from console as switchadmin on vty0"
run_test info 100355 "web interface login" \
    "$W %SEC_LOGIN-5-WEBLOGIN_SUCCESS: Login Success [user: switchadmin] [Source: 10.10.65.11] at 19:00:00 UTC Sun Oct 4 2026"
run_test info 100357 "access list denial" \
    "$W %SEC-6-IPACCESSLOGS: list MGMT_ACCESS denied 10.10.65.50 1 packet"
run_test info 100358 "reload requested" \
    "$W %SYS-5-RELOAD: Reload requested by switchadmin on vty0 (10.10.65.11). Reload Reason: Reload Command."
run_test info 100358 "system restarted" \
    "$W %SYS-5-RESTART: System restarted --"
run_test info 100360 "MAC flap" \
    "$W %SW_MATM-4-MACFLAP_NOTIF: Host 0011.2233.4455 in vlan 50 is flapping between port Gi1/0/45 and port Gi1/0/47"
run_test info 100361 "port security violation" \
    "$W %PORT_SECURITY-2-PSECURE_VIOLATION: Security violation occurred, caused by MAC address 0011.2233.4455 on port GigabitEthernet1/0/11."
run_test info 100362 "rogue DHCP server" \
    "$W %DHCP_SNOOPING-5-DHCP_SNOOPING_UNTRUSTED_PORT: DHCP_SNOOPING drop message on untrusted port, message type: DHCPOFFER, MAC sa: 0011.2233.4455"

if [ "$REQUIRED_FAILED" -gt 0 ]; then
    log "ERROR: $REQUIRED_FAILED required test(s) failed. The rules were not put into service."
    restore
    exit 1
else
    log "OK: all required tests passed ($INFO_FAILED informational check(s) to review)"
fi

# ---------------- Restart the manager so the rules go live ----------------
log "Restarting wazuh-manager. This can take several minutes."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and is active"
else
    log "ERROR: wazuh-manager did not come back up. Restoring the backup and restarting."
    restore
    systemctl restart wazuh-manager
    if systemctl is-active --quiet wazuh-manager; then
        log "OK: wazuh-manager is active again on the old rules"
    else
        log "ERROR: wazuh-manager is still down. Check: journalctl -u wazuh-manager"
    fi
    exit 1
fi

log "DONE: Cisco 3850 rules 100350 to 100362 are loaded. Informational checks to review: $INFO_FAILED"
exit 0

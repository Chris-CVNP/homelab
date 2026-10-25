#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-pfsense-wazuh-rules-v2.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Pre-stage the pfSense alert rules on the Wazuh manager before
#           the pfSense syslog feed exists (Phase 6 extension 6E). Adds
#           rule IDs 100300 to 100340 and lowers stock rule 87702 from
#           level 10 to level 5 so WAN block floods are logged, not pushed.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-pfsense-wazuh-rules-v2.sh
# Notes:    Backs up local_rules.xml, appends the rules, validates the
#           whole ruleset with wazuh-analysisd -t, tests the rules with
#           wazuh-logtest against real lines taken from the pfSense logs,
#           and only then restarts the manager. Restores the backup
#           automatically if validation, a required test, or the restart
#           fails. Safe to run again. The rules stay idle until pfSense
#           remote logging is turned on (6G).
#

# ---------------- Variables ----------------
RULES_DIR="/var/ossec/etc/rules"
RULES_FILE="$RULES_DIR/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/add-pfsense-wazuh-rules.log"
HDR="Oct  4 19:35:24 STEELBYTE-FW-01"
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

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: pre-stage pfSense rules in Wazuh"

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

if grep -q 'rule id="100300"' "$RULES_FILE"; then
    log "OK: the pfSense rules are already in $RULES_FILE. Nothing to do."
    exit 0
fi

if grep -rqE 'rule id="(1003[0-4][0-9]|87702)"' "$RULES_DIR"; then
    log "ERROR: a rule ID from 100300 to 100349, or an existing change to 87702, is already in $RULES_DIR. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100300 to 100349 are free and 87702 has not been changed before"
fi

# ---------------- Back up, then append the rules ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up rules to $RULES_BACKUP"
else
    log "ERROR: could not back up $RULES_FILE. Nothing was changed."
    exit 1
fi

if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- pfSense rules, pre-staged 2026-10-04 by add-pfsense-wazuh-rules.sh (Phase 6 extension 6E).
     Levels: 12 urgent, 10 normal push, below 10 logged only.
     Pattern used throughout: a low-level rule records every event, and a
     child rule with an ignore time sends at most one push per window.
     While a child is inside its ignore time, wazuh-analysisd alerts on the
     parent rule instead (analysisd.c, "alert about the parent one instead").
     wazuh-logtest does not reproduce that, so it is not tested below. -->
<group name="pfsense,pfsense_custom,">

  <!-- Web interface logins -->
  <!-- Child of stock rule 2501 (generic authentication failure), which matches this line first. -->
  <rule id="100300" level="5">
    <if_sid>2501</if_sid>
    <match>webConfigurator authentication error for user</match>
    <description>pfSense web UI: failed login attempt.</description>
    <group>authentication_failed,</group>
  </rule>

  <rule id="100301" level="10" ignore="300">
    <if_sid>100300</if_sid>
    <description>pfSense web UI: FAILED login attempt. Someone entered a wrong username or password on the firewall.</description>
    <group>authentication_failed,</group>
  </rule>

  <rule id="100302" level="12">
    <match>Successful login for user</match>
    <description>pfSense web UI: login from an UNEXPECTED device. The source is not the desktop, the laptop, or a WireGuard admin peer. If this was not you, investigate now.</description>
    <group>authentication_success,</group>
  </rule>

  <rule id="100303" level="10">
    <if_sid>100302</if_sid>
    <match type="pcre2">from: (?:10\.10\.65\.1[01]|10\.10\.55\.[24])\s</match>
    <description>pfSense web UI: login from one of your own admin devices.</description>
    <group>authentication_success,</group>
  </rule>

  <!-- Configuration changes -->
  <rule id="100304" level="5">
    <match>Configuration Change:</match>
    <description>pfSense: configuration change recorded.</description>
    <group>config_changed,</group>
  </rule>

  <rule id="100305" level="10" ignore="600">
    <if_sid>100304</if_sid>
    <description>pfSense: the firewall CONFIGURATION was changed. One push per 10 minutes; every change is in the Wazuh log.</description>
    <group>config_changed,</group>
  </rule>

  <!-- Firewall blocks between networks (children of stock rule 87701) -->
  <rule id="100310" level="5">
    <if_sid>87701</if_sid>
    <srcip>10.10.65.0/24</srcip>
    <dstip>10.10.50.0/24</dstip>
    <options>no_log</options>
    <description>pfSense: office network device blocked reaching the server network.</description>
  </rule>

  <rule id="100311" level="10" ignore="1800">
    <if_sid>100310</if_sid>
    <description>pfSense: an OFFICE network device (VLAN 65) was blocked trying to reach the SERVER network (VLAN 50). Possible lateral movement. One push per 30 minutes.</description>
    <group>firewall_block,</group>
  </rule>

  <rule id="100312" level="5">
    <if_sid>87701</if_sid>
    <srcip>10.10.70.0/24</srcip>
    <dstip negate="yes">10.0.0.0/8</dstip>
    <options>no_log</options>
    <description>pfSense: camera network device blocked going to the internet.</description>
  </rule>

  <rule id="100313" level="12" ignore="1800">
    <if_sid>100312</if_sid>
    <description>pfSense: a CAMERA network device (VLAN 70) tried to reach the INTERNET and was blocked. A camera phoning out is a compromise indicator. One push per 30 minutes.</description>
    <group>firewall_block,</group>
  </rule>

  <rule id="100314" level="5">
    <if_sid>87701</if_sid>
    <srcip>10.10.80.0/24</srcip>
    <dstip>10.0.0.0/8</dstip>
    <options>no_log</options>
    <description>pfSense: guest network device blocked reaching an internal network.</description>
  </rule>

  <rule id="100315" level="10" ignore="1800">
    <if_sid>100314</if_sid>
    <description>pfSense: a GUEST network device (VLAN 80) was blocked trying to reach an INTERNAL network. One push per 30 minutes.</description>
    <group>firewall_block,</group>
  </rule>

  <!-- Gateway monitoring -->
  <rule id="100320" level="3">
    <match>Gateway alarm:</match>
    <description>pfSense: gateway monitor event.</description>
  </rule>

  <rule id="100321" level="10" ignore="600">
    <if_sid>100320</if_sid>
    <match>Alarm:1 RTT</match>
    <description>pfSense: a GATEWAY is DOWN or losing packets (internet connection problem). One push per 10 minutes.</description>
  </rule>

  <rule id="100322" level="5">
    <if_sid>100320</if_sid>
    <match>Alarm:0 RTT</match>
    <description>pfSense: gateway alarm cleared, the connection recovered.</description>
  </rule>

  <!-- Packages -->
  <rule id="100330" level="3">
    <program_name>^pkg-static</program_name>
    <description>pfSense: software package installed, upgraded, or removed.</description>
  </rule>

  <rule id="100331" level="10" ignore="600">
    <if_sid>100330</if_sid>
    <match>^pfSense</match>
    <description>pfSense: a pfSense PACKAGE or system component was installed, upgraded, or removed. One push per 10 minutes.</description>
  </rule>

  <!-- WAN address change. Wording not yet confirmed against a real line: none exists in the current logs. -->
  <rule id="100340" level="5">
    <match>IP Address has changed, killing states</match>
    <description>pfSense: the WAN IP address changed (dynamic DNS has to follow it).</description>
  </rule>

  <!-- Stock rule 87702 (18 blocks from one source in 45 seconds) lowered from 10 to 5:
       internet background scanning would otherwise push constantly. -->
  <rule id="87702" level="5" frequency="18" timeframe="45" ignore="240" overwrite="yes">
    <if_matched_sid>87701</if_matched_sid>
    <same_source_ip />
    <description>Multiple pfSense firewall blocks events from same source.</description>
    <mitre>
      <id>T1110</id>
    </mitre>
    <group>multiple_blocks,pci_dss_1.4,pci_dss_10.6.1,gpg13_4.12,hipaa_164.312.a.1,hipaa_164.312.b,nist_800_53_SC.7,nist_800_53_AU.6,tsc_CC6.7,tsc_CC6.8,tsc_CC7.2,tsc_CC7.3,</group>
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

# Required: real lines from the pfSense logs, in the format pfSense writes them.
run_test required 100301 "web UI failed login" \
    "$HDR php-fpm[3211]: /index.php: webConfigurator authentication error for user 'admin' from: 10.10.65.11"
run_test required 100303 "web UI login from the desktop" \
    "$HDR php-fpm[55331]: /index.php: Successful login for user 'admin' from: 10.10.65.11 (Local Database)"
run_test required 100302 "web UI login from an unexpected address" \
    "$HDR php-fpm[55331]: /index.php: Successful login for user 'admin' from: 10.10.65.110 (Local Database)"
run_test required 100305 "configuration change" \
    "$HDR php-fpm[89456]: NOTICE [Config] Configuration Change: admin@10.10.65.11 (Local Database): Firewall: Rules - saved/edited a firewall rule."
run_test required 100321 "gateway down" \
    "$HDR rc.gateway_alarm[51447]: >>> Gateway alarm: WAN_DHCP (Addr:192.0.2.1 Alarm:1 RTT:14.095ms RTTsd:6.364ms Loss:21%)"
run_test required 100322 "gateway recovered" \
    "$HDR rc.gateway_alarm[97931]: >>> Gateway alarm: WAN_DHCP (Addr:192.0.2.1 Alarm:0 RTT:15.623ms RTTsd:8.734ms Loss:14%)"
run_test required 100330 "ordinary package event" \
    "$HDR pkg-static[74820]: json-c-0.18 deinstalled"

# Informational: lines built from documented formats, not from this firewall's own logs.
run_test info 100331 "pfSense package event" \
    "$HDR pkg-static[74820]: pfSense-pkg-WireGuard-0.2.1_3 installed"
run_test info 100311 "office to server block" \
    "$HDR filterlog[1234]: 5,,,1000102433,igb2.65,match,block,in,4,0x0,,128,24677,0,none,6,tcp,60,10.10.65.50,10.10.50.10,51000,8006,0,S,1,,64240,,mss"
run_test info 100313 "camera to internet block" \
    "$HDR filterlog[1234]: 5,,,1000102433,igb2.70,match,block,in,4,0x0,,128,24677,0,none,17,udp,186,10.10.70.20,192.0.2.50,17500,443,166"
run_test info 100315 "guest to internal block" \
    "$HDR filterlog[1234]: 5,,,1000102433,igb2.80,match,block,in,4,0x0,,128,24677,0,none,17,udp,186,10.10.80.20,10.10.50.201,17500,443,166"
run_test info 87701 "ordinary WAN block stays on the stock rule" \
    "$HDR filterlog[1234]: 5,,,1000102433,igb0,match,block,in,4,0x0,,128,24677,0,none,17,udp,186,192.0.2.77,192.0.2.1,17500,22,166"
run_test info 100340 "WAN IP change (wording unconfirmed)" \
    "$HDR php-fpm[398]: /rc.newwanip: IP Address has changed, killing states on former IP Address 192.0.2.9."
run_test info 100303 "web UI login, line without a hostname" \
    "Oct  4 19:35:24 php-fpm[55331]: /index.php: Successful login for user 'admin' from: 10.10.65.11 (Local Database)"
run_test info 100303 "web UI login, RFC 5424 format" \
    "1 2026-10-04T19:35:24.123456-05:00 STEELBYTE-FW-01 php-fpm 55331 - - /index.php: Successful login for user 'admin' from: 10.10.65.11 (Local Database)"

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

log "DONE: pfSense rules 100300 to 100340 are loaded and rule 87702 is at level 5. Informational checks to review: $INFO_FAILED"
exit 0

#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   tune-phase6-noise.sh
# Author:   SteelByte
# Date:     2026-10-05
# Purpose:  Phase 6 tuning after the first night of alerts. Silences three
#           confirmed false positives and makes the pfSense pushes say
#           which device, server, and port.
#           1. Rule 100610 (level 3): PowerShell writing its own policy
#              test file (__PSScriptPolicyTest_*.ps1) to Temp. Stock rule
#              92213 (level 15) flagged it every time PowerShell opened.
#              Any other file, or any other program, still alerts.
#           2. Rule 100611 (level 3): Windows running "sdbinst.exe -m -bg"
#              as SYSTEM once an hour. Stock rule 92058 (level 12) flagged
#              it every hour. Any other sdbinst use still alerts.
#           3. Rule 100316 (level 3): office-to-server packets that are
#              leftovers of a connection the firewall already closed (any
#              TCP packet that is not a new connection attempt). Only new
#              connection attempts and non-TCP traffic still push.
#           4. The pushes from rules 100311, 100313, and 100315 now
#              include the source address, destination address, and port.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash tune-phase6-noise.sh
# Notes:    Backs up local_rules.xml, edits and appends, validates with
#           wazuh-analysisd -t, tests the firewall rules with
#           wazuh-logtest, restarts the manager. Restores the backup if
#           any step fails. The two Windows rules cannot be fed to
#           wazuh-logtest on the manager; they were tested on a Wazuh
#           engine built from source before delivery.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/tune-phase6-noise.log"
F="Oct  5 02:20:06 filterlog[55555]: 4,,,1000000103,igb2.65,match,block,in,4,0x0,,127,12345,0,DF"
DESC_311='pfSense: OFFICE device $(srcip) was blocked opening a connection to SERVER $(dstip) port $(dstport). Possible lateral movement. One push per 30 minutes.'
DESC_313='pfSense: CAMERA $(srcip) (VLAN 70) tried to reach the INTERNET at $(dstip) port $(dstport) and was blocked. A camera phoning out is a compromise indicator. One push per 30 minutes.'
DESC_315='pfSense: GUEST device $(srcip) (VLAN 80) was blocked reaching INTERNAL address $(dstip) port $(dstport). One push per 30 minutes.'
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

# text_test LABEL LINE TEXT_THAT_MUST_APPEAR
text_test() {
    if printf '%s\n' "$2" | "$LOGTEST" 2>&1 | grep -qF "$3"; then
        log "PASS: $1 -> $3"
    else
        log "FAIL: $1 -> the alert text did not contain: $3"
        FAILED=$((FAILED + 1))
    fi
}

# set_description RULE_ID NEW_TEXT
set_description() {
    RID="$1" NEW="$2" awk '
        index($0, "<rule id=\"" ENVIRON["RID"] "\"") { inside = 1 }
        inside && /<description>/ { sub(/<description>.*<\/description>/, ""); print $0 "<description>" ENVIRON["NEW"] "</description>"; inside = 0; next }
        { print }
    ' "$RULES_FILE" > "$RULES_FILE.new" && cat "$RULES_FILE.new" > "$RULES_FILE" && rm -f "$RULES_FILE.new"
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: Phase 6 noise tuning"

if [ -f "$RULES_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: rules file and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100610"' "$RULES_FILE" && grep -q 'rule id="100316"' "$RULES_FILE"; then
    log "OK: the tuning is already in place. Nothing to do."
    exit 0
fi

if ! grep -q 'rule id="100311"' "$RULES_FILE" || ! grep -q 'rule id="100600"' "$RULES_FILE"; then
    log "ERROR: the pfSense rules (100311) or the Windows rules (100600) are not in $RULES_FILE. Nothing was changed."
    exit 1
fi

if grep -qE 'rule id="(100316|100610|100611)"' "$RULES_FILE"; then
    log "ERROR: part of this change already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100316, 100610, and 100611 are free"
fi

# ---------------- Back up ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up to $RULES_BACKUP"
else
    log "ERROR: could not back up. Nothing was changed."
    exit 1
fi

# ---------------- Put addresses and ports into the three pfSense pushes ----------------
if set_description 100311 "$DESC_311" && set_description 100313 "$DESC_313" && set_description 100315 "$DESC_315" \
    && [ "$(grep -c 'port $(dstport)' "$RULES_FILE")" -ge 3 ]; then
    log "OK: rules 100311, 100313, and 100315 now name the source, destination, and port"
else
    log "ERROR: could not update the descriptions"
    restore
    exit 1
fi

# ---------------- Append the new rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Phase 6 noise tuning, added 2026-10-05 by tune-phase6-noise.sh. -->
<group name="pfsense,pfsense_custom,">

  <!-- filterlog TCP fields after the protocol name: length,src,dst,srcport,dstport,datalen,flags,...
       A new connection attempt has flags S (or SE, SEC). Anything else is a packet from a
       connection pfSense no longer tracks; Netgate documents these log entries as harmless. -->
  <rule id="100316" level="3">
    <if_sid>100311</if_sid>
    <match type="pcre2">,tcp,\d+,[\d.]+,[\d.]+,\d+,\d+,\d+,(?!S,|SE,|SEC,)[A-Z]+,</match>
    <description>pfSense: leftover packet from an already closed connection, office $(srcip) to server $(dstip) port $(dstport). Harmless. Logged only.</description>
  </rule>

</group>

<group name="windows,local,windows_desktop,">

  <rule id="100610" level="3">
    <if_sid>92213</if_sid>
    <field name="win.eventdata.image" type="pcre2">(?i)\\\\(?:powershell|powershell_ise|pwsh)\.exe$</field>
    <field name="win.eventdata.targetFilename" type="pcre2">(?i)\\\\__PSScriptPolicyTest_[a-z0-9]+\.[a-z0-9]+\.ps(?:1|m1)$</field>
    <description>Windows: PowerShell wrote its own policy test file to Temp (it does this every time it starts): $(win.eventdata.targetFilename). Logged only.</description>
    <options>no_full_log</options>
  </rule>

  <rule id="100611" level="3">
    <if_sid>92058</if_sid>
    <field name="win.eventdata.commandLine" type="pcre2">(?i)sdbinst\.exe"?\s+-m\s+-bg\s*$</field>
    <field name="win.eventdata.user" type="pcre2">(?i)\\\\SYSTEM$</field>
    <description>Windows: hourly compatibility database merge run by Windows itself (sdbinst.exe -m -bg as SYSTEM). Logged only.</description>
    <options>no_full_log</options>
  </rule>

</group>
EOF_RULES
then
    log "OK: rules 100316, 100610, and 100611 appended"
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

# ---------------- Test the firewall rules (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."
run_test 100311 "office device opens a new connection to a server (push)" "$F,6,tcp,52,10.10.65.50,10.10.50.201,51515,3306,0,S,1234567,,64240,,mss;nop;wscale"
text_test "push names the device, server, and port" "$F,6,tcp,52,10.10.65.50,10.10.50.201,51515,3306,0,S,1234567,,64240,,mss;nop;wscale" "OFFICE device 10.10.65.50 was blocked opening a connection to SERVER 10.10.50.201 port 3306"
run_test 100316 "the real 2:20 AM line: a device closing a media server connection (no push)" "Oct  5 02:20:04 filterlog[57218]: 1,6,,1000000103,igb2.65,match,block,in,4,0x0,,64,25128,0,DF,6,tcp,52,10.10.65.139,10.10.50.100,36290,9999,0,FA,2845372524,2176391046,1641,,nop;nop;TS"
run_test 100316 "leftover ACK packet (no push)" "$F,6,tcp,40,10.10.65.11,10.10.50.202,51516,1514,0,A,,7654321,1026,,"
run_test 100316 "leftover reset packet (no push)" "$F,6,tcp,40,10.10.65.11,10.10.50.100,51517,22,0,R,1234567,,0,,"
run_test 100316 "leftover data packet (no push)" "$F,6,tcp,92,10.10.65.11,10.10.50.202,51516,1514,52,PA,1234567,7654321,1026,,"
run_test 100311 "office device sends UDP to a server (push)" "$F,17,udp,60,10.10.65.50,10.10.50.201,40000,161,40"
run_test 100313 "camera reaches for the internet (push)" "Oct  5 02:20:06 filterlog[55555]: 4,,,1000000103,igb2.70,match,block,in,4,0x0,,64,12345,0,DF,6,tcp,60,10.10.70.21,203.0.113.9,40000,443,0,S,1234567,,64240,,mss"
text_test "camera push names the destination" "Oct  5 02:20:06 filterlog[55555]: 4,,,1000000103,igb2.70,match,block,in,4,0x0,,64,12345,0,DF,6,tcp,60,10.10.70.21,203.0.113.9,40000,443,0,S,1234567,,64240,,mss" "CAMERA 10.10.70.21 (VLAN 70) tried to reach the INTERNET at 203.0.113.9 port 443"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 9 tests passed"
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

log "DONE: tuning is live. PowerShell start-up and the hourly Windows task no longer push; firewall pushes name the device, server, and port."
exit 0

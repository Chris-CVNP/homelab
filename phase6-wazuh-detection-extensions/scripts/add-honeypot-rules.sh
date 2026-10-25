#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-honeypot-rules.sh
# Author:   SteelByte
# Date:     2026-10-05
# Purpose:  Phase 6 extension 6O, manager side. Rules for the OpenCanary
#           honeypot (node name "opencanary-1"), whose JSON log is read
#           by the Wazuh agent on the Proxmox host.
#             100700 level 0   any honeypot log line (grouping only)
#             100701 level 3   honeypot service messages (start-up)
#             100702 level 12  someone tried to LOG IN to the honeypot
#                              (FTP, web, SSH, Telnet, MySQL, VNC, RDP)
#             100703 level 12  anything else touched the honeypot
#           Nothing legitimate ever talks to the honeypot, so every touch
#           is urgent. Each rule pushes at most once a minute so a
#           password-guessing run does not flood the phone; the full
#           detail of every attempt stays in the honeypot's own log.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-honeypot-rules.sh
# Notes:    Backs up local_rules.xml, appends, validates with
#           wazuh-analysisd -t, tests with wazuh-logtest against real
#           OpenCanary X.Y.Z log lines, restarts the manager. Restores
#           the backup if any step fails. The rules stay idle until the
#           honeypot exists.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
RULES_BACKUP="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/add-honeypot-rules.log"
A='"local_time": "2026-10-05 13:52:10.876665", "local_time_adjusted": "2026-10-05 08:52:10.876708"'
Z='"node_id": "opencanary-1", "src_host": "10.10.50.100", "src_port": 47046, "utc_time": "2026-10-05 13:52:10.876702"}'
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

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: honeypot rules"

if [ -f "$RULES_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: rules file and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100700"' "$RULES_FILE"; then
    log "OK: the honeypot rules are already in place. Nothing to do."
    exit 0
fi

if grep -qE 'rule id="10070[0-9]"' "$RULES_FILE"; then
    log "ERROR: a rule ID from 100700 to 100709 already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100700 to 100709 are free"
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

<!-- OpenCanary honeypot rules, added 2026-10-05 by add-honeypot-rules.sh (Phase 6 extension 6O).
     Log type numbers are OpenCanary's own: 1001 service message, 2000 FTP login, 3001 web login,
     4002 SSH login, 6001 Telnet login, 8001 MySQL login, 12001 VNC, 14001 RDP. -->
<group name="honeypot,opencanary,local,">

  <rule id="100700" level="0">
    <decoded_as>json</decoded_as>
    <field name="node_id">^opencanary</field>
    <field name="logtype">^\d+$</field>
    <description>OpenCanary honeypot log line.</description>
  </rule>

  <rule id="100701" level="3">
    <if_sid>100700</if_sid>
    <field name="logtype">^1001$</field>
    <description>Honeypot service message: $(logdata.msg.logdata)</description>
  </rule>

  <rule id="100702" level="12" ignore="60">
    <if_sid>100700</if_sid>
    <field name="logtype" type="pcre2">^(?:2000|3001|4002|6001|8001|12001|14001)$</field>
    <description>HONEYPOT: LOGIN ATTEMPT from $(src_host) on port $(dst_port), user name tried: $(logdata.USERNAME). Nothing legitimate uses the honeypot. One push per minute.</description>
  </rule>

  <rule id="100703" level="12" ignore="60">
    <if_sid>100700</if_sid>
    <field name="logtype" type="pcre2">^(?!1001$)\d+$</field>
    <description>HONEYPOT TOUCHED: $(src_host) connected to port $(dst_port). Nothing legitimate uses the honeypot. One push per minute.</description>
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
run_test 100701 "honeypot starting up (no push)" '{"dst_host": "", "dst_port": -1, '"$A"', "logdata": {"msg": {"logdata": "Canary running!!!"}}, "logtype": 1001, "node_id": "opencanary-1", "src_host": "", "src_port": -1, "utc_time": "2026-10-05 13:51:36.105348"}'
run_test 100702 "SSH login attempt" '{"dst_host": "192.0.2.240", "dst_port": 22, '"$A"', "logdata": {"LOCALVERSION": "SSH-2.0-OpenSSH_5.1p1 Debian-4", "PASSWORD": "SshPass123", "REMOTEVERSION": "SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.19", "USERNAME": "root"}, "logtype": 4002, '"$Z"
text_test "push names the source, port, and user" '{"dst_host": "192.0.2.240", "dst_port": 22, '"$A"', "logdata": {"LOCALVERSION": "SSH-2.0-OpenSSH_5.1p1 Debian-4", "PASSWORD": "SshPass123", "REMOTEVERSION": "SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.19", "USERNAME": "root"}, "logtype": 4002, '"$Z" "LOGIN ATTEMPT from 10.10.50.100 on port 22, user name tried: root"
run_test 100702 "web login attempt" '{"dst_host": "192.0.2.240", "dst_port": 80, '"$A"', "logdata": {"HOSTNAME": "192.0.2.240", "PASSWORD": "WebPass123", "PATH": "/index.html", "SKIN": "nasLogin", "USERAGENT": "Mozilla/5.0 test", "USERNAME": "webadmin"}, "logtype": 3001, '"$Z"
run_test 100702 "FTP login attempt" '{"dst_host": "192.0.2.240", "dst_port": 21, '"$A"', "logdata": {"PASSWORD": "FtpPass123", "USERNAME": "ftpuser"}, "logtype": 2000, '"$Z"
run_test 100702 "Telnet login attempt" '{"dst_host": "192.0.2.240", "dst_port": 23, '"$A"', "logdata": {"PASSWORD": "TelPass123", "USERNAME": "teluser"}, "logtype": 6001, '"$Z"
run_test 100702 "MySQL login attempt" '{"dst_host": "192.0.2.240", "dst_port": 3306, '"$A"', "logdata": {"PASSWORD": "c097de849e99982f7b74abd78c16074185752a93", "USERNAME": "dbuser"}, "logtype": 8001, '"$Z"
run_test 100702 "VNC attempt" '{"dst_host": "192.0.2.240", "dst_port": 5900, '"$A"', "logdata": {"VNC Client Response": "11111111111111111111111111111111", "VNC Password": "<Password was not in the common list>", "VNC Server Challenge": "2a029b9049ade3fb4b914256bd35c45d"}, "logtype": 12001, '"$Z"
run_test 100702 "Remote Desktop attempt" '{"dst_host": "192.0.2.240", "dst_port": 3389, '"$A"', "logdata": {"USERNAME": "rdpuser"}, "logtype": 14001, '"$Z"
run_test 100703 "bare SSH connection (a scan)" '{"dst_host": "192.0.2.240", "dst_port": 22, '"$A"', "logdata": {"SESSION": "0"}, "logtype": 4000, '"$Z"
run_test 100703 "web page fetched" '{"dst_host": "192.0.2.240", "dst_port": 80, '"$A"', "logdata": {"HOSTNAME": "192.0.2.240", "PATH": "/index.html", "SKIN": "nasLogin", "USERAGENT": "Mozilla/5.0 test"}, "logtype": 3000, '"$Z"
run_test 100703 "Redis command" '{"dst_host": "192.0.2.240", "dst_port": 6379, '"$A"', "logdata": {"ARGS": "", "CMD": "PING"}, "logtype": 17001, '"$Z"
run_test 100703 "bare Telnet connection" '{"dst_host": "192.0.2.240", "dst_port": 23, '"$A"', "logdata": {}, "logtype": 6002, '"$Z"
run_test 100703 "bare MySQL connection" '{"dst_host": "192.0.2.240", "dst_port": 3306, '"$A"', "logdata": {}, "logtype": 9003, '"$Z"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 14 rule tests passed"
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

log "DONE: honeypot rules 100700 to 100703 are live and wait for the honeypot."
exit 0

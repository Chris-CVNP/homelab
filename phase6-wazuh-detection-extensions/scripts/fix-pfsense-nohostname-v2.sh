#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   fix-pfsense-nohostname-v2.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6G. pfSense forwards syslog lines without a
#           hostname ("Oct  4 20:42:25 filterlog[123]: ..."). Wazuh then
#           cannot read the program name, so its stock pfSense decoder
#           never matches and firewall lines are not decoded. This adds a
#           decoder for that format and re-points the rules at it.
#           1. Decoder pf-nohost in local_decoder.xml (same fields as the
#              stock pf decoder).
#           2. Rules 100306 and 100307: firewall event and block for that
#              decoder, inserted ahead of rule 100310 because Wazuh only
#              accepts a parent rule that is defined earlier in the file.
#              Rules 100310, 100312, 100314 then hang off both the stock
#              block rule (87701) and 100307.
#           3. Package rules 100330 and 100331 match the line text.
#           4. Rules 100341 to 100344: SSH logins on pfSense.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash fix-pfsense-nohostname-v2.sh
# Notes:    Backs up local_rules.xml and local_decoder.xml, validates with
#           wazuh-analysisd -t, tests with wazuh-logtest (including live
#           firewall lines captured from the wire), then restarts the
#           manager. Restores both files if any required step fails.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
DEC_FILE="/var/ossec/etc/decoders/local_decoder.xml"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BACKUP="/root/local_rules.xml.bak-$STAMP"
DEC_BACKUP="/root/local_decoder.xml.bak-$STAMP"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/fix-pfsense-nohostname.log"
H="Oct  4 20:42:25"
REQUIRED_FAILED=0
INFO_FAILED=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    if cp -p "$RULES_BACKUP" "$RULES_FILE" && cp -p "$DEC_BACKUP" "$DEC_FILE"; then
        log "OK: restored the rules and decoder files from the backups"
    else
        log "ERROR: restore failed. Backups are $RULES_BACKUP and $DEC_BACKUP"
    fi
}

# run_test KIND EXPECTED_ID LABEL LINE
run_test() {
    local got
    got=$(printf '%s\n' "$4" | "$LOGTEST" 2>&1 | grep -o "id: '[0-9]*'" | tail -1 | grep -o '[0-9]*')
    if [ "$got" = "$2" ]; then
        log "PASS ($1): $3 -> rule $got"
    elif [ "$1" = "required" ]; then
        log "FAIL (required): $3 -> expected rule $2, got '${got:-no rule}'"
        log "  decoded as: $(printf '%s\n' "$4" | "$LOGTEST" 2>&1 | grep -E "^[[:space:]]*(name|action|protocol|srcip|dstip):" | tr -s '[:space:]' ' ')"
        REQUIRED_FAILED=$((REQUIRED_FAILED + 1))
    else
        log "CHECK (info): $3 -> expected rule $2, got '${got:-no rule}'"
        INFO_FAILED=$((INFO_FAILED + 1))
    fi
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: pfSense no-hostname decoder and rule fix"

if [ -f "$RULES_FILE" ] && [ -f "$DEC_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: rules file, decoder file, and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100306"' "$RULES_FILE" && grep -q 'decoder name="pf-nohost"' "$DEC_FILE"; then
    log "OK: the fix is already in place. Nothing to do."
    exit 0
fi

if ! grep -q 'rule id="100310"' "$RULES_FILE"; then
    log "ERROR: the pfSense rules (100300 range) are not in $RULES_FILE. Nothing was changed."
    exit 1
fi

if grep -qE 'rule id="(100306|100307|10034[1-4])"' "$RULES_FILE" || grep -q 'pf-nohost' "$DEC_FILE"; then
    log "ERROR: part of this fix already exists. Nothing was changed."
    exit 1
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

<!-- pfSense firewall lines forwarded without a hostname, added 2026-10-04 by
     fix-pfsense-nohostname.sh (Phase 6 extension 6G).
     Wire format: Oct  4 20:42:25 filterlog[12345]: 4,,,1000000103,igb0,match,block,in,4,...
     Field regexes are the stock pf-fields ones from 0455-pfsense_decoders.xml. -->
<decoder name="pf-nohost">
  <prematch>^filterlog[\d+]: </prematch>
</decoder>

<decoder name="pf-nohost-fields">
  <parent>pf-nohost</parent>
  <regex offset="after_parent">^\S*,\S*,\S*,(\S*),\S*,\S*,(\S*),</regex>
  <order>id,action</order>
</decoder>

<decoder name="pf-nohost-fields">
  <parent>pf-nohost</parent>
  <regex offset="after_regex">\S*,\S*,\S*,\S*,\S*,\S*,\S*,\S*,\S*,(\S*),\S*,(\S*),(\S*),</regex>
  <order>protocol,srcip,dstip</order>
</decoder>

<decoder name="pf-nohost-fields">
  <parent>pf-nohost</parent>
  <regex offset="after_regex">(\d*),(\d*),\S*</regex>
  <order>srcport,dstport</order>
</decoder>
EOF_DEC
then
    log "OK: decoder pf-nohost appended to $DEC_FILE"
else
    log "ERROR: could not write to $DEC_FILE"
    restore
    exit 1
fi

# ---------------- Insert the base rules ahead of rule 100310 ----------------
SNIPPET=$(mktemp)
cat > "$SNIPPET" << 'EOF_BASE'
  <!-- Added 2026-10-04 by fix-pfsense-nohostname-v2.sh: firewall event and block for
       lines forwarded without a hostname (decoder pf-nohost). Defined here, ahead of
       the rules that use 100307 as a parent. -->
  <rule id="100306" level="0">
    <decoded_as>pf-nohost</decoded_as>
    <description>pfSense firewall event (line forwarded without a hostname).</description>
  </rule>

  <rule id="100307" level="5">
    <if_sid>100306</if_sid>
    <action>block</action>
    <options>no_log</options>
    <description>pfSense firewall drop event.</description>
    <group>firewall_block,</group>
  </rule>

EOF_BASE
NEWRULES=$(mktemp)
if awk -v f="$SNIPPET" '/<rule id="100310"/ && !done { while ((getline line < f) > 0) print line; done = 1 } { print }' "$RULES_FILE" > "$NEWRULES" \
    && cat "$NEWRULES" > "$RULES_FILE" \
    && [ "$(grep -n 'rule id="100306"' "$RULES_FILE" | cut -d: -f1)" -lt "$(grep -n 'rule id="100310"' "$RULES_FILE" | cut -d: -f1)" ]; then
    log "OK: rules 100306 and 100307 inserted ahead of rule 100310"
    rm -f "$SNIPPET" "$NEWRULES"
else
    log "ERROR: could not insert rules 100306 and 100307"
    rm -f "$SNIPPET" "$NEWRULES"
    restore
    exit 1
fi

# ---------------- Change the existing rules ----------------
if sed -i \
    -e '/<rule id="100310"/,/<\/rule>/ s#<if_sid>87701</if_sid>#<if_sid>87701,100307</if_sid>#' \
    -e '/<rule id="100312"/,/<\/rule>/ s#<if_sid>87701</if_sid>#<if_sid>87701,100307</if_sid>#' \
    -e '/<rule id="100314"/,/<\/rule>/ s#<if_sid>87701</if_sid>#<if_sid>87701,100307</if_sid>#' \
    -e '/<rule id="100330"/,/<\/rule>/ s#<program_name>^pkg-static</program_name>#<match>^pkg-static[</match>#' \
    -e '/<rule id="100331"/,/<\/rule>/ s#<match>^pfSense</match>#<match type="pcre2">^pkg-static\\[\\d+\\]: pfSense</match>#' \
    "$RULES_FILE" && [ "$(grep -c '<if_sid>87701,100307</if_sid>' "$RULES_FILE")" -eq 3 ] \
    && grep -q '<match>^pkg-static\[</match>' "$RULES_FILE" && grep -q 'pkg-static\\\[\\d+\\\]: pfSense' "$RULES_FILE"; then
    log "OK: rules 100310, 100312, 100314, 100330, and 100331 updated"
else
    log "ERROR: the existing rules did not change as expected"
    restore
    exit 1
fi

# ---------------- Append the new rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Added 2026-10-04 by fix-pfsense-nohostname.sh (Phase 6 extension 6G).
     pfSense forwards lines without a hostname, so program names are not
     available to rules. These match the decoder pf-nohost or the line text. -->
<group name="pfsense,pfsense_custom,">

  <!-- SSH logins on pfSense itself -->
  <rule id="100341" level="12">
    <match type="pcre2">^sshd\[\d+\]: Accepted \S+ for \S+ from </match>
    <description>pfSense SSH: login from an UNEXPECTED device. The source is not the desktop, the laptop, or a WireGuard admin peer. If this was not you, investigate now.</description>
    <group>authentication_success,</group>
  </rule>

  <rule id="100342" level="10">
    <if_sid>100341</if_sid>
    <match type="pcre2"> from (?:10\.10\.65\.1[01]|10\.10\.55\.[24]) port </match>
    <description>pfSense SSH: login from one of your own admin devices.</description>
    <group>authentication_success,</group>
  </rule>

  <rule id="100343" level="6">
    <match type="pcre2">^sshd\[\d+\]: (?:Failed \S+ for |Invalid user |Connection closed by authenticating user |Disconnected from authenticating user |Connection closed by invalid user |Disconnected from invalid user )</match>
    <description>pfSense SSH: failed login attempt.</description>
    <group>authentication_failed,</group>
  </rule>

  <rule id="100344" level="10" ignore="300">
    <if_sid>100343</if_sid>
    <description>pfSense SSH: FAILED login attempt on the firewall. One push per 5 minutes; every failure is in the Wazuh log.</description>
    <group>authentication_failed,</group>
  </rule>

</group>
EOF_RULES
then
    log "OK: rules 100341 to 100344 appended"
else
    log "ERROR: could not write to $RULES_FILE"
    restore
    exit 1
fi

# ---------------- Validate ----------------
if "$ANALYSISD" -t > /dev/null 2>&1; then
    log "OK: wazuh-analysisd -t accepted the decoders and rules"
else
    log "ERROR: wazuh-analysisd -t rejected the decoders or rules:"
    "$ANALYSISD" -t 2>&1 | tail -n 8 | tee -a "$LOG_FILE"
    restore
    exit 1
fi

# ---------------- Test (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."

# Required: firewall lines in the format pfSense really sends (no hostname).
run_test required 100311 "office to server block" \
    "$H filterlog[12345]: 5,,,1000102433,igb2.65,match,block,in,4,0x0,,128,24677,0,none,6,tcp,60,10.10.65.50,10.10.50.10,51000,8006,0,S,1,,64240,,mss"
run_test required 100313 "camera to internet block" \
    "$H filterlog[12345]: 5,,,1000102433,igb2.70,match,block,in,4,0x0,,128,24677,0,none,17,udp,186,10.10.70.20,192.0.2.50,17500,443,166"
run_test required 100315 "guest to internal block" \
    "$H filterlog[12345]: 5,,,1000102433,igb2.80,match,block,in,4,0x0,,128,24677,0,none,17,udp,186,10.10.80.20,10.10.50.201,17500,443,166"
run_test required 100307 "ordinary WAN block (logged only)" \
    "$H filterlog[12345]: 4,,,1000000103,igb0,match,block,in,4,0x0,,54,0,0,DF,6,tcp,44,192.0.2.77,192.0.2.1,44123,22,0,S,1,,1024,,"
run_test required 100303 "web UI login still matches" \
    "$H php-fpm[55331]: /index.php: Successful login for user 'admin' from: 10.10.65.11 (Local Database)"
run_test required 100330 "ordinary package event" \
    "$H pkg-static[74820]: json-c-0.18 deinstalled"
run_test required 100331 "pfSense package event" \
    "$H pkg-static[74820]: pfSense-pkg-WireGuard-0.2.1_3 installed"

# Informational: standard OpenSSH wording. This firewall has not produced these lines over the feed yet.
run_test info 100342 "SSH login from the desktop" \
    "$H sshd[65773]: Accepted publickey for admin from 10.10.65.11 port 50112 ssh2: ED25519 SHA256:abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG"
run_test info 100341 "SSH login from an unexpected address" \
    "$H sshd[65773]: Accepted publickey for admin from 10.10.65.110 port 50112 ssh2: ED25519 SHA256:abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG"
run_test info 100344 "SSH failed login" \
    "$H sshd[65773]: Connection closed by authenticating user admin 10.10.65.50 port 50200 [preauth]"

# Informational: real firewall lines captured from the wire right now.
LIVE=$(mktemp)
timeout 30 tcpdump -ni any -A -l udp port 514 2>/dev/null | grep --line-buffered -o '<[0-9]*>.*filterlog\[.*' | sed -u -E 's/^<[0-9]+>//' | head -n 3 > "$LIVE"
LIVE_COUNT=$(wc -l < "$LIVE")
if [ "$LIVE_COUNT" -eq 0 ]; then
    log "CHECK (info): no live firewall line arrived in 30 seconds, so the live test was skipped"
    INFO_FAILED=$((INFO_FAILED + 1))
else
    while IFS= read -r LINE; do
        OUT=$(printf '%s\n' "$LINE" | "$LOGTEST" 2>&1)
        NAME=$(echo "$OUT" | grep -E "^[[:space:]]*name: " | head -1 | tr -d '[:space:]')
        ACT=$(echo "$OUT" | grep -o "action: '[^']*'" | head -1)
        RID=$(echo "$OUT" | grep -o "id: '[0-9]*'" | tail -1)
        if echo "$NAME" | grep -q "pf-nohost" && [ -n "$ACT" ]; then
            log "PASS (info): live firewall line decoded -> $NAME $ACT rule $RID"
        else
            log "CHECK (info): live firewall line not decoded as expected -> ${NAME:-no decoder} ${ACT:-no action} ${RID:-no rule}"
            INFO_FAILED=$((INFO_FAILED + 1))
        fi
    done < "$LIVE"
fi
rm -f "$LIVE"

if [ "$REQUIRED_FAILED" -gt 0 ]; then
    log "ERROR: $REQUIRED_FAILED required test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all required tests passed ($INFO_FAILED informational check(s) to review)"
fi

# ---------------- Restart the manager ----------------
log "Restarting wazuh-manager."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "DONE: wazuh-manager restarted. pfSense firewall lines are now decoded. Informational checks to review: $INFO_FAILED"
    exit 0
else
    log "ERROR: wazuh-manager did not come back up. Restoring the backups and restarting."
    restore
    systemctl restart wazuh-manager
    exit 1
fi

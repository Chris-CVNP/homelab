#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-pfsense-dns-rules.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6H. Decode the DNS query lines pfSense
#           (Unbound, log-queries: yes) forwards to Wazuh, and alert on
#           the ones worth knowing about.
#           1. Decoder unbound-nohost in local_decoder.xml (client address,
#              name looked up, record type).
#           2. Rules 100323 to 100327:
#              100323 level 1   every resolver line (not stored)
#              100324 level 10  possible DNS tunneling (very long label)
#              100325 level 10  NULL record lookup (tunneling tools)
#              100326 level 10  a server looked up a tunnel, paste, or
#                               callback service
#              100327 level 5   a device looked up a DNS-over-HTTPS
#                               provider (logged only)
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-pfsense-dns-rules.sh
# Notes:    Backs up local_rules.xml and local_decoder.xml, appends to
#           both, validates with wazuh-analysisd -t, tests with
#           wazuh-logtest against real lines, then restarts the manager.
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
LOG_FILE="/var/log/add-pfsense-dns-rules.log"
PRE="Oct  4 21:45:13 unbound[22487]: [22487:5] info:"
LONG="a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0c1d2e3f4a5b6c7d8e9f0"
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

log "START: pfSense DNS query decoder and rules"

if [ -f "$RULES_FILE" ] && [ -f "$DEC_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ]; then
    log "OK: rules file, decoder file, and the Wazuh tools found"
else
    log "ERROR: a required file or tool is missing. Is this the Wazuh manager? Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100323"' "$RULES_FILE" && grep -q 'decoder name="unbound-nohost"' "$DEC_FILE"; then
    log "OK: the DNS decoder and rules are already in place. Nothing to do."
    exit 0
fi

if grep -qE 'rule id="10032[3-9]"' "$RULES_FILE" || grep -q 'unbound-nohost' "$DEC_FILE"; then
    log "ERROR: part of this change already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100323 to 100329 are free"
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

<!-- pfSense DNS resolver (Unbound) lines forwarded without a hostname, added
     2026-10-04 by add-pfsense-dns-rules.sh (Phase 6 extension 6H).
     Wire format: Oct  4 21:45:13 unbound[22487]: [22487:5] info: 10.10.65.11 example.com. A IN -->
<decoder name="unbound-nohost">
  <prematch>^unbound[\d+]: [\d+:\d+] info: </prematch>
</decoder>

<decoder name="unbound-nohost-query">
  <parent>unbound-nohost</parent>
  <regex offset="after_parent">^(\d+.\d+.\d+.\d+) (\S+) (\S+) IN$</regex>
  <order>srcip, dns_query, dns_type</order>
</decoder>
EOF_DEC
then
    log "OK: decoder unbound-nohost appended to $DEC_FILE"
else
    log "ERROR: could not write to $DEC_FILE"
    restore
    exit 1
fi

# ---------------- Append the rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- pfSense DNS query rules, added 2026-10-04 by add-pfsense-dns-rules.sh (Phase 6 extension 6H).
     Levels: 10 push, below 10 logged only. Ordinary lookups stop at rule 100323 and are not stored. -->
<group name="pfsense,dns,">

  <rule id="100323" level="1">
    <decoded_as>unbound-nohost</decoded_as>
    <description>pfSense DNS resolver log line.</description>
  </rule>

  <rule id="100324" level="10" ignore="1800">
    <if_sid>100323</if_sid>
    <match type="pcre2">info: [\d.]+ \S*[A-Za-z0-9_-]{52,}\.\S* \S+ IN$</match>
    <description>DNS: possible DNS TUNNELING. $(srcip) looked up a name with a very long random-looking part: $(dns_query) One push per 30 minutes.</description>
  </rule>

  <rule id="100325" level="10" ignore="1800">
    <if_sid>100323</if_sid>
    <match type="pcre2">info: [\d.]+ \S+ NULL IN$</match>
    <description>DNS: $(srcip) made a NULL record lookup, which normal software does not do and DNS tunneling tools do: $(dns_query) One push per 30 minutes.</description>
  </rule>

  <rule id="100326" level="10" ignore="1800">
    <if_sid>100323</if_sid>
    <srcip>10.10.50.0/24</srcip>
    <match type="pcre2">(?i)info: [\d.]+ (?:\S+\.)?(?:ngrok\.io|ngrok\.app|ngrok-free\.app|trycloudflare\.com|serveo\.net|loca\.lt|localtunnel\.me|portmap\.io|pastebin\.com|paste\.ee|transfer\.sh|webhook\.site|interact\.sh|oast\.fun|oast\.pro|burpcollaborator\.net)\. \S+ IN$</match>
    <description>DNS: a SERVER ($(srcip)) looked up a tunnel, paste, or callback service often used after a break-in: $(dns_query) One push per 30 minutes.</description>
  </rule>

  <rule id="100327" level="5" ignore="600">
    <if_sid>100323</if_sid>
    <match type="pcre2">(?i)info: [\d.]+ (?:dns\.google|cloudflare-dns\.com|\S+\.cloudflare-dns\.com|dns\.quad9\.net|doh\.opendns\.com|dns\.nextdns\.io|dns\.adguard-dns\.com)\. \S+ IN$</match>
    <description>DNS: $(srcip) looked up a DNS-over-HTTPS provider ($(dns_query)). Its later lookups may bypass pfSense. Logged only.</description>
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
field_test "client address decoded" "$PRE 10.10.65.11 phar.gu-web.net. A IN" "srcip: '10.10.65.11'"
field_test "name decoded" "$PRE 10.10.65.11 phar.gu-web.net. A IN" "dns_query: 'phar.gu-web.net.'"
field_test "record type decoded" "$PRE 10.10.65.11 phar.gu-web.net. A IN" "dns_type: 'A'"
run_test 100323 "ordinary lookup (no alert)" "$PRE 10.10.65.11 phar.gu-web.net. A IN"
run_test 100323 "ordinary server lookup (no alert)" "$PRE 10.10.50.102 self.events.data.microsoft.com. A IN"
run_test 100323 "resolver service line (no alert)" "Oct  4 21:44:43 unbound[22487]: [22487:0] info: start of service (unbound 1.25.2)."
run_test 100324 "very long label" "$PRE 10.10.65.11 $LONG.t.example.com. TXT IN"
run_test 100325 "NULL record lookup" "$PRE 10.10.65.11 x1.example.com. NULL IN"
run_test 100326 "server looks up a tunnel service" "$PRE 10.10.50.100 abc-def.trycloudflare.com. A IN"
run_test 100326 "server looks up a paste service" "$PRE 10.10.50.201 pastebin.com. AAAA IN"
run_test 100323 "office device looks up a paste service (no alert)" "$PRE 10.10.65.11 pastebin.com. A IN"
run_test 100323 "look-alike name is not matched (no alert)" "$PRE 10.10.50.100 notpastebin.com. A IN"
run_test 100327 "DNS-over-HTTPS provider" "$PRE 10.10.65.11 mozilla.cloudflare-dns.com. A IN"
run_test 100327 "DNS-over-HTTPS provider" "$PRE 10.10.65.10 dns.google. HTTPS IN"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 14 tests passed"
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

log "DONE: decoder unbound-nohost and rules 100323 to 100327 are live."
exit 0

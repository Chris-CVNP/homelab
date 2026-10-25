#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-threat-intel.sh
# Author:   SteelByte
# Date:     2026-10-05
# Purpose:  Phase 6 extension 6M, part 1: known-bad domain and address
#           lists in Wazuh, refreshed daily.
#           1. Installs /usr/local/sbin/update-threat-intel.sh, which
#              downloads two public lists and converts them to Wazuh
#              lists in /var/ossec/etc/lists/threat-intel/:
#                ti-domains  HaGeZi Threat Intelligence Feeds, mini
#                            (about 200,000 malicious domains)
#                ti-ips      IPsum level 3 (about 17,000 addresses seen
#                            on three or more blocklists)
#           2. Registers both lists in ossec.conf (inside the existing
#              ruleset block; a second ruleset block would switch off
#              Wazuh's own lists, found by testing).
#           3. Decoder additions so a lookup of a.b.evil.com is checked
#              against evil.com and b.evil.com as well.
#           4. Rules:
#                100550 level 10  a device looked up a listed domain
#                100551 level 10  ... a name under a listed domain
#                100552 level 10  ... (three-label parent)
#                100553 level 12  an internal device tried to reach a
#                                 listed address (seen when pfSense logs
#                                 the packet, which by default means
#                                 blocked traffic)
#                100554 level 3   the list files changing (daily refresh;
#                                 keeps rule 100405 from pushing for it)
#                100555 level 1   list age check result
#                100556 level 10  lists not refreshed for 3 days or more
#           5. A systemd timer that refreshes the lists every day and
#              restarts Wazuh only when a list actually changed.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-threat-intel.sh
# Notes:    Needs outbound HTTPS to raw.githubusercontent.com. Backs up
#           ossec.conf, local_rules.xml, and local_decoder.xml; validates
#           with wazuh-analysisd -t; tests with wazuh-logtest; restarts
#           the manager. Undoes everything if any step fails. Never
#           prints ossec.conf.
#

# ---------------- Variables ----------------
CONF_FILE="/var/ossec/etc/ossec.conf"
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
DEC_FILE="/var/ossec/etc/decoders/local_decoder.xml"
LIST_DIR="/var/ossec/etc/lists/threat-intel"
STAMP="$(date +%Y%m%d-%H%M%S)"
CONF_BACKUP="/root/ossec.conf.bak-$STAMP"
RULES_BACKUP="/root/local_rules.xml.bak-$STAMP"
DEC_BACKUP="/root/local_decoder.xml.bak-$STAMP"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
UPDATER="/usr/local/sbin/update-threat-intel.sh"
STATE_DIR="/var/lib/threat-intel"
UNIT_DIR="/etc/systemd/system"
LOG_FILE="/var/log/add-threat-intel.log"
ANCHOR="<list>etc/lists/audit-keys</list>"
MARKER="add-threat-intel.sh"
D="Oct  5 09:45:13 unbound[22487]: [22487:5] info:"
F="Oct  5 09:45:13 filterlog[57218]: 1,6,,1000000103,igb2.65,match,block,in,4,0x0,,64,25128,0,DF"
FAILED=0
BACKED_UP=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

undo() {
    log "ERROR: $1"
    if [ "$BACKED_UP" -eq 1 ]; then
        if cp -p "$CONF_BACKUP" "$CONF_FILE" && cp -p "$RULES_BACKUP" "$RULES_FILE" && cp -p "$DEC_BACKUP" "$DEC_FILE"; then
            log "OK: restored ossec.conf, local_rules.xml, and local_decoder.xml from the backups"
        else
            log "ERROR: restore failed. Backups are in /root with the stamp $STAMP"
        fi
    fi
    systemctl disable --now update-threat-intel.timer > /dev/null 2>&1
    rm -f "$UNIT_DIR/update-threat-intel.service" "$UNIT_DIR/update-threat-intel.timer" "$UPDATER"
    rm -rf "$LIST_DIR" "$STATE_DIR"
    systemctl daemon-reload > /dev/null 2>&1
    log "OK: removed the updater, its timer, and the lists"
    if [ "$2" = "restart" ]; then
        systemctl restart wazuh-manager
    fi
    exit 1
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

log "START: threat intelligence lists"

if [ -f "$CONF_FILE" ] && [ -f "$RULES_FILE" ] && [ -f "$DEC_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ] && command -v curl > /dev/null; then
    log "OK: Wazuh files, tools, and curl found"
else
    log "ERROR: a required file or tool is missing (curl included). Nothing was changed."
    exit 1
fi

if grep -q "$MARKER" "$CONF_FILE" && grep -q 'rule id="100550"' "$RULES_FILE" && [ -x "$UPDATER" ]; then
    log "OK: the threat intelligence lists are already in place. Nothing to do."
    exit 0
fi

if grep -qE 'rule id="10055[0-9]"' "$RULES_FILE" || grep -q "threat-intel" "$CONF_FILE" || grep -q "dns_parent2" "$DEC_FILE" || [ -e "$UPDATER" ] || [ -e "$LIST_DIR" ] || [ -e "$STATE_DIR" ]; then
    log "ERROR: part of this change already exists. Nothing was changed."
    exit 1
fi

if ! grep -q 'rule id="100323"' "$RULES_FILE" || ! grep -q 'rule id="100306"' "$RULES_FILE" || ! grep -q 'rule id="100405"' "$RULES_FILE" || ! grep -q 'decoder name="unbound-nohost"' "$DEC_FILE"; then
    log "ERROR: the DNS rules (100323), pfSense rules (100306), watcher rule (100405), or DNS decoder are missing. Nothing was changed."
    exit 1
fi

if [ "$(grep -cF "$ANCHOR" "$CONF_FILE")" -ne 1 ]; then
    log "ERROR: expected exactly one '$ANCHOR' line in ossec.conf to insert the lists after. Nothing was changed."
    exit 1
fi

if curl -fsS --max-time 30 -o /dev/null "https://raw.githubusercontent.com/stamparm/ipsum/master/levels/3.txt"; then
    log "OK: raw.githubusercontent.com is reachable"
else
    log "ERROR: cannot download from raw.githubusercontent.com. Nothing was changed."
    exit 1
fi

# ---------------- Install the updater ----------------
if cat > "$UPDATER" << 'EOF_UPDATER'
#!/bin/bash
#
# Script:   update-threat-intel.sh
# Author:   SteelByte
# Date:     2026-10-05
# Purpose:  Download the threat intelligence lists and convert them to
#           Wazuh lists. Run daily by update-threat-intel.timer.
# Usage:    update-threat-intel.sh               refresh; restart Wazuh if a list changed
#           update-threat-intel.sh --no-restart  refresh without restarting Wazuh
#           update-threat-intel.sh --age         print "age-days N" (days since the last good refresh)
# Notes:    A download that fails or looks too small is discarded and the
#           current lists are kept. A test entry is always included in
#           each list so the alerts can be tested safely:
#           wazuh-threat-test.invalid, sub.wazuh-threat-test3.invalid,
#           wazuh-threat-test.example.com (for a real lookup test; the
#           name does not exist, example.com is reserved for examples),
#           and 192.0.2.66 (a documentation address, never routed).
#

# ---------------- Variables ----------------
LIST_DIR="/var/ossec/etc/lists/threat-intel"
STATE_DIR="/var/lib/threat-intel"
LAST_OK="$STATE_DIR/last-success"
DOMAIN_URL="https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/tif.mini-onlydomains.txt"
IP_URL="https://raw.githubusercontent.com/stamparm/ipsum/master/levels/3.txt"
MIN_DOMAINS=20000
MIN_IPS=1000
TEST_DOMAIN="wazuh-threat-test.invalid"
TEST_DOMAIN_3="wazuh-threat-test3.invalid"
TEST_DOMAIN_LIVE="wazuh-threat-test.example.com"
TEST_IP="192.0.2.66"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOG_FILE="/var/log/update-threat-intel.log"
WORK="$(mktemp -d)"
RESTART=1

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

finish() {
    rm -rf "$WORK"
    exit "$1"
}

# ---------------- Main ----------------
if [ "$1" = "--age" ]; then
    rm -rf "$WORK"
    LAST="$(cat "$LAST_OK" 2> /dev/null)"
    if [[ "$LAST" =~ ^[0-9]+$ ]]; then
        echo "age-days $(( ($(date +%s) - LAST) / 86400 ))"
    else
        echo "age-days error"
    fi
    exit 0
fi

if [ "$1" = "--no-restart" ]; then
    RESTART=0
fi

mkdir -p "$LIST_DIR" "$STATE_DIR"

if curl -fsSL --retry 2 --max-time 180 -o "$WORK/domains.raw" "$DOMAIN_URL" && curl -fsSL --retry 2 --max-time 120 -o "$WORK/ips.raw" "$IP_URL"; then
    log "OK: both lists downloaded"
else
    log "ERROR: a download failed. The current lists were kept."
    finish 1
fi

{ grep -v '^#' "$WORK/domains.raw" | tr -d '\r' | tr 'A-Z' 'a-z' | grep -E '^[a-z0-9._-]+$' | sed 's/$/.:/'; echo "$TEST_DOMAIN.:"; echo "sub.$TEST_DOMAIN_3.:"; echo "$TEST_DOMAIN_LIVE.:"; } | sort -u > "$WORK/ti-domains"
{ grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' "$WORK/ips.raw" | grep -vE '^(0\.|10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' | sed 's/$/:/'; echo "$TEST_IP:"; } | sort -u > "$WORK/ti-ips"

NDOM="$(wc -l < "$WORK/ti-domains")"
NIPS="$(wc -l < "$WORK/ti-ips")"
if [ "$NDOM" -lt "$MIN_DOMAINS" ] || [ "$NIPS" -lt "$MIN_IPS" ]; then
    log "ERROR: a list looks too small ($NDOM domains, $NIPS addresses). The current lists were kept."
    finish 1
fi

if cmp -s "$WORK/ti-domains" "$LIST_DIR/ti-domains" && cmp -s "$WORK/ti-ips" "$LIST_DIR/ti-ips"; then
    date +%s > "$LAST_OK"
    log "OK: no change ($NDOM domains, $NIPS addresses)"
    finish 0
fi

for NAME in ti-domains ti-ips; do
    if [ -f "$LIST_DIR/$NAME" ]; then
        cp -p "$LIST_DIR/$NAME" "$LIST_DIR/$NAME.prev"
    fi
    cat "$WORK/$NAME" > "$LIST_DIR/$NAME"
done
chown -R wazuh:wazuh "$LIST_DIR"
chmod 750 "$LIST_DIR"
chmod 660 "$LIST_DIR"/ti-*
log "OK: lists installed ($NDOM domains, $NIPS addresses)"

if [ "$RESTART" -eq 1 ]; then
    if "$ANALYSISD" -t > /dev/null 2>&1; then
        systemctl restart wazuh-manager
        if systemctl is-active --quiet wazuh-manager; then
            log "OK: wazuh-manager restarted with the new lists"
        else
            log "ERROR: wazuh-manager did not come back up after the list refresh. Putting the previous lists back and restarting again."
            for NAME in ti-domains ti-ips; do
                if [ -f "$LIST_DIR/$NAME.prev" ]; then
                    cat "$LIST_DIR/$NAME.prev" > "$LIST_DIR/$NAME"
                fi
            done
            systemctl restart wazuh-manager
            finish 1
        fi
    else
        log "ERROR: wazuh-analysisd -t rejected the configuration. Putting the previous lists back."
        for NAME in ti-domains ti-ips; do
            if [ -f "$LIST_DIR/$NAME.prev" ]; then
                cat "$LIST_DIR/$NAME.prev" > "$LIST_DIR/$NAME"
            fi
        done
        finish 1
    fi
fi

date +%s > "$LAST_OK"
finish 0
EOF_UPDATER
then
    chmod 750 "$UPDATER"
    log "OK: updater installed at $UPDATER"
else
    undo "could not write $UPDATER"
fi

log "Downloading and converting the lists. This takes up to a minute."
if "$UPDATER" --no-restart > /dev/null 2>&1 && [ -s "$LIST_DIR/ti-domains" ] && [ -s "$LIST_DIR/ti-ips" ]; then
    log "OK: lists built: $(wc -l < "$LIST_DIR/ti-domains") domains, $(wc -l < "$LIST_DIR/ti-ips") addresses"
else
    undo "the first list download failed. See /var/log/update-threat-intel.log"
fi

# ---------------- Back up the three Wazuh files ----------------
if cp -p "$CONF_FILE" "$CONF_BACKUP" && cp -p "$RULES_FILE" "$RULES_BACKUP" && cp -p "$DEC_FILE" "$DEC_BACKUP"; then
    BACKED_UP=1
    log "OK: backed up ossec.conf, local_rules.xml, and local_decoder.xml to /root (stamp $STAMP)"
else
    undo "could not back up the Wazuh files"
fi

# ---------------- Register the lists inside the existing ruleset block ----------------
if sed -i "s#^\( *\)$ANCHOR#&\n\1<list>etc/lists/threat-intel/ti-domains</list>\n\1<list>etc/lists/threat-intel/ti-ips</list>#" "$CONF_FILE" \
    && [ "$(grep -c '<list>etc/lists/threat-intel/' "$CONF_FILE")" -eq 2 ]; then
    log "OK: both lists registered in ossec.conf"
else
    undo "could not register the lists in ossec.conf"
fi

if cat >> "$CONF_FILE" << 'EOF_CONF'

<!-- Added 2026-10-05 by add-threat-intel.sh (Phase 6 extension 6M).
     Reports how many days ago the threat intelligence lists were last refreshed. -->
<ossec_config>
  <localfile>
    <log_format>command</log_format>
    <command>/usr/local/sbin/update-threat-intel.sh --age</command>
    <alias>threat-intel-age</alias>
    <frequency>3600</frequency>
  </localfile>
</ossec_config>
EOF_CONF
then
    log "OK: list age check appended to ossec.conf"
else
    undo "could not write to ossec.conf"
fi

# ---------------- Append the decoders ----------------
if cat >> "$DEC_FILE" << 'EOF_DEC'

<!-- Added 2026-10-05 by add-threat-intel.sh (Phase 6 extension 6M). Sibling decoders of
     unbound-nohost-query: the last two and last three labels of the name looked up, so
     a.b.evil.com. is also checked as evil.com. and b.evil.com. -->
<decoder name="unbound-nohost-query">
  <parent>unbound-nohost</parent>
  <regex type="pcre2" offset="after_parent">(?:\s|\.)((?:[^.\s]+\.){2}) \S+ IN$</regex>
  <order>dns_parent2</order>
</decoder>

<decoder name="unbound-nohost-query">
  <parent>unbound-nohost</parent>
  <regex type="pcre2" offset="after_parent">(?:\s|\.)((?:[^.\s]+\.){3}) \S+ IN$</regex>
  <order>dns_parent3</order>
</decoder>
EOF_DEC
then
    log "OK: decoders appended"
else
    undo "could not write to $DEC_FILE"
fi

# ---------------- Append the rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Threat intelligence rules, added 2026-10-05 by add-threat-intel.sh (Phase 6 extension 6M).
     Levels: 12 urgent, 10 push, below 10 logged only. -->
<group name="pfsense,dns,threat_intel,">

  <rule id="100550" level="10" ignore="600">
    <if_sid>100323</if_sid>
    <list field="dns_query" lookup="match_key">etc/lists/threat-intel/ti-domains</list>
    <description>DNS: $(srcip) looked up a KNOWN MALICIOUS domain: $(dns_query) One push per 10 minutes.</description>
  </rule>

  <rule id="100551" level="10" ignore="600">
    <if_sid>100323</if_sid>
    <list field="dns_parent2" lookup="match_key">etc/lists/threat-intel/ti-domains</list>
    <description>DNS: $(srcip) looked up a name under a KNOWN MALICIOUS domain: $(dns_query) One push per 10 minutes.</description>
  </rule>

  <rule id="100552" level="10" ignore="600">
    <if_sid>100323</if_sid>
    <list field="dns_parent3" lookup="match_key">etc/lists/threat-intel/ti-domains</list>
    <description>DNS: $(srcip) looked up a name under a KNOWN MALICIOUS domain: $(dns_query) One push per 10 minutes.</description>
  </rule>

</group>

<group name="pfsense,threat_intel,">

  <rule id="100553" level="12" ignore="600">
    <if_sid>100306</if_sid>
    <srcip>10.0.0.0/8</srcip>
    <list field="dstip" lookup="match_key">etc/lists/threat-intel/ti-ips</list>
    <description>pfSense: internal device $(srcip) tried to reach a KNOWN BAD address: $(dstip) port $(dstport). One push per 10 minutes.</description>
  </rule>

</group>

<group name="local,syscheck,monitoring_health,">

  <rule id="100554" level="3">
    <if_sid>100405</if_sid>
    <field name="file">^/var/ossec/etc/lists/threat-intel/</field>
    <description>Wazuh: threat intelligence list refreshed: $(file). Logged only.</description>
  </rule>

</group>

<group name="ossec,monitoring_health,threat_intel,">

  <rule id="100555" level="1">
    <if_sid>530</if_sid>
    <match>^ossec: output: 'threat-intel-age':</match>
    <description>Threat intelligence list age check result.</description>
  </rule>

  <rule id="100556" level="10" ignore="86400">
    <if_sid>100555</if_sid>
    <match type="pcre2">: age-days (?:[3-9]|\d{2,}|error)$</match>
    <description>Wazuh: the THREAT INTELLIGENCE lists have NOT been refreshed for 3 days or more. Check /var/log/update-threat-intel.log. One push per day.</description>
  </rule>

</group>
EOF_RULES
then
    log "OK: rules appended"
else
    undo "could not write to $RULES_FILE"
fi

# ---------------- Daily timer ----------------
cat > "$UNIT_DIR/update-threat-intel.service" << 'EOF_UNIT'
[Unit]
Description=Refresh the Wazuh threat intelligence lists
After=network-online.target wazuh-manager.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/update-threat-intel.sh
EOF_UNIT
cat > "$UNIT_DIR/update-threat-intel.timer" << 'EOF_UNIT'
[Unit]
Description=Daily refresh of the Wazuh threat intelligence lists

[Timer]
OnCalendar=*-*-* 04:20:00 America/Chicago
RandomizedDelaySec=900
Persistent=true

[Install]
WantedBy=timers.target
EOF_UNIT
if [ -s "$UNIT_DIR/update-threat-intel.service" ] && [ -s "$UNIT_DIR/update-threat-intel.timer" ]; then
    log "OK: timer units written"
else
    undo "could not write the timer units"
fi

# ---------------- Validate ----------------
chown -R wazuh:wazuh "$LIST_DIR"
if "$ANALYSISD" -t > /dev/null 2>&1; then
    log "OK: wazuh-analysisd -t accepted the configuration, decoders, rules, and lists"
else
    undo "wazuh-analysisd -t rejected the change"
fi

# ---------------- Restart so the lists are loaded, then test ----------------
log "Restarting wazuh-manager to load the lists. This can take several minutes."
systemctl restart wazuh-manager
sleep 10
if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and is active"
else
    undo "wazuh-manager did not come back up" restart
fi

# wazuh-logtest answers only once the restarted manager has finished loading its rules.
READY=0
for TRY in 1 2 3 4 5 6 7 8 9 10 11 12; do
    if printf '%s\n' "Oct  5 09:45:13 host sshd[4321]: Accepted password for root from 203.0.113.50 port 40022 ssh2" | "$LOGTEST" 2>&1 | grep -q "id: '"; then
        READY=1
        break
    fi
    sleep 5
done
if [ "$READY" -eq 1 ]; then
    log "OK: wazuh-logtest is answering"
else
    undo "wazuh-logtest did not answer within a minute of the restart" restart
fi

log "Testing with wazuh-logtest. Each test takes a few seconds."
run_test 100550 "lookup of the test domain" "$D 10.10.65.11 wazuh-threat-test.invalid. A IN"
run_test 100551 "lookup of a name under the test domain" "$D 10.10.65.11 login.wazuh-threat-test.invalid. A IN"
run_test 100551 "lookup two levels under the test domain" "$D 10.10.65.11 a.b.wazuh-threat-test.invalid. AAAA IN"
run_test 100552 "lookup under a listed three-part name" "$D 10.10.65.11 x.sub.wazuh-threat-test3.invalid. A IN"
run_test 100323 "sibling of a listed three-part name (no push)" "$D 10.10.65.11 other.wazuh-threat-test3.invalid. A IN"
run_test 100550 "lookup of the live-test name" "$D 10.10.65.11 wazuh-threat-test.example.com. A IN"
run_test 100323 "the real example.com is not flagged (no push)" "$D 10.10.65.11 www.example.com. A IN"
run_test 100323 "ordinary lookup (no push)" "$D 10.10.65.11 www.google.com. A IN"
run_test 100323 "look-alike of the test domain (no push)" "$D 10.10.65.11 notwazuh-threat-test.invalid.example.org. A IN"
run_test 100326 "server tunnel-service rule from 6H still works" "$D 10.10.50.100 abc.trycloudflare.com. A IN"
run_test 100553 "internal device to the test bad address" "$F,6,tcp,60,10.10.70.21,192.0.2.66,40000,443,0,S,1234567,,64240,,mss"
run_test 100307 "the bad address knocking from outside (no push)" "$F,6,tcp,60,192.0.2.66,10.10.50.100,40000,443,0,S,1234567,,64240,,mss"
run_test 100316 "the 2:20 AM leftover packet still logged only" "Oct  5 02:20:04 filterlog[57218]: 1,6,,1000000103,igb2.65,match,block,in,4,0x0,,64,25128,0,DF,6,tcp,52,10.10.65.139,10.10.50.100,36290,9999,0,FA,2845372524,2176391046,1641,,nop;nop;TS"
run_test 100555 "lists refreshed today (no push)" "ossec: output: 'threat-intel-age': age-days 0"
run_test 100555 "lists two days old (no push)" "ossec: output: 'threat-intel-age': age-days 2"
run_test 100556 "lists three days old" "ossec: output: 'threat-intel-age': age-days 3"
run_test 100556 "lists twelve days old" "ossec: output: 'threat-intel-age': age-days 12"
run_test 100556 "age unreadable" "ossec: output: 'threat-intel-age': age-days error"
run_test 80792 "Wazuh's own audit list still loads" 'type=SYSCALL msg=audit(1759635000.123:4567): arch=c000003e syscall=59 success=yes exit=0 a0=55d0c8 a1=55d0d0 a2=55d0e8 a3=8 items=2 ppid=1200 pid=4455 auid=4294967295 uid=33 gid=33 euid=33 suid=33 fsuid=33 egid=33 sgid=33 fsgid=33 tty=(none) ses=4294967295 comm="php" exe="/usr/bin/php8.4" subj=unconfined key="audit-wazuh-c"'

if [ "$FAILED" -gt 0 ]; then
    undo "$FAILED test(s) failed. Everything was put back." restart
else
    log "OK: all 19 tests passed"
fi

# ---------------- Enable the timer ----------------
systemctl daemon-reload
if systemctl enable --now update-threat-intel.timer > /dev/null 2>&1; then
    log "OK: daily refresh timer enabled (4:20 AM Central, up to 15 minutes later at random)"
else
    log "WARNING: could not enable the timer. Run: systemctl enable --now update-threat-intel.timer"
fi

log "DONE: threat intelligence lists and rules 100550 to 100556 are live."
exit 0

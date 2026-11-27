#!/bin/bash
# ==========================================================
# Script:  push-dmz-outbound-part2-v1-vm202-20261127.sh
# Author:  SteelByte
# Date:    2026-11-27
# Host:    VM 202 (wazuh), run as root
# Purpose: DMZ outbound monitoring, part 2 (local_rules.xml only).
#            - 100319 (level 10, pushes): VM 200 started an outbound
#              connection on anything other than tcp 80, tcp 443 or
#              udp 123 (multicast and broadcast ignored). Child of 100318.
#            - 100329 (level 10, pushes): VM 200 looked up a domain that is
#              not on the approved list (baseline 2026-11-23 to 2026-11-27,
#              approved by SteelByte 2026-11-27). sentry.io and
#              emergingthreats.net are left off on purpose until traced.
#            - 100317 fix: ICMP replies and errors (anything but an echo
#              request) no longer push.
#          Backs up local_rules.xml, checks config, runs wazuh-logtest
#          (new rules, the 100317 fix, and earlier checks), then restarts the
#          manager. Any failure restores the file by content (owner and mode
#          kept). Prints no secrets.
# ==========================================================

OSSEC="/var/ossec"
RULES="$OSSEC/etc/rules/local_rules.xml"
TILIST="$OSSEC/etc/lists/threat-intel/ti-ips"
ANALYSISD="$OSSEC/bin/wazuh-analysisd"
LOGTEST="$OSSEC/bin/wazuh-logtest"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BAK="/root/local_rules.xml.bak-dmz-outbound-part2-$STAMP"
LOG_FILE="/root/push-dmz-outbound-part2-v1-$STAMP.log"
OUT_TRACKER="1791591237"
SELF_TRACKER="1791591081"
PRIV_TRACKER="1791591175"
RESTARTED="no"
OLD_RX='<regex type="pcre2" negate="yes">,tcp,\d+,[^,]+,[^,]+,\d+,\d+,\d+,[A-Z]*A</regex>'
NEW_RX='<regex type="pcre2" negate="yes">,tcp,\d+,[^,]+,[^,]+,\d+,\d+,\d+,[A-Z]*A|,icmp,\d+,[^,]+,[^,]+,(?!request,)</regex>'
PORT_RX=',(?:tcp,\d+,[0-9.]+,[0-9.]+,\d+,(?:80|443),|udp,\d+,[0-9.]+,[0-9.]+,\d+,123,|(?:tcp|udp|icmp|igmp),\d+,[0-9.]+,(?:(?:22[4-9]|23\d)\.\d+\.\d+\.\d+|255\.255\.255\.255),)'
DOM_RX='(?i)(?:^|\.)(?:ubuntu\.com|canonical\.com|launchpadcontent\.net|snapcraft\.io|snapcraftcontent\.com|fwupd\.org|crowdsec\.net|letsencrypt\.org|jellyfin\.org|themoviedb\.org|tmdb\.org|omdbapi\.com|imdbws\.com|wazuh\.com|packagecloud\.io|cloudsmith\.io|github\.com|githubusercontent\.com|d3fo0g5hm7lbuv\.cloudfront\.net|****|in-addr\.arpa|ip6\.arpa)\.?$'

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

wazuh_access_ok() {
    runuser -u wazuh -- test -r "$RULES"
}

restore_and_exit() {
    cat "$RULES_BAK" > "$RULES"
    if [ "$RESTARTED" = "yes" ]; then
        systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1
    fi
    log "ERROR: $1"
    log "local_rules.xml restored from $RULES_BAK. Nothing left changed."
    if wazuh_access_ok; then
        log "OK: after restore the wazuh user can read the rules ($(stat -c '%U:%G %a' "$RULES"))"
    else
        log "ERROR: after restore the wazuh user cannot read the rules. Fix permissions before restarting the manager."
    fi
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ "$(hostname)" != "wazuh" ]; then
    echo "ERROR: this is $(hostname), not wazuh (VM 202). Nothing was changed."
    exit 1
fi
for f in "$RULES" "$TILIST" "$ANALYSISD" "$LOGTEST"; do
    if [ ! -f "$f" ]; then
        log "ERROR: $f not found. Nothing was changed."
        exit 1
    fi
done
for r in 100319 100329; do
    if grep -q "<rule id=\"$r\"" "$RULES"; then
        log "ERROR: rule id $r already exists (script already run?). Nothing was changed."
        exit 1
    fi
done
for r in 100306 100307 100317 100318 100323 100553 100559; do
    if ! grep -q "<rule id=\"$r\"" "$RULES"; then
        log "ERROR: expected rule $r not found. Nothing was changed."
        exit 1
    fi
done
if ! wazuh_access_ok; then
    log "ERROR: the wazuh user cannot read $RULES ($(stat -c '%U:%G %a' "$RULES")). Nothing was changed."
    exit 1
fi
TIIP="$(grep -m1 -oE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' "$TILIST")"
if [ -z "$TIIP" ]; then
    log "ERROR: no IPv4 entry found in $TILIST for the logtest checks. Nothing was changed."
    exit 1
fi
if ! python3 -I -c '
import sys,re
x=open(sys.argv[1]).read()
m=re.search(r"<rule id=\"100317\".*?</rule>",x,re.S)
sys.exit(0 if m and m.group(0).count(sys.argv[2])==1 else 1)
' "$RULES" "$OLD_RX"; then
    log "ERROR: rule 100317 does not have its expected ACK exclusion line exactly once. Nothing was changed."
    exit 1
fi
if grep -q '^192\.0\.2\.10:' "$TILIST"; then
    log "ERROR: test address 192.0.2.10 is in the threat-intel list; the outbound check would be wrong. Nothing was changed."
    exit 1
fi
log "OK: pre-checks passed. Threat-intel test IP: $TIIP"

# ---------------- Backup ----------------
if cp -p "$RULES" "$RULES_BAK"; then
    log "OK: backup saved: $RULES_BAK"
else
    log "ERROR: backup failed. Nothing was changed."
    exit 1
fi

# ---------------- Rule edit ----------------
if python3 -I -c '
import sys
p,old,new,prx,drx=sys.argv[1:6]
x=open(p).read()
import re
m=re.search(r"<rule id=\"100317\".*?</rule>",x,re.S)
if not m or m.group(0).count(old)!=1: sys.exit(1)
x=x[:m.start()]+m.group(0).replace(old,new)+x[m.end():]
add="""
<!-- DMZ outbound monitoring part 2, added 2026-11-27 by push-dmz-outbound-part2-v1-vm202-20261127.sh -->
<group name="local,pfsense_custom,dmz_egress,">
  <rule id="100319" level="10">
    <if_sid>100318</if_sid>
    <srcip>10.10.150.100</srcip>
    <regex type="pcre2" negate="yes">"""+prx+"""</regex>
    <description>DMZ: VM 200 ($(srcip)) started an outbound connection on an UNUSUAL port: $(dstip) port $(dstport) ($(protocol)). Its normal traffic is only tcp 80, tcp 443 and udp 123.</description>
  </rule>

  <rule id="100329" level="10">
    <if_sid>100323</if_sid>
    <srcip>10.10.150.100</srcip>
    <field name="dns_query" type="pcre2" negate="yes">"""+drx+"""</field>
    <description>DNS: VM 200 ($(srcip)) looked up a domain that is NOT on its approved list: $(dns_query)</description>
  </rule>
</group>
"""
x=x.rstrip("\n")+"\n"+add
open(p,"w").write(x)
' "$RULES" "$OLD_RX" "$NEW_RX" "$PORT_RX" "$DOM_RX"; then
    log "OK: 100317 ICMP fix applied, rules 100319 and 100329 added"
else
    restore_and_exit "could not edit local_rules.xml (100317 line not found exactly once)."
fi
if "$ANALYSISD" -t >>"$LOG_FILE" 2>&1; then
    log "OK: manager configuration test passed"
else
    restore_and_exit "manager configuration test failed (details in $LOG_FILE)."
fi
if wazuh_access_ok; then
    log "OK: wazuh user can read the edited rules ($(stat -c '%U:%G %a' "$RULES"))"
else
    restore_and_exit "the wazuh user cannot read the edited rules."
fi

# ---------------- Logtest checks ----------------
P="Nov 27 10:00:00 filterlog[53639]: 1,6,,"
T4=",igb2.150,match"
U="Nov 27 10:00:00 unbound[22487]: [22487:5] info:"
FAILS=0
while IFS='|' read -r NAME EXPECT LINE; do
    OUT="$(printf '%s\n' "$LINE" | timeout 60 "$LOGTEST" 2>&1)"
    if echo "$OUT" | grep -q "id: '$EXPECT'"; then
        log "OK: logtest $NAME matched rule $EXPECT"
    else
        GOT="$(echo "$OUT" | sed -n '/Phase 3/,$p' | grep -oE "id: '[0-9]+'" | head -1)"
        log "FAIL: logtest $NAME expected rule $EXPECT, got ${GOT:-no rule}. Raw logtest output follows:"
        echo "$OUT" >> "$LOG_FILE"
        FAILS=$((FAILS + 1))
    fi
done <<CHECKS
100319: tcp 4444 to the internet|100319|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,64,0,0,DF,6,tcp,60,10.10.150.100,192.0.2.10,40000,4444,0,S,1,,64240,,mss
100319: udp 53 straight to the internet|100319|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,64,0,0,DF,17,udp,60,10.10.150.100,192.0.2.10,40001,53,40
100319: tcp 443 (normal, no push)|100318|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,64,0,0,DF,6,tcp,60,10.10.150.100,192.0.2.10,40002,443,0,S,1,,64240,,mss
100319: tcp 80 (normal, no push)|100318|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,64,0,0,DF,6,tcp,60,10.10.150.100,192.0.2.10,40003,80,0,S,1,,64240,,mss
100319: udp 123 (normal, no push)|100318|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,64,0,0,DF,17,udp,76,10.10.150.100,192.0.2.10,40004,123,56
100319: mDNS multicast (no push)|100318|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,1,0,0,DF,17,udp,76,10.10.150.100,224.0.0.251,5353,5353,56
100319: broadcast (no push)|100318|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,64,0,0,DF,17,udp,76,10.10.150.100,255.255.255.255,40005,65001,56
100317 fix: real 03:43 ICMP port unreachable (no push)|100307|Nov 27 03:43:31 filterlog[53639]: 1,210,,${SELF_TRACKER}${T4},block,in,4,0xd0,,64,5994,0,none,1,icmp,356,10.10.150.100,10.10.150.1,unreachport,10.10.150.100,UDP,68336
100317 fix: ping to internal network still pushes|100317|${P}${PRIV_TRACKER}${T4},block,in,4,0x0,,64,0,0,DF,1,icmp,84,10.10.150.100,10.10.50.10,request,1234,1
100317: SYN to internal network|100317|${P}${PRIV_TRACKER}${T4},block,in,4,0x0,,64,0,0,DF,6,tcp,60,10.10.150.100,10.10.50.10,40006,22,0,S,1,,64240,,mss
100317: reply FA to internal (no push)|100307|${P}${PRIV_TRACKER}${T4},block,in,4,0x0,,64,0,0,DF,6,tcp,52,10.10.150.100,10.10.65.11,8096,50000,0,FA,1,2,64240,,
100329: unknown domain|100329|${U} 10.10.150.100 evil-example.test. A IN
100329: sentry crash reports (left off the list)|100329|${U} 10.10.150.100 o****.ingest.sentry.io. A IN
100329: CrowdSec (approved, no push)|100323|${U} 10.10.150.100 api.crowdsec.net. A IN
100329: apt SRV lookup (approved, no push)|100323|${U} 10.10.150.100 _https._tcp.repo.jellyfin.org. SRV IN
100329: approved metadata site (no push)|100323|${U} 10.10.150.100 www.****. A IN
100329: desktop lookup is not VM 200 (no push)|100323|${U} 10.10.65.11 evil-example.test. A IN
outbound SYN to a listed IP|100553|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,64,0,0,DF,6,tcp,60,10.10.150.100,${TIIP},40007,443,0,S,1,,64240,,mss
round 3: reply SA to a listed IP|100559|${P}1000000103${T4},block,in,4,0x0,,64,0,0,DF,6,tcp,44,10.10.150.100,${TIIP},80,21611,0,SA,1,2,64240,,mss
CHECKS
if [ "$FAILS" -ne 0 ]; then
    restore_and_exit "$FAILS logtest check(s) failed."
fi

# ---------------- Restart ----------------
RESTARTED="yes"
if systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1 && sleep 20 && systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and active"
else
    restore_and_exit "wazuh-manager did not come back active."
fi
if "$OSSEC/bin/wazuh-control" status 2>/dev/null | grep -q 'wazuh-analysisd is running'; then
    log "OK: wazuh-analysisd running with the new rules"
else
    restore_and_exit "wazuh-analysisd is not running after restart."
fi
log "DONE: DMZ outbound monitoring part 2 installed. Log: $LOG_FILE"
exit 0

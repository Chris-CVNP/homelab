#!/bin/bash
# ==========================================================
# Script:  push-dmz-outbound-v2-vm202-20261123.sh
# Author:  SteelByte
# Date:    2026-11-23
# Host:    VM 202 (wazuh), run as root
# Purpose: DMZ outbound monitoring, part 1 (local_rules.xml only).
#            - 100318 (level 3, logged only): a DMZ host started an
#              outbound connection (pfSense rule "DMZ: allow internet",
#              tracker 1791591237, logging turned on 2026-11-23). This is
#              the 24 to 48 hour baseline for the later allowlist push.
#            - 100317 (level 12, pushes, once per 10 min): a DMZ host tried
#              to START a connection to the firewall or an internal network
#              and was blocked (trackers 1791591081, 1791591175). TCP
#              packets with ACK (out-of-state replies) are excluded.
#          Backs up local_rules.xml, checks config, runs wazuh-logtest
#          (new rules plus the round 3 threat-intel checks), then restarts
#          the manager. Any failure restores the file by content (owner and
#          mode kept). Prints no secrets.
# ==========================================================

OSSEC="/var/ossec"
RULES="$OSSEC/etc/rules/local_rules.xml"
TILIST="$OSSEC/etc/lists/threat-intel/ti-ips"
ANALYSISD="$OSSEC/bin/wazuh-analysisd"
LOGTEST="$OSSEC/bin/wazuh-logtest"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BAK="/root/local_rules.xml.bak-dmz-outbound-$STAMP"
LOG_FILE="/root/push-dmz-outbound-v2-$STAMP.log"
OUT_TRACKER="1791591237"
SELF_TRACKER="1791591081"
PRIV_TRACKER="1791591175"
RESTARTED="no"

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
for r in 100317 100318; do
    if grep -q "<rule id=\"$r\"" "$RULES"; then
        log "ERROR: rule id $r already exists (script already run?). Nothing was changed."
        exit 1
    fi
done
for r in 100306 100307 100553 100559; do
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
p,o,s,v=sys.argv[1:5]
x=open(p).read()
add="""
<!-- DMZ outbound monitoring part 1, added 2026-11-23 by push-dmz-outbound-v2-vm202-20261123.sh -->
<group name="local,pfsense_custom,dmz_egress,">
  <rule id="100317" level="12" ignore="600">
    <if_sid>100306</if_sid>
    <id>^"""+s+"""$|^"""+v+"""$</id>
    <action>block</action>
    <srcip>10.10.150.0/24</srcip>
    <regex type="pcre2" negate="yes">,tcp,\\d+,[^,]+,[^,]+,\\d+,\\d+,\\d+,[A-Z]*A</regex>
    <description>DMZ: $(srcip) tried to START a connection to the firewall or an internal network: $(dstip) port $(dstport) ($(protocol)). Blocked by pfSense. Possible lateral movement. One push per 10 minutes.</description>
  </rule>

  <rule id="100318" level="3">
    <if_sid>100306</if_sid>
    <id>^"""+o+"""$</id>
    <action>pass</action>
    <srcip>10.10.150.0/24</srcip>
    <description>DMZ: $(srcip) started an outbound connection to $(dstip) port $(dstport) ($(protocol)). Logged only (baseline).</description>
  </rule>
</group>
"""
x=x.rstrip("\n")+"\n"+add
open(p,"w").write(x)
' "$RULES" "$OUT_TRACKER" "$SELF_TRACKER" "$PRIV_TRACKER"; then
    log "OK: rules 100317 and 100318 added"
else
    restore_and_exit "could not edit local_rules.xml."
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
P="Nov 23 10:00:00 filterlog[53639]: 1,6,,"
T4=",igb2.150,match"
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
outbound SYN to the internet|100318|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,64,0,0,DF,6,tcp,60,10.10.150.100,192.0.2.10,40000,443,0,S,1,,64240,,mss
outbound UDP to the internet|100318|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,64,0,0,DF,17,udp,76,10.10.150.100,192.0.2.10,40001,123,56
SYN to internal network|100317|${P}${PRIV_TRACKER}${T4},block,in,4,0x0,,64,0,0,DF,6,tcp,60,10.10.150.100,10.10.50.10,40002,22,0,S,1,,64240,,mss
UDP to the firewall|100317|${P}${SELF_TRACKER}${T4},block,in,4,0x0,,64,0,0,DF,17,udp,76,10.10.150.100,10.10.150.1,40003,123,56
reply FA to internal (no push)|100307|${P}${PRIV_TRACKER}${T4},block,in,4,0x0,,64,0,0,DF,6,tcp,52,10.10.150.100,10.10.65.11,8096,50000,0,FA,1,2,64240,,
outbound SYN to a listed IP|100553|${P}${OUT_TRACKER}${T4},pass,in,4,0x0,,64,0,0,DF,6,tcp,60,10.10.150.100,${TIIP},40004,443,0,S,1,,64240,,mss
round 3: reply SA to a listed IP|100559|${P}1000000103${T4},block,in,4,0x0,,64,0,0,DF,6,tcp,44,10.10.150.100,${TIIP},80,21611,0,SA,1,2,64240,,mss
round 3: SYN to a listed IP|100553|${P}1000000103${T4},block,in,4,0x0,,64,0,0,DF,6,tcp,60,10.10.150.100,${TIIP},54321,443,0,S,1,,64240,,mss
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
log "DONE: DMZ outbound monitoring part 1 installed. Log: $LOG_FILE"
exit 0

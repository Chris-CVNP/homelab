#!/bin/bash
# ==========================================================
# Script:  push-refine-v5-vm202-20261123.sh
# Author:  SteelByte
# Date:    2026-11-23
# Host:    VM 202 (wazuh), run as root
# Purpose: Push notification refinement, round 3.
#          Rules (local_rules.xml):
#            - 100553 threat-intel pushes only on new connections
#              (TCP without ACK, or UDP); new rule 100559 (level 6, below the
#              push level) logs reply traffic (SA, A, FA, RA) to listed IPs.
#              Level 6 so it is checked before 100307 (level 5): Wazuh checks
#              sibling rules highest level first.
#            - 100103 Proxmox heartbeat: level 12 to 10.
#            - new rule 100458 (level 3): Proxmox guest .conf changes
#              (qemu-server, lxc) logged only; other /etc/pve files stay 12.
#          Push wrapper (custom-pushover):
#            - 23505 and 23506 share one hold key per machine.
#            - 100401 and 100500 held if the same machine logged dpkg
#              alerts (2902-2904) in the last 15 minutes.
#          Backs up both files, checks config, runs wazuh-logtest and a
#          wrapper self-test (fake sender, nothing pushed), then restarts
#          the manager. Any failure restores both files. Prints no secrets.
#          v5: restores by copying contents only (cat), so the live files
#          keep their owner and mode; checks the wazuh user can still read
#          the rules and run the wrapper; saves raw logtest output on a
#          failed check.
# ==========================================================

OSSEC="/var/ossec"
RULES="$OSSEC/etc/rules/local_rules.xml"
WRAPPER="$OSSEC/integrations/custom-pushover"
TILIST="$OSSEC/etc/lists/threat-intel/ti-ips"
ANALYSISD="$OSSEC/bin/wazuh-analysisd"
LOGTEST="$OSSEC/bin/wazuh-logtest"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BAK="/root/local_rules.xml.bak-push-refine-$STAMP"
WRAPPER_BAK="/root/custom-pushover.bak-push-refine-$STAMP"
LOG_FILE="/root/push-refine-v5-$STAMP.log"
RESTARTED="no"
WORK=""

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

wazuh_access_ok() {
    runuser -u wazuh -- test -r "$RULES" && runuser -u wazuh -- test -x "$WRAPPER"
}

restore_and_exit() {
    cat "$RULES_BAK" > "$RULES"
    cat "$WRAPPER_BAK" > "$WRAPPER"
    if [ "$RESTARTED" = "yes" ]; then
        systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1
    fi
    [ -n "$WORK" ] && rm -rf "$WORK"
    log "ERROR: $1"
    log "Both files restored from $RULES_BAK and $WRAPPER_BAK. Nothing left changed."
    if wazuh_access_ok; then
        log "OK: after restore the wazuh user can read the rules and run the wrapper ($(stat -c '%U:%G %a' "$RULES"), $(stat -c '%U:%G %a' "$WRAPPER"))"
    else
        log "ERROR: after restore the wazuh user cannot read the rules or run the wrapper. Fix permissions before restarting the manager."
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
for f in "$RULES" "$WRAPPER" "$TILIST" "$ANALYSISD" "$LOGTEST"; do
    if [ ! -f "$f" ]; then
        log "ERROR: $f not found. Nothing was changed."
        exit 1
    fi
done
if grep -qE 'id="(100458|100559)"' "$RULES"; then
    log "ERROR: rule id 100458 or 100559 already exists (script already run?). Nothing was changed."
    exit 1
fi
if [ "$(grep -cF '<rule id="100103" level="12">' "$RULES")" != "1" ]; then
    log "ERROR: expected rule 100103 at level 12 exactly once. Nothing was changed."
    exit 1
fi
if [ "$(grep -cF '<rule id="100553" level="12" ignore="600">' "$RULES")" != "1" ]; then
    log "ERROR: expected rule 100553 exactly once in its known form. Nothing was changed."
    exit 1
fi
if ! grep -q 'custom-pushover-dedup' "$WRAPPER" || ! grep -q 'ALWAYS_PUSH_RULES' "$WRAPPER"; then
    log "ERROR: $WRAPPER is not the dedup wrapper with the login exemption. Nothing was changed."
    exit 1
fi
if ! wazuh_access_ok; then
    log "ERROR: the wazuh user cannot read $RULES or run $WRAPPER ($(stat -c '%U:%G %a' "$RULES"), $(stat -c '%U:%G %a' "$WRAPPER")). Nothing was changed."
    exit 1
fi
if grep -q 'PKG_HOLD_RULES' "$WRAPPER"; then
    log "ERROR: wrapper already has the package-update hold (script already run?). Nothing was changed."
    exit 1
fi
TIIP="$(grep -m1 -oE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' "$TILIST")"
if [ -z "$TIIP" ]; then
    log "ERROR: no IPv4 entry found in $TILIST for the logtest checks. Nothing was changed."
    exit 1
fi
log "OK: pre-checks passed. Test IP from the threat-intel list: $TIIP"

# ---------------- Backups ----------------
if cp -p "$RULES" "$RULES_BAK" && cp -p "$WRAPPER" "$WRAPPER_BAK"; then
    log "OK: backups saved: $RULES_BAK and $WRAPPER_BAK"
else
    log "ERROR: backup failed. Nothing was changed."
    exit 1
fi

# ---------------- Rule edits ----------------
if python3 -I -c '
import sys,re
p=sys.argv[1]
x=open(p).read()
a="<rule id=\"100103\" level=\"12\">"
if x.count(a)!=1: sys.exit(1)
x=x.replace(a,"<rule id=\"100103\" level=\"10\">")
m=re.search(r"<rule id=\"100553\" level=\"12\" ignore=\"600\">.*?</rule>",x,re.S)
if not m or m.group(0).count("<description>")!=1 or "<regex" in m.group(0): sys.exit(2)
blk=m.group(0)
ack="<regex type=\"pcre2\" negate=\"yes\">,tcp,\\d+,[^,]+,[^,]+,\\d+,\\d+,\\d+,[A-Z]*A</regex>\n    "
x=x.replace(blk,blk.replace("<description>",ack+"<description>",1),1)
add="""
<!-- Push refinement round 3, added 2026-11-23 by push-refine-v5-vm202-20261123.sh -->
<group name="local,push_refinement,">
  <rule id="100559" level="6">
    <if_sid>100306</if_sid>
    <srcip>10.0.0.0/8</srcip>
    <list field="dstip" lookup="match_key">etc/lists/threat-intel/ti-ips</list>
    <regex type="pcre2">,tcp,\\d+,[^,]+,[^,]+,\\d+,\\d+,\\d+,[A-Z]*A</regex>
    <description>pfSense: reply traffic (TCP with ACK, not a new connection) from internal device $(srcip) to listed address $(dstip) port $(dstport). Logged only.</description>
  </rule>

  <rule id="100458" level="3">
    <if_sid>100100</if_sid>
    <field name="file">^/etc/pve/nodes/\\S+/qemu-server/\\d+\\.conf$|^/etc/pve/nodes/\\S+/lxc/\\d+\\.conf$</field>
    <description>Proxmox guest configuration changed: $(file). Logged only; the Proxmox task rules push the action and who did it.</description>
  </rule>
</group>
"""
x=x.rstrip("\n")+"\n"+add
open(p,"w").write(x)
' "$RULES"; then
    log "OK: rules edited (100103 to level 10, 100553 ACK exclusion, 100559 at level 6 and 100458 added)"
else
    restore_and_exit "local_rules.xml did not have the expected text to edit."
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
HDR="Nov 22 23:42:39 filterlog[53639]: 1,6,,1000000103,igb2.150,match,block,in,4,0x0,,64,0,0,DF"
LT_REPLY="$HDR,6,tcp,44,10.10.150.100,$TIIP,80,21611,0,SA,4172366197,351761327,64240,,mss"
LT_SYN="$HDR,6,tcp,60,10.10.150.100,$TIIP,54321,443,0,S,4172366197,,64240,,mss"
LT_UDP="$HDR,17,udp,76,10.10.150.100,$TIIP,51000,123,56"
LT_FA="$HDR,6,tcp,52,10.10.150.100,$TIIP,443,40000,0,FA,4172366197,351761327,64240,,"
FAILS=0
while IFS='|' read -r NAME EXPECT LINE; do
    OUT="$(printf '%s\n' "$LINE" | timeout 60 "$LOGTEST" 2>&1)"
    if echo "$OUT" | grep -q "id: '$EXPECT'"; then
        log "OK: logtest $NAME matched rule $EXPECT"
    else
        GOT="$(echo "$OUT" | grep -oE "id: '[0-9]+'" | tail -1)"
        log "FAIL: logtest $NAME expected rule $EXPECT, got ${GOT:-no rule}. Raw logtest output follows:"
        echo "$OUT" >> "$LOG_FILE"
        FAILS=$((FAILS + 1))
    fi
done <<EOF
reply SA (last night's line)|100559|$LT_REPLY
reply FA|100559|$LT_FA
new TCP SYN|100553|$LT_SYN
new UDP|100553|$LT_UDP
EOF
if [ "$FAILS" -ne 0 ]; then
    restore_and_exit "$FAILS logtest check(s) failed."
fi

# ---------------- Wrapper edits ----------------
if python3 -I -c '
import sys
p=sys.argv[1]
x=open(p).read()
a="JOB_WINDOW = 30 * 86400\n"
b="def hhmm(t):\n"
c="        key = rid + \"|\" + agent\n"
if x.count(a)!=1 or x.count(b)!=1 or x.count(c)!=1: sys.exit(1)
consts=(a+"CVE_RULES = {\"23505\", \"23506\"}      # vulnerability scan: one push per machine per WINDOW\n"
  "PKG_HOLD_RULES = {\"100401\", \"100500\"} # held if the same machine ran dpkg in the last PKG_WINDOW\n"
  "PKG_RULES = {\"2902\", \"2903\", \"2904\"}\n"
  "PKG_WINDOW = 900\n"
  "ALERTS = os.environ.get(\"PUSH_ALERTS\", \"/var/ossec/logs/alerts/alerts.json\")\n")
func=("def recent_dpkg(agent_id, now):\n"
"    # True if alerts.json has a dpkg alert (2902-2904) for this agent id in the\n"
"    # last PKG_WINDOW seconds. Reads only the last 8 MB of alerts.json.\n"
"    if not agent_id:\n"
"        return False\n"
"    try:\n"
"        with open(ALERTS, \"rb\") as f:\n"
"            f.seek(0, 2)\n"
"            size = f.tell()\n"
"            f.seek(max(0, size - 8 * 1024 * 1024))\n"
"            data = f.read().decode(\"utf-8\", \"replace\")\n"
"    except Exception as e:\n"
"        log(\"dpkg check could not read alerts: {}\".format(e))\n"
"        return False\n"
"    for line in reversed(data.splitlines()):\n"
"        try:\n"
"            a = json.loads(line)\n"
"            t = datetime.datetime.strptime(a.get(\"timestamp\", \"\"), \"%Y-%m-%dT%H:%M:%S.%f%z\").timestamp()\n"
"        except Exception:\n"
"            continue\n"
"        if t < now - PKG_WINDOW - 300:\n"
"            break\n"
"        if (t >= now - PKG_WINDOW and str(a.get(\"rule\", {}).get(\"id\", \"\")) in PKG_RULES\n"
"                and str(a.get(\"agent\", {}).get(\"id\", \"\")) == agent_id):\n"
"            return True\n"
"    return False\n\n")
hold=("        if rid in PKG_HOLD_RULES and recent_dpkg(str(alert.get(\"agent\", {}).get(\"id\", \"\")), now):\n"
"            log(\"held (package update on {} in the last {} min): rule {}\".format(agent, PKG_WINDOW // 60, rid))\n"
"            return 0\n")
cve=("        if rid in CVE_RULES:\n"
"            key = \"cve|\" + agent\n")
x=x.replace(a,consts).replace(b,func+b).replace(c,hold+c+cve)
open(p,"w").write(x)
' "$WRAPPER"; then
    log "OK: wrapper edited (CVE key per machine, package-update hold) ($(stat -c '%U:%G %a' "$WRAPPER"))"
else
    restore_and_exit "the wrapper did not have the expected lines to edit."
fi
if python3 -c "import py_compile,sys; py_compile.compile(sys.argv[1], doraise=True)" "$WRAPPER" 2>/dev/null; then
    log "OK: edited wrapper compiles"
else
    restore_and_exit "edited wrapper does not compile."
fi
if wazuh_access_ok; then
    log "OK: wazuh user can run the edited wrapper"
else
    restore_and_exit "the wazuh user cannot run the edited wrapper."
fi

# ---------------- Wrapper self-test (fake sender, nothing is pushed) ----------------
WORK="$(mktemp -d "$OSSEC/tmp/push-refine.XXXXXX")" || restore_and_exit "could not create a test folder."
printf '#!/bin/bash\necho sent >> "$(dirname "$0")/fake-sent.txt"\n' > "$WORK/fake-sender"
chmod 755 "$WORK/fake-sender"
NOW60="$(date -u -d '-60 sec' +%Y-%m-%dT%H:%M:%S.000+0000)"
OLD="$(date -u -d '-60 min' +%Y-%m-%dT%H:%M:%S.000+0000)"
{
    printf '{"timestamp":"%s","rule":{"id":"2902","level":7},"agent":{"id":"779","name":"st-old"}}\n' "$OLD"
    printf '{"timestamp":"%s","rule":{"id":"2902","level":7},"agent":{"id":"777","name":"st-pkg"}}\n' "$NOW60"
} > "$WORK/alerts.json"
mk() { printf '{"rule":{"id":"%s","level":10,"description":"selftest"},"agent":{"id":"%s","name":"%s"}}' "$1" "$2" "$3" > "$WORK/$4.json"; }
mk 23505 901 st-cve cve1
mk 23506 901 st-cve cve2
mk 23505 902 st-cve2 cve3
mk 100401 777 st-pkg pkg
mk 100500 778 st-nopkg nopkg
mk 100401 779 st-old oldpkg
mk 100230 903 st-login login
chown -R wazuh:wazuh "$WORK"
chmod 750 "$WORK"
run() {
    : > "$WORK/fake-sent.txt"
    chown wazuh:wazuh "$WORK/fake-sent.txt"
    for f in "$@"; do
        runuser -u wazuh -- env PUSH_SENDER="$WORK/fake-sender" PUSH_STATE="$WORK/state.json" \
            PUSH_ALERTS="$WORK/alerts.json" python3 "$WRAPPER" "$WORK/$f.json" x y > /dev/null 2>&1
    done
    wc -l < "$WORK/fake-sent.txt"
}
FAILS=0
check() {
    if [ "$2" = "$3" ]; then
        log "OK: self-test $1: expected $2 sends, got $3"
    else
        log "FAIL: self-test $1: expected $2 sends, got $3"
        FAILS=$((FAILS + 1))
    fi
}
check "CVE 23505 then 23506, same machine" 1 "$(run cve1 cve2)"
check "CVE 23505 on a second machine" 1 "$(run cve3)"
check "agent stopped, dpkg 1 min earlier" 0 "$(run pkg)"
check "ports changed, no dpkg" 1 "$(run nopkg)"
check "agent stopped, dpkg 60 min earlier" 1 "$(run oldpkg)"
check "login 3 times (always pushed)" 3 "$(run login login login)"
rm -rf "$WORK"
WORK=""
if [ "$FAILS" -ne 0 ]; then
    restore_and_exit "$FAILS wrapper self-test(s) failed."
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
log "DONE: push refinement round 3 (v5) installed. Log: $LOG_FILE"
exit 0

#!/bin/bash
# ==========================================================
# Script:  push-dmz-allowlist-v1-vm202-20261127.sh
# Author:  SteelByte
# Date:    2026-11-27
# Host:    VM 202 (wazuh), run as root
# Purpose: Add sentry.io (a third-party metadata plugin's plugin error reports) and
#          emergingthreats.net (Suricata daily rule update on VM 200) to the
#          approved domain list in rule 100329, approved by SteelByte
#          2026-11-27. Backs up local_rules.xml, checks config, runs
#          wazuh-logtest, then restarts the manager. Any failure restores the
#          file by content (owner and mode kept). Prints no secrets.
# ==========================================================

OSSEC="/var/ossec"
RULES="$OSSEC/etc/rules/local_rules.xml"
ANALYSISD="$OSSEC/bin/wazuh-analysisd"
LOGTEST="$OSSEC/bin/wazuh-logtest"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BAK="/root/local_rules.xml.bak-dmz-allowlist-$STAMP"
LOG_FILE="/root/push-dmz-allowlist-v1-$STAMP.log"
OLD_TXT='(?i)(?:^|\.)(?:ubuntu\.com|'
NEW_TXT='(?i)(?:^|\.)(?:sentry\.io|emergingthreats\.net|ubuntu\.com|'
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
for f in "$RULES" "$ANALYSISD" "$LOGTEST"; do
    if [ ! -f "$f" ]; then
        log "ERROR: $f not found. Nothing was changed."
        exit 1
    fi
done
if ! wazuh_access_ok; then
    log "ERROR: the wazuh user cannot read $RULES ($(stat -c '%U:%G %a' "$RULES")). Nothing was changed."
    exit 1
fi
if python3 -I -c '
import sys,re
x=open(sys.argv[1]).read()
m=re.search(r"<rule id=\"100329\".*?</rule>",x,re.S)
sys.exit(0 if m and m.group(0).count(sys.argv[2])==1 and "sentry" not in m.group(0) else 1)
' "$RULES" "$OLD_TXT"; then
    log "OK: pre-checks passed (rule 100329 found, list not yet changed)"
else
    log "ERROR: rule 100329 not found in its expected form, or sentry.io is already listed. Nothing was changed."
    exit 1
fi

# ---------------- Backup ----------------
if cp -p "$RULES" "$RULES_BAK"; then
    log "OK: backup saved: $RULES_BAK"
else
    log "ERROR: backup failed. Nothing was changed."
    exit 1
fi

# ---------------- Rule edit ----------------
if python3 -I -c '
import sys,re
p,old,new=sys.argv[1:4]
x=open(p).read()
m=re.search(r"<rule id=\"100329\".*?</rule>",x,re.S)
if not m or m.group(0).count(old)!=1: sys.exit(1)
x=x[:m.start()]+m.group(0).replace(old,new)+x[m.end():]
open(p,"w").write(x)
' "$RULES" "$OLD_TXT" "$NEW_TXT"; then
    log "OK: sentry.io and emergingthreats.net added to rule 100329"
else
    restore_and_exit "could not edit rule 100329."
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
U="Nov 27 12:00:00 unbound[22487]: [22487:5] info:"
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
sentry (now approved, no push)|100323|${U} 10.10.150.100 o****.ingest.sentry.io. A IN
emerging threats (now approved, no push)|100323|${U} 10.10.150.100 rules.emergingthreats.net. A IN
crowdsec (still approved, no push)|100323|${U} 10.10.150.100 api.crowdsec.net. A IN
unknown domain (still pushes)|100329|${U} 10.10.150.100 evil-example.test. A IN
look-alike domain (still pushes)|100329|${U} 10.10.150.100 notsentry.io.evil-example.test. A IN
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
log "DONE: approved list updated. Log: $LOG_FILE"
exit 0

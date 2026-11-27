#!/bin/bash
#
# Script:   fix-wazuh-rule-100230-v1-20261108.sh
# Author:   SteelByte
# Date:     2026-11-08
# Purpose:  VM 202: stop two false "SSH: LOGIN from an UNEXPECTED SOURCE"
#           pushes (rule 100230) without weakening it.
#           100235 (level 3, logged only): sshd's extra "Accepted key ...
#             found at ..." line. It carries no user or source address, so
#             the admin-device exemption (100231) could never match it. The
#             real "Accepted publickey for <user> from <ip>" line that
#             follows is still checked by 100230/100231 as before.
#           100236 (level 3, logged only): root login on the R730
#             (****-hv01) from the R320 (10.10.50.10) with one of the
#             two restricted backup keys, matched by key fingerprint. Any
#             other key from the R320 still pushes at level 12.
#           Fingerprints are read from /home/****/r730-backup-fps.txt
#           (public key fingerprints, not secrets). Backup, wazuh-logtest
#           checks, manager restart; restored automatically on any failure.
# Usage:    sudo bash /home/****/fix-wazuh-rule-100230-v1-20261108.sh    (on VM 202)
#

# ---------------- Variables ----------------
EXPECTED_HOST="wazuh"
RULES="/var/ossec/etc/rules/local_rules.xml"
FP_FILE="/home/****/r730-backup-fps.txt"
LOGTEST="/var/ossec/bin/wazuh-logtest"
STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP="/root/local_rules.xml.bak-$STAMP"
LOG_FILE="/var/log/fix-wazuh-rule-100230.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

restore() {
    cp -p "$BACKUP" "$RULES" && chown root:wazuh "$RULES" 2>/dev/null
    systemctl restart wazuh-manager
    log "ROLLBACK: $RULES put back from $BACKUP and the manager restarted"
}

first_rule_id() {
    # rule id that fires for one log line
    printf '%s\n' "$1" | "$LOGTEST" 2>&1 | grep -oE "id: '[0-9]+'" | tail -n 1 | grep -oE '[0-9]+'
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root (sudo bash ...)."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
[ -f "$RULES" ] || fail "$RULES not found. Nothing was changed."
if grep -q 'id="100235"' "$RULES" || grep -q 'id="100236"' "$RULES"; then
    fail "rule 100235 or 100236 already exists in $RULES. Nothing was changed."
fi
grep -q 'id="100231"' "$RULES" || fail "rule 100231 not found. Nothing was changed."
[ -s "$FP_FILE" ] || fail "$FP_FILE is missing or empty. Nothing was changed."
mapfile -t FPS < <(grep -oE '^SHA256:[A-Za-z0-9+/]{43}$' "$FP_FILE")
[ "${#FPS[@]}" -eq 2 ] || fail "$FP_FILE should hold exactly 2 fingerprints (found ${#FPS[@]}). Nothing was changed."

# ---------------- 1. Backup ----------------
cp -p "$RULES" "$BACKUP" || fail "could not back up $RULES. Nothing was changed."
log "OK 1: backup $BACKUP"

# ---------------- 2. Add rules 100235 and 100236 ----------------
FP_RE="$(printf '%s|' "${FPS[@]}" | sed -e 's/|$//' -e 's/SHA256://g' -e 's/[+]/\\+/g')"
if ! python3 -I - "$RULES" "$FP_RE" <<'PY'
import sys
p, fp_re = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()
anchor = '''    <description>SSH: login from one of your own admin devices ($(srcip)).</description>
  </rule>
'''
if s.count(anchor) != 1:
    print("STOP: the end of rule 100231 was found %d times" % s.count(anchor)); sys.exit(1)
add = '''
  <rule id="100235" level="3">
    <if_sid>100230</if_sid>
    <match type="pcre2">Accepted key \\S+ SHA256:\\S+ found at </match>
    <description>SSH: key accepted before login (extra sshd line, no user or source); the login line itself is checked separately.</description>
  </rule>

  <rule id="100236" level="3">
    <if_sid>100230</if_sid>
    <hostname>****-hv01</hostname>
    <match type="pcre2">Accepted publickey for root from 10\\.10\\.50\\.10 port \\d+ ssh2: ED25519 SHA256:(?:%s)$</match>
    <description>SSH: R320 nightly backup logged in to the R730 with a restricted backup key.</description>
  </rule>
''' % fp_re
s = s.replace(anchor, anchor + add)
open(p, "w", encoding="utf-8").write(s)
print("ADDED")
PY
then
    restore
    fail "could not add the rules (see above); the original is back in place"
fi
chown root:wazuh "$RULES" 2>/dev/null
log "OK 2: rules 100235 and 100236 added after 100231"

# ---------------- 3. Tests (wazuh-logtest) ----------------
T_KEY='Nov  7 13:38:28 ****-Standard-PC-Q35-ICH9-2009 sshd[103546]: Accepted key ED25519 SHA256:AAAAtestAAAAtestAAAAtestAAAAtestAAAAtestAAA found at /home/****/.ssh/authorized_keys:2'
T_DESK='Nov  7 13:38:28 ****-Standard-PC-Q35-ICH9-2009 sshd[103546]: Accepted publickey for **** from 10.10.65.11 port 59917 ssh2: ED25519 SHA256:AAAAtestAAAAtestAAAAtestAAAAtestAAAAtestAAA'
T_BK1="Nov  8 01:15:40 ****-hv01 sshd-session[485535]: Accepted publickey for root from 10.10.50.10 port 36480 ssh2: ED25519 ${FPS[0]}"
T_BK2="Nov  8 01:15:40 ****-hv01 sshd-session[485535]: Accepted publickey for root from 10.10.50.10 port 36480 ssh2: ED25519 ${FPS[1]}"
T_OTHERKEY='Nov  8 01:15:40 ****-hv01 sshd-session[485535]: Accepted publickey for root from 10.10.50.10 port 36480 ssh2: ED25519 SHA256:AAAAtestAAAAtestAAAAtestAAAAtestAAAAtestAAA'
T_STRANGER='Nov  8 01:15:40 ****-hv01 sshd-session[485535]: Accepted publickey for root from 10.10.150.50 port 36480 ssh2: ED25519 SHA256:AAAAtestAAAAtestAAAAtestAAAAtestAAAAtestAAA'
PASS=0; FAILS=0
check() {
    local name="$1" line="$2" want="$3" got
    got="$(first_rule_id "$line")"
    if [ "$got" = "$want" ]; then
        log "PASS: $name -> $got"; PASS=$((PASS + 1))
    else
        log "FAIL: $name -> got '$got', want $want"; FAILS=$((FAILS + 1))
    fi
}
check "extra 'Accepted key' line (logged only)" "$T_KEY" 100235
check "desktop key login (admin device)" "$T_DESK" 100231
check "R320 media backup key to the R730 (logged only)" "$T_BK1" 100236
check "R320 guest backup key to the R730 (logged only)" "$T_BK2" 100236
check "R320 with any other key to the R730 (still level 12)" "$T_OTHERKEY" 100230
check "unknown source to the R730 (still level 12)" "$T_STRANGER" 100230
if [ "$FAILS" -ne 0 ]; then
    restore
    fail "$FAILS test(s) failed; the original rules are back in place, send this output"
fi

# ---------------- 4. Restart ----------------
if ! systemctl restart wazuh-manager || ! systemctl is-active --quiet wazuh-manager; then
    restore
    fail "wazuh-manager did not restart with the new rules; the original rules are back in place"
fi
log "DONE: $PASS of 6 tests passed, wazuh-manager restarted. Backup $BACKUP"
exit 0

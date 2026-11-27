#!/bin/bash
#
# Script:   fix-r320-backup-quiet-v2-20261118.sh
# Author:   SteelByte
# Date:     2026-11-18
# Host:     VM 202 (Wazuh manager, hostname wazuh). Run as root.
# Purpose:  Stop the nightly R320 backup from sending pushes.
#           1. Rule 100236 (R320 backup login on the R730 with a restricted
#              rrsync key) has matched in logtest but never fired live (0
#              alerts since Nov 8; every backup login fell through to 100230
#              and pushed). Its <hostname> line and end-of-line anchor are
#              removed. The key fingerprints, user root and source 10.10.50.10
#              still have to match exactly; any other key still pushes.
#           2. New rule 100459 (logged only): R320 guest config files
#              (qemu-server/*.conf, lxc/*.conf) changed between 01:10 and
#              02:45, the nightly backup window. Other times still push.
#           Backs up the rules, checks the config, runs logtest (both backup
#           keys must hit 100236, a fake key must stay on 100230), restarts
#           the manager, and restores automatically if anything fails.
#           Editing the rules file sends one expected push from your own
#           "Wazuh files changed" alert.
# Usage:    bash /home/****/fix-r320-backup-quiet-v2-20261118.sh
#

# ---------------- Variables ----------------
EXPECTED_HOST="wazuh"
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOGTEST="/var/ossec/bin/wazuh-logtest"
STAMP="$(date '+%Y%m%d-%H%M%S')"
RULES_BAK="/root/local_rules.xml.bak-backupquiet2-$STAMP"
LOG_FILE="/var/log/fix-push-notifications.log"
LINE_HEAD="Nov 18 07:20:24 ****-hv01 sshd-session[2624923]: Accepted publickey for root from 10.10.50.10 port 40256 ssh2: ED25519"
KEY_MEDIA="SHA256:****"
KEY_GUEST="SHA256:****"
FAKE_KEY="SHA256:TESTxxNOTxxAxxREALxxKEYxxTESTxxNOTxxAxxREAL"
WORK="$(mktemp -d /tmp/backupquiet.XXXXXX)"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore_and_exit() {
    log "FAILED: $1"
    cp -p "$RULES_BAK" "$RULES_FILE"
    systemctl restart wazuh-manager
    rm -rf "$WORK"
    log "RESTORED: $RULES_FILE put back from $RULES_BAK and the manager restarted."
    exit 1
}

logtest_rule() {
    # prints the rule id logtest gives for the line in file $1
    "$LOGTEST" < "$1" 2>&1 | sed -n "s/^[[:space:]]*id: '\([0-9]*\)'.*/\1/p" | tail -n 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if grep -q 'rule id="100459"' "$RULES_FILE"; then
    log "ERROR: rule 100459 already exists. Nothing was changed."
    exit 1
fi
if [ "$(grep -c '<hostname>****-hv01</hostname>' "$RULES_FILE")" != "1" ] || ! grep -q 'rule id="100236"' "$RULES_FILE"; then
    log "ERROR: rule 100236 is not in the expected form. Nothing was changed."
    exit 1
fi
echo "$LINE_HEAD $KEY_MEDIA" > "$WORK/media.txt"
echo "$LINE_HEAD $KEY_GUEST" > "$WORK/guest.txt"
echo "$LINE_HEAD $FAKE_KEY" > "$WORK/fake.txt"

# ---------------- Backup and edit ----------------
if cp -p "$RULES_FILE" "$RULES_BAK"; then
    log "OK: backup saved to $RULES_BAK"
else
    log "ERROR: backup failed. Nothing was changed."
    exit 1
fi
if python3 -I -c '
import sys,re
p=sys.argv[1]; x=open(p).read()
m=re.search(r"<rule id=\"100236\".*?</rule>",x,re.S)
if not m: sys.exit(1)
old=m.group(0)
new=re.sub(r"\n\s*<hostname>****-hv01</hostname>","",old)
new=new.replace("CqwNQ)$</match>","CqwNQ)</match>")
if new==old or "<hostname>" in new or ")$</match>" in new: sys.exit(1)
x=x.replace(old,new)
x+="""
<!-- R320 nightly backup window, added 2026-11-18 by fix-r320-backup-quiet-v2-20261118.sh. Logged only (no push). -->
<group name="local,push_tuning,">

  <rule id="100459" level="3">
    <if_sid>100100</if_sid>
    <field name="file" type="pcre2">^/etc/pve/nodes/STEELBYTE-R320/(qemu-server|lxc)/\\d+\\.conf$</field>
    <time>01:10-02:45</time>
    <description>Proxmox: R320 guest config changed during the nightly backup window (backup lock, logged only): $(file)</description>
  </rule>

</group>
"""
open(p,"w").write(x)
' "$RULES_FILE"; then
    log "OK: 100236 hostname line and end anchor removed; rule 100459 added."
else
    restore_and_exit "could not edit the rules file as expected."
fi

if "$ANALYSISD" -t > "$WORK/analysisd-test.txt" 2>&1; then
    log "OK: wazuh-analysisd -t config check passed."
else
    tail -n 5 "$WORK/analysisd-test.txt" | tee -a "$LOG_FILE"
    restore_and_exit "wazuh-analysisd -t config check failed."
fi

# ---------------- Logtest ----------------
R1="$(logtest_rule "$WORK/media.txt")"; R2="$(logtest_rule "$WORK/guest.txt")"; R3="$(logtest_rule "$WORK/fake.txt")"
log "logtest: media key -> $R1, guest key -> $R2, fake key -> $R3"
if [ "$R1" = "100236" ] && [ "$R2" = "100236" ] && [ "$R3" = "100230" ]; then
    log "OK: logtest passed (both backup keys logged only, other key still pushes)."
else
    restore_and_exit "logtest did not give 100236 / 100236 / 100230."
fi

# ---------------- Restart and confirm ----------------
if systemctl restart wazuh-manager && sleep 15 && systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and active."
else
    restore_and_exit "wazuh-manager did not come back up."
fi

rm -rf "$WORK"
log "DONE: 100236 fixed and 100459 added. Backup: $RULES_BAK"
exit 0

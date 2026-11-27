#!/bin/bash
# ==========================================================
# Script:  add-vaultwarden-rules-vm202-v2.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 202 (wazuh), run as root
# Purpose: Wazuh decoder and rules for VM 206 (Vaultwarden).
#          100770-100779 backup events (JSON, vw_backup.*):
#            backup failed, check failed, copy failed (R320 or
#            desktop), stale backup, new release, restore
#            drill failed = level 10 (push); good runs,
#            desktop pulls, restore drill passed = level 3.
#          100780-100783 Vaultwarden log: failed login
#            (level 5, logged), 3 failed logins in 5 minutes
#            from one address (10), wrong 2FA code after a
#            correct master password (10).
#          100784/100785 only if needed: the weekly backup
#            SSH logins (VM 206 to R320, desktop to VM 206)
#            are checked against the existing rules first; if
#            rule 100230 would push for them, a level 3 child
#            rule is added for that exact user and address.
#          Backs up both files, checks every rule with
#          wazuh-logtest, restarts the manager, restores both
#          files on any failure.
# ==========================================================

RULES="/var/ossec/etc/rules/local_rules.xml"
DECODERS="/var/ossec/etc/decoders/local_decoder.xml"
LOGTEST="/var/ossec/bin/wazuh-logtest"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BAK="/root/local_rules.xml.bak-$STAMP"
DEC_BAK="/root/local_decoder.xml.bak-$STAMP"
LOG_FILE="/root/add-vaultwarden-rules-$STAMP.log"
R320_LINE='Nov 21 03:15:05 STEELBYTE-R320 sshd-session[12345]: Accepted publickey for **** from 10.10.50.206 port 40022 ssh2: ED25519 SHA256:AAAAtestkeyAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
PULL_LINE='Nov 21 04:15:05 Vaultwarden-01 sshd-session[2345]: Accepted publickey for **** from 10.10.65.11 port 50022 ssh2: ED25519 SHA256:AAAAtestkeyAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

restore() {
    cp -a "$RULES_BAK" "$RULES"
    cp -a "$DEC_BAK" "$DECODERS"
    systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1
    log "ERROR: $1. Both files restored from backup, manager restarted."
    exit 1
}

final_rule() {
    # final_rule LINE -> "ID LEVEL" of the alert wazuh-logtest gives for one line
    echo "$1" | "$LOGTEST" 2>&1 | awk '
        /Phase 3/ {p = 1}
        p && /id: / && !id {gsub(/[^0-9]/, "", $2); id = $2}
        p && /level: / && !lv {gsub(/[^0-9]/, "", $2); lv = $2}
        END {print (id ? id : "none"), (lv ? lv : "0")}'
}

if [ "$(hostname)" != "wazuh" ]; then
    echo "ERROR: run this on VM 202 (hostname wazuh). Nothing changed."
    exit 1
fi
if grep -hqE 'rule id="1007(7[0-9]|8[0-9])"' /var/ossec/etc/rules/*.xml; then
    log "ERROR: a rule in 100770-100789 already exists. Nothing changed."
    exit 1
fi
if grep -hq 'decoder name="vaultwarden' /var/ossec/etc/decoders/*.xml; then
    log "ERROR: a vaultwarden decoder already exists. Nothing changed."
    exit 1
fi
if [ ! -f "$DECODERS" ]; then
    log "ERROR: $DECODERS not found. Nothing changed."
    exit 1
fi
cp -a "$RULES" "$RULES_BAK" && cp -a "$DECODERS" "$DEC_BAK" && log "Backups: $RULES_BAK and $DEC_BAK"

log "=== Pre-test: weekly backup SSH logins against the current rules ==="
read -r R_ID R_LV <<< "$(final_rule "$R320_LINE")"
read -r P_ID P_LV <<< "$(final_rule "$PULL_LINE")"
log "VM 206 to R320 (****): rule $R_ID level $R_LV"
log "Desktop to VM 206 (****): rule $P_ID level $P_LV"
ADD_R=0
ADD_P=0
if [ "$R_ID" = "100230" ]; then
    ADD_R=1
    log "Rule 100230 would push every Sunday for ****: adding child rule 100784 (level 3)"
elif [ "$R_LV" -ge 10 ]; then
    log "WARNING: rule $R_ID (level $R_LV) would push for ****. Not changed here; report it."
fi
if [ "$P_ID" = "100230" ]; then
    ADD_P=1
    log "Rule 100230 would push every Sunday for ****: adding child rule 100785 (level 3)"
elif [ "$P_LV" -ge 10 ]; then
    log "WARNING: rule $P_ID (level $P_LV) would push for ****. Not changed here; report it."
fi

cat >> "$DECODERS" <<'XML'

<!-- Added by add-vaultwarden-rules-vm202-v2.sh: VM 206 Vaultwarden log
     Example: [2026-11-21 17:00:00.123][vaultwarden::api::identity][ERROR] Username or password
     is incorrect. Try again. IP: 10.10.65.11. Username: user@example. -->
<decoder name="vaultwarden">
  <prematch>][vaultwarden::</prematch>
</decoder>

<decoder name="vaultwarden-ip">
  <parent>vaultwarden</parent>
  <regex>IP: (\d+.\d+.\d+.\d+)</regex>
  <order>srcip</order>
</decoder>
XML

{
cat <<'XML'

<!-- Added by add-vaultwarden-rules-vm202-v2.sh: VM 206 backup events and Vaultwarden log. -->
<group name="vw_backup,">
  <rule id="100770" level="0">
    <decoded_as>json</decoded_as>
    <field name="vw_backup.event" type="pcre2">.+</field>
    <description>Vaultwarden backup event</description>
  </rule>
  <rule id="100771" level="3">
    <if_sid>100770</if_sid>
    <field name="vw_backup.event" type="pcre2">^backup_ok$</field>
    <description>Vaultwarden backup: $(vw_backup.message)</description>
  </rule>
  <rule id="100772" level="10">
    <if_sid>100770</if_sid>
    <field name="vw_backup.event" type="pcre2">^backup_failed$</field>
    <description>Vaultwarden backup FAILED on VM 206: $(vw_backup.message)</description>
  </rule>
  <rule id="100773" level="10">
    <if_sid>100770</if_sid>
    <field name="vw_backup.event" type="pcre2">^verify_failed$</field>
    <description>Vaultwarden backup check FAILED: $(vw_backup.message)</description>
  </rule>
  <rule id="100774" level="10">
    <if_sid>100770</if_sid>
    <field name="vw_backup.event" type="pcre2">^offsite_failed$</field>
    <description>Vaultwarden backup copy FAILED: $(vw_backup.message)</description>
  </rule>
  <rule id="100775" level="10">
    <if_sid>100770</if_sid>
    <field name="vw_backup.event" type="pcre2">^stale$</field>
    <description>Vaultwarden backup overdue: $(vw_backup.message)</description>
  </rule>
  <rule id="100776" level="3">
    <if_sid>100770</if_sid>
    <field name="vw_backup.event" type="pcre2">^desktop_pull$</field>
    <description>Vaultwarden backup: $(vw_backup.message)</description>
  </rule>
  <rule id="100777" level="10">
    <if_sid>100770</if_sid>
    <field name="vw_backup.event" type="pcre2">^update_available$</field>
    <description>$(vw_backup.message)</description>
  </rule>
  <rule id="100778" level="3">
    <if_sid>100770</if_sid>
    <field name="vw_backup.event" type="pcre2">^restore_test_ok$</field>
    <description>Vaultwarden restore drill: $(vw_backup.message)</description>
  </rule>
  <rule id="100779" level="10">
    <if_sid>100770</if_sid>
    <field name="vw_backup.event" type="pcre2">^restore_test_failed$</field>
    <description>Vaultwarden restore drill FAILED: $(vw_backup.message)</description>
  </rule>
</group>

<group name="vaultwarden,">
  <rule id="100780" level="0">
    <decoded_as>vaultwarden</decoded_as>
    <description>Vaultwarden log message</description>
  </rule>
  <rule id="100781" level="5">
    <if_sid>100780</if_sid>
    <match>Username or password is incorrect</match>
    <description>Vaultwarden failed login from $(srcip)</description>
    <group>authentication_failed,</group>
  </rule>
  <rule id="100782" level="10">
    <if_sid>100780</if_sid>
    <match>Invalid TOTP code</match>
    <description>Vaultwarden wrong 2FA code from $(srcip). The master password was correct.</description>
    <group>authentication_failed,</group>
  </rule>
  <rule id="100783" level="10" frequency="3" timeframe="300">
    <if_matched_sid>100781</if_matched_sid>
    <same_srcip />
    <description>Vaultwarden: 3 or more failed logins in 5 minutes from $(srcip)</description>
    <group>authentication_failures,</group>
  </rule>
</group>
XML
if [ "$ADD_R" -eq 1 ] || [ "$ADD_P" -eq 1 ]; then
    echo ''
    echo '<group name="vw_backup,">'
    if [ "$ADD_R" -eq 1 ]; then
        cat <<'XML'
  <rule id="100784" level="3">
    <if_sid>100230</if_sid>
    <srcip>10.10.50.206</srcip>
    <user>^****$</user>
    <description>Weekly Vaultwarden backup copy login to the R320 from VM 206 (expected)</description>
  </rule>
XML
    fi
    if [ "$ADD_P" -eq 1 ]; then
        cat <<'XML'
  <rule id="100785" level="3">
    <if_sid>100230</if_sid>
    <srcip>10.10.65.11</srcip>
    <user>^****$</user>
    <description>Weekly Vaultwarden backup pull login to VM 206 from the desktop (expected)</description>
  </rule>
XML
    fi
    echo '</group>'
fi
} >> "$RULES"
log "Decoder and rules appended"

PASS=0
WANT=0
check() {
    local want="$1" line="$2" out
    WANT=$((WANT + 1))
    out=$(printf '%s\n' "$line" | "$LOGTEST" 2>&1)
    if grep -q "id: '$want'" <<< "$out"; then
        log "PASS logtest $want"
        PASS=$((PASS + 1))
    else
        log "FAIL logtest $want"
        echo "$out" | tail -n 25 >> "$LOG_FILE"
    fi
}
ev() {
    printf '{"vw_backup": {"event": "%s", "message": "logtest check", "bundle": "", "host": "Vaultwarden-01"}}' "$1"
}
check 100771 "$(ev backup_ok)"
check 100772 "$(ev backup_failed)"
check 100773 "$(ev verify_failed)"
check 100774 "$(ev offsite_failed)"
check 100775 "$(ev stale)"
check 100776 "$(ev desktop_pull)"
check 100777 "$(ev update_available)"
check 100778 "$(ev restore_test_ok)"
check 100779 "$(ev restore_test_failed)"
FAIL_LINE='[2026-11-21 17:00:00.123][vaultwarden::api::identity][ERROR] Username or password is incorrect. Try again. IP: 10.10.65.11. Username: logtest@example.invalid.'
TOTP_LINE='[2026-11-21 17:00:00.123][vaultwarden::api::core::two_factor::authenticator][ERROR] Invalid TOTP code! Server time: 2026-11-21 23:00:00 UTC IP: 10.10.65.11'
check 100781 "$FAIL_LINE"
check 100782 "$TOTP_LINE"
WANT=$((WANT + 1))
OUT=$(printf '%s\n%s\n%s\n%s\n' "$FAIL_LINE" "$FAIL_LINE" "$FAIL_LINE" "$FAIL_LINE" | "$LOGTEST" 2>&1)
if grep -q "id: '100783'" <<< "$OUT"; then
    log "PASS logtest 100783 (repeated failed logins)"
    PASS=$((PASS + 1))
else
    log "FAIL logtest 100783"
    echo "$OUT" | tail -n 25 >> "$LOG_FILE"
fi
if grep -q "srcip: '10.10.65.11'" <<< "$(printf '%s\n' "$FAIL_LINE" | "$LOGTEST" 2>&1)"; then
    log "PASS decoder extracts srcip 10.10.65.11"
else
    log "WARNING: decoder did not show srcip 10.10.65.11 (check $LOG_FILE)"
fi
[ "$ADD_R" -eq 1 ] && check 100784 "$R320_LINE"
[ "$ADD_P" -eq 1 ] && check 100785 "$PULL_LINE"
if [ "$PASS" -ne "$WANT" ]; then
    restore "only $PASS of $WANT logtest checks passed (details in $LOG_FILE)"
else
    log "All $WANT logtest checks passed"
fi

if systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1 && sleep 15 && systemctl is-active --quiet wazuh-manager; then
    log "wazuh-manager restarted and active"
else
    restore "manager did not come back active"
fi
log "DONE. Log: $LOG_FILE"

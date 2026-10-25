#!/bin/bash
#
# Script:      add-wazuh-whodata-own-files.sh
# Author:      SteelByte
# Date:        2026-10-09
# Runs on:     VM 202 (Wazuh manager) only, as root (sudo bash)
# Purpose:     Make the "Wazuh's OWN files changed" push (rule 100405) say who
#              made the change. Switches the two monitoring lines for Wazuh's
#              own folders from real-time to who-data mode (real-time plus the
#              account behind the change, taken from the Linux audit service),
#              installs the audit plugin package who-data needs, and adds child
#              rule 100412, which pushes the same text plus "Changed by".
#              Rule 100405 itself is not edited. No other machine is touched.
# Safety:      Backs up both files, validates, and restores both on any
#              failure, including who-data not starting after the restart.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
CONF_FILE="/var/ossec/etc/ossec.conf"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BACKUP="/root/local_rules.xml.bak-${STAMP}"
CONF_BACKUP="/root/ossec.conf.bak-${STAMP}"
AUDIT_SNAPSHOT="/root/audit-rules-before-${STAMP}.txt"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
SYSCHECKD="/var/ossec/bin/wazuh-syscheckd"
LOG_FILE="/var/log/add-wazuh-whodata-own-files.log"
PARENT_ID="100405"
NEW_ID="100412"
KNOWN_CHILD="100554"
OLD_LINE_1='<directories realtime="yes">/var/ossec/etc/rules,/var/ossec/etc/decoders,/var/ossec/etc/lists,/var/ossec/integrations</directories>'
NEW_LINE_1='<directories whodata="yes">/var/ossec/etc/rules,/var/ossec/etc/decoders,/var/ossec/etc/lists,/var/ossec/integrations</directories>'
OLD_LINE_2='<directories realtime="yes" recursion_level="0">/var/ossec/etc</directories>'
NEW_LINE_2='<directories whodata="yes" recursion_level="0">/var/ossec/etc</directories>'
POLL_TRIES=60
POLL_SLEEP=10

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    if cp -p "$RULES_BACKUP" "$RULES_FILE" && cp -p "$CONF_BACKUP" "$CONF_FILE"; then
        log "OK: restored $RULES_FILE and $CONF_FILE from the backups"
    else
        log "ERROR: could not restore. Backups: $RULES_BACKUP and $CONF_BACKUP"
    fi
}

# ---------------- Pre-checks (nothing is changed in this section) ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this with sudo."
    exit 1
else
    log "START: add-wazuh-whodata-own-files.sh"
fi

if grep -q "rule id=\"${NEW_ID}\"" "$RULES_FILE"; then
    log "OK: rule $NEW_ID already exists. Nothing to do."
    exit 0
else
    log "OK: rule ID $NEW_ID is free"
fi

if grep -q "rule id=\"${PARENT_ID}\"" "$RULES_FILE"; then
    log "OK: parent rule $PARENT_ID found"
else
    log "ERROR: parent rule $PARENT_ID not found. Nothing was changed."
    exit 1
fi

OTHER_CHILDREN="$(awk -v p="$PARENT_ID" '/<rule id="/{match($0,/id="[0-9]+"/); id=substr($0,RSTART+4,RLENGTH-5)} /<if_sid>/ && index($0,p){print id}' "$RULES_FILE" | grep -v "^${KNOWN_CHILD}$" | tr '\n' ' ')"
if [ -n "$OTHER_CHILDREN" ]; then
    log "ERROR: rule $PARENT_ID has child rules this script does not know about: $OTHER_CHILDREN"
    log "ERROR: the new rule could outrank them. Nothing was changed. Send this output back."
    exit 1
else
    log "OK: the only existing child of $PARENT_ID is $KNOWN_CHILD (or none)"
fi

if [ "$(grep -c -F "$OLD_LINE_1" "$CONF_FILE")" -eq 1 ] && [ "$(grep -c -F "$OLD_LINE_2" "$CONF_FILE")" -eq 1 ]; then
    log "OK: both real-time lines for Wazuh's own folders found exactly once"
else
    log "ERROR: the two expected real-time lines were not each found exactly once in $CONF_FILE. Nothing was changed."
    exit 1
fi

if systemctl is-active --quiet auditd; then
    log "OK: auditd is active"
else
    log "ERROR: auditd is not active. Nothing was changed."
    exit 1
fi

if auditctl -s | grep -q '^enabled 2'; then
    log "ERROR: the audit rules are locked (immutable), so who-data cannot add its rule. Nothing was changed."
    exit 1
else
    log "OK: the audit rules are not locked"
fi

# ---------------- Back up ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP" && cp -p "$CONF_FILE" "$CONF_BACKUP" && auditctl -l > "$AUDIT_SNAPSHOT"; then
    log "OK: backed up to $RULES_BACKUP and $CONF_BACKUP"
    log "OK: audit rules before the change saved to $AUDIT_SNAPSHOT"
else
    log "ERROR: could not back up. Nothing was changed."
    exit 1
fi
AUDIT_BEFORE="$(wc -l < "$AUDIT_SNAPSHOT")"

# ---------------- Install the audit plugin package ----------------
log "Installing audispd-plugins. This needs internet access and can take a minute."
if DEBIAN_FRONTEND=noninteractive apt-get install -y audispd-plugins >> "$LOG_FILE" 2>&1; then
    log "OK: audispd-plugins installed"
else
    log "ERROR: could not install audispd-plugins. See $LOG_FILE. Wazuh was not changed."
    exit 1
fi

service auditd restart
sleep 3
if systemctl is-active --quiet auditd; then
    log "OK: auditd restarted and is active"
else
    log "ERROR: auditd did not come back up. Check: journalctl -u auditd. Wazuh was not changed."
    exit 1
fi

AUDIT_AFTER="$(auditctl -l | wc -l)"
if [ "$AUDIT_AFTER" -ge "$AUDIT_BEFORE" ]; then
    log "OK: audit rules loaded before $AUDIT_BEFORE, after $AUDIT_AFTER"
else
    log "ERROR: audit rules loaded before $AUDIT_BEFORE, after $AUDIT_AFTER. Some existing audit rules did not reload."
    log "ERROR: the earlier list is in $AUDIT_SNAPSHOT. Wazuh was not changed. Send this output back."
    exit 1
fi

# ---------------- Switch the two lines to who-data ----------------
if sed -i -e "s#${OLD_LINE_1}#${NEW_LINE_1}#" -e "s#${OLD_LINE_2}#${NEW_LINE_2}#" "$CONF_FILE" \
    && [ "$(grep -c -F "$NEW_LINE_1" "$CONF_FILE")" -eq 1 ] && [ "$(grep -c -F "$NEW_LINE_2" "$CONF_FILE")" -eq 1 ]; then
    log "OK: both lines switched from real-time to who-data in $CONF_FILE"
else
    log "ERROR: could not switch the lines in $CONF_FILE"
    restore
    exit 1
fi

# ---------------- Append the rule ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- Who changed Wazuh's own files, added 2026-10-09 by add-wazuh-whodata-own-files.sh.
     Same push as 100405 plus the account behind the change (who-data).
     audit_name is the account that logged in, effective_name is the account the
     change ran as. Changes with no login session (timers, services) carry no
     audit_name and stay on 100405. Threat intelligence list refreshes are left
     to rule 100554 (logged only). -->
<group name="local,syscheck,monitoring_health,">

  <rule id="100412" level="10">
    <if_sid>100405</if_sid>
    <field name="audit_name">\S</field>
    <field name="file" negate="yes">^/var/ossec/etc/lists/threat-intel/</field>
    <description>Wazuh: one of its OWN rule, decoder, configuration, or integration files was added, changed, or deleted: $(file) Changed by: $(audit_name), running as $(effective_name), with the program $(process_name).</description>
  </rule>

</group>
EOF_RULES
then
    log "OK: rule $NEW_ID appended to $RULES_FILE"
else
    log "ERROR: could not write to $RULES_FILE"
    restore
    exit 1
fi

# ---------------- Validate ----------------
if "$ANALYSISD" -t > /dev/null 2>&1; then
    log "OK: wazuh-analysisd -t accepted the rules"
else
    log "ERROR: wazuh-analysisd -t rejected the rules"
    restore
    exit 1
fi

if "$SYSCHECKD" -t > /dev/null 2>&1; then
    log "OK: wazuh-syscheckd -t accepted the file monitoring settings"
else
    log "ERROR: wazuh-syscheckd -t rejected the file monitoring settings"
    restore
    exit 1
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

# ---------------- Confirm who-data started ----------------
log "Waiting for who-data to add its audit rule (up to $((POLL_TRIES * POLL_SLEEP)) seconds)."
TRY=0
STARTED=0
while [ "$TRY" -lt "$POLL_TRIES" ]; do
    if auditctl -l | grep '/var/ossec/etc' | grep -q 'wazuh_fim'; then
        STARTED=1
        break
    else
        TRY=$((TRY + 1))
        sleep "$POLL_SLEEP"
    fi
done

if [ "$STARTED" -eq 1 ]; then
    log "OK: who-data audit rules are loaded:"
    auditctl -l | grep 'wazuh_fim' | tee -a "$LOG_FILE"
else
    log "ERROR: who-data did not add its audit rule. Restoring the backups and restarting."
    grep -i -E 'whodata|audit' /var/ossec/logs/ossec.log | tail -n 15 | tee -a "$LOG_FILE"
    restore
    systemctl restart wazuh-manager
    if systemctl is-active --quiet wazuh-manager; then
        log "OK: wazuh-manager is active again on the old files (real-time monitoring as before)"
    else
        log "ERROR: wazuh-manager is still down. Check: journalctl -u wazuh-manager"
    fi
    exit 1
fi

log "DONE: who-data is on for Wazuh's own folders and rule $NEW_ID is live. Rule $PARENT_ID is unchanged."
exit 0

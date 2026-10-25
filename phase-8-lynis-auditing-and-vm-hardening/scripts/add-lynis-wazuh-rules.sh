#!/bin/bash
#
# Script:   add-lynis-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-10
# Purpose:  Phase 8. Add the Wazuh rules that read the Lynis audit summary
#           lines written by lynis-audit.sh on each machine.
# Usage:    Run as root on VM 202 (the Wazuh manager):
#             bash add-lynis-wazuh-rules.sh check      read-only: are the rule numbers free
#             bash add-lynis-wazuh-rules.sh install    add the rules, test them, restart the manager
#             bash add-lynis-wazuh-rules.sh remove     put back the rule file from before install
# Notes:    install backs up local_rules.xml first. It then runs every sample
#           line through wazuh-logtest and compares the rule number and level
#           with what is expected. If any sample does not match, the backup
#           is put back and the manager is not restarted.
#           Rules 100520 to 100526. Level 10 and above send a push.
#

# ---------------- Variables ----------------
RULES_FILE="${RULES_FILE:-/var/ossec/etc/rules/local_rules.xml}"
LOGTEST="${LOGTEST:-/var/ossec/bin/wazuh-logtest}"
MANAGER_SERVICE="${MANAGER_SERVICE:-wazuh-manager}"
BACKUP_FILE="${RULES_FILE}.bak-lynis-$(date '+%Y%m%d-%H%M%S')"
LAST_BACKUP_NOTE="${LAST_BACKUP_NOTE:-/root/lynis-rules-last-backup}"
LOG_FILE="${LOG_FILE:-/var/log/lynis-wazuh-rules.log}"
FIRST_ID=100520
LAST_ID=100526
MARKER="STEELBYTE Lynis audit rules"
ACTION="$1"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

ids_in_use() {
    local id found=""
    for id in $(seq "$FIRST_ID" "$LAST_ID"); do
        if grep -q "id=\"$id\"" "$RULES_FILE"; then
            found="$found $id"
        fi
    done
    echo $found
}

# Arguments: expected rule number, expected level, sample line
check_sample() {
    local out got_id got_level
    out=$(echo "$3" | "$LOGTEST" 2>&1)
    got_id=$(echo "$out" | grep -m 1 "^[[:space:]]*id: '" | sed "s/.*id: '\([0-9]*\)'.*/\1/")
    got_level=$(echo "$out" | grep -m 1 "^[[:space:]]*level: '" | sed "s/.*level: '\([0-9]*\)'.*/\1/")
    if [ "$got_id" = "$1" ] && [ "$got_level" = "$2" ]; then
        log "  PASS: rule $1 at level $2"
        return 0
    fi
    log "  FAIL: expected rule $1 at level $2, got rule '${got_id:-none}' at level '${got_level:-none}'"
    return 1
}

run_samples() {
    local failed=0
    check_sample 100520 3 '{"lynis_audit":{"status":"ok","host":"vm","hardening_index":57,"baseline_index":57,"index_change":0,"warnings":3,"suggestions":43,"tests_done":241,"new_warning_count":0,"new_warnings":"","message":"No regression","time":"2026-10-09T22:22:44-0500"}}' || failed=1
    check_sample 100521 3 '{"lynis_audit":{"status":"baseline","host":"vm","hardening_index":57,"baseline_index":57,"index_change":0,"warnings":3,"suggestions":43,"tests_done":241,"new_warning_count":0,"new_warnings":"","message":"Baseline saved","time":"2026-10-09T22:21:50-0500"}}' || failed=1
    check_sample 100522 10 '{"lynis_audit":{"status":"regressed","host":"vm","hardening_index":57,"baseline_index":67,"index_change":-10,"warnings":3,"suggestions":43,"tests_done":241,"new_warning_count":0,"new_warnings":"","message":"Hardening index fell from 67 to 57","time":"2026-10-09T22:22:44-0500"}}' || failed=1
    check_sample 100523 10 '{"lynis_audit":{"status":"new_warning","host":"vm","hardening_index":57,"baseline_index":57,"index_change":0,"warnings":3,"suggestions":43,"tests_done":241,"new_warning_count":1,"new_warnings":"FIRE-4512","message":"New warning since the baseline: FIRE-4512","time":"2026-10-09T22:22:44-0500"}}' || failed=1
    check_sample 100524 10 '{"lynis_audit":{"status":"stale","host":"vm","hardening_index":0,"baseline_index":0,"index_change":0,"warnings":0,"suggestions":0,"tests_done":0,"new_warning_count":0,"new_warnings":"","message":"No Lynis audit has finished for 41 days","time":"2026-10-09T22:22:44-0500"}}' || failed=1
    check_sample 100525 10 '{"lynis_audit":{"status":"failed","host":"vm","hardening_index":0,"baseline_index":0,"index_change":0,"warnings":0,"suggestions":0,"tests_done":0,"new_warning_count":0,"new_warnings":"","message":"Lynis did not produce a report","time":"2026-10-09T22:22:55-0500"}}' || failed=1
    return "$failed"
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if [ ! -f "$RULES_FILE" ] || [ ! -x "$LOGTEST" ]; then
    echo "ERROR: $RULES_FILE or $LOGTEST is missing. This must run on the Wazuh manager. Nothing was changed."
    exit 1
fi

# ---------------- Check ----------------
if [ "$ACTION" = "check" ]; then
    USED=$(ids_in_use)
    if [ -n "$USED" ]; then
        echo "Rule numbers already in use: $USED"
    else
        echo "Rule numbers $FIRST_ID to $LAST_ID are free."
    fi
    grep -c "$MARKER" "$RULES_FILE" | sed 's/^/Marker lines already present: /'
    exit 0

# ---------------- Install ----------------
elif [ "$ACTION" = "install" ]; then
    USED=$(ids_in_use)
    if [ -n "$USED" ] || grep -q "$MARKER" "$RULES_FILE"; then
        log "ERROR: these rules, or rule numbers ${USED:-in this range}, are already in $RULES_FILE. Nothing was changed."
        exit 1
    fi
    if ! cp -p "$RULES_FILE" "$BACKUP_FILE"; then
        log "ERROR: could not back up $RULES_FILE. Nothing was changed."
        exit 1
    fi
    echo "$BACKUP_FILE" > "$LAST_BACKUP_NOTE"
    log "OK: backup saved as $BACKUP_FILE"

    cat >> "$RULES_FILE" << 'RULES_EOF'

<!-- STEELBYTE Lynis audit rules 100520 to 100526 (lynis-audit.sh) -->
<group name="local,lynis_audit,">

  <rule id="100520" level="3">
    <decoded_as>json</decoded_as>
    <field name="lynis_audit.status">\.+</field>
    <description>Lynis audit on $(lynis_audit.host): index $(lynis_audit.hardening_index), baseline $(lynis_audit.baseline_index), $(lynis_audit.warnings) warnings</description>
  </rule>

  <rule id="100521" level="3">
    <if_sid>100520</if_sid>
    <field name="lynis_audit.status">^baseline$</field>
    <description>Lynis baseline saved on $(lynis_audit.host): index $(lynis_audit.hardening_index), $(lynis_audit.warnings) warnings</description>
  </rule>

  <rule id="100522" level="10">
    <if_sid>100520</if_sid>
    <field name="lynis_audit.status">^regressed$</field>
    <description>Lynis: hardening score dropped on $(lynis_audit.host), from $(lynis_audit.baseline_index) to $(lynis_audit.hardening_index). New warnings: $(lynis_audit.new_warnings)</description>
  </rule>

  <rule id="100523" level="10">
    <if_sid>100520</if_sid>
    <field name="lynis_audit.status">^new_warning$</field>
    <description>Lynis: new warning on $(lynis_audit.host): $(lynis_audit.new_warnings). Index $(lynis_audit.hardening_index), baseline $(lynis_audit.baseline_index)</description>
  </rule>

  <rule id="100524" level="10">
    <if_sid>100520</if_sid>
    <field name="lynis_audit.status">^stale$</field>
    <description>Lynis: audit is not running on $(lynis_audit.host). $(lynis_audit.message)</description>
  </rule>

  <rule id="100525" level="10">
    <if_sid>100520</if_sid>
    <field name="lynis_audit.status">^failed$</field>
    <description>Lynis: audit failed on $(lynis_audit.host). $(lynis_audit.message)</description>
  </rule>

</group>
RULES_EOF
    log "OK: rules added. Testing each sample line."

    if run_samples; then
        log "OK: every sample matched."
    else
        cp -p "$BACKUP_FILE" "$RULES_FILE"
        log "ERROR: at least one sample did not match. The backup was put back and the manager was not restarted."
        exit 1
    fi

    systemctl restart "$MANAGER_SERVICE"
    sleep 10
    if systemctl is-active --quiet "$MANAGER_SERVICE"; then
        log "DONE install: rules $FIRST_ID to $LAST_ID are live."
        exit 0
    else
        cp -p "$BACKUP_FILE" "$RULES_FILE"
        systemctl restart "$MANAGER_SERVICE"
        log "ERROR: the manager did not come back with the new rules. The backup was put back and the manager restarted."
        exit 1
    fi

# ---------------- Remove ----------------
elif [ "$ACTION" = "remove" ]; then
    LAST_BACKUP=$(cat "$LAST_BACKUP_NOTE" 2>/dev/null)
    if [ -z "$LAST_BACKUP" ] || [ ! -f "$LAST_BACKUP" ]; then
        log "ERROR: no backup from an install was found. Nothing was changed."
        exit 1
    fi
    if ! grep -q "$MARKER" "$RULES_FILE"; then
        log "ERROR: these rules are not in $RULES_FILE. Nothing was changed."
        exit 1
    fi
    cp -p "$RULES_FILE" "${RULES_FILE}.before-remove-lynis"
    cp -p "$LAST_BACKUP" "$RULES_FILE"
    systemctl restart "$MANAGER_SERVICE"
    sleep 10
    if systemctl is-active --quiet "$MANAGER_SERVICE"; then
        log "DONE remove: $RULES_FILE is back to $LAST_BACKUP. Any rule added after that install is gone too, see ${RULES_FILE}.before-remove-lynis"
        exit 0
    else
        log "ERROR: the manager did not come back. Check: systemctl status $MANAGER_SERVICE"
        exit 1
    fi

else
    echo "Usage: bash $0 check | install | remove"
    exit 1
fi

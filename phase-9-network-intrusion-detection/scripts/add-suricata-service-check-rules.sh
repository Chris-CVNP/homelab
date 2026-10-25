#!/bin/bash
#
# Script:   add-suricata-service-check-rules.sh
# Author:   SteelByte
# Date:     2026-10-10
# Purpose:  Phase 9. Add the Wazuh rules for the five-minute Suricata service
#           check on VM 200, built the same way as the CrowdSec check (100403, 100404).
# Usage:    Run as root on VM 202 (the Wazuh manager):
#             bash add-suricata-service-check-rules.sh check      read-only: are the rule numbers free
#             bash add-suricata-service-check-rules.sh install    add the rules, test them, restart the manager
#             bash add-suricata-service-check-rules.sh remove     put back the rule file from before install
# Notes:    install backs up local_rules.xml first. It then runs every sample
#           line through wazuh-logtest and compares the rule number and level
#           with what is expected. If any sample does not match, the backup
#           is put back and the manager is not restarted.
#           Rules 100413 to 100414. Level 10 and above send a push.
#

# ---------------- Variables ----------------
RULES_FILE="${RULES_FILE:-/var/ossec/etc/rules/local_rules.xml}"
LOGTEST="${LOGTEST:-/var/ossec/bin/wazuh-logtest}"
MANAGER_SERVICE="${MANAGER_SERVICE:-wazuh-manager}"
BACKUP_FILE="${RULES_FILE}.bak-suricata-check-$(date '+%Y%m%d-%H%M%S')"
LAST_BACKUP_NOTE="${LAST_BACKUP_NOTE:-/root/suricata-check-rules-last-backup}"
LOG_FILE="${LOG_FILE:-/var/log/suricata-check-wazuh-rules.log}"
FIRST_ID=100413
LAST_ID=100414
MARKER="STEELBYTE Suricata service check rules"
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
    check_sample 100413 1 'ossec: output: '"'"'suricata-service'"'"': suricata active' || failed=1
    check_sample 100414 10 'ossec: output: '"'"'suricata-service'"'"': suricata inactive' || failed=1
    check_sample 100414 10 'ossec: output: '"'"'suricata-service'"'"': suricata failed' || failed=1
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

<!-- STEELBYTE Suricata service check rules 100413 to 100414 (Phase 9) -->
<group name="local,monitoring_health,suricata,">

  <rule id="100413" level="1">
    <if_sid>530</if_sid>
    <match>^ossec: output: 'suricata-service':</match>
    <description>Suricata service check result.</description>
  </rule>

  <rule id="100414" level="10" ignore="3600">
    <if_sid>100413</if_sid>
    <match type="pcre2"> (?!active$)\S+$</match>
    <description>Suricata: the network monitor on VM 200 is NOT RUNNING. Traffic to the DMZ host is not being inspected. One push per hour while it stays down.</description>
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
    cp -p "$RULES_FILE" "${RULES_FILE}.before-remove-suricata-check"
    cp -p "$LAST_BACKUP" "$RULES_FILE"
    systemctl restart "$MANAGER_SERVICE"
    sleep 10
    if systemctl is-active --quiet "$MANAGER_SERVICE"; then
        log "DONE remove: $RULES_FILE is back to $LAST_BACKUP. Any rule added after that install is gone too, see ${RULES_FILE}.before-remove-suricata-check"
        exit 0
    else
        log "ERROR: the manager did not come back. Check: systemctl status $MANAGER_SERVICE"
        exit 1
    fi

else
    echo "Usage: bash $0 check | install | remove"
    exit 1
fi

#!/bin/bash
#
# Script:   add-pfsense-suricata-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-10
# Purpose:  Phase 9. Add the Wazuh decoder and rules for Suricata alert lines
#           that pfSense forwards by syslog without a hostname.
# Usage:    Run as root on VM 202 (the Wazuh manager):
#             bash add-pfsense-suricata-wazuh-rules.sh check      read-only: are the rule numbers free
#             bash add-pfsense-suricata-wazuh-rules.sh install    add the rules, test them, restart the manager
#             bash add-pfsense-suricata-wazuh-rules.sh remove     put back the rule file from before install
# Notes:    install backs up local_rules.xml and local_decoder.xml first. It then runs every sample
#           line through wazuh-logtest and compares the rule number and level
#           with what is expected. If any sample does not match, the backup
#           is put back and the manager is not restarted.
#           Rules 100722 to 100724. Level 10 and above send a push.
#           Published copy: the level of the high priority rule is read from
#           a local file that is not in the repository (see
#           ids-site.conf.example). Public addresses and ports in the sample
#           lines are placeholders.
#

# ---------------- Variables ----------------
SITE_CONF="${SITE_CONF:-/root/ids-site.conf}"
if [ -f "$SITE_CONF" ]; then
    . "$SITE_CONF"
fi
RULES_FILE="${RULES_FILE:-/var/ossec/etc/rules/local_rules.xml}"
DECODER_FILE="${DECODER_FILE:-/var/ossec/etc/decoders/local_decoder.xml}"
LOGTEST="${LOGTEST:-/var/ossec/bin/wazuh-logtest}"
MANAGER_SERVICE="${MANAGER_SERVICE:-wazuh-manager}"
BACKUP_FILE="${RULES_FILE}.bak-pfsense-suricata-$(date '+%Y%m%d-%H%M%S')"
DECODER_BACKUP="${DECODER_FILE}.bak-pfsense-suricata-$(date '+%Y%m%d-%H%M%S')"
LAST_BACKUP_NOTE="${LAST_BACKUP_NOTE:-/root/pfsense-suricata-rules-last-backup}"
LOG_FILE="${LOG_FILE:-/var/log/pfsense-suricata-wazuh-rules.log}"
FIRST_ID=100722
LAST_ID=100724
MARKER="STEELBYTE pfSense Suricata"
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
    check_sample 100723 10 'Oct 10 12:27:08 suricata[40774]: [1:9000002:1] STEELBYTE TEST pfSense Suricata pipeline check [Classification: Misc activity] [Priority: 3] {TCP} 10.10.150.100:54740 -> 203.0.113.20:9999' || failed=1
    check_sample 100724 "$HIGH_LEVEL" 'Oct 10 12:30:00 suricata[40774]: [1:2024897:3] ET EXPLOIT sample high priority signature [Classification: Attempted Administrator Privilege Gain] [Priority: 1] {TCP} 203.0.113.9:44321 -> 10.10.150.100:9999' || failed=1
    check_sample 100722 3 'Oct 10 12:31:00 suricata[40774]: [1:2402000:7000] ET DROP Dshield Block Listed Source group 1 [Classification: Misc Attack] [Priority: 2] {TCP} 198.51.100.7:51000 -> 10.10.150.100:9999' || failed=1
    return "$failed"
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if [ ! -f "$RULES_FILE" ] || [ ! -f "$DECODER_FILE" ] || [ ! -x "$LOGTEST" ]; then
    echo "ERROR: $RULES_FILE or $LOGTEST is missing. This must run on the Wazuh manager. Nothing was changed."
    exit 1
fi

if ! echo "$HIGH_LEVEL" | grep -q '^[0-9]\{1,2\}$' || [ "$HIGH_LEVEL" -gt 15 ]; then
    echo "ERROR: HIGH_LEVEL must be set to a number from 0 to 15 in $SITE_CONF. See ids-site.conf.example. Nothing was changed."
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
    if [ -n "$USED" ] || grep -q "$MARKER" "$RULES_FILE" || grep -q "$MARKER" "$DECODER_FILE"; then
        log "ERROR: these rules, or rule numbers ${USED:-in this range}, are already in $RULES_FILE. Nothing was changed."
        exit 1
    fi
    if ! cp -p "$RULES_FILE" "$BACKUP_FILE" || ! cp -p "$DECODER_FILE" "$DECODER_BACKUP"; then
        log "ERROR: could not back up $RULES_FILE. Nothing was changed."
        exit 1
    fi
    echo "$BACKUP_FILE" > "$LAST_BACKUP_NOTE"
    echo "$DECODER_BACKUP" > "$LAST_BACKUP_NOTE.decoder"
    log "OK: backups saved as $BACKUP_FILE and $DECODER_BACKUP"

    cat >> "$DECODER_FILE" << 'DECODER_EOF'

<!-- STEELBYTE pfSense Suricata alert lines forwarded without a hostname, added 2026-10-10
     by add-pfsense-suricata-wazuh-rules.sh (Phase 9). Same approach as unbound-nohost.
     Wire format: Oct 10 12:27:08 suricata[40774]: [1:9000002:1] MESSAGE [Classification: X] [Priority: 3] {TCP} 10.10.150.100:54740 -> 203.0.113.20:9999 -->
<decoder name="suricata-nohost">
  <prematch>^suricata[\d+]: [\d+:\d+:\d+] </prematch>
</decoder>

<decoder name="suricata-nohost-alert">
  <parent>suricata-nohost</parent>
  <regex type="pcre2">\[(\d+):(\d+):\d+\] (.+?) \[Classification: ([^\]]*)\] \[Priority: (\d+)\] \{([^}]+)\} (\S+?):(\d+) -> (\S+?):(\d+)$</regex>
  <order>ids_gid, ids_sid, ids_signature, ids_class, ids_priority, protocol, srcip, srcport, dstip, dstport</order>
</decoder>
DECODER_EOF

    cat >> "$RULES_FILE" << 'RULES_EOF'

<!-- STEELBYTE pfSense Suricata rules 100722 to 100724 (Phase 9) -->
<group name="local,ids,suricata,pfsense,">

  <rule id="100722" level="3">
    <decoded_as>suricata-nohost</decoded_as>
    <description>pfSense Suricata alert: $(ids_signature). $(srcip) to $(dstip) port $(dstport)</description>
  </rule>

  <!-- Pipeline check: the test signature written for this lab. Sends a push. -->
  <rule id="100723" level="10">
    <if_sid>100722</if_sid>
    <field name="ids_sid">^9000002$</field>
    <description>pfSense Suricata pipeline test reached Wazuh: $(srcip) to $(dstip)</description>
  </rule>

  <!-- Highest priority. The level comes from HIGH_LEVEL in the site file. -->
  <rule id="100724" level="@HIGH_LEVEL@">
    <if_sid>100722</if_sid>
    <field name="ids_priority">^1$</field>
    <description>pfSense Suricata high priority: $(ids_signature). $(srcip) to $(dstip) port $(dstport)</description>
  </rule>

</group>
RULES_EOF
    sed -i "s/@HIGH_LEVEL@/$HIGH_LEVEL/" "$RULES_FILE"
    log "OK: decoder and rules added. Testing each sample line."

    if run_samples; then
        log "OK: every sample matched."
    else
        cp -p "$BACKUP_FILE" "$RULES_FILE"
        cp -p "$DECODER_BACKUP" "$DECODER_FILE"
        log "ERROR: at least one sample did not match. Both backups were put back and the manager was not restarted."
        exit 1
    fi

    systemctl restart "$MANAGER_SERVICE"
    sleep 10
    if systemctl is-active --quiet "$MANAGER_SERVICE"; then
        log "DONE install: rules $FIRST_ID to $LAST_ID are live."
        exit 0
    else
        cp -p "$BACKUP_FILE" "$RULES_FILE"
        cp -p "$DECODER_BACKUP" "$DECODER_FILE"
        systemctl restart "$MANAGER_SERVICE"
        log "ERROR: the manager did not come back with the new decoder and rules. Both backups were put back and the manager restarted."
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
    cp -p "$RULES_FILE" "${RULES_FILE}.before-remove-pfsense-suricata"
    cp -p "$LAST_BACKUP" "$RULES_FILE"
    LAST_DECODER=$(cat "$LAST_BACKUP_NOTE.decoder" 2>/dev/null)
    if [ -n "$LAST_DECODER" ] && [ -f "$LAST_DECODER" ]; then
        cp -p "$DECODER_FILE" "${DECODER_FILE}.before-remove-pfsense-suricata"
        cp -p "$LAST_DECODER" "$DECODER_FILE"
    fi
    systemctl restart "$MANAGER_SERVICE"
    sleep 10
    if systemctl is-active --quiet "$MANAGER_SERVICE"; then
        log "DONE remove: $RULES_FILE is back to $LAST_BACKUP. Any rule added after that install is gone too, see ${RULES_FILE}.before-remove-pfsense-suricata"
        exit 0
    else
        log "ERROR: the manager did not come back. Check: systemctl status $MANAGER_SERVICE"
        exit 1
    fi

else
    echo "Usage: bash $0 check | install | remove"
    exit 1
fi

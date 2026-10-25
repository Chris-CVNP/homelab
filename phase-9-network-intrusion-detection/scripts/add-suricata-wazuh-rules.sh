#!/bin/bash
#
# Script:   add-suricata-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-10
# Purpose:  Phase 9. Add Wazuh rules on top of the stock
#           Suricata rules (86600 to 86604) for alerts read from VM 200.
# Usage:    Run as root on VM 202 (the Wazuh manager):
#             bash add-suricata-wazuh-rules.sh check      read-only: are the rule numbers free
#             bash add-suricata-wazuh-rules.sh install    add the rules, test them, restart the manager
#             bash add-suricata-wazuh-rules.sh remove     put back the rule file from before install
# Notes:    install backs up local_rules.xml first. It then runs every sample
#           line through wazuh-logtest and compares the rule number and level
#           with what is expected. If any sample does not match, the backup
#           is put back and the manager is not restarted.
#           Rules 100720 to 100729. Level 10 and above send a push.
#           Published copy: the level of the high severity rule is read from
#           a local file that is not in the repository (see
#           ids-site.conf.example). Addresses, ports, and the marker in the
#           sample lines are placeholders.
#

# ---------------- Variables ----------------
SITE_CONF="${SITE_CONF:-/root/ids-site.conf}"
if [ -f "$SITE_CONF" ]; then
    . "$SITE_CONF"
fi
RULES_FILE="${RULES_FILE:-/var/ossec/etc/rules/local_rules.xml}"
LOGTEST="${LOGTEST:-/var/ossec/bin/wazuh-logtest}"
MANAGER_SERVICE="${MANAGER_SERVICE:-wazuh-manager}"
BACKUP_FILE="${RULES_FILE}.bak-suricata-$(date '+%Y%m%d-%H%M%S')"
LAST_BACKUP_NOTE="${LAST_BACKUP_NOTE:-/root/suricata-rules-last-backup}"
LOG_FILE="${LOG_FILE:-/var/log/suricata-wazuh-rules.log}"
FIRST_ID=100720
LAST_ID=100729
MARKER="STEELBYTE Suricata rules"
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
    check_sample 100720 10 '{"timestamp":"2026-10-09T22:35:37.623729-0500","flow_id":412082710377349,"in_iface":"lo","event_type":"alert","src_ip":"127.0.0.1","src_port":38802,"dest_ip":"127.0.0.1","dest_port":9999,"proto":"TCP","pkt_src":"wire/pcap","community_id":"1:thikLEqbooMG7hRdY2QcRAgpIz8=","tx_id":0,"alert":{"action":"allowed","gid":1,"signature_id":9000001,"rev":1,"signature":"STEELBYTE TEST Suricata to Wazuh pipeline check","category":"Misc activity","severity":3,"xff":"203.0.113.77"},"http":{"hostname":"127.0.0.1","http_port":9999,"url":"/?TEST-MARKER","http_user_agent":"curl","xff":"203.0.113.77","http_content_type":"text/html","http_method":"GET","protocol":"HTTP/1.1","status":200,"length":0},"app_proto":"http","direction":"to_server","flow":{"pkts_toserver":4,"pkts_toclient":3,"bytes_toserver":399,"bytes_toclient":391,"start":"2026-10-09T22:35:37.620233-0500","src_ip":"127.0.0.1","dest_ip":"127.0.0.1","src_port":38802,"dest_port":9999},"stream":1}' || failed=1
    check_sample 100721 "$HIGH_LEVEL" '{"timestamp":"2026-10-09T22:28:27.966471-0500","flow_id":1050555374125457,"in_iface":"lo","event_type":"alert","src_ip":"127.0.0.1","src_port":9999,"dest_ip":"127.0.0.1","dest_port":34410,"proto":"TCP","pkt_src":"wire/pcap","community_id":"1:fOTDerG3hE9tQgqUDQ6Pvck6INo=","alert":{"action":"allowed","gid":1,"signature_id":2000001,"rev":7,"signature":"ET EXPLOIT sample high severity signature","category":"Potentially Bad Traffic","severity":1,"xff":"203.0.113.77"},"http":{"hostname":"127.0.0.1","http_port":9999,"url":"/uid/index.html","http_user_agent":"curl","xff":"203.0.113.77","http_content_type":"text/html","http_method":"GET","protocol":"HTTP/1.1","status":200,"length":39},"files":[{"filename":"/uid/index.html","gaps":false,"state":"CLOSED","stored":false,"size":39,"tx_id":0}],"app_proto":"http","direction":"to_client","flow":{"pkts_toserver":5,"pkts_toclient":5,"bytes_toserver":460,"bytes_toclient":563,"start":"2026-10-09T22:28:27.965497-0500","src_ip":"127.0.0.1","dest_ip":"127.0.0.1","src_port":34410,"dest_port":9999},"stream":1}' || failed=1
    check_sample 86601 3 '{"timestamp":"2026-10-09T22:28:27.966471-0500","flow_id":1050555374125457,"in_iface":"lo","event_type":"alert","src_ip":"127.0.0.1","src_port":9999,"dest_ip":"127.0.0.1","dest_port":34410,"proto":"TCP","pkt_src":"wire/pcap","community_id":"1:fOTDerG3hE9tQgqUDQ6Pvck6INo=","alert":{"action":"allowed","gid":1,"signature_id":2100498,"rev":7,"signature":"GPL ATTACK_RESPONSE id check returned root","category":"Potentially Bad Traffic","severity":2,"xff":"203.0.113.77"},"http":{"hostname":"127.0.0.1","http_port":9999,"url":"/uid/index.html","http_user_agent":"curl","xff":"203.0.113.77","http_content_type":"text/html","http_method":"GET","protocol":"HTTP/1.1","status":200,"length":39},"files":[{"filename":"/uid/index.html","gaps":false,"state":"CLOSED","stored":false,"size":39,"tx_id":0}],"app_proto":"http","direction":"to_client","flow":{"pkts_toserver":5,"pkts_toclient":5,"bytes_toserver":460,"bytes_toclient":563,"start":"2026-10-09T22:28:27.965497-0500","src_ip":"127.0.0.1","dest_ip":"127.0.0.1","src_port":34410,"dest_port":9999},"stream":1}' || failed=1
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

<!-- STEELBYTE Suricata rules 100720 to 100729 (Phase 9) -->
<group name="local,ids,suricata,">

  <!-- Pipeline check: the test signature written for this lab. Sends a push. -->
  <rule id="100720" level="10">
    <if_sid>86601</if_sid>
    <field name="alert.signature_id">^9000001$</field>
    <description>Suricata pipeline test reached Wazuh: $(alert.signature)</description>
    <options>no_full_log</options>
  </rule>

  <!-- Highest severity. The level comes from HIGH_LEVEL in the site file. -->
  <rule id="100721" level="@HIGH_LEVEL@">
    <if_sid>86601</if_sid>
    <field name="alert.severity">^1$</field>
    <description>Suricata high severity: $(alert.signature). $(src_ip) to $(dest_ip) port $(dest_port). Client behind the proxy: $(http.xff)</description>
    <options>no_full_log</options>
  </rule>

</group>
RULES_EOF
    sed -i "s/@HIGH_LEVEL@/$HIGH_LEVEL/" "$RULES_FILE"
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
    cp -p "$RULES_FILE" "${RULES_FILE}.before-remove-suricata"
    cp -p "$LAST_BACKUP" "$RULES_FILE"
    systemctl restart "$MANAGER_SERVICE"
    sleep 10
    if systemctl is-active --quiet "$MANAGER_SERVICE"; then
        log "DONE remove: $RULES_FILE is back to $LAST_BACKUP. Any rule added after that install is gone too, see ${RULES_FILE}.before-remove-suricata"
        exit 0
    else
        log "ERROR: the manager did not come back. Check: systemctl status $MANAGER_SERVICE"
        exit 1
    fi

else
    echo "Usage: bash $0 check | install | remove"
    exit 1
fi

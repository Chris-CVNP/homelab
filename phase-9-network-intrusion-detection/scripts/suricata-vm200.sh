#!/bin/bash
#
# Script:   suricata-vm200.sh
# Author:   SteelByte
# Date:     2026-10-10
# Purpose:  Phase 9. Install Suricata on VM 200 as a detection-only network
#           monitor: it watches the VM's network card and its loopback (where
#           Caddy hands decrypted requests to Jellyfin), writes alerts to one
#           small file, and has the Wazuh agent ship that file.
# Usage:    Run as root on VM 200:
#             bash suricata-vm200.sh show      read-only: what is there now
#             bash suricata-vm200.sh install   install, configure, test, connect to Wazuh
#             bash suricata-vm200.sh test      send the harmless test request again
#             bash suricata-vm200.sh status    is it running, rules loaded, alerts so far
#             bash suricata-vm200.sh remove    stop it and take our configuration back out
# Notes:    Suricata here never blocks anything. It only writes alerts.
#           The packaged configuration file is changed by one added line; a
#           backup is kept. If Suricata's own configuration test fails, the
#           backup is put back and nothing is started.
#           remove leaves the packages installed but stopped and disabled.
#           Published copy: the machine name, the local service port, and the
#           test marker are read from a local file that is not in the
#           repository. See ids-site.conf.example.
#

# ---------------- Variables ----------------
SITE_CONF="${SITE_CONF:-/root/ids-site.conf}"
if [ -f "$SITE_CONF" ]; then
    . "$SITE_CONF"
fi
NIC_NAME="${NIC_NAME:-$(ip -o -4 route get 1.1.1.1 2>/dev/null | sed 's/.* dev \([^ ]*\) .*/\1/')}"
TEST_URL="${TEST_URL:-http://127.0.0.1:${SERVICE_PORT}/?${TEST_MARKER}}"
SURI_YAML="${SURI_YAML:-/etc/suricata/suricata.yaml}"
OUR_YAML="${OUR_YAML:-/etc/suricata/steelbyte.yaml}"
OUR_RULES="${OUR_RULES:-/etc/suricata/rules/steelbyte-local.rules}"
RULES_OUT="${RULES_OUT:-/var/lib/suricata/rules/suricata.rules}"
LOG_DIR="${LOG_DIR:-/var/log/suricata}"
ALERT_FILE="$LOG_DIR/eve-alerts.json"
AGENT_CONF="${AGENT_CONF:-/var/ossec/etc/ossec.conf}"
CRON_FILE="${CRON_FILE:-/etc/cron.d/steelbyte-suricata-update}"
STATE_DIR="${STATE_DIR:-/root/suricata-vm200-state}"
LOG_FILE="${LOG_FILE:-/var/log/suricata-vm200-install.log}"
START_WAIT="${START_WAIT:-240}"
MARK_BEGIN="<!-- SteelByte Suricata alerts (suricata-vm200.sh) BEGIN -->"
MARK_END="<!-- SteelByte Suricata alerts (suricata-vm200.sh) END -->"
ACTION="$1"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

write_our_yaml() {
    cat > "$OUR_YAML" << EOF
%YAML 1.1
---
# SteelByte Phase 9 additions for VM 200 (suricata-vm200.sh).
# Loaded by one "include:" line at the end of suricata.yaml.

af-packet:
  - interface: $NIC_NAME
    cluster-id: 99
    cluster-type: cluster_flow
    defrag: yes
    tpacket-v3: yes
    block-size: 262144
  # Loopback carries the decrypted traffic between Caddy and Jellyfin.
  # Its packet size limit is 65536, so it needs tpacket-v3 with a large
  # block size, and loopback checksums are never filled in.
  - interface: lo
    cluster-id: 98
    cluster-type: cluster_flow
    defrag: yes
    checksum-checks: no
    tpacket-v3: yes
    block-size: 262144

outputs:
  - fast:
      enabled: yes
      filename: fast.log
  # Alerts only. This is the file the Wazuh agent reads.
  - eve-log:
      enabled: yes
      filetype: regular
      filename: eve-alerts.json
      community-id: true
      xff:
        enabled: yes
        mode: extra-data
        deployment: reverse
        header: X-Forwarded-For
      types:
        - alert:
            payload: no
            payload-printable: yes
            packet: no
            metadata: yes
            http-body: no
            tagged-packets: no
  - stats:
      enabled: yes
      filename: stats.log
      append: no
      totals: yes
      threads: no

rule-files:
  - suricata.rules
  - $OUR_RULES
EOF
}

write_our_rules() {
    mkdir -p "$(dirname "$OUR_RULES")"
    cat > "$OUR_RULES" << EOF
# SteelByte local Suricata rules (Phase 9). Signature IDs 9000001 to 9000099.
# 9000001: pipeline check. A harmless marker in a web address. Wazuh rule 100720 pushes on it.
alert http any any -> any any (msg:"STEELBYTE TEST Suricata to Wazuh pipeline check"; flow:established,to_server; http.uri; content:"$TEST_MARKER"; classtype:misc-activity; sid:9000001; rev:1;)
EOF
}

send_test() {
    local before after
    before=$(grep -c '"signature_id":9000001' "$ALERT_FILE" 2>/dev/null)
    curl -s -o /dev/null -m 10 "$TEST_URL"
    sleep 6
    after=$(grep -c '"signature_id":9000001' "$ALERT_FILE" 2>/dev/null)
    [ "${after:-0}" -gt "${before:-0}" ]
}

unconfigure() {
    systemctl stop suricata >> "$LOG_FILE" 2>&1
    if [ -f "$STATE_DIR/suricata.yaml.before" ]; then
        cp -p "$STATE_DIR/suricata.yaml.before" "$SURI_YAML"
    fi
    rm -f "$OUR_YAML" "$OUR_RULES" "$CRON_FILE"
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if [ -z "$EXPECTED_HOST" ] || [ -z "$SERVICE_PORT" ] || [ -z "$TEST_MARKER" ]; then
    echo "ERROR: EXPECTED_HOST, SERVICE_PORT, and TEST_MARKER must be set in $SITE_CONF. See ids-site.conf.example. Nothing was changed."
    exit 1
fi

if ! echo "$TEST_MARKER" | grep -q '^[A-Za-z0-9-]\{8,\}$'; then
    echo "ERROR: TEST_MARKER must be at least 8 letters, digits, or hyphens. Nothing was changed."
    exit 1
fi

if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi

mkdir -p "$STATE_DIR"

# ---------------- Show ----------------
if [ "$ACTION" = "show" ]; then
    echo "== network card that would be watched: ${NIC_NAME:-NOT FOUND}"
    echo "== suricata package"; dpkg -l suricata suricata-update 2>/dev/null | awk '/^ii|^rc/{print "   "$1, $2, $3}'
    echo "== already set up by this script: $([ -f "$STATE_DIR/installed" ] && echo yes || echo no)"
    echo "== test target answers"; curl -s -o /dev/null -m 5 -w '   %{http_code}\n' "$TEST_URL"
    echo "== wazuh agent"; systemctl is-active wazuh-agent 2>&1
    echo "== memory"; free -h | sed -n '2p'
    exit 0

# ---------------- Install ----------------
elif [ "$ACTION" = "install" ]; then
    if [ -f "$STATE_DIR/installed" ]; then
        log "ERROR: already set up on this machine. Use remove first. Nothing was changed."
        exit 1
    fi
    if [ -z "$NIC_NAME" ] || ! ip link show "$NIC_NAME" > /dev/null 2>&1; then
        log "ERROR: could not find the network card. Nothing was changed."
        exit 1
    fi

    log "STEP 1 of 7: installing Suricata from this machine's own package source."
    if ! DEBIAN_FRONTEND=noninteractive apt-get install -y suricata suricata-update >> "$LOG_FILE" 2>&1; then
        log "ERROR: the package install failed. Nothing else was changed. See $LOG_FILE"
        exit 1
    fi
    systemctl stop suricata >> "$LOG_FILE" 2>&1
    log "OK: installed ($(suricata -V 2>/dev/null | head -n 1))."

    log "STEP 2 of 7: fetching the Emerging Threats Open rule set."
    suricata-update >> "$LOG_FILE" 2>&1
    RULE_COUNT=$(grep -c '^alert' "$RULES_OUT" 2>/dev/null)
    if [ "${RULE_COUNT:-0}" -lt 5000 ]; then
        log "WARNING: only ${RULE_COUNT:-0} rules were loaded, so the download did not work. Continuing with what is there. The test signature does not depend on it."
    else
        log "OK: $RULE_COUNT rules ready."
    fi

    log "STEP 3 of 7: writing our configuration (network card $NIC_NAME, plus loopback)."
    cp -p "$SURI_YAML" "$STATE_DIR/suricata.yaml.before"
    write_our_yaml
    write_our_rules
    if ! grep -q "^include: $OUR_YAML" "$SURI_YAML"; then
        printf '\n# SteelByte Phase 9 (suricata-vm200.sh)\ninclude: %s\n' "$OUR_YAML" >> "$SURI_YAML"
    fi

    log "STEP 4 of 7: Suricata's own configuration test. This loads every rule and can take a minute."
    if ! suricata -T -c "$SURI_YAML" >> "$LOG_FILE" 2>&1; then
        unconfigure
        log "ERROR: the configuration test failed. The original configuration was put back and Suricata was not started. See $LOG_FILE"
        exit 1
    fi
    log "OK: configuration test passed."

    log "STEP 5 of 7: starting Suricata."
    : > "$LOG_DIR/suricata.log" 2>/dev/null
    systemctl enable suricata >> "$LOG_FILE" 2>&1
    systemctl restart suricata >> "$LOG_FILE" 2>&1
    WAITED=0
    while [ "$WAITED" -lt "$START_WAIT" ] && ! grep -q -i 'engine started' "$LOG_DIR/suricata.log" 2>/dev/null; do
        sleep 5
        WAITED=$(( WAITED + 5 ))
    done
    if ! grep -q -i 'engine started' "$LOG_DIR/suricata.log" 2>/dev/null || ! systemctl is-active --quiet suricata; then
        grep -i 'error' "$LOG_DIR/suricata.log" 2>/dev/null | tail -n 5 | tee -a "$LOG_FILE"
        unconfigure
        systemctl disable suricata >> "$LOG_FILE" 2>&1
        log "ERROR: Suricata did not start. The original configuration was put back and it was left stopped."
        exit 1
    fi
    log "OK: Suricata is running (started after about $WAITED seconds)."

    log "STEP 6 of 7: local test, one harmless request with the marker."
    if send_test; then
        log "OK: the test alert was written to $ALERT_FILE."
    else
        log "ERROR: the test request did not produce an alert. Suricata was left running so it can be looked at. Wazuh was NOT connected. Paste the output of: bash $0 status"
        exit 1
    fi

    log "STEP 7 of 7: telling the Wazuh agent to read the alert file, and scheduling the daily rule update."
    if [ -f "$AGENT_CONF" ]; then
        if grep -q "$ALERT_FILE" "$AGENT_CONF"; then
            log "OK: the Wazuh agent already reads $ALERT_FILE."
        else
            cp -p "$AGENT_CONF" "$STATE_DIR/ossec.conf.before"
            cat >> "$AGENT_CONF" << EOF

$MARK_BEGIN
<ossec_config>
  <localfile>
    <log_format>json</log_format>
    <location>$ALERT_FILE</location>
  </localfile>
</ossec_config>
$MARK_END
EOF
            systemctl restart wazuh-agent
            sleep 5
            if systemctl is-active --quiet wazuh-agent; then
                log "OK: wazuh-agent now reads $ALERT_FILE."
            else
                cp -p "$STATE_DIR/ossec.conf.before" "$AGENT_CONF"
                systemctl restart wazuh-agent
                log "ERROR: wazuh-agent did not come back with the new entry. Its old file was restored. Suricata is running but not connected to Wazuh."
                exit 1
            fi
        fi
    else
        log "NOTE: no Wazuh agent found here. Suricata is running, nothing ships the alerts."
    fi
    printf '# SteelByte Phase 9 (suricata-vm200.sh): daily rule update, then reload without a restart.\n17 4 * * * root suricata-update -q > /dev/null 2>&1 && systemctl reload suricata\n' > "$CRON_FILE"
    chmod 644 "$CRON_FILE"
    date +%s > "$STATE_DIR/installed"
    log "DONE install. Suricata is running in detection-only mode on $NIC_NAME and loopback."
    exit 0

# ---------------- Test ----------------
elif [ "$ACTION" = "test" ]; then
    if send_test; then
        log "TEST OK: the marker request produced an alert."
        grep '"signature_id":9000001' "$ALERT_FILE" | tail -n 1 | cut -c1-300
        exit 0
    fi
    log "TEST FAILED: no alert for the marker request."
    exit 1

# ---------------- Status ----------------
elif [ "$ACTION" = "status" ]; then
    echo "== service: $(systemctl is-active suricata 2>&1), starts at boot: $(systemctl is-enabled suricata 2>&1)"
    echo "== rules loaded"; grep -i 'rules successfully loaded' "$LOG_DIR/suricata.log" 2>/dev/null | tail -n 1 | cut -c1-160
    echo "== memory used by suricata"; ps -o rss= -C Suricata-Main 2>/dev/null | awk '{printf "   %d MB\n", $1/1024}'; ps -o rss= -C suricata 2>/dev/null | awk '{printf "   %d MB\n", $1/1024}'
    echo "== packets seen and dropped"; grep -E 'capture.kernel_packets|capture.kernel_drops' "$LOG_DIR/stats.log" 2>/dev/null | tail -n 2
    echo "== alerts so far: $(wc -l < "$ALERT_FILE" 2>/dev/null)"
    echo "== alerts by signature"; grep -o '"signature":"[^"]*"' "$ALERT_FILE" 2>/dev/null | sort | uniq -c | sort -rn | head -n 15
    echo "== errors in the suricata log"; grep -i -c 'error' "$LOG_DIR/suricata.log" 2>/dev/null; grep -i 'error' "$LOG_DIR/suricata.log" 2>/dev/null | tail -n 3 | cut -c1-200
    exit 0

# ---------------- Remove ----------------
elif [ "$ACTION" = "remove" ]; then
    if [ ! -f "$STATE_DIR/suricata.yaml.before" ]; then
        log "ERROR: nothing from an install was found. Nothing was changed."
        exit 1
    fi
    unconfigure
    systemctl disable suricata >> "$LOG_FILE" 2>&1
    if [ -f "$AGENT_CONF" ] && grep -q "$MARK_BEGIN" "$AGENT_CONF"; then
        cp -p "$AGENT_CONF" "$STATE_DIR/ossec.conf.before-remove"
        sed -i "/$MARK_BEGIN/,/$MARK_END/d" "$AGENT_CONF"
        # Drop the blank line that was added in front of the block.
        [ -z "$(tail -n 1 "$AGENT_CONF")" ] && sed -i '$ d' "$AGENT_CONF"
        systemctl restart wazuh-agent
        sleep 5
        systemctl is-active --quiet wazuh-agent || { cp -p "$STATE_DIR/ossec.conf.before-remove" "$AGENT_CONF"; systemctl restart wazuh-agent; log "WARNING: the agent did not restart cleanly, its file was put back as it was."; }
    fi
    rm -f "$STATE_DIR/installed"
    log "REMOVED: Suricata is stopped and disabled, its configuration is the packaged one again, and the Wazuh agent no longer reads the alert file. The packages are still installed."
    exit 0

else
    echo "Usage: bash $0 show | install | test | status | remove"
    exit 1
fi

#!/bin/bash
#
# Script:   observe-r320-guests-v1-20261108.sh
# Author:   SteelByte
# Date:     2026-11-08
# Purpose:  Observation stage of the per-guest firewalls on the R320.
#           Turns on the Proxmox firewall for VM 200 (Jellyfin/Caddy),
#           VM 201 (GLPI) and VM 202 (Wazuh) with policy ACCEPT, so nothing
#           is blocked, and logs every new inbound connection to
#           /var/log/pve-firewall.log. Known high-volume traffic is accepted
#           without logging: public web to Caddy on VM 200 and syslog from
#           pfSense and the switch to VM 202. Raises the log rate limit from
#           1/second (burst 5) so sources are not missed. Tests GLPI and Wazuh
#           from the R320 and restores everything if a check fails.
# Usage:    bash /root/observe-r320-guests-v1-20261108.sh   (root on the R320)
#           Manual undo: bash /root/r320-observe-revert.sh
#

# ---------------- Variables ----------------
EXPECTED_HOST="STEELBYTE-R320"
FW_DIR="/etc/pve/firewall"
CLUSTER_FW="${FW_DIR}/cluster.fw"
STAMP="$(date '+%Y%m%d-%H%M%S')"
CLUSTER_BAK="/root/cluster.fw.bak-${STAMP}"
REVERT_SCRIPT="/root/r320-observe-revert.sh"
FW_LOG="/var/log/pve-firewall.log"
GUESTS="200 201 202"
LOG_FILE="/var/log/observe-r320-guests.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore_and_exit() {
    log "ERROR: $1"
    bash "$REVERT_SCRIPT"
    log "ROLLBACK: guest firewall files removed and cluster.fw put back from $CLUSTER_BAK"
    exit 1
}

port_open() {
    timeout 5 bash -c "</dev/tcp/$1/$2" 2>/dev/null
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
if [ "$(tr -d '[:space:]' < "$CLUSTER_FW" 2>/dev/null)" != "[OPTIONS]enable:1" ]; then
    log "ERROR: $CLUSTER_FW is not the file the enable script wrote. Nothing was changed."
    exit 1
fi
for ID in $GUESTS; do
    if [ -e "${FW_DIR}/${ID}.fw" ]; then
        log "ERROR: ${FW_DIR}/${ID}.fw already exists. Nothing was changed."
        exit 1
    fi
    if ! qm config "$ID" | grep -qE '^net0:.*firewall=1'; then
        log "ERROR: VM $ID net0 does not have firewall=1. Nothing was changed."
        exit 1
    fi
done
if ! port_open 10.10.50.201 443 || ! port_open 10.10.50.202 443 || ! port_open 10.10.50.202 ****; then
    log "ERROR: GLPI 443 or Wazuh 443/1514 is not reachable from the R320 BEFORE any change. Nothing was changed."
    exit 1
fi

# ---------------- Backup and revert helper ----------------
if cp "$CLUSTER_FW" "$CLUSTER_BAK"; then
    log "OK: backup saved to $CLUSTER_BAK"
else
    log "ERROR: could not back up $CLUSTER_FW. Nothing was changed."
    exit 1
fi
cat > "$REVERT_SCRIPT" <<REV
#!/bin/bash
# Undoes observe-r320-guests-v1-20261108.sh
rm -f ${FW_DIR}/200.fw ${FW_DIR}/201.fw ${FW_DIR}/202.fw
cat "$CLUSTER_BAK" > "$CLUSTER_FW"
echo "\$(date '+%Y-%m-%d %H:%M:%S') REVERT: guest firewall files removed, cluster.fw restored" >> "$LOG_FILE"
REV
chmod 700 "$REVERT_SCRIPT"

# ---------------- Write configs ----------------
printf '[OPTIONS]\n\nenable: 1\nlog_ratelimit: enable=1,rate=10/second,burst=50\n' > "$CLUSTER_FW" \
    || restore_and_exit "could not write $CLUSTER_FW"
log "OK: log rate limit raised to 10/second, burst 50"

cat > "${FW_DIR}/200.fw" <<'F200' || restore_and_exit "could not write 200.fw"
[OPTIONS]
enable: 1
policy_in: ACCEPT
policy_out: ACCEPT

[RULES]
IN ACCEPT -p tcp -dport ****,**** -log nolog # Caddy public web (port forward)
IN ACCEPT -p udp -dport **** -log nolog # Caddy HTTP/3
IN ACCEPT -log info # OBSERVE: log every other new inbound connection
F200

cat > "${FW_DIR}/201.fw" <<'F201' || restore_and_exit "could not write 201.fw"
[OPTIONS]
enable: 1
policy_in: ACCEPT
policy_out: ACCEPT

[RULES]
IN ACCEPT -log info # OBSERVE: log every new inbound connection
F201

cat > "${FW_DIR}/202.fw" <<'F202' || restore_and_exit "could not write 202.fw"
[OPTIONS]
enable: 1
policy_in: ACCEPT
policy_out: ACCEPT

[RULES]
IN ACCEPT -source 10.10.50.1 -p udp -dport 514 -log nolog # Syslog from pfSense
IN ACCEPT -source 10.10.20.2 -p udp -dport 514 -log nolog # Syslog from the 3850 switch
IN ACCEPT -log info # OBSERVE: log every other new inbound connection
F202
log "OK: wrote 200.fw, 201.fw and 202.fw (policy ACCEPT, observe mode)"

# ---------------- Verify rules loaded ----------------
LOADED=0
for i in $(seq 1 30); do
    SAVE="$(iptables-save 2>/dev/null)"
    if echo "$SAVE" | grep -q ':200:6:tap200i0-IN: ACCEPT' \
       && echo "$SAVE" | grep -q ':201:6:tap201i0-IN: ACCEPT' \
       && echo "$SAVE" | grep -q ':202:6:tap202i0-IN: ACCEPT' \
       && echo "$SAVE" | grep -q -- '--limit 10/sec --limit-burst 50'; then
        LOADED=1
        break
    fi
    sleep 1
done
[ "$LOADED" -eq 1 ] || restore_and_exit "observe rules did not load within 30 seconds"
log "OK: observe rules are loaded for VMs 200, 201 and 202"

# ---------------- Verify services and logging ----------------
port_open 10.10.50.201 443  || restore_and_exit "GLPI 443 is not reachable after the change"
port_open 10.10.50.202 443  || restore_and_exit "Wazuh dashboard 443 is not reachable after the change"
port_open 10.10.50.202 **** || restore_and_exit "Wazuh agent port **** is not reachable after the change"
log "OK: GLPI 443, Wazuh 443 and **** still answer from the R320"
sleep 3
if grep -qE '^201 6 tap201i0-IN .*SRC=10\.10\.50\.10 .*DPT=443 ' "$FW_LOG" \
   && grep -qE '^202 6 tap202i0-IN .*SRC=10\.10\.50\.10 .*DPT=1514 ' "$FW_LOG"; then
    log "OK: test connections were logged in $FW_LOG"
else
    restore_and_exit "test connections did not show up in $FW_LOG"
fi
log "DONE: observe mode is on for VMs 200, 201 and 202. Nothing is blocked."
exit 0

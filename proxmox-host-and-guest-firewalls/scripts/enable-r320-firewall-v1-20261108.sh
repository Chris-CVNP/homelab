#!/bin/bash
#
# Script:   enable-r320-firewall-v1-20261108.sh
# Author:   SteelByte
# Date:     2026-11-08
# Purpose:  Turn on the Proxmox firewall on the R320 with host rules that
#           match the R730: SSH and web UI only from the office network,
#           the laptop and phone over WireGuard, plus SSH from VM 204 for
#           the library push. Everything else inbound to the R320 is dropped
#           and logged. Guests are not filtered by this step (no guest has
#           a firewall config yet, so their traffic is still accepted).
#           A revert timer removes both files after 5 minutes unless a NEW
#           SSH login from the desktop confirms the rules work.
# Usage:    bash /root/enable-r320-firewall-v1-20261108.sh   (root on the R320)
#

# ---------------- Variables ----------------
EXPECTED_HOST="STEELBYTE-R320"
NODE="$(hostname)"
CLUSTER_FW="/etc/pve/firewall/cluster.fw"
HOST_FW="/etc/pve/nodes/${NODE}/host.fw"
REVERT_SCRIPT="/root/r320-fw-revert.sh"
REVERT_UNIT="r320-fw-revert"
REVERT_SECONDS=300
LOG_FILE="/var/log/enable-r320-firewall.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

revert_now() {
    log "ERROR: $1"
    bash "$REVERT_SCRIPT"
    systemctl stop "${REVERT_UNIT}.timer" > /dev/null 2>&1
    log "ROLLBACK: firewall files removed, the R320 is back to firewall disabled."
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ "$NODE" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $NODE, not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if [ ! -d "/etc/pve/nodes/${NODE}" ]; then
    log "ERROR: /etc/pve/nodes/${NODE} does not exist. Nothing was changed."
    exit 1
fi
if [ -e "$CLUSTER_FW" ] || [ -e "$HOST_FW" ]; then
    log "ERROR: $CLUSTER_FW or $HOST_FW already exists. Nothing was changed."
    exit 1
fi
if systemctl list-units --all --no-legend "${REVERT_UNIT}.*" | grep -q .; then
    log "ERROR: a ${REVERT_UNIT} unit already exists. Nothing was changed."
    exit 1
fi

# ---------------- Revert helper and timer ----------------
cat > "$REVERT_SCRIPT" <<REV
#!/bin/bash
# Removes the firewall files written by enable-r320-firewall-v1-20261108.sh
rm -f "$CLUSTER_FW" "$HOST_FW"
echo "\$(date '+%Y-%m-%d %H:%M:%S') REVERT: firewall files removed" >> "$LOG_FILE"
REV
chmod 700 "$REVERT_SCRIPT"
if systemd-run --unit="$REVERT_UNIT" --on-active="$REVERT_SECONDS" --timer-property=AccuracySec=1s /bin/bash "$REVERT_SCRIPT" > /dev/null 2>&1; then
    log "OK: revert timer armed, firewall turns off in $REVERT_SECONDS seconds unless confirmed."
else
    log "ERROR: could not arm the revert timer. Nothing was changed."
    exit 1
fi

# ---------------- Write rules ----------------
if ! cat > "$HOST_FW" <<'HFW'
[OPTIONS]

log_level_in: info
tcp_flags_log_level: info

[RULES]

IN ACCEPT -p icmp -log nolog # Ping
IN ACCEPT -source 10.10.65.0/24 -p tcp -dport 22 -log info # SSH from the office network
IN ACCEPT -source 10.10.65.0/24 -p tcp -dport **** -log info # Web UI from the office network
IN ACCEPT -source 10.10.55.2 -p tcp -dport 22 -log info # SSH from the laptop over WireGuard
IN ACCEPT -source 10.10.55.2 -p tcp -dport **** -log info # Web UI from the laptop over WireGuard
IN ACCEPT -source 10.10.55.4 -p tcp -dport 22 -log info # SSH from the phone over WireGuard
IN ACCEPT -source 10.10.55.4 -p tcp -dport **** -log info # Web UI from the phone over WireGuard
IN ACCEPT -source 10.10.50.204 -p tcp -dport 22 -log info # Library push from VM 204 RipEncode-01
IN DROP -log info # Log inbound drops
HFW
then
    revert_now "could not write $HOST_FW"
fi
log "OK: wrote $HOST_FW"

if ! printf '[OPTIONS]\n\nenable: 1\n' > "$CLUSTER_FW"; then
    revert_now "could not write $CLUSTER_FW"
fi
log "OK: wrote $CLUSTER_FW (datacenter firewall enabled)"

# ---------------- Verify ----------------
LOADED=0
for i in $(seq 1 30); do
    if [ "$(iptables-save 2>/dev/null | grep -cE -- '^-A PVEFW-HOST-IN -s 10\.10\.(65\.0/24|55\.2/32|55\.4/32|50\.204/32) .*--dport (22|****) .*-j RETURN')" -eq 7 ] \
       && iptables-save 2>/dev/null | grep -qE -- '^-A PVEFW-HOST-IN .*-j DROP'; then
        LOADED=1
        break
    fi
    sleep 1
done
if [ "$LOADED" -ne 1 ]; then
    revert_now "rules did not load within 30 seconds"
fi
STATUS="$(pve-firewall status 2>&1)"
if echo "$STATUS" | grep -q 'enabled/running'; then
    log "OK: pve-firewall reports: $STATUS"
else
    revert_now "pve-firewall status is: $STATUS"
fi
log "LOADED: rules are live. Confirm from a NEW desktop SSH login within $REVERT_SECONDS seconds or they are removed."
exit 0

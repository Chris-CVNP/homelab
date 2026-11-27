#!/bin/bash
#
# Script:   observe-r730-guests-v1-20261108.sh
# Author:   SteelByte
# Date:     2026-11-08
# Purpose:  Observation stage of the per-guest firewalls on the R730.
#           Turns on the Proxmox firewall for VM 204 (RipEncode-01) and
#           VM 203 (FreePBX-01) with policy ACCEPT, so nothing is blocked,
#           and logs every new inbound connection to /var/log/pve-firewall.log.
#           Sets firewall=1 on a NIC that has it off (applied live: Proxmox
#           re-plugs the tap into a firewall bridge, the guest link stays up).
#           Raises the log rate limit from 1/second (burst 5). Tests both VMs
#           from the R730 and restores everything if a check fails.
# Usage:    bash /root/observe-r730-guests-v1-20261108.sh   (root on the R730)
#           Manual undo: bash /root/r730-observe-revert.sh
#

# ---------------- Variables ----------------
EXPECTED_HOST="****-hv01"
FW_DIR="/etc/pve/firewall"
CLUSTER_FW="${FW_DIR}/cluster.fw"
STAMP="$(date '+%Y%m%d-%H%M%S')"
CLUSTER_BAK="/root/cluster.fw.bak-${STAMP}"
NET_BAK="/root/r730-observe-net0-${STAMP}.txt"
REVERT_SCRIPT="/root/r730-observe-revert.sh"
FW_LOG="/var/log/pve-firewall.log"
GUESTS="204 203"
EXPECTED_CLUSTER="[OPTIONS]enable:1policy_forward:DROP[RULES]INACCEPT-picmp-lognolog"
LOG_FILE="/var/log/observe-r730-guests.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore_and_exit() {
    log "ERROR: $1"
    bash "$REVERT_SCRIPT"
    log "ROLLBACK: guest firewall files removed, NIC settings and cluster.fw put back"
    exit 1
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
if [ "$(tr -d '[:space:]' < "$CLUSTER_FW" 2>/dev/null)" != "$EXPECTED_CLUSTER" ]; then
    log "ERROR: $CLUSTER_FW is not what was checked on 2026-11-08. Nothing was changed."
    exit 1
fi
for ID in $GUESTS; do
    if [ -e "${FW_DIR}/${ID}.fw" ]; then
        log "ERROR: ${FW_DIR}/${ID}.fw already exists. Nothing was changed."
        exit 1
    fi
    if ! qm status "$ID" | grep -q 'status: running'; then
        log "ERROR: VM $ID is not running. Nothing was changed."
        exit 1
    fi
    HP="$(qm config "$ID" | sed -n 's/^hotplug: //p')"
    if [ -n "$HP" ] && [ "$HP" != "1" ] && ! echo ",$HP," | grep -q ',network,'; then
        log "ERROR: VM $ID hotplug is '$HP' (no network), a NIC change would wait for a reboot. Nothing was changed."
        exit 1
    fi
    if [ -n "$(qm pending "$ID" | grep -E '^(new|del|cur).*net0' | grep -v '^cur')" ]; then
        log "ERROR: VM $ID already has a pending net0 change. Nothing was changed."
        exit 1
    fi
done
if ! timeout 5 bash -c '</dev/tcp/10.10.50.204/22' 2>/dev/null; then
    log "ERROR: VM 204 SSH is not reachable from the R730 BEFORE any change. Nothing was changed."
    exit 1
fi
if ! ping -c 2 -W 1 10.10.50.203 > /dev/null 2>&1; then
    log "ERROR: VM 203 does not answer ping BEFORE any change. Nothing was changed."
    exit 1
fi

# ---------------- Backups and revert helper ----------------
cp "$CLUSTER_FW" "$CLUSTER_BAK" || { log "ERROR: could not back up $CLUSTER_FW. Nothing was changed."; exit 1; }
: > "$NET_BAK"
for ID in $GUESTS; do
    echo "$ID $(qm config "$ID" | sed -n 's/^net0: //p')" >> "$NET_BAK"
done
log "OK: backups saved to $CLUSTER_BAK and $NET_BAK"
cat > "$REVERT_SCRIPT" <<REV
#!/bin/bash
# Undoes observe-r730-guests-v1-20261108.sh
rm -f ${FW_DIR}/204.fw ${FW_DIR}/203.fw
cat "$CLUSTER_BAK" > "$CLUSTER_FW"
while read -r ID NET; do
    if [ "\$(qm config "\$ID" | sed -n 's/^net0: //p')" != "\$NET" ]; then
        qm set "\$ID" --net0 "\$NET"
    fi
done < "$NET_BAK"
echo "\$(date '+%Y-%m-%d %H:%M:%S') REVERT: guest firewall files removed, net0 and cluster.fw restored" >> "$LOG_FILE"
REV
chmod 700 "$REVERT_SCRIPT"

# ---------------- Log rate limit ----------------
sed 's/^enable: 1$/enable: 1\nlog_ratelimit: enable=1,rate=10\/second,burst=50/' "$CLUSTER_BAK" > "$CLUSTER_FW" \
    || restore_and_exit "could not write $CLUSTER_FW"
grep -q '^log_ratelimit: enable=1,rate=10/second,burst=50$' "$CLUSTER_FW" \
    || restore_and_exit "log_ratelimit line is not in $CLUSTER_FW"
log "OK: log rate limit raised to 10/second, burst 50"

# ---------------- Guest firewall files ----------------
cat > "${FW_DIR}/204.fw" <<'F204' || restore_and_exit "could not write 204.fw"
[OPTIONS]
enable: 1
policy_in: ACCEPT
policy_out: ACCEPT

[RULES]
IN ACCEPT -log info # OBSERVE: log every new inbound connection
F204

cat > "${FW_DIR}/203.fw" <<'F203' || restore_and_exit "could not write 203.fw"
[OPTIONS]
enable: 1
policy_in: ACCEPT
policy_out: ACCEPT

[RULES]
IN ACCEPT -log info # OBSERVE: log every new inbound connection
F203
log "OK: wrote 204.fw and 203.fw (policy ACCEPT, observe mode)"

# ---------------- NIC firewall flags ----------------
for ID in $GUESTS; do
    CUR="$(qm config "$ID" | sed -n 's/^net0: //p')"
    if echo "$CUR" | grep -q 'firewall=1'; then
        log "OK: VM $ID net0 already has firewall=1"
        continue
    fi
    if echo "$CUR" | grep -q 'firewall=0'; then
        NEW="$(echo "$CUR" | sed 's/firewall=0/firewall=1/')"
    else
        NEW="${CUR},firewall=1"
    fi
    qm set "$ID" --net0 "$NEW" > /dev/null 2>&1 || restore_and_exit "qm set failed for VM $ID net0"
    sleep 2
    if [ -d "/sys/class/net/fwbr${ID}i0" ]; then
        log "OK: VM $ID net0 now firewall=1 and attached to fwbr${ID}i0"
    else
        restore_and_exit "VM $ID is not attached to fwbr${ID}i0 after the change"
    fi
done

# ---------------- Verify rules loaded ----------------
LOADED=0
for i in $(seq 1 30); do
    SAVE="$(iptables-save 2>/dev/null)"
    if echo "$SAVE" | grep -q ':204:6:tap204i0-IN: ACCEPT' \
       && echo "$SAVE" | grep -q ':203:6:tap203i0-IN: ACCEPT' \
       && echo "$SAVE" | grep -q -- '--limit 10/sec --limit-burst 50'; then
        LOADED=1
        break
    fi
    sleep 1
done
[ "$LOADED" -eq 1 ] || restore_and_exit "observe rules did not load within 30 seconds"
log "OK: observe rules are loaded for VMs 204 and 203"

# ---------------- Verify services and logging ----------------
timeout 5 bash -c '</dev/tcp/10.10.50.204/22' 2>/dev/null || restore_and_exit "VM 204 SSH is not reachable after the change"
ping -c 2 -W 1 10.10.50.203 > /dev/null 2>&1 || restore_and_exit "VM 203 does not answer ping after the change"
log "OK: VM 204 SSH and VM 203 ping still answer from the R730"
sleep 3
if grep -qE '^204 6 tap204i0-IN .*SRC=10\.10\.50\.11 .*DPT=22 ' "$FW_LOG" \
   && grep -qE '^203 6 tap203i0-IN .*SRC=10\.10\.50\.11 .*PROTO=ICMP ' "$FW_LOG"; then
    log "OK: test connections were logged in $FW_LOG"
else
    restore_and_exit "test connections did not show up in $FW_LOG"
fi
log "DONE: observe mode is on for VMs 204 and 203. Nothing is blocked."
exit 0

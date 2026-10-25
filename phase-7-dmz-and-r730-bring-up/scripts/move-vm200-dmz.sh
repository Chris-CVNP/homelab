#!/bin/bash
#
# Script:   move-vm200-dmz.sh
# Author:   SteelByte
# Date:     2026-10-09
# Purpose:  Phase 7 P-025. Move VM 200 (Jellyfin, Caddy, CrowdSec) from the
#           server network into the DMZ (VLAN 150) by adding the VLAN tag to
#           its network card, and put it back if it does not come up there.
# Usage:    Run as root on the R320 (STEELBYTE-R320):
#             bash move-vm200-dmz.sh precheck   check everything, change nothing
#             bash move-vm200-dmz.sh move       shut down, tag, start, verify
#             bash move-vm200-dmz.sh rollback   remove the tag and restart
# Notes:    Published copy. The network card address of the VM and the service
#           port used for the check are read from a local file (dmz-site.conf)
#           that is not in the repository, so the checksum differs from the
#           copy that was run on the day.
#           The VM is shut down cleanly before its network card is changed,
#           so the change is never applied to a running guest.
#           After the start, the script waits for the VM to answer at its DMZ
#           address. The check is made from the DMZ test container, because
#           the R320 itself is not allowed to reach the DMZ.
#           If the VM does not answer in time, the script removes the tag and
#           restarts the VM on the server network by itself.
#           The pfSense port forwards are NOT changed by this script. They
#           are changed by hand only after this script reports success.
#

# ---------------- Variables ----------------
VM_ID="${VM_ID:-200}"
VM_NAME="Ubuntu-RIP-01"
VM_MAC="${VM_MAC:-}"
BRIDGE="vmbr0"
DMZ_VLAN="150"
DMZ_GW="10.10.150.1"
NEW_IP="10.10.150.100"
OLD_IP="10.10.50.100"
SERVICE_PORT="${SERVICE_PORT:-}"
TEST_CT="${TEST_CT:-9150}"
EXPECTED_HOST="${EXPECTED_HOST:-STEELBYTE-R320}"
SYS_NET="${SYS_NET:-/sys/class/net}"
BACKUP_DIR="${BACKUP_DIR:-/root/vm200-dmz-backup-2026-10-09}"
LOG_FILE="${LOG_FILE:-/var/log/move-vm200-dmz.log}"
SHUTDOWN_TIMEOUT="${SHUTDOWN_TIMEOUT:-300}"
WAIT_SECS="${WAIT_SECS:-240}"
SITE_CONF="${SITE_CONF:-/root/dmz-site.conf}"
ACTION="$1"
NET0_NOW=""

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

read_net0() {
    NET0_NOW=$(qm config "$VM_ID" 2>/dev/null | awk -F': ' '/^net0:/ {print $2}')
}

vm_running() {
    qm status "$VM_ID" 2>/dev/null | grep -q running
}

ct_ping() {
    pct exec "$TEST_CT" -- ping -c 1 -W 2 "$1" > /dev/null 2>&1
}

ct_tcp() {
    pct exec "$TEST_CT" -- timeout 4 bash -c "exec 3<>/dev/tcp/$1/$2" > /dev/null 2>&1
}

# Wait until a check passes. $1 = seconds, rest = command.
wait_for() {
    local limit="$1"
    local waited=0
    shift
    while [ "$waited" -lt "$limit" ]; do
        if "$@"; then
            return 0
        fi
        sleep 5
        waited=$((waited + 5))
    done
    return 1
}

dmz_answers() {
    ct_ping "$NEW_IP" && ct_tcp "$NEW_IP" "$SERVICE_PORT"
}

old_answers() {
    ping -c 1 -W 2 "$OLD_IP" > /dev/null 2>&1
}

stop_vm() {
    if ! vm_running; then
        return 0
    fi
    if qm shutdown "$VM_ID" --timeout "$SHUTDOWN_TIMEOUT"; then
        return 0
    fi
    return 1
}

# Checks shared by precheck and move. Returns 1 on the first problem.
common_checks() {
    if ! qm status "$VM_ID" > /dev/null 2>&1; then
        log "ERROR: VM $VM_ID does not exist."
        return 1
    fi
    if [ "$(qm config "$VM_ID" | awk '/^name:/ {print $2}')" != "$VM_NAME" ]; then
        log "ERROR: VM $VM_ID is not named $VM_NAME."
        return 1
    fi
    read_net0
    if ! echo "$NET0_NOW" | grep -qi "=$VM_MAC,"; then
        log "ERROR: net0 of VM $VM_ID does not have the expected MAC address."
        return 1
    fi
    if ! echo "$NET0_NOW" | grep -q "bridge=$BRIDGE"; then
        log "ERROR: net0 of VM $VM_ID is not on $BRIDGE."
        return 1
    fi
    if [ "$(cat "$SYS_NET/$BRIDGE/bridge/vlan_filtering" 2>/dev/null)" != "1" ]; then
        log "ERROR: $BRIDGE is not VLAN-aware."
        return 1
    fi
    if ! pct status "$TEST_CT" 2>/dev/null | grep -q running; then
        log "ERROR: the DMZ test container $TEST_CT is not running. It is needed to verify the move."
        return 1
    fi
    if ! ct_ping "$DMZ_GW"; then
        log "ERROR: the DMZ test container cannot reach the DMZ gateway $DMZ_GW."
        return 1
    fi
    return 0
}

put_back() {
    log "Putting VM $VM_ID back on the server network."
    if ! stop_vm; then
        log "WARNING: clean shutdown did not finish, stopping the VM."
        qm stop "$VM_ID"
    fi
    if qm set "$VM_ID" --net0 "$1" > /dev/null; then
        log "OK: net0 restored to: $1"
    else
        log "ERROR: could not restore net0. Run by hand: qm set $VM_ID --net0 $1"
        return 1
    fi
    if ! qm start "$VM_ID"; then
        log "ERROR: VM $VM_ID did not start. Run by hand: qm start $VM_ID"
        return 1
    fi
    if wait_for "$WAIT_SECS" old_answers; then
        log "RESTORED: VM $VM_ID answers at $OLD_IP again."
        return 0
    fi
    log "ERROR: VM $VM_ID was put back but does not answer at $OLD_IP yet. Check its console."
    return 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi

if [ -f "$SITE_CONF" ]; then
    . "$SITE_CONF"
fi

if [ -z "$VM_MAC" ] || [ -z "$SERVICE_PORT" ]; then
    echo "ERROR: VM_MAC and SERVICE_PORT are not set. Create $SITE_CONF from dmz-site.conf.example. Nothing was changed."
    exit 1
fi

# ---------------- Precheck ----------------
if [ "$ACTION" = "precheck" ]; then
    if ! common_checks; then
        log "PRECHECK FAILED. Nothing was changed."
        exit 1
    fi
    if echo "$NET0_NOW" | grep -q 'tag='; then
        log "PRECHECK FAILED: net0 already has a VLAN tag ($NET0_NOW). Nothing was changed."
        exit 1
    fi
    if ! vm_running; then
        log "PRECHECK FAILED: VM $VM_ID is not running. Nothing was changed."
        exit 1
    fi
    if ! old_answers; then
        log "PRECHECK FAILED: VM $VM_ID does not answer at $OLD_IP. Nothing was changed."
        exit 1
    fi
    if ct_ping "$NEW_IP"; then
        log "PRECHECK FAILED: something already answers at $NEW_IP in the DMZ. Nothing was changed."
        exit 1
    fi
    log "PRECHECK PASSED: VM $VM_ID is running at $OLD_IP, net0 is '$NET0_NOW', $BRIDGE is VLAN-aware, the DMZ test container is ready, and $NEW_IP is free."
    exit 0

# ---------------- Move ----------------
elif [ "$ACTION" = "move" ]; then
    if ! common_checks; then
        log "ERROR: checks failed. Nothing was changed."
        exit 1
    fi
    if echo "$NET0_NOW" | grep -q 'tag='; then
        log "ERROR: net0 already has a VLAN tag ($NET0_NOW). Nothing was changed."
        exit 1
    fi
    if ct_ping "$NEW_IP"; then
        log "ERROR: something already answers at $NEW_IP in the DMZ. Nothing was changed."
        exit 1
    fi
    NET0_OLD="$NET0_NOW"
    NET0_NEW="$NET0_OLD,tag=$DMZ_VLAN"
    mkdir -p "$BACKUP_DIR"
    if echo "$NET0_OLD" > "$BACKUP_DIR/net0.before-dmz" && qm config "$VM_ID" > "$BACKUP_DIR/vm$VM_ID.conf.before-dmz"; then
        log "OK: saved the VM settings to $BACKUP_DIR"
    else
        log "ERROR: could not save the VM settings. Nothing was changed."
        exit 1
    fi
    log "Shutting down VM $VM_ID cleanly (up to $SHUTDOWN_TIMEOUT seconds)."
    if ! stop_vm; then
        log "ERROR: VM $VM_ID did not shut down in time. Nothing was changed and the VM is still running."
        exit 1
    fi
    log "OK: VM $VM_ID is stopped."
    if qm set "$VM_ID" --net0 "$NET0_NEW" > /dev/null; then
        log "OK: net0 is now: $NET0_NEW"
    else
        log "ERROR: could not change net0. Starting the VM again unchanged."
        qm start "$VM_ID"
        exit 1
    fi
    if ! qm start "$VM_ID"; then
        log "ERROR: VM $VM_ID did not start with the tag."
        put_back "$NET0_OLD"
        exit 1
    fi
    log "VM $VM_ID started. Waiting up to $WAIT_SECS seconds for it to answer at $NEW_IP port $SERVICE_PORT."
    if wait_for "$WAIT_SECS" dmz_answers; then
        log "VLAN membership of the VM port (expected: $DMZ_VLAN PVID Egress Untagged):"
        bridge vlan show dev "fwpr${VM_ID}p0" 2>&1 | tee -a "$LOG_FILE"
        log "DONE move: VM $VM_ID answers at $NEW_IP in the DMZ. Now change the three pfSense port forwards to $NEW_IP."
        exit 0
    else
        log "ERROR: VM $VM_ID did not answer at $NEW_IP in time."
        put_back "$NET0_OLD"
        exit 1
    fi

# ---------------- Rollback ----------------
elif [ "$ACTION" = "rollback" ]; then
    if ! qm status "$VM_ID" > /dev/null 2>&1; then
        log "ERROR: VM $VM_ID does not exist."
        exit 1
    fi
    read_net0
    if ! echo "$NET0_NOW" | grep -q ",tag=$DMZ_VLAN"; then
        log "ERROR: net0 has no tag $DMZ_VLAN ($NET0_NOW). Nothing was changed."
        exit 1
    fi
    NET0_OLD=$(echo "$NET0_NOW" | sed "s/,tag=$DMZ_VLAN//")
    if put_back "$NET0_OLD"; then
        log "DONE rollback. Remember to point the three pfSense port forwards back at $OLD_IP."
        exit 0
    fi
    exit 1

else
    echo "Usage: bash $0 precheck | move | rollback"
    exit 1
fi

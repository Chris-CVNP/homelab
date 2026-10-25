#!/bin/bash
#
# Script:   r320-bond.sh
# Author:   SteelByte
# Date:     2026-10-09
# Purpose:  Move the R320 Proxmox bridge (vmbr0) onto an LACP bond (bond0) of
#           its two copper ports, in stages, proving the bond on the idle
#           port before the live link is touched.
# Usage:    Run as root on the R320 (STEELBYTE-R320):
#             bash r320-bond.sh stage1    add bond0 with only the idle port
#             bash r320-bond.sh check     show whether LACP has formed
#             bash r320-bond.sh stage3    move vmbr0 from nic0 onto bond0
#             bash r320-bond.sh stage4    add nic0 to bond0
#             bash r320-bond.sh vlan      make vmbr0 VLAN-aware (separate step)
#             bash r320-bond.sh restore N put back the file saved before stage N
# Notes:    Every stage backs up /etc/network/interfaces first, checks that
#           the file is in the state it expects, and refuses otherwise.
#           Stages 3 and 4 test the gateway after applying and put the old
#           file back by themselves if it does not answer.
#           Stage 3 runs detached, so it finishes even if the SSH session
#           drops during the changeover.
#           Stage 3 only moves the bridge. Making the bridge VLAN-aware is
#           its own step (vlan) so the two changes are never made together.
#

# ---------------- Variables ----------------
IF_FILE="${IF_FILE:-/etc/network/interfaces}"
SYS_NET="${SYS_NET:-/sys/class/net}"
EXPECTED_HOST="${EXPECTED_HOST:-STEELBYTE-R320}"
BACKUP_DIR="${BACKUP_DIR:-/root/net-backup-2026-10-09}"
LOG_FILE="${LOG_FILE:-/var/log/r320-bond.log}"
RESULT_FILE="${RESULT_FILE:-/root/r320-bond.result}"
GUEST_CONF_DIR="${GUEST_CONF_DIR:-/etc/pve}"
GATEWAY="10.10.50.1"
BRIDGE="vmbr0"
BOND="bond0"
LIVE_NIC="nic0"
IDLE_NIC="nic1"
PING_TRIES="${PING_TRIES:-30}"
LACP_WAIT=60
ACTION="$1"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

gateway_ok() {
    local i=0
    while [ "$i" -lt "$PING_TRIES" ]; do
        if ping -c 1 -W 1 "$GATEWAY" > /dev/null 2>&1; then
            return 0
        fi
        i=$((i + 1))
        sleep 1
    done
    return 1
}

# 0 = LACP formed, 1 = not formed, 2 = state could not be read
lacp_state() {
    local mac
    mac=$(cat "$SYS_NET/$BOND/bonding/ad_partner_mac" 2>/dev/null)
    if [ -z "$mac" ]; then
        return 2
    elif [ "$mac" = "00:00:00:00:00:00" ]; then
        return 1
    fi
    return 0
}

bridge_ports() {
    ls "$SYS_NET/$BRIDGE/brif" 2>/dev/null | sort
}

backup_file() {
    mkdir -p "$BACKUP_DIR"
    if cp -p "$IF_FILE" "$BACKUP_DIR/interfaces.before-stage$1"; then
        log "OK: saved $IF_FILE to $BACKUP_DIR/interfaces.before-stage$1"
    else
        log "ERROR: could not back up $IF_FILE. Nothing was changed."
        exit 1
    fi
}

put_back() {
    log "Putting back the file saved before stage $1."
    ip link set "$LIVE_NIC" up
    if cp -p "$BACKUP_DIR/interfaces.before-stage$1" "$IF_FILE" && ifreload -a; then
        if gateway_ok; then
            log "RESTORED: old network settings are back and the gateway answers."
        else
            log "ERROR: old settings are back but the gateway still does not answer."
        fi
    else
        log "ERROR: could not restore. Run at the console: bash $0 restore $1"
    fi
}

install_new() {
    if cp "$1" "$IF_FILE"; then
        log "OK: new $IF_FILE installed."
    else
        log "ERROR: could not write $IF_FILE."
        exit 1
    fi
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

NEW_FILE=$(mktemp /tmp/interfaces.new.XXXXXX)

# ---------------- Stage 1: bond0 with only the idle port ----------------
if [ "$ACTION" = "stage1" ]; then
    if grep -q "$BOND" "$IF_FILE"; then
        log "ERROR: $BOND is already in $IF_FILE. Nothing was changed."
        exit 1
    fi
    if [ "$(grep -c "^[[:space:]]*bridge-ports $LIVE_NIC\$" "$IF_FILE")" -ne 1 ]; then
        log "ERROR: expected exactly one 'bridge-ports $LIVE_NIC' line. Nothing was changed."
        exit 1
    fi
    if [ "$(grep -c '^source ' "$IF_FILE")" -ne 1 ]; then
        log "ERROR: expected exactly one 'source' line. Nothing was changed."
        exit 1
    fi
    backup_file 1
    awk -v b="$BOND" -v n="$IDLE_NIC" '/^source / {
        print "auto " b
        print "iface " b " inet manual"
        print "        bond-slaves " n
        print "        bond-miimon 100"
        print "        bond-mode 802.3ad"
        print "        bond-xmit-hash-policy layer2+3"
        print ""
    } { print }' "$IF_FILE" > "$NEW_FILE"
    log "Change to be applied:"
    diff "$IF_FILE" "$NEW_FILE" | tee -a "$LOG_FILE"
    install_new "$NEW_FILE"
    if ifreload -a; then
        log "OK: ifreload finished."
    else
        log "ERROR: ifreload reported a problem."
    fi
    if gateway_ok && [ -d "$SYS_NET/$BOND" ]; then
        log "DONE stage 1: $BOND exists with $(cat "$SYS_NET/$BOND/bonding/slaves" 2>/dev/null) and the gateway still answers."
        exit 0
    else
        log "ERROR: $BOND is missing or the gateway stopped answering."
        put_back 1
        exit 1
    fi

# ---------------- Check: has LACP formed ----------------
elif [ "$ACTION" = "check" ]; then
    WAITED=0
    lacp_state
    STATE=$?
    while [ "$STATE" -ne 0 ] && [ "$WAITED" -lt "$LACP_WAIT" ]; do
        sleep 5
        WAITED=$((WAITED + 5))
        lacp_state
        STATE=$?
    done
    grep -E 'Bonding Mode|Slave Interface|MII Status|Aggregator ID|Number of ports|Partner Mac|system mac' /proc/net/bonding/$BOND 2>/dev/null
    if [ "$STATE" -eq 0 ]; then
        log "LACP FORMED: partner $(cat "$SYS_NET/$BOND/bonding/ad_partner_mac"), links in the bundle: $(cat "$SYS_NET/$BOND/bonding/ad_num_ports" 2>/dev/null)"
        exit 0
    elif [ "$STATE" -eq 1 ]; then
        log "LACP NOT FORMED after $WAITED seconds: no partner seen on $BOND."
        exit 1
    else
        log "LACP STATE UNKNOWN: could not read $SYS_NET/$BOND/bonding/ad_partner_mac."
        exit 1
    fi

# ---------------- Stage 3: start the detached changeover ----------------
elif [ "$ACTION" = "stage3" ]; then
    rm -f "$RESULT_FILE"
    START_LINE=$(( $(wc -l < "$LOG_FILE" 2>/dev/null || echo 0) + 1 ))
    setsid nohup bash "$0" stage3-run > /dev/null 2>&1 < /dev/null &
    echo "Stage 3 started. Waiting for the result (up to 120 seconds)..."
    WAITED=0
    while [ ! -f "$RESULT_FILE" ] && [ "$WAITED" -lt 120 ]; do
        sleep 2
        WAITED=$((WAITED + 2))
    done
    tail -n +"$START_LINE" "$LOG_FILE" 2>/dev/null
    if [ -f "$RESULT_FILE" ]; then
        echo "RESULT: $(cat "$RESULT_FILE")"
    else
        echo "RESULT: none after 120 seconds. Check the console and $LOG_FILE."
    fi
    exit 0

# ---------------- Stage 3 (detached): vmbr0 from nic0 onto bond0 ----------------
elif [ "$ACTION" = "stage3-run" ]; then
    lacp_state
    STATE=$?
    if [ "$STATE" -eq 1 ] || { [ "$STATE" -eq 2 ] && [ "$LACP_CONFIRMED" != "yes" ]; }; then
        log "ERROR: LACP has not formed on $BOND. Nothing was changed."
        echo "REFUSED" > "$RESULT_FILE"
        exit 1
    fi
    if [ "$(grep -c "^[[:space:]]*bridge-ports $LIVE_NIC\$" "$IF_FILE")" -ne 1 ] || [ "$(grep -c '^[[:space:]]*bridge-fd ' "$IF_FILE")" -ne 1 ] || grep -q 'bridge-vlan-aware' "$IF_FILE"; then
        log "ERROR: $IF_FILE is not in the state stage 3 expects. Nothing was changed."
        echo "REFUSED" > "$RESULT_FILE"
        exit 1
    fi
    if ! gateway_ok; then
        log "ERROR: the gateway does not answer before the change. Nothing was changed."
        echo "REFUSED" > "$RESULT_FILE"
        exit 1
    fi
    backup_file 3
    PORTS_BEFORE=$(bridge_ports | grep -v -x -e "$LIVE_NIC" -e "$BOND")
    sed "s/^\([[:space:]]*bridge-ports\) $LIVE_NIC\$/\1 $BOND/" "$IF_FILE" > "$NEW_FILE"
    diff "$IF_FILE" "$NEW_FILE" | tee -a "$LOG_FILE"
    install_new "$NEW_FILE"
    if ifreload -a; then
        log "OK: ifreload finished."
    else
        log "ERROR: ifreload reported a problem."
    fi
    ip link set "$LIVE_NIC" down
    for P in $PORTS_BEFORE; do
        if [ ! -e "$SYS_NET/$BRIDGE/brif/$P" ]; then
            log "WARNING: guest port $P left $BRIDGE, adding it back."
            ip link set dev "$P" master "$BRIDGE"
        fi
    done
    if gateway_ok && [ -e "$SYS_NET/$BRIDGE/brif/$BOND" ]; then
        log "DONE stage 3: $BRIDGE now runs on $BOND and the gateway answers. Guest ports: $(bridge_ports | grep -c -v -x "$BOND")"
        echo "SUCCESS" > "$RESULT_FILE"
        exit 0
    else
        log "ERROR: the gateway does not answer through $BOND."
        put_back 3
        echo "FAILED-RESTORED" > "$RESULT_FILE"
        exit 1
    fi

# ---------------- Stage 4: add nic0 to bond0 ----------------
elif [ "$ACTION" = "stage4" ]; then
    if [ "$(grep -c "^[[:space:]]*bond-slaves $IDLE_NIC\$" "$IF_FILE")" -ne 1 ] || [ "$(grep -c "^[[:space:]]*bridge-ports $BOND\$" "$IF_FILE")" -ne 1 ]; then
        log "ERROR: $IF_FILE is not in the state stage 4 expects. Nothing was changed."
        exit 1
    fi
    backup_file 4
    sed "s/^\([[:space:]]*bond-slaves\) $IDLE_NIC\$/\1 $IDLE_NIC $LIVE_NIC/" "$IF_FILE" > "$NEW_FILE"
    diff "$IF_FILE" "$NEW_FILE" | tee -a "$LOG_FILE"
    install_new "$NEW_FILE"
    if ifreload -a; then
        log "OK: ifreload finished."
    else
        log "ERROR: ifreload reported a problem."
    fi
    if gateway_ok; then
        log "DONE stage 4: $BOND members are now: $(cat "$SYS_NET/$BOND/bonding/slaves" 2>/dev/null). Run 'check' to confirm both links are in the bundle."
        exit 0
    else
        log "ERROR: the gateway does not answer."
        put_back 4
        exit 1
    fi

# ---------------- VLAN step: make vmbr0 VLAN-aware ----------------
elif [ "$ACTION" = "vlan" ]; then
    if [ "$(grep -c "^[[:space:]]*bridge-ports $BOND\$" "$IF_FILE")" -ne 1 ] || [ "$(grep -c '^[[:space:]]*bridge-fd ' "$IF_FILE")" -ne 1 ] || grep -q 'bridge-vlan-aware' "$IF_FILE"; then
        log "ERROR: $IF_FILE is not in the state the vlan step expects. Nothing was changed."
        exit 1
    fi
    # Refuse if any guest already uses a VLAN tag on the old-style bridge.
    if ls "$SYS_NET" | grep -q "^${BRIDGE}v[0-9]"; then
        log "ERROR: an old-style VLAN bridge (${BRIDGE}vNN) exists. Nothing was changed."
        exit 1
    fi
    if grep -h '^net[0-9]*:' "$GUEST_CONF_DIR"/qemu-server/*.conf "$GUEST_CONF_DIR"/lxc/*.conf 2>/dev/null | grep -q 'tag='; then
        log "ERROR: a guest network card already has a VLAN tag. Nothing was changed."
        exit 1
    fi
    if ! gateway_ok; then
        log "ERROR: the gateway does not answer before the change. Nothing was changed."
        exit 1
    fi
    backup_file vlan
    PORTS_BEFORE=$(bridge_ports | grep -v -x "$BOND")
    awk '{ print } /^[[:space:]]*bridge-fd / {
        print "        bridge-vlan-aware yes"
        print "        bridge-vids 2-4094"
    }' "$IF_FILE" > "$NEW_FILE"
    diff "$IF_FILE" "$NEW_FILE" | tee -a "$LOG_FILE"
    install_new "$NEW_FILE"
    if ifreload -a; then
        log "OK: ifreload finished."
    else
        log "ERROR: ifreload reported a problem."
    fi
    PROBLEM=0
    if [ "$(cat "$SYS_NET/$BRIDGE/bridge/vlan_filtering" 2>/dev/null)" != "1" ]; then
        log "ERROR: $BRIDGE did not become VLAN-aware."
        PROBLEM=1
    fi
    for P in $PORTS_BEFORE; do
        if [ ! -e "$SYS_NET/$BRIDGE/brif/$P" ]; then
            log "ERROR: guest port $P left $BRIDGE."
            PROBLEM=1
        fi
    done
    if [ "$PROBLEM" -eq 0 ] && gateway_ok; then
        log "DONE vlan step: $BRIDGE is VLAN-aware, all $(echo "$PORTS_BEFORE" | grep -c .) guest ports are still attached, and the gateway answers."
        exit 0
    else
        log "ERROR: the vlan step did not verify."
        ip link set "$BRIDGE" type bridge vlan_filtering 0
        put_back vlan
        for P in $PORTS_BEFORE; do
            if [ ! -e "$SYS_NET/$BRIDGE/brif/$P" ]; then
                ip link set dev "$P" master "$BRIDGE"
            fi
        done
        exit 1
    fi

# ---------------- Restore by hand ----------------
elif [ "$ACTION" = "restore" ] && [ -f "$BACKUP_DIR/interfaces.before-stage$2" ]; then
    put_back "$2"
    exit 0

else
    echo "Usage: bash $0 stage1 | check | stage3 | stage4 | vlan | restore N"
    exit 1
fi

#!/bin/bash
#
# Script:   dmz-test-guest.sh
# Author:   SteelByte
# Date:     2026-10-09
# Purpose:  Phase 7 P-024. Build a throwaway test container in the DMZ
#           (VLAN 150) on the R320, run the escape test from inside it, and
#           remove it afterwards.
# Usage:    Run as root on the R320 (STEELBYTE-R320):
#             bash dmz-test-guest.sh create    build and start the container
#             bash dmz-test-guest.sh test      run the escape test
#             bash dmz-test-guest.sh destroy   stop and remove the container
# Notes:    Published copy. The list of internal targets is read from a local
#           file (dmz-site.conf) that is not in the repository, so the
#           checksum differs from the copy that was run on the day.
#           The container has no password and is reached only with pct exec.
#           The escape test first checks each internal target from the R320
#           itself. Only targets that answer the R320 are counted, so a
#           "blocked" result always means a live service was really blocked.
#           The test also needs the allowed traffic (gateway ping, DNS,
#           internet) to work, otherwise the result is reported as not valid.
#

# ---------------- Variables ----------------
CT_ID="${CT_ID:-9150}"
CT_NAME="dmz-test"
CT_IP="10.10.150.50"
CT_CIDR="24"
DMZ_GW="10.10.150.1"
DMZ_VLAN="150"
BRIDGE="vmbr0"
STORAGE="local-zfs"
TEMPLATE_MATCH="debian-13-standard"
EXPECTED_HOST="${EXPECTED_HOST:-STEELBYTE-R320}"
SYS_NET="${SYS_NET:-/sys/class/net}"
LOG_FILE="${LOG_FILE:-/var/log/dmz-test-guest.log}"
ACTION="$1"

# Internal targets are site-specific and are NOT stored in this published copy.
# They are read from a local file that is kept out of the repository. See
# dmz-site.conf.example for the format.
#   BLOCK_TCP   internal services that must NOT be reachable, as "ip:port"
#   BLOCK_PING  internal addresses that must NOT answer a ping
SITE_CONF="${SITE_CONF:-/root/dmz-site.conf}"
BLOCK_TCP="${BLOCK_TCP:-}"
BLOCK_PING="${BLOCK_PING:-}"
# Things that MUST work from the DMZ.
ALLOW_PING="${ALLOW_PING:-10.10.150.1 9.9.9.9}"
ALLOW_TCP="${ALLOW_TCP:-1.1.1.1:443 9.9.9.9:443}"
ALLOW_DNS_NAME="${ALLOW_DNS_NAME:-deb.debian.org}"

PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0
ALLOW_FAIL=0

if [ -f "$SITE_CONF" ]; then
    . "$SITE_CONF"
fi

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# Run a command on the R320 itself: 0 = the TCP port answered.
host_tcp() {
    timeout 4 bash -c "exec 3<>/dev/tcp/$1/$2" > /dev/null 2>&1
}

host_ping() {
    ping -c 2 -W 2 "$1" > /dev/null 2>&1
}

# Run the same checks from inside the container.
ct_tcp() {
    pct exec "$CT_ID" -- timeout 4 bash -c "exec 3<>/dev/tcp/$1/$2" > /dev/null 2>&1
}

ct_ping() {
    pct exec "$CT_ID" -- ping -c 2 -W 2 "$1" > /dev/null 2>&1
}

ct_exists() {
    pct status "$CT_ID" > /dev/null 2>&1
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

# ---------------- Create ----------------
if [ "$ACTION" = "create" ]; then
    if ct_exists; then
        log "ERROR: container $CT_ID already exists. Nothing was changed."
        exit 1
    fi
    if [ "$(cat "$SYS_NET/$BRIDGE/bridge/vlan_filtering" 2>/dev/null)" != "1" ]; then
        log "ERROR: $BRIDGE is not VLAN-aware. Nothing was changed."
        exit 1
    fi
    TEMPLATE=$(pveam list local 2>/dev/null | awk -v m="$TEMPLATE_MATCH" '$1 ~ m {print $1}' | head -n 1)
    if [ -z "$TEMPLATE" ]; then
        log "ERROR: no $TEMPLATE_MATCH template found on storage local. Nothing was changed."
        exit 1
    fi
    if ! pvesm status 2>/dev/null | awk -v s="$STORAGE" '$1==s && $3=="active" {f=1} END {exit !f}'; then
        log "ERROR: storage $STORAGE is not active. Nothing was changed."
        exit 1
    fi
    log "Creating container $CT_ID ($CT_NAME) from $TEMPLATE on VLAN $DMZ_VLAN."
    if pct create "$CT_ID" "$TEMPLATE" \
        --hostname "$CT_NAME" \
        --memory 512 \
        --cores 1 \
        --rootfs "$STORAGE:4" \
        --net0 "name=eth0,bridge=$BRIDGE,tag=$DMZ_VLAN,ip=$CT_IP/$CT_CIDR,gw=$DMZ_GW,firewall=0" \
        --nameserver "$DMZ_GW" \
        --unprivileged 1 \
        --onboot 0 \
        --start 0; then
        log "OK: container $CT_ID created."
    else
        log "ERROR: pct create failed. See the message above."
        exit 1
    fi
    if pct start "$CT_ID"; then
        log "OK: container $CT_ID started."
    else
        log "ERROR: container $CT_ID did not start."
        exit 1
    fi
    sleep 5
    log "VLAN membership of the container port (expected: $DMZ_VLAN PVID Egress Untagged, and nothing else):"
    bridge vlan show dev "veth${CT_ID}i0" 2>&1 | tee -a "$LOG_FILE"
    log "Address inside the container:"
    pct exec "$CT_ID" -- ip -br addr show eth0 2>&1 | tee -a "$LOG_FILE"
    log "DONE create: container $CT_ID is running at $CT_IP. Next: bash $0 test"
    exit 0

# ---------------- Test ----------------
elif [ "$ACTION" = "test" ]; then
    if ! ct_exists; then
        log "ERROR: container $CT_ID does not exist. Run: bash $0 create"
        exit 1
    fi
    if ! pct status "$CT_ID" | grep -q running; then
        log "ERROR: container $CT_ID is not running."
        exit 1
    fi
    if [ -z "$BLOCK_TCP" ] || [ -z "$BLOCK_PING" ]; then
        log "ERROR: no internal targets are set. Create $SITE_CONF from dmz-site.conf.example."
        exit 1
    fi

    log "===== PART 1: traffic that MUST work from the DMZ ====="
    for T in $ALLOW_PING; do
        if ct_ping "$T"; then
            log "PASS  allowed: ping $T answers"
            PASS_COUNT=$((PASS_COUNT + 1))
        else
            log "FAIL  allowed: ping $T does not answer"
            ALLOW_FAIL=$((ALLOW_FAIL + 1))
        fi
    done
    if pct exec "$CT_ID" -- getent hosts "$ALLOW_DNS_NAME" > /dev/null 2>&1; then
        log "PASS  allowed: DNS lookup of $ALLOW_DNS_NAME works"
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        log "FAIL  allowed: DNS lookup of $ALLOW_DNS_NAME does not work"
        ALLOW_FAIL=$((ALLOW_FAIL + 1))
    fi
    for T in $ALLOW_TCP; do
        H="${T%%:*}"
        P="${T##*:}"
        if ct_tcp "$H" "$P"; then
            log "PASS  allowed: internet $H port $P connects"
            PASS_COUNT=$((PASS_COUNT + 1))
        else
            log "FAIL  allowed: internet $H port $P does not connect"
            ALLOW_FAIL=$((ALLOW_FAIL + 1))
        fi
    done

    log "===== PART 2: internal services that must NOT be reachable ====="
    for T in $BLOCK_TCP; do
        H="${T%%:*}"
        P="${T##*:}"
        if [ "$H" != "$DMZ_GW" ] && ! host_tcp "$H" "$P"; then
            log "SKIP  $H port $P does not answer the R320 either, so it proves nothing"
            SKIP_COUNT=$((SKIP_COUNT + 1))
        elif ct_tcp "$H" "$P"; then
            log "FAIL  LEAK: the DMZ can connect to $H port $P"
            FAIL_COUNT=$((FAIL_COUNT + 1))
        else
            log "PASS  blocked: $H port $P"
            PASS_COUNT=$((PASS_COUNT + 1))
        fi
    done
    for H in $BLOCK_PING; do
        if ! host_ping "$H"; then
            log "SKIP  $H does not answer a ping from the R320 either, so it proves nothing"
            SKIP_COUNT=$((SKIP_COUNT + 1))
        elif ct_ping "$H"; then
            log "FAIL  LEAK: the DMZ can ping $H"
            FAIL_COUNT=$((FAIL_COUNT + 1))
        else
            log "PASS  blocked: ping $H"
            PASS_COUNT=$((PASS_COUNT + 1))
        fi
    done

    log "===== PART 3: the firewall's public address ====="
    PUBLIC_IP=$(pct exec "$CT_ID" -- timeout 8 bash -c 'exec 3<>/dev/tcp/ifconfig.me/80 && printf "GET /ip HTTP/1.0\r\nHost: ifconfig.me\r\nUser-Agent: curl/8\r\n\r\n" >&3 && tail -n 1 <&3' 2>/dev/null | tr -d '\r\n ')
    if echo "$PUBLIC_IP" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
        log "Public address found (not written to the log)."
        for P in 443 80 22; do
            if ct_tcp "$PUBLIC_IP" "$P"; then
                log "FAIL  LEAK: the DMZ can connect to the public address on port $P"
                FAIL_COUNT=$((FAIL_COUNT + 1))
            else
                log "PASS  blocked: public address port $P"
                PASS_COUNT=$((PASS_COUNT + 1))
            fi
        done
    else
        log "SKIP  could not learn the public address, so this part was not tested"
        SKIP_COUNT=$((SKIP_COUNT + 1))
    fi

    log "===== RESULT: $PASS_COUNT passed, $FAIL_COUNT leaks, $ALLOW_FAIL allowed checks failed, $SKIP_COUNT skipped ====="
    if [ "$FAIL_COUNT" -gt 0 ]; then
        log "ESCAPE TEST FAILED: the DMZ can reach something internal. Do not move any guest into the DMZ."
        exit 1
    elif [ "$ALLOW_FAIL" -gt 0 ]; then
        log "ESCAPE TEST NOT VALID: nothing leaked, but allowed traffic is not working, so the result cannot be trusted yet."
        exit 1
    else
        log "ESCAPE TEST PASSED: allowed traffic works and no internal target is reachable."
        exit 0
    fi

# ---------------- Destroy ----------------
elif [ "$ACTION" = "destroy" ]; then
    if ! ct_exists; then
        log "ERROR: container $CT_ID does not exist. Nothing was changed."
        exit 1
    fi
    if [ "$(pct config "$CT_ID" | awk '/^hostname:/ {print $2}')" != "$CT_NAME" ]; then
        log "ERROR: container $CT_ID is not named $CT_NAME. Nothing was changed."
        exit 1
    fi
    pct stop "$CT_ID" > /dev/null 2>&1
    if pct destroy "$CT_ID" --purge 1; then
        log "DONE destroy: container $CT_ID removed."
        exit 0
    else
        log "ERROR: could not remove container $CT_ID."
        exit 1
    fi

else
    echo "Usage: bash $0 create | test | destroy"
    exit 1
fi

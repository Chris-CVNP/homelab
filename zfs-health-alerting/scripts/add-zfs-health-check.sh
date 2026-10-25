#!/bin/bash
# ==============================================================================
# Script:   add-zfs-health-check.sh
# Author:   SteelByte
# Date:     2026-10-05
# Runs on:  R320 (Proxmox host), as root
# Purpose:  Install /usr/local/sbin/check-zfs-health.sh and a systemd timer
#           that runs it every 15 minutes. The helper writes one zfs-health
#           line per pool to the journal, which the Wazuh agent already reads.
#           Wazuh rules 100477 to 100479 on VM 202 turn those lines into alerts.
# Safety:   Read-only against ZFS. Does not change the pool or the Wazuh agent.
# ==============================================================================

# ---- Variables ---------------------------------------------------------------
HELPER="/usr/local/sbin/check-zfs-health.sh"
SERVICE_FILE="/etc/systemd/system/zfs-health-check.service"
TIMER_FILE="/etc/systemd/system/zfs-health-check.timer"
LOG_FILE="/var/log/add-zfs-health-check.log"
STAMP="$(date +%Y%m%d-%H%M%S)"

# ---- Functions ---------------------------------------------------------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# ---- Pre-checks --------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this script as root"
    exit 1
fi

if command -v zpool > /dev/null 2>&1; then
    log "zpool command found"
else
    log "ERROR: zpool command not found, nothing changed"
    exit 1
fi

if [ -f "$HELPER" ]; then
    if cp -p "$HELPER" "/root/check-zfs-health.sh.bak-$STAMP"; then
        log "Existing helper backed up to /root/check-zfs-health.sh.bak-$STAMP"
    else
        log "ERROR: could not back up the existing helper, nothing changed"
        exit 1
    fi
fi

# ---- Write the helper --------------------------------------------------------
if cat > "$HELPER" << 'HELPER_EOF'
#!/bin/bash
# ==============================================================================
# Script:   check-zfs-health.sh
# Author:   SteelByte
# Date:     2026-10-05
# Runs on:  R320 (Proxmox host), as root, from zfs-health-check.timer
# Purpose:  Report the health of every ZFS pool as one journal line per pool
#           (tag zfs-health) for Wazuh. status is OK, PROBLEM or SCRUB_OVERDUE.
# Usage:    check-zfs-health.sh          normal run
#           check-zfs-health.sh --test   send one PROBLEM test line (pool=TEST)
# ==============================================================================

# ---- Variables ---------------------------------------------------------------
TAG="zfs-health"
MAX_SCRUB_AGE_DAYS=37
LOG_FILE="/var/log/check-zfs-health.log"

# ---- Functions ---------------------------------------------------------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

report() {
    logger -t "$TAG" "$1"
    log "$1"
}

# ---- Test mode ---------------------------------------------------------------
if [ "$1" = "--test" ]; then
    report "status=PROBLEM pool=TEST health=TEST counters=0 data=test scrub_bad=0 scrub_age_days=0"
    exit 0
fi

# ---- Pre-checks --------------------------------------------------------------
if ! command -v zpool > /dev/null 2>&1; then
    report "status=PROBLEM pool=none health=ZPOOL_MISSING counters=0 data=unknown scrub_bad=0 scrub_age_days=unknown"
    exit 1
fi

POOLS=$(zpool list -H -o name)
if [ -z "$POOLS" ]; then
    report "status=PROBLEM pool=none health=NO_POOLS counters=0 data=unknown scrub_bad=0 scrub_age_days=unknown"
    exit 1
fi

# ---- Check each pool ---------------------------------------------------------
for POOL in $POOLS; do
    HEALTH=$(zpool list -H -o health "$POOL")

    # Sum the READ, WRITE and CKSUM columns of every device row
    COUNTERS=$(zpool status -p "$POOL" | awk '$2 ~ /^(ONLINE|DEGRADED|FAULTED|UNAVAIL|OFFLINE|REMOVED)$/ && NF >= 5 { s += $3 + $4 + $5 } END { print s + 0 }')

    STATUS_OUT=$(zpool status "$POOL")

    if echo "$STATUS_OUT" | grep -q "errors: No known data errors"; then
        DATA="clean"
    else
        DATA="damaged"
    fi

    # Last scrub result and age, read from the scan line
    SCAN=$(echo "$STATUS_OUT" | grep -m1 "scan:")
    SCRUB_BAD=0
    AGE="unknown"
    if echo "$SCAN" | grep -q "in progress"; then
        AGE="running"
    elif echo "$SCAN" | grep -q "scrub repaired"; then
        SCRUB_BAD=$(echo "$SCAN" | sed -n 's/.* with \([0-9]*\) errors on .*/\1/p')
        SCRUB_BAD=${SCRUB_BAD:-0}
        SCRUB_DATE=$(echo "$SCAN" | sed -n 's/.* errors on //p')
        if SCRUB_EPOCH=$(date -d "$SCRUB_DATE" +%s 2> /dev/null); then
            AGE=$(( ($(date +%s) - SCRUB_EPOCH) / 86400 ))
        fi
    fi

    if [ "$HEALTH" != "ONLINE" ] || [ "$COUNTERS" -gt 0 ] || [ "$DATA" != "clean" ] || [ "$SCRUB_BAD" -gt 0 ]; then
        STATUS="PROBLEM"
    elif [ "$AGE" = "unknown" ]; then
        STATUS="SCRUB_OVERDUE"
    elif [ "$AGE" != "running" ] && [ "$AGE" -gt "$MAX_SCRUB_AGE_DAYS" ]; then
        STATUS="SCRUB_OVERDUE"
    else
        STATUS="OK"
    fi

    report "status=$STATUS pool=$POOL health=$HEALTH counters=$COUNTERS data=$DATA scrub_bad=$SCRUB_BAD scrub_age_days=$AGE"
done

exit 0
HELPER_EOF
then
    log "Helper written to $HELPER"
else
    log "ERROR: could not write $HELPER"
    exit 1
fi

if chmod 750 "$HELPER"; then
    log "Helper permissions set to 750"
else
    log "ERROR: chmod failed on $HELPER"
    exit 1
fi

# ---- Write the systemd service and timer -------------------------------------
if cat > "$SERVICE_FILE" << 'SERVICE_EOF'
[Unit]
Description=ZFS pool health check for Wazuh

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/check-zfs-health.sh
SERVICE_EOF
then
    log "Service unit written to $SERVICE_FILE"
else
    log "ERROR: could not write $SERVICE_FILE"
    exit 1
fi

if cat > "$TIMER_FILE" << 'TIMER_EOF'
[Unit]
Description=Run the ZFS pool health check every 15 minutes

[Timer]
OnCalendar=*:0/15
Persistent=true

[Install]
WantedBy=timers.target
TIMER_EOF
then
    log "Timer unit written to $TIMER_FILE"
else
    log "ERROR: could not write $TIMER_FILE"
    exit 1
fi

# ---- Enable and run once -----------------------------------------------------
if systemctl daemon-reload && systemctl enable --now zfs-health-check.timer; then
    log "Timer enabled and started"
else
    log "ERROR: could not enable zfs-health-check.timer"
    exit 1
fi

if systemctl start zfs-health-check.service; then
    log "First health check ran"
else
    log "ERROR: first health check failed, see journalctl -u zfs-health-check.service"
    exit 1
fi

log "Latest zfs-health journal lines:"
journalctl -t zfs-health -n 3 --no-pager | tee -a "$LOG_FILE"

log "Next timer run:"
systemctl list-timers zfs-health-check.timer --no-pager | tee -a "$LOG_FILE"

log "Done"
exit 0

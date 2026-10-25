#!/bin/bash
#
# Script:   create-zfs-pool-tank.sh
# Author:   SteelByte
# Date:     2026-10-09
# Purpose:  Create one ZFS pool (RAID-Z2) on the R730 from the eight empty
#           1 TB drives that the PERC passes through as JBOD. More drives can
#           be added to this same pool later as a second group.
# Usage:    Run as root on the R730 (steelbyte-hv01):
#             bash create-zfs-pool-tank.sh
# Notes:    Safety checks before anything is written:
#             - only runs on steelbyte-hv01
#             - only selects whole disks whose model is exactly MM1000JEFRB
#             - refuses any selected disk that has a partition or any
#               filesystem, RAID, or LVM signature on it
#             - refuses unless exactly eight disks qualify
#             - refuses if the pool name already exists
#           The Proxmox system volume (PERC H730P Mini) is a different model
#           and can never be selected.
#

# ---------------- Variables ----------------
POOL_NAME="tank"
RAID_LEVEL="raidz2"
DISK_MODEL="MM1000JEFRB"
EXPECTED_COUNT=8
EXPECTED_HOST="steelbyte-hv01"
ASHIFT=12
LOG_FILE="/var/log/create-zfs-pool-tank.log"
DISKS=()

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    log "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi

if ! command -v zpool > /dev/null 2>&1; then
    log "ERROR: the zpool command was not found."
    exit 1
fi

if zpool list "$POOL_NAME" > /dev/null 2>&1; then
    log "ERROR: a pool named $POOL_NAME already exists. Nothing was changed."
    exit 1
fi

# ---------------- Select the disks ----------------
log "Selecting whole disks with model $DISK_MODEL."
for DEV in $(lsblk -dn -o NAME,TYPE,MODEL | awk -v m="$DISK_MODEL" '$2=="disk" && $3==m {print $1}'); do
    # Refuse a disk that has partitions.
    if [ "$(lsblk -n -o NAME "/dev/$DEV" | wc -l)" -ne 1 ]; then
        log "ERROR: /dev/$DEV has partitions. Nothing was changed."
        exit 1
    fi
    # Refuse a disk that carries any signature.
    if [ -n "$(wipefs -n "/dev/$DEV" 2>/dev/null)" ]; then
        log "ERROR: /dev/$DEV has an existing signature. Nothing was changed."
        wipefs -n "/dev/$DEV" | tee -a "$LOG_FILE"
        exit 1
    fi
    # Use the stable by-id name so the pool does not depend on sdX order.
    BYID=$(find /dev/disk/by-id -maxdepth 1 -name 'wwn-*' ! -name '*-part*' -lname "*/$DEV" | head -n 1)
    if [ -z "$BYID" ]; then
        BYID=$(find /dev/disk/by-id -maxdepth 1 -name 'scsi-*' ! -name '*-part*' -lname "*/$DEV" | head -n 1)
    fi
    if [ -z "$BYID" ]; then
        log "ERROR: no stable by-id name found for /dev/$DEV. Nothing was changed."
        exit 1
    fi
    log "OK: /dev/$DEV is empty, using $BYID"
    DISKS+=("$BYID")
done

if [ "${#DISKS[@]}" -ne "$EXPECTED_COUNT" ]; then
    log "ERROR: found ${#DISKS[@]} qualifying disks, expected $EXPECTED_COUNT. Nothing was changed."
    exit 1
fi
log "OK: exactly $EXPECTED_COUNT empty disks selected."

# ---------------- Create the pool ----------------
log "Creating pool $POOL_NAME as $RAID_LEVEL with ashift=$ASHIFT."
if zpool create -o ashift="$ASHIFT" -O compression=lz4 -O atime=off "$POOL_NAME" "$RAID_LEVEL" "${DISKS[@]}"; then
    log "OK: pool $POOL_NAME created."
else
    log "ERROR: zpool create failed. See the message above."
    exit 1
fi

# ---------------- Verify ----------------
if [ "$(zpool list -H -o health "$POOL_NAME")" = "ONLINE" ]; then
    log "OK: pool $POOL_NAME is ONLINE."
else
    log "ERROR: pool $POOL_NAME is not ONLINE."
    zpool status "$POOL_NAME" | tee -a "$LOG_FILE"
    exit 1
fi

zpool status "$POOL_NAME" | tee -a "$LOG_FILE"
zfs list "$POOL_NAME" | tee -a "$LOG_FILE"

log "DONE: pool $POOL_NAME is ready. Log saved to $LOG_FILE."
exit 0

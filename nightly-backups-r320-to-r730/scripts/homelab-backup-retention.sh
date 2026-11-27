#!/bin/bash
#
# Script:   homelab-backup-retention.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  R730 side of the nightly backup. Runs before the R320 pushes:
#           snapshots the two backup datasets (the R320 cannot delete
#           snapshots), keeps the newest SNAP_KEEP of them, and keeps the
#           newest ARCHIVE_KEEP guest archives per guest and host config
#           archives. Every result is written as a JSON event for Wazuh.
# Usage:    homelab-backup-retention.sh run     (started by homelab-backup-retention.timer)
#           homelab-backup-retention.sh test    write one test event
#           homelab-backup-retention.sh status  snapshots and archive counts
#

# ---------------- Variables ----------------
DATASETS="${DATASETS:-tank/backup/ripshare tank/backup/r320-guests}"
SNAP_PREFIX="${SNAP_PREFIX:-daily}"
SNAP_KEEP="${SNAP_KEEP:-30}"
GUEST_DIR="${GUEST_DIR:-/tank/backup/r320-guests}"
ARCHIVE_KEEP="${ARCHIVE_KEEP:-7}"
EVENT_FILE="${EVENT_FILE:-/var/log/homelab-backup/backup.json}"
LOG_FILE="${LOG_FILE:-/var/log/homelab-backup-retention.log}"
ACTION="${1:-}"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

event() {
    local job="$1" status="$2" detail
    detail="$(printf '%s' "$3" | tr -d '"\\' | tr '\n' ' ')"
    mkdir -p "$(dirname "$EVENT_FILE")"
    printf '{"homelab_backup":{"host":"%s","job":"%s","status":"%s","detail":"%s"}}\n' \
        "$(hostname)" "$job" "$status" "$detail" >> "$EVENT_FILE"
}

# keep the newest $2 files matching glob $1 (names carry sortable timestamps)
prune_files() {
    local pattern="$1" keep="$2" f base
    ls -1 $pattern 2>/dev/null | sort | head -n -"$keep" | while read -r f; do
        base="${f%.vma.zst}"; base="${base%.tar.zst}"; base="${base%.tar.gz}"
        rm -f -- "$f" "$base.log"
        log "PRUNED: $(basename "$f")"
    done
}

# ---------------- Actions ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi

if [ "$ACTION" = "run" ]; then
    ERRORS=0
    NOW="$(date '+%Y%m%d-%H%M')"
    for DS in $DATASETS; do
        if zfs snapshot "$DS@$SNAP_PREFIX-$NOW"; then
            log "OK: snapshot $DS@$SNAP_PREFIX-$NOW"
        else
            log "ERROR: snapshot of $DS failed"
            ERRORS=$((ERRORS + 1))
        fi
        zfs list -H -t snapshot -o name -s creation -d 1 "$DS" | grep "@$SNAP_PREFIX-" | head -n -"$SNAP_KEEP" | while read -r S; do
            if zfs destroy "$S"; then log "PRUNED: snapshot $S"; else log "ERROR: could not destroy $S"; fi
        done
    done
    if [ -d "$GUEST_DIR" ]; then
        for KEY in $(ls -1 "$GUEST_DIR" | sed -nE 's/^vzdump-(qemu|lxc)-([0-9]+)-.*\.(vma|tar)\.zst$/\1-\2/p' | sort -u); do
            prune_files "$GUEST_DIR/vzdump-$KEY-*.zst" "$ARCHIVE_KEEP"
        done
        prune_files "$GUEST_DIR/host-config-*.tar.gz" "$ARCHIVE_KEEP"
    else
        log "ERROR: $GUEST_DIR does not exist"
        ERRORS=$((ERRORS + 1))
    fi
    if [ "$ERRORS" -eq 0 ]; then
        event retention ok "snapshots taken, keeping $SNAP_KEEP snapshots and $ARCHIVE_KEEP archives per guest"
        log "DONE: retention finished with no errors."
        exit 0
    else
        event retention failed "$ERRORS error(s), see $LOG_FILE on $(hostname)"
        log "FAILED: retention finished with $ERRORS error(s)."
        exit 1
    fi

elif [ "$ACTION" = "test" ]; then
    event retention test "TEST event from the R730 installer, no action needed"
    log "OK: test event written to $EVENT_FILE"
    exit 0

elif [ "$ACTION" = "status" ]; then
    for DS in $DATASETS; do
        echo "== $DS snapshots: $(zfs list -H -t snapshot -o name -d 1 "$DS" | grep -c "@$SNAP_PREFIX-") ($SNAP_PREFIX-*)"
        zfs list -H -t snapshot -o name,used -s creation -d 1 "$DS" | tail -n 3
    done
    echo "== guest archives per guest"
    ls -1 "$GUEST_DIR" | sed -nE 's/^vzdump-(qemu|lxc)-([0-9]+)-.*\.(vma|tar)\.zst$/\1-\2/p' | sort | uniq -c
    echo "== last log lines"; tail -n 5 "$LOG_FILE" 2>/dev/null
    exit 0

else
    echo "Usage: $0 run | test | status"
    exit 1
fi

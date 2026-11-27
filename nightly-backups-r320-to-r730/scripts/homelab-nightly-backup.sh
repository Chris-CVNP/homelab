#!/bin/bash
#
# Script:   homelab-nightly-backup.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Nightly R320 backup to the R730.
#           Library: snapshot rpool/ripshare, check the change against the
#           R730 copy (refuse the push if more than GUARD_MAX existing videos
#           would be deleted or changed), mirror from the snapshot, verify.
#           Guests: dump every guest except EXCLUDE_IDS, archive the host
#           config, push over the write-only key, verify by checksum, then
#           delete the local staging copies.
#           Every result is written as a JSON event that Wazuh alerts on.
# Usage:    homelab-nightly-backup.sh run          (started by homelab-nightly-backup.timer)
#           homelab-nightly-backup.sh stale-check  (started by homelab-backup-stale.timer)
#           homelab-nightly-backup.sh test-alerts  one test event per alert type
#           homelab-nightly-backup.sh status
#

# ---------------- Variables ----------------
EXPECTED_HOST="${EXPECTED_HOST:-STEELBYTE-R320}"
BACKUP_HOST="${BACKUP_HOST:-10.10.50.11}"
GUEST_KEY="${GUEST_KEY:-/root/.ssh/id_ed25519_r730guests}"
LIB_KEY="${LIB_KEY:-/root/.ssh/id_ed25519_r730backup}"
LIB_DATASET="${LIB_DATASET:-rpool/ripshare}"
LIB_SNAP_PREFIX="${LIB_SNAP_PREFIX:-nightly}"
LIB_SNAP_KEEP="${LIB_SNAP_KEEP:-14}"
GUARD_MAX="${GUARD_MAX:-5}"
VIDEO_RE='\.(mkv|mp4|m4v|avi|ts|m2ts|iso)$'
LIB_RSYNC_OPTS="-aHAX --numeric-ids"
EXCLUDE_IDS="${EXCLUDE_IDS:-101,102,104}"
DUMP_DIR="${DUMP_DIR:-/var/lib/vz/dump-nightly}"
MIN_FREE_GB="${MIN_FREE_GB:-150}"
HOST_PATHS="${HOST_PATHS:-/etc /var/lib/pve-cluster /root /usr/local/sbin /var/spool/cron}"
STATE_DIR="${STATE_DIR:-/root/nightly-backup-state}"
LOCK_FILE="${LOCK_FILE:-/run/homelab-nightly-backup.lock}"
LOG_FILE="${LOG_FILE:-/var/log/homelab-nightly-backup.log}"
EVENT_FILE="${EVENT_FILE:-/var/log/homelab-backup/backup.json}"
STALE_HOURS="${STALE_HOURS:-26}"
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

ssh_cmd() {
    echo "ssh -i $1 -o BatchMode=yes -o StrictHostKeyChecking=accept-new"
}

count_videos() {
    # $1 = itemized rsync output, $2 = line regex
    printf '%s\n' "$1" | grep -E "$2" | grep -Eci "$VIDEO_RE"
}

library_backup() {
    local now snap src dry rc deleted changed added
    now="$(date '+%Y%m%d-%H%M')"
    snap="$LIB_DATASET@$LIB_SNAP_PREFIX-$now"
    LIB_MOUNT="$(zfs get -H -o value mountpoint "$LIB_DATASET")"
    log "LIBRARY 1 of 4: snapshot $snap"
    if ! zfs snapshot "$snap"; then
        event library failed "zfs snapshot of $LIB_DATASET failed"
        log "FAILED: library snapshot"
        return 1
    fi
    src="$LIB_MOUNT/.zfs/snapshot/$LIB_SNAP_PREFIX-$now/"
    if [ ! -d "$src" ]; then
        event library failed "snapshot folder $src not found"
        log "FAILED: $src not found"
        return 1
    fi

    log "LIBRARY 2 of 4: comparing the snapshot with the R730 copy"
    dry="$(rsync $LIB_RSYNC_OPTS --delete --dry-run --itemize-changes -e "$(ssh_cmd "$LIB_KEY")" "$src" "root@$BACKUP_HOST:/" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        event library failed "compare with $BACKUP_HOST failed, rsync exit $rc"
        log "FAILED: compare, rsync exit $rc"
        return 1
    fi
    deleted="$(count_videos "$dry" '^\*deleting ')"
    changed="$(printf '%s\n' "$dry" | grep -E '^[<>]f' | grep -Ev '^[<>]f\+{9}' | grep -Eci "$VIDEO_RE")"
    added="$(printf '%s\n' "$dry" | grep -E '^[<>]f\+{9}' | grep -Eci "$VIDEO_RE")"
    log "LIBRARY: videos new $added, changed $changed, deleted $deleted"
    if [ $((deleted + changed)) -gt "$GUARD_MAX" ]; then
        event library guard "push refused: $deleted videos would be deleted and $changed changed on the R730 copy (limit $GUARD_MAX). Snapshot $snap kept. Check the library before the next run."
        log "GUARD: push refused, $deleted deleted + $changed changed is over $GUARD_MAX. Snapshot $snap kept."
        return 1
    fi

    log "LIBRARY 3 of 4: mirroring the snapshot to $BACKUP_HOST"
    if ! rsync $LIB_RSYNC_OPTS --delete --partial -e "$(ssh_cmd "$LIB_KEY")" "$src" "root@$BACKUP_HOST:/" >> "$LOG_FILE" 2>&1; then
        event library failed "rsync push to $BACKUP_HOST failed"
        log "FAILED: library push"
        return 1
    fi

    log "LIBRARY 4 of 4: verifying"
    dry="$(rsync $LIB_RSYNC_OPTS --delete --dry-run --itemize-changes -e "$(ssh_cmd "$LIB_KEY")" "$src" "root@$BACKUP_HOST:/" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ] || [ -n "$dry" ]; then
        event library failed "verify found differences after the push"
        log "FAILED: library verify. First differences:"
        printf '%s\n' "$dry" | head -n 10 | tee -a "$LOG_FILE"
        return 1
    fi

    zfs list -H -t snapshot -o name -s creation -d 1 "$LIB_DATASET" | grep "@$LIB_SNAP_PREFIX-" | head -n -"$LIB_SNAP_KEEP" | while read -r s; do
        if zfs destroy "$s"; then log "PRUNED: $s"; else log "WARNING: could not destroy $s"; fi
    done
    touch "$STATE_DIR/last-ok-library"
    event library ok "mirrored from $snap: $added new, $changed changed, $deleted deleted videos"
    log "OK: library mirrored and verified."
    return 0
}

guests_backup() {
    local free host_file tar_rc out rc count size
    mkdir -p "$DUMP_DIR"
    rm -f "$DUMP_DIR"/vzdump-* "$DUMP_DIR"/host-config-*
    free="$(df -BG --output=avail "$DUMP_DIR" | tail -n 1 | tr -dc '0-9')"
    if [ "$free" -lt "$MIN_FREE_GB" ]; then
        event guests failed "only ${free} GB free in $DUMP_DIR, need $MIN_FREE_GB"
        log "FAILED: only $free GB free"
        return 1
    fi

    log "GUESTS 1 of 4: dumping every guest except $EXCLUDE_IDS"
    if ! vzdump --all 1 --exclude "$EXCLUDE_IDS" --mode snapshot --compress zstd --dumpdir "$DUMP_DIR" >> "$LOG_FILE" 2>&1; then
        event guests failed "vzdump reported an error for at least one guest, nothing was pushed"
        log "FAILED: vzdump"
        return 1
    fi

    host_file="$DUMP_DIR/host-config-$(hostname)-$(date '+%Y_%m_%d-%H_%M_%S').tar.gz"
    log "GUESTS 2 of 4: archiving the host configuration"
    tar --warning=no-file-changed --exclude="$DUMP_DIR" -czf "$host_file" $HOST_PATHS >> "$LOG_FILE" 2>&1
    tar_rc=$?
    chmod 600 "$host_file" 2>/dev/null
    if [ "$tar_rc" -gt 1 ] || ! tar -tzf "$host_file" > /dev/null 2>&1; then
        event guests failed "host configuration archive is not readable, nothing was pushed"
        log "FAILED: host config archive"
        return 1
    fi

    log "GUESTS 3 of 4: pushing $(du -sh "$DUMP_DIR" | cut -f1) to $BACKUP_HOST"
    if ! rsync -a --partial -e "$(ssh_cmd "$GUEST_KEY")" "$DUMP_DIR/" "root@$BACKUP_HOST:/" >> "$LOG_FILE" 2>&1; then
        event guests failed "rsync push to $BACKUP_HOST failed, local dumps kept for this run"
        log "FAILED: guest push"
        return 1
    fi

    log "GUESTS 4 of 4: comparing every file with the R730 copy by checksum"
    out="$(rsync -a --checksum --dry-run --itemize-changes -e "$(ssh_cmd "$GUEST_KEY")" "$DUMP_DIR/" "root@$BACKUP_HOST:/" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ] || [ -n "$out" ]; then
        event guests failed "checksum verify found differences, local dumps kept"
        log "FAILED: guest verify. First differences:"
        printf '%s\n' "$out" | head -n 10 | tee -a "$LOG_FILE"
        return 1
    fi

    count="$(ls -1 "$DUMP_DIR" | grep -cE '^vzdump-.*\.(vma|tar)\.zst$')"
    size="$(du -sh "$DUMP_DIR" | cut -f1)"
    rm -f "$DUMP_DIR"/vzdump-* "$DUMP_DIR"/host-config-*
    touch "$STATE_DIR/last-ok-guests"
    event guests ok "$count guest archives and the host config ($size) verified on the R730, local copies removed"
    log "OK: $count guest archives and host config verified on $BACKUP_HOST, local copies removed."
    return 0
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
mkdir -p "$STATE_DIR"

# ---------------- Actions ----------------
if [ "$ACTION" = "run" ]; then
    exec 9> "$LOCK_FILE"
    if ! flock -n 9; then
        log "ERROR: a nightly backup is already running."
        exit 1
    fi
    log "START: nightly backup"
    LIB_RC=0; GUEST_RC=0
    library_backup || LIB_RC=1
    guests_backup || GUEST_RC=1
    if [ "$LIB_RC" -eq 0 ] && [ "$GUEST_RC" -eq 0 ]; then
        log "END: library and guests both verified."
        exit 0
    else
        log "END: library rc $LIB_RC, guests rc $GUEST_RC. See the lines above."
        exit 1
    fi

elif [ "$ACTION" = "stale-check" ]; then
    STALE=0
    for JOB in library guests; do
        F="$STATE_DIR/last-ok-$JOB"
        if [ ! -f "$F" ] || [ $(( $(date +%s) - $(stat -c %Y "$F") )) -gt $((STALE_HOURS * 3600)) ]; then
            event "$JOB" stale "no verified $JOB backup in the last $STALE_HOURS hours"
            log "STALE: no verified $JOB backup in $STALE_HOURS hours"
            STALE=1
        fi
    done
    [ "$STALE" -eq 0 ] && log "OK: both backups verified within $STALE_HOURS hours."
    exit 0

elif [ "$ACTION" = "test-alerts" ]; then
    event guests failed "TEST event from the installer, no action needed"
    event library stale "TEST event from the installer, no action needed"
    event library guard "TEST event from the installer, no action needed"
    log "OK: 3 test events written to $EVENT_FILE"
    exit 0

elif [ "$ACTION" = "status" ]; then
    systemctl is-active --quiet homelab-nightly-backup.service && echo "== nightly backup: RUNNING" || echo "== nightly backup: not running"
    for JOB in library guests; do
        F="$STATE_DIR/last-ok-$JOB"
        [ -f "$F" ] && echo "== last verified $JOB backup: $(date -r "$F" '+%Y-%m-%d %H:%M')" || echo "== last verified $JOB backup: never"
    done
    echo "== library snapshots: $(zfs list -H -t snapshot -o name -d 1 "$LIB_DATASET" | grep -c "@$LIB_SNAP_PREFIX-")"
    systemctl list-timers --no-pager homelab-nightly-backup.timer homelab-backup-stale.timer 2>/dev/null | head -n 3
    echo "== last log lines"; tail -n 8 "$LOG_FILE" 2>/dev/null
    exit 0

else
    echo "Usage: $0 run | stale-check | test-alerts | status"
    exit 1
fi

#!/bin/bash
#
# Script:   p026-media-dataset.sh
# Author:   SteelByte
# Date:     2026-10-10
# Purpose:  Phase 7 P-026. Back up the media library to the R730, then move it
#           from a plain folder on the R320 root dataset onto its own ZFS
#           dataset with a size limit, at the same path, so nothing in the VM
#           or the Proxmox directory mapping has to change.
# Usage:    Run as root on the R320 (STEELBYTE-R320):
#             bash p026-media-dataset.sh facts          read-only: what is there
#             bash p026-media-dataset.sh backup         copy the library to the R730 (hours)
#             bash p026-media-dataset.sh backup-verify  prove the copy is complete
#             bash p026-media-dataset.sh prepare        create the dataset, first copy (hours)
#             bash p026-media-dataset.sh status         progress of backup or prepare
#             bash p026-media-dataset.sh cutover        stop the VM, final copy, swap, start
#             bash p026-media-dataset.sh rollback       put the old folder back
# Notes:    backup and prepare run detached and log to a file, so they survive
#           a dropped SSH session. Both can be run again safely.
#           cutover refuses to run unless backup-verify and prepare both
#           finished. It stops the VM, copies only what changed, checks that
#           source and copy match, renames the old folder, mounts the dataset
#           at the old path, and starts the VM. If any step after the stop
#           fails, it puts the old folder back and starts the VM again.
#           The old folder is kept as <path>-old. Nothing in this script
#           deletes it.
#           Published copy: the SSH port of the backup server is read from a
#           local file that is not in the repository. See
#           dmz-site.conf.example.
#

# ---------------- Variables ----------------
EXPECTED_HOST="${EXPECTED_HOST:-STEELBYTE-R320}"
VM_ID="${VM_ID:-200}"
SRC_DIR="${SRC_DIR:-/mnt/pve/ripshare}"
OLD_DIR="${OLD_DIR:-${SRC_DIR}-old}"
STAGE_DIR="${STAGE_DIR:-${SRC_DIR}-new}"
DATASET="${DATASET:-rpool/ripshare}"
QUOTA="${QUOTA:-2T}"
RECORDSIZE="${RECORDSIZE:-1M}"
BACKUP_HOST="${BACKUP_HOST:-10.10.50.11}"
BACKUP_KEY="${BACKUP_KEY:-/root/.ssh/id_ed25519_r730backup}"
SITE_CONF="${SITE_CONF:-/root/dmz-site.conf}"
if [ -f "$SITE_CONF" ]; then
    . "$SITE_CONF"
fi
BACKUP_PORT="${BACKUP_PORT:-}"
STATE_DIR="${STATE_DIR:-/root/p026-state}"
LOG_FILE="${LOG_FILE:-/var/log/p026-media-dataset.log}"
SHUTDOWN_TIMEOUT="${SHUTDOWN_TIMEOUT:-300}"
RSYNC_OPTS="-aHAX --numeric-ids"
ACTION="$1"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

ssh_cmd() {
    echo "ssh -i $BACKUP_KEY -p $BACKUP_PORT -o BatchMode=yes -o StrictHostKeyChecking=accept-new"
}

job_running() {
    [ -f "$STATE_DIR/$1.pid" ] && kill -0 "$(cat "$STATE_DIR/$1.pid" 2>/dev/null)" 2>/dev/null
}

vm_running() {
    qm status "$VM_ID" 2>/dev/null | grep -q running
}

src_dataset() {
    df --output=source "$1" 2>/dev/null | tail -n 1
}

# 0 when the two trees match (names, sizes, times, owners, links).
trees_match() {
    local out
    out=$(rsync $RSYNC_OPTS --delete --dry-run --itemize-changes "$1/" "$2/" 2>&1)
    if [ -z "$out" ]; then
        return 0
    fi
    echo "$out" | head -n 20 | tee -a "$LOG_FILE"
    return 1
}

put_back() {
    log "Putting the old folder back."
    if mountpoint -q "$SRC_DIR"; then
        if ! zfs set mountpoint="$STAGE_DIR" "$DATASET"; then
            log "ERROR: could not move the dataset off $SRC_DIR. Fix by hand before starting the VM."
            return 1
        fi
    fi
    if [ -d "$OLD_DIR" ]; then
        if [ -d "$SRC_DIR" ]; then
            chattr -i "$SRC_DIR" 2>/dev/null
            if ! rmdir "$SRC_DIR" 2>/dev/null; then
                # Something wrote into the empty mount folder. Keep it, out of the way.
                STRAY="${SRC_DIR}-stray-$(date '+%Y%m%d-%H%M%S')"
                if ! mv "$SRC_DIR" "$STRAY"; then
                    log "ERROR: $SRC_DIR is not empty and could not be moved aside. Fix by hand."
                    return 1
                fi
                log "NOTE: $SRC_DIR was not empty. Its contents were kept at $STRAY"
            fi
        fi
        if ! mv "$OLD_DIR" "$SRC_DIR"; then
            log "ERROR: could not rename $OLD_DIR back to $SRC_DIR. Fix by hand."
            return 1
        fi
    fi
    log "OK: $SRC_DIR is the original folder again."
    if qm start "$VM_ID"; then
        log "RESTORED: VM $VM_ID started on the original folder."
        return 0
    fi
    log "ERROR: VM $VM_ID did not start. Run by hand: qm start $VM_ID"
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

if [ -z "$BACKUP_PORT" ]; then
    echo "ERROR: BACKUP_PORT must be set in $SITE_CONF. See dmz-site.conf.example. Nothing was changed."
    exit 1
fi

mkdir -p "$STATE_DIR"

# ---------------- Facts ----------------
if [ "$ACTION" = "facts" ]; then
    echo "== the library folder"; ls -ld "$SRC_DIR" 2>&1
    echo "== is it a mount point"; mountpoint "$SRC_DIR" 2>&1
    echo "== dataset it lives on"; src_dataset "$SRC_DIR"
    echo "== that dataset's settings"; zfs get -H -o property,value acltype,xattr,recordsize,compression,atime,quota "$(src_dataset "$SRC_DIR")" 2>&1
    echo "== size and file count (this can take a while)"; du -sh "$SRC_DIR" 2>&1; find "$SRC_DIR" -xdev | wc -l
    echo "== owners in use"; find "$SRC_DIR" -xdev -printf '%u:%g\n' 2>/dev/null | sort | uniq -c | sort -rn | head -n 5
    echo "== hard links, ACLs, extended attributes"; echo "files with more than one link: $(find "$SRC_DIR" -xdev -type f -links +1 | wc -l)"; echo "entries with an ACL: $(getfacl -Rs "$SRC_DIR" 2>/dev/null | grep -c '^# file')"
    echo "== pool space"; zfs list -o name,used,avail,refer,mountpoint "$(src_dataset "$SRC_DIR" | cut -d/ -f1)" 2>&1
    echo "== VM share"; qm config "$VM_ID" | grep -i '^virtiofs'
    echo "== every guest that uses a shared folder"; grep -l '^virtiofs' /etc/pve/qemu-server/*.conf 2>&1
    echo "== directory mapping"; pvesh get /cluster/mapping/dir --output-format json-pretty 2>&1 | grep -E '"id"|"map"|path' | head -n 12
    echo "== is the folder also a Proxmox storage"; grep -n -B 1 -A 4 "$SRC_DIR" /etc/pve/storage.cfg 2>/dev/null || echo "not listed in storage.cfg"
    echo "== existing names that would collide"; ls -d "$OLD_DIR" "$STAGE_DIR" 2>&1; zfs list "$DATASET" 2>&1 | tail -n 1
    echo "== backup key"; ls -l "$BACKUP_KEY" "$BACKUP_KEY.pub" 2>&1
    exit 0

# ---------------- Backup to the R730 (detached) ----------------
elif [ "$ACTION" = "backup" ]; then
    if [ ! -d "$SRC_DIR" ] || [ ! -f "$BACKUP_KEY" ]; then
        log "ERROR: $SRC_DIR or the backup key $BACKUP_KEY is missing. Nothing was started."
        exit 1
    fi
    if job_running backup; then
        log "ERROR: a backup is already running. See: bash $0 status"
        exit 1
    fi
    rm -f "$STATE_DIR/backup.done" "$STATE_DIR/backup.verified"
    setsid nohup bash "$0" backup-run > /dev/null 2>&1 < /dev/null &
    echo $! > "$STATE_DIR/backup.pid"
    echo "Backup started in the background. Check on it with: bash $0 status"
    exit 0

elif [ "$ACTION" = "backup-run" ]; then
    echo $$ > "$STATE_DIR/backup.pid"
    log "BACKUP: copying $SRC_DIR to $BACKUP_HOST."
    if rsync $RSYNC_OPTS --delete --partial --info=stats1 -e "$(ssh_cmd)" "$SRC_DIR/" "root@$BACKUP_HOST:/" >> "$LOG_FILE" 2>&1; then
        touch "$STATE_DIR/backup.done"
        log "BACKUP DONE: the copy finished. Next: bash $0 backup-verify"
    else
        log "BACKUP FAILED: rsync reported an error. It is safe to run backup again."
    fi
    rm -f "$STATE_DIR/backup.pid"
    exit 0

elif [ "$ACTION" = "backup-verify" ]; then
    if [ ! -f "$STATE_DIR/backup.done" ]; then
        log "ERROR: no finished backup to verify. Run backup first."
        exit 1
    fi
    log "Comparing $SRC_DIR with the copy on $BACKUP_HOST (names, sizes, times, owners)."
    OUT=$(rsync $RSYNC_OPTS --delete --dry-run --itemize-changes -e "$(ssh_cmd)" "$SRC_DIR/" "root@$BACKUP_HOST:/" 2>&1)
    RC=$?
    if [ "$RC" -ne 0 ]; then
        log "ERROR: the comparison could not run."
        echo "$OUT" | tail -n 5 | tee -a "$LOG_FILE"
        exit 1
    fi
    if [ -n "$OUT" ]; then
        log "NOT VERIFIED: the copy differs from the source. First differences:"
        echo "$OUT" | head -n 20 | tee -a "$LOG_FILE"
        log "Run backup again, then backup-verify."
        exit 1
    fi
    touch "$STATE_DIR/backup.verified"
    log "BACKUP VERIFIED: the copy on $BACKUP_HOST matches $SRC_DIR."
    exit 0

# ---------------- Prepare: dataset and first copy (detached) ----------------
elif [ "$ACTION" = "prepare" ]; then
    if [ ! -d "$SRC_DIR" ] || mountpoint -q "$SRC_DIR"; then
        log "ERROR: $SRC_DIR is missing or is already a mount point. Nothing was changed."
        exit 1
    fi
    if [ -e "$OLD_DIR" ]; then
        log "ERROR: $OLD_DIR already exists. Nothing was changed."
        exit 1
    fi
    if job_running prepare; then
        log "ERROR: prepare is already running. See: bash $0 status"
        exit 1
    fi
    if ! zfs list "$DATASET" > /dev/null 2>&1; then
        PARENT=$(src_dataset "$SRC_DIR")
        POOL="${DATASET%%/*}"
        NEED_KB=$(du -sk "$SRC_DIR" | awk '{print $1}')
        FREE_KB=$(( $(zfs get -Hp -o value available "$POOL") / 1024 ))
        if [ "$FREE_KB" -lt $(( NEED_KB + NEED_KB / 10 )) ]; then
            log "ERROR: pool $POOL does not have room for a second copy. Nothing was changed."
            exit 1
        fi
        ACL=$(zfs get -H -o value acltype "$PARENT")
        XATTR=$(zfs get -H -o value xattr "$PARENT")
        if zfs create -o mountpoint="$STAGE_DIR" -o quota="$QUOTA" -o acltype="$ACL" -o xattr="$XATTR" -o recordsize="$RECORDSIZE" -o atime=off "$DATASET"; then
            log "OK: created $DATASET at $STAGE_DIR with quota $QUOTA (acltype=$ACL, xattr=$XATTR, recordsize=$RECORDSIZE)."
        else
            log "ERROR: could not create $DATASET. Nothing else was changed."
            exit 1
        fi
    else
        log "OK: $DATASET already exists, continuing the copy."
    fi
    if [ "$(zfs get -H -o value mountpoint "$DATASET")" != "$STAGE_DIR" ] || ! mountpoint -q "$STAGE_DIR"; then
        log "ERROR: $DATASET is not mounted at $STAGE_DIR. Nothing was copied."
        exit 1
    fi
    rm -f "$STATE_DIR/prepare.done"
    setsid nohup bash "$0" prepare-run > /dev/null 2>&1 < /dev/null &
    echo $! > "$STATE_DIR/prepare.pid"
    echo "First copy started in the background. Check on it with: bash $0 status"
    exit 0

elif [ "$ACTION" = "prepare-run" ]; then
    echo $$ > "$STATE_DIR/prepare.pid"
    log "PREPARE: first copy of $SRC_DIR into $STAGE_DIR. The VM keeps running."
    if rsync $RSYNC_OPTS --delete --info=stats1 "$SRC_DIR/" "$STAGE_DIR/" >> "$LOG_FILE" 2>&1; then
        touch "$STATE_DIR/prepare.done"
        log "PREPARE DONE: first copy finished. Next: bash $0 cutover"
    else
        log "PREPARE FAILED: rsync reported an error. It is safe to run prepare again."
    fi
    rm -f "$STATE_DIR/prepare.pid"
    exit 0

# ---------------- Status ----------------
elif [ "$ACTION" = "status" ]; then
    for JOB in backup prepare; do
        if job_running "$JOB"; then
            echo "$JOB: RUNNING"
        elif [ -f "$STATE_DIR/$JOB.done" ]; then
            echo "$JOB: finished"
        else
            echo "$JOB: not finished"
        fi
    done
    [ -f "$STATE_DIR/backup.verified" ] && echo "backup: VERIFIED" || echo "backup: not verified"
    zfs list -o name,used,avail,quota,mountpoint "$DATASET" 2>/dev/null
    echo "== last log lines"; tail -n 6 "$LOG_FILE" 2>/dev/null
    exit 0

# ---------------- Cutover ----------------
elif [ "$ACTION" = "cutover" ]; then
    if [ ! -f "$STATE_DIR/backup.verified" ]; then
        log "ERROR: the backup on the R730 has not been verified. Run backup, then backup-verify. Nothing was changed."
        exit 1
    fi
    if [ ! -f "$STATE_DIR/prepare.done" ]; then
        log "ERROR: the first copy has not finished. Run prepare and wait for it. Nothing was changed."
        exit 1
    fi
    if [ ! -d "$SRC_DIR" ] || mountpoint -q "$SRC_DIR" || [ -e "$OLD_DIR" ] || ! mountpoint -q "$STAGE_DIR"; then
        log "ERROR: the folders are not in the state cutover expects. Nothing was changed."
        exit 1
    fi
    log "Shutting down VM $VM_ID cleanly (up to $SHUTDOWN_TIMEOUT seconds)."
    if vm_running && ! qm shutdown "$VM_ID" --timeout "$SHUTDOWN_TIMEOUT"; then
        log "ERROR: VM $VM_ID did not shut down in time. Nothing was changed and the VM is still running."
        exit 1
    fi
    log "OK: VM $VM_ID is stopped. Copying what changed since the first copy."
    if ! rsync $RSYNC_OPTS --delete --info=stats1 "$SRC_DIR/" "$STAGE_DIR/" >> "$LOG_FILE" 2>&1; then
        log "ERROR: the final copy failed."
        put_back
        exit 1
    fi
    if ! trees_match "$SRC_DIR" "$STAGE_DIR"; then
        log "ERROR: the copy does not match the source."
        put_back
        exit 1
    fi
    COUNT_SRC=$(find "$SRC_DIR" -xdev | wc -l)
    log "OK: the copy matches the source ($COUNT_SRC entries)."
    if ! mv "$SRC_DIR" "$OLD_DIR"; then
        log "ERROR: could not rename $SRC_DIR."
        put_back
        exit 1
    fi
    # The empty folder under the mount is made unchangeable, so if the dataset
    # is ever not mounted, nothing can be written into the root filesystem.
    if ! mkdir -p "$SRC_DIR" || ! chattr +i "$SRC_DIR"; then
        log "ERROR: could not prepare the new mount folder."
        put_back
        exit 1
    fi
    if ! zfs set mountpoint="$SRC_DIR" "$DATASET" || ! mountpoint -q "$SRC_DIR"; then
        log "ERROR: the dataset did not mount at $SRC_DIR."
        put_back
        exit 1
    fi
    COUNT_NEW=$(find "$SRC_DIR" -xdev | wc -l)
    if [ "$COUNT_NEW" -ne "$COUNT_SRC" ]; then
        log "ERROR: $SRC_DIR shows $COUNT_NEW entries, expected $COUNT_SRC."
        put_back
        exit 1
    fi
    rmdir "$STAGE_DIR" 2>/dev/null
    log "OK: $DATASET is mounted at $SRC_DIR with $COUNT_NEW entries."
    if qm start "$VM_ID"; then
        log "DONE cutover: VM $VM_ID started on the new dataset. The old folder is kept at $OLD_DIR."
        zfs list -o name,used,avail,quota,mountpoint "$DATASET" | tee -a "$LOG_FILE"
        exit 0
    fi
    log "ERROR: VM $VM_ID did not start on the new dataset."
    put_back
    exit 1

# ---------------- Rollback by hand ----------------
elif [ "$ACTION" = "rollback" ]; then
    if [ ! -d "$OLD_DIR" ]; then
        log "ERROR: $OLD_DIR does not exist, so there is nothing to roll back to. Nothing was changed."
        exit 1
    fi
    if vm_running && ! qm shutdown "$VM_ID" --timeout "$SHUTDOWN_TIMEOUT"; then
        log "ERROR: VM $VM_ID did not shut down. Nothing was changed."
        exit 1
    fi
    if put_back; then
        log "DONE rollback. The dataset $DATASET still exists at $STAGE_DIR and was not removed."
        exit 0
    fi
    exit 1

else
    echo "Usage: bash $0 facts | backup | backup-verify | prepare | status | cutover | rollback"
    exit 1
fi

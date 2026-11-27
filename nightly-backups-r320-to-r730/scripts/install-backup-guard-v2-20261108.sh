#!/bin/bash
#
# Script:   install-backup-guard-v2-20261108.sh
# Author:   SteelByte
# Date:     2026-11-08
# Purpose:  R320: make the nightly library backup's delete guard tell a
#           rename from a real deletion.
#           Before: any rename (old name deleted on the R730 copy) counted
#           as a deletion, so one night of renames blocked every night after.
#           After: a deleted video counts as renamed when a newly added video
#           has exactly the same size in bytes as the old file had in the
#           snapshot that was last pushed. Only real deletions plus changed
#           videos count toward GUARD_MAX (still 5). The log line shows both.
#           1. Back up homelab-nightly-backup.sh.
#           2. Patch it (three exact-text edits; stops if any text differs).
#           3. Syntax check; on any failure the backup is put back.
#           4. Record which snapshot was last pushed (needed for the sizes).
#           5. Read-only live check: dry run against the R730 copy.
# Usage:    bash /root/install-backup-guard-v2-20261108.sh    (as root on the R320)
#

# ---------------- Variables ----------------
EXPECTED_HOST="STEELBYTE-R320"
SCRIPT="/usr/local/sbin/homelab-nightly-backup.sh"
STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP="$SCRIPT.bak-$STAMP"
LOG_FILE="/var/log/install-backup-guard.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

restore() {
    if cp -p "$BACKUP" "$SCRIPT"; then
        log "ROLLBACK: $SCRIPT put back from $BACKUP"
    else
        log "ROLLBACK FAILED: copy $BACKUP back to $SCRIPT by hand"
    fi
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
[ -f "$SCRIPT" ] || fail "$SCRIPT not found. Nothing was changed."
if grep -q 'rename_count()' "$SCRIPT"; then
    log "OK: $SCRIPT already has the rename-aware guard. Nothing was changed."
    exit 0
fi
"$SCRIPT" status 2>/dev/null | grep -q 'nightly backup: not running' || fail "the nightly backup is running now. Run this again after it ends. Nothing was changed."
command -v python3 >/dev/null || fail "python3 is missing. Nothing was changed."

# ---------------- 1. Backup ----------------
cp -p "$SCRIPT" "$BACKUP" || fail "could not back up $SCRIPT. Nothing was changed."
log "OK 1: backup $BACKUP"

# ---------------- 2. Patch ----------------
if ! python3 -I - "$SCRIPT" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
edits = [
("library_backup() {\n",
 '''rename_count() {
    # $1 = itemized rsync dry run, $2 = folder of the snapshot last pushed,
    # $3 = folder of the new snapshot. Prints how many deleted videos are
    # renames: a newly added video has exactly the same size in bytes.
    local p s n=0
    local -A newsz=()
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        s="$(stat -c %s -- "$3/$p" 2>/dev/null)" || continue
        newsz[$s]=$(( ${newsz[$s]:-0} + 1 ))
    done < <(printf '%s\\n' "$1" | grep -E '^[<>]f\\+{9} ' | grep -Ei "$VIDEO_RE" | sed -E 's/^[<>]f\\+{9} //')
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        [ -f "$2/$p" ] || continue
        s="$(stat -c %s -- "$2/$p" 2>/dev/null)" || continue
        if [ "${newsz[$s]:-0}" -gt 0 ]; then
            newsz[$s]=$(( newsz[$s] - 1 ))
            n=$((n + 1))
        fi
    done < <(printf '%s\\n' "$1" | grep '^\\*deleting ' | grep -Ei "$VIDEO_RE" | sed -E 's/^\\*deleting +//')
    echo "$n"
}

library_backup() {
'''),
('''    log "LIBRARY: videos new $added, changed $changed, deleted $deleted"
    if [ $((deleted + changed)) -gt "$GUARD_MAX" ]; then
        event library guard "push refused: $deleted videos would be deleted and $changed changed on the R730 copy (limit $GUARD_MAX). Snapshot $snap kept. Check the library before the next run."
        log "GUARD: push refused, $deleted deleted + $changed changed is over $GUARD_MAX. Snapshot $snap kept."
''',
'''    # v2 guard: a deleted video that reappears under a new name (same size
    # in bytes as in the snapshot last pushed) is a rename, not a deletion
    local renamed=0 old_snap old_src
    old_snap="$(cat "$STATE_DIR/last-ok-library-snap" 2>/dev/null)"
    old_src="$LIB_MOUNT/.zfs/snapshot/${old_snap#*@}/"
    if [ "$deleted" -gt 0 ] && [ -n "$old_snap" ] && [ -d "$old_src" ]; then
        renamed="$(rename_count "$dry" "$old_src" "$src")"
    fi
    log "LIBRARY: videos new $added, changed $changed, deleted $deleted ($renamed of them renamed)"
    if [ $((deleted - renamed + changed)) -gt "$GUARD_MAX" ]; then
        event library guard "push refused: $((deleted - renamed)) videos would be deleted ($renamed more renamed) and $changed changed on the R730 copy (limit $GUARD_MAX). Snapshot $snap kept. Check the library before the next run."
        log "GUARD: push refused, $((deleted - renamed)) deleted (not counting $renamed renamed) + $changed changed is over $GUARD_MAX. Snapshot $snap kept."
'''),
('''    touch "$STATE_DIR/last-ok-library"
''',
'''    touch "$STATE_DIR/last-ok-library"
    echo "$snap" > "$STATE_DIR/last-ok-library-snap"
'''),
]
for old, new in edits:
    if s.count(old) != 1:
        print("PATCH STOP: expected text found %d times: %s" % (s.count(old), old.strip().splitlines()[0][:70]))
        sys.exit(1)
    s = s.replace(old, new)
open(p, "w", encoding="utf-8").write(s)
print("PATCHED")
PY
then
    restore
    fail "the script's text is not what was expected (see PATCH STOP above); the original is back in place"
fi
if ! bash -n "$SCRIPT"; then
    restore
    fail "the patched script failed the syntax check; the original is back in place"
fi
for M in 'rename_count()' 'last-ok-library-snap' 'of them renamed'; do
    grep -q "$M" "$SCRIPT" || { restore; fail "marker '$M' missing after the patch; the original is back in place"; }
done
log "OK 2-3: guard patched and syntax checked"

# ---------------- 4. Record the snapshot last pushed ----------------
eval "$(grep -E '^[A-Z_]+="' "$SCRIPT")"
OK_TIME="$(stat -c %Y "$STATE_DIR/last-ok-library" 2>/dev/null)"
LAST_SNAP=""
if [ -n "$OK_TIME" ]; then
    LAST_SNAP="$(zfs list -Hp -t snapshot -o name,creation -s creation -d 1 "$LIB_DATASET" \
        | awk -v t="$OK_TIME" -v pre="@$LIB_SNAP_PREFIX-" 'index($1, pre) && $2 <= t {n=$1} END {print n}')"
fi
if [ -n "$LAST_SNAP" ]; then
    echo "$LAST_SNAP" > "$STATE_DIR/last-ok-library-snap"
    log "OK 4: snapshot last pushed: $LAST_SNAP"
else
    log "WARNING 4: could not tell which snapshot was last pushed; tonight's run guards the old way, and every run after a successful push uses the new guard"
fi

# ---------------- 5. Read-only live check ----------------
eval "$(sed -n '/^rename_count() {/,/^}/p' "$SCRIPT")"
LIB_MOUNT="$(zfs get -H -o value mountpoint "$LIB_DATASET")"
DRY="$(rsync $LIB_RSYNC_OPTS --delete --dry-run --itemize-changes -e "ssh -i $LIB_KEY -o BatchMode=yes -o StrictHostKeyChecking=accept-new" "$LIB_MOUNT/" "root@$BACKUP_HOST:/" 2>&1)"
RC=$?
if [ "$RC" -ne 0 ]; then
    log "WARNING 5: the dry run against $BACKUP_HOST failed (rsync exit $RC); the patch is in place, send this output"
    exit 0
fi
DEL="$(printf '%s\n' "$DRY" | grep '^\*deleting ' | grep -Eci "$VIDEO_RE")"
REN=0
if [ -n "$LAST_SNAP" ] && [ "$DEL" -gt 0 ]; then
    REN="$(rename_count "$DRY" "$LIB_MOUNT/.zfs/snapshot/${LAST_SNAP#*@}/" "$LIB_MOUNT/")"
fi
log "5: library now vs the R730 copy: deleted $DEL, of them renamed $REN, counted toward the limit $((DEL - REN))"
log "DONE: rename-aware guard installed. Tonight's 01:15 run logs 'deleted N (M of them renamed)'."
exit 0

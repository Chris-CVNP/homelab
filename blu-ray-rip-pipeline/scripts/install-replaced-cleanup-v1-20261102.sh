#!/bin/bash
#
# Script:   install-replaced-cleanup-v1-20261102.sh
# Author:   SteelByte
# Date:     2026-11-02
# Purpose:  On the R320: when VM 204 replaces a library file, the old copy
#           is kept in the hidden folder .replaced/<job> inside the library
#           (Jellyfin skips it). VM 204's key cannot delete, so the R320
#           removes each .replaced/<job> folder 30 days after it was made.
#           Installs /usr/local/sbin/replaced-cleanup.sh and a daily timer
#           (05:15), then runs it once in list-only mode as the test.
# Usage:    bash /root/install-replaced-cleanup-v1-20261102.sh   (as root on the R320)
#

# ---------------- Variables ----------------
EXPECTED_HOST="STEELBYTE-R320"
LIBRARY="/mnt/pve/ripshare/movies"
CLEAN_BIN="/usr/local/sbin/replaced-cleanup.sh"
UNIT_DIR="/etc/systemd/system"
LOG_FILE="/var/log/install-replaced-cleanup.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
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
[ -d "$LIBRARY/Movies" ] || fail "$LIBRARY does not look like the library. Nothing was changed."

# ---------------- 1. Cleanup script ----------------
cat > "$CLEAN_BIN" <<'CLEAN'
#!/bin/bash
#
# Script:   replaced-cleanup.sh   (installed by install-replaced-cleanup-v1-20261102.sh)
# Author:   SteelByte
# Date:     2026-11-02
# Purpose:  Delete library .replaced/<job> folders older than 30 days.
# Usage:    replaced-cleanup.sh [--list]     (--list shows, deletes nothing)
#

# ---------------- Variables ----------------
HOLD="/mnt/pve/ripshare/movies/.replaced"
DAYS=30
LOG_FILE="/var/log/replaced-cleanup.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# ---------------- Main ----------------
if [ ! -d "$HOLD" ]; then
    log "OK: no $HOLD folder, nothing to clean"
    exit 0
fi
find "$HOLD" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended -regex '.*/[0-9]{8}-[0-9]{6}' -mtime +"$DAYS" -print0 |
while IFS= read -r -d '' DIR; do
    if [ "${1:-}" = "--list" ]; then
        log "WOULD DELETE: $DIR"
    else
        rm -rf -- "$DIR" && log "DELETED: $DIR (older than $DAYS days)"
    fi
done
log "OK: $(find "$HOLD" -mindepth 1 -maxdepth 1 -type d | wc -l) replaced-file folder(s) kept in $HOLD"
exit 0
CLEAN
chmod 750 "$CLEAN_BIN"
bash -n "$CLEAN_BIN" || fail "$CLEAN_BIN has a syntax error"
log "OK 1: $CLEAN_BIN installed"

# ---------------- 2. Daily timer ----------------
cat > "$UNIT_DIR/replaced-cleanup.service" <<'UNIT'
[Unit]
Description=Delete replaced library files older than 30 days

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/replaced-cleanup.sh
UNIT
cat > "$UNIT_DIR/replaced-cleanup.timer" <<'UNIT'
[Unit]
Description=Daily cleanup of replaced library files, 05:15

[Timer]
OnCalendar=*-*-* 05:15:00
Persistent=true

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now replaced-cleanup.timer > /dev/null 2>&1 || fail "could not enable replaced-cleanup.timer"
log "OK 2: replaced-cleanup.timer on, next: $(systemctl show replaced-cleanup.timer -p NextElapseUSecRealtime --value)"

# ---------------- 3. Test (list only) ----------------
"$CLEAN_BIN" --list || fail "test run failed"
log "DONE: old copies in $LIBRARY/.replaced are deleted after 30 days."
exit 0

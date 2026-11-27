#!/bin/bash
#
# Script:   install-ripreplace-v5-20261102.sh
# Author:   SteelByte
# Date:     2026-11-02
# Purpose:  VM 204 release v5: Replace and kept encodes.
#           1. rip-analyze.py: teasers much shorter than the show's TMDB
#              episodes are left out of the numbering; an episode or movie
#              already in Jellyfin is compared by running time and Replace
#              is suggested when the library copy is much shorter; the
#              library's episodes and minutes go to the desktop pop-up.
#           2. rip-plan.py: a fourth column, Replace; a Replace file goes
#              over the existing file Jellyfin reports for that episode.
#           3. rip-encode.sh: Replace files go over the library copy with
#              the old one moved to .replaced/<job> (plus .ignore); other
#              name clashes still fail the job. A library failure keeps the
#              encodes for the retry. New: rip-encode.sh replace JOB EP...
#           Files are swapped in with a rename, so a run already in
#           progress finishes on the old version. Backups *.bak-<stamp>.
# Usage:    sudo bash ~/install-ripreplace-v5-20261102.sh    (run on VM 204)
#

# ---------------- Variables ----------------
EXPECTED_HOST="RipEncode-01"
SRC_DIR="/home/****"
LIB_DIR="/usr/local/lib/homelab-rip"
ENCODE_SCRIPT="/usr/local/sbin/rip-encode.sh"
STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_FILE="/var/log/install-ripreplace-v5.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

# copy next to the target, then rename over it (a running script keeps the old file)
swap_in() {
    local src="$1" dest="$2" mode="$3"
    cp -p "$dest" "$dest.bak-$STAMP" || return 1
    install -m "$mode" -o root -g root "$src" "$dest.new-$STAMP" || return 1
    mv -f "$dest.new-$STAMP" "$dest"
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
for F in rip-encode-v5-20261102.sh rip-plan-v5-20261102.py rip-analyze-v5-20261102.py; do
    [ -s "$SRC_DIR/$F" ] || fail "$SRC_DIR/$F is missing. Nothing was changed."
done
bash -n "$SRC_DIR/rip-encode-v5-20261102.sh" || fail "rip-encode-v5 has a syntax error. Nothing was changed."
python3 -m py_compile "$SRC_DIR/rip-plan-v5-20261102.py" "$SRC_DIR/rip-analyze-v5-20261102.py" 2>/dev/null || fail "a Python file has a syntax error. Nothing was changed."
grep -q 'replace JOB EPISODE' "$SRC_DIR/rip-encode-v5-20261102.sh" || fail "rip-encode-v5 is not the v5 version. Nothing was changed."

# ---------------- 1 to 3. Install ----------------
swap_in "$SRC_DIR/rip-analyze-v5-20261102.py" "$LIB_DIR/rip-analyze.py" 755 || fail "could not install rip-analyze.py"
swap_in "$SRC_DIR/rip-plan-v5-20261102.py" "$LIB_DIR/rip-plan.py" 755 || fail "could not install rip-plan.py"
swap_in "$SRC_DIR/rip-encode-v5-20261102.sh" "$ENCODE_SCRIPT" 750 || fail "could not install rip-encode.sh"
log "OK 1-3: rip-analyze.py, rip-plan.py and rip-encode.sh installed (backups *.bak-$STAMP)"

# ---------------- 4. Live checks ----------------
TEST="$(python3 -I "$LIB_DIR/rip-analyze.py" jellyfin-test "House of the Dragon" 1 2>&1)"
log "OK 4: Jellyfin running times readable: $TEST"
if systemctl is-active --quiet rip-encode.service; then
    log "NOTE: an encode is running now; it finishes on the old version, the next job uses v5"
fi
log "DONE: v5 installed. Failed jobs: $(ls /srv/scratch/failed 2>/dev/null | tr '\n' ' ')"
exit 0

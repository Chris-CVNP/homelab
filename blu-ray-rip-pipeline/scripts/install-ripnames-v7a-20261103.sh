#!/bin/bash
#
# Script:   install-ripnames-v7a-20261103.sh
# Author:   SteelByte
# Date:     2026-11-03
# Purpose:  VM 204 release v7a.
#           1. ripnames.py v2: Wikipedia two-part rows ("1/2" with Title and
#              AltTitle) count as two episodes with their own names; a source
#              that numbers the season differently is not used for names.
#           2. rip-analyze.py v7a: names only from sources numbered like the
#              episode numbers (Good Witch S1: Wikipedia's 10, not TMDB's 8).
#           3. Live test: Wikipedia must give Good Witch season 1 as E01-E10.
#           Backups *.bak-<stamp>.
# Usage:    bash /home/****/install-ripnames-v7a-20261103.sh    (as root on VM 204)
#

# ---------------- Variables ----------------
EXPECTED_HOST="RipEncode-01"
SRC_DIR="/home/****"
LIB_DIR="/usr/local/lib/homelab-rip"
STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_FILE="/var/log/install-ripnames-v7a.log"
F_NAMES="ripnames-v2-20261103.py"
F_ANALYZE="rip-analyze-v7a-20261103.py"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

swap_in() {
    local src="$1" dest="$2" mode="$3"
    [ -f "$dest" ] && { cp -p "$dest" "$dest.bak-$STAMP" || return 1; }
    install -m "$mode" -o root -g root "$src" "$dest.new-$STAMP" || return 1
    mv -f "$dest.new-$STAMP" "$dest"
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
for F in "$F_NAMES" "$F_ANALYZE"; do
    [ -s "$SRC_DIR/$F" ] || fail "$SRC_DIR/$F is missing. Nothing was changed."
done
python3 -m py_compile "$SRC_DIR/$F_NAMES" "$SRC_DIR/$F_ANALYZE" 2>/dev/null || fail "a Python file has a syntax error. Nothing was changed."
find "$SRC_DIR" -maxdepth 1 -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null
grep -q 'count=len(rt)' "$SRC_DIR/$F_ANALYZE" || fail "$F_ANALYZE is not v7a. Nothing was changed."
grep -q 'AltTitle' "$SRC_DIR/$F_NAMES" || fail "$F_NAMES is not v2. Nothing was changed."

# ---------------- 1 and 2. Install ----------------
swap_in "$SRC_DIR/$F_NAMES" "$LIB_DIR/ripnames.py" 644 || fail "could not install ripnames.py"
swap_in "$SRC_DIR/$F_ANALYZE" "$LIB_DIR/rip-analyze.py" 755 || fail "could not install rip-analyze.py"
log "OK 1-2: ripnames.py v2 and rip-analyze.py v7a installed (backups *.bak-$STAMP)"

# ---------------- 3. Live test ----------------
RESULT="$(python3 -I - <<'PY'
import importlib.util
s = importlib.util.spec_from_file_location("rn", "/usr/local/lib/homelab-rip/ripnames.py"); rn = importlib.util.module_from_spec(s); s.loader.exec_module(rn)
w = rn.wikipedia_season("Good Witch", 1)
print("%d episodes: %s" % (len(w), "; ".join("E%02d %s" % (n, w[n][0]) for n in sorted(w))))
PY
)"
log "3: Wikipedia, Good Witch season 1: $RESULT"
case "$RESULT" in
    "10 episodes:"*) log "DONE: v7a installed and Wikipedia's split episodes read correctly." ;;
    *) fail "Wikipedia did not give 10 episodes for Good Witch season 1 (see above). v7a is installed; send this output." ;;
esac
exit 0

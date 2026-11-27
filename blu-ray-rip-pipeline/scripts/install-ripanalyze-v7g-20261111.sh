#!/bin/bash
#
# Script:   install-ripanalyze-v7g-20261111.sh
# Author:   SteelByte
# Date:     2026-11-11
# Purpose:  VM 204: rip-analyze.py v7g.
#           1. Disc record fix: Orange Is the New Black S1 disc 2 titles set
#              by length to E05 (54:16), E06 (56:14), E07 (56:40). Backup
#              discs.json.bak-<stamp>.
#           2. A disc's record is merged from the record file, VM 204's queue
#              and the desktop's waiting rips. Before, the newest source
#              replaced the rest, so the one-title disc 2 job (E05) hid E06
#              and E07 and disc 3 was numbered from E06.
#           3. Episodes on record for another disc of the season are never
#              offered again by the running time matches.
#           Live test against TMDB with OITNB S1 disc 3's real lengths; if it
#           does not give E08 to E10, v7f is put back automatically.
#           Backup rip-analyze.py.bak-<stamp>.
# Usage:    bash /home/****/install-ripanalyze-v7g-20261111.sh    (as root on VM 204)
#

# ---------------- Variables ----------------
EXPECTED_HOST="RipEncode-01"
SRC_DIR="/home/****"
LIB_DIR="/usr/local/lib/homelab-rip"
DEST="$LIB_DIR/rip-analyze.py"
F_ANALYZE="rip-analyze-v7g-20261111.py"
LEDGER="/var/lib/homelab-rip/discs.json"
STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_FILE="/var/log/install-ripanalyze-v7g.log"
TEST_SCAN="/tmp/v7g-test-scan-$STAMP.json"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    rm -f "$TEST_SCAN"
    exit 1
}

restore() {
    if cp -p "$DEST.bak-$STAMP" "$DEST"; then
        log "ROLLBACK: v7f put back from $DEST.bak-$STAMP"
    else
        log "ROLLBACK FAILED: copy $DEST.bak-$STAMP back to $DEST by hand"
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
[ -s "$SRC_DIR/$F_ANALYZE" ] || fail "$SRC_DIR/$F_ANALYZE is missing. Nothing was changed."
python3 -m py_compile "$SRC_DIR/$F_ANALYZE" 2>/dev/null || fail "$F_ANALYZE has a syntax error. Nothing was changed."
find "$SRC_DIR" -maxdepth 1 -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null
grep -q 'v7g: merge, never replace' "$SRC_DIR/$F_ANALYZE" || fail "$F_ANALYZE is not v7g. Nothing was changed."
grep -q 'v7f: a copy must match another title to the byte' "$DEST" || fail "the installed rip-analyze.py is not v7f. Nothing was changed."
[ -s "$LEDGER" ] || fail "$LEDGER is missing. Nothing was changed."

# ---------------- 1. Disc record fix ----------------
cp -p "$LEDGER" "$LEDGER.bak-$STAMP" || fail "could not back up $LEDGER. Nothing was changed."
FIX="$(python3 -I - "$LEDGER" <<'PY' 2>&1
import json, os, sys
f = sys.argv[1]
d = json.load(open(f, encoding="utf-8"))
want = {3256: 5, 3374: 6, 3400: 7}
found = 0
for r in d.get("discs", []):
    if r.get("title") == "Orange Is the New Black" and int(r.get("season") or 1) == 1 and int(r.get("disc") or 0) == 2:
        found += 1
        for t in r.get("titles") or []:
            dur = t.get("duration")
            new = next((e for s, e in want.items() if dur and abs(int(dur) - s) <= 3), None)
            if new is not None:
                print("disc 2 title %s (%s s): episode %s -> %d" % (t.get("id"), dur, t.get("episode"), new))
                t["episode"] = new
tmp = f + ".tmp"
json.dump(d, open(tmp, "w", encoding="utf-8"), indent=1)
os.replace(tmp, f)
print("disc 2 records found: %d" % found)
PY
)" || fail "disc record fix failed: $FIX (backup $LEDGER.bak-$STAMP)"
printf '%s\n' "$FIX" | tee -a "$LOG_FILE"
log "OK 1: disc record checked (backup $LEDGER.bak-$STAMP)"

# ---------------- 2. Install ----------------
cp -p "$DEST" "$DEST.bak-$STAMP" || fail "could not back up $DEST. Nothing else was changed."
install -m 755 -o root -g root "$SRC_DIR/$F_ANALYZE" "$DEST.new-$STAMP" || fail "could not stage the new file. Nothing else was changed."
mv -f "$DEST.new-$STAMP" "$DEST" || fail "could not install $DEST"
log "OK 2: rip-analyze.py v7g installed (backup $DEST.bak-$STAMP)"

# ---------------- 3. Live test ----------------
cat > "$TEST_SCAN" <<'JSON'
{"disc_name": "Orange is the New Black: Season 1: Disc 3",
 "override": {"category": "tv", "title": "Orange Is the New Black", "season": 1, "disc": 3},
 "titles": [
 {"id": 0, "duration": 3506, "size": 0, "source": "", "segments": "", "chapters": 0},
 {"id": 1, "duration": 3511, "size": 0, "source": "", "segments": "", "chapters": 0},
 {"id": 2, "duration": 3202, "size": 0, "source": "", "segments": "", "chapters": 0},
 {"id": 3, "duration": 454, "size": 0, "source": "", "segments": "", "chapters": 0},
 {"id": 4, "duration": 394, "size": 0, "source": "", "segments": "", "chapters": 0}]}
JSON
RESULT="$(python3 -I - "$TEST_SCAN" <<'PY' 2>&1
import importlib.util, sys
s = importlib.util.spec_from_file_location("ra", "/usr/local/lib/homelab-rip/rip-analyze.py"); ra = importlib.util.module_from_spec(s); s.loader.exec_module(ra)
recs = ra.ledger_discs("tv", "Orange Is the New Black", 1)
for n in sorted(recs):
    print("on record: disc %d episodes %s" % (n, ra.record_eps(recs[n])))
o = ra.analyze(sys.argv[1])
for n in o["notes"]:
    print("note: " + n)
for t in o["titles"]:
    if t["select"]:
        print("title %s = E%02d %s" % (t["id"], t["episode"], t.get("name") or ""))
eps = sorted(t["episode"] for t in o["titles"] if t["select"])
print("%s | %s | S%s disc %s | episodes %s" % (o["category"], o["title"], o["season"], o["disc"], eps))
PY
)"
rm -f "$TEST_SCAN"
printf '%s\n' "$RESULT" | tee -a "$LOG_FILE"
LAST="$(printf '%s\n' "$RESULT" | tail -n 1)"
case "$LAST" in
    "tv | Orange Is the New Black | S1 disc 3 | episodes [8, 9, 10]")
        log "DONE: v7g installed; OITNB S1 disc 3 reads as E08 to E10" ;;
    *)
        restore
        fail "the live test did not give disc 3 as E08 to E10 (see above); v7f is back in place, the disc record fix stays (backup $LEDGER.bak-$STAMP). Send this output" ;;
esac
exit 0

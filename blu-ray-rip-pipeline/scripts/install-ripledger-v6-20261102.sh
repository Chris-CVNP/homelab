#!/bin/bash
#
# Script:   install-ripledger-v6-20261102.sh
# Author:   SteelByte
# Date:     2026-11-02
# Purpose:  VM 204 release v6: the TV disc record.
#           1. rip-analyze.py v6: numbers each disc from the disc record
#              (a disc seen before gets last time's numbers; a new disc
#              starts after the previous disc on record), uses a Blu-ray's
#              own disc number, plus everything from v5c.
#           2. rip-plan.py v6: record / records commands.
#           3. rip-encode.sh v6: records each TV disc that reaches the library.
#           4. Seeds the record with the discs already ripped and checked:
#              Yellowstone season 3 discs 1 to 4, House of the Dragon
#              season 1 discs 1 to 3 (records already there are merged).
#           5. Live test: VM 204 analyses Yellowstone disc 4's real title
#              list against TMDB, Jellyfin and the record.
#           Files are swapped in with a rename (a running encode finishes on
#           the old version). Backups *.bak-<stamp>.
# Usage:    bash /home/****/install-ripledger-v6-20261102.sh    (as root on VM 204)
#

# ---------------- Variables ----------------
EXPECTED_HOST="RipEncode-01"
SRC_DIR="/home/****"
LIB_DIR="/usr/local/lib/homelab-rip"
ENCODE_SCRIPT="/usr/local/sbin/rip-encode.sh"
LEDGER="/var/lib/homelab-rip/discs.json"
STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_FILE="/var/log/install-ripledger-v6.log"
TMP_DIR="$(mktemp -d)"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    rm -rf "$TMP_DIR"
    exit 1
}

swap_in() {
    local src="$1" dest="$2" mode="$3"
    cp -p "$dest" "$dest.bak-$STAMP" || return 1
    install -m "$mode" -o root -g root "$src" "$dest.new-$STAMP" || return 1
    mv -f "$dest.new-$STAMP" "$dest"
}

# seed one disc: show, season, disc number, disc name, episodes
seed() {
    local show="$1" season="$2" disc="$3" name="$4" eps="$5"
    python3 -I - "$TMP_DIR/seed.json" "$show" "$season" "$disc" "$name" "$eps" <<'PY'
import json, sys
path, show, season, disc, name, eps = sys.argv[1:]
json.dump({"job": "seed", "meta": {"category": "tv", "title": show, "season": int(season), "disc": int(disc),
           "disc_name": name, "titles": [{"id": None, "duration": None, "episode": int(e)} for e in eps.split(",")]}},
          open(path, "w"))
PY
    python3 -I "$LIB_DIR/rip-plan.py" record "$TMP_DIR/seed.json" || return 1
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
for F in rip-encode-v6-20261102.sh rip-plan-v6-20261102.py rip-analyze-v6-20261102.py; do
    [ -s "$SRC_DIR/$F" ] || fail "$SRC_DIR/$F is missing. Nothing was changed."
done
bash -n "$SRC_DIR/rip-encode-v6-20261102.sh" || fail "rip-encode-v6 has a syntax error. Nothing was changed."
python3 -m py_compile "$SRC_DIR/rip-plan-v6-20261102.py" "$SRC_DIR/rip-analyze-v6-20261102.py" 2>/dev/null || fail "a Python file has a syntax error. Nothing was changed."
grep -q 'def ledger_discs' "$SRC_DIR/rip-analyze-v6-20261102.py" || fail "rip-analyze-v6 is not the v6 version. Nothing was changed."

# ---------------- 1 to 3. Install ----------------
swap_in "$SRC_DIR/rip-analyze-v6-20261102.py" "$LIB_DIR/rip-analyze.py" 755 || fail "could not install rip-analyze.py"
swap_in "$SRC_DIR/rip-plan-v6-20261102.py" "$LIB_DIR/rip-plan.py" 755 || fail "could not install rip-plan.py"
swap_in "$SRC_DIR/rip-encode-v6-20261102.sh" "$ENCODE_SCRIPT" 750 || fail "could not install rip-encode.sh"
mkdir -p "$(dirname "$LEDGER")"
log "OK 1-3: rip-analyze.py, rip-plan.py and rip-encode.sh v6 installed (backups *.bak-$STAMP)"

# ---------------- 4. Seed the record ----------------
[ -f "$LEDGER" ] && cp -p "$LEDGER" "$LEDGER.bak-$STAMP"
seed "Yellowstone" 3 1 "Yellowstone_ Season Three Disc 1#8A39" "1,2,3" || fail "seed failed"
seed "Yellowstone" 3 2 "Yellowstone_ Season Three Disc 2#BA5A" "4,5,6" || fail "seed failed"
seed "Yellowstone" 3 3 "Yellowstone_ Season Three Disc 3#AA7B" "7,8,9" || fail "seed failed"
seed "Yellowstone" 3 4 "Yellowstone_ Season Three Disc 4#DA9C" "10" || fail "seed failed"
seed "House of the Dragon" 1 1 "" "1,2" || fail "seed failed"
seed "House of the Dragon" 1 2 "HOUSE_OF_THE_DRAGON_S1_DISC_2" "3,4" || fail "seed failed"
seed "House of the Dragon" 1 3 "HOUSE_OF_THE_DRAGON_S1_DISC_3" "5,6" || fail "seed failed"
chmod 644 "$LEDGER"
log "OK 4: disc record seeded:"
python3 -I "$LIB_DIR/rip-plan.py" records "Yellowstone" 3 | tee -a "$LOG_FILE"
python3 -I "$LIB_DIR/rip-plan.py" records "House of the Dragon" 1 | tee -a "$LOG_FILE"

# ---------------- 5. Live test ----------------
python3 -I - "$TMP_DIR/scan.json" <<'PY'
import json, sys
d = [497, 2855, 2490, 207, 247, 270, 712, 627, 692, 682, 852, 612, 732, 732, 692]
json.dump({"disc_name": "Yellowstone_ Season Three Disc 4#DA9C", "volume": "",
           "titles": [{"id": i, "duration": x, "source": "", "segments": ""} for i, x in enumerate(d)], "pending": []},
          open(sys.argv[1], "w"))
PY
RESULT="$(python3 -I "$LIB_DIR/rip-analyze.py" analyze "$TMP_DIR/scan.json" 2>/dev/null | python3 -I -c '
import json, sys
o = json.load(sys.stdin)
eps = ["title %d = E%02d (%s)" % (t["id"], t["episode"], "rip" if t["select"] else "unticked: " + t["reason"][:45]) for t in o["titles"] if t["episode"]]
print("%s S%s disc %s: %s" % (o["title"], o["season"], o["disc"], "; ".join(eps) or "no episodes"))
for n in o["notes"]: print("   note: " + n)')"
log "OK 5: live test, Yellowstone disc 4: $RESULT"
rm -rf "$TMP_DIR"
log "DONE: v6 installed. Each TV disc that reaches the library is now recorded."
exit 0

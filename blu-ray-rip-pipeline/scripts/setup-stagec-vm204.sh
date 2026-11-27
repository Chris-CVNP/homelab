#!/bin/bash
#
# Script:   setup-stagec-vm204.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Stage C on VM 204.
#           1. Installs rip-analyze.py and rip-analyze.sh. When the desktop
#              uploads a disc scan (/incoming/scan-<stamp>.req), VM 204
#              answers with suggestions in /results/scan-<stamp>.sug within
#              seconds (rip-analyze.path).
#           2. Installs the updated rip-encode.sh, which asks Jellyfin to scan
#              after every file it adds.
#           3. Tests: Jellyfin episode lookup for Mayor of Kingstown season 1,
#              a full analysis of the Mayor disc 1 scan, and one Jellyfin
#              library scan request.
# Usage:    sudo bash ~/setup-stagec-vm204.sh    (run on VM 204)
#

# ---------------- Variables ----------------
EXPECTED_HOST="RipEncode-01"
SRC_ANALYZE="/home/****/rip-analyze.py"
SRC_ENCODE="/home/****/rip-encode.sh"
ANALYZE_PY="/usr/local/lib/homelab-rip/rip-analyze.py"
ANALYZE_SH="/usr/local/sbin/rip-analyze.sh"
ENCODE_SCRIPT="/usr/local/sbin/rip-encode.sh"
JF_KEY="/home/****/.config/homelab-rip/jellyfin.key"
UNIT_DIR="/etc/systemd/system"
LOG_FILE="/var/log/setup-stagec-vm204.log"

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
    echo "ERROR: run with sudo."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
for F in "$SRC_ANALYZE" "$SRC_ENCODE" "$JF_KEY"; do
    [ -s "$F" ] || fail "$F is missing. Nothing was changed."
done
python3 -m py_compile "$SRC_ANALYZE" 2>/dev/null || fail "$SRC_ANALYZE has a syntax error. Nothing was changed."
bash -n "$SRC_ENCODE" || fail "$SRC_ENCODE has a syntax error. Nothing was changed."

# ---------------- 1. Analyzer ----------------
install -d -m 755 -o root -g root "$(dirname "$ANALYZE_PY")"
install -m 755 -o root -g root "$SRC_ANALYZE" "$ANALYZE_PY"
cat > "$ANALYZE_SH" <<'EOF'
#!/bin/bash
#
# Script:   rip-analyze.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Answer each desktop disc scan in /srv/scratch/drop/incoming
#           (scan-<stamp>.req) with suggestions in
#           /srv/scratch/drop/results/scan-<stamp>.sug (readable by ****).
#           Started by rip-analyze.path.
# Usage:    rip-analyze.sh    (run by systemd as root)
#

# ---------------- Variables ----------------
INCOMING="/srv/scratch/drop/incoming"
RESULTS="/srv/scratch/drop/results"
ANALYZE_PY="/usr/local/lib/homelab-rip/rip-analyze.py"
LOG_FILE="/var/log/rip-analyze.log"
MAX_BYTES=1048576

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# ---------------- Main ----------------
for REQ in "$INCOMING"/*.req; do
    [ -e "$REQ" ] || continue
    BASE="$(basename "$REQ" .req)"
    if ! printf '%s' "$BASE" | grep -qE '^scan-[0-9]{8}-[0-9]{6}$' || [ "$(stat -c %s "$REQ")" -gt "$MAX_BYTES" ]; then
        log "BAD: $REQ has an unexpected name or size, deleted"
        rm -f -- "$REQ"
        continue
    fi
    WORKCOPY="$(mktemp)"
    cp -- "$REQ" "$WORKCOPY"
    rm -f -- "$REQ"
    OUT="$RESULTS/$BASE.sug"
    if python3 -I "$ANALYZE_PY" analyze "$WORKCOPY" > "$OUT.tmp" 2>> "$LOG_FILE"; then
        log "OK: $BASE answered: $(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("category"), "|", d.get("title"), "| season", d.get("season"), "|", sum(1 for t in d.get("titles", []) if t.get("select")), "title(s) to rip")' "$OUT.tmp")"
    else
        printf '{"error": "analysis failed on VM 204, see /var/log/rip-analyze.log", "titles": []}\n' > "$OUT.tmp"
        log "FAILED: $BASE could not be analyzed, empty suggestion sent"
    fi
    chown root:**** "$OUT.tmp"
    chmod 640 "$OUT.tmp"
    mv -f "$OUT.tmp" "$OUT"
    rm -f "$WORKCOPY"
done
exit 0
EOF
chmod 750 "$ANALYZE_SH"
bash -n "$ANALYZE_SH" || fail "$ANALYZE_SH has a syntax error"
cat > "$UNIT_DIR/rip-analyze.path" <<'EOF'
[Unit]
Description=Start rip-analyze when the desktop uploads a disc scan

[Path]
PathExistsGlob=/srv/scratch/drop/incoming/*.req
Unit=rip-analyze.service

[Install]
WantedBy=multi-user.target
EOF
cat > "$UNIT_DIR/rip-analyze.service" <<EOF
[Unit]
Description=Suggest rip settings for a desktop disc scan

[Service]
Type=oneshot
ExecStart=$ANALYZE_SH
EOF
systemctl daemon-reload
systemctl enable --now rip-analyze.path > /dev/null 2>&1 || fail "rip-analyze.path did not start"
systemctl is-active --quiet rip-analyze.path || fail "rip-analyze.path is not active"
log "OK 1: $ANALYZE_PY, $ANALYZE_SH and rip-analyze.path installed and watching for *.req"

# ---------------- 2. Encoder with Jellyfin scan ----------------
install -m 750 -o root -g root "$SRC_ENCODE" "$ENCODE_SCRIPT"
log "OK 2: $ENCODE_SCRIPT updated (asks Jellyfin to scan after each added file)"

# ---------------- 3. Tests ----------------
JT="$(python3 -I "$ANALYZE_PY" jellyfin-test "Mayor of Kingstown" 1 2>&1)" || fail "Jellyfin lookup failed: $JT"
log "OK 3: $JT"
SAMPLE="$(mktemp)"
cat > "$SAMPLE" <<'EOF'
{"disc_name": "Mayor of Kingstown - Season 1 - Disc 1", "titles": [
 {"id": 0, "duration": 3957, "source": "00800.mpls", "segments": ""},
 {"id": 1, "duration": 3000, "source": "00801.mpls", "segments": ""},
 {"id": 2, "duration": 3285, "source": "00802.mpls", "segments": ""},
 {"id": 3, "duration": 10242, "source": "00804.mpls", "segments": ""},
 {"id": 4, "duration": 477, "source": "01085.m2ts", "segments": ""},
 {"id": 5, "duration": 427, "source": "01086.m2ts", "segments": ""},
 {"id": 6, "duration": 412, "source": "01087.m2ts", "segments": ""}]}
EOF
python3 -I "$ANALYZE_PY" analyze "$SAMPLE" > "$SAMPLE.out" 2>> "$LOG_FILE" || fail "analysis of the Mayor sample failed"
python3 -I - "$SAMPLE.out" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print("Sample analysis: %s | %s (%s) | season %s | TMDB id %s" % (d["category"], d["title"], d["year"], d["season"], d["tmdb_id"]))
for n in d["notes"]:
    print("  note: " + n)
for t in d["titles"]:
    print("  %-4s title %d  %3d min  %-11s %-8s %-24s %s" % ("RIP" if t["select"] else "skip", t["id"], t["duration"] // 60, t["source"],
          "E%02d" % t["episode"] if t["episode"] else "", t["name"][:24], t["reason"]))
PY
rm -f "$SAMPLE" "$SAMPLE.out"
"$ENCODE_SCRIPT" jf-refresh | tail -n 1
log "DONE: Stage C VM 204 side ready."
exit 0

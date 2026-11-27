#!/bin/bash
#
# Script:   setup-encode-vm204.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Stage B on VM 204: the encode queue.
#           1. Installs ffmpeg (ffprobe checks every encode).
#           2. Builds /srv/scratch/presets/presets.json from SteelByte's two
#              HandBrake presets on VM 200, renamed so they cannot clash with
#              HandBrake's built-in names. The Blu-ray preset is set to peak
#              30 fps (the agreed setting) instead of constant 30, and both
#              are set to no subtitles (no foreign-audio burn-in either).
#           3. Asks for the TMDB key at a hidden prompt (first run only),
#              stores it readable by **** only, and tests it.
#           4. Installs rip-encode.sh, rip-plan.py and the rip-encode path
#              unit (not started yet).
#           5. Ships /var/log/homelab-rip/rip.json to Wazuh.
#           6. Tests: a 60 second sample encode of a waiting or held rip, the
#              library key (write allowed, delete refused), one test alert.
#           7. Starts rip-encode.path, which picks up the waiting job.
# Usage:    sudo bash ~/setup-encode-vm204.sh    (run on VM 204, in a terminal)
#

# ---------------- Variables ----------------
EXPECTED_HOST="RipEncode-01"
RIP_USER="****"
RIP_HOME="/home/****"
SRC_ENCODE="/home/****/rip-encode.sh"
SRC_PLAN="/home/****/rip-plan.py"
ENCODE_SCRIPT="/usr/local/sbin/rip-encode.sh"
PLAN="/usr/local/lib/homelab-rip/rip-plan.py"
USER_PRESETS="/home/****/.var/app/fr.handbrake.ghb/config/ghb/presets.json"
PRESET_DIR="/srv/scratch/presets"
PRESETS="/srv/scratch/presets/presets.json"
TMDB_DIR="/home/****/.config/homelab-rip"
TMDB_KEY="/home/****/.config/homelab-rip/tmdb.key"
LIB_KEY="/home/****/.ssh/id_ed25519_library"
LIB_HOST="10.10.50.10"
EVENT_FILE="/var/log/homelab-rip/rip.json"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
UNIT_DIR="/etc/systemd/system"
STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_FILE="/var/log/setup-encode-vm204.log"
export DEBIAN_FRONTEND=noninteractive

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

as_user() {
    runuser -u "$RIP_USER" -- env HOME="$RIP_HOME" XDG_RUNTIME_DIR="/run/user/$(id -u "$RIP_USER")" "$@"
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
for F in "$SRC_ENCODE" "$SRC_PLAN" "$USER_PRESETS" "$LIB_KEY"; do
    [ -f "$F" ] || fail "$F is missing. Nothing was changed."
done
bash -n "$SRC_ENCODE" || fail "$SRC_ENCODE has a syntax error. Nothing was changed."
python3 -m py_compile "$SRC_PLAN" 2>/dev/null || fail "$SRC_PLAN has a syntax error. Nothing was changed."

# ---------------- 1. ffmpeg ----------------
apt-get install -y -q ffmpeg > /dev/null 2>&1 || fail "ffmpeg install failed"
log "OK 1: ffmpeg installed ($(ffprobe -version | head -n 1 | cut -d' ' -f1-3))"

# ---------------- 2. Presets ----------------
install -d -m 755 -o root -g root "$PRESET_DIR"
python3 -I - "$USER_PRESETS" "$PRESETS" <<'PY' || fail "could not build $PRESETS from your presets"
import json, sys
src, dst = sys.argv[1], sys.argv[2]
d = json.load(open(src))
want = {"Degfault Bluray/Fast 1080p30": "SB Bluray 1080p30",
        "DVD Compressing/DVD Fast 720p30": "SB DVD 720p30"}
found = {}
def walk(items, path=""):
    for x in items:
        if x.get("Folder"):
            walk(x.get("ChildrenArray", []), path + x.get("PresetName", "") + "/")
        elif x.get("Type", 0) == 1 and path + x.get("PresetName", "") in want:
            found[path + x["PresetName"]] = x
walk(d.get("PresetList", []))
missing = [k for k in want if k not in found]
if missing:
    sys.exit("missing preset(s): " + ", ".join(missing))
out = []
for k, new in want.items():
    p = dict(found[k])
    p["PresetName"] = new
    p["Default"] = False
    p["VideoFramerateMode"] = "pfr"
    p["SubtitleTrackSelectionBehavior"] = "none"
    p["SubtitleAddForeignAudioSearch"] = False
    p["SubtitleLanguageList"] = []
    out.append(p)
res = {k: d[k] for k in d if k != "PresetList"}
res["PresetList"] = out
json.dump(res, open(dst, "w"), indent=1)
PY
chmod 644 "$PRESETS"
log "OK 2: $PRESETS built: SB Bluray 1080p30 (RF 22, now peak 30 fps) and SB DVD 720p30 (RF 21, peak 30 fps), both with no subtitles"

# ---------------- 3. TMDB key ----------------
install -d -m 700 -o "$RIP_USER" -g "$RIP_USER" "$TMDB_DIR"
if [ ! -s "$TMDB_KEY" ]; then
    if [ -t 0 ]; then
        read -r -s -p "Paste your TMDB API key or API Read Access Token, then press Enter (nothing is shown): " KEY
        echo
        if [ -n "$KEY" ]; then
            ( umask 077; printf '%s\n' "$KEY" > "$TMDB_KEY" )
            chown "$RIP_USER:$RIP_USER" "$TMDB_KEY"
            chmod 600 "$TMDB_KEY"
        fi
        unset KEY
    else
        log "WARN 3: no terminal, TMDB key not asked for. Episode names will be left out until it is added."
    fi
fi
if [ -s "$TMDB_KEY" ]; then
    if TM="$(as_user python3 -I "$SRC_PLAN" tmdb "$TMDB_KEY" "Mayor of Kingstown" 1 2>&1)"; then
        log "OK 3: TMDB key works (stored in $TMDB_KEY, **** only)"
        printf '%s\n' "$TM"
    else
        log "WARN 3: TMDB test failed: $(printf '%s' "$TM" | tail -n 1). Encodes still work, without episode names."
    fi
fi

# ---------------- 4. Encoder and units ----------------
install -d -m 755 -o root -g root "$(dirname "$PLAN")"
install -m 755 -o root -g root "$SRC_PLAN" "$PLAN"
install -m 750 -o root -g root "$SRC_ENCODE" "$ENCODE_SCRIPT"
install -d -m 750 -o "$RIP_USER" -g "$RIP_USER" /srv/scratch/failed
cat > "$UNIT_DIR/rip-encode.path" <<'EOF'
[Unit]
Description=Start rip-encode when a verified rip job is waiting

[Path]
PathExistsGlob=/srv/scratch/verified/*/job.json
Unit=rip-encode.service

[Install]
WantedBy=multi-user.target
EOF
cat > "$UNIT_DIR/rip-encode.service" <<EOF
[Unit]
Description=Encode verified rips and add them to the R320 library

[Service]
Type=oneshot
ExecStart=$ENCODE_SCRIPT run
Nice=10
IOSchedulingClass=best-effort
IOSchedulingPriority=7
TimeoutStartSec=infinity
EOF
systemctl daemon-reload
log "OK 4: $ENCODE_SCRIPT, $PLAN and rip-encode.path/service installed (not started yet)"

# ---------------- 5. Wazuh agent reads rip.json ----------------
install -d -m 750 -o root -g root "$(dirname "$EVENT_FILE")"
touch "$EVENT_FILE"
chmod 640 "$EVENT_FILE"
if grep -qF "$EVENT_FILE" "$OSSEC_CONF"; then
    log "OK 5: $OSSEC_CONF already reads $EVENT_FILE"
else
    cp -p "$OSSEC_CONF" "$OSSEC_CONF.bak-$STAMP"
    python3 -I - "$OSSEC_CONF" "$EVENT_FILE" <<'PY'
import sys
path, event = sys.argv[1], sys.argv[2]
text = open(path).read()
block = "  <localfile>\n    <log_format>json</log_format>\n    <location>" + event + "</location>\n  </localfile>\n"
i = text.rfind("</ossec_config>")
if i < 0:
    sys.exit(2)
open(path, "w").write(text[:i] + block + text[i:])
PY
    systemctl restart wazuh-agent
    sleep 5
    if [ "$(grep -cF "$EVENT_FILE" "$OSSEC_CONF")" -eq 1 ] && systemctl is-active --quiet wazuh-agent; then
        log "OK 5: wazuh-agent reads $EVENT_FILE and is active (backup $OSSEC_CONF.bak-$STAMP)"
    else
        cp -p "$OSSEC_CONF.bak-$STAMP" "$OSSEC_CONF"
        systemctl restart wazuh-agent
        fail "agent change did not verify, $OSSEC_CONF restored"
    fi
fi

# ---------------- 6. Tests ----------------
SAMPLE="$(find /srv/scratch/verified /srv/scratch/hold -mindepth 2 -maxdepth 2 -name '*.mkv' 2>/dev/null | sort | head -n 1)"
if [ -n "$SAMPLE" ]; then
    INFO="$(python3 -I "$PLAN" probe "$SAMPLE")" || fail "ffprobe could not read $SAMPLE"
    IFS=$'\t' read -r H S AAC SUR <<< "$INFO"
    EXPECT_S="$(awk -v s="$S" 'BEGIN { print (s < 60 ? s : 60) }')"
    if [ "$H" -ge 720 ]; then P="SB Bluray 1080p30"; else P="SB DVD 720p30"; fi
    if [ "$SUR" -gt 0 ]; then
        A=(-a "$AAC,$SUR" -E "av_aac,copy:ac3" -B "160,640" -6 "stereo,5point1" --audio-copy-mask ac3 --audio-fallback ac3); N=2
    else
        A=(-a "$AAC" -E av_aac -B 160 -6 stereo); N=1
    fi
    TEST_OUT="/srv/scratch/work/selftest.mp4"
    rm -f "$TEST_OUT"
    T0=$SECONDS
    if ! as_user flatpak run --filesystem=/srv/scratch --command=HandBrakeCLI fr.handbrake.ghb \
            --preset-import-file "$PRESETS" -Z "$P" -i "$SAMPLE" -o "$TEST_OUT" "${A[@]}" --stop-at seconds:60 \
            < /dev/null > /dev/null 2> /srv/scratch/work/selftest.log; then
        fail "sample encode failed, see /srv/scratch/work/selftest.log"
    fi
    RES="$(python3 -I "$PLAN" check "$TEST_OUT" "$EXPECT_S" "$N")" || fail "sample encode check: $RES"
    log "OK 6: 60 second sample with $P in $((SECONDS - T0)) s: $RES"
    rm -f "$TEST_OUT" /srv/scratch/work/selftest.log
else
    log "WARN 6: no waiting rip to sample, encode test skipped"
fi
EMPTY="$(as_user mktemp -d)"
if as_user rsync -rt --dry-run -e "ssh -i $LIB_KEY -o BatchMode=yes -o StrictHostKeyChecking=accept-new" "$EMPTY/" "root@$LIB_HOST:" > /dev/null 2>&1; then
    log "OK 6: library key can write to the R320"
else
    as_user rmdir "$EMPTY"
    fail "library key cannot reach the R320 library (was install-library-key-r320.sh run?)"
fi
if as_user rsync -rt --delete --dry-run -e "ssh -i $LIB_KEY -o BatchMode=yes" "$EMPTY/" "root@$LIB_HOST:" > /dev/null 2>&1; then
    as_user rmdir "$EMPTY"
    fail "the R320 ACCEPTED a delete request on the library key, -no-del is not active"
fi
as_user rmdir "$EMPTY"
log "OK 6: the R320 refused a delete request on the library key (dry run, nothing touched)"
"$ENCODE_SCRIPT" test-alert > /dev/null
log "OK 6: test event written. Expect 1 push: Rip alert test from $(hostname)"

# ---------------- 7. Start ----------------
systemctl enable --now rip-encode.path > /dev/null 2>&1 || fail "rip-encode.path did not start"
systemctl is-active --quiet rip-encode.path || fail "rip-encode.path is not active"
log "OK 7: rip-encode.path started; any job waiting in /srv/scratch/verified starts now"
log "DONE: Stage B encode queue ready on VM 204. Follow it with: sudo tail -f /var/log/rip-encode.log"
exit 0

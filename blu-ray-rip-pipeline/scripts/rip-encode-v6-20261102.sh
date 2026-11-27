#!/bin/bash
#
# Script:   rip-encode.sh
# Author:   SteelByte
# Date:     2026-10-30, v5 and v6 2026-11-02
# Purpose:  VM 204 encode queue. Takes each verified job in
#           /srv/scratch/verified (oldest first), encodes every file with
#           HandBrake [version] using SteelByte's presets (Blu-ray 1080p30 or
#           DVD 720p30 by source height, peak 30 fps, English audio only:
#           AAC stereo plus AC-3 5.1 when the source has English surround,
#           no subtitles), checks each encode, names it
#           for the library, adds it to the R320 library with the write-only
#           key, and checks the library copy by checksum. Success: the job
#           and its work files are deleted and Jellyfin is told to scan.
#           Failure: the job moves to
#           /srv/scratch/failed and nothing is deleted. When the queue is
#           empty the page cache is dropped so RAM returns to the R730.
#           v5 Replace: files the desktop marked Replace may go over the
#           existing library file (the file Jellyfin has for that episode or
#           movie). rsync first moves the old file into the hidden folder
#           .replaced/<job> in the library (Jellyfin skips dot folders; an
#           .ignore file is added too); the R320 deletes those after 30
#           days. Any other name clash still fails the job.
#           v5 kept encodes: a job that fails at the library step keeps its
#           finished encodes (failed/<job>/encoded), and a retry uses them
#           instead of encoding again.
#           v6 disc record: a TV job that reaches the library is added to
#           the disc record (rip-plan.py record) so the next disc of the
#           series is numbered from it.
# Usage:    rip-encode.sh run          (started by rip-encode.path, as root)
#           rip-encode.sh test-alert   write one test event (1 push)
#           rip-encode.sh jf-refresh   ask Jellyfin to scan now
#           rip-encode.sh retry JOB    move a failed job back into the queue
#           rip-encode.sh replace JOB EPISODE [EPISODE...]
#                                      mark those episodes Replace, then retry
#           rip-encode.sh replace JOB movie
#                                      mark the movie Replace, then retry
#

# ---------------- Variables ----------------
VERIFIED="/srv/scratch/verified"
WORK="/srv/scratch/work"
FAILED="/srv/scratch/failed"
PRESETS="/srv/scratch/presets/presets.json"
PRESET_BD="SB Bluray 1080p30"
PRESET_DVD="SB DVD 720p30"
RIP_USER="****"
RIP_HOME="/home/****"
LIB_HOST="10.10.50.10"
LIB_KEY="/home/****/.ssh/id_ed25519_library"
TMDB_KEY="/home/****/.config/homelab-rip/tmdb.key"
JF_KEY="/home/****/.config/homelab-rip/jellyfin.key"
JF_URL="http://10.10.150.100:****"
PLAN="/usr/local/lib/homelab-rip/rip-plan.py"
EVENT_FILE="/var/log/homelab-rip/rip.json"
LOG_FILE="/var/log/rip-encode.log"
LOCK_FILE="/run/rip-encode.lock"
ACTION="${1:-run}"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

event() {
    printf '{"homelab_rip":{"host":"%s","job":"%s","stage":"%s","status":"%s","detail":"%s"}}\n' \
        "$(hostname)" "$1" "$2" "$3" "$(printf '%s' "$4" | tr -d '"\\' | tr '\n' ' ' | cut -c 1-400)" >> "$EVENT_FILE"
}

as_user() {
    runuser -u "$RIP_USER" -- env HOME="$RIP_HOME" XDG_RUNTIME_DIR="/run/user/$(id -u "$RIP_USER")" "$@"
}

hb() {
    as_user flatpak run --filesystem=/srv/scratch --command=HandBrakeCLI fr.handbrake.ghb "$@"
}

lib_rsync() {
    as_user rsync -e "ssh -i $LIB_KEY -o BatchMode=yes -o StrictHostKeyChecking=accept-new" "$@"
}

# Ask Jellyfin to scan its libraries. VM 200 sees the library through
# virtiofs, which has no inotify, so Jellyfin never notices new files itself.
# The key goes to curl on stdin so it is never on a command line.
jf_refresh() {
    local key code
    key="$(tr -d '\n\r ' 2>/dev/null < "$JF_KEY")"
    if [ -z "$key" ]; then
        log "WARN: no Jellyfin key in $JF_KEY, library scan not started"
        return
    fi
    code="$(printf 'Authorization: MediaBrowser Client="RipEncode", Device="RipEncode-01", DeviceId="ripencode-01", Version="1.0", Token="%s"\n' "$key" \
        | curl -s -o /dev/null -w '%{http_code}' -X POST -H @- "$JF_URL/Library/Refresh")"
    if [ "$code" = "204" ] || [ "$code" = "200" ]; then
        log "OK: Jellyfin library scan started (HTTP $code)"
    else
        log "WARN: Jellyfin library scan request returned HTTP $code"
    fi
}

fail_job() {
    local job="$1" stage="$2" detail="$3"
    mkdir -p "$FAILED"
    mv -f "$VERIFIED/$job" "$FAILED/$job"
    # a library failure keeps the finished encodes so a retry does not encode again
    if [ "$stage" = "library" ] && [ -d "$WORK/$job/out" ]; then
        rm -rf "${FAILED:?}/$job/encoded"
        mv "$WORK/$job/out" "$FAILED/$job/encoded"
    fi
    # keep HandBrake's own log with the failed job, then drop the partial encodes
    if [ -f "$WORK/$job/handbrake.log" ]; then
        cp -f "$WORK/$job/handbrake.log" "$FAILED/$job/handbrake.log"
        chown "$RIP_USER:$RIP_USER" "$FAILED/$job/handbrake.log"
    fi
    rm -rf "${WORK:?}/$job"
    event "$job" "$stage" failed "$detail"
    log "FAILED: job $job at $stage: $detail. Source and HandBrake log kept in $FAILED/$job. Retry: sudo rip-encode.sh retry $job"
}

process_job() {
    local job="$1" dir="$VERIFIED/$1" out="$WORK/$1/out" plan_out upload rel label swap
    local swaplist="$WORK/$1/replace.list"
    log "JOB $job: start"
    plan_out="$(python3 -I "$PLAN" plan "$dir/job.json" "$TMDB_KEY" "$JF_KEY" 2>> "$LOG_FILE")"
    if [ $? -ne 0 ] || [ -z "$plan_out" ]; then
        fail_job "$job" plan "could not work out library names from job.json"
        return
    fi
    as_user mkdir -p "$out"
    : > "$swaplist"
    local added="" replaced=""
    while IFS=$'\t' read -r upload rel label swap; do
        local src="$dir/$upload" dest="$out/$rel" info height seconds aac surround scodec preset audio count
        info="$(python3 -I "$PLAN" probe "$src" < /dev/null 2>> "$LOG_FILE")" || { fail_job "$job" encode "ffprobe could not read $upload"; return; }
        IFS=$'\t' read -r height seconds aac surround scodec <<< "$info"
        if [ "$height" -ge 720 ]; then preset="$PRESET_BD"; else preset="$PRESET_DVD"; fi
        # English audio only: AAC stereo from the first English track, plus
        # AC-3 5.1. The AC-3 track is copied only when the source track is
        # already AC-3: HandBrake drops a passthru track whose source codec
        # differs (it does not fall back), so any other surround source
        # (DTS, TrueHD, E-AC-3) is encoded to AC-3 640 kbps instead.
        if [ "$surround" -gt 0 ]; then
            if [ "$scodec" = "ac3" ]; then
                audio=(-a "$aac,$surround" -E "av_aac,copy:ac3" -B "160,640" -6 "stereo,5point1" --audio-copy-mask ac3)
            else
                audio=(-a "$aac,$surround" -E "av_aac,ac3" -B "160,640" -6 "stereo,5point1")
            fi
            count=2
        else
            audio=(-a "$aac" -E av_aac -B 160 -6 stereo)
            count=1
        fi
        as_user mkdir -p "$(dirname "$dest")" < /dev/null
        if [ "$swap" = "1" ]; then
            printf '%s\n' "$rel" >> "$swaplist"
            replaced="$replaced${replaced:+, }$rel"
        fi
        # an encode kept from an earlier library failure is used if it still checks out
        if [ -f "$dir/encoded/$rel" ]; then
            mv "$dir/encoded/$rel" "$dest"
            local kept
            kept="$(python3 -I "$PLAN" check "$dest" "$seconds" "$count" < /dev/null 2>&1)"
            if [ $? -eq 0 ]; then
                log "JOB $job: $label: using the encode kept from the earlier attempt, $kept"
                added="$added${added:+, }$rel"
                continue
            fi
            log "JOB $job: $label: the kept encode did not check out ($kept), encoding again"
            rm -f "$dest"
        fi
        log "JOB $job: encoding $label (${height}p, ${seconds}s, preset $preset, English audio track $aac, surround track $surround ($scodec), no subtitles)"
        local t0=$SECONDS
        # stdin from /dev/null: the loop reads the plan from stdin, and
        # HandBrake or flatpak must not swallow the remaining lines.
        if ! hb --preset-import-file "$PRESETS" -Z "$preset" -i "$src" -o "$dest" "${audio[@]}" < /dev/null > /dev/null 2>> "$WORK/$job/handbrake.log"; then
            fail_job "$job" encode "HandBrake failed on $label, see $WORK/$job/handbrake.log"
            return
        fi
        local result
        result="$(python3 -I "$PLAN" check "$dest" "$seconds" "$count" < /dev/null 2>&1)"
        if [ $? -ne 0 ]; then
            fail_job "$job" encode "$label: $result"
            return
        fi
        log "JOB $job: $label encoded in $(( (SECONDS - t0) / 60 )) min, $(du -h "$dest" | cut -f1), $result"
        added="$added${added:+, }$rel"
    done <<< "$plan_out"

    local dry
    dry="$(lib_rsync -rtpog --numeric-ids --omit-dir-times --chmod=D775,F664 --dry-run --itemize-changes "$out/" "root@$LIB_HOST:" 2>&1)"
    if [ $? -ne 0 ]; then
        fail_job "$job" library "library dry run failed: $(printf '%s' "$dry" | tail -n 1)"
        return
    fi
    # name clashes with files already in the library, except the ones marked Replace
    local clash
    clash="$(printf '%s\n' "$dry" | grep -E '^[<>]f' | grep -vE '^[<>]f\+{9}' | cut -c 13- | grep -vxF -f "$swaplist")"
    if [ -n "$clash" ]; then
        fail_job "$job" library "a file with the same name is already in the library (tick Replace to swap it): $(printf '%s\n' "$clash" | head -n 1)"
        return
    fi
    if ! lib_rsync -rtpog --numeric-ids --omit-dir-times --chmod=D775,F664 --ignore-existing "$out/" "root@$LIB_HOST:" >> "$LOG_FILE" 2>&1; then
        fail_job "$job" library "copy to the library failed"
        return
    fi
    if [ -s "$swaplist" ]; then
        # hidden holding folder for the old copies, with an .ignore file for Jellyfin
        as_user mkdir -p "$WORK/$job/hold/.replaced/$job"
        as_user touch "$WORK/$job/hold/.replaced/$job/.ignore"
        if ! lib_rsync -rtpog --numeric-ids --omit-dir-times --chmod=D775,F664 --ignore-existing "$WORK/$job/hold/" "root@$LIB_HOST:" >> "$LOG_FILE" 2>&1 \
           || ! lib_rsync -rtpog --numeric-ids --omit-dir-times --chmod=D775,F664 --backup --backup-dir=".replaced/$job" \
                --files-from="$swaplist" "$out/" "root@$LIB_HOST:" >> "$LOG_FILE" 2>&1; then
            fail_job "$job" library "replacing the old library copy failed"
            return
        fi
        log "JOB $job: replaced in the library (old copies kept in .replaced/$job on the R320 for 30 days): $replaced"
    fi
    local verify
    verify="$(lib_rsync -rtpogc --numeric-ids --omit-dir-times --chmod=D775,F664 --dry-run --itemize-changes "$out/" "root@$LIB_HOST:" 2>&1)"
    if [ $? -ne 0 ] || printf '%s\n' "$verify" | grep -qE '^[<>]f'; then
        fail_job "$job" library "library copy did not match by checksum"
        return
    fi
    log "JOB $job: $(python3 -I "$PLAN" record "$dir/job.json" 2>&1 | tail -n 1)"
    rm -rf "${WORK:?}/$job" "${VERIFIED:?}/$job"
    [ -n "$replaced" ] && added="$added (replaced, old copy in .replaced/$job: $replaced)"
    event "$job" library ok "$added"
    log "DONE: job $job added to the library and checked by checksum: $added"
    jf_refresh
}

# ---------------- Actions ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi

if [ "$ACTION" = "test-alert" ]; then
    event test encode test "TEST event from the VM 204 encode setup, no action needed"
    log "OK: test event written to $EVENT_FILE"
    exit 0
elif [ "$ACTION" = "jf-refresh" ]; then
    jf_refresh
    exit 0
elif [ "$ACTION" = "retry" ]; then
    JOB="${2:-}"
    if ! printf '%s' "$JOB" | grep -qE '^[0-9]{8}-[0-9]{6}$' || [ ! -f "$FAILED/$JOB/job.json" ]; then
        echo "ERROR: no failed job '$JOB' in $FAILED"
        exit 1
    fi
    rm -f "$FAILED/$JOB/handbrake.log"
    mv "$FAILED/$JOB" "$VERIFIED/$JOB"
    log "RETRY: job $JOB moved back to $VERIFIED; rip-encode.path starts it"
    exit 0
elif [ "$ACTION" = "replace" ]; then
    JOB="${2:-}"
    shift 2 2>/dev/null
    if ! printf '%s' "$JOB" | grep -qE '^[0-9]{8}-[0-9]{6}$' || [ ! -f "$FAILED/$JOB/job.json" ] || [ $# -eq 0 ]; then
        echo "ERROR: usage: $0 replace JOB EPISODE [EPISODE...] | $0 replace JOB movie (JOB must be in $FAILED)"
        exit 1
    fi
    MARKED="$(python3 -I - "$FAILED/$JOB/job.json" "$@" <<'PY'
import json, sys
path, want = sys.argv[1], sys.argv[2:]
job = json.load(open(path, encoding="utf-8-sig"))
meta = job.get("meta") or {}
items = meta.get("items") or []
movie = meta.get("category") in ("movies", "kids")
done = []
for it in items:
    if (movie and want == ["movie"]) or (not movie and str(it.get("episode")) in want):
        it["replace"] = True
        done.append("movie" if movie else str(it.get("episode")))
if not done:
    sys.exit("no matching item: category %s, episodes in this job: %s"
             % (meta.get("category"), ", ".join(str(i.get("episode")) for i in items) or "none"))
json.dump(job, open(path, "w", encoding="utf-8"), indent=1)
print(" ".join(done))
PY
)" || { echo "ERROR: nothing marked in $JOB"; exit 1; }
    log "REPLACE: job $JOB marked Replace for: $MARKED"
    rm -f "$FAILED/$JOB/handbrake.log"
    mv "$FAILED/$JOB" "$VERIFIED/$JOB"
    log "RETRY: job $JOB moved back to $VERIFIED; rip-encode.path starts it"
    exit 0
elif [ "$ACTION" != "run" ]; then
    echo "Usage: $0 run | test-alert | jf-refresh | retry JOB | replace JOB EPISODE... | replace JOB movie"
    exit 1
fi

exec 9> "$LOCK_FILE"
if ! flock -n 9; then
    log "SKIP: another rip-encode run is active"
    exit 0
fi
while true; do
    NEXT="$(find "$VERIFIED" -mindepth 2 -maxdepth 2 -name job.json -printf '%h\n' 2>/dev/null | sort | head -n 1)"
    [ -n "$NEXT" ] || break
    process_job "$(basename "$NEXT")"
done
sync
echo 1 > /proc/sys/vm/drop_caches
log "IDLE: queue empty, page cache dropped so the memory returns to the R730"
exit 0

#!/bin/bash
#
# Script:   patch-report.sh   (shipped as patch-report-v1-20261031.sh)
# Author:   SteelByte
# Date:     2026-10-31
# Purpose:  Daily patch report for one Debian/Ubuntu guest. Reads the
#           unattended-upgrades log and writes one JSON event that Wazuh
#           picks up (/var/log/homelab-patch/patch.json):
#             ok      last nightly run finished; lists what was upgraded
#             failed  last nightly run logged errors
#             stale   no nightly run in the last 26 hours
#             reboot  a reboot is needed: report-only guests on the first
#                     day and every 3 days after; automatic-reboot guests
#                     when the reboot has not happened within a day
#           With --print the event goes to stdout instead (used by the
#           R320 to relay CT 240, which has no Wazuh agent).
# Usage:    patch-report.sh [--print]     (started by patch-report.timer)
#

# ---------------- Variables ----------------
MODE_FILE="/etc/homelab-patch/mode"            # auto | report | idle
UU_LOG="/var/log/unattended-upgrades/unattended-upgrades.log"
EVENT_FILE="/var/log/homelab-patch/patch.json"
STATE_DIR="/var/lib/homelab-patch"
STALE_HOURS=26
REMIND_DAYS=3
LOG_FILE="/var/log/homelab-patch/patch-report.log"
PRINT="no"
[ "${1:-}" = "--print" ] && PRINT="yes"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG_FILE"
}

event() {
    local status="$1" detail
    detail="$(printf '%s' "$2" | tr -d '"\\' | tr '\n' ' ' | cut -c 1-400)"
    local line
    line="$(printf '{"homelab_patch":{"host":"%s","status":"%s","mode":"%s","upgraded":%d,"pending":%d,"detail":"%s"}}' \
        "$(hostname)" "$status" "$MODE" "$UPGRADED" "$PENDING" "$detail")"
    if [ "$PRINT" = "yes" ]; then echo "$line"; else echo "$line" >> "$EVENT_FILE"; fi
    log "$status: $detail"
}

# ---------------- Main ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
mkdir -p "$(dirname "$EVENT_FILE")" "$STATE_DIR"
MODE="$(cat "$MODE_FILE" 2>/dev/null || echo report)"
PENDING="$(apt list --upgradable 2>/dev/null | grep -c upgradable)"
UPGRADED=0

# Last nightly run: the last "Starting unattended upgrades script" line.
LAST_LINE="$(grep -n 'Starting unattended upgrades script' "$UU_LOG" 2>/dev/null | tail -n 1)"
if [ -z "$LAST_LINE" ]; then
    event stale "no unattended-upgrades run found in $UU_LOG"
    exit 0
fi
LINE_NO="${LAST_LINE%%:*}"
START_TS="$(printf '%s' "${LAST_LINE#*:}" | cut -c 1-19)"
START_EPOCH="$(date -d "$START_TS" +%s 2>/dev/null || echo 0)"
AGE_H=$(( ( $(date +%s) - START_EPOCH ) / 3600 ))
RUN="$(tail -n +"$LINE_NO" "$UU_LOG")"
PKGS="$(printf '%s\n' "$RUN" | sed -n 's/.*Packages that will be upgraded: //p' | tr '\n' ' ' | sed 's/ *$//')"
[ -n "$PKGS" ] && UPGRADED="$(printf '%s\n' $PKGS | grep -c .)"
ERRORS="$(printf '%s\n' "$RUN" | grep -E ' ERROR | (dpkg|apt).*(error|failed)' | head -n 2 | sed -E 's/^[0-9-]+ [0-9:,]+ //' | cut -c 1-160 | tr '\n' ' ')"

if [ "$AGE_H" -ge "$STALE_HOURS" ]; then
    event stale "last nightly update run was $AGE_H hours ago ($START_TS)"
elif [ -n "$ERRORS" ]; then
    event failed "nightly run at $START_TS logged errors: $ERRORS"
else
    event ok "nightly run at $START_TS: ${UPGRADED} upgraded${PKGS:+ ($PKGS)}, $PENDING other updates pending"
fi

# Reboot needed?
FLAG_FILE="$STATE_DIR/reboot-first-seen"
if [ -f /var/run/reboot-required ]; then
    [ -f "$FLAG_FILE" ] || date +%s > "$FLAG_FILE"
    DAYS=$(( ( $(date +%s) - $(cat "$FLAG_FILE") ) / 86400 ))
    WHY="$(tr '\n' ' ' < /var/run/reboot-required.pkgs 2>/dev/null | cut -c 1-120)"
    if [ "$MODE" = "report" ]; then
        if [ $(( DAYS % REMIND_DAYS )) -eq 0 ]; then
            event reboot "reboot needed for $DAYS day(s) (${WHY:-reason not recorded}); this guest is not rebooted automatically"
        fi
    elif [ "$DAYS" -ge 1 ]; then
        event reboot "reboot needed for $DAYS day(s) and the automatic reboot has not happened (${WHY:-reason not recorded})"
    fi
else
    rm -f "$FLAG_FILE"
fi
exit 0

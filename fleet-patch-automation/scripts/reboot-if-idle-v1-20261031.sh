#!/bin/bash
#
# Script:   reboot-if-idle.sh   (shipped as reboot-if-idle-v1-20261031.sh)
# Author:   SteelByte
# Date:     2026-10-31
# Purpose:  VM 204 only. Reboot when an update needs it AND the rip
#           pipeline is idle: no encode, verify or analyze running and
#           nothing waiting in incoming or verified. Otherwise wait for
#           the next night. Started by reboot-if-idle.timer.
# Usage:    reboot-if-idle.sh [--dry-run]
#

# ---------------- Variables ----------------
UNITS="rip-encode.service rip-verify.service rip-analyze.service"
QUEUE_DIRS="/srv/scratch/drop/incoming /srv/scratch/verified"
LOG_FILE="/var/log/homelab-patch/reboot-if-idle.log"
DRY="no"
[ "${1:-}" = "--dry-run" ] && DRY="yes"

# ---------------- Functions ----------------
log() {
    mkdir -p "$(dirname "$LOG_FILE")"
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# ---------------- Main ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ ! -f /var/run/reboot-required ]; then
    log "no reboot needed"
    exit 0
fi
BUSY=""
for U in $UNITS; do
    systemctl is-active --quiet "$U" && BUSY="$BUSY $U running;"
done
for D in $QUEUE_DIRS; do
    N="$(find "$D" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)"
    [ "$N" -gt 0 ] && BUSY="$BUSY $N item(s) in $D;"
done
if [ -n "$BUSY" ]; then
    log "reboot needed but the rip pipeline is busy:$BUSY trying again tomorrow night"
    exit 0
fi
if [ "$DRY" = "yes" ]; then
    log "DRY RUN: idle and a reboot is needed; would reboot now"
    exit 0
fi
log "idle and a reboot is needed: rebooting"
systemctl reboot
exit 0

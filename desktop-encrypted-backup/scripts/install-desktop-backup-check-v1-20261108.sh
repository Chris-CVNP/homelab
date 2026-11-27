#!/bin/bash
#
# Script:   install-desktop-backup-check-v1-20261108.sh
# Author:   SteelByte
# Date:     2026-11-08
# Purpose:  R730: daily check that the desktop's Veeam backup keeps landing.
#           Installs /usr/local/sbin/desktop-backup-check.sh and a timer that
#           runs it every day at 08:10. It finds the newest Veeam backup file
#           (*.vbk full, *.vib incremental) under /tank/backup/desktop and
#           writes one line to /var/log/homelab-backup/backup.json, which the
#           Wazuh agent already ships:
#             older than 50 hours -> status "stale" (rule 100483 pushes
#                                    "BACKUP MISSING ... desktop")
#             otherwise           -> status "ok"    (rule 100481, logged)
#           "test" writes status "test" (rule 100485 pushes) to prove the path.
# Usage:    bash /root/install-desktop-backup-check-v1-20261108.sh    (as root on the R730)
#

# ---------------- Variables ----------------
EXPECTED_HOST="****-hv01"
CHECK="/usr/local/sbin/desktop-backup-check.sh"
UNIT="desktop-backup-check"
LOG_FILE="/var/log/install-desktop-backup-check.log"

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
[ -d /tank/backup/desktop ] || fail "/tank/backup/desktop not found. Nothing was changed."
[ -f /var/log/homelab-backup/backup.json ] || fail "/var/log/homelab-backup/backup.json not found (the Wazuh agent reads it). Nothing was changed."

# ---------------- 1. Check script ----------------
cat > "$CHECK" <<'SCRIPT'
#!/bin/bash
#
# Script:   desktop-backup-check.sh
# Author:   SteelByte
# Purpose:  R730: report whether the desktop's Veeam backup is current.
#           Writes one JSON line to EVENT_FILE for Wazuh (rules 100480-100485).
# Usage:    desktop-backup-check.sh run | test | status
#

# ---------------- Variables ----------------
BACKUP_DIR="${BACKUP_DIR:-/tank/backup/desktop}"
EVENT_FILE="${EVENT_FILE:-/var/log/homelab-backup/backup.json}"
STALE_HOURS="${STALE_HOURS:-50}"
LOG_FILE="${LOG_FILE:-/var/log/desktop-backup-check.log}"
ACTION="${1:-}"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

event() {
    printf '{"homelab_backup":{"host":"%s","job":"desktop","status":"%s","detail":"%s"}}\n' \
        "$(hostname)" "$1" "$(printf '%s' "$2" | tr -d '"\\' | tr '\n' ' ')" >> "$EVENT_FILE"
}

newest() {
    # epoch and path of the newest Veeam backup file
    find "$BACKUP_DIR" -type f \( -iname '*.vbk' -o -iname '*.vib' \) -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -n 1
}

# ---------------- Main ----------------
case "$ACTION" in
    run|status)
        line="$(newest)"
        if [ -z "$line" ]; then
            msg="no Veeam backup files found under $BACKUP_DIR"
            log "STALE: $msg"
            [ "$ACTION" = run ] && event stale "$msg"
            exit 1
        fi
        when="${line%%.*}"
        age_h=$(( ( $(date +%s) - when ) / 3600 ))
        stamp="$(date -d "@$when" '+%Y-%m-%d %H:%M')"
        if [ "$age_h" -ge "$STALE_HOURS" ]; then
            msg="no new desktop backup in $age_h hours (newest file $stamp, limit $STALE_HOURS hours)"
            log "STALE: $msg"
            [ "$ACTION" = run ] && event stale "$msg"
            exit 1
        fi
        msg="newest desktop backup file $stamp ($age_h hours old)"
        log "OK: $msg"
        [ "$ACTION" = run ] && event ok "$msg"
        exit 0
        ;;
    test)
        event test "desktop backup check on $(hostname): alert path test, no action needed"
        log "TEST: test event written"
        ;;
    *)
        echo "Usage: $0 run | test | status"
        exit 1
        ;;
esac
SCRIPT
chmod 755 "$CHECK" && bash -n "$CHECK" || fail "the check script did not install cleanly"
log "OK 1: $CHECK installed"

# ---------------- 2. Timer ----------------
cat > "/etc/systemd/system/$UNIT.service" <<UNITEOF
[Unit]
Description=Check that the desktop Veeam backup is current

[Service]
Type=oneshot
ExecStart=$CHECK run
SuccessExitStatus=0 1
UNITEOF
cat > "/etc/systemd/system/$UNIT.timer" <<UNITEOF
[Unit]
Description=Daily desktop backup freshness check

[Timer]
OnCalendar=*-*-* 08:10:00
Persistent=true

[Install]
WantedBy=timers.target
UNITEOF
systemctl daemon-reload && systemctl enable --now "$UNIT.timer" >/dev/null 2>&1 || fail "could not enable $UNIT.timer"
log "OK 2: $UNIT.timer enabled (daily 08:10)"

# ---------------- 3. Run now and send a test push ----------------
"$CHECK" status
"$CHECK" test
log "DONE: expect a Pushover 'Backup alert test from ****-hv01' within a minute."
systemctl list-timers "$UNIT.timer" --no-pager | head -n 2
exit 0

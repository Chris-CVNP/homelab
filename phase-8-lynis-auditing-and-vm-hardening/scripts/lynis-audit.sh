#!/bin/bash
#
# Script:   lynis-audit.sh
# Author:   SteelByte
# Date:     2026-10-10
# Purpose:  Phase 8. Run a Lynis security audit on this machine, compare the
#           result with a saved baseline, and write a one-line JSON summary
#           that the Wazuh agent ships to the manager.
# Usage:    Run as root on each Linux machine:
#             bash lynis-audit.sh install      install Lynis, the timers, and the agent log entry
#             bash lynis-audit.sh run          audit now and write a summary line
#             bash lynis-audit.sh baseline     audit now and save the result as the baseline
#             bash lynis-audit.sh show         print the last result next to the baseline
#             bash lynis-audit.sh stale-check  write a "stale" line if no audit ran lately
# Notes:    The first audit on a machine becomes its baseline. After fixing
#           findings, run baseline again to set the new, better starting point.
#           A push is sent (by Wazuh rules, not by this script) when the
#           hardening index falls DROP_LIMIT or more below the baseline, when
#           a warning appears that is not in the baseline, when the audit
#           fails, or when no audit has run for STALE_DAYS days.
#           Warning IDs listed in IGNORE_WARNINGS never count as new.
#

# ---------------- Variables ----------------
REPORT_FILE="${REPORT_FILE:-/var/log/lynis-report.dat}"
STATE_DIR="${STATE_DIR:-/var/lib/lynis-audit}"
OUT_DIR="${OUT_DIR:-/var/log/lynis-audit}"
OUT_FILE="${OUT_FILE:-$OUT_DIR/lynis_summary.json}"
LOG_FILE="${LOG_FILE:-$OUT_DIR/lynis-audit.log}"
INSTALL_PATH="${INSTALL_PATH:-/usr/local/sbin/lynis-audit.sh}"
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"
AGENT_CONF="${AGENT_CONF:-/var/ossec/etc/ossec.conf}"
DROP_LIMIT="${DROP_LIMIT:-5}"
STALE_DAYS="${STALE_DAYS:-40}"
KEEP_REPORTS="${KEEP_REPORTS:-12}"
IGNORE_WARNINGS="${IGNORE_WARNINGS:-}"
ACTION="$1"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

report_value() {
    grep -m 1 "^$1=" "$REPORT_FILE" 2>/dev/null | cut -d= -f2-
}

# Sorted, unique warning IDs from a report, one per line.
warning_ids() {
    grep '^warning\[\]=' "$1" 2>/dev/null | cut -d= -f2 | cut -d'|' -f1 | sort -u
}

# Write one JSON line. Arguments: status index baseline change warnings
# suggestions tests new_count new_ids message
write_line() {
    printf '{"lynis_audit":{"status":"%s","host":"%s","hardening_index":%s,"baseline_index":%s,"index_change":%s,"warnings":%s,"suggestions":%s,"tests_done":%s,"new_warning_count":%s,"new_warnings":"%s","message":"%s","time":"%s"}}\n' \
        "$1" "$(hostname)" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9" "${10}" "$(date '+%Y-%m-%dT%H:%M:%S%z')" >> "$OUT_FILE"
}

run_lynis() {
    local started
    started=$(date +%s)
    # A PID file left by a crashed run makes Lynis wait for a keypress.
    if [ -f /var/run/lynis.pid ] && ! pgrep -x lynis > /dev/null; then
        rm -f /var/run/lynis.pid
    fi
    lynis audit system --cronjob > "$OUT_DIR/last-run-output.txt" 2>&1
    if [ ! -f "$REPORT_FILE" ] || [ "$(stat -c %Y "$REPORT_FILE")" -le "$started" ]; then
        return 1
    fi
    if ! report_value hardening_index | grep -q '^[0-9][0-9]*$'; then
        return 1
    fi
    return 0
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

mkdir -p "$STATE_DIR/reports" "$OUT_DIR"
chmod 750 "$STATE_DIR" "$OUT_DIR"

# ---------------- Install ----------------
if [ "$ACTION" = "install" ]; then
    if ! command -v lynis > /dev/null; then
        log "Installing Lynis from this machine's own package source."
        if ! apt-get install -y lynis >> "$LOG_FILE" 2>&1; then
            log "ERROR: could not install Lynis. Nothing else was changed."
            exit 1
        fi
    fi
    log "OK: Lynis is installed."

    # The package turns on its own daily timer. One scheduler is enough.
    if systemctl is-enabled lynis.timer > /dev/null 2>&1; then
        systemctl disable --now lynis.timer >> "$LOG_FILE" 2>&1
        log "OK: turned off the package's own daily timer."
    fi

    if [ "$(readlink -f "$0")" != "$INSTALL_PATH" ]; then
        cp "$0" "$INSTALL_PATH"
    fi
    chmod 750 "$INSTALL_PATH"

    cat > "$UNIT_DIR/lynis-audit.service" << EOF
[Unit]
Description=Lynis audit with summary for Wazuh

[Service]
Type=oneshot
Nice=19
IOSchedulingClass=best-effort
IOSchedulingPriority=7
ExecStart=/bin/bash $INSTALL_PATH run
EOF
    cat > "$UNIT_DIR/lynis-audit.timer" << EOF
[Unit]
Description=Monthly Lynis audit

[Timer]
OnCalendar=monthly
RandomizedDelaySec=6h
Persistent=true

[Install]
WantedBy=timers.target
EOF
    cat > "$UNIT_DIR/lynis-audit-stale.service" << EOF
[Unit]
Description=Check that the Lynis audit is still running

[Service]
Type=oneshot
ExecStart=/bin/bash $INSTALL_PATH stale-check
EOF
    cat > "$UNIT_DIR/lynis-audit-stale.timer" << EOF
[Unit]
Description=Weekly check that the Lynis audit is still running

[Timer]
OnCalendar=weekly
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF
    if systemctl daemon-reload && systemctl enable --now lynis-audit.timer lynis-audit-stale.timer >> "$LOG_FILE" 2>&1; then
        log "OK: timers are on (audit monthly, stale check weekly)."
    else
        log "ERROR: could not turn the timers on."
        exit 1
    fi

    touch "$OUT_FILE"
    chmod 640 "$OUT_FILE"
    if [ -f "$AGENT_CONF" ]; then
        if grep -q "$OUT_FILE" "$AGENT_CONF"; then
            log "OK: the Wazuh agent already reads $OUT_FILE."
        else
            cp -p "$AGENT_CONF" "$AGENT_CONF.bak-lynis"
            cat >> "$AGENT_CONF" << EOF

<!-- Lynis audit summary (lynis-audit.sh) -->
<ossec_config>
  <localfile>
    <log_format>json</log_format>
    <location>$OUT_FILE</location>
  </localfile>
</ossec_config>
EOF
            SERVICE=wazuh-agent
            if systemctl list-unit-files wazuh-manager.service 2>/dev/null | grep -q wazuh-manager; then
                SERVICE=wazuh-manager
            fi
            systemctl restart "$SERVICE"
            sleep 5
            if systemctl is-active --quiet "$SERVICE"; then
                log "OK: $SERVICE now reads $OUT_FILE (backup: $AGENT_CONF.bak-lynis)."
            else
                cp -p "$AGENT_CONF.bak-lynis" "$AGENT_CONF"
                systemctl restart "$SERVICE"
                log "ERROR: $SERVICE did not come back with the new entry. The old file was restored."
                exit 1
            fi
        fi
    else
        log "NOTE: no Wazuh agent on this machine. Audits will run, but nothing ships the result."
    fi
    log "DONE install. Next: bash $INSTALL_PATH run"
    exit 0

# ---------------- Run or baseline ----------------
elif [ "$ACTION" = "run" ] || [ "$ACTION" = "baseline" ]; then
    if ! command -v lynis > /dev/null; then
        log "ERROR: Lynis is not installed. Run install first."
        exit 1
    fi
    log "Running the audit. This takes a minute or two."
    if ! run_lynis; then
        write_line failed 0 0 0 0 0 0 0 "" "Lynis did not produce a report"
        log "ERROR: Lynis did not produce a fresh report. See $OUT_DIR/last-run-output.txt"
        exit 1
    fi

    INDEX=$(report_value hardening_index)
    TESTS=$(report_value lynis_tests_done)
    WARN_COUNT=$(grep -c '^warning\[\]=' "$REPORT_FILE")
    SUGG_COUNT=$(grep -c '^suggestion\[\]=' "$REPORT_FILE")
    STAMP=$(date '+%Y-%m-%d_%H%M%S')
    cp -p "$REPORT_FILE" "$STATE_DIR/reports/lynis-report-$STAMP.dat"
    ls -1t "$STATE_DIR/reports"/lynis-report-*.dat | tail -n +$(( KEEP_REPORTS + 1 )) | xargs -r rm -f
    date +%s > "$STATE_DIR/last-success"

    if [ "$ACTION" = "baseline" ] || [ ! -f "$STATE_DIR/baseline.index" ]; then
        echo "$INDEX" > "$STATE_DIR/baseline.index"
        warning_ids "$REPORT_FILE" > "$STATE_DIR/baseline.warnings"
        write_line baseline "$INDEX" "$INDEX" 0 "$WARN_COUNT" "$SUGG_COUNT" "${TESTS:-0}" 0 "" "Baseline saved"
        log "BASELINE saved: hardening index $INDEX, $WARN_COUNT warnings, $SUGG_COUNT suggestions."
        exit 0
    fi

    BASE=$(cat "$STATE_DIR/baseline.index")
    CHANGE=$(( INDEX - BASE ))
    NEW_IDS=""
    NEW_COUNT=0
    for ID in $(warning_ids "$REPORT_FILE"); do
        if ! grep -qx "$ID" "$STATE_DIR/baseline.warnings" && ! echo " $IGNORE_WARNINGS " | grep -q " $ID "; then
            NEW_IDS="$NEW_IDS $ID"
            NEW_COUNT=$(( NEW_COUNT + 1 ))
        fi
    done
    NEW_IDS=$(echo $NEW_IDS)

    if [ "$CHANGE" -le "-$DROP_LIMIT" ]; then
        STATUS=regressed
        MESSAGE="Hardening index fell from $BASE to $INDEX"
    elif [ "$NEW_COUNT" -gt 0 ]; then
        STATUS=new_warning
        MESSAGE="New warning since the baseline: $NEW_IDS"
    else
        STATUS=ok
        MESSAGE="No regression"
    fi
    write_line "$STATUS" "$INDEX" "$BASE" "$CHANGE" "$WARN_COUNT" "$SUGG_COUNT" "${TESTS:-0}" "$NEW_COUNT" "$NEW_IDS" "$MESSAGE"
    log "RESULT $STATUS: index $INDEX (baseline $BASE, change $CHANGE), $WARN_COUNT warnings, $SUGG_COUNT suggestions, new warnings: ${NEW_IDS:-none}."
    exit 0

# ---------------- Show ----------------
elif [ "$ACTION" = "show" ]; then
    echo "== baseline index: $(cat "$STATE_DIR/baseline.index" 2>/dev/null || echo 'not set')"
    echo "== baseline warnings: $(tr '\n' ' ' < "$STATE_DIR/baseline.warnings" 2>/dev/null)"
    echo "== last report: index $(report_value hardening_index), finished $(report_value report_datetime_end)"
    echo "== warnings in the last report"; grep '^warning\[\]=' "$REPORT_FILE" 2>/dev/null | cut -d= -f2 | cut -d'|' -f1,2
    echo "== suggestions in the last report: $(grep -c '^suggestion\[\]=' "$REPORT_FILE" 2>/dev/null)"
    echo "== last summary lines"; tail -n 3 "$OUT_FILE" 2>/dev/null
    echo "== timers"; systemctl list-timers 'lynis*' --no-pager 2>/dev/null | head -n 6
    exit 0

# ---------------- Stale check ----------------
elif [ "$ACTION" = "stale-check" ]; then
    LAST=$(cat "$STATE_DIR/last-success" 2>/dev/null || echo 0)
    AGE_DAYS=$(( ( $(date +%s) - LAST ) / 86400 ))
    if [ "$LAST" -eq 0 ]; then
        write_line stale 0 0 0 0 0 0 0 "" "No Lynis audit has ever finished on this machine"
        log "STALE: no audit has ever finished."
    elif [ "$AGE_DAYS" -ge "$STALE_DAYS" ]; then
        write_line stale 0 0 0 0 0 0 0 "" "No Lynis audit has finished for $AGE_DAYS days"
        log "STALE: last finished audit was $AGE_DAYS days ago."
    else
        log "OK: last finished audit was $AGE_DAYS days ago."
    fi
    exit 0

else
    echo "Usage: bash $0 install | run | baseline | show | stale-check"
    exit 1
fi

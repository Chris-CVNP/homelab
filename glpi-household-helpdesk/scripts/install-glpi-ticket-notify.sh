#!/bin/bash
#
# Script:   install-glpi-ticket-notify.sh
# Author:   SteelByte
# Date:     2026-10-03
# Purpose:  Install the GLPI new-ticket notifier on the GLPI VM (VM 201):
#           the notifier script, a systemd timer that runs it once a
#           minute, and a Wazuh agent localfile entry so the agent ships
#           the notifier's JSON lines to the Wazuh manager.
# Usage:    Run as root on VM 201, with glpi-ticket-notify.sh in /root:
#           sudo bash /root/install-glpi-ticket-notify.sh
# Notes:    Safe to run again. The Wazuh agent configuration is backed up
#           first and restored automatically if the agent does not come
#           back up. No secrets are read, stored, or printed.
#

# ---------------- Variables ----------------
SRC_SCRIPT="/root/glpi-ticket-notify.sh"
DEST_SCRIPT="/usr/local/sbin/glpi-ticket-notify.sh"
UNIT_DIR="/etc/systemd/system"
SERVICE_FILE="$UNIT_DIR/glpi-ticket-notify.service"
TIMER_FILE="$UNIT_DIR/glpi-ticket-notify.timer"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
OSSEC_BACKUP="$OSSEC_CONF.bak-$(date +%Y%m%d-%H%M%S)"
OUT_FILE="/var/log/glpi-notify/glpi_tickets.json"
STATE_FILE="/var/lib/glpi-ticket-notify/last_id"
LOG_FILE="/var/log/install-glpi-ticket-notify.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: install GLPI ticket notifier"

if [ -f "$SRC_SCRIPT" ] && bash -n "$SRC_SCRIPT"; then
    log "OK: $SRC_SCRIPT found and passes a syntax check"
else
    log "ERROR: $SRC_SCRIPT is missing or has a syntax error. Nothing was changed."
    exit 1
fi

for TOOL in mariadb flock systemctl; do
    if command -v "$TOOL" > /dev/null 2>&1; then
        log "OK: $TOOL found"
    else
        log "ERROR: $TOOL is not installed. Nothing was changed."
        exit 1
    fi
done

if [ -f "$OSSEC_CONF" ]; then
    log "OK: Wazuh agent configuration found"
else
    log "ERROR: $OSSEC_CONF not found. Is the Wazuh agent installed on this VM? Nothing was changed."
    exit 1
fi

# Find the GLPI database by its ticket table instead of assuming its name.
if DB_LIST=$(mariadb --batch --skip-column-names -e "SELECT table_schema FROM information_schema.tables WHERE table_name = 'glpi_tickets';" 2> /dev/null); then
    log "OK: MariaDB accepts root through the local socket"
else
    log "ERROR: root cannot query MariaDB through the local socket. Nothing was changed."
    exit 1
fi

DB_COUNT=$(echo "$DB_LIST" | grep -c .)
if [ "$DB_COUNT" -eq 1 ]; then
    DB_NAME="$DB_LIST"
    log "OK: GLPI database is $DB_NAME"
else
    log "ERROR: expected exactly 1 database holding glpi_tickets, found $DB_COUNT. Nothing was changed."
    exit 1
fi

# ---------------- Install the notifier script ----------------
if install -o root -g root -m 750 "$SRC_SCRIPT" "$DEST_SCRIPT" \
    && sed -i "s|^DB_NAME=.*|DB_NAME=\"$DB_NAME\"|" "$DEST_SCRIPT" \
    && bash -n "$DEST_SCRIPT"; then
    log "OK: installed $DEST_SCRIPT with DB_NAME=$DB_NAME"
else
    log "ERROR: could not install $DEST_SCRIPT"
    exit 1
fi

# ---------------- Install the systemd service and timer ----------------
if cat > "$SERVICE_FILE" << 'EOF_SERVICE'
[Unit]
Description=GLPI new-ticket notifier (writes JSON lines for the Wazuh agent)
After=mariadb.service
Wants=mariadb.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/glpi-ticket-notify.sh
EOF_SERVICE
then
    log "OK: wrote $SERVICE_FILE"
else
    log "ERROR: could not write $SERVICE_FILE"
    exit 1
fi

if cat > "$TIMER_FILE" << 'EOF_TIMER'
[Unit]
Description=Run the GLPI new-ticket notifier once a minute

[Timer]
OnCalendar=*:*:00
AccuracySec=1s

[Install]
WantedBy=timers.target
EOF_TIMER
then
    log "OK: wrote $TIMER_FILE"
else
    log "ERROR: could not write $TIMER_FILE"
    exit 1
fi

if systemctl daemon-reload; then
    log "OK: systemd reloaded"
else
    log "ERROR: systemctl daemon-reload failed"
    exit 1
fi

# ---------------- First run: sets the baseline, notifies about nothing ----------------
if "$DEST_SCRIPT" && [ -f "$STATE_FILE" ] && [ -f "$OUT_FILE" ]; then
    log "OK: notifier ran, baseline is ticket ID $(cat "$STATE_FILE")"
else
    log "ERROR: the notifier's first run failed. The timer was not enabled and the Wazuh agent was not touched."
    exit 1
fi

# ---------------- Tell the Wazuh agent to read the notifier's file ----------------
if grep -q "$OUT_FILE" "$OSSEC_CONF"; then
    log "OK: Wazuh agent already reads $OUT_FILE, configuration left alone"
else
    if cp -p "$OSSEC_CONF" "$OSSEC_BACKUP"; then
        log "OK: backed up agent configuration to $OSSEC_BACKUP"
    else
        log "ERROR: could not back up $OSSEC_CONF. Agent configuration not changed."
        exit 1
    fi

    cat >> "$OSSEC_CONF" << EOF_OSSEC

<ossec_config>
  <localfile>
    <log_format>json</log_format>
    <location>$OUT_FILE</location>
  </localfile>
</ossec_config>
EOF_OSSEC

    systemctl restart wazuh-agent
    sleep 5
    if systemctl is-active --quiet wazuh-agent; then
        log "OK: Wazuh agent restarted and is active"
    else
        log "ERROR: Wazuh agent did not come back up. Restoring the backup."
        cp -p "$OSSEC_BACKUP" "$OSSEC_CONF"
        systemctl restart wazuh-agent
        sleep 5
        if systemctl is-active --quiet wazuh-agent; then
            log "OK: backup restored, Wazuh agent is active again. The timer was not enabled."
        else
            log "ERROR: Wazuh agent is still down after the restore. Check: journalctl -u wazuh-agent"
        fi
        exit 1
    fi
fi

# ---------------- Enable the timer ----------------
if systemctl enable --now glpi-ticket-notify.timer > /dev/null 2>&1 \
    && systemctl is-active --quiet glpi-ticket-notify.timer; then
    log "OK: timer enabled and running"
else
    log "ERROR: could not enable glpi-ticket-notify.timer"
    exit 1
fi

log "DONE: notifier installed. New tickets are checked once a minute."
exit 0

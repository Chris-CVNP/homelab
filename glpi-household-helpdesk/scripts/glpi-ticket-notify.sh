#!/bin/bash
#
# Script:   glpi-ticket-notify.sh
# Author:   SteelByte
# Date:     2026-10-03
# Purpose:  Detect newly created GLPI tickets and write one JSON line per
#           ticket to a log file that the Wazuh agent reads. A Wazuh rule
#           on the manager turns each line into a Pushover notification
#           naming the ticket and the account that created it.
# Usage:    Run as root by glpi-ticket-notify.timer once a minute.
#           Manual run:  sudo /usr/local/sbin/glpi-ticket-notify.sh
# Notes:    Reads the GLPI database through the local MariaDB socket as
#           root, so no database password is stored anywhere. Read only:
#           it never writes to the GLPI database. The first run records
#           the current highest ticket ID and notifies about nothing.
#

# ---------------- Variables ----------------
DB_NAME="glpi"
EXCLUDE_USERS=""    # GLPI logins that should NOT trigger a push, comma separated, e.g. "steelbyte,glpi"
STATE_DIR="/var/lib/glpi-ticket-notify"
STATE_FILE="$STATE_DIR/last_id"
ERROR_FLAG="$STATE_DIR/error.flag"
LOCK_FILE="$STATE_DIR/lock"
OUT_DIR="/var/log/glpi-notify"
OUT_FILE="$OUT_DIR/glpi_tickets.json"
LOG_FILE="/var/log/glpi-ticket-notify.log"
DB_CMD="mariadb --batch --raw --skip-column-names --default-character-set=utf8mb4"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# Report a failure once, not once a minute. The flag is cleared by the
# next successful run, so a later failure is reported again.
fail() {
    echo "ERROR: $1"
    if [ ! -f "$ERROR_FLAG" ]; then
        log "ERROR: $1"
        printf '{"glpi":{"program":"glpi-ticket-notify","event":"notifier_error","detail":"%s"}}\n' "$1" >> "$OUT_FILE"
        touch "$ERROR_FLAG"
    fi
    exit 1
}

# ---------------- Pre-flight checks ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if mkdir -p "$STATE_DIR" "$OUT_DIR" && touch "$OUT_FILE"; then
    chmod 750 "$STATE_DIR" "$OUT_DIR"
    chmod 640 "$OUT_FILE"
else
    echo "ERROR: could not create $STATE_DIR or $OUT_DIR."
    exit 1
fi

# Only one copy at a time.
exec 9> "$LOCK_FILE"
if ! flock -n 9; then
    exit 0
fi

if ! command -v mariadb > /dev/null 2>&1; then
    fail "mariadb client not found"
fi

# ---------------- Read the current highest ticket ID ----------------
if MAX_ID=$($DB_CMD "$DB_NAME" -e "SELECT COALESCE(MAX(id),0) FROM glpi_tickets;" 2> /dev/null) \
    && [[ "$MAX_ID" =~ ^[0-9]+$ ]]; then
    :
else
    fail "cannot read glpi_tickets from database $DB_NAME"
fi

# ---------------- First run: record the baseline, notify nothing ----------------
if [ ! -f "$STATE_FILE" ]; then
    if echo "$MAX_ID" > "$STATE_FILE"; then
        log "OK: first run, baseline set to ticket ID $MAX_ID"
        rm -f "$ERROR_FLAG"
        exit 0
    else
        fail "cannot write state file"
    fi
fi

LAST_ID=$(cat "$STATE_FILE")
if ! [[ "$LAST_ID" =~ ^[0-9]+$ ]]; then
    fail "state file does not hold a number"
fi

# A restored or rebuilt database can leave the baseline ahead of the data.
if [ "$MAX_ID" -lt "$LAST_ID" ]; then
    echo "$MAX_ID" > "$STATE_FILE"
    log "OK: highest ticket ID dropped from $LAST_ID to $MAX_ID, baseline reset"
    rm -f "$ERROR_FLAG"
    exit 0
fi

# ---------------- Nothing new ----------------
if [ "$MAX_ID" -eq "$LAST_ID" ]; then
    rm -f "$ERROR_FLAG"
    exit 0
fi

# ---------------- Turn EXCLUDE_USERS into a safe SQL list ----------------
EXCLUDE_SQL=""
if [ -n "$EXCLUDE_USERS" ]; then
    if [[ "$EXCLUDE_USERS" =~ ^[A-Za-z0-9._@,-]+$ ]]; then
        EXCLUDE_SQL="AND COALESCE(u.name, '') NOT IN ('${EXCLUDE_USERS//,/\',\'}')"
    else
        fail "EXCLUDE_USERS holds characters other than letters, digits, . _ @ - and commas"
    fi
fi

# ---------------- Build one JSON line per new ticket ----------------
SQL="SELECT JSON_OBJECT('glpi', JSON_OBJECT(
        'program', 'glpi-ticket-notify',
        'event', 'ticket_created',
        'ticket_id', CAST(t.id AS CHAR),
        'title', COALESCE(t.name, ''),
        'type', CASE t.type WHEN 1 THEN 'Incident' WHEN 2 THEN 'Request' ELSE 'Ticket' END,
        'created_by', COALESCE(u.name, 'unknown'),
        'created_by_name', TRIM(CONCAT(COALESCE(u.firstname, ''), ' ', COALESCE(u.realname, ''))),
        'requester', COALESCE((SELECT GROUP_CONCAT(ru.name ORDER BY ru.name SEPARATOR ', ')
                                 FROM glpi_tickets_users tu
                                 JOIN glpi_users ru ON ru.id = tu.users_id
                                WHERE tu.tickets_id = t.id AND tu.type = 1), ''),
        'created', CAST(t.date_creation AS CHAR)))
       FROM glpi_tickets t
       LEFT JOIN glpi_users u ON u.id = t.users_id_recipient
      WHERE t.id > $LAST_ID AND t.id <= $MAX_ID $EXCLUDE_SQL
      ORDER BY t.id;"

if LINES=$($DB_CMD "$DB_NAME" -e "$SQL" 2> /dev/null); then
    :
else
    fail "query for new tickets failed"
fi

if [ -z "$LINES" ]; then
    log "OK: ticket IDs $((LAST_ID + 1)) to $MAX_ID were all created by excluded accounts, nothing written"
elif echo "$LINES" >> "$OUT_FILE"; then
    COUNT=$(echo "$LINES" | wc -l)
    log "OK: wrote $COUNT new ticket line(s), ticket IDs $((LAST_ID + 1)) to $MAX_ID"
else
    fail "cannot write to $OUT_FILE"
fi

# ---------------- Advance the baseline only after a good write ----------------
if echo "$MAX_ID" > "$STATE_FILE"; then
    rm -f "$ERROR_FLAG"
else
    fail "cannot update state file"
fi

exit 0

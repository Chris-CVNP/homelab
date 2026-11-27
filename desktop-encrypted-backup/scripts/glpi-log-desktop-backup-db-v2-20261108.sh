#!/bin/bash
#
# Script:   glpi-log-desktop-backup-db-v2-20261108.sh
# Author:   SteelByte
# Date:     2026-11-08
# Purpose:  VM 201: log the desktop backup project in GLPI without the API
#           or a token. Root on the GLPI server writes the records straight
#           into GLPI's database, using GLPI's own database login from
#           /etc/glpi/config_db.php (never printed). Each record gets the
#           same rows GLPI itself creates: the record (opened, solved and
#           closed dates), requester and technician, linked assets, and an
#           accepted Solution. Built from the rows GLPI [version] creates
#           through its API, then tested against a sandbox GLPI [version].
#           check  shows what would be written, changes nothing
#           run    writes the records in one transaction (all or nothing)
#           Records whose title already exists are skipped.
# Usage:    bash /home/****/glpi-log-desktop-backup-db-v2-20261108.sh check   (root shell on VM 201)
#           bash /home/****/glpi-log-desktop-backup-db-v2-20261108.sh run
#

# ---------------- Variables ----------------
MODE="${1:-check}"
CONFIG_DB="/etc/glpi/config_db.php"
LOG_FILE="/var/log/glpi-log-desktop-backup.log"
NOTIFY_TIMER="glpi-ticket-notify.timer"
NOTIFY_STATE="/var/lib/glpi-ticket-notify/last_id"
OPEN_TIME="09:00:00"
SOLVE_TIME="17:00:00"
DATA_FILE="$(mktemp)"
SQL_FILE="$(mktemp)"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

finish() {
    rm -f "$DATA_FILE" "$SQL_FILE"
    unset MYSQL_PWD
}
trap finish EXIT

cfg() {
    # value of one public $name = '...'; line in config_db.php
    sed -n "s/^[[:space:]]*public[[:space:]]*\\\$$1[[:space:]]*=[[:space:]]*'\\(.*\\)';.*/\\1/p" "$CONFIG_DB" | head -n 1
}

q() {
    # run one query, tab-separated, no headers
    mariadb -h "$DB_HOST" -u "$DB_USER" -N -B "$DB_NAME" -e "$1"
}

esc() {
    # SQL string literal
    local s="${1//\\/\\\\}"
    printf "'%s'" "${s//\'/\\\'}"
}

# ---------------- Pre-checks ----------------
if [ "$MODE" != "check" ] && [ "$MODE" != "run" ]; then
    echo "ERROR: use check or run."
    exit 1
fi
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root (su -)."
    exit 1
fi
command -v mariadb > /dev/null || fail "the mariadb client is missing. Nothing was changed."
command -v jq > /dev/null || fail "jq is missing. Nothing was changed."
[ -r "$CONFIG_DB" ] || fail "$CONFIG_DB not readable. Nothing was changed."
DB_HOST="$(cfg dbhost)"; DB_USER="$(cfg dbuser)"; DB_NAME="$(cfg dbdefault)"
MYSQL_PWD="$(cfg dbpassword)"; export MYSQL_PWD
[ -n "$DB_HOST" ] && [ -n "$DB_USER" ] && [ -n "$DB_NAME" ] || fail "could not read the database settings from $CONFIG_DB. Nothing was changed."
q "SELECT 1" > /dev/null 2>&1 || fail "could not log in to the GLPI database with the settings in $CONFIG_DB. Nothing was changed."
log "OK: connected to GLPI database $DB_NAME as $DB_USER (mode $MODE)"

# ---------------- Record data ----------------
cat > "$DATA_FILE" << 'EOF_DATA'
{"ref": "DB-01", "obj": "Change", "name": "Desktop backup share on the R730 (container 241, encrypted SMB3)", "cat": "Virtualization > Proxmox Host", "loc": "Home > Server Room", "urg": 3, "imp": 3, "items": ["R730"], "state": "closed", "opened": "2026-11-04", "solved": "2026-11-04", "content": "<p>Built a dedicated network share on the R730 for the desktop's Veeam backups: ZFS dataset tank/backup/desktop with a 2 TB quota and lz4 compression, unprivileged Debian 13 container 241 (desktop-backup) on the server network, Samba with SMB3 and required encryption, no guest access, NetBIOS off, one hidden share for one backup user, and only the desktop's address allowed. Proxmox container firewall drops all inbound traffic except file sharing from the desktop.</p><p><b>Issue encountered:</b> The first build script picked the arm64 container template, so the container would not start; the script rolled everything back as designed. Version 2 selects the template by the host's architecture.</p><p><b>Evidence:</b> Build script tests passed: write and delete through the share as the backup user, wrong password refused, other hosts blocked. Desktop port check to the share returned TcpTestSucceeded True.</p><p><b>Phase:</b> Backups (stopgap ahead of Proxmox Backup Server)</p>", "solution": "<p>Share built and tested with setup-desktop-backup-share-v2. The server only ever stores encrypted backup files; Veeam encrypts on the desktop.</p>"}
{"ref": "DB-02", "obj": "Change", "name": "Veeam Agent Free on the desktop: nightly encrypted whole-PC backup to the R730", "cat": "End Devices > Desktop", "loc": "Home > Office", "urg": 3, "imp": 3, "items": ["Desktop ASUS (STEELBYTE)", "R730"], "state": "closed", "opened": "2026-11-04", "solved": "2026-11-05", "content": "<p>Installed Veeam Agent for Microsoft Windows (Free) with its .NET prerequisites. Job STEELBYTE-Desktop: volume-level backup of the drives that hold data (the empty E: drive left out), Steam library included, backup file encryption on, target the R730 share, nightly at 2:00 AM.</p><p><b>Evidence:</b> Veeam Agent event 190: Success on Nov 5 (first full), Nov 6, Nov 7 and Nov 8. About 729 GB on the R730 dataset after the first runs.</p><p><b>Phase:</b> Backups</p>", "solution": "<p>Nightly encrypted backups running and verified by Veeam's own job results.</p>"}
{"ref": "DB-03", "obj": "Incident", "name": "First Veeam desktop backup failed: Job aborted due to server termination", "cat": "End Devices > Desktop", "loc": "Home > Office", "urg": 3, "imp": 2, "items": ["Desktop ASUS (STEELBYTE)"], "state": "closed", "opened": "2026-11-04", "solved": "2026-11-05", "content": "<p>The first run on Nov 4 at 4:50 PM ended with Failed: Job aborted due to server termination (Veeam Agent event 190, Error). It happened the same afternoon as the Veeam install and its .NET setup, which most likely stopped the Veeam service mid-run.</p><p><b>Evidence:</b> Veeam Agent log: event 190 Error on 2026-11-04 16:50, then Success on every run from 2026-11-05.</p>", "solution": "<p>No change needed; the next scheduled run completed the first full backup and every nightly run since has succeeded.</p>"}
{"ref": "DB-04", "obj": "Change", "name": "Wazuh alerts for the desktop backup: failed, warning, and no backup in 50 hours", "cat": "End Devices > Desktop", "loc": "Home > Office", "urg": 3, "imp": 3, "items": ["Desktop ASUS (STEELBYTE)", "R730", "Wazuh", "VM 202"], "state": "closed", "opened": "2026-11-08", "solved": "2026-11-08", "content": "<p>Desktop Wazuh agent now reads the Veeam Agent event log (events 190 and 191). New rules on the manager: 100613 backup failed (level 12 push), 100614 warning or retry (level 10 push), 100615 success (logged). The R730 runs desktop-backup-check.sh daily at 08:10: newest Veeam backup file older than 50 hours writes a stale event that pushes through the existing BACKUP MISSING rule 100483.</p><p><b>Evidence:</b> Two test events 190 (Error) hit rule 100613 at level 12 (alerts.json, 18:54:46 and 18:56:45 UTC). R730 check found the 02:03 backup 10 hours old and its test event fired rule 100485.</p><p><b>Phase:</b> Backups / automation with alert-on-failure</p>", "solution": "<p>Installed with add-veeam-desktop-rules-v1, Add-VeeamLogToWazuh-v1 and install-desktop-backup-check-v1; configuration test passed before the manager restart, and the alert path was proven end to end.</p>"}
{"ref": "DB-05", "obj": "Change", "name": "Veeam recovery media for the desktop saved as an ISO on the R730", "cat": "End Devices > Desktop", "loc": "Home > Office", "urg": 2, "imp": 3, "items": ["Desktop ASUS (STEELBYTE)", "R730"], "state": "closed", "opened": "2026-11-08", "solved": "2026-11-08", "content": "<p>Created Veeam Recovery Media as an ISO with this computer's network settings and hardware drivers, saved to the desktop backup share on the R730 (1.1 GB). The decryption key was left out of the media on purpose, so a restore asks for the backup encryption password. Used if Windows on the desktop will not start: write the ISO to a USB stick or disc from another computer and boot from it.</p><p><b>Evidence:</b> VeeamRecoveryMedia_STEELBYTE.iso present on tank/backup/desktop, 1117913088 bytes, 2026-11-08 13:18.</p><p><b>Phase:</b> Backups</p>", "solution": "<p>Recovery media created and confirmed on the R730.</p>"}
EOF_DATA
TOTAL="$(jq -s 'length' "$DATA_FILE" 2> /dev/null)"
[ "${TOTAL:-0}" -gt 0 ] || fail "the embedded data did not load. Nothing was changed."
log "OK: $TOTAL records loaded"

# ---------------- Look up what GLPI already has ----------------
ME="$(q "SELECT users_id_recipient FROM (SELECT users_id_recipient FROM glpi_changes UNION ALL SELECT users_id_recipient FROM glpi_tickets) x WHERE users_id_recipient > 0 GROUP BY users_id_recipient ORDER BY COUNT(*) DESC LIMIT 1")"
[[ "$ME" =~ ^[0-9]+$ ]] || fail "could not find which GLPI user created the earlier records. Nothing was changed."
log "OK: records will use GLPI user $ME ($(q "SELECT name FROM glpi_users WHERE id=$ME")) as requester and technician, the same user as the earlier records"
SRC_ID="$(q "SELECT id FROM glpi_requesttypes WHERE LOWER(name)='direct' LIMIT 1")"
[[ "$SRC_ID" =~ ^[0-9]+$ ]] || fail "request source Direct not found. Nothing was changed."
MATRIX="$(q "SELECT value FROM glpi_configs WHERE name='priority_matrix' LIMIT 1")"
echo "$MATRIX" | jq -e 'type=="object"' > /dev/null 2>&1 || fail "could not read GLPI's priority matrix. Nothing was changed."

MISSING=0
declare -A CAT LOC
while IFS= read -r N; do
    CAT["$N"]="$(q "SELECT id FROM glpi_itilcategories WHERE LOWER(completename)=LOWER($(esc "$N")) LIMIT 1")"
    [[ "${CAT[$N]}" =~ ^[0-9]+$ ]] || { log "ERROR: category not found in GLPI: $N"; MISSING=$((MISSING + 1)); }
done < <(jq -r '.cat' "$DATA_FILE" | sort -u)
while IFS= read -r N; do
    LOC["$N"]="$(q "SELECT id FROM glpi_locations WHERE LOWER(completename)=LOWER($(esc "$N")) LIMIT 1")"
    [[ "${LOC[$N]}" =~ ^[0-9]+$ ]] || { log "ERROR: location not found in GLPI: $N"; MISSING=$((MISSING + 1)); }
done < <(jq -r '.loc' "$DATA_FILE" | sort -u)
[ "$MISSING" -eq 0 ] || fail "$MISSING category or location name(s) missing. Nothing was changed."
log "OK: every category and location exists in GLPI"

# asset links: each label must match exactly one asset, or the link is left off
declare -A ITEM_TYPE ITEM_ID
WARNED=0
while IFS='|' read -r LABEL TYPE TABLE PATTERN; do
    M="$(q "SELECT id, name FROM $TABLE WHERE is_deleted=0 AND name REGEXP $(esc "$PATTERN")")"
    if [ "$(printf '%s' "$M" | grep -c .)" -eq 1 ]; then
        ITEM_TYPE["$LABEL"]="$TYPE"; ITEM_ID["$LABEL"]="${M%%$'\t'*}"
        log "OK: asset link $LABEL -> $TYPE \"${M#*$'\t'}\""
    else
        log "WARNING: asset link $LABEL matched $(printf '%s' "$M" | grep -c .) $TYPE item(s); records will be written without it"
        WARNED=$((WARNED + 1))
    fi
done << 'EOF_ITEMS'
R730|Computer|glpi_computers|R730
VM 202|Computer|glpi_computers|(^|[^0-9])202([^0-9]|$)
Desktop ASUS (STEELBYTE)|Computer|glpi_computers|[Dd]esktop
Wazuh|Appliance|glpi_appliances|^[Ww]azuh$
EOF_ITEMS

# "now" the way GLPI records it: GLPI's own timezone setting, else PHP's default
TZ_CFG="$(q "SELECT value FROM glpi_configs WHERE name='timezone' LIMIT 1")"
NOWTS="$(TZ_CFG="$TZ_CFG" php -r '$t = getenv("TZ_CFG"); if ($t && $t !== "NULL" && $t !== "0") { date_default_timezone_set($t); } echo date("Y-m-d H:i:s");')"
[[ "$NOWTS" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9:]{8}$ ]] || fail "could not work out the current time the way GLPI stores it. Nothing was changed."
log "OK: records will be stamped $NOWTS (GLPI timezone setting: ${TZ_CFG:-none}; 0 or none means PHP default)"

# ---------------- Build the SQL ----------------
echo "START TRANSACTION;" > "$SQL_FILE"
WOULD=0; SKIPPED=0
while IFS= read -r ROW; do
    REF="$(jq -r '.ref' <<< "$ROW")"; OBJ="$(jq -r '.obj' <<< "$ROW")"; NAME="$(jq -r '.name' <<< "$ROW")"
    if [ "$OBJ" = "Change" ]; then T="glpi_changes"; else T="glpi_tickets"; fi
    if [ "$(q "SELECT COUNT(*) FROM $T WHERE name=$(esc "$NAME")")" != "0" ]; then
        log "SKIP: $REF already exists: $NAME"; SKIPPED=$((SKIPPED + 1)); continue
    fi
    U="$(jq -r '.urg' <<< "$ROW")"; I="$(jq -r '.imp' <<< "$ROW")"
    P="$(echo "$MATRIX" | jq -r --arg u "$U" --arg i "$I" '.[$u][$i] // 3')"
    OPENED="$(jq -r '.opened' <<< "$ROW") $OPEN_TIME"; SOLVED="$(jq -r '.solved' <<< "$ROW") $SOLVE_TIME"
    C="${CAT[$(jq -r '.cat' <<< "$ROW")]}"; L="${LOC[$(jq -r '.loc' <<< "$ROW")]}"
    CONTENT="$(esc "$(jq -r '.content' <<< "$ROW")")"; SOL="$(esc "$(jq -r '.solution' <<< "$ROW")")"
    if [ "$OBJ" = "Change" ]; then
        cat >> "$SQL_FILE" << SQL
INSERT INTO glpi_changes (name, entities_id, status, content, date_mod, date, solvedate, closedate, users_id_recipient, users_id_lastupdater, urgency, impact, priority, itilcategories_id, global_validation, begin_waiting_date, close_delay_stat, solve_delay_stat, date_creation, locations_id)
 VALUES ($(esc "$NAME"), 0, 6, $CONTENT, '$NOWTS', '$OPENED', '$SOLVED', '$NOWTS', $ME, $ME, $U, $I, $P, $C, 1, '$NOWTS', TIMESTAMPDIFF(SECOND, '$OPENED', '$NOWTS'), TIMESTAMPDIFF(SECOND, '$OPENED', '$SOLVED'), '$NOWTS', $L);
SET @id = LAST_INSERT_ID();
INSERT INTO glpi_changes_users (changes_id, users_id, type, alternative_email) VALUES (@id, $ME, 1, ''), (@id, $ME, 2, '');
INSERT INTO glpi_itilsolutions (itemtype, items_id, content, date_creation, date_mod, date_approval, users_id, users_id_approval, status) VALUES ('Change', @id, $SOL, '$NOWTS', '$NOWTS', '$NOWTS', $ME, $ME, 3);
SQL
        while IFS= read -r LB; do
            [ -n "$LB" ] && [ -n "${ITEM_ID[$LB]}" ] && echo "INSERT INTO glpi_changes_items (changes_id, itemtype, items_id) VALUES (@id, '${ITEM_TYPE[$LB]}', ${ITEM_ID[$LB]});" >> "$SQL_FILE"
        done < <(jq -r '.items[]' <<< "$ROW")
    else
        cat >> "$SQL_FILE" << SQL
INSERT INTO glpi_tickets (name, entities_id, date, closedate, solvedate, takeintoaccountdate, date_mod, users_id_lastupdater, status, users_id_recipient, requesttypes_id, content, urgency, impact, priority, itilcategories_id, type, global_validation, begin_waiting_date, close_delay_stat, solve_delay_stat, takeintoaccount_delay_stat, locations_id, date_creation)
 VALUES ($(esc "$NAME"), 0, '$OPENED', '$NOWTS', '$SOLVED', '$NOWTS', '$NOWTS', $ME, 6, $ME, $SRC_ID, $CONTENT, $U, $I, $P, $C, 1, 1, '$NOWTS', TIMESTAMPDIFF(SECOND, '$OPENED', '$NOWTS'), TIMESTAMPDIFF(SECOND, '$OPENED', '$SOLVED'), TIMESTAMPDIFF(SECOND, '$OPENED', '$NOWTS'), $L, '$NOWTS');
SET @id = LAST_INSERT_ID();
INSERT INTO glpi_tickets_users (tickets_id, users_id, type, use_notification, alternative_email) VALUES (@id, $ME, 1, 1, ''), (@id, $ME, 2, 1, '');
INSERT INTO glpi_itilsolutions (itemtype, items_id, content, date_creation, date_mod, users_id, status) VALUES ('Ticket', @id, $SOL, '$NOWTS', '$NOWTS', $ME, 2);
SQL
        while IFS= read -r LB; do
            [ -n "$LB" ] && [ -n "${ITEM_ID[$LB]}" ] && echo "INSERT INTO glpi_items_tickets (itemtype, items_id, tickets_id) VALUES ('${ITEM_TYPE[$LB]}', ${ITEM_ID[$LB]}, @id);" >> "$SQL_FILE"
        done < <(jq -r '.items[]' <<< "$ROW")
    fi
    log "$([ "$MODE" = run ] && echo WRITING || echo "WOULD WRITE"): $REF $OBJ: $NAME (opened $OPENED, solved $SOLVED, priority $P)"
    WOULD=$((WOULD + 1))
done < "$DATA_FILE"
echo "COMMIT;" >> "$SQL_FILE"

if [ "$MODE" = "check" ]; then
    log "DONE: check only. Would write $WOULD, already present $SKIPPED, asset link warnings $WARNED. Nothing was changed."
    exit 0
fi
if [ "$WOULD" -eq 0 ]; then
    log "DONE: nothing to write ($SKIPPED already present)."
    exit 0
fi

# ---------------- Write (run mode) ----------------
systemctl stop "$NOTIFY_TIMER" 2> /dev/null || fail "could not stop $NOTIFY_TIMER. Nothing was changed."
log "OK: $NOTIFY_TIMER stopped so the new ticket does not send a push"
if mariadb -h "$DB_HOST" -u "$DB_USER" "$DB_NAME" < "$SQL_FILE"; then
    log "OK: $WOULD records written in one transaction"
else
    systemctl start "$NOTIFY_TIMER"
    fail "the database write failed and was rolled back; nothing was changed. $NOTIFY_TIMER started again."
fi
MAX_ID="$(q "SELECT MAX(id) FROM glpi_tickets")"
if [[ "$MAX_ID" =~ ^[0-9]+$ ]] && [ -f "$NOTIFY_STATE" ] && echo "$MAX_ID" > "$NOTIFY_STATE"; then
    log "OK: ticket push baseline moved to ticket ID $MAX_ID"
    systemctl start "$NOTIFY_TIMER" && log "OK: $NOTIFY_TIMER started again" || log "ERROR: start $NOTIFY_TIMER by hand"
else
    log "ERROR: baseline not moved, so $NOTIFY_TIMER was left stopped (starting it would push the new ticket)"
    exit 1
fi
log "DONE: written $WOULD, skipped $SKIPPED, asset link warnings $WARNED"
exit 0

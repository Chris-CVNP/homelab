#!/bin/bash
# ==========================================================
# Script:  setup-vw-backup-vm206-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 206 (Vaultwarden-01), run as root
# Purpose: Install the weekly encrypted Vaultwarden backup:
#          helpers in /usr/local/sbin (vw-backup, check,
#          serve, add-pull-key, link-r320, restore-test),
#          user **** for the desktop pull, the backup
#          passphrase (typed twice, stored root-only 600,
#          never shown), the VM 206 to R320 push key,
#          systemd timers (backup Sunday 03:15, check daily
#          09:05), log rotation and the Wazuh log watch.
#          Ends with a local-only test backup (encrypt,
#          decrypt, verify). Prints no secrets.
# ==========================================================

EXPECTED_HOST="vaultwarden-01"
APP_DIR="/opt/vaultwarden"
URL="https://10.10.50.206"
SBIN="/usr/local/sbin"
CONF_DIR="/etc/vw-backup"
PASS_FILE="$CONF_DIR/passphrase"
STATE_DIR="/var/lib/vw-backup"
OUT_DIR="/srv/vw-backup"
LOG_DIR="/var/log/vw-backup"
PULL_DIR="/var/lib/vw-pull"
PULL_USER="****"
PUSH_KEY="/root/.ssh/vw_r320_ed25519"
PUSH_PUB_OUT="/home/****/vw-r320-push.pub"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
MIN_PASS_LEN=20
STAMP="$(date +%Y%m%d-%H%M%S)"
BK="/root/setup-vw-backup-backup-$STAMP"
LOG_FILE="/root/setup-vw-backup-vm206-$STAMP.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    log "FAILED. Log: $LOG_FILE"
    exit 1
}

log "=== Pre-checks ==="
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root (sudo -i first)"
    exit 1
fi
if [ "$(hostname | tr '[:upper:]' '[:lower:]')" != "$EXPECTED_HOST" ]; then
    fail "this is $(hostname), not VM 206. Nothing changed."
else
    log "Host OK: $(hostname)"
fi
if [ -e "$CONF_DIR" ] || [ -e "$OUT_DIR" ]; then
    fail "$CONF_DIR or $OUT_DIR already exists (already set up). Nothing changed."
fi
if [ "$(curl -sk -o /dev/null -w '%{http_code}' "$URL/alive")" = "200" ]; then
    log "Vaultwarden is up"
else
    fail "Vaultwarden is not answering at $URL. Nothing changed."
fi
if grep -qx 'SIGNUPS_ALLOWED=false' "$APP_DIR/.env"; then
    log "Signups are off"
else
    fail "signups are still on. Create your account, then run $SBIN/vw-signups-off.sh first. Nothing changed."
fi
for C in gpg sqlite3 jq flock ssh-keygen; do
    command -v "$C" >/dev/null || fail "$C is not installed. Nothing changed."
done
log "Tools present: gpg sqlite3 jq flock ssh-keygen"
mkdir -p "$BK"

log "=== 1. Backup passphrase ==="
echo "Type the backup passphrase you keep on your iPhone and on paper."
echo "It is not shown while you type. At least $MIN_PASS_LEN characters."
IFS= read -r -s -p "Backup passphrase: " P1
echo
IFS= read -r -s -p "Same passphrase again: " P2
echo
if [ "$P1" != "$P2" ]; then
    unset P1 P2
    fail "the two entries do not match. Nothing changed."
elif [ "${#P1}" -lt "$MIN_PASS_LEN" ]; then
    unset P1 P2
    fail "passphrase shorter than $MIN_PASS_LEN characters. Nothing changed."
fi
install -d -m 700 -o root -g root "$CONF_DIR"
( umask 077; printf '%s\n' "$P1" > "$PASS_FILE" )
unset P1 P2
chmod 600 "$PASS_FILE"
log "Passphrase saved to $PASS_FILE (root only, 600, not shown)"

log "=== 2. User $PULL_USER and folders ==="
if id "$PULL_USER" >/dev/null 2>&1; then
    fail "user $PULL_USER already exists"
fi
if useradd -r -m -d "/home/$PULL_USER" -s /bin/sh -U -c "Vaultwarden backup pull (desktop)" "$PULL_USER" && \
   usermod -p '*' "$PULL_USER"; then
    log "User $PULL_USER created (no password, key login only through vw-serve.sh)"
else
    fail "useradd $PULL_USER"
fi
install -d -m 700 -o root -g root "$STATE_DIR" "$STATE_DIR/tmp" "$STATE_DIR/gnupg"
install -d -m 750 -o root -g "$PULL_USER" "$OUT_DIR"
install -d -m 755 -o root -g root "$LOG_DIR"
install -d -m 700 -o "$PULL_USER" -g "$PULL_USER" "$PULL_DIR"
install -m 640 -o root -g root /dev/null "$LOG_DIR/events.json"
install -m 640 -o "$PULL_USER" -g "$PULL_USER" /dev/null "$LOG_DIR/pull-events.json"
echo "setup_time=$(date +%s)" > "$STATE_DIR/state"
chmod 600 "$STATE_DIR/state"
log "Folders created: $STATE_DIR, $OUT_DIR, $LOG_DIR, $PULL_DIR"

log "=== 3. Helpers in $SBIN ==="
cat > "$SBIN/vw-backup.sh" <<'VWEOF_VW_BACKUP_SH'
#!/bin/bash
# ==========================================================
# Script:  vw-backup.sh
# Author:  SteelByte
# Host:    VM 206 (Vaultwarden-01), run as root by
#          vw-backup.service (Sunday 03:15) or by hand
# Purpose: Weekly encrypted Vaultwarden backup.
#          1. Safe database copy (sqlite3 .backup) plus
#             attachments, sends, rsa_key.pem, config.json,
#             compose files and Caddy's CA.
#          2. tar + GnuPG AES256 with the passphrase file.
#          3. Decrypts the new bundle and checks it (SQLite
#             integrity check, counts, key file) before it
#             counts as good.
#          4. Keeps the newest 5 in /srv/vw-backup (the
#             desktop pulls from there).
#          5. Pushes the bundle to the R320 (**** user,
#             receive-only key) unless --local-only.
#          Every result is a JSON event for Wazuh.
# Usage:   vw-backup.sh [--local-only] [--test-fail verify|offsite]
# ==========================================================

APP_DIR="/opt/vaultwarden"
DATA_DIR="$APP_DIR/vw-data"
OUT_DIR="/srv/vw-backup"
STATE_DIR="/var/lib/vw-backup"
STATE_FILE="$STATE_DIR/state"
TMP_BASE="$STATE_DIR/tmp"
GPG_HOME="$STATE_DIR/gnupg"
PASS_FILE="/etc/vw-backup/passphrase"
EVENTS="/var/log/vw-backup/events.json"
LOG_FILE="/var/log/vw-backup/vw-backup.log"
LOCK_FILE="/run/vw-backup.lock"
KEEP=5
PULL_GROUP="****"
R320_HOST="10.10.50.10"
R320_USER="****"
R320_PORT="22"
R320_KEY="/root/.ssh/vw_r320_ed25519"
R320_KH="/etc/vw-backup/r320_known_hosts"
LOCAL_ONLY=0
TEST_FAIL=""
TAG=""
WORK=""

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

event() {
    # event TYPE MESSAGE [BUNDLE]
    jq -cn --arg e "$1" --arg m "$TAG$2" --arg b "${3:-}" --arg h "$(hostname)" \
        '{vw_backup: {event: $e, message: $m, bundle: $b, host: $h}}' >> "$EVENTS"
}

state_set() {
    local tmp="$STATE_FILE.tmp"
    { grep -v "^$1=" "$STATE_FILE" 2>/dev/null; echo "$1=$2"; } > "$tmp" && mv "$tmp" "$STATE_FILE"
}

# shellcheck disable=SC2329  # called by trap on EXIT
cleanup() {
    if [ -n "$WORK" ] && [ -d "$WORK" ]; then
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

fail() {
    # fail EVENT_TYPE MESSAGE
    log "ERROR: $2"
    event "$1" "$2"
    log "FAILED."
    exit 1
}

gpg_run() {
    gpg --homedir "$GPG_HOME" --batch --yes --quiet --no-symkey-cache --pinentry-mode loopback \
        --passphrase-file "$PASS_FILE" "$@"
}

db_counts() {
    # prints: users ciphers attachments sends
    sqlite3 -readonly "$1" \
        "SELECT (SELECT count(*) FROM users)||' '||(SELECT count(*) FROM ciphers)||' '||(SELECT count(*) FROM attachments)||' '||(SELECT count(*) FROM sends);"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --local-only) LOCAL_ONLY=1 ;;
        --test-fail) TEST_FAIL="$2"; shift ;;
        *) echo "Usage: $0 [--local-only] [--test-fail verify|offsite]"; exit 1 ;;
    esac
    shift
done
if [ -n "$TEST_FAIL" ] && [ "$TEST_FAIL" != "verify" ] && [ "$TEST_FAIL" != "offsite" ]; then
    echo "Usage: $0 [--local-only] [--test-fail verify|offsite]"
    exit 1
fi
[ -n "$TEST_FAIL" ] && TAG="[TEST] "

umask 077
mkdir -p "$TMP_BASE" "$GPG_HOME" "$(dirname "$LOG_FILE")"
chmod 700 "$STATE_DIR" "$TMP_BASE" "$GPG_HOME"

exec 9>"$LOCK_FILE"
if ! flock -n 9; then
    fail backup_failed "another backup run is still going"
fi

log "=== Vaultwarden backup start ${TAG}==="
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root"
    exit 1
fi
if [ ! -s "$PASS_FILE" ] || [ "$(stat -c '%a %U' "$PASS_FILE")" != "600 root" ]; then
    fail backup_failed "passphrase file missing, empty or not root-only (600)"
fi
if [ ! -f "$DATA_DIR/db.sqlite3" ] || [ ! -f "$DATA_DIR/rsa_key.pem" ]; then
    fail backup_failed "db.sqlite3 or rsa_key.pem missing in $DATA_DIR"
fi
if ! getent group "$PULL_GROUP" >/dev/null; then
    fail backup_failed "group $PULL_GROUP missing"
fi

NAME="vaultwarden-$(date +%Y%m%d-%H%M%S).tar.gz.gpg"
WORK=$(mktemp -d "$TMP_BASE/run.XXXXXX")
STAGE="$WORK/stage"
mkdir -p "$STAGE/data" "$STAGE/app/caddy" "$STAGE/caddy-pki"

log "1. Database copy (sqlite3 .backup)"
if sqlite3 -cmd ".timeout 30000" "$DATA_DIR/db.sqlite3" ".backup '$STAGE/data/db.sqlite3'" >>"$LOG_FILE" 2>&1; then
    log "   database copied"
else
    fail backup_failed "sqlite3 .backup failed"
fi
CHECK=$(sqlite3 -readonly "$STAGE/data/db.sqlite3" "PRAGMA integrity_check;" 2>&1)
if [ "$CHECK" = "ok" ]; then
    log "   integrity check on the copy: ok"
else
    fail backup_failed "integrity check on the database copy failed: $(echo "$CHECK" | head -c 200)"
fi
COUNTS=$(db_counts "$STAGE/data/db.sqlite3")
read -r N_USERS N_CIPHERS N_ATTACH N_SENDS <<< "$COUNTS"
log "   users $N_USERS, items $N_CIPHERS, attachments $N_ATTACH, sends $N_SENDS"

log "2. Files"
for D in attachments sends; do
    if [ -d "$DATA_DIR/$D" ]; then
        cp -a "$DATA_DIR/$D" "$STAGE/data/" || fail backup_failed "copy of $D failed"
    fi
done
cp -a "$DATA_DIR/rsa_key.pem" "$STAGE/data/" || fail backup_failed "copy of rsa_key.pem failed"
if [ -f "$DATA_DIR/config.json" ]; then
    cp -a "$DATA_DIR/config.json" "$STAGE/data/" || fail backup_failed "copy of config.json failed"
fi
cp -a "$APP_DIR/.env" "$APP_DIR/docker-compose.yml" "$STAGE/app/" || fail backup_failed "copy of compose files failed"
cp -a "$APP_DIR/caddy/conf" "$STAGE/app/caddy/" || fail backup_failed "copy of Caddyfile failed"
if [ -d "$APP_DIR/caddy-data/caddy/pki" ]; then
    cp -a "$APP_DIR/caddy-data/caddy/pki" "$STAGE/caddy-pki/" || fail backup_failed "copy of Caddy CA failed"
fi
DB_SHA=$(sha256sum "$STAGE/data/db.sqlite3" | awk '{print $1}')
KEY_SHA=$(sha256sum "$STAGE/data/rsa_key.pem" | awk '{print $1}')
IMAGE=$(awk '/image: vaultwarden\/server/ {print $2}' "$APP_DIR/docker-compose.yml")
{
    echo "bundle=$NAME"
    echo "created=$(date -Is)"
    echo "host=$(hostname)"
    echo "image=$IMAGE"
    echo "users=$N_USERS"
    echo "ciphers=$N_CIPHERS"
    echo "attachments=$N_ATTACH"
    echo "sends=$N_SENDS"
    echo "db_sha256=$DB_SHA"
    echo "rsa_key_sha256=$KEY_SHA"
} > "$STAGE/MANIFEST.txt"
log "   staged: $(du -sh "$STAGE" | awk '{print $1}')"

log "3. Encrypt (GnuPG AES256)"
tar -C "$STAGE" -czf - . | gpg_run --symmetric --cipher-algo AES256 -o "$WORK/$NAME" 2>>"$LOG_FILE"
RC=("${PIPESTATUS[@]}")
if [ "${RC[0]}" -eq 0 ] && [ "${RC[1]}" -eq 0 ] && [ -s "$WORK/$NAME" ]; then
    log "   encrypted: $NAME ($(du -h "$WORK/$NAME" | awk '{print $1}'))"
else
    fail backup_failed "tar or gpg failed (tar ${RC[0]}, gpg ${RC[1]})"
fi
rm -rf "$STAGE"

log "4. Verify (decrypt and check the new bundle)"
VERIFY="$WORK/verify"
mkdir -p "$VERIFY"
gpg_run --decrypt "$WORK/$NAME" 2>>"$LOG_FILE" | tar -C "$VERIFY" -xzf - 2>>"$LOG_FILE"
RC=("${PIPESTATUS[@]}")
V_ERR=""
if [ "${RC[0]}" -ne 0 ] || [ "${RC[1]}" -ne 0 ]; then
    V_ERR="decrypt or extract failed (gpg ${RC[0]}, tar ${RC[1]})"
elif [ "$(sqlite3 -readonly "$VERIFY/data/db.sqlite3" 'PRAGMA integrity_check;' 2>&1)" != "ok" ]; then
    V_ERR="integrity check failed on the decrypted database"
elif [ "$(db_counts "$VERIFY/data/db.sqlite3")" != "$COUNTS" ]; then
    V_ERR="counts in the decrypted database do not match"
elif [ "$(sha256sum "$VERIFY/data/db.sqlite3" | awk '{print $1}')" != "$DB_SHA" ]; then
    V_ERR="decrypted database checksum does not match"
elif [ "$(sha256sum "$VERIFY/data/rsa_key.pem" 2>/dev/null | awk '{print $1}')" != "$KEY_SHA" ]; then
    V_ERR="rsa_key.pem missing or different in the bundle"
elif [ ! -s "$VERIFY/MANIFEST.txt" ]; then
    V_ERR="MANIFEST.txt missing in the bundle"
fi
if [ "$TEST_FAIL" = "verify" ]; then
    V_ERR="forced verify failure (test only, real result: ${V_ERR:-ok})"
fi
if [ -n "$V_ERR" ]; then
    fail verify_failed "Backup $NAME failed its check: $V_ERR. Bundle discarded."
else
    log "   decrypted bundle: integrity ok, counts match, checksums match"
fi
rm -rf "$VERIFY"

log "5. Store in $OUT_DIR (keep $KEEP)"
HASH=$(sha256sum "$WORK/$NAME" | awk '{print $1}')
if install -m 640 -o root -g "$PULL_GROUP" "$WORK/$NAME" "$OUT_DIR/.$NAME.part" && \
   mv "$OUT_DIR/.$NAME.part" "$OUT_DIR/$NAME" && \
   echo "$HASH  $NAME" > "$OUT_DIR/$NAME.sha256" && \
   chown root:"$PULL_GROUP" "$OUT_DIR/$NAME.sha256" && chmod 640 "$OUT_DIR/$NAME.sha256"; then
    log "   stored: $NAME sha256 $HASH"
else
    rm -f "$OUT_DIR/.$NAME.part"
    fail backup_failed "could not store the bundle in $OUT_DIR"
fi
find "$OUT_DIR" -maxdepth 1 -type f -name 'vaultwarden-*.tar.gz.gpg' -printf '%f\n' | sort | head -n -"$KEEP" | \
while read -r OLD; do
    rm -f "$OUT_DIR/$OLD" "$OUT_DIR/$OLD.sha256"
    log "   pruned: $OLD"
done
log "   bundles kept: $(find "$OUT_DIR" -maxdepth 1 -type f -name 'vaultwarden-*.tar.gz.gpg' | wc -l)"
if [ -z "$TEST_FAIL" ]; then
    state_set last_backup_ok "$(date +%s)"
    state_set last_bundle "$NAME"
fi

SUMMARY="users $N_USERS, items $N_CIPHERS, attachments $N_ATTACH"
if [ "$LOCAL_ONLY" -eq 1 ]; then
    event backup_ok "Backup $NAME verified ($SUMMARY). Local only, R320 copy skipped." "$NAME"
    log "DONE (local only)."
    exit 0
fi

log "6. Copy to R320 ($R320_USER@$R320_HOST)"
PORT="$R320_PORT"
[ "$TEST_FAIL" = "offsite" ] && PORT="1"
if [ ! -s "$R320_KH" ]; then
    OFF_ERR="R320 host key not set up ($R320_KH missing)"
else
    REPLY=$(ssh -i "$R320_KEY" -p "$PORT" -o IdentitiesOnly=yes -o BatchMode=yes \
            -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$R320_KH" -o ConnectTimeout=15 \
            "$R320_USER@$R320_HOST" "put $NAME $HASH" < "$OUT_DIR/$NAME" 2>>"$LOG_FILE")
    if [ "$REPLY" = "OK $NAME $HASH" ]; then
        OFF_ERR=""
    else
        OFF_ERR="R320 did not confirm the copy (reply: $(echo "$REPLY" | head -c 120))"
    fi
fi
if [ -n "$OFF_ERR" ]; then
    event backup_ok "Backup $NAME verified ($SUMMARY). R320 copy FAILED." "$NAME"
    fail offsite_failed "R320 copy of $NAME failed: $OFF_ERR"
fi
[ -z "$TEST_FAIL" ] && state_set last_r320_ok "$(date +%s)"
log "   R320 confirmed $NAME (checksum matched)"
event backup_ok "Backup $NAME verified ($SUMMARY). R320 copy confirmed." "$NAME"
log "DONE."
exit 0
VWEOF_VW_BACKUP_SH
cat > "$SBIN/vw-backup-check.sh" <<'VWEOF_VW_BACKUP_CHECK_SH'
#!/bin/bash
# ==========================================================
# Script:  vw-backup-check.sh
# Author:  SteelByte
# Host:    VM 206 (Vaultwarden-01), run as root by
#          vw-backup-check.service (daily 09:05)
# Purpose: Watch the watchers for the Vaultwarden backups.
#          Pushes (through Wazuh) when the newest verified
#          backup, the last confirmed R320 copy, or the last
#          confirmed desktop copy is older than 8 days, and
#          once per new Vaultwarden release on GitHub.
# Usage:   vw-backup-check.sh [--test-stale]
# ==========================================================

APP_DIR="/opt/vaultwarden"
STATE_FILE="/var/lib/vw-backup/state"
ACK_FILE="/var/lib/vw-pull/last-ack"
EVENTS="/var/log/vw-backup/events.json"
LOG_FILE="/var/log/vw-backup/vw-backup-check.log"
MAX_DAYS=8
RELEASE_API="https://api.github.com/repos/dani-garcia/vaultwarden/releases/latest"
RELEASES_URL="https://github.com/dani-garcia/vaultwarden/releases"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

event() {
    jq -cn --arg e "$1" --arg m "$2" --arg h "$(hostname)" \
        '{vw_backup: {event: $e, message: $m, bundle: "", host: $h}}' >> "$EVENTS"
}

state_get() {
    grep "^$1=" "$STATE_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2-
}

state_set() {
    local tmp="$STATE_FILE.tmp"
    { grep -v "^$1=" "$STATE_FILE" 2>/dev/null; echo "$1=$2"; } > "$tmp" && mv "$tmp" "$STATE_FILE"
}

age_days() {
    # age_days EPOCH -> whole days since EPOCH (999 if unknown)
    if [[ "$1" =~ ^[0-9]+$ ]]; then
        echo $(( ($(date +%s) - $1) / 86400 ))
    else
        echo 999
    fi
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root"
    exit 1
fi

if [ "${1:-}" = "--test-stale" ]; then
    event stale "[TEST] Vaultwarden backup check: this is a test of the stale-backup alert."
    log "Test stale event written"
    exit 0
elif [ -n "${1:-}" ]; then
    echo "Usage: $0 [--test-stale]"
    exit 1
fi

log "=== Daily backup check ==="
PROBLEMS=0
# Before the first success of each kind, the clock starts at setup_time.
SETUP=$(state_get setup_time)
LAST_B=$(state_get last_backup_ok)
LAST_R=$(state_get last_r320_ok)
LAST_D=$(awk '{print $1}' "$ACK_FILE" 2>/dev/null)
B_AGE=$(age_days "${LAST_B:-$SETUP}")
R_AGE=$(age_days "${LAST_R:-$SETUP}")
D_AGE=$(age_days "${LAST_D:-$SETUP}")
log "Ages in days: backup $B_AGE, R320 copy $R_AGE, desktop copy $D_AGE (limit $MAX_DAYS)"
say_age() {
    if [ "$1" -eq 999 ]; then echo "on record"; else echo "in $1 days"; fi
}
if [ "$B_AGE" -gt "$MAX_DAYS" ]; then
    event stale "No verified Vaultwarden backup $(say_age "$B_AGE")."
    PROBLEMS=$((PROBLEMS + 1))
fi
if [ "$R_AGE" -gt "$MAX_DAYS" ]; then
    event stale "No confirmed R320 copy of the Vaultwarden backup $(say_age "$R_AGE")."
    PROBLEMS=$((PROBLEMS + 1))
fi
if [ "$D_AGE" -gt "$MAX_DAYS" ]; then
    event stale "No confirmed desktop copy of the Vaultwarden backup $(say_age "$D_AGE")."
    PROBLEMS=$((PROBLEMS + 1))
fi
log "Backup problems found: $PROBLEMS"

PINNED=$(awk -F: '/image: vaultwarden\/server:/ {print $NF}' "$APP_DIR/docker-compose.yml" | tr -d ' ')
LATEST=$(curl -fsS -m 20 -H 'Accept: application/vnd.github+json' "$RELEASE_API" 2>>"$LOG_FILE" | jq -r '.tag_name // empty' 2>>"$LOG_FILE")
if [[ ! "$LATEST" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || [ -z "$PINNED" ]; then
    log "Release check skipped (pinned '$PINNED', latest '$LATEST')"
elif [ "$LATEST" = "$PINNED" ]; then
    log "Vaultwarden $PINNED is the latest release"
elif [ "$(printf '%s\n%s\n' "$PINNED" "$LATEST" | sort -V | tail -n 1)" = "$LATEST" ] && \
     [ "$(state_get update_notified)" != "$LATEST" ]; then
    event update_available "Vaultwarden $LATEST is available (VM 206 runs $PINNED). Read the release notes: $RELEASES_URL"
    state_set update_notified "$LATEST"
    log "Update notice sent for $LATEST"
else
    log "No new release to notify (latest $LATEST, running $PINNED)"
fi
log "DONE."
exit 0
VWEOF_VW_BACKUP_CHECK_SH
cat > "$SBIN/vw-add-pull-key.sh" <<'VWEOF_VW_ADD_PULL_KEY_SH'
#!/bin/bash
# ==========================================================
# Script:  vw-add-pull-key.sh
# Author:  SteelByte
# Host:    VM 206 (Vaultwarden-01), run as root (the desktop
#          setup calls it through sudo)
# Purpose: Install the desktop's pull public key (read from
#          stdin) for user ****, locked to vw-serve.sh and
#          to the desktop's address. Replaces any older key.
# ==========================================================

AUTH_DIR="/home/****/.ssh"
AUTH_FILE="$AUTH_DIR/authorized_keys"
FORCED="/usr/local/sbin/vw-serve.sh"
FROM="10.10.65.11"
LOG_FILE="/var/log/vw-backup/vw-add-pull-key.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root"
    exit 1
fi
KEY=$(head -n 5 | tr -d '\r' | grep -m1 -E '^ssh-ed25519 [A-Za-z0-9+/]+={0,2}( [A-Za-z0-9@._-]+)?$')
if [ -z "$KEY" ]; then
    log "ERROR: no valid ssh-ed25519 public key on stdin. Nothing changed."
    exit 1
fi
TMP=$(mktemp)
echo "$KEY" > "$TMP"
if ! ssh-keygen -l -f "$TMP" >/dev/null 2>&1; then
    rm -f "$TMP"
    log "ERROR: ssh-keygen could not read the key. Nothing changed."
    exit 1
fi
FP=$(ssh-keygen -l -f "$TMP")
rm -f "$TMP"
install -d -m 755 -o root -g root "$AUTH_DIR"
[ -f "$AUTH_FILE" ] && cp -a "$AUTH_FILE" "$AUTH_FILE.bak-$(date +%Y%m%d-%H%M%S)"
echo "restrict,from=\"$FROM\",command=\"$FORCED\" $KEY" > "$AUTH_FILE"
chown root:root "$AUTH_FILE"
chmod 644 "$AUTH_FILE"
log "Pull key installed for **** (from $FROM only, forced command $FORCED): $FP"
exit 0
VWEOF_VW_ADD_PULL_KEY_SH
cat > "$SBIN/vw-link-r320.sh" <<'VWEOF_VW_LINK_R320_SH'
#!/bin/bash
# ==========================================================
# Script:  vw-link-r320.sh
# Author:  SteelByte
# Host:    VM 206 (Vaultwarden-01), run as root
# Purpose: Finish the VM 206 to R320 link: install the R320
#          host key (copied from the R320 through the desktop
#          to /home/****/r320-hostkey.pub), test the
#          receive-only login with "list", then run the first
#          full backup (encrypt, verify, R320 copy).
# ==========================================================

HOSTKEY_IN="/home/****/r320-hostkey.pub"
R320_HOST="10.10.50.10"
R320_USER="****"
R320_KEY="/root/.ssh/vw_r320_ed25519"
R320_KH="/etc/vw-backup/r320_known_hosts"
BACKUP="/usr/local/sbin/vw-backup.sh"
LOG_FILE="/var/log/vw-backup/vw-link-r320-$(date +%Y%m%d-%H%M%S).log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    log "FAILED. Log: $LOG_FILE"
    exit 1
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root"
    exit 1
fi
LINE=$(tr -d '\r' < "$HOSTKEY_IN" 2>/dev/null | grep -m1 -E '^ssh-ed25519 [A-Za-z0-9+/]+={0,2}( .*)?$')
if [ -z "$LINE" ]; then
    fail "$HOSTKEY_IN missing or not an ssh-ed25519 host key (run the desktop scp step first). Nothing changed."
fi
KEYPART=$(echo "$LINE" | awk '{print $1" "$2}')
echo "$R320_HOST $KEYPART" > "$R320_KH"
chmod 644 "$R320_KH"
log "R320 host key installed: $(ssh-keygen -l -f "$R320_KH")"

REPLY=$(ssh -i "$R320_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes \
        -o UserKnownHostsFile="$R320_KH" -o ConnectTimeout=15 "$R320_USER@$R320_HOST" list 2>>"$LOG_FILE")
if echo "$REPLY" | tail -n 1 | grep -q '^OK '; then
    log "PASS: receive-only login to $R320_USER@$R320_HOST works"
    echo "$REPLY" | tee -a "$LOG_FILE"
else
    tail -n 5 "$LOG_FILE"
    fail "login test to $R320_USER@$R320_HOST failed"
fi

SHELL_TEST=$(ssh -i "$R320_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes \
        -o UserKnownHostsFile="$R320_KH" -o ConnectTimeout=15 "$R320_USER@$R320_HOST" "cat /etc/hostname" 2>&1)
if echo "$SHELL_TEST" | grep -q "ERR command not allowed"; then
    log "PASS: any other command is refused on the R320 (key is receive-only)"
else
    fail "R320 did not refuse an arbitrary command (reply: $(echo "$SHELL_TEST" | head -c 120))"
fi

log "=== First full backup ==="
if "$BACKUP"; then
    log "DONE. Backup stored on VM 206 and confirmed on the R320. Log: $LOG_FILE"
else
    fail "full backup run failed (see /var/log/vw-backup/vw-backup.log)"
fi
VWEOF_VW_LINK_R320_SH
cat > "$SBIN/vw-restore-test.sh" <<'VWEOF_VW_RESTORE_TEST_SH'
#!/bin/bash
# ==========================================================
# Script:  vw-restore-test.sh
# Author:  SteelByte
# Host:    VM 206 (Vaultwarden-01), run as root
# Purpose: Restore drill. Decrypts the newest bundle, checks
#          it against its MANIFEST, restores it the way the
#          Vaultwarden wiki says (no stale db.sqlite3-wal),
#          and starts a throwaway Vaultwarden on
#          127.0.0.1:8099 with the restored data. The live
#          Vaultwarden is not touched.
# Usage:   vw-restore-test.sh          check, then remove it
#          vw-restore-test.sh --keep   leave it running for a
#                                      login test over an SSH tunnel
#          vw-restore-test.sh --cleanup remove a kept one
# ==========================================================

APP_DIR="/opt/vaultwarden"
OUT_DIR="/srv/vw-backup"
STATE_DIR="/var/lib/vw-backup"
GPG_HOME="$STATE_DIR/gnupg"
PASS_FILE="/etc/vw-backup/passphrase"
RDIR="$STATE_DIR/restore-test"
EVENTS="/var/log/vw-backup/events.json"
LOG_FILE="/var/log/vw-backup/vw-restore-test-$(date +%Y%m%d-%H%M%S).log"
CNAME="vw-restore-test"
PORT="8099"
MODE="${1:-check}"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

event() {
    jq -cn --arg e "$1" --arg m "$2" --arg b "${3:-}" --arg h "$(hostname)" \
        '{vw_backup: {event: $e, message: $m, bundle: $b, host: $h}}' >> "$EVENTS"
}

remove_test() {
    docker rm -f "$CNAME" >/dev/null 2>&1
    rm -rf "$RDIR"
}

fail() {
    log "ERROR: $1"
    event restore_test_failed "Restore drill failed: $1" "${NAME:-}"
    remove_test
    log "FAILED. Throwaway removed. Log: $LOG_FILE"
    exit 1
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root"
    exit 1
fi
case "$MODE" in
    check|--keep) ;;
    --cleanup)
        remove_test
        log "Throwaway restore container and files removed"
        exit 0
        ;;
    *) echo "Usage: $0 [--keep|--cleanup]"; exit 1 ;;
esac
if docker ps -a --format '{{.Names}}' | grep -qx "$CNAME" || [ -e "$RDIR" ]; then
    echo "ERROR: a restore test already exists. Run: $0 --cleanup"
    exit 1
fi

NAME=$(find "$OUT_DIR" -maxdepth 1 -type f -name 'vaultwarden-*.tar.gz.gpg' -printf '%f\n' | sort | tail -n 1)
[ -n "$NAME" ] || fail "no bundle in $OUT_DIR"
log "Bundle: $NAME"
umask 077
mkdir -p "$RDIR/extract"
if (cd "$OUT_DIR" && sha256sum -c --quiet "$NAME.sha256") >>"$LOG_FILE" 2>&1; then
    log "PASS: bundle SHA256 matches its .sha256 file"
else
    fail "bundle SHA256 does not match"
fi
gpg --homedir "$GPG_HOME" --batch --yes --quiet --no-symkey-cache --pinentry-mode loopback \
    --passphrase-file "$PASS_FILE" --decrypt "$OUT_DIR/$NAME" 2>>"$LOG_FILE" | tar -C "$RDIR/extract" -xzf - 2>>"$LOG_FILE"
RC=("${PIPESTATUS[@]}")
if [ "${RC[0]}" -eq 0 ] && [ "${RC[1]}" -eq 0 ]; then
    log "PASS: decrypted and extracted"
else
    fail "decrypt or extract failed (gpg ${RC[0]}, tar ${RC[1]})"
fi
M="$RDIR/extract/MANIFEST.txt"
DB="$RDIR/extract/data/db.sqlite3"
mval() { grep "^$1=" "$M" | cut -d= -f2-; }
[ -s "$M" ] || fail "MANIFEST.txt missing"
[ "$(sqlite3 -readonly "$DB" 'PRAGMA integrity_check;' 2>&1)" = "ok" ] || fail "integrity check failed"
log "PASS: SQLite integrity check ok"
COUNTS=$(sqlite3 -readonly "$DB" "SELECT (SELECT count(*) FROM users)||' '||(SELECT count(*) FROM ciphers)||' '||(SELECT count(*) FROM attachments)||' '||(SELECT count(*) FROM sends);")
WANT="$(mval users) $(mval ciphers) $(mval attachments) $(mval sends)"
[ "$COUNTS" = "$WANT" ] || fail "counts $COUNTS do not match manifest $WANT"
log "PASS: counts match the manifest (users, items, attachments, sends: $COUNTS)"
[ "$(sha256sum "$DB" | awk '{print $1}')" = "$(mval db_sha256)" ] || fail "database checksum does not match manifest"
[ "$(sha256sum "$RDIR/extract/data/rsa_key.pem" | awk '{print $1}')" = "$(mval rsa_key_sha256)" ] || fail "rsa_key.pem checksum does not match manifest"
log "PASS: database and rsa_key.pem checksums match the manifest"
LIVE=$(sqlite3 -readonly "$APP_DIR/vw-data/db.sqlite3" "SELECT (SELECT count(*) FROM users)||' '||(SELECT count(*) FROM ciphers);" 2>/dev/null)
log "Live vault now (users, items): $LIVE  (differences only mean changes since the backup)"

mv "$RDIR/extract/data" "$RDIR/data"
rm -f "$RDIR/data/db.sqlite3-wal" "$RDIR/data/db.sqlite3-shm"
IMAGE=$(mval image)
[ -n "$IMAGE" ] || IMAGE=$(awk '/image: vaultwarden\/server/ {print $2}' "$APP_DIR/docker-compose.yml")
if docker run -d --name "$CNAME" -p "127.0.0.1:$PORT:80" \
     -e DOMAIN="http://localhost:$PORT" -e SIGNUPS_ALLOWED=false -e INVITATIONS_ALLOWED=false \
     -v "$RDIR/data:/data" "$IMAGE" >>"$LOG_FILE" 2>&1; then
    log "Throwaway Vaultwarden started from the restored data ($IMAGE)"
else
    fail "docker run failed"
fi
OK=0
for i in $(seq 1 30); do
    if [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/alive")" = "200" ]; then
        OK=1
        break
    fi
    sleep 2
done
[ "$OK" -eq 1 ] || fail "restored Vaultwarden did not answer /alive"
log "PASS: restored Vaultwarden is up (answered /alive after about $((i * 2)) seconds)"

if [ "$MODE" = "--keep" ]; then
    event restore_test_ok "Restore drill passed for $NAME (counts $COUNTS). Throwaway left running for a login test." "$NAME"
    log "KEPT RUNNING on 127.0.0.1:$PORT for a login test. Remove it with: $0 --cleanup"
    exit 0
fi
remove_test
event restore_test_ok "Restore drill passed for $NAME (counts $COUNTS)." "$NAME"
log "DONE. Restore drill passed, throwaway removed. Log: $LOG_FILE"
exit 0
VWEOF_VW_RESTORE_TEST_SH
cat > "$SBIN/vw-serve.sh" <<'VWEOF_VW_SERVE_SH'
#!/bin/bash
# ==========================================================
# Script:  vw-serve.sh
# Author:  SteelByte
# Host:    VM 206 (Vaultwarden-01)
# Purpose: Forced command for the desktop's pull key (user
#          ****). The key can only run these commands:
#            latest            name of the newest bundle
#            get64 NAME        send that bundle as one base64 line
#            sha NAME          its SHA256
#            ack NAME SHA256   desktop saved it and the hash matched
#            fail REASON       desktop could not save it
#          Anything else is refused. Results go to Wazuh.
# ==========================================================

OUT_DIR="/srv/vw-backup"
PULL_EVENTS="/var/log/vw-backup/pull-events.json"
ACK_FILE="/var/lib/vw-pull/last-ack"
NAME_RE='^vaultwarden-[0-9]{8}-[0-9]{6}\.tar\.gz\.gpg$'
HASH_RE='^[0-9a-f]{64}$'

event() {
    jq -cn --arg e "$1" --arg m "$2" --arg b "${3:-}" --arg h "$(hostname)" \
        '{vw_backup: {event: $e, message: $m, bundle: $b, host: $h}}' >> "$PULL_EVENTS"
}

refuse() {
    echo "ERR $1" >&2
    exit 1
}

read -r -a ARGS <<< "${SSH_ORIGINAL_COMMAND:-}"
CMD="${ARGS[0]:-}"
NAME="${ARGS[1]:-}"

valid_name() {
    [[ "$NAME" =~ $NAME_RE ]] && [ -f "$OUT_DIR/$NAME" ] && [ -f "$OUT_DIR/$NAME.sha256" ]
}

case "$CMD" in
    latest)
        if [ "${#ARGS[@]}" -ne 1 ]; then
            refuse "usage"
        fi
        NEWEST=$(find "$OUT_DIR" -maxdepth 1 -type f -name 'vaultwarden-*.tar.gz.gpg' -printf '%f\n' | \
                 grep -E "$NAME_RE" | sort | tail -n 1)
        if [ -z "$NEWEST" ]; then
            refuse "no bundles"
        fi
        echo "$NEWEST"
        ;;
    get64)
        if [ "${#ARGS[@]}" -ne 2 ] || ! valid_name; then
            refuse "bad name"
        fi
        base64 -w 0 "$OUT_DIR/$NAME"
        echo
        ;;
    sha)
        if [ "${#ARGS[@]}" -ne 2 ] || ! valid_name; then
            refuse "bad name"
        fi
        awk '{print $1}' "$OUT_DIR/$NAME.sha256"
        ;;
    ack)
        HASH="${ARGS[2]:-}"
        if [ "${#ARGS[@]}" -ne 3 ] || ! valid_name || [[ ! "$HASH" =~ $HASH_RE ]]; then
            refuse "bad ack"
        fi
        if [ "$HASH" = "$(awk '{print $1}' "$OUT_DIR/$NAME.sha256")" ]; then
            echo "$(date +%s) $NAME" > "$ACK_FILE"
            event desktop_pull "Desktop saved $NAME to D:\\Backups\\Vaultwarden (SHA256 matched)." "$NAME"
            echo "OK"
        else
            event offsite_failed "Desktop copy of $NAME has the wrong SHA256." "$NAME"
            refuse "hash mismatch"
        fi
        ;;
    fail)
        REASON=$(printf '%s' "${SSH_ORIGINAL_COMMAND#fail }" | tr -cd 'A-Za-z0-9 ._:-' | cut -c1-200)
        event offsite_failed "Desktop copy failed: $REASON"
        echo "OK"
        ;;
    *)
        refuse "command not allowed"
        ;;
esac
exit 0
VWEOF_VW_SERVE_SH
for H in vw-backup.sh vw-backup-check.sh vw-add-pull-key.sh vw-link-r320.sh vw-restore-test.sh vw-serve.sh; do
    if bash -n "$SBIN/$H"; then
        log "Installed $SBIN/$H"
    else
        fail "syntax check of $H"
    fi
done
chmod 700 "$SBIN/vw-backup.sh" "$SBIN/vw-backup-check.sh" "$SBIN/vw-add-pull-key.sh" \
          "$SBIN/vw-link-r320.sh" "$SBIN/vw-restore-test.sh"
chmod 755 "$SBIN/vw-serve.sh"

log "=== 4. Push key for the R320 ==="
install -d -m 700 /root/.ssh
if [ -e "$PUSH_KEY" ]; then
    fail "$PUSH_KEY already exists"
fi
if ssh-keygen -q -t ed25519 -N '' -C "vw-backup@vaultwarden-01" -f "$PUSH_KEY"; then
    cp "$PUSH_KEY.pub" "$PUSH_PUB_OUT"
    chown ****:**** "$PUSH_PUB_OUT"
    chmod 644 "$PUSH_PUB_OUT"
    log "Push key created. Public key (safe to copy): $PUSH_PUB_OUT"
    ssh-keygen -l -f "$PUSH_KEY.pub" | tee -a "$LOG_FILE"
else
    fail "ssh-keygen"
fi

log "=== 5. systemd timers ==="
cat > /etc/systemd/system/vw-backup.service <<'UNIT'
[Unit]
Description=Weekly encrypted Vaultwarden backup (VM 206)
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/vw-backup.sh
Nice=10
UNIT
cat > /etc/systemd/system/vw-backup.timer <<'UNIT'
[Unit]
Description=Run the Vaultwarden backup every Sunday at 03:15

[Timer]
OnCalendar=Sun *-*-* 03:15:00
Persistent=true

[Install]
WantedBy=timers.target
UNIT
cat > /etc/systemd/system/vw-backup-check.service <<'UNIT'
[Unit]
Description=Daily check of Vaultwarden backup freshness and releases
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/vw-backup-check.sh
UNIT
cat > /etc/systemd/system/vw-backup-check.timer <<'UNIT'
[Unit]
Description=Run the Vaultwarden backup check daily at 09:05

[Timer]
OnCalendar=*-*-* 09:05:00
Persistent=true

[Install]
WantedBy=timers.target
UNIT
if systemd-analyze verify /etc/systemd/system/vw-backup.service /etc/systemd/system/vw-backup.timer \
       /etc/systemd/system/vw-backup-check.service /etc/systemd/system/vw-backup-check.timer >>"$LOG_FILE" 2>&1 && \
   systemctl daemon-reload && systemctl enable --now vw-backup.timer vw-backup-check.timer >>"$LOG_FILE" 2>&1; then
    log "Timers enabled:"
    systemctl list-timers vw-backup.timer vw-backup-check.timer --no-pager | head -n 3 | tee -a "$LOG_FILE"
else
    fail "systemd unit check or enable failed"
fi

log "=== 6. Log rotation ==="
cat > /etc/logrotate.d/vw-backup <<'ROT'
/var/log/vw-backup/*.json /var/log/vw-backup/*.log {
    weekly
    rotate 8
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
ROT
if logrotate -d /etc/logrotate.d/vw-backup >>"$LOG_FILE" 2>&1; then
    log "logrotate config valid"
else
    fail "logrotate config check"
fi

log "=== 7. Wazuh log watch ==="
cp -a "$OSSEC_CONF" "$BK/ossec.conf"
cat >> "$OSSEC_CONF" <<'XML'

<!-- Added by setup-vw-backup-vm206-v1.sh: Vaultwarden backup events. -->
<ossec_config>
  <localfile>
    <log_format>json</log_format>
    <location>/var/log/vw-backup/events.json</location>
  </localfile>
  <localfile>
    <log_format>json</log_format>
    <location>/var/log/vw-backup/pull-events.json</location>
  </localfile>
</ossec_config>
XML
if /var/ossec/bin/wazuh-logcollector -t >>"$LOG_FILE" 2>&1 && systemctl restart wazuh-agent && \
   sleep 10 && systemctl is-active --quiet wazuh-agent; then
    log "Wazuh agent now reads the backup event files"
else
    cp -a "$BK/ossec.conf" "$OSSEC_CONF"
    systemctl restart wazuh-agent
    fail "agent config test or restart failed, ossec.conf restored"
fi

log "=== 8. Local test backup (encrypt, decrypt, verify) ==="
if "$SBIN/vw-backup.sh" --local-only; then
    log "PASS: local test backup verified"
    find "$OUT_DIR" -maxdepth 1 -type f -printf "%M %u:%g %s %f\n" | sort -k4 | tee -a "$LOG_FILE"
else
    fail "local test backup failed (see $LOG_DIR/vw-backup.log)"
fi
log "DONE. Next: desktop step to swap the push key and R320 host key. Log: $LOG_FILE"

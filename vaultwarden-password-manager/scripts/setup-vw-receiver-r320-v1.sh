#!/bin/bash
# ==========================================================
# Script:  setup-vw-receiver-r320-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    R320 (STEELBYTE-R320), run as root
# Purpose: Receive side for the weekly Vaultwarden backups.
#          Creates ZFS dataset rpool/vaultwarden-backup (20G
#          quota), user **** (no password), and installs
#          VM 206's push key locked to vw-receive.sh and to
#          10.10.50.206 (it can only store a bundle with a
#          matching SHA256 and keep the newest 5). Also
#          installs vw-restore-check-r320.sh. Ends with a
#          local test of the receive script. Prints no secrets.
# ==========================================================

EXPECTED_HOST="****-r320"
DATASET="rpool/vaultwarden-backup"
DEST="/rpool/vaultwarden-backup"
QUOTA="20G"
RX_USER="****"
FROM_IP="10.10.50.206"
PUB_IN="/root/vw-r320-push.pub"
SBIN="/usr/local/sbin"
AUTH_DIR="/home/$RX_USER/.ssh"
AUTH_FILE="$AUTH_DIR/authorized_keys"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG_FILE="/root/setup-vw-receiver-r320-$STAMP.log"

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
    echo "ERROR: run as root"
    exit 1
fi
if [ "$(hostname | tr '[:upper:]' '[:lower:]')" != "$EXPECTED_HOST" ]; then
    fail "this is $(hostname), not the R320. Nothing changed."
else
    log "Host OK: $(hostname)"
fi
KEY=$(tr -d '\r' < "$PUB_IN" 2>/dev/null | grep -m1 -E '^ssh-ed25519 [A-Za-z0-9+/]+={0,2} vw-backup@vaultwarden-01$')
if [ -z "$KEY" ]; then
    fail "$PUB_IN missing or not the VM 206 push key (run the desktop scp step first). Nothing changed."
else
    log "VM 206 push key found: $(echo "$KEY" | ssh-keygen -l -f - 2>/dev/null)"
fi
if zfs list "$DATASET" >/dev/null 2>&1 || [ -e "$DEST" ]; then
    fail "$DATASET or $DEST already exists. Nothing changed."
fi
if id "$RX_USER" >/dev/null 2>&1; then
    fail "user $RX_USER already exists. Nothing changed."
fi
SSHD_T=$(sshd -T -C "user=$RX_USER,host=$FROM_IP,addr=$FROM_IP" 2>>"$LOG_FILE")
if ! grep -qx 'pubkeyauthentication yes' <<< "$SSHD_T"; then
    fail "sshd does not allow public key login for $RX_USER. Nothing changed."
fi
if grep -qE '^(allowusers|allowgroups|denyusers|denygroups) ' <<< "$SSHD_T"; then
    grep -E '^(allowusers|allowgroups|denyusers|denygroups) ' <<< "$SSHD_T" | tee -a "$LOG_FILE"
    fail "sshd has Allow/Deny user rules (shown above); $RX_USER would need adding there first. Nothing changed."
fi
log "sshd allows key login for $RX_USER (no Allow/Deny rules)"

log "=== 1. ZFS dataset ==="
if zfs create -o mountpoint="$DEST" -o quota="$QUOTA" -o compression=off "$DATASET" >>"$LOG_FILE" 2>&1; then
    log "Created $DATASET at $DEST (quota $QUOTA; bundles are encrypted so compression is off)"
else
    fail "zfs create $DATASET"
fi

log "=== 2. User $RX_USER ==="
if useradd -r -m -d "/home/$RX_USER" -s /bin/sh -U -c "Vaultwarden backup receive (VM 206)" "$RX_USER" && \
   usermod -p '*' "$RX_USER"; then
    log "User $RX_USER created (no password, key login only through vw-receive.sh)"
else
    fail "useradd $RX_USER"
fi
chown "$RX_USER:$RX_USER" "$DEST"
chmod 700 "$DEST"

log "=== 3. Scripts in $SBIN ==="
cat > "$SBIN/vw-receive.sh" <<'VWEOF_VW_RECEIVE_SH'
#!/bin/bash
# ==========================================================
# Script:  vw-receive.sh
# Author:  SteelByte
# Host:    R320 (STEELBYTE-R320)
# Purpose: Forced command for VM 206's push key (user
#          ****). The key can only run:
#            put NAME SHA256   receive a bundle on stdin, check
#                              its SHA256, keep the newest 5
#            list              list stored bundles
#          Anything else is refused. Each result goes to the
#          journal (tag vw-receive), which Wazuh reads.
# ==========================================================

DEST="/rpool/vaultwarden-backup"
KEEP=5
MAX_BYTES=4294967296
umask 077
NAME_RE='^vaultwarden-[0-9]{8}-[0-9]{6}\.tar\.gz\.gpg$'
HASH_RE='^[0-9a-f]{64}$'

say() {
    logger -t vw-receive "$1"
}

refuse() {
    say "refused: $1"
    echo "ERR $1" >&2
    exit 1
}

read -r -a ARGS <<< "${SSH_ORIGINAL_COMMAND:-}"
CMD="${ARGS[0]:-}"

case "$CMD" in
    put)
        NAME="${ARGS[1]:-}"
        HASH="${ARGS[2]:-}"
        if [ "${#ARGS[@]}" -ne 3 ] || [[ ! "$NAME" =~ $NAME_RE ]] || [[ ! "$HASH" =~ $HASH_RE ]]; then
            refuse "bad put"
        fi
        if [ -e "$DEST/$NAME" ]; then
            refuse "$NAME already exists"
        fi
        TMP="$DEST/.incoming-$$"
        head -c $((MAX_BYTES + 1)) > "$TMP"
        SIZE=$(stat -c %s "$TMP")
        if [ "$SIZE" -eq 0 ] || [ "$SIZE" -gt "$MAX_BYTES" ]; then
            rm -f "$TMP"
            refuse "size $SIZE out of range"
        fi
        GOT=$(sha256sum "$TMP" | awk '{print $1}')
        if [ "$GOT" != "$HASH" ]; then
            rm -f "$TMP"
            refuse "SHA256 mismatch for $NAME"
        fi
        if ! mv "$TMP" "$DEST/$NAME" || ! echo "$HASH  $NAME" > "$DEST/$NAME.sha256"; then
            rm -f "$TMP"
            refuse "could not store $NAME"
        fi
        find "$DEST" -maxdepth 1 -type f -name 'vaultwarden-*.tar.gz.gpg' -printf '%f\n' | sort | head -n -"$KEEP" | \
        while read -r OLD; do
            rm -f "$DEST/$OLD" "$DEST/$OLD.sha256"
            say "pruned $OLD"
        done
        say "stored $NAME ($SIZE bytes, SHA256 ok)"
        echo "OK $NAME $HASH"
        ;;
    list)
        if [ "${#ARGS[@]}" -ne 1 ]; then
            refuse "bad list"
        fi
        find "$DEST" -maxdepth 1 -type f -name 'vaultwarden-*.tar.gz.gpg' -printf '%f %s\n' | sort
        echo "OK $(find "$DEST" -maxdepth 1 -type f -name 'vaultwarden-*.tar.gz.gpg' | wc -l) bundles"
        ;;
    *)
        refuse "command not allowed"
        ;;
esac
exit 0
VWEOF_VW_RECEIVE_SH
cat > "$SBIN/vw-restore-check-r320.sh" <<'VWEOF_VW_RESTORE_CHECK_R320_SH'
#!/bin/bash
# ==========================================================
# Script:  vw-restore-check-r320.sh
# Author:  SteelByte
# Host:    R320 (STEELBYTE-R320), run as root
# Purpose: Prove the R320 copy can be restored with only the
#          passphrase you keep (iPhone or paper): asks for the
#          passphrase (not stored, not shown), decrypts the
#          newest bundle into a private temp folder, checks the
#          SQLite database and checksums against the MANIFEST,
#          then deletes the decrypted files.
# ==========================================================

DEST="/rpool/vaultwarden-backup"
LOG_FILE="/root/vw-restore-check-r320-$(date +%Y%m%d-%H%M%S).log"
WORK=""

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# shellcheck disable=SC2329  # called by trap on EXIT
cleanup() {
    [ -n "$WORK" ] && rm -rf "$WORK"
}
trap cleanup EXIT

fail() {
    log "ERROR: $1"
    log "FAILED. Decrypted files removed. Log: $LOG_FILE"
    exit 1
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root"
    exit 1
fi
for C in gpg sqlite3 tar sha256sum; do
    command -v "$C" >/dev/null || fail "$C is not installed"
done
NAME=$(find "$DEST" -maxdepth 1 -type f -name 'vaultwarden-*.tar.gz.gpg' -printf '%f\n' | sort | tail -n 1)
[ -n "$NAME" ] || fail "no bundle in $DEST"
log "Newest R320 bundle: $NAME"
(cd "$DEST" && sha256sum -c --quiet "$NAME.sha256") >>"$LOG_FILE" 2>&1 || fail "bundle SHA256 does not match"
log "PASS: bundle SHA256 matches"

umask 077
WORK=$(mktemp -d /root/vw-restore-check.XXXXXX)
mkdir -p "$WORK/gnupg" "$WORK/x"
IFS= read -r -s -p "Backup passphrase: " PASS
echo
[ -n "$PASS" ] || fail "empty passphrase"
gpg --homedir "$WORK/gnupg" --batch --yes --quiet --no-symkey-cache --pinentry-mode loopback \
    --passphrase-fd 3 --decrypt "$DEST/$NAME" 3<<< "$PASS" 2>>"$LOG_FILE" | tar -C "$WORK/x" -xzf - 2>>"$LOG_FILE"
RC=("${PIPESTATUS[@]}")
unset PASS
if [ "${RC[0]}" -ne 0 ] || [ "${RC[1]}" -ne 0 ]; then
    fail "decrypt failed (wrong passphrase or damaged file; gpg ${RC[0]}, tar ${RC[1]})"
fi
log "PASS: decrypted with the passphrase you typed"
M="$WORK/x/MANIFEST.txt"
DB="$WORK/x/data/db.sqlite3"
mval() { grep "^$1=" "$M" | cut -d= -f2-; }
[ -s "$M" ] || fail "MANIFEST.txt missing"
[ "$(sqlite3 -readonly "$DB" 'PRAGMA integrity_check;' 2>&1)" = "ok" ] || fail "SQLite integrity check failed"
log "PASS: SQLite integrity check ok"
COUNTS=$(sqlite3 -readonly "$DB" "SELECT (SELECT count(*) FROM users)||' '||(SELECT count(*) FROM ciphers)||' '||(SELECT count(*) FROM attachments)||' '||(SELECT count(*) FROM sends);")
WANT="$(mval users) $(mval ciphers) $(mval attachments) $(mval sends)"
[ "$COUNTS" = "$WANT" ] || fail "counts $COUNTS do not match manifest $WANT"
[ "$(sha256sum "$DB" | awk '{print $1}')" = "$(mval db_sha256)" ] || fail "database checksum does not match"
[ "$(sha256sum "$WORK/x/data/rsa_key.pem" | awk '{print $1}')" = "$(mval rsa_key_sha256)" ] || fail "rsa_key.pem checksum does not match"
log "PASS: counts and checksums match the manifest (users, items, attachments, sends: $COUNTS)"
log "Bundle created $(mval created) on $(mval host), image $(mval image)"
log "DONE. The R320 copy restores with your passphrase. Decrypted files removed. Log: $LOG_FILE"
exit 0
VWEOF_VW_RESTORE_CHECK_R320_SH
chmod 755 "$SBIN/vw-receive.sh"
chmod 700 "$SBIN/vw-restore-check-r320.sh"
for H in vw-receive.sh vw-restore-check-r320.sh; do
    bash -n "$SBIN/$H" || fail "syntax check of $H"
    log "Installed $SBIN/$H"
done

log "=== 4. Push key (receive-only, from $FROM_IP only) ==="
install -d -m 755 -o root -g root "$AUTH_DIR"
echo "restrict,from=\"$FROM_IP\",command=\"$SBIN/vw-receive.sh\" $KEY" > "$AUTH_FILE"
chown root:root "$AUTH_FILE"
chmod 644 "$AUTH_FILE"
log "authorized_keys written (root-owned, so $RX_USER cannot change it)"

log "=== 5. Local test of vw-receive.sh ==="
TEST_NAME="vaultwarden-20000101-000000.tar.gz.gpg"
TEST_FILE=$(mktemp)
head -c 4096 /dev/urandom > "$TEST_FILE"
TEST_HASH=$(sha256sum "$TEST_FILE" | awk '{print $1}')
chmod 644 "$TEST_FILE"
R1=$(runuser -u "$RX_USER" -- env SSH_ORIGINAL_COMMAND="put $TEST_NAME $TEST_HASH" "$SBIN/vw-receive.sh" < "$TEST_FILE" 2>&1)
R2=$(runuser -u "$RX_USER" -- env SSH_ORIGINAL_COMMAND="put vaultwarden-20000101-000001.tar.gz.gpg $TEST_HASH" "$SBIN/vw-receive.sh" < /dev/null 2>&1)
R3=$(runuser -u "$RX_USER" -- env SSH_ORIGINAL_COMMAND="cat /etc/shadow" "$SBIN/vw-receive.sh" 2>&1)
rm -f "$TEST_FILE" "$DEST/$TEST_NAME" "$DEST/$TEST_NAME.sha256"
if [ "$R1" = "OK $TEST_NAME $TEST_HASH" ]; then
    log "PASS: put with matching SHA256 stored"
else
    fail "put test failed (reply: $R1)"
fi
if grep -q '^ERR size 0' <<< "$R2"; then
    log "PASS: empty upload refused"
else
    fail "empty upload not refused (reply: $R2)"
fi
if grep -q '^ERR command not allowed' <<< "$R3"; then
    log "PASS: other commands refused"
else
    fail "other command not refused (reply: $R3)"
fi
log "Test files removed. $DEST now holds: $(find "$DEST" -mindepth 1 | wc -l) files"

log "=== 6. sqlite3 for restore checks ==="
if command -v sqlite3 >/dev/null; then
    log "sqlite3 present"
elif DEBIAN_FRONTEND=noninteractive apt-get install -y -qq sqlite3 >>"$LOG_FILE" 2>&1; then
    log "sqlite3 installed"
else
    log "WARNING: sqlite3 not installed (apt failed). vw-restore-check-r320.sh needs it; install it later."
fi
log "DONE. Next: run vw-link-r320.sh on VM 206. Log: $LOG_FILE"

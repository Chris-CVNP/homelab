#!/bin/bash
# ==========================================================
# Script:  update-vw-restore-test-vm206-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 206 (Vaultwarden-01), run as root
# Purpose: Replace /usr/local/sbin/vw-restore-test.sh with the
#          version whose --keep mode serves the restored vault
#          over HTTPS (https://localhost:**** through the SSH
#          tunnel, certificate from the same trusted Caddy CA).
#          The web vault refuses plain http. Backs up the old
#          helper, checks syntax, restores it on failure.
# ==========================================================

HELPER="/usr/local/sbin/vw-restore-test.sh"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="/root/vw-restore-test.sh.bak-$STAMP"
NEW="/root/vw-restore-test.sh.new-$STAMP"
LOG_FILE="/root/update-vw-restore-test-$STAMP.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root"
    exit 1
fi
if [ "$(hostname | tr '[:upper:]' '[:lower:]')" != "vaultwarden-01" ]; then
    log "ERROR: this is $(hostname), not VM 206. Nothing changed."
    exit 1
fi
if [ ! -f "$HELPER" ]; then
    log "ERROR: $HELPER not found. Nothing changed."
    exit 1
fi
cat > "$NEW" <<'VWEOF_RT'
#!/bin/bash
# ==========================================================
# Script:  vw-restore-test.sh
# Author:  SteelByte
# Host:    VM 206 (Vaultwarden-01), run as root
# Purpose: Restore drill. Decrypts the newest bundle, checks
#          it against its MANIFEST, restores it the way the
#          Vaultwarden wiki says (no stale db.sqlite3-wal),
#          and starts a throwaway Vaultwarden with the restored
#          data (checked on 127.0.0.1:8099). With --keep it
#          also starts a throwaway Caddy on 127.0.0.1:****
#          using a copy of the live Caddy CA, so the web vault
#          gets the HTTPS it requires and the desktop trusts
#          the certificate. The live Vaultwarden is not touched.
# Usage:   vw-restore-test.sh          check, then remove it
#          vw-restore-test.sh --keep   leave it running for a
#                                      login test over an SSH tunnel
#                                      (https://localhost:****)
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
CADDY_NAME="vw-restore-caddy"
NET="vw-restore-net"
PORT="8099"
TLS_PORT="8443"
CADDY_IMAGE="caddy:2"
LIVE_CA="$APP_DIR/caddy-data/caddy/pki/authorities/local/root.crt"
MODE="${1:-check}"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

event() {
    jq -cn --arg e "$1" --arg m "$2" --arg b "${3:-}" --arg h "$(hostname)" \
        '{vw_backup: {event: $e, message: $m, bundle: $b, host: $h}}' >> "$EVENTS"
}

remove_test() {
    docker rm -f "$CADDY_NAME" "$CNAME" >/dev/null 2>&1
    docker network rm "$NET" >/dev/null 2>&1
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
if docker ps -a --format '{{.Names}}' | grep -qxE "$CNAME|$CADDY_NAME" || [ -e "$RDIR" ]; then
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
if [ "$MODE" = "--keep" ]; then
    DOMAIN_URL="https://localhost:$TLS_PORT"
else
    DOMAIN_URL="http://localhost:$PORT"
fi
docker network create "$NET" >>"$LOG_FILE" 2>&1 || fail "docker network create failed"
if docker run -d --name "$CNAME" --network "$NET" -p "127.0.0.1:$PORT:80" \
     -e DOMAIN="$DOMAIN_URL" -e SIGNUPS_ALLOWED=false -e INVITATIONS_ALLOWED=false \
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
    mkdir -p "$RDIR/caddy/conf"
    cp -a "$APP_DIR/caddy-data" "$RDIR/caddy-data" || fail "copy of the Caddy CA failed"
    cat > "$RDIR/caddy/conf/Caddyfile" <<CADDY
{
	auto_https disable_redirects
	skip_install_trust
	default_sni localhost
}

https://localhost:$TLS_PORT {
	tls internal
	reverse_proxy $CNAME:80 {
		header_up X-Real-IP {remote_host}
	}
}
CADDY
    if docker run -d --name "$CADDY_NAME" --network "$NET" -p "127.0.0.1:$TLS_PORT:$TLS_PORT" \
         -v "$RDIR/caddy/conf:/etc/caddy" -v "$RDIR/caddy-data:/data" "$CADDY_IMAGE" >>"$LOG_FILE" 2>&1; then
        log "Throwaway Caddy started on 127.0.0.1:$TLS_PORT (same CA as the live Caddy)"
    else
        fail "docker run of the throwaway Caddy failed"
    fi
    OK=0
    for i in $(seq 1 30); do
        if [ "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$LIVE_CA" \
                --resolve "localhost:$TLS_PORT:127.0.0.1" "https://localhost:$TLS_PORT/alive")" = "200" ]; then
            OK=1
            break
        fi
        sleep 2
    done
    if [ "$OK" -ne 1 ]; then
        docker logs --tail 20 "$CADDY_NAME" >>"$LOG_FILE" 2>&1
        fail "restored Vaultwarden did not answer over HTTPS on $TLS_PORT (Caddy log in $LOG_FILE)"
    fi
    log "PASS: HTTPS on localhost:$TLS_PORT works and its certificate chains to your trusted Caddy root"
    event restore_test_ok "Restore drill passed for $NAME (counts $COUNTS). Throwaway left running for a login test." "$NAME"
    log "KEPT RUNNING at https://localhost:$TLS_PORT (through the SSH tunnel). Remove it with: $0 --cleanup"
    exit 0
fi
remove_test
event restore_test_ok "Restore drill passed for $NAME (counts $COUNTS)." "$NAME"
log "DONE. Restore drill passed, throwaway removed. Log: $LOG_FILE"
exit 0
VWEOF_RT
if bash -n "$NEW" && grep -q 'TLS_PORT="8443"' "$NEW"; then
    log "New helper passed the syntax check"
else
    rm -f "$NEW"
    log "ERROR: new helper failed the syntax check. Nothing changed."
    exit 1
fi
cp -a "$HELPER" "$BACKUP" && log "Backup: $BACKUP"
if install -m 700 -o root -g root "$NEW" "$HELPER"; then
    rm -f "$NEW"
    log "Installed new $HELPER"
else
    cp -a "$BACKUP" "$HELPER"
    log "ERROR: install failed, old helper restored"
    exit 1
fi
log "DONE. Log: $LOG_FILE"

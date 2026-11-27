#!/bin/bash
# ==========================================================
# Script:  install-vaultwarden-vm206-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 206 (Vaultwarden-01), run as root
# Purpose: Install Vaultwarden [version] (image pinned) behind a
#          Caddy container serving HTTPS on 10.10.50.206 from
#          Caddy's local CA. Admin page off (no ADMIN_TOKEN).
#          Signups on only until the first account exists
#          (vw-signups-off.sh turns them off and tests it).
#          Vaultwarden log goes to a file that Wazuh reads
#          (failed logins, failed 2FA codes), rotated weekly.
#          Exports Caddy's root certificate (public) for the
#          desktop to trust. Prints no secrets.
# ==========================================================

EXPECTED_HOST="vaultwarden-01"
VM_IP="10.10.50.206"
TIMEZONE="America/Chicago"
VW_IMAGE="vaultwarden/server:[version]"
CADDY_IMAGE="caddy:2"
APP_DIR="/opt/vaultwarden"
DATA_DIR="$APP_DIR/vw-data"
VW_LOG="$DATA_DIR/vaultwarden.log"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
CERT_OUT="/home/****/vaultwarden-caddy-root.crt"
SIGNUPS_OFF="/usr/local/sbin/vw-signups-off.sh"
STAMP="$(date +%Y%m%d-%H%M%S)"
BK="/root/install-vaultwarden-backup-$STAMP"
LOG_FILE="/root/install-vaultwarden-vm206-$STAMP.log"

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
if [ -e "$APP_DIR" ]; then
    fail "$APP_DIR already exists. Nothing changed."
else
    log "$APP_DIR does not exist yet"
fi
if systemctl is-active --quiet wazuh-agent && command -v sqlite3 >/dev/null; then
    log "Base setup present (wazuh-agent active, sqlite3 installed)"
else
    fail "run base-setup-vm206-v1.sh first. Nothing changed."
fi
if [ "$(timedatectl show -p Timezone --value)" != "$TIMEZONE" ]; then
    if timedatectl set-timezone "$TIMEZONE" >>"$LOG_FILE" 2>&1; then
        log "Timezone set to $TIMEZONE"
    else
        fail "could not set timezone"
    fi
else
    log "Timezone already $TIMEZONE"
fi
mkdir -p "$BK"

log "=== 1. Docker (Docker's Debian repository) ==="
if install -m 0755 -d /etc/apt/keyrings && \
   curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc && \
   chmod a+r /etc/apt/keyrings/docker.asc; then
    log "Docker GPG key saved"
else
    fail "Docker GPG key"
fi
# shellcheck disable=SC1091  # /etc/os-release is read on VM 206 at run time
cat > /etc/apt/sources.list.d/docker.sources <<SRC
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: $(. /etc/os-release && echo "$VERSION_CODENAME")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
SRC
if apt-get update -qq >>"$LOG_FILE" 2>&1 && \
   DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker-ce docker-ce-cli containerd.io \
       docker-buildx-plugin docker-compose-plugin >>"$LOG_FILE" 2>&1; then
    log "Docker installed: $(docker --version)"
else
    fail "Docker install"
fi
if systemctl is-active --quiet docker; then
    log "docker service active"
else
    fail "docker service not active"
fi

log "=== 2. Vaultwarden files in $APP_DIR ==="
mkdir -p "$DATA_DIR" "$APP_DIR/caddy/conf" "$APP_DIR/caddy-data" "$APP_DIR/caddy-config"
chmod 700 "$APP_DIR" "$DATA_DIR"

cat > "$APP_DIR/.env" <<ENV
# Vaultwarden settings (VM 206). No ADMIN_TOKEN: admin page stays off.
DOMAIN=https://$VM_IP
SIGNUPS_ALLOWED=true
INVITATIONS_ALLOWED=false
PASSWORD_HINTS_ALLOWED=false
SHOW_PASSWORD_HINT=false
IP_HEADER=X-Real-IP
LOG_FILE=/data/vaultwarden.log
LOG_LEVEL=warn
EXTENDED_LOGGING=true
TZ=$TIMEZONE
ENV
chmod 600 "$APP_DIR/.env"

cat > "$APP_DIR/caddy/conf/Caddyfile" <<CADDY
{
	default_sni $VM_IP
}

$VM_IP {
	tls internal
	encode zstd gzip
	reverse_proxy vaultwarden:80 {
		header_up X-Real-IP {remote_host}
	}
}
CADDY

cat > "$APP_DIR/docker-compose.yml" <<YML
# Vaultwarden behind Caddy (local CA). Only Caddy publishes ports.
services:
  vaultwarden:
    image: $VW_IMAGE
    container_name: vaultwarden
    restart: unless-stopped
    env_file: .env
    volumes:
      - ./vw-data:/data
    networks:
      - vw
  caddy:
    image: $CADDY_IMAGE
    container_name: vaultwarden_caddy
    restart: unless-stopped
    ports:
      - 80:80
      - 443:443
      - 443:443/udp
    volumes:
      - ./caddy/conf:/etc/caddy
      - ./caddy-data:/data
      - ./caddy-config:/config
    networks:
      - vw
    depends_on:
      - vaultwarden

networks:
  vw:
    driver: bridge
YML

if (cd "$APP_DIR" && docker compose config -q >>"$LOG_FILE" 2>&1); then
    log "Compose file valid"
else
    fail "docker compose config check"
fi

log "=== 3. Start containers ==="
if (cd "$APP_DIR" && docker compose up -d >>"$LOG_FILE" 2>&1); then
    log "Containers started"
else
    fail "docker compose up"
fi
CODE="000"
for i in $(seq 1 60); do
    CODE=$(curl -sk -o /dev/null -w '%{http_code}' "https://$VM_IP/alive")
    if [ "$CODE" = "200" ]; then
        log "Vaultwarden answered /alive over HTTPS after about $((i * 5)) seconds"
        break
    fi
    sleep 5
done
(cd "$APP_DIR" && docker compose ps --format 'table {{.Name}}\t{{.Image}}\t{{.Status}}') | tee -a "$LOG_FILE"
if [ "$CODE" != "200" ]; then
    fail "Vaultwarden did not answer over HTTPS (last code $CODE). Containers left running for checking."
fi

log "=== 4. Checks ==="
if curl -sk "https://$VM_IP/admin" | grep -q "admin panel is disabled"; then
    log "PASS: admin page is disabled"
else
    fail "admin page did not report disabled"
fi
WEB=$(curl -sk -o /dev/null -w '%{http_code}' "https://$VM_IP/")
if [ "$WEB" = "200" ]; then
    log "PASS: web vault page HTTP 200"
else
    fail "web vault page returned HTTP $WEB"
fi
if [ -f "$VW_LOG" ]; then
    log "PASS: Vaultwarden log file exists ($VW_LOG)"
else
    fail "Vaultwarden log file not created"
fi
if [ -f "$DATA_DIR/db.sqlite3" ] && [ "$(sqlite3 -readonly "$DATA_DIR/db.sqlite3" 'PRAGMA journal_mode;')" = "wal" ]; then
    log "PASS: database created (WAL mode)"
else
    fail "database missing or not in WAL mode"
fi

log "=== 5. Log rotation and Wazuh log watch ==="
cat > /etc/logrotate.d/vaultwarden <<'ROT'
/opt/vaultwarden/vw-data/vaultwarden.log {
    weekly
    rotate 8
    compress
    delaycompress
    missingok
    notifempty
    postrotate
        docker kill -s HUP vaultwarden >/dev/null 2>&1 || true
    endscript
}
ROT
if logrotate -d /etc/logrotate.d/vaultwarden >>"$LOG_FILE" 2>&1; then
    log "logrotate config valid (Vaultwarden reopens its log on SIGHUP)"
else
    fail "logrotate config check"
fi
cp -a "$OSSEC_CONF" "$BK/ossec.conf"
cat >> "$OSSEC_CONF" <<'XML'

<!-- Added by install-vaultwarden-vm206-v1.sh: Vaultwarden log (failed logins, 2FA). -->
<ossec_config>
  <localfile>
    <log_format>syslog</log_format>
    <location>/opt/vaultwarden/vw-data/vaultwarden.log</location>
  </localfile>
</ossec_config>
XML
if /var/ossec/bin/wazuh-logcollector -t >>"$LOG_FILE" 2>&1 && systemctl restart wazuh-agent && \
   sleep 10 && systemctl is-active --quiet wazuh-agent; then
    log "Wazuh agent now reads the Vaultwarden log"
else
    cp -a "$BK/ossec.conf" "$OSSEC_CONF"
    systemctl restart wazuh-agent
    fail "agent config test or restart failed, ossec.conf restored"
fi

log "=== 6. Helper: $SIGNUPS_OFF ==="
cat > "$SIGNUPS_OFF" <<'HELPER'
#!/bin/bash
# ==========================================================
# Script:  vw-signups-off.sh
# Author:  SteelByte
# Purpose: Turn Vaultwarden signups off after the first
#          account exists, recreate the container, and prove
#          a new signup is refused. Prints no secrets.
# ==========================================================
APP_DIR="/opt/vaultwarden"
DB="$APP_DIR/vw-data/db.sqlite3"
URL="https://10.10.50.206"
LOG_FILE="/root/vw-signups-off-$(date +%Y%m%d-%H%M%S).log"
log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"; }
fail() { log "ERROR: $1"; log "FAILED. Log: $LOG_FILE"; exit 1; }

USERS=$(sqlite3 -readonly "$DB" 'SELECT count(*) FROM users;' 2>>"$LOG_FILE")
if [ -z "$USERS" ] || [ "$USERS" -lt 1 ]; then
    fail "no account exists yet. Create your account in the web vault first. Nothing changed."
elif [ "$USERS" -gt 1 ]; then
    fail "$USERS accounts exist (expected 1). Check before locking. Nothing changed."
else
    log "Accounts in database: $USERS"
fi
cp -a "$APP_DIR/.env" "/root/vw-env.bak-$(date +%Y%m%d-%H%M%S)"
sed -i 's/^SIGNUPS_ALLOWED=.*/SIGNUPS_ALLOWED=false/' "$APP_DIR/.env"
if (cd "$APP_DIR" && docker compose up -d >>"$LOG_FILE" 2>&1); then
    log "Container recreated with SIGNUPS_ALLOWED=false"
else
    fail "docker compose up"
fi
for _ in $(seq 1 30); do
    [ "$(curl -sk -o /dev/null -w '%{http_code}' "$URL/alive")" = "200" ] && break
    sleep 2
done
if docker exec vaultwarden printenv SIGNUPS_ALLOWED | grep -qx false; then
    log "PASS: container setting SIGNUPS_ALLOWED=false"
else
    fail "container setting not false"
fi
RESP=$(curl -sk -X POST -H 'Content-Type: application/json' \
       -d '{"email":"signup-test@example.invalid","name":"signup-test"}' \
       "$URL/identity/accounts/register/send-verification-email")
if grep -q "Registration not allowed" <<< "$RESP"; then
    log "PASS: test signup refused (Registration not allowed)"
else
    fail "test signup was not refused"
fi
log "DONE. Signups are off. Log: $LOG_FILE"
HELPER
chmod 700 "$SIGNUPS_OFF"
if bash -n "$SIGNUPS_OFF"; then
    log "Helper installed: $SIGNUPS_OFF"
else
    fail "helper syntax check"
fi

log "=== 7. Export Caddy root certificate ==="
if cp "$APP_DIR/caddy-data/caddy/pki/authorities/local/root.crt" "$CERT_OUT"; then
    chown ****:**** "$CERT_OUT" && chmod 644 "$CERT_OUT"
    log "Root certificate (public, safe to copy): $CERT_OUT"
    openssl x509 -in "$CERT_OUT" -noout -subject -enddate -fingerprint -sha256 | tee -a "$LOG_FILE"
    log "SHA1 thumbprint (Windows shows this one after import):"
    openssl x509 -in "$CERT_OUT" -noout -fingerprint -sha1 | tr -d ':' | tee -a "$LOG_FILE"
else
    fail "could not copy the Caddy root certificate"
fi

log "DONE. Next: trust the certificate on the desktop and create your account. Log: $LOG_FILE"

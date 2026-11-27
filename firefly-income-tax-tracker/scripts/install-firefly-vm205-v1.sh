#!/bin/bash
# ==========================================================
# Script:  install-firefly-vm205-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 205 (****-Accounting),
#          run as root
# Purpose: Install Firefly III with the official Docker files
#          (core, MariaDB, cron) behind a Caddy container that
#          serves HTTPS on 10.10.50.205 from Caddy's local CA.
#          Sets the VM and Firefly III to America/Chicago.
#          Generates APP_KEY, database password and cron token
#          on the VM and never prints them. Exports Caddy's
#          root certificate for the desktop to trust.
# ==========================================================

EXPECTED_HOST="****-accounting"
VM_IP="10.10.50.205"
TIMEZONE="America/Chicago"
APP_DIR="/opt/firefly-iii"
RAW_CORE="https://raw.githubusercontent.com/firefly-iii/firefly-iii/main/.env.example"
RAW_DB="https://raw.githubusercontent.com/firefly-iii/docker/main/database.env"
CERT_OUT="/home/****/firefly-caddy-root.crt"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG_FILE="/root/install-firefly-vm205-$STAMP.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    log "FAILED. Log: $LOG_FILE"
    exit 1
}

gen32() {
    tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32
}

log "=== Pre-checks ==="
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root (sudo -i first)"
    exit 1
fi
if [ "$(hostname | tr '[:upper:]' '[:lower:]')" != "$EXPECTED_HOST" ]; then
    fail "this is $(hostname), not VM 205. Nothing changed."
else
    log "Host OK: $(hostname)"
fi
if [ -e "$APP_DIR" ]; then
    fail "$APP_DIR already exists. Nothing changed."
else
    log "$APP_DIR does not exist yet"
fi

log "=== 1. Timezone ==="
if timedatectl set-timezone "$TIMEZONE" >>"$LOG_FILE" 2>&1; then
    log "VM timezone set: $(date '+%Z %z')"
else
    fail "could not set timezone"
fi

log "=== 2. Docker (Docker's Debian repository) ==="
if install -m 0755 -d /etc/apt/keyrings && \
   curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc && \
   chmod a+r /etc/apt/keyrings/docker.asc; then
    log "Docker GPG key saved"
else
    fail "Docker GPG key"
fi
# shellcheck disable=SC1091  # /etc/os-release is read on VM 205 at run time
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

log "=== 3. Firefly III files in $APP_DIR ==="
mkdir -p "$APP_DIR/caddy/conf" && chmod 700 "$APP_DIR"
if curl -fsSL -o "$APP_DIR/.env" "$RAW_CORE" && curl -fsSL -o "$APP_DIR/.db.env" "$RAW_DB"; then
    log "Downloaded official .env.example and database.env"
else
    fail "download of official env files"
fi
chmod 600 "$APP_DIR/.env" "$APP_DIR/.db.env"
for KEY in APP_KEY TZ TRUSTED_PROXIES DB_PASSWORD STATIC_CRON_TOKEN APP_URL; do
    if ! grep -q "^$KEY=" "$APP_DIR/.env"; then
        fail "$KEY not found in the official .env file (format changed)"
    fi
done
if ! grep -q '^MYSQL_PASSWORD=' "$APP_DIR/.db.env"; then
    fail "MYSQL_PASSWORD not found in the official database.env (format changed)"
fi

APP_KEY_VAL="$(gen32)"
DB_PASS_VAL="$(gen32)"
CRON_VAL="$(gen32)"
if [ "${#APP_KEY_VAL}" -ne 32 ] || [ "${#DB_PASS_VAL}" -ne 32 ] || [ "${#CRON_VAL}" -ne 32 ]; then
    fail "secret generation"
fi
sed -i -e "s|^APP_KEY=.*|APP_KEY=$APP_KEY_VAL|" \
       -e "s|^TZ=.*|TZ=$TIMEZONE|" \
       -e "s|^TRUSTED_PROXIES=.*|TRUSTED_PROXIES=**|" \
       -e "s|^DB_PASSWORD=.*|DB_PASSWORD=$DB_PASS_VAL|" \
       -e "s|^STATIC_CRON_TOKEN=.*|STATIC_CRON_TOKEN=$CRON_VAL|" \
       -e "s|^APP_URL=.*|APP_URL=https://$VM_IP|" "$APP_DIR/.env"
sed -i -e "s|^MYSQL_PASSWORD=.*|MYSQL_PASSWORD=$DB_PASS_VAL|" "$APP_DIR/.db.env"
unset APP_KEY_VAL DB_PASS_VAL CRON_VAL
if cat "$APP_DIR/.env" "$APP_DIR/.db.env" | grep -vE '^[[:space:]]*#' | \
     grep -qE 'SomeRandomStringOf32CharsExactly|secret_firefly_password|PLEASE_REPLACE_WITH_32_CHAR_CODE'; then
    fail "a placeholder value is still present"
else
    log "APP_KEY, DB password (both files), cron token set (not printed); TZ, TRUSTED_PROXIES, APP_URL set"
fi
grep -E '^(TZ|TRUSTED_PROXIES|APP_URL)=' "$APP_DIR/.env" | tee -a "$LOG_FILE"

cat > "$APP_DIR/caddy/conf/Caddyfile" <<CADDY
{
	default_sni $VM_IP
}

$VM_IP {
	tls internal
	reverse_proxy app:****
}
CADDY

cat > "$APP_DIR/docker-compose.yml" <<'YML'
# Based on the official firefly-iii/docker docker-compose.yml.
# Changes: app port removed (Caddy is the only entry point),
# caddy service added for HTTPS with Caddy's local CA.
services:
  app:
    image: fireflyiii/core:latest
    hostname: app
    container_name: firefly_iii_core
    restart: always
    stop_signal: SIGINT
    volumes:
      - firefly_iii_upload:/var/www/html/storage/upload
    env_file: .env
    networks:
      - firefly_iii
    depends_on:
      - db
  db:
    image: mariadb:lts
    hostname: db
    container_name: firefly_iii_db
    restart: always
    env_file: .db.env
    networks:
      - firefly_iii
    volumes:
      - firefly_iii_db:/var/lib/mysql
  cron:
    image: alpine
    restart: always
    container_name: firefly_iii_cron
    env_file: .env
    init: true
    command: ["sh", "-c", "apk add tzdata && \
      (ln -s /usr/share/zoneinfo/$$TZ /etc/localtime || true) && \
      echo \"0 3 * * * wget -qO- http://app:****/api/v1/cron/$$STATIC_CRON_TOKEN;echo\" \
      | crontab - && \
      exec crond -f -L /dev/stdout"]
    networks:
      - firefly_iii
    depends_on:
      - app
  caddy:
    image: caddy:2
    container_name: firefly_iii_caddy
    restart: always
    ports:
      - 80:80
      - 443:443
      - 443:443/udp
    volumes:
      - ./caddy/conf:/etc/caddy
      - caddy_data:/data
      - caddy_config:/config
    networks:
      - firefly_iii
    depends_on:
      - app

volumes:
  firefly_iii_upload:
  firefly_iii_db:
  caddy_data:
  caddy_config:

networks:
  firefly_iii:
    driver: bridge
YML

if (cd "$APP_DIR" && docker compose config -q >>"$LOG_FILE" 2>&1); then
    log "Compose file valid"
else
    fail "docker compose config check"
fi

log "=== 4. Start containers (first start pulls images and builds the database) ==="
if (cd "$APP_DIR" && docker compose up -d >>"$LOG_FILE" 2>&1); then
    log "Containers started"
else
    fail "docker compose up"
fi

log "Waiting for HTTPS on $VM_IP (up to 5 minutes)"
CODE="000"
for i in $(seq 1 60); do
    CODE=$(curl -sk -o /dev/null -w '%{http_code}' "https://$VM_IP/")
    if [ "$CODE" = "200" ] || [ "$CODE" = "302" ]; then
        log "Firefly III answered HTTP $CODE over HTTPS after about $((i * 5)) seconds"
        break
    fi
    sleep 5
done
(cd "$APP_DIR" && docker compose ps --format 'table {{.Name}}\t{{.State}}\t{{.Status}}') | tee -a "$LOG_FILE"
if [ "$CODE" != "200" ] && [ "$CODE" != "302" ]; then
    fail "Firefly III did not answer over HTTPS (last code $CODE). Containers left running for checking."
fi

log "=== 5. Export Caddy root certificate ==="
if (cd "$APP_DIR" && docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt "$CERT_OUT" >>"$LOG_FILE" 2>&1); then
    chown ****:**** "$CERT_OUT" && chmod 644 "$CERT_OUT"
    log "Root certificate (public, safe to copy): $CERT_OUT"
    openssl x509 -in "$CERT_OUT" -noout -subject -fingerprint -sha256 | tee -a "$LOG_FILE"
else
    fail "could not copy the Caddy root certificate"
fi

log "DONE. Log: $LOG_FILE"

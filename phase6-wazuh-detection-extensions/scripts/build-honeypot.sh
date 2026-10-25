#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   build-honeypot.sh
# Author:   SteelByte
# Date:     2026-10-05
# Purpose:  Phase 6 extension 6O, Proxmox host side. Build an OpenCanary
#           honeypot in a small unprivileged Debian 13 container and have
#           the host's Wazuh agent read its log.
#           The honeypot pretends to be a NAS with FTP, web, SSH, Telnet,
#           MySQL, Redis, VNC, and Remote Desktop services. Nothing real
#           runs on it. Anything that touches it raises a Wazuh alert.
# Usage:    Run as root on the Proxmox host:
#             bash build-honeypot.sh --check    show what would be done; change nothing
#             bash build-honeypot.sh            build it
# Notes:    The container's log directory is a folder on the host
#           (/mnt/bindmounts/opencanary) mounted into the container, so no
#           second Wazuh agent is needed. OpenCanary X.Y.Z is installed
#           from PyPI into a virtual environment, and one line of its SSH
#           module is patched: unpatched, it drops login attempts from
#           the tools attackers use most (found by testing).
#           If any step fails after the container is created, the
#           container made by this run is destroyed and the agent
#           configuration is restored. Never prints ossec.conf.
#

# ---------------- Variables ----------------
CT_IP="192.0.2.240"
CT_PREFIX="24"
CT_HOSTNAME="decoy-host"
CT_MEMORY="512"
CT_DISK_GB="4"
PREFERRED_ID="240"
REFERENCE_VM="202"
HOST_LOG_DIR="/mnt/bindmounts/opencanary"
HOST_LOG_FILE="$HOST_LOG_DIR/opencanary.log"
CONF_FILE="/var/ossec/etc/ossec.conf"
CONF_BACKUP="/root/ossec.conf.bak-$(date +%Y%m%d-%H%M%S)"
LOGCOLLECTOR="/var/ossec/bin/wazuh-logcollector"
LOG_FILE="/var/log/build-honeypot.log"
MARKER="build-honeypot.sh"
MODE="build"
CT_ID=""
CREATED=0
CONF_CHANGED=0
PROBLEMS=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

problem() {
    log "PROBLEM: $1"
    PROBLEMS=$((PROBLEMS + 1))
}

undo() {
    log "ERROR: $1"
    if [ "$CONF_CHANGED" -eq 1 ]; then
        if cp -p "$CONF_BACKUP" "$CONF_FILE"; then
            log "OK: restored $CONF_FILE from $CONF_BACKUP"
        else
            log "ERROR: could not restore. The backup is at $CONF_BACKUP"
        fi
        systemctl restart wazuh-agent
        rm -f /etc/logrotate.d/opencanary-honeypot
    fi
    if [ "$CREATED" -eq 1 ]; then
        pct stop "$CT_ID" > /dev/null 2>&1
        if pct destroy "$CT_ID" > /dev/null 2>&1; then
            log "OK: destroyed container $CT_ID, which this run created"
        else
            log "ERROR: could not destroy container $CT_ID. Remove it by hand: pct destroy $CT_ID"
        fi
    fi
    exit 1
}

# ---------------- Arguments ----------------
if [ "$1" = "--check" ]; then
    MODE="check"
elif [ -n "$1" ]; then
    echo "Usage: bash build-honeypot.sh [--check]"
    exit 1
fi

if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: honeypot build ($MODE mode)"

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if command -v pct > /dev/null && command -v pveam > /dev/null && command -v pvesm > /dev/null && command -v qm > /dev/null; then
    log "OK: Proxmox tools found ($(pveversion 2> /dev/null | cut -d/ -f1-2))"
else
    log "ERROR: this is not a Proxmox host (pct, pveam, pvesm, or qm is missing). Nothing was changed."
    exit 1
fi

if [ -f "$CONF_FILE" ] && [ -x "$LOGCOLLECTOR" ] && systemctl is-active --quiet wazuh-agent; then
    log "OK: the Wazuh agent is installed and running on this host"
else
    problem "the Wazuh agent is not installed or not running on this host"
fi

if grep -q "$MARKER" "$CONF_FILE" 2> /dev/null && pct list 2> /dev/null | awk '{print $NF}' | grep -qx "$CT_HOSTNAME"; then
    log "OK: the honeypot is already built. Nothing to do."
    exit 0
fi

if grep -q "$MARKER" "$CONF_FILE" 2> /dev/null || pct list 2> /dev/null | awk '{print $NF}' | grep -qx "$CT_HOSTNAME"; then
    problem "part of the honeypot already exists (a container named $CT_HOSTNAME or the agent setting). Remove it first."
fi

NET_LINE="$(qm config "$REFERENCE_VM" 2> /dev/null | grep -m1 '^net0:')"
BRIDGE="$(echo "$NET_LINE" | grep -o 'bridge=[^,]*' | cut -d= -f2)"
VLAN_TAG="$(echo "$NET_LINE" | grep -o 'tag=[0-9]*' | cut -d= -f2)"
GATEWAY="$(ip -4 route show default | awk '{print $3; exit}')"
if [ -n "$BRIDGE" ] && [ -n "$GATEWAY" ]; then
    log "OK: network copied from VM $REFERENCE_VM: bridge $BRIDGE, VLAN tag ${VLAN_TAG:-none}, gateway $GATEWAY"
else
    problem "could not read the bridge from VM $REFERENCE_VM or the host's default gateway"
fi

if [ "${GATEWAY%.*}" = "${CT_IP%.*}" ]; then
    log "OK: the gateway $GATEWAY is in the same network as $CT_IP"
else
    problem "the gateway ${GATEWAY:-none} is not in the same network as $CT_IP"
fi

ping -c 2 -W 1 "$CT_IP" > /dev/null 2>&1
if ip -4 neigh show "$CT_IP" 2> /dev/null | grep -q 'lladdr'; then
    problem "the address $CT_IP is already used by another device. Pick another address (CT_IP at the top of this script)."
else
    log "OK: the address $CT_IP is not in use"
fi

if pct status "$PREFERRED_ID" > /dev/null 2>&1 || qm status "$PREFERRED_ID" > /dev/null 2>&1; then
    CT_ID="$(pvesh get /cluster/nextid 2> /dev/null)"
else
    CT_ID="$PREFERRED_ID"
fi
if [[ "$CT_ID" =~ ^[0-9]+$ ]]; then
    log "OK: container ID will be $CT_ID"
else
    problem "could not find a free container ID"
fi

TEMPLATE_STORE="$(pvesm status --content vztmpl 2> /dev/null | awk 'NR > 1 && $3 == "active" {print $1; exit}')"
ROOT_STORE="$(pvesm status --content rootdir 2> /dev/null | awk 'NR > 1 && $3 == "active" {print $1; exit}')"
if [ -n "$TEMPLATE_STORE" ] && [ -n "$ROOT_STORE" ]; then
    log "OK: storage: templates on '$TEMPLATE_STORE', container disk on '$ROOT_STORE'"
else
    problem "no active storage found for templates (found '${TEMPLATE_STORE:-none}') or container disks (found '${ROOT_STORE:-none}')"
fi

ARCH="$(dpkg --print-architecture)"
TEMPLATE="$(pveam list "$TEMPLATE_STORE" 2> /dev/null | awk -v a="_${ARCH}.tar" '/debian-13-standard/ && index($1, a) {print $1}' | sort -V | tail -n 1)"
if [ -n "$TEMPLATE" ]; then
    log "OK: Debian 13 template already downloaded: $TEMPLATE"
else
    # Refreshes Proxmox's list of downloadable templates. This is the only
    # thing check mode touches; it downloads a list, not a template.
    pveam update >> "$LOG_FILE" 2>&1
    TEMPLATE_NAME="$(pveam available --section system 2> /dev/null | awk -v a="_${ARCH}.tar" '/debian-13-standard/ && index($2, a) {print $2}' | sort -V | tail -n 1)"
    if [ -n "$TEMPLATE_NAME" ]; then
        log "OK: Debian 13 template available to download: $TEMPLATE_NAME"
    else
        problem "no debian-13-standard template is offered by pveam"
    fi
fi

if curl -fsS --max-time 20 -o /dev/null https://pypi.org/simple/opencanary/; then
    log "OK: pypi.org is reachable from this network"
else
    problem "pypi.org is not reachable from this host, so the container could not install OpenCanary"
fi

if [ "$PROBLEMS" -gt 0 ]; then
    log "ERROR: $PROBLEMS problem(s) found. Nothing was changed."
    exit 1
fi

if [ "$MODE" = "check" ]; then
    log "CHECK DONE: no problems found. Nothing was built or changed. Run again without --check to build."
    exit 0
fi

# ---------------- Template ----------------
if [ -z "$TEMPLATE" ]; then
    if pveam download "$TEMPLATE_STORE" "$TEMPLATE_NAME" >> "$LOG_FILE" 2>&1; then
        TEMPLATE="$TEMPLATE_STORE:vztmpl/$TEMPLATE_NAME"
        log "OK: template downloaded: $TEMPLATE"
    else
        log "ERROR: template download failed. Nothing else was changed."
        exit 1
    fi
fi

# ---------------- Host log folder (container root is host uid 100000) ----------------
mkdir -p "$HOST_LOG_DIR"
if chown 100000:100000 "$HOST_LOG_DIR" && chmod 755 "$HOST_LOG_DIR"; then
    log "OK: host log folder $HOST_LOG_DIR ready"
else
    log "ERROR: could not prepare $HOST_LOG_DIR. Nothing else was changed."
    exit 1
fi

# ---------------- Create the container ----------------
NET="name=eth0,bridge=$BRIDGE,ip=$CT_IP/$CT_PREFIX,gw=$GATEWAY"
if [ -n "$VLAN_TAG" ]; then
    NET="$NET,tag=$VLAN_TAG"
fi
if pct create "$CT_ID" "$TEMPLATE" --hostname "$CT_HOSTNAME" --memory "$CT_MEMORY" --swap 256 --cores 1 \
    --rootfs "$ROOT_STORE:$CT_DISK_GB" --net0 "$NET" --nameserver "$GATEWAY" \
    --unprivileged 1 --features nesting=1 --onboot 1 \
    --description "OpenCanary honeypot (Phase 6 extension 6O). Nothing real runs here. Manage with: pct enter $CT_ID" >> "$LOG_FILE" 2>&1; then
    CREATED=1
    trap 'undo "interrupted before the build finished"' INT TERM
    log "OK: container $CT_ID created"
else
    log "ERROR: pct create failed. The reason is in $LOG_FILE. Nothing else was changed."
    exit 1
fi

rm -f "$HOST_LOG_FILE"
if pct set "$CT_ID" -mp0 "$HOST_LOG_DIR,mp=/var/log/opencanary" >> "$LOG_FILE" 2>&1 && pct start "$CT_ID" >> "$LOG_FILE" 2>&1; then
    log "OK: log folder mounted and container started"
else
    undo "could not mount the log folder or start the container. The reason is in $LOG_FILE"
fi

ONLINE=0
for TRY in 1 2 3 4 5 6 7 8 9 10 11 12; do
    if pct exec "$CT_ID" -- sh -c 'getent hosts pypi.org > /dev/null 2>&1'; then
        ONLINE=1
        break
    fi
    sleep 5
done
if [ "$ONLINE" -eq 1 ]; then
    log "OK: the container has network and DNS"
else
    undo "the container has no working network or DNS after a minute"
fi

# ---------------- Set up OpenCanary inside the container ----------------
SETUP="$(mktemp)"
cat > "$SETUP" << 'EOF_SETUP'
#!/bin/bash
#
# Script:   setup-opencanary.sh
# Author:   SteelByte
# Date:     2026-10-05
# Purpose:  Install and configure OpenCanary inside the honeypot
#           container. Pushed and run by build-honeypot.sh.
#

# ---------------- Variables ----------------
VENV="/opt/opencanary/venv"
VERSION="X.Y.Z"
CONF_DIR="/etc/opencanaryd"
LOG_DIR="/var/log/opencanary"

# ---------------- Functions ----------------
say() {
    echo "setup: $1"
}

# ---------------- Main ----------------
export DEBIAN_FRONTEND=noninteractive
if apt-get update -qq > /dev/null 2>&1 && apt-get install -y -qq python3 python3-venv ca-certificates > /dev/null 2>&1; then
    say "OK python installed"
else
    say "ERROR apt-get failed"
    exit 1
fi

mkdir -p /opt/opencanary "$CONF_DIR" "$LOG_DIR"
if python3 -m venv "$VENV" && "$VENV/bin/pip" install --quiet "opencanary==$VERSION" > /dev/null 2>&1; then
    say "OK OpenCanary $VERSION installed"
else
    say "ERROR pip install failed"
    exit 1
fi

# Patch: do not send a second key exchange message while one is already in
# progress. Unpatched, logins from paramiko and libssh clients are dropped
# before the user name and password are logged.
SSH_PY="$(find "$VENV/lib" -path '*opencanary/modules/ssh.py' | head -n 1)"
if SSH_PY="$SSH_PY" "$VENV/bin/python3" - << 'EOF_PATCH'
import os, sys
path = os.environ["SSH_PY"]
text = open(path).read()
old = "        ):\n            self.sendKexInit()\n            self.hadVersion = True\n"
new = ("        ):\n            if self._keyExchangeState == self._KEY_EXCHANGE_NONE:\n"
       "                self.sendKexInit()\n            self.hadVersion = True\n")
if new in text:
    sys.exit(0)
if text.count(old) != 1:
    sys.exit(1)
open(path, "w").write(text.replace(old, new))
EOF_PATCH
then
    say "OK SSH module patched"
else
    say "ERROR the SSH module did not look as expected, patch not applied"
    exit 1
fi

cat > "$CONF_DIR/opencanary.conf" << 'EOF_CONF'
{
    "device.node_id": "opencanary-1",
    "ip.ignorelist": [],
    "logtype.ignorelist": [],
    "ftp.enabled": true,
    "ftp.port": 21,
    "ftp.banner": "FTP server ready",
    "http.enabled": true,
    "http.port": 80,
    "http.banner": "Apache/2.2.22 (Ubuntu)",
    "http.skin": "nasLogin",
    "http.log_redirect_request": true,
    "http.log_unimplemented_method_requests": true,
    "ssh.enabled": true,
    "ssh.port": 22,
    "ssh.version": "SSH-2.0-OpenSSH_5.1p1 Debian-4",
    "telnet.enabled": true,
    "telnet.port": 23,
    "telnet.banner": "",
    "telnet.log_tcp_connection": true,
    "mysql.enabled": true,
    "mysql.port": 3306,
    "mysql.banner": "5.5.43-0ubuntu0.14.04.1",
    "mysql.log_connection_made": true,
    "redis.enabled": true,
    "redis.port": 6379,
    "vnc.enabled": true,
    "vnc.port": 5900,
    "rdp.enabled": true,
    "rdp.port": 3389,
    "portscan.enabled": false,
    "logger": {
        "class": "PyLogger",
        "kwargs": {
            "formatters": { "plain": { "format": "%(message)s" } },
            "handlers": {
                "file": {
                    "class": "logging.handlers.WatchedFileHandler",
                    "filename": "/var/log/opencanary/opencanary.log"
                }
            }
        }
    }
}
EOF_CONF
if "$VENV/bin/python3" -c "import json; json.load(open('$CONF_DIR/opencanary.conf'))"; then
    say "OK configuration written"
else
    say "ERROR configuration is not valid JSON"
    exit 1
fi

# OpenCanary keeps its fake SSH host keys in /var/tmp; Debian 13 deletes
# old files there after 30 days, which would change the key.
cat > /etc/tmpfiles.d/opencanary.conf << 'EOF_TMP'
x /var/tmp/id_rsa
x /var/tmp/id_rsa.pub
x /var/tmp/id_dsa
x /var/tmp/id_dsa.pub
EOF_TMP

cat > /etc/systemd/system/opencanary.service << 'EOF_UNIT'
[Unit]
Description=OpenCanary honeypot
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/opt/opencanary/venv/bin/twistd -ny /opt/opencanary/venv/bin/opencanary.tac --pidfile=
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF_UNIT

# The real SSH server must not hold port 22; the container is managed with "pct enter".
systemctl disable --now ssh.service ssh.socket > /dev/null 2>&1
systemctl mask ssh.service ssh.socket > /dev/null 2>&1
systemctl daemon-reload
if systemctl enable --now opencanary.service > /dev/null 2>&1; then
    say "OK service enabled"
else
    say "ERROR could not start the service"
    exit 1
fi

LISTENING=0
for TRY in 1 2 3 4 5 6; do
    sleep 5
    LISTENING="$(ss -ltnH 2> /dev/null | awk '{print $4}' | grep -oE ':(21|22|23|80|3306|3389|5900|6379)$' | sort -u | wc -l)"
    if [ "$LISTENING" -ge 8 ]; then
        break
    fi
done
if ss -ltnpH 2> /dev/null | awk '$4 ~ /:22$/' | grep -qE 'sshd|systemd'; then
    say "ERROR the real SSH server still holds port 22"
    exit 1
fi
if [ "$LISTENING" -ge 8 ]; then
    say "OK all 8 fake services are listening"
else
    say "ERROR only $LISTENING of 8 fake services are listening"
    exit 1
fi
exit 0
EOF_SETUP

log "Installing OpenCanary inside the container. This takes a few minutes."
if pct push "$CT_ID" "$SETUP" /root/setup-opencanary.sh >> "$LOG_FILE" 2>&1 && pct exec "$CT_ID" -- bash /root/setup-opencanary.sh 2>&1 | tee -a "$LOG_FILE" | grep -q "OK all 8 fake services are listening"; then
    rm -f "$SETUP"
    log "OK: OpenCanary is installed and all 8 fake services are listening"
else
    rm -f "$SETUP"
    undo "OpenCanary setup inside the container failed. The setup lines are in $LOG_FILE"
fi

if [ -s "$HOST_LOG_FILE" ] && grep -q "Canary running" "$HOST_LOG_FILE"; then
    log "OK: the honeypot log is arriving on the host at $HOST_LOG_FILE"
else
    undo "the honeypot log did not appear on the host at $HOST_LOG_FILE"
fi

# ---------------- Have the host's Wazuh agent read the log ----------------
if cp -p "$CONF_FILE" "$CONF_BACKUP"; then
    log "OK: backed up the agent configuration to $CONF_BACKUP"
else
    undo "could not back up $CONF_FILE"
fi

CONF_CHANGED=1
if cat >> "$CONF_FILE" << 'EOF_CONF'

<!-- Added 2026-10-05 by build-honeypot.sh (Phase 6 extension 6O).
     Log of the OpenCanary honeypot container, one JSON event per line. -->
<ossec_config>
  <localfile>
    <log_format>json</log_format>
    <location>/mnt/bindmounts/opencanary/opencanary.log</location>
  </localfile>
</ossec_config>
EOF_CONF
then
    log "OK: honeypot log added to the agent configuration"
else
    undo "could not write to $CONF_FILE"
fi

cat > /etc/logrotate.d/opencanary-honeypot << 'EOF_ROTATE'
/mnt/bindmounts/opencanary/opencanary.log {
    weekly
    rotate 8
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
EOF_ROTATE

if "$LOGCOLLECTOR" -t > /dev/null 2>&1; then
    log "OK: wazuh-logcollector -t accepted the change"
else
    undo "wazuh-logcollector -t rejected the change"
fi

systemctl restart wazuh-agent
sleep 5
if systemctl is-active --quiet wazuh-agent; then
    log "OK: wazuh-agent restarted and is active"
else
    undo "wazuh-agent did not come back up"
fi

log "DONE: honeypot container $CT_ID ($CT_HOSTNAME) is live at $CT_IP. Manage it with: pct enter $CT_ID"
exit 0

#!/bin/bash
# ==========================================================
# Script:  base-setup-vm206-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 206 (Vaultwarden-01),
#          run as root
# Purpose: Base setup before Vaultwarden: QEMU guest agent,
#          auditd, net-tools, Wazuh agent pinned to the manager
#          version and held (same method as VM 203), agent
#          monitoring for SSH keys, sudoers, cron, systemd and
#          the audit log, security-only automatic updates (same
#          method as VM 203), and an SSH key-only drop-in.
#          Prints no secrets.
# ==========================================================

EXPECTED_HOST="vaultwarden-01"
MANAGER="10.10.50.202"
AGENT_NAME="Vaultwarden-01"
AGENT_VER="[version]-1"
CONF="/var/ossec/etc/ossec.conf"
UU_FILE="/etc/apt/apt.conf.d/52vm206-security-only"
AUTO_FILE="/etc/apt/apt.conf.d/20auto-upgrades"
SSH_DROPIN="/etc/ssh/sshd_config.d/10-key-only.conf"
STAMP="$(date +%Y%m%d-%H%M%S)"
BK="/root/base-setup-backup-$STAMP"
LOG_FILE="/root/base-setup-vm206-$STAMP.log"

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
if dpkg -s wazuh-agent >/dev/null 2>&1; then
    fail "wazuh-agent already installed. Nothing changed."
else
    log "wazuh-agent not installed yet"
fi
mkdir -p "$BK"

log "Waiting for cloud-init first boot (package upgrade) to finish"
cloud-init status --wait >>"$LOG_FILE" 2>&1
CI_RC=$?
if [ "$CI_RC" -eq 0 ]; then
    log "cloud-init finished"
elif [ "$CI_RC" -eq 2 ]; then
    log "WARNING: cloud-init finished with recoverable errors (see cloud-init status --long); continuing"
else
    fail "cloud-init reported an error (exit $CI_RC). Nothing changed."
fi

log "=== 1. Packages ==="
if apt-get update -qq >>"$LOG_FILE" 2>&1 && \
   DEBIAN_FRONTEND=noninteractive apt-get install -y -qq qemu-guest-agent auditd net-tools sqlite3 jq logrotate \
       unattended-upgrades gnupg curl ca-certificates >>"$LOG_FILE" 2>&1; then
    log "qemu-guest-agent, auditd, net-tools, sqlite3, jq, logrotate, unattended-upgrades installed"
else
    fail "package install"
fi
if systemctl enable --now qemu-guest-agent >>"$LOG_FILE" 2>&1; then
    log "qemu-guest-agent running"
else
    log "WARNING: qemu-guest-agent did not start (VM may need a reboot to see the agent device)"
fi

log "=== 2. Wazuh agent $AGENT_VER ==="
if curl -s https://packages.wazuh.com/key/GPG-KEY-WAZUH | \
   gpg --no-default-keyring --keyring gnupg-ring:/usr/share/keyrings/wazuh.gpg --import >>"$LOG_FILE" 2>&1 && \
   chmod 644 /usr/share/keyrings/wazuh.gpg; then
    log "Wazuh GPG key imported"
else
    fail "Wazuh GPG key"
fi
echo "deb [signed-by=/usr/share/keyrings/wazuh.gpg] https://packages.wazuh.com/4.x/apt/ stable main" > /etc/apt/sources.list.d/wazuh.list
if apt-get update -qq >>"$LOG_FILE" 2>&1 && \
   WAZUH_MANAGER="$MANAGER" WAZUH_AGENT_NAME="$AGENT_NAME" \
   DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "wazuh-agent=$AGENT_VER" >>"$LOG_FILE" 2>&1; then
    log "wazuh-agent $AGENT_VER installed"
else
    fail "wazuh-agent install"
fi
apt-mark hold wazuh-agent >>"$LOG_FILE" 2>&1 && log "wazuh-agent held"
sed -i 's/^deb/#deb/' /etc/apt/sources.list.d/wazuh.list && log "Wazuh repo disabled (same as VM 203)"
cp -a "$CONF" "$BK/ossec.conf.installed"

cat >> "$CONF" <<'XML'

<!-- Added by base-setup-vm206-v1.sh: host monitoring for VM 206. -->
<ossec_config>
  <syscheck>
    <directories realtime="yes">/root/.ssh,/home/*/.ssh</directories>
    <directories realtime="yes">/etc/ssh,/etc/sudoers,/etc/sudoers.d</directories>
    <directories realtime="yes">/etc/cron.d,/etc/cron.daily,/etc/cron.hourly,/var/spool/cron,/etc/systemd/system</directories>
  </syscheck>
  <localfile>
    <log_format>audit</log_format>
    <location>/var/log/audit/audit.log</location>
  </localfile>
  <localfile>
    <log_format>command</log_format>
    <command>awk -v n="$(nproc)" '{ printf "%d\n", $3 * 100 / n }' /proc/loadavg</command>
    <alias>cpu-load15</alias>
    <frequency>300</frequency>
  </localfile>
</ossec_config>
XML
if /var/ossec/bin/wazuh-agentd -t >>"$LOG_FILE" 2>&1 && \
   /var/ossec/bin/wazuh-logcollector -t >>"$LOG_FILE" 2>&1 && \
   /var/ossec/bin/wazuh-syscheckd -t >>"$LOG_FILE" 2>&1; then
    log "Agent configuration test passed"
else
    cp -a "$BK/ossec.conf.installed" "$CONF"
    fail "agent configuration test failed, ossec.conf restored"
fi
systemctl daemon-reload
if systemctl enable --now wazuh-agent >>"$LOG_FILE" 2>&1 && systemctl restart wazuh-agent && sleep 20 && \
   systemctl is-active --quiet wazuh-agent; then
    log "wazuh-agent active"
else
    fail "wazuh-agent not active"
fi
if grep -qi 'connected to the server' /var/ossec/logs/ossec.log; then
    log "Agent connected to the manager"
else
    grep -iE 'error|enroll' /var/ossec/logs/ossec.log | tail -n 5 | tee -a "$LOG_FILE"
    fail "agent did not report a connection to the manager"
fi

log "=== 3. Security-only automatic updates ==="
# shellcheck disable=SC2016  # ${distro_codename} must stay literal for apt
printf '#clear Unattended-Upgrade::Origins-Pattern;\nUnattended-Upgrade::Origins-Pattern {\n        "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";\n};\nUnattended-Upgrade::Automatic-Reboot "false";\n' > "$UU_FILE"
[ -f "$AUTO_FILE" ] && cp -a "$AUTO_FILE" "$BK/"
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "$AUTO_FILE"
log "Effective origins:"
apt-config dump | grep -A2 'Unattended-Upgrade::Origins-Pattern' | tee -a "$LOG_FILE"
log "Security repo labels:"
apt-cache policy | grep -A1 'security.debian.org' | head -4 | tee -a "$LOG_FILE"
log "Dry run:"
unattended-upgrade --dry-run --debug 2>&1 | grep -E 'Allowed origins|Packages that will be upgraded|No packages found' | tee -a "$LOG_FILE"

log "=== 4. SSH key-only drop-in ==="
[ -f "$SSH_DROPIN" ] && cp -a "$SSH_DROPIN" "$BK/"
printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' > "$SSH_DROPIN"
if sshd -t >>"$LOG_FILE" 2>&1 && systemctl reload ssh >>"$LOG_FILE" 2>&1; then
    log "sshd config valid and reloaded (open sessions stay connected)"
else
    rm -f "$SSH_DROPIN"
    [ -f "$BK/10-key-only.conf" ] && cp -a "$BK/10-key-only.conf" "$SSH_DROPIN"
    fail "sshd config test or reload failed, drop-in removed"
fi
log "Effective SSH settings:"
sshd -T | grep -E '^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin|pubkeyauthentication) ' | tee -a "$LOG_FILE"

log "DONE. Backups: $BK  Log: $LOG_FILE"

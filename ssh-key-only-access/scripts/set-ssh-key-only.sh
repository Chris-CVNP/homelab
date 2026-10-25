#!/bin/bash
# ==============================================================================
# Script:   set-ssh-key-only.sh
# Author:   SteelByte
# Date:     2026-10-08
# Runs on:  Any Debian, Ubuntu, or Proxmox host, as root
# Usage:    bash set-ssh-key-only.sh <login-user>
#           <login-user> is the account that logs in over SSH (root or a user).
# Purpose:  Turn off SSH password login so only key login is accepted.
#           Adds one drop-in file. Does not change PermitRootLogin or the
#           main sshd_config.
# Safety:   1. Refuses to run unless key login is enabled and <login-user>
#              has at least one authorized key.
#           2. Tests the configuration with sshd -t before reloading.
#           3. Arms an automatic revert. If a NEW key login does not create
#              the confirm file within 3 minutes, the drop-in is removed and
#              SSH is reloaded, which puts password login back.
#           4. Existing SSH sessions are not disconnected by a reload.
# ==============================================================================

# ---- Variables ----
LOGIN_USER="${1:-}"
DROPIN="/etc/ssh/sshd_config.d/10-key-only.conf"
MAIN_CONF="/etc/ssh/sshd_config"
CONFIRM="/tmp/ssh-keyonly-confirmed"
REVERT_UNIT="ssh-keyonly-revert"
REVERT_SECONDS=180
LOG="/var/log/set-ssh-key-only.log"

# su without a login shell can leave /usr/sbin out of PATH, and sshd lives there.
PATH="/usr/sbin:/usr/bin:/sbin:/bin:${PATH}"
export PATH

# ---- Functions ----
log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

reload_ssh() { systemctl reload ssh 2>/dev/null || systemctl restart ssh; }

effective() { sshd -T 2>/dev/null | awk -v k="$1" '$1 == k {print $2}'; }

undo() {
  log "Removing ${DROPIN} and reloading SSH"
  rm -f "$DROPIN"
  reload_ssh
}

# ---- Pre-checks ----
if [ "$(id -u)" -ne 0 ]; then
  echo "ERROR: run this script as root" >&2
  exit 1
fi

if [ -z "$LOGIN_USER" ] || ! id "$LOGIN_USER" >/dev/null 2>&1; then
  log "ERROR: give the SSH login user as the first argument; nothing changed"
  exit 1
fi

# sshd -t and sshd -T need this directory; it can be missing when SSH is socket-activated.
mkdir -p /run/sshd

KEYS_FILE="$(getent passwd "$LOGIN_USER" | cut -d: -f6)/.ssh/authorized_keys"
if [ "$(grep -cE '^(ssh-|ecdsa-|sk-)' "$KEYS_FILE" 2>/dev/null)" -ge 1 ]; then
  log "OK: ${LOGIN_USER} has $(grep -cE '^(ssh-|ecdsa-|sk-)' "$KEYS_FILE") authorized key(s)"
else
  log "ERROR: no authorized keys found for ${LOGIN_USER}; nothing changed"
  exit 1
fi

if [ "$(effective pubkeyauthentication)" != "yes" ]; then
  log "ERROR: key login is not enabled on this host; nothing changed"
  exit 1
fi

if ! grep -qiE '^\s*Include\s+.*sshd_config\.d' "$MAIN_CONF"; then
  log "ERROR: ${MAIN_CONF} does not include sshd_config.d; nothing changed"
  exit 1
fi

if [ "$(effective passwordauthentication)" = "no" ] && [ "$(effective kbdinteractiveauthentication)" = "no" ]; then
  log "OK: password login is already off on this host; nothing to do"
  exit 0
fi

log "Before: passwordauthentication=$(effective passwordauthentication) kbdinteractiveauthentication=$(effective kbdinteractiveauthentication)"

# ---- Write the drop-in ----
rm -f "$CONFIRM"
if printf '%s\n' '# Added by set-ssh-key-only.sh: key login only' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' > "$DROPIN"; then
  chmod 644 "$DROPIN"
  log "Wrote ${DROPIN}"
else
  log "ERROR: could not write ${DROPIN}; nothing changed"
  exit 1
fi

# ---- Test the configuration ----
if sshd -t 2>>"$LOG"; then
  log "Configuration test passed"
else
  log "ERROR: configuration test failed"
  rm -f "$DROPIN"
  exit 1
fi

# ---- Arm the automatic revert ----
systemctl stop "${REVERT_UNIT}.timer" 2>/dev/null
systemctl reset-failed "${REVERT_UNIT}.service" 2>/dev/null
if systemd-run --quiet --unit="$REVERT_UNIT" --on-active="$REVERT_SECONDS" /bin/sh -c "[ -e $CONFIRM ] || { rm -f $DROPIN; systemctl reload ssh || systemctl restart ssh; logger -t ssh-keyonly 'REVERTED: key login was not confirmed, password login is back on'; }"; then
  log "Automatic revert armed for ${REVERT_SECONDS} seconds"
else
  log "ERROR: could not arm the automatic revert; nothing changed"
  rm -f "$DROPIN"
  exit 1
fi

# ---- Apply ----
if reload_ssh; then
  log "SSH reloaded"
else
  log "ERROR: SSH reload failed"
  undo
  exit 1
fi

# ---- Confirm it took effect ----
if [ "$(effective passwordauthentication)" = "no" ] && [ "$(effective kbdinteractiveauthentication)" = "no" ]; then
  log "After: passwordauthentication=no kbdinteractiveauthentication=no"
  log "Done. Waiting for a new key login to create ${CONFIRM} within ${REVERT_SECONDS} seconds."
  exit 0
else
  log "ERROR: the setting did not take effect. Files that set it:"
  grep -liE '^\s*(PasswordAuthentication|KbdInteractiveAuthentication)' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | tee -a "$LOG"
  undo
  exit 1
fi

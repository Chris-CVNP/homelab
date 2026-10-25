#!/bin/bash
#
# Script:      fix-af-wazuh-conf-group.sh
# Author:      SteelByte
# Date:        2026-10-09
# Runs on:     VM 202 (Wazuh manager) only, as root (sudo bash)
# Purpose:     Who-data made Wazuh create /etc/audit/plugins.d/af_wazuh.conf
#              with group wazuh and mode 644, which fails the security check
#              "Ensure audit configuration files group owner is configured".
#              Sets it to root:root 640, the same as the other files in that
#              folder, then restarts auditd and wazuh-manager to prove who-data
#              still starts and Wazuh does not put the old group back.
# Safety:      Puts the original owner, group, and mode back if who-data does
#              not start afterward.
#

# ---------------- Variables ----------------
PLUGIN_FILE="/etc/audit/plugins.d/af_wazuh.conf"
WANT_OWNER="root:root"
WANT_MODE="640"
LOG_FILE="/var/log/fix-af-wazuh-conf-group.log"
POLL_TRIES=60
POLL_SLEEP=10

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

state() {
    stat -c '%U:%G %a' "$PLUGIN_FILE"
}

revert() {
    if chown "$OLD_OWNER" "$PLUGIN_FILE" && chmod "$OLD_MODE" "$PLUGIN_FILE"; then
        log "OK: put back $OLD_OWNER $OLD_MODE on $PLUGIN_FILE"
    else
        log "ERROR: could not put back $OLD_OWNER $OLD_MODE on $PLUGIN_FILE"
    fi
    service auditd restart
    systemctl restart wazuh-manager
    log "OK: auditd and wazuh-manager restarted on the original settings"
}

wait_for_whodata() {
    local try=0
    while [ "$try" -lt "$POLL_TRIES" ]; do
        if auditctl -l | grep '/var/ossec/etc' | grep -q 'wazuh_fim'; then
            return 0
        else
            try=$((try + 1))
            sleep "$POLL_SLEEP"
        fi
    done
    return 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this with sudo."
    exit 1
else
    log "START: fix-af-wazuh-conf-group.sh"
fi

if [ -f "$PLUGIN_FILE" ] && [ ! -L "$PLUGIN_FILE" ]; then
    OLD_OWNER="$(stat -c '%U:%G' "$PLUGIN_FILE")"
    OLD_MODE="$(stat -c '%a' "$PLUGIN_FILE")"
    log "OK: $PLUGIN_FILE is currently $OLD_OWNER $OLD_MODE"
else
    log "ERROR: $PLUGIN_FILE is missing or is not a regular file. Nothing was changed."
    exit 1
fi

if [ "$(state)" = "$WANT_OWNER $WANT_MODE" ]; then
    log "OK: already $WANT_OWNER $WANT_MODE. Nothing to do."
    exit 0
else
    log "OK: change needed"
fi

# ---------------- Change owner, group, and mode ----------------
if chown "$WANT_OWNER" "$PLUGIN_FILE" && chmod "$WANT_MODE" "$PLUGIN_FILE" && [ "$(state)" = "$WANT_OWNER $WANT_MODE" ]; then
    log "OK: $PLUGIN_FILE is now $(state)"
else
    log "ERROR: could not change $PLUGIN_FILE"
    revert
    exit 1
fi

# ---------------- Restart auditd and the manager ----------------
service auditd restart
sleep 3
if systemctl is-active --quiet auditd; then
    log "OK: auditd restarted and is active"
else
    log "ERROR: auditd did not come back up"
    revert
    exit 1
fi

log "Restarting wazuh-manager. This can take several minutes."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and is active"
else
    log "ERROR: wazuh-manager did not come back up"
    revert
    exit 1
fi

# ---------------- Confirm who-data still starts and the file was left alone ----------------
log "Waiting for who-data to add its audit rule (up to $((POLL_TRIES * POLL_SLEEP)) seconds)."
if wait_for_whodata; then
    log "OK: who-data audit rules are loaded:"
    auditctl -l | grep 'wazuh_fim' | tee -a "$LOG_FILE"
else
    log "ERROR: who-data did not start with the new owner and mode"
    grep -i -E 'whodata|audit' /var/ossec/logs/ossec.log | tail -n 15 | tee -a "$LOG_FILE"
    revert
    exit 1
fi

if [ "$(state)" = "$WANT_OWNER $WANT_MODE" ]; then
    log "OK: after both restarts the file is still $(state). Wazuh did not rewrite it."
else
    log "ERROR: after the restarts the file is $(state). Wazuh rewrote it, so this fix does not hold. Send this output back."
    exit 1
fi

log "DONE: $PLUGIN_FILE is $WANT_OWNER $WANT_MODE and who-data is running."
exit 0

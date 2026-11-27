#!/bin/bash
#
# Script:   fix-push-login-exempt-v1-20261117.sh
# Author:   SteelByte
# Date:     2026-11-17
# Host:     VM 202 (Wazuh manager, hostname wazuh). Run as root.
# Purpose:  Login pushes always go out: exempt them from the push dedup and
#           the hourly/daily caps in /var/ossec/integrations/custom-pushover.
#             100230  SSH login from an unexpected source
#             100352  Cisco 3850 switch login
#             100303  pfSense web UI login
#             100342  pfSense SSH login
#             100104  Proxmox web UI login with two-factor
#           Backs up the wrapper, edits it, compiles it, tests it as the
#           wazuh user with a fake sender (nothing is pushed), and restores
#           the backup if anything fails. No Wazuh restart is needed.
# Usage:    bash /home/****/fix-push-login-exempt-v1-20261117.sh
#

# ---------------- Variables ----------------
EXPECTED_HOST="wazuh"
WRAPPER="/var/ossec/integrations/custom-pushover"
STAMP="$(date '+%Y%m%d-%H%M%S')"
WRAPPER_BAK="/root/custom-pushover.bak-loginexempt-$STAMP"
LOG_FILE="/var/log/fix-push-notifications.log"
LOGIN_RULES='"100230", "100352", "100303", "100342", "100104"'
WORK="$(mktemp -d /tmp/pushlogin.XXXXXX)"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore_and_exit() {
    log "FAILED: $1"
    cp -p "$WRAPPER_BAK" "$WRAPPER"
    rm -rf "$WORK"
    log "RESTORED: $WRAPPER put back from $WRAPPER_BAK"
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if ! grep -q 'custom-pushover-dedup' "$WRAPPER"; then
    log "ERROR: $WRAPPER is not the dedup wrapper. Nothing was changed."
    exit 1
fi
if grep -q 'ALWAYS_PUSH_RULES' "$WRAPPER"; then
    log "OK: login exemption already in place. Nothing to do."
    exit 0
fi

# ---------------- Backup and edit ----------------
if cp -p "$WRAPPER" "$WRAPPER_BAK"; then
    log "OK: backup saved to $WRAPPER_BAK"
else
    log "ERROR: backup failed. Nothing was changed."
    exit 1
fi
if python3 -I -c '
import sys
p,rules=sys.argv[1],sys.argv[2]
x=open(p).read()
a="JOB_WINDOW = 30 * 86400\n"
b="        agent = str(alert.get(\"agent\", {}).get(\"name\", \"?\"))\n"
if x.count(a)!=1 or x.count(b)!=1: sys.exit(1)
x=x.replace(a,a+"ALWAYS_PUSH_RULES = {"+rules+"}   # logins: always push, no dedup, no cap\n")
x=x.replace(b,b+"        if rid in ALWAYS_PUSH_RULES:\n            log(\"send (login, always pushed) rule {} agent {}\".format(rid, agent))\n            return send(alert_file)\n")
open(p,"w").write(x)
' "$WRAPPER" "$LOGIN_RULES"; then
    log "OK: login rules added: $LOGIN_RULES ($(stat -c '%U:%G %a' "$WRAPPER"))"
else
    restore_and_exit "the wrapper did not have the expected lines to edit."
fi
if python3 -c "import py_compile,sys; py_compile.compile(sys.argv[1], doraise=True)" "$WRAPPER" 2>/dev/null; then
    log "OK: edited wrapper compiles."
else
    restore_and_exit "edited wrapper does not compile."
fi

# ---------------- Self-test (fake sender, nothing is pushed) ----------------
printf '#!/bin/bash\necho sent >> "$(dirname "$0")/fake-sent.txt"\n' > "$WORK/fake-sender"
chmod 755 "$WORK/fake-sender"
printf '{"rule":{"id":"100230","level":10,"description":"selftest login"},"agent":{"name":"selftest-host","id":"999"}}' > "$WORK/login.json"
chown -R wazuh:wazuh "$WORK"
chmod 750 "$WORK"
for i in 1 2 3; do
    runuser -u wazuh -- env PUSH_SENDER="$WORK/fake-sender" PUSH_STATE="$WORK/state.json" \
        python3 "$WRAPPER" "$WORK/login.json" x y > /dev/null 2>&1
done
SENT=$(wc -l < "$WORK/fake-sent.txt" 2>/dev/null || echo 0)
if [ "$SENT" = "3" ]; then
    log "OK: self-test passed: 3 logins in a row gave 3 sends, run as the wazuh user."
else
    restore_and_exit "self-test failed (expected 3 sends, got $SENT)."
fi

rm -rf "$WORK"
log "DONE: login pushes are exempt from dedup and caps. Backup: $WRAPPER_BAK"
exit 0

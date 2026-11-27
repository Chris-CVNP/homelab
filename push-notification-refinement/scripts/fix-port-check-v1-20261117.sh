#!/bin/bash
#
# Script:   fix-port-check-v1-20261117.sh
# Author:   SteelByte
# Date:     2026-11-17
# Host:     Any Linux machine with a Wazuh agent or the Wazuh manager
#           (VM 202, VM 200, VM 201, ...). Run as root.
# Purpose:  Stop "listening ports changed" (rule 100500) alerts that are not
#           real port changes. The stock port check prints process IDs, so
#           every service restart looked like a change. This adds two steps
#           to the end of the stock netstat command:
#             1. remove the process ID, keep the program name
#             2. drop ports that change by design: avahi-daemon and
#                systemd-timesyncd random UDP ports, and containerd's random
#                localhost TCP port
#           A real port opening or closing still alerts.
#           Backs up ossec.conf, tests the new command, checks the config,
#           restarts Wazuh, and restores automatically if anything fails.
#           The first check after the change alerts once (the output format
#           changed); after that only real changes alert.
# Usage:    bash /home/****/fix-port-check-v1-20261117.sh
#

# ---------------- Variables ----------------
CONF="/var/ossec/etc/ossec.conf"
LOGCOLLECTOR="/var/ossec/bin/wazuh-logcollector"
STAMP="$(date '+%Y%m%d-%H%M%S')"
CONF_BAK="/root/ossec.conf.bak-portcheck-$STAMP"
LOG_FILE="/var/log/fix-port-check.log"
SUFFIX=" | sed -E 's# [0-9]+/# #' | grep -vE ' (avahi-daemon|systemd-time[a-z]*)\$|^tcp 127\\.0\\.0\\.1:[0-9]+ 0\\.0\\.0\\.0:\\* containerd\$'"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $(hostname) $1" | tee -a "$LOG_FILE"
}

restore_and_exit() {
    log "FAILED: $1"
    cp -p "$CONF_BAK" "$CONF"
    systemctl restart "$SERVICE"
    log "RESTORED: $CONF put back from $CONF_BAK and $SERVICE restarted."
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ ! -f "$CONF" ]; then
    echo "ERROR: $CONF not found. Nothing was changed."
    exit 1
fi
if systemctl is-active --quiet wazuh-manager; then
    SERVICE="wazuh-manager"
elif systemctl is-active --quiet wazuh-agent; then
    SERVICE="wazuh-agent"
else
    log "ERROR: neither wazuh-manager nor wazuh-agent is running. Nothing was changed."
    exit 1
fi
if grep -q 'containerd\$' "$CONF"; then
    log "OK: port check already changed on this machine. Nothing to do."
    exit 0
fi
if ! command -v netstat > /dev/null; then
    log "ERROR: netstat is not installed. Nothing was changed."
    exit 1
fi
OLD_CMD="$(python3 -I -c '
import re,sys
x=open(sys.argv[1]).read()
m=re.findall(r"<command>(netstat -tulpn[^<]*)</command>\s*<alias>netstat listening ports</alias>",x)
print(m[0] if len(m)==1 else "")
' "$CONF")"
if [ -z "$OLD_CMD" ]; then
    log "ERROR: did not find exactly one stock netstat port check in $CONF. Nothing was changed."
    exit 1
fi
NEW_CMD="$OLD_CMD$SUFFIX"

# ---------------- Test the new command ----------------
if OUT="$(bash -c "$NEW_CMD")" && echo "$OUT" | grep -qE '^(tcp|udp)'; then
    log "OK: new command works. Output:"
    echo "$OUT" | tee -a "$LOG_FILE"
else
    log "ERROR: new command gave no port lines. Nothing was changed."
    exit 1
fi

# ---------------- Backup and change ----------------
if cp -p "$CONF" "$CONF_BAK"; then
    log "OK: backup saved to $CONF_BAK"
else
    log "ERROR: backup failed. Nothing was changed."
    exit 1
fi
if python3 -I -c '
import sys
p,old,new=sys.argv[1],sys.argv[2],sys.argv[3]
x=open(p).read()
a="<command>"+old+"</command>"
if x.count(a)!=1: sys.exit(1)
open(p,"w").write(x.replace(a,"<command>"+new+"</command>"))
' "$CONF" "$OLD_CMD" "$NEW_CMD"; then
    log "OK: port check command changed in $CONF"
else
    restore_and_exit "could not write the new command into $CONF."
fi

# ---------------- Check config and restart ----------------
if "$LOGCOLLECTOR" -t > /tmp/portcheck-test.txt 2>&1; then
    log "OK: wazuh-logcollector -t config check passed."
else
    tail -n 5 /tmp/portcheck-test.txt | tee -a "$LOG_FILE"
    restore_and_exit "wazuh-logcollector -t config check failed."
fi
if systemctl restart "$SERVICE" && sleep 15 && systemctl is-active --quiet "$SERVICE"; then
    log "OK: $SERVICE restarted and active."
else
    restore_and_exit "$SERVICE did not come back up."
fi

rm -f /tmp/portcheck-test.txt
log "DONE: port check now ignores process IDs and by-design random ports. Backup: $CONF_BAK"
exit 0

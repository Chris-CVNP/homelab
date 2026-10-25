#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-pfsense-feed-watch.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6G, last part. Push an alert when the Wazuh
#           manager stops receiving syslog from pfSense.
#           1. Installs a helper that counts UDP 514 packets from pfSense
#              with a count-only iptables rule (no target, so it does not
#              allow or block anything).
#           2. Wazuh runs the helper every 10 minutes.
#           3. Rule 100407 pushes when a 10 minute window had no packets.
#           Rule IDs 100406 and 100407.
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-pfsense-feed-watch.sh
# Notes:    Backs up local_rules.xml and ossec.conf, appends to both,
#           validates, tests with wazuh-logtest, restarts the manager.
#           Undoes everything automatically if any step fails.
#           Never prints ossec.conf.
#

# ---------------- Variables ----------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
CONF_FILE="/var/ossec/etc/ossec.conf"
STAMP="$(date +%Y%m%d-%H%M%S)"
RULES_BACKUP="/root/local_rules.xml.bak-$STAMP"
CONF_BACKUP="/root/ossec.conf.bak-$STAMP"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
LOGCOLLECTOR="/var/ossec/bin/wazuh-logcollector"
HELPER="/usr/local/sbin/check-pfsense-syslog-feed.sh"
STATE_DIR="/var/lib/pfsense-syslog-feed"
LOG_FILE="/var/log/add-pfsense-feed-watch.log"
MARKER="add-pfsense-feed-watch.sh"
FAILED=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

undo() {
    if cp -p "$RULES_BACKUP" "$RULES_FILE" && cp -p "$CONF_BACKUP" "$CONF_FILE"; then
        log "OK: restored $RULES_FILE and $CONF_FILE from the backups"
    else
        log "ERROR: restore failed. Backups are $RULES_BACKUP and $CONF_BACKUP"
    fi
    iptables -D INPUT -s 10.10.50.1 -p udp --dport 514 -m comment --comment pfsense-syslog-feed 2> /dev/null
    rm -rf "$HELPER" "$STATE_DIR"
    log "OK: removed the helper, its state, and the counting rule"
}

# run_test EXPECTED_ID LABEL LINE
run_test() {
    local got
    got=$(printf '%s\n' "$3" | "$LOGTEST" 2>&1 | grep -o "id: '[0-9]*'" | tail -1 | grep -o '[0-9]*')
    if [ "$got" = "$1" ]; then
        log "PASS: $2 -> rule $got"
    else
        log "FAIL: $2 -> expected rule $1, got '${got:-no rule}'"
        FAILED=$((FAILED + 1))
    fi
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: pfSense syslog feed watch"

if [ -f "$RULES_FILE" ] && [ -f "$CONF_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ] && [ -x "$LOGCOLLECTOR" ] && command -v iptables > /dev/null; then
    log "OK: rules file, ossec.conf, the Wazuh tools, and iptables found"
else
    log "ERROR: a required file or tool is missing (iptables included). Nothing was changed."
    exit 1
fi

if grep -q 'rule id="100406"' "$RULES_FILE" && grep -q "$MARKER" "$CONF_FILE"; then
    log "OK: the feed watch is already in place. Nothing to do."
    exit 0
fi

if grep -qE 'rule id="10040[67]"' "$RULES_FILE" || grep -q "$MARKER" "$CONF_FILE" || [ -e "$HELPER" ]; then
    log "ERROR: part of this change already exists. Nothing was changed."
    exit 1
else
    log "OK: rule IDs 100406 and 100407 are free"
fi

# ---------------- Back up both files ----------------
if cp -p "$RULES_FILE" "$RULES_BACKUP" && cp -p "$CONF_FILE" "$CONF_BACKUP"; then
    log "OK: backed up to $RULES_BACKUP and $CONF_BACKUP"
else
    log "ERROR: could not back up. Nothing was changed."
    exit 1
fi

# ---------------- Install the helper ----------------
if cat > "$HELPER" << 'EOF_HELPER'
#!/bin/bash
#
# Script:   check-pfsense-syslog-feed.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Print how many syslog packets arrived from pfSense since the
#           last run. Run by the Wazuh manager every 10 minutes.
# Output:   "delta N", "init" (first run or counter reset), or "error".
#

# ---------------- Variables ----------------
SOURCE="10.10.50.1"
PORT="514"
TAG="pfsense-syslog-feed"
STATE_FILE="/var/lib/pfsense-syslog-feed/last"

# ---------------- Main ----------------
# The counting rule has no target, so it only counts. It is put back here
# after a reboot clears it.
if ! iptables -C INPUT -s "$SOURCE" -p udp --dport "$PORT" -m comment --comment "$TAG" 2> /dev/null; then
    iptables -I INPUT -s "$SOURCE" -p udp --dport "$PORT" -m comment --comment "$TAG"
fi

NOW=$(iptables -v -S INPUT | awk -v tag="$TAG" '$0 ~ tag { for (i = 1; i < NF; i++) if ($i == "-c") { print $(i + 1); exit } }')

if ! [[ "$NOW" =~ ^[0-9]+$ ]]; then
    echo "error"
    exit 1
fi

LAST=$(cat "$STATE_FILE" 2> /dev/null)
echo "$NOW" > "$STATE_FILE"

if [[ "$LAST" =~ ^[0-9]+$ ]] && [ "$NOW" -ge "$LAST" ]; then
    echo "delta $((NOW - LAST))"
else
    echo "init"
fi
exit 0
EOF_HELPER
then
    chmod 750 "$HELPER"
    mkdir -p "$STATE_DIR"
    log "OK: helper installed at $HELPER"
else
    log "ERROR: could not write $HELPER"
    undo
    exit 1
fi

FIRST="$("$HELPER" 2>&1)"
if [ "$FIRST" = "init" ]; then
    log "OK: helper first run returned 'init' and the counting rule is in place"
else
    log "ERROR: helper first run returned '$FIRST' instead of 'init'"
    undo
    exit 1
fi

# ---------------- Append the rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- pfSense syslog feed watch, added 2026-10-04 by add-pfsense-feed-watch.sh (Phase 6 extension 6G).
     Line format: ossec: output: 'pfsense-syslog-feed': delta N -->
<group name="ossec,monitoring_health,">

  <rule id="100406" level="1">
    <if_sid>530</if_sid>
    <match>^ossec: output: 'pfsense-syslog-feed':</match>
    <description>pfSense syslog feed check result.</description>
  </rule>

  <rule id="100407" level="10" ignore="3600">
    <if_sid>100406</if_sid>
    <match type="pcre2">: (?:delta 0|error)$</match>
    <description>pfSense: NO LOGS RECEIVED from the firewall in the last 10 minutes. Firewall alerts are blind until the feed returns. One push per hour while it stays down.</description>
  </rule>

</group>
EOF_RULES
then
    log "OK: rules appended to $RULES_FILE"
else
    log "ERROR: could not write to $RULES_FILE"
    undo
    exit 1
fi

# ---------------- Append the command to ossec.conf ----------------
if cat >> "$CONF_FILE" << 'EOF_CONF'

<!-- Added 2026-10-04 by add-pfsense-feed-watch.sh (Phase 6 extension 6G).
     Counts syslog packets from pfSense every 10 minutes. -->
<ossec_config>
  <localfile>
    <log_format>command</log_format>
    <command>/usr/local/sbin/check-pfsense-syslog-feed.sh</command>
    <alias>pfsense-syslog-feed</alias>
    <frequency>600</frequency>
  </localfile>
</ossec_config>
EOF_CONF
then
    log "OK: command appended to $CONF_FILE"
else
    log "ERROR: could not write to $CONF_FILE"
    undo
    exit 1
fi

# ---------------- Validate ----------------
if "$ANALYSISD" -t > /dev/null 2>&1 && "$LOGCOLLECTOR" -t > /dev/null 2>&1; then
    log "OK: wazuh-analysisd -t and wazuh-logcollector -t accepted the changes"
else
    log "ERROR: wazuh-analysisd -t or wazuh-logcollector -t rejected the changes"
    undo
    exit 1
fi

# ---------------- Test the rules (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."
run_test 100406 "logs arriving (no push)" "ossec: output: 'pfsense-syslog-feed': delta 412"
run_test 100406 "first run (no push)" "ossec: output: 'pfsense-syslog-feed': init"
run_test 100406 "delta 10 is not delta 0 (no push)" "ossec: output: 'pfsense-syslog-feed': delta 10"
run_test 100407 "no logs received" "ossec: output: 'pfsense-syslog-feed': delta 0"
run_test 100407 "counter unreadable" "ossec: output: 'pfsense-syslog-feed': error"

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    undo
    exit 1
else
    log "OK: all 5 rule tests passed"
fi

# ---------------- Restart the manager ----------------
log "Restarting wazuh-manager. This can take several minutes."
systemctl restart wazuh-manager
if systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and is active"
else
    log "ERROR: wazuh-manager did not come back up. Undoing and restarting."
    undo
    systemctl restart wazuh-manager
    if systemctl is-active --quiet wazuh-manager; then
        log "OK: wazuh-manager is active again on the old files"
    else
        log "ERROR: wazuh-manager is still down. Check: journalctl -u wazuh-manager"
    fi
    exit 1
fi

log "DONE: rules 100406 and 100407 are live. The feed is checked every 10 minutes."
exit 0

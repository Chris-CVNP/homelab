#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-service-audit-and-cpu.sh
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6L part 2, machine side. Works on every
#           Linux machine that runs Wazuh.
#           1. CPU load: Wazuh reports the 15-minute load as a percent of
#              the machine's cores every 5 minutes.
#           2. Service account commands: auditd records every program run
#              by the service accounts found on this machine (web server,
#              database, Wazuh indexer and dashboard) when the program is
#              started by the service itself, not by a login or cron
#              session. Wazuh reads the audit log.
#              Skipped on a machine that already has the 6B audit rules
#              (/etc/audit/rules.d/60-execve.rules), and on a machine
#              with none of those accounts.
# Usage:    Run as root on each Linux machine:
#             bash add-service-audit-and-cpu.sh
# Notes:    Installs auditd if it is needed and missing. Backs up
#           ossec.conf, appends, validates with wazuh-logcollector -t,
#           restarts Wazuh on this machine. Undoes its changes if any
#           step fails. Never prints ossec.conf.
#

# ---------------- Variables ----------------
CONF_FILE="/var/ossec/etc/ossec.conf"
CONF_BACKUP="/root/ossec.conf.bak-$(date +%Y%m%d-%H%M%S)"
LOGCOLLECTOR="/var/ossec/bin/wazuh-logcollector"
AUDIT_RULES="/etc/audit/rules.d/70-service-shell.rules"
EXISTING_6B_RULES="/etc/audit/rules.d/60-execve.rules"
AUDIT_LOG="/var/log/audit/audit.log"
LOG_FILE="/var/log/add-service-audit-and-cpu.log"
MARKER="add-service-audit-and-cpu.sh"
CANDIDATES="www-data mysql wazuh-indexer wazuh-dashboard"
SERVICE=""
ACCOUNTS=""
AUDIT_ADDED=0

# A root shell opened with "su" (no dash) on Debian keeps the user's PATH,
# which lacks /usr/sbin; apt-get and auditctl both need it.
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    if [ -f "$CONF_BACKUP" ]; then
        if cp -p "$CONF_BACKUP" "$CONF_FILE"; then
            log "OK: restored $CONF_FILE from $CONF_BACKUP"
        else
            log "ERROR: could not restore. The backup is at $CONF_BACKUP"
        fi
        systemctl restart "$SERVICE"
    fi
    if [ "$AUDIT_ADDED" -eq 1 ]; then
        rm -f "$AUDIT_RULES"
        augenrules --load > /dev/null 2>&1
        log "OK: removed $AUDIT_RULES and reloaded the audit rules"
    fi
    exit 1
}

# ---------------- Pre-flight checks (nothing is changed in this section) ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: service account auditing and CPU load check on $(hostname)"

if systemctl cat wazuh-manager.service > /dev/null 2>&1; then
    SERVICE="wazuh-manager"
elif systemctl cat wazuh-agent.service > /dev/null 2>&1; then
    SERVICE="wazuh-agent"
fi

if [ -n "$SERVICE" ] && [ -f "$CONF_FILE" ] && [ -x "$LOGCOLLECTOR" ]; then
    log "OK: Wazuh found on this machine (service $SERVICE)"
else
    log "ERROR: Wazuh was not found on this machine. Nothing was changed."
    exit 1
fi

if grep -q "$MARKER" "$CONF_FILE"; then
    log "OK: this change is already in place. Nothing to do."
    exit 0
fi

for NAME in $CANDIDATES; do
    if id -u "$NAME" > /dev/null 2>&1; then
        ACCOUNTS="$ACCOUNTS $NAME"
    fi
done

# ---------------- Service account auditing ----------------
if [ -f "$EXISTING_6B_RULES" ]; then
    log "OK: this machine already has the 6B audit rules. Auditing left as it is."
elif [ -z "$ACCOUNTS" ]; then
    log "OK: none of the service accounts ($CANDIDATES) exist here. Auditing skipped."
else
    log "OK: service accounts on this machine:$ACCOUNTS"
    if ! command -v auditctl > /dev/null; then
        if DEBIAN_FRONTEND=noninteractive apt-get install -y auditd > /dev/null 2>&1 && command -v auditctl > /dev/null; then
            log "OK: installed auditd"
        else
            log "ERROR: could not install auditd. Nothing else was changed."
            exit 1
        fi
    fi
    {
        echo "# Added 2026-10-04 by add-service-audit-and-cpu.sh (Phase 6 extension 6L part 2)."
        echo "# Record programs run by service accounts when started by the service itself"
        echo "# (auid unset), not by a login or cron session."
        for NAME in $ACCOUNTS; do
            ID="$(id -u "$NAME")"
            echo "-a always,exit -F arch=b64 -S execve -F euid=$ID -F auid=4294967295 -k audit-wazuh-c"
            echo "-a always,exit -F arch=b32 -S execve -F euid=$ID -F auid=4294967295 -k audit-wazuh-c"
        done
    } > "$AUDIT_RULES"
    AUDIT_ADDED=1
    if augenrules --load > /dev/null 2>&1 && auditctl -l | grep -q "audit-wazuh-c"; then
        log "OK: audit rules loaded from $AUDIT_RULES"
    else
        fail "the audit rules did not load"
    fi
fi

# ---------------- Back up and append to ossec.conf ----------------
if cp -p "$CONF_FILE" "$CONF_BACKUP"; then
    log "OK: backed up to $CONF_BACKUP"
else
    fail "could not back up $CONF_FILE"
fi

if cat >> "$CONF_FILE" << 'EOF_CONF'

<!-- Added 2026-10-04 by add-service-audit-and-cpu.sh (Phase 6 extension 6L part 2).
     15-minute CPU load as a percent of this machine's cores, every 5 minutes. -->
<ossec_config>
  <localfile>
    <log_format>command</log_format>
    <command>awk -v n="$(nproc)" '{ printf "%d\n", $3 * 100 / n }' /proc/loadavg</command>
    <alias>cpu-load15</alias>
    <frequency>300</frequency>
  </localfile>
</ossec_config>
EOF_CONF
then
    log "OK: CPU load check appended to $CONF_FILE"
else
    fail "could not write to $CONF_FILE"
fi

if [ "$AUDIT_ADDED" -eq 1 ] && ! grep -q "$AUDIT_LOG" "$CONF_FILE"; then
    if cat >> "$CONF_FILE" << 'EOF_CONF'

<!-- Added 2026-10-04 by add-service-audit-and-cpu.sh (Phase 6 extension 6L part 2). -->
<ossec_config>
  <localfile>
    <log_format>audit</log_format>
    <location>/var/log/audit/audit.log</location>
  </localfile>
</ossec_config>
EOF_CONF
    then
        log "OK: Wazuh set to read the audit log"
    else
        fail "could not write to $CONF_FILE"
    fi
fi

# ---------------- Validate and restart ----------------
if "$LOGCOLLECTOR" -t > /dev/null 2>&1; then
    log "OK: wazuh-logcollector -t accepted the change"
else
    fail "wazuh-logcollector -t rejected the change"
fi

log "Restarting $SERVICE. On the manager this can take a minute."
systemctl restart "$SERVICE"
sleep 5
if systemctl is-active --quiet "$SERVICE"; then
    log "OK: $SERVICE restarted and is active"
else
    fail "$SERVICE did not come back up"
fi

log "DONE: CPU load check is on for $(hostname). Service account auditing: $([ "$AUDIT_ADDED" -eq 1 ] && echo "on for$ACCOUNTS" || echo "not changed")."
exit 0

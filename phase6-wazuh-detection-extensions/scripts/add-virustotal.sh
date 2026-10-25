#!/bin/bash
# Published copy: account names, the honeypot address and name, VPN peer
# addresses, one service port, and version numbers are replaced with
# placeholders. Set them to real values before use.
#
# Script:   add-virustotal.sh
# Author:   SteelByte
# Date:     2026-10-05
# Purpose:  Phase 6 extension 6M, part 2: look up the hash of every file
#           that Wazuh sees added or changed (stock rules 554 and 550) on
#           VirusTotal, and alert when antivirus engines flag it.
#           Only the file's MD5 hash is sent. Files are never uploaded.
#             87105  level 12  stock rule: engines detected the file
#             100557 level 5   only 1 or 2 engines flagged it (usually a
#                              false positive; logged only)
#             100558 level 10  VirusTotal rejected the API key (one push
#                              per day)
# Usage:    Run as root on the Wazuh manager (VM 202):
#             sudo bash add-virustotal.sh
#           It asks for the VirusTotal API key at a hidden prompt.
# Notes:    The key is tested against VirusTotal before anything is
#           changed, is never shown on screen, never written to the log,
#           and never passed on a command line. Backs up ossec.conf and
#           local_rules.xml, validates, restarts the manager, restores
#           both if any step fails. Never prints ossec.conf.
#           Free API limits: 4 lookups a minute, 500 a day. Lookups past
#           the limit are skipped by Wazuh (stock rule 87101, level 3).
#

# ---------------- Variables ----------------
CONF_FILE="/var/ossec/etc/ossec.conf"
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
STAMP="$(date +%Y%m%d-%H%M%S)"
CONF_BACKUP="/root/ossec.conf.bak-$STAMP"
RULES_BACKUP="/root/local_rules.xml.bak-$STAMP"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ANALYSISD="/var/ossec/bin/wazuh-analysisd"
INTEGRATOR_SCRIPT="/var/ossec/integrations/virustotal"
LOG_FILE="/var/log/add-virustotal.log"
VT_URL="https://www.virustotal.com/vtapi/v2/file/report"
EICAR_MD5="44d88612fea8a8f36de82e1278abb02f"
FAILED=0
VT_KEY=""

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore() {
    if cp -p "$CONF_BACKUP" "$CONF_FILE" && cp -p "$RULES_BACKUP" "$RULES_FILE"; then
        log "OK: restored ossec.conf and local_rules.xml from the backups"
    else
        log "ERROR: restore failed. Backups are in /root with the stamp $STAMP"
    fi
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

log "START: VirusTotal integration"

if [ -f "$CONF_FILE" ] && [ -f "$RULES_FILE" ] && [ -x "$LOGTEST" ] && [ -x "$ANALYSISD" ] && [ -e "$INTEGRATOR_SCRIPT" ] && command -v curl > /dev/null; then
    log "OK: Wazuh files, the VirusTotal integration script, and curl found"
else
    log "ERROR: a required file or tool is missing. Nothing was changed."
    exit 1
fi

if grep -q "<name>virustotal</name>" "$CONF_FILE"; then
    log "OK: a VirusTotal integration is already in ossec.conf. Nothing to do."
    exit 0
fi

if grep -qE 'rule id="10055[78]"' "$RULES_FILE"; then
    log "ERROR: rule 100557 or 100558 already exists. Nothing was changed."
    exit 1
fi

# ---------------- Ask for the key (hidden) and test it ----------------
echo "Paste the VirusTotal API key and press Enter. It will not be shown."
read -r -s VT_KEY
echo
if [[ "$VT_KEY" =~ ^[0-9a-f]{64}$ ]]; then
    log "OK: the key has the right format (64 characters, 0-9 and a-f)"
else
    log "ERROR: that is not a VirusTotal API key (expected 64 characters, 0-9 and a-f). Nothing was changed."
    exit 1
fi

VT_TMP="$(mktemp)"
HTTP_CODE="$(printf 'url = "%s"\ndata = "apikey=%s"\ndata = "resource=%s"\n' "$VT_URL" "$VT_KEY" "$EICAR_MD5" | curl -sS --max-time 30 -G -o "$VT_TMP" -w '%{http_code}' -K - 2> /dev/null)"
if [ "$HTTP_CODE" = "200" ] && grep -q '"response_code": *1' "$VT_TMP"; then
    log "OK: VirusTotal accepted the key and returned a result for the standard test file"
elif [ "$HTTP_CODE" = "204" ]; then
    log "OK: VirusTotal accepted the key (it answered 'rate limit reached', which only a valid key gets)"
elif [ "$HTTP_CODE" = "000" ] || [ -z "$HTTP_CODE" ]; then
    rm -f "$VT_TMP"
    log "ERROR: could not reach VirusTotal from this machine (no answer). Nothing was changed."
    exit 1
else
    rm -f "$VT_TMP"
    log "ERROR: VirusTotal did not accept the key (HTTP $HTTP_CODE). Nothing was changed."
    exit 1
fi
rm -f "$VT_TMP"

# ---------------- Back up ----------------
if cp -p "$CONF_FILE" "$CONF_BACKUP" && cp -p "$RULES_FILE" "$RULES_BACKUP"; then
    log "OK: backed up ossec.conf and local_rules.xml to /root (stamp $STAMP)"
else
    log "ERROR: could not back up. Nothing was changed."
    exit 1
fi

# ---------------- Append the integration block ----------------
if printf '\n<!-- Added 2026-10-05 by add-virustotal.sh (Phase 6 extension 6M).\n     Hash lookups for files Wazuh sees added or changed (stock and custom file rules). -->\n<ossec_config>\n  <integration>\n    <name>virustotal</name>\n    <api_key>%s</api_key>\n    <rule_id>554,550,100405,100233,100503,100504</rule_id>\n    <alert_format>json</alert_format>\n  </integration>\n</ossec_config>\n' "$VT_KEY" >> "$CONF_FILE"; then
    VT_KEY=""
    log "OK: integration block appended to ossec.conf"
else
    VT_KEY=""
    log "ERROR: could not write to ossec.conf"
    restore
    exit 1
fi

if /var/ossec/bin/wazuh-integratord -t > /dev/null 2>&1; then
    log "OK: the integration daemon accepts the new ossec.conf"
else
    log "ERROR: the integration daemon rejects the new ossec.conf"
    restore
    exit 1
fi

# ---------------- Append the rules ----------------
if cat >> "$RULES_FILE" << 'EOF_RULES'

<!-- VirusTotal tuning rules, added 2026-10-05 by add-virustotal.sh (Phase 6 extension 6M).
     Stock rule 87105 (level 12) fires when any engine flags a file. -->
<group name="virustotal,local,">

  <rule id="100557" level="5">
    <if_sid>87105</if_sid>
    <field name="virustotal.positives" type="pcre2">^[12]$</field>
    <description>VirusTotal: only $(virustotal.positives) engine(s) flagged $(virustotal.source.file). Usually a false positive. Logged only.</description>
  </rule>

  <rule id="100558" level="10" ignore="86400">
    <if_sid>87102</if_sid>
    <description>VirusTotal: the API key was REJECTED. File lookups are not happening. One push per day.</description>
  </rule>

</group>
EOF_RULES
then
    log "OK: rules 100557 and 100558 appended"
else
    log "ERROR: could not write to $RULES_FILE"
    restore
    exit 1
fi

# ---------------- Validate ----------------
if "$ANALYSISD" -t > /dev/null 2>&1; then
    log "OK: wazuh-analysisd -t accepted the configuration and rules"
else
    log "ERROR: wazuh-analysisd -t rejected the change"
    restore
    exit 1
fi

# ---------------- Test the rules (the manager is not restarted yet) ----------------
log "Testing with wazuh-logtest. Each test takes a few seconds."
run_test 87105 "62 engines flag a file (push)" '{"virustotal": {"found": 1, "malicious": 1, "source": {"alert_id": "1759680000.1", "file": "/etc/eicar-wazuh-test.txt", "md5": "44d88612fea8a8f36de82e1278abb02f", "sha1": "3395856ce81f2b7382dee72602f798b642f14140"}, "sha1": "3395856ce81f2b7382dee72602f798b642f14140", "scan_date": "2026-10-05 10:00:00", "positives": 62, "total": 68, "permalink": "https://www.virustotal.com/gui/file/x/detection"}, "integration": "virustotal"}'
run_test 87105 "3 engines flag a file (push)" '{"virustotal": {"found": 1, "malicious": 1, "source": {"alert_id": "1759680000.2", "file": "/usr/bin/tool", "md5": "aaaa", "sha1": "bbbb"}, "sha1": "bbbb", "scan_date": "2026-10-05 10:00:00", "positives": 3, "total": 68, "permalink": "https://www.virustotal.com/gui/file/y/detection"}, "integration": "virustotal"}'
run_test 100557 "2 engines flag a file (logged only)" '{"virustotal": {"found": 1, "malicious": 1, "source": {"alert_id": "1759680000.3", "file": "/usr/bin/tool", "md5": "aaaa", "sha1": "bbbb"}, "sha1": "bbbb", "scan_date": "2026-10-05 10:00:00", "positives": 2, "total": 68, "permalink": "https://www.virustotal.com/gui/file/y/detection"}, "integration": "virustotal"}'
run_test 87105 "12 engines flag a file (push, not confused with 1 or 2)" '{"virustotal": {"found": 1, "malicious": 1, "source": {"alert_id": "1759680000.4", "file": "/usr/bin/tool", "md5": "aaaa", "sha1": "bbbb"}, "sha1": "bbbb", "scan_date": "2026-10-05 10:00:00", "positives": 12, "total": 68, "permalink": "https://www.virustotal.com/gui/file/y/detection"}, "integration": "virustotal"}'
run_test 87104 "clean file (no push)" '{"virustotal": {"found": 1, "malicious": 0, "source": {"alert_id": "1759680000.5", "file": "/usr/bin/ls", "md5": "aaaa", "sha1": "bbbb"}, "sha1": "bbbb", "scan_date": "2026-10-05 10:00:00", "positives": 0, "total": 68, "permalink": "https://www.virustotal.com/gui/file/z/detection"}, "integration": "virustotal"}'
run_test 87103 "file unknown to VirusTotal (no push)" '{"virustotal": {"found": 0, "malicious": 0, "source": {"alert_id": "1759680000.6", "file": "/etc/caddy/Caddyfile", "md5": "aaaa", "sha1": "bbbb"}}, "integration": "virustotal"}'
run_test 100558 "key rejected" '{"virustotal": {"error": 403, "description": "Error: Check credentials"}, "integration": "virustotal"}'
run_test 87101 "rate limit reached (logged only)" '{"virustotal": {"error": 204, "description": "Error: Public API request rate limit reached"}, "integration": "virustotal"}'

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: $FAILED test(s) failed. Nothing was put into service."
    restore
    exit 1
else
    log "OK: all 8 rule tests passed"
fi

# ---------------- Restart the manager ----------------
log "Restarting wazuh-manager. This can take several minutes."
LOG_START="$(( $(wc -l < /var/ossec/logs/ossec.log) + 1 ))"
systemctl restart wazuh-manager
VT_ENABLED=0
for _ in $(seq 1 30); do
    if tail -n +"$LOG_START" /var/ossec/logs/ossec.log | grep -q "Enabling integration for: 'virustotal'"; then
        VT_ENABLED=1
        break
    fi
    sleep 4
done
if systemctl is-active --quiet wazuh-manager && [ "$VT_ENABLED" -eq 1 ]; then
    log "OK: wazuh-manager restarted and the integration daemon is running"
else
    log "ERROR: wazuh-manager or its integration daemon did not come back up. Restoring the backups and restarting."
    restore
    systemctl restart wazuh-manager
    if systemctl is-active --quiet wazuh-manager; then
        log "OK: wazuh-manager is active again on the old files"
    else
        log "ERROR: wazuh-manager is still down. Check: journalctl -u wazuh-manager"
    fi
    exit 1
fi

log "DONE: VirusTotal lookups are live for files added or changed on monitored machines."
exit 0

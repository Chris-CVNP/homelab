#!/bin/bash
# ==============================================================================
# Script:   add-wazuh-rule-100608.sh
# Author:   SteelByte
# Date:     2026-10-08
# Runs on:  VM 202 (Wazuh manager), as root
# Purpose:  Stop the level 12 push from stock rule 61638 for one known-good
#           COM Surrogate launch: the Microsoft 365 Copilot File Explorer
#           context menu handler (Store-signed package
#           Microsoft.MicrosoftOfficeHub, class 4A616E61-3BFE-4F5C-937F-B8602BF16679).
#           Adds child rule 100608 (level 3, logged only). Rule 61638 stays
#           live for every other dllhost.exe launch.
# Safety:   Backs up local_rules.xml, tests the config, restores the backup
#           automatically if the test or the manager restart fails.
# ==============================================================================

# ---- Variables ----
RULE_ID="100608"
PARENT_RULE_ID="61638"
RULES_DIR="/var/ossec/etc/rules"
RULES_FILE="${RULES_DIR}/local_rules.xml"
STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP="/root/local_rules.xml.bak-${STAMP}"
ALERTS="/var/ossec/logs/alerts/alerts.json"
LOG="/root/add-wazuh-rule-${RULE_ID}.log"

# ---- Functions ----
log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

restore() {
  log "Restoring ${RULES_FILE} from ${BACKUP}"
  cp -p "$BACKUP" "$RULES_FILE"
}

# ---- Pre-checks ----
if [ "$(id -u)" -ne 0 ]; then
  echo "ERROR: run this script with sudo" >&2
  exit 1
fi

if [ ! -f "$RULES_FILE" ]; then
  log "ERROR: ${RULES_FILE} not found"
  exit 1
fi

if grep -rqs "id=\"${RULE_ID}\"" "$RULES_DIR"; then
  log "ERROR: rule ${RULE_ID} already exists in ${RULES_DIR}; nothing changed"
  exit 1
fi

# ---- Backup ----
if cp -p "$RULES_FILE" "$BACKUP"; then
  log "Backup written: ${BACKUP}"
else
  log "ERROR: backup failed; nothing changed"
  exit 1
fi

# ---- Add the rule ----
cat >> "$RULES_FILE" <<'RULE'

<!-- 100608: known-good COM Surrogate, Microsoft 365 Copilot context menu handler (added 2026-10-08) -->
<group name="windows,sysmon,sysmon_process-anomalies,">
  <rule id="100608" level="3">
    <if_sid>61638</if_sid>
    <field name="win.eventdata.image" type="pcre2">(?i)^C:\\+Windows\\+System32\\+dllhost\.exe$</field>
    <field name="win.eventdata.commandLine" type="pcre2">(?i)/Processid:\{4A616E61-3BFE-4F5C-937F-B8602BF16679\}</field>
    <description>Desktop: COM Surrogate for the Microsoft 365 Copilot right-click menu handler (known good, logged only)</description>
  </rule>
</group>
RULE
log "Rule ${RULE_ID} appended to ${RULES_FILE}"

# ---- Test the configuration ----
if /var/ossec/bin/wazuh-analysisd -t >>"$LOG" 2>&1; then
  log "Configuration test passed"
else
  log "ERROR: configuration test failed (details in ${LOG})"
  restore
  exit 1
fi

# ---- Restart the manager ----
if systemctl restart wazuh-manager && systemctl is-active --quiet wazuh-manager; then
  log "wazuh-manager restarted and active"
else
  log "ERROR: wazuh-manager did not come back up"
  restore
  systemctl restart wazuh-manager
  log "wazuh-manager state after restore: $(systemctl is-active wazuh-manager)"
  exit 1
fi

# ---- Report: today's rule 61638 alerts by command line ----
log "Today's rule ${PARENT_RULE_ID} alerts by command line (before this fix):"
if ! grep -F "\"id\":\"${PARENT_RULE_ID}\"" "$ALERTS" \
     | grep -oiE '"commandLine":"[^,]*' | sort | uniq -c | sort -rn | head -n 15 | tee -a "$LOG"; then
  log "No rule ${PARENT_RULE_ID} alerts found in ${ALERTS}"
fi

log "Done. Rule ${RULE_ID} is live."
exit 0

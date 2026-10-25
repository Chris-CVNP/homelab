#!/bin/bash
# ==============================================================================
# Script:   update-wazuh-rule-100608.sh
# Author:   SteelByte
# Date:     2026-10-08
# Runs on:  VM 202 (Wazuh manager), as root
# Purpose:  Widen rule 100608 from one COM GUID to the eight known-good
#           packaged right-click menu handlers identified on the desktop
#           (Microsoft 365 Copilot, Notepad++, Windows Notepad, Photos,
#           Clipchamp, Paint, AMD Software, Windows Terminal). These launch
#           dllhost.exe on every right-click and were pushing at level 12
#           through stock rule 61638. Rule 61638 stays live for every other
#           dllhost.exe launch.
# Safety:   Backs up local_rules.xml, tests the config, restores the backup
#           automatically if the edit, the test, or the manager restart fails.
# ==============================================================================

# ---- Variables ----
RULE_ID="100608"
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP="/root/local_rules.xml.bak-${STAMP}"
LOG="/root/update-wazuh-rule-${RULE_ID}.log"
MARKER="E6950302-61F0-4FEB-97DB-855E30D4A991"
NEW_BLOCK="$(mktemp)"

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

if ! grep -q "id=\"${RULE_ID}\"" "$RULES_FILE"; then
  log "ERROR: rule ${RULE_ID} not found in ${RULES_FILE}; nothing changed"
  exit 1
fi

if grep -q "$MARKER" "$RULES_FILE"; then
  log "ERROR: rule ${RULE_ID} already has the wider GUID list; nothing changed"
  exit 1
fi

# ---- Backup ----
if cp -p "$RULES_FILE" "$BACKUP"; then
  log "Backup written: ${BACKUP}"
else
  log "ERROR: backup failed; nothing changed"
  exit 1
fi

# ---- New rule block ----
cat > "$NEW_BLOCK" <<'RULE'
<!-- 100608: known-good COM Surrogates, packaged right-click menu handlers (added 2026-10-08, widened 2026-10-08)
     4A616E61 Microsoft 365 Copilot | E6950302 Notepad++ | CA6CC9F1 Windows Notepad | BFE0E2A4 Photos
     8AB635F8 Clipchamp | 2430F218 Paint | FDADFEE3 AMD Software | 9F156763 Windows Terminal -->
<group name="windows,sysmon,sysmon_process-anomalies,">
  <rule id="100608" level="3">
    <if_sid>61638</if_sid>
    <field name="win.eventdata.image" type="pcre2">(?i)^C:\\+Windows\\+System32\\+dllhost\.exe$</field>
    <field name="win.eventdata.commandLine" type="pcre2">(?i)/Processid:\{(4A616E61-3BFE-4F5C-937F-B8602BF16679|E6950302-61F0-4FEB-97DB-855E30D4A991|CA6CC9F1-867A-481E-951E-A28C5E4F01EA|BFE0E2A4-C70C-4AD7-AC3D-10D1ECEBB5B4|8AB635F8-9A67-4698-AB99-784AD929F3B4|2430F218-B743-4FD6-97BF-5C76541B4AE9|FDADFEE3-02D1-4E7C-A511-380F4C98D73B|9F156763-7844-4DC4-B2B1-901F640F5155)\}</field>
    <description>Desktop: COM Surrogate for a known packaged right-click menu handler (known good, logged only)</description>
  </rule>
</group>
RULE

# ---- Replace the old rule block ----
if python3 - "$RULES_FILE" "$NEW_BLOCK" <<'PY'
import re, sys
path, new_path = sys.argv[1], sys.argv[2]
text = open(path).read()
new = open(new_path).read()
pattern = re.compile(r'<!-- 100608:.*?</group>\n?', re.S)
found = pattern.findall(text)
if len(found) != 1 or found[0].count('<rule ') != 1 or 'id="100608"' not in found[0]:
    sys.exit(1)
open(path, 'w').write(pattern.sub(lambda m: new, text, count=1))
PY
then
  log "Rule ${RULE_ID} replaced with the eight-GUID version"
else
  log "ERROR: could not find exactly one clean rule ${RULE_ID} block to replace"
  restore
  rm -f "$NEW_BLOCK"
  exit 1
fi
rm -f "$NEW_BLOCK"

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

log "Done. Rule ${RULE_ID} now covers eight known-good GUIDs."
exit 0

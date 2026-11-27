#!/bin/bash
# ==========================================================
# Script:  add-virtual-promisc-rule-vm202-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 202 (wazuh), run as root
# Purpose: Stop stock rule 80710 (Auditd: Device enables
#          promiscuous mode, level 10) from pushing for
#          virtual interfaces that Docker and Proxmox put in
#          promiscuous mode on every container or VM start
#          (veth*, br-*, docker0, tap*, fwbr*, fwpr*, fwln*).
#          Adds child rule 100786 at level 3 (logged only).
#          A real NIC (ens18, eth0, nicX, bondX) still pushes.
#          Pre-tests that the sample line hits 80710 today,
#          backs up local_rules.xml, checks with wazuh-logtest
#          (virtual = 100786, real NIC = 80710), restarts the
#          manager, restores on any failure. Also prints the
#          push limiter settings and sends in the last hour.
# ==========================================================

RULES="/var/ossec/etc/rules/local_rules.xml"
LOGTEST="/var/ossec/bin/wazuh-logtest"
DEDUP="/var/ossec/integrations/custom-pushover"
INTLOG="/var/ossec/logs/integrations.log"
ALERTS="/var/ossec/logs/alerts/alerts.json"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="/root/local_rules.xml.bak-$STAMP"
LOG_FILE="/root/add-virtual-promisc-rule-$STAMP.log"
VETH_LINE='type=ANOM_PROMISCUOUS msg=audit(1795310245.215:624): dev=veth17c67f3 prom=0 old_prom=256 auid=4294967295 uid=0 gid=0 ses=4294967295'
TAP_LINE='type=ANOM_PROMISCUOUS msg=audit(1795310245.215:625): dev=tap206i0 prom=256 old_prom=0 auid=4294967295 uid=0 gid=0 ses=4294967295'
NIC_LINE='type=ANOM_PROMISCUOUS msg=audit(1795310245.215:626): dev=ens18 prom=256 old_prom=0 auid=4294967295 uid=0 gid=0 ses=4294967295'

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

restore() {
    cp -a "$BACKUP" "$RULES"
    systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1
    log "ERROR: $1. local_rules.xml restored from $BACKUP, manager restarted."
    exit 1
}

final_rule() {
    echo "$1" | "$LOGTEST" 2>&1 | awk '
        /Phase 3/ {p = 1}
        p && /id: / && !id {gsub(/[^0-9]/, "", $2); id = $2}
        END {print (id ? id : "none")}'
}

if [ "$(hostname)" != "wazuh" ]; then
    echo "ERROR: run this on VM 202 (hostname wazuh). Nothing changed."
    exit 1
fi
if grep -hqE 'rule id="10078[6-9]"' /var/ossec/etc/rules/*.xml; then
    log "ERROR: a rule in 100786-100789 already exists. Nothing changed."
    exit 1
fi

log "=== Report: devices in today's 80710 alerts ==="
grep '"id":"80710"' "$ALERTS" | grep -oE 'dev=[A-Za-z0-9._-]+' | sed -E 's/[0-9a-f]{5,}$/*/' | sort | uniq -c | tee -a "$LOG_FILE"

log "=== Pre-test against the current rules ==="
PRE=$(final_rule "$VETH_LINE")
if [ "$PRE" = "80710" ]; then
    log "PASS: the Docker veth sample hits rule 80710 today"
else
    log "ERROR: the veth sample hits rule $PRE, not 80710. Nothing changed (report this)."
    exit 1
fi

cp -a "$RULES" "$BACKUP" && log "Backup: $BACKUP"
cat >> "$RULES" <<'XML'

<!-- Added by add-virtual-promisc-rule-vm202-v1.sh: Docker and Proxmox virtual
     interfaces enter promiscuous mode on every container or VM start. -->
<group name="audit,">
  <rule id="100786" level="3">
    <if_sid>80710</if_sid>
    <regex type="pcre2">dev=(veth|br-|docker0|tap|fwbr|fwpr|fwln)</regex>
    <description>Auditd: virtual interface promiscuous mode (Docker or Proxmox, expected)</description>
  </rule>
</group>
XML
log "Rule 100786 appended"

PASS=0
R1=$(final_rule "$VETH_LINE"); R2=$(final_rule "$TAP_LINE"); R3=$(final_rule "$NIC_LINE")
if [ "$R1" = "100786" ]; then log "PASS logtest: Docker veth -> 100786 (logged only)"; PASS=$((PASS + 1)); else log "FAIL logtest: veth -> $R1"; fi
if [ "$R2" = "100786" ]; then log "PASS logtest: Proxmox tap -> 100786 (logged only)"; PASS=$((PASS + 1)); else log "FAIL logtest: tap -> $R2"; fi
if [ "$R3" = "80710" ]; then log "PASS logtest: real NIC ens18 -> 80710 (still pushes)"; PASS=$((PASS + 1)); else log "FAIL logtest: ens18 -> $R3"; fi
if [ "$PASS" -ne 3 ]; then
    restore "only $PASS of 3 logtest checks passed"
fi

if systemctl restart wazuh-manager >>"$LOG_FILE" 2>&1 && sleep 15 && systemctl is-active --quiet wazuh-manager; then
    log "wazuh-manager restarted and active"
else
    restore "manager did not come back active"
fi

log "=== Report: push limiter (read only) ==="
grep -nE '^(HOUR_CAP|DAY_CAP|DEDUP|WINDOW|REPEAT|HOLD)[A-Z_]* *=' "$DEDUP" | tee -a "$LOG_FILE"
SINCE=$(date -d '-1 hour' +%Y-%m-%dT%H:%M:%S)
SENT_HOUR=$(awk -v s="$SINCE" '$1 >= s' "$INTLOG" | grep -c 'custom-pushover-dedup: send')
log "Pushes sent in the last hour: $SENT_HOUR"
log "DONE. Log: $LOG_FILE"

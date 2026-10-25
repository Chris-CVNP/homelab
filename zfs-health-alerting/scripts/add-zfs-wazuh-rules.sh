#!/bin/bash
# ==============================================================================
# Script:   add-zfs-wazuh-rules.sh
# Author:   SteelByte
# Date:     2026-10-05
# Runs on:  VM 202 (Wazuh manager), as root
# Purpose:  Add Wazuh rules 100470 to 100479 for ZFS on the Proxmox host.
#           100470 to 100476 read the ZFS Event Daemon (zed) journal lines.
#           100477 to 100479 read the zfs-health lines written by
#           check-zfs-health.sh on the R320.
# Safety:   Backs up local_rules.xml, tests every rule with wazuh-logtest,
#           and restores the backup if any test or the restart fails.
# ==============================================================================

# ---- Variables ---------------------------------------------------------------
RULES_FILE="/var/ossec/etc/rules/local_rules.xml"
BACKUP_FILE="/root/local_rules.xml.bak-$(date +%Y%m%d-%H%M%S)"
LOG_FILE="/var/log/add-zfs-wazuh-rules.log"
LOGTEST="/var/ossec/bin/wazuh-logtest"
ID_PATTERN='id="10047[0-9]"'
STAMP="Oct  5 14:00:00 STEELBYTE-R320"
FAILS=0

# ---- Functions ---------------------------------------------------------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore_backup() {
    log "Restoring $BACKUP_FILE over $RULES_FILE"
    if cp -p "$BACKUP_FILE" "$RULES_FILE"; then
        log "Backup restored"
    else
        log "ERROR: restore failed, fix $RULES_FILE by hand from $BACKUP_FILE"
    fi
}

check_rule() {
    # $1 = expected rule ID, $2 = sample log line
    local output
    output=$(echo "$2" | "$LOGTEST" 2>&1)
    if echo "$output" | grep -q "id: '$1'"; then
        log "PASS rule $1"
    else
        log "FAIL rule $1 did not match: $2"
        FAILS=$((FAILS + 1))
    fi
}

# ---- Pre-checks --------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this script as root (sudo bash $0)"
    exit 1
fi

if [ ! -f "$RULES_FILE" ]; then
    log "ERROR: $RULES_FILE not found"
    exit 1
fi

if [ ! -x "$LOGTEST" ]; then
    log "ERROR: $LOGTEST not found or not executable"
    exit 1
fi

if grep -Eq "$ID_PATTERN" "$RULES_FILE"; then
    log "ERROR: a rule ID in 100470 to 100479 already exists, nothing changed"
    exit 1
fi

# ---- Backup ------------------------------------------------------------------
if cp -p "$RULES_FILE" "$BACKUP_FILE"; then
    log "Backup written to $BACKUP_FILE"
else
    log "ERROR: backup failed, nothing changed"
    exit 1
fi

# ---- Add the rules -----------------------------------------------------------
if cat >> "$RULES_FILE" << 'RULES_EOF'

<!-- ZFS on the Proxmox host (R320): rules 100470 to 100479 -->
<group name="zfs,proxmox,">

  <rule id="100470" level="0">
    <program_name>^zed$</program_name>
    <match>class=</match>
    <description>ZFS Event Daemon event (grouping rule)</description>
  </rule>

  <rule id="100471" level="12">
    <if_sid>100470</if_sid>
    <match>vdev_state=FAULTED|vdev_state=DEGRADED|vdev_state=UNAVAIL|vdev_state=REMOVED</match>
    <description>ZFS: a disk in the R320 pool is FAULTED, DEGRADED, UNAVAIL or REMOVED. Run zpool status now.</description>
  </rule>

  <rule id="100472" level="10" ignore="3600">
    <if_sid>100470</if_sid>
    <regex>class=checksum\s|class=io\s|class=data\s|class=io_failure\s</regex>
    <description>ZFS: read, write or checksum error reported on the R320 pool. Run zpool status.</description>
  </rule>

  <rule id="100473" level="3">
    <if_sid>100470</if_sid>
    <match>class=scrub_start</match>
    <description>ZFS: scrub started on the R320 pool</description>
  </rule>

  <rule id="100474" level="3">
    <if_sid>100470</if_sid>
    <match>class=scrub_finish</match>
    <description>ZFS: scrub finished on the R320 pool</description>
  </rule>

  <rule id="100475" level="10">
    <if_sid>100470</if_sid>
    <match>class=resilver_start</match>
    <description>ZFS: resilver (rebuild) started on the R320 pool</description>
  </rule>

  <rule id="100476" level="10">
    <if_sid>100470</if_sid>
    <match>class=resilver_finish</match>
    <description>ZFS: resilver (rebuild) finished on the R320 pool. Check zpool status for errors.</description>
  </rule>

  <rule id="100477" level="12" ignore="21600">
    <program_name>^zfs-health$</program_name>
    <match>status=PROBLEM</match>
    <description>ZFS health check: R320 pool is not healthy (state, error counters, data errors or scrub errors). Run zpool status.</description>
  </rule>

  <rule id="100478" level="3">
    <program_name>^zfs-health$</program_name>
    <match>status=OK</match>
    <description>ZFS health check: R320 pool healthy</description>
  </rule>

  <rule id="100479" level="10" ignore="86400">
    <program_name>^zfs-health$</program_name>
    <match>status=SCRUB_OVERDUE</match>
    <description>ZFS health check: last scrub on the R320 pool is overdue or its date could not be read</description>
  </rule>

</group>
RULES_EOF
then
    log "Rules 100470 to 100479 appended to $RULES_FILE"
else
    log "ERROR: could not write to $RULES_FILE"
    restore_backup
    exit 1
fi

# ---- Test every alerting rule with wazuh-logtest -----------------------------
log "Running wazuh-logtest checks"
check_rule 100471 "$STAMP zed[100]: eid=90 class=statechange pool='rpool' vdev=scsi-XXXXXXXXXXXXXXXX-part3 vdev_state=FAULTED"
check_rule 100471 "$STAMP zed[100]: eid=91 class=statechange pool='rpool' vdev=scsi-XXXXXXXXXXXXXXXX-part3 vdev_state=DEGRADED"
check_rule 100472 "$STAMP zed[100]: eid=92 class=checksum pool='rpool' vdev=scsi-XXXXXXXXXXXXXXXX-part3 algorithm=fletcher4 size=4096 offset=8192 priority=0 err=52 flags=0x1808b0"
check_rule 100472 "$STAMP zed[100]: eid=93 class=io pool='rpool' vdev=scsi-XXXXXXXXXXXXXXXX-part3 size=4096 offset=8192 priority=0 err=5 flags=0x1808b0"
check_rule 100473 "$STAMP zed[100]: eid=94 class=scrub_start pool='rpool'"
check_rule 100474 "$STAMP zed[100]: eid=95 class=scrub_finish pool='rpool'"
check_rule 100475 "$STAMP zed[100]: eid=96 class=resilver_start pool='rpool'"
check_rule 100476 "$STAMP zed[100]: eid=97 class=resilver_finish pool='rpool'"
check_rule 100477 "$STAMP zfs-health: status=PROBLEM pool=rpool health=DEGRADED counters=3 data=clean scrub_bad=0 scrub_age_days=22"
check_rule 100478 "$STAMP zfs-health: status=OK pool=rpool health=ONLINE counters=0 data=clean scrub_bad=0 scrub_age_days=22"
check_rule 100479 "$STAMP zfs-health: status=SCRUB_OVERDUE pool=rpool health=ONLINE counters=0 data=clean scrub_bad=0 scrub_age_days=40"

if [ "$FAILS" -gt 0 ]; then
    log "ERROR: $FAILS logtest check(s) failed"
    restore_backup
    exit 1
else
    log "All 11 logtest checks passed"
fi

# ---- Restart the manager -----------------------------------------------------
log "Restarting wazuh-manager"
if systemctl restart wazuh-manager && systemctl is-active --quiet wazuh-manager; then
    log "wazuh-manager is active, rules 100470 to 100479 are live"
else
    log "ERROR: wazuh-manager did not come back up"
    restore_backup
    if systemctl restart wazuh-manager; then
        log "wazuh-manager restarted on the restored rules"
    else
        log "ERROR: wazuh-manager still down, check journalctl -u wazuh-manager"
    fi
    exit 1
fi

log "Done. Backup kept at $BACKUP_FILE"
exit 0

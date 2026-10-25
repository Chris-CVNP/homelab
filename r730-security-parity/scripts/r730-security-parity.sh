#!/bin/bash
# ==============================================================================
# Script:   r730-security-parity.sh
# Author:   SteelByte
# Date:     2026-10-15
# Runs on:  R730 (****-hv01), as root
# Purpose:  Bring the R730 Proxmox host to the same security monitoring as the
#           R320: Wazuh agent (pinned [version], held), the R320's agent monitoring
#           blocks (minus the honeypot log), iDRAC event log check, ZFS health
#           timer, service-account audit rules, net-tools, and the Proxmox
#           Pushover notification setup copied from the R320.
# Input:    /root/r320-parity.tgz (made on the R320, copied here with scp -3)
# ==============================================================================

# ---- Variables ---------------------------------------------------------------
AGENT_NAME="STEELBYTE-R730"
MANAGER="10.10.50.202"
AGENT_VER="[version]"
NODE="$(hostname)"
BUNDLE="/root/r320-parity.tgz"
SRC="/root/r320-parity"
STAMP="$(date +%Y%m%d-%H%M%S)"
BK="/root/r730-parity-backup-$STAMP"
LOG="/var/log/r730-security-parity.log"
CONF="/var/ossec/etc/ossec.conf"
export DEBIAN_FRONTEND=noninteractive

# ---- Functions ---------------------------------------------------------------
log()  { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }
fail() { log "FAIL $*"; log "backups in $BK"; exit 1; }

# ---- Pre-checks --------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then echo "run as root"; exit 1; fi
log "=== R730 security parity started on $NODE ==="
if [ "$NODE" != "****-hv01" ]; then fail "this is $NODE, not ****-hv01"; fi
if [ ! -f "$BUNDLE" ]; then fail "$BUNDLE not found"; fi
for p in **** ****; do
  if timeout 5 bash -c "echo > /dev/tcp/$MANAGER/$p" 2>/dev/null; then log "manager port $p reachable"; else fail "cannot reach $MANAGER:$p"; fi
done
mkdir -p "$BK" "$SRC" && chmod 700 "$BK" "$SRC"
if tar xzf "$BUNDLE" -C "$SRC"; then log "R320 files unpacked to $SRC"; else fail "unpack $BUNDLE"; fi
for f in usr/local/sbin/check-idrac-sel.sh usr/local/sbin/check-zfs-health.sh etc/systemd/system/zfs-health-check.service etc/systemd/system/zfs-health-check.timer etc/audit/rules.d/70-service-shell.rules etc/pve/notifications.cfg etc/pve/priv/notifications.cfg; do
  if [ ! -s "$SRC/$f" ]; then fail "missing from bundle: $f"; fi
done

# ---- 1. Packages -------------------------------------------------------------
if apt-get update -qq >/dev/null 2>&1 && apt-get install -y -qq auditd net-tools gnupg apt-transport-https curl >/dev/null 2>&1; then log "auditd, net-tools installed"; else fail "package install"; fi

# ---- 2. Wazuh agent (same method as the R320, pinned and held) ----------------
if dpkg -s wazuh-agent >/dev/null 2>&1; then fail "wazuh-agent is already installed; stopping so nothing is overwritten"; fi
curl -s https://packages.wazuh.com/key/GPG-KEY-WAZUH | gpg --no-default-keyring --keyring gnupg-ring:/usr/share/keyrings/wazuh.gpg --import >/dev/null 2>&1 && chmod 644 /usr/share/keyrings/wazuh.gpg || fail "Wazuh GPG key"
echo "deb [signed-by=/usr/share/keyrings/wazuh.gpg] https://packages.wazuh.com/4.x/apt/ stable main" > /etc/apt/sources.list.d/wazuh.list
apt-get update -qq >/dev/null 2>&1 || fail "apt update with Wazuh repo"
if [ -s "$SRC/var/ossec/etc/authd.pass" ]; then HAVEPASS=1; else HAVEPASS=0; fi
if WAZUH_MANAGER="$MANAGER" WAZUH_AGENT_NAME="$AGENT_NAME" apt-get install -y -qq wazuh-agent="$AGENT_VER" >/dev/null 2>&1; then log "wazuh-agent $AGENT_VER installed"; else fail "wazuh-agent install"; fi
apt-mark hold wazuh-agent >/dev/null && log "wazuh-agent held"
if [ "$HAVEPASS" = 1 ]; then install -o root -g wazuh -m 640 "$SRC/var/ossec/etc/authd.pass" /var/ossec/etc/authd.pass; log "enrollment password file copied from the R320 (not printed)"; fi
cp -a "$CONF" "$BK/ossec.conf.installed"

# ---- 3. Agent monitoring blocks copied from the R320 --------------------------
cat >> "$CONF" <<XML

<!-- Added $STAMP by r730-security-parity.sh: same monitoring as the R320 agent. -->
<ossec_config>
  <syscheck>
    <directories check_all="yes" realtime="yes">/etc/pve</directories>
    <ignore type="sregex">^/etc/pve/nodes/$NODE/lrm_status</ignore>
    <ignore type="sregex">^/etc/pve/.version\$|^/etc/pve/.vmlist\$|^/etc/pve/.rrd\$|^/etc/pve/.clusterlog\$|^/etc/pve/.members\$</ignore>
    <directories realtime="yes">/root/.ssh,/home/*/.ssh</directories>
    <directories realtime="yes">/etc/ssh,/etc/cron.d,/etc/cron.daily,/etc/cron.hourly,/var/spool/cron,/etc/systemd/system</directories>
  </syscheck>
  <localfile>
    <log_format>command</log_format>
    <command>/usr/local/sbin/check-idrac-sel.sh</command>
    <alias>idrac-sel</alias>
    <frequency>300</frequency>
  </localfile>
  <localfile>
    <log_format>command</log_format>
    <command>awk -v n="\$(nproc)" '{ printf "%d\\n", \$3 * 100 / n }' /proc/loadavg</command>
    <alias>cpu-load15</alias>
    <frequency>300</frequency>
  </localfile>
  <localfile>
    <log_format>audit</log_format>
    <location>/var/log/audit/audit.log</location>
  </localfile>
</ossec_config>
XML
for want in journald /var/log/dpkg.log /var/ossec/logs/active-responses.log; do
  if ! grep -q "<location>$want</location>" "$CONF"; then
    if [ "$want" = journald ]; then fmt=journald; else fmt=syslog; fi
    printf '<ossec_config>\n  <localfile>\n    <log_format>%s</log_format>\n    <location>%s</location>\n  </localfile>\n</ossec_config>\n' "$fmt" "$want" >> "$CONF"
    log "added log source $want"
  fi
done
log "agent monitoring blocks added"

# ---- 4. iDRAC event log check, ZFS health timer, audit rules ------------------
install -o root -g root -m 750 "$SRC/usr/local/sbin/check-idrac-sel.sh" /usr/local/sbin/check-idrac-sel.sh
mkdir -p /var/lib/idrac-sel-watch
sed 's/^# Runs on:  R320 (Proxmox host)/# Runs on:  R320 and R730 (Proxmox hosts)/' "$SRC/usr/local/sbin/check-zfs-health.sh" > /usr/local/sbin/check-zfs-health.sh && chmod 750 /usr/local/sbin/check-zfs-health.sh
install -m 644 "$SRC/etc/systemd/system/zfs-health-check.service" "$SRC/etc/systemd/system/zfs-health-check.timer" /etc/systemd/system/
install -m 640 "$SRC/etc/audit/rules.d/70-service-shell.rules" /etc/audit/rules.d/70-service-shell.rules
systemctl daemon-reload
systemctl enable --now auditd >/dev/null 2>&1
if augenrules --load >/dev/null 2>&1 && auditctl -l | grep -q audit-wazuh-c; then log "audit rules loaded"; else fail "audit rules did not load"; fi
if systemctl enable --now zfs-health-check.timer >/dev/null 2>&1; then log "zfs-health-check.timer enabled"; else fail "zfs timer"; fi
if /usr/local/sbin/check-idrac-sel.sh | grep -q '^sel-usage'; then log "iDRAC event log check works"; else fail "iDRAC event log check"; fi

# ---- 5. Start the agent and verify ------------------------------------------
systemctl daemon-reload; systemctl enable wazuh-agent >/dev/null 2>&1; systemctl restart wazuh-agent
OK=0
for i in $(seq 1 24); do
  if grep -q "Connected to the server" /var/ossec/logs/ossec.log 2>/dev/null; then OK=1; break; fi
  sleep 5
done
if grep -E "ERROR|CRITICAL" /var/ossec/logs/ossec.log | grep -viE "authd.pass|Unable to read file" | tail -5 | tee -a "$LOG" | grep -q .; then log "WARN agent logged errors above"; fi
if [ "$OK" = 1 ]; then log "agent $AGENT_NAME connected to $MANAGER"; else cp -a "$BK/ossec.conf.installed" "$CONF"; systemctl restart wazuh-agent; fail "agent did not connect; restored the installed ossec.conf"; fi
/usr/local/sbin/check-zfs-health.sh | tee -a "$LOG"

# ---- 6. Proxmox Pushover notifications (copied from the R320, not printed) -----
for f in notifications.cfg priv/notifications.cfg; do
  if [ -f "/etc/pve/$f" ]; then cp -a "/etc/pve/$f" "$BK/$(echo "$f" | tr / _)"; fi
  cp "$SRC/etc/pve/$f" "/etc/pve/$f" || fail "copy /etc/pve/$f"
done
if pvesh get /cluster/notifications/endpoints/webhook --output-format json 2>/dev/null | grep -q '"name":"Pushover"'; then log "Pushover webhook present"; else fail "Pushover webhook not read back"; fi
if pvesh create /cluster/notifications/targets/Pushover/test >/dev/null 2>&1; then log "Pushover test sent, check your phone"; else log "WARN Pushover test send failed"; fi

# ---- Done --------------------------------------------------------------------
rm -rf "$SRC" "$BUNDLE"; log "copied R320 files and bundle removed"
log "--- summary"
for s in wazuh-agent auditd fail2ban pve-firewall zfs-health-check.timer; do log "$s $(systemctl is-active $s)"; done
log "wazuh-agent $(dpkg-query -W -f='${Version}' wazuh-agent), held: $(apt-mark showhold | grep -c wazuh-agent)"
log "RESULT: R730 SECURITY PARITY APPLIED"
exit 0

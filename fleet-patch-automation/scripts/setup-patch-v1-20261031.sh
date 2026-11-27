#!/bin/bash
#
# Script:   setup-patch-v1-20261031.sh
# Author:   SteelByte
# Date:     2026-10-31
# Purpose:  Stage 2A: nightly security updates, reboot policy and a daily
#           patch report to Wazuh on one Debian/Ubuntu guest.
#             auto    reboot right after the nightly run when an update
#                     needs it (VM 200, VM 201, CT 240)
#             report  never reboot automatically, report instead
#                     (VM 202 Wazuh, VM 203 FreePBX)
#             idle    reboot only when the rip pipeline is idle (VM 204)
#             relay   on the R320: relay CT 240's report to the host's
#                     Wazuh agent (CT 240 has none)
#           1. FreePBX check: Debian sources must name bookworm, not stable.
#           2. unattended-upgrades installed and turned on.
#           3. Reboot policy in /etc/apt/apt.conf.d/52homelab-unattended
#              (Debian's own 50unattended-upgrades is left untouched).
#           4. Nightly run moved to 03:30 (plus up to 15 min random delay).
#           5. patch-report.sh daily at 07:30 (and reboot-if-idle.sh at
#              04:30 in idle mode).
#           6. Wazuh reads /var/log/homelab-patch/patch.json (agent, or the
#              manager on VM 202).
#           7. Test run of the report. Every changed file is backed up to
#              /var/backups/homelab-patch first.
# Usage:    sudo bash setup-patch-v1-20261031.sh auto|report|idle [--no-agent]
#           bash setup-patch-v1-20261031.sh relay 240        (on the R320)
#

# ---------------- Variables ----------------
MODE="${1:-}"
OPT="${2:-}"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
REPORT_SRC="$SRC_DIR/patch-report-v1-20261031.sh"
IDLE_SRC="$SRC_DIR/reboot-if-idle-v1-20261031.sh"
REPORT_BIN="/usr/local/sbin/patch-report.sh"
IDLE_BIN="/usr/local/sbin/reboot-if-idle.sh"
RELAY_BIN="/usr/local/sbin/patch-relay.sh"
APT_CONF="/etc/apt/apt.conf.d/52homelab-unattended"
TIMER_DROPIN="/etc/systemd/system/apt-daily-upgrade.timer.d/50-homelab.conf"
MODE_FILE="/etc/homelab-patch/mode"
EVENT_FILE="/var/log/homelab-patch/patch.json"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
UNIT_DIR="/etc/systemd/system"
STAMP="$(date '+%Y%m%d-%H%M%S')"
BACKUP_DIR="/var/backups/homelab-patch"
LOG_FILE="/var/log/setup-patch.log"
export DEBIAN_FRONTEND=noninteractive

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

# Backups go to $BACKUP_DIR, never next to the file: apt warns about any
# extra file in apt.conf.d, and systemd drop-in folders should hold .conf only.
bak_path() {
    echo "$BACKUP_DIR/$(echo "$1" | tr '/' '_').bak-$STAMP"
}

backup() {
    mkdir -p "$BACKUP_DIR"
    [ -f "$1" ] && cp -p "$1" "$(bak_path "$1")"
    return 0
}

restore() {
    if [ -f "$(bak_path "$1")" ]; then cp -p "$(bak_path "$1")" "$1"; else rm -f "$1"; fi
}

# Point the local Wazuh agent (or the manager on VM 202) at the event file.
wazuh_localfile() {
    local svc
    if systemctl list-unit-files wazuh-manager.service 2>/dev/null | grep -q wazuh-manager; then
        svc="wazuh-manager"
    elif systemctl list-unit-files wazuh-agent.service 2>/dev/null | grep -q wazuh-agent; then
        svc="wazuh-agent"
    else
        log "WARN 6: no Wazuh agent or manager here, events stay in $EVENT_FILE"
        return 0
    fi
    if grep -qF "$EVENT_FILE" "$OSSEC_CONF"; then
        log "OK 6: $svc already reads $EVENT_FILE"
        return 0
    fi
    backup "$OSSEC_CONF"
    python3 - "$OSSEC_CONF" "$EVENT_FILE" <<'PY' || fail "could not add the localfile block to $OSSEC_CONF"
import sys
path, event = sys.argv[1], sys.argv[2]
text = open(path).read()
block = "  <localfile>\n    <log_format>json</log_format>\n    <location>" + event + "</location>\n  </localfile>\n"
i = text.rfind("</ossec_config>")
if i < 0:
    sys.exit(2)
open(path, "w").write(text[:i] + block + text[i:])
PY
    systemctl restart "$svc"
    sleep 8
    if [ "$(grep -cF "$EVENT_FILE" "$OSSEC_CONF")" -eq 1 ] && systemctl is-active --quiet "$svc"; then
        log "OK 6: $svc reads $EVENT_FILE and is active (backup $(bak_path "$OSSEC_CONF"))"
    else
        restore "$OSSEC_CONF"
        systemctl restart "$svc"
        fail "$svc did not come back with the new localfile, $OSSEC_CONF restored"
    fi
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root (sudo)."
    exit 1
fi
case "$MODE" in
    auto|report|idle|relay) ;;
    *) echo "Usage: $0 auto|report|idle [--no-agent]  |  $0 relay CTID"; exit 1 ;;
esac
mkdir -p "$(dirname "$EVENT_FILE")" "$(dirname "$MODE_FILE")"
touch "$EVENT_FILE"; chmod 640 "$EVENT_FILE"

# ---------------- Relay mode (R320) ----------------
if [ "$MODE" = "relay" ]; then
    CT="$OPT"
    printf '%s' "$CT" | grep -qE '^[0-9]+$' || fail "relay needs a container ID"
    pct exec "$CT" -- test -x "$REPORT_BIN" || fail "CT $CT has no $REPORT_BIN yet; run this script in CT $CT first (auto --no-agent)"
    cat > "$RELAY_BIN" <<EOF2
#!/bin/bash
# Relays CT $CT's daily patch report to this host's Wazuh agent (SteelByte, 2026-10-31).
LINE="\$(pct exec $CT -- $REPORT_BIN --print 2>/dev/null)"
if [ -n "\$LINE" ]; then
    printf '%s\n' "\$LINE" >> $EVENT_FILE
else
    printf '{"homelab_patch":{"host":"CT$CT","status":"stale","mode":"auto","upgraded":0,"pending":0,"detail":"could not get a patch report from CT $CT"}}\n' >> $EVENT_FILE
fi
EOF2
    chmod 750 "$RELAY_BIN"
    cat > "$UNIT_DIR/patch-relay.service" <<EOF2
[Unit]
Description=Relay CT $CT patch report to Wazuh

[Service]
Type=oneshot
ExecStart=$RELAY_BIN
EOF2
    cat > "$UNIT_DIR/patch-relay.timer" <<'EOF2'
[Unit]
Description=Daily CT patch report relay at 07:40

[Timer]
OnCalendar=*-*-* 07:40:00
Persistent=true

[Install]
WantedBy=timers.target
EOF2
    systemctl daemon-reload
    systemctl enable --now patch-relay.timer > /dev/null 2>&1 || fail "patch-relay.timer did not start"
    wazuh_localfile
    "$RELAY_BIN"
    log "OK 7: test relay: $(tail -n 1 "$EVENT_FILE")"
    log "DONE: CT $CT reports relayed daily at 07:40."
    exit 0
fi

# ---------------- 1. FreePBX check ----------------
if dpkg -l freepbx17 2>/dev/null | grep -q '^ii\|^hi'; then
    BAD="$(python3 - <<'PY'
import glob, re
bad = []
files = ["/etc/apt/sources.list"] + glob.glob("/etc/apt/sources.list.d/*.list") + glob.glob("/etc/apt/sources.list.d/*.sources")
for f in files:
    try:
        text = open(f).read()
    except OSError:
        continue
    if f.endswith(".sources"):
        for stanza in re.split(r"\n\s*\n", text):
            uris = re.search(r"(?im)^URIs:\s*(.+)$", stanza)
            suites = re.search(r"(?im)^Suites:\s*(.+)$", stanza)
            if uris and suites and "debian.org" in uris.group(1) and re.search(r"\bstable\b", suites.group(1)):
                bad.append(f)
    else:
        for line in text.splitlines():
            p = line.split()
            if len(p) >= 3 and p[0].startswith("deb") and "debian.org" in line and re.match(r"stable(-|$)", p[-2] if p[1].startswith("[") and len(p) > 3 else p[2]):
                bad.append(f)
print(" ".join(sorted(set(bad))))
PY
)"
    if [ -n "$BAD" ]; then
        fail "FreePBX: Debian sources use 'stable' instead of 'bookworm' in: $BAD. Nothing was changed."
    fi
    log "OK 1: FreePBX found; Debian sources name the release, not 'stable'"
fi

# ---------------- 2. unattended-upgrades ----------------
if ! dpkg -l unattended-upgrades 2>/dev/null | grep -q '^ii'; then
    apt-get update -q > /dev/null 2>&1
    apt-get install -y -q unattended-upgrades > /dev/null 2>&1 || fail "unattended-upgrades install failed"
fi
if [ "$(apt-config dump APT::Periodic::Unattended-Upgrade | grep -c '"1"')" -eq 0 ] \
   || [ "$(apt-config dump APT::Periodic::Update-Package-Lists | grep -c '"1"')" -eq 0 ]; then
    backup /etc/apt/apt.conf.d/20auto-upgrades
    printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades
fi
log "OK 2: unattended-upgrades $(dpkg-query -W -f='${Version}' unattended-upgrades) installed and turned on"

# ---------------- 3. Reboot policy ----------------
backup "$APT_CONF"
if [ "$MODE" = "auto" ]; then
    cat > "$APT_CONF" <<'EOF2'
// SteelByte 2026-10-31: reboot right after the 03:30 nightly run when an update needs it.
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-WithUsers "true";
Unattended-Upgrade::Automatic-Reboot-Time "now";
EOF2
    WANT='"true"'
else
    cat > "$APT_CONF" <<'EOF2'
// SteelByte 2026-10-31: never reboot automatically here; patch-report.sh reports instead.
Unattended-Upgrade::Automatic-Reboot "false";
EOF2
    WANT='"false"'
fi
if ! apt-config dump Unattended-Upgrade::Automatic-Reboot | grep -q "Automatic-Reboot $WANT"; then
    restore "$APT_CONF"
    fail "apt does not show Automatic-Reboot $WANT after writing $APT_CONF; restored"
fi
echo "$MODE" > "$MODE_FILE"
log "OK 3: reboot policy '$MODE' ($APT_CONF, apt reads Automatic-Reboot $WANT)"

# ---------------- 4. Nightly run at 03:30 ----------------
mkdir -p "$(dirname "$TIMER_DROPIN")"
backup "$TIMER_DROPIN"
cat > "$TIMER_DROPIN" <<'EOF2'
# SteelByte 2026-10-31: run nightly security updates at 03:30 (up to 15 min random delay)
[Timer]
OnCalendar=
OnCalendar=*-*-* 03:30:00
RandomizedDelaySec=15m
EOF2
systemctl daemon-reload
systemctl restart apt-daily-upgrade.timer
if ! systemctl show apt-daily-upgrade.timer -p TimersCalendar | grep -q '03:30:00'; then
    restore "$TIMER_DROPIN"
    systemctl daemon-reload
    fail "apt-daily-upgrade.timer did not take the 03:30 schedule; restored"
fi
log "OK 4: nightly update run at 03:30, next: $(systemctl list-timers apt-daily-upgrade.timer --no-pager | sed -n 2p | awk '{print $1, $2, $3, $4}')"

# ---------------- 5. Report (and idle reboot) ----------------
[ -s "$REPORT_SRC" ] || fail "$REPORT_SRC is missing"
bash -n "$REPORT_SRC" || fail "$REPORT_SRC has a syntax error"
install -m 750 -o root -g root "$REPORT_SRC" "$REPORT_BIN"
cat > "$UNIT_DIR/patch-report.service" <<EOF2
[Unit]
Description=Daily patch report to Wazuh

[Service]
Type=oneshot
ExecStart=$REPORT_BIN
EOF2
cat > "$UNIT_DIR/patch-report.timer" <<'EOF2'
[Unit]
Description=Daily patch report at 07:30

[Timer]
OnCalendar=*-*-* 07:30:00
Persistent=true

[Install]
WantedBy=timers.target
EOF2
if [ "$MODE" = "idle" ]; then
    [ -s "$IDLE_SRC" ] || fail "$IDLE_SRC is missing"
    install -m 750 -o root -g root "$IDLE_SRC" "$IDLE_BIN"
    cat > "$UNIT_DIR/reboot-if-idle.service" <<EOF2
[Unit]
Description=Reboot after updates only when the rip pipeline is idle

[Service]
Type=oneshot
ExecStart=$IDLE_BIN
EOF2
    cat > "$UNIT_DIR/reboot-if-idle.timer" <<'EOF2'
[Unit]
Description=Nightly idle-reboot check at 04:30

[Timer]
OnCalendar=*-*-* 04:30:00

[Install]
WantedBy=timers.target
EOF2
fi
systemctl daemon-reload
systemctl enable --now patch-report.timer > /dev/null 2>&1 || fail "patch-report.timer did not start"
if [ "$MODE" = "idle" ]; then
    systemctl enable --now reboot-if-idle.timer > /dev/null 2>&1 || fail "reboot-if-idle.timer did not start"
    log "OK 5: patch-report.timer 07:30 and reboot-if-idle.timer 04:30; idle check now: $("$IDLE_BIN" --dry-run | tail -n 1 | cut -c 21-)"
else
    log "OK 5: patch-report.timer daily at 07:30"
fi

# ---------------- 6. Wazuh ----------------
if [ "$OPT" = "--no-agent" ]; then
    log "OK 6: --no-agent: the R320 relays this report (setup-patch relay)"
else
    wazuh_localfile
fi

# ---------------- 7. Test ----------------
if [ "$OPT" = "--no-agent" ]; then
    log "OK 7: test report: $("$REPORT_BIN" --print)"
else
    "$REPORT_BIN"
    log "OK 7: test report written: $(tail -n 1 "$EVENT_FILE")"
fi
log "DONE: $(hostname) set to '$MODE'."
exit 0

#!/bin/bash
#
# Script:   r730-firewall.sh
# Author:   SteelByte
# Date:     2026-10-10
# Purpose:  Replace the Proxmox firewall rules on the R730, which still allow
#           only the old 192.168.0.x network, with rules for the current
#           networks, and turn the firewall back on with a safety net.
# Usage:    Run as root on the R730 (steelbyte-hv01):
#             bash r730-firewall.sh show            read-only: current state
#             bash r730-firewall.sh apply office    whole office network (B)
#             bash r730-firewall.sh apply named     named machines only (A)
#             bash r730-firewall.sh confirm         run from a NEW session
#             bash r730-firewall.sh revert          stop and restore by hand
# Notes:    apply backs up both rule files, writes the new ones, has Proxmox
#           compile them, and refuses to go on if the expected allow rules
#           are not in the compiled result. That check matters because
#           Proxmox silently skips a rule line it cannot parse. It then starts the firewall and
#           arms a timer. If 'confirm' is not run from a NEW login within the
#           time limit, the timer stops the firewall and restores the old
#           files by itself. A session that was already open proves nothing,
#           because established connections are always allowed, so confirm
#           refuses to run from a session older than the firewall start.
#           'named' mode needs the laptop's fixed address in LAPTOP_IP.
#           Published copy: the two management ports are read from a local
#           file that is not in the repository. See r730-site.conf.example.
#

# ---------------- Variables ----------------
EXPECTED_HOST="${EXPECTED_HOST:-steelbyte-hv01}"
CLUSTER_FW="${CLUSTER_FW:-/etc/pve/firewall/cluster.fw}"
HOST_FW="${HOST_FW:-/etc/pve/nodes/$(hostname)/host.fw}"
BACKUP_DIR="${BACKUP_DIR:-/root/fw-backup-2026-10-10}"
LOG_FILE="${LOG_FILE:-/var/log/r730-firewall.log}"
STATE_DIR="${STATE_DIR:-/root/fw-change}"
REVERT_SECS="${REVERT_SECS:-300}"
SITE_CONF="${SITE_CONF:-/root/r730-site.conf}"
if [ -f "$SITE_CONF" ]; then
    . "$SITE_CONF"
fi
SSH_PORT="${SSH_PORT:-}"
GUI_PORT="${GUI_PORT:-}"
OFFICE_NET="10.10.65.0/24"
DESKTOP_IP="10.10.65.11"
LAPTOP_IP="${LAPTOP_IP:-}"
WG_LAPTOP_IP="10.10.55.2"
WG_PHONE_IP="10.10.55.4"
R320_IP="10.10.50.10"
ACTION="$1"
MODE="$2"
SOURCES=""

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# Build the list of allowed sources as "address|label" for the chosen mode.
set_sources() {
    if [ "$1" = "office" ]; then
        SOURCES="$OFFICE_NET|the office network
$WG_LAPTOP_IP|the laptop over WireGuard
$WG_PHONE_IP|the phone over WireGuard
$R320_IP|the R320"
    elif [ "$1" = "named" ]; then
        if [ -z "$LAPTOP_IP" ]; then
            log "ERROR: named mode needs the laptop's fixed address. Run: LAPTOP_IP=10.10.65.x bash $0 apply named"
            return 1
        fi
        SOURCES="$DESKTOP_IP|the desktop
$LAPTOP_IP|the laptop
$WG_LAPTOP_IP|the laptop over WireGuard
$WG_PHONE_IP|the phone over WireGuard
$R320_IP|the R320"
    else
        log "ERROR: mode must be 'office' or 'named'."
        return 1
    fi
    return 0
}

# Write the two new rule files into directory $1.
render() {
    local dir="$1"
    {
        echo "[OPTIONS]"
        echo ""
        echo "enable: 1"
        echo "policy_forward: DROP"
        echo ""
        echo "[RULES]"
        echo ""
        echo "IN ACCEPT -p icmp -log nolog"
        echo ""
    } > "$dir/cluster.fw"
    {
        echo "[OPTIONS]"
        echo ""
        echo "log_level_in: info"
        echo "tcp_flags_log_level: info"
        echo ""
        echo "[RULES]"
        echo ""
        echo "IN ACCEPT -p icmp -log nolog # Ping"
        echo "$SOURCES" | while IFS='|' read -r SRC LABEL; do
            echo "IN ACCEPT -source $SRC -p tcp -dport $SSH_PORT -log info # SSH from $LABEL"
            echo "IN ACCEPT -source $SRC -p tcp -dport $GUI_PORT -log info # Web UI from $LABEL"
        done
        echo "IN DROP -log info # Log inbound drops"
        echo ""
    } > "$dir/host.fw"
}

restore_files() {
    if cp "$BACKUP_DIR/cluster.fw" "$CLUSTER_FW" && cp "$BACKUP_DIR/host.fw" "$HOST_FW"; then
        log "OK: old rule files restored from $BACKUP_DIR"
        return 0
    fi
    log "ERROR: could not restore the old rule files from $BACKUP_DIR"
    return 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi

if [ -z "$SSH_PORT" ] || [ -z "$GUI_PORT" ]; then
    echo "ERROR: SSH_PORT and GUI_PORT must be set in $SITE_CONF. See r730-site.conf.example. Nothing was changed."
    exit 1
fi

# ---------------- Show ----------------
if [ "$ACTION" = "show" ]; then
    echo "== firewall status"; pve-firewall status
    echo "== starts at boot"; systemctl is-enabled pve-firewall 2>&1
    echo "== local network"; pve-firewall localnet 2>&1 | head -n 6
    echo "== cluster.fw"; cat "$CLUSTER_FW" 2>/dev/null || echo "none"
    echo "== host.fw"; cat "$HOST_FW" 2>/dev/null || echo "none"
    echo "== web interface service"; systemctl is-active pveproxy pvedaemon 2>&1 | paste -sd' '
    echo "== listening"; ss -tlnH | awk '{print $4}' | grep -E ":($SSH_PORT|$GUI_PORT)\$" | sort -u
    echo "== pveproxy settings"; grep -vE '^\s*(#|$)' /etc/default/pveproxy 2>/dev/null || echo "none set"
    exit 0

# ---------------- Render only (used for testing) ----------------
elif [ "$ACTION" = "render" ]; then
    if ! set_sources "$MODE"; then
        exit 1
    fi
    if [ -z "$3" ] || [ ! -d "$3" ]; then
        echo "Usage: bash $0 render office|named DIRECTORY"
        exit 1
    fi
    render "$3"
    exit 0

# ---------------- Apply ----------------
elif [ "$ACTION" = "apply" ]; then
    if ! set_sources "$MODE"; then
        exit 1
    fi
    if [ ! -f "$CLUSTER_FW" ] || [ ! -f "$HOST_FW" ]; then
        log "ERROR: a rule file is missing ($CLUSTER_FW or $HOST_FW). Nothing was changed."
        exit 1
    fi
    if [ -f "$STATE_DIR/armed" ]; then
        log "ERROR: a change is already waiting for confirm. Run confirm or revert first."
        exit 1
    fi
    mkdir -p "$BACKUP_DIR" "$STATE_DIR"
    if [ ! -f "$BACKUP_DIR/cluster.fw" ]; then
        if cp "$CLUSTER_FW" "$BACKUP_DIR/cluster.fw" && cp "$HOST_FW" "$BACKUP_DIR/host.fw"; then
            log "OK: saved both rule files to $BACKUP_DIR"
        else
            log "ERROR: could not back up the rule files. Nothing was changed."
            exit 1
        fi
    else
        log "OK: keeping the existing backup in $BACKUP_DIR (first run's copy of the old files)."
    fi
    NEW_DIR=$(mktemp -d /tmp/fw-new.XXXXXX)
    render "$NEW_DIR"
    log "Changes to cluster.fw:"
    diff "$CLUSTER_FW" "$NEW_DIR/cluster.fw" | tee -a "$LOG_FILE"
    log "Changes to host.fw:"
    diff "$HOST_FW" "$NEW_DIR/host.fw" | tee -a "$LOG_FILE"
    if cp "$NEW_DIR/cluster.fw" "$CLUSTER_FW" && cp "$NEW_DIR/host.fw" "$HOST_FW"; then
        log "OK: new rule files installed."
    else
        log "ERROR: could not write the new rule files."
        restore_files
        exit 1
    fi
    # Gate: Proxmox must compile the files, and every allow rule must be in the result.
    if ! pve-firewall compile > "$STATE_DIR/compile.out" 2>&1; then
        log "ERROR: Proxmox could not compile the new rules. See $STATE_DIR/compile.out"
        restore_files
        exit 1
    fi
    MISSING=0
    while IFS='|' read -r SRC LABEL; do
        for PORT in "$SSH_PORT" "$GUI_PORT"; do
            if ! grep -F -- "-s $SRC " "$STATE_DIR/compile.out" | grep -qF -- "--dport $PORT -j RETURN"; then
                log "ERROR: no compiled rule allows $SRC to port $PORT."
                MISSING=1
            fi
        done
    done <<EOF
$SOURCES
EOF
    if ! grep -F -- "PVEFW-HOST-IN" "$STATE_DIR/compile.out" | grep -qF -- "-j DROP"; then
        log "ERROR: the compiled rules have no final drop rule."
        MISSING=1
    fi
    if [ "$MISSING" -ne 0 ]; then
        restore_files
        log "Nothing was started. The firewall is still stopped."
        exit 1
    fi
    log "OK: Proxmox compiled the rules and every expected allow rule is present."
    rm -f "$STATE_DIR/confirmed"
    date +%s > "$STATE_DIR/armed"
    setsid nohup bash "$0" revert-timer > /dev/null 2>&1 < /dev/null &
    if pve-firewall start; then
        log "OK: firewall started. Safety timer armed for $REVERT_SECS seconds."
    else
        log "ERROR: the firewall did not start."
        rm -f "$STATE_DIR/armed"
        restore_files
        exit 1
    fi
    pve-firewall status | tee -a "$LOG_FILE"
    log "NEXT: within $REVERT_SECS seconds, open a NEW window, log in to this server again, and run: bash $0 confirm"
    log "If you cannot log in, do nothing. The timer stops the firewall and restores the old files by itself."
    exit 0

# ---------------- Safety timer (started by apply) ----------------
elif [ "$ACTION" = "revert-timer" ]; then
    sleep "$REVERT_SECS"
    if [ -f "$STATE_DIR/confirmed" ]; then
        exit 0
    fi
    log "TIMER: no confirm in $REVERT_SECS seconds. Stopping the firewall and restoring the old files."
    pve-firewall stop
    restore_files
    rm -f "$STATE_DIR/armed"
    log "TIMER: reverted. The firewall is stopped, as it was before."
    exit 0

# ---------------- Confirm ----------------
elif [ "$ACTION" = "confirm" ]; then
    if [ ! -f "$STATE_DIR/armed" ]; then
        log "ERROR: nothing is waiting for confirm."
        exit 1
    fi
    ARMED_AT=$(cat "$STATE_DIR/armed")
    SESSION_ID=$(ps -o sid= -p $$ | tr -d ' ')
    SESSION_START=$(stat -c %Y "/proc/$SESSION_ID" 2>/dev/null || echo 0)
    if [ "$SESSION_START" -le "$ARMED_AT" ]; then
        log "ERROR: this login is older than the firewall start, so it proves nothing. Open a NEW window, log in again, and run confirm there."
        exit 1
    fi
    if ! pve-firewall status | grep -q 'enabled/running'; then
        log "ERROR: the firewall is not running. Nothing to confirm."
        exit 1
    fi
    touch "$STATE_DIR/confirmed"
    rm -f "$STATE_DIR/armed"
    log "CONFIRMED: a new login got through the new rules. The firewall stays on and the timer is cancelled."
    exit 0

# ---------------- Revert by hand ----------------
elif [ "$ACTION" = "revert" ]; then
    if [ ! -f "$BACKUP_DIR/cluster.fw" ] || [ ! -f "$BACKUP_DIR/host.fw" ]; then
        log "ERROR: no backup found in $BACKUP_DIR. Nothing was changed."
        exit 1
    fi
    touch "$STATE_DIR/confirmed" 2>/dev/null
    pve-firewall stop
    restore_files
    rm -f "$STATE_DIR/armed"
    log "DONE revert: the firewall is stopped and the old rule files are back."
    exit 0

else
    echo "Usage: bash $0 show | apply office | apply named | confirm | revert"
    exit 1
fi

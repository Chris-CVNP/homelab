#!/bin/bash
#
# Script:   vm-hardening.sh
# Author:   SteelByte
# Date:     2026-10-10
# Purpose:  Phase 8. Apply the agreed "Fix" pile from the Lynis review to a
#           Linux VM: SSH settings, kernel network settings, unused protocol
#           modules, core dumps, file permissions, login banner, leftover
#           package configuration, and the print service if it is running.
# Usage:    Run as root on the VM:
#             bash vm-hardening.sh show      read-only: what would change
#             bash vm-hardening.sh apply     make the changes, start the safety timer
#             bash vm-hardening.sh confirm   run from a NEW login to keep the changes
#             bash vm-hardening.sh revert    undo everything this script changed
# Notes:    apply backs up every file it touches. A timer then waits
#           REVERT_SECS seconds. Unless confirm is run from an SSH login that
#           started after apply, the timer undoes everything by itself, so a
#           bad setting cannot lock you out.
#           Not undone by revert: purged leftover package configuration.
#           Left alone on purpose: MaxAuthTries, the SSH port, USB storage
#           (VM 200 rips discs), kernel.modules_disabled, password ageing.
#

# ---------------- Variables ----------------
ROOT="${ROOT:-}"
STATE_DIR="${STATE_DIR:-/root/vm-hardening-state}"
BACKUP_DIR="${BACKUP_DIR:-$STATE_DIR/backup}"
LOG_FILE="${LOG_FILE:-/var/log/vm-hardening.log}"
REVERT_SECS="${REVERT_SECS:-300}"
SSH_DROPIN="$ROOT/etc/ssh/sshd_config.d/20-****-hardening.conf"
SSHD_CONFIG="$ROOT/etc/ssh/sshd_config"
SYSCTL_FILE="$ROOT/etc/sysctl.d/90-****-hardening.conf"
MODPROBE_FILE="$ROOT/etc/modprobe.d/****-hardening.conf"
LIMITS_FILE="$ROOT/etc/security/limits.d/90-****-nocore.conf"
PERM_600="$ROOT/etc/crontab $ROOT/etc/ssh/sshd_config"
PERM_700="$ROOT/etc/cron.d $ROOT/etc/cron.daily $ROOT/etc/cron.hourly $ROOT/etc/cron.weekly $ROOT/etc/cron.monthly"
BANNER_FILES="$ROOT/etc/issue $ROOT/etc/issue.net"
CUPS_UNITS="cups.service cups.socket cups.path cups-browsed.service"
BLOCKED_MODULES="dccp sctp rds tipc firewire-core firewire-ohci"
SYSCTL_SETTINGS="dev.tty.ldisc_autoload=0 fs.protected_fifos=2 fs.suid_dumpable=0 kernel.core_uses_pid=1 kernel.kptr_restrict=2 kernel.sysrq=0 kernel.unprivileged_bpf_disabled=1 kernel.yama.ptrace_scope=1 net.core.bpf_jit_harden=2 net.ipv4.conf.all.accept_redirects=0 net.ipv4.conf.default.accept_redirects=0 net.ipv4.conf.all.send_redirects=0 net.ipv4.conf.default.send_redirects=0 net.ipv4.conf.default.accept_source_route=0 net.ipv4.conf.all.log_martians=1 net.ipv4.conf.default.log_martians=1 net.ipv4.conf.all.rp_filter=1 net.ipv6.conf.all.accept_redirects=0 net.ipv6.conf.default.accept_redirects=0"
ACTION="$1"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

ssh_service() {
    if systemctl list-unit-files ssh.service 2>/dev/null | grep -q '^ssh.service'; then
        echo ssh
    else
        echo sshd
    fi
}

reload_ssh() {
    systemctl reload "$(ssh_service)" 2>/dev/null || systemctl restart "$(ssh_service)"
}

# Seconds since the SSH login this command came through was opened.
# Prints nothing when the command was not started through SSH (the console).
login_age() {
    local pid=$$ comm
    while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
        comm=$(ps -o comm= -p "$pid" 2>/dev/null)
        case "$comm" in
            sshd*) ps -o etimes= -p "$pid" | tr -d ' '; return 0 ;;
        esac
        pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
    done
    return 0
}

write_banner() {
    cat > "$1" << 'EOF'
WARNING: This system is private property. Authorized use only.
Unauthorized access, use, inspection, interception, copying, or modification
is prohibited and may result in disciplinary action, civil liability, and
criminal prosecution. Activities on this system may be monitored, recorded,
and disclosed to authorized personnel or law enforcement.
If you are not an authorized user, disconnect immediately.

EOF
}

do_revert() {
    local f name mode key old
    log "Undoing the changes."
    rm -f "$SSH_DROPIN" "$SYSCTL_FILE" "$MODPROBE_FILE" "$LIMITS_FILE"
    if [ -f "$BACKUP_DIR/sysctl.before" ]; then
        while IFS='=' read -r key old; do
            sysctl -q -w "$key=$old" > /dev/null 2>&1
        done < "$BACKUP_DIR/sysctl.before"
    fi
    if [ -f "$BACKUP_DIR/modes.before" ]; then
        while read -r mode f; do
            [ -e "$f" ] && chmod "$mode" "$f"
        done < "$BACKUP_DIR/modes.before"
    fi
    for f in $BANNER_FILES; do
        name=$(basename "$f")
        if [ -f "$BACKUP_DIR/$name" ]; then
            cp -p "$BACKUP_DIR/$name" "$f"
        elif [ -f "$BACKUP_DIR/$name.absent" ]; then
            rm -f "$f"
        fi
    done
    if [ -s "$BACKUP_DIR/cups.before" ]; then
        systemctl enable --now $(cat "$BACKUP_DIR/cups.before") >> "$LOG_FILE" 2>&1
    fi
    reload_ssh
    rm -f "$STATE_DIR/applied" "$STATE_DIR/confirmed"
    log "REVERTED: SSH, kernel settings, module blocks, core dump limit, permissions, banner, and print service are back as they were."
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

mkdir -p "$STATE_DIR"

# ---------------- Show ----------------
if [ "$ACTION" = "show" ]; then
    echo "== this machine: $(hostname)"
    echo "== already applied: $([ -f "$STATE_DIR/applied" ] && echo yes || echo no)"
    echo "== ssh settings now"; sshd -T 2>/dev/null | grep -i -E '^(x11forwarding|allowagentforwarding|allowtcpforwarding|loglevel|clientaliveinterval|clientalivecountmax|tcpkeepalive|maxsessions|maxauthtries) '
    echo "== ssh drop-in files"; ls "$ROOT/etc/ssh/sshd_config.d/" 2>&1
    echo "== kernel settings that would change"
    for S in $SYSCTL_SETTINGS; do
        NOW=$(sysctl -n "${S%%=*}" 2>/dev/null)
        [ -n "$NOW" ] && [ "$NOW" != "${S##*=}" ] && echo "   ${S%%=*}: $NOW -> ${S##*=}"
    done
    echo "== modules to block that are loaded right now (block takes effect at the next reboot)"; for M in $BLOCKED_MODULES; do lsmod 2>/dev/null | grep -q "^$(echo "$M" | tr - _) " && echo "   $M"; done
    echo "== permissions now"; stat -c '%a %n' $PERM_600 $PERM_700 2>/dev/null
    echo "== print service"; systemctl is-active $CUPS_UNITS 2>&1 | tr '\n' ' '; echo
    echo "== leftover package configuration that would be purged"; dpkg -l | awk '/^rc/{print "   "$2}'
    echo "== what the package cleanup would remove (NOT done by this script)"; apt-get -s autoremove 2>/dev/null | grep '^Remv' | awk '{print "   "$2}'
    exit 0

# ---------------- Apply ----------------
elif [ "$ACTION" = "apply" ]; then
    if [ -f "$STATE_DIR/applied" ]; then
        log "ERROR: already applied on this machine. Use revert first to apply again. Nothing was changed."
        exit 1
    fi
    if [ ! -d "$ROOT/etc/ssh/sshd_config.d" ] || ! grep -q -i '^Include.*sshd_config.d' "$SSHD_CONFIG"; then
        log "ERROR: this machine's SSH configuration does not load drop-in files. Nothing was changed."
        exit 1
    fi
    rm -rf "$BACKUP_DIR"
    mkdir -p "$BACKUP_DIR"

    # Record the state before anything changes.
    : > "$BACKUP_DIR/sysctl.before"
    for S in $SYSCTL_SETTINGS; do
        NOW=$(sysctl -n "${S%%=*}" 2>/dev/null)
        [ -n "$NOW" ] && echo "${S%%=*}=$NOW" >> "$BACKUP_DIR/sysctl.before"
    done
    stat -c '%a %n' $PERM_600 $PERM_700 2> /dev/null > "$BACKUP_DIR/modes.before"
    for F in $BANNER_FILES; do
        if [ -f "$F" ]; then cp -p "$F" "$BACKUP_DIR/"; else touch "$BACKUP_DIR/$(basename "$F").absent"; fi
    done
    : > "$BACKUP_DIR/cups.before"
    for U in $CUPS_UNITS; do
        if systemctl is-enabled --quiet "$U" 2>/dev/null || systemctl is-active --quiet "$U" 2>/dev/null; then
            echo -n "$U " >> "$BACKUP_DIR/cups.before"
        fi
    done
    dpkg -l | awk '/^rc/{print $2}' > "$BACKUP_DIR/purged-packages.list"

    # 1. SSH. Written first and syntax-checked before anything else is touched.
    cat > "$SSH_DROPIN" << 'EOF'
# SteelByte Phase 8 hardening (vm-hardening.sh). Remove this file to undo.
X11Forwarding no
AllowAgentForwarding no
AllowTcpForwarding no
LogLevel VERBOSE
MaxSessions 2
TCPKeepAlive no
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
    chmod 600 "$SSH_DROPIN"
    if ! sshd -t -f "$SSHD_CONFIG" >> "$LOG_FILE" 2>&1; then
        rm -f "$SSH_DROPIN"
        log "ERROR: the SSH configuration test failed with the new file. It was removed. Nothing else was changed."
        exit 1
    fi
    EFFECTIVE=$(sshd -T -f "$SSHD_CONFIG" 2>/dev/null)
    for WANT in "x11forwarding no" "allowagentforwarding no" "allowtcpforwarding no" "loglevel VERBOSE" "maxsessions 2" "tcpkeepalive no" "clientaliveinterval 300" "clientalivecountmax 2"; do
        if ! echo "$EFFECTIVE" | grep -q -i "^$WANT$"; then
            rm -f "$SSH_DROPIN"
            log "ERROR: '$WANT' did not take effect, another file overrides it. The new file was removed. Nothing else was changed."
            exit 1
        fi
    done
    for KEEP in "pubkeyauthentication yes"; do
        if ! echo "$EFFECTIVE" | grep -q -i "^$KEEP$"; then
            rm -f "$SSH_DROPIN"
            log "ERROR: key login would not be enabled. The new file was removed. Nothing else was changed."
            exit 1
        fi
    done
    log "OK: SSH settings written and checked."

    # 2. Kernel settings.
    {
        echo "# SteelByte Phase 8 hardening (vm-hardening.sh). Remove this file to undo."
        for S in $SYSCTL_SETTINGS; do
            [ -n "$(sysctl -n "${S%%=*}" 2>/dev/null)" ] && echo "${S%%=*} = ${S##*=}"
        done
    } > "$SYSCTL_FILE"
    sysctl -e -q -p "$SYSCTL_FILE" >> "$LOG_FILE" 2>&1
    log "OK: kernel settings applied ($(grep -c ' = ' "$SYSCTL_FILE") values)."

    # 3. Protocol and firewire modules.
    {
        echo "# SteelByte Phase 8 hardening (vm-hardening.sh). Remove this file to undo."
        for M in $BLOCKED_MODULES; do
            echo "install $M /bin/true"
            echo "blacklist $M"
        done
    } > "$MODPROBE_FILE"
    log "OK: unused protocol modules blocked."

    # 4. Core dumps.
    mkdir -p "$(dirname "$LIMITS_FILE")"
    printf '# SteelByte Phase 8 hardening (vm-hardening.sh). Remove this file to undo.\n* hard core 0\n* soft core 0\n' > "$LIMITS_FILE"
    log "OK: core dumps limited."

    # 5. Permissions.
    for F in $PERM_600; do [ -e "$F" ] && chmod 600 "$F"; done
    for F in $PERM_700; do [ -e "$F" ] && chmod 700 "$F"; done
    log "OK: permissions tightened."

    # 6. Banner.
    for F in $BANNER_FILES; do write_banner "$F"; done
    log "OK: login banner written."

    # 7. Print service.
    if [ -s "$BACKUP_DIR/cups.before" ]; then
        systemctl disable --now $(cat "$BACKUP_DIR/cups.before") >> "$LOG_FILE" 2>&1
        log "OK: print service stopped and disabled ($(cat "$BACKUP_DIR/cups.before"))."
    else
        log "OK: no print service running here."
    fi

    # 8. Leftover package configuration.
    if [ -s "$BACKUP_DIR/purged-packages.list" ]; then
        xargs -r dpkg --purge < "$BACKUP_DIR/purged-packages.list" >> "$LOG_FILE" 2>&1
        log "OK: purged leftover configuration of $(wc -l < "$BACKUP_DIR/purged-packages.list") removed packages."
    fi

    date +%s > "$STATE_DIR/applied"
    rm -f "$STATE_DIR/confirmed"
    reload_ssh
    setsid nohup bash "$0" revert-timer > /dev/null 2>&1 < /dev/null &
    log "APPLIED. Safety timer armed for $REVERT_SECS seconds."
    echo "Now open a NEW window, log in again, and run: bash $0 confirm"
    exit 0

elif [ "$ACTION" = "revert-timer" ]; then
    sleep "$REVERT_SECS"
    if [ -f "$STATE_DIR/applied" ] && [ ! -f "$STATE_DIR/confirmed" ]; then
        log "TIMER: no confirmation from a new login in $REVERT_SECS seconds."
        do_revert
    fi
    exit 0

# ---------------- Confirm ----------------
elif [ "$ACTION" = "confirm" ]; then
    if [ ! -f "$STATE_DIR/applied" ]; then
        log "ERROR: nothing is waiting for confirmation. Either apply was not run, or the timer already undid it."
        exit 1
    fi
    SINCE_APPLY=$(( $(date +%s) - $(cat "$STATE_DIR/applied") ))
    AGE=$(login_age)
    if [ -n "$AGE" ] && [ "$AGE" -ge "$SINCE_APPLY" ]; then
        log "NOT CONFIRMED: this login was opened before the change, so it proves nothing. Open a NEW window, log in, and run confirm there."
        exit 1
    fi
    touch "$STATE_DIR/confirmed"
    log "CONFIRMED: a new login works with the new settings. The changes stay."
    exit 0

# ---------------- Revert ----------------
elif [ "$ACTION" = "revert" ]; then
    if [ ! -d "$BACKUP_DIR" ]; then
        log "ERROR: no backup from an apply was found. Nothing was changed."
        exit 1
    fi
    do_revert
    exit 0

else
    echo "Usage: bash $0 show | apply | confirm | revert"
    exit 1
fi

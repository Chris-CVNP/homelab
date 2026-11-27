#!/bin/bash
#
# Script:   setup-desktop-backup-share-v2-20261104.sh
# Author:   SteelByte
# Date:     2026-11-04 (v2: template matched to this host's CPU architecture)
# Purpose:  R730 (****-hv01): the network share the desktop's encrypted
#           Veeam backups go to.
#           1. ZFS dataset tank/backup/desktop (2T quota so it can never fill
#              the pool), owned by the container's backup user.
#           2. Container 241 "desktop-backup" (Debian 13, unprivileged,
#              10.10.50.241 on VLAN 50, starts at boot) with the dataset
#              mounted at /srv/desktop-backup.
#           3. Proxmox firewall for container 241: incoming traffic dropped
#              except file sharing (TCP 445) from the desktop 10.10.65.11.
#           4. Samba in the container: SMB3 only, no guest, no NetBIOS,
#              one hidden share "desktop-backup" for one user (****),
#              only the desktop's address allowed.
#           5. Tests: write and delete a file through the share as ****,
#              check it lands on the dataset, check a wrong password is
#              refused, check the R730 itself (not the desktop) is blocked.
#           The share password is typed twice at a hidden prompt; it is never
#           shown, logged or written to a file. Veeam encrypts the backups on
#           the desktop, so this server only ever stores encrypted files.
#           If any step fails, everything this run created is removed.
# Usage:    bash /root/setup-desktop-backup-share-v2-20261104.sh    (as root on the R730)
#

# ---------------- Variables ----------------
EXPECTED_HOST="****-hv01"
CTID="241"
CT_NAME="desktop-backup"
CT_IP="10.10.50.241"
CT_GW="10.10.50.1"
CT_DNS="10.10.50.1"
BRIDGE="vmbr0"
ROOTFS="local-lvm:8"
DATASET="tank/backup/desktop"
QUOTA="2T"
HOST_DIR="/tank/backup/desktop"
CT_DIR="/srv/desktop-backup"
SHARE="desktop-backup"
SMB_USER="****"
SMB_UID="1000"
HOST_UID="101000"            # unprivileged container: uid 1000 inside = 101000 on the host
DESKTOP_IP="10.10.65.11"
FW_FILE="/etc/pve/firewall/${CTID}.fw"
LOG_FILE="/var/log/setup-desktop-backup-share.log"
MADE_DATASET=0
MADE_CT=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    if [ "$MADE_CT" -eq 1 ]; then
        pct stop "$CTID" >/dev/null 2>&1
        pct destroy "$CTID" --purge >/dev/null 2>&1 && log "ROLLBACK: container $CTID removed"
        rm -f "$FW_FILE"
    fi
    if [ "$MADE_DATASET" -eq 1 ]; then
        zfs destroy "$DATASET" >/dev/null 2>&1 && log "ROLLBACK: dataset $DATASET removed"
    fi
    unset SMB_PASS SMB_PASS2
    exit 1
}

in_ct() {
    pct exec "$CTID" -- bash -c "$1"
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if pct status "$CTID" >/dev/null 2>&1 || qm status "$CTID" >/dev/null 2>&1; then
    echo "ERROR: ID $CTID is already in use. Nothing was changed."
    exit 1
fi
if ping -c 2 -W 1 "$CT_IP" >/dev/null 2>&1; then
    echo "ERROR: $CT_IP already answers on the network. Nothing was changed."
    exit 1
fi
if zfs list "$DATASET" >/dev/null 2>&1; then
    echo "ERROR: $DATASET already exists. Nothing was changed."
    exit 1
fi
if [ "$(pve-firewall status 2>/dev/null | grep -c 'enabled/running')" -ne 1 ]; then
    echo "ERROR: the Proxmox firewall is not enabled and running on this host, so the container firewall would not apply. Nothing was changed."
    exit 1
fi

# ---------------- 0. Share password (hidden, typed twice) ----------------
read -r -s -p "New password for the backup share user $SMB_USER (16+ characters): " SMB_PASS; echo
read -r -s -p "Type it again: " SMB_PASS2; echo
if [ "$SMB_PASS" != "$SMB_PASS2" ]; then
    unset SMB_PASS SMB_PASS2
    echo "ERROR: the two passwords do not match. Nothing was changed."
    exit 1
fi
if [ "${#SMB_PASS}" -lt 16 ]; then
    unset SMB_PASS SMB_PASS2
    echo "ERROR: the password is shorter than 16 characters. Nothing was changed."
    exit 1
fi
unset SMB_PASS2
log "START: building the desktop backup share (container $CTID, $CT_IP)"

# ---------------- 1. Dataset ----------------
if zfs create -o quota="$QUOTA" -o compression=lz4 "$DATASET"; then
    MADE_DATASET=1
else
    fail "could not create $DATASET"
fi
chown "$HOST_UID:$HOST_UID" "$HOST_DIR" && chmod 700 "$HOST_DIR" || fail "could not set owner on $HOST_DIR"
log "OK 1: $DATASET created ($QUOTA quota, lz4), owned by the container's $SMB_USER"

# ---------------- 2. Container ----------------
pveam update >/dev/null 2>&1 || fail "pveam update failed (no internet or Proxmox repository problem)"
ARCH="$(dpkg --print-architecture)"
TEMPLATE="$(pveam available --section system 2>/dev/null | awk -v a="_${ARCH}." '$2 ~ /^debian-13-standard_/ && index($2, a) {print $2}' | sort -V | tail -n 1)"
[ -n "$TEMPLATE" ] || fail "no Debian 13 container template for $ARCH is offered by pveam"
case "$TEMPLATE" in
    *"_${ARCH}."*) ;;
    *) fail "template $TEMPLATE does not match this host's architecture ($ARCH)" ;;
esac
if [ ! -f "/var/lib/vz/template/cache/$TEMPLATE" ]; then
    pveam download local "$TEMPLATE" >/dev/null 2>&1 || fail "could not download $TEMPLATE"
fi
if pct create "$CTID" "local:vztmpl/$TEMPLATE" --hostname "$CT_NAME" --unprivileged 1 \
        --features nesting=1 --cores 2 --memory 1024 --swap 512 --rootfs "$ROOTFS" \
        --net0 "name=eth0,bridge=$BRIDGE,ip=$CT_IP/24,gw=$CT_GW,firewall=1" \
        --nameserver "$CT_DNS" --onboot 1 --mp0 "$HOST_DIR,mp=$CT_DIR" >/dev/null; then
    MADE_CT=1
else
    fail "pct create failed"
fi
log "OK 2: container $CTID $CT_NAME created from $TEMPLATE"

# ---------------- 3. Container firewall ----------------
cat > "$FW_FILE" <<EOF
[OPTIONS]
enable: 1
policy_in: DROP
policy_out: ACCEPT

[RULES]
IN ACCEPT -source $DESKTOP_IP -p tcp -dport 445 -log nolog # desktop Veeam backups only
EOF
[ -s "$FW_FILE" ] || fail "could not write $FW_FILE"
log "OK 3: firewall for $CTID: in = drop, except TCP 445 from $DESKTOP_IP"

# ---------------- 4. Samba ----------------
pct start "$CTID" || fail "container $CTID did not start"
for _ in $(seq 1 30); do
    in_ct "getent hosts deb.debian.org" >/dev/null 2>&1 && break
    sleep 2
done
in_ct "getent hosts deb.debian.org" >/dev/null 2>&1 || fail "container $CTID has no network or DNS"
in_ct "export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq samba smbclient >/dev/null" \
    || fail "samba install failed in container $CTID"
in_ct "useradd -M -u $SMB_UID -s /usr/sbin/nologin $SMB_USER" || fail "could not create user $SMB_USER"
in_ct "test \"\$(stat -c %u $CT_DIR)\" = $SMB_UID" || fail "$CT_DIR inside the container is not owned by $SMB_USER"
printf '%s\n%s\n' "$SMB_PASS" "$SMB_PASS" | pct exec "$CTID" -- smbpasswd -a -s "$SMB_USER" >/dev/null \
    || fail "could not set the Samba password"
in_ct "cp /etc/samba/smb.conf /etc/samba/smb.conf.orig"
in_ct "cat > /etc/samba/smb.conf" <<EOF
[global]
   workgroup = WORKGROUP
   server string = desktop backup
   server role = standalone server
   server min protocol = SMB3
   smb encrypt = required
   disable netbios = yes
   smb ports = 445
   map to guest = never
   restrict anonymous = 2
   load printers = no
   printing = bsd
   printcap name = /dev/null
   disable spoolss = yes
   hosts allow = $DESKTOP_IP 127.0.0.1
   hosts deny = ALL
   log file = /var/log/samba/log.%m
   max log size = 1000
   logging = file

[$SHARE]
   path = $CT_DIR
   valid users = $SMB_USER
   read only = no
   browseable = no
   create mask = 0600
   directory mask = 0700
EOF
in_ct "testparm -s >/dev/null 2>&1" || fail "the Samba configuration does not pass testparm"
in_ct "systemctl disable --now nmbd >/dev/null 2>&1; systemctl enable smbd >/dev/null 2>&1; systemctl restart smbd" \
    || fail "smbd did not start"
log "OK 4: Samba running: share $SHARE (hidden), user $SMB_USER, SMB3 with encryption, only $DESKTOP_IP"

# ---------------- 5. Tests ----------------
printf '%s' "$SMB_PASS" | pct exec "$CTID" -- bash -c "read -r PASSWD; export PASSWD; echo test > /tmp/share-test.txt; \
    smbclient //127.0.0.1/$SHARE -U $SMB_USER -m SMB3 -c 'put /tmp/share-test.txt share-test.txt' >/dev/null 2>&1" \
    || fail "test 1: could not write through the share as $SMB_USER"
[ -f "$HOST_DIR/share-test.txt" ] || fail "test 1: the test file did not reach $HOST_DIR"
[ "$(stat -c %u "$HOST_DIR/share-test.txt")" = "$HOST_UID" ] || fail "test 1: the test file has the wrong owner on the host"
printf '%s' "$SMB_PASS" | pct exec "$CTID" -- bash -c "read -r PASSWD; export PASSWD; \
    smbclient //127.0.0.1/$SHARE -U $SMB_USER -m SMB3 -c 'del share-test.txt' >/dev/null 2>&1; rm -f /tmp/share-test.txt" \
    || fail "test 1: could not delete the test file through the share"
[ ! -f "$HOST_DIR/share-test.txt" ] || fail "test 1: the test file is still on $HOST_DIR"
log "TEST 1 PASS: $SMB_USER can write and delete on the share; files land on $DATASET"
if pct exec "$CTID" -- bash -c "PASSWD='wrong-password-test' smbclient //127.0.0.1/$SHARE -U $SMB_USER -m SMB3 -c 'ls' >/dev/null 2>&1"; then
    fail "test 2: a wrong password was accepted"
fi
log "TEST 2 PASS: a wrong password is refused"
if timeout 5 bash -c "</dev/tcp/$CT_IP/445" 2>/dev/null; then
    # not a rollback: Samba itself still refuses any address but the desktop's
    log "TEST 3 WARN: the R730 reached port 445 on $CT_IP, so the container firewall is not filtering traffic from the host; Samba still allows only $DESKTOP_IP. Send this output."
else
    log "TEST 3 PASS: hosts other than the desktop are blocked (the R730 could not reach $CT_IP:445)"
fi
unset SMB_PASS

log "DONE: share \\\\$CT_IP\\$SHARE is ready for the desktop ($DESKTOP_IP), user $SMB_USER"
exit 0

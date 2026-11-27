#!/bin/bash
#
# Script:   setup-vm204.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Base setup of VM 204 (RipEncode-01) for ripping and encoding.
#           1. Timezone, guest agent, automatic security updates, runtime
#              libraries for makemkvcon, sg module, cdrom group.
#           2. Formats and mounts the 300 GB scratch disk at /srv/scratch
#              (only if the disk is exactly 300 GB and has no filesystem).
#           3. Installs the MakeMKV [version] mirror from VM 200 and the
#              .MakeMKV folder (key, firmware dump), locked to this user.
#           4. Installs HandBrake [version] (Flathub, same as VM 200), masks it
#              so it does not update on its own, copies VM 200's presets.
#           5. Installs the Wazuh agent [version] (matches the manager), holds
#              it, and checks it connects to 10.10.50.202.
#           Nothing here prints the MakeMKV key.
# Usage:    sudo bash ~/setup-vm204.sh    (run on VM 204)
#

# ---------------- Variables ----------------
EXPECTED_HOST="RipEncode-01"
RIP_USER="****"
RIP_HOME="/home/****"
MIRROR_TGZ="/home/****/makemkv-mirror.tgz"
STAGE_DIR="/root/makemkv-mirror-stage"
MAKEMKV_VERSION="[version]"
SCRATCH_DISK="/dev/sdb"
SCRATCH_BYTES="322122547200"
SCRATCH_LABEL="scratch"
SCRATCH_MOUNT="/srv/scratch"
TIMEZONE="America/Chicago"
HB_APP="fr.handbrake.ghb"
HB_VERSION="[version]"
HB_CONF_DIR="/home/****/.var/app/fr.handbrake.ghb/config/ghb"
WAZUH_MANAGER_IP="10.10.50.202"
WAZUH_VERSION="[version]-1"
WAZUH_KEYRING="/usr/share/keyrings/wazuh.gpg"
WAZUH_LIST="/etc/apt/sources.list.d/wazuh.list"
WAZUH_STATE="/var/ossec/var/run/wazuh-agentd.state"
STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_FILE="/var/log/setup-vm204.log"
export DEBIAN_FRONTEND=noninteractive

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    log "STOPPED: fix the error and run the script again. Finished steps are skipped or redone safely."
    exit 1
}

as_user() {
    sudo -u "$RIP_USER" env HOME="$RIP_HOME" XDG_RUNTIME_DIR="/run/user/$(id -u "$RIP_USER")" "$@"
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if [ ! -f "$MIRROR_TGZ" ] || ! tar tzf "$MIRROR_TGZ" > /dev/null 2>&1; then
    log "ERROR: $MIRROR_TGZ is missing or damaged. Nothing was changed."
    exit 1
fi
for F in usr/bin/makemkvcon usr/lib/libmakemkv.so.1 usr/lib/libdriveio.so.0 usr/lib/libmmbd.so.0 usr/share/MakeMKV/appdata.tar .MakeMKV/settings.conf .java-present; do
    if ! tar tzf "$MIRROR_TGZ" | grep -qx "\(\./\)\?$F"; then
        log "ERROR: $F is not in $MIRROR_TGZ. Nothing was changed."
        exit 1
    fi
done
log "OK 0: host and mirror archive checks passed"

# ---------------- 1. Base packages and settings ----------------
timedatectl set-timezone "$TIMEZONE" || fail "could not set timezone $TIMEZONE"
rm -rf "$STAGE_DIR"
mkdir -m 700 "$STAGE_DIR"
tar xzf "$MIRROR_TGZ" -C "$STAGE_DIR" || fail "could not unpack $MIRROR_TGZ"
PKGS="qemu-guest-agent unattended-upgrades flatpak libavcodec60 libexpat1 zlib1g curl gpg"
if [ "$(cat "$STAGE_DIR/.java-present")" = "yes" ]; then
    PKGS="$PKGS default-jre-headless"
fi
apt-get update -q > /dev/null || fail "apt-get update failed"
# shellcheck disable=SC2086
apt-get install -y -q $PKGS > /dev/null || fail "package install failed ($PKGS)"
systemctl start qemu-guest-agent || fail "qemu-guest-agent did not start"
if [ "$(apt-config dump APT::Periodic::Unattended-Upgrade | grep -c '"1"')" -eq 0 ]; then
    printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades
fi
echo sg > /etc/modules-load.d/sg.conf
modprobe sg || fail "could not load the sg module"
usermod -aG cdrom "$RIP_USER" || fail "could not add $RIP_USER to the cdrom group"
loginctl enable-linger "$RIP_USER" || fail "could not enable linger for $RIP_USER"
log "OK 1: timezone $TIMEZONE, packages installed ($PKGS), guest agent running, automatic updates on, sg loaded, $RIP_USER in cdrom"

# ---------------- 2. Scratch disk ----------------
if blkid -L "$SCRATCH_LABEL" > /dev/null 2>&1; then
    log "OK 2: scratch filesystem already exists"
else
    if [ "$(lsblk -bdno SIZE "$SCRATCH_DISK")" != "$SCRATCH_BYTES" ]; then
        fail "$SCRATCH_DISK is not exactly 300 GB, not formatting it"
    fi
    if [ -n "$(blkid -o value -s TYPE "$SCRATCH_DISK")" ] || [ "$(lsblk -no NAME "$SCRATCH_DISK" | wc -l)" -ne 1 ]; then
        fail "$SCRATCH_DISK already has a filesystem or partitions, not formatting it"
    fi
    mkfs.ext4 -q -m 0 -L "$SCRATCH_LABEL" "$SCRATCH_DISK" || fail "mkfs.ext4 on $SCRATCH_DISK failed"
    log "OK 2: $SCRATCH_DISK formatted ext4, label $SCRATCH_LABEL"
fi
udevadm settle
SCRATCH_UUID="$(blkid -o value -s UUID "$(blkid -L "$SCRATCH_LABEL")")"
if ! printf '%s' "$SCRATCH_UUID" | grep -qE '^[0-9a-f-]{36}$'; then
    fail "could not read the UUID of the $SCRATCH_LABEL filesystem (got '$SCRATCH_UUID')"
fi
mkdir -p "$SCRATCH_MOUNT"
if ! grep -q "$SCRATCH_UUID" /etc/fstab; then
    cp -p /etc/fstab "/etc/fstab.bak-$STAMP"
    echo "UUID=$SCRATCH_UUID $SCRATCH_MOUNT ext4 defaults,nofail,discard 0 2" >> /etc/fstab
fi
systemctl daemon-reload
if ! mountpoint -q "$SCRATCH_MOUNT"; then
    mount "$SCRATCH_MOUNT" || fail "could not mount $SCRATCH_MOUNT"
fi
mountpoint -q "$SCRATCH_MOUNT" || fail "$SCRATCH_MOUNT is not mounted after mount (check the fstab line)"
chown "$RIP_USER:$RIP_USER" "$SCRATCH_MOUNT"
log "OK 2: $SCRATCH_MOUNT mounted ($(df -h --output=size "$SCRATCH_MOUNT" | tail -n 1 | tr -d ' ')), owned by $RIP_USER"

# ---------------- 3. MakeMKV [version] mirror ----------------
install -m 755 -o root -g root "$STAGE_DIR/usr/bin/makemkvcon" /usr/bin/makemkvcon || fail "could not install makemkvcon"
for L in libmakemkv.so.1 libdriveio.so.0 libmmbd.so.0; do
    install -m 644 -o root -g root "$STAGE_DIR/usr/lib/$L" "/usr/lib/$L" || fail "could not install $L"
done
mkdir -p /usr/share/MakeMKV
cp -f "$STAGE_DIR"/usr/share/MakeMKV/* /usr/share/MakeMKV/ || fail "could not copy /usr/share/MakeMKV files"
chown -R root:root /usr/share/MakeMKV
chmod 644 /usr/share/MakeMKV/*
for F in appdata.tar blues.jar blues.policy; do
    [ -s "/usr/share/MakeMKV/$F" ] || fail "/usr/share/MakeMKV/$F is missing after the copy"
done
ldconfig
MISSING="$(ldd /usr/bin/makemkvcon | grep -c 'not found')"
if [ "$MISSING" -ne 0 ]; then
    fail "makemkvcon is missing $MISSING libraries: $(ldd /usr/bin/makemkvcon | grep 'not found' | awk '{print $1}' | tr '\n' ' ')"
fi
if [ -d "$RIP_HOME/.MakeMKV" ]; then
    mv "$RIP_HOME/.MakeMKV" "$RIP_HOME/.MakeMKV.bak-$STAMP"
fi
cp -a "$STAGE_DIR/.MakeMKV" "$RIP_HOME/.MakeMKV" || fail "could not copy .MakeMKV"
chown -R "$RIP_USER:$RIP_USER" "$RIP_HOME/.MakeMKV"
chmod 700 "$RIP_HOME/.MakeMKV"
find "$RIP_HOME/.MakeMKV" -type f -exec chmod 600 {} +
MKV_OUT="$(as_user timeout 120 makemkvcon -r info disc:9999 2>&1)"
if ! printf '%s\n' "$MKV_OUT" | grep -q "MakeMKV $MAKEMKV_VERSION"; then
    fail "makemkvcon did not start as $MAKEMKV_VERSION. First line: $(printf '%s\n' "$MKV_OUT" | head -n 1 | cut -c 1-120)"
fi
if printf '%s\n' "$MKV_OUT" | grep -qiE 'too old|expired|evaluation'; then
    fail "makemkvcon started but reports a version or registration problem"
fi
log "OK 3: makemkvcon $MAKEMKV_VERSION runs, all libraries found, .MakeMKV installed ($(find "$RIP_HOME/.MakeMKV" -type f | wc -l) files, folder 700, files 600, firmware dump $(ls "$RIP_HOME"/.MakeMKV/dump_FW_*.tgz > /dev/null 2>&1 && echo present || echo MISSING))"

# ---------------- 4. HandBrake [version] ----------------
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo || fail "could not add the Flathub remote"
if ! flatpak info "$HB_APP" > /dev/null 2>&1; then
    flatpak install -y --noninteractive flathub "$HB_APP" > /dev/null || fail "HandBrake install from Flathub failed"
fi
flatpak mask "$HB_APP" > /dev/null 2>&1
if ! flatpak mask 2>/dev/null | grep -q "$HB_APP"; then
    fail "could not mask $HB_APP from updates"
fi
HB_OUT="$(as_user flatpak run --command=HandBrakeCLI "$HB_APP" --version 2>/dev/null | grep -m 1 '^HandBrake')"
if [ "$HB_OUT" != "HandBrake $HB_VERSION" ]; then
    fail "HandBrakeCLI reports '$HB_OUT', expected 'HandBrake $HB_VERSION'"
fi
if [ -f "$STAGE_DIR/.var/app/fr.handbrake.ghb/config/ghb/presets.json" ]; then
    mkdir -p "$HB_CONF_DIR"
    cp -f "$STAGE_DIR/.var/app/fr.handbrake.ghb/config/ghb/presets.json" "$HB_CONF_DIR/presets.json"
    chown -R "$RIP_USER:$RIP_USER" "$RIP_HOME/.var"
fi
log "OK 4: $HB_OUT installed from Flathub, masked from updates, VM 200 presets copied"

# ---------------- 5. Wazuh agent [version] ----------------
if [ ! -s "$WAZUH_KEYRING" ]; then
    curl -fsS https://packages.wazuh.com/key/GPG-KEY-WAZUH | gpg --no-default-keyring --keyring "gnupg-ring:$WAZUH_KEYRING" --import > /dev/null 2>&1 \
        || fail "could not import the Wazuh GPG key"
    chmod 644 "$WAZUH_KEYRING"
fi
echo "deb [signed-by=$WAZUH_KEYRING] https://packages.wazuh.com/4.x/apt/ stable main" > "$WAZUH_LIST"
apt-get update -q > /dev/null || fail "apt-get update with the Wazuh repo failed"
if ! dpkg -l wazuh-agent 2>/dev/null | grep -q "^.i .*$WAZUH_VERSION"; then
    WAZUH_MANAGER="$WAZUH_MANAGER_IP" apt-get install -y -q "wazuh-agent=$WAZUH_VERSION" > /dev/null || fail "wazuh-agent $WAZUH_VERSION install failed"
fi
apt-mark hold wazuh-agent > /dev/null
systemctl daemon-reload
systemctl enable --now wazuh-agent > /dev/null 2>&1 || fail "wazuh-agent did not start"
WAITED=0
until grep -q "status='connected'" "$WAZUH_STATE" 2>/dev/null; do
    sleep 5
    WAITED=$((WAITED + 5))
    if [ "$WAITED" -ge 90 ]; then
        fail "wazuh-agent is running but not connected to $WAZUH_MANAGER_IP after 90 seconds"
    fi
done
log "OK 5: wazuh-agent $WAZUH_VERSION installed, held, connected to $WAZUH_MANAGER_IP"

rm -rf "$STAGE_DIR"
rm -f "$MIRROR_TGZ"
log "OK: staging copy and $MIRROR_TGZ removed (the key now lives only in $RIP_HOME/.MakeMKV)"
log "DONE: VM 204 base setup finished."
exit 0

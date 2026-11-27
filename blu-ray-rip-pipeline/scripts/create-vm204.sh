#!/bin/bash
#
# Script:   create-vm204.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Create VM 204 (RipEncode-01) on the R730 from the Ubuntu 24.04
#           cloud image with cloud-init. No installer.
#           1. Pre-checks: right host, VM 204 free, 10.10.50.204 free, key valid.
#           2. Downloads the image and verifies its SHA256 against Ubuntu's list.
#           3. Creates the VM: 32 cores, 48 GB RAM with ballooning (8 GB minimum,
#              freed memory goes back to the host), 64 GB system disk and a
#              300 GB scratch disk on tank, vmbr0 untagged (VLAN 50).
#           4. Sets cloud-init: user ****, desktop SSH key, 10.10.50.204.
#           5. Boots it and waits for SSH on 10.10.50.204.
#           If any step after the VM is created fails, VM 204 is destroyed
#           so the script can be run again cleanly.
# Usage:    bash /root/create-vm204.sh    (run as root on the R730)
#

# ---------------- Variables ----------------
EXPECTED_HOST="****-hv01"
VMID="204"
VM_NAME="RipEncode-01"
VM_IP="10.10.50.204"
VM_CIDR="24"
VM_GW="10.10.50.1"
VM_DNS="10.10.50.1"
VM_USER="****"
CORES="32"
MEMORY_MB="49152"
BALLOON_MIN_MB="8192"
STORAGE="tank"
SYS_DISK_GB="64"
SCRATCH_GB="300"
BRIDGE="vmbr0"
IMG_BASE="https://cloud-images.ubuntu.com/noble/current"
IMG_FILE="noble-server-cloudimg-amd64.img"
BUILD_DIR="/root/vm204-build"
PUBKEY_IN="/root/desktop-****.pub"
PUBKEY="$BUILD_DIR/desktop-****.pub"
SSH_WAIT_SEC="600"
LOG_FILE="/var/log/create-vm204.log"
CREATED="no"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    if [ "$CREATED" = "yes" ]; then
        qm stop "$VMID" --skiplock 1 > /dev/null 2>&1
        if qm destroy "$VMID" --purge 1 > /dev/null 2>&1; then
            log "CLEANUP: VM $VMID destroyed, nothing left behind. Fix the error and run again."
        else
            log "CLEANUP: could not destroy VM $VMID, remove it in the web UI before running again."
        fi
    fi
    exit 1
}

# ---------------- 1. Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if qm status "$VMID" > /dev/null 2>&1; then
    log "ERROR: VM $VMID already exists. Nothing was changed."
    exit 1
fi
if ping -c 2 -W 1 "$VM_IP" > /dev/null 2>&1; then
    log "ERROR: something already answers at $VM_IP. Nothing was changed."
    exit 1
fi
if ! pvesm status --storage "$STORAGE" 2>/dev/null | grep -q active; then
    log "ERROR: storage $STORAGE is not active. Nothing was changed."
    exit 1
fi
mkdir -p "$BUILD_DIR"
if [ -f "$PUBKEY_IN" ]; then
    mv -f "$PUBKEY_IN" "$PUBKEY"
fi
if [ ! -f "$PUBKEY" ] || ! ssh-keygen -l -f "$PUBKEY" > /dev/null 2>&1 || ! grep -q '^ssh-ed25519 ' "$PUBKEY"; then
    log "ERROR: $PUBKEY is missing or not an ed25519 public key. Nothing was changed."
    exit 1
fi
log "OK 1: host, VM ID, IP, storage and key checks passed (key $(ssh-keygen -l -f "$PUBKEY" | awk '{print $2}'))"

# ---------------- 2. Image download and checksum ----------------
cd "$BUILD_DIR" || fail "cannot enter $BUILD_DIR"
if ! curl -fsSL -o SHA256SUMS "$IMG_BASE/SHA256SUMS"; then
    fail "could not download SHA256SUMS"
fi
if ! grep -E " \*?$IMG_FILE\$" SHA256SUMS | sed 's/ \*/  /' > "$IMG_FILE.sha256" || [ ! -s "$IMG_FILE.sha256" ]; then
    fail "$IMG_FILE is not listed in SHA256SUMS"
fi
if [ -f "$IMG_FILE" ] && sha256sum -c --status "$IMG_FILE.sha256"; then
    log "OK 2: $IMG_FILE already downloaded and checksum matches"
else
    rm -f "$IMG_FILE"
    if ! curl -fsSL -o "$IMG_FILE" "$IMG_BASE/$IMG_FILE"; then
        fail "image download failed"
    fi
    if ! sha256sum -c --status "$IMG_FILE.sha256"; then
        rm -f "$IMG_FILE"
        fail "image checksum does not match Ubuntu's SHA256SUMS, file deleted"
    fi
    log "OK 2: $IMG_FILE downloaded and checksum matches"
fi

# ---------------- 3. Create the VM ----------------
if ! qm create "$VMID" --name "$VM_NAME" --ostype l26 --machine q35 --cpu host \
        --sockets 1 --cores "$CORES" --memory "$MEMORY_MB" --balloon "$BALLOON_MIN_MB" \
        --scsihw virtio-scsi-single --agent enabled=1 \
        --net0 "virtio,bridge=$BRIDGE,firewall=0" \
        --serial0 socket --vga serial0 --onboot 1 > /dev/null; then
    fail "qm create failed"
fi
CREATED="yes"
if ! qm set "$VMID" --scsi0 "$STORAGE:0,import-from=$BUILD_DIR/$IMG_FILE,discard=on,iothread=1" > /dev/null; then
    fail "system disk import failed"
fi
if ! qm disk resize "$VMID" scsi0 "${SYS_DISK_GB}G" > /dev/null; then
    fail "system disk resize to ${SYS_DISK_GB}G failed"
fi
if ! qm set "$VMID" --scsi1 "$STORAGE:$SCRATCH_GB,discard=on,iothread=1" > /dev/null; then
    fail "scratch disk create failed"
fi
if ! qm set "$VMID" --ide2 "$STORAGE:cloudinit" --boot order=scsi0 > /dev/null; then
    fail "cloud-init drive or boot order failed"
fi
log "OK 3: VM $VMID created: $CORES cores, $MEMORY_MB MB RAM (balloon minimum $BALLOON_MIN_MB MB), scsi0 ${SYS_DISK_GB}G and scsi1 ${SCRATCH_GB}G on $STORAGE, $BRIDGE untagged"

# ---------------- 4. Cloud-init ----------------
if ! qm set "$VMID" --ciuser "$VM_USER" --sshkeys "$PUBKEY" \
        --ipconfig0 "ip=$VM_IP/$VM_CIDR,gw=$VM_GW" --nameserver "$VM_DNS" > /dev/null; then
    fail "cloud-init settings failed"
fi
log "OK 4: cloud-init set: user $VM_USER, desktop key, $VM_IP/$VM_CIDR via $VM_GW, DNS $VM_DNS"

# ---------------- 5. Boot and wait for SSH ----------------
if ! qm start "$VMID"; then
    fail "VM $VMID did not start"
fi
log "OK 5: VM $VMID started, waiting up to $SSH_WAIT_SEC seconds for SSH on $VM_IP"
WAITED=0
until timeout 3 bash -c "echo > /dev/tcp/$VM_IP/22" 2> /dev/null; do
    sleep 10
    WAITED=$((WAITED + 13))
    if [ "$WAITED" -ge "$SSH_WAIT_SEC" ]; then
        fail "no SSH on $VM_IP after $SSH_WAIT_SEC seconds"
    fi
done
FP="$(ssh-keyscan -t ed25519 "$VM_IP" 2> /dev/null | ssh-keygen -l -f - 2> /dev/null | awk '{print $2}')"
log "OK 5: SSH is up on $VM_IP after about $WAITED seconds (host key $FP)"
log "DONE: VM $VMID $VM_NAME is running. Log in from the desktop as $VM_USER@$VM_IP."
exit 0

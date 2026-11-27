#!/bin/bash
# ==========================================================
# Script:  build-vm206-vaultwarden-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    R730 (****-hv01), run as root
# Purpose: Build VM 206 (Vaultwarden-01) from the Debian 13
#          cloud image (SHA512 checked) with the same method
#          as VM 205: custom cloud-init user-data, user
#          **** with passwordless sudo, key-only SSH
#          (desktop and laptop keys), static 10.10.50.206,
#          timezone America/Chicago. Refuses to run if VMID
#          206 or 10.10.50.206 is already in use. Prints no
#          secrets.
# ==========================================================

EXPECTED_HOST="****-hv01"
VMID=206
VM_NAME="Vaultwarden-01"
VM_DESC="Vaultwarden password manager (internal only)"
CORES=2
MEMORY=2048
DISK_SIZE="32G"
STORAGE="local-lvm"
SNIP_STORE="local"
SNIP_NAME="vm206-user.yaml"
BRIDGE="vmbr0"
VM_IP="10.10.50.206"
VM_CIDR="24"
GATEWAY="10.10.50.1"
DNS="10.10.50.1"
TIMEZONE="America/Chicago"
CI_USER="****"
KEY_FILE="/root/.ssh/authorized_keys"
KEY_LABELS="****@SteelByte steelybyte-laptop"
IMG_BASE="https://cloud.debian.org/images/cloud/trixie/latest"
IMG_NAME="debian-13-genericcloud-amd64.qcow2"
WORK_DIR="/root/vm206-build"
LOG_FILE="/root/build-vm206-vaultwarden-$(date +%Y%m%d-%H%M%S).log"
CREATED=0

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    if [ "$CREATED" -eq 1 ]; then
        log "Removing incomplete VM $VMID created by this run"
        qm stop "$VMID" >>"$LOG_FILE" 2>&1
        qm destroy "$VMID" --purge >>"$LOG_FILE" 2>&1
    fi
    log "FAILED. Log: $LOG_FILE"
    exit 1
}

log "=== Pre-checks ==="
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    log "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing changed."
    exit 1
else
    log "Host OK: $EXPECTED_HOST"
fi
if qm status "$VMID" >/dev/null 2>&1 || pct status "$VMID" >/dev/null 2>&1; then
    log "ERROR: VMID $VMID already exists. Nothing changed."
    exit 1
elif ping -c 2 -W 1 "$VM_IP" >/dev/null 2>&1; then
    log "ERROR: $VM_IP answers ping (in use). Nothing changed."
    exit 1
else
    log "VMID $VMID and $VM_IP are free"
fi

mkdir -p "$WORK_DIR"
KEYS_TMP="$WORK_DIR/vm206-keys.txt"
: > "$KEYS_TMP"
for LABEL in $KEY_LABELS; do
    MATCHES=$(tr -d '\r' < "$KEY_FILE" 2>/dev/null | sed 's/^[[:space:]]*//' | \
              grep -E '^(ssh-|ecdsa-)' | awk -v l="$LABEL" '$NF == l' | sort -u)
    if [ -n "$MATCHES" ]; then
        echo "$MATCHES" >> "$KEYS_TMP"
        log "Public key found: $LABEL ($(echo "$MATCHES" | wc -l) line)"
    else
        log "ERROR: public key $LABEL not found in $KEY_FILE. Nothing changed."
        exit 1
    fi
done

log "=== Snippet storage ==="
if pvesm status --content snippets 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$SNIP_STORE"; then
    log "Storage $SNIP_STORE allows snippets"
else
    log "ERROR: storage $SNIP_STORE does not allow snippets (VM 205 build enabled it; check pvesm). Nothing changed."
    exit 1
fi
SNIP_PATH=$(pvesm path "$SNIP_STORE:snippets/$SNIP_NAME" 2>/dev/null)
if [ -n "$SNIP_PATH" ] && mkdir -p "$(dirname "$SNIP_PATH")"; then
    log "Snippet path: $SNIP_PATH"
else
    log "ERROR: could not resolve snippet path. Nothing changed."
    exit 1
fi
if [ -e "$SNIP_PATH" ]; then
    log "ERROR: $SNIP_PATH already exists. Nothing changed."
    exit 1
fi

{
    echo "#cloud-config"
    echo "hostname: $VM_NAME"
    echo "fqdn: $VM_NAME"
    echo "manage_etc_hosts: true"
    echo "timezone: $TIMEZONE"
    echo "users:"
    echo "  - name: $CI_USER"
    echo "    shell: /bin/bash"
    echo "    lock_passwd: true"
    echo "    sudo: \"ALL=(ALL) NOPASSWD:ALL\""
    echo "    ssh_authorized_keys:"
    while read -r KEY; do
        echo "      - \"$KEY\""
    done < "$KEYS_TMP"
    echo "ssh_pwauth: false"
    echo "disable_root: true"
    echo "package_upgrade: true"
} > "$SNIP_PATH"
chmod 600 "$SNIP_PATH"
log "User-data snippet written (key lines hidden):"
grep -vE '^\s+- "(ssh-|ecdsa-)' "$SNIP_PATH" | tee -a "$LOG_FILE"

log "=== Image ==="
if wget -q -O "$WORK_DIR/$IMG_NAME" "$IMG_BASE/$IMG_NAME" && \
   wget -q -O "$WORK_DIR/SHA512SUMS" "$IMG_BASE/SHA512SUMS"; then
    log "Downloaded $IMG_NAME and SHA512SUMS"
else
    rm -f "$SNIP_PATH"
    log "ERROR: download failed. Snippet removed. Nothing else changed."
    exit 1
fi
if (cd "$WORK_DIR" && grep " $IMG_NAME\$" SHA512SUMS | sha512sum -c - >>"$LOG_FILE" 2>&1); then
    log "Checksum OK"
else
    rm -f "$SNIP_PATH"
    log "ERROR: checksum mismatch or missing. Snippet removed. Nothing else changed."
    exit 1
fi

log "=== Create VM $VMID ==="
if qm create "$VMID" --name "$VM_NAME" --description "$VM_DESC" --ostype l26 \
     --cores "$CORES" --cpu x86-64-v2-AES --memory "$MEMORY" \
     --net0 "virtio,bridge=$BRIDGE,firewall=1" --scsihw virtio-scsi-single \
     --agent enabled=1 --serial0 socket --vga serial0 --onboot 1 >>"$LOG_FILE" 2>&1; then
    CREATED=1
    log "VM $VMID created"
else
    fail "qm create failed"
fi

if qm set "$VMID" --scsi0 "$STORAGE:0,import-from=$WORK_DIR/$IMG_NAME,iothread=1,discard=on" >>"$LOG_FILE" 2>&1; then
    log "Disk imported to $STORAGE"
else
    fail "disk import failed"
fi

if qm disk resize "$VMID" scsi0 "$DISK_SIZE" >>"$LOG_FILE" 2>&1; then
    log "Disk resized to $DISK_SIZE"
else
    fail "disk resize failed"
fi

if qm set "$VMID" --ide2 "$STORAGE:cloudinit" --boot order=scsi0 \
     --cicustom "user=$SNIP_STORE:snippets/$SNIP_NAME" \
     --ipconfig0 "ip=$VM_IP/$VM_CIDR,gw=$GATEWAY" --nameserver "$DNS" >>"$LOG_FILE" 2>&1; then
    log "Cloud-init set: custom user-data, $VM_IP/$VM_CIDR, gw $GATEWAY, dns $DNS"
else
    fail "cloud-init settings failed"
fi

if qm start "$VMID" >>"$LOG_FILE" 2>&1; then
    log "VM $VMID started (first boot runs a package upgrade)"
else
    fail "qm start failed"
fi
CREATED=0

log "=== Wait for SSH on $VM_IP (up to 5 minutes) ==="
for i in $(seq 1 60); do
    if timeout 3 bash -c "</dev/tcp/$VM_IP/22" 2>/dev/null; then
        log "SSH port open after about $((i * 5)) seconds"
        qm config "$VMID" | grep -vE '^(sshkeys|cipassword|smbios1|vmgenid)' | tee -a "$LOG_FILE"
        log "DONE. VM $VMID built. Log: $LOG_FILE"
        exit 0
    fi
    sleep 5
done
log "ERROR: SSH not open on $VM_IP after 5 minutes. VM left running for checking."
log "FAILED. Log: $LOG_FILE"
exit 1

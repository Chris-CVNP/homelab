#!/bin/bash
# ==========================================================
# Script:  rebuild-vm205-firefly-v3.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    R730 (****-hv01), run as root
# Purpose: Rebuild VM 205 (****-Precision-UAS-Services-
#          Accounting) from the Debian 13 cloud image with a
#          custom cloud-init user-data snippet so user ****
#          gets passwordless sudo. SSH stays key-only (desktop
#          and laptop keys only, password login off). Removes
#          the empty VM 205 from the first build only if its
#          name matches. Prints no secrets.
# ==========================================================

EXPECTED_HOST="****-hv01"
VMID=205
VM_NAME="****-Accounting"
VM_DESC="**** Precision UAS Services Accounting"
CORES=2
MEMORY=4096
DISK_SIZE="32G"
STORAGE="local-lvm"
SNIP_STORE="local"
SNIP_NAME="vm205-user.yaml"
BRIDGE="vmbr0"
VM_IP="10.10.50.205"
VM_CIDR="24"
GATEWAY="10.10.50.1"
DNS="10.10.50.1"
CI_USER="****"
KEY_FILE="/root/.ssh/authorized_keys"
KEY_LABELS="****@SteelByte steelybyte-laptop"
IMG_BASE="https://cloud.debian.org/images/cloud/trixie/latest"
IMG_NAME="debian-13-genericcloud-amd64.qcow2"
WORK_DIR="/root/firefly-build"
LOG_FILE="/root/rebuild-vm205-firefly-$(date +%Y%m%d-%H%M%S).log"
CREATED=0

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    if [ "$CREATED" -eq 1 ]; then
        log "Removing incomplete VM $VMID created by this run"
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

mkdir -p "$WORK_DIR"
KEYS_TMP="$WORK_DIR/vm205-keys.txt"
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
    log "Storage $SNIP_STORE already allows snippets"
else
    CUR=$(pvesh get "/storage/$SNIP_STORE" --output-format json 2>/dev/null | \
          python3 -c 'import json,sys; print(json.load(sys.stdin).get("content",""))')
    if [ -n "$CUR" ] && pvesm set "$SNIP_STORE" --content "$CUR,snippets" >>"$LOG_FILE" 2>&1; then
        log "Added snippets to $SNIP_STORE (was: $CUR)"
    else
        log "ERROR: could not enable snippets on $SNIP_STORE. Nothing changed."
        exit 1
    fi
fi
SNIP_PATH=$(pvesm path "$SNIP_STORE:snippets/$SNIP_NAME" 2>/dev/null)
if [ -n "$SNIP_PATH" ] && mkdir -p "$(dirname "$SNIP_PATH")"; then
    log "Snippet path: $SNIP_PATH"
else
    log "ERROR: could not resolve snippet path. Nothing changed."
    exit 1
fi

{
    echo "#cloud-config"
    echo "hostname: $VM_NAME"
    echo "fqdn: $VM_NAME"
    echo "manage_etc_hosts: true"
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

log "=== Remove first build of VM $VMID ==="
if qm status "$VMID" >/dev/null 2>&1; then
    CUR_NAME=$(qm config "$VMID" | awk '/^name:/ {print $2}')
    if [ "$CUR_NAME" != "$VM_NAME" ]; then
        log "ERROR: VM $VMID is named '$CUR_NAME', not $VM_NAME. Nothing removed."
        exit 1
    fi
    if qm stop "$VMID" >>"$LOG_FILE" 2>&1 && qm destroy "$VMID" --purge >>"$LOG_FILE" 2>&1; then
        log "Old VM $VMID stopped and removed"
    else
        log "ERROR: could not remove old VM $VMID"
        exit 1
    fi
    sleep 5
else
    log "No existing VM $VMID"
fi

if pct status "$VMID" >/dev/null 2>&1 || ping -c 2 -W 1 "$VM_IP" >/dev/null 2>&1; then
    log "ERROR: VMID $VMID or $VM_IP still in use. Not building."
    exit 1
else
    log "VMID $VMID and $VM_IP are free"
fi

log "=== Image ==="
if [ -f "$WORK_DIR/$IMG_NAME" ] && [ -f "$WORK_DIR/SHA512SUMS" ]; then
    log "Using image downloaded by the first build"
elif wget -q -O "$WORK_DIR/$IMG_NAME" "$IMG_BASE/$IMG_NAME" && \
     wget -q -O "$WORK_DIR/SHA512SUMS" "$IMG_BASE/SHA512SUMS"; then
    log "Downloaded $IMG_NAME and SHA512SUMS"
else
    log "ERROR: download failed"
    exit 1
fi
if (cd "$WORK_DIR" && grep " $IMG_NAME\$" SHA512SUMS | sha512sum -c - >>"$LOG_FILE" 2>&1); then
    log "Checksum OK"
else
    log "ERROR: checksum mismatch or missing"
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
        log "DONE. VM $VMID rebuilt. Log: $LOG_FILE"
        exit 0
    fi
    sleep 5
done
log "ERROR: SSH not open on $VM_IP after 5 minutes. VM left running for checking."
log "FAILED. Log: $LOG_FILE"
exit 1

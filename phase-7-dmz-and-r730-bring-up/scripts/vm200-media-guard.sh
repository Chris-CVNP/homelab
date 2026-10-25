#!/bin/bash
#
# Script:   vm200-media-guard.sh
# Author:   SteelByte
# Date:     2026-10-10
# Purpose:  Proxmox hookscript for VM 200. Before the VM starts, check that
#           the media dataset is really mounted. If it is not, refuse the
#           start, so Jellyfin never scans an empty folder and drops the
#           library from its database.
# Usage:    Installed once on the R320 (see Plan 2, optional step):
#             cp vm200-media-guard.sh /var/lib/vz/snippets/
#             chmod +x /var/lib/vz/snippets/vm200-media-guard.sh
#             qm set 200 --hookscript local:snippets/vm200-media-guard.sh
#           Proxmox then calls it by itself as: <script> <vmid> <phase>
# Notes:    Only the pre-start phase does anything. Every other phase exits 0.
#           To start the VM anyway in an emergency, remove the hook:
#             qm set 200 --delete hookscript
#

# ---------------- Variables ----------------
MEDIA_DIR="${MEDIA_DIR:-/mnt/pve/ripshare}"
MEDIA_DATASET="${MEDIA_DATASET:-rpool/ripshare}"
LOG_FILE="${LOG_FILE:-/var/log/vm200-media-guard.log}"
VM_ID="$1"
PHASE="$2"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

# ---------------- Main ----------------
if [ "$PHASE" != "pre-start" ]; then
    exit 0
fi

MOUNTED_FROM=$(findmnt -n -o SOURCE --target "$MEDIA_DIR" 2>/dev/null)

if mountpoint -q "$MEDIA_DIR" && [ "$MOUNTED_FROM" = "$MEDIA_DATASET" ]; then
    log "OK: $MEDIA_DATASET is mounted at $MEDIA_DIR. VM $VM_ID may start."
    exit 0
else
    log "ERROR: $MEDIA_DATASET is not mounted at $MEDIA_DIR (found: ${MOUNTED_FROM:-nothing}). VM $VM_ID start refused. Fix with: zfs mount $MEDIA_DATASET"
    exit 1
fi

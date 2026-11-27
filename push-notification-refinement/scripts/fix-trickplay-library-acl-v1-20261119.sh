#!/bin/bash
#
# Script:   fix-trickplay-library-acl-v1-20261119.sh
# Author:   SteelByte
# Date:     2026-11-19
# Host:     R320 (Proxmox host). Run as root.
# Purpose:  Let Jellyfin on VM 200 (user jellyfin, uid 124, gid 125) create
#           its trickplay folders next to the media. The library is shared
#           to VM 200 over virtiofs, where ownership is by number: the library
#           is 1000:1000 (****), so Jellyfin was refused about 1,400
#           times every night at 03:00, which also filled the Wazuh agent
#           buffer on VM 200.
#           1. Saves every current ACL in the library to a restore file.
#           2. Adds an ACL entry for group 125 (rwx) and a matching default
#              ACL on every library folder. Owners and modes are not changed;
#              files are not touched. New folders inherit the default ACL.
#           3. Installs an hourly timer (ripshare-acl-heal) that re-applies
#              the entry, because an upload that sets folder modes (rsync -p)
#              can narrow the ACL mask on new folders.
#           Restores the saved ACLs automatically if anything fails.
# Usage:    bash /root/fix-trickplay-library-acl-v1-20261119.sh
# Undo:     setfacl --restore=<the restore file this script prints>
#           systemctl disable --now ripshare-acl-heal.timer
#

# ---------------- Variables ----------------
LIB="/mnt/pve/ripshare/movies"
MNT="/mnt/pve/ripshare"
DATASET="rpool/ripshare"
JF_GID="125"
STAMP="$(date '+%Y%m%d-%H%M%S')"
ACL_BAK="/root/ripshare-acl-restore-$STAMP.txt"
HEAL="/usr/local/sbin/ripshare-acl-heal.sh"
UNIT_DIR="/etc/systemd/system"
LOG_FILE="/var/log/fix-trickplay-library-acl.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore_and_exit() {
    log "FAILED: $1"
    if [ -s "$ACL_BAK" ]; then
        ( cd "$(dirname "$LIB")" && setfacl --restore="$ACL_BAK" )
        log "RESTORED: library ACLs put back from $ACL_BAK"
    fi
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if ! command -v setfacl > /dev/null || ! command -v getfacl > /dev/null; then
    log "ERROR: setfacl/getfacl not installed. Nothing was changed."
    exit 1
fi
if [ "$(findmnt -n -o SOURCE --target "$MNT" 2>/dev/null)" != "$DATASET" ] || [ ! -d "$LIB" ]; then
    log "ERROR: $DATASET is not mounted at $MNT, or $LIB is missing. Nothing was changed."
    exit 1
fi
if [ "$(zfs get -H -o value acltype "$DATASET" 2>/dev/null)" != "posix" ]; then
    log "ERROR: $DATASET does not have acltype=posix. Nothing was changed."
    exit 1
fi
NDIRS=$(find "$LIB" -type d | wc -l)
log "OK: $DATASET mounted, ACLs supported, $NDIRS library folders."

# ---------------- Save current ACLs ----------------
if ( cd "$(dirname "$LIB")" && getfacl -R -p "$(basename "$LIB")" > "$ACL_BAK" ) && [ -s "$ACL_BAK" ]; then
    log "OK: current ACLs saved to $ACL_BAK"
else
    log "ERROR: could not save the current ACLs. Nothing was changed."
    exit 1
fi

# ---------------- Apply ----------------
if find "$LIB" -type d -exec setfacl -m "g:$JF_GID:rwx,d:g:$JF_GID:rwx" {} + ; then
    log "OK: group $JF_GID rwx plus default ACL added on all $NDIRS folders."
else
    restore_and_exit "setfacl failed."
fi
MISSING=$(find "$LIB" -type d -exec sh -c 'A=$(getfacl -pn "$1" 2>/dev/null); echo "$A" | grep -q "^group:'"$JF_GID"':rwx" && echo "$A" | grep -q "^mask::rwx" || echo "$1"' _ {} \; | wc -l)
if [ "$MISSING" = "0" ]; then
    log "OK: verified, every folder has group:$JF_GID:rwx (effective)."
else
    restore_and_exit "$MISSING folders do not show group:$JF_GID:rwx."
fi
getfacl -pn "$LIB/Movies" 2>/dev/null | tee -a "$LOG_FILE"

# ---------------- Hourly heal timer ----------------
cat > "$HEAL" <<HEALEOF
#!/bin/bash
# ripshare-acl-heal.sh: re-applies Jellyfin's (gid $JF_GID) write ACL on library folders.
# Installed 2026-11-19 by fix-trickplay-library-acl-v1-20261119.sh (author SteelByte).
LIB="$LIB"
if [ -d "\$LIB" ]; then
    find "\$LIB" -type d -exec setfacl -m "g:$JF_GID:rwx,d:g:$JF_GID:rwx" {} +
else
    echo "ripshare-acl-heal: \$LIB not found" >&2
    exit 1
fi
HEALEOF
chmod 755 "$HEAL"
cat > "$UNIT_DIR/ripshare-acl-heal.service" <<UEOF
[Unit]
Description=Re-apply Jellyfin write ACL on the movie library

[Service]
Type=oneshot
ExecStart=$HEAL
UEOF
cat > "$UNIT_DIR/ripshare-acl-heal.timer" <<TEOF
[Unit]
Description=Hourly re-apply of Jellyfin write ACL on the movie library

[Timer]
OnCalendar=hourly
Persistent=true

[Install]
WantedBy=timers.target
TEOF
if systemctl daemon-reload && systemctl enable --now ripshare-acl-heal.timer && systemctl start ripshare-acl-heal.service; then
    log "OK: ripshare-acl-heal.timer enabled (hourly) and ran once: $(systemctl is-active ripshare-acl-heal.timer)"
else
    restore_and_exit "could not install or run the heal timer."
fi

log "DONE: Jellyfin can create folders in the library. Restore file: $ACL_BAK"
exit 0

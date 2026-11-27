#!/bin/bash
#
# Script:   install-library-key-r320.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Stage B on the R320: let VM 204 (RipEncode-01) add finished
#           encodes to the Jellyfin library and nothing else.
#           The key is limited by rrsync to write-only, no deletes, inside
#           /mnt/pve/ripshare/movies, from 10.10.50.204 only, no shell,
#           no forwarding. Backs up authorized_keys first and restores it
#           if the result does not verify.
# Usage:    bash /root/install-library-key-r320.sh    (run as root on the R320)
#           Needs /root/vm204-library.pub copied from VM 204 first.
#

# ---------------- Variables ----------------
EXPECTED_HOST="STEELBYTE-R320"
PUBKEY_IN="/root/vm204-library.pub"
AUTH_KEYS="/root/.ssh/authorized_keys"
LIBRARY="/mnt/pve/ripshare/movies"
FROM_IP="10.10.50.204"
STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_FILE="/var/log/install-library-key-r320.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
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
if [ ! -f "$PUBKEY_IN" ] || ! grep -q '^ssh-ed25519 ' "$PUBKEY_IN" || ! ssh-keygen -l -f "$PUBKEY_IN" > /dev/null 2>&1; then
    log "ERROR: $PUBKEY_IN is missing or not an ed25519 public key. Nothing was changed."
    exit 1
fi
if [ ! -d "$LIBRARY" ] || ! /usr/bin/rrsync -h 2>&1 | grep -q -- '-no-del'; then
    log "ERROR: $LIBRARY is missing or rrsync has no -no-del option. Nothing was changed."
    exit 1
fi

# ---------------- Install ----------------
KEYBODY="$(awk '{print $1, $2}' "$PUBKEY_IN")"
LINE="from=\"$FROM_IP\",command=\"/usr/bin/rrsync -wo -no-del $LIBRARY\",restrict $KEYBODY vm204-library"
touch "$AUTH_KEYS"
chmod 600 "$AUTH_KEYS"
if grep -qF "$KEYBODY" "$AUTH_KEYS"; then
    log "OK: this key is already in $AUTH_KEYS, nothing changed"
else
    cp -p "$AUTH_KEYS" "$AUTH_KEYS.bak-$STAMP"
    echo "$LINE" >> "$AUTH_KEYS"
    if [ "$(grep -cF "$KEYBODY" "$AUTH_KEYS")" -eq 1 ] \
       && [ "$(wc -l < "$AUTH_KEYS")" -eq $(( $(wc -l < "$AUTH_KEYS.bak-$STAMP") + 1 )) ] \
       && ssh-keygen -l -f "$AUTH_KEYS" > /dev/null 2>&1; then
        log "OK: key $(ssh-keygen -l -f "$PUBKEY_IN" | awk '{print $2}') added: from $FROM_IP only, rrsync -wo -no-del $LIBRARY (backup $AUTH_KEYS.bak-$STAMP)"
    else
        cp -p "$AUTH_KEYS.bak-$STAMP" "$AUTH_KEYS"
        log "ERROR: the new line did not verify, $AUTH_KEYS restored"
        exit 1
    fi
fi
rm -f "$PUBKEY_IN"
log "DONE: VM 204 can add files to $LIBRARY and cannot delete or read anything."
exit 0

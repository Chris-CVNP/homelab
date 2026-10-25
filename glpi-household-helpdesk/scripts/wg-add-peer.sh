#!/bin/bash
#
# Script:   wg-add-peer.sh
# Author:   SteelByte
# Date:     2026-10-03
# Purpose:  Add one WireGuard phone peer. Generates the phone's key pair in
#           memory on the Proxmox host, builds the phone's configuration,
#           shows it as a QR code to scan, then destroys all key material.
# Usage:    Run as root on the Proxmox host:  /root/wg-add-peer.sh
# Notes:    No secret is written to disk, to the log, or to the terminal as
#           text. The pre-shared key is generated in pfSense and entered at
#           a hidden prompt. The QR code is the private key in visual form,
#           so it must not be screenshotted.
#

# ---------------- Variables ----------------
PEER_IP="10.10.55.5"
PEER_LABEL="Phone-GLPI-User1"
PEER_PROFILE="GLPI"
PEER_ALLOWED_IPS="10.10.50.201/32"
ENDPOINT="********:*****"    # masked for publication: set to the VPN hostname and listening port before use
KEEPALIVE="25"
WORK_DIR="/dev/shm/wgpeer"
LOG_FILE="/var/log/wg-add-peer.log"
KEY_REGEX='^[A-Za-z0-9+/]{43}=$'

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

cleanup() {
    rm -rf "$WORK_DIR"
    unset PSK SERVER_PUB
}
trap cleanup EXIT

# ---------------- Pre-flight checks ----------------
if [ "$EUID" -ne 0 ]; then
    echo "ERROR: run this script as root."
    exit 1
fi

log "START: add peer $PEER_LABEL at $PEER_IP, profile $PEER_PROFILE"

for TOOL in wg qrencode; do
    if command -v "$TOOL" > /dev/null 2>&1; then
        log "OK: $TOOL found"
    else
        log "ERROR: $TOOL is not installed. Nothing was changed."
        exit 1
    fi
done

if [ -d /dev/shm ]; then
    log "OK: /dev/shm is available"
else
    log "ERROR: /dev/shm does not exist. Nothing was changed."
    exit 1
fi

# ---------------- Generate the phone's key pair in memory ----------------
umask 077
rm -rf "$WORK_DIR"
if mkdir -m 700 "$WORK_DIR"; then
    log "OK: created memory-backed work folder $WORK_DIR"
else
    log "ERROR: could not create $WORK_DIR"
    exit 1
fi

if wg genkey > "$WORK_DIR/client.key" && wg pubkey < "$WORK_DIR/client.key" > "$WORK_DIR/client.pub"; then
    log "OK: key pair generated (private key stays in memory)"
else
    log "ERROR: key generation failed"
    exit 1
fi

echo
echo "================================================================"
echo "PHONE PUBLIC KEY (not secret). Paste into the pfSense peer's"
echo "Public Key field:"
echo
cat "$WORK_DIR/client.pub"
echo "================================================================"
echo

# ---------------- Collect the two values from pfSense ----------------
read -rs -p "Paste the Pre-Shared Key from the pfSense peer, then press Enter (input is hidden): " PSK < /dev/tty
echo
PSK="${PSK//[[:space:]]/}"
if [[ "$PSK" =~ $KEY_REGEX ]]; then
    log "OK: pre-shared key accepted (value not shown or logged)"
else
    log "ERROR: pre-shared key is not a valid 44-character WireGuard key. Run the script again."
    exit 1
fi

read -r -p "Paste the tun_wg0 Public Key from pfSense, then press Enter: " SERVER_PUB < /dev/tty
SERVER_PUB="${SERVER_PUB//[[:space:]]/}"
if [[ "$SERVER_PUB" =~ $KEY_REGEX ]]; then
    log "OK: tunnel public key format is valid"
else
    log "ERROR: tunnel public key is not a valid 44-character WireGuard key. Run the script again."
    exit 1
fi

if [ "$SERVER_PUB" = "$(cat "$WORK_DIR/client.pub")" ]; then
    log "ERROR: that is the phone's public key, not the tun_wg0 public key. Run the script again."
    exit 1
elif [ "$SERVER_PUB" = "$PSK" ]; then
    log "ERROR: the pre-shared key was pasted as the tunnel public key. Run the script again."
    exit 1
else
    log "OK: tunnel public key is distinct from the phone's keys"
fi

# ---------------- Build and check the phone's configuration ----------------
if printf '[Interface]\nPrivateKey = %s\nAddress = %s/32\n\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = %s\nEndpoint = %s\nPersistentKeepalive = %s\n' \
    "$(cat "$WORK_DIR/client.key")" "$PEER_IP" "$SERVER_PUB" "$PSK" \
    "$PEER_ALLOWED_IPS" "$ENDPOINT" "$KEEPALIVE" > "$WORK_DIR/client.conf"; then
    log "OK: configuration built in memory"
else
    log "ERROR: could not build the configuration"
    exit 1
fi

SECRET_LINES=$(grep -c -E "^(PrivateKey|PresharedKey) = .{44}$" "$WORK_DIR/client.conf")
if [ "$SECRET_LINES" -eq 2 ]; then
    log "OK: both secret lines are present"
else
    log "ERROR: expected 2 secret lines in the configuration, found $SECRET_LINES"
    exit 1
fi

echo
echo "Configuration, secret lines withheld:"
grep -v -E "PrivateKey|PresharedKey" "$WORK_DIR/client.conf"
echo

# ---------------- Show the QR code ----------------
echo "Scan this with the WireGuard app on the phone. Do NOT screenshot it."
echo
if qrencode -t ansiutf8 < "$WORK_DIR/client.conf"; then
    log "OK: QR code displayed"
else
    log "ERROR: qrencode failed"
    exit 1
fi

echo
read -r -p "Press Enter AFTER the phone has saved the tunnel. This wipes the keys and clears the screen: " _ < /dev/tty

# ---------------- Destroy key material ----------------
cleanup
clear
printf '\033[3J'
if [ -d "$WORK_DIR" ]; then
    log "ERROR: $WORK_DIR still exists. Remove it by hand."
    exit 1
else
    log "OK: key material destroyed, $WORK_DIR removed"
fi

log "DONE: $PEER_LABEL at $PEER_IP. The phone holds the only copy of its private key."
exit 0

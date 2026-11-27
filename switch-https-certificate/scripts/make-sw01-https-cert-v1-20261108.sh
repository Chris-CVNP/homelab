#!/bin/bash
#
# Script:   make-sw01-https-cert-v1-20261108.sh
# Author:   SteelByte
# Date:     2026-11-08
# Purpose:  Build an HTTPS certificate for the 3850 web UI (STEELBYTE-SW-01,
#           10.10.20.2). IOS XE 16.6 cannot create self-signed certificates
#           after 2020 (Cisco bug CSCvi48253), so the certificate is made here:
#           a small private CA (limited by name constraints to the switch's
#           address and name only), a 2048-bit switch key and a switch
#           certificate valid 825 days. The switch key is written only in
#           3DES-encrypted PEM form, protected by a passphrase you type
#           (not shown), which is the format the switch import needs.
#           Verifies the chain and a real TLS handshake before finishing.
# Usage:    bash /root/make-sw01-https-cert-v1-20261108.sh   (root on the R320)
#

# ---------------- Variables ----------------
EXPECTED_HOST="STEELBYTE-R320"
OUT_DIR="/root/sw01-https"
SW_IP="10.10.20.2"
SW_DNS="STEELBYTE-SW-01.****.local"
SW_CN="STEELBYTE-SW-01"
CA_DAYS=3650
SW_DAYS=825
TEST_PORT=44333
LOG_FILE="/var/log/make-sw01-https-cert.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    rm -f "$OUT_DIR/sw01.key" "$OUT_DIR/test.pass"
    exit 1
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
if ! command -v openssl > /dev/null; then
    echo "ERROR: openssl is not installed. Nothing was changed."
    exit 1
fi
if [ -e "$OUT_DIR" ]; then
    log "ERROR: $OUT_DIR already exists. Nothing was changed."
    exit 1
fi
umask 077
mkdir -p "$OUT_DIR" || fail "could not create $OUT_DIR"
cd "$OUT_DIR" || fail "could not enter $OUT_DIR"

# ---------------- Extension files ----------------
cat > ca.ext <<EXT
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
nameConstraints = permitted;IP:${SW_IP}/255.255.255.255, permitted;DNS:${SW_DNS}
EXT
cat > sw01.ext <<EXT
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = IP:${SW_IP}, DNS:${SW_DNS}
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
EXT

# ---------------- Private CA ----------------
openssl genrsa -out ca.key 2048 2>/dev/null || fail "CA key generation failed"
openssl req -new -key ca.key -subj "/CN=SteelByte Switch CA" -out ca.csr 2>/dev/null || fail "CA request failed"
openssl x509 -req -in ca.csr -signkey ca.key -days "$CA_DAYS" -sha256 -extfile ca.ext -out ca.crt 2>/dev/null || fail "CA certificate failed"
log "OK: private CA created (valid $CA_DAYS days, limited to $SW_IP and $SW_DNS)"

# ---------------- Switch key and certificate ----------------
openssl genrsa -out sw01.key 2048 2>/dev/null || fail "switch key generation failed"
openssl req -new -key sw01.key -subj "/CN=${SW_CN}" -out sw01.csr 2>/dev/null || fail "switch request failed"
openssl x509 -req -in sw01.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days "$SW_DAYS" -sha256 -extfile sw01.ext -out sw01.crt 2>/dev/null \
    || fail "switch certificate failed"
log "OK: switch certificate created (valid $SW_DAYS days)"

# ---------------- Verify chain ----------------
openssl verify -CAfile ca.crt -purpose sslserver sw01.crt > /dev/null 2>&1 || fail "switch certificate does not verify against the CA"
openssl verify -CAfile ca.crt -verify_ip "$SW_IP" sw01.crt > /dev/null 2>&1 || fail "switch certificate does not verify for $SW_IP"
log "OK: certificate chain verifies for $SW_IP"

# ---------------- Real TLS handshake test (local only) ----------------
openssl s_server -accept "127.0.0.1:${TEST_PORT}" -cert sw01.crt -key sw01.key -www -quiet > /dev/null 2>&1 &
SPID=$!
sleep 1
if echo | openssl s_client -connect "127.0.0.1:${TEST_PORT}" -tls1_2 -CAfile ca.crt -verify_ip "$SW_IP" -verify_return_error > s_client.out 2>&1 \
   && grep -q 'Verify return code: 0 (ok)' s_client.out; then
    log "OK: TLS 1.2 handshake with this certificate verified"
else
    kill "$SPID" 2>/dev/null
    fail "TLS handshake test failed (see $OUT_DIR/s_client.out)"
fi
kill "$SPID" 2>/dev/null
rm -f s_client.out

# ---------------- Encrypt the switch key for the import ----------------
echo
echo "Type a one-time passphrase for the switch key (it is not shown). You will"
echo "type the same passphrase on the switch during the import."
if ! openssl rsa -in sw01.key -des3 -traditional -out sw01-key-3des.pem; then
    fail "key encryption failed"
fi
if ! head -3 sw01-key-3des.pem | grep -q 'DEK-Info: DES-EDE3-CBC'; then
    fail "encrypted key does not have the DES-EDE3-CBC header the switch needs"
fi
rm -f sw01.key sw01.csr ca.csr ca.srl
chmod 600 ca.key sw01-key-3des.pem
log "OK: switch key saved only in encrypted form ($OUT_DIR/sw01-key-3des.pem)"
log "DONE: files in $OUT_DIR: ca.crt, sw01.crt, sw01-key-3des.pem (ca.key kept for renewal, root only)"
exit 0

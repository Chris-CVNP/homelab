# Core Switch HTTPS Certificate Runbook

**Systems:** Cisco Catalyst 3850 STEELBYTE-SW-01 (management 10.10.20.2), Dell PowerEdge R320 (10.10.50.10)
**Plan items:** HTTPS certificate for the switch's web interface, made with a name-constrained private CA
**Completed:** November 8, 2026 for the certificate and the start of the import, a working HTTPS session not yet shown

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version].

## Purpose

This runbook documents how the switch's HTTPS certificate was made, written so another technician could repeat it:

- Part A: make and test the certificate on the R320
- Part B: check the management access list and the path to the switch
- Part C: start the import on the switch
- Part D: what is left

## Final State

The R320 has `/root/sw01-https`, readable by root only, with:

- `ca.crt`, the private CA's certificate, to be trusted on the desktop and laptop
- `ca.key`, the CA's key, kept for renewals
- `sw01.crt`, the switch's certificate
- `sw01-key-3des.pem`, the switch's key, encrypted with a one-time passphrase

There is no unencrypted copy of the switch's key.

## Part A: Make and Test the Certificate

**R320:**

```bash
bash /root/make-sw01-https-cert-v1-20261108.sh
```

The script, in order:

1. Stops without changing anything if it is not root on STEELBYTE-R320, if OpenSSL is missing, or if `/root/sw01-https` already exists
2. Writes the CA extensions, including the name constraints that permit only 10.10.20.2 and the switch's name, and the switch certificate's extensions, server authentication only with both names as subject alternative names
3. Makes the CA key and its self-signed certificate, valid 10 years
4. Makes the switch key and a certificate signed by the CA, valid 825 days
5. Verifies the switch certificate against the CA for server use and for 10.10.20.2
6. Starts `openssl s_server` on the R320's loopback with the switch certificate and runs a TLS 1.2 handshake to it with `s_client`, which must return `Verify return code: 0 (ok)`
7. Asks for a one-time passphrase at a hidden prompt and writes the switch key as a 3DES-encrypted traditional PEM, then checks for the `DEK-Info: DES-EDE3-CBC` header the switch import needs
8. Deletes the unencrypted key and the request files

If any step fails, the unencrypted key is deleted before the script stops. Expected:

```
OK: private CA created (valid 3650 days, limited to 10.10.20.2 and STEELBYTE-SW-01.****.local)
OK: switch certificate created (valid 825 days)
OK: certificate chain verifies for 10.10.20.2
OK: TLS 1.2 handshake with this certificate verified
OK: switch key saved only in encrypted form (/root/sw01-https/sw01-key-3des.pem)
DONE: files in /root/sw01-https: ca.crt, sw01.crt, sw01-key-3des.pem (ca.key kept for renewal, root only)
```

Check the name constraints on the CA:

**R320:**

```bash
openssl x509 -in /root/sw01-https/ca.crt -noout -ext nameConstraints
```

## Part B: Check the Management Access List and the Path to the Switch

**STEELBYTE-SW-01 (privileged EXEC):**

```
show access-lists MGMT-HOSTS
```

Observed:

```
Standard IP access list MGMT-HOSTS
    40 permit 10.10.55.4
    30 permit 10.10.55.2
    10 permit 10.10.65.11 (16 matches)
    20 permit 10.10.65.10
    50 deny   any log
```

The four permitted hosts are the desktop, the laptop, the laptop over WireGuard, and the phone over WireGuard. The laptop's address 10.10.65.10 is locked with a static DHCP mapping on pfSense, described as locked for the switch management access list, so a lease change cannot move it out of the list.

Check that the phone's WireGuard traffic reaches the switch:

**pfSense (shell):**

```
tcpdump -ni tun_wg0 -c 20 host 10.10.55.4 and host 10.10.20.2
```

The first capture returned 0 packets because no traffic was sent while it ran. A later capture showed 20 packets from 10.10.55.4 to 10.10.20.2 on the HTTPS port.

## Part C: Start the Import on the Switch

Turn on PKI debugging so the import shows its progress, then start the certificate import.

**STEELBYTE-SW-01 (privileged EXEC):**

```
terminal monitor
```

```
debug crypto pki messages
```

```
debug crypto pki transactions
```

```
debug crypto pki validation
```

```
configure terminal
```

**STEELBYTE-SW-01 (global configuration):**

```
crypto pki import SW01-HTTPS certificate
```

Observed: the switch asked for the base 64 encoded certificate and logged `CRYPTO_PKI: using private key SW01-HTTPS for enrollment`, which shows a key named SW01-HTTPS was already on the switch. The paste of `sw01.crt` and the end of the import are not recorded.

## Part D: What Is Left

Confirming the import finished, pointing the HTTPS server at the trustpoint, saving the configuration, fixing the browser error below, and trusting `ca.crt` on the desktop and laptop are not recorded. They are listed as open items rather than written out here, so this runbook shows only what is confirmed.

## Issues

### The switch cannot make a valid self-signed certificate

**Symptom:** the switch's own self-signed certificate cannot be relied on for its HTTPS web interface.
**Cause:** Cisco bug CSCvi48253 set self-signed certificates made by affected releases to expire on January 1, 2020, and affected releases cannot generate new ones after that date. The switch is out of support, so it cannot be updated to a fixed release.
**Fix:** a certificate made with OpenSSL and a private CA, which Cisco lists as a workaround.

### Firefox refuses the web interface with SSL_ERROR_NO_CYPHER_OVERLAP

**Symptom:** Firefox refused https://10.10.20.2 with SSL_ERROR_NO_CYPHER_OVERLAP at 17:45, before the import, and again at 19:13, nine minutes after the import was started.
**Cause:** not found yet. The error means the TLS handshake failed before any page was sent. Its plain meaning is that the browser and the server share no cipher suite, but Firefox also shows it for other handshake failures. Possible causes to check are the HTTPS server still using its old trustpoint, and the cipher suites the switch's HTTPS server offers compared with what a current browser accepts.
**Fix:** open.

## Open Items

- Confirm the import finished with `show crypto pki certificates SW01-HTTPS`, point the HTTPS server at the trustpoint if it is not already, save the configuration, and record the output here
- Find the cause of SSL_ERROR_NO_CYPHER_OVERLAP and get a trusted HTTPS session from the desktop
- Trust `ca.crt` on the desktop and laptop and confirm the browser shows the switch's certificate as trusted
- Delete `sw01-key-3des.pem` from the R320 once the switch has the key
- Renew before 825 days
- Log this work in GLPI if it has not been logged

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

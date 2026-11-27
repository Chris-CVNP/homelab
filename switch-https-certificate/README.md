# Core Switch HTTPS Certificate

**Reference:** Item from the November 8, 2026 homelab review, the core switch's web interface certificate. GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, a certificate for the Cisco Catalyst 3850's HTTPS web interface, made off the switch because the switch cannot make a valid self-signed certificate
**Systems:** Cisco Catalyst 3850 STEELBYTE-SW-01 (management 10.10.20.2), Dell PowerEdge R320 (where the certificate was made, 10.10.50.10)
**Completed:** November 8, 2026 for the certificate and the start of the import, a working HTTPS session not yet shown

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Give the switch's HTTPS web interface a valid certificate, since I chose to keep the web interface
- Make a certificate authority that can only ever vouch for the switch, so trusting it on my devices does not let it vouch for anything else
- Keep the switch's private key encrypted everywhere except inside the switch
- Prove the certificate works with a real TLS handshake before it goes near the switch

## Tools Used

- OpenSSL on the R320, for the private CA, the switch key, the certificate, and the tests
- X.509 name constraints on the CA, limited to the switch's address and name
- `openssl verify` and a local `openssl s_server` and `s_client` handshake test
- A `bash` script with pre-checks and cleanup on failure

## Configuration

### Project Information

- **Type:** Self-assigned security work, part of the core switch hardening
- **Switch:** the switch is past Cisco's last date of support and its IOS XE release cannot be updated. Its HTTPS web interface is internal only, and is kept as an accepted risk with access limited to management sources
- **Related:** the switch's management access list, which limits SSH and the web interface to specific management hosts, described below

### Management access list

The same day, the switch's management access list was checked. The standard access list MGMT-HOSTS permits only four hosts: the desktop 10.10.65.11, the laptop 10.10.65.10, the laptop over WireGuard 10.10.55.2, and the phone over WireGuard 10.10.55.4. Everything else is denied and logged. The desktop entry showed 16 matches. The laptop's address was locked with a static DHCP mapping on pfSense, described as locked for the switch management access list, so a lease change cannot move it out of the list. A packet capture on pfSense's WireGuard interface showed the phone's traffic reaching the switch's HTTPS address.

### Why the certificate is made off the switch

Cisco set the expiry of every self-signed certificate made by affected IOS and IOS XE releases to January 1, 2020, and after that date an affected device cannot generate a new one. This is Cisco bug CSCvi48253. The switch's release is affected, and since the switch is out of support, it cannot be fixed. Cisco's own workarounds include making the certificate with OpenSSL or a certificate authority, so the certificate was made on the R320.

### Why a name-constrained CA

My devices have to trust the CA that signs the switch's certificate. A plain CA, if its key were ever taken, could sign a certificate for any site, and my devices would trust it. This CA carries X.509 name constraints that permit only the switch's management address and its name, so a certificate it signs for anything else fails validation even on a device that trusts the CA.

### What was made

| Item | Detail |
|---|---|
| Private CA | 2048-bit RSA, valid 10 years, name-constrained to the switch, key kept on the R320, root only, for renewals |
| Switch key | 2048-bit RSA, saved only as a 3DES-encrypted PEM, the format the switch import needs, protected by a one-time passphrase |
| Switch certificate | Valid 825 days, server authentication only, subject alternative names for the switch's address and name |

### Summary

The full procedure is in the runbook.

`make-sw01-https-cert-v1-20261108.sh` made the CA and the switch certificate, verified the chain for server use and for the switch's address, ran a real TLS 1.2 handshake against the certificate on the R320's loopback, then encrypted the switch key with a passphrase typed at a hidden prompt, checked the encrypted key has the header the switch expects, and deleted the unencrypted key.

On the switch, PKI debugging was turned on and the import was started with `crypto pki import SW01-HTTPS certificate`. The switch logged that it was using the private key SW01-HTTPS for enrollment, which shows the key had been imported into a trustpoint of that name. Before the import, and again nine minutes after it, Firefox refused the switch's web interface with SSL_ERROR_NO_CYPHER_OVERLAP. Whether the import finished, and whether the web interface was then pointed at the new trustpoint, is not recorded.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in switch-https-certificate-runbook.md. The parts were:

1. Make the name-constrained CA and the switch certificate on the R320
2. Verify the chain and test a real handshake
3. Encrypt the switch key for the import
4. Start the import on the switch
5. Point the web interface at the new trustpoint and trust the CA on the desktop and laptop, not recorded

## Troubleshooting Notes

The main issue is the switch itself. The self-signed certificate bug means the switch's own certificate tools cannot be relied on, and a fix on the switch is not possible because the switch is out of support. Working around it with an outside CA is Cisco's documented approach.

The web interface still failed after the import was started. Firefox shows SSL_ERROR_NO_CYPHER_OVERLAP when the TLS handshake fails before any page is sent. Its plain meaning is that the browser and the server share no cipher suite, but Firefox also uses it for other handshake failures, so the cause on the switch is not proven. Possible causes to check are the HTTPS server still using its old trustpoint, and the cipher suites the switch's HTTPS server offers compared with what a current browser accepts.

## Current Status

The CA, the switch certificate, and the encrypted switch key are made and verified on the R320. The import on the switch was started and the switch is using the new private key for enrollment. The management access list limits the switch's management to four hosts. The web interface was not yet reachable over HTTPS from Firefox in the last capture.

Open items:

- Confirm the import finished with `show crypto pki certificates SW01-HTTPS`, point the HTTPS server at the trustpoint if it is not already, and save the configuration
- Find the cause of SSL_ERROR_NO_CYPHER_OVERLAP and get a trusted HTTPS session to the web interface from the desktop
- Trust the CA on the desktop and laptop
- Delete the encrypted switch key from the R320 once the switch has it
- Renew before the switch certificate's 825 days run out. The CA key is kept for that
- The switch replacement stays on the risk register
- This work is not yet confirmed as logged in GLPI

## Portfolio Card

Worked around Cisco's self-signed certificate bug on an end-of-support Catalyst 3850 by making its HTTPS certificate with OpenSSL: a private CA limited by X.509 name constraints to the switch's address and name, so trusting it on client devices cannot be abused for any other site, and a switch key that is never stored unencrypted outside the switch. Verified the chain and a real TLS handshake before the import.

## AI Use Statement

AI assisted in this job. The work, the decisions, and the testing on my systems are mine. This section records where AI assisted, including where it was wrong.

Where it helped: I designed the name-constrained CA and the certificate script with its chain and handshake tests. AI assisted in researching the Cisco bug behind the switch's certificate problem and in drafting the script.

The decisions are mine. Keeping the switch's web interface, limited to management sources, as an accepted risk. Trusting a private CA on my own devices.

Where it was wrong: the test handshake on the R320 proved the certificate, not that the switch's HTTPS server would accept a modern browser, and the web interface still failed after the import was started. The end of the import was also not kept with the work. The output of a change on a network device should be saved with the change.

Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- switch-https-certificate-runbook.md, the procedure
- scripts/make-sw01-https-cert-v1-20261108.sh, makes and tests the CA and the switch certificate
- screenshots/, reserved for redacted captures:
  - 01-mgmt-hosts-access-list.png, show access-lists MGMT-HOSTS with the four permitted hosts and the logged deny
  - 02-laptop-dhcp-locked-for-acl.png, the pfSense static DHCP mapping that locks the laptop's address for the access list
  - 03-wireguard-capture-to-switch.png, the pfSense capture showing the phone's traffic reaching the switch's HTTPS address
  - 04-cypher-overlap-before-import.png, Firefox refusing the web interface before the import
  - 05-crypto-pki-import.png, PKI debugging and the import started on the switch
  - 06-cypher-overlap-after-import.png, the same Firefox error nine minutes after the import
  - still to capture: the script's result on the R320 and the browser showing a trusted certificate

Sources: Cisco, IOS Self-Signed Certificate Expiration on Jan. 1, 2020 (https://www.cisco.com/c/en/us/support/docs/security-vpn/public-key-infrastructure-pki/215118-ios-self-signed-certificate-expiration-o.html), Cisco Field Notice FN70489, and SSL Dragon, How to Fix the SSL_ERROR_NO_CYPHER_OVERLAP Error (https://www.ssldragon.com/how-to/fix-ssl-errors/no-cypher-overlap/).

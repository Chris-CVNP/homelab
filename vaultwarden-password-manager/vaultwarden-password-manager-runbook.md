# Vaultwarden Password Manager Runbook

**Systems:** Proxmox VMID 206 Vaultwarden-01 (10.10.50.206), Dell PowerEdge R730 (Proxmox host, 10.10.50.11), Dell PowerEdge R320 (10.10.50.10), Desktop STEELBYTE (10.10.65.11), Proxmox VMID 202 (Wazuh manager, 10.10.50.202)
**Plan items:** Vaultwarden VM, HTTPS, weekly encrypted backup to the R320 and the desktop, restore drill, Wazuh rules 100770 to 100785
**Completed:** November 21, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version].

## Purpose

This runbook documents the Vaultwarden server and its backups, written so another technician could repeat it:

- Part A: build VMID 206 and its base setup
- Part B: Vaultwarden behind Caddy
- Part C: Wazuh decoder and rules
- Part D: weekly encrypted backup on VMID 206
- Part E: the R320's receiving side and the link
- Part F: the desktop's pull
- Part G: import, restore drill, and restore check
- Part H: day-to-day commands

## Final State

VMID 206 has:

- Debian from the cloud image, static 10.10.50.206, time zone America/Chicago, key-only SSH, passwordless sudo for the admin account, Wazuh agent at the manager's release and held, security-only automatic updates
- Vaultwarden in `/opt/vaultwarden` with its image pinned, behind Caddy at https://10.10.50.206, admin page off, signups off, log to a file read by Wazuh and rotated weekly
- In `/usr/local/sbin`: `vw-backup.sh`, `vw-backup-check.sh`, `vw-serve.sh`, `vw-add-pull-key.sh`, `vw-link-r320.sh`, `vw-restore-test.sh`, `vw-signups-off.sh`
- `vw-backup.timer`, Sunday 03:15, and `vw-backup-check.timer`, daily 09:05
- The backup passphrase in a root-only file, mode 600
- A pull account for the desktop and a push key for the R320

The R320 has dataset `rpool/vaultwarden-backup` with a 20 GB quota, a receive account with no password whose only key is VMID 206's push key, forced to the receive script and limited to 10.10.50.206, `/usr/local/sbin/vw-restore-check-r320.sh`, and a host firewall rule for SSH from 10.10.50.206.

The desktop has `D:\Backups\VwBackupPull`, readable by SYSTEM and Administrators only, with the pull key, VMID 206's host key, and the pull script, and the scheduled task "Vaultwarden Backup Pull" running as SYSTEM on Sunday at 04:15.

## Part A: Build VMID 206 and Base Setup

**R730:**

```bash
bash /root/build-vm206-vaultwarden-v1.sh
```

It refuses to run if VMID 206 or 10.10.50.206 is in use, downloads the Debian cloud image and checks its SHA512, writes the custom cloud-init user-data, and creates and boots the VM. Expected: `DONE. VM 206 built.`

**VMID 206:**

```bash
sudo bash /home/****/base-setup-vm206-v1.sh
```

Expected: `DONE.`

## Part B: Vaultwarden Behind Caddy

**VMID 206:**

```bash
sudo bash /home/****/install-vaultwarden-vm206-v1.sh
```

It installs Vaultwarden with its image pinned and Caddy, leaves the admin page off by not setting an admin token, leaves signups on only until the first account exists, sends Vaultwarden's log to a file for Wazuh, and exports Caddy's public root certificate for the desktop. Expected:

```
DONE. Next: trust the certificate on the desktop and create your account.
```

Trust the root certificate on the desktop and the phone, open https://10.10.50.206, and create the account. Then turn signups off. The helper turns them off and tests that a new signup is refused:

**VMID 206:**

```bash
sudo /usr/local/sbin/vw-signups-off.sh
```

Expected: `DONE. Signups are off.`

## Part C: Wazuh Decoder and Rules

**VMID 202 (root shell):**

```bash
bash /home/****/add-vaultwarden-rules-vm202-v2.sh
```

It backs up `local_rules.xml` and the local decoder file, adds a decoder for Vaultwarden's log and rules 100770 to 100783, checks whether rule 100230 would push for the weekly backup logins and adds 100784 and 100785 at level 3 only for that exact account and address, checks every rule with `wazuh-logtest`, restarts the manager, and restores both files on any failure. Expected: `DONE.`

## Part D: Weekly Encrypted Backup on VMID 206

**VMID 206:**

```bash
sudo bash /home/****/setup-vw-backup-vm206-v1.sh
```

It asks for the backup passphrase twice at a hidden prompt and stores it root-only. Keep a copy of the passphrase off the server. It installs the helpers, the pull account, the push key for the R320, the timers, log rotation, and the Wazuh log watch, and ends with a local test backup: encrypt, decrypt, verify. Expected:

```
DONE. Next: desktop step to swap the push key and R320 host key.
```

The backup, in order:

1. A consistent database copy with `sqlite3 .backup`
2. The data folder, the Caddy configuration, and Caddy's certificate authority, packed with `tar`
3. Encrypted with GnuPG AES256 using the passphrase file
4. Verified by decrypting and checking against a manifest
5. Stored, keeping the newest five, and copied to the R320

## Part E: The R320's Receiving Side and the Link

Copy VMID 206's push public key, written to `/home/****/vw-r320-push.pub` on VMID 206, to `/root/vw-r320-push.pub` on the R320 through the desktop.

**R320:**

```bash
bash /root/setup-vw-receiver-r320-v1.sh
```

It creates the dataset and the receive account, and installs the push key with its forced command and source limit. The receive script stores a bundle only if its SHA256 matches and keeps the newest five. It also installs the restore check and ends with a local test of the receive script. Expected:

```
DONE. Next: run vw-link-r320.sh on VM 206.
```

The R320's host firewall needed a rule for SSH from 10.10.50.206, which was added. See ../proxmox-host-and-guest-firewalls.

Copy the R320's host public key to `/home/****/r320-hostkey.pub` on VMID 206 through the desktop.

**VMID 206:**

```bash
sudo /usr/local/sbin/vw-link-r320.sh
```

It installs the R320 host key, tests the receive-only login with a list, and runs the first full backup with the R320 copy. Expected: `DONE. Backup stored on VM 206 and confirmed on the R320.`

## Part F: The Desktop's Pull

**Desktop (PowerShell 7 as Administrator):**

```powershell
pwsh -File D:\Users\****\Downloads\Setup-VwBackupPull-v1.ps1
```

It creates `D:\Backups\VwBackupPull` with SYSTEM and Administrators only, makes a pull-only key, takes VMID 206's host key from the existing, already verified `known_hosts`, installs the public key on VMID 206 through the admin login with `vw-add-pull-key.sh`, creates the scheduled task, and runs it once.

The first test failed because the private key file's permissions were too open for OpenSSH. They were narrowed and the task then pulled the backup.

## Part G: Import, Restore Drill, and Restore Check

The Bitwarden vault was exported from the hosted account and imported into Vaultwarden. An unencrypted export file holds every password in plain text and must be securely deleted after the import.

Restore the newest backup into a throwaway instance, check it, and remove it:

**VMID 206:**

```bash
sudo /usr/local/sbin/vw-restore-test.sh
```

Expected: `DONE. Restore drill passed, throwaway removed.`

To look at a restored vault, keep it running and open it through an SSH tunnel from the desktop at https://localhost:****. The web vault refuses plain HTTP, so `update-vw-restore-test-vm206-v1.sh` changed the kept instance to HTTPS with a certificate from the same trusted Caddy authority.

**VMID 206:**

```bash
sudo /usr/local/sbin/vw-restore-test.sh --keep
```

Remove a kept instance:

**VMID 206:**

```bash
sudo /usr/local/sbin/vw-restore-test.sh --cleanup
```

Prove the R320 copy restores with only the passphrase. It asks for the passphrase, which is not stored or shown, decrypts the newest bundle into a private temporary folder, checks the database and the checksums against the manifest, and deletes the decrypted files:

**R320:**

```bash
bash /usr/local/sbin/vw-restore-check-r320.sh
```

Observed: the real backup, the R320 copy, the desktop pull, the restore drill, the R320 restore check, and the forced-failure tests passed.

## Part H: Day-to-Day Commands

**VMID 206:**

Run a backup now:

```bash
sudo /usr/local/sbin/vw-backup.sh
```

Force a failure to test the alert, at the verify step or the copy step:

```bash
sudo /usr/local/sbin/vw-backup.sh --test-fail verify
```

Test the overdue alert:

```bash
sudo /usr/local/sbin/vw-backup-check.sh --test-stale
```

## Issues

### Rule numbers already in use

**Symptom:** the first rules script used numbers in the patch report rules' range.
**Cause:** the live rules file was not read before numbering.
**Fix:** version 2 uses 100770 to 100785.

### Desktop pull failed on its first test

**Symptom:** the scheduled task's first pull failed.
**Cause:** the private key file's permissions were too open for OpenSSH.
**Fix:** the permissions were narrowed.

### Kept restore could not be opened

**Symptom:** the restored web vault would not load over the tunnel.
**Cause:** the web vault needs HTTPS.
**Fix:** `update-vw-restore-test-vm206-v1.sh`.

## Open Items

- Switch the phone's Bitwarden app to the server
- Close the hosted Bitwarden account after every device is moved
- Securely delete the export file used for the import
- Turn on two-factor login in Vaultwarden if it is not on yet
- Log this work in GLPI if it has not been logged

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

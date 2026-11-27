# Vaultwarden Password Manager

**Reference:** Self-assigned project, moving my passwords from a hosted Bitwarden account to a self-hosted Vaultwarden server. GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, Vaultwarden on its own VM on the R730 over HTTPS, a weekly encrypted backup to the R320 and to the desktop, a restore drill, and Wazuh alerts for failed logins, failed two-factor codes, and backup problems
**Systems:** Proxmox VMID 206 Vaultwarden-01 (10.10.50.206), Dell PowerEdge R730 (Proxmox host), Dell PowerEdge R320 (backup copy, 10.10.50.10), Desktop STEELBYTE (backup copy, 10.10.65.11), Proxmox VMID 202 (Wazuh manager, 10.10.50.202)
**Completed:** November 21, 2026, follow-ups open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Keep my password vault on my own hardware instead of a hosted service, and keep using the Bitwarden apps on the desktop and phone
- Reach it over HTTPS from my own devices only, with no service exposed to the internet
- Close the admin page and new signups once my account exists
- Back it up weekly, encrypted, to the other server and to the desktop, keeping a month of copies
- Prove the backups restore, on a schedule, not just once
- Alert on failed logins, a wrong two-factor code after a correct master password, and any backup step that fails or goes stale

## Tools Used

- The Debian cloud image and cloud-init with a custom user-data file, the same method as ../firefly-income-tax-tracker
- Vaultwarden in Docker with its image pinned, behind a Caddy container serving HTTPS from Caddy's local certificate authority
- `sqlite3 .backup` for a consistent database copy, `tar`, and GnuPG with AES256 and a passphrase file
- SSH keys locked by forced commands to one script and one source address, for the copy to the R320 and the pull to the desktop
- A ZFS dataset with a quota on the R320
- systemd timers on VMID 206, and a scheduled task on the desktop that runs as SYSTEM
- A Wazuh decoder and rules 100770 to 100785 on VMID 202
- `bash` and PowerShell scripts with pre-checks, tests, and a restore on failure

## Configuration

### Project Information

- **Type:** Self-assigned project
- **VM:** VMID 206 on the R730, Debian, key-only SSH from the desktop and laptop, passwordless sudo for the admin account, Wazuh agent, security-only automatic updates
- **Clients:** the Bitwarden desktop app and the phone, pointed at the self-hosted server
- **Related:** ../proxmox-host-and-guest-firewalls, where the R320's host firewall got a rule for this VM's backup copies

### Backups

| When | Where | What happens |
|---|---|---|
| Sunday 03:15 | VMID 206 | Database copy, data, and Caddy's certificate authority are packed, encrypted with AES256, verified by decrypting, and stored, then copied to the R320 |
| Sunday 04:15 | Desktop | A scheduled task pulls the newest encrypted backup from VMID 206 to a folder on D:, and at the next start if the desktop was off |
| Daily 09:05 | VMID 206 | A check alerts if the newest backup is too old, and once per new Vaultwarden release |

Each place keeps at most five backups, about a month. The R320 stores a copy only if its SHA256 matches. The passphrase was typed twice at a hidden prompt, is stored root-only on VMID 206, and is kept on my phone. It is never shown or logged.

### Locked-down keys

VMID 206's key on the R320 can only run the receive script, only from 10.10.50.206, into a dedicated account with no password and a dataset with a 20 GB quota. The desktop's pull key on VMID 206 can only run the serve script, only from the desktop, into its own account. The desktop's key and its copy of VMID 206's host key live in a folder only SYSTEM and Administrators can read, and nothing is saved on C:.

### Rules

| Rule | Level | Meaning |
|---|---|---|
| 100771 | 3 | Backup, copy, or pull finished |
| 100772 | 10 | Backup failed |
| 100773 | 10 | Backup check failed |
| 100774 | 10 | Copy to the R320 or the desktop failed |
| 100775 | 10 | Backup overdue |
| 100777 | 10 | New Vaultwarden release |
| 100778 and 100779 | 3 and 10 | Restore drill passed or failed |
| 100781 | 5 | Failed login, logged |
| 100782 | 10 | Wrong two-factor code after a correct master password |
| 100783 | 10 | Three or more failed logins in five minutes from one address |
| 100784 and 100785 | 3 | The weekly backup logins, VMID 206 to the R320 and the desktop to VMID 206 |

Rules 100770 and 100780 are the bases for the two groups. The first version of the rules script used numbers that belonged to the patch rules, and version 2 uses 100770 to 100785.

### Summary

The full procedure, with every command, is in the runbook.

`build-vm206-vaultwarden-v1.sh` built VMID 206 the same way as VMID 205, and `base-setup-vm206-v1.sh` added the agent, monitoring, updates, and key-only SSH. `install-vaultwarden-vm206-v1.sh` installed Vaultwarden with its image pinned, behind Caddy, with the admin page off and its log going to a file for Wazuh, and exported Caddy's root certificate. I created my account, and signups were turned off and tested. `add-vaultwarden-rules-vm202-v2.sh` added the decoder and rules.

`setup-vw-backup-vm206-v1.sh` installed the backup helpers, the pull account, the passphrase, the push key, the timers, and the Wazuh log watch, and ended with a local test backup that encrypted, decrypted, and verified. `setup-vw-receiver-r320-v1.sh` set up the R320's dataset, account, and locked key, and the R320's host firewall got a rule for SSH from VMID 206. `Setup-VwBackupPull-v1.ps1` set up the desktop's pull. Its first test failed on the private key's permissions, which were fixed. My Bitwarden vault was then imported. The real backup, the R320 copy, the desktop pull, a restore drill, a restore check on the R320 with my typed passphrase, and forced-failure tests all passed. `update-vw-restore-test-vm206-v1.sh` then changed the restore drill so a kept restore is served over HTTPS through an SSH tunnel, since the web vault refuses plain HTTP.

The Bitwarden desktop app and the phone's browser logged in to the server.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in vaultwarden-password-manager-runbook.md. The parts were:

1. Build VMID 206 and its base setup
2. Install Vaultwarden behind Caddy, trust the root certificate, create my account, turn off signups
3. Add the Wazuh decoder and rules
4. Install the weekly encrypted backup and its check on VMID 206
5. Set up the R320's receiving side and its firewall rule
6. Set up the desktop's pull
7. Import the Bitwarden vault, then test the backup, the copies, the restore, and the failures
8. Point the Bitwarden apps at the server

Two things are worth calling out.

No copy of the vault is readable outside VMID 206. The backups are encrypted before they leave, the R320 and the desktop only store them, and the passphrase is on my phone, not on either of them.

The restore is tested, not assumed. The drill restores the newest backup into a throwaway instance, checks it, and removes it, and the R320's copy was decrypted and checked with my passphrase.

## Troubleshooting Notes

Three issues are in the runbook with symptom, cause, and fix.

The rule numbers collided. The first rules script used a range that the patch report rules already hold. Version 2 moved them to 100770 to 100785.

The desktop pull failed on its first test. The private key file's permissions were too open, and OpenSSH refuses to use a private key that other accounts can read. The permissions were narrowed, and the scheduled task then pulled the backup.

The restore drill's kept instance could not be opened in a browser. The Bitwarden web vault needs a secure context, so plain HTTP through a tunnel did not work. The drill now serves the kept instance over HTTPS with a certificate from the same trusted Caddy authority.

## Current Status

Vaultwarden runs on VMID 206 over HTTPS with signups and the admin page off. The vault is imported. Weekly encrypted backups land on VMID 206, the R320, and the desktop, with a month kept in each place, and the restore drill and the R320 restore check pass. Failed logins and backup problems go to Wazuh.

Open items:

- Switch the phone's Bitwarden app to the self-hosted server. The phone's browser works, the app switch is not confirmed
- Delete the hosted Bitwarden account once every device is moved and a backup cycle has run
- Make sure the export file used for the import is securely deleted from the desktop
- Turn on two-factor login in Vaultwarden if it is not on yet, so rule 100782 has something to protect
- This work is not yet confirmed as logged in GLPI

## Portfolio Card

Moved a personal password vault from a hosted service to a self-hosted Vaultwarden on a cloud-init VM, behind Caddy with its own certificate authority, with signups and the admin page closed. Built a weekly encrypted backup with a consistent SQLite copy and AES256 GnuPG encryption, copied to a second hypervisor and pulled to a desktop through SSH keys locked by forced commands to one script and one address, a month of copies in each place, a scheduled restore drill, and Wazuh alerts for failed logins, a wrong two-factor code after a correct password, and every backup failure. Proved the restore with a real decryption on the second host.

## AI Use Statement

AI assisted in this job. The work, the decisions, and the testing on my systems are mine. This section records where AI assisted, including where it was wrong.

Where it helped: I planned the build and the backup chain and wrote the scripts to my script standard. AI assisted in drafting the scripts and in designing the locked-down keys and the restore drill.

The decisions are mine. Self-hosting. A weekly backup, kept a month, on both servers and the desktop. The passphrase on my phone. Keeping the Bitwarden apps.

Where it was wrong:

The first rules script, drafted with AI assistance, used numbers already taken by the patch rules, because the live rules file was not read before numbering them.

The desktop setup, drafted with AI assistance, did not set the key's file permissions narrowly enough for OpenSSH, so the first pull failed.

The first restore drill, drafted with AI assistance, served the kept instance over plain HTTP, which the web vault refuses.

Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- vaultwarden-password-manager-runbook.md, the full procedure with every command and what was observed
- scripts/build-vm206-vaultwarden-v1.sh, builds VMID 206 on the R730
- scripts/base-setup-vm206-v1.sh, base setup and the Wazuh agent
- scripts/install-vaultwarden-vm206-v1.sh, Vaultwarden behind Caddy
- scripts/add-vaultwarden-rules-vm202-v2.sh, the decoder and rules 100770 to 100785
- scripts/setup-vw-backup-vm206-v1.sh, the weekly encrypted backup, its check, the restore drill, and the helpers
- scripts/setup-vw-receiver-r320-v1.sh, the R320's receiving side
- scripts/Setup-VwBackupPull-v1.ps1, the desktop pull
- scripts/update-vw-restore-test-vm206-v1.sh, the HTTPS restore drill
- Not included: version 1 of the rules script
- screenshots/, redacted captures:
  - 01-https-required-for-server-url.png, the error shown when a server address without HTTPS was used
  - still to capture: the web vault login page, a backup push, and the restore drill's result

# Desktop Encrypted Backup

**Reference:** Self-assigned project, an encrypted image backup of the desktop to the homelab. GLPI records prepared November 8, 2026
**Scope:** Steelbyte homelab, a whole-PC Veeam Agent backup of the desktop, encrypted on the desktop, stored on a locked-down share on the R730, with results and a missing-backup check routed through Wazuh
**Systems:** Desktop STEELBYTE (10.10.65.11), Dell PowerEdge R730 (Proxmox host, 10.10.50.11), Proxmox container 241 desktop-backup (10.10.50.241), Proxmox VMID 202 (Wazuh manager), Proxmox VMID 201 (GLPI)
**Completed:** November 4, 2026 for the share, November 8, 2026 for alerting and GLPI records, follow-ups open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Back up the whole desktop so it can be restored as a complete PC, not file by file
- Encrypt the backup on the desktop, so the server only ever stores encrypted files
- Store it on the R730's pool without any chance of filling the pool
- Allow only the desktop, with one account, to reach the backup share
- Skip a drive that holds no data, and leave out media that is already on the server
- Alert when a backup fails, warns, or stops arriving

## Tools Used

- Veeam Agent for Microsoft Windows, Free edition, on the desktop
- A ZFS dataset with a quota on the R730's pool `tank`
- An unprivileged Debian container on the R730 running Samba, SMB3 only
- The Proxmox firewall on the container, dropping everything except file sharing from the desktop
- The Wazuh agent on the desktop reading Veeam's event log, with rules 100613 to 100615 on VMID 202
- A daily check on the R730 for the newest backup file, using the backup rules from ../nightly-backups-r320-to-r730
- A script that writes the GLPI records straight into GLPI's database from a root shell on VMID 201

## Configuration

### Project Information

- **Type:** Self-assigned infrastructure work
- **Desktop:** drives C:, D:, E:, and F:. E: was empty and is skipped until data is stored on it. The Steam games on D: are included. The desktop is usually on overnight, so the backup runs nightly
- **Share:** container 241, dataset `tank/backup/desktop` with a 2 TB quota, mounted in the container, one hidden share for one account
- **Related:** ../nightly-backups-r320-to-r730, whose rules and event file the missing-backup check reuses

### Why the share is built this way

The backup is a network share, so the share is the attack surface. The container runs only Samba, SMB3 only, with no guest access, no NetBIOS, and one hidden share for one account. Samba allows only the desktop's address, and the Proxmox firewall on the container drops every other inbound connection before Samba sees it. The share password was typed twice at a hidden prompt and is never shown, logged, or written to a file. Veeam encrypts on the desktop, so a copy of the share's files is useless without the backup password. The quota means a runaway backup can fill its own dataset and nothing else on the pool.

### Alerts

| Rule | Level | Meaning |
|---|---|---|
| 100613 | 12 | Veeam backup finished with Error |
| 100614 | 10 | Veeam backup finished with Warning, or retried |
| 100615 | 3 | Veeam backup finished with Success, logged only |
| 100483 | 10 | No new desktop backup file on the R730 in 50 hours |
| 100481 | 3 | The daily check found a recent backup, logged only |

The desktop rules sit in the desktop range after 100612. The 50-hour limit allows for one missed night while the desktop is off.

### Restore testing

A test restore into a throwaway Proxmox VM was considered and decided against. Restore testing for this backup is an open item, to be done another way.

### Summary

The full procedure, with every command, is in the runbook.

`setup-desktop-backup-share-v2-20261104.sh` built the dataset, the container, the firewall, and Samba on the R730, then tested a write and a delete through the share, that the file landed on the dataset, that a wrong password was refused, and that a host other than the desktop was blocked. The write, wrong-password, and blocked-host tests passed. Version 2 of the script matches the container template to the R730's CPU architecture, which version 1 did not. Veeam Agent was then installed on the desktop, with its .NET prerequisites, and pointed at the share.

On November 8, `add-veeam-desktop-rules-v1-20261108.sh` added the Veeam rules on VMID 202, and `Add-VeeamLogToWazuh-v1-20261108.ps1` had the desktop's agent read the Veeam Agent event log and wrote one test Error event. `install-desktop-backup-check-v1-20261108.sh` added the daily check on the R730. `glpi-log-desktop-backup-db-v2-20261108.sh` wrote the project's records into GLPI.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in desktop-encrypted-backup-runbook.md. The parts were:

1. Build the backup share on the R730 and test it
2. Install Veeam Agent on the desktop and set up an encrypted whole-PC backup job to the share
3. Add the Veeam result rules on VMID 202
4. Have the desktop's Wazuh agent read the Veeam log, and test it with a fake Error event
5. Add the daily missing-backup check on the R730
6. Log the project in GLPI

Two things are worth calling out.

The server cannot read the backups. Encryption happens on the desktop before anything is sent, so the R730, the container, and anyone who copies the dataset hold only encrypted files.

A backup that stops is caught from the server side. Veeam's own result covers a run that fails. The R730's daily check covers the run that never happens, which Veeam cannot report.

## Troubleshooting Notes

Two issues are in the runbook with symptom, cause, and fix.

The first share script did not match the container template to the host. Version 2 picks the template that matches the R730's CPU architecture.

Wazuh's rule tester cannot replay Windows event channel events through the stock Windows rules, so the Veeam rules could only be checked for syntax on the manager. They were proven end to end by writing a real test event into the Veeam Agent log on the desktop instead.

Veeam later caused a flood of pushes. Building Veeam's recovery media writes executables into a temporary folder, which matched a stock Wazuh rule for executables dropped in Temp and pushed for about an hour. That was fixed under ../push-notification-refinement.

## Current Status

The share is built and tested, and the desktop backs up to it with Veeam's encryption. Veeam's results and a missing-backup check go to Wazuh. The GLPI records were prepared by script.

Open items:

- Restore testing is not done. A throwaway VM restore was decided against, so the restore test needs another method, such as a file-level restore from the backup
- The push from the test Error event is not recorded in my notes. The desktop script logged the event as written and the agent as reading the Veeam log
- The first real Veeam results and the first daily check result are not recorded in my notes
- Confirm the GLPI records are in GLPI. The script's result is not recorded in my notes
- The six unsupported used drives in the R730 are still to be reformatted so they can join the pool

## Portfolio Card

Built an encrypted whole-PC image backup of a Windows desktop to a hypervisor's ZFS pool: Veeam Agent encrypting on the client, a single-purpose SMB3-only Samba container with one hidden share for one account, a host firewall that admits only the desktop, and a quota so the backup can never fill the pool. Routed Veeam's results into Wazuh by reading its Windows event log, proved the alert path with a real test event, and added a server-side check that alerts when no new backup lands in 50 hours. Logged the project in GLPI by writing its records directly into the database in one transaction.

## AI Use Statement

AI assisted in this job. The work, the decisions, and the testing on my systems are mine. This section records where AI assisted, including where it was wrong.

Where it helped: I designed the share around the smallest attack surface and wrote the scripts to my script standard, with tests and a full undo on failure. AI assisted in drafting the scripts and in working out how to get Veeam's results into Wazuh through its event log.

The decisions are mine. A whole-PC image instead of file backups. Veeam Agent Free. Including the Steam games. Skipping an empty drive. No throwaway VM restore test.

Where it was wrong:

The first share script, drafted with AI assistance, chose a container template without checking the host's CPU architecture, so the script had to be rewritten.

The plan, drafted with AI assistance, did not foresee that Veeam's recovery media build would trip a stock Wazuh rule an hour at a time. A new piece of software on a monitored desktop should be expected to raise alerts, and the push limits that would have held them did not exist yet.

Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- desktop-encrypted-backup-runbook.md, the full procedure with every command and what was observed
- scripts/setup-desktop-backup-share-v2-20261104.sh, the dataset, container, firewall, and Samba share on the R730, with tests
- scripts/add-veeam-desktop-rules-v1-20261108.sh, rules 100613 to 100615 on VMID 202
- scripts/Add-VeeamLogToWazuh-v1-20261108.ps1, the desktop agent reading the Veeam Agent log, with a test event
- scripts/install-desktop-backup-check-v1-20261108.sh, the daily missing-backup check on the R730
- scripts/glpi-log-desktop-backup-db-v2-20261108.sh, writes the project's GLPI records
- Not included: version 1 of the share script, and the Veeam Agent job settings, which are set in Veeam's own interface
- screenshots/, reserved for redacted captures to be added: the share test results, the Veeam job summary with encryption on, a Veeam result in the Wazuh dashboard, and the GLPI records

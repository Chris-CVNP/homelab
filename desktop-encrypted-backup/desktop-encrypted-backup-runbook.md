# Desktop Encrypted Backup Runbook

**Systems:** Desktop STEELBYTE (10.10.65.11), Dell PowerEdge R730 (Proxmox host, 10.10.50.11), Proxmox container 241 desktop-backup (10.10.50.241), Proxmox VMID 202 (Wazuh manager, 10.10.50.202), Proxmox VMID 201 (GLPI, 10.10.50.201)
**Plan items:** encrypted whole-PC backup to the R730, result alerts, missing-backup check, GLPI records
**Completed:** November 4 and November 8, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version].

## Purpose

This runbook documents the desktop's encrypted backup, written so another technician could repeat it:

- Part A: the backup share on the R730
- Part B: Veeam Agent on the desktop
- Part C: Veeam results into Wazuh
- Part D: the missing-backup check
- Part E: GLPI records

## Final State

The R730 has:

- Dataset `tank/backup/desktop` with a 2 TB quota, owned by the container's backup user
- Container 241 `desktop-backup`, Debian, unprivileged, 10.10.50.241 on VLAN 50, starts at boot, with the dataset mounted at `/srv/desktop-backup`
- A Proxmox firewall on container 241 that drops all inbound traffic except file sharing from 10.10.65.11
- Samba in the container: SMB3 only, no guest, no NetBIOS, one hidden share `desktop-backup` for one account, only 10.10.65.11 allowed
- `/usr/local/sbin/desktop-backup-check.sh` and its timer, daily at 08:10, writing to `/var/log/homelab-backup/backup.json`

The desktop has Veeam Agent Free with an encrypted whole-PC job to the share, and its Wazuh agent reading the Veeam Agent event log (events 190 and 191).

VMID 202 has rules 100613 to 100615. The table is in the README.

## Part A: The Backup Share

**R730:**

```bash
bash /root/setup-desktop-backup-share-v2-20261104.sh
```

The script asks for the share password twice at a hidden prompt. It is never shown, logged, or written to a file.

It creates the dataset and quota, the container from a template that matches the host's CPU architecture, the container's firewall, and Samba, then tests:

1. A write and a delete through the share as the share account
2. That the file lands on the dataset
3. That a wrong password is refused
4. That the R730 itself, which is not the desktop, is blocked

If any step fails, everything the run created is removed. Expected:

```
DONE: share \\10.10.50.241\desktop-backup is ready for the desktop (10.10.65.11), user ****
```

Observed on November 4: the write, wrong-password, and blocked-host tests passed.

## Part B: Veeam Agent

Veeam Agent for Microsoft Windows, Free edition, was installed on the desktop. The installer asked to install its .NET prerequisites first.

The backup job is set in Veeam's own interface, not in a script. What was decided for it:

- A whole-PC image, so the desktop can be restored as a complete PC
- Destination: the shared folder `\\10.10.50.241\desktop-backup`, with the share account
- Encryption on, done by Veeam on the desktop
- A nightly run, since the desktop is usually on overnight
- The Steam games on D: included, a drive with no data skipped, and media already on the server left out

The exact job settings as saved in Veeam are not recorded in my notes. Screenshots of the job summary are planned for the screenshots folder.

## Part C: Veeam Results Into Wazuh

**VMID 202:**

```bash
sudo bash /home/****/add-veeam-desktop-rules-v1-20261108.sh
```

It backs up `local_rules.xml`, adds 100613 to 100615 after rule 100612, checks the configuration with `wazuh-analysisd -t`, restarts the manager, and restores the backup on any failure. `wazuh-logtest` cannot replay Windows event channel events through the stock rule 60000, so the end-to-end test is the desktop step. Expected:

```
DONE: rules 100613 to 100615 live, wazuh-manager restarted.
```

**Desktop (PowerShell as Administrator):**

```powershell
powershell -ExecutionPolicy Bypass -File D:\Users\****\Downloads\Add-VeeamLogToWazuh-v1-20261108.ps1
```

It backs up the agent's `ossec.conf`, adds the Veeam Agent event log (events 190 and 191 only), restarts the agent with a restore on failure, and writes one TEST event 190 with Error status. The test event says TEST and changes nothing in Veeam.

Observed:

```
OK 1: backup C:\Program Files (x86)\ossec-agent\ossec.conf.bak-20261108-125430
OK 2: Veeam Agent log (events 190, 191) added to ossec.conf
OK 3: WazuhSvc restarted and running
OK 4: test event 190 (Error) written. Expect a "DESKTOP BACKUP FAILED (Veeam)" push within a minute.
agent log: wazuh-agent: INFO: (1951): Analyzing event log: 'Veeam Agent'.
DONE
```

## Part D: Missing-Backup Check

**R730:**

```bash
bash /root/install-desktop-backup-check-v1-20261108.sh
```

It installs the check and its daily 08:10 timer. The check finds the newest Veeam backup file (full or incremental) under `/tank/backup/desktop`. Older than 50 hours writes stale, which rule 100483 pushes as a missing backup for the desktop. Otherwise it writes ok, which rule 100481 logs. The installer then writes one test event. Expected:

```
DONE: expect a Pushover 'Backup alert test from ****-hv01' within a minute.
```

## Part E: GLPI Records

The records are written from a root shell on VMID 201, using GLPI's own database login from its configuration file, which is never printed. Each record gets the same rows GLPI creates itself: opened, solved, and closed dates, requester and technician, linked assets, and an accepted solution. Records whose title already exists are skipped. The row layout was taken from records GLPI created through its API and tested against a sandbox GLPI at the same release.

Show what would be written, changing nothing:

**VMID 201 (root shell):**

```bash
bash /home/****/glpi-log-desktop-backup-db-v2-20261108.sh check
```

Write the records in one transaction, all or nothing:

**VMID 201 (root shell):**

```bash
bash /home/****/glpi-log-desktop-backup-db-v2-20261108.sh run
```

Expected: `DONE: written N, skipped 0, asset link warnings 0`.

## Issues

### Container template architecture

**Symptom:** version 1 of the share script did not choose a template matched to the host.
**Cause:** the template was picked without reading the R730's CPU architecture.
**Fix:** version 2 matches the template to the host.

### Veeam rules cannot be tested with logtest

**Symptom:** `wazuh-logtest` does not reach the stock Windows rules with a Veeam event line.
**Cause:** Windows event channel events are decoded from the agent's event format, which logtest does not replay through rule 60000.
**Fix:** the configuration was checked with `wazuh-analysisd -t`, and the path was proven with a real test event on the desktop.

### Push flood from Veeam recovery media

**Symptom:** about an hour of pushes from the desktop for executables written to a temporary folder.
**Cause:** building Veeam's recovery media matched stock rule 92213.
**Fix:** rule 100616 in ../push-notification-refinement logs those without a push.

## Open Items

- Test a restore by a method other than a throwaway VM, such as a file-level restore
- Record the test Error event's push, the first real Veeam results, and the first daily check result
- Confirm the GLPI records are in GLPI
- Reformat the R730's six unsupported used drives so they can join the pool

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

# Nightly Backups, R320 to R730 Runbook

**Systems:** Dell PowerEdge R320 (Proxmox host, 10.10.50.10), Dell PowerEdge R730 (Proxmox host, 10.10.50.11), Proxmox VMID 202 (Wazuh manager, 10.10.50.202)
**Plan items:** Stage 1 of the October 30 review, nightly verified backups to the R730, with a guard fix and login tuning
**Completed:** October 30, 2026, with follow-ups on November 8 and November 18

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version].

## Purpose

This runbook documents the nightly backup of the R320 to the R730, written so another technician could repeat it:

- Part A: prerequisites on both hosts
- Part B: R730 retention and the no-delete key
- Part C: R320 nightly backup and stale check
- Part D: Wazuh rules on VMID 202
- Part E: the rename-aware delete guard
- Part F: quiet the backup's own logins

## Final State

The R730 has:

- Datasets `tank/backup/ripshare` (the library copy) and `tank/backup/r320-guests` (guest archives and host configuration)
- `/usr/local/sbin/homelab-backup-retention.sh` and `homelab-backup-retention.timer`, daily at 00:45: snapshot both datasets, keep 30 snapshots and the newest 7 archives per guest
- Two R320 keys in root's `authorized_keys`, each forced through `rrsync`: the library key limited to the library copy, and the guest key limited to the guest folder with `-wo -no-del`
- The Wazuh agent reading `/var/log/homelab-backup/backup.json`

The R320 has:

- `/usr/local/sbin/homelab-nightly-backup.sh`, run by `homelab-nightly-backup.timer` at 01:15
- `homelab-backup-stale.timer` at 08:00, which alerts when there is no verified backup in 26 hours
- Snapshots `rpool/ripshare@nightly-*`, newest 14 kept
- The Wazuh agent reading `/var/log/homelab-backup/backup.json`

VMID 202 has rules 100480 to 100485, plus 100235 and 100236 under the login rule 100230.

| Rule | Level | Meaning |
|---|---|---|
| 100480 | 3 | Any backup event |
| 100481 | 3 | Backup verified |
| 100482 | 10 | Backup failed |
| 100483 | 10 | Stale, no verified backup in time |
| 100484 | 12 | Guard refused a library push for mass change |
| 100485 | 10 | Test event |
| 100235 | 3 | sshd's extra key-found line, which has no user or source |
| 100236 | 3 | Root login on the R730 from the R320 with one of the two backup keys |

## Part A: Prerequisites

The two keys on the R320 (`/root/.ssh/id_ed25519_r730backup` for the library and `/root/.ssh/id_ed25519_r730guests` for the guests) and their `rrsync` entries on the R730 were in place before these scripts ran. The commands that created them are not in this folder. The R730 installer checks the guest key entry before it changes it, and stops if the entry is not in the expected form.

Copy the scripts to each host from the desktop with `scp` into `/root` on the R320 and the R730, and into `/home/****` on VMID 202.

## Part B: R730 Retention

**R730:**

```bash
bash /root/install-r730-retention.sh
```

The script, in order:

1. Checks it is running as root on `****-hv01`
2. Installs the retention script and its daily 00:45 timer
3. Changes the guest key's forced command from `rrsync -wo` to `rrsync -wo -no-del`, with a backup of `authorized_keys`
4. Adds the backup event file to the agent's `ossec.conf`, restarts the agent, and restores the backup if the agent does not come back
5. Runs retention once to take the first snapshots, then writes one test event

Expected last lines:

```
OK 4: test event written. Expect 1 push: Backup alert test from ****-hv01
DONE: R730 part of Stage 1 installed.
```

Check the snapshots and archive counts at any time:

**R730:**

```bash
/usr/local/sbin/homelab-backup-retention.sh status
```

## Part C: R320 Nightly Backup

**R320:**

```bash
bash /root/install-r320-nightly.sh
```

The script, in order:

1. Installs the backup script, the 01:15 backup timer, and the 08:00 stale-check timer
2. Adds the event file to the agent's `ossec.conf`
3. Proves the guest key can write on the R730 and is refused a delete, then previews the library change count with a dry run
4. Writes three test events and starts the first backup in the background

Expected: three pushes, each marked TEST: BACKUP FAILED (guests), BACKUP MISSING (library), and LIBRARY BACKUP BLOCKED. Then:

```
DONE: R320 part of Stage 1 installed.
```

The nightly job, in order:

1. Snapshots `rpool/ripshare` and compares the snapshot with the R730's copy. If more than five existing videos would be deleted or changed, the push is refused and rule 100484 pushes
2. Mirrors the library from the snapshot, not the live folder, so files changing during the copy cannot make it inconsistent, then verifies it
3. Dumps every guest except 101, 102, and 104 with `vzdump`, and archives the host configuration (`/etc`, `/var/lib/pve-cluster`, `/root`, `/usr/local/sbin`, `/var/spool/cron`)
4. Pushes them over the guest key, verifies each by checksum on the R730, and deletes the local staging copies
5. Writes a JSON event for each result

Check the last run:

**R320:**

```bash
/usr/local/sbin/homelab-nightly-backup.sh status
```

Send one test event per alert type:

**R320:**

```bash
/usr/local/sbin/homelab-nightly-backup.sh test-alerts
```

## Part D: Wazuh Rules

**VMID 202:**

```bash
sudo bash /home/****/add-backup-wazuh-rules.sh
```

It backs up `local_rules.xml`, adds 100480 to 100485, runs a `wazuh-logtest` check for each, restarts the manager, and restores the backup if any check or the restart fails. Expected:

```
DONE: all 5 logtest checks passed and wazuh-manager is active with rules 100480 to 100485.
```

## Part E: Rename-Aware Delete Guard

**Symptom that started this part:** every night's library push was refused by the guard after a night of renamed episodes from the rip pipeline.

**R320:**

```bash
bash /root/install-backup-guard-v2-20261108.sh
```

The script backs up `homelab-nightly-backup.sh`, makes three exact-text edits (it stops if any expected text is different), checks syntax and puts the backup back on any failure, records which snapshot was last pushed, and runs a read-only dry run against the R730 copy. A deleted video counts as renamed when a newly added video has exactly the same size in bytes as the old file had in the last pushed snapshot. Expected:

```
DONE: rename-aware guard installed. Tonight's 01:15 run logs 'deleted N (M of them renamed)'.
```

## Part F: Backup Logins on the R730

Each nightly backup is a root login on the R730 from 10.10.50.10. Rule 100230 treats a root login from a source that is not an admin device as unexpected and pushes at level 12.

The key fingerprints were written to `/home/****/r730-backup-fps.txt` on VMID 202 first. They are public key fingerprints, not secrets, and are masked here.

**VMID 202:**

```bash
sudo bash /home/****/fix-wazuh-rule-100230-v1-20261108.sh
```

It adds 100235 for sshd's extra key-found line and 100236 for the two backup keys from the R320, runs six `wazuh-logtest` checks (a different key from the R320 must still reach 100230), and restarts the manager. Expected: `DONE: 6 of 6 tests passed`.

Rule 100236 did not fire live. The fix is in ../push-notification-refinement, Part C.

## Issues

### The guard blocked every night after renames

**Symptom:** the library push was refused every night with the guard's mass-change alert.
**Cause:** a rename deletes the old name on the R730 copy, and the first guard counted every one as a deletion.
**Fix:** Part E. A deletion with an exact size match among the new files counts as a rename.

### The backup's own logins pushed every night

**Symptom:** a level 12 login push from the R730 around 01:15 every night.
**Cause:** rule 100236 had a host name line and an end-of-line anchor that matched the `wazuh-logtest` sample but not the live event.
**Fix:** removed both on November 18. Fingerprint, user root, and source 10.10.50.10 must still match. See ../push-notification-refinement.

## Open Items

- Restore one guest archive and one library file from the R730 and record the result
- Record the first night's results and the test pushes
- Phase 12: Proxmox Backup Server
- Log this work in GLPI if it has not been logged

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

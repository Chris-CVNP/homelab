# Nightly Backups, R320 to R730

**Reference:** Stage 1 of the October 30, 2026 homelab review (backups first). GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, a nightly verified backup of the R320's media library and guests to the R730, with retention on the R730 and every result routed through Wazuh
**Systems:** Dell PowerEdge R320 (Proxmox host, 10.10.50.10), Dell PowerEdge R730 (Proxmox host, 10.10.50.11), Proxmox VMID 202 (Wazuh manager, 10.10.50.202)
**Completed:** October 30, 2026, with a guard fix on November 8 and alert tuning on November 18, follow-ups open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Back up the R320's Jellyfin library and every homelab guest to the R730 every night, without anyone starting it
- Make the R730 the only backup target, with no backup copies kept on the R320
- Make sure the R320 can add backups on the R730 but can never delete them, so a compromised or broken R320 cannot wipe its own backups
- Refuse to push a library change that looks like a mass deletion, instead of mirroring the damage
- Verify every copy by checksum, and alert when a backup fails, is missing, or is refused
- Keep a month of history on the R730 that the R320 cannot touch

## Tools Used

- ZFS snapshots on both hosts, `rpool/ripshare` on the R320 and `tank/backup/*` on the R730
- `rsync` over SSH, with `rrsync` restricting each R320 key to one folder, write-only, with no deletes
- `vzdump` for the guests, plus a `tar` archive of the R320's host configuration
- systemd services and timers for the backup, the stale check, and the R730 retention job
- A JSON event file per host, read by the Wazuh agent, with rules on VMID 202
- `bash` scripts with pre-checks, backups of every changed file, a test of each part, and a restore on failure

## Configuration

### Project Information

- **Type:** Self-assigned infrastructure work, the first item of a full homelab review
- **Source:** the R320, which holds the Jellyfin library on its ZFS pool and runs the homelab guests
- **Target:** the R730 pool `tank`, datasets `tank/backup/ripshare` and `tank/backup/r320-guests`
- **Alerting:** Wazuh rules 100480 to 100485 on VMID 202, pushing through the existing Pushover integration
- **Related:** the R730 was brought up in ../phase-7-dmz-and-r730-bring-up and given Wazuh monitoring in ../r730-security-parity

### Why two keys

The R320 uses two separate SSH keys on the R730, each limited by `rrsync` on the R730's side. The library key can only write inside the library copy. The guest key can only write inside the guest folder, and it was given the no-delete option, so the R320 can add guest archives but cannot remove one. Old archives are removed only by a retention job that runs on the R730 itself. The R320 has no way to delete a snapshot on the R730.

### The delete guard

A mirror copies mistakes as faithfully as it copies data. Before every library push, the backup compares the night's snapshot with the R730's copy and counts how many existing videos would be deleted or changed. If the count is above five, the push is refused, the R730 copy is left as it was, and a level 12 push goes out. On November 8 the guard was found to count every rename as a deletion, so one night of renamed episodes from the rip pipeline blocked every night after it. The guard was changed to treat a deleted video as renamed when a newly added video has exactly the same size in bytes. Only real deletions and changed videos count now.

### Schedule

| Time | Host | Job |
|---|---|---|
| 00:45 | R730 | Retention: snapshot both backup datasets, keep 30 snapshots and the newest 7 archives per guest |
| 01:15 | R320 | Backup: snapshot the library, guard check, mirror, verify, then dump and push the guests and host configuration |
| 08:00 | R320 | Stale check: alert if there is no verified backup in the last 26 hours |

The R320 keeps 14 of its own library snapshots. Guests 101, 102, and 104 are school VMs and are left out on purpose.

### Summary

The full procedure, with every command, is in the runbook.

`install-r730-retention.sh` ran first on the R730. It installed the retention job and its timer, added the no-delete option to the R320's guest key, pointed the Wazuh agent at the backup event file, took the first snapshots, and wrote one test event. `install-r320-nightly.sh` then ran on the R320. It installed the backup, the backup timer, and the stale-check timer, pointed the R320's agent at its event file, proved that the guest key could write but could not delete on the R730, ran a dry run that previewed the library change count, wrote three test events, and started the first backup in the background. `add-backup-wazuh-rules.sh` added rules 100480 to 100485 on VMID 202, checking each with `wazuh-logtest` before the manager was restarted.

On November 8 two follow-ups were made. `install-backup-guard-v2-20261108.sh` taught the guard to tell a rename from a deletion. `fix-wazuh-rule-100230-v1-20261108.sh` added rules 100235 and 100236 so the R320's nightly logins to the R730 with the two restricted keys stop raising the "login from an unexpected source" push. Rule 100236 turned out never to fire on live events, which is covered in Troubleshooting Notes and fixed under ../push-notification-refinement.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in nightly-backups-r320-to-r730-runbook.md. The parts were:

1. Create the two restricted keys and the backup datasets on the R730
2. Install the R730 retention job and lock the guest key to no deletes
3. Install the R320 backup, the stale check, and the Wazuh event file
4. Add the backup rules on VMID 202
5. Prove each alert type with a test event
6. Fix the delete guard so renames do not count as deletions
7. Quiet the R320's own nightly logins on the R730 without weakening the login alert

Two things are worth calling out.

The R320 cannot destroy its own backups. Every protection that matters, snapshots, retention, and deletion, runs on the R730, and the R320's keys can only add files.

A backup that silently stops is caught. The stale check runs separately from the backup and alerts when no verified backup has landed in 26 hours, so a timer that never fires is noticed the next morning.

## Troubleshooting Notes

Two issues came up. Both are in the runbook with symptom, cause, and fix.

The delete guard blocked every night after a batch of renames. Renamed episodes looked like deleted videos, the count went over five, and the library push was refused night after night. The guard was doing its job, but it could not tell a rename from a loss. It now matches a removed file to a new file of exactly the same size before counting it.

The backup's own logins pushed every night. Rule 100236 was meant to log the R320's restricted-key logins on the R730, and it matched in `wazuh-logtest`, but it never fired live, because its host name line and end-of-line anchor did not match the real event. Every nightly login fell through to the level 12 login rule and pushed. This was found during the push notification work on November 18 and fixed there.

## Current Status

The nightly backup, the stale check, and the R730 retention job are installed with their timers, and every result goes to Wazuh. The guard counts only real deletions and changed videos. The R320's nightly logins on the R730 are logged without a push, and any other key from the R320 still pushes at level 12.

Open items:

- No restore from these backups has been recorded yet. A restore of one guest archive and one library file should be done and written up, since an untested backup does not count
- The first night's results and the three test pushes are not recorded in my notes. The installer reported them as written
- Proxmox Backup Server, planned for Phase 12, is still to come
- This work is not yet confirmed as logged in GLPI

## Portfolio Card

Built a nightly backup of a Proxmox host's media library and guests to a second hypervisor, where the source can add backups but cannot delete them: two `rrsync`-restricted SSH keys, one of them write-only with no deletes, ZFS snapshots and retention that run only on the target, and checksum verification of every copy. Added a guard that refuses to mirror a mass deletion, then refined it to tell renames from real losses. Every result, plus a separate stale check, is a JSON event routed through Wazuh to push notifications. Every script backs up what it changes and restores it if a later step fails.

## AI Use Statement

AI assisted in this job. The work, the decisions, and the testing on my systems are mine. This section records where AI assisted, including where it was wrong.

Where it helped: I designed the two-key layout with `rrsync` so the R320 could never delete on the R730, and wrote the backup, retention, and installer scripts to my script standard. AI assisted in drafting the scripts and in testing them against stand-in commands before I ran them.

The decisions are mine. The R730 is the only backup target and nothing is kept on the R320. The school VMs are left out. The library stays writable to Jellyfin and is protected by snapshots and the R730 copy instead of being made read-only.

Where it was wrong:

The first guard, drafted with AI assistance, counted renames as deletions. It worked exactly as written, and it blocked the backup for days after a night of renamed episodes. A guard that is meant to stop a disaster needs to know what normal change looks like.

Rule 100236, drafted with AI assistance, was tested only with `wazuh-logtest` against a sample line, not against a live event. The sample matched and the live event did not, so the rule did nothing for ten days and every nightly login pushed.

Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- nightly-backups-r320-to-r730-runbook.md, the full procedure with every command and what was observed
- scripts/install-r730-retention.sh, the R730 part: retention job, no-delete guest key, Wazuh event file, first snapshots
- scripts/homelab-backup-retention.sh, the R730 retention job
- scripts/install-r320-nightly.sh, the R320 part: backup and stale-check timers, Wazuh event file, key tests, first run
- scripts/homelab-nightly-backup.sh, the nightly backup itself
- scripts/add-backup-wazuh-rules.sh, Wazuh rules 100480 to 100485 on VMID 202
- scripts/install-backup-guard-v2-20261108.sh, the rename-aware delete guard
- scripts/fix-wazuh-rule-100230-v1-20261108.sh, rules 100235 and 100236 for the backup logins
- screenshots/, reserved for redacted captures to be added: the timers listed on both hosts, a backup event in the Wazuh dashboard, the R730 snapshot list, and the guard's dry-run line

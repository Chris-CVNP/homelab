# Push Notification Refinement

**Reference:** Self-assigned work after the push notification service came close to its monthly message limit. GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, cutting Wazuh push notifications down to the ones that matter: a duplicate and rate limiter in front of the push sender, narrow child rules for known false alarms, fixes for rules that never fired live, and a library permission fix that was flooding an agent
**Systems:** Proxmox VMID 202 (Wazuh manager, 10.10.50.202), Dell PowerEdge R320 (library host), Proxmox VMID 200 (Jellyfin), Desktop STEELBYTE, and every Linux machine with a Wazuh agent
**Completed:** November 17 to November 23, 2026, in three rounds, follow-ups open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Stay inside the push service's free monthly message limit, with about two weeks of the month left when the work started
- Push once per problem, not once per event
- Never hold back a login notice: who logged in, where, and with which account
- No pushes for routine work I am doing myself, such as ripping media, and exactly one push for a failed rip or encode
- Fix each noisy alert with a narrow rule that keeps the real alert, instead of turning the alert off
- Find rules that pass their tests but never fire on live events

## Tools Used

- Wazuh on VMID 202: `local_rules.xml` child rules, `wazuh-logtest` with scripted pass and fail checks, and `wazuh-analysisd -t`
- A Python wrapper in front of the existing push integration, with a lock file and a state file for its counters
- Read-only analysis of the alert archives with inline Python, to count which rules and agents were pushing
- POSIX ACLs on the R320's library, with a default ACL and an hourly heal timer
- A systemd timer override for the Proxmox update notice
- `bash` scripts with pre-checks, backups, tests with a fake sender so nothing is pushed, and a restore on failure

## Configuration

### Project Information

- **Type:** Self-assigned monitoring work
- **Push levels:** level 12 is urgent, level 10 is a normal push, below 10 is logged only. The push integration fires at level 10 and above
- **Related:** ../nightly-backups-r320-to-r730, ../blu-ray-rip-pipeline, ../desktop-encrypted-backup, and ../dmz-outbound-monitoring, which was built on round 3

### What was causing the pushes

The alert archives showed a few sources behind most of the month's pushes:

- Building Veeam's recovery media on the desktop wrote executables into a temporary folder for about an hour, and stock rule 92213 pushed for each one. It has never been malware
- Vulnerability scan alerts repeated for the same packages on the same machines
- Every nightly backup login on the R730 pushed, because the rule meant to log it never fired live
- Every night about 1,400 refused writes from Jellyfin's thumbnail job on VMID 200 filled the Wazuh agent's buffer, which raised its own alerts
- Routine desktop activity, such as scheduled tasks being created, pushed at level 10

### The push limiter

The existing push sender was kept unchanged as a second file, and is never opened or printed by these scripts. A wrapper took its place:

- The same rule on the same machine pushes once per 30 minutes
- A failed rip or encode pushes once per job
- At most 10 pushes an hour and 50 a day, with one notice when a cap is reached
- The next push after a hold says how many were held
- Login rules are exempt from all of it and always push: unexpected SSH logins, switch logins, firewall web and SSH logins, and Proxmox web logins with two-factor
- If the wrapper's own logic fails, the alert is sent anyway

Every alert is still logged and indexed in Wazuh. The limiter only decides what reaches the phone.

### Round 1, November 17

| Change | Effect |
|---|---|
| 100616 under 92213 | Desktop executable written to Temp is logged only |
| 100617 under 61618 | Sysmon svchost process alert is logged only |
| 100618 under 61110 | Repeated Windows system error events logged only |
| 100619 under 92043 | netsh firewall rule added is logged only |
| 100507 under 100504 | snapd mount units on Linux logged only |
| 100604 | Scheduled task created lowered from 10 to 3 |
| Port check | The listening ports command drops process IDs and the ports that change by design, so a service restart is not a port change |
| Limiter | Installed as above, with the login exemption |
| Proxmox notice | The update-available notice moved from daily to weekly with a timer override |

### Round 2, November 18 to 21

| Change | Effect |
|---|---|
| 100236 | Fixed so the R320's backup logins on the R730 are logged. Fingerprint, user, and source must still match exactly |
| 100459 | R320 guest configuration changes during the nightly backup window logged only, written in UTC |
| 100653 under 100651 | The CIS AppArmor profiles check flipping every 12 hours is logged only. Every other security check still pushes |
| Library ACL | Jellyfin's group can create its thumbnail folders next to the media, with an hourly heal timer |
| 100786 under 80710 | Promiscuous mode on virtual interfaces from Docker and Proxmox logged only. A real network card still pushes |
| Push off and on | Scripts to pause every push integration without printing secrets, and to put it back |

### Round 3, November 23

| Change | Effect |
|---|---|
| 100553 and 100559 | Threat-intel matches push only on new connections. Replies to a listed address are logged by 100559 at level 6 |
| 100103 | Proxmox heartbeat lowered from 12 to 10 |
| 100458 | Proxmox guest configuration file changes logged only. Other cluster files still push at 12 |
| Limiter | Vulnerability scan alerts hold per machine. Agent-stopped and ports-changed hold for 15 minutes after package activity on that machine |

### Summary

The full procedure, with every command, is in the runbook.

Each change was made by its own script on VMID 202, except the port check, which runs on each Linux machine, and the library ACL, which runs on the R320. Every script backs up the files it changes, checks the configuration, tests the rules with `wazuh-logtest` or the limiter with a fake sender, restarts the manager, and restores the backups if anything fails.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in push-notification-refinement-runbook.md. The parts were:

1. Count which rules and machines were pushing, read only
2. Round 1: child rules, the port check, the limiter, and the login exemption
3. Round 2: the backup login rule, the backup window, the AppArmor check, the library ACL, and virtual interfaces
4. Round 3: threat-intel replies, the heartbeat, guest configuration files, and package-activity holds

Two things are worth calling out.

Nothing was turned off. Every quieted alert is a narrow child rule at a logged level, written so the real event it was protecting against still reaches its parent rule and still pushes. The only exception is the whole-system pause, which is a separate script for a deliberate pause.

A rule that passes its test can still do nothing. Two rules in this project matched their `wazuh-logtest` samples and never fired once on live events. Counting a rule's live alerts in the archives is the only proof that it works.

## Troubleshooting Notes

Five issues came up. All are in the runbook with symptom, cause, and fix. Three are worth reading here.

Rule 100236 never fired. It matched its sample line in `wazuh-logtest` and never matched a live event, because its host name line needed an exact predecoded host name that the live events did not carry, and its pattern ended with an end-of-line anchor that real lines did not satisfy. Both were removed, and the key fingerprints, user, and source address still have to match exactly.

Rule 100459 never fired. The backup window was written in Central time, but Wazuh evaluates rule time windows in UTC. The window was rewritten in UTC to cover the backup in both standard and daylight time.

The first round 3 run broke pushes for an hour. When it restored a failed change, it copied its backups over the live files, and the backups had been saved readable by root only. The rules file and the wrapper were left unreadable to the Wazuh user, and pushes failed from 9:41 to 10:39. The owner and mode were fixed by hand, and the final version restores by writing the backup's contents into the live file, which keeps the live file's owner and mode, and then checks that the Wazuh user can still read and run them.

## Current Status

The limiter is in front of every push, logins always push, and the known false alarms are logged without a push. The R320's nightly logins, the backup window, and Jellyfin's thumbnail job no longer push or flood the agent. Round 3 is installed.

Open items:

- The results of the AppArmor rule and the virtual interface rule are not recorded in my notes. Count their live alerts on VMID 202
- Watch the next month's push count against the free limit
- The CVE pushes are held per machine, which reduces them but does not fix the packages. Each machine's vulnerability list needs its own review
- This work is not yet confirmed as logged in GLPI

## Portfolio Card

Cut a SIEM's push notifications to what matters after it nearly hit its monthly push limit: a Python duplicate and rate limiter in front of the push integration, with a per-job rule for pipeline failures, hourly and daily caps, and logins exempt from every limit. Replaced noisy alerts with narrow Wazuh child rules instead of turning anything off, and found two rules that passed their logtest samples but never fired live, one from an anchored pattern and one from a time window written in local time when Wazuh evaluates UTC. Fixed a library permission problem on a virtiofs share that was flooding an agent's buffer every night.

## AI Use Statement

AI assisted in this job. The work, the decisions, and the testing on my systems are mine. This section records where AI assisted, including where it was wrong.

Where it helped: I traced which rules and machines were pushing, and built the limiter and the rule changes. AI assisted in reading the alert archives, in drafting the scripts, and in testing them with stand-in commands and a fake sender before I ran them.

The decisions are mine. Login notices always push. One push per failed rip. No pushes for ripping. The thumbnail job fixed properly, not turned off. The Proxmox notice weekly.

Where it was wrong:

The first limiter script, drafted with AI assistance, failed its own self-test on VMID 202 because of a path in the test, and restored itself. Pushes that were paused were also being counted against the caps, which I caught.

Rule 100236 and rule 100459, drafted with AI assistance, were tested only with `wazuh-logtest`, and the live alert counts were not checked afterward. Both looked fine and did nothing.

The first round 3 restore, drafted with AI assistance, left two live files unreadable to the Wazuh user and stopped pushes for an hour. A restore has to put back the contents without changing who can read the file.

A diagnostic command, drafted with AI assistance, printed lines from the integration log that contained push service credentials. Since then, commands that read that log filter those lines out.

A status recap, drafted with AI assistance, nearly removed the desktop login push I had asked to keep. I had to correct it.

Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- push-notification-refinement-runbook.md, the full procedure with every command and what was observed
- scripts/fix-push-notifications-v2-20261117.sh, round 1 rules and the limiter
- scripts/fix-port-check-v1-20261117.sh, the listening ports check on each Linux machine
- scripts/fix-push-login-exempt-v1-20261117.sh, the login exemption
- scripts/fix-r320-backup-quiet-v2-20261118.sh, the 100236 fix and rule 100459
- scripts/fix-quiet-window-apparmor-v1-20261119.sh, the UTC backup window and rule 100653
- scripts/fix-trickplay-library-acl-v1-20261119.sh, the library ACL and its heal timer on the R320
- scripts/add-virtual-promisc-rule-vm202-v1.sh, rule 100786
- scripts/pushover-off-vm202-v1.sh and scripts/pushover-on-vm202-v1.sh, pause and resume every push integration
- scripts/push-refine-v5-vm202-20261123.sh, round 3
- Not included: version 1 of the round 1 script, versions 3 and 4 of the round 3 script, and the Proxmox notice timer override, which was a single command
- screenshots/, redacted captures:
  - 01-cve-push.png, vulnerability scan pushes for one machine, the kind the limiter now holds per machine
  - still to capture: the push count before and after, a held-push notice, and the limiter's log lines

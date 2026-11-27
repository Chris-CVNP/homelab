# Push Notification Refinement Runbook

**Systems:** Proxmox VMID 202 (Wazuh manager, 10.10.50.202), Dell PowerEdge R320 (10.10.50.10), Proxmox VMID 200 (Jellyfin, 10.10.150.100), Desktop STEELBYTE, every Linux machine with a Wazuh agent
**Plan items:** push limiter, login exemption, false-alarm child rules, rules that never fired live, library ACL, round 3 tuning
**Completed:** November 17 to November 23, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version].

## Purpose

This runbook documents the push notification refinement, written so another technician could repeat it:

- Part A: round 1, the limiter and the first child rules
- Part B: the listening ports check
- Part C: round 2, rules that never fired live
- Part D: the library ACL for Jellyfin's thumbnails
- Part E: pause and resume pushes, and virtual interfaces
- Part F: round 3

All commands on VMID 202 run in a root shell. Scripts are copied from the desktop with `scp` to `/home/****/` first.

## Final State

On VMID 202:

- `/var/ossec/integrations/custom-pushover` is the limiter, owned root:wazuh, mode 750
- `/var/ossec/integrations/custom-pushover-send` is the original push sender, unchanged
- `/var/ossec/logs/pushover-dedup.json` holds the limiter's counters
- `local_rules.xml`, owned wazuh:wazuh, mode 660, has rules 100616 to 100619, 100507, 100236 (fixed), 100458, 100459, 100559, 100653, and 100786, and 100604 at level 3 and 100103 at level 10

On every Linux agent, the listening ports command in `ossec.conf` drops process IDs and by-design random ports.

On the R320, the library has an ACL entry and a default ACL for Jellyfin's group, and `ripshare-acl-heal.timer` re-applies it hourly. On VMID 200 the jellyfin user was also added to the library owner's group, because virtiofs enforces the owner, group, and other bits.

## Part A: Round 1

**VMID 202:**

```bash
bash /home/****/fix-push-notifications-v2-20261117.sh
```

The script, in order:

1. Checks the Wazuh user can write `/var/ossec/logs`, where the limiter keeps its counters
2. Backs up `local_rules.xml` and `custom-pushover`
3. Renames the original sender to `custom-pushover-send` without opening it, and installs the limiter as `custom-pushover`
4. Adds the round 1 child rules and lowers 100604
5. Checks the configuration with `wazuh-analysisd -t`
6. Tests the limiter with a fake sender, which must record the expected number of sends
7. Restarts the manager, and restores both files on any failure

Expected: `DONE: push refinement installed.`

Version 1 of this script failed at step 6 because its test wrote to a folder that did not exist, and it restored both files. Version 2 fixed the test.

Exempt the login rules from the limiter:

**VMID 202:**

```bash
bash /home/****/fix-push-login-exempt-v1-20261117.sh
```

It edits the limiter, compiles it, tests it as the Wazuh user with a fake sender, and restores the backup on failure. No manager restart is needed. Expected: `DONE: login pushes are exempt from dedup and caps.`

Tests used, one push expected only where stated:

**VMID 200 (root shell), expected one push, for the service file only:**

```bash
touch /etc/systemd/system/snap-zz-pushtest.mount; sleep 20; rm -f /etc/systemd/system/snap-zz-pushtest.mount; sleep 20; touch /etc/systemd/system/zz-pushtest.service; sleep 20; rm -f /etc/systemd/system/zz-pushtest.service; sleep 20; echo done
```

**Desktop (PowerShell), expected no push:**

```powershell
Copy-Item C:\Windows\System32\whoami.exe "$env:TEMP\pushtest-20261117.exe"; Start-Sleep 20; Remove-Item "$env:TEMP\pushtest-20261117.exe"
```

## Part B: Listening Ports Check

**Each Linux machine with a Wazuh agent, and VMID 202:**

```bash
bash /home/****/fix-port-check-v1-20261117.sh
```

It backs up `ossec.conf`, adds two steps to the end of the stock netstat command (remove the process ID, and drop avahi-daemon's and systemd-timesyncd's random UDP ports and containerd's random loopback TCP port), tests the new command, checks the configuration, restarts Wazuh, and restores on failure. The first check after the change alerts once, because the output format changed. Expected: `DONE: port check now ignores process IDs and by-design random ports.`

## Part C: Round 2, Rules That Never Fired

**VMID 202:**

```bash
bash /home/****/fix-r320-backup-quiet-v2-20261118.sh
```

It removes 100236's host name line and end-of-line anchor, adds 100459 for guest configuration changes during the backup window, and runs `wazuh-logtest` with three lines: each backup key must reach 100236, and a fake key must stay on 100230. Expected: `DONE: 100236 fixed and 100459 added.` Editing the rules file sends one expected push from the Wazuh-files-changed rule.

Rule 100459 still did not fire, because the window was in Central time.

**VMID 202:**

```bash
bash /home/****/fix-quiet-window-apparmor-v1-20261119.sh
```

It moves 100459's window from 01:10 to 02:45 to 06:10 to 08:45 UTC, which covers the 01:15 backup in both CST and CDT, and adds 100653 for the CIS check "Ensure all AppArmor Profiles are in enforce or complain mode" going from passed to failed. Ubuntu ships stock profiles in unconfined mode, so the check flips every 12 hours with no process actually unconfined. Expected: `DONE: backup window fixed and AppArmor check logged only.`

Count a rule's live alerts to prove it fires, for example 100236 today:

**VMID 202:**

```bash
grep -c '"id":"100236"' /var/ossec/logs/alerts/alerts.json
```

## Part D: Library ACL for Jellyfin's Thumbnails

**Symptom:** about 1,400 permission errors from VMID 200 every night at 03:00, filling the Wazuh agent's buffer. Jellyfin's thumbnail job could not create its folders next to the media.

**Cause:** the library is shared to VMID 200 over virtiofs, where ownership is by number. The library belongs to the R320's user and group 1000, and Jellyfin runs as a different user and group.

**R320:**

```bash
bash /root/fix-trickplay-library-acl-v1-20261119.sh
```

It saves every current ACL in the library to a restore file, adds an entry and a default entry for Jellyfin's group on every library folder (owners, modes, and files are not changed), and installs the hourly heal timer, because an upload that sets folder modes can narrow the ACL mask on new folders. It restores the saved ACLs on failure. Expected: `DONE: Jellyfin can create folders in the library.`

Undo:

**R320 (use the restore file name the script printed):**

```bash
systemctl disable --now ripshare-acl-heal.timer
```

The ACLs are put back with `setfacl --restore=` and the restore file the script printed.

The jellyfin user on VMID 200 was also added to the library owner's group. The command used is not in my notes.

## Part E: Pause and Resume Pushes, and Virtual Interfaces

Pause every push integration. Alerts are still detected, logged, and indexed:

**VMID 202:**

```bash
bash /home/****/pushover-off-vm202-v1.sh
```

It moves every integration block whose name contains pushover into a root-only save file, `/root/pushover-integrations.saved`, without printing it.

Resume:

**VMID 202:**

```bash
bash /home/****/pushover-on-vm202-v1.sh
```

Pushes were paused on November 21 and resumed the same day.

Virtual interfaces in promiscuous mode:

**VMID 202:**

```bash
bash /home/****/add-virtual-promisc-rule-vm202-v1.sh
```

It confirms the sample line reaches stock rule 80710 first, adds 100786 for veth, br-, docker0, tap, and Proxmox firewall bridge interfaces, and checks with `wazuh-logtest` that a virtual interface reaches 100786 and a real one stays on 80710. It also prints the limiter's settings and the sends in the last hour. Expected: `DONE.`

## Part F: Round 3

**VMID 202:**

```bash
bash /home/****/push-refine-v5-vm202-20261123.sh
```

The script, in order:

1. Stops if 100458 or 100559 already exist, or if 100103 is not in its expected form
2. Backs up `local_rules.xml` and the limiter
3. Adds 100559 at level 6 for reply traffic to threat-intel addresses. Level 6 because Wazuh checks sibling rules highest level first, and the firewall rule 100307 at level 5 would otherwise match first
4. Lowers 100103 to 10 and adds 100458
5. Adds the per-machine hold for vulnerability alerts and the 15-minute package-activity hold for agent-stopped and ports-changed
6. Checks the configuration, runs `wazuh-logtest`, and runs the limiter's self-test with a fake sender
7. Confirms the Wazuh user can still read the rules and run the limiter
8. Restarts the manager. Any failure restores both files by content, keeping their owner and mode

Expected: `DONE: push refinement round 3 (v5) installed.`

## Issues

### Limiter self-test failed

**Symptom:** version 1 reported `wrapper self-test failed (expected 2 sends, got 0)` and restored.
**Cause:** the test's fake sender wrote to a folder that did not exist.
**Fix:** version 2.

### Held pushes counted against the cap

**Symptom:** pushes that were paused still counted against the hourly and daily caps.
**Cause:** a bug in the limiter's counting, which I caught during testing.
**Fix:** corrected in the limiter before round 1 was finished.

### Rule 100236 never fired live

**Symptom:** every R320 backup login pushed, and 100236 had no live alerts.
**Cause:** an exact host name line and an end-of-line anchor that the live events did not satisfy.
**Fix:** Part C.

### Rule 100459 never fired live

**Symptom:** guest configuration changes during the backup still pushed.
**Cause:** Wazuh evaluates rule time windows in UTC, and the window was in Central time.
**Fix:** Part C, second script.

### Round 3 restore broke pushes

**Symptom:** no pushes from 9:41 to 10:39 on November 23.
**Cause:** version 3 restored by copying backups that were readable by root only over the live files, leaving the rules file and the limiter unreadable to the Wazuh user.
**Fix:** the owner and mode were reset to match the originals, the rules file wazuh:wazuh 660 and the limiter root:wazuh 750. Version 5 restores by content and checks access.

## Open Items

- Count live alerts for 100653 and 100786
- Watch the next month's push count
- Review each machine's vulnerability list
- Log this work in GLPI if it has not been logged

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

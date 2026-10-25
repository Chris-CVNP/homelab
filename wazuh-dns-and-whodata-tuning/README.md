# Wazuh Alert Tuning: DNS Tunneling False Alarm and Who Changed Wazuh's Own Files

**Reference:** GLPI Change, number to be added when logged
**Scope:** Steelbyte homelab, security monitoring
**System:** Wazuh manager, Proxmox VMID 202, 10.10.50.202
**Completed:** October 9, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Software version numbers are left out on purpose.

## Objectives

- Stop the DNS tunneling push from firing every time the Windows desktop signs in, without weakening the rule for anything else
- Make the push for changes to Wazuh's own files say which account made the change, so my own work is recognizable at a glance
- Limit the second change to the Wazuh manager only, with no effect on any other machine
- Leave both original rules untouched and add narrow child rules instead
- Prove each change with real events and real pushes, not only with a rule test

## Tools Used

- `wazuh-logtest` (testing a log line against the rules before the manager is restarted)
- `wazuh-analysisd -t` and `wazuh-syscheckd -t` (validating rules and file monitoring settings)
- `auditctl` (reading the loaded audit rules and confirming who-data added its own)
- `apt-get` (installing the audit plugin package who-data needs)
- `service` and `systemctl` (restarting auditd and the Wazuh manager)
- `grep` against the Wazuh alert log (counting alerts by rule ID, reading a security check result)
- `stat` and `find` (owner, group, and mode of the audit configuration files)
- `Resolve-DnsName` and `Clear-DnsClientCache` (triggering the DNS lookup on purpose from the desktop)
- `scp` and `sha256sum` (moving each script to the manager and verifying it before running)

## Configuration

### Project Information

- **Reference:** GLPI Change, number to be added when logged
- **Type:** Self-assigned tuning work on my own alerting
- **Host:** Wazuh manager, VMID 202, 10.10.50.202 on VLAN 50
- **Source of the first alert:** Windows desktop, 10.10.65.11 on VLAN 65
- **Rules added:** 100328 (child of 100324), 100412 (child of 100405)
- **Rules edited:** none
- **Monitoring changed:** two file monitoring lines on the manager switched from real-time to who-data
- **Package added:** the audit plugin package, on the manager only
- **Related:** the network this sits on is documented in ../network-topology.md

### Scenario Summary

Two pushes arrived within twenty minutes of each other and both were my own activity.

The first was the DNS tunneling rule. It fired when I turned the desktop on and signed in. The name that was looked up had the form intc-keyid, then forty hexadecimal characters, then -v2, under microsoftaik.azure.net. Rule 100324 pushes on any DNS name that has a single label of 52 or more letters, digits, underscores, or hyphens, and that label is 54 characters long. The name belongs to Microsoft's TPM attestation service. Windows asks it for an attestation key certificate, and the name is built from the TPM vendor code and the ID of the TPM's endorsement key. Microsoft documents the domain as the TPM attestation URL pattern. So the lookup is normal Windows behavior and will repeat.

The second was rule 100405, which pushes when one of Wazuh's own rule, decoder, configuration, or integration files is added, changed, or deleted. I had just run a script with sudo that changed the rules file, and I read the push as an alert about my sudo login. It was not. It was the file change. The push was correct, but it did not say who made the change, and that is the part I wanted. I do not mind getting that alert. I want it to tell me it was me.

For the first, the fix is child rule 100328 at level 3, which is logged and not pushed. It matches only the exact shape of the attestation name under that exact domain. An attacker cannot tunnel data through that domain because they do not control it, and a look-alike name with the Microsoft name in the middle of a different domain still pushes.

For the second, Wazuh's file monitoring has a who-data mode. It is real-time monitoring plus the account behind the change, taken from the Linux audit service. I switched only the two monitoring lines that cover Wazuh's own folders on the manager, and added child rule 100412, which sends the same text as 100405 with the account that logged in, the account the change ran as, and the program used.

Evidence: 01-own-files-push-before.png shows the 100405 push as it was, with the file path and no account. 02-who-data-pushes-and-security-check.png shows two pushes from the new rule ending in "Changed by" with the account name, and between them the unexpected security check push described under Troubleshooting Notes.

## Steps Taken

The full procedure is in wazuh-dns-and-whodata-tuning-runbook.md. The parts were:

1. Identify the DNS name and confirm against Microsoft's documentation that it is the TPM attestation service
2. Add rule 100328 with a script that backs up the rules file, validates, runs six tests, and restores on failure
3. Trigger the lookup on purpose from the desktop and count the alerts under the new rule
4. Check the three things who-data needs on the manager before changing anything
5. Install the audit plugin package, switch the two monitoring lines to who-data, and add rule 100412
6. Create and delete a test file in a monitored folder and confirm both pushes name the account
7. Find the audit configuration file that failed a security check as a side effect, and correct its group and mode
8. Repeat the who-data test after the correction and confirm the security check returned to passed

Step 4 matters. Who-data depends on the audit service, a plugin package, and the absence of one specific audit rule that suppresses it. The check showed the audit service running, the suppressing rule absent, and the plugin package not installed. Without that check the change would have been made on a system that could not support it.

## Troubleshooting Notes

Two issues came up, both in the who-data work.

Turning on who-data caused a different alert. About a minute after who-data started, a push arrived saying a security check had gone from passed to failed: the check that audit configuration files have the correct group owner. When who-data starts, Wazuh writes its own plugin configuration file into the audit plugins folder. It wrote the file with the wazuh group and a mode readable by everyone, while every other file in that folder is owned by root with group root and a tighter mode. One command listing files under the audit folder whose group is not root returned exactly that one file. The fix was to give it the same owner, group, and mode as its neighbors. Wazuh's source shows it rewrites that file only when it is missing or its contents differ, so the correction should hold across restarts. It held across the restart of both services that day.

The fix script's own verification proved less than it claimed. After restarting the audit service and the manager, the script waited for who-data's audit rules to appear and then checked that the file had not been rewritten. It found the rules in the same second the manager came back, which means it may have been looking at rules left over from before the restart. Its two success lines were therefore checked too early to count as proof. The real proof came from a second manual check a minute later: the alert count under the new rule had gone from two to four after a repeat of the file test, and the file still had the corrected owner, group, and mode.

The first issue is the one worth remembering. A change made to improve one alert caused a different control to fail, and the monitoring caught it within minutes. That is the watch-the-watchers work from an earlier phase doing its job on my own change.

## Current Status

Both rules are live on the manager and both were verified with real events.

Rule 100328: two real lookups from the desktop were logged under it and neither produced a push. Rule 100324 is unchanged and still pushes for any other long random-looking name.

Rule 100412: four alerts are logged under it from two rounds of the file test. The first two pushes arrived on my phone and name the account. Rule 100405 is unchanged and still covers changes that have no login behind them.

The audit plugin file has the corrected owner, group, and mode, and the security check reports passed again.

Open items:

- I did not confirm on my phone that the second pair of who-data pushes arrived. The alerts for them are logged at push level, but I am not claiming the delivery
- Only the form of the attestation name ending in -v and a number is exempted. The older form without it is one character short of the tunneling rule's threshold, so it does not reach that rule at all
- A change made by a timer or a service has no logged-in account, so it keeps the original 100405 wording. A push without "Changed by" means no person at a login session made the change
- The corrected file has survived one restart of both services. It has not yet been through a full reboot of the manager
- This work is not yet logged as a GLPI Change

## Portfolio Card

Tuned two custom Wazuh detections on a self-hosted SIEM after both alerted on my own activity. Traced a DNS tunneling alert to the Windows TPM attestation service by matching the queried name against the vendor's documented URL pattern, then exempted only that exact name shape under that exact domain with a logged-only child rule, leaving the parent detection intact and proving with tests that look-alike names still alert. Enabled who-data file integrity monitoring on the SIEM's own configuration folders so that change alerts carry the login account, the effective account, and the program, after first verifying the audit prerequisites on the live system. Caught and corrected a side effect of my own change within minutes, when the monitoring flagged a configuration benchmark check that the new audit plugin file had caused to fail. Every change was scripted with backup, validation, and automatic restore, and each was verified with real events instead of only a rule test.

## AI Use Statement

AI was used throughout this work, and this section records what it actually did.

Where it helped: identifying the DNS name by searching Microsoft's documentation and two Microsoft support threads that show the same name shape, instead of answering from memory. Reading the Wazuh source to get the real field names for the who-data account fields before writing the rule, and to learn that sibling child rules are ordered by level, which is why the new rule explicitly steps aside for the logged-only threat intelligence rule. Writing the three scripts to my script standard with backup, validation, and restore. Correcting me when I read the file-change push as a sudo login alert.

The decisions are mine. Keeping the file-change alert and asking for it to identify the account was my call, not a suggestion to silence it. So was limiting the change to the manager, and the rule that the original detections are never edited or loosened.

Where it was wrong or fell short:

Its who-data change caused a security check to fail, and it did not anticipate that. Wazuh creates a plugin file with a group the benchmark does not accept. A third script was needed to clean up after the second.

The verification inside that third script was not real proof. It reported that who-data was running and that Wazuh had not rewritten the file, but it checked in the same second the manager restarted, so it could have been reading leftover state. To its credit it pointed this out itself when it read my output, and gave me a second check that did prove it. The script should not have been able to report success that early in the first place.

It could not verify from any source that the audit service accepts the plugin file with the tighter mode. It said so, and relied on the other files in the folder already using that mode plus the live test. That turned out fine, but it was an assumption tested on my live system.

Across this and the other projects in this repository the pattern holds: AI is useful for reading documentation and source quickly and for structure, and it is unreliable enough on specifics about my environment that nothing is trusted until I have run it and read the output myself.

## Files In This Folder

- README.md, this document
- wazuh-dns-and-whodata-tuning-runbook.md, the full procedure with every command, the expected output, and what was observed
- scripts/tune-wazuh-rule-100324.sh, adds rule 100328 for the TPM attestation lookup. The endorsement key ID in its test lines is replaced with a placeholder in this published copy
- scripts/add-wazuh-whodata-own-files.sh, installs the audit plugin package, switches the two monitoring lines to who-data, and adds rule 100412
- scripts/fix-af-wazuh-conf-group.sh, corrects the owner, group, and mode of the audit plugin file Wazuh creates
- screenshots/01-own-files-push-before.png, the 100405 push before the change, with no account named
- screenshots/02-who-data-pushes-and-security-check.png, two pushes from rule 100412 naming the account, and the security check push between them
- ../network-topology.md, the VLAN layout and VM inventory this system sits inside

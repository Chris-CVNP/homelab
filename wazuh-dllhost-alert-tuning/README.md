# Wazuh Alert Tuning: COM Surrogate Pushes on Every Right-Click

**Reference:** GLPI Change, number to be added when logged
**Scope:** Steelbyte homelab, security monitoring, Windows desktop agent
**Systems:** Wazuh manager (Proxmox VMID 202) and the Windows 11 desktop agent
**Completed:** October 8, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Software version numbers are left out on purpose.

## Objectives

- Stop the flood of urgent push notifications that arrived every time a file or folder was right-clicked on the desktop
- Find out what was actually launching before silencing anything
- Keep the stock detection working for every launch that has not been identified as known good
- Make the change with a backup, a configuration test, and an automatic restore if anything fails
- Prove the result from the alert log instead of assuming it

## Tools Used

- Wazuh dashboard, Discover view (reading the full alert document)
- `grep`, `sort`, `uniq` against the Wazuh alert log (counting alerts by rule and by command line)
- `tasklist /svc` (naming the services inside a process ID)
- `Get-AppxPackage`, `Select-String` (finding which installed app package registers a COM class)
- `reg query` and the PowerShell registry provider (classic and packaged COM registration lookups)
- `scp` and `sha256sum` (moving scripts to the manager and verifying them before running)
- `wazuh-analysisd -t` (configuration test before the manager restart)
- `systemctl` (manager restart and state check)
- Pushover on the phone (the alert channel, and the final proof that the pushes stopped)

## Configuration

### Project Information

- **Type:** Self-assigned alert tuning, security monitoring project
- **Manager:** Wazuh manager on Proxmox VMID 202
- **Agent:** Windows 11 desktop, agent 004, running Sysmon with a community configuration
- **Stock rule involved:** 61638, Sysmon - Suspicious Process - dllhost.exe, level 12
- **Stock exemption involved:** 61639, a child of 61638 that lowers the alert when the parent is svchost.exe or services.exe
- **New rule:** 100608, a child of 61638, level 3, logged only
- **Custom rule range used:** the block I reserved for Windows desktop rules
- **Push threshold:** the Pushover integration fires at level 10 and above, so level 3 is recorded but does not page me
- **Related:** the network this sits on is documented in ../network-topology.md

### Scenario Summary

Right-clicking any file or folder on the desktop sent six or seven urgent pushes to my phone, all reading Sysmon - Suspicious Process - dllhost.exe. Evidence: 01-pushover-alert-list.png shows the wall of identical alerts in one minute, and 02-pushover-alert-detail.png shows one of them.

dllhost.exe is the Windows COM Surrogate. Windows uses it to run a component outside the program that asked for it, so that a crash in the component does not take the program down with it. Attackers also abuse it for process injection, which is why Wazuh ships a rule for it. The stock rule is very broad: it fires at level 12 on every dllhost.exe process creation that Sysmon reports. A second stock rule is supposed to take the alert back down when the parent process is svchost.exe or services.exe, which is the normal case.

That exemption was never matching on my desktop. The full alert in the Wazuh dashboard showed why. Sysmon recorded the parent process with a process ID but no name: ParentImage, ParentCommandLine, and ParentUser were all a dash, and the parent process GUID was all zeros. The exemption matches on the parent's image name, and there was no image name in the event to match. Evidence: 03-wazuh-alert-event-fields.png, 04-wazuh-alert-parent-missing.png, and 05-wazuh-alert-rule-fields.png.

Before changing any rule I checked three things.

First, the parent. The alert gave the parent process ID. On the desktop that process ID was svchost.exe hosting DcomLaunch, the Windows service that normally starts COM Surrogates. So the parent was the legitimate one, and the only problem was that the event did not carry its name. Evidence: 06-parent-pid-and-registry-check.png.

Second, the component. Every dllhost.exe launch carries a /Processid argument with a GUID that identifies what it is hosting. The GUID was not in any of the classic COM registration keys, which is where I expected it. It turned out to be registered inside an installed app package instead. Windows 11 lets packaged apps add entries to the right-click menu, and those handlers run inside dllhost.exe. The first GUID belonged to the Microsoft 365 Copilot app, which attaches an Ask Copilot entry to 25 file types. Evidence: 07-package-manifest-search.png and 08-package-manifest-surrogate-server.png.

Third, how many there were. The first GUID was one of eight. Counting the day's alerts by command line showed eight different GUIDs, and each one traced to an installed app that adds a right-click menu entry.

| GUID starts | App | Package signature | Alerts that day |
|---|---|---|---|
| E6950302 | Notepad++ | Developer | 11 |
| CA6CC9F1 | Windows Notepad | Store | 11 |
| 4A616E61 | Microsoft 365 Copilot | Store | 9 |
| BFE0E2A4 | Photos | Store | 4 |
| 8AB635F8 | Clipchamp | Store | 4 |
| 2430F218 | Paint | Store | 4 |
| FDADFEE3 | AMD Software | Developer | 1 |
| 9F156763 | Windows Terminal | Store | 1 |

Evidence: 09-rule-install-and-guid-owners.png shows the count by GUID and the owner of each one. The two packages marked Developer are installed outside the Store, which is normal for both of those apps, and both are apps I installed.

The fix is one rule, 100608. It is a child of the stock rule, so it is only evaluated on events the stock rule already caught. It matches only when the image is dllhost.exe in the Windows System32 folder and the command line carries one of the eight identified GUIDs, and it records the event at level 3. Everything else still alerts at level 12. I did not turn the stock rule off, and I did not lower it for dllhost.exe in general, because a COM Surrogate with an unknown GUID, an odd path, or no command line at all is exactly the thing the rule exists to catch.

## Steps Taken

The full procedure with every command is in dllhost-alert-tuning-runbook.md. The phases were:

1. Read one full alert in the Wazuh dashboard and find why the stock exemption did not apply
2. Identify the parent process ID on the desktop
3. Look up the GUID in the classic COM registry keys, which found nothing
4. Search the installed app package manifests and the packaged COM registry area, which found the owner
5. Install rule 100608 for the first GUID with a script that backs up, tests, and restores on failure
6. Count the day's alerts by command line, which showed seven more GUIDs
7. Identify the owner of each of the seven
8. Replace rule 100608 with a version that lists all eight
9. Verify with real right-clicks and a count of what the desktop agent fired afterward

## Troubleshooting Notes

### Issue 1: The first rule stopped one alert out of eight

After rule 100608 went live I was still getting six or seven pushes on every right-click.

Root Cause: The rule was written from a single alert and covered a single GUID. One right-click starts a separate COM Surrogate for every app that has added a menu entry, and there were eight of them.

Resolution: Counted the day's 61638 alerts by command line to get the complete list, identified the owner of each GUID on the desktop, and replaced the rule with one that lists all eight.

Result: No pushes on right-click. The lesson is to pull the whole population of alerts before writing a rule, and not to build the fix from the first example.

### Issue 2: The GUID was not where COM registrations normally live

The lookup of the GUID under the classic AppID and CLSID registry keys returned not present for all five locations checked.

Root Cause: Packaged apps register their COM classes inside the package, not in the classic keys. The registration lives in the app manifest and in a separate packaged COM area of the registry.

Resolution: Searched every installed package manifest for the GUID and queried the packaged COM registry area.

Result: Both pointed to the same Store-signed package, and the manifest named the component as a File Explorer context menu handler.

### Issue 3: The copy to the manager failed with No such file or directory

Incorrect command:

```powershell
scp .\add-wazuh-rule-100608.sh ********@10.10.50.202:~/
```

Root Cause: The command used a path relative to the current folder. PowerShell was sitting in the user profile folder, and my downloads are kept on a different drive.

Resolution: Used the full path to the file in the Downloads folder.

Result: The file copied at 100 percent and its checksum matched on the manager.

### Issue 4: The install script reported that the rule already exists

A second run of the install script logged ERROR: rule 100608 already exists, nothing changed.

Root Cause: The script had already been run once by a combined copy-and-run command from the desktop, and it was then started a second time.

Resolution: None needed. The script checks for the rule ID before it touches anything and exits if it is there.

Result: A count of rule 100608 entries in the rules file returned 1, so the rule was not duplicated.

### Issue 5: A check script crashed with a traceback

A read-only script meant to summarize the desktop's recent alerts ended with KeyError: 'description'.

Root Cause: The script assumed every alert in the log has a rule description field, and at least one did not.

Resolution: Replaced it with a simple count of the rule ID in the alert log, and later a grep that lists rule, level, and description together.

Result: Both checks ran clean and gave the numbers used in this document. The crash changed nothing on the system, because that script only reads.

## Current Status

Right-clicking a file or folder on the desktop no longer sends a push. In the check run after the update, rule 100608 had recorded 20 COM Surrogate launches under the eight-GUID version and 2 under the first version, all at level 3. Evidence: 10-rule-update-and-verification.png shows the update running, the configuration test passing, the manager coming back up, and that count.

Not proven:

- The same check listed 38 rule 61638 alerts. It read the last 400 lines of the alert log, which reaches back before the update, and its output has no timestamps. I expect those are from before the fix, but that output does not prove it. The phone staying quiet is the evidence I have.
- Why Sysmon records the DcomLaunch parent without a name on this machine has not been determined. The rule works around the gap. It does not close it.

Open items:

- Any app that adds a new right-click menu handler will have a new GUID and will push again until it is identified and added to the rule. That is intended, since a new shell extension is worth one look, but it means this rule needs maintenance.
- The rule trusts the System32 path plus a listed GUID. A process that copied one of those exact command lines would be logged at level 3 instead of pushed. I accepted that trade for now.
- The same check showed level 10 pushes for scheduled tasks created under a SoftLanding folder. Those are a separate source of noise and have not been looked at.
- This work still needs to be logged as a GLPI Change.

## Portfolio Card

Traced a flood of urgent SIEM push notifications on a Windows 11 endpoint to a stock Wazuh rule that flags every COM Surrogate launch, and to a stock exemption that silently never applied because Sysmon was logging the parent process without a name. Confirmed the parent was the legitimate DCOM launcher by process ID, then identified eight separate COM class GUIDs by searching installed app package manifests after the classic COM registry keys came up empty, and tied each one to a signed, installed application that adds a File Explorer right-click entry. Wrote a narrowly scoped child rule that lowers only those eight identified launches from the System32 path to logged-only, leaving the stock detection live for every other dllhost.exe launch. Deployed it with scripts that back up the ruleset, test the configuration, and restore automatically on failure, and verified the outcome from the alert log.

## AI Use Statement

AI was used throughout this work, and this section records what it actually did instead of a general acknowledgment.

Where it helped: reading the stock Wazuh ruleset to explain exactly what rules 61638 and 61639 match, which is what turned a vague false positive into a specific question about the missing parent name. Suggesting the packaged COM lookup when the classic registry keys came back empty. Writing the two install scripts in my script standard with a backup, a configuration test, and an automatic restore.

What was mine: the requirement, which was to stop the pushes without going blind. Running every command on my own systems, reading the output, and deciding what to do with it. Confirming that the eight apps are ones I installed.

Where it was wrong, because that is the more useful half of this:

It wrote the first rule from a single alert. It had given me a script to list every GUID, I sent a dashboard screenshot of one alert instead, and it built the fix from that one alert without going back for the full list. The result was a rule that stopped one push out of eight, and I had to tell it the problem was not fixed.

It gave me a copy command with a relative path and told me to run it from wherever I had saved the file. It failed twice. The location of my Downloads folder was already established in earlier sessions and it had not checked.

It wrapped commands in a new SSH connection when I already had the session open, which I have told it before not to do.

One of its read-only check scripts crashed with a Python traceback because it assumed a field that is not always present.

Its first guess at where the COM registration would be was the classic registry keys, and it was not there.

Across this and the other projects in this repository the pattern holds: AI is useful for reading documentation and source quickly and for structure, and it is unreliable enough on specifics about my environment that nothing is trusted until I have run it and read the output myself.

## Files In This Folder

- README.md, this document
- dllhost-alert-tuning-runbook.md, the full procedure with every command, the expected output, and what was observed
- scripts/add-wazuh-rule-100608.sh, installs rule 100608 for the first GUID
- scripts/update-wazuh-rule-100608.sh, replaces rule 100608 with the eight-GUID version
- screenshots/01-pushover-alert-list.png, the flood of identical pushes on the phone
- screenshots/02-pushover-alert-detail.png, one push opened
- screenshots/03-wazuh-alert-event-fields.png, the alert in the Wazuh dashboard: image, command line, and the all-zero parent GUID
- screenshots/04-wazuh-alert-parent-missing.png, the raw event text showing the parent fields as a dash
- screenshots/05-wazuh-alert-rule-fields.png, the rule ID, level, and MITRE mapping on the alert
- screenshots/06-parent-pid-and-registry-check.png, the parent process ID resolved to the DcomLaunch service host, and the classic registry keys returning not present
- screenshots/07-package-manifest-search.png, the package that owns the first GUID
- screenshots/08-package-manifest-surrogate-server.png, the manifest lines naming the component as a context menu handler
- screenshots/09-rule-install-and-guid-owners.png, the failed copy, the first install, the alert count by GUID, and the owner of each remaining GUID
- screenshots/10-rule-update-and-verification.png, the update run and the verification count
- ../network-topology.md, the VLAN layout and VM inventory this system sits inside

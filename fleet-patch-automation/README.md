# Fleet Patch Automation

**Reference:** Stage 2 of the October 30, 2026 homelab review (patching gaps). GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, automatic updates on every homelab guest with a reboot policy per guest, a monthly notify-only check on both Proxmox hosts, a weekly notify-only check for software that apt does not update, and a daily patch report routed through Wazuh
**Systems:** Proxmox VMIDs 200 (Jellyfin and Caddy), 201 (GLPI), 202 (Wazuh manager), 203 (FreePBX), 204 (RipEncode-01), containers 240 and 241, Dell PowerEdge R320 and R730 (Proxmox hosts)
**Completed:** October 31 to November 2, 2026, with gap fixes on November 8, follow-ups open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Keep every homelab VM and container updated automatically, without me starting it
- Never install updates on the Proxmox hosts automatically, but tell me when they are ready
- Reboot after an update only where it is safe: never the Wazuh manager or the phone system on their own, and never the encode VM in the middle of a job
- Catch software that apt does not update: container images and Caddy
- Report every result through Wazuh, and alert when updates fail, stop running, or are waiting on a reboot
- Leave the school VMs alone

## Tools Used

- `unattended-upgrades` on every Debian and Ubuntu guest, with the homelab's settings in their own file so the distribution's file is never edited
- systemd timer overrides to move the nightly run and to schedule the reports
- `apt-get --download-only` on the hosts, so updates are ready but never installed
- A Python check against Docker Hub and Caddy's GitHub releases, which pulls and installs nothing
- A JSON event file on each machine, read by Wazuh, with rules 100760 to 100767 on VMID 202
- `bash` scripts with pre-checks, backups of every changed file, a test run, and a restore on failure

## Configuration

### Project Information

- **Type:** Self-assigned infrastructure work from a full homelab review
- **Excluded:** school VMs 101 and 102, and spare school VM 104
- **Hosts:** patching stays manual on the R320 and the R730. I do not use a paid Proxmox subscription, so the hosts use the free repositories
- **Related:** ../r730-security-parity, which is where the Wazuh agent was first held so a routine upgrade cannot make an agent newer than the manager

### Reboot policy by guest

| Mode | Guests | After an update that needs a reboot |
|---|---|---|
| auto | VMID 200, VMID 201, CT 240 | Reboots right after the nightly run |
| report | VMID 202 (Wazuh), VMID 203 (FreePBX) | Never reboots by itself. The report pushes on the first day, then every three days |
| idle | VMID 204 (encode VM) | Reboots at 04:30 only if nothing is encoding, verifying, or waiting. Otherwise it waits a night |
| relay | the R320, for CT 240 | CT 240 has no Wazuh agent, so the R320 runs its report and passes it to the host's agent |

The nightly run was moved to 03:30, with up to 15 minutes of random delay, after the 01:15 backup. The daily report runs at 07:30.

### What the report says

| Status | Rule | Level | Meaning |
|---|---|---|---|
| ok | 100761 | 3 | Last night's run finished. Lists what was upgraded |
| failed | 100762 | 10 | The run, a host check, or an app check failed |
| stale | 100763 | 10 | No nightly run in 26 hours |
| reboot | 100764 | 10 | A reboot is needed |
| test | 100765 | 10 | Test event |
| host-ready | 100766 | 10 | A Proxmox host has updates downloaded and ready to install by hand |
| app-ready | 100767 | 10 | A new container image or Caddy release was found |

Rule 100760 is the base for every patch event, and the "nothing waiting" results stay there, logged only. The rules were first written as 100500 to 100505, which were already in use, and moved to 100760 in a second version of the script.

### Hosts

On the first of every month at 09:00, or at the next boot if the host was off, each host refreshes its package lists and downloads every waiting update without installing it. The push names the main Proxmox packages, says when a new kernel is included so a reboot is needed after installing, and warns when the Wazuh agent is in the list, because the agent must never be newer than the manager.

### Software apt does not update

Every Monday at 09:00 the GLPI VM's running container images are checked against Docker Hub, both for a newer tag of the same shape and for the same tag rebuilt with base image fixes. On VMID 200, Caddy is checked against its latest release, because its apt repository failed once before and stopped updating it. Nothing is ever pulled, installed, or restarted. A finding pushes once and is logged after that until something new appears.

### Gaps found on November 8

A second review found three gaps. On Ubuntu and Debian the setup had followed the security pocket only, so bug-fix updates such as time zone data were not installed. CT 241, the desktop backup share, had no automatic updates at all. On VMID 204, needrestart could restart the rip services during an update and kill an encode. `set-auto-updates-v1-20261108.sh` fixed all three on each guest. The Wazuh package holds were not touched.

### Summary

The full procedure, with every command, is in the runbook.

`setup-patch-v1-20261031.sh` was run on each guest with its mode, after `add-patch-wazuh-rules-v2-20261031.sh` added the rules on VMID 202. For VMID 203 it first checks that FreePBX's Debian sources name the release by codename and not by the word stable, so a Debian release change cannot be pulled in as a routine update. `setup-host-updates-v1-20261101.sh` was run on both hosts after `add-host-update-rule-v1-20261101.sh` added rule 100766. `setup-app-check-v1-20261102.sh` was run on VMID 201 and VMID 200 after `add-app-update-rule-v1-20261102.sh` added rule 100767. Each setup script ended with a test run of its report. `set-auto-updates-v1-20261108.sh` closed the November 8 gaps, testing each change with an `unattended-upgrade` dry run.

VMIDs 205 and 206, built later in November, use the same security update method set up on VMID 203. See ../firefly-income-tax-tracker and ../vaultwarden-password-manager.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in fleet-patch-automation-runbook.md. The parts were:

1. Add the patch report rules on VMID 202
2. Set up automatic updates, the reboot policy, and the daily report on each guest
3. Relay CT 240's report through the R320
4. Add the monthly notify-only check on both hosts
5. Add the weekly check for container images and Caddy
6. Close the gaps found on November 8

Two things are worth calling out.

Every automated job has a check that alerts when it does not run. A nightly update that silently stops is caught by the stale report the next morning, which is the same lesson as the fail2ban jail that once watched the wrong service for six days.

The hosts are never patched by a timer. They download, report, and wait for me, because a hypervisor update can need a reboot of every guest at once and is a decision, not a side effect.

## Troubleshooting Notes

Two issues are in the runbook with symptom, cause, and fix.

The first rule numbers collided. The rules were drafted as 100500 to 100505, which already belonged to the Linux host behavior rules. A second version of the script moved them to 100760.

Automatic updates covered less than intended. The first setup followed the security pocket only, CT 241 was built after the setup and was missed, and an update could restart the encode service in the middle of a job. The November 8 review found all three, and one script fixed them with a dry run test and an undo on failure.

## Current Status

Every in-scope guest installs updates every night, reboots by its own policy, and reports daily to Wazuh. Both hosts download updates monthly and push when they are ready to install. Container images on the GLPI VM and Caddy on VMID 200 are checked weekly and push only when something new appears. The Proxmox update notice was moved from daily to weekly during ../push-notification-refinement.

Open items:

- The first daily reports from each guest and the first monthly host pushes are not recorded in my notes. Each setup script ended with a test run
- Confirm the patch automation actually ran on every guest by reading each guest's last report in Wazuh, as planned in the test-and-verify list
- This work is not yet confirmed as logged in GLPI

## Portfolio Card

Automated patching across a Proxmox homelab with a reboot policy per guest: automatic reboots where safe, report-only for the SIEM and the phone system, and an idle-only reboot for the encode VM that waits until no job is running. Kept hypervisor patching manual but automated the waiting part, with a monthly download-only check that pushes when updates are ready and warns when they would make a SIEM agent newer than its manager. Added a weekly notify-only check for container images and a reverse proxy that apt does not update. Every job reports through Wazuh, with a stale alert when a job stops running.

## AI Use Statement

AI assisted in this job. The work, the decisions, and the testing on my systems are mine. This section records where AI assisted, including where it was wrong.

Where it helped: I wrote the setup, report, and check scripts to my script standard, with the homelab's settings in their own file so the distribution's files are untouched. AI assisted in drafting the scripts and in testing them against stand-in commands before I ran them.

The decisions are mine. No automatic installs on the hosts. No paid subscription. The school VMs are left out. The Wazuh manager and the phone system reboot only when I reboot them.

Where it was wrong:

The rules, drafted with AI assistance, used a number range that was already taken, because the live rules file was not checked first. The rule ranges are written down, and they should be read before any new rule is numbered.

The first setup, drafted with AI assistance, was narrower than what I asked for, security updates only when I asked for everything to be kept updated, and it did not cover a container built afterward. A second review was needed to close that.

Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- fleet-patch-automation-runbook.md, the full procedure with every command and what was observed
- scripts/add-patch-wazuh-rules-v2-20261031.sh, rules 100760 to 100765 on VMID 202
- scripts/setup-patch-v1-20261031.sh, automatic updates, reboot policy, and the daily report on one guest
- scripts/patch-report-v1-20261031.sh, the daily report
- scripts/reboot-if-idle-v1-20261031.sh, VMID 204's idle-only reboot
- scripts/add-host-update-rule-v1-20261101.sh, rule 100766 on VMID 202
- scripts/setup-host-updates-v1-20261101.sh, the monthly notify-only check on a Proxmox host
- scripts/add-app-update-rule-v1-20261102.sh, rule 100767 on VMID 202
- scripts/setup-app-check-v1-20261102.sh, installs the weekly check
- scripts/app-update-check-v1-20261102.py, the weekly check for container images and Caddy
- scripts/set-auto-updates-v1-20261108.sh, the November 8 gap fixes
- screenshots/, redacted captures:
  - 01-auto-updates-set-on-guests.png, the automatic update script finishing on two guests
  - still to capture: a daily ok report in the Wazuh dashboard, a host-ready push, and the app check's result

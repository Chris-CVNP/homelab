# Phase 8: Lynis Security Auditing and VM Hardening

**Reference:** Security project Phase 8. GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, scheduled security auditing and hardening of the Linux virtual machines
**Systems:** Proxmox VMID 200 (media server, DMZ), Proxmox VMID 201 (GLPI), Proxmox VMID 202 (Wazuh manager)
**Completed:** October 10, 2026 for the three virtual machines. The two Proxmox hosts are still open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Get a measured hardening score for every Linux virtual machine, with the first result saved as its baseline
- Run the audit on a schedule, and get an alert when the schedule stops running
- Send the results through the existing Wazuh monitoring instead of building a second alert path
- Alert when a score drops or a new warning appears, not on every audit
- Review every finding and end each one as fixed, accepted with a reason, or deferred
- Apply the fixes in a way that cannot lock me out of a machine

## Tools Used

- Lynis, from each machine's own package source, run in non-interactive cron job mode
- systemd timers, one monthly for the audit and one weekly for the stale check
- The Wazuh agent `localfile` reader for one JSON summary file per machine
- Wazuh `local_rules.xml` and `wazuh-logtest`, to test the rules against sample lines before a restart
- `sshd -t` and `sshd -T`, to test and read back the SSH configuration before it is used
- `sysctl.d`, `modprobe.d`, and `limits.d` drop-in files, so every change is one file that can be removed
- `bash` scripts with a read-only look, a backup, a test, and a way back
- A test system with a real Lynis audit, to run every script before it touched a live machine

## Configuration

### Project Information

- **Type:** Self-assigned infrastructure project, Phase 8 of the homelab security plan
- **Audited machines:** VMID 200 (10.10.150.100), VMID 201 (10.10.50.201), VMID 202 (10.10.50.202)
- **Monitoring:** Wazuh manager on VMID 202
- **New Wazuh rules:** 100520 to 100525. The range is reserved through 100526
- **Excluded:** the coursework virtual machines, and a temporary test container
- **Not yet done:** the R320 and R730 Proxmox hosts

### Why the results go through Wazuh

The original plan for this phase had a wrapper script send the score straight to the phone. By the time the work started, every other alert in the lab already went through Wazuh, which keeps the history and sends the push. A second path would have meant a second set of credentials on every machine and alerts that the dashboard never sees. So the audit writes one line of JSON per run, the Wazuh agent reads it, and Wazuh rules decide what is worth a push.

### Why the alert is a change, not a score

A Lynis score on its own is not something to react to. A drop in the score, or a warning that was not there before, is. Each machine keeps its own baseline: the score and the list of warning IDs from the audit I last accepted. A run that matches the baseline is recorded at a low level and sends nothing. A run where the score falls five or more points below the baseline, or where a warning appears that is not in the baseline, sends a push. After fixing findings, the baseline is saved again so the better score becomes the new starting point.

### Why there is a stale check

A scheduled job that stops running looks exactly like a job that runs and finds nothing. A second timer checks every week when the last audit finished. If none has finished in 40 days, it writes a stale line and Wazuh sends a push.

### Summary

The full procedure, with every command, is in the runbook.

`lynis-audit.sh` is one script, the same on every machine. Its install step installs Lynis, turns off the daily timer the package switches on by itself, installs the script and its two timers, and adds the summary file to the Wazuh agent's configuration, restoring the old configuration if the agent does not come back. Its run step audits, keeps the last twelve reports, compares the result with the baseline, and writes one summary line.

`add-lynis-wazuh-rules.sh` added six rules on the Wazuh manager. Before restarting the manager it sends a sample line for every rule through `wazuh-logtest` and checks the rule number and level. If any sample lands on the wrong rule, it puts the old rule file back and does not restart.

| Rule | Level | Fires when |
|---|---|---|
| 100520 | 3 | Any audit summary line |
| 100521 | 3 | A baseline was saved |
| 100522 | 10, push | The score fell five or more points below the baseline |
| 100523 | 10, push | A warning appeared that is not in the baseline |
| 100524 | 10, push | No audit has finished in 40 days |
| 100525 | 10, push | The audit ran but produced no report |

All three machines were installed and baselined. A forced stale check on each one reached the manager as rule 100524, which proved the path from each machine to the alert rules.

First baselines:

| Machine | Hardening index | Warnings | Suggestions |
|---|---|---|---|
| VMID 200 (media server) | 66 | 1, reboot needed | 50 |
| VMID 201 (GLPI) | 60 | 2 | 49 |
| VMID 202 (Wazuh) | 60 | 2, reboot needed and no host firewall | 48 |

The findings from all three were then sorted into three piles. Fix: small changes that make the machine harder to attack and should not break anything. Accept: findings already covered another way, or where the change risks more than it gains. Defer: worth doing, but each needs its own plan, such as a host firewall on the Wazuh machine.

Two of the Fix pile needed my answer first. SSH TCP forwarding was turned off on all three, because I do not tunnel traffic through these machines, and on the DMZ machine it is exactly what an attacker with a stolen login would use to reach the internal network. The print service was disabled on the media server, because nothing prints from it. Left alone on purpose: the SSH login attempt limit, the SSH port, USB storage (the media server reads optical discs over USB), locking the kernel's module loading, and password ageing.

`vm-hardening.sh` applies the Fix pile. Every change goes into its own drop-in file or is recorded before it is made. It writes the SSH settings first, tests them with `sshd -t`, reads them back with `sshd -T`, and stops if key login would not stay enabled or another file overrides a setting. It then sets kernel network and memory protections, blocks unused network protocol and FireWire modules, limits core dumps, tightens permissions on the cron and SSH configuration, writes a login banner, disables the print service where it is running, and purges configuration left behind by removed packages.

After applying, a safety timer waits five minutes. Unless the confirm step is run from an SSH login opened after the change, the timer undoes everything on its own. The confirm step checks the age of the login it is run from, so it cannot be confirmed from the window that made the change, which proves nothing.

| Machine | Before | After hardening | After restart and new baseline |
|---|---|---|---|
| VMID 201 (GLPI) | 60 | 79 | 79 |
| VMID 202 (Wazuh) | 60 | 72 | 73 |
| VMID 200 (media server) | 66 | 77 | 77 |

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in phase-8-lynis-auditing-and-vm-hardening-runbook.md. The parts were:

1. Write and test the audit script and the Wazuh rules on a test system with a real Lynis audit
2. Check the rule numbers are free on the Wazuh manager, then install the rules with the sample test
3. Install the audit on each virtual machine, which also saves its first baseline
4. Force a stale check on each machine to prove the path to the Wazuh rules
5. Sort every finding into Fix, Accept, or Defer, and answer the two questions that needed me
6. Write and test the hardening script on the test system, including the automatic undo
7. Apply it on VMID 201, then VMID 202, then VMID 200, each confirmed from a new login inside five minutes
8. Save a new baseline on each machine
9. Restart each machine and save the baseline again, so the reboot warning is gone from the starting point

Two things are worth calling out.

The hardening script was built so that a bad setting could not lock me out. SSH was the change most likely to do that, so it is written first, tested, and read back before anything else is touched, and the whole change undoes itself unless a fresh login proves it works.

The order of the machines was chosen on purpose. GLPI went first because it matters least if it breaks. The media server went last because it is the one other people use.

## Troubleshooting Notes

On the test system, the hardening script moved the score from 57 to 71 and its revert put every file back exactly. Two steps could not be tested there, because the test system had neither a print service nor leftover package configuration. Both ran for the first time on the media server, which is why its read-only look was reviewed before it was applied.

The confirm on VMID 201 did not appear in the screenshots sent back, so whether its change had stayed or been undone by the timer was not known. Rather than assume, the hardening log on that machine was read. It showed the confirm at 10:55:41, inside the window. This matters because a baseline saved after an undo would be higher than the real score, and the next audit would send a false score-dropped alert.

VMID 201 has no sudo for the normal account, so every step there was run from a root shell, and its confirm was run through `su`.

## Current Status

The three virtual machines are audited monthly, checked weekly for a stalled audit, hardened, and baselined after a restart. A falling score, a new warning, a failed audit, or a stalled schedule sends a push through Wazuh.

Open items:

- Lynis audits on the R320 and R730 Proxmox hosts. Their findings need a filter, because many generic hardening suggestions do not apply to a hypervisor
- The review of the failed checks from Wazuh's configuration assessment of the R320, which scored it at 43 percent
- The R730 had no Wazuh agent when this phase was planned. It has one now (see ../r730-security-parity), so its audit results can be shipped
- VMID 200's two remaining warnings have not been looked at yet
- VMID 202's remaining warning is the deferred host firewall
- VMID 201's remaining warning is a single DNS server
- The Accept and Defer lists need a dated review
- This work is not yet logged in GLPI

## Portfolio Card

Designed and deployed scheduled Lynis security auditing for three Linux servers in a segmented home lab, reporting through an existing Wazuh deployment instead of a second alert path. Each machine keeps a baseline score and warning list, and alerts fire only on a change: a score drop of five or more points, a warning not in the baseline, a failed audit, or a schedule that has not run in 40 days. Wrote six Wazuh rules and an installer that tests every rule against sample lines and restores the old rule file on any mismatch before the manager restarts. Sorted every finding into fix, accept, or defer, with a reason for each. Wrote a hardening script that applies SSH, kernel, module, permission, banner, and service changes as removable drop-in files, tests SSH before anything else, and undoes everything after five minutes unless a new login proves access still works. Raised the hardening index from 60 to 79, 60 to 73, and 66 to 77 on the three machines.

## AI Use Statement

AI was used through this whole phase, and this section records what it did, including what it got wrong.

Where it helped: it wrote the audit script, the Wazuh rules, and the hardening script, and ran them against a real Lynis audit on a test system before I ran them. It built the five-minute undo and the check that the confirm comes from a new login. It sorted the findings into the three piles and explained the two I had to decide, including what SSH tunneling is and why it matters on the DMZ machine.

The decisions are mine. Sending everything through Wazuh instead of the direct push in my original plan. Turning TCP forwarding off. Disabling the print service. Leaving USB storage alone because of the disc drive. The order of the machines. Going with the recommended sorting after it was explained.

Where it was wrong, or close to it:

When the first baselines came back, one output arrived without its machine name, and it assigned that output to VMID 201 by guessing. The guess was right, but it should have asked or had me run the show command on that machine.

It could not tell from my screenshots whether VMID 201's change had been confirmed, and at first it treated the change as done. The log check settled it. A step whose result decides the next step should end with a line that shows the result, so nobody has to infer it.

The header of the rule installer says the rules run from 100520 to 100526. There are six rules, 100520 to 100525, and 100526 is unused. The range is reserved, but the comment should say so.

The pattern is the same as in the other projects in this repository. It is strong when it tests on a real system before I do, and weak when it fills a gap with an assumption. Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- phase-8-lynis-auditing-and-vm-hardening-runbook.md, the full procedure with every command and what was observed
- scripts/lynis-audit.sh, installs and runs the audit, keeps the baseline, writes the summary line, and checks for a stalled schedule
- scripts/add-lynis-wazuh-rules.sh, adds Wazuh rules 100520 to 100525 with a sample test before the manager restarts
- scripts/vm-hardening.sh, applies the Fix pile with a read-only look, a five-minute automatic undo, a confirm from a new login, and a full revert
- screenshots/, reserved for redacted captures to be added: the rule installer passing its samples, a forced stale alert in the Wazuh dashboard, the before and after scores, and a confirm from a new login

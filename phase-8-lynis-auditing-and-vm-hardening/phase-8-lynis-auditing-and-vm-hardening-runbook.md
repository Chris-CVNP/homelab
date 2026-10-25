# Phase 8 Lynis Auditing and VM Hardening Runbook

**Systems:** Proxmox VMID 200 (media server, DMZ), Proxmox VMID 201 (GLPI), Proxmox VMID 202 (Wazuh manager)
**Plan items:** Phase 8, scheduled Lynis auditing reported through Wazuh, then hardening from the findings
**Completed:** October 10, 2026 for the three virtual machines. The Proxmox hosts are open items

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, the account name is written as four asterisks.

## Purpose

This runbook documents the Lynis audit and hardening work on the three Linux virtual machines, written so another technician could repeat it. The work was done in this order:

- Part A: add the Wazuh rules on the manager
- Part B: install the audit on each machine and save the first baseline
- Part C: prove the path with a forced stale check
- Part D: sort the findings
- Part E: apply the hardening on each machine, one at a time
- Part F: restart each machine and save the final baseline

## Final State

Each of the three machines has:

- Lynis, from its own package source, with the package's own daily timer turned off
- `/usr/local/sbin/lynis-audit.sh`, run by `lynis-audit.timer` once a month and checked by `lynis-audit-stale.timer` once a week
- A baseline in `/var/lib/lynis-audit/`, and the last twelve reports in `/var/lib/lynis-audit/reports/`
- A summary file, `/var/log/lynis-audit/lynis_summary.json`, read by the Wazuh agent
- The hardening drop-in files from `vm-hardening.sh`, with its backup in `/root/vm-hardening-state/`

The Wazuh manager on VMID 202 has rules 100520 to 100525 in `/var/ossec/etc/rules/local_rules.xml`. Rules 100522 to 100525 are level 10 and send a push.

## Environment

VMID 200: Ubuntu Server, media server and reverse proxy, 10.10.150.100, in the DMZ.

VMID 201: GLPI, 10.10.50.201. The normal account has no sudo here, so commands are run from a root shell.

VMID 202: Wazuh manager, 10.10.50.202. It audits itself as well. Its Wazuh service is the manager, not an agent, and `lynis-audit.sh` detects this.

Desktop: Windows, PowerShell 7, used to copy the scripts and to open the second SSH window for each confirm.

Test system: a separate Linux system with Lynis installed, used to run each script for real before it was run on a live machine.

## Part A: Wazuh Rules on the Manager

### A.1 Check that the rule numbers are free

**VMID 202:**

```bash
sudo bash add-lynis-wazuh-rules.sh check
```

Expected: `Rule numbers 100520 to 100526 are free.` and `Marker lines already present: 0`.

### A.2 Install the rules

**VMID 202:**

```bash
sudo bash add-lynis-wazuh-rules.sh install
```

The installer backs up `local_rules.xml`, appends the rules, and runs one sample line per rule through `wazuh-logtest`. Expected: six `PASS` lines, then `DONE install: rules 100520 to 100526 are live.` If any sample fails, the backup is put back and the manager is not restarted.

To take the rules back out:

```bash
sudo bash add-lynis-wazuh-rules.sh remove
```

## Part B: Install the Audit and Save the First Baseline

### B.1 Install

Run on each machine. VMID 201 from a root shell, the other two with sudo.

**VMID 200, 201, and 202:**

```bash
sudo bash lynis-audit.sh install
```

Observed on VMID 200:

```
OK: Lynis is installed.
OK: turned off the package's own daily timer.
OK: timers are on (audit monthly, stale check weekly).
OK: wazuh-agent now reads /var/log/lynis-audit/lynis_summary.json (backup: /var/ossec/etc/ossec.conf.bak-lynis).
DONE install. Next: bash /usr/local/sbin/lynis-audit.sh run
```

### B.2 First audit

The first audit on a machine becomes its baseline.

**VMID 200, 201, and 202:**

```bash
sudo bash /usr/local/sbin/lynis-audit.sh run
```

Observed:

| Machine | Result |
|---|---|
| VMID 200 | BASELINE saved: hardening index 66, 1 warnings, 50 suggestions |
| VMID 201 | BASELINE saved: hardening index 60, 2 warnings, 49 suggestions |
| VMID 202 | BASELINE saved: hardening index 60, 2 warnings, 48 suggestions |

### B.3 Read the result

**VMID 200, 201, and 202:**

```bash
sudo bash /usr/local/sbin/lynis-audit.sh show
```

This prints the baseline, the warnings and suggestion count in the last report, the last three summary lines, and the two timers. On VMID 200 the one warning was KRNL-5830, a reboot needed after updates. The next audit was scheduled for November 1 and the next stale check for October 12.

## Part C: Prove the Path

A stale check with the limit set to zero days always writes a stale line, which is the quickest way to make each machine send a rule 100524 alert.

**VMID 200, 201, and 202:**

```bash
sudo STALE_DAYS=0 bash /usr/local/sbin/lynis-audit.sh stale-check
```

Expected on the machine: `STALE: last finished audit was 0 days ago.` Observed on the manager: a rule 100524 alert from each of the three machines.

## Part D: Sort the Findings

The suggestions from all three machines were sorted in one pass into three piles:

- **Fix:** small changes that make the machine harder to attack and should not break anything. These went into `vm-hardening.sh`
- **Accept:** findings already covered another way, mostly by Wazuh, or where the change risks more than it gains, or would mean rebuilding the machine
- **Defer:** worth doing, but each needs its own plan and test, such as a host firewall on VMID 202

Decisions made for the Fix pile:

| Item | Decision | Reason |
|---|---|---|
| SSH TCP forwarding | Off on all three | Not used. On the DMZ machine it is the way a stolen login reaches the internal network |
| Print service | Disabled on VMID 200 | Nothing prints from the media server |
| SSH login attempt limit | Left as it is | |
| SSH port | Left as it is | |
| USB storage | Left alone on all three | VMID 200 reads optical discs over USB |
| Locking kernel module loading | Left alone | |
| Password ageing | Left alone | |

## Part E: Apply the Hardening

### E.1 What the script changes

| Area | Change | Where |
|---|---|---|
| SSH | X11 and agent forwarding off, TCP forwarding off, verbose logging, at most 2 sessions per connection, idle client check every 300 seconds | `/etc/ssh/sshd_config.d/20-****-hardening.conf` |
| Kernel | Restricted kernel pointers and ptrace, SysRq off, unprivileged BPF off, BPF JIT hardening, no core dumps from setuid programs, no ICMP redirects, reverse path filtering, logging of impossible source addresses | `/etc/sysctl.d/90-****-hardening.conf` |
| Modules | DCCP, SCTP, RDS, TIPC, and FireWire blocked from loading | `/etc/modprobe.d/****-hardening.conf` |
| Core dumps | Hard and soft limit of zero | `/etc/security/limits.d/90-****-nocore.conf` |
| Permissions | `/etc/crontab` and `sshd_config` to 600, the cron folders to 700 | modes recorded first |
| Banner | Authorized use warning | `/etc/issue`, `/etc/issue.net`, originals backed up |
| Print service | All CUPS units stopped and disabled, only where they were running | units recorded first |
| Packages | Leftover configuration of removed packages purged | list recorded, not undone by revert |

### E.2 Copy the script

**Desktop:**

```powershell
$d=(New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path; $f=Get-ChildItem $d -Filter 'vm-hardening*.sh' | Sort-Object LastWriteTime -Descending | Select-Object -First 1; $f.FullName; scp $f.FullName ****@10.10.50.201:/home/****/vm-hardening.sh; scp $f.FullName ****@10.10.50.202:/home/****/vm-hardening.sh; scp $f.FullName ****@10.10.150.100:/home/****/vm-hardening.sh
```

Before each apply, the checksum of the copy was compared with the tested file.

### E.3 Look, apply, confirm, baseline

Order: VMID 201, then VMID 202, then VMID 200. Shown for VMID 202.

**VMID 202:** the read-only look.

```bash
sudo bash /home/****/vm-hardening.sh show
```

**VMID 202:** apply.

```bash
sudo bash /home/****/vm-hardening.sh apply
```

Expected: one `OK` line per area, then `APPLIED. Safety timer armed for 300 seconds.`

**Desktop, a new PowerShell window, within five minutes:**

```powershell
ssh -t ****@10.10.50.202 "sudo bash /home/****/vm-hardening.sh confirm"
```

Expected: `CONFIRMED: a new login works with the new settings. The changes stay.` If the new login fails, do nothing. The timer undoes everything after five minutes.

On VMID 201 the confirm goes through `su`, because the account has no sudo there:

```powershell
ssh -t ****@10.10.50.201 "su -c 'bash /home/****/vm-hardening.sh confirm'"
```

**VMID 202:** only after CONFIRMED, save the new baseline.

```bash
sudo bash /usr/local/sbin/lynis-audit.sh baseline
```

Undo on any machine, any time, as root:

```bash
bash /home/****/vm-hardening.sh revert
```

### E.4 Results

| Machine | Before | After | Notes |
|---|---|---|---|
| VMID 201 | 60 | 79 | Applied 10:55:10, confirmed 10:55:41 |
| VMID 202 | 60 | 72 | |
| VMID 200 | 66 | 77 | All four print service units disabled, 29 leftover package configurations purged, confirmed 11:03:38 |

## Part F: Restart and Final Baseline

Each audit still carried a reboot warning from earlier updates, and the module blocks only take effect at boot. Each machine was restarted at a quiet time and the baseline saved again.

**VMID 200, 201, and 202, after the restart:**

```bash
sudo bash /usr/local/sbin/lynis-audit.sh baseline
```

| Machine | Final baseline | Remaining warnings |
|---|---|---|
| VMID 201 | 79 | NETW-2705, a single DNS server |
| VMID 202 | 73 | No host firewall, deferred |
| VMID 200 | 77, with 32 suggestions | 2, not yet reviewed |

VMID 200 was restarted as part of its media library cutover, the same evening.

## Issues

### Whether a confirm had happened was not visible

**Symptom:** after the VMID 201 apply, the screenshots sent back showed the score of 79 but no confirm line.
**Cause:** the confirm was run in a second window that was not captured.
**Fix:** read the end of the log on the machine.

```bash
tail -n 3 /var/log/vm-hardening.log; ls /root/vm-hardening-state/
```

It showed `CONFIRMED` at 10:55:41 and a `confirmed` marker file. If it had shown `REVERTED`, the baseline saved after the apply would have been higher than the real score, and the next audit would have sent a false score-dropped alert.

### Two steps could not be tested before the live run

**Symptom:** none. This is a gap in the testing, recorded so it is not forgotten.
**Cause:** the test system had no print service and no leftover package configuration.
**Fix:** the read-only look on VMID 200, the only machine with a print service, was reviewed before its apply.

### An output arrived without its machine name

**Symptom:** one of the first baseline results was pasted without the prompt that names the machine.
**Cause:** the output was copied without its first line.
**Fix:** none was needed, the result was later confirmed as VMID 201. Every result should be read from `show` on a named machine rather than matched by its numbers.

## Open Items

- Lynis on the R320 and R730 Proxmox hosts, with a filter for suggestions that do not apply to a hypervisor
- Review of the failed checks in Wazuh's configuration assessment of the R320, which scored it at 43 percent
- VMID 200's two remaining warnings
- The deferred host firewall on VMID 202
- A dated review of the Accept and Defer lists
- This work is not yet logged in GLPI

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

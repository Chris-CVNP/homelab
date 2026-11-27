# Fleet Patch Automation Runbook

**Systems:** Proxmox VMIDs 200, 201, 202 (Wazuh manager, 10.10.50.202), 203, 204, containers 240 and 241, Dell PowerEdge R320 (10.10.50.10) and R730 (10.10.50.11)
**Plan items:** Stage 2 of the October 30 review: 2A guest updates and reports, 2B host notify-only checks, 2C app notify-only checks, and the November 8 gap fixes
**Completed:** October 31 to November 2, 2026, with gap fixes on November 8

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version].

## Purpose

This runbook documents automatic patching and patch reporting across the homelab, written so another technician could repeat it:

- Part A: patch report rules on VMID 202
- Part B: guest updates, reboot policy, and daily report
- Part C: monthly notify-only check on the Proxmox hosts
- Part D: weekly notify-only check for container images and Caddy
- Part E: November 8 gap fixes

## Final State

Each in-scope Debian and Ubuntu guest has:

- `unattended-upgrades` installed and enabled, following both the security and the regular updates pockets
- `/etc/apt/apt.conf.d/52homelab-unattended` with its reboot policy. Debian's and Ubuntu's own `50unattended-upgrades` is left untouched
- The nightly run at 03:30 with up to 15 minutes of random delay
- `/usr/local/sbin/patch-report.sh` and `patch-report.timer` at 07:30, writing `/var/log/homelab-patch/patch.json`
- Backups of every changed file in `/var/backups/homelab-patch`

VMID 204 also has `reboot-if-idle.sh` and its 04:30 timer, and a needrestart exclusion for the rip services in `/etc/needrestart/conf.d/90-homelab-rip.conf`.

Both Proxmox hosts have `host-update-check.sh` and a timer on the first of the month at 09:00, persistent across a missed run, writing to the same event file.

VMID 200 and VMID 201 have `/usr/local/sbin/app-update-check.py` and a timer on Mondays at 09:00, persistent across a missed run.

VMID 202 has rules 100760 to 100767. The table is in the README.

## Part A: Patch Report Rules

**VMID 202:**

```bash
sudo bash /home/****/add-patch-wazuh-rules-v2-20261031.sh
```

It backs up `local_rules.xml`, adds 100760 to 100765, runs a `wazuh-logtest` check for each, restarts the manager, and restores the backup if anything fails. Expected:

```
DONE: all 5 logtest checks passed and wazuh-manager is active with rules 100760 to 100765.
```

## Part B: Guest Updates and Reports

Copy `setup-patch-v1-20261031.sh`, `patch-report-v1-20261031.sh`, and on VMID 204 `reboot-if-idle-v1-20261031.sh` to each guest first.

Run one of these on each guest, with the mode from the README's reboot policy table.

**VMID 200 and VMID 201:**

```bash
sudo bash setup-patch-v1-20261031.sh auto
```

**VMID 202 and VMID 203:**

```bash
sudo bash setup-patch-v1-20261031.sh report
```

**VMID 204:**

```bash
sudo bash setup-patch-v1-20261031.sh idle
```

**CT 240 (no Wazuh agent):**

```bash
bash setup-patch-v1-20261031.sh auto --no-agent
```

**R320, to relay CT 240's report to the host's agent:**

```bash
bash /root/setup-patch-v1-20261031.sh relay 240
```

The script, in order:

1. On FreePBX only, checks that the Debian sources name the release by codename and not as stable, and stops without changing anything if they do not
2. Installs and enables `unattended-upgrades`
3. Writes the reboot policy to its own file and confirms `apt-config` reads it back
4. Moves the nightly run to 03:30
5. Installs the daily report and, in idle mode, the idle-only reboot
6. Adds the event file to the Wazuh agent, or to the manager itself on VMID 202
7. Runs the report once as the test

Expected last line: `DONE: <hostname> set to '<mode>'.` The relay ends with `DONE: CT 240 reports relayed daily at 07:40.`

Run the report by hand:

```bash
/usr/local/sbin/patch-report.sh
```

On VMID 204, see whether a reboot would happen tonight without rebooting:

```bash
/usr/local/sbin/reboot-if-idle.sh --dry-run
```

## Part C: Proxmox Hosts, Notify Only

**VMID 202:**

```bash
sudo bash /home/****/add-host-update-rule-v1-20261101.sh
```

Expected: `DONE: all 3 logtest checks passed and wazuh-manager is active with rule 100766.`

**R320, then R730:**

```bash
bash /root/setup-host-updates-v1-20261101.sh
```

It installs the check and its timer, makes sure the agent reads the event file (with a backup and a restore on failure), and runs the check once. The check runs `apt-get update`, then downloads every waiting update without installing it, and writes host-ready, host-current, or failed. Expected:

```
DONE: <hostname> checks for updates monthly; nothing is ever installed automatically.
```

Installing host updates stays a manual step. When the push warns that the Wazuh agent is in the list, the agent stays held until the manager is upgraded first.

## Part D: Container Images and Caddy, Notify Only

**VMID 202:**

```bash
sudo bash /home/****/add-app-update-rule-v1-20261102.sh
```

Expected: `DONE: all 4 logtest checks passed and wazuh-manager is active with rule 100767.`

Copy `app-update-check-v1-20261102.py` and `setup-app-check-v1-20261102.sh` to the same folder on each machine.

**VMID 200:**

```bash
sudo bash /home/****/setup-app-check-v1-20261102.sh caddy
```

**VMID 201 (root shell):**

```bash
bash /home/****/setup-app-check-v1-20261102.sh docker
```

Expected: `DONE: <hostname> checks <mode> updates weekly; nothing is ever pulled or installed automatically.`

## Part E: November 8 Gap Fixes

**Each Debian and Ubuntu guest in scope, including CT 241 and VMID 204 (root shell):**

```bash
bash set-auto-updates-v1-20261108.sh
```

It installs and enables `unattended-upgrades` where it is missing, adds the distribution's regular updates pocket, and on RipEncode-01 adds the needrestart exclusion. It tests with an `unattended-upgrade` dry run, which must list the updates pocket as allowed, and undoes every change if a check fails. Wazuh holds are not touched. Expected:

```
DONE: automatic updates now include <codename>-updates and <codename>-security
```

## Issues

### Rule numbers already in use

**Symptom:** the first rules script used 100500 to 100505.
**Cause:** that range holds the Linux host behavior rules.
**Fix:** version 2 of the script uses 100760 to 100765.

### Updates narrower than intended

**Symptom:** bug-fix updates were not installed, CT 241 had no automatic updates, and an update could restart the encode service mid-job.
**Cause:** the first setup followed the security pocket only, CT 241 was built after it, and needrestart's default restarts services.
**Fix:** Part E.

## Open Items

- Read each guest's last patch report in Wazuh to confirm the nightly runs on every guest
- Record the first host-ready and app-ready pushes
- Log this work in GLPI if it has not been logged

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

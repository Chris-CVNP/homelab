# Income and Estimated Tax Tracker Runbook

**Systems:** Proxmox VMID 205, the accounting VM (10.10.50.205), Dell PowerEdge R730 (Proxmox host, 10.10.50.11), Proxmox VMID 202 (Wazuh manager, 10.10.50.202), Desktop STEELBYTE (10.10.65.11)
**Plan items:** accounting VM, Firefly III with HTTPS, tax set-aside checker, Wazuh rules 100740 to 100746
**Completed:** November 21, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version]. The VM's name is masked as ****-Accounting, and every personal amount is masked.

## Purpose

This runbook documents the income and estimated tax tracker, written so another technician could repeat it:

- Part A: build VMID 205
- Part B: base setup
- Part C: Firefly III behind Caddy
- Part D: Wazuh rules
- Part E: the set-aside checker
- Part F: end-to-end test

## Final State

VMID 205, `****-Accounting`, on the R730:

- Debian from the cloud image, static 10.10.50.205, time zone America/Chicago
- Admin account with passwordless sudo, SSH key-only from the desktop and laptop keys
- QEMU guest agent, auditd, net-tools, security-only automatic updates
- Wazuh agent 008 at the manager's release, held, monitoring SSH keys, sudoers, cron, systemd, and the audit log
- Firefly III in `/opt/firefly-iii`: the core, MariaDB, and cron containers, plus Caddy serving HTTPS at https://10.10.50.205 from its local certificate authority
- `/etc/firefly-tax/tax-rates.conf` and `/etc/firefly-tax/personal.conf`, root-only
- `/usr/local/sbin/firefly-tax-setaside.py`, its `bash` wrapper, and `firefly-tax-personal.sh`
- `firefly-tax-setaside.timer`, every five minutes, writing the event file the agent reads
- Proxmox snapshots base-setup and firefly-installed

## Part A: Build VMID 205

**R730:**

```bash
bash /root/rebuild-vm205-firefly-v3.sh
```

It checks the desktop and laptop public keys, makes sure the storage allows snippets, writes a custom cloud-init user-data snippet that gives the admin account passwordless sudo and turns off SSH password login, downloads the Debian cloud image, removes the empty VMID 205 from the earlier build only if its name matches, and creates and boots the VM. Expected: `DONE. VM 205 rebuilt.`

Earlier attempts: version 1 stopped at its SSH key check with nothing created. Version 2 built the VM, but the admin account had no way to use sudo.

## Part B: Base Setup

**VMID 205:**

```bash
sudo bash /home/****/base-setup-vm205-v1.sh
```

It installs the guest agent, auditd, and net-tools, installs the Wazuh agent pinned to the manager's release and holds it, adds the agent monitoring, turns on security-only automatic updates, and adds a key-only SSH drop-in. Expected: `DONE.` Agent 008 showed active on VMID 202.

A Proxmox snapshot named base-setup was taken.

## Part C: Firefly III Behind Caddy

**VMID 205:**

```bash
sudo bash /home/****/install-firefly-vm205-v1.sh
```

It installs Docker, writes Firefly III's official Docker files to `/opt/firefly-iii`, generates the application key, the database password, and the cron token on the VM without printing them, adds the Caddy container for HTTPS on 10.10.50.205, sets the time zone, starts the stack, and copies Caddy's root certificate to `/home/****/firefly-caddy-root.crt`. The root certificate is public and is the only file that leaves the VM. Expected: `DONE.`

The desktop was then set to trust the root certificate, and the browser reached https://10.10.50.205 without a warning from the office network. The method used to import the certificate on the desktop is not in my notes.

Register the owner account in the browser, and take a Proxmox snapshot named firefly-installed. A Firefly III API token for the checker was saved root-only on VMID 205. It is never pasted into chat or printed. How it was created and saved is not in my notes.

## Part D: Wazuh Rules

**VMID 202 (root shell):**

```bash
bash /home/****/add-firefly-tax-rules-vm202-v1.sh
```

It stops if any rule from 100740 to 100749 already exists, backs up `local_rules.xml`, adds 100740 to 100746, checks each with `wazuh-logtest`, restarts the manager, and restores on any failure. Expected: `DONE.`

## Part E: The Set-Aside Checker

**VMID 205:**

```bash
sudo bash /home/****/install-firefly-tax-vm205-v1.sh
```

It writes the rates file and an empty personal values template, both root-only, installs the calculator, its wrapper, and the setter, installs the service and timer without starting them, creates the two estimated tax categories in Firefly III, and points the Wazuh agent at the event file. Expected:

```
DONE. Next: run /usr/local/sbin/firefly-tax-personal.sh to fill in personal.conf and start the timer.
```

Enter the personal values at hidden prompts. The setter writes `personal.conf` and starts the timer:

**VMID 205:**

```bash
sudo /usr/local/sbin/firefly-tax-personal.sh
```

The first run records a baseline, logged only, so existing entries do not push.

## Part F: End-to-End Test

Create a temporary account and a $1,000 Business Income deposit, then run the check. Expected: exactly one push, with a set-aside that matches the amount worked out by hand beforehand:

**VMID 205:**

```bash
sudo bash /home/****/firefly-tax-test-vm205-v1.sh create
```

Stop Firefly III, run the check twice, start it, and run once more. Expected: one failure push, then a logged "working again" with no push:

**VMID 205:**

```bash
sudo bash /home/****/firefly-tax-test-vm205-v1.sh failtest
```

Delete the test deposit and the test account:

**VMID 205:**

```bash
sudo bash /home/****/firefly-tax-test-vm205-v1.sh cleanup
```

Observed: the test income's set-aside matched the hand calculation, one failure event was logged and then the recovery, and the test deposit and account were deleted. Pushes on VMID 202 had been paused earlier that day and were turned back on before the test.

## Issues

### First build stopped at the key check

**Symptom:** version 1 stopped at its SSH key check before creating anything.
**Cause:** not recorded in my notes. The script is built to refuse to create a VM it could not log in to.
**Fix:** version 2 got past the check.

### No sudo on the built VM

**Symptom:** the admin account could log in by key but sudo asked for a password it did not have.
**Cause:** the cloud image's default sudo rule for the cloud-init user.
**Fix:** Part A, a custom user-data snippet with passwordless sudo, keeping SSH key-only.

## Open Items

- Confirm the test pushes arrived on the phone, and take the R730 snapshot named tax-tracker-tested
- Replace `tax-rates.conf` for each new tax year
- Trust the Caddy root certificate on the laptop and phone if needed
- Log this work in GLPI if it has not been logged

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

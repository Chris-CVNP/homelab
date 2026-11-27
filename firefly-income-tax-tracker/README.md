# Income and Estimated Tax Tracker

**Reference:** Self-assigned project, a self-hosted tracker for self-employment income and the estimated tax to set aside. GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, Firefly III on its own VM on the R730 with HTTPS, a set-aside checker that turns each income entry into a federal and state estimated tax push, and the usual Wazuh monitoring and alerting
**Systems:** Proxmox VMID 205, the accounting VM on the R730 (10.10.50.205), Dell PowerEdge R730 (Proxmox host), Proxmox VMID 202 (Wazuh manager, 10.10.50.202), Desktop STEELBYTE
**Completed:** November 21, 2026, follow-ups open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. The VM's name is masked because it names a business, and no personal financial values appear in this document or its scripts.

## Objectives

- Track self-employment income and expenses in a free, self-hosted program with a web interface
- Be told, every time income is entered, how much to set aside for federal and state estimated tax
- Be reminded before each estimated payment due date of what is still owed
- Keep it on its own VM, reachable over HTTPS from my own devices only, with no service exposed to the internet
- Alert when the checker stops working, through the same Wazuh and push chain as everything else
- Keep personal tax values off the screen, out of logs, and out of the repository

## Tools Used

- The Debian cloud image and cloud-init, with a custom user-data file, to build the VM without an installer
- Firefly III from its official Docker files, with its database and cron containers
- A Caddy container serving HTTPS from Caddy's own local certificate authority, with the root certificate trusted on the desktop
- A Python set-aside calculator with a `bash` wrapper to my script standard, run every five minutes by a systemd timer, reading Firefly III through its API
- A rates file for the tax year and a personal values file, both root-only
- Wazuh rules 100740 to 100746 on VMID 202
- Proxmox snapshots at each stage

## Configuration

### Project Information

- **Type:** Self-assigned project
- **VM:** VMID 205 on the R730, Debian, built from the cloud image, key-only SSH from the desktop and laptop, passwordless sudo for the admin account, Wazuh agent, security-only automatic updates
- **Income entry:** by hand for now. Automation only if a free option exists
- **Related:** ../vaultwarden-password-manager, built the same evening with the same method

### How the set-aside works

The rates file holds the tax year's federal and state brackets, the self-employment tax figures, the standard deductions, and the four estimated payment due dates. Each figure in it names its source, the IRS, the Social Security Administration, and the state Department of Revenue first, checked against other published references. The personal values file holds the filing status, wage income and withholding from other work, and the prior year's tax for the safe-harbor amounts. It is filled in at a hidden prompt by a setter script and is never printed.

Every five minutes the checker reads the year's Business Income and Business Expense entries from Firefly III. For each new income entry, it works out the estimated federal tax, including self-employment tax, and the state tax for the year with and without that entry, and pushes the difference as the amount to set aside, with the year's totals and the next due date. Before each due date it pushes what is still owed and the safe-harbor installment. Two estimated tax categories, one federal and one state, hold payments once they are made.

This is an estimate to plan with, not a tax return. Credits, itemized deductions, the qualified business income deduction, and the additional Medicare tax are left out. Leaving out the qualified business income deduction makes the estimate run slightly high, which is the safe direction.

### Rules

| Rule | Level | Meaning |
|---|---|---|
| 100740 | 0 | Base for every set-aside event |
| 100741 | 10 | New income: amount to set aside, year totals, next due date |
| 100742 | 10 | Due-date reminder: still to pay and the safe-harbor installment |
| 100743 | 10 | The check failed |
| 100744 | 3 | The check is working again |
| 100745 | 10 | Notices such as the year-end rates warning |
| 100746 | 3 | Baseline and other logged-only events |

Rules 100740 to 100749 are reserved for this project. A failure pushes once and then waits, and the recovery is logged without a push.

### Summary

The full procedure, with every command, is in the runbook.

The first build stopped at its SSH key check with nothing created. The second build made the VM, but the cloud image's default left the admin account needing a sudo password it did not have. I chose passwordless sudo with SSH kept key-only, and `rebuild-vm205-firefly-v3.sh` rebuilt VMID 205 with a custom cloud-init user-data file. `base-setup-vm205-v1.sh` added the guest agent, audit tools, the Wazuh agent at the manager's release and held, agent monitoring for SSH keys, sudoers, cron, systemd, and the audit log, security-only automatic updates, and a key-only SSH drop-in. Agent 008 connected, and a snapshot named base-setup was taken.

`install-firefly-vm205-v1.sh` installed Firefly III behind Caddy, generated the application key, database password, and cron token on the VM without printing them, set the time zone, and exported Caddy's root certificate. The desktop trusted the root certificate and reached the web interface, the owner account was registered, and a snapshot named firefly-installed was taken. An API token was saved root-only on the VM.

`add-firefly-tax-rules-vm202-v1.sh` added the rules, and `install-firefly-tax-vm205-v1.sh` installed the rates file, the personal values template, the checker and its timer, and the two estimated tax categories, and pointed the agent at the event file. The personal values were entered with the setter script. `firefly-tax-test-vm205-v1.sh` then ran the end-to-end test: a $1,000 test income entry produced a set-aside that matched a hand calculation, a stopped Firefly III produced one failure event and then a logged recovery, and the test entry and test account were deleted.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in firefly-income-tax-tracker-runbook.md. The parts were:

1. Build VMID 205 from the cloud image, then rebuild it with passwordless sudo
2. Base setup and Wazuh agent, then a snapshot
3. Install Firefly III behind Caddy with HTTPS, trust the root certificate, register the owner, then a snapshot
4. Add the Wazuh rules
5. Install the set-aside checker and enter the personal values
6. Run the end-to-end test and clean up

Two things are worth calling out.

No secret or personal value was shown. The application key, the database password, the cron token, the API token, and the personal tax values were generated or typed on the VM and stored root-only, and no command printed them.

The checker was tested against a calculation done by hand. A tax tool that cannot be checked is worse than none, so the test income amount was worked out by hand first and the checker's push had to match it.

## Troubleshooting Notes

Two issues are in the runbook with symptom, cause, and fix.

The first build stopped at the SSH key check, before anything was created. The script refused to build a VM it could not log in to.

The second build left the admin account unable to use sudo. The cloud image's default gives the cloud-init user sudo with a password, and the account had no password. Rather than set a password, the VM was rebuilt with a custom user-data file that grants passwordless sudo, keeping SSH key-only.

## Current Status

Firefly III runs on VMID 205 over HTTPS, trusted on the desktop. Each income entry produces a set-aside push, due dates produce reminders, and a broken check pushes once. The end-to-end test passed and its test data was removed.

Open items:

- The test's pushes arriving on the phone and the R730 snapshot named tax-tracker-tested are not confirmed in my notes
- The rates file must be replaced for each new tax year. The year-end warning push is the reminder
- Trust the Caddy root certificate on the laptop and phone if they will use Firefly III
- Look for a free way to import bank transactions once a business account exists
- This work is not yet confirmed as logged in GLPI

## Portfolio Card

Built a self-hosted income and estimated tax tracker: Firefly III in Docker on a cloud-init VM behind Caddy with its own local certificate authority, and a set-aside checker that reads income through the Firefly III API every five minutes and pushes the federal and state estimated tax to set aside for each entry, with due-date reminders and safe-harbor amounts. Every secret and personal value stays root-only and is never printed, alerts go through Wazuh, and the calculation was proven against a hand-worked example before use.

## AI Use Statement

AI assisted in this job. The work, the decisions, and the testing on my systems are mine. This section records where AI assisted, including where it was wrong.

Where it helped: I planned the build and wrote the scripts to my script standard. AI assisted in drafting the scripts, in gathering the tax agencies' published figures for the rates file with each source named, and in drafting the calculator and its end-to-end test.

The decisions are mine. Firefly III. A VM of its own on the R730. Manual entry for now. HTTPS with a local certificate authority instead of plain HTTP. Passwordless sudo with key-only SSH.

Where it was wrong:

The second build, drafted with AI assistance, did not account for the cloud image's sudo default, so the VM could be logged in to but not administered, and had to be rebuilt.

AI cannot give tax advice, and the checker is an estimate. The rates file has to be checked against the agencies' figures every year.

Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- firefly-income-tax-tracker-runbook.md, the full procedure with every command and what was observed
- scripts/rebuild-vm205-firefly-v3.sh, builds VMID 205 on the R730 with passwordless sudo and key-only SSH
- scripts/base-setup-vm205-v1.sh, base setup and the Wazuh agent
- scripts/install-firefly-vm205-v1.sh, Firefly III behind Caddy with HTTPS
- scripts/add-firefly-tax-rules-vm202-v1.sh, rules 100740 to 100746 on VMID 202
- scripts/install-firefly-tax-vm205-v1.sh, the rates file, the checker, its timer, and the categories
- scripts/firefly-tax-test-vm205-v1.sh, the end-to-end test and cleanup
- Not included: versions 1 and 2 of the build script
- screenshots/, reserved for redacted captures to be added, with every amount masked: the Firefly III dashboard, the test set-aside push, and the checker's timer

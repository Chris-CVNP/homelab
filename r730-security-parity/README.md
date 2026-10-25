# R730 Security Parity and Power Recovery

**Reference:** Follow-up to a power surge, and the R730's security monitoring. GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, power recovery settings on both Proxmox hosts, a Wazuh stack upgrade, and bringing the R730 to the same security monitoring as the R320
**Systems:** Dell PowerEdge R320 (Proxmox host), Dell PowerEdge R730 (Proxmox host), Proxmox VMID 202 (Wazuh manager)
**Completed:** October 15, 2026, with follow-ups open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Find out why the R320 did not power itself back on after a power surge, and fix it on both hosts
- Bring the R730 to the same security monitoring as the R320, reusing the R320's working files instead of rebuilding them
- Keep the Wazuh manager on the same release as, or newer than, every agent
- Make the Wazuh indexer recover by itself when it times out at boot
- Copy secrets between the hosts without ever printing them

## Tools Used

- `ipmitool`, to read and set each host's power restore policy and read the hardware event log
- Proxmox `pvesh`, to set the R730's DNS and to read back and test its notification targets
- `apt-mark hold`, to keep the Wazuh packages at a chosen release
- A systemd drop-in with `Restart=on-failure`, for the indexer
- `tar` and `scp -3`, to move the R320's files to the R730 through the desktop
- `bash` scripts with pre-checks, backups, a test of each part, and a restore on failure
- Stand-in commands on a test system, to run each script start to finish before it touched a live host

## Configuration

### Project Information

- **Type:** Self-assigned infrastructure work, prompted by a power surge
- **R320:** Proxmox host, 10.10.50.10
- **R730:** Proxmox host, 10.10.50.11, newer in the lab and holding the backup copies
- **Wazuh manager:** VMID 202, 10.10.50.202, on the R320
- **New Wazuh agent:** the R730
- **Related:** the R730 was brought up in ../phase-7-dmz-and-r730-bring-up and its links bonded in ../r730-fiber-lacp-bond

### What the power surge showed

After a power surge the R320 stayed off until I pressed its power button. Its power restore policy was set to restore the previous state, and the hardware event log had no record of the outage, so the server had no reason to come back on. The policy was changed to always power on. The R730 was checked the same way and was already set to always power on.

Guest start-up after the host boots was checked as well. The R320 waits 120 seconds after booting before it starts the guests that are set to start at boot, so the hypervisor is settled first. That delay worked as designed. On the R730 the management jump host is set not to start at boot.

### What the R730 was missing

The R730 already had fail2ban on the Proxmox web interface and SSH, the Proxmox firewall, and key-only SSH. It did not have a Wazuh agent, the audit rules, the iDRAC event log check, the ZFS health check, or the Proxmox push notification setup that the R320 has. It also has no intrusion prevention agent, and does not need one: that runs on the internet-facing media server, and the R730 is not reachable from the internet.

### Why the manager was upgraded first

Before installing the R730's agent, the versions were compared. The R320's agent was one patch release newer than the manager, because a routine full upgrade on the R320 had upgraded it while it was not held. Wazuh requires the manager to be the same release as the agents or newer. The two choices were to accept the mismatch and install every new agent at the manager's release, or to upgrade the manager stack on VMID 202. I chose the upgrade, done as its own step with a snapshot first. The manager stack packages and the R320 and R730 agents are now held, so the next upgrade is a decision rather than a side effect.

### Summary

The full procedure, with every command, is in the runbook.

The power restore policy was set to always on for the R320 and confirmed on the R730.

VMID 202's indexer had timed out at boot after the outage, the same failure as an earlier outage, even with its longer start limit. It was started by hand and came up in about 20 seconds. A snapshot of VMID 202 was taken on the R320, and `wazuh-stack-upgrade.sh` upgraded the indexer, manager, Filebeat, and dashboard in the order Wazuh's upgrade guide gives, kept every configuration file, checked the cluster health and the custom index template, held the packages again, and disabled the Wazuh package source. The cluster was green and all agents were active afterward.

A systemd drop-in was then added so the indexer retries 30 seconds after a failed or timed-out start, instead of staying down until someone notices.

The R320's working files were bundled on the R320, with permissions limited to root, and copied straight to the R730 through the desktop. The bundle held the iDRAC check, the ZFS check and its timer, the audit rules, and the Proxmox notification configuration, including its secret file. The copy command deleted the R320's copy of the bundle.

`r730-security-parity.sh` stops before changing anything if the manager cannot be reached, the bundle is incomplete, or an agent is already installed. It installs auditd and net-tools, installs the Wazuh agent the same way the R320's was installed, at the same release and held, and adds the R320's agent monitoring blocks with the R730's node name, minus the honeypot log, which only exists on the R320. It installs the iDRAC check, the ZFS check, and the audit rules unchanged. The ZFS check already loops over every pool, so it covers the R730's pool without edits. It restores the agent's original configuration if the agent does not connect. It copies the notification setup without printing it, reads the push endpoint back, and sends a test push. It deletes the copied files at the end.

Its first run stopped at the package install. DNS on the R730 still pointed at a resolver from the network it had been set up on before the lab, and its Proxmox package source named the previous Debian release. Both were fixed, and the second run completed with every part reporting OK.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in r730-security-parity-runbook.md. The parts were:

1. Read the power restore policy and the hardware event log on the R320, then set the policy to always on
2. Check the R730's policy and its guests' start-up settings
3. List what the R320 has that the R730 does not
4. Compare the Wazuh manager and agent releases, and decide to upgrade the manager
5. Start the indexer that had failed at boot, snapshot VMID 202, and upgrade the Wazuh stack
6. Add the indexer's restart-on-failure drop-in
7. Bundle the R320's files and copy them to the R730
8. Run the parity script, fix the R730's DNS and package source when it stopped, and run it again

Two things are worth calling out.

Nothing was rebuilt from memory. The R730 got the R320's actual files, read from the R320 first, so the R730 runs the same checks that have already been proven, not a new version of them.

The push notification secret was copied as a file and never shown on screen. The script was also built to copy an agent enrollment password the same way, but the R320 has none, and the R730's agent registered without one, as the R320's did. Every command that read a configuration file on screen masked anything that looked like a key or a password.

## Troubleshooting Notes

Four issues came up. All are written out in the runbook with symptom, cause, and fix. Two are worth reading here.

The first upgrade attempt stopped at its own pre-check: the indexer's cluster health was red. The script refused to go on and changed nothing, which is what it was built to do. The indexer had only just been started and was still recovering. Once the indexer had finished recovering, the upgrade ran to completion. Before that, there was a round of guessing at the cause when the indexer's own log and Wazuh's documentation had the answer, and I had to insist it be researched once instead.

The parity script's first run said only that the package install failed. The script had hidden apt's error output, so the first fix was a read-only command to show it. It showed two separate problems on the R730, a resolver that no longer existed and a Proxmox package source for the wrong Debian release. A script that hides an error message turns a two-minute fix into a diagnosis.

## Current Status

Both hosts power on by themselves when power returns. The Wazuh stack is upgraded and held, and the indexer retries on its own after a failed start. The R730 has a connected Wazuh agent at the manager's release and held, audit rules, the iDRAC and ZFS checks, and push notifications. Its ZFS pool reported healthy, last scrubbed four days earlier.

Open items:

- Seventeen Wazuh rule descriptions on VMID 202 name the R320. The R730's iDRAC and ZFS alerts fire under the same rules, so they name the wrong server until the descriptions are made server-neutral. Rules that are truly about the R320, such as its switch cabling, keep its name
- The indexer's memory is set well below Wazuh's guidance of half the system's memory. Raising it needs an indexer restart and is its own change
- The R730 needs a normal Proxmox update, since it ran for a time without a working package source
- The R320's always-on setting has not yet been proven with a power cord test
- The VMID 202 snapshot taken before the upgrade is still kept, to be deleted once the upgrade has proven stable
- The test push from the R730, and the R730 in the manager's agent list, are recorded as checked by the script but not yet confirmed from the phone and the manager
- If anything on VMID 202 needs to reach the R730 itself, such as a vulnerability scan, the R730's firewall will need an allow rule. The agent connection is outbound and is not affected
- This work is not yet logged in GLPI

## Portfolio Card

Traced a server that stayed off after a power surge to its power restore policy, corrected it, and audited the second host the same way. Brought a second Proxmox hypervisor to the same security monitoring as the first by copying the first host's proven files instead of rebuilding them: Wazuh agent and monitoring blocks, audit rules, iDRAC event log and ZFS health checks, and push notifications, with secrets moved as files and never printed. Found an agent newer than its manager before it caused a problem, and upgraded the Wazuh indexer, manager, Filebeat, and dashboard following the vendor's sequence, with a snapshot, kept configuration, health checks, and every package held afterward. Added an automatic retry for the indexer's start-up timeout at boot. Fixed a stale resolver and a wrong-release package source found when the install stopped. Every script stops before changing anything if a pre-check fails, and restores what it changed if a later step fails.

## AI Use Statement

AI was used through this whole job, and this section records what it did, including what it got wrong.

Where it helped: it found that the power restore policy explained the R320 staying off, and separated that from the guest start-up delay, which I had at first taken to be the problem. It noticed the agent was newer than the manager before the R730's agent was installed and laid out the two choices. It wrote the upgrade script from the vendor's own documentation, and the parity script from the R320's real files, and ran both against stand-in commands before I ran them.

The decisions are mine. Upgrading the manager instead of living with the mismatch. Holding every Wazuh package. No intrusion prevention agent on the R730, because it is not internet-facing. Keeping the R320's name in rules that are really about the R320 and making the rest neutral.

Where it was wrong:

When the first upgrade attempt stopped on a red cluster, it started guessing at causes and fixes instead of reading the indexer's log and the documentation once. I had to tell it to stop and research. After that, the upgrade went through.

The parity script hid apt's error messages, so its first failure said nothing about why. That was its mistake, not the R730's, and it cost a round trip to diagnose.

It did not check the R730's DNS or package source before writing a script that depends on both. A read-only check of the host's basics should come before any install on a machine that has not been used much.

The pattern is the same as in the other projects in this repository. It is strong when it works from the real files and the vendor's documentation, and weak when it skips that. Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- r730-security-parity-runbook.md, the full procedure with every command and what was observed
- scripts/wazuh-stack-upgrade.sh, upgrades the all-in-one Wazuh stack on VMID 202 in the vendor's order, with backups, health checks, and the packages held again at the end. Published under a neutral name because the original file name contains the release number, and the release numbers inside it are masked
- scripts/r730-security-parity.sh, brings the R730 to the R320's security monitoring from a bundle of the R320's files
- Not included: the script that read and set the power restore policy, which is not in this folder
- screenshots/, reserved for redacted captures to be added: the power restore policy before and after, the upgrade result, the parity script result, and the R730 agent active in the Wazuh dashboard

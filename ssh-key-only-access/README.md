# SSH Key-Only Access Across the Homelab

**Reference:** GLPI Change, number to be added when logged
**Scope:** Steelbyte homelab, administrative access from the two admin workstations
**Systems:** Proxmox host, four Linux virtual machines, the pfSense firewall, the core switch
**Completed:** October 8, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Software version numbers, key fingerprints, and the specific algorithms the switch requires are left out on purpose.

## Objectives

- Prove that SSH key login works from the desktop and from the laptop to every device that offers SSH
- Fix every device where it did not, and prove each fix with a login that cannot fall back to a password
- Confirm both workstations met the same machines, by comparing the host fingerprints each one stored
- Turn off SSH password login on the hosts that still accepted it, only after both workstations were proven
- Make the password change safe to get wrong, with an automatic undo if key login could not be confirmed

## Tools Used

- `ssh` with BatchMode and a publickey-only preference (a login test that fails instead of prompting)
- `ssh` with public key authentication switched off (shows which login methods a host still offers)
- `ssh-keygen` (new key pairs, fingerprints of stored host keys, the key hash for the switch)
- `ssh-add` and the Windows ssh-agent service (holding unlocked keys so tests run without prompts)
- `scp` and `sha256sum` (moving the script and verifying it before running)
- `sshd -t` and `sshd -T` (configuration test and the effective settings sshd is really using)
- `systemd-run` (a one-shot timer for the automatic undo)
- `ip ssh pubkey-chain` on the switch (authorizing a key by its hash)
- `tasklist`, `Get-ChildItem`, `Select-String` (workstation inventory)

## Configuration

### Project Information

- **Type:** Self-assigned hardening work, part of the project-wide move to key-based administration
- **Workstations:** Windows desktop and Windows laptop, each with its own key pairs and ssh-agent
- **Hosts in scope:** Proxmox host (root), VM 200, VM 201, VM 202, VM 102, the pfSense firewall, the core switch
- **Out of scope:** the Windows lab VM, which is reached by Remote Desktop, and the honeypot container, where a login attempt would trip its own alerts
- **Not covered yet:** the phone, and password login on the switch
- **Related:** ../network-topology.md for the network these hosts sit on

### Scenario Summary

Key login had been set up host by host over several months, and nobody had ever checked the whole set at once. The starting point was an audit, not a change. One read-only block on each workstation listed its keys, showed what the ssh-agent held, and tried a key-only login to every host. The login test uses BatchMode, so it fails cleanly instead of stopping to ask for a passphrase or password. That matters because a pasted block that stops at a prompt swallows the lines after it.

The desktop reached four of seven hosts. The laptop reached two of seven.

| Host | Desktop at start | Laptop at start |
|---|---|---|
| Proxmox host | Key not authorized | Key not authorized |
| VM 200 | Working | Working |
| VM 201 | Key not authorized | Never connected, key not authorized |
| VM 202 | Working | Never connected, key not authorized |
| VM 102 | Working | Working |
| pfSense | Working | Key never offered |
| Switch | No key login configured | Never connected, no key |

Three different faults were hiding behind those results, and telling them apart was most of the work.

A missing key shows as Permission denied. An unknown host shows as Host key verification failed, which is a different problem: the workstation has never met the machine and, in the no-prompt mode, refuses to trust it. The third fault looked like a missing key and was not one. The laptop had a dedicated key for the firewall and a correct SSH config entry pointing at it, but the config file had been saved with a .txt extension, so SSH had never read it and never offered the key.

The switch needed its own approach. It accepts only one older key type for user logins, so each workstation got a separate key of that type used for the switch alone, and the workstation's entry for the switch was told to allow it. The key is authorized on the switch by its hash, which is a single short line and avoids pasting a long key across several lines.

Where the laptop met a host for the first time, it accepted that host's identity on first contact. To confirm it had met the real machines, the fingerprints it stored were compared against the desktop's, which already trusted those hosts. They matched for both VMs and the switch.

Only after both workstations reached all seven hosts was password login turned off, on the three hosts that still offered it. That change was done by one script with four guards: it refuses to run unless key login is enabled and the login account has an authorized key, it tests the configuration before reloading, a reload does not disconnect existing sessions, and it arms a three minute timer that undoes the change unless a brand new key login checks in. The check-in and the proof that key login works are the same act, so the change cannot be kept by a machine that nobody can get into.

## Steps Taken

The full procedure with every command is in ssh-key-only-runbook.md. The phases were:

1. Audit the desktop: keys, agent, and a key-only login test to all seven hosts
2. Authorize the desktop key on the Proxmox host and VM 201, and retest
3. Create a switch key on the desktop, authorize it on the switch by hash, test, and save
4. Audit the laptop the same way
5. Authorize the laptop key on the Proxmox host, VM 201, and VM 202, and retest
6. Compare the host fingerprints stored on the laptop against the desktop's
7. Put the laptop's SSH config under the file name SSH reads, and load the firewall key into the agent
8. Create a switch key on the laptop, add it next to the desktop's, and confirm both still log in
9. Turn off password login on VM 202, VM 201, and the Proxmox host with the guarded script
10. Final test of six hosts: key login works, and with the key withheld no password method is offered

## Troubleshooting Notes

### Issue 1: A key that was authorized and never offered

The laptop was refused by the firewall with Permission denied, even though the firewall held a key for it.

Root Cause: The laptop's SSH config was saved as config.txt. SSH only reads a file named config, so the entry naming the firewall key was ignored and SSH offered the laptop's main key instead.

Resolution: Copied the file to the correct name and loaded the firewall key into the agent.

Result: Key login to the firewall worked from the laptop. Two leftover text copies were removed afterward.

### Issue 2: The key file on VM 201 was created empty

After the command to add the desktop key ran, VM 201 still refused it.

Root Cause: A read-only check showed the authorized keys file existed with correct permissions and a size of zero. The key text never reached it. Why that run arrived empty was not determined.

Resolution: Reran the append from the desktop, where the key file is, and tested in the same line.

Result: The command reported the key installed and the key-only login succeeded.

### Issue 3: Commands landing in the wrong window

Switch commands were pasted into PowerShell, and a PowerShell command was pasted at the switch prompt. Later a Linux command was pasted into PowerShell, and a desktop check was run twice on the laptop.

Root Cause: The procedure had steps for two or three windows at once, labeled by machine name. With several terminals open, the name alone was not enough to tell them apart.

Resolution: Rewrote the steps so each one names the exact prompt it belongs at, and where possible ran everything from a single workstation prompt by sending the command over SSH.

Result: The remaining steps ran where they were meant to. The misplaced commands were rejected as invalid by the shell that received them, apart from one that ran on a VM against itself and still applied the change it was meant to.

### Issue 4: The password change did not apply on VM 201

The run that covered three hosts turned password login off on two of them. VM 201 still offered it.

Root Cause: The account used on VM 201 has no sudo, so the script runs through su and needs the root password. That prompt was not passed, so the script never started. There was no log file and no settings file on the machine, which is what showed it had never run.

Resolution: Ran the script again on VM 201 alone. The first retry was rejected with an authentication failure. The second went through.

Result: The script applied the change, and a key login from the laptop checked in inside the three minute window.

### Issue 5: Proving the timer kept the change

Two checks that showed password login off on VM 201 were sent in the same minute the timer was due, so neither proved the change had survived it.

Root Cause: The checks relied on timing, and the timestamps available were only to the minute.

Resolution: Asked the machine directly: the current time, whether the settings file was still present, and whether the timer still existed.

Result: The time was past the deadline, the file was in place, and no timer was listed. The change was kept.

## Current Status

From the laptop, all six Linux and firewall hosts accept key login, and with the key withheld each one answers Permission denied listing publickey as the only method. The desktop reaches the same hosts by key, and both workstations log in to the switch by key.

| Host | Desktop key | Laptop key | Password login |
|---|---|---|---|
| Proxmox host | Working | Working | Off |
| VM 200 | Working | Working | Off |
| VM 201 | Working | Working | Off |
| VM 202 | Working | Working | Off |
| VM 102 | Working | Working | Off |
| pfSense | Working | Working | Off |
| Switch | Working | Working | Still on |

Not proven:

- The output of the three-host run on the desktop was not captured. That VM 202 and the Proxmox host kept the change is shown by later tests from the laptop, made after their three minute windows had passed.
- The switch was never shown listing two key entries. That both keys are authorized is shown by the desktop logging in after the laptop's key was added.

Open items:

- The switch still accepts a password. Restricting it to keys is planned as its own change with a timed reload as the safety net, because a mistake there means the console cable.
- The phone has not been checked for the hosts its VPN profile reaches.
- There are no screenshots for this work. The evidence is the command output quoted in the runbook.
- This work still needs to be logged as a GLPI Change.

## Portfolio Card

Audited SSH access from two admin workstations to seven devices, found that only four and two of the seven accepted key login, and brought both to seven of seven. Separated three faults that present alike: unauthorized keys, hosts the workstation had never trusted, and an authorized key that was never offered because the client config file carried the wrong extension. Configured public key login on a switch that accepts only a legacy key type by authorizing each workstation's key by its hash, and verified the two keys coexist. Confirmed first-contact host trust by comparing stored fingerprints between workstations. Then disabled password authentication on the remaining hosts with a script that validates the configuration, leaves open sessions untouched, and reverts itself within three minutes unless a new key login checks in, and verified the result by showing each host offering public key as its only login method.

## AI Use Statement

AI was used throughout this work, and this section records what it actually did instead of a general acknowledgment.

Where it helped: structuring the audit so it could not hang on a prompt, reading the documentation for the switch's key commands and for the client option the switch's older key type needs, and writing the password script with the automatic undo.

What was mine: the decision to verify everything before changing anything, the order of desktop first and laptop second, the decision to turn password login off once both were proven, and running every command on my own systems.

Where it was wrong, because that is the more useful half of this:

It gave multi-window procedures that I ran in the wrong window more than once. Its labels named the machine and not the prompt, and with several terminals open that was not enough. It only fixed this after the third misplaced command.

It told me to run a Linux command on a VM when I was sitting at the laptop prompt with no session open to that VM. It assumed a window I did not have open.

It asked me twice for a timing-based check that could not prove what it wanted, before asking the machine directly.

Its three-host command had a step that needed a root password in the middle, and when that step failed on one machine the run looked finished. I found out from a later test, not from the command.

Across this and the other projects in this repository the pattern holds: AI is useful for structure and for reading documentation quickly, and every command it gives is checked against the real state of the system before and after it runs.

## Files In This Folder

- README.md, this document
- ssh-key-only-runbook.md, the full procedure with every command, the expected output, and what was observed
- scripts/set-ssh-key-only.sh, turns off SSH password login on one Linux host, with the automatic undo
- scripts/run-ssh-key-only.ps1, copies and runs that script on each host and tests the result
- scripts/audit-ssh-keys.ps1, the read-only workstation audit, consolidated from the blocks that were run
- ../network-topology.md, the VLAN layout and VM inventory these hosts sit inside

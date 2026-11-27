# Proxmox Host and Guest Firewalls

**Reference:** Item from the October 30, 2026 homelab review (per-guest firewalls). GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, the Proxmox firewall turned on for the R320 host with rules matching the R730, then an observation stage on the guests of both hosts before any guest traffic is blocked
**Systems:** Dell PowerEdge R320 (Proxmox host, 10.10.50.10), Dell PowerEdge R730 (Proxmox host, 10.10.50.11), Proxmox VMIDs 200, 201, 202 on the R320, and 203, 204 on the R730
**Completed:** November 8, 2026 for the host firewall and the observation stage, enforcement on the guests open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Turn on the Proxmox firewall on the R320, which the R730 already had, with the same host rules
- Allow management of the R320 only from the office network and from the laptop and phone over WireGuard
- Keep the rip pipeline's library uploads from VMID 204 working
- Never lock myself out of the host while the rules are being applied
- Learn what each guest actually receives before writing rules that block anything on it

## Tools Used

- The Proxmox VE firewall, with cluster, host, and per-guest rule files under `/etc/pve/firewall` and `/etc/pve/nodes`
- `iptables-save`, to confirm the rules were loaded as written
- A systemd timer that reverts the change after five minutes unless a new SSH login from the desktop confirms it
- The Proxmox firewall log, `/var/log/pve-firewall.log`, for the observation stage
- `bash` scripts with pre-checks, a revert path, and a test of each part

## Configuration

### Project Information

- **Type:** Self-assigned security work from a full homelab review
- **Approach:** host first, then guests in two stages: observe with nothing blocked, then enforce from what was observed
- **Related:** ../r730-security-parity, which lists the R730's host firewall as already in place, and ../blu-ray-rip-pipeline for VMID 204's library uploads

### Host rules on the R320

Inbound to the R320 host:

| Source | Allowed |
|---|---|
| Office network 10.10.65.0/24 | SSH and the Proxmox web interface |
| Laptop over WireGuard 10.10.55.2 | SSH and the Proxmox web interface |
| Phone over WireGuard 10.10.55.4 | SSH and the Proxmox web interface |
| VMID 204, 10.10.50.204 | SSH, for the library uploads |
| Any | Ping |
| Anything else | Dropped and logged |

Turning on the firewall at the cluster level does not filter a guest by itself. No guest had a firewall configuration yet, so their traffic was still accepted. A later change added SSH from VMID 206 to the R320 for its weekly backup copy. See ../vaultwarden-password-manager.

### The lockout safety net

Before the rules are applied, a revert timer is started. If nothing confirms the rules within five minutes, the timer removes the two firewall files and the host goes back to how it was. The confirmation is made from a new SSH login from the desktop, which proves a new connection can still get in, not just the session that applied the change. The revert timer is stopped from that new session.

### Observation stage

On each host the firewall was turned on for its guests with an inbound policy of accept, so nothing is blocked, and every new inbound connection is logged. Known high-volume traffic is accepted without a log line, so the log holds the connections worth reading: public web traffic to Caddy on VMID 200, and syslog from pfSense and the switch to VMID 202. The log rate limit was raised from one line a second, so sources are not missed. On the R730 one guest network interface had the firewall flag off. Setting it was applied live: Proxmox moves the interface onto a firewall bridge and the guest's link stays up.

Each observation script tests the guests' main services from the host afterward and restores everything if a check fails. A revert script is left for a manual undo.

### Summary

The full procedure, with every command, is in the runbook.

`enable-r320-firewall-v1-20261108.sh` wrote the cluster and host rule files, checked that seven allow rules were loaded, and waited for the confirming login. A new SSH login from the desktop then ran the command that stops the revert timer, and it answered CONFIRMED, so the rules stayed in place. `observe-r320-guests-v1-20261108.sh` was copied to the R320 to put VMIDs 200, 201, and 202 into observation, and `observe-r730-guests-v1-20261108.sh` was copied to the R730 for VMIDs 204 and 203. A connection test from the desktop to Jellyfin on VMID 200, run after the R320 script was copied over, succeeded. The school VMs were not touched.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in proxmox-host-and-guest-firewalls-runbook.md. The parts were:

1. Turn on the R320 host firewall with the R730's rules, behind a five-minute revert
2. Confirm with a new SSH login from the desktop
3. Turn on observation for the R320's guests
4. Turn on observation for the R730's guests
5. Read the logs and write enforcing rules per guest, still to do

Two things are worth calling out.

A firewall change on a remote host is applied with a way back. The revert timer means a mistake costs five minutes, not a trip to the server's console.

Guests are observed before they are filtered. Rules written from what a guest actually receives are less likely to break a service I forgot about, such as the backup logins, the agent connections, or the rip uploads.

## Troubleshooting Notes

No failure was recorded for these runs. One behavior is worth knowing.

Proxmox filters a guest only when the firewall is on at the cluster level, on the guest itself, and on each of the guest's network interfaces, which have their own enable flag. That is why one R730 guest needed its interface flag set before it could be observed. The observation stage also sets each guest's inbound policy to accept explicitly, so nothing depends on the default policy before the guest's own rules exist.

## Current Status

The R320 host firewall is on, with management limited to the office network and the two WireGuard admin devices, VMID 204's uploads allowed, and every other inbound connection dropped and logged. VMID 206's backup SSH was added to it later. The guests on both hosts were put into observation, logging inbound connections with nothing blocked.

Open items:

- The host firewall confirmation is recorded in a screenshot: the new desktop login that stopped the revert timer answered CONFIRMED. The full output of the two observation scripts was not kept, only the copy commands and the Jellyfin connection test afterward
- Read the observation logs and write enforcing rules per guest, then change each guest's inbound policy to drop, one guest at a time
- Decide whether the observation logging should be turned back down once enforcement is in place
- This work is not yet confirmed as logged in GLPI

## Portfolio Card

Turned on the Proxmox VE firewall on a hypervisor with management limited to one office subnet and two VPN admin devices, behind a five-minute revert timer that only a new SSH session could cancel. Put every guest on two hypervisors into an observation stage that logs each new inbound connection with nothing blocked, so per-guest rules can be written from real traffic instead of guesses.

## AI Use Statement

AI assisted in this job. The work, the decisions, and the testing on my systems are mine. This section records where AI assisted, including where it was wrong.

Where it helped: I matched the R320's rules to the R730's and chose to observe the guests before enforcing. AI assisted in drafting the revert timer and the confirming-login check.

The decisions are mine. Management only from the office network and the two admin devices over WireGuard. Observation before enforcement. The school VMs left alone.

Where it was wrong: the full output of the observation scripts was not kept with the work, so this write-up shows only the confirmation and the connection test from my screenshots. The output of a firewall change should be saved with the change.

Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- proxmox-host-and-guest-firewalls-runbook.md, the full procedure with every command
- scripts/enable-r320-firewall-v1-20261108.sh, the R320 host firewall with the five-minute revert
- scripts/observe-r320-guests-v1-20261108.sh, observation for VMIDs 200, 201, and 202
- scripts/observe-r730-guests-v1-20261108.sh, observation for VMIDs 204 and 203
- screenshots/, reserved for redacted captures:
  - 01-revert-timer-confirmed.png, the desktop login that stopped the revert timer and answered CONFIRMED
  - 02-observe-scripts-copied-and-jellyfin-test.png, the R320 observation script copied over and the connection test to VMID 200 succeeding
  - still to capture: the R320's firewall rules in the Proxmox interface, and a page of the observation log

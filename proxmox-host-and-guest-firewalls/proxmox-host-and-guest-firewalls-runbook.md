# Proxmox Host and Guest Firewalls Runbook

**Systems:** Dell PowerEdge R320 (Proxmox host, 10.10.50.10), Dell PowerEdge R730 (Proxmox host, 10.10.50.11), Proxmox VMIDs 200, 201, 202, 203, 204
**Plan items:** R320 host firewall matching the R730, observation stage for per-guest firewalls
**Completed:** November 8, 2026, enforcement open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version].

## Purpose

This runbook documents the Proxmox firewall work, written so another technician could repeat it:

- Part A: R320 host firewall with a revert timer
- Part B: observation on the R320's guests
- Part C: observation on the R730's guests
- Part D: enforcement, still to do

## Final State

The R320 has:

- `/etc/pve/firewall/cluster.fw` with the firewall enabled and, after Part B, the log rate limit raised to 10 a second with a burst of 50
- `/etc/pve/nodes/STEELBYTE-R320/host.fw` with the host rules in the README, ending in a logged drop
- `/etc/pve/firewall/200.fw`, `201.fw`, and `202.fw` with an inbound policy of accept and logging of new inbound connections
- `/root/r320-observe-revert.sh`, a manual undo for Part B

The R730 has `/etc/pve/firewall/204.fw` and `203.fw` in the same observation mode, the raised log rate limit, firewall enabled on each guest's first network interface, and `/root/r730-observe-revert.sh`.

## Part A: R320 Host Firewall

Keep an SSH session to the R320 open from the desktop, and be ready to open a second one.

**R320:**

```bash
bash /root/enable-r320-firewall-v1-20261108.sh
```

The script, in order:

1. Stops without changing anything if it is not root on STEELBYTE-R320, if either firewall file already exists, or if a revert unit already exists
2. Writes `/root/r320-fw-revert.sh` and arms a systemd timer that runs it in 300 seconds
3. Writes the host rules and enables the cluster firewall
4. Checks with `iptables-save` that the seven allow rules are loaded, and that `pve-firewall status` reports enabled and running, and reverts at once if not
5. Ends with:

```
LOADED: rules are live. Confirm from a NEW desktop SSH login within 300 seconds or they are removed.
```

Within five minutes, confirm from the desktop with a new SSH login that stops the revert timer. Getting in proves a new connection passes the rules, not only the session that applied them.

**Desktop (PowerShell):**

```powershell
ssh root@10.10.50.10 "systemctl stop r320-fw-revert.timer && echo CONFIRMED"
```

Observed on November 8:

```
CONFIRMED
```

If the new login fails, do nothing: the timer removes both firewall files and logs `REVERT: firewall files removed` to `/var/log/enable-r320-firewall.log`.

Read back the rules:

**R320:**

```bash
pve-firewall status; cat /etc/pve/nodes/STEELBYTE-R320/host.fw
```

## Part B: Observation on the R320's Guests

**R320:**

```bash
bash /root/observe-r320-guests-v1-20261108.sh
```

It backs up `cluster.fw`, raises the log rate limit, writes the three guest files with an inbound policy of accept, accepts public web traffic to Caddy on VMID 200 and syslog from pfSense and the switch on VMID 202 without logging, and logs everything else. It then checks that GLPI and Wazuh still answer from the R320 and that the test connections appear in `/var/log/pve-firewall.log`, and restores everything if a check fails. Expected:

```
DONE: observe mode is on for VMs 200, 201 and 202. Nothing is blocked.
```

After the script, check that Jellyfin on VMID 200 still answers from the office network:

**Desktop (PowerShell):**

```powershell
Test-NetConnection 10.10.150.100 -Port ****
```

Observed on November 8, after the script was copied to the R320: `TcpTestSucceeded : True` from source 10.10.65.11. Whether the script had already run at that moment is not shown.

Manual undo:

**R320:**

```bash
bash /root/r320-observe-revert.sh
```

## Part C: Observation on the R730's Guests

**R730:**

```bash
bash /root/observe-r730-guests-v1-20261108.sh
```

It backs up `cluster.fw` and the guests' network settings, raises the log rate limit, writes the two guest files, and sets `firewall=1` on a guest interface that has it off. That is applied live: Proxmox moves the guest's tap interface onto a firewall bridge and the guest's link stays up. It then checks that VMID 204 answers SSH and VMID 203 answers ping from the R730, and that the test connections were logged. Expected:

```
DONE: observe mode is on for VMs 204 and 203. Nothing is blocked.
```

Manual undo:

**R730:**

```bash
bash /root/r730-observe-revert.sh
```

## Part D: Enforcement

Not done yet. The plan, one guest at a time:

1. Read the guest's inbound sources from the firewall log on its host
2. Write accept rules for each source and port that belongs there
3. Change the guest's inbound policy to drop
4. Test every service on the guest, from every client that uses it
5. Keep the previous file to put back if a service breaks

## Issues

No failures were recorded for Parts A to C.

## Open Items

- Save the full output of the two observation scripts the next time they are run, and a page of the observation log
- Part D for each guest
- Log this work in GLPI if it has not been logged

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

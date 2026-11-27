# DMZ Outbound Monitoring Runbook

**Systems:** pfSense STEELBYTE-FW-01 (DMZ gateway 10.10.150.1), Proxmox VMID 200 (10.10.150.100), Proxmox VMID 202 (Wazuh manager, 10.10.50.202)
**Plan items:** lateral-movement push, outbound baseline, outbound and DNS pushes for VMID 200, approved domain list
**Completed:** November 23 and November 27, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version].

## Purpose

This runbook documents the DMZ outbound monitoring, written so another technician could repeat it:

- Part A: turn on logging for the DMZ's internet rule
- Part B: part 1, lateral-movement push and baseline
- Part C: read the baseline
- Part D: part 2, outbound and DNS pushes
- Part E: add traced names to the approved list
- Part F: checks on pfSense

## Final State

pfSense logs the first packet of every connection passed by the DMZ rule "DMZ: allow internet", and the blocks from the DMZ to the firewall and the internal networks, and sends them to VMID 202 by syslog.

VMID 202 has rules 100317, 100318, 100319, and 100329. The table is in the README. They match pfSense's filter log lines by rule tracker number: the internet pass rule's tracker for 100318 and 100319, and the two DMZ block rules' trackers for 100317. Rule 100329 sits under the DNS Resolver query rule and holds the approved domain list as a negated PCRE2 field match.

## Part A: Logging on the DMZ's Internet Rule

On pfSense, go to Firewall, Rules, then the DMZ tab. Click the edit icon on the rule "DMZ: allow internet". Under Extra Options, tick "Log packets that are handled by this rule". Click Save, then Apply Changes.

pfSense logs only the first packet of a passed connection, so this is one line per connection, not per packet.

## Part B: Part 1

**VMID 202 (root shell):**

```bash
bash /home/****/push-dmz-outbound-v2-vm202-20261123.sh
```

The script, in order:

1. Stops if 100317 or 100318 already exist
2. Backs up `local_rules.xml`
3. Adds 100318 at level 3 under the pfSense firewall rule for the internet rule's tracker, and 100317 at level 12 for the two DMZ block rules' trackers, excluding TCP packets with ACK set
4. Checks the configuration and runs `wazuh-logtest` on the new rules and on the round 3 threat-intel checks from ../push-notification-refinement
5. Restarts the manager. Any failure restores the file by content, keeping its owner and mode

Expected: `DONE: DMZ outbound monitoring part 1 installed.`

Prove 100317 live with a connection attempt from VMID 200 to an internal address, run on VMID 200 itself. Check the hostname in the prompt before running a live test. Observed on November 23: the pfSense DMZ block rule's counter went from 89 to 94 and the 100317 push arrived.

## Part C: Read the Baseline

After two to four days of 100318 alerts, list VMID 200's outbound destinations and ports, and its DNS lookups from the resolver's query log, from the alert archives on VMID 202. Every destination and every domain on the list was read and approved by me before part 2 was written. On VMID 200, the root account is locked, so root work there is done with `sudo -i`.

## Part D: Part 2

**VMID 202 (root shell):**

```bash
bash /home/****/push-dmz-outbound-part2-v1-vm202-20261127.sh
```

The script, in order:

1. Backs up `local_rules.xml`
2. Adds 100319 under 100318: VMID 200 as source, any protocol and port other than TCP web, TCP secure web, and UDP time, with multicast and broadcast destinations ignored
3. Adds 100329 under the DNS Resolver query rule: VMID 200 as source, and a domain that does not match the approved list
4. Extends 100317's exclusion to ICMP packets other than an echo request
5. Checks the configuration and runs `wazuh-logtest` on every case below
6. Restarts the manager. Any failure restores the file by content

Test cases, each with the rule it must reach:

| Case | Rule |
|---|---|
| TCP on an unusual port to the internet | 100319, push |
| UDP DNS straight to the internet, bypassing the resolver | 100319, push |
| TCP web, TCP secure web, UDP time | 100318, logged |
| Broadcast | 100318, logged |
| Ping to an internal network | 100317, push |
| Unknown domain | 100329, push |
| The crash report service, left off the list | 100329, push |
| Approved metadata site | DNS query rule, logged |

Expected: `DONE: DMZ outbound monitoring part 2 installed.` Both new rules were then proven live from VMID 200.

## Part E: Add Traced Names to the Approved List

The crash report service used by a third-party Jellyfin plugin, and the daily Suricata rule update, were traced and approved on November 27.

**VMID 202 (root shell):**

```bash
bash /home/****/push-dmz-allowlist-v1-vm202-20261127.sh
```

It stops if 100329 is not in its expected form or the name is already listed, adds both names, and tests: both names and an existing name must not push, and an unknown domain and a look-alike that contains an approved name must still push. Expected: `DONE: approved list updated.`

## Part F: Checks on pfSense

These are read-only. On pfSense, go to Diagnostics, Command Prompt, type the command in the Execute Shell Command box, and click Execute.

Rule counters, to see a block rule's count go up during a live test:

```
pfctl -vvsr
```

The last lines of the filter log:

```
tail -n 20 /var/log/filter.log
```

## Issues

### The threat-intel push looked like outbound traffic

**Symptom:** a push named VMID 200 as the source of traffic to a listed address.
**Cause:** out-of-state replies to a scanner, such as SYN-ACK and FIN-ACK, blocked by pfSense's default deny rule after its connection record had closed.
**Fix:** round 3 of ../push-notification-refinement pushes only on new connections.

### Rule numbers already in use

**Symptom:** version 1 of the part 1 script refused to run.
**Cause:** it used 100345 and 100346, and 100345 is the pfSense sshguard rule.
**Fix:** version 2, after reading the live rules file, uses 100317 and 100318.

### One pattern in two rules

**Symptom:** the ACK exclusion text appeared in both 100317 and the threat-intel rule 100553.
**Cause:** an edit matched by text alone would change both.
**Fix:** the edit is limited to the 100317 rule block.

### The crash report key was not found

**Symptom:** a search of the Jellyfin plugin folder found no crash report key.
**Cause:** the search ran as a normal user, and the key is a UTF-16 string inside a .NET assembly.
**Fix:** a root shell and a UTF-16 search.

## Open Items

- Trace and approve any new domain before it goes on the list
- Review the list when a Jellyfin plugin changes
- Apply this to any new DMZ host
- Log this work in GLPI if it has not been logged

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

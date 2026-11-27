# DMZ Outbound Monitoring

**Reference:** Follow-up to a threat-intel push about the DMZ media server. GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, push alerts when the internet-facing media server in the DMZ tries to reach the internal networks, connects out on anything but its normal traffic, or looks up a domain that is not on its approved list
**Systems:** pfSense STEELBYTE-FW-01, Proxmox VMID 200 (Jellyfin and Caddy in the DMZ, 10.10.150.100), Proxmox VMID 202 (Wazuh manager, 10.10.50.202)
**Completed:** November 23, 2026 for part 1, November 27, 2026 for part 2 and the approved list

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Understand why a threat-intel push showed VMID 200 sending traffic to a listed address
- Push when a DMZ host tries to start a connection into the firewall or the internal networks, the first sign of lateral movement after a compromise
- Learn VMID 200's normal outbound traffic over a baseline period, then push on anything outside it
- Push when VMID 200 looks up a domain that is not on a list I approved
- Keep replies and other expected traffic from pushing

## Tools Used

- pfSense rule logging on the DMZ's internet rule, sent to Wazuh by the existing syslog feed
- pfSense's filter log format, matched by its rule tracker numbers
- The pfSense DNS Resolver's query log, already decoded by Wazuh
- Wazuh child rules with PCRE2 patterns and negated matches on VMID 202
- `wazuh-logtest` with scripted pass and fail lines for every new rule and for the earlier rules they could affect
- Read-only checks on pfSense from Diagnostics, Command Prompt: `pfctl` rule counters and the filter log
- `bash` scripts with pre-checks, a backup, tests, and a restore by content on failure

## Configuration

### Project Information

- **Type:** Self-assigned security monitoring work
- **DMZ:** VLAN 150, 10.10.150.0/24, with VMID 200 the only server in it
- **Related:** ../phase-7-dmz-and-r730-bring-up, which built the DMZ and its firewall rules, and ../push-notification-refinement, whose round 3 changed the threat-intel rule this work started from

### What the first push was

The threat-intel push named VMID 200 as the source of traffic to a listed address. pfSense logs only the first packet of a connection it passes, and it blocks packets that arrive outside a tracked connection with its default deny rule. The logged packets were replies, such as SYN-ACK and FIN-ACK, from VMID 200 to a scanner on the threat list that had connected to the public web service, arriving after pfSense had already closed its record of that connection. VMID 200 was answering, not calling out. Round 3 of the push refinement made the threat-intel rule push only on new connections and log replies.

### Rules

| Rule | Level | Meaning |
|---|---|---|
| 100317 | 12 | A DMZ host tried to start a connection to the firewall or an internal network and was blocked. Pushes once per 10 minutes |
| 100318 | 3 | A DMZ host started an outbound connection, logged as the baseline |
| 100319 | 10 | VMID 200 started an outbound connection on anything but web and time traffic. Multicast and broadcast are ignored |
| 100329 | 10 | VMID 200 looked up a domain that is not on its approved list |

Rule 100317 ignores TCP packets with ACK set, which are replies, and ICMP packets other than an echo request, which are replies and errors. Rule 100329 matches a domain or any name under it, so a look-alike that only contains an approved name still pushes.

### The baseline and the approved list

Logging was turned on for the DMZ's internet rule on November 23, and rule 100318 logged every new outbound connection for four days. The baseline showed VMID 200's outbound traffic is web and time traffic only, and its DNS lookups are the operating system's update and package services, the intrusion prevention service's feeds, the reverse proxy's certificate authority, Jellyfin and its metadata sources, the Wazuh and package repositories, and the metadata sites for a third-party Jellyfin plugin. I approved the list on November 27.

Two names were left off at first so they could be traced. One was the crash report service used by the third-party plugin. A search of the Jellyfin plugin files found the reporting key inside that plugin. I do not use the plugin and chose to leave it as it is. The other was the daily rule update for the Suricata intrusion detection on VMID 200, from ../phase-9-network-intrusion-detection. Both were then added to the list with my approval.

The four metadata site domains for the third-party plugin are masked in the published script.

### Summary

The full procedure, with every command, is in the runbook.

On November 23, `push-dmz-outbound-v2-vm202-20261123.sh` added 100317 and 100318. Rule 100317 was proven live from VMID 200: a blocked connection attempt to an internal address raised the pfSense block rule's counter from 89 to 94, and the push arrived. On November 27, `push-dmz-outbound-part2-v1-vm202-20261127.sh` added 100319 and 100329 and the ICMP fix to 100317, and both new rules were proven live from VMID 200. `push-dmz-allowlist-v1-vm202-20261127.sh` then added the two traced names to the approved list.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in dmz-outbound-monitoring-runbook.md. The parts were:

1. Trace the threat-intel push to out-of-state replies
2. Turn on logging for the DMZ's internet rule on pfSense
3. Part 1: the lateral-movement push and the outbound baseline
4. Prove the lateral-movement push live from VMID 200
5. Read four days of baseline and approve the domain list
6. Part 2: the outbound and DNS pushes and the ICMP fix, proven live
7. Trace the two names left off the list, and add them

Two things are worth calling out.

The approved list came from four days of real traffic, read by me, not from a guess at what a media server needs. Every name on it is there because VMID 200 actually used it and I agreed it should.

Every new rule was tested against both what should push and what should not, including the earlier rules it could change. A look-alike domain, a straight-to-internet DNS lookup, and an internal ping must push. Web traffic, time traffic, broadcasts, and approved names must not.

## Troubleshooting Notes

Four issues came up. All are in the runbook with symptom, cause, and fix. Two are worth reading here.

The first part 1 script used rule numbers that were already taken. It used 100345 and 100346, and 100345 is the pfSense sshguard rule. The script refused to run because the numbers existed, and I had the live rules and our earlier work checked before the next version was written. Version 2 uses 100317 and 100318, inside the pfSense range, after checking the live rules file.

The first search for the crash report key found nothing. The search ran as a normal user, who cannot read every plugin file, and the key is stored inside a .NET assembly, where strings are UTF-16, so a plain text search cannot see it. A root shell and a UTF-16 search found it.

## Current Status

VMID 200 pushes on a blocked attempt to reach the firewall or the internal networks, on any outbound connection other than web and time traffic, and on any DNS lookup outside its approved list. Replies, ICMP errors, broadcasts, and approved lookups are logged without a push.

Open items:

- Add a domain to the approved list only after it is traced, using the allowlist script's pattern
- The approved list will need a review when a Jellyfin plugin is added or removed
- Apply the same outbound monitoring to any new DMZ host
- This work is not yet confirmed as logged in GLPI

## Portfolio Card

Traced a threat-intel alert on an internet-facing media server to out-of-state TCP replies blocked by pfSense's default deny rule, not outbound calls. Then built DMZ egress monitoring in Wazuh from pfSense filter logs and DNS resolver logs: a level 12 push on any blocked attempt from the DMZ to reach the firewall or internal networks, proven live with the firewall rule's counters, a push on outbound traffic outside the server's baselined ports, and a push on DNS lookups outside an approved domain list built from four days of real traffic. Every rule was tested with pass and fail cases, including look-alike domains.

## AI Use Statement

AI assisted in this job. The work, the decisions, and the testing on my systems are mine. This section records where AI assisted, including where it was wrong.

Where it helped: I built the rules from four days of my own baseline and approved every name on the list. AI assisted in explaining the out-of-state replies behind the first push, in drafting the rules and scripts with their pass and fail tests, and in building the baseline report I read.

The decisions are mine. Which names go on the approved list, and when. Leaving the plugin with the crash reporting alone, since I do not use it. Adding the two traced names.

Where it was wrong:

The first script, drafted with AI assistance, used rule numbers without checking the live rules or our earlier work, and one of them was already in use. I corrected that by having the live rules file read before any rule is numbered.

The ACK exclusion, drafted with AI assistance, was a pattern that appeared in two rules, and the first edit touched both. The change was then scoped to the one rule it was meant for.

A live test, drafted with AI assistance, was run on the wrong VM, because the steps did not say clearly enough which machine the test belonged on. The test was repeated from VMID 200.

The first key search, drafted with AI assistance, ran as a normal user with a plain text search, which could not find a UTF-16 string in a file only root can read.

Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- dmz-outbound-monitoring-runbook.md, the full procedure with every command and what was observed
- scripts/push-dmz-outbound-v2-vm202-20261123.sh, part 1: rules 100317 and 100318
- scripts/push-dmz-outbound-part2-v1-vm202-20261127.sh, part 2: rules 100319 and 100329, and the 100317 ICMP fix
- scripts/push-dmz-allowlist-v1-vm202-20261127.sh, adds the two traced names to the approved list
- Not included: version 1 of the part 1 script, and the read-only baseline and search commands, which are in the runbook
- screenshots/, redacted captures:
  - 01-threat-intel-push.png, the threat-intel push naming VMID 200 that started this work, with the outside address masked
  - still to capture: the pfSense rule with logging on, the block rule's counter before and after the live test, and a 100317 push

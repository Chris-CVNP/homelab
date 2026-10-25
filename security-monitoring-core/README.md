# Homelab Security Monitoring and Hardening: Phases 0 to 6 and Part W

This folder holds the original security build, Phases 0 through 6 and the WireGuard work (Part W). Later phases are documented in their own folders, and current status for the whole project is in the top-level README.

Build documentation for a nine phase security project on a self-hosted lab: monitoring, alerting, patching, intrusion detection, remote access, and segmentation. Every phase is documented as built, including the problems found along the way and how each was diagnosed.

The work runs on real infrastructure that other people use daily, so each change was made in an order that kept services running, with verification at every step and a rollback path before anything was altered.

## Redaction Notice

Screenshots and exported evidence in this repository are masked. Public addresses, the public hostname, the VPN listening port, account names, and every key are removed or blurred. Software versions and port numbers are left out on purpose, and remote access is described only in general terms. Internal addresses are shown because the documentation is meaningless without them, and they are unreachable from outside the network.

## Environment

| Component | Detail |
|---|---|
| Hypervisor | Proxmox Virtual Environment [version], Dell PowerEdge R320, Debian 13 base |
| Storage | ZFS pool, raidz1 across four disks, UEFI boot with kernels mirrored to four EFI partitions |
| Firewall | pfSense, VLAN segmentation, WireGuard remote access |
| Switching | Cisco Catalyst 3850 |
| VM 200 | Ubuntu 24.04, Jellyfin media server and Caddy reverse proxy, internet facing on TCP 443 |
| VM 201 | Debian 13, GLPI asset and ticket management, internal only |
| VM 202 | Ubuntu Server 24.04, Wazuh security monitoring platform |
| VM 101, VM 102 | Coursework machines, deliberately excluded from monitoring and changes |

## Build Status

| Phase | Component | Status |
|---|---|---|
| 0 | Pre-flight verification | Complete |
| 1 | Pushover notification channel | Complete |
| 2 | fail2ban and the Proxmox jail | Complete |
| 3 | Automated patch management | Complete |
| 4 | CrowdSec with a firewall bouncer | Complete, enforcing since September 28 |
| 5 | Jellyfin application hardening | Complete |
| W | WireGuard remote access with access profiles | Complete for the owner's devices |
| 6 | Wazuh host intrusion and malware detection | Complete |
| 7 | Demilitarized zone segmentation | Done, see its own folder |
| 8 | Lynis scheduled auditing | VMs done, not yet published |
| 9 | Suricata on the demilitarized zone | Done, see its own folder |

## What Each Phase Delivered

**Phase 1, alerting first.** A push notification channel was built before anything that needed to report, so every later component could be proven working the moment it was installed. A scheduled job that fails silently into a log nobody reads provides no security value.

**Phase 2, host authentication monitoring.** An existing fail2ban jail was found watching the wrong service and therefore incapable of banning anyone. Fixed, tightened, and proven at the packet filter.

**Phase 3, patch management.** The hypervisor is patched manually with notification, because a host kernel update reboots every guest. Guests install security updates automatically without rebooting on their own. Roughly 150 pending package updates were applied across four machines.

**Phase 4, network intrusion detection.** CrowdSec parses the reverse proxy log and the media server log, detecting scanners, exploit attempts, and brute force. It ran in simulation for one week to find false positives before it was allowed to block anything. The review found none, and enforcement was enabled on September 28 through a firewall bouncer. Bans last 24 hours on a first offense and grow by 24 hours with each repeat. Ban alerts are routed through Wazuh, so every security event is recorded in one place before it reaches the phone.

**Phase 5, application hardening.** The internet facing application was patched, pinned against unattended major upgrades, taught to see real client addresses, and reorganised so no account with administrative rights can be logged into from the internet.

**Part W, remote access.** A WireGuard tunnel with three access profiles enforced by firewall rules: full access for the laptop, narrow administrative access for the phone, and single service access for anyone else. Each device has its own keys and its own address.

**Phase 6, host intrusion detection.** Wazuh monitors four machines for file integrity, rootkits, vulnerabilities, and configuration drift, with real time alerting on the hypervisor's cluster configuration directory. Since September 28 it also ingests CrowdSec's alerts from the media server.

## Findings

The problems found matter more than the products installed. Each was traced to a root cause and fixed.

**A fail2ban jail that could never ban anyone.** It reported zero failures for six days. The filter and its journal match both named the web proxy service, while authentication failures are written by a different daemon. Consistent with itself, and wrong. Found by reading the real log instead of the tool's own status.

**A control that reported success while enforcing nothing.** The repaired jail listed a banned address, but the packet filter showed no rule. The jail was configured to use nftables while the check used iptables. Enforcement was confirmed at the enforcement layer, not in the tool's report.

**The main client subnet was missing from the ban exemption list.** Combined with a newly lengthened ban time, a mistyped password would have locked the primary workstation out of the hypervisor for a day.

**A monitoring platform that failed to start after a host reboot.** Its service unit allows 45 seconds to start, and under the load of five virtual machines booting at once it took longer and was killed. Every manual restart had succeeded, because the machine was quiet. Only a full reboot reproduced it.

**A vulnerability scanner reporting stale results.** After patching, findings did not drop. The package inventory, the manager's database, and the host itself all agreed the packages were updated, while the vulnerability index still recorded the old versions. Traced across four layers and matched to an open upstream defect. Three documented reset procedures were tested, none worked. Conclusion: verify findings against the package inventory before acting on them.

**A logging change that took the media server offline.** Validating a configuration as root created the log file owned by root, so the service, which runs as an unprivileged user, could not open it and refused to start. Two minutes of downtime, one line of root cause.

**Secrets written to logs by default.** Enabling access logging would have recorded authentication tokens in plain text, because the reverse proxy redacts only four standard headers while the media server also sends tokens in vendor headers and URL parameters. A filter was added and proven with a search that must return nothing.

**A VPN client configured with the server's private key.** A laptop had been unable to connect since August. Packet capture showed its handshakes arriving and being silently discarded. The cause was that the laptop's peer entry held the server's own public key, meaning the laptop had been built with the server's private key and was presenting itself as the server. Rebuilt with its own keys.

**A VPN firewall rule that allowed everything.** Documented as permitting one subnet, it actually permitted any destination. Every device on the tunnel could reach every network the firewall routes, limited only by each device's own settings. Replaced with per profile rules enforced by the firewall, verified with a negative test: the same host reachable on an allowed port and refused on an unlisted one. The old rule was kept disabled for a week as a rollback path, then deleted.

**A ban length change that was never in effect.** The switch from 4 hour to escalating 24 hour bans had been recorded as done, and its validation check had passed. On enforcement day, reading the file showed both lines still commented out, because a commented line is valid configuration. When re-applied, the first attempt placed the setting inside the ban decision, which the engine refused to load: the directive belongs at the profile level. Found by reading the file before enabling enforcement rather than trusting the earlier record.

**Alerting credentials printed during a review.** Checking the monitoring platform's push integration printed its application token and user key to the terminal, in a session being shared for assistance. Both were treated as exposed and rotated the same day. Every file holding them was found by searching for a fragment and printing file paths only. The new values were entered through hidden prompts so they never appeared on screen or in shell history, each replacement was verified by length and match counts, and both remaining senders were proven with test pushes. Commands that read credential-bearing configuration now mask the value in the command itself.

**Real attacks within hours of detection going live.** Credential harvesting for exposed configuration files, an Apache path traversal exploit, and an attempt to recruit the server into an IoT botnet. All were unsuccessful, and all were recorded. Over the simulation week, 45 alerts came from 29 external addresses, with no false positives. The only alerts against a known source were from a deliberate test of the media server's login lockout.

## Evidence

Screenshots will be added to the screenshots folder after redaction. Captures favour proof of function over proof of installation: a blocked connection, a refused login, a detected file change. Where a control looked correct but was not, both the before and after are kept.

Exported evidence includes packet captures, firewall logs, and the attacker request logs from the simulation period.

## Repository Contents

| File | Purpose |
|---|---|
| homelab-security-monitoring-runbook.md | Phases 0 through 6 as built; the Phase 7 to 9 sections are the original plans, superseded by those phases' own folders |
| phase4-5-execution-plan.md | Detailed plan and as built record for intrusion detection, application hardening, remote access, and enforcement |
| runbook-wireguard-phone-peer.md | Reusable procedure for adding a phone to the VPN under an access profile |

## Scheduled Work

| When | What |
|---|---|
| Done September 28 | Simulation review, enforcement enabled, reboot persistence proven, ban alerts routed through Wazuh, superseded firewall rule removed, pre change snapshots deleted, push credentials rotated |
| Next | Confirm the first enforced ban from live traffic, recheck log redaction against a week of app traffic, check whitelist match counts |
| Then | Demilitarized zone segmentation, then scheduled auditing and network intrusion detection on that segment |

## Known Limitations

Backups are not yet implemented. Snapshots on the same storage pool as the running machines are not backups and will not survive pool failure or a host compromise. This is the largest remaining risk and it is deferred by choice, not oversight.

The media library is stored on the hypervisor and shared to the internet facing virtual machine, which gives that machine write access to the host filesystem. Moving it to a separate dataset with a size limit is part of the segmentation phase.

Vulnerability results for two hosts are affected by the upstream defect described in the findings.

The media server remains reachable from the internet, which the upstream project advises against. That decision was made deliberately, with the mitigations in Phases 4, 5, and 7 as the response.

## AI Assistance

These documents were drafted with AI assistance from my own build work and notes. The infrastructure, the commands run, the decisions made, and the verification results are mine. AI was used for research against vendor documentation and bug trackers, for drafting procedures before execution, and for writing up results afterward. Where AI guidance turned out to be wrong during execution, the correction is recorded in the relevant runbook rather than removed.

Drafted with AI assistance from my own migration work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the migration README for details on how AI was used during this project.

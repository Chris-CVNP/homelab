# Steelbyte Homelab

Documentation for a self-hosted homelab built and run by SteelByte: a segmented network behind pfSense and a Cisco Catalyst 3850, two Dell PowerEdge hypervisors running Proxmox VE, and a multi-phase security monitoring and hardening project. Each folder is one project, with a README describing what was done and why, and a runbook so the work can be repeated.

## Sensitive Data Notice

Public IP addresses, the public hostname, internet-facing ports, account names, keys, and credentials are masked. Software versions and port numbers are left out on purpose, and remote access is described only in general terms. Private RFC 1918 addresses are shown as they are, because they are not reachable from outside the network and the documents are hard to follow without them. Screenshots are added only after redaction.

## Security Project Status

| Phase | Work | Status | Folder |
|---|---|---|---|
| 0 to 5, W | Pre-flight checks, push alerts, fail2ban fix, patch management, CrowdSec, Jellyfin hardening, WireGuard access profiles | Done | security-monitoring-core |
| 6 | Wazuh SIEM, then extensions 6C to 6O: firewall, switch, DNS, hypervisor, hardware, desktop, threat intelligence, VirusTotal, honeypot | Done | security-monitoring-core, phase6-wazuh-detection-extensions |
| 7 | DMZ segmentation, R320 link bond, R730 bring-up, media library isolation | Done | phase-7-dmz-and-r730-bring-up |
| 8 | Lynis auditing and VM hardening | VMs done, hosts remaining | phase-8-lynis-auditing-and-vm-hardening |
| 9 | Suricata network intrusion detection on the DMZ and on pfSense | Built, tuning | phase-9-network-intrusion-detection |
| 10 | Office-style VoIP phone system on its own voice VLAN | In progress | Not yet published |
| 11 | GitHub account monitoring | Planned | |
| 12 | Proxmox Backup Server, scheduled backups, restore testing, config backups | In progress: verified backups to the second server; backup server still to come | |
| 13 | Vulnerability management and login assurance testing | Planned | |
| 14 | Uptime and certificate monitoring | Planned | |
| 15 | Ansible fleet management | Planned | |
| 16 | Server health report | Planned | |
| 17 | Core switch hardening | Planned | |
| 18 | Windows endpoint hardening | Planned | |
| 19 | Detection engineering: MITRE ATT&CK mapping, web shell and Sysmon detections | Planned | |
| 20 | Governance and incident response | Planned | |
| 21 | Cloud cost comparison | Planned | |

## Projects

| Folder | What it covers |
|---|---|
| network-topology.md | VLAN layout, DMZ, hypervisors and their link bonds, virtual machines, switch port use |
| vm-migration | Moving coursework VMs from VMware to Proxmox |
| ubuntu-lab-build | Ubuntu Server lab VM build and hardening |
| remote-access | WireGuard remote access on pfSense |
| glpi | GLPI ticketing system build and configuration |
| glpi-household-helpdesk | VPN-only GLPI access for household users, ticket push alerts, asset inventory |
| security-monitoring-core | Phases 0 to 6 and Part W of the security project |
| phase6-wazuh-detection-extensions | Wazuh detection and alerting extensions 6C to 6O |
| zfs-health-alerting | ZFS pool health events and checks routed to Wazuh |
| wazuh-indexer-recovery | Dashboard outage, alert backfill, and an indexing fix |
| wazuh-dllhost-alert-tuning | Silencing a right-click false positive with a narrow rule |
| wazuh-dns-and-whodata-tuning | DNS alert tuning and who-made-the-change on Wazuh's own files |
| ssh-key-only-access | SSH key coverage audit and key-only login on every host |
| vm101-remote-desktop | Remote Desktop to a lab VM with a two-way clipboard, scoped to one client |
| phase-7-dmz-and-r730-bring-up | Phase 7 |
| phase-8-lynis-auditing-and-vm-hardening | Phase 8 |
| phase-9-network-intrusion-detection | Phase 9 |
| r730-fiber-lacp-bond | Second fiber link and LACP bond on the R730 |
| r730-security-parity | Power recovery after a surge, Wazuh stack upgrade, and the R730 brought to the R320's security monitoring |
| php2shell-patch | Patching for the October 2026 PHP2Shell vulnerabilities |
| windows-local-account-lockout | Investigation of background apps locking out a local Windows account |

## AI Assistance

These documents were drafted with AI assistance from my own build work and notes. The infrastructure, the commands run, the decisions made, and the verification results are mine. Each project README has its own AI use statement recording what AI did and where it was wrong.

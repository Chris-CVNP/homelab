# Steelbyte Homelab Network Topology

Segmented home lab network architecture, updated October 2026 for the DMZ, the second hypervisor, the link bonds to both hypervisors, and the voice VLAN.

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are left out. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers, switch and firewall interface identifiers, hostnames, and software version numbers are left out on purpose, and remote access is described only in general terms.

## Overview

pfSense is the perimeter firewall and the router between VLANs. A Cisco Catalyst 3850 is the core switch. A wireless access point serves the office network. Two Dell PowerEdge hypervisors run Proxmox VE, each joined to the switch by a two-link LACP bond. The one internet-facing service sits alone in a DMZ.

Every other document in this repository assumes this layout. When a write-up says a machine sits on VLAN 50, or that a rule is scoped to 10.10.50.0/24, this is what it refers to.

| Field | Value |
| --- | --- |
| Firewall and router | pfSense |
| Core switch | Cisco Catalyst 3850 with a 10G uplink module |
| Wireless | Access point mode, on VLAN 65 |
| Hypervisor 1 | Dell PowerEdge R320, Proxmox VE, 10.10.50.10 |
| Hypervisor 2 | Dell PowerEdge R730, Proxmox VE, 10.10.50.11 |
| Monitoring | Wazuh on VMID 202, 10.10.50.202 |
| Addressing | 10.10.x.0/24 per VLAN, gateway 10.10.x.1 on pfSense |
| Rack | 19 inch rack with a fiber patch panel and a copper patch panel |

## Physical Topology

    Internet
      |
    ISP modem (bridged)
      |
    pfSense firewall
      |  one 802.1Q trunk, copper
    Cisco Catalyst 3850 core switch
      |
      +-- Access point (VLAN 65), copper
      +-- R320: two copper links, LACP bond (Port-channel 1), trunk
      +-- R730: two 10G single-mode fiber links, LACP bond (Port-channel 2), trunk
      +-- Voice phones (VLAN 120), copper with PoE
      +-- Every unused port: blackhole VLAN, shut down

Both hypervisor bonds are trunks with the server network as the native VLAN, so a hypervisor's own address and its guests share the bond and any guest can be tagged into another VLAN. Either link in a bond carries everything on its own. The R320 bond passed a failover ping test with no loss, and the R730 bond was proven by pulling each link under a running ping and by a reboot.

Rack cabling passes through the two patch panels, and the rack cabling is labeled.

## VLAN and Gateway Layout

| VLAN | Name | Gateway | Purpose | In use |
| --- | --- | --- | --- | --- |
| 10 | MGMT | 10.10.10.1 | General management | Defined |
| 20 | SWITCH_INFRA | 10.10.20.1 | Switch management | Yes |
| 30 | HYPERVISOR | 10.10.30.1 | Hypervisor management | Defined |
| 40 | STORAGE | 10.10.40.1 | Storage | Defined |
| 50 | SERVERS | 10.10.50.1 | Hypervisors and internal servers | Yes |
| 60 | USERS | 10.10.60.1 | User access | Yes |
| 65 | TPLINK_TRANSIT | 10.10.65.1 | Office clients, wireless, cameras, printer | Yes |
| 70 | CAMERAS | 10.10.70.1 | Camera segment | Defined |
| 80 | GUESTS | 10.10.80.1 | Guests | Defined |
| 90 | ADMIN | 10.10.90.1 | Admin workstations | Defined |
| 100 | SOC | 10.10.100.1 | SOC tooling | Defined |
| 120 | VOICE | 10.10.120.1 | VoIP phones | Yes |
| 150 | DMZ | 10.10.150.1 | The internet-facing guest | Yes |
| 200 | DIRTY_LAB | 10.10.200.1 | Isolated lab | Defined |
| 999 | BLACKHOLE | none | Unused switch ports | Yes |

Several VLANs are provisioned but not yet populated, so the addressing plan is settled before the workloads arrive.

VLAN 65 is still named TPLINK_TRANSIT, from when the access point ran as a router and VLAN 65 was its WAN side. It now carries the office clients. The cameras sit on VLAN 65 because they are wireless.

Every VLAN rides the same trunk to pfSense, so blocking between VLANs is enforced by pfSense rules, not by the switch. Segmentation tests are aimed at those rules.

## DMZ

The DMZ, VLAN 150, holds only VMID 200, the media server and its reverse proxy, at 10.10.150.100. Its rules allow DNS through the firewall, internet access, and one connection to the monitoring server for its agent. They block the firewall itself and every private network. An escape test from a test container in the DMZ checked every target it could prove was alive and found no leaks, and it refuses to pass unless the allowed traffic also works. The internet-facing service and its intrusion detection are described in phase-7-dmz-and-r730-bring-up and phase-9-network-intrusion-detection.

## DHCP

| Interface | Pool |
| --- | --- |
| SERVERS, VLAN 50 | 10.10.50.101 to 10.10.50.200 |
| USERS, VLAN 60 | 10.10.60.100 to 10.10.60.200 |
| TPLINK_TRANSIT, VLAN 65 | 10.10.65.100 to 10.10.65.200 |

Fixed addresses are DHCP reservations outside the pool range, or static on the host. A reservation inside the pool does not take the address out of circulation, so another device could be handed it while the reserved host is offline. Where a server's address is reserved, its last octet matches its VMID.

## Hypervisors

| | R320 | R730 |
| --- | --- | --- |
| Address | 10.10.50.10 | 10.10.50.11 |
| Uplink | Two copper links, LACP bond | Two 10G single-mode fiber links, LACP bond |
| Bridge | VLAN-aware, on the bond | On the bond |
| Storage | ZFS raidz1, with the media library on its own size-limited dataset | Hardware RAID 1 boot volume, ZFS RAID-Z2 data pool holding the backup copies |
| Power | Powers on by itself after an outage | Powers on by itself after an outage |
| Monitoring | Wazuh agent, hardware event log and ZFS checks, audit rules | Same as the R320 |
| Out of band | Not connected to any network | Not connected to any network |

## Virtual Machines

| VMID | Name | Host | Address | Purpose |
| --- | --- | --- | --- | --- |
| 101 | CVNP1606-LAB-Win11 | R320 | 10.10.50.102 | Coursework lab endpoint, see vm101-remote-desktop |
| 102 | CVNP1601-LAB-UBUNTU | R320 | 10.10.50.103 | Linux lab host, see ubuntu-lab-build |
| 200 | Ubuntu-RIP-01 | R320 | 10.10.150.100, DMZ | Media server and reverse proxy |
| 201 | GLPI-01 | R320 | 10.10.50.201 | GLPI ticketing and asset management |
| 202 | Wazuh | R320 | 10.10.50.202 | Security monitoring |
| 203 | PBX | R730 | 10.10.50.203 | VoIP phone system, being built |

## Switch Ports

| Use | Mode | VLANs |
| --- | --- | --- |
| Firewall | 802.1Q trunk | Every VLAN in use or defined |
| Access point | Access | 65 |
| R320 | Two-link LACP bond, trunk | Native 50, plus the DMZ |
| R730 | Two-link LACP bond, trunk | Native 50 |
| Phones | Access, PoE | 120 |
| User port | Access | 60 |
| All unused ports | Access, shut down | 999 |

Unused ports are assigned to a VLAN with no gateway and shut down. A port left in the default VLAN with no configuration is a live network drop for anyone who plugs into it.

Switch management was moved off VLAN 1 to VLAN 20 at 10.10.20.2. Management on VLAN 1 is reachable from any port that was never explicitly assigned, because that is where an unconfigured port lands.

## Voice

The phones are on VLAN 120, except one office phone that sits behind the access point on VLAN 65 and is limited by a firewall rule to the phone system only. The phone system is a virtual machine on the R730, on the server network. The build is documented with Phase 10.

## Remote Access and Internet-Facing Services

Remote administration goes through a VPN on the firewall. Each device has its own access profile, limited to what that device needs, and nothing administrative answers from the internet: not the hypervisor, firewall, switch, or monitoring interfaces, and no SSH.

One internet-facing service is published through the reverse proxy on VMID 200 in the DMZ, which handles its own TLS certificates and is protected by an intrusion prevention agent and intrusion detection.

## Management Access

Management connections come from the office network and from VPN profiles that allow it, not from every VLAN. SSH uses key-based login on every server and on the firewall. Each management interface is reachable only from inside the network.

## Summary Diagram

                             Internet
                                |
                        ISP modem (bridged)
                                |
                         pfSense firewall
                 router between VLANs, DHCP, DNS, VPN
                                |
                          802.1Q trunk
                                |
                  Cisco Catalyst 3850 core switch
                                |
       +-----------+------------+------------+------------+
       |           |            |            |            |
    VLAN 20     VLAN 50      VLAN 150     VLAN 65      VLAN 120
    SWITCH      SERVERS        DMZ        OFFICE        VOICE
    INFRA          |            |            |            |
       |      R320 (Po1)    VMID 200     Access point   Phones
    Switch    VMID 101      Media and    Desktop
    mgmt      VMID 102      reverse      Laptop
    10.10.    VMID 201      proxy        Printer
    20.2      VMID 202      10.10.       Cameras
              R730 (Po2)    150.100      Office phone
              VMID 203

    Defined, not yet populated: VLAN 10, 30, 40, 70, 80, 90, 100, 200
    Unused switch ports: VLAN 999, shut down

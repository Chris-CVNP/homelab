# Phase 7 DMZ Segmentation and R730 Bring-Up Runbook

**Systems:** Dell PowerEdge R320 and R730 (both Proxmox VE), Cisco Catalyst 3850 core switch, pfSense firewall, Proxmox VMID 200 (Jellyfin, Caddy, CrowdSec)
**Plan items:** P-024 (build the DMZ and prove it), P-025 (move VMID 200 into it), and P-026 (move the media library to its own dataset), plus the R730 bring-up and the R320 link bond that the DMZ depends on
**Completed:** October 9 and 10, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers, switch port identifiers, and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks and a switch port as a letter, for example Gi1/0/A.

## Purpose

This runbook documents two working days on the homelab, written so another technician could repeat them. Nine pieces of work were done in this order:

- Part A: bring the second server (the R730) online over fiber and onto the server network
- Part B: build its first ZFS storage pool
- Part C: bond the R320's two copper links into one LACP port channel and make its bridge VLAN-aware
- Part D: build a DMZ network and prove that a guest inside it cannot reach anything internal (P-024)
- Part E: move the internet-facing virtual machine into the DMZ (P-025)
- Part F: enroll updated Secure Boot certificates on that virtual machine and patch it
- Part G: rewrite the R730's host firewall and turn it back on
- Part H: back up the media library to the R730 and prove the copy
- Part I: move the media library to its own dataset with a size limit (P-026)

Parts A, B, and G are not part of Phase 7 by name. They are here because the last Phase 7 item (P-026, moving the media library) needed a backup target, and the R730 is that target. Parts A to F were done on October 9. Parts G to I were done on October 10.

## Final State

The R730 is on the server network at 10.10.50.11 over one 10G single-mode fiber link, reachable by SSH key from the desktop and the laptop. It has a RAID-Z2 pool named tank across eight 1 TB drives, registered in Proxmox as storage. Its host firewall is on, allows SSH and the web interface from the office network, the R320, and two remote access clients, drops and logs everything else, and has been proven across a reboot.

The R320 reaches the switch through a two-link LACP bond (bond0 on the host, Port-channel 1 on the switch). The bridge vmbr0 sits on the bond and is VLAN-aware. The untagged (native) VLAN is still VLAN 50, so every existing guest kept working without a change inside it.

VLAN 150 (DMZ, 10.10.150.0/24) exists on the switch, on both trunks, and on pfSense as interface DMZ at 10.10.150.1. Six firewall rules on the DMZ interface allow DNS and ping to the gateway, one monitoring connection for one host, and the internet. Everything else toward the firewall and toward every private network is blocked and logged.

VMID 200 runs in the DMZ at 10.10.150.100. Its three inbound port forwards point at the new address. Its monitoring agent still reports. A scripted escape test from a container in the same DMZ passed with zero leaks, before and after the move.

The media library is on its own dataset, rpool/ripshare, with a 4 TB limit, mounted at the same path as before. A verified copy is on the R730 with a snapshot. VMID 200 has a start guard: Proxmox refuses to start it if that dataset is not mounted.

VMID 200 has the 2023 Secure Boot certificates enrolled and its pending updates installed, except for the reverse proxy package, whose upstream repository was returning an error that day.

## Environment

Hypervisor one: Dell PowerEdge R320, Proxmox VE, 10.10.50.10. Two onboard copper network ports named nic0 and nic1. Six guests on bridge vmbr0.

Hypervisor two: Dell PowerEdge R730, Proxmox VE, hostname steelbyte-hv01. Four onboard copper ports (nic0 to nic3) and a two-port fiber Ethernet card (nic4 and nic5). A hardware RAID controller with sixteen drive bays.

Core switch: Cisco Catalyst 3850 with a four-port uplink module. Two of the uplink ports run at 10G. The switch is reached with an SSH alias, sw01.

Firewall: pfSense. Every VLAN rides one physical port on pfSense as a tagged VLAN, and one trunk port on the switch.

Fiber: single-mode patch cables (yellow, LC duplex) through a pass-through patch panel. Single-mode fiber needs long-reach optics at the same speed on both ends.

Client machines: a desktop and a laptop on the office network, 10.10.65.0/24.

## Part A: Bring the R730 Online Over Fiber

### A.1 Turn on the two 10G switch ports

The two uplink ports were shut down and parked in the unused VLAN. They were moved to the server VLAN and enabled.

Where: switch sw01.

```
configure terminal
interface TenGigabitEthernet1/1/X
 description R730-Slot4-Port1-via-PP23
 switchport mode access
 switchport access vlan 50
 no shutdown
interface TenGigabitEthernet1/1/Y
 description R730-Slot4-Port2-via-PP24
 switchport mode access
 switchport access vlan 50
 no shutdown
end
```

```
show interfaces status | include Te1/1
```

Expected: both ports connected. Observed: both ports recognized a 10G long-reach optic and both showed notconnect.

### A.2 Read the light levels to find out why

A port that sees an optic but no link is either getting no light, weak light, or light it cannot use. The switch can report how much light each optic receives.

Where: switch sw01.

```
show interfaces TenGigabitEthernet1/1/X transceiver
```

```
show interfaces TenGigabitEthernet1/1/Y transceiver
```

Observed: the switch optics were transmitting normally, and receiving -16.4 dBm and -18.8 dBm. A 10G long-reach optic needs roughly -14.4 dBm or better, and a run this short should arrive far stronger than that. Light was getting through both links, so the cabling was connected end to end, but something was costing about 15 dB.

The cause was the optics at the R730 end. They were a different type from the ones in the switch. After the R730 optics were swapped for the long-reach type, the same two commands showed -3.9 dBm and -7.8 dBm, and the first port came up at 10G.

```
show interfaces status | include Te1/1
```

Observed: the first port connected at 10G. The second port still notconnect, with good light arriving. That one is explained in A.8.

### A.3 Turn on the fiber ports on the R730 and give it a temporary address

The R730 was built before the network moved to 10.10.0.0/16. Its bridge was still tied to an unplugged copper port with an address on the old network, so nothing could reach it. This part was typed at the R730's own keyboard and monitor.

Where: R730 console, as root.

```bash
ip link set nic4 up
```

```bash
ip link set nic5 up
```

```bash
ip -br link
```

Observed: nic4 showed a link. nic5 was on but had no carrier.

A temporary address was put on the linked fiber port so the rest could be done over SSH with copy and paste.

```bash
ip addr add 10.10.50.11/24 dev nic4
```

```bash
ip route replace default via 10.10.50.1
```

These two are not permanent. They are gone at the next reboot.

### A.4 Find out why it still would not answer

With the address on, SSH from the laptop timed out and so did a ping from the R320, which sits on the same network with no firewall in between. Three checks located the drop.

Where: R320, as root.

```bash
ping -c 2 -W 1 10.10.50.11; echo "== arp"; ip neigh show 10.10.50.11; echo "== ssh port"; timeout 4 bash -c '</dev/tcp/10.10.50.11/****' 2>/dev/null && echo SSH-OPEN || echo SSH-NO-ANSWER
```

Where: switch sw01.

```
show mac address-table interface TenGigabitEthernet1/1/X
show spanning-tree interface TenGigabitEthernet1/1/X
show ip arp inspection vlan 50
show ip dhcp snooping
```

Observed:

- The switch had learned the R730's hardware address on the fiber port in VLAN 50, and the port was forwarding
- ARP inspection and DHCP snooping were both off, so the switch was filtering nothing
- The R320 resolved the R730's hardware address, so the R730 heard it and answered at that level
- Ping and SSH from the R320 got no answer

A machine that answers address resolution but silently drops ping and SSH from a neighbor on its own network is filtering on the host. On a Proxmox server that is the Proxmox firewall.

Where: R730 console, as root.

```bash
pve-firewall status
```

Observed: enabled/running. Its rules were written for the old network and ended in a drop-everything line.

```bash
pve-firewall stop
```

This removes the Proxmox firewall rules until the service is started again or the server reboots. It is a temporary measure, and it is listed under Open Items. The R730 must not be rebooted until its rules are rewritten.

### A.5 Authorize the client keys

With the firewall stopped the R730 answered, and refused the login: it accepts SSH keys only, and none of the current client keys were on it. Public keys are long to type at a console, so the R320 handed them over. The R320 already held the desktop and laptop public keys. A public key is not a secret.

Where: R320, as root. The block builds the file, shows what is in it, and refuses to serve an empty file.

```bash
mkdir -p /tmp/k && grep -v 'root@' /root/.ssh/authorized_keys > /tmp/k/k; N=$(wc -l < /tmp/k/k); echo "keys in file: $N"; cut -d' ' -f1,3 /tmp/k/k; if [ "$N" -gt 0 ]; then cd /tmp/k && timeout 300 python3 -m http.server **** --bind 10.10.50.10; else echo "EMPTY FILE: not serving."; fi
```

Expected: a key count, one line per key showing its type and label, then a line saying it is serving. Observed: two keys, the desktop and the laptop.

Where: R730 console, as root.

```bash
wget 10.10.50.10:****/k
```

```bash
cat k >> /root/.ssh/authorized_keys
```

Where: R320, as root. Stop the file server with Ctrl+C, then clean up.

```bash
rm -rf /tmp/k
```

Where: laptop, PowerShell.

```powershell
ssh root@10.10.50.11
```

Observed: logged in with no password prompt.

### A.6 Make the new address permanent

The edit block checks the machine name first, backs up both files, makes the changes, and checks its own work. It applies nothing.

Where: R730, over SSH.

```bash
if [ "$(hostname)" = "steelbyte-hv01" ]; then [ -f /root/interfaces.bak ] || cp /etc/network/interfaces /root/interfaces.bak; [ -f /root/hosts.bak ] || cp /etc/hosts /root/hosts.bak; sed -i -e 's/192.168.0.10/10.10.50.11/' -e 's/gateway 192.168.0.1/gateway 10.10.50.1/' -e 's/ports nic0/ports nic4/' /etc/network/interfaces; sed -i 's/192.168.0.10/10.10.50.11/' /etc/hosts; echo "== interfaces"; grep -e address -e gateway -e ports /etc/network/interfaces; echo "== hosts"; grep 10.10.50.11 /etc/hosts; if grep -q 'address 10.10.50.11/24' /etc/network/interfaces && grep -q 'gateway 10.10.50.1$' /etc/network/interfaces && grep -q 'bridge-ports nic4' /etc/network/interfaces && grep -q '^10.10.50.11' /etc/hosts; then echo "EDIT OK"; else echo "EDIT WRONG: do not apply"; fi; else echo "WRONG MACHINE: this is $(hostname). Nothing was changed."; fi
```

Expected and observed: the three lines below, one hosts line with the server's name, and EDIT OK.

```
address 10.10.50.11/24
gateway 10.10.50.1
bridge-ports nic4
```

The apply block runs detached, so it finishes even if the SSH session drops. It moves the address from the temporary spot onto the bridge, tests the gateway, and puts both files back by itself if the test fails.

```bash
nohup sh -c 'ip addr del 10.10.50.11/24 dev nic4; ifreload -a; sleep 4; if ping -c 2 -W 1 10.10.50.1 >/dev/null 2>&1; then echo APPLY-OK; else cp /root/interfaces.bak /etc/network/interfaces; cp /root/hosts.bak /etc/hosts; ifreload -a; ip addr add 10.10.50.11/24 dev nic4; ip route replace default via 10.10.50.1; echo APPLY-FAILED-RESTORED; fi' > /root/readdress.log 2>&1 & sleep 12; cat /root/readdress.log; ip -br addr show vmbr0
```

Expected and observed: APPLY-OK, and vmbr0 UP with 10.10.50.11/24.

### A.7 Collect the facts for everything that follows

One read-only block gathered the firewall rules, the controllers, the disks, the storage, the guests, and the label data of both fiber optics.

Where: R730, over SSH.

```bash
echo "== version"; pveversion; echo "== firewall local network"; pve-firewall localnet 2>&1 | head -8; echo "== cluster.fw"; cat /etc/pve/firewall/cluster.fw 2>/dev/null || echo "none"; echo "== host.fw"; cat /etc/pve/nodes/$(hostname)/host.fw 2>/dev/null || echo "none"; echo "== controllers"; lspci | grep -iE 'raid|sas|fibre|ethernet'; echo "== disks"; lsblk -d -o NAME,SIZE,MODEL,TRAN,ROTA; echo "== zfs"; zpool status 2>&1 | head -30; echo "== storage"; pvesm status; echo "== guests"; qm list; pct list; for n in nic4 nic5; do echo "== optic in $n"; ethtool -m $n 2>&1 | grep -iE 'identifier|transceiver type|vendor name|vendor pn|wavelength|optical power|not supported|cannot' | head -12; done
```

### A.8 Why the second fiber link stays down

The optic label data from A.7 answered it. The optic in nic4 is a 10G long-reach optic at 1310 nm. The optic in nic5 is a 1G optic at the same wavelength. The switch end of that link is 10G. Same fiber type, different speed, so the link can never come up. It needs one more 10G long-reach optic. None was on hand, so the second link is an open item.

## Part B: Build the ZFS Pool on the R730

### B.1 See every drive the controller holds

The operating system showed eight 1 TB drives and one mirrored volume holding Proxmox. The chassis has sixteen bays. A first check through the controller with smartctl listed sixteen positions, and six of them gave no answer.

Where: R730.

```bash
echo "== partitions"; lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT; echo "== physical drives behind the controller"; smartctl --scan; for i in $(smartctl --scan | grep -o 'megaraid,[0-9]*' | cut -d, -f2); do echo "-- drive id $i"; smartctl -i -d megaraid,$i /dev/sda | grep -E 'Vendor|Product|User Capacity|Rotation'; smartctl -H -d megaraid,$i /dev/sda | grep -iE 'health|result'; done
```

An empty bay and a drive the controller is holding aside look the same from that tool, so the controller's own command line tool was installed. The vendor's site does not allow a direct download from a server, so the file was downloaded on the laptop and copied over.

Where: laptop, PowerShell. The Downloads folder is looked up from Windows, not assumed, and the file is found with a wildcard.

```powershell
$d=(New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path; $f=Get-ChildItem $d -Filter 'PERCCLI*Linux*.tar.gz' | Sort-Object LastWriteTime -Descending | Select-Object -First 1; $f.FullName; scp $f.FullName root@10.10.50.11:/root/
```

Where: R730. The block verifies the file against a checksum before installing anything, then lists every bay. It changes nothing on the drives. The file name and checksum belong to the release that was current that day and are left out here.

```bash
cd /root; F=<downloaded file name>; if [ ! -f "$F" ]; then echo "FILE NOT IN /root: nothing done"; elif ! echo "<published sha256>  $F" | sha256sum -c -; then echo "CHECKSUM MISMATCH: nothing installed"; else tar xzf "$F"; D=$(find /root -maxdepth 3 -name 'perccli*.deb' | head -n1); if [ -z "$D" ]; then echo "NO DEB PACKAGE FOUND"; else dpkg -i "$D"; P=/opt/MegaRAID/perccli/perccli64; if [ -x "$P" ]; then echo "== controller and drives"; $P /c0 show; echo "== foreign configurations"; $P /c0/fall show; else echo "TOOL NOT INSTALLED at $P"; fi; fi; fi
```

Observed, all sixteen bays:

| Bays | Drive | State |
|---|---|---|
| 0 and 2 | Two 1.2 TB drives | Online, mirrored, holding Proxmox |
| 3 to 10 | Eight 1 TB drives | JBOD, passed straight through to the operating system |
| 1 and 11 to 15 | Six 1.2 TB drives pulled from a storage array | Unconfigured good, unsupported, size shown as zero |

No foreign configuration and no failed drives.

The six unsupported drives came out of a storage array that formats its drives with 520-byte sectors. This RAID controller cannot read a drive formatted that way, which is why it reports a size of zero. They can be reformatted to 512-byte sectors with sg_format, but only through a plain host bus adapter, not through this controller. That work is an open item. A ZFS pool can be grown later by adding a second group of drives, so the pool was built on the eight drives that were ready, and it stays one pool.

To be certain which bays hold the six, the locate lights can be blinked.

```bash
for s in 1 11 12 13 14 15; do /opt/MegaRAID/perccli/perccli64 /c0/e32/s$s start locate | grep -E 'Status|Description'; done
```

```bash
for s in 1 11 12 13 14 15; do /opt/MegaRAID/perccli/perccli64 /c0/e32/s$s stop locate | grep -E 'Status|Description'; done
```

### B.2 The pool script, and why its first run refused

The pool is created by scripts/create-zfs-pool-tank.sh. It only runs on the R730, only selects whole disks of the one 1 TB model, refuses any disk with a partition or any signature, refuses unless exactly eight qualify, and uses stable by-id names so the pool does not depend on device letter order.

Where: R730. The checksum of the copied file is verified before it runs.

```bash
cd /root && echo "c7ec81145cd297e4dbb595ec5d368f92475947abbcc452c3f49e4f72f4fc6f0d  create-zfs-pool-tank.sh" | sha256sum -c - && bash create-zfs-pool-tank.sh
```

Expected: DONE: pool tank is ready. Observed: the script stopped on the first drive and changed nothing.

```
ERROR: /dev/sda has an existing signature. Nothing was changed.
DEVICE OFFSET TYPE UUID LABEL
sda    0x1fe  dos
```

The guard did its job. The drives had been described as empty, and they were not quite: each carried the two-byte marker of a DOS partition table.

### B.3 Inspect the drives, back up, clear the marker, and build

Before clearing anything, one block looked at what was really on the drives. For each of the eight it counted partitions, partition table entries in use, non-zero bytes in the first sector, non-zero bytes in the rest of the first MiB, and non-zero bytes in four 1 MiB samples across the drive (quarter, middle, three-quarter, and end). It printed the first sector of the first drive. If any drive held anything outside its first sector, it stopped. If all eight passed, it saved the first MiB of every drive, cleared the marker, ran the pool script, and added the pool to Proxmox.

The block was tested on scratch drives before it was run: eight clean drives, a restore from the saved first MiB, data just past the first sector, data in the middle, data in the last MiB, a filesystem, a partition entry, and only seven drives. The first test run caught a backup option that this version of the tool does not accept, and the block was corrected before it went to the server.

Where: R730.

```bash
if [ "$(hostname)" != "steelbyte-hv01" ]; then echo "WRONG MACHINE: this is $(hostname). Nothing was changed."; else BK=/root/drive-backup-2026-10-09; NEXT=0; LIST=$(lsblk -dn -o NAME,TYPE,MODEL | awk '$2=="disk" && $3=="MM1000JEFRB" {print $1}'); echo "== sector 0 of the first drive"; dd if=/dev/$(echo $LIST | cut -d" " -f1) bs=512 count=1 status=none | od -A d -t x1z | head -n 40; BAD=0; N=0; for d in $LIST; do N=$((N+1)); SZ=$(( $(blockdev --getsize64 /dev/$d) / 1048576 )); P=$(( $(lsblk -n -o NAME /dev/$d | wc -l) - 1 )); E=$(dd if=/dev/$d bs=1 skip=446 count=64 status=none | od -An -v -tx1 | tr -d ' \n0' | wc -c); S=$(wipefs -i -O TYPE /dev/$d | sort -u | xargs); B=$(dd if=/dev/$d bs=512 count=1 status=none | tr -d '\0' | wc -c); R=$(dd if=/dev/$d bs=512 skip=1 count=2047 status=none | tr -d '\0' | wc -c); X=0; for K in $((SZ/4)) $((SZ/2)) $((SZ*3/4)) $((SZ-1)); do X=$(( X + $(dd if=/dev/$d bs=1M skip=$K count=1 status=none | tr -d '\0' | wc -c) )); done; echo "$d: partitions=$P table-entries-in-use=$E signatures=[$S] sector0-nonzero=$B rest-of-first-MiB-nonzero=$R four-samples-nonzero=$X"; if [ "$P" -ne 0 ] || [ "$E" -ne 0 ] || [ "$R" -ne 0 ] || [ "$X" -ne 0 ]; then BAD=1; fi; if [ -n "$S" ] && [ "$S" != "dos" ]; then BAD=1; fi; done; if [ "$BAD" -ne 0 ] || [ "$N" -ne 8 ]; then echo "STOPPED: $N drives found, or one holds something besides boot code and an empty partition table. Nothing was changed."; else mkdir -p "$BK"; for d in $LIST; do dd if=/dev/$d of="$BK/$d-first-MiB.bin" bs=1M count=1 status=none; done; echo "saved first MiB of each drive to $BK: $(ls "$BK" | wc -l) files"; for d in $LIST; do HOME="$BK" wipefs --all --backup /dev/$d; done; LEFT=0; for d in $LIST; do if [ -n "$(wipefs -i -O TYPE /dev/$d)" ]; then LEFT=1; fi; done; if [ "$LEFT" -ne 0 ]; then echo "STOPPED: a signature is still present after clearing."; else echo "CLEARED: all 8 drives now show no signature"; NEXT=1; fi; fi; if [ "$NEXT" -eq 1 ]; then bash /root/create-zfs-pool-tank.sh && pvesm add zfspool tank --pool tank --content images,rootdir && pvesm status; fi; fi
```

Observed:

- The first sector of each drive held a plain-text record left by a disk wiping tool: a one-pass zero wipe, completed in February 2026, result SUCCESS. That record was the 242 non-zero bytes
- Every drive reported no partitions, no table entries in use, nothing in the rest of the first MiB, and nothing in the four samples
- Eight first-MiB backups were saved to /root/drive-backup-2026-10-09
- The marker, two bytes per drive, was erased from all eight
- The pool script selected eight disks by their stable names and created the pool

```
OK: exactly 8 empty disks selected.
Creating pool tank as raidz2 with ashift=12.
OK: pool tank created.
OK: pool tank is ONLINE.
DONE: pool tank is ready.
```

The pool reported about 5 TB available, and the Proxmox storage list showed tank as active.

RAID-Z2 is the ZFS equivalent of RAID 6. Any two of the eight drives can fail without data loss.

## Part C: Bond the R320 Links and Make the Bridge VLAN-Aware

### C.1 Why this was staged

The R320 had two copper links to the switch. One carried every guest and the host itself. The other was cabled and idle. The goal was one LACP bond carrying both, as a trunk, so more than one VLAN can reach the host.

The first idea was to change both ends at once. Research showed that an LACP mismatch between a host and a switch does not fall back to one working link, so a mistake would have cut off the host and all six guests. The plan became a staged build that proves the bond on the idle link before the live link is touched:

1. Stage 1: create bond0 on the host with only the idle port
2. Stage 2: put the idle switch port into a port channel and confirm LACP forms
3. Stage 3: move the bridge from the live port onto the bond
4. Stage 4: add the old live port to the bond on both ends
5. A separate step: make the bridge VLAN-aware

All host changes are made by scripts/r320-bond.sh. Every stage backs up the interfaces file, checks that the file is in the state it expects and refuses otherwise, applies with ifreload -a, tests the gateway, and puts the old file back by itself if the gateway does not answer. Stage 3 runs detached so it finishes even if the SSH session drops. A monitor and keyboard were on the R320 the whole time as the fallback.

The script was verified by checksum on the server before each use.

```bash
sha256sum /root/r320-bond.sh
```

### C.2 Stage 1 and stage 2: prove LACP on the idle link

Where: R320.

```bash
bash /root/r320-bond.sh stage1
```

This adds the stanza below to the interfaces file and reloads. The live bridge is not touched.

```
auto bond0
iface bond0 inet manual
        bond-slaves nic1
        bond-miimon 100
        bond-mode 802.3ad
        bond-xmit-hash-policy layer2+3
```

Where: switch sw01. Port A is the idle port.

```
configure terminal
interface GigabitEthernet1/0/A
 description R320-nic1-Po1
 switchport trunk native vlan 50
 switchport trunk allowed vlan 50
 switchport mode trunk
 switchport nonegotiate
 channel-group 1 mode active
end
show etherchannel summary
```

Where: R320.

```bash
bash /root/r320-bond.sh check
```

Expected and observed: LACP FORMED with one link in the bundle, and on the switch Po1(SU) with port A flagged (P).

### C.3 Stage 3: move the bridge onto the bond

The stage 3 that was first written also turned on VLAN awareness in the same step. Before it ran, the pitfall research was finished and the two changes were split apart, so stage 3 only moves the bridge.

Where: switch sw01. The port channel must already be forwarding.

```
show spanning-tree interface Port-channel1
```

Expected and observed: VLAN 50 in the forwarding state.

Where: R320.

```bash
bash /root/r320-bond.sh stage3
```

Observed:

```
<       bridge-ports nic0
---
>       bridge-ports bond0
OK: ifreload finished.
DONE stage 3: vmbr0 now runs on bond0 and the gateway answers. Guest ports: 6
RESULT: SUCCESS
```

Where: desktop, PowerShell.

```powershell
'10.10.50.10','10.10.50.100','10.10.50.103','10.10.50.201','10.10.50.202' | ForEach-Object { "$_  " + (Test-Connection $_ -Count 2 -Quiet) }
```

Observed: True for all five.

### C.4 Stage 4: add the second link

Where: switch sw01. Port B is the old live port, now idle because the host took it out of the bridge. It is shut while it is changed.

```
configure terminal
interface GigabitEthernet1/0/B
 shutdown
 description R320-nic0-Po1
 switchport trunk native vlan 50
 switchport trunk allowed vlan 50
 switchport mode trunk
 switchport nonegotiate
 channel-group 1 mode active
 no shutdown
end
show etherchannel summary
```

Expected and observed: port B flagged (D), down, because the host side had not joined yet, and no compatibility error.

Where: R320. The command waits long enough for the script to finish before it prints.

```bash
setsid nohup bash /root/r320-bond.sh stage4 > /root/stage4.out 2>&1 < /dev/null & sleep 50; cat /root/stage4.out
```

```bash
bash /root/r320-bond.sh check
```

Observed: bond0 members nic1 and nic0, LACP FORMED with two links in the bundle, and on the switch both ports flagged (P).

### C.5 Failover test

A bond is only proven when each link has carried the traffic alone.

Where: desktop, PowerShell. Leave this running in its own window.

```powershell
ping -t 10.10.50.100
```

Where: switch sw01. Take the first link down, check, and bring it back. Wait for both ports to show (P) again before doing the same to the second.

```
configure terminal
interface GigabitEthernet1/0/A
 shutdown
end
show etherchannel summary
```

```
configure terminal
interface GigabitEthernet1/0/A
 no shutdown
end
```

Then the same pair of blocks for port B.

Observed: 97 pings sent, 97 received, 0 lost across both link failures. The switch configuration was then saved.

```
write memory
```

### C.6 Make the bridge VLAN-aware

A VLAN-aware bridge carries every VLAN on one bridge, and each guest's network card is given its VLAN tag in the Proxmox settings. It is the cleaner design for a host that will carry more networks later. The choice was whether to switch it on a live bridge the same day, or at the next planned shutdown.

The research found mixed reports about doing it live. The failures all involved guests that already had a VLAN tag on the older style of bridge. No guest had a tag yet, so this was the cleanest moment to do it live, and it was done that day.

Because the workspace used for testing had no kernel with VLAN filtering or bonding, a test machine was built to run the change for real before it touched the server: a virtual machine with a stock kernel that has both, a real two-link LACP bond to a stand-in switch, the R320's own interfaces file as it stood after stage 4, the real ifreload, and three guests attached the way Proxmox attaches them. Results from the test machine:

| Test | Result |
|---|---|
| Run the vlan step with pings going five times a second | Bridge became VLAN-aware, all guest ports stayed attached, at most one lost ping |
| Host and guests afterward | All reach the gateway and each other |
| A guest stopped and started | Reaches the gateway |
| A new guest with tag 150 | No reply until VLAN 150 is allowed on the trunk, then reaches the DMZ gateway, and cannot reach the server network on the same bridge |
| Pull each bond link in turn | No lost pings |
| Manual rollback | VLAN awareness off, file restored, everything reachable |
| Forced failure | The script detected it and rolled back by itself |

Limits of that test: a stock kernel and the upstream release of the network tool with Proxmox's keep-guest-ports default added by hand, not the exact Proxmox packages, and virtual links in place of physical network cards.

Where: R320. A read-only pre-check first. Some network cards cannot hold a filter for every VLAN number, so the card driver and its VLAN filter setting are read, and the two counts confirm no guest has a tag.

```bash
for n in nic0 nic1; do echo "== $n"; ethtool -i $n | grep -E '^(driver|version)'; ethtool -k $n | grep -E 'rx-vlan-filter|rx-vlan-offload'; done; grep -h '^net[0-9]*:' /etc/pve/qemu-server/*.conf /etc/pve/lxc/*.conf | grep -c 'tag='; ls /sys/class/net | grep -c '^vmbr0v'
```

Observed: the VLAN filter is fixed off on both cards, and both counts were 0.

```bash
setsid nohup bash /root/r320-bond.sh vlan > /root/vlan.out 2>&1 < /dev/null & sleep 3; while pgrep -f 'r320-bond.sh vlan' > /dev/null; do sleep 2; done; cat /root/vlan.out
```

Observed:

```
>         bridge-vlan-aware yes
>         bridge-vids 2-4094
OK: ifreload finished.
DONE vlan step: vmbr0 is VLAN-aware, all 6 guest ports are still attached, and the gateway answers.
```

```bash
echo "vlan_filtering=$(cat /sys/class/net/vmbr0/bridge/vlan_filtering)"; bridge vlan show dev vmbr0; bridge vlan show dev bond0 | head -n 3; bash /root/r320-bond.sh check | tail -n 1
```

Observed: vlan_filtering=1, the bridge and the bond both carrying the untagged VLAN, and two links still in the bundle. The five-address check from C.3 returned True for all five.

## Part D: Build the DMZ and Prove It (P-024)

### D.1 Addressing

VLAN 150, network 10.10.150.0/24, gateway 10.10.150.1 on pfSense. The third octet matches the VLAN number like every other network here. It sits apart from the trusted networks and from the isolated lab network, and leaves room above the lab network for later.

### D.2 Switch

The VLAN is added on the port channel interface and not on its member ports. Changing a member port directly can drop it out of the bundle. The word add matters: without it the command replaces the whole allowed list. Port T is the trunk to pfSense.

Where: switch sw01.

```
configure terminal
vlan 150
 name DMZ
exit
interface GigabitEthernet1/0/T
 switchport trunk allowed vlan add 150
interface Port-channel1
 switchport trunk allowed vlan add 150
end
show vlan id 150
show interfaces trunk
show etherchannel summary
```

Observed: VLAN 150 named DMZ and active, allowed and forwarding on both trunks, and both bond links still bundled. Evidence: 01-switch-vlan-trunk-port-channel.png.

### D.3 pfSense VLAN and interface

The VLAN has to exist before an interface can be made from it. Both the VLAN number and its name are entered on the same form: the tag is the number and the description is the name.

1. Interfaces, then Assignments, then the VLANs tab, then Add. Parent Interface is the port that carries every other VLAN. VLAN Tag is 150. Description is DMZ. VLAN Tag Type and VLAN Priority stay at their defaults. Save
2. Interfaces, then Assignments, then the Interface Assignments tab. Choose the new VLAN 150 entry under Available network ports, then Add, then Save. pfSense names every new interface OPT with a number
3. Click the new interface name. Check Enable interface. Description is DMZ, which is what renames it. IPv4 Configuration Type is Static IPv4. IPv6 Configuration Type is None. IPv4 Address is 10.10.150.1 with a 24-bit mask. No upstream gateway. Block private networks and Block bogon networks both stay unchecked, because those two are for WAN-type interfaces. Save, then Apply Changes

Check: Status, then Interfaces. The DMZ block shows up, with its address. Evidence: 02-pfsense-dmz-interface-status.png.

### D.4 pfSense DMZ rules

Firewall, then Rules, then the DMZ tab. Every rule has Source set to DMZ subnets. Order matters, because the first match wins.

| Order | Action | Protocol | Destination | Logged | Purpose |
|---|---|---|---|---|---|
| 1 | Pass | TCP and UDP | DMZ address, the DNS port | No | DNS through the firewall |
| 2 | Pass | ICMP echo request | DMZ address | No | Ping the gateway, for diagnosis |
| 3 | Block | Any | This Firewall (self) | Yes | Nothing else on the firewall itself, on any of its addresses |
| 4 | Block | Any | An alias holding the three private address ranges | Yes | Every internal network |
| 5 | Pass | Any | Any | No | The internet |

Rule 3 is there because rule 5 would otherwise let a DMZ guest reach the firewall's own login page on its public address.

A sixth rule was added above these during Part E. Evidence: 03-pfsense-dmz-firewall-rules.png.

### D.5 DNS for the DMZ

The first escape test showed DNS through the firewall not answering. The DNS Resolver on pfSense was set to listen only on selected interfaces, and the new one was not selected. On Services, then DNS Resolver, then General Settings, the DMZ interface was added to Network Interfaces by holding Ctrl while clicking it, so the existing selections stayed. A plain click would have deselected every other network.

Where: desktop, PowerShell. This confirms DNS for the office network survived the change.

```powershell
Resolve-DnsName deb.debian.org -Type A | Where-Object IPAddress | Select-Object -First 1 Name,IPAddress
```

### D.6 The escape test

A segment that nobody has tried to escape from has not been verified. scripts/dmz-test-guest.sh builds a throwaway container in the DMZ, runs the test from inside it, and removes it afterward. The container has no password and is reached only from the host.

The test has three parts:

1. Traffic that must work: ping the gateway, ping an internet address, a DNS lookup, and two outbound connections
2. Internal services that must not be reachable: a list of management, monitoring, and ticketing services and addresses on the internal networks. Each target is first checked from the R320 itself, and only targets that answer the R320 are counted. A blocked result therefore always means a live service was really blocked
3. The firewall's public address: the container learns it and tries the management and web ports on it

The verdict is PASSED only if nothing leaked and all the allowed traffic worked. If nothing leaked but allowed traffic failed, the verdict is NOT VALID, because a guest with no working network would pass a blocking test for the wrong reason.

Where: R320.

```bash
bash /root/dmz-test-guest.sh create
```

Expected and observed: the container's port on the bridge shows 150 PVID Egress Untagged and nothing else, and the address inside is 10.10.150.50/24.

```bash
bash /root/dmz-test-guest.sh test
```

First run, observed: zero leaks, and one allowed check failed (the DNS lookup), so the verdict was NOT VALID. That led to D.5.

Second run, observed:

```
RESULT: 35 passed, 0 leaks, 0 allowed checks failed, 7 skipped
ESCAPE TEST PASSED: allowed traffic works and no internal target is reachable.
```

The seven skips were services that do not answer the R320 either, so they could not prove anything.

What this proves and what it does not: it tested the listed TCP ports and ping. It did not test every port, and it did not test UDP. The rules block all protocols toward the internal networks, so the same result is expected for anything untested, but that is the rule design and not a measurement.

## Part E: Move VMID 200 Into the DMZ (P-025)

### E.1 What the virtual machine depended on

Moving it as it stood would have broken anything it talks to on the inside, because the DMZ blocks all of that. These were read from the systems before the plan was written:

- It gets its address from pfSense DHCP through a fixed mapping for its network card
- Three inbound port forwards on the firewall point at it
- Its only connection to an internal system is the monitoring agent, which connects out to the monitoring server
- The reverse proxy points at the local machine, the media server's trusted network list names where viewers come from and not where the server is, and its own host firewall allows from anywhere. None of the three needed a change
- The monitoring server registers every agent without a fixed address, so the new address would be accepted
- Devices at home reach it by address from the office network, which is allowed to reach the DMZ
- Two VPN profiles reach it by its old address

One thing was got wrong during this fact-finding and is corrected under Troubleshooting Notes: the media library is not on the virtual machine's disk.

### E.2 pfSense preparation

None of this affects anything that is running.

1. Services, then DHCP Server, then the DMZ tab. Enable the server. Set Deny Unknown Clients to allow known clients from only this interface, so only mapped network cards get an address. Give it a small address pool. Save. Then add a static mapping at the bottom of the page: the virtual machine's network card address, IP address 10.10.150.100, and a hostname. Save and Apply Changes
2. Firewall, then Rules, then the DMZ tab. Add one rule at the top: Pass, TCP, source 10.10.150.100, destination the monitoring server at 10.10.50.202, the agent port only. This is the one pinhole from the DMZ into the server network
3. Firewall, then Aliases. Add 10.10.150.100 to the alias of hosts the admin VPN profile may reach. The old address stays in the alias for now
4. Firewall, then Rules, then the VPN interface tab. Add a pass rule from the alias of full-profile VPN peers to 10.10.150.100

### E.3 The move

scripts/move-vm200-dmz.sh has three actions: precheck, move, and rollback. The move shuts the virtual machine down cleanly before its network card is changed, so the change is never applied to a running guest. It then adds the VLAN tag, starts the machine, and waits for it to answer at its DMZ address. That check is made from the DMZ test container, because the R320 itself is not allowed to reach the DMZ. If the machine does not answer in time, the script removes the tag and restarts it on the server network by itself. The port forwards are not touched until the script reports success, so that rollback is complete.

Where: R320.

```bash
bash /root/move-vm200-dmz.sh precheck
```

Expected and observed: PRECHECK PASSED.

```bash
bash /root/move-vm200-dmz.sh move
```

Observed:

```
OK: saved the VM settings to /root/vm200-dmz-backup-2026-10-09
Shutting down VM 200 cleanly (up to 300 seconds).
OK: VM 200 is stopped.
OK: net0 is now: virtio=<network card address>,bridge=vmbr0,firewall=1,tag=150
VM 200 started. Waiting up to 240 seconds for it to answer at 10.10.150.100 port ****.
fwpr200p0         150 PVID Egress Untagged
DONE move: VM 200 answers at 10.10.150.100 in the DMZ.
```

From shutdown to answering in the DMZ took under two minutes. Evidence: 05-vm200-move-output.png.

### E.4 Port forwards

Firewall, then NAT, then the Port Forward tab. On each of the three rules, change Redirect target IP from the old address to 10.10.150.100 and Save. Apply Changes after the third. The firewall rules linked to the forwards update by themselves.

### E.5 Verification

Where: desktop, PowerShell.

```powershell
Test-NetConnection 10.10.150.100 -Port **** | Select-Object ComputerName,TcpTestSucceeded
```

Observed: True.

From a phone with Wi-Fi off and the VPN off, the public address played a movie. With Wi-Fi on, the new internal address worked.

Where: the monitoring server.

```bash
sudo /var/ossec/bin/agent_control -l | grep -i 'RIP'
```

Observed: the agent for VMID 200 listed as Active. Evidence: 07-wazuh-agent-active.png.

Where: VMID 200, reached by SSH at its new address. The six targets are the monitoring pinhole, then five things that must be blocked.

```bash
for t in 10.10.50.202:**** 10.10.50.10:**** 10.10.50.10:**** 10.10.50.201:**** 10.10.50.202:**** 10.10.150.1:****; do timeout 4 bash -c "exec 3<>/dev/tcp/${t%%:*}/${t##*:}" 2>/dev/null && echo "OPEN    $t" || echo "blocked $t"; done
```

Observed: OPEN for the monitoring agent port only, blocked for the other five. Evidence: 06-vm200-pinhole-check.png.

Where: R320.

```bash
bash /root/dmz-test-guest.sh test
```

Observed:

```
RESULT: 31 passed, 0 leaks, 0 allowed checks failed, 11 skipped
ESCAPE TEST PASSED: allowed traffic works and no internal target is reachable.
```

The extra skips are the targets at the virtual machine's old address, which no longer exist there. The run also shows the pinhole is tight: the agent port on the monitoring server is open for VMID 200 and blocked for the test container sitting next to it. Evidence: 04-escape-test-passed.png.

The switch configuration was saved again after the DMZ changes.

### E.6 Client changes

- Each device at home that uses the media server by address was pointed at the new address
- Each VPN profile that names specific networks had the new address added to its allowed list. A profile that only lists the old server network never sends traffic for the new address into the tunnel

### E.7 Rollback

Where: R320.

```bash
bash /root/move-vm200-dmz.sh rollback
```

Then set the three port forwards back to the old address.

## Part F: Secure Boot Certificates and Updates on VMID 200

### F.1 Why the certificates came first

When the virtual machine started in Part E, Proxmox warned that its EFI disk held only the 2011 Secure Boot certificates. The machine runs with Secure Boot on. A future boot loader update for the guest may be signed only with the 2023 certificate, and a machine without that certificate would refuse to boot it. Enrolling first removes that risk before the updates run.

The procedure is the one in the Proxmox manual and in a Proxmox staff forum reply: shut the machine down, enroll, start. The machine must be off. A snapshot is taken first, and it covers both the enrollment and the updates.

### F.2 Snapshot, enroll, start

Each part of the line only runs if the part before it succeeded, so a failed snapshot means nothing else happens. The last part waits for the media server to answer, checked from the DMZ test container.

Where: R320.

```bash
qm shutdown 200 --timeout 300 && qm snapshot 200 pre_efi_updates_20261009 --description "Before EFI cert enroll and apt updates" && qm enroll-efi-keys 200 && qm config 200 | grep '^efidisk0' && qm start 200 && echo "STARTED, waiting for Jellyfin" && for i in $(seq 1 36); do pct exec 9150 -- timeout 4 bash -c 'exec 3<>/dev/tcp/10.10.150.100/****' 2>/dev/null && { echo "JELLYFIN IS UP"; break; }; sleep 5; done
```

Expected and observed: the EFI disk line ends with the marker for the full 2023 set, then JELLYFIN IS UP.

If the machine had not come back, the rollback was:

```bash
qm stop 200; qm rollback 200 pre_efi_updates_20261009 && qm start 200
```

### F.3 Updates

The first attempt stopped before upgrading anything. The reverse proxy's package repository was returning an HTTP 402 error to everyone that day, which made the package list refresh exit with an error, and the command was written to stop on any error. The other package lists had refreshed normally, so the command was rewritten to carry on without that one repository. Existing configuration files are kept where a package ships a new one.

Where: VMID 200.

```bash
sudo apt-get update 2>&1 | grep -E '^(E|W):' ; apt list --upgradable 2>/dev/null | tail -n +2 | awk -F/ '{print $1}' | paste -sd' ' && sudo env NEEDRESTART_MODE=a DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold upgrade; echo "apt exit: $?"; [ -f /var/run/reboot-required ] && echo "REBOOT NEEDED" || echo "no reboot needed"
```

Observed: apt exit: 0 and REBOOT NEEDED.

```bash
sudo reboot
```

```bash
systemctl is-active jellyfin caddy crowdsec crowdsec-firewall-bouncer wazuh-agent | paste -sd' '; mokutil --sb-state 2>/dev/null; uname -r
```

Observed: active five times, and SecureBoot enabled. A movie played from the phone over the public address after the reboot. Evidence: 08-vm200-updates-and-services.png.

Some packages were held back by the distribution's phased rollout and will install on a later run.

## Part G: Rewrite the R730 Firewall and Turn It Back On

This part and the two after it were done on October 10.

### G.1 Why the old rules locked everything out

At the end of Part A the R730's Proxmox firewall was only stopped. Its two rule files still allowed the old network and nothing else, and the service starts at boot. One reboot or power cut would have made the server unreachable from every machine.

The two files were run through Proxmox's own firewall compiler on a test system to see why the server had been unreachable even from its own network. The compiled result puts the host rules first, then the host file's final drop rule, and only after that the built-in rules that allow the local network to reach the management ports. The final drop wins. The built-in management access is never reached.

The same testing found a second thing: Proxmox silently skips a rule line it cannot parse. With a final drop in place, one typing mistake in an allow rule locks that machine out with no error shown.

### G.2 The decision

Which machines may reach the R730's SSH and web interface. Two options were laid out: named machines only, or the whole office network. The office network was chosen for now, because the laptop gets its address by lease and would lock itself out the day the lease changed. The R320 is on the list because Part H copies the media library to the R730 over SSH. Two remote access clients are on the list by address.

Blocked in both options: the DMZ, the other servers on 10.10.50.0/24, the guest and camera networks, and the old network.

### G.3 The new rule files

`/etc/pve/firewall/cluster.fw`

```
[OPTIONS]

enable: 1
policy_forward: DROP

[RULES]

IN ACCEPT -p icmp -log nolog
```

`/etc/pve/nodes/steelbyte-hv01/host.fw`, with one pair of lines for each allowed source:

```
[OPTIONS]

log_level_in: info
tcp_flags_log_level: info

[RULES]

IN ACCEPT -p icmp -log nolog # Ping
IN ACCEPT -source 10.10.65.0/24 -p tcp -dport **** -log info # SSH from the office network
IN ACCEPT -source 10.10.65.0/24 -p tcp -dport **** -log info # Web UI from the office network
IN ACCEPT -source 10.10.50.10 -p tcp -dport **** -log info # SSH from the R320
IN ACCEPT -source 10.10.50.10 -p tcp -dport **** -log info # Web UI from the R320
IN DROP -log info # Log inbound drops
```

The ping rule moved into the host file, above the drop. In the cluster file it sits below the host drop and never matches, which is why ping had failed. The rules for the old network are gone. The design is the same as before: explicit allows, logging on, and a final logged drop.

### G.4 Look first, and the web interface

Where: R730, as root. Read-only.

```bash
bash /root/r730-firewall.sh show
```

This answered an open question from Part D. During the escape test the R730's web interface had not answered the R320 although its SSH did, with the firewall stopped. The last section of the output showed why: the web interface service was told to listen on one address only, and it was the server's old address.

```
LISTEN_IP="192.168.0.10"
```

Where: R730, as root. Back up the settings file, set the new address, restart the web interface service, and check what is listening.

```bash
cp -p /etc/default/pveproxy /root/pveproxy.default.bak-2026-10-10 && sed -i 's/^LISTEN_IP=.*/LISTEN_IP="10.10.50.11"/' /etc/default/pveproxy && systemctl restart pveproxy && ss -tlnH | awk '{print $4}' | grep '10.10.50.11'
```

Observed: the web interface listening on 10.10.50.11.

### G.5 Apply, with a timer

Where: R730, as root.

```bash
bash /root/r730-firewall.sh apply office
```

What the script does, in order:

1. Refuses to run on any machine but the R730
2. Backs up both rule files
3. Writes the new files and shows the differences
4. Has Proxmox compile them, and checks that an allow rule for every source and both ports is in the compiled result, plus the final drop. If anything is missing it restores the old files and starts nothing
5. Starts the firewall and arms a five-minute timer
6. Waits for `confirm` to be run from a new login. If that does not happen, the timer stops the firewall and restores the old files by itself

Step 4 exists because of the silent skipping found in G.1. Step 6 insists on a new login because a window that was already open proves nothing: established connections are always allowed. The script compares the start time of the login session with the firewall start and refuses `confirm` from an older one.

Where: the desktop, in a new terminal window.

```
ssh root@10.10.50.11 "bash /root/r730-firewall.sh confirm"
```

Observed: `CONFIRMED: a new login got through the new rules. The firewall stays on and the timer is cancelled.`

### G.6 Verify from the places that matter

Where: the desktop (PowerShell). Both must succeed.

```powershell
Test-NetConnection 10.10.50.11 -Port **** | Select-Object ComputerName,TcpTestSucceeded
```

Where: R320. Both must succeed.

```bash
ping -c 2 10.10.50.11; timeout 4 bash -c '</dev/tcp/10.10.50.11/****' && echo "R320 SSH port: open" || echo "R320 SSH port: no answer"
```

Where: R320, from the DMZ test container. This must not get in.

```bash
pct exec 9150 -- timeout 4 bash -c '</dev/tcp/10.10.50.11/****' && echo "LEAK: DMZ reached the R730" || echo "blocked from the DMZ"
```

Where: VMID 202, another server on the same network. This must not get in.

```bash
timeout 4 bash -c '</dev/tcp/10.10.50.11/****' && echo "LEAK: a neighbor server reached the R730" || echo "blocked from a neighbor server"
```

Observed: all four as expected.

### G.7 Reboot test

The point of this part is that a reboot no longer locks the server out, so it was proven once, on purpose, with the monitor on.

Where: R730.

```bash
reboot
```

After the server is back. Where: the desktop.

```
ssh root@10.10.50.11 "pve-firewall status; zpool status -x; ip -br addr show vmbr0"
```

Observed: `Status: enabled/running`, `all pools are healthy`, `vmbr0 UP 10.10.50.11/24`, the web interface reachable from the desktop, and the R320's backup key still accepted.

The first attempt at this test did not go this way. See "Locked out by the reboot test" under Issues.

## Part H: Back Up the Media Library to the R730

### H.1 Why the backup came before the move

Part I moves 717 GB of media between two places on the same pool. Before that, a full copy has to exist on a different machine, and it has to be proven complete, not assumed.

### H.2 Facts

Where: R320, as root. Read-only.

```bash
bash /root/p026-media-dataset.sh facts
```

Observed: the library is 717 GB in 659 entries, in a plain folder at `/mnt/pve/ripshare` on the R320's root dataset. A Proxmox directory mapping named `movieshare` points at `/mnt/pve/ripshare/movies` and VMID 200 is the only guest that uses it. The pool has 14.7 TB free.

### H.3 A place on the R730, and a key that can do one thing

Where: R730, as root. The dataset gets ACL and extended attribute support, because the copy preserves both. In testing, the copy failed on a target without them.

```bash
zfs create -p -o acltype=posixacl -o xattr=sa tank/backup/ripshare
```

Where: R320, as root. A key used for this backup and nothing else. The second command prints the public half, which is safe to show.

```bash
ssh-keygen -t ed25519 -N '' -C 'r320-library-backup' -f /root/.ssh/id_ed25519_r730backup
```

```bash
cat /root/.ssh/id_ed25519_r730backup.pub
```

Where: R730, as root. The public key is added with a restriction in front of it, so the key can only write files into the one backup folder. It cannot open a shell, read anything, or write anywhere else.

```
command="/usr/bin/rrsync -wo /tank/backup/ripshare",restrict ssh-ed25519 ******** r320-library-backup
```

### H.4 Copy, then prove it

Where: R320, as root. The copy runs detached and logs to a file, so it survives a dropped session.

```bash
bash /root/p026-media-dataset.sh backup
```

```bash
bash /root/p026-media-dataset.sh status
```

```bash
bash /root/p026-media-dataset.sh backup-verify
```

The verify step compares names, sizes, times, and owners of every entry on both sides and reports any difference.

Observed: the copy ran at about 115 MB per second and finished in under two hours. `BACKUP VERIFIED: the copy on 10.10.50.11 matches /mnt/pve/ripshare.`

### H.5 A snapshot of the verified copy

Where: R730, as root. A later backup run mirrors deletions. The snapshot keeps the verified state no matter what a later run does.

```bash
zfs snapshot tank/backup/ripshare@before-p026
```

### H.6 Related work the same day

The rest of the R320, every guest and the host configuration, was also backed up to the R730 the same day as a stopgap until a backup server is built. It used its own dataset and its own restricted key and was verified by checksum. A one-time timer reruns both backups unattended. That work is outside Phase 7 and is not documented further here.

## Part I: Move the Media Library to Its Own Dataset (P-026)

### I.1 What was wrong, and the design

The library was a plain folder on the hypervisor's root dataset, shared into the one guest that answers the internet. Nothing limited its size. A runaway process in that guest, or an attacker in it, could fill the root filesystem of the hypervisor and take every other guest down with it.

The fix is a ZFS dataset of its own with a size limit, mounted at the same path. Because the path does not change, nothing inside the guest changes and the Proxmox directory mapping is not touched.

Three details of the design:

- The quota is 4 TB, set from the facts in H.2
- The record size is 1 MiB, which suits large files read in order. It only applies to files written after it is set, so the copy is the one cheap moment to set it
- After the swap, the empty folder underneath the mount point is made unchangeable. If the dataset is ever not mounted, nothing can be written into the root filesystem by mistake

### I.2 Tested on a rig first

The script was run on a test machine with a real ZFS pool and a real SSH server before it was run on the R320: 56 checks, all passing at the end. The cases included files added, deleted, renamed, and edited between the first copy and the cutover, a guest that will not shut down, a guest that will not start on the new dataset, a cutover run twice, and a cutover without a verified backup. The testing found two faults in the first draft, the ACL problem in H.3 and a status report that could be wrong for a moment after a job started. Both were fixed before the script reached the server.

### I.3 Create the dataset and make the first copy

Where: R320, as root. The guest keeps running. The copy runs detached.

```bash
QUOTA=4T bash /root/p026-media-dataset.sh prepare
```

```bash
bash /root/p026-media-dataset.sh status
```

Observed: started 13:50, finished 16:41, 695 GB used on the new dataset.

```
backup: finished
prepare: finished
backup: VERIFIED
NAME             USED  AVAIL  QUOTA  MOUNTPOINT
rpool/ripshare   695G  3.32T     4T  /mnt/pve/ripshare-new
```

### I.4 Cutover

This is the only step with downtime. The script refuses to run unless the backup is verified and the first copy has finished.

Where: R320, as root.

```bash
bash /root/p026-media-dataset.sh cutover
```

What it does, in order: shuts the guest down cleanly, copies only what changed since the first copy, compares the two copies, renames the old folder, mounts the dataset at the old path, counts the entries, and starts the guest. If any step after the shutdown fails, it puts the old folder back and starts the guest on it.

Observed:

```
2026-10-10 20:41:41 Shutting down VM 200 cleanly (up to 300 seconds).
2026-10-10 20:41:56 OK: VM 200 is stopped. Copying what changed since the first copy.
2026-10-10 20:41:57 OK: the copy matches the source (659 entries).
2026-10-10 20:41:58 OK: rpool/ripshare is mounted at /mnt/pve/ripshare with 659 entries.
2026-10-10 20:42:01 DONE cutover: VM 200 started on the new dataset. The old folder is kept at /mnt/pve/ripshare-old.
```

The guest was off for twenty seconds.

### I.5 Verify

Where: R320, as root.

```bash
zfs list -o name,used,avail,quota,mountpoint rpool/ripshare; df -h /mnt/pve/ripshare | tail -n 1; findmnt -n -o SOURCE --target /mnt/pve/ripshare; ls -d /mnt/pve/ripshare*; qm status 200
```

Observed: the dataset mounted at `/mnt/pve/ripshare` with its quota, the old folder present as `ripshare-old`, the guest running.

Where: VMID 200.

```bash
df -h | grep -i -E 'movie|rip|virtiofs'; systemctl is-active jellyfin caddy wazuh-agent crowdsec suricata
```

Observed: the shared folder mounted and now showing the 4 TB limit, and every service active.

### I.6 A guard so the guest never starts on an empty folder

A media server treats files that vanish from a library folder as removed. If the guest ever started while the dataset was not mounted, it would see an empty folder, and a library scan could drop every title from its database.

Proxmox can run a script before a guest starts and cancel the start if the script fails. The guard script checks one thing, that the dataset is mounted at the library path, and refuses the start if it is not.

The hypervisor's `local` storage did not accept hook scripts yet. The install block reads the storage's current content types and adds one, so nothing already allowed is dropped.

Where: R320, as root.

```bash
CFG=/etc/pve/storage.cfg; SRC=/root/vm200-media-guard.sh
CUR=$(awk '/^dir: local$/{f=1;next} /^[a-z]+: /{f=0} f&&$1=="content"{print $2}' $CFG); P=$(awk '/^dir: local$/{f=1;next} /^[a-z]+: /{f=0} f&&$1=="path"{print $2}' $CFG)
if [ -z "$CUR" ] || [ -z "$P" ] || [ ! -f $SRC ]; then echo "STOP: could not read storage local, or the guard script is missing. Nothing was changed."
else
  echo "local: path $P, content $CUR"; cp -p $CFG /root/storage.cfg.bak-2026-10-10
  echo "$CUR" | grep -q snippets || pvesm set local --content "$CUR,snippets"
  mkdir -p $P/snippets && cp $SRC $P/snippets/vm200-media-guard.sh && chmod +x $P/snippets/vm200-media-guard.sh && sha256sum $P/snippets/vm200-media-guard.sh
  qm set 200 --hookscript local:snippets/vm200-media-guard.sh
  echo "== check"; pvesm status --content snippets | grep '^local '; qm config 200 | grep hookscript
fi
```

### I.7 Prove the guard, both ways

A guard that has only ever said yes has not been tested. The test shuts the guest down, unmounts the dataset, and tries to start the guest. That start has to be refused, and refused by the guard, not by something else. Then the dataset is mounted again and the guest has to start. If the guest somehow starts without the dataset, the block stops it at once.

Where: R320, as root.

```bash
G=/var/log/vm200-media-guard.log; D=rpool/ripshare; M=/mnt/pve/ripshare
if ! qm config 200 | grep -q '^hookscript: local:snippets/vm200-media-guard.sh'; then echo "STOP: the guard is not set on VM 200. Nothing was changed."
elif [ "$(findmnt -n -o SOURCE --target $M)" != "$D" ]; then echo "STOP: $D is not mounted at $M. Nothing was changed."
elif ! qm shutdown 200 --timeout 300; then echo "STOP: VM 200 did not shut down. Nothing was changed."
elif ! zfs unmount $D; then echo "STOP: could not unmount $D, something is using it. Starting VM 200 again, no test was run."; qm start 200
else
  B=$(grep -c 'start refused' $G 2>/dev/null); B=${B:-0}
  echo "== TEST 1: start with the dataset NOT mounted. A hookscript error below is the expected result."
  qm start 200; A=$(grep -c 'start refused' $G 2>/dev/null); A=${A:-0}
  if qm status 200 | grep -q running; then qm stop 200; T1="FAILED: the VM started without the dataset and was stopped again at once."
  elif [ "$A" -gt "$B" ]; then T1="PASSED: the guard refused the start."
  else T1="FAILED: the VM did not start, but not because of the guard."; fi
  zfs mount $D
  if [ "$(findmnt -n -o SOURCE --target $M)" != "$D" ]; then echo "TEST 1 $T1"; echo "STOP: $D did not mount again. VM 200 is left stopped. Paste this output."
  else
    echo "== TEST 2: start with the dataset mounted."
    qm start 200; sleep 5
    if qm status 200 | grep -q running; then T2="PASSED: VM 200 is running."; else T2="FAILED: VM 200 is not running."; fi
    echo "TEST 1 $T1"; echo "TEST 2 $T2"; echo "== entries: $(find $M -xdev | wc -l), expected 659"; echo "== guard log"; tail -n 3 $G
  fi
fi
```

Observed:

```
== TEST 1: start with the dataset NOT mounted. A hookscript error below is the expected result.
2026-10-10 21:02:48 ERROR: rpool/ripshare is not mounted at /mnt/pve/ripshare (found: rpool/ROOT/pve-1). VM 200 start refused. Fix with: zfs mount rpool/ripshare
hookscript error for 200 on pre-start: command '/var/lib/vz/snippets/vm200-media-guard.sh 200 pre-start' failed: exit code 1
== TEST 2: start with the dataset mounted.
2026-10-10 21:02:51 OK: rpool/ripshare is mounted at /mnt/pve/ripshare. VM 200 may start.
TEST 1 PASSED: the guard refused the start.
TEST 2 PASSED: VM 200 is running.
== entries: 659, expected 659
```

To start the guest anyway in an emergency, remove the hook:

```bash
qm set 200 --delete hookscript
```

### I.8 Rollback

Any time before the old folder is deleted. Where: R320, as root.

```bash
bash /root/p026-media-dataset.sh rollback
```

It shuts the guest down, moves the dataset aside, puts the old folder back at the path, and starts the guest. With the guard installed, remove the hook first, because the guard would refuse a start on the old folder.

## Issues Encountered

### The second fiber link never came up

Symptom: one of the two fiber links stayed down with good light arriving.

Cause: a 1G optic at the R730 end of a 10G link.

Fix: none yet. It needs one more 10G long-reach optic.

### The R730 would not answer on its new address

Symptom: SSH and ping timed out, from the laptop and from a neighbor on the same network.

Wrong turns: the firewall rules on pfSense were blamed first, and then the timing of the commands. Neither was checked before being named. The pfSense rules already allowed the traffic.

Cause: the R730's own Proxmox firewall, still holding rules for the old network.

Fix: stopped for now. The rules must be rewritten before the server reboots.

### A file was served that was never created

Symptom: the R730's download of the key file returned 404, twice.

Cause: the step that started the file server did not check that the file was in the folder.

Fix: the block in A.5 builds the file, prints what is in it, and refuses to serve an empty file.

### The pool script refused to run

Symptom: an existing signature on the first drive.

Cause: a leftover partition table marker on drives that had been described as empty.

Fix: B.3. Inspect, back up the first MiB, clear the marker, then build.

### A test caught a bad option before it reached the server

Symptom: in testing, the block in B.3 stopped on clean scratch drives.

Cause: a form of the backup option that this version of the tool does not accept.

Fix: replaced with the form that works, and every scenario was rerun.

### Output that looked empty

Symptom: after stage 4, the output file printed nothing.

Cause: the file was read before the script had finished.

Fix: none needed. The script's own log showed it had completed. Later commands wait for the script to end before printing.

### The switch's address table emptied for a moment

Symptom: after stage 3, the port channel's address table showed seven entries, then none, then four.

Cause: the old live port went down when the host released it, and a port going down makes spanning tree age out learned addresses quickly. The switch log showed the port channel itself had not changed state. The entries came back as each machine sent traffic.

### DNS did not answer in the DMZ

Symptom: the first escape test was NOT VALID.

Cause: the DNS Resolver listened only on selected interfaces.

Fix: D.5.

### The reverse proxy repository returned an error

Symptom: the package list refresh failed and no updates were installed.

Cause: an outage at the repository's host that day, reported by other users the same morning.

Fix: updates were installed without that repository. The reverse proxy update is an open item.

### The media library was described wrongly

Symptom: during Part E the library was said to be on the virtual machine's own disk. It is not.

Cause: the check looked only for two kinds of network mount. The library is a folder on the R320 itself, shared into the virtual machine through virtiofs.

Effect: none on the move, because the share works the same on any VLAN. It matters for the next plan item, P-026.

### The R730 web interface answered on an address that no longer exists

Symptom: with the firewall stopped, the R730's SSH answered and its web interface did not.

Cause: the web interface service had a setting that binds it to one address, and it still held the server's old address.

Fix: G.4. This closes the open item left by the escape test in Part D.

### Locked out by the reboot test

Symptom: the R730 was rebooted to prove the new firewall rules survive a restart. It came back unreachable. SSH from the desktop timed out.

Cause: the new rules had never been applied. The reboot was started on the belief that G.5 had been run, without anyone having looked at its output. The firewall service starts at boot, so it came up with the old rule files, which allow nothing on the current networks. This was exactly the failure the whole part exists to prevent.

How it was established: at the server's console, the script's log file did not exist and neither did its state folder. The script writes both the moment `apply` starts, so their absence proved it had never run. That was checked before anything was changed.

Fix: at the console, `pve-firewall stop`. Then G.5 properly, with the output read, then G.6, then the reboot test again. It passed.

Lesson: a test that deliberately breaks access is only safe if the step before it has been seen to work. "I ran it" is not the same as output on the screen.

### The backup failed on a target without ACL support

Symptom: on the test rig, the copy to the backup server ended with errors about access control lists.

Cause: the copy preserves ACLs and extended attributes, and the target dataset had been created without support for them.

Fix: the dataset options in H.3. Found on the rig before the real backup.

### The hypervisor's storage did not accept hook scripts

Symptom: the read-only check before installing the guard printed nothing.

Cause: Proxmox only runs a hook script from a storage that has the snippets content type turned on, and the default storage did not.

Fix: I.6. The block reads the content types already set and adds one. Setting the list by hand from memory would have risked dropping one that was in use.

## Open Items

- The old library folder, /mnt/pve/ripshare-old, still holds a second copy on the R320's root dataset. It is kept on purpose for a few days of normal use, then deleted with a guarded command
- The R730 firewall allows the whole office network. It can be narrowed to named machines once the laptop has a reserved address
- The second fiber link to the R730 needs a 10G long-reach optic
- Six 1.2 TB drives need reformatting to 512-byte sectors through a plain host bus adapter, then they join the same pool as a second group
- The reverse proxy package update waits on its repository
- After a few days of normal use: delete the snapshot on VMID 200, remove the DMZ test container, remove the old address from the VPN alias, and delete the old DHCP mapping on the server network
- The office network has an allow-all outbound rule, which would fail a segmentation test, and one rule on that tab has its source and destination reversed
- The backups to the R730 are a stopgap. A backup server with scheduled, pruned, and verified jobs is still to be built
- network-topology.md still shows the R320 switch ports as access ports and the two 10G ports as unused. It needs updating for the port channel, the trunk, and the R730 links
- The R320 has no fiber card yet. Its iDRAC license level is still unknown and needs the setup screen at a reboot
- This work is not yet logged in GLPI

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

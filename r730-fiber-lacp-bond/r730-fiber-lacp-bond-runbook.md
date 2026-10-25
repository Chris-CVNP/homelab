# R730 Fiber LACP Bond Runbook

**Systems:** Dell PowerEdge R730 (Proxmox VE), Cisco Catalyst 3850 core switch
**Plan items:** the R730's second fiber link, an open item from Phase 7, and an LACP bond across both links
**Completed:** October 20, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers, switch port identifiers, and software version numbers are left out on purpose. A switch port is written as a letter, for example Te1/1/A, and a hardware MAC address as XX:XX:XX:XX:XX:XX.

## Purpose

This runbook documents bringing the R730's second 10G fiber link into service and combining both links into one LACP bond, written so another technician could repeat it. The work went in four parts:

- Part A: read the current state and the light levels
- Part B: find and fix a weak link
- Part C: check the network card and test the change on a test machine
- Part D: build the bond in three stages, then prove it

## Final State

The R730 reaches the switch through bond0, an 802.3ad (LACP) bond of nic4 and nic5. On the switch, Te1/1/A and Te1/1/B are Port-channel 2, a trunk with native VLAN 50 and only VLAN 50 allowed. The Proxmox bridge vmbr0 sits on bond0, keeps the address 10.10.50.11/24, and is pinned to the MAC address it had before the change. The bridge is not VLAN-aware.

Both links read healthy light levels in both directions. Each link has carried all traffic alone with no loss, and the bond came back by itself after a reboot. The change is saved on the R730 and in the switch's startup configuration.

## Environment

Host: Dell PowerEdge R730, Proxmox VE, hostname steelbyte-hv01, 10.10.50.11 on VLAN 50. One virtual machine runs on it.

Network card: two-port 10G Emulex OneConnect card in slot 4. Port 1 (the right port, farthest from the logo) is nic4. Port 2 (the left port, closest to the logo) is nic5.

Switch: Cisco Catalyst 3850 with a two-port 10G uplink module, reached with the SSH alias sw01. Te1/1/A runs to nic4 through fiber patch panel port 23. Te1/1/B runs to nic5 through fiber patch panel port 24.

Fiber: single-mode, LC duplex, through the rack's fiber patch panel. Every optic on this path has to be 10GBASE-LR, 1310 nm.

Starting point: nic4 and Te1/1/A carried the R730 as a single link, in access mode on VLAN 50. Te1/1/B was configured the same way and was down, because the optic in nic5 was a 1G part on a 10G link. A 10G LR optic had just been put into nic5.

## Part A: Read the Current State

### A.1 Links, optic, card, and interfaces file

Read-only, apart from turning on nic5 so its link and optic can be read. nic5 carried nothing at this point.

Where: R730, as root.

```bash
ip link set nic5 up; sleep 5; for n in nic4 nic5; do echo "$n carrier=$(cat /sys/class/net/$n/carrier 2>/dev/null || echo down-or-off) speed=$(cat /sys/class/net/$n/speed 2>/dev/null) mac=$(cat /sys/class/net/$n/address)"; done; echo "== driver"; ethtool -i nic5 | sed -n '1,3p'; echo "== nic5 optic"; ethtool -m nic5 2>&1 | grep -iE 'vendor name|vendor pn|wavelength|bit rate|rx power'; echo "== interfaces file"; cat /etc/network/interfaces; echo "== ifupdown2"; dpkg -l ifupdown2 | awk '/^ii/{print $2,$3}'; echo "== guests"; qm list; pct list
```

Observed: both links up at 10000, driver `be2net`, the new optic a 1310 nm LR part, vmbr0 on nic4 at 10.10.50.11/24 with no `hwaddress` line, and ifupdown2 installed.

The optic section printed only alarm thresholds, not live readings. The filter in this command was wrong. A.3 has the correct one.

### A.2 Switch side

Where: switch sw01.

```
show interfaces status | include Te1/1|Po
```

```
show interfaces TenGigabitEthernet1/1/B transceiver
```

```
show etherchannel summary
```

```
show running-config interface TenGigabitEthernet1/1/A
```

```
show running-config interface TenGigabitEthernet1/1/B
```

Observed: both ports `connected` at 10G in access mode on VLAN 50, only Port-channel 1 (the R320) in use, and on Te1/1/B a receive level of **-15.7 dBm**.

### A.3 Light levels from the R730 side

Where: R730, as root.

```bash
for n in nic4 nic5; do echo "== $n"; ethtool -m $n 2>&1 | grep -iE 'laser output power|receiver signal average optical power|laser bias'; done
```

Where: switch sw01.

```
show interfaces TenGigabitEthernet1/1/A transceiver
```

```
show interfaces TenGigabitEthernet1/1/B | include CRC|input errors|output errors
```

Observed:

| Direction | Sent | Received | Lost |
|---|---|---|---|
| Te1/1/A to nic4 | -0.3 dBm | -1.72 dBm | about 1.4 dB |
| nic4 to Te1/1/A | -2.87 dBm | -3.7 dBm | about 0.8 dB |
| Te1/1/B to nic5 | -1.4 dBm | -2.12 dBm | about 0.7 dB |
| nic5 to Te1/1/B | -1.64 dBm | -15.7 dBm | **about 14 dB** |

A 10GBASE-LR optic transmits between -8.2 and +0.5 dBm and is rated to receive down to about -14.5 dBm. The new link was running below that in one direction. No errors had been counted yet, but a link that marginal can drop frames or flap, and a bond member that does that defeats the purpose of the bond.

## Part B: Find and Fix the Weak Link

### B.1 Clean the path

Every connector on the weak path was cleaned with an LC (1.25 mm) cleaner: both ports of the new optic, both ends of the jumper from it to panel port 24, both sides of panel port 24, both ends of the jumper from the panel to Te1/1/B, and both ports of the switch optic. Nothing on the working link was touched.

Where: switch sw01.

```
show interfaces TenGigabitEthernet1/1/B transceiver
```

Observed: -15.9 dBm. Cleaning was not the fix.

### B.2 What changed since the last good reading

On October 9, with the old 1G optic in nic5, the same switch optic through the same panel and cables received -7.8 dBm. That link could not come up because of the speed mismatch, but the light got through about 8 dB stronger than now. The only part changed on this path since then was the optic in nic5. That pointed at the server end, but did not prove it.

### B.3 Rule out the switch end

The optic in Te1/1/B was swapped for a spare 10G optic.

Where: switch sw01.

```
show interfaces status | include Te1/1
```

```
show interfaces TenGigabitEthernet1/1/B transceiver
```

```
show inventory | include Te1/1/B|PID
```

```
show interfaces status err-disabled
```

Observed: receive level -15.5 dBm through a different receiver, so the light was already weak when it arrived and the switch end was not the fault. The port went to `err-disabled` with reason `gbic-invalid`, because the spare is not Cisco-coded. Its laser was off (transmit -36.9 dBm, laser current 0.0 mA) because of that, not because the spare was faulty. See the issues section for why the switch was not changed to accept it.

The original Cisco optic went back in, and the port was cleared.

Where: switch sw01.

```
configure terminal
interface TenGigabitEthernet1/1/B
shutdown
no shutdown
end
```

### B.4 Replace the optic on the R730 end

The new optic in nic5 was replaced with another 10G LR optic of the same model already working in nic4.

Where: R730, as root.

```bash
for n in nic4 nic5; do echo "$n carrier=$(cat /sys/class/net/$n/carrier 2>/dev/null || echo down-or-off) speed=$(cat /sys/class/net/$n/speed 2>/dev/null)"; done; ethtool -m nic5 2>&1 | grep -iE 'vendor name|vendor pn|wavelength|laser output power|receiver signal average optical power' | head -5
```

Where: switch sw01.

```
show interfaces TenGigabitEthernet1/1/B transceiver
```

```
show interfaces status | include Te1/1
```

```
show interfaces TenGigabitEthernet1/1/B | include CRC|input errors|output errors
```

Observed: the switch receives **-1.5 dBm** from nic5, up from -15.9. nic5 transmits -1.41 dBm and receives -1.74 dBm. Both ports `connected`, 0 CRC, 0 input errors. The replaced optic reported its own output as healthy throughout, which is why only the far end's reading could be trusted.

## Part C: Check the Card and Test the Change

### C.1 The card's mode

The vendor's driver guide for these cards states that LACP is not supported when the card is in its multi-channel mode called UMC. That had to be checked before building anything.

Where: R730, as root.

```bash
echo "== Emulex PCI functions"; lspci -nn | grep -i -E 'emulex|oneconnect'; echo "== nic4 and nic5 bus addresses"; for n in nic4 nic5; do echo "$n $(ethtool -i $n | awk '/bus-info/{print $2}')"; done; echo "== be2net kernel messages"; dmesg | grep -i be2net | grep -v -i 'link' | tail -n 20
```

Observed: two network functions, one per port, matching nic4 and nic5. One line in the boot log:

```
be2net 0000:06:00.1: Emulex OneConnect(Skyhawk): PF nPAR port 2
```

The driver source shows that the word in that position comes from the card's firmware and names its multi-channel type, here NIC partitioning, not UMC. The vendor guide says nothing either way about LACP with NIC partitioning, and Dell only rules out teaming two partitions of the same port, which this bond does not do. Since nothing settled it, stage 1 was used to find out on the idle link, where a failure could not affect anything live.

### C.2 Test machine

The script, r730-bond.sh, was adapted from the one used for the R320 bond in Phase 7. It was run on a QEMU test machine: real ifupdown2, the R730's real interfaces file, a guest on the bridge, and a second real Linux bond in its own network namespace standing in for the switch, with the gateway address on a bridge behind it.

The test covered refusals when the switch side was not ready, an automatic put-back when the port channel did not forward, a full run of all three stages, pulling each link, and a simulated reboot.

The first runs found one real problem. When the bridge's only port changes from nic4 to bond0, the bridge takes a new MAC address. The gateway keeps sending replies to the old one, so the host drops off the network until the gateway's ARP entry ages out. Stage 1 now writes a `hwaddress` line that pins vmbr0 to the MAC it already has, so the change is invisible to the gateway.

Later runs showed that after a failed change, the host could keep a wrong gateway entry. That one came from how the stand-in switch was built, but the script now clears the bridge's neighbor entries after moving the bridge and after any put-back, which costs nothing and removes the risk.

The last three runs each passed all 40 checks. Moving the bridge onto the bond lost 0 or 1 of 150 pings sent five times a second.

## Part D: Build the Bond

### D.1 Copy and verify the script

Where: the desktop, PowerShell, after downloading r730-bond.sh.

```powershell
$d=(New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path; $f=Get-ChildItem $d -Filter 'r730-bond*.sh' | Sort-Object LastWriteTime -Descending | Select-Object -First 1; $f.FullName; scp $f.FullName root@10.10.50.11:/root/r730-bond.sh
```

Where: R730, as root.

```bash
sha256sum /root/r730-bond.sh
```

The checksum must match the one recorded for the tested copy.

### D.2 Stage 1: bond with nic5 only

Where: R730, as root.

```bash
bash /root/r730-bond.sh stage1
```

What the script does: refuses unless the interfaces file is in the expected state, backs it up, pins vmbr0 to its current MAC, adds a bond0 stanza with only nic5, applies it, and checks the gateway. If the gateway stops answering, it puts the old file back.

The stanza it adds:

```
auto bond0
iface bond0 inet manual
        bond-slaves nic5
        bond-miimon 100
        bond-mode 802.3ad
        bond-xmit-hash-policy layer2+3
```

Observed:

```
>         hwaddress XX:XX:XX:XX:XX:XX
...
DONE stage 1: bond0 exists with nic5, vmbr0 keeps MAC XX:XX:XX:XX:XX:XX, and the gateway still answers.
```

### D.3 Switch side for Te1/1/B

Where: switch sw01.

```
configure terminal
interface TenGigabitEthernet1/1/B
 shutdown
 switchport trunk native vlan 50
 switchport trunk allowed vlan 50
 switchport mode trunk
 switchport nonegotiate
 channel-group 2 mode active
 no shutdown
end
show etherchannel summary
```

The summary taken immediately after showed `Po2(SD)` with the port `(D)`. That was a reading taken before the link had come back up from the `no shutdown`, not a fault. A minute later:

```
show interfaces status | include Te1/1|Po2
```

Observed: Te1/1/B `connected` as a trunk and Po2 `connected` at 10G.

### D.4 Confirm LACP formed

Where: R730, as root.

```bash
bash /root/r730-bond.sh check
```

Observed: LACP formed, with the switch as the partner. This settled the question from C.1: LACP works on this card in its current mode.

### D.5 Confirm the port channel forwards

Where: switch sw01.

```
show spanning-tree interface Port-channel2
```

Expected: VLAN 50 forwarding.

### D.6 Stage 2: move the bridge onto the bond

Where: R730, as root.

```bash
bash /root/r730-bond.sh stage2
```

What the script does: refuses unless LACP has formed and the gateway answers, backs up the file, changes `bridge-ports nic4` to `bridge-ports bond0`, applies it, takes nic4 down, clears the bridge's neighbor entries, puts back any guest port that left the bridge, and checks the gateway. It runs detached, so it finishes even if the SSH session drops. If the gateway does not answer through the bond, it puts the old file back.

Where: R320.

```bash
ping -c 3 10.10.50.11
```

### D.7 Stage 3: add nic4

The switch side goes first. nic4 is no longer carrying anything at this point.

Where: switch sw01.

```
configure terminal
interface TenGigabitEthernet1/1/A
 shutdown
 switchport trunk native vlan 50
 switchport trunk allowed vlan 50
 switchport mode trunk
 switchport nonegotiate
 channel-group 2 mode active
 no shutdown
end
show etherchannel summary
```

Where: R730, as root.

```bash
bash /root/r730-bond.sh stage3
```

```bash
bash /root/r730-bond.sh check
```

Observed:

```
DONE stage 3: bond0 members are now: nic5 nic4. Run 'check' to confirm both links are in the bundle.
LACP FORMED: partner XX:XX:XX:XX:XX:XX, links in the bundle: 2
```

Where: switch sw01.

```
show etherchannel summary
```

Observed:

```
2      Po2(SU)         LACP      Te1/1/A(P)  Te1/1/B(P)
```

### D.8 Failover test

A bond is only proven when each link has carried the traffic alone.

Where: the desktop, PowerShell, in its own window, left running.

```powershell
ping -t 10.10.50.11
```

Where: switch sw01. Take the first link down, check, and bring it back. Wait for both ports to show (P) again before doing the same to the second.

```
configure terminal
interface TenGigabitEthernet1/1/A
 shutdown
end
show etherchannel summary
```

```
configure terminal
interface TenGigabitEthernet1/1/A
 no shutdown
end
show etherchannel summary
```

Then the same pair of blocks for Te1/1/B.

Observed: no ping lost when either link was taken down or brought back.

### D.9 Save the switch configuration

Where: switch sw01.

```
write memory
```

```
show startup-config | include channel-group 2
```

Observed: two `channel-group 2 mode active` lines.

### D.10 Reboot test

Red Hat lists a known problem where bonds on these Emulex cards do not come up at boot. A bond that only works until the next restart is a lockout waiting to happen, so this was tested on purpose, with the ping from D.8 still running.

Where: R730, as root.

```bash
reboot
```

After it was back:

```bash
uptime -s; grep -E 'Slave Interface|MII Status|Number of ports|Partner Mac' /proc/net/bonding/bond0; ip -br addr show vmbr0; ping -c 3 10.10.50.1
```

```bash
grep -E 'bridge-ports|bond-slaves|hwaddress' /etc/network/interfaces
```

Where: switch sw01.

```
show etherchannel summary
```

Observed: the reboot cost 28 pings, and nothing else in the ping log was lost. After the restart both slaves were up, the bond had 2 ports and the switch as its partner, vmbr0 had 10.10.50.11/24, the gateway answered, and the file held `bridge-ports bond0`, `bond-slaves nic5 nic4`, and the `hwaddress` line. On the switch, Po2(SU) with both ports (P).

### D.11 Rollback

Each stage saved the interfaces file first, in /root/net-backup-2026-10-20. To put back the file from before a stage:

Where: R730, as root.

```bash
bash /root/r730-bond.sh restore 2
```

The number is the stage. The switch side has to be returned to match by hand: the port that should carry the single link goes back to `switchport mode access`, `switchport access vlan 50`, and `no channel-group`.

## Issues

### The new link was up but too weak

Symptom: the switch received -15.7 dBm on Te1/1/B, below the LR receiver's rating, while the link showed connected at 10G.

Cause: the used optic installed in nic5. It reported a healthy output of its own, but about 14 dB less than that reached the far end.

Fix: B.4. The optic was replaced and set aside.

### The first optic reading showed nothing useful

Symptom: the first look at the new optic printed alarm thresholds only.

Cause: the filter in the command matched the threshold lines and not the live readings.

Fix: the filter in A.3.

### The switch rejected a third-party optic

Symptom: Te1/1/B went to `err-disabled` with reason `gbic-invalid` when a spare optic was put in for testing.

Cause: the switch accepts Cisco-coded optics by default.

Fix: the original optic went back in and the port was cleared. Cisco documents two global commands that make the switch accept such optics. They were not used: they change the whole production switch, a forum report describes optics no longer being recognized a week after using them, and the reading taken before the port went down had already answered the test.

### The bridge would have changed its MAC address

Symptom: on the test machine, after the bridge moved onto the bond, the host could not reach the gateway until the gateway's ARP entry aged out.

Cause: with no fixed address, a Linux bridge takes its MAC from its ports. The R730's interfaces file had no `hwaddress` line, so the address would change from nic4's to the bond's.

Fix: stage 1 pins vmbr0 to its current MAC. Found on the test machine before the live change.

### The port channel looked down right after it was configured

Symptom: `show etherchannel summary` showed Po2(SD) and Te1/1/B (D) right after D.3.

Cause: the summary was taken in the seconds after `no shutdown`, before the link was back up.

Fix: none needed. A minute later the port was connected, and LACP had formed.

## Open Items

- Set the faulty optic aside so it does not go back into service
- Add monitoring for the bond. A link that drops out of the bundle leaves the server reachable on the other one, so nothing would be noticed without a check
- Delete /root/net-backup-2026-10-20 on the R730 once the bond has run for a while
- Update network-topology.md to show Te1/1/A and Te1/1/B as Port-channel 2 to the R730
- Log this work in GLPI

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

# R730 Fiber LACP Bond

**Reference:** Homelab infrastructure, follow-up to Phase 7 (the R730's second fiber link). GLPI Change number to be added when logged
**Scope:** Steelbyte homelab, hypervisor uplink redundancy
**Systems:** Dell PowerEdge R730 (Proxmox VE), Cisco Catalyst 3850 core switch
**Completed:** October 20, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers, switch port identifiers, and software version numbers are left out on purpose. Switch ports are written as letters, for example Te1/1/A. Hardware MAC addresses are masked.

## Objectives

- Bring up the R730's second 10G fiber link, which had been down since Phase 7 because the optic on it was the wrong speed
- Prove the new link is healthy from its light levels before trusting it with anything
- Combine both fiber links into one LACP bond, so the R730 stays reachable if either link, optic, or cable fails
- Make the change without ever leaving the R730 with no working path, since its console was only partly in reach
- Prove the result three ways: each link pulled on its own under a running ping, and a full reboot

## Tools Used

- `show interfaces status`, `show interfaces transceiver`, `show etherchannel summary`, `show spanning-tree interface`, `show logging`, `show inventory` (Cisco IOS XE, link state, light levels, port channel state, optic identity)
- `channel-group mode active`, `switchport mode trunk` (LACP port channel on the switch)
- `ethtool -m` and `ethtool -i` (optic readings and driver details on the R730)
- `lspci`, `dmesg` (how the network card presents itself, and what its driver reports)
- `/proc/net/bonding` and the bonding entries under `/sys/class/net` (LACP state on the host)
- `ifreload` (ifupdown2, applying network changes on Proxmox)
- The Linux kernel source for the `be2net` driver (to find out what one line in the boot log meant)
- A QEMU test machine running a real Linux bond against a second real bond acting as the switch
- `bash` script with a pre-check, a backup, a gateway test, and an automatic way back at each stage

## Configuration

### Project Information

- **Type:** Self-assigned infrastructure project, closing an open item from Phase 7
- **Host:** Dell PowerEdge R730, Proxmox VE, 10.10.50.11, one virtual machine running
- **Network card:** two-port 10G Emulex OneConnect card in slot 4, seen by Linux as nic4 and nic5
- **Switch:** Cisco Catalyst 3850, two 10G ports on its uplink module, Te1/1/A and Te1/1/B
- **Path:** single-mode fiber through the rack's fiber patch panel
- **Result:** Port-channel 2 on the switch, bond0 on the R730, LACP, trunk with native VLAN 50 and only VLAN 50 allowed
- **Related:** ../phase-7-dmz-and-r730-bring-up, where the first link and the R320's bond were built

### Why a bond

Since Phase 7 the R730 has had one fiber link to the switch. It holds the backups of the other server, and one optic, one patch cable, or one switch port was all that stood between it and being unreachable. A second link only helps if both are in use at once and either one can carry everything alone. LACP does that, and it is the same arrangement the R320 has used since Phase 7.

### Why it was staged

The R730 is reached over the very link that has to change. Converting that link in one step would cut the server off the moment anything went wrong, and the console was only partly in reach. So the bond was built on the new, idle link first and proven there. The bridge was moved onto it only after that. The old link joined last, when it was no longer carrying anything.

### Summary

The full procedure, with every command, is in the runbook.

The new optic brought the second link up at 10G, and it looked fine. The light levels said otherwise. The switch was receiving -15.7 dBm from the R730, below the -14.5 dBm a 10GBASE-LR receiver is rated for, while the first link read -3.7 dBm. The other direction on the same cables was fine. Cleaning every connector on that path changed nothing. Swapping the optic on the switch end gave the same weak reading through a different receiver, which ruled the switch out. Swapping the optic on the R730 end fixed it at once: -1.5 dBm. The used optic bought for the job reported its own output as healthy, but very little of that light was reaching the far end.

Before building the bond, the network card was checked for a mode that rules out LACP. The vendor's guide says LACP is not supported in its multi-channel mode called UMC. The card was not in UMC, but the driver's boot message showed it in a related mode, NIC partitioning. Reading the driver source confirmed that message comes from the card's own firmware. The vendor guides say nothing about LACP in that mode either way. Rather than guess, the first stage of the plan was used to find out, on the idle link, where a failure could not affect anything live. LACP formed.

The staged script was run on a test machine first, against a real Linux bond standing in for the switch. That testing found a real problem. When the bridge's port changes from a single card to the bond, the bridge takes a new MAC address, and the gateway keeps sending replies to the old one, so the server drops off the network. The script now pins the bridge to the address it already has. The testing also showed that a failed change could leave a stale gateway entry behind, so the script now clears those entries after any change or put-back. The last three test runs each passed all 40 checks, and moving the bridge cost at most one ping in 150 sent five times a second.

On the real server the three stages ran in under ten minutes. Each link was then shut down on the switch in turn under a running ping. Neither cost a ping. The R730 was rebooted and the bond came back by itself with both links. That was worth testing on purpose, because Red Hat lists a known problem with bonds on these Emulex cards not coming up at boot.

Evidence: 01-te-b-light-before.png shows the weak receive level on the new link. 02-optic-swap-light-after.png shows the same link after the R730 optic was replaced. 03-npar-boot-line.png shows the driver line that reports NIC partitioning. 04-stage1-output.png shows stage 1 with the MAC address pinned. 05-etherchannel-both-bundled.png shows Port-channel 2 with both ports bundled. 06-failover-ping.png shows the ping running through both link pulls. 07-after-reboot.png shows the bond, both links, and the gateway after the reboot.

## Steps Taken

The full procedure is in r730-fiber-lacp-bond-runbook.md. The parts were:

1. Read both links, the optic in the new port, the network card, and the current interfaces file, all read-only
2. Measure light in both directions on both links and find the weak direction
3. Clean every connector on the weak path and measure again
4. Swap the optic on the switch end to rule the switch in or out
5. Swap the optic on the R730 end, which fixed it
6. Check the network card's mode against the vendor's LACP restrictions
7. Run the staged script on a test machine, fix what it found, and run it again until it passed every time
8. Stage 1: bond with the new link only, then the switch side, then confirm LACP formed
9. Stage 2: move the bridge onto the bond
10. Stage 3: put the first link into the port channel on the switch, then add it to the bond
11. Pull each link in turn under a running ping
12. Save the switch configuration and reboot the R730

Two things are worth calling out.

The fault was found by measuring, not by replacing parts at random. Reading both ends of both directions showed it was one direction of one link. The last good reading on that path from October 9 pointed at the one part that had changed since. Each swap after that was chosen to answer one question.

The MAC address problem would not have shown up until the moment it cut the server off. It only appeared because the test machine ran the real network tools against a real bond.

## Troubleshooting Notes

Five issues came up. All are written out in the runbook with symptom, cause, and fix. Two are worth reading here.

The new link came up at full speed and still could not be trusted. A link that is up is not the same as a link with margin. The receive level was below the optic's rating, and a link that marginal can drop frames or flap later, which is the opposite of what a bond is for. The optic's own report of its output was the misleading part: it said it was transmitting normally, and the far end disagreed by 14 dB.

A third-party optic put into the switch to test it was rejected and the port was shut down with a gbic-invalid error. Cisco documents two global commands that make the switch accept such optics. They were not used. They change the whole production switch, a forum report says the optics stopped being recognized a week after using them, and the test had already answered its question with the reading it got before the port went down.

## Current Status

The R730 reaches the switch over two 10G fiber links in one LACP bond. Either link can carry everything alone. The bond came back on its own after a reboot. The switch and the R730 both have the change saved.

Open items:

- The faulty optic is set aside. It should not go back into service
- The bond is not monitored yet. A link that drops out of the bundle would go unnoticed, because the server stays reachable on the other one
- The R730's backups of the network files from before the change are kept on the server for now
- network-topology.md needs the R730 links shown as Port-channel 2
- This work is not yet logged in GLPI

## Portfolio Card

Brought a hypervisor's second 10G single-mode fiber link into service and combined both links into an LACP bond to a Cisco Catalyst 3850 with no loss of reachability during the change. Found that the new link, although up at 10G, was receiving light below the optic's rated sensitivity, located the fault to one direction of one link from transceiver readings at both ends, ruled out the switch side by swapping its optic, and identified a used optic that reported a healthy output while delivering 14 dB less to the far end. Checked the network card's NIC partitioning mode against the vendor's documented LACP restrictions, and confirmed the mode from the driver source. Ran the staged change on a test machine against a real bond first, which found that the bridge's MAC address would change when its port moved to the bond and leave the gateway sending replies to the old address, and fixed it before the live change. Proved the result by pulling each link under a running ping with no loss and by a full reboot.

## AI Use Statement

AI was used through this whole job, and this section records what it did, including what it got wrong.

Where it helped: reading the light levels in both directions and turning them into one swap at a time that each answered a single question. Finding the vendor's LACP restriction for this card before the bond was built, and reading the driver source to find out what the card's boot message meant. Adapting the script from the R320 bond and running it on a test machine until it passed every time, which is how the MAC address problem was found before it could cut the server off.

The decisions are mine. Cleaning before swapping. Not enabling third-party optics on the switch. A trunk with only VLAN 50, to match the R320. Doing the change that evening with the console only partly in reach.

Where it was wrong, because that is the more useful half:

Its first command for the optic readings filtered out the live values and showed only the alarm thresholds, so the first reading of the new optic proved nothing.

It compared the bad link against the good one by naming the good port, and I had to ask whether the problem was on port 3 or port 4.

When I said I had swapped the optic in the switch port and its light went out, it answered with questions about the server side. I had to tell it what I had already said.

It called its own stage 1 "proving the bond on one link" without saying plainly that both links end up in the bond, and I had to point out that bonding the two ports was the whole job.

When I sent the ping log from the failover test and the reboot, it called a 28-second gap unexplained, because it assumed a reboot of this server would take longer. That gap was the reboot.

Two of its test runs failed because of how it had built the stand-in switch, not because of the script. It found that by looking at the state of the test machine, not by assuming.

The pattern is the one in the other projects in this repository. It is good at reading measurements, finding documentation, and testing before anything touches a live machine. It is careless with how it reads what I tell it in the moment. Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- r730-fiber-lacp-bond-runbook.md, the full procedure with every command, the expected output, and what was observed
- scripts/r730-bond.sh, the staged bond script with its pre-checks, backups, gateway tests, and automatic put-back
- screenshots/01-te-b-light-before.png, the weak receive level on the new link
- screenshots/02-optic-swap-light-after.png, the same link after the R730 optic was replaced
- screenshots/03-npar-boot-line.png, the driver line reporting NIC partitioning
- screenshots/04-stage1-output.png, stage 1 with the MAC address pinned
- screenshots/05-etherchannel-both-bundled.png, Port-channel 2 with both ports bundled
- screenshots/06-failover-ping.png, the ping through both link pulls
- screenshots/07-after-reboot.png, the bond and the gateway after the reboot
- ../phase-7-dmz-and-r730-bring-up, where the first link and the R320 bond were built

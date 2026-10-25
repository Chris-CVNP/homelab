# Phase 7: DMZ Segmentation and Media Library Isolation, with the R730 Bring-Up and the R320 Link Bond

**Reference:** Security project Phase 7, plan items P-024, P-025, and P-026. GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, network segmentation and second hypervisor
**Systems:** Dell PowerEdge R320 and R730 (Proxmox VE), Cisco Catalyst 3850, pfSense, Proxmox VMID 200
**Completed:** October 9 and 10, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers, switch port identifiers, and software version numbers are left out on purpose.

## Objectives

- Put the one internet-facing virtual machine on its own network, where a compromise of it cannot reach the hypervisors, the monitoring server, the ticketing system, the switch, or the firewall's management pages
- Prove that isolation by trying to break out of it, and count the result only if the allowed traffic also works
- Give the main hypervisor a bonded, trunked uplink so it can carry more than one network, without taking down the six guests that share its one bridge
- Bring the second hypervisor online over fiber and give it a storage pool, so backups have somewhere to go
- Turn the second hypervisor's own firewall back on with rules for the current networks, and prove it across a reboot
- Back up the media library to the second hypervisor and prove the copy is complete
- Move the media library off the hypervisor's root filesystem onto its own dataset with a size limit, so the internet-facing guest cannot fill the disk every other guest depends on
- Make every risky change with a backup, a check before, a check after, and an automatic way back

## Tools Used

- `show interfaces status`, `show interfaces transceiver`, `show etherchannel summary`, `show interfaces trunk`, `show spanning-tree interface`, `show mac address-table interface` (Cisco IOS XE, link state, light levels, port channel and trunk state)
- `channel-group mode active`, `switchport trunk allowed vlan add` (LACP port channel and trunk membership)
- `ip`, `ifreload`, `bridge vlan show`, `ethtool` (Linux networking on the hypervisors)
- `/proc/net/bonding` and the bonding entries under `/sys/class/net` (LACP state on the host)
- `pve-firewall`, `pvesm`, `qm`, `pct`, `pveam` (Proxmox firewall, storage, virtual machines, containers, templates)
- `qm enroll-efi-keys`, `qm snapshot`, `qm rollback` (Secure Boot certificates and restore points)
- `smartctl` and the RAID controller's command line tool (drive inventory behind a hardware RAID controller)
- `wipefs`, `dd`, `od`, `lsblk`, `blockdev` (inspecting and clearing drive signatures, with a backup)
- `zpool create`, `zpool status`, `zfs list` (ZFS RAID-Z2 pool)
- `zfs create`, `zfs set quota`, `zfs set mountpoint`, `zfs snapshot`, `chattr` (the media dataset, its limit, and the backup snapshot)
- `pve-firewall compile`, `pve-firewall status` (checking that every allow rule survived compiling before the firewall is started)
- `rsync` over SSH with a key restricted by `rrsync` to writing one folder (the backup)
- A Proxmox hook script and the snippets storage type (refusing to start a guest when its data is not mounted)
- pfSense web interface: VLANs, interface assignment, firewall rules, aliases, DHCP static mappings, DNS Resolver, port forwards
- `bash` with `/dev/tcp` and `ping` (the escape test, from inside a container)
- `apt-get`, `mokutil`, `systemctl` (patching and verifying the guest)
- QEMU with a stock kernel (a test machine for the one change that could not be tested any other way)

## Configuration

### Project Information

- **Type:** Self-assigned infrastructure project, Phase 7 of the homelab security plan
- **Hypervisor one:** Dell PowerEdge R320, Proxmox VE, 10.10.50.10, six guests on one bridge
- **Hypervisor two:** Dell PowerEdge R730, Proxmox VE, 10.10.50.11 after this work
- **Switch:** Cisco Catalyst 3850 with a four-port uplink module
- **Firewall:** pfSense, all VLANs tagged on one port
- **New network:** VLAN 150, DMZ, 10.10.150.0/24, gateway 10.10.150.1
- **Guest moved:** VMID 200, the media server with its reverse proxy and intrusion prevention agent, now 10.10.150.100
- **Media library:** 717 GB, moved from a folder on the R320's root dataset to the dataset rpool/ripshare with a 4 TB limit, at the same path
- **Backup target:** the dataset tank/backup on the R730
- **Related:** the network this sits on is documented in ../network-topology.md

### Why a DMZ

One virtual machine in this lab answers the internet. Until this work it sat on the server network next to the hypervisor's management interface, the monitoring server, and the ticketing system. The firewall kept the internet out of everything else, but nothing kept that one machine out of its neighbors. If its media server or reverse proxy were ever exploited, the attacker would have been on the same network as everything worth attacking.

A DMZ fixes the direction that was missing. The machine can still be reached from outside and can still reach the internet. What it can no longer do is start a connection to anything internal, with one exception: its monitoring agent may talk to the monitoring server on one port.

### Why it took a bond and a second server to get there

The DMZ is a second network that has to reach the hypervisor. The hypervisor had one live link carrying one untagged network, so the link had to become a trunk. Changing the only working link on a host with six guests is the riskiest step in the whole project, so the second, idle link was used to build and prove the new arrangement first.

The second server was brought up the same day because I was already in the rack. It matters to this phase because the last Phase 7 item, moving the media library to its own dataset, should not happen until a backup of that library exists, and the R730's new pool is where that backup went.

### Why the media library had to move

The library was a plain folder on the hypervisor's root filesystem, shared into the one guest that answers the internet. Nothing limited its size. The DMZ stops that guest from reaching its neighbors over the network. It did nothing about the guest filling the disk that the hypervisor and every other guest run on. A dataset of its own with a size limit closes that.

### Summary

The work took two days and went in nine parts. The full procedure, with every command, is in the runbook.

The R730 came online over single-mode fiber. The first attempt showed both links down. The switch reported the optics as present, so I read the light levels, which showed light arriving about 15 dB too weak on both links. That pointed at mismatched optics on the server end, and swapping them brought the first link up at 10G. The second link still will not come up, because the optic left for it is a 1G part on a 10G link.

The R730 then would not answer on its new address. The cause was not the network firewall, which I had insisted on, and not the timing of the commands, which was the next guess. The switch had learned the server's address, the neighbor could resolve it, and ping and SSH still got nothing. That pattern means the host is filtering, and its own Proxmox firewall was still running rules for a network that no longer exists.

The R730 got a RAID-Z2 pool across eight 1 TB drives. Six more drives are in the chassis and invisible, because they came from a storage array that formats drives with 520-byte sectors and the RAID controller cannot read them. They will be reformatted through a plain host bus adapter and added to the same pool later.

The R320's two copper links became one LACP port channel. This was staged so the bond was proven on the idle link before the live link was touched, and each stage tested the gateway and put the old configuration back by itself on failure. A failover test pulled each link in turn with a ping running: 97 sent, 97 received.

The bridge was made VLAN-aware on the live system the same day. That was the one change that could not be tested in the workspace the scripts were written in, so a test machine was built with a real two-link LACP bond, my own interfaces file, and guests attached the way Proxmox attaches them, and the change was run there first, including a forced failure to prove the rollback.

The DMZ was built on the switch and the firewall, and a throwaway container was used to try to escape from it. The first run found zero leaks and was still marked not valid, because DNS did not work, and a guest with broken networking would pass a blocking test for the wrong reason. The DNS Resolver was only listening on selected interfaces. With that fixed, the test passed: 35 checks passed, 0 leaks.

VMID 200 was moved by a script that shuts it down, tags its network card, starts it, and waits for it to answer in the DMZ, with an automatic return to the old network if it does not. It took under two minutes. The port forwards were repointed only after the script reported success.

The second day started with the R730's firewall, which had been left stopped with rules for a network that no longer exists. The old rule files were run through Proxmox's own compiler on a test system, which showed why even the server's own network had been locked out: the host file's final drop rule is placed ahead of the built-in rules that allow management access. It also showed that Proxmox silently skips a rule it cannot parse. So the script that installs the new rules has Proxmox compile them and checks that every allow rule is in the compiled result before it starts anything, then arms a five-minute timer that puts the old state back unless a new login confirms. The same look at the server found why its web interface had not answered since the address change: the service was still bound to the old address.

The media library, 717 GB, was copied to the R730 with a key that can do nothing but write into one folder, then compared entry by entry against the source, then snapshotted.

The library was then moved to its own dataset. The script had been run on a test rig first, 56 checks, including a guest that will not shut down, a guest that will not start afterward, and files changed between the first copy and the cutover. On the real server the first copy ran with the guest still up. The cutover shut the guest down, copied what had changed, compared both copies, swapped the folder for the dataset at the same path, and started the guest. The guest was off for twenty seconds.

The last piece is a guard. A media server that starts while its library folder is empty can drop every title from its database. Proxmox now runs a check before that guest starts and refuses the start if the dataset is not mounted. It was tested both ways on the real host: the start was refused with the dataset unmounted and allowed with it mounted.

Evidence: 01-switch-vlan-trunk-port-channel.png shows VLAN 150 active on both trunks with both bond links bundled. 02-pfsense-dmz-interface-status.png shows the DMZ interface up with its address. 03-pfsense-dmz-firewall-rules.png shows the ordered rule set. 04-escape-test-passed.png shows the full escape test after the move, ending in PASSED with zero leaks. 05-vm200-move-output.png shows the move script from shutdown to answering in the DMZ. 06-vm200-pinhole-check.png shows that from inside VMID 200 only the monitoring agent connection is open. 07-wazuh-agent-active.png shows the agent reporting from its new address. 08-vm200-updates-and-services.png shows the updates finishing, the services active after the reboot, and Secure Boot enabled. 09-r730-firewall-confirmed.png shows the compile check passing and the confirm from a new login. 10-r730-reboot-test.png shows the firewall running by itself after a reboot with the pool healthy. 11-library-backup-verified.png shows the copy on the R730 matching the source. 12-library-cutover.png shows the cutover from shutdown to start and the dataset mounted with its limit. 13-start-guard-test.png shows the start refused without the dataset and allowed with it.

## Steps Taken

The full procedure is in phase-7-dmz-and-r730-bring-up-runbook.md. The parts were:

1. Enable the two 10G switch ports, read the light levels, and correct the optics on the server end
2. Bring up the fiber ports on the R730, give it a temporary address, and find the host firewall that was dropping everything
3. Hand the client public keys to the R730 and make its new address permanent, with an automatic restore if the gateway did not answer
4. Inventory every drive bay through the RAID controller's own tool
5. Inspect the eight usable drives, back up the first MiB of each, clear a leftover marker, and create the RAID-Z2 pool
6. Create a bond on the R320 with only the idle port and prove LACP against the switch
7. Move the bridge onto the bond, then add the second link on both ends
8. Failover test with each link pulled in turn
9. Test the VLAN-aware change on a purpose-built test machine, then run it on the live bridge
10. Create VLAN 150 on the switch and add it to both trunks
11. Create the VLAN, the interface, and the ordered rule set on pfSense
12. Build a container in the DMZ and run the escape test
13. Prepare DHCP, the monitoring pinhole, and the VPN rules for the new address
14. Move VMID 200, repoint the three port forwards, and verify from outside, from inside, and from the monitoring server
15. Run the escape test again with VMID 200 in the DMZ
16. Snapshot VMID 200, enroll the 2023 Secure Boot certificates, and install updates
17. Find why the old R730 firewall rules blocked everything, and correct the address its web interface listens on
18. Install new firewall rules with a compile check and a timed automatic revert, confirm from a new login, and prove them across a reboot
19. Create a backup dataset on the R730 and a key restricted to writing into it
20. Copy the media library to the R730, compare it against the source, and snapshot it
21. Create the media dataset with its limit and make the first copy while the guest runs
22. Cut over: stop the guest, copy the changes, compare, swap at the same path, start the guest
23. Install a start guard for the guest and test it with the dataset unmounted and mounted

Three things are worth calling out.

The escape test checks each internal target from the hypervisor first and only counts targets that are alive. Without that, a blocked result against a service that was simply switched off would look like a pass. It also refuses to call the result a pass if the allowed traffic is not working.

The start guard was tested by making it fail. The test unmounts the dataset and tries to start the guest, and it only counts as a pass if the start is refused by the guard and not by something else. If the guest had started anyway, the test would have stopped it at once.

The staged bond is the part I would point another technician to. The obvious way to do it is to change the host and the switch together and hope. The staged way never has a moment where the only path to the host depends on a change that has not been proven.

## Troubleshooting Notes

Fourteen issues came up. All are written out in the runbook with symptom, cause, and fix. Four are worth reading here.

The R730 answered address resolution and nothing else. I was sure the network firewall was blocking it and said so more than once. Its rules already allowed the traffic. What settled it was evidence from three places at once: the switch had learned the server's address on the right VLAN, a neighbor on the same network could resolve it, and ping still failed. A host that does that is dropping the packets itself. The lesson is the same one this project keeps teaching: name the place the traffic dies from evidence, not from the last thing that was changed.

The pool script refused to run because the drives were not as empty as they had been described. Each carried a two-byte partition table marker. The right response was not to force past the guard. One block looked at what was actually on every drive first, and found a plain-text record from a disk wiping tool in the first sector and nothing anywhere else. Only then was the first MiB of each drive saved and the marker cleared.

The first escape test found no leaks and still did not pass. DNS was not answering in the DMZ, because the DNS Resolver only listens on interfaces that have been selected for it and a new interface is not selected. If the test had only checked what was blocked, that run would have been reported as a success on a network where nothing worked.

The reboot test locked the R730 out. The test exists to prove that the new firewall rules survive a restart, and the server was rebooted on the belief that the rules had been applied. They had not. Nobody had looked at the output of that step. The firewall came up at boot with the old rules, which is the exact failure this work was meant to prevent. What mattered next was not rushing to fix it. At the console, the script's log file and state folder did not exist, and the script writes both the moment it starts, so that proved the step had never run. Then the firewall was stopped, the step was run with its output read, and the reboot test was repeated and passed. A test that deliberately breaks access is only safe when the step before it has been seen to work.

## Current Status

Phase 7 is complete. All three plan items are done and verified.

The DMZ is in service. VMID 200 runs in it, is reachable from the internet through the same public address as before, and cannot reach the internal networks except for its one monitoring connection. The escape test passed before and after the move.

The media library is on its own dataset with a 4 TB limit, at the same path. A verified copy with a snapshot is on the R730. VMID 200 cannot start unless the dataset is mounted.

The R320 uplink is a two-link LACP trunk and the bridge is VLAN-aware. The switch configuration is saved.

The R730 is reachable, has a pool, and has its firewall on with rules that were proven across a reboot.

Open items:

- The old library folder is still on the R320's root dataset as a second copy. It is kept on purpose for a few days, then deleted
- The R730 firewall allows the whole office network and can be narrowed to named machines once the laptop has a reserved address
- The second fiber link needs a 10G long-reach optic
- Six drives need reformatting to 512-byte sectors before they can join the pool
- The backups to the R730 are a stopgap until a backup server with scheduled and verified jobs is built
- The reverse proxy package update waits on its upstream repository
- The snapshot on VMID 200, the DMZ test container, the old address in the VPN alias, and the old DHCP mapping are all still in place on purpose, to be removed after a few days of normal use
- The escape test covered a list of TCP ports and ping. It did not test UDP or every port
- network-topology.md needs updating for the port channel, the trunk, and the R730 links
- This work is not yet logged in GLPI

## Portfolio Card

Designed and built a DMZ for the one internet-facing service in a segmented home lab, and verified it by attempting to break out of it. Converted a hypervisor's single live uplink to a two-link LACP trunk on a Cisco Catalyst 3850 without an outage to its six guests, by proving the bond on an idle link first and scripting every stage with a pre-check, a gateway test, and an automatic rollback. Verified failover by pulling each link under a running ping with no loss. Made the Proxmox bridge VLAN-aware on a live system after first running the exact change on a purpose-built test machine with a real LACP bond, including a forced failure. Built the pfSense interface and an ordered rule set that allows DNS, the internet, and one monitoring pinhole, and blocks the firewall itself and every private network. Wrote an escape test that only counts targets proven alive from a trusted host and refuses to pass unless allowed traffic also works, which caught a DNS fault that a blocking-only test would have reported as success. Migrated the service with under two minutes of downtime. Separately brought a second hypervisor online over 10G single-mode fiber by diagnosing mismatched optics from received light levels, traced an unreachable host to its own stale firewall rules from switch and neighbor evidence, and built a RAID-Z2 pool after inspecting and backing up drives that a guard had correctly refused. Rewrote that host's firewall after running the old rules through the vendor's own compiler to find why they blocked its own network, and installed the new rules with a compile check, a timed automatic revert, and a confirm that only counts from a new login. Moved a 717 GB media library off the hypervisor's root filesystem onto a size-limited ZFS dataset at the same path with twenty seconds of downtime, after a verified off-host backup made with a write-only restricted key and a script proven on a test rig across 56 checks. Added a pre-start hook that refuses to boot the guest if its data is not mounted, and tested it by making it fail.

## AI Use Statement

AI was used through both days, and this section records what it did, including what it got wrong.

Where it helped: turning a risky one-shot change into a staged one. The staged bond, the split of the VLAN-aware change into its own step, and the scripts with their guards and automatic rollbacks came out of that. Checking claims against vendor documentation and forum posts from the developers before a command was given. Building a real test machine for the one change that could not be tested any other way, which is the reason I was willing to run it on a live bridge. Writing the escape test so that a pass has to be earned. Running my firewall files through the vendor's compiler to show why they locked me out, in place of another theory. Building a rig with a real pool and a real SSH server to run the library move 56 ways before it touched 717 GB.

The decisions are mine. One storage pool, not two. VLAN 150. Making the bridge VLAN-aware that day and not at a later shutdown. Letting the DMZ use the firewall for DNS. Moving the virtual machine that night. Leaving the reformat of the six drives for later so the day could move on. Opening the R730 firewall to the office network for now. The 4 TB limit. Backing up the rest of the R320 while the link was already busy. Doing the cutover and the guard test on a Saturday evening.

Where it was wrong, because that is the more useful half:

It assumed I was installing a network card in the R320 and that the server would have to go down, when I had said neither.

It fixed on the color of the patch panel couplers and told me my fiber was the wrong type. The cables were single-mode the whole time. It then told me to replace an optic that was the correct one.

When the R730 would not answer, it sent me around the problem, then blamed timing, before it had checked anything. I had to tell it to stop guessing and research. The cause it eventually found from evidence was neither of its guesses, and it was not mine either.

It gave me steps that served a file it had never checked existed, twice.

It assumed where my Downloads folder was, and then gave me the laptop's path while I was at the desktop.

It called the eight drives completely empty before looking. The script it had written refused to run on them, which is the only reason that did not matter.

It handed me the stage that moved the live bridge before it had finished researching the pitfalls, and that stage made two changes at once. When I asked whether it had planned, verified, and tested, the honest answer was no. It then split the change and tested it properly.

It told me the media library was on the virtual machine's own disk. It is on the hypervisor, shared in. Its check had only looked for two kinds of mount.

One of its verification commands printed a blank address and looked like a failure. The lookup had worked. The command was reading the wrong record.

On the second day it told me to reboot the R730 to test the new firewall rules without ever having seen the output that would prove the rules had been applied. They had not been. The server came back locked out, which is the one thing that work was supposed to make impossible. I had to tell it to account for what it had and had not done before it gave me another procedure. To its credit it then proved from the missing log file that the step had never run, and did not guess.

It told me to verify a script it had never sent me, and gave me steps for a second one before I had it.

I asked it overnight for plans and told it what I wanted to find when I came back. It wrote the plans into files. I wanted them in front of me, ready to run.

The pattern is the one in the other projects in this repository. It is good at structure, at reading documentation quickly, and at building safety into a change once it is made to. It states causes with confidence before it has evidence, and it fills gaps with assumptions unless it is stopped. Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- phase-7-dmz-and-r730-bring-up-runbook.md, the full procedure with every command, the expected output, and what was observed
- scripts/create-zfs-pool-tank.sh, creates the RAID-Z2 pool with guards on host, drive model, drive count, partitions, and signatures
- scripts/r320-bond.sh, the staged bond and the separate VLAN-aware step, each with a pre-check, a gateway test, and an automatic rollback
- scripts/dmz-test-guest.sh, builds the DMZ test container, runs the escape test, and removes the container. Published copy: the list of internal targets is read from a local file that is not in the repository
- scripts/move-vm200-dmz.sh, the pre-check, the move with its automatic return, and the rollback. Published copy: two site values are read from the same local file
- scripts/dmz-site.conf.example, the format of that local file, with placeholder values
- scripts/r730-firewall.sh, shows the current state, installs the new rules with a compile check and a timed automatic revert, confirms from a new login, and reverts. Published copy: the two management ports are read from a local file that is not in the repository
- scripts/r730-site.conf.example, the format of that local file, with placeholder values
- scripts/p026-media-dataset.sh, the library backup and its verification, the dataset and first copy, the cutover with its automatic put-back, and the rollback. Published copy: the backup server's SSH port is read from the same local file as the DMZ scripts
- scripts/vm200-media-guard.sh, the Proxmox hook script that refuses to start the guest when the media dataset is not mounted
- screenshots/01-switch-vlan-trunk-port-channel.png, VLAN 150 on both trunks and both bond links bundled
- screenshots/02-pfsense-dmz-interface-status.png, the DMZ interface up with its address
- screenshots/03-pfsense-dmz-firewall-rules.png, the ordered DMZ rule set
- screenshots/04-escape-test-passed.png, the escape test after the move
- screenshots/05-vm200-move-output.png, the move script output
- screenshots/06-vm200-pinhole-check.png, only the monitoring connection open from inside the guest
- screenshots/07-wazuh-agent-active.png, the monitoring agent active from the new address
- screenshots/08-vm200-updates-and-services.png, updates applied, services active, Secure Boot enabled
- screenshots/09-r730-firewall-confirmed.png, the compile check and the confirm from a new login
- screenshots/10-r730-reboot-test.png, firewall running and pool healthy after a reboot
- screenshots/11-library-backup-verified.png, the copy on the R730 matching the source
- screenshots/12-library-cutover.png, the cutover output and the dataset mounted with its limit
- screenshots/13-start-guard-test.png, the start refused without the dataset and allowed with it
- ../network-topology.md, the VLAN layout and device inventory this work changes

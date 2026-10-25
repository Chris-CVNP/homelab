# PHP2Shell: Patching the Homelab for CVE-2026-109618 and CVE-2026-109619

**Reference:** GLPI Change, number to be added when logged
**Scope:** Steelbyte homelab, vulnerability management
**Systems:** pfSense firewall (STEELBYTE-FW-01) and the GLPI server, Proxmox VMID 201, 10.10.50.201
**Date:** 22 October 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Software versions are left out on purpose.

## Objectives

- Find out which systems in the homelab run PHP and are affected by the two critical PHP vulnerabilities published on 21 October 2026
- Patch every affected system with the vendor's fixed release
- Make sure the running services are using the fixed code, not only that the fixed packages are installed
- Confirm that the systems not patched really have no PHP on them, by checking rather than assuming
- Check that the firewall's other services came back after the update

## Tools Used

- `dpkg -l` (installed package inventory on the Debian and Ubuntu hosts)
- `systemctl` (which web server is active, and when Apache last started)
- `zgrep` against the dpkg log and the package changelog (when the fixed package was installed, and that it names the CVEs)
- `apache2ctl configtest` (testing the Apache configuration before the restart)
- `pkg info`, `pkg upgrade -n`, `pkg upgrade`, and `pfSense-upgrade -c` (package inventory, dry run, and upgrade on pfSense)
- The pfSense console menu over SSH (option 8, Shell)
- `ssh` from the desktop with key-based login (running the same read-only check on four hosts)
- `ps` (confirming Suricata was running after the firewall reboot)

## Configuration

### Project Information

- **Type:** Self-motivated homelab work. This started from the security news on 21 October 2026, not an assigned ticket.
- **Firewall:** pfSense CE on dedicated hardware, hostname STEELBYTE-FW-01
- **GLPI server:** Debian 13 VM, Proxmox VMID 201, 10.10.50.201 on VLAN 50, Apache with mod_php
- **Host:** Dell PowerEdge R320, Proxmox VE
- **Access:** GLPI is reachable on the LAN and through the VPN only. The pfSense GUI is managed from internal networks only.
- **Related:** the network this sits on is documented in ../network-topology.md

### Summary

On 21 October 2026 the PHP project released emergency fixes for two critical flaws in the PHP engine itself, CVE-2026-109618 and CVE-2026-109619, known together as PHP2Shell. Both are rated 9.2 under CVSS v4.0 and both allow remote code execution without logging in. Details had leaked the day before, and active exploitation attempts were being reported by the day of the release. Because the flaws are in PHP and not in any one application, every web server running an unpatched PHP was exposed regardless of what it served.

The first step was working out what in the homelab runs PHP. From what was already documented, two systems did: the GLPI server, which is a PHP application, and pfSense, whose web GUI is written in PHP. Jellyfin, Caddy, CrowdSec, Wazuh, and Suricata are not PHP applications. That was a starting list, not a result, so the other Linux hosts were checked as well.

The GLPI server was already patched. Its automatic updates had installed the fixed Debian PHP packages at 06:04 that morning, and the package changelog named both CVEs. One thing was left. GLPI runs through Apache with mod_php, which loads PHP inside the Apache processes, and the PHP advisory named mod_php as the highest risk setup. Apache had last started on 17 October, before the update, so it was restarted to make certain the running processes were using the fixed module. The configuration test passed and Apache came back active at 09:23.

pfSense was not patched. Netgate had published fixed PHP packages for the release I run, installed from the command line only. I did this over SSH from the desktop. A copy of the configuration was saved first, then a dry run listed 36 packages to upgrade, including PHP, the WireGuard package, the DNS resolver, the IPsec daemon, and the UPnP daemon. The upgrade was run with Netgate's best practice method, which reinstalls the WireGuard package so it uses the new PHP and then reboots. After the reboot the fixed PHP, the reinstalled WireGuard package, and the new DNS resolver were all in place, and Suricata was running.

The last step was confirming the rest of the homelab. The same read-only package check was run on the Jellyfin and Caddy host (VM 200), the Wazuh server (VM 202), the Proxmox host, and the Ubuntu lab VM (VM 102). None of them has PHP installed.

## Steps Taken

The full procedure is in php2shell-patch-runbook.md, written so another technician could repeat it. The order was:

1. Research the vulnerabilities, the fixed releases, and the vendor guidance for Debian 13 and pfSense
2. Read-only package check on pfSense and on the GLPI server
3. Read-only check of when the fixed GLPI package was installed, when Apache last started, and whether the changelog names the CVEs
4. Save a copy of the pfSense configuration and dry run the package upgrade
5. Test the Apache configuration and restart Apache on the GLPI server
6. Upgrade pfSense with Netgate's best practice method and reboot it
7. Confirm the fixed PHP, the WireGuard package, the DNS resolver, and Suricata on pfSense after the reboot
8. Run the same read-only PHP check on the four remaining Linux hosts

## Troubleshooting Notes

**Installed is not the same as running.** The GLPI server had the fixed packages before I touched it, and a package list alone would have said the job was done. With mod_php, PHP is part of the Apache processes, and those had been running since 17 October. Comparing the package install time against Apache's start time is what showed the restart was still needed. The same thinking is why pfSense was rebooted rather than only having its packages upgraded.

**The su command and the missing path.** Admin work on the GLPI server needs root, and my account there cannot use sudo, so the commands were run through su -c. The first restart attempt failed with apache2ctl: command not found. Run that way, su keeps my own user's command path, which does not include /usr/sbin, where apache2ctl lives on Debian. The fix was the full path, /usr/sbin/apache2ctl. Two other attempts failed at the root password itself. Nothing ran in any of the three, because each command was chained so a failure stops everything after it.

**SSH into pfSense lands in a menu.** Logging into pfSense as the admin account over SSH opens the console menu, not a shell. Option 8 opens the shell. Pressing Enter at the menu with nothing typed closes the session.

## Current Status

Every system in the homelab that runs PHP is patched and running the fixed code.

What is finished and verified:

- The GLPI server has the fixed Debian PHP packages, the changelog names both CVEs, and Apache was restarted onto them at 09:23 after a passing configuration test
- pfSense has the fixed PHP after the full upgrade and reboot
- The WireGuard package was reinstalled, the DNS resolver was upgraded, and Suricata is running on pfSense
- VM 200, VM 202, the Proxmox host, and VM 102 have no PHP installed

What is not yet proven, stated as such:

- **WireGuard has not been tested since the reboot.** Netgate warned that WireGuard can fail to start if it is not using the new PHP. The package reinstalled cleanly, but a connection from the iPhone on cellular is the real proof the tunnel came back

Open items:

- The R730 was not checked, because its address was not on hand during this work
- The two Windows VMs were not part of this check. The package check used here applies only to Debian and Ubuntu
- The copy of the pfSense configuration taken before the upgrade is still on the firewall
- This work still needs to be logged in GLPI as a Change, with the outputs in the runbook as its verification

## Portfolio Card

Responded to a critical, actively exploited vulnerability in the PHP engine (CVE-2026-109618 and CVE-2026-109619) on the day after release. Built the list of affected systems from the documented inventory, then verified it with a read-only package check on every Linux host rather than trusting the list. Found the PHP application server already carried the fixed packages through automatic updates, and recognized that with PHP loaded inside the web server the running service was still on the old code. Confirmed this by comparing package install time against service start time, then restarted the web server after a passing configuration test. Patched the firewall from the command line using the vendor's documented method, with a configuration backup and a dry run of the package changes first, and verified the fixed version and the firewall's dependent services after the reboot. Recorded what remained unproven and which systems were out of scope.

## AI Use Statement

AI was used throughout this work, and this section records what it actually did rather than a general acknowledgment.

Where it helped: researching the vulnerabilities across several sources the morning after release, including the PHP fixed versions, the Debian security advisory, the GLPI project's statement, and Netgate's update procedure. Working out from my documented inventory which of my systems run PHP. Pointing out that the GLPI server's packages being fixed did not mean Apache was running the fixed code. Giving read-only checks and a dry run before each change.

The decisions are mine. So are the standing rules the work followed: read-only fact-finding before any change, a backup and a dry run before the firewall upgrade, checking every host rather than assuming, and stating plainly what has not been proven.

Where it was wrong, because that is the more useful half of this:

It gave me the Apache restart as su -c with apache2ctl by name only. Run that way, the command path does not include /usr/sbin, so the command was not found. It had to be given again with the full path.

When the root password failed, it had me run the same command again rather than first offering a way that did not depend on that password. It also took an extra round to check when Apache last started instead of telling me to restart it in the first place, when a restart was the step that was needed either way.

It said earlier that it would check the other VMs, then moved on to wrapping up without doing it. I had to point that out before the check on the remaining hosts was run.

The pattern matches the other projects in this repository. AI is good at research and at structure, and the specifics still have to be checked against the actual system before anything is changed.

## Files In This Folder

- README.md, this document
- php2shell-patch-runbook.md, the full procedure with the output of each step, rollback, and the issues encountered
- ../network-topology.md, the VLAN layout and VM inventory these systems sit inside

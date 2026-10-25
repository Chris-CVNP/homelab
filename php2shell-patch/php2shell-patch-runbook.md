# PHP2Shell Patch Runbook

**Systems:** pfSense firewall (STEELBYTE-FW-01) and the GLPI server, Proxmox VMID 201, 10.10.50.201
**Also checked:** VM 200, VM 202, VM 102, and the Proxmox host
**Vulnerabilities:** CVE-2026-109618 and CVE-2026-109619 (PHP2Shell)
**Performed:** 22 October 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks are displayed as they appear, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Software versions are left out on purpose.

## Purpose

This runbook documents how the homelab was checked and patched for the two critical PHP vulnerabilities released on 21 October 2026. It is written so another technician could repeat the procedure on the same systems, or follow the same reasoning for the next PHP or web server vulnerability.

## Final State

The GLPI server runs the fixed Debian PHP packages, and Apache has been restarted onto them. pfSense runs Netgate's fixed PHP after a full package upgrade and reboot, with the WireGuard package reinstalled and Suricata running. VM 200, VM 202, VM 102, and the Proxmox host have no PHP installed.

## Environment

pfSense: STEELBYTE-FW-01, pfSense CE, web GUI written in PHP, managed from internal networks only

GLPI server: VM 201 at 10.10.50.201 on VLAN 50, Debian 13, Apache with mod_php, reachable on the LAN and through the VPN only

My account on VM 201 cannot use sudo, so admin work there is done through su -c with the root password

Other Linux hosts: VM 200 (Jellyfin and Caddy, DMZ, 10.10.150.100), VM 202 (Wazuh, 10.10.50.202), VM 102 (Ubuntu lab, 10.10.50.103), and the Proxmox host (10.10.50.10)

All SSH sessions run from the desktop, which is on the LAN. None of this was done over WireGuard, because the pfSense update reinstalls the WireGuard package and can drop a WireGuard session partway through.

## Part 1: Find What Runs PHP

The flaws are in the PHP engine, so any web server running an unpatched PHP is affected, whatever application it serves. The starting list came from the documented inventory: GLPI is a PHP application, and the pfSense web GUI is written in PHP. Jellyfin, Caddy, CrowdSec, Wazuh, and Suricata are not PHP applications. Part 6 checks the remaining hosts so the list is verified rather than assumed.

### 1.1 pfSense

From the desktop, in PowerShell:

```powershell
ssh ********@10.10.60.1
```

Logging in as the admin account opens the pfSense console menu, not a shell. Type 8 and press Enter to open the shell. Pressing Enter with nothing typed closes the session.

On pfSense:

```sh
pkg info -x php
```

Result: the full PHP 8.5 package set was installed, at a release older than Netgate's fixed one. pfSense was affected.

### 1.2 GLPI server

On VM 201, from my own session:

```bash
su -c 'dpkg -l "php*" "libapache2-mod-php*" 2>/dev/null | grep ^ii; systemctl is-active apache2 nginx php8.4-fpm'
```

Result: the Debian PHP 8.4 packages and libapache2-mod-php8.4 were installed, already at the fixed version listed in Debian security advisory DSA-6574-1. The service states came back in the order asked:

```
active
inactive
inactive
```

Apache is active, and neither nginx nor PHP-FPM is in use. PHP runs as mod_php inside Apache.

## Part 2: Check That GLPI Is Running the Fixed Code

With mod_php, PHP is loaded into the Apache processes when they start. Fixed packages on disk do not change processes that were already running. So the question is whether Apache started after the fixed packages were installed.

On VM 201:

```bash
su -c 'zgrep -h "status installed libapache2-mod-php8.4" /var/log/dpkg.log* | sort | tail -n 1; systemctl show apache2 -p ActiveEnterTimestamp; zgrep -m1 CVE-2026-109618 /usr/share/doc/php8.4-cli/changelog.Debian.gz'
```

This changes nothing. It prints the last time the fixed Apache module was installed, the time Apache last started, and the first changelog line that names the CVE.

Result:

```
2026-10-22 06:04:02 status installed libapache2-mod-php8.4:amd64
ActiveEnterTimestamp=Sat 2026-10-17 06:03:46 CDT
   + (CVE-2026-109618, CVE-2026-109619): Avoid state corruption via
```

The fixed module was installed at 06:04 on 22 October without manual action, and the changelog names both CVEs. Apache had last started on 17 October, before that. A restart was needed.

## Part 3: Restart Apache on the GLPI Server

On VM 201:

```bash
su -c '/usr/sbin/apache2ctl configtest && systemctl restart apache2 && systemctl is-active apache2 && systemctl show apache2 -p ActiveEnterTimestamp'
```

The commands are chained so each runs only if the one before it succeeded. The configuration is tested before the restart, so a broken configuration stops the command before Apache goes down. apache2ctl is given with its full path because su -c keeps the calling user's command path, which does not include /usr/sbin.

Result:

```
Syntax OK
active
ActiveEnterTimestamp=Thu 2026-10-22 09:23:27 CDT
```

Apache started at 09:23, after the fixed module was installed. GLPI was down for a few seconds.

## Part 4: Back Up and Dry Run the pfSense Upgrade

Netgate published fixed PHP packages for the pfSense release in use. They are installed from the command line, not from the GUI.

On pfSense, in the shell from section 1.1:

```sh
cp /cf/conf/config.xml /root/config.xml.bak-20261022 && pfSense-upgrade -c && pkg upgrade -n
```

This saves a copy of the running configuration, refreshes the package repositories, and lists what an upgrade would change without changing anything.

Result: the system reported itself up to date at the release level, and the dry run listed 36 packages to upgrade. They were the full PHP 8.5 set, the WireGuard package, the DNS resolver (unbound), the IPsec daemon (strongswan), the UPnP daemon (miniupnpd), the root certificate bundle, and the repository configuration. Nothing in the list was unexpected.

## Part 5: Upgrade and Reboot pfSense

On pfSense, in the same shell:

```sh
pfSense-upgrade -c && pkg upgrade -y && pkg upgrade -fy pfSense-pkg-WireGuard && /etc/rc.reboot
```

This is Netgate's best practice method for this update. It upgrades every package, force-reinstalls the WireGuard package so it is built against the new PHP, and reboots so every service restarts on the new code. Netgate states WireGuard may fail to start if this reinstall is skipped. The reboot takes the whole network down for a few minutes, and the SSH session drops.

After the firewall is back, from the desktop:

```powershell
ssh ********@10.10.60.1
```

Type 8 and press Enter. On pfSense:

```sh
pkg info php85 pfSense-pkg-WireGuard unbound; ps ax | grep -c "[s]uricata"
```

Result: PHP, the WireGuard package, and unbound all reported the upgraded versions from the dry run, and the Suricata process count was 1. The firewall was back and checked by 09:27. The brackets in the grep pattern keep grep from counting its own process.

## Part 6: Confirm No Other Host Runs PHP

From the desktop, in PowerShell. Each command logs in with the SSH key, runs the check, and returns.

VM 200:

```powershell
ssh ********@10.10.150.100 'dpkg -l "php*" 2>/dev/null | grep ^ii || echo NO-PHP-INSTALLED'
```

VM 202:

```powershell
ssh ********@10.10.50.202 'dpkg -l "php*" 2>/dev/null | grep ^ii || echo NO-PHP-INSTALLED'
```

Proxmox host:

```powershell
ssh ********@10.10.50.10 'dpkg -l "php*" 2>/dev/null | grep ^ii || echo NO-PHP-INSTALLED'
```

VM 102:

```powershell
ssh ********@10.10.50.103 'dpkg -l "php*" 2>/dev/null | grep ^ii || echo NO-PHP-INSTALLED'
```

Result: all four printed NO-PHP-INSTALLED.

## Rollback

There is no planned rollback of a security fix for an actively exploited vulnerability. If an upgrade breaks a service, the service is fixed forward.

If the pfSense configuration itself were damaged, the copy saved in Part 4 is at /root/config.xml.bak-20261022 on the firewall. pfSense also keeps its own configuration history, which can be restored from the console menu.

If Apache fails to start on the GLPI server, the cause is in its error log, and the configuration test in Part 3 is the first check.

## Issues Encountered

### apache2ctl: command not found

Symptom: the restart command in Part 3, given with apache2ctl by name, failed with command not found. Nothing after it ran, and Apache was not touched.

Cause: su -c without a login shell keeps the calling user's command path. On Debian that path does not include /usr/sbin, where apache2ctl lives.

Fix: the full path, /usr/sbin/apache2ctl.

### Authentication failure at su

Symptom: two runs of the restart command stopped at su with Authentication failure. Nothing ran.

Cause: the root password was not accepted. The same password had worked on the earlier checks.

Fix: the command was run again and the password accepted. An option kept in reserve was rebooting VM 201 from the Proxmox host, which needs no password on the VM and restarts Apache as part of the boot.

## References

- PHP security advisory, 21 October 2026: https://www.php.net/archive/2026.php#2026-10-21-5
- Debian Security Tracker, CVE-2026-109618: https://security-tracker.debian.org/tracker/CVE-2026-109618
- Debian Security Tracker, DSA-6574-1: https://security-tracker.debian.org/tracker/DSA-6574-1
- Netgate, Critical PHP Security Update: https://www.netgate.com/blog/critical-php-security-update
- Netgate documentation, Console Menu Basics: https://docs.netgate.com/pfsense/en/latest/config/console-menu.html
- GLPI Project, php2shell and your GLPI server: https://www.glpi-project.org/en/%F0%9F%9A%A8-critical-php2shell-php-vulnerabilities-cve-2026-109618-cve-2026-109619-what-you-need-to-know-for-your-glpi-server/
- The Hacker News, PHP emergency patches as exploit attempts emerge: https://thehackernews.com/2026/10/php-issues-emergency-patches-for-two.html

## Open Items

WireGuard has not been tested since the pfSense reboot. A connection from the iPhone on cellular is the test.

The R730 was not checked.

The two Windows VMs were not part of this check.

The configuration copy at /root/config.xml.bak-20261022 is still on the firewall.

This work has not yet been logged in GLPI.

Drafted with AI assistance from my own migration work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the migration README for details on how AI was used during this project.

# Homelab Security Monitoring and Automated Alerting Runbook

Revision 4. As-built record for Phases 0, 1, 2, 3, and 6, with the remaining phases retained as planned procedures. Supersedes revision 3 and the separate Phase 3 plan.

## Purpose and Scope

This runbook documents the build of an automated security monitoring and alerting stack across a Proxmox Virtual Environment host, its guest virtual machines, and a pfSense firewall. Every component is designed to run continuously or on a schedule, and to deliver alerts to a mobile device without manual log review.

Completed phases record what was actually done, including the problems found and how each was resolved. Planned phases describe the intended procedure and have not yet been executed.

## Build Status

| Phase | Component | Status |
|---|---|---|
| 0 | Pre-flight verification | Complete |
| 1 | Pushover notification channel | Complete |
| 2 | fail2ban and the Proxmox jail | Complete, one test outstanding |
| 3 | Automated patch management | Complete, vulnerability reporting affected by an upstream Wazuh defect |
| 4 | CrowdSec with the firewall bouncer | Planned |
| 5 | Jellyfin application hardening | Planned |
| 6 | Wazuh host intrusion and malware detection | Complete |
| 7 | Demilitarized zone segmentation | Planned |
| 8 | Lynis scheduled auditing | Planned |
| 9 | Suricata on the demilitarized zone | Planned |

Build window for the completed phases: September 20 to 21, 2026.

## Changes From Revision 3

Phase 3 was executed and rewritten as an as-built record. It includes two incidents found only by testing a full host reboot: the Wazuh manager failing to start inside its 45 second limit, and vulnerability results that do not reflect patching because of an open upstream defect.

Phase 6 gained an addendum covering four refinement rules, the daily key rotation heartbeat, the web interface login alert, and the recorded Configuration Assessment and Vulnerability Detection baselines.

The environment section records the Jellyfin library stored on the host root dataset and shared to VM 200 through virtiofs.

## Changes From Revision 2

Phases 0, 1, 2, and 6 were rewritten from planned procedure to as-built record. Several planned steps turned out to be wrong or incomplete when executed against the real environment, and those corrections are recorded in each phase and summarized under Lessons Learned.

The Phase 2 plan assumed fail2ban might be absent. It was already installed and running, but misconfigured in a way that caused it to never detect anything. The phase became a diagnosis and repair rather than an installation.

The Phase 1 plan described the Proxmox notification matcher using configuration file option names rather than the actual web interface labels. The as-built record uses the real interface.

The Phase 6 plan did not anticipate background change noise inside /etc/pve, the need to pin agent versions to the manager version, or the practical need to install agents on guests from the host shell. All three are now documented.

Coursework virtual machines were excluded from agent deployment. See Phase 6.

## Environment As Built

Proxmox Virtual Environment [version], kernel [version] after Phase 3, on a Dell PowerEdge R320 named STEELBYTE-R320. The host itself runs Debian 13 (trixie) and sits at 10.10.50.10 on bridge vmbr0.

Bridge vmbr0 untagged carries 10.10.50.0/24, the server VLAN, gateway 10.10.50.1. The pfSense DHCP pool on this VLAN is 10.10.50.100 to 10.10.50.200.

Main client devices sit on 10.10.65.0/24.

Host resources at time of build: 94 GiB memory with about 37 GiB available, and roughly 15 TiB free on local-zfs.

Storage: a ZFS pool named rpool, raidz1 across four disks, holding the root dataset rpool/ROOT/pve-1 and the virtual machine disks under rpool/data. The host boots through UEFI with proxmox-boot-tool, and kernels are synced to an EFI system partition on each of the four disks.

The Jellyfin movie library, about 717 GB, is stored on the host at /mnt/pve/ripshare on the root dataset and shared to VM 200 through a virtiofs directory mapping named movieshare. This is by design: it keeps VM 200 small and lets the library survive a VM failure.

Guest virtual machines:

| VMID | Name | Purpose | Operating system |
|---|---|---|---|
| 101 | CVNP1606-LAB-Win11 | Coursework, excluded from this build | Windows 11 Pro |
| 102 | CVNP1601-LAB-UBUNTU | Coursework, excluded from this build | Ubuntu Server 24.04 |
| 200 | Ubuntu-RIP-01 | Jellyfin and Caddy reverse proxy | Ubuntu 24.04.5 |
| 201 | GLPI-01 | GLPI asset management | Debian 13.6 |
| 202 | wazuh | Wazuh server, built in Phase 6, starts first on host boot | Ubuntu Server 24.04.5 |

Addressing convention adopted during this build: a static server address uses the VMID as its last octet, placed above .200 so it never falls inside the DHCP pool. VM 202 is therefore 10.10.50.202.

pfSense firewall provides routing, VLAN segmentation, network address translation, and WireGuard remote access. A Cisco Catalyst 3850 provides trunking and access ports.

## Prerequisites

Root access on the Proxmox host, administrative access to the pfSense web interface, enable level access to the Cisco switch, an iPhone, and outbound internet connectivity for package retrieval.

Guest virtual machines 200 and 201 run the QEMU guest agent, which allows commands to be executed inside them from the host with qm guest exec. That method was used for all guest work in Phase 6.

## Phase 0: Pre-Flight Verification

Status: Complete. The checks below were run before changes were made, and their results determined how later phases were executed.

### 0.1 Proxmox version

Run on the host:

```bash
pveversion
```

Result: pve-manager [version], running kernel [version]. The notification framework and webhook target type required by Phase 1 arrived in Proxmox VE 8.1, so this version is well past the threshold.

### 0.2 Existing fail2ban state

Run on the host, one at a time:

```bash
systemctl status fail2ban --no-pager
```

```bash
fail2ban-client status
```

```bash
fail2ban-client status proxmox
```

Result: fail2ban was already installed, enabled, and running, with two jails, proxmox and sshd. The proxmox jail reported zero failures and zero bans over six days of uptime. That zero turned out to be the symptom of a misconfiguration, diagnosed and fixed in Phase 2.

### 0.3 Shipped Proxmox filter

```bash
fail2ban-client version
```

```bash
ls -l /etc/fail2ban/filter.d/proxmox.conf
```

Result: fail2ban [version], with a 108 byte proxmox.conf filter present. Proxmox web interface support was added to the packaged filter set in fail2ban [version], so this file was reviewed rather than trusted.

### 0.4 Caddy location

Established incidentally during Phase 6. When apt-get update was run on VM 200, it pulled from the Caddy package repository at dl.cloudsmith.io. Caddy therefore runs on VM 200, Ubuntu-RIP-01, installed as a native package rather than a container. CrowdSec in Phase 4 will be installed on that same machine.

### 0.5 Caddy access log format

Not yet verified. Must be completed before Phase 4, because CrowdSec cannot produce decisions from a log it cannot find or parse.

### 0.6 Guest operating systems

Recorded in the environment table above. VM 201 does not ship lsb_release, so /etc/os-release was used instead:

```bash
qm guest exec 201 -- cat /etc/os-release
```

### 0.7 Host resources

```bash
free -h
```

```bash
pvesm status
```

Result: about 37 GiB memory available and roughly 15 TiB free on local-zfs, against a Wazuh requirement of 8 GiB and 50 GB. No constraint.

### 0.8 Jellyfin version

Not yet recorded. Required before Phase 5.

### Phase 0 screenshots

phase0-01-pveversion.png

phase0-02-fail2ban-status.png

phase0-06-host-resources.png

## Phase 1: Pushover Notification Channel

Status: Complete.

### Rationale

A scheduled job that fails silently into a log nobody reads provides no security value. This phase built the delivery path first so every later phase could be proven working the moment it was installed.

Pushover was chosen over a self-hosted alternative because of an iOS limitation. Apple restricts background activity, so a self-hosted ntfy server cannot deliver instant push to an iPhone on its own. The documented workaround forwards a poll request through the public ntfy.sh server and Apple Push Notification service. Without it, delivery can take hours. Pushover avoids the mechanism entirely for a 4.99 United States dollar one-time purchase per platform.

The tradeoff is that alert bodies transit a third-party service. Messages are kept terse: event, host, and severity.

### 1.1 Credentials

Two values were created on pushover.net: the User Key from the account dashboard, and an API Token from a new application named Homelab. They are different values, and transposing them is the usual cause of a status 400 failure.

The account page also shows an email-to-push address. It is not used in this build, and it should be treated as a secret because anyone who has it can send notifications into the account.

### 1.2 Webhook notification target

Datacenter, then Notifications, then Add, then Webhook. Field labels in Proxmox VE 9.1 are as follows.

Endpoint Name: Pushover

Method: POST

URL:

```
https://api.pushover.net/1/messages.json
```

HTTP Headers uses an Add button to create rows, each with a Key box and a Value box. One row:

Key:

```
Content-Type
```

Value:

```
application/json
```

Body:

```json
{
  "token": "{{ secrets.token }}",
  "user": "{{ secrets.user }}",
  "title": "{{ escape title }}",
  "message": "{{ escape message }}",
  "priority": 0
}
```

Secrets uses the same Add button pattern, two rows. Row one has Key token and the API Token as Value. Row two has Key user and the User Key as Value. The keys are lowercase and case sensitive because the body references them as secrets.token and secrets.user.

The escape helper is required. It escapes control characters that cannot be represented inside a JSON string, and without it any notification containing a newline produces malformed JSON.

The dialog is saved with the Add button at the bottom, not a Save button.

The Test button delivered a notification to the iPhone within seconds.

### 1.3 Notification matcher

The matcher dialog has two tabs, Match Rules and Targets to notify. Severity is not a field on the dialog. It is a rule added inside the Match Rules tab, through that tab's Add control, by choosing Match Severity and selecting the severities.

Matcher created: name Alerts, match severity warning and error, target Pushover.

### 1.4 Default matcher disabled

Proxmox ships a default-matcher with no rules, which therefore matches everything and routes it to mail-to-root. On a stock install Postfix delivers locally only, so every notification was landing in a local mailbox on the host that nobody reads. It was disabled so Pushover is the single, actually-monitored path. The command form is:

```bash
pvesh set /cluster/notifications/matchers/default-matcher --disable 1
```

### 1.5 Final configuration

Verified with:

```bash
cat /etc/pve/notifications.cfg
```

The file showed the webhook target named Pushover with its body and header stored base64 encoded, which is normal, and the Alerts matcher with match-severity warning,error and target Pushover. The secret values are stored separately in a root-only file under /etc/pve/priv.

Capitalization matters when referring to these objects later. The target is Pushover and the matcher is Alerts.

### Phase 1 screenshots

phase1-01-pushover-dashboard.png, User Key redacted

phase1-02-pushover-api-token.png, token redacted

phase1-03-proxmox-webhook-target.png, secret values masked

phase1-05-pushover-notification.png, test notification on the iPhone

phase1-06-matcher-config.png

phase1-07-notifications-config.png, notifications.cfg output with the base64 body line redacted

## Phase 2: fail2ban and the Proxmox Jail

Status: Complete. Ban enforcement proven. Detection-to-ban from an outside address not yet tested.

### Rationale

The Proxmox web interface on port **** accepts authentication attempts, and those attempts are logged on the host. CrowdSec, planned for Phase 4 on VM 200, will see only the Caddy access log and has no visibility into them. Two log sources, two attack surfaces, two controls.

TOTP two-factor authentication is already enabled on the host, which raises the cost of a credential attack considerably. It applies to the web interface and API, not to SSH, so SSH key authentication remains a separate control.

### 2.1 Finding: the jail was watching the wrong service

Phase 0 showed a running proxmox jail with zero failures after six days. The existing configuration was read before changing anything:

```bash
cat /etc/fail2ban/filter.d/proxmox.conf
```

```bash
grep -A 12 '\[proxmox\]' /etc/fail2ban/jail.local
```

The filter's failregex matched lines from pveproxy, and the jail's journalmatch admitted only the pveproxy.service unit. The two agreed with each other, which is why nothing looked broken. The question was whether pveproxy actually logs authentication failures. The journal answered it:

```bash
journalctl -u pvedaemon --since "30 days ago" | grep -i "authentication failure"
```

```bash
journalctl -u pveproxy --since "30 days ago" | grep -i "authentication failure"
```

The pvedaemon query returned a real failed root login from September 11. The pveproxy query returned nothing. pveproxy is the HTTP front end, but pvedaemon performs the authentication and writes the failure. The jail had been watching a unit that never emits the line it was looking for, so it could never have banned anything.

### 2.2 Repair the filter

Backed up, then changed the regex from pveproxy to pvedaemon:

```bash
cp /etc/fail2ban/filter.d/proxmox.conf /etc/fail2ban/filter.d/proxmox.conf.bak
```

```bash
sed -i 's/pveproxy\\\[/pvedaemon\\[/' /etc/fail2ban/filter.d/proxmox.conf
```

Final filter:

```ini
[Definition]
failregex = pvedaemon\[\d+\]: authentication failure; rhost=<HOST> user=.* msg=.*
ignoreregex =
```

### 2.3 Repair and tighten the jail

Changed the journalmatch to the correct unit, then tightened the timing. The original window of 5 attempts in 10 minutes let anyone pacing their attempts slowly never trip the jail. On a management interface a legitimate user rarely fails three times in two days, so a wide window costs nothing and catches slow grinding.

```bash
sed -i 's/_SYSTEMD_UNIT=pveproxy.service/_SYSTEMD_UNIT=pvedaemon.service/' /etc/fail2ban/jail.local
```

```bash
sed -i '/^\[proxmox\]/,/^$/{s/^maxretry = 5/maxretry = 3/; s/^findtime = 10m/findtime = 2d/}' /etc/fail2ban/jail.local
```

The ban was then extended from a flat hour to an escalating ban: one day base, doubling on each repeat offense, capped at four weeks.

```bash
sed -i '/^\[proxmox\]/,/^$/{s/^bantime = 1h/bantime = 1d\nbantime.increment = true\nbantime.factor = 2\nbantime.maxtime = 4w/}' /etc/fail2ban/jail.local
```

Final jail:

```ini
[proxmox]
enabled = true
port = ****
filter = proxmox
backend = systemd
journalmatch = _SYSTEMD_UNIT=pvedaemon.service
maxretry = 3
findtime = 2d
bantime = 1d
bantime.increment = true
bantime.factor = 2
bantime.maxtime = 4w
```

### 2.4 Finding: the main client subnet was not exempt

With multi-day bans, a lockout from the hypervisor becomes expensive, so the ignore list was checked:

```bash
grep -n "ignoreip" /etc/fail2ban/jail.local /etc/fail2ban/jail.conf
```

It covered 10.10.10.0/24, 10.10.20.0/24, 10.10.90.0/24, and two stale 192.168.0.x entries, but not 10.10.65.0/24, where nearly all client devices live. The September 11 failure had come from 10.10.65.11. Left as-is, the new configuration would have banned the primary workstation for a day on its third mistyped password.

Corrected, keeping loopback and removing the unused 192.168.0.x entries:

```bash
cp /etc/fail2ban/jail.local /etc/fail2ban/jail.local.bak
```

```bash
sed -i 's|^ignoreip = .*|ignoreip = 127.0.0.1/8 ::1 10.10.10.0/24 10.10.20.0/24 10.10.65.0/24 10.10.90.0/24|' /etc/fail2ban/jail.local
```

Loopback stays in the list because it is the host talking to itself, not a network.

Accepted tradeoff: exempting all of 10.10.65.0/24 means the jail will not ban a compromised device inside that subnet. It defends against external and cross-VLAN attempts, not against something already on the main client network.

Also noted: the server VLAN 10.10.50.0/24 is not exempt. Nothing there currently authenticates to the Proxmox interface, so this was left deliberately.

### 2.5 Verification

Restarted and confirmed a clean start:

```bash
systemctl restart fail2ban
```

```bash
systemctl status fail2ban --no-pager
```

Tested the corrected filter against the real journal:

```bash
fail2ban-regex systemd-journal /etc/fail2ban/filter.d/proxmox.conf
```

Result: 8 matched lines out of 73,551. The original filter could not have matched any of them.

Confirmed the running jail loaded the new values:

```bash
fail2ban-client get proxmox bantime
```

```bash
fail2ban-client get proxmox findtime
```

```bash
fail2ban-client get proxmox maxretry
```

Result: 86400, 172800, and 3.

### 2.6 Verification: ban enforcement

A reporting jail is not proof of a working block, so the ban action was tested with an address from TEST-NET-3, which is reserved for documentation and belongs to no one:

```bash
fail2ban-client set proxmox banip 203.0.113.99
```

```bash
fail2ban-client status proxmox
```

The jail listed the address as banned, but iptables showed no rule for it. That looked like a silent enforcement failure, so the configured action was checked:

```bash
fail2ban-client get proxmox actions
```

Result: nftables-multiport, set explicitly in jail.local. The rule therefore lives in nftables, where iptables cannot see it:

```bash
nft list ruleset | grep -i -A 3 f2b
```

The output showed a table named f2b-table containing the test address in addr-set-proxmox, and a chain hooked at input rejecting TCP port **** from that set. Enforcement confirmed at the packet filter. The test address was then removed:

```bash
fail2ban-client set proxmox unbanip 203.0.113.99
```

### 2.7 Outstanding

The full chain from a real failed login to an automatic ban has not been exercised. It requires a failed login from an address outside every ignoreip range.

### Phase 2 screenshots

phase2-01-jail-local.png

phase2-02-filter-proxmox.png

phase2-03-wrong-unit-diagnosis.png, the pvedaemon and pveproxy journal queries side by side. This is the most important Phase 2 artifact.

phase2-04-fail2ban-regex-matched.png

phase2-05-ban-enforcement.png, the nftables output

## Phase 3: Automated Patch Management

Status: Complete. Vulnerability reporting for the host and VM 200 is affected by an upstream Wazuh defect, documented in 3.12.

### Design decisions

The Proxmox host is patched manually with apt full-upgrade, never apt upgrade and never by unattended-upgrades. Proxmox documents apt update followed by apt full-upgrade as the update method, and plain upgrade does not install new dependencies, which can hold back or break Proxmox packages. A Proxmox staff member has also noted that unattended-upgrades pulls only from Debian origins by default. Because a host kernel update reboots every guest, a human decides when it happens.

The host sends a push notification when updates are available. The guests install security updates on their own daily and never reboot on their own.

Guest upgrades started from the host run detached under systemd-run, writing to a log. A package upgrade can restart the QEMU guest agent, either through Ubuntu's needrestart or through the qemu-guest-agent package's own install script, and a restarted agent kills any apt process it started. systemd-run places the upgrade in its own unit so it survives.

Existing configuration files are kept on upgrade with the confdef and confold dpkg options, so no upgrade stops to ask a question with no one present to answer it.

### 3.1 Pre-flight findings

Host: repositories clean, pve-no-subscription in use, enterprise and Ceph repositories present but disabled. 105 packages pending. wazuh-agent held. Running kernel [version] with [version] as fallback, synced to four EFI system partitions, one per disk. Root on ZFS at rpool/ROOT/pve-1. All five virtual machines set to onboot. unattended-upgrades not installed on the host, which is correct.

VM 200: running [version] with [version] installed as fallback. unattended-upgrades installed, but refreshing package lists only every seven days. needrestart not installed, because this is Ubuntu Desktop rather than Server.

VM 201: running [version], no unattended-upgrades installed.

VM 202: unattended-upgrades already running daily, needrestart installed, no Wazuh packages pending because the Wazuh repository is disabled.

### 3.2 Finding: 717 GB of live media on the root dataset

rpool/ROOT/pve-1 reported 722 GB used, with no snapshots holding space. A Proxmox root filesystem is normally a few gigabytes. The space was traced to /mnt/pve/ripshare:

```bash
zfs list -o name,used,usedbydataset,usedbysnapshots,usedbychildren rpool/ROOT/pve-1
```

```bash
du -xh --max-depth=2 / 2>/dev/null | sort -h | tail -15
```

ripshare is not a Proxmox storage and nothing is mounted there. It is the Jellyfin movie library, shared live to VM 200 through a virtiofs directory mapping:

```bash
grep -H "virtiofs" /etc/pve/qemu-server/*.conf
```

```bash
cat /etc/pve/mapping/directory.cfg
```

This is by design. Keeping the library on the host keeps VM 200 small and lets the library survive a VM failure. It has three consequences recorded in the risk register: the library is likely the only copy, a root rollback would also roll back the library, and an internet-facing VM has write access to the host's root filesystem.

### 3.3 Safety nets

```bash
zfs snapshot rpool/ROOT/pve-1@pre-phase3
```

```bash
qm snapshot 200 pre-phase3 --description "Before Phase 3 patching"
```

```bash
qm snapshot 201 pre-phase3 --description "Before Phase 3 patching"
```

```bash
qm snapshot 202 pre-phase3 --description "Before Phase 3 patching"
```

A forum source suggested snapshots are unsupported on virtual machines with virtiofs. On this Proxmox version a disk-only snapshot of VM 200 succeeded. The snapshot covers VM 200's own disks, not the movies, which are covered by the root snapshot. Every snapshot logged a guest filesystem freeze and thaw through the QEMU guest agent, making them cleaner than a raw crash-consistent snapshot.

### 3.4 Host update notifications

Proxmox suppresses its daily update notification on nodes without a subscription unless overridden. The override is marked deprecated in Proxmox VE 9 documentation, so it was tested rather than trusted:

```bash
pvesh set /cluster/options --notify package-updates=always
```

```bash
pvesh create /cluster/notifications/matchers --name updates --match-field exact:type=package-updates --target Pushover --comment "Available package updates"
```

```bash
pveupdate
```

The run reported notified via target Pushover and the notification arrived. It arrives at normal priority, while Wazuh alerts at level 12 and above arrive at high priority. That split is intended: available updates are informational, while configuration changes need attention. The daily check runs through pve-daily-update.timer.

### 3.5 VM 201

```bash
qm guest exec 201 -- systemd-run --unit=phase3-patch --collect --setenv=DEBIAN_FRONTEND=noninteractive bash -c '{ apt-get update && apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade; } > /root/phase3-patch.log 2>&1; echo "EXIT=$?" >> /root/phase3-patch.log'
```

```bash
qm guest exec 201 -- tail -5 /root/phase3-patch.log
```

38 packages, ending EXIT=0. No new kernel. The wazuh-agent hold survived. The machine was rebooted anyway, because Debian does not ship needrestart and a reboot is the only reliable way to load every patched library. It returned with no failed services and the agent reconnected.

The hold is verified with dpkg rather than apt-mark, because in one combined command apt-mark showhold returned empty while dpkg correctly showed the package as held:

```bash
qm guest exec 201 -- dpkg -l wazuh-agent
```

### 3.6 VM 200

Same method. No reboot was flagged, and it came back on the same kernel after a precautionary reboot, with Jellyfin and Caddy active.

The kernel cleanup dry run removed nothing:

```bash
qm guest exec 200 -- bash -c "apt-get autoremove --purge --dry-run"
```

apt protects the running kernel and keeps a fallback. The older [version] kernel stays as that fallback and will be removed automatically once a newer kernel arrives. Its CVEs are double counted in Wazuh, which is a reporting artifact rather than additional exposure.

One package, dnsmasq-base, was deferred by Ubuntu's phased update rollout and will install itself when this machine's phase is reached.

### 3.7 VM 202

Run over SSH inside tmux. Three packages, all security updates, because unattended-upgrades had kept it nearly current since installation. needrestart restarted fwupd, packagekit, and polkit automatically and deferred dbus. No separate reboot, because the host reboot restarts it anyway.

### 3.8 Unattended security upgrades on the guests

unattended-upgrades was installed on VM 201, where it was missing. An earlier inference that it was present, based on a configuration line, was wrong, and the dpkg check caught it.

Daily package list refresh and daily unattended upgrade on 200 and 201, correcting VM 200's weekly refresh:

```bash
qm guest exec 200 -- bash -c "printf 'APT::Periodic::Update-Package-Lists \"1\";\nAPT::Periodic::Unattended-Upgrade \"1\";\n' > /etc/apt/apt.conf.d/20auto-upgrades"
```

Local overrides keeping the Wazuh agent out and reboots manual:

```bash
qm guest exec 200 -- bash -c "printf 'Unattended-Upgrade::Package-Blacklist { \"wazuh-agent\"; };\nUnattended-Upgrade::Automatic-Reboot \"false\";\n' > /etc/apt/apt.conf.d/51unattended-upgrades-local"
```

The same commands were run for 201. VM 202 received only the reboot setting. Verified with apt-config dump, which showed the blacklist entry appended to the list rather than replacing it, and with unattended-upgrade --dry-run on each machine. On VM 202, the dry run's pin of -32768 against the noble-updates repository shows the tool is limited to security updates in practice, not only by configuration.

### 3.9 Host upgrade

```bash
apt full-upgrade
```

104 upgraded, 6 new, 1 removed. The summary was read before accepting. No Proxmox package was proposed for removal. The single removal, libzfs6linux, was replaced by libzfs7linux as ZFS moved from [version] to [version]. A new kernel, [version], was installed. pve-manager moved from [version] to [version].

Before rebooting, the new kernel was confirmed on all four EFI system partitions, since the root snapshot does not cover them:

```bash
proxmox-boot-tool status
```

Messages in the upgrade output that look like failures but are not: grub-probe reporting an unknown filesystem, harmless because the host boots through proxmox-boot-tool from the EFI partitions; routine Ceph service account messages; duplicate tmpfiles entries; and pve-firewall reporting as a disabled or static unit during install, which was confirmed active after the reboot.

### 3.10 Reboot and findings

The host returned on [version]. Ping failed three times before answering, which was the network coming up during boot. zpool status showed the raidz1 pool across four disks online with no errors. It also suggested zpool upgrade to enable new features, which was deliberately not run, since it is a one-way change with no current benefit.

All five virtual machines initially showed stopped. They were still being started in sequence by pve-guests, and all came up. VM 202 was set to start first on future boots, closing the window where other machines run unmonitored:

```bash
qm set 202 --startup order=1
```

### 3.11 Incident: Wazuh manager failed to start after the host reboot

All four agents showed Unknown and no alerts were generated. The manager service had failed:

```bash
sudo systemctl status wazuh-manager --no-pager -l | tail -25
```

The result was timeout. The service unit allows 45 seconds to start. During the post-reboot boot storm, with five virtual machines starting at once, startup took longer and systemd killed it. The unit also uses KillMode=process, so only the main process was killed, leaving wazuh-clusterd and the Wazuh API running as orphans:

```bash
systemctl show wazuh-manager -p TimeoutStartUSec -p KillMode
```

Fix, as a drop-in override outside the package's files so an upgrade cannot overwrite it:

```bash
sudo systemctl stop wazuh-manager
```

```bash
sudo /var/ossec/bin/wazuh-control stop
```

```bash
sudo mkdir -p /etc/systemd/system/wazuh-manager.service.d
```

```bash
printf '[Service]\nTimeoutStartSec=600\n' | sudo tee /etc/systemd/system/wazuh-manager.service.d/timeout.conf
```

```bash
sudo systemctl daemon-reload
```

```bash
sudo systemctl start wazuh-manager
```

Every manual restart over the previous two days had succeeded because the machine was quiet. Only a full host reboot reproduced the failure. Without testing the reboot, the first occurrence would have been after an unplanned outage.

### 3.12 Finding: stale vulnerability results, an upstream Wazuh defect

Baseline before patching: 512 critical, 2,735 high, 1,691 medium, 147 low. After patching: 496 critical, 2,688 high, 1,669 medium, 141 low. The entire reduction of 103 came from GLPI-01. The host installed 104 packages and its count did not move.

The discrepancy was traced layer by layer, using libc6 as the test package, which moved from deb13u3 to deb13u4:

| Layer | libc6 version reported |
|---|---|
| The host itself | deb13u4 |
| Manager's agent database, via the Wazuh API | deb13u4 |
| Package inventory index | deb13u4 |
| Vulnerability index | deb13u3 |

Package inventory, queried directly from the indexer:

```bash
curl -sk -u admin "https://localhost:****/wazuh-states-inventory-packages-*/_search?q=agent.name:STEELBYTE-R320%20AND%20package.name:libc6&filter_path=hits.hits._source.package.version"
```

Vulnerability records for the same package:

```bash
curl -sk -u admin "https://localhost:****/wazuh-states-vulnerabilities-*/_search?q=agent.name:STEELBYTE-R320%20AND%20package.name:libc6&size=5&filter_path=hits.total,hits.hits._source.vulnerability.id,hits.hits._source.vulnerability.severity,hits.hits._source.package.version"
```

The manager's own agent database:

```bash
curl -sk -H "Authorization: Bearer $TOKEN" "https://localhost:****/syscollector/001/packages?name=libc6&select=name,version"
```

Three resets were tested, and none cleared it:

1. Restarting the agents to force a fresh inventory. The inventory updated; the vulnerability records did not.
2. Deleting the wazuh-states-vulnerabilities-wazuh index and restarting the indexer and manager, a workaround given on the Wazuh mailing list. The index was rebuilt from scratch with 5,793 records, and libc6 came back against deb13u3.
3. Moving the agent's local syscollector database aside to force a full first sync, the path suggested by a Wazuh bug report. The agent rebuilt the database and rescanned, and the records still showed deb13u3.

This matches an open Wazuh issue against [version] describing a vulnerability scanner that cannot be made to re-evaluate an agent by any standard reset, keeping a stale snapshot indefinitely, including after the same database and state resets tried here. The original agent database is retained at /root/syscollector-db-bak.

Conclusion: patching succeeded and is verified by three independent sources. The vulnerability results for the host and VM 200 do not reflect the patched state. GLPI-01's reduction is real, because its inventory was evaluated before the scanner's state went stale. Operational rule: verify any vulnerability finding against the package inventory before acting on it.

### 3.13 Cleanup schedule

After about a week of stable running, delete only the pre-phase3 snapshots. The coursework baselines on 101 and 102 and the GLPI snapshots on 201 are not affected.

```bash
qm delsnapshot 200 pre-phase3
```

```bash
qm delsnapshot 201 pre-phase3
```

```bash
qm delsnapshot 202 pre-phase3
```

```bash
zfs destroy rpool/ROOT/pve-1@pre-phase3
```

### Phase 3 screenshots

phase3-01-preflight-host.png

phase3-02-snapshots.png

phase3-03-update-notification-phone.png

phase3-04-vm201-exit0.png

phase3-05-vm200-exit0.png

phase3-06-autoremove-dryrun.png

phase3-07-uu-config-verify.png

phase3-08-host-full-upgrade.png

phase3-09-post-reboot.png

phase3-10-wazuh-timeout-fix.png

phase3-11a-vuln-partial.png

phase3-11b-vuln-after.png

phase3-11c-stale-vuln-state.png, the inventory and vulnerability queries disagreeing on libc6. The most important Phase 3 artifact.

## Phase 4: CrowdSec with the Firewall Bouncer

Status: Planned. Not yet executed. The procedure below is carried forward from revision 2 and should be re-verified against the environment before running.

Established since revision 2: Caddy runs on VM 200, Ubuntu-RIP-01, as a native package from the dl.cloudsmith.io repository. CrowdSec is installed there. Phase 0.5, locating and confirming the format of the Caddy access log, is still required first.

### Rationale

This phase addresses the exposed attack surface. The fail2ban jail from Phase 2 watches Proxmox authentication on the host. It cannot see the Caddy access log, which is where traffic from the public internet is recorded.

CrowdSec parses reverse proxy logs and makes blocking decisions on behavioral patterns. A representative example is http-probing, where one source rapidly requests many non-existent paths, the characteristic signature of an automated vulnerability scanner.

### Why the firewall bouncer and not the Caddy module

CrowdSec separates detection from enforcement. The security engine parses logs and produces decisions. A bouncer consumes those decisions and acts on them. Changing the bouncer does not change what gets detected.

The firewall bouncer fetches decisions from the CrowdSec API and adds them to a blocklist used by the supported firewall. It supports iptables, nftables, ipset, and pf. On Debian 12, Debian 13, and Ubuntu 24.04 the real packet filter is nftables, with the iptables command surviving as a compatibility shim, so the nftables variant is the correct choice. When the engine runs on the same host, the package registers itself with the engine during installation.

The Caddy module would have required a custom Caddy build produced with xcaddy, a current Go toolchain, and replacement of the binary serving the only internet-facing service, with no automatic security updates for that binary afterward. The firewall bouncer avoids all of it.

What is given up: CrowdSec's documentation is explicit that a firewall bouncer cannot perform real-time HTTP inspection, virtual patching, or web application firewall filtering, and recommends a WAF-capable bouncer for web applications. It also notes that both can run side by side for maximum protection on web-facing servers. The Caddy module remains available as a later addition if the application firewall capability is wanted.

### 4.1 Install the security engine

On the host identified in Phase 0.4:

```bash
curl -s https://install.crowdsec.net | sudo sh
```

```bash
sudo apt install crowdsec
```

Reviewing the install script before executing it is reasonable practice.

### 4.2 Confirm the Caddy collection is installed

```bash
sudo cscli collections list
```

If the caddy collection is absent:

```bash
sudo cscli collections install crowdsecurity/caddy-logs
```

```bash
sudo systemctl reload crowdsec
```

### 4.3 Confirm log acquisition is working

This step determines whether anything else in this phase functions. A running engine with no acquisition makes no decisions.

```bash
sudo cscli metrics show acquisition
```

If lines are not being read, verify the acquisition configuration points at the path recorded in Phase 0.5, and that the log is valid JSON:

```bash
sudo tail -1 /var/log/caddy/access.log | jq .
```

### 4.4 Install the firewall bouncer

Before this step, make sure you have a second way into the machine, such as a phone on cellular. A misconfiguration here can ban your own address.

First confirm which firewall backend is actually in use:

```bash
iptables -V
```

If the output mentions nf_tables, you are on the compatibility shim and nftables is the real filter. Install the nftables variant:

```bash
sudo apt install crowdsec-firewall-bouncer-nftables
```

### 4.5 Verify the bouncer registered and is enforcing

```bash
sudo cscli bouncers list
```

```bash
sudo systemctl status crowdsec-firewall-bouncer --no-pager
```

```bash
sudo nft list ruleset | grep crowdsec
```

An empty result from the last command means the bouncer is running but has not programmed any rules. Restart it and re-check.

### 4.6 Verify decisions

```bash
sudo cscli decisions list
```

```bash
sudo cscli alerts list
```

```bash
sudo cscli metrics
```

An alert explains why a decision was made. Query a specific address with:

```bash
sudo cscli alerts list --ip ADDRESS
```

### 4.7 Route alerts to Pushover

CrowdSec supports notification plugins referenced from profiles. Configure an HTTP notification posting to the Pushover messages endpoint using the Phase 1 credentials, and reference it from the profile handling ban decisions.

Set the threshold deliberately. An internet-facing service produces a constant stream of scanner bans. Notifying on every one makes the channel useless within a day. Notify on decisions above a chosen severity and leave routine bans to the metrics view.

### Known issues

The bouncer enforces decisions but does not create them. No acquisition means no decisions, which is why step 4.3 precedes installation of the bouncer.

If anything sits in front of Caddy, such as a content delivery network, the logged client address is the intermediary rather than the real client, and decisions are made against the wrong address. Confirm rather than assume.

On a Docker host the default nftables chain hooks the input path, which does not cover forwarded container traffic. If Jellyfin runs in a container, check your bouncer version's configuration for a forward hook option, or use the iptables mode package with the appropriate chain configuration.

Banning yourself is easy and is the most common first-run mistake.

### Phase 4 screenshots

phase4-01-crowdsec-install.png, successful installation.

phase4-02-collections-list.png, the caddy collection present.

phase4-03-metrics-acquisition.png, lines being parsed.

phase4-04-bouncers-list.png, the firewall bouncer registered.

phase4-05-nft-ruleset.png, the crowdsec chain programmed.

phase4-06-decisions-list.png, actual blocked addresses.

phase4-07-alerts-detail.png, the scenario that triggered a decision.

phase4-08-pushover-crowdsec-alert.png, a received alert.

## Phase 5: Jellyfin Application Hardening

Status: Planned. Not yet executed. The procedure below is carried forward from revision 2 and should be re-verified against the environment before running.

### Rationale

Phases 4, 7, and 9 build defenses around an internet-facing application. This phase hardens the application itself, which revision 1 omitted.

Understand the upstream position clearly, because it frames everything below. The Jellyfin project does not document a secure remote access configuration, and its networking documentation describes direct port forwarding to the internet as not recommended. There is no vendor hardening guide for public exposure, because the vendor's answer is to use a virtual private network.

Public exposure has been retained here as a deliberate decision, recorded in the risk register. That makes the controls in this phase load-bearing rather than optional. An exposed instance becomes visible to internet-wide scanners within minutes of going live, and credential stuffing against discovered login forms is automated and constant.

### 5.1 Patch currency

Jellyfin receives security fixes regularly. As one concrete example, CVE-2025-32012 allowed an unauthenticated attacker to repeatedly restart a default-configured server through spoofed requests, a denial of service patched in version 10.10.7.

Compare the version recorded in Phase 0.8 against the current release. Being more than one major version behind is not acceptable for an internet-facing service.

Automate the update. On the Ubuntu guest this is either an unattended-upgrades origin entry covering the Jellyfin repository, configured in Phase 3, or a dedicated scheduled upgrade. Verify which applies to your installation method, since a container deployment updates by image tag rather than by package.

### 5.2 Account hygiene

Audit every account under Administration, then Dashboard, then Users.

Keep exactly one administrator account, used only for administration, with a strong unique password. Daily-use accounts, including your own, should not hold administrator rights.

Disable or delete unused accounts. Every dormant account with a weak password is an unmonitored entry point.

Disable guest-style or passwordless accounts entirely.

Where the option exists, restrict remote access per user, so accounts that only ever watch on the local network cannot authenticate from outside it.

### 5.3 Reverse proxy header configuration

If Caddy terminates TLS, Jellyfin sees plain HTTP on the backend and must be told the external connection is encrypted, or clients report mixed content errors. Confirm the forwarded protocol headers are set in the Caddy site configuration.

This is a correctness issue as much as a security one, but a misconfigured proxy chain is also what causes client addresses to be logged incorrectly, which breaks the CrowdSec decisions from Phase 4.

### 5.4 Access control at the proxy

Access control implemented in Caddy is enforced before a request reaches Jellyfin, which is strictly better than relying on the application. Requests from addresses outside an allowed set are never forwarded.

This is worth considering for administrative paths specifically. Restricting the Jellyfin administration interface to your internal network at the proxy, while leaving streaming paths open, preserves the sharing functionality you require while removing the administrative surface from the internet entirely.

### 5.5 Authentication failure banning

Jellyfin logs failed authentication attempts. Feed them into the CrowdSec instance from Phase 4 so credential stuffing produces firewall-level bans rather than only log entries.

Check the hub for an existing Jellyfin collection before writing a custom parser:

```bash
sudo cscli collections list -a
```

If none exists, the Caddy access log parsing from Phase 4 still catches high-volume probing patterns, but will not specifically recognize a failed Jellyfin login, so a custom parser or a fail2ban filter on the Jellyfin log is the gap-filler.

### Known issues

A Jellyfin instance behind a reverse proxy that does not forward the real client address logs every failed login as originating from the proxy. Any banning built on those logs will eventually ban the proxy itself, taking the service offline for everyone.

Restricting administrative paths at the proxy will lock you out of administration from outside the network. That is the intent, but confirm you have internal or virtual private network access before applying it.

### Phase 5 screenshots

phase5-01-jellyfin-version-current.png, the patched version.

phase5-02-user-accounts.png, the account audit with names redacted.

phase5-03-admin-separation.png, daily accounts without administrator rights.

phase5-04-caddy-headers.png, the forwarded protocol configuration.

phase5-05-admin-path-restriction.png, the proxy access control rule.

phase5-06-failed-login-ban.png, a banned address after failed authentication attempts.

## Phase 6: Wazuh Host Intrusion and Malware Detection

Status: Complete. Review screenshots for Vulnerability Detection and Configuration Assessment outstanding, pending several hours of agent data.

### Rationale

Wazuh is the malware and intrusion detection layer for this build: rootkit and anomaly detection, file integrity monitoring, log analysis against a maintained ruleset, software inventory correlated against vulnerability data, and configuration assessment against hardening benchmarks.

Real-time antivirus on the hypervisor was rejected deliberately. It consumes CPU that belongs to the guests and detects little that is relevant to a Linux host. Behavior and integrity monitoring catch what actually happens to a machine like this.

### 6.1 Server virtual machine

A fresh virtual machine was built rather than cloning an existing one. The only other Ubuntu server on the host is VM 102, a graded coursework machine with a documented build history, its own fail2ban and SSH hardening, and a disk too small for Wazuh. The other Ubuntu machine, VM 200, is internet-facing and destined for the demilitarized zone, which is the wrong place for a monitoring server.

The Ubuntu Server image was downloaded to the host's ISO store. The Desktop image already present was rejected because a desktop environment on a monitoring server wastes memory and adds attack surface. The Debian image present was rejected because Debian is not a supported platform for the Wazuh central components.

```bash
cd /var/lib/vz/template/iso/
```

```bash
wget https://releases.ubuntu.com/24.04/ubuntu-24.04.5-live-server-amd64.iso
```

Virtual machine 202, named wazuh, as built:

| Setting | Value | Reason |
|---|---|---|
| Start at boot | Enabled | A monitor that does not return after a host reboot is worse than none |
| Machine | q35 | |
| BIOS | OVMF (UEFI) | |
| Pre-enroll keys | Disabled | Avoids Secure Boot complications for no benefit here |
| SCSI controller | VirtIO SCSI single | |
| Qemu Agent | Enabled | Lets Proxmox report the address and shut down cleanly |
| Disk | 100 GB on local-zfs, discard, SSD emulation, iothread | Double the minimum, since indexer disk exhaustion is hard to diagnose |
| CPU | 6 cores, type host | Passes real CPU features to the indexer |
| Memory | 12288 MB, ballooning off | The indexer is a Java process that sizes its heap at startup and behaves badly under ballooning |
| Network | vmbr0, untagged | Places it on the 10.10.50.0/24 server VLAN, confirmed against VM 102's configuration and /etc/network/interfaces |

### 6.2 Operating system installation

Choices made in the Ubuntu installer:

Base: Ubuntu Server, not the minimized variant, which strips tooling needed for troubleshooting.

Network: static address 10.10.50.202/24, gateway 10.10.50.1, name server 10.10.50.1, no search domain, no proxy. DHCP had offered 10.10.50.106, which sits inside the pool and would eventually collide.

Storage: entire disk as an LVM group, without LUKS encryption, because encryption requires a passphrase at every boot and would stop the machine returning on its own. The installer's default gives the root logical volume only about half the disk, so ubuntu-lv was edited to use the full volume group before continuing.

Profile: hostname wazuh, username ****.

SSH: OpenSSH server installed, password authentication left on temporarily until key login is confirmed.

Featured snaps: none.

After installation the ISO was detached before rebooting:

```bash
qm set 202 --ide2 none,media=cdrom
```

Verified on the new machine:

```bash
lsb_release -a
```

```bash
ip -4 addr show
```

```bash
free -h
```

```bash
df -h /
```

Results: Ubuntu 24.04.5 LTS, 10.10.50.202 on interface enp6s18, 11 GiB memory, 95 GB root filesystem. The interface is enp6s18 rather than ens18 because the q35 machine type names it by PCI path.

### 6.3 Preparation

```bash
sudo apt update && sudo apt upgrade -y
```

```bash
sudo apt install qemu-guest-agent -y
```

```bash
sudo systemctl start qemu-guest-agent
```

The installer reports that the guest agent is a static unit and will not start it. That is expected. It is started by udev when the virtual serial channel exists, so it is started manually once and then comes up automatically. Confirmed from the host, where a silent return means success:

```bash
qm agent 202 ping
```

### 6.4 Wazuh installation

The installer runs for 10 to 20 minutes and dies if the SSH session drops, so it was run inside tmux:

```bash
tmux new -s wazuh
```

```bash
curl -sO https://packages.wazuh.com/4.14/wazuh-install.sh
```

```bash
sudo bash ./wazuh-install.sh -a
```

The -a option installs the server, indexer, and dashboard on one host. Installed version: [version].

Verified:

```bash
systemctl status wazuh-indexer --no-pager
```

```bash
systemctl status wazuh-dashboard --no-pager
```

```bash
sudo systemctl is-active wazuh-manager
```

The indexer log contains Java deprecation warnings from the bundled OpenSearch, and the dashboard log shows a 401 from its first start before security initialization. Both are harmless.

Credentials retrieved and stored in a password manager:

```bash
sudo tar -O -xvf wazuh-install-files.tar wazuh-install-files/wazuh-passwords.txt
```

The tar file was left in place because it contains the certificates and cluster key.

The dashboard at https://10.10.50.202 loaded after accepting the self-signed certificate. It reported no agents, which is correct because the manager does not count itself, and about 300 alerts from the manager observing its own installation.

### 6.5 Repository disabled on the server

Wazuh recommends disabling its repository after installation so a routine upgrade cannot pull a new version and break the stack:

```bash
sudo sed -i "s/^deb /#deb /" /etc/apt/sources.list.d/wazuh.list
```

```bash
sudo apt update
```

Decision recorded: Wazuh is excluded from automatic patching and is upgraded deliberately using the documented procedure.

### 6.6 Agent version pinning

A Wazuh agent must be the same version as the manager or older. An agent newer than the manager will not connect. Because the agent repositories track all of 4.x, an ordinary upgrade could eventually move an agent ahead of the manager and break it silently. Every agent was therefore installed pinned to the manager's exact version and then held.

Manager version, read on VM 202:

```bash
sudo /var/ossec/bin/wazuh-control info
```

Result: [version], so every agent is installed as package version [version].

### 6.7 Agent on the Proxmox host

Run on the host:

```bash
curl -s https://packages.wazuh.com/key/GPG-KEY-WAZUH | gpg --no-default-keyring --keyring gnupg-ring:/usr/share/keyrings/wazuh.gpg --import && chmod 644 /usr/share/keyrings/wazuh.gpg
```

```bash
echo "deb [signed-by=/usr/share/keyrings/wazuh.gpg] https://packages.wazuh.com/4.x/apt/ stable main" | tee -a /etc/apt/sources.list.d/wazuh.list
```

```bash
apt-get update
```

```bash
WAZUH_MANAGER="10.10.50.202" WAZUH_AGENT_NAME="STEELBYTE-R320" apt-get install wazuh-agent=[version]
```

```bash
apt-mark hold wazuh-agent
```

```bash
systemctl daemon-reload
```

```bash
systemctl enable wazuh-agent
```

```bash
systemctl start wazuh-agent
```

A running service is not proof of a connection, so the agent log was checked. The first grep ran before enrollment finished and returned nothing. The log itself showed the connection a few seconds later:

```bash
tail -20 /var/ossec/logs/ossec.log
```

```
wazuh-agentd: INFO: (4102): Connected to the server ([10.10.50.202]:****/tcp).
```

### 6.8 Agents on the guests, installed from the host

Guest work was done entirely from the host shell with qm guest exec, which runs a command inside the guest as root through the QEMU guest agent. Three details matter with this method. It gives up after 30 seconds unless given a longer --timeout. It runs with a stripped environment, so HOME must be set for gpg. And it buffers all output and prints nothing until the command finishes.

Coursework virtual machines 101 and 102 were deliberately excluded. Installing an agent modifies graded machines with documented build histories.

Before installing, each guest was tested for a path to the manager on the enrollment and communication ports:

```bash
qm guest exec 200 -- bash -c "timeout 3 bash -c '</dev/tcp/10.10.50.202/****' && echo ****-open || echo ****-BLOCKED"
```

```bash
qm guest exec 200 -- bash -c "timeout 3 bash -c '</dev/tcp/10.10.50.202/****' && echo ****-open || echo ****-BLOCKED"
```

Both ports were open from both guests.

VM 200 was installed step by step. VM 201 exposed a problem with that approach. Its first step failed with 404 errors because its local package index was stale and asked the mirror for gnupg builds that had since been replaced. Every later step then failed in turn because each depended on the one before, which made the real cause harder to see.

The guest install was therefore rewritten as a single chained command with set -e, so any failure stops the whole run instead of cascading. This is the form used for VM 201 and the form to use for any future guest:

```bash
qm guest exec 201 --timeout 900 -- bash -c "export HOME=/root DEBIAN_FRONTEND=noninteractive; set -e; rm -f /etc/apt/sources.list.d/wazuh.list; apt-get update; apt-get install -y curl gnupg apt-transport-https; curl -s https://packages.wazuh.com/key/GPG-KEY-WAZUH | gpg --no-default-keyring --keyring gnupg-ring:/usr/share/keyrings/wazuh.gpg --import; chmod 644 /usr/share/keyrings/wazuh.gpg; echo 'deb [signed-by=/usr/share/keyrings/wazuh.gpg] https://packages.wazuh.com/4.x/apt/ stable main' > /etc/apt/sources.list.d/wazuh.list; apt-get update; WAZUH_MANAGER=10.10.50.202 WAZUH_AGENT_NAME=GLPI-01 apt-get install -y wazuh-agent=[version]; apt-mark hold wazuh-agent; systemctl daemon-reload; systemctl enable wazuh-agent; systemctl start wazuh-agent; sleep 20; grep -i 'connected to the server' /var/ossec/logs/ossec.log"
```

For another guest, change the VMID and WAZUH_AGENT_NAME. An exit code of 0 with a connection line at the end of the output means success. The gpg import writes its normal status messages to standard error, so they appear under err-data without indicating a failure.

Confirmed on the manager:

```bash
sudo /var/ossec/bin/agent_control -l
```

```
ID: 000, Name: wazuh (server), IP: 127.0.0.1, Active/Local
ID: 001, Name: STEELBYTE-R320, IP: any, Active
ID: 002, Name: Ubuntu-RIP-01, IP: any, Active
ID: 003, Name: GLPI-01, IP: any, Active
```

An IP of any is normal. It means the manager accepts that agent from any address rather than binding it to one.

### 6.9 Real-time file integrity monitoring on /etc/pve

/etc/pve holds virtual machine definitions, user accounts, access control lists, and the notification configuration built in Phase 1, so unexpected change there is a high-value signal.

The agent's existing configuration was read first on the host:

```bash
grep -n -A 30 "<syscheck>" /var/ossec/etc/ossec.conf
```

It already monitored /etc, which includes /etc/pve, but only on the default 12 hour scan. A change to a virtual machine definition could have gone unnoticed for up to 12 hours.

A real-time entry was added for /etc/pve alone, along with an ignore for the pmxcfs virtual status files at the top of /etc/pve, whose names begin with a dot:

```bash
cp /var/ossec/etc/ossec.conf /var/ossec/etc/ossec.conf.bak
```

```bash
sed -i 's|^    <directories>/bin,/sbin,/boot</directories>|&\n    <directories check_all="yes" realtime="yes">/etc/pve</directories>\n    <ignore type="sregex">^/etc/pve/\\.</ignore>|' /var/ossec/etc/ossec.conf
```

```bash
systemctl restart wazuh-agent
```

There was a real question whether real-time monitoring would work at all, because /etc/pve is pmxcfs, a FUSE filesystem backed by a database, and real-time monitoring depends on inotify. It was tested directly. On the host:

```bash
touch /etc/pve/fim-test-file
```

On the manager:

```bash
sudo grep "fim-test-file" /var/ossec/logs/alerts/alerts.json
```

The alert arrived within seconds with mode realtime, full hashes, and ownership. Deletion was also caught. Additions fire rule 554 at level 5. Deletions fire rule 553 at level 7, which Wazuh maps to MITRE ATT&CK T1070.004 File Deletion under Defense Evasion and T1485 Data Destruction under Impact.

### 6.10 Finding: background change noise in /etc/pve

Before raising /etc/pve alerts to a level that would reach the phone, the alert log was checked for changes nobody made. On the manager:

```bash
sudo grep '"path":"/etc/pve' /var/ossec/logs/alerts/alerts.json | grep -v fim-test-file | wc -l
```

```bash
sudo grep -o '"path":"/etc/pve[^"]*"' /var/ossec/logs/alerts/alerts.json | grep -v fim-test-file | sort | uniq -c
```

Result: 228 alerts in roughly 20 minutes, from a single source. The file /etc/pve/nodes/STEELBYTE-R320/lrm_status accounted for 211, and the temporary files it writes before swapping them in accounted for the rest. lrm_status is written every few seconds by the HA local resource manager, whether or not HA is in use. It is runtime status output, not configuration, so ignoring it costs nothing.

Had /etc/pve been raised to level 12 without this check, the phone would have received a high-priority alert roughly every five seconds.

One prefix match covers both the file and its temporary copies. On the host:

```bash
cp /var/ossec/etc/ossec.conf /var/ossec/etc/ossec.conf.bak2
```

```bash
sed -i 's|^    <directories check_all="yes" realtime="yes">/etc/pve</directories>|&\n    <ignore type="sregex">^/etc/pve/nodes/STEELBYTE-R320/lrm_status</ignore>|' /var/ossec/etc/ossec.conf
```

```bash
systemctl restart wazuh-agent
```

Final monitoring block for /etc/pve:

```xml
<directories check_all="yes" realtime="yes">/etc/pve</directories>
<ignore type="sregex">^/etc/pve/nodes/STEELBYTE-R320/lrm_status</ignore>
<ignore type="sregex">^/etc/pve/\.</ignore>
```

Verified by counting lrm_status alerts on the manager, waiting two minutes, and counting again:

```bash
sudo grep -c 'lrm_status' /var/ossec/logs/alerts/alerts.json
```

Before the fix the count grew by about 20 per minute. Afterward it moved from 253 to 254, a single event that landed before the restart.

### 6.11 Custom rule raising /etc/pve changes to level 12

Custom FIM rules match the path with the file field, chain off the stock FIM rules with if_sid, and use IDs in the 100000 to 120000 range. The stock parents are 554 for added, 550 for modified, and 553 for deleted. The shipped local_rules.xml contained only an example at 100001, so 100100 was used.

On the manager:

```bash
sudo tee -a /var/ossec/etc/rules/local_rules.xml > /dev/null << 'EOF'

<group name="local,syscheck,proxmox,">
  <rule id="100100" level="12">
    <if_sid>550,553,554</if_sid>
    <field name="file">^/etc/pve/</field>
    <description>Proxmox cluster configuration changed: $(file)</description>
  </rule>
</group>
EOF
```

Configuration tested before restarting, because a rule syntax error stops the manager and takes down all monitoring. A silent return means it parsed:

```bash
sudo /var/ossec/bin/wazuh-analysisd -t
```

```bash
sudo systemctl restart wazuh-manager
```

### 6.12 Pushover integration

The integrator daemon runs a script for each alert that meets its criteria. Three rules govern it, and breaking any of them fails silently or misleadingly. The script must live in /var/ossec/integrations. Its name must begin with custom-, or it is ignored with no error. It must be owned by root with group wazuh and mode 750, or it fails with an execution error in ossec.log rather than anything that looks like a Pushover problem.

The script receives the path to the alert as JSON, the api_key value, and the hook_url value as its first three arguments. Wazuh's integration block has only one credential field, api_key, so the Pushover API Token and User Key are stored together as TOKEN:USERKEY and split by the script. That keeps secrets out of the script. The script logs every send and every failure to integrations.log.

On the manager:

```bash
sudo tee /var/ossec/integrations/custom-pushover > /dev/null << 'EOF'
#!/usr/bin/env python3
import sys, json, urllib.parse, urllib.request, datetime

LOG = "/var/ossec/logs/integrations.log"

def log(msg):
    try:
        with open(LOG, "a") as f:
            f.write("{} custom-pushover: {}\n".format(datetime.datetime.now().isoformat(), msg))
    except Exception:
        pass

try:
    alert_file, api_key, hook_url = sys.argv[1], sys.argv[2], sys.argv[3]
    token, user = api_key.split(":", 1)
    with open(alert_file) as f:
        alert = json.load(f)
    rule = alert.get("rule", {})
    agent = alert.get("agent", {})
    level = int(rule.get("level", 0))
    path = alert.get("syscheck", {}).get("path")
    title = "Wazuh L{} {}".format(level, agent.get("name", "unknown"))
    lines = [rule.get("description", "no description")]
    if path:
        lines.append("Path: " + path)
    lines.append("Rule: {}  Agent: {}".format(rule.get("id", "n/a"), agent.get("id", "n/a")))
    data = urllib.parse.urlencode({
        "token": token,
        "user": user,
        "title": title[:250],
        "message": "\n".join(lines)[:1024],
        "priority": 1 if level >= 12 else 0,
    }).encode()
    with urllib.request.urlopen(urllib.request.Request(hook_url, data=data), timeout=10) as r:
        log("sent rule {} level {} status {}".format(rule.get("id"), level, r.status))
except Exception as e:
    log("ERROR: {}".format(e))
    sys.exit(1)
EOF
```

```bash
sudo chown root:wazuh /var/ossec/integrations/custom-pushover
```

```bash
sudo chmod 750 /var/ossec/integrations/custom-pushover
```

The integrations directory is itself restricted, so listing the file needs sudo. A plain ls returns permission denied, which is correct behavior:

```bash
sudo ls -l /var/ossec/integrations/custom-pushover
```

Result: -rwxr-x--- root wazuh.

The integration block was appended with placeholders, then the real values were entered with nano so they never entered the shell history:

```bash
sudo tee -a /var/ossec/etc/ossec.conf > /dev/null << 'EOF'

<ossec_config>
  <integration>
    <name>custom-pushover</name>
    <hook_url>https://api.pushover.net/1/messages.json</hook_url>
    <api_key>REPLACE_API_TOKEN:REPLACE_USER_KEY</api_key>
    <level>10</level>
    <alert_format>json</alert_format>
  </integration>
</ossec_config>
EOF
```

```bash
sudo nano /var/ossec/etc/ossec.conf
```

In nano, Alt+/ jumps to the end of the file. The api_key line holds both values: API Token, a colon, then User Key, with no spaces.

```bash
sudo grep -c "REPLACE_" /var/ossec/etc/ossec.conf
```

Result: 0.

```bash
sudo /var/ossec/bin/wazuh-analysisd -t
```

```bash
sudo systemctl restart wazuh-manager
```

```bash
sudo grep -i "integratord" /var/ossec/logs/ossec.log | tail -5
```

Earlier log lines read that remote integrations were not configured, from before the block existed. The new lines read that integratord started and was enabling the integration for custom-pushover.

The level 10 threshold is deliberate. Wazuh produces a large volume of low-level events by design, and a lower threshold would make the channel unusable. /etc/pve changes clear it because rule 100100 is level 12, and level 12 and above are sent as high priority.

### 6.13 End-to-end verification

On the host:

```bash
touch /etc/pve/fim-test-file
```

```bash
rm /etc/pve/fim-test-file
```

On the manager:

```bash
sudo tail -5 /var/ossec/logs/integrations.log
```

```
custom-pushover: sent rule 100100 level 12 status 200
custom-pushover: sent rule 100100 level 12 status 200
```

Two high-priority notifications arrived on the iPhone, 23 seconds apart, for the add and the delete. Each read "Proxmox cluster configuration changed" followed by the path, confirming that the $(file) variable in the rule description resolved correctly.

The complete chain is proven: a change on the host is caught in real time by the agent, rule 100100 fires on the manager, integratord runs the script, Pushover accepts it, and the phone receives it.

### 6.14 Outstanding

Both items were completed. Configuration Assessment and Vulnerability Detection baselines are recorded in 6.17. After one day, only rule 100100 had crossed the level 10 threshold, and the resulting refinements are in 6.15.

### Phase 6 screenshots

phase6-01-vm-hardware.png, the VM 202 Hardware tab

phase6-01b-storage-layout.png, installer storage summary with the root volume extended

phase6-02-install-summary.png, password redacted

phase6-03-dashboard-first-login.png

phase6-04-agent-connected.png, the connection line in the host agent log

phase6-04b-agent-control-list.png

phase6-05-fim-detection.png, real-time add and delete alerts

phase6-06-all-agents-active.png, dashboard Agents view

phase6-09a-noise-before.png, the lrm_status counts

phase6-09b-noise-after.png, the 253 and 254 counts

phase6-09c-custom-rule.png, rule 100100

phase6-09d-pushover-alert-phone.png

phase6-09e-integrations-log.png, both status 200 sends

phase6-10a-vulnerability-detection.png, pending

phase6-10b-sca-score.png, pending

### 6.15 Addendum: rule refinements from the first day of real alerts

After one overnight period, seven notifications had been sent: two from testing and five from a single event. All five came from the same 52 millisecond window at 04:22 local time, when authkey.pub, authkey.pub.old, a temporary file, and priv/authkey.key were rewritten together.

This is Proxmox rotating the key that signs authentication tickets for the API, web interface, and console sessions. It happens every 24 hours by design, so that a stolen key is usable for about 26 hours at most. Anyone holding that key could create tickets for any user, which makes it the most sensitive file in /etc/pve. Ignoring it would have been the wrong fix.

A second finding came from a browser freeze that required logging back in. That login rewrote /etc/pve/priv/tfa.cfg, the two-factor authentication file, and triggered a notification. A clean second login confirmed that every successful login writes this file. The most likely reason is TOTP replay protection, recording which code was just used. That is observed behavior rather than documented behavior.

Four child rules were added under rule 100100:

```xml
<group name="local,syscheck,proxmox,">
  <rule id="100101" level="3">
    <if_sid>100100</if_sid>
    <field name="file">\.tmp\.\d+$</field>
    <description>Proxmox transient temp file in /etc/pve: $(file)</description>
  </rule>
  <rule id="100102" level="9">
    <if_sid>100100</if_sid>
    <field name="file">^/etc/pve/authkey\.pub</field>
    <description>Proxmox ticket signing public key rotated: $(file)</description>
  </rule>
  <rule id="100103" level="12">
    <if_sid>100100</if_sid>
    <field name="file">^/etc/pve/priv/authkey\.key$</field>
    <description>Proxmox ticket signing key rotated (expected once daily): $(file)</description>
  </rule>
</group>

<group name="local,syscheck,proxmox,">
  <rule id="100104" level="12">
    <if_sid>100100</if_sid>
    <field name="file">^/etc/pve/priv/tfa\.cfg$</field>
    <description>Proxmox web UI login with two-factor, or two-factor settings changed: $(file)</description>
  </rule>
</group>
```

The temporary file rule comes first because a file such as authkey.pub.old.tmp.1883 matches both it and the public key rule, and the first match wins.

Rotation was forced to test the rules, using a method described by Proxmox staff. Making the key appear 25 hours old causes pvestatd to rotate it within seconds:

```bash
touch -d "25 hours ago" /etc/pve/authkey.pub*
```

The temporary file rule did not fire during that rotation, so it was tested separately:

```bash
touch /etc/pve/fim-probe.tmp.12345 && sleep 5 && rm /etc/pve/fim-probe.tmp.12345
```

| Rule | Level | Matches | Pushed | Proven by |
|---|---|---|---|---|
| 100100 | 12 | Any other /etc/pve change | Yes | fim-test-file |
| 100101 | 3 | Temporary files | No | fim-probe.tmp.12345 |
| 100102 | 9 | authkey.pub and authkey.pub.old | No | Forced rotation |
| 100103 | 12 | priv/authkey.key | Yes, once daily | Forced rotation |
| 100104 | 12 | priv/tfa.cfg | Yes, on every login | Two separate logins |

The same rotation that produced five high-priority notifications before these rules produced one afterward.

### 6.16 The daily heartbeat

Rule 100103 turns key rotation into a daily heartbeat. One notification should arrive every morning around 04:22. If it arrives, the entire chain from the host agent to the phone was proven working within the last 24 hours. If it does not arrive, something in the pipeline is broken. If it arrives at an unexpected time, or twice, someone changed a key.

Rule 100104 turns each web interface login into an alert. For a hypervisor with one administrator, a login that was not yours is exactly what should be reported, and only a login that passed the second factor fires it.

### 6.17 Baselines recorded

Configuration Assessment for STEELBYTE-R320 against the CIS Debian Linux 13 Benchmark: 43 percent, with 80 passed, 105 failed, and 22 not applicable. That benchmark targets general-purpose servers, and several failures, such as separate partitions for /tmp and /home, are not reasonable on a running hypervisor. Triage of real versus accepted failures belongs with Phase 8.

Vulnerability Detection before patching: 512 critical, 2,735 high, 1,691 medium, 147 low, and 2,143 pending evaluation. Ubuntu-RIP-01 accounted for 5,528, mostly from two kernel packages counted separately.

### 6.18 Startup and reliability changes

The manager's start limit was raised from 45 seconds to 10 minutes, and VM 202 now starts first on host boot. Both are described in Phase 3, where the failure was found.

## Phase 7: Demilitarized Zone Segmentation

Status: Planned. Not yet executed. The procedure below is carried forward from revision 2 and should be re-verified against the environment before running.

Established since revision 2: the Wazuh server is at 10.10.50.202 on the server VLAN. The narrow firewall exception for agents on the new segment must permit TCP **** and **** to that address only.

### Rationale

Services reachable from the public internet should not share a broadcast domain with management interfaces, workstations, and the monitoring platform. The design goal is that compromise of an internet-facing service yields an attacker a segment with no route to anything of value.

This is the control that most directly limits the consequence of the exposure decision recorded in Phase 5. Complete it before GLPI is exposed.

### 7.1 Design the segment

Define a VLAN identifier and subnet dedicated to internet-facing service backends. Record both in your network documentation before configuring anything.

### 7.2 Configure the switch

On the Catalyst 3850, create the VLAN and add it to the allowed list on the trunk port carrying traffic to the Proxmox host.

```bash
show vlan brief
```

```bash
show interfaces trunk
```

### 7.3 Configure pfSense

Create the VLAN interface, assign it, configure the subnet, and enable it.

### 7.4 Write the firewall rules

This is the part that provides the actual security benefit and the part most commonly done incompletely.

Permit outbound internet access as required by the services. Permit the specific inbound traffic from the reverse proxy. Permit the specific traffic required for Wazuh agents to reach the Wazuh server. Deny all traffic to every other internal subnet.

Order matters in pfSense rule processing. The deny rule covering other internal networks must precede any broad permit rule, or it will never be evaluated.

The Wazuh exception is a deliberate hole in the segmentation. Write it as narrowly as possible, restricted to the Wazuh server address and the specific ports required, rather than as a general permit to the management network.

### 7.5 Migrate the Jellyfin guest

Change the virtual machine network interface to the new VLAN, update its address configuration, and update the Caddy upstream address to match.

Test external access before proceeding.

### 7.6 Verify the segmentation

This step is the point of the phase. From the migrated guest, attempt to reach the Proxmox management interface, the Wazuh dashboard, and a workstation on the internal network. Every attempt should fail.

A segment you have not tried to escape from is a segment you have not verified.

### 7.7 Expose GLPI

Only after verification, migrate GLPI into the segment and add it to the reverse proxy configuration.

### Known issues

Migrating a guest to a new VLAN without updating its address configuration produces a machine that appears to run but is unreachable, easily mistaken for a firewall rule problem.

Reverse proxy upstream addresses must be updated, or the proxy returns gateway errors while the guest is healthy.

A rule set that permits intended traffic but does not explicitly deny inter-VLAN traffic provides the appearance of segmentation without the substance.

### Phase 7 screenshots

phase7-01-switch-vlan-config.png, the VLAN created and trunked.

phase7-02-pfsense-vlan-interface.png, the interface assigned and enabled.

phase7-03-pfsense-firewall-rules.png, the complete ordered rule set.

phase7-04-vm-network-config.png, the guest attached to the new VLAN.

phase7-05-segmentation-test-failed.png, failed connection attempts from the segment to internal resources. This is the most important screenshot in the document.

phase7-06-jellyfin-external-access.png, the service still reachable externally after migration.

## Phase 8: Scheduled Security Auditing with Lynis

Status: Planned. Not yet executed. The procedure below is carried forward from revision 2 and should be re-verified against the environment before running.

### Rationale

Lynis produces a scored audit against a hardening baseline, giving a measurable posture figure and a prioritized remediation list. Unlike everything else here it produces a report to read rather than an alert to react to.

### 8.1 Install

```bash
apt install lynis
```

Repeat on each Linux guest.

### 8.2 Baseline

```bash
lynis audit system
```

Record the hardening index. This figure is the baseline later runs are measured against, and it is a useful portfolio artifact because it demonstrates measurable improvement over time.

### 8.3 Schedule

Create a monthly cron entry running the audit in non-interactive mode, writing the report to a known location. Verify the scheduled run produces a report before trusting the schedule.

### 8.4 Deliver

Full reports are too long for a push notification. Use a wrapper script that runs the audit, extracts the hardening index and the counts of suggestions and warnings, and posts that summary to Pushover, leaving the full report on disk.

The push tells you the score moved. The report tells you why.

### Known issues

An unattended run without the appropriate non-interactive options hangs waiting for input and produces no report, with no obvious sign anything is wrong.

Lynis suggestions are generic hardening recommendations, not environment-specific findings. Some will not apply to a hypervisor. Treat the list as a prompt for judgment rather than a checklist to clear to zero.

## Phase 9: Suricata Intrusion Detection on the Demilitarized Zone

Status: Planned. Not yet executed. The procedure below is carried forward from revision 2 and should be re-verified against the environment before running.

### Rationale and placement

Suricata was moved here from the WAN interface, and reordered last, for a specific reason. The only inbound service is TLS encrypted, and Suricata cannot inspect encrypted traffic. Behind a default-deny firewall with a single port forward, a WAN-side sensor spends its time logging scanners bouncing off a closed door.

On the demilitarized zone interface created in Phase 7, it sees the decrypted reverse proxy to backend traffic. That is where request content is actually inspectable, and where a compromised backend attempting lateral movement would be visible.

Be clear-eyed about value. This is the lowest security return per hour of work on the list and carries the highest maintenance burden. It is retained primarily for its coursework and portfolio value, which is a legitimate reason, just not a security one.

### 9.1 Install the package

System, then Package Manager, then Available Packages, then Suricata.

Install only through the pfSense package manager. A stock Suricata binary from the upstream FreeBSD ports collection does not contain the custom alert-pf blocking plugin used by pfSense, and blocking fails silently with an error referencing a missing output module named alert-pf.

### 9.2 Global settings and rules

Enable rule sets under Services, then Suricata, then Global Settings. Emerging Threats Open is a reasonable free starting point.

Each enabled category consumes memory. Enable selectively rather than everything available.

Set a rule update schedule and enable the Live Reload option. This matters if you later move to inline mode, where rule updates otherwise cause the monitored interface to cycle down and up, which has been reported as an outage during updates.

### 9.3 Add the demilitarized zone interface in detection-only mode

Services, then Suricata, then Interfaces, then Add. Select the VLAN interface from Phase 7.

Leave Block Offenders disabled. This is the documented correct procedure, not excess caution. Enabling blocking immediately after installation reliably breaks normal traffic through false positive matches.

Monitor one interface. Each additional interface increases resource consumption.

### 9.4 Tune

Run in detection-only mode for several weeks. Review the Alerts tab to learn which rules fire against normal traffic here.

Use SID Management to disable rules producing false positives. Configure log rotation to prevent alert logs exhausting disk space.

### 9.5 Enable blocking after tuning

In legacy mode, Suricata operates as a classic intrusion detection system with blocking. When a rule triggers, the offending address is added to the pf blocking table and subsequent packets are dropped until the timeout expires, defaulting to 15 minutes. In inline mode, Suricata inserts itself into the packet path using netmap, and every packet passes through the engine before a pass or drop decision.

Legacy mode is the correct starting choice. Inline mode is not available on all network interface card types and introduces the interface cycling described in 9.2.

Verify the pass list contains the interface address with a /32 netmask, the gateway address with a /32 netmask, and any configured DNS server addresses. These defaults prevent the firewall blocking its own connectivity and rarely need modification beyond additions.

### 9.6 Forward alerts to Wazuh

Rather than a separate notification path, forward the Suricata alert log to the Wazuh server from Phase 6. Wazuh ships a documented integration for network intrusion detection alerts from Suricata, placing network and host alerts in one correlated view rather than two disconnected ones.

### Known issues

Enabling blocking before tuning breaks normal traffic. This is the most common complaint about the package.

Blocking has been reported as failing on some version combinations, generating correct alerts while allowing traffic through. Test from an external address rather than assuming.

Legacy mode blocks expire by default, so a block you observed may be gone before you investigate it.

### Phase 9 screenshots

phase9-01-package-install.png, Suricata installed.

phase9-02-global-settings.png, rule sources and Live Reload.

phase9-03-dmz-interface-config.png, the interface added with Block Offenders disabled.

phase9-04-alerts-tab.png, captured alerts during tuning.

phase9-05-sid-management.png, a false positive being suppressed.

phase9-06-wazuh-suricata-alerts.png, network alerts appearing in the Wazuh dashboard.

## Consolidated Screenshot Guidance

Capture the failure state as well as the success state. A screenshot of a blocked connection, a rejected authentication, or a caught change demonstrates that a control works. A green dashboard demonstrates only that software is installed.

The strongest artifacts from the completed phases are the ones that show a problem being found and then fixed: phase2-03-wrong-unit-diagnosis.png, phase6-09a-noise-before.png followed by phase6-09b-noise-after.png, and phase6-09d-pushover-alert-phone.png as the end-to-end proof.

Redact before committing: the Pushover User Key, the API Token, the email-to-push address, the Wazuh passwords, the base64 body line in notifications.cfg, and any public addresses. Internal 10.10.x.x addresses may also be blurred if the repository is public.

Name files by phase and sequence as listed in each phase, so repository order matches build order.

## Outstanding Risk Register

Backup remains unaddressed, deferred by choice. Snapshots on the same ZFS pool as the running guests are not a backup and will not survive pool failure or a host compromise. This is the largest remaining risk in the environment.

Public exposure of Jellyfin is retained by choice. The upstream project recommends a VPN instead and does not document a secure public configuration. WireGuard is already deployed and would remove the exposure entirely, at the cost of requiring the tunnel on every client and ending casual sharing. Phases 5 and 7 are therefore load-bearing.

The Jellyfin library is likely the only copy of that media. It sits on the same pool as everything else, so it survives a VM failure but not a pool failure.

The library lives inside the host's root dataset. A root snapshot rollback would also roll back the library, and a Proxmox reinstall would erase it. Moving it to its own dataset, such as rpool/media, would separate it from the operating system.

VM 200 is internet-facing and has write access to that host directory through virtiofs. A compromised Jellyfin could fill the host's root filesystem. A separate dataset with a quota would contain that. This belongs with Phase 7.

Wazuh vulnerability results for STEELBYTE-R320 and Ubuntu-RIP-01 do not reflect patching, because of an open upstream defect in Wazuh 4.14.x. Findings must be verified against the package inventory before being acted on. Re-test after the next Wazuh release.

VM 200 keeps [version] as its fallback kernel, so its kernel CVEs are counted twice. This is a reporting artifact, not additional exposure.

pre-phase3 snapshots exist on the root dataset and on VMs 200, 201, and 202. Delete them after about a week of stable running.

The fail2ban detection-to-ban chain has not been tested from an address outside the ignore list.

The fail2ban ignore list exempts all of 10.10.65.0/24, so the jail does not protect against a compromised device on the main client subnet.

Wazuh components are excluded from automatic patching. The server repository is disabled and every agent is held at [version], and also blacklisted in unattended-upgrades on the guests. Upgrades must be done deliberately, manager first, then agents to the same version.

The Wazuh manager depends on a drop-in override raising its start limit to 10 minutes. Removing that file reintroduces the post-reboot failure.

Coursework virtual machines 101 and 102 are not monitored by Wazuh.

Caddy runs on VM 200 as a native package. Its access log location and format are unverified. Required before Phase 4.

The Jellyfin version is unrecorded. Required before Phase 5.

## Lessons Learned

A control reporting zero is not a control reporting safety. The fail2ban jail showed zero failures for six days because it was watching pveproxy while pvedaemon writes the authentication failures. Reading the real log, rather than the jail's own status, exposed it.

A configuration that is consistent with itself can still be wrong. The filter and the journal match both named pveproxy, which is exactly why nothing looked broken.

Check the exemptions before lengthening a ban. The main client subnet was missing from the ignore list, and a multi-day escalating ban would have locked the primary workstation out of the hypervisor.

Prove enforcement at the enforcement layer. The jail listed a banned address while iptables showed nothing. The rule was in nftables, the configured backend. Checking only the tool's own report would have given either false confidence or a false alarm.

Look for noise before making alerts loud. Raising /etc/pve to level 12 without first checking the alert log would have paged the phone every few seconds from a status file that changes on its own.

Verify interface labels against the interface, not the documentation. The Proxmox configuration file calls it match-severity, but the web interface presents it as a rule added under a Match Rules tab.

Chain dependent commands so they stop at the first failure. Running dependent steps separately let one stale package index turn into five confusing errors. A single chain with set -e stops where the real problem is.

Pin agent versions to the manager. A Wazuh agent newer than its manager will not connect, and an unpinned repository will eventually upgrade past it.

A dashboard is a claim, not a fact. Wazuh reported vulnerabilities against package versions that were no longer installed. Only querying the package inventory, the manager's database, and the vulnerability index separately showed which one was wrong.

Test the reboot, not only the restart. Every manual restart of the Wazuh manager succeeded. Only a full host reboot, with every virtual machine competing for resources, exposed a 45 second start limit.

Understand a recurring event before suppressing it. The daily key rotation looked like noise, but it involves the most sensitive file in /etc/pve. Reclassifying it into a single expected notification turned it into a daily heartbeat instead of a blind spot.

Unexplained disk usage deserves an answer before a rollback plan relies on it. The root dataset held 717 GB of live media, which changes what a root rollback would do.

Correct a wrong conclusion as soon as evidence contradicts it. Two explanations for the vulnerability counts, stale inventory and unfixed upstream CVEs, were each disproven by the next query. Recording the wrong turns alongside the answer is part of an honest record.

## Sources

Proxmox VE Administration Guide, Notifications chapter, version [version], at pve.proxmox.com. Webhook target options, Handlebars templating properties and helpers, matcher rules, and the notification events table.

Proxmox VE wiki, Fail2ban page, at pve.proxmox.com/wiki/Fail2ban. Jail configuration, the systemd backend requirement, the pvedaemon based filter definition, and the note that rsyslog is not installed by default from Proxmox VE 8 onward.

Proxmox Support Forum, fail2ban and webhook configuration threads. The missing /var/log/daemon.log failure mode, Pushover webhook body construction, secrets namespace usage, and the escape helper requirement.

fail2ban project changelog. Addition of Proxmox web interface support to the packaged filter set in version [version].

Pushover pricing and licensing documentation, at pushover.net.

ntfy configuration documentation and known issues pages, at docs.ntfy.sh. iOS instant notification limitations, which informed the decision against self-hosting this channel.

Wazuh documentation, Quickstart, at documentation.wazuh.com. Version 4.14 installation, hardware requirements, supported operating systems, credential retrieval, and the repository disabling recommendation.

Wazuh documentation, Deploying Wazuh agents on Linux endpoints. Repository setup, the WAZUH_MANAGER deployment variable, and holding the package state.

Wazuh documentation, Creating custom FIM rules and custom rules reference. The file field for path matching, if_sid chaining from stock FIM rules, and the 100000 to 120000 custom rule ID range.

Wazuh documentation, External API integration. Integrator script location, the custom- naming requirement, root and wazuh group ownership with mode 750, and the integration block options.

Wazuh community discussions on custom integrations. The argument order passed to integration scripts and the integratord debug and log locations.

CrowdSec documentation, firewall bouncer pages, at docs.crowdsec.net. Referenced by the planned Phase 4.

Jellyfin project networking documentation, at jellyfin.org, and National Vulnerability Database entry CVE-2025-32012. Referenced by the planned Phase 5.

Netgate Forum and pfSense bug tracker, Suricata package threads. Referenced by the planned Phase 9.

Proxmox VE wiki, System Software Updates, and Proxmox Support Forum threads on safe updates and unattended-upgrades. apt full-upgrade as the documented method, and staff notes on unattended-upgrades origins.

Proxmox VE Manual, datacenter.cfg, and forum threads on update notifications. The package-updates notify option, its deprecation note, and subscription gating.

Proxmox Support Forum, authkey rotation. The 24 hour rotation of the ticket signing key and its security rationale, and the forced rotation method.

Proxmox Support Forum, Using ZFS snapshots on rpool/ROOT/pve-1. Root dataset snapshots before upgrades and the EFI partition limitation.

Proxmox Support Forum, VirtioFS and snapshots, and libvirt virtiofs documentation. Snapshot limitations with virtiofs and the fact that shared files are not captured.

Ubuntu needrestart patch notes and Launchpad bugs 2004203 and 2063442. Automatic service restarts on Ubuntu 24.04.

Debian bug 920340 and the unattended-upgrades README. Configuration file prompts, allowed origins, and the Package-Blacklist option.

Ubuntu Community Help Wiki, RemoveOldKernels. Kernel autoremove protection.

Wazuh GitHub issues 24131, 25663, 38876, and 38357, and the Wazuh mailing list. Stale vulnerability results after package upgrades, the index deletion workaround, and the open 4.14 defect in which no standard reset forces re-evaluation.

Drafted with AI assistance from my own migration work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the migration README for details on how AI was used during this project.

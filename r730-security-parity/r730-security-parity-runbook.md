# R730 Security Parity and Power Recovery Runbook

**Systems:** Dell PowerEdge R320 (Proxmox host, 10.10.50.10), Dell PowerEdge R730 (Proxmox host, 10.10.50.11), Proxmox VMID 202 (Wazuh manager, 10.10.50.202)
**Plan items:** power recovery after a surge, Wazuh stack upgrade, R730 security monitoring to match the R320
**Completed:** October 15, 2026, with follow-ups open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version].

## Purpose

This runbook documents the work that followed a power surge, written so another technician could repeat it:

- Part A: power restore policy on both hosts
- Part B: compare the R730 with the R320
- Part C: upgrade the Wazuh stack on VMID 202
- Part D: make the indexer retry after a failed start
- Part E: bring the R730 to parity with the R320

## Final State

Both hosts have a power restore policy of always on.

VMID 202 runs the indexer, manager, Filebeat, and dashboard at the same release, all held, with the Wazuh package source disabled between upgrades. The indexer has two systemd drop-ins: a five-minute start limit from an earlier fix, and a retry 30 seconds after a failed or timed-out start.

The R730 has:

- A Wazuh agent at the manager's release, held, connected to 10.10.50.202
- The R320's agent monitoring blocks: file integrity on `/etc/pve`, SSH keys, SSH, cron, and systemd unit folders, the iDRAC event log check every five minutes, a fifteen-minute load check, and the audit log
- `auditd` with the R320's service account audit rules
- `zfs-health-check.timer` and its check script, covering every pool
- The R320's Proxmox notification setup, with the push endpoint
- fail2ban, the Proxmox firewall, and key-only SSH, which it already had

## Part A: Power Restore Policy

### A.1 Read what happened

After the surge the R320 stayed off until its power button was pressed. On the R320 its power restore policy read as previous, meaning it returns to whatever state it was in, and the hardware event log had no entry for the outage.

### A.2 Set and check the policy

The R320's policy was set to always on. The R730's was read and was already always on.

The R320 waits 120 seconds after boot before starting its guests (`startall-onboot-delay: 120`). This delay is separate from the power restore policy and worked as designed. On the R730 the management jump host is set not to start at boot.

## Part B: What the R730 Was Missing

The R320 and R730 were compared.

| Item | R320 | R730 before |
|---|---|---|
| fail2ban, web interface and SSH | Yes | Yes |
| Proxmox firewall | Yes | Yes |
| Key-only SSH | Yes | Yes |
| Wazuh agent | Yes | No |
| auditd and audit rules | Yes | No |
| net-tools | Yes | No |
| iDRAC event log check | Yes | No |
| ZFS health check and timer | Yes | No |
| Proxmox push notifications | Yes | No |

The intrusion prevention agent was left out on purpose. It runs on the internet-facing media server, and the R730 is not reachable from the internet.

The R320's agent was one patch release newer than the manager. It had been upgraded by a routine full upgrade while it was not held. It was held first:

**R320:**

```bash
apt-mark hold wazuh-agent && apt-mark showhold
```

## Part C: Upgrade the Wazuh Stack

### C.1 Start the indexer

The indexer had timed out at boot after the outage. This block shows the start limit drop-in and the reason for the failure, then starts the indexer and waits for it to answer.

**VMID 202:**

```bash
sudo bash -c 'echo "== timeout drop-in =="; systemctl cat wazuh-indexer | grep -iE "^# /|Timeout"; echo "== why it failed this boot =="; journalctl -b -u wazuh-indexer --no-pager | tail -25; echo "== starting =="; systemctl start wazuh-indexer; for i in $(seq 1 72); do c=$(curl -sk -o /dev/null -w "%{http_code}" https://127.0.0.1:****); [ "$c" = 401 ] && break; sleep 5; done; echo "indexer $(systemctl is-active wazuh-indexer), HTTP $c after $((i*5)) seconds"; curl -sk --cert /etc/wazuh-indexer/certs/admin.pem --key /etc/wazuh-indexer/certs/admin-key.pem "https://127.0.0.1:****/_cluster/health?pretty" | grep -E "\"status\"|unassigned_shards\""'
```

An HTTP 401 means the indexer is up and asking for a login. The cluster status must be green or yellow before the upgrade.

### C.2 Snapshot

A snapshot of VMID 202 named `pre-wazuh-[version]` was taken on the R320 before the upgrade.

### C.3 Upgrade

**VMID 202:**

```bash
sudo bash /home/****/wazuh-stack-upgrade.sh
```

On VMID 202 the script carries a file name with the release number in it. It is published here as scripts/wazuh-stack-upgrade.sh.

The script, in order:

1. Checks that the manager is at the expected release, the cluster answers green or yellow with the admin certificate, and at least 4 GB is free
2. Enables the Wazuh package source and finds the target release of each package
3. Backs up the manager configuration, integrations, Filebeat configuration and module, indexer and dashboard settings, and the custom CrowdSec index template
4. Stops Filebeat and the dashboard, backs up the indexer security configuration, limits shard allocation to primaries, flushes, and stops the manager
5. Upgrades the indexer, applies the security configuration, re-enables allocation, and waits for health
6. Upgrades the manager
7. Updates the Filebeat module, keeping any local module file that differs, downloads the alerts template for the new release, upgrades Filebeat, and runs its pipeline and index setup
8. Upgrades the dashboard
9. Reports any new package default files next to the kept ones, then verifies every package, the cluster health, the custom template, the dashboard, the manager release, and the agent list
10. On exit, holds every package again and disables the Wazuh package source

The first attempt stopped at step 1:

```
FAIL indexer not answering with the admin certificate (health: red)
```

Nothing was changed. Once the indexer had finished recovering, the upgrade ran to completion. Result: indexer, manager, and dashboard at the new release, cluster green, all four agents active, packages held, package source disabled.

## Part D: Indexer Retry After a Failed Start

Restart=on-failure covers a start-up timeout, and its default wait before a retry is very short, so this sets 30 seconds. The block checks the setting took effect and removes the file if it did not. It does not restart the indexer.

**VMID 202:**

```bash
sudo bash -c 'D=/etc/systemd/system/wazuh-indexer.service.d; F=$D/restart-on-failure.conf; LOG=/var/log/wazuh-indexer-restart-fix.log; log(){ echo "$(date "+%F %T") $*" | tee -a $LOG; }; mkdir -p $D; printf "# Author: SteelByte  2026-10-15\n# Retry the indexer if it fails or times out while every VM is booting\n[Service]\nRestart=on-failure\nRestartSec=30s\n" > $F; systemctl daemon-reload; R=$(systemctl show wazuh-indexer -p Restart --value); S=$(systemctl show wazuh-indexer -p RestartUSec --value); T=$(systemctl show wazuh-indexer -p TimeoutStartUSec --value); if [ "$R" = on-failure ]; then log "OK Restart=$R RestartSec=$S TimeoutStart=$T"; else log "FAIL Restart=$R, removing $F"; rm -f $F; systemctl daemon-reload; exit 1; fi; systemctl cat wazuh-indexer | grep -E "^# /|^Restart|^TimeoutStart"; echo "indexer $(systemctl is-active wazuh-indexer)"'
```

Expected: `OK Restart=on-failure RestartSec=30s TimeoutStart=5min`, then `indexer active`.

## Part E: R730 Parity

### E.1 Bundle the R320's files

The bundle is readable by root only. The listing shows file names, not contents.

**R320:**

```bash
umask 077; tar czf /root/r320-parity.tgz --ignore-failed-read -C / usr/local/sbin/check-idrac-sel.sh usr/local/sbin/check-zfs-health.sh etc/systemd/system/zfs-health-check.service etc/systemd/system/zfs-health-check.timer etc/audit/rules.d/70-service-shell.rules var/ossec/etc/authd.pass etc/pve/notifications.cfg etc/pve/priv/notifications.cfg && tar tzf /root/r320-parity.tgz
```

The R320 has no `authd.pass`, so tar warned about it and went on.

### E.2 Copy the bundle and the script to the R730

The bundle goes from the R320 to the R730 through the desktop, and the R320's copy is deleted.

**Desktop:**

```powershell
$dl = (New-Object -ComObject Shell.Application).Namespace('shell:Downloads').Self.Path; scp -3 root@10.10.50.10:/root/r320-parity.tgz root@10.10.50.11:/root/; scp "$dl\r730-security-parity.sh" root@10.10.50.11:/root/; ssh root@10.10.50.10 "rm -f /root/r320-parity.tgz && echo bundle removed from R320"
```

### E.3 Run the parity script

**R730:**

```bash
bash /root/r730-security-parity.sh
```

It must end with `RESULT: R730 SECURITY PARITY APPLIED`. The first run stopped:

```
manager port **** reachable
manager port **** reachable
R320 files unpacked to /root/r320-parity
FAIL package install
```

Nothing had changed except unpacking the bundle, so the script could be run again as it was.

### E.4 Show apt's real error

**R730:**

```bash
apt-get update 2>&1 | grep -vE '^(Hit|Get|Ign):' | tail -15; echo "exit=$?"; echo "== enabled repo files =="; grep -rHvE '^\s*(#|$)' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | sed -E 's/(token|key|pass[a-z]*)=[^ ]+/\1=****/Ig'
```

It showed two problems. DNS on the R730 still pointed at a resolver on the network it had been set up on before the lab. Its Proxmox package source named bookworm, the release before the one Proxmox VE 9 is built on, which is trixie.

### E.5 Fix DNS and the package source

The block backs up `resolv.conf` and the package source folder, sets DNS to the firewall through Proxmox's own command, checks that a Debian mirror resolves and puts the old file back if not, moves the old package source into the backup, writes the trixie no-subscription source, and stops if `apt-get update` shows any error or warning.

**R730:**

```bash
LOG=/var/log/r730-dns-repo-fix.log; log(){ echo "$(date '+%F %T') $*" | tee -a $LOG; }; B=/root/dns-repo-backup-$(date +%Y%m%d-%H%M%S); mkdir -p $B; cp -a /etc/resolv.conf /etc/apt/sources.list.d $B/; log "current resolv.conf:"; grep -v '^#' /etc/resolv.conf | tee -a $LOG; if pvesh set /nodes/****-hv01/dns --dns1 10.10.50.1 --search lab.local && getent hosts deb.debian.org >/dev/null; then log "OK DNS via 10.10.50.1 resolves deb.debian.org"; else cp -a $B/resolv.conf /etc/resolv.conf; log "FAIL DNS via 10.10.50.1, resolv.conf restored"; exit 1; fi; if [ -f /etc/apt/sources.list.d/pve-no-subscription.list ]; then mv /etc/apt/sources.list.d/pve-no-subscription.list $B/pve-no-subscription.list.bookworm; log "removed old bookworm repo line"; fi; printf 'Types: deb\nURIs: http://download.proxmox.com/debian/pve\nSuites: trixie\nComponents: pve-no-subscription\nSigned-By: /usr/share/keyrings/proxmox-archive-keyring.gpg\n' > /etc/apt/sources.list.d/proxmox.sources; if apt-get update 2>&1 | tee -a $LOG | grep -E '^(E|W):'; then log "FAIL apt update has errors above; old repo file is in $B"; exit 1; else log "OK apt update clean"; fi
```

Expected last line: `OK apt update clean`. This only refreshes the package lists. It does not install updates.

### E.6 Run the parity script again

**R730:**

```bash
bash /root/r730-security-parity.sh
```

Observed:

```
auditd, net-tools installed
wazuh-agent [version] installed
wazuh-agent held
agent monitoring blocks added
audit rules loaded
zfs-health-check.timer enabled
iDRAC event log check works
agent STEELBYTE-R730 connected to 10.10.50.202
status=OK pool=tank health=ONLINE counters=0 data=clean scrub_bad=0 scrub_age_days=4
Pushover webhook present
Pushover test sent, check your phone
copied R320 files and bundle removed
--- summary
wazuh-agent active
auditd active
fail2ban active
pve-firewall active
zfs-health-check.timer active
wazuh-agent [version], held: 1
RESULT: R730 SECURITY PARITY APPLIED
```

There was no line about an enrollment password, because the R320 has none. The agent registered without one, as the R320's did.

### E.7 Check the manager side

**VMID 202:**

```bash
sudo /var/ossec/bin/agent_control -l
```

Expected: the manager and five agents, with the R730 active.

## Issues

### The R320 did not power on after the surge

**Symptom:** the R320 stayed off until its power button was pressed.
**Cause:** its power restore policy was set to the previous state.
**Fix:** set to always on. Not yet proven with a power cord test.

### Agent newer than the manager

**Symptom:** the R320's agent was one patch release newer than the manager.
**Cause:** a routine full upgrade upgraded the agent because it was not held.
**Fix:** held the agent, upgraded the manager stack in Part C, and installed the R730's agent at the same release, held.

### The upgrade stopped on a red cluster

**Symptom:** the upgrade script's pre-check failed with cluster health red.
**Cause:** the indexer had only just been started after failing at boot, and was still recovering.
**Fix:** the script changed nothing. The upgrade was run again after the indexer recovered, and Part D was added so a timed-out start retries by itself.

### The parity script's first run failed without a reason

**Symptom:** `FAIL package install` with no apt error.
**Cause:** the script sent apt's output to nowhere. The real causes were a resolver that no longer existed and a package source for the wrong Debian release.
**Fix:** E.4 to show the error, E.5 to fix both, then the script run again unchanged.

## Open Items

- Make the seventeen Wazuh rule descriptions that name the R320 server-neutral, except the ones that are really about the R320
- Raise the indexer's memory toward Wazuh's guidance of half the system's memory, as its own change with a restart
- Run a normal Proxmox update on the R730
- Prove the R320's always-on setting with a power cord test
- Delete the `pre-wazuh-[version]` snapshot once the upgrade has proven stable
- Confirm the R730's test push arrived and the R730 shows active in the manager's agent list
- Add an R730 firewall rule if anything on VMID 202 needs to reach the R730 itself
- Log this work in GLPI

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

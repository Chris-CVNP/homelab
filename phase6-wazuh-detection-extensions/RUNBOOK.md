# Runbook: Wazuh Detection and Alerting (Phase 6 Extensions 6C through 6O)

Author: SteelByte. Revision 2.0, 2026-10-05.

Sensitive data notice: software versions and port numbers are left out on purpose, and remote access is described only in general terms. Public IP addresses, internet-facing ports, account names, keys, and credentials are masked. Internal addresses appear as named placeholders such as `<wazuh-manager>`, `<proxmox-host>`, `<vm-200>`, `<vm-201>`, `<firewall>`, `<switch>`, and `<honeypot-address>`. Account names appear as `<admin-user>`. This level of detail follows instructor feedback on the repository: keep remote access, versions, and port mapping general.

## 1. Purpose and Scope

This runbook covers how to deploy, verify, operate, and roll back the detection and alerting added in Phase 6 extensions 6C through 6O. The README in this folder records what was done and in what order. This document is for doing it again or keeping it running.

In scope: the Wazuh manager's custom rules and decoders, the log feeds from the firewall and switch, the agents' extra monitoring, threat-intelligence lists, VirusTotal lookups, and the honeypot.

Out of scope: the original Wazuh install, CrowdSec, and backup server alerts.

## 2. System Map

| System | Placeholder used in commands | Role in this work |
|---|---|---|
| Wazuh manager (VM 202) | `<wazuh-manager>` | Rules, decoders, lists, integrations, syslog listener |
| Proxmox host (Dell R320) | `<proxmox-host>` | Agent, hardware log check, honeypot container host |
| VM 200 (media server, reverse proxy, CrowdSec) | `<vm-200>` | Agent, real-time `/etc` monitoring, auditd |
| VM 201 (GLPI helpdesk) | `<vm-201>` | Agent, auditd. No sudo; use a root shell |
| pfSense firewall | `<firewall>` | Sends firewall, login, and DNS logs by syslog |
| Cisco Catalyst 3850 | `<switch>` | Sends switch logs by syslog |
| Windows desktop | `<desktop>` | Agent and Sysmon |
| Honeypot container | `<honeypot-address>` | OpenCanary; log read by the Proxmox host's agent |

Alert path: log source, then agent or syslog, then Wazuh manager rules, then the Pushover integration for any rule at level 10 or higher.

## 3. Rules That Always Apply

1. Never print `/var/ossec/etc/ossec.conf`. It holds the Pushover and VirusTotal keys. To inspect it, filter the secret lines out in the command itself.
2. Never type a key or password into a command line or a chat. `add-virustotal.sh` asks for the key at a hidden prompt.
3. Deliver scripts as files and verify the SHA-256 checksum before running.
4. On pfSense, wrap shell commands in `sh -c '...'` (the shell is tcsh).
5. Do not run several attack-style tests back to back on the Windows desktop. The antivirus will stop PowerShell and the agent. Run one test, wait for the alert, then run the next.
6. Do not add an antivirus exception for PowerShell.
7. A change is not finished until a real event has produced a real alert.

## 4. Standard Deploy Procedure

Use this for any rule or configuration script on the Wazuh manager.

Step 1. Desktop (PowerShell): copy, verify, and run.

```powershell
scp "<Downloads>\SCRIPT.sh" <admin-user>@<wazuh-manager>:/home/<admin-user>/; ssh -t <admin-user>@<wazuh-manager> "cd /home/<admin-user> && echo 'SHA256  SCRIPT.sh' | sha256sum -c && sudo bash SCRIPT.sh"
```

Step 2. Read the output. A good run shows `SCRIPT.sh: OK`, a `PASS` line for every test, and `DONE`.

Step 3. If the output shows `ERROR`, the script has already restored its backups. Do not rerun it. Read the failed test line to find the cause.

Step 4. Run the live test for that rule set (section 6).

Variations by machine:

| Machine | Change to the command |
|---|---|
| VM 200 | Address `<vm-200>` |
| Proxmox host | Login `root@<proxmox-host>`, copy to `/root/`, no `sudo` |
| VM 201 | Copy as `<admin-user>`, then run as root with `su -c 'bash /home/<admin-user>/SCRIPT.sh'`. Plain `su` keeps the user's search path, so scripts for this machine must set the full path themselves |

Every script writes its own log under `/var/log/` and its backups under `/root/` with a timestamp in the name.

## 5. Deploy Order

Rules must exist before the feeds that use them, and a parent rule must be defined before its children. Deploy in this order on a rebuild.

| Order | Extension | Script | Machine |
|---|---|---|---|
| 1 | 6E | `add-pfsense-wazuh-rules-v2.sh` | VM 202 |
| 2 | 6F | `add-cisco3850-wazuh-rules.sh`, `fix-wazuh-rule-100362.sh` | VM 202 |
| 3 | 6D | `add-watchers-wazuh-rules.sh` | VM 202 |
| 4 | 6D | `add-crowdsec-service-check.sh` | VM 200 |
| 5 | 6G | `add-wazuh-syslog-listener.sh` | VM 202 |
| 6 | 6G | Turn on remote logging in pfSense to the Wazuh manager | pfSense |
| 7 | 6G | `fix-pfsense-nohostname.sh`, `fix-pfsense-ssh-rules.sh`, `add-pfsense-feed-watch.sh` | VM 202 |
| 8 | 6H | Add `log-queries: yes` to the DNS Resolver custom options | pfSense |
| 9 | 6H | `add-pfsense-dns-rules.sh` | VM 202 |
| 10 | 6I | Add two pass rules on the switch management VLAN (NTP to the firewall, syslog to the manager) | pfSense |
| 11 | 6I | `add-switch-to-syslog-listener.sh` | VM 202 |
| 12 | 6I | Switch commands in section 5.1 | Cisco 3850 |
| 13 | 6C | `add-success-indicator-rules.sh` | VM 202 |
| 14 | 6C | `add-realtime-etc-monitoring.sh` | VM 200 |
| 15 | 6J | `install-wazuh-agent-sysmon.ps1` | Windows desktop |
| 16 | 6J | `add-windows-desktop-rules.sh`, `fix-wazuh-rule-100600.sh` | VM 202 |
| 17 | 6K | `add-proxmox-wazuh-rules.sh`, `add-idrac-wazuh-rules.sh` | VM 202 |
| 18 | 6K | `add-idrac-sel-watch.sh` | Proxmox host |
| 19 | 6L, 6N | `add-linux-platform-rules.sh`, `tune-wazuh-rule-100504.sh` | VM 202 |
| 20 | 6L | `add-realtime-host-monitoring.sh`, `add-service-audit-and-cpu-v2.sh` | All four Linux machines |
| 21 | 6L, 6M, 6O | `phase6-manager-bundle.sh` | VM 202 |
| 22 | 6M | `add-virustotal.sh` | VM 202 |
| 23 | 6O | `build-honeypot.sh --check`, then `build-honeypot.sh` | Proxmox host |

Do not use `add-service-shell-cpu-rules.sh` (version 1). It is replaced by version 2 inside the bundle.

### 5.1 Switch commands (order 12)

Connect from the desktop:

```powershell
ssh sw01
```

Enter configuration mode:

```
configure terminal
```

```
ntp server <firewall>
```

```
logging host <wazuh-manager>
```

```
login on-success log
```

```
login on-failure log
```

```
end
```

Confirm the clock is synchronized before saving:

```
show ntp status
```

Save:

```
copy running-config startup-config
```

## 6. Verification Tests

Each test produces a real event. The pass condition is the alert, not the command output.

| What is tested | Machine | Action | Pass condition |
|---|---|---|---|
| pfSense feed | pfSense | Log in to the web interface | Push for 100303 |
| pfSense feed silent | pfSense | Turn remote logging off for 10 minutes, then on | Push for 100407 |
| DNS logging | Any client | Look up a name on the watch list | Push for 100324 |
| Switch feed | Cisco 3850 | Log in over SSH | Push for 100350 or 100352 |
| Agent stopped | Any Linux agent | Stop the agent for a few minutes, then start it | Push for 100401 |
| Wazuh file change | VM 202 | Any rule script run | Push for 100405 |
| Windows desktop | Desktop | One action at a time (for example, create and delete a test scheduled task) | Push in the 100600 range |
| Proxmox | Proxmox host | Log in to the web interface | Push for 100450 |
| Hardware log | Proxmox host | Write a test entry to the hardware event log | Push for 100461 |
| Threat intelligence | Desktop | Command 6.1 | Push for 100550 |
| Service account shell | VM 201 | Command 6.2 | 100510 in the alert log, no push |
| Sustained CPU | VM 201 | Command 6.3 | Push for 100512 after about 15 to 20 minutes |
| VirusTotal | VM 200 | Place the EICAR test file in `/etc`, then delete it | Level 12 push for 87105 |
| Honeypot login | VM 202 | Command 6.4 | Level 12 push for 100702 |
| Honeypot touch | VM 202 | Command 6.5 | Level 12 push for 100703 |

6.1 Desktop (PowerShell):

```powershell
nslookup wazuh-threat-test.example.com <firewall>
```

6.2 VM 201 (root shell):

```bash
systemd-run --uid=www-data --wait --quiet /bin/sh -c id
```

6.3 VM 201 (stops itself after 25 minutes):

```bash
nohup timeout 1500 sh -c 'yes > /dev/null & yes > /dev/null & yes > /dev/null & wait' > /dev/null 2>&1 &
```

6.4 VM 202:

```bash
curl -s -m 5 -o /dev/null -d 'username=admin&password=test123' http://<honeypot-address>/index.html
```

6.5 VM 202:

```bash
ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null probe@<honeypot-address>
```

6.6 Confirm the agent side of the audit and CPU setup on a Linux machine (counts only). A rule that passes its tests on the manager still needs the machine that feeds it to be set up:

```bash
sudo grep -c cpu-load15 /var/ossec/etc/ossec.conf; sudo auditctl -l | grep -c audit-wazuh-c
```

Expected: `1`, then a number above zero (zero is correct only on VM 200, which uses its earlier audit rules).

6.7 Count a specific rule in today's alert log, on VM 202 (replace RULEID):

```bash
sudo grep -c '"id":"RULEID"' /var/ossec/logs/alerts/alerts.json
```

To see which rules fired for any keyword without a push, run on VM 202 (replace KEYWORD):

```bash
sudo grep 'KEYWORD' /var/ossec/logs/alerts/alerts.json | grep -o '"level":[0-9]*,"description":"[^"]*","id":"[0-9]*"' | sort | uniq -c
```

## 7. Alert Response Reference

| Rule | Level | What it means | First action |
|---|---|---|---|
| 100230 | 10+ | SSH login succeeded from an address that is not an admin device | Confirm who logged in. If unknown, treat as compromise: disable the account and check authorized keys |
| 100232 | 10+ | New local user created on a Linux host | Confirm it was planned. If not, lock the account and review recent logins |
| 100233 | 10+ | Password, sudo, reverse proxy, or CrowdSec file changed | Compare with planned work. Review the change with the file's backup |
| 100303, 100342 | 10 | Login to the firewall (web or SSH) | Expected if it was you. If not, change the password and review firewall rules |
| 100311, 100313, 100315 | 10 | Firewall blocked traffic of interest; the alert names source, destination, and port | Identify the source device. Repeated hits from one internal device need a look at that device |
| 100316 | 3 | Leftover packet from a closed connection | None. Logged only |
| 100324 | 10 | DNS lookup on the watch list | Identify the client and what made the lookup |
| 100350 to 100353 | 10 | Switch login or configuration event | Expected if it was you |
| 100401 | 10 | An agent stopped reporting | Check the machine is up and the agent service is running |
| 100404 | 10 | CrowdSec or its bouncer stopped | Start the service on VM 200. Bans are not enforced while it is down |
| 100405 | 10 | A Wazuh rule, decoder, list, or integration file changed | Expected during a script run or the daily list update (the list update is rule 100554, logged only). Otherwise investigate |
| 100407 | 10 | No firewall logs for 10 minutes | Check pfSense remote logging and the path to the manager |
| 100450 to 100457 | 10+ | Proxmox login, guest created, destroyed, or reconfigured | Expected if it was you |
| 100460 to 100465 | 10+ | Server hardware event (power supply, fan, temperature, memory, drive) | Read the hardware event log on the host with ipmitool |
| 100500 | 10 | New listening port on a Linux host | Identify the process. Unknown listener is urgent |
| 100501 to 100504 | 10 | SSH key, SSH configuration, systemd unit, or cron changed | Compare with planned work. An unplanned authorized key is urgent |
| 100510, 100513 | 5 | A service account ran a shell, a network tool, or Python | Logged only during the observation period. Review weekly |
| 100511 | Below 10 | CPU load elevated for 15 minutes, under the push threshold | Logged only |
| 100512 | 10 | CPU at or above 90 percent for 15 minutes | Find the process. One push an hour |
| 100550 to 100552 | 10 | A device looked up a known-bad domain | Identify the device from the alert. Scan it. One push per 10 minutes |
| 100553 | 12 | An internal device tried to reach a known-bad address | Isolate the device and investigate |
| 100555, 100556 | 10 | Threat-intelligence lists are three or more days old | See section 8.1 |
| 87105 (stock) | 12 | VirusTotal reports the file as malicious | Do not open the file. Note the path and machine, then remove or quarantine it |
| 100557 | 5 | Only one or two engines flagged the file | Usually a false positive. Logged only |
| 100558 | 10 | VirusTotal rejected the API key | Replace the key (section 8.2) |
| 100600 to 100607 | 10+ | Windows desktop event (log cleared, new task, new account, and similar) | Compare with what you were doing at that time |
| 100651, 100652 | 10 | Wazuh platform problem | Check the manager's services and disk space |
| 100702 | 12 | Someone tried to log in to the honeypot | Nothing legitimate uses it. Find the source device now |
| 100703 | 12 | Something connected to the honeypot | Same as 100702 |

## 8. Routine Maintenance

### 8.1 Threat-intelligence lists

A systemd timer on VM 202 runs `/usr/local/sbin/update-threat-intel.sh` every day at 04:20 Central. It downloads both lists, rebuilds them, and restarts the manager. If the manager fails to start with the new lists, the updater puts the previous lists back and restarts again.

Check the timer on VM 202:

```bash
systemctl list-timers | grep -i threat
```

Run an update by hand on VM 202:

```bash
sudo /usr/local/sbin/update-threat-intel.sh
```

### 8.2 VirusTotal

The free tier allows 4 lookups a minute and 500 a day. Lookups past the limit are skipped and recorded by stock rule 87101 (level 3).

To replace the key: restore the `ossec.conf` backup that `add-virustotal.sh` made (section 9), then run `add-virustotal.sh` again and enter the new key at the hidden prompt.

Confirm the integrations loaded after any manager restart, on VM 202 (long strings are masked):

```bash
sudo grep 'Enabling integration' /var/ossec/logs/ossec.log | tail -n 3 | sed -E 's/[A-Za-z0-9]{30,}/[hidden]/g'
```

Expected: one line for the Pushover integration and one for `virustotal`.

### 8.3 Honeypot

The container starts at boot. Its log is on the Proxmox host at `/mnt/bindmounts/opencanary/opencanary.log` and is rotated weekly, eight copies kept.

Open a shell in it from the Proxmox host (replace ID with the container ID from the build output):

```bash
pct enter ID
```

Check the fake services inside the container:

```bash
systemctl status opencanary --no-pager
```

Stop it and keep it off at boot, from the Proxmox host:

```bash
pct stop ID && pct set ID --onboot 0
```

Do not add a firewall port forward to the honeypot. It is meant to catch devices already inside the network.

### 8.4 Weekly review

1. Review rules 100510 and 100513 in the alert log. If a week passes with no false positives, raise both to level 12.
2. Check that every agent shows as active.
3. Check the hardware event log fill level on the Proxmox host.

## 9. Rollback

Every script backs up before it changes anything. Backups are in `/root/` on the machine the script ran on, named for the file and the time of the run.

Restore the manager's rules, on VM 202 (replace STAMP):

```bash
sudo cp -p /root/local_rules.xml.bak-STAMP /var/ossec/etc/rules/local_rules.xml && sudo /var/ossec/bin/wazuh-analysisd -t && sudo systemctl restart wazuh-manager
```

Restore the manager's configuration, on VM 202 (replace STAMP):

```bash
sudo cp -p /root/ossec.conf.bak-STAMP /var/ossec/etc/ossec.conf && sudo /var/ossec/bin/wazuh-analysisd -t && sudo systemctl restart wazuh-manager
```

List the available backups without showing their contents:

```bash
sudo ls -l /root/ | grep bak
```

Remove the honeypot completely, on the Proxmox host (replace ID and STAMP):

```bash
pct stop ID
```

```bash
pct destroy ID
```

```bash
cp -p /root/ossec.conf.bak-STAMP /var/ossec/etc/ossec.conf && /var/ossec/bin/wazuh-logcollector -t && systemctl restart wazuh-agent
```

```bash
rm -f /etc/logrotate.d/opencanary-honeypot
```

```bash
rm -rf /mnt/bindmounts/opencanary
```

Use the agent backup that `build-honeypot.sh` made, not a newer one, or later agent changes will be lost.

## 10. Known Limitations and Open Items

| Item | Status |
|---|---|
| Rules 100510 and 100513 | Logged only until the observation period ends |
| Rule 100650 | Dormant. Active response is not enabled on the manager |
| Rule 100553 | Sees only traffic the firewall logs, which by default is blocked traffic |
| Backup server alerts | Deferred until the backup server is built |
| Switch log transport | Plain UDP syslog. The switch is past end of support and offers nothing stronger |
| Server management controller | On an address outside the homelab networks. The hardware log is read locally with ipmitool |
| Honeypot | Detects only. It does not block the device that touched it |
| Desktop PowerShell history file | Access denied since the antivirus incident. Cosmetic. Recheck after the next desktop restart |

## 11. Lessons Recorded

1. Wazuh evaluates sibling rules by level, highest first, and a child can only attach to a parent defined earlier in the file.
2. A stock rule can catch an event before your custom parent sees it. Confirm the real parent with `wazuh-logtest` before writing the child.
3. Add list files inside the existing `<ruleset>` block. A second block with only `<list>` lines turns the stock lists off.
4. Square brackets in a rule pattern need `type="pcre2"`.
5. After restarting the manager, wait for the rule tester before running tests.
6. Silence a false positive with a narrow child rule at a low level. Do not lower or disable the parent.
7. File monitoring needs a few minutes to build its baseline before a live test means anything.
8. A rule passing on the manager does not prove the agent that feeds it is set up. When a live test produces nothing, check the source machine first.
9. On a machine without sudo, a root shell opened with plain `su` keeps the user's search path. Scripts must set the path themselves.
10. Test a new script on a non-production copy of the engine first. Four of the problems in this phase were caught there and never reached the live manager.

Drafted with AI assistance from my own migration work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the migration README for details on how AI was used during this project.

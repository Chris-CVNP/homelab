# Phase 6 Extensions: Wazuh Detection and Alerting Build-Out (6C through 6O)

Self-directed homelab project. Work dates: 2026-10-04 and 2026-10-05. Author: SteelByte.

Sensitive data notice: software versions and port numbers are left out on purpose, and remote access is described only in general terms. Public IP addresses, internet-facing ports, account names, keys, and credentials are masked. Internal addresses appear as named placeholders such as `<wazuh-manager>`, `<proxmox-host>`, `<vm-200>`, `<vm-201>`, `<firewall>`, `<switch>`, and `<honeypot-address>`. Account names appear as `<admin-user>` and the desktop download folder as `<Downloads>`. This level of detail follows instructor feedback on the repository: keep remote access, versions, and port mapping general so the documentation does not help an attacker.

---

## Objectives

1. Send every security-relevant log source in the homelab to one place (the Wazuh manager) and alert from one place (Wazuh to Pushover).
2. Add detection rules for the firewall, core switch, hypervisor, server hardware, Linux hosts, Windows desktop, and the Wazuh platform itself.
3. Add three new detection sources: threat-intelligence lists, VirusTotal file-hash lookups, and an internal honeypot.
4. Prove every alert with a real event, not just a rule test. An untested control counts as unverified.
5. Remove false-positive pushes found during the first overnight run.
6. Deliver every change as a script that backs up, validates, tests, and restores itself on failure.

---

## Tools Used

| Tool | Version or detail | Role |
|---|---|---|
| Wazuh manager | On an Ubuntu Server VM (VM 202) | Log analysis, rules, alerting |
| Wazuh agents | On the Proxmox host, VM 200, VM 201, and the Windows desktop | Log and file-change collection |
| Pushover | Custom Wazuh integration, fires at rule level 10 and above | Phone alerts |
| pfSense | Firewall appliance | Firewall, DNS resolver, syslog source |
| Cisco Catalyst 3850 | Core switch | Core switch, syslog source |
| Proxmox VE | On a rack server | Hypervisor, container host |
| ipmitool | On the Proxmox host | Reads the server hardware event log |
| auditd | On all four Linux machines | Records commands run by service accounts |
| Sysmon | Sysmon64 with the SwiftOnSecurity configuration | Windows process and file telemetry |
| OpenCanary | In an unprivileged Debian container | Honeypot |
| HaGeZi Threat Intelligence Feeds (mini) | Domain list, refreshed daily | Known-bad domain list |
| IPsum (level 3) | IP list, refreshed daily | Known-bad address list |
| VirusTotal | Public API, free tier (4 lookups a minute, 500 a day) | File-hash reputation |
| Bash, PowerShell, OpenSSH (scp, ssh) | Desktop to servers | Script delivery and execution |
| wazuh-logtest, wazuh-analysisd -t, wazuh-logcollector -t | Wazuh built-in | Rule tests and configuration validation |

---

## Configuration and Project Summary

This is a self-directed project, not an assigned ticket. The work is tracked in my own GLPI helpdesk as Changes.

Starting point: Wazuh was already collecting from three Linux agents and pushing CrowdSec bans. Nothing came from the firewall, the switch, the hypervisor's hardware, or the Windows desktop.

End state: all of those feed Wazuh, each with rules written for it, and three new sources (threat intelligence, VirusTotal, honeypot) are live.

### Alert level scheme

| Level | Meaning | Result |
|---|---|---|
| 12 | Urgent, possible compromise | Push |
| 10 | Normal alert | Push |
| Below 10 | Recorded for review | Logged only |

### Custom rule ID ranges

| Range | Area | Extension |
|---|---|---|
| 100230 to 100234 | Success indicators (logins, new users, key file changes) | 6C |
| 100300 to 100345 | pfSense (logins, firewall, DNS) | 6E, 6G, 6H |
| 100350 to 100362 | Cisco 3850 | 6F, 6I |
| 100400 to 100409 | Monitoring health ("watch the watchers") | 6D, 6G, 6J |
| 100450 to 100465 | Proxmox and server hardware log | 6K |
| 100500 to 100513 | Linux host behavior | 6L |
| 100550 to 100558 | Threat intelligence and VirusTotal | 6M |
| 100600 to 100611 | Windows desktop | 6J and tuning |
| 100650 to 100652 | Wazuh platform | 6N |
| 100700 to 100703 | Honeypot | 6O |

### Script standard

Every script follows my CVNP 1601 Week 06 standard: shebang, header comment block, variables at the top, a `log()` function that uses `tee -a`, and if/else error handling with `exit 1`. Every script that changes Wazuh does the same five things in order:

1. Back up the files it will change to `/root` with a timestamp.
2. Make the change.
3. Validate the configuration (`wazuh-analysisd -t` or `wazuh-logcollector -t`).
4. Run sample log lines through `wazuh-logtest` and compare the rule that fires to the rule expected.
5. Restart the service, and restore the backups if any step failed.

### Standard run command

Each script was downloaded to the desktop, copied to the target machine, checked against its SHA-256 checksum, and run. This one line was used for every script on the Wazuh manager:

```powershell
scp "<Downloads>\SCRIPT.sh" <admin-user>@<wazuh-manager>:/home/<admin-user>/; ssh -t <admin-user>@<wazuh-manager> "cd /home/<admin-user> && echo 'SHA256  SCRIPT.sh' | sha256sum -c && sudo bash SCRIPT.sh"
```

Expected output includes: `SCRIPT.sh: OK`, a `PASS` line for each rule test, and a final `DONE` line.

For VM 200 only the address changes. For the Proxmox host the login is root and `sudo` is dropped. VM 201 has no sudo, so the script is run from a root shell.

---

## Steps Performed

Steps are in the order they were run.

### Step 1. 6E and 6F: pre-stage pfSense and Cisco rules

Machine: Wazuh manager (VM 202).

Scripts: `add-pfsense-wazuh-rules-v2.sh`, `add-cisco3850-wazuh-rules.sh`, `fix-wazuh-rule-100362.sh`.

What it does: loads the pfSense rules (100300 to 100340) and the switch rules (100350 to 100362) before the log feeds exist, so the feeds alert from the first line.

Expected output includes: all rule tests `PASS`, manager restarted.

Status: Complete. Rules stayed idle until Steps 3 and 5.

### Step 2. 6D: watch the watchers

Machines: Wazuh manager (VM 202) and VM 200.

Scripts: `add-watchers-wazuh-rules.sh`, `add-crowdsec-service-check.sh`.

What it does: alerts when an agent stops reporting, when CrowdSec or its firewall bouncer stops, and when any Wazuh rule, decoder, list, or integration file changes.

Expected output includes: rules 100400 to 100405 loaded.

Status: Verified by real pushes for 100401 (agent stopped) and 100405 (Wazuh file changed).

### Step 3. 6G: pfSense log feed

Machines: Wazuh manager (VM 202) and pfSense.

Scripts: `add-wazuh-syslog-listener.sh`, `fix-pfsense-nohostname.sh`, `fix-pfsense-ssh-rules.sh`, `add-pfsense-feed-watch.sh`.

What it does: opens a syslog listener on the manager that accepts only the firewall's address, turns on remote logging in pfSense, adds a decoder for pfSense lines (which arrive without a hostname), and adds an alert for when the feed goes silent for 10 minutes.

Check that the feed is arriving, run on the manager:

```bash
sudo iptables -L INPUT -v -n | grep 'dpt:<syslog-port>'
```

Expected output includes: a packet count that rises between two runs.

Status: Verified by real pushes for 100303 (web login), 100342 (SSH login), and 100407 (feed silent, tested with a real outage).

### Step 4. 6H: DNS query logging

Machines: pfSense and the Wazuh manager (VM 202).

Script: `add-pfsense-dns-rules.sh`.

What it does: turns on query logging in the pfSense DNS Resolver (`log-queries: yes`) and adds a decoder plus rules 100323 to 100327 that read the client address, the name looked up, and the record type.

Status: Verified by a real push for 100324 from a real lookup.

### Step 5. 6I: switch syslog, time, and login logging

Machines: pfSense, the Cisco 3850, and the Wazuh manager (VM 202).

Script: `add-switch-to-syslog-listener.sh`.

What it does: adds two pfSense pass rules on the switch management VLAN (switch to firewall for NTP, switch to manager for syslog), then configures the switch.

Commands run on the switch, in configuration mode:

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

Saved with:

```
copy running-config startup-config
```

Expected output includes: `show ntp status` reports the clock is synchronized.

Status: Verified by real pushes for 100350, 100352, and 100353.

### Step 6. 6C: success indicators

Machines: Wazuh manager (VM 202) and VM 200.

Scripts: `add-success-indicator-rules.sh`, `add-realtime-etc-monitoring.sh`.

What it does: alerts on things that mean an attack worked, not just that one was tried: an SSH login from an address that is not an admin device, a new local user, and changes to the password, sudo, reverse proxy, and CrowdSec files.

Status: Verified by real pushes. The first live test ran before the file baseline finished and produced nothing; it passed when rerun two minutes later.

### Step 7. 6J: Windows desktop

Machines: Windows desktop and the Wazuh manager (VM 202).

Scripts: `install-wazuh-agent-sysmon.ps1`, `add-windows-desktop-rules.sh`, `fix-wazuh-rule-100600.sh`.

What it does: installs the Wazuh agent and Sysmon on the desktop and adds rules 100600 to 100607 (for example: security log cleared, new scheduled task, new local account).

Check on the desktop:

```powershell
Get-Service WazuhSvc, Sysmon64 | Select-Object Name, Status
```

Expected output includes: both services `Running`.

Status: All seven desktop alerts verified by real pushes. See Troubleshooting Notes 3 and 4.

### Step 8. 6K: Proxmox and server hardware

Machines: Proxmox host and the Wazuh manager (VM 202).

Scripts: `add-proxmox-wazuh-rules.sh`, `add-idrac-wazuh-rules.sh`, `add-idrac-sel-watch.sh`.

What it does: alerts on Proxmox logins, guest create, destroy, and configuration changes (100450 to 100457), and reads the server's hardware event log with ipmitool every five minutes (100460 to 100465).

Status: Verified by real pushes for 100450, 100452, 100453, 100454, 100456, and 100461. Backup server alerts are deferred until the backup server exists.

### Step 9. 6L part 1 and 6N: Linux host behavior and Wazuh platform

Machines: all four Linux machines and the Wazuh manager (VM 202).

Scripts: `add-linux-platform-rules.sh`, `add-realtime-host-monitoring.sh`, `tune-wazuh-rule-100504.sh`.

What it does: real-time monitoring of SSH authorized keys, the SSH server configuration, cron, and systemd units; alerts for a new listening port; alerts for Wazuh platform problems (100650 to 100652).

Status: Verified by real pushes for 100500 to 100504, 100651, and 100652. Rule 100650 is dormant because active response is not enabled. See Troubleshooting Note 5.

### Step 10. 6L part 2: service account auditing and CPU

Machines: all four Linux machines.

Script: `add-service-audit-and-cpu.sh`, later replaced by `add-service-audit-and-cpu-v2.sh` (see Troubleshooting Note 9).

What it does: adds audit rules that record every program run by a service account (web server, database, indexer, dashboard) when the service itself starts it, has the Wazuh agent read the audit log, and adds a 15-minute CPU load check that reports every five minutes.

The first version completed on three machines. On VM 201 it stopped without installing anything, which was found on 2026-10-05 when the live test in Step 11 produced no alert. Version 2 was then run on VM 201 from the desktop:

```powershell
scp "<Downloads>\add-service-audit-and-cpu-v2.sh" <admin-user>@<vm-201>:/home/<admin-user>/; ssh -t <admin-user>@<vm-201> "cd /home/<admin-user> && echo 'a26d3b40058e754bd8d5f225d410525277ebfa8f9c11673668986c84d33587ff  add-service-audit-and-cpu-v2.sh' | sha256sum -c && su -c 'bash /home/<admin-user>/add-service-audit-and-cpu-v2.sh'"
```

Expected output includes: `add-service-audit-and-cpu-v2.sh: OK`, `OK: audit rules loaded`, `OK: CPU load check appended`, `OK: Wazuh set to read the audit log`, `OK: wazuh-agent restarted and is active`, then `DONE`.

Status: Complete on VM 201.

Confirmation on the other three machines. Each command prints counts only, never the configuration file itself.

Wazuh manager (VM 202):

```bash
sudo grep -c cpu-load15 /var/ossec/etc/ossec.conf; sudo auditctl -l | grep -c audit-wazuh-c
```

Expected output includes: `1`, then a count of audit rules above zero. Result: `1` and `6`.

Proxmox host, run from the desktop:

```powershell
ssh root@<proxmox-host> "grep -c cpu-load15 /var/ossec/etc/ossec.conf; auditctl -l | grep -c audit-wazuh-c"
```

Result: `1` and `2`.

VM 200, run from the desktop:

```powershell
ssh -t <admin-user>@<vm-200> "sudo grep -c cpu-load15 /var/ossec/etc/ossec.conf"
```

Result: `1`. VM 200 already had audit rules from an earlier phase, so the script left its auditing as it was.

Status: Verified on all four machines.

### Step 11. Phase 6 manager bundle

Machine: Wazuh manager (VM 202).

Script: `phase6-manager-bundle.sh` (unpacks and runs four scripts in order, waiting for the rule tester to be ready between each).

```powershell
scp "<Downloads>\phase6-manager-bundle.sh" <admin-user>@<wazuh-manager>:/home/<admin-user>/; ssh -t <admin-user>@<wazuh-manager> "cd /home/<admin-user> && echo '3290b2b7c170f09b4d17bdcbf59c43f9083f1a2ff8a5bfc70fe31da155e52da9  phase6-manager-bundle.sh' | sha256sum -c && sudo bash phase6-manager-bundle.sh"
```

What it does:

| Script inside the bundle | Rules | Purpose |
|---|---|---|
| `tune-phase6-noise.sh` | 100610, 100611, 100316 | Lowers three confirmed false positives to logged only (see Troubleshooting Note 7) |
| `add-service-shell-cpu-rules-v2.sh` | 100510, 100511, 100512, 100513 | Service account running a shell or network tool; sustained high CPU |
| `add-honeypot-rules.sh` | 100700 to 100703 | Honeypot events |
| `add-threat-intel.sh` | 100550 to 100556 | Lookups of known-bad domains, traffic to known-bad addresses, list freshness |

Expected output includes: `phase6-manager-bundle.sh: OK`, four `FINISHED` lines, then `DONE`.

Status: Complete.

Threat-intelligence live test, run on the desktop (the list contains a harmless test entry):

```powershell
nslookup wazuh-threat-test.example.com <firewall>
```

Expected output includes: a push for rule 100550.

Status: Complete.

Service-shell live test, run on VM 201 from a root shell:

```bash
systemd-run --uid=www-data --wait --quiet /bin/sh -c id
```

Expected output includes: rule 100510 in the manager's alert log (logged only, no push).

The first two runs produced nothing (see Troubleshooting Note 9). After Step 10 was completed on VM 201, the test was run again and checked on the manager:

```bash
sudo grep -c '"id":"100510"' /var/ossec/logs/alerts/alerts.json
```

Result: `2`.

Status: Verified.

CPU live test, run on VM 201:

```bash
nohup timeout 1500 sh -c 'yes > /dev/null & yes > /dev/null & yes > /dev/null & wait' > /dev/null 2>&1 &
```

Expected output includes: a push for rule 100512 after about 15 to 20 minutes. The test stops itself after 25 minutes.

Checked on the manager about 19 minutes after the test started:

```bash
sudo sh -c 'A=/var/ossec/logs/alerts/alerts.json; echo "100511: $(grep -c "\"id\":\"100511\"" $A)"; echo "100512: $(grep -c "\"id\":\"100512\"" $A)"'
```

Result: `100511: 0` and `100512: 1`. The load crossed the 90 percent threshold between two five-minute readings, so only the higher rule fired.

Status: Verified.

### Step 12. 6M: VirusTotal

Machine: Wazuh manager (VM 202).

Script: `add-virustotal.sh`.

```powershell
scp "<Downloads>\add-virustotal.sh" <admin-user>@<wazuh-manager>:/home/<admin-user>/; ssh -t <admin-user>@<wazuh-manager> "cd /home/<admin-user> && echo '6269d68c501808d68777b57d4b0f04dd83bf3c23df83f45af0d2a208544594c4  add-virustotal.sh' | sha256sum -c && sudo bash add-virustotal.sh"
```

What it does: asks for the API key at a hidden prompt, tests the key against VirusTotal before changing anything, then has Wazuh look up the hash of every file it sees added or changed. Only the hash is sent. Files are never uploaded. The key is never shown, logged, or passed on a command line.

Expected output includes: `all 8 rule tests passed`, then `DONE`.

Live test, run on VM 200: write the standard EICAR antivirus test string into a monitored folder, then delete it. The string is left out of this document so antivirus tools do not flag the file.

```bash
sudo rm -f /etc/eicar-wazuh-test.txt
```

Expected output includes: a level 12 push for stock rule 87105 (VirusTotal detection) within about a minute of the file appearing.

Status: Complete.

### Step 13. 6O: honeypot

Machine: Proxmox host.

Script: `build-honeypot.sh`.

Check mode first (builds nothing):

```powershell
scp "<Downloads>\build-honeypot.sh" root@<proxmox-host>:/root/; ssh -t root@<proxmox-host> "cd /root && echo '020265f39615737aa0b23d798fdc4361194464b8df84ece26467c758e40e98d6  build-honeypot.sh' | sha256sum -c && bash build-honeypot.sh --check"
```

Expected output includes: `CHECK DONE: no problems found`.

Build:

```powershell
ssh -t root@<proxmox-host> "bash /root/build-honeypot.sh"
```

What it does: creates an unprivileged Debian container, installs OpenCanary in a Python virtual environment, starts a set of fake network services of the kind an old storage device would offer, and has the host's existing Wazuh agent read the honeypot log through a bind-mounted folder, so no second agent is needed. If any step fails, the script destroys the container it made and restores the agent configuration.

Expected output includes: `OK: OpenCanary is installed and all fake services are listening`, then `DONE`.

Live tests, run on the Wazuh manager:

```bash
curl -s -m 5 -o /dev/null -d 'username=admin&password=test123' http://<honeypot-address>/index.html
```

```bash
ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null probe@<honeypot-address>
```

Expected output includes: `Permission denied` from the fake SSH service, and two level 12 pushes.

Confirm on the manager:

```bash
sudo grep 'opencanary' /var/ossec/logs/alerts/alerts.json | grep -o '"level":[0-9]*,"description":"[^"]*","id":"[0-9]*"' | sort | uniq -c
```

Expected output includes: one line for rule 100702 (login attempt on the fake web page) and one for rule 100703 (connection to the fake SSH service), both level 12.

Status: Verified. Both alerts were recorded on the manager and both pushes arrived. Each test was run twice within a minute and produced one alert each time, which confirms the one-push-per-minute limit on the honeypot rules.

Check that the alert sender loaded after the restarts, run on the manager (long strings are masked in the command itself so no key can print):

```bash
sudo grep 'Enabling integration' /var/ossec/logs/ossec.log | tail -n 3 | sed -E 's/[A-Za-z0-9]{30,}/[hidden]/g'; pgrep -fc wazuh-integratord
```

Expected output includes: an `Enabling integration` line for the push integration and one for `virustotal`, then `1`.

Status: Verified.

Purpose and limits of the honeypot: it is a tripwire for devices already inside the network. Nothing legitimate ever connects to it, so any contact is a real signal. It detects only and does not block. It has no port forward and is not reachable from the internet.

### Step 14. Documentation and publish copies

What it does: this README and the runbook were written from the session record, then revised after instructor feedback to remove software versions, port numbers, and internal addresses. Each script was copied for publication with account names, the honeypot address and name, VPN peer addresses, one service port, and version numbers replaced by placeholders. Every published script carries a header line saying so and passes a syntax check.

Status: Complete.

---

## Troubleshooting Notes

### Issue 1. Shell redirect rejected on pfSense

Incorrect command: a check command ending in `2>/dev/null`, typed at the pfSense shell.

Root Cause: the pfSense shell is tcsh, which does not accept Bourne-style error redirection. It answered `Ambiguous output redirect`.

Resolution: wrap the command so a Bourne shell runs it: `sh -c '...'`.

Result: the command ran. All later pfSense commands used the wrapper.

### Issue 2. pfSense lines arrived but no rule matched

Incorrect state: firewall and package log lines reached the manager but stayed undecoded.

Root Cause: pfSense forwards syslog lines without a hostname field, so the stock decoders did not recognize them. pfSense also logs SSH logins under the program name `sshd-session`, not `sshd`.

Resolution: added a decoder for the no-hostname format and corrected the SSH rules.

Result: firewall, DNS, and SSH login lines decode. Rule 100342 pushed from a real login.

### Issue 3. "Security log cleared" alert never fired

Incorrect rule: custom rule 100600 was written as a child of stock rule 60117.

Root Cause: Windows event 1102 is matched by stock rule 63103, not 60117, so the custom rule was never evaluated.

Resolution: `fix-wazuh-rule-100600.sh` made rule 100600 a child of both parents.

Result: the alert pushed from a real log clear.

### Issue 4. Antivirus stopped the desktop test

Incorrect action: the desktop live test ran several attack-style actions close together in one PowerShell window.

Root Cause: Bitdefender's behavior monitor treated the burst as an attack. It closed PowerShell, stopped the Wazuh agent, and quarantined the PowerShell history file.

Resolution: restored the history file from quarantine, added exceptions for the Wazuh agent and Sysmon only (not for PowerShell), and restarted the agent. Later desktop tests are run one at a time.

Result: both services are running and the agent survived the second test.

### Issue 5. One crontab edit sent eight pushes

Incorrect rule: 100504 alerted on every file change in the cron folders.

Root Cause: `crontab -e` writes several temporary files before the real one.

Resolution: `tune-wazuh-rule-100504.sh` added rule 100506, which sends the temporary files to logged only.

Result: one edit now sends one push.

### Issue 6. Service-shell rules failed on install

Incorrect script: `add-service-shell-cpu-rules.sh` (version 1) failed its own tests and restored the previous rules.

Root Cause: stock rule 92600 matches Python commands in audit logs before the custom rule's parent (80792) is reached, so the Python test case landed on the wrong rule.

Resolution: version 2 adds rule 100513 as a child of 92600, limited to the service-account audit key.

Result: all 12 tests pass. This also explained why no CPU alert had arrived: the CPU rules were in the script that had restored itself.

### Issue 7. Three false-positive pushes overnight

Incorrect behavior: pushes every hour, and one at 2:20 AM, with nothing wrong.

Root Cause, by rule:

| Stock or custom rule | What it actually was |
|---|---|
| 92058 | Windows Program Compatibility service running `sdbinst.exe -m -bg` as SYSTEM, hourly |
| 92213 | PowerShell writing its own `__PSScriptPolicyTest_*.ps1` file at startup |
| 100311 | A leftover packet from an already-closed media stream (TCP flags FIN+ACK, no connection open) |

Resolution: `tune-phase6-noise.sh` added narrow child rules 100611, 100610, and 100316 at level 3. Each matches only the exact harmless pattern, so the parent rules still alert on anything else. The firewall alert descriptions now include source, destination, and port.

Result: nine tests pass, including the real 2:20 AM line.

### Issue 8. Problems found in testing before anything was run

The last four scripts were tested on a separate copy of the Wazuh engine first. Four problems were found and fixed there:

| Problem | Root Cause | Resolution |
|---|---|---|
| Adding list files broke the stock lists | A second `<ruleset>` block containing only `<list>` lines replaces the stock list set | Insert the `<list>` lines inside the existing block |
| A pattern with square brackets never matched | Wazuh's default pattern type treats brackets as literal characters | Use `type="pcre2"` for that field |
| Tests failed right after a restart | The rule tester is not ready for several seconds after the manager restarts | Wait for it before testing |
| Honeypot dropped SSH logins from common attack tools | The installed OpenCanary release sends a second key-exchange message while one is in progress | One-line patch applied by the build script |

### Issue 9. Service-shell rule installed but never fired

Incorrect state: rule 100510 was loaded on the manager, but the live test on VM 201 produced no alert, twice. The CPU alert also never arrived.

Diagnosis: two read-only checks. On VM 201, the count of audit rules, the count of audit events, and the count of the two agent settings were all zero. On the manager, all four rules (100510 to 100513) were present, with no audit or CPU events received from VM 201. So the manager side was correct and the agent side had never been set up.

Root Cause: the audit and CPU setup script had not completed on VM 201. That machine has no sudo, so the script ran from a root shell opened with `su`, which on Debian keeps the user's search path. That path does not include the system administration folder where the audit tools live, so the script could not find them and stopped before changing anything.

Resolution: version 2 of the script sets the full search path itself. It was then confirmed on the other three machines as well (Step 10).

Result: the script completed on VM 201. The live test produced two alerts for rule 100510, and the load test produced rule 100512.

Lesson: a rule passing its tests on the manager says nothing about whether the machine that feeds it is set up. Check both ends.

### Issue 10. PowerShell cannot save its command history (open)

Incorrect state: every new PowerShell window on the desktop reports that access to its history file is denied. Commands still run; only history saving fails.

Diagnosis so far: the account has full control of the file and its folder, with no deny entries, and the file is not read-only. A rename of the file is also refused. The antivirus shows no blocked-action entry at the time of the refusal.

Root Cause: not confirmed. The evidence fits a stale lock left when the antivirus quarantined and then restored that file during Issue 4. Windows answers every attempt to open a file in that state with an access-denied error regardless of permissions.

Resolution: none applied. A restart of the desktop would clear a stale lock; that was deferred. Redirecting the history through a PowerShell startup script was rejected, because editing a startup script is the kind of change the antivirus flagged in Issue 4.

Result: open. To be rechecked after the next desktop restart.

---

## Portfolio Card

**Project:** Centralized detection and alerting for a segmented home network.

**What I built:** a Wazuh deployment that takes logs from a pfSense firewall, a Cisco Catalyst core switch, a Proxmox hypervisor and its hardware event log, three Linux servers, and a Windows desktop, with about 150 custom rules, daily threat-intelligence updates, VirusTotal hash lookups, and an internal honeypot.

**Skills shown:**

- Writing and testing SIEM detection rules and decoders
- Syslog, NTP, and login logging on Cisco IOS XE; firewall rule design on pfSense
- Linux auditing (auditd), file integrity monitoring, systemd timers
- Windows endpoint telemetry with Sysmon
- Bash scripting with backup, validation, self-test, and automatic rollback
- Alert tuning: finding the root cause of a false positive and silencing only that pattern
- Deception technology (honeypot) in an unprivileged container
- Secret handling: no key or password was ever printed, logged, or put on a command line

**Result:** every new alert was proven with a real event and a real push.

---

## AI Use Statement

I used an AI assistant (Claude) throughout this project. The AI drafted the scripts and this documentation, researched Wazuh rule behavior, and tested the later rule sets on a separate copy of the Wazuh engine before I ran them.

I chose what to build and in what order, ran every command on my own systems, read the output, performed every live test, and confirmed each alert on my own phone. When a test failed I supplied the real output and worked through the cause. Decisions about risk (what to alert on, what to leave logged only, what to disable or keep) were mine.

---

## Files In This Folder

| File | Description |
|---|---|
| `README.md` | This file |
| `RUNBOOK.md` | Operating procedures: deploy, verify, respond to alerts, maintain, roll back |
| `scripts/` | Published copies of the scripts named in the steps above. Account names, the honeypot address and name, VPN peer addresses, one service port, and version numbers are replaced with placeholders. The bundle from Step 11 is published as its four separate scripts |
| `screenshots/` | Pushover alert screenshots for the verified rules, to be added |

Not included: add-crowdsec-service-check.sh, add-wazuh-syslog-listener.sh, and fix-wazuh-rule-100362.sh are named in the runbook's deploy order but no published copy was kept.

Open items carried forward:

- Recheck the PowerShell history file after the next desktop restart (Troubleshooting Note 10).
- Raise 100510 and 100513 from logged only to level 12 after an observation period.
- Backup server alerts, when the backup server is built.
- Rule 100553 (traffic to a known-bad address) only sees traffic the firewall logs, which by default is blocked traffic.

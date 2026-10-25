# Wazuh DNS and Who-Data Alert Tuning Runbook

**Systems:** Wazuh manager (Proxmox VMID 202) and the Windows desktop (agent 004)
**Rules added:** 100328, child of 100324, and 100412, child of 100405
**Completed:** October 9, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Software version numbers are left out on purpose.

## Purpose

This runbook documents two alert tuning changes on the Wazuh manager, written so another technician could repeat them.

The first stops the DNS tunneling push from firing on the Windows TPM attestation lookup. The second makes the push for changes to Wazuh's own files name the account that made the change. A third part corrects a side effect of the second.

## Final State

Rule 100328 logs the TPM attestation lookup at level 3 with no push. Rule 100324 is unchanged.

The two file monitoring lines for Wazuh's own folders on the manager use who-data in place of real-time. Rule 100412 pushes at level 10 with the account that logged in, the account the change ran as, and the program. Rule 100405 is unchanged and still handles changes with no login behind them.

The audit plugin package is installed on the manager. The plugin file Wazuh creates is owned by root with group root and the same mode as the other files in its folder.

## Environment

Wazuh manager: VMID 202, 10.10.50.202, VLAN 50

Windows desktop: 10.10.65.11, VLAN 65, the source of the DNS lookup

DNS: the pfSense resolver logs queries and forwards them to the manager by syslog

Push channel: the manager's Pushover integration fires on level 10 and above. Level 3 is logged only

Rules file: /var/ossec/etc/rules/local_rules.xml

Manager configuration file: /var/ossec/etc/ossec.conf

Log times in script output are in UTC. Phone times are local.

## Part 1: DNS Tunneling Rule and the TPM Attestation Lookup

### 1.1 The alert

The push arrived when the desktop was turned on and signed in:

```
DNS: possible DNS TUNNELING. 10.10.65.11 looked up a name with a very long random-looking part: intc-keyid-<40 hexadecimal characters>-v2.microsoftaik.azure.net. One push per 30 minutes.
Rule: 100324  Agent: 000
```

### 1.2 Why the rule fired

Rule 100324 as it exists on the manager:

```xml
<rule id="100324" level="10" ignore="1800">
  <if_sid>100323</if_sid>
  <match type="pcre2">info: [\d.]+ \S*[A-Za-z0-9_-]{52,}\.\S* \S+ IN$</match>
  <description>DNS: possible DNS TUNNELING. $(srcip) looked up a name with a very long random-looking part: $(dns_query) One push per 30 minutes.</description>
</rule>
```

It matches any name with one label of 52 or more of those characters. The first label of the name is 11 characters for the vendor prefix and the word keyid, 40 for the key ID, and 3 for the suffix, which is 54.

### 1.3 What the name is

The name is Microsoft's TPM attestation service. Windows requests an attestation key certificate from it, and the host name is built from the TPM vendor code and the ID of the TPM's endorsement key. Microsoft's Windows Autopilot networking requirements list the domain as the URL pattern the TPM attestation process needs. Two Microsoft support threads show the same name shape with the same vendor prefix.

### 1.4 The rule added

```xml
<group name="pfsense,dns,">

  <rule id="100328" level="3">
    <if_sid>100324</if_sid>
    <match type="pcre2">(?i)info: [\d.]+ [a-z]{3,4}-keyid-[0-9a-f]{40}-v\d{1,2}\.microsoftaik\.azure\.net\. \S+ IN$</match>
    <description>DNS: $(srcip) looked up the Microsoft TPM attestation service ($(dns_query)). Normal Windows behavior. Logged only.</description>
  </rule>

</group>
```

It is a child of 100324, so it is only considered for lines 100324 already matched. It requires the whole name to be the vendor prefix, the word keyid, exactly 40 hexadecimal characters, the version suffix, and the Microsoft domain, with nothing after it.

### 1.5 Install

Desktop, PowerShell. Copy the script to the manager:

```powershell
scp "D:\Users\********\Downloads\tune-wazuh-rule-100324.sh" ********@10.10.50.202:/home/********/
```

Manager. Verify the file and run it:

```bash
cd /home/******** && sha256sum tune-wazuh-rule-100324.sh
```

```bash
sudo bash tune-wazuh-rule-100324.sh
```

The script backs up the rules file to /root, appends the rule, validates with wazuh-analysisd -t, and runs six tests with wazuh-logtest before the manager is restarted. If validation or any test fails it restores the backup and stops.

The six tests:

- The lookup from that morning matches 100328
- The same lookup in mixed case from the laptop matches 100328
- A long random name on another domain still matches 100324
- A look-alike with the Microsoft name in the middle of another domain still matches 100324
- A long random name under the Microsoft domain that is not the keyid shape still matches 100324
- An ordinary lookup matches only the base rule 100323

Expected: OK lines, six PASS lines, and DONE. One push from rule 100405 is expected, because the script changes the rules file.

Note on the published script: the endorsement key ID in its test lines is replaced with a placeholder, so its checksum differs from the copy that was run.

### 1.6 Live test

Desktop, PowerShell. Clear the client cache and look the name up on purpose:

```powershell
Clear-DnsClientCache; Resolve-DnsName intc-keyid-<40 hexadecimal characters>-v2.microsoftaik.azure.net
```

Manager. Count the alerts under the new rule:

```bash
sudo grep -c '"id":"100328"' /var/ossec/logs/alerts/alerts.json
```

Observed: 2, and no push arrived.

## Part 2: Who Changed Wazuh's Own Files

### 2.1 The alert

Running the Part 1 script produced this push, as expected:

```
Wazuh: one of its OWN rule, decoder, configuration, or integration files was added, changed, or deleted: /var/ossec/etc/rules/local_rules.xml
Rule: 100405  Agent: 000
```

The alert is about the file change, not about the sudo login that came before it. It does not say who made the change.

### 2.2 Check what who-data needs

Wazuh's who-data mode adds the account behind a file change, using the Linux audit service. Wazuh's documentation lists what it needs: the audit service, the audit plugin package on newer audit versions, and no audit rule that suppresses task auditing.

Manager. Read-only check:

```bash
sudo bash -c 'echo "== auditd:"; systemctl is-active auditd; echo "== plugin package:"; dpkg -l audispd-plugins 2>/dev/null | tail -1; echo "== never,task rule:"; grep -rn "never,task" /etc/audit/rules.d/ /etc/audit/audit.rules; auditctl -l | grep -n "never,task"; echo "== monitored folders:"; grep -n "<directories" /var/ossec/etc/ossec.conf'
```

The last part prints only the monitored folder lines. It does not print the rest of the configuration file, which holds the push service credentials.

Observed:

```
== auditd:
active
== plugin package:
un  audispd-plugins <none>       <none>       (no description available)
== never,task rule:
== monitored folders:
    <directories>/etc,/usr/bin,/usr/sbin</directories>
    <directories>/bin,/sbin,/boot</directories>
    <directories realtime="yes">/var/ossec/etc/rules,/var/ossec/etc/decoders,/var/ossec/etc/lists,/var/ossec/integrations</directories>
    <directories realtime="yes" recursion_level="0">/var/ossec/etc</directories>
    <directories realtime="yes">/root/.ssh,/home/*/.ssh</directories>
    <directories realtime="yes">/etc/ssh,/etc/cron.d,/etc/cron.daily,/etc/cron.hourly,/var/spool/cron,/etc/systemd/system</directories>
```

The audit service was active and the suppressing rule was absent. The plugin package was not installed, and the audit version on this system is one that needs it.

### 2.3 The changes

Two monitoring lines change from real-time to who-data. Who-data includes real-time monitoring, so nothing is lost. Before:

```xml
<directories realtime="yes">/var/ossec/etc/rules,/var/ossec/etc/decoders,/var/ossec/etc/lists,/var/ossec/integrations</directories>
<directories realtime="yes" recursion_level="0">/var/ossec/etc</directories>
```

After:

```xml
<directories whodata="yes">/var/ossec/etc/rules,/var/ossec/etc/decoders,/var/ossec/etc/lists,/var/ossec/integrations</directories>
<directories whodata="yes" recursion_level="0">/var/ossec/etc</directories>
```

The other four monitoring lines are not touched.

The rule added:

```xml
<group name="local,syscheck,monitoring_health,">

  <rule id="100412" level="10">
    <if_sid>100405</if_sid>
    <field name="audit_name">\S</field>
    <field name="file" negate="yes">^/var/ossec/etc/lists/threat-intel/</field>
    <description>Wazuh: one of its OWN rule, decoder, configuration, or integration files was added, changed, or deleted: $(file) Changed by: $(audit_name), running as $(effective_name), with the program $(process_name).</description>
  </rule>

</group>
```

audit_name is the account that logged in. effective_name is the account the change ran as, which is root when sudo is used. The rule only matches when a login account is present, so changes made by timers and services stay on rule 100405.

The second field line is there because Wazuh checks sibling child rules in order of level, highest first. Rule 100405 already has a logged-only child for threat intelligence list refreshes. Without the exclusion, the new level 10 rule would be checked first and would turn those refreshes into pushes.

### 2.4 Install

Desktop, PowerShell. Copy the script to the manager:

```powershell
scp "D:\Users\********\Downloads\add-wazuh-whodata-own-files.sh" ********@10.10.50.202:/home/********/
```

Manager. Verify the file and run it:

```bash
cd /home/******** && echo "68dc8c8782f49e1ee419d8a097010ae72dea640673fa6ca59486c716c6a6982e  add-wazuh-whodata-own-files.sh" | sha256sum -c
```

```bash
sudo bash add-wazuh-whodata-own-files.sh
```

What the script does, in order:

1. Pre-checks that change nothing: the new rule ID is free, the parent rule exists, the parent has no child rules other than the known one, both monitoring lines are present exactly once, the audit service is active, and the audit rules are not locked
2. Backs up the rules file and the configuration file to /root and saves the list of loaded audit rules
3. Installs the audit plugin package and restarts the audit service, then confirms the same number of audit rules loaded as before
4. Switches the two lines and appends the rule
5. Validates with wazuh-analysisd -t and wazuh-syscheckd -t
6. Restarts the manager and waits for who-data to add its audit rules
7. Restores both files and restarts on the old settings if any step after the backup fails

Expected: OK lines, a wait while file monitoring finishes its first scan, the who-data audit rules listed, and DONE. Two pushes from rule 100405 in the original wording are expected, one for each file the script changes.

### 2.5 Live test

Manager. Add a test file to a monitored folder, wait, and remove it:

```bash
sudo bash -c 'touch /var/ossec/etc/lists/whodata-test.tmp; sleep 20; rm -f /var/ossec/etc/lists/whodata-test.tmp'
```

Observed: two pushes, one for the file added and one for the file deleted, each reading:

```
Wazuh: one of its OWN rule, decoder, configuration, or integration files was added, changed, or deleted: /var/ossec/etc/lists/whodata-test.tmp Changed by: ********, running as root, with the program ...
```

Manager. Count the alerts under the new rule:

```bash
sudo grep -c '"id":"100412"' /var/ossec/logs/alerts/alerts.json
```

Observed: 2.

## Part 3: Audit Plugin File Group Owner

### 3.1 The alert

About a minute after who-data started, a third push arrived between the two test pushes:

```
Wazuh: a SECURITY CHECK went from PASSED to FAILED: Ensure audit configuration files group owner is configured.
```

### 3.2 Find the file

Manager. Read-only check:

```bash
sudo bash -c 'echo "== plugins.d:"; ls -l /etc/audit/plugins.d/; echo "== files under /etc/audit whose group is not root:"; find -L /etc/audit -type f ! -group root -exec ls -lL {} \;'
```

Observed:

```
== plugins.d:
-rw-r----- 1 root root   af_unix.conf
-rw-r--r-- 1 root wazuh  af_wazuh.conf
-rw-r----- 1 root root   audispd-zos-remote.conf
-rw-r----- 1 root root   au-remote.conf
-rw-r----- 1 root root   syslog.conf
== files under /etc/audit whose group is not root:
-rw-r--r-- 1 root wazuh  /etc/audit/plugins.d/af_wazuh.conf
```

Sizes and dates are trimmed from the listing above. Wazuh created af_wazuh.conf when who-data started. It is the only file in the folder with a group other than root, and the only one readable by everyone.

### 3.3 The fix

Set the file to the same owner, group, and mode as the others in its folder. Both the audit service and Wazuh's file monitor run as root, so both can still read it. Wazuh's source shows it rewrites the file only when it is missing or its contents differ.

Desktop, PowerShell. Copy the script to the manager:

```powershell
scp "D:\Users\********\Downloads\fix-af-wazuh-conf-group.sh" ********@10.10.50.202:/home/********/
```

Manager. Verify the file and run it:

```bash
cd /home/******** && echo "12fa717d2b1aba35f3b40c6edf3aca596bcdbf2f56112ac2075cafe56fd26b4d  fix-af-wazuh-conf-group.sh" | sha256sum -c
```

```bash
sudo bash fix-af-wazuh-conf-group.sh
```

Observed:

```
fix-af-wazuh-conf-group.sh: OK
2026-10-09 16:47:28 START: fix-af-wazuh-conf-group.sh
2026-10-09 16:47:28 OK: /etc/audit/plugins.d/af_wazuh.conf is currently root:wazuh 644
2026-10-09 16:47:28 OK: change needed
2026-10-09 16:47:28 OK: /etc/audit/plugins.d/af_wazuh.conf is now root:root 640
2026-10-09 16:47:31 OK: auditd restarted and is active
2026-10-09 16:47:31 Restarting wazuh-manager. This can take several minutes.
2026-10-09 16:47:50 OK: wazuh-manager restarted and is active
2026-10-09 16:47:50 Waiting for who-data to add its audit rule (up to 600 seconds).
2026-10-09 16:47:50 OK: who-data audit rules are loaded:
-w /var/ossec/etc -p wa -k wazuh_fim
-w /var/ossec/etc/decoders -p wa -k wazuh_fim
-w /var/ossec/etc/lists -p wa -k wazuh_fim
-w /var/ossec/etc/rules -p wa -k wazuh_fim
-w /var/ossec/integrations -p wa -k wazuh_fim
2026-10-09 16:47:50 OK: after both restarts the file is still root:root 640. Wazuh did not rewrite it.
2026-10-09 16:47:50 DONE: /etc/audit/plugins.d/af_wazuh.conf is root:root 640 and who-data is running.
```

### 3.4 Verify

The script found the who-data audit rules in the same second the manager came back. They may have been left over from before the restart, so the last three lines of that output are not proof on their own. See Troubleshooting Notes.

Manager. Repeat the who-data test:

```bash
sudo bash -c 'touch /var/ossec/etc/lists/whodata-test.tmp; sleep 20; rm -f /var/ossec/etc/lists/whodata-test.tmp'
```

Manager. Read the latest result of the security check:

```bash
sudo grep 'audit configuration files group owner' /var/ossec/logs/alerts/alerts.json | grep -o '"result":"[a-z ]*"' | tail -n 1
```

Observed:

```
"result":"passed"
```

Manager. Count the who-data alerts and read the file's owner, group, and mode again:

```bash
sudo bash -c 'echo "== 100412 alerts (expect 4):"; grep -c "\"id\":\"100412\"" /var/ossec/logs/alerts/alerts.json; echo "== plugin file (expect root:root 640):"; stat -c "%U:%G %a" /etc/audit/plugins.d/af_wazuh.conf'
```

Observed:

```
== 100412 alerts (expect 4):
4
== plugin file (expect root:root 640):
root:root 640
```

The count going from 2 to 4 shows the two new test events carried who-data after the change, so who-data works with the corrected owner, group, and mode.

## Troubleshooting Notes

### Who-data caused a security check to fail

Symptom: a push that a security check went from passed to failed, naming the group owner of audit configuration files.

Cause: when who-data starts, Wazuh writes its plugin file into the audit plugins folder with the wazuh group and a mode readable by everyone.

Fix: Part 3. Owner root, group root, and the same mode as the other files in the folder.

### The fix script reported success too early

Symptom: the script printed that who-data was running and that the file had not been rewritten, in the same second the manager finished restarting.

Cause: the script decides who-data has started by looking for its audit rules. Those rules were already loaded from before the restart, so the check passed without waiting for the new start.

Fix: none to the system. The proof was taken from the second manual check in 3.4 instead. If this script is reused, its wait should look for evidence that is new since the restart.

## Open Items

The second pair of who-data pushes was not confirmed on the phone. The alerts are logged at push level.

Only the form of the attestation name with the version suffix is exempted. The older form without it is one character under the tunneling rule's threshold and does not reach that rule.

Changes with no login behind them, such as timers and services, keep the original 100405 wording.

The corrected plugin file has been through one restart of both services and not yet through a reboot of the manager.

This work is not yet logged as a GLPI Change.

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

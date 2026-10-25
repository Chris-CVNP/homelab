# Wazuh Indexer Recovery and CrowdSec Indexing Fix Runbook

**System:** Wazuh server, Proxmox VMID 202, 10.10.50.202
**Host:** Dell PowerEdge R320 running Proxmox VE
**Components:** Wazuh manager, indexer, dashboard, and Filebeat on one VM
**Performed:** 6 October 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks are displayed as they appear, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow.

## Purpose

This runbook documents how a dead Wazuh dashboard was diagnosed and restored, how the alerts it missed were accounted for, and how a separate fault that was silently dropping CrowdSec alerts from the dashboard was found and fixed. It is written so another technician could repeat the procedure on the same system, or follow the same reasoning on a similar one.

## Final State

The indexer starts with a 5 minute start timeout set by a systemd drop-in. The manager runs a check every five minutes that reports the state of the indexer, the dashboard, and Filebeat, and rule 100411 sends a push when any of them is not running. An index template named wazuh-crowdsec-decisions tells the indexer to store the field data.crowdsec.alert.decisions without parsing it. Every October daily index holds the same number of alerts as the manager's archive file for that day.

## Environment

Wazuh server: VM 202 at 10.10.50.202 on VLAN 50, all four Wazuh components on the one VM

Agents reporting to it: the Proxmox host, the Jellyfin and Caddy host (VM 200), the GLPI host (VM 201), and the desktop

CrowdSec runs on VM 200 and writes its alerts to a file that the VM 200 agent reads

Alert archive on the manager: one compressed file per day under /var/ossec/logs/alerts, in a folder per year and month

Indexer API: reachable only from the VM itself, authenticated with the admin certificate in /etc/wazuh-indexer/certs. Its port is shown as **** in the commands below

Server clock: UTC. Every timestamp in the output below is UTC

All scripts are in the scripts folder next to this runbook. Each one logs to its own file under /var/log, refuses to run without sudo, and exits with an error rather than guessing when something it needs is missing.

## Before Starting: Copy the Scripts to the Server

The scripts are copied as files, not pasted into the terminal. A long script pasted as one block did not arrive intact on this system.

From the workstation, in the folder holding the scripts:

```powershell
Get-ChildItem *.sh | ForEach-Object { scp $_.FullName ********@10.10.50.202: }
```

## Part 1: Find Out Why the Dashboard Is Not Ready

Symptom: https://10.10.50.202 loads a blank page reading "Wazuh dashboard server is not ready yet", from more than one device. A page that loads at all means the network path and the dashboard service are fine. That message means the dashboard cannot reach the indexer behind it.

On VM 202:

```bash
sudo bash ~/check-wazuh-dashboard.sh
```

This changes nothing. It reports the state of the four services, disk and memory, any out-of-memory kills in the last three days, and the most recent journal lines for the indexer and the dashboard. Lines containing the word password are filtered out.

Result on 6 October:

```
wazuh-indexer: failed
wazuh-dashboard: active
wazuh-manager: active
filebeat: active
```

Disk was at 24 percent used. About 10 GB of memory was available. There were no out-of-memory kills. The indexer's journal ended with:

```
Oct 01 19:27:07 wazuh systemd[1]: wazuh-indexer.service: start operation timed out. Terminating.
Oct 01 19:27:07 wazuh systemd[1]: wazuh-indexer.service: Failed with result 'timeout'.
Oct 01 19:27:07 wazuh systemd[1]: Failed to start wazuh-indexer.service - wazuh-indexer.
```

The dashboard's journal was a repeating connection refused error against the indexer.

How to read it: the indexer was still starting when systemd's start timeout expired, and systemd killed it. It was not out of disk, not out of memory, and it did not crash. It had been down since the boot on 1 October.

If the result is different, stop here. A full disk, an out-of-memory kill, or an error in the indexer's own log is a different problem and Part 2 will not fix it.

## Part 2: Raise the Start Timeout and Start the Indexer

On VM 202:

```bash
sudo bash ~/fix-wazuh-indexer-timeout.sh
```

The script records the timeout before the change, backs up any existing drop-in, writes a drop-in setting the start timeout to 300 seconds, reloads systemd, clears the failed state, starts the indexer, and confirms it is listening. A drop-in is used so the vendor's unit file is left alone and a package update does not undo the change.

The file it writes is /etc/systemd/system/wazuh-indexer.service.d/startup-timeout.conf:

```ini
[Service]
TimeoutStartSec=300
```

Result, with the line naming the listening port left out:

```
2026-10-06 16:02:39 Timeout before: 3min
2026-10-06 16:02:40 Timeout after: 5min
2026-10-06 16:02:40 Starting wazuh-indexer (can take a few minutes)
2026-10-06 16:03:24 wazuh-indexer: active
2026-10-06 16:03:24 Done. Refresh the dashboard in about a minute.
```

The indexer was up 44 seconds after the start command. The dashboard reconnects without being restarted. Refresh the page.

The value of 300 is a ceiling, not a delay. The commonly published value is 180. A larger one costs nothing when the service starts quickly, and this indexer had already shown it could need more than 180 at boot.

## Part 3: Find Out Whether Alerts Are Missing

Do not run a recovery yet. The manager kept running through the outage and kept writing alerts to disk, and Filebeat keeps its place in the alert file. Whether anything is missing from the indexer is a question to answer by counting.

### 3.1 Fact-finding

On VM 202:

```bash
sudo bash ~/factfind-wazuh-gap.sh
```

This is read-only. It lists the alert indices that exist, the archive files on disk, the Filebeat module manifest, and the existing rules and scheduled checks, so the later scripts are written against what is really on the system. Values of key and webhook settings in the manager configuration are masked in its output.

One limit to know about: its listing of archive files shows only the last 25 lines, so on a system with many files the earliest ones are cut off. Section 3.2 reads the folder directly and does not have that limit.

Result: an index existed for every day from 1 October through 6 October, which was the first sign that Filebeat had shipped its backlog.

### 3.2 Count disk against index

On VM 202:

```bash
sudo bash ~/verify-wazuh-alert-backfill.sh
```

For each compressed archive file in the current month, the script counts the alerts in it and asks the indexer how many documents that day's index holds.

Result:

```
Oct 01: on disk 175, indexed 175, COMPLETE
Oct 02: on disk 161, indexed 161, COMPLETE
Oct 03: on disk 224, indexed 224, COMPLETE
Oct 04: on disk 110, indexed 110, COMPLETE
Oct 05: on disk 9146, indexed 9139, SHORT by 7
RESULT: 1 day(s) short. Recovery needed for the days marked SHORT.
```

Four days needed nothing. One day was seven alerts short. The month and year are variables at the top of the script.

A whole-day recovery is the wrong tool for a result like this. Wazuh's recovery procedure re-sends every alert in the date range given to it, so using it on 5 October would have added 9,139 duplicates to recover 7. Parts 5 through 7 deal with the seven.

## Part 4: Alert When the Indexer, Dashboard, or Filebeat Stops

The indexer was down for five days and nothing said so. This part closes that gap.

### 4.1 Install

On VM 202:

```bash
sudo bash ~/add-wazuh-stack-watch.sh
```

The script refuses to run if rule 100410 or the check already exists. It backs up local_rules.xml and ossec.conf to /root with a timestamp, appends the two rules and the scheduled check, runs three tests through wazuh-logtest, and only then restarts the manager. If a test fails, or the manager does not come back active, it restores both files.

The scheduled check it adds to the manager's own configuration:

```xml
<localfile>
  <log_format>command</log_format>
  <command>for s in wazuh-indexer wazuh-dashboard filebeat; do echo "$s $(systemctl is-active $s)"; done</command>
  <alias>wazuh-stack-services</alias>
  <frequency>300</frequency>
</localfile>
```

The rules:

```xml
<rule id="100410" level="1">
  <if_sid>530</if_sid>
  <match>^ossec: output: 'wazuh-stack-services':</match>
  <description>Wazuh stack service check result.</description>
</rule>

<rule id="100411" level="10" ignore="3600">
  <if_sid>100410</if_sid>
  <match type="pcre2"> (?!active$|activating$)\S+$</match>
  <description>Wazuh: the INDEXER, DASHBOARD, or FILEBEAT on VM 202 is NOT RUNNING. Alerts still push, but the dashboard is not being fed. One push per hour while it stays down.</description>
</rule>
```

Rule 100410 matches every check line and is logged only. Rule 100411 fires when the state at the end of the line is anything other than active or activating. The activating state is allowed so a normal reboot does not send a push while the indexer is still starting. Level 10 is the level at which this system sends a push. The ignore value limits it to one push an hour while the fault continues.

Result:

```
2026-10-06 16:12:47 Backups: /root/local_rules.xml.bak-20261006-161247 and /root/ossec.conf.bak-20261006-161247
2026-10-06 16:12:49 PASS: failed state fires 100411
2026-10-06 16:12:51 PASS: active state stays at 100410
2026-10-06 16:12:52 PASS: activating state stays at 100410
2026-10-06 16:13:11 wazuh-manager: active
2026-10-06 16:13:11 Done. Rules 100410 and 100411 are live. First check runs within 5 minutes.
```

### 4.2 Live test

A rule passing in the test harness is not the same as a push arriving. Filebeat is the safest of the three services to stop for the test, because it resumes from where it left off.

On VM 202:

```bash
sudo systemctl stop filebeat
```

Wait for the push. The check runs every five minutes, so it can take that long.

On VM 202, once the push has arrived:

```bash
sudo systemctl start filebeat
```

Result: the push arrived after several minutes and named the fault. Filebeat was started again.

## Part 5: Identify the Missing Alerts and Why They Were Refused

### 5.1 Which alerts

On VM 202:

```bash
sudo bash ~/find-missing-wazuh-alerts.sh
```

Every Wazuh alert has an ID. The script fetches the IDs held in the day's index, reads the day's archive file, and reports each alert whose ID is not in the index. It prints a one line summary of each: time, rule, level, agent, decoder, size, and the names of its data fields. It does not print log contents. The full lines are saved to a file under /root readable only by root, for the re-send in Part 7.

The day, index, and output file are variables at the top of the script. The index query returns at most 10,000 IDs, which covered this day. A busier day would need the query paged.

Result, with the source addresses left out:

| Time (UTC) | Rule | What it was | Size |
|---|---|---|---|
| 04:41:55 | 100205 | Probe for secrets and config files, banned | 13.1 KB |
| 04:41:55 | 100214 | Automated scan, banned | 24.7 KB |
| 06:37:25 | 100207 | Admin login page probing, banned | 7.8 KB |
| 06:37:27 | 100214 | Automated scan, banned | 9.3 KB |
| 11:24:46 | 100213 | Known exploit attempt, banned | 5.4 KB |
| 12:32:02 | 100213 | Known exploit attempt, banned | 5.4 KB |
| 14:31:23 | 100213 | Known exploit attempt, banned | 5.6 KB |

All seven came from the same agent, used the JSON decoder, and carried a single data field named crowdsec. Seven alerts spread across ten hours, all of one kind, is not loss from an outage. It is the indexer refusing one kind of document.

### 5.2 Why

When the indexer refuses a document, Filebeat logs the reason. The Filebeat log folder is readable only by root.

On VM 202:

```bash
sudo sh -c 'ls -la /var/log/filebeat/; echo "--- rejections ---"; (cat /var/log/filebeat/* 2>/dev/null; journalctl -u filebeat --since "2026-10-06" --no-pager) | grep -a "Cannot index event" | grep -aoE "status=[0-9]+\): \{\"type\":\"[a-z_]+\",\"reason\":\"[^\"]{0,200}" | sed "s/ Preview of.*//" | sort | uniq -c'
```

The whole pipeline runs inside one root shell on purpose. If the wildcard is left outside, the calling shell expands it without permission to read the folder, finds nothing, and the command searches nothing while appearing to succeed. The file listing at the top is there so an empty result can be told apart from a search that never ran. The sed step removes the preview of the field's value, so only the error type and the field name are printed.

Result: eight rejections. Seven read:

```
mapper_parsing_exception: failed to parse field [data.crowdsec.alert.decisions] of type [keyword]
```

One read:

```
mapper_parsing_exception: object mapping for [data.crowdsec.alert.decisions] tried to parse field [decisions] as object, but found a concrete value
```

The same field was being refused in both directions. On one day the index expected text and was sent structured data. On another it expected structured data and was sent text.

## Part 6: Establish Which Alerts Send Which Shape

Before choosing a fix, find out which shape is normal and what produces the other one.

On VM 202:

```bash
sudo bash ~/factfind-crowdsec-decisions.sh
```

This is read-only. For every CrowdSec alert on disk for the month it reports the shape of the decisions field by day and by rule, and then how each daily index mapped the field.

Result, summarized:

```
Oct 01 to Oct 04, rules 100205 100207 100213 100214 100215   decisions is list of dict
Oct 05  rules 100205 100207 100213 100214                    decisions is list of dict   x 7
Oct 05  rule 100219                                          decisions is text           x 2
Example of a text value: null

2026.10.01 to 2026.10.04: decisions mapped as an object with sub-fields
2026.10.05:               decisions mapped as keyword
2026.10.06:               decisions mapped as an object with sub-fields
```

Every ban alert sends a list of ban details. Rule 100219 is the notify-only post-exploitation profile. It makes no ban, so CrowdSec sends null, and the Wazuh JSON decoder stores a null as the text "null" by default.

The indexer types a field from the first value it sees in each daily index. On 5 October a rule 100219 alert arrived first, the field was typed as text, and all seven bans that day were refused.

## Part 7: Fix the Field and Re-send the Seven

On VM 202:

```bash
sudo bash ~/fix-crowdsec-decisions-indexing.sh
```

The script has two stages and stops if the first does not prove itself.

### Stage 1: the template

It installs a second index template alongside the stock Wazuh one, matching the alert indices, with a higher order value so it is applied on top:

```json
{
  "order": 10,
  "index_patterns": ["wazuh-alerts-4.x-*"],
  "mappings": {
    "properties": {
      "data": { "properties": {
        "crowdsec": { "properties": {
          "alert": { "properties": {
            "decisions": { "type": "object", "enabled": false }
          }}
        }}
      }}
    }
  }
}
```

A disabled object field is kept in the stored document but not parsed or indexed, so it accepts structured and non-structured values alike. When more than one template matches a new index their settings are merged, lower order first, so the stock template is not replaced or edited.

The script does not take either point on trust. It creates a throwaway index that matches the pattern, checks that the new field setting and the stock Wazuh fields are both present in it, indexes one test document with the field as a list and one with it as text, and deletes the test index. If any of that fails it removes the test index and the template and changes nothing else.

### Stage 2: the re-send

It checks that the saved alerts are not already in the index, so it is safe to run twice. It then writes them to a recovery file, adds that file's path to the Filebeat Wazuh module manifest after backing the manifest up, restarts Filebeat, waits for the day's document count to reach the expected number, restores the manifest, removes the recovery file, and restarts Filebeat again. This is Wazuh's published recovery method, applied to seven alerts instead of a date range.

One adjustment is made to the seven before they are sent. The 5 October index already existed with the field typed as text, and a field's type cannot be changed on an existing index. So the list is converted to its text form for these seven only. They would be refused a second time otherwise.

Result:

```
2026-10-06 16:40:32 Template wazuh-crowdsec-decisions installed (order 10)
2026-10-06 16:40:36 Test index mapping check: ours=True stock=True
2026-10-06 16:40:36 PASS: test alert with decisions as a list was accepted
2026-10-06 16:40:36 PASS: test alert with decisions as the text null was accepted in the same index
2026-10-06 16:40:36 Test index removed. Template stays. It applies to each new daily index from the next one created.
2026-10-06 16:40:36 Manifest backed up to /root/manifest.yml.bak-20261006-164031 and recovery path added
2026-10-06 16:40:37 Filebeat restarted. Waiting up to 180 seconds for 7 alerts (count 9139 to 9146)
2026-10-06 16:40:47 Filebeat manifest restored. filebeat: active
2026-10-06 16:40:47 Oct 5 index: before 9139, after 9146, target 9146
2026-10-06 16:40:47 RESULT: all 7 alerts indexed. Oct 5 is complete.
```

## Part 8: Confirm the Template on a Live Daily Index

The template applies only when an index is created. A daily index is created by the first alert after 00:00 UTC, so this check cannot pass until then. Run before that, it prints nothing, because the index does not exist yet.

On VM 202, with the index date set to the first day after the template was installed:

```bash
sudo curl -s -k --cert /etc/wazuh-indexer/certs/admin.pem --key /etc/wazuh-indexer/certs/admin-key.pem "https://127.0.0.1:****/wazuh-alerts-4.x-2026.10.07/_mapping" | grep -o '"decisions":{[^}]*}'
```

Expected:

```
"decisions":{"type":"object","enabled":false}
```

Result, run on the evening of 6 October local time, after the 7 October index had been created:

```
"decisions":{"type":"object","enabled":false}
```

The template is applied on a live daily index.

## Rollback

Each change can be undone separately.

The start timeout. On VM 202:

```bash
sudo rm /etc/systemd/system/wazuh-indexer.service.d/startup-timeout.conf
```

```bash
sudo systemctl daemon-reload
```

The stack service check and rules. On VM 202, using the backup names printed by the install script:

```bash
sudo cp -p /root/local_rules.xml.bak-20261006-161247 /var/ossec/etc/rules/local_rules.xml
```

```bash
sudo cp -p /root/ossec.conf.bak-20261006-161247 /var/ossec/etc/ossec.conf
```

```bash
sudo systemctl restart wazuh-manager
```

Restoring those two files also removes anything added to them after the backup was taken, so check that first.

The index template. On VM 202:

```bash
sudo curl -s -k --cert /etc/wazuh-indexer/certs/admin.pem --key /etc/wazuh-indexer/certs/admin-key.pem -X DELETE "https://127.0.0.1:****/_template/wazuh-crowdsec-decisions"
```

Removing the template affects only indices created afterward. Indices already created with it keep the field as a disabled object.

The re-sent alerts are ordinary documents in the 5 October index and are not rolled back.

## Issues Encountered

### Long scripts pasted into the terminal did not arrive intact

Symptom: the first script, pasted as one block, showed up garbled on screen. The second, pasted the same way, produced no file and no output.

Cause: the terminal did not accept a script of that length as a single paste.

Fix: every script after that was delivered as a file and copied to the server with scp.

### A search for rejections returned nothing and was wrong

Symptom: the first search of the Filebeat log for refused documents printed no lines, and that was read as proof there were none.

Cause: the command was sudo cat on a wildcard path. The wildcard was expanded by the calling shell, which has no permission to read the Filebeat log folder, so it matched nothing and the search ran over nothing.

Fix: the whole pipeline was moved inside one root shell, and a listing of the log folder was added at the top so an empty result shows whether the files were actually read. This is the command in section 5.2.

### A wrong theory about the day boundary

Symptom: with rejections apparently ruled out, seven missing alerts were unexplained.

Theory tested: the archive file is split by when an alert is written and the index by the alert's own timestamp, so alerts stamped just after midnight could sit in one day's file and another day's index.

Result: all 9,146 alerts in the file carried a 5 October timestamp. The theory was wrong, and the comparison by alert ID in section 5.1 was what found the real pattern.

### The recovery that was not needed

The plan after the indexer came back was to run Wazuh's recovery procedure over the outage. Counting first, in section 3.2, showed that Filebeat had already shipped four of the five days in full. Running the recovery across that range would have duplicated every alert in it.

### The verification that printed nothing

Symptom: the check in Part 8 was run on the same afternoon the template was installed and printed nothing.

Cause: the next daily index had not been created yet. Nothing was wrong.

## References

- Wazuh blog, Recover your data using Wazuh alerts backups: https://wazuh.com/blog/recover-your-data-using-wazuh-alert-backups/
- Wazuh documentation, Decoders syntax (json_null_field): https://documentation.wazuh.com/3.13/user-manual/ruleset/ruleset-xml-syntax/decoders.html
- OpenSearch documentation, Enabled mapping parameter: https://docs.opensearch.org/latest/mappings/mapping-parameters/enabled
- Elasticsearch documentation, legacy index templates and merge order: https://www.elastic.co/guide/en/elasticsearch/reference/current/indices-templates-v1.html
- Wazuh mailing list, start timeout on the indexer service: https://groups.google.com/g/wazuh/c/Kv-hmz6ak5A

## Open Items

The 5 minute start timeout has not been tested across a real reboot of VM 202. The original failure happened at boot, and a manual start is not the same test. The reboot test is: restart the VM, wait, and confirm the indexer reports active without being started by hand.

It is not established why the indexer needed more than 3 minutes at boot and 44 seconds when started by hand.

The 6 October index was created before the template and keeps its old typing, so a notify-only CrowdSec alert from that day would have been refused. Its push would still have arrived.

The one alert refused in the opposite direction, on an earlier day, has not been identified or re-sent. The scripts in Parts 5 and 7 would do it with the day changed.

The sub-fields of decisions are no longer searchable in the dashboard for indices created with the template. They are still shown when an alert is opened.

The file of saved alert lines under /root and the timestamped backups are still on VM 202.

This work has not yet been logged in GLPI.

Drafted with AI assistance from my own troubleshooting work and notes. The procedures, technical decisions, and verification steps reflect the actual work. See the AI disclosure in the README in this folder for details on how AI was used during this project.

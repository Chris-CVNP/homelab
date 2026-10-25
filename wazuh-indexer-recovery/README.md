# Wazuh: Dashboard Outage, Alert Backfill, and a CrowdSec Indexing Fix

**Reference:** GLPI Change, number to be added when logged
**Scope:** Steelbyte homelab, security monitoring
**System:** Wazuh server, Proxmox VMID 202, 10.10.50.202
**Date:** 6 October 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Software versions are left out on purpose.

## Objectives

- Find out why the Wazuh dashboard answered with "Wazuh dashboard server is not ready yet" and bring it back
- Make sure the same failure cannot sit unnoticed again
- Prove whether any alerts were lost from the dashboard while it was down, by counting rather than assuming
- Recover only what was actually missing, without duplicating what was already there
- Fix whatever caused the loss so it stops happening

## Tools Used

- `systemctl` and `journalctl` (service state, start timeout, and the reason a start failed)
- `df` and `free` (ruling out disk and memory before blaming anything else)
- A systemd drop-in file (raising the start timeout without editing the vendor unit file)
- `curl` against the indexer's local API with the admin certificate (index list, document counts, field mappings, index templates)
- `zcat` and `wc` (counting alerts in the manager's daily archive files)
- The Python interpreter that ships with the Wazuh manager (comparing alert IDs, tabulating field shapes)
- `wazuh-logtest` (proving new rules fire before the manager is restarted)
- The Filebeat Wazuh module manifest (re-sending recovered alerts through the normal pipeline)
- `scp` (moving scripts from the desktop to the server)

## Configuration

### Project Information

- **Type:** Self-motivated homelab work. This started as an outage I found myself, not an assigned ticket.
- **Host:** Dell PowerEdge R320, Proxmox VE
- **VMID:** 202, the Wazuh server (manager, indexer, dashboard, and Filebeat on one VM)
- **Address:** 10.10.50.202 on VLAN 50
- **Access:** LAN and VPN only, never exposed to the internet
- **Related:** the network this sits on is documented in ../network-topology.md

### How the pieces fit

This matters for everything below, so it is worth stating plainly. The Wazuh manager reads logs from the agents, applies rules, and writes every alert to a file on disk. It also sends my push notifications. Filebeat reads that alert file and ships each alert to the indexer. The indexer stores the alerts in one index per day. The dashboard is only a web front end that asks the indexer questions.

So the manager can be healthy and pushing alerts to my phone while the dashboard is completely dead, and that is exactly what happened.

### Summary

On 6 October I opened the dashboard from my phone and got a blank page reading "Wazuh dashboard server is not ready yet". The desktop showed the same thing. Both devices reaching the page told me the network path was fine and the problem was on the server.

A read-only check showed three of the four Wazuh services running and one failed: the indexer. Its journal showed it had been started at boot on 1 October, was still partway through starting when systemd's start timeout expired, and was killed. Nothing restarted it. It had been down for five days. Disk was at 24 percent, about 10 GB of memory was available, and there were no out-of-memory kills, so this was a slow start hitting a deadline and not a crash.

The fix was a systemd drop-in raising the indexer's start timeout from 3 minutes to 5. Started by hand afterward, the indexer was up in 44 seconds and the dashboard came back.

Two things were exposed by the outage, and I did both.

First, nothing had told me the indexer was down. I already had "watch the watchers" rules for agents and for CrowdSec, but nothing watching the Wazuh stack itself. I added a check that reports the state of the indexer, the dashboard, and Filebeat every five minutes, and a rule that pushes when any of them is not running. I tested it by stopping Filebeat and waiting for the push.

Second, I needed to know whether five days of alerts were missing from the dashboard. I expected to need Wazuh's recovery procedure. Before running it I counted the alerts in each day's archive file against the documents in each day's index. Four of the five days matched exactly. Filebeat had kept its place in the alert file and shipped the whole backlog by itself once the indexer came back. One day was short: 5 October had 9,146 alerts on disk and 9,139 in the index.

Seven missing out of nine thousand is not what an outage looks like, so I identified the exact seven by comparing alert IDs. All seven were CrowdSec ban alerts from the Jellyfin and Caddy host. The Filebeat log had the indexer's reason for refusing them: a mapping conflict on one field, `data.crowdsec.alert.decisions`.

That turned out to be a bug in my own setup that had nothing to do with the outage, described under Troubleshooting Notes. I fixed it with a small index template, proved the template on a throwaway index, and re-sent only the seven. The 5 October index now holds 9,146 of 9,146.

Evidence: screenshots/01-dashboard-not-ready.png shows the error as it appeared on my phone. The command output for every step is reproduced in the runbook.

## Steps Taken

The full procedure is in wazuh-indexer-recovery-runbook.md, written so another technician could repeat it. The order was:

1. Read-only check of the four Wazuh services, disk, memory, out-of-memory kills, and recent journal lines
2. Raise the indexer's start timeout with a drop-in, clear the failed state, start it, and confirm it is listening
3. Read-only fact-finding before changing anything else: which indices exist, which archive files exist, the Filebeat manifest, and the format of my existing watcher rules
4. Count alerts on disk against alerts indexed for every October day
5. Add the stack service check and its two rules, test them with wazuh-logtest, restart the manager, then prove the push with a real stopped service
6. Identify the exact alerts missing from the short day by comparing IDs
7. Read the indexer's rejection reasons out of the Filebeat log
8. Tabulate what shape the conflicting field takes, per day and per rule, and how each daily index had typed it
9. Install an index template that stores that one field without parsing it, prove it on a test index, then re-send the seven alerts and confirm the count

Every script that changes something takes a backup first, tests before it trusts, and puts things back if a test fails. The scripts that print log or configuration lines filter out the ones that could hold a credential.

## Troubleshooting Notes

Two things here are worth reading.

**The field that was two different things.** CrowdSec sends a `decisions` field with each alert. On a ban, it is a list of the ban details. I also have one notify-only CrowdSec profile for post-exploitation activity (rule 100219). That profile makes no ban, so CrowdSec sends null, and the Wazuh JSON decoder stores a null as the text "null" by default. So the same field arrives as structured data on most alerts and as plain text on a few.

The indexer decides a field's type from the first value it sees in each daily index and holds every later document to it. On 5 October the first CrowdSec alert of the day was a notify-only one. That day's index typed the field as text, and then refused all seven real bans that followed. The Filebeat log also held one rejection in the opposite direction from an earlier day, where bans arrived first and a notify-only alert was refused.

What made this hard to see is that nothing looked broken. Every one of those alerts still reached my phone, because pushes come from the manager. The only symptom was a dashboard quietly holding fewer alerts than it should, on days that happened to start with the wrong alert.

The fix is an index template that marks that one field as a disabled object. The indexer then keeps the value in the stored document but does not parse it, so it accepts either shape. The cost is that the sub-fields inside `decisions` (ban type, duration, scope) are visible when an alert is opened but cannot be searched or filtered on in the dashboard. My rules and pushes do not use the dashboard, so they are unaffected.

**An empty result that meant nothing.** My first search of the Filebeat log for rejections returned no lines, and I took that as proof there were none. It was not. The log folder is readable only by root, and the wildcard in the command was expanded by my own shell before sudo ever ran, so the command searched nothing. That sent the investigation down a wrong theory about alerts landing in the next day's index before the ID comparison put it back on track. The corrected command runs the whole thing in a root shell and lists the log files first, so an empty result can be told apart from a search that never happened.

The lesson I am keeping from that: a check that returns nothing has to be able to show it actually looked.

## Current Status

The dashboard is back and reachable from the desktop and from the phone. October has no gap in it.

What is finished and verified:

- The indexer's start timeout is 5 minutes, confirmed with `systemctl show` before and after
- The indexer starts and listens, and the dashboard loads
- Rules 100410 and 100411 are live. Three wazuh-logtest checks passed, and a real push arrived when Filebeat was stopped
- 1 through 4 October match exactly between disk and index, and 5 October matches after the re-send
- The template is installed, it combines with the stock Wazuh template, and a test index accepted the field in both shapes
- The template is confirmed on a live daily index. The 7 October index, the first one created after the template was installed, maps the field as a disabled object

What is configured but not yet proven, stated as such:

- **The timeout has not been tested across a real reboot.** The original failure happened at boot. A manual start took 44 seconds, which is well inside either limit, so I have not yet watched the indexer come up by itself after a restart of the VM under the new setting. Until that is done the fix is applied, not verified
- A field's setting cannot be changed on an index that already exists, so the 6 October index kept its old typing. A notify-only CrowdSec alert arriving that day would still have been refused. Every index from 7 October on accepts both shapes

Open items:

- The one alert rejected in the opposite direction on an earlier day has not been identified or re-sent
- I do not know why the indexer needed more than 3 minutes at boot when it needs under a minute started by hand. Everything on the VM starting at once is the likely reason, but I have not measured it
- The seven re-sent alerts carry `decisions` as text, because that is how the 5 October index had typed the field
- This work still needs to be logged in GLPI as a Change, with the push from the stopped-service test as its verification step

## Portfolio Card

Diagnosed a five-day outage of a self-hosted Wazuh dashboard to its real cause, a search backend killed by a systemd start timeout at boot while the rest of the stack stayed healthy, and corrected it with a drop-in override rather than editing the vendor unit file. Closed the monitoring gap that let it go unnoticed by adding a scheduled service check and alert rule for the SIEM's own components, verified with a rule test harness and then with a deliberate live failure. Measured the data impact instead of assuming it, reconciling per-day alert counts on disk against indexed documents, which showed the shipper had backfilled four of five days unaided and narrowed the loss to seven alerts. Traced those seven by ID to a field mapping conflict in which one JSON field arrived as structured data from some alerts and as a text null from others, causing the index to reject whichever shape arrived second each day. Resolved it with a targeted index template proven on a disposable index before use, then re-sent only the affected alerts through the normal ingestion path. All changes were scripted with backups, pre-flight tests, and automatic restore on failure, and with output filtered to keep credentials out of the terminal.

## AI Use Statement

AI was used throughout this work, and this section records what it actually did rather than a general acknowledgment.

Where it helped: reading the journal output and recognizing a start timeout rather than a crash. Checking claims against the Wazuh and OpenSearch documentation rather than answering from memory, including the start timeout remedy, the recovery procedure, how a disabled object field behaves, and how multiple index templates combine. Writing the scripts to my script standard, with backups and automatic restore. Proposing that the short day be reconciled by alert ID instead of re-sending the whole day, which is what kept nine thousand alerts from being duplicated.

The decisions are mine. Doing both the recovery and the new alerting rather than only getting the dashboard back was my call. So are the standing rules the scripts were written to: read-only fact-finding before any change, nothing that can print a secret, verification by a real event and not only a test harness, and stating plainly what has not been proven.

Where it was wrong, because that is the more useful half of this:

It told me the older days of the outage would need Wazuh's recovery procedure. They did not. Filebeat shipped the backlog by itself once the indexer was back. Counting first is what showed that, and running the recovery over the whole outage would have duplicated four complete days.

It handed me long scripts as paste-in blocks, which my terminal does not take cleanly. The first came through garbled on screen, and the second produced no file at all. It had to be delivered again as a file to copy over. That is a limit I had already hit before.

It gave me a log search that could not work, because the wildcard was expanded before sudo ran, and then read the empty result as proof that no alerts had been rejected. It followed that with a wrong theory about a midnight boundary. The rejections were in the log the whole time.

Its fact-finding script trimmed a file listing to the last 25 lines, which hid the archive files for the first four days of the month. That did not cause a wrong decision, but only because the next script read the folder directly.

The pattern matches the other projects in this repository. AI is good at structure and at telling me what to go read, and unreliable enough on specifics that every claim was checked against the actual system before anything was changed. Three of the four errors above were caught by a count or a comparison against real data, which is the working method and the reason for it.

## Files In This Folder

- README.md, this document
- wazuh-indexer-recovery-runbook.md, the full procedure with the output of each step, rollback, and the issues encountered
- scripts/check-wazuh-dashboard.sh, read-only check of the Wazuh services, disk, memory, and recent journal lines
- scripts/fix-wazuh-indexer-timeout.sh, raises the indexer start timeout with a drop-in and starts it
- scripts/factfind-wazuh-gap.sh, read-only fact-finding run before the recovery and alerting work
- scripts/verify-wazuh-alert-backfill.sh, read-only count of alerts on disk against alerts indexed, per day
- scripts/add-wazuh-stack-watch.sh, adds the stack service check and rules 100410 and 100411
- scripts/find-missing-wazuh-alerts.sh, read-only, identifies by ID which alerts are on disk but not indexed
- scripts/factfind-crowdsec-decisions.sh, read-only, tabulates the shape of the conflicting field and how each index typed it
- scripts/fix-crowdsec-decisions-indexing.sh, installs and proves the index template, then re-sends the rejected alerts
- screenshots/01-dashboard-not-ready.png, the error as first seen on the phone
- ../network-topology.md, the VLAN layout and VM inventory this system sits inside

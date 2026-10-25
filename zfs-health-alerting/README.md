# ZFS Pool Health Alerting

Author: SteelByte
Date: 2026-10-05
Status: Installed and verified

## Overview

The Proxmox host stores every VM disk, container, and the media library on a single ZFS pool. This project reviewed what ZFS was already doing to protect that data and closed the one real gap that the review found: a pool problem had no reliable way to reach me.

ZFS health events now flow through the same path as the rest of the homelab monitoring. The Proxmox host writes the events to its journal, the Wazuh agent ships them to the Wazuh manager, custom rules classify them, and anything urgent is sent to my phone as a push notification.

## What the review found

The review was read-only. It showed that the data protection side was already working and needed no changes.

| Item | Finding |
|---|---|
| Pool layout | One RAIDZ1 group of four spinning drives. ZFS can repair a bad block from parity, and the pool survives one disk failure. |
| Scheduled scrub | Already enabled by default. It runs on the second Sunday of every month. The last scrub finished with 0 errors and repaired nothing. |
| Scheduled TRIM | Already enabled by default on the first Sunday of every month. It has no effect on spinning drives. |
| Self-healing | Always on. ZFS verifies the checksum of every block it reads and repairs a bad block from parity. A scrub forces that check across the whole pool. |
| Compression | Enabled on every dataset. |
| Event daemon (ZED) | Running, and logging every pool event to the journal. |
| Drive health service | The SMART monitoring service is running. |
| Alerting | The gap. ZED only sends mail to the local root account. Whether that mail would ever become a push notification was not proven, and ZED sends nothing at all when a scrub finishes clean, so there was no evidence that scrubs were running. |

## What was built

Two scripts, both written to the homelab script standard (header block, variables at the top, log function, error handling with exit codes).

| Script | Runs on | Purpose |
|---|---|---|
| add-zfs-wazuh-rules.sh | Wazuh manager VM | Adds rules 100470 to 100479. Backs up the rules file first, tests every rule with wazuh-logtest, and restores the backup if any test or the manager restart fails. |
| add-zfs-health-check.sh | Proxmox host | Installs the helper check-zfs-health.sh and a systemd timer that runs it every 15 minutes. The helper is read-only against ZFS. |

The helper writes one line per pool to the journal with the tag zfs-health. Each line carries a status of OK, PROBLEM, or SCRUB_OVERDUE, plus the pool state, the total of the read, write, and checksum error counters, whether ZFS reports data errors, the error count from the last scrub, and the age of the last scrub in days.

## Alert rules

Level 12 is urgent, level 10 is a normal push, and anything below 10 is logged only.

| Rule | Source | Event | Level | Repeat limit |
|---|---|---|---|---|
| 100470 | ZED | Grouping rule for all ZED events | 0 | none |
| 100471 | ZED | A disk is FAULTED, DEGRADED, UNAVAIL, or REMOVED | 12 | none |
| 100472 | ZED | Read, write, or checksum error | 10 | 1 hour |
| 100473 | ZED | Scrub started | 3 | none |
| 100474 | ZED | Scrub finished | 3 | none |
| 100475 | ZED | Resilver (rebuild) started | 10 | none |
| 100476 | ZED | Resilver (rebuild) finished | 10 | none |
| 100477 | Health check | Pool is not healthy | 12 | 6 hours |
| 100478 | Health check | Pool is healthy | 3 | none |
| 100479 | Health check | Last scrub is older than 37 days, or its date cannot be read | 10 | 24 hours |

## Why two sources

The two sources cover each other, following the project rule that every automated job gets a paired check that alerts when it did not run.

ZED reports an event at the moment it happens. If that single event is missed, for example because the agent was down, nothing repeats it.

The health check reports the current state of the pool every 15 minutes, so a problem that was missed as an event is still caught on the next run. It also catches the silent failure that events cannot: a scrub that never ran produces no event at all, but the health check sees the age of the last scrub and alerts when it passes 37 days.

## Verification

| Check | Result |
|---|---|
| wazuh-logtest against sample lines for every alerting rule | 11 of 11 passed |
| Health check first run on the Proxmox host | Reported the pool as OK |
| Logged-only OK line reaching the Wazuh manager | Confirmed in the alert log |
| Live push tests sent through the real journal, agent, manager, and push path | 6 of 6 arrived: 100471, 100472, 100475, 100476, 100477, 100479 |

The live tests used clearly labelled test lines with a pool name of TEST. They did not touch the real pool.

## Known limitations

- Rules 100473 and 100474 (scrub started and finished) are proven by wazuh-logtest only. They will be confirmed by the next real scheduled scrub.
- The fault and error rules were tested with injected lines in the real ZED log format, not by faulting a disk. Deliberately degrading a single-parity pool to test an alert was judged not worth the risk.
- After a resilver or a cancelled scrub, ZFS no longer reports the date of the last completed scrub. Rule 100479 will then push once a day until the next scrub completes.
- RAIDZ1 tolerates one disk failure. This project adds detection, not more redundancy, and it is not a backup. Backups are a separate planned phase.

## Deliberately not changed

- The scrub schedule stays at the monthly default.
- Automatic TRIM stays off because the pool uses spinning drives.
- The pool feature upgrade that ZFS suggests was not run. It gives no health benefit and cannot be undone, so it is deferred until backups exist.

## Files

| File | Location |
|---|---|
| add-zfs-wazuh-rules.sh | Homelab repo, run on the Wazuh manager VM |
| add-zfs-health-check.sh | Homelab repo, run on the Proxmox host |
| check-zfs-health.sh | Installed on the Proxmox host under /usr/local/sbin |
| zfs-health-check.service and zfs-health-check.timer | Installed on the Proxmox host under /etc/systemd/system |
| RUNBOOK.md | Install, test, alert response, and rollback procedures |

## References

- Proxmox VE Administration Guide, ZFS on Linux chapter: https://pve.proxmox.com/pve-docs/pve-admin-guide.html#chapter_zfs
- Proxmox VE Notifications: https://pve.proxmox.com/wiki/Notifications
- OpenZFS ZED syslog script (event line format): https://github.com/openzfs/zfs/blob/master/cmd/zed/zed.d/all-syslog.sh
- zpool-events manual page (event classes): https://dyn.manpages.debian.org/testing/zfsutils-linux/zpool-events.8
- Wazuh rules syntax: https://documentation.wazuh.com/current/user-manual/ruleset/ruleset-xml-syntax/rules.html
- Klara Systems, Understanding ZFS Scrubs and Data Integrity: https://klarasystems.com/articles/understanding-zfs-scrubs-and-data-integrity/

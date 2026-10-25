# Runbook: ZFS Pool Health Alerting

Author: SteelByte
Date: 2026-10-05
Applies to: Proxmox host (ZFS pool rpool) and the Wazuh manager VM

## Scope

This runbook covers how to install, test, operate, and remove the ZFS pool health alerting described in the README. Host addresses are left out of this public document on purpose. Angle-bracket names such as `<wazuh-manager>` stand for the real host.

## Prerequisites

- Root access on the Proxmox host
- A sudo-capable account on the Wazuh manager VM
- The Wazuh agent on the Proxmox host is enrolled, connected, and reading the system journal
- The push notification integration on the Wazuh manager fires on level 10 and above
- Custom rule IDs 100470 to 100479 are unused

## Part 1: Baseline review

Run on: Proxmox host

This is read-only. It shows the pool layout and health, the last scrub result, the default scrub and TRIM schedule, and whether the event daemon is running.

```bash
zpool status -v; echo; zpool list -o name,size,alloc,free,frag,cap,health; echo; zpool get autotrim; echo; cat /etc/cron.d/zfsutils-linux; echo; systemctl is-active zfs-zed
```

Run on: Proxmox host

This confirms the boot method, shows recent event daemon log lines, and shows whether the drives are spinning (ROTA 1) or solid state (ROTA 0).

```bash
proxmox-boot-tool status; echo; journalctl -t zed --no-pager | tail -40; echo; systemctl is-active smartmontools; echo; lsblk -d -o NAME,ROTA,SIZE,MODEL
```

Expected: pool state ONLINE, all error counters 0, a recent scrub with 0 errors, and both services active.

## Part 2: Install the Wazuh rules

Run on: admin workstation (PowerShell)

```powershell
scp add-zfs-wazuh-rules.sh <user>@<wazuh-manager>:/tmp/
```

Run on: Wazuh manager VM

```bash
sudo bash /tmp/add-zfs-wazuh-rules.sh
```

Expected last lines:

```text
All 11 logtest checks passed
wazuh-manager is active, rules 100470 to 100479 are live
Done. Backup kept at /root/local_rules.xml.bak-<timestamp>
```

If any check fails, the script restores the backup by itself and exits with an error. Nothing is left half applied.

## Part 3: Install the health check

Run on: admin workstation (PowerShell)

```powershell
scp add-zfs-health-check.sh root@<proxmox-host>:/tmp/
```

Run on: Proxmox host

```bash
bash /tmp/add-zfs-health-check.sh
```

Expected: a zfs-health journal line with status=OK for the pool, and the timer listed with its next run time.

## Part 4: Live push tests

Run on: Proxmox host

These lines travel the real path (journal, agent, manager, push) with a pool name of TEST. They do not touch the real pool.

```bash
/usr/local/sbin/check-zfs-health.sh --test; sleep 5; logger -t zed "eid=0 class=statechange pool='TEST' vdev=TEST vdev_state=FAULTED"; sleep 5; logger -t zed "eid=0 class=checksum pool='TEST' vdev=TEST algorithm=fletcher4"; sleep 5; logger -t zed "eid=0 class=resilver_start pool='TEST'"; sleep 5; logger -t zed "eid=0 class=resilver_finish pool='TEST'"; sleep 5; logger -t zfs-health "status=SCRUB_OVERDUE pool=TEST health=TEST counters=0 data=test scrub_bad=0 scrub_age_days=99"
```

Expected: six push notifications, one each for rules 100477, 100471, 100472, 100475, 100476, and 100479.

After this test, rule 100477 stays quiet for 6 hours, rule 100472 for 1 hour, and rule 100479 for 24 hours. Rule 100471 has no quiet period.

## Part 5: Confirm the logged-only line

Run on: Wazuh manager VM

Rule 100478 (pool healthy) is logged and never pushed, so it is confirmed from the alert log.

```bash
sudo grep -c '"id":"100478"' /var/ossec/logs/alerts/alerts.json
```

Expected: 1 or more.

## Verification record (2026-10-05)

| Step | Result |
|---|---|
| Part 1 baseline | Pool ONLINE, four-drive RAIDZ1, all counters 0, last scrub 0 errors |
| Part 2 rules | 11 of 11 logtest checks passed, manager restarted and active |
| Part 3 health check | status=OK reported for the pool, timer enabled |
| Part 4 live tests | 6 of 6 pushes received |
| Part 5 logged-only line | Count of 1 |

## Alert response

For every alert, look at the pool before doing anything else. Do not reboot the host or pull a drive until the affected device is identified.

Run on: Proxmox host

```bash
zpool status -v rpool
```

| Rule | What it means | What to do |
|---|---|---|
| 100471 (level 12) | ZFS has marked a drive FAULTED, DEGRADED, UNAVAIL, or REMOVED. The pool has lost some or all of its redundancy. | Run the status command and note which device is affected. The pool survives one failed drive, so treat a second problem as an emergency. Plan the drive replacement. |
| 100472 (level 10) | A read, write, or checksum error was reported. ZFS repairs these from parity when it can. | Run the status command and check the READ, WRITE, and CKSUM columns. One repaired error is worth watching. Repeated errors on the same drive mean that drive is failing. |
| 100475 (level 10) | A rebuild onto a drive has started. | Expected after a drive replacement. Unexpected otherwise, so check the status output. |
| 100476 (level 10) | A rebuild has finished. | Run the status command and confirm the pool is ONLINE with no errors. |
| 100477 (level 12) | The 15-minute health check found the pool not ONLINE, a non-zero error counter, data errors, or scrub errors. | Run the status command, then read the health line for the detail (command below). |
| 100479 (level 10) | The last completed scrub is older than 37 days, or ZFS no longer reports its date. | Check the scan line in the status output. If no scrub is running, start one (command below). |

Run on: Proxmox host, to read the most recent health check lines

```bash
journalctl -t zfs-health -n 5 --no-pager
```

Run on: Proxmox host, to check the SMART data of a suspect drive (replace sdX with the device)

```bash
smartctl -a /dev/sdX
```

Run on: Proxmox host, to start a scrub by hand

```bash
zpool scrub rpool
```

Drive replacement is not covered by this runbook. The pool is also the boot pool, so a replacement drive needs its boot partitions set up as well as the ZFS data partition. Follow the "Changing a failed bootable device" procedure in the ZFS chapter of the Proxmox VE Administration Guide.

## Routine checks

Run on: Proxmox host, to confirm the timer is scheduled

```bash
systemctl list-timers zfs-health-check.timer --no-pager
```

Run on: Proxmox host, to run the health check now

```bash
systemctl start zfs-health-check.service && journalctl -t zfs-health -n 1 --no-pager
```

The scheduled scrub runs on the second Sunday of each month. Afterward, rules 100473 and 100474 should each appear once in the Wazuh alert log.

## Rollback

Run on: Wazuh manager VM

This restores the rules file from the backup taken by the install script. It also discards any rule changes made after that backup, so use it only if no later rule work has been done. Otherwise remove the ZFS rule group from local_rules.xml instead.

```bash
sudo cp -p /root/local_rules.xml.bak-<timestamp> /var/ossec/etc/rules/local_rules.xml && sudo systemctl restart wazuh-manager && systemctl is-active wazuh-manager
```

Run on: Proxmox host

```bash
systemctl disable --now zfs-health-check.timer && rm -f /etc/systemd/system/zfs-health-check.timer /etc/systemd/system/zfs-health-check.service /usr/local/sbin/check-zfs-health.sh && systemctl daemon-reload
```

Neither rollback step touches the pool, the scrub schedule, or the event daemon.

## Known limitations

- The scrub start and finish rules are confirmed by logtest only until the next real scheduled scrub.
- The fault and error rules were tested with injected lines in the real log format, not by faulting a drive.
- After a resilver or a cancelled scrub, rule 100479 pushes once a day until the next scrub completes, because ZFS no longer reports the date of the last completed scrub.
- This is detection only. It does not add redundancy and it is not a backup.

## Open items

- Record this work as a GLPI Change, with the six live pushes as its verification step.
- Confirm rules 100473 and 100474 after the next scheduled scrub.
- Revisit the deferred pool feature upgrade once backups exist.

Drafted with AI assistance from my own migration work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the migration README for details on how AI was used during this project.

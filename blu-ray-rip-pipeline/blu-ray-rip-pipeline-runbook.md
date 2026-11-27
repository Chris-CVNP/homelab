# Blu-ray and DVD Rip Pipeline Runbook

**Systems:** Desktop STEELBYTE (10.10.65.11), Proxmox VMID 204 RipEncode-01 on the R730 (10.10.50.204), Dell PowerEdge R320 (library host, 10.10.50.10), Proxmox VMID 200 (Jellyfin, 10.10.150.100), Proxmox VMID 202 (Wazuh manager, 10.10.50.202)
**Plan items:** desktop ripping, encoding on the R730, automatic naming, verified transfer, write-only library access
**Completed:** October 30, 2026, refined through November 27, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks, a masked account name as four asterisks, and a masked release number as [version].

## Purpose

This runbook documents the rip pipeline, written so another technician could repeat it:

- Part A: create and set up VMID 204
- Part B: Stage A, upload and verify
- Part C: Stage B, library key, encode queue, and Wazuh rules
- Part D: Stage C, disc watcher, pop-up, and suggestions
- Part E: later releases
- Part F: library upload logins
- Part G: keep the watcher running, with no window
- Part H: day-to-day commands

## Final State

Desktop:

- `D:\Rips\Rip-Disc.ps1`, the disc watcher and pop-up, run by the scheduled task `SteelByte Rip Disc` at logon, plus a trigger every five minutes, through `conhost.exe --headless`, one instance only
- `Send-Rip.ps1`, started by the watcher for each rip
- A dedicated SSH key for the upload account on VMID 204

VMID 204:

- `/srv/scratch` on its own disk: `drop` (the SFTP jail), `drop/incoming`, `drop/results`, `verified`, `work`, `failed`, `presets`
- An upload account that is SFTP only, jailed in `/srv/scratch/drop`, with no shell, no terminal, and no forwarding
- systemd path units: `rip-verify` (a manifest lands), `rip-analyze` (a disc scan lands), `rip-encode` (a verified job lands)
- `/usr/local/sbin/rip-encode.sh`, and `rip-plan.py`, `rip-analyze.py`, and `ripnames.py` in `/usr/local/lib/homelab-rip`
- `/var/lib/homelab-rip/discs.json` (the disc record) and `imdb.sqlite`, rebuilt weekly by `imdb-index.timer`
- The TMDB key and the Jellyfin key in root-only files, never printed
- `needrestart` set not to restart the rip services, so an update never kills an encode (see ../fleet-patch-automation)

R320:

- VMID 204's library key in root's `authorized_keys`, forced through `rrsync` write-only with no deletes, limited to `/mnt/pve/ripshare/movies` and to 10.10.50.204, no shell and no forwarding
- `replaced-cleanup.timer`, daily at 05:15, which deletes `.replaced/<job>` folders older than 30 days

VMID 202:

| Rule | Level | Meaning |
|---|---|---|
| 100490 | 3 | Any rip event |
| 100491 | 3 | Stage finished |
| 100492 | 10 | Failed at any stage, one push per job |
| 100493 | see Open Items | Added to the library |
| 100494 | 10 | Test event |
| 100768 | 3 | Library upload login on the R320 with VMID 204's key |

## Part A: Create and Set Up VMID 204

**R730:**

```bash
bash /root/create-vm204.sh
```

It checks the host, that VMID 204 and 10.10.50.204 are free, and that the desktop key is valid, downloads the Ubuntu cloud image and checks its SHA256 against Ubuntu's list, creates the VM with its system disk and scratch disk on `tank`, sets cloud-init, boots it, and waits for SSH. If any step after the VM exists fails, the VM is destroyed so the script can be run again. Expected:

```
DONE: VM 204 RipEncode-01 is running. Log in from the desktop as ****@10.10.50.204.
```

The MakeMKV mirror, its settings folder, and HandBrake's presets were copied from VMID 200 to VMID 204 before the next step.

**VMID 204:**

```bash
sudo bash /home/****/setup-vm204.sh
```

It sets the timezone, guest agent, automatic security updates, and the runtime libraries MakeMKV needs, formats and mounts the scratch disk only if it is exactly the expected size and has no filesystem, installs the MakeMKV mirror and HandBrake at VMID 200's releases (HandBrake is held so it does not update by itself), and installs the Wazuh agent at the manager's release, held. Nothing prints the MakeMKV key. Expected: `DONE: VM 204 base setup finished.`

## Part B: Stage A, Upload and Verify

Copy the desktop's upload public key to `/home/****/` on VMID 204 first.

**VMID 204:**

```bash
sudo bash /home/****/setup-rip-upload-vm204.sh
```

It lays out `/srv/scratch`, creates the upload account, adds the sshd `Match` block with `ChrootDirectory` and `ForceCommand internal-sftp`, checks `sshd -t`, checks that the admin login still works, and reloads ssh, restoring the sshd configuration on failure. It installs the verify step: when a job manifest lands in `incoming`, every file is checked by size and SHA-256 against the desktop's values. A match moves the files to `verified/<job>` and writes `results/<job>.ok`. A mismatch deletes the bad copies and writes `results/<job>.bad`. Expected: `DONE: Stage A receiving side ready on VM 204.`

The sender on the desktop hashes each file, uploads it, uploads the manifest last, and waits. On `.ok` it deletes the desktop files. On `.bad` it resends once. A second `.bad`, or no answer in 30 minutes, keeps the files.

Self-test of the sender, which sends nothing:

**Desktop (PowerShell 7):**

```powershell
pwsh -File D:\Users\****\Downloads\Send-Rip-v3-20261102.ps1 -SelfTest
```

## Part C: Stage B, Library Key, Encode Queue, and Rules

Copy VMID 204's library public key to `/root/vm204-library.pub` on the R320.

**R320:**

```bash
bash /root/install-library-key-r320.sh
```

It backs up `authorized_keys`, adds the key with its `rrsync` forced command and its source restriction, and restores the backup if the result does not verify. Expected:

```
DONE: VM 204 can add files to /mnt/pve/ripshare/movies and cannot delete or read anything.
```

**VMID 202:**

```bash
sudo bash /home/****/add-rip-wazuh-rules.sh
```

Expected: `DONE: all 4 logtest checks passed and wazuh-manager is active with rules 100490 to 100494.`

**VMID 204 (in a terminal, because it asks for the TMDB key at a hidden prompt):**

```bash
sudo bash /home/****/setup-encode-vm204.sh
```

It installs ffmpeg, builds the presets file from my two HandBrake presets renamed so they cannot clash with built-in names (Blu-ray at peak 30 fps instead of constant, no subtitles and no foreign-audio burn-in), stores and tests the TMDB key, installs the encode queue, points the agent at `/var/log/homelab-rip/rip.json`, then tests a 60-second sample encode, the library key (a write is allowed and a delete is refused), and one test alert, and starts the queue. Expected: `DONE: Stage B encode queue ready on VM 204.`

The queue takes the oldest verified job, encodes each file by source height (Blu-ray 1080p or DVD 720p, English AAC stereo plus English AC-3 surround when the source has it), checks each encode with ffprobe, names it, adds it to the library, checks the library copy by checksum, deletes the job, and asks Jellyfin to scan. When the queue is empty it drops the page cache so memory returns to the R730.

Library layout:

```
Movies/<Title>.mp4
Kids/<Title>.mp4
TV/<Show>/<Show> - Season - 01/<Show> - S01E02 - <Name>.mp4
TV/<Show>/<Show> - Season - 04/<Show> - S04E00 - <Name>.mp4     (a special)
TV/<Show>/<Show> - Season - 04/<Show> - S04E03.mp4              (no name found)
Cartoons/<Show>/<Show> - Season - 01/<Show> - S01E02 - <Name>.mp4
```

## Part D: Stage C, Disc Watcher, Pop-up, and Suggestions

**VMID 204:**

```bash
sudo bash /home/****/setup-stagec-vm204.sh
```

It installs the suggestion engine and its path unit, and the encode queue's Jellyfin scan, then tests an episode lookup in Jellyfin, a full analysis of a real disc scan, and one library scan request. Expected: `DONE: Stage C VM 204 side ready.`

On the desktop the watcher is installed with its installer, which runs the new version's self-test, refuses if MakeMKV is busy, backs up the running version, swaps it in, restarts the task, and puts the old version back if the watcher does not start.

**Desktop (PowerShell 7):**

```powershell
pwsh -File D:\Users\****\Downloads\Install-RipDisc-v14-20261111.ps1
```

Expected: `DONE: v14 installed and the disc watcher is running`.

## Part E: Later Releases

Each release on VMID 204 is installed with its own script, which backs up the files it replaces as `*.bak-<stamp>`, swaps them in by rename so a running encode finishes on the old version, and runs a live test against real data. The installers in this folder:

| Installer | What it added |
|---|---|
| install-ripreplace-v5-20261102.sh | Replace, and failed library steps keep their encodes for a retry |
| install-replaced-cleanup-v1-20261102.sh | On the R320, deletes replaced copies after 30 days |
| install-ripledger-v6-20261102.sh | The disc record, seeded with the discs already ripped and checked |
| install-ripnames-v7a-20261103.sh | TVmaze, IMDb, and Wikipedia names, split two-part episodes, and the rule that a name source must number the season the same way |
| install-ripanalyze-v7g-20261111.sh | A disc's record merged from the record file, the queue, and the desktop's waiting rips, and episodes on record for another disc are never offered again |

Every installer ends with a `DONE` line naming what its live test proved, for example:

```
DONE: v7g installed; OITNB S1 disc 3 reads as E08 to E10
```

Jellyfin was set to show specials within their seasons:

**VMID 204:**

```bash
python3 -I /home/****/set-jellyfin-specials-v1-20261103.py
```

## Part F: Library Upload Logins

Every library upload is a root login on the R320 from 10.10.50.204, so rule 100230 pushed about five times per job. Rule 100768 logs those at level 3 only when the user is root, the source is 10.10.50.204, and the key is the library key's fingerprint. Any other key or user from VMID 204, or any other source, still pushes at level 12.

**VMID 202 (the fingerprint is the library key's public fingerprint, masked here):**

```bash
bash /home/****/add-rip-ssh-exception-v1-20261102.sh SHA256:****
```

Expected: `DONE: both logtest checks passed and wazuh-manager is active with rule 100768.`

## Part G: Keep the Watcher Running, With No Window

**Symptom that started this part:** on November 24 the watcher stopped and discs were not picked up.

Both scripts back up the task to `D:\Rips` first, test themselves on the desktop, and put the task back if any check fails. Run them in an administrator PowerShell 7 window with no rip or send running.

**Desktop:**

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "D:\Users\****\Downloads\fix-ripdisc-task-v1-20261127.ps1"
```

It turns on the Task Scheduler history log, adds a trigger that tries to start the watcher every five minutes (the task ignores a new start while one is running, and the script holds a single-instance mutex), turns on StartWhenAvailable, then stops the watcher on purpose and confirms the task brings it back with no duplicate.

Windows Terminal is the default terminal on the desktop and ignores `-WindowStyle Hidden`, so the watcher still had a window.

**Desktop:**

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "D:\Users\****\Downloads\hide-ripdisc-window-v1-20261127.ps1"
```

Observed:

```
OK: task found, 2 trigger(s), runs as ****, repeat: PT5M
OK: task action changed
CHECK OK: action runs conhost --headless
CHECK OK: triggers unchanged
TEST OK: watcher PID 6224 running under conhost --headless (no window)
TEST OK: task restarted the watcher by itself in 15s, PID 11660, no window
TEST OK: extra start ignored, still 1 watcher
DONE: watcher runs with no window.
```

`conhost.exe --headless` is not documented by Microsoft, which is why the script tests the result and keeps a backup of the task.

## Part H: Day-to-Day Commands

**VMID 204:**

Follow the encode queue:

```bash
tail -f /var/log/rip-encode.log
```

Move a failed job back into the queue:

```bash
/usr/local/sbin/rip-encode.sh retry JOB
```

Mark episodes of a failed job Replace and retry it:

```bash
/usr/local/sbin/rip-encode.sh replace JOB EPISODE
```

Ask Jellyfin to scan now:

```bash
/usr/local/sbin/rip-encode.sh jf-refresh
```

List the discs on record for a season:

```bash
python3 -I /usr/local/lib/homelab-rip/rip-plan.py records "Show Name" 1
```

Read-only audit of missing, short, and swapped episodes:

```bash
python3 -I /home/****/audit-library-v2-20261104.py
```

## Issues

### Good uploads counted as failed

**Symptom:** the sender reported a failed upload when the file had arrived.
**Cause:** a log line inside a function became part of the function's return value in PowerShell.
**Fix:** the log function sends its line to the screen with `Out-Host`.

### Episodes numbered or named wrong

**Symptom:** some episodes landed under the wrong number, or with names from a different numbering.
**Cause:** one-title discs hid the next disc's episodes, and some name sources number seasons differently from the disc set.
**Fix:** the disc record, merging the record from every source, never offering an episode already on record for another disc, and using names only from sources whose episode count matches. The misfiled episodes were renamed with one-off scripts.

### A real episode marked as a duplicate

**Symptom:** a DVD episode was suggested as skip.
**Cause:** MakeMKV's segment text on DVDs does not mean the same as on Blu-ray.
**Fix:** DVD titles ignore the segment text.

### The watcher stopped and discs were missed

**Symptom:** no pop-up when a disc went in, from November 24.
**Cause:** no restart trigger, and a closable window. The history log was off, so the exact cause cannot be proven.
**Fix:** Part G.

## Open Items

- Confirm the pop-up appears with the watcher headless: eject the disc and put it back in
- Confirm rule 100493's level on VMID 202 matches the decision that a library add is logged, not pushed
- Remove MakeMKV and HandBrake from VMID 200
- Log this work in GLPI if it has not been logged

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

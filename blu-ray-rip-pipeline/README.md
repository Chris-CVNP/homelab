# Blu-ray and DVD Rip Pipeline

**Reference:** Item from the October 30, 2026 homelab review, moving ripping and encoding off the DMZ media server. GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, an automated pipeline from a disc in the desktop's drive to a named, verified file in the Jellyfin library, with a dedicated encode VM on the R730
**Systems:** Desktop STEELBYTE (10.10.65.11), Proxmox VMID 204 RipEncode-01 on the R730 (10.10.50.204), Dell PowerEdge R320 (library host, 10.10.50.10), Proxmox VMID 200 (Jellyfin, 10.10.150.100), Proxmox VMID 202 (Wazuh manager)
**Completed:** October 30, 2026 for the first working pipeline, refined through November 27, 2026, follow-ups open

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers and software version numbers are left out on purpose.

## Objectives

- Rip discs on the desktop, where the drive is, and encode them on the R730, which has the spare CPU and memory
- Take ripping and encoding off VMID 200, the internet-facing media server in the DMZ
- Fill in the title, season, episode numbers, and episode names automatically, with a pop-up to correct them
- File every result in the library layout: Movies and Kids by title, and show and season folders for TV and cartoons
- Delete a file from the desktop only after the server has confirmed an exact copy, and add to the library without ever being able to delete from it
- Keep English audio only, with stereo plus surround when the disc has it, and no subtitles
- Start a rip automatically whenever a disc goes in

## Tools Used

- MakeMKV for Windows on the desktop, and HandBrake's command-line encoder on VMID 204 with my own presets, at the same releases as VMID 200
- PowerShell 7 on the desktop: the disc watcher, the pop-up, and the sender, run by a scheduled task
- SFTP into a chroot jail on VMID 204, with SHA-256 checks of every file
- systemd path units on VMID 204, so each stage starts when its input file lands
- `rsync` to the R320 through `rrsync`, write-only and no deletes, limited to the library folder and to VMID 204's address
- TMDB, TVmaze, a local IMDb index built from the IMDb non-commercial datasets, and Wikipedia episode lists, for episode numbers and names
- The Jellyfin API, to check what is already in the library and to start a library scan
- Wazuh rules 100490 to 100494 and 100768 on VMID 202

## Configuration

### Project Information

- **Type:** Self-assigned infrastructure and automation work
- **Desktop:** disc watcher, MakeMKV, pop-up, sender, rip folder on D:
- **VMID 204:** Ubuntu cloud image, built with cloud-init, a large system disk plus a separate scratch disk on the R730's pool, memory ballooning so unused memory goes back to the host
- **Library:** on the R320's pool, shared to VMID 200 over virtiofs
- **Related:** the library backup in ../nightly-backups-r320-to-r730, and the push work in ../push-notification-refinement

### Why the design changed on day one

The first plan was a VM on the R730 that did both ripping and encoding, with the desktop's USB drive passed to it over the network with USB/IP. That was replaced the same day. MakeMKV for Windows reads the drive directly on the desktop, and only finished rips cross the network. The USB/IP script from the first plan is not used and is not in this folder.

### How a disc moves through the pipeline

1. The watcher on the desktop sees a video disc in the drive, asks the drive for its fastest read speed, and scans it with MakeMKV
2. The title list goes to VMID 204, which answers within seconds with suggestions: movie or TV, title, season, which titles to rip, episode numbers and names, and whether each is already in the library
3. A pop-up opens already filled in. Rip starts the rip, Re-check rebuilds the suggestions from corrected values, Cancel ejects the disc
4. MakeMKV rips the ticked titles to the desktop with a progress window. The disc ejects and the sender starts in its own window
5. The sender hashes each file, uploads it over SFTP, and uploads the job manifest last. VMID 204 checks every file's size and SHA-256. Only when VMID 204 answers that every file matches are the desktop copies deleted
6. VMID 204 encodes each file, checks each encode, names it, adds it to the library, checks the library copy by checksum, deletes its work files, and asks Jellyfin to scan
7. A failure at any stage keeps the files where they are and sends one push for that job

### Episode numbering and names

Episode numbers come from matching each title's running time to TMDB, from the episodes already in Jellyfin or waiting in the queue, and from a disc record. The disc record keeps each TV disc's titles, lengths, and the episodes they became, so the next disc in a season is numbered from the last one. Names come from TMDB first, then TVmaze, the local IMDb index, and Wikipedia. A source that numbers the season differently is not used for names. An episode with no name anywhere is filed by its season and episode number only. A special is episode 0 and is filed inside its season, and Jellyfin is set to show specials within their seasons.

### Replace

When a title is already in the library, Rip needs the Replace box ticked, so a duplicate is never sent by accident. VMID 204 pre-ticks Replace when the library copy is much shorter than the disc and TMDB, which is what a teaser ripped as an episode looks like. A replaced file is moved into a hidden folder in the library, which Jellyfin skips, and the R320 deletes those folders after 30 days. VMID 204's key still cannot delete anything.

### Summary

The full procedure, with every command, is in the runbook.

The first working pipeline went in on October 30 in three stages. Stage A built the upload jail and the verify step on VMID 204 and the sender on the desktop. Stage B added the encode queue, the write-only library key on the R320, and the Wazuh rules. Stage C added the disc watcher, the pop-up, and the suggestion engine. Releases on November 1 to 11 added the Replace option, kept encodes on a failed library step, the disc record, more name sources, specials, the Re-check button, drive speed control, crash-proof rips that resume after an interruption, and fixes found by ripping real discs. On November 2 rule 100768 stopped every library upload from pushing as an unexpected login on the R320. On November 27 the watcher was made to restart itself and to run with no window.

Evidence: the screenshots folder is reserved for redacted captures, listed under Files In This Folder.

## Steps Taken

The full procedure is in blu-ray-rip-pipeline-runbook.md. The parts were:

1. Create VMID 204 and set it up with the same MakeMKV and HandBrake releases and presets as VMID 200
2. Build the upload jail and the verify step, and the desktop sender
3. Add the write-only library key on the R320, the encode queue, and the rip rules on VMID 202
4. Add the disc watcher, the pop-up, and the suggestion engine
5. Add Replace, the disc record, the name sources, and specials
6. Stop library uploads from pushing as unexpected logins
7. Make the watcher restart itself and run hidden

Two things are worth calling out.

No file is deleted until its copy is proven. The desktop deletes a rip only after VMID 204 confirms the size and SHA-256 of every file, and VMID 204 deletes its work files only after the library copy matches by checksum. A failure anywhere leaves the files in place to resend or retry.

VMID 204 can add to the library and nothing else. Its key is limited by `rrsync` to the library folder, write-only, no deletes, from its own address, with no shell and no forwarding. Replacing a file is a move into a hidden folder that the R320 cleans up, not a delete.

## Troubleshooting Notes

Many issues came up while ripping real discs. The runbook lists the main ones with symptom, cause, and fix. Three are worth reading here.

A good upload was counted as failed. A log line written inside a PowerShell function became part of the function's return value, so the upload's exit code was read as text plus a number. The log function now sends its line to the screen with `Out-Host`.

Episodes were numbered wrong on some discs. On some TV sets, a disc with one long title hid the episodes on the next disc, and on others a name source numbered the season differently from the disc. Episodes landed under the wrong numbers for a few shows and were renamed by one-off scripts, which are not in this folder. The disc record and the rule that a name source must match the episode count came out of these.

The watcher stopped on November 24 and discs were not picked up. The task had no restart trigger, and the watcher ran in a normal window that was easy to close. Its exit code fits a closed window, but it cannot be proven, because the Task Scheduler history log was off. The task now tries to start the watcher every five minutes, which does nothing while one is running, and starts it through a headless console with no window.

## Current Status

The pipeline is in use. A disc in the desktop's drive is scanned, suggested, ripped, sent, verified, encoded, named, and added to the library, and the desktop and VMID 204 copies are cleaned up only after each copy is proven. The watcher restarts itself within five minutes and runs with no window. Routine rip activity does not push, and a failed rip or encode pushes once per job.

Open items:

- Confirm the rip pop-up still appears with the watcher running headless. The script cannot test the pop-up itself
- The November 8 decision was that a library add should be logged, not pushed. The change that set rule 100493's level is not among the scripts I have, so its current level is to be confirmed on VMID 202
- Remove MakeMKV and HandBrake from VMID 200 now that VMID 204 is proven, as decided at the start
- Run the library audit after each season and fix anything it reports
- This work is not yet confirmed as logged in GLPI

## Portfolio Card

Built an automated disc-to-library pipeline across three machines: a PowerShell disc watcher and pre-filled pop-up on the desktop, SFTP into a chroot jail with SHA-256 verification before any local delete, and an encode VM on a second hypervisor that names each file from TMDB, TVmaze, IMDb, and Wikipedia, matches episodes by running time and a per-disc record, and adds to the library through a write-only, no-delete `rrsync` key. Every stage is event-driven with systemd path units, keeps its files on failure, and reports through Wazuh with one push per failed job.

## AI Use Statement

AI assisted in this job. The work, the decisions, and the testing on my systems are mine. This section records where AI assisted, including where it was wrong.

Where it helped: I laid out the stages and built the pipeline to my script standard. AI assisted in drafting the scripts, the suggestion engine, and the name sources, and in testing each release against my real disc scans and the real TMDB data before I installed it.

The decisions are mine. Ripping on the desktop and encoding on the R730. Mirroring the MakeMKV release I trust before updating it. English audio only and no subtitles. Specials inside their season. Cartoon compilations without seasons or names. The library stays writable to Jellyfin, protected by snapshots and the R730 copy.

Where it was wrong:

The sender, drafted with AI assistance, had a return-value bug that reported good uploads as failed. It was a PowerShell behavior that should have been known.

The numbering, drafted with AI assistance, made mistakes on real discs that its tests did not catch, because the tests used discs already seen, not the ones that broke it. Several shows needed renaming afterward. Each fix came from a real disc.

The watcher, drafted with AI assistance, ran for weeks with no restart trigger and a closable window, and the history log that would have explained the November 24 stop was off. A long-running job needs a way back up and a record of why it stopped, from the start.

Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- blu-ray-rip-pipeline-runbook.md, the full procedure with every command and what was observed
- scripts/create-vm204.sh, creates VMID 204 from the cloud image on the R730
- scripts/setup-vm204.sh, base setup of VMID 204, MakeMKV and HandBrake mirrored from VMID 200, Wazuh agent
- scripts/setup-rip-upload-vm204.sh, the SFTP jail and verify step on VMID 204. Published under a neutral name because the original file name contains the account name
- scripts/install-library-key-r320.sh, VMID 204's write-only library key on the R320
- scripts/setup-encode-vm204.sh, the encode queue, presets, and TMDB key setup
- scripts/add-rip-wazuh-rules.sh, Wazuh rules 100490 to 100494
- scripts/setup-stagec-vm204.sh, the suggestion engine and the Jellyfin scan
- scripts/rip-encode-v6-20261102.sh, the encode queue, latest version
- scripts/rip-plan-v7-20261103.py, naming, probing, checking, and the disc record
- scripts/rip-analyze-v7g-20261111.py, the suggestion engine, latest version
- scripts/ripnames-v3-20261104.py, the TVmaze, IMDb, and Wikipedia name sources
- scripts/imdb-index-update-v1-20261103.py, the weekly local IMDb index
- scripts/audit-library-v2-20261104.py, read-only library audit
- scripts/set-jellyfin-specials-v1-20261103.py, shows specials within their seasons
- scripts/install-ripreplace-v5-20261102.sh, scripts/install-replaced-cleanup-v1-20261102.sh, scripts/install-ripledger-v6-20261102.sh, scripts/install-ripnames-v7a-20261103.sh, scripts/install-ripanalyze-v7g-20261111.sh, installers for the releases
- scripts/add-rip-ssh-exception-v1-20261102.sh, rule 100768 for VMID 204's library logins
- scripts/Rip-Disc-v14-20261111.ps1, the desktop disc watcher and pop-up, latest version
- scripts/Install-RipDisc-v14-20261111.ps1, installs a new watcher version with self-test and rollback
- scripts/Send-Rip-v3-20261102.ps1, the desktop sender
- scripts/fix-ripdisc-task-v1-20261127.ps1, the five-minute restart trigger
- scripts/hide-ripdisc-window-v1-20261127.ps1, runs the watcher with no window
- Not included: the USB/IP script from the first plan, the earlier release versions, and the one-off rename scripts for individual shows
- screenshots/, redacted captures:
  - 01-disc-popup-filled-in.png, the rip pop-up with the title, season and disc filled in and episodes matched to TMDB
  - 02-play-all-title-left-out.png, a play-all title found and left unticked
  - 03-recheck-before.png, the first guess before Re-check, with the wrong category and title
  - 04-recheck-after.png, the same disc after Re-check with the corrected details
  - 05-disc-record.png, a disc ripped before, numbered from the record of the last time
  - 06-replace-popup.png, titles already in the library shown unticked with a note
  - 07-replace-warning.png, the warning when a title already in the library is ticked without Replace
  - 08-specials.png, a special found and numbered as S02E00
  - 09-failed-rip-nothing-sent.png, a failed read where nothing was sent and no files were kept
  - 10-end-to-end-verified-and-added.png, the desktop deleting its copy after VMID 204 verified it, and VMID 204 encoding and adding episodes checked by checksum
  - 11-watcher-window-before-hide-fix.png, the disc watcher's window that showed on the desktop before it was hidden
  - still to capture: the rip progress window and a season in Jellyfin

# Wazuh dllhost.exe Alert Tuning Runbook

**Systems:** Wazuh manager (Proxmox VMID 202) and the Windows 11 desktop agent (agent 004)
**Rule added:** 100608, child of stock rule 61638
**Completed:** October 8, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Software version numbers are left out on purpose.

## Purpose

This runbook documents how a flood of level 12 push notifications from stock Wazuh rule 61638 (Sysmon - Suspicious Process - dllhost.exe) was traced to known-good right-click menu handlers on the Windows desktop, and how a narrow child rule was added so those specific launches are logged without paging. It is written so another technician could repeat the investigation on a different endpoint and reach a verified answer before changing any rule.

The same method applies whenever a new dllhost.exe push shows up later: identify the parent, identify the GUID, and only then decide.

## Final State

Rule 100608 is live in the manager's local rules file. It is a child of rule 61638 and fires at level 3 when both of these are true:

- The image is dllhost.exe in the Windows System32 folder
- The command line carries one of eight identified /Processid GUIDs

Rule 61638 is unchanged and still alerts at level 12 for every other dllhost.exe launch. The Pushover integration fires at level 10 and above, so rule 100608 events are stored and searchable but do not push.

## Environment

Manager: Wazuh manager on Proxmox VMID 202, address 10.10.50.202, reached over SSH from the desktop

Agent: Windows 11 desktop, agent 004, with Sysmon feeding the Wazuh agent

Rules file changed: /var/ossec/etc/rules/local_rules.xml

Alert log read: /var/ossec/logs/alerts/alerts.json

Alert channel: Pushover, level 10 and above

Each step below names the machine it runs on. Status lines record only what was actually observed. Where a command block is a condensed form of what was run, the step says so, and the block as run is visible in the screenshots.

## Phase 1: Read the Alert

### 1.1 Open one alert in the Wazuh dashboard

Machine: any browser with access to the Wazuh dashboard.

Open the alert for rule 61638 from the desktop agent and expand the document. The fields that matter:

- data.win.eventdata.image
- data.win.eventdata.commandLine
- data.win.eventdata.parentImage
- data.win.eventdata.parentProcessId
- data.win.eventdata.parentProcessGuid
- data.win.system.message, which carries the raw event text

Observed:

- image was the dllhost.exe in the Windows System32 folder, description COM Surrogate, company Microsoft Corporation, integrity level Medium
- commandLine ended in /Processid:{4A616E61-3BFE-4F5C-937F-B8602BF16679}
- there was no parentImage field at all
- parentProcessGuid was {00000000-0000-0000-0000-000000000000}
- the raw event text read ParentImage: -, ParentCommandLine: -, ParentUser: -
- parentProcessId was 1788

Status: Observed. Evidence: screenshots/03-wazuh-alert-event-fields.png, 04-wazuh-alert-parent-missing.png, 05-wazuh-alert-rule-fields.png.

### 1.2 Read the two stock rules

The stock rules are in the Wazuh ruleset file for Sysmon. Rule 61638 matches on the image name alone:

```xml
<rule id="61638" level="12">
  <if_group>sysmon_event1</if_group>
  <field name="win.eventdata.image">dllhost.exe</field>
  <description>Sysmon - Suspicious Process - dllhost.exe</description>
</rule>
```

Rule 61639 is the exemption, and it matches on the parent image name:

```xml
<rule id="61639" level="0">
  <if_sid>61638</if_sid>
  <field name="win.eventdata.parentImage">svchost.exe|services.exe</field>
  <description>Sysmon - Legitimate Parent Image - dllhost.exe</description>
</rule>
```

Finding: with no parentImage in the event, rule 61639 has nothing to match, so every dllhost.exe launch stays at level 12.

Status: Confirmed by reading the published ruleset and comparing it to the alert in 1.1.

## Phase 2: Identify the Parent Process

### 2.1 Name the services inside the parent process ID

Machine: desktop, PowerShell. No administrator window needed.

The process ID comes from the alert and changes on every boot. Replace 1788 with the value from the alert being investigated.

```powershell
tasklist /svc /fi "PID eq 1788"
```

Expected output includes: an svchost.exe line that lists DcomLaunch among its services.

Observed:

```
Image Name                     PID Services
========================= ======== ============================================
svchost.exe                   1788 BrokerInfrastructure, DcomLaunch, PlugPlay,
                                   Power, SystemEventsBroker
```

Status: Observed. The parent is the DcomLaunch service host, which is the normal launcher for COM Surrogates. Evidence: screenshots/06-parent-pid-and-registry-check.png.

If this step returns anything other than the DcomLaunch service host, stop. The launch is not the normal pattern and should be investigated instead of tuned.

## Phase 3: Identify the Component

### 3.1 Check the classic COM registration keys

Machine: desktop, PowerShell.

```powershell
$Guid = '{4A616E61-3BFE-4F5C-937F-B8602BF16679}'
$Keys = "HKLM:\SOFTWARE\Classes\AppID\$Guid","HKLM:\SOFTWARE\Classes\CLSID\$Guid","HKLM:\SOFTWARE\Classes\WOW6432Node\CLSID\$Guid","HKCU:\SOFTWARE\Classes\AppID\$Guid","HKCU:\SOFTWARE\Classes\CLSID\$Guid"
foreach ($k in $Keys) { if (Test-Path $k) { "FOUND: $k" } else { "not present: $k" } }
```

Observed: not present for all five keys. This block is condensed. The block as run also printed the contents of any key it found.

Status: Observed. A GUID that is missing here is not automatically suspicious. Packaged apps register elsewhere, which is the next step. Evidence: screenshots/06-parent-pid-and-registry-check.png.

### 3.2 Search the installed app packages and the packaged COM registry area

Machine: desktop, PowerShell.

```powershell
$G = '4A616E61-3BFE-4F5C-937F-B8602BF16679'
Get-AppxPackage | ForEach-Object {
  $m = Join-Path $_.InstallLocation 'AppxManifest.xml'
  if ((Test-Path $m) -and (Select-String -Path $m -Pattern $G -Quiet)) {
    $_ | Format-List Name, Publisher, PackageFullName, InstallLocation, SignatureKind
    Select-String -Path $m -Pattern $G -Context 3,3
  }
}
reg query "HKLM\SOFTWARE\Classes\PackagedCom" /s /f $G /k
reg query "HKCU\SOFTWARE\Classes\PackagedCom" /s /f $G /k
```

Expected output includes: one package with its publisher and signature kind, the manifest lines that mention the GUID, and matching keys under the packaged COM area.

Observed:

- Package Microsoft.MicrosoftOfficeHub, publisher Microsoft Corporation, signature kind Store
- The manifest registers the GUID under a windows.fileExplorerContextMenus extension with the verb AskM365Copilot for 25 file types
- The manifest declares a SurrogateServer with the display name Microsoft 365 Copilot Context Menu and the class path FileExplorerCommandHandler.dll
- Two matching keys under HKLM PackagedCom, one in ClassIndex and one under the package
- Zero matches under HKCU

Status: Observed. Evidence: screenshots/07-package-manifest-search.png, 08-package-manifest-surrogate-server.png, 09-rule-install-and-guid-owners.png.

## Phase 4: Get the Complete List

This phase was done after the first rule was already installed, which was the wrong order. Do it here, before writing any rule.

### 4.1 Count the day's alerts by command line

Machine: VM 202 (Wazuh manager).

```bash
sudo grep -F '"id":"61638"' /var/ossec/logs/alerts/alerts.json | grep -oiE '"commandLine":"[^,]*' | sort | uniq -c | sort -rn
```

Observed: eight different /Processid GUIDs with counts of 11, 11, 9, 4, 4, 4, 1, and 1.

Status: Observed, as part of the install script's closing report. Evidence: screenshots/09-rule-install-and-guid-owners.png and 10-rule-update-and-verification.png.

### 4.2 Identify the owner of every remaining GUID

Machine: desktop, PowerShell. This reads every installed package manifest once and checks each GUID against it.

```powershell
$Guids = 'E6950302-61F0-4FEB-97DB-855E30D4A991','CA6CC9F1-867A-481E-951E-A28C5E4F01EA','BFE0E2A4-C70C-4AD7-AC3D-10D1ECEBB5B4','8AB635F8-9A67-4698-AB99-784AD929F3B4','2430F218-B743-4FD6-97BF-5C76541B4AE9','FDADFEE3-02D1-4E7C-A511-380F4C98D73B','9F156763-7844-4DC4-B2B1-901F640F5155'
$Pkgs = Get-AppxPackage | ForEach-Object { $m = Join-Path $_.InstallLocation 'AppxManifest.xml'; if (Test-Path $m) { [pscustomobject]@{ P = $_; Text = (Get-Content $m -Raw) } } }
foreach ($g in $Guids) {
  "===== $g ====="
  foreach ($x in $Pkgs) { if ($x.Text -match $g) { "PACKAGE: {0} | {1} | {2}" -f $x.P.Name, $x.P.SignatureKind, $x.P.Publisher; ($x.Text -split "`n") | Select-String $g | Select-Object -First 2 | ForEach-Object { "   " + $_.Line.Trim() } } }
}
```

Observed, from a longer block that also checked the classic registry keys for each GUID and found nothing there:

| GUID | Package | Signature kind | Menu verb or component |
|---|---|---|---|
| E6950302-61F0-4FEB-97DB-855E30D4A991 | NotepadPlusPlus | Developer | EditWithNotepadPlusPlus, NppShell.dll |
| CA6CC9F1-867A-481E-951E-A28C5E4F01EA | Microsoft.WindowsNotepad | Store | OpenInNotepad |
| BFE0E2A4-C70C-4AD7-AC3D-10D1ECEBB5B4 | Microsoft.Windows.Photos | Store | Photos.ShellExtension.dll |
| 8AB635F8-9A67-4698-AB99-784AD929F3B4 | Clipchamp.Clipchamp | Store | EditWith |
| 2430F218-B743-4FD6-97BF-5C76541B4AE9 | Microsoft.Paint | Store | EditInPaint |
| FDADFEE3-02D1-4E7C-A511-380F4C98D73B | AdvancedMicroDevicesInc-RSXCM | Developer | Catalyst Context Menu extension |
| 9F156763-7844-4DC4-B2B1-901F640F5155 | Microsoft.WindowsTerminal | Store | OpenTerminalHere |

Status: Observed. Every GUID traced to exactly one installed package. Evidence: screenshots/09-rule-install-and-guid-owners.png.

A GUID that matches no package and no classic registry key is not known good. Do not add it to the rule.

## Phase 5: Install the Rule

Two scripts were used, in this order. The second replaces the block the first one wrote, so it needs the first to have run. Both scripts back up the rules file to /root, test the configuration with wazuh-analysisd, restart the manager, and restore the backup if the test or the restart fails.

### 5.1 Copy the first script to the manager

Machine: desktop, PowerShell. Use the full path to the file. A relative path failed here, see Issues.

```powershell
scp "D:\Users\*****\Downloads\add-wazuh-rule-100608.sh" ********@10.10.50.202:/home/********/
```

Expected output includes: the file name with 100%.

Status: Observed.

### 5.2 Verify and run the first script

Machine: VM 202 (Wazuh manager). On the day, this step was started by a combined copy-and-run command from the desktop. The block below is the same verify and run step on its own.

```bash
cd /home/******** && echo "8796ceda6ddef6bf9cccf89a371485600900ed9ddb24c5e1286b25f9b92ad287  add-wazuh-rule-100608.sh" | sha256sum -c && sudo bash add-wazuh-rule-100608.sh
```

Expected output includes: the file name followed by OK, then Backup written, Rule 100608 appended, Configuration test passed, wazuh-manager restarted and active, and Done.

Observed:

```
add-wazuh-rule-100608.sh: OK
Backup written: /root/local_rules.xml.bak-20261008-201614
Rule 100608 appended to /var/ossec/etc/rules/local_rules.xml
Configuration test passed
wazuh-manager restarted and active
Done. Rule 100608 is live.
```

Status: Observed. The manager restart took about 40 seconds. Evidence: screenshots/09-rule-install-and-guid-owners.png.

### 5.3 Confirm the first rule is matching

Machine: VM 202 (Wazuh manager). Right-click a file on the desktop first.

```bash
sudo grep -c '"id":"100608"' /var/ossec/logs/alerts/alerts.json
```

Expected output includes: 1 or more.

Observed: 2.

Status: Observed. This is the real test of the rule. The Wazuh log test tool does not take Windows event channel events directly, so the rule was proven with a live event instead.

### 5.4 Copy the second script to the manager

Machine: desktop, PowerShell.

```powershell
scp "D:\Users\*****\Downloads\update-wazuh-rule-100608.sh" ********@10.10.50.202:/home/********/
```

Status: Observed, 100%.

### 5.5 Verify and run the second script

Machine: VM 202 (Wazuh manager).

```bash
cd /home/******** && echo "3413403c01de96824ead304c348c4230fa527f0aec70f7d95f3d262d9c5d378d  update-wazuh-rule-100608.sh" | sha256sum -c && sudo bash update-wazuh-rule-100608.sh
```

Observed:

```
update-wazuh-rule-100608.sh: OK
Backup written: /root/local_rules.xml.bak-20261008-202630
Rule 100608 replaced with the eight-GUID version
Configuration test passed
wazuh-manager restarted and active
Done. Rule 100608 now covers eight known-good GUIDs.
```

Status: Observed. Evidence: screenshots/10-rule-update-and-verification.png.

The rule as installed:

```xml
<group name="windows,sysmon,sysmon_process-anomalies,">
  <rule id="100608" level="3">
    <if_sid>61638</if_sid>
    <field name="win.eventdata.image" type="pcre2">(?i)^C:\\+Windows\\+System32\\+dllhost\.exe$</field>
    <field name="win.eventdata.commandLine" type="pcre2">(?i)/Processid:\{(4A616E61-3BFE-4F5C-937F-B8602BF16679|E6950302-61F0-4FEB-97DB-855E30D4A991|CA6CC9F1-867A-481E-951E-A28C5E4F01EA|BFE0E2A4-C70C-4AD7-AC3D-10D1ECEBB5B4|8AB635F8-9A67-4698-AB99-784AD929F3B4|2430F218-B743-4FD6-97BF-5C76541B4AE9|FDADFEE3-02D1-4E7C-A511-380F4C98D73B|9F156763-7844-4DC4-B2B1-901F640F5155)\}</field>
    <description>Desktop: COM Surrogate for a known packaged right-click menu handler (known good, logged only)</description>
  </rule>
</group>
```

The image pattern allows one or more backslashes between path parts because the agent delivers Windows paths with doubled backslashes.

## Phase 6: Verify

### 6.1 Live test

Machine: desktop. Right-click a text file, an image file, and a folder.

Expected: no dllhost.exe push on the phone.

Status: Observed. No pushes arrived.

### 6.2 List what the desktop agent fired

Machine: VM 202 (Wazuh manager).

```bash
sudo tail -n 400 /var/ossec/logs/alerts/alerts.json | grep -F '"id":"004"' | grep -oE '"rule":\{"level":[0-9]+,"description":"[^"]*","id":"[0-9]+"' | sort | uniq -c | sort -rn
```

Expected output includes: rule 100608 at level 3.

Observed:

- 20 alerts for rule 100608 with the eight-GUID description, level 3
- 2 alerts for rule 100608 with the first description, level 3
- 38 alerts for rule 61638, level 12

Status: Partly proven. The 100608 counts show the rule is matching. The 38 lines for 61638 are in the same 400 line window, which reaches back before the update, and this output carries no timestamps, so it does not prove on its own that none of them came after the update. Evidence: screenshots/10-rule-update-and-verification.png.

## Rollback

Not exercised. Both scripts restore their own backup automatically on a failed test or restart, and neither failure occurred. The backups are on the manager:

- /root/local_rules.xml.bak-20261008-201614, the rules file before rule 100608 existed
- /root/local_rules.xml.bak-20261008-202630, the rules file with the single-GUID rule

Restoring either one by hand means copying it back over the rules file, running the configuration test, and restarting the manager.

## Issues Encountered

### Copy failed with No such file or directory

Symptom: scp with a path relative to the current folder returned stat local: No such file or directory, twice.

Cause: PowerShell was in the user profile folder and the Downloads folder is on a different drive.

Fix: used the full path to the file, as shown in 5.1.

### First rule stopped one alert out of eight

Symptom: six or seven pushes still arrived on every right-click after rule 100608 went live.

Cause: the rule was written from one alert and listed one GUID. A right-click starts a COM Surrogate for each app that adds a menu entry.

Fix: Phase 4, then the second script.

### Install script reported the rule already exists

Symptom: ERROR: rule 100608 already exists, nothing changed.

Cause: the script was started a second time after a combined copy-and-run command had already installed the rule.

Fix: none needed. The script checks for the rule ID first and exits without changing anything. A count of the rule ID in the rules file returned 1.

### GUID missing from the classic COM registry keys

Symptom: all five classic keys returned not present.

Cause: packaged apps register COM classes inside the package.

Fix: step 3.2.

### Check script ended in a traceback

Symptom: a read-only summary script ended with KeyError: 'description'.

Cause: it assumed every alert carries a rule description field.

Fix: replaced with the count in 5.3 and the listing in 6.2. Nothing on the system was changed by the crash.

## Open Items

Why Sysmon logs the DcomLaunch parent without a name on this endpoint is not determined. The stock exemption would work if the parent name were present.

A new app that adds a right-click menu handler brings a new GUID and will push until it is identified with Phases 2 to 4 and added to the rule. Adding a ninth GUID has not been done yet, so there is no tested procedure for it in this runbook.

The rule trusts the System32 path plus a listed GUID. A process that reused one of those exact command lines would be logged at level 3 instead of pushed. Accepted for now.

Level 10 pushes for scheduled tasks created under a SoftLanding folder appeared in the 6.2 output. Not investigated.

This work needs to be logged as a GLPI Change, with the no-push right-click test as its verification step.

## References

- Wazuh ruleset, Sysmon rules file: https://github.com/wazuh/wazuh (ruleset/rules/0595-win-sysmon_rules.xml)
- Wazuh documentation, rules syntax: https://documentation.wazuh.com/current/user-manual/ruleset/ruleset-xml-syntax/rules.html
- Microsoft Learn, integrating a packaged desktop app with File Explorer: https://learn.microsoft.com/en-us/windows/apps/desktop/modernize/integrate-packaged-app-with-file-explorer
- Wazuh mailing list, noise from rules 61638 and 61618: https://groups.google.com/g/wazuh/c/v4u559t144U

Drafted with AI assistance from my own troubleshooting work and notes. The procedures, technical decisions, and verification steps reflect the actual work. See the AI disclosure in the README for details on how AI was used during this project.

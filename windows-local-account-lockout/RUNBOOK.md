# Windows Local-Account Lockout Investigation and Alerting Runbook

**Revision:** 2.0  
**Updated:** September 23, 2026  
**Scope:** Standalone Windows 10/11 workstations using a local account  
**Case systems:** `STEELBYTE` (desktop) and `LAPTOP` (laptop)  
**Target account:** `Master`

> Public-release note: this version intentionally excludes passwords, BitLocker recovery keys, complete SIDs, GUIDs, tokens, WebView profile identifiers, and detailed sign-in-bypass instructions.

## 1. Purpose

This runbook documents how to:

1. investigate unexpected local-account authentication failures and lockouts;
2. distinguish a Windows Security event from assumptions about the application that caused it;
3. deploy an event-driven desktop popup for relevant failures;
4. preserve a strict lockout policy without intentionally generating bad-password attempts;
5. verify account state before shutdown or sign-out; and
6. collect evidence suitable for a support case, classroom submission, or GitHub portfolio.

The procedure was developed after a single local administrator account appeared locked on the first visible sign-in attempt. Security logs showed that background applications had already submitted incorrect credentials before that sign-in.

## 2. Executive Summary

### What was proved

- Windows recorded Security Event ID `4625` against local account `Master`.
- The relevant failures used status `0xC000006D` and substatus `0xC000006A` (bad username/authentication data and bad password).
- The observed events used Logon Type `2`, Logon Process `Advapi`, and Authentication Package `Negotiate`.
- The calling executables were Microsoft Edge or Microsoft Edge WebView2 processes.
- On `STEELBYTE`, four failures within the configured 48-hour observation window produced Event ID `4740` and a lockout.
- On `LAPTOP`, the September 22 event's live process chain was `msedgewebview2.exe` → `WINWORD.EXE` → `explorer.exe`.
- The corresponding WebView2 command line identified Word as its host and used an Office Web Extension Framework data directory.
- The popup monitor detected real failures without weakening either computer's security policy.

### What was strongly supported but not proved

- Grammarly was a leading suspect because it operates inside Word, and opening Grammarly on the desktop produced two closely spaced failures and alerts.
- A Word-hosted WebView2 process is consistent with Grammarly or another Office-integrated web component.

### What was not proved

- The exact component or credential store that supplied the stale password was not identified.
- `msedgewebview2.exe` alone does not identify its owning application.
- The laptop A/B test did not reproduce the fault with Grammarly either off or on; the behavior was intermittent.
- The later desktop `runas` test was reported successful, but its exact final numerical bad-password count was not preserved in the chat record. Always run the verification command instead of assuming the count is zero.

## 3. Safety Rules

1. Do not intentionally mistype the password on a system with a strict lockout policy.
2. Do not reduce the threshold or shorten the lockout period merely to make testing easier.
3. Do not sign out, restart, or shut down until the bad-password count and lockout state have been checked.
4. Use a harmless Application-log event or the script's `-Test` switch to test the monitor.
5. Preserve the original scheduled task before changing it.
6. Treat command lines, exported events, and screenshots as potentially sensitive.
7. Never publish passwords, recovery keys, full SIDs, account tokens, or detailed authentication-bypass procedures.

## 4. Environment Summary

| Item | `STEELBYTE` desktop | `LAPTOP` laptop |
|---|---:|---:|
| Account type | Local | Local |
| Target account | `Master` | `Master` |
| Lockout threshold | 4 attempts | Never |
| Lockout duration | 2,880 minutes | 30 minutes (inactive while threshold is Never) |
| Observation window | 2,880 minutes | 30 minutes (inactive while threshold is Never) |
| Logon auditing | Success and Failure | Success and Failure |
| Popup monitor | Installed | Installed |
| Task instance policy | Parallel | Parallel |

The desktop's four-attempt/48-hour policy was intentionally retained. The laptop's threshold was also left unchanged.

## 5. Key Windows Events and Fields

| Event/field | Meaning in this investigation |
|---|---|
| `4625` | An account failed to log on |
| `4740` | An account was locked out |
| `4688` | A process was created; available only after Process Creation auditing was enabled |
| `0xC000006D` | Bad username or authentication information |
| `0xC000006A` | Incorrect password |
| Logon Type `2` | Interactive logon request |
| `ProcessName` | Immediate executable that requested authentication—not necessarily the ultimate application or extension |
| `RecordId` | Unique event record used to correlate the popup to the exact Security event |

## 6. Initial Triage

Open **PowerShell as Administrator**.

### 6.1 Confirm identity and elevation

```powershell
$Identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$Principal = New-Object Security.Principal.WindowsPrincipal($Identity)

[pscustomobject]@{
    ComputerName    = $env:COMPUTERNAME
    SignedInAccount = $Identity.Name
    RunningElevated = $Principal.IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
}
```

Do not continue with administrative changes unless `RunningElevated` is `True`.

### 6.2 Record the lockout policy

```powershell
net accounts |
    Select-String 'Lockout threshold|Lockout duration|Lockout observation window'
```

Do not change these settings during diagnosis.

### 6.3 Verify logon auditing

```powershell
auditpol /get /subcategory:"Logon"
```

The tested computers returned `Success and Failure`.

### 6.4 Check the current account state

```powershell
$TargetAccount = 'Master'
$Computer      = $env:COMPUTERNAME

$Account = Get-CimInstance -ClassName Win32_UserAccount -Filter (
    "Domain='$Computer' AND Name='$TargetAccount'"
)

$Profile = Get-CimInstance -ClassName Win32_NetworkLoginProfile |
    Where-Object { $_.Name -ieq "$Computer\$TargetAccount" }

[pscustomobject]@{
    Account          = "$Computer\$TargetAccount"
    BadPasswordCount = $Profile.BadPasswordCount
    AccountLocked    = $Account.Lockout
    LastLogon        = $Profile.LastLogon
}
```

Important corrections:

- `Unlock-LocalUser` is not a standard Windows PowerShell cmdlet.
- `Get-LocalUser` does not provide a dependable `LockedOut` property in this case.
- `net user` output is localized. Parsing the English label `Bad password count` can fail on a non-English or differently formatted system.

## 7. Query Relevant Security Events

The following query selects only failures for `Master` with the incorrect-password substatus.

```powershell
$TargetAccount = 'Master'
$StartTime     = (Get-Date).AddDays(-7)

$Results = foreach ($Event in Get-WinEvent -FilterHashtable @{
    LogName   = 'Security'
    Id        = 4625
    StartTime = $StartTime
}) {
    [xml]$EventXml = $Event.ToXml()
    $Data = @{}

    foreach ($Item in $EventXml.Event.EventData.Data) {
        $Data[[string]$Item.Name] = [string]$Item.'#text'
    }

    if (
        $Data.TargetUserName -ieq $TargetAccount -and
        $Data.SubStatus -ieq '0xC000006A'
    ) {
        $PidDecimal = $null
        if ($Data.ProcessId -match '^0x[0-9a-f]+$') {
            $PidDecimal = [Convert]::ToInt32($Data.ProcessId, 16)
        }

        [pscustomobject]@{
            TimeCreated   = $Event.TimeCreated
            RecordId      = $Event.RecordId
            ProcessName   = $Data.ProcessName
            ProcessIdHex  = $Data.ProcessId
            ProcessId     = $PidDecimal
            Status        = $Data.Status
            SubStatus     = $Data.SubStatus
            LogonType     = $Data.LogonType
            LogonProcess  = $Data.LogonProcessName
            Authentication = $Data.AuthenticationPackageName
        }
    }
}

$Results | Sort-Object TimeCreated | Format-Table -AutoSize
```

Query lockout events separately:

```powershell
Get-WinEvent -FilterHashtable @{
    LogName   = 'Security'
    Id        = 4740
    StartTime = $StartTime
} | Select-Object TimeCreated, RecordId, Message | Format-List
```

If `Get-WinEvent` says no matching events were found, that means the requested interval contains no matching event. It is not a syntax failure.

## 8. Verified Timeline

### 8.1 Desktop threshold-producing sequence

The original desktop review found four qualifying failures within the 48-hour observation window:

| Time | Immediate caller | Result |
|---|---|---|
| Sep. 15, 2026, 7:32:09 PM | `msedge.exe` | 4625 bad-password event |
| Sep. 15, 2026, 8:34:02 PM | `msedgewebview2.exe` | 4625 bad-password event |
| Sep. 16, 2026, 9:16:53 PM | `msedgewebview2.exe` | 4625 bad-password event |
| Sep. 17, 2026, 11:23:28 AM | `msedgewebview2.exe` | 4625 followed by 4740 |

That sequence explains why the account appeared locked on the next visible sign-in attempt: background failures had already reached the threshold.

### 8.2 Desktop follow-up events on September 18

| Time | Caller | PID | Record ID | Popup observed |
|---|---|---:|---:|---|
| 4:41:29 PM | `msedge.exe` | 7196 | 483433 | Investigation event |
| 6:21:36 PM | `msedgewebview2.exe` | 12734 | 484316 | No |
| 6:27:10 PM | `msedgewebview2.exe` | 7540 | 484541 | Yes |
| 6:27:37 PM | `msedgewebview2.exe` | 4908 | 484585 | Yes |

The missing popup at 6:21 PM was explained by the task's original `IgnoreNew` setting: an earlier dialog was still open, so Task Scheduler discarded the new instance.

### 8.3 Laptop historical events

| Time | Record ID | WebView2 version | PID hex/decimal |
|---|---:|---|---:|
| Sep. 16, 2026, 12:41:45 PM | 1464581 | [version] | `0x2d14` / 11540 |
| Sep. 16, 2026, 12:54:02 PM | 1465433 | [version] | `0x1f24` / 7972 |
| Sep. 18, 2026, 10:08:11 AM | 1480376 | [version] | `0x67b0` / 26544 |
| Sep. 22, 2026, 2:41:06 PM | 1489056 | [version] | `0x8648` / 34376 |

All four were Event 4625 with `0xC000006D`, `0xC000006A`, Logon Type 2, Advapi, and Negotiate.

### 8.4 Laptop process chain for record 1489056

The process was still running, allowing live correlation:

| Level | Process | PID | Parent | Evidence |
|---:|---|---:|---:|---|
| 0 | `msedgewebview2.exe` | 34376 | 24636 | Command line identified `WINWORD.EXE` as the WebView host |
| 1 | `WINWORD.EXE` | 24636 | 15772 | Opened the CVNP lab-guide document |
| 2 | `explorer.exe` | 15772 | 16356 | User shell |

The WebView command line also used an Office `Wef\webview2` data directory. This proved that the immediate WebView2 process belonged to Word/Office. It did not, by itself, prove which Word-integrated component submitted the password.

## 9. Root-Cause Assessment

### 9.1 Why Grammarly remained a leading suspect

- Grammarly for Windows integrates with Microsoft Word.
- On the desktop, opening Grammarly produced two alerts 27 seconds apart.
- At least one captured WebView2 process had `Grammarly.Desktop.exe` in its parent chain.
- The laptop failure came from a Word-hosted WebView2 process, consistent with an Office-integrated web component.

### 9.2 Why attribution must remain qualified

- WebView2 is a shared runtime used by many Windows and Office components.
- Another captured WebView2 process had `SearchHost.exe` as its parent.
- A historical event records the process that requested authentication but not always the extension or feature within that process.
- The controlled laptop comparison did not reproduce the fault.

Recommended wording:

> The evidence identifies Microsoft Edge/WebView2 as the immediate caller and, for one laptop event, Microsoft Word as the WebView host. Grammarly is a leading suspect because of direct timing and integration evidence, but the specific stale-credential source has not been conclusively identified.

## 10. Controlled Grammarly Comparison

### 10.1 Control: Grammarly off

- Start time: Sep. 22, 2026, 2:49:57 PM
- Starting Security record: 1489139
- Word running: False
- Grammarly running: False
- Action: open the same Word document and observe
- Result: no qualifying Event 4625

### 10.2 Treatment: Grammarly on

- Start time: Sep. 22, 2026, 2:57:23 PM
- Starting Security record: 1489467
- Word running: False
- Grammarly running: True
- Action: open the same document and observe
- Result: fault could not be reproduced

### 10.3 Interpretation

This A/B test was inconclusive. An intermittent failure can be absent from both a control and a treatment run. The test neither proved nor cleared Grammarly.

## 11. Popup Monitor Design

### 11.1 Installed components

| Component | Path/name |
|---|---|
| Notification script | `C:\ProgramData\MasterLogonAlert\Notify-MasterLogon.ps1` |
| Optional unlock helper | `C:\ProgramData\MasterLogonAlert\Unlock-Master.ps1` |
| Structured alert log | `C:\ProgramData\MasterLogonAlert\Alerts.log` |
| Scheduled task | `Master Account Lockout Warning` |
| Pre-change task backup | `C:\ProgramData\MasterLogonAlert\Task-Before-Parallel.xml` |

### 11.2 Trigger logic

The task watches:

- Event 4625 where `TargetUserName` is `Master` and `SubStatus` is `0xC000006A`;
- Event 4740 where the target account is `Master`.

The event trigger passes the exact `EventRecordId` into the script. The script reads that record, validates the target account, writes a structured log entry, and displays a modal warning in the interactive user's session.

### 11.3 Required task settings

| Setting | Required value | Reason |
|---|---|---|
| Logon type | `InteractiveToken` | Popup must appear in the signed-in desktop session |
| Run level | `HighestAvailable` | Read Security log and execute reliably |
| Multiple instances | `Parallel` | Every qualifying event receives its own dialog |
| Execution time limit | `PT5M` | Prevent abandoned dialog processes from running indefinitely |
| Enabled | True | Monitor remains active |

`IgnoreNew` is unsuitable because it suppresses later events while an earlier dialog remains open. The user explicitly preferred stacked dialogs so that no qualifying event would be hidden.

## 12. Monitor Validation

### 12.1 Syntax check

```powershell
$ScriptPath = 'C:\ProgramData\MasterLogonAlert\Notify-MasterLogon.ps1'
$Tokens = $null
$Errors = $null

$null = [System.Management.Automation.Language.Parser]::ParseFile(
    $ScriptPath,
    [ref]$Tokens,
    [ref]$Errors
)

[pscustomobject]@{
    ScriptExists       = Test-Path $ScriptPath
    ScriptParserErrors = $Errors.Count
}
```

Expected parser-error count: `0`.

### 12.2 Safe manual popup test

If local execution policy blocks direct invocation, use a one-process bypass without changing machine policy:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File `
    'C:\ProgramData\MasterLogonAlert\Notify-MasterLogon.ps1' -Test
```

This validates display behavior. It does not generate an authentication failure or affect the lockout counter.

### 12.3 Safe end-to-end task test

Use a temporary trigger against a harmless Application-log Event ID 100, verify the popup, and remove the temporary task. Do not use an intentional wrong password.

### 12.4 Final configuration audit

```powershell
$TaskName   = 'Master Account Lockout Warning'
$ScriptPath = 'C:\ProgramData\MasterLogonAlert\Notify-MasterLogon.ps1'

$Tokens = $null
$Errors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile(
    $ScriptPath, [ref]$Tokens, [ref]$Errors
)

[xml]$TaskXml = Export-ScheduledTask -TaskName $TaskName
$Task = Get-ScheduledTask -TaskName $TaskName

$Account = Get-CimInstance Win32_UserAccount -Filter (
    "Domain='$env:COMPUTERNAME' AND Name='Master'"
)
$Profile = Get-CimInstance Win32_NetworkLoginProfile |
    Where-Object { $_.Name -ieq "$env:COMPUTERNAME\Master" }

[pscustomobject]@{
    ScriptExists           = Test-Path $ScriptPath
    ScriptParserErrors     = $Errors.Count
    TaskState              = $Task.State
    WatchesEvent4625       = $TaskXml.OuterXml -match '4625'
    WatchesEvent4740       = $TaskXml.OuterXml -match '4740'
    FiltersForMaster       = $TaskXml.OuterXml -match 'Master'
    PassesEventRecordId    = $TaskXml.OuterXml -match 'EventRecordId'
    ParallelPopups         = $TaskXml.Task.Settings.MultipleInstancesPolicy -eq 'Parallel'
    RunsInteractively      = $TaskXml.Task.Principals.Principal.LogonType -eq 'InteractiveToken'
    RunsHighestAvailable   = $TaskXml.Task.Principals.Principal.RunLevel -eq 'HighestAvailable'
    AccountCurrentlyLocked = $Account.Lockout
    BadPasswordCount       = $Profile.BadPasswordCount
}
```

## 13. Changing `IgnoreNew` to `Parallel`

Back up the task and change only the instance policy:

```powershell
$TaskName  = 'Master Account Lockout Warning'
$BackupXml = 'C:\ProgramData\MasterLogonAlert\Task-Before-Parallel.xml'

$OriginalXml = Export-ScheduledTask -TaskName $TaskName
$OriginalXml | Set-Content -Path $BackupXml -Encoding Unicode

[xml]$UpdatedXml = $OriginalXml
$UpdatedXml.Task.Settings.MultipleInstancesPolicy = 'Parallel'

$null = Register-ScheduledTask `
    -TaskName $TaskName `
    -Xml $UpdatedXml.OuterXml `
    -Force

[xml]$Verification = Export-ScheduledTask -TaskName $TaskName

[pscustomobject]@{
    TaskName                = $TaskName
    Enabled                 = (Get-ScheduledTask -TaskName $TaskName).State -ne 'Disabled'
    MultipleInstancesPolicy = $Verification.Task.Settings.MultipleInstancesPolicy
    ExecutionTimeLimit      = $Verification.Task.Settings.ExecutionTimeLimit
    BackupCreated           = Test-Path $BackupXml
}
```

Rollback:

```powershell
Register-ScheduledTask `
    -TaskName 'Master Account Lockout Warning' `
    -Xml (Get-Content 'C:\ProgramData\MasterLogonAlert\Task-Before-Parallel.xml' -Raw) `
    -Force
```

## 14. Account Recovery and Counter Handling

### 14.1 BitLocker is not a Windows-account unlock method

A BitLocker recovery key decrypts the operating-system volume. It does not authenticate or unlock the local Windows account.

### 14.2 Clearing a real lockout

The tested helper used the `Win32_UserAccount` CIM object to write `Lockout = $false` without changing the lockout policy:

```powershell
$TargetAccount = 'Master'

$Account = Get-CimInstance -ClassName Win32_UserAccount -Filter (
    "Domain='$env:COMPUTERNAME' AND Name='$TargetAccount'"
)

if ($null -eq $Account) {
    throw "Local account '$TargetAccount' was not found."
}

$BeforeLocked = [bool]$Account.Lockout

$null = Set-CimInstance `
    -InputObject $Account `
    -Property @{ Lockout = $false }

$After = Get-CimInstance -ClassName Win32_UserAccount -Filter (
    "Domain='$env:COMPUTERNAME' AND Name='$TargetAccount'"
)

[pscustomobject]@{
    Account      = $TargetAccount
    BeforeLocked = $BeforeLocked
    AfterLocked  = [bool]$After.Lockout
    Action       = if ($BeforeLocked -and -not $After.Lockout) {
        'Lockout cleared'
    } else {
        'No lockout-state change'
    }
}
```

### 14.3 Critical correction: lockout state is not the counter

On Sep. 22, the desktop had `BadPasswordCount = 1` and `Lockout = False`. Writing `Lockout = $false` returned successfully but left the count at `1`.

Therefore:

- `Set-CimInstance ... Lockout = $false` can clear an actual lockout state.
- It must not be described as a reliable way to reset a nonlocked bad-password count.
- A write being accepted does not prove the count changed.
- Always re-query both `Win32_UserAccount.Lockout` and `Win32_NetworkLoginProfile.BadPasswordCount`.

### 14.4 Controlled successful authentication test

The desktop used a local `runas` prompt to perform a successful authentication without signing out:

```powershell
runas /user:STEELBYTE\Master "cmd.exe /k whoami"
```

Enter the correct password only. Close the spawned window after `whoami` confirms the intended identity. Then immediately rerun the state query in section 6.4.

The exact final numerical result from the Sep. 22 desktop test was not preserved in the record, so this procedure must be treated as a test followed by measurement—not as a guaranteed counter-reset command.

### 14.5 Historical emergency recovery

The original incident required offline recovery because there was only one local account. The local password was temporarily reset to blank, Windows was entered, and a new password was set after login. System files were restored and checked afterward.

Detailed sign-in-bypass instructions are intentionally omitted from this public runbook. Such methods weaken the normal sign-in boundary and should be performed only on a system the operator owns or is explicitly authorized to administer.

## 15. Process Creation Auditing

Historical Security logs did not include Event 4688 because Process Creation auditing was disabled. It was later enabled on the laptop for future correlation.

### 15.1 Enable auditing and command-line capture

```powershell
auditpol /set /subcategory:"Process Creation" /success:enable /failure:disable

$AuditKey = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\System\Audit'
New-Item -Path $AuditKey -Force | Out-Null
New-ItemProperty `
    -Path $AuditKey `
    -Name ProcessCreationIncludeCmdLine_Enabled `
    -PropertyType DWord `
    -Value 1 `
    -Force | Out-Null
```

### 15.2 Verify

```powershell
auditpol /get /subcategory:"Process Creation"

$CommandLineSetting = Get-ItemProperty -Path $AuditKey

[pscustomobject]@{
    CommandLineRecording = (
        $CommandLineSetting.ProcessCreationIncludeCmdLine_Enabled -eq 1
    )
    LoginPolicyChanged   = $false
    LockoutPolicyChanged = $false
}
```

The laptop returned Process Creation `Success` and command-line recording `True`.

### 15.3 Harmless validation

Notepad was opened, and Event 4688 record `1489791` at 3:10:27 PM captured its path, process IDs, parent, and command line. The session token in that command line must be redacted before publication.

### 15.4 Privacy warning

Command lines may contain filenames, user paths, URLs, document names, session identifiers, or secrets. Restrict access to the Security log and sanitize exports.

## 16. Desktop Recurrence on September 22

At 7:22:57 PM the desktop monitor reported another Event 4625 from WebView2 version `[version]` with the same status pair.

The immediate state query returned:

| Field | Value |
|---|---:|
| Grammarly running | False |
| Word running | False |
| Bad-password count | 1 |
| Account locked | False |

This recurrence demonstrates why a live process snapshot is not always enough: the originating host may already have exited. It also means the investigation should not be narrowed to Word alone.

## 17. Pre-Shutdown Gate

Before sign-out, restart, or shutdown on a computer with an active threshold:

```powershell
$TargetAccount = 'Master'
$Computer      = $env:COMPUTERNAME

$Account = Get-CimInstance Win32_UserAccount -Filter (
    "Domain='$Computer' AND Name='$TargetAccount'"
)
$Profile = Get-CimInstance Win32_NetworkLoginProfile |
    Where-Object { $_.Name -ieq "$Computer\$TargetAccount" }

[pscustomobject]@{
    ComputerName     = $Computer
    BadPasswordCount = $Profile.BadPasswordCount
    AccountLocked    = $Account.Lockout
    SafeToRestart    = (
        -not $Account.Lockout -and
        $Profile.BadPasswordCount -eq 0
    )
}
```

Interpretation:

- `SafeToRestart = True`: account is not locked and observed count is zero.
- `SafeToRestart = False`: stop and investigate. Do not assume that a successful CIM write cleared the counter.

## 18. Evidence Collection Checklist

For each incident, preserve:

- timestamp and time zone;
- computer name;
- Event ID and Record ID;
- target user and domain;
- status and substatus;
- logon type, process, and authentication package;
- process path and PID in hexadecimal and decimal;
- parent process chain while processes still exist;
- sanitized command lines;
- application actions immediately before the event;
- process-running state;
- lockout policy and current account state;
- monitor task settings;
- screenshot of the popup and matching Event Viewer record;
- whether the event reproduced in a controlled comparison.

## 19. GitHub Publication Checklist

Before committing:

1. Replace personal profile paths with placeholders where practical.
2. Remove passwords, recovery keys, tokens, session strings, complete SIDs, and GUIDs.
3. Blur unrelated browser tabs, email addresses, notifications, and filenames in screenshots.
4. Keep Event Record IDs and PIDs only when they add technical value.
5. Label inferences as inferences.
6. State that the policy was not weakened.
7. State that no intentional wrong-password test was performed.
8. Keep the emergency-recovery description high level.
9. Put screenshots under `evidence/screenshots/` and exported sanitized events under `evidence/events/`.
10. Add a short statement that the systems are personally owned or were administered with authorization.

Suggested repository layout:

```text
windows-local-account-lockout/
├── README.md
├── RUNBOOK.md
├── notes/
│   └── Windows-Account-Lockout-Investigation-Handoff-2026-09-23.txt
├── scripts/
│   ├── Notify-MasterLogon.ps1
│   └── Test-AccountState.ps1
└── evidence/
    ├── screenshots/
    └── events/
```

## 20. Lessons Learned

1. A first visible sign-in failure may be the final failure in a sequence generated by background software.
2. Event 4625 identifies the immediate calling process, not always the ultimate application or plug-in.
3. WebView2 is infrastructure, not attribution.
4. Event-driven monitoring is safer than repeatedly attempting authentication.
5. `Parallel` is necessary when every failure must produce a visible dialog.
6. A successful administrative write is not proof that the bad-password count changed.
7. Account lockout state and bad-password count must be measured separately.
8. A failed reproduction does not disprove an intermittent fault.
9. Process Creation auditing must be enabled before the next incident if parent/command-line evidence is required.
10. Good incident documentation separates proved facts, supported hypotheses, and unresolved questions.

## 21. References

- Microsoft, Event 4625: <https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/event-4625>
- Microsoft, Event 4740: <https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/event-4740>
- Microsoft, browsers and WebView controls used by Office Add-ins: <https://learn.microsoft.com/en-us/office/dev/add-ins/concepts/browsers-used-by-office-web-add-ins>
- Microsoft, Edge WebView2 and Microsoft 365 Apps: <https://learn.microsoft.com/en-us/microsoft-365-apps/deploy/webview2-install>
- Grammarly, adding Grammarly to Microsoft Office on Windows: <https://support.grammarly.com/hc/en-us/articles/115000271392-How-to-add-Grammarly-to-Microsoft-Office-on-Windows>

## 22. Revision History

| Version | Date | Change |
|---|---|---|
| 1.0 | Sep. 19, 2026 | Original desktop incident, monitoring task, and Parallel-popup correction |
| 2.0 | Sep. 23, 2026 | Added laptop evidence, Word/WebView2 chain, A/B test, Process Creation auditing, desktop recurrence, and counter-reset correction |


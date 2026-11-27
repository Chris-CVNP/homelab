#!/usr/bin/env pwsh
# =============================================================================
# Script:  fix-ripdisc-task-v1-20261127.ps1
# Author:  SteelByte
# Date:    2026-11-27
# Machine: Desktop STEELBYTE, PowerShell 7, run as Administrator
# Purpose: Keep the SteelByte Rip Disc watcher (D:\Rips\Rip-Disc.ps1) running
#          at all times so every disc put in the Blu-ray drive gets picked up.
#          - Backs up the task to D:\Rips first
#          - Turns on the Task Scheduler history log
#          - Adds a trigger that tries to start the watcher every 5 minutes
#            (the task is IgnoreNew and the script holds a single-instance
#            mutex, so this does nothing while the watcher is running)
#          - Turns on StartWhenAvailable
#          - Verifies the task, then kills the watcher on purpose and confirms
#            the task brings it back by itself, with no duplicate copies
#          - Restores the backup and restarts the watcher if any check fails
# Usage:   pwsh -NoProfile -ExecutionPolicy Bypass -File "D:\Users\****\Downloads\fix-ripdisc-task-v1-20261127.ps1"
# =============================================================================

# ---- Variables --------------------------------------------------------------
$TaskName     = 'SteelByte Rip Disc'
$TaskPath     = '\'
$WatcherMatch = '*Rip-Disc.ps1*'
$SendMatch    = '*Send-Rip*'
$RepeatMin    = 5
$RestartWait  = 420          # seconds to wait for the task to restart the watcher
$Stamp        = Get-Date -Format 'yyyyMMdd-HHmmss'
$BackupXml    = "D:\Rips\SteelByte-Rip-Disc-task-backup-$Stamp.xml"
$LogFile      = 'D:\Rips\fix-ripdisc-task.log'
$HistoryLog   = 'Microsoft-Windows-TaskScheduler/Operational'

# ---- Functions --------------------------------------------------------------
function log([string]$Message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message" | Tee-Object -FilePath $LogFile -Append
}

function Get-Watchers {
    return @(Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" -ErrorAction SilentlyContinue |
             Where-Object { $_.CommandLine -like $WatcherMatch })
}

function Restore-Task([string]$Why) {
    log "FAIL: $Why"
    if (Test-Path $BackupXml) {
        log "RESTORE: putting the task back from $BackupXml"
        try {
            Register-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Xml (Get-Content -LiteralPath $BackupXml -Raw) -Force -ErrorAction Stop | Out-Null
            log "RESTORE: task restored"
        } catch {
            log "RESTORE FAILED: $($_.Exception.Message)"
        }
    }
    if ((Get-Watchers).Count -eq 0) {
        Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 10
        if ((Get-Watchers).Count -ge 1) { log "RESTORE: watcher running again" } else { log "RESTORE: watcher NOT running, start it with Start-ScheduledTask -TaskName '$TaskName'" }
    }
    exit 1
}

log "===== START fix-ripdisc-task v1 ====="

# ---- 1. Pre-checks (nothing is changed here) --------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    log "STOP: not running as Administrator. Nothing was changed."
    exit 1
}
log "OK: running as Administrator"

$task = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction SilentlyContinue
if ($null -eq $task) {
    log "STOP: task '$TaskName' not found. Nothing was changed."
    exit 1
}
$origExecute   = $task.Actions[0].Execute
$origArguments = $task.Actions[0].Arguments
$origUser      = $task.Principal.UserId
$origLogonType = [string]$task.Principal.LogonType
$logonCount    = @($task.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' }).Count
log "OK: task found, runs '$origExecute $origArguments' as $origUser ($origLogonType), logon triggers: $logonCount"

$mkv = @(Get-CimInstance Win32_Process -Filter "Name like 'makemkvcon%' OR Name = 'makemkv.exe'" -ErrorAction SilentlyContinue)
if ($mkv.Count -gt 0) {
    log "STOP: MakeMKV is running (a rip may be in progress). Nothing was changed. Run this again when the rip is done."
    exit 1
}
$send = @(Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like $SendMatch })
if ($send.Count -gt 0) {
    log "STOP: a send to VM 204 is running. Nothing was changed. Run this again when it shows DONE in D:\Rips\send-rip.log."
    exit 1
}
log "OK: no rip or send running"

if ((Get-Watchers).Count -eq 0) {
    log "INFO: watcher not running, starting it before the change"
    Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
    Start-Sleep -Seconds 10
}
$before = Get-Watchers
if ($before.Count -ne 1) {
    log "STOP: expected 1 watcher, found $($before.Count). Nothing was changed."
    exit 1
}
log "OK: 1 watcher running, PID $($before[0].ProcessId)"

# ---- 2. Backup --------------------------------------------------------------
Export-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath | Set-Content -LiteralPath $BackupXml -Encoding Unicode
if ((Test-Path $BackupXml) -and ((Get-Item $BackupXml).Length -gt 500)) {
    log "OK: task backed up to $BackupXml"
} else {
    log "STOP: backup failed. Nothing was changed."
    exit 1
}

# ---- 3. Task history log ----------------------------------------------------
wevtutil sl $HistoryLog /e:true
if ($LASTEXITCODE -eq 0 -and (Get-WinEvent -ListLog $HistoryLog).IsEnabled) {
    log "OK: Task Scheduler history log is on"
} else {
    Restore-Task "could not turn on the Task Scheduler history log"
}

# ---- 4. Change the task -----------------------------------------------------
$at = (Get-Date).AddMinutes(1)
try {
    $repeat = New-ScheduledTaskTrigger -Once -At $at -RepetitionInterval (New-TimeSpan -Minutes $RepeatMin) -ErrorAction Stop
} catch {
    log "INFO: indefinite repeat not accepted, using a 10-year repeat instead"
    $repeat = New-ScheduledTaskTrigger -Once -At $at -RepetitionInterval (New-TimeSpan -Minutes $RepeatMin) -RepetitionDuration (New-TimeSpan -Days 3650)
}
$newTriggers = @($task.Triggers) + $repeat
$settings = $task.Settings
$settings.StartWhenAvailable = $true

try {
    Set-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Trigger $newTriggers -Settings $settings -ErrorAction Stop | Out-Null
    log "OK: task updated"
} catch {
    Restore-Task "Set-ScheduledTask failed: $($_.Exception.Message)"
}

# ---- 5. Verify the change ---------------------------------------------------
$t = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
$timeTrig  = @($t.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskTimeTrigger' })
$logonNow  = @($t.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' }).Count
$checks = [ordered]@{
    'logon trigger kept'          = ($logonNow -eq $logonCount)
    'repeat trigger added'        = ($timeTrig.Count -eq 1)
    "repeats every $RepeatMin min" = ($timeTrig.Count -eq 1 -and $timeTrig[0].Repetition.Interval -eq "PT${RepeatMin}M")
    'StartWhenAvailable on'       = ($t.Settings.StartWhenAvailable -eq $true)
    'MultipleInstances IgnoreNew' = ([string]$t.Settings.MultipleInstances -eq 'IgnoreNew')
    'action unchanged'            = ($t.Actions[0].Execute -eq $origExecute -and $t.Actions[0].Arguments -eq $origArguments)
    'runs as same account'        = ($t.Principal.UserId -eq $origUser -and [string]$t.Principal.LogonType -eq $origLogonType)
}
$bad = 0
foreach ($k in $checks.Keys) {
    if ($checks[$k]) { log "CHECK OK: $k" } else { log "CHECK FAIL: $k"; $bad++ }
}
log "INFO: repeat duration '$($timeTrig[0].Repetition.Duration)' (blank = no end)"
if ($bad -gt 0) { Restore-Task "$bad task check(s) failed" }

# ---- 6. Test: kill the watcher and wait for the task to bring it back -------
$oldPid = $before[0].ProcessId
log "TEST: stopping watcher PID $oldPid on purpose"
Stop-Process -Id $oldPid -Force -ErrorAction SilentlyContinue
$gone = $false
for ($i = 0; $i -lt 15; $i++) {
    if (-not (Get-Process -Id $oldPid -ErrorAction SilentlyContinue)) { $gone = $true; break }
    Start-Sleep -Seconds 2
}
if ($gone) { log "TEST: watcher stopped" } else { Restore-Task "watcher PID $oldPid did not stop" }

$sw = [Diagnostics.Stopwatch]::StartNew()
$newPid = $null
while ($sw.Elapsed.TotalSeconds -lt $RestartWait) {
    Start-Sleep -Seconds 15
    $w = Get-Watchers
    if ($w.Count -ge 1) { $newPid = $w[0].ProcessId; break }
    log "TEST: waiting for the task to restart the watcher, $([int]$sw.Elapsed.TotalSeconds)s of $RestartWait s"
}
if ($null -eq $newPid) { Restore-Task "task did not restart the watcher within $RestartWait seconds" }
log "TEST OK: task restarted the watcher by itself in $([int]$sw.Elapsed.TotalSeconds)s, new PID $newPid"

# ---- 7. Test: a second start does not make a duplicate ----------------------
Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
Start-Sleep -Seconds 15
$count = (Get-Watchers).Count
if ($count -eq 1) {
    log "TEST OK: extra start ignored, still 1 watcher"
} else {
    Restore-Task "found $count watchers after an extra start"
}

# ---- 8. Show the task history ------------------------------------------------
log "HISTORY: last task events for '$TaskName'"
Get-WinEvent -LogName $HistoryLog -MaxEvents 300 -ErrorAction SilentlyContinue |
    Where-Object { $_.Message -like "*$TaskName*" } |
    Select-Object -First 8 |
    ForEach-Object { log ("  {0} id {1}: {2}" -f $_.TimeCreated, $_.Id, (($_.Message -split "`n")[0]).Trim()) }

log "DONE: watcher is running and the task restarts it within $RepeatMin minutes if it ever stops. Backup: $BackupXml"
exit 0

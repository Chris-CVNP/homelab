#!/usr/bin/env pwsh
# =============================================================================
# Script:  hide-ripdisc-window-v1-20261127.ps1
# Author:  SteelByte
# Date:    2026-11-27
# Machine: Desktop STEELBYTE, PowerShell 7, run as Administrator
# Purpose: Run the SteelByte Rip Disc watcher with no window.
#          Windows Terminal is the default terminal and ignores
#          -WindowStyle Hidden, so the task action is changed to start pwsh
#          through conhost.exe --headless, which gives it no window at all.
#          - Backs up the task to D:\Rips first
#          - Changes only the task action
#          - Verifies triggers, settings and account are unchanged
#          - Restarts the watcher and confirms it runs under conhost --headless
#          - Kills it on purpose and confirms the 5-minute trigger brings it back
#          - Confirms an extra start does not make a duplicate
#          - Restores the backup and restarts the watcher if any check fails
# Usage:   pwsh -NoProfile -ExecutionPolicy Bypass -File "D:\Users\****\Downloads\hide-ripdisc-window-v1-20261127.ps1"
# =============================================================================

# ---- Variables --------------------------------------------------------------
$TaskName     = 'SteelByte Rip Disc'
$TaskPath     = '\'
$Conhost      = 'C:\Windows\System32\conhost.exe'
$Pwsh         = 'C:\Program Files\PowerShell\7\pwsh.exe'
$Script       = 'D:\Rips\Rip-Disc.ps1'
$NewArgs      = "--headless `"$Pwsh`" -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$Script`""
$WatcherMatch = '*Rip-Disc.ps1*'
$SendMatch    = '*Send-Rip*'
$RestartWait  = 420
$Stamp        = Get-Date -Format 'yyyyMMdd-HHmmss'
$BackupXml    = "D:\Rips\SteelByte-Rip-Disc-task-backup-$Stamp.xml"
$LogFile      = 'D:\Rips\hide-ripdisc-window.log'

# ---- Functions --------------------------------------------------------------
function log([string]$Message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message" | Tee-Object -FilePath $LogFile -Append
}

function Get-Watchers {
    return @(Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" -ErrorAction SilentlyContinue |
             Where-Object { $_.CommandLine -like $WatcherMatch })
}

function Wait-Watcher([int]$Seconds) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
        $w = Get-Watchers
        if ($w.Count -ge 1) { return $w[0] }
        Start-Sleep -Seconds 5
    }
    return $null
}

function Stop-Watchers {
    foreach ($w in Get-Watchers) {
        Stop-Process -Id $w.ProcessId -Force -ErrorAction SilentlyContinue
        for ($i = 0; $i -lt 15; $i++) {
            if (-not (Get-Process -Id $w.ProcessId -ErrorAction SilentlyContinue)) { break }
            Start-Sleep -Seconds 2
        }
    }
    return ((Get-Watchers).Count -eq 0)
}

function Test-Headless($Watcher) {
    $self = Get-CimInstance Win32_Process -Filter "ProcessId=$($Watcher.ProcessId)" -ErrorAction SilentlyContinue
    $p = Get-CimInstance Win32_Process -Filter "ProcessId=$($self.ParentProcessId)" -ErrorAction SilentlyContinue
    return ($null -ne $p -and $p.Name -eq 'conhost.exe' -and $p.CommandLine -like '*--headless*')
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
    [void](Stop-Watchers)
    Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction SilentlyContinue
    if ($null -ne (Wait-Watcher 30)) { log "RESTORE: watcher running again (old way, with a window)" } else { log "RESTORE: watcher NOT running, start it with Start-ScheduledTask -TaskName '$TaskName'" }
    exit 1
}

log "===== START hide-ripdisc-window v1 ====="

# ---- 1. Pre-checks (nothing is changed here) --------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { log "STOP: not running as Administrator. Nothing was changed."; exit 1 }
log "OK: running as Administrator"

if (-not (Test-Path $Conhost)) { log "STOP: $Conhost not found. Nothing was changed."; exit 1 }
if (-not (Test-Path $Pwsh))    { log "STOP: $Pwsh not found. Nothing was changed."; exit 1 }
if (-not (Test-Path $Script))  { log "STOP: $Script not found. Nothing was changed."; exit 1 }
log "OK: conhost.exe, pwsh.exe and Rip-Disc.ps1 found"

$task = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction SilentlyContinue
if ($null -eq $task) { log "STOP: task '$TaskName' not found. Nothing was changed."; exit 1 }
$origTrigCount = @($task.Triggers).Count
$origUser      = $task.Principal.UserId
$origLogonType = [string]$task.Principal.LogonType
$origRepeat    = @($task.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskTimeTrigger' } | ForEach-Object { $_.Repetition.Interval })
log "OK: task found, $origTrigCount trigger(s), runs as $origUser ($origLogonType), repeat: $($origRepeat -join ',')"
log "INFO: current action: $($task.Actions[0].Execute) $($task.Actions[0].Arguments)"

$mkv = @(Get-CimInstance Win32_Process -Filter "Name like 'makemkvcon%' OR Name = 'makemkv.exe'" -ErrorAction SilentlyContinue)
if ($mkv.Count -gt 0) { log "STOP: MakeMKV is running (a rip may be in progress). Nothing was changed. Run this again when the rip is done."; exit 1 }
$send = @(Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like $SendMatch })
if ($send.Count -gt 0) { log "STOP: a send to VM 204 is running. Nothing was changed. Run this again when it shows DONE in D:\Rips\send-rip.log."; exit 1 }
log "OK: no rip or send running"

# ---- 2. Backup --------------------------------------------------------------
Export-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath | Set-Content -LiteralPath $BackupXml -Encoding Unicode
if ((Test-Path $BackupXml) -and ((Get-Item $BackupXml).Length -gt 500)) {
    log "OK: task backed up to $BackupXml"
} else {
    log "STOP: backup failed. Nothing was changed."; exit 1
}

# ---- 3. Change the action only ------------------------------------------------
$action = New-ScheduledTaskAction -Execute $Conhost -Argument $NewArgs
try {
    Set-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Action $action -ErrorAction Stop | Out-Null
    log "OK: task action changed"
} catch {
    Restore-Task "Set-ScheduledTask failed: $($_.Exception.Message)"
}

# ---- 4. Verify the change ---------------------------------------------------
$t = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
$newRepeat = @($t.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskTimeTrigger' } | ForEach-Object { $_.Repetition.Interval })
$checks = [ordered]@{
    'action runs conhost --headless' = ($t.Actions[0].Execute -eq $Conhost -and $t.Actions[0].Arguments -eq $NewArgs)
    'one action only'                = (@($t.Actions).Count -eq 1)
    'triggers unchanged'             = (@($t.Triggers).Count -eq $origTrigCount -and ($newRepeat -join ',') -eq ($origRepeat -join ','))
    'StartWhenAvailable on'          = ($t.Settings.StartWhenAvailable -eq $true)
    'MultipleInstances IgnoreNew'    = ([string]$t.Settings.MultipleInstances -eq 'IgnoreNew')
    'runs as same account'           = ($t.Principal.UserId -eq $origUser -and [string]$t.Principal.LogonType -eq $origLogonType)
}
$bad = 0
foreach ($k in $checks.Keys) { if ($checks[$k]) { log "CHECK OK: $k" } else { log "CHECK FAIL: $k"; $bad++ } }
if ($bad -gt 0) { Restore-Task "$bad task check(s) failed" }

# ---- 5. Swap the running watcher for a hidden one ---------------------------
log "TEST: stopping the watcher that has a window"
if (-not (Stop-Watchers)) { Restore-Task "could not stop the old watcher" }
log "TEST: old watcher stopped, starting the task"
Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
$w = Wait-Watcher 30
if ($null -eq $w) { Restore-Task "watcher did not start from the new action" }
if (-not (Test-Headless $w)) { Restore-Task "watcher PID $($w.ProcessId) is not running under conhost --headless" }
log "TEST OK: watcher PID $($w.ProcessId) running under conhost --headless (no window)"

# ---- 6. Test: kill it and wait for the 5-minute trigger to bring it back ----
log "TEST: stopping watcher PID $($w.ProcessId) on purpose"
if (-not (Stop-Watchers)) { Restore-Task "watcher did not stop" }
$sw = [Diagnostics.Stopwatch]::StartNew()
$w2 = $null
while ($sw.Elapsed.TotalSeconds -lt $RestartWait) {
    Start-Sleep -Seconds 15
    $found = Get-Watchers
    if ($found.Count -ge 1) { $w2 = $found[0]; break }
    log "TEST: waiting for the task to restart the watcher, $([int]$sw.Elapsed.TotalSeconds)s of $RestartWait s"
}
if ($null -eq $w2) { Restore-Task "task did not restart the watcher within $RestartWait seconds" }
if (-not (Test-Headless $w2)) { Restore-Task "restarted watcher PID $($w2.ProcessId) is not under conhost --headless" }
log "TEST OK: task restarted the watcher by itself in $([int]$sw.Elapsed.TotalSeconds)s, PID $($w2.ProcessId), no window"

# ---- 7. Test: an extra start does not make a duplicate ----------------------
Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
Start-Sleep -Seconds 15
$count = (Get-Watchers).Count
if ($count -eq 1) { log "TEST OK: extra start ignored, still 1 watcher" } else { Restore-Task "found $count watchers after an extra start" }

log "DONE: watcher runs with no window. Backup: $BackupXml"
exit 0

<#
Script:   Install-RipDisc-v14-20261111.ps1
Author:   SteelByte
Date:     2026-11-11
Purpose:  Desktop STEELBYTE: install Rip-Disc v14 in place of the running version.
          1. Runs v14's self-test; stops here unless every check passes.
          2. Stops if MakeMKV is busy (a scan or rip in progress).
          3. Backs up D:\Rips\Rip-Disc.ps1, stops the running disc watcher,
             copies v14 in, and starts it again with its scheduled task.
          4. Checks the watcher is running; if not, puts the old version back
             and starts that again.
Usage:    pwsh -File D:\Users\****\Downloads\Install-RipDisc-v14-20261111.ps1
#>

# ---------------- Variables ----------------
$New     = 'D:\Users\****\Downloads\Rip-Disc-v14-20261111.ps1'
$Live    = 'D:\Rips\Rip-Disc.ps1'
$Stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'
$Backup  = "$Live.bak-$Stamp"
$LogFile = 'D:\Rips\install-ripdisc.log'

# ---------------- Functions ----------------
function Write-Log([string]$Msg) {
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Msg
    Write-Host $line
    Add-Content -Path $LogFile -Value $line
}

function Stop-Install([string]$Msg) {
    Write-Log "ERROR: $Msg"
    exit 1
}

function Get-Watchers {
    @(Get-CimInstance Win32_Process -Filter "Name='pwsh.exe' OR Name='powershell.exe'" |
        Where-Object { $_.CommandLine -match 'Rip-Disc\.ps1' -and $_.CommandLine -notmatch 'SelfTest|Install-RipDisc' })
}

# ---------------- Pre-checks ----------------
if (-not (Test-Path -LiteralPath $New)) { Stop-Install "$New not found. Nothing was changed." }
if (-not (Test-Path -LiteralPath $Live)) { Stop-Install "$Live not found. Nothing was changed." }
Unblock-File -LiteralPath $New
$task = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { @($_.Actions | Where-Object { $_.Arguments -match 'Rip-Disc\.ps1' }).Count -gt 0 }) | Select-Object -First 1
if (-not $task) { Stop-Install 'no scheduled task starts Rip-Disc.ps1, so it could not be restarted the usual way. Nothing was changed.' }
Write-Log "OK: disc watcher task is '$($task.TaskPath)$($task.TaskName)'"

# ---------------- 1. Self-test ----------------
& pwsh -NoProfile -File $New -SelfTest | Select-Object -Last 8 | ForEach-Object { Write-Log "self-test: $_" }
if ($LASTEXITCODE -ne 0) { Stop-Install 'the v14 self-test did not pass (see above). Nothing was changed.' }
Write-Log 'OK 1: v14 self-test passed'

# ---------------- 2. MakeMKV busy? ----------------
if (Get-Process -Name 'makemkvcon64', 'makemkvcon', 'makemkv' -ErrorAction SilentlyContinue) {
    Stop-Install 'MakeMKV is running (a scan, a rip, or the MakeMKV app). Run this again when it has finished. Nothing was changed.'
}
Write-Log 'OK 2: MakeMKV is not running'

# ---------------- 3. Swap ----------------
Copy-Item -LiteralPath $Live -Destination $Backup -ErrorAction Stop
Write-Log "OK 3: backup $Backup"
Stop-ScheduledTask -TaskPath $task.TaskPath -TaskName $task.TaskName -ErrorAction SilentlyContinue
Get-Watchers | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 2
if ((Get-Watchers).Count -gt 0) { Stop-Install 'the running disc watcher did not stop. Nothing was replaced; the backup is kept.' }
Copy-Item -LiteralPath $New -Destination $Live -Force -ErrorAction Stop
Unblock-File -LiteralPath $Live
Write-Log 'OK 3: v14 copied to D:\Rips\Rip-Disc.ps1'

# ---------------- 4. Start and check ----------------
Start-ScheduledTask -TaskPath $task.TaskPath -TaskName $task.TaskName
Start-Sleep -Seconds 8
if ((Get-Watchers).Count -ge 1) {
    Write-Log 'DONE: v14 installed and the disc watcher is running'
    exit 0
}
Copy-Item -LiteralPath $Backup -Destination $Live -Force
Start-ScheduledTask -TaskPath $task.TaskPath -TaskName $task.TaskName
Start-Sleep -Seconds 8
Stop-Install ("v14 did not start; the old version is back in D:\Rips\Rip-Disc.ps1 and was started again (running: {0})." -f ((Get-Watchers).Count -ge 1))

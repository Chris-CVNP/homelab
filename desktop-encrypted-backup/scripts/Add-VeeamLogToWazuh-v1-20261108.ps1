<#
Script:   Add-VeeamLogToWazuh-v1-20261108.ps1
Author:   SteelByte
Date:     2026-11-08
Purpose:  Desktop STEELBYTE: have the Wazuh agent read Veeam Agent's results.
          1. Back up the agent's ossec.conf.
          2. Add the "Veeam Agent" event log (events 190 and 191 only).
          3. Restart the Wazuh agent; on failure the backup is put back.
          4. Write one TEST event 190 (Error) to the Veeam Agent log, so
             Wazuh rule 100613 sends a "DESKTOP BACKUP FAILED (Veeam)" push.
             The test event says TEST and changes nothing in Veeam.
Usage:    PowerShell as Administrator:
          powershell -ExecutionPolicy Bypass -File D:\Users\****\Downloads\Add-VeeamLogToWazuh-v1-20261108.ps1
#>

# ---------------- Variables ----------------
$Conf    = 'C:\Program Files (x86)\ossec-agent\ossec.conf'
$Service = 'WazuhSvc'
$Stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'
$Backup  = "$Conf.bak-$Stamp"
$LogFile = 'D:\Users\****\Downloads\Add-VeeamLogToWazuh.log'
$Block   = @"
  <localfile>
    <location>Veeam Agent</location>
    <log_format>eventchannel</log_format>
    <query>Event/System[EventID=190 or EventID=191]</query>
  </localfile>

"@

# ---------------- Functions ----------------
function Write-Log([string]$Msg) {
    $line = "{0} {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Msg
    Write-Host $line
    Add-Content -Path $LogFile -Value $line
}

function Stop-Script([string]$Msg) {
    Write-Log "ERROR: $Msg"
    exit 1
}

# ---------------- Pre-checks ----------------
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Stop-Script 'run PowerShell as Administrator. Nothing was changed.' }
if (-not (Test-Path $Conf)) { Stop-Script "$Conf not found. Nothing was changed." }
if (-not (Get-Service -Name $Service -ErrorAction SilentlyContinue)) { Stop-Script "service $Service not found. Nothing was changed." }
if (-not (Get-WinEvent -ListLog 'Veeam Agent' -ErrorAction SilentlyContinue)) { Stop-Script "the 'Veeam Agent' event log does not exist. Nothing was changed." }
$text = Get-Content -Path $Conf -Raw
if ($text -match '<location>Veeam Agent</location>') {
    Write-Log 'OK: ossec.conf already reads the Veeam Agent log; skipping to the test event.'
} else {
    # ---------------- 1. Backup ----------------
    Copy-Item -Path $Conf -Destination $Backup -ErrorAction Stop
    Write-Log "OK 1: backup $Backup"

    # ---------------- 2. Add the Veeam Agent log ----------------
    $at = $text.LastIndexOf('</ossec_config>')
    if ($at -lt 0) { Stop-Script 'no </ossec_config> in ossec.conf. Nothing was changed.' }
    $new = $text.Substring(0, $at) + $Block + $text.Substring($at)
    try { [xml]("<root>" + ($new -replace '<\?xml[^>]*\?>', '') + "</root>") | Out-Null }
    catch { Stop-Script "the edited file would not be valid XML. Nothing was changed." }
    [IO.File]::WriteAllText($Conf, $new, (New-Object System.Text.UTF8Encoding($false)))
    Write-Log 'OK 2: Veeam Agent log (events 190, 191) added to ossec.conf'

    # ---------------- 3. Restart the agent ----------------
    try {
        Restart-Service -Name $Service -ErrorAction Stop
        Start-Sleep -Seconds 10
        if ((Get-Service -Name $Service).Status -ne 'Running') { throw 'not running' }
        Write-Log "OK 3: $Service restarted and running"
    } catch {
        Copy-Item -Path $Backup -Destination $Conf -Force
        Restart-Service -Name $Service -ErrorAction SilentlyContinue
        Stop-Script "$Service did not run with the change; the original ossec.conf is back and the agent restarted."
    }
    Start-Sleep -Seconds 5
}

# ---------------- 4. Test event ----------------
$cmd = "Write-EventLog -LogName 'Veeam Agent' -Source 'Veeam Agent' -EventId 190 -EntryType Error -Message 'TEST from Add-VeeamLogToWazuh: Wazuh alert path check. No backup failed.'"
& "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command $cmd
if ($LASTEXITCODE -ne 0) { Stop-Script 'could not write the test event (the agent change is in place).' }
Write-Log 'OK 4: test event 190 (Error) written. Expect a "DESKTOP BACKUP FAILED (Veeam)" push within a minute.'
Get-Content -Path 'C:\Program Files (x86)\ossec-agent\ossec.log' -Tail 200 | Select-String -Pattern 'Veeam' | Select-Object -Last 3 | ForEach-Object { Write-Log ("agent log: " + $_.Line) }
Write-Log 'DONE'
exit 0

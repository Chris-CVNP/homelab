# Published copy: account names and version numbers are replaced with placeholders.
#
# Script:   install-wazuh-agent-sysmon.ps1
# Author:   SteelByte
# Date:     2026-10-04
# Purpose:  Phase 6 extension 6J, desktop side.
#           1. Install the Wazuh agent (same version as the manager) and
#              enroll it with the manager as STEELBYTE-DESKTOP.
#           2. Install Sysmon with the SwiftOnSecurity configuration.
#           3. Tell the agent to collect the Sysmon event channel.
#           4. Turn on auditing of scheduled task creation (event 4698).
# Usage:    Run in an elevated (Administrator) PowerShell on the desktop:
#             powershell -ExecutionPolicy Bypass -File .\install-wazuh-agent-sysmon.ps1
# Notes:    Checks the publisher signature of every installer before
#           running it. Backs up the agent ossec.conf before changing it
#           and restores it if the agent does not start. Safe to rerun:
#           parts already installed are left alone.
#

# ---------------- Variables ----------------
$Manager      = "10.10.50.202"
$AgentName    = "STEELBYTE-DESKTOP"
$AgentVersion = "X.Y.Z-1"
$AgentUrl     = "https://packages.wazuh.com/4.x/windows/wazuh-agent-$AgentVersion.msi"
$SysmonUrl    = "https://download.sysinternals.com/files/Sysmon.zip"
$SysmonCfgUrl = "https://raw.githubusercontent.com/SwiftOnSecurity/sysmon-config/master/sysmonconfig-export.xml"
$WorkDir      = Join-Path $env:ProgramData "SteelByte\6J"
$LogFile      = Join-Path $WorkDir "install-wazuh-agent-sysmon.log"
$AgentDir     = Join-Path ${env:ProgramFiles(x86)} "ossec-agent"
$AgentConf    = Join-Path $AgentDir "ossec.conf"
$AgentLog     = Join-Path $AgentDir "ossec.log"
$ConfBackup   = Join-Path $WorkDir ("ossec.conf.bak-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
$TaskAuditId  = "{0CCE9227-69AE-11D9-BED3-505054503030}"
$SysmonChannel = "Microsoft-Windows-Sysmon/Operational"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ---------------- Functions ----------------
function Log {
    param([string]$Message)
    $line = "{0} {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    Write-Host $line
    Add-Content -Path $LogFile -Value $line
}

function Stop-WithError {
    param([string]$Message)
    Log "ERROR: $Message"
    exit 1
}

function Test-Publisher {
    param([string]$Path, [string]$Publisher)
    $sig = Get-AuthenticodeSignature -FilePath $Path
    if ($sig.Status -eq "Valid" -and $sig.SignerCertificate.Subject -match $Publisher) {
        Log "OK: $(Split-Path $Path -Leaf) has a valid signature from $Publisher"
        return $true
    } else {
        Log "ERROR: $(Split-Path $Path -Leaf) signature is '$($sig.Status)', expected a valid one from $Publisher"
        return $false
    }
}

# ---------------- Pre-flight checks ----------------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "ERROR: run this script in an Administrator PowerShell."
    exit 1
}

New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
Log "START: Wazuh agent and Sysmon install"

if ((Test-NetConnection $Manager -Port 1514 -WarningAction SilentlyContinue).TcpTestSucceeded) {
    Log "OK: the manager answers on port 1514"
} else {
    Stop-WithError "the manager $Manager does not answer on port 1514. Nothing was changed."
}

# ---------------- 1. Wazuh agent ----------------
if (Get-Service -Name WazuhSvc -ErrorAction SilentlyContinue) {
    Log "OK: the Wazuh agent is already installed. Leaving it alone."
} else {
    $msi = Join-Path $WorkDir "wazuh-agent-$AgentVersion.msi"
    try {
        Invoke-WebRequest -Uri $AgentUrl -OutFile $msi -UseBasicParsing
        Log "OK: downloaded the Wazuh agent $AgentVersion"
    } catch {
        Stop-WithError "could not download $AgentUrl. Nothing was changed."
    }
    if (-not (Test-Publisher -Path $msi -Publisher "Wazuh")) {
        Stop-WithError "the agent installer failed the signature check. Nothing was changed."
    }
    $p = Start-Process -FilePath "msiexec.exe" -ArgumentList "/i `"$msi`" /q WAZUH_MANAGER=$Manager WAZUH_AGENT_NAME=$AgentName" -Wait -PassThru
    if ($p.ExitCode -eq 0 -and (Test-Path $AgentConf)) {
        Log "OK: Wazuh agent installed, manager $Manager, name $AgentName"
    } else {
        Stop-WithError "the agent installer ended with code $($p.ExitCode)."
    }
}

# ---------------- 2. Sysmon ----------------
if (Get-Service -Name Sysmon64, Sysmon -ErrorAction SilentlyContinue) {
    Log "OK: Sysmon is already installed. Leaving it alone."
} else {
    $zip = Join-Path $WorkDir "Sysmon.zip"
    $sysmonDir = Join-Path $WorkDir "Sysmon"
    $cfg = Join-Path $WorkDir "sysmonconfig-export.xml"
    try {
        Invoke-WebRequest -Uri $SysmonUrl -OutFile $zip -UseBasicParsing
        Invoke-WebRequest -Uri $SysmonCfgUrl -OutFile $cfg -UseBasicParsing
        Expand-Archive -Path $zip -DestinationPath $sysmonDir -Force
        Log "OK: downloaded Sysmon and the SwiftOnSecurity configuration"
    } catch {
        Stop-WithError "could not download Sysmon or its configuration. The Wazuh agent is installed; Sysmon is not."
    }
    $exe = Join-Path $sysmonDir "Sysmon64.exe"
    if (-not (Test-Publisher -Path $exe -Publisher "Microsoft")) {
        Stop-WithError "Sysmon64.exe failed the signature check. Sysmon was not installed."
    }
    try {
        [xml](Get-Content -Path $cfg -Raw) | Out-Null
        Log "OK: the Sysmon configuration is well-formed XML"
    } catch {
        Stop-WithError "the Sysmon configuration did not download as valid XML. Sysmon was not installed."
    }
    $p = Start-Process -FilePath $exe -ArgumentList "-accepteula -i `"$cfg`"" -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -eq 0 -and (Get-Service -Name Sysmon64 -ErrorAction SilentlyContinue)) {
        Log "OK: Sysmon installed and running"
    } else {
        Stop-WithError "the Sysmon installer ended with code $($p.ExitCode)."
    }
}

# ---------------- 3. Collect the Sysmon channel ----------------
if (Select-String -Path $AgentConf -Pattern $SysmonChannel -SimpleMatch -Quiet) {
    Log "OK: the agent already collects the Sysmon channel"
} else {
    Copy-Item -Path $AgentConf -Destination $ConfBackup
    Log "OK: backed up the agent configuration to $ConfBackup"
    $block = @"

<!-- Added 2026-10-04 by install-wazuh-agent-sysmon.ps1 (Phase 6 extension 6J). -->
<ossec_config>
  <localfile>
    <location>$SysmonChannel</location>
    <log_format>eventchannel</log_format>
  </localfile>
</ossec_config>
"@
    [System.IO.File]::AppendAllText($AgentConf, $block.Replace("`r`n", "`n").Replace("`n", "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    Log "OK: Sysmon channel added to the agent configuration"
}

# ---------------- 4. Audit scheduled task creation ----------------
& auditpol.exe /set /subcategory:"$TaskAuditId" /success:enable | Out-Null
if ($LASTEXITCODE -eq 0) {
    Log "OK: auditing of scheduled task creation (event 4698) is on"
} else {
    Log "WARNING: could not turn on auditing of scheduled task creation (auditpol code $LASTEXITCODE)"
}

# ---------------- 5. Start the agent and confirm it connects ----------------
Restart-Service -Name WazuhSvc -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 20
$svc = Get-Service -Name WazuhSvc -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -eq "Running") {
    Log "OK: the Wazuh agent service is running"
} else {
    if (Test-Path $ConfBackup) {
        Copy-Item -Path $ConfBackup -Destination $AgentConf -Force
        Restart-Service -Name WazuhSvc -Force -ErrorAction SilentlyContinue
        Log "OK: restored the agent configuration from $ConfBackup and restarted the agent"
    }
    Stop-WithError "the Wazuh agent service did not start. Check $AgentLog"
}

$connected = $false
foreach ($i in 1..9) {
    if (Select-String -Path $AgentLog -Pattern "Connected to the server" -SimpleMatch -Quiet) {
        $connected = $true
        break
    }
    Start-Sleep -Seconds 10
}
if ($connected) {
    Log "OK: the agent connected to the manager"
} else {
    Stop-WithError "the agent is running but has not connected to the manager yet. Check $AgentLog"
}

Log "DONE: Wazuh agent $AgentName and Sysmon are installed and reporting to $Manager."
exit 0

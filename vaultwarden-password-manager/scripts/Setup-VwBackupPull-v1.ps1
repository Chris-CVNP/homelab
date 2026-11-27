#Requires -Version 7.0
#Requires -RunAsAdministrator
# ==========================================================
# Script:  Setup-VwBackupPull-v1.ps1
# Author:  SteelByte
# Date:    2026-11-21
# Host:    Desktop (STEELBYTE), admin PowerShell 7 window
# Purpose: Desktop copy of the weekly Vaultwarden backup.
#          1. Folder D:\Backups\VwBackupPull (SYSTEM and
#             Administrators only) holds a new pull-only SSH
#             key, VM 206's host key (taken from your own
#             known_hosts, already verified by you) and the
#             pull script.
#          2. Installs the public key on VM 206 for user
#             **** through your normal **** login
#             (locked to vw-serve.sh and to this desktop).
#          3. Scheduled task "Vaultwarden Backup Pull" runs
#             as SYSTEM Sunday 04:15, and at the next start
#             if the desktop was off.
#          4. Runs the task once as a test and shows the result.
#          Nothing is saved on C:. Prints no secrets.
# ==========================================================

$VmIp      = '10.10.50.206'
$AdminUser = '****'
$Backups   = 'D:\Backups'
$BaseDir   = 'D:\Backups\VwBackupPull'
$Dest      = 'D:\Backups\Vaultwarden'
$KeyFile   = 'D:\Backups\VwBackupPull\****_ed25519'
$KhFile    = 'D:\Backups\VwBackupPull\known_hosts'
$PullPs1   = 'D:\Backups\VwBackupPull\VwBackupPull.ps1'
$PullLog   = 'D:\Backups\VwBackupPull\pull.log'
$TaskName  = 'Vaultwarden Backup Pull'
$Ssh       = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
$SshKeygen = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe'
$UserKh    = Join-Path $env:USERPROFILE '.ssh\known_hosts'
$Pwsh      = (Get-Process -Id $PID).Path
$Stamp     = Get-Date -Format 'yyyyMMdd-HHmmss'
$LogFile   = "D:\Backups\setup-vwbackuppull-$Stamp.log"

function Write-Log {
    param([string]$Message)
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -Path $LogFile -Value $line
    Write-Output $line
}

function Stop-Setup {
    param([string]$Message)
    Write-Log "ERROR: $Message"
    Write-Log "FAILED. Log: $LogFile"
    exit 1
}

if (-not (Test-Path $Backups)) {
    New-Item -ItemType Directory -Path $Backups -Force | Out-Null
}
Write-Log '=== Pre-checks ==='
if ((Test-Path $Ssh) -and (Test-Path $SshKeygen)) {
    Write-Log "OpenSSH client found: $Ssh"
} else {
    Stop-Setup 'Windows OpenSSH client not found. Nothing changed.'
}
if ($Pwsh -and ((Split-Path $Pwsh -Leaf) -eq 'pwsh.exe')) {
    Write-Log "PowerShell 7 for the task: $Pwsh"
} else {
    Stop-Setup "run this in PowerShell 7 (pwsh), not Windows PowerShell. Nothing changed."
}
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Stop-Setup "task '$TaskName' already exists. Nothing changed."
}
if (Test-Path $KeyFile) {
    Stop-Setup "$KeyFile already exists. Nothing changed."
}
if (Test-Connection -TargetName $VmIp -TcpPort 22 -Quiet) {
    Write-Log "VM 206 answers on port 22"
} else {
    Stop-Setup "cannot reach $VmIp on port 22. Nothing changed."
}
$hostLines = @(& $SshKeygen -F $VmIp -f $UserKh 2>$null | Where-Object { $_ -and ($_ -notmatch '^\s*#') })
if ($hostLines.Count -gt 0) {
    Write-Log "VM 206 host key found in your known_hosts ($($hostLines.Count) line)"
} else {
    Stop-Setup "VM 206 is not in $UserKh yet. Connect to it once with ssh from this desktop first. Nothing changed."
}

Write-Log '=== 1. Folders, host key, pull key ==='
New-Item -ItemType Directory -Path $BaseDir -Force | Out-Null
New-Item -ItemType Directory -Path $Dest -Force | Out-Null
$null = & icacls $BaseDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F'
if ($LASTEXITCODE -eq 0) {
    Write-Log "$BaseDir limited to SYSTEM and Administrators"
} else {
    Stop-Setup "icacls on $BaseDir failed"
}
Set-Content -Path $KhFile -Value $hostLines -Encoding ascii
Write-Log 'VM 206 host key written for the task'
$kg = Start-Process -FilePath $SshKeygen -ArgumentList "-q -t ed25519 -N `"`" -C ****@****-desktop -f `"$KeyFile`"" -Wait -NoNewWindow -PassThru
if ($kg.ExitCode -eq 0 -and (Test-Path $KeyFile) -and (Test-Path "$KeyFile.pub")) {
    Write-Log 'Pull key created'
} else {
    Stop-Setup "ssh-keygen failed (exit $($kg.ExitCode))"
}
$null = & icacls $KeyFile /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F'
$rc1 = $LASTEXITCODE
$null = & icacls $KeyFile /setowner '*S-1-5-18'
$rc2 = $LASTEXITCODE
if ($rc1 -eq 0 -and $rc2 -eq 0) {
    Write-Log 'Private key limited to SYSTEM and Administrators, owner SYSTEM'
} else {
    Stop-Setup "icacls on the private key failed ($rc1, $rc2)"
}

Write-Log '=== 2. Install the pull key on VM 206 (****) ==='
$pub = (Get-Content -Path "$KeyFile.pub" -Raw).Trim()
$reply = $pub | & $Ssh "$AdminUser@$VmIp" 'sudo /usr/local/sbin/vw-add-pull-key.sh' 2>&1
$rc = $LASTEXITCODE
$reply | ForEach-Object { Write-Log "VM 206: $_" }
if ($rc -eq 0) {
    Write-Log 'Pull key installed on VM 206'
} else {
    Stop-Setup "installing the key on VM 206 failed (exit $rc)"
}

Write-Log '=== 3. Pull script and scheduled task ==='
$pullScript = @'
#Requires -Version 7.0
# ==========================================================
# Script:  VwBackupPull.ps1
# Author:  SteelByte
# Host:    Desktop (STEELBYTE), run as SYSTEM by the task
#          "Vaultwarden Backup Pull" (Sunday 04:15, or at the
#          next start if the desktop was off)
# Purpose: Pull the newest encrypted Vaultwarden bundle from
#          VM 206 with the pull-only key, check its SHA256,
#          save it to D:\Backups\Vaultwarden, keep the newest
#          5, and confirm (ack) to VM 206 so Wazuh knows the
#          desktop copy is current. Failures are reported to
#          VM 206 too (push through Wazuh).
# ==========================================================

$VmUser  = '****@10.10.50.206'
$BaseDir = 'D:\Backups\VwBackupPull'
$Dest    = 'D:\Backups\Vaultwarden'
$Ssh     = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
$KeyPath = 'D:/Backups/VwBackupPull/****_ed25519'
$KhPath  = 'D:/Backups/VwBackupPull/known_hosts'
$SshLog  = 'D:/Backups/VwBackupPull/ssh.log'
$LogFile = 'D:\Backups\VwBackupPull\pull.log'
$Keep    = 5
$NameRe  = '^vaultwarden-\d{8}-\d{6}\.tar\.gz\.gpg$'
$HashRe  = '^[0-9a-f]{64}$'

function Write-Log {
    param([string]$Message)
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -Path $LogFile -Value $line
    Write-Output $line
}

function Invoke-Vw {
    param([string]$Command)
    $out = & $Ssh -F none -E $SshLog -i $KeyPath -o IdentitiesOnly=yes -o BatchMode=yes `
        -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$KhPath" -o ConnectTimeout=20 $VmUser $Command
    $code = $LASTEXITCODE
    $text = (@($out) | ForEach-Object { "$_" }) -join ''
    [pscustomobject]@{ Code = $code; Text = $text.Trim() }
}

function Stop-Pull {
    param([string]$Message, [switch]$Report)
    Write-Log "ERROR: $Message"
    if ($Report) {
        $null = Invoke-Vw "fail $Message"
    }
    Write-Log 'FAILED.'
    exit 1
}

function Remove-OldBundles {
    Get-ChildItem -Path $Dest -File -Filter 'vaultwarden-*.tar.gz.gpg' |
        Where-Object { $_.Name -match $NameRe } |
        Sort-Object Name |
        Select-Object -SkipLast $Keep |
        ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Force
            Remove-Item -LiteralPath "$($_.FullName).sha256" -Force -ErrorAction SilentlyContinue
            Write-Log "pruned $($_.Name)"
        }
}

foreach ($f in @($LogFile, ($SshLog -replace '/', '\'))) {
    if ((Test-Path $f) -and ((Get-Item $f).Length -gt 1MB)) {
        Get-Content -Path $f -Tail 500 | Set-Content -Path "$f.tmp"
        Move-Item -Path "$f.tmp" -Destination $f -Force
    }
}

Write-Log '=== Vaultwarden backup pull start ==='
if (-not (Test-Path $Dest)) {
    New-Item -ItemType Directory -Path $Dest -Force | Out-Null
}

$r = Invoke-Vw 'latest'
if ($r.Code -ne 0 -or $r.Text -notmatch $NameRe) {
    Stop-Pull "could not get the newest bundle name from VM 206 (ssh exit $($r.Code))"
}
$name = $r.Text
Write-Log "newest bundle on VM 206: $name"

$r = Invoke-Vw "sha $name"
if ($r.Code -ne 0 -or $r.Text -notmatch $HashRe) {
    Stop-Pull "could not read the SHA256 for $name" -Report
}
$want = $r.Text
$final = Join-Path $Dest $name

if (Test-Path -LiteralPath $final) {
    $have = (Get-FileHash -Algorithm SHA256 -LiteralPath $final).Hash.ToLower()
    if ($have -eq $want) {
        Write-Log "$name is already saved and its SHA256 matches"
    } else {
        Remove-Item -LiteralPath $final -Force
        Write-Log "saved copy of $name had the wrong SHA256, downloading it again"
    }
}

if (-not (Test-Path -LiteralPath $final)) {
    $r = Invoke-Vw "get64 $name"
    if ($r.Code -ne 0 -or [string]::IsNullOrEmpty($r.Text)) {
        Stop-Pull "download of $name failed (ssh exit $($r.Code))" -Report
    }
    try {
        $bytes = [Convert]::FromBase64String($r.Text)
    } catch {
        Stop-Pull "download of $name was damaged in transfer" -Report
    }
    $part = Join-Path $Dest ".$name.part"
    [IO.File]::WriteAllBytes($part, $bytes)
    $have = (Get-FileHash -Algorithm SHA256 -LiteralPath $part).Hash.ToLower()
    if ($have -ne $want) {
        Remove-Item -LiteralPath $part -Force
        Stop-Pull "sha256 mismatch on desktop for $name" -Report
    }
    Move-Item -LiteralPath $part -Destination $final -Force
    Set-Content -LiteralPath "$final.sha256" -Value "$want  $name" -Encoding ascii
    Write-Log "saved $name ($([math]::Round($bytes.Length / 1KB)) KB), SHA256 matches"
}

$r = Invoke-Vw "ack $name $want"
if ($r.Text -ne 'OK') {
    Stop-Pull "VM 206 did not accept the confirmation for $name (reply: $($r.Text))"
}
Write-Log 'VM 206 confirmed the desktop copy'
Remove-OldBundles
$count = @(Get-ChildItem -Path $Dest -File -Filter 'vaultwarden-*.tar.gz.gpg').Count
Write-Log "DONE. Bundles on the desktop: $count"
exit 0
'@
Set-Content -Path $PullPs1 -Value $pullScript -Encoding utf8
Write-Log "Pull script written: $PullPs1"
$action = New-ScheduledTaskAction -Execute $Pwsh -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$PullPs1`""
$trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At '04:15'
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Hours 1) -MultipleInstances IgnoreNew
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
try {
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
        -Principal $principal -Description 'Pull the weekly encrypted Vaultwarden backup from VM 206 to D:\Backups\Vaultwarden' `
        -ErrorAction Stop | Out-Null
    Write-Log "Task '$TaskName' registered: Sunday 04:15 as SYSTEM, runs at next start if missed"
} catch {
    Stop-Setup "Register-ScheduledTask failed: $($_.Exception.Message)"
}

Write-Log '=== 4. Test run of the task ==='
Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 3
$waited = 0
while (((Get-ScheduledTask -TaskName $TaskName).State -eq 'Running') -and ($waited -lt 300)) {
    Start-Sleep -Seconds 3
    $waited += 3
}
$result = (Get-ScheduledTaskInfo -TaskName $TaskName).LastTaskResult
if (Test-Path $PullLog) {
    Get-Content -Path $PullLog -Tail 10 | ForEach-Object { Write-Log "pull.log: $_" }
}
Get-ChildItem -Path $Dest -File | ForEach-Object { Write-Log ("saved: {0} ({1} bytes)" -f $_.Name, $_.Length) }
if ($result -eq 0) {
    Write-Log "PASS: task finished with result 0"
    Write-Log "DONE. Log: $LogFile"
} else {
    Stop-Setup "task result $result (see the pull.log lines above)"
}

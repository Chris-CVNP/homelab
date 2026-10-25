# Steelbyte Proxmox RDP clipboard launcher (v2)
# Opens a Remote Desktop session to a Windows VM with two-way clipboard
# (text, images, and files via Ctrl+C / Ctrl+V).
# Connects directly if the desktop can reach the VM on TCP 3389; otherwise
# carries RDP through an SSH local-forward on the Proxmox host.
# No passwords are written to this script, its settings file, or the .rdp file.

param(
    [switch]$ForceTunnel
)

$ErrorActionPreference = 'Stop'

# ---------- helpers ----------

function Read-SettingValue {
    param([string]$Prompt, [string]$DefaultValue)
    if ([string]::IsNullOrWhiteSpace($DefaultValue)) {
        return (Read-Host $Prompt).Trim()
    }
    $answer = Read-Host "$Prompt [$DefaultValue]"
    if ([string]::IsNullOrWhiteSpace($answer)) { return $DefaultValue }
    return $answer.Trim()
}

function Test-HostOrIPv4 {
    # Strict dotted-quad IPv4, or a DNS name that contains at least one letter.
    # Rejects shorthand like 10.10.50 (which Windows would read as 10.10.0.50).
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value) -or $Value -match '\s') { return $false }
    $octet = '(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
    if ($Value -match "^$octet\.$octet\.$octet\.$octet$") { return $true }
    if ($Value -notmatch '[A-Za-z]') { return $false }
    return ($Value -match '^(?=.{1,253}$)([A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)(\.([A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?))*$')
}

function Test-TcpPort {
    param([string]$HostName, [int]$Port, [int]$TimeoutMs = 300)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($async)
        return $true
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Test-RdpServer {
    # Sends an RDP connection request (X.224 CR with RDP negotiation) and checks
    # for an X.224 connection confirm. This proves an RDP server answered, not
    # just that some port is open. No credentials are sent.
    param([string]$HostName, [int]$Port, [int]$TimeoutMs = 3000)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($async)
        $stream = $client.GetStream()
        $stream.ReadTimeout = $TimeoutMs
        [byte[]]$request = 0x03,0x00,0x00,0x13, 0x0E,0xE0,0x00,0x00,0x00,0x00,0x00, 0x01,0x00,0x08,0x00,0x03,0x00,0x00,0x00
        $stream.Write($request, 0, $request.Length)
        $buffer = New-Object byte[] 64
        $read = $stream.Read($buffer, 0, $buffer.Length)
        return ($read -ge 6 -and $buffer[0] -eq 0x03 -and $buffer[5] -eq 0xD0)
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Stop-TunnelProcess {
    param($Process)
    if ($Process -and -not $Process.HasExited) {
        Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue
    }
}

# ---------- prerequisites ----------

$mstscPath = Join-Path $env:WINDIR 'System32\mstsc.exe'
if (-not (Test-Path $mstscPath)) { throw 'Remote Desktop Connection (mstsc.exe) was not found on this Windows computer.' }

$configDir  = Join-Path $env:LOCALAPPDATA 'Steelbyte\Proxmox-RDP-Clipboard'
$configPath = Join-Path $configDir 'targets.json'
$statePath  = Join-Path $configDir 'tunnel.json'
New-Item -ItemType Directory -Path $configDir -Force | Out-Null

# ---------- clean up a tunnel left behind by a launcher window that was closed with X ----------

if (Test-Path $statePath) {
    try {
        $old = Get-Content -Raw -Path $statePath | ConvertFrom-Json
        $proc = Get-Process -Id ([int]$old.Pid) -ErrorAction SilentlyContinue
        # Match on PID, name, AND start time so a reused PID never kills an unrelated process.
        $sameProcess = $false
        if ($proc -and $proc.ProcessName -eq 'ssh') {
            $delta = [math]::Abs($proc.StartTime.ToUniversalTime().Ticks - [int64]$old.StartTicksUtc)
            $sameProcess = ($delta -lt 20000000)   # within 2 seconds
        }
        if ($sameProcess) {
            Write-Host 'Closing an SSH tunnel left open by a previous session.' -ForegroundColor Yellow
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        }
        if ($old.RdpPath) { Remove-Item -Path ([string]$old.RdpPath) -Force -ErrorAction SilentlyContinue }
        if ($old.LogPath) { Remove-Item -Path ([string]$old.LogPath) -Force -ErrorAction SilentlyContinue }
    } catch { }
    Remove-Item -Path $statePath -Force -ErrorAction SilentlyContinue
}

# ---------- settings ----------

$config = [pscustomobject]@{ SshTarget = 'root@10.10.50.10'; GuestAddress = '' }
if (Test-Path $configPath) {
    try {
        $stored = Get-Content -Raw -Path $configPath | ConvertFrom-Json
        if ($stored.SshTarget)    { $config.SshTarget = [string]$stored.SshTarget }
        if ($stored.GuestAddress) { $config.GuestAddress = [string]$stored.GuestAddress }
    } catch {
        Write-Warning "Saved settings could not be read. I'll ask for them again."
    }
}

Write-Host ''
Write-Host 'Proxmox Windows VM clipboard session' -ForegroundColor Cyan
Write-Host 'Clipboard redirection is on (text, images, files). Drive and printer redirection are off.'
Write-Host 'No credentials will be saved.'
Write-Host ''

$guestAddress = Read-SettingValue -Prompt 'Windows VM IPv4 address or hostname' -DefaultValue $config.GuestAddress
if (-not (Test-HostOrIPv4 -Value $guestAddress)) {
    throw 'Enter a full IPv4 address (four numbers, such as 10.10.50.150) or a DNS hostname for the Windows VM.'
}
$config.GuestAddress = $guestAddress

# ---------- choose direct or tunnel ----------

$useTunnel = $true
if (-not $ForceTunnel) {
    Write-Host "Checking whether this desktop can reach Remote Desktop on $guestAddress directly..."
    if (Test-RdpServer -HostName $guestAddress -Port 3389 -TimeoutMs 2000) {
        $useTunnel = $false
        Write-Host 'Direct connection available. No SSH tunnel needed.' -ForegroundColor Green
    } else {
        Write-Host 'No direct path (firewall rule, VM off, or RDP off). Using the SSH tunnel through Proxmox.' -ForegroundColor Yellow
    }
}

$sshProcess = $null
$sshLogPath = $null
$rdpPath    = $null

try {
    if ($useTunnel) {
        $sshCommand = Get-Command 'ssh.exe' -ErrorAction SilentlyContinue
        if (-not $sshCommand) {
            throw 'Windows OpenSSH Client (ssh.exe) was not found. Install the Windows optional feature OpenSSH Client, then run this launcher again.'
        }

        $sshTarget = Read-SettingValue -Prompt 'Proxmox SSH login (user@host)' -DefaultValue $config.SshTarget
        if ($sshTarget -notmatch '^[^\s@]+@[A-Za-z0-9.-]+$') {
            throw 'Enter a Proxmox SSH login in user@host form, such as root@10.10.50.10.'
        }
        $config.SshTarget = $sshTarget
        $config | ConvertTo-Json | Set-Content -Path $configPath -Encoding UTF8

        $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $listener.Start()
        $localPort = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
        $listener.Stop()

        # -E sends ssh's own error messages to a log file so they survive after the
        # SSH window closes. Password and host-key prompts still appear in the window.
        $sshLogPath = Join-Path $env:TEMP "Steelbyte-Proxmox-Clipboard-ssh-${localPort}.log"
        Remove-Item -Path $sshLogPath -Force -ErrorAction SilentlyContinue
        $sshArgs = @(
            '-N',
            '-L', "127.0.0.1:${localPort}:${guestAddress}:3389",
            '-o', 'ExitOnForwardFailure=yes',
            '-o', 'ServerAliveInterval=30',
            '-o', 'ServerAliveCountMax=3',
            '-E', $sshLogPath,
            $sshTarget
        )

        Write-Host ''
        Write-Host 'A separate SSH window will open. Enter the Proxmox SSH password there if prompted.' -ForegroundColor Yellow
        Write-Host 'Accept the Proxmox host-key prompt only if the fingerprint matches the one you expect.'
        $sshProcess = Start-Process -FilePath $sshCommand.Source -ArgumentList $sshArgs -PassThru -WindowStyle Normal

        $rdpPath = Join-Path $env:TEMP "Steelbyte-Proxmox-Clipboard-${localPort}.rdp"
        [pscustomobject]@{
            Pid       = $sshProcess.Id
            StartTicksUtc = [int64](Get-Process -Id $sshProcess.Id).StartTime.ToUniversalTime().Ticks
            RdpPath   = $rdpPath
            LogPath   = $sshLogPath
        } | ConvertTo-Json | Set-Content -Path $statePath -Encoding UTF8

        $deadline = (Get-Date).AddSeconds(90)
        $ready = $false
        while ((Get-Date) -lt $deadline) {
            if ($sshProcess.HasExited) { break }
            if (Test-TcpPort -HostName '127.0.0.1' -Port $localPort) { $ready = $true; break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $ready) {
            $detail = ''
            if (Test-Path $sshLogPath) { $detail = (Get-Content -Path $sshLogPath -ErrorAction SilentlyContinue | Select-Object -Last 5) -join [Environment]::NewLine }
            if ($sshProcess.HasExited) {
                if ($detail) { throw "SSH exited before the tunnel opened. SSH said:$([Environment]::NewLine)$detail" }
                throw 'SSH exited before the tunnel opened (wrong password, rejected host key, or forwarding not allowed).'
            }
            throw 'The SSH tunnel did not open within 90 seconds. Check that the Proxmox host is up and reachable.'
        }

        Write-Host 'SSH tunnel is up. Checking that the VM answers Remote Desktop through it...'
        if (-not (Test-RdpServer -HostName '127.0.0.1' -Port $localPort -TimeoutMs 10000)) {
            throw "The tunnel is up, but nothing answered Remote Desktop at ${guestAddress}:3389 from the Proxmox host. Check that the VM is running, Remote Desktop is turned on in the VM, and the IP address is correct."
        }
        $fullAddress = "127.0.0.1:${localPort}"
    } else {
        $config | ConvertTo-Json | Set-Content -Path $configPath -Encoding UTF8
        $rdpPath = Join-Path $env:TEMP 'Steelbyte-Proxmox-Clipboard-direct.rdp'
        $fullAddress = $guestAddress
    }

    # authentication level 2 = warn about the VM's self-signed certificate and let you
    # continue. Level 1 would refuse, because the certificate is self-signed and, in
    # tunnel mode, issued to the VM's name rather than 127.0.0.1.
    $rdpContents = @(
        "full address:s:$fullAddress",
        'screen mode id:i:2',
        'prompt for credentials:i:1',
        'authentication level:i:2',
        'enablecredsspsupport:i:1',
        'redirectclipboard:i:1',
        'redirectdrives:i:0',
        'redirectprinters:i:0',
        'redirectcomports:i:0',
        'redirectsmartcards:i:0',
        'redirectposdevices:i:0'
    )
    Set-Content -Path $rdpPath -Value $rdpContents -Encoding ASCII

    Write-Host ''
    Write-Host 'Starting Remote Desktop. Sign in with the Windows VM account.' -ForegroundColor Green
    Write-Host 'Your VM lockout policy applies: a few wrong passwords here will lock the VM account.'
    Write-Host 'Copy and paste normally with Ctrl+C and Ctrl+V in either direction.'
    $started = Get-Date
    $rdpProcess = Start-Process -FilePath $mstscPath -ArgumentList "`"$rdpPath`"" -PassThru
    $rdpProcess.WaitForExit()

    # Safety net: if Remote Desktop handed off and exited right away, do not tear the
    # tunnel down under a live session; wait for the user instead.
    if ($useTunnel -and ((Get-Date) - $started).TotalSeconds -lt 10) {
        [void](Read-Host 'Press Enter after closing the Remote Desktop window')
    }
}
finally {
    Stop-TunnelProcess -Process $sshProcess
    if ($rdpPath)    { Remove-Item -Path $rdpPath -Force -ErrorAction SilentlyContinue }
    if ($sshLogPath) { Remove-Item -Path $sshLogPath -Force -ErrorAction SilentlyContinue }
    Remove-Item -Path $statePath -Force -ErrorAction SilentlyContinue
}

Write-Host 'Clipboard session closed.' -ForegroundColor Green

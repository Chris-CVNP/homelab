# Runbook: VM 101 Remote Desktop with Two-Way Clipboard

## Purpose and Scope

This runbook rebuilds, verifies, and rolls back Remote Desktop access to VM 101 (CVNP1606-LAB-Win11, 10.10.50.102) from the office desktop (10.10.65.11). The session passes the clipboard in both directions. Access is restricted so that only the desktop can open a session, and the VM cannot open connections back to the desktop.

The build record, troubleshooting history, and sources are in README.md in this folder.

## Current Configuration

| Machine | Setting | Value |
|---|---|---|
| VM 101 | Remote Desktop (fDenyTSConnections) | 0 (on) |
| VM 101 | NLA required (RDP-Tcp UserAuthentication) | 0 (off, accepted risk) |
| VM 101 | Remote Desktop firewall rules (User Mode TCP-In, User Mode UDP-In, Shadow TCP-In) | Enabled, remote address 10.10.65.11 only |
| VM 101 | Remote Desktop Users group | AzureAD\[account UPN] |
| VM 101 | PKU2U AllowOnlineID | 1 (was not set) |
| Desktop | PKU2U AllowOnlineID | 1 (was not set) |
| Desktop | Desktop icon | CVNP1606 Win11 VM.rdp |
| Desktop | Launcher (fallback, see Known Limitations) | C:\Tools\Proxmox-RDP-Clipboard |

Settings in the desktop icon (.rdp file):

```
full address:s:10.10.50.102
screen mode id:i:2
authentication level:i:2
enablecredsspsupport:i:0
redirectclipboard:i:1
redirectdrives:i:0
redirectprinters:i:0
redirectcomports:i:0
redirectsmartcards:i:0
redirectposdevices:i:0
```

## Prerequisites

- VM 101 running Windows 11 Enterprise (Windows Home cannot host RDP sessions).
- The desktop at static address 10.10.65.11.
- pfSense permitting TCP and UDP **** from 10.10.65.11 to 10.10.50.102.
- An elevated PowerShell window on each machine (Start, type PowerShell, right-click, Run as administrator).
- For the VM block, use the Proxmox console. RDP is not available until the block has run.

## Daily Use

1. On the desktop, double-click CVNP1606 Win11 VM.
2. The Remote Desktop window shows the VM's Windows sign-in screen. Sign in the same way as at the Proxmox console.
3. Copy and paste with Ctrl+C and Ctrl+V in either direction.
4. Do not copy passwords or keys on the desktop while a session is open, because the session can read the desktop clipboard.
5. Close the Remote Desktop window when finished.

## Rebuild Procedure

### Step 1. VM 101 (Proxmox console, elevated PowerShell)

Replace [account UPN] with the VM sign-in account before running. The block stops at the first error.

```
& {
$ErrorActionPreference = 'Stop'
$desktopIp = '10.10.65.11'
$rdpMember = 'AzureAD\[account UPN]'
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Not elevated. Use Run as administrator.' }
$ts  = 'HKLM:\System\CurrentControlSet\Control\Terminal Server'
$rdp = 'HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
$pk  = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\pku2u'
Set-ItemProperty -Path $ts -Name 'fDenyTSConnections' -Value 0
Set-ItemProperty -Path $rdp -Name 'UserAuthentication' -Value 0
New-Item -Path $pk -Force | Out-Null
New-ItemProperty -Path $pk -Name 'AllowOnlineID' -PropertyType DWord -Value 1 -Force | Out-Null
Enable-NetFirewallRule -DisplayGroup 'Remote Desktop'
Set-NetFirewallRule -DisplayGroup 'Remote Desktop' -RemoteAddress $desktopIp
Set-Service -Name TermService -StartupType Manual
Start-Service -Name TermService
$ErrorActionPreference = 'Continue'
net localgroup 'Remote Desktop Users' /add $rdpMember *> $null
$rc = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
if ($rc -ne 0 -and $rc -ne 1378) { throw "Adding $rdpMember to Remote Desktop Users failed (exit $rc)." }
Start-Sleep -Seconds 2
Write-Host "`n===== VERIFY =====" -ForegroundColor Cyan
"RDP on (expect 0):              " + (Get-ItemProperty $ts).fDenyTSConnections
"NLA required (expect 0):        " + (Get-ItemProperty $rdp).UserAuthentication
"PKU2U AllowOnlineID (expect 1): " + (Get-ItemProperty $pk).AllowOnlineID
"Listening on TCP ****:          " + [bool](Get-NetTCPConnection -LocalPort **** -State Listen -ErrorAction SilentlyContinue)
"RDP group add (0 or 1378):      $rc"
Get-NetFirewallRule -DisplayGroup 'Remote Desktop' | ForEach-Object { "{0,-38} Enabled={1,-5} Allowed from={2}" -f $_.DisplayName, $_.Enabled, (($_ | Get-NetFirewallAddressFilter).RemoteAddress -join ',') }
"Other enabled inbound rules allowing TCP **** (expect none):"
Get-NetFirewallPortFilter | Where-Object { $_.Protocol -eq 'TCP' -and @($_.LocalPort) -contains '****' } | Get-NetFirewallRule | Where-Object { $_.Direction -eq 'Inbound' -and $_.Action -eq 'Allow' -and $_.Enabled -eq 'True' -and $_.DisplayGroup -ne 'Remote Desktop' } | ForEach-Object { '  ' + $_.DisplayName }
}
```

Expected: RDP on 0, NLA required 0, PKU2U 1, Listening True, group add 0 or 1378, all three rules Enabled=True with Allowed from=10.10.65.11, and nothing listed under other rules.

### Step 2. Desktop (elevated PowerShell)

```
& {
$ErrorActionPreference = 'Stop'
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Not elevated. Use Run as administrator.' }
$pk = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\pku2u'
New-Item -Path $pk -Force | Out-Null
New-ItemProperty -Path $pk -Name 'AllowOnlineID' -PropertyType DWord -Value 1 -Force | Out-Null
$rdpFile = Join-Path ([Environment]::GetFolderPath('Desktop')) 'CVNP1606 Win11 VM.rdp'
$lines = @(
    'full address:s:10.10.50.102',
    'screen mode id:i:2',
    'authentication level:i:2',
    'enablecredsspsupport:i:0',
    'redirectclipboard:i:1',
    'redirectdrives:i:0',
    'redirectprinters:i:0',
    'redirectcomports:i:0',
    'redirectsmartcards:i:0',
    'redirectposdevices:i:0'
)
Set-Content -Path $rdpFile -Value $lines -Encoding ASCII
Write-Host "`n===== VERIFY =====" -ForegroundColor Cyan
"PKU2U AllowOnlineID (expect 1): " + (Get-ItemProperty $pk).AllowOnlineID
"Icon created:                   " + (Test-Path $rdpFile)
"Clipboard on:                   " + [bool](Select-String -Path $rdpFile -SimpleMatch 'redirectclipboard:i:1' -Quiet)
"Direct RDP to 10.10.50.102:     " + (Test-NetConnection -ComputerName 10.10.50.102 -Port **** -InformationLevel Quiet -WarningAction SilentlyContinue)
}
```

Expected: PKU2U 1, and the other three lines True.

Step 1 and Step 2 are combined versions of the commands run individually during the build (README.md, Steps 2 through 9). Each command was verified during the build. The combined blocks as written have not been run as single blocks.

## Verification

Each test passes only when it produces the expected result. Record each one as a GLPI item.

Test 1, session and clipboard (desktop): open the icon, sign in, then copy this line on the desktop and paste it into PowerShell inside the session.

```
Write-Host "Clipboard test OK - pasted into $env:COMPUTERNAME as $(whoami) at $(Get-Date -Format 'HH:mm:ss')" -ForegroundColor Green
```

Pass: a green line naming the VM's host name. Then copy that line from the session and paste it on the desktop.

Test 2, other hosts refused (Proxmox host shell):

```
timeout 3 bash -c '</dev/tcp/10.10.50.102/****' && echo "OPEN - not blocked" || echo "BLOCKED - expected"
```

Pass: BLOCKED - expected

Test 3, VM cannot reach the desktop (VM 101, PowerShell inside the session):

```
& {
$desk = Get-NetTCPConnection -LocalPort **** -State Established -ErrorAction SilentlyContinue | Select-Object -ExpandProperty RemoteAddress -Unique | Select-Object -First 1
if (-not $desk) { throw 'Run this inside the Remote Desktop session.' }
"Testing from VM to desktop $desk"
foreach ($p in @(@{P=****;N='Remote Desktop'}, @{P=445;N='File sharing (SMB)'}, @{P=5985;N='PowerShell remoting (WinRM)'}, @{P=22;N='SSH'}, @{P=135;N='RPC'})) {
    $ok = Test-NetConnection -ComputerName $desk -Port $p.P -InformationLevel Quiet -WarningAction SilentlyContinue
    "{0,-30} port {1,-5} {2}" -f $p.N, $p.P, $(if ($ok) { 'REACHABLE' } else { 'blocked' })
}
}
```

Pass: blocked on all five ports.

Last verified: 2026-09-29, all three tests passed.

## Rollback

### Restore NLA and open the firewall scope (VM 101, elevated PowerShell)

Turning NLA back on stops the desktop icon from working, because the icon relies on signing in at the VM's own screen.

```
& {
Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name 'UserAuthentication' -Value 1
Set-NetFirewallRule -DisplayGroup 'Remote Desktop' -RemoteAddress Any
"NLA required (expect 1): " + (Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp').UserAuthentication
Get-NetFirewallRule -DisplayGroup 'Remote Desktop' | ForEach-Object { "{0,-38} Allowed from={1}" -f $_.DisplayName, (($_ | Get-NetFirewallAddressFilter).RemoteAddress -join ',') }
}
```

### Remove Remote Desktop completely (VM 101, elevated PowerShell)

Replace [account UPN] before running.

```
& {
$ts = 'HKLM:\System\CurrentControlSet\Control\Terminal Server'
Set-ItemProperty -Path $ts -Name 'fDenyTSConnections' -Value 1
Set-ItemProperty -Path "$ts\WinStations\RDP-Tcp" -Name 'UserAuthentication' -Value 1
Set-NetFirewallRule -DisplayGroup 'Remote Desktop' -RemoteAddress Any
Disable-NetFirewallRule -DisplayGroup 'Remote Desktop'
net localgroup 'Remote Desktop Users' /delete 'AzureAD\[account UPN]' *> $null
Remove-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\pku2u' -Name 'AllowOnlineID' -ErrorAction SilentlyContinue
"RDP off (expect 1): " + (Get-ItemProperty $ts).fDenyTSConnections
Get-NetFirewallRule -DisplayGroup 'Remote Desktop' | Select-Object DisplayName, Enabled | Format-Table -AutoSize
}
```

### Remove from the desktop (desktop, elevated PowerShell)

```
& {
Remove-Item -Path (Join-Path ([Environment]::GetFolderPath('Desktop')) 'CVNP1606 Win11 VM.rdp') -Force -ErrorAction SilentlyContinue
Remove-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\pku2u' -Name 'AllowOnlineID' -ErrorAction SilentlyContinue
"Icon gone:        " + (-not (Test-Path (Join-Path ([Environment]::GetFolderPath('Desktop')) 'CVNP1606 Win11 VM.rdp')))
"PKU2U value gone: " + ($null -eq (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\pku2u' -Name 'AllowOnlineID' -ErrorAction SilentlyContinue))
}
```

Removing AllowOnlineID returns PKU2U to the Windows default for that machine.

## Known Limitations and Open Items

- The SSH tunnel fallback in the launcher no longer works. Tunnel traffic reaches the VM from the Proxmox host address, which the firewall scope now refuses (verified by Test 2). The desktop icon is the supported path. To use the tunnel, the Proxmox host address would have to be added to the scope, which widens access.
- NLA is off (accepted risk). Compensating control: the firewall scope limited to 10.10.65.11, verified by Test 2. Rerun Test 2 after any firewall change on VM 101.
- If the desktop address ever changes from 10.10.65.11, RDP is refused. Update the scope from the Proxmox console with the Step 1 block and the new address.
- VM 101 at 10.10.50.102 is inside the VLAN 50 DHCP pool (.101 to .200). A lease change breaks the icon. Open item: create a pfSense static DHCP mapping for VM 101.
- PKU2U AllowOnlineID was set on both machines while troubleshooting. The final working method (NLA off with enablecredsspsupport:i:0) was not tested without it, so it is kept as part of the verified configuration.
- Test 3 covers five common remote-access ports and is not a full port scan.

Drafted with AI assistance from my own migration work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the migration README for details on how AI was used during this project.

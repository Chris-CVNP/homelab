# VM 101 Remote Desktop with Two-Way Clipboard

GLPI Ticket: to be created (Change)
Date completed: 2026-09-29
Systems: VM 101 (CVNP1606-LAB-Win11, Windows 11 Enterprise Evaluation 25H2, 10.10.50.102, VLAN 50) and the office desktop (10.10.65.11, static, VLAN 65)

## Objectives

1. Replace the Proxmox noVNC console for daily use of VM 101 with a Remote Desktop (RDP) session that passes the clipboard in both directions (text, images, and files) without the noVNC clipboard panel or SPICE.
2. Review and test the proposed launcher script before using it, including a simulated run to find traps, crashes, and failure paths.
3. Give the desktop a single icon that opens the session.
4. Limit the exposure the change creates: only the desktop may open an RDP session to the VM, and the VM must not be able to open connections back to the desktop.
5. Verify every control with a test whose expected result is a failure or a refusal.

## Tools Used

- Windows Remote Desktop Connection (mstsc.exe) on the desktop
- Windows PowerShell 5.1 (desktop and VM 101)
- Windows Defender Firewall with Advanced Security (NetSecurity PowerShell module)
- Windows Security event log, Event ID 4625 (failed logon)
- dsregcmd /status (device join state)
- Proxmox VE host shell (bash /dev/tcp port test)
- PowerShell 7.4 and OpenSSH on Linux, used only to simulate and test the launcher script before deployment

## Steps

### Step 1. Review and simulate the launcher

The original launcher opened RDP through an SSH local forward on the Proxmox host. It was tested on Linux against a real sshd, a fake RDP listener on port ****, and a stub RDP client, with one Windows-only parameter (Start-Process -WindowStyle) removed for the test run.

Findings that led to a rewritten version (v2):

- authentication level:i:1 in the generated .rdp file refuses the connection when the server certificate cannot be verified. VM 101 uses a self-signed certificate, and in tunnel mode the address is 127.0.0.1, so the connection would be refused. Changed to authentication level:i:2 (warn and allow).
- The readiness check only proved the local end of the tunnel was open, so the script launched RDP even when the VM was off. v2 sends a real RDP connection request (X.224) and requires a connection confirm.
- Closing the launcher with the X button left the SSH tunnel running and the .rdp file in the temp folder. v2 records the tunnel process and closes it on the next run.
- Address typos such as 10.10.50 were accepted and silently read as 10.10.0.50. v2 accepts only full dotted-quad IPv4 addresses or DNS names.
- SSH errors disappeared with the SSH window. v2 writes them to a log and shows them in the launcher.

v2 also connects directly when the desktop can reach TCP **** on the VM and uses the tunnel only as a fallback. All seven simulated scenarios passed after one bug found by the simulation was fixed (see Troubleshooting Note 1).

Status: Complete

### Step 2. Enable Remote Desktop on VM 101 (VM 101, elevated PowerShell)

```
$ErrorActionPreference = 'Stop'
$rdpUser = '[account]'
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Not elevated. Close this window and use Run as administrator.' }
Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name 'fDenyTSConnections' -Value 0
Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name 'UserAuthentication' -Value 1
Enable-NetFirewallRule -DisplayGroup 'Remote Desktop'
Set-Service -Name TermService -StartupType Manual
Start-Service -Name TermService
$isAdmin = $false; $isRdp = $false
try { $isAdmin = [bool](Get-LocalGroupMember -Group 'Administrators' | Where-Object { $_.Name -like "*\$rdpUser" }) } catch { Write-Warning "Could not list Administrators: $($_.Exception.Message)" }
try { $isRdp = [bool](Get-LocalGroupMember -Group 'Remote Desktop Users' | Where-Object { $_.Name -like "*\$rdpUser" }) } catch { }
if (-not $isAdmin -and -not $isRdp) { Add-LocalGroupMember -Group 'Remote Desktop Users' -Member $rdpUser; $isRdp = $true; Write-Host "Added $rdpUser to Remote Desktop Users." }
Start-Sleep -Seconds 2
Write-Host "`n===== VERIFY =====" -ForegroundColor Cyan
"RDP enabled (fDenyTSConnections=0): " + ((Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server').fDenyTSConnections -eq 0)
"NLA required (UserAuthentication=1): " + ((Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp').UserAuthentication -eq 1)
"TermService status:                  " + (Get-Service TermService).Status
"Listening on TCP ****:               " + [bool](Get-NetTCPConnection -LocalPort **** -State Listen -ErrorAction SilentlyContinue)
"$rdpUser is Administrator:           $isAdmin"
"$rdpUser in Remote Desktop Users:    $isRdp"
Get-NetFirewallRule -DisplayGroup 'Remote Desktop' | Select-Object DisplayName, Enabled, Profile | Format-Table -AutoSize
```

Expected output includes: the three Remote Desktop rules (User Mode TCP-In, User Mode UDP-In, Shadow TCP-In) with Enabled True.

Status: Complete. All three rules reported True.

### Step 3. Install the launcher on the desktop (desktop, PowerShell)

The v2 zip was extracted to C:\Tools\Proxmox-RDP-Clipboard. The desktop's Downloads folder is on the D: drive.

```
& {
$ErrorActionPreference = 'Stop'
$zip    = 'D:\Users\[user]\Downloads\Proxmox-RDP-Clipboard-v2.zip'
$dest   = 'C:\Tools'
$folder = Join-Path $dest 'Proxmox-RDP-Clipboard'
$expected = @{
  'Proxmox-RDP-Clipboard.ps1'     = '9F55259EF7A620F615B9CF709D290F17AAD3DE0310A11B312A3B2CEB54E8185B'
  'Run-Proxmox-RDP-Clipboard.cmd' = '735C164E144D223F3B415B85D3FC31CC3808627E0D4A55820EE4660398551D15'
  'README.txt'                    = '6F339A0CA97333885413AFBA3E45BE14978EBBEF8F8102A883F26D7E49C44403'
}
if (-not (Test-Path $zip)) { throw "Not found: $zip" }
Unblock-File -Path $zip
New-Item -ItemType Directory -Path $dest -Force | Out-Null
Expand-Archive -Path $zip -DestinationPath $dest -Force
Get-ChildItem -Path $folder | Unblock-File
Write-Host "`n===== VERIFY =====" -ForegroundColor Cyan
foreach ($name in $expected.Keys) {
    $p = Join-Path $folder $name
    "{0,-32} hash match: {1}" -f $name, ((Test-Path $p) -and (Get-FileHash -Algorithm SHA256 -Path $p).Hash -eq $expected[$name])
}
}
```

Expected output includes: hash match: True for all three files.

Status: Complete. The launcher ran from C:\Tools\Proxmox-RDP-Clipboard and detected a direct path to 10.10.50.102. The hash output was not captured.

### Step 4. Allow the VM sign-in account to use Remote Desktop (VM 101, elevated PowerShell)

```
& {
net localgroup "Remote Desktop Users" /add "AzureAD\[account UPN]"
Clear-Host
"Add result exit code: $LASTEXITCODE  (0 = added, 1378 = already a member)"
"RDP group members:"
net localgroup "Remote Desktop Users" | Select-Object -Skip 6 | Where-Object { $_ -and $_ -notmatch 'command completed' }
}
```

Expected output includes: exit code 0, and the account listed under Remote Desktop Users.

Status: Complete. Exit code 0; the account was listed.

### Step 5. Set PKU2U AllowOnlineID on both machines (desktop and VM 101, elevated PowerShell)

```
& {
$k = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\pku2u'
$before = (Get-ItemProperty -Path $k -Name AllowOnlineID -ErrorAction SilentlyContinue).AllowOnlineID
if ($before -ne 1) { New-Item -Path $k -Force | Out-Null; New-ItemProperty -Path $k -Name AllowOnlineID -PropertyType DWord -Value 1 -Force | Out-Null }
"PKU2U AllowOnlineID before: $(if ($null -eq $before) { 'not set (default)' } else { $before })   now: $((Get-ItemProperty -Path $k).AllowOnlineID)"
}
```

Expected output includes: now: 1

The desktop version added an elevation check at the top. The VM version also printed the most recent Event ID 4625 entries, which are used in Troubleshooting Note 4.

Status: Complete on both machines. Both reported "before: not set (default), now: 1". See Troubleshooting Note 4 for why this step alone did not resolve sign-in.

### Step 6. Turn off the NLA requirement on VM 101 (VM 101, elevated PowerShell)

```
& {
Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name 'UserAuthentication' -Value 0
Clear-Host
"NLA required now (0 = off): $((Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp').UserAuthentication)"
}
```

Expected output includes: NLA required now (0 = off): 0

Status: Complete. Confirmed by the successful sign-in at the VM's own Windows sign-in screen in Step 8. This is an accepted risk with a compensating control (Step 9).

### Step 7. Switch the launcher to sign-in at the VM's own screen (desktop, PowerShell)

```
& {
$ErrorActionPreference = 'Stop'
$f = 'C:\Tools\Proxmox-RDP-Clipboard\Proxmox-RDP-Clipboard.ps1'
Copy-Item -Path $f -Destination "$f.bak" -Force
$t = [IO.File]::ReadAllText($f)
$t = $t.Replace("'enablecredsspsupport:i:1',", "'enablecredsspsupport:i:0',").Replace("        'prompt for credentials:i:1',`r`n", "")
[IO.File]::WriteAllText($f, $t, (New-Object Text.ASCIIEncoding))
"CredSSP set to 0:        " + [bool](Select-String -Path $f -SimpleMatch "'enablecredsspsupport:i:0'" -Quiet)
"Auth level still 2:      " + [bool](Select-String -Path $f -SimpleMatch "'authentication level:i:2'" -Quiet)
"Credential prompt gone:  " + (-not (Select-String -Path $f -SimpleMatch "prompt for credentials" -Quiet))
}
```

Expected output includes: three lines ending in True.

Status: Complete. The edit was tested on a copy before use: exactly two lines changed and the script still parsed with zero errors.

### Step 8. Create the desktop icon (desktop, PowerShell)

```
& {
$ErrorActionPreference = 'Stop'
$desk = [Environment]::GetFolderPath('Desktop')
$rdp  = Join-Path $desk 'CVNP1606 Win11 VM.rdp'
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
Set-Content -Path $rdp -Value $lines -Encoding ASCII
$old = Join-Path $desk 'Proxmox RDP Clipboard.lnk'
if (Test-Path $old) { Remove-Item -Path $old -Force }
"Icon created:        " + (Test-Path $rdp) + "  ($rdp)"
"Clipboard on:        " + [bool](Select-String -Path $rdp -SimpleMatch 'redirectclipboard:i:1' -Quiet)
"Old shortcut gone:   " + (-not (Test-Path $old))
}
```

Expected output includes: Icon created: True, Clipboard on: True, Old shortcut gone: True

Status: Complete. All three True.

Clipboard test, copied on the desktop and pasted into PowerShell inside the RDP session:

```
Write-Host "Clipboard test OK - pasted into $env:COMPUTERNAME as $(whoami) at $(Get-Date -Format 'HH:mm:ss')" -ForegroundColor Green
```

Expected output includes: Clipboard test OK - pasted into [VM hostname]

Status: Complete. The command ran inside the VM, and its output was copied back out to the desktop, proving both directions.

### Step 9. Restrict RDP on VM 101 to the desktop only (VM 101, elevated PowerShell inside the RDP session)

The block reads the desktop's address from the live RDP connection, so the allowed source is taken from the machine rather than typed.

```
& {
$ErrorActionPreference = 'Stop'
$client = Get-NetTCPConnection -LocalPort **** -State Established -ErrorAction SilentlyContinue | Select-Object -ExpandProperty RemoteAddress -Unique | Where-Object { $_ -notmatch '^(127\.|::1)' }
if (-not $client) { throw 'No active Remote Desktop connection found. Run this inside the Remote Desktop session.' }
if (@($client).Count -gt 1) { throw "More than one RDP client connected: $($client -join ', '). Disconnect the others first." }
Set-NetFirewallRule -DisplayGroup 'Remote Desktop' -RemoteAddress $client
"Allowed RDP source now: $client"
Get-NetFirewallRule -DisplayGroup 'Remote Desktop' | ForEach-Object { "{0,-38} Enabled={1,-5} Allowed from={2}" -f $_.DisplayName, $_.Enabled, (($_ | Get-NetFirewallAddressFilter).RemoteAddress -join ',') }
"Other enabled inbound rules allowing TCP **** (should be none):"
Get-NetFirewallPortFilter | Where-Object { $_.Protocol -eq 'TCP' -and @($_.LocalPort) -contains '****' } | Get-NetFirewallRule | Where-Object { $_.Direction -eq 'Inbound' -and $_.Action -eq 'Allow' -and $_.Enabled -eq 'True' -and $_.DisplayGroup -ne 'Remote Desktop' } | ForEach-Object { '  ' + $_.DisplayName }
}
```

Expected output includes: Allowed RDP source now: 10.10.65.11, all three rules showing Allowed from=10.10.65.11, and nothing listed under other rules.

Status: Complete. Output matched exactly.

### Step 10. Verify other hosts are refused (Proxmox host shell)

The Proxmox host is on the same VLAN as VM 101, so pfSense is not in the path and this tests the VM firewall by itself.

```
timeout 3 bash -c '</dev/tcp/10.10.50.102/****' && echo "OPEN - not blocked" || echo "BLOCKED - expected"
```

Expected output includes: BLOCKED - expected

Status: Complete. Returned BLOCKED - expected.

### Step 11. Verify the VM cannot open connections to the desktop (VM 101, PowerShell inside the RDP session)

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

Expected output includes: blocked on all five ports.

Status: Complete. Ports ****, 445, 5985, 22, and 135 all returned blocked. This covers the common remote-access ports; it is not a full port scan.

## Troubleshooting Notes

1. Incorrect command: the v2 launcher's leftover-tunnel cleanup compared a stored start time string with the running process's start time.
   Root Cause: PowerShell 7 ConvertFrom-Json converts ISO 8601 strings back into DateTime objects, so the stored value no longer matched as a string, and the leftover tunnel was never closed. Found during simulation, before deployment.
   Resolution: stored the start time as UTC ticks (an integer) and compared with a 2-second tolerance, which behaves the same in PowerShell 5.1 and 7.
   Result: the simulated "launcher closed with X" scenario closed the leftover tunnel and removed its temp files on the next run.

2. Incorrect command: Enable-NetFirewallRule -DisplayGroup "Remote Desktop" (VM 101), and later a registry write to HKLM on the desktop.
   Root Cause: both were run in a PowerShell window that was not elevated, returning "Access is denied" (Windows System Error 5).
   Resolution: reran in PowerShell opened with Run as administrator. Later blocks include an elevation check that stops with a clear message instead of failing partway.
   Result: firewall rules enabled; registry value set.

3. Incorrect command: a zip search limited to $env:USERPROFILE\Downloads with an exact file name pattern, pasted as loose lines.
   Root Cause: the desktop's Downloads folder is on D:\Users\[user]\Downloads, not under $env:USERPROFILE on C:. Because the lines were pasted individually, the throw on "not found" did not stop the following lines.
   Resolution: used the exact path from the file's Properties window, and wrapped every multi-line block in & { } so an error stops the whole block.
   Result: launcher extracted to C:\Tools\Proxmox-RDP-Clipboard and ran.

4. Incorrect command: RDP sign-in as .\[account], then as AzureAD\[account UPN], with Network Level Authentication (NLA) on.
   Root Cause: Event ID 4625 on VM 101 recorded Status 0xC000006D, SubStatus 0xC0000064 (bad or misspelled user account), Logon Type 3, Authentication Package NTLM, for every attempt. On VM 101, Get-LocalUser found no account by the plain name, and dsregcmd /status reported AzureAdJoined: YES. Under NLA, the client authenticated with NTLM, and NTLM did not accept either name form. Setting PKU2U AllowOnlineID on both machines (Step 5) did not change the result.
   Resolution: turned off the NLA requirement on VM 101 (Step 6) and set enablecredsspsupport:i:0 with authentication level:i:2 in the .rdp settings (Step 7), so the RDP window shows the VM's own Windows sign-in screen and the account signs in there the same way it does at the console.
   Result: signed in successfully; clipboard test passed in both directions.

5. Incorrect command: entered 10.10.5.102 at the launcher's address prompt instead of 10.10.50.102.
   Root Cause: typo. The direct check failed and the launcher fell back to the SSH tunnel prompt.
   Resolution: stopped with Ctrl+C before answering the SSH prompt (the address is only saved after that prompt), then reran and pressed Enter to accept the saved 10.10.50.102.
   Result: "Direct connection available" and a normal session.

## Accepted Risk

NLA is off on VM 101. Without NLA, any host that can reach TCP **** gets the Windows sign-in screen before authenticating, which increases exposure to pre-authentication attacks and sign-in-screen persistence techniques. Compensating control: the three Remote Desktop firewall rules accept only 10.10.65.11 (Step 9), verified by the refused connection from the Proxmox host (Step 10). The clipboard is shared in both directions while a session is open, so passwords and keys are not copied on the desktop during a session.

## Portfolio Card

Replaced console-only access to a Windows 11 lab VM with a Remote Desktop workflow that shares the clipboard in both directions. Before deployment, I simulated the proposed launcher on Linux to find its failure paths and rewrote it. I diagnosed sign-in failures from Windows Security Event 4625 status codes and the device join state. I then offset the one weakened control (NLA off) with a host firewall scope limited to a single static client, and verified both directions with tests that expected a refusal.

## AI Use Statement

AI assistance (Claude) was used to review the original launcher, build and run a Linux simulation of it, write the v2 launcher and the PowerShell blocks in this document, and research the sign-in and security settings against published sources. I ran every step on my own systems, and the Status lines record only results I observed in my own output. The two steps marked as confirmed indirectly (Steps 6 and 7) are verified by the successful sign-in rather than a captured output line.

## Sources

- Microsoft Learn: Authentication level RDP setting values. https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-server-2008-R2-and-2008/ff393709(v=ws.10)
- Microsoft Learn: Connect to remote Microsoft Entra joined device. https://learn.microsoft.com/en-us/windows/client-management/client-tools/connect-to-remote-aadj-pc
- Microsoft Learn: Event 4625, an account failed to log on. https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/event-4625
- Microsoft Learn: Understanding security warnings when opening RDP files. https://learn.microsoft.com/en-us/windows-server/remote/remote-desktop-services/remotepc/understanding-security-warnings
- Microsoft Learn: Set-NetFirewallRule. https://learn.microsoft.com/en-us/powershell/module/netsecurity/set-netfirewallrule
- Scott Hanselman: How to Remote Desktop into an Azure AD joined machine. https://www.hanselman.com/blog/how-to-remote-desktop-rdp-into-a-windows-10-azure-ad-joined-machine
- Mitch Garvis: RDP with AzureAD accounts. https://garvis.ca/2022/01/17/rdp-with-azuread-accounts/
- Jump Desktop: Connecting to computers joined to Azure AD. https://support.jumpdesktop.com/hc/en-us/articles/360028935711-RDP-Connecting-to-computers-via-RDP-that-are-joined-to-Azure-Active-Directory-AzureAD
- Tom's Notes: Remote Desktop to an Entra ID joined Windows Server. https://blog.kaniski.eu/2024/08/remote-desktop-connection-to-an-entra-id-joined-windows-server-with-entra-id-credentials-quick-and-dirty/
- Elastic Security: Network-Level Authentication (NLA) Disabled. https://www.elastic.co/guide/en/security/8.19/network-level-authentication-nla-disabled.html
- CalCom: Require NLA for remote connections. https://calcomsoftware.com/the-policy-expert-rds-require-user-authentication-for-remote-connections-by-using-network-level-authentication-nla/
- Caltech IMSS: Restricting Windows RDP to specific IP ranges. https://www.imss.caltech.edu/services/security/it-staff/restricting-windows-rdp-campus
- CalCom: RDS clipboard redirection. https://calcomsoftware.com/rds-clipboard-redirection/

## Files In This Folder

- README.md: this document
- vm101-remote-desktop-runbook.md: rebuild, verification, and rollback procedure
- launcher/Proxmox-RDP-Clipboard.ps1: v2 launcher script (tunnel fallback; see the runbook for its current limitation)
- launcher/Run-Proxmox-RDP-Clipboard.cmd: double-click wrapper for the launcher
- launcher/README.txt: launcher usage notes

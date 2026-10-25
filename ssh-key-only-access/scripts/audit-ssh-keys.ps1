# ==============================================================================
# Script:   audit-ssh-keys.ps1
# Author:   SteelByte
# Date:     2026-10-08
# Runs on:  A Windows admin workstation (desktop or laptop), PowerShell
# Purpose:  Read-only. List this machine's SSH keys and test key-only login
#           to every homelab host. Never prompts: BatchMode makes SSH fail
#           instead of asking for a passphrase or password.
# Note:     Account names are masked for publication. Set them before use.
# ==============================================================================

# ---- Variables ----
$LinuxUser  = '********'      # the SSH login account on the Linux VMs
$SwitchUser = '**********'    # the SSH login account on the switch
$FwUser     = '*****'         # the SSH login account on the firewall
$Targets = [ordered]@{
  'R320 Proxmox host' = 'root@10.10.50.10'
  'VM 200 Jellyfin'   = "$LinuxUser@10.10.50.100"
  'VM 201 GLPI'       = "$LinuxUser@10.10.50.201"
  'VM 202 Wazuh'      = "$LinuxUser@10.10.50.202"
  'VM 102 Ubuntu lab' = "$LinuxUser@10.10.50.103"
  'pfSense'           = "$FwUser@10.10.60.1"
  'Switch'            = "$SwitchUser@10.10.20.2"
}

# ---- Inventory ----
"--- key files ---"
Get-ChildItem "$env:USERPROFILE\.ssh" -Force | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
"--- public key fingerprints ---"
Get-ChildItem "$env:USERPROFILE\.ssh\*.pub" -Force | ForEach-Object { ssh-keygen -lf $_.FullName }
"--- ssh config (host lines only) ---"
Select-String -Path "$env:USERPROFILE\.ssh\config" -Pattern '^\s*(Host|HostName|User|IdentityFile|Port)\s' -ErrorAction SilentlyContinue | ForEach-Object { $_.Line }
"--- ssh-agent ---"
(Get-Service ssh-agent -ErrorAction SilentlyContinue | Select-Object Status, StartType | Out-String).Trim()
ssh-add -l 2>&1 | ForEach-Object { "$_" }

# ---- Key-only login test, then the same login with the key withheld ----
"--- key login / login methods offered with the key withheld ---"
foreach ($n in $Targets.Keys) {
  $t = $Targets[$n]
  $k = & ssh -o BatchMode=yes -o PreferredAuthentications=publickey -o ConnectTimeout=6 $t "echo KEY-LOGIN-OK" 2>&1 | ForEach-Object { "$_" } | Select-Object -Last 1
  $p = & ssh -o BatchMode=yes -o PubkeyAuthentication=no -o ConnectTimeout=6 $t "exit" 2>&1 | ForEach-Object { "$_" } | Select-Object -Last 1
  "{0,-20} {1,-14} {2}" -f $n, $k, $p
}
"--- Done ---"

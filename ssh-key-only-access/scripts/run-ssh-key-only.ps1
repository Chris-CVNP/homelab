# ==============================================================================
# Script:   run-ssh-key-only.ps1
# Author:   SteelByte
# Date:     2026-10-08
# Runs on:  A Windows admin workstation that already has key login to each host
# Purpose:  Copy set-ssh-key-only.sh to each Linux host, run it as root, then
#           prove a new key login works (which is also the check-in that
#           cancels the script's automatic revert) and show which login
#           methods the host still offers with the key withheld.
# Note:     Account names and the local path are masked for publication.
# ==============================================================================

& {
  # ---- Variables ----
  $S = "D:\Users\*****\Downloads\set-ssh-key-only.sh"
  $Sum = "5ab3afc9c7d78bfc8436313df32c50c3b4248d3bf93203db3e61c2ccc485e721"
  $U = '********'
  if (-not (Test-Path $S)) { "ERROR: $S not found. Download it first."; return }
  $Check = "cd /tmp && echo '$Sum  set-ssh-key-only.sh' | sha256sum -c &&"
  $Hosts = @(
    @{ N = 'VM 202 Wazuh';      T = "$U@10.10.50.202"; Run = "$Check sudo bash /tmp/set-ssh-key-only.sh $U" },
    @{ N = 'VM 201 GLPI';       T = "$U@10.10.50.201"; Run = "$Check su -c 'bash /tmp/set-ssh-key-only.sh $U'" },
    @{ N = 'R320 Proxmox host'; T = 'root@10.10.50.10'; Run = "$Check bash /tmp/set-ssh-key-only.sh root" }
  )

  # ---- Run and test each host ----
  foreach ($h in $Hosts) {
    "===== $($h.N) ====="
    scp -q $S "$($h.T):/tmp/set-ssh-key-only.sh"
    ssh -t $h.T $h.Run
    $k = & ssh -o BatchMode=yes -o PreferredAuthentications=publickey -o ConnectTimeout=6 $h.T "touch /tmp/ssh-keyonly-confirmed && echo KEY-LOGIN-OK" 2>&1 | ForEach-Object { "$_" } | Select-Object -Last 1
    $p = & ssh -o BatchMode=yes -o PubkeyAuthentication=no -o ConnectTimeout=6 $h.T "exit" 2>&1 | ForEach-Object { "$_" } | Select-Object -Last 1
    "new key login:         $k"
    "with the key withheld: $p"
    if ($k -ne 'KEY-LOGIN-OK') { "STOPPED: key login was not confirmed on $($h.N). Its change reverts by itself within 3 minutes."; break }
  }
  "--- Done ---"
}

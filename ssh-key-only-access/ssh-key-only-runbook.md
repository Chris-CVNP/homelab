# SSH Key-Only Access Runbook

**Systems:** Proxmox host, VM 200, VM 201, VM 202, VM 102, pfSense firewall, core switch
**Workstations:** Windows desktop and Windows laptop
**Completed:** October 8, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Software version numbers, key fingerprints, key hashes, and the specific algorithms the switch requires are left out on purpose.

## Purpose

This runbook documents how SSH key login was verified from two admin workstations to every device that offers SSH, how each gap was fixed, and how password login was then turned off on the hosts that still accepted it. It is written so another technician could repeat the audit on a new workstation, or turn off password login on a new host, and prove the result at each step.

## Final State

Both workstations log in by key to all seven devices. Six of the seven offer public key as their only SSH login method. The switch accepts keys from both workstations and still accepts a password.

On the three hosts changed in this work, the setting lives in one drop-in file:

```
/etc/ssh/sshd_config.d/10-key-only.conf
```

```
PasswordAuthentication no
KbdInteractiveAuthentication no
```

The main sshd_config and the root login setting were not touched.

## Environment

| Host | Address | Login account | Privilege on the host |
|---|---|---|---|
| Proxmox host | 10.10.50.10 | root | root directly |
| VM 200 | 10.10.50.100 | ******** | sudo |
| VM 201 | 10.10.50.201 | ******** | no sudo, root through su |
| VM 202 | 10.10.50.202 | ******** | sudo |
| VM 102 | 10.10.50.103 | ******** | sudo |
| pfSense | 10.10.60.1 | ***** | administrator |
| Switch | 10.10.20.2 | ********** | privileged |

Each workstation runs the Windows ssh-agent service with its keys loaded, so the tests below run without asking for a passphrase.

Each step names the machine and the prompt it runs at. Status lines record only what was actually observed.

## The Two Tests Used Throughout

Key-only login, no prompts. It prints KEY-LOGIN-OK or one error line:

```powershell
ssh -o BatchMode=yes -o PreferredAuthentications=publickey -o ConnectTimeout=6 ********@10.10.50.202 "echo KEY-LOGIN-OK"
```

Login with the key withheld. It always fails, and the list in brackets is what the host still offers:

```powershell
ssh -o BatchMode=yes -o PubkeyAuthentication=no -o ConnectTimeout=6 ********@10.10.50.202 "exit"
```

How to read the results:

- `Permission denied (publickey).` with the key withheld means password login is off
- `Permission denied (publickey,password).` means the host still offers a password
- `Permission denied` on the key-only test means the host is known and reachable and the key is not authorized
- `Host key verification failed.` means this workstation has never connected to that host

## Phase 1: Audit the Workstation

### 1.1 Run the audit

Machine: the workstation being audited, PowerShell. The full script is scripts/audit-ssh-keys.ps1.

It lists the files in the SSH folder, the fingerprint of each public key, the host lines of the SSH config, the state of the ssh-agent, the keys the agent holds, and one result line per host.

Observed on the desktop: one key pair, an SSH config with one entry for the switch, the agent running with the key loaded, and four of seven hosts accepting the key.

Observed on the laptop: two key pairs, no file named config, a file named config.txt, the agent running with one of the two keys loaded, and two of seven hosts accepting the key.

Status: Observed on both.

Check the agent before trusting the results. The test cannot type a passphrase, so if the agent holds no key, every host reads as failed even where the key is authorized.

## Phase 2: Authorize a Workstation Key on a Linux Host

### 2.1 Append the key

Machine: the workstation, PowerShell. One line, because it prompts once for the host's password.

For a VM:

```powershell
Get-Content "$env:USERPROFILE\.ssh\id_ed25519.pub" | ssh ********@10.10.50.201 "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && echo key installed"
```

For the Proxmox host, without the permission change on the keys file:

```powershell
Get-Content "$env:USERPROFILE\.ssh\id_ed25519.pub" | ssh root@10.10.50.10 "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys && echo key installed"
```

Expected output includes: key installed.

Status: Observed for the desktop on the Proxmox host and VM 201, and for the laptop on the Proxmox host, VM 201, and VM 202.

The command must run on the workstation, because that is where the public key file is. On a first connection from a workstation that has never met the host, add `-o StrictHostKeyChecking=accept-new` after `ssh`, then do Phase 4.

### 2.2 Retest

Machine: the workstation, PowerShell.

```powershell
foreach ($t in 'root@10.10.50.10','********@10.10.50.201') { $o = & ssh -o BatchMode=yes -o PreferredAuthentications=publickey -o ConnectTimeout=6 $t "echo KEY-LOGIN-OK" 2>&1 | ForEach-Object { "$_" }; "{0,-26} {1}" -f $t, ($o | Select-Object -Last 1) }
```

Expected output includes: KEY-LOGIN-OK for each host.

Status: Observed on both workstations.

## Phase 3: Key Login on the Switch

The switch accepts one older key type for user logins, so each workstation uses a separate key for the switch only.

### 3.1 Create the key

Machine: the workstation, PowerShell. Set a passphrase when asked. The size shown is the one that was tested against this switch.

```powershell
ssh-keygen -t rsa -b 2048 -f "$env:USERPROFILE\.ssh\id_rsa_sw01" -C "workstation-sw01"
```

Status: Observed on both workstations.

### 3.2 Add the workstation's entry for the switch

Machine: the workstation. The SSH config needs an entry named sw01 with the switch's address and login account, the new key as its identity file, IdentitiesOnly set to yes so only that key is offered, and the options that allow the older algorithms the switch requires. Back up the config file first.

Status: Observed. The desktop already had the entry and gained the key lines. The laptop gained the whole entry. Both kept a dated backup of the config beside it.

### 3.3 Get the key hash

Machine: the workstation, PowerShell. The switch takes the MD5 fingerprint of the public key with the colons removed.

```powershell
(((ssh-keygen -l -E md5 -f "$env:USERPROFILE\.ssh\id_rsa_sw01.pub") -split ' ')[1] -replace '^MD5:','' -replace ':','').ToUpper()
```

Expected output includes: one line of 32 hexadecimal characters.

Status: Observed on both workstations.

### 3.4 Load the key into the agent

Machine: the workstation, PowerShell.

```powershell
ssh-add "$env:USERPROFILE\.ssh\id_rsa_sw01"
```

Expected output includes: Identity added.

Status: Observed on both workstations.

### 3.5 Authorize the key on the switch

Machine: the switch, at its privileged prompt. Password login is still on, so this cannot lock anyone out.

```
configure terminal
ip ssh pubkey-chain
username **********
key-hash ssh-rsa ********************************
end
```

Status: Observed for both keys. Entering the same hash twice is harmless.

### 3.6 Test from the workstation

Machine: the workstation, PowerShell.

```powershell
ssh -o BatchMode=yes -o PreferredAuthentications=publickey -o ConnectTimeout=6 sw01 "show clock"
```

Expected output includes: the switch's banner and its current time.

Status: Observed on both workstations.

### 3.7 Save and confirm

Machine: the workstation, PowerShell. Only after 3.6 shows the time.

```powershell
ssh -o BatchMode=yes sw01 "write memory"
```

Expected output includes: Building configuration and OK.

Status: Observed from both workstations.

After the second key is added, repeat 3.6 from the first workstation. Status: Observed. The desktop still logged in after the laptop's key was added, which shows the second key did not replace the first.

## Phase 4: Compare Host Fingerprints

When a workstation accepts a host on first contact, confirm it met the real machine by comparing against a workstation that already trusts that host.

Machine: both workstations, PowerShell. Run the same line on each and compare.

```powershell
foreach ($h in '10.10.50.201','10.10.50.202','10.10.20.2') { ssh-keygen -l -F $h }
```

Expected: every fingerprint a workstation holds for a host matches the other workstation's fingerprint of the same key type.

Status: Observed. The fingerprints matched for VM 201, VM 202, and the switch.

## Phase 5: A Key That Is Never Offered

If a host holds a key for the workstation and still refuses it, check whether the workstation is offering that key at all.

Machine: the laptop, PowerShell.

```powershell
Get-ChildItem "$env:USERPROFILE\.ssh" -Force | Select-Object Name, Length, LastWriteTime
```

Observed: no file named config, and a file named config.txt holding a correct entry for the firewall. SSH reads only a file named config.

Fix, which does nothing if a config file already exists:

```powershell
$d = "$env:USERPROFILE\.ssh"; if (Test-Path "$d\config") { "config already exists. Nothing changed." } else { Copy-Item "$d\config.txt" "$d\config"; "config created from config.txt" }
```

```powershell
ssh-add "$env:USERPROFILE\.ssh\id_ed25519_pfsense"
```

Test, using the entry's name:

```powershell
ssh -o BatchMode=yes -o PreferredAuthentications=publickey -o ConnectTimeout=6 pfsense "echo KEY-LOGIN-OK"
```

Status: Observed. KEY-LOGIN-OK.

## Phase 6: Turn Off Password Login

Do this only after every workstation that needs access has passed the key-only test for the host.

### 6.1 What the script does

scripts/set-ssh-key-only.sh runs as root on the host and takes the SSH login account as its argument. In order, it:

1. Stops unless key login is enabled, the login account has at least one authorized key, and the main sshd_config includes the drop-in folder
2. Exits with nothing to do if password login is already off
3. Writes the drop-in file
4. Tests the configuration with sshd -t, and removes the file if the test fails
5. Arms a three minute timer that removes the file and reloads SSH unless the file /tmp/ssh-keyonly-confirmed exists
6. Reloads SSH, which does not disconnect sessions already open
7. Reads back the effective settings with sshd -T, and undoes itself if they did not take effect

The check-in file is created by a new key login from a workstation. If nobody can log in by key, the file never appears and password login comes back by itself.

### 6.2 Run it on every host

Machine: a workstation that has key login to each host, PowerShell. The full script is scripts/run-ssh-key-only.ps1. For each host it copies the script, verifies its checksum, runs it as root, then performs the two tests.

It prompts for a password where the host needs one to become root: the login account's password for sudo on VM 202, and the root password for su on VM 201. The Proxmox host needs none.

Expected output for each host includes:

```
set-ssh-key-only.sh: OK
Wrote /etc/ssh/sshd_config.d/10-key-only.conf
Configuration test passed
Automatic revert armed for 180 seconds
SSH reloaded
After: passwordauthentication=no kbdinteractiveauthentication=no
new key login:         KEY-LOGIN-OK
with the key withheld: ... Permission denied (publickey).
```

Status: Partly observed. The output of this run was not captured. Later tests showed VM 202 and the Proxmox host offering public key only, after their three minute windows had passed. VM 201 was unchanged, see 6.3.

### 6.3 Run it on one host by hand

Machine: a workstation, PowerShell. One line: run the script, then check in and test straight away.

```powershell
ssh -t ********@10.10.50.201 "cd /tmp && echo '5ab3afc9c7d78bfc8436313df32c50c3b4248d3bf93203db3e61c2ccc485e721  set-ssh-key-only.sh' | sha256sum -c && su -c 'bash /tmp/set-ssh-key-only.sh ********'"; ssh -o BatchMode=yes -o PreferredAuthentications=publickey -o ConnectTimeout=6 ********@10.10.50.201 "touch /tmp/ssh-keyonly-confirmed && echo KEY-LOGIN-OK"; ssh -o BatchMode=yes -o PubkeyAuthentication=no -o ConnectTimeout=6 ********@10.10.50.201 "exit"
```

Observed on VM 201:

```
set-ssh-key-only.sh: OK
OK: ******** has 2 authorized key(s)
Before: passwordauthentication=yes kbdinteractiveauthentication=no
Wrote /etc/ssh/sshd_config.d/10-key-only.conf
Configuration test passed
Automatic revert armed for 180 seconds
SSH reloaded
After: passwordauthentication=no kbdinteractiveauthentication=no
Done. Waiting for a new key login to create /tmp/ssh-keyonly-confirmed within 180 seconds.
```

followed, from the laptop, by:

```
KEY-LOGIN-OK
********@10.10.50.201: Permission denied (publickey).
```

Status: Observed. The check-in must come from a workstation. A test started on the host itself has no key to offer and confirms nothing.

### 6.4 Confirm the timer kept the change

Machine: a workstation, PowerShell, after the three minutes have passed.

```powershell
ssh -o BatchMode=yes ********@10.10.50.201 "date; ls -l /etc/ssh/sshd_config.d/10-key-only.conf; systemctl list-timers --all --no-pager ssh-keyonly-revert.timer; systemctl is-active ssh-keyonly-revert.timer"
```

Expected output includes: a time past the deadline, the settings file listed, 0 timers listed, and inactive.

Status: Observed on VM 201.

## Phase 7: Final Verification

Machine: the laptop, PowerShell. Both tests against six hosts.

```powershell
foreach ($t in '********@10.10.50.100','********@10.10.50.103','pfsense','********@10.10.50.202','********@10.10.50.201','root@10.10.50.10') { $k = & ssh -o BatchMode=yes -o PreferredAuthentications=publickey -o ConnectTimeout=6 $t "echo KEY-LOGIN-OK" 2>&1 | ForEach-Object { "$_" } | Select-Object -Last 1; $p = & ssh -o BatchMode=yes -o PubkeyAuthentication=no -o ConnectTimeout=6 $t "exit" 2>&1 | ForEach-Object { "$_" } | Select-Object -Last 1; "{0,-24} {1,-14} {2}" -f $t, $k, $p }
```

Observed: on all six lines, KEY-LOGIN-OK followed by Permission denied (publickey).

Status: Observed from the laptop. The desktop was tested for key login to all seven devices earlier in the work and was not rerun after the password change.

## Rollback

Not exercised by hand. The automatic undo did not fire on any host.

To turn password login back on for a host, remove the drop-in file as root and reload SSH:

```bash
rm /etc/ssh/sshd_config.d/10-key-only.conf
```

```bash
systemctl reload ssh
```

If SSH access to a VM is lost entirely, its console in the Proxmox web interface does not depend on SSH.

## Issues Encountered

### Authorized key never offered

Symptom: the firewall refused the laptop with Permission denied although it held a key for it.

Cause: the laptop's SSH config was saved as config.txt, so SSH never read it.

Fix: Phase 5.

### Keys file created empty

Symptom: VM 201 refused the desktop key after the append command.

Cause: the authorized keys file existed with correct permissions and zero bytes. Why that run arrived empty was not determined.

Fix: reran 2.1 from the desktop and tested in the same line.

### Commands in the wrong window

Symptom: switch commands rejected by PowerShell, a PowerShell command rejected by the switch, a Linux command rejected by PowerShell.

Cause: steps for several windows labeled only by machine name.

Fix: name the exact prompt for each step, and run from one workstation prompt over SSH where possible.

### Script did not start on VM 201

Symptom: VM 201 still offered a password after the three-host run. No log file and no drop-in file on the host.

Cause: the root password prompt for su was not passed, so the script never ran. A first retry returned su: Authentication failure.

Fix: 6.3, entering the root password at the Password prompt.

### Timing could not prove the timer result

Symptom: two tests showed password login off, but both were sent in the minute the timer was due.

Cause: the test relied on timing.

Fix: 6.4, which reads the timer and the file directly.

## Open Items

The switch still accepts a password. Restricting it to keys is a separate change, to be made with a timed reload as the safety net.

The phone has not been checked for the hosts its VPN profile reaches.

The desktop's key login was not retested after password login was turned off. Turning off password login does not change key login, and the laptop's test passed, but the desktop's own result is from before the change.

No screenshots were taken for this work.

This work needs to be logged as a GLPI Change, with the Phase 7 output as its verification step.

## References

- OpenSSH ssh_config manual: https://man.openbsd.org/ssh_config
- Debian manual pages, systemd-run: https://manpages.debian.org/stable/systemd/systemd-run.1.en.html
- Proxmox forum, disabling SSH password authentication: https://forum.proxmox.com/threads/disable-password-auth.120546/
- NSRC workshop notes, SSH key authentication on Cisco IOS: https://nsrc.org/workshops/2015/bdnog3/raw-attachment/wiki/Track3Agenda/cisco-ssh-auth.htm
- NetworkLessons, SSH public key authentication on Cisco IOS: https://networklessons.com/miscellaneous/ssh-public-key-authentication-cisco-ios

Drafted with AI assistance from my own hardening work and notes. The procedures, technical decisions, and verification steps reflect the actual work. See the AI disclosure in the README for details on how AI was used during this project.

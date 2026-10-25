# GLPI Household Helpdesk: Remote Access, Ticket Alerts, and Asset Inventory

Self-directed homelab project, completed 2026-10-03. There is no assigned ticket for this work. It was chosen to make the GLPI ticketing system usable by people outside the house, and to make sure a ticket they submit is seen.

## Objectives

- Give a household member's phone remote access to GLPI, and to nothing else, without putting GLPI on the public internet.
- Send a push notification for every new GLPI ticket, naming the account that created it.
- Route that notification through the existing Wazuh to Pushover path so all alerts stay in one place.
- Replace a locations list that mixed places and devices with a proper location tree and a device inventory, so a ticket can name the right house and the right device.
- Write every script to the lab script standard: header block, variables at the top, a log function, and if/else error handling.

## Sensitive Data Notice

This repository is public. In these documents and in the published copies of the scripts:

- The VPN hostname and the WireGuard listening port are masked with asterisks.
- Household members' names and GLPI login names are replaced with generic ones (Household A, usera, and so on).
- Keys, tokens, and passwords never appear. No command in this project prints one.
- Private RFC 1918 addresses are shown as they are.

## Environment

| Item | Value |
| --- | --- |
| Firewall | pfSense with the WireGuard package, tunnel tun_wg0, tunnel network 10.10.55.0/24 |
| Hypervisor | Proxmox VE on a Dell PowerEdge R320 |
| GLPI | VM 201, Debian 13, GLPI 11, MariaDB, 10.10.50.201, HTTPS only |
| Wazuh manager | VM 202, Ubuntu Server 24.04, 10.10.50.202 |
| Alert channel | Pushover, through the Wazuh custom-pushover integration, level 10 and above |

## Tools Used

- pfSense: Firewall Aliases, Firewall Rules, VPN WireGuard Peers, Status WireGuard, Status System Logs
- `wg genkey`, `wg pubkey`
- `qrencode -t ansiutf8`
- `read -rs` for hidden input
- `mariadb` over the local socket, with `JSON_OBJECT()`
- `systemctl`, a systemd service and timer
- `flock`
- `wazuh-logtest`
- `curl` and `jq` against the GLPI Legacy REST API
- `sha256sum -c`
- `scp`
- `su -`

## Design Summary

```
Phone on cellular
   |  WireGuard, GLPI profile: 10.10.55.5 may reach 10.10.50.201 on TCP 443 only
   v
pfSense  ->  GLPI (VM 201)
                |  new row in glpi_tickets
                v
             glpi-ticket-notify.sh, once a minute by systemd timer
                |  one JSON line per ticket in /var/log/glpi-notify/glpi_tickets.json
                v
             Wazuh agent on VM 201  ->  Wazuh manager (VM 202), rule 100711, level 10
                                            |
                                            v
                                        custom-pushover  ->  phone
```

Two findings shaped the design.

GLPI does not write ticket creation to a log file. In the GLPI source, creating a ticket records an event at level 4, and only events at level 3 and below are written to event.log. A test install confirmed it: four tickets created, zero lines in the log. So the Wazuh agent cannot simply read a GLPI log, and a small script reads the database instead.

In GLPI a location is a place and a device is an asset. They are separate fields on a ticket. The self-service form lists only the devices assigned to the person filling it in, so a device has to exist as an asset with that person as its user before they can choose it.

## Steps Taken

Full procedures are in runbook-glpi-household-helpdesk.md. This section records what was run, in order, with the result.

### Part A: Remote access for one phone

**Step 1. Confirm the starting state on pfSense.**

Firewall, Rules, WIREGUARDVPN showed two rules, FULL and ADMIN. Firewall, Aliases, IP showed no WG_PEERS_GLPI alias. The WireGuard interface group tab had no rules.

Expected output includes: two existing profile rules and an empty group tab.

Status: Successful

**Step 2. Create the alias and the rule.**

Alias WG_PEERS_GLPI, type Host(s), member 10.10.55.5. Then a pass rule on WIREGUARDVPN: IPv4, TCP, source WG_PEERS_GLPI, destination 10.10.50.201, destination port HTTPS (443).

Expected output includes: three rules on the WIREGUARDVPN tab.

Status: Successful

**Step 3. Generate the phone's keys and configuration on the Proxmox host.**

```bash
chmod 700 /root/wg-add-peer.sh && bash -n /root/wg-add-peer.sh && /root/wg-add-peer.sh
```

The script creates the key pair in /dev/shm, prints only the public key, and waits at a hidden prompt for the pre-shared key.

Expected output includes: `OK: key pair generated (private key stays in memory)`

Status: Successful

**Step 4. Add the peer on pfSense.**

VPN, WireGuard, Peers, Add Peer: tunnel tun_wg0, Dynamic Endpoint checked, the phone's public key, a pre-shared key from the Generate button, Allowed IPs 10.10.55.5/32. Save Peer, then Apply Changes. The pre-shared key and the tunnel's public key were then pasted into the script's prompts, and the script displayed the configuration as a QR code.

Expected output includes: `OK: both secret lines are present`

Status: Successful

**Step 5. Import on the phone and test from cellular.**

The QR code was scanned with the WireGuard app. With Wi-Fi off, the phone opened GLPI at its internal HTTPS address.

Expected output includes: a recent handshake on the peer under Status, WireGuard, with traffic in both directions (about 7 MiB received and 5.9 MiB sent).

Status: Successful

**Step 6. Negative test.**

The phone requested GLPI on port 80. Status, System Logs, Firewall, filtered on source 10.10.55.5:

Expected output includes: ten blocked entries on WIREGUARDVPN from 10.10.55.5 to 10.10.50.201:80, rule "Default deny rule IPv4".

Status: Successful. The same phone reached port 443 and was refused on port 80 in the same session, which shows the rule limits access and does not only grant it.

### Part B: Push notification for new tickets

**Step 7. Add the Wazuh rules on the manager (VM 202).**

```bash
echo "<sha256>  /root/add-glpi-wazuh-rules.sh" | sudo sha256sum -c - && sudo bash /root/add-glpi-wazuh-rules.sh
```

The script backs up local_rules.xml, appends rules 100710 to 100712, tests them with wazuh-logtest, and restarts the manager only if the test passes.

Expected output includes:

```
OK: sample ticket line matched rule 100711 at level 10
        description: 'New GLPI ticket #999 from sampleuser: Sample ticket for rule test'
OK: sample failure line matched rule 100712
OK: wazuh-manager restarted and is active
DONE: GLPI rules 100710 to 100712 are live.
```

Status: Successful

**Step 8. Install the notifier on the GLPI VM (VM 201).**

```bash
printf '%s  %s\n' <sha256> /root/glpi-ticket-notify.sh <sha256> /root/install-glpi-ticket-notify.sh | sudo sha256sum -c - && sudo bash /root/install-glpi-ticket-notify.sh
```

Expected output includes:

```
OK: MariaDB accepts root through the local socket
OK: GLPI database is glpi
OK: first run, baseline set to ticket ID 2
OK: Wazuh agent restarted and is active
OK: timer enabled and running
DONE: notifier installed. New tickets are checked once a minute.
```

Status: Successful

**Step 9. End-to-end test.**

A ticket was created in GLPI.

Expected output includes: a Pushover notification on the phone reading "New GLPI ticket" with the ticket number, the creating account, and the title.

Status: Successful

### Part C: Locations and devices

**Step 10. Copy the script to VM 201 and run it in check mode.**

Desktop, PowerShell:

```powershell
scp D:\Users\****\Downloads\glpi-add-assets.sh ****@10.10.50.201:~/
```

VM 201:

```bash
echo "<sha256>  /home/****/glpi-add-assets.sh" | sha256sum -c - && bash /home/****/glpi-add-assets.sh check
```

Expected output includes:

```
OK: every user and status named in the list exists
DONE: check only. 54 item(s) would be created, 3 already exist. Nothing was changed.
```

Status: Successful

**Step 11. Create the items.**

```bash
bash /home/****/glpi-add-assets.sh
```

Expected output includes: `DONE: 54 item(s) created, 3 already existed.`

Status: Successful. Three locations, three peripheral types, nine computers, three network devices, five phones, one printer, 22 peripherals (eight streaming devices and 14 cameras), and six services, plus the phone type and appliance type they use.

**Step 12. Remove the misplaced location.**

Setup, Dropdowns, Common, Locations: deleted "Desktop ASUS". That machine now exists as a computer asset located in Home > Office.

Status: Successful

## Troubleshooting Notes

### Issue 1: A single paste was too large for the terminal

Incorrect command: one paste that wrote a 151 line script through a heredoc and then ran it.

Root Cause: the block was longer than the SSH session would take in one paste. The exact limit was not measured.

Resolution: the script was split into four parts of about 40 lines. The first part creates the file and the others append to it. A final command checks the file's SHA-256 against the tested copy and runs it only on a match.

Result: the file verified as OK and the script ran. The checksum step also guards against a part being pasted twice or cut short.

### Issue 2: No sudo on the GLPI VM

Incorrect command:

```bash
sudo -v
```

Output: `Sorry, user **** may not run sudo on GLPI.`

Root Cause: no account on VM 201 is in the sudo group. Confirmed with:

```bash
id; getent group sudo
```

which returned `sudo:x:27:` with no members. The procedure had been written on the assumption that the login account had sudo, which was never checked.

Resolution: became root with `su -` and ran the same commands. Root can run sudo without a password, so the scripts and their checksums did not change.

Result: the installer completed. Whether to add an account to the sudo group on VM 201 is an open item.

### Issue 3: Script not found on the GLPI VM

Incorrect command:

```bash
echo "<sha256>  $HOME/glpi-add-assets.sh" | sha256sum -c - && bash ~/glpi-add-assets.sh check
```

Output: `sha256sum: /root/glpi-add-assets.sh: No such file or directory`

Root Cause: two separate causes. The command ran as root, so `$HOME` was /root while scp copies into the login user's home folder. And the file had not been downloaded to the desktop yet, so the scp itself failed with `stat local ... No such file or directory`.

Resolution: downloaded the file, confirmed its location with `Get-ChildItem`, copied it with scp, and ran it by its full path.

Result: `/home/****/glpi-add-assets.sh: OK`, and the check ran.

### Issue 4: A device had been entered as a location

Symptom: the Location list on the ticket form offered "Desktop ASUS" next to Home, Office, and Server Room.

Root Cause: GLPI keeps places and devices in separate fields. A device entered as a location cannot be assigned to a user, so it never appears under User devices.

Resolution: created the desktop as a computer asset in Home > Office, then deleted the location.

Result: Location lists only places, and devices are chosen from User devices.

## Portfolio Card

| | |
| --- | --- |
| Project | Remote helpdesk access, ticket alerting, and asset inventory for a self-hosted GLPI |
| Skills | VPN access control with least privilege, firewall rule design and negative testing, log pipeline design, SIEM rule writing and testing, bash scripting with error handling, REST API automation, ITSM asset and location modelling |
| Tools | pfSense, WireGuard, Proxmox VE, GLPI 11, MariaDB, Wazuh, Pushover, systemd, bash, curl, jq |
| Outcome | A phone outside the network reaches GLPI over HTTPS and nothing else, every new ticket produces a push naming who created it, and GLPI holds 54 new locations, devices, and services |
| Evidence | Firewall log showing port 80 refused for the same peer that reached port 443, wazuh-logtest matching rule 100711 on the live manager, a received push for a real ticket |

## AI Use Statement

AI (Claude) was used throughout this project. This section records what it did and where it was wrong.

What it did: searched earlier project records for the existing WireGuard profile design, read the GLPI 11 source to find how ticket creation is logged and which account field identifies the creator, wrote the five scripts, and tested them before handing them over. The notifier and the asset script were run against a real GLPI 11 and MariaDB install in a sandbox. The installer and the rules script were tested against stand-ins for systemctl and wazuh-logtest, including the paths that restore a backup.

What it could not test: the Wazuh rules against a real Wazuh manager, because the Wazuh package site was not reachable from its sandbox. That test ran on the live manager through the rules script, which checks the rules with wazuh-logtest before restarting anything. Ticket creation through the browser form was also not tested in the sandbox, only through the API. The end-to-end test on the live system covered it.

Where it was wrong:

- It wrote the VM 201 steps for sudo without confirming the account had it. See Issue 2.
- Its first paste blocks were too large to use. See Issue 1.
- It gave a command using `$HOME` that broke when run as root, and assumed the file had already been downloaded. See Issue 3.
- It stated that an alias might already exist from an earlier plan when the record did not show it being created. A screenshot settled it before any step depended on it.

I ran every command, made the design decisions (GLPI only access for household phones, alerts through Wazuh, which devices and places to record), and verified each result on my own systems.

## Open Items

- Three more household members need their own WireGuard peers on the GLPI profile before they can reach GLPI.
- The host script's final line and the phone's refusal on the Proxmox port were not recorded during Part A. Both should be confirmed and captured.
- Confirm the Legacy REST API is switched off again in GLPI.
- No account on VM 201 has sudo. Decide whether to add one.
- GLPI uses a self-signed certificate, so each phone shows a warning on first visit.
- Tickets created by the administrator also push. The notifier has an EXCLUDE_USERS setting, currently empty.
- If the timer on VM 201 is stopped, nothing reports it. This belongs with the planned monitoring-health rules.
- Record this work in GLPI as tickets, and capture the screenshots listed below.

## Files In This Folder

| File | Purpose |
| --- | --- |
| README.md | This document |
| runbook-glpi-household-helpdesk.md | Repeatable procedures: adding a household user, the notification pipeline, adding devices, verification, rollback |
| scripts/wg-add-peer.sh | Proxmox host. Generates a phone's WireGuard keys in memory and shows the configuration as a QR code |
| scripts/add-glpi-wazuh-rules.sh | Wazuh manager. Adds rules 100710 to 100712 with a backup, a logtest check, and automatic restore |
| scripts/glpi-ticket-notify.sh | GLPI VM. Writes one JSON line for each new ticket |
| scripts/install-glpi-ticket-notify.sh | GLPI VM. Installs the notifier, its timer, and the Wazuh agent entry |
| scripts/glpi-add-assets.sh | GLPI VM. Adds locations, device types, devices, and services through the API |
| screenshots/ | See the list below |

Screenshots to add, with what must be masked in each:

| Filename | Shows | Mask |
| --- | --- | --- |
| 01-wireguardvpn-rules.png | The three profile rules on the WIREGUARDVPN tab | Nothing |
| 02-aliases.png | The alias list including WG_PEERS_GLPI | Nothing |
| 03-wireguard-status-handshake.png | The peer's handshake and traffic counters | Peer names, public keys, the endpoint address and port, the listen port |
| 04-firewall-log-port80-blocked.png | Ten blocked entries from 10.10.55.5 to port 80 | Nothing |
| 05-logtest-rule-100711.png | The rules script output on the manager | Nothing |
| 06-notifier-install.png | The installer output on VM 201 | Nothing |
| 07-ticket-push.png | The push notification on the phone | The account name and anything personal in the title |
| 08-assets-created.png | The asset script's DONE line | Household names and logins in the lines above it |

# Runbook: GLPI Household Helpdesk

## Purpose and Scope

This runbook covers three connected procedures for a self-hosted GLPI on a segmented home network:

- Procedure A gives one household member's phone remote access to GLPI, and to nothing else, over WireGuard.
- Procedure B sends a push notification for every new GLPI ticket, naming the account that created it.
- Procedure C adds locations, devices, and services to GLPI so a ticket can name the right place and the right device.

It is written so the work can be repeated: for the next household member, after a rebuild, or by another technician. The record of what was run on 2026-10-03, with results, is in README.md.

GLPI is deliberately not exposed to the public internet. Its only remote path is the VPN.

## Sensitive Data Notice

This repository is public. The VPN hostname and the WireGuard listening port are masked with asterisks. Household names and GLPI logins are replaced with generic ones. No key, token, or password appears, and no command in this runbook prints one. Private RFC 1918 addresses are shown as they are.

## Architecture

```
Phone on cellular
   |  WireGuard tunnel to pfSense, tunnel network 10.10.55.0/24
   v
pfSense, WIREGUARDVPN rule: WG_PEERS_GLPI -> 10.10.50.201, TCP 443 only
   |
   v
GLPI, VM 201, 10.10.50.201
   |  new row in glpi_tickets
   v
glpi-ticket-notify.sh, run once a minute by glpi-ticket-notify.timer
   |  appends one JSON line to /var/log/glpi-notify/glpi_tickets.json
   v
Wazuh agent on VM 201 (localfile, log_format json)
   |
   v
Wazuh manager, VM 202: rule 100710 (level 3) -> rule 100711 (level 10)
   |
   v
custom-pushover integration (fires at level 10 and above) -> phone
```

## Access Profiles and Peer Register

Access is controlled by pfSense aliases, so adding a device means adding its address to an alias, not writing a new rule.

| Profile | Source alias | Allowed destination | Phone AllowedIPs |
| --- | --- | --- | --- |
| FULL | WG_PEERS_FULL | All of 10.10.50.0/24, any protocol | 10.10.50.0/24 |
| ADMIN | WG_PEERS_ADMIN | WG_ADMIN_HOSTS on WG_ADMIN_PORTS, TCP | 10.10.50.0/24 |
| GLPI | WG_PEERS_GLPI | 10.10.50.201 on TCP 443 only | 10.10.50.201/32 |

Two layers hold the same line for a GLPI peer: the pfSense rule, and the phone's own AllowedIPs, which sends only GLPI's address into the tunnel.

Update this register every time a peer is added or revoked. Never reuse a retired address.

| Address | Device | Profile | Status |
| --- | --- | --- | --- |
| 10.10.55.1 | pfSense tunnel interface | None | Active |
| 10.10.55.2 | Laptop | FULL | Active |
| 10.10.55.3 | Former desktop peer | None | Retired, do not reuse |
| 10.10.55.4 | Owner's phone | ADMIN | Active |
| 10.10.55.5 | Household user A's phone | GLPI | Active since 2026-10-03 |
| 10.10.55.6 and up | Unassigned | | Available |

## Prerequisites

- pfSense with the WireGuard package, tunnel tun_wg0 assigned as interface WIREGUARDVPN, and a WAN rule passing the tunnel's UDP listening port.
- The WireGuard interface group tab has no rules. Rules there are matched before the WIREGUARDVPN tab and cannot be overridden by it.
- wireguard-tools and qrencode on the Proxmox host.
- GLPI reachable over HTTPS at 10.10.50.201, with port 80 not permitted from the tunnel.
- A Wazuh agent on VM 201 reporting to the manager on VM 202, and the custom-pushover integration working at level 10.
- curl and jq on VM 201.
- Root access on VM 201. No account there is in the sudo group, so use `su -`.

## Getting a Script onto a Machine

The scripts are too long to paste into a terminal in one piece. Two methods work.

Copy from the desktop clone of this repository:

```powershell
scp D:\Repos\homelab\glpi-household-helpdesk\scripts\glpi-add-assets.sh ****@10.10.50.201:~/
```

Or paste in parts of about 40 lines. The first part creates the file and the rest append:

```bash
sudo tee /root/example.sh > /dev/null << 'EOF_PART'
(first 40 lines)
EOF_PART
```

```bash
sudo tee -a /root/example.sh > /dev/null << 'EOF_PART'
(next 40 lines)
EOF_PART
```

Either way, verify the file before running it. Get the checksum from the repository copy, then on the target machine:

```bash
echo "<sha256>  /root/example.sh" | sudo sha256sum -c - && sudo bash /root/example.sh
```

The script runs only if the file is intact. scp places the file in the login user's home folder, so when working as root use the full path, not `~` or `$HOME`.

## Procedure A: Add a Household Member's Phone

The phone has to be physically at the terminal for step A5. The QR code is the phone's private key in visual form and must never be photographed, screenshotted, or sent.

### A1. Assign the address

Take the next unassigned address from the Peer Register and record it there with profile GLPI before doing anything else.

### A2. Add the address to the alias (pfSense)

Firewall, Aliases, IP. Edit WG_PEERS_GLPI and add the new address with a description. Save, then Apply Changes.

The alias and its rule already exist. For reference, the rule on Firewall, Rules, WIREGUARDVPN is:

| Field | Value |
| --- | --- |
| Action | Pass |
| Interface | WIREGUARDVPN |
| Address Family | IPv4 |
| Protocol | TCP |
| Source | Address or Alias, WG_PEERS_GLPI |
| Destination | Address or Alias, 10.10.50.201 |
| Destination Port Range | HTTPS (443) |
| Description | GLPI profile: WG_PEERS_GLPI peers to GLPI VM 201 on TCP 443 only. Ticket submission. |

### A3. Start the peer script (Proxmox host, root)

Edit the three per-device variables at the top of scripts/wg-add-peer.sh first: PEER_IP, PEER_LABEL, and ENDPOINT (masked in the published copy). Then:

```bash
chmod 700 /root/wg-add-peer.sh && bash -n /root/wg-add-peer.sh && /root/wg-add-peer.sh
```

The script generates the key pair in /dev/shm, which is memory backed, prints the phone's public key, and waits at a hidden prompt. Leave it waiting.

### A4. Add the peer (pfSense)

VPN, WireGuard, Peers, Add Peer:

| Field | Value |
| --- | --- |
| Enable | Checked |
| Tunnel | tun_wg0 |
| Description | Device and user |
| Dynamic Endpoint | Checked |
| Keep Alive | Blank |
| Public Key | The phone's public key from the host terminal |
| Pre-shared Key | Click Generate, then copy the value |
| Allowed IPs | The address from A1, with /32 |

Save Peer, then Apply Changes. Applying restarts WireGuard briefly, so other peers show "never" under Latest Handshake until they next connect.

Then, in this order:

1. Host terminal: paste the pre-shared key at the hidden prompt and press Enter.
2. pfSense: VPN, WireGuard, Tunnels, edit tun_wg0, and copy its public key.
3. Host terminal: paste the tunnel public key at the second prompt and press Enter.

The script checks that both values are valid WireGuard keys and that the tunnel key is not the phone's own key, then shows the configuration with the secret lines withheld, followed by the QR code.

### A5. Import on the phone

Install the official WireGuard app, then:

- iPhone: Add a tunnel, then Create from QR code.
- Android: the + button, then Scan from QR code.

Scan the code, name the tunnel, and save it. Then press Enter in the host terminal. The script deletes the key material and clears the screen and its scrollback. The phone now holds the only copy of its private key.

### A6. Test from cellular

With Wi-Fi off and the tunnel on:

| Test | Expected |
| --- | --- |
| https://10.10.50.201 | Loads the GLPI login. A certificate warning appears first because the certificate is self-signed |
| http://10.10.50.201 | Fails |
| https://10.10.50.10:8006 | Fails. This request never enters the tunnel, so it will not appear in the pfSense log |

Then on pfSense:

- Status, WireGuard: the new peer shows a recent handshake.
- Status, System Logs, Firewall, filtered on the peer's source address: blocked entries to 10.10.50.201 port 80 under the default deny rule.

A peer that reaches port 443 and is refused on port 80 in the same session proves the rule limits access. An untested rule counts as unverified.

### A7. Give the person a GLPI login and devices

Create their GLPI user with the Self-Service profile, then add their devices with Procedure C. Their devices appear on the ticket form only if the device's User field is their login.

## Procedure B: Ticket Notification Pipeline

### Why it reads the database

GLPI records ticket creation as an event at level 4, and writes only events at level 3 and below to event.log. There is no log line for the Wazuh agent to read. The creating account is stored on the ticket itself, in glpi_tickets.users_id_recipient, which GLPI sets to the logged-in user for every creation path.

### B1. Add the rules (Wazuh manager, VM 202)

```bash
sudo bash /root/add-glpi-wazuh-rules.sh
```

The script stops without changing anything if the rule IDs are already in use. Otherwise it backs up local_rules.xml to /root, appends the rules below, runs wazuh-logtest against a sample ticket line and a sample failure line, and restarts the manager only if both match. If a test fails, or the manager does not come back, it restores the backup.

```xml
<group name="local,glpi,">
  <rule id="100710" level="3">
    <decoded_as>json</decoded_as>
    <field name="glpi.program">^glpi-ticket-notify$</field>
    <description>GLPI ticket notifier event: $(glpi.event)</description>
  </rule>
  <rule id="100711" level="10">
    <if_sid>100710</if_sid>
    <field name="glpi.event">^ticket_created$</field>
    <description>New GLPI ticket #$(glpi.ticket_id) from $(glpi.created_by): $(glpi.title)</description>
    <group>glpi_ticket,</group>
  </rule>
  <rule id="100712" level="10">
    <if_sid>100710</if_sid>
    <field name="glpi.event">^notifier_error$</field>
    <description>GLPI ticket notifier failed on VM 201: $(glpi.detail)</description>
    <group>glpi_notifier_error,</group>
  </rule>
</group>
```

Rule ID range 100710 to 100719 is reserved for GLPI. Add the rules before installing the notifier, so the manager already understands the lines when the agent starts sending them.

### B2. Install the notifier (GLPI VM, VM 201, root)

Both glpi-ticket-notify.sh and install-glpi-ticket-notify.sh must be in /root.

```bash
bash /root/install-glpi-ticket-notify.sh
```

The installer:

1. Finds the GLPI database by looking for the glpi_tickets table, instead of assuming its name.
2. Installs the notifier to /usr/local/sbin with mode 750.
3. Writes glpi-ticket-notify.service and glpi-ticket-notify.timer.
4. Runs the notifier once. The first run records the highest existing ticket ID as the baseline and notifies about nothing.
5. Backs up the Wazuh agent's ossec.conf, appends a localfile entry for the JSON file, and restarts the agent. If the agent does not come back up, it restores the backup.
6. Enables the timer.

It is safe to run again.

### B3. Test end to end

Create a ticket in GLPI. Within about two minutes a push arrives reading "New GLPI ticket", the ticket number, the creating account, and the title.

If nothing arrives, check each stage. Neither command prints a secret.

GLPI VM, did the notifier see the ticket:

```bash
tail -n 3 /var/log/glpi-ticket-notify.log
```

Wazuh manager, was the push sent:

```bash
sudo tail -n 3 /var/ossec/logs/integrations.log
```

A line ending in `status 200` means Pushover accepted it.

### How the notifier behaves

| Situation | Behaviour |
| --- | --- |
| First run | Records the baseline, sends nothing |
| New tickets | One JSON line each, then the baseline advances. The baseline moves only after a successful write |
| Nothing new | Exits silently and writes no log line |
| Database unreachable | Writes one notifier_error line, which rule 100712 turns into a push. It does not repeat every minute. The next successful run clears the flag |
| Database restored to an earlier state | Resets the baseline to the current highest ticket ID |
| Two runs overlap | The second exits. A lock file prevents concurrent runs |

The script only reads the GLPI database. It connects as root through the local MariaDB socket, so no database password is stored anywhere.

### Files on VM 201

| Path | Purpose |
| --- | --- |
| /usr/local/sbin/glpi-ticket-notify.sh | The notifier |
| /etc/systemd/system/glpi-ticket-notify.service | Runs it once |
| /etc/systemd/system/glpi-ticket-notify.timer | Starts the service once a minute |
| /var/lib/glpi-ticket-notify/last_id | The baseline ticket ID |
| /var/log/glpi-notify/glpi_tickets.json | Lines read by the Wazuh agent |
| /var/log/glpi-ticket-notify.log | The notifier's own log |

### Skipping an account

To stop tickets from particular GLPI logins producing a push, set EXCLUDE_USERS in the installed script to a comma separated list of logins. Only letters, digits, and the characters . _ @ - are accepted. Tickets from those accounts still advance the baseline.

## Procedure C: Add Locations, Devices, and Services

### The model

| GLPI field | Holds | Examples |
| --- | --- | --- |
| Location | A place, in a tree | Home > Office, Household A |
| User devices | Assets whose User is the person filling in the form | A phone, a streaming device, a camera |
| Items (technician side) | Any asset, including services | The Jellyfin service, a VM, the firewall |

A device entered as a location cannot be assigned to anyone and never appears under User devices.

Asset types used:

| Type | Used for |
| --- | --- |
| Computer | Desktops, laptops, servers, and virtual machines |
| Network equipment | Firewall, switch, wireless access point |
| Phone | Smartphones |
| Printer | Printers |
| Peripheral | Streaming devices and cameras, using peripheral types Streaming Device, Camera, and Doorbell Camera |
| Appliance | Services such as Jellyfin, GLPI, Wazuh, and the VPN |

The Self-Service profile shows a person their own computers, phones, printers, and peripherals. Appliances are for the technician side.

### C1. Edit the list

The list is near the top of scripts/glpi-add-assets.sh, one item per line:

```
LOC|Full location path, levels separated by " > "
TYPE|Dropdown itemtype|Name
ASSET|Itemtype|Name|Location path|GLPI login of the user (or blank)|Type name|Status name|Comment
```

Example:

```
LOC|Household A
ASSET|Peripheral|Roku - Household A|Household A|usera|Streaming Device|In Production|Jellyfin client
```

Locations and types named on an ASSET line are created if they are missing. Logins and statuses are not: they must already exist, and the script stops before changing anything if one does not. Names are matched without regard to upper or lower case.

### C2. Enable the API (GLPI)

Setup, General, API: turn on Enable Legacy REST API and save. On your own user record, under Remote access keys, regenerate the API token and copy it. Never paste it into a chat, a ticket, or a file.

### C3. Check, then run (GLPI VM)

```bash
bash /home/****/glpi-add-assets.sh check
```

The token is typed at a hidden prompt. Check mode lists every item as Exists or WOULD CREATE and changes nothing. Read it before continuing: an unexpected WOULD CREATE for something you already have means a name does not match, and running would create a duplicate.

```bash
bash /home/****/glpi-add-assets.sh
```

The script only adds. It never edits or deletes, and a second run creates nothing.

### C4. Clean up (GLPI)

Setup, General, API: turn Enable Legacy REST API off again and save. Deleting anything, such as a misplaced location, is done by hand under Setup, Dropdowns, Common, Locations. GLPI asks what to substitute on tickets that already use it.

## Onboarding Checklist for a New Household Member

1. Create their GLPI login with the Self-Service profile.
2. Add their phone as a WireGuard peer on the GLPI profile (Procedure A).
3. Add their location and devices, assigned to their login (Procedure C).
4. From their phone on cellular: GLPI loads on HTTPS, fails on port 80, and the firewall log shows the block.
5. On the ticket form: Location offers their household and User devices lists their devices.
6. They create a test ticket, and the push arrives naming their account.
7. Update the Peer Register.

## Rollback

Remove a household member's access (pfSense): delete or disable their peer under VPN, WireGuard, Peers, remove their address from WG_PEERS_GLPI, and Apply Changes. Mark the address retired in the register.

Stop the notifications (GLPI VM, root):

```bash
systemctl disable --now glpi-ticket-notify.timer
```

Remove the Wazuh rules (Wazuh manager): restore the backup the rules script made, which is named in its output and stored in /root, then restart the manager.

```bash
sudo systemctl restart wazuh-manager
```

Remove the agent entry (GLPI VM): restore the ossec.conf backup the installer made, which is named in its output, then restart the agent.

```bash
systemctl restart wazuh-agent
```

Assets and locations are removed by hand in GLPI. The asset script does not delete.

## Known Gaps

- If the timer on VM 201 is stopped or the VM is down, no alert reports it. This belongs with the planned monitoring-health rules.
- GLPI uses a self-signed certificate, so each phone warns on first visit.
- Notifications lag by up to a minute for the timer, plus Wazuh and Pushover delivery.
- Tickets created by the administrator also push unless that login is in EXCLUDE_USERS.
- No account on VM 201 is in the sudo group.

## Sources

- Netgate documentation: WireGuard Settings, https://docs.netgate.com/pfsense/en/latest/vpn/wireguard/settings.html
- Netgate documentation: WireGuard and Rules / NAT, https://docs.netgate.com/pfsense/en/latest/vpn/wireguard/rules.html
- GLPI 11.0.8 source: src/Ticket.php, src/Glpi/Event.php, src/CommonITILObject.php, src/Glpi/Helpdesk/DefaultDataManager.php, src/autoload/CFG_GLPI.php, https://github.com/glpi-project/glpi/tree/11.0.8
- Wazuh documentation: Rules syntax, https://documentation.wazuh.com/current/user-manual/ruleset/ruleset-xml-syntax/rules.html
- Wazuh documentation: JSON decoder, https://documentation.wazuh.com/current/user-manual/ruleset/decoders/json-decoder.html
- Wazuh documentation: localfile, https://documentation.wazuh.com/current/user-manual/reference/ossec-conf/localfile.html
- Wazuh source: framework/scripts/wazuh_logtest.py, https://github.com/wazuh/wazuh
- Pushover Message API, https://pushover.net/api

Drafted with AI assistance from my own build work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

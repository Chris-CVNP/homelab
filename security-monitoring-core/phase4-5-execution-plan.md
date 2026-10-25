# Phases 4 and 5: Verified Execution Plan

Plan and as-built record. Executed September 21 to 28, 2026. Every design decision below was checked against vendor documentation, bug trackers, or community reports, and each known failure mode has a mitigation built into the steps. Where execution differed from the plan, the as-built sections record what was actually done and why.

## Scope

Phase 4 puts CrowdSec on VM 200, Ubuntu-RIP-01, reading the Caddy access log and later the Jellyfin log, and enforcing bans with a firewall bouncer.

Phase 5 hardens Jellyfin itself: patch level, safe automatic updates, correct handling of client addresses behind Caddy, account hygiene, and restricting the administrator account to home and VPN access.

Part W adds the iPhone to WireGuard first, because Phase 5 removes remote administrator access for anything not on the home network or the VPN. The tunnel already exists from August, but has never been proven from outside the home network, so Part W is also that proof.

## Why This Order

The phases are interleaved, not run one after the other, because of three dependencies found during research.

The Caddy access log must exist before CrowdSec is installed. The CrowdSec Linux package runs service detection automatically during installation, and if no Caddy log files exist it configures Caddy's journal as the source instead. Reading the same traffic twice under the same type causes false positives.

Jellyfin must know its real client addresses before CrowdSec reads the Jellyfin log. Jellyfin discards forwarded client addresses unless the proxy is listed under Known Proxies, and it always treats 127.0.0.1 as local. With Caddy connecting over localhost and no Known Proxies set, every internet visitor appears as 127.0.0.1, which the administrator restriction treats as home and CrowdSec's default whitelist never bans.

WireGuard must work before the administrator account is restricted, or the restriction removes the only way to administer Jellyfin while away.

Execution order:

1. Part W: WireGuard on the iPhone
2. Phase 4A: Caddy access logging with secret redaction
3. Phase 4B: CrowdSec, the firewall bouncer, and notifications, in simulation mode
4. Phase 5A: Jellyfin patching and safe automatic updates
5. Phase 5B: Jellyfin networking
6. Phase 5C: Jellyfin accounts
7. Phase 5D: Jellyfin access test matrix
8. Phase 4C: CrowdSec reading the Jellyfin log
9. Phase 4D: Simulation review, then enforcement

## Known Pitfalls and Mitigations

| Pitfall | Consequence | Mitigation | Where |
|---|---|---|---|
| Caddy log output changes need a full restart, not a reload | Logging appears configured but never starts | Restart Caddy, then confirm the file is being written | 4A |
| Caddy redacts only Cookie, Set-Cookie, Authorization, and Proxy-Authorization | Jellyfin tokens in query strings and vendor headers written to disk in plain text | Filter encoder removing token fields, then a grep proving none survive | 4A |
| Caddy's query filter is case-sensitive | One spelling of a token parameter slips through | Redact every spelling seen, verified against the real log | 4A |
| CrowdSec installed before the Caddy log exists | Journal acquisition configured, logs read twice, false positives | Create the log first, inspect generated acquisition files after install | 4B |
| Jellyfin Roku and Swiftfin clients request missing images and receive 404s | Remote family members and your own phone banned by http-probing | crowdsecurity/jellyfin-whitelist installed before enforcement | 4B |
| An internet-facing server gets constant scanner bans | Phone flooded with notifications | Notification batching with group_wait | 4B |
| Enforcement bans a legitimate user before tuning | Family loses access | One week in global simulation mode first | 4B, 4D |
| Known Proxies unset while Caddy uses localhost | Every visitor looks local, restriction and brute-force detection both silently fail | Set Known Proxies, then confirm real public addresses in the Jellyfin log | 5B |
| The per-user remote access setting has been reported as not enforced | Administrator still reachable from the internet | Tested from cellular, log line required as proof, fallback controls if it fails | 5D |
| Jellyfin lockout disables the account until an administrator unlocks it | Anyone knowing the admin username can lock you out remotely | Hidden usernames, a break-glass administrator, documented database recovery | 5C |
| Major Jellyfin upgrades have failed migrations, including [version] to [version] reports in the last two weeks | Unattended major upgrade takes Jellyfin down | Point releases automatic, major versions blocked by apt pin | 5A |
| Jellyfin [version] reportedly disables legacy authorization by default | Some client apps stop authenticating | Major upgrade becomes a separate planned change with client checks | 5A |
| Jellyfin packages need matching jellyfin-ffmpeg versions | Unattended upgrade fails on a dependency | Allowed origin covers the whole Jellyfin repository | 5A |
| Phone on home WiFi with the tunnel active | Tunnel endpoint unreachable without NAT reflection | On-Demand activation excluding the home network name | W |
| Proxmox fail2ban ignore list lacks the VPN address | Three mistyped Proxmox passwords over VPN cause a day-long ban | Add only this phone's tunnel address to ignoreip | W |
| The tunnel has never completed a handshake from outside the network | Phase 5 locks out remote admin with no working fallback | Phone tested from cellular with packet capture before anything else | W6 |
| Exempting the whole tunnel subnet | Any future peer, such as another person's phone, inherits those exemptions | Exempt and allow this phone's /32 only, never the subnet | W, 5B |
| Changing the WireGuard port to UDP 443 | Collides with Caddy's HTTP/3, which prep confirmed pfSense forwards | Any fallback port must be something other than UDP 443 | W6 |
| Testing brute-force detection against a real account | Real account locked out | Test with a username that does not exist | 4C |
| VM 200's address is a DHCP lease inside the pool | A changed address silently breaks the port forward, the Rokus, and VPN rules | Shrink the pool and add a static mapping for 10.10.50.100 | 4A.0 |
| SSH password authentication on a machine headed for the DMZ | Password guessing becomes possible once reachable | Key-only authentication before relying on SSH | 4A.0 |
| CrowdSec's Jellyfin parser and whitelist predate Jellyfin 12 | Brute force missed, or Roku false positives return | Prove parsing on a real [version] log line, review the simulation week | 4C, 4D |
| caddy validate run as root creates the log file owned by root | The caddy service cannot open it and fails to start, taking remote Jellyfin down | Validate as the caddy user, or pre-create the file owned by caddy. Occurred during execution | 4A.3 |
| Installing the firewall bouncer during simulation | Community blocklist decisions are likely enforced regardless of simulation mode | Bouncer moved to 4D, so the simulation week blocks nothing | 4B, 4D |
| Rerunning a batch that takes backups | The second run overwrites the backup with the already-edited file | Backups skip existing files. Occurred during execution | 4B.7 |
| Typing secrets into a heredoc at the prompt | Bash records heredoc lines in the command history file | Enter secrets through a hidden prompt (read -rs), never inline. Occurred during execution | 4B.7 |
| A plugin sends X-Jmsfusion-Username with every request | The admin username is written to the Caddy log on every request | Delete that header in the log filter | 4A |
| set -o pipefail combined with a pipe into head | head exits early, the pipeline fails, and set -e silently aborts the rest of the batch | No head pipes in pipefail batches. Write output to a file and search it. Occurred during execution | 5A |
| Jellyfin dashboard network settings not persisting | Settings appear entered but network.xml is unchanged after restart | Edit network.xml directly with Jellyfin stopped, then confirm in the startup log. Occurred during execution | 5B |
| A refused remote admin login shows the generic Connection Failure message | Looks like a lockout or network block | Check the Jellyfin log for "remote access disabled", which confirms the restriction working | 5D |
| A commented-out duration_expr line passes crowdsec -t | A ban-length change appears applied but is not in effect | Grep for the active, uncommented line before relying on it. Occurred during execution | 4D |
| duration_expr indented inside the decisions list | CrowdSec refuses to load: field duration_expr not found in type models.Decision | duration_expr is a profile-level key at column 0, a sibling of decisions. Occurred during execution | 4D |
| Reading a configuration file that holds credentials | The secret prints to the terminal and into any shared session | Mask the value in the command itself, for example with sed. Occurred during execution | 4D |
| CrowdSec File plugin's stock log path is /tmp | Alert file lost on reboot; the plugin runs as nobody, so a root-owned folder fails | Dedicated folder under /var/log owned by nobody:nogroup | 4D |
| CrowdSec File plugin's stock NDJSON format uses top-level keys | Wazuh reserves some top-level keys and may not forward the lines | Use the Wazuh format from the CrowdSec docs, with everything nested under a crowdsec key | 4D |

## Decisions

All five were decided before execution. Two were revised on September 28, noted in the table.

| Decision | Chosen |
|---|---|
| Editing files on VM 200 | SSH, which prep found already installed and running. Hardened to key-only in 4A.0 before use. pfSense forwards only TCP 80, TCP 443, and UDP 443 to this machine, so SSH stays internal |
| Caddy repository in automatic updates | Yes, since Caddy is the internet-facing process. Accepts an occasional automatic Caddy restart |
| WireGuard tunnel type | Split tunnel. Only home networks route through the VPN |
| What the VPN may reach | Narrow: the Jellyfin host, the Proxmox web interface and SSH, and the Wazuh dashboard |
| Notification batching | One summary per hour. Superseded September 28: CrowdSec alerts now go through Wazuh, one push per ban |
| Ban length | Revised September 28: 24 hours for a first offense, escalating by 24 hours for each repeat, replacing the flat 4 hour default |
| Alert routing | Revised September 28: all security alerts go through Wazuh to Pushover, so every event is recorded in one place |
| Remote GLPI access | WireGuard with the GLPI profile, GLPI only, conditional on W10 working. GLPI then stays off the public internet |

## Prep Results

Read-only checks run on September 21, 2026, before execution. Every command ran from the Proxmox host through the QEMU guest agent, without touching VM 200's desktop session.

| Item | Finding | Effect on the plan |
|---|---|---|
| VM 200 address | 10.10.50.100, held by a DHCP lease inside the .100 to .200 pool | New step 4A.0: pin it with a static mapping |
| Caddyfile | One site, ********, reverse_proxy to 127.0.0.1:****, no logging | Known Proxies is 127.0.0.1. The log block goes inside that one site block |
| Caddy | [version] from Caddy's own repository, origin cloudsmith/caddy/stable | Filter syntax supported. Exact unattended-upgrades pattern known |
| Caddy listeners | TCP 80, TCP 443, UDP 443 for HTTP/3, admin API on 127.0.0.1:**** | UDP 443 cannot be a fallback WireGuard port |
| pfSense forwards to VM 200 | TCP 80, TCP 443, and UDP 443 | Confirms the above |
| Caddy log folder | /var/log/caddy exists, empty, owned by caddy. No logrotate rule for Caddy | No conflict with Caddy's own rotation |
| Jellyfin | [version], already current, repository origin Jellyfin, codename noble | Already past the risky major-version migration. The pin now blocks [version] |
| Jellyfin logs | One file per day, named like jellyfin20260921.log | Glob is /var/log/jellyfin/jellyfin*.log. The published log_*.log example would match nothing |
| Failed Jellyfin logins | None in the retained logs | Parser format check happens in 4C with a deliberate test |
| Firewall backend | iptables on nf_tables | nftables bouncer package planned. Changed at install time, see 4D as executed |
| SSH | openssh-server installed and active, password authentication on, root login key-only, one user, **** | Harden to key-only before relying on it |
| fail2ban on VM 200 | Active, one jail, sshd, zero failures ever | Coexists with CrowdSec. Separate nftables tables and different services watched |
| Disk | 162 GB free | No constraint |
| Console display | Showed the display as uninitialized. Cause: the GDM login screen idle for 6 hours blanked the screen and Wayland switched the virtual display off. No one was logged in | Harmless. A keypress woke it. Confirms no desktop session is disturbed by this work |

## Execution Status

Executed September 21 to 28, 2026.

| Step | Status | Evidence |
|---|---|---|
| 4A.0 Address pinning | Done | Pool moved to .101 through .200, static mapping for 10.10.50.100, lease renewed under the mapping |
| 4A.0 SSH hardening | Done | Password and root login off, verified with sshd -T, forced password login denied with publickey only |
| 4A Caddy logging | Done | Real client addresses logged, Authorization redacted, token grep empty. One outage, see pitfalls |
| 4B CrowdSec | Done | Caddy log 430 of 431 lines parsed, global simulation on for the review week, Pushover test received. Bouncer deferred to 4D |
| Part W, W1 to W7 | Done | First successful off-network handshake, confirmed by packet capture on WAN. Jellyfin and Proxmox reached over the tunnel. 10.10.55.4 exempt from the Proxmox fail2ban jail |
| 5A Patching | Done | Jellyfin [version] current, [version] blocked by pin, Jellyfin and Caddy origins accepted by unattended-upgrades dry run |
| 5B Networking | Done | LAN subnets loaded as 10.10.65.0/24 and 10.10.55.4/32 |
| 4C Jellyfin log | Done | Simulated ban from LePresidente/jellyfin-bf on a deliberate test, proving the parser reads Jellyfin [version] logs. A real scanner, ***.***.***.***, caught by http-admin-interface-probing within the first hour |
| 5C Accounts | Done | Everyday account created and in use on the phone and Roku. Both hidden admin accounts have remote access off |
| 5D Tests | Done, five of five passed | Admin accepted from home, refused from cellular with the log line "remote access disabled and user not in local network", and accepted from cellular over the VPN. Everyday account works from cellular. Roku plays at home on the everyday account. The reported enforcement bug does not affect [version] |
| W8 Laptop retest | Done | Root cause of the August failure found and fixed. See W8 below |
| W9 Profile rules | Done | Aliases built, FULL and ADMIN rules added, the any to any rule disabled, negative test confirmed in the firewall log. Disabled rule deleted September 28 |
| W10 First GLPI user | Not started | Ready whenever needed, W9 is the prerequisite |
| 4D Enforcement | Done September 28, three checks open | Simulation review clean, bouncer installed September 22, ban length fixed, simulation disabled, reboot persistence proven, alerts routed through Wazuh. Open: first enforced ban from live traffic, redaction recheck, whitelist metrics. See 4D as executed |
| Pushover credential rotation | Done September 28 | Exposed during 4D, rotated, both senders verified. See 4D as executed |

## Remaining Execution-Time Checks

| Unknown | Result |
|---|---|
| Header names as Caddy logs them | Browser traffic uses Authorization, already redacted. X-Jmsfusion-Username found. Native app headers recheck still open, see 4D as executed |
| Acquisition files CrowdSec generates | Resolved. Caddy read as a file, no journal duplicate |
| Whether simulated alerts trigger notifications | Resolved. A batched summary of five simulated alerts arrived, including two real exploit scanners, ***.***.***.*** trying CVE-2021-41773 and ***.***.***.*** trying a Netgear remote code execution exploit |
| CrowdSec Jellyfin parser and whitelist on [version] | Parser resolved in 4C. No Roku or Swiftfin false positives appeared in the simulation week's alerts. Whitelist match counts not yet checked |
| Tunnel handshake from cellular | Resolved in W6 |
| Remote access bug on [version] | Resolved. Setting is enforced |

## Part W: WireGuard on the iPhone

### W0. What is already established

From the original build on August 26, 2026:

| Item | Value |
|---|---|
| Tunnel | tun_wg0, Home Lab Remote Access |
| Tunnel address | 10.10.55.1/24 |
| Listen port | UDP **** |
| Interface assignment | WIREGUARDVPN, OPT12 |
| WAN rule | Pass UDP **** |
| WIREGUARDVPN rule | Rule 171, pass from the tunnel to 10.10.50.0/24 |
| Bogon blocking | Disabled on WIREGUARDVPN |
| Laptop peer | 10.10.55.2/32, with a pre-shared key |
| Former desktop peer | 10.10.55.3, removed after a duplicate address conflict |
| Public hostname | ******** |

The tunnel has never been proven from outside the home network. The laptop's test from a phone hotspot timed out with no handshake. Carrier blocking of UDP **** was suspected, and a port change was proposed but never made.

Nobody else uses the tunnel. Remote GLPI access for another person was planned as a web address, then deferred in favor of Cloudflare Tunnel with Access, with a WireGuard peer as the second choice. That decision is still open and outside this plan.

### W1. The iPhone is the first real off-network test

The phone gets 10.10.55.4/32. The address 10.10.55.3 is skipped because of its conflict history.

The phone is the easiest device to test from cellular, so its result also diagnoses the August failure:

If the phone completes a handshake from cellular, the tunnel and WAN side are sound, and the laptop's failure was specific to the laptop's configuration.

If the phone also fails, the fault is on the WAN side, and W6 diagnoses it with evidence rather than guesswork.

### W2 to W5. Add the phone using the peer runbook

Follow runbook-wireguard-phone-peer.md, Adding a Phone, Steps 1 through 7, with address 10.10.55.4 and profile ADMIN. Skip Step 4, since the profile aliases do not exist yet and rule 171 covers the phone until the one-time setup in W9.

The runbook generates the phone's keys on the host in memory and transfers them by QR code, instead of generating them on the phone. That avoids typing keys by hand and keeps a pre-shared key on the peer, matching the laptop.

### W6. Test from cellular, with diagnostics ready

Turn WiFi off on the phone. Before connecting, open these on the PC so the attempt is captured:

pfSense, Status, then WireGuard, to watch for a handshake on the iPhone-Chris peer.

pfSense, Status, then System Logs, then Firewall, filtered for port ****.

pfSense, Diagnostics, then Packet Capture, on the WAN interface, UDP, port ****, started just before connecting.

Then connect the tunnel on the phone and open Jellyfin by its local address in the phone's browser.

Reading the result:

| Observation | Meaning | Next step |
|---|---|---|
| Handshake, and Jellyfin loads | Working | Continue to W7 |
| Packets in the capture, no handshake | Traffic arrives but keys or the pre-shared key do not match | Recheck both public keys and the pre-shared key |
| No packets in the capture | Traffic never reaches pfSense | Check that the hostname resolves to the current WAN address, then consider a port change |
| Handshake, but Jellyfin does not load | Tunnel works, routing or rules do not | Check the phone's Allowed IPs and rule 171 |

If a port change turns out to be needed, UDP 443 is ruled out. Prep confirmed Caddy serves HTTP/3 on UDP 443 and pfSense forwards UDP 443 to it.

### W7. Exemptions for the phone

Runbook Step 9: add 10.10.55.4/32 to the Proxmox fail2ban ignore list. The Jellyfin LAN Networks entry is made in Phase 5B.

### W7 detail. Stop the VPN from triggering fail2ban on the host

HOST, add only this phone's tunnel address to the Proxmox jail's ignore list:

```bash
cp /etc/fail2ban/jail.local /etc/fail2ban/jail.local.bak-w7
```

```bash
sed -i 's|^ignoreip = .*|& 10.10.55.4/32|' /etc/fail2ban/jail.local
```

```bash
grep -n "ignoreip" /etc/fail2ban/jail.local
```

```bash
systemctl restart fail2ban
```

### W8. Retest the laptop

As executed, September 22, 2026. The laptop failed again from the hotspot, and the packet capture showed why: handshake initiations of 148 bytes arriving at pfSense every five seconds, with no reply. Traffic reached the firewall, so the carrier and the port were never the problem, contrary to the August theory.

The running tunnel showed only one peer:

```
wg show tun_wg0
```

The laptop's peer was absent. Its entry existed in the pfSense configuration and was enabled, but WireGuard would not load it. The written tunnel configuration showed the reason:

```
grep -E "^\[Peer\]|AllowedIPs|PublicKey" /usr/local/etc/wireguard/tun_wg0.conf
```

The laptop peer's public key was the tunnel's own public key. Because a public key is derived from its private key, this meant the laptop had been configured in August with the server's private key rather than one of its own. The laptop was presenting itself as the server, and WireGuard discards a peer that claims to be the interface itself, silently.

Fix: a new empty tunnel was created in the laptop's WireGuard app, which generates a fresh private key locally. Its new public key was entered in the pfSense peer, a new pre-shared key was generated, and the laptop's configuration was completed with the tunnel's public key as the peer, address 10.10.55.2/32, AllowedIPs 10.10.50.0/24, and the endpoint. The old tunnel was deleted from the laptop.

Result: handshake succeeded from the hotspot. Proxmox, VM 200, VM 201, and VM 202 all reachable. VM 102 at 10.10.50.103 served its web page and accepted an SSH key that was added during this step, both of which prove the FULL profile rule, since neither port is in the ADMIN port list. No blocked entries from 10.10.55.2 appeared in the firewall log.

Note on addresses: the coursework virtual machines use DHCP and do not follow the VMID convention. VM 101 is at 10.10.50.102 and VM 102 is at 10.10.50.103. VM 101 does not answer Remote Desktop over the tunnel, most likely because it is not enabled or is restricted to its own subnet. It was left alone as graded coursework, and its console remains reachable through Proxmox on ****.

### W9. One-time profile setup

As executed, September 22, 2026.

Finding before the change: the existing rule, described in August notes as passing tunnel traffic to 10.10.50.0/24, actually had a destination of any. Every peer on the tunnel could reach every network the firewall routes, including management, switching, cameras, and storage. Only each device's own AllowedIPs setting limited it, which a device owner can change.

The WireGuard interface group tab was checked first and was empty. This matters because Netgate documents that rules on an interface group tab are consulted before rules on a member interface tab, and a pass rule on the group cannot be overridden by an interface rule.

Built: host aliases WG_PEERS_FULL with 10.10.55.2, WG_PEERS_ADMIN with 10.10.55.4, WG_ADMIN_HOSTS with 10.10.50.10, 10.10.50.100, 10.10.50.201, and 10.10.50.202, and port alias WG_ADMIN_PORTS with 22, 443, ****, and ****. Every alias and every entry carries a description.

Rules on WIREGUARDVPN, in order: FULL peers to 10.10.50.0/24 any protocol, then ADMIN peers to WG_ADMIN_HOSTS on WG_ADMIN_PORTS over TCP. The old rule was disabled rather than deleted, with its description changed to record why.

Verified from the phone on cellular, after reconnecting the tunnel: Jellyfin on ****, the Proxmox interface on ****, and GLPI over HTTPS all loaded. GLPI on port 80 failed, and the firewall log recorded repeated blocks from 10.10.55.4 to 10.10.50.201 port 80 by the default deny rule. Same host, allowed port reachable and unlisted port refused, which is the proof the profile limits access rather than only granting it.

Side effects accepted: ADMIN peers are TCP only, so ping from the phone no longer works, and the pfSense web interface is not in the admin host list, so it is not reachable over the VPN. Adding either is a deliberate change.

Deletion of the superseded rule, as executed September 28, 2026. After a week of stable operation on the profile rules, the pfSense configuration was downloaded as a backup under Diagnostics, Backup and Restore, then the disabled "Allow WireGuard to LAN" rule was deleted from the WIREGUARDVPN tab and the change applied. Verified from the phone on cellular with the tunnel on: Jellyfin at 10.10.50.100:**** and GLPI at https://10.10.50.201 both loaded, so the profile rules carry the traffic on their own.

### W10. First GLPI user

Runbook, Adding a Phone, with address 10.10.55.5 and profile GLPI. The negative test in Step 8, Proxmox unreachable from that phone, is required.

Two items to settle at that point: whether GLPI's certificate triggers a browser warning on the phone, and changing GLPI's application URL under Setup, then General, to its internal address, so links in ticket notifications work over the VPN.

If W10 works, GLPI stays off the public internet. The public glpi subdomain through Caddy is not built, and the Cloudflare Tunnel option is closed.

### Part W screenshots

phaseW-01-pfsense-peer.png, keys redacted, see the runbook's screenshot list for per-device captures

phaseW-02-iphone-tunnel-config.png, keys hidden

phaseW-03-packet-capture.png, taken during the cellular attempt

phaseW-04-handshake-status.png, taken while on cellular

phaseW-05-jellyfin-over-vpn.png

phaseW-10-rules-before-delete.png, the WIREGUARDVPN tab with the disabled rule, before deletion

phaseW-11-rules-after-delete.png, the tab after deletion

## Phase 4A: Caddy Access Logging with Redaction

### 4A.0 Pin VM 200's address and harden SSH

Two prerequisites found during prep.

Pin the address. pfSense refuses a static mapping inside the DHCP pool, and 10.10.50.100 is the pool's first address, so move the pool start up by one and reserve .100. Nothing changes address.

HOST, VM 200's network card address:

```bash
qm config 200 | grep ^net0
```

pfSense, Services, then DHCP Server, on the server VLAN interface: change the range start from 10.10.50.100 to 10.10.50.101 and save. Then add a static mapping with VM 200's MAC address, IP 10.10.50.100, and description Jellyfin VM 200.

Verify on pfSense under Status, then DHCP Leases, that VM 200 shows as static at 10.10.50.100 after its next renewal, which happens within the hour.

Harden SSH to key-only. From the desktop, which already has an ed25519 key from the VM 102 work, add that public key to **** on VM 200. HOST, substituting the full public key line from the desktop's id_ed25519.pub:

```bash
qm guest exec 200 -- bash -c "install -d -m 700 -o **** -g **** /home/****/.ssh && echo 'PASTE_PUBLIC_KEY_LINE' >> /home/****/.ssh/authorized_keys && chown ****:**** /home/****/.ssh/authorized_keys && chmod 600 /home/****/.ssh/authorized_keys"
```

From the desktop, confirm key login works before changing anything else:

```bash
ssh ****@10.10.50.100
```

Then, in that SSH session, disable password and root logins with a drop-in file. OpenSSH uses the first value it reads for each setting, so a file named to sort early wins over any later file:

```bash
printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' | sudo tee /etc/ssh/sshd_config.d/10-hardening.conf
```

```bash
sudo sshd -t
```

```bash
sudo systemctl reload ssh
```

```bash
sudo sshd -T | grep -E '^(passwordauthentication|permitrootlogin|kbdinteractiveauthentication) '
```

All three must read no. Keep the current session open and open a second SSH session to confirm login still works before closing either. If anything goes wrong, the guest agent from the host is a recovery path that does not depend on SSH.

### 4A.1 Pre-flight

Completed during prep. See Prep Results. The Caddyfile contains one site proxying to 127.0.0.1:****, and no logrotate rule exists for Caddy.

### 4A.2 Add the log block

Back up first:

```bash
sudo cp /etc/caddy/Caddyfile /etc/caddy/Caddyfile.bak-phase4
```

The finished Caddyfile, with only the log block new:

```
******** {
    log {
        output file /var/log/caddy/access.log
        format filter {
            wrap json
            fields {
                request>uri query {
                    replace api_key REDACTED
                    replace ApiKey REDACTED
                }
                request>headers>X-Emby-Token delete
                request>headers>X-Mediabrowser-Token delete
                request>headers>X-Emby-Authorization delete
                request>headers>X-Jmsfusion-Username delete
            }
        }
    }
    reverse_proxy 127.0.0.1:****
}
```

The Authorization header, which newer Jellyfin clients use, is already redacted by Caddy. The filter covers the older vendor headers and query parameters that Caddy does not know are sensitive.

### 4A.3 Validate, then restart

```bash
sudo -u caddy caddy validate --config /etc/caddy/Caddyfile
```

Run validation as the caddy user. During execution, validating as root created /var/log/caddy/access.log owned by root with mode 600, the caddy service could not open it, and Caddy failed to start with permission denied, taking remote Jellyfin offline for about two minutes. The fix was restoring ownership:

```bash
sudo chown caddy:caddy /var/log/caddy/access.log
```

A reload does not apply output file changes, so restart:

```bash
sudo systemctl restart caddy
```

```bash
systemctl is-active caddy
```

Jellyfin is unavailable through Caddy for a few seconds during the restart. Home devices connecting by local address are unaffected.

### 4A.4 Verify the log and prove the redaction

Browse Jellyfin through the public hostname from the phone on cellular for a minute, including starting a video, so the log contains real client traffic.

```bash
sudo tail -1 /var/log/caddy/access.log | python3 -m json.tool
```

Confirm the real public client address appears, not 127.0.0.1.

Confirm no token survives anywhere in the log. Any output is a failure:

```bash
sudo grep -o -i -E '(api_?key|token)[^,}]{0,80}' /var/log/caddy/access.log | grep -v -i redacted | head
```

If anything prints, it shows the exact field name or spelling to add to the filter. Add it, restart, and repeat until the command prints nothing.

### Phase 4A screenshots

phase4-01-caddyfile-log-block.png

phase4-02-caddy-validate.png

phase4-03-access-log-entry.png, public addresses blurred

phase4-04-redaction-proof.png, the empty grep result

## Phase 4B: CrowdSec, Bouncer, and Notifications

### 4B.1 Install the engine

VM 200:

```bash
curl -s https://install.crowdsec.net | sudo sh
```

```bash
sudo apt install crowdsec
```

### 4B.2 Inspect what the installer configured

```bash
ls -la /etc/crowdsec/acquis.d/ /etc/crowdsec/acquis.yaml 2>/dev/null
```

```bash
sudo cat /etc/crowdsec/acquis.d/*.yaml /etc/crowdsec/acquis.yaml 2>/dev/null
```

Expected: a Caddy file source pointing at /var/log/caddy/*.log with type caddy, plus the Linux system logs. If a Caddy journal source also appears, remove it, since reading the same traffic twice causes false positives.

### 4B.3 Collections and the Jellyfin whitelist

```bash
sudo cscli collections list
```

```bash
sudo cscli collections install crowdsecurity/caddy
```

```bash
sudo cscli parsers install crowdsecurity/jellyfin-whitelist
```

The whitelist exists because Jellyfin's Roku and Swiftfin apps routinely request images that do not exist, and the resulting 404s trigger http-probing bans.

### 4B.4 Simulation mode on

```bash
sudo cscli simulation enable --global
```

```bash
sudo systemctl reload crowdsec
```

```bash
sudo cscli simulation status
```

In global simulation, decisions are recorded as simulated bans and nothing is blocked.

### 4B.5 Confirm log acquisition

```bash
sudo cscli metrics show acquisition
```

The Caddy log must show lines read and parsed. If lines are read but not parsed, the parser does not match the format, and nothing downstream works.

### 4B.6 Firewall bouncer

Moved to 4D.2. Simulation mode covers decisions made by CrowdSec's own scenarios, but a bouncer would likely enforce the downloaded community blocklist regardless. Installing it only at enforcement time means the simulation week blocks nothing at all.

### 4B.7 Pushover notifications, batched

Superseded September 28. The http_pushover notification below was removed from profiles.yaml and its configuration file deleted when CrowdSec alerts were moved to the Wazuh route. See 4D as executed. Kept here as the record of how the simulation week's alerts were delivered.

Write the configuration with placeholders, then enter the real keys with nano so they never enter shell history:

```bash
sudo test -f /etc/crowdsec/notifications/http.yaml.bak || sudo cp /etc/crowdsec/notifications/http.yaml /etc/crowdsec/notifications/http.yaml.bak
```

The test skips the copy if a backup already exists, so a rerun cannot overwrite the original. During execution, a rerun did exactly that.

```bash
sudo tee /etc/crowdsec/notifications/http.yaml > /dev/null << 'EOF'
type: http
name: http_pushover
log_level: info
group_wait: 1h
group_threshold: 50
format: |
  {"token":"REPLACE_API_TOKEN","user":"REPLACE_USER_KEY","title":"CrowdSec Ubuntu-RIP-01","message":"{{len .}} alerts. {{range $i, $a := .}}{{if lt $i 5}}{{range $a.Decisions}}{{.Value}} {{.Scenario}}; {{end}}{{end}}{{end}}"}
url: https://api.pushover.net/1/messages.json
method: POST
headers:
  Content-Type: application/json
EOF
```

```bash
sudo nano /etc/crowdsec/notifications/http.yaml
```

```bash
sudo chmod 600 /etc/crowdsec/notifications/http.yaml
```

The template lists at most five decisions, keeping the message under Pushover's length limit.

Add the notification to the IP remediation profile. Open the profiles file and under default_ip_remediation, add a notifications key listing http_pushover:

```bash
sudo nano /etc/crowdsec/profiles.yaml
```

Test before trusting it:

```bash
sudo cscli notifications test http_pushover
```

```bash
sudo systemctl reload crowdsec
```

A test notification should reach the phone.

### Phase 4B screenshots

phase4-05-acquisition-files.png

phase4-06-metrics-acquisition.png

phase4-07-simulation-status.png

phase4-08-bouncer-nft-table.png

phase4-09-notification-test-phone.png

## Phase 5A: Jellyfin Patching and Safe Automatic Updates

### 5A.1 Current state

VM 200:

```bash
dpkg -l | grep -i jellyfin
```

```bash
apt-cache policy jellyfin jellyfin-server
```

Prep found Jellyfin [version] installed and already the candidate, from origin Jellyfin with codename noble. Rerun these on execution day only to confirm nothing changed.

### 5A.2 Safety before any upgrade

HOST, snapshot VM 200:

```bash
qm snapshot 200 pre-phase5 --description "Before Jellyfin patching"
```

Jellyfin's own guidance for upgrades is to stop Jellyfin and back up the data and configuration directories. Copy /var/lib/jellyfin and /etc/jellyfin to a location on the host. The movie library itself lives on the host already and is not touched.

### 5A.3 Block major versions

Jellyfin is on its current major line, so block the next major line. Version strings look like [version], so the pattern [version] matches the next major line:

```bash
sudo tee /etc/apt/preferences.d/jellyfin-major-hold > /dev/null << 'EOF'
Package: jellyfin jellyfin-server jellyfin-web
Pin: version [version]
Pin-Priority: -1
EOF
```

```bash
apt-cache policy jellyfin
```

The candidate must stay [version]. When a [version] version is published, it will appear with a priority of -1 and never install automatically. Upgrading to 13 becomes a planned change with a snapshot, a backup, and a Roku compatibility check, then this pin is edited to block 14.x.

### 5A.4 Update within the current line

Nothing to do at prep time, since [version] is current. On execution day, apply any newer [version] point release the same way unattended-upgrades will from then on:

```bash
sudo apt update
```

```bash
sudo apt install --only-upgrade jellyfin jellyfin-server jellyfin-web
```

```bash
systemctl is-active jellyfin
```

Confirm playback works from a Roku before continuing.

The package jellyfin-ffmpeg7 shows as removed with configuration files left behind, from the move to jellyfin-ffmpeg8. Purging it is optional cleanup:

```bash
sudo apt purge jellyfin-ffmpeg7
```

### 5A.5 Automatic point releases

Add the Jellyfin and Caddy repositories to the allowed origins, using the exact origin identifiers from prep. Matching the Jellyfin origin covers the whole repository, including jellyfin-ffmpeg8, so dependency upgrades do not fail. Matching Caddy by origin rather than by site matters, because the Cloudsmith site hosts many unrelated repositories:

```bash
printf 'Unattended-Upgrade::Origins-Pattern { "origin=Jellyfin,codename=noble"; "origin=cloudsmith/caddy/stable,archive=any-version"; };\n' | sudo tee -a /etc/apt/apt.conf.d/51unattended-upgrades-local
```

```bash
apt-config dump | grep -A3 Origins-Pattern
```

```bash
sudo unattended-upgrade --dry-run --debug 2>&1 | grep -i -E "jellyfin|allowed origins"
```

The allowed origins line must include both patterns.

### Phase 5A screenshots

phase5-01-jellyfin-version-before.png

phase5-02-apt-pin-policy.png

phase5-03-jellyfin-version-after.png

phase5-04-uu-dry-run-jellyfin.png

## Phase 5B: Jellyfin Networking

As executed: Known Proxies was already configured, with 127.0.0.1 and ::1, since March 2026 when Caddy was first set up. Jellyfin was already logging real client addresses before this phase, so the Known Proxies problem described in Why This Order did not exist on this server. Only LAN Networks needed changing. The value entered in the dashboard did not persist, so network.xml was edited directly with Jellyfin stopped, using a backup taken once and an XML validity check before writing. Jellyfin [version] loaded exactly the two configured subnets and did not add 127.0.0.0/8. The dashboard procedure below is kept for reference.

The command that was used:

```bash
sudo bash -euo pipefail << 'EOF'
F=/etc/jellyfin/network.xml
test -f "$F.bak-phase5" || cp -p "$F" "$F.bak-phase5"
systemctl stop jellyfin
python3 - << 'PY'
import xml.dom.minidom
p = "/etc/jellyfin/network.xml"
s = open(p, encoding="utf-8").read()
assert s.count("<LocalNetworkSubnets />") == 1, "expected empty LocalNetworkSubnets"
new = "<LocalNetworkSubnets>\n    <string>10.10.65.0/24</string>\n    <string>10.10.55.4/32</string>\n  </LocalNetworkSubnets>"
s = s.replace("<LocalNetworkSubnets />", new)
xml.dom.minidom.parseString(s.encode("utf-8"))
open(p, "w", encoding="utf-8").write(s)
PY
chown jellyfin:jellyfin "$F"
systemctl start jellyfin
sleep 25
grep -n -A3 "LocalNetworkSubnets" "$F"
grep -h "LAN subnets" /var/log/jellyfin/jellyfin*.log | tail -2
systemctl is-active jellyfin
EOF
```

Devices on other VLANs that connect to Jellyfin directly are now treated as remote. They still work through everyday accounts, but any remote bitrate limit applies. Add their subnets to LAN Networks if needed.


Jellyfin dashboard, Networking:

Known Proxies: 127.0.0.1, since Caddy reaches Jellyfin over localhost.

LAN Networks: 10.10.65.0/24 and 10.10.55.4/32, the phone's tunnel address. Not the whole tunnel subnet, so any future peer does not count as local automatically.

Allow remote connections to this server: left on. The everyday account needs it for sharing.

Save, then restart Jellyfin, since network settings are read at startup:

```bash
sudo systemctl restart jellyfin
```

Verify Jellyfin loaded the definitions:

```bash
sudo grep -h "Defined LAN" /var/log/jellyfin/*.log | tail -2
```

Then the check that everything later depends on. From the phone on cellular without the VPN, open Jellyfin through the public hostname, then:

```bash
sudo grep -h -E "IP: " /var/log/jellyfin/*.log | tail -5
```

The address shown must be the phone's public address. If it shows 127.0.0.1, Known Proxies is wrong, and Phases 5C, 5D, and 4C would all silently fail. Stop and fix it here.

### Phase 5B screenshots

phase5-05-networking-settings.png

phase5-06-lan-defined-log.png

phase5-07-real-client-ip-log.png, addresses blurred

## Phase 5C: Jellyfin Accounts

Create a break-glass administrator with a different name and a long unique password stored in your password manager. Test it at home before changing the primary administrator.

On both administrator accounts:

Allow remote connections to this server: off.

Hide this user from login screens: on, so usernames are not offered to anyone who reaches the login page.

Failed login attempts before lockout: left at the default of 5 for administrators.

On the everyday account:

Administrator: off.

Allow remote connections: on.

Remove or disable any account nobody uses.

Record the recovery procedure now, before it is needed. If both administrators are ever locked out, Jellyfin's troubleshooting documentation describes stopping Jellyfin and resetting the lockout directly in its database. Copy that procedure into the repository notes.

### Phase 5C screenshots

phase5-08-user-list.png, names blurred

phase5-09-admin-remote-off.png

## Phase 5D: Access Test Matrix

Every row must pass. Record the result of each.

| Test | Network | Account | Expected result |
|---|---|---|---|
| 1 | Home WiFi | Administrator | Login succeeds |
| 2 | Cellular, VPN off | Administrator | Login fails |
| 3 | Cellular, VPN on | Administrator | Login succeeds |
| 4 | Cellular, VPN off | Everyday account | Login and playback succeed |
| 5 | Home WiFi | Roku | Browsing and playback normal |

For test 2, the refusal must also appear in the log, because a failed login alone could be a mistyped password:

```bash
sudo grep -h "remote access disabled" /var/log/jellyfin/*.log | tail -2
```

### If test 2 fails

That is the reported enforcement bug. The fallback controls remain in place regardless: a hidden administrator username, a long unique password, the lockout threshold, and, after Phase 4C, CrowdSec banning repeated failures. Record it in the risk register as an open item and retest after each Jellyfin update.

### Phase 5D screenshots

phase5-10-remote-refused-log.png, the test 2 proof

phase5-11-vpn-admin-success.png

## Phase 4C: CrowdSec Reads the Jellyfin Log

Only after Phase 5B shows real client addresses.

### 4C.1 Find the real log names

Settled in prep. Files are named like jellyfin20260921.log. The published example path, /var/log/jellyfin/log_*.log, would match nothing on this install. A hidden empty file named .jellyfin-log also exists, and the glob below correctly skips it.

### 4C.2 Acquisition and collection

Using the glob that matches the files found:

```bash
sudo tee /etc/crowdsec/acquis.d/jellyfin.yaml > /dev/null << 'EOF'
filenames:
  - /var/log/jellyfin/jellyfin*.log
labels:
  type: jellyfin
EOF
```

```bash
sudo cscli collections install LePresidente/jellyfin
```

```bash
sudo systemctl reload crowdsec
```

### 4C.3 Prove parsing on a real line

Take a real failed login line from the log and explain it:

```bash
sudo grep -h "Authentication request" /var/log/jellyfin/*.log | tail -1
```

```bash
sudo cscli explain --log "PASTE_THE_LINE_HERE" --type jellyfin
```

Then confirm the file itself is being read, which is the failure one user reported, where explain worked but the file was never picked up:

```bash
sudo cscli metrics show acquisition
```

### 4C.4 Test brute-force detection safely

From a laptop tethered to the phone's cellular hotspot, fail six logins in under two minutes using a username that does not exist. A nonexistent username cannot lock any real account.

```bash
sudo cscli decisions list
```

Expect a simulated ban from the Jellyfin brute-force scenario against the hotspot's public address.

### Phase 4C screenshots

phase4-10-jellyfin-acquisition.png

phase4-11-cscli-explain.png

phase4-12-simulated-bf-decision.png

## Phase 4D: Simulation Review and Enforcement

### 4D.1 One week in simulation

Review the simulated decisions a few times during the week:

```bash
sudo cscli decisions list
```

```bash
sudo cscli alerts list
```

Look for any address you recognize: family members, a phone carrier's range, or your workplace. Each one is a false positive to whitelist before enforcement, not after.

Rerun the redaction check against a week of mixed traffic. The first check covered only browser traffic, which sends its token in the Authorization header. Native apps may use the older headers or the api_key parameter:

```bash
sudo grep -o -i -E '(api_?key|token)[^,}]{0,80}' /var/log/caddy/access.log | grep -v -i redacted | head
```

Any output means a spelling the filter misses. Add it, validate as the caddy user, and restart.

Check whether the Jellyfin whitelist has matched anything:

```bash
sudo cscli metrics show acquisition
```

The Lines whitelisted column for the Caddy log shows whether Roku or Swiftfin 404 requests were caught.

### 4D.2 Install the bouncer and turn enforcement on

```bash
iptables -V
```

If the output mentions nf_tables, nftables is the real packet filter:

```bash
sudo apt install crowdsec-firewall-bouncer-nftables
```

```bash
sudo cscli bouncers list
```

```bash
sudo nft list tables
```

Expect a CrowdSec table. The default whitelist covers 127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, and 192.168.0.0/16, so no home device, server, or VPN address can be banned.

Then turn off simulation:

```bash
sudo cscli simulation disable --global
```

```bash
sudo systemctl reload crowdsec
```

### 4D.3 Prove a real ban

From the laptop on the phone's hotspot, generate probing traffic against the public hostname:

```bash
for i in $(seq 1 30); do curl -s -o /dev/null "https://YOUR_HOSTNAME/probe-test-$i"; done
```

Then on VM 200:

```bash
sudo cscli decisions list
```

A real ban, not simulated, should appear, and the laptop should now fail to connect. Remove it right away, since cellular addresses are often shared:

```bash
sudo cscli decisions delete --ip HOTSPOT_PUBLIC_IP
```

### Phase 4D screenshots

phase4-13-simulation-week-review.png

phase4-14-enforced-ban.png

phase4-15-unban.png

## 4D As Executed

### Firewall bouncer, September 22

Installed before the review week ended, while simulation stayed on. The full session is recorded in CrowdSec_Firewall_Bouncer_Session_2026-09-22.txt.

Deviation from 4D.2: the iptables variant, crowdsec-firewall-bouncer-iptables [version], was installed instead of the nftables variant. VM 200 runs UFW on iptables-nft, and nftables warned that the ip filter table is managed by iptables-nft and should not be modified directly. The iptables variant integrates with UFW without manual nftables rules. It hooks CROWDSEC_CHAIN into INPUT at rule 1, polls the local API at 127.0.0.1:**** every 10 seconds, and logs to /var/log/crowdsec-firewall-bouncer.log.

Behavior during the remaining simulation days, as predicted in 4B.6: community blocklist decisions were enforced immediately through the bouncer's ipsets, while CrowdSec's own scenario decisions stayed simulated. A manual ban on the documentation address 192.0.2.123 proved enforcement end to end and was then deleted.

The API key generated at install time was shown during troubleshooting, so it was rotated: a new registration, cs-firewall-bouncer-20260922, replaced cs-firewall-bouncer-1790102549, which was deleted along with the backup file holding the old key.

On September 23, a UFW reload was confirmed not to remove CROWDSEC_CHAIN, and the bouncer configuration was confirmed at mode 600, owned by root.

### Simulation review, September 28

VM 200:

```bash
sudo cscli simulation status
```

```bash
sudo cscli decisions list
```

```bash
sudo cscli alerts list
```

Global simulation was confirmed enabled. Over the six days, 45 alerts came from 29 external addresses, all public internet scanning: cloud providers, Censys, repeated CVE-2021-41773 Apache path traversal attempts, sensitive file and admin interface probing, and one Netgear remote code execution attempt. No alert involved a 10.10.x address, a WireGuard peer, or the home public address.

The only alerts against a known source were three from a Verizon Wireless address on September 21 at 8:52 PM Central, from the jellyfin-bf and http-generic-401-bf scenarios. These were our own deliberate Jellyfin lockout test, making them true positives. No whitelist was added: carrier addresses rotate, so whitelisting that address would protect nothing.

### Ban length fix

The ban-length edit recorded on September 23 was not in the file. Both duration_expr lines were still the stock commented defaults:

```
8:#duration_expr: Sprintf('%dh', (GetDecisionsCount(Alert.GetValue()) + 1) * 4)
25:#duration_expr: Sprintf('%dh', (GetDecisionsCount(Alert.GetValue()) + 1) * 4)
```

The earlier crowdsec -t had passed because a commented line is valid configuration. Bans were therefore still a flat 4 hours.

Backup, then the edit:

```bash
sudo cp /etc/crowdsec/profiles.yaml /etc/crowdsec/profiles.yaml.bak-20260928
```

The first attempt wrote the active line indented three spaces, inside the ban decision. Validation refused it:

```
FATAL while loading profiles for LAPI: while decoding /etc/crowdsec/profiles.yaml: yaml: unmarshal errors:
  line 3: field duration_expr not found in type models.Decision
```

duration_expr is a profile-level directive, a sibling of filters, decisions, and notifications, not a field of the decision. CrowdSec was not restarted during the failed attempt, so it kept running the configuration it had loaded. The indent was removed:

```bash
sudo sed -i "s|^   duration_expr:|duration_expr:|" /etc/crowdsec/profiles.yaml
```

```bash
sudo grep -n "duration_expr" /etc/crowdsec/profiles.yaml
```

```
8:duration_expr: Sprintf('%dh', (GetDecisionsCount(Alert.GetValue()) + 1) * 24)
25:duration_expr: Sprintf('%dh', (GetDecisionsCount(Alert.GetValue()) + 1) * 24)
```

```bash
sudo crowdsec -t
```

Validation passed with no output. Both the IP and range profiles now ban for 24 hours on a first offense, 48 on the second, and so on.

### Enforcement

```bash
sudo cscli simulation disable --global
```

```bash
sudo systemctl restart crowdsec
```

A restart rather than a reload, so the profile change and the simulation change load together. The service's own pre-start configuration test returned status 0. Enforcement live at 12:50:56 CDT.

```bash
sudo cscli simulation status
```

Returned global simulation: disabled. The bouncer registration cs-firewall-bouncer-20260922 showed as valid with a pull within seconds, and CROWDSEC_CHAIN sat at INPUT rule 1.

### Reboot persistence

VM 200 was rebooted, then:

```bash
systemctl is-active crowdsec crowdsec-firewall-bouncer caddy jellyfin
```

```bash
sudo iptables -L INPUT -n --line-numbers | grep CROWDSEC
```

```bash
sudo cscli bouncers list
```

```bash
sudo cscli simulation status
```

All four services active, CROWDSEC_CHAIN back at INPUT rule 1, the bouncer pulling again after the reboot, and simulation still disabled. This closes the persistence check opened on September 23.

### Alerts routed through Wazuh

Design: CrowdSec's File notification plugin writes each alert as one JSON line to a file on VM 200. The Wazuh agent on VM 200 reads that file. Custom rules on the manager match the lines, and a level 10 match fires the existing Pushover integration. Every CrowdSec event is now stored alongside the rest of the security data, and ban alerts reach the phone through the same path as every other alert.

The plugin runs as an unprivileged user. Checked first:

```bash
sudo grep -A3 "plugin_config" /etc/crowdsec/config.yaml
```

```
plugin_config:
  user: nobody
  group: nogroup
```

The stock log path is /tmp, which is cleared on reboot, so a dedicated folder owned by that user was created:

```bash
sudo mkdir -p /var/log/crowdsec-notify
```

```bash
sudo chown nobody:nogroup /var/log/crowdsec-notify
```

```bash
sudo chmod 750 /var/log/crowdsec-notify
```

```bash
sudo cp /etc/crowdsec/notifications/file.yaml /etc/crowdsec/notifications/file.yaml.bak-20260928
```

The CrowdSec documentation gives a Wazuh-specific format that nests every field under a crowdsec key, because Wazuh reserves some top-level keys:

```bash
sudo tee /etc/crowdsec/notifications/file.yaml > /dev/null << 'EOF'
# Don't change this
type: file

name: file_default # this must match with the registered plugin in the profile
log_level: info

# Wazuh-compatible format: all fields nested under "crowdsec" to avoid Wazuh reserved top-level keys
format: |
  {{range . -}}
   { "crowdsec": { "time": "{{.StopAt}}", "program": "crowdsec", "alert": {{. | toJson }} }}
  {{ end -}}

log_path: "/var/log/crowdsec-notify/crowdsec_alerts.json"
rotate:
  enabled: true
  max_size: 500 # in MB
  max_files: 5
  max_age: 5
  compress: true
EOF
```

```bash
sudo cscli notifications test file_default
```

```bash
sudo tail -n 1 /var/log/crowdsec-notify/crowdsec_alerts.json
```

The test wrote one line with the expected structure, giving the field names for the rules: crowdsec.program, crowdsec.alert.scenario, crowdsec.alert.source.ip, and crowdsec.alert.simulated.

Manager rules, VM 202. Existing custom rules use 100001 and 100100 to 100104, so the CrowdSec rules take the 100200 block. The Pushover integration fires at level 10 and above.

```bash
sudo cp /var/ossec/etc/rules/local_rules.xml /var/ossec/etc/rules/local_rules.xml.bak-20260928
```

```bash
sudo tee -a /var/ossec/etc/rules/local_rules.xml > /dev/null << 'EOF'

<group name="local,crowdsec,">
  <rule id="100200" level="3">
    <decoded_as>json</decoded_as>
    <field name="crowdsec.program">^crowdsec$</field>
    <description>CrowdSec alert: $(crowdsec.alert.scenario) from $(crowdsec.alert.source.ip)</description>
  </rule>
  <rule id="100201" level="10">
    <if_sid>100200</if_sid>
    <field name="crowdsec.alert.simulated">^false$</field>
    <description>CrowdSec ban: $(crowdsec.alert.source.ip) for $(crowdsec.alert.scenario)</description>
    <group>crowdsec_ban,</group>
  </rule>
</group>
EOF
```

Rule 100200 catches every CrowdSec line quietly. Rule 100201 fires on non-simulated alerts. Only alerts that produced a ban reach the file, since the notification is attached to the ban profile. The rules were tested against the real test line before any restart:

```bash
sudo /var/ossec/bin/wazuh-logtest
```

The test line matched rule 100201 at level 10. The manager was restarted after the credential rotation below, which loaded the rules and the new credentials together.

Agent, VM 200. A separate ossec_config block was appended so the existing blocks stayed untouched:

```bash
sudo cp /var/ossec/etc/ossec.conf /var/ossec/etc/ossec.conf.bak-20260928
```

```bash
sudo tee -a /var/ossec/etc/ossec.conf > /dev/null << 'EOF'

<ossec_config>
  <localfile>
    <log_format>json</log_format>
    <location>/var/log/crowdsec-notify/crowdsec_alerts.json</location>
  </localfile>
</ossec_config>
EOF
```

```bash
sudo systemctl restart wazuh-agent
```

```bash
sudo grep "crowdsec_alerts" /var/ossec/logs/ossec.log | tail -n 3
```

The agent log showed Analyzing file for the alert file at 13:48:53. A second plugin test then produced a push on the phone through the full chain: plugin, agent, rule 100201, and the Pushover integration.

Switching real bans over. The profile still named http_pushover, so real bans would not yet have reached the file:

```bash
sudo cp /etc/crowdsec/profiles.yaml /etc/crowdsec/profiles.yaml.bak-20260928-2
```

```bash
sudo sed -i 's|^ - http_pushover$| - file_default|' /etc/crowdsec/profiles.yaml
```

```bash
sudo grep -n -A1 "^notifications:" /etc/crowdsec/profiles.yaml
```

```
14:notifications:
15- - file_default
```

```bash
sudo crowdsec -t
```

```bash
sudo systemctl restart crowdsec
```

The old HTTP notification configuration, which still held Pushover credentials, was then deleted along with its backup:

```bash
sudo rm /etc/crowdsec/notifications/http.yaml /etc/crowdsec/notifications/http.yaml.bak
```

Validation passed afterward, confirming nothing still referenced http_pushover.

### Pushover credential exposure and rotation

What happened. While reviewing the Wazuh Pushover integration on VM 202, a grep of the integration block in /var/ossec/etc/ossec.conf printed the api_key value, which holds the application token and user key, to the terminal. That output was shared in an AI-assisted working session, so both credentials were treated as exposed.

Scope. A search for a fragment of the exposed token, printing file paths only, found it in two places:

| Host | File | Use |
|---|---|---|
| VM 202 | /var/ossec/etc/ossec.conf | Wazuh custom-pushover integration |
| VM 200 | /etc/crowdsec/notifications/http.yaml | CrowdSec http_pushover notification |

The Proxmox host webhook used a different application token, confirmed by decoding its base64-stored configuration and counting matches without printing anything. It shared the same user key, which is account-wide.

Remediation:

1. The application token was regenerated and the user key reset in the Pushover dashboard, revoking both old values.
2. VM 202: the api_key value was replaced from values read into hidden shell variables, so neither appeared on screen or in shell history. Verified by a length check of 30 characters each, a match count of 1 for the new value, and 0 for the old token. wazuh-manager restarted and active.
3. Proxmox host: the webhook stores its values as secrets named token and user. Both were set on the Pushover target with pvesh, base64 encoded from hidden variables, putting the webhook on the same new token as Wazuh. Secret names verified intact afterward.
4. VM 200: http_pushover removed from profiles.yaml and http.yaml deleted, as above.

VM 202 commands:

```bash
read -rs NEWTOK
```

The new token is pasted at the empty prompt, then Enter.

```bash
read -rs NEWUSR
```

The new user key is pasted at the empty prompt, then Enter.

```bash
echo ${#NEWTOK} ${#NEWUSR}
```

```bash
sudo sed -i "s|<api_key>[^<]*</api_key>|<api_key>${NEWTOK}:${NEWUSR}</api_key>|" /var/ossec/etc/ossec.conf
```

```bash
sudo grep -c "<api_key>${NEWTOK}:${NEWUSR}</api_key>" /var/ossec/etc/ossec.conf
```

```bash
unset NEWTOK NEWUSR
```

```bash
sudo systemctl restart wazuh-manager
```

The length check matters: an empty paste would still let the sed and the match count succeed.

Proxmox host commands:

```bash
cp /etc/pve/priv/notifications.cfg /root/notifications-priv.cfg.bak-20260928 && chmod 600 /root/notifications-priv.cfg.bak-20260928
```

```bash
read -rs NEWTOK
```

```bash
read -rs NEWUSR
```

```bash
echo ${#NEWTOK} ${#NEWUSR}
```

```bash
pvesh set /cluster/notifications/endpoints/webhook/Pushover --secret "name=token,value=$(echo -n "$NEWTOK" | base64)" --secret "name=user,value=$(echo -n "$NEWUSR" | base64)"
```

```bash
unset NEWTOK NEWUSR
```

```bash
grep -oE "name=[^,]+" /etc/pve/priv/notifications.cfg
```

```bash
pvesh create /cluster/notifications/targets/Pushover/test
```

Before the update, the same test returned an HTTP 400 from Pushover, rejecting the reset user key. After the update, it returned without error.

Verification. Test pushes were received through the Wazuh route and accepted from the Proxmox webhook.

Lesson applied. Commands that read configuration holding credentials mask the value in the command itself, for example:

```bash
sudo grep -A10 "<integration>" /var/ossec/etc/ossec.conf | sed 's|<api_key>.*</api_key>|<api_key>REDACTED</api_key>|'
```

### Clearing a ban on yourself

With enforcement on, anyone who fails the Jellyfin login enough times from outside the network, including the owner, receives a 24 hour firewall ban on VM 200. The ban blocks VM 200 only. WireGuard terminates on pfSense and is unaffected, and tunnel addresses are private, so they are never banned.

Connect the phone or laptop to WireGuard, SSH to VM 200 at 10.10.50.100, then:

```bash
sudo cscli decisions list
```

```bash
sudo cscli decisions delete --ip BANNED_ADDRESS
```

BANNED_ADDRESS is the address shown in the decisions list. Expect this whenever the Jellyfin lockout is tested from cellular.

### Still open from 4D

| Item | Why it matters |
|---|---|
| First enforced ban from live traffic | Confirms a real decision shows as ban with about 24 hours to expiry, the address lands in the bouncer's ipset, and the push arrives through Wazuh |
| Redaction recheck from 4D.1 | Covers native app tokens a week of mixed traffic may have exposed |
| Whitelist metrics from 4D.1 | Shows whether Roku or Swiftfin 404s were caught rather than simply absent |

## Carried Into Phase 7

When VM 200 moves into the demilitarized zone, its local address changes. The Rokus and the phone need the new address, and the DMZ rules must permit home devices and the VPN subnet to reach Jellyfin while blocking the DMZ from reaching back in.

If the Caddy upstream uses the VM's own address rather than localhost, Known Proxies must be updated with the new address, or Phase 5 protections silently fail.

The ripshare library moves to its own dataset with a size cap in the same phase.

If Part W10 succeeds, GLPI is not exposed to the public internet at all, so Phase 7's step of exposing GLPI through the reverse proxy is removed. GLPI remains reachable only over the VPN through the GLPI profile.

## Revised Time Estimate

Part W: about 1.5 hours including the one-time profile setup, plus about 20 minutes per additional phone. Phase 4A: 1 hour. Phase 4B: 1.5 to 2 hours. Phase 5A: 1 hour, plus Jellyfin restart time. Phases 5B to 5D: 1.5 to 2 hours. Phase 4C: 1 hour. Phase 4D: about 30 minutes hands-on, spread across a week of simulation. Actual 4D on September 28, including the Wazuh routing and the credential rotation: about 3 hours.

Total: roughly 7 to 9 hours of hands-on work over about a week and a half.

## Sources

Caddy documentation, log directive. File output with size-based rotation by default, JSON encoding when not writing to a terminal, the restart requirement for output file changes, the default redaction of Cookie, Set-Cookie, Authorization, and Proxy-Authorization, and the query and header filters.

Pull request 672 in the ianepreston/nixos repository. A measured case of live API keys in Caddy access logs and the case sensitivity of the query filter.

CrowdSec documentation: service discovery and detect.yaml, simulation mode, the HTTP notification plugin, and troubleshooting. Automatic service detection during package installation, the journal fallback when no Caddy log files exist, the duplicate-read warning, global simulation, notification batching, and notification testing.

CrowdSec documentation: cscli simulation disable, profiles format and duration_expr, and the File notification plugin including its Wazuh format. The global disable flag, duration_expr as a profile directive, and the plugin's default path, rotation, and reserved key guidance.

CrowdSec Hub: crowdsecurity/caddy, crowdsecurity/whitelists, crowdsecurity/jellyfin-whitelist, and LePresidente/jellyfin. Acquisition format, the private address whitelist, the Roku and Swiftfin 404 whitelist, and the Jellyfin brute-force scenario thresholds.

CrowdSec Hub issue 829. The Jellyfin parser working on pasted lines but not picking up the log file on a Debian install.

jellyfin-roku-legacy issue 1911 and the CrowdSec forum. Roku browsing triggering http-probing bans through 404 image requests.

Jellyfin documentation: Networking, Reverse Proxy, Managing Users, and Troubleshooting. Known Proxies, the per-user remote access setting, the token-in-URL logging warning, lockout defaults and manual unlock, hiding users from the login screen, and database lockout recovery.

Jellyfin issues 13966 and 16004. Reports of the per-user remote access setting not being enforced.

Jellyfin issues 17874, 18066, and 15962, and the Jellyfin 10.11.0 release notes. Major version migration failures, the backup requirement before major upgrades, and the legacy authorization default change.

Jellyfin issue 8468. An unattended upgrade failing on a jellyfin-ffmpeg dependency.

unattended-upgrades README. Origins-Pattern matching against apt-cache policy fields and override files sorting after 50unattended-upgrades.

apt_preferences manual. Version glob pins and negative priorities preventing installation.

Netgate pfSense documentation: WireGuard remote access recipe, site-to-site recipes, and interface assignment. Per-client keys, split and full tunnel client configuration, and reply-to on assigned interfaces.

WunderTech pfSense WireGuard guide. Troubleshooting by symptom, one peer per device, and testing from outside the network.

Pushover API documentation and support articles. Application tokens registered per application, the user key reset under Settings, and token and user key both required to send.

Proxmox VE documentation, Notifications, and the Proxmox VE API webhook endpoint fields. Webhook secrets stored in the root-only private configuration and set as name and base64 value pairs.

Drafted with AI assistance from my own migration work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the migration README for details on how AI was used during this project.

# Runbook: Adding a Phone to the Homelab WireGuard VPN

Reusable procedure for giving any phone remote access through the pfSense WireGuard tunnel, with access limited by profile. Written so a new person can be added without redesigning firewall rules, and so a lost or retired phone can be cut off in minutes.

Publishing note: before committing this file or its screenshots to a public repository, apply the standard sensitive-data masking to the public hostname, the listening port, account names, and every key.

## How It Works

The tunnel is tun_wg0 on pfSense, at 10.10.55.1/24, listening on UDP ****, assigned as the WIREGUARDVPN interface.

Every device gets its own peer, its own keys, and its own /32 address. Keys are never shared between devices.

Access is controlled by profile. Each profile is a pfSense host alias with one firewall rule. Adding a person means adding their address to the right alias. No new rules are written per person.

Each profile is enforced twice. The pfSense rule decides what the address may reach, and the phone's AllowedIPs decides what the phone sends into the tunnel at all. A mistake in one layer does not widen access, because the other still holds.

Keys are generated on the Proxmox host in /dev/shm, which is memory-backed, shown once as a QR code, then deleted. They never touch a disk. This matters on this host because its storage is ZFS, and ZFS's copy-on-write design means overwriting a file does not reliably destroy the original data.

## Peer Register

Update this table every time a peer is added or revoked. Never reuse a retired address.

| Address | Device | Profile | Status |
|---|---|---|---|
| 10.10.55.1 | pfSense tunnel interface | None | Active |
| 10.10.55.2 | Laptop | FULL | Active, off-network test pending |
| 10.10.55.3 | Former desktop peer | None | Retired, do not reuse |
| 10.10.55.4 | iPhone, owner | ADMIN | Planned |
| 10.10.55.5 | Reserved for first GLPI user | GLPI | Reserved |
| 10.10.55.6 and up | Unassigned | | Available |

## Access Profiles

| Profile | pfSense source alias | Allowed destinations | Phone AllowedIPs | Host exemptions |
|---|---|---|---|---|
| FULL | WG_PEERS_FULL | All of 10.10.50.0/24 | 10.10.50.0/24 | None |
| ADMIN | WG_PEERS_ADMIN | Proxmox, Jellyfin host, Wazuh, and GLPI, on the ports in WG_ADMIN_PORTS | 10.10.50.0/24 | fail2ban ignoreip and Jellyfin LAN networks, per device |
| GLPI | WG_PEERS_GLPI | 10.10.50.201 on TCP 443 only | 10.10.50.201/32 | None |

FULL exists for the laptop, which reaches the coursework virtual machines. ADMIN is for administering the homelab from a phone. GLPI is for anyone who only submits tickets. A GLPI user's Jellyfin access is unaffected, since Jellyfin is reached through its public address, not the VPN.

Only ADMIN devices are exempted from Proxmox's fail2ban jail and counted as local by Jellyfin, and only by their own /32 address. Exempting the whole tunnel subnet would silently extend those exemptions to every GLPI user.

## One-Time Setup

Done once, after the owner's phone has proven the tunnel works from cellular. Until this is done, rule 171 passes every tunnel address to the whole server VLAN, so no GLPI-profile peer may be added before it.

### 1. Install the QR tool on the host

HOST:

```bash
apt install qrencode
```

```bash
which wg
```

The wg command comes from wireguard-tools, already installed on the host. If which prints nothing, run apt install wireguard-tools as well.

### 2. Create the aliases

pfSense, Firewall, then Aliases, then IP. Create:

| Alias | Type | Members |
|---|---|---|
| WG_PEERS_FULL | Hosts | 10.10.55.2 |
| WG_PEERS_ADMIN | Hosts | 10.10.55.4 |
| WG_PEERS_GLPI | Hosts | Empty until the first GLPI user |
| WG_ADMIN_HOSTS | Hosts | 10.10.50.10, the Jellyfin host address, 10.10.50.201, 10.10.50.202 |

Then Firewall, then Aliases, then Ports:

| Alias | Members |
|---|---|
| WG_ADMIN_PORTS | 22, 443, ****, **** |

Add the pfSense web interface's address and port to the admin aliases if it should be reachable over the VPN.

### 3. Replace rule 171 with profile rules

pfSense, Firewall, then Rules, then WIREGUARDVPN. Add three pass rules, in this order, above rule 171:

| Order | Source | Destination | Protocol and port |
|---|---|---|---|
| 1 | WG_PEERS_FULL | 10.10.50.0/24 | Any |
| 2 | WG_PEERS_ADMIN | WG_ADMIN_HOSTS | TCP, WG_ADMIN_PORTS |
| 3 | WG_PEERS_GLPI | 10.10.50.201 | TCP, 443 |

Then disable rule 171. Disable it rather than delete it, so rolling back is one click. Delete it after a week of stable use. Anything not matched by the three rules is dropped by pfSense's default deny.

Existing connections can keep working under the old rule until they close, so every test after this change must use a fresh connection. Turning the phone's tunnel off and on is enough.

### 4. Verify the new rules

Laptop from the phone hotspot: reaches a coursework virtual machine.

Owner's phone from cellular: reaches the Proxmox web interface and Jellyfin by local address, and fails to reach anything outside WG_ADMIN_HOSTS, such as SSH to a coursework virtual machine.

## Adding a Phone

### Step 1. Assign the address and profile

Pick the next unused address from the Peer Register. Pick the profile. Record both in the register before doing anything else.

### Step 2. Generate the keys in memory

HOST, one command at a time. Everything happens in a memory-backed folder readable only by root:

```bash
mkdir -m 700 /dev/shm/wgpeer
```

```bash
cd /dev/shm/wgpeer
```

```bash
umask 077
```

```bash
wg genkey > client.key
```

```bash
wg pubkey < client.key > client.pub
```

```bash
wg genpsk > client.psk
```

Show the public key and pre-shared key, to copy into pfSense in Step 3:

```bash
cat client.pub
```

```bash
cat client.psk
```

The pre-shared key is secret. Do not screenshot this terminal.

### Step 3. Add the peer on pfSense

VPN, then WireGuard, then Peers, then Add.

Enabled: checked.

Tunnel: tun_wg0.

Description: device and owner, for example iPhone-Owner or Phone-GLPI-User1.

Dynamic Endpoint: checked.

Keep Alive: blank.

Public Key: the output of cat client.pub.

Pre-shared Key: the output of cat client.psk.

Allowed IPs: the address from Step 1 with a /32 mask. On pfSense this field identifies the peer. It does not control what the peer can reach. The firewall rules do that.

Save, then Apply Changes. Applying restarts WireGuard briefly, and any connected phone reconnects on its own within seconds.

### Step 4. Add the address to its profile

Firewall, then Aliases. Edit the alias for the chosen profile and add the new address. Save, then Apply Changes.

Skip this step only for an ADMIN device added before the one-time setup, which rule 171 covers until then.

### Step 5. Build the phone's configuration and show it as a QR code

There is no QR code in this runbook, by design. Each phone's QR code contains that phone's private key and pre-shared key, so it can only be created here, for one specific phone, after Step 2 generates its keys. The host displays it on screen, the phone scans it, and Step 7 destroys it. A QR code saved in a document or photographed would let anyone holding it connect to the network as that phone.

HOST, set the three values that change per device. Replace each placeholder before running:

```bash
PEER_IP=10.10.55.NEW
```

```bash
PROFILE_ALLOWED=10.10.50.201/32
```

```bash
SERVER_PUB=PASTE_PFSENSE_TUNNEL_PUBLIC_KEY
```

PROFILE_ALLOWED is the Phone AllowedIPs value for the profile from the Access Profiles table. The pfSense tunnel public key is under VPN, then WireGuard, then Tunnels. It is not secret.

Build the file:

```bash
cat > client.conf << EOF
[Interface]
PrivateKey = $(cat client.key)
Address = ${PEER_IP}/32

[Peer]
PublicKey = ${SERVER_PUB}
PresharedKey = $(cat client.psk)
AllowedIPs = ${PROFILE_ALLOWED}
Endpoint = ********:****
PersistentKeepalive = 25
EOF
```

Check it before encoding, since a wrong value here means a failed connection. Confirm the address, AllowedIPs, and endpoint, and that neither key line is empty:

```bash
grep -v -E "PrivateKey|PresharedKey" client.conf
```

```bash
grep -c -E "^(PrivateKey|PresharedKey) = .{40,}" client.conf
```

The second command must print 2.

Show the QR code. It appears directly in the terminal window, drawn with block characters:

```bash
qrencode -t ansiutf8 < client.conf
```

Do not screenshot it. It is the phone's private key in visual form. For documentation, screenshot the phone's tunnel screen after import instead, with keys hidden.

If the QR code appears garbled, enlarge the terminal window and run it again. The terminal must be using UTF-8.

### Step 6. Import on the phone

Install the official WireGuard app on the phone from the App Store or Google Play.

In the app, add a tunnel, choose Create from QR code, and scan the code on screen. Name the tunnel Homelab.

On an iPhone, optionally edit the tunnel afterward and turn on On-Demand, activating on cellular, and on Wi-Fi except the home network name. This setting lives in the app, not in the QR code. Android does not offer the same option in the app, so an Android user turns the tunnel on when needed.

### Step 7. Destroy the key material

HOST, as soon as the phone has scanned the code:

```bash
cd /
```

```bash
rm -rf /dev/shm/wgpeer
```

```bash
unset PEER_IP PROFILE_ALLOWED SERVER_PUB
```

The phone now holds the only copy of its private key. If the phone is replaced, generate a new peer rather than trying to recover the old key.

### Step 8. Test from cellular

Turn Wi-Fi off on the phone. A test from inside the house proves nothing, because traffic can reach the servers without the tunnel.

Turn the tunnel on. On pfSense, Status, then WireGuard, the new peer should show a recent handshake.

Positive test: the phone reaches what its profile allows. For GLPI, open https://10.10.50.201 in the phone's browser.

Negative test: the phone fails to reach something its profile does not allow. For GLPI, try the Proxmox web interface at https://10.10.50.10:****. It must fail. A GLPI phone that can reach Proxmox means the one-time setup was skipped or the alias is wrong.

### Step 9. Exemptions, ADMIN devices only

HOST, exempt the device from the Proxmox fail2ban jail, substituting its address:

```bash
cp /etc/fail2ban/jail.local /etc/fail2ban/jail.local.bak
```

```bash
sed -i 's|^ignoreip = .*|& 10.10.55.NEW/32|' /etc/fail2ban/jail.local
```

```bash
grep -n "ignoreip" /etc/fail2ban/jail.local
```

```bash
systemctl restart fail2ban
```

In the Jellyfin dashboard, under Networking, add the same /32 to LAN Networks, then restart Jellyfin.

### Step 10. Record it

Update the Peer Register status to Active. Capture the screenshots below.

## Revoking a Phone

For a lost phone, a replaced phone, or a person who no longer needs access. Do this immediately for a lost phone, since it holds a working key.

pfSense, VPN, then WireGuard, then Peers: disable or delete the peer. Apply Changes. The phone can no longer complete a handshake.

pfSense, Firewall, then Aliases: remove the address from its profile alias.

pfSense, Diagnostics, then States: filter by the address and reset any remaining states.

For an ADMIN device, remove its /32 from fail2ban ignoreip and from Jellyfin's LAN Networks.

Mark the address Retired in the Peer Register. Retired addresses are never reused, so old logs always point to one device.

## Troubleshooting

| Symptom | Likely cause | Check |
|---|---|---|
| Handshake shows never | Traffic not reaching pfSense, or a key mismatch | Packet capture on WAN for UDP **** during a connection attempt. Packets arriving means keys. No packets means endpoint, DNS, or the mobile carrier |
| Handshake works, nothing loads | Routing or rules | The phone's AllowedIPs include the destination, and the profile alias contains the phone's address |
| GLPI phone reaches too much | One-time setup incomplete | Rule 171 disabled, and the address in WG_PEERS_GLPI only |
| Works at home, fails on cellular | The home test never used the tunnel | Always test with Wi-Fi off |
| QR code will not scan | Terminal rendering | Enlarge the window, confirm UTF-8, rerun qrencode |
| Browser warns about GLPI's certificate | GLPI's certificate is not trusted by the phone | Expected until GLPI's certificate is addressed |

## Pitfalls

Adding a GLPI user before the one-time setup gives them the entire server VLAN through rule 171.

Exempting the tunnel subnet instead of a /32 extends fail2ban and Jellyfin exemptions to every peer.

Reusing a retired address makes old logs ambiguous about which device acted.

Changing the listen port to UDP 443 collides with Caddy's HTTP/3 if the existing 443 port forward includes UDP. Check the forward's protocol first.

Pasting keys through email, chat, or cloud notes exposes them. The QR code shown on the host's own screen is the only transfer path.

## Screenshots

For each new device, with keys and public addresses masked:

peer-01-pfsense-peer.png

peer-02-alias-membership.png

peer-03-handshake-cellular.png

peer-04-positive-test.png

peer-05-negative-test.png, the most important one, since it proves the profile limits access

## Sources

Netgate pfSense documentation, WireGuard remote access recipe and interface assignment. Unique keys per client, client-side key generation, split tunnel AllowedIPs, and reply-to on assigned WireGuard interfaces.

wireguard.how, WireGuard client for iOS. Creating the client configuration on a server, restrictive key file permissions with umask 077, and importing on iOS with Create from QR code.

nixCraft, generating WireGuard QR codes on Linux. qrencode installation and ANSI UTF-8 terminal output.

Trail of Bits algo issue 1328. The iOS WireGuard app's support for including or excluding Wi-Fi networks from On-Demand, set within the app rather than the configuration file.

WunderTech pfSense WireGuard guide. One peer per device, testing from outside the network, and troubleshooting by symptom.

Drafted with AI assistance from my own migration work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the migration README for details on how AI was used during this project.

# Phase 9 Network Intrusion Detection Runbook

**Systems:** Proxmox VMID 200 (media server, reverse proxy, intrusion prevention agent, in the DMZ), pfSense firewall, Proxmox VMID 202 (Wazuh manager)
**Plan items:** Phase 9, Suricata for the DMZ. Sensor on the guest first, sensor on the firewall second
**Completed:** October 10, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers, interface identifiers, and software version numbers are left out on purpose. In commands, a masked port is written as four asterisks. Because this phase documents a detection system, three more things are left out: the text of the test marker (written as TEST-MARKER), the signature numbers that were silenced (written as SID-A, SID-B, and so on), and which alert levels currently send a notification.

## Purpose

This runbook documents the build of network intrusion detection for the DMZ, written so another technician could repeat it. Seven pieces of work were done in this order:

- Part A: decide where the sensors go, from research
- Part B: install Suricata on VMID 200
- Part C: add the Wazuh rules for its alerts and prove the path end to end
- Part D: suppress the first round of noise
- Part E: add a check that reports when the sensor stops
- Part F: add a second sensor on pfSense and test what it can see
- Part G: write the Wazuh decoder and rules for the pfSense alerts and prove that path

Nothing in this runbook blocks traffic. Both sensors only write alerts.

## Final State

VMID 200 runs Suricata as a service that starts at boot. It captures on the guest's network card and on its loopback interface. It loads the Emerging Threats Open rule set and one local test signature. It writes alerts, and only alerts, to one JSON file. A scheduled job updates the signatures once a day and reloads them without a restart.

The Wazuh agent on VMID 200 reads that file. It also runs a command every five minutes that reports whether the Suricata service is active.

pfSense runs the Suricata package with one instance on the DMZ interface, in legacy mode with blocking off, with alerts sent to the system log. It has one local test signature of its own.

The Wazuh manager on VMID 202 has these additions:

| Rule | Fires when |
|---|---|
| 86601 (stock) | Any Suricata alert read from the guest's file |
| 100720 | The guest sensor's test signature. Sends a push |
| 100721 | A highest-severity alert from the guest sensor |
| 100413 | Any result from the five-minute service check |
| 100414 | The service check reports anything other than active. Sends a push, at most one an hour |
| 100722 | Any Suricata alert line from pfSense |
| 100723 | The firewall sensor's test signature. Sends a push |
| 100724 | A highest-priority alert from the firewall sensor |

It also has one new decoder, `suricata-nohost`, for Suricata lines that arrive from pfSense without a hostname.

## Environment

Guest: VMID 200, Ubuntu Server, 10.10.150.100, in the DMZ (VLAN 150). It runs the media server, a reverse proxy in front of it, and an intrusion prevention agent that reads the proxy's logs. It has a Wazuh agent.

Firewall: pfSense, DMZ interface at 10.10.150.1. Every VLAN is tagged on one physical port. Its system log is already forwarded to the Wazuh manager by syslog.

Wazuh manager: VMID 202, 10.10.50.202. Local rules are in `/var/ossec/etc/rules/local_rules.xml` and local decoders in `/var/ossec/etc/decoders/local_decoder.xml`. Alerts at level 10 and above send a push notification to a phone.

Client machines: a desktop on the office network, 10.10.65.0/24, and a phone that can be taken off the wireless network to test from outside.

Test system: a separate Linux system with the same Suricata series installed, used to run each script before it was run on a live machine.

Site file: the scripts read a few values from `/root/ids-site.conf`, which is not in the repository. Its format is in `scripts/ids-site.conf.example`.

## Part A: Decide Where the Sensors Go

No commands in this part. It is here because it changed the plan.

### A.1 Where the traffic can be read

A request from the internet reaches VMID 200 encrypted. The reverse proxy on VMID 200 decrypts it and passes it to the media server at the loopback address on the same machine. That hop is the only place the request exists unencrypted, and it never leaves the guest.

Result: a sensor on the firewall sees connections, name lookups, the outside of each encrypted session, and anything the guest sends outward. It cannot read a web request. A sensor on the guest that captures on loopback can.

### A.2 What a VLAN instance on pfSense sees

The maintainer of the pfSense Suricata package has written in several forum threads that an instance on a VLAN interface can see the traffic of every VLAN on the same parent port, and that traffic between two machines on one VLAN never passes the firewall and is never seen.

Result: this was written down as a test for Part F, not accepted or rejected in advance.

### A.3 The decision

| | Sensor on pfSense | Sensor on VMID 200 |
|---|---|---|
| Reads web requests from the internet | No | Yes, on loopback |
| Sees what the guest sends outward | Yes | Yes |
| Keeps working if the guest is taken over | Yes | Only until the attacker stops it, which the service check reports |
| Covers future DMZ guests | Yes | No |
| Load lands on | The firewall | The guest |
| Path into Wazuh | Syslog, needs a custom decoder | Agent reads a file, stock rules exist |

Decision: the guest first, the firewall as a second layer.

## Part B: Suricata on VMID 200

### B.1 Gather facts

Read-only. This decides whether the guest has the memory for the full rule set and gives the script the name of the network card.

Where: VMID 200, as root.

```bash
echo "== cpu and memory"; nproc; free -h | sed -n '1,2p'; echo "== network card name"; ip -o -4 route get 1.1.1.1 | sed 's/.* dev \([^ ]*\) .*/\1/'; echo "== loopback"; ip -o link show lo | awk '{print $2, $4, $5}'; echo "== suricata available"; apt-cache policy suricata | sed -n '1,3p'; echo "== log disk"; df -h /var/log | tail -n 1
```

Observed: memory well above the roughly 1 GB the full rule set needs, the same Suricata series that was tested, and loopback with a packet size limit of 65536.

### B.2 What the test system found first

The install script was run on the test system before the guest. One result changed the configuration.

With the packaged capture settings, Suricata refuses to start on loopback. The error names a frame size bigger than the block size. Loopback's packet size limit is 65536, far above a network card's, and the default capture method cannot hold a packet that large. Four capture settings were tried. One works: the newer capture method (`tpacket-v3`) with a block size of 262144. Loopback also never fills in checksums, so checksum checking is turned off for that interface.

The same test runs confirmed that a request with the marker produces exactly one alert, a normal request produces none, and a request carrying a forwarded-for header shows that address in the alert.

### B.3 Create the site file

Where: VMID 200, as root. Copy `scripts/ids-site.conf.example` to `/root/ids-site.conf` and set the three values for this machine: its hostname, the local port of the service behind the reverse proxy, and a private marker of at least eight letters, digits, or hyphens.

```bash
chmod 600 /root/ids-site.conf
```

The marker is kept private because anyone who knows it can make the test alert fire from outside.

### B.4 Look before changing anything

Copy `scripts/suricata-vm200.sh` to `/root` on the guest.

Where: VMID 200, as root.

```bash
bash /root/suricata-vm200.sh show
```

Expected: the network card that would be watched, no existing setup, the test target answering with `200`, the Wazuh agent `active`.

### B.5 Install

Where: VMID 200, as root.

```bash
bash /root/suricata-vm200.sh install
```

What the script does, in order:

1. Installs Suricata and `suricata-update` from the guest's own package source, then stops the service the package starts
2. Fetches the Emerging Threats Open rule set
3. Backs up the packaged `suricata.yaml`, writes `/etc/suricata/steelbyte.yaml` and the local rule file, and adds one `include:` line to the end of `suricata.yaml`
4. Runs Suricata's own configuration test. If it fails, the backup is put back and nothing is started
5. Starts the service and waits for the line in Suricata's log that says the engine has started. If it does not start, the backup is put back and the service is left stopped
6. Sends one request with the marker to the local service and checks that an alert was written. If not, it stops there and does not connect Wazuh
7. Adds a `localfile` entry to the Wazuh agent between two marker comments, restarts the agent, and restores the agent's file if the agent does not come back. Then writes the daily update job

The file it writes:

```yaml
af-packet:
  - interface: NIC_NAME
    cluster-id: 99
    cluster-type: cluster_flow
    defrag: yes
    tpacket-v3: yes
    block-size: 262144
  - interface: lo
    cluster-id: 98
    cluster-type: cluster_flow
    defrag: yes
    checksum-checks: no
    tpacket-v3: yes
    block-size: 262144

outputs:
  - fast:
      enabled: yes
      filename: fast.log
  - eve-log:
      enabled: yes
      filetype: regular
      filename: eve-alerts.json
      community-id: true
      xff:
        enabled: yes
        mode: extra-data
        deployment: reverse
        header: X-Forwarded-For
      types:
        - alert:
            payload: no
            payload-printable: yes
            packet: no
            metadata: yes
            http-body: no
            tagged-packets: no
  - stats:
      enabled: yes
      filename: stats.log
      append: no
      totals: yes
      threads: no

rule-files:
  - suricata.rules
  - /etc/suricata/rules/steelbyte-local.rules
```

The `xff` block is what makes loopback alerts useful. Every packet on loopback comes from the machine itself, so the visitor's address is taken from the header the reverse proxy adds and stored in the alert as `http.xff`.

The local test signature:

```
alert http any any -> any any (msg:"STEELBYTE TEST Suricata to Wazuh pipeline check"; flow:established,to_server; http.uri; content:"TEST-MARKER"; classtype:misc-activity; sid:9000001; rev:1;)
```

The entry added to the agent:

```xml
<ossec_config>
  <localfile>
    <log_format>json</log_format>
    <location>/var/log/suricata/eve-alerts.json</location>
  </localfile>
</ossec_config>
```

Observed: all seven steps reported OK. 53,064 signatures ready. The local test alert was written. The agent restarted and reads the file.

### B.6 Check it

Where: VMID 200, as root.

```bash
bash /root/suricata-vm200.sh status
```

Expected: service `active` and `enabled`, the signature count in the "rules successfully loaded" line, packets seen with no drops, and the test signature in the list of alerts.

To send the test request again at any time:

```bash
bash /root/suricata-vm200.sh test
```

To take everything back out, leaving the packages installed but stopped and disabled:

```bash
bash /root/suricata-vm200.sh remove
```

## Part C: Wazuh Rules for the Guest Sensor

### C.1 Check that the rule numbers are free

Copy `scripts/add-suricata-wazuh-rules.sh` to `/root` on the manager, and create `/root/ids-site.conf` there with `HIGH_LEVEL` set.

Where: VMID 202, as root.

```bash
bash /root/add-suricata-wazuh-rules.sh check
```

Expected: `Rule numbers 100720 to 100729 are free.`

### C.2 Install the rules

Where: VMID 202, as root.

```bash
bash /root/add-suricata-wazuh-rules.sh install
```

The script backs up `local_rules.xml`, appends the rules, and runs three sample alert lines through `wazuh-logtest`. Each sample has to land on an exact rule number and level. If any does not, the backup is put back and the manager is not restarted. If the manager does not come back after the restart, the backup is put back and it is restarted again.

The rules:

```xml
<group name="local,ids,suricata,">

  <rule id="100720" level="10">
    <if_sid>86601</if_sid>
    <field name="alert.signature_id">^9000001$</field>
    <description>Suricata pipeline test reached Wazuh: $(alert.signature)</description>
    <options>no_full_log</options>
  </rule>

  <rule id="100721" level="HIGH_LEVEL">
    <if_sid>86601</if_sid>
    <field name="alert.severity">^1$</field>
    <description>Suricata high severity: $(alert.signature). $(src_ip) to $(dest_ip) port $(dest_port). Client behind the proxy: $(http.xff)</description>
    <options>no_full_log</options>
  </rule>

</group>
```

Observed: three samples passed, 100720, 100721, and an ordinary alert staying on stock rule 86601. The manager restarted.

### C.3 Prove the path, three ways

Each test is one web request with the marker in the address. Each should produce one push from rule 100720.

Test 1, from the guest itself. Where: VMID 200, as root.

```bash
bash /root/suricata-vm200.sh test
```

Test 2, from the internal network. Where: the desktop, in a browser, to the guest's service port directly.

```
http://10.10.150.100:****/?TEST-MARKER
```

Test 3, from outside. Where: the phone, with wireless off so it is on cellular data, in a browser, through the public name.

```
https://********/?TEST-MARKER
```

Observed: three pushes. Test 2 proves the capture on the network card. Test 3 proves the capture on loopback: the request arrived encrypted, the reverse proxy decrypted it, Suricata read it on loopback, and the alert's `http.xff` field held the phone carrier's public address, ***.***.***.***.

## Part D: Suppress the First Round of Noise

### D.1 Read what is firing

Where: VMID 200, as root.

```bash
bash /root/suricata-vm200.sh status
```

Observed: about 40 alerts a minute, nearly all from three signatures. All three are protocol notices, generated by Suricata's own stream and protocol checks, not by the threat rule set. Each was looked up before it was touched. They describe behavior that is normal for this guest.

### D.2 Suppress them and reload

A suppressed signature is still evaluated, but writes no alert. Suricata reloads its rules and its threshold file on a signal, so the service does not need a restart and nothing is missed while it reloads.

Where: VMID 200, as root.

```bash
cp -p /etc/suricata/threshold.config /root/threshold.config.bak-2026-10-10 && cat >> /etc/suricata/threshold.config << 'EOF'

# SteelByte Phase 9: protocol notices that describe normal behavior on this guest.
# Each line has a reason. Reviewed 2026-10-10.
suppress gen_id 1, sig_id SID-A
suppress gen_id 1, sig_id SID-B
suppress gen_id 1, sig_id SID-C
EOF
suricata -T -c /etc/suricata/suricata.yaml > /dev/null 2>&1 && kill -USR2 "$(pidof suricata)" && echo "RELOADED" || echo "CONFIG TEST FAILED, NOT RELOADED"
```

Expected: `RELOADED`.

### D.3 Confirm

Wait a few minutes and compare the alert count over a fixed interval.

Observed: about 2 alerts a minute, down from about 40.

## Part E: Report a Stopped Sensor

A sensor that has quietly stopped looks exactly like a quiet network. The guest already had a five-minute check of this kind for its intrusion prevention agent, with Wazuh rules 100403 and 100404. This part adds the same thing for Suricata.

### E.1 Add the rules first

The rules go in before the agent starts sending the check, so the first result is already understood.

Copy `scripts/add-suricata-service-check-rules.sh` to `/root` on the manager.

Where: VMID 202, as root.

```bash
bash /root/add-suricata-service-check-rules.sh check
```

```bash
bash /root/add-suricata-service-check-rules.sh install
```

The rules:

```xml
<group name="local,monitoring_health,suricata,">

  <rule id="100413" level="1">
    <if_sid>530</if_sid>
    <match>^ossec: output: 'suricata-service':</match>
    <description>Suricata service check result.</description>
  </rule>

  <rule id="100414" level="10" ignore="3600">
    <if_sid>100413</if_sid>
    <match type="pcre2"> (?!active$)\S+$</match>
    <description>Suricata: the network monitor on VM 200 is NOT RUNNING. Traffic to the DMZ host is not being inspected. One push per hour while it stays down.</description>
  </rule>

</group>
```

Rule 100414 matches any state that is not exactly `active`, so `inactive`, `failed`, and anything unexpected all push. The installer tests one active sample and two not-active samples.

Observed: three samples passed. The manager restarted.

### E.2 Add the check to the agent

Where: VMID 200, as root. The backup is taken first. The block is appended to the agent's configuration file.

```bash
cp -p /var/ossec/etc/ossec.conf /root/ossec.conf.bak-suricata-check && cat >> /var/ossec/etc/ossec.conf << 'EOF'

<ossec_config>
  <localfile>
    <log_format>command</log_format>
    <command>sh -c 'echo "suricata $(systemctl is-active suricata)"'</command>
    <alias>suricata-service</alias>
    <frequency>300</frequency>
  </localfile>
</ossec_config>
EOF
systemctl restart wazuh-agent && sleep 5 && systemctl is-active wazuh-agent
```

Expected: `active`.

### E.3 Prove it

Where: VMID 200, as root. Stop the service, wait for one check interval, and start it again. The last command is part of the test, not an afterthought.

```bash
systemctl stop suricata
```

Wait up to five minutes for the push from rule 100414.

```bash
systemctl start suricata && sleep 60 && systemctl is-active suricata
```

Expected: one push, then `active`.

Observed: the push arrived. On the manager, the count of rule 100414 events for the test was 1.

## Part F: Suricata on pfSense

### F.1 Install the package and create the instance

Where: pfSense web interface.

1. System, Package Manager, Available Packages: install the Suricata package
2. Services, Suricata, Global Settings: choose the rule sets to download and save
3. Services, Suricata, Updates: run the update so the rule sets are downloaded
4. Services, Suricata, Interfaces: add one instance on the DMZ interface
5. On that instance's settings: turn on "Send Alerts to System Log", leave "Block Offenders" off, and save
6. On that instance's Categories tab: select the rule categories and save
7. Services, Suricata, Interfaces: start the instance

With "Block Offenders" off the instance is detection only.

### F.2 Add a local test signature

Where: pfSense web interface, Services, Suricata, the DMZ instance, Rules tab, category `custom.rules`. Paste and save.

```
alert http any any -> any any (msg:"STEELBYTE TEST pfSense Suricata pipeline check"; flow:established,to_server; http.uri; content:"TEST-MARKER"; classtype:misc-activity; sid:9000002; rev:1;)
```

This is the same idea as the guest's test signature with a different number, so the two sensors can be told apart. It only inspects unencrypted web requests, so the test below uses a plain request from inside the DMZ going outward.

### F.3 Wait for the engine, then test

After any change to the rules the engine reloads, and with a full rule set that takes time. A test sent before it finishes proves nothing.

Where: pfSense web interface, Diagnostics, Command Prompt. Read-only. The folder name is built from the interface name and an instance number.

```sh
tail -n 5 /var/log/suricata/suricata_*/suricata.log
```

Expected: a line saying the engine has started, with a time later than the last change.

Then send the test. Where: VMID 200.

```bash
curl -s -o /dev/null -m 10 "http://example.com/?TEST-MARKER"
```

Then confirm on pfSense that the request was seen and the alert was written. Where: pfSense, Diagnostics, Command Prompt.

```sh
grep -c "TEST-MARKER" /var/log/suricata/suricata_*/http.log; grep -c "9000002" /var/log/suricata/suricata_*/alerts.log
```

Expected: both counts above zero. The first proves the sensor saw the request at all. The second proves the signature matched. Checking both separates "the sensor is blind" from "the rule is wrong".

Observed: both counts above zero, and the alert on the Alerts tab.

### F.4 Test what the instance can see

This is the test promised in A.2.

Make sure there is plain web traffic from the office network to compare against. A marker request from the desktop, in a browser, is enough.

```
http://example.com/?TEST-MARKER
```

Then count what the instance logged, by source network. Where: pfSense, Diagnostics, Command Prompt.

```sh
echo "DMZ:"; grep -c "10\.10\.150\." /var/log/suricata/suricata_*/http.log; echo "OFFICE:"; grep -c "10\.10\.65\." /var/log/suricata/suricata_*/http.log
```

Observed: DMZ above zero, OFFICE 0. On this firewall, an instance on the DMZ VLAN interface sees only DMZ traffic.

### F.5 Identify and suppress one repeating notice

Symptom: the Alerts tab filled with one repeating decoder notice about an unknown frame type.

It was not suppressed until it was identified. A short packet capture with `tcpdump` on the DMZ interface showed what the frames were.

Observed: the frames were per-VLAN spanning tree announcements from the core switch. They are sent to every port on the VLAN, they are expected, and Suricata has no parser for that frame type.

Fix: on the Alerts tab, the plus icon in the signature column of that alert adds the signature to the instance's suppression list. The package applies the change to the running engine. No restart of the instance is needed.

## Part G: Wazuh Decoder and Rules for the pfSense Sensor

### G.1 Capture a real line

pfSense forwards its log lines to Wazuh without a hostname. The stock decoders expect one, so the line is not recognized as Suricata. The manager already had two local decoders for the same reason, for firewall log lines and for DNS resolver lines.

The decoder was written from a real line, not from the documented format. This is the line as it arrives, with the public address and ports masked:

```
Oct 10 12:27:08 suricata[40774]: [1:9000002:1] STEELBYTE TEST pfSense Suricata pipeline check [Classification: Misc activity] [Priority: 3] {TCP} 10.10.150.100:**** -> ***.***.***.***:****
```

### G.2 Install the decoder and rules

Copy `scripts/add-pfsense-suricata-wazuh-rules.sh` to `/root` on the manager. It uses the same `/root/ids-site.conf` as C.1.

Where: VMID 202, as root.

```bash
bash /root/add-pfsense-suricata-wazuh-rules.sh check
```

```bash
bash /root/add-pfsense-suricata-wazuh-rules.sh install
```

The script backs up both `local_rules.xml` and `local_decoder.xml`, appends to each, and runs three sample lines through `wazuh-logtest`. If any sample lands on the wrong rule or level, both backups are put back and the manager is not restarted.

The decoder:

```xml
<decoder name="suricata-nohost">
  <prematch>^suricata[\d+]: [\d+:\d+:\d+] </prematch>
</decoder>

<decoder name="suricata-nohost-alert">
  <parent>suricata-nohost</parent>
  <regex type="pcre2">\[(\d+):(\d+):\d+\] (.+?) \[Classification: ([^\]]*)\] \[Priority: (\d+)\] \{([^}]+)\} (\S+?):(\d+) -> (\S+?):(\d+)$</regex>
  <order>ids_gid, ids_sid, ids_signature, ids_class, ids_priority, protocol, srcip, srcport, dstip, dstport</order>
</decoder>
```

The rules:

```xml
<group name="local,ids,suricata,pfsense,">

  <rule id="100722" level="3">
    <decoded_as>suricata-nohost</decoded_as>
    <description>pfSense Suricata alert: $(ids_signature). $(srcip) to $(dstip) port $(dstport)</description>
  </rule>

  <rule id="100723" level="10">
    <if_sid>100722</if_sid>
    <field name="ids_sid">^9000002$</field>
    <description>pfSense Suricata pipeline test reached Wazuh: $(srcip) to $(dstip)</description>
  </rule>

  <rule id="100724" level="HIGH_LEVEL">
    <if_sid>100722</if_sid>
    <field name="ids_priority">^1$</field>
    <description>pfSense Suricata high priority: $(ids_signature). $(srcip) to $(dstip) port $(dstport)</description>
  </rule>

</group>
```

Observed: three samples passed. The manager restarted.

### G.3 Check the decoding by hand

Where: VMID 202, as root. Start the tool, paste the captured line from G.1, read the result, then press Ctrl+C.

```bash
/var/ossec/bin/wazuh-logtest
```

Expected: decoder name `suricata-nohost`, all ten fields filled, and rule 100723 at level 10.

Observed: as expected.

### G.4 Prove the path

Where: VMID 200. Run it twice.

```bash
curl -s -o /dev/null -m 10 "http://example.com/?TEST-MARKER"
```

Observed: two pushes from rule 100723.

## Issues

### Suricata refused to start on loopback

Symptom: with the packaged capture settings and loopback added, the service exited at start with an error that the frame size was bigger than the block size.

Cause: loopback's packet size limit is 65536. The default capture method sizes its buffers for a network card.

Fix: `tpacket-v3: yes` and `block-size: 262144` on both capture interfaces, and `checksum-checks: no` on loopback. Found on the test system before the live install. See B.2.

### About 40 alerts a minute from normal traffic

Symptom: the alert file grew quickly in the first minutes.

Cause: three protocol-notice signatures describing normal behavior on this guest.

Fix: suppression in the threshold file with a live reload. See Part D.

### The outside test site produced nothing

Symptom: a request from the DMZ to a public site meant to trigger a stock test signature produced no alert on the firewall sensor.

Cause: the site did not return the content the signature looks for.

Fix: stop depending on someone else's site. A local signature with a private marker was added to the firewall sensor, the same approach already working on the guest. See F.2.

### Test requests were sent before the engine had finished loading

Symptom: the new local signature was in place and the test still showed nothing.

Cause: the engine was still loading its signatures after the change. Its own log showed a start time later than the test requests.

Fix: read the engine's log for the started line before every test. See F.3.

### Guidance on the pfSense alerts page was given from memory

Symptom: the meaning of the icons on the Alerts tab, and a restart of the instance after adding a suppression, were given without being checked.

Cause: no research before the instruction.

Fix: the vendor's documentation and the package maintainer's forum posts were read. Adding a suppression from the Alerts tab applies to the running engine. The restart was not needed, and each restart costs a full reload of the signatures, which is what caused the issue above.

### The guest sensor was left stopped

Symptom: Suricata on VMID 200 was inactive for about twelve minutes.

Cause: a repeat of the stop test in E.3 was cancelled with Ctrl+C after the stop and before the start. The state was noticed later in a screenshot taken for another reason. Rule 100414 is limited to one push an hour, so a second stop inside the same hour does not push again.

Fix: the service was started and checked. The test in E.3 is now written with the start and the check as its own last step.

### A decoder field name collided with the installer's own check

Symptom: in testing, the installer reported the wrong rule number for a sample that had matched correctly.

Cause: the first decoder stored the signature number in a field named `id`. The installer reads the rule number from the test tool's output by looking for a line that starts with `id:`, and the decoded field printed first.

Fix: the field was renamed `ids_sid`, and the other fields were given the same prefix. Found on the test stand-in before the script was run on the manager.

## Open Items

- Tuning: review alerts weekly by signature and count for the next few weeks. Suppress expected and false signatures one at a time, each with a written reason. Adjust which alerts notify as the review allows
- Bring the firewall sensor's health check up to the level of the one on VMID 200
- Report a failed daily signature update on VMID 200
- Decide what to do about events reported by both Suricata and the intrusion prevention agent on VMID 200
- Download a fresh pfSense configuration backup now that the package and its settings exist
- Decide after tuning whether either sensor should block
- Traffic between two DMZ guests does not cross the firewall and is not seen by the firewall sensor. This matters when a second guest is added
- The suppression lists on both sensors need a dated review, so a suppression made for today's traffic does not hide something later
- This work is not yet logged in GLPI

Drafted with AI assistance from my own work and notes. The procedures, technical decisions, and verification steps reflect the actual build. See the AI disclosure in the README in this folder for details on how AI was used during this project.

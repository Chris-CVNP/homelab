# Phase 9: Network Intrusion Detection for the DMZ

**Reference:** Security project Phase 9. GLPI Change numbers to be added when logged
**Scope:** Steelbyte homelab, network intrusion detection for the internet-facing network
**Systems:** Proxmox VMID 200 (the DMZ guest), pfSense, Proxmox VMID 202 (Wazuh manager)
**Completed:** October 10, 2026

Sensitive data within this document is obfuscated. Public IP addresses and Internet facing service listening port information, user account names and any keys or credentials are displayed using asterisks. Private addressing for internal networks is displayed as it appears, due to RFC 1918 space being non-routable from external locations, and this makes the documentation easier to follow. Port numbers, interface identifiers, and software version numbers are left out on purpose. Because this phase documents a detection system, three more things are left out: the text of the test marker, the list of signatures that were silenced, and which alert levels currently send a notification.

## Objectives

- Inspect the traffic to and from the one internet-facing virtual machine with a signature-based intrusion detection system
- Put the sensor where it can read the web requests, which are encrypted everywhere except inside that machine
- Add a second sensor on the firewall that keeps working if that machine is taken over
- Send every alert into the existing Wazuh monitoring, with a test that proves the whole path from packet to phone
- Know within minutes if the sensor stops
- Detect only. Nothing in this phase blocks traffic

## Tools Used

- Suricata from the guest's own package source, in detection-only mode with AF_PACKET capture
- `suricata-update` with the Emerging Threats Open rule set
- `suricata -T` (Suricata's own configuration test) and `threshold.config` (suppression)
- The pfSense Suricata package, one instance in legacy mode with blocking off
- pfSense Diagnostics, Command Prompt, for read-only checks of the package's own logs
- Wazuh agent `localfile` entries, one JSON file reader and one command check
- Wazuh `local_rules.xml` and `local_decoder.xml`, and `wazuh-logtest` to test both before a restart
- `curl` (the test requests) and `tcpdump` (identifying one unknown frame type)
- `bash` scripts with a pre-check, a backup, a test, and an automatic way back
- A test system with the same Suricata series, and stand-ins for the Wazuh test tool, to try every script before it touched a live machine

## Configuration

### Project Information

- **Type:** Self-assigned infrastructure project, Phase 9 of the homelab security plan
- **Sensor one:** Suricata on VMID 200, 10.10.150.100, watching its network card and its loopback interface
- **Sensor two:** Suricata on pfSense, one instance on the DMZ interface, 10.10.150.1
- **Monitoring:** Wazuh manager on VMID 202, 10.10.50.202
- **New Wazuh rules:** 100720 to 100724 for alerts, 100413 and 100414 for the service check, and one new decoder
- **Mode:** detection only on both sensors
- **Related:** the DMZ these sensors watch was built in ../phase-7-dmz-and-r730-bring-up

### Why two sensors, and why the virtual machine came first

The original plan was one sensor, on the firewall's DMZ interface. Research before the work turned up two things that changed it.

The first is where the traffic is readable. A visitor's request reaches VMID 200 encrypted. The reverse proxy on that machine decrypts it and hands it to the media server over the machine's own loopback interface. That decrypted hop never leaves the machine. A sensor on the firewall can see who connects and when, and anything the machine sends outward, but it cannot read a single web request from the internet, and an attack inside a web request is the most likely way in. Only a sensor on the machine itself, watching loopback, can read it.

The second is a warning from the maintainer of the pfSense Suricata package, in several forum threads, that an instance on a VLAN interface may see traffic from every VLAN on the same physical port. On this firewall every VLAN shares one port. That would have meant more load and more noise than planned, so it was treated as something to test, not something to assume.

So the order was reversed. The sensor on the virtual machine was built first because it sees the most. The firewall sensor was added the same day as a second layer, because it does not depend on the machine it is watching and it will cover any guest added to the DMZ later.

### Summary

The full procedure, with every command, is in the runbook.

Suricata was installed on VMID 200 by a script that makes one change to the packaged configuration, an added line that loads a separate file. That file sets two capture points, the network card and loopback, and writes alerts only to one small file. It also copies the visitor's real address into each alert from the header the reverse proxy adds, because on loopback every packet comes from the machine itself. The script runs Suricata's own configuration test before starting anything and puts the original configuration back if the test or the start fails. It loaded 53,064 signatures and its own local test passed.

The Wazuh agent on that machine reads the alert file. Wazuh's stock Suricata rules decode it, and two local rules were added on top: one that recognizes the lab's own test signature and sends a push notification, and one that marks the highest-severity alerts.

The path was then proven three ways with a harmless marker in a web address. A request from the machine itself, a request from the desktop on the internal network, and a request from a phone on cellular data through the public name. All three produced a push. The third one is the proof that matters: the request came in encrypted, was read on loopback after the reverse proxy decrypted it, and the alert carried the phone carrier's address as the visitor.

The first minutes of real traffic showed about 40 alerts a minute, nearly all from a small number of protocol-notice signatures that describe normal behavior on this machine. Those were suppressed in Suricata's threshold file and the rules were reloaded without a restart. The rate dropped to about 2 a minute.

A check was added so a stopped sensor is noticed. The agent reports the state of the Suricata service every five minutes, and a Wazuh rule pushes when the state is anything other than active. It was tested by stopping the service: the push arrived.

Suricata was then added to pfSense as one instance on the DMZ interface, with blocking off and alerts sent to the system log, which pfSense already forwards to Wazuh. The visibility question was tested directly. Marker requests were sent from the DMZ and from the office network, and the package's own logs were counted by source network. The DMZ requests were there. The office count was zero. On this firewall the instance stays on its VLAN.

pfSense forwards its log lines without a hostname, so Wazuh's stock decoders do not recognize them. A decoder was written from a real captured line, with three rules on top, and tested with `wazuh-logtest` before the manager was restarted. Two test requests produced two pushes.

Evidence: 01-suricata-install-output.png shows the install script from step 1 to DONE with the signature count. 02-suricata-status.png shows the service active, signatures loaded, and packets seen with none dropped. 03-wazuh-pipeline-test-alerts.png shows rule 100720 in the Wazuh dashboard for the three test requests. 04-alert-rate-before-and-after.png shows the alert count by signature before and after suppression. 05-service-check-alert.png shows rule 100414 firing when the service was stopped. 06-pfsense-suricata-interface.png shows the one instance on the DMZ interface with blocking off. 07-pfsense-visibility-test.png shows the counts by source network with zero for the office. 08-wazuh-logtest-pfsense-decoder.png shows a real pfSense alert line decoded into fields and matched to rule 100723.

## Steps Taken

The full procedure is in phase-9-network-intrusion-detection-runbook.md. The parts were:

1. Research where each sensor can see, and decide the order
2. Gather read-only facts from VMID 200: memory, processor count, network card, package source, log disk
3. Try the install on a test system with the same Suricata series, including forced failures
4. Install Suricata on VMID 200 with the script, which tests the configuration, starts the service, and sends a local test request
5. Add the Wazuh rules for the alerts, tested against sample lines before the manager restarts
6. Prove the path with the marker from the machine itself, from the desktop, and from a phone on cellular data
7. Read the first real alerts, suppress the protocol notices, and reload the rules
8. Add the five-minute service check and its two Wazuh rules, and prove it by stopping the service
9. Install the Suricata package on pfSense with one detection-only instance on the DMZ interface
10. Add a local test signature on pfSense and prove the instance sees DMZ traffic
11. Test whether the instance sees other VLANs
12. Identify and suppress one repeating notice on the firewall sensor
13. Write the decoder and rules for pfSense alert lines from a real captured line, test them, and prove them with two test requests

Two things are worth calling out.

The test is a signature I wrote, not an attack. It looks for a marker word in a web address. That means the whole path can be tested at any time, from anywhere, with a browser, and nothing about the test would trouble an upstream provider. The marker is kept private, because anyone who knows it could set off the test alert from outside.

Every rule and decoder was run through `wazuh-logtest` against sample lines by the installer itself, and the installer refuses to restart the manager if any sample lands on the wrong rule or level. A broken rule file can stop a Wazuh manager from starting, and this one monitors everything else.

## Troubleshooting Notes

Seven issues came up. All are written out in the runbook with symptom, cause, and fix. Three are worth reading here.

Suricata would not start on loopback with the packaged capture settings. This was found on the test system, not on the live machine. Loopback's packet size limit is far larger than a network card's, and the default capture method cannot hold a packet that large. Of four capture settings tried, one worked. If this had been found on VMID 200 it would have been an evening of reading logs on a production guest.

The first test of the firewall sensor showed nothing, three times, for three different reasons. The outside test site that was supposed to trigger a stock signature returned nothing useful. The next test requests were sent while the engine was still loading its signatures after a change. And in between, a restart was done that was never needed. None of it was resolved by trying again. It was resolved by reading the package's own log for the line that says the engine has started, and its HTTP log to confirm the request had been seen at all, and by replacing the outside test with a local signature I control.

The sensor on VMID 200 was left stopped for about twelve minutes. A repeat of the stop test was cancelled part way through, after the stop and before the start. Nobody noticed until the stopped state showed up in a screenshot taken for another reason. The service check did what it was built to do the first time, and it is limited to one push an hour so an outage does not flood the phone, which means a second stop inside the same hour is silent. A test that stops a security service needs its own last step, written down, that confirms the service is running again.

## Current Status

Both sensors are running in detection-only mode. Alerts from both reach Wazuh and are decoded into fields. The test signatures on both produce a push. A stopped sensor on VMID 200 produces a push within about five minutes.

Open items:

- Tuning. For the next few weeks the alerts are reviewed weekly by signature and count. Expected and false ones are suppressed, each with a reason. Which alerts notify and which are only recorded is being adjusted during this period
- The firewall sensor's health check is not yet at the same level as the one on VMID 200
- The intrusion prevention agent on VMID 200 already reads the reverse proxy's logs, so some events are reported by both it and Suricata. That is useful for tuning now and may need tidying later
- Signature updates on VMID 200 run daily from a scheduled job. A failed update is not yet reported
- A fresh pfSense configuration backup is needed now that the package and its settings exist
- Neither sensor blocks. Whether either should is a decision for after tuning
- Traffic between two guests in the DMZ never crosses the firewall, so the firewall sensor will not see it
- This work is not yet logged in GLPI

## Portfolio Card

Designed and deployed two-layer network intrusion detection for the internet-facing segment of a segmented home lab. Research before the build showed that the planned sensor location on the firewall could not read any web request, because traffic is decrypted only inside the guest, so the design was changed to put a Suricata sensor on the guest watching both its network card and its loopback interface, with the visitor's real address recovered from the proxy header. Found and solved a loopback capture failure on a test system before the live install. Wrote the installer to back up, run the engine's own configuration test, and restore itself on any failure. Integrated alerts into Wazuh with local rules, and wrote a custom decoder from a captured log line for the firewall's alerts, which arrive without a hostname and are not recognized by the stock decoders. Every rule and decoder is tested against sample lines by its installer before the manager is restarted. Proved the full path, packet to phone, with a harmless local test signature from three vantage points including cellular through the public name. Cut alert volume by about 95 percent in the first hour by suppressing protocol notices with a live rule reload. Added a five-minute service check that pushes when the sensor stops. Added a second, independent sensor on pfSense and tested by measurement, not assumption, that it sees only its own VLAN.

## AI Use Statement

AI was used through this whole phase, and this section records what it did, including what it got wrong.

Where it helped: the research that changed the design. It found that the web traffic is only readable on the guest's loopback, and it found the package maintainer's warning about VLAN interfaces, and it brought both to me as a decision with the trade-offs laid out instead of building what I had first asked for. It installed the same Suricata series on a test system and ran the scripts for real before I ran them, which is where the loopback failure was caught. It wrote installers that test their own work and undo it on failure. It wrote the decoder from a real line I captured, not from a description of the format.

The decisions are mine. Putting the sensor on the virtual machine first. Adding the firewall sensor the same day instead of leaving it for later. Detection only. The rule number ranges. Adding the service check. What gets suppressed and what does not.

Where it was wrong, because that is the more useful half:

It told me what the icons on the pfSense alerts page do, and told me to restart the Suricata interface after adding a suppression, from memory. I had to tell it again to stop guessing and research. When it did, the vendor's documentation and the package maintainer's posts showed the restart was not needed. The icon applies the change to the running engine.

It gave me an outside test site to trigger a stock signature. It returned nothing useful. The local test signature that replaced it is better in every way and should have been the plan from the start, since the same approach was already working on the virtual machine.

It had me send test requests while the engine was still loading its signatures, then treated the empty result as a finding. The engine's own log had the start time in it the whole time.

It gave me a stop test to repeat, and when I cancelled it part way, Suricata on VMID 200 stayed stopped. It caught this later from a screenshot. It should not have been possible to leave that test half done without a clear instruction to check the service.

Its first decoder used a field name that collided with the installer's own check of the test output. That was caught in its testing, before it reached me, and the field was renamed.

The pattern is the one in the other projects in this repository. It is strong when it researches first and tests on a real system before I do. It is weak in exactly the moments it skips that and answers from memory, and it does not always know which of the two it is doing. Nothing here was trusted until it had been run and the output read.

## Files In This Folder

- README.md, this document
- phase-9-network-intrusion-detection-runbook.md, the full procedure with every command, the expected output, and what was observed
- scripts/suricata-vm200.sh, installs and configures Suricata on the guest, tests it, connects it to the Wazuh agent, and can take it all back out. Published copy: the machine name, the local service port, and the test marker are read from a local file that is not in the repository
- scripts/add-suricata-wazuh-rules.sh, adds Wazuh rules 100720 and 100721 with a sample test before the manager restarts. Published copy: the level of the high-severity rule is read from the same local file, and the sample lines use placeholder addresses, ports, and marker
- scripts/add-suricata-service-check-rules.sh, adds Wazuh rules 100413 and 100414 for the five-minute service check
- scripts/add-pfsense-suricata-wazuh-rules.sh, adds the decoder for pfSense Suricata lines and Wazuh rules 100722 to 100724. Published copy: the same level setting, and placeholder public addresses and ports in the sample lines
- scripts/ids-site.conf.example, the format of that local file, with placeholder values
- screenshots/01-suricata-install-output.png, the install script output
- screenshots/02-suricata-status.png, service state, signatures loaded, packets seen
- screenshots/03-wazuh-pipeline-test-alerts.png, rule 100720 for the three test requests
- screenshots/04-alert-rate-before-and-after.png, alert counts before and after suppression
- screenshots/05-service-check-alert.png, rule 100414 when the service was stopped
- screenshots/06-pfsense-suricata-interface.png, the one instance on the DMZ interface
- screenshots/07-pfsense-visibility-test.png, counts by source network
- screenshots/08-wazuh-logtest-pfsense-decoder.png, a pfSense alert line decoded and matched
- ../phase-7-dmz-and-r730-bring-up, the DMZ these sensors watch

#!/bin/bash
#
# Script:   fix-push-notifications-v2-20261117.sh
# Author:   SteelByte
# Date:     2026-11-17
# Host:     VM 202 (Wazuh manager, hostname wazuh). Run as root.
# Purpose:  Cut Pushover pushes down to the ones that matter.
#           1. Rules (logged only, no push):
#                100616  desktop executable written to Temp (child of 92213)
#                100617  Sysmon svchost suspicious process (child of 61618)
#                100618  multiple Windows system error events (child of 61110)
#                100619  netsh firewall rule added (child of 92043)
#                100507  snapd mount units on Linux (child of 100504)
#                100604  scheduled task created: level 10 lowered to 3
#           2. custom-pushover becomes a dedup wrapper:
#                - same rule on the same machine pushes once per 30 minutes
#                - rip failure (100492) pushes once per job
#                - caps: 10 pushes per hour, 50 per day, one notice when hit
#                - the next push says how many were held back
#              The original sender is kept as custom-pushover-send and is
#              never opened or printed by this script (keys stay private).
#           Backs up both files, checks the config, restarts the manager,
#           tests the wrapper with a fake sender, and restores everything
#           automatically if any step fails.
# Usage:    bash /home/****/fix-push-notifications-v2-20261117.sh
#

# ---------------- Variables ----------------
EXPECTED_HOST="wazuh"
OSSEC="/var/ossec"
RULES_FILE="$OSSEC/etc/rules/local_rules.xml"
INTEG_DIR="$OSSEC/integrations"
WRAPPER="$INTEG_DIR/custom-pushover"
SENDER="$INTEG_DIR/custom-pushover-send"
ANALYSISD="$OSSEC/bin/wazuh-analysisd"
STAMP="$(date '+%Y%m%d-%H%M%S')"
RULES_BAK="/root/local_rules.xml.bak-$STAMP"
WRAPPER_BAK="/root/custom-pushover.bak-$STAMP"
LOG_FILE="/var/log/fix-push-notifications.log"
WORK="$(mktemp -d /tmp/pushfix.XXXXXX)"    # /tmp, because the wazuh user cannot enter /root

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

restore_and_exit() {
    log "FAILED: $1"
    cp -p "$RULES_BAK" "$RULES_FILE"
    cp -p "$WRAPPER_BAK" "$WRAPPER"
    rm -f "$SENDER"
    rm -rf "$WORK"
    systemctl restart wazuh-manager
    log "RESTORED: rules and custom-pushover put back from /root/*.bak-$STAMP, manager restarted."
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
for f in "$RULES_FILE" "$WRAPPER" "$ANALYSISD"; do
    if [ ! -f "$f" ]; then
        log "ERROR: $f not found. Nothing was changed."
        exit 1
    fi
done
if [ -e "$SENDER" ]; then
    log "ERROR: $SENDER already exists (script already run?). Nothing was changed."
    exit 1
fi
if grep -qE 'id="(10061[6-9]|100507)"' "$RULES_FILE"; then
    log "ERROR: a rule id 100616-100619 or 100507 already exists. Nothing was changed."
    exit 1
fi
N604=$(grep -cF '<rule id="100604" level="10">' "$RULES_FILE")
if [ "$N604" != "1" ]; then
    log "ERROR: expected rule 100604 at level 10 once, found $N604 times. Nothing was changed."
    exit 1
fi
if ! grep -q 'sys.argv\[1\], sys.argv\[2\], sys.argv\[3\]' "$WRAPPER"; then
    log "ERROR: custom-pushover does not look like the expected sender. Nothing was changed."
    exit 1
fi
if runuser -u wazuh -- test -w "$OSSEC/logs"; then
    log "OK: wazuh user can write $OSSEC/logs (dedup state goes there)."
else
    log "ERROR: wazuh user cannot write $OSSEC/logs. Nothing was changed."
    exit 1
fi

# ---------------- Build new files ----------------
cat > "$WORK/custom-pushover" <<'PYEOF'
#!/usr/bin/env python3
# custom-pushover: dedup and rate-limit wrapper in front of custom-pushover-send.
# Author: SteelByte. Added 2026-11-17 by fix-push-notifications-v2-20261117.sh.
# Same rule on the same machine pushes once per WINDOW; rip failures once per
# job; hourly and daily caps; the next push reports how many were held back.
# Every alert is still logged in Wazuh. If the dedup logic itself fails, the
# alert is sent anyway.
import sys, os, json, time, fcntl, subprocess, tempfile, datetime

SENDER = os.environ.get("PUSH_SENDER", "/var/ossec/integrations/custom-pushover-send")
STATE = os.environ.get("PUSH_STATE", "/var/ossec/logs/pushover-dedup.json")
LOCK = STATE + ".lock"
LOG = "/var/ossec/logs/integrations.log"
WINDOW = 1800                      # seconds between pushes for the same rule and machine
ONCE_PER_JOB_RULES = {"100492"}    # rip or compression failed: one push per job
JOB_WINDOW = 30 * 86400
HOUR_CAP = 10
DAY_CAP = 50
KEEP = 32 * 86400

def log(msg):
    try:
        with open(LOG, "a") as f:
            f.write("{} custom-pushover-dedup: {}\n".format(datetime.datetime.now().isoformat(), msg))
    except Exception:
        pass

def send(path):
    try:
        return subprocess.run([SENDER, path] + sys.argv[2:], timeout=60).returncode
    except Exception as e:
        log("ERROR running sender: {}".format(e))
        return 1

def send_modified(alert, note):
    alert.setdefault("rule", {})
    alert["rule"]["description"] = str(alert["rule"].get("description", "")) + note
    fd, tmp = tempfile.mkstemp(prefix="pushover-", suffix=".json", dir=os.path.dirname(STATE))
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(alert, f)
        return send(tmp)
    finally:
        try:
            os.unlink(tmp)
        except Exception:
            pass

def hhmm(t):
    return datetime.datetime.fromtimestamp(t).strftime("%H:%M")

def main():
    if len(sys.argv) < 2:
        log("ERROR: no alert file given")
        return 1
    alert_file = sys.argv[1]
    try:
        with open(alert_file) as f:
            alert = json.load(f)
    except Exception as e:
        log("ERROR reading alert, sending as is: {}".format(e))
        return send(alert_file)
    now = time.time()
    try:
        rule = alert.get("rule", {})
        rid = str(rule.get("id", "?"))
        agent = str(alert.get("agent", {}).get("name", "?"))
        key = rid + "|" + agent
        win = WINDOW
        if rid in ONCE_PER_JOB_RULES:
            job = alert.get("data", {}).get("homelab_rip", {}).get("job", "?")
            key += "|" + str(job)
            win = JOB_WINDOW
        with open(LOCK, "a") as lk:
            fcntl.flock(lk, fcntl.LOCK_EX)
            try:
                with open(STATE) as f:
                    st = json.load(f)
            except Exception:
                st = {}
            keys = st.get("keys", {})
            sent = [t for t in st.get("sent", []) if now - t < 86400]
            capheld = int(st.get("capheld", 0))
            capnotice = float(st.get("capnotice", 0))
            k = keys.get(key)
            notice = False
            if k and now - k["last"] < win:
                k["held"] = k.get("held", 0) + 1
                decision = "held (repeat of rule {} on {} since {})".format(rid, agent, hhmm(k["last"]))
            elif sum(1 for t in sent if now - t < 3600) >= HOUR_CAP or len(sent) >= DAY_CAP:
                capheld += 1
                decision = "held by cap ({} per hour / {} per day)".format(HOUR_CAP, DAY_CAP)
                if now - capnotice >= 3600:
                    capnotice = now
                    notice = True
            else:
                note = ""
                if k and k.get("held", 0):
                    note += " (+{} more like this held back since {})".format(k["held"], hhmm(k["last"]))
                if capheld:
                    note += " (+{} other pushes held by the push cap, see dashboard)".format(capheld)
                    capheld = 0
                keys[key] = {"last": now, "held": 0}
                sent.append(now)
                decision = "send"
            for old in [x for x, v in keys.items() if now - v["last"] > KEEP]:
                del keys[old]
            st = {"keys": keys, "sent": sent, "capheld": capheld, "capnotice": capnotice}
            tmp = STATE + ".tmp"
            with open(tmp, "w") as f:
                json.dump(st, f)
            os.replace(tmp, STATE)
    except Exception as e:
        log("ERROR in dedup, sending anyway: {}".format(e))
        return send(alert_file)
    if decision == "send":
        log("send rule {} agent {}{}".format(rid, agent, note))
        return send_modified(alert, note) if note else send(alert_file)
    log("{}: rule {} agent {}".format(decision, rid, agent))
    if notice:
        cap = {"rule": {"id": "push-cap", "level": 10,
               "description": "PUSH LIMIT reached ({} per hour / {} per day). More alerts are logged only until it clears. Check the Wazuh dashboard.".format(HOUR_CAP, DAY_CAP)},
               "agent": {"name": "wazuh", "id": "000"}}
        return send_modified(cap, "")
    return 0

if __name__ == "__main__":
    sys.exit(main())
PYEOF

cat > "$WORK/rules-add.xml" <<'XMLEOF'

<!-- Push refinement, added 2026-11-17 by fix-push-notifications-v2-20261117.sh. All logged only (no push). -->
<group name="local,push_tuning,">

  <rule id="100616" level="3">
    <if_sid>92213</if_sid>
    <options>no_full_log</options>
    <description>Desktop: executable written to a Temp folder by $(win.eventdata.image) (installers and Windows tools do this; logged only)</description>
  </rule>

  <rule id="100617" level="3">
    <if_sid>61618</if_sid>
    <description>Desktop: Sysmon svchost.exe suspicious process (routine here; logged only)</description>
  </rule>

  <rule id="100618" level="3">
    <if_sid>61110</if_sid>
    <description>Desktop: multiple Windows system error events (logged only)</description>
  </rule>

  <rule id="100619" level="3">
    <if_sid>92043</if_sid>
    <description>Desktop: netsh used to add a firewall rule (installers do this; logged only)</description>
  </rule>

  <rule id="100507" level="3">
    <if_sid>100504</if_sid>
    <field name="file" type="pcre2">^/etc/systemd/system/(snap-|snapd\.|[^/]+\.wants/snap-)</field>
    <description>Linux: snapd mount unit added or removed by a snap refresh (logged only): $(file)</description>
  </rule>

</group>
XMLEOF

if python3 -c "import py_compile,sys; py_compile.compile(sys.argv[1], doraise=True)" "$WORK/custom-pushover"; then
    log "OK: new wrapper compiles."
else
    log "ERROR: new wrapper does not compile. Nothing was changed."
    exit 1
fi

# ---------------- Backups ----------------
if cp -p "$RULES_FILE" "$RULES_BAK" && cp -p "$WRAPPER" "$WRAPPER_BAK"; then
    log "OK: backups saved: $RULES_BAK and $WRAPPER_BAK"
else
    log "ERROR: backup failed. Nothing was changed."
    exit 1
fi

# ---------------- Install ----------------
if cp -p "$WRAPPER" "$SENDER" && cat "$WORK/custom-pushover" > "$WRAPPER"; then
    log "OK: sender kept as $SENDER; dedup wrapper installed as $WRAPPER ($(stat -c '%U:%G %a' "$WRAPPER"))."
else
    restore_and_exit "could not install the wrapper."
fi

if sed 's|<rule id="100604" level="10">|<rule id="100604" level="3">|' "$RULES_BAK" > "$RULES_FILE" && cat "$WORK/rules-add.xml" >> "$RULES_FILE"; then
    log "OK: 100604 lowered to level 3; rules 100616-100619 and 100507 added."
else
    restore_and_exit "could not write the rules file."
fi

if "$ANALYSISD" -t > "$WORK/analysisd-test.txt" 2>&1; then
    log "OK: wazuh-analysisd -t config check passed."
else
    tail -n 5 "$WORK/analysisd-test.txt" | tee -a "$LOG_FILE"
    restore_and_exit "wazuh-analysisd -t config check failed."
fi

# ---------------- Wrapper self-test (fake sender, nothing is pushed) ----------------
cat > "$WORK/fake-sender" <<'FAKEEOF'
#!/bin/bash
echo "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["rule"]["description"])' "$1")" >> "$(dirname "$0")/fake-sent.txt"
FAKEEOF
chmod 755 "$WORK/fake-sender"
chown -R wazuh:wazuh "$WORK"
chmod 750 "$WORK"
mk_alert() {
    printf '{"rule":{"id":"%s","level":10,"description":"%s"},"agent":{"name":"%s","id":"999"}}' "$1" "$2" "$3" > "$WORK/$4"
    chown wazuh:wazuh "$WORK/$4"
}
mk_alert "selftest1" "selftest A" "selftest-host" a1.json
mk_alert "selftest2" "selftest B" "selftest-host" a2.json
for f in a1.json a1.json a1.json a2.json; do
    runuser -u wazuh -- env PUSH_SENDER="$WORK/fake-sender" PUSH_STATE="$WORK/state.json" \
        "$WRAPPER" "$WORK/$f" x y > /dev/null 2>&1
done
SENT=$(wc -l < "$WORK/fake-sent.txt" 2>/dev/null || echo 0)
if [ "$SENT" = "2" ] && grep -q 'selftest A' "$WORK/fake-sent.txt" && grep -q 'selftest B' "$WORK/fake-sent.txt"; then
    log "OK: self-test passed: 4 test alerts gave 2 sends (2 repeats held), run as the wazuh user."
else
    log "self-test output: $(tr '\n' '|' < "$WORK/fake-sent.txt" 2>/dev/null)"
    restore_and_exit "wrapper self-test failed (expected 2 sends, got $SENT)."
fi

# ---------------- Restart and confirm ----------------
if systemctl restart wazuh-manager && sleep 15 && systemctl is-active --quiet wazuh-manager; then
    log "OK: wazuh-manager restarted and active."
else
    restore_and_exit "wazuh-manager did not come back up."
fi
if pgrep -x wazuh-integrato > /dev/null || pgrep -f wazuh-integratord > /dev/null; then
    log "OK: wazuh-integratord running."
else
    restore_and_exit "wazuh-integratord is not running."
fi

rm -rf "$WORK"
log "DONE: push refinement installed. Backups: $RULES_BAK and $WRAPPER_BAK"
exit 0

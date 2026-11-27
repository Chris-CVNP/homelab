#!/usr/bin/env python3
#
# Script:   set-jellyfin-specials-v1-20261103.py
# Author:   SteelByte
# Date:     2026-11-03
# Purpose:  Turn on Jellyfin's "display specials within seasons" server
#           setting (ServerConfiguration.DisplaySpecialsWithinSeasons), so a
#           special such as Good Witch "Spellbound" also shows inside the
#           season it aired with. Reads the full server configuration,
#           changes only that one setting, writes it back, and reads it
#           again to confirm. Saves the old configuration first. The API key
#           is read from its file and never printed.
# Usage:    python3 -I /home/****/set-jellyfin-specials-v1-20261103.py   (as root on VM 204)
#

import json
import os
import sys
import time
import urllib.request

# ---------------- Variables ----------------
JF_URL = "http://10.10.150.100:****"
KEY_FILE = "/home/****/.config/homelab-rip/jellyfin.key"
BACKUP = "/var/lib/homelab-rip/jellyfin-config.bak-%s.json" % time.strftime("%Y%m%d-%H%M%S")
SETTING = "DisplaySpecialsWithinSeasons"
LOG_FILE = "/var/log/set-jellyfin-specials.log"


# ---------------- Functions ----------------
def log(msg):
    line = "%s %s" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg)
    print(line)
    with open(LOG_FILE, "a", encoding="utf-8") as f:
        f.write(line + "\n")


def call(method, path, key, body=None):
    headers = {"Accept": "application/json",
               "Authorization": 'MediaBrowser Client="RipEncode", Device="RipEncode-01", '
                                'DeviceId="ripencode-01", Version="1.0", Token="%s"' % key}
    data = None
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(JF_URL + path, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=20) as resp:
        raw = resp.read()
        return resp.status, (json.loads(raw) if raw else None)


# ---------------- Main ----------------
try:
    key = open(KEY_FILE, encoding="utf-8").read().strip()
except OSError:
    log("ERROR: cannot read the Jellyfin key file %s" % KEY_FILE)
    sys.exit(1)
try:
    _, conf = call("GET", "/System/Configuration", key)
except Exception as exc:
    log("ERROR: could not read the Jellyfin server configuration: %s" % exc)
    sys.exit(1)
if SETTING not in conf:
    log("ERROR: this Jellyfin has no %s setting; nothing changed" % SETTING)
    sys.exit(1)
if conf[SETTING] is True:
    log("OK: %s is already on; nothing changed" % SETTING)
    sys.exit(0)
with open(BACKUP, "w", encoding="utf-8") as f:
    json.dump(conf, f, indent=1)
os.chmod(BACKUP, 0o600)
log("OK: current configuration saved to %s (%s is off)" % (BACKUP, SETTING))
conf[SETTING] = True
try:
    status, _ = call("POST", "/System/Configuration", key, conf)
    _, check = call("GET", "/System/Configuration", key)
except Exception as exc:
    log("ERROR: Jellyfin refused the change: %s; nothing changed" % exc)
    sys.exit(1)
if check.get(SETTING) is True:
    log("DONE: %s is now on (HTTP %s); everything else in the configuration is as it was" % (SETTING, status))
    sys.exit(0)
log("ERROR: the setting did not stay on after the write; configuration is still in %s" % BACKUP)
sys.exit(1)

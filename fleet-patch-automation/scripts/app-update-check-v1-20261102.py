#!/usr/bin/env python3
#
# Script:   app-update-check.py   (installed as /usr/local/sbin/app-update-check.py)
# Author:   SteelByte
# Date:     2026-11-02
# Purpose:  Stage 2C: notify-only check for software apt does not update.
#             docker  (VM 201) every running container's image against
#                     Docker Hub: a newer version with the same tag shape
#                     ([version]-alpine -> [version]-alpine, [version] -> [version]),
#                     and the same tag rebuilt on Hub (base image security
#                     fixes; the local digest no longer matches).
#             caddy   (VM 200) the installed Caddy against Caddy's latest
#                     GitHub release. Caddy updates itself from its apt
#                     repository; this catches that repository failing again.
#           Nothing is ever pulled, installed or restarted. One event goes to
#           /var/log/homelab-patch/patch.json:
#             app-ready    something new found       (rule 100767, push)
#             app-pending  same findings as last run (rule 100760, logged)
#             app-current  nothing new               (rule 100760, logged)
#             failed       the check itself failed   (rule 100762, push)
# Usage:    app-update-check.py docker | caddy        (as root, from the timer)
#

import json
import os
import re
import socket
import subprocess
import sys
import time
import urllib.request
from datetime import datetime, timezone

# ---------------- Variables ----------------
EVENT_FILE = "/var/log/homelab-patch/patch.json"
LOG_FILE = "/var/log/homelab-patch/app-update-check.log"
STATE_FILE = "/var/lib/homelab-patch/app-update-check.json"
HUB = "https://hub.docker.com/v2/repositories"
GITHUB_LATEST = "https://api.github.com/repos/caddyserver/caddy/releases/latest"
HUB_PAGES = 5
CADDY_GRACE_DAYS = 3
TIMEOUT = 20


# ---------------- Functions ----------------
def log(msg):
    line = "%s %s" % (datetime.now().strftime("%Y-%m-%d %H:%M:%S"), msg)
    print(line)
    with open(LOG_FILE, "a", encoding="utf-8") as f:
        f.write(line + "\n")


def event(status, pending, detail):
    detail = re.sub(r'["\\\n]', " ", detail)[:400]
    rec = {"homelab_patch": {"host": socket.gethostname(), "status": status, "mode": "notify",
                             "upgraded": 0, "pending": int(pending), "detail": detail}}
    with open(EVENT_FILE, "a", encoding="utf-8") as f:
        f.write(json.dumps(rec, separators=(",", ":")) + "\n")
    log("EVENT: %s, %d pending: %s" % (status, pending, detail))


def get_json(url):
    req = urllib.request.Request(url, headers={"Accept": "application/json",
                                               "User-Agent": "homelab-app-update-check"})
    with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
        return json.load(resp)


def vkey(text):
    return tuple(int(n) for n in re.findall(r"\d+", text))


def shape(tag):
    """Regex for tags shaped like <tag>: same separators and words, any numbers."""
    return re.compile("^" + re.sub(r"\d+", r"\\d+", re.escape(tag)) + "$")


def hub_repo(image):
    """docker.io/library/caddy:[version]-alpine -> ('library/caddy', '[version]-alpine')"""
    name, _, tag = image.rpartition(":")
    if not name or "/" in tag:
        return None, None
    name = re.sub(r"^(docker\.io|index\.docker\.io|registry-1\.docker\.io)/", "", name)
    if "." in name.split("/")[0] or ":" in name.split("/")[0]:
        return None, None            # another registry, not Docker Hub
    if "/" not in name:
        name = "library/" + name
    return name, tag


def docker_findings():
    out = subprocess.run(["docker", "ps", "--format", "{{.Image}}"], capture_output=True,
                         text=True, check=True).stdout.split()
    findings, checked = [], 0
    for image in sorted(set(out)):
        repo, tag = hub_repo(image)
        if not repo or not re.search(r"\d", tag):
            log("SKIP: %s (not a versioned Docker Hub tag)" % image)
            continue
        checked += 1
        short = repo.replace("library/", "")
        digests = subprocess.run(["docker", "image", "inspect", "--format", "{{json .RepoDigests}}", image],
                                 capture_output=True, text=True, check=True).stdout
        local = {d.split("@", 1)[1] for d in json.loads(digests or "[]") if "@" in d}
        remote = get_json("%s/%s/tags/%s" % (HUB, repo, tag))
        if local and remote.get("digest") and remote["digest"] not in local:
            findings.append("%s:%s was rebuilt on Docker Hub %s (base image fixes): pull it"
                            % (short, tag, str(remote.get("last_updated", ""))[:10]))
        pat, cur = shape(tag), vkey(tag)
        newer = set()
        url = "%s/%s/tags?page_size=100&ordering=last_updated" % (HUB, repo)
        for _ in range(HUB_PAGES):
            page = get_json(url)
            for t in page.get("results", []):
                n = t.get("name", "")
                if pat.match(n) and vkey(n) > cur:
                    newer.add(n)
            url = page.get("next")
            if not url:
                break
        if newer:
            best = max(newer, key=vkey)
            same = [n for n in newer if vkey(n)[:2] == cur[:2]]
            if same and max(same, key=vkey) != best:
                findings.append("%s %s -> %s (same series; newest series %s)"
                                % (short, tag, max(same, key=vkey), best))
            else:
                findings.append("%s %s -> %s" % (short, tag, best))
        log("CHECKED: %s local %s, Hub %s, newer: %s"
            % (image, ",".join(sorted(local))[:19] or "none", str(remote.get("digest"))[:19],
               ", ".join(sorted(newer, key=vkey)) or "none"))
    if checked == 0:
        raise RuntimeError("no running containers with a versioned Docker Hub image")
    howto = " To update: change the tag in the compose file (docker compose ls shows it), then docker compose pull and docker compose up -d in that folder."
    return findings, howto


def caddy_findings():
    out = subprocess.run(["caddy", "version"], capture_output=True, text=True, check=True).stdout
    m = re.match(r"v?(\d+\.\d+\.\d+)", out.strip())
    if not m:
        raise RuntimeError("could not read the Caddy version from: %s" % out.strip()[:60])
    installed = m.group(1)
    rel = get_json(GITHUB_LATEST)
    latest = str(rel.get("tag_name", "")).lstrip("v")
    if not re.match(r"^\d+\.\d+\.\d+$", latest):
        raise RuntimeError("unexpected GitHub release tag %s" % rel.get("tag_name"))
    published = datetime.strptime(rel["published_at"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    age = (datetime.now(timezone.utc) - published).days
    log("CHECKED: caddy installed %s, GitHub latest %s (%d days old)" % (installed, latest, age))
    findings = []
    if vkey(latest) > vkey(installed) and age >= CADDY_GRACE_DAYS:
        findings.append("Caddy %s was released %d days ago; this machine still has %s, so the nightly update is not getting it (Caddy apt repository failing again?)"
                        % (latest, age, installed))
    howto = " Check: sudo apt-get update 2>&1 | grep -i cloudsmith"
    return findings, howto


# ---------------- Main ----------------
if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode not in ("docker", "caddy"):
        print("Usage: app-update-check.py docker | caddy")
        sys.exit(1)
    if os.geteuid() != 0:
        print("ERROR: run as root.")
        sys.exit(1)
    os.makedirs(os.path.dirname(EVENT_FILE), exist_ok=True)
    os.makedirs(os.path.dirname(STATE_FILE), exist_ok=True)
    try:
        findings, howto = docker_findings() if mode == "docker" else caddy_findings()
    except Exception as exc:
        event("failed", 0, "%s update check failed: %s" % (mode, exc))
        sys.exit(1)
    try:
        last = json.load(open(STATE_FILE, encoding="utf-8")).get(mode, [])
    except (OSError, ValueError):
        last = []
    if not findings:
        event("app-current", 0, "%s: nothing new" % mode)
    elif sorted(findings) == sorted(last):
        event("app-pending", len(findings), "Still waiting (already reported): " + "; ".join(findings))
    else:
        event("app-ready", len(findings), "; ".join(findings) + "." + howto)
    try:
        state = json.load(open(STATE_FILE, encoding="utf-8"))
    except (OSError, ValueError):
        state = {}
    state[mode] = findings
    json.dump(state, open(STATE_FILE, "w", encoding="utf-8"))
    sys.exit(0)

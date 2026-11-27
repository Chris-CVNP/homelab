#!/usr/bin/env python3
#
# Script:   imdb-index-update.py   (installed as /usr/local/sbin/imdb-index-update.py)
# Author:   SteelByte
# Date:     2026-11-03, v1
# Purpose:  Weekly on VM 204 (imdb-index.timer): download the IMDb
#           non-commercial datasets title.episode and title.basics and build
#           /var/lib/homelab-rip/imdb.sqlite, the local index ripnames.py uses
#           as the third episode-name source. Only TV series, mini-series and
#           episodes are kept. The new index is built beside the old one and
#           swapped in only when complete, so a failed run leaves last week's.
#           Information courtesy of IMDb (https://www.imdb.com). Used with
#           permission. Personal, non-commercial use only.
# Usage:    imdb-index-update.py            (run by imdb-index.service)
#           imdb-index-update.py --from DIR (build from already downloaded .tsv.gz files)
#

import csv
import gzip
import os
import re
import shutil
import sqlite3
import sys
import time
import urllib.request

# ---------------- Variables ----------------
BASE = "https://datasets.imdbws.com/"
FILES = ("title.episode.tsv.gz", "title.basics.tsv.gz")
WORK = "/var/tmp/imdb-index"
DB = "/var/lib/homelab-rip/imdb.sqlite"
NEED_FREE_GB = 4
UA = "RipEncode-01/7.0 (SteelByte home lab media library; personal non-commercial use)"
KINDS = {"tvSeries": 1, "tvMiniSeries": 1, "tvEpisode": 2}


# ---------------- Functions ----------------
def log(msg):
    print(time.strftime("%Y-%m-%d %H:%M:%S ") + msg, flush=True)


def norm(text):
    return re.sub(r"[^a-z0-9]", "", str(text or "").lower())


def free_gb(path):
    st = os.statvfs(path)
    return st.f_bavail * st.f_frsize / 1e9


def download(name):
    dest = os.path.join(WORK, name)
    req = urllib.request.Request(BASE + name, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as resp, open(dest + ".part", "wb") as out:
        shutil.copyfileobj(resp, out, 1 << 20)
    os.replace(dest + ".part", dest)
    log("downloaded %s (%.0f MB)" % (name, os.path.getsize(dest) / 1e6))
    return dest


def rows(path):
    with gzip.open(path, "rt", encoding="utf-8", newline="") as f:
        reader = csv.reader(f, delimiter="\t", quoting=csv.QUOTE_NONE)
        next(reader, None)
        for r in reader:
            yield r


def num(v):
    return int(v) if v and v != "\\N" and v.isdigit() else None


def tt(v):
    return int(v[2:]) if v.startswith("tt") and v[2:].isdigit() else None


def build(src_dir):
    os.makedirs(os.path.dirname(DB), exist_ok=True)
    tmp = DB + ".new"
    if os.path.exists(tmp):
        os.remove(tmp)
    db = sqlite3.connect(tmp)
    db.executescript("""
        PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF;
        CREATE TABLE basics (tconst INTEGER PRIMARY KEY, kind INTEGER, title TEXT, norm TEXT, year INTEGER, runtime INTEGER);
        CREATE TABLE episode (tconst INTEGER PRIMARY KEY, parent INTEGER, season INTEGER, ep INTEGER);
        CREATE TABLE info (k TEXT PRIMARY KEY, v TEXT);
    """)
    n = 0
    batch = []
    for r in rows(os.path.join(src_dir, "title.episode.tsv.gz")):
        if len(r) < 4:
            continue
        s, e = num(r[2]), num(r[3])
        if s is None or e is None or tt(r[0]) is None or tt(r[1]) is None:
            continue
        batch.append((tt(r[0]), tt(r[1]), s, e))
        if len(batch) >= 50000:
            db.executemany("INSERT OR REPLACE INTO episode VALUES (?,?,?,?)", batch)
            n += len(batch)
            batch = []
    db.executemany("INSERT OR REPLACE INTO episode VALUES (?,?,?,?)", batch)
    n += len(batch)
    log("episodes with season and number: %d" % n)
    n, batch = 0, []
    for r in rows(os.path.join(src_dir, "title.basics.tsv.gz")):
        if len(r) < 8 or r[1] not in KINDS or tt(r[0]) is None:
            continue
        kind = KINDS[r[1]]
        batch.append((tt(r[0]), kind, r[2], norm(r[2]) if kind == 1 else None, num(r[5]), num(r[7])))
        if len(batch) >= 50000:
            db.executemany("INSERT OR REPLACE INTO basics VALUES (?,?,?,?,?,?)", batch)
            n += len(batch)
            batch = []
    db.executemany("INSERT OR REPLACE INTO basics VALUES (?,?,?,?,?,?)", batch)
    n += len(batch)
    log("TV series and episodes: %d" % n)
    db.executescript("""
        CREATE INDEX basics_norm ON basics (norm) WHERE kind = 1;
        CREATE INDEX episode_parent ON episode (parent, season);
    """)
    db.execute("INSERT INTO info VALUES ('built', ?)", (time.strftime("%Y-%m-%d %H:%M:%S"),))
    db.commit()
    series = db.execute("SELECT COUNT(*) FROM basics WHERE kind = 1").fetchone()[0]
    eps = db.execute("SELECT COUNT(*) FROM episode").fetchone()[0]
    db.close()
    if series < 100000 or eps < 1000000:
        os.remove(tmp)
        raise SystemExit("index looks incomplete (%d series, %d episodes); kept the old one" % (series, eps))
    os.chmod(tmp, 0o644)
    os.replace(tmp, DB)
    log("IMDb index ready: %s (%d series, %d episodes, %.0f MB)" % (DB, series, eps, os.path.getsize(DB) / 1e6))


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--from":
        build(sys.argv[2])
        return
    os.makedirs(WORK, exist_ok=True)
    for path in (WORK, os.path.dirname(DB)):
        if free_gb(path) < NEED_FREE_GB:
            raise SystemExit("less than %d GB free on %s; IMDb index not updated" % (NEED_FREE_GB, path))
    try:
        for name in FILES:
            download(name)
        build(WORK)
    finally:
        shutil.rmtree(WORK, ignore_errors=True)


# ---------------- Main ----------------
if __name__ == "__main__":
    main()

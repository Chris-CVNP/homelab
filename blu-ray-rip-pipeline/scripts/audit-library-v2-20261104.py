#!/usr/bin/env python3
#
# Script:   audit-library-v2-20261104.py
# Author:   SteelByte
# Date:     2026-11-03, v2 2026-11-04
# Purpose:  Read-only check on VM 204: which TV episodes were skipped or
#           ripped wrong. For every series and season in Jellyfin it lists
#             MISSING  episode numbers absent between E01 and the larger of
#                      TMDB's episode count and the highest number in the library
#             SHORT    library copies under 75% of TMDB's running time
#             NO E00   seasons with no special, when TMDB lists specials for the show
#             WRONG?   (v2) a library copy whose length is far from its own
#                      episode on TMDB but fits another episode of the season
#                      (two episodes filed under each other's numbers)
#           and the discs on record for that season (/var/lib/homelab-rip/discs.json).
#           Nothing is changed. No keys are printed.
# Usage:    python3 -I /home/****/audit-library-v2-20261104.py
#

import importlib.util
import json
import sys
import time

# ---------------- Variables ----------------
ANALYZE = "/usr/local/lib/homelab-rip/rip-analyze.py"
LEDGER = "/var/lib/homelab-rip/discs.json"
LOG_FILE = "/var/log/audit-library-gaps.log"
SHORT_RATIO = 0.75


# ---------------- Functions ----------------
def log(msg):
    line = time.strftime("%Y-%m-%d %H:%M:%S ") + msg
    print(line)
    try:
        with open(LOG_FILE, "a", encoding="utf-8") as f:
            f.write(line + "\n")
    except OSError:
        pass


def load(path):
    spec = importlib.util.spec_from_file_location("ra", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def tmdb_id_for(ra, name):
    found = (ra.tmdb("/search/tv", {"query": name}) or {}).get("results") or []
    exact = [r for r in found if ra.norm(r.get("name")) == ra.norm(name)]
    pick = exact[0] if exact else (found[0] if found else None)
    return pick["id"] if pick else None


def ledger_for(ra, show, season):
    try:
        recs = json.load(open(LEDGER, encoding="utf-8")).get("discs", [])
    except (OSError, ValueError):
        return []
    out = []
    for r in sorted(recs, key=lambda r: int(r.get("disc") or 0)):
        if ra.norm(r.get("title")) == ra.norm(show) and int(r.get("season") or 1) == int(season):
            eps = sorted(int(t["episode"]) for t in r.get("titles") or [] if t.get("episode") is not None)
            out.append("disc %s: %s" % (r.get("disc"), ", ".join("E%02d" % e for e in eps) or "none"))
    return out


def main():
    ra = load(ANALYZE)
    uid = ra.jf_user_id()
    if not uid:
        log("ERROR: Jellyfin could not be read")
        sys.exit(1)
    series = (ra.jellyfin("/Items", {"IncludeItemTypes": "Series", "Recursive": "true", "userId": uid}) or {}).get("Items", [])
    if not series:
        log("ERROR: no series found in Jellyfin")
        sys.exit(1)
    problems = 0
    for s in sorted(series, key=lambda x: x.get("Name") or ""):
        name = s.get("Name")
        seasons = (ra.jellyfin("/Shows/%s/Seasons" % s["Id"], {"userId": uid}) or {}).get("Items", [])
        nums = sorted(int(x["IndexNumber"]) for x in seasons if x.get("IndexNumber") is not None)
        tid = tmdb_id_for(ra, name)
        specials = ((ra.tmdb("/tv/%d/season/0" % tid, {}) or {}).get("episodes") or []) if tid else []
        for n in nums:
            lib = ra.jf_episodes(name, n) or {}
            rt = ra.tmdb_runtimes(tid, n) if (tid and n > 0) else {}
            top = max([max(rt) if rt else 0] + [e for e in lib if e > 0])
            missing = [e for e in range(1, top + 1) if e not in lib]
            short = [e for e, secs in lib.items()
                     if e > 0 and secs and rt.get(e, (None, None))[1] and secs < rt[e][1] * 60 * SHORT_RATIO]
            tol = lambda m: max(3.0, m * 0.08)
            wrong = []
            for e, secs in sorted(lib.items()):
                want = rt.get(e, (None, None))[1]
                if e <= 0 or not secs or not want:
                    continue
                m = secs / 60.0
                off = abs(m - want)
                if off <= tol(want) or m < want * SHORT_RATIO:
                    continue          # fits, or a short copy (reported as SHORT)
                fit = sorted((abs(m - v[1]), f) for f, v in rt.items() if f != e and v[1] and abs(m - v[1]) <= tol(v[1]))
                if fit and fit[0][0] + 3 < off:
                    f = fit[0][1]
                    wrong.append("E%02d (%s min) fits E%02d (TMDB %s) better than E%02d (TMDB %s)" % (e, ra.mins(secs), f, rt[f][1], e, want))
            flags = []
            if wrong:
                flags.append("WRONG? " + "; ".join(wrong))
            if missing:
                flags.append("MISSING " + ", ".join("E%02d" % e for e in missing))
            if short:
                flags.append("SHORT " + ", ".join("E%02d (%s min, TMDB %s)" % (e, ra.mins(lib[e]), rt[e][1]) for e in sorted(short)))
            if n > 0 and specials and 0 not in lib:
                flags.append("NO E00")
            have = ", ".join("E%02d" % e for e in sorted(lib)) or "none"
            log("%s S%02d: %s | in library: %s%s" % (name, n, " | ".join(flags) or "OK", have,
                                                    "" if tid else " | not found on TMDB"))
            for d in ledger_for(ra, name, n):
                log("      on record %s" % d)
            problems += 1 if (missing or short or wrong) else 0
    log("DONE: %d season(s) with missing, short or possibly swapped episodes. NO E00 only matters where that season's disc set has a special." % problems)


# ---------------- Main ----------------
if __name__ == "__main__":
    main()

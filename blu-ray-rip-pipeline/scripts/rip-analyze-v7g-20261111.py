#!/usr/bin/env python3
#
# Script:   rip-analyze.py
# Author:   SteelByte
# Date:     2026-10-30, v5 to v6 2026-11-02, v6a, v7, v7a and v7b 2026-11-03, v7c to v7e 2026-11-04, v7f 2026-11-08, v7g 2026-11-11
# Purpose:  Stage C on VM 204: turn a desktop disc scan into pop-up
#           suggestions. Input is the scan the desktop uploads (disc name and
#           every MakeMKV title with length, playlist and segment list).
#           Output is JSON with category, title, year, season, compilation
#           flag, and per title: rip or skip, episode number, episode name
#           and the reason.
#             Movies: the main feature (longest; similar-length decoys noted).
#             TV: episode-length titles; a play-all title is detected by its
#               segments (Blu-ray) or by length (DVD) and left out, and its
#               order sets the episode order; duplicates are left out.
#             Episode numbers: matched to TMDB runtimes when they fit,
#               otherwise continued after the highest episode already in
#               Jellyfin, waiting in VM 204's queue, or still on the desktop
#               waiting to be sent. Episodes already in
#               the library are suggested as skip.
#             Cartoon compilations: one hidden Season 01, numbered on from
#               the last disc, no names.
#             v5a: DVD titles (no playlist source) ignore MakeMKV's segment
#               text, which marked a real episode as a duplicate.
#             v5b: disc names with spelled-out numbers (Season Three, Disc
#               Two) and trailing tags (#AA7B) are read correctly; with
#               nothing yet in Jellyfin, the queue or the desktop for that
#               season, numbering starts from the disc number (disc 3 with
#               3 episodes starts at 7); among TMDB runtime fits about as
#               good as the best one, the one nearest that disc-based start
#               (or the next number after the library) wins.
#             v5c: episodes are matched to TMDB as a run of consecutive
#               episodes, and a long title that fits no episode of that run
#               (a bonus feature) is left out instead of forcing the whole
#               disc onto the wrong numbers; the run is picked by running
#               time and by where the disc should start. Every episode note
#               shows TMDB's minutes. The desktop's Re-check sends the
#               title, season, disc and category typed in the pop-up
#               ("override"), and the suggestions are rebuilt from those.
#             v6 disc record: every TV disc that reaches the library is
#               recorded (/var/lib/homelab-rip/discs.json: show, season,
#               disc number, disc name, each title's length and the episode
#               it became). A disc seen before (same name, same title
#               lengths) gets the same numbers again, with last time's
#               skipped titles left unticked. A new disc starts right after
#               the last episode of the previous disc on record (and ends
#               before the next one on record). Jobs still in VM 204's queue
#               and rips waiting on the desktop count as records too. A
#               Blu-ray's own disc number (BDMV/META/DL/bdmt_*.xml, sent by
#               the desktop) is used when the disc name has none.
#             v6a specials: a long title that is not one of the season's
#               episodes is compared with the show's TMDB specials (season
#               0) and offered as episode 0 with the special's name.
#             v7 (2026-11-03):
#               Show match: the disc name is tried as written, without
#               trailing junk words (OK, ok, Complete, Collection...) and
#               without a leading "The". Among TMDB's candidates the one
#               whose season fits the disc wins, then the series already in
#               Jellyfin, then real episode names, then the closest name
#               ("THE_GOOD_WITCH" and "GOOD_WITCH_S5_D1 OK" are Good Witch).
#               Specials: episode 0 of the disc's season (filed by rip-plan
#               as SxxE00 in that season's folder). Ticked when the special
#               aired within a year of the season; among specials of the
#               same length the one that aired before the season wins (a
#               season's set holds the special before it). TVmaze's specials
#               for the season are checked when TMDB has none that fit.
#               Names: TMDB first; an episode with no real name (or a
#               placeholder like "Episode 3") is looked up on TVmaze, then
#               the local IMDb index, then Wikipedia (ripnames.py). The
#               source is shown in the title's note. No name anywhere: the
#               file is just "Show - S01E03.mp4" in the season folder.
#               Structure: when TMDB's season does not fit the disc (fewer
#               episodes, or a double-length episode the disc splits in
#               two), a source with more episodes for that season is used
#               for numbering and names.
#             v7a: names are only taken from sources that number the season
#               the same way (same episode count) as the source the episode
#               numbers came from; Wikipedia's two-part rows count as two.
#             v7b: a disc name ending in "-D3" or "_D3" is disc 3
#               ("1923_AYellowstoneOriginStory-D3#5C82"), and words run
#               together ("AYellowstoneOriginStory") are also tried split
#               apart, with the words before them on their own ("1923").
#             v7c: a name written run together ("SONSOFANARCHY") that TMDB
#               cannot find is looked up by its letters alone in the series
#               already in Jellyfin, the IMDb index and TVmaze, and TMDB is
#               searched again with the proper name ("Sons of Anarchy").
#             v7d: titles are also matched to episodes by running time in
#               any order (a disc that stores the Pilot last). That order is
#               used when it fits clearly better than the disc order, with a
#               note. When two episodes are too close in length to tell
#               apart, the pop-up says which ones to check.
#             v7e: DVD copies: titles with the same length (within 1 s) and
#               the same size (within 0.2%) as another are the same episode
#               (a "Play All" or commentary version, or copy protection); only
#               one is kept: the one whose disc title number is its own, else
#               the lowest. DVD episodes are put in the disc's own title
#               order when the scan has it. A number after the disc number
#               in the disc name ("SONSOFANARCHY_S2_D1_134") is dropped.
#             v7f: a copy must match another title to the byte (real DVD
#               copies do; different episodes of the same length differ by
#               hundreds of KB). Titles within 0.2% but not identical are
#               kept and named in a CHECK note. Three or more episode-length
#               titles with nothing an hour or longer make a TV disc even if
#               a movie of a similar name exists. A title typed in the pop-up
#               is kept unless TMDB has that exact title.
#             v7g: a disc's record is merged from every source (the record
#               file, VM 204's queue, rips waiting on the desktop) instead
#               of the newest source replacing the rest: a job that rips one
#               title of a disc no longer hides the disc's other episodes
#               (OITNB S1 disc 3 was numbered from E06 because a one-title
#               disc 2 job hid E06 and E07). Episodes on record for another
#               disc of the season are never offered again by the running
#               time matches.
#             v5: titles much shorter than the show's TMDB episodes (a
#               teaser or preview) are left out of the episode numbering.
#               When an episode is already in Jellyfin, its running time is
#               compared with the disc title and TMDB: a library copy much
#               shorter than a disc title that fits TMDB is suggested for
#               Replace. The output lists the library's episodes (or the
#               movie) with their minutes so the desktop pop-up can check
#               the Replace ticks.
# Usage:    rip-analyze.py analyze <scan.json>      (prints suggestion JSON)
#           rip-analyze.py jellyfin-test <show> <season>
#

import difflib
import glob
import importlib.util
import itertools
import json
import os
import re
import sys
import urllib.parse
import urllib.request

# ---------------- Variables ----------------
TMDB_KEY_FILE = "/home/****/.config/homelab-rip/tmdb.key"
JF_KEY_FILE = "/home/****/.config/homelab-rip/jellyfin.key"
JF_URL = "http://10.10.150.100:****"
TMDB_API = "https://api.themoviedb.org/3"
QUEUE_GLOBS = ["/srv/scratch/verified/*/job.json", "/srv/scratch/failed/*/job.json",
               "/srv/scratch/drop/incoming/*.json"]
LEDGER = "/var/lib/homelab-rip/discs.json"
SAME_LENGTH_S = 3              # a title counts as the same title within 3 seconds
EPISODE_MIN, EPISODE_MAX = 15 * 60, 95 * 60
SHORT_MIN, SHORT_MAX = 3 * 60, 15 * 60
MOVIE_MIN = 60 * 60
RUNTIME_FIT_MIN = 2.5          # average minutes off per episode for a TMDB match
MATCH_TOL_MIN, MATCH_TOL_PCT = 3.0, 0.08   # one title vs one TMDB episode: within max(3 min, 8%)
SKIP_PENALTY = 4.0             # cost of calling a long title "not an episode" (minutes)
DIST_WEIGHT = 1.5              # cost per episode a run starts away from the expected start
ALLDUP_PENALTY = 3.0           # cost of a run made only of episodes already done properly
TEASER_RATIO = 0.6             # shorter than 60% of the shortest TMDB episode: not an episode
REPLACE_RATIO = 0.75           # library copy under 75% of the disc title: suggest Replace
CATEGORIES = ("movies", "kids", "tv", "cartoons")
NAMES_LIB = "/usr/local/lib/homelab-rip/ripnames.py"
SPECIAL_NEAR_DAYS = 365        # a special that aired within a year of the season is ticked
JUNK_WORDS = {"ok", "complete", "collection", "set", "box", "boxset", "edition", "remastered",
              "disc", "disk", "dvd", "bluray", "hd", "uhd", "tv", "series", "the complete"}
_rn = None


# ---------------- Functions ----------------
def names_lib():
    """ripnames.py (TVmaze, IMDb, Wikipedia), or None if it is not installed."""
    global _rn
    if _rn is None:
        try:
            spec = importlib.util.spec_from_file_location("ripnames", NAMES_LIB)
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            _rn = mod
        except Exception as exc:
            print("episode-name sources not loaded (%s): TMDB only" % exc, file=sys.stderr)
            _rn = False
    return _rn or None


def good_name(name):
    rn = names_lib()
    if rn:
        return rn.good_name(name)
    return bool(name) and not re.match(r"^\s*(episode|ep|chapter|part)\.?\s*#?\s*\d+(\.\d+)?\s*$", str(name), re.I)


def trim_junk(title):
    words = str(title).split()
    while len(words) > 1 and norm(words[-1]) in JUNK_WORDS:
        words.pop()
    return " ".join(words)


def title_variants(title):
    """The disc's title as written, without trailing junk words, without a leading 'The'."""
    words = str(title).split()
    out = [" ".join(words)]
    trimmed = list(words)
    while len(trimmed) > 1 and norm(trimmed[-1]) in JUNK_WORDS:
        trimmed.pop()
    out.append(" ".join(trimmed))
    for w in (words, trimmed):
        if len(w) > 1 and w[0].lower() == "the":
            out.append(" ".join(w[1:]))
    # v7b: words run together ("AYellowstoneOriginStory"): split them, and also
    # try the words before them on their own ("1923") and the split words alone
    camel = re.compile(r"[A-Za-z]*[a-z][A-Z][A-Za-z]*")
    split = lambda w: re.sub(r"(?<=[a-z])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])", " ", w)
    for w in (words, trimmed):
        idx = [i for i, x in enumerate(w) if camel.fullmatch(x) and len(split(x).split()) >= 3]
        if idx:
            out.append(" ".join(split(x) if i in idx else x for i, x in enumerate(w)))
            if idx[0] > 0:
                out.append(" ".join(w[:idx[0]]))
            out.append(" ".join(split(w[i]) for i in idx))
    seen, uniq = set(), []
    for v in out:
        if v and norm(v) not in seen:
            seen.add(norm(v))
            uniq.append(v)
    return uniq


def jf_series():
    """Names of the series already in Jellyfin (empty if Jellyfin can't be read)."""
    uid = jf_user_id()
    if not uid:
        return []
    found = jellyfin("/Items", {"IncludeItemTypes": "Series", "Recursive": "true", "userId": uid}) or {}
    return [i.get("Name") for i in found.get("Items", []) if i.get("Name")]


def tmdb_show(title, season, lengths, exact_first=False):
    """Pick the TV show for a disc. Returns (TMDB result or None, score, note)."""
    variants = title_variants(title)
    cands = {}

    def search(names):
        for v in names:
            for r in ((tmdb("/search/tv", {"query": v}) or {}).get("results") or [])[:10]:
                sim = max(similar(r.get("name"), x) for x in variants)
                if sim >= 0.75 and (r["id"] not in cands or sim > cands[r["id"]][1]):
                    cands[r["id"]] = (r, sim)
    search(variants)
    proper = None
    if not cands:
        # v7c: written run together? find the proper name by its letters alone
        keys = {norm(v) for v in variants}
        names = [n for n in jf_series() if norm(n) in keys and norm(n) != n.lower()]
        rn = names_lib()
        if rn and hasattr(rn, "show_names"):
            for v in variants[:2]:
                names += [n for n in rn.show_names(v) if norm(n) in keys]
        for n in names:
            if norm(n) != n.lower() or " " in n:
                search([n])
                if cands:
                    proper = n
                    break
    if not cands:
        return None, 0.0, ""
    jf = {norm(n) for n in jf_series()}
    scored = []
    for r, sim in sorted(cands.values(), key=lambda x: -x[1])[:5]:
        fit_ok, fit, named = True, 0.0, True
        if season is not None and len(cands) > 1:
            eps = ((tmdb("/tv/%d/season/%d" % (int(r["id"]), int(season)), {}) or {}).get("episodes") or [])
            runs = [e.get("runtime") for e in eps if e.get("runtime")]
            named = any(good_name(e.get("name")) for e in eps)
            if not eps:
                fit_ok = False
            elif lengths and runs:
                hits = sum(1 for m in lengths if any(abs(m - x) <= max(MATCH_TOL_MIN, x * MATCH_TOL_PCT) for x in runs))
                fit = hits / float(len(lengths))
                fit_ok = fit >= 0.5
        exact = exact_first and norm(r.get("name")) == norm(title)
        key = (exact, fit_ok, norm(r.get("name")) in jf, named, round(fit, 2), sim)
        scored.append((key, r, sim))
    scored.sort(key=lambda x: x[0], reverse=True)
    key, best, sim = scored[0]
    note = ""
    if proper:
        note = "Show: '%s' read as TMDB '%s' (the name written run together)" % (title, best.get("name"))
    elif len(scored) > 1 and norm(best.get("name")) != norm(title):
        why = "already in Jellyfin" if key[2] else ("its season %s fits this disc" % season if key[1] else "closest name")
        note = "Show: '%s' read as TMDB '%s' (%s)" % (title, best.get("name"), why)
    return best, sim, note


def special_rank(day, first, last):
    """Tie-break between specials of the same length: a season's disc set holds
    the special that aired before the season (or during it) before one that
    aired after it. Returns (rank, plain days from the season)."""
    from datetime import date
    try:
        a = date.fromisoformat(str(day)[:10])
        f, l = date.fromisoformat(first[:10]), date.fromisoformat(last[:10])
    except (ValueError, TypeError):
        return 99999, 99999
    if a < f:
        return (f - a).days, (f - a).days
    if a > l:
        return (a - l).days + 180, (a - l).days
    return 0, 0


def days_apart(day, first, last):
    from datetime import date
    try:
        a = date.fromisoformat(str(day)[:10])
        return min(abs((a - date.fromisoformat(first[:10])).days), abs((a - date.fromisoformat(last[:10])).days))
    except (ValueError, TypeError):
        return 99999
def read_key(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return ""


def http_json(url, headers, timeout=15):
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.load(resp)


def tmdb(path, params):
    key = read_key(TMDB_KEY_FILE)
    if not key:
        return None
    params = dict(params)
    headers = {"Accept": "application/json"}
    if len(key) > 40:
        headers["Authorization"] = "Bearer " + key
    else:
        params["api_key"] = key
    try:
        return http_json(TMDB_API + path + "?" + urllib.parse.urlencode(params), headers)
    except Exception as exc:
        print("TMDB %s failed: %s" % (path, exc), file=sys.stderr)
        return None


def jellyfin(path, params=None):
    key = read_key(JF_KEY_FILE)
    if not key:
        return None
    headers = {"Accept": "application/json",
               "Authorization": 'MediaBrowser Client="RipEncode", Device="RipEncode-01", '
                                'DeviceId="ripencode-01", Version="1.0", Token="%s"' % key}
    url = JF_URL + path + ("?" + urllib.parse.urlencode(params) if params else "")
    try:
        return http_json(url, headers)
    except Exception as exc:
        print("Jellyfin %s failed: %s" % (path, exc), file=sys.stderr)
        return None


def jf_user_id():
    users = jellyfin("/Users") or []
    for u in users:
        if (u.get("Policy") or {}).get("IsAdministrator"):
            return u.get("Id")
    return users[0].get("Id") if users else None


def norm(text):
    return re.sub(r"[^a-z0-9]", "", str(text).lower())


def jf_episodes(show, season):
    """{episode number: running time in seconds or None} of <show> season <season>
    already in Jellyfin, or None if Jellyfin could not be read."""
    uid = jf_user_id()
    if not uid:
        return None
    found = jellyfin("/Items", {"searchTerm": show, "IncludeItemTypes": "Series",
                                "Recursive": "true", "userId": uid})
    if found is None:
        return None
    series = [i for i in found.get("Items", []) if norm(i.get("Name")) == norm(show)]
    if not series:
        return {}
    eps = jellyfin("/Shows/%s/Episodes" % series[0]["Id"], {"season": season, "userId": uid})
    if eps is None:
        return None
    return {int(e["IndexNumber"]): (int(e["RunTimeTicks"]) // 10000000 if e.get("RunTimeTicks") else None)
            for e in eps.get("Items", []) if e.get("IndexNumber") is not None}


def jf_movie(title):
    """(True, running time in seconds or None) if Jellyfin has a movie with this title, else (False, None)."""
    uid = jf_user_id()
    if not uid:
        return False, None
    found = jellyfin("/Items", {"searchTerm": title, "IncludeItemTypes": "Movie",
                                "Recursive": "true", "userId": uid}) or {}
    for i in found.get("Items", []):
        if norm(i.get("Name")) == norm(title):
            return True, (int(i["RunTimeTicks"]) // 10000000 if i.get("RunTimeTicks") else None)
    return False, None


def mins(seconds):
    return "?" if not seconds else "%d" % round(seconds / 60.0)


def replace_fits(lib_s, disc_s, tmdb_min):
    """Suggest Replace: the library copy is much shorter than the disc title, and
    the disc title fits TMDB's running time when TMDB has one."""
    if not lib_s or not disc_s or lib_s >= disc_s * REPLACE_RATIO:
        return False
    return not tmdb_min or abs(disc_s / 60.0 - tmdb_min) <= max(5, tmdb_min * 0.15)


def queued_episodes(category, show, season):
    """Episode numbers of this show and season waiting on VM 204 (not yet in Jellyfin)."""
    nums = set()
    for path in QUEUE_GLOBS:
        for f in glob.glob(path):
            try:
                meta = json.load(open(f, encoding="utf-8-sig")).get("meta") or {}
            except Exception:
                continue
            if (meta.get("category") == category and norm(meta.get("title")) == norm(show)
                    and int(meta.get("season") or 1) == int(season)):
                nums.update(int(i["episode"]) for i in meta.get("items", []) if i.get("episode"))
    return nums


def queued_movie_jobs(title):
    """'waiting'/'failed' VM 204 jobs for a movie with this title."""
    found = []
    for path in QUEUE_GLOBS:
        for f in glob.glob(path):
            try:
                meta = json.load(open(f, encoding="utf-8-sig")).get("meta") or {}
            except Exception:
                continue
            if meta.get("category") in ("movies", "kids") and norm(meta.get("title")) == norm(title):
                where = "failed" if "/failed/" in f else ("uploading" if "/incoming/" in f else "waiting to encode")
                found.append("VM 204 has a job for '%s' (%s)" % (meta.get("title"), where))
    return found


def ledger_discs(category, show, season, pending=()):
    """Disc records for this show and season: the record file, plus jobs in
    VM 204's queue or failed folder, plus rips waiting on the desktop.
    Returns {disc number: record}; a newer source replaces an older one."""
    recs = []
    try:
        recs += json.load(open(LEDGER, encoding="utf-8")).get("discs", [])
    except (OSError, ValueError):
        pass
    for path in QUEUE_GLOBS:
        for f in glob.glob(path):
            try:
                meta = json.load(open(f, encoding="utf-8-sig")).get("meta") or {}
            except Exception:
                continue
            if meta.get("disc"):
                recs.append(dict(meta, titles=meta.get("titles") or [
                    {"id": None, "duration": None, "episode": i.get("episode")} for i in meta.get("items", [])]))
    for p in pending:
        if p.get("disc"):
            recs.append(dict(p, titles=p.get("titles") or [{"id": None, "duration": None, "episode": e} for e in p.get("episodes", [])]))
    out = {}
    for r in recs:
        if (r.get("category") in (category, "tv", "cartoons") and norm(r.get("title")) == norm(show)
                and int(r.get("season") or 1) == int(season) and r.get("disc")):
            d = int(r["disc"])
            if d not in out:
                out[d] = dict(r, titles=list(r.get("titles") or []))
            else:
                # v7g: merge, never replace: a one-title job keeps the disc's other episodes
                have = {int(t["episode"]) for t in out[d]["titles"] if t.get("episode")}
                out[d]["titles"] += [t for t in r.get("titles") or [] if t.get("episode") and int(t["episode"]) not in have]
    return out


def ledger_same_disc(scan, titles):
    """A record of this exact disc: same disc name and the same title lengths."""
    try:
        recs = json.load(open(LEDGER, encoding="utf-8")).get("discs", [])
    except (OSError, ValueError):
        return None
    name = str(scan.get("disc_name") or "")
    have = {t["id"]: t["duration"] for t in titles}
    for r in reversed(recs):
        rt = [t for t in r.get("titles") or [] if t.get("id") is not None and t.get("duration")]
        if (name and r.get("disc_name") == name and rt
                and all(t["id"] in have and abs(have[t["id"]] - int(t["duration"])) <= SAME_LENGTH_S for t in rt)):
            return r
    return None


def record_eps(rec):
    return sorted(int(t["episode"]) for t in rec.get("titles") or [] if t.get("episode"))


WORD_NUMBERS = {"one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
                "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20}
NUM = r"(\d{1,2}|" + "|".join(sorted(WORD_NUMBERS, key=len, reverse=True)) + r")"


def to_int(text):
    text = text.lower()
    return WORD_NUMBERS[text] if text in WORD_NUMBERS else int(text)


def parse_disc_name(name):
    """'MAYOR_OF_KINGSTOWN_SEASON1', 'Mayor of Kingstown - Season 1 - Disc 1',
    'Yellowstone_ Season Three Disc 3#AA7B'."""
    text = re.sub(r"[_.]+", " ", str(name)).strip()
    text = re.sub(r"\s*#\s*[A-Za-z0-9]+\s*$", "", text)          # trailing tag like #AA7B
    # v7e: a number after the disc number ("S2 D1 134", "Disc 2 567") is not part of the title
    text = re.sub(r"(\bS\d{1,2}\s*D\d{1,2}|\bD\d{1,2}|\b(?:disc|disk)\s*\w+)\s+\d{2,4}\s*$", r"\1", text, flags=re.I)
    season = disc = None
    m = re.search(r"\b(?:season|series)\s*0*" + NUM + r"\b", text, re.I) or re.search(r"\bS0*(\d{1,2})(?:\s*D\d+)?\b", text, re.I)
    if m:
        season = to_int(m.group(1))
    m = (re.search(r"\b(?:disc|disk|dvd|bd)\s*0*" + NUM + r"\b", text, re.I) or re.search(r"\bS\d{1,2}\s*D0*(\d{1,2})\b", text, re.I)
         or re.search(r"(?:^|[\s\-])D0*(\d{1,2})\s*$", text, re.I))      # v7b: "...-D3" at the end
    if m:
        disc = to_int(m.group(1))
    title = re.sub(r"\b(season|series|disc|disk)\s*" + NUM + r"\b", " ", text, flags=re.I)
    title = re.sub(r"\bS\d{1,2}\s*D\d{1,2}\b|\bS\d{1,2}\b|\bD\d{1,2}\b", " ", title, flags=re.I)
    title = re.sub(r"\b(blu ?ray|bluray|bd|dvd|uhd|4k|widescreen|fullscreen|special edition)\b", " ", title, flags=re.I)
    title = re.sub(r"[\s\-:]+$", "", re.sub(r"^\s*[\-:]+", "", re.sub(r"\s*-\s*-\s*", " - ", title)))
    title = re.sub(r"\s+", " ", title).strip(" -")
    if title.isupper() or title.islower():
        small = {"of", "and", "the", "a", "an", "in", "on", "to", "for"}
        words = title.lower().split()
        title = " ".join(w if (i and w in small) else w.capitalize() for i, w in enumerate(words))
    return title, season, disc


def similar(a, b):
    return difflib.SequenceMatcher(None, norm(a), norm(b)).ratio()


def tmdb_best(kind, title):
    data = tmdb("/search/%s" % kind, {"query": title}) or {}
    best, score = None, 0.0
    for r in (data.get("results") or [])[:10]:
        name = r.get("name") if kind == "tv" else r.get("title")
        s = similar(name, title)
        if s > score:
            best, score = r, s
    return (best, score) if best and score >= 0.75 else (None, score)


def tmdb_runtimes(tmdb_id, season):
    data = tmdb("/tv/%d/season/%d" % (int(tmdb_id), int(season)), {}) or {}
    return {int(e["episode_number"]): (e.get("name") or "", e.get("runtime"))
            for e in data.get("episodes", [])}


def find_play_all(cands, titles):
    """Return (play_all_id, ordered ids it covers) or (None, None)."""
    by_seg = {}
    for t in cands:
        segs = t.get("segments") or []
        if len(segs) == 1:
            by_seg.setdefault(segs[0], t["id"])
    for t in sorted(titles, key=lambda x: -x["duration"]):
        segs = t.get("segments") or []
        if len(segs) >= 2 and all(s in by_seg for s in segs):
            return t["id"], [by_seg[s] for s in segs]
    ordered = sorted(cands, key=lambda x: x["id"])
    for t in sorted(titles, key=lambda x: -x["duration"]):
        target = t["duration"]
        for i in range(len(ordered)):
            total = 0
            for j in range(i, len(ordered)):
                if ordered[j]["id"] == t["id"]:
                    break
                total += ordered[j]["duration"]
                if j > i and abs(total - target) <= max(5, target * 0.01):
                    covered = [x["id"] for x in ordered[i:j + 1]]
                    # v7: two titles adding up to a third, with more episodes left over,
                    # is a double-length special next to two episodes, not a play-all
                    if len(covered) == 2 and len([x for x in ordered if x["id"] != t["id"]]) > 2:
                        break
                    return t["id"], covered
                if total > target * 1.02:
                    break
    return None, None


def match_run(order, dur, rt, expected, trusted=frozenset(), taken=frozenset()):
    """Match the disc's titles (in play order) to a run of consecutive TMDB
    episodes. Every episode of the run gets one title, in order; a long title
    may be left out (a bonus feature). Cost: minutes off per match, plus
    SKIP_PENALTY per left-out title, plus DIST_WEIGHT per episode the run
    starts away from the nearest expected start, plus ALLDUP_PENALTY when
    every episode of the run is already done properly (trusted). Returns ({title id: episode},
    (first, last, average minutes off)) or ({}, None) when nothing fits."""
    tol = lambda m: max(MATCH_TOL_MIN, m * MATCH_TOL_PCT)
    best = None
    n = len(order)
    for first in sorted(rt):
        for length in range(1, n + 1):
            run = list(range(first, first + length))
            if not all(e in rt and rt[e][1] for e in run):
                break
            if set(run) & set(taken):
                continue        # v7g: an episode on record for another disc
            # dp[i][k]: best cost using the first i titles to fill the first k episodes
            INF = float("inf")
            dp = [[INF] * (length + 1) for _ in range(n + 1)]
            back = [[None] * (length + 1) for _ in range(n + 1)]
            dp[0][0] = 0.0
            for i in range(1, n + 1):
                minutes = dur[order[i - 1]] / 60.0
                for k in range(0, length + 1):
                    if dp[i - 1][k] + SKIP_PENALTY < dp[i][k]:
                        dp[i][k], back[i][k] = dp[i - 1][k] + SKIP_PENALTY, "skip"
                    if k:
                        want = rt[run[k - 1]][1]
                        off = abs(minutes - want)
                        if off <= tol(want) and dp[i - 1][k - 1] + off < dp[i][k]:
                            dp[i][k], back[i][k] = dp[i - 1][k - 1] + off, "match"
            if dp[n][length] == INF:
                continue
            cost = dp[n][length] + DIST_WEIGHT * min(abs(first - e) for e in expected)
            if set(run) <= set(trusted):
                cost += ALLDUP_PENALTY      # a run that adds nothing new is the least likely reading
            if best is None or cost < best[0] - 1e-9:
                assign, i, k, offs = {}, n, length, []
                while i > 0:
                    if back[i][k] == "match":
                        assign[order[i - 1]] = run[k - 1]
                        offs.append(abs(dur[order[i - 1]] / 60.0 - rt[run[k - 1]][1]))
                        k -= 1
                    i -= 1
                best = (cost, assign, (first, first + length - 1, sum(offs) / len(offs)))
    return (best[1], best[2]) if best else ({}, None)


def match_perm(order, dur, rt, expected, taken=frozenset()):
    """v7d: every title in order matched to a run of consecutive episodes in
    any order, by running time. Returns (assign, cost, close) where close
    lists episode pairs whose titles could swap for under 1 minute more, or
    (None, None, []) when nothing fits. Up to 7 titles."""
    n = len(order)
    if n < 2 or n > 7:
        return None, None, []
    tol = lambda m: max(MATCH_TOL_MIN, m * MATCH_TOL_PCT)
    best = None
    for first in sorted(rt):
        run = list(range(first, first + n))
        if not all(e in rt and rt[e][1] for e in run):
            continue
        if set(run) & set(taken):
            continue            # v7g: an episode on record for another disc
        dist = DIST_WEIGHT * min(abs(first - e) for e in expected)
        found = []
        for perm in itertools.permutations(run):
            offs = [abs(dur[t] / 60.0 - rt[e][1]) for t, e in zip(order, perm)]
            if all(o <= tol(rt[e][1]) for o, e in zip(offs, perm)):
                found.append((sum(offs) + dist, perm))
        if not found:
            continue
        found.sort()
        if best is None or found[0][0] < best[1] - 1e-9:
            close = []
            for c, perm in found[1:]:
                if c - found[0][0] >= 1.0:
                    break
                close += [(a, b) for a, b in zip(found[0][1], perm) if a != b]
            best = (dict(zip(order, found[0][1])), found[0][0], sorted({tuple(sorted(x)) for x in close}))
    return best if best else (None, None, [])


def order_cost(assign, dur, rt, expected, skipped):
    """Cost of an assignment by the same rules as match_run."""
    if not assign:
        return float("inf")
    offs = sum(abs(dur[t] / 60.0 - rt[e][1]) for t, e in assign.items())
    return offs + SKIP_PENALTY * skipped + DIST_WEIGHT * min(abs(min(assign.values()) - e) for e in expected)


def analyze(scan_path):
    scan = json.load(open(scan_path, encoding="utf-8-sig"))
    titles = []
    for t in scan.get("titles", []):
        segs = [s.strip() for s in str(t.get("segments") or "").split(",") if s.strip()]
        if not t.get("source"):
            # DVD titles have no playlist file, and MakeMKV's segment text for
            # them (cell ranges) can repeat across different episodes, so it
            # is not used: duplicates and play-all are found by length instead.
            segs = []
        titles.append({"id": int(t["id"]), "duration": int(t.get("duration") or 0),
                       "source": t.get("source") or "", "segments": segs,
                       "chapters": int(t.get("chapters") or 0), "size": int(t.get("size") or 0),
                       "orig": int(t["orig"]) if str(t.get("orig") or "").strip().isdigit() else None})
    disc_title, season, disc = parse_disc_name(scan.get("disc_name") or scan.get("volume") or "")
    ov = dict(scan.get("override") or {})
    bd = scan.get("bd_meta") or {}
    if not disc and bd.get("set_number"):
        disc = int(bd["set_number"])
    if not disc_title and bd.get("name"):
        disc_title = parse_disc_name(bd["name"])[0]
    same = None if ov else ledger_same_disc(scan, titles)
    if same:
        # this exact disc was ripped before: start from its record
        ov = {"category": same.get("category"), "title": same.get("title"),
              "season": same.get("season"), "disc": same.get("disc")}
    if ov.get("title"):
        disc_title = str(ov["title"]).strip()
    if ov.get("season"):
        season = int(ov["season"])
    if ov.get("disc"):
        disc = int(ov["disc"])
    notes = []
    if same:
        notes.append("This disc was ripped before (%s disc %s): numbered as last time"
                     % (same.get("title"), same.get("disc")))
    elif ov:
        notes.append("Re-checked with the title, season, disc and category from the pop-up")
    already = []
    out = {"category": "", "title": disc_title, "year": "", "tmdb_id": None,
           "season": season or 1, "disc": disc, "compilation": False, "titles": [], "notes": notes,
           "already": already, "library_episodes": {}, "library_movie": None}
    if not titles:
        notes.append("MakeMKV found no titles")
        return out

    # duplicates: same segment list as an earlier, longer or equal title
    seen, dup = {}, set()
    for t in sorted(titles, key=lambda x: (-x["duration"], x["id"])):
        key = ",".join(t["segments"]) if t["segments"] else None
        if key and key in seen:
            dup.add(t["id"])
        elif key:
            seen[key] = t["id"]
    # v7e: DVD copies of the same episode: same length and same size
    copy_of = {}
    shared = {}
    for t in titles:
        if t["orig"] is not None:
            shared[t["orig"]] = shared.get(t["orig"], 0) + 1
    rank = lambda t: ((shared.get(t["orig"], 1) > 1) if t["orig"] is not None else False,
                      t["orig"] if t["orig"] is not None else 9999, t["id"])
    kept = []
    near = []
    for t in sorted([x for x in titles if not x["source"] and x["id"] not in dup], key=rank):
        twin = next((k for k in kept if abs(k["duration"] - t["duration"]) <= 1 and t["size"] > 0
                     and k["size"] == t["size"]), None)
        if twin:
            dup.add(t["id"])
            copy_of[t["id"]] = twin["id"]
        else:
            close = next((k for k in kept if abs(k["duration"] - t["duration"]) <= 1 and t["size"] > 0 and k["size"] > 0
                          and abs(k["size"] - t["size"]) <= 0.002 * k["size"]), None)
            if close:
                near.append((close["id"], t["id"]))
            kept.append(t)

    episodes = [t for t in titles if EPISODE_MIN <= t["duration"] <= EPISODE_MAX and t["id"] not in dup]
    shorts = [t for t in titles if SHORT_MIN <= t["duration"] < SHORT_MAX and t["id"] not in dup]
    longest = max(titles, key=lambda x: x["duration"])

    # category guess
    lengths = [t["duration"] / 60.0 for t in episodes]
    tv_hit, tv_score, show_note = tmdb_show(disc_title, season, lengths, exact_first=bool(ov.get("title")))
    mv_hit = None
    for v in title_variants(disc_title):
        mv_hit, mv_score = tmdb_best("movie", v)
        if mv_hit:
            break
    if not tv_hit and not mv_hit:
        # nothing on TMDB: a series already in Jellyfin under a trimmed name ("Good Witch Ok")
        jf = {norm(n): n for n in jf_series()}
        hit = next((jf[norm(v)] for v in title_variants(disc_title)[1:] if norm(v) in jf), None)
        if hit:
            notes.append("Show: '%s' read as '%s' (already in Jellyfin)" % (disc_title, hit))
            disc_title = out["title"] = hit
    pa_ep_id, pa_ep = find_play_all(episodes, titles) if len(episodes) >= 2 else (None, None)
    pa_sh_id, pa_sh = find_play_all(shorts, titles) if len(shorts) >= 2 else (None, None)
    if (season is not None or pa_ep or (len(episodes) >= 2 and longest["duration"] < 100 * 60 and not mv_hit)
            or (disc and len(episodes) >= 2 and longest["duration"] < 100 * 60)    # v7b: "-D3" discs of episodes are TV
            or (len(episodes) >= 3 and longest["duration"] < MOVIE_MIN)):         # v7f: several half-hour/hour titles, no feature
        kind = "tv"
    elif pa_sh or (len(shorts) >= 4 and longest["duration"] < MOVIE_MIN):
        kind = "compilation"
    elif mv_hit or longest["duration"] >= MOVIE_MIN:
        kind = "movie"
    else:
        kind = "tv" if tv_hit else "movie"
    if ov.get("category") in ("tv", "cartoons"):
        kind = "compilation" if (ov.get("category") == "cartoons" and ov.get("compilation")) else "tv"
    elif ov.get("category") in ("movies", "kids"):
        kind = "movie"

    sel = {t["id"]: {"select": False, "replace": False, "episode": None, "name": "", "reason": ""} for t in titles}
    for t in titles:
        if t["id"] in dup:
            sel[t["id"]]["reason"] = ("copy of title %d (same length and size: a Play All, commentary or protection copy)" % copy_of[t["id"]]
                                      if t["id"] in copy_of else "duplicate of another title")
    if near:
        notes.append("CHECK: title(s) %s are almost the same length and size but not identical, so they were kept as separate episodes"
                     % ", ".join("%d and %d" % p for p in near))
    if copy_of:
        notes.append("Left out %d copies of the same episodes (same length and size): title(s) %s"
                     % (len(copy_of), ", ".join(str(i) for i in sorted(copy_of))))

    if kind == "movie":
        hit = mv_hit
        genres = set((hit or {}).get("genre_ids") or [])
        out["category"] = ov["category"] if ov.get("category") in ("movies", "kids") else ("kids" if genres & {16, 10751} else "movies")
        if hit and ov.get("title") and norm(hit.get("title")) != norm(ov["title"]):
            hit = None      # v7f: keep the title typed in the pop-up
            notes.append("Kept the title typed in the pop-up (TMDB has no movie by that exact name)")
        if hit:
            out["title"], out["tmdb_id"] = hit.get("title") or disc_title, hit.get("id")
            out["year"] = (hit.get("release_date") or "")[:4]
        main = longest
        rivals = [t for t in titles if t["id"] != main["id"] and t["id"] not in dup
                  and abs(t["duration"] - main["duration"]) <= max(60, main["duration"] * 0.01)]
        if rivals:
            main = max([main] + rivals, key=lambda x: (x["chapters"], x["duration"]))
            notes.append("%d titles have almost the same length (possible decoys); picked title %d with the most chapters"
                         % (len(rivals) + 1, main["id"]))
        sel[main["id"]].update(select=True, reason="main feature")
        for t in titles:
            if not sel[t["id"]]["reason"]:
                sel[t["id"]]["reason"] = "extra or short"
        has, lib_s = jf_movie(out["title"])
        if has:
            out["library_movie"] = {"minutes": mins(lib_s)}
            if replace_fits(lib_s, main["duration"], None):
                notes.append("'%s' is in Jellyfin but only %s min; this disc's main feature is %s min: Replace is ticked"
                             % (out["title"], mins(lib_s), mins(main["duration"])))
                already.append("Jellyfin has '%s' at %s min; this disc's main feature is %s min (Replace suggested)"
                               % (out["title"], mins(lib_s), mins(main["duration"])))
                sel[main["id"]].update(replace=True, reason="main feature, replaces the shorter library copy")
            else:
                notes.append("'%s' is already in Jellyfin (%s min); tick Rip and Replace only to swap the library copy"
                             % (out["title"], mins(lib_s)))
                already.append("Jellyfin already has '%s' (%s min)" % (out["title"], mins(lib_s)))
                sel[main["id"]].update(select=False, reason="main feature, already in the library (%s min)" % mins(lib_s))
        for q in queued_movie_jobs(out["title"]):
            already.append(q)

    else:
        compilation = kind == "compilation"
        hit = tv_hit
        genres = set((hit or {}).get("genre_ids") or [])
        out["category"] = ov["category"] if ov.get("category") in ("tv", "cartoons") else ("cartoons" if (compilation or genres & {16, 10762}) else "tv")
        out["compilation"] = compilation
        if hit and not compilation:
            out["title"], out["tmdb_id"] = hit.get("name") or disc_title, hit.get("id")
            out["year"] = (hit.get("first_air_date") or "")[:4]
            if show_note:
                notes.append(show_note)
        elif not compilation and not ov.get("title") and trim_junk(disc_title) != disc_title:
            # no TMDB show: drop trailing junk words from the folder name ("Good Witch Ok")
            out["title"] = trim_junk(disc_title)
        rn = names_lib() if not compilation else None
        if compilation:
            out["season"] = 1
        cands, pa_id, pa_ids = (shorts, pa_sh_id, pa_sh) if compilation else (episodes, pa_ep_id, pa_ep)
        if pa_id is not None:
            sel[pa_id]["reason"] = "play-all (contains the episodes)"
            order = pa_ids
            notes.append("Episode order taken from play-all title %d" % pa_id)
        else:
            order = [t["id"] for t in sorted(cands, key=lambda x: (x["source"], x["orig"] if (x["orig"] is not None and not x["source"]) else -1, x["id"]))]
        dur = {t["id"]: t["duration"] for t in titles}
        lib = jf_episodes(out["title"], out["season"])
        if lib is None:
            notes.append("Could not read Jellyfin; episode numbers may need checking")
            lib = {}
        out["library_episodes"] = {str(n): mins(v) for n, v in sorted(lib.items())}
        have = {n for n in lib if n > 0} | queued_episodes(out["category"], out["title"], out["season"])
        for p in scan.get("pending") or []:
            if (p.get("category") == out["category"] and norm(p.get("title")) == norm(out["title"])
                    and int(p.get("season") or 1) == int(out["season"])):
                have.update(int(e) for e in p.get("episodes", []) if int(e) > 0)
        names, rt, name_src = {}, {}, {}
        perm_used, close = None, []
        if not compilation and out["tmdb_id"]:
            rt = tmdb_runtimes(out["tmdb_id"], out["season"])
            known = [v[1] for v in rt.values() if v[1]]
            if pa_id is not None and len(pa_ids) == 2 and known and not next(t for t in titles if t["id"] == pa_id)["segments"]:
                # v7: a long first episode (92 min) next to two 46-min ones adds up like a
                # play-all; when TMDB has a double-length episode that fits it, it is one
                med = sorted(known)[len(known) // 2]
                big = dur[pa_id] / 60.0
                if any(r >= 1.6 * med and abs(big - r) <= max(MATCH_TOL_MIN, r * MATCH_TOL_PCT) for r in known):
                    notes.remove("Episode order taken from play-all title %d" % pa_id)
                    notes.append("Title %d is a double-length episode, not a play-all" % pa_id)
                    sel[pa_id]["reason"] = ""
                    pa_id, pa_ids = None, None
                    order = [t["id"] for t in sorted(cands, key=lambda x: (x["source"], x["orig"] if (x["orig"] is not None and not x["source"]) else -1, x["id"]))]
            if known:
                floor = min(known) * 60 * TEASER_RATIO
                short = [i for i in order if dur[i] < floor]
                for i in short:
                    sel[i]["reason"] = ("too short for an episode (%s min; this season's episodes are %d min or more): teaser or extra"
                                        % (mins(dur[i]), min(known)))
                if short:
                    notes.append("Left out of the numbering as too short for an episode: title(s) %s"
                                 % ", ".join(str(i) for i in short))
                order = [i for i in order if i not in short]
        # episodes already done properly: library copies that are not much shorter
        # than TMDB's running time (a short one is a mistake to be replaced), plus
        # the queue and the desktop
        trusted = {n for n, v in lib.items()
                   if n > 0 and not (v and rt.get(n, (None, None))[1] and v < rt[n][1] * 60 * REPLACE_RATIO)}
        trusted |= have - set(lib)
        by_disc = (int(out["disc"]) - 1) * len(order) + 1 if (out.get("disc") and order and not compilation) else None
        if trusted:
            start = max(trusted) + 1
        elif by_disc:
            start = by_disc
            notes.append("Nothing from this season in Jellyfin yet: numbering starts from disc %d" % int(out["disc"]))
        else:
            start = 1
        expected = {start} | ({by_disc} if by_disc else set())
        recs = ledger_discs(out["category"], out["title"], out["season"], scan.get("pending") or []) if not compilation else {}
        d = int(out["disc"]) if out.get("disc") else None
        taken = {e for n, r in recs.items() if n != d for e in record_eps(r)} if d else set()
        if d and recs:
            before = [n for n in recs if n < d and record_eps(recs[n])]
            after = [n for n in recs if n > d and record_eps(recs[n])]
            if before:
                start = max(record_eps(recs[max(before)])) + 1
                expected = {start}
                notes.append("Disc %d starts after disc %d's last episode (E%02d) on record" % (d, max(before), start - 1))
            elif after and order:
                start = max(1, min(record_eps(recs[min(after)])) - len(order))
                expected = {start}
                notes.append("Disc %d ends before disc %d's first episode on record" % (d, min(after)))
        if same and record_eps(same):
            # same disc as before: last time's numbers, last time's skips
            ep_of = {int(t["id"]): int(t["episode"]) for t in same["titles"] if t.get("episode") and t.get("id") is not None}
            for i in order:
                if i not in ep_of:
                    sel[i]["reason"] = "skipped last time this disc was ripped"
            order = sorted((i for i in ep_of if i in dur), key=lambda i: ep_of[i])
            names = {n: v[0] for n, v in rt.items()}
        elif rt and order:
            assign, info = match_run(order, dur, rt, expected, trusted, taken)
            perm, pcost, close = match_perm(order, dur, rt, expected, taken)
            in_cost = order_cost(assign, dur, rt, expected, len([i for i in order if i not in assign]))
            # v7d: use the any-order match only when it fits clearly better than the disc order
            if perm and pcost < in_cost - 2.0 and any(perm[t] != assign.get(t) for t in perm):
                perm_used = perm
            known = sorted(v[1] for v in rt.values() if v[1])
            left = [i for i in order if i not in assign]
            # titles the length of a normal episode that TMDB's run left out
            ep_like = [i for i in left if known and dur[i] <= max(known) * 60 * 1.35]
            median = known[len(known) // 2] if known else None
            doubles = [n for n, v in rt.items() if v[1] and median and v[1] >= 1.6 * median]
            # a double-length TMDB episode the disc skips over (the disc has it as two
            # normal episodes); one the disc has as a single long title is fine
            double = bool(assign) and any(n not in assign.values() and min(expected) <= n <= info[1] for n in doubles)
            short_list = bool(rt) and start + len(order) - 1 > max(rt)
            alt = None
            if rn and (not assign or ep_like or double or short_list):
                # TMDB's season may not fit this disc: a source with more episodes for it?
                keep = [i for i in order if not known or dur[i] <= max(known) * 60 * 1.35]
                if doubles:
                    keep = [i for i in keep if dur[i] <= median * 60 * 1.35] or keep
                for src in rn.SOURCES:
                    lst = rn.season_list(src, out["title"], out["season"], out["year"])
                    if len(lst) > len(rt) and keep and start + len(keep) - 1 <= max(lst):
                        alt = (src, lst, keep)
                        break
            if perm_used and not alt:
                lo, hi = min(perm_used.values()), max(perm_used.values())
                notes.append("This disc stores the episodes out of order: matched by running time to E%02d to E%02d "
                             "(disc order would be off by %.0f min)" % (lo, hi, in_cost - pcost))
                order = sorted(perm_used, key=lambda t: perm_used[t])
                start = lo
            elif alt:
                src, lst, keep = alt
                notes.append("TMDB lists %d episodes for season %d but this disc fits %s's %d-episode list: "
                             "numbered E%02d to E%02d with %s's numbering"
                             % (len(rt), int(out["season"]), src, len(lst), start, start + len(keep) - 1, src))
                for i in order:
                    if i not in keep:
                        sel[i]["reason"] = "not an episode of season %d: %s min (bonus feature or special?)" % (int(out["season"]), mins(dur[i]))
                order = keep
                rt = {n: (v[0], None) for n, v in lst.items()}
                name_src = {n: src for n in lst}
            elif assign:
                lo, hi, off = info
                notes.append("Episodes %d to %d match TMDB runtimes (average %.1f min off)" % (lo, hi, off))
                for i in left:
                    sel[i]["reason"] = ("not an episode of season %d: %s min matches no episode of this disc's run (bonus feature?)"
                                        % (int(out["season"]), mins(dur[i])))
                if left:
                    notes.append("Left out as not an episode: title(s) %s" % ", ".join(str(i) for i in left))
                order = [i for i in order if i in assign]
                start = lo
            else:
                notes.append("Runtimes did not match TMDB clearly; numbering continues after episode %d" % (start - 1))
            names = {n: v[0] for n, v in rt.items()}
        if not (same and record_eps(same)):
            ep_of = dict(perm_used) if perm_used else {tid: start + k for k, tid in enumerate(order)}
        # v7d: when the disc order was overridden by running time, episodes within
        # 2 minutes of each other on TMDB can't be told apart that way: say so
        close = []
        if perm_used:
            eps = sorted(perm_used.values())
            close = [(x, y) for i, x in enumerate(eps) for y in eps[i + 1:]
                     if rt.get(x, (0, None))[1] and rt.get(y, (0, None))[1] and abs(rt[x][1] - rt[y][1]) <= 2]
        for a, b in close:
            if True:
                notes.append("CHECK: E%02d and E%02d are within 2 minutes of each other on TMDB (%s and %s min); "
                             "the order can't be told from running time, so check them before Rip"
                             % (a, b, rt.get(a, (0, "?"))[1], rt.get(b, (0, "?"))[1]))
        # names: TMDB first, then TVmaze, IMDb, Wikipedia for any episode without a real one
        names = {n: v for n, v in names.items() if good_name(v)}
        for n in names:
            name_src.setdefault(n, "TMDB")
        missing = [ep_of[t] for t in order if ep_of[t] not in names]
        if missing and rn:
            found = rn.fill_names(out["title"], out["season"], missing, out["year"], count=len(rt) or None)
            for n, (nm, src) in found.items():
                names[n], name_src[n] = nm, src
            by_src = {}
            for n in sorted(found):
                by_src.setdefault(found[n][1], []).append("E%02d" % n)
            for src, eps in by_src.items():
                notes.append("Names for %s from %s (TMDB had none)" % (", ".join(eps), src))
        still = sorted(e for e in missing if e not in names)
        if still and not compilation:
            notes.append("No name anywhere for %s: filed as '%s - SxxEyy' in the season folder"
                         % (", ".join("E%02d" % e for e in still), out["title"]))
        dupes, swaps = [], []
        for tid in order:
            ep = ep_of[tid]
            s = sel[tid]
            s.update(episode=ep, name=names.get(ep, ""))
            tmdb_min = rt.get(ep, (None, None))[1]
            src_note = (", name from %s" % name_src[ep]) if (ep in names and name_src.get(ep) not in (None, "TMDB")) else ""
            if ep in lib:
                if replace_fits(lib[ep], dur[tid], tmdb_min):
                    s.update(select=True, replace=True,
                             reason="episode %d: library copy %s min, this title %s min%s: Replace suggested"
                                    % (ep, mins(lib[ep]), mins(dur[tid]), ", TMDB %d min" % tmdb_min if tmdb_min else ""))
                    swaps.append("episode %d (library %s min, disc %s min)" % (ep, mins(lib[ep]), mins(dur[tid])))
                else:
                    s.update(select=False, reason="episode %d is already in the library (%s min; this title %s min)"
                                                  % (ep, mins(lib[ep]), mins(dur[tid])))
                    dupes.append(ep)
            elif ep in have:
                s.update(select=False, reason="episode %d is already in VM 204's queue or waiting on the desktop" % ep)
                dupes.append(ep)
            else:
                s.update(select=True, reason=("episode (TMDB %d min, this title %s min)" % (tmdb_min, mins(dur[tid])) if tmdb_min else "episode") + src_note)
        if dupes:
            already.append("%s season %d: episode(s) %s already in Jellyfin, VM 204's queue or waiting on the desktop"
                           % (out["title"], out["season"], ", ".join(str(e) for e in dupes)))
        if swaps:
            already.append("%s season %d: Replace suggested for %s: the library copy is much shorter"
                           % (out["title"], out["season"], ", ".join(swaps)))
        # specials: long titles that are not one of this season's episodes may be
        # the season's special (TMDB season 0, then TVmaze's specials for the
        # season). Filed by rip-plan as episode 0 of this season (SxxE00 in the
        # season folder). Ticked when it aired within a year of the season.
        if not compilation and (out["tmdb_id"] or rn):
            taken = set(order) | ({pa_id} if pa_id is not None else set()) | dup
            spare = [t for t in titles if t["id"] not in taken and t["duration"] >= EPISODE_MIN and not sel[t["id"]]["select"]]
            specials = []          # (name, runtime, air date, source)
            season_dates = []
            if spare and out["tmdb_id"]:
                for e in (tmdb("/tv/%d/season/0" % int(out["tmdb_id"]), {}) or {}).get("episodes", []):
                    specials.append((e.get("name") or "", e.get("runtime"), e.get("air_date") or "", "TMDB"))
                season_dates = sorted(e.get("air_date") for e in (tmdb("/tv/%d/season/%d" % (int(out["tmdb_id"]), int(out["season"])), {}) or {}).get("episodes", []) if e.get("air_date"))
            fits_any = lambda m: [k for k, v in enumerate(specials) if v[1] and abs(m - v[1]) <= max(MATCH_TOL_MIN, v[1] * MATCH_TOL_PCT)]
            if spare and rn and not any(fits_any(t["duration"] / 60.0) for t in spare):
                for nm, r, a_d in rn.tvmaze_specials(out["title"], out["season"], out["year"]):
                    specials.append((nm, r, a_d, "TVmaze (filed under season %d)" % int(out["season"])))
                if not season_dates:
                    season_dates = sorted(v[2] for v in rn.tvmaze_season(out["title"], out["season"], out["year"]).values() if v[2])
            near = lambda k: (special_rank(specials[k][2], season_dates[0], season_dates[-1]) if season_dates else (99999, 99999))
            used, ticked = set(), False
            for t in spare:
                m = t["duration"] / 60.0
                fits = sorted(((0, 0) if specials[k][3].startswith("TVmaze") else near(k), abs(m - specials[k][1]), k)
                              for k in fits_any(m) if k not in used)
                if not fits:
                    continue
                k = fits[0][2]
                used.add(k)
                nm, r, a_d, src = specials[k]
                close = fits[0][0][1] <= SPECIAL_NEAR_DAYS
                have0 = 0 in lib
                tick = close and not have0 and not ticked
                ticked = ticked or tick
                if have0:
                    why = "special '%s': this season already has an episode 0 in the library (%s min)" % (nm, mins(lib[0]))
                elif tick:
                    why = "special '%s' (%s %d min, this title %s min, aired %s): filed as S%02dE00" % (
                        nm, src.split()[0], r, mins(t["duration"]), a_d or "?", int(out["season"]))
                else:
                    why = "maybe the special '%s' (%s %d min, aired %s, not near this season): tick Rip to keep it as S%02dE00" % (
                        nm, src.split()[0], r, a_d or "?", int(out["season"]))
                sel[t["id"]].update(select=tick, episode=0, name=nm, reason=why)
                notes.append("Title %d is the special '%s'%s" % (t["id"], nm,
                             " (episode 0 already in the library)" if have0 else
                             (": ripped as S%02dE00" % int(out["season"]) if tick else ": not ticked, check it")))
        for t in titles:
            if not sel[t["id"]]["reason"]:
                sel[t["id"]]["reason"] = "extra or short" if t["duration"] < SHORT_MIN or not compilation else "not an episode"

    for t in sorted(titles, key=lambda x: x["id"]):
        out["titles"].append(dict(id=t["id"], duration=t["duration"], source=t["source"], **sel[t["id"]]))
    return out


# ---------------- Main ----------------
if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "analyze":
        print(json.dumps(analyze(sys.argv[2]), indent=1))
    elif len(sys.argv) == 4 and sys.argv[1] == "jellyfin-test":
        eps = jf_episodes(sys.argv[2], int(sys.argv[3]))
        if eps is None:
            print("Jellyfin could not be read")
            sys.exit(1)
        print("Jellyfin has %s season %s episodes (minutes): %s" % (sys.argv[2], sys.argv[3],
              ", ".join("E%02d %s" % (n, mins(v)) for n, v in sorted(eps.items())) or "none"))
    else:
        print("Usage: rip-analyze.py analyze SCAN.json | jellyfin-test SHOW SEASON")
        sys.exit(1)

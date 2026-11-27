#!/usr/bin/env python3
#
# Script:   ripnames.py   (installed as /usr/local/lib/homelab-rip/ripnames.py)
# Author:   SteelByte
# Date:     2026-11-03, v1 and v2, v3 2026-11-04
# Purpose:  Episode-name sources for rip-analyze.py and rip-plan.py on VM 204,
#           used when TMDB (the first source) has no real name for an episode.
#           The order is:
#             2. TVmaze      api.tvmaze.com, free, no key. Data from TVmaze
#                            (https://www.tvmaze.com), licensed CC BY-SA 4.0.
#             3. IMDb        local index /var/lib/homelab-rip/imdb.sqlite built
#                            weekly by imdb-index-update.py from the IMDb
#                            non-commercial datasets. Information courtesy of
#                            IMDb (https://www.imdb.com). Used with permission.
#                            Personal, non-commercial use only.
#             4. Wikipedia   the "List of <show> episodes" page (or the
#                            "<show> season N" page), {{Episode list}} entries.
#                            Text from Wikipedia, licensed CC BY-SA 4.0.
#           v2: a Wikipedia row for a two-part episode ("1/2", "9/10", "1–2")
#           counts as two episodes: the first takes Title, the second
#           AltTitle (or Title plus " (2)" when there is none). A source
#           whose episode count for the season differs from the count the
#           episode numbers are based on is not used for names (its
#           numbering is different).
#           v3: show_names(): the proper name of a show written run together
#           ("Sonsofanarchy" -> "Sons of Anarchy"), from the IMDb index
#           (names compared without spaces and punctuation), then TVmaze.
#           A placeholder like "Episode 3" or "Episode #1.3" is not a name.
#           Every lookup is cached for the life of the process and a failure
#           (no network, site down) just means "no name from that source".
# Usage:    loaded with importlib by rip-analyze.py and rip-plan.py
#           python3 ripnames.py test "<show>" <season>   prints every source
#

import difflib
import json
import os
import re
import sqlite3
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

# ---------------- Variables ----------------
UA = "RipEncode-01/7.0 (SteelByte home lab media library; personal non-commercial use)"
TVMAZE = "https://api.tvmaze.com"
WIKI_API = "https://en.wikipedia.org/w/api.php"
IMDB_DB = "/var/lib/homelab-rip/imdb.sqlite"
SOURCES = ("TVmaze", "IMDb", "Wikipedia")
GENERIC = re.compile(r"^\s*(?:(?:episode|ep|chapter|part|show|program|programme)\.?\s*#?\s*\d+(?:[.x]\d+)?"
                     r"|#?\d+(?:[.x]\d+)?|tba|tbd|tba\.|untitled|unknown|n/?a|special|episode)\s*$", re.I)
_cache = {}


# ---------------- Functions ----------------
def norm(text):
    return re.sub(r"[^a-z0-9]", "", str(text or "").lower())


def similar(a, b):
    return difflib.SequenceMatcher(None, norm(a), norm(b)).ratio()


def good_name(name):
    """A real episode name, not a placeholder like 'Episode 3'."""
    return bool(name) and not GENERIC.match(str(name))


def http_json(url, timeout=15):
    req = urllib.request.Request(url, headers={"Accept": "application/json", "User-Agent": UA})
    for attempt in (1, 2):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.load(resp)
        except urllib.error.HTTPError as exc:
            if exc.code == 429 and attempt == 1:      # TVmaze rate limit: wait and try once more
                time.sleep(3)
                continue
            if exc.code == 404:
                return None
            raise


def safe(label, fn, *args):
    key = (label,) + tuple(args)
    if key not in _cache:
        try:
            _cache[key] = fn(*args)
        except Exception as exc:
            print("%s lookup failed: %s" % (label, exc), file=sys.stderr)
            _cache[key] = None
    return _cache[key]


# ---- TVmaze ----
def _tvmaze_show(show, year):
    found = http_json(TVMAZE + "/search/shows?" + urllib.parse.urlencode({"q": show})) or []
    best, score = None, None
    for r in found:
        s = r.get("show") or {}
        sim = similar(s.get("name"), show)
        if sim < 0.75:
            continue
        prem = (s.get("premiered") or "")[:4]
        key = (norm(s.get("name")) == norm(show),
               -abs(int(prem) - int(year)) if (year and prem.isdigit()) else 0, sim, r.get("score") or 0)
        if score is None or key > score:
            best, score = s, key
    return best


def _tvmaze_episodes(show_id):
    return http_json(TVMAZE + "/shows/%d/episodes?specials=1" % int(show_id)) or []


def tvmaze_all(show, year=None):
    s = safe("TVmaze", _tvmaze_show, show, str(year or ""))
    if not s:
        return []
    return safe("TVmaze", _tvmaze_episodes, s["id"]) or []


def tvmaze_season(show, season, year=None):
    """{episode: (name, runtime minutes, air date)} of a season, numbered episodes only."""
    return {int(e["number"]): (e.get("name") or "", e.get("runtime"), e.get("airdate") or "")
            for e in tvmaze_all(show, year)
            if e.get("season") == int(season) and e.get("number") is not None}


def tvmaze_specials(show, season, year=None):
    """[(name, runtime minutes, air date)]: specials TVmaze files under this season."""
    return [(e.get("name") or "", e.get("runtime"), e.get("airdate") or "")
            for e in tvmaze_all(show, year)
            if e.get("season") == int(season) and e.get("number") is None]


# ---- IMDb (local index) ----
def _imdb_season(show, season, year):
    if not os.path.exists(IMDB_DB):
        return {}
    db = sqlite3.connect("file:%s?mode=ro" % IMDB_DB, uri=True)
    try:
        keys = {norm(show)}
        if norm(show).startswith("the"):
            keys.add(norm(show)[3:])
        else:
            keys.add("the" + norm(show))
        rows = []
        for k in keys:
            rows += db.execute("SELECT tconst, title, year FROM basics WHERE kind = 1 AND norm = ?", (k,)).fetchall()
        best, score = None, None
        for tconst, title, y in rows:
            count = db.execute("SELECT COUNT(*) FROM episode WHERE parent = ? AND season = ?",
                               (tconst, int(season))).fetchone()[0]
            if not count:
                continue
            key = (norm(title) == norm(show), -abs((y or 0) - int(year)) if (year and y) else 0, count)
            if score is None or key > score:
                best, score = tconst, key
        if best is None:
            return {}
        return {int(ep): (title or "", runtime, "") for ep, title, runtime in db.execute(
            "SELECT e.ep, b.title, b.runtime FROM episode e LEFT JOIN basics b ON b.tconst = e.tconst "
            "WHERE e.parent = ? AND e.season = ? ORDER BY e.ep", (best, int(season)))}
    finally:
        db.close()


def imdb_season(show, season, year=None):
    return safe("IMDb", _imdb_season, show, int(season), str(year or "")) or {}


# ---- Wikipedia ----
def _wiki_text(page):
    data = http_json(WIKI_API + "?" + urllib.parse.urlencode(
        {"action": "parse", "page": page, "prop": "wikitext", "redirects": 1,
         "format": "json", "formatversion": 2}), timeout=20) or {}
    return (data.get("parse") or {}).get("wikitext")


def _wiki_search(query):
    data = http_json(WIKI_API + "?" + urllib.parse.urlencode(
        {"action": "query", "list": "search", "srsearch": query, "srlimit": 8,
         "format": "json", "formatversion": 2}), timeout=20) or {}
    return [r.get("title") for r in (data.get("query") or {}).get("search") or []]


def wiki_text(page):
    return safe("Wikipedia", _wiki_text, page)


def _matching(text, start):
    """Index just after the }} that closes the {{ at text[start]."""
    depth, i = 0, start
    while i < len(text) - 1:
        two = text[i:i + 2]
        if two == "{{":
            depth += 1
            i += 2
            continue
        if two == "}}":
            depth -= 1
            i += 2
            if depth == 0:
                return i
            continue
        i += 1
    return len(text)


def _split_params(body):
    """Split template text on | that are not inside [[ ]] or {{ }}."""
    parts, cur, depth, i = [], [], 0, 0
    while i < len(body):
        two = body[i:i + 2]
        if two in ("{{", "[["):
            depth += 1
            cur.append(two)
            i += 2
            continue
        if two in ("}}", "]]"):
            depth -= 1
            cur.append(two)
            i += 2
            continue
        if body[i] == "|" and depth == 0:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(body[i])
        i += 1
    parts.append("".join(cur))
    params = {}
    for p in parts[1:]:
        if "=" in p:
            k, v = p.split("=", 1)
            params[k.strip().lower()] = v.strip()
    return params


def wiki_clean(text):
    t = re.sub(r"<ref[^>]*/>", "", text, flags=re.I | re.S)
    t = re.sub(r"<ref[^>]*>.*?</ref>", "", t, flags=re.I | re.S)
    t = re.sub(r"<!--.*?-->", "", t, flags=re.S)
    t = re.sub(r"\{\{\s*(?:nbsp|spaces)\s*\}\}", " ", t, flags=re.I)
    t = re.sub(r"\{\{\s*'\s*\}\}", "'", t)
    t = re.sub(r"\{\{\s*(?:efn|refn|sfn|cn|citation needed|ref label|anchor)[^{}]*\}\}", "", t, flags=re.I)
    for _ in range(3):   # {{small|x}}, {{lang|en|x}}, {{nowrap|x}}: keep the last argument
        t = re.sub(r"\{\{[^{}|]*\|(?:[^{}|]*\|)*([^{}|]*)\}\}", r"\1", t)
    t = re.sub(r"\{\{[^{}]*\}\}", "", t)
    t = re.sub(r"\[\[(?:[^\]|]*\|)?([^\]]*)\]\]", r"\1", t)
    t = re.sub(r"<br\s*/?>", " ", t, flags=re.I)
    t = re.sub(r"<[^>]+>", "", t)
    t = t.replace("'''", "").replace("''", "").replace("&nbsp;", " ").replace("&amp;", "&")
    return re.sub(r"\s+", " ", t).strip().strip('"').strip()


EPISODE_TEMPLATE = re.compile(r"\{\{\s*Episode[ _]list(?:/sublist)?\s*\|", re.I)
HEADING = re.compile(r"^(={2,6})\s*(.*?)\s*\1\s*$", re.M)
SEASON_HEAD = re.compile(r"^(?:season|series|book|chapter|part)\s+(\d{1,2})\b", re.I)
SPECIAL_HEAD = re.compile(r"^specials?\b|^(?:television |tv )?films?\b|^movies?\b", re.I)
TRANSCLUDE = re.compile(r"\{\{\s*(?:#section-h|#lst|#lsth)\s*:\s*([^|}]+)|\{\{\s*:\s*([^|}]+)"
                        r"|\{\{\s*(?:main|main article|further)\s*\|\s*([^|}]+)", re.I)


def wiki_parse(text, season, whole_page=False):
    """{episode: name} for <season> from a page's wikitext. whole_page: every
    {{Episode list}} on the page is this season (a "<show> season N" page)."""
    heads = [(m.start(), len(m.group(1)), wiki_clean(m.group(2))) for m in HEADING.finditer(text)]
    season_levels = [lvl for _, lvl, h in heads if SEASON_HEAD.match(h)]
    top = min(season_levels) if season_levels else None

    def season_at(pos):
        cur = None
        for p, lvl, h in heads:
            if p > pos:
                break
            m = SEASON_HEAD.match(h)
            if m:
                cur = int(m.group(1))
            elif SPECIAL_HEAD.match(h):
                cur = 0
            elif top is not None and lvl <= top:
                cur = None
        return cur

    eps, count = {}, 0
    for m in EPISODE_TEMPLATE.finditer(text):
        end = _matching(text, m.start())
        params = _split_params(text[m.start() + 2:end - 2])
        if whole_page or (top is None and int(season) == 1):
            here = int(season)
        else:
            here = season_at(m.start())
        if here != int(season):
            continue
        raw = wiki_clean(params.get("episodenumber2", ""))
        if not re.search(r"\d", raw) and (whole_page or top is not None or int(season) == 1):
            raw = wiki_clean(params.get("episodenumber", ""))
        nums = [int(x) for x in re.findall(r"\d+", raw)]
        name = wiki_clean(params.get("title", "")) or wiki_clean(params.get("rtitle", ""))
        alt = wiki_clean(params.get("alttitle", ""))
        if len(nums) == 2 and nums[1] == nums[0] + 1:
            # a two-part episode in one row: "1/2" -> E01 Title, E02 AltTitle
            parts = [(nums[0], name), (nums[1], alt or (name + " (2)" if name else ""))]
            count += 2
        else:
            count += 1
            parts = [(nums[0] if nums else count, name)]
        for ep, nm in parts:
            if nm and ep not in eps:
                eps[ep] = nm
    if eps:
        return eps
    # the season's episodes live on another page: {{#section-h:<show> season 1}}, {{main|...}}
    if not whole_page and top is not None:
        sec = None
        for i, (p, lvl, h) in enumerate(heads):
            m = SEASON_HEAD.match(h)
            if m and int(m.group(1)) == int(season):
                nxt = next((q for q, l2, _ in heads[i + 1:] if l2 <= lvl), len(text))
                sec = text[p:nxt]
                break
        for t in TRANSCLUDE.finditer(sec or ""):
            page = (t.group(1) or t.group(2) or t.group(3) or "").strip()
            sub = wiki_text(page) if page else None
            if sub:
                got = wiki_parse(sub, season, whole_page=True)
                if got:
                    return got
    return {}


def _wikipedia_season(show, season):
    tried = []
    pages = ["List of %s episodes" % show, "%s season %d" % (show, int(season)),
             "%s series %d" % (show, int(season)), "List of %s (TV series) episodes" % show,
             "%s (TV series)" % show, "%s (American TV series)" % show]
    for page in pages:
        tried.append(page.lower())
        text = wiki_text(page)
        if text:
            got = wiki_parse(text, season, whole_page=bool(re.search(r"(season|series) \d+$", page)))
            if got:
                return got
    for page in safe("Wikipedia", _wiki_search, "%s episodes" % show) or []:
        if page.lower() in tried or similar(re.sub(r"(?i)^list of | episodes$|\(.*?\)", "", page), show) < 0.75:
            continue
        text = wiki_text(page)
        if text:
            got = wiki_parse(text, season, whole_page=bool(re.search(r"(season|series) \d+$", page)))
            if got:
                return got
    return {}


def wikipedia_season(show, season):
    """{episode: (name, None, None)} from Wikipedia."""
    got = safe("Wikipedia", _wikipedia_season, show, int(season)) or {}
    return {n: (v, None, None) for n, v in got.items()}


# ---- proper show names (v3) ----
def _imdb_names(show):
    if not os.path.exists(IMDB_DB):
        return []
    db = sqlite3.connect("file:%s?mode=ro" % IMDB_DB, uri=True)
    try:
        keys = {norm(show)}
        keys.add(norm(show)[3:] if norm(show).startswith("the") else "the" + norm(show))
        rows = []
        for k in keys:
            for tconst, title, year in db.execute("SELECT tconst, title, year FROM basics WHERE kind = 1 AND norm = ?", (k,)):
                eps = db.execute("SELECT COUNT(*) FROM episode WHERE parent = ?", (tconst,)).fetchone()[0]
                rows.append((eps, title))
        return [t for _, t in sorted(rows, reverse=True) if t]
    finally:
        db.close()


def show_names(show):
    """Proper names for a show title that may be written run together, best first."""
    out = list(safe("IMDb", _imdb_names, show) or [])
    s = safe("TVmaze", _tvmaze_show, show, "")
    if s and s.get("name"):
        out.append(s["name"])
    seen, uniq = set(), []
    for n in out:
        if n.lower() not in seen:
            seen.add(n.lower())
            uniq.append(n)
    return uniq


# ---- the chain ----
def season_list(source, show, season, year=None):
    if source == "TVmaze":
        return tvmaze_season(show, season, year)
    if source == "IMDb":
        return imdb_season(show, season, year)
    if source == "Wikipedia":
        return wikipedia_season(show, season)
    return {}


def fill_names(show, season, episodes, year=None, sources=SOURCES, count=None):
    """{episode: (name, source)} for the episodes the sources can name, trying
    TVmaze, then IMDb, then Wikipedia for whatever is still unnamed. count: the
    season's episode count the numbers are based on; a source with a different
    count numbers the season differently and is skipped."""
    want = sorted({int(e) for e in episodes if e is not None and int(e) > 0})
    got = {}
    for src in sources:
        left = [e for e in want if e not in got]
        if not left:
            break
        lst = season_list(src, show, season, year)
        if count and lst and len(lst) != int(count):
            continue
        for e in left:
            name = (lst.get(e) or ("",))[0]
            if good_name(name):
                got[e] = (name.strip(), src)
    return got


def test(show, season):
    season = int(season)
    for src in SOURCES:
        lst = season_list(src, show, season)
        named = sum(1 for v in lst.values() if good_name(v[0]))
        print("%-9s %d episodes, %d with real names" % (src + ":", len(lst), named))
        for n in sorted(lst):
            print("   E%02d  %-4s %s" % (n, "%s" % (lst[n][1] or ""), lst[n][0]))
    sp = tvmaze_specials(show, season)
    if sp:
        print("TVmaze specials filed under season %d: %s" % (season, "; ".join("%s (%s min, %s)" % s for s in sp)))
    if not os.path.exists(IMDB_DB):
        print("IMDb index %s is not built yet (imdb-index.service builds it)" % IMDB_DB)


# ---------------- Main ----------------
if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "test":
        test(sys.argv[2], sys.argv[3])
    else:
        print("Usage: ripnames.py test SHOW SEASON")
        sys.exit(1)

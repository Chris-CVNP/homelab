#!/usr/bin/env python3
#
# Script:   rip-plan.py
# Author:   SteelByte
# Date:     2026-10-30, v5 and v6 2026-11-02, v6a and v7 2026-11-03
# Purpose:  Helper for rip-encode.sh on VM 204.
#             plan  <job.json> <tmdb.key>  one line per file:
#                   upload<TAB>library path<TAB>label<TAB>replace (1 or 0)
#                   (v5: replace 1 = the desktop ticked Replace for this file;
#                   the library path is then the existing file's path as
#                   Jellyfin reports it, so the old copy is the one swapped
#                   even if its name differs)
#             plan  <job.json> <tmdb.key> <jellyfin.key>   same, with that lookup
#             probe <file.mkv>             height<TAB>seconds<TAB>AAC track<TAB>surround track<TAB>its codec
#             check <out.mp4> <seconds> <audio count>   exit 0 if the encode is sane
#             tmdb  <tmdb.key> <show> <season>          episode list (setup test)
#             record <job.json>   (v6) add this TV disc to the disc record
#                   /var/lib/homelab-rip/discs.json: show, season, disc
#                   number, disc name, every title's length and the episode
#                   it became. A disc already on record is merged title by
#                   title (a later Replace job keeps the disc's other episodes).
#             records <show> <season>   list the discs on record
#             names <tmdb.key> <show> <season>   (v7) every name source for a season
#           Library layout (SteelByte's convention):
#             Movies/<Title>.mp4, Kids/<Title>.mp4
#             TV/<Show>/<Show> - Season - 01/<Show> - S01E02 - <Name>.mp4
#             episode 0 = the season's special (v7): filed inside the season,
#             TV/<Show>/<Show> - Season - 04/<Show> - S04E00 - <Name>.mp4
#             No name from the pop-up, TMDB, TVmaze, IMDb or Wikipedia (v7):
#             TV/<Show>/<Show> - Season - 04/<Show> - S04E03.mp4
#             A placeholder name like "Episode 3" counts as no name.
#             Cartoons/<Show>/<Show> - Season - 01/<Show> - S01E02 - <Name>.mp4
#             No category or title: Unsorted/<original name>.mp4
# Usage:    called by rip-encode.sh and setup-encode-vm204.sh
#

import importlib.util
import json
import os
import re
import subprocess
import sys
import urllib.parse
import urllib.request

# ---------------- Variables ----------------
TMDB_API = "https://api.themoviedb.org/3"
LEDGER = "/var/lib/homelab-rip/discs.json"
JF_URL = "http://10.10.150.100:****"
JF_LIBRARY_ROOT = "/mnt/movies/"     # where VM 200 (Jellyfin) sees the library
ROOTS = {"movies": "Movies", "kids": "Kids", "tv": "TV", "cartoons": "Cartoons"}
DURATION_TOLERANCE = 0.02
NAMES_LIB = "/usr/local/lib/homelab-rip/ripnames.py"
_rn = None


# ---------------- Functions ----------------
def clean(text):
    text = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "", str(text))
    text = re.sub(r"\s+", " ", text).strip().rstrip(". ")
    return text


def tmdb_get(key, path, params):
    params = dict(params)
    headers = {"Accept": "application/json"}
    if len(key) > 40:
        headers["Authorization"] = "Bearer " + key
    else:
        params["api_key"] = key
    url = TMDB_API + path + "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.load(resp)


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


def read_key(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return ""


def tmdb_episodes(key, show, season, year=None, tmdb_id=None):
    """Return ({episode_number: (name, runtime)}, tmdb id, tmdb name) or ({}, None, None)."""
    if not key:
        return {}, None, None
    try:
        name = show
        if not tmdb_id:
            params = {"query": show}
            if year:
                params["first_air_date_year"] = int(year)
            found = tmdb_get(key, "/search/tv", params).get("results") or []
            if not found:
                return {}, None, None
            pick = next((r for r in found if norm(r.get("name")) == norm(show)), found[0])   # v7: exact name first
            tmdb_id, name = pick["id"], pick.get("name", show)
        data = tmdb_get(key, "/tv/%d/season/%d" % (int(tmdb_id), int(season)), {})
        eps = {int(e["episode_number"]): (e.get("name") or "", e.get("runtime"))
               for e in data.get("episodes", [])}
        return eps, tmdb_id, name
    except Exception as exc:
        print("TMDB lookup failed: %s" % exc, file=sys.stderr)
        return {}, None, None


def jf_get(key, path, params):
    headers = {"Accept": "application/json",
               "Authorization": 'MediaBrowser Client="RipEncode", Device="RipEncode-01", '
                                'DeviceId="ripencode-01", Version="1.0", Token="%s"' % key}
    req = urllib.request.Request(JF_URL + path + "?" + urllib.parse.urlencode(params), headers=headers)
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.load(resp)


def jf_library_path(key, cat, title, season, episode):
    """Library-relative path of the file Jellyfin has for this episode (or movie), or None."""
    if not key:
        return None
    try:
        users = jf_get(key, "/Users", {})
        uid = next((u["Id"] for u in users if (u.get("Policy") or {}).get("IsAdministrator")), users[0]["Id"])
        norm = lambda t: re.sub(r"[^a-z0-9]", "", str(t).lower())
        if cat in ("tv", "cartoons"):
            found = jf_get(key, "/Items", {"searchTerm": title, "IncludeItemTypes": "Series", "Recursive": "true", "userId": uid})
            series = [i for i in found.get("Items", []) if norm(i.get("Name")) == norm(title)]
            if not series:
                return None
            eps = jf_get(key, "/Shows/%s/Episodes" % series[0]["Id"], {"season": season, "userId": uid, "fields": "Path"})
            paths = [e.get("Path") for e in eps.get("Items", []) if e.get("IndexNumber") == int(episode)]
        else:
            found = jf_get(key, "/Items", {"searchTerm": title, "IncludeItemTypes": "Movie", "Recursive": "true",
                                           "userId": uid, "fields": "Path"})
            paths = [i.get("Path") for i in found.get("Items", []) if norm(i.get("Name")) == norm(title)]
        paths = [p for p in paths if p and p.startswith(JF_LIBRARY_ROOT)]
        if len(paths) != 1:
            return None
        rel = paths[0][len(JF_LIBRARY_ROOT):]
        if rel.startswith("/") or ".." in rel.split("/") or not rel.lower().endswith(".mp4"):
            return None
        return rel
    except Exception as exc:
        print("Jellyfin path lookup failed: %s" % exc, file=sys.stderr)
        return None


def plan(job_path, key_path, jf_key_path=None):
    job = json.load(open(job_path, encoding="utf-8-sig"))
    files = job["files"]
    meta = job.get("meta") or {}
    cat = str(meta.get("category", "")).lower()
    title = clean(meta.get("title", ""))
    rows = []
    swap = {i.get("upload"): ("1" if i.get("replace") else "0") for i in meta.get("items", [])}
    items_by_upload = {i.get("upload"): i for i in meta.get("items", [])}
    if cat not in ROOTS or not title:
        for f in files:
            stem = clean(os.path.splitext(f.get("name") or f["upload"])[0]) or f["upload"]
            rows.append((f["upload"], "Unsorted/%s.mp4" % stem, stem))
    elif cat in ("movies", "kids"):
        for i, f in enumerate(files, 1):
            name = title if len(files) == 1 else "%s - Part %d" % (title, i)
            rows.append((f["upload"], "%s/%s.mp4" % (ROOTS[cat], name), name))
    else:
        season = int(meta.get("season") or 1)
        items = {i["upload"]: i for i in meta.get("items", [])}
        names = {}
        if not meta.get("compilation"):
            eps, _, _ = tmdb_episodes(read_key(key_path), title, season,
                                      meta.get("year"), meta.get("tmdb_id"))
            names = {n: v[0] for n, v in eps.items()}
        eps_here = []
        for f in files:
            item = items.get(f["upload"])
            if not item or item.get("episode") is None or str(item.get("episode")) == "":
                raise SystemExit("no episode number for %s" % f["upload"])
            eps_here.append(int(item["episode"]))
        # names: the pop-up's, then TMDB's, then TVmaze, IMDb, Wikipedia
        names = {n: v for n, v in names.items() if good_name(v)}
        missing = [e for e, f in zip(eps_here, files)
                   if e > 0 and not good_name(clean((items.get(f["upload"]) or {}).get("name") or "")) and e not in names]
        rn = names_lib() if (missing and not meta.get("compilation")) else None
        if rn:
            for n, (nm, src) in rn.fill_names(title, season, missing, meta.get("year")).items():
                names[n] = nm
                print("name for E%02d from %s: %s" % (n, src, nm), file=sys.stderr)
        folder = "%s/%s/%s - Season - %02d" % (ROOTS[cat], title, title, season)
        for f, ep in zip(files, eps_here):
            item = items.get(f["upload"])
            ep_name = clean(item.get("name") or "")
            if not good_name(ep_name):
                ep_name = clean(names.get(ep, "")) if ep > 0 else ""
            # episode 0: the season's special, filed in the season folder as SxxE00
            base = "%s - S%02dE%02d" % (title, season, ep)
            if ep_name:
                base += " - " + ep_name
            if ep == 0 and any(r[1] == "%s/%s.mp4" % (folder, base) for r in rows):
                base += " - Part %d" % (1 + sum(1 for r in rows if r[1].startswith("%s/%s - S%02dE00" % (folder, title, season))))
            rows.append((f["upload"], "%s/%s.mp4" % (folder, base), base))
    paths = [r[1] for r in rows]
    if len(paths) != len(set(paths)):
        raise SystemExit("two files would get the same library name")
    jf_key = read_key(jf_key_path) if jf_key_path else ""
    season = int(meta.get("season") or 1)
    out_rows = []
    for r in rows:
        flag = swap.get(r[0], "0")
        if flag == "1" and cat in ROOTS and title and not (cat in ("movies", "kids") and len(files) > 1):
            ep = (items_by_upload.get(r[0]) or {}).get("episode") if cat in ("tv", "cartoons") else None
            old = jf_library_path(jf_key, cat, title, season, ep)
            if old and old != r[1]:
                print("Replace: %s goes over the existing library file %s" % (r[0], old), file=sys.stderr)
                r = (r[0], old, r[2])
        out_rows.append(r + (flag,))
    paths = [r[1] for r in out_rows]
    if len(paths) != len(set(paths)):
        raise SystemExit("two files would get the same library name")
    for r in out_rows:
        print("\t".join(r))


def ffprobe(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_streams", "-show_format",
                          "-of", "json", path], capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


def probe(path):
    """height, seconds, AAC source track, surround source track (0 = none), its codec.
    English tracks only; if the file has no language tags, all tracks count."""
    d = ffprobe(path)
    video = [s for s in d["streams"] if s.get("codec_type") == "video"]
    audio = [s for s in d["streams"] if s.get("codec_type") == "audio"]
    height = max((int(s.get("height") or 0) for s in video), default=0)
    tagged = any((s.get("tags") or {}).get("language") for s in audio)
    eng = [i for i, s in enumerate(audio, 1)
           if not tagged or (s.get("tags") or {}).get("language", "").lower() in ("eng", "en")]
    if not eng:
        eng = list(range(1, len(audio) + 1))
    chans = {i: int(audio[i - 1].get("channels") or 0) for i in eng}
    aac_src = eng[0] if eng else 1
    surround = next((i for i in eng if audio[i - 1].get("codec_name") == "ac3" and chans[i] >= 6), 0)
    if not surround:
        surround = next((i for i in eng if chans[i] >= 6), 0)
    seconds = float(d["format"].get("duration") or 0)
    codec = audio[surround - 1].get("codec_name") if surround else "none"
    print("%d\t%.1f\t%d\t%d\t%s" % (height, seconds, aac_src, surround, codec))


def check(path, seconds, audio_count):
    d = ffprobe(path)
    video = [s for s in d["streams"] if s.get("codec_type") == "video"]
    audio = [s for s in d["streams"] if s.get("codec_type") == "audio"]
    got = float(d["format"].get("duration") or 0)
    problems = []
    if not video or video[0].get("codec_name") != "h264":
        problems.append("no h264 video")
    if len(audio) != int(audio_count):
        problems.append("%d audio tracks, expected %s" % (len(audio), audio_count))
    if abs(got - float(seconds)) > max(5.0, float(seconds) * DURATION_TOLERANCE):
        problems.append("length %.0fs, source %.0fs" % (got, float(seconds)))
    summary = "%s video, audio %s, %.0fs" % (
        video[0].get("codec_name") if video else "no",
        "+".join("%s %sch" % (a.get("codec_name"), a.get("channels")) for a in audio), got)
    if problems:
        print("BAD: " + "; ".join(problems) + " (" + summary + ")")
        sys.exit(1)
    print("OK: " + summary)


def norm(text):
    return re.sub(r"[^a-z0-9]", "", str(text).lower())


def load_ledger():
    try:
        return json.load(open(LEDGER, encoding="utf-8"))
    except (OSError, ValueError):
        return {"version": 1, "discs": []}


def record(job_path):
    job = json.load(open(job_path, encoding="utf-8-sig"))
    meta = job.get("meta") or {}
    if meta.get("category") not in ("tv", "cartoons") or not meta.get("disc") or not meta.get("title"):
        print("not recorded: not a TV disc with a disc number")
        return
    new = {"category": meta["category"], "title": meta["title"], "season": int(meta.get("season") or 1),
           "disc": int(meta["disc"]), "disc_name": meta.get("disc_name") or "", "job": job.get("job"),
           "titles": [{"id": t.get("id"), "duration": t.get("duration"), "episode": t.get("episode") or None}
                      for t in meta.get("titles") or []]}
    if not new["titles"]:
        new["titles"] = [{"id": None, "duration": None, "episode": i.get("episode")} for i in meta.get("items", [])]
    led = load_ledger()
    key = (norm(new["title"]), new["season"], new["disc"])
    old = next((r for r in led["discs"] if (norm(r.get("title")), int(r.get("season") or 1), int(r.get("disc") or 0)) == key), None)
    if old:
        # merge title by title: a later job (a Replace of one episode) keeps the rest
        by_id = {t.get("id"): dict(t) for t in old.get("titles") or [] if t.get("id") is not None}
        loose = [t for t in old.get("titles") or [] if t.get("id") is None]
        for t in new["titles"]:
            if t.get("id") is None:
                if t.get("episode") and t["episode"] not in [x.get("episode") for x in loose]:
                    loose.append(t)
                continue
            cur = by_id.get(t["id"], {})
            by_id[t["id"]] = {"id": t["id"], "duration": t.get("duration") or cur.get("duration"),
                              "episode": t.get("episode") or cur.get("episode")}
        # an episode now owned by a title with an id replaces a loose (seeded) entry
        owned = {t.get("episode") for t in by_id.values() if t.get("episode")}
        loose = [t for t in loose if t.get("episode") not in owned]
        new["titles"] = sorted(by_id.values(), key=lambda t: t["id"]) + loose
        new["disc_name"] = new["disc_name"] or old.get("disc_name", "")
        led["discs"] = [r for r in led["discs"] if r is not old]
    led["discs"].append(new)
    os.makedirs(os.path.dirname(LEDGER), exist_ok=True)
    tmp = LEDGER + ".tmp"
    json.dump(led, open(tmp, "w", encoding="utf-8"), indent=1)
    os.replace(tmp, LEDGER)
    eps = sorted(t["episode"] for t in new["titles"] if t.get("episode"))
    print("recorded: %s season %d disc %d, episodes %s" % (new["title"], new["season"], new["disc"],
                                                          ", ".join(str(e) for e in eps) or "none"))


def records(show, season):
    for r in sorted(load_ledger()["discs"], key=lambda r: int(r.get("disc") or 0)):
        if norm(r.get("title")) == norm(show) and int(r.get("season") or 1) == int(season):
            eps = sorted(t["episode"] for t in r.get("titles") or [] if t.get("episode"))
            print("disc %s  %-40s episodes %s" % (r.get("disc"), r.get("disc_name") or "-", ", ".join(str(e) for e in eps)))


def names_test(key_path, show, season):
    eps, tmdb_id, name = tmdb_episodes(read_key(key_path), show, int(season))
    print("TMDB:     %d episodes, %d with real names%s" % (len(eps), sum(1 for v in eps.values() if good_name(v[0])),
                                                          " (%s, id %s)" % (name, tmdb_id) if tmdb_id else ""))
    for n in sorted(eps):
        print("   E%02d  %-4s %s" % (n, eps[n][1] or "", eps[n][0]))
    rn = names_lib()
    if not rn:
        sys.exit(1)
    rn.test(name or show, int(season))


def tmdb_test(key_path, show, season):
    eps, tmdb_id, name = tmdb_episodes(read_key(key_path), show, int(season))
    if not eps:
        print("no TMDB result for %s season %s" % (show, season))
        sys.exit(1)
    print("TMDB: %s (id %s), season %s:" % (name, tmdb_id, season))
    for n in sorted(eps):
        print("  E%02d  %s min  %s" % (n, eps[n][1] or "?", eps[n][0]))


# ---------------- Main ----------------
if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "plan" and len(sys.argv) in (4, 5):
        plan(sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) == 5 else None)
    elif cmd == "probe" and len(sys.argv) == 3:
        probe(sys.argv[2])
    elif cmd == "check" and len(sys.argv) == 5:
        check(sys.argv[2], sys.argv[3], sys.argv[4])
    elif cmd == "tmdb" and len(sys.argv) == 5:
        tmdb_test(sys.argv[2], sys.argv[3], sys.argv[4])
    elif cmd == "record" and len(sys.argv) == 3:
        record(sys.argv[2])
    elif cmd == "records" and len(sys.argv) == 4:
        records(sys.argv[2], sys.argv[3])
    elif cmd == "names" and len(sys.argv) == 5:
        names_test(sys.argv[2], sys.argv[3], sys.argv[4])
    else:
        print("Usage: rip-plan.py plan JOB KEY [JFKEY] | probe FILE | check FILE SECONDS AUDIO | tmdb KEY SHOW SEASON | record JOB | records SHOW SEASON | names KEY SHOW SEASON")
        sys.exit(1)

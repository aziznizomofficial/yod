#!/usr/bin/env python3
"""Build catalog/decks.json: ready-to-import Anki decks (.apkg) published on GitHub or Zenodo under a licence.

    python3 catalog/build.py            needs the GitHub CLI (`gh`) signed in, or GH_TOKEN set

Only repositories that carry a licence file are listed, and each entry links to its source.
The app ships this file and refreshes it from the repository, so a new run reaches every phone.
"""
import json
import re
import subprocess
import sys
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import date
from pathlib import Path
from urllib.parse import quote, unquote

HERE = Path(__file__).parent
SEARCHES = [
    "topic:anki-deck", "topic:anki-decks", "topic:anki-flashcards", "topic:anki-cards", "topic:anki-notes",
    "topic:anki topic:flashcards", "topic:anki topic:deck", "topic:anki topic:language-learning",
    "topic:anki topic:vocabulary", "topic:anki topic:medicine", "topic:anki topic:education",
    "anki deck in:name", "anki decks in:name", "anki flashcards in:name", "apkg in:name,description,readme",
    "anki deck in:description", "anki vocabulary in:description", "anki arabic", "anki quran", "anki uzbek",
    "anki russian deck", "anki turkish deck", "anki ielts", "anki english vocabulary",
]
CATEGORIES = [  # first match wins
    ("Arabic & Islam", r"arab|quran|qur'an|islam|hadith|tajweed|muslim|medina|madinah"),
    ("Japanese", r"japan|jlpt|kanji|hiragana|katakana|日本|日语|日文|genki|wanikani|\bjp\b"),
    ("Chinese", r"chinese|mandarin|hanzi|\bhsk\b|cantonese|汉字|漢字|pinyin"),
    ("English", r"english|ielts|toefl|\bgre\b|\bsat\b|coca|oxford.?\d|phrasal|英语|英文"),
    ("Medicine", r"medic|anatom|usmle|pharma|nurs|step ?1|clinical|patholog|biochem|histolog|drug|\bemt\b"),
    ("Geography", r"geograph|countr|flags?\b|capitals|\bmaps?\b|\bcities|rivers"),
    ("Programming", r"program|coding|leetcode|neetcode|algorithm|python|javascript|rust|java\b|linux|\bvim\b|"
                    r"\bgit\b|docker|kubernetes|\baws\b|azure|devops|sql|c\+\+|golang|computer.?science|security|"
                    r"comptia|ccna|cissp|machine.?learning|deep.?learning|data.?science|regex|swift|react|system.?design"),
    ("Languages", r"german|french|spanish|italian|russian|korean|portugu|turk|dutch|swedish|norw|danish|finnish|"
                  r"polish|czech|greek|latin|hebrew|hindi|vietnam|thai|indones|ukrain|esperanto|language|vocab|"
                  r"goethe|topik|deutsch|español|français|words|phrases|sentences|\bnt2\b|persian|farsi|uzbek|toki.?pona"),
    ("Maths & science", r"math|physic|chemis|biolog|statist|calculus|algebra|element|periodic|astronom|science|"
                        r"engineer|electron|bird|plant"),
    ("Exams & school", r"exam|school|cbse|jee|neet|licen[sc]e|driving|ham.?radio|theory|course|university|quiz"),
    ("History & culture", r"histor|art\b|paint|music|chord|piano|guitar|poe|bible|philosoph|president|law\b|chess|trivia"),
]
LANGS = [("Arabic", r"arab|quran"), ("Japanese", r"japan|jlpt|kanji|日"), ("Chinese", r"chinese|mandarin|hanzi|hsk"),
         ("English", r"english|ielts|toefl"), ("German", r"german|deutsch|goethe"), ("French", r"french|français"),
         ("Spanish", r"spanish|español"), ("Russian", r"russia"), ("Korean", r"korea|topik|hangul"),
         ("Turkish", r"turk"), ("Italian", r"italian"), ("Portuguese", r"portug|brazil"), ("Dutch", r"dutch|\bnt2\b"),
         ("Uzbek", r"uzbek"), ("Persian", r"persian|farsi"), ("Hebrew", r"hebrew"), ("Greek", r"greek"),
         ("Latin", r"\blatin\b"), ("Polish", r"polish"), ("Swedish", r"swed"), ("Vietnamese", r"vietnam"),
         ("Hindi", r"hindi"), ("Ukrainian", r"ukrain"), ("Norwegian", r"norw"), ("Czech", r"czech"),
         ("Finnish", r"finnish"), ("Thai", r"\bthai")]
# Tools, add-ons and generators whose sample decks are not decks to learn from.
NOT_A_DECK = re.compile(r"add-?on|plugin|generator|converter|\bconvert|library for|package for|\bcli\b|parser|"
                        r"exporter|template|note type|notetype|extension|scraper|telegram bot|\bbot\b|android app|"
                        r"web app|desktop app|create anki|creates? (an )?anki|generat\w* anki|anki client|import", re.I)
TEST_FILE = re.compile(r"test|sample|example|template|demo|fixture|empty|dummy|blank", re.I)
MOST_FILES = 200  # of one repository


def gh(*args, retries=4):
    for attempt in range(retries):
        p = subprocess.run(["gh", "api", *args], capture_output=True, text=True)
        if p.returncode == 0:
            return json.loads(p.stdout)
        if re.search("rate limit|secondary|HTTP 429", p.stderr, re.I):
            time.sleep(35 * (attempt + 1))
        elif "HTTP 5" in p.stderr:
            time.sleep(3)
        else:
            raise RuntimeError(p.stderr.strip()[:300])
    raise RuntimeError("GitHub kept refusing the request")


def find_repos(old: dict) -> set[str]:
    names = {name for name in old if not name.startswith("zenodo/")}  # looked at again, whatever the searches return this time
    for query in SEARCHES:
        for page in range(1, 6):
            r = gh("-X", "GET", "search/repositories", "-f", f"q={query}", "-f", "sort=stars",
                   "-f", "per_page=100", "-f", f"page={page}")
            names |= {i["full_name"] for i in r["items"] if not i["fork"]}
            time.sleep(2.1)  # search allows 30 requests a minute
            if len(r["items"]) < 100:
                break
        print(f"{len(names):5} repos after {query!r}", file=sys.stderr)
    for page in range(1, 11):  # repositories that hold the .apkg file itself
        try:
            r = gh("-X", "GET", "search/code", "-f", "q=extension:apkg", "-f", "per_page=100", "-f", f"page={page}")
        except RuntimeError as problem:  # some tokens may not search code
            print("code search:", problem, file=sys.stderr)
            break
        names |= {i["repository"]["full_name"] for i in r["items"] if not i["repository"]["fork"]}
        time.sleep(7)  # code search allows 10 requests a minute
        if len(r["items"]) < 100:
            break
    print(f"{len(names):5} repos in total", file=sys.stderr)
    return names


FIELDS = """nameWithOwner name description stargazerCount pushedAt isArchived isFork isPrivate url
 licenseInfo{spdxId name} repositoryTopics(first:12){nodes{topic{name}}} defaultBranchRef{name}
 releases(first:3,orderBy:{field:CREATED_AT,direction:DESC}){nodes{tagName isPrerelease publishedAt
   releaseAssets(first:60){nodes{name size downloadUrl downloadCount}}}}"""


def details(names: list[str]) -> tuple[list[dict], set[str]]:
    """What GitHub says about these repositories, and those it said nothing about."""
    chunks = [names[i:i + 25] for i in range(0, len(names), 25)]

    def one(chunk, retries=3):
        parts = []
        for i, full in enumerate(chunk):
            owner, name = full.split("/")
            parts.append(f'r{i}:repository(owner:{json.dumps(owner)},name:{json.dumps(name)}){{{FIELDS}}}')
        p = subprocess.run(["gh", "api", "graphql", "-f", "query={" + " ".join(parts) + "}"],
                           capture_output=True, text=True)
        try:  # a deleted repository gives an error next to the good answers
            return [r for r in json.loads(p.stdout)["data"].values() if r], []
        except (ValueError, KeyError, TypeError, AttributeError):
            print("chunk failed:", p.stderr[:200], file=sys.stderr)
            if not retries:
                return [], chunk
            time.sleep(20)
            return one(chunk, retries - 1)

    with ThreadPoolExecutor(4) as pool:
        answers = list(pool.map(one, chunks))
    return [r for found, _ in answers for r in found], {name for _, silent in answers for name in silent}


def tree_files(repo: dict) -> list[dict]:
    """.apkg files committed to the default branch."""
    branch = (repo["defaultBranchRef"] or {}).get("name")
    if not branch:
        return []
    tree = gh(f"repos/{repo['nameWithOwner']}/git/trees/{quote(branch, safe='')}?recursive=1")
    base = f"https://github.com/{repo['nameWithOwner']}/raw/{quote(branch)}/"
    return [{"name": e["path"].rsplit("/", 1)[-1], "size": e.get("size", 0), "url": base + quote(e["path"]), "path": e["path"]}
            for e in tree.get("tree", []) if e["path"].lower().endswith(".apkg")]


def pretty(name: str) -> str:
    name = re.sub(r"\.apkg$", "", unquote(name), flags=re.I)
    name = re.sub(r"[_\-.]+", " ", name)
    name = re.sub(r"(?<=[a-z])(?=[A-Z])", " ", name)
    name = re.sub(r"\s+", " ", name).strip()
    return name[:1].upper() + name[1:]


def natural(text: str) -> list:
    """A sort key that puts lesson 2 before lesson 10."""
    return [int(part) if part.isdigit() else part.lower() for part in re.split(r"([0-9]+)", text)]


def match(table, text, default=None):
    return next((label for label, rx in table if re.search(rx, text, re.I)), default)


def entry(repo: dict) -> dict | None:
    if repo["isArchived"] and repo["stargazerCount"] < 5 or repo["isPrivate"] or repo["isFork"] or not repo["licenseInfo"]:
        return None
    topics = [n["topic"]["name"] for n in repo["repositoryTopics"]["nodes"]]
    desc = re.sub(r":[a-z_0-9]+:|\s+", " ", repo["description"] or "").strip()
    text = " ".join([repo["name"].replace("-", " ").replace("_", " "), desc, *[t.replace("-", " ") for t in topics]])
    files, version = [], None
    for rel in repo["releases"]["nodes"]:
        found = [a for a in rel["releaseAssets"]["nodes"] if a["name"].lower().endswith(".apkg")]
        if found:
            files = [{"name": a["name"], "size": a["size"], "url": a["downloadUrl"], "downloads": a["downloadCount"]} for a in found]
            version = rel["tagName"]
            break
    if not files:
        files = tree_files(repo)
    looks_like_tool = bool(NOT_A_DECK.search(repo["name"].replace("-", " ") + " " + desc)) and not re.search(
        r"\bdecks?\b", repo["name"], re.I)
    files = [f for f in files if f["size"] > 3000 and not TEST_FILE.search(f.get("path", f["name"]))]
    if not files or looks_like_tool:
        return None
    files.sort(key=lambda f: (-f.get("downloads", 0), natural(f["name"])))
    lic = repo["licenseInfo"]
    return {
        "id": repo["nameWithOwner"],
        "title": pretty(repo["name"]),
        "about": desc[:240],
        "category": match(CATEGORIES, text, "Other"),
        "languages": [label for label, rx in LANGS if re.search(rx, text, re.I)][:3],
        "license": lic["spdxId"] if lic["spdxId"] not in (None, "NOASSERTION") else "See licence",
        "stars": repo["stargazerCount"],
        "updated": repo["pushedAt"][:10],
        "version": version,
        "source": repo["url"],
        "files": [{"title": pretty(f["name"]), "size": f["size"], "url": f["url"]} for f in files[:MOST_FILES]],
    }


def zenodo(old: dict, retries=3) -> list[dict]:
    """Decks that researchers published on zenodo.org. Each has a licence and an address that will not change."""
    request = urllib.request.Request("https://zenodo.org/api/records?q=files.entries.key:*.apkg&size=25", headers={"User-Agent": "deck-catalogue"})
    try:
        with urllib.request.urlopen(request, timeout=60) as reply:
            records = json.load(reply)["hits"]["hits"]
    except (OSError, ValueError, KeyError) as problem:
        print("zenodo:", problem, file=sys.stderr)
        if not retries:
            return [deck for name, deck in old.items() if name.startswith("zenodo/")]
        time.sleep(20)
        return zenodo(old, retries - 1)
    decks = []
    for record in records:
        about, page = record["metadata"], f"https://zenodo.org/records/{record['id']}"
        text = re.sub(r"<[^>]+>|\s+", " ", f"{about['title']} {about.get('description', '')}")
        files = [{"title": pretty(f["key"]), "size": f["size"], "url": f"{page}/files/{quote(f['key'])}?download=1"}
                 for f in record.get("files", []) if f["key"].lower().endswith(".apkg") and not TEST_FILE.search(f["key"])]
        if files and about.get("access_right") == "open" and about.get("license"):
            decks.append({
                "id": f"zenodo/{record['id']}", "title": about["title"][:80], "about": text[len(about["title"]):].strip()[:240],
                "category": match(CATEGORIES, text, "Other"), "languages": [label for label, rx in LANGS if re.search(rx, text, re.I)][:3],
                "license": about["license"]["id"].upper(), "stars": 0, "updated": about["publication_date"], "version": about.get("version"),
                "source": page, "files": files,
            })
    return decks


def main():
    file = HERE / "decks.json"
    old = {d["id"]: d for d in json.loads(file.read_text())["decks"]} if file.exists() else {}
    repos, silent = details(sorted(find_repos(old)))

    def deck(repo):
        try:
            return entry(repo)
        except RuntimeError as problem:  # no answer, which is not the same as no deck
            print(repo["nameWithOwner"], problem, file=sys.stderr)
            return old.get(repo["nameWithOwner"])

    with ThreadPoolExecutor(6) as pool:
        decks = [d for d in pool.map(deck, repos) if d] + [old[name] for name in silent if name in old] + zenodo(old)
    decks.sort(key=lambda d: (-d["stars"], d["id"].lower()))
    if len(decks) < 0.6 * len(old):
        sys.exit(f"only {len(decks)} decks found, far fewer than before: keeping the old file")
    out = {"updated": date.today().isoformat(), "decks": decks}
    file.write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
    print(f"{len(decks)} decks, {sum(len(d['files']) for d in decks)} files")


if __name__ == "__main__":
    main()

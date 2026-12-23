#!/usr/bin/env python3
"""Open the decks in catalog/decks.json with Anki's own library: count their cards, copy a few as a sample, and drop
files that do not import or hold next to nothing.

    pip install anki && python3 catalog/look_inside.py            # --offline uses only what earlier runs found

What was found is kept in catalog/inside.json, so a later run only fetches files it has not seen.
Every file is opened in its own process, in an empty folder that is deleted afterwards.

catalog/curated.json holds titles and descriptions written by an editor, and the repositories that hold nothing to learn.
"""
import json
import re
import subprocess
import sys
import tempfile
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
LIMIT = 8_000_000  # larger files are listed without their numbers
SAMPLES = 12  # so many files of a repository show some of their cards
FEWEST_CARDS = 12  # with fewer, a file is somebody's experiment
SERIES = 10  # but among so many files of one repository a short one is simply a short lesson
SCRIPTS = [("Japanese", "Japanese", r"[\u3040-\u30ff]"), ("Languages", "Korean", r"[\uac00-\ud7af]"),
           ("Arabic & Islam", "Arabic", r"[\u0621-\u064a]"), ("Chinese", "Chinese", r"[\u4e00-\u9fff]")]


def child(package: str):
    """Runs in its own process: import one package into an empty collection and describe it."""
    from anki.collection import Collection, ImportAnkiPackageOptions, ImportAnkiPackageRequest

    with tempfile.TemporaryDirectory() as folder:
        col = Collection(str(Path(folder) / "collection.anki2"))
        col.import_anki_package(ImportAnkiPackageRequest(package_path=package, options=ImportAnkiPackageOptions()))
        cards = col.find_cards("", order=True)
        sample, seen = [], set()
        for i in range(0, 40):
            if len(sample) == 4 or i >= len(cards):
                break
            # Four corners of the deck first, then whatever comes until there are four good ones.
            at = [0, len(cards) // 4, len(cards) // 2, len(cards) * 3 // 4][i] if i < 4 else i
            card = col.get_card(cards[min(at, len(cards) - 1)])
            front, back = card.question(), card.answer()
            back = re.split(r"<hr[^>]*id=[\"']?answer[\"']?[^>]*>", back, maxsplit=1)[-1]
            sides = [clean(col, front), clean(col, back)]
            if sides[1].startswith(sides[0]) and len(sides[1]) > len(sides[0]):
                sides[1] = sides[1][len(sides[0]):].strip(" -–—|·")
            if len(sides[0]) > 1 and sides[1] and sides[0] != sides[1] and sides[0] not in seen:
                seen.add(sides[0])
                sample.append(sides)
        print(json.dumps({"notes": col.note_count(), "cards": len(cards), "sample": sample}, ensure_ascii=False))
        col.close()


def tidy(text: str) -> str:
    """Leftovers that a sample should not show: direction marks, markup inside text, and Anki's own warnings."""
    text = re.sub(r"[\u2066-\u2069]|</?[a-z][^>]*>", "", text)
    return "" if "found on card. Please either" in text else re.sub(r"\s+", " ", text).strip()


def clean(col, html: str) -> str:
    html = re.sub(r"\[anki:play:\w:\d+\]|\[\[type:[^\]]+\]\]|\[sound:[^\]]+\]", " ", html)
    text = re.sub(r"\s+", " ", col._backend.html_to_text_line(text=html, preserve_media_filenames=False)).strip()
    if re.search(r"function\s*\(|=>|\{\{|document\.|var |const ", text):  # a script, not something to learn
        return ""
    return text if len(text) <= 140 else text[:139].rsplit(" ", 1)[0] + "…"


def look(url: str) -> dict:
    with tempfile.TemporaryDirectory() as folder:
        package = Path(folder) / "deck.apkg"
        try:
            request = urllib.request.Request(url, headers={"User-Agent": "deck-catalogue"})
            with urllib.request.urlopen(request, timeout=60) as reply, open(package, "wb") as out:
                while block := reply.read(1 << 16):
                    out.write(block)
                    if out.tell() > LIMIT * 2:
                        return {"error": "larger than announced"}
        except Exception as error:  # noqa: BLE001 - any network problem means: try again next time
            return {"retry": str(error)[:120]}
        try:
            p = subprocess.run([sys.executable, "-I", __file__, "--child", str(package)], capture_output=True, text=True, timeout=90, cwd=folder)
        except subprocess.TimeoutExpired:
            return {"error": "took too long"}
        if p.returncode != 0:
            return {"error": (p.stderr.strip().splitlines() or ["?"])[-1][:200]}
        return json.loads(p.stdout.splitlines()[-1])


def main():
    from build import natural  # not at the top: a child process sees nothing but Python itself and Anki

    catalog = json.loads((HERE / "decks.json").read_text())
    memory = HERE / "inside.json"
    known = json.loads(memory.read_text()) if memory.exists() else {}
    wanted = [(f["url"], f["size"]) for d in catalog["decks"] for f in d["files"] if f["size"] <= LIMIT]
    new = [] if "--offline" in sys.argv else [(u, s) for u, s in wanted if known.get(u, {}).get("size") != s]
    print(f"{len(wanted)} files, {len(new)} new", file=sys.stderr, flush=True)
    with ThreadPoolExecutor(5) as pool:
        for n, ((url, size), found) in enumerate(zip(new, pool.map(lambda x: look(x[0]), new)), 1):
            if "retry" not in found:
                known[url] = {"size": size} | found
            if n % 25 == 0:
                print(n, file=sys.stderr, flush=True)
                memory.write_text(json.dumps(known, ensure_ascii=False, indent=0, sort_keys=True) + "\n")
    known = {u: known[u] for u, _ in wanted if u in known}
    memory.write_text(json.dumps(known, ensure_ascii=False, indent=0, sort_keys=True) + "\n")

    edited = HERE / "curated.json"
    curated = json.loads(edited.read_text()) if edited.exists() else {}
    decks, dropped = [], 0
    for deck in catalog["decks"]:
        words = curated.get(deck["id"], {})
        if words.get("skip"):
            continue
        files, seen, fewest = [], set(), 1 if len(deck["files"]) >= SERIES else FEWEST_CARDS
        for f in deck["files"]:
            inside = known.get(f["url"])
            if inside and ("error" in inside or inside["cards"] < fewest):
                dropped += 1
                continue
            if inside:
                sample = [[tidy(side) for side in card] for card in inside["sample"]]
                f |= {"notes": inside["notes"], "cards": inside["cards"], "sample": [card for card in sample if all(card)]}
            names, path = words.get("files", {}), f["url"].split("/")
            f["title"] = names.get("/".join(path[-2:])) or names.get(path[-1]) or f["title"]  # the folder tells namesakes apart
            if (f["title"], f["size"]) not in seen:  # some repositories hold the same file twice
                files.append(f)
            seen.add((f["title"], f["size"]))
        if not files:
            continue
        if not any("/releases/" in f["url"] for f in files):  # those are in the order of their downloads
            files.sort(key=lambda f: natural(f["title"]))
        for f in files[SAMPLES:]:
            f.pop("sample", None)
        text = " ".join(" ".join(s) for f in files for s in f.get("sample", []))
        for category, language, letters in SCRIPTS:
            if len(re.findall(letters, text)) > 12:
                if deck["category"] == "Other":
                    deck["category"] = category
                if language not in deck["languages"]:
                    deck["languages"].append(language)
                break
        decks.append(deck | {k: words[k] for k in ("title", "about", "category", "languages") if words.get(k)} | {"files": files})
    catalog["decks"] = decks
    (HERE / "decks.json").write_text(json.dumps(catalog, ensure_ascii=False, indent=1) + "\n")
    print(f"{len(decks)} decks left, {dropped} files dropped")


if __name__ == "__main__":
    child(sys.argv[2]) if sys.argv[1:2] == ["--child"] else main()

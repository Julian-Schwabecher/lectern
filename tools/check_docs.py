#!/usr/bin/env python3
"""Check the built site: links, anchors, ids and images on every page, the sitemap, and the search ranking.

    python3 tools/build_docs.py && python3 tools/check_docs.py

Exits 1 and lists every problem when something is wrong. The search part runs
docs/guide/docs.js in Node (skipped with a warning when node is not installed).
It does not need a browser. Page widths on a phone are a browser check; see docs/guide/README.md.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urldefrag, urlparse

ROOT = Path(__file__).resolve().parents[1]
DOCS = ROOT / "docs"
GUIDE = DOCS / "guide"
SITE = "https://julian-schwabecher.github.io/lectern/"

# The page that must come first for each search. The right page is the one a reader wants,
# not just the one that mentions the word most often.
SEARCH_FIRST = {
    "settings": "settings.html",
    "privacy": "privacy.html",
    "models": "models.html",
    "transcript json": "json.html",
    "otter": "import.html",
    "canvas token": "classes.html",
    "airpods": "recording.html",
    "smart glasses": "recording.html",
    "lid": "recording.html",
    "wrong class": "classes.html",
    "storage": "models.html",
    "german": "models.html",
    "open anyway": "install.html",
    "won't open": "install.html",
    "can't open": "install.html",
    "malware": "install.html",
    "app blocked": "install.html",
    "unidentified developer": "install.html",
    "shortcut": "recording.html",
    "crash": "troubleshooting.html",
    "uninstall": "uninstall.html",
    "8gb": "models.html",
    "flashcards": "transcripts.html",
    "timetables": "schedule.html",
}
# Words that only occur inside link targets or file names must not match anything.
SEARCH_EMPTY = ["html", "arxiv"]


class Page(HTMLParser):
    def __init__(self, guide: bool) -> None:
        super().__init__()
        self.guide = guide  # the rules for tables and code hold for the pages build_docs.py writes
        self.ids: list[str] = []
        self.links: list[tuple[str, str]] = []  # (attribute, url)
        self.problems: list[str] = []
        self.stack: list[tuple[str, dict]] = []

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if "id" in a:
            self.ids.append(a["id"])
        if tag in ("a", "link") and a.get("href") is not None:
            self.links.append(("href", a["href"]))
        if tag in ("img", "script", "source") and a.get("src"):
            self.links.append(("src", a["src"]))
        if tag == "meta" and (a.get("property") or a.get("name")) in ("og:image", "twitter:image"):
            self.links.append(("content", a.get("content") or ""))
        if tag == "img" and "alt" not in a:
            self.problems.append("img without alt: " + str(a.get("src")))
        if not self.guide:
            return
        if tag == "pre" and a.get("tabindex") != "0":
            self.problems.append("pre without tabindex=0")
        if tag == "th" and a.get("scope") != "col":
            self.problems.append("th without scope=col")
        if tag == "table" and not any(t == "div" and "table-wrap" in (x.get("class") or "") for t, x in self.stack):
            self.problems.append("table outside .table-wrap")
        if tag not in ("meta", "link", "img", "br", "hr", "input", "source"):
            self.stack.append((tag, a))

    def handle_endtag(self, tag):
        for i in range(len(self.stack) - 1, -1, -1):
            if self.stack[i][0] == tag:
                del self.stack[i:]
                break


def parse(path: Path) -> Page:
    p = Page(guide=GUIDE in path.resolve().parents)
    p.feed(path.read_text(encoding="utf-8"))
    return p


def local_target(source: Path, url: str) -> Path | None:
    """The file a link points to inside docs/, or None for an outside link."""
    if url.startswith(SITE):
        target = DOCS / unquote(urlparse(url).path[len("/lectern/") :])
    elif re.match(r"^[a-z][a-z0-9+.-]*:", url) or url.startswith("//"):
        return None
    else:
        base = source.parent
        path = unquote(urlparse(url).path)
        target = (base / path) if path else source
    target = target.resolve()
    if target.is_dir():
        target = target / "index.html"
    return target


def is_there(target: Path) -> bool:
    """Whether the file exists under exactly this name. A Mac's disk ignores upper and lower case, GitHub Pages does not."""
    return target.exists() and all(t.name in os.listdir(t.parent) for t in (target, *target.parents) if ROOT in t.parents)


def check_pages(problems: list[str]) -> dict[Path, Page]:
    pages: dict[Path, Page] = {}
    files = [DOCS / "index.html", DOCS / "404.html"] + sorted(GUIDE.glob("*.html")) + sorted((DOCS / "releases").glob("*.html"))
    for f in files:
        pages[f.resolve()] = parse(f)

    def ids_of(target: Path) -> list[str] | None:
        if target in pages:
            return pages[target].ids
        if target.suffix == ".html" and target.is_file():
            pages[target] = parse(target)
            return pages[target].ids
        return None

    for f in files:
        page = pages[f.resolve()]
        rel = f.relative_to(ROOT)
        for p in page.problems:
            problems.append(f"{rel}: {p}")
        dupes = {i for i in page.ids if page.ids.count(i) > 1}
        if dupes:
            problems.append(f"{rel}: duplicate ids {sorted(dupes)}")
        for attr, url in page.links:
            if not url or url.startswith(("mailto:", "javascript:")):
                continue
            if url == "../":
                problems.append(f"{rel}: href '../' shows a directory listing from file://")
            target = local_target(f, url)
            if target is None:
                continue
            frag = unquote(urldefrag(url)[1])
            if not is_there(target):
                problems.append(f"{rel}: {attr} {url} points to a missing file")
                continue
            if frag:
                ids = ids_of(target)
                if ids is not None and frag not in ids:
                    problems.append(f"{rel}: {url} points to a missing anchor #{frag}")
    return pages


def check_outside(problems: list[str], pages: dict[Path, Page]) -> int:
    """Links from the README and GUIDE.md into the guide must still land."""
    checked = 0
    for source in (ROOT / "README.md", DOCS / "GUIDE.md"):
        if not source.is_file():
            continue
        text = source.read_text(encoding="utf-8")
        for m in re.finditer(r"(?:href=\"|\]\()([^\")\s]+)", text):
            url = m.group(1)
            target = local_target(source, url)
            if target is None or GUIDE not in target.parents and target != GUIDE.resolve():
                continue
            checked += 1
            rel = source.relative_to(ROOT)
            if not is_there(target):
                problems.append(f"{rel}: {url} points to a missing file")
                continue
            frag = unquote(urldefrag(url)[1])
            if frag and target in pages and frag not in pages[target].ids:
                problems.append(f"{rel}: {url} points to a missing anchor #{frag}")
    return checked


def check_sitemap(problems: list[str]) -> None:
    path = DOCS / "sitemap.xml"
    if not path.is_file():
        problems.append("docs/sitemap.xml is missing")
        return
    urls = re.findall(r"<loc>([^<]+)</loc>", path.read_text(encoding="utf-8"))
    for u in urls:
        t = local_target(path, u)
        if t is None or not is_there(t):
            problems.append(f"sitemap.xml: {u} is not a file in docs/")
    want = [SITE, SITE + "guide/", SITE + "releases/"] + [SITE + "guide/" + f.name for f in GUIDE.glob("*.html") if f.name != "index.html"]
    for u in want:
        if u not in urls:
            problems.append(f"sitemap.xml: {u} is missing")


SEARCH_JS = r"""
const fs = require("fs"), vm = require("vm");
const guide = process.argv[1];
const docs = require(guide + "/docs.js");
global.window = {};
vm.runInThisContext(fs.readFileSync(guide + "/search.js", "utf8"));
const data = window.LECTERN_DOCS_SEARCH;
const queries = JSON.parse(process.argv[2]);
const out = {};
for (const q of queries) {
  const r = docs.search(data, q);
  out[q] = r.hits.slice(0, 5).map(h => h.row.file + "#" + h.row.anchor);
}
// "lid" must not match "slide": every hit has a word that starts with "lid".
const lid = docs.search(data, "lid").hits.filter(h => !h.row.bw.concat(h.row.hw, h.row.tw, h.row.pw).some(w => w.indexOf("lid") === 0));
out["__lid_false_hits"] = lid.length;
out["__sections"] = data.sections.map(s => [data.pages[s[0]][0], s[2]]);
console.log(JSON.stringify(out));
"""


def check_search(problems: list[str], pages: dict[Path, Page]) -> str:
    """Adds to the problems, and gives what the last line says about the search."""
    node = shutil.which("node")
    if not node:
        print("warning: node not found, search ranking not checked", file=sys.stderr)
        return "search not checked"
    queries = list(SEARCH_FIRST) + SEARCH_EMPTY
    run = subprocess.run(
        [node, "-e", SEARCH_JS, str(GUIDE), json.dumps(queries)], capture_output=True, text=True, timeout=60
    )
    if run.returncode != 0:
        problems.append("search check failed to run: " + run.stderr.strip()[:300])
        return "search not checked"
    out = json.loads(run.stdout)
    for q, want in SEARCH_FIRST.items():
        hits = out[q]
        got = hits[0].split("#")[0] if hits else None
        if got != want:
            problems.append(f"search {q!r}: first result is {got}, want {want} (top: {hits[:3]})")
    for q in SEARCH_EMPTY:
        if out[q]:
            problems.append(f"search {q!r} should find nothing but found {out[q][:3]}")
    if out["__lid_false_hits"]:
        problems.append(f"search 'lid' matches {out['__lid_false_hits']} sections that have no word starting with 'lid'")
    for file, anchor in out["__sections"]:
        if not anchor:
            continue
        ids = pages.get((GUIDE / file).resolve())
        if ids is not None and anchor not in ids.ids:
            problems.append(f"search index: {file}#{anchor} is not an id on that page")
    return f"{len(SEARCH_FIRST)} searches ranked first and {len(SEARCH_EMPTY)} empty"


def main() -> int:
    problems: list[str] = []
    pages = check_pages(problems)
    outside = check_outside(problems, pages)
    check_sitemap(problems)
    search = check_search(problems, pages)
    if problems:
        print(f"{len(problems)} problem(s):", file=sys.stderr)
        for p in problems:
            print("  " + p, file=sys.stderr)
        return 1
    n = sum(len(p.links) for p in pages.values())
    print(f"ok: {len(pages)} pages, {n} links, {outside} links into the guide from the README and GUIDE.md, sitemap, {search}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

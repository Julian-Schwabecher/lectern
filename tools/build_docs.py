#!/usr/bin/env python3
"""Build the Lectern documentation frame.

Section sources live in docs/guide/sections/*.md. This script wraps each
source in the shared HTML shell and writes docs/guide/*.html, search.js,
and search.json. GitHub Pages serves docs/ as the site root, so the docs
home is /guide/.

Rebuild after editing a section, the overview copy in this file, docs.css,
or docs.js:

    python3 tools/build_docs.py

Open docs/guide/index.html, or serve the docs folder:

    python3 -m http.server --directory docs 8000
    # then http://127.0.0.1:8000/guide/
"""
from __future__ import annotations

import html
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "docs" / "guide"
SECTIONS = OUT / "sections"

PAGES = [
    {
        "slug": "install",
        "title": "Install",
        "group": "Start",
        "kind": "Tutorial",
        "blurb": "Download Lectern on an Apple Silicon Mac, answer two questions, and record.",
    },
    {
        "slug": "first-recording",
        "title": "First recording",
        "group": "Start",
        "kind": "Tutorial",
        "blurb": "Record one short lecture from the menu bar and read the draft.",
    },
    {
        "slug": "recording",
        "title": "Recording",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Capture a lecture from the menu bar, system audio, a dropped file, or the terminal.",
    },
    {
        "slug": "classes",
        "title": "Classes and word lists",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Name a class, keep its word list, and let Lectern file lectures into the right course.",
    },
    {
        "slug": "schedule",
        "title": "Schedule and reminders",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Give Lectern a timetable so it can name lectures and remind you to record.",
    },
    {
        "slug": "import",
        "title": "Import recordings",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Bring lectures over from Otter and the other transcription apps.",
    },
    {
        "slug": "transcripts",
        "title": "Transcripts",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Read, search, copy, and find the files Lectern writes for each lecture.",
    },
    {
        "slug": "pipeline",
        "title": "How transcription works",
        "group": "Understand",
        "kind": "Explanation",
        "blurb": "Follow a recording from the live draft to the overnight accurate pass.",
    },
    {
        "slug": "privacy",
        "title": "Privacy",
        "group": "Understand",
        "kind": "Explanation",
        "blurb": "See what stays on the Mac, and which optional extras send data elsewhere.",
    },
    {
        "slug": "accuracy",
        "title": "Accuracy",
        "group": "Understand",
        "kind": "Explanation",
        "blurb": "How Lectern measures transcription quality, and the scores already recorded.",
    },
    {
        "slug": "models",
        "title": "Models",
        "group": "Understand",
        "kind": "Explanation",
        "blurb": "Which models Lectern uses for the draft and the accurate pass, and how to change them.",
    },
    {
        "slug": "settings",
        "title": "Settings",
        "group": "Reference",
        "kind": "Reference",
        "blurb": "Every setting: where it is in the app, what it does, and its default.",
    },
    {
        "slug": "json",
        "title": "Transcript JSON",
        "group": "Reference",
        "kind": "Reference",
        "blurb": "The JSON file other tools should read for each lecture.",
    },
    {
        "slug": "format",
        "title": "Transcript format",
        "group": "Reference",
        "kind": "Reference",
        "blurb": "The short contract for schema_version 1.",
    },
    {
        "slug": "troubleshooting",
        "title": "Troubleshooting",
        "group": "Reference",
        "kind": "How-to",
        "blurb": "What to check when recording, transcription, or sorting stops.",
    },
    {
        "slug": "uninstall",
        "title": "Uninstall",
        "group": "Reference",
        "kind": "How-to",
        "blurb": "Remove the app and agents. Recordings stay where you put them.",
    },
    {
        "slug": "platforms",
        "title": "iPhone and iPad",
        "group": "Reference",
        "kind": "Explanation",
        "blurb": "Lectern is Mac only for now; copy a file from another device into the Inbox.",
    },
]

GROUPS = [
    ("Start", "Install Lectern and make the first recording."),
    ("Use", "Record, file classes, follow the timetable, import old lectures, and read transcripts."),
    ("Understand", "How transcription works, what stays private, how accuracy is measured, and which models run."),
    ("Reference", "Settings, transcript files, troubleshooting, uninstall, and device support."),
]

# Old GUIDE.md anchors that should keep landing on the matching docs page.
LEGACY_ANCHORS = {
    "install-once-on-the-mac": "install.html",
    "if-something-stops-the-watchdog": "troubleshooting.html",
    "lecternapp-dock-and-menu-bar": "recording.html",
    "the-transcript-json": "json.html",
    "fast-draft-now-accurate-version-overnight": "pipeline.html",
    "measuring-accuracy": "accuracy.html",
    "classes-and-custom-vocabulary": "classes.html",
    "importing-old-recordings-otter-and-other-apps": "import.html",
    "not-supported-for-now-iphone-and-ipad": "platforms.html",
    "record-reminder": "schedule.html",
}


def slugify(text: str) -> str:
    text = re.sub(r"<[^>]+>", "", text)
    text = html.unescape(text).strip().lower()
    text = re.sub(r"[^\w\s-]", "", text, flags=re.U)
    text = re.sub(r"[\s_]+", "-", text)
    return text.strip("-")


INLINE_CODE = re.compile(r"`([^`]+)`")
LINK = re.compile(r"\[([^\]]+)\]\(([^)]+)\)")
BOLD = re.compile(r"\*\*([^*]+)\*\*")
ITAL = re.compile(r"(?<!\*)\*([^*]+)\*(?!\*)")


def rewrite_href(href: str, anchors: dict[str, str], local: set[str] | None = None) -> str:
    if href.startswith(("http://", "https://", "mailto:")):
        return href
    if href.startswith("#"):
        key = href[1:]
        if local and key in local:
            return href
        return anchors.get(key, href)
    if href.startswith("GUIDE.md#"):
        return anchors.get(href.split("#", 1)[1], "index.html")
    if href in {"GUIDE.md", "../GUIDE.md"}:
        return "../GUIDE.md"
    if href in {"FORMAT.md", "../FORMAT.md"}:
        return "format.html"
    if href in {"../README.md", "README.md"}:
        return "https://github.com/Julian-Schwabecher/lectern/blob/main/README.md"
    if href.startswith("../examples/"):
        return "https://github.com/Julian-Schwabecher/lectern/tree/main/" + href[3:]
    if href.startswith("examples/"):
        return "https://github.com/Julian-Schwabecher/lectern/tree/main/" + href
    if href.startswith("images/"):
        return "../" + href
    if href.startswith("../images/"):
        return href
    if href.startswith("schema/"):
        return "../" + href
    if href.startswith("../schema/"):
        return href
    if href.startswith("guide/"):
        return href[len("guide/") :]
    if href.startswith("sections/"):
        return href
    return href


def render_inline(text: str, anchors: dict[str, str], local: set[str] | None = None) -> str:
    codes: list[str] = []

    def keep_code(m: re.Match[str]) -> str:
        codes.append(m.group(1))
        return f"@@CODE{len(codes) - 1}@@"

    text = INLINE_CODE.sub(keep_code, text)
    text = html.escape(text)

    def link(m: re.Match[str]) -> str:
        label = render_inline_after_escape(m.group(1), anchors, local)
        href = html.escape(rewrite_href(html.unescape(m.group(2)), anchors, local), quote=True)
        extra = ' rel="noopener noreferrer"' if href.startswith("http") else ""
        return f'<a href="{href}"{extra}>{label}</a>'

    text = LINK.sub(link, text)
    text = BOLD.sub(r"<strong>\1</strong>", text)
    text = ITAL.sub(r"<em>\1</em>", text)
    for i, code in enumerate(codes):
        text = text.replace(f"@@CODE{i}@@", f"<code>{html.escape(code)}</code>")
    return text


def render_inline_after_escape(text: str, anchors: dict[str, str], local: set[str] | None = None) -> str:
    return render_inline(html.unescape(text), anchors, local)


def parse_table(lines: list[str], i: int, anchors: dict[str, str], local: set[str] | None = None) -> tuple[str, int]:
    rows = []
    while i < len(lines) and lines[i].strip().startswith("|"):
        rows.append(lines[i].strip())
        i += 1
    if len(rows) < 2:
        return "<p>" + render_inline(rows[0], anchors, local) + "</p>", i

    def cells(row: str) -> list[str]:
        return [c.strip() for c in row.strip("|").split("|")]

    head = cells(rows[0])
    body = [cells(r) for r in rows[2:]]
    # Too wide for a phone: three or more columns with sentences in one, or a long path. There
    # docs.css puts a row's cells under each other, with the column's name in front.
    shown = [LINK.sub(r"\1", c) for row in body for c in row]
    stack = (len(head) > 2 and any(len(c) > 60 for c in shown)) or any(len(w) > 40 for c in shown for w in c.split())
    out = [f'<div class="table"><table{' class="stack"' if stack else ""}><thead><tr>']
    out += [f"<th>{render_inline(c, anchors, local)}</th>" for c in head]
    out.append("</tr></thead><tbody>")
    for row in body:
        out.append("<tr>")
        for n, c in enumerate(row):
            name = f' data-column="{html.escape(head[n])}"' if stack and 0 < n < len(head) else ""
            out.append(f"<td{name}>{render_inline(c, anchors, local)}</td>")
        out.append("</tr>")
    out.append("</tbody></table></div>")
    return "".join(out), i


def list_item_text(line: str) -> tuple[int, str, str, int]:
    m = re.match(r"^(\s*)([-*]|\d+\.)\s+(.*)$", line)
    if not m:
        raise ValueError(line)
    indent = len(m.group(1).replace("\t", "    "))
    marker = m.group(2)
    kind = "ol" if marker[0].isdigit() else "ul"
    start = int(marker[:-1]) if kind == "ol" else 1
    return indent, kind, m.group(3), start


def parse_list(lines: list[str], i: int, anchors: dict[str, str], local: set[str] | None = None) -> tuple[str, int]:
    items: list[tuple[int, str, str, int]] = []
    while i < len(lines):
        raw = lines[i]
        if not raw.strip():
            if i + 1 < len(lines) and re.match(r"^\s*([-*]|\d+\.)\s+", lines[i + 1]):
                i += 1
                continue
            break
        if re.match(r"^\s*([-*]|\d+\.)\s+", raw):
            items.append(list_item_text(raw))
            i += 1
            continue
        if items and (raw.startswith("  ") or raw.startswith("\t")):
            indent, kind, text, start_n = items[-1]
            items[-1] = (indent, kind, text + " " + raw.strip(), start_n)
            i += 1
            continue
        break
    if not items:
        return "", i

    def build(start: int, indent: int) -> tuple[str, int]:
        kind = items[start][1]
        open_tag = f'<ol start="{items[start][3]}">' if kind == "ol" and items[start][3] != 1 else f"<{kind}>"
        html_out = [open_tag]
        i = start
        while i < len(items) and items[i][0] >= indent:
            if items[i][0] > indent:
                nested, i = build(i, items[i][0])
                html_out[-1] = html_out[-1][:-5] + nested + "</li>"
                continue
            html_out.append(f"<li>{render_inline(items[i][2], anchors, local)}</li>")
            i += 1
        html_out.append(f"</{kind}>")
        return "".join(html_out), i

    rendered, _ = build(0, items[0][0])
    return rendered, i


def unique_id(text: str, used: set[str]) -> str:
    base = slugify(text) or "section"
    hid = base
    n = 2
    while hid in used:
        hid = f"{base}-{n}"
        n += 1
    used.add(hid)
    return hid


def heading_ids(md: str) -> list[tuple[int, str, str]]:
    used: set[str] = set()
    found: list[tuple[int, str, str]] = []
    for line in md.replace("\r\n", "\n").split("\n"):
        if re.match(r"^#{1,4} ", line):
            level = len(line) - len(line.lstrip("#"))
            text = line[level + 1 :].strip()
            if level == 1:
                continue
            found.append((level, unique_id(text, used), text))
    return found


def render_markdown(md: str, anchors: dict[str, str]) -> tuple[str, list[tuple[int, str, str]]]:
    lines = md.replace("\r\n", "\n").split("\n")
    out: list[str] = []
    toc: list[tuple[int, str, str]] = []
    planned = heading_ids(md)
    local = {hid for _level, hid, _text in planned}
    heading_i = 0
    i = 0
    para: list[str] = []

    def flush_para() -> None:
        if para:
            out.append("<p>" + render_inline(" ".join(para), anchors, local) + "</p>")
            para.clear()

    while i < len(lines):
        line = lines[i]
        if line.startswith("```"):
            flush_para()
            lang = line[3:].strip()
            i += 1
            block = []
            while i < len(lines) and not lines[i].startswith("```"):
                block.append(lines[i])
                i += 1
            i += 1
            cls = f' class="language-{html.escape(lang)}"' if lang else ""
            out.append(f"<pre><code{cls}>{html.escape(chr(10).join(block))}</code></pre>")
            continue
        if line.strip().startswith("<!--"):
            flush_para()
            block = [line]
            i += 1
            while i < len(lines) and "-->" not in block[-1]:
                block.append(lines[i])
                i += 1
            # Writer comments stay in the Markdown source and are omitted from HTML.
            continue
        if line.strip().startswith(">"):
            flush_para()
            quote = []
            while i < len(lines) and lines[i].strip().startswith(">"):
                quote.append(re.sub(r"^>\s?", "", lines[i].strip()))
                i += 1
            text = " ".join(part for part in quote if part)
            cls = "stub" if "waiting to be written" in text.lower() else "note"
            out.append(f'<p class="{cls}">{render_inline(text, anchors, local)}</p>')
            continue
        if line.strip().startswith("<"):
            flush_para()
            block = [line]
            i += 1
            while i < len(lines) and lines[i].strip() and not lines[i].startswith("#"):
                block.append(lines[i])
                i += 1
            html_block = "\n".join(block)
            html_block = html_block.replace('src="images/', 'src="../images/')
            out.append(html_block)
            continue
        if re.match(r"^#{1,4} ", line):
            flush_para()
            level = len(line) - len(line.lstrip("#"))
            text = line[level + 1 :].strip()
            if level == 1:
                out.append(f"<h1>{render_inline(text, anchors, local)}</h1>")
            else:
                _lvl, hid, _text = planned[heading_i]
                heading_i += 1
                toc.append((level, hid, text))
                out.append(f'<h{level} id="{html.escape(hid)}">{render_inline(text, anchors, local)}</h{level}>')
            i += 1
            continue
        if line.strip().startswith("|") and i + 1 < len(lines) and re.search(r"\|?\s*-{3,}", lines[i + 1]):
            flush_para()
            table, i = parse_table(lines, i, anchors, local)
            out.append(table)
            continue
        if re.match(r"^\s*([-*]|\d+\.)\s+", line):
            flush_para()
            rendered, i = parse_list(lines, i, anchors, local)
            out.append(rendered)
            continue
        if not line.strip():
            flush_para()
            i += 1
            continue
        para.append(line.strip())
        i += 1
    flush_para()
    return "\n".join(out), toc


def collect_anchors(pages_md: dict[str, str]) -> dict[str, str]:
    anchors: dict[str, str] = {}
    for slug, md in pages_md.items():
        href = "index.html" if slug == "index" else f"{slug}.html"
        for _level, hid, _text in heading_ids(md):
            anchors.setdefault(hid, f"{href}#{hid}")
        anchors[slug] = href
    for key, href in LEGACY_ANCHORS.items():
        anchors.setdefault(key, href)
    return anchors


def nav_html(current: str) -> str:
    groups: dict[str, list[dict]] = {}
    for page in PAGES:
        groups.setdefault(page["group"], []).append(page)
    parts = [
        '<p class="side-label">Docs</p>',
        f'<a href="index.html"{" aria-current=\"page\"" if current == "index" else ""}>Overview</a>',
    ]
    for group, pages in groups.items():
        parts.append(f'<p class="side-label">{html.escape(group)}</p>')
        for page in pages:
            cur = ' aria-current="page"' if current == page["slug"] else ""
            parts.append(f'<a href="{page["slug"]}.html"{cur}>{html.escape(page["title"])}</a>')
    return "\n".join(parts)


def toc_links(toc: list[tuple[int, str, str]]) -> str:
    items = [t for t in toc if t[0] in (2, 3)]
    links = []
    for level, hid, text in items:
        cls = ' class="sub"' if level == 3 else ""
        name = re.sub(r"`([^`]+)`", r"<code>\1</code>", html.escape(text))
        links.append(f'<a{cls} href="#{html.escape(hid)}">{name}</a>')
    return "\n".join(links)


def toc_html(toc: list[tuple[int, str, str]]) -> str:
    links = toc_links(toc)
    if not links:
        return ""
    return "<p class=\"side-label\">On this page</p>\n" + links


def toc_inline(toc: list[tuple[int, str, str]]) -> str:
    links = toc_links(toc)
    if not links:
        return ""
    return (
        '<details class="toc-inline">'
        "<summary>On this page</summary>"
        f"{links}"
        "</details>"
    )


def pager_html(prev: dict | None, nxt: dict | None) -> str:
    parts = ['<nav class="pager" aria-label="Previous and next">']
    if prev:
        href = "index.html" if prev["slug"] == "index" else f'{prev["slug"]}.html'
        parts.append(f'<a href="{href}"><span>Previous</span>{html.escape(prev["title"])}</a>')
    else:
        parts.append("<span></span>")
    if nxt:
        href = "index.html" if nxt["slug"] == "index" else f'{nxt["slug"]}.html'
        parts.append(f'<a class="next" href="{href}"><span>Next</span>{html.escape(nxt["title"])}</a>')
    parts.append("</nav>")
    return "".join(parts)


def shell(
    title: str,
    current: str,
    body: str,
    toc: str,
    prev: dict | None,
    nxt: dict | None,
    description: str,
) -> str:
    canonical = "https://julian-schwabecher.github.io/lectern/guide/"
    if current != "index":
        canonical += f"{current}.html"
    pager = pager_html(prev, nxt) if prev or nxt else ""
    source = ""
    if current != "index":
        source = (
            f"<!-- Shared frame. Section source: sections/{current}.md. "
            "Rebuild with python3 tools/build_docs.py -->\n"
        )
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(title)} · Lectern</title>
<meta name="description" content="{html.escape(description)}">
<link rel="canonical" href="{canonical}">
<link rel="icon" href="../images/icon-256.png">
<link rel="stylesheet" href="docs.css">
</head>
<body>
{source}<a class="skip" href="#main">Skip to content</a>
<header class="top">
  <button class="menu-btn" id="menu" type="button" aria-expanded="false" aria-controls="side">Menu</button>
  <a class="brand" href="../"><img src="../images/icon-256.png" width="26" height="26" alt=""><span>Lectern</span></a>
  <nav aria-label="Site">
    <a href="../">Website</a>
    <a href="index.html"{' aria-current="page"' if current == "index" else ""}>Docs</a>
    <a href="https://github.com/Julian-Schwabecher/lectern">GitHub</a>
  </nav>
  <div class="search">
    <input id="q" type="search" placeholder="Search" aria-label="Search the docs" autocomplete="off">
  </div>
</header>
<div class="results" id="results" hidden></div>
<div class="shell">
  <aside class="side" id="side">{nav_html(current)}</aside>
  <main class="main" id="main">
    {body}
    {pager}
  </main>
  <aside class="toc" aria-label="On this page">{toc}</aside>
</div>
<footer class="foot">
  <p>Lectern documentation</p>
  <p><a href="../">Website</a> · <a href="https://github.com/Julian-Schwabecher/lectern">GitHub</a></p>
</footer>
<script src="search.js"></script>
<script src="docs.js"></script>
</body>
</html>
"""


def home_body() -> tuple[str, list[tuple[int, str, str]]]:
    groups: dict[str, list[dict]] = {}
    for page in PAGES:
        groups.setdefault(page["group"], []).append(page)
    toc: list[tuple[int, str, str]] = []
    parts = [
        '<p class="kicker">Documentation</p>',
        "<h1>Lectern docs</h1>",
        '<p class="lede">Install Lectern, record a lecture, and find every setting. The pages follow the job you are doing: start, use, understand, then look something up.</p>',
        '<p class="note">Mac only, for now. Many schools require the instructor\'s permission to record a class. Check the rules before you record.</p>',
        '<ol class="path">',
        '<li><a href="install.html">Install</a></li>',
        '<li><a href="first-recording.html">First recording</a></li>',
        '<li><a href="recording.html">Recording</a></li>',
        "</ol>",
    ]
    for group, intro in GROUPS:
        hid = slugify(group)
        toc.append((2, hid, group))
        parts.append(f'<section class="section-block" id="{html.escape(hid)}">')
        parts.append(f"<h2>{html.escape(group)}</h2>")
        parts.append(f"<p>{html.escape(intro)}</p>")
        parts.append('<div class="cards">')
        for page in groups[group]:
            parts.append(
                f'<a class="card" href="{page["slug"]}.html"><small>{html.escape(page["kind"])}</small>'
                f'<b>{html.escape(page["title"])}</b><span>{html.escape(page["blurb"])}</span></a>'
            )
        parts.append("</div></section>")
    return "\n".join(parts), toc


def plain_text(md: str) -> str:
    """The words on the page, for the search. Commands and names (`MEETINGS_DIR`, `<name>.json`)
    stay as they are written, because that is how people type them."""
    text = re.sub(r"<!--.*?-->", " ", md, flags=re.S)
    text = re.sub(r"^\s*(?:```.*|</?(?:p|img|div)\b.*)$", " ", text, flags=re.M)
    text = LINK.sub(r"\1", text)
    text = re.sub(r"^\s*(?:#{1,4}|>|[-*]|\d+\.)\s|\*\*|[`|]", " ", text, flags=re.M)
    return re.sub(r"\s+", " ", text).strip()


def read_section(page: dict) -> str:
    path = SECTIONS / f"{page['slug']}.md"
    if not path.is_file():
        raise SystemExit(f"missing section source: {path.relative_to(ROOT)}")
    md = path.read_text()
    if not re.search(rf"^# {re.escape(page['title'])}\s*$", md, re.M):
        raise SystemExit(f"{path.relative_to(ROOT)} must start with '# {page['title']}'")
    return md


def page_article(page: dict, md: str, anchors: dict[str, str]) -> tuple[str, list[tuple[int, str, str]]]:
    article, toc = render_markdown(md, anchors)
    if not re.search(r"<h1[\s>]", article):
        article = f"<h1 id=\"{html.escape(page['slug'])}\">{html.escape(page['title'])}</h1>\n" + article
    # Keep the page title, then the purpose sentence, then the rest.
    purpose = ""
    match = re.search(r"(<h1\b[^>]*>.*?</h1>)\s*(<p>.*?</p>)", article, re.S)
    if match:
        purpose = match.group(2).replace("<p>", '<p class="lede">', 1)
        article = article[: match.start()] + match.group(1) + "\n" + purpose + article[match.end() :]
    inline = toc_inline(toc)
    if inline:
        if '<p class="stub">' in article:
            article = article.replace('<p class="stub">', inline + '\n<p class="stub">', 1)
        elif '<p class="lede">' in article:
            article = re.sub(
                r'(<p class="lede">.*?</p>)',
                r"\1\n" + inline,
                article,
                count=1,
                flags=re.S,
            )
        else:
            article = inline + "\n" + article
    kicker = " · ".join(dict.fromkeys([page["group"], page["kind"]]))  # not "Reference · Reference"
    body = (
        f'<p class="kicker">{html.escape(kicker)}</p>\n'
        f'<div class="article">\n{article}\n</div>'
    )
    return body, toc


def search_payload(entries: list[dict]) -> str:
    return "window.LECTERN_DOCS_SEARCH = " + json.dumps(entries, indent=2) + ";\n"


def main() -> None:
    pages_md = {page["slug"]: read_section(page) for page in PAGES}
    anchors = collect_anchors(pages_md)
    OUT.mkdir(parents=True, exist_ok=True)

    home, home_toc = home_body()
    inline = toc_inline(home_toc)
    home_html = home.replace("</ol>", "</ol>\n" + inline, 1) if inline else home
    (OUT / "index.html").write_text(
        shell(
            "Documentation",
            "index",
            home_html,
            toc_html(home_toc),
            None,
            {"slug": "install", "title": "Install"},
            "Lectern documentation: install, record, transcripts, models, and settings.",
        )
    )

    search = [{
        "title": "Documentation",
        "href": "index.html",
        "blurb": "Install, record, transcripts, models, and settings.",
        "h": "",
        "q": "documentation overview start use understand reference install record transcripts models settings lectern",
    }]

    for i, page in enumerate(PAGES):
        md = pages_md[page["slug"]]
        body, toc = page_article(page, md, anchors)
        prev = {"slug": "index", "title": "Overview"} if i == 0 else PAGES[i - 1]
        nxt = PAGES[i + 1] if i + 1 < len(PAGES) else None
        (OUT / f"{page['slug']}.html").write_text(
            shell(page["title"], page["slug"], body, toc_html(toc), prev, nxt, page["blurb"])
        )
        headings = " ".join(text for _level, _hid, text in toc)
        search.append({
            "title": page["title"],
            "href": f"{page['slug']}.html",
            "blurb": page["blurb"],
            "h": plain_text(headings).lower(),
            "q": (page["title"] + " " + page["group"] + " " + page["blurb"] + " " + headings + " " + plain_text(md)).lower(),
        })

    (OUT / "search.json").write_text(json.dumps(search, indent=2) + "\n")
    (OUT / "search.js").write_text(search_payload(search))
    print(f"wrote {len(PAGES) + 1} pages to {OUT}")


if __name__ == "__main__":
    main()

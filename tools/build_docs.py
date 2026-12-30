#!/usr/bin/env python3
"""Build the Lectern documentation frame.

Section sources live in docs/guide/sections/*.md. This script wraps each
source in the shared HTML shell and writes docs/guide/*.html and search.js
(the search index, one entry per section), plus docs/404.html and
docs/sitemap.xml. GitHub Pages serves docs/ as the site root, so the docs
home is /guide/.

Rebuild after editing a section or the overview copy in this file. docs.css
and docs.js are linked as they are and need no rebuild. Works on the Python 3.9
that ships with macOS.

    python3 tools/build_docs.py

Open docs/guide/index.html, or serve the docs folder:

    python3 -m http.server --directory docs 8000
    # then http://127.0.0.1:8000/guide/

tools/check_docs.py checks the result: links, anchors, the sitemap and the
search ranking.
"""
from __future__ import annotations

import html
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DOCS = ROOT / "docs"
OUT = DOCS / "guide"
SECTIONS = OUT / "sections"

SITE = "https://julian-schwabecher.github.io/lectern/"
REPO = "https://github.com/Julian-Schwabecher/lectern"
DOWNLOAD = "../index.html#install"  # the download, next to the steps for opening it the first time
ISSUES = REPO + "/issues"
OG_IMAGE = SITE + "images/og-card.png"  # 1200x630
OG_ALT = "Lectern, a lecture recorder and transcriber for the Mac"
THEME_LIGHT = "#fbf8f1"
THEME_DARK = "#0a0d16"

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
        "slug": "study-tools",
        "title": "Study tools",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Hand a class's lectures to Gemini Notebook, ChatGPT, or Claude in one file.",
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
        "blurb": "Lectern itself runs on a Mac. How a recording from another device gets there, and what was removed.",
    },
    {
        "slug": "windows",
        "title": "Windows",
        "group": "Reference",
        "kind": "How-to",
        "blurb": "A test version for Windows 10 and 11: what it does, how to install it, and what it leaves out.",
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
    if href == "../":
        return "../index.html"  # a folder link shows a directory listing from file://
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


def strip_links(text: str) -> str:
    """Markdown with each link reduced to its label (headings in lists of links)."""
    return LINK.sub(r"\1", text)


def plain_inline(text: str) -> str:
    """Text as a reader sees it: no link targets, no code ticks, no emphasis marks."""
    text = strip_links(text)
    text = INLINE_CODE.sub(r"\1", text)
    text = BOLD.sub(r"\1", text)
    text = ITAL.sub(r"\1", text)
    return text


HEADING_ID = re.compile(r"\s*\{#([A-Za-z0-9_-]+)\}\s*$")


def split_heading(text: str) -> tuple[str, str | None]:
    """Heading text and the id written after it as {#id}, if any (keeps an old anchor alive)."""
    m = HEADING_ID.search(text)
    if not m:
        return text, None
    return text[: m.start()].rstrip(), m.group(1)


def parse_table(
    lines: list[str], i: int, anchors: dict[str, str], local: set[str] | None = None, label: str = ""
) -> tuple[str, int]:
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
    shown = [plain_inline(c) for row in body for c in row]
    stack = (len(head) > 2 and any(len(c) > 60 for c in shown)) or any(len(w) > 40 for c in shown for w in c.split())

    def role(name: str) -> str:
        # Cells shown as blocks are no longer a table to a screen reader, unless the roles say so.
        return f' role="{name}"' if stack else ""

    name = f"Table: {label}" if label else "Table"
    # Any other table can still be wider than a phone. The wrapper scrolls it, so the page does not.
    out = [f'<div class="table-wrap" role="region" tabindex="0" aria-label="{html.escape(name, quote=True)}">']
    out.append("<table" + (' class="stack"' if stack else "") + f'{role("table")}><thead{role("rowgroup")}><tr{role("row")}>')
    for c in head:
        # An empty header cell would leave its column unnamed for a screen reader.
        cell = render_inline(c, anchors, local) if c else '<span class="sr-only">Item</span>'
        out.append(f'<th scope="col"{role("columnheader")}>{cell}</th>')
    out.append(f'</tr></thead><tbody{role("rowgroup")}>')
    for row in body:
        out.append(f'<tr{role("row")}>')
        for n, c in enumerate(row):
            column = f' data-column="{html.escape(plain_inline(head[n]), quote=True)}"' if stack and 0 < n < len(head) else ""
            out.append(f'<td{role("cell")}{column}>{render_inline(c, anchors, local)}</td>')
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


def unique_id(text: str, used: set[str], explicit: str | None = None) -> str:
    base = explicit or slugify(text) or "section"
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
    in_fence = False
    for line in md.replace("\r\n", "\n").split("\n"):
        if line.startswith("```"):
            in_fence = not in_fence
        elif not in_fence and re.match(r"^#{1,4} ", line):
            level = len(line) - len(line.lstrip("#"))
            text, explicit = split_heading(line[level + 1 :].strip())
            if level == 1:
                continue
            found.append((level, unique_id(text, used, explicit), text))
    return found


def render_markdown(md: str, anchors: dict[str, str]) -> tuple[str, list[tuple[int, str, str]]]:
    lines = md.replace("\r\n", "\n").split("\n")
    out: list[str] = []
    toc: list[tuple[int, str, str]] = []
    planned = heading_ids(md)
    local = {hid for _level, hid, _text in planned}
    heading_i = 0
    last_heading = ""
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
            out.append(f'<pre tabindex="0"><code{cls}>{html.escape(chr(10).join(block))}</code></pre>')
            continue
        if line.strip().startswith("<!--"):
            flush_para()
            block = [line]
            i += 1
            while i < len(lines) and "-->" not in block[-1]:
                block.append(lines[i])
                i += 1
            # HTML comments in the Markdown source are left out of the page.
            continue
        if line.strip().startswith(">"):
            flush_para()
            quote = []
            while i < len(lines) and lines[i].strip().startswith(">"):
                quote.append(re.sub(r"^>\s?", "", lines[i].strip()))
                i += 1
            text = " ".join(part for part in quote if part)
            out.append(f'<p class="note">{render_inline(text, anchors, local)}</p>')
            continue
        if line.strip().startswith("<"):
            flush_para()
            block = [line]
            i += 1
            while i < len(lines) and lines[i].strip() and not lines[i].startswith("#"):
                block.append(lines[i])
                i += 1
            html_block = "\n".join(block)
            for attr in ("src", "href"):
                html_block = html_block.replace(f'{attr}="images/', f'{attr}="../images/')
            out.append(html_block)
            continue
        if re.match(r"^#{1,4} ", line):
            flush_para()
            level = len(line) - len(line.lstrip("#"))
            text, _explicit = split_heading(line[level + 1 :].strip())
            if level == 1:
                out.append(f"<h1>{render_inline(text, anchors, local)}</h1>")
            else:
                _lvl, hid, _text = planned[heading_i]
                heading_i += 1
                toc.append((level, hid, text))
                last_heading = plain_inline(text)
                out.append(f'<h{level} id="{html.escape(hid)}">{render_inline(text, anchors, local)}</h{level}>')
            i += 1
            continue
        if line.strip().startswith("|") and i + 1 < len(lines) and re.search(r"\|?\s*-{3,}", lines[i + 1]):
            flush_para()
            table, i = parse_table(lines, i, anchors, local, last_heading)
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


def page_href(slug: str) -> str:
    return "index.html" if slug == "index" else f"{slug}.html"


def side_site_links() -> str:
    """Website, release notes, GitHub, and the download, for the phone drawer (the header hides them there)."""
    return (
        '<div class="side-site">\n'
        '<p class="side-label">Lectern</p>\n'
        '<a href="../index.html">Website</a>\n'
        '<a href="../releases/index.html">Release notes</a>\n'
        f'<a href="{REPO}">GitHub</a>\n'
        f'<a href="{DOWNLOAD}">Download</a>\n'
        "</div>"
    )


def nav_html(current: str) -> str:
    groups: dict[str, list[dict]] = {}
    for page in PAGES:
        groups.setdefault(page["group"], []).append(page)
    home = ' aria-current="page"' if current == "index" else ""
    parts = [
        '<p class="side-label">Docs</p>',
        f'<a href="index.html"{home}>Overview</a>',
    ]
    for group, pages in groups.items():
        parts.append(f'<p class="side-label">{html.escape(group)}</p>')
        for page in pages:
            cur = ' aria-current="page"' if current == page["slug"] else ""
            parts.append(f'<a href="{page["slug"]}.html"{cur}>{html.escape(page["title"])}</a>')
    parts.append(side_site_links())
    return "\n".join(parts)


def toc_links(toc: list[tuple[int, str, str]]) -> str:
    items = [t for t in toc if t[0] in (2, 3)]
    links = []
    for level, hid, text in items:
        cls = ' class="sub"' if level == 3 else ""
        # Headings can hold inline code. Show it as code, and keep links out of a link.
        label = render_inline(strip_links(text), {})
        links.append(f'<a{cls} href="#{html.escape(hid)}">{label}</a>')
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
        parts.append(f'<a href="{page_href(prev["slug"])}"><span>Previous</span>{html.escape(prev["title"])}</a>')
    else:
        parts.append("<span></span>")
    if nxt:
        parts.append(f'<a class="next" href="{page_href(nxt["slug"])}"><span>Next</span>{html.escape(nxt["title"])}</a>')
    parts.append("</nav>")
    return "".join(parts)


def head_meta(title: str, description: str, canonical: str, og_type: str) -> str:
    t = html.escape(title, quote=True)
    d = html.escape(description, quote=True)
    return f"""<meta name="color-scheme" content="light dark">
<meta name="theme-color" content="{THEME_LIGHT}" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="{THEME_DARK}" media="(prefers-color-scheme: dark)">
<title>{t}</title>
<meta name="description" content="{d}">
<link rel="canonical" href="{canonical}">
<meta property="og:type" content="{og_type}">
<meta property="og:site_name" content="Lectern">
<meta property="og:title" content="{t}">
<meta property="og:description" content="{d}">
<meta property="og:url" content="{canonical}">
<meta property="og:image" content="{OG_IMAGE}">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="{html.escape(OG_ALT, quote=True)}">
<meta name="twitter:card" content="summary_large_image">"""


def shell(
    title: str,
    current: str,
    body: str,
    toc: str,
    prev: dict | None,
    nxt: dict | None,
    description: str,
    doc_title: str | None = None,
) -> str:
    canonical = SITE + "guide/"
    if current != "index":
        canonical += f"{current}.html"
    pager = pager_html(prev, nxt) if prev or nxt else ""
    source = ""
    if current != "index":
        source = (
            f"<!-- Shared frame. Section source: sections/{current}.md. "
            "Rebuild with python3 tools/build_docs.py -->\n"
        )
    doc_title = doc_title or f"{title} · Lectern"
    meta = head_meta(doc_title, description, canonical, "website" if current == "index" else "article")
    docs_current = ' aria-current="page"' if current == "index" else ""
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
{meta}
<link rel="icon" href="../images/icon-256.png">
<link rel="stylesheet" href="docs.css">
</head>
<body>
{source}<a class="skip" href="#main">Skip to content</a>
<header class="top">
  <button class="menu-btn" id="menu" type="button" aria-expanded="false" aria-controls="side">Menu</button>
  <a class="brand" href="../index.html"><img src="../images/icon-256.png" width="26" height="26" alt=""><span>Lectern</span></a>
  <nav class="site" aria-label="Site">
    <a href="../index.html">Website</a>
    <a href="index.html"{docs_current}>Docs</a>
    <a href="../releases/index.html">Release notes</a>
    <a href="{REPO}">GitHub</a>
  </nav>
  <div class="search" role="search">
    <input id="q" type="search" role="combobox" aria-label="Search the docs" aria-autocomplete="list" aria-expanded="false" aria-controls="results" aria-keyshortcuts="/" placeholder="Search docs" autocomplete="off" autocapitalize="off" spellcheck="false" enterkeyhint="search">
    <kbd class="hint" aria-hidden="true">/</kbd>
    <div class="results" id="results-box" tabindex="-1" hidden>
      <div id="results" role="listbox" aria-label="Search results"></div>
      <p class="r-empty" id="r-empty" hidden></p>
    </div>
  </div>
  <a class="dl" href="{DOWNLOAD}">Download</a>
</header>
<p class="sr-only" id="search-status" role="status" aria-live="polite"></p>
<div class="shell">
  <nav class="side" id="side" aria-label="Docs">{nav_html(current)}</nav>
  <main class="main" id="main">
    {body}
    {pager}
  </main>
  <aside class="toc" aria-label="On this page">{toc}</aside>
</div>
<footer class="foot">
  <p>Lectern documentation</p>
  <p><a href="../index.html">Website</a> · <a href="../releases/index.html">Release notes</a> · <a href="{REPO}">GitHub</a> · <a href="{ISSUES}">Report a problem</a></p>
</footer>
<script src="docs.js" data-search="search.js" defer></script>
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


# ---------------------------------------------------------------- search index
#
# One entry per section of each page: [page, heading, anchor, text, parent heading]. The text
# is what a reader sees, with link targets and URLs left out, so a word like "html" or
# "https" does not match every page. docs.js ranks the entries in the browser.

SKIP_FENCES = {"json", "markdown", "md"}  # sample output, not prose: it would match everything
RULE_ROW = re.compile(r"\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?")


def search_text(lines: list[str]) -> str:
    out: list[str] = []
    for line in lines:
        s = line.strip()
        if not s or RULE_ROW.fullmatch(s):
            continue
        s = re.sub(r"^(>\s?|[-*]\s+|\d+\.\s+)", "", s).replace("|", " ")
        out.append(s)
    text = " ".join(out)
    # Tags go, but a name in code stays as people type it: `<name>.json`, `MEETINGS_DIR`.
    parts = re.split(r"(`[^`]+`)", text)
    text = "".join(p if n % 2 else re.sub(r"<[^>]+>", " ", p) for n, p in enumerate(parts))
    text = plain_inline(text)
    text = re.sub(r"https?://\S+", " ", text)
    text = html.unescape(text)
    return re.sub(r"\s+", " ", text).strip()


def search_sections(md: str) -> list[tuple[str, str, str, str]]:
    """(heading, anchor, text, parent heading) per section. The first has no heading: the page intro."""
    planned = heading_ids(md)
    sections: list[tuple[str, str, str, str]] = []
    heading, anchor, parent, top = "", "", "", ""
    body: list[str] = []
    heading_i = 0
    in_fence = False
    skip_fence = False

    def finish() -> None:
        text = search_text(body)
        if text or not heading:
            sections.append((heading, anchor, text, parent))

    for line in md.replace("\r\n", "\n").split("\n"):
        if line.startswith("```"):
            if in_fence:
                in_fence = False
            else:
                in_fence = True
                skip_fence = line[3:].strip().lower() in SKIP_FENCES
            continue
        if in_fence:
            if not skip_fence:
                body.append(line)
            continue
        m = re.match(r"^(#{1,4}) (.*)$", line)
        if not m:
            body.append(line)
            continue
        level = len(m.group(1))
        if level == 1:
            continue
        finish()
        body = []
        _lvl, hid, text = planned[heading_i]
        heading_i += 1
        if level == 2:
            parent = ""
            top = plain_inline(text)
        heading, anchor = plain_inline(text), hid
        if level > 2:
            parent = top
    finish()
    return sections


def home_sections(intro_text: str) -> list[tuple[str, str, str, str]]:
    groups: dict[str, list[dict]] = {}
    for page in PAGES:
        groups.setdefault(page["group"], []).append(page)
    out = [("", "", intro_text, "")]
    for group, intro in GROUPS:
        cards = " ".join(f"{p['title']}. {p['blurb']}" for p in groups[group])
        out.append((group, slugify(group), f"{intro} {cards}", ""))
    return out


def search_payload(pages: list[list], sections: list[list]) -> str:
    data = {"pages": pages, "sections": sections}
    return "window.LECTERN_DOCS_SEARCH=" + json.dumps(data, ensure_ascii=False, separators=(",", ":")) + ";\n"


# ---------------------------------------------------------------- 404 and sitemap


def not_found_html() -> str:
    """A self-contained page. It is served for any missing address under /lectern/, at any depth,
    so it has inline CSS and absolute links."""
    meta = head_meta(
        "Page not found · Lectern",
        "This page is not on the Lectern site. Go to the website, the docs, or Troubleshooting.",
        SITE,
        "website",
    ).replace(f'<link rel="canonical" href="{SITE}">\n', "").replace(
        f'<meta property="og:url" content="{SITE}">\n', ""
    )
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
{meta}
<link rel="icon" href="{SITE}images/icon-256.png">
<style>
:root {{
  color-scheme: light dark;
  --sans: system-ui, -apple-system, "SF Pro Text", "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
  --serif: ui-serif, "New York", "Iowan Old Style", Palatino, Georgia, serif;
  --page: {THEME_LIGHT}; --surface: #fff; --fg: #161b29; --muted: #535b6e;
  --line: rgba(22, 27, 41, .10); --accent: #955000; --on-accent: #fff;
  --shadow: 0 1px 2px rgba(22, 27, 41, .05), 0 16px 36px -16px rgba(22, 27, 41, .18);
}}
@media (prefers-color-scheme: dark) {{
  :root {{
    --page: {THEME_DARK}; --surface: #121727; --fg: #f4f1ea; --muted: #a5abbc;
    --line: rgba(255, 255, 255, .09); --accent: #f8ba58; --on-accent: #10141f;
    --shadow: 0 1px 0 rgba(255, 255, 255, .05) inset, 0 28px 60px -30px rgba(0, 0, 0, .8);
  }}
}}
*, *::before, *::after {{ box-sizing: border-box; }}
body {{
  margin: 0; min-height: 100vh; min-height: 100dvh;
  display: grid; place-items: center; padding: 24px;
  background: var(--page); color: var(--fg);
  font: 16.5px/1.65 var(--sans); -webkit-font-smoothing: antialiased;
}}
main {{ width: min(560px, 100%); }}
.brand {{ display: inline-flex; align-items: center; gap: 9px; margin-bottom: 28px; color: var(--fg); text-decoration: none; font: 600 17px/1 var(--serif); }}
.brand img {{ width: 26px; height: 26px; border-radius: 7px; }}
.kicker {{ margin: 0 0 8px; color: var(--accent); font-size: 13.5px; font-weight: 650; }}
h1 {{ margin: 0 0 14px; font-size: clamp(32px, 6vw, 44px); line-height: 1.08; letter-spacing: -.03em; }}
p {{ margin: 0 0 1em; color: var(--muted); }}
.links {{ display: grid; gap: 12px; margin: 28px 0 0; padding: 0; list-style: none; }}
.links a {{
  display: block; padding: 16px 18px; border-radius: 16px;
  border: 1px solid var(--line); background: var(--surface); box-shadow: var(--shadow);
  color: var(--fg); text-decoration: none;
}}
.links a:hover {{ border-color: var(--accent); }}
.links b {{ display: block; font-size: 18px; }}
.links span {{ color: var(--muted); font-size: 14.5px; }}
a:focus-visible {{ outline: 2px solid var(--accent); outline-offset: 3px; border-radius: 6px; }}
</style>
</head>
<body>
<main>
  <a class="brand" href="{SITE}"><img src="{SITE}images/icon-256.png" width="26" height="26" alt=""><span>Lectern</span></a>
  <p class="kicker">404</p>
  <h1>This page isn't here</h1>
  <p>The address may have a typo, or the page may have moved. These pages are here.</p>
  <ul class="links">
    <li><a href="{SITE}"><b>Lectern website</b><span>What Lectern does.</span></a></li>
    <li><a href="{SITE}#install"><b>Download</b><span>Lectern for the Mac, and how to open it the first time.</span></a></li>
    <li><a href="{SITE}guide/"><b>Documentation</b><span>Install, record, transcripts, models, and settings.</span></a></li>
    <li><a href="{SITE}guide/troubleshooting.html"><b>Troubleshooting</b><span>What to check when recording, transcription, or sorting stops.</span></a></li>
  </ul>
</main>
</body>
</html>
"""


def sitemap_xml() -> str:
    urls = [SITE, SITE + "guide/"] + [f"{SITE}guide/{p['slug']}.html" for p in PAGES] + [SITE + "releases/"]
    rows = "\n".join(f"  <url><loc>{html.escape(u)}</loc></url>" for u in urls)
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
        f"{rows}\n"
        "</urlset>\n"
    )


# ---------------------------------------------------------------- pages


def without_comments(md: str) -> str:
    """The Markdown without its comments, from a line that starts with <!-- to the line with -->. One in a code block stays."""
    out: list[str] = []
    fence = comment = False
    for line in md.split("\n"):
        if not comment and line.strip().startswith("```"):
            fence = not fence
        if not fence and line.strip().startswith("<!--"):
            comment = True
        if not comment:
            out.append(line)
        if "-->" in line:
            comment = False
    return "\n".join(out)


def read_section(page: dict) -> str:
    path = SECTIONS / f"{page['slug']}.md"
    if not path.is_file():
        raise SystemExit(f"missing section source: {path.relative_to(ROOT)}")
    md = path.read_text(encoding="utf-8")
    if not re.search(rf"^# {re.escape(page['title'])}\s*$", md, re.M):
        raise SystemExit(f"{path.relative_to(ROOT)} must start with '# {page['title']}'")
    return without_comments(md)


def page_article(page: dict, md: str, anchors: dict[str, str]) -> tuple[str, list[tuple[int, str, str]]]:
    article, toc = render_markdown(md, anchors)
    if not re.search(r"<h1[\s>]", article):
        article = f"<h1 id=\"{html.escape(page['slug'])}\">{html.escape(page['title'])}</h1>\n" + article
    # Keep the page title, then the purpose sentence, then the rest.
    match = re.search(r"(<h1\b[^>]*>.*?</h1>)\s*(<p>.*?</p>)", article, re.S)
    if match:
        purpose = match.group(2).replace("<p>", '<p class="lede">', 1)
        article = article[: match.start()] + match.group(1) + "\n" + purpose + article[match.end() :]
    inline = toc_inline(toc)
    if inline:
        if '<p class="lede">' in article:
            article = re.sub(
                r'(<p class="lede">.*?</p>)',
                r"\1\n" + inline,
                article,
                count=1,
                flags=re.S,
            )
        else:
            article = inline + "\n" + article
    # "Reference · Reference" says it twice.
    kicker = page["group"] if page["group"] == page["kind"] else f"{page['group']} · {page['kind']}"
    body = (
        f'<p class="kicker">{html.escape(kicker)}</p>\n'
        f'<div class="article">\n{article}\n</div>'
    )
    return body, toc


def main() -> None:
    pages_md = {page["slug"]: read_section(page) for page in PAGES}
    anchors = collect_anchors(pages_md)
    OUT.mkdir(parents=True, exist_ok=True)

    home, home_toc = home_body()
    inline = toc_inline(home_toc)
    home_html = home.replace("</ol>", "</ol>\n" + inline, 1) if inline else home
    home_description = "Lectern documentation: install, record, transcripts, models, and settings."
    (OUT / "index.html").write_text(
        shell(
            "Lectern documentation",
            "index",
            home_html,
            toc_html(home_toc),
            None,
            {"slug": "install", "title": "Install"},
            home_description,
            doc_title="Lectern documentation",
        ),
        encoding="utf-8",
    )

    # pages: [file, title, weight]. The weight scales a match in the body text only. A Tutorial
    # repeats what the how-to pages explain, so its text ranks a little lower and the how-to page
    # comes first. The overview only lists the other pages, so its text ranks lowest.
    search_pages: list[list] = [["index.html", "Documentation", 0.5]]
    search_rows: list[list] = []
    home_intro = plain_inline(
        "Install Lectern, record a lecture, and find every setting. The pages follow the job you are doing: "
        "start, use, understand, then look something up. Mac only, for now. Many schools require the "
        "instructor's permission to record a class. Check the rules before you record."
    )
    for heading, anchor, text, parent in home_sections(home_intro):
        search_rows.append([0, heading, anchor, text, parent])

    for i, page in enumerate(PAGES):
        md = pages_md[page["slug"]]
        body, toc = page_article(page, md, anchors)
        prev = {"slug": "index", "title": "Overview"} if i == 0 else PAGES[i - 1]
        nxt = PAGES[i + 1] if i + 1 < len(PAGES) else None
        (OUT / f"{page['slug']}.html").write_text(
            shell(page["title"], page["slug"], body, toc_html(toc), prev, nxt, page["blurb"]),
            encoding="utf-8",
        )
        search_pages.append([f"{page['slug']}.html", page["title"], 0.85 if page["kind"] == "Tutorial" else 1])
        for heading, anchor, text, parent in search_sections(md):
            search_rows.append([len(search_pages) - 1, heading, anchor, text, parent])

    (OUT / "search.js").write_text(search_payload(search_pages, search_rows), encoding="utf-8")
    (DOCS / "404.html").write_text(not_found_html(), encoding="utf-8")
    (DOCS / "sitemap.xml").write_text(sitemap_xml(), encoding="utf-8")
    print(f"wrote {len(PAGES) + 1} pages, {len(search_rows)} search entries, 404.html and sitemap.xml")


if __name__ == "__main__":
    main()

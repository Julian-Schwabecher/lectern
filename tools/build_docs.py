#!/usr/bin/env python3
"""Build the Lectern documentation site from docs/GUIDE.md and docs/FORMAT.md.

Writes HTML into docs/guide/. GitHub Pages serves that folder as /guide/.
Re-run after editing the guide:

    python3 tools/build_docs.py
"""
from __future__ import annotations

import html
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
GUIDE = ROOT / "docs" / "GUIDE.md"
FORMAT = ROOT / "docs" / "FORMAT.md"
OUT = ROOT / "docs" / "guide"

PAGES = [
    {
        "slug": "install",
        "title": "Install",
        "group": "Start",
        "kind": "Tutorial",
        "blurb": "Build Lectern on an Apple Silicon Mac and finish Set up….",
        "start": "## Install (once, on the Mac)",
        "end": "## Recording",
        "drop": ["### If something stops: the watchdog"],
    },
    {
        "slug": "first-recording",
        "title": "First recording",
        "group": "Start",
        "kind": "Tutorial",
        "blurb": "Record from the menu bar, keep the lid open, and read the draft.",
        "custom": "first-recording",
    },
    {
        "slug": "recording",
        "title": "Recording",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Menu bar, system audio, microphone, lid, marks, and the terminal.",
        "start": "## Recording",
        "end": "### Record reminder",
    },
    {
        "slug": "classes",
        "title": "Classes and word lists",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Name a class, add jargon, and let Canvas write the lists.",
        "start": "## Classes and custom vocabulary",
        "end": "## Importing old recordings (Otter and other apps)",
    },
    {
        "slug": "schedule",
        "title": "Schedule and reminders",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Calendar, uploaded timetables, and the record banner.",
        "start": "### Record reminder",
        "end": "## What you get",
    },
    {
        "slug": "import",
        "title": "Import recordings",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Bring lectures over from Otter and the other transcription apps.",
        "start": "## Importing old recordings (Otter and other apps)",
        "end": "## Not supported for now: iPhone and iPad",
    },
    {
        "slug": "transcripts",
        "title": "Transcripts",
        "group": "Use",
        "kind": "How-to",
        "blurb": "Names, speakers, slides, notes, and the files Lectern writes.",
        "start": "## What you get",
        "end": "## The transcript JSON",
    },
    {
        "slug": "pipeline",
        "title": "How transcription works",
        "group": "Understand",
        "kind": "Explanation",
        "blurb": "The live draft, the overnight accurate pass, and a GPU machine.",
        "start": "## Fast draft now, accurate version overnight",
        "end": "## Measuring accuracy",
    },
    {
        "slug": "privacy",
        "title": "Privacy",
        "group": "Understand",
        "kind": "Explanation",
        "blurb": "What stays on the Mac, and which extras send data elsewhere.",
        "custom": "privacy",
    },
    {
        "slug": "accuracy",
        "title": "Accuracy",
        "group": "Understand",
        "kind": "Explanation",
        "blurb": "How Lectern measures word error rate, and the scores already recorded.",
        "start": "## Measuring accuracy",
        "end": "## Models",
    },
    {
        "slug": "models",
        "title": "Models",
        "group": "Understand",
        "kind": "Explanation",
        "blurb": "The recommended pair for this Mac, and the optional cloud clients.",
        "start": "## Models",
        "end": "## Settings",
    },
    {
        "slug": "settings",
        "title": "Settings",
        "group": "Reference",
        "kind": "Reference",
        "blurb": "Every choice in Set up…, More settings…, and Advanced settings….",
        "start": "## Settings",
        "end": "## Uninstall",
    },
    {
        "slug": "json",
        "title": "Transcript JSON",
        "group": "Reference",
        "kind": "Reference",
        "blurb": "The handoff file other tools should read.",
        "start": "## The transcript JSON",
        "end": "## Fast draft now, accurate version overnight",
    },
    {
        "slug": "format",
        "title": "Transcript format",
        "group": "Reference",
        "kind": "Reference",
        "blurb": "The short contract for schema_version 1.",
        "source": "format",
    },
    {
        "slug": "troubleshooting",
        "title": "Troubleshooting",
        "group": "Reference",
        "kind": "How-to",
        "blurb": "The log, the watchdog, iCloud permission, and a broken recording.",
        "custom": "troubleshooting",
    },
    {
        "slug": "uninstall",
        "title": "Uninstall",
        "group": "Reference",
        "kind": "How-to",
        "blurb": "Remove the app and agents. Recordings stay where you put them.",
        "start": "## Uninstall",
        "end": "## Classes and custom vocabulary",
    },
    {
        "slug": "platforms",
        "title": "iPhone and iPad",
        "group": "Reference",
        "kind": "Explanation",
        "blurb": "Mac only, for now, and how to bring in a file from another device.",
        "start": "## Not supported for now: iPhone and iPad",
        "end": None,
    },
]

FIRST_RECORDING = """
# First recording

Install Lectern, then make one short recording and read the draft. Classes, Canvas, and Claude can wait until that first transcript exists.

## Before you record

You need an Apple Silicon Mac on macOS 13 or later. Many schools require the instructor's permission to record a class. Check the rules before you record.

Keep the lid open for a microphone recording of a class in the room. A MacBook cuts its built-in microphone when the lid closes, so Lectern stops and saves that recording.

## Record

1. Open Lectern from the Dock, or click the microphone in the menu bar.
2. Choose **Record**. If a class is on now, **Record for class** names the file.
3. Allow the microphone the first time macOS asks.
4. Leave the lid open. The menu bar shows a red dot and the elapsed time.
5. Choose **Stop & save**. The file lands in the Inbox, and the draft starts.

A first recording can be a sentence spoken at your desk. You do not need a full lecture to see the path.

## Read the draft

The fast draft usually appears within minutes. Open **Lectures**, pick the recording, and read the speaker-labelled transcript. Click a word to play from that point if the audio is still on this Mac.

The accurate pass runs later, overnight, while the Mac is plugged in. The draft stays readable until that pass replaces it.

## After the first transcript

Add your classes so the next lecture can be named, reminded, and filed. A class is a word list. You can copy an example, upload a timetable, or connect Canvas.

See [Install](install.html), [Recording](recording.html), and [Classes and word lists](classes.html).
"""

PRIVACY = """
# Privacy

By default, recording, transcription, speaker labels and sorting all run on this Mac. Lectern's folder lives in your own iCloud Drive. That is your iCloud, not a Lectern server.

Some optional features send data off the Mac. Each one is off until you turn it on.

| Choice | What leaves the Mac |
|---|---|
| An always-on machine → Another machine | Audio goes over SSH to your own GPU machine for the accurate pass |
| Models → Cloud clients | Audio for the assigned pass goes to that transcription API |
| Claude → Sort recordings with Claude Haiku | About 1,000 words of an unsorted transcript go to Claude Haiku |
| Claude → Write study notes | The transcript's text goes to Claude. Never the audio |
| Integrations → Canvas | The access token goes to your school's Canvas. Course files stay on this Mac |

Many schools require the instructor's permission to record a class, and some courses forbid uploading course material to AI services. Check the rules before recording, and before turning on a cloud client, Canvas, or the Claude features.

See [How transcription works](pipeline.html) and [Models](models.html) for the optional GPU machine and cloud clients.
"""


def slugify(text: str) -> str:
    text = re.sub(r"<[^>]+>", "", text)
    text = html.unescape(text).strip().lower()
    text = re.sub(r"[^\w\s-]", "", text, flags=re.U)
    text = re.sub(r"[\s_]+", "-", text)
    return text.strip("-")


def extract(md: str, start: str | None, end: str | None) -> str:
    if start is None:
        chunk = md
    else:
        i = md.find(start)
        if i < 0:
            raise SystemExit(f"missing heading: {start}")
        chunk = md[i:]
    if end:
        j = chunk.find(end)
        if j < 0:
            raise SystemExit(f"missing end heading: {end}")
        chunk = chunk[:j]
    return chunk.strip() + "\n"


def drop_section(md: str, heading: str) -> str:
    i = md.find(heading)
    if i < 0:
        return md
    rest = md[i + len(heading) :]
    nxt = re.search(r"\n## |\n### ", rest)
    if not nxt:
        return md[:i].rstrip() + "\n"
    return (md[:i] + rest[nxt.start() + 1 :]).strip() + "\n"


def intro_markdown(guide: str) -> str:
    return guide.split("## Install (once, on the Mac)", 1)[0].strip() + "\n"


def page_markdown(page: dict, guide: str, fmt: str) -> str:
    if page.get("source") == "format":
        return fmt
    if page.get("custom") == "first-recording":
        return FIRST_RECORDING.strip() + "\n"
    if page.get("custom") == "privacy":
        return PRIVACY.strip() + "\n"
    if page.get("custom") == "troubleshooting":
        watchdog = extract(guide, "### If something stops: the watchdog", "## Recording")
        recovery = extract(guide, "#### Recovering an unsaved recording", "### Mac: terminal")
        log = (
            "The log is in `~/Library/Logs/meeting-transcriber.log`. No `processing` lines while "
            "recordings sit in `Meetings/Inbox` means the agent isn't starting: check "
            "`launchctl list | grep meeting-transcriber`.\n"
        )
        return "# Troubleshooting\n\n" + log + "\n" + watchdog + "\n" + recovery
    body = extract(guide, page.get("start"), page.get("end"))
    for heading in page.get("drop", []):
        body = drop_section(body, heading)
    lines = body.splitlines()
    if lines and lines[0].startswith("#"):
        first = lines[0].lstrip("#").strip()
        lines[0] = f"# {page['title']}"
        if slugify(first) != slugify(page["title"]):
            lines.insert(1, "")
            lines.insert(2, f'<a id="{slugify(first)}"></a>')
        body = "\n".join(lines).strip() + "\n"
    else:
        body = f"# {page['title']}\n\n" + body
    if page["slug"] == "install":
        body += "\nIf something stops, see [Troubleshooting](troubleshooting.html).\n"
    if page["slug"] == "pipeline":
        figure = (
            '\n<p align="center">\n'
            '  <img src="images/pipeline-detail.png" width="960" alt="Detailed Lectern pipeline: capture, live Nano draft, fast pass with pyannote and Qwen naming, overnight hold, then the accurate pass.">\n'
            "</p>\n"
        )
        body = body.replace(f"# {page['title']}\n", f"# {page['title']}\n{figure}", 1)
    return body


INLINE_CODE = re.compile(r"`([^`]+)`")
LINK = re.compile(r"\[([^\]]+)\]\(([^)]+)\)")
BOLD = re.compile(r"\*\*([^*]+)\*\*")
ITAL = re.compile(r"(?<!\*)\*([^*]+)\*(?!\*)")


def rewrite_href(href: str, anchors: dict[str, str]) -> str:
    if href.startswith(("http://", "https://", "mailto:")):
        return href
    if href.startswith("#"):
        target = anchors.get(href[1:])
        return target or href
    if href.startswith("GUIDE.md#"):
        return anchors.get(href.split("#", 1)[1], "index.html")
    if href in {"GUIDE.md", "../README.md"}:
        return "https://github.com/Julian-Schwabecher/lectern/blob/main/" + href.replace("../", "")
    if href.startswith("../examples/"):
        return "https://github.com/Julian-Schwabecher/lectern/tree/main/" + href[3:]
    if href.startswith("images/"):
        return "../" + href
    if href.startswith("schema/"):
        return "../" + href
    if href == "FORMAT.md":
        return "format.html"
    if href.startswith("guide/"):
        return href[len("guide/") :]
    return href


def render_inline(text: str, anchors: dict[str, str]) -> str:
    codes: list[str] = []

    def keep_code(m: re.Match[str]) -> str:
        codes.append(m.group(1))
        return f"@@CODE{len(codes) - 1}@@"

    text = INLINE_CODE.sub(keep_code, text)
    text = html.escape(text)

    def link(m: re.Match[str]) -> str:
        label = render_inline_after_escape(m.group(1), anchors)
        href = html.escape(rewrite_href(html.unescape(m.group(2)), anchors), quote=True)
        return f'<a href="{href}">{label}</a>'

    text = LINK.sub(link, text)
    text = BOLD.sub(r"<strong>\1</strong>", text)
    text = ITAL.sub(r"<em>\1</em>", text)
    for i, code in enumerate(codes):
        text = text.replace(f"@@CODE{i}@@", f"<code>{html.escape(code)}</code>")
    return text


def render_inline_after_escape(text: str, anchors: dict[str, str]) -> str:
    return render_inline(html.unescape(text), anchors)


def is_table_div(line: str) -> bool:
    return bool(re.match(r"^\|?\s*:?-{3,}", line.replace("|", " ").strip() and line or ""))


def parse_table(lines: list[str], i: int, anchors: dict[str, str]) -> tuple[str, int]:
    rows = []
    while i < len(lines) and lines[i].strip().startswith("|"):
        rows.append(lines[i].strip())
        i += 1
    if len(rows) < 2:
        return "<p>" + render_inline(rows[0], anchors) + "</p>", i

    def cells(row: str) -> list[str]:
        parts = [c.strip() for c in row.strip("|").split("|")]
        return parts

    head = cells(rows[0])
    body = [cells(r) for r in rows[2:]]
    out = ["<table><thead><tr>"]
    out += [f"<th>{render_inline(c, anchors)}</th>" for c in head]
    out.append("</tr></thead><tbody>")
    for row in body:
        out.append("<tr>" + "".join(f"<td>{render_inline(c, anchors)}</td>" for c in row) + "</tr>")
    out.append("</tbody></table>")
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


def parse_list(lines: list[str], i: int, anchors: dict[str, str]) -> tuple[str, int]:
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
            html_out.append(f"<li>{render_inline(items[i][2], anchors)}</li>")
            i += 1
        html_out.append(f"</{kind}>")
        return "".join(html_out), i

    rendered, _ = build(0, items[0][0])
    return rendered, i


def render_markdown(md: str, anchors: dict[str, str]) -> tuple[str, list[tuple[int, str, str]]]:
    lines = md.replace("\r\n", "\n").split("\n")
    out: list[str] = []
    toc: list[tuple[int, str, str]] = []
    i = 0
    para: list[str] = []

    def flush_para() -> None:
        if para:
            out.append("<p>" + render_inline(" ".join(para), anchors) + "</p>")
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
            hid = slugify(text)
            toc.append((level, hid, text))
            out.append(f'<h{level} id="{html.escape(hid)}">{render_inline(text, anchors)}</h{level}>')
            i += 1
            continue
        if line.strip().startswith("|") and i + 1 < len(lines) and re.search(r"\|?\s*-{3,}", lines[i + 1]):
            flush_para()
            table, i = parse_table(lines, i, anchors)
            out.append(table)
            continue
        if re.match(r"^\s*([-*]|\d+\.)\s+", line):
            flush_para()
            rendered, i = parse_list(lines, i, anchors)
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
        for line in md.splitlines():
            if re.match(r"^#{1,4} ", line):
                text = line.split(" ", 1)[1]
                anchors[slugify(text)] = f"{href}#{slugify(text)}"
        anchors[slug] = href
    # Old GUIDE anchors that do not match a page title.
    extras = {
        "install-once-on-the-mac": "install.html",
        "if-something-stops-the-watchdog": "troubleshooting.html#if-something-stops-the-watchdog",
        "lecternapp-dock-and-menu-bar": "recording.html#lecternapp-dock-and-menu-bar",
        "the-transcript-json": "json.html",
        "fast-draft-now-accurate-version-overnight": "pipeline.html",
        "measuring-accuracy": "accuracy.html",
        "classes-and-custom-vocabulary": "classes.html",
        "importing-old-recordings-otter-and-other-apps": "import.html",
        "not-supported-for-now-iphone-and-ipad": "platforms.html",
        "record-reminder": "schedule.html",
    }
    for key, href in extras.items():
        anchors.setdefault(key, href)
    return anchors


def nav_html(current: str) -> str:
    groups: dict[str, list[dict]] = {}
    for page in PAGES:
        groups.setdefault(page["group"], []).append(page)
    parts = ['<h2>Docs</h2>', f'<a href="index.html"{" aria-current=\"page\"" if current == "index" else ""}>Overview</a>']
    for group, pages in groups.items():
        parts.append(f"<h2>{html.escape(group)}</h2>")
        for page in pages:
            cur = ' aria-current="page"' if current == page["slug"] else ""
            parts.append(f'<a href="{page["slug"]}.html"{cur}>{html.escape(page["title"])}</a>')
    return "\n".join(parts)


def toc_html(toc: list[tuple[int, str, str]]) -> str:
    items = [t for t in toc if t[0] in (2, 3)]
    if not items:
        return ""
    links = []
    for level, hid, text in items:
        cls = ' class="sub"' if level == 3 else ""
        links.append(f'<a{cls} href="#{html.escape(hid)}">{html.escape(text)}</a>')
    return "<h2>On this page</h2>\n" + "\n".join(links)


def shell(title: str, current: str, body: str, toc: str, prev: dict | None, nxt: dict | None) -> str:
    pager = ['<div class="pager">']
    if prev:
        pager.append(f'<a href="{prev["slug"]}.html"><span>Previous</span>{html.escape(prev["title"])}</a>')
    else:
        pager.append("<span></span>")
    if nxt:
        pager.append(f'<a href="{nxt["slug"]}.html"><span>Next</span>{html.escape(nxt["title"])}</a>')
    pager.append("</div>")
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(title)} · Lectern</title>
<meta name="description" content="Lectern documentation: install, record, transcripts, models, and settings.">
<link rel="canonical" href="https://julian-schwabecher.github.io/lectern/guide/{'' if current == 'index' else current + '.html'}">
<link rel="icon" href="../images/icon-256.png">
<link rel="stylesheet" href="docs.css">
</head>
<body>
<a class="skip" href="#main">Skip to content</a>
<header class="top">
  <button class="menu-btn" id="menu" type="button" aria-expanded="false" aria-controls="side">Menu</button>
  <a class="brand" href="../"><img src="../images/icon-256.png" width="26" height="26" alt=""><span>Lectern</span></a>
  <nav aria-label="Site">
    <a href="../">Website</a>
    <a href="index.html"{' aria-current="page"' if current == "index" else ""}>Docs</a>
    <a href="https://github.com/Julian-Schwabecher/lectern">GitHub</a>
  </nav>
  <div class="search">
    <input id="q" type="search" placeholder="Search the docs" aria-label="Search the docs">
  </div>
</header>
<div class="results" id="results"></div>
<div class="shell">
  <aside class="side" id="side">{nav_html(current)}</aside>
  <main class="main" id="main">
    {body}
    {''.join(pager) if current != 'index' else ''}
  </main>
  <aside class="toc">{toc}</aside>
</div>
<script src="docs.js"></script>
</body>
</html>
"""


def home_body() -> str:
    groups: dict[str, list[dict]] = {}
    for page in PAGES:
        groups.setdefault(page["group"], []).append(page)
    parts = [
        '<p class="kicker">Documentation</p>',
        "<h1>Lectern docs</h1>",
        '<p class="lede">Install Lectern, record a lecture, and find every setting. The pages follow the job you are doing: start, use, understand, then look something up.</p>',
        '<p class="note">Mac only, for now. Many schools require the instructor\'s permission to record a class. Check the rules before you record.</p>',
    ]
    for group, pages in groups.items():
        parts.append(f"<h2>{html.escape(group)}</h2>")
        parts.append('<div class="cards">')
        for page in pages:
            parts.append(
                f'<a class="card" href="{page["slug"]}.html"><small>{html.escape(page["kind"])}</small>'
                f'<b>{html.escape(page["title"])}</b><span>{html.escape(page["blurb"])}</span></a>'
            )
        parts.append("</div>")
    return "\n".join(parts)


def plain_text(md: str) -> str:
    text = re.sub(r"```.*?```", " ", md, flags=re.S)
    text = re.sub(r"[#>*`|_\[\]()]", " ", text)
    return re.sub(r"\s+", " ", text).strip()


def main() -> None:
    guide = GUIDE.read_text()
    fmt = FORMAT.read_text()
    pages_md = {page["slug"]: page_markdown(page, guide, fmt) for page in PAGES}
    anchors = collect_anchors(pages_md)
    OUT.mkdir(parents=True, exist_ok=True)

    search = [{
        "title": "Documentation",
        "href": "index.html",
        "blurb": "Install, record, transcripts, models, and settings.",
        "q": "documentation install record transcripts models settings lectern",
    }]

    (OUT / "index.html").write_text(shell("Documentation", "index", home_body(), "", None, None))

    for i, page in enumerate(PAGES):
        md = pages_md[page["slug"]]
        article, toc = render_markdown(md, anchors)
        if not article.lstrip().startswith("<h1"):
            article = f"<h1>{html.escape(page['title'])}</h1>\n" + article
        body = (
            f'<p class="kicker">{html.escape(page["kind"])}</p>\n'
            f'<div class="article">\n{article}\n</div>'
        )
        prev = PAGES[i - 1] if i else {"slug": "index", "title": "Documentation"}
        nxt = PAGES[i + 1] if i + 1 < len(PAGES) else None
        (OUT / f"{page['slug']}.html").write_text(
            shell(page["title"], page["slug"], body, toc_html(toc), prev, nxt)
        )
        search.append({
            "title": page["title"],
            "href": f"{page['slug']}.html",
            "blurb": page["blurb"],
            "q": (page["title"] + " " + page["blurb"] + " " + plain_text(md)).lower(),
        })

    (OUT / "search.json").write_text(json.dumps(search, indent=2) + "\n")
    print(f"wrote {len(PAGES) + 1} pages to {OUT}")


if __name__ == "__main__":
    main()

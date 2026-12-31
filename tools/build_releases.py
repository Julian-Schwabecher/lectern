#!/usr/bin/env python3
"""Build the release notes pages.

Sources are docs/releases/<version>.md, one per version, and the pubDate of
each item in docs/appcast.xml. This script writes docs/releases/<version>.html
for every version in the feed and docs/releases/index.html, the changelog.
Notes for a version that is not in the feed yet are left alone, so they can be
written and committed before the release.

app/release.sh runs it after it has added the new version to the appcast, so
the new version's date is there. It also puts that version into the download
links of the website, the guide and the README. They don't say "latest": that
is one label for all of GitHub's releases, those of the Windows app too. It can also run alone, for example after a
change to the design below:

    python3 tools/build_releases.py

The version pages are shown in the update window of installed apps. Keep them
self-contained: inline CSS, no JavaScript, no external fonts or images. Their
paths are in the appcast and must not change.

Notes syntax: "# " headings (up to three #), "- " list items ("* " and "+ " work
too), "1. " numbered items, paragraphs, and `code`. A short line above a list,
without a mark at its end, is a heading too. A nested item is shown as an item of
the same list. Everything else is shown as text. The script uses
only the standard library and runs on the Python 3.9 that ships with macOS.
"""
import argparse
import html
import re
import sys
import xml.etree.ElementTree as ET
from email.utils import parsedate_tz
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RELEASES = ROOT / "docs" / "releases"
APPCAST = ROOT / "docs" / "appcast.xml"

SITE = "https://lecternrecord.app/"
RELEASES_URL = SITE + "releases/"
GUIDE_URL = SITE + "guide/index.html"
DOWNLOAD_URL = "../index.html#install"  # the download, next to the steps for opening it the first time
GITHUB_URL = "https://github.com/Julian-Schwabecher/lectern/releases"
OG_IMAGE = SITE + "images/og-card.png"

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
VERSION_RE = re.compile(r"^\d+(?:\.\d+)+$")
MONTHS = ["January", "February", "March", "April", "May", "June", "July",
          "August", "September", "October", "November", "December"]


def esc(text):
    """Escape text for an attribute value."""
    return html.escape(text, quote=True)


def esc_text(text):
    """Escape text for an element."""
    return html.escape(text, quote=False)


# ---------------------------------------------------------------- sources

def version_key(version):
    return [int(part) for part in version.split(".")]


def find_versions():
    """Versions that have a notes file, newest first."""
    found = [p.stem for p in RELEASES.glob("*.md") if VERSION_RE.match(p.stem)]
    return sorted(found, key=version_key, reverse=True)


def read_dates():
    """Map every version in the appcast -> (iso date, display date), or None if its pubDate can't be read.

    The date is the one written in pubDate, in the zone written there (UTC for
    items release.sh adds).
    """
    try:
        channel = ET.parse(str(APPCAST)).getroot().find("channel")
    except OSError as err:
        raise SystemExit(f"cannot read {APPCAST}: {err}")
    except ET.ParseError as err:
        raise SystemExit(f"{APPCAST} is not valid XML: {err}")
    dates = {}
    for item in (channel.findall("item") if channel is not None else []):
        version = (item.findtext("{%s}shortVersionString" % SPARKLE_NS) or "").strip()
        if not version:
            title = (item.findtext("title") or "").strip()
            version = title.replace("Lectern", "", 1).strip()
        if not version or dates.get(version):
            continue
        dates[version] = None
        stamp = parsedate_tz((item.findtext("pubDate") or "").strip())
        if stamp and 1 <= stamp[1] <= 12:
            year, month, day = stamp[:3]
            dates[version] = ("%04d-%02d-%02d" % (year, month, day),
                              "%s %d, %d" % (MONTHS[month - 1], day, year))
    return dates


# ------------------------------------------------------------------ notes

HEADING_RE = re.compile(r"^(#{1,3}) +(\S.*)$")
BULLET_RE = re.compile(r"^\s*[-*+] +(\S.*)$")
NUMBER_RE = re.compile(r"^\s*(\d+)[.)] +(\S.*)$")


def parse_notes(text):
    """Notes -> blocks: ("h", level, text), ("p", text), or ("ul" or "ol", [text, ...], first number)."""
    blocks = []
    para = []
    items = []
    kind = None
    first = 1

    def end_para():
        if para:
            blocks.append(("p", " ".join(para)))
            del para[:]

    def end_list():
        if items:
            blocks.append((kind, list(items), first))
            del items[:]

    for raw in text.splitlines():
        line = raw.rstrip()
        heading = HEADING_RE.match(line)
        bullet = BULLET_RE.match(line)
        number = NUMBER_RE.match(line)
        if heading:
            end_para()
            end_list()
            blocks.append(("h", len(heading.group(1)), heading.group(2).strip()))
        elif bullet or number:
            now = "ul" if bullet else "ol"
            end_para()
            if now != kind:
                end_list()
                kind = now
            if number and not items:
                first = int(number.group(1))
            items.append((bullet or number).groups()[-1].strip())
        elif not line.strip():
            end_para()
            end_list()
        elif items and line[0].isspace():
            items[-1] += " " + line.strip()      # a wrapped list item
        else:
            end_list()
            para.append(line.strip())
    end_para()
    end_list()
    # "The new window" on its own above a list is the name of a section, also without a "#".
    for i, (block, after) in enumerate(zip(blocks, blocks[1:])):
        if block[0] == "p" and after[0] in ("ul", "ol") and len(block[1]) <= 60 and block[1][-1] not in ".!?:;,":
            blocks[i] = ("h", 2, block[1])
    return blocks


def inline(text):
    """Escape text; a `span` in backticks becomes <code>."""
    out = []
    for part in re.split(r"(`[^`]+`)", text):
        if len(part) > 2 and part.startswith("`") and part.endswith("`"):
            out.append("<code>%s</code>" % esc_text(part[1:-1]))
        else:
            out.append(esc_text(part))
    return "".join(out)


def render_blocks(blocks, heading_offset=0):
    out = []
    for block in blocks:
        if block[0] == "h":
            level = min(block[1] + heading_offset, 6)
            out.append("<h%d>%s</h%d>" % (level, inline(block[2]), level))
        elif block[0] == "p":
            out.append("<p>%s</p>" % inline(block[1]))
        else:
            start = ' start="%d"' % block[2] if block[0] == "ol" and block[2] != 1 else ""
            items = "\n".join("<li>%s</li>" % inline(i) for i in block[1])
            out.append("<%s%s>\n%s\n</%s>" % (block[0], start, items, block[0]))
    return "\n".join(out)


def blurb(blocks):
    """The first sentence of the notes, for the meta description. Empty if it is long."""
    for block in blocks:
        if block[0] == "p":
            text = block[1]
        elif block[0] in ("ul", "ol"):
            text = block[1][0]
        else:
            continue
        text = text.replace("`", "")
        match = re.match(r"(.+?[.!?])(?:\s|$)", text)
        sentence = match.group(1) if match else text
        return sentence if len(sentence) <= 160 else ""
    return ""


def without_title(blocks, version):
    """The blocks without a leading "# Lectern <version>" heading; the index shows the version itself."""
    if blocks and blocks[0][0] == "h" and blocks[0][1] == 1 and blocks[0][2] == "Lectern " + version:
        return blocks[1:]
    return blocks


# ------------------------------------------------------------------ pages

TOKENS = """\
    :root {
      color-scheme: light dark;
      --sans: system-ui, -apple-system, "SF Pro Text", "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
      --serif: ui-serif, "New York", "Iowan Old Style", Palatino, Georgia, serif;
      --mono: ui-monospace, "SF Mono", SFMono-Regular, Menlo, Consolas, monospace;
      --page: #fbf8f1;
      --fg: #161b29;
      --muted: #535b6e;
      --accent: #955000;
      --line: rgba(22, 27, 41, .12);
      --code: rgba(22, 27, 41, .07);
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --page: #0a0d16;
        --fg: #f4f1ea;
        --muted: #a5abbc;
        --accent: #f8ba58;
        --line: rgba(255, 255, 255, .12);
        --code: rgba(255, 255, 255, .09);
      }
    }"""

VERSION_CSS = """\
    * { box-sizing: border-box; }
    html { -webkit-text-size-adjust: 100%; }
    body {
      margin: 0;
      padding: 16px 18px 20px;
      background: var(--page);
      color: var(--fg);
      font: 14px/1.5 var(--sans);
    }
    h1 { margin: 0 0 2px; font: 600 20px/1.2 var(--serif); letter-spacing: -.01em; }
    h2, h3 { margin: 16px 0 6px; font-size: 15px; line-height: 1.3; }
    .date { margin: 0 0 12px; color: var(--muted); font-size: 13px; }
    p { margin: 0 0 10px; }
    ul, ol { margin: 0 0 10px; padding-left: 1.2em; }
    ol { padding-left: 1.6em; }
    li { margin: 0 0 5px; }
    code {
      padding: 1px 4px; border-radius: 4px; background: var(--code);
      font: .9em var(--mono); overflow-wrap: anywhere;
    }
    a { color: var(--accent); text-underline-offset: 2px; }
    a:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; border-radius: 3px; }
    footer { margin-top: 16px; padding-top: 10px; border-top: 1px solid var(--line); color: var(--muted); font-size: 13px; }
    footer a + a { margin-left: 14px; }
    @media (min-width: 720px) {
      body { padding: 56px 24px 72px; font-size: 17px; line-height: 1.65; }
      main, footer { max-width: 38rem; margin-left: auto; margin-right: auto; }
      h1 { font-size: 36px; margin-bottom: 4px; }
      h2 { font-size: 22px; margin: 1.8em 0 .5em; }
      h3 { font-size: 18px; margin: 1.5em 0 .4em; }
      .date { margin-bottom: 24px; font-size: 15px; }
      p { margin-bottom: 14px; }
      ul, ol { margin-bottom: 14px; }
      li { margin-bottom: 8px; }
      footer { margin-top: 40px; padding-top: 16px; font-size: 15px; }
    }"""


def date_html(date):
    if not date:
        return ""
    return '<p class="date"><time datetime="%s">%s</time></p>' % (esc(date[0]), esc_text(date[1]))


def version_page(version, blocks, date):
    canonical = "%s%s.html" % (RELEASES_URL, version)
    summary = "Lectern %s release notes" % version
    if date:
        summary += ", released " + date[1]
    summary += "."
    first = blurb(blocks)
    description = summary + (" " + first if first else "")
    if blocks and blocks[0][0] == "h" and blocks[0][1] == 1:
        head, rest = render_blocks(blocks[:1]), blocks[1:]
    else:
        head, rest = "<h1>Lectern %s</h1>" % esc_text(version), blocks
    parts = [head, date_html(date), render_blocks(rest)]
    body = "\n".join(part for part in parts if part)
    return """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Lectern {version} release notes</title>
  <meta name="description" content="{description}">
  <link rel="canonical" href="{canonical}">
  <link rel="icon" href="../images/icon-256.png">
  <style>
{tokens}
{css}
  </style>
</head>
<body>
<main>
{body}
</main>
<footer>
  <a href="{releases}">All releases</a>
  <a href="{guide}">Documentation</a>
  <a href="{site}">Website</a>
</footer>
</body>
</html>
""".format(version=esc(version), description=esc(description), canonical=esc(canonical),
           tokens=TOKENS, css=VERSION_CSS, body=body, releases=esc(RELEASES_URL),
           guide=esc(GUIDE_URL), site=esc(SITE))


INDEX_CSS = """\
    * { box-sizing: border-box; }
    html { -webkit-text-size-adjust: 100%; }
    body {
      margin: 0;
      background: var(--page);
      color: var(--fg);
      font: 16.5px/1.65 var(--sans);
      -webkit-font-smoothing: antialiased;
    }
    a { color: var(--accent); text-underline-offset: 2px; }
    a:focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; border-radius: 6px; }
    .sr { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
    .top {
      display: flex; align-items: center; gap: 10px;
      padding: 12px 20px;
      border-bottom: 1px solid var(--line);
    }
    .brand {
      display: flex; align-items: center; gap: 9px;
      color: var(--fg); text-decoration: none;
      font: 600 17px/1 var(--serif);
    }
    .brand img { width: 26px; height: 26px; border-radius: 7px; }
    .top nav { display: flex; gap: 2px; margin-left: auto; }
    .top nav a {
      padding: 8px 10px; border-radius: 999px;
      color: var(--muted); text-decoration: none; font-size: 14.5px; font-weight: 500;
    }
    .top nav a:hover { color: var(--fg); background: var(--code); }
    .wrap { width: min(52rem, calc(100% - 40px)); margin: 0 auto; }
    .intro { padding: 40px 0 28px; }
    h1 { margin: 0 0 12px; font-size: clamp(32px, 4vw, 44px); line-height: 1.08; letter-spacing: -.03em; }
    .lede { margin: 0; max-width: 42em; color: var(--muted); font-size: 18px; }
    .release { padding: 26px 0 28px; border-top: 1px solid var(--line); scroll-margin-top: 16px; }
    .meta { display: flex; flex-wrap: wrap; align-items: baseline; gap: 2px 14px; margin-bottom: 10px; }
    .meta h2 { margin: 0; font: 600 24px/1.2 var(--serif); letter-spacing: -.01em; }
    .meta h2 a { color: var(--fg); text-decoration-color: var(--line); text-decoration-thickness: 1px; }
    .meta h2 a:hover, .release:target .meta h2 a { color: var(--accent); text-decoration-color: currentColor; }
    .meta time, .meta .tag { color: var(--muted); font-size: 14.5px; }
    .meta .tag { color: var(--accent); font-weight: 600; }
    .notes > :last-child { margin-bottom: 0; }
    .notes p { margin: 0 0 .8em; }
    .notes h3, .notes h4, .notes h5 { margin: 1.2em 0 .4em; font-size: 17px; line-height: 1.3; }
    .notes ul, .notes ol { margin: 0 0 .8em; padding-left: 1.2em; }
    .notes ol { padding-left: 1.6em; }
    .notes li + li { margin-top: .4em; }
    code {
      padding: 1px 6px; border-radius: 6px; background: var(--code);
      font: .88em var(--mono); overflow-wrap: anywhere;
    }
    footer { padding: 24px 0 56px; border-top: 1px solid var(--line); color: var(--muted); font-size: 14.5px; }
    footer a { margin-right: 16px; white-space: nowrap; }
    @media (max-width: 420px) {
      .top { padding: 12px 14px; }
      .top nav a { padding: 8px 8px; font-size: 14px; }
      .meta h2 { font-size: 22px; }
    }
    @media (max-width: 359px) {
      .top nav .nav-site { display: none; }
    }
    @media (min-width: 760px) {
      .release { display: grid; grid-template-columns: 10.5rem minmax(0, 1fr); gap: 0 32px; padding: 32px 0 36px; }
      .meta { display: block; margin: 0; position: sticky; top: 24px; align-self: start; }
      .meta h2 { font-size: 26px; }
      .meta time, .meta .tag { display: block; }
      .meta .tag { margin-top: 2px; font-size: 13.5px; }
    }"""


def index_page(entries):
    """entries: list of (version, blocks, date), newest first."""
    latest = entries[0] if entries else None
    description = "What changed in every version of Lectern, newest first."
    if latest and latest[2]:
        description += " The latest is %s, released %s." % (latest[0], latest[2][1])
    elif latest:
        description += " The latest is %s." % latest[0]
    releases = []
    for position, (version, blocks, date) in enumerate(entries):
        notes = render_blocks(without_title(blocks, version), heading_offset=2)
        when = ""
        if date:
            when = '\n      <time datetime="%s">%s</time>' % (esc(date[0]), esc_text(date[1]))
        tag = '\n      <span class="tag">Latest</span>' if position == 0 else ""
        releases.append("""\
  <article class="release" id="v{v}">
    <div class="meta">
      <h2><a href="{v}.html"><span class="sr">Lectern </span>{v}</a></h2>{when}{tag}
    </div>
    <div class="notes">
{notes}
    </div>
  </article>""".format(v=esc(version), when=when, tag=tag, notes=notes))
    return """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Lectern release notes</title>
  <meta name="description" content="{description}">
  <link rel="canonical" href="{releases}">
  <meta property="og:type" content="website">
  <meta property="og:site_name" content="Lectern">
  <meta property="og:url" content="{releases}">
  <meta property="og:title" content="Lectern release notes">
  <meta property="og:description" content="{description}">
  <meta property="og:image" content="{og_image}">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="theme-color" content="#fbf8f1" media="(prefers-color-scheme: light)">
  <meta name="theme-color" content="#0a0d16" media="(prefers-color-scheme: dark)">
  <link rel="icon" href="../images/icon-256.png">
  <style>
{tokens}
{css}
  </style>
</head>
<body>
<header class="top">
  <a class="brand" href="../index.html"><img src="../images/icon-256.png" width="26" height="26" alt="">Lectern</a>
  <nav aria-label="Lectern">
    <a class="nav-site" href="../index.html">Website</a>
    <a href="../guide/index.html">Docs</a>
    <a href="{download}">Download</a>
  </nav>
</header>
<main class="wrap">
  <div class="intro">
    <h1>Release notes</h1>
    <p class="lede">What changed in each version of Lectern, newest first.</p>
  </div>
{releases_html}
</main>
<footer class="wrap">
  <a href="../index.html">Website</a>
  <a href="../guide/index.html">Documentation</a>
  <a href="{download}">Download</a>
  <a href="{github}">GitHub releases</a>
</footer>
</body>
</html>
""".format(description=esc(description), releases=esc(RELEASES_URL), og_image=esc(OG_IMAGE),
           tokens=TOKENS, css=INDEX_CSS, download=esc(DOWNLOAD_URL), github=esc(GITHUB_URL),
           releases_html="\n".join(releases))


# --------------------------------------------------------- download links

LINK_RE = re.compile(re.escape(GITHUB_URL) + r"/(?:latest/download|download/v[\d.]+)/(Lectern(?:-Intel)?)\.dmg")
FEEDS = {"Lectern": APPCAST, "Lectern-Intel": APPCAST.with_name("appcast-intel.xml")}


def newest(feed):
    """The newest version in a feed, or None if there is no feed or nothing in it."""
    if not feed.exists():
        return None
    found = re.findall(r"<sparkle:shortVersionString>([\d.]+)<", feed.read_text(encoding="utf-8"))
    return max(found, key=version_key, default=None)


def set_download_links():
    """Let every link to a disk image name the newest version in that Mac's feed."""
    versions = {name: newest(feed) for name, feed in FEEDS.items()}

    def link(match):
        version = versions[match.group(1)]
        return "%s/download/v%s/%s.dmg" % (GITHUB_URL, version, match.group(1)) if version else match.group(0)

    docs = ROOT / "docs"
    pages = [ROOT / "README.md", docs / "index.html", docs / "GUIDE.md"]
    pages += sorted((docs / "guide").glob("*.html")) + sorted((docs / "guide" / "sections").glob("*.md"))
    return sum(write_if_changed(p, LINK_RE.sub(link, p.read_bytes().decode("utf-8"))) for p in pages if p.exists())


# ------------------------------------------------------------------- main

def write_if_changed(path, content):
    data = content.encode("utf-8")
    if path.exists() and path.read_bytes() == data:
        return False
    path.write_bytes(data)
    return True


def main():
    argparse.ArgumentParser(
        description="Rebuild docs/releases/<version>.html and docs/releases/index.html "
                    "from docs/releases/*.md and the dates in docs/appcast.xml, and set the download links."
    ).parse_args()
    versions = find_versions()
    if not versions:
        raise SystemExit("no release notes found in %s" % RELEASES)
    dates = read_dates()
    waiting = [v for v in versions if v not in dates]
    if waiting:
        print("not in the appcast yet, so no page: " + ", ".join(waiting))
    entries = []
    for version in versions:
        if version in waiting:
            continue
        notes = (RELEASES / (version + ".md")).read_text(encoding="utf-8").strip()
        if not notes:
            # release.sh has checked the notes of the version it releases. Another version must not stop it.
            print("warning: skipped docs/releases/%s.md, it is empty" % version, file=sys.stderr)
            continue
        entries.append((version, parse_notes(notes), dates[version]))
    if not entries:
        raise SystemExit("no version in %s has notes in %s" % (APPCAST, RELEASES))
    changed = 0
    for version, blocks, date in entries:
        changed += write_if_changed(RELEASES / (version + ".html"), version_page(version, blocks, date))
    changed += write_if_changed(RELEASES / "index.html", index_page(entries))
    linked = set_download_links()
    undated = [v for v, _, d in entries if d is None]
    print("release pages built: the index and %d versions, %d files changed" % (len(entries), changed))
    print("download links: %d files changed" % linked)
    if undated:
        print("warning: the appcast has no readable pubDate for " + ", ".join(undated), file=sys.stderr)


if __name__ == "__main__":
    main()

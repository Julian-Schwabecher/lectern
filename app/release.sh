#!/bin/zsh
# Build a Lectern release zip and DMG, sign the zip with the Sparkle key in the login keychain,
# and add it to docs/appcast.xml. Write the notes first in docs/releases/<version>.md.
#   app/release.sh 0.0.12 11
# Then, in this order, so that the feed never names a file that is not there:
#   1. Commit app/Info.plist, docs/appcast.xml and docs/releases. Push the commit to a branch, not to main,
#      and wait for the Mac tests.
#   2. Publish the files, with the tag on that commit (without --target it lands on the main of before):
#        gh release create "v$VERSION" "app/build/Lectern-$VERSION.zip" "app/build/Lectern-$VERSION.dmg" "app/build/Lectern.dmg" --target "$(git rev-parse HEAD)" --title "Lectern $VERSION" --notes-file "docs/releases/$VERSION.md"
#   3. Push the same commit to main. GitHub Pages then serves the new feed.
# GitHub lists same-day releases by version, so each new short version must be
# greater than the last published one.
set -euo pipefail
HERE="${0:A:h}"
ROOT="${HERE:h}"
VERSION="${1:-}"
BUILD="${2:-}"
if [[ -z "$VERSION" || -z "$BUILD" ]]; then
  echo "usage: app/release.sh <short-version> <build-number>" >&2
  echo "example: app/release.sh 0.0.12 11" >&2
  exit 1
fi

NOTES_MD="$ROOT/docs/releases/$VERSION.md"
if [[ ! -f "$NOTES_MD" ]]; then
  echo "Write the release notes first: docs/releases/$VERSION.md" >&2
  exit 1
fi

# The notes, the version and the build number are looked at before any file changes.
python3 - "$NOTES_MD" "$ROOT/docs/appcast.xml" "$VERSION" "$BUILD" << 'PY'
import re
import sys
from pathlib import Path

notes_md, feed, version, build = sys.argv[1:]
notes = Path(notes_md).read_text(encoding="utf-8").strip()
if not notes:
    raise SystemExit(f"{notes_md} is empty")
if notes.splitlines()[0] != f"# Lectern {version}":
    raise SystemExit(f"{notes_md} does not start with: # Lectern {version}")
if "TODO" in notes:
    raise SystemExit(f"{notes_md} still has a TODO")
if not re.fullmatch(r"\d+\.\d+\.\d+", version) or not re.fullmatch(r"\d+", build):
    raise SystemExit(f"{version} ({build}) is not a version and a build number")

def numbers(version):
    return [int(part) for part in version.split(".")]

listed = re.findall(r"<sparkle:version>(\d+)</sparkle:version>\s*<sparkle:shortVersionString>([\d.]+)<", Path(feed).read_text(encoding="utf-8"))
for old_build, old in listed:
    if int(build) == int(old_build) or numbers(version) == numbers(old):
        raise SystemExit(f"appcast already lists build {old_build} ({old}). If it is not published yet, take its item out of docs/appcast.xml and run this again.")
    if int(build) < int(old_build) or numbers(version) < numbers(old):
        raise SystemExit(f"{version} ({build}) is not newer than {old} ({old_build}), so no Lectern would install it")
PY

/usr/bin/plutil -replace CFBundleShortVersionString -string "$VERSION" "$HERE/Info.plist"
/usr/bin/plutil -replace CFBundleVersion -string "$BUILD" "$HERE/Info.plist"

"$HERE/build.sh" --build-only

ZIP="$HERE/build/Lectern-$VERSION.zip"
rm -f "$ZIP"
# ditto keeps the symlinks inside Sparkle.framework. A zip that follows them breaks the signature.
ditto -c -k --sequesterRsrc --keepParent "$HERE/build/Lectern.app" "$ZIP"
"$HERE/dmg.sh" "$VERSION"

SIGN="$HERE/build/sparkle-2.11.0/bin/sign_update"
if [[ ! -x "$SIGN" ]]; then
  echo "Sparkle's sign_update is missing. Run app/build.sh once so the Sparkle tools are downloaded." >&2
  exit 1
fi
SIGNATURE="$("$SIGN" --account lectern -p "$ZIP")"
LENGTH="$(stat -f %z "$ZIP")"
DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
URL="https://github.com/Julian-Schwabecher/lectern/releases/download/v$VERSION/Lectern-$VERSION.zip"
NOTES_URL="https://julian-schwabecher.github.io/lectern/releases/$VERSION.html"
FULL_NOTES_URL="https://julian-schwabecher.github.io/lectern/releases/"

python3 - "$ROOT/docs/appcast.xml" "$VERSION" "$BUILD" "$DATE" "$URL" "$SIGNATURE" "$LENGTH" \
  "$NOTES_MD" "$NOTES_URL" "$FULL_NOTES_URL" "$ROOT/docs/releases/$VERSION.html" "$ROOT/docs/releases/index.html" << 'PY'
import html
import sys
from pathlib import Path

(path, version, build, date, url, signature, length,
 notes_md, notes_url, full_notes_url, notes_html, index_html) = sys.argv[1:]

notes = Path(notes_md).read_text().strip()
safe_notes = notes.replace("]]>", "]]]]><![CDATA[>")

def md_to_html(text: str) -> str:
    lines = text.splitlines()
    out = []
    in_list = False
    for raw in lines:
        line = raw.rstrip()
        if line.startswith("# "):
            if in_list:
                out.append("</ul>")
                in_list = False
            out.append(f"<h1>{html.escape(line[2:])}</h1>")
        elif line.startswith("- "):
            if not in_list:
                out.append("<ul>")
                in_list = True
            out.append(f"<li>{html.escape(line[2:])}</li>")
        elif not line:
            if in_list:
                out.append("</ul>")
                in_list = False
        else:
            if in_list:
                out.append("</ul>")
                in_list = False
            out.append(f"<p>{html.escape(line)}</p>")
    if in_list:
        out.append("</ul>")
    return "\n  ".join(out)

body = md_to_html(notes)
Path(notes_html).write_text(f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Lectern {html.escape(version)} release notes</title>
  <style>
    :root {{ color-scheme: light dark; }}
    body {{
      margin: 0;
      padding: 16px 18px 20px;
      font: 13px/1.45 -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
      color: CanvasText;
      background: Canvas;
    }}
    h1 {{ font-size: 16px; margin: 0 0 8px; }}
    p {{ margin: 0 0 10px; }}
    ul {{ margin: 0; padding-left: 1.2em; }}
    li {{ margin: 0 0 4px; }}
    a {{ color: LinkText; }}
  </style>
</head>
<body>
  {body}
  <p><a href="{html.escape(full_notes_url)}">All releases</a></p>
</body>
</html>
""")

# Keep the notes index listing every published version, newest first.
versions = sorted(
    (
        p.stem
        for p in Path(notes_html).parent.glob("*.html")
        if p.stem != "index" and all(part.isdigit() for part in p.stem.split("."))
    ),
    key=lambda v: [int(part) for part in v.split(".")],
    reverse=True,
)
items = "\n  ".join(f'<p><a href="{html.escape(v)}.html">Lectern {html.escape(v)}</a></p>' for v in versions)
Path(index_html).write_text(f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Lectern release notes</title>
  <style>
    :root {{ color-scheme: light dark; }}
    body {{
      margin: 0;
      padding: 24px;
      font: 16px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
      color: CanvasText;
      background: Canvas;
    }}
    h1 {{ font-size: 22px; margin: 0 0 12px; }}
    a {{ color: LinkText; }}
  </style>
</head>
<body>
  <h1>Lectern release notes</h1>
  {items}
  <p><a href="https://github.com/Julian-Schwabecher/lectern/releases">GitHub releases</a></p>
</body>
</html>
""")

text = Path(path).read_text()
item = f"""    <item>
      <title>Lectern {version}</title>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <pubDate>{date}</pubDate>
      <description sparkle:format="markdown"><![CDATA[
{safe_notes}
      ]]></description>
      <sparkle:releaseNotesLink>{notes_url}</sparkle:releaseNotesLink>
      <sparkle:fullReleaseNotesLink>{full_notes_url}</sparkle:fullReleaseNotesLink>
      <enclosure url="{url}" sparkle:edSignature="{signature}" length="{length}" type="application/octet-stream" />
    </item>
"""
needle = "  </channel>"
if needle not in text:
    raise SystemExit("appcast.xml has no channel close tag")
Path(path).write_text(text.replace(needle, item + needle, 1))
print(f"signed {url}")
print(f"appcast updated for {version} ({build})")
print(f"release notes {notes_url}")
PY

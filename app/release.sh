#!/bin/zsh
# Build a Lectern release zip and DMG, sign the zip with the Sparkle key in the login keychain,
# and add it to docs/appcast.xml. Publish both files with:
#   gh release create "v$VERSION" "app/build/Lectern-$VERSION.zip" "app/build/Lectern-$VERSION.dmg" "app/build/Lectern.dmg" --title "Lectern $VERSION" --notes-file "docs/releases/$VERSION.md"
# then commit docs/appcast.xml and docs/releases and push main so GitHub Pages serves the new feed.
# Write the notes first in docs/releases/<version>.md.
#   app/release.sh 0.0.12 11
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

cp "$ROOT/docs/appcast.xml" "$HERE/build/appcast.before.xml"
python3 - "$ROOT/docs/appcast.xml" "$VERSION" "$BUILD" "$DATE" "$URL" "$SIGNATURE" "$LENGTH" \
  "$NOTES_MD" "$NOTES_URL" "$FULL_NOTES_URL" << 'PY'
import sys
from pathlib import Path

(path, version, build, date, url, signature, length,
 notes_md, notes_url, full_notes_url) = sys.argv[1:]

notes = Path(notes_md).read_text().strip()
if not notes:
    raise SystemExit(f"{notes_md} is empty")
safe_notes = notes.replace("]]>", "]]]]><![CDATA[>")

text = Path(path).read_text(encoding="utf-8")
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
if f"<sparkle:version>{build}</sparkle:version>" in text:
    raise SystemExit(f"appcast already lists build {build}")
needle = "  </channel>"
if needle not in text:
    raise SystemExit("appcast.xml has no channel close tag")
Path(path).write_text(text.replace(needle, item + needle, 1), encoding="utf-8")
print(f"signed {url}")
print(f"appcast updated for {version} ({build})")
print(f"release notes {notes_url}")
PY

# docs/releases/<version>.html and the list of releases, from the notes and the dates in the feed. To build them
# all again, run python3 tools/build_releases.py alone. The feed must not name a page that is not there.
if ! python3 "$ROOT/tools/build_releases.py" || [[ ! -f "$ROOT/docs/releases/$VERSION.html" ]]; then
  cp "$HERE/build/appcast.before.xml" "$ROOT/docs/appcast.xml"
  echo "The page docs/releases/$VERSION.html could not be built, so docs/appcast.xml is as it was. Repair that and run this again." >&2
  exit 1
fi

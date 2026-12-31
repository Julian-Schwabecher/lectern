#!/bin/zsh
# Build a Lectern release zip and DMG, for Apple Silicon and for Intel Macs, have Apple notarize them, sign the zips with
# the Sparkle key in the login keychain, and add each to its own feed: docs/appcast.xml and docs/appcast-intel.xml. Write the notes first in docs/releases/<version>.md.
#   app/release.sh 0.0.12 11
# LECTERN_SIGN_IDENTITY names the Developer ID Application identity, LECTERN_NOTARY_PROFILE the notarytool profile.
# LECTERN_PROVISIONING_PROFILE is the path of the Developer ID provisioning profile. Without it the release has no link to the iPhone and iPad.
# app/NOTARIZING.md says how to get all three.
#   --continue        go on with the app that is built, after Apple took too long: no new build, no second upload
#   --not-notarized   a release with the ad-hoc signature, for as long as there is no Developer ID
# LECTERN_RELEASE_ARCHS="arm64" makes only the one for Apple Silicon, "x86_64" only the one for Intel Macs. Then it has to be
# set for --continue too.
# Then, in this order, so that the feed never names a file that is not there:
#   1. Commit app/Info.plist, docs/appcast.xml, docs/appcast-intel.xml, docs/releases, and README.md and the pages in docs/
#      whose download links now name this version. Push the commit to the branch mac-tests/<version>, not to main, and wait
#      for the Mac tests: a push to another branch starts none.
#   2. Publish the files, with the tag on that commit (without --target it lands on the main of before):
#        gh release create "v$VERSION" "app/build/Lectern-$VERSION.zip" "app/build/Lectern-$VERSION.dmg" "app/build/Lectern.dmg" "app/build/Lectern-Intel-$VERSION.zip" "app/build/Lectern-Intel-$VERSION.dmg" "app/build/Lectern-Intel.dmg" --target "$(git rev-parse HEAD)" --latest --title "Lectern $VERSION" --notes-file "docs/releases/$VERSION.md"
#      Add --draft for the first notarized release, and test it as app/NOTARIZING.md says before step 3.
#   3. Push the same commit to main and to the branch website. GitHub Pages serves docs/ of website, not of main, so that the
#      site and the guide are about the released version. Only this second push gives the new feeds to people's Lecterns:
#        git push --atomic origin HEAD:main HEAD:website
#      If main has a rule with required checks, whoever releases has to be allowed to bypass it: this commit has no Windows result.
#      It publishes all of docs/, so nothing in there may be about a Lectern for Windows that is not out yet (windows/RELEASING.md).
#      If it is refused, a release for Windows came in between: merge main, and begin again at step 1 with the tests.
# GitHub lists same-day releases by version, so each new short version must be
# greater than the last published one.
set -euo pipefail
HERE="${0:A:h}"
ROOT="${HERE:h}"
CONTINUE=""
NOTARIZE=1
case "${1:-}" in
  --continue) CONTINUE=1; shift ;;
  --not-notarized) NOTARIZE=""; shift ;;
esac
VERSION="${1:-}"
BUILD="${2:-}"
if [[ -z "$VERSION" || -z "$BUILD" || $# -gt 2 ]]; then
  echo "usage: app/release.sh [--continue | --not-notarized] <short-version> <build-number>" >&2
  echo "example: app/release.sh 0.0.12 11" >&2
  exit 1
fi

# Both versions have the same bundle ID and the same Sparkle key, so a zip in the wrong feed would be installed.
typeset -A APPS NAMES FEEDS
APPS=(arm64 "$HERE/build/Lectern.app" x86_64 "$HERE/build/intel/Lectern.app")
NAMES=(arm64 Lectern x86_64 Lectern-Intel)
FEEDS=(arm64 appcast.xml x86_64 appcast-intel.xml)
SITE="https://lecternrecord.app"
# The feeds keep their first address, which GitHub sends on to the site: every Lectern out there asks it, and it outlives the domain.
UPDATES="https://julian-schwabecher.github.io/lectern"
ARCHS=(${=LECTERN_RELEASE_ARCHS:-arm64 x86_64})
for arch in $ARCHS; do
  [[ -n "${APPS[$arch]:-}" ]] || { echo "LECTERN_RELEASE_ARCHS is arm64, x86_64 or both, not $arch." >&2; exit 1; }
done

NOTES_MD="$ROOT/docs/releases/$VERSION.md"
if [[ ! -f "$NOTES_MD" ]]; then
  echo "Write the release notes first: docs/releases/$VERSION.md" >&2
  exit 1
fi

# The notes, the version and the build number are looked at before any file changes.
for arch in $ARCHS; do
python3 - "$NOTES_MD" "$ROOT/docs/${FEEDS[$arch]}" "$VERSION" "$BUILD" << 'PY'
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
        raise SystemExit(f"{Path(feed).name} already lists build {old_build} ({old}). If it is not published yet, take its item out of docs/{Path(feed).name} and run this again.")
    if int(build) < int(old_build) or numbers(version) < numbers(old):
        raise SystemExit(f"{version} ({build}) is not newer than {old} ({old_build}), so no Lectern would install it")
PY
done

# So are the certificate, the login at Apple and the Sparkle key: the build takes long, and a release can't do without them.
if [[ -n "$NOTARIZE" ]]; then
  IDENTITY="${LECTERN_SIGN_IDENTITY:-}"
  if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]]; then
    echo "LECTERN_SIGN_IDENTITY is not set. It names the Developer ID Application identity; security find-identity -v -p codesigning lists what this Mac has." >&2
    echo "Without a Developer ID, app/release.sh --not-notarized $VERSION $BUILD makes a release that macOS blocks until it is allowed in Privacy & Security." >&2
    exit 1
  fi
  FOUND="$(security find-identity -v -p codesigning | grep -iF -- "$IDENTITY" | sed 's/^ *[0-9]*) *//' | sort -u)" || FOUND=""
  if [[ -z "$FOUND" ]]; then
    echo "The identity in LECTERN_SIGN_IDENTITY is not in the keychain, or its certificate is not valid. See: security find-identity -v -p codesigning" >&2
    exit 1
  fi
  if [[ "$FOUND" == *$'\n'* ]]; then
    echo "LECTERN_SIGN_IDENTITY fits more than one identity in the keychain. Use the long number in front of the right one: security find-identity -v -p codesigning" >&2
    exit 1
  fi
  if [[ "$FOUND" != *'"Developer ID Application: '* ]]; then
    echo "LECTERN_SIGN_IDENTITY is not a Developer ID Application identity. Apple notarizes no other kind." >&2
    exit 1
  fi
  export LECTERN_SIGN_IDENTITY
  if [[ "${LECTERN_CLOUD_ENVIRONMENT:-Production}" != Production ]]; then
    echo "LECTERN_CLOUD_ENVIRONMENT is $LECTERN_CLOUD_ENVIRONMENT. That is for tests on your own Mac: a release uses Production." >&2
    exit 1
  fi
  # With --continue the app is signed already, and check-signature.sh below looks at the profile in it.
  if [[ -z "$CONTINUE" && -n "${LECTERN_PROVISIONING_PROFILE:-}" ]]; then
    export LECTERN_PROVISIONING_PROFILE
    "$HERE/build.sh" --check-signing
  elif [[ -z "$CONTINUE" ]]; then
    echo "WARNING: LECTERN_PROVISIONING_PROFILE is not set, so this release will have no link to the iPhone and iPad. If the version before it has the link, everyone who uses it loses it. app/NOTARIZING.md says how to get a profile." >&2
  fi
  "$HERE/notarize.sh" --check
else
  echo "This release will not be notarized: macOS blocks it until it is allowed in Privacy & Security. If a notarized Lectern is out already, do not publish this one. It would be a step backwards for everyone who has that." >&2
  export LECTERN_SIGN_IDENTITY=-
  # An ad-hoc signature can't have the link, and sign.sh refuses a profile without a certificate.
  unset LECTERN_PROVISIONING_PROFILE LECTERN_CLOUD_ENVIRONMENT
fi
if [[ -n "${SPARKLE_KEY_FILE:-}" ]]; then
  [[ -r "$SPARKLE_KEY_FILE" ]] || { echo "The file in SPARKLE_KEY_FILE can't be read." >&2; exit 1; }
elif ! security find-generic-password -a lectern -s https://sparkle-project.org >/dev/null 2>&1; then
  echo "The Sparkle key is not in the keychain, so no Lectern would take this update. Without it there, SPARKLE_KEY_FILE names a file that holds it." >&2
  exit 1
fi
if [[ -n "$CONTINUE" ]]; then
  for arch in $ARCHS; do
  APP="${APPS[$arch]}"
  BUILT="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist" 2>/dev/null) ($(/usr/bin/plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist" 2>/dev/null))" || BUILT="missing"
  if [[ "$BUILT" != "$VERSION ($BUILD)" ]]; then
    echo "There is nothing to continue: ${APP#$ROOT/} is $BUILT, not $VERSION ($BUILD). Run this without --continue." >&2
    exit 1
  fi
  done
fi

FEEDS_BEFORE=""
# Whatever stops the release, both feeds are as they were.
stopped() {
  local code=$? arch with_apple=""
  [[ $code -ne 0 ]] || return 0
  for arch in $ARCHS; do
    [[ -z "$FEEDS_BEFORE" ]] || cp "$FEEDS_BEFORE/${FEEDS[$arch]}" "$ROOT/docs/${FEEDS[$arch]}"
    [[ ! -f "${APPS[$arch]}.submission" ]] || with_apple=1
  done
  if [[ $code -ne 65 && -n "$NOTARIZE" && -n "$with_apple" ]]; then   # 65: Apple refused it, so it needs a new build
    echo "The release is not finished, and the update feeds are as they were. To go on without a new build: app/release.sh --continue $VERSION $BUILD" >&2
  fi
}
trap stopped EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

/usr/bin/plutil -replace CFBundleShortVersionString -string "$VERSION" "$HERE/Info.plist"
/usr/bin/plutil -replace CFBundleVersion -string "$BUILD" "$HERE/Info.plist"

if [[ -z "$CONTINUE" ]]; then
  for arch in $ARCHS; do
    rm -f "${APPS[$arch]}.submission" "$HERE/build/${NAMES[$arch]}-$VERSION.dmg.submission"
    LECTERN_ARCH="$arch" "$HERE/build.sh" --build-only
  done
fi

# What Gatekeeper on another Mac will say. "accepted" alone is also the answer where Gatekeeper is off.
gatekeeper() {
  local said
  said="$(spctl "$@" 2>&1)" && [[ "$said" == *"source=Notarized Developer ID"* ]] && return 0
  print -r -- "$said" >&2
  echo "Gatekeeper does not take ${@[-1]:t} as notarized." >&2
  return 1
}

typeset -A SIGNATURES
for arch in $ARCHS; do
APP="${APPS[$arch]}"
NAME="${NAMES[$arch]}"
if [[ "$(/usr/bin/plutil -extract SUFeedURL raw "$APP/Contents/Info.plist")" != "$UPDATES/${FEEDS[$arch]}" ]]; then
  echo "${APP#$ROOT/} does not get its updates from ${FEEDS[$arch]}, so it is not the version for $arch." >&2
  exit 1
fi
if [[ -n "$NOTARIZE" ]]; then
  "$HERE/check-signature.sh" "$APP"
  if [[ -n "$CONTINUE" ]] && xcrun stapler validate "$APP" >/dev/null 2>&1; then
    echo "Lectern.app is notarized already."
  elif [[ -n "$CONTINUE" && -f "$APP.submission" ]]; then
    "$HERE/notarize.sh" --submission "$(<"$APP.submission")" "$APP"
  else
    "$HERE/notarize.sh" "$APP"
  fi
fi

# From here on the app has its ticket, so the zip and the disk image hold it too. Nothing may change the app any more.
ZIP="$HERE/build/$NAME-$VERSION.zip"
DMG="$HERE/build/$NAME-$VERSION.dmg"
rm -f "$ZIP"
# ditto keeps the symlinks inside Sparkle.framework. A zip that follows them breaks the signature.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
LECTERN_ARCH="$arch" "$HERE/dmg.sh" ${CONTINUE:+--continue} "$VERSION"
if [[ -n "$NOTARIZE" ]]; then
  gatekeeper -a -vvv -t exec "$APP"
  gatekeeper -a -t open --context context:primary-signature -v "$DMG"
  xcrun stapler validate "$APP"
  xcrun stapler validate "$DMG"
fi

SIGN="$HERE/build/sparkle-2.11.0/bin/sign_update"
if [[ ! -x "$SIGN" ]]; then
  echo "Sparkle's sign_update is missing. Run app/build.sh once so the Sparkle tools are downloaded." >&2
  exit 1
fi
# On a Mac without the key in its keychain, SPARKLE_KEY_FILE names a file that holds it.
if [[ -n "${SPARKLE_KEY_FILE:-}" ]]; then
  SIGNATURES[$arch]="$("$SIGN" --ed-key-file "$SPARKLE_KEY_FILE" -p "$ZIP")"
else
  SIGNATURES[$arch]="$("$SIGN" --account lectern -p "$ZIP")"
fi
done

# Only now, with every file made and signed, are the feeds written.
DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
NOTES_URL="$SITE/releases/$VERSION.html"
FULL_NOTES_URL="$SITE/releases/"

mkdir -p "$HERE/build/feeds.before"
for arch in $ARCHS; do cp "$ROOT/docs/${FEEDS[$arch]}" "$HERE/build/feeds.before/"; done
FEEDS_BEFORE="$HERE/build/feeds.before"
for arch in $ARCHS; do
ZIP="$HERE/build/${NAMES[$arch]}-$VERSION.zip"
URL="https://github.com/Julian-Schwabecher/lectern/releases/download/v$VERSION/${ZIP:t}"
LENGTH="$(stat -f %z "$ZIP")"
python3 - "$ROOT/docs/${FEEDS[$arch]}" "$VERSION" "$BUILD" "$DATE" "$URL" "${SIGNATURES[$arch]}" "$LENGTH" \
  "$NOTES_MD" "$NOTES_URL" "$FULL_NOTES_URL" << 'PY'
import sys
from pathlib import Path

(path, version, build, date, url, signature, length,
 notes_md, notes_url, full_notes_url) = sys.argv[1:]

notes = Path(notes_md).read_text().strip()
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
needle = "  </channel>"
if needle not in text:
    raise SystemExit(f"{path} has no channel close tag")
Path(path).write_text(text.replace(needle, item + needle, 1), encoding="utf-8")
print(f"signed {url}")
print(f"{Path(path).name} updated for {version} ({build})")
print(f"release notes {notes_url}")
PY
done

# docs/releases/<version>.html and the list of releases, from the notes and the dates in the feed, and the download links. To build them
# all again, run python3 tools/build_releases.py alone. The feed must not name a page that is not there.
if ! python3 "$ROOT/tools/build_releases.py" || [[ ! -f "$ROOT/docs/releases/$VERSION.html" ]]; then
  echo "The page docs/releases/$VERSION.html could not be built, so the update feeds are as they were. Repair that and run this again." >&2
  exit 1
fi

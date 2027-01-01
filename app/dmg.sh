#!/bin/zsh
# Package a built Lectern.app as a drag-to-Applications disk image.
#   app/dmg.sh 0.0.15
# Writes app/build/Lectern-$VERSION.dmg and app/build/Lectern.dmg.
# Build first: app/build.sh --build-only
# LECTERN_ARCH=x86_64 takes the version for Intel Macs, and writes Lectern-Intel-$VERSION.dmg and Lectern-Intel.dmg.
# With LECTERN_SIGN_IDENTITY the image is signed and notarized as well, and the app in it has to be stapled already.
#   --continue   keep an image that Apple has already, and only finish it, if it holds the app that is built now
set -euo pipefail
HERE="${0:A:h}"
CONTINUE=""
if [[ "${1:-}" == "--continue" ]]; then
  CONTINUE=1
  shift
fi
VERSION="${1:-}"
IDENTITY="${LECTERN_SIGN_IDENTITY:--}"
if [[ -z "$VERSION" ]]; then
  VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$HERE/Info.plist")"
fi
ARCH="${LECTERN_ARCH:-$([[ "$(/usr/sbin/sysctl -in sysctl.proc_translated)" == 1 ]] && echo arm64 || uname -m)}"
INTEL=""
if [[ "$ARCH" == x86_64 ]]; then INTEL=1; fi
APP="$HERE/build/${INTEL:+intel/}Lectern.app"
NAME="Lectern${INTEL:+-Intel}"
if [[ ! -d "$APP" ]]; then
  echo "Build Lectern.app first: app/build.sh --build-only" >&2
  exit 1
fi
if [[ -z "$INTEL" && ! -x "$APP/Contents/MacOS/fluidaudiocli" ]]; then
  echo "Lectern.app is missing fluidaudiocli. Run engine/install-agents.sh, then build again." >&2
  exit 1
fi
# Only the patched one says when it could not read a piece. Without that, lost words pass for silence.
if [[ -z "$INTEL" ]] && ! grep -q 'serve failed for' "$APP/Contents/MacOS/fluidaudiocli"; then
  echo "The fluidaudiocli in Lectern.app lacks engine/patches/fluidaudio-cohere-serve.patch. Delete vendor/FluidAudio/.build/release/fluidaudiocli, then build again. If that says the patch did not apply, FluidAudio has changed and the patch has to follow." >&2
  exit 1
fi
if [[ "$IDENTITY" != "-" ]]; then
  "$HERE/notarize.sh" --check
  if ! xcrun stapler validate "$APP" >/dev/null; then
    echo "Lectern.app has no ticket from Apple yet. Notarize it first: app/notarize.sh app/build/Lectern.app" >&2
    exit 1
  fi
  # Which app this is. The image is kept with the one it was made from: a new build can have the same version.
  CDHASH="$(codesign -d --verbose=3 "$APP" 2>&1 | sed -n 's/^CDHash=//p')"
  [[ -n "$CDHASH" ]] || { echo "The signature of Lectern.app can't be read." >&2; exit 1; }
fi

STAGE="$(mktemp -d)"
DMG_RW="$HERE/build/$NAME-$VERSION.rw.dmg"
DMG="$HERE/build/$NAME-$VERSION.dmg"
STABLE="$HERE/build/$NAME.dmg"
cleanup() { rm -rf "$STAGE" "$DMG_RW"; }
trap cleanup EXIT

# Only a finished image gets the name that the website links to.
finish() {
  cp "$DMG" "$STABLE"
  echo "Wrote $DMG"
  echo "Wrote $STABLE"
}
rm -f "$STABLE"
if [[ -n "$CONTINUE" && "$IDENTITY" != "-" && -f "$DMG" && -f "$DMG.submission" && "$(cat "$DMG.cdhash" 2>/dev/null)" != "$CDHASH" ]]; then
  echo "$DMG was made from another build of Lectern.app, so it is made again."
elif [[ -n "$CONTINUE" && "$IDENTITY" != "-" && -f "$DMG" && -f "$DMG.submission" ]]; then
  if ! xcrun stapler validate "$DMG" >/dev/null 2>&1; then
    "$HERE/notarize.sh" --submission "$(<"$DMG.submission")" "$DMG"
  fi
  finish
  exit 0
fi

ditto "$APP" "$STAGE/Lectern.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG_RW" "$DMG" "$DMG.submission" "$DMG.cdhash"
hdiutil create -volname "Lectern" -srcfolder "$STAGE" -ov -format UDRW -fs HFS+ "$DMG_RW" >/dev/null

MOUNT="$(mktemp -d)"
hdiutil attach -readwrite -noverify -noautoopen -mountpoint "$MOUNT" "$DMG_RW" >/dev/null
# A plain disk image still opens; the Finder layout is extra.
osascript <<EOF >/dev/null 2>&1 || true
tell application "Finder"
  tell disk "Lectern"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 720, 440}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 128
    set position of item "Lectern.app" of container window to {150, 170}
    set position of item "Applications" of container window to {370, 170}
    close
    open
    update without registering applications
    delay 1
  end tell
end tell
EOF
sync
hdiutil detach "$MOUNT" >/dev/null
hdiutil convert "$DMG_RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
if [[ "$IDENTITY" == "-" ]]; then
  echo "This disk image is not signed or notarized: LECTERN_SIGN_IDENTITY is not set."
else
  codesign --force --sign "$IDENTITY" --timestamp "$DMG"
  print -r -- "$CDHASH" > "$DMG.cdhash"
  "$HERE/notarize.sh" "$DMG"
fi
finish

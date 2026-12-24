#!/bin/zsh
# Package a built Lectern.app as a drag-to-Applications disk image.
#   app/dmg.sh 0.0.15
# Writes app/build/Lectern-$VERSION.dmg and app/build/Lectern.dmg.
# Build first: app/build.sh --build-only
set -euo pipefail
HERE="${0:A:h}"
VERSION="${1:-}"
if [[ -z "$VERSION" ]]; then
  VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$HERE/Info.plist")"
fi
APP="$HERE/build/Lectern.app"
if [[ ! -d "$APP" ]]; then
  echo "Build Lectern.app first: app/build.sh --build-only" >&2
  exit 1
fi
if [[ ! -x "$APP/Contents/MacOS/fluidaudiocli" ]]; then
  echo "Lectern.app is missing fluidaudiocli. Run install-agents.sh, then build again." >&2
  exit 1
fi
# Only the patched one says when it could not read a piece. Without that, lost words pass for silence.
if ! grep -q 'serve failed for' "$APP/Contents/MacOS/fluidaudiocli"; then
  echo "The fluidaudiocli in Lectern.app lacks patches/fluidaudio-cohere-serve.patch. Delete vendor/FluidAudio/.build/release/fluidaudiocli, then build again. If that says the patch did not apply, FluidAudio has changed and the patch has to follow." >&2
  exit 1
fi

STAGE="$(mktemp -d)"
DMG_RW="$HERE/build/Lectern-$VERSION.rw.dmg"
DMG="$HERE/build/Lectern-$VERSION.dmg"
STABLE="$HERE/build/Lectern.dmg"
cleanup() { rm -rf "$STAGE" "$DMG_RW"; }
trap cleanup EXIT

ditto "$APP" "$STAGE/Lectern.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG_RW" "$DMG" "$STABLE"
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
cp "$DMG" "$STABLE"
echo "Wrote $DMG"
echo "Wrote $STABLE"

#!/bin/zsh
# Sign everything in a built Lectern.app, what is inside first. build.sh runs this.
#   app/sign.sh app/build/Lectern.app
# LECTERN_SIGN_IDENTITY names a certificate in the keychain, as `security find-identity -v -p codesigning` shows it.
# Without one, or with -, the signature is ad hoc: enough for the Mac that built it, and no certificate is needed.
set -euo pipefail
HERE="${0:A:h}"
APP="${1:-}"
if [[ ! -f "$APP/Contents/Info.plist" ]]; then
  echo "usage: app/sign.sh <Lectern.app>" >&2
  exit 1
fi
IDENTITY="${LECTERN_SIGN_IDENTITY:--}"
BUNDLE_ID="$(/usr/bin/plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")"

# Apple's notary service wants the hardened runtime and a timestamp from its server. An ad hoc signature gets neither:
# the hardened runtime loads only libraries of the same team, and an ad hoc Sparkle.framework has no team.
HOW=() DOWNLOADER=() LECTERN=()
if [[ "$IDENTITY" != "-" ]]; then
  HOW=(--options runtime --timestamp)
  # As https://sparkle-project.org/documentation/sandboxing/#code-signing says. The others lose theirs there too:
  # Autoupdate comes with an application identifier that is Sparkle's, not ours.
  DOWNLOADER=(--preserve-metadata=entitlements)
  # The microphone, and the class times in Calendar: without these two, macOS refuses a hardened app without asking
  # the person. System audio (ScreenCaptureKit) has no entitlement. fluidaudiocli and embed need none.
  LECTERN=(--entitlements "$HERE/entitlements/Lectern.entitlements")
fi
sign() { codesign --force --sign "$IDENTITY" "${HOW[@]}" "$@" >/dev/null }

# No --deep: it would give every program inside the same entitlements.
for program in fluidaudiocli embed; do
  # An app built without vendor/FluidAudio has no fluidaudiocli.
  if [[ -e "$APP/Contents/MacOS/$program" ]]; then sign "$APP/Contents/MacOS/$program"; fi
done
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
sign "${DOWNLOADER[@]}" "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
sign "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
sign "$SPARKLE/Versions/B/Autoupdate"
sign "$SPARKLE/Versions/B/Updater.app"
sign "$SPARKLE"
# macOS remembers microphone and calendar access by this identifier (after an ad hoc rebuild it asks again).
sign --identifier "$BUNDLE_ID" "${LECTERN[@]}" "$APP"

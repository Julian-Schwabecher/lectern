#!/bin/zsh
# Sign everything in a built Lectern.app, what is inside first. build.sh runs this.
#   app/sign.sh app/build/Lectern.app
#   app/sign.sh --check <bundle ID>      only see whether an app with this bundle ID could be signed. build.sh asks before it compiles
# LECTERN_SIGN_IDENTITY names a certificate in the keychain, as `security find-identity -v -p codesigning` shows it.
# Without one, or with -, the signature is ad hoc: enough for the Mac that built it, and no certificate is needed.
# LECTERN_PROVISIONING_PROFILE is the path of a provisioning profile that lets this app use iCloud. Only with an identity and a profile
# does the app have the link to the iPhone and iPad: macOS ends an app at launch that asks for iCloud without one. app/NOTARIZING.md says how to get it.
# LECTERN_CLOUD_ENVIRONMENT=Development, with a development certificate and profile, makes a build for tests on your own Mac.
set -euo pipefail
HERE="${0:A:h}"
CHECK="" BUNDLE_ID=""
if [[ "${1:-}" == "--check" ]]; then CHECK=1 BUNDLE_ID="${2:-}"; fi
APP="${1:-}"
if [[ -n "$CHECK" && -z "$BUNDLE_ID" || -z "$CHECK" && ! -f "$APP/Contents/Info.plist" ]]; then
  echo "usage: app/sign.sh <Lectern.app>, or app/sign.sh --check <bundle ID>" >&2
  exit 1
fi
IDENTITY="${LECTERN_SIGN_IDENTITY:--}"
PROFILE="${LECTERN_PROVISIONING_PROFILE:-}"
CLOUD="${LECTERN_CLOUD_ENVIRONMENT:-Production}"
INFO="$HERE/Info.plist"
if [[ -z "$CHECK" ]]; then
  APP="${APP%/}"
  INFO="$APP/Contents/Info.plist"
  BUNDLE_ID="$(/usr/bin/plutil -extract CFBundleIdentifier raw "$INFO")"
fi

# All of this before anything is signed.
stop() { print -r -- "$1" >&2; exit 1 }
[[ "$CLOUD" == (Production|Development) ]] || stop "LECTERN_CLOUD_ENVIRONMENT is Production or Development, not $CLOUD."
CLOUD_ENTITLEMENTS=""
if [[ -n "$PROFILE" ]]; then
  [[ "$IDENTITY" != "-" ]] || stop "LECTERN_PROVISIONING_PROFILE is set and LECTERN_SIGN_IDENTITY is not. A profile only works with a certificate it holds."
  [[ -f "$PROFILE" && -r "$PROFILE" ]] || stop "The file in LECTERN_PROVISIONING_PROFILE can't be read: $PROFILE"
  CONTAINER="$(/usr/bin/plutil -extract LecternCloudContainer raw "$INFO")" || stop "$INFO names no iCloud container (LecternCloudContainer)."
  WRITE=()
  if [[ -z "$CHECK" ]]; then
    CLOUD_ENTITLEMENTS="$APP.entitlements"
    trap 'rm -f "$CLOUD_ENTITLEMENTS"' EXIT
    WRITE=("$HERE/entitlements/Lectern.entitlements" "$CLOUD_ENTITLEMENTS")
  fi
  python3 "$HERE/icloud_profile.py" sign "$PROFILE" "$BUNDLE_ID" "$CONTAINER" "$CLOUD" "$IDENTITY" "${WRITE[@]}"
elif [[ "$CLOUD" == Development ]]; then
  stop "LECTERN_CLOUD_ENVIRONMENT is Development, which needs a development profile in LECTERN_PROVISIONING_PROFILE."
fi
[[ -z "$CHECK" ]] || exit 0

# Apple's notary service wants the hardened runtime and a timestamp from its server. An ad hoc signature gets neither:
# the hardened runtime loads only libraries of the same team, and an ad hoc Sparkle.framework has no team.
HOW=() DOWNLOADER=() LECTERN=()
if [[ "$IDENTITY" != "-" ]]; then
  HOW=(--options runtime --timestamp)
  # As https://sparkle-project.org/documentation/sandboxing/#code-signing says. The others lose theirs there too:
  # Autoupdate comes with an application identifier that is Sparkle's, not ours.
  DOWNLOADER=(--preserve-metadata=entitlements)
  # The microphone, and the class times in Calendar: without these two, macOS refuses a hardened app without asking
  # the person. System audio (ScreenCaptureKit) has no entitlement. fluidaudiocli, embed and pdftext need none.
  LECTERN=(--entitlements "${CLOUD_ENTITLEMENTS:-$HERE/entitlements/Lectern.entitlements}")
fi
# Where macOS looks for the profile. It has to be there before the app is signed, which seals it. cat, because cp would also copy the mark of
# a download.
EMBEDDED="$APP/Contents/embedded.provisionprofile"
rm -f "$EMBEDDED"
if [[ -n "$PROFILE" ]]; then
  cat "$PROFILE" > "$EMBEDDED"
  chmod 644 "$EMBEDDED"
fi
sign() { codesign --force --sign "$IDENTITY" "${HOW[@]}" "$@" >/dev/null }

# No --deep: it would give every program inside the same entitlements. The profile is only for the app itself, so macOS would
# end any other program that asks for iCloud.
for program in fluidaudiocli embed pdftext; do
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
if [[ -n "$PROFILE" ]]; then
  echo "This build can link to the iPhone and iPad, through the $CLOUD environment of iCloud."
elif [[ "$IDENTITY" != "-" ]]; then
  echo "This build has no link to the iPhone and iPad: LECTERN_PROVISIONING_PROFILE is not set."
fi

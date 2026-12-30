#!/bin/zsh
# Does Lectern.app have the signature Apple's notary service asks for? Lists everything that is wrong, exit 1.
#   app/check-signature.sh app/build/Lectern.app
# Every program and library in it needs a Developer ID signature, the hardened runtime, a secure timestamp and the same
# team, and may not let a debugger in (get-task-allow). If the app may use iCloud, its provisioning profile has to allow exactly what it
# asks for, and nothing inside it may ask. Nothing is sent to Apple.
set -euo pipefail
HERE="${0:A:h}"
APP="${1:-}"
if [[ ! -d "$APP/Contents" ]]; then
  echo "usage: app/check-signature.sh <Lectern.app>" >&2
  exit 1
fi
APP="${APP:A}"
MAIN="Contents/MacOS/$(/usr/bin/plutil -extract CFBundleExecutable raw "$APP/Contents/Info.plist" 2>/dev/null)" || MAIN=""
EMBEDDED="$APP/Contents/embedded.provisionprofile"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
# Apple's marks in the certificate, not its name: anyone can make a certificate that is called Developer ID.
DEVELOPER_ID='=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
wrong=() teams=() count=0 cloud=""
while IFS= read -r -d '' file; do
  [[ "$(/usr/bin/file -b --mime-type "$file")" == *application/x-mach-binary* ]] || continue
  count=$((count + 1))
  name="${file#$APP/}"
  # A program for two processors has a signature for each.
  for arch in $(/usr/bin/lipo -archs "$file"); do
    what="$name ($arch)"
    if ! shown="$(codesign -dvv --arch "$arch" "$file" 2>&1)"; then
      wrong+=("$what: not signed")
      continue
    fi
    if [[ "$shown" == *$'\n'Signature=adhoc* ]]; then
      wrong+=("$what: ad hoc signature, not Developer ID")
    elif ! codesign --verify --arch "$arch" -R "$DEVELOPER_ID" "$file" 2>/dev/null; then
      wrong+=("$what: not a valid Developer ID signature")
    fi
    [[ "$shown" =~ 'flags=0x[0-9a-f]+\([^)]*runtime' ]] || wrong+=("$what: no hardened runtime")
    [[ "$shown" == *$'\n'Timestamp=* ]] || wrong+=("$what: no secure timestamp")
    team="${${shown#*$'\n'TeamIdentifier=}%%$'\n'*}"
    teams+=("$team")
    codesign -d --entitlements - --xml --arch "$arch" "$file" > "$TEMP/asks" 2>/dev/null || true
    debug="$(/usr/bin/plutil -extract 'com\.apple\.security\.get-task-allow' raw "$TEMP/asks" 2>/dev/null)" || debug=false
    [[ "$debug" == false ]] || wrong+=("$what: has the get-task-allow entitlement")
    # These need a profile, and only the app itself has a place for one.
    asks=""
    if grep -qE 'com\.apple\.(application-identifier|developer\.)' "$TEMP/asks"; then asks=1; fi
    if [[ "$name" != "$MAIN" ]]; then
      [[ -z "$asks" ]] || wrong+=("$what: has entitlements that only the app itself may have")
    elif [[ -n "$asks" && ! -f "$EMBEDDED" ]]; then
      wrong+=("$what: asks for iCloud without a provisioning profile, so macOS would not open the app")
    elif [[ -z "$asks" && -f "$EMBEDDED" ]]; then
      wrong+=("$what: does not ask for iCloud, and there is a provisioning profile")
    elif [[ -n "$asks" ]]; then
      cloud=1
      rm -f "$TEMP/certificate0"
      codesign -d --extract-certificates="$TEMP/certificate" --arch "$arch" "$file" 2>/dev/null || true
      if ! said="$(python3 "$HERE/icloud_profile.py" check "$EMBEDDED" \
        "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")" \
        "$(/usr/bin/plutil -extract LecternCloudContainer raw "$APP/Contents/Info.plist" 2>/dev/null || echo "(none in Info.plist)")" \
        "$TEMP/asks" "$TEMP/certificate0" 2>&1)"; then
        for line in "${(@f)said}"; do wrong+=("$what: $line"); done
      fi
    fi
  done
done < <(/usr/bin/find "$APP" -type f -print0)
while IFS= read -r -d '' file; do
  [[ "$file" == "$EMBEDDED" ]] || wrong+=("${file#$APP/}: a provisioning profile that is not the app's")
done < <(/usr/bin/find "$APP" -name '*.provisionprofile' -print0)
(( count )) || wrong+=("there is no program in it")
teams=("${(@uo)teams}")
(( ${#teams} <= 1 )) || wrong+=("signed by more than one team: ${(j:, :)teams}")
sealed="$(codesign --verify --deep --strict --all-architectures "$APP" 2>&1)" || wrong+=("the signature does not verify: ${sealed//$'\n'/, }")
if (( ${#wrong} )); then
  echo "${APP:t} does not have the signature Apple's notary service asks for:" >&2
  printf '  %s\n' "${wrong[@]}" >&2
  exit 1
fi
echo "${APP:t}: $count programs and libraries, all with a Developer ID signature of team ${teams[1]}, the hardened runtime and a secure timestamp"
if [[ -n "$cloud" ]]; then
  echo "It can link to the iPhone and iPad: its provisioning profile allows the iCloud container."
else
  echo "It has no link to the iPhone and iPad: it was signed without a provisioning profile."
fi

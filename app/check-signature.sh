#!/bin/zsh
# Does Lectern.app have the signature Apple's notary service asks for? Lists everything that is wrong, exit 1.
#   app/check-signature.sh app/build/Lectern.app
# Every program and library in it needs a Developer ID signature, the hardened runtime, a secure timestamp and the same
# team, and may not let a debugger in (get-task-allow). Nothing is sent to Apple.
set -euo pipefail
APP="${1:-}"
if [[ ! -d "$APP/Contents" ]]; then
  echo "usage: app/check-signature.sh <Lectern.app>" >&2
  exit 1
fi
APP="${APP:A}"
# Apple's marks in the certificate, not its name: anyone can make a certificate that is called Developer ID.
DEVELOPER_ID='=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
wrong=() teams=() count=0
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
    debug="$(codesign -d --entitlements - --xml --arch "$arch" "$file" 2>/dev/null \
      | /usr/bin/plutil -extract 'com\.apple\.security\.get-task-allow' raw - 2>/dev/null)" || debug=false
    [[ "$debug" == false ]] || wrong+=("$what: has the get-task-allow entitlement")
  done
done < <(/usr/bin/find "$APP" -type f -print0)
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

#!/bin/zsh
# Have Apple notarize a signed Lectern, and staple Apple's ticket to it, so that a Mac opens it without asking.
#   app/notarize.sh app/build/Lectern.app      also takes a .dmg or a .zip
#   app/notarize.sh --submission <id> <file>   go on with an upload that Apple has already
#   app/notarize.sh --check                    only see whether the tools and the profile work
# LECTERN_NOTARY_PROFILE names the profile in the keychain. Make it once: xcrun notarytool store-credentials
# LECTERN_NOTARY_TIMEOUT is how long to wait for Apple's answer, 1h unless it is set.
# The id of the upload goes into <file>.submission. Exit 75: there is no answer yet, and nothing has to be uploaded again.
# Exit 65: Apple refused it.
set -euo pipefail
PROFILE="${LECTERN_NOTARY_PROFILE:-}"
WAIT="${LECTERN_NOTARY_TIMEOUT:-1h}"
CHECK=""
ID=""
UUID='[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}'
usage() {
  echo "usage: app/notarize.sh [--submission <id>] <Lectern.app | file.dmg | file.zip>, or app/notarize.sh --check" >&2
  exit 1
}
case "${1:-}" in
  --check) CHECK=1; shift; [[ $# -eq 0 ]] || usage ;;
  --submission) ID="${2:-}"; [[ "$ID" =~ "^$UUID\$" ]] || usage; shift 2 ;;
esac
if [[ -z "$CHECK" ]]; then
  [[ $# -eq 1 ]] || usage
  FILE="${1%/}"
  [[ -e "$FILE" ]] || { echo "$FILE is not there." >&2; exit 1; }
  FILE="${FILE:A}"
  [[ "$FILE" == *.(app|dmg|zip) ]] || usage
fi

for tool in notarytool stapler; do
  if ! xcrun --find "$tool" >/dev/null 2>&1; then
    echo "This Mac has no $tool. Install Xcode or its command line tools: xcode-select --install" >&2
    exit 1
  fi
done
if [[ -z "$PROFILE" ]]; then
  echo "LECTERN_NOTARY_PROFILE is not set. It names the notarytool profile in the keychain; xcrun notarytool store-credentials makes one." >&2
  exit 1
fi
# The list of earlier uploads: the cheapest question that needs a login that works.
if ! xcrun notarytool history --keychain-profile "$PROFILE" --output-format plist >/dev/null; then
  echo "The notarytool profile in LECTERN_NOTARY_PROFILE does not work (see above), or Apple can't be reached. xcrun notarytool store-credentials makes a new one." >&2
  exit 1
fi
[[ -z "$CHECK" ]] || exit 0

if [[ -n "$ID" ]]; then
  ARRIVED=1
  print -r -- "$ID" > "$FILE.submission"
  xcrun notarytool wait "$ID" --keychain-profile "$PROFILE" --timeout "$WAIT" || true   # Apple is asked for the result below
else
  rm -f "$FILE.submission"
  UPLOAD="$FILE"
  if [[ "$FILE" == *.app ]]; then
    # Apple takes no bare app. This zip is only for the upload: the ticket goes on the app.
    TEMP="$(mktemp -d)"
    trap 'rm -rf "$TEMP"' EXIT
    UPLOAD="$TEMP/${FILE:t:r}.zip"
    ditto -c -k --sequesterRsrc --keepParent "$FILE" "$UPLOAD"
  fi
  echo "Uploading ${FILE:t} to Apple, then waiting up to $WAIT."
  # In its normal form, not JSON: this one tells how far it got, so the id is known when only the wait fails.
  # Apple gives the id before the upload, so it is kept only once the file has arrived.
  ARRIVED=""
  xcrun notarytool submit "$UPLOAD" --keychain-profile "$PROFILE" --wait --timeout "$WAIT" | while IFS= read -r line; do
    print -ru2 -- "$line"
    if [[ -z "$ID" && "$line" =~ "id: *($UUID)" ]]; then
      ID="$match[1]"
    fi
    if [[ -n "$ID" && "$line" == *"Successfully uploaded file"* ]]; then
      ARRIVED=1
      print -r -- "$ID" > "$FILE.submission"
    fi
  done || true
  if [[ -z "$ID" ]]; then
    echo "The upload of ${FILE:t} failed. If it may have arrived, xcrun notarytool history lists its id, for app/notarize.sh --submission." >&2
    exit 1
  fi
fi

# The exit status of a wait does not tell a refusal from an approval, so the result is read from Apple's record.
RESULT="$(xcrun notarytool info "$ID" --keychain-profile "$PROFILE" --output-format plist | /usr/bin/plutil -extract status raw -o - -)" || RESULT="unknown"
# Apple says "In Progress" of an upload that broke off as well, and would for ever. Only a verdict shows that it did arrive.
if [[ -z "$ARRIVED" && "$RESULT" != (Accepted|Invalid|Rejected) ]]; then
  echo "The upload of ${FILE:t} broke off, so Apple does not have all of it. Run this again to upload it again." >&2
  exit 1
fi
case "$RESULT" in
  Accepted) ;;
  Invalid|Rejected)
    echo "Apple refused ${FILE:t} ($RESULT). Its log:" >&2
    xcrun notarytool log "$ID" --keychain-profile "$PROFILE" >&2 ||
      echo "The log could not be fetched. Try: xcrun notarytool log $ID --keychain-profile <profile>" >&2
    rm -f "$FILE.submission"
    exit 65 ;;
  *)
    echo "Apple has ${FILE:t}, but there is no result yet (status: $RESULT). Do not upload it again. To go on:" >&2
    echo "  app/notarize.sh --submission $ID ${(q)FILE}" >&2
    exit 75 ;;
esac

if [[ "$FILE" == *.zip ]]; then
  echo "Apple accepted ${FILE:t}. A zip can't hold a ticket: staple what is in it, then zip that again."
  exit 0
fi
if ! xcrun stapler staple "$FILE" || ! xcrun stapler validate "$FILE"; then
  echo "Apple accepted upload $ID, but its ticket could not be stapled to ${FILE:t}. Either Apple can't be reached now, or the file is not the one that was uploaded. To try again:" >&2
  echo "  app/notarize.sh --submission $ID ${(q)FILE}" >&2
  exit 1
fi
echo "Notarized ${FILE:t}"

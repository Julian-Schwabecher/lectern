#!/bin/zsh -f
# The built app for GitHub's Macs: the kept one when nothing that goes into it has changed, a new one otherwise.
#   app/ci-build.sh --key   the name to keep it under
#   app/ci-build.sh         unpack app/build/app.tar if it is there, or else build the app and pack it
# Only the tests use it. A release is built by build.sh, always anew.
set -euo pipefail
HERE="${0:A:h}"
ROOT="${HERE:h}"
APP="$HERE/build/Lectern.app"
KEPT="$HERE/build/app.tar"
# No other setting of the Mac reaches the build, so none has to be in the key.
CLEAN=(/usr/bin/env -i "HOME=$HOME" "USER=$USER" "TMPDIR=${TMPDIR:-/tmp}" PATH=/usr/bin:/bin:/usr/sbin:/sbin)

if [[ "${1:-}" == "--key" ]]; then
  : "${ImageVersion:?GitHub sets this to the version of the Mac image}"
  # In a variable first, so that a tool that fails stops this and leaves no key.
  FROM="$(
    set -e
    $CLEAN "$HERE/build.sh" --inputs
    print -r -- "$ROOT" "$HOME" "$USER" "$ImageVersion"
    /usr/bin/sw_vers
    /usr/bin/uname -mr
    $CLEAN xcode-select -p
    $CLEAN xcodebuild -version
    $CLEAN xcrun --show-sdk-path
    $CLEAN xcrun --show-sdk-build-version
    $CLEAN swiftc --version 2>&1
  )"
  SUM="$(print -r -- "$FROM" | /usr/bin/shasum -a 256)"
  print "app-${SUM%% *}"
  exit 0
fi

# It empties app/build, where a developer's Mac may have a release.
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "This is for GitHub's Macs. Here: app/build.sh --build-only" >&2; exit 1 }
if [[ -f "$KEPT" ]]; then
  if /usr/bin/tar -xpf "$KEPT" -C "$HERE/build" && /usr/bin/codesign --verify --deep --strict "$APP" &&
    /usr/bin/cmp "$APP.inputs" <("$HERE/build.sh" --inputs); then
    echo "Took the kept app: nothing it is built from has changed."
    exit 0
  fi
  echo "::warning::The kept app is not what it should be, so it is built again."
fi

rm -rf "$HERE/build"
# What is not in the key can't be read or listed during the build, only seen to be there. Homebrew is not in it either.
RULES='(version 1)(allow default)(deny file-read-data (subpath "/opt/homebrew")'
for name in ${(f)"$("$HERE/build.sh" --not-inputs)"}; do
  [[ "$name" == app/build ]] || RULES+="(subpath \"$ROOT/$name\")"
done
for name in "$ROOT"/.*(N); do RULES+="(subpath \"$name\")"; done
RULES+=')'
/usr/bin/sandbox-exec -p "$RULES" $CLEAN "$HERE/build.sh" --build-only
/usr/bin/tar -cf "$KEPT" -C "$HERE/build" Lectern.app Lectern.app.inputs

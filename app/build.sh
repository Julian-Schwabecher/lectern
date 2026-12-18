#!/bin/zsh
# Build MeetingRecorder.app (Lectern's menu bar Record/Stop button) and install it to
# ~/Applications. Options:
#   --login       also start it at every login
#   --build-only  compile and sign, don't install
#   --when-idle   if a recording is in progress, wait for it to finish before installing
# Installing quits the running app, which would end a recording, so without
# --when-idle the script refuses to install while one is in progress.
set -euo pipefail
HERE="${0:A:h}"
# The bundle ID is what macOS remembers microphone and calendar access by: keep it the same across rebuilds.
BUNDLE_ID="${BUNDLE_ID:-com.$USER.meeting-recorder}"
MODE="${1:-}"
WORK="$HOME/Library/Application Support/MeetingRecorder"
OUT="$HERE/build/MeetingRecorder.app"
DEST="$HOME/Applications/MeetingRecorder.app"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
swiftc -O -framework Cocoa -framework AVFoundation -framework EventKit \
  "$HERE/main.swift" -o "$OUT/Contents/MacOS/MeetingRecorder"
cp "$HERE/Info.plist" "$OUT/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$OUT/Contents/Info.plist"
cp "$HERE/icon/Lectern.icns" "$OUT/Contents/Resources/Lectern.icns"
# Ad-hoc signature gives the app a stable identifier (macOS re-asks for the mic after a rebuild).
codesign --force --sign - --identifier "$BUNDLE_ID" "$OUT" >/dev/null
[[ "$MODE" == "--build-only" ]] && { echo "Built $OUT"; exit 0; }

# A recording in progress is a meeting-*.m4a in the app's work folder (no glob: zsh
# prints "no matches found" when the pattern matches nothing).
recording_in_progress() { ls "$WORK" 2>/dev/null | grep -q '^meeting-.*\.m4a$'; }

if recording_in_progress; then
  if [[ "$MODE" == "--when-idle" ]]; then
    echo "A recording is in progress; will install once it has been stopped and saved."
    while recording_in_progress; do sleep 30; done
    echo "Recording finished at $(date '+%H:%M'); installing."
  else
    echo "A recording is in progress ($WORK). Installing now would end it." >&2
    echo "Stop the recording first, or run: app/build.sh --when-idle" >&2
    exit 1
  fi
fi

mkdir -p "$HOME/Applications"
osascript -e 'quit app "MeetingRecorder"' 2>/dev/null || true
rm -rf "$DEST" && cp -R "$OUT" "$DEST"
echo "Installed $DEST"

if [[ "${1:-}" == "--login" ]]; then
  LABEL="$BUNDLE_ID"
  PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$DEST/Contents/MacOS/MeetingRecorder</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><false/>
</dict>
</plist>
EOF
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "Starts at login ($LABEL)"
else
  open "$DEST"
fi

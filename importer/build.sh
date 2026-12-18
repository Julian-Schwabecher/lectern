#!/bin/zsh
# Build VoiceMemoImporter.app, install it to ~/Applications, and run it every
# 5 minutes via launchd. After the FIRST install (and after any rebuild, since
# the ad-hoc signature changes) grant it Full Disk Access:
#   System Settings > Privacy & Security > Full Disk Access > + > ~/Applications/VoiceMemoImporter.app
# Pass --build-only to compile without installing.
set -euo pipefail
HERE="${0:A:h}"
OUT="$HERE/build/VoiceMemoImporter.app"
DEST="$HOME/Applications/VoiceMemoImporter.app"
LABEL="com.$USER.voicememo-import"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/meeting-transcriber.log"
MEETINGS_DIR="${MEETINGS_DIR:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/Meetings}"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS"
swiftc -O "$HERE/main.swift" -o "$OUT/Contents/MacOS/VoiceMemoImporter"
cp "$HERE/Info.plist" "$OUT/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleIdentifier -string "com.$USER.voicememo-importer" "$OUT/Contents/Info.plist"
codesign --force --sign - --identifier "com.$USER.voicememo-importer" "$OUT" >/dev/null 2>&1
[[ "${1:-}" == "--build-only" ]] && { echo "Built $OUT"; exit 0; }

mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
rm -rf "$DEST" && cp -R "$OUT" "$DEST"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$DEST/Contents/MacOS/VoiceMemoImporter</string></array>
  <key>EnvironmentVariables</key>
  <dict><key>MEETINGS_DIR</key><string>$MEETINGS_DIR</string></dict>
  <key>StartInterval</key><integer>300</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

# This Mac only pulls Voice Memos down from iCloud while the Voice Memos app is
# running (measured 2026-10-01: nothing arrived for 20 min until it was opened).
# Keep it open, hidden: start it if it isn't running; never touch it if it is.
SLABEL="com.$USER.voicememo-sync"
SPLIST="$HOME/Library/LaunchAgents/$SLABEL.plist"
cat > "$SPLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$SLABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/sh</string><string>-c</string>
    <string>pgrep -xq VoiceMemos || open -gj -a VoiceMemos</string>
  </array>
  <key>StartInterval</key><integer>300</integer>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
launchctl bootout "gui/$(id -u)/$SLABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$SPLIST"

echo "Installed $DEST, $LABEL (every 5 min) and $SLABEL (keeps Voice Memos open, hidden)"
echo "If the log says it cannot read the Voice Memos folder, grant Full Disk Access:"
echo "  System Settings > Privacy & Security > Full Disk Access > + > $DEST"

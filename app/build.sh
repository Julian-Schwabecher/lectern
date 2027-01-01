#!/bin/zsh
# Build Lectern.app and install it to ~/Applications. The app is the Dock icon, the menu bar
# mic, and the transcriber: the pipeline is copied into the bundle, and the installed app
# points its launchd agents at that copy.
#   --login       also start it at every login
#   --build-only  compile and sign, don't install
#   --inputs      only list what the app is built from, with checksums
#   --not-inputs  only list what it is not built from
#   --check-signing  build nothing, only see whether the certificate and the provisioning profile fit (app/sign.sh)
#   --when-idle   if a recording is in progress, wait for it to finish before installing
# Installing quits the running app, which would end a recording, so without
# --when-idle the script refuses to install while one is in progress.
# LECTERN_ARCH=x86_64 builds the version for Intel Macs, in app/build/intel, and LECTERN_ARCH=arm64 the one for Apple
# Silicon, in app/build. Without it, it is the one for this Mac.
set -euo pipefail
HERE="${0:A:h}"
ROOT="${HERE:h}"
ENGINE="$ROOT/engine"
# What the built app does not depend on. Everything else in the repo counts as an input, so a new file is one until it is
# listed here. ci-build.sh builds with these files out of reach: a listed file that the build does use can't get in unseen.
# ci-reports is where the tests on GitHub write their logs, after the app is built.
NOT_INPUTS=(docs README.md CONTRIBUTING.md SECURITY.md LICENSE bench examples ci-reports research_notes recovery vendor tools/demo
  app/build app/testbed app/testdata app/testbed.sh app/selftest.sh app/uitest.sh
  app/release.sh app/dmg.sh app/notarize.sh app/check-signature.sh app/NOTARIZING.md)
# Every input, with its checksum and its mode. The test bed compares this list with the one kept beside the app.
inputs() {
  local skip=(-path './.*' -o -name __pycache__ -o -name .DS_Store) name
  for name in $NOT_INPUTS; do skip+=(-o -path "./$name"); done
  (
    cd "$ROOT"
    # A link that leads nowhere (an editor's lock) can't be read, so it is no input.
    files() { /usr/bin/find . \( "${skip[@]}" \) -prune -o ! -type d ! \( -type l ! -exec /bin/test -e {} \; \) -print0 | LC_ALL=C /usr/bin/sort -z }
    files | /usr/bin/xargs -0 /usr/bin/shasum -a 256
    files | /usr/bin/xargs -0 /usr/bin/stat -f '%Sp>%Y  %N'
  )
}
case "${1:-}" in
  --inputs) inputs; exit 0 ;;
  --not-inputs) print -rl -- $NOT_INPUTS; exit 0 ;;
esac
# The bundle ID is what macOS remembers microphone and calendar access by, and the settings: keep it the same across rebuilds.
# It is in Info.plist, and app/bundle_id.swift takes over what was kept under the old one.
BUNDLE_ID="${BUNDLE_ID:-$(/usr/bin/plutil -extract CFBundleIdentifier raw "$HERE/Info.plist")}"
MODE="${1:-}"
# A Terminal that runs in Rosetta says x86_64 on a Mac with Apple Silicon.
MAC="$([[ "$(/usr/sbin/sysctl -in sysctl.proc_translated)" == 1 ]] && echo arm64 || uname -m)"
ARCH="${LECTERN_ARCH:-$MAC}"
[[ "$ARCH" == (arm64|x86_64) ]] || { echo "LECTERN_ARCH is arm64 or x86_64, not $ARCH." >&2; exit 1; }
if [[ "$ARCH" != "$MAC" && "$MODE" != "--build-only" ]]; then
  echo "This Mac is $MAC, so the Lectern for $ARCH is not installed on it. Add --build-only to build it." >&2
  exit 1
fi
INTEL=""
if [[ "$ARCH" == x86_64 ]]; then INTEL=1; fi
SUPPORT="$HOME/Library/Application Support"
OLD_SUPPORT="$SUPPORT/MeetingRecorder"
NEW_SUPPORT="$SUPPORT/Lectern"
OUT="$HERE/build/${INTEL:+intel/}Lectern.app"
DEST="$HOME/Applications/Lectern.app"

# Before the long part, not after it.
"$HERE/sign.sh" --check "$BUNDLE_ID"
[[ "$MODE" != "--check-signing" ]] || exit 0

# Listed before the first file is read: one that is edited during the build makes the app an old one.
INPUTS="$(inputs)"
rm -rf "$OUT" "$OUT.inputs"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources/Pipeline" "$OUT/Contents/Frameworks"
# Sparkle 2.11.0. The tarball is checked against the release checksum, then cached under app/build.
SPARKLE_VERSION=2.11.0
SPARKLE_SHA256=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
SPARKLE_DIR="$HERE/build/sparkle-$SPARKLE_VERSION"
if [[ ! -d "$SPARKLE_DIR/Sparkle.framework" ]]; then
  mkdir -p "$SPARKLE_DIR"
  SPARKLE_TGZ="$SPARKLE_DIR/Sparkle-$SPARKLE_VERSION.tar.xz"
  curl -fsSL -o "$SPARKLE_TGZ" \
    "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
  echo "$SPARKLE_SHA256  $SPARKLE_TGZ" | shasum -a 256 -c -
  tar -xf "$SPARKLE_TGZ" -C "$SPARKLE_DIR"
fi
# The released app has to launch on macOS 14, not only on the Mac that built it.
MACOS_TARGET=arm64-apple-macos14.0
if [[ -n "$INTEL" ]]; then MACOS_TARGET=x86_64-apple-macos14.0; fi
# -j compiles several files at a time. The compiler gets the same calls as without it, one after another.
swiftc -j "$(/usr/sbin/sysctl -n hw.ncpu)" -target "$MACOS_TARGET" -O -framework Cocoa -framework AVFoundation -framework EventKit \
  -framework Vision -framework PDFKit -framework ImageIO -framework UniformTypeIdentifiers \
  -framework ScreenCaptureKit -framework CoreMedia -framework CoreGraphics -framework CoreAudio \
  -framework Carbon -framework CryptoKit -framework Network -framework CloudKit -framework Security \
  -F "$SPARKLE_DIR" -framework Sparkle \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  "$HERE/main.swift" "$HERE/window.swift" "$HERE/glass.swift" "$HERE/onboarding.swift" "$HERE/tour.swift" "$HERE/downloads.swift" "$HERE/feedback.swift" "$HERE/bundle_id.swift" \
  "$HERE/schedule.swift" "$HERE/schedule_ocr.swift" "$HERE/schedule_review.swift" "$HERE/missed.swift" "$HERE/advanced.swift" "$HERE/demo.swift" \
  "$HERE/recording.swift" "$HERE/library.swift" "$HERE/correct.swift" "$HERE/word_offer.swift" "$HERE/speaker_names.swift" "$HERE/today.swift" "$HERE/activity.swift" "$HERE/week.swift" "$HERE/settings_window.swift" "$HERE/more_settings.swift" "$HERE/class_colour.swift" "$HERE/math.swift" "$HERE/system_audio.swift" "$HERE/mic_input.swift" "$HERE/key_clicks.swift" "$HERE/live_draft.swift" "$HERE/unsaved.swift" "$HERE/shared_names.swift" "$HERE/update.swift" "$HERE/icon_picker.swift" "$HERE/menu_bar.swift" "$HERE/menu_bar_editor.swift" "$HERE/cloud_clients.swift" "$HERE/lectern_cloud.swift" "$HERE/canvas.swift" "$HERE/hotkey.swift" "$HERE/dictionary.swift" "$HERE/languages.swift" "$HERE/naming_scheme.swift" "$HERE/google_calendar.swift" "$HERE/transfer.swift" "$HERE/hand_over.swift" "$HERE/factory_reset.swift" "$HERE/slides.swift" \
  "$HERE/phone_link_types.swift" "$HERE/phone_link.swift" "$HERE/phone_cloud.swift" "$HERE/phone_cloud_fake.swift" "$HERE/phone_inbox.swift" "$HERE/phone_card.swift" "$HERE/phone_timetable.swift" "$HERE/uitest.swift" \
  "$HERE/account_types.swift" "$HERE/account_client.swift" "$HERE/account_crypto.swift" "$HERE/account_sync.swift" "$HERE/account_sync_tests.swift" "$HERE/account_shelf.swift" "$HERE/account_page.swift" \
  -o "$OUT/Contents/MacOS/Lectern"
cp "$HERE/Info.plist" "$OUT/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$OUT/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleExecutable -string Lectern "$OUT/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleName -string Lectern "$OUT/Contents/Info.plist"
# The two versions have the same bundle ID, and only their feeds keep one from being updated to the other.
if [[ -n "$INTEL" ]]; then
  /usr/bin/plutil -replace SUFeedURL -string "https://julian-schwabecher.github.io/lectern/appcast-intel.xml" "$OUT/Contents/Info.plist"
fi
cp "$HERE/icon/Lectern.icns" "$OUT/Contents/Resources/Lectern.icns"
# The other colours of the icon, for the picker in Settings (icon_picker.swift)
mkdir -p "$OUT/Contents/Resources/Icons"
cp -R "$HERE/icon/tiles/11" "$HERE/icon/tiles/26" "$OUT/Contents/Resources/Icons/"
cp "$HERE/icon/palettes.tsv" "$OUT/Contents/Resources/Icons/palettes.tsv"
for f in account_shelf.py quick_start.py transcribe_meetings.py languages.py edits.py import_transfer.py accurate_worker.py models.py namer.py naming.py notes.py math_latex.py corrections.py slides.py word_doc.py cloud_clients.py runtime.py osdep.py models.json watchdog.sh install-accurate.sh install-runtime.sh accurate-tools.txt; do
  cp "$ENGINE/$f" "$OUT/Contents/Resources/Pipeline/$f"
done
# Speech on an Intel Mac. It is in both versions: transcribe_meetings.py names it, and is the same file in both.
if [[ -f "$ENGINE/intel_engine.py" ]]; then cp "$ENGINE/intel_engine.py" "$OUT/Contents/Resources/Pipeline/"; fi
# A file where Python would make its folder for compiled files, which would break the app's signature. The scripts turn these
# files off, but a pass of an older Lectern that runs during an update does not, and it goes on importing from the new app.
print "Not a folder, so that Python can't write compiled files into the app." > "$OUT/Contents/Resources/Pipeline/__pycache__"
chmod +x "$OUT/Contents/Resources/Pipeline/watchdog.sh" "$OUT/Contents/Resources/Pipeline/install-accurate.sh" \
  "$OUT/Contents/Resources/Pipeline/install-runtime.sh" \
  "$OUT/Contents/Resources/Pipeline/transcribe_meetings.py"
# FluidAudio needs the Neural Engine, so the version for Intel Macs is without it.
FLUID="$ROOT/vendor/FluidAudio/.build/release/fluidaudiocli"
if [[ -z "$INTEL" && ! -x "$FLUID" && -d "$ROOT/vendor/FluidAudio" ]]; then
  "$ENGINE/install-agents.sh"   # builds it, with the patch the draft needs
fi
if [[ -z "$INTEL" && -x "$FLUID" ]]; then
  cp "$FLUID" "$OUT/Contents/MacOS/fluidaudiocli"
  chmod +x "$OUT/Contents/MacOS/fluidaudiocli"
fi
# On-device sentence embedding, for sorting a recording into a class.
swiftc -target "$MACOS_TARGET" -O -framework NaturalLanguage -o "$OUT/Contents/MacOS/embed" "$ROOT/tools/embed.swift"
# The text of a PDF's pages, for matching a lecture to its slides.
swiftc -target "$MACOS_TARGET" -O -framework PDFKit -o "$OUT/Contents/MacOS/pdftext" "$ROOT/tools/pdftext.swift"
# ditto, not cp, keeps the framework symlinks.
ditto "$SPARKLE_DIR/Sparkle.framework" "$OUT/Contents/Frameworks/Sparkle.framework"
"$HERE/sign.sh" "$OUT"
print -r -- "$INPUTS" > "$OUT.inputs"
[[ "$MODE" == "--build-only" ]] && { echo "Built $OUT"; exit 0; }

# A live recording keeps its work file open. Closed leftovers from a crash, including
# empty meeting-*.m4a headers, are not a recording in progress. Microphone recordings
# are meeting-*.caf until Stop; system audio writes meeting-*.m4a.
recording_in_progress() {
  local dir file
  for dir in "$OLD_SUPPORT" "$NEW_SUPPORT"; do
    [[ -d "$dir" ]] || continue
    for file in "$dir"/meeting-*.m4a(N) "$dir"/meeting-*.caf(N) "$dir"/meeting-*.live.caf(N); do
      [[ -e "$file" ]] || continue
      if /usr/sbin/lsof -nP -- "$file" >/dev/null 2>&1; then
        return 0
      fi
    done
  done
  return 1
}

if recording_in_progress; then
  if [[ "$MODE" == "--when-idle" ]]; then
    echo "A recording is in progress; will install once it has been stopped and saved."
    while recording_in_progress; do sleep 30; done
    echo "Recording finished at $(date '+%H:%M'); installing."
  else
    echo "A recording is in progress ($NEW_SUPPORT). Installing now would end it." >&2
    echo "Stop the recording first, or run: app/build.sh --when-idle" >&2
    exit 1
  fi
fi

mkdir -p "$HOME/Applications"
osascript -e 'quit app "Lectern"' -e 'quit app "MeetingRecorder"' 2>/dev/null || true
# Files from before the rename. An empty Lectern folder (a self-test creates one) does not block the move.
if [[ -d "$OLD_SUPPORT" ]]; then
  mkdir -p "$NEW_SUPPORT"
  for name in "$OLD_SUPPORT"/*(N) "$OLD_SUPPORT"/.[!.]*(N); do
    [[ -e "$name" ]] || continue
    base="${name:t}"
    if [[ ! -e "$NEW_SUPPORT/$base" ]]; then
      mv "$name" "$NEW_SUPPORT/$base"
    fi
  done
  rmdir "$OLD_SUPPORT" 2>/dev/null || true
fi
if [[ ! -e "$NEW_SUPPORT/venv" && -d "$ROOT/vendor/venv" ]]; then
  mkdir -p "$NEW_SUPPORT"
  # A running accurate pass has the old venv open. Copy then, so that run can finish.
  if python3 -c 'import fcntl, os, sys
p=os.path.expanduser("~/Library/Caches/meeting-transcriber-nightly.lock")
try:
    fd=os.open(p, os.O_RDONLY)
except FileNotFoundError:
    sys.exit(1)
try:
    fcntl.flock(fd, fcntl.LOCK_EX|fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(0)
sys.exit(1)'; then
    echo "Accurate pass is running; copying its tools so that run can finish."
    cp -a "$ROOT/vendor/venv" "$NEW_SUPPORT/venv"
  else
    mv "$ROOT/vendor/venv" "$NEW_SUPPORT/venv"
  fi
fi
rm -rf "$DEST" "$HOME/Applications/MeetingRecorder.app"
cp -R "$OUT" "$DEST"
echo "Installed $DEST"
"$DEST/Contents/MacOS/Lectern" --install-pipeline

if [[ "${1:-}" == "--login" ]]; then
  LABEL="$BUNDLE_ID"
  PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$DEST/Contents/MacOS/Lectern</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><false/>
</dict>
</plist>
EOF
  # The login item from before the app had this ID. With both, Lectern would start twice.
  for OLD in com.julian.meeting-recorder "com.$USER.meeting-recorder"; do
    launchctl bootout "gui/$(id -u)/$OLD" 2>/dev/null || true
    rm -f "$HOME/Library/LaunchAgents/$OLD.plist"
  done
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "Starts at login ($LABEL)"
else
  open "$DEST"
fi

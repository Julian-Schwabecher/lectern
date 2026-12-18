#!/bin/zsh
# Build FluidAudio (if needed) and install a launchd agent that transcribes
# anything dropped into iCloud Drive/Meetings/Inbox whenever the Mac is awake.
set -euo pipefail

HERE="${0:A:h}"
LABEL="com.$USER.meeting-transcriber"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
MEETINGS_DIR="${MEETINGS_DIR:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/Meetings}"
LOG="$HOME/Library/Logs/meeting-transcriber.log"
# The agents run Homebrew's version-pinned Python (opt/python@3.X), not whatever `python3` is on
# PATH: on 2026-10-13 a brew upgrade left /opt/homebrew/bin/python3 unlinked and launchd could
# not start the transcriber for a week (exit 78); pyenv now makes `python3` Apple's 3.9.
PYTHON=""
for v in 3.14 3.13 3.12; do
  candidate="/opt/homebrew/opt/python@$v/bin/python$v"
  if [[ -x "$candidate" ]]; then PYTHON="$candidate"; break; fi
done
PYTHON="${PYTHON:-$(command -v python3)}"

if [[ ! -d "$HERE/vendor/FluidAudio" ]]; then
  git clone --depth 1 https://github.com/FluidInference/FluidAudio "$HERE/vendor/FluidAudio"
fi
if [[ ! -x "$HERE/vendor/FluidAudio/.build/release/fluidaudiocli" ]]; then
  (cd "$HERE/vendor/FluidAudio" && swift build -c release --product fluidaudiocli)
fi

# mlx-audio venv for the nightly accurate pass (Qwen3-ASR). Python 3.12: ML wheels lag newer Pythons.
if [[ ! -x "$HERE/vendor/venv/bin/python" ]]; then
  "$(command -v python3.12 || echo python3)" -m venv "$HERE/vendor/venv"
fi
"$HERE/vendor/venv/bin/pip" install -q -U mlx-audio soundfile sentencepiece

mkdir -p "$MEETINGS_DIR"/{Inbox,Transcripts,Processed,Vocab} "$HOME/Library/LaunchAgents"
# Seed per-class vocab files from vocab/, if any (never overwrites your edits). Examples to copy
# are in examples/vocab/.
for f in "$HERE"/vocab/*.txt(N); do
  [[ -e "$MEETINGS_DIR/Vocab/${f:t}" ]] || cp "$f" "$MEETINGS_DIR/Vocab/"
done
chmod +x "$HERE/transcribe_meetings.py" "$HERE/record-meeting" "$HERE/watchdog.sh"

# Claude (through the Claude Code CLI) is opt-in: CLASSIFIER=haiku sends ~1,000 words of a transcript to
# pick its class when the file name doesn't say, NOTES=1 writes study notes from transcripts. A new install
# stays local (rules, no notes); reinstalling keeps what the agent had (before these keys: haiku and notes on).
prev() {  # prev KEY DEFAULT_IF_THE_AGENT_EXISTS_WITHOUT_IT
  [[ -f "$PLIST" ]] || return 1
  /usr/bin/plutil -extract "EnvironmentVariables.$1" raw "$PLIST" 2>/dev/null || print -r -- "$2"
}
CLASSIFIER="${CLASSIFIER:-$(prev CLASSIFIER haiku || print rules)}"
NOTES="${NOTES:-$(prev NOTES 1 || print 0)}"
# The GPU host for the accurate pass, kept from the nightly agent unless given.
ACCURATE_HOST="${ACCURATE_HOST:-$(/usr/bin/plutil -extract EnvironmentVariables.ACCURATE_HOST raw "$HOME/Library/LaunchAgents/$LABEL.nightly.plist" 2>/dev/null || true)}"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$PYTHON</string>
    <string>$HERE/transcribe_meetings.py</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>MEETINGS_DIR</key><string>$MEETINGS_DIR</string>
    <key>DIARIZER</key><string>${DIARIZER:-pyannote}</string>
    <key>ASR_MODEL</key><string>${ASR_MODEL:-v2}</string>
    <key>CLASSIFIER</key><string>$CLASSIFIER</string>
    <key>NOTES</key><string>$NOTES</string>
  </dict>
  <!-- Run when something lands in the Inbox, at login/wake, and every 10 min as a fallback. -->
  <key>WatchPaths</key><array><string>$MEETINGS_DIR/Inbox</string></array>
  <key>StartInterval</key><integer>600</integer>
  <key>RunAtLoad</key><true/>
  <key>Nice</key><integer>5</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF

# Nightly accurate pass: checks every 30 min; the script itself only works
# between NIGHT_START and NIGHT_END o'clock (default 1-7) and only on AC power,
# unless ACCURATE_HOST names a GPU machine to run it on (then whenever a draft waits).
NLABEL="$LABEL.nightly"
NPLIST="$HOME/Library/LaunchAgents/$NLABEL.plist"
cat > "$NPLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$NLABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$PYTHON</string>
    <string>$HERE/transcribe_meetings.py</string>
    <string>--nightly</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>MEETINGS_DIR</key><string>$MEETINGS_DIR</string>
    <key>DIARIZER</key><string>${DIARIZER:-pyannote}</string>
    <key>NIGHT_START</key><string>${NIGHT_START:-1}</string>
    <key>NIGHT_END</key><string>${NIGHT_END:-7}</string>
    <key>ACCURATE_HOST</key><string>$ACCURATE_HOST</string>
    <key>CLASSIFIER</key><string>$CLASSIFIER</string>
    <key>NOTES</key><string>$NOTES</string>
  </dict>
  <key>StartInterval</key><integer>1800</integer>
  <key>Nice</key><integer>10</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF

for l in "$LABEL" "$NLABEL"; do
  launchctl bootout "gui/$(id -u)/$l" 2>/dev/null || true
done
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl bootstrap "gui/$(id -u)" "$NPLIST"
echo "Installed $LABEL and $NLABEL"
# Watchdog (plain zsh, no Homebrew): notifies when recordings get stuck or an agent can't start.
"$HERE/watchdog.sh" --install
echo "  Inbox:       $MEETINGS_DIR/Inbox"
echo "  Transcripts: $MEETINGS_DIR/Transcripts"
echo "  Log:         $LOG"
echo "  Claude:      CLASSIFIER=$CLASSIFIER NOTES=$NOTES (CLASSIFIER=rules NOTES=0 keeps everything on this Mac)"
echo "Tip: to have the Mac wake for the nightly pass: sudo pmset repeat wakeorpoweron MTWRFSU 01:30:00"

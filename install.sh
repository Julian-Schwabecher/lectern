#!/bin/zsh
# Lectern's installer: build the app, with no options.
#   - checks for the Command Line Tools
#   - builds FluidAudio (the draft CLI and speaker labels) into the app, except on an Intel Mac, which can't use it
#   - builds Lectern.app (the Dock app, the menu bar, and the transcriber) and starts it at login
#   - the app loads its own launchd agents and the watchdog, keeping settings already saved
# After the app is built, Lectern itself installs its private Python and ffmpeg, and downloads
# the models it needs. Homebrew and the system Python are left alone.
# Every choice lives in the app: Set up… (folder, models), Settings (timing, GPU machine,
# Claude) and Advanced settings… (tuning). The app also installs the accurate pass's tools (engine/install-accurate.sh)
# when Set up… asks for them.
# Re-running it is safe: an agent that exists keeps its settings; only its program paths are refreshed.
set -euo pipefail

HERE="${0:A:h}"
LABEL="com.$USER.meeting-transcriber"
AGENTS="$HOME/Library/LaunchAgents"
LOG="$HOME/Library/Logs/meeting-transcriber.log"
SETUP="$HOME/Library/Application Support/Lectern/setup.json"
OLD_SETUP="$HOME/Library/Application Support/MeetingRecorder/setup.json"

# FluidAudio CLI, copied into the app. The app installs Python, ffmpeg, and the models.
"$HERE/engine/install-agents.sh"

# The app moves Application Support/MeetingRecorder to Lectern, then writes the agents.
if ! "$HERE/app/build.sh" --login; then
  echo "The app was built but not installed (see above). Run app/build.sh --login when it can be." >&2
  exit 1
fi
[[ -f "$SETUP" ]] || SETUP="$OLD_SETUP"
APP_BIN="$HOME/Applications/Lectern.app/Contents/MacOS/Lectern"
if [[ -f "$SETUP" && -x "$APP_BIN" ]]; then
  "$APP_BIN" --apply-setup || echo "Could not apply the choices in $SETUP: open Set up… in the app." >&2
fi
MEETINGS_DIR=""
if [[ -f "$AGENTS/$LABEL.plist" ]]; then
  MEETINGS_DIR="$(/usr/bin/plutil -extract EnvironmentVariables.MEETINGS_DIR raw "$AGENTS/$LABEL.plist" 2>/dev/null || true)"
fi

echo
echo "Lectern is installed. It is the app in the Dock and the microphone in the menu bar."
echo "  Set up…              where recordings go, the models, and the 1:30 wake"
echo "  Settings → General   when to transcribe, a GPU machine, Claude, class schedule, word lists"
echo "  Advanced settings…   speaker labels, sorting thresholds, the watchdog"
if [[ -n "$MEETINGS_DIR" ]]; then
  echo "  Recordings: $MEETINGS_DIR/Inbox   Log: $LOG"
else
  echo "  Log: $LOG"
fi

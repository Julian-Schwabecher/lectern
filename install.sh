#!/bin/zsh
# Lectern's installer: the least needed to get a first transcript, with no options.
#   - checks for the Command Line Tools, Homebrew's Python 3.12+ and ffmpeg (installs the last two with brew)
#   - builds FluidAudio (the draft model and speaker labels)
#   - builds Lectern.app (the Dock app, the menu bar, and the transcriber) and starts it at login
#   - the app loads its own launchd agents and the watchdog, keeping settings already saved
# Every choice lives in the app: Set up… (folder, models), More settings… (timing, GPU machine,
# Claude) and Advanced settings… (tuning). The app also installs the accurate pass's tools (install-accurate.sh)
# when Set up… asks for them.
# Re-running it is safe: an agent that exists keeps its settings; only its program paths are refreshed.
set -euo pipefail

HERE="${0:A:h}"
LABEL="com.$USER.meeting-transcriber"
AGENTS="$HOME/Library/LaunchAgents"
LOG="$HOME/Library/Logs/meeting-transcriber.log"
SETUP="$HOME/Library/Application Support/Lectern/setup.json"
OLD_SETUP="$HOME/Library/Application Support/MeetingRecorder/setup.json"

# Python, ffmpeg, FluidAudio. The app installs the agents from the pipeline inside the bundle.
"$HERE/install-agents.sh"

# The app moves Application Support/MeetingRecorder to Lectern, then writes the agents.
if ! "$HERE/app/build.sh" --login; then
  echo "The app was built but not installed (see above). Run app/build.sh --login when it can be." >&2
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
echo "  More settings…       when to transcribe, a GPU machine, Claude, class schedule, word lists"
echo "  Advanced settings…   speaker labels, sorting thresholds, the watchdog"
if [[ -n "$MEETINGS_DIR" ]]; then
  echo "  Recordings: $MEETINGS_DIR/Inbox   Log: $LOG"
else
  echo "  Log: $LOG"
fi

#!/bin/zsh -f
# film.sh <folder> <take>…: films the takes of this folder (record, study) with made-up lectures.
# The app is a test copy: no Dock icon, no focus, no sound, and its window is far off the screen.
#   APP=…/Lectern.app   another build than app/build/Lectern.app
#   DARK=1              the dark look
set -euo pipefail
HERE="${0:A:h}" ROOT="${0:A:h:h:h}"
APP="${APP:-$ROOT/app/build/Lectern.app}"
mkdir -p "$1"; OUT="${1:A}"; shift
# While the display sleeps, macOS draws every window only once a second.
/usr/bin/caffeinate -u -t 5 &
/usr/bin/caffeinate -d -w $$ &
FX="" CLOCK="" FILMING=""
clean() {
  if [[ -n "$FILMING" ]]; then kill "$FILMING" 2>/dev/null || true; fi
  if [[ -n "$FX" ]]; then rm -rf -- "$FX"; fi
  if [[ -n "$CLOCK" ]]; then rm -rf -- "$CLOCK"; fi
}
trap clean EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
sleep 1
CLOCK="$(mktemp -d "${TMPDIR:-/tmp}/lectern-clock.XXXXXX")"
clang -O2 -dynamiclib -o "$CLOCK/clock.dylib" "$HERE/clock.c"
# A copy with an ID of its own, so that it neither reads nor changes the settings of the Lectern on this Mac.
/bin/cp -c -R "$APP" "$CLOCK/Lectern.app"
/usr/bin/plutil -replace CFBundleIdentifier -string com.lectern.film "$CLOCK/Lectern.app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier com.lectern.film "$CLOCK/Lectern.app" 2>/dev/null
/usr/bin/defaults delete com.lectern.film 2>/dev/null || true
export FILM_MICROPHONE="MacBook Pro Microphone"
for take in "$@"; do
  # The search comes after the lecture that `record` shows.
  AT=10:55:00; [[ $take != record ]] || AT=10:01:40
  export FILM_NOW="$(/bin/date -j -f '%Y-%m-%d %H:%M:%S' "2026-11-04 $AT" +%s)"   # a Wednesday
  FX="$(mktemp -d "${TMPDIR:-/tmp}/lectern-film.XXXXXX")"
  python3 "$HERE/fixtures.py" "$FX"
  # The microphone hears this. It makes the sound level move as it does in a lecture.
  /usr/bin/say -o "$FX/mic.aiff" "Good morning. [[slnc 500]] Today we finally get to the [[volm 0.5]] chain rule. [[slnc 700]] [[volm 1.0]] Last time we differentiated sine and cosine, and we could only do it because we had the squeeze theorem. [[slnc 900]] [[volm 0.6]] So what do we do with sine of x squared? [[slnc 800]] [[volm 1.0]] One function sits inside the other. [[slnc 600]] [[volm 0.7]] We take the derivative of the outside, [[slnc 300]] [[volm 1.0]] and then we multiply by the derivative of the inside."
  ffmpeg -nostdin -v error -i "$FX/mic.aiff" -af "volume=-26dB,apad=pad_dur=30" -ar 16000 -ac 1 "$FX/mic.wav"
  # Where the sentence starts that the film plays.
  SAID="$(python3 -c 'import glob,json,sys; print(next(w["start"] for t in json.load(open(glob.glob(sys.argv[1])[0]))["turns"] for w in t["words"] if w["text"] == "That"))' "$FX/later/Calculus/*.json")"
  sed -e "s|@FX@|$FX|g" -e "s|@SAID@|$SAID|" ${DARK:+-e "s|^\(film .*\)|\1 dark|"} "$HERE/$take.txt" > "$FX/script.txt"
  env DYLD_INSERT_LIBRARIES="$CLOCK/clock.dylib" CANVAS_FILE="$FX/none-canvas.json" CLOUD_CLIENTS="$FX/none-cloud.json" MEETINGS_DIR="$FX/meetings" WORK_DIR="$FX/work" \
    LECTERN_SUPPORT="$FX/work" CACHES_DIR="$FX/caches" LAUNCH_AGENTS_DIR="$FX/agents" SETUP_FILE="$FX/setup.json" WATCHDOG="$FX/watchdog.sh" \
    NAMING_CONFIG="$FX/naming.json" MODEL_CONFIG="$FX/models-choice.json" FLUIDAUDIO_MODELS="$FX/fluid" HUGGINGFACE_HUB_CACHE="$FX/hf" \
    TRANSCRIBER="$ROOT/engine/transcribe_meetings.py" LIVE_DRAFT=0 LECTERN_TEST_LID=open LECTERN_FILE_MIC="$FX/mic.wav" \
    "$CLOCK/Lectern.app/Contents/MacOS/Lectern" --uitest-ui "$FX/ui" --script "$FX/script.txt" \
    -reminderOn NO -menuBarOn NO -missedSince 0 -recordHotKeyCode -1 -recordHotKeyModifiers 0 & FILMING=$!
  wait $FILMING || { python3 -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1]))["problems"]))' "$FX/ui/steps.json"; exit 1; }
  mv "$FX/ui/$take.mov" "$FX/ui/$take.json" "$OUT/"
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("%s: %.1f s, %d frames, %d dropped" % (d["name"], d["seconds"], d["frames"], d["dropped"]))' "$OUT/$take.json"
  FILMING=""
  rm -rf -- "${FX:?}"; FX=""
done

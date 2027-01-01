#!/bin/zsh -f
# Programmatic Lectern tests. Isolated from the installed app: temp Meetings folder,
# temp work dir, no launchd kick, window stays off screen.
#   app/uitest.sh                         flow + transcribe + UI click-through + speed
#   app/uitest.sh flow [audio-file]       play a file through the mic recorder and check the save
#   app/uitest.sh ui                      click through the window, write pictures and timings
#   app/uitest.sh speed                   time page clicks, three runs
#   app/uitest.sh core                    the existing fast self-test
#   --fast                                write the file mic as fast as it can be read
#   --live                                keep the live draft on during flow
#   --no-transcribe                       skip the fast pass after flow
#   --realtime                            pace the file mic like a live microphone
set -u
HERE="${0:A:h}"
ROOT="${HERE:h}"
BIN="$HERE/build/Lectern.app/Contents/MacOS/Lectern"
CMD="${1:-all}"
shift $(( $# > 0 ? 1 : 0 )) || true

FAST=0 LIVE=0 TRANSCRIBE=1 REALTIME=0
AUDIO=""
ARGS=()
for a in "$@"; do
  case "$a" in
    --fast) FAST=1 ;;
    --live) LIVE=1 ;;
    --no-transcribe) TRANSCRIBE=0 ;;
    --realtime) REALTIME=1; FAST=0 ;;
    --*) ARGS+=("$a") ;;
    *) if [[ -z "$AUDIO" && -f "$a" ]]; then AUDIO="$a"; else ARGS+=("$a"); fi ;;
  esac
done

need_build() {
  if [[ ! -x "$BIN" ]]; then
    "$HERE/build.sh" --build-only
  fi
}

support_src() {
  print "$HOME/Library/Application Support/Lectern"
}

prepare_env() {
  OUT="${UITEST_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/lectern-uitest.XXXXXX")}"
  mkdir -p "$OUT/meetings/Inbox" "$OUT/meetings/Transcripts" "$OUT/meetings/Vocab" \
    "$OUT/work" "$OUT/caches" "$OUT/agents" "$OUT/flow" "$OUT/ui" "$OUT/speed"
  print -l '#!/bin/zsh -f' 'print "All good."' > "$OUT/watchdog.sh"
  chmod +x "$OUT/watchdog.sh"
  print -l "@match: Calc, MATH101, Calculus" "@about: MATH101 Calculus" "derivative" "squeeze theorem" \
    > "$OUT/meetings/Vocab/Calculus.txt"
  print '["Calculus", "Physics"]' > "$OUT/work/class-list.json"
  print '{"preset":"current"}' > "$OUT/naming.json"
  if [[ -f "$(support_src)/models.json" ]]; then
    cp "$(support_src)/models.json" "$OUT/work/models.json"
  else
    print '{"fast":"cohere-nano","accurate":"cohere2"}' > "$OUT/work/models.json"
  fi
  # Use the installed runtime and venv without writing into the real Lectern folder.
  for name in runtime venv embed; do
    if [[ -e "$(support_src)/$name" && ! -e "$OUT/work/$name" ]]; then
      ln -s "$(support_src)/$name" "$OUT/work/$name"
    fi
  done
  export MEETINGS_DIR="$OUT/meetings"
  export WORK_DIR="$OUT/work"
  export CACHES_DIR="$OUT/caches"
  export LAUNCH_AGENTS_DIR="$OUT/agents"
  export WATCHDOG="$OUT/watchdog.sh"
  export LECTERN_SUPPORT="$OUT/work"
  export NAMING_CONFIG="$OUT/naming.json"
  export MODEL_CONFIG="$OUT/work/models.json"
  export LIVE_DRAFT=$([[ "$LIVE" == 1 ]] && print 1 || print 0)
  export LECTERN_TEST_LID="${LECTERN_TEST_LID:-open}"
  export TRANSCRIBER="$ROOT/engine/transcribe_meetings.py"
  export FLUIDAUDIO_BIN="$HERE/build/Lectern.app/Contents/MacOS/fluidaudiocli"
  SET=(-reminderOn YES -reminderMinutes 10 -menuBarOn YES)
}

make_speech() {
  local dest="$1"
  local aiff="${dest:r}.aiff"
  /usr/bin/say -o "$aiff" "Today we continue with the derivative. The derivative is a rate of change. Does the squeeze theorem need both bounds to be continuous?"
  /usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$aiff" "$dest"
}

seed_lecture() {
  local dir="$OUT/meetings/Transcripts/Calculus"
  mkdir -p "$dir" "$OUT/meetings/Processed/Calculus"
  local audio="$OUT/meetings/Processed/Calculus/calc.m4a"
  if [[ ! -s "$audio" ]]; then
    ffmpeg -nostdin -y -f lavfi -i anullsrc=r=16000:cl=mono -t 2 -c:a aac "$audio" >/dev/null 2>&1 || true
  fi
  print -r -- '{"engine":"qwen3-asr","quality":{"rating":"good"},"duration":8,"class":"Calculus","audio":"Processed/Calculus/calc.m4a","speakers":["Instructor"],"turns":[{"speaker":"Instructor","start":0,"end":8,"text":"Today we continue with the derivative. The derivative is a rate of change.","words":[{"text":"Today","start":0.0,"end":0.3},{"text":"we","start":0.3,"end":0.5},{"text":"continue","start":0.5,"end":0.9},{"text":"with","start":0.9,"end":1.1},{"text":"the","start":1.1,"end":1.2},{"text":"derivative.","start":1.2,"end":1.8},{"text":"The","start":2.0,"end":2.2},{"text":"derivative","start":2.2,"end":2.8},{"text":"is","start":2.8,"end":3.0},{"text":"a","start":3.0,"end":3.1},{"text":"rate","start":3.1,"end":3.4},{"text":"of","start":3.4,"end":3.6},{"text":"change.","start":3.6,"end":4.2}]}]}' \
    > "$dir/2026-11-04 14.10 Calculus – Limits and continuity.json"
  print '# Calculus' > "$dir/2026-11-04 14.10 Calculus – Limits and continuity.md"
}

run_flow() {
  local audio="$1"
  local extra=()
  [[ "$FAST" == 1 && "$REALTIME" != 1 ]] && extra+=(--fast)
  print "== flow: $audio =="
  "$BIN" --uitest-flow "$audio" "$OUT/flow" --class Calculus $extra $SET
  local rc=$?
  cat "$OUT/flow/flow.txt"
  if (( rc != 0 )); then return $rc; fi
  if [[ "$TRANSCRIBE" == 1 ]]; then
    local saved
    saved="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["saved"])' "$OUT/flow/flow.json")"
    print "== transcribe: $saved =="
    local py
    if [[ -x "$OUT/work/runtime/python/bin/python3" ]]; then
      py="$OUT/work/runtime/python/bin/python3"
    else
      py="/usr/bin/python3"
    fi
    MEETINGS_DIR="$OUT/meetings" LECTERN_SUPPORT="$OUT/work" FLUIDAUDIO_BIN="$FLUIDAUDIO_BIN" \
      "$py" "$ROOT/engine/transcribe_meetings.py" --no-notify "$saved" || return 1
    python3 - "$OUT/meetings/Transcripts" "$OUT/flow" <<'PY'
import json, sys
from pathlib import Path
root, out = Path(sys.argv[1]), Path(sys.argv[2])
found = [p for p in root.rglob("*.json") if p.name != "index.json" and not p.name.endswith(".fast.json")]
if not found:
    print("FAILED: transcription wrote no JSON")
    sys.exit(1)
data = json.loads(found[-1].read_text())
text = " ".join(t.get("text", "") for t in data.get("turns", [])).lower()
ok = "derivative" in text or "rate" in text or len(text) > 8
report = {"ok": ok, "json": str(found[-1]), "class": data.get("class"), "chars": len(text), "preview": text[:240]}
(out / "transcript.json").write_text(json.dumps(report, indent=2) + "\n")
print(("ok   " if ok else "FAIL ") + "transcript has spoken words")
sys.exit(0 if ok else 1)
PY
  fi
}

run_ui() {
  print "== ui click-through =="
  seed_lecture
  MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 "$ROOT/engine/transcribe_meetings.py" --write-index >/dev/null || true
  local code=0
  "$BIN" --uitest-ui "$OUT/ui" $SET || code=$?
  cat "$OUT/ui/ui.txt"
  run_ui_intel || code=1
  return $code
}

# The pages an Intel Mac has of its own, as pictures: a recording that waits for the night, and one that missed it.
run_ui_intel() {
  local dir="$OUT/ui-intel" now=$(date +%s) night="$OUT/night"
  mkdir -p "$dir" "$night/Inbox" "$night/work" "$night/caches" "$night/agents"
  cp -R "$OUT/meetings/Transcripts" "$OUT/meetings/Vocab" "$night/"
  local today="$(date '+%Y-%m-%d') 08.10 Calculus.m4a" late="$(date -v-2d '+%Y-%m-%d') 14.10 Physics.m4a"
  local waits=(env LECTERN_INTEL=1 MEETINGS_DIR="$night" WORK_DIR="$night/work" CACHES_DIR="$night/caches" LAUNCH_AGENTS_DIR="$night/agents"
    LECTERN_SUPPORT="$night/work" MODEL_CONFIG="$night/work/models.json" SETUP_FILE="$night/work/setup.json")
  print -r -- "{\"completed\":true,\"save\":\"folder\",\"meetingsDir\":\"$night\"}" > "$night/work/setup.json"
  print '{"fast":"v2","accurate":"off"}' > "$night/work/models.json"
  touch "$night/Inbox/$today"
  print -l overnight "inbox $((now - 60)) $today" "accurate off" > "$night/caches/meeting-transcriber.status"
  print -l "case waits" "page Today" "snapshot today" "page Activity" "snapshot activity" "page General" "snapshot general" \
    "page Models" "snapshot models" > "$dir/waits.txt"
  "${waits[@]}" "$BIN" --uitest-ui "$dir" --script "$dir/waits.txt" $SET || return 1
  touch "$night/Inbox/$late"
  print -l overnight "inbox $((now - 172800)) $late" "inbox $((now - 60)) $today" "accurate off" > "$night/caches/meeting-transcriber.status"
  print -l "case missed" "page Today" "snapshot today" "page Activity" "snapshot activity" > "$dir/missed.txt"
  "${waits[@]}" "$BIN" --uitest-ui "$dir" --script "$dir/missed.txt" $SET || return 1
  SELFTEST_KEEP="$dir/setup" "$HERE/selftest.sh" intel
}

run_speed() {
  print "== speed =="
  seed_lecture
  MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 "$ROOT/engine/transcribe_meetings.py" --write-index >/dev/null || true
  local script="$OUT/speed/script.txt"
  print -l "page Today" "page Activity" "page Lectures" "open-lecture 0" "search derivative" "search " \
    "page Schedule" "page Dictionary" "page Models" "page Integrations" "page Recording" "page Menu bar" "page General" "page Today" \
    > "$script"
  local code=0
  "$BIN" --uitest-ui "$OUT/speed" --script "$script" --repeats 3 $SET || code=$?
  python3 - "$OUT/speed" <<'PY' || code=1
import json, statistics, sys
from pathlib import Path
root = Path(sys.argv[1])
runs = []
for d in sorted(root.glob("run-*")):
    runs.append(json.loads((d / "steps.json").read_text()))
if not runs and (root / "steps.json").exists():
    runs.append(json.loads((root / "steps.json").read_text()))
by = {}
for run in runs:
    for step in run.get("steps", []):
        by.setdefault(step["step"], []).append(step["ms"])
print("step                                         median ms")
summary = []
for step, vals in by.items():
    med = int(statistics.median(vals))
    print(f"{step:<44} {med:>6}")
    summary.append({"step": step, "medianMs": med, "runs": vals})
(root / "speed.json").write_text(json.dumps(summary, indent=2) + "\n")
PY
  (( code )) && cat "$OUT/speed/ui.txt" 2>/dev/null
  return $code
}

need_build
if [[ "$CMD" == "core" ]]; then
  exec "$HERE/selftest.sh"
fi

prepare_env
print "uitest output: $OUT"

fail=0
case "$CMD" in
  flow)
    if [[ -z "$AUDIO" ]]; then
      AUDIO="$OUT/speech.wav"
      make_speech "$AUDIO"
    fi
    run_flow "$AUDIO" || fail=1
    ;;
  ui)
    run_ui || fail=1
    ;;
  speed)
    run_speed || fail=1
    ;;
  all)
    if [[ -z "$AUDIO" ]]; then
      AUDIO="$OUT/speech.wav"
      make_speech "$AUDIO"
    fi
    # Default flow writes as fast as the file can be read; --realtime paces it like a mic.
    [[ "$REALTIME" == 1 ]] || FAST=1
    run_flow "$AUDIO" || fail=1
    run_ui || fail=1
    run_speed || fail=1
    ;;
  *)
    print "usage: app/uitest.sh [flow|ui|speed|core|all] [audio] [--fast|--realtime|--live|--no-transcribe]" >&2
    exit 2
    ;;
esac

if (( fail )); then
  print "uitest: FAILED"
  print "pictures and reports: $OUT"
  exit 1
fi
print "uitest: OK"
print "pictures and reports: $OUT"

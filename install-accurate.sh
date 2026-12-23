#!/bin/zsh
# The accurate pass's tools on this Mac: mlx-audio (Cohere Transcribe 2.0 on Apple Silicon) in
# ~/Library/Application Support/Lectern/venv. Lectern runs this after Set up… when the accurate
# pass runs on this Mac, and again at launch until it succeeds. It is not needed when a GPU
# machine runs that pass, or the pass is off. The venv is created from Lectern's private
# Python in Application Support/Lectern/runtime, not from Homebrew or the system Python.
set -euo pipefail
HERE="${0:A:h}"
if [[ -n "${LECTERN_SUPPORT:-}" ]]; then
  SUPPORT="$LECTERN_SUPPORT"
else
  SUPPORT="$HOME/Library/Application Support/Lectern"
  if [[ ! -d "$SUPPORT" && -d "$HOME/Library/Application Support/MeetingRecorder" ]]; then
    SUPPORT="$HOME/Library/Application Support/MeetingRecorder"
  fi
fi
mkdir -p "$SUPPORT"
export LECTERN_SUPPORT="$SUPPORT"
"$HERE/install-runtime.sh"
VENV="$SUPPORT/venv"
PY="$SUPPORT/runtime/python/bin/python3"
if [[ ! -x "$PY" ]]; then
  echo "install-accurate: Lectern's private Python is missing ($PY)" >&2
  exit 1
fi
# One install at a time. A second one waits, then has little left to do.
zmodload zsh/system
: >> "$SUPPORT/runtime/cache/.install-accurate.lock"
zsystem flock -t 3600 "$SUPPORT/runtime/cache/.install-accurate.lock"
works() { [[ ! -e "$VENV/.installing" ]] && "$VENV/bin/python" -c 'import mlx_audio' 2>/dev/null }
CHECK='from pathlib import Path; import mlx_audio; p=Path(mlx_audio.__file__).parent/"stt/models/cohere_asr_v2"; assert p.is_dir(), "mlx-audio is too old for Cohere Transcribe 2"'
# Tools that work stay as they are, also when their versions are others than in accurate-tools.txt.
if works && "$VENV/bin/python" -c "$CHECK; import mlx_lm, sentencepiece, soundfile" 2>/dev/null; then
  echo "install-accurate: $(date '+%Y-%m-%d %H:%M:%S') done, everything was there"
  exit 0
fi
echo "install-accurate: $(date '+%Y-%m-%d %H:%M:%S') installing mlx-audio into $VENV"
# Keep an existing venv, including one created before the private runtime. One that was cut off starts over: a second
# "venv" puts no pip where half of it is, and pip takes half a package for a whole one.
[[ -x "$VENV/bin/python" && -x "$VENV/bin/pip" && ! -e "$VENV/.installing" ]] || "$PY" -m venv "$VENV" --clear
works && worked=1 || worked=
touch "$VENV/.installing"  # until the last line: quitting halfway leaves tools that look complete
"$VENV/bin/pip" install -q -c "$HERE/accurate-tools.txt" mlx-audio soundfile sentencepiece mlx-lm || {
  # An upgrade that failed. The older tools stay in use until the next try, if they still work.
  if [[ -n "$worked" ]]; then rm -f "$VENV/.installing"; works || touch "$VENV/.installing"; fi
  curl -fsS -m 15 -o /dev/null https://pypi.org/simple/pip/ && exit 1
  exit 75  # no answer
}
"$VENV/bin/python" -c "$CHECK"
rm -f "$VENV/.installing"
echo "install-accurate: $(date '+%Y-%m-%d %H:%M:%S') done"

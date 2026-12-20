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
echo "install-accurate: $(date '+%Y-%m-%d %H:%M:%S') installing mlx-audio into $VENV"
# Keep an existing venv, including one created before the private runtime.
[[ -x "$VENV/bin/python" ]] || "$PY" -m venv "$VENV"
"$VENV/bin/pip" install -q -U 'mlx-audio>=0.6.11' soundfile sentencepiece mlx-lm
"$VENV/bin/python" -c 'from pathlib import Path; import mlx_audio; p=Path(mlx_audio.__file__).parent/"stt/models/cohere_asr_v2"; assert p.is_dir(), "mlx-audio is too old for Cohere Transcribe 2"'
echo "install-accurate: $(date '+%Y-%m-%d %H:%M:%S') done"

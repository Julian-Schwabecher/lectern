#!/bin/zsh
# The accurate pass's tools on this Mac: mlx-audio (Cohere Transcribe 2.0 on Apple Silicon) in
# ~/Library/Application Support/Lectern/venv. Lectern runs this after Set up… when the accurate
# pass runs on this Mac, and again at launch until it succeeds. It is not needed when a GPU
# machine runs that pass, or the pass is off. Python 3.12 if Homebrew has it: ML wheels lag newer Pythons.
set -euo pipefail
SUPPORT="${LECTERN_SUPPORT:-$HOME/Library/Application Support/Lectern}"
if [[ ! -d "$SUPPORT" && -d "$HOME/Library/Application Support/MeetingRecorder" ]]; then
  SUPPORT="$HOME/Library/Application Support/MeetingRecorder"
fi
mkdir -p "$SUPPORT"
VENV="$SUPPORT/venv"
PY=""
for v in 3.12 3.13 3.14; do
  for prefix in /opt/homebrew /usr/local; do
    candidate="$prefix/opt/python@$v/bin/python$v"
    if [[ -z "$PY" && -x "$candidate" ]]; then PY="$candidate"; fi
  done
done
if [[ -z "$PY" ]]; then
  echo "install-accurate: no Homebrew Python 3.12+ (brew install python@3.12)" >&2
  exit 1
fi
echo "install-accurate: $(date '+%Y-%m-%d %H:%M:%S') installing mlx-audio into $VENV"
[[ -x "$VENV/bin/python" ]] || "$PY" -m venv "$VENV"
"$VENV/bin/pip" install -q -U 'mlx-audio>=0.6.11' soundfile sentencepiece mlx-lm
"$VENV/bin/python" -c 'from pathlib import Path; import mlx_audio; p=Path(mlx_audio.__file__).parent/"stt/models/cohere_asr_v2"; assert p.is_dir(), "mlx-audio is too old for Cohere Transcribe 2"'
echo "install-accurate: $(date '+%Y-%m-%d %H:%M:%S') done"

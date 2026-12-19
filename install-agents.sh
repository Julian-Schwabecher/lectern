#!/bin/zsh
# What Lectern.app needs before it can transcribe: Homebrew's Python and ffmpeg, and the FluidAudio
# CLI. install.sh runs this first. The app itself installs the launchd agents and points them at
# the pipeline inside the app bundle. Re-running this is safe.
set -euo pipefail

HERE="${0:A:h}"
echo "install-agents: $(date '+%Y-%m-%d %H:%M:%S') starting"

# 1. What everything else needs.
if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
  echo "Lectern needs Apple's Command Line Tools (for Swift). Run: xcode-select --install, then this again." >&2
  exit 1
fi
BREW="$(command -v brew || true)"
for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do [[ -z "$BREW" && -x "$b" ]] && BREW="$b"; done
# The agents run Homebrew's version-pinned Python (opt/python@3.X), not whatever `python3` is on
# PATH: on 2026-10-13 a brew upgrade left /opt/homebrew/bin/python3 unlinked and launchd could
# not start the transcriber for a week (exit 78); pyenv can make `python3` Apple's 3.9.
find_python() {
  for v in 3.14 3.13 3.12; do
    for prefix in /opt/homebrew /usr/local; do
      local candidate="$prefix/opt/python@$v/bin/python$v"
      if [[ -x "$candidate" ]]; then print -r -- "$candidate"; return 0; fi
    done
  done
  return 1
}
need=()
find_python >/dev/null || need+=(python@3.12)
command -v ffmpeg >/dev/null || [[ -x /opt/homebrew/bin/ffmpeg || -x /usr/local/bin/ffmpeg ]] || need+=(ffmpeg)
if (( ${#need} )); then
  if [[ -z "$BREW" ]]; then
    echo "Lectern needs Homebrew (https://brew.sh) for: ${need[*]}. Install it, then run this again." >&2
    exit 1
  fi
  echo "Installing ${need[*]} with Homebrew"
  "$BREW" install "${need[@]}"
fi
find_python >/dev/null

# 2. FluidAudio: the draft (Cohere Transcribe 2.0 Nano, or Parakeet) and the speaker labels, on the Neural Engine.
FLUID="$HERE/vendor/FluidAudio"
CLI="$FLUID/.build/release/fluidaudiocli"
if [[ ! -d "$FLUID" ]]; then
  git clone --depth 1 https://github.com/FluidInference/FluidAudio "$FLUID"
fi
if [[ -x "$CLI" ]] && ! "$CLI" cohere-transcribe --help 2>&1 | grep -q '2.0-nano'; then
  echo "install-agents: updating FluidAudio for Cohere Transcribe 2.0"
  git -C "$FLUID" fetch --depth 1 origin main
  git -C "$FLUID" merge --ff-only FETCH_HEAD
  rm -f "$CLI"
fi
if [[ ! -x "$CLI" ]]; then
  (cd "$FLUID" && swift build -c release --product fluidaudiocli)
fi
echo "install-agents: $(date '+%Y-%m-%d %H:%M:%S') Python and FluidAudio are ready"

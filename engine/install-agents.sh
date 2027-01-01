#!/bin/zsh
# What Lectern.app needs inside the bundle before it can transcribe: the FluidAudio CLI.
# install.sh runs this first. The app itself installs Python, ffmpeg, the models, and the
# launchd agents, and points them at the pipeline inside the app bundle. Re-running is safe.
set -euo pipefail

HERE="${0:A:h}"
echo "install-agents: $(date '+%Y-%m-%d %H:%M:%S') starting"

if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
  echo "Lectern needs Apple's Command Line Tools (for Swift). Run: xcode-select --install, then this again." >&2
  exit 1
fi

ARCH="${LECTERN_ARCH:-$([[ "$(/usr/sbin/sysctl -in sysctl.proc_translated)" == 1 ]] && echo arm64 || uname -m)}"
if [[ "$ARCH" == x86_64 ]]; then
  # FluidAudio needs the Neural Engine. On an Intel Mac the speech engine comes with the private Python (install-runtime.sh).
  echo "install-agents: nothing to build for an Intel Mac"
  exit 0
fi

# FluidAudio: the draft (Cohere Transcribe 2.0 Nano, or Parakeet) and the speaker labels, on the Neural Engine.
FLUID="${HERE:h}/vendor/FluidAudio"
CLI="$FLUID/.build/release/fluidaudiocli"
SERVE_SRC="$FLUID/Sources/FluidAudioCLI/Commands/ASR/Cohere/CohereTranscribeCommand.swift"
SERVE_PATCH="$HERE/patches/fluidaudio-cohere-serve.patch"
if [[ ! -d "$FLUID" ]]; then
  git clone --depth 1 https://github.com/FluidInference/FluidAudio "$FLUID"
fi
if [[ -x "$CLI" ]] && ! "$CLI" cohere-transcribe --help 2>&1 | grep -q '2.0-nano'; then
  echo "install-agents: updating FluidAudio for Cohere Transcribe 2.0"
  # Drop the local --serve patch first so a fast-forward can land, then put it back.
  git -C "$FLUID" checkout -- Sources/FluidAudioCLI/Commands/ASR/Cohere/CohereTranscribeCommand.swift 2>/dev/null || true
  git -C "$FLUID" fetch --depth 1 origin main
  git -C "$FLUID" merge --ff-only FETCH_HEAD
  rm -f "$CLI"
fi
# Upstream FluidAudio has no --serve yet. The live draft uses it to keep Cohere loaded.
# An older version of the patch goes first: it has no text for Japanese and Chinese, whose words come in pieces.
if [[ -f "$SERVE_PATCH" && -f "$SERVE_SRC" ]] && grep -q 'let serve = arguments\[0\] == "--serve"' "$SERVE_SRC" && ! grep -q 'writesWithoutSpaces == true { print' "$SERVE_SRC"; then
  git -C "$FLUID" checkout -- Sources/FluidAudioCLI/Commands/ASR/Cohere/CohereTranscribeCommand.swift 2>/dev/null || true
fi
if [[ -f "$SERVE_PATCH" && -f "$SERVE_SRC" ]] && ! grep -q 'let serve = arguments\[0\] == "--serve"' "$SERVE_SRC"; then
  echo "install-agents: adding FluidAudio --serve for the live draft"
  if git -C "$FLUID" apply --check "$SERVE_PATCH"; then
    git -C "$FLUID" apply "$SERVE_PATCH"
    rm -f "$CLI"
  else
    echo "install-agents: FluidAudio --serve patch did not apply; live draft will reload the model per chunk" >&2
  fi
fi
if [[ ! -x "$CLI" ]]; then
  echo "install-agents: building FluidAudio"
  FLUID_LOG="$(mktemp)"
  if ! (cd "$FLUID" && swift build -c release --product fluidaudiocli) >"$FLUID_LOG" 2>&1; then
    cat "$FLUID_LOG" >&2
    rm -f "$FLUID_LOG"
    exit 1
  fi
  rm -f "$FLUID_LOG"
fi
echo "install-agents: $(date '+%Y-%m-%d %H:%M:%S') FluidAudio is ready"

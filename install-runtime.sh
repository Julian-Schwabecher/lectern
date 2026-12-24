#!/bin/zsh
# Lectern's private tools: CPython 3.12 and static ffmpeg/ffprobe in
# ~/Library/Application Support/Lectern/runtime. The app runs this after it is
# built. Nothing is installed into Homebrew, /usr/local, or the system Python.
# Re-running is safe.
set -euo pipefail

if [[ -n "${LECTERN_SUPPORT:-}" ]]; then
  SUPPORT="$LECTERN_SUPPORT"
else
  SUPPORT="$HOME/Library/Application Support/Lectern"
  if [[ ! -d "$SUPPORT" && -d "$HOME/Library/Application Support/MeetingRecorder" ]]; then
    SUPPORT="$HOME/Library/Application Support/MeetingRecorder"
  fi
fi
RUNTIME="$SUPPORT/runtime"
CACHE="$RUNTIME/cache"
PYTHON="$RUNTIME/python/bin/python3"
FFMPEG="$RUNTIME/bin/ffmpeg"
FFPROBE="$RUNTIME/bin/ffprobe"

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "install-runtime: Lectern's private tools are built for Apple Silicon." >&2
  exit 1
fi

mkdir -p "$CACHE" "$RUNTIME/bin"

# One install at a time. A second one waits, then finds everything there.
zmodload zsh/system
: >> "$CACHE/.install.lock"
zsystem flock -t 1800 "$CACHE/.install.lock"

fetch() {
  local url="$1" dest="$2" sha="$3"
  if [[ -f "$dest" ]] && echo "$sha  $dest" | shasum -a 256 -c --status; then
    return 0
  fi
  echo "install-runtime: downloading ${dest:t}"
  # 75: the server doesn't answer. 28: the disk is full. The app says which.
  # A server that stops sending is asked again after half a minute.
  curl -fL --connect-timeout 20 --speed-limit 1000 --speed-time 30 \
    --retry 8 --retry-delay 3 --retry-all-errors -o "$dest.part" "$url" \
    || case $? in 22) exit 1 ;; 23) exit 28 ;; *) exit 75 ;; esac
  echo "$sha  $dest.part" | shasum -a 256 -c -
  mv "$dest.part" "$dest"
}

# CPython 3.12.16 from python-build-standalone, kept inside Lectern's folder.
PY_NAME="cpython-3.12.16+20261215-aarch64-apple-darwin-install_only_stripped.tar.gz"
PY_URL="https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.12.16%2B20261215-aarch64-apple-darwin-install_only_stripped.tar.gz"
PY_SHA="608715a9847420a9928bdf8d2fb8138b85fdd688880a5f957c25513160597255"
if [[ ! -x "$PYTHON" ]]; then
  fetch "$PY_URL" "$CACHE/$PY_NAME" "$PY_SHA"
  # Unpacked and tried next to its place, then moved: quitting halfway must not leave half a Python there.
  rm -rf "$CACHE/unpack"
  mkdir -p "$CACHE/unpack"
  tar -xzf "$CACHE/$PY_NAME" -C "$CACHE/unpack"
  "$CACHE/unpack/python/bin/python3" -c 'import json, sqlite3, ssl' \
    || { echo "install-runtime: Python did not unpack" >&2; exit 1; }
  rm -rf "$RUNTIME/python"
  mv "$CACHE/unpack/python" "$RUNTIME/python"
  rm -rf "$CACHE/unpack"
  "$PYTHON" -m ensurepip --upgrade >/dev/null
fi

# Static Apple Silicon ffmpeg 9.1. Used only from Lectern's folder.
FF_BASE="https://ffmpeg.martin-riedl.de/download/macos/arm64/1795207104_9.1"
install_static() {
  local name="$1" sha="$2" dest="$RUNTIME/bin/$1"
  if [[ -x "$dest" ]]; then
    return 0
  fi
  fetch "$FF_BASE/$name.zip" "$CACHE/$name.zip" "$sha"
  rm -rf "$CACHE/$name.unpack"
  mkdir -p "$CACHE/$name.unpack"
  ditto -x -k "$CACHE/$name.zip" "$CACHE/$name.unpack"
  local unpacked
  unpacked="$(find "$CACHE/$name.unpack" -type f -name "$name" | head -1)"
  [[ -n "$unpacked" ]] || { echo "install-runtime: $name.zip did not contain $name" >&2; exit 1; }
  chmod +x "$unpacked"
  xattr -dr com.apple.quarantine "$unpacked" 2>/dev/null || true
  mv -f "$unpacked" "$dest"
}
install_static ffmpeg 1f66e9a690a7f1c9e60b012379f8869c11818d1797f45b21dbb2f2564ba61ae1
install_static ffprobe 6ef2df5f575042923a28537ab37adf936f28bf3e7b85de23a1447ed447ec1dbd

"$PYTHON" -c 'import sys; assert sys.version_info >= (3, 12)'
"$FFMPEG" -version >/dev/null
"$FFPROBE" -version >/dev/null
echo "install-runtime: $(date '+%Y-%m-%d %H:%M:%S') Python and ffmpeg are in $RUNTIME"

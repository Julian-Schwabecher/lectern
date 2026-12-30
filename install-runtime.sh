#!/bin/zsh
# Lectern's private tools: CPython 3.12 and static ffmpeg/ffprobe in
# ~/Library/Application Support/Lectern/runtime. The app runs this after it is
# built. On an Intel Mac the speech engine, sherpa-onnx, goes into that Python too. Nothing is installed into Homebrew, /usr/local, or the system Python.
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

# LECTERN_INTEL=1 or 0 says which kind of Mac this is, for tests. runtime.intel_mac() goes by the same.
case "${LECTERN_INTEL:-}" in
  1) INTEL=1 ;;
  0) INTEL="" ;;
  *) if [[ "$(uname -m)" == x86_64 ]]; then INTEL=1; else INTEL=""; fi ;;
esac

# What is downloaded, by SHA-256. The sums are the publishers' own: SHA256SUMS of the Python release, the .sha256 beside
# each ffmpeg zip, and PyPI.
if [[ -n "$INTEL" ]]; then
  PY_ARCH=x86_64
  PY_SHA="c6383b7e07bfda82bde259e716b1a66b57e794601bc883c4a60a14d5685fa995"
  FF_BASE="https://ffmpeg.martin-riedl.de/download/macos/amd64/1795212433_9.1"
  FFMPEG_SHA="35b3d82cccc2c1d644d49d15f5e57eb913a08ef68f798042c90eecec62c51f1e"
  FFPROBE_SHA="41ca7b7cba7992e33f1da3f1bf54db8ec103a4d387b1bfac3162062e8b1074ad"
else
  PY_ARCH=aarch64
  PY_SHA="608715a9847420a9928bdf8d2fb8138b85fdd688880a5f957c25513160597255"
  FF_BASE="https://ffmpeg.martin-riedl.de/download/macos/arm64/1795207104_9.1"
  FFMPEG_SHA="1f66e9a690a7f1c9e60b012379f8869c11818d1797f45b21dbb2f2564ba61ae1"
  FFPROBE_SHA="6ef2df5f575042923a28537ab37adf936f28bf3e7b85de23a1447ed447ec1dbd"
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

# A program for the other kind of Mac: Lectern was moved to a new Mac, or its version for Intel Macs was replaced by the one
# for Apple Silicon. It may even start, through Rosetta, but has to be replaced. Read from the file: lipo comes only with
# the Command Line Tools. runsHere() in main.swift reads the same.
foreign() {
  local head
  [[ -f "$1" ]] || return 1
  head="$(od -An -tx1 -N8 "$1" | tr -d ' \n')"
  if [[ -n "$INTEL" ]]; then [[ "$head" == cffaedfe0c000001 ]]; else [[ "$head" == cffaedfe07000001 ]]; fi
}

# The other version of Lectern can be in the middle of a transcript when this one opens, with that Python. It is replaced once
# that is done, and no other starts meanwhile. DURING_A_RUN: that transcript started this, so it would wait for itself.
RUNS=()
wait_for_transcripts() {
  local lock fd
  [[ -z "${DURING_A_RUN:-}" ]] || { echo "install-runtime: not during a transcript" >&2; exit 1; }
  for lock in "${CACHES_DIR:-$HOME/Library/Caches}"/meeting-transcriber{,-nightly}.lock; do
    [[ -f "$lock" ]] || continue
    if ! zsystem flock -t 0 -f fd "$lock" 2>/dev/null; then
      echo "install-runtime: waiting for the transcript in progress"
      zsystem flock -t 86400 -f fd "$lock"
    fi
    RUNS+=($fd)
  done
}

# CPython 3.12.16 from python-build-standalone, kept inside Lectern's folder.
PY_NAME="cpython-3.12.16+20261215-$PY_ARCH-apple-darwin-install_only_stripped.tar.gz"
PY_URL="https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.12.16%2B20261215-$PY_ARCH-apple-darwin-install_only_stripped.tar.gz"
if [[ ! -x "$PYTHON" ]] || foreign "$PYTHON"; then
  fetch "$PY_URL" "$CACHE/$PY_NAME" "$PY_SHA"
  # Unpacked and tried next to its place, then moved: quitting halfway must not leave half a Python there.
  rm -rf "$CACHE/unpack"
  mkdir -p "$CACHE/unpack"
  tar -xzf "$CACHE/$PY_NAME" -C "$CACHE/unpack"
  "$CACHE/unpack/python/bin/python3" -c 'import json, sqlite3, ssl' \
    || { echo "install-runtime: Python did not unpack" >&2; exit 1; }
  if [[ -e "$PYTHON" ]]; then wait_for_transcripts; fi
  rm -rf "$RUNTIME/python"
  mv "$CACHE/unpack/python" "$RUNTIME/python"
  for fd in $RUNS; do zsystem flock -u $fd; done
  rm -rf "$CACHE/unpack"
  "$PYTHON" -m ensurepip --upgrade >/dev/null
fi

# Static ffmpeg 9.1. Used only from Lectern's folder.
install_static() {
  local name="$1" sha="$2" dest="$RUNTIME/bin/$1"
  if [[ -x "$dest" ]] && ! foreign "$dest"; then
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
install_static ffmpeg "$FFMPEG_SHA"
install_static ffprobe "$FFPROBE_SHA"

# sherpa-onnx 2.0.4, which turns speech into text on an Intel Mac: the Python module, and the libraries it loads.
SHERPA=2.0.4
SHERPA_WHEEL="sherpa_onnx-$SHERPA-cp312-cp312-macosx_10_15_x86_64.whl"
SHERPA_URL="https://files.pythonhosted.org/packages/ea/bc/db78d24df15d6115af2411db17e2d01bd6fb792203c23388c723e91c7887/$SHERPA_WHEEL"
SHERPA_SHA="dbb49c69ee015104d1369d0a420e0b67d3b62b8ce450ac796f48af7f3662216f"
SHERPA_CORE_WHEEL="sherpa_onnx_core-$SHERPA-py3-none-macosx_10_15_x86_64.whl"
SHERPA_CORE_URL="https://files.pythonhosted.org/packages/45/a3/2f56430a1ee89285ff7777d340a1ea243cec3344e72d2c57b8987477fdb2/$SHERPA_CORE_WHEEL"
SHERPA_CORE_SHA="aa987e6d3bc75b09608cb15b77d6310f5ca68e20c0ed0fd47cf973b1b3f852ca"
install_sherpa() {
  local site="$RUNTIME/python/lib/python3.12/site-packages" new="$CACHE/sherpa.unpack" old="$CACHE/sherpa.old" info
  # sherpa_onnx goes there last, so if it is there, all of it is. The version is in the name beside it.
  if [[ -d "$site/sherpa_onnx" && -d "$site/sherpa_onnx-$SHERPA.dist-info" ]]; then
    return 0
  fi
  fetch "$SHERPA_URL" "$CACHE/$SHERPA_WHEEL" "$SHERPA_SHA"
  fetch "$SHERPA_CORE_URL" "$CACHE/$SHERPA_CORE_WHEEL" "$SHERPA_CORE_SHA"
  rm -rf "$new" "$old"
  mkdir -p "$site"
  # Unpacked and tried next to its place, as Python is. Nothing comes from the network here.
  "$PYTHON" -m pip install --quiet --disable-pip-version-check --no-index --no-deps --target "$new" \
    "$CACHE/$SHERPA_WHEEL" "$CACHE/$SHERPA_CORE_WHEEL" \
    && PYTHONPATH="$new" "$PYTHON" -c 'import sherpa_onnx; sherpa_onnx.OfflineRecognizer' \
    || { echo "install-runtime: sherpa-onnx did not unpack" >&2; exit 1; }
  if [[ -d "$site/sherpa_onnx" ]]; then mv "$site/sherpa_onnx" "$old"; fi
  rm -rf "$site"/sherpa_onnx(|_core)-*.dist-info(N) "$old"
  for info in "$new"/*.dist-info; do mv "$info" "$site/"; done
  mv "$new/sherpa_onnx" "$site/sherpa_onnx"
  rm -rf "$new"
}
if [[ -n "$INTEL" ]]; then install_sherpa; fi

"$PYTHON" -c 'import sys; assert sys.version_info >= (3, 12)'
"$FFMPEG" -version >/dev/null
"$FFPROBE" -version >/dev/null
if [[ -n "$INTEL" ]]; then "$PYTHON" -c 'import sherpa_onnx'; fi
echo "install-runtime: $(date '+%Y-%m-%d %H:%M:%S') Python and ffmpeg are in $RUNTIME"

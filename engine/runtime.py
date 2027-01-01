"""Paths to Lectern's private Python, ffmpeg and ffprobe, and names that fit on the disk.

The copies in Application Support/Lectern/runtime are preferred, so a run
does not depend on Homebrew or on whatever python3 is on PATH. An existing
system binary is used only when the private copy is missing.
"""

from __future__ import annotations

import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

import osdep


def intel_mac() -> bool:
    """A Mac with an Intel processor transcribes only at night, on power, and makes no draft while it records.
    LECTERN_INTEL=1 or 0 says so for a test."""
    told = os.environ.get("LECTERN_INTEL")
    if told in ("0", "1"):
        return told == "1"
    return sys.platform == "darwin" and platform.machine() == "x86_64"   # platform.system() asks a service of Windows, which takes a while


def onnx_engine() -> bool:
    """Whether sherpa-onnx (intel_engine.py) hears speech and tells speakers apart here, not FluidAudio, which needs
    Apple's Neural Engine. Without that chip there is no MLX either, so no accurate pass and no namer of this machine's own."""
    return intel_mac() or osdep.WINDOWS


def app_support() -> Path:
    if os.environ.get("LECTERN_SUPPORT"):
        return Path(os.environ["LECTERN_SUPPORT"])
    if osdep.WINDOWS:
        return osdep.app_support()
    new = Path.home() / "Library/Application Support/Lectern"
    old = Path.home() / "Library/Application Support/MeetingRecorder"
    if new.exists() or not old.exists():
        return new
    return old


def runtime_dir() -> Path:
    return app_support() / "runtime"


def runtime_python() -> Path:
    return runtime_dir() / ("python/python.exe" if osdep.WINDOWS else "python/bin/python3")


def own_program(name: str, framework: str) -> Path | None:
    """One of the small Swift programs in tools/ that reach what macOS has and Python can't: embed, pdftext.
    The app ships them; a checkout compiles each once. EMBED_BIN and PDFTEXT_BIN name another, for a test."""
    told = os.environ.get(f"{name.upper()}_BIN")
    if told and Path(told).is_file():
        return Path(told)
    here = Path(__file__).resolve().parent
    for program in (here.parent.parent / "MacOS" / name, here / "app/build/Lectern.app/Contents/MacOS" / name):
        if program.is_file():
            return program
    src = here / "tools" / f"{name}.swift"
    if not src.is_file():
        return None
    dest = app_support() / name
    if dest.is_file() and dest.stat().st_mtime >= src.stat().st_mtime:
        return dest
    swiftc = shutil.which("swiftc")
    if not swiftc:
        return None
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(f"{name}.tmp")
    proc = subprocess.run([swiftc, "-O", "-framework", framework, "-o", str(tmp), str(src)], capture_output=True, text=True)
    if proc.returncode != 0 or not tmp.is_file():
        tmp.unlink(missing_ok=True)
        return None
    tmp.replace(dest)
    return dest


def tool_bin(name: str) -> str:
    env_name = os.environ.get(name.upper())
    if env_name:
        return env_name
    private = runtime_dir() / "bin" / (f"{name}.exe" if osdep.WINDOWS else name)
    if private.is_file():
        return str(private)
    for folder in ("/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"):
        candidate = Path(folder) / name
        if candidate.is_file():
            return str(candidate)
    return shutil.which(name) or name


def ffmpeg_bin() -> str:
    return tool_bin("ffmpeg")


def ffprobe_bin() -> str:
    return tool_bin("ffprobe")


MAX_NAME = osdep.NAME_LIMIT  # as many letters as a file name can have on a Mac. An emoji counts as two


def fit_name(stem: str, longest: int) -> str:
    """A name, cut where it has more letters than there is room for."""
    if len(stem.encode("utf-16-le")) <= 2 * longest:
        return stem
    return stem.encode("utf-16-le")[:2 * longest].decode("utf-16-le", errors="ignore").rstrip()


def beside(file: Path, ending: str) -> Path:
    """The file next to this one that has its name and another ending. The name is cut where the two
    together are longer than a name can be: only asking for such a file is an error on some Pythons."""
    return file.with_name(fit_name(file.stem, osdep.longest_name(file.parent) - len(ending)) + ending)

"""Paths to Lectern's private Python, ffmpeg and ffprobe, and names that fit on the disk.

The copies in Application Support/Lectern/runtime are preferred, so a run
does not depend on Homebrew or on whatever python3 is on PATH. An existing
system binary is used only when the private copy is missing.
"""

from __future__ import annotations

import os
import shutil
from pathlib import Path

import osdep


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

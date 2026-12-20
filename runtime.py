"""Paths to Lectern's private Python, ffmpeg and ffprobe.

The copies in Application Support/Lectern/runtime are preferred, so a run
does not depend on Homebrew or on whatever python3 is on PATH. An existing
system binary is used only when the private copy is missing.
"""

from __future__ import annotations

import os
import shutil
from pathlib import Path


def app_support() -> Path:
    if os.environ.get("LECTERN_SUPPORT"):
        return Path(os.environ["LECTERN_SUPPORT"])
    new = Path.home() / "Library/Application Support/Lectern"
    old = Path.home() / "Library/Application Support/MeetingRecorder"
    if new.exists() or not old.exists():
        return new
    return old


def runtime_dir() -> Path:
    return app_support() / "runtime"


def runtime_python() -> Path:
    return runtime_dir() / "python/bin/python3"


def tool_bin(name: str) -> str:
    env_name = os.environ.get(name.upper())
    if env_name:
        return env_name
    private = runtime_dir() / "bin" / name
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

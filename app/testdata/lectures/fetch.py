#!/usr/bin/env python3
"""Download YouTube lecture audio and write short clips for the test suite."""
from __future__ import annotations

import json
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
CATALOG = json.loads((ROOT / "catalog.json").read_text())
MEDIA = ROOT / "media"
FULL = MEDIA / "full"
CLIPS = MEDIA / "clips"
CACHE = Path.home() / "Library/Caches/LecternLectureTest/audio"
CACHE_BY_ID = {
    "7K1sB05pE0A": "2026-09-07 10.00 Calculus – Derivatives and tangent lines.m4a",
    "ryLdyDrBfvI": "2026-09-09 10.00 Calculus – Limits and continuity.m4a",
    "Eaei-Y5AO_E": "2026-09-14 10.00 Calculus – Constant multiple rule.m4a",
    "J7DzL2_Na80": "2026-09-08 11.00 Linear Algebra – Geometry of linear equations.m4a",
    "QVKj3LADCnA": "2026-09-10 11.00 Linear Algebra – Elimination with matrices.m4a",
    "JibVXBElKL0": "2026-09-17 11.00 Linear Algebra – Transposes permutations spaces.m4a",
    "_m4Gvu90Ydw": "2026-09-08 14.00 Biology – Introduction.m4a",
    "_CovlKXmuWo": "2026-09-10 14.00 Biology – Chemical bonds.m4a",
    "GtOGurrUPmQ": "2026-09-08 15.00 Physics – Powers of ten and units.m4a",
    "ZA-tUyM_y7s": "2026-09-09 13.00 Algorithms – Algorithms and computation.m4a",
    "CHhwJjR0mZA": "2026-09-11 13.00 Algorithms – Data structures and dynamic arrays.m4a",
    "IPSaG9RRc-k": "2026-09-12 13.00 Algorithms – Problem session 1.m4a",
}


def run(cmd: list[str]) -> None:
    subprocess.run(cmd, check=True)


def have(cmd: str) -> bool:
    return shutil.which(cmd) is not None


def duration(path: Path) -> float:
    out = subprocess.check_output(
        ["ffprobe", "-v", "error", "-show_entries", "format=duration",
         "-of", "default=noprint_wrappers=1:nokey=1", str(path)],
        text=True,
    ).strip()
    return float(out or 0)


def clip_ok(path: Path, seconds: int) -> bool:
    if not path.exists() or path.stat().st_size < 10_000:
        return False
    try:
        d = duration(path)
    except Exception:
        return False
    return seconds - 8 <= d <= seconds + 8


def source_audio(case: dict) -> Path:
    FULL.mkdir(parents=True, exist_ok=True)
    dest = FULL / f"{case['id']}.m4a"
    if dest.exists() and dest.stat().st_size > 50_000:
        return dest
    cached = CACHE / CACHE_BY_ID.get(case["youtube"], "")
    if cached.is_file():
        shutil.copy2(cached, dest)
        return dest
    if not have("yt-dlp"):
        sys.exit("yt-dlp is needed to fetch lecture recordings")
    tmp = FULL / f"{case['id']}.download"
    run([
        "yt-dlp", "-f", "bestaudio/best", "-x", "--audio-format", "m4a",
        "--audio-quality", "5", "-o", str(tmp) + ".%(ext)s", case["url"],
    ])
    downloaded = next(FULL.glob(f"{case['id']}.download.*"), None)
    if downloaded is None:
        sys.exit(f"download failed: {case['id']}")
    downloaded.replace(dest)
    return dest


def write_clip(case: dict, src: Path, seconds: int) -> Path:
    CLIPS.mkdir(parents=True, exist_ok=True)
    dest = CLIPS / f"{case['id']}.m4a"
    if clip_ok(dest, seconds):
        return dest
    start = int(case.get("clipStart") or 0)
    run([
        "ffmpeg", "-nostdin", "-y", "-ss", str(start), "-t", str(seconds),
        "-i", str(src), "-ac", "1", "-ar", "16000", "-c:a", "aac", "-b:a", "64k",
        str(dest),
    ])
    return dest


def main() -> int:
    if not have("ffmpeg") or not have("ffprobe"):
        sys.exit("ffmpeg is needed to clip lecture recordings")
    seconds = int(CATALOG.get("clipSeconds") or 120)
    wanted = set(sys.argv[1:])
    for case in CATALOG["cases"]:
        if wanted and case["id"] not in wanted:
            continue
        src = source_audio(case)
        clip = write_clip(case, src, seconds)
        print(f"clip  {case['id']}: {duration(clip):.1f}s  {clip.name}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

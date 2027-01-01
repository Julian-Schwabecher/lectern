#!/usr/bin/env python3
"""Run Lectern's schedule and lecture-recording test suite.

  python3 app/testdata/run.py              schedules + lecture files
  python3 app/testdata/run.py --fetch      download missing lecture clips first
  python3 app/testdata/run.py --transcribe also run the fast pass on three clips
  python3 app/testdata/run.py --transcribe-all
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[1]
PARSER = ROOT / "parser-db"
LECTURES = ROOT / "lectures"
APP_CANDIDATES = [
    REPO / "app" / "build" / "Lectern.app" / "Contents" / "MacOS" / "Lectern",
    Path.home() / "Applications" / "Lectern.app" / "Contents" / "MacOS" / "Lectern",
]
SET = ["-reminderOn", "YES", "-reminderMinutes", "10"]


def binary() -> Path:
    for path in APP_CANDIDATES:
        if path.exists():
            return path
    sys.exit("Build the app first: app/build.sh --build-only")


def run_parser() -> int:
    print("== schedules ==")
    proc = subprocess.run([sys.executable, str(PARSER / "run.py")])
    return proc.returncode


def ffprobe_duration(path: Path) -> float:
    out = subprocess.check_output(
        ["ffprobe", "-v", "error", "-show_entries", "format=duration",
         "-of", "default=noprint_wrappers=1:nokey=1", str(path)],
        text=True,
    ).strip()
    return float(out or 0)


def detect_class(meetings: Path, src: Path) -> str | None:
    env = os.environ.copy()
    env["MEETINGS_DIR"] = str(meetings)
    code = (
        "import os, sys\n"
        "from pathlib import Path\n"
        "sys.path.insert(0, os.environ['REPO'])\n"
        "import transcribe_meetings as t\n"
        "print(t.detect_class(Path(sys.argv[1])) or '')\n"
    )
    env["REPO"] = str(REPO / "engine")
    out = subprocess.check_output([sys.executable, "-c", code, str(src)], env=env, text=True)
    return out.strip() or None


def parse_schedule(bin_path: Path, source: Path, as_of: str, vocab: Path, out: Path) -> list[dict]:
    env = os.environ.copy()
    env["MEETINGS_DIR"] = str(vocab)
    subprocess.run(
        [str(bin_path), "--selftest-import", str(source), as_of, str(out), *SET],
        env=env, check=True, capture_output=True,
    )
    return json.loads(out.read_text()).get("slots", [])


def check(name: str, ok: bool, detail: str = "") -> bool:
    print(("ok   " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""))
    return ok


def lecture_suite(fetch: bool, transcribe: str | None) -> int:
    print("== lectures ==")
    catalog = json.loads((LECTURES / "catalog.json").read_text())
    clips = LECTURES / "media" / "clips"
    if fetch or not all((clips / f"{c['id']}.m4a").exists() for c in catalog["cases"]):
        subprocess.run([sys.executable, str(LECTURES / "fetch.py")], check=True)

    failed = 0
    bin_path = binary()
    vocab_root = PARSER / "vocab" / "lectures"
    seconds = int(catalog.get("clipSeconds") or 120)

    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        meetings = tmp_path / "meetings"
        inbox = meetings / "Inbox"
        vocab = meetings / "Vocab"
        inbox.mkdir(parents=True)
        shutil.copytree(vocab_root / "Vocab", vocab)

        slots = parse_schedule(
            bin_path, PARSER / "sources" / "lecture-week.ics", "2026-09-07",
            vocab_root, tmp_path / "lecture-week.json",
        )
        slot_keys = {s["key"] for s in slots}
        if not check("lecture week: the dated timetable keeps the lecture slots", len(slots) >= 12, f"got {len(slots)}"):
            failed += 1
        if not check("lecture week: labs and unasked tutorials stay out",
                     not any("lab" in k or "tutorial" in k for k in slot_keys)):
            failed += 1

        named_ok = 0
        generic_ok = 0
        paired = 0
        for case in catalog["cases"]:
            clip = clips / f"{case['id']}.m4a"
            if not clip.exists():
                if not check(f"{case['id']}: clip exists", False, str(clip)):
                    failed += 1
                continue
            try:
                dur = ffprobe_duration(clip)
            except Exception as e:
                if not check(f"{case['id']}: clip is readable audio", False, str(e)):
                    failed += 1
                continue
            if not check(f"{case['id']}: clip is about {seconds}s of lecture audio",
                         seconds - 8 <= dur <= seconds + 8, f"{dur:.1f}s"):
                failed += 1

            named = inbox / case["recording"]
            shutil.copy2(clip, named)
            got = detect_class(meetings, named)
            if got == case["className"]:
                named_ok += 1
            else:
                if not check(f"{case['id']}: a class-named recording files as {case['className']}", False, str(got)):
                    failed += 1

            generic = inbox / case["genericRecording"]
            shutil.copy2(clip, generic)
            got_generic = detect_class(meetings, generic)
            if got_generic is None:
                generic_ok += 1
            else:
                if not check(f"{case['id']}: a generic recording is not filed from the file name", False, str(got_generic)):
                    failed += 1

            folder = inbox / case["className"]
            folder.mkdir(exist_ok=True)
            dropped = folder / case["genericRecording"]
            shutil.copy2(clip, dropped)
            if detect_class(meetings, dropped) != case["className"]:
                if not check(f"{case['id']}: Inbox/{case['className']} files as that class", False):
                    failed += 1

            start = datetime.strptime(case["recording"][:16], "%Y-%m-%d %H.%M")
            # Slot keys use the vocab course code, not always the class folder name.
            stamp = start.strftime("%Y-%m-%d %H:%M")
            if any(stamp in key and "lecture" in key for key in slot_keys):
                paired += 1
            else:
                if not check(f"{case['id']}: {stamp} is a lecture on the week timetable", False, case["recording"]):
                    failed += 1

        n = len(catalog["cases"])
        if not check(f"named recordings file as their class ({named_ok}/{n})", named_ok == n):
            failed += 1
        if not check(f"generic recordings stay unnamed ({generic_ok}/{n})", generic_ok == n):
            failed += 1
        if not check(f"each recording sits on the lecture-week timetable ({paired}/{n})", paired == n):
            failed += 1

        failed += check_transcript_handoff(catalog, meetings)

        if transcribe:
            failed += transcribe_clips(catalog, clips, meetings, transcribe)

    return 1 if failed else 0


def check_transcript_handoff(catalog: dict, meetings: Path) -> int:
    """Every lecture recording name must yield started_at, and JSON must carry status."""
    sys.path.insert(0, str(REPO / "engine"))
    import transcribe_meetings as t

    failed = 0
    folder = meetings / "handoff-json"
    folder.mkdir(parents=True, exist_ok=True)
    started_ok = 0
    for case in catalog["cases"]:
        stem = Path(case["recording"]).stem
        want = datetime.strptime(case["recording"][:16], "%Y-%m-%d %H.%M").strftime("%Y-%m-%dT%H:%M:00")
        if t.lecture_started_at(stem) == want:
            started_ok += 1
        else:
            if not check(f"{case['id']}: started_at comes from the recording name", False, str(t.lecture_started_at(stem))):
                failed += 1
    n = len(catalog["cases"])
    if not check(f"lecture recordings carry started_at from the file name ({started_ok}/{n})", started_ok == n):
        failed += 1

    turns = [t.Turn("Speaker 1", 0.0, 1.0, "The derivative is a rate of change.", None)]
    t.write_outputs("2026-09-07 10.00 Calculus", Path("2026-09-07 10.00 Calculus.m4a"),
                    turns, 1.0, folder, engine="cohere", cls="Calculus")
    draft = json.loads((folder / "2026-09-07 10.00 Calculus.json").read_text())
    if not check("transcript json: a draft has started_at and status draft",
                 draft.get("started_at") == "2026-09-07T10:00:00" and draft.get("status") == "draft",
                 json.dumps({k: draft.get(k) for k in ("started_at", "status")})):
        failed += 1
    (folder / "2026-09-07 10.00 Calculus.json").replace(folder / "2026-09-07 10.00 Calculus.fast.json")
    t.write_outputs("2026-09-07 10.00 Calculus", Path("2026-09-07 10.00 Calculus.m4a"),
                    turns, 1.0, folder, engine="cohere-asr", cls="Calculus", kept=0,
                    quality={"rating": "good", "words_per_min": 160, "draft_share": 0.0, "why": "ok"})
    accurate = json.loads((folder / "2026-09-07 10.00 Calculus.json").read_text())
    fast = json.loads((folder / "2026-09-07 10.00 Calculus.fast.json").read_text())
    if not check("transcript json: the accurate rewrite has status accurate and keeps started_at",
                 accurate.get("status") == "accurate" and accurate.get("started_at") == "2026-09-07T10:00:00"
                 and fast.get("status") == "draft" and accurate.get("id") == draft.get("id"),
                 json.dumps({k: accurate.get(k) for k in ("started_at", "status", "id")})):
        failed += 1
    return failed


def transcribe_clips(catalog: dict, clips: Path, meetings: Path, mode: str) -> int:
    print("== transcription ==")
    cases = catalog["cases"][:3] if mode == "some" else catalog["cases"]
    env = os.environ.copy()
    env["MEETINGS_DIR"] = str(meetings)
    env.setdefault("FLUIDAUDIO_BIN", str(REPO / "vendor/FluidAudio/.build/release/fluidaudiocli"))
    failed = 0
    script = REPO / "engine/transcribe_meetings.py"
    for case in cases:
        src = meetings / "Inbox" / case["recording"]
        proc = subprocess.run(
            [sys.executable, str(script), "--no-notify", str(src)],
            env=env, capture_output=True, text=True,
        )
        found = list((meetings / "Transcripts" / case["className"]).glob("*.json")) if (meetings / "Transcripts" / case["className"]).exists() else []
        found = [p for p in found if not p.name.endswith(".fast.json")]
        ok = proc.returncode == 0 and bool(found)
        text = ""
        if found:
            data = json.loads(found[-1].read_text())
            text = " ".join(t.get("text", "") for t in data.get("turns", [])).lower()
            ok = ok and data.get("class") == case["className"]
            ok = ok and any(k.lower() in text for k in case.get("keywords") or [])
        if not check(f"{case['id']}: fast pass files the clip as {case['className']} and hears a course word",
                     ok, (proc.stderr or proc.stdout)[-300:]):
            failed += 1
    return failed


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fetch", action="store_true", help="download lecture clips before testing")
    parser.add_argument("--transcribe", action="store_true", help="transcribe three lecture clips")
    parser.add_argument("--transcribe-all", action="store_true", help="transcribe every lecture clip")
    parser.add_argument("--schedules-only", action="store_true")
    parser.add_argument("--lectures-only", action="store_true")
    args = parser.parse_args()

    status = 0
    if not args.lectures_only:
        status |= run_parser()
    if not args.schedules_only:
        mode = "all" if args.transcribe_all else ("some" if args.transcribe else None)
        status |= lecture_suite(args.fetch, mode)
    print("suite: OK" if status == 0 else "suite: FAILED")
    return status


if __name__ == "__main__":
    sys.exit(main())

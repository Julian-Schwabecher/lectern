#!/usr/bin/env python3
"""Lectern test bed: catalog cases, isolated sandboxes, one report."""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import wave
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

APP = Path(__file__).resolve().parents[1]
REPO = APP.parent
TESTDATA = APP / "testdata"
PARSER = TESTDATA / "parser-db"
LECTURES = TESTDATA / "lectures"
RESULTS = Path(__file__).resolve().parent / "results"
PARSER_OCR_CACHE = Path(__file__).resolve().parent / "ocr-cache"
BIN = APP / "build" / "Lectern.app" / "Contents" / "MacOS" / "Lectern"
FLUID = APP / "build" / "Lectern.app" / "Contents" / "MacOS" / "fluidaudiocli"
SUPPORT = Path.home() / "Library/Application Support/Lectern"
SET = ["-reminderOn", "YES", "-reminderMinutes", "10", "-menuBarOn", "YES", "-menuBarItemSystemAudio", "YES"]
DEFAULT_SUITES = ["selftest", "parser", "lectures", "pipeline", "ui", "flow"]


def binary() -> Path:
    if not BIN.exists():
        sys.exit("Build the app first: app/build.sh --build-only")
    return BIN


def load_json(path: Path):
    return json.loads(path.read_text())


def catalog() -> list[dict]:
    cases: list[dict] = []
    cases.append({"id": "selftest-all", "suite": "selftest", "kind": "selftest"})

    parser = load_json(PARSER / "catalog.json")
    for case in parser["cases"]:
        cases.append({
            "id": f"parser-{case['id']}",
            "suite": "parser",
            "kind": "parser",
            "case": case,
        })

    lectures = load_json(LECTURES / "catalog.json")
    for case in lectures["cases"]:
        for mode in ("named", "generic", "folder"):
            cases.append({
                "id": f"lecture-{case['id']}-{mode}",
                "suite": "lectures",
                "kind": "lecture-file",
                "mode": mode,
                "case": case,
            })
        for keyword in case.get("keywords") or []:
            cases.append({
                "id": f"lecture-{case['id']}-search-{keyword}",
                "suite": "lectures",
                "kind": "lecture-search",
                "query": keyword,
                "case": case,
            })
        cases.append({
            "id": f"lecture-{case['id']}-search-miss",
            "suite": "lectures",
            "kind": "lecture-search",
            "query": "no-such-phrase-xyz",
            "miss": True,
            "case": case,
        })
        cases.append({
            "id": f"flow-{case['id']}",
            "suite": "flow",
            "kind": "flow",
            "case": case,
        })
        cases.append({
            "id": f"transcribe-{case['id']}",
            "suite": "transcribe",
            "kind": "transcribe",
            "case": case,
        })

    pipeline = [
        ("pipeline-json", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-json"]),
        ("pipeline-index", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-index"]),
        ("pipeline-live", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-live"]),
        ("pipeline-publish", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-publish"]),
        ("pipeline-capture", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-capture"]),
        ("pipeline-slides", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-slides"]),
        ("pipeline-chapters", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-chapters"]),
        ("pipeline-confidence", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-confidence"]),
        ("pipeline-backfill", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-backfill-words"]),
        ("pipeline-acoustics", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-acoustics"]),
        ("pipeline-transfer", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-transfer"]),
        ("pipeline-questions", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-questions"]),
        ("pipeline-math", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-math"]),
        ("pipeline-namer-rules", [sys.executable, str(REPO / "transcribe_meetings.py"), "--selftest-namer"]),
        ("pipeline-namer", [sys.executable, str(REPO / "namer.py"), "--selftest"]),
        ("pipeline-naming", [sys.executable, str(REPO / "naming.py"), "--selftest"]),
        ("pipeline-math-latex", [sys.executable, str(REPO / "math_latex.py"), "--selftest"]),
        ("pipeline-cloud", [sys.executable, str(REPO / "cloud_clients.py"), "--selftest"]),
        ("pipeline-import-transfer", [sys.executable, str(REPO / "import_transfer.py"), "--selftest"]),
        ("pipeline-schema", [sys.executable, str(TESTDATA / "check_transcript.py")]),
        ("pipeline-models-dry", [
            sys.executable, str(REPO / "models.py"), "download", "--draft", "--dry-run",
            "--fast", "cohere-nano", "--accurate", "cohere2", "--diarizer", "pyannote",
        ]),
    ]
    for pid, cmd in pipeline:
        cases.append({"id": pid, "suite": "pipeline", "kind": "pipeline", "cmd": cmd})

    # Each page has to show words from one of its own cards, so a blank page fails.
    pages = {
        "Today": ["Record", "Classes", "Latest lectures"], "Activity": ["Nothing is processing", "Last run"], "Lectures": ["Calculus"],
        "Schedule": ["Upload"], "Dictionary": ["Refresh from documents"], "Models": ["Draft marketplace", "Naming scheme"],
        "Integrations": ["Transfer", "Canvas"], "Recording": ["Record reminder", "Input volume"], "General": ["Menu bar", "Factory reset"],
    }
    for page, words in pages.items():
        cases.append({
            "id": f"ui-page-{page.lower()}",
            "suite": "ui",
            "kind": "ui",
            "steps": [f"page {page}", *(["wait 1500"] if page == "Models" else []),
                      *(f"expect {word}" for word in words), f"snapshot {page.lower()}"],
        })
    cases.append({
        "id": "ui-lectures-open-search-seek",
        "suite": "ui",
        "kind": "ui",
        "steps": [
            "page Lectures", "open-lecture 0", "expect Calculus",
            "search derivative", "expect derivative", "expect-not No matches", "search ",
            "seek-word", "snapshot lectures",
        ],
    })
    cases.append({
        "id": "ui-lectures-divider",
        "suite": "ui",
        "kind": "ui",
        "steps": ["page Lectures", "sweep-list", "snapshot lectures-divider"],
    })
    # Typing in the toolbar's search field on another page has to end up on Lectures, with the match in its row.
    cases.append({
        "id": "ui-search-from-today",
        "suite": "ui",
        "kind": "ui",
        "steps": ["page Today", "find derivative", "expect Calculus", "expect derivative", "expect-not Physics", "page Today", "expect Latest lectures"],
    })
    cases.append({
        "id": "ui-lectures-one-class",
        "suite": "ui",
        "kind": "ui",
        "steps": ["class Calculus", "expect derivative", "expect-not Physics", "snapshot class", "class "],
    })
    cases.append({
        "id": "ui-record-menu",
        "suite": "ui",
        "kind": "ui",
        "steps": ["page Activity", "expect-menu Calculus", "expect-menu Physics", "expect-menu One-off Recording"],
    })
    for query in ("derivative", "Limits", "Calculus", "no-such-phrase-xyz"):
        cases.append({
            "id": f"ui-search-{query}",
            "suite": "ui",
            "kind": "ui",
            "steps": ["page Lectures", f"search {query}", "snapshot search"],
            "query": query,
        })

    cases.append({"id": "hardware-mic-input", "suite": "hardware", "kind": "hardware-mic"})
    cases.append({"id": "hardware-marks", "suite": "hardware", "kind": "hardware-marks"})
    cases.append({"id": "hardware-slot", "suite": "hardware", "kind": "hardware-slot"})
    return cases


def sandbox(prefix: str) -> Path:
    root = Path(tempfile.mkdtemp(prefix=f"lectern-bed-{prefix}-"))
    for name in ("meetings/Inbox", "meetings/Transcripts", "meetings/Vocab", "work", "caches", "agents", "out"):
        (root / name).mkdir(parents=True, exist_ok=True)
    watchdog = root / "watchdog.sh"
    watchdog.write_text("#!/bin/zsh -f\nprint \"All good.\"\n")
    watchdog.chmod(0o755)
    (root / "naming.json").write_text('{"preset":"current"}\n')
    models = SUPPORT / "models.json"
    if models.exists():
        shutil.copy2(models, root / "work" / "models.json")
    else:
        (root / "work" / "models.json").write_text('{"fast":"cohere-nano","accurate":"cohere2"}\n')
    for name in ("runtime", "venv", "embed"):
        src = SUPPORT / name
        dest = root / "work" / name
        if src.exists() and not dest.exists():
            dest.symlink_to(src)
    return root


def case_env(root: Path) -> dict:
    env = os.environ.copy()
    env.update({
        "MEETINGS_DIR": str(root / "meetings"),
        "WORK_DIR": str(root / "work"),
        "CACHES_DIR": str(root / "caches"),
        "LAUNCH_AGENTS_DIR": str(root / "agents"),
        "WATCHDOG": str(root / "watchdog.sh"),
        "LECTERN_SUPPORT": str(root / "work"),
        "NAMING_CONFIG": str(root / "naming.json"),
        "MODEL_CONFIG": str(root / "work" / "models.json"),
        "LECTERN_TEST_LID": "open",
        "LIVE_DRAFT": "0",
        "TRANSCRIBER": str(REPO / "transcribe_meetings.py"),
        "FLUIDAUDIO_BIN": str(FLUID),
        "MODEL_CATALOG": str(REPO / "models.json"),
    })
    return env


def run_cmd(cmd: list[str], env: dict, timeout: int = 120) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=timeout)


def result(case: dict, ok: bool, detail: str, started: float, extra: dict | None = None, ms: int | None = None) -> dict:
    row = {
        "id": case["id"],
        "suite": case["suite"],
        "ok": ok,
        "ms": int((time.time() - started) * 1000) if ms is None else ms,
        "detail": detail,
    }
    if extra:
        row.update(extra)
    return row


def seed_lecture_fixture(meetings: Path, case: dict) -> Path:
    cls = case["className"]
    folder = meetings / "Transcripts" / cls
    folder.mkdir(parents=True, exist_ok=True)
    stem = Path(case["recording"]).stem
    keywords = case.get("keywords") or ["lecture"]
    spoken = "Today we continue with " + " and ".join(keywords) + "."
    payload = {
        "engine": "qwen3-asr",
        "class": cls,
        "duration": 8,
        "turns": [{
            "speaker": "Instructor",
            "start": 0,
            "end": 8,
            "text": spoken,
            "words": [{"text": "Today", "start": 0.0, "end": 0.4}] + [
                {"text": word, "start": 0.5 + i * 0.4, "end": 0.8 + i * 0.4} for i, word in enumerate(keywords)
            ],
        }],
    }
    if case.get("audio"):   # four silent seconds, so a click on a word has something to play
        sound = meetings / "Processed" / cls / f"{stem}.wav"
        sound.parent.mkdir(parents=True, exist_ok=True)
        with wave.open(str(sound), "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(8000)
            w.writeframes(bytes(8000 * 2 * 4))
        payload["audio"] = f"Processed/{cls}/{stem}.wav"
    json_path = folder / f"{stem}.json"
    json_path.write_text(json.dumps(payload))
    (folder / f"{stem}.md").write_text(f"# {cls}\n")
    return json_path


def run_selftest(case: dict) -> list[dict]:
    started = time.time()
    proc = subprocess.run([str(APP / "selftest.sh")], capture_output=True, text=True, timeout=300)
    rows = []
    seen: dict[str, int] = {}
    for line in (proc.stdout or "").splitlines():
        if line.startswith("ok   ") or line.startswith("FAIL "):
            ok = line.startswith("ok   ")
            detail = line[5:]
            slug = detail.split(":")[0].strip().replace(" ", "-")[:70]
            seen[slug] = seen.get(slug, 0) + 1
            ident = f"selftest-{slug}" if seen[slug] == 1 else f"selftest-{slug}-{seen[slug]}"
            rows.append({
                "id": ident,
                "suite": "selftest",
                "ok": ok,
                "ms": 0,
                "detail": detail,
            })
    if not rows:
        rows.append(result(case, False, (proc.stderr or proc.stdout or "selftest produced no checks")[-400:], started))
    elif proc.returncode != 0 and all(r["ok"] for r in rows):
        rows.append(result(case, False, f"selftest exit {proc.returncode}", started))
    return rows


def run_parser(case: dict) -> dict:
    started = time.time()
    spec = case["case"]
    root = sandbox(case["id"])
    try:
        source = PARSER / spec["source"]
        vocab = PARSER / "vocab" / spec["vocab"]
        out = root / "out" / "slots.json"
        env = case_env(root)
        env["MEETINGS_DIR"] = str(vocab)
        PARSER_OCR_CACHE.mkdir(parents=True, exist_ok=True)
        # The cache holds parsed lines, so text a different build read would hide a parser change.
        app_time = binary().stat().st_mtime
        for old in PARSER_OCR_CACHE.rglob("*.json"):
            try:
                if old.stat().st_mtime < app_time:
                    old.unlink()
            except FileNotFoundError:
                pass  # another case got there first
        env["CACHES_DIR"] = str(PARSER_OCR_CACHE)
        proc = run_cmd([str(binary()), "--selftest-import", str(source), spec["asOf"], str(out), *SET], env)
        got = []
        if out.exists():
            got = [slot["key"] for slot in load_json(out).get("slots", [])]
        expect = spec.get("expect") or []
        known_gap = bool(spec.get("knownGap"))
        ok = sorted(got) == sorted(expect)
        if known_gap and not ok:
            return result(case, True, f"known gap: expected {len(expect)}, got {len(got)}", started, {"gap": True})
        detail = "ok" if ok else f"expected {expect}, got {got}"
        if proc.returncode != 0 and not ok:
            detail += f" exit {proc.returncode} {(proc.stderr or '')[-200:]}"
        return result(case, ok, detail, started)
    finally:
        shutil.rmtree(root, ignore_errors=True)


def lecture_meetings(root: Path) -> Path:
    meetings = root / "meetings"
    vocab = meetings / "Vocab"
    src = PARSER / "vocab" / "lectures" / "Vocab"
    if vocab.exists():
        shutil.rmtree(vocab)
    shutil.copytree(src, vocab)
    (meetings / "Inbox").mkdir(exist_ok=True)
    return meetings


def run_lecture_file(case: dict) -> dict:
    started = time.time()
    spec = case["case"]
    clip = LECTURES / "media" / "clips" / f"{spec['id']}.m4a"
    if not clip.exists():
        return result(case, False, f"missing clip {clip}", started)
    root = sandbox(case["id"])
    try:
        meetings = lecture_meetings(root)
        inbox = meetings / "Inbox"
        if case["mode"] == "named":
            dest = inbox / spec["recording"]
        elif case["mode"] == "generic":
            dest = inbox / spec["genericRecording"]
        else:
            folder = inbox / spec["className"]
            folder.mkdir(exist_ok=True)
            dest = folder / spec["genericRecording"]
        shutil.copy2(clip, dest)
        env = case_env(root)
        code = (
            "import os, sys\nfrom pathlib import Path\n"
            "sys.path.insert(0, os.environ['REPO'])\n"
            "import transcribe_meetings as t\n"
            "print(t.detect_class(Path(sys.argv[1])) or '')\n"
        )
        env["REPO"] = str(REPO)
        proc = run_cmd([sys.executable, "-c", code, str(dest)], env)
        got = (proc.stdout or "").strip()
        if case["mode"] == "generic":
            ok = got == ""
            detail = "unnamed" if ok else f"filed as {got}"
        else:
            ok = got == spec["className"]
            detail = got or "no class"
        return result(case, ok, detail, started)
    finally:
        shutil.rmtree(root, ignore_errors=True)


def run_lecture_search(case: dict) -> dict:
    started = time.time()
    spec = case["case"]
    root = sandbox(case["id"])
    try:
        meetings = lecture_meetings(root)
        seed_lecture_fixture(meetings, spec)
        out = root / "out" / "search.txt"
        env = case_env(root)
        proc = run_cmd([str(binary()), "--selftest-lecture-search", case["query"], str(out)], env)
        text = out.read_text() if out.exists() else ""
        if case.get("miss"):
            ok = text.strip() == ""
            detail = "empty" if ok else text.strip()
        else:
            ok = bool(text.strip())
            detail = text.strip() or (proc.stderr or "no match")[-200:]
        return result(case, ok, detail, started)
    finally:
        shutil.rmtree(root, ignore_errors=True)


def run_pipeline(case: dict) -> dict:
    started = time.time()
    root = sandbox(case["id"])
    try:
        env = case_env(root)
        if case["id"] == "pipeline-models-dry":
            env["FLUIDAUDIO_MODELS"] = str(root / "empty-fluid")
            env["HUGGINGFACE_HUB_CACHE"] = str(root / "empty-hf")
        proc = run_cmd(case["cmd"], env, timeout=180)
        text = ((proc.stdout or "") + (proc.stderr or "")).strip()
        if case["id"] == "pipeline-models-dry":
            ok = proc.returncode == 0 and "missing draft:cohere-nano" in text
        elif case["id"] == "pipeline-schema":
            ok = proc.returncode == 0 and text.splitlines()[-1:] == ["OK"]
        else:
            last = text.splitlines()[-1] if text else ""
            ok = proc.returncode == 0 and (last == "OK" or last.endswith("OK") or "OK" in last)
        return result(case, ok, text.splitlines()[-1] if text else f"exit {proc.returncode}", started)
    finally:
        shutil.rmtree(root, ignore_errors=True)


def ui_script(cases: list[dict]) -> str:
    lines: list[str] = []
    for case in cases:
        lines.append(f"case {case['id']}")
        lines.extend(case["steps"])
    return "\n".join(lines) + "\n"


def score_ui_case(case: dict, out: Path, proc: subprocess.CompletedProcess, started: float) -> dict:
    steps_path = out / "steps.json"
    report = load_json(steps_path) if steps_path.exists() else {}
    steps = report.get("steps") or []
    if not steps_path.exists():
        detail = (proc.stderr or proc.stdout or "no case report")[-300:]
        return result(case, False, detail, started, {"steps": []}, ms=0)
    ok = report.get("ok") is True
    detail = "ok" if ok else "; ".join(report.get("problems") or []) or (proc.stderr or proc.stdout or "failed")[-300:]
    query = case.get("query")
    if ok and query:
        text = ""
        dump = out / "search.txt"
        if dump.exists():
            text = dump.read_text()
        lines = text.splitlines()
        if query == "no-such-phrase-xyz":
            ok = "No matches" in lines and "Final" not in lines
        else:
            ok = "No matches" not in lines and "1 lecture" in lines and "Physics" not in lines
        if not ok:
            detail = "search dump did not match"
    pngs = list(out.glob("*.png"))
    if case["steps"][-1].startswith("snapshot") and not pngs:
        ok = False
        detail = "snapshot missing"
    ms = report.get("ms")
    if not isinstance(ms, int):
        ms = sum(int(step.get("ms") or 0) for step in steps)
    extra = {"steps": steps}
    if report.get("problems"):
        extra["problems"] = report["problems"]
    return result(case, ok, detail, started, extra, ms=ms)


def run_ui_cases(cases: list[dict]) -> list[dict]:
    started = time.time()
    root = sandbox("ui")
    try:
        meetings = root / "meetings"
        (meetings / "Vocab" / "Calculus.txt").write_text("@match: Calc, MATH101, Calculus\nderivative\n")
        seed_lecture_fixture(meetings, {
            "className": "Calculus",
            "recording": "2026-11-04 14.10 Calculus – Limits.m4a",
            "keywords": ["the", "chain", "rule", "for", "a", "derivative"],
            "audio": True,
        })
        # A second class, so a list that is not filtered shows. Its lecture is older: row 0 stays the Calculus one.
        seed_lecture_fixture(meetings, {
            "className": "Physics",
            "recording": "2026-11-03 10.10 Physics.m4a",
            "keywords": ["momentum"],
        })
        (root / "work" / "class-list.json").write_text('["Calculus", "Physics"]')
        out = root / "out"
        script = out / "script.txt"
        script.write_text(ui_script(cases))
        env = case_env(root)
        timeout = max(60, 15 * len(cases))
        proc = run_cmd([str(binary()), "--uitest-ui", str(out), "--script", str(script), *SET], env, timeout=timeout)
        rows = []
        for case in cases:
            rows.append(score_ui_case(case, out / case["id"], proc, started))
        if not any((out / case["id"] / "steps.json").exists() for case in cases):
            detail = (proc.stderr or proc.stdout or f"exit {proc.returncode}")[-300:]
            return [result(case, False, detail or "UI process wrote no case reports", started) for case in cases]
        return rows
    finally:
        shutil.rmtree(root, ignore_errors=True)


def run_ui(case: dict) -> dict:
    return run_ui_cases([case])[0]


def run_flow(case: dict) -> dict:
    started = time.time()
    spec = case["case"]
    clip = LECTURES / "media" / "clips" / f"{spec['id']}.m4a"
    if not clip.exists():
        return result(case, False, f"missing clip {clip}", started)
    root = sandbox(case["id"])
    try:
        meetings = lecture_meetings(root)
        env = case_env(root)
        env["LECTERN_FILE_MIC"] = str(clip)
        proc = run_cmd(
            [str(binary()), "--uitest-flow", str(clip), str(root / "out"), "--class", spec["className"], "--fast", *SET],
            env, timeout=60,
        )
        report = load_json(root / "out" / "flow.json") if (root / "out" / "flow.json").exists() else {}
        ok = proc.returncode == 0 and report.get("ok") is True
        detail = "ok" if ok else "; ".join(report.get("problems") or []) or (report.get("error") or proc.stderr or "")[-300:]
        return result(case, ok, detail, started)
    finally:
        shutil.rmtree(root, ignore_errors=True)


def run_transcribe(case: dict) -> dict:
    started = time.time()
    spec = case["case"]
    clip = LECTURES / "media" / "clips" / f"{spec['id']}.m4a"
    if not clip.exists():
        return result(case, False, f"missing clip {clip}", started)
    root = sandbox(case["id"])
    try:
        meetings = lecture_meetings(root)
        dest = meetings / "Inbox" / spec["recording"]
        shutil.copy2(clip, dest)
        env = case_env(root)
        py = root / "work" / "runtime" / "python" / "bin" / "python3"
        python = str(py) if py.exists() else sys.executable
        proc = run_cmd([python, str(REPO / "transcribe_meetings.py"), "--no-notify", str(dest)], env, timeout=300)
        found = list((meetings / "Transcripts" / spec["className"]).glob("*.json")) if (meetings / "Transcripts" / spec["className"]).exists() else []
        found = [p for p in found if not p.name.endswith(".fast.json") and p.name != "index.json"]
        text = ""
        ok = proc.returncode == 0 and bool(found)
        if found:
            data = load_json(found[-1])
            text = " ".join(t.get("text", "") for t in data.get("turns", [])).lower()
            ok = ok and data.get("class") == spec["className"]
            ok = ok and any(k.lower() in text for k in spec.get("keywords") or [])
        detail = text[:200] if ok else ((proc.stderr or proc.stdout or "no transcript")[-300:])
        return result(case, ok, detail, started)
    finally:
        shutil.rmtree(root, ignore_errors=True)


def run_hardware(case: dict) -> dict:
    started = time.time()
    root = sandbox(case["id"])
    try:
        env = case_env(root)
        env.pop("LECTERN_TEST_LID", None)
        out = root / "out"
        if case["kind"] == "hardware-mic":
            proc = run_cmd([str(binary()), "--selftest-mic-input", str(out)], env)
            status = (out / "mic-input-status.txt").read_text().strip() if (out / "mic-input-status.txt").exists() else ""
            ok = status == "OK"
            detail = status or (proc.stderr or "")[-200:]
        elif case["kind"] == "hardware-marks":
            proc = run_cmd([str(binary()), "--selftest-marks", str(out)], env, timeout=20)
            marks = list(out.glob("*.marks.json"))
            labels = []
            if marks:
                labels = [m.get("label") for m in load_json(marks[0]).get("marks", [])]
            ok = labels == ["didn't follow", "this matters", "deadline"]
            detail = ",".join(labels) or (proc.stderr or "no marks")[-200:]
        else:
            proc = run_cmd([str(binary()), "--selftest-slot", str(out)], env, timeout=20)
            slots = list(out.glob("*.slot.json"))
            ok = False
            detail = "no slot"
            if slots:
                data = load_json(slots[0])
                ok = data.get("course") == "MATH101" and data.get("class") == "Calculus"
                detail = json.dumps({k: data.get(k) for k in ("course", "kind", "room", "class")})
        return result(case, ok, detail, started)
    finally:
        shutil.rmtree(root, ignore_errors=True)


def run_case(case: dict) -> list[dict]:
    kind = case["kind"]
    if kind == "selftest":
        return run_selftest(case)
    runners = {
        "parser": run_parser,
        "lecture-file": run_lecture_file,
        "lecture-search": run_lecture_search,
        "pipeline": run_pipeline,
        "ui": run_ui,
        "flow": run_flow,
        "transcribe": run_transcribe,
        "hardware-mic": run_hardware,
        "hardware-marks": run_hardware,
        "hardware-slot": run_hardware,
    }
    return [runners[kind](case)]


def select_cases(cases: list[dict], args: argparse.Namespace) -> list[dict]:
    if args.failed:
        summary = RESULTS / "summary.json"
        if not summary.exists():
            sys.exit("No previous results. Run app/testbed.sh first.")
        failed = {row["id"] for row in load_json(summary)["results"] if not row["ok"]}
        # selftest expands to many ids; rerun the suite if any selftest check failed
        if any(i.startswith("selftest-") for i in failed):
            failed.add("selftest-all")
        return [c for c in cases if c["id"] in failed or (c["kind"] == "selftest" and "selftest-all" in failed)]
    if args.target:
        if args.target in {c["suite"] for c in cases}:
            return [c for c in cases if c["suite"] == args.target]
        match = [c for c in cases if c["id"] == args.target]
        if not match:
            sys.exit(f"No case or suite named {args.target}")
        return match
    suites = args.suite or DEFAULT_SUITES
    return [c for c in cases if c["suite"] in suites]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", nargs="?", help="suite or case id")
    parser.add_argument("--suite", action="append", help="suite to run; repeatable")
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--failed", action="store_true")
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()

    cases = catalog()
    if args.list:
        for case in cases:
            print(f"{case['suite']:12} {case['id']}")
        print(f"{len(cases)} catalog entries")
        return 0

    binary()
    chosen = select_cases(cases, args)
    RESULTS.mkdir(parents=True, exist_ok=True)
    rows: list[dict] = []

    serial_kinds = {"selftest", "ui", "flow", "transcribe", "hardware-mic", "hardware-marks", "hardware-slot"}
    parallel = [c for c in chosen if c["kind"] not in serial_kinds]
    serial = [c for c in chosen if c["kind"] in serial_kinds]

    if parallel:
        with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
            futs = {pool.submit(run_case, case): case for case in parallel}
            for fut in as_completed(futs):
                rows.extend(fut.result())
                last = rows[-1]
                print(("ok   " if last["ok"] else "FAIL ") + last["id"] + ("" if last["ok"] else f": {last['detail']}"))

    i = 0
    while i < len(serial):
        case = serial[i]
        if case["kind"] == "ui":
            batch = []
            while i < len(serial) and serial[i]["kind"] == "ui":
                batch.append(serial[i])
                i += 1
            got = run_ui_cases(batch)
        else:
            got = run_case(case)
            i += 1
        rows.extend(got)
        for row in got:
            print(("ok   " if row["ok"] else "FAIL ") + row["id"] + ("" if row["ok"] else f": {row['detail']}"))

    rows.sort(key=lambda r: (r["suite"], r["id"]))
    failed = [r for r in rows if not r["ok"]]
    summary = {
        "ok": not failed,
        "total": len(rows),
        "passed": len(rows) - len(failed),
        "failed": len(failed),
        "results": rows,
    }
    (RESULTS / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    for row in rows:
        (RESULTS / f"{row['id']}.json").write_text(json.dumps(row, indent=2) + "\n")
    print(f"testbed: {summary['passed']} passed, {summary['failed']} failed, {summary['total']} total")
    return 0 if summary["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())

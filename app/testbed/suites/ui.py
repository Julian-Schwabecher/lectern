"""The status window, clicked through off screen by app/uitest.swift.

A case is a script. Cases in one group share a process, so the window opens once for all of them; a case that
restarts the app or changes settings gets a process of its own.
"""
import json
import platform
import shutil
import time
from functools import partial
from pathlib import Path

from bed import CASES, RESULTS, RUN, Box, Case, Skip, Stuck, case, expect, judge, load_json, same
from suites.lectures import LECTURES, seed

SET = ["-reminderOn", "YES", "-reminderMinutes", "10"]
SHOTS = RESULTS / "ui"      # the pictures of the last run
PAGES = {
    "Overview": ["Record now", "All good", "Drop a recording here", "Run accurate pass now"],
    "Jobs": ["Nothing is processing"],
    "Lectures": ["All classes", "Today we continue with"],
    "Schedule": ["Next up", "Drop a timetable here", "Upload schedule…"],
    "Dictionary": ["Calculus", "Word list", "derivative"],
    "Models": ["Recommended for this Mac", "Cohere Transcribe 2.0 Nano", "Cloud clients", "Naming scheme"],
    "Integrations": ["Drop an export here", "Canvas URL", "Access token"],
    "Settings": ["Quality", "Show Lectern in the menu bar", "Advanced settings…", "Factory reset…"],
}


def library(box: Box) -> None:
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101, Calculus\nderivative\n")
    for spec in LECTURES:
        seed(box.meetings, spec)


def click_through(box: Box, scripts: dict[str, list[str]], **kw) -> dict[str, dict]:
    """Run scripts in one app process. {id: its report, with the folder its files are in}"""
    script = box.write("script.txt", "".join(f"case {i}\n" + "".join(f"{s}\n" for s in steps) for i, steps in scripts.items()))
    out = box.out / f"ui-{time.monotonic_ns()}"
    done = box.app("--uitest-ui", out, "--script", script, *SET, ok=None, **kw)
    reports = {}
    for i in scripts:
        path = out / i / "steps.json"
        expect(path.exists(), f"the app stopped before {i}: exit {done.returncode} {done.stderr[-300:]}")
        reports[i] = {**load_json(path), "folder": out / i}
    return reports


def passed(report: dict) -> None:
    if report["problems"]:
        raise Stuck("; ".join(report["problems"]))


def note(report: dict, step: str) -> str:
    return next(s["note"] for s in report["steps"] if s["step"] == step)


# ---------------------------------------------------------------- one shared window


def shared_window(cases: list[Case]) -> list[dict]:
    started = time.monotonic()
    box = Box("ui", timeout=60 + 5 * len(cases))
    library(box)
    try:
        reports = click_through(box, {c.id: c.steps for c in cases})
        rows = []
        for c in cases:
            report = reports[c.id]
            ms = sum(s["ms"] for s in report["steps"])
            rows.append(judge(c, started, partial(c.check, report), ms))
            kept = RESULTS / "failures" / c.id
            shutil.rmtree(kept, ignore_errors=True)
            if rows[-1]["status"] == "fail":
                rows[-1]["kept"] = str(shutil.copytree(report["folder"], kept))
            pictures = SHOTS / c.id
            shutil.rmtree(pictures, ignore_errors=True)
            if any(report["folder"].glob("*.png")):
                shutil.copytree(report["folder"], pictures)
        return rows
    finally:
        box.close()


def ui(name: str, steps: list[str], about: str, check=passed, known: str = "") -> None:
    c = Case("ui", f"ui-{name}", None, about, known=known, batch=shared_window)
    c.steps, c.check = steps, check
    CASES.append(c)


for page, words in PAGES.items():
    ui(f"page-{page.lower()}", [f"page {page}", *(f"sees {w}" for w in words), "snapshot page"],
       "The page opens, says what it is for, and can be pictured.")


def faults(path: Path, but: str = "no such text") -> dict[str, list[str]]:
    """What an `audit` found wrong, without the cut-off text that starts with `but`."""
    audit = load_json(path)
    expect(audit["checked"] >= 4, f"{path.name}: only {audit['checked']} things on it")
    audit["cut"] = [s for s in audit["cut"] if not s.startswith(but)]
    return {k: audit[k] for k in ("cut", "faint", "outside", "overlapping", "unnamed") if audit[k]}


def tidy(report: dict) -> None:
    passed(report)
    audit = next(report["folder"].glob("*.audit.json"))
    dark = any(s["step"] == "appearance dark" for s in report["steps"])
    same(load_json(audit)["look"], "dark" if dark else "light", "the look the page had")
    same(faults(audit), {}, "layout faults")


CAPTION = "the caption under Naming scheme on Models is one line tall and needs two, so its last words are cut off"
CUT = {("models", "default"): CAPTION, ("models", "large"): CAPTION, ("models", "small"): CAPTION,
       ("overview", "small"): "the last line under Record now is cut off"}
if int(platform.mac_ver()[0].split(".")[0]) < 27:
    CUT = {("models", "large"): CAPTION}   # macOS 26 breaks these lines elsewhere, and the others fit
for page in PAGES:
    for size, wh in (("default", "900x640"), ("small", "720x480"), ("large", "1500x950")):
        ui(f"layout-{page.lower()}-{size}", [f"resize {wh}", f"page {page}", "audit", "resize 900x640"],
           "No text is cut off, nothing overlaps or leaves the window, and every button has a name.",
           tidy, CUT.get((page.lower(), size), ""))
    ui(f"dark-{page.lower()}", ["appearance dark", f"page {page}", "audit", "appearance light"],
       "In dark mode every label still stands out from the window.",
       tidy, CUT.get((page.lower(), "default"), ""))

ui("lecture-list", ["page Lectures", f"rows {len(LECTURES)}", *(f"row {s['id']}" for s in LECTURES)],
   "Every lecture has a row.")
SAY = [s["id"] for s in LECTURES if any("derivative" in word for word in [s["id"], *s["keywords"]])]
ui("lecture-search", ["search derivative", f"rows {len(SAY)}", *(f"row {i}" for i in SAY), "search ", f"rows {len(LECTURES)}"],
   "A search leaves only the lectures that say the word, and clearing it brings the rest back.")
ui("lecture-search-miss", ["search no-such-phrase-xyz", "rows 0", "refute calc-limits", "search "],
   "A word nobody said finds nothing.")
ui("lecture-filter", ["page Lectures", "choose All classes = Calculus", "rows 4", "refute physics-units",
                      "search tangent", "rows 1", "search ", "choose Calculus = All classes", f"rows {len(LECTURES)}"],
   "The class menu narrows the list, and a search stays inside it.")
ui("lecture-open", ["page Lectures", "search physics-units", "open-lecture 0", "sees Today we continue with", "sees Physics",
                    "enabled Copy transcript", "enabled Show file", "search "],
   "Opening a lecture shows its words and its actions.")


def untimed() -> None:
    if RUN.coverage:
        raise Skip("not timed with coverage counters in the app")


def quick(report: dict) -> None:
    passed(report)
    untimed()
    slow = {s["step"]: s["cpuMs"] for s in report["steps"][len(PAGES):] if s["cpuMs"] > 120}
    same(slow, {}, "pages that took over 120 ms of work to come back to")


ui("speed-return", [f"page {p}" for p in PAGES] * 2, "Coming back to a page does not build it again.", quick)


# ---------------------------------------------------------------- cases with a process of their own


def alone(name: str, about: str, known: str = "", **kw):
    def add(fn):
        fn.__doc__ = about
        return case("ui", name, known=known, **kw)(fn)
    return add


@alone("settings-survive", "What is changed in Settings is still so after the app restarts.")
def settings_survive(box: Box):
    changes = ["Show the red dot while recording = off", "Show the elapsed time while recording = off"]
    menus = {"Quality": None, "Ask": None}
    first = click_through(box, {"look": ["page Settings", "dump"]})["look"]
    controls = load_json(first["folder"] / "dump.dump.json")["controls"]
    for name in menus:
        expect(any(c["row"] == name for c in controls), f"Settings has no {name} menu")
    steps = ["page Settings", *(f"switch {c}" for c in changes), "choose Quality = High (160 kbps)"]
    report = click_through(box, {"change": steps})["change"]
    passed(report)
    again = click_through(box, {"again": ["page Settings", *(f"switched {c}" for c in changes),
                                          "chosen Quality = High (160 kbps)"]})["again"]
    passed(again)


@alone("model-choice", "Choosing a model on Models writes it where the pipeline reads it, and the page agrees after a restart.")
def model_choice(box: Box):
    library(box)
    passed(click_through(box, {"use": ["page Models", "dump before", "click Parakeet v2"]})["use"])
    same(load_json(box.work / "models.json")["fast"], "v2", "the draft model in models.json")
    again = click_through(box, {"again": ["page Models", "dump"]})["again"]
    said = load_json(again["folder"] / "dump.dump.json")["text"]
    expect("Using the recommended pair" not in said, "Models still says the recommended pair is in use")


@alone("reset-cancelled", "Factory reset asks first, and cancelling changes nothing.")
def reset_cancelled(box: Box):
    library(box)
    before = {n: (box.work / n).read_text() for n in box.files(box.work)}
    report = click_through(box, {"reset": ["page Settings", "click Reset", "dialog reset"]})["reset"]
    passed(report)
    same({n: (box.work / n).read_text() for n in before}, before, "Lectern's own files")
    same(len(list(box.transcripts.rglob("*.json"))), len(LECTURES), "transcripts")


@alone("record-and-stop", "Record on Overview makes a recording in the Inbox, and Stop saves it.")
def record_and_stop(box: Box):
    from bed import tone
    sound = tone(box.root / "tone.wav", 20)
    report = click_through(box, {"rec": ["page Overview", "record", "until 5 Stop", "wait 1500", "mark deadline", "stop",
                                         "until 5 Record now"]},
                           env={"LECTERN_FILE_MIC": sound})["rec"]
    passed(report)
    saved = [f for f in box.files(box.inbox) if f.endswith(".m4a")]
    same(len(saved), 1, "recordings in the Inbox")
    marks = [f for f in box.files(box.inbox) if f.endswith(".marks.json")]
    same([m["label"] for m in load_json(box.inbox / marks[0])["marks"]] if marks else [], ["deadline"], "marks")


@alone("many-lectures", "With 400 lectures the list still opens and searches without a long wait.", timeout=120,
       known="the first letter of a search freezes the window while every transcript is read, once per launch (about 12 ms each for short transcripts and 26 ms for real ones, on a busy Mac)")
def many_lectures(box: Box):
    folder = box.transcripts / "Calculus"
    folder.mkdir()
    words = " ".join(f"word{i}" for i in range(4000))
    for n in range(400):
        stem = f"2026-{9 + n // 120:02d}-{n % 28 + 1:02d} {8 + n % 12:02d}.{n % 60:02d} Calculus – topic {n}"
        (folder / f"{stem}.json").write_text(json.dumps({
            "engine": "qwen3-asr", "class": "Calculus", "duration": 3000,
            "turns": [{"speaker": "Instructor", "start": 0, "end": 3000, "text": f"{words} needle{n}"}]}))
    report = click_through(box, {"many": ["page Lectures", "rows 400", "search needle399", "rows 1", "search needle12", "search "]})["many"]
    passed(report)
    untimed()
    slow = {s["step"]: s["cpuMs"] for s in report["steps"] if s["cpuMs"] > 3000}
    same(slow, {}, "steps that took over 3 s of work")

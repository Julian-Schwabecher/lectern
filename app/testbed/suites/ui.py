"""The status window, clicked through off screen by app/uitest.swift.

A case is a script. Cases in one group share a process, so the window opens once for all of them; a case that
restarts the app or changes settings gets a process of its own.
"""
import json
import os
import re
import shutil
import threading
import time
from functools import partial
from pathlib import Path

from bed import CASES, RESULTS, RUN, Box, Case, Skip, Stuck, case, expect, ffmpeg, judge, load_json, same, tone
from suites.lectures import LECTURES, seed

SET = ["-reminderOn", "YES", "-reminderMinutes", "10"]
SHOTS = RESULTS / "ui"      # the pictures of the last run
PAGES = {
    "Today": ["Record", "Classes", "Latest lectures", "Drop a recording or a timetable anywhere on this window"],
    "Schedule": ["No timetable yet", "Upload schedule…", "Or drop a photo, PDF, or calendar file on this window"],
    "Activity": ["Nothing is processing", "Accurate pass", "Run now", "Last run"],
    "Lectures": ["Today we continue with", "Copy transcript"],
}
PANES = {   # of the Settings window
    "General": ["App icon", "Advanced settings…", "Factory reset…", "Folders"],
    "Recording": ["Input volume", "Quality", "Microphone mode", "Soften my typing", "Record reminder", "Edit naming scheme…"],
    "Menu bar": ["Show Lectern in the menu bar", "Show the elapsed time while recording", "Customize menu…"],
    "Models": ["Recommended for this Mac", "Cohere Transcribe 2.0 Nano", "Cloud clients", "Draft marketplace"],
    "Dictionary": ["Calculus", "Language", "derivative", "Refresh from documents"],
    "Integrations": ["Drop an export here", "Canvas URL", "Access token"],
}
TITLES = {"Lectures": "All Lectures"}   # the title of its window, where that is not the name of the page
SIZES = {"default": "900x640", "small": "720x480", "large": "1500x950"}
PANE_SIZES = {"default": "700x620", "small": "620x360", "large": "860x800"}   # Settings gets no narrower or wider, and no taller than the screen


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


def slug(page: str) -> str:
    """A page's name as part of a case's name."""
    return page.lower().replace(" ", "-")


for page, words in {**PAGES, **PANES}.items():
    ui(f"page-{slug(page)}", [f"page {page}", *(f"sees {w}" for w in words), "snapshot page"],
       "The page opens, says what it is for, and can be pictured.")


def faults(path: Path) -> dict[str, list[str]]:
    """What an `audit` found wrong."""
    audit = load_json(path)
    expect(audit["checked"] >= 4, f"{path.name}: only {audit['checked']} things on it")
    return {k: audit[k] for k in ("cut", "faint", "outside", "overlapping", "unnamed") if audit[k]}


def tidy(report: dict) -> None:
    passed(report)
    path, steps = next(report["folder"].glob("*.audit.json")), [s["step"] for s in report["steps"]]
    audit = load_json(path)
    asked = next(s for s in steps if s.startswith("page ")).removeprefix("page ")
    same(audit["window"], TITLES.get(asked, asked), "the window it looked at")
    same(audit["look"], "dark" if "appearance dark" in steps else "light", "the look the page had")
    if resized := [s["note"] for s in report["steps"][:steps.index("audit")] if s["step"].startswith("resize ")]:
        same(audit["size"], resized[-1], "the size the page had")
    same(faults(path), {}, "layout faults")


for page in [*PAGES, *PANES]:
    sizes = SIZES if page in PAGES else PANE_SIZES
    for size, wh in sizes.items():
        # `resize` changes the window in front, so the page comes first. It is opened again at that size.
        ui(f"layout-{slug(page)}-{size}", [f"page {page}", f"resize {wh}", f"page {page}", "audit", f"resize {sizes['default']}"],
           "No text is cut off, nothing overlaps or leaves the window, and every button has a name.", tidy)
    ui(f"dark-{slug(page)}", ["appearance dark", f"page {page}", "audit", "appearance light"],
       "In dark mode every label still stands out from the window.", tidy)

# The card about the iPhone and iPad with the most it can say, and with a sentence that is long.
PHONE = {"trouble": "trouble | says=There is no room left in your iCloud, so transcripts can't go back. Free up some space or get more storage. | checked=7200"
                    " | arriving=2026-11-04 14.10 Introduction to Structures and Materials with a long name.m4a | waiting=12",
         "unavailable": "unavailable | says=This copy of Lectern can't use the link, because it is not signed for iCloud.", "off": "off"}
for state, status in PHONE.items():
    for look in ("light", "dark"):
        ui(f"phone-link-{state}-{look}", [f"appearance {look}", "page Integrations", f"resize {PANE_SIZES['small']}", f"phone-link {status}", "audit",
                                          f"resize {PANE_SIZES['large']}", "picture phone", "phone-link itself", f"resize {PANE_SIZES['default']}", "appearance light"],
           "The card about the iPhone and iPad keeps to its place and can be read, whatever it has to say.", tidy)

ui("lecture-list", ["page Lectures", f"rows {len(LECTURES)}", *(f"row {s['id']}" for s in LECTURES)],
   "Every lecture has a row.")
SAY = [s["id"] for s in LECTURES if any("derivative" in word for word in [s["id"], *s["keywords"]])]
ui("lecture-search", ["search derivative", f"rows {len(SAY)}", *(f"row {i}" for i in SAY), "search ", f"rows {len(LECTURES)}"],
   "A search leaves only the lectures that say the word, and clearing it brings the rest back.")
ui("lecture-search-miss", ["search no-such-phrase-xyz", "rows 0", "sees No matches", "refute calc-limits", "search ", "refute No matches"],
   "A word nobody said finds nothing, and the page says so.")
ui("lecture-filter", ["class Calculus", "rows 4", "refute physics-units", "search tangent", "rows 1", "search ", "rows 4",
                      "class ", f"rows {len(LECTURES)}"],
   "A class in the sidebar narrows the list, and a search stays inside it.")
ui("lecture-divider", ["page Lectures", "sweep-list"],
   "At every width of the list each row is as tall as its text, and the list keeps the width it was dragged to.")
ui("search-from-today", ["page Today", "find derivative", f"rows {len(SAY)}", "find ", f"rows {len(LECTURES)}", "page Today", "sees Latest lectures"],
   "The search field in the toolbar works from any page and ends up on Lectures.")
ui("sidebar-settings", ["page General", "page Today", "click Settings", "sees Factory reset…", "page Models", "page Today", "click Settings",
                        "sees Recommended for this Mac", "page General", "close", "sees Latest lectures"],
   "Settings at the foot of the sidebar opens the Settings window, on the pane it was closed on.")
ui("lecture-open", ["page Lectures", "search physics-units", "open-lecture 0", "sees Today we continue with", "sees Physics",
                    "enabled Copy transcript", "enabled Show file", "search "],
   "Opening a lecture shows its words and its actions.")


SLOWER = 3 if os.environ.get("CI") else 1   # a cloud Mac takes up to three times as long for the same work


def untimed() -> None:
    if RUN.coverage:
        raise Skip("not timed with coverage counters in the app")


def quick(report: dict) -> None:
    passed(report)
    untimed()
    limit = 120 * SLOWER
    slow = {s["step"]: s["cpuMs"] for s in report["steps"][len(PAGES) + len(PANES):] if s["cpuMs"] > limit}
    same(slow, {}, f"pages that took over {limit} ms of work to come back to")


ui("speed-return", [f"page {p}" for p in [*PAGES, *PANES]] * 2, "Coming back to a page does not build it again.", quick)


# ---------------------------------------------------------------- cases with a process of their own


def alone(name: str, about: str, known: str = "", **kw):
    def add(fn):
        fn.__doc__ = about
        return case("ui", name, known=known, **kw)(fn)
    return add


@alone("no-python-yet", "Until Lectern's own Python is installed, what needs it says so. Apple's Python is not started in its place.")
def no_python_yet(box: Box):
    library(box)
    none, missing = {"LECTERN_TEST_PYTHON": ""}, "Lectern's Python is missing"
    report = click_through(box, {"none": [
        "open-window", "page Models", f"until 5 {missing}", "sees Could not read downloaded models", "close",
        "page Activity", "click Run now", f"until 5 {missing}", "page Today", f"until 5 {missing}", "menu"]}, env=none)["none"]
    passed(report)
    expect("Python needed" in note(report, "menu"), f"the menu does not say it: {note(report, 'menu')}")
    box.write("export/Calc_otter_ai.txt", "Limits first.")
    box.app("--selftest-transfer", box.root / "export", box.out / "import", env=none)
    expect(missing in (box.out / "import/integrations.txt").read_text(), "the import does not say it")


@alone("run-now-without-the-disk", "Run now says why the accurate pass did not run when the disk with the Meetings folder is not connected.")
def run_now_without_disk(box: Box):
    disk = box.root / "disk"
    disk.mkdir(0o555)   # nothing can be made here, as in /Volumes
    report = click_through(box, {"run": ["open-window", "page Activity", "click Run now",
                                         f"until 20 Accurate pass skipped: cannot make {disk}"]}, env={"MEETINGS_DIR": disk / "Meetings"})["run"]
    passed(report)


@alone("settings-survive", "What is changed in Settings is still so after the app restarts.")
def settings_survive(box: Box):
    changes = ["Show the red dot while recording = off", "Show the elapsed time while recording = off"]
    report = click_through(box, {"change": ["page Menu bar", *(f"switch {c}" for c in changes), "page Recording",
                                            "choose Quality = High (160 kbps)", "choose Ask = at the start"]})["change"]
    passed(report)
    again = click_through(box, {"again": ["page Menu bar", *(f"switched {c}" for c in changes), "page Recording",
                                          "chosen Quality = High (160 kbps)"]})["again"]
    passed(again)


@alone("sound-level", "Every syllable shows in the sound level on Today, its picture is right, and nothing is drawn while the page is not on screen.")
def sound_level(box: Box):
    # 5 ms of sound every 330 ms. At this rate the recorder gets a buffer every 21 ms, and Today looks ten times a second:
    # each click falls at another point between two looks.
    sound = box.root / "clicks.wav"
    ffmpeg("-f", "lavfi", "-i", "aevalsrc='if(lt(mod(t,0.33),0.005),0.9*sin(2*PI*1000*t),0)':s=192000:d=40", "-ac", "1", sound)
    report = click_through(box, {"level": [
        "open-window", "page Today", "level still", "record", "wait 3000", "level moving", "page Lectures", "wait 400", "level still",
        "page Today", "wait 1300", "level moving", "stop", "wait 200", "level still", "level-picture"]}, env={"LECTERN_FILE_MIC": sound})["level"]
    passed(report)
    bars, loud = (int(n) for n in re.findall(r"\d+", note(report, "level moving")))
    expect(bars >= 15, f"{bars} bars in 3 seconds")
    expect(loud >= 6, f"{loud} of about 9 clicks show in {bars} bars")


@alone("record-in-the-toolbar", "Record in the toolbar turns into Stop with the time going on, and back into Record after the recording.")
def record_item(box: Box):
    sound = box.root / "quiet.wav"
    ffmpeg("-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=40", sound)
    report = click_through(box, {"item": ["open-window", "page Lectures", "record-item", "record", "wait 2500", "record-item", "wait 1500", "record-item",
                                          "stop", "wait 1500", "record-item"]}, env={"LECTERN_FILE_MIC": sound})["item"]
    passed(report)
    before, early, late, after = [s["note"].split(" | ") for s in report["steps"] if s["step"] == "record-item"]
    same(before, ["Record", "Record", "Record the class that is on", "Record"], "before")
    for now in (early, late):
        same([now[0], *now[2:]], ["Stop", "Stop and save the recording", "Stop"], "during the recording")
    expect(re.fullmatch(r"[\d:]+", early[1]) and early[1] < late[1], f"the time went from {early[1]} to {late[1]}")
    same(after, before, "after it")


@alone("model-choice", "Choosing a model on Models writes it where the pipeline reads it, and the page agrees after a restart.")
def model_choice(box: Box):
    library(box)
    passed(click_through(box, {"use": ["page Models", "dump before", "click Parakeet v2"]})["use"])
    same(load_json(box.work / "models.json")["fast"], "v2", "the draft model in models.json")
    again = click_through(box, {"again": ["page Models", "dump"]})["again"]
    said = load_json(again["folder"] / "dump.dump.json")["windows"][0]["text"]
    expect("Draft marketplace" in said and "Using the recommended pair" not in said, f"Models still says the recommended pair is in use: {said}")


@alone("reset-cancelled", "Factory reset asks first, and cancelling changes nothing.")
def reset_cancelled(box: Box):
    library(box)
    before = {n: (box.work / n).read_text() for n in box.files(box.work)}
    report = click_through(box, {"reset": ["page General", "click Reset…", "dialog reset"]})["reset"]
    passed(report)
    same({n: (box.work / n).read_text() for n in before}, before, "Lectern's own files")
    same(len(list(box.transcripts.rglob("*.json"))), len(LECTURES), "transcripts")


@alone("record-and-stop", "Record on Today makes a recording in the Inbox, and Stop saves it.")
def record_and_stop(box: Box):
    sound = tone(box.root / "tone.wav", 20)
    report = click_through(box, {"rec": ["page Today", "record", "until 5 Stop & save", "wait 1500", "mark deadline", "stop",
                                         "until 5 Automatic", "enabled Record"]},
                           env={"LECTERN_FILE_MIC": sound})["rec"]
    passed(report)
    saved = [f for f in box.files(box.inbox) if f.endswith(".m4a")]
    same(len(saved), 1, "recordings in the Inbox")
    marks = [f for f in box.files(box.inbox) if f.endswith(".marks.json")]
    same([m["label"] for m in load_json(box.inbox / marks[0])["marks"]] if marks else [], ["deadline"], "marks")


@alone("voice-isolation", "A lecture recorded with Voice Isolation on says so, opens the choice, and stops saying it once it is off.")
def voice_isolation(box: Box):
    mode = box.write("mic-mode", "voice_isolation")
    asked = mode.with_name("mic-mode.asked")

    def user():
        "Picks Standard once Control Center would be open."
        while not asked.exists():
            time.sleep(0.05)
        mode.write_text("standard")

    threading.Thread(target=user, daemon=True).start()
    report = click_through(box, {"rec": [
        "open-window", "page Today", "refute Voice Isolation is on", "record", "until 5 Voice Isolation is on", "menu",
        "audit", "click Microphone mode…", "wait 2500", "refute Voice Isolation is on", "refute Microphone mode…", "stop"]},
        env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30), "LECTERN_TEST_MIC_MODE": mode})["rec"]
    passed(report)
    expect(re.search(r"Voice Isolation is on(?! *\.)", note(report, "menu")), f"the menu does not say it: {note(report, 'menu')}")
    same(faults(next(report["folder"].glob("*.audit.json"))), {}, "layout faults")


@alone("disk-full-while-recording", "That a recording can't be written any more stays on Today and in the menu, whatever else is said meanwhile.")
def disk_full_while_recording(box: Box):
    mode, full, lost = box.write("mic-mode", "standard"), box.write("full", "No space left"), "Could not write the microphone: No space left"

    def user():
        "Turns Voice Isolation on once the other recording is in the Inbox."
        while not (box.inbox / "Talk.m4a").exists():
            time.sleep(0.05)
        time.sleep(1)
        mode.write_text("voice_isolation")

    threading.Thread(target=user, daemon=True).start()
    report = click_through(box, {"rec": [
        "open-window", "page Today", "record", f"drop Drop a recording = {tone(box.root / 'Talk.m4a', 1)}", "sees Saved Talk.m4a into the Inbox",
        f"until 15 {lost}", "wait 2500", f"sees {lost}", "refute Voice Isolation is on", "menu",
        "page Activity", "click Run now", "page Today", "wait 4000", f"sees {lost}", "stop"]},
        env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30), "LECTERN_TEST_MIC_ERROR": full, "LECTERN_TEST_MIC_MODE": mode})["rec"]
    passed(report)
    expect("Could not write recording" in note(report, "menu"), f"the menu does not say it: {note(report, 'menu')}")


@alone("disk-has-room-again", "When there is room again Today says that the recording goes on, and no longer that it can't be written.")
def disk_has_room_again(box: Box):
    full, lost = box.write("full", "No space left"), "Could not write the microphone: No space left"

    def user():
        "Makes room once the other recording is in the Inbox."
        while not (box.inbox / "Talk.m4a").exists():
            time.sleep(0.05)
        full.unlink()

    threading.Thread(target=user, daemon=True).start()
    passed(click_through(box, {"rec": [
        "open-window", "page Today", "record", f"until 15 {lost}", f"drop Drop a recording = {tone(box.root / 'Talk.m4a', 1)}",
        "until 15 Recording again", f"refute {lost}", "stop"]},
        env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30), "LECTERN_TEST_MIC_ERROR": full})["rec"])


@alone("microphone-mode", "Settings names the microphone mode and opens the choice. Another mode than Voice Isolation is no warning.")
def microphone_mode(box: Box):
    mode = box.write("mic-mode", "wide_spectrum")
    report = click_through(box, {"mode": [
        "open-window", "page Recording", "sees Wide Spectrum", "click Change…", "close",
        "page Today", "record", "until 5 Stop & save", "wait 1500", "refute Voice Isolation is on", "stop"]},
        env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30), "LECTERN_TEST_MIC_MODE": mode})["mode"]
    passed(report)
    expect(mode.with_name("mic-mode.asked").exists(), "Change… did not open the choice")


@alone("many-lectures", "With 400 lectures the list still opens and searches without a long wait, and a refresh does not read them all again.", timeout=120)
def many_lectures(box: Box):
    folder = box.transcripts / "Calculus"
    folder.mkdir()
    words = " ".join(f"word{i}" for i in range(4000))
    for n in range(400):
        stem = f"2026-{9 + n // 120:02d}-{n % 28 + 1:02d} {8 + n % 12:02d}.{n % 60:02d} Calculus – topic {n}"
        (folder / f"{stem}.json").write_text(json.dumps({
            "engine": "qwen3-asr", "class": "Calculus", "duration": 3000,
            "turns": [{"speaker": "Instructor", "start": 0, "end": 3000, "text": f"{words} needle{n}"}]}))
    report = click_through(box, {"many": ["page Today", "refresh", "page Lectures", "rows 400", "search needle399", "rows 1", "search needle12", "search "]})["many"]
    passed(report)
    untimed()
    # What the timer does every 15 s. Turning the spoken maths of every transcript into formulas again takes seconds.
    again = next(s["cpuMs"] for s in report["steps"] if s["step"] == "refresh")
    expect(again <= 200 * SLOWER, f"a refresh took {again} ms of work, though no transcript had changed")
    limit = 3000 * SLOWER   # of all cores together: the first search reads every transcript, on all of them
    slow = {s["step"]: s["cpuMs"] for s in report["steps"] if s["cpuMs"] > limit}
    same(slow, {}, f"steps that took over {limit} ms of work")

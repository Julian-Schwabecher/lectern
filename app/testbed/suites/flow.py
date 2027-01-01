"""Recording, end to end, with a sound file in place of the microphone: what was heard is what is saved."""
import contextlib
import datetime as dt
import os
import re
import signal
import subprocess
import threading
import time

from bed import Box, case, clip, expect, ffmpeg, lecture_cases, load_json, same, tone

SET = ["-reminderOn", "YES", "-reminderMinutes", "10"]


def loudness(path, step: float = 0.05) -> list[float]:
    """How loud each 50 ms of a recording is, from 0 to 1."""
    raw = subprocess.run([ffmpeg.exe, "-nostdin", "-loglevel", "error", "-i", str(path), "-ac", "1", "-ar", "8000",
                          "-f", "s16le", "-"], capture_output=True, check=True).stdout
    import array
    samples = array.array("h", raw[:len(raw) // 2 * 2])
    n = int(8000 * step)
    return [(sum(s * s for s in samples[i:i + n]) / n) ** 0.5 / 32768 for i in range(0, len(samples) - n + 1, n)]


def alike(a: list[float], b: list[float], most_shift: int = 10) -> float:
    """Best correlation of two loudness curves, allowing half a second of shift."""
    def corr(x, y):
        n = min(len(x), len(y))
        x, y = x[:n], y[:n]
        mx, my = sum(x) / n, sum(y) / n
        top = sum((p - mx) * (q - my) for p, q in zip(x, y))
        return top / max((sum((p - mx) ** 2 for p in x) * sum((q - my) ** 2 for q in y)) ** 0.5, 1e-12)
    return max(corr(a[max(0, s):], b[max(0, -s):]) for s in range(-most_shift, most_shift + 1))


def flow(box: Box, sound, *args, cls="Calculus", ok=True, **kw) -> dict:
    box.app("--uitest-flow", sound, box.out, "--class", cls, *args, *SET, ok=ok, env={"LECTERN_FILE_MIC": sound, **kw})
    return load_json(box.out / "flow.json")


def clicked(box: Box, *steps, **env) -> list[str]:
    """Click through the window of the next start. Gives the lines of the page at `dump`."""
    from suites.windows import drive, page
    dumps = drive(box, *steps, env=env)
    return page(dumps["dump"]) if dumps else []


def recorded(box: Box, spec: dict):
    """The saved recording has the clip's length and its sound, and its sidecars say what class it was."""
    sound = clip(spec["id"])
    report = flow(box, sound, "--fast", cls=spec["className"])
    same(report["problems"], [], "problems")
    saved = box.inbox / report["saved"].rsplit("/", 1)[-1]
    expect(abs(report["savedSeconds"] - report["sourceSeconds"]) < 0.5,
           f"saved {report['savedSeconds']:.2f} s of {report['sourceSeconds']:.2f} s")
    before, after = loudness(sound), loudness(saved)
    expect(alike(before, after) > 0.95, f"the saved sound is not the clip (likeness {alike(before, after):.2f})")
    level = (sum(after) / len(after)) / max(sum(before) / len(before), 1e-9)
    expect(0.7 < level < 1.4, f"the saved sound is {level:.2f} times as loud")
    stem = saved.stem
    same([f for f in box.files(box.inbox) if not f.startswith(stem)], [], "other files in the Inbox")
    expect((box.inbox / f"{stem}.ready").exists() or any(f.endswith(".ready") for f in box.files(box.inbox)),
           "no .ready marker, so the transcriber waits for the file to settle")
    same([f for f in box.files(box.work) if f.endswith((".caf", ".m4a"))], [], "unsaved audio left behind")


for spec in lecture_cases():
    case("flow", spec["id"], args=(spec,))(recorded)


@case("flow", "lid-closes")
def lid_closes(box: Box):
    "Closing the lid ends the recording, keeps what was heard, and says why."
    lid = box.write("lid", "open")
    clicked(box, "page Today", "open-window", "record", "wait 2500", f"shell echo closed > '{lid}'", "until 5 stopped because the lid was closed", "menu",
            LECTERN_FILE_MIC=tone(box.root / "tone.wav", 15), LECTERN_TEST_LID=lid)
    saved = [f for f in box.files(box.inbox) if f.endswith(".m4a")]
    same(len(saved), 1, "recordings in the Inbox")
    expect(1.5 < len(loudness(box.inbox / saved[0])) / 20 < 8, f"{len(loudness(box.inbox / saved[0])) / 20:.1f} s were saved")


@case("flow", "lid-opens-again", timeout=90)
def lid_opens(box: Box):
    "When the lid is opened again during the class, Lectern offers to record the rest under the same class. Once, and not after Not now."
    from suites.windows import drive, morning, notes, read_classes, timetable
    lid = box.write("lid", "open")
    shut, up = f"shell echo closed > '{lid}'", f"shell echo open > '{lid}'"
    start = morning()[1] - dt.timedelta(minutes=12)
    with timetable(box, f"0, {start:%H:%M}–{start + dt.timedelta(hours=1):%H:%M} · class · MATH101 lecture L1 · Calculus · Hall 1") as (env, _):
        env |= {"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 40), "LECTERN_TEST_LID": lid}
        cut = ["wait 1200", shut, "until 5 stopped because the lid was closed", "remind"]
        drive(box, *read_classes(box), "page Today", "open-window", "remind Record", *cut, up, "remind Record", *cut, up, "remind Not now", "remind", env=env)
    said = notes(box, "remind")
    asked = re.sub(r"at \d\d:\d\d", "at --:--", said[2])
    same(asked, "Record the rest of Calculus? | Stopped at --:-- because the lid was closed | Not now | Record", "the offer")
    same([bool(s) for s in said], [True, False, True, False, True, False], "when it asks")
    saved = [f for f in box.files(box.inbox) if f.endswith(".m4a")]
    same([f[17:].split(" (")[0].removesuffix(".m4a") for f in saved], ["Calculus"] * 2, "recordings")
    slots = [load_json(p) for p in box.inbox.glob("*.slot.json")]
    same([s["course"] for s in slots] + [len({s["scheduled_start"] for s in slots})], ["MATH101", "MATH101", 1], "both belong to the same class")


@case("flow", "rest-is-offered-beside-another-class", timeout=60)
def rest_and_another(box: Box):
    "The reminder of another class that was already on does not take the place of the offer to record the rest."
    from suites.windows import drive, morning, notes, read_classes, timetable
    lid = box.write("lid", "open")
    start = morning()[1] - dt.timedelta(minutes=12)
    on = f"0, {start:%H:%M}–{start + dt.timedelta(hours=1):%H:%M} · class ·"
    with timetable(box, f"{on} MATH101 lecture L1 · Calculus · Hall 1", f"{on} PHYS110 lecture L1 · Physics · Lab 2") as (env, _):
        env |= {"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 40), "LECTERN_TEST_LID": lid}
        drive(box, *read_classes(box), "page Today", "open-window", "remind Record", "wait 1200", f"shell echo closed > '{lid}'",
              "until 5 stopped because the lid was closed", f"shell echo open > '{lid}'", "remind", "remind Not now", "remind", env=env)
    same([s.split("?")[0] for s in notes(box, "remind")],
         ["Record the MATH101 lecture", "Record the rest of Calculus", "Record the rest of Calculus", "Record the PHYS110 lecture"], "what it asks")


@case("flow", "lid-and-another-microphone")
def lid_usb(box: Box):
    "With the lid closed a USB microphone starts and goes on; the one in the Mac is refused, with the reason."
    lid = box.write("lid", "open")
    sound = tone(box.root / "tone.wav", 30)
    clicked(box, "page Today", "open-window", "record", "wait 1200", f"shell echo closed > '{lid}'", "wait 2500", "stop", "until 10 transcribing in the background",
            "refute the lid was closed", "wait 1100", "record", "wait 1500", "stop", "until 10 transcribing in the background",
            LECTERN_FILE_MIC=sound, LECTERN_TEST_LID=lid, LECTERN_TEST_INPUT="usb")
    saved = [f for f in box.files(box.inbox) if f.endswith(".m4a")]
    same(len(saved), 2, "recordings in the Inbox")
    expect(max(len(loudness(box.inbox / f)) for f in saved) / 20 > 3, "the recording ended with the lid")
    clicked(box, "page Today", "open-window", "click Record", "until 5 The lid is closed, and that switches off this Mac's own microphone", "refute Stop & save",
            "menu Lid closed: no microphone", LECTERN_FILE_MIC=sound, LECTERN_TEST_LID=lid)
    same(len([f for f in box.files(box.inbox) if f.endswith((".m4a", ".caf"))]), 2, "recordings after the refusal")
    same([f for f in box.files(box.work) if f.startswith("meeting-")], [], "what is left in the work folder")


@case("flow", "crash-keeps-audio")
def crash(box: Box):
    "If the app dies while recording, the audio and the marks up to then are on disk, and the next start says so."
    sound = tone(box.root / "tone.wav", 30)
    app = box.start([box.binary, "--uitest-flow", sound, box.out, "--class", "Calculus", *SET], env={"LECTERN_FILE_MIC": sound})
    part = box.until("no recording was started", lambda: next(iter(box.work.glob("meeting-*.caf")), None))
    box.until("the recording did not grow", lambda: part.stat().st_size > 300_000)
    box.stop(app)
    heard = loudness(part)
    expect(len(heard) >= 40 and min(heard[5:35]) > 0.01, f"{len(heard) / 20:.1f} s can be read back")
    marks = part.with_suffix(".marks.json")
    same([m["label"] for m in load_json(marks)["marks"]] if marks.exists() else [], ["this matters"], "marks beside the audio")
    ticket = load_json(part.with_suffix(".ticket.json"))
    same((ticket["name"], ticket["slot"]["course"], ticket["stopped"]), ("Calculus", "MATH101", False), "what is written down about the recording")
    named = f"{dt.datetime.fromtimestamp(ticket['startedAt'] + 978_307_200):%Y-%m-%d %H.%M} Calculus"
    part.with_name(part.stem + ".slides").mkdir()
    box.write(f"work/{part.stem}.slides/Lecture 9.pdf", "%PDF-1.4 the slides")
    box.json(f"work/{part.stem}.slides.json", {"decks": [{"file": "Lecture 9.pdf"}]})
    said = clicked(box, "page Today", "open-window", "sees Lectern was cut off while it recorded", "dump", "menu Unsaved recordings…", "click Save", "until 20 transcribing in the background",
                   "refute Not saved yet")
    expect(any(line.startswith("Calculus, ") for line in said), f"the recording is not on Today by its class: {said}")
    same(sorted(f for f in box.files(box.inbox) if not f.endswith(".ready")),
         sorted([f"{named}.m4a", f"{named}.capture.json", f"{named}.marks.json", f"{named}.slot.json", f"{named}.slides.json", f"{named}.slides/Lecture 9.pdf"]),
         "the Inbox")
    expect((box.inbox / f"{named}.m4a.ready").exists(), "no .ready marker")
    same([m["label"] for m in load_json(box.inbox / f"{named}.marks.json")["marks"]], ["this matters"], "marks beside the saved recording")
    same(load_json(box.inbox / f"{named}.slot.json")["course"], "MATH101", "class beside the saved recording")
    expect(abs(len(loudness(box.inbox / f"{named}.m4a")) - len(heard)) <= 4, "the saved recording is shorter than what was there")
    same([f for f in box.files(box.work) if f.startswith("meeting-")], [], "what is left in the work folder")


@case("flow", "failed-save-is-tried-again")
def failed_save(box: Box):
    "A recording that cannot be saved stays on Today with its marks and class until a later try works, also after a restart."
    sound = tone(box.root / "tone.wav", 30)
    away = box.root / "unplugged"
    # A file where the Inbox was, then a folder nothing can be written in, then the Inbox again. The second try fails for a
    # reason of its own, so the wait for it does not end on what the first one left on the page.
    gone = f"shell mv '{box.inbox}' '{away}' && touch '{box.inbox}'"
    locked = f"shell rm '{box.inbox}' && mkdir -m 555 '{box.inbox}'"
    back = f"shell rmdir '{box.inbox}' && mv '{away}' '{box.inbox}'"
    steps = ["page Today", "open-window", "record", "mark deadline", "wait 1500", gone, "stop", "until 20 Could not save", "sees Try again", locked, "click Try again",
             "until 20 permission", "sees Could not save", "sees Try again", back, "click Try again", "until 20 transcribing in the background", "refute Try again"]
    clicked(box, *steps, LECTERN_FILE_MIC=sound)
    saved = [f for f in box.files(box.inbox) if f.endswith((".caf", ".m4a"))]
    expect(len(saved) == 1 and len(loudness(box.inbox / saved[0])) >= 20, f"in the Inbox: {saved}")
    same([m["label"] for m in load_json(next(box.inbox.glob("*.marks.json")))["marks"]], ["deadline"], "its marks")
    same([f for f in box.files(box.work) if f.startswith("meeting-")], [], "what is left in the work folder")
    # The same, and Lectern is quit in between: the next start saves it without being asked.
    clicked(box, *steps[:8], LECTERN_FILE_MIC=sound)
    expect([f for f in box.files(box.work) if f.endswith(".caf")], "the recording is not kept")
    box.inbox.unlink()
    away.rename(box.inbox)
    clicked(box, "page Today", "open-window", "until 20 transcribing in the background")
    same(len([f for f in box.files(box.inbox) if f.endswith((".caf", ".m4a"))]), 2, "recordings in the Inbox")
    same([f for f in box.files(box.work) if f.startswith("meeting-")], [], "what is left in the work folder")


def quits(box: Box, how: str) -> list[str]:
    """Record, mark, and end Lectern in some way. Gives what is in the Inbox after it."""
    before = set(box.files(box.inbox))
    sound = tone(box.root / "tone.wav", 30)
    end = [] if how == "SIGTERM" else [how]
    script = box.write("script.txt", "\n".join(["case go", "page Today", "record", "mark deadline", "wait 2500", *end, "wait 20000"]) + "\n")
    app = box.start([box.binary, "--uitest-ui", box.out / "quit", "--script", script, *SET], env={"LECTERN_FILE_MIC": sound})
    if how == "SIGTERM":
        part = box.until("no recording was started", lambda: next(iter(box.work.glob("meeting-*.caf")), None))
        box.until("the recording did not grow", lambda: part.stat().st_size > 200_000 and part.with_suffix(".marks.json").exists())
        os.kill(app.pid, signal.SIGTERM)
    try:
        app.wait(25)
    except subprocess.TimeoutExpired:
        raise AssertionError("Lectern did not quit")
    finally:
        box.stop(app)
    return [f for f in box.files(box.inbox) if f not in before]


@case("flow", "quit-saves", timeout=90)
def quit_saves(box: Box):
    "Quit in the Dock, logout, restart, shutdown and kill save the recording that is running, with its marks. The end of a session does not wait for ffmpeg."
    for how, end in (("quit-event", "m4a"), ("quit-event rsdn", "caf"), ("quit-event rrst", "caf"), ("quit-event rlgo", "caf"), ("SIGTERM", "caf")):
        if end == "caf":
            box.write("work/runtime/bin/ffmpeg", "#!/bin/sh\nsleep 60\n").chmod(0o755)
        new = quits(box, how)
        sound = [f for f in new if f.endswith((".m4a", ".caf"))]
        same([f.rsplit(".", 1)[1] for f in sound], [end], f"{how}: recordings in the Inbox")
        expect(len(heard := loudness(box.inbox / sound[0])) > 30 and min(heard[5:25]) > 0.01, f"{how}: {len(heard) / 20:.1f} s can be heard")
        stem = sound[0].rsplit(".", 1)[0]
        same(sorted(f.removeprefix(stem) for f in new), sorted([f".{end}", f".{end}.ready", ".capture.json", ".marks.json"]), f"{how}: files in the Inbox")
        same([m["label"] for m in load_json(box.inbox / f"{stem}.marks.json")["marks"]], ["deadline"], f"{how}: marks")
        same([f for f in box.files(box.work) if f.startswith("meeting-")], [], f"{how}: what is left in the work folder")


@case("flow", "crash-is-not-tidied-away")
def crashed_before(box: Box):
    "Saving a recording leaves alone what a crash left of another one, and Today goes on saying that it is there."
    left = {f"meeting-{n}.live.caf": tone(box.work / f"meeting-{n}.live.caf", 2).read_bytes() for n in ("CRASHED", "SAVED")}
    box.write("work/meeting-CRASHED.m4a", "x" * 5000)   # the same recording, cut off before its index was written
    box.write("work/meeting-SAVED.live.saved", "")      # Lectern was quit after this one was in the Inbox
    flow(box, tone(box.root / "tone.wav", 2), "--fast")
    same({f: (box.work / f).read_bytes() for f in box.files(box.work) if f.endswith((".caf", ".m4a"))},
         {"meeting-CRASHED.live.caf": left["meeting-CRASHED.live.caf"], "meeting-CRASHED.m4a": b"x" * 5000}, "unsaved recordings")
    said = clicked(box, "page Today", "open-window", "dump", "click Save", "until 20 Saved up to the moment it was cut off",
                   "enabled Move to Trash", "refute macOS cannot open the file")
    same(sum("Not saved yet" in line for line in said), 1, "how often Today says it")
    same([f[17:] for f in box.files(box.inbox) if f.endswith((".caf", ".m4a"))].count("Meeting.m4a"), 1, "the copy that can be read, in the Inbox")
    same((box.work / "meeting-CRASHED.m4a").read_bytes(), b"x" * 5000, "the file that cannot be read")


@case("flow", "system-audio-is-saved-once")
def system_audio_left(box: Box):
    "A system-audio recording and its live copy, which a failed save left, go to the Inbox as one recording, with its marks and into the folder of its event."
    sound = tone(box.work / "meeting-ONE.m4a", 3)
    subprocess.run([ffmpeg.exe, "-loglevel", "error", "-i", str(sound), str(box.work / "meeting-ONE.live.caf")], check=True)
    began = dt.datetime(2026, 11, 4, 14, 10)
    box.json("work/meeting-ONE.ticket.json", {"name": "Career fair", "event": "Career fair", "startedAt": began.timestamp() - 978_307_200,
                                              "notThisClass": False, "pid": 1, "stopped": True, "saved": False})
    box.json("work/meeting-ONE.marks.json", {"marks": [{"t": 1.0, "label": "deadline"}]})
    clicked(box, "page Today", "open-window", "until 20 transcribing in the background", "refute Not saved yet", "refute cannot open")
    name = f"Career fair/{began:%Y-%m-%d %H.%M} Career fair"
    same(sorted(box.files(box.inbox)), sorted([f"{name}.m4a", f"{name}.m4a.ready", f"{name}.marks.json"]), "the Inbox")
    same([f for f in box.files(box.work) if f.startswith("meeting-")], [], "what is left in the work folder")


@case("flow", "ended-while-it-saves", timeout=90)
def ended_while_saving(box: Box):
    "When Lectern is ended while it converts a recording that was stopped, the next start saves it without being asked."
    box.write("work/runtime/bin/ffmpeg", "#!/bin/sh\nsleep 60\n").chmod(0o755)
    script = box.write("script.txt", "\n".join(["case go", "page Today", "record", "mark deadline", "wait 2000", "stop", "wait 20000"]) + "\n")
    app = box.start([box.binary, "--uitest-ui", box.out / "quit", "--script", script, *SET], env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30)})
    ticket = box.until("no recording was started", lambda: next(iter(box.work.glob("meeting-*.ticket.json")), None))
    box.until("the recording was not stopped", lambda: load_json(ticket)["stopped"])
    os.kill(app.pid, signal.SIGTERM)
    try:
        app.wait(10)
    except subprocess.TimeoutExpired:
        raise AssertionError("Lectern waits for the conversion")
    finally:
        box.stop(app)
    same([f for f in box.files(box.inbox) if f.endswith((".m4a", ".caf"))], [], "the Inbox before the next start")
    (box.work / "runtime/bin/ffmpeg").unlink()
    clicked(box, "page Today", "open-window", "until 20 transcribing in the background")
    saved = [f for f in box.files(box.inbox) if f.endswith(".m4a")]
    expect(len(saved) == 1 and len(loudness(box.inbox / saved[0])) > 20, f"in the Inbox: {saved}")
    same([m["label"] for m in load_json(next(box.inbox.glob("*.marks.json")))["marks"]], ["deadline"], "marks")
    same([f for f in box.files(box.work) if f.startswith("meeting-")], [], "what is left in the work folder")


@case("flow", "quit-while-it-saves", timeout=60)
def quit_while_saving(box: Box):
    "Quit while a stopped recording is still being converted waits for that, then quits."
    box.write("work/runtime/bin/ffmpeg", f"#!/bin/sh\nsleep 3\nexec '{ffmpeg.exe}' \"$@\"\n").chmod(0o755)
    script = box.write("script.txt", "\n".join(["case go", "page Today", "record", "wait 2000", "quit-soon 800", "stop", "wait 20000"]) + "\n")
    app = box.start([box.binary, "--uitest-ui", box.out / "quit", "--script", script, *SET], env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30)})
    try:
        app.wait(20)
    except subprocess.TimeoutExpired:
        raise AssertionError("Lectern did not quit")
    finally:
        box.stop(app)
    saved = [f for f in box.files(box.inbox) if f.endswith((".m4a", ".caf"))]
    expect(len(saved) == 1 and saved[0].endswith(".m4a") and len(loudness(box.inbox / saved[0])) > 20, f"in the Inbox: {saved}")
    same([f for f in box.files(box.work) if f.startswith("meeting-")], [], "what is left in the work folder")


@case("flow", "thai-calendar")
def thai_calendar(box: Box):
    "On a Mac with the Buddhist or the Japanese calendar the recording is still named with the Gregorian date: the pipeline sorts by it."
    sound = tone(box.root / "tone.wav", 2)
    for locale, calendar in (("th_TH@calendar=buddhist", "buddhist"), ("ja_JP@calendar=japanese", "japanese")):
        before = set(box.files(box.inbox))
        started = dt.datetime.now()
        flow(box, sound, "--fast", "-AppleLocale", locale, "-AppleCalendar", calendar, ok=None)
        new = sorted(f for f in box.files(box.inbox) if f not in before and f.endswith(".m4a"))
        expect(len(new) == 1, f"{calendar}: {new} in the Inbox")
        named = dt.datetime.strptime(new[0][:16], "%Y-%m-%d %H.%M")
        expect(abs((named - started).total_seconds()) < 120, f"{calendar}: recorded at {started:%Y-%m-%d %H.%M}, called {new[0]}")


@case("flow", "same-minute")
def same_minute(box: Box):
    "A second recording of a class in the same minute gets a name of its own, and leaves the first one as it was."
    now = dt.datetime.now()
    first = {f"{now + dt.timedelta(minutes=m):%Y-%m-%d %H.%M} Calculus.{end}": f"the first {end}"
             for m in range(3) for end in ("m4a", "marks.json", "slot.json")}
    for name, text in first.items():
        box.write(f"meetings/Inbox/{name}", text)
    flow(box, tone(box.root / "tone.wav", 2), "--fast", ok=None)
    same({n: (box.inbox / n).read_text() for n in first}, first, "the first recording and its sidecars")
    new = [f for f in box.files(box.inbox) if f not in first]
    expect(new, "the second recording was not saved")
    stem = ".".join(new[0].split(".")[:2])
    expect(stem.endswith(" Calculus (2)"), f"the second recording is called {stem}")
    same([f for f in new if not f.startswith(stem)], [], "files that belong to neither")
    expect(len(loudness(box.inbox / f"{stem}.m4a")) > 30, "the second recording is empty")


@case("flow", "no-conversion")
def no_conversion(box: Box):
    "When the recording cannot be turned into an m4a, the lecture is still saved, as it was recorded."
    box.write("work/runtime/bin/ffmpeg", "#!/bin/sh\nexit 1\n").chmod(0o755)
    flow(box, tone(box.root / "tone.wav", 3), "--fast", ok=None)
    saved = [f for f in box.files(box.inbox) if f.endswith((".caf", ".m4a"))]
    same([f[17:] for f in saved], ["Calculus.caf"], "recordings in the Inbox")
    expect(len(heard := loudness(box.inbox / saved[0])) > 50 and min(heard[5:45]) > 0.01, f"{len(heard) / 20:.1f} s can be heard")
    same([f for f in box.files(box.work) if f.endswith((".caf", ".m4a"))], [], "unsaved audio left behind")


@case("flow", "silence-is-noted", timeout=60)
def silence(box: Box):
    "Silence is written down as such, so a dead microphone can be told from a quiet lecture."
    sound = box.root / "quiet.wav"
    ffmpeg("-f", "lavfi", "-i", "sine=frequency=440:duration=3:sample_rate=16000", "-af", "volume=2,apad=pad_dur=11", "-ac", "1", sound)
    flow(box, sound, ok=None)
    capture = load_json(next(box.inbox.glob("*.capture.json")))
    spans = capture["silent_spans"]
    expect(len(spans) == 1 and 2 <= spans[0]["start"] <= 5 and spans[0]["end"] >= 12, f"silent spans: {spans}")


@case("flow", "microphone-goes-quiet", timeout=90)
def mic_stalls(box: Box):
    "A microphone that stops delivering sound is noticed like silence, and the warning goes when the sound is back."
    gone = box.root / "gone"
    clicked(box, "page Today", "open-window", "record", "wait 2500", "refute No audio", f"shell echo stalled > '{gone}'", "until 20 No audio is coming from File: tone.wav",
            "menu No audio reaching the mic", f"shell rm '{gone}'", "wait 2500", "refute No audio", "stop", "until 10 transcribing in the background",
            LECTERN_FILE_MIC=tone(box.root / "tone.wav", 40), LECTERN_TEST_MIC_GONE=gone)
    same(len([f for f in box.files(box.inbox) if f.endswith(".m4a")]), 1, "recordings in the Inbox")


@case("flow", "microphone-unplugged")
def mic_unplugged(box: Box):
    "Unplugging the microphone ends the recording at once, saves what was heard, and says so."
    gone = box.root / "gone"
    clicked(box, "page Today", "open-window", "record", "wait 2500", f"shell echo unplugged > '{gone}'", "until 5 Microphone stopped: The USB microphone was disconnected",
            "menu Microphone stopped", LECTERN_FILE_MIC=tone(box.root / "tone.wav", 30), LECTERN_TEST_MIC_GONE=gone)
    saved = [f for f in box.files(box.inbox) if f.endswith(".m4a")]
    expect(len(saved) == 1 and len(heard := loudness(box.inbox / saved[0])) > 30 and min(heard[5:25]) > 0.01, f"saved: {saved}")


@case("flow", "little-room-on-the-disk", timeout=90)
def little_room(box: Box):
    "Before Record and while it records, Lectern says how much sound still fits on the disk, when that is less than a lecture."
    def room(minutes: float) -> str:
        return str(int(200_000_000 + minutes * 60 * 112_000 + 500_000))
    free = box.write("free", room(600))
    sound = tone(box.root / "tone.wav", 60)
    clicked(box, "page Today", "open-window", "refute of sound", "record", "wait 1500", "refute of sound", "menu",
            f"shell echo {room(12)} > '{free}'", "until 15 This disk is almost full: 12 min of sound still fit", "menu Room for 12 min of sound",
            f"shell echo 1000 > '{free}'", "until 15 This disk is full", "menu Disk full",
            f"shell echo {room(600)} > '{free}'", "wait 11000", "refute disk", "stop", "until 10 transcribing in the background",
            LECTERN_FILE_MIC=sound, LECTERN_TEST_FREE=free)
    clicked(box, "page Today", "sees Only 1 h 30 min of sound fit on this disk", "record", "until 3 Only 1 h 30 min of sound fit on this disk", "wait 1200", "stop",
            LECTERN_FILE_MIC=sound, LECTERN_TEST_FREE=room(90))
    same(len([f for f in box.files(box.inbox) if f.endswith(".m4a")]), 2, "recordings in the Inbox")


@case("flow", "not-audio")
def not_audio(box: Box):
    "A source that cannot be read is an error the user sees, not an empty recording."
    sound = box.write("notes.wav", "this is not audio")
    report = flow(box, sound, "--fast", ok=None)
    same(report["ok"], False, "the flow report")
    same([f for f in box.files(box.inbox) if f.endswith(".m4a")], [], "recordings saved")


def typed(box: Box) -> tuple:
    "A quiet tone with a loud click every half second, and a list of when macOS would have reported the keys."
    import array, math, random, wave
    rng, rate = random.Random(3), 48000
    samples = [600 * math.sin(2 * math.pi * 200 * i / rate) + rng.uniform(-60, 60) for i in range(8 * rate)]
    at = [1 + n / 2 for n in range(12)]
    for t in at:
        for i in range(720):
            samples[int(t * rate) + i] += rng.uniform(-24000, 24000) * math.exp(-i / 180)
    sound = box.root / "typing.wav"
    with wave.open(str(sound), "wb") as w:
        w.setparams((1, 2, rate, 0, "NONE", ""))
        w.writeframes(array.array("h", [int(s) for s in samples]).tobytes())
    return sound, at, box.write("keys.txt", "\n".join(str(t + rng.uniform(0.005, 0.06)) for t in at))


@case("flow", "typing-is-softened")
def softened(box: Box):
    "With Soften my typing on, a second copy has the clicks turned down. The recording keeps them, and no key time is saved."
    sound, at, keys = typed(box)
    report = flow(box, sound, "--fast", "-softenTyping", "YES", LECTERN_TEST_KEYS=str(keys))
    saved = box.inbox / report["saved"].rsplit("/", 1)[-1]
    capture = load_json(saved.with_suffix(".capture.json"))
    same(sorted(capture), ["bitrate", "input", "mode", "silent_spans", "softened", "volume"], "what the capture file says")
    same(box.files(box.work / "Softened"), [capture["softened"] + ".m4a"], "files of the softened copy")
    before, after = loudness(saved), loudness(box.work / "Softened" / (capture["softened"] + ".m4a"))
    expect(abs(len(before) - len(after)) <= 1, f"the copy is {len(after) / 20} s long, the recording {len(before) / 20} s")
    usual = sorted(before)[len(before) // 2]
    for t in at:
        i = round(t * 20)
        expect(max(before[i - 1:i + 2]) > usual * 1.5, f"the recording lost its click at {t} s")
        above = [max(levels[i - 1:i + 2]) / usual - 1 for levels in (before, after)]
        expect(above[1] < above[0] * 0.35, f"the click at {t} s went from {above[0]:.2f} to only {above[1]:.2f} above the rest")
    same([f for f in box.files(box.inbox) if f.endswith((".m4a", ".caf"))], [saved.name], "recordings in the Inbox")


@case("flow", "typing-is-left-alone")
def not_softened(box: Box):
    "Without the setting there is no second copy, and nothing says when keys were pressed."
    sound, _, keys = typed(box)
    flow(box, sound, "--fast", LECTERN_TEST_KEYS=str(keys))
    expect(not (box.work / "Softened").exists(), "a softened copy was made")
    expect("softened" not in load_json(next(box.inbox.glob("*.capture.json"))), "the capture file names a copy")


# A recording is saved while the next one can already run.

def held_ffmpeg(box: Box, held: int = 99):
    """ffmpeg that waits for the file `go` the first `held` times, and keeps a copy of each recording it is given."""
    go = box.root / "go"
    box.write("work/runtime/bin/ffmpeg", f"""#!/bin/sh
case "$*" in *aac*) ;; *) exec '{ffmpeg.exe}' "$@" ;; esac   # the live draft asks for other things
n=1; until mkdir '{box.root}'/given-$n 2>/dev/null; do n=$((n + 1)); done
cp -c "$4" '{box.root}'/given-$n/sound.caf
echo "$*" > '{box.root}'/given-$n/asked
if [ $n -le {held} ]; then while [ ! -e '{go}' ]; do sleep 0.1; done; fi
exec '{ffmpeg.exe}' "$@"
""").chmod(0o755)
    return go


def samples(path) -> bytes:
    return subprocess.run([ffmpeg.exe, "-nostdin", "-loglevel", "error", "-i", str(path), "-f", "s16le", "-"], capture_output=True, check=True).stdout


def same_sound(box: Box, saved, caf):
    """The saved file has the samples that the conversion has always given for this recording."""
    want = box.root / "want.m4a"
    ffmpeg("-i", caf, "-ac", "1", "-ar", "48000", "-c:a", "aac", "-b:a", "96k", want)
    got = samples(saved)
    expect(len(got) > 96_000 and got == samples(want), f"{saved.name} does not have the samples of its recording")


def sounds(box: Box) -> list:
    """The recordings in the Inbox, in the order they were saved."""
    return sorted((box.inbox / f for f in box.files(box.inbox) if f.endswith((".m4a", ".caf")) and not f.rsplit("/", 1)[-1].startswith("._")), key=lambda p: p.stat().st_birthtime)   # exFAT keeps attributes in ._ files


def labels(saved) -> list[str]:
    file = saved.with_suffix(".marks.json")
    return [m["label"] for m in load_json(file)["marks"]] if file.exists() else []


def work_left(box: Box) -> list[str]:
    return [f for f in box.files(box.work) if f.startswith("meeting-")]


@case("flow", "record-while-it-saves", timeout=90)
def record_while_saving(box: Box):
    "After Stop & Save the next recording starts at once from the window, the menu and the shortcut, and each keeps its own name, marks, class and sound."
    from suites.windows import drive, page, read_classes, timetable
    go = held_ffmpeg(box)
    with timetable(box, "0, 08:30–10:30 · class · MATH101 lecture L1 · Calculus · Hall 1") as (env, _):
        dumps = drive(box, *read_classes(box), "page Today", "open-window", "click Record", "until 3 Stop & save", "mark deadline", "wait 1600", "click Stop & save",
                      "sees Saving · 2 s", "menu Saving “Calculus”…", "enabled Record", "refute Could not", "refute Not saved", "dump saving", "wait 600",
                      "choose What to record = New recording", "click Record", "until 1 Stop & save", "mark this matters", "wait 2600", "sees Saving · 2 s", "dump both",
                      "hotkey", "until 1 Saving · 3 s", "menu Saving 2 recordings…", "menu ●  Record", "until 1 Stop & save", "mark didn't follow", "wait 3600", "sees Saving · 3 s",
                      f"shell touch '{go}'", "gone 20 Saving", "sees Stop & save", "refute Saved “", "hotkey", "until 20 transcribing in the background", "refute Saving",
                      env={**env, "LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30)})
    expect("Stop & save" not in page(dumps["saving"]), f"Today while it saves: {page(dumps['saving'])}")
    saved = sounds(box)
    same([re.sub(r" \(\d\)$", "", f.stem[17:]) + f.suffix for f in saved], ["Calculus.m4a", "Meeting.m4a", "Calculus.m4a"], "names")
    same([labels(f) for f in saved], [["deadline"], ["this matters"], ["didn't follow"]], "marks")
    same([load_json(f.with_suffix(".slot.json")).get("course") for f in saved], ["MATH101", None, "MATH101"], "classes")
    for n, f in enumerate(saved, 1):
        same_sound(box, f, box.root / f"given-{n}/sound.caf")
        expect((f.parent / (f.name + ".ready")).exists(), f"{f.name} has no .ready marker")
    same(work_left(box), [], "what is left in the work folder")


@case("flow", "three-stops-in-a-row", timeout=90)
def three_stops(box: Box):
    "Recordings that were stopped while another one was being saved are saved one after the other, in that order."
    go = held_ffmpeg(box)
    steps = []
    for n, (begin, mark) in enumerate((("click Record", "deadline"), ("menu ●  Record", "this matters"), ("hotkey", "didn't follow")), 1):
        steps += ["wait 600", begin, "until 1 Stop & save", f"mark {mark}", f"wait {1100 + 300 * n}", "click Stop & save"]
    clicked(box, "page Today", "open-window", *steps, "menu Saving 3 recordings…", f"shell ls '{box.root}' > '{box.root}/begun'", f"shell touch '{go}'",
            "gone 20 Saving", "sees transcribing in the background", LECTERN_FILE_MIC=tone(box.root / "tone.wav", 30))
    same([l for l in (box.root / "begun").read_text().split() if l.startswith("given-")], ["given-1"], "conversions that had begun while the first one ran")
    saved = sounds(box)
    same([labels(f) for f in saved], [["deadline"], ["this matters"], ["didn't follow"]], "marks")
    numbers = [(f.name[:16], int((re.search(r"\((\d+)\)$", f.stem) or [0, 1])[1])) for f in saved]
    same(numbers, sorted(numbers), "the minutes and numbers in the names")
    for n, f in enumerate(saved, 1):
        same_sound(box, f, box.root / f"given-{n}/sound.caf")
    same(work_left(box), [], "what is left in the work folder")


@case("flow", "quit-then-record-while-it-saves", timeout=60)
def quit_then_record(box: Box):
    "Quit while a recording is being saved says that it waits. Record after it takes the quit back, and nothing of either recording is lost."
    go = held_ffmpeg(box, 1)
    clicked(box, "page Today", "open-window", "record", "wait 1500", "stop", "quit-soon 1", "until 2 then Lectern quits", "menu ●  Record", "until 1 Stop & save",
            "refute then Lectern quits", f"shell touch '{go}'", "gone 20 Saving", "wait 800", "sees Stop & save", "click Stop & save", "until 20 transcribing in the background",
            LECTERN_FILE_MIC=tone(box.root / "tone.wav", 30))
    same(len(sounds(box)), 2, "recordings in the Inbox")
    same(work_left(box), [], "what is left in the work folder")


def quits_during_the_next(box: Box, how: str, end: str):
    "Lectern that ends while it records and still saves the one before: the running one is saved then, the other one at the next start."
    held_ffmpeg(box, 1)
    script = box.write("script.txt", "\n".join(["case go", "page Today", "record", "mark deadline", "wait 1800", "stop", "wait 600", "hotkey", "mark this matters", "wait 2500", how, "wait 20000"]) + "\n")
    app = box.start([box.binary, "--uitest-ui", box.out / "quit", "--script", script, *SET], env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30)})
    try:
        app.wait(25)
    except subprocess.TimeoutExpired:
        raise AssertionError("Lectern did not quit")
    finally:
        box.stop(app)
    same([(f.suffix, labels(f)) for f in sounds(box)], [(end, ["this matters"])], "the Inbox after it quit")
    same(len([f for f in work_left(box) if f.endswith(".caf")]), 1, "recordings that wait for the next start")
    clicked(box, "page Today", "open-window", "until 20 transcribing in the background", "refute Not saved yet")
    same(sorted(labels(f) for f in sounds(box)), [["deadline"], ["this matters"]], "marks after the next start")
    first = next(f for f in sounds(box) if labels(f) == ["deadline"])
    same_sound(box, first, box.root / "given-1/sound.caf")
    same(work_left(box), [], "what is left in the work folder")


for how, event, end in (("quits", "quit-event", ".m4a"), ("logs-out", "quit-event rlgo", ".caf"), ("shuts-down", "quit-event rsdn", ".caf")):
    case("flow", f"{how}-during-the-next-recording", args=(event, end), timeout=90)(quits_during_the_next)


def crashes_while_saving(box: Box, step: str):
    "Lectern that is gone in the middle of a save: the next start ends it. The recording is in the Inbox once, whole, with its marks and class."
    go = held_ffmpeg(box, 1)
    given = box.root / "given-1/sound.caf"
    env = {"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30), **({} if step == "converting" else {"LECTERN_TEST_CRASH_AT": step})}
    script = box.write("script.txt", "\n".join(["case go", "page Today", "choose What to record = One-off recording", "click Record", "mark deadline", "wait 2000", "stop", "wait 20000"]) + "\n")
    if step == "waiting":   # it is gone before ffmpeg is asked for anything
        box.write("work/runtime/bin/ffmpeg", f"#!/bin/sh\nexec '{ffmpeg.exe}' \"$@\"\n").chmod(0o755)
    elif step != "converting":
        go.touch()
    app = box.start([box.binary, "--uitest-ui", box.out / "crash", "--script", script, *SET], env=env)
    if step == "converting":
        box.until("nothing was converted", given.exists)
        box.stop(app)
    else:
        try:
            app.wait(20)
        except subprocess.TimeoutExpired:
            raise AssertionError(f"Lectern did not get to: {step}")
        finally:
            box.stop(app)
    same(app.returncode, -signal.SIGKILL, "how it ended")
    same([f.suffix for f in sounds(box)], [".m4a"] if step in ("placed", "beside", "let go") else [], "the Inbox after the crash")
    caf = [f for f in work_left(box) if f.endswith(".caf")]
    same(len(caf), 0 if step == "let go" else 1, "recordings in the work folder after the crash")
    if caf and not given.exists():
        given.parent.mkdir()
        given.write_bytes((box.work / caf[0]).read_bytes())
    go.touch()
    clicked(box, "page Today", "open-window", "gone 20 Saving", "refute Not saved yet", "refute Could not")
    saved = sounds(box)
    same([f.name[17:] for f in saved], ["One-off.m4a"], "recordings in the Inbox")
    same(saved[0].parent.name, "One-off", "its folder")
    same(labels(saved[0]), ["deadline"], "marks")
    expect(saved[0].with_suffix(".capture.json").exists() and (saved[0].parent / (saved[0].name + ".ready")).exists(), f"beside it: {box.files(box.inbox)}")
    same_sound(box, saved[0], given)
    same(work_left(box), [], "what is left in the work folder")


for step in ("waiting", "converting", "converted", "placed", "beside", "let go"):
    case("flow", f"crash-while-it-saves-{step.replace(' ', '-')}", args=(step,), timeout=90)(crashes_while_saving)


@case("flow", "system-audio-crash-while-it-saves", timeout=60)
def system_audio_crash(box: Box):
    "A system-audio recording that was in the Inbox when Lectern ended is not saved a second time from its live copy."
    sound = tone(box.work / "meeting-ONE.m4a", 3)
    subprocess.run([ffmpeg.exe, "-loglevel", "error", "-i", str(sound), str(box.work / "meeting-ONE.live.caf")], check=True)
    box.json("work/meeting-ONE.ticket.json", {"name": "Calculus", "startedAt": 820_000_000, "notThisClass": False, "pid": 1, "stopped": True, "saved": False})
    box.json("work/meeting-ONE.marks.json", {"marks": [{"t": 1.0, "label": "deadline"}]})
    box.app("--uitest-ui", box.out / "crash", "--script", box.write("script.txt", "case go\npage Today\nwait 9000\n"), ok=None, env={"LECTERN_TEST_CRASH_AT": "placed"})
    same([f.suffix for f in sounds(box)], [".m4a"], "the Inbox after the crash")
    clicked(box, "page Today", "open-window", "gone 20 Saving", "refute Not saved yet", "refute cannot open")
    same([labels(f) for f in sounds(box)], [["deadline"]], "the marks of every recording in the Inbox")
    same(work_left(box), [], "what is left in the work folder")


@case("flow", "another-lectern-saves-it", timeout=60)
def another_lectern(box: Box):
    "A second Lectern leaves a recording alone that the first one is still saving."
    go = held_ffmpeg(box)
    script = box.write("first.txt", "\n".join(["case go", "page Today", "record", "mark deadline", "wait 1800", "stop", "wait 300"]) + "\n")
    first = box.start([box.binary, "--uitest-ui", box.out / "first", "--script", script, *SET], env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30)})
    box.until("nothing was converted", lambda: (box.root / "given-1/asked").exists())
    clicked(box, "page Today", "open-window", "wait 1500", "refute Saving", "refute Not saved yet")
    same([p.name for p in box.root.glob("given-*")], ["given-1"], "conversions")
    same(len([f for f in work_left(box) if f.endswith(".saving.m4a")]), 0, "nothing is written before ffmpeg goes on")
    go.touch()
    first.wait(20)
    same([labels(f) for f in sounds(box)], [["deadline"]], "the marks of every recording in the Inbox")
    same_sound(box, sounds(box)[0], box.root / "given-1/sound.caf")
    same(work_left(box), [], "what is left in the work folder")


@case("flow", "failed-save-during-the-next-recording", timeout=90)
def failed_save_during_next(box: Box):
    "A save that fails while the next recording runs is said on Today and in the menu, and can be tried again meanwhile."
    go, away = held_ffmpeg(box, 1), box.root / "unplugged"
    clicked(box, "page Today", "open-window", "record", "mark deadline", "wait 1500", "stop", "wait 600", "hotkey", "mark this matters", "until 1 Stop & save",
            f"shell mv '{box.inbox}' '{away}' && touch '{box.inbox}' && touch '{go}'", "until 20 Could not save", "sees Try again", "sees Stop & save", "menu Unsaved recordings…",
            f"shell rm '{box.inbox}' && mv '{away}' '{box.inbox}'", "click Try again", "gone 20 Could not save", "gone 20 Saving", "refute Could not save", "sees Stop & save", "click Stop & save",
            "until 20 transcribing in the background", LECTERN_FILE_MIC=tone(box.root / "tone.wav", 40))
    same(sorted(labels(f) for f in sounds(box)), [["deadline"], ["this matters"]], "marks")
    same(work_left(box), [], "what is left in the work folder")


@case("flow", "the-next-recording-needs-the-room", timeout=60)
def needs_the_room(box: Box):
    "When the disk gets full, the m4a of the last recording does not take the room of the one that is running. It is saved as it was recorded."
    held_ffmpeg(box, 1)
    free = box.write("free", "99000000000")
    clicked(box, "page Today", "open-window", "record", "mark deadline", "wait 1500", "stop", "wait 600", "hotkey", "mark this matters", "until 1 Stop & save", "sees Saving",
            f"shell echo 1000 > '{free}'", "gone 15 Saving", "sees Stop & save", "sees This disk is full", "click Stop & save", "until 20 transcribing in the background",
            LECTERN_FILE_MIC=tone(box.root / "tone.wav", 40), LECTERN_TEST_FREE=free)
    saved = sounds(box)
    same(sorted((f.suffix, labels(f)) for f in saved), [(".caf", ["deadline"]), (".m4a", ["this matters"])], "the Inbox")
    same(samples(next(f for f in saved if f.suffix == ".caf")), samples(box.root / "given-1/sound.caf"), "the sound of the first one")
    same(work_left(box), [], "what is left in the work folder")


def attach(image, at, fs: str = "HFS+"):
    """exFAT knows no owners. Told to go by them, GitHub's macOS 26 refused a folder on such a disk. One that a user connects is mounted without."""
    subprocess.run(["/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-owners", "off" if fs == "ExFAT" else "on", "-mountpoint", str(at), str(image)], check=True)


@contextlib.contextmanager
def small_disk(box: Box, name: str, mb: int = 12, fs: str = "HFS+"):
    """A disk of its own, so that it can be filled."""
    image, at = box.root / f"{name}.dmg", box.root / name
    at.mkdir(exist_ok=True)
    made = subprocess.run(["/usr/bin/hdiutil", "create", "-quiet", "-size", f"{mb}m", "-fs", fs, "-layout", "NONE", "-volname", f"bed-{name}", str(image)], capture_output=True, text=True)
    expect(made.returncode == 0, f"no disk image: {made.stderr}")
    attach(image, at, fs)
    try:
        yield at
    finally:
        subprocess.run(["/usr/bin/hdiutil", "detach", "-quiet", "-force", str(at)])


def fill(disk) -> str:
    "The step that leaves no room on it."
    return f"shell dd if=/dev/zero of='{disk}/ballast' bs=64k 2>/dev/null; dd if=/dev/zero of='{disk}/ballast2' bs=512 2>/dev/null; true"


@case("flow", "full-disk-while-it-saves", timeout=90)
def full_disk(box: Box):
    "With no room left where recordings are made, a stopped one is saved as it was recorded, with its marks. The next start has nothing to do."
    with small_disk(box, "disk") as disk:
        (disk / "work").mkdir()
        (disk / "meetings/Inbox").mkdir(parents=True)
        for f in box.work.iterdir():
            subprocess.run(["/bin/cp", "-R", str(f), str(disk / "work")], check=True)
        where = {"WORK_DIR": disk / "work", "LECTERN_SUPPORT": disk / "work", "MEETINGS_DIR": disk / "meetings"}
        box.inbox, box.work = disk / "meetings/Inbox", disk / "work"
        clicked(box, "page Today", "open-window", "record", "mark deadline", "wait 3000", fill(disk), "stop", "until 20 transcribing in the background", "refute Could not",
                LECTERN_FILE_MIC=tone(box.root / "tone.wav", 30), **where)
        saved = sounds(box)
        same([(f.suffix, labels(f)) for f in saved], [(".caf", ["deadline"])], "the Inbox")
        expect(len(heard := loudness(saved[0])) > 40 and min(heard[5:35]) > 0.01, f"{len(heard) / 20:.1f} s can be heard")
        same([f for f in work_left(box) if f.endswith((".caf", ".m4a"))], [], "sound left in the work folder")


@case("flow", "full-disk-of-the-recordings-folder", timeout=90)
def full_other_disk(box: Box):
    "When the disk with the recordings folder is full, the recording stays, Lectern says so, and the next start with room saves it."
    with small_disk(box, "disk") as disk:
        (disk / "meetings/Inbox").mkdir(parents=True)
        box.inbox = disk / "meetings/Inbox"
        clicked(box, "page Today", "open-window", fill(disk), "record", "mark deadline", "wait 3000", "stop", "until 20 Could not save", "sees Try again", "menu Could not save recording",
                LECTERN_FILE_MIC=tone(box.root / "tone.wav", 30), MEETINGS_DIR=disk / "meetings")
        same([box.files(box.inbox), len([f for f in work_left(box) if f.endswith(".caf")])], [[], 1], "the Inbox, and recordings that are kept")
        caf = box.root / "kept.caf"
        caf.write_bytes(next(box.work.glob("meeting-*.caf")).read_bytes())
        for f in disk.glob("ballast*"):
            f.unlink()
        clicked(box, "page Today", "open-window", "until 20 transcribing in the background", MEETINGS_DIR=disk / "meetings")
        same([labels(f) for f in sounds(box)], [["deadline"]], "marks")
        same_sound(box, sounds(box)[0], caf)
        same(work_left(box), [], "what is left in the work folder")


@contextlib.contextmanager
def pulled_out(box: Box, fs: str, name: str = "disk"):
    """Takes what is on the image of a disk at the moment a recording is gone from the work folder, as if it was pulled out then.
    Gives the folder in which that can be looked at afterwards."""
    image, copy, at, over = box.root / f"{name}.dmg", box.root / "pulled.dmg", box.root / "pulled", threading.Event()

    def watch():
        seen = set()
        while not over.is_set():
            now = {f for f in os.listdir(box.work) if re.fullmatch(r"meeting-[^.]+\.caf", f)}
            if seen - now:
                subprocess.run(["/bin/cp", "-c", str(image), str(copy)])
                return
            seen |= now
            time.sleep(0.001)

    watcher = threading.Thread(target=watch)
    watcher.start()

    def look():
        over.set()
        watcher.join()
        expect(copy.exists(), "no recording was taken away")
        at.mkdir()
        attach(copy, at, fs)
        return at

    try:
        yield look
    finally:
        over.set()
        watcher.join()
        if at.exists():
            subprocess.run(["/usr/bin/hdiutil", "detach", "-quiet", "-force", str(at)])
        for left in (image, copy):
            left.unlink(missing_ok=True)


def other_disk_pulled_out(box: Box, fs: str, end: str):
    "With the recordings folder on another disk, a recording goes only when its file is on that disk: one pulled out at that moment holds all of it, with its marks."
    if end == ".caf":
        box.write("work/runtime/bin/ffmpeg", "#!/bin/sh\nexit 1\n").chmod(0o755)
    with pulled_out(box, fs) as look, small_disk(box, "disk", 24, fs) as disk:
        (disk / "meetings/Inbox").mkdir(parents=True)
        box.inbox = disk / "meetings/Inbox"
        subprocess.run(["/bin/sync"])
        clicked(box, "page Today", "open-window", "record", "mark deadline", "wait 3000", "stop", "until 20 transcribing in the background", LECTERN_FILE_MIC=tone(box.root / "tone.wav", 30), MEETINGS_DIR=disk / "meetings")
        [saved] = sounds(box)
        same((saved.suffix, labels(saved)), (end, ["deadline"]), "the Inbox")
        there = look() / "meetings/Inbox" / saved.name
        expect(there.exists(), f"the disk that was pulled out has only {[p.name for p in there.parent.glob('*')] if there.parent.exists() else 'nothing'}")
        expect(there.read_bytes() == saved.read_bytes(), f"the disk that was pulled out has other sound: {there.stat().st_size} of {saved.stat().st_size} bytes")
        if end == ".m4a":   # of sound that is saved as it was recorded they follow: until then they are in the work folder
            same(labels(there), ["deadline"], "the marks on the disk that was pulled out")
        same(work_left(box), [], "what is left in the work folder")


for fs, end in (("HFS+", ".m4a"), ("APFS", ".m4a"), ("HFS+", ".caf"), ("ExFAT", ".m4a")):
    case("flow", f"other-disk-pulled-out-{fs.lower().replace('+', '')}-{end[1:]}", args=(fs, end), timeout=90)(other_disk_pulled_out)


@case("flow", "other-disk-does-not-take-it", timeout=90)
def other_disk_refuses(box: Box):
    "When the saved file cannot be brought onto the other disk, the recording stays, nothing is left there, and Lectern says so. Try again saves it."
    with small_disk(box, "disk", 24) as disk:
        (disk / "meetings/Inbox").mkdir(parents=True)
        box.inbox = disk / "meetings/Inbox"
        clicked(box, "page Today", "open-window", "record", "mark deadline", "wait 3000", "stop", "until 20 Could not save", "sees Try again", "menu Could not save recording",
                LECTERN_FILE_MIC=tone(box.root / "tone.wav", 30), MEETINGS_DIR=disk / "meetings", LECTERN_TEST_FLUSH_FAILS=disk)
        same([os.listdir(box.inbox), len([f for f in work_left(box) if f.endswith(".caf")])], [[], 1], "the Inbox, and recordings that are kept")
        caf = box.root / "kept.caf"
        caf.write_bytes(next(box.work.glob("meeting-*.caf")).read_bytes())
        clicked(box, "page Today", "open-window", "until 20 transcribing in the background", MEETINGS_DIR=disk / "meetings")
        same([labels(f) for f in sounds(box)], [["deadline"]], "marks")
        same_sound(box, sounds(box)[0], caf)
        same(work_left(box), [], "what is left in the work folder")


@case("flow", "crash-while-it-saves-to-another-disk", timeout=90)
def crash_other_disk(box: Box):
    "Lectern that is gone once the sound is on the other disk: the next start ends that save, and not while that disk refuses. The recording is there once."
    with small_disk(box, "disk", 24) as disk:
        (disk / "meetings/Inbox").mkdir(parents=True)
        box.inbox = disk / "meetings/Inbox"
        where = {"MEETINGS_DIR": disk / "meetings"}
        script = box.write("script.txt", "case go\npage Today\nrecord\nmark deadline\nwait 2500\nstop\nwait 20000\n")
        box.app("--uitest-ui", box.out / "crash", "--script", script, ok=None, env={**where, "LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30), "LECTERN_TEST_CRASH_AT": "placed"})
        same([[f.suffix for f in sounds(box)], len([f for f in work_left(box) if f.endswith(".caf")])], [[".m4a"], 1], "the Inbox after the crash, and recordings that are kept")
        clicked(box, "page Today", "open-window", "until 20 Could not save", LECTERN_TEST_FLUSH_FAILS=disk, **where)
        same(len([f for f in work_left(box) if f.endswith(".caf")]), 1, "recordings that are kept while the disk refuses")
        clicked(box, "page Today", "open-window", "gone 20 Saving", "refute Not saved yet", "refute Could not", **where)
        same([labels(f) for f in sounds(box)], [["deadline"]], "the marks of every recording in the Inbox")
        same(work_left(box), [], "what is left in the work folder")


@case("flow", "quit-saves-to-another-disk", timeout=90)
def quit_other_disk(box: Box):
    "Quit during a recording waits until the saved file is on the other disk."
    with small_disk(box, "disk", 24) as disk:
        (disk / "meetings/Inbox").mkdir(parents=True)
        box.inbox = disk / "meetings/Inbox"
        script = box.write("script.txt", "case go\npage Today\nrecord\nmark deadline\nwait 2500\nquit-event\nwait 20000\n")
        app = box.start([box.binary, "--uitest-ui", box.out / "quit", "--script", script, *SET], env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 30), "MEETINGS_DIR": disk / "meetings"})
        try:
            app.wait(25)
        except subprocess.TimeoutExpired:
            raise AssertionError("Lectern did not quit")
        finally:
            box.stop(app)
        same([(f.suffix, labels(f)) for f in sounds(box)], [(".m4a", ["deadline"])], "the Inbox after it quit")
        same(work_left(box), [], "what is left in the work folder")


@case("flow", "typing-of-each-recording", timeout=90)
def typing_of_each(box: Box):
    "The key presses of a recording soften that one, also when the next one runs while it is saved."
    from suites.windows import preset
    go = held_ffmpeg(box, 1)
    sound, at, keys = typed(box)
    preset(box, "softenTyping", "-bool", "YES")
    clicked(box, "page Today", "open-window", "record", "mark deadline", "wait 4200", "stop", "wait 600", "hotkey", "mark this matters", f"shell : > '{keys}'", f"shell touch '{go}'",
            "gone 20 Saving", "wait 1500", "click Stop & save", "until 20 transcribing in the background", "wait 1500", LECTERN_FILE_MIC=sound, LECTERN_TEST_KEYS=keys)
    saved = {labels(f)[0]: f for f in sounds(box)}
    copies = {mark: load_json(f.with_suffix(".capture.json")).get("softened") for mark, f in saved.items()}
    expect(copies["deadline"] and not copies["this matters"], f"softened copies: {copies}")
    same(box.files(box.work / "Softened"), [copies["deadline"] + ".m4a"], "files of softened copies")
    before, after = loudness(saved["deadline"]), loudness(box.work / "Softened" / (copies["deadline"] + ".m4a"))
    usual = sorted(before)[len(before) // 2]
    for t in [t for t in at if t < 3.5]:
        i = round(t * 20)
        above = [max(levels[i - 1:i + 2]) / usual - 1 for levels in (before, after)]
        expect(above[1] < above[0] * 0.35, f"the click at {t} s went from {above[0]:.2f} to only {above[1]:.2f} above the rest")

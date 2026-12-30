"""A recording from your iPhone or iPad in the recordings folder: into the Inbox, through the pipeline, and what the app says has become of it."""
import json
import os
import threading
import time

from bed import Box, case, expect, load_json, same, tone
from suites import remote
from suites.fastpass import SLOT, go, models_here
from suites.nightly import NEWEST, course, night

ID = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
STEM = "2026-11-04 14.10 Calculus"
ORIGIN = {"id": ID, "attempt": 1}


@case("phone_inbox", "selftest", timeout=120)
def selftest(box: Box):
    "Names from iCloud, names that are taken, a crash and a fault before each change, a full disk, a folder that goes away, and every state."
    box.app("--selftest-phone-inbox", box.out)


def ask(box: Box, **orders) -> list:
    """Has the app put recordings into the Inbox, try one again, and say what has become of them."""
    box.json("ask/do.json", orders)
    box.app("--selftest-phone-inbox", box.root / "ask")
    return load_json(box.root / "ask/said.json")


def state(box: Box, *attempts: int) -> list:
    return ask(box, progress=[{"id": ID, "attempt": n} for n in attempts or (1,)])


def arrive(box: Box, name: str = f"{STEM}.m4a", attempt: int = 1, **more) -> None:
    sound = tone(box.root / f"phone/{attempt}.m4a", 2) if not (box.root / f"phone/{attempt}.m4a").exists() else box.root / f"phone/{attempt}.m4a"
    ask(box, put=[{"audio": str(sound), "recording": {
        "id": ID, "schema": 1, "attempt": attempt, "size": sound.stat().st_size, "fileName": name, "startedAt": 1793819400, "timeZone": "America/Toronto", "duration": 2, **more}}])
    settle(box)


def settle(box: Box) -> None:
    """What is in the Inbox has been there for ten minutes."""
    for f in box.inbox.rglob("*.m4a"):
        os.utime(f, (time.time() - 600,) * 2)


def origins(box: Box) -> dict:
    return {str(j.relative_to(box.transcripts)): load_json(j).get("origin") for j in sorted(box.transcripts.rglob("*.json")) if j.name != "index.json"}


def beside(box: Box, folder: str) -> list[str]:
    return [f for f in box.files(box.meetings / folder)] if (box.meetings / folder).exists() else []


@case("phone_inbox", "all-the-way", timeout=120)
def all_the_way(box: Box):
    "Its class and marks come with it, and its ticket stays through the draft, the accurate pass and a redo."
    course(box, words="@match: Calc, MATH101\n")
    arrive(box, slot=json.dumps(SLOT), marks='{"marks": [{"t": 0.5, "label": "deadline"}]}')
    same(state(box, 1, 2), [["waiting", "", True], ["nowhere", "", False]], "after it arrived")
    go(box, accurate="cohere2", classes={})
    same(state(box), [["draft", f"Calculus/{STEM}.json", True]], "after the draft")
    data = load_json(box.transcripts / f"Calculus/{STEM}.json")
    same((data["origin"], data["marks"][0]["label"], data["room"]), (ORIGIN, "deadline", SLOT["room"]), "what the draft has of it")
    same(beside(box, "Processed"), [f"Calculus/{STEM}.{e}" for e in ("m4a", "marks.json", "origin.json", "slot.json")], "Processed")
    night(box)
    same(state(box), [["final", f"Calculus/{STEM}.json", True]], "after the accurate pass")
    same(origins(box), {f"Calculus/{STEM}.fast.json": ORIGIN, f"Calculus/{STEM}.json": ORIGIN}, "both versions")

    j = box.transcripts / f"Calculus/{STEM}.json"
    box.json(str(j.relative_to(box.root)), {**load_json(j), "pipeline": NEWEST - 1})
    box.pipeline("--redo-all")
    same(state(box), [["draft", f"Calculus/{STEM}.json", True]], "while it is redone")
    night(box)
    same((state(box), origins(box)[f"Calculus/{STEM}.json"]), ([["final", f"Calculus/{STEM}.json", True]], ORIGIN), "redone")


@case("phone_inbox", "renamed", timeout=90)
def renamed(box: Box):
    "Renamed and moved to another class, it is still found."
    course(box, words="@match: Calc, MATH101\n")
    box.write("meetings/Vocab/Physics.txt", "torque\n")
    arrive(box)
    go(box, classes={})
    same(state(box), [["final", f"Calculus/{STEM}.json", True]], "without an accurate pass the draft is final")
    box.python(f"import transcribe_meetings as t\nt.rename_lecture(t.TRANSCRIPTS / 'Calculus/{STEM}.json', '{STEM} – Limits')")
    same((state(box), list(origins(box).values())), ([["final", f"Calculus/{STEM} – Limits.json", True]], [ORIGIN]), "with its topic")
    (box.transcripts / "Physics").mkdir()
    for f in (box.transcripts / "Calculus").iterdir():
        f.rename(box.transcripts / "Physics" / f.name)
    go(box, classes={})
    same((state(box), list(origins(box).values())), ([["final", f"Physics/{STEM} – Limits.json", True]], [ORIGIN]), "in another class")


@case("phone_inbox", "failed-and-tried-again", timeout=90)
def failed(box: Box):
    "One that fails says so in plain words, waits again after Try again, and is the same one when it is done."
    models_here(box)
    box.plan("fluidaudiocli", {"fail": {"transcribe": "out of memory at 0x7f"}})
    arrive(box, inboxFolder="One-off", marks='{"marks": [{"t": 0.5, "label": "deadline"}]}')
    go(box)
    same(state(box), [["failed", "The recording could not be transcribed. On the Mac, Activity says why and can try again.", True]], "after it failed")
    same(beside(box, "Failed"), [f"{STEM}.{e}" for e in ("m4a", "marks.json", "origin.json")], "Failed")
    said = ask(box, retry=[f"{STEM}.m4a"], progress=[ORIGIN])
    same((said, beside(box, "Failed"), beside(box, "Inbox")), ([["waiting", "", True]], [f"{STEM}.marks.json", f"{STEM}.origin.json"], [f"One-off/{STEM}.m4a"]), "after Try again")
    box.plan("fluidaudiocli", {})
    settle(box)
    go(box)
    same((state(box), beside(box, "Failed")), ([["final", f"One-off/{STEM}.json", True]], []), "at the end")
    same([load_json(box.transcripts / f"One-off/{STEM}.json").get(k) for k in ("origin", "marks")], [ORIGIN, [{"t": 0.5, "label": "deadline", "turn": 0}]], "what it has")


@case("phone_inbox", "same-name", timeout=90)
def same_name(box: Box):
    "Two recordings with one name, and one that was sent again, become three transcripts, each with its own ticket."
    for n in (1, 2, 3):
        arrive(box, attempt=n)
    go(box)
    want = [["final", f"Calculus/{STEM}{n}.json", True] for n in ("", " (2)", " (3)")]
    same((state(box, 1, 2, 3), sorted(o["attempt"] for o in origins(box).values())), (want, [1, 2, 3]), "the transcripts")
    for f in ("m4a", "origin.json"):   # somebody deletes the recording and leaves what lay beside it
        (box.meetings / f"Processed/Calculus/{STEM}.{f}").unlink()
    box.json(f"meetings/Processed/Calculus/{STEM}.marks.json", {"marks": [{"t": 1, "label": "deadline"}]})
    arrive(box, attempt=4)
    go(box)
    path = state(box, 4)[0][1]
    expect("marks" not in load_json(box.transcripts / path), "it took the marks of another recording with its name")


@case("phone_inbox", "back-from-processed", timeout=90)
def back(box: Box):
    "Put back in the Inbox by hand it keeps its ticket. The transcript there is stays the answer until the new one is finished."
    arrive(box)
    go(box)
    (box.meetings / f"Processed/Calculus/{STEM}.m4a").rename(box.inbox / f"{STEM}.m4a")
    same(state(box), [["final", f"Calculus/{STEM}.json", True]], "while it waits")
    settle(box)
    go(box, accurate="cohere2")
    same((state(box), origins(box)), ([["final", f"Calculus/{STEM}.json", True]], {f"Calculus/{STEM}.json": ORIGIN, f"Calculus/{STEM} (2).json": ORIGIN}), "with a second draft")
    night(box)
    same(state(box), [["final", f"Calculus/{STEM} (2).json", True]], "with the second one finished")
    for j in (box.transcripts / "Calculus").iterdir():
        j.unlink()
    said = state(box)[0]
    expect(said[0] in ("transcribing", "nowhere") and said[2], f"without its transcripts: {said}")


@case("phone_inbox", "while-it-works", timeout=90)
def working(box: Box):
    "While the draft is made it says so, and a run that was stopped while it saved doesn't lose sight of it."
    arrive(box)
    box.plan("fluidaudiocli", {"sleep": 3})
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc\n")
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    env = {"CLASSIFIER": "rules", "NOTES": "0", "DIARIZER": "pyannote"}
    stop = '''import os, signal, transcribe_meetings as t
real = t.move
def move(source, target):
    real(source, target)
    if str(target).endswith(".origin.json"): os.kill(os.getpid(), signal.SIGKILL)
t.move = move
sys.argv[0] = "transcribe_meetings.py"
t.main()'''
    ended = []
    run = threading.Thread(target=lambda: ended.append(box.python(stop, env=env, ok=None).returncode))
    run.start()
    try:
        box.until("the draft was not begun", lambda: (box.caches / "meeting-transcriber.job").exists())
        same(state(box), [["transcribing", "", True]], "during the draft")
    finally:
        run.join()
    same((ended, beside(box, "Inbox"), beside(box, "Processed")), ([-9], [f"{STEM}.m4a"], [f"Calculus/{STEM}.origin.json"]), "where it was stopped")
    same(state(box), [["waiting", "", True]], "after it was stopped")
    box.plan("fluidaudiocli", {})
    go(box)
    same((state(box), origins(box)), ([["final", f"Calculus/{STEM}.json", True]], {f"Calculus/{STEM}.json": ORIGIN}), "after the next run")


@case("phone_inbox", "gpu-host")
def gpu_host(box: Box):
    "The accurate pass on a GPU host keeps the ticket."
    remote.draft(box)
    j = box.transcripts / f"Calculus/{remote.ONE}.json"
    box.json(str(j.relative_to(box.root)), {**load_json(j), "origin": ORIGIN})
    remote.night(box)
    remote.gpu(box)
    remote.night(box)
    same((load_json(j)["status"], load_json(j).get("origin")), ("accurate", ORIGIN), "the lecture")

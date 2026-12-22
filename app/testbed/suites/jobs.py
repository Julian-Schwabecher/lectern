"""What Lectern says while it works: the Jobs page over a real run, and the Missed calendar over a real library."""
from __future__ import annotations

import datetime as dt
import json
import time

from bed import PIPELINE, RUN, Box, case, expect, load_json, same, tone
from suites.fastpass import CALC, REC, drop, go, notices
from suites.ui import faults
from suites.windows import REMOVE_LECTURE, card, controls, drive, page, reading, shelf, transcript, uploaded

STEPS = ["preparing", "transcribing", "naming", "labeling", "writing"]


def running(box: Box, name: str = f"{REC}.m4a", **plan):
    """A fast pass that is busy with one recording."""
    box.write("meetings/Vocab/Calculus.txt", CALC)
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    box.plan("fluidaudiocli", plan)
    drop(box, name)
    # The app writes this folder in the agents without /private, and finds a lecture by its whole path.
    return box.start([RUN.python, PIPELINE], env={"CLASSIFIER": "rules", "NOTES": "0", "EMBED_BIN": "/usr/bin/false",
                                                  "MEETINGS_DIR": str(box.meetings).removeprefix("/private")})


@case("jobs", "steps-of-a-draft")
def steps_of_a_draft(box: Box):
    "While a draft is made its file names every step in turn and is never half written; when it is done, the transcript is announced."
    job, ready = box.caches / "meeting-transcriber.job", box.caches / "meeting-transcriber.ready"
    run = running(box, sleep=0.4)
    seen: list[dict] = []
    while run.poll() is None:
        try:
            now = json.loads(job.read_text())
        except FileNotFoundError:
            continue
        if not seen or (now["stage"], now["stages"]) != (seen[-1]["stage"], seen[-1]["stages"]):
            seen.append(now)
        time.sleep(0.002)
    same({(s["kind"], s["name"]) for s in seen}, {("draft", f"{REC}.m4a")}, "what the job is")
    same(seen[-1]["stages"], STEPS, "the steps")
    order = [STEPS.index(s["stage"]) for s in seen]
    expect(order == sorted(order) and {"transcribing", "labeling"} <= {s["stage"] for s in seen}, f"the steps came as {[s['stage'] for s in seen]}")
    same(job.exists(), False, "the job file is still there")
    told = load_json(ready)
    same((told["title"], told["transcript"], told.get("failed")), (REC, str(box.transcripts / f"Calculus/{REC}.json").removeprefix("/private"), None), "the announcement")


@case("jobs", "page-during-a-draft")
def page_during(box: Box):
    "During a draft the Jobs page and Overview name the recording and the step it is on, and it no longer waits in the Inbox."
    run = running(box, sleep=12)
    job = box.caches / "meeting-transcriber.job"
    box.until("the draft did not start", lambda: job.exists() and load_json(job)["stage"] == "transcribing")
    drop(box, "2026-11-05 14.10 Calculus.m4a")
    dumps = drive(box, "page Jobs", "dump jobs", "page Overview", "dump overview",
                  *(s for size in ("1500x950", "900x640", "720x480") for s in (f"resize {size}", "page Jobs", f"audit {size}")))
    same({p.name: f for p in box.out.glob("window-*/go/*.audit.json") if (f := faults(p))}, {}, "layout faults on Jobs")
    expect(run.poll() is None, "the draft was over too soon")
    box.stop(run)
    lines = page(dumps["jobs"])
    expect(any(line.startswith("Draft · Started") for line in lines), f"no line says when the draft started: {lines}")
    same([s for s in lines if not s.startswith(("Draft · ", "Arrived "))],
         ["Jobs", "Now", REC, "Transcribing", "2 of 5", "Preparing audio", "Transcribing", "Naming the lecture", "Labeling speakers",
          "Writing the transcript", "Waiting", "2026-11-05 14.10 Calculus.m4a", "Waiting"], "the Jobs page")
    lines = page(dumps["overview"], "In flight")
    same(lines[:3], [REC, "Transcribing", "Jobs"], "the first row of In flight")


@case("jobs", "after-a-killed-run")
def after_a_kill(box: Box):
    "A run that was killed leaves its job file behind. Jobs does not show it as running, and the next run starts clean."
    run = running(box, sleep=12)
    job = box.caches / "meeting-transcriber.job"
    box.until("the draft did not start", lambda: job.exists() and load_json(job)["stage"] == "transcribing")
    box.stop(run)
    expect(job.exists(), "the killed run left no job file, so this case checks nothing")
    lines = page(drive(box, "page Jobs", "dump")["dump"])
    same((lines[2], lines[-3], lines[-1]), ("Nothing is processing", f"{REC}.m4a", "Waiting"), f"the Jobs page: {lines}")
    box.plan("fluidaudiocli", {})
    go(box)
    same((job.exists(), load_json(box.caches / "meeting-transcriber.ready")["title"]), (False, REC), "job file and announcement after the next run")


@case("jobs", "a-draft-that-failed")
def failed_draft(box: Box):
    "When a recording cannot be transcribed, the announcement says so and why, and Jobs lists it under Failed."
    box.plan("fluidaudiocli", {"fail": {"transcribe": "the model is broken"}})
    drop(box)
    go(box, ok=None)
    told = load_json(box.caches / "meeting-transcriber.ready")
    expect(told["name"] == f"{REC}.m4a" and told.get("failed") and "transcript" not in told, f"the announcement: {told}")
    lines = page(drive(box, "page Jobs", "dump")["dump"], "Failed")
    same(lines, [f"{REC}.m4a", "Moved to Failed", "Failed"], "Failed on the Jobs page")


CARD = "Draft transcript ready"


@case("jobs", "card-for-a-draft")
def card_for_a_draft(box: Box):
    "A card in the window names the step of a draft, then says that the transcript is ready, and Open shows that lecture."
    run = running(box, sleep=3, text="The words of the new lecture.")
    box.until("the draft did not start", lambda: (box.caches / "meeting-transcriber.job").exists())
    dumps = drive(box, "open-window", "page Overview", "until 4 Close", "dump during", f"until 20 {CARD}", "dump ready",
                  "click Open", "until 5 The words of the new lecture.", "dump opened", "wait 1300", "dump later")
    same(run.wait(20), 0, "the fast pass")
    step, *rest = card(dumps["during"])
    expect(step in ("Preparing audio", "Transcribing", "Naming the lecture", "Labeling speakers", "Writing the transcript"), f"the card says {step}")
    same(rest, [REC, "Close"], "the rest of the card during the draft")
    same(card(dumps["ready"]), [CARD, REC, "Open", "Close"], "the card after it")
    for name in ("opened", "later"):
        lines = page(dumps[name])
        same(("The words of the new lecture." in lines, card(dumps[name])), (True, []), f"the lecture is on the page, and the card: {name}")


OTHER = "Physics/2026-11-20 09.00 Physics.json"
TOP_AGAIN = "whenever the list is filled again, Lectures opens the lecture at the top instead of the one asked for or being read: "


def with_another(box: Box) -> None:
    """A lecture that is higher in the list than the one being drafted, so Lectures alone would show the wrong one."""
    box.write(f"meetings/Transcripts/{OTHER}", transcript("The words of the other lecture."))
    box.json("meetings/Transcripts/index.json", {"updated": 1, "lectures": [{"stem": "2026-11-20 09.00 Physics", "class": "Physics", "json": OTHER}]})


def opened(dump: dict) -> list[str]:
    lines = page(dump)
    return [words for words in ("The words of the new lecture.", "The words of the other lecture.") if words in lines]


@case("jobs", "card-opens-its-own-lecture", known=TOP_AGAIN + "Open on the card of a finished draft")
def card_own(box: Box):
    "Open on the card shows the lecture that was drafted, also when another one is at the top of the list."
    with_another(box)
    run = running(box, sleep=1, text="The words of the new lecture.")
    same(run.wait(20), 0, "the fast pass")
    dumps = drive(box, "open-window", "page Overview", f"until 20 {CARD}", "refresh", "click Open", "dump")
    same(len(dumps["dump"]["rows"]), 2, "lectures in the list")
    same(opened(dumps["dump"]), ["The words of the new lecture."], "the lecture on the page")


@case("jobs", "card-while-another-is-drafted", known=TOP_AGAIN + "Open on the card while another recording is drafted")
def card_and_another(box: Box):
    "With another recording still to do, Open on the card of the finished one shows that lecture."
    with_another(box)
    drop(box, "2026-11-05 14.10 Calculus.m4a")
    run = running(box, sleep=5, text="The words of the new lecture.")
    box.until("the draft did not start", lambda: (box.caches / "meeting-transcriber.job").exists())
    dumps = drive(box, "open-window", "page Overview", f"until 20 {CARD}", "wait 1500", "click Open", "wait 500", "dump")
    expect(run.poll() is None, "both drafts were over too soon")
    box.stop(run)
    same(opened(dumps["dump"]), ["The words of the new lecture."], "the lecture on the page")


@case("jobs", "card-closed")
def card_closed(box: Box):
    "A card that was closed stays away for the rest of that draft, and one for the finished transcript still comes."
    run = running(box, sleep=4)
    box.until("the draft did not start", lambda: (box.caches / "meeting-transcriber.job").exists())
    dumps = drive(box, "open-window", "page Overview", "until 4 Close", "click Close", "dump closed", "wait 1500", "dump still",
                  f"until 20 {CARD}", "click Close", "wait 1500", "dump after")
    same(run.wait(20), 0, "the fast pass")
    same([card(dumps[n]) for n in ("closed", "still", "after")], [[]] * 3, "the card")


@case("jobs", "card-for-a-draft-that-failed")
def card_failed(box: Box):
    "When a draft fails while the window is open, the card says so and why, without Open."
    run = running(box, sleep=2, fail={"transcribe": "the model broke"})
    box.until("the draft did not start", lambda: (box.caches / "meeting-transcriber.job").exists())
    dumps = drive(box, "open-window", "page Overview", "until 20 Draft failed", "dump")
    run.wait(20)
    same(card(dumps["dump"]), ["Draft failed", f"{REC}: fluidaudiocli transcribe failed:", "the model broke", "Close"], "the card")


@case("jobs", "card-from-days-ago")
def card_old(box: Box):
    "A transcript that was ready long before Lectern opened is no news."
    run = running(box)
    same(run.wait(30), 0, "the fast pass")
    ready = box.caches / "meeting-transcriber.ready"
    told = load_json(ready)
    ready.write_text(json.dumps({**told, "finished": told["finished"] - 3600}))
    same(card(drive(box, "open-window", "page Overview", "wait 1500", "dump")["dump"]), [], "the card")


@case("jobs", "accurate-pass-has-its-own-file")
def own_file(box: Box):
    "The accurate pass reports in a file of its own, so a draft at the same time does not hide it."
    drop(box)
    go(box, accurate="cohere2")
    box.plan("venv-python", {"sleep": 12})
    night = box.start([RUN.python, PIPELINE, "--nightly"], env={"NIGHT_START": "0", "NIGHT_END": "24", "NOTES": "0"})
    job = box.caches / "meeting-transcriber-nightly.job"
    box.until("the accurate pass did not start", lambda: job.exists() and load_json(job)["stage"] == "rereading")
    same((box.caches / "meeting-transcriber.job").exists(), False, "it wrote the draft's file")
    lines = page(drive(box, "page Jobs", "dump")["dump"], "Now")
    expect(night.poll() is None, "the accurate pass was over too soon")
    box.stop(night)
    same((lines[0], lines[1].split(" · ")[0], lines[2:4]), (REC, "Accurate pass", ["Rereading the draft", "3 of 4"]), "the Jobs page")


# ---------------------------------------------------------------- Missed


def missed_days(dump: dict) -> list[int]:
    """The days with a dot in the month on the page."""
    lines = page(dump, "Missed")
    return [int(day) for day, mark in zip(lines, lines[1:]) if mark == "●" and day.isdigit()]


def weekly(box: Box, *recorded: int) -> tuple[list[dt.datetime], list[str]]:
    """A class every week at 08:00, last held yesterday, with recordings of the ones asked for (0 is the last one).
    Gives the last four class times and the steps that upload the timetable."""
    last = dt.datetime.now().replace(hour=8, minute=0, second=0, microsecond=0) - dt.timedelta(days=1)
    held = [last - dt.timedelta(days=7 * n) for n in range(4)]
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101, Calculus\n")
    for n in recorded:
        tone(box.meetings / f"Processed/Calculus/{held[n]:%Y-%m-%d %H.%M} Calculus.m4a", 1)
    timetable = box.write("timetable.txt", f"{last:%A}\n08:00 - 09:00 MATH101 lecture\n")
    return held, ["page Schedule", f"drop Drop a timetable here = {timetable}", "until 10 Start of classes", "refresh"]


@case("jobs", "open-a-waiting-draft", known=TOP_AGAIN + "a click on a waiting draft on Jobs")
def open_waiting(box: Box):
    "A draft that waits for the accurate pass is a row on Jobs, and a click on it opens that lecture."
    names = shelf(box)
    box.write("caches/meeting-transcriber.status", f"draft {int(time.time())} 1200 {names[2]}.json\n")
    dumps = drive(box, "page Lectures", "page Jobs", "dump jobs", "click Calculus", "dump")
    expect("Accurate pass" in page(dumps["jobs"]), "the draft is not on Jobs")
    same(reading(dumps["dump"]), "the words of 2026-09-06", "the lecture that opened")


@case("jobs", "missed-calendar")
def missed_calendar(box: Box):
    "Classes that ended without a recording are marked on their days, in this month and the last; recorded ones are not."
    held, upload = weekly(box, 1, 3)
    dumps = drive(box, *upload, "page Schedule", "sees Add recording…", "dump now", "page Overview", "sees Add recording…",
                  *(["click Previous month", "dump before"] if held[0].month != held[2].month else []))
    missed = [held[0], held[2]]
    same(missed_days(dumps["now"]), sorted(d.day for d in missed if d.month == held[0].month), "the marked days")
    if "before" in dumps:
        same(missed_days(dumps["before"]), [held[2].day], "the marked days of the month before")
    lines = page(dumps["now"])
    expect("Calculus" in lines and f"MATH101 lecture ({held[0]:%a %b} {held[0].day} 08:00) · No recording" in lines, f"the class itself: {lines}")


@case("jobs", "missed-outside-the-term")
def missed_term(box: Box):
    "A class before the first day of classes or after the last one was not missed."
    held, _ = weekly(box, 3)   # the recording says that Lectern was in use before all of them
    uploaded(box, text=f"{held[0]:%A}\n08:00 - 09:00 MATH101 lecture\n",
             startDate=f"{held[1] - dt.timedelta(days=2):%Y-%m-%d}", endDate=f"{held[1] + dt.timedelta(days=2):%Y-%m-%d}")
    dumps = drive(box, *REMOVE_LECTURE, "page Schedule", "sees Add recording…", "dump now", "page Overview", "click Previous month", "dump before")
    days = {name: missed_days(dumps[name]) for name in dumps}
    this = held[1].month == dt.date.today().month
    same(days, {"now": [held[1].day] if this else [], "before": [] if this else [held[1].day]}, "the marked days, this month and the last")


@case("jobs", "missed-add-recording")
def missed_add(box: Box):
    "A friend's file dropped on a missed class goes to the Inbox under that class and time, and the day is no longer marked."
    held, upload = weekly(box, 1, 2, 3)
    friend = tone(box.root / "from a friend.m4a", 1)
    dumps = drive(box, *upload, "page Schedule", "sees Add recording…", "dump before", f"drop Calculus · No recording = {friend}",
                  "refresh", "page Overview", "page Schedule", "dump after")
    same(missed_days(dumps["before"]), [held[0].day], "the marked days before")
    name = f"{held[0]:%Y-%m-%d %H.%M} Calculus"
    same(box.files(box.inbox), [f"{name}.m4a", f"{name}.slot.json"], "the Inbox")
    slot = load_json(box.inbox / f"{name}.slot.json")
    same((slot["class"], slot["kind"], dt.datetime.fromisoformat(slot["scheduled_start"]).replace(tzinfo=None)), ("Calculus", "lecture", held[0]), "the class beside it")
    expect("Missed" not in page(dumps["after"]), "the class is still listed as missed")

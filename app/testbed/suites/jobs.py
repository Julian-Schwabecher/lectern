"""What Lectern says while it works: Activity and Today over a real run, and the Missed calendar over a real library."""
from __future__ import annotations

import datetime as dt
import json
import re
import time

from bed import PIPELINE, RUN, Box, Skip, case, expect, load_json, same, tone
from suites.fastpass import CALC, REC, drop, go, held, models_here, notices, privacy
from suites.ui import faults
from suites.windows import (REMOVE_LECTURE, TIMETABLE, behind, card, changes, controls, drive, page, reader, reading, said, shelf, transcript, uploaded,
                            window_title)

STEPS = ["preparing", "transcribing", "naming", "labeling", "writing"]


def running(box: Box, name: str = f"{REC}.m4a", **plan):
    """A fast pass that is busy with one recording."""
    box.write("meetings/Vocab/Calculus.txt", CALC)
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    box.plan("fluidaudiocli", plan)
    models_here(box)   # what is missing is fetched first, before the words are written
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
    "During a draft Activity and Today name the recording and the step it is on, and it no longer waits in the Inbox."
    run = running(box, sleep=12)
    job = box.caches / "meeting-transcriber.job"
    box.until("the draft did not start", lambda: job.exists() and load_json(job)["stage"] == "transcribing")
    drop(box, "2026-11-05 14.10 Calculus.m4a")
    dumps = drive(box, "page Activity", "dump activity", "page Today", "dump today", f"click {REC}", "dump opened",
                  *(s for size in ("1500x950", "900x640", "720x480") for name in ("Activity", "Today")
                    for s in (f"resize {size}", f"page {name}", f"audit {name} {size}")))
    same({p.name: f for p in box.out.glob("window-*/go/*.audit.json") if (f := faults(p))}, {}, "layout faults on the two pages")
    expect(run.poll() is None, "the draft was over too soon")
    box.stop(run)
    lines = page(dumps["activity"], "", "Accurate pass")
    expect(any(line.startswith("Draft · Started") for line in lines), f"no line says when the draft started: {lines}")
    same([s for s in lines if not s.startswith(("Draft · ", "Arrived "))],
         ["Now", REC, "Transcribing", "2 of 5", "Preparing audio", "Transcribing", "Naming the lecture", "Labeling speakers",
          "Writing the transcript", "Waiting", "2026-11-05 14.10 Calculus.m4a", "For its draft"], "Activity")
    same(page(dumps["today"], "", "Classes")[-2:], [REC, "Step 2 of 5 · Transcribing"], "the draft on Today")
    same(window_title(dumps["opened"]), "Activity", "the page a click on it opens")


@case("jobs", "page-while-macos-asks")
def page_while_macos_asks(box: Box):
    "While macOS asks whether python3 may open the recordings folder, neither Today nor Activity says that a draft is being made."
    drop(box)
    run = box.start([RUN.python, PIPELINE], env=privacy(box, "asks"))
    box.until("no file says that the folder is being opened", lambda: held(box.caches / "meeting-transcriber.opening"))
    expect(held(box.caches / "meeting-transcriber.lock"), "the draft pass has no lock, so this checks nothing")
    dumps = drive(box, "page Today", "dump today", "page Activity", "dump activity")
    expect(run.poll() is None, "the run was over too soon")
    box.stop(run)
    same([s for name in dumps for s in page(dumps[name]) if s in ("Drafting transcript", "The draft pass is running.", "Draft pass")], [], "drafts on Today and Activity")
    same(page(dumps["activity"], "Now", "Accurate pass")[0], "Nothing is processing", "Activity")


@case("jobs", "after-a-killed-run")
def after_a_kill(box: Box):
    "A run that was killed leaves its job file behind. Activity does not show it as running, and the next run starts clean."
    run = running(box, sleep=12)
    job = box.caches / "meeting-transcriber.job"
    box.until("the draft did not start", lambda: job.exists() and load_json(job)["stage"] == "transcribing")
    box.stop(run)
    expect(job.exists(), "the killed run left no job file, so this case checks nothing")
    lines = page(drive(box, "page Activity", "dump")["dump"], "Now", "Accurate pass")
    same((lines[0], lines[-4:-2], lines[-1]), ("Nothing is processing", ["Waiting", f"{REC}.m4a"], "For its draft"), f"Activity: {lines}")
    box.plan("fluidaudiocli", {})
    go(box)
    same((job.exists(), load_json(box.caches / "meeting-transcriber.ready")["title"]), (False, REC), "job file and announcement after the next run")


@case("jobs", "a-draft-that-failed")
def failed_draft(box: Box):
    "When a recording cannot be transcribed, the announcement and Activity say so and why. Try again puts it back in the Inbox, and with its marks it becomes a lecture."
    box.plan("fluidaudiocli", {"fail": {"transcribe": "the model is broken"}})
    models_here(box)
    drop(box, marks={"marks": [{"t": 1, "label": "deadline"}]})
    go(box, ok=None)
    told = load_json(box.caches / "meeting-transcriber.ready")
    expect(told["name"] == f"{REC}.m4a" and told.get("failed") and "transcript" not in told, f"the announcement: {told}")
    dumps = drive(box, "page Activity", "dump failed", "click Try again", "until 5 For its draft", "dump again")
    same(page(dumps["failed"], "Failed", "Accurate pass"),
         [f"{REC}.m4a", "Moved to Failed: fluidaudiocli transcribe failed: the model is broken", "Try again"], "Failed on Activity")
    expect("Failed" not in page(dumps["again"]), f"Activity still lists it as failed: {page(dumps['again'])}")
    same((box.files(box.inbox), box.files(box.meetings / "Failed")), ([f"{REC}.m4a"], [f"{REC}.marks.json"]), "the Inbox and Failed after Try again")
    box.plan("fluidaudiocli", {})
    go(box)
    same([m["label"] for m in load_json(box.transcripts / f"Calculus/{REC}.json")["marks"]], ["deadline"], "the marks of the lecture")
    same(box.files(box.meetings / "Failed"), [], "Failed at the end")


@case("jobs", "try-again-beside-another")
def try_again_taken(box: Box):
    "Try again does not write over a recording of the same name in the Inbox."
    box.write("meetings/Inbox/talk.m4a", "the new one")
    box.write("meetings/Failed/talk.m4a", "the one that failed")
    dumps = drive(box, "page Activity", "click Try again", "dialog The Inbox already has a recording with this name.", "dump")
    same(page(dumps["dump"], "Failed", "Accurate pass"), ["talk.m4a", "Moved to Failed", "Try again"], "Failed on Activity, for one that failed before the reason was kept")
    same([(box.meetings / f"{d}/talk.m4a").read_text() for d in ("Inbox", "Failed")], ["the new one", "the one that failed"], "both files")


@case("jobs", "try-again-in-a-class-folder")
def try_again_folder(box: Box):
    "A recording that failed in a class's folder in the Inbox goes back there, and becomes a lecture of that class."
    box.write("meetings/Vocab/Calculus.txt", CALC)
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    box.plan("fluidaudiocli", {"fail": {"transcribe": "the model is broken"}})
    models_here(box)
    tone(box.inbox / "Calculus/talk.m4a", 2)
    env = {"SETTLE_SECONDS": "0", "CLASSIFIER": "rules", "NOTES": "0", "EMBED_BIN": "/usr/bin/false"}
    box.pipeline(env=env, ok=None)
    same(box.files(box.meetings / "Failed"), ["talk.m4a"], "Failed")
    drive(box, "page Activity", "click Try again", "until 5 For its draft")
    same(box.files(box.inbox), ["Calculus/talk.m4a"], "the Inbox")
    box.plan("fluidaudiocli", {})
    box.pipeline(env=env)
    same(load_json(next((box.transcripts / "Calculus").glob("talk*.json")))["class"], "Calculus", "the class of the lecture")


@case("jobs", "class-whose-recording-failed")
def failed_class(box: Box):
    "A class whose recording failed says so on Today and in the week, with the reason and Try again there. It does not say that it waits for its transcript."
    now = dt.datetime.now()
    if now.hour == 0 and now.minute < 15:
        raise Skip("the class of this case is over at a quarter past midnight")
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101, Calculus\n")
    file = f"{now:%Y-%m-%d} 00.05 Calculus.m4a"
    tone(box.meetings / f"Failed/{file}", 1)
    box.json("caches/meeting-transcriber-failed.json", {file: {"reason": "no speech recognised"}})
    timetable = box.write("timetable.txt", f"{now:%A}\n00:05 - 00:10 MATH101 lecture\n")
    # The window is open for Try again: what the look through the library finds after it is only shown at once in an open window.
    dumps = drive(box, "page Schedule", f"drop {TIMETABLE} = {timetable}", "until 10 Start of classes", "close", "refresh", "page Today", "until 5 Transcribing it failed", "dump today",
                  "page Schedule", f"click Calculus, {now:%A} 00:05", "until 5 no speech recognised", "dump week", "page Today", "open-window", "click Try again", "until 5 Recorded, not transcribed yet", "dump again")
    expect("Try again" in page(dumps["today"]) and "Recorded, not transcribed yet" not in page(dumps["today"]), page(dumps["today"]))
    said = [line for w in dumps["week"]["windows"] for line in w["text"].splitlines()]
    expect({"Recorded, but not transcribed: it failed", "no speech recognised", "Try again"} <= {line.strip() for line in said}, f"the class in the week: {said}")
    same((box.files(box.inbox), "Transcribing it failed" in page(dumps["again"])), ([file], False), "the Inbox, and whether Today still says that it failed")


CARD = "Draft transcript ready"


@case("jobs", "card-for-a-draft")
def card_for_a_draft(box: Box):
    "A card in the window names the step of a draft, then says that the transcript is ready, and Open shows that lecture."
    run = running(box, sleep=3, text="The words of the new lecture.")
    box.until("the draft did not start", lambda: (box.caches / "meeting-transcriber.job").exists())
    dumps = drive(box, "open-window", "page Today", "until 4 Close", "dump during", f"until 20 {CARD}", "dump ready",
                  "click Open", "until 5 The words of the new lecture.", "dump opened", "wait 1300", "dump later")
    same(run.wait(20), 0, "the fast pass")
    step, *rest = card(dumps["during"])
    expect(step in ("Preparing audio", "Transcribing", "Naming the lecture", "Labeling speakers", "Writing the transcript"), f"the card says {step}")
    same(rest, [REC, "Close"], "the rest of the card during the draft")
    same(card(dumps["ready"]), [CARD, REC, "Open", "Close"], "the card after it")
    for name in ("opened", "later"):
        same((opened(dumps[name]), card(dumps[name])), (["The words of the new lecture."], []), f"the lecture on the page, and the card: {name}")


OTHER = "Physics/2026-11-20 09.00 Physics.json"


def with_another(box: Box) -> None:
    """A lecture that is higher in the list than the one being drafted, so Lectures alone would show the wrong one."""
    box.write(f"meetings/Transcripts/{OTHER}", transcript("The words of the other lecture."))
    box.json("meetings/Transcripts/index.json", {"updated": 1, "lectures": [{"stem": "2026-11-20 09.00 Physics", "class": "Physics", "json": OTHER}]})


def opened(dump: dict) -> list[str]:
    text = " ".join(reader(dump))
    return [words for words in ("The words of the new lecture.", "The words of the other lecture.") if words in text]


@case("jobs", "card-opens-its-own-lecture")
def card_own(box: Box):
    "Open on the card shows the lecture that was drafted, also when another one is at the top of the list."
    with_another(box)
    run = running(box, sleep=1, text="The words of the new lecture.")
    same(run.wait(20), 0, "the fast pass")
    dumps = drive(box, "open-window", "page Today", f"until 20 {CARD}", "refresh", "click Open", "dump")
    same(len(dumps["dump"]["rows"]), 2, "lectures in the list")
    same(opened(dumps["dump"]), ["The words of the new lecture."], "the lecture on the page")


@case("jobs", "card-while-another-is-drafted")
def card_and_another(box: Box):
    "With another recording still to do, Open on the card of the finished one shows that lecture."
    with_another(box)
    drop(box, "2026-11-05 14.10 Calculus.m4a")
    run = running(box, sleep=5, text="The words of the new lecture.")
    box.until("the draft did not start", lambda: (box.caches / "meeting-transcriber.job").exists())
    dumps = drive(box, "open-window", "page Today", f"until 20 {CARD}", "wait 1500", "click Open", "wait 500", "dump")
    expect(run.poll() is None, "both drafts were over too soon")
    box.stop(run)
    same(opened(dumps["dump"]), ["The words of the new lecture."], "the lecture on the page")


@case("jobs", "card-closed")
def card_closed(box: Box):
    "A card that was closed stays away for the rest of that draft, and one for the finished transcript still comes."
    run = running(box, sleep=4)
    box.until("the draft did not start", lambda: (box.caches / "meeting-transcriber.job").exists())
    dumps = drive(box, "open-window", "page Today", "until 4 Close", "click Close", "dump closed", "wait 1500", "dump still",
                  f"until 20 {CARD}", "click Close", "wait 1500", "dump after")
    same(run.wait(20), 0, "the fast pass")
    same([card(dumps[n]) for n in ("closed", "still", "after")], [[]] * 3, "the card")


@case("jobs", "card-for-a-draft-that-failed")
def card_failed(box: Box):
    "When a draft fails while the window is open, the card says so and why, without Open."
    run = running(box, sleep=2, fail={"transcribe": "the model broke"})
    box.until("the draft did not start", lambda: (box.caches / "meeting-transcriber.job").exists())
    dumps = drive(box, "open-window", "page Today", "until 20 Draft failed", "dump")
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
    same(card(drive(box, "open-window", "page Today", "wait 1500", "dump")["dump"]), [], "the card")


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
    lines = page(drive(box, "page Activity", "dump")["dump"], "Now")
    expect(night.poll() is None, "the accurate pass was over too soon")
    box.stop(night)
    same((lines[0], lines[1].split(" · ")[0], lines[2:4]), (REC, "Accurate pass", ["Rereading the draft", "3 of 4"]), "Activity")


# ---------------------------------------------------------------- Missed


def missed_days(dump: dict) -> list[int]:
    """The days with a dot in the month on the page. Such a day is a button that says "Monday December 21, missed, today"."""
    return [int(said[1]) for line in behind(dump) if (said := re.match(r"\w+ \w+ (\d+), missed\b", line))]


def weekly(box: Box, *recorded: int) -> tuple[list[dt.datetime], list[str]]:
    """A class every week at 08:00, last held yesterday, with recordings of the ones asked for (0 is the last one).
    Gives the last four class times and the steps that upload the timetable."""
    last = dt.datetime.now().replace(hour=8, minute=0, second=0, microsecond=0) - dt.timedelta(days=1)
    held = [last - dt.timedelta(days=7 * n) for n in range(4)]
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101, Calculus\n")
    for n in recorded:
        tone(box.meetings / f"Processed/Calculus/{held[n]:%Y-%m-%d %H.%M} Calculus.m4a", 1)
    timetable = box.write("timetable.txt", f"{last:%A}\n08:00 - 09:00 MATH101 lecture\n")
    return held, ["page Schedule", f"drop {TIMETABLE} = {timetable}", "until 10 Start of classes", "refresh"]


@case("jobs", "open-a-waiting-draft")
def open_waiting(box: Box):
    "A draft that waits for the accurate pass is a row on Activity, and a click on it opens that lecture."
    names = shelf(box)
    box.write("caches/meeting-transcriber.status", f"draft {int(time.time())} 1200 {names[2]}.json\n")
    dumps = drive(box, "page Lectures", "page Activity", "dump activity", "click Calculus", "dump")
    expect("For the accurate pass" in page(dumps["activity"]), "the draft is not on Activity")
    same(reading(dumps["dump"]), "the words of 2026-09-06", "the lecture that opened")


@case("jobs", "missed-calendar")
def missed_calendar(box: Box):
    "Classes that ended without a recording are marked on their days, in this month and the last; recorded ones are not."
    held, upload = weekly(box, 1, 3)
    dumps = drive(box, *upload, "page Schedule", "dump now",
                  *(["click Previous month", "dump before"] if held[0].month != held[2].month else []))
    missed = [held[0], held[2]]
    same(missed_days(dumps["now"]), sorted(d.day for d in missed if d.month == held[0].month), "the marked days")
    if "before" in dumps:
        same(missed_days(dumps["before"]), [held[2].day], "the marked days of the month before")
    lines = behind(dumps["now"])
    about = f"{held[0]:%a %b} {held[0].day}, 08:00 · MATH101 lecture · No recording"
    expect(about in lines, f"nothing says {about}: {lines}")
    same([lines[lines.index(about) + n] for n in (-1, 1)], ["Calculus", "Add recording…"], "around the missed class")


@case("jobs", "missed-by-its-transcript")
def missed_transcript(box: Box):
    "A class whose transcript is all there is was not missed, until that transcript turns out to be of another class."
    held, upload = weekly(box, 1, 2, 3)
    talk = f"meetings/Transcripts/{held[0]:%Y-%m-%d %H.%M} Talk.json"
    box.write(talk, transcript("a talk", **{"class": "Calculus"}))
    changes(box, {}, {talk: transcript("a talk", **{"class": "Physics", "engine": "cohere-asr"})})   # the timetable's own refresh is the first
    dumps = drive(box, *upload, "page Schedule", "dump before", "page Lectures", "dump draft", "refresh", "dump final", "page Schedule", "dump after")
    same([missed_days(dumps[n]) for n in ("before", "after")], [[], [held[0].day]], "the marked days")
    same(["Draft" in dumps[n]["rows"][0] for n in ("draft", "final")], [True, False], "whether its row says Draft")


@case("jobs", "schedule-kept-between-refreshes")
def schedule_kept(box: Box):
    "Schedule is left alone by a refresh that found nothing new, and is right again after one that did, and after a click on another week."
    held, upload = weekly(box, 1, 2, 3)
    talk = box.meetings / f"Transcripts/Calculus/{held[0]:%Y-%m-%d %H.%M} Calculus.json"
    late = box.write("late.json", transcript("the lecture", **{"class": "Calculus"}))
    dumps = drive(box, *upload, "page Schedule", "hold-page", "refresh", "page Today", "page Schedule", "same-page", "dump missed",
                  f"shell mkdir -p '{talk.parent}' && mv '{late}' '{talk}'", "refresh", "new-page", "dump recorded",
                  "hold-page", "click Next week", "new-page", "dump next", "hold-page", "refresh", "same-page", "click This week", "new-page", "dump this")
    same([missed_days(dumps[n]) for n in ("missed", "recorded")], [[held[0].day], []], "the marked days")
    expect("This week" in behind(dumps["next"]), "the week after this one has no way back")
    same(behind(dumps["this"]), behind(dumps["recorded"]), "Schedule after going to the next week and back")


@case("jobs", "synced-colour-shows")
def synced_colour(box: Box):
    "A colour or an icon that the account brings shows at once on Schedule, on Today and in the sidebar. The refreshes after it leave the page alone."
    held, upload = weekly(box, 1, 2, 3)
    left_alone = ["hold-page", "refresh", "same-page"]
    drive(box, "open-window", *upload, "page Schedule", "dot Calculus = Blue", *left_alone,
          'synced colour:Calculus = "Teal"', "new-page", "dot Calculus = Teal", "class-chosen Calculus = Colour > Teal", *left_alone,
          'synced icon:Calculus = "function"', "new-page", "class-chosen Calculus = Icon > Function", *left_alone, "synced icon:Calculus = null",
          "page Today", *left_alone, 'synced colour:Calculus = "Pink"', "new-page", "dot Calculus = Pink", *left_alone)


@case("jobs", "kept-timetable-with-till")
def kept_till(box: Box):
    "A timetable that was kept by an older Lectern and ended it at each launch is read: one line with the word till, and one with a time inside a code."
    for text in ("9:00 AM TILL 9:50 AM", "Calc9:75 1204 Mon 9:00"):
        uploaded(box)
        box.json("work/schedule-upload.json", {"fileName": "week.txt", "text": text})
        dump = drive(box, *REMOVE_LECTURE, "page Schedule", "dump")["dump"]   # reads it again, as a launch does
        expect("week.txt" in said(dump, "Class times from"), f"the timetable {text} is not there: {page(dump)}")


@case("jobs", "missed-outside-the-term")
def missed_term(box: Box):
    "A class before the first day of classes or after the last one was not missed."
    held, _ = weekly(box, 3)   # the recording says that Lectern was in use before all of them
    uploaded(box, text=f"{held[0]:%A}\n08:00 - 09:00 MATH101 lecture\n",
             startDate=f"{held[1] - dt.timedelta(days=2):%Y-%m-%d}", endDate=f"{held[1] + dt.timedelta(days=2):%Y-%m-%d}")
    other = "Previous" if held[1].month == dt.date.today().month else "Next"   # the calendar opens on the month of the last missed class
    dumps = drive(box, *REMOVE_LECTURE, "page Schedule", "dump its", f"click {other} month", "dump other")
    same({name: missed_days(dumps[name]) for name in dumps}, {"its": [held[1].day], "other": []}, "the marked days in its month and in the other one")


@case("jobs", "missed-timetable-on-the-row")
def missed_timetable(box: Box):
    "A timetable dropped on the row of a missed class is read, as it is when it lands beside the row."
    held, upload = weekly(box, 1, 2, 3)
    box.write("meetings/Vocab/Physics.txt", "@match: PHYS110\n")
    other = box.write("next term.txt", f"{held[0]:%A}\n10:00 - 11:00 PHYS110 lecture\n")
    dumps = drive(box, *upload, "page Schedule", f"drop Calculus · No recording = {other}", "until 10 PHYS110", "page Schedule", "dump")
    lines = page(dumps["dump"])
    same(["PHYS110" in " ".join(lines), "MATH101" in " ".join(lines)], [True, False], "whether the page lists the new class and the old one")
    same(box.files(box.inbox), [], "the Inbox")


@case("jobs", "missed-add-recording")
def missed_add(box: Box):
    "A friend's file dropped on a missed class goes to the Inbox under that class and time, and the day is no longer marked."
    held, upload = weekly(box, 1, 2, 3)
    friend = tone(box.root / "from a friend.m4a", 1)
    dumps = drive(box, *upload, "page Schedule", "dump before", f"drop Calculus · No recording = {friend}",
                  "refresh", "page Today", "page Schedule", "dump after")
    same(missed_days(dumps["before"]), [held[0].day], "the marked days before")
    name = f"{held[0]:%Y-%m-%d %H.%M} Calculus"
    same(box.files(box.inbox), [f"{name}.m4a", f"{name}.slot.json"], "the Inbox")
    slot = load_json(box.inbox / f"{name}.slot.json")
    same((slot["class"], slot["kind"], dt.datetime.fromisoformat(slot["scheduled_start"]).replace(tzinfo=None)), ("Calculus", "lecture", held[0]), "the class beside it")
    same(["Missed" in behind(dumps[n]) for n in ("before", "after")], [True, False], "whether the page lists missed classes, before and after")

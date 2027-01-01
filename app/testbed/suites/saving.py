"""Whatever is being saved when Lectern is stopped, or the disk is full: the lecture stays in the list, and the next run finishes it."""
import json
import os
import re
import shutil

from bed import ENGINE, RUN, Box, case, expect, load_json, same, tone
from suites import questions, remote, tools
from suites.fastpass import models_here
from suites.nightly import ANSWER, LONG, NEWEST, NIGHT, NOTES_ON, STEM, accurate, course, draft, family, long_draft, named, turn

# Runs one command of the pipeline again and again, from the same files each time. The first time it counts the changes the
# command makes on the disk. Then it is stopped before each of them in turn ("killed"), or finds the disk full for that one
# ("failed") or from there on ("full"), or may not do that one and the next, nor that one when it tries again ("refused").
# After each it looks at what is there, runs the command again, and looks again. After a stop that next run is stopped as well.
SWEEP = r'''
import errno, glob, hashlib, re, shutil, signal, time
import transcribe_meetings as tm
# Python's own modules that each run would load again: hundreds of runs, a good part of the time of some. Lectern's own load in every run.
import _strptime, email.message, http.client, urllib.request
how, start, given, command = sys.argv[1], Path(sys.argv[2]), json.loads(sys.argv[3]), sys.argv[4:]
folders, (part, parts) = [Path(p) for p in given["folders"]], given["part"]
said, count = start.with_name("said.txt"), start.with_name("count.txt")
CHANGES = {"os.rename", "os.remove", "os.mkdir", "os.rmdir", "os.utime", "os.truncate"}

def reset():
    for f in folders:
        shutil.rmtree(f, ignore_errors=True)
        shutil.copytree(start / f.name, f, copy_function=shutil.copy2)

def go(args, stop=0):
    """One run in a process of its own, disturbed at change number `stop`. Returns (exit, signal)."""
    pid = os.fork()
    if pid:
        return os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]) if hasattr(os, "waitstatus_to_exitcode") else os.waitpid(pid, 0)[1]
    n, refused = 0, []
    def step(*what):
        nonlocal n
        n += 1
        if how == "refused" and stop and (n in (stop, stop + 1) or what in refused):
            if n == stop:
                refused.append(what)
            raise OSError(errno.EPERM, "Operation not permitted")
        if how == "killed" and n == stop:
            os.kill(os.getpid(), signal.SIGKILL)
        if stop and (how == "failed" and n == stop or how == "full" and n >= stop):
            raise OSError(errno.ENOSPC, "No space left on device")
    def watch(event, a):
        if event == "open" and not (isinstance(a[2], int) and a[2] & (os.O_WRONLY | os.O_RDWR | os.O_CREAT)):
            return
        if event != "open" and event not in CHANGES or not isinstance(a[0], (str, bytes, os.PathLike)):
            return
        path = os.fsdecode(a[0])
        if event == "os.mkdir" and os.path.isdir(path):
            return   # it only asks whether the folder is there
        if any(path.startswith(f"{f}/") for f in folders) and not path.endswith((".lock", ".opening")):
            if how == "full" and event in ("os.remove", "os.rename", "os.utime", "os.rmdir"):
                return   # these take no room
            step(event, *map(str, a[:2]))
    code = 70
    try:
        with open(said, "a") as log:
            os.dup2(log.fileno(), 1), os.dup2(log.fileno(), 2)
        flush = tm.to_disk
        tm.to_disk = lambda f: (step(f.name), flush(f))   # stopped in the middle of a file
        sys.addaudithook(watch)
        sys.argv = ["transcribe_meetings.py", *args]
        code = tm.main() or 0
    except SystemExit as e:
        code = e.code if isinstance(e.code, int) else 1
    except BaseException:
        import traceback
        traceback.print_exc()
    finally:
        stop = 0
        sys.stdout.flush()
        count.write_text(str(n))
        os._exit(code)

def tell(path):
    """What is in a file, without what differs from run to run."""
    raw = path.read_bytes()
    if path.parent.name == "meeting-transcriber-copied":   # digests, which have the time in them: whether each is of the copy that is there
        return {name: any(hashlib.sha1(p.read_bytes()).hexdigest() == said for p in (start.parent / "school").rglob(glob.escape(name)))
                for name, said in json.loads(raw).items()}
    if path.suffix not in (".json", ".md"):
        return len(raw) if path.suffix in (".m4a", ".wav") else raw.decode(errors="replace")
    text = raw.decode(errors="replace")
    if path.suffix == ".json":
        try:
            text = json.dumps(json.loads(text), indent=1, sort_keys=True, ensure_ascii=False)
        except ValueError:
            return "damaged: " + text
        return re.sub(r'"(id|updated|added|modified|at|finished)": ("[^"]*"|[\d.]+)', r'"\1": "…"', text)
    return re.sub(r"Transcribed \d{4}-\d\d-\d\d \d\d:\d\d", "Transcribed", text)

def unlike(now, want):
    """The files that are not as they should be, with the first line in which they differ."""
    for k in sorted({*now, *want}):
        a, b = now.get(k), want.get(k)
        if a != b:
            lines = [] if None in (a, b) else [(x, y) for x, y in zip(str(a).splitlines(), str(b).splitlines()) if x != y][:1]
            yield [k, "is missing" if a is None else "is too much" if b is None else lines]

def tree():   # without who spoke when in a draft's sound: where that could not be kept, the accurate pass asks the model again (nightly-speakers-asked-once)
    return {str(p.relative_to(f.parent)): tell(p) for f in folders for p in sorted(f.rglob("*"))
            if p.is_file() and p.parent.name != "meeting-transcriber-speakers" and not re.search(r"\.(lock|opening|status|ran|job|asked)$|^meeting-transcriber\.ready$|^\.DS_Store$|notes\.failed$|-(tries|lectures)\.json$|^index\.json$|^\.(index\.json|meeting-transcriber[a-z.-]*)\.\d+$", p.name)}

def lectures():
    return sorted(str(j.relative_to(tm.TRANSCRIPTS)) for j, _ in tm.all_lectures())

def known():
    return {d.get("id") for _, d in tm.all_lectures()}

def recordings():
    return sorted(p.name for p in tm.MEETINGS_DIR.rglob("*.m4a"))

reset()
was, sounds = known(), recordings()
code = go(command)
want, steps, first = tree(), int(count.read_text()), lectures()
wrong = [] if code == 0 else [f"undisturbed it ended with {code}: {said.read_text()[-600:]}"]
t0, tried = time.time(), 0
for stop in range(part, steps + 1, parts):
    reset()
    said.write_text("")
    ended = go(command, stop)
    tried += 1
    where = f"{how} at {stop} of {steps}"
    if how == "killed" and ended != -9:
        wrong.append(f"{where}: it was not stopped but ended with {ended}")
    if how != "killed" and "Traceback" in said.read_text():
        wrong.append(f"{where}: the run broke: {said.read_text()[-500:]}")
    if was - known():
        wrong.append(f"{where}: in the list are only {lectures()}, without {was - known()}")
    if sorted(set(recordings())) != sorted(set(sounds)):
        wrong.append(f"{where}: recordings are {recordings()}")
    if how == "killed":
        go(command, 3 + tried % 6)   # and once more, while the next run finishes what this one was saving: its third change is the first move
    for args in given["again"] or [command]:   # what a user does about it, and the next run
        failed = tm.MEETINGS_DIR / "Failed"
        for p in sorted(failed.rglob("*")) if failed.is_dir() else []:
            if p.is_file():
                p.rename(tm.INBOX / p.name)
        after = go(args)
    now = tree()
    if after or now != want:
        wrong.append(f"{where}, then run again (exit {after}): {list(unlike(now, want))[:6]}; said {said.read_text()[-900:]}")
    if len(wrong) > 4:
        break
out({"steps": steps, "tried": tried, "wrong": wrong, "seconds": round(time.time() - t0, 1), "lectures": first, "files": sorted(want)})
'''


def sweep(box: Box, how: str, part: tuple, *command, folders=("meetings", "caches", "school"), again=(), env=None) -> dict:
    """Disturb this command at each change it makes, or at every third for part (1, 3). Each try starts from the case's files as they are now."""
    start = box.root / "start"
    for name in folders:
        for sub in ("Processed", "Failed", "Replaced") if name == "meetings" else ("",):
            (box.root / name / sub).mkdir(parents=True, exist_ok=True)
        shutil.copytree(box.root / name, start / name)
    given = {"folders": [str(box.root / f) for f in folders], "again": list(again), "part": part}
    found = box.python(SWEEP, how, start, json.dumps(given), *command, timeout=box.timeout - 5, env={
        **NIGHT, "CLASSIFIER": "rules", "DIARIZER": "pyannote", "SETTLE_SECONDS": "0", "LOST_AFTER": "0", **(env or {})})
    if os.environ.get("SWEEP_REPORT"):
        with open(os.environ["SWEEP_REPORT"], "a") as f:
            f.write(f"{box.name}: {found['tried']} of {found['steps']} steps, {found['seconds']} s, {len(found['wrong'])} wrong\n" + "".join(f"  - {w}\n" for w in found["wrong"]))
    same(found["wrong"], [], f"what went wrong, in {found['tried']} of {found['steps']} places")
    expect(found["steps"] > 5 and found["tried"] == len(range(part[0], found["steps"] + 1, part[1])), f"tried {found['tried']} of {found['steps']}")
    return found


def new_recording(box: Box, *how):
    "Whatever happens while a recording becomes a draft, the recording is there, and the next run makes the same draft of it."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    course(box, words="@match: Calc, MATH101\n")
    box.plan("fluidaudiocli", {"text": "Today we define the derivative."})
    tone(box.inbox / f"{STEM}.m4a", 2)
    box.json(f"meetings/Inbox/{STEM}.marks.json", {"marks": [{"t": 1.0, "label": "this matters"}]})
    box.json(f"meetings/Inbox/{STEM}.origin.json", {"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "attempt": 1})
    box.write(f"meetings/Inbox/{STEM}.m4a.ready", "")
    box.write(f"meetings/Inbox/{STEM}.draft.json", "{}")
    same(sweep(box, *how)["lectures"], [f"Calculus/{STEM}.json"], "the lecture")


def finished_overnight(box: Box, *how):
    "Whatever happens while a draft becomes the accurate version, one of the two is in the list, and the next run finishes it."
    course(box)
    draft(box)
    same([f for f in sweep(box, *how, "--nightly")["files"] if ".fast." in f],
         [f"meetings/Transcripts/Calculus/{f}" for f in family(STEM) if ".fast." in f], "the kept draft")


def set_aside(box: Box, *how):
    "Whatever happens while a recording that can't be transcribed goes to Failed, it is there or in the Inbox, and put back it takes its marks along."
    course(box, words="@match: Calc, MATH101\n")
    models_here(box)
    box.plan("fluidaudiocli", {"fail": {"transcribe": "out of memory"}})
    tone(box.inbox / f"{STEM}.m4a", 2)
    box.json(f"meetings/Inbox/{STEM}.marks.json", {"marks": [{"t": 1.0, "label": "this matters"}]})
    box.json(f"meetings/Inbox/{STEM}.origin.json", {"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "attempt": 1})
    box.write(f"meetings/Inbox/{STEM}.m4a.ready", "")
    same([f for f in sweep(box, *how, env={"MODEL_FAST": "v2", "MODEL_ACCURATE": "off"})["files"] if f.startswith("meetings/Failed/")],
         [f"meetings/Failed/{STEM}.{e}" for e in ("m4a", "m4a.ready", "marks.json", "origin.json")], "what is in Failed")


def text_imported(box: Box, *how):
    "Whatever happens while an imported text becomes a lecture, it becomes one, and not two."
    course(box, words="@match: Calc, MATH101\n")
    text = box.write("meetings/Inbox/Calculus week 1.txt", "Speaker 1: Today we define the derivative.\n")
    box.json("meetings/Inbox/Week 1.lectern-import.json", {"title": None, "source": "auto", "transcript": str(text), "summary": None, "extras": []})
    same(sweep(box, *how, env={"MODEL_FAST": "v2", "MODEL_ACCURATE": "off"})["lectures"], ["Calculus/Calculus week 1.json"], "the lecture")


def given_a_topic(box: Box, *how):
    "Whatever happens while a finished lecture gets its topic, it is in the list, and the next run gives it the topic."
    course(box)
    draft(box, turns=[turn(0, 4, "Today we use the chain rule on a function of a function.")])
    box.plan("venv-python", {"print": {"--topic": "Chain rule"}})
    same(sweep(box, *how, "--nightly", env={"NAMER": "1"})["lectures"], [f"Calculus/{STEM} – Chain rule.json"], "the lecture")


def slides_matched(box: Box, *how):
    "Whatever happens while a deck is matched to a lecture, it stays in the list, and the next run finishes it."
    course(box, "Physics")
    tools.with_decks(box, tools.pptx(box.root / "week 7.pptx", tools.DECK))
    box.pipeline("--publish-all")
    sweep(box, *how, "--slides")


def study_notes(box: Box, *how):
    "Whatever happens while Claude's notes are filed, the lecture is in the list, and its notices and all its files end up under its new name."
    named(box)
    accurate(box, was=LONG, turns=LONG, duration=660)
    os.utime(box.transcripts / f"Calculus/{STEM}.notes.md", (1, 1))   # from before the accurate version
    box.pipeline("--publish-all")
    box.plan("claude", {"answers": [ANSWER]})
    same(sweep(box, *how, "--notes", env=NOTES_ON)["lectures"], [f"Calculus/{STEM} – Chain rule.json"], "the lecture")


def renamed(box: Box, *how):
    "Whatever happens during --rename-all, no lecture leaves the list, and the next one finishes it."
    course(box, words="@match: Calc\n")
    was = [turn(0, 4, "The draft said this.")]
    accurate(box, "2026-10-15 14.10 New Recording 5", duration=3000, was=was)
    accurate(box, "2026-10-16 14.10 Calc", duration=3000)
    box.pipeline("--publish-all")
    same(len(sweep(box, *how, "--rename-all")["lectures"]), 2, "lectures")


def second_recording(box: Box, *how):
    "Whatever happens while the clearer of two recordings is picked, both stay in the list and one is in the course folder."
    course(box)
    accurate(box, "2026-11-04 14.12 Calculus", duration=660, quality={"rating": "poor", "words_per_min": 1, "draft_share": 0.0, "why": ""})
    long_draft(box)
    box.pipeline("--publish-all")
    same(len(sweep(box, *how, "--nightly")["lectures"]), 2, "lectures")


def maths(box: Box, *how):
    "Whatever happens while older lectures get their maths, chapters and word times, they stay in the list, and the next run finishes them."
    course(box)
    bare = [{**t, "words": None} for t in LONG]
    accurate(box, math_version=None, duration=660, turns=bare, was=LONG)
    accurate(box, "2026-11-05 14.10 Calculus", math_version=None, duration=660, turns=bare)
    box.pipeline("--publish-all")
    sweep(box, *how, "--nightly")


def word_times(box: Box, *how):
    "Whatever happens while older lectures get their word times, they stay in the list, and the next run finishes them."
    course(box)
    accurate(box, turns=[{**turn(0, 4, "So e to the x."), "words": None}], was=[turn(0, 4, "So e to the x.")])
    sweep(box, *how, "--backfill-words", "--guess-only")


def lectures_cut(box: Box, *how):
    "Whatever happens while students' questions are taken out of older lectures, they stay in the list, and the next run finishes them."
    questions.talk(box, slot={"class": "Calculus", "kind": "lecture"})
    questions.go(box, classes={"Calculus": f"@match: Calc, MATH101\n@folder: {box.root}/school\n"})
    folder = box.transcripts / "Calculus"
    data = load_json(folder / f"{STEM}.json")
    data["turns"] = data.pop("all_turns")
    box.json(folder.relative_to(box.root) / f"{STEM}.json", data)
    page = folder / f"{STEM}.md"
    page.write_text(page.read_text().split("\n---\n")[0] + "\n---\n\n" + "".join(
        f"**{t['speaker']}** [00:{int(t['start']):02}]: {t['text']}\n\n" for t in data["turns"]))
    box.pipeline("--publish-all")
    sweep(box, *how, "--questions")


def redone(box: Box, *how):
    "Whatever happens while --redo-all makes a finished lecture a draft again, it is in the list, and the version it had is kept."
    course(box)
    j = accurate(box, version=NEWEST - 1, was=[turn(0, 4, "The draft said this.")])
    tone(box.meetings / load_json(j)["audio"], 6)
    sweep(box, *how, "--redo-all")


def came_back(box: Box, *how):
    "Whatever happens while a lost lecture is brought back, no part of it goes, and the next run brings it back."
    course(box)
    j = accurate(box, was=[turn(0, 4, "The draft said this.")])
    tone(box.meetings / load_json(j)["audio"], 6)
    j.write_text(j.read_text()[:200])
    same(sweep(box, *how, "--bring-back")["lectures"], [f"Calculus/{STEM}.json"], "the lecture")


def from_the_gpu(box: Box, *how):
    "Whatever happens while a GPU host's result is fetched and filed, the draft or the finished lecture is in the list, and the next run finishes it."
    remote.draft(box)
    remote.night(box)
    remote.gpu(box)
    found = sweep(box, *how, "--nightly", folders=("meetings", "caches", "home", "host"), env=remote.ENV)
    same(len(found["lectures"]), 1, "lectures")
    expect(any(f.endswith(".fast.json") for f in found["files"]), f"the host's result was not filed, so this shows nothing: {found['files']}")


@case("saving", "class-folder-gone-after-a-stop")
def folder_gone(box: Box):
    "Stopped after the recording had moved, and then the class's folder is renamed or can't be reached: the next runs try again, and after a day the recording is done once more, also when its folder in the Inbox is gone."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    course(box, words="@match: Calc, MATH101\n")
    box.plan("fluidaudiocli", {"text": "Today we define the derivative."})
    folder = box.transcripts / "Calculus"
    listed = lambda: sorted(p.name for p in folder.glob("*.json"))
    env = {**NIGHT, "CLASSIFIER": "rules", "DIARIZER": "pyannote", "SETTLE_SECONDS": "0"}
    for how in ("put-back", "a-day-later"):
        stem = f"2026-11-0{4 + (how == 'a-day-later')} 14.10 Calculus"
        tone(box.inbox / "Calculus" / f"{stem}.m4a", 2)
        stopped = box.python('''import os, signal, transcribe_meetings as t
real = t.move
def move(source, target):
    real(source, target)
    if str(target).endswith(".m4a"): os.kill(os.getpid(), signal.SIGKILL)
t.move = move
sys.argv[0] = "transcribe_meetings.py"
t.main()''', env=env, ok=None)
        same(stopped.returncode, -9, "how it ended")
        away = folder.rename(box.transcripts / "Away")
        shutil.rmtree(box.inbox / "Calculus")
        same((box.pipeline(env=env).stdout.count(f"could not finish saving {stem}.json"), box.files(box.inbox)), (1, []), "the next run")
        if how == "put-back":
            shutil.rmtree(folder, ignore_errors=True)
            away.rename(folder)
        else:
            for plan in (box.caches / "meeting-transcriber-saves").iterdir():
                os.utime(plan, (plan.stat().st_mtime - 90000,) * 2)
        said = box.pipeline(env=env).stdout
        expect(f"{stem}.json" in listed(), f"{how}: in the list are {listed()}; said {said}")
        same(box.files(box.caches / "meeting-transcriber-saves"), [], "what is still to be done")
    same(len([c for c in box.calls("fluidaudiocli") if c["argv"][0] == "transcribe"]), 3, "times the model ran: once more only for the one that could not be finished")


@case("saving", "text-import-stopped-and-then-another")
def import_stopped(box: Box):
    "An imported text that was being saved when Lectern was stopped is not reported as failed while that save can't be finished, and the next import finishes it."
    course(box, words="@match: Calc, MATH101\n")
    text = box.write("meetings/Inbox/Calculus week 1.txt", "Speaker 1: Today we define the derivative.\n")
    job = box.json("meetings/Inbox/Week 1.lectern-import.json", {"title": None, "source": "auto", "transcript": str(text), "summary": None, "extras": []})
    env = {**NIGHT, "CLASSIFIER": "rules", "SETTLE_SECONDS": "0", "MODEL_FAST": "v2", "MODEL_ACCURATE": "off"}
    stopped = box.python('''import os, signal, transcribe_meetings as t
real = t.move
def move(source, target):
    real(source, target)
    if str(target).endswith(".txt") and "Processed" in str(target): os.kill(os.getpid(), signal.SIGKILL)
t.move = move
sys.argv[0] = "transcribe_meetings.py"
t.main()''', env=env, ok=None)
    same((stopped.returncode, text.exists(), job.exists()), (-9, False, True), "how it ended, and what is in the Inbox")
    folder = box.transcripts / "Calculus"
    away = folder.rename(box.transcripts / "Away")
    said = box.pipeline(env=env).stdout
    same(("could not finish saving" in said, "FAILED" in said, job.exists(), box.files(box.meetings / "Failed")), (True, False, True, []), f"while the class's folder is away: {said}")
    away.rename(folder)
    box.write("export/Physics week 1_otter_ai.txt", "Speaker 1  0:03\nToday we define force.\n")
    report = json.loads(box.pipeline("--import-inbox", "--from", "otter", box.root / "export", env=env).stdout)
    same((report["failed"], len(report["landed"]), box.files(box.inbox)), ([], 1, []), "the report of the next import, and the Inbox")
    same(sorted(p.name for p in box.transcripts.rglob("*.md")), ["Calculus week 1.md", "Physics week 1.md"], "lectures")


@case("saving", "two-runs-and-one-name")
def two_runs(box: Box):
    "The app imports while the agent works, and all the transcripts have one name. Each becomes a lecture."
    for week in range(1, 9):
        text = box.write(f"meetings/Inbox/{week}.txt", f"Speaker 1: Week {week} begins.\n")
        box.json(f"meetings/Inbox/{week}.lectern-import.json", {"title": "Calculus", "source": "auto", "transcript": str(text), "summary": None})
    run = f"""import json, os, sys, time
sys.path.insert(0, {str(ENGINE)!r})
import transcribe_meetings as t
real = t.to_disk
def slow(f):
    time.sleep(0.05)
    real(f)
t.to_disk = slow   # as long as a real lecture takes
sys.argv[0] = "transcribe_meetings.py"
sys.exit(t.main())"""
    env = {**NIGHT, "CLASSIFIER": "rules", "SETTLE_SECONDS": "0", "MODEL_FAST": "v2", "MODEL_ACCURATE": "off"}
    runs = [box.start([RUN.python, "-c", run, *args], env=env) for args in ((), ("--import-inbox", box.write("export/none.csv", "")))]
    said = [(r.wait(50), r.said.read_text()) for r in runs]
    same(sorted(re.search(r"Week \d", p.read_text())[0] for p in box.transcripts.rglob("*.md")), [f"Week {n}" for n in range(1, 9)], f"the lectures; {said}")
    expect(all("imported text" in text for _, text in said), f"only one of the runs had work, so this shows nothing: {said}")


@case("saving", "class-folder-renamed-while-saving")
def folder_renamed(box: Box):
    "The class's folder is renamed at the moment a new recording is saved there. The recording is not taken for done."
    stem = "2026-11-05 14.10 Calculus"
    course(box)
    box.plan("fluidaudiocli", {"text": "Today we define the derivative."})
    tone(box.inbox / f"{stem}.m4a", 3)
    env = {**NIGHT, "CLASSIFIER": "rules", "SETTLE_SECONDS": "0", "MODEL_FAST": "v2", "MODEL_ACCURATE": "off"}
    done = box.python('''import transcribe_meetings as t
real = t.swap
def swap(*args):
    t.swap = real
    (t.TRANSCRIPTS / "Calculus").rename(t.TRANSCRIPTS / "Calc I")
    real(*args)
t.swap = swap
sys.argv[0] = "transcribe_meetings.py"
t.main()''', env=env, ok=None)
    same((box.files(box.meetings / "Failed"), [f for f in box.files(box.meetings / "Processed") if f.endswith(".m4a")]), ([f"{stem}.m4a"], []), f"Failed and Processed; {done.stdout}")
    expect("was renamed or can't be reached" in done.stdout, done.stdout)


# In how many parts, so that no case takes much longer than the others.
for change, parts in ((new_recording, 4), (finished_overnight, 4), (study_notes, 3), (renamed, 3), (second_recording, 4), (given_a_topic, 4),
                      (maths, 3), (word_times, 1), (lectures_cut, 1), (redone, 1), (came_back, 1), (from_the_gpu, 4),
                      (set_aside, 1), (slides_matched, 1), (text_imported, 1)):
    hows = ["killed", "failed", "full"]
    if change in (new_recording, finished_overnight, renamed, set_aside):
        hows.append("refused")
    for how in hows:
        for part in range(1, parts + 1):
            name = f"{change.__name__.replace('_', '-')}-{how}" + (f"-{part}" if parts > 1 else "")
            # GitHub's Linux machines run most of these. A part of a first draft's and a night's stays on the Macs, for a Mac's disk.
            kept = part == 1 and change in (new_recording, finished_overnight)
            case("saving", name, args=(how, (part, parts)), timeout=150, mac=kept)(change)

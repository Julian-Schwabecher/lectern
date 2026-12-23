"""Whether this Mac stays awake while a pass works at night, and only then. `held` asks macOS itself."""
import contextlib
import os
import plistlib
import re
import signal
import subprocess
import time

from bed import PIPELINE, RUN, Box, case, end_process, expect, load_json, same, tone
from suites.nightly import NIGHT, STEM, Cloud, draft, night, turn
from suites import remote

DAY = {"NIGHT_START": "0", "NIGHT_END": "0"}
QUICK = {**NIGHT, "AWAKE_CHECK": "0.1"}   # looks at the power and the clock all the time
AT_NIGHT = {k: NIGHT[k] for k in ("NIGHT_START", "NIGHT_END")}
KEEPS = ["PreventSystemSleep", "PreventUserIdleSystemSleep"]   # also with the lid shut; from dozing off with it open


def held(pid: int) -> list[str]:
    """What macOS says is held for this process. PreventUserIdleDisplaySleep would be the display."""
    said = subprocess.run(["/usr/bin/pmset", "-g", "assertions"], capture_output=True, text=True).stdout
    found = re.findall(r"^ +pid \d+\(\w+\): \[\w+\] \S+ (\w+) named:.*\n(?:(?! +pid ).*\n)*?.*on behalf of Process ID (\d+)", said, re.M)
    return sorted(kind for kind, owner in found if int(owner) == pid)


def kept(run) -> int:
    """How often a finished run kept this Mac awake. The stand-in may be ended before it has noted its call."""
    return run.stdout.count("keeping this Mac awake")


def start(box: Box, *args, env=None, code: str = "", sleep: float = 60, until=None):
    """A run of the night agent with a model that takes its time, and the real caffeinate."""
    box.plan("caffeinate", {"real": True})
    box.plan("venv-python", {"sleep": sleep})
    how = [PIPELINE] if not code else ["-c", f"import sys\nsys.path.insert(0, {str(PIPELINE.parent)!r})\nimport transcribe_meetings as t\n"
                                             f"sys.argv[0] = 'transcribe_meetings.py'\n{code}\nsys.exit(t.main())"]
    run = box.start([RUN.python, *how, "--nightly", *args], env={**QUICK, **(env or {})})
    box.until("the model was not started", until or (lambda: box.calls("venv-python")))
    return run


def awake(box: Box, run, why: str) -> None:
    box.until(f"macOS holds {held(run.pid)} for the pass: {why}", lambda: held(run.pid) == KEEPS)


def asleep(box: Box, run, why: str) -> None:
    box.until(f"macOS still holds {held(run.pid)} for the pass: {why}", lambda: not held(run.pid), 10)


@case("awake", "while-it-works")
def while_it_works(box: Box):
    "From the first lecture to the last this Mac is kept awake, in one go. The display may sleep, and afterwards nothing is held."
    draft(box, "2026-11-03 09.00 First"), draft(box, "2026-11-04 09.00 Second")
    run = start(box, sleep=1.5)
    awake(box, run, "during the first lecture")
    box.until("the second lecture was not started", lambda: len(box.calls("venv-python")) == 2)
    same(held(run.pid), KEEPS, "what macOS holds during the second")
    same(run.wait(30), 0, "exit code")
    asleep(box, run, "after the run")
    same([c["argv"] for c in box.calls("caffeinate")], [["-i", "-s", "-w", str(run.pid)]], "how caffeinate was started")
    said = [line[20:] for line in run.said.read_text().splitlines() if "awake" in line or "sleep" in line]
    same(said, ["keeping this Mac awake while the pass works", "this Mac may sleep again: the pass is done"], "the log")


@case("awake", "while-the-model-comes")
def while_the_model_comes(box: Box):
    "The overnight model is fetched with this Mac awake: one that dozes off downloads nothing. When it can't be fetched, nothing is held."
    draft(box)
    box.overnight_model, coming = False, box.root / "coming"
    run = start(box, until=coming.exists, code=f"""import models, pathlib, time
def download(**_):
    pathlib.Path({str(coming)!r}).touch()
    time.sleep(5)
    raise OSError(28, "No space left on device")
models.download_models = download""")
    awake(box, run, "while its model is downloading")
    same(run.wait(20), 0, "exit code")
    asleep(box, run, "after the download failed")
    same(box.calls("venv-python"), [], "calls of the model")


for sig in (signal.SIGKILL, signal.SIGTERM, signal.SIGSEGV):
    @case("awake", f"ended-by-{sig.name.lower()}", args=(sig,))
    def ended(box: Box, sig):
        "A pass that is killed or crashes lets go of this Mac at once."
        draft(box)
        run = start(box)
        awake(box, run, "before it ends")
        end_process(run.pid, sig)   # only the pass itself: what it started has to notice
        same(run.wait(10), -sig, "exit code")
        asleep(box, run, f"after {sig.name}")


for name, step, code in (("in-a-lecture", "find_audio", 0), ("between-lectures", "rests", 1)):
    @case("awake", f"breaks-{name}", args=(step, code))
    def breaks(box: Box, step, code):
        "An error nobody expected skips the lecture, or ends the run. Either way this Mac is let go of."
        draft(box, "2026-11-03 09.00 First"), draft(box, "2026-11-04 09.00 Second")
        broken = f"real, asked = t.{step}, []\ndef step(*a, **k):\n    asked.append(1)\n    if len(asked) > 1: raise MemoryError\n    return real(*a, **k)\nt.{step} = step"
        run = start(box, code=broken, sleep=1)
        awake(box, run, "during the first lecture")
        same(run.wait(30), code, "exit code")
        asleep(box, run, "after the error")


@case("awake", "unplugged")
def unplugged(box: Box):
    "Unplugged in the middle of a lecture this Mac may sleep, and back on power it is kept awake again."
    draft(box)
    run = start(box)
    awake(box, run, "on power")
    box.plan("pmset", {"ac": False})
    asleep(box, run, "on battery")
    same(run.poll(), None, "exit code: the lecture goes on")
    box.plan("pmset", {"ac": True})
    awake(box, run, "on power again")


@case("awake", "night-over")
def night_over(box: Box):
    "When the night ends in the middle of a lecture, this Mac may sleep."
    draft(box)
    morning = box.root / "morning"
    run = start(box, code=f"from pathlib import Path\nt.in_night_window = lambda: not Path({str(morning)!r}).exists()")
    awake(box, run, "at night")
    morning.touch()
    asleep(box, run, "in the morning")
    same(run.poll(), None, "exit code: the lecture goes on")


@case("awake", "hangs")
def hangs(box: Box):
    "A run by hand has no morning to end it, so a lecture that never finishes stops keeping this Mac awake."
    draft(box)
    hours_later = box.root / "hours later"
    run = start(box, "--force", env=DAY, code=f"""from pathlib import Path
import time
clock, later = time.monotonic, Path({str(hours_later)!r})
time.monotonic = lambda: clock() + 5 * 3600 * later.exists()""")
    awake(box, run, "at first")
    hours_later.touch()
    asleep(box, run, "after the limit")
    same(run.poll(), None, "exit code: the lecture goes on")


@case("awake", "slept-through")
def slept_through(box: Box):
    "A lecture that was interrupted by a day's sleep keeps this Mac awake again the next night: the limit counts only the time it was up."
    draft(box)
    next_night = box.root / "next night"
    run = start(box, code=f"""from pathlib import Path
import time
clock, later = time.time, Path({str(next_night)!r})
time.time = lambda: clock() + 23 * 3600 * later.exists()""")
    awake(box, run, "the first night")
    box.plan("pmset", {"ac": False})
    asleep(box, run, "unplugged")
    next_night.touch()
    box.plan("pmset", {"ac": True})
    awake(box, run, "the next night")


for name, step, asks, args, then in (
        ("while-it-works", "upgrade", True, (), "accurate"),
        ("during-the-notes", "notes_pass", True, (), "accurate"),
        ("for-a-cloud-client", "upgrade_cloud", True, (), "accurate"),
        ("still-being-made", "upgrade", False, (), "draft"),
        ("past-the-limit", "upgrade", True, ("--limit", "1"), "draft"),
        ("past-the-limit-during-the-notes", "notes_pass", True, ("--limit", "1"), "draft")):
    @case("awake", f"late-draft-{name}", args=(step, asks, args, then))
    def late_draft(box: Box, step, asks, args, then):
        "Both passes start at 1:30. What the draft pass finishes while the accurate one runs is done in the same run, and does not wait a night. A draft it has not finished is left alone."
        said = [turn(0, 2, "We define limits.")]
        first, late = draft(box, "2026-11-03 09.00 First", turns=said), draft(box, "2026-11-04 09.00 Second", turns=said)
        late.rename(late.with_suffix(".later"))
        with Cloud(box, ["We defined limits."]) if step == "upgrade_cloud" else contextlib.nullcontext():
            run = box.python(f"""import transcribe_meetings as t
real, late = t.{step}, Path({str(late)!r})
def step(*a, **k):
    if not late.exists():
        late.with_suffix(".later").rename(late)
        if {asks}: t.kick_accurate_pass()
    return real(*a, **k)
t.{step} = step
sys.argv[0] = "transcribe_meetings.py"
sys.exit(t.main())""", "--nightly", *args, env=QUICK)
        same([load_json(j)["status"] for j in (first, late)], ["accurate", then], "the lectures")
        same(kept(run), 2 if step == "notes_pass" and then == "accurate" else 1, "times this Mac was kept awake")


for name, env, args, order in (
        ("by-night", QUICK, (), "draft note note draft note note note note"),
        ("by-day", {**QUICK, **DAY}, (), "note note note note"),
        ("with-a-limit", QUICK, ("--limit", "1"), "draft note note note note")):
    @case("awake", f"late-draft-before-more-notes-{name}", args=(env, args, order))
    def before_more_notes(box: Box, env, args, order):
        "A draft that is finished while study notes are written comes before the next note, and never waits for four of them. By day it waits for the night, and does not bring more notes. A run with a limit does not start over, so it writes all its notes."
        first, late = draft(box, "2026-11-03 09.00 First"), draft(box, "2026-11-04 09.00 Second")
        late.rename(late.with_suffix(".later"))
        did = box.python(f"""import transcribe_meetings as t
real, late, did = t.upgrade, Path({str(late)!r}), []
def upgrade(*a):
    did.append("draft")
    return real(*a)
def note(limit):
    did.append("note")
    if did.count("note") == 2:
        late.with_suffix(".later").rename(late)
        t.kick_accurate_pass()
    return 1
t.upgrade, t.notes_pass = upgrade, note
sys.argv[0] = "transcribe_meetings.py"
t.main()
out(" ".join(did))""", "--nightly", *args, env=env)
        same(did, order, "what was done, in this order")


for name, env, ac, args, holds in (
        ("by-hand-by-day", DAY, True, ("--force",), True),
        ("by-hand-on-battery", DAY, False, ("--force",), False),
        ("by-day", DAY, True, (), False),
        ("on-battery", {}, False, (), False)):
    @case("awake", f"when-{name}", args=(env, ac, args, holds))
    def gate(box: Box, env, ac, args, holds):
        "This Mac is kept awake on power only, and by day only for a run that was asked for."
        draft(box)
        box.plan("pmset", {"ac": ac})
        same(kept(night(box, *args, env=env)), int(holds), "times it was kept awake")


@case("awake", "nothing-to-do")
def nothing(box: Box):
    "Without a draft, or with one whose recording is gone, this Mac is left alone."
    draft(box, sound=False)
    same((kept(night(box)), load_json(box.transcripts / f"Calculus/{STEM}.json")["status"]), (0, "draft"), "times it was kept awake, and the draft")


@case("awake", "gpu-host")
def gpu_host(box: Box):
    "While a GPU host does the work this Mac may sleep, also at night."
    remote.draft(box)
    run = box.pipeline("--nightly", env={**remote.ENV, **NIGHT})
    same((remote.state(box), kept(run)), (remote.SENT, 0), "the lecture, and times it was kept awake")


for name, env, holds in (("by-night", {}, True), ("by-day", DAY, False)):
    @case("awake", f"cloud-client-{name}", args=(env, holds))
    def cloud(box: Box, env, holds):
        "For a cloud client this Mac prepares and sends the sound itself. At night it is kept awake for that, by day it is left alone."
        j = draft(box, turns=[turn(0, 2, "We define limits.")])
        with Cloud(box, ["We defined limits."]):
            run = night(box, env=env)
        same((load_json(j)["status"], kept(run)), ("accurate", int(holds)), "the lecture, and times it was kept awake")


def inbox(box: Box, accurate: str, **env):
    """One run of the draft pass over a new recording."""
    tone(box.inbox / "2026-11-04 14.10 Calculus.m4a", 2)
    run = box.pipeline(env={"MODEL_FAST": "v2", "MODEL_ACCURATE": accurate, "SETTLE_SECONDS": "0", "CLASSIFIER": "off", "NOTES": "0", **env})
    same(box.files(box.inbox), [], "still in the Inbox")
    return run


@case("awake", "overnight-draft")
def overnight_draft(box: Box):
    "An overnight draft keeps this Mac awake too, and three minutes longer when the accurate pass comes next."
    run = inbox(box, "cohere2", TRANSCRIBE_WHEN="overnight", **AT_NIGHT)
    expect("this Mac may sleep again: the pass is done, and the next one has 180 s to start" in run.stdout, "it was not let go of")
    box.until("the handover was not noted", lambda: len(box.calls("caffeinate")) == 2)
    first, then = box.calls("caffeinate")
    same((first["argv"][:3], then["argv"]), (["-i", "-s", "-w"], ["-i", "-s", "-t", "180"]), "how caffeinate was started")
    expect(first["group"] != then["group"], "launchd would end the handover with the draft: both are in one process group")


@case("awake", "overnight-draft-with-fast-drafts-only")
def fast_drafts_only(box: Box):
    "With Fast drafts only the accurate pass has no hours, which only its own agent says. Nothing comes next, so this Mac may sleep right after the draft."
    for agent, hours in (("", AT_NIGHT), (".nightly", DAY)):
        (box.agents / f"com.{os.environ['USER']}.meeting-transcriber{agent}.plist").write_bytes(plistlib.dumps({"EnvironmentVariables": hours}))
    run = inbox(box, "cohere2", TRANSCRIBE_WHEN="overnight", **AT_NIGHT)
    expect("this Mac may sleep again: the pass is done\n" in run.stdout, f"a handover to nothing: {run.stdout[-300:]}")


@case("awake", "overnight-draft-then-cloud")
def overnight_draft_then_cloud(box: Box):
    "The accurate model is off, but a cloud client does the accurate pass: this Mac stays awake for it as well."
    with Cloud(box, []):
        inbox(box, "off", TRANSCRIBE_WHEN="overnight", **AT_NIGHT)
    box.until("no handover", lambda: ["-i", "-s", "-t", "180"] in [c["argv"] for c in box.calls("caffeinate")])


@case("awake", "overnight-draft-beside-a-broken-import")
def beside_a_broken_import(box: Box):
    "A text import that keeps failing keeps neither this Mac awake once the recordings are done, nor the accurate pass from starting."
    text = box.write("meetings/Inbox/Week 1.txt", "")
    box.json("meetings/Inbox/Week 1.lectern-import.json", {"title": "Week 1", "source": "auto", "transcript": str(text), "summary": None, "extras": []})
    tone(box.inbox / "2026-11-04 14.10 Calculus.m4a", 2)
    run = box.start([RUN.python, PIPELINE], env={**QUICK, "TRANSCRIBE_WHEN": "overnight", "MODEL_FAST": "v2", "MODEL_ACCURATE": "cohere2", "SETTLE_SECONDS": "0"})
    box.until("this Mac was not let go of", lambda: "this Mac may sleep again: the pass is done, and the next one" in run.said.read_text(), 30)
    same([c["argv"][0] for c in box.calls("launchctl")], ["kickstart"], "how the accurate pass was asked for")
    same([c["argv"][2] for c in box.calls("caffeinate")], ["-w", "-t"], "how caffeinate was started")


@case("awake", "overnight-draft-only")
def overnight_draft_only(box: Box):
    "With the accurate pass off nothing comes next, so this Mac may sleep right after the draft."
    run = inbox(box, "off", TRANSCRIBE_WHEN="overnight", **AT_NIGHT)
    same((kept(run), "this Mac may sleep again: the pass is done" in run.stdout), (1, True), "times it was kept awake, and whether it was let go")
    expect("-t" not in [a for c in box.calls("caffeinate") for a in c["argv"]], "a handover, though nothing comes next")


@case("awake", "draft-by-day")
def draft_by_day(box: Box):
    "A draft that is made soon after the class takes a minute, and leaves the Mac's sleep alone."
    same((kept(inbox(box, "cohere2", TRANSCRIBE_WHEN="soon")), box.calls("caffeinate")), (0, []), "times it was kept awake")


@case("awake", "starts-at-the-wake")
def starts_at_the_wake(box: Box):
    "Both agents also start at 1:30, when Set up… wakes this Mac: launchd's interval stands still while it sleeps. An agent from an older Lectern gets that too, and keeps its settings."
    agents = [box.agents / f"com.{os.environ['USER']}.meeting-transcriber{n}.plist" for n in ("", ".nightly")]
    same(box.app("--selftest-agents").stdout, "written\n", "a first install")
    made = [plistlib.loads(a.read_bytes()) for a in agents]
    same([(a["StartInterval"], a["StartCalendarInterval"]) for a in made], [(600, {"Hour": 1, "Minute": 30}), (1800, {"Hour": 1, "Minute": 30})], "when they start")
    old = {k: v for k, v in made[1].items() if k != "StartCalendarInterval"}
    old["EnvironmentVariables"]["NIGHT_END"] = "5"
    agents[1].write_bytes(plistlib.dumps(old))
    box.app("--selftest-agents")
    new = plistlib.loads(agents[1].read_bytes())
    same((new["StartCalendarInterval"], new["EnvironmentVariables"]["NIGHT_END"]), ({"Hour": 1, "Minute": 30}, "5"), "the older agent")
    before = agents[1].stat().st_ino
    box.app("--selftest-agents")
    same(agents[1].stat().st_ino, before, "the file, when nothing changed")

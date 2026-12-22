"""Whether this Mac stays awake while a pass works at night, and only then. `held` asks macOS itself."""
import fcntl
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


def start(box: Box, *args, env=None, code: str = "", sleep: float = 60):
    """A run of the night agent with a model that takes its time, and the real caffeinate."""
    box.plan("caffeinate", {"real": True})
    box.plan("venv-python", {"sleep": sleep})
    how = [PIPELINE] if not code else ["-c", f"import sys\nsys.path.insert(0, {str(PIPELINE.parent)!r})\nimport transcribe_meetings as t\n"
                                             f"sys.argv[0] = 'transcribe_meetings.py'\n{code}\nsys.exit(t.main())"]
    run = box.start([RUN.python, *how, "--nightly", *args], env={**QUICK, **(env or {})})
    box.until("the model was not started", lambda: box.calls("venv-python"))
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


@case("awake", "breaks-between-lectures")
def breaks(box: Box):
    "An error nobody expected ends the run, and this Mac is let go of."
    draft(box, "2026-11-03 09.00 First"), draft(box, "2026-11-04 09.00 Second")
    find = "real, asked = t.find_audio, []\ndef find(*a, **k):\n    asked.append(1)\n    if len(asked) > 1: raise MemoryError\n    return real(*a, **k)\nt.find_audio = find"
    run = start(box, code=find, sleep=1)
    awake(box, run, "during the first lecture")
    same(run.wait(30), 1, "exit code")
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


@case("awake", "waits-for-the-draft-pass")
def waits_for_drafts(box: Box):
    "Both passes start at 1:30. The accurate one does last night's draft, waits for the draft pass, and does what that made too, all in one go."
    last_night, today = draft(box, "2026-11-03 09.00 First"), "2026-11-04 09.00 Second"
    lock = open(box.caches / "meeting-transcriber.lock", "w")
    fcntl.flock(lock, fcntl.LOCK_EX)   # as the draft pass does from its start to its end
    run = start(box, sleep=0, code="t.DRAFT_WAIT = 0.1")
    box.until("last night's draft was not done", lambda: load_json(last_night)["status"] == "accurate")
    new = draft(box, today)
    time.sleep(1)
    same((load_json(new)["status"], held(run.pid)), ("draft", KEEPS), "while the draft pass works: its new draft, and what macOS holds")
    lock.close()
    same((run.wait(30), load_json(new)["status"]), (0, "accurate"), "exit code and the new draft")
    asleep(box, run, "after the run")


@case("awake", "draft-pass-hangs")
def draft_pass_hangs(box: Box):
    "A draft pass that never ends does not keep the accurate one waiting all night: it does what is there, and lets go of this Mac."
    draft(box)
    with open(box.caches / "meeting-transcriber.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        run = start(box, sleep=0, code="t.DRAFT_WAIT, t.DRAFT_PATIENCE = 0.1, 1")
        same(run.wait(30), 0, "exit code")
        asleep(box, run, "after the run")


@case("awake", "cloud-looks-again")
def cloud_looks_again(box: Box):
    "A draft that is made while a cloud client works on another one is sent in the same run."
    said = [turn(0, 2, "We define limits.")]
    draft(box, "2026-11-03 09.00 First", turns=said)
    j = draft(box, "2026-11-04 09.00 Second", turns=said)
    j.rename(j.with_suffix(".later"))
    with Cloud(box, ["We defined limits."]):
        box.python(f"""import transcribe_meetings as t
real, second = t.upgrade_cloud, Path({str(j)!r})
def send(j, audio):
    if not second.exists():
        second.with_suffix(".later").rename(second)
    return real(j, audio)
t.upgrade_cloud = send
sys.argv[0] = "transcribe_meetings.py"
sys.exit(t.main())""", "--nightly", env=QUICK)
    same(load_json(j)["status"], "accurate", "the lecture that came later")


@case("awake", "draft-pass-by-day")
def not_by_day(box: Box):
    "A run by hand by day does not wait for the draft pass."
    draft(box)
    with open(box.caches / "meeting-transcriber.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        night(box, "--force", env=DAY, timeout=30)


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
    night(box)
    same((box.calls("caffeinate"), load_json(box.transcripts / f"Calculus/{STEM}.json")["status"]), ([], "draft"), "calls and the draft")


@case("awake", "gpu-host")
def gpu_host(box: Box):
    "While a GPU host does the work this Mac may sleep, also at night."
    remote.draft(box)
    remote.night(box, env=NIGHT)
    same((remote.state(box), box.calls("caffeinate")), (remote.SENT, []), "the lecture, and times it was kept awake")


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
    inbox(box, "cohere2", TRANSCRIBE_WHEN="overnight", **AT_NIGHT)
    box.until("the handover was not noted", lambda: len(box.calls("caffeinate")) == 2)
    first, then = sorted(box.calls("caffeinate"), key=lambda c: c["argv"][2] == "-t")
    same((first["argv"][:3], then["argv"]), (["-i", "-s", "-w"], ["-i", "-s", "-t", "180"]), "how caffeinate was started")
    expect(first["group"] != then["group"], "launchd would end the handover with the draft: both are in one process group")


@case("awake", "overnight-draft-then-cloud")
def overnight_draft_then_cloud(box: Box):
    "The accurate model is off, but a cloud client does the accurate pass: this Mac stays awake for it as well."
    with Cloud(box, []):
        inbox(box, "off", TRANSCRIBE_WHEN="overnight", **AT_NIGHT)
    box.until("no handover", lambda: ["-i", "-s", "-t", "180"] in [c["argv"] for c in box.calls("caffeinate")])


@case("awake", "overnight-draft-beside-a-broken-import")
def beside_a_broken_import(box: Box):
    "A text import that keeps failing does not keep this Mac awake once the recordings are done."
    box.plan("caffeinate", {"real": True})
    text = box.write("meetings/Inbox/Week 1.txt", "")
    box.json("meetings/Inbox/Week 1.lectern-import.json", {"title": "Week 1", "source": "auto", "transcript": str(text), "summary": None, "extras": []})
    tone(box.inbox / "2026-11-04 14.10 Calculus.m4a", 2)
    run = box.start([RUN.python, PIPELINE], env={**QUICK, "TRANSCRIBE_WHEN": "overnight", "MODEL_FAST": "v2", "SETTLE_SECONDS": "0"})
    box.until("the recording was not done", lambda: "Calculus" in "".join(box.files(box.transcripts)), 30)
    asleep(box, run, "after the last recording")
    expect("keeping this Mac awake" in run.said.read_text(), "it was never held")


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

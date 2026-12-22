"""Whether this Mac stays awake while a pass works at night, and only then. `held` asks macOS itself."""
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
KEEPS = ["PreventSystemSleep", "PreventUserIdleSystemSleep"]   # also with the lid shut; from dozing off with it open


def held(pid: int) -> list[str]:
    """What macOS says is held for this process. PreventUserIdleDisplaySleep would be the display."""
    said = subprocess.run(["/usr/bin/pmset", "-g", "assertions"], capture_output=True, text=True).stdout
    found = re.findall(r"^ +pid \d+\(\w+\): \[\w+\] \S+ (\w+) named:.*\n(?:(?! +pid ).*\n)*?.*on behalf of Process ID (\d+)", said, re.M)
    return sorted(kind for kind, owner in found if int(owner) == pid)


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
    run = start(box, "--force", env=DAY, code="import time\nt.AWAKE_HOURS = 3 / 3600")
    awake(box, run, "at first")
    asleep(box, run, "after the limit")
    same(run.poll(), None, "exit code: the lecture goes on")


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
        night(box, *args, env=env)
        same(len(box.calls("caffeinate")), int(holds), "times it was kept awake")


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
            night(box, env=env)
        same((load_json(j)["status"], len(box.calls("caffeinate"))), ("accurate", int(holds)), "the lecture, and times it was kept awake")


def inbox(box: Box, accurate: str, **env) -> list[list[str]]:
    """One run of the draft pass over a new recording. Returns how caffeinate was called, without the process number."""
    tone(box.inbox / "2026-11-04 14.10 Calculus.m4a", 2)
    box.pipeline(env={"MODEL_FAST": "v2", "MODEL_ACCURATE": accurate, "SETTLE_SECONDS": "0", "CLASSIFIER": "off", "NOTES": "0", **env})
    same(box.files(box.inbox), [], "still in the Inbox")
    return [c["argv"][:3] + c["argv"][3:] * (c["argv"][2] == "-t") for c in box.calls("caffeinate")]


@case("awake", "overnight-draft")
def overnight_draft(box: Box):
    "An overnight draft keeps this Mac awake too, and three minutes longer when the accurate pass comes next."
    calls = inbox(box, "cohere2", TRANSCRIBE_WHEN="overnight", **{k: NIGHT[k] for k in ("NIGHT_START", "NIGHT_END")})
    box.until("the handover was not noted", lambda: len(box.calls("caffeinate")) == 2)
    same(sorted(c["argv"][2:3] for c in box.calls("caffeinate")), [["-t"], ["-w"]], "how caffeinate was started")
    expect(["-i", "-s", "-t", "180"] in [c["argv"] for c in box.calls("caffeinate")], f"no handover of 180 s: {calls}")


@case("awake", "overnight-draft-only")
def overnight_draft_only(box: Box):
    "With the accurate pass off nothing comes next, so this Mac may sleep right after the draft."
    same(inbox(box, "off", TRANSCRIBE_WHEN="overnight", **{k: NIGHT[k] for k in ("NIGHT_START", "NIGHT_END")}), [["-i", "-s", "-w"]], "how caffeinate was started")


@case("awake", "draft-by-day")
def draft_by_day(box: Box):
    "A draft that is made soon after the class takes a minute, and leaves the Mac's sleep alone."
    same(inbox(box, "cohere2", TRANSCRIBE_WHEN="soon"), [], "how caffeinate was started")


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

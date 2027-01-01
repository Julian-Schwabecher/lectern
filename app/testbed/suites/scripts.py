"""The shell scripts around the app (watchdog, installers, record-meeting, release), and what ships: the built app, the update feed and the docs site."""
from __future__ import annotations

import ast
import base64
import fcntl
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tarfile
import time
import xml.etree.ElementTree as ET
import zipfile
from collections import Counter
from datetime import datetime
from email.utils import parsedate_to_datetime
from hashlib import sha256
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlparse

from bed import APP, BUILT_APP, ENGINE, REAL_HOME, REPO, RUN, Box, Skip, case, checked, expect, ffmpeg, load_json, same, tone

DOCS = REPO / "docs"
SYSTEM_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"


def stub(box: Box, name: str, script: str = "", at: str = "stubs") -> Path:
    """A program of this case's own, found before the real one. Its arguments go into calls/stubs.log."""
    path = box.write(f"{at}/{name}", f'#!/bin/zsh -f\nprint -r -- "{name} $*" >> "$BED_CALLS/stubs.log"\n{script}\n')
    path.chmod(0o755)
    if at == "stubs" and str(path.parent) not in box.env["PATH"]:
        box.env["PATH"] = f"{path.parent}:{box.env['PATH']}"
    return path


def stub_calls(box: Box) -> list[str]:
    log = box.calls_dir / "stubs.log"
    return log.read_text().splitlines() if log.exists() else []


def copy_script(box: Box, name: str, swaps: dict[str, str] | None = None) -> Path:
    """One of the repo's scripts in a folder of the sandbox, because it writes next to itself. `swaps` replaces what cannot be stubbed."""
    text = (REPO / name).read_text()
    for old, new in (swaps or {}).items():
        same(text.count(old), 1, f"times {name} says {old}")
        text = text.replace(old, new)
    path = box.write(f"repo/{name}", text)
    path.chmod(0o755)
    return path


def snapshot(folder: Path) -> dict[str, bytes]:
    return {str(p.relative_to(folder)): p.read_bytes() for p in sorted(folder.rglob("*")) if p.is_file()}


# ---------------------------------------------------------------- watchdog

WATCHDOG = ENGINE / "watchdog.sh"
AGENT = "com.student.meeting-transcriber"
STATUS = "home/Library/Caches/meeting-transcriber.status"
STATE = "home/Library/Caches/meeting-transcriber-watchdog.state"
DRAFT_NOTE = "after 3 days: the accurate pass needs the Mac awake on power 01:00-07:00. If it had that, the log says what went wrong."
MODEL_NOTE = "after 3 days: the overnight model is not on this Mac yet. Open Lectern to see why."
UNLOADED = ("meeting-transcriber is not loaded. If Lectern's background items (they may be shown as python3) are off in System Settings → General → "
            "Login Items & Extensions, turn them on. Then quit Lectern and open it again.")
ASKS = ("macOS may be asking whether python3 (it may be shown as python3.12) may open iCloud Drive/Meetings. Look for that question, also behind other windows, "
        "and click Allow. If there is none, the folder is slow to open.")
HOUR = 3600


def ago(minutes: float, now: float | None = None) -> int:
    return int((now or time.time()) - minutes * 60)


def clock(t: float) -> str:
    return time.strftime("%b %d %H:%M", time.localtime(t))


def mac(box: Box, *, jobs: dict | None = None, status: tuple | None = (), age: float = 5, awake: float = 9 * 60,
        booted: float | None = None, now: float | None = None, installed: float = 9 * 60) -> None:
    """A Mac with Lectern on it, `installed` minutes ago. `jobs` is (PID, last exit) by agent, None for one launchd does not
    know. `status` is what the last fast pass wrote `age` minutes ago. `awake` is minutes since it woke, `booted` one that
    has not slept yet."""
    box.env.update(USER="student", TZ=os.environ.get("TZ"))
    jobs = {"": ("-", 0), ".nightly": ("-", 0), **(jobs or {})}
    rows = ["PID\tStatus\tLabel", "812\t0\tcom.apple.Finder"]
    for name, job in jobs.items():
        label = name if name.startswith("com.") else AGENT + name
        os.utime(box.write(f"home/Library/LaunchAgents/{label}.plist", ""), (ago(installed, now),) * 2)
        rows += [f"{job[0]}\t{job[1]}\t{label}"] if job else []
    box.plan("launchctl", {"list": "\n".join(rows) + "\n"})
    woke, boot = (0, ago(booted, now)) if booted is not None else (ago(awake, now), ago(9999, now))
    stub(box, "sysctl", f'[[ $2 == kern.waketime ]] && print "{{ sec = {woke}, usec = 81 }} Mon" || print "{{ sec = {boot}, usec = 9 }} Mon"')
    if status is not None:
        path = box.write(STATUS, "\n".join(["# transcribe_meetings.py, read by watchdog.sh", *status]) + "\n")
        os.utime(path, (ago(age, now),) * 2)


def watch(box: Box, *args, **kw) -> list[str]:
    """One check, started the way launchd and the app start it: without Homebrew, which it has to outlive."""
    env = {"PATH": box.env["PATH"].replace(":/opt/homebrew/bin:/usr/local/bin", ""), **kw.pop("env", {})}
    done = box.run(["/bin/zsh", "-f", WATCHDOG, *args], env=env, **kw)
    same(done.stderr, "", "errors from the watchdog")
    return done.stdout.splitlines()


def health(box: Box) -> list[str]:
    return watch(box, "--dry-run")


def notifications(box: Box) -> list[str]:
    calls = [c["argv"] for c in box.calls("osascript")]
    same([c[-2] for c in calls], ["Lectern needs a look"] * len(calls), "titles")
    return [c[-1] for c in calls]


def checks(box: Box, n: int) -> None:
    """The next n checks, as launchd starts them."""
    for _ in range(n):
        watch(box)


def later(box: Box, hours: float) -> None:
    """The same Mac some hours on, by moving what the watchdog wrote down into the past."""
    state = box.root / STATE
    state.write_text(re.sub(r"\d{9,}", lambda m: str(int(m[0]) - round(hours * HOUR)), state.read_text()))


AGENTS = {
    "loaded": ({}, ["All good."]),
    "running": ({"": ("4242", 0)}, ["All good."]),
    "not-loaded": ({"": None}, [UNLOADED]),
    "none-loaded": ({"": None, ".nightly": None}, [UNLOADED, "meeting-transcriber.nightly is not loaded."]),
    "failing": ({".nightly": ("-", 1)}, ["meeting-transcriber.nightly failed (exit 1)."]),
    "failing-and-running-again": ({"": ("4242", 2)}, ["meeting-transcriber failed (exit 2)."]),
    "cannot-start": ({"": ("-", 78), ".nightly": ("-", 78)},
                     ["meeting-transcriber cannot start (exit 78).", "meeting-transcriber.nightly cannot start (exit 78)."]),
    "refused-access": ({"": ("-", 77)}, ["meeting-transcriber was refused access (exit 77; Full Disk Access?)."]),
    "killed": ({"": ("-", -9)}, ["meeting-transcriber was killed (signal 9)."]),
    "phone-importers": ({"com.student.voicememo-import": ("-", 3), "com.student.voicememo-sync": None},
                        ["voicememo-import failed (exit 3).", "voicememo-sync is not loaded."]),
}


def agents(box: Box, jobs: dict, want: list[str]):
    "Each installed agent that launchd does not know, or whose last run failed, is named with the reason."
    mac(box, jobs=jobs)
    same(health(box), want, "what is wrong")


for name, spec in AGENTS.items():
    case("watchdog", f"agent-{name}", args=spec)(agents)


# What the fast pass wrote, how the Mac was, and what is wrong. {n} is the time n minutes ago.
LATE = {
    "inbox-just-under": ({"status": ["inbox {124} Physics.m4a"]}, ["All good."]),
    "inbox-one": ({"status": ["inbox {186} Eng Math/2026-11-04 14.10 Calculus.m4a", "inbox {30} new.m4a"]},
                  ["1 recording has waited in Meetings/Inbox since {186}."]),
    "inbox-many": ({"status": ["inbox {200} b.m4a", "inbox {900} a.m4a", "inbox {300} c.m4a"]},
                   ["3 recordings have waited in Meetings/Inbox since {900}."]),
    "inbox-judged-at-the-last-run": ({"status": ["inbox {190} a.m4a"], "age": 180},
                                     ["The transcriber hasn't finished a run since {180}."]),
    "draft-one": ({"status": ["draft {5760} 3000 Calculus/a.json", "draft {4000} 3000 Calculus/b.json"]},
                  [f"1 lecture is still a fast draft {DRAFT_NOTE}"]),
    "draft-many": ({"status": ["draft {5760} 3000 a.json", "draft {4330} 120 b.json"]},
                   [f"2 lectures are still fast drafts {DRAFT_NOTE}"]),
    "draft-too-short-to-matter": ({"status": ["draft {5760} 119 Voice memo 3000.json"]}, ["All good."]),
    "draft-with-the-accurate-pass-off": ({"status": ["draft {5760} 3000 a.json", "accurate off"]}, ["All good."]),
    "draft-with-a-cloud-client": ({"status": ["draft {5760} 3000 a.json", "accurate on Deepgram (nova-3)"]},
                                  ["1 lecture is still a fast draft after 3 days: Deepgram (nova-3) has not done the accurate pass. "
                                   "Run it by hand in Lectern to see why."]),
    "draft-without-the-overnight-model": ({"status": ["draft {5760} 3000 a.json", "accurate waits"]},
                                          [f"1 lecture is still a fast draft {MODEL_NOTE}"]),
    "stale": ({"age": 65}, ["The transcriber hasn't finished a run since {65}."]),
    "stale-just-under": ({"age": 55}, ["All good."]),
    "stale-while-asleep": ({"age": 700, "awake": 50}, ["All good."]),
    "stale-while-switched-off": ({"age": 700, "booted": 50}, ["All good."]),
    "stale-never-slept": ({"age": 700, "booted": 90}, ["The transcriber hasn't finished a run since {700}."]),
    "stale-while-transcribing": ({"age": 90, "jobs": {"": ("4242", 0)}}, ["All good."]),
    "never-ran": ({"status": None}, ["The transcriber has never written ~/Library/Caches/meeting-transcriber.status."]),
    "never-ran-on-a-new-mac": ({"status": None, "installed": 55}, ["All good."]),
    "blocked": ({"status": ["blocked The speech model is not on this Mac yet, so recordings wait in the Inbox.", "inbox {30} a.m4a"]},
                ["The speech model is not on this Mac yet, so recordings wait in the Inbox."]),
}


def late(box: Box, given: dict, want: list[str]):
    "Recordings that wait too long, drafts that stay drafts and a fast pass that stopped are reported, and nothing before its time."
    now = time.time()

    def filled(lines: list[str], show) -> list[str]:
        return [re.sub(r"\{(\d+)\}", lambda m: show(ago(int(m[1]), now)), line) for line in lines]
    if given.get("status"):
        given = {**given, "status": filled(given["status"], str)}
    mac(box, now=now, **given)
    same(health(box), filled(want, clock), "what is wrong")


for name, spec in LATE.items():
    case("watchdog", name, args=spec)(late)


@case("watchdog", "draft-for-a-gpu-machine")
def gpu_draft(box: Box):
    "A GPU machine has the overnight model itself, so nothing is said about one on this Mac."
    mac(box, status=[f"draft {ago(5760)} 3000 a.json", "accurate waits"])
    nightly = box.home / f"Library/LaunchAgents/{AGENT}.nightly.plist"
    nightly.write_bytes(plistlib.dumps({"EnvironmentVariables": {"ACCURATE_HOST": "me@gpu"}}))
    same(health(box), [f"1 lecture is still a fast draft {DRAFT_NOTE}"], "what is wrong")


@case("watchdog", "quiet-when-healthy")
def quiet(box: Box):
    "A check that finds nothing says nothing, in the log or as a notification."
    mac(box)
    same((watch(box), watch(box), notifications(box)), ([], [], []), "log lines and notifications")


@case("watchdog", "second-check-notifies")
def second_check(box: Box):
    "A problem is written down on the first check and notified on the second, once, with every problem in one message, causes first."
    waiting = ago(300)
    mac(box, status=(f"inbox {waiting} a.m4a", f"draft {ago(9000)} 900 a.json"), jobs={"": ("-", 78), ".nightly": None})
    problems = ["meeting-transcriber cannot start (exit 78).", UNLOADED.replace("transcriber", "transcriber.nightly", 1),
                f"1 recording has waited in Meetings/Inbox since {clock(waiting)}.", f"1 lecture is still a fast draft {DRAFT_NOTE}"]
    same([line[20:] for line in watch(box)], [f"watchdog: seen, will notify if still there next check: {p}" for p in problems], "the first check's log")
    same(notifications(box), [], "notifications after one check")
    same([line[20:] for line in watch(box)], ["watchdog: notify: " + " ".join(problems)], "the second check's log")
    same(watch(box), [], "the third check's log")
    same(notifications(box), [" ".join(problems)], "notifications after three checks")


@case("watchdog", "repeats")
def repeats(box: Box):
    "The same problem is repeated after 6 hours, a late draft only after a day."
    mac(box, status=(f"draft {ago(9000)} 900 a.json",), jobs={"": ("-", 1)})
    failed, draft = "meeting-transcriber failed (exit 1).", f"1 lecture is still a fast draft {DRAFT_NOTE}"
    watch(box), watch(box)
    for hours in (5.9, 0.2, 5.9, 0.2, 12):
        later(box, hours)
        watch(box)
    same(notifications(box), [f"{failed} {draft}", failed, failed, f"{failed} {draft}"], "notifications over a day")


@case("watchdog", "recovery")
def recovery(box: Box):
    "A problem that went away is written down as cleared, and one that comes back has to be seen twice again."
    mac(box, jobs={"": None})
    watch(box), watch(box)
    mac(box)
    same([line[20:] for line in watch(box)], [f"watchdog: cleared: agent:{AGENT}"], "the log after the repair")
    mac(box, jobs={"": None})
    watch(box)
    same(len(notifications(box)), 1, "notifications before the second check")
    watch(box)
    same(notifications(box), [UNLOADED] * 2, "notifications")


@case("watchdog", "dry-run-leaves-no-trace")
def dry_run(box: Box):
    "Looking (Today does it all day) neither notifies nor counts as a check."
    mac(box, jobs={"": None})
    watch(box)
    before = snapshot(box.home)
    same((health(box), health(box)), ([UNLOADED],) * 2, "what is wrong")
    same((snapshot(box.home) == before, notifications(box)), (True, []), "home folder unchanged, and notifications")


@case("watchdog", "fresh-mac")
def fresh_mac(box: Box):
    "Before the agents and the caches folder exist, there is nothing to be wrong yet, and a check still works."
    mac(box, status=None, awake=20)
    shutil.rmtree(box.home / "Library")
    same((health(box), watch(box), notifications(box)), (["All good."], [], []), "report, log and notifications")


@case("watchdog", "damaged-state")
def damaged_state(box: Box):
    "Notes cut off by a full disk do not silence it."
    mac(box, jobs={"": None})
    box.write(STATE, f"inbox\t{ago(90)}\t0\nagent:{AGENT}\t{str(ago(30))[:5]}")
    watch(box), watch(box)
    same(notifications(box), [UNLOADED], "notifications")


def aged(box: Box, name: str, minutes: float) -> Path:
    """A fast draft in Transcripts that has been there for a while."""
    path = box.json(f"meetings/Transcripts/{name}", {"status": "draft", "engine": "cohere", "duration": 3000, "turns": [], "source": "gone.m4a"})
    os.utime(path, (ago(minutes),) * 2)
    return path


def waited(box: Box, hours: float) -> int:
    """As if the recording in the Inbox had come in that much earlier. A file's arrival time cannot be set. Returns when that was."""
    path, back = box.root / STATUS, round(hours * HOUR)
    path.write_text(re.sub(r"(?m)^inbox (\d+)", lambda m: f"inbox {int(m[1]) - back}", path.read_text()))
    return next((int(line.split()[1]) for line in path.read_text().splitlines() if line.startswith("inbox ")), 0)


@case("watchdog", "reads-the-pipelines-status")
def with_pipeline(box: Box):
    "What a real fast pass leaves waiting and still in draft is what the watchdog reports, with the reason."
    mac(box, status=None)
    box.env.pop("CACHES_DIR")   # on a real Mac both use ~/Library/Caches
    aged(box, "Calculus/2026-11-04 14.10 Calculus.json", 4 * 24 * 60)
    tone(box.inbox / "Eng Math" / "Week 3 (2 people).m4a")
    box.plan("pmset", {"ac": False})
    for note in (MODEL_NOTE, DRAFT_NOTE):
        box.pipeline(env={"TRANSCRIBE_WHEN": "plugged"})
        came = waited(box, 3)
        same(health(box), [f"1 recording has waited in Meetings/Inbox since {clock(came)}.", f"1 lecture is still a fast draft {note}"],
             "what is wrong")
        box.put_overnight_models()


# ---------------------------------------------------------------- the transcriber's agents, as the app loads them


def launchd(box: Box) -> None:
    """A launchd that knows which agents are loaded: a file for each. `refuse` says how many more times it loads none."""
    box.env.update(LECTERN_TEST_LAUNCHCTL=str(stub(box, "launchctl", """
at=$HOME/loaded; mkdir -p $at
case $1 in
  print) [[ -e $at/${2:t} ]] || exit 113 ;;
  bootout) [[ -e $at/${2:t} ]] || exit 3; rm $at/${2:t} ;;
  bootstrap)
    left=$(cat $HOME/refuse 2>/dev/null)
    if (( left > 0 )); then print $(( left - 1 )) > $HOME/refuse; exit 5; fi
    touch $at/${3:t:r} ;;
esac
exit 0""")))


def app_agents(box: Box, *args) -> list[str]:
    """What the app has launchd do when it opens (and, with "setup", at the end of Set up…): "print", "bootstrap nightly"."""
    log = box.calls_dir / "stubs.log"
    log.unlink(missing_ok=True)
    box.app("--selftest-agents", *args)
    return [line.split()[1] + (" nightly" if ".nightly" in line else "") for line in stub_calls(box)]


@case("install", "agents-left-alone")
def agents_left_alone(box: Box):
    "Agents that are loaded and unchanged are not loaded again, neither when Lectern opens nor by Set up…: that would end the run macOS is asking about."
    launchd(box)
    same(app_agents(box), ["bootout", "bootstrap", "bootout nightly", "bootstrap nightly"], "a first install")
    before = {p.name: p.stat().st_ino for p in box.agents.iterdir()}
    same(app_agents(box, "setup"), ["print", "print nightly"] * 2, "opened again, and Set up… with the same answers")
    same({p.name: p.stat().st_ino for p in box.agents.iterdir()}, before, "their files")


@case("install", "agents-loaded-again")
def agents_loaded_again(box: Box):
    "An agent that is not loaded any more is loaded when Lectern opens. When macOS refuses, that is asked once each time."
    launchd(box)
    app_agents(box)
    loaded = box.home / "loaded"
    fast = next(p for p in loaded.iterdir() if not p.name.endswith(".nightly"))
    fast.unlink()
    same(app_agents(box), ["print", "bootstrap", "print nightly"], "opened again")
    expect(fast.exists(), "the agent is still not loaded")
    fast.unlink()
    box.write("home/refuse", "99")
    for _ in range(2):
        same(app_agents(box), ["print", "bootstrap", "print nightly"], "opened again while macOS refuses")
    expect(not fast.exists(), "it was loaded all the same, so this checks nothing")


@case("install", "agents-turned-off")
def agents_turned_off(box: Box):
    "An agent that somebody turned off in Login Items stays off when Lectern opens, also when an update changes it, and is loaded once it is on again."
    launchd(box)
    app_agents(box)
    plist = next(p for p in box.agents.iterdir() if p.name.endswith("transcriber.plist"))
    off, loaded = box.home / "off", box.home / "loaded" / plist.stem
    off.mkdir()
    (off / plist.stem).touch()
    box.env["LECTERN_TEST_TURNED_OFF"] = str(off)
    loaded.unlink()   # as macOS does
    same(app_agents(box), ["print", "print nightly"], "opened again")
    old = plistlib.loads(plist.read_bytes())
    old["StartCalendarInterval"] = {"Hour": 5}
    plist.write_bytes(plistlib.dumps(old))
    same(app_agents(box, "setup"), ["bootout", "print nightly", "print", "bootout", "print nightly"], "changed, and Set up…")
    expect(not loaded.exists(), "it was loaded all the same")
    expect(plistlib.loads(plist.read_bytes())["StartCalendarInterval"] != {"Hour": 5}, "its file is not up to date")
    (off / plist.stem).unlink()
    same(app_agents(box), ["print", "bootstrap", "print nightly"], "turned on again")


@case("install", "agents-second-try")
def agents_second_try(box: Box):
    "A changed agent whose old run takes a moment to end is loaded at the second try, and there is no third."
    launchd(box)
    app_agents(box)
    plist = next(p for p in box.agents.iterdir() if p.name.endswith("transcriber.plist"))
    for refusals, there in ((1, True), (9, False)):
        old = plistlib.loads(plist.read_bytes())
        old["StartCalendarInterval"] = {"Hour": 5}
        plist.write_bytes(plistlib.dumps(old))
        box.write("home/refuse", str(refusals))
        same(app_agents(box), ["bootout", "bootstrap", "bootstrap", "print nightly"], f"with {refusals} refusals")
        same((box.home / "loaded" / plist.stem).exists(), there, f"loaded after {refusals} refusals")


# ---------------------------------------------------------------- the watchdog's own agent


def agent_plist(program: Path, **knobs) -> dict:
    log = "Library/Logs/meeting-transcriber.log"
    return {"Label": f"{AGENT}.watchdog", "ProgramArguments": ["/bin/zsh", "-f", str(program)],
            "EnvironmentVariables": {"PATH": SYSTEM_PATH, "STUCK_MINUTES": "120", "STALE_MINUTES": "60", "DRAFT_DAYS": "3",
                                     "REPEAT_HOURS": "6", **knobs},
            "StartInterval": 1800, "RunAtLoad": True, "StandardOutPath": log, "StandardErrorPath": log}


def installed(box: Box) -> dict:
    path = box.home / f"Library/LaunchAgents/{AGENT}.watchdog.plist"
    box.run(["/usr/bin/plutil", "-lint", path])
    made = plistlib.loads(path.read_bytes())
    for key in ("StandardOutPath", "StandardErrorPath"):
        made[key] = str(Path(made[key]).relative_to(box.home))
    return made


@case("watchdog", "install")
def install_watchdog(box: Box):
    "--install writes the agent launchd needs (every 30 minutes, no Homebrew), loads it, and doing it again changes nothing."
    mac(box)
    stub(box, "launchctl", "[[ $1 == bootout ]] && exit 3; exit 0")
    said = watch(box, "--install")
    same(installed(box), agent_plist(WATCHDOG), "the agent")
    same(len(said), 1, "lines printed")
    expect(said[0].startswith(f"Installed {AGENT}.watchdog "), said[0])
    before = snapshot(box.home)
    watch(box, "--install")
    expect(snapshot(box.home) == before, "the second --install changed something")
    domain, plist = f"gui/{os.getuid()}", box.home / f"Library/LaunchAgents/{AGENT}.watchdog.plist"
    same(stub_calls(box), [f"launchctl bootout {domain}/{AGENT}.watchdog", f"launchctl bootstrap {domain} {plist}"] * 2, "launchctl calls")


@case("watchdog", "install-keeps-thresholds")
def install_keeps(box: Box):
    "A new Lectern keeps the thresholds chosen in Advanced settings…, and one given on the command line replaces only itself."
    mac(box)
    path = box.home / f"Library/LaunchAgents/{AGENT}.watchdog.plist"
    path.write_bytes(plistlib.dumps({"Label": f"{AGENT}.watchdog", "ProgramArguments": ["/bin/zsh", "/Old/Lectern.app/watchdog.sh"],
                                     "EnvironmentVariables": {"STUCK_MINUTES": "200", "STALE_MINUTES": "90", "DRAFT_DAYS": "5", "REPEAT_HOURS": "12"}}))
    watch(box, "--install")
    chosen = {"STUCK_MINUTES": "200", "STALE_MINUTES": "90", "DRAFT_DAYS": "5", "REPEAT_HOURS": "12"}
    same(installed(box), agent_plist(WATCHDOG, **chosen), "the agent")
    watch(box, "--install", env={"DRAFT_DAYS": "9"})
    same(installed(box), agent_plist(WATCHDOG, **{**chosen, "DRAFT_DAYS": "9"}), "the agent after DRAFT_DAYS=9")


@case("watchdog", "install-refused")
def install_refused(box: Box):
    "When launchd does not take the agent, --install fails and does not claim it worked."
    mac(box)
    box.plan("launchctl", {"exit": 5})
    same(watch(box, "--install", ok=False), [], "what it said")


@case("watchdog", "install-from-a-folder-with-an-ampersand", known="--install writes the folder into the plist unescaped, so an & in its name makes a broken agent")
def install_ampersand(box: Box):
    "The folder Lectern lies in may have any name."
    mac(box)
    script = shutil.copy(WATCHDOG, box.write("R&D/watchdog.sh", ""))
    box.run(["/bin/zsh", "-f", script, "--install"])
    with checked():
        same(installed(box), agent_plist(script), "the agent")


@case("watchdog", "dry-run-uses-the-chosen-thresholds")
def dry_run_thresholds(box: Box):
    "Today and the notifications judge by the same thresholds: the ones chosen in Advanced settings…."
    mac(box, status=(f"draft {ago(4 * 24 * 60)} 3000 a.json", f"inbox {ago(180)} a.m4a"))
    watch(box, "--install", env={"DRAFT_DAYS": "5", "STUCK_MINUTES": "200"})
    chosen = {k: v for k, v in installed(box)["EnvironmentVariables"].items() if k != "PATH"}
    same(watch(box, env=chosen), [], "the check launchd runs")
    same(health(box), ["All good."], "what Today shows")
    same(len(watch(box, "--dry-run", env={"DRAFT_DAYS": "3"})), 1, "problems with another threshold in the environment, which goes first")


@case("watchdog", "waiting-for-the-night-is-not-stuck")
def waiting_for_night(box: Box):
    "A recording that waits because the user chose to transcribe overnight is not a problem, until a whole night has gone by."
    mac(box, status=None)
    box.env.pop("CACHES_DIR")
    tone(box.inbox / "2026-11-04 10.10 Calculus.m4a")
    box.pipeline(env={"TRANSCRIBE_WHEN": "overnight", "NIGHT_START": "0", "NIGHT_END": "0"})
    waited(box, 3)
    same(health(box), ["All good."], "what is wrong")
    waited(box, 22)
    same(health(box), ["All good."], "what is wrong after a day, when the night may not be over")
    came = waited(box, 2)
    same(health(box), [f"1 recording has waited in Meetings/Inbox since {clock(came)}."], "what is wrong after a day and a night")


@case("watchdog", "hung-fast-pass")
def hung_pass(box: Box):
    "A fast pass that has been running since yesterday and finished nothing is reported."
    now = time.time()
    stuck = f"The transcriber is stuck: it has done nothing since {clock(ago(30 * 60, now))}. Restart the Mac to end that run."
    mac(box, age=30 * 60, awake=10, jobs={"": (4242, 0)}, now=now)
    checks(box, 20)
    same(health(box), ["All good."], "after a night in which the Mac woke up for minutes at a time")
    mac(box, age=30 * 60, awake=30, jobs={"": (4242, 0)}, now=now)   # half an hour at a time counts
    checks(box, 11)
    same(health(box), ["All good."], "after five and a half hours awake")
    checks(box, 1)
    same(health(box), [stuck], "after six hours")
    checks(box, 2)
    same(notifications(box), [stuck], "notifications")
    mac(box, age=30 * 60, awake=1, jobs={"": (611, 0)}, now=now)
    same(health(box), ["All good."], "a new run after the restart that was asked for")
    mac(box, age=30 * 60, awake=30, jobs={"": (4242, 0)}, now=now)
    job = box.write("home/Library/Caches/meeting-transcriber.job", "{}")
    same(health(box), ["All good."], "when it has got to the next step")
    checks(box, 13)
    expect(health(box) != ["All good."], "All good, six hours after that step")
    job.unlink()
    mac(box, status=None, awake=40 * 60, jobs={"": (4242, 0)})
    (box.root / STATUS).unlink()
    checks(box, 13)
    same(health(box), ["The transcriber is stuck: it has done nothing for 6 hours. Restart the Mac to end that run."], "a first run that never ended")
    mac(box)
    same(health(box), ["All good."], "when the run has ended")


@case("watchdog", "hung-accurate-pass")
def hung_night(box: Box):
    "An accurate pass that got nowhere for hours is reported, one that is at work or only started is not."
    now = time.time()
    mac(box, awake=40 * 60, jobs={".nightly": (4242, 0)}, now=now)
    for running, want in (("05:12:09", True), ("1-02:14:09", False)):
        stub(box, "ps", f"print '{running}'")
        same(health(box) == ["All good."], want, f"All good after {running}")
    job = box.write("home/Library/Caches/meeting-transcriber-nightly.job", "{}")
    same(health(box), ["All good."], "at work")
    os.utime(job, (ago(7 * 60, now),) * 2)
    stuck = f"The accurate pass is stuck: it has done nothing since {clock(ago(7 * 60, now))}. Restart the Mac to end that run."
    checks(box, 13)
    same(health(box), [stuck], "what is wrong")
    mac(box, awake=40 * 60)
    checks(box, 1)
    same(health(box), ["All good."], "when the run has ended")
    with open(box.write("home/Library/Caches/meeting-transcriber-nightly.lock", ""), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)   # as Run now has it, which launchd knows nothing of
        checks(box, 13)
        same(health(box), [stuck], "what is wrong with one that the app started")
    checks(box, 1)
    same(health(box), ["All good."], "when that one has ended")


@case("watchdog", "folder-question", args=("", ""))
@case("watchdog", "folder-question-at-night", args=("-nightly", ".nightly"))
def folder_question(box: Box, which: str, agent: str):
    "A run that has been opening the recordings folder for half a minute may wait for macOS's question. It is never called stuck, and a file that a killed run left says nothing."
    mark = box.write(f"home/Library/Caches/meeting-transcriber{which}.opening", "iCloud Drive/Meetings\n")
    mac(box, age=40, awake=40 * 60, jobs={agent: (4242, 0)})
    stub(box, "ps", "print '1-02:14:09'")   # for a day already, which is too long for an accurate pass that is at work
    os.utime(mark, (ago(3 * 60),) * 2)
    if not which:
        same(health(box), ["All good."], "with the file of a run that was killed")
    with open(mark) as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        os.utime(mark, (time.time() - 10,) * 2)
        same(health(box), ["All good."], "after ten seconds")
        os.utime(mark, (time.time() - 40,) * 2)
        same(health(box), [ASKS], "after forty seconds")
        os.utime(mark, (ago(9 * 60),) * 2)
        checks(box, 14)
        same((health(box), notifications(box)), ([ASKS], [ASKS]), "after seven hours, and the notifications by then")
    stub(box, "ps", "print '00:12:09'")
    same(health(box), ["All good."], "after the answer")


@case("watchdog", "unreachable-gpu-host")
def unreachable_host(box: Box):
    "While the GPU machine cannot be reached the draft stays as it was, and after 3 days the watchdog says so."
    mac(box, status=None)
    box.env.pop("CACHES_DIR")
    stub(box, "ssh", "print -u2 'ssh: connect to host gpu port 22: Operation timed out'; exit 255")
    tone(box.meetings / "Processed/gone.m4a")
    draft = aged(box, "Calculus/2026-11-04 14.10 Calculus.json", 4 * 24 * 60)
    said = box.pipeline("--nightly", "--force", env={"ACCURATE_HOST": "gpu"}).stdout
    expect("gpu unreachable, drafts wait for it" in said, said)
    same(load_json(draft)["status"], "draft", "what the transcript is")
    box.pipeline(env={"ACCURATE_HOST": "gpu"})
    same(health(box), [f"1 lecture is still a fast draft {DRAFT_NOTE}"], "what is wrong")


@case("watchdog", "lock-left-behind")
def lock_left(box: Box):
    "The lock file of a run that was killed does not keep the next run from finishing."
    mac(box, age=600)
    box.env.pop("CACHES_DIR")
    for name in ("meeting-transcriber.lock", "meeting-transcriber-nightly.lock"):
        box.write(f"home/Library/Caches/{name}", "4242")
    expect(health(box) != ["All good."], "the fast pass has not run for ten hours and nothing is wrong")
    box.pipeline()
    same(health(box), ["All good."], "what is wrong after a run")


# ---------------------------------------------------------------- installers


@case("install", "scripts-parse")
def scripts_parse(box: Box):
    "Every script in the repo is valid for the shell its first line names, and can be started."
    listed = subprocess.run(["/usr/bin/git", "-C", REPO, "ls-files", "-z"], capture_output=True, text=True, check=True).stdout
    checked, wrong = [], []
    for name in filter(None, listed.split("\0")):
        path = REPO / name
        first = path.read_bytes()[:40].split(b"\n")[0].decode(errors="replace") if path.is_file() else ""
        shell = re.match(r"#!\s*(/bin/(?:zsh|bash|sh))\b", first)
        if not shell and not name.endswith(".sh"):
            continue
        checked.append(name)
        if not shell or not os.access(path, os.X_OK):
            wrong.append(f"{name} cannot be started")
        elif (done := box.run([shell[1], "-n", path], ok=None)).returncode or done.stderr:
            wrong.append(done.stderr.strip())
    same(wrong, [], "scripts with an error")
    expect({"install.sh", "engine/watchdog.sh", "engine/record-meeting", "app/build.sh"} <= set(checked), f"only looked at {checked}")


def installer(box: Box, *, agents: str = "", build: str = "", app: str = "") -> list:
    """install.sh with stand-ins for the parts that build. Building "installs" an app that notes how it is started."""
    box.env["USER"] = "student"
    script = copy_script(box, "install.sh")
    stub(box, "install-agents.sh", agents, at="repo/engine")
    stub(box, "Lectern", app, at="built")
    stub(box, "build.sh", build or f"mkdir -p ~/Applications/Lectern.app/Contents/MacOS; cp {box.root}/built/Lectern ~/Applications/Lectern.app/Contents/MacOS/",
         at="repo/app")
    return ["/bin/zsh", script]


@case("install", "first-time")
def first_time(box: Box):
    "The first install builds FluidAudio, then the app to start at login, and does not make up choices."
    said = box.run(installer(box)).stdout
    same(stub_calls(box), ["install-agents.sh ", "build.sh --login"], "steps")
    expect("Lectern is installed." in said and "Recordings:" not in said, said)
    same([f for f in box.files(box.home) if not f.startswith("Applications/")], [], "other files in the home folder")


@case("install", "again-keeps-settings")
def again(box: Box):
    "Installing again applies the choices already saved, leaves their file alone, and says where recordings go."
    saved = box.json("home/Library/Application Support/Lectern/setup.json", {"completed": True, "fastModel": "v2", "save": "folder", "meetingsDir": "~/Lectures"})
    before = saved.read_bytes()
    command = installer(box)
    (box.home / "Library/LaunchAgents" / f"{AGENT}.plist").write_bytes(
        plistlib.dumps({"Label": AGENT, "EnvironmentVariables": {"MEETINGS_DIR": "/Users/student/My Lectures"}}))
    for _ in range(2):
        said = box.run(command).stdout
        expect("  Recordings: /Users/student/My Lectures/Inbox   Log:" in said, said)
    same(stub_calls(box), ["install-agents.sh ", "build.sh --login", "Lectern --apply-setup"] * 2, "steps")
    same(saved.read_bytes(), before, "setup.json")


@case("install", "settings-from-before-the-rename")
def old_settings(box: Box):
    "Choices saved when the app was called MeetingRecorder are still applied."
    box.json("home/Library/Application Support/MeetingRecorder/setup.json", {"completed": True})
    box.run(installer(box))
    same(stub_calls(box)[2:], ["Lectern --apply-setup"], "steps after the build")


@case("install", "settings-cannot-be-applied")
def not_applied(box: Box):
    "If the saved choices cannot be applied, the app is still installed and the user is told where to set them."
    box.json("home/Library/Application Support/Lectern/setup.json", {"completed": True})
    done = box.run(installer(box, app="exit 1"))
    expect("open Set up… in the app" in done.stderr and "Lectern is installed." in done.stdout, done.stderr + done.stdout)


@case("install", "app-not-built")
def app_not_built(box: Box):
    "When the app cannot be installed, for example during a recording, install.sh fails, says how to go on, and claims nothing."
    done = box.run(installer(box, build="exit 1"), ok=False)
    same((done.stdout, done.stderr), ("", "The app was built but not installed (see above). Run app/build.sh --login when it can be.\n"), "what it said")


@case("install", "tools-not-built")
def tools_not_built(box: Box):
    "Without FluidAudio no app is built, because it could not transcribe."
    same((box.run(installer(box, agents="exit 1"), ok=False).stdout, stub_calls(box)), ("", ["install-agents.sh "]), "output and steps")


# install-agents.sh: FluidAudio from a local git repository instead of GitHub, "built" by a stand-in for swift.

SERVE_SOURCE = "Sources/FluidAudioCLI/Commands/ASR/Cohere/CohereTranscribeCommand.swift"
SERVE = 'let serve = arguments[0] == "--serve"'
CLI = "repo/vendor/FluidAudio/.build/release/fluidaudiocli"


def git(box: Box, folder: Path, *args) -> str:
    return box.run(["/usr/bin/git", "-C", folder, "-c", "user.name=t", "-c", "user.email=t@example.com", *args]).stdout.strip()


def release_upstream(box: Box, models: str) -> None:
    """A FluidAudio on the "internet" that knows these models. The file Lectern patches is rebuilt from the patch itself."""
    source: list[str] = []
    for line in (ENGINE / "patches/fluidaudio-cohere-serve.patch").read_text().splitlines():
        if hunk := re.match(r"@@ -(\d+)", line):
            source += ["//"] * (int(hunk[1]) - 1 - len(source))
        elif source and not line.startswith("+"):
            source.append(line[1:])
    upstream = box.root / "upstream"
    box.write(f"upstream/{SERVE_SOURCE}", "\n".join(source) + "\n")
    box.write("upstream/models", models + "\n")
    if not (upstream / ".git").exists():
        git(box, upstream, "init", "-q", "-b", "main")
    git(box, upstream, "add", "-A")
    git(box, upstream, "commit", "-q", "-m", models)
    box.write("home/.gitconfig", f'[url "file://{upstream}"]\n\tinsteadOf = https://github.com/FluidInference/FluidAudio\n')


def tools_installer(box: Box, swift: str = "") -> list:
    box.env["LECTERN_ARCH"] = "arm64"   # an Intel Mac has no use for FluidAudio
    script = copy_script(box, "engine/install-agents.sh")
    box.write("repo/engine/patches/fluidaudio-cohere-serve.patch", (ENGINE / "patches/fluidaudio-cohere-serve.patch").read_text())
    stub(box, "swift", swift or "mkdir -p .build/release; print -r -- \"#!/bin/zsh -f\nprint 'models: $(<models)'\" > .build/release/fluidaudiocli; chmod +x .build/release/fluidaudiocli")
    return ["/bin/zsh", script]


@case("install", "tools-first-time")
def tools_first(box: Box):
    "FluidAudio is fetched, given the --serve the live draft needs, and built once. A second run needs no internet and builds nothing."
    release_upstream(box, "2.0-nano")
    command = tools_installer(box)
    box.run(command)
    same(box.run([box.root / CLI]).stdout, "models: 2.0-nano\n", "the program that was built")
    source = (box.root / "repo/vendor/FluidAudio" / SERVE_SOURCE).read_text()
    same(source.count(SERVE), 1, "times --serve was added")
    shutil.rmtree(box.root / "upstream")
    same(box.run(command).stderr, "", "warnings from the second run")
    same(stub_calls(box), ["swift build -c release --product fluidaudiocli"], "builds")


@case("install", "tools-built-without-serve")
def tools_old_build(box: Box):
    "A FluidAudio that was built before the live draft needed --serve gets it and is built again."
    release_upstream(box, "2.0-nano")
    command = tools_installer(box, "mkdir -p .build/release; print -r -- \"#!/bin/zsh -f\nprint 'models: 2.0-nano, serve: $(grep -c -- --serve " + SERVE_SOURCE + ")'\" > .build/release/fluidaudiocli; chmod +x .build/release/fluidaudiocli")
    git(box, box.root, "clone", "-q", "https://github.com/FluidInference/FluidAudio", "repo/vendor/FluidAudio")
    box.run([box.root / "stubs/swift", "build"], cwd=box.root / "repo/vendor/FluidAudio")
    same(box.run([box.root / CLI]).stdout, "models: 2.0-nano, serve: 0\n", "the program from before")
    box.run(command)
    expect(not box.run([box.root / CLI]).stdout.endswith(" 0\n"), "the program is still the one without --serve")


def builder(box: Box) -> list:
    """app/build.sh in the sandbox, with stand-ins for the compiler and for codesign."""
    repo = box.root / "repo"
    script = copy_script(box, "app/build.sh")
    copy_script(box, "app/sign.sh")
    shutil.copytree(APP / "icon", repo / "app/icon")
    shutil.copy(APP / "Info.plist", repo / "app")
    (repo / "engine").mkdir(exist_ok=True)
    for part in from_repo():
        shutil.copy(ENGINE / part.name, repo / "engine")
    (repo / "app/build/sparkle-2.11.0/Sparkle.framework").mkdir(parents=True)
    stub(box, "swiftc", 'touch "${@[$(( ${@[(i)-o]} + 1 ))]}"')
    stub(box, "codesign")
    return ["/bin/zsh", script]


@case("install", "tools-built-by-build-sh")
def tools_by_build(box: Box):
    "build.sh gives the speech tool the --serve the draft needs too, when it is the one that has to build it."
    release_upstream(box, "2.0-nano")
    tools_installer(box, "mkdir -p .build/release; grep -c -- --serve " + SERVE_SOURCE + " > .build/release/fluidaudiocli; chmod +x .build/release/fluidaudiocli")
    git(box, box.root, "clone", "-q", "https://github.com/FluidInference/FluidAudio", "repo/vendor/FluidAudio")
    box.run([*builder(box), "--build-only"], env={"LECTERN_ARCH": "arm64"})
    expect(int((box.root / "repo/app/build/Lectern.app/Contents/MacOS/fluidaudiocli").read_text()) > 0, "the speech tool in the app is without --serve")


@case("install", "build-for-each-mac")
def build_each(box: Box):
    "The two versions are built side by side, each for its own processor and with its own update feed, and only the one for Apple Silicon has FluidAudio."
    command, repo = builder(box), box.root / "repo"
    box.write("repo/engine/intel_engine.py", "# speech on an Intel Mac\n")
    box.write(CLI, "the speech tool").chmod(0o755)
    made = {}
    for arch, folder in (("arm64", "app/build"), ("x86_64", "app/build/intel")):
        box.run([*command, "--build-only"], env={"LECTERN_ARCH": arch})
        made[arch] = repo / folder / "Lectern.app/Contents"
        targets = [re.search(r" -target (\S+) .* -o \S+/(\w+)|-o \S+/(\w+)", c)[1] for c in stub_calls(box) if c.startswith("swiftc ")]
        same(targets, [f"{arch}-apple-macos14.0"] * 3, f"what Lectern, embed and pdftext are compiled for, for {arch}")
        (box.calls_dir / "stubs.log").unlink()
    files = {arch: box.files(contents) for arch, contents in made.items()}
    same(sorted(set(files["arm64"]) ^ set(files["x86_64"])), ["MacOS/fluidaudiocli"], "files that only one of them has")
    expect("Resources/Pipeline/intel_engine.py" in files["x86_64"], "the speech engine is missing")
    plists = {arch: plistlib.loads((contents / "Info.plist").read_bytes()) for arch, contents in made.items()}
    same({arch: p.pop("SUFeedURL") for arch, p in plists.items()}, {"arm64": UPDATES + "appcast.xml", "x86_64": UPDATES + "appcast-intel.xml"}, "update feeds")
    same(plists["x86_64"], plists["arm64"], "the rest of Info.plist")


@case("install", "build-on-an-intel-mac")
def build_on_intel(box: Box):
    "On an Intel Mac the version for Intel Macs is built without being asked for, and nothing is fetched or built for FluidAudio."
    release_upstream(box, "2.0-nano")
    agents = tools_installer(box)
    command = builder(box)
    box.env["LECTERN_ARCH"] = None
    stub(box, "uname", "print x86_64")
    expect("nothing to build" in box.run(agents).stdout, "install-agents.sh does not say that there is nothing to do")
    box.run([*command, "--build-only"])
    same(sorted(p.name for p in (box.root / "repo/app/build").iterdir()), ["intel", "sparkle-2.11.0"], "what was built")
    same(((box.root / "repo/vendor").exists(), [c for c in stub_calls(box) if c.startswith("swift ")]), (False, []), "FluidAudio")


@case("install", "build-for-the-other-mac")
def build_other(box: Box):
    "The version for the other kind of Mac is never installed here: it would replace a Lectern that works with one that does not start."
    command = builder(box)
    stub(box, "uname", "print arm64")
    for args in ([], ["--login"], ["--when-idle"]):
        expect("--build-only" in box.run([*command, *args], env={"LECTERN_ARCH": "x86_64"}, ok=False).stderr, "it does not say how to build it")
    expect("arm64 or x86_64" in box.run([*command, "--build-only"], env={"LECTERN_ARCH": "ppc"}, ok=False).stderr, "it does not say what it can build")
    same([c for c in stub_calls(box) if not c.startswith("uname")], [], "steps")


@case("install", "tools-update", known="install.sh cannot be run again once FluidAudio has a newer commit: the check for Cohere 2.0 never matches the real CLI's --help, so every rerun tries to update, and fetch --depth 1 plus merge --ff-only fails with unrelated histories")
def tools_update(box: Box):
    "A FluidAudio from before Cohere 2.0 is updated and rebuilt with --serve."
    release_upstream(box, "1.0")
    command = tools_installer(box)
    box.run(command)
    release_upstream(box, "2.0-nano")
    with checked():
        box.run(command)
    same(box.run([box.root / CLI]).stdout, "models: 2.0-nano\n", "the program after the update")
    same((box.root / "repo/vendor/FluidAudio" / SERVE_SOURCE).read_text().count(SERVE), 1, "times --serve was added")


@case("install", "tools-update-offline")
def tools_update_offline(box: Box):
    "Without internet the update fails and the older FluidAudio is still there and works."
    release_upstream(box, "1.0")
    command = tools_installer(box)
    box.run(command)
    shutil.rmtree(box.root / "upstream")
    expect("is ready" not in box.run(command, ok=False).stdout, "it says FluidAudio is ready")
    same(box.run([box.root / CLI]).stdout, "models: 1.0\n", "the older program")


@case("install", "tools-do-not-compile")
def tools_broken(box: Box):
    "When FluidAudio does not compile, the compiler's words are shown and nothing says it is ready."
    release_upstream(box, "2.0-nano")
    done = box.run(tools_installer(box, swift="print 'error: no such module CoreML'; exit 1"), ok=False)
    expect("error: no such module CoreML" in done.stderr and "is ready" not in done.stdout, done.stdout + done.stderr)
    same((box.root / CLI).exists(), False, "a program is there")


@case("install", "no-command-line-tools")
def no_compiler(box: Box):
    "Without Apple's Command Line Tools it says how to get them and downloads nothing."
    release_upstream(box, "2.0-nano")
    command = tools_installer(box)
    copy_script(box, "engine/install-agents.sh", {"/usr/bin/xcode-select -p >": f"{stub(box, 'xcode-select', 'exit 2')} -p >"})
    done = box.run(command, ok=False)
    expect("xcode-select --install" in done.stderr, done.stderr)
    same((box.root / "repo/vendor").exists(), False, "something was downloaded")


# install-runtime.sh and install-accurate.sh: a "web" folder instead of the internet, and small archives with the same insides.

FAKE_PYTHON = """#!/bin/zsh -f
root="${0:A:h:h}"
[[ -f "$root/lib/python3.12/os.py" ]] || { print -u2 "Fatal Python error: Failed to import encodings module"; exit 1 }
if [[ "$1 $2 $3" == "-m pip install" ]]; then   # the two wheels of sherpa-onnx, which share a folder
  into="${@[$(( ${@[(i)--target]} + 1 ))]}"
  for wheel in "${(@M)@:#*.whl}"; do
    /usr/bin/unzip -qo "$wheel" -d "$into" || exit 1
    [[ -e "$BED_CALLS/full" ]] && { print -u2 "ERROR: Could not install packages due to an OSError: No space left on device"; exit 1 }
  done
  exit 0
fi
if [[ "$1 $2" == "-c import sherpa_onnx"* ]]; then
  [[ -f "${PYTHONPATH:-$root/lib/python3.12/site-packages}/sherpa_onnx/lib/libonnxruntime.dylib" ]] || { print -u2 "ModuleNotFoundError: No module named 'sherpa_onnx'"; exit 1 }
fi
[[ "$1 $2" == "-m venv" ]] || exit 0
[[ "$4" == "--clear" ]] && rm -rf "$3"
mkdir -p "$3/bin" "$3/site"
[[ -L "$3/bin/python" && ! -e "$3/bin/python" ]] && { print -u2 "Error: [Errno 2] No such file or directory: '$3/bin/python'"; exit 1 }
print -r -- '#!/bin/zsh -f
PYTHONPATH="${0:A:h:h}/site" exec /usr/bin/python3 "$@"' > "$3/bin/python"
chmod +x "$3/bin/python"
[[ -e "$3/site/pip" ]] && exit 0   # as the real one: pip is there already, so it gets no program
mkdir "$3/site/pip"
[[ -e "$BED_CALLS/no-pip" ]] && { print -u2 "Error: ensurepip returned non-zero exit status 1."; exit 1 }
print -r -- '#!/bin/zsh -f
print -r -- "pip $*" >> "$BED_CALLS/stubs.log"
[[ "$2 $3" == "-q -c" && -s "$4" ]] || { print -u2 "ERROR: Could not open requirements file: $4"; exit 1 }
mkdir -p "${0:A:h:h}/site/mlx_audio/stt/models/$(<$BED_CALLS/mlx)" && touch "${0:A:h:h}/site/mlx_audio/__init__.py"
[[ -e "$BED_CALLS/full" ]] && { print -u2 "ERROR: Could not install packages due to an OSError: No space left on device"; exit 1 }
touch "${0:A:h:h}/site/"{mlx_lm,sentencepiece,soundfile}.py' > "$3/bin/pip"
chmod +x "$3/bin/pip"
"""
RUNTIME = ["bin/ffmpeg", "bin/ffprobe", "python/bin/python3", "python/lib/python3.12/os.py"]
SITE_PACKAGES = "python/lib/python3.12/site-packages"
SHERPA = [f"{SITE_PACKAGES}/{f}" for f in ("sherpa_onnx-2.0.4.dist-info/METADATA", "sherpa_onnx/__init__.py", "sherpa_onnx/lib/libonnxruntime.dylib",
                                           "sherpa_onnx_core-2.0.4.dist-info/METADATA")]
DOWNLOADS = {"cpython": [], "ffmpeg": RUNTIME[2:], "ffprobe": ["bin/ffmpeg", *RUNTIME[2:]]}   # each, and what is installed before it


def runtime(box: Box, script: str = "install-runtime.sh", uses: str = "Lectern", intel: bool = False, **env) -> list:
    """The installer with its pinned checksums changed to those of the small archives, and curl that copies from web/."""
    web, text = box.root / "web", (ENGINE / "install-runtime.sh").read_text()
    web.mkdir()
    pins = dict(re.findall(r'^  (\w+)="?([^"\n]+)"?$', re.search(r'\nif \[\[ -n "\$INTEL" \]\]; then\n(.*?)\nelse\n(.*?)\nfi\n', text, re.S)[1 if intel else 2], re.M))
    python = web / unquote(re.search(r'PY_URL="(.*)"', text)[1].rsplit("/", 1)[1].replace("$PY_ARCH", pins["PY_ARCH"]))
    box.write("make/python/lib/python3.12/os.py", "")
    box.write("make/python/bin/python3", FAKE_PYTHON).chmod(0o755)
    with tarfile.open(python, "w:gz") as tar:   # programs first, as in the real one
        tar.add(box.root / "make/python/bin", "python/bin")
        tar.add(box.root / "make/python/lib", "python/lib")
    swaps = {pins["PY_SHA"]: sha256(python.read_bytes()).hexdigest()}
    for tool in ("ffmpeg", "ffprobe"):
        inside = zipfile.ZipInfo(tool)
        inside.external_attr = 0o100755 << 16   # the real zip's ffmpeg can be started too
        with zipfile.ZipFile(web / f"{tool}.zip", "w") as z:
            z.writestr(inside, f"#!/bin/zsh -f\nprint '{tool} version 9.1'\n" + "# the rest of the program\n" * 50 + "exit 0\n")
        swaps[pins[f"{tool.upper()}_SHA"]] = sha256((web / f"{tool}.zip").read_bytes()).hexdigest()
    for name, files in {"SHERPA": SHERPA[:2], "SHERPA_CORE": SHERPA[2:]}.items():
        wheel = web / re.search(rf'^{name}_WHEEL="(.*)"', text, re.M)[1].replace("$SHERPA", "2.0.4")
        with zipfile.ZipFile(wheel, "w") as z:
            for file in files:
                z.writestr(file.removeprefix(f"{SITE_PACKAGES}/"), file)
        swaps[re.search(rf'^{name}_SHA="(\w+)"', text, re.M)[1]] = sha256(wheel.read_bytes()).hexdigest()
    copy_script(box, "engine/install-runtime.sh", swaps)
    stub(box, "curl", """dest="${@[$(( ${@[(i)-o]} + 1 ))]}" url="${@[-1]}" name="${${@[-1]:t}//\\%2B/+}"
[[ -f web/$name ]] || { print -u2 "curl: (6) Could not resolve host: ${${url#https://}%%/*}"; exit 6 }
cp "web/$name" "$dest\"""")
    box.write("calls/mlx", "cohere_asr_v2")
    box.env.update({"LECTERN_SUPPORT": None, "LECTERN_INTEL": "1" if intel else "0"})
    if script != "install-runtime.sh":
        copy_script(box, f"engine/{script}")
        copy_script(box, "engine/accurate-tools.txt")
    return ["/bin/zsh", box.root / "repo/engine" / script]


def have(box: Box, support: str = "Lectern") -> list[str]:
    """What is installed, without the downloads that are kept."""
    folder = box.home / "Library/Application Support" / support / "runtime"
    return [f for f in box.files(folder) if not f.startswith("cache/")] if folder.exists() else []


def downloads(box: Box) -> list[str]:
    return [line.split("/")[-1] for line in stub_calls(box) if line.startswith("curl ")]


def works(box: Box, *more: str) -> None:
    same(have(box), sorted([*RUNTIME, *more]), "what is installed")
    for program in RUNTIME[:3]:
        box.run([box.home / "Library/Application Support/Lectern/runtime" / program, "-version"])


@case("install", "runtime")
def runtime_first(box: Box):
    "Python and ffmpeg land in Lectern's own folder and nowhere else, and a second run downloads and changes nothing."
    command = runtime(box)
    box.run(command)
    works(box)
    same([f for f in box.files(box.home) if not f.startswith("Library/Application Support/Lectern/runtime/")], [], "files elsewhere")
    same(len(downloads(box)), 3, "downloads")
    before = snapshot(box.home)
    box.run(command)
    same((snapshot(box.home) == before, len(downloads(box))), (True, 3), "unchanged by a second run, and downloads")


def no_download(box: Box, part: str, damaged: bool):
    "A download that fails, or arrives damaged, installs nothing of that program and fails, and the next run puts it right."
    command = runtime(box)
    file = next(p for p in (box.root / "web").iterdir() if p.name.startswith(part))
    good = file.read_bytes()
    file.write_bytes(good + b"changed on the way") if damaged else file.unlink()   # it would still unpack
    done = box.run(command, ok=False)
    expect("Python and ffmpeg are in" not in done.stdout, done.stdout)
    same(have(box), DOWNLOADS[part], "what is installed")
    file.write_bytes(good)
    box.run(command)
    works(box)


for part in DOWNLOADS:
    for how in ("missing", "damaged"):
        case("install", f"runtime-{part}-{how}", args=(part, how == "damaged"))(no_download)


@case("install", "runtime-damaged-cache")
def damaged_cache(box: Box):
    "A download that was damaged after it was kept is fetched again, not unpacked."
    command = runtime(box)
    box.run(command)
    support = box.home / "Library/Application Support/Lectern/runtime"
    for kept in (support / "cache").glob("*.*"):
        if kept.is_file():
            kept.write_bytes(b"damaged")
    shutil.rmtree(support / "python")
    shutil.rmtree(support / "bin")
    box.run(command)
    works(box)


# The disk fills up while a download is unpacked: the program it runs, and what is only half there then.
HALF = {"python": ("tar", '/usr/bin/tar "$@"; rm -rf "${@[-1]}/python/lib"'),
        "ffmpeg": ("ditto", '/usr/bin/ditto "$@"; for f in "${@[-1]}"/*(.); do print "exit 1" > "$f"; done')}


def half_unpacked(box: Box, tool: str, script: str):
    "When the disk fills up while a download is unpacked, no half program is left in its place, and the next run unpacks it again."
    command = runtime(box)
    full = stub(box, tool, f'{script}; print -u2 "{tool}: Write failed: No space left on device"; exit 1')
    box.run(command, ok=False)
    same(have(box), DOWNLOADS["ffmpeg" if tool == "ditto" else "cpython"], "what is installed")
    full.unlink()
    box.run(command)
    works(box)


for part, how in HALF.items():
    case("install", f"runtime-{part}-half-unpacked", args=how)(half_unpacked)


@case("install", "runtime-ffmpeg-half-copied")
def half_ffmpeg(box: Box):
    "A copy that breaks off halfway leaves no half ffmpeg in its place for good: the next run puts a whole one there."
    command = runtime(box)
    cp = stub(box, "cp", 'if [[ "$2" != */runtime/bin/ffmpeg ]]; then exec /bin/cp "$@"; fi\n/bin/cp "$1" "$2"; print "exit 1" > "$2"; print -u2 "cp: $2: No space left on device"; exit 1')
    box.run(command, ok=None)   # it may put the file there without a copy, and then nothing breaks off
    cp.unlink()
    box.run(command)
    works(box)


@case("install", "runtime-before-the-rename")
def runtime_old_folder(box: Box):
    "A Mac that still has the MeetingRecorder folder gets the tools there, not in a second folder."
    old = box.write("home/Library/Application Support/MeetingRecorder/setup.json", "{}").parent
    box.run(runtime(box))
    same((have(box, "MeetingRecorder"), sorted(p.name for p in old.parent.iterdir())), (RUNTIME, ["MeetingRecorder"]), "installed files and folders")


@case("install", "runtime-intel")
def runtime_intel(box: Box):
    "An Intel Mac gets the Python and ffmpeg for its processor and sherpa-onnx in that Python, and a second run downloads and changes nothing."
    command = runtime(box, intel=True)
    box.env["LECTERN_INTEL"] = None
    stub(box, "uname", "print x86_64")
    box.run(command)
    works(box, *SHERPA)
    urls = [line.split()[-1] for line in stub_calls(box) if line.startswith("curl ")]
    same(["x86_64" in url or "/macos/amd64/" in url for url in urls], [True] * 5, f"downloads that are for an Intel Mac: {urls}")
    before = snapshot(box.home)
    box.run(command)
    same((snapshot(box.home) == before, len(downloads(box))), (True, 5), "unchanged by a second run, and downloads")


@case("install", "runtime-intel-gets-the-speech-engine")
def runtime_intel_later(box: Box):
    "A Python that is there without sherpa-onnx, or with another version of it, gets the right one, and nothing else is downloaded again."
    command = runtime(box, intel=True)
    box.run(command)
    site = box.home / "Library/Application Support/Lectern/runtime" / SITE_PACKAGES
    for old in ((), ("sherpa_onnx/old.py", "sherpa_onnx-2.0.3.dist-info/METADATA", "sherpa_onnx_core-2.0.3.dist-info/METADATA")):
        shutil.rmtree(site)
        site.mkdir()
        for file in old:
            box.write(str((site / file).relative_to(box.root)), "old")
        box.run(command)
        works(box, *SHERPA)
    same(len(downloads(box)), 5, "downloads")


for name, intel, other in (("apple-silicon", False, 0x07), ("intel", True, 0x0C)):
    @case("install", f"runtime-{name}-after-the-other", args=(intel, other))
    def runtime_other_mac(box: Box, intel, other):
        "Python and ffmpeg for the other kind of Mac, left by the other version of Lectern or a move to a new Mac, are replaced. Those for this one stay."
        command = runtime(box, intel=intel)
        box.run(command)
        first, folder = len(downloads(box)), box.home / "Library/Application Support/Lectern/runtime"
        tools = [folder / f for f in ("python/bin/python3", "bin/ffmpeg", "bin/ffprobe")]
        good = [f.read_bytes() for f in tools]
        for file in tools:
            file.write_bytes(bytes([0xCF, 0xFA, 0xED, 0xFE, other, 0, 0, 1]) + b"a program")
        box.run(command)
        works(box, *(SHERPA if intel else ()))
        same([f.read_bytes() for f in tools], good, "the programs")
        same(len(downloads(box)), first, "downloads: what was kept is used again")


@case("install", "runtime-waits-for-a-transcript")
def runtime_waits(box: Box):
    "The other version's Python is replaced only when its transcript is done, and never by a run that has it in use."
    command = runtime(box)
    box.run(command)
    folder = box.home / "Library/Application Support/Lectern/runtime"
    python, lock = folder / "python/bin/python3", box.caches / "meeting-transcriber.lock"
    good, other = python.read_bytes(), bytes([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0, 0, 1]) + b"a program"
    python.write_bytes(other)
    lock.parent.mkdir(parents=True, exist_ok=True)
    with lock.open("w") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        same((box.run(command, env={"DURING_A_RUN": "1"}, ok=False).returncode, python.read_bytes() == other), (1, True), "started by that transcript: the exit status, and whether Python stayed")
        waiting = box.start(command)
        end = time.monotonic() + 20
        while time.monotonic() < end and not (folder / "cache/unpack/python/bin/python3").exists():
            time.sleep(0.05)
        time.sleep(1.5)
        same((waiting.poll(), python.read_bytes() == other), (None, True), "during the transcript: the installer, and whether Python stayed")
    same((waiting.wait(timeout=20), python.read_bytes() == good), (0, True), "after it: the exit status, and whether Python was replaced")
    works(box)
    with lock.open("w") as free:
        fcntl.flock(free, fcntl.LOCK_EX | fcntl.LOCK_NB)   # raises if the installer kept it


def sherpa_breaks(box: Box, how: str):
    "Whatever stops the installation of sherpa-onnx, no half of it can be imported, Python and ffmpeg stay, and the next run puts it right."
    command = runtime(box, intel=True)
    wheel = next((box.root / "web").glob("sherpa_onnx_core-*"))
    good = wheel.read_bytes()
    if how == "missing":
        wheel.unlink()
    elif how == "damaged":
        wheel.write_bytes(good + b"changed on the way")
    elif how == "full-disk":
        box.write("calls/full", "")
    else:
        stub(box, "mv", 'if [[ "$2" == */site-packages/sherpa_onnx ]]; then kill -9 $PPID; exit 1; fi\nexec /bin/mv "$@"')
    done = box.run(command, ok=False)
    if how == "missing":
        same(done.returncode, 75, "exit status when the server does not answer")
    expect("Python and ffmpeg are in" not in done.stdout, done.stdout)
    same([f for f in have(box) if ".dist-info/" not in f], RUNTIME, "what is installed")
    wheel.write_bytes(good)
    for left in (box.calls_dir / "full", box.root / "stubs/mv"):
        left.unlink(missing_ok=True)
    box.run(command)
    works(box, *SHERPA)


for how in ("missing", "damaged", "full-disk", "stopped"):
    case("install", f"runtime-intel-speech-engine-{how}", args=(how,))(sherpa_breaks)


VENV = "Library/Application Support/Lectern/venv"
PIP = "pip install -q -c repo/engine/accurate-tools.txt mlx-audio soundfile sentencepiece mlx-lm"


def pip_calls(box: Box) -> list[str]:
    return [re.sub(r"\S*/repo/", "repo/", line) for line in stub_calls(box) if line.startswith("pip ")]


@case("install", "accurate")
def accurate(box: Box):
    "The accurate pass's tools go into Lectern's venv, made with Lectern's own Python. A second run finds them and installs nothing."
    command = runtime(box, "install-accurate.sh")
    box.run(command)
    works(box)
    kept = box.write(f"home/{VENV}/site/downloaded-before", "")
    expect(" done, " in box.run(command).stdout.splitlines()[-1], "it does not say done")
    expect(kept.exists(), "the venv was made again")
    same(pip_calls(box), [PIP], "pip calls")


@case("install", "accurate-exact-versions")
def accurate_exact(box: Box):
    "Every package comes in one exact version, on macOS 14 (Darwin 23) and on every later one: mlx has no newer one for macOS 14."
    lines = [line for line in (ENGINE / "accurate-tools.txt").read_text().splitlines() if line and not line.startswith("#")]
    form = re.compile(r'([\w-]+)==(\d+(?:\.\d+)+)(?:; platform_release (<|>=) "24")?')
    parts = [form.fullmatch(line) for line in lines]
    same([line for line, part in zip(lines, parts) if not part], [], "lines that are not one exact version")
    for new in (False, True):
        here = [(p[1].lower().replace("_", "-"), p[2]) for p in parts if p[3] in (None, ">=" if new else "<")]
        same([name for name, count in Counter(name for name, _ in here).items() if count > 1], [], "packages with two versions")
        versions = dict(here)
        same([versions.get(name) for name in ("mlx", "mlx-metal", "mlx-audio", "mlx-lm", "transformers")],
             ["0.33.0" if new else "0.32.5"] * 2 + ["0.6.12", "0.32.2", "5.17.0"], "what a new Mac gets")
        expect({"soundfile", "sentencepiece", "huggingface-hub", "tokenizers", "numpy"} <= set(versions), "a package without a version")


@case("install", "accurate-half-installed")
def accurate_half(box: Box):
    "When only some of the packages could be installed it fails, and the next launch starts over: pip takes a package of which half is there for a whole one."
    command = runtime(box, "install-accurate.sh")
    full = box.write("calls/full", "")
    same("done" in box.run(command, ok=False).stdout, False, "it says done")
    expect((box.home / VENV / ".installing").exists(), "half of the tools count as complete")
    half = box.write(f"home/{VENV}/site/numpy/half.txt", "")
    full.unlink()
    same(box.run(command).stdout.splitlines()[-1][-5:], " done", "the last line")
    same((half.exists(), (box.home / VENV / ".installing").exists()), (False, False), "the half package, and the mark that says incomplete")


@case("install", "accurate-upgrade-fails")
def accurate_upgrade_fails(box: Box):
    "Older tools that worked stay in use when their upgrade fails, and the next launch tries it again. A half-made install does not count as working."
    command, marker = runtime(box, "install-accurate.sh"), box.home / VENV / ".installing"
    box.write("calls/mlx", "cohere_asr")
    box.run(command, ok=False)
    expect(marker.exists(), "tools without the right model count as complete")
    marker.unlink()   # an earlier Lectern installed these, and left no mark
    full = box.write("calls/full", "")
    same((box.run(command, ok=False).returncode, marker.exists()), (75, False), "exit code, and the mark that says incomplete")
    full.unlink()
    box.write("calls/mlx", "cohere_asr_v2")
    same((box.run(command).stdout.splitlines()[-1][-5:], marker.exists()), (" done", False), "the next try")


@case("install", "accurate-part-missing")
def accurate_part_missing(box: Box):
    "When something beside mlx-audio is gone, the pass's tools are installed again, not taken for complete."
    command = runtime(box, "install-accurate.sh")
    box.run(command)
    for name in ("mlx_lm", "soundfile", "sentencepiece"):
        (box.home / VENV / f"site/{name}.py").unlink()
        same(box.run(command).stdout.splitlines()[-1][-5:], " done", f"the last line without {name}")
        expect((box.home / VENV / f"site/{name}.py").exists(), f"{name} is still missing")
    same(pip_calls(box), [PIP] * 4, "pip calls")


@case("install", "accurate-venv-half-made")
def half_venv(box: Box):
    "When making the venv is interrupted before pip is in it, or its Python was removed, the next launch makes it again."
    command = runtime(box, "install-accurate.sh")
    broken = box.write("calls/no-pip", "")
    box.run(command, ok=False)
    broken.unlink()
    same(box.run(command).stdout.splitlines()[-1][-5:], " done", "the last line")
    python = box.home / VENV / "bin/python"
    python.unlink()
    python.symlink_to(box.root / "homebrew/python3")   # which is gone
    same(box.run(command).stdout.splitlines()[-1][-5:], " done", "the last line without its Python")


@case("install", "accurate-too-old")
def accurate_old(box: Box):
    "An mlx-audio without Cohere Transcribe 2 is refused in words."
    command = runtime(box, "install-accurate.sh")
    box.write("calls/mlx", "cohere_asr")
    expect("mlx-audio is too old for Cohere Transcribe 2" in box.run(command, ok=False).stderr, "it does not say why")


@case("install", "accurate-without-python")
def accurate_no_python(box: Box):
    "Without Lectern's Python nothing else is attempted, least of all with the Python of this Mac."
    command = runtime(box, "install-accurate.sh")
    shutil.rmtree(box.root / "web")
    box.run(command, ok=False)
    same(((box.home / VENV).exists(), pip_calls(box)), (False, []), "a venv, and pip calls")


# record-meeting, with a stand-in for the microphone

RECORDER = """for last; do :; done
[[ "$last" == *.m4a ]] || { print -u2 "[AVFoundation indev @ 0x1] AVFoundation audio devices:\n[AVFoundation indev @ 0x1] [0] MacBook Pro Microphone"; exit 251 }
print -r -- "half" > "$last"
trap 'print -r -- "sound" > "$last"; exit 255' INT
print -r -- "$last" > "$BED_CALLS/recording"
while :; do sleep 0.05; done"""
ONE_SOUND = 'print -r -- "sound" > "${@[-1]}"; exit 255'
# A shell started in the background of another ignores Ctrl-C, and so would everything below it.
HEARS_CTRL_C = [sys.executable, "-c", "import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execv(sys.argv[1], sys.argv[1:])"]


def microphone(box: Box, ffmpeg: str = RECORDER, at: str = "stubs") -> None:
    """The stand-in, and a temporary folder inside the sandbox, because a recording that is lost stays there."""
    box.env.update(USER="student", TZ=os.environ.get("TZ"))
    stub(box, "ffmpeg", ffmpeg, at=at)
    stub(box, "mktemp", f"mkdir -p {box.root}/tmp; print {box.root}/tmp")


def record(box: Box, *args) -> tuple[str, list[str]]:
    """Start record-meeting and press Ctrl-C once it records. Returns the time in the name it chose, and what was in the Inbox by then."""
    job = box.start([*HEARS_CTRL_C, "/bin/zsh", ENGINE / "record-meeting", *args])
    part = Path(box.until("ffmpeg was not started", lambda: (box.calls_dir / "recording").exists() and (box.calls_dir / "recording").read_text().strip()))
    inbox = box.files(box.inbox)
    box.stop(job, signal.SIGINT)
    return part.name[:16], inbox


@case("install", "record-meeting")
def record_meeting(box: Box):
    "Ctrl-C ends the recording and puts it in the Inbox under the name that was given, from the chosen microphone."
    microphone(box)
    box.env["MIC"] = "2"
    at, _ = record(box, "Game night (5 people)")
    expect(abs((datetime.now() - datetime.strptime(at, "%Y-%m-%d %H.%M")).total_seconds()) < 180, f"the name says {at}")
    same(snapshot(box.inbox), {f"{at} Game night (5 people).m4a": b"sound\n"}, "in the Inbox")
    expect(any(c.startswith("ffmpeg ") and " -f avfoundation -i :2 " in c for c in stub_calls(box)), f"another microphone: {stub_calls(box)}")


for how, whom in (("window-closed", os.killpg), ("window-closed-on-the-script", os.kill)):
    @case("install", f"record-meeting-{how}", args=(whom,))
    def record_window_closed(box: Box, whom):
        "Closing the Terminal window ends the recording and saves it whole, and nothing goes on recording unseen."
        microphone(box)
        job = box.start([*HEARS_CTRL_C, "/bin/zsh", ENGINE / "record-meeting", "Calculus"])
        box.until("ffmpeg was not started", lambda: (box.calls_dir / "recording").exists())
        whom(job.pid, signal.SIGHUP)
        job.wait(10)
        same([(name[17:], sound) for name, sound in snapshot(box.inbox).items()], [("Calculus.m4a", b"sound\n")], "in the Inbox")


@case("install", "record-meeting-no-place")
def record_no_place(box: Box):
    "Two recordings in one minute both stay. When the Inbox cannot be written, the last line says where the recording is."
    microphone(box, ONE_SOUND)
    stub(box, "date", "print '2026-11-04 14.10'")
    for _ in range(2):
        box.run(["/bin/zsh", ENGINE / "record-meeting", "Calculus"])
    same(box.files(box.inbox), ["2026-11-04 14.10 Calculus (2).m4a", "2026-11-04 14.10 Calculus.m4a"], "in the Inbox")
    box.inbox.chmod(0o555)
    done = box.run(["/bin/zsh", ENGINE / "record-meeting", "Physics"], ok=False)
    path = Path(done.stderr.splitlines()[-1].partition("still in ")[2])
    expect(path.is_file() and path.read_text() == "sound\n", done.stderr)


@case("install", "record-meeting-disk-full")
def record_disk_full(box: Box):
    "When the disk fills up, what was recorded until then can be read, and the last lines say that the rest is missing."
    # The real ffmpeg with a sound in place of the microphone, and a limit on the size of a file in place of the disk's.
    microphone(box, f"""args=("$@"); args[1,${{args[(i)-i]}}+1]=()
trap '' XFSZ; ulimit -f 1000
exec {ffmpeg.exe} -hide_banner -loglevel error -f lavfi -i "sine=440:duration=600" $args""")
    done = box.run(["/bin/zsh", ENGINE / "record-meeting", "Calculus"])
    saved, = [box.inbox / f for f in box.files(box.inbox)]
    expect("broke off by itself" in done.stderr and "Saved to Inbox: " in done.stdout, done.stdout + done.stderr)
    ffmpeg("-i", saved, "-ar", "16000", box.root / "read.wav")
    seconds = (box.root / "read.wav").stat().st_size / 32000
    expect(saved.stat().st_size > 400_000 and seconds > 25, f"{seconds:.0f} s can be read of {saved.stat().st_size} bytes")


@case("install", "record-meeting-nothing-half-written")
def record_whole(box: Box):
    "While it records, the Inbox stays empty, so the transcriber cannot start on half a file."
    microphone(box)
    same(record(box, "Calculus")[1], [], "in the Inbox while it records")


@case("install", "record-meeting-breaks-off")
def record_breaks_off(box: Box):
    "When the recording ends with an error, for example because the microphone was unplugged, what was recorded is still saved."
    microphone(box, ONE_SOUND)
    done = box.run(["/bin/zsh", ENGINE / "record-meeting", "Calculus"], ok=None)
    same([(name[17:], sound) for name, sound in snapshot(box.inbox).items()], [("Calculus.m4a", b"sound\n")], "in the Inbox")
    expect(done.returncode == 0 and "Saved to Inbox: " in done.stdout, done.stdout + done.stderr)


@case("install", "record-meeting-chosen-microphone")
def record_chosen_microphone(box: Box):
    "MIC= picks the microphone; without it the first one is recorded."
    microphone(box, ONE_SOUND)
    for mic in (None, "2"):
        box.run(["/bin/zsh", ENGINE / "record-meeting"], ok=None, env={"MIC": mic})
    same([re.search(r" -i (\S+) ", call)[1] for call in stub_calls(box) if call.startswith("ffmpeg ")], [":0", ":2"], "the microphones")


@case("install", "record-meeting-no-microphone")
def record_nothing(box: Box):
    "When nothing could be recorded it fails and does not say it saved something."
    microphone(box, "print -u2 'Input/output error'; exit 251")
    done = box.run(["/bin/zsh", ENGINE / "record-meeting"], ok=False)
    expect("Saved" not in done.stdout, done.stdout)
    same(box.files(box.inbox), [], "in the Inbox")


@case("install", "record-meeting-list")
def record_list(box: Box):
    "--list prints the microphones and records nothing."
    microphone(box)
    same(box.run(["/bin/zsh", ENGINE / "record-meeting", "--list"], ok=None).stdout.splitlines(),
         ["[AVFoundation indev @ 0x1] AVFoundation audio devices:", "[AVFoundation indev @ 0x1] [0] MacBook Pro Microphone"], "the list")


@case("install", "record-meeting-with-lecterns-ffmpeg")
def record_private_ffmpeg(box: Box):
    "It works on a Mac without Homebrew, with the ffmpeg Lectern installed for itself."
    microphone(box, ONE_SOUND, at="home/Library/Application Support/Lectern/runtime/bin")
    done = box.run(["/bin/zsh", ENGINE / "record-meeting", "Calculus"], ok=None, env={"PATH": f"{box.root}/stubs:{SYSTEM_PATH}"})
    same(([f[17:] for f in box.files(box.inbox)], done.stderr), (["Calculus.m4a"], ""), "in the Inbox, and errors")


@case("install", "record-meeting-chosen-folder")
def record_chosen_folder(box: Box):
    "The recording goes to the folder chosen in Set up…, the one that is being transcribed."
    microphone(box, ONE_SOUND)
    (box.home / f"Library/LaunchAgents/{AGENT}.plist").write_bytes(
        plistlib.dumps({"Label": AGENT, "EnvironmentVariables": {"MEETINGS_DIR": str(box.meetings)}}))
    box.json("home/Library/Application Support/Lectern/setup.json", {"completed": True, "save": "folder", "meetingsDir": str(box.meetings)})
    box.run(["/bin/zsh", ENGINE / "record-meeting", "Calculus"], env={"MEETINGS_DIR": None})
    same([f[17:] for f in box.files(box.inbox)], ["Calculus.m4a"], "in the chosen folder's Inbox")


# ---------------------------------------------------------------- the built app

CONTENTS = BUILT_APP / "Contents"
BUNDLED = CONTENTS / "Resources/Pipeline"
NO_COMPILED = "__pycache__"   # a file that build.sh writes, so that Python can't make its folder there


def from_repo() -> list[Path]:
    """The files in the app that are copied from the repo."""
    return [p for p in sorted(BUNDLED.iterdir()) if p.name != NO_COMPILED]


HAS_SPEECH = (REPO / "vendor/FluidAudio").exists()   # build.sh puts fluidaudiocli in the app only then; GitHub's Macs do without
SITE = "https://lecternrecord.app/"
UPDATES = "https://julian-schwabecher.github.io/lectern/"   # the feeds keep their first address, GitHub sends it on to the site
CODE = "https://github.com/Julian-Schwabecher/lectern/"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def info() -> dict:
    return plistlib.loads((CONTENTS / "Info.plist").read_bytes())


def processor() -> str:
    """What the built app is for. On an Intel runner it is the version for Intel Macs."""
    return subprocess.run(["/usr/bin/lipo", "-archs", CONTENTS / "MacOS/Lectern"], capture_output=True, text=True, check=True).stdout.strip()


def feed(path: Path = DOCS / "appcast.xml") -> list[dict]:
    """The releases in the update feed, in its order."""
    releases = []
    for item in ET.parse(path).getroot().iter("item"):
        package = item.find("enclosure")
        releases.append({
            "title": item.findtext("title"), "version": item.findtext(SPARKLE + "shortVersionString"), "build": item.findtext(SPARKLE + "version"),
            "at": parsedate_to_datetime(item.findtext("pubDate")), "notes": item.findtext("description").strip(),
            "page": item.findtext(SPARKLE + "releaseNotesLink"), "all": item.findtext(SPARKLE + "fullReleaseNotesLink"),
            "url": package.get("url"), "length": package.get("length"), "signature": package.get(SPARKLE + "edSignature")})
    return releases


def numbers(version: str) -> list[int]:
    return [int(part) for part in version.split(".")]


def programs() -> list[Path]:
    """Every executable and library in the app."""
    magic = (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe")
    return [p for p in sorted(CONTENTS.rglob("*")) if p.is_file() and not p.is_symlink() and p.open("rb").read(4) in magic]


@case("package", "signature")
def signature(box: Box):
    "The app and everything inside it is signed and unchanged since; macOS refuses to open it otherwise."
    box.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", BUILT_APP])


@case("package", "runs-on-the-promised-macos")
def minimum_macos(box: Box):
    "Every program in the app runs on the Mac it is for and on the oldest macOS that Info.plist and the docs promise."
    promised = info()["LSMinimumSystemVersion"]
    wrong = []
    for program in programs():
        name = str(program.relative_to(CONTENTS))
        built = box.run(["/usr/bin/vtool", "-arch", processor(), "-show-build", program], ok=None).stdout
        needs = re.search(r"(?:minos|version) (\d+\.\d+)", built)
        if not needs or numbers(needs[1]) > numbers(promised):
            wrong.append(f"{name} needs {needs[1] if needs else 'another processor'}")
    same(wrong, [], f"programs that do not run on macOS {promised}")
    wanted = {"MacOS/Lectern", "MacOS/embed", "MacOS/pdftext", *(["MacOS/fluidaudiocli"] if HAS_SPEECH and processor() == "arm64" else [])}
    same(sorted(wanted - {str(p.relative_to(CONTENTS)) for p in programs()}), [], "programs the app does not have")
    for page in (REPO / "README.md", DOCS / "guide/sections/install.md", DOCS / "index.html"):
        expect(f"macOS {promised.split('.')[0]} or later" in page.read_text(), f"{page.name} promises another macOS")


@case("package", "info-plist")
def info_plist(box: Box):
    "The app says what it is, why it asks for the microphone, the calendar and the screen, and where its updates come from."
    made, source = info(), plistlib.loads((APP / "Info.plist").read_bytes())
    updates = UPDATES + {"arm64": "appcast.xml", "x86_64": "appcast-intel.xml"}[processor()]
    same(made, {**source, "SUFeedURL": updates}, "Info.plist")
    same(source["SUFeedURL"], UPDATES + "appcast.xml", "the update feed of the version for Apple Silicon")
    # Settings, permissions and Apple's provisioning profile hang on it.
    same(made["CFBundleIdentifier"], "com.julian.lectern", "the bundle ID")
    expect(f'let lecternBundleID = "{made["CFBundleIdentifier"]}"' in (APP / "bundle_id.swift").read_text(), "bundle_id.swift has another ID")
    for key in ("NSMicrophoneUsageDescription", "NSCalendarsFullAccessUsageDescription", "NSCalendarsUsageDescription",
                "NSScreenCaptureUsageDescription", "NSAudioCaptureUsageDescription"):
        expect(made.get(key, "").startswith("Lectern "), f"{key}: {made.get(key)}")
    same((made["SUFeedURL"], made["SUEnableAutomaticChecks"], len(base64.b64decode(made["SUPublicEDKey"], validate=True))),
         (updates, True, 32), "update feed, automatic checks, bytes in the public key")
    same((CONTENTS / "Resources" / f"{made['CFBundleIconFile']}.icns").read_bytes()[:4], b"icns", "the icon")
    expect(os.access(CONTENTS / "MacOS" / made["CFBundleExecutable"], os.X_OK), "the program Info.plist names")


@case("package", "version")
def version(box: Box):
    "The app's version is the newest one in the update feed, so an up-to-date Lectern does not offer itself an update."
    newest = feed()[-1]
    same((info()["CFBundleShortVersionString"], info()["CFBundleVersion"]), (newest["version"], newest["build"]), "version and build")


@case("package", "icloud-schema")
def icloud_schema(box: Box):
    "The schema for Apple has the record types of the link with their fields, and nothing that opens the public database."
    text = re.sub(r"//.*", "", (APP / "cloudkit-schema.ckdb").read_text())
    same(re.sub(r"RECORD TYPE \w+ \([^()]*\);", "", text).split(), ["DEFINE", "SCHEMA"], "what is not a record type")
    types = {name: dict(line.strip().split(None, 1) for line in body.split(",")) for name, body in re.findall(r"RECORD TYPE (\w+) \(([^()]*)\);", text)}
    same(types, {
        "Recording": {"schema": "INT64", "attempt": "INT64", "audio": "ASSET", "size": "INT64", "fileName": "ENCRYPTED STRING", "inboxFolder": "ENCRYPTED STRING",
                      "slot": "ENCRYPTED STRING", "marks": "ENCRYPTED STRING", "startedAt": "ENCRYPTED TIMESTAMP", "timeZone": "ENCRYPTED STRING", "duration": "ENCRYPTED DOUBLE"},
        "Result": {"attempt": "INT64", "state": "STRING", "transcript": "ASSET", "path": "ENCRYPTED STRING", "message": "ENCRYPTED STRING", "updatedAt": "TIMESTAMP", "mac": "STRING"},
        "Mac": {"name": "ENCRYPTED STRING", "seenAt": "TIMESTAMP"},
        "Timetable": {"schema": "INT64", "timetable": "ENCRYPTED STRING"}}, "record types")


@case("package", "pipeline-is-current")
def pipeline_files(box: Box):
    "The transcriber in the app is the one in this folder, and has every module and script it asks for."
    same((BUNDLED / NO_COMPILED).is_file(), True, "a file where Python would make its folder for compiled files")
    old = [p.name for p in from_repo() if p.read_bytes() != (ENGINE / p.name).read_bytes()]
    same(old, [], "files in the app that are not the repo's (build again?)")
    there, ours, wanted = {p.name for p in from_repo()}, {p.stem for p in ENGINE.glob("*.py")}, set()
    for module in BUNDLED.glob("*.py"):
        for node in ast.walk(ast.parse(module.read_text())):
            names = [a.name for a in node.names] if isinstance(node, ast.Import) else [node.module or ""] if isinstance(node, ast.ImportFrom) else []
            wanted |= {f"{name}.py" for name in names if name in ours}
        wanted |= set(re.findall(r'HERE / "([\w-]+\.\w+)"', module.read_text()))
    for script in BUNDLED.glob("*.sh"):
        wanted |= set(re.findall(r'"\$HERE/([\w-]+\.\w+)"', script.read_text()))
    swift = "\n".join(p.read_text() for p in APP.glob("*.swift"))
    wanted |= set(re.findall(r'pipelineDir\.appendingPathComponent\("([^"]+)"\)', swift))
    same(sorted(wanted - there), [], "files the app asks for and does not have")
    expect({"transcribe_meetings.py", "naming.py", "watchdog.sh", "install-runtime.sh", "models.json"} <= wanted, f"only looked for {sorted(wanted)}")
    same([n for n in wanted if n.endswith(".sh") and not os.access(BUNDLED / n, os.X_OK)], [], "scripts that cannot be started")


@case("package", "pipeline-starts")
def pipeline_starts(box: Box):
    "The transcriber in the app runs from there, without this folder."
    own = {"MODEL_CATALOG": None, "FLUIDAUDIO_BIN": None}
    box.run([RUN.python, BUNDLED / "transcribe_meetings.py", "--write-index"], env=own)
    same(load_json(box.transcripts / "index.json")["lectures"], [], "the index of no lectures")
    code = ("import importlib, sys; sys.path.insert(0, sys.argv[1]); m = {n: importlib.import_module(n) for n in sys.argv[2:]}; "
            "print(m['transcribe_meetings'].FLUIDAUDIO, m['models'].CATALOG_PATH, sep='\\n')")
    said = box.run([RUN.python, "-c", code, BUNDLED, *sorted(p.stem for p in BUNDLED.glob("*.py"))], env=own).stdout
    speech = CONTENTS / "MacOS/fluidaudiocli" if HAS_SPEECH else BUNDLED.parent / "vendor/FluidAudio/.build/release/fluidaudiocli"
    same(said.splitlines(), [str(speech), str(BUNDLED / "models.json")], "the speech models' program and the model list it uses")


@case("package", "icons")
def icons(box: Box):
    "Every colour the icon picker offers has its light and dark drawing, for older and for newer macOS."
    folder = CONTENTS / "Resources/Icons"
    colours = [line.split("\t")[0] for line in (folder / "palettes.tsv").read_text().splitlines() if line and not line.startswith("#")]
    expect(len(colours) > 5, f"colours: {colours}")
    want = [f"{style}/{colour}-{look}.png" for style in ("11", "26") for colour in colours for look in ("dark", "light")]
    same([f for f in box.files(folder) if f != "palettes.tsv"], sorted(want), "drawings")
    same([f for f in want if (folder / f).read_bytes()[:8] != b"\x89PNG\r\n\x1a\n"], [], "drawings that are not pictures")


@case("package", "no-builder-paths",
      known="fluidaudiocli holds one source path from the builder's home folder, with the user name (the author's full name is public in the repo anyway)"
      if HAS_SPEECH else "")
def no_home_paths(box: Box):
    "Nothing in the app says where on the builder's Mac it was made."
    found = {str(p.relative_to(CONTENTS)): sorted(set(re.findall(rb"/Users/" + REAL_HOME.name.encode() + rb"/[ -~]*", p.read_bytes())))
             for p in CONTENTS.rglob("*") if p.is_file() and not p.is_symlink()}
    same({name: hits for name, hits in found.items() if hits}, {}, "paths into the builder's home folder")


@case("package", "no-personal-data")
def no_personal_data(box: Box):
    "No mail address or key was left in the files the app ships as text."
    texts = [CONTENTS / "Info.plist", *BUNDLED.iterdir()]
    found = {p.name: re.findall(r"[\w.+-]+@[\w-]+\.[a-z]{2,}\b|sk-[\w-]{12,}|AIza[\w-]{20,}|BEGIN [A-Z ]*PRIVATE KEY", p.read_text()) for p in texts}
    same({name: hits for name, hits in found.items() if hits}, {}, "addresses and keys")


# ---------------------------------------------------------------- releases and the docs site


def appcast(box: Box, name: str, package: str, least: int):
    "Every release in an update feed is newer than the one before, signed, for that kind of Mac, and says the same as its release notes."
    releases = feed(DOCS / name)
    expect(len(releases) >= least, f"{len(releases)} releases")
    same(ET.parse(DOCS / name).getroot().findtext("channel/link"), UPDATES + name, "the address of the feed")
    for before, r in zip([None, *releases], releases):
        v = r["version"]
        same((r["title"], r["url"], r["page"], r["all"]),
             (f"Lectern {v}", f"{CODE}releases/download/v{v}/{package}-{v}.zip", f"{SITE}releases/{v}.html", f"{SITE}releases/"), f"{v}: title and links")
        same(r["notes"], (DOCS / f"releases/{v}.md").read_text().strip(), f"{v}: release notes")
        same(len(base64.b64decode(r["signature"], validate=True)), 64, f"{v}: bytes in the signature")
        expect(int(r["length"]) > 5_000_000, f"{v}: length {r['length']}")
        if before:
            expect(numbers(v) > numbers(before["version"]) and int(r["build"]) > int(before["build"]) and r["at"] > before["at"],
                   f"{v} ({r['build']}) is not newer than {before['version']} ({before['build']})")
    same(len({r["signature"] for r in releases}), len(releases), "different signatures")


case("package", "appcast", args=("appcast.xml", "Lectern", 14))(appcast)
case("package", "appcast-intel", args=("appcast-intel.xml", "Lectern-Intel", 0))(appcast)


def release(box: Box, *, sign: str = "print c2lnbmF0dXJl", dmg: str = "", notes: str | None = "# Lectern 0.0.100\n\nFixes <b> & ]]> marks.\n\n- One\n- Two\n") -> list:
    """app/release.sh in the sandbox, with the real app as the build and stand-ins for the build itself, the disk image and the keychain."""
    if processor() != "arm64":
        raise Skip("it releases the built app, which has to be the one for Apple Silicon")
    repo = box.root / "repo"
    shutil.copytree(DOCS / "releases", repo / "docs/releases")
    shutil.copy(DOCS / "appcast.xml", repo / "docs")
    if notes is not None:
        box.write("repo/docs/releases/0.0.100.md", notes)
    script = copy_script(box, "app/release.sh")
    copy_script(box, "tools/build_releases.py")
    shutil.copy(APP / "Info.plist", repo / "app")
    (repo / "app/build").mkdir()
    subprocess.run(["/bin/cp", "-c", "-R", BUILT_APP, repo / "app/build"], check=True)
    stub(box, "build.sh", at="repo/app")
    stub(box, "dmg.sh", dmg, at="repo/app")
    stub(box, "sign_update", sign, at="repo/app/build/sparkle-2.11.0/bin")
    stub(box, "security")
    box.env["LECTERN_RELEASE_ARCHS"] = "arm64"   # the notarized-release-both cases make both
    return ["/bin/zsh", script, "--not-notarized"]


@case("package", "release")
def release_works(box: Box):
    "release.sh adds the signed zip and its notes to the feed, a notes page and the list of pages, and the zip still holds a signed app."
    command, repo, before = release(box), box.root / "repo", feed()
    stub(box, "build.sh", 'print -r -- "profile: $LECTERN_PROVISIONING_PROFILE"', at="repo/app")
    pages = snapshot(repo / "docs/releases")
    done = box.run([*command, "0.0.100", "99"], env={"LECTERN_PROVISIONING_PROFILE": "/some/profile", "LECTERN_CLOUD_ENVIRONMENT": "Development"})
    expect("will not be notarized" in done.stderr and "step backwards" in done.stderr, done.stderr)
    expect("profile: \n" in done.stdout, "the ad-hoc build is given a profile, which it can't have")
    zipped = repo / "app/build/Lectern-0.0.100.zip"
    same([c for c in stub_calls(box) if not c.startswith("Lectern ")],
         ["security find-generic-password -a lectern -s https://sparkle-project.org", "build.sh --build-only", "dmg.sh 0.0.100", f"sign_update --account lectern -p {zipped}"], "steps")
    *others, new = feed(repo / "docs/appcast.xml")
    same(others, before, "the releases before it")
    expect(abs(time.time() - new.pop("at").timestamp()) < 120, "its date is not now")
    same(new, {"title": "Lectern 0.0.100", "version": "0.0.100", "build": "99", "notes": "# Lectern 0.0.100\n\nFixes <b> & ]]> marks.\n\n- One\n- Two",
               "page": f"{SITE}releases/0.0.100.html", "all": f"{SITE}releases/", "url": f"{CODE}releases/download/v0.0.100/Lectern-0.0.100.zip",
               "length": str(zipped.stat().st_size), "signature": "c2lnbmF0dXJl"}, "the new release")
    plist = plistlib.loads((repo / "app/Info.plist").read_bytes())
    same(plist, {**plistlib.loads((APP / "Info.plist").read_bytes()), "CFBundleShortVersionString": "0.0.100", "CFBundleVersion": "99"}, "Info.plist")
    after = snapshot(repo / "docs/releases")
    same(sorted(n for n in after if after[n] != pages.get(n)), ["0.0.100.html", "index.html"], "pages written")
    told = re.sub(r"\s*(<[^>]*>)\s*", r"\1", after["0.0.100.html"].decode().partition("<main>")[2].partition("</main>")[0])
    expect(re.fullmatch(r'<h1>Lectern 0\.0\.100</h1><p class="date"><time datetime="[\d-]+">\w+ \d+, \d+</time></p>'
                        r"<p>Fixes &lt;b&gt; &amp; \]\]&gt; marks\.</p><ul><li>One</li><li>Two</li></ul>", told), told)
    same(re.findall(r'href="([\d.]+)\.html"', after["index.html"].decode()), ["0.0.100", *(r["version"] for r in reversed(before))], "the list of releases")
    box.run(["/usr/bin/ditto", "-x", "-k", zipped, box.root / "unpacked"])
    box.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", box.root / "unpacked/Lectern.app"])


@case("package", "release-again")
def release_again(box: Box):
    "Running release.sh twice for one version stops the second time before it replaces the zip whose signature is in the feed."
    command, repo = [*release(box), "0.0.100", "99"], box.root / "repo"
    box.run(command)
    kept = [repo / "app/build/Lectern-0.0.100.zip", repo / "docs/appcast.xml"]
    before = [p.read_bytes() for p in kept]
    expect("already lists build 99" in box.run(command, ok=False).stderr, "it does not say why it stops")
    same([c for c in stub_calls(box) if c.startswith("build.sh")], ["build.sh --build-only"], "builds")   # two zips made in one second are the same
    same([p.name for p, was in zip(kept, before) if p.read_bytes() != was], [], "files that changed")


def release_refused(box: Box, args: tuple, given: dict, says: str):
    "A release that lacks something stops with an error and leaves the update feed alone. What can be known beforehand stops it before anything is built."
    command = release(box, **given)
    if args[0] != "0.0.100":
        box.write(f"repo/docs/releases/{args[0]}.md", f"# Lectern {args[0]}\n\n- One\n")
    done = box.run([*command, *args], ok=False)
    expect(says in done.stderr, done.stderr)
    same((box.root / "repo/docs/appcast.xml").read_bytes(), (DOCS / "appcast.xml").read_bytes(), "the feed")
    if not {"dmg", "sign"} & set(given):
        same(stub_calls(box), [], "steps")
        same((box.root / "repo/app/Info.plist").read_bytes(), (APP / "Info.plist").read_bytes(), "Info.plist")


for name, spec in {
    "without-a-build-number": (("0.0.100",), {}, "usage: app/release.sh"),
    "without-notes": (("0.0.100", "99"), {"notes": None}, "docs/releases/0.0.100.md"),
    "with-empty-notes": (("0.0.100", "99"), {"notes": "\n"}, "is empty"),
    "with-the-notes-of-another-version": (("0.0.100", "99"), {"notes": "# Lectern 0.0.99\n\n- One\n"}, "does not start with: # Lectern 0.0.100"),
    "with-unfinished-notes": (("0.0.100", "99"), {"notes": "# Lectern 0.0.100\n\n- One\n- TODO: two\n"}, "still has a TODO"),
    "without-a-disk-image": (("0.0.100", "99"), {"dmg": "print -u2 'hdiutil: create failed'; exit 1"}, "hdiutil: create failed"),
    "without-the-key": (("0.0.100", "99"), {"sign": "print -u2 'Signing key not found'; exit 1"}, "Signing key not found"),
    "with-a-used-build-number": (("0.0.100", "016"), {}, "already lists build 16"),
    "with-no-number-as-its-build": (("0.0.100", "v99"), {}, "is not a version and a build number"),
    "with-an-older-build-number": (("0.0.100", "4"), {}, "is not newer than"),
    "with-two-numbers-as-its-version": (("0.1", "99"), {}, "is not a version and a build number"),
    "with-a-version-that-is-out": (("0.0.17", "99"), {}, "already lists build 16 (0.0.17)"),
    "with-an-older-version": (("0.0.3", "99"), {}, "is not newer than"),
}.items():
    case("package", f"release-{name}", args=spec)(release_refused)


# What Apple's tools do to a notarized release, with files: a ticket is a file in the app or a last line of the disk image.
# $APPLE/<id> holds what Apple says of an upload, Accepted unless a case writes something else there.
APP_ID, DMG_ID = "11111111-aaaa-4bbb-8ccc-000000000001", "11111111-aaaa-4bbb-8ccc-000000000002"
IDENTITY = "Developer ID Application: Test (TEST)"
XCRUN = f"""ticket() {{ if [[ -d "$1" ]]; then [[ -f "$1/Contents/CodeResources" ]]; else [[ "$(tail -1 "$1")" == ticket ]]; fi }}
says() {{ if [[ -f "$APPLE/$1" ]]; then cat "$APPLE/$1"; else print Accepted; fi }}
case "$1 $2" in
  "--find $LACKS") exit 72 ;;
  "--find "*) print "/usr/bin/$2" ;;
  "notarytool history") [[ "$4" == works ]] || {{ print -u2 "Error: No Keychain password item found for profile: $4"; exit 69; }} ;;
  "notarytool submit")
    [[ -f "$APPLE/offline" ]] && {{ print -u2 "Error: no connection"; exit 69; }}
    id={APP_ID}; [[ "$3" == *.dmg ]] && id={DMG_ID}
    print "Submission ID received\\n  id: $id"
    [[ ! -f "$APPLE/breaks-off" ]] || {{ print -u2 "Error: The network connection was lost."; exit 1; }}
    print "Successfully uploaded file\\n  id: $id\\n  path: $3"
    [[ "$(says $id)" != "In Progress" ]] || {{ print -u2 "Timeout reached"; exit 1; }} ;;
  "notarytool wait") [[ "$(says $3)" != "In Progress" ]] ;;
  "notarytool info") print -r -- "<plist version=\\"1.0\\"><dict><key>id</key><string>$3</string><key>status</key><string>$(says $3)</string></dict></plist>" ;;
  "notarytool log") print '{{"issues": [{{"message": "The signature does not include a secure timestamp."}}]}}' ;;
  "stapler staple") if [[ -d "$3" ]]; then print ticket > "$3/Contents/CodeResources"; else print ticket >> "$3"; fi ;;
  "stapler validate") ticket "$3" ;;
esac"""


def notarized(box: Box, **env: str) -> list:
    """app/release.sh with app/dmg.sh and app/notarize.sh in the sandbox, a small app, and stand-ins for Apple's tools. Needs no built app."""
    repo = box.root / "repo"
    shutil.copytree(DOCS / "releases", repo / "docs/releases")
    for name in ("appcast.xml", "appcast-intel.xml"):
        shutil.copy(DOCS / name, repo / "docs")
    box.write("repo/docs/releases/0.0.100.md", "# Lectern 0.0.100\n\n- One\n")
    script = copy_script(box, "app/release.sh")
    for name in ("app/dmg.sh", "app/notarize.sh", "tools/build_releases.py"):
        copy_script(box, name)
    shutil.copy(APP / "Info.plist", repo / "app")
    stub(box, "build.sh", """[[ "$1" != --check-signing ]] || { print -r -- "profile $LECTERN_PROVISIONING_PROFILE"; exit ${PROFILE_WRONG:-0}; }
app="${0:A:h}/build/Lectern.app"
[[ "$LECTERN_ARCH" != x86_64 ]] || app="${0:A:h}/build/intel/Lectern.app"
rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
cp "${0:A:h}/Info.plist" "$app/Contents/Info.plist"
if [[ "$LECTERN_ARCH" == x86_64 ]]; then
  plutil -replace SUFeedURL -string "${INTEL_FEED:-https://julian-schwabecher.github.io/lectern/appcast-intel.xml}" "$app/Contents/Info.plist"
  print 'for Intel' > "$app/Contents/MacOS/Lectern"; chmod +x "$app/Contents/MacOS/Lectern"
else for f in Lectern fluidaudiocli; do print 'serve failed for' > "$app/Contents/MacOS/$f"; chmod +x "$app/Contents/MacOS/$f"; done; fi""", at="repo/app")
    stub(box, "check-signature.sh", at="repo/app")
    stub(box, "sign_update", 'shasum -a 256 "${@[-1]}" | cut -d " " -f 1', at="repo/app/build/sparkle-2.11.0/bin")
    stub(box, "security", f"""[[ "$1" == find-generic-password ]] && exit ${{NO_KEY:-0}}
print '  1) {"A" * 40} "{IDENTITY}"'
print '  2) {"B" * 40} "Apple Development: Test (OTHER)"'
print '     2 valid identities found'""")
    stub(box, "xcrun", XCRUN)
    # The hash of an app is that of its program: a ticket does not change it, another build does.
    stub(box, "codesign", 'if [[ "$1" == -d ]]; then print -u2 "CDHash=$(shasum "${@[-1]}/Contents/MacOS/Lectern" | cut -c1-40)"; else print signed >> "${@[-1]}"; fi')
    stub(box, "spctl", 'print -u2 "${@[-1]}: accepted\nsource=${GATEKEEPER:-Notarized Developer ID}"')
    stub(box, "osascript", "exit 1")
    stub(box, "hdiutil", """case $1 in
  create) stage="${@[$(( ${@[(i)-srcfolder]} + 1 ))]}"; (cd "$stage" && find . | sort) > "${@[-1]}" ;;
  convert) cp "$2" "${@[$(( ${@[(i)-o]} + 1 ))]}" ;;
esac""")
    (box.root / "apple").mkdir()
    box.env.update({"APPLE": str(box.root / "apple"), "LACKS": "nothing", "LECTERN_SIGN_IDENTITY": IDENTITY, "LECTERN_NOTARY_PROFILE": "works", "LECTERN_RELEASE_ARCHS": "arm64", "LECTERN_ARCH": "arm64", **env})
    return ["/bin/zsh", script]


def steps(box: Box) -> list[str]:
    """What was called and with which file, without the questions that change nothing."""
    names = {"xcrun notarytool submit": "submit", "xcrun notarytool wait": "wait", "xcrun stapler staple": "staple", "codesign": "codesign",
             "build.sh --check-signing": "check-signing", "build.sh": "build", "check-signature.sh": "check-signature", "sign_update": "sign_update", "hdiutil create": "hdiutil create", "spctl": "spctl"}
    made = []
    for call in stub_calls(box):
        for start, name in names.items():
            if f"{call} ".startswith(f"{start} ") and not call.startswith("codesign -d "):
                file = re.search(r"([\w.-]+\.(?:app|zip|dmg))(?= |$)(?!.*\.(?:app|zip|dmg)(?: |$))", call)
                made.append(f"{name} {file[1]}" if file else name)
                break
    return made


APP_STEPS = ["submit Lectern.zip", "staple Lectern.app"]
DMG_STEPS = ["submit Lectern-0.0.100.dmg", "staple Lectern-0.0.100.dmg"]
MAKE_DMG = ["hdiutil create Lectern-0.0.100.rw.dmg", "codesign Lectern-0.0.100.dmg"]
LAST_STEPS = ["spctl Lectern.app", "spctl Lectern-0.0.100.dmg", "sign_update Lectern-0.0.100.zip"]


def finished(box: Box, name: str = "Lectern", updates: str = "appcast.xml") -> None:
    """The release is whole: tickets in the zip and in both disk images, and the feed describes that zip."""
    built = box.root / "repo/app/build"
    zipped = built / f"{name}-0.0.100.zip"
    with zipfile.ZipFile(zipped) as z:
        expect("Lectern.app/Contents/CodeResources" in z.namelist(), "the app in the zip has no ticket")
    image = (built / f"{name}-0.0.100.dmg").read_text().splitlines()
    expect("./Lectern.app/Contents/CodeResources" in image, "the app in the disk image has no ticket")
    same(image[-2:], ["signed", "ticket"], "the end of the disk image")
    same((built / f"{name}.dmg").read_text().splitlines(), image, f"{name}.dmg")
    new = feed(box.root / "repo/docs" / updates)[-1]
    same((new["version"], new["url"], new["signature"], new["length"]), ("0.0.100", f"{CODE}releases/download/v0.0.100/{name}-0.0.100.zip", sha256(zipped.read_bytes()).hexdigest(), str(zipped.stat().st_size)), "the zip in the feed")


def feed_untouched(box: Box) -> None:
    for name in ("appcast.xml", "appcast-intel.xml"):
        same((box.root / "repo/docs" / name).read_bytes(), (DOCS / name).read_bytes(), name)


INTEL = ("Lectern-Intel", "appcast-intel.xml")
FOR_INTEL = [s.replace("Lectern-", "Lectern-Intel-") for s in (*APP_STEPS, *MAKE_DMG, *DMG_STEPS, *LAST_STEPS)]


@case("package", "notarized-release-both")
def release_both(box: Box):
    "One release makes the version for each kind of Mac, whole and notarized, and each feed gets its own zip and never the other's."
    before = {name: feed(DOCS / name) for name in ("appcast.xml", "appcast-intel.xml")}
    box.run([*notarized(box, LECTERN_RELEASE_ARCHS=None), "0.0.100", "99"])
    same(steps(box), ["build", "build", "check-signature Lectern.app", *APP_STEPS, *MAKE_DMG, *DMG_STEPS, *LAST_STEPS, "check-signature Lectern.app", *FOR_INTEL], "steps")
    finished(box)
    finished(box, *INTEL)
    built = box.root / "repo/app/build"
    for name, says in (("Lectern", "serve failed for\n"), ("Lectern-Intel", "for Intel\n")):
        with zipfile.ZipFile(built / f"{name}-0.0.100.zip") as z:
            same(z.read("Lectern.app/Contents/MacOS/Lectern").decode(), says, f"the program in {name}-0.0.100.zip")
    for name, was in before.items():
        same(feed(box.root / "repo/docs" / name)[:-1], was, f"the releases before it in {name}")


def release_both_fails(box: Box, xcrun: str, env: dict, says: str):
    "When the version for Intel Macs fails after the other one is finished, both feeds are as they were, and the next try makes both."
    command = notarized(box, LECTERN_RELEASE_ARCHS=None, **env)
    stub(box, "xcrun", xcrun + "\n" + XCRUN)
    if says == "could not be built":
        box.write("repo/tools/build_releases.py", "raise SystemExit('no')")
    done = box.run([*command, "0.0.100", "99"], ok=False)
    expect(says in done.stderr, done.stderr)
    expect((box.root / "repo/app/build/Lectern.dmg").exists(), "the version for Apple Silicon was not finished before")
    feed_untouched(box)
    stub(box, "xcrun", XCRUN)
    (box.root / f"apple/{DMG_ID}").unlink(missing_ok=True)
    copy_script(box, "tools/build_releases.py")
    box.run([*command, "0.0.100", "99"], env={name: None for name in env})
    finished(box)
    finished(box, *INTEL)


for name, spec in {
    "refused": (f'[[ "$2 $3" == "submit "*Intel*.dmg ]] && print Rejected > "$APPLE/{DMG_ID}"', {}, "Apple refused Lectern-Intel-0.0.100.dmg (Rejected)"),
    "with-the-other-feed": ("", {"INTEL_FEED": UPDATES + "appcast.xml"}, "does not get its updates from appcast-intel.xml"),
    "without-the-page": ("", {}, "could not be built"),
}.items():
    case("package", f"notarized-release-both-{name}", args=spec)(release_both_fails)


@case("package", "notarized-release-both-waits")
def release_both_waits(box: Box):
    "When Apple takes too long over the version for Intel Macs, going on uploads neither version again."
    command = notarized(box, LECTERN_RELEASE_ARCHS=None)
    stub(box, "xcrun", f'[[ "$2 $3" == "submit "*Intel*.dmg ]] && print "In Progress" > "$APPLE/{DMG_ID}"\n' + XCRUN)
    done = box.run([*command, "0.0.100", "99"], ok=False)
    same(done.returncode, 75, "exit status")
    expect("app/release.sh --continue 0.0.100 99" in done.stderr, done.stderr)
    feed_untouched(box)
    (box.root / f"apple/{DMG_ID}").unlink()
    (box.calls_dir / "stubs.log").unlink()
    box.run([*command, "--continue", "0.0.100", "99"])
    same([s for s in steps(box) if s.split()[0] in ("build", "submit", "hdiutil", "wait")], ["wait"], "what is made or sent again")
    finished(box)
    finished(box, *INTEL)


@case("package", "notarized-release")
def notarized_release(box: Box):
    "A release is notarized in the one order that works: the app gets its ticket before it goes in the zip and the disk image, and the zip is signed for Sparkle last."
    box.run([*notarized(box), "0.0.100", "99"])
    same(steps(box), ["build", "check-signature Lectern.app", *APP_STEPS, *MAKE_DMG, *DMG_STEPS, *LAST_STEPS], "steps")
    calls = stub_calls(box)
    expect(any(c.startswith(f"codesign --force --sign {IDENTITY} --timestamp /") for c in calls), "the disk image is not signed with the identity and a timestamp")
    for sent in (c for c in calls if c.startswith("xcrun notarytool submit ")):
        expect(sent.endswith(" --keychain-profile works --wait --timeout 1h"), sent)
    finished(box)


def release_without_credentials(box: Box, env: dict, says: str):
    "Without what a notarized release needs, release.sh says what is missing before it builds or changes anything, and never goes on with an ad-hoc one."
    done = box.run([*notarized(box, **env), "0.0.100", "99"], ok=False)
    expect(says in done.stderr, done.stderr)
    same(steps(box), [], "steps")
    same((box.root / "repo/app/Info.plist").read_bytes(), (APP / "Info.plist").read_bytes(), "Info.plist")
    feed_untouched(box)


for name, spec in {
    "no-identity": ({"LECTERN_SIGN_IDENTITY": ""}, "app/release.sh --not-notarized 0.0.100 99"),
    "the-ad-hoc-identity": ({"LECTERN_SIGN_IDENTITY": "-"}, "LECTERN_SIGN_IDENTITY is not set"),
    "an-identity-that-is-not-there": ({"LECTERN_SIGN_IDENTITY": "Developer ID Application: Nobody"}, "is not in the keychain"),
    "an-identity-of-another-kind": ({"LECTERN_SIGN_IDENTITY": "Apple Development: Test"}, "is not a Developer ID Application identity"),
    "a-name-of-two-identities": ({"LECTERN_SIGN_IDENTITY": "Test"}, "fits more than one identity"),
    "no-profile": ({"LECTERN_NOTARY_PROFILE": ""}, "LECTERN_NOTARY_PROFILE is not set"),
    "a-profile-that-fails": ({"LECTERN_NOTARY_PROFILE": "broken"}, "does not work"),
    "the-development-icloud": ({"LECTERN_CLOUD_ENVIRONMENT": "Development"}, "a release uses Production"),
    "no-notarytool": ({"LACKS": "notarytool"}, "This Mac has no notarytool"),
    "no-stapler": ({"LACKS": "stapler"}, "This Mac has no stapler"),
    "no-sparkle-key": ({"NO_KEY": "44"}, "The Sparkle key is not in the keychain"),
}.items():
    case("package", f"notarized-release-with-{name}", args=spec)(release_without_credentials)


@case("package", "notarized-release-with-the-link")
def release_with_link(box: Box):
    "A profile that does not fit stops a release before the long build. Without one the release goes on, and says that it has no link."
    command = [*notarized(box), "0.0.100", "99"]
    link = {"LECTERN_PROVISIONING_PROFILE": "/some/profile"}
    box.run(command, env={**link, "PROFILE_WRONG": "1"}, ok=False)
    same(steps(box), ["check-signing"], "steps with a profile that does not fit")
    same((box.root / "repo/app/Info.plist").read_bytes(), (APP / "Info.plist").read_bytes(), "Info.plist")
    feed_untouched(box)
    before = (box.root / "repo/docs/appcast.xml").read_bytes()
    done = box.run(command, env=link)
    expect("profile /some/profile\n" in done.stdout and "WARNING" not in done.stderr, f"{done.stdout}{done.stderr}")
    same(steps(box)[1:4], ["check-signing", "build", "check-signature Lectern.app"], "steps with a good one")
    for how, warns in (([], True), (["--continue"], False)):
        (box.root / "repo/docs/appcast.xml").write_bytes(before)
        done = box.run([*command[:2], *how, *command[2:]])
        same("this release will have no link to the iPhone and iPad" in done.stderr, warns, f"whether it warns with {how}")
    same(steps(box).count("check-signing"), 2, "times the profile was looked at")


def release_waits(box: Box, late: str, first: list, then: list):
    "When Apple takes too long, release.sh says how to go on, and going on neither builds nor uploads again."
    command = notarized(box)
    box.write(f"apple/{late}", "In Progress")
    done = box.run([*command, "0.0.100", "99"], ok=False)
    same(done.returncode, 75, "exit status")
    expect(f"app/notarize.sh --submission {late} " in done.stderr and "app/release.sh --continue 0.0.100 99" in done.stderr, done.stderr)
    same(steps(box), ["build", "check-signature Lectern.app", *first], "steps")
    feed_untouched(box)
    expect(not (box.root / "repo/app/build/Lectern.dmg").exists(), "there is a Lectern.dmg before it is notarized")
    (box.root / f"apple/{late}").unlink()
    (box.calls_dir / "stubs.log").unlink()
    box.run([*command, "--continue", "0.0.100", "99"])
    same(steps(box), ["check-signature Lectern.app", *then, *LAST_STEPS], "steps when it goes on")
    finished(box)


for name, spec in {
    "app": (APP_ID, APP_STEPS[:1], ["wait", "staple Lectern.app", *MAKE_DMG, *DMG_STEPS]),
    "disk-image": (DMG_ID, [*APP_STEPS, *MAKE_DMG, DMG_STEPS[0]], ["wait", DMG_STEPS[1]]),
}.items():
    case("package", f"notarized-release-waits-for-the-{name}", args=spec)(release_waits)


def release_fails_halfway(box: Box, given: dict, says: str, last: str):
    "A notarized release that is refused or stops halfway leaves the feed alone, and works from the start once the cause is gone."
    command = notarized(box, **given.get("env", {}))
    for name, text in given.get("apple", {}).items():
        box.write(f"apple/{name}", text)
    for name in given.get("stubs", ()):
        stub(box, name, "print -u2 'not signed as it should be'; exit 1", at="repo/app")
    done = box.run([*command, "0.0.100", "99"], ok=False)
    expect(says in done.stderr, done.stderr)
    same(steps(box)[-1], last, "the last step")
    expect("sign_update Lectern-0.0.100.zip" not in steps(box), "it signed the zip for Sparkle")
    feed_untouched(box)
    if "Apple refused" in says:
        expect("does not include a secure timestamp" in done.stderr, "Apple's log is not shown")
        expect("--continue" not in done.stderr, "it offers to go on with what Apple refused")
    for name in given.get("apple", {}):
        (box.root / f"apple/{name}").unlink()
    for name in given.get("stubs", ()):
        stub(box, name, at="repo/app")
    box.run([*command, "0.0.100", "99"], env={"GATEKEEPER": None})
    finished(box)


for name, spec in {
    "refused-app": ({"apple": {APP_ID: "Invalid"}}, "Apple refused Lectern.app (Invalid)", APP_STEPS[0]),
    "refused-disk-image": ({"apple": {DMG_ID: "Rejected"}}, "Apple refused Lectern-0.0.100.dmg (Rejected)", DMG_STEPS[0]),
    "failed-upload": ({"apple": {"offline": ""}}, "The upload of Lectern.app failed", APP_STEPS[0]),
    "upload-that-breaks-off": ({"apple": {"breaks-off": "", APP_ID: "In Progress"}}, "The upload of Lectern.app broke off", APP_STEPS[0]),
    "wrong-signature": ({"stubs": ["check-signature.sh"]}, "not signed as it should be", "check-signature Lectern.app"),
    "gatekeeper": ({"env": {"GATEKEEPER": "Developer ID"}}, "Gatekeeper does not take Lectern.app as notarized", LAST_STEPS[0]),
}.items():
    case("package", f"notarized-release-{name}", args=spec)(release_fails_halfway)


@case("package", "notarized-release-continue-after-a-broken-upload")
def continue_after_broken_upload(box: Box):
    "When the upload of the disk image breaks off, going on uploads it again instead of waiting for what Apple never got."
    command = notarized(box)
    box.write(f"apple/{DMG_ID}", "In Progress")
    # Only the second upload breaks off: the app is stapled by then.
    stub(box, "xcrun", '[[ "$1 $2 $3" == "notarytool submit "*.dmg ]] && : > "$APPLE/breaks-off"\n' + XCRUN)
    done = box.run([*command, "0.0.100", "99"], ok=False)
    expect("The upload of Lectern-0.0.100.dmg broke off" in done.stderr and "app/release.sh --continue 0.0.100 99" in done.stderr, done.stderr)
    expect("Do not upload it again" not in done.stderr, done.stderr)
    feed_untouched(box)
    for name in (DMG_ID, "breaks-off"):
        (box.root / "apple" / name).unlink()
    stub(box, "xcrun", XCRUN)
    (box.calls_dir / "stubs.log").unlink()
    box.run([*command, "--continue", "0.0.100", "99"])
    same(steps(box), ["check-signature Lectern.app", *MAKE_DMG, *DMG_STEPS, *LAST_STEPS], "steps when it goes on")
    finished(box)


@case("package", "notarized-release-continue-with-another-build")
def continue_with_another_build(box: Box):
    "A disk image that Apple has is not finished when the app was built again since: the zip and the disk image hold the same app."
    command = notarized(box)
    box.write(f"apple/{DMG_ID}", "In Progress")
    same(box.run([*command, "0.0.100", "99"], ok=False).returncode, 75, "exit status")
    (box.root / f"apple/{DMG_ID}").unlink()
    app = box.root / "repo/app/build/Lectern.app"   # built and notarized by hand, as app/NOTARIZING.md says, with the same version
    box.run(["/bin/zsh", box.root / "repo/app/build.sh"])
    (app / "Contents/MacOS/Lectern").write_text("serve failed for another build")
    box.run(["/bin/zsh", box.root / "repo/app/notarize.sh", app])
    (box.calls_dir / "stubs.log").unlink()
    expect("made from another build" in box.run([*command, "--continue", "0.0.100", "99"]).stdout, "it does not say that it makes the disk image again")
    same(steps(box), ["check-signature Lectern.app", *MAKE_DMG, *DMG_STEPS, *LAST_STEPS], "steps when it goes on")
    finished(box)


@case("package", "notarized-release-continue-needs-its-app")
def continue_needs_app(box: Box):
    "Going on with a release that was never built, or with the app of another version, stops before anything changes."
    command = notarized(box)
    expect("There is nothing to continue" in box.run([*command, "--continue", "0.0.100", "99"], ok=False).stderr, "it does not say why it stops")
    box.run(["/bin/zsh", box.root / "repo/app/build.sh"])
    expect("There is nothing to continue" in box.run([*command, "--continue", "0.0.100", "99"], ok=False).stderr, "it does not say why it stops")
    same(steps(box), ["build"], "steps")   # the one of this case
    feed_untouched(box)


@case("package", "disk-image-needs-a-stapled-app")
def disk_image_needs_ticket(box: Box):
    "With an identity, dmg.sh makes no disk image of an app that has no ticket."
    notarized(box)
    box.run(["/bin/zsh", box.root / "repo/app/build.sh"])
    expect("has no ticket from Apple yet" in box.run(["/bin/zsh", box.root / "repo/app/dmg.sh", "0.0.100"], ok=False).stderr, "it does not say what is missing")
    expect(not any(c.startswith("hdiutil") for c in stub_calls(box)), "it made a disk image")


@case("package", "notarize-a-zip")
def notarize_zip(box: Box):
    "A zip is notarized but can't be stapled, and notarize.sh says so."
    notarized(box)
    zipped = box.write("repo/app/build/some.zip", "")
    expect("can't hold a ticket" in box.run(["/bin/zsh", box.root / "repo/app/notarize.sh", zipped]).stdout, "it does not say so")
    same(steps(box), ["submit some.zip"], "steps")


@case("package", "disk-image-needs-the-whole-app")
def disk_image(box: Box):
    "No disk image is made without an app, or of one that could not transcribe."
    box.env["LECTERN_ARCH"] = "arm64"
    script = copy_script(box, "app/dmg.sh")
    stub(box, "hdiutil")
    expect("Build Lectern.app first" in box.run(["/bin/zsh", script, "1.0"], ok=False).stderr, "it does not say what is missing")
    box.write("repo/app/build/Lectern.app/Contents/MacOS/Lectern", "")
    expect("missing fluidaudiocli" in box.run(["/bin/zsh", script, "1.0"], ok=False).stderr, "it does not say what is missing")
    box.write("repo/app/build/Lectern.app/Contents/MacOS/fluidaudiocli", "as it comes from FluidAudio").chmod(0o755)
    expect("lacks engine/patches/fluidaudio-cohere-serve.patch" in box.run(["/bin/zsh", script, "1.0"], ok=False).stderr, "it does not say what is missing")
    same(stub_calls(box), [], "hdiutil calls")
    expect("Build Lectern.app first" in box.run(["/bin/zsh", script, "1.0"], env={"LECTERN_ARCH": "x86_64"}, ok=False).stderr, "it takes the wrong app for an Intel Mac")


@case("package", "disk-image")
def disk_image_made(box: Box):
    "The disk image holds the app and a link to Applications to drag it to, under its version and under the name the website links to."
    box.env["LECTERN_ARCH"] = "arm64"
    script = copy_script(box, "app/dmg.sh")
    for program in ("Lectern", "fluidaudiocli"):
        box.write(f"repo/app/build/Lectern.app/Contents/MacOS/{program}", "serve failed for").chmod(0o755)
    stub(box, "hdiutil", """case $1 in
  create) stage="${@[$(( ${@[(i)-srcfolder]} + 1 ))]}"; (cd "$stage" && for f in *; do print -r -- "$f -> $(readlink "$f")"; done) > "${@[-1]}" ;;
  convert) cp "$2" "${@[$(( ${@[(i)-o]} + 1 ))]}" ;;
esac""")
    stub(box, "osascript", "exit 1")   # the Finder may refuse to arrange the window
    box.run(["/bin/zsh", script, "1.0"])
    inside = "Applications -> /Applications\nLectern.app -> \n"
    built = box.root / "repo/app/build"
    same({p.name: p.read_text() for p in sorted(built.iterdir()) if p.is_file()}, {"Lectern-1.0.dmg": inside, "Lectern.dmg": inside}, "the disk images and what they hold")
    same([c.split()[1] for c in stub_calls(box) if c.startswith("hdiutil ")], ["create", "attach", "detach", "convert"], "hdiutil calls")
    linked = re.findall(r'releases/(?:latest/download|download/v[\d.]+)/([\w.-]+)', (DOCS / "index.html").read_text())
    expect("Lectern.dmg" in linked and set(linked) <= {"Lectern.dmg", "Lectern-Intel.dmg"}, f"the website links to {linked}")


class Page(HTMLParser):
    """The ids on a page, and what it links to or loads."""

    def __init__(self, path: Path):
        super().__init__()
        self.ids, self.links = {"top"}, []
        self.feed(path.read_text())

    def handle_starttag(self, tag, attrs):
        for key, value in attrs:
            if key == "id":
                self.ids.add(value)
            elif key in ("href", "src", "poster") and value:
                self.links.append(value)


def broken(page: Path, link: str, ids: dict[Path, set]) -> str:
    """Why a link leads nowhere, or ''. Links to other people's sites are not looked at."""
    base = None
    for prefix, folder in ((SITE, DOCS), (CODE + "blob/main/", REPO), (CODE + "tree/main/", REPO)):
        if link.startswith(prefix):
            link, base = link[len(prefix):], folder
    parts = urlparse(link)
    if parts.scheme:
        return ""
    target = ((base or page.parent) / unquote(parts.path)).resolve() if parts.path or base else page
    if target.is_dir() and DOCS in [target, *target.parents]:
        target /= "index.html"
    # A Mac's disk ignores upper and lower case in a name, GitHub Pages does not.
    if not target.exists() or not all(t.name in os.listdir(t.parent) for t in (target, *target.parents) if REPO in t.parents):
        return f"{page.relative_to(REPO)}: {link} is not there"
    if parts.fragment and target in ids and unquote(parts.fragment) not in ids[target]:
        return f"{page.relative_to(REPO)}: {link} has no such heading"
    return ""


def heading_ids(text: str) -> set[str]:
    """The ids GitHub gives the headings of a Markdown file."""
    seen: dict[str, int] = {}
    ids = set(re.findall(r'(?:id|name)="([^"]+)"', text))
    for title in re.findall(r"(?m)^#{1,6} +(.+?) *$", re.sub(r"(?ms)^```.*?^```", "", text)):
        slug = re.sub(r"[^\w\- ]", "", re.sub(r"\]\([^)]*\)", "]", title).lower()).replace(" ", "-")
        ids.add(f"{slug}-{seen[slug]}" if slug in seen else slug)
        seen[slug] = seen.get(slug, 0) + 1
    return ids


@case("package", "site-links")
def site_links(box: Box):
    "Every link, picture and video on the website, in its search and in the README and guide leads somewhere, down to the heading."
    pages = {path: Page(path) for path in DOCS.rglob("*.html")}
    texts = {path: path.read_text() for path in (REPO / "README.md", *DOCS.glob("*.md"), DOCS / "guide/README.md")}
    ids = {**{path: page.ids for path, page in pages.items()}, **{path: heading_ids(text) for path, text in texts.items()}}
    links = [(path, link) for path, page in pages.items() for link in page.links]
    links += [(path, link) for path, text in texts.items()
              for link in re.findall(r'\]\(([^)\s]+)\)|(?:src|href)="([^"]+)"', re.sub(r"(?ms)^```.*?^```|`[^`\n]*`", "", text)) for link in link if link]
    found = json.loads((DOCS / "guide/search.js").read_text().partition("=")[2].strip().rstrip(";"))
    links += [(DOCS / "guide/index.html", found["pages"][page][0] + (f"#{anchor}" if anchor else "")) for page, _, anchor, *_ in found["sections"]]
    links += [(DOCS / "index.html", link) for swift in APP.glob("*.swift") for link in re.findall(re.escape(SITE) + r'[^"\s)]*', swift.read_text())]
    expect(len(pages) > 30 and len(links) > 1000, f"only {len(pages)} pages and {len(links)} links")
    same(sorted({why for page, link in links if (why := broken(page, link, ids))}), [], "links that lead nowhere")


@case("package", "docs-are-rendered")
def docs_rendered(box: Box):
    "The docs pages, their search, the 404 page and the sitemap are what tools/build_docs.py makes of the Markdown now, and none is left over from a page that is gone."
    guide = shutil.copytree(DOCS / "guide", box.root / "repo/docs/guide")
    made = [p for p in guide.iterdir() if p.suffix == ".html" or p.name.startswith("search.")]
    for page in made:
        page.unlink()
    box.write("repo/tools/build_docs.py", (REPO / "tools/build_docs.py").read_text())
    box.run([RUN.python, "tools/build_docs.py"], cwd=box.root / "repo")
    got, want = snapshot(guide), snapshot(DOCS / "guide")
    same(sorted(got), sorted(want), "files in docs/guide")
    same([n for n in got if got[n] != want[n]], [], "pages that are not what their Markdown gives")
    same([n for n in ("404.html", "sitemap.xml") if (guide.parent / n).read_bytes() != (DOCS / n).read_bytes()], [], "other files that are not what it writes")
    same(sorted(p.stem for p in (guide / "sections").iterdir()), sorted(p.stem for p in made if p.suffix == ".html" and p.stem != "index"), "sections and pages")


@case("package", "docs-check")
def docs_check(box: Box):
    "tools/check_docs.py finds nothing wrong: links, headings, the sitemap, and which page the search puts first."
    said = box.run([RUN.python, REPO / "tools/check_docs.py"])
    if "node not found" in said.stderr:
        raise Skip("the rest is fine, but the search needs Node")
    expect(said.stdout.startswith("ok: "), said.stdout)


@case("package", "release-pages-are-rendered")
def release_pages(box: Box):
    "Every release notes page and the list of releases are what tools/build_releases.py makes of the Markdown notes and the dates in the update feed. Notes for a version that is not out yet make no page."
    pages = shutil.copytree(DOCS / "releases", box.root / "repo/docs/releases")
    box.write("repo/docs/releases/0.0.100.md", "# Lectern 0.0.100\n\nTODO\n")
    shutil.copy(DOCS / "appcast.xml", box.root / "repo/docs")
    for page in pages.glob("*.html"):
        page.unlink()
    box.run([RUN.python, copy_script(box, "tools/build_releases.py")])
    (pages / "0.0.100.md").unlink()
    got, want = snapshot(pages), snapshot(DOCS / "releases")
    same(sorted(got), sorted(want), "files in docs/releases")
    same([n for n in got if got[n] != want[n]], [], "pages that are not what their Markdown gives")


@case("package", "download-links")
def download_links(box: Box):
    "A release lets every download link name its version, for each kind of Mac from its own feed. GitHub's latest release could be one for Windows."
    repo, latest, old = box.root / "repo", f"{CODE}releases/latest/download/", f"{CODE}releases/download/v0.0.21/"
    shutil.copytree(DOCS / "releases", repo / "docs/releases")
    text = f"{latest}Lectern.dmg) {old}Lectern-Intel.dmg {old}Lectern-0.0.21.zip"
    pages = ("README.md", "docs/index.html", "docs/GUIDE.md", "docs/guide/install.html", "docs/guide/sections/install.md")
    for name in pages:
        box.write(f"repo/{name}", text)
    known = feed()[-1]["version"]
    box.write("repo/docs/appcast.xml", (DOCS / "appcast.xml").read_text())
    build = [RUN.python, copy_script(box, "tools/build_releases.py")]
    box.run(build)   # no feed for Intel Macs, so that link stays
    want = f"{CODE}releases/download/v{known}/Lectern.dmg) {old}Lectern-Intel.dmg {old}Lectern-0.0.21.zip"
    same({name: (repo / name).read_text() for name in pages}, dict.fromkeys(pages, want), "links")
    box.write("repo/docs/appcast-intel.xml", "<sparkle:shortVersionString>0.0.9</sparkle:shortVersionString><sparkle:shortVersionString>0.0.100</sparkle:shortVersionString>")
    box.run(build)
    same({name: (repo / name).read_text() for name in pages}, dict.fromkeys(pages, want.replace("v0.0.21/Lectern-Intel", "v0.0.100/Lectern-Intel")), "links with a feed for Intel Macs")


@case("package", "release-without-its-page")
def release_without_page(box: Box):
    "When the notes page can't be built, the feed stays as it was, so it names no page that is not there. The next try works."
    command, repo = [*release(box), "0.0.100", "99"], box.root / "repo"
    old = repo / "docs/releases/0.0.5.md"
    notes = old.read_bytes()
    old.write_bytes("# Lectern 0.0.5\n\nCafé\n".encode("latin-1"))
    expect("could not be built" in box.run(command, ok=False).stderr, "it does not say what went wrong")
    same((repo / "docs/appcast.xml").read_bytes(), (DOCS / "appcast.xml").read_bytes(), "the feed")
    old.write_bytes(notes)
    box.run(command)
    same(feed(repo / "docs/appcast.xml")[-1]["version"], "0.0.100", "the newest version in the feed")
    expect((repo / "docs/releases/0.0.100.html").exists(), "there is no page")

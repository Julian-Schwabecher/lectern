"""Nothing about a lecture goes to Claude unless one of the two boxes for it is ticked, whatever starts the work."""
import os
import plistlib
import zipfile

from bed import PIPELINE, REPO, RUN, Box, case, expect, same, tone
from suites.classify import CALCULUS, CHATTER, OTTER, SURE, lists
from suites.nightly import ANSWER, Cloud, accurate, draft, turn

# What a run by hand has: no word about Claude anywhere. The night is always on, so the clock decides nothing.
BARE = {"MODEL_FAST": "v2", "SETTLE_SECONDS": "0", "NIGHT_START": "0", "NIGHT_END": "24", "EMBED_BIN": "/usr/bin/false"}
BOTH = {"CLASSIFIER": "haiku", "NOTES": "1"}
LONG = [turn(0, 640, "Last time we met limits and today we go on with the derivative.")]


def lecture(box: Box, day: int) -> str:
    """A finished lecture that is due for study notes: long enough, and of a class with a course folder."""
    stem = f"2026-10-{day:02} 09.00 Calculus"
    accurate(box, stem, turns=LONG, duration=660)
    return stem


def text(box: Box, day: int, folder: str = "export"):
    """An export with words and no sound, whose title names no class."""
    return box.write(f"{folder}{day}/Week {day}_otter_ai.txt", OTTER.format(f"Nov {day}, 2026", CHATTER))


def sound(box: Box, day: int, name: str = "Meeting"):
    return tone(box.inbox / f"2026-11-{day:02} 14.10 {name}.m4a", 3)


def job(box: Box, day: int) -> None:
    """A text import that waits in the Inbox for the draft pass."""
    words = text(box, day).rename(box.inbox / f"Week {day}_otter_ai.txt")
    box.json(f"meetings/Inbox/Week {day}.lectern-import.json", {"title": f"Week {day}", "source": "otter", "transcript": str(words), "summary": None})


def zipped(box: Box, day: int):
    words = text(box, day)
    with zipfile.ZipFile(box.root / f"{day}.zip", "w") as z:
        z.write(words, words.name)
    return box.root / f"{day}.zip"


def away(box: Box, day: int):
    """A finished lecture due for notes, and a draft for the pass that is elsewhere."""
    lecture(box, day)
    draft(box, f"2026-11-{day:02} 14.10 Calculus", sound=False)


# Everything that starts work on a lecture: what it needs, how it is started, and whether Claude has a part in it once that is
# ticked. Each runs without a word about Claude, then ticked: a path on which nothing would have been sent anyway proves nothing.
PATHS = {
    "inbox": (sound, lambda box, day: [], {}, True),
    "a-recording-by-hand": (sound, lambda box, day: [box.inbox / f"2026-11-{day:02} 14.10 Meeting.m4a"], {}, True),
    "import-folder": (text, lambda box, day: ["--import-inbox", "--from", "otter", box.root / f"export{day}"], {}, True),
    "import-zip": (zipped, lambda box, day: ["--import-inbox", box.root / f"{day}.zip"], {}, True),
    "import-preview": (text, lambda box, day: ["--preview-import", box.root / f"export{day}"], {}, False),
    "import-waiting": (job, lambda box, day: [], {}, True),
    "a-text-by-hand": (text, lambda box, day: [box.root / f"export{day}/Week {day}_otter_ai.txt"], {}, True),
    "a-folder-by-hand": (text, lambda box, day: [box.root / f"export{day}"], {}, True),
    "night": (lecture, lambda box, day: ["--nightly"], {}, True),
    "night-now": (lecture, lambda box, day: ["--nightly", "--force"], {}, True),
    "night-pass-off": (lecture, lambda box, day: ["--nightly"], {"MODEL_ACCURATE": "off"}, True),
    "night-gpu-host": (away, lambda box, day: ["--nightly"], {"ACCURATE_HOST": "me@gpu-box", "ACCURATE_WAIT_MINUTES": "0"}, True),
    "night-cloud-client": (away, lambda box, day: ["--nightly"], {}, True),
    "notes": (lecture, lambda box, day: ["--notes"], {}, True),
    **{name: (lecture, lambda box, day, name=name: [f"--{name}"], {}, False) for name in (
        "redo-all", "redo-damaged", "rename-all", "chapters", "slides", "backfill-words", "math", "questions", "publish-all", "write-index")},
}
for path, (ready, args, settings, asks) in PATHS.items():
    @case("privacy", f"claude-is-off-{path}", args=(path, ready, args, settings, asks))
    def off_unless_ticked(box: Box, path, ready, args, settings, asks):
        "Without a word about Claude in the settings, this sends nothing to it. With both boxes ticked, the same work does."
        lists(box, {"Calculus": CALCULUS + "@folder: ~/School/MATH101/Lectures\n"})
        box.plan("fluidaudiocli", {"text": CHATTER})
        box.plan("claude", {"answers": [{**SURE, **ANSWER}]})   # fits both questions

        def start(day: int, more: dict) -> int:
            before = len(box.calls("claude"))
            ready(box, day)
            box.pipeline(*args(box, day), env={**BARE, **settings, **more}, ok=None if path == "night-gpu-host" else True)
            return len(box.calls("claude")) - before

        def both() -> None:
            same(start(4, {}), 0, "questions to Claude without its settings")
            same(start(5, BOTH) > 0, asks, "whether it asks Claude once both boxes are ticked")

        if path == "night-cloud-client":
            with Cloud(box, ["Today we define the derivative."]):
                both()
        else:
            both()


for name, value in (("empty", ""), ("off", "off"), ("no", "0"), ("yes", "yes"), ("true", "true"), ("capitals", "HAIKU"), ("a-space", "1 ")):
    @case("privacy", f"claude-is-off-when-it-says-{name}", args=(value,))
    def odd_value(box: Box, value):
        "Only the exact words the two boxes write turn Claude on. Anything else is off."
        lists(box, {"Calculus": CALCULUS + "@folder: ~/School/MATH101/Lectures\n"})
        box.plan("fluidaudiocli", {"text": CHATTER})
        sound(box, 4)
        lecture(box, 5)
        for args in ([], ["--notes"]):
            box.pipeline(*args, env={**BARE, "CLASSIFIER": value, "NOTES": value})
        same(box.calls("claude"), [], "questions to Claude")


def agents(box: Box, night, day) -> None:
    """The settings in Lectern's two agents: a dict, None for no agent, or bytes for a damaged file."""
    for suffix, settings in ((".nightly", night), ("", day)):
        path = box.agents / f"com.{os.environ['USER']}.meeting-transcriber{suffix}.plist"
        path.unlink(missing_ok=True)
        if settings is not None:
            path.write_bytes(settings if isinstance(settings, bytes) else plistlib.dumps({"EnvironmentVariables": settings}))


OFF = {"CLASSIFIER": "rules", "NOTES": "0"}
for name, night, day, asks in (
        ("missing", None, None, 0), ("one-missing", None, {}, 0), ("without-the-settings", {}, {}, 0), ("damaged", b"<plist><dict><key>", b"", 0), ("no-dictionary", plistlib.dumps(["x"]), None, 0),
        ("unticked", OFF, OFF, 0), ("unticked-for-the-night", OFF, BOTH, 0), ("ticked", BOTH, BOTH, 2), ("ticked-one-damaged", b"<plist>", BOTH, 2)):
    @case("privacy", f"claude-and-the-agents-{name}", args=(night, day, asks))
    def by_the_agents(box: Box, night, day, asks):
        "By hand, and for an import in the app, Lectern's agents say what was ticked. Agents that say nothing about Claude mean no."
        lists(box, {"Calculus": CALCULUS + "@folder: ~/School/MATH101/Lectures\n"})
        agents(box, night, day)
        box.plan("claude", {"answers": [{**SURE, **ANSWER}]})
        text(box, 4)
        lecture(box, 5)
        box.pipeline("--import-inbox", box.root / "export4", env=BARE)
        box.pipeline("--notes", env=BARE)
        same(len(box.calls("claude")), asks, "questions to Claude")


for name, ready, args in (("notes", lambda box: [lecture(box, d) for d in (4, 5, 6)], ["--nightly"]),
                          ("sorting", lambda box: [sound(box, d) for d in (4, 5, 6)], [])):
    @case("privacy", f"claude-unticked-during-the-run-{name}", args=(ready, args))
    def unticked(box: Box, ready, args):
        "A run that has begun sends no other lecture to Claude once the box is unticked, although it was started with it."
        lists(box, {"Calculus": CALCULUS + "@folder: ~/School/MATH101/Lectures\n"})
        box.plan("fluidaudiocli", {"text": CHATTER})
        box.plan("claude", {"answers": [{**SURE, **ANSWER}], "sleep": 3})
        agents(box, BOTH, BOTH)
        ready(box)
        run = box.start([RUN.python, PIPELINE, *args], env={**BARE, **BOTH})   # as launchd and Run now start it
        box.until("Claude was never asked", lambda: box.calls("claude"))
        agents(box, OFF, OFF)
        run.wait(40)
        same((run.returncode, len(box.calls("claude"))), (0, 1), "exit code, questions to Claude")


for name, night, day, saved, args, starter, asks in (
        ("launchd-kept-the-old-settings", OFF, OFF, None, [], "", 0), ("launchd-kept-the-old-settings-overnight", OFF, OFF, None, ["--nightly"], ".nightly", 0),
        ("an-agent-refused-the-change", BOTH, BOTH, False, [], "", 0), ("an-agent-refused-the-change-overnight", BOTH, BOTH, False, ["--nightly"], ".nightly", 0),
        ("run-now-after-a-refused-change", BOTH, BOTH, False, ["--nightly", "--force"], None, 0),
        ("ticked-and-saved", BOTH, BOTH, True, [], "", 1), ("ticked-and-saved-overnight", BOTH, BOTH, True, ["--nightly"], ".nightly", 1),
        ("typed-for-one-run", OFF, OFF, False, ["--notes"], None, 1)):
    @case("privacy", f"claude-{name}", args=(night, day, saved, args, starter, asks))
    def the_box_wins(box: Box, night, day, saved, args, starter, asks):
        "An empty box holds when launchd still has the old settings, or when an agent's file could not be written. Only a setting typed for one run goes over it."
        lists(box, {"Calculus": CALCULUS + "@folder: ~/School/MATH101/Lectures\n"})
        box.plan("fluidaudiocli", {"text": CHATTER})
        box.plan("claude", {"answers": [{**SURE, **ANSWER}]})
        agents(box, night, day)
        if saved is not None:
            box.json("home/Library/Application Support/Lectern/setup.json", {"claudeSort": saved, "claudeNotes": saved})
        lecture(box, 5) if args else sound(box, 4)
        started = {} if starter is None else {"XPC_SERVICE_NAME": f"com.{os.environ['USER']}.meeting-transcriber{starter}"}
        box.pipeline(*args, env={**BARE, **BOTH, **started})
        same(len(box.calls("claude")), asks, "questions to Claude")


@case("privacy", "notes-by-hand-say-that-they-are-off")
def notes_say(box: Box):
    "Asked for study notes while they are off, Lectern says so and where to turn them on."
    lists(box)
    said = box.pipeline("--notes", env=BARE).stdout
    expect("study notes are off, so nothing goes to Claude (Settings → General → More settings… → Claude turns them on)\n" in said, said)


@case("privacy", "one-door-to-claude")
def one_door(box: Box):
    "One function starts Claude, and it is the one that checks the settings: a second one would need cases of its own here."
    same(box.python("""
import ast
starts = {"Popen", "run", "call", "check_call", "check_output", "system", "execv", "execvp"}
doors = []
for path in sorted([*Path(sys.argv[1]).glob("*.py"), *Path(sys.argv[1]).glob("tools/*.py")]):
    if "CLAUDE_BIN" not in (code := path.read_text()):
        continue   # the docs are built with a newer Python than this one, which can't parse that script
    for fn in ast.walk(ast.parse(code)):
        if isinstance(fn, ast.FunctionDef):
            inside = list(ast.walk(fn))
            if any(isinstance(n, ast.Name) and n.id == "CLAUDE_BIN" for n in inside) and any(isinstance(n, ast.Attribute) and n.attr in starts for n in inside):
                doors.append(f"{path.name}: {fn.name}")
out(doors)
""", REPO), ["transcribe_meetings.py: claude_json"], "functions that can start Claude")

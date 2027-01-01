"""What the window says and does: each page's controls, Settings and the windows it opens, and what they leave on disk.

ui.py checks that the pages open and look right. Here a case seeds a sandbox, clicks through a script in one app
process, and compares the whole answer: the rows a page shows, the files and settings it wrote, what it left alone.
"""
import datetime as dt
import fcntl
import getpass
import json
import plistlib
import re
import shlex
import subprocess
import sys
import time
import zipfile
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from bed import ENGINE, Box, Skip, Stuck, alone, case, expect, load_json, same, tone
from suites.ui import faults, library, untimed

PAGES = ["Today", "Schedule", "Activity", "Lectures", "General", "Recording", "Menu bar", "Models", "Dictionary", "Integrations"]   # from General on in Settings
CATALOG = load_json(ENGINE / "models.json")
AGENT = f"com.{getpass.getuser()}.meeting-transcriber"
PIPELINE_AGENTS = ("", ".nightly", ".watchdog")
SETTINGS = ("audioQuality", "menuBar", "reminder", "schedule", "micInput", "appIcon", "softenTyping", "phoneLink")


def drive(box: Box, *steps: str, **kw) -> dict[str, dict]:
    """One script in one app process, where every step has to work. {name: what `dump <name>` wrote}"""
    # Signed in to a Google Calendar that does not answer, so no step can make macOS ask for the calendar on this Mac.
    google = "home/.config/google-calendar-mcp"
    box.json(f"{google}/tokens.json", {"normal": {"refresh_token": "x"}})
    box.json(f"{google}/gcp-oauth.keys.json", {"installed": {"client_id": "c", "token_uri": "http://127.0.0.1:9"}})
    script = box.write("script.txt", "\n".join(["case go", *steps]) + "\n")
    out = box.out / f"window-{time.monotonic_ns()}"
    done = box.app("--uitest-ui", out, "--script", script, ok=None, **kw)
    if not (out / "go/steps.json").exists():
        raise Stuck(f"the app stopped: exit {done.returncode} {done.stderr[-300:]}")
    problems = load_json(out / "go/steps.json")["problems"]
    if problems:
        raise Stuck("; ".join(problems))
    return {p.name.removesuffix(".dump.json"): load_json(p) for p in (out / "go").glob("*.dump.json")}


def words(text: str) -> list[str]:
    return [s for line in text.splitlines() if (s := line.strip())]


def card(dump: dict) -> list[str]:
    """The small card over the page that follows a draft: its lines and buttons, or nothing."""
    return words(dump["card"])


def window_title(dump: dict) -> str:
    """The title of the window in front, which is the name of the page."""
    return dump["windows"][0]["title"]


def page(dump: dict, start: str = "", end: str = "") -> list[str]:
    """The lines of the window in front, without the sidebar and that card: all of them, or those between two lines.
    A window behind it is read when `start` is only there."""
    windows = [words(w["text"]) for w in dump["windows"]]
    lines = next((w for w in windows if start in w), windows[0]) if start else windows[0]
    for mark in filter(None, (start, end)):
        expect(mark in lines, f"nothing says {mark}: {lines}")
    lines = lines[lines.index(start) + 1:] if start else lines
    return lines[:lines.index(end)] if end else lines


def behind(dump: dict) -> list[str]:
    """The lines of the main window, which is behind every other one."""
    return words(dump["windows"][-1]["text"])


def said(dump: dict, label: str) -> str:
    """The line after a label: a row's value or its subtitle."""
    return page(dump, label)[0]


def reader(dump: dict) -> list[str]:
    """The words of the lecture that is open, line by line. The sign in front of a mark is a picture."""
    return [" ".join(line.replace("\ufffc", "").split()) for line in words(dump["reader"])]


def controls(dump: dict, *kinds: str) -> dict[str, str]:
    """{row: value} of a kind of control, with (off) after the value when it cannot be used."""
    return {c["row"]: c["value"] + ("" if c["enabled"] else " (off)") for c in dump["controls"] if c["kind"] in kinds}


def saved_settings(box: Box) -> dict:
    """What the app keeps in its preferences, without what macOS adds."""
    out = subprocess.run(["/usr/bin/defaults", "export", box.binary.parents[3].name, "-"], capture_output=True).stdout
    return {k: v for k, v in plistlib.loads(out).items() if k.startswith(SETTINGS)}


def preset(box: Box, key: str, *value: str) -> None:
    """One of the app's own settings, as an earlier launch left it: ("-bool", "YES")."""
    subprocess.run(["/usr/bin/defaults", "write", box.binary.parents[3].name, key, *value], check=True)


def install_agents(box: Box, **env: str) -> None:
    for name in PIPELINE_AGENTS:
        (box.agents / f"{AGENT}{name}.plist").write_bytes(
            plistlib.dumps({"Label": AGENT + name, "EnvironmentVariables": {"MEETINGS_DIR": str(box.meetings), **env}}))


def agent(box: Box, name: str = "") -> dict:
    env = plistlib.loads((box.agents / f"{AGENT}{name}.plist").read_bytes())["EnvironmentVariables"]
    return {k: v for k, v in env.items() if k != "MEETINGS_DIR"}


def short(path: Path) -> str:
    """The path as the app writes it: macOS has /tmp and /var twice."""
    return str(path).removeprefix("/private")


def set_up(box: Box, **values) -> None:
    box.json("work/setup.json", {"completed": True, "save": "folder", "meetingsDir": str(box.meetings), **values})


@contextmanager
def web(answer):
    """A server on this Mac. answer(path, token) -> (status, value); yields its address and the paths it was asked."""
    asked = []

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            self.rfile.read(int(self.headers.get("Content-Length") or 0))
            path = self.path.split("?")[0]
            asked.append(path)
            status, value = answer(path, (self.headers.get("Authorization") or "").removeprefix("Bearer "))
            body = value if isinstance(value, bytes) else json.dumps(value).encode()
            self.send_response(status)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        do_POST = do_GET

        def log_message(self, *_):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    Thread(target=server.serve_forever, daemon=True).start()
    try:
        yield f"http://127.0.0.1:{server.server_port}", asked
    finally:
        server.shutdown()
        server.server_close()


# ---------------------------------------------------------------- Models


def in_use(dump: dict, start: str, end: str) -> list[str]:
    """The rows a marketplace says are in use. A row is a name, a line about it, and Use or In use."""
    lines = page(dump, start, end)
    return [lines[i - 2] for i, line in enumerate(lines) if line == "In use"]


@case("windows", "models-use")
def models_use(box: Box):
    "Use puts one model in charge of its pass, whichever was before, and leaves the other pass alone."
    first, *drafts = [m["name"] for m in CATALOG["fast"]]
    accurate = [m["name"] for m in CATALOG["accurate"] if m["id"] not in ("off", "cohere2")] + ["Off, keep the draft"]
    dumps = drive(box, "page Models", *(s for i, name in enumerate(accurate + drafts) for s in (f"click {name}", f"dump {i}")))
    pairs = [[first, name] for name in accurate] + [[name, accurate[-1]] for name in drafts]
    for i, pair in enumerate(pairs):
        same([in_use(dumps[str(i)], "Draft marketplace", "Accurate pass marketplace"),
              in_use(dumps[str(i)], "Accurate pass marketplace", "Cloud clients")], [[name] for name in pair], f"in use after click {i + 1}")
    same(load_json(box.work / "models.json"), {"fast": CATALOG["fast"][-1]["id"], "accurate": "off"}, "models.json")


@case("windows", "models-this-mac")
def models_this_mac(box: Box):
    "The page starts with the Mac it runs on: its name in one line or two, then its chip, memory and macOS, and who else does a pass."
    sysctl = lambda key: subprocess.check_output(["/usr/sbin/sysctl", "-n", key], text=True).strip()
    major, minor = (sysctl("kern.osproductversion") + ".0").split(".")[:2]
    names = {"14": "Sonoma ", "15": "Sequoia ", "26": "Tahoe ", "27": "Golden Gate "}
    specs = ["Chip", "Memory", "macOS", sysctl("machdep.cpu.brand_string"), f"{round(int(sysctl('hw.memsize')) / 2**30)} GB",
             f"{names.get(major, '')}{major}.{minor}"]
    top = lambda dump: (lines := page(dump))[:lines.index("Recommended for this Mac")]
    own = top(drive(box, "page Models", "dump")["dump"])
    same([own[-6:], len(own) in (7, 8), all(own)], [specs, True, True], f"the card of this Mac: {own}")
    for name, lines in {"MacBook Pro (14-inch, Nov 2023)": ["MacBook Pro", "14-inch, Nov 2023"], "Mac Studio": ["Mac Studio"],
                        "Apple Virtual Machine 1": ["Apple Virtual Machine 1"], "": ["This Mac"]}.items():
        same(top(drive(box, "page Models", "dump", env={"LECTERN_TEST_MAC_NAME": name})["dump"]), [*lines, *specs], f"the card of {name!r}")
    clients(box, accurate="c1")
    dump = drive(box, "page Models", "choose Draft = Lab (Not checked)", "dump", env={"LECTERN_TEST_MAC_NAME": "Mac Studio"})["dump"]
    same(top(dump), ["Mac Studio", *specs[:3], "Draft", "Accurate pass", *specs[3:], "On Lab", "On Groq"], "the card with two cloud clients")


@case("windows", "models-memory")
def models_memory(box: Box):
    "A model that leaves this Mac under 4 GB is marked too big, under 6 GB tight, and a draft for a newer macOS says which."
    memory = int(subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.memsize"])) / 2**30
    row = lambda i, ram, **kw: {"id": i, "menu": i, "name": i, "ram_gb": ram, "for": "a test", "blurb": i, **kw}
    box.json("catalog.json", {"default_fast": "d1", "default_accurate": "a1",
                              "fast": [row("d1", 1), row("d2", 1, min_macos=99, fallback="d1")],
                              "accurate": [row("a1", memory - 7), row("a2", memory - 5), row("a3", memory - 3)],
                              "levels": [{"id": "1", "label": "any", "memory_gb": 1, "fast": "d1", "accurate": "a1"}]})
    dump = drive(box, "page Models", "dump", env={"MODEL_CATALOG": box.root / "catalog.json"})["dump"]
    lines = page(dump, "Draft marketplace", "Cloud clients")
    tags = {name: lines[lines.index(name) + 1].split(" · ")[-1] for name in ("d1", "d2", "a1", "a2", "a3")}
    same(tags, {"d1": "fits this Mac", "d2": "needs macOS 99", "a1": "fits this Mac", "a2": "tight", "a3": "too big"}, "tags")


@case("windows", "models-recommended")
def models_recommended(box: Box):
    "Use recommended picks the pair the page names, and then says it is in use."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    dumps = drive(box, "page Models", "dump before", "click Use recommended", "dump after")
    lines = page(dumps["before"], "Recommended for this Mac")
    want = [lines[lines.index("Draft") + 2], lines[lines.index("Accurate pass") + 2]]
    choice = load_json(box.work / "models.json")
    same([next(m["name"] for m in CATALOG[k] if m["id"] == choice[k]) for k in ("fast", "accurate")], want, "the models chosen")
    same(said(dumps["before"], "Recommended pair").startswith("This Mac has"), True, "why this pair")
    expect("Using the recommended pair" in page(dumps["after"]), "the page does not say the pair is in use")


@case("windows", "models-before-setup")
def models_before_setup(box: Box):
    "After Not now the page says that the accurate pass waits, and names no model for it. Picking a draft model picks the overnight one that fits this Mac too."
    set_up(box, completed=False, notNow=True)
    (box.work / "models.json").unlink()
    row = lambda i: {"id": i, "menu": i, "name": i, "ram_gb": 1, "for": "a test", "blurb": i}
    box.json("catalog.json", {"default_fast": "d1", "default_accurate": "a2", "fast": [row("d1"), row("d2")], "accurate": [row("a1"), row("a2")],
                              "levels": [{"id": "1", "label": "any", "memory_gb": 1, "fast": "d1", "accurate": "a1"}]})
    dumps = drive(box, "page Models", "sees Waits until setup is finished.", "dump before", "click d2", "dump after", env={"MODEL_CATALOG": box.root / "catalog.json"})
    accurate = [in_use(dumps[n], "Accurate pass marketplace", "Cloud clients") for n in ("before", "after")]
    same([accurate, "Use recommended" in page(dumps["before"])], [[[], ["a1"]], True], "the overnight model in use, before and after, and the button for the pair")
    same(load_json(box.work / "models.json"), {"fast": "d2", "accurate": "a1"}, "models.json")


def clients(box: Box, accurate: str = "") -> None:
    client = {"kind": "openai", "base_url": "http://127.0.0.1:9/v1", "language": "en", "check_detail": ""}
    box.json("work/cloud-clients.json", {"draft": None, "accurate": accurate or None, "clients": [
        {**client, "id": "c1", "name": "Groq", "model": "whisper-large-v3", "check": "ok"},
        {**client, "id": "c2", "name": "Lab", "model": "m2", "check": ""},
        {**client, "id": "c3", "name": "Old", "model": "m3", "check": "refused"},
        {**client, "id": "c4", "name": "Bare", "model": "m4", "check": "ok"}]})
    box.json("work/cloud-keys.json", {"c1": "k1", "c2": "k2", "c3": "k3"}).chmod(0o600)


def assigned(box: Box) -> list:
    store = load_json(box.work / "cloud-clients.json")
    return [store.get("draft"), store.get("accurate")]


@case("windows", "cloud-assign")
def cloud_assign(box: Box):
    "A pass goes to the cloud client picked for it, and comes back to this Mac when a local model is picked for that pass."
    clients(box)
    dumps = drive(box, "page Models", "dump none", "choose Draft = Lab (Not checked)", "choose Accurate pass = Groq", "dump both")
    rows = {n: [s for s in page(dumps[n], "Cloud clients", "Add a cloud client") if " · " in s] for n in dumps}
    rest = ["m3 · Not assigned · Key refused", "m4 · Not assigned · No API key"]
    same(rows, {"none": ["whisper-large-v3 · Not assigned · Ready", "m2 · Not assigned · Not checked", *rest],
                "both": ["whisper-large-v3 · Accurate pass · Ready", "m2 · Draft · Not checked", *rest]}, "clients")
    same(assigned(box), ["c2", "c1"], "assigned")
    drive(box, "page Models", "chosen Draft = Lab (Not checked)", "chosen Accurate pass = Groq", "click Parakeet v2",
          "chosen Draft = On this Mac", "chosen Accurate pass = Groq")
    same(assigned(box), [None, "c1"], "assigned after a draft model of this Mac was picked")
    drive(box, "page Models", "choose Draft = Lab (Not checked)", "click Off, keep the draft", "chosen Accurate pass = On this Mac",
          "chosen Draft = Lab (Not checked)", "choose Draft = On this Mac")
    same(assigned(box), [None, None], "assigned after Off for one and On this Mac for the other")
    same(len(load_json(box.work / "cloud-clients.json")["clients"]), 4, "clients kept")


@case("windows", "cloud-remove")
def cloud_remove(box: Box):
    "Removing a cloud client asks first. Then its key and its pass go too, and the other clients stay."
    clients(box, accurate="c1")
    files = [box.work / "cloud-clients.json", box.work / "cloud-keys.json"]
    dumps = drive(box, "page Models", "click Remove", "dialog Remove Groq?", "dialog The key is deleted too", "dump kept",
                  "answer Remove", "click Remove", "dump gone")
    expect("Groq" in page(dumps["kept"], "Cloud clients", "Add a cloud client"), "Cancel removed the client")
    same([c["name"] for c in load_json(files[0])["clients"]], ["Lab", "Old", "Bare"], "clients")
    same([assigned(box), load_json(files[1])], [[None, None], {"c2": "k2", "c3": "k3"}], "assigned, and the keys")
    same(oct(files[1].stat().st_mode & 0o777), "0o600", "who can read the keys")
    same(controls(dumps["gone"], "NSPopUpButton")["Accurate pass"], "On this Mac", "the accurate pass")


@case("windows", "cloud-cancelled")
def cloud_cancelled(box: Box):
    "Adding or editing a client says the audio leaves this Mac before it asks for a key, and Cancel there changes nothing."
    clients(box)
    before = {n: (box.work / n).read_text() for n in box.files(box.work)}
    dumps = drive(box, "page Models", "answer Continue", "click Add a cloud client", "click Edit", "dump")
    dialogs = [d.splitlines() for d in dumps["dump"]["dialogs"]]
    same([d[0] for d in dialogs], ["Add a cloud client", "OpenAI", "Edit cloud client", "Custom OpenAI-compatible"], "dialogs")
    for d in dialogs:
        expect(any(s.startswith("Audio for an assigned pass goes to") for s in d), f"{d[0]} does not say where the audio goes")
    expect("k1" not in dumps["dump"]["dialogs"][3], "the saved key is shown")
    same({n: (box.work / n).read_text() for n in box.files(box.work)}, before, "Lectern's own files")


# ---------------------------------------------------------------- the naming scheme


@case("windows", "naming-schemes")
def naming_schemes(box: Box):
    "The scheme picked on Models is the one saved, and Models, its editor and Settings all preview the same name."
    menu = {"Date, class, and 3-word topic": "2026-10-19 Calculus Constant multiple rule",
            "Current": "2026-10-19 15.28 Calculus – Constant multiple rule", "Course and lecture number": "2026-10-19 MAT101 04"}
    names = ["Current", *menu]
    dumps = drive(box, *(s for now, title in zip(names, names[1:]) for s in
                         ("page Models", f"choose {now} = {title}", f"dump models {title}", "page Recording", f"dump settings {title}",
                          "click Edit naming scheme…", f"dump editor {title}", "click Done")))
    for title, example in menu.items():
        models = page(dumps[f"models {title}"], "Naming scheme")
        same([models[models.index("Preview") + 1], said(dumps[f"editor {title}"], "Preview"),
              said(dumps[f"settings {title}"], "Edit naming scheme…")], [example, example, f"{title}. {example}"], f"previews of {title}")
    same(load_json(box.root / "naming.json")["preset"], "course-number", "naming.json")


@case("windows", "naming-editor")
def naming_editor(box: Box):
    "Words typed into the name and blocks taken out of it are saved at once as a custom scheme, and are there after a restart."
    dumps = drive(box, "page Recording", "click Edit naming scheme…", "type Scheme = Week 1", "dump typed", "click Remove",
                  "dump removed", "click Done", "dump closed")
    same([said(dumps["typed"], "Preview"), said(dumps["removed"], "Preview")],
         ["Week 12026-10-19 15.28 Calculus – Constant multiple rule", "Week 1 15.28 Calculus – Constant multiple rule"], "previews")
    same(page(dumps["closed"])[:2], ["Audio", "Input"], "the page after Done")
    same(load_json(box.root / "naming.json"),
         {"preset": "custom", "tokens": ["text:Week 1 ", "time", "text: ", "class", "text: – ", "content"]}, "naming.json")
    dumps = drive(box, "page Models", "chosen Custom = Custom", "click Edit naming scheme…", "dump")
    same(said(dumps["dump"], "Preview"), "Week 1 15.28 Calculus – Constant multiple rule", "the preview after a restart")


# ---------------------------------------------------------------- Schedule


def morning() -> tuple[str, dt.datetime]:
    """A time zone where it is between 9 and 10 in the morning now, and the time there."""
    utc = dt.datetime.now(dt.timezone.utc).replace(tzinfo=None)
    ahead = (9 - utc.hour + 12) % 24 - 12
    return f"Etc/GMT{-ahead:+d}" if ahead else "UTC", utc + dt.timedelta(hours=ahead)


@contextmanager
def timetable(box: Box, *classes: str):
    """The course hub answers with these classes, each "days from today, a line of its timetable"."""
    zone, now = morning()
    by_day: dict[int, list[str]] = {}
    for line in classes:
        day, rest = line.split(", ", 1)
        by_day.setdefault(int(day), []).append(f"- {rest}")
    text = "\n".join("\n".join([(now + dt.timedelta(days=d)).strftime("## %a %b %-d"), *lines]) for d, lines in by_day.items())
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101, Calculus\n")
    box.write("meetings/Vocab/Physics.txt", "@match: PHYS110\n@remind: lectures, tutorials\n")
    with web(lambda path, token: (200, {"result": {"content": [{"text": text}]}})) as (url, _):
        yield {"CANVAS_MCP_URL": url, "TZ": zone}, now


def read_classes(box: Box) -> list[str]:
    """The steps that ask the hub for the classes. The button for it is there once the timetable was cleared.
    Classes that arrive fill the page only while the window is on screen, so there is nothing to wait for but time."""
    preset(box, "scheduleCleared", "-bool", "YES")
    return ["page Schedule", "click Use calendar", "wait 900", "refresh"]


@case("windows", "schedule-classes")
def schedule_classes(box: Box):
    "Schedule has every class of the week once, with its times and what became of it, and Today lists today's in order of time."
    with timetable(box, "0, 07:00–08:00 · class · CHEM5 lecture L1 · Chemistry · Room 3",
                   "0, 15:00–16:00 · class · PHYS110 tutorial T1 · Physics · Lab 2",
                   "0, 11:00–12:00 · class · MATH101 lecture L1 · Calculus · Hall 1",
                   "0, 13:00–14:00 · class · MATH101 tutorial T2 · Calculus · Hall 1",
                   "0, 23:59 · due · MATH101 problem set",
                   "1, 10:00–11:00 · class · MATH101 lecture L1 · Calculus · Hall 1") as (env, now):
        dumps = drive(box, *read_classes(box), "page Schedule", "dump schedule", "page Today", "dump today", env=env)
    today = [s for s in page(dumps["schedule"]) if f", {now:%A} " in s]
    same(sorted(today), [f"CHEM5, {now:%A} 07:00–08:00, Room 3, No recording", f"Calculus, {now:%A} 11:00–12:00, Hall 1",
                         f"Physics, {now:%A} 15:00–16:00, Lab 2"], "today in the week")
    lines = page(dumps["schedule"], "Next month", "Timetable")
    missed = lines.index("Add recording…")
    weekly = f"{now:%a} 11:00", f"{now + dt.timedelta(days=1):%a} 10:00"
    either = [f"MATH101 · {'; '.join(order)} · Hall 1" for order in (weekly, weekly[::-1])]   # a week can start on Sunday
    same(lines[missed - 2:], ["CHEM5", "Today 07:00 · Lecture · Room 3 · No recording", "Add recording…",
                              "This month and last month. A recording still in the Inbox, or one that failed, still counts.",
                              "Class list", "CHEM5", "Calculus", either[either[1] in lines], "Physics", f"PHYS110 · {now:%a} 15:00 · Lab 2"],
         "the class that was missed, and the classes")
    same(page(dumps["schedule"], "Timetable")[:2], ["Class times from", "Calendar"], "where the times are from")
    same(page(dumps["today"])[:3], ["Next: Calculus, today 11:00", "New recording", "Named after what is said in it. · Asks to record at 11:10"],
         "the top of Today")
    same(page(dumps["today"], "Schedule", "Drop a recording or a timetable anywhere on this window to add it."),
         ["07:00", "08:00", "CHEM5", "lecture · Room 3 · No recording", "Add recording…", "11:00", "12:00", "Calculus", "MATH101 lecture · Hall 1",
          "15:00", "16:00", "Physics", "PHYS110 tutorial · Lab 2"], "Classes on Today")


@case("windows", "schedule-class-on-now")
def class_on_now(box: Box):
    "During a class, the top of Today has that class picked, with its own time and room, next to Record."
    with timetable(box, "0, 08:30–10:30 · class · MATH101 lecture L1 · Calculus · Hall 1",
                   "0, 15:00–16:00 · class · PHYS110 lecture L1 · Physics · Lab 2") as (env, now):
        dumps = drive(box, *read_classes(box), "page Today", "dump", env=env)
    same(page(dumps["dump"])[:4], ["On now, since 08:30", "Calculus", "MATH101 lecture · Hall 1", "Record"], "the top of Today")


@case("windows", "schedule-record-now")
def record_now(box: Box):
    "Record is set to the class that started last, and a one-off after it is filed on its own, without that class."
    with timetable(box, "0, 08:01–10:00 · class · PHYS110 lecture L1 · Physics · Lab 2",
                   "0, 09:00–10:00 · class · MATH101 lecture L1 · Calculus · Hall 1") as (env, now):
        drive(box, *read_classes(box), "page Today", "chosen What to record = Calculus", "record", "wait 1200", "stop",
              "until 5 Automatic", "wait 1100", "choose What to record = One-off recording", "click Record", "until 5 Stop & save", "wait 1200", "stop",
              env={**env, "LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20)})
    names = [re.sub(r"\d{4}-\d\d-\d\d \d\d\.\d\d ", "", f) for f in box.files(box.inbox) if f.endswith((".m4a", ".caf", ".slot.json"))]
    same(names, ["Calculus.m4a", "Calculus.slot.json", "One-off/One-off.m4a"], "recordings, and the classes they are for")
    slot = load_json(next(box.inbox.glob("*.slot.json")))
    same([slot[k] for k in ("class", "course", "kind", "room")] + [slot["scheduled_start"][:16]],
         ["Calculus", "MATH101", "lecture", "Hall 1", f"{now:%Y-%m-%d}T09:00"], "the class of the recording")


@case("windows", "schedule-record-class-with-a-folder")
def record_class_with_folder(box: Box):
    "A class of the timetable that has transcripts but no word list is recorded as that class, not as a one-off."
    box.json("meetings/Transcripts/CHEM5/2026-09-07 10.00 CHEM5.json", {"engine": "cohere-asr", "class": "CHEM5", "duration": 60, "turns": []})
    with timetable(box, "0, 09:00–10:00 · class · CHEM5 lecture L1 · Chemistry · Room 3") as (env, now):
        drive(box, *read_classes(box), "page Today", "chosen What to record = CHEM5", "record", "wait 1200", "stop",
              env={**env, "LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20)})
    names = [re.sub(r"\d{4}-\d\d-\d\d \d\d\.\d\d ", "", f) for f in box.files(box.inbox) if f.endswith((".m4a", ".caf", ".slot.json"))]
    same(names, ["CHEM5.m4a", "CHEM5.slot.json"], "the recording, and the class beside it")
    same((box.meetings / "Vocab/CHEM5.txt").read_text(), "@match: CHEM5\n", "its word list, which does not make it a one-off")
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    box.pipeline(env={"SETTLE_SECONDS": "0", "CLASSIFIER": "rules", "NOTES": "0"})
    same(sorted({p.parent.name for p in box.transcripts.rglob("*.md")}), ["CHEM5"], "where its transcript is")


for code in ("MATH1A", "18.06", "21M.301", "6.S081", "15-112"):
    @case("windows", f"schedule-record-class-{code}", args=(code,))
    def record_number_code(box: Box, code: str):
        "A class whose code has a dot, a dash or one digit is recorded, gets its word list and its folder, and its lecture is found on Today and Lectures, also when it is named by its code."
        with timetable(box, f"0, 09:00–10:00 · class · {code} lecture L1 · Some title · Room 3", "0, 08:00–08:30 · class · MATH101 lecture L1 · Calculus · Hall 1") as (env, now):
            drive(box, *read_classes(box), "page Today", f"chosen What to record = {code}", "record", "wait 1200", "stop",
                  env={**env, "LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20)})
            [name] = [f for f in box.files(box.inbox) if f.endswith(".m4a")]
            same(name[17:], f"{code}.m4a", "the recording")
            same((box.vocab / f"{code}.txt").read_text(), f"@match: {code}\n", "its word list")
            box.json("work/models.json", {"fast": "v2", "accurate": "off"})
            box.json("naming.json", {"preset": "course-number"})
            box.pipeline(env={"SETTLE_SECONDS": "0", "CLASSIFIER": "rules", "NOTES": "0"})
            same([str(p.relative_to(box.transcripts)) for p in box.transcripts.rglob("*.md")], [f"{code}/{name[:10]} {code} 01.md"], "where its transcript is, and its name")
            dumps = drive(box, *read_classes(box), "page Today", "dump today", "page Lectures", f"class {code}", "rows 1", "open-lecture 0", "dump lectures", env=env)
        today = page(dumps["today"], "Schedule")
        expect(any(code in line for line in today) and not any("No recording" in line for line in today[today.index(code):]), f"Today: {today}")
        rows = dumps["lectures"]["list"]   # a busy Mac stops the recording of 1.2 s later, so 2 s is right too
        same([re.sub(r" · [12] s$", " · 1 or 2 s", row) for row in rows], ["# Today", "01 | Draft | 09:00 · 1 or 2 s"],
             "its row on Lectures, with the time of the class")


for name, earlier, made in (("recording", "Processed/Calculus/2026-09-07 10.00 MATH101.m4a", False),
                            ("transcript", "Transcripts/Calculus/2026-09-07 10.00 Calculus MATH101.md", False),
                            ("topic", "Transcripts/Calculus/2026-09-07 10.00 Calculus – MATH101 review.md", True)):
    @case("windows", f"schedule-record-class-filed-elsewhere-{name}", args=(earlier, made))
    def record_class_filed_elsewhere(box: Box, earlier: str, made: bool):
        "Someone's own list for Calculus does not name the timetable's MATH101, and MATH101 recordings are filed there: no second class is started for them."
        box.write(f"meetings/{earlier}", "")
        with timetable(box, "0, 09:00–10:00 · class · MATH101 lecture L1 · Calculus I · Hall 1130") as (env, now):
            box.write("meetings/Vocab/Calculus.txt", "@match: Calc\nderivative\n")
            drive(box, *read_classes(box), "page Today", "chosen What to record = MATH101", "record", "wait 1200", "stop",
                  env={**env, "LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20)})
        same([f.split(" ", 2)[2] for f in box.files(box.inbox) if f.endswith(".slot.json")], ["MATH101.slot.json"], "the recording's class")
        same(sorted(p.name for p in box.vocab.glob("*.txt")), ["Calculus.txt", *["MATH101.txt"] * made, "Physics.txt"], "the word lists")
        box.plan("fluidaudiocli", {"text": "Today we use the derivative of a function. The derivative is a limit."})
        box.json("work/models.json", {"fast": "v2", "accurate": "off"})
        box.pipeline(env={"SETTLE_SECONDS": "0", "CLASSIFIER": "rules", "NOTES": "0"})
        same(sorted({p.parent.name for p in box.transcripts.rglob("*.json") if p.parent != box.transcripts}), ["MATH101" if made else "Calculus"], "where its transcript is")


@case("windows", "schedule-record-class-misfiled-once")
def record_class_misfiled(box: Box):
    "One old lecture of MATH101 was sorted into PHYS101. Both are on the timetable, so MATH101 still gets a word list of its own."
    box.write("meetings/Processed/PHYS101/2026-09-07 10.00 MATH101.m4a", "")
    with timetable(box, "0, 09:00–10:00 · class · MATH101 lecture L1 · Calculus I · Hall 1130",
                   "1, 09:00–10:00 · class · PHYS101 lecture L1 · Physics I · Hall 1") as (env, now):
        for mine in box.vocab.glob("*.txt"):
            mine.unlink()
        drive(box, *read_classes(box), "page Today", "chosen What to record = MATH101", "record", "wait 1200", "stop",
              env={**env, "LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20)})
    same(sorted(p.name for p in box.vocab.glob("*.txt")), ["MATH101.txt"], "the word lists")


@case("windows", "schedule-calendar-refused")
def calendar_refused(box: Box):
    "When macOS doesn't let Lectern read the calendar, Today and Schedule say so, and where to change it."
    box.app("--selftest-status", box.out / "status", env={"LECTERN_TEST_CALENDAR": "refused"})
    text = (box.out / "status/status.txt").read_text()
    closed = ["Lectern can't read your calendar",
              "macOS doesn't allow it. Change that in System Settings → Privacy & Security → Calendars, or add a timetable."]
    today, schedule = (words(text.split(f"[{name}]")[1].split(f"[{after}]")[0]) for name, after in (("Today", "Schedule"), ("Schedule", "Activity")))
    same([today[today.index("Schedule") + 1:][:2], schedule[:2]], [closed, closed], "what Today and Schedule say")


@case("windows", "schedule-calendar-refused-later")
def calendar_refused_later(box: Box):
    "Access to the calendar that is taken away or given in System Settings shows on Today and Schedule. macOS is not asked on the main thread."
    access = box.write("access", "allowed")
    again = ["close-main", "open-window", "wait 1500", "page Today"]
    dumps = drive(box, f"shell rm -r '{box.home}/.config/google-calendar-mcp'", "open-window", "page Today", "wait 1500", "dump today-before",
                  f"shell echo refused > '{access}'", *again, "dump today-refused", "page Schedule", "dump schedule-refused",
                  f"shell echo allowed > '{access}'", *again, "dump today-after", "page Schedule", "dump schedule-after",
                  env={"LECTERN_TEST_CALENDAR_ACCESS": access})
    says = {name: [line for line in page(dump) if "calendar" in line.lower() and ("macOS" in line or "can't" in line)] for name, dump in dumps.items()}
    same({name: len(lines) for name, lines in says.items()},
         {"today-before": 0, "today-refused": 2, "schedule-refused": 2, "today-after": 0, "schedule-after": 0}, "how many lines say that it is refused")
    same(says["today-refused"], ["Lectern can't read your calendar", "macOS doesn't allow it. Change that in System Settings → Privacy & Security → "
                                 "Calendars, or add a timetable."], "what Today says")
    same(set((box.root / "access.asked").read_text().split()), {"behind"}, "where macOS was asked")


@case("windows", "schedule-calendar-refused-with-classes")
def calendar_refused_with_classes(box: Box):
    "With classes that were read before, Schedule says beside them where they are from, and follows access that is taken away or given."
    access = box.write("access", "allowed")
    start = time.time() + 86400 - 978307200
    box.json("work/classes.json", [{"start": start, "end": start + 3000, "course": "MATH101", "kind": "lecture", "room": "Hall 1", "className": "Calculus"}])
    again = ["close-main", "open-window", "wait 1500"]
    dumps = drive(box, f"shell rm -r '{box.home}/.config/google-calendar-mcp'", "timetable", "open-window", "page Schedule", "wait 1500", "dump before",
                  f"shell echo refused > '{access}'", *again, "dump refused", "page Today", "page Schedule", "dump second-visit",
                  f"shell echo allowed > '{access}'", *again, "dump after", env={"LECTERN_TEST_CALENDAR_ACCESS": access})
    closed = "The Calendar app, but macOS doesn't let Lectern read it"
    same({name: said(dump, "Class times from") for name, dump in dumps.items()},
         {"before": "Calendar", "refused": closed, "second-visit": closed, "after": "Calendar"}, "where the class times are from")
    same(set((box.root / "access.asked").read_text().split()), {"behind"}, "where macOS was asked")


@case("windows", "schedule-in-a-break")
def in_a_break(box: Box):
    "With a calendar that has no class in the next two weeks, Today says so. It does not ask for a timetable."
    start = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=3) - dt.datetime(2001, 1, 1, tzinfo=dt.timezone.utc)).total_seconds()
    box.json("work/classes.json", [])
    box.json("work/class-list.json", [])
    box.json("work/past-classes.json", [{"start": start, "end": start + 3600, "course": "MATH101", "kind": "lecture", "room": "Hall 1", "className": "Calculus"}])
    box.app("--selftest-status", box.out / "status")   # a script of steps would have to ask a real calendar
    today = words((box.out / "status/status.txt").read_text().split("[Today]")[1].split("[Schedule]")[0])
    same(today[today.index("Schedule") + 1:][:2], ["No classes today", "None in the next 14 days"], "Classes on Today")


# Google Calendar… reads the classes again after a lecture is removed there, which is the only way a script can ask for it.
REMOVE_LECTURE = ["page Schedule", "click Google Calendar…", "click Remove", "refresh"]


TIMETABLE = "drop a photo, PDF, or calendar file on this window"   # what the page says about dropping a timetable


def uploaded(box: Box, **term: str) -> None:
    """An uploaded timetable with a Calculus lecture at 15:00 every day of the week, read by REMOVE_LECTURE."""
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101, Calculus\n")
    days = "\n".join(f"{day} 15:00-16:00 MATH101 lecture Hall 1130" for day in ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"))
    box.json("work/schedule-upload.json", {"fileName": "week.txt", "text": days, **term})
    box.json("work/google-lectures.json", [{"eventId": "e", "calendarId": "c", "title": "Seminar", "className": "Calculus", "kind": "lecture",
                                            "source": "google"}])


@case("windows", "schedule-term")
def schedule_term(box: Box):
    "An uploaded timetable has classes from its first day to its last one, and none after that."
    zone, now = morning()
    day = lambda n: (now + dt.timedelta(days=n)).strftime("%Y-%m-%d")
    says = {}
    for name, term in {"no dates": {}, "ends": {"endDate": day(3)}, "starts": {"startDate": day(12)}, "over": {"endDate": day(-1)}}.items():
        uploaded(box, **term)
        dumps = drive(box, *REMOVE_LECTURE, "page Schedule", "dump schedule", "page Today", "dump today", env={"TZ": zone})
        says[name] = [said(dumps["schedule"], "Class times from"), behind(dumps["today"])[0], len(load_json(box.work / "classes.json"))]
    long = lambda n: f"{now + dt.timedelta(days=n):%b %-d}"
    same(says, {"no dates": ["week.txt · 14 in the next 14 days", "Next: Calculus, today 15:00", 14],
                "ends": [f"week.txt · 4 in the next 14 days · through {long(3)}", "Next: Calculus, today 15:00", 4],
                "starts": [f"week.txt · starts {long(12)} · 14 classes", f"Next: Calculus, {now + dt.timedelta(days=12):%a} {long(12)}, 15:00", 14],
                "over": [f"week.txt · ended {long(-1)}", "Ready", 0]}, "Schedule, the next class on Today, and the classes Lectern asks about")
    today = behind(dumps["today"])
    same(today[today.index("Schedule") + 1:][:2], ["No classes today", "None in the next 14 days"], "Today with the timetable that is over")


@case("windows", "schedule-term-dates")
def schedule_term_dates(box: Box):
    "The first and last day of classes are set in the Lecture schedule window; dates that leave no class are refused and nothing changes."
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101, Calculus\n")
    day = lambda n: dt.date.today() + dt.timedelta(days=n)
    week = "".join(f"{d}\n15:00 - 16:00 MATH101 lecture\n" for d in ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"))
    term = lambda: {k: v for k, v in load_json(box.work / "schedule-upload.json").items() if k.endswith("Date")}
    says = lambda dump: said(dump, "Class times from")
    upload = ["page Schedule", f"drop {TIMETABLE} = {box.write('week.txt', week)}", "until 10 Start of classes"]
    dumps = drive(box, *upload, "switch End of classes = on", f"type End of classes = {day(5)}", "refresh", "page Schedule", "dump ends",
                  "switch Start of classes = on", f"type Start of classes = {day(9)}", "dialog Those dates don't meet", "refresh", "dump refused",
                  "switched End of classes = on", "switch End of classes = off", "refresh", "dump open")
    through = f"through {day(5):%b} {day(5).day}"
    expect(says(dumps["ends"]).endswith(through), f"Schedule says {says(dumps['ends'])}")
    expect(says(dumps["refused"]).endswith(through), f"after the refused start Schedule says {says(dumps['refused'])}")
    expect("through" not in says(dumps["open"]), f"without a last day Schedule says {says(dumps['open'])}")
    same(term(), {"startDate": str(day(0))}, "the days that are kept: today from ticking the box, not the refused one, and no last day")


@case("windows", "schedule-next-term")
def schedule_next_term(box: Box):
    "The dates of a term that is over don't keep the next timetable from being read."
    day = lambda n: str(dt.date.today() + dt.timedelta(days=n))
    uploaded(box, startDate=day(-90), endDate=day(-1))
    week = box.write("winter.txt", "".join(f"{d}\n10:00 - 11:00 MATH101 lecture\n" for d in ("Monday", "Wednesday", "Friday")))
    dumps = drive(box, *REMOVE_LECTURE, "close", "page Schedule", "dump over", f"drop Class times from = {week}", "until 10 Start of classes", "close", "refresh",
                  "page Schedule", "dump next")
    expect("ended" in said(dumps["over"], "Class times from"), f"before that, Schedule says {said(dumps['over'], 'Class times from')}")
    same(said(dumps["next"], "Class times from"), "winter.txt · 6 in the next 14 days", "Schedule, with a timetable of three lectures a week")
    same({k: v for k, v in load_json(box.work / "schedule-upload.json").items() if k.endswith("Date")}, {}, "the days that are kept")


@case("windows", "schedule-before-a-term")
def schedule_before_a_term(box: Box):
    "A calendar of next term is read while the last day of this one is still ahead. Of a term that begins soon only the lectures of the next 14 days are counted."
    day = lambda n: dt.date.today() + dt.timedelta(days=n)
    lecture = lambda n: f"BEGIN:VEVENT\nSUMMARY:MATH101 Lecture\nDTSTART:{day(n):%Y%m%d}T100000\nDTEND:{day(n):%Y%m%d}T105000\nEND:VEVENT\n"
    for name, days, says in (("spring", (30, 32, 37, 39, 44, 46), f"spring.ics · starts {day(30):%b} {day(30).day} · 4 classes"),
                             ("winter", (10, 12, 17, 19, 24, 26), "winter.ics · 2 in the next 14 days")):
        term = box.write(f"{name}.ics", f"BEGIN:VCALENDAR\n{''.join(lecture(n) for n in days)}END:VCALENDAR\n")
        uploaded(box, startDate=str(day(-90)), endDate=str(day(5)))
        dumps = drive(box, *REMOVE_LECTURE, "close", "page Schedule", "dump before", f"drop Class times from = {term}", "until 10 Start of classes", "close", "refresh",
                      "page Schedule", "dump after")
        expect("through" in said(dumps["before"], "Class times from"), f"before that, Schedule says {said(dumps['before'], 'Class times from')}")
        same(said(dumps["after"], "Class times from"), says, f"Schedule, with the calendar of {name}")
        same({k: v for k, v in load_json(box.work / "schedule-upload.json").items() if k.endswith("Date")}, {}, "the days that are kept")


@case("windows", "schedule-over")
def schedule_over(box: Box):
    "A calendar whose classes are over says since when. A file without a class says what Lectern looks for. Neither is kept."
    day = lambda n: dt.date.today() + dt.timedelta(days=n)
    lecture = lambda n: f"BEGIN:VEVENT\nSUMMARY:MATH101 Lecture\nDTSTART:{day(n):%Y%m%d}T100000\nDTEND:{day(n):%Y%m%d}T105000\nEND:VEVENT\n"
    over = box.write("fall.ics", f"BEGIN:VCALENDAR\n{lecture(-100)}{lecture(-40)}END:VCALENDAR\n")
    none = box.write("notes.txt", "Monday 10:00 Lunch with Sam\n")
    drive(box, "page Schedule", f"drop {TIMETABLE} = {over}", "dialog The classes in fall.ics are over", f"dialog The last one was on {day(-40):%B} {day(-40).day}.",
          f"drop {TIMETABLE} = {none}", "dialog No classes in notes.txt", "dialog Mon 10:00 MATH101")
    expect(not (box.work / "schedule-upload.json").exists(), "a timetable is kept")


@case("windows", "schedule-correction")
def schedule_correction(box: Box):
    "A correction made on the lecture schedule is read with the upload, whose text stays as it was."
    day = lambda n: dt.date.today() + dt.timedelta(days=n)
    uploaded(box)
    kept = load_json(box.work / "schedule-upload.json")
    weekday = day(1).isoweekday() % 7 + 1
    kept["corrections"] = [{"wrong": f"{weekday} 15:00 MATH101 lecture", "right": f"{day(1):%A} 16:00 PHYS110 lecture"}, {"wrong": f"{day(2).isoweekday() % 7 + 1} 15:00 MATH101 lecture"},
                           {"right": f"{day(3):%A} 09:00 CS110 lecture"}]
    box.json("work/schedule-upload.json", kept)
    drive(box, *REMOVE_LECTURE, env={"TZ": morning()[0]})
    count = lambda course: sum(c["course"] == course for c in load_json(box.work / "classes.json"))
    same([count("MATH101"), count("PHYS110"), count("CS110")], [10, 2, 2], "lectures of the next two weeks")
    same(load_json(box.work / "schedule-upload.json"), kept, "the upload")


@case("windows", "schedule-add-a-lecture")
def schedule_add_a_lecture(box: Box):
    "A lecture added in the dialog is read with the timetable. In a term with dates it has those of the term, in a weekly timetable none."
    day = lambda n: dt.date.today() + dt.timedelta(days=n)
    lecture = lambda n: f"BEGIN:VEVENT\nSUMMARY:MATH101 Lecture\nDTSTART:{day(n):%Y%m%d}T100000\nDTEND:{day(n):%Y%m%d}T105000\nEND:VEVENT\n"
    term = box.write("term.ics", f"BEGIN:VCALENDAR\n{''.join(lecture(n) for n in (-9, -2, 5, 12, 19))}END:VCALENDAR\n")
    week = box.write("week.txt", f"{day(5):%A}\n10:00 - 10:50 MATH101 lecture\n")
    added = f"{day(3):%A}"
    add = [f"fill Day = {added}", "fill Time = 2 pm", "fill Course = cs 110", "answer Save", "click Add a lecture…", "dialog It repeats every week.", "answer "]
    for name, file in {"a term": term, "a week": week}.items():
        (box.work / "schedule-upload.json").unlink(missing_ok=True)
        dump = drive(box, "page Schedule", f"drop {TIMETABLE} = {file}", "until 10 Start of classes", *add, "refresh", "dump")["dump"]
        expect("CS110" in " ".join(page(dump)), f"the lecture schedule does not show it: {page(dump)}")
        same(sum(c["course"] == "CS110" for c in load_json(box.work / "classes.json")), 2, f"lectures of the next two weeks, added to {name}")
        [kept] = load_json(box.work / "schedule-upload.json")["corrections"]
        same(kept["right"], f"{added} 14:00 CS110 lecture", f"what is kept, added to {name}")
        if name == "a week":
            same([kept.get("first"), kept.get("last")], [None, None], "the days of a lecture in a weekly timetable")
        else:
            same(kept["first"], str(day(-9)), "the first day of a lecture in a term")
            expect(str(day(19)) <= kept["last"] <= str(day(25)), f"it ends on {kept['last']}, and the term's last week begins before {day(19)}")


@case("windows", "schedule-add-a-lecture-by-its-name-in-a-list")
def schedule_add_by_name(box: Box):
    "A lecture is added by the name its word list has, also when that looks like a code with one digit: Calc 1 is no new course CALC1."
    day = lambda n: f"{dt.date.today() + dt.timedelta(days=n):%A}"
    box.write("meetings/Vocab/Honors.txt", "@match: MATH 1A\n")
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc 1, MATH101\n")
    week = box.write("week.txt", f"{day(5)}\n10:00 - 10:50 MATH101 lecture\n")
    add = lambda n, name: [f"fill Day = {day(n)}", "fill Time = 2 pm", f"fill Course = {name}", "answer Save", "click Add a lecture…", "dialog It repeats every week.", "answer "]
    drive(box, "page Schedule", f"drop {TIMETABLE} = {week}", "until 10 Start of classes", *add(3, "calc 1"), *add(4, "math 1a"), "refresh")
    same({c["className"] for c in load_json(box.work / "classes.json")}, {"Calculus", "Honors"}, "the classes")
    same(len(load_json(box.work / "schedule-upload.json")["corrections"]), 2, "lectures that were added")


@case("windows", "schedule-drop-on-the-sidebar")
def schedule_drop_on_the_sidebar(box: Box):
    "A timetable dropped on the sidebar is read like one dropped on the page beside it."
    week = box.write("week.txt", "Monday\n10:00 - 11:00 MATH101 lecture\n")
    drive(box, "page Today", f"drop Schedule · Activity = {week}", "until 10 Start of classes")
    same(load_json(box.work / "schedule-upload.json")["fileName"], "week.txt", "the timetable that is kept")


@case("windows", "schedule-clear")
def schedule_clear(box: Box):
    "Clear schedule asks first. Then the upload and the class names are gone, and only Use calendar brings classes back."
    env = {"TZ": morning()[0]}
    files = [box.work / f"{name}.json" for name in ("schedule-upload", "classes", "class-list")]
    uploaded(box)
    box.json("work/class-list.json", ["Calculus", "Physics"])
    drive(box, *REMOVE_LECTURE, env=env)
    before = [load_json(f) for f in files]
    same(len(before[1]), 14, "class times from the upload")
    uploaded(box)
    dump = drive(box, *REMOVE_LECTURE, "click Clear schedule", "dialog Clear the class schedule?", "page Today", "page Schedule", "dump",
                 env=env)["dump"]
    same([load_json(f) for f in files], before, "the schedule files after Cancel")
    same(page(dump, "Class list", "Timetable"), ["Calculus", "MATH101 · Sun, Mon, Tue, Wed, Thu, Fri, Sat 15:00 · Hall 1130"],
         "the class list after Cancel")
    uploaded(box)
    dumps = drive(box, *REMOVE_LECTURE, "answer Clear", "click Clear schedule", "page Schedule", "dump", env=env)
    same([files[0].exists(), load_json(files[1]), load_json(files[2])], [False, [], []], "the upload, the class times and the class names")
    dumps = {"cleared": dumps["dump"], **drive(box, "page Schedule", "dump restarted", "click Use calendar", "page Today", "page Schedule",
                                               "dump calendar", env=env)}
    offered = {name: [behind(dumps[name])[0], *(line for line in behind(dumps[name]) if line in ("Use calendar", "Clear schedule"))]
               for name in dumps}
    cleared = ["The timetable is cleared", "Use calendar"]
    same(offered, {"cleared": cleared, "restarted": cleared, "calendar": ["No timetable yet"]}, "the page, and what it offers next")


# ---------------------------------------------------------------- Dictionary


@case("windows", "dictionary-lists")
def dictionary_lists(box: Box):
    "Dictionary shows each class's language and own terms, by where they came from, and leaves out shared lists and lists that are no class."
    box.write("meetings/Vocab/Calculus.txt", "# a note\n@match: Calc, MATH101\nderivative: dee ex\n\n# from: Canvas documents\nJacobian\n"
              "# from: syllabus\nEpsilon delta\n# from: hand-edited word list\nHessian\n")
    box.write("meetings/Vocab/Physics.txt", "@match: PHYS110\n")
    box.write("meetings/Vocab/_shared.txt", "shared word\n")
    box.write("meetings/Vocab/Friends.txt", "@noclass\nparty\n")
    lines = page(drive(box, "page Dictionary", "dump")["dump"])[1:]
    about = ["No documents on this Mac yet.", "Refresh from documents", "Open word list",
             "Language", "What the lectures are in. The menu has the languages that both chosen models know.", "English"]
    same(lines, ["Calculus", "4 terms", *about, "Syllabus", "Epsilon delta", "Canvas documents", "Jacobian",
                 "Hand-edited word list", "derivative: dee ex", "Hessian", "Physics", "No terms yet", *about], "Dictionary")


@case("windows", "dictionary-kept-between-refreshes")
def dictionary_kept(box: Box):
    "Dictionary is left alone while nothing in it changed, and shows a word list that was edited and a language that was picked."
    calc = box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101\nJacobian\n")
    dumps = drive(box, "page Dictionary", "hold-page", "page General", "page Dictionary", "same-page", f"shell echo Hessian >> '{calc}'",
                  "page General", "page Dictionary", "new-page", "dump edited", "hold-page", "choose Language = French", "new-page", "dump french")
    expect("Hessian" in page(dumps["edited"]), f"the new word is not there: {page(dumps['edited'])}")
    expect("French" in page(dumps["french"]), f"the language is not there: {page(dumps['french'])}")


@case("windows", "dictionary-empty")
def dictionary_empty(box: Box):
    "Without a class, Dictionary says how to get one and has no button that would do nothing."
    dump = drive(box, "page Dictionary", "dump")["dump"]
    same(page(dump)[1:], ["Add a class to start a dictionary", "Connect Canvas on Integrations, or add a class on Schedule. "
                          "Each class gets a word list you can refresh or edit."], "Dictionary")
    same([c["name"] for c in dump["controls"] if c["kind"] == "NSButton"], [], "buttons")


@case("windows", "dictionary-refresh")
def dictionary_refresh(box: Box):
    "Refresh adds the terms of the class's documents under the hand-written ones, but none another class has, and nothing twice."
    mine = "# mine\n@match: Calc, MATH101\nderivative: dee ex\nJacobian\n"
    words = box.write("meetings/Vocab/Calculus.txt", mine)
    other = box.write("meetings/Vocab/Physics.txt", "@match: PHYS110\nLaplacian\n")
    gone = drive(box, "page Dictionary", "click Refresh from documents", "until 10 no documents on this Mac.", "dump")["dump"]
    same(page(gone)[-1], "Calculus: no documents on this Mac. Connect Canvas, or put course files in Meetings/Canvas/Calculus/.",
         "the message without documents")
    same(words.read_text(), mine, "the word list without documents")
    box.write("meetings/Canvas/Calculus/week 1.txt", "- Wronskian\n- Laplacian\n- Jacobian\n")
    says = ["Calculus: 1 new words.", "Calculus: already had these words."]
    dumps = drive(box, "page Dictionary", *(s for text in says for s in ("click Refresh from documents", f"until 10 {text}", f"dump {text}")))
    same([page(dumps[text])[-1] for text in says], says, "messages")
    same(words.read_text(), mine + "# from: Canvas documents\nWronskian\n", "the word list")
    same(other.read_text(), "@match: PHYS110\nLaplacian\n", "the other class's list")


def deck(path: Path, slides: dict[int, str]) -> Path:
    """A PowerPoint file with these slides, in this order in the archive."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as z:
        for n, line in slides.items():
            z.writestr(f"ppt/slides/slide{n}.xml", f"<p:sld><a:p><a:r><a:t>{line}</a:t></a:r></a:p></p:sld>")
    return path


@case("windows", "dictionary-documents")
def dictionary_documents(box: Box):
    "The slides of a PowerPoint file are read in their order up to a gap, a damaged file is passed over, and a document that changed is read again."
    course = box.meetings / "Canvas/Calculus"
    deck(course / "deck.pptx", {n: f"{w} theorem" for n, w in zip((10, 2, 1, *range(3, 10), 12), ("Jacobian", "Wronskian", "Hessian", *(f"Filler{n}" for n in range(7)), "Curl"))})
    (course / "broken.pptx").write_bytes(b"PK no archive")
    (course / "notes.txt").write_text("Stokes\n")
    newer = box.write("newer.txt", "Laplacian\n")
    words = box.write("meetings/Vocab/Calculus.txt", "@match: Calc\nJacobian\nStokes\nLaplacian\nCurl\n")
    dumps = drive(box, "page Dictionary", "dump before", f"shell cp {newer} '{course}/notes.txt'", "page General", "page Dictionary", "dump after",
                  "click Refresh from documents", "until 10 Calculus: 10 new words.")
    listed = lambda d: page(d, "Canvas documents")   # noqa: E731
    same([listed(dumps[n]) for n in ("before", "after")], [["Jacobian", "Stokes", "Hand-edited word list", "Laplacian", "Curl"],
                                                          ["Jacobian", "Laplacian", "Hand-edited word list", "Stokes", "Curl"]], "where the words are from")
    same([line for line in words.read_text().splitlines() if line.endswith("theorem")],
         ["Hessian theorem", "Wronskian theorem", *(f"Filler{n} theorem" for n in range(7)), "Jacobian theorem"], "the new words, slide by slide")


# ---------------------------------------------------------------- Integrations


COURSES = [{"id": 11, "name": "Calculus I", "course_code": "MATH101"}, {"id": 12, "name": "Mechanics", "course_code": "PHYS110"}]


def canvas(path: str, token: str) -> tuple[int, object]:
    """A Canvas with two courses that knows the token "right"."""
    if token != "right":
        return {"html": (200, b"<html>Sign in</html>"), "down": (503, b"")}.get(token, (401, {"errors": [{"message": "Invalid access token."}]}))
    path = path.removeprefix("/api/v1/")
    pages = {"courses/11": "<ul><li>Wronskian</li><li>Laplacian</li></ul>", "courses/12": "<ul><li>Coriolis force</li><li>Laplacian</li></ul>"}
    return 200, {"users/self": {"id": 5, "name": "Ada"}, "courses": COURSES}.get(
        path, {"syllabus_body": pages[path]} if path in pages else [])


def canvas_saved(box: Box) -> list[str]:
    return [n for n in box.files(box.work) if n.startswith("canvas")]


def connect(url: str, token: str, says: str = "Connected. 2 classes.") -> list[str]:
    return [f"type Canvas URL = {url}", f"type Access token = {token}", "click Connect", f"until 10 {says}"]


@case("windows", "canvas-refused")
def canvas_refused(box: Box):
    "An address or token Canvas cannot use is answered in words, the form stays filled in, and nothing is saved."
    address = "A Canvas address looks like https://canvas.school.edu."
    with web(canvas) as (url, asked):
        tries = {"no address": ([], address), "no token": ([f"type Canvas URL = {url}"], "Paste the access token from Canvas."),
                 "not an address": (["type Access token = right", "type Canvas URL = my school"], address),
                 "http": (["type Canvas URL = http://canvas.example.edu"], address)}
        steps = [s for name, (typed, _) in tries.items() for s in [*typed, "click Connect", f"dump {name}"]]
        # What macOS says about an address nobody answers at, and about a page that is no JSON, is only looked at below.
        dumps = drive(box, "page Integrations", *steps, *connect(url, "wrong", "Invalid access token."), "dump wrong",
                      *connect("http://127.0.0.1:9", "right")[:-1], "wait 500", "dump off",
                      *connect(url, "down", "Canvas returned 503."), "dump down", *connect(url, "html")[:-1], "wait 500", "dump html")
        same({n: page(dumps[n])[-1] for n in tries}, {n: want for n, (_, want) in tries.items()}, "messages")
        same(asked, ["/api/v1/users/self"] * 3, "what Canvas was asked")
    same([page(dumps[n])[-1] for n in ("wrong", "down")], ["Invalid access token.", "Canvas returned 503."], "Canvas's own answers")
    for name in ("off", "down", "html"):
        expect(page(dumps[name])[-1] not in ("", "Checking Canvas…", "Connect") and "Disconnect" not in page(dumps[name]),
               f"{name}: {page(dumps[name])[-1]}")
    same(controls(dumps["wrong"], "NSTextField", "NSSecureTextField"), {"Canvas URL": url, "Access token": "wrong"}, "the form")
    same(canvas_saved(box), [], "Canvas files")


@case("windows", "canvas-connect")
def canvas_connect(box: Box):
    "Connecting saves the address and the classes, and the token in a file only this user can read; the page never shows it."
    with web(canvas) as (url, _):
        dumps = drive(box, "page Integrations", *connect(f"{url}/login?x=1", "right"), "dump")
    lines = page(dumps["dump"], "Canvas")
    same(lines[:11], ["Canvas", f"Ada · {url}", "2 classes", "Disconnect", "Classes", "MATH101", "Calculus I", "Remove", "PHYS110", "Mechanics",
                      "Remove"], "Canvas on Integrations")
    same(lines[-1], "Connected. 2 classes.", "the message")
    account = load_json(box.work / "canvas.json")
    same([account["url"], account["user"], [c["className"] for c in account["courses"]]], [url, "Ada", ["MATH101", "PHYS110"]], "canvas.json")
    same(load_json(box.work / "canvas-token.json"), {"token": "right"}, "the token")
    same(oct((box.work / "canvas-token.json").stat().st_mode & 0o777), "0o600", "who can read the token")
    shown = json.dumps([dumps["dump"]["windows"], dumps["dump"]["controls"]])
    expect("right" not in (box.work / "canvas.json").read_text() + shown, "the token shows outside its file")


@case("windows", "canvas-classes")
def canvas_classes(box: Box):
    "Word lists come from each class's documents, a removed class stays away, and disconnecting forgets only the sign-in."
    transcript = box.write("meetings/Transcripts/MATH101/2026-09-07 10.00 MATH101.json", "{}")
    with web(canvas) as (url, _):
        dumps = drive(box, "page Integrations", *connect(url, "right"), "click Make word lists",
                      "until 20 documents in Meetings/Canvas.", "dump words")
        same(page(dumps["words"])[-1], "MATH101: 1 words. PHYS110: 1 words. 2 documents in Meetings/Canvas.", "the message")
        terms = {f.stem: [s for s in f.read_text().splitlines() if s and s[0] not in "#@"] for f in box.vocab.glob("*.txt")}
        same(terms, {"MATH101": ["Wronskian"], "PHYS110": ["Coriolis force"]}, "words, without the one both classes use")
        dumps = drive(box, "page Integrations", "click Remove", "dialog Transcripts stay.", "dump kept", "answer Remove", "click Remove",
                      "until 10 Removed MATH101.", "answer ", "click Check classes", "until 10 1 classes.", "dump removed",
                      "click Disconnect", "dump asked", "answer Disconnect", "click Disconnect", "until 10 Canvas disconnected.", "dump gone")
    expect("MATH101" in page(dumps["kept"]), "Cancel removed the class")
    same([s for s in page(dumps["removed"]) if s in ("MATH101", "PHYS110")], ["PHYS110"], "classes after Remove and Check classes")
    expect("PHYS110" in page(dumps["asked"]), "Cancel disconnected Canvas")
    same(page(dumps["gone"])[-1], "Canvas disconnected.", "the message")
    same([canvas_saved(box), sorted(f.name for f in box.vocab.iterdir()), transcript.exists()], [[], ["PHYS110.txt"], True],
         "the sign-in, the word lists, and a transcript of the removed class")


@case("windows", "canvas-word-lists-page")
def canvas_word_lists_page(box: Box):
    "When Refresh has nothing to read, the page its message names has the button it names."
    box.write("meetings/Vocab/Chess.txt", "@match: Chess\n")
    with web(canvas) as (url, _):
        dumps = drive(box, "page Integrations", *connect(url, "right"), "page Dictionary", "click Refresh from documents",
                      "until 10 Chess: ", "dump says",
                      *(s for p in ("Schedule", "Integrations") for s in (f"page {p}", f"dump {p}")))
    message = page(dumps["says"])[-1]
    expect(message.startswith("Chess: ") and "Make word lists on " in message, f"the message is {message}")
    named = message.split("Make word lists on ")[1].split(",")[0]
    expect("Make word lists" in page(dumps[named]), f"{named} has no Make word lists button: {message}")


@case("windows", "transfer-sources")
def transfer_sources(box: Box):
    "The apps the transfer menu offers are the ones the importer knows, and the one picked stays picked."
    sys.path.insert(0, str(ENGINE))
    from import_transfer import SOURCE_LABELS
    labels = list(SOURCE_LABELS.values())
    dumps = drive(box, "page Integrations", *(f"choose {a} = {b}" for a, b in zip(labels, labels[1:])), "page General",
                  "page Integrations", "dump")
    same(controls(dumps["dump"], "NSPopUpButton")["Source"], labels[-1], "the source")


# ---------------------------------------------------------------- Settings


SHIPPED = {"Show Lectern in the menu bar": "1", "Icon": "Microphone", "Show the red dot while recording": "1",
           "Show the elapsed time while recording": "1", "Input": "Automatic", "Quality": "Standard (96 kbps)", "Soften my typing": "0",
           "Ask to record on this Mac when a class starts": "1", "Ask": "10 min after it starts"}
CHANGED = {"Show Lectern in the menu bar": "0", "Icon": "Waveform (off)", "Show the red dot while recording": "0 (off)",
           "Show the elapsed time while recording": "0 (off)", "Input": "Automatic", "Quality": "Compact (64 kbps)", "Soften my typing": "1",
           "Ask to record on this Mac when a class starts": "0", "Ask": "at the start (off)"}
# Transcription, Claude and Classes on General. They cannot be changed before Set up… is finished.
FROM_SETUP = {"Draft": "Soon after a recording", "Accurate pass": "This Mac", "When this Mac is asleep": "Don't wake it",
              "Sort recordings with Claude Haiku": "0", "Write study notes": "0", "Class times": "Calendar or timetable"}
NOT_YET = {row: f"{value} (off)" for row, value in FROM_SETUP.items()}
CHANGE = ["page Recording", "choose Quality = Compact (64 kbps)", "switch Soften my typing = on", "choose Ask = at the start",
          "switch Ask to record on this Mac when a class starts = off", "page General", "click Amber", "click Teal",
          "page Menu bar", "choose Icon = Waveform",
          "switch Show the red dot while recording = off", "switch Show the elapsed time while recording = off",
          "switch Show Lectern in the menu bar = off"]
CHOICES = [s for name in ("General", "Recording", "Menu bar") for s in (f"page {name}", f"dump {name}")]


def choices(dumps: dict[str, dict]) -> dict[str, str]:
    """The switches and menus of General, Recording and Menu bar, after the steps in CHOICES."""
    return {row: value for name in ("General", "Recording", "Menu bar") for row, value in controls(dumps[name], "NSPopUpButton", "NSSwitch").items()}


@case("windows", "settings-kept")
def settings_kept(box: Box):
    "Every switch and menu in Settings is saved as it is changed and shown again after a restart; what it turns off is greyed out."
    same(choices(drive(box, *CHOICES)), {**SHIPPED, **NOT_YET}, "Settings on a new Mac")
    drive(box, *CHANGE)
    dumps = drive(box, *CHOICES)
    same(choices(dumps), {**CHANGED, **NOT_YET}, "Settings after a restart")
    same(page(dumps["General"], "App icon")[0], "Teal", "the app icon")
    same(saved_settings(box), {"audioQuality": "compact", "menuBarDotOn": False, "menuBarIcon": "waveform", "menuBarOn": False,
                               "menuBarTimeOn": False, "reminderMinutes": 0, "reminderOn": False, "softenTyping": True, "appIconColour": "teal"}, "preferences")
    same(box.files(box.work), ["models.json"], "Lectern's own files")


IDLE = ["Record", "Record system audio", "Record for class", "One-off recording", "Problem warning", "Open Lectern", "Quit"]
WHILE = ["Stop & save", "Didn't follow", "This matters", "Deadline", "Problem warning", "Open Lectern", "Quit"]


def menus(dump: dict) -> list[list[str]]:
    lines = [s for s in page(dump, "Available buttons", "Done") if s != "Remove"]
    idle, recording = lines.index("Idle menu"), lines.index("While recording")
    return [lines[:idle], lines[idle + 1:recording], [s for s in lines[recording + 1:] if s in WHILE]]


@case("windows", "menu-editor")
def menu_editor(box: Box):
    "A command taken off the menu leaves both menus, can be put back, and stays so after a restart; Stop & save cannot be taken off."
    dumps = drive(box, "page Menu bar", "click Customize menu…", "dump all", "click Record", "click Open Lectern", "dump fewer", "click Done",
                  "dump closed")
    same(menus(dumps["all"]), [["Every button is on the menu."], IDLE, WHILE], "the menus at first")
    fewer = [["Record", "Open Lectern"], [s for s in IDLE if s not in ("Record", "Open Lectern")], [s for s in WHILE if s != "Open Lectern"]]
    same(menus(dumps["fewer"]), fewer, "the menus without Record and Open Lectern")
    same(page(dumps["closed"])[0], "Show Lectern in the menu bar", "the page after Done")
    again = drive(box, "page Menu bar", "click Customize menu…", "dump")["dump"]
    same(menus(again), fewer, "the menus after a restart")
    removable = [c["row"] for c in again["controls"] if c["name"] == "Remove"]
    same(removable, fewer[1] + [s for s in fewer[2] if s != "Stop & save"], "commands that can be taken off")
    drive(box, "page Menu bar", "click Customize menu…", "click Deadline")
    last = menus(drive(box, "page Menu bar", "click Customize menu…", "dump")["dump"])
    same(last, [["Record", "Deadline", "Open Lectern"], fewer[1], [s for s in fewer[2] if s != "Deadline"]], "the menus without one of the marks")


@case("windows", "shortcut-cleared")
def shortcut_cleared(box: Box):
    "The recording shortcut is shown as it was set, and Clear takes it away for good."
    preset(box, "recordHotKeyCode", "-int", "15")
    preset(box, "recordHotKeyModifiers", "-int", str((1 << 18) + (1 << 19) + (1 << 20)))
    with alone("shortcut"):
        drive(box, "page Recording", "sees ⌃⌥⌘R starts a microphone recording from any app", "click Clear", "sees No global shortcut", "disabled Clear")
    drive(box, "page Recording", "sees No global shortcut", "refute ⌃⌥⌘R", "disabled Clear")


# ---------------------------------------------------------------- Advanced settings…


@case("windows", "advanced-refused")
def advanced_refused(box: Box):
    "A value that is no number is refused by name and nothing is saved; Cancel saves nothing either."
    install_agents(box)
    before = {n: (box.root / n).read_bytes() for n in [f"work/{f}" for f in box.files(box.work)] + [f"agents/{f}" for f in box.files(box.agents)]}
    settle = "Wait for a file to finish (seconds)"
    dumps = drive(box, "page General", "click Advanced settings…", f"type {settle} = soon", "click Save", "dump word",
                  f"type {settle} = -5", "click Save", "dump negative", f"type {settle} = 30",
                  "type Word list match (0–1) = high", "click Save", "dump number", "click Cancel", "dump closed",
                  "click Advanced settings…", "dump again")
    same([next(s for s in page(dumps[n]) if s.endswith("please.")) for n in ("word", "negative", "number")],
         [f"{settle}: a whole number, please."] * 2 + ["Word list match (0–1): a number, please."], "messages")
    same(page(dumps["closed"])[:2], ["App icon", "Amber"], "the page after Cancel")
    same({k: v for k, v in controls(dumps["again"], "NSTextField").items() if v}, {}, "fields after Cancel")
    same({n: (box.root / n).read_bytes() for n in before}, before, "Lectern's files and agents")


@case("windows", "advanced-saved")
def advanced_saved(box: Box):
    "Saved values reach setup.json and the agents they belong to, are shown again, and Use defaults takes them out."
    install_agents(box)
    set_up(box, host="me@gpu")
    drive(box, "page General", "click Advanced settings…", "type Wait for a file to finish (seconds) = 30",
          "choose Speaker labels = nemotron", "type Draft for too long (days) = 5", "type Least score = 0.8", "click Save")
    chosen = {"DIARIZER": "nemotron", "SETTLE_SECONDS": "30", "DRAFT_DAYS": "5"}
    setup = load_json(box.work / "setup.json")
    same([setup["advanced"], setup["host"], setup["completed"]], [chosen, "me@gpu", True], "setup.json, where a default is not written")
    pipeline = {k: chosen[k] for k in ("DIARIZER", "SETTLE_SECONDS")}
    same([agent(box, name) for name in PIPELINE_AGENTS], [pipeline, pipeline, {"DRAFT_DAYS": "5"}], "the agents")
    dumps = drive(box, "page General", "click Advanced settings…", "dump saved", "click Use defaults", "click Save", "dump closed")
    same({k: v for k, v in controls(dumps["saved"], "NSTextField").items() if v},
         {"Wait for a file to finish (seconds)": "30", "Draft for too long (days)": "5"}, "fields after a restart")
    same(load_json(box.work / "setup.json").get("advanced", {}), {}, "advanced values in setup.json")
    same([agent(box, name) for name in PIPELINE_AGENTS], [{}, {}, {}], "the agents after Use defaults")


# ---------------------------------------------------------------- Set up…, the choices on General, the walkthrough


def configured(box: Box) -> dict:
    """What the setup windows can change, as the rest of Lectern reads it."""
    return {"models": load_json(box.work / "models.json"), "agents": [agent(box, name) for name in PIPELINE_AGENTS],
            "folder": load_json(box.work / "setup.json")["meetingsDir"].removeprefix("/private"),
            "reminder": saved_settings(box).get("reminderOn", True)}


# Where to save, then the model and whether to wake at night.
SET_UP = ["page General", "click Set up…", "click Continue", "click Save"]
WAKE = "Would you like this Mac to wake at 1:30 am?"
SORT, STUDY = "Sort recordings with Claude Haiku", "Write study notes"
SMALL = CATALOG["levels"][0]
NANO = next(m["name"] for m in CATALOG["accurate"] if m["id"] == SMALL["accurate"])


@case("windows", "setup-unchanged")
def setup_unchanged(box: Box):
    "Going through Set up… and looking at the choices on General without touching anything changes nothing, whatever was chosen before."
    install_agents(box, CLASSIFIER="haiku", NOTES="1", SETTLE_SECONDS="30", ONLY_ON_AC="1", TRANSCRIBE_WHEN="plugged", NIGHT_START="1",
                   NIGHT_END="7", ACCURATE_HOST="me@gpu")
    set_up(box, when="plugged", host="me@gpu", claudeSort=True, claudeNotes=True, advanced={"SETTLE_SECONDS": "30"}, fastModel="v2",
           accurateModel="qwen06", schedule="none")
    box.json("work/models.json", {"fast": "v2", "accurate": "qwen06"})
    drive(box, "page Recording", "switch Ask to record on this Mac when a class starts = off")
    before, setup = configured(box), load_json(box.work / "setup.json")
    dumps = drive(box, "page General", "click Set up…", "click Cancel", "dump closed", "chosen Draft = Only when plugged in",
                  "chosen Accurate pass = Another machine", f"switched {SORT} = on", f"switched {STUDY} = on", "chosen Class times = No classes",
                  "choose Draft = Only when plugged in", "choose Accurate pass = Another machine", "choose Class times = No classes")
    same(page(dumps["closed"])[:2], ["App icon", "Amber"], "the page after Cancel")
    same(controls(dumps["closed"], "NSTextField")["Accurate pass"], "me@gpu", "the login")
    same(configured(box), before, "settings after Cancel and the same choices")
    now = load_json(box.work / "setup.json")   # with what was left out in it, as it ships
    same({k: now[k] for k in setup if k != "meetingsDir"}, {k: v for k, v in setup.items() if k != "meetingsDir"}, "setup.json")
    drive(box, *SET_UP)
    same(configured(box), before, "settings after Set up…")


@case("windows", "setup-claude-never-ticked")
def setup_claude(box: Box):
    "General shows both Claude switches off when Lectern's agents don't mention Claude, and another choice there does not turn it on."
    install_agents(box)
    set_up(box, when="soon", accurateModel="qwen06", schedule="none")
    drive(box, "page General", f"switched {SORT} = off", f"switched {STUDY} = off", "choose Draft = Only when plugged in", f"switched {SORT} = off",
          f"switched {STUDY} = off")
    claude = lambda: [{k: agent(box, name).get(k) for k in ("CLASSIFIER", "NOTES")} for name in ("", ".nightly")]
    expect(all(a["CLASSIFIER"] != "haiku" and a["NOTES"] != "1" for a in claude()), f"the agents: {claude()}")
    drive(box, "page General", f"switch {SORT} = on", f"switch {STUDY} = on")
    same(claude(), [{"CLASSIFIER": "haiku", "NOTES": "1"}] * 2, "the agents with both on")
    drive(box, "page General", f"switch {SORT} = off", f"switch {STUDY} = off")
    same(claude(), [{"CLASSIFIER": "rules", "NOTES": "0"}] * 2, "the agents with both off again")


@case("windows", "setup-claude-in-one-agent")
def setup_claude_one_agent(box: Box):
    "General says that Claude writes study notes when only the overnight agent has it on: that is the one that sends them."
    install_agents(box)
    (box.agents / f"{AGENT}.nightly.plist").write_bytes(
        plistlib.dumps({"Label": AGENT + ".nightly", "EnvironmentVariables": {"MEETINGS_DIR": str(box.meetings), "NOTES": "1"}}))
    set_up(box, when="soon", accurateModel="qwen06", schedule="none")
    drive(box, "page General", f"switched {STUDY} = on", f"switched {SORT} = off", f"switch {STUDY} = off")
    same([agent(box, name).get("NOTES") for name in ("", ".nightly")], ["0", "0"], "study notes in the agents once it is off")


@case("windows", "setup-outdated")
def setup_outdated(box: Box):
    "Set up… starts from the models and reminders in use now, not from those picked the last time it was finished."
    install_agents(box)
    set_up(box)
    drive(box, *SET_UP)
    accurate = CATALOG["accurate"][-1]
    drive(box, "page Models", "click Parakeet v2", f"click {accurate['name']}", "page Recording",
          "switch Ask to record on this Mac when a class starts = off")
    before = configured(box)
    same([before["models"], before["reminder"]], [{"fast": "v2", "accurate": accurate["id"]}, False], "what was picked in the window")
    drive(box, *SET_UP)
    same(configured(box), before, "settings after going through Set up… again")


@case("windows", "setup-keeps-the-models-in-use")
def setup_keeps_models(box: Box):
    "Set up… starts from the models picked on Models since, not from those of the last time it was finished."
    install_agents(box)
    set_up(box)
    drive(box, *SET_UP)
    first = load_json(box.work / "models.json")
    accurate = CATALOG["accurate"][-1]
    drive(box, "page Models", "click Parakeet v2", f"click {accurate['name']}")
    now = load_json(box.work / "models.json")
    same({k: now[k] for k in ("fast", "accurate")}, {"fast": "v2", "accurate": accurate["id"]}, "what was picked on Models")
    expect(first != now, "the models were those already")
    drive(box, *SET_UP[:-1], f"picked {accurate['name']}", SET_UP[-1])
    same(load_json(box.work / "models.json"), now, "models.json after going through Set up… again")


@case("windows", "setup-choices")
def setup_choices(box: Box):
    "What is picked in Set up… counts once Save is clicked, not after Cancel. What is picked on General reaches setup.json and the agents at once."
    install_agents(box, CLASSIFIER="rules", NOTES="0")
    set_up(box)
    before = configured(box)
    pick = ["page General", "click Set up…", "click Continue", f"click {NANO}", f"picked {NANO}"]
    drive(box, *pick, "click Back", "click Cancel")
    same(configured(box), before, "settings after Cancel")
    drive(box, *pick, "click Save")
    models = {"fast": SMALL["fast"], "accurate": SMALL["accurate"], "level": SMALL["id"]}
    same(load_json(box.work / "models.json"), models, "models.json")
    drive(box, "page General", "choose Class times = No classes", "choose Draft = Only when plugged in", "choose When this Mac is asleep = Fast drafts only",
          "sees No second pass on this Mac.", f"switch {STUDY} = on", "chosen Draft = Only when plugged in", "chosen Class times = No classes")
    claude = {"CLASSIFIER": "rules", "NOTES": "1"}
    after = {"models": models, "folder": before["folder"], "reminder": False, "agents": [
        {**claude, "ONLY_ON_AC": "1", "TRANSCRIBE_WHEN": "plugged"},
        {**claude, "ACCURATE_HOST": "", "NIGHT_START": "0", "NIGHT_END": "0"}, {"CLASSIFIER": "rules", "NOTES": "0"}]}
    same(configured(box), after, "settings after the choices")
    saved = load_json(box.work / "setup.json")
    same({k: saved.get(k) for k in ("when", "overnight", "schedule", "claudeNotes")},
         {"when": "plugged", "overnight": "skip", "schedule": "none", "claudeNotes": True}, "setup.json")
    drive(box, *SET_UP)
    same(configured(box), after, "settings after Set up… again")


@case("windows", "setup-choices-first")
def setup_choices_first(box: Box):
    "Before Set up… is finished the choices on General cannot be changed, and the page says why."
    set_up(box, completed=False)
    dumps = drive(box, "page General", "sees Finish Set up… below first.", "disabled Add a class", "dump")
    found = controls(dumps["dump"], "NSPopUpButton", "NSSwitch")
    same([found[row].endswith("(off)") for row in ("Draft", "Accurate pass", "Class times", SORT, STUDY)], [True] * 5, "which are off")


@case("windows", "setup-machine")
def setup_machine(box: Box):
    "Another machine counts once its login is one. Until then, and after This Mac, the accurate pass stays here."
    install_agents(box)
    set_up(box, accurateModel="qwen06")
    box.json("work/models.json", {"fast": "v2", "accurate": "qwen06"})
    host = lambda: agent(box, ".nightly").get("ACCURATE_HOST", "")
    drive(box, "page General", "choose Accurate pass = Another machine", "sees Type its SSH login", "type name@host = not a login", "sees That is no SSH login yet.")
    same(host(), "", "the machine after a bad login")
    drive(box, "page General", "chosen Accurate pass = This Mac", "choose Accurate pass = Another machine", "type name@host = lab@gpu",
          "sees copied to lab@gpu over SSH", "sees lab@gpu runs the accurate pass whenever a draft is ready.")
    same([host(), load_json(box.work / "setup.json")["host"]], ["lab@gpu"] * 2, "the machine")
    drive(box, "page General", "chosen Accurate pass = Another machine", "choose Accurate pass = This Mac")
    same([host(), load_json(box.work / "setup.json")["host"]], ["", ""], "the machine after This Mac")


@case("windows", "setup-asleep")
def setup_asleep(box: Box):
    "The wake that is chosen on General is the one Set up… shows, and the other way round."
    install_agents(box)
    set_up(box)
    drive(box, "page General", "choose When this Mac is asleep = Wake it at 1:30", "until 5 This Mac wakes every night.",
          "click Set up…", "click Continue", f"switched {WAKE} = on", f"switch {WAKE} = off", "click Save", "until 5 Waking it replaces any other scheduled wake",
          "chosen When this Mac is asleep = Don't wake it")
    same(load_json(box.work / "setup.json")["overnight"], "leave", "setup.json")


@case("windows", "setup-word-lists")
def setup_word_lists(box: Box):
    "A word list can be started for a class from General. One that is there stays as it is."
    install_agents(box)
    set_up(box)
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc\nlimit\n")
    drive(box, "page General", "click Add a class", "disabled Make word lists", "type Class name = Physics", "type Nicknames, e.g. PHYS110 = PHYS110",
          "enabled Make word lists", "click Make word lists", "wait 800", "refute Make word lists")
    expect("PHYS110" in (box.meetings / "Vocab/Physics.txt").read_text(), "no nickname in the new list")
    drive(box, "page General", "click Add a class", "type Class name = Calculus", "click Make word lists", "wait 800", "refute Make word lists",
          "click Add a class", "click Remove", "refute Make word lists")
    same((box.meetings / "Vocab/Calculus.txt").read_text(), "@match: Calc\nlimit\n", "the list that was there")


@case("windows", "setup-another-folder")
def setup_folder(box: Box):
    "A new folder in Set up… counts from Save on, for the agents too: what waits and the word lists go along, and what is transcribed stays."
    install_agents(box)
    set_up(box)
    waits = ["Inbox/2026-12-01 10.00 Physics.m4a", "Inbox/2026-12-01 10.00 Physics.slot.json", "Inbox/Guest talk/2026-12-02 09.00.m4a"]
    stays = ["Processed/Physics/2026-11-30 10.00 Physics.m4a", "Transcripts/Physics/2026-11-30 10.00 Physics.json", "Vocab/Physics.txt"]
    for name in waits + stays:
        box.write(f"meetings/{name}", name)
    new = box.home / "Documents/Lectern"
    pick = ["page General", "click Set up…", "click This Mac only", "picked This Mac only", "sees What is transcribed already stays where it is.",
            "click Continue", "until 5 Which model?"]
    drive(box, *pick, "click Back", "click Cancel", "wait 500")
    same([box.files(box.meetings), new.exists()], [sorted(waits + stays), False], "the old folder, and whether there is a new one, after Cancel")
    drive(box, *pick, "click Save", "wait 1500")
    same([box.files(box.meetings), box.files(new)], [sorted(stays), sorted([*waits, "Vocab/Physics.txt"])], "the old folder and the new one")
    same([plistlib.loads((box.agents / f"{AGENT}{name}.plist").read_bytes())["EnvironmentVariables"]["MEETINGS_DIR"]
          for name in PIPELINE_AGENTS[:2]], [short(new)] * 2, "where the agents work")


@case("windows", "setup-accurate-off")
def setup_accurate_off(box: Box):
    "Set up… offers to wake this Mac only with a model that runs overnight: not with Draft only, and again once one is picked."
    install_agents(box)
    set_up(box)
    models = ["page General", "click Set up…", "click Continue", "click Draft only"]
    dumps = drive(box, *models, "dump off", f"click {NANO}", "dump on", "click Back", "click Cancel")
    same([WAKE in page(dumps[n]) for n in ("off", "on")], [False, True], "whether it is there")
    drive(box, *models, "click Save")
    same(load_json(box.work / "models.json")["accurate"], "off", "the overnight model after Save")


@case("windows", "setup-wake")
def setup_wake(box: Box):
    "The wake at 1:30 is off until its switch is turned on and saved. With Draft only it can still be switched off."
    install_agents(box)
    set_up(box)
    models = ["page General", "click Set up…", "click Continue"]
    saved = []
    for steps in ([f"switched {WAKE} = off", f"switch {WAKE} = on", "click Back", "click Cancel"],
                  # The app sets the wake in the background and saves after that. General says when it is done.
                  [f"switch {WAKE} = on", "click Save", "until 5 This Mac wakes every night."],
                  [f"switched {WAKE} = on", "click Draft only", "sees Nothing runs at night with this choice", f"switch {WAKE} = off", "click Save",
                   "until 5 There is no accurate pass"]):
        drive(box, *models, *steps)
        saved.append(load_json(box.work / "setup.json").get("overnight", "leave"))
    same(saved, ["leave", "wake", "leave"], "setup.json after Cancel, and after Save with the switch on and off")


for name, hours, more, after in (("own", ("22", "5"), [], ("22", "5")), ("never", ("0", "0"), [], ("0", "0")),
                                 ("never-then-a-model", ("0", "0"), [f"click {NANO}"], ("1", "7"))):
    @case("windows", f"setup-night-hours-{name}", args=(hours, more, after))
    def setup_night_hours(box: Box, hours: tuple, more: list, after: tuple):
        "Answering the two questions late leaves the hours that someone wrote into the night job. 0 and 0 is never, so it starts from Draft only."
        install_agents(box, NIGHT_START=hours[0], NIGHT_END=hours[1])
        box.json("work/setup.json", {"completed": False, "save": "folder", "meetingsDir": str(box.meetings), "fastModel": "", "accurateModel": ""})
        (box.work / "models.json").unlink(missing_ok=True)
        dumps = drive(box, "page General", "click Set up…", "click Continue", "until 5 Which model?", "dump", *more, "click Continue", "click Skip tour")
        night = agent(box, ".nightly")
        same((night["NIGHT_START"], night["NIGHT_END"]), after, "the hours of the night job")
        same("Nothing overnight" in " ".join(page(dumps["dump"])) or load_json(box.work / "models.json")["accurate"] == "off", hours == ("0", "0") and not more,
             "whether nothing runs overnight")


@case("windows", "setup-not-now")
def setup_not_now(box: Box):
    "Not now on a new Mac says where recordings go and nothing more. The menu offers the questions again."
    drive(box, "page General", "click Set up…", "click Not now", "menu Finish setting up", "sees Where should recordings go?")
    setup = load_json(box.work / "setup.json")
    same([setup["completed"], setup["meetingsDir"], setup["fastModel"]], [False, short(box.meetings), ""], "setup.json")


@case("windows", "setup-unfinished")
def setup_unfinished(box: Box):
    "A first setup that is left after its first question keeps that answer and is not finished. The next one goes on from it, to the walkthrough."
    set_up(box, completed=False)
    models = (box.work / "models.json").read_text()
    drive(box, "page General", "click Set up…", "click This Mac only", "click Continue", "until 5 Which model?", f"click {NANO}")   # and the app quits here
    setup = load_json(box.work / "setup.json")
    same([setup["completed"], setup["save"], setup["meetingsDir"]], [False, "local", short(box.home / "Documents/Lectern")], "setup.json after one question")
    same((box.work / "models.json").read_text(), models, "models.json after one question")
    dumps = drive(box, "menu", "page General", "click Set up…", "picked This Mac only", "click Continue", "until 5 Which model?", f"click {NANO}",
                  "click Continue", "dump tour", "click Skip tour", "dump closed", "menu")
    same([page(dumps[n])[0] for n in ("tour", "closed")], ["Add your timetable", "App icon"], "the pages after the last question, and after Skip tour")
    same([line.split(" | ")[0] for line in notes(box, "menu")], ["Finish setting up Lectern…", "●  Record"], "the first line of the menu, before and after")
    setup = load_json(box.work / "setup.json")
    same([setup["completed"], load_json(box.work / "models.json")["accurate"]], [True, SMALL["accurate"]], "setup.json and the overnight model")


@case("windows", "tour")
def tour(box: Box):
    "Rerun onboarding… plays its five scenes forwards and back, ends with Done, and leaves everything as it was."
    set_up(box)
    before = {n: (box.work / n).read_text() for n in box.files(box.work)}
    dumps = drive(box, "page General", "click Rerun onboarding…", "dump 1", *(s for n in range(2, 6) for s in ("click Continue", f"dump {n}")),
                  "click Back", "dump back", "click Continue", "click Done", "dump closed")
    titles = [page(dumps[str(n)])[0] for n in range(1, 6)]
    same([len(set(titles)), page(dumps["back"])[0] == titles[3], page(dumps["closed"])[0]], [5, True, "App icon"],
         "scenes, the one Back goes to, and the page after Done")
    same({n: (box.work / n).read_text() for n in box.files(box.work)}, before, "Lectern's own files")


@case("windows", "tour-after-not-now")
def tour_after_not_now(box: Box):
    "After Not now, Rerun onboarding… plays the walkthrough and leaves the questions open. The menu can open them over it."
    (box.work / "models.json").unlink(missing_ok=True)
    drive(box, "page General", "click Set up…", "click Not now")
    before = (box.work / "setup.json").read_text()
    dumps = drive(box, "page General", "click Rerun onboarding…", "dump 1", *(s for n in range(2, 6) for s in ("click Continue", f"dump {n}")),
                  "sees choose Finish setting up Lectern… in the menu bar", "click Done", "dump closed")
    first, last, closed = (page(dumps[n])[0] for n in ("1", "5", "closed"))
    same([first, last.endswith("overnight"), closed], ["Add your timetable", True, "App icon"], "the first scene, the last one, and the page after Done")
    same((box.work / "setup.json").read_text(), before, "setup.json")
    drive(box, "page General", "click Rerun onboarding…", "sees Add your timetable", "menu Finish setting up", "sees Where should recordings go?")


# ---------------------------------------------------------------- the link to the iPhone and iPad

PHONE_SWITCH = "Recordings and class times"


def phone(dump: dict) -> list[str]:
    return page(dump, "iPhone and iPad", "Canvas")


@case("windows", "phone-link-card")
def phone_link_card(box: Box):
    "The switch turns the link on and off, Check now asks iCloud, and turning it off says what stays there or what could not be done."
    dumps = drive(box, "page Integrations", "phone-link off", f"switched {PHONE_SWITCH} = off", "refute Check now",
                  f"switch {PHONE_SWITCH} = on", "sees iCloud has not answered yet", "disabled Check now",
                  "phone-link working | checked=0 | arriving=2026-11-04 14.10 Calculus.m4a | waiting=2", "dump on", "click Check now",
                  "phone-link trouble | says=This Mac is offline.", f"switched {PHONE_SWITCH} = on", "sees The link does not work now", "click Check now",
                  f"switch {PHONE_SWITCH} = off", "sees Turning off", "refute Check now", "until 5 The link is off, and this Mac and its class times are no longer in your iCloud",
                  f"switched {PHONE_SWITCH} = off", "phone-link-asked on, check, check, off without its key",
                  f"switch {PHONE_SWITCH} = on", "refute no longer in your iCloud",
                  "phone-link-answers This Mac could not be removed from your iCloud.", f"switch {PHONE_SWITCH} = off",
                  "until 5 This Mac could not be removed from your iCloud.", "refute no longer in your iCloud", f"switched {PHONE_SWITCH} = off",
                  "phone-link off | note=Another Apple Account is signed in, so the link was turned off.", "sees Another Apple Account is signed in")
    same(phone(dumps["on"])[:-1], [PHONE_SWITCH, "Recordings from your iPhone or iPad arrive in the Inbox while Lectern is open. Their transcripts go back. "
                                   "The names, times and rooms of your classes and one-off events are sent through iCloud too, including those from Google Calendar.",
                                   "iCloud", "iCloud last answered just now.", "Check now", "On its way to this Mac",
                                   "2026-11-04 14.10 Calculus.m4a", "Waiting in iCloud", "2 recordings"], "the card while it works")


@case("windows", "phone-link-typing")
def phone_link_typing(box: Box):
    "News from the link does not redraw the page: what is being typed for Canvas stays, and so does an export that was dropped."
    box.write("export/Calc_otter_ai.txt", "Limits first.")
    box.write("export/Calc_otter_ai.mp3", "x")
    dumps = drive(box, "page Integrations", "phone-link starting", f"drop Drop an export here = {box.root / 'export'}", "until 20 1 lecture recognised",
                  "type Canvas URL = https://canvas.exa", "type Access token = half a tok", "phone-link working | checked=0 | waiting=1", "sees 1 recording",
                  "phone-link trouble | says=This Mac is offline.", "sees This Mac is offline.", "dump", "sees 1 lecture recognised")
    same(controls(dumps["dump"], "NSTextField", "NSSecureTextField"), {"Canvas URL": "https://canvas.exa", "Access token": "half a tok"}, "the form")


@case("windows", "phone-link-this-build")
def phone_link_this_build(box: Box):
    "A test run never starts the link. A build that is not signed for iCloud starts as ever, also when the link was on, and says why it can't have it."
    signed = subprocess.run(["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", box.binary], capture_output=True).stdout
    if b"icloud" in signed:
        raise Skip("this build is signed for iCloud, and no test may reach it")
    preset(box, "phoneLinkOn", "-bool", "YES")
    dumps = drive(box, "wait 500", "phone-link-started", "page Integrations", "phone-link-started now", "refresh", "page Integrations",
                  "refute Check now", "refute Off until you turn it on", "dump", "page Today", "enabled Record")
    card, switches = phone(dumps["dump"]), [c for c in dumps["dump"]["controls"] if c["row"] == PHONE_SWITCH and c["kind"] == "NSSwitch"]
    same([len(card), card[0], [c["enabled"] for c in switches]], [2, PHONE_SWITCH, [False]], "the card")
    expect(len(card[1]) > 20, f"it does not say why: {card}")


# ---------------------------------------------------------------- Factory reset…


@case("windows", "factory-reset-phone-link")
def reset_phone_link(box: Box):
    "Factory reset turns the link off while its settings are still there, then resets. It does not wait for an iCloud that never answers, and says so."
    preset(box, "phoneLinkOn", "-bool", "YES")
    drive(box, "page Recording", "choose Quality = High (160 kbps)", "phone-link working | checked=0", "page General", "answer Reset", "click Reset…",
          "dialog The link to your iPhone and iPad is turned off, and this Mac is removed from your iCloud.", "phone-link-asked off",
          "page Recording", "chosen Quality = High (160 kbps)", "until 5 Standard (96 kbps)", "phone-link-asked off",
          "page Integrations", f"switched {PHONE_SWITCH} = off", "sees Off until you turn it on")
    same(saved_settings(box), {"scheduleCleared": True, "scheduleIsNew": True}, "Settings, as on a new Mac")
    preset(box, "phoneLinkOn", "-bool", "YES")
    drive(box, "phone-link working | checked=0", "phone-link-answers never", "page Recording", "choose Quality = High (160 kbps)", "page General",
          "answer Reset", "click Reset…", "page Recording", "until 5 Standard (96 kbps)", "page Integrations", "phone-link off",
          "sees iCloud did not answer, so this Mac can still be listed in your iCloud", "page General", "click Reset…", "dialog Factory reset Lectern?",
          "phone-link-asked off")

@case("windows", "factory-reset")
def factory_reset(box: Box):
    "Factory reset puts every setting, sign-in and agent back, and keeps recordings, transcripts, word lists, downloads and the folder."
    library(box)
    drive(box, *CHANGE, "click Customize menu…", "click Quit")
    clients(box)
    set_up(box, when="plugged", host="me@gpu", claudeSort=True, claudeNotes=True, overnight="skip",
           advanced={"SETTLE_SECONDS": "30", "DRAFT_DAYS": "5"})
    install_agents(box, CLASSIFIER="haiku", NOTES="1", ONLY_ON_AC="1", TRANSCRIBE_WHEN="plugged", ACCURATE_HOST="me@gpu", NIGHT_START="0",
                   NIGHT_END="0", SETTLE_SECONDS="30", DRAFT_DAYS="5")
    box.json("naming.json", {"preset": "course-number"})
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    box.json("work/canvas.json", {"url": "https://canvas.example", "user": "Ada", "courses": [], "ignored": []})
    for name in ("canvas-token", "google-calendar-tokens", "google-lectures", "schedule-upload", "classes", "class-list"):
        box.json(f"work/{name}.json", {})
    for name in ("meetings/Inbox/new.m4a", "meetings/Processed/old.m4a", "meetings/Failed/bad.m4a", "meetings/Canvas/Calculus/week 1.txt",
                 "work/2026-12-01 10.00.caf", "fluid-models/v2/model.bin", "hf-hub/models--x/blob"):
        box.write(name, name)
    for name in ("meeting-transcriber-speakers/0123abcd.json", "meeting-transcriber-tries.json"):
        box.json(f"caches/{name}", [])
    kept = ("meetings", "fluid-models", "hf-hub", "caches/meeting-transcriber-tries.json")
    before = {n: (box.root / n).read_bytes() for n in box.files() if n.startswith(kept)}
    dumps = drive(box, "page General", "answer Reset", "click Reset…", "dialog Factory reset Lectern?",
                  "dialog Recordings, transcripts, word lists, downloaded models, and the recordings folder stay.", "wait 300",
                  *CHOICES, "page Models", "page Today")
    same({n: (box.root / n).read_bytes() for n in box.files() if n.startswith(kept)}, before, "recordings, transcripts, word lists and downloads")
    same(box.files(box.work), ["2026-12-01 10.00.caf", "models.json", "setup.json"], "Lectern's own files")
    expect(not (box.caches / "meeting-transcriber-speakers").exists(), "who spoke when in the drafts is still there")
    # As on a new Mac, the Google sign-in of another program (see drive) is not read until someone asks for the calendar.
    same([choices(dumps), page(dumps["General"], "App icon")[0], saved_settings(box)],
         [{**SHIPPED, **FROM_SETUP, "Class times": "Not yet"}, "Amber", {"scheduleCleared": True, "scheduleIsNew": True}], "Settings")
    same(load_json(box.root / "naming.json"), {"preset": "current"}, "the naming scheme")
    shipped = {"CLASSIFIER": "rules", "NOTES": "0"}
    same([{k: v for k, v in agent(box, n).items() if k in keys} for n, keys in
          (("", ("CLASSIFIER", "NOTES", "ONLY_ON_AC", "TRANSCRIBE_WHEN", "SETTLE_SECONDS")),
           (".nightly", ("CLASSIFIER", "NOTES", "ACCURATE_HOST", "NIGHT_START", "NIGHT_END", "SETTLE_SECONDS")),
           (".watchdog", ("DRAFT_DAYS",)))],
         [{**shipped, "ONLY_ON_AC": "0", "TRANSCRIBE_WHEN": "soon"},
          {**shipped, "ACCURATE_HOST": "", "NIGHT_START": "1", "NIGHT_END": "7"}, {}], "the agents")
    setup = load_json(box.work / "setup.json")
    same([setup["completed"], setup["host"], setup["when"], setup.get("advanced", {}), setup["meetingsDir"].removeprefix("/private")],
         [True, "", "soon", {}, str(box.meetings).removeprefix("/private")], "setup.json")
    dump = drive(box, "page Models", "dump")["dump"]
    expect("Using the recommended pair" in page(dump), "the recommended models are not in use")


@case("windows", "factory-reset-classes")
def reset_classes(box: Box):
    "After Factory reset the classes of the old timetable are gone from Schedule and Today, and nothing asks about them."
    uploaded(box)
    dumps = drive(box, *REMOVE_LECTURE, "page Schedule", "dump before", "page General", "answer Reset", "click Reset…", "wait 300",
                  "refresh", "page Schedule", "dump schedule", "page Today", "dump today", env={"TZ": morning()[0]})
    same(said(dumps["before"], "Class times from"), "week.txt · 14 in the next 14 days", "the timetable before the reset")
    today = behind(dumps["today"])
    same([behind(dumps["schedule"])[0], today[0], today[today.index("Schedule") + 1]],
         ["No timetable yet", "Ready", "No timetable yet"], "Schedule, the top of Today, and its classes")


@case("windows", "factory-reset-recording")
def reset_recording(box: Box):
    "Factory reset waits while a recording runs: it says so, resets nothing, and the recording is still saved."
    drive(box, "page Recording", "choose Quality = High (160 kbps)")
    drive(box, "page Today", "record", "wait 1200", "page General", "answer Reset", "click Reset…", "dialog Stop the recording first",
          "page Recording", "chosen Quality = High (160 kbps)", "stop", "wait 1200", env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 10)})
    same(saved_settings(box)["audioQuality"], "high", "the recording quality")
    same([f.rsplit(".", 1)[1] for f in box.files(box.inbox) if f.endswith(".m4a")], ["m4a"], "recordings in the Inbox")


# ---------------------------------------------------------------- Today and Activity


@case("windows", "activity-waiting")
def activity_waiting(box: Box):
    "Activity lists what waits and what failed and says that the GPU host does not answer; both pages have every problem the watchdog finds."
    now = int(time.time())
    box.write("caches/meeting-transcriber.status", f"inbox {now - 900} a.m4a\ninbox {now} gone.m4a\ndraft {now} 1200 Calculus/x.json\n")
    for name in ("one.m4a", "two.wav", "why.txt", ".hidden.m4a"):
        box.write(f"meetings/Failed/{name}", "x")
    for name in ("a.m4a", "Physics/b c.m4a", "a.slot.json", ".hidden.m4a"):   # the Inbox itself counts, not what the last run wrote
        box.write(f"meetings/Inbox/{name}", "x")
    problems = ["a.m4a has waited 3 h in the Inbox", "The transcriber has not finished a run for 2 h"]
    box.write("watchdog.sh", "#!/bin/zsh -f\n" + "".join(f"print {json.dumps(p)}\n" for p in problems))
    install_agents(box, ACCURATE_HOST="me@gpu")
    for name, text in {"a.json": "{}", "b.json": '{"failed": "x"}', "unreachable": ""}.items():
        box.write(f"caches/meeting-transcriber-remote/{name}", text)
    box.write("caches/meeting-transcriber-nightly.ran", "")
    dumps = drive(box, "page Today", "dump today", "page Activity", "dump activity")
    lines = page(dumps["today"])
    same([lines[:4], lines[lines.index("2 recordings failed") + 1]], [["Needs attention", *problems, "Activity"], "one.m4a, two.wav"], "Today")
    activity = dumps["activity"]
    same(page(activity, "", "Now"), ["Needs attention", *problems, "Open log"], "the top of Activity")
    same(page(activity, "Waiting", "one.m4a"), ["b c.m4a", "Arrived just now", "For its draft", "a.m4a", "Arrived 15 min ago", "For its draft",
                                                "x", "Draft just now", "For the accurate pass", "Failed"], "Waiting")
    same(page(activity, "Now", "Waiting"), ["a", "Accurate pass", "On the GPU host"], "Now")
    same(page(activity, "Failed", "Accurate pass"), ["one.m4a", "Moved to Failed", "Try again", "two.wav", "Moved to Failed", "Try again",
                                                     "b", "The GPU host did not finish this lecture.", "Failed"], "Failed")
    same(page(activity, "The GPU host did not finish this lecture.")[1:6],
         ["Accurate pass", "GPU host unreachable, drafts wait (me@gpu), 1 out", "Run now", "Last run", "just now"], "Accurate pass")
    expect("Activity | 2" in activity["sidebar"], f"the sidebar does not count what failed: {activity['sidebar']}")


WATCHDOGS = {"silent": ("exit 1", "The watchdog printed nothing"), "missing": (None, "watchdog.sh is missing")}
for name, (body, says) in WATCHDOGS.items():
    @case("windows", f"attention-watchdog-{name}", args=(body, says))
    def attention_watchdog(box: Box, body, says):
        "A watchdog that cannot answer is a problem on Today, and never silence."
        script = box.root / "watchdog.sh"
        script.write_text(f"#!/bin/zsh -f\n{body}\n") if body else script.unlink()
        lines = page(drive(box, "page Today", "dump")["dump"])
        same([lines[0], lines[1][:len(says)]], ["Needs attention", says], "the top of Today")


@case("windows", "record-menu")
def record_menu(box: Box):
    "The menu beside Record in the toolbar offers every class and a one-off recording, from any page."
    box.json("work/class-list.json", ["Calculus", "Physics"])
    drive(box, "page Activity", "record-menu")
    same(notes(box, "record-menu"), ["Calculus | Physics | One-off Recording | Record System Audio"], "the Record menu")


@case("windows", "attention-unsaved")
def attention_unsaved(box: Box):
    "Recordings a crash left unsaved are counted on Today and left where they are; an empty file is not one."
    names = ["2026-12-01 10.00.caf", "2026-12-02 11.00.m4a"]
    for name in names:
        tone(box.work / name, 2)
    box.write("work/empty.caf", "")
    lines = page(drive(box, "page Today", "dump", "menu")["dump"], "", "Record")
    same([n for n in lines if n.startswith(("Recording, ", "2 s")) or n == "Save"],
         [w for day in ("Tue Dec 1, 10:00", "Wed Dec 2, 11:00") for w in (f"Recording, {day}", "2 s · Not saved yet: Lectern was cut off while it recorded", "Save")],
         "what Today offers")
    expect(all((box.work / n).stat().st_size > 1000 for n in names), "an unsaved recording was touched")


@case("windows", "stop-double-click")
def stop_double_click(box: Box):
    "Stop turns into Record. The second click of a double click on it does not start another recording."
    drive(box, "page Today", "record", "until 5 Stop & save", "wait 1200", "click Stop & save", "until 5 Automatic", "click Record", "wait 300",
          "enabled Record", "refute Stop & save", "wait 1000", "click Record", "until 5 Stop & save", "wait 1200", "stop",
          env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20)})
    same(len([f for f in box.files(box.inbox) if f.endswith(".m4a")]), 2, "recordings: the first, and the one a second later")


@case("windows", "record-on-a-class-page")
def record_on_class_page(box: Box):
    "Record on the page of a class without lectures records that class, and shows the recording that is already running."
    box.json("work/class-list.json", ["Calculus", "Chess", "Physics"])
    box.json("meetings/Transcripts/Physics/2026-09-08 09.00 Physics – units.json", {"engine": "cohere-asr", "class": "Physics", "duration": 60, "turns": []})
    drive(box, "class Calculus", "sees Record Calculus, or drop", "click Record", "wait 1200", "class Chess", "sees Record Chess, or drop", "click Record",
          "sees Stop & save", "stop", env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20)})
    same([f.split(" ", 2)[2] for f in box.files(box.inbox) if f.endswith(".m4a")], ["Calculus.m4a"], "recordings")


@case("windows", "live-words-promised")
def live_words_promised(box: Box):
    "While a recording runs, Today and Activity promise a live transcript only when one is being written."
    from suites.live import ears
    ears(box)
    script = box.write("stub/transcribe_meetings.py", "import os, sys, time\nstop = sys.argv[sys.argv.index('--stop-file') + 1]\n"
                       "for _ in range(600):\n    if os.path.exists(stop): break\n    time.sleep(0.1)\n")
    env = {"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20), "TRANSCRIBER": script}
    for live, today, activity in (("1", "The first words show up here after about two minutes.", "Transcribing finished stretches while the class is going."),
                                  ("0", "No live transcript this time. The recording is transcribed later.", "No live draft this time. The recording is transcribed later.")):
        drive(box, "page Today", "record", "until 5 Stop & save", "wait 1100", f"sees {today}", "page Activity", f"sees {activity}", "stop",
              env={**env, "LIVE_DRAFT": live})


FOLLOWS = """import os, sys, time
def value(name): return sys.argv[sys.argv.index(name) + 1]
place = value("--publish")
with open(os.environ["PUBLISHED"], "a") as said: said.write(place + "\\n")
def publish():
    os.makedirs(os.path.dirname(place), exist_ok=True)
    with open(place, "w") as f: f.write("every word")
publish()
for _ in range(600):
    if os.path.exists(value("--stop-file")): break
    time.sleep(0.05)
time.sleep(1.2)
publish()
with open(value("--cache"), "w") as f: f.write("{}")
"""
for name, first, steps in (
        ("first-question", True, ["click This Mac only", "click Continue", "until 5 Which model?", "stop"]),
        ("first-question-after-stop", True, ["stop", "click This Mac only", "click Continue", "until 5 Which model?"]),
        ("another-folder", False, ["click This Mac only", "click Continue", "until 5 Which model?", "click Save", "wait 300", "stop"])):
    @case("windows", f"live-words-{name}", args=(first, steps))
    def live_words_follow(box: Box, first: bool, steps: list):
        "The words of a lecture stay out of the recordings folder until someone has said which it is, and don't stay behind in one that is no longer used."
        from suites.live import ears
        ears(box)
        install_agents(box)
        set_up(box)
        if first:
            for job in box.agents.glob("*.plist"):
                job.unlink()
            set_up(box, completed=False, save="icloud", meetingsDir="")
        said = box.out / "published.txt"
        drive(box, "page General", "click Set up…", "sees Where should recordings go?", "record", "wait 1500", *steps, "wait 2500",
              env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20), "LIVE_DRAFT": "1", "PUBLISHED": said,
                   "TRANSCRIBER": box.write("stub/transcribe_meetings.py", FOLLOWS)})
        same([short(p) for p in said.read_text().split()], [short((box.work if first else box.meetings) / "live-draft.json")], "where the words can be read")
        same([str(p) for top in (box.work, box.meetings, box.home) for p in top.rglob("live-draft.json*")], [], "the words that are left")
        inbox = [re.sub(r"^\d{4}-\d\d-\d\d \d\d\.\d\d ", "", f) for f in box.files(box.home / "Documents/Lectern/Inbox")]
        same([f for f in inbox if not f.endswith((".marks.json", ".capture.json"))], ["Meeting.draft.json", "Meeting.m4a", "Meeting.m4a.ready"],
             "the recording in the new folder")


@case("windows", "saved-line-ends")
def saved_line_ends(box: Box):
    "After Stop, Today says that the recording is saved and being transcribed, until its draft is ready."
    def announce():
        box.until("nothing was saved", lambda: list(box.inbox.glob("*.m4a")), 20)
        time.sleep(1.5)
        told = box.json("told.json", {"name": next(box.inbox.glob("*.m4a")).name, "title": "Limits", "transcript": "", "finished": time.time()})
        told.rename(box.caches / "meeting-transcriber.ready")
    writer = Thread(target=announce)
    writer.start()
    drive(box, "open-window", "page Today", "record", "until 5 Stop & save", "wait 1200", "stop", "until 5 transcribing in the background",
          "until 10 Draft transcript ready", "refresh", "refute transcribing in the background", env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20)})
    writer.join()


@case("windows", "accurate-active")
def accurate_active(box: Box):
    "While another process runs the accurate pass, Activity says so and does not offer to start a second one."
    with open(box.caches / "meeting-transcriber-nightly.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        dump = drive(box, "page Activity", "disabled Running…", "dump")["dump"]
    same(page(dump, "Now")[:3], ["Accurate pass", "On this Mac", "Processing"], "what Activity says is going on")
    drive(box, "page Activity", "enabled Run now")


RUNS = {"done": ('print("2026-12-21 10:00:00 accurate pass: upgraded 2 transcript(s), 0 draft(s) left")',
                 "Accurate pass: upgraded 2 transcript(s), 0 draft(s) left"),
        "no-audio": ('print("2026-12-21 10:00:00 accurate pass: no audio for a (x.m4a), skipping")', "Accurate pass finished: no audio for 1 draft"),
        "one-failed": ('print("2026-12-21 10:00:00 accurate pass FAILED 2026-09-07 10.00 Calculus: no memory")',
                       "Accurate pass FAILED 2026-09-07 10.00 Calculus: no memory"),
        "crash": ('raise SystemExit("no disk space")', "Accurate pass failed: see the log"),
        "killed": ('print("2026-12-21 10:00:00 accurate pass: 2026-09-07 10.00 Calculus (cohere, class: Calculus)")\ntime.sleep(0.3)\n'
                   "os.kill(os.getpid(), 9)", "Accurate pass failed: see the log")}
for name, (body, says) in RUNS.items():
    @case("windows", f"accurate-run-{name}", args=(body, says, name))
    def accurate_run(box: Box, body, says, name):
        "A pass started from Activity is shown while it runs, and then what came of it; the log has its output."
        script = box.write("stub/transcribe_meetings.py", "import atexit, json, os, sys, time\natexit.register(time.sleep, 0.2)\n"
                           f"json.dump(sys.argv[1:], open({str(box.out / 'args.json')!r}, 'w'))\ntime.sleep(2)\n{body}\n")
        dumps = drive(box, "open-window", "page Activity", "click Run now", "until 5 Running…", "disabled Running…", "dump during",
                      "until 15 Run now", "enabled Run now", "wait 1000" if name == "killed" else f"until 5 {says}", "dump after",
                      env={"TRANSCRIBER": script})
        during = page(dumps["during"], "Now")
        same(during[:3], ["Accurate pass", "On this Mac", "Processing"], "Now while it runs")
        # The first is what a click says, the second what the next look at the pipeline says.
        said_so = during[during.index("Running…") + 1]
        expect(said_so in ("Accurate pass running", "The accurate pass is running."), f"beside the button while it runs: {said_so}")
        same(page(dumps["after"], "Run now")[0], says, "what came of it")
        same(load_json(box.out / "args.json"), ["--nightly", "--force"], "how the pipeline was started")
        log = (box.home / "Library/Logs/meeting-transcriber.log").read_text()
        expect(body.split('"')[1] in log, f"the log says {log!r}")


@case("windows", "accurate-run-client-before-host")
def accurate_run_client(box: Box):
    "With a GPU host and a cloud client, Run now asks the client itself. The nightly agent would leave out a lecture in which the client heard nothing."
    install_agents(box, ACCURATE_HOST="me@gpu")
    clients(box, accurate="c1")
    script = box.write("stub/transcribe_meetings.py", "import json, os, sys, time\n"
                       f"json.dump([*sys.argv[1:], os.environ.get('ACCURATE_HOST')], open({str(box.out / 'args.json')!r}, 'w'))\ntime.sleep(1)\n")
    drive(box, "open-window", "page Activity", "click Run now", "until 5 Running…", "until 15 Run now", env={"TRANSCRIBER": script})
    same(load_json(box.out / "args.json"), ["--nightly", "--force", "me@gpu"], "how the pipeline was started")


@case("windows", "accurate-place-off")
def accurate_place_off(box: Box):
    "Activity does not promise an overnight pass when the accurate pass is turned off, with Fast drafts only, or before the first questions are answered."
    def where() -> list[str]:
        return page(drive(box, "page Activity", "dump")["dump"], "Accurate pass")[:2]
    same(where()[0], "On this Mac, overnight on power", "with no choice saved")
    (box.work / "models.json").unlink()
    box.json("work/setup.json", {"completed": False, "notNow": True, "fastModel": "cohere-nano", "accurateModel": "cohere2"})
    same(where(), ["Waits until setup is finished", "Choose Finish setting up Lectern… in the menu bar."], "after Not now")
    box.json("work/models.json", {"fast": "v2", "accurate": "cohere2"})
    same(where()[0], "On this Mac, overnight on power", "with a model picked on the Models page since")
    box.json("work/setup.json", {"completed": True, "fastModel": "cohere-nano", "accurateModel": "cohere2"})
    same(where()[0], "On this Mac, overnight on power", "with the questions answered")
    install_agents(box, NIGHT_START="0", NIGHT_END="0")
    dumps = drive(box, "page Activity", "dump activity", "page Models", "dump models")
    same((page(dumps["activity"], "Accurate pass")[:2], page(dumps["models"], "Accurate pass")[0]),
         (["Fast drafts only", "The accurate version is made only when you press Run now."], "Only when you press Run now on Activity."), "with Fast drafts only")
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    same(where(), ["Off", "The draft is the transcript."], "with the pass switched off")


@case("windows", "accurate-place-cloud")
def accurate_place_cloud(box: Box):
    "Activity names the cloud client that does the accurate pass, and when."
    clients(box, accurate="c1")
    same(page(drive(box, "page Activity", "dump")["dump"], "Accurate pass")[0], "On Groq, as soon as a draft is ready", "where the pass runs")


# ---------------------------------------------------------------- Lectures


LIMITS = "meetings/Transcripts/Calculus/2026-09-07 10.00 Calculus – limits"


SEPTEMBER = "# September" if dt.date.today().year == 2026 else "# September 2026"   # the list names the year of another year's months


def limits(box: Box) -> None:
    """A finished lecture with everything a lecture can have. Its audio is silent."""
    words = "The limit of x squared is four".split()
    audio = "Processed/2026-09-07 10.00 Calculus.m4a"
    tone(box.meetings / audio, 9, volume=0)
    box.json(f"{LIMITS}.json", {
        "engine": "cohere-asr", "class": "Calculus", "duration": 3700, "audio": audio, "quality": {"rating": "good"},
        "turns": [{"speaker": "Instructor", "start": 0, "end": 4, "text": " ".join(words),
                   "words": [{"text": w, "start": 1.5 + i / 2, "end": 1.9 + i / 2} for i, w in enumerate(words)]},
                  {"speaker": "Student 1", "start": 4, "end": 6, "text": "why is that", "kept_draft": True},
                  {"speaker": "Instructor", "start": 3600, "end": 3605, "text": "because it is continuous"}],
        "marks": [{"t": 3601, "label": "deadline"}, {"t": 2, "label": "this matters"}],
        "chapters": [{"turn": 0, "heading": "Limits"}, {"turn": 2, "heading": "Continuity"}],
        "slides": [{"turn": 0, "marker": "▸ Slides: week 1, page 4"}]})
    box.write(f"{LIMITS}.md", "# Calculus\n")
    box.write(f"{LIMITS}.notes.md", "# Study notes\n\nA limit is $x^2$.\n")
    box.json("meetings/Processed/2026-09-07 10.00 Calculus.slides.json", {"files": [{"name": "week 1.pdf", "stored": "week 1.pdf"}]})


@case("windows", "lecture-read")
def lecture_read(box: Box):
    "An open lecture shows its chapters, slides, speakers, marks and maths in order of time, and a word seeks the recording to itself."
    limits(box)
    dump = drive(box, "resize 1200x800", "page Lectures", "rows 1", "open-lecture 0", "dump")["dump"]
    same(dump["list"], [SEPTEMBER, "limits | Calculus · Mon Sep 7 · 1 h 2 min"], "the list")
    same(reader(dump), ["Limits", "▸ Slides: week 1, page 4", "Instructor", "00:00 The limit of x² is four", "00:02 This matters", "Student 1",
                        "00:04 [unclear] why is that", "Continuity", "Instructor", "1:00:00 because it is continuous", "1:00:01 Deadline"],
         "the lecture")
    about = page(dump, "Calculus · Mon Sep 7, 10:00 · 1 h 2 min · Audio good · Slides: week 1.pdf")
    same(about[:about.index("Chapters")], ["Final", "Transcript", "Notes", "Slides…", "Copy transcript", "Share…", "Show file", "Contents",
                                           "Back 15 seconds", "Play", "Forward 15 seconds", "00:00", "1:01:40", "1×"], "what is above the text")
    same(about[about.index("Chapters"):], ["Chapters", "00:00", "Limits", "1:00:00", "Continuity", "Your marks", "00:02", "This matters",
                                           "1:00:01", "Deadline", "Questions", "00:04", "[unclear] why is that"], "the contents beside the text")


@case("windows", "lecture-slides-without-audio")
def lecture_slides_without_audio(box: Box):
    "A lecture whose recording is gone shows the slides beside its transcript, and one whose recording comes back shows those beside the recording."
    limits(box)
    box.json(f"{LIMITS}.slides.json", {"files": [{"name": "week 2.pdf", "stored": "week 2.pdf"}]})
    box.write(f"{LIMITS}.slides/week 2.pdf", "slides")
    audio, away = box.meetings / "Processed/2026-09-07 10.00 Calculus.m4a", box.root / "away.m4a"
    file = box.root / f"{LIMITS}.json"
    # The search leaves this lecture alone in the list. The list is one step behind both times: it still names the recording
    # that is gone, and then none although it is back.
    dumps = drive(box, "page Lectures", "search continuous", "open-lecture 0", "dump with", f"shell mv '{audio}' '{away}'; touch '{file}'", "open-lecture 0", "dump without",
                  "refresh", f"shell mv '{away}' '{audio}'; touch '{file}'", "open-lecture 0", "dump back")
    same({name: [line.split("Slides: ")[1] for line in page(dump) if " · Slides: " in line] for name, dump in dumps.items()},
         {"with": ["week 1.pdf"], "without": ["week 2.pdf"], "back": ["week 1.pdf"]}, "the slides named above the text")


@case("windows", "lecture-seek")
def lecture_seek(box: Box):
    "Clicking the first word of a lecture plays the recording from where that word was said, and Pause stops it there."
    limits(box)
    drive(box, "page Lectures", "open-lecture 0", "enabled Play", "seek-word", "click Pause", "enabled Play")
    steps = load_json(next(box.out.glob("window-*/go/steps.json")))["steps"]
    # The player may be a moment past the word already, and a slow sound device a moment before it.
    word, player = (float(x) for x in re.findall(r"[\d.]+", steps[-3]["note"]))
    expect(word == 1.5 and abs(player - word) < 0.1, f"the word's time and the player's: {steps[-3]['note']}")


@case("windows", "lecture-notes")
def lecture_notes(box: Box):
    "Notes shows the study notes in place of the transcript, and Transcript goes back."
    limits(box)
    dumps = drive(box, "page Lectures", "open-lecture 0", "picked Transcript", "enabled Copy transcript", "dump first", "click Notes", "picked Notes",
                  "enabled Copy notes", "dump notes", "click Transcript", "picked Transcript", "dump back")
    same(reader(dumps["notes"]), ["Study notes", "A limit is x²."], "the page after Notes")
    same(reader(dumps["back"]), reader(dumps["first"]), "the page after Transcript")


FORMULAS = {   # and their words on the page, where the signs _ and ^ are there for a copy but not to be seen
    r"\frac{1}{n(n+1)}": "1/(n(n + 1))",
    r"\frac{GM}{r(r+h)}": "GM/(r(r + h))",
    r"\frac{1}{f(x)}": "1/f(x)",
    r"\frac{1}{2}(x+1)": "1/2 (x + 1)",
    r"2\sqrt[3]{x}": "2 ³√x",
    r"\int_{(0,1]}\frac{1}{x}\,dx = \infty": "∫_((0,1]) 1/x dx = ∞",
    r"X_n \overset{d}{\to} X": "X_n →^d X",
    r"\underset{\theta}{\arg\max}\, L(\theta)": "arg max_θ L(θ)",
    r"a \stackrel{?}{=} b": "a =^? b",
    r"p \not\!\!\Longrightarrow q": "p ⇏ q",
    r"\text{10\% off}": "10% off",
    r"i += 1": "i += 1",
    r"f: A -> B": "f: A -> B",
    r"f(x) = \begin{cases} x & x > 0 \\ -x & x \le 0 \end{cases}": "f(x) = { x, x > 0; -x, x ≤ 0",
    "|x| = \\begin{cases} x & \\text{if } x \\ge 0 \\\\\n-x & \\text{otherwise} \\end{cases}": "|x| = { x if x ≥ 0; -x otherwise",   # over two lines
    r"x_a\not_b": "x_a_b"}   # not LaTeX, and it ended the app once


@case("windows", "lecture-notes-maths")
def notes_maths(box: Box):
    "A formula in the study notes says what was written, on one line or on two, and one that is broken is no crash."
    limits(box)
    box.write(f"{LIMITS}.notes.md", "# Study notes\n\n" + "".join(f"- ${latex}$\n" for latex in FORMULAS))
    dump = drive(box, "page Lectures", "open-lecture 0", "click Notes", "dump")["dump"]
    shown = [line.removeprefix("• ") for line in reader(dump)[1:]]
    same(len(shown), len(FORMULAS), "formulas on the page")
    same({latex: line for latex, line in zip(FORMULAS, shown) if line != FORMULAS[latex]}, {}, "formulas that say something else")


@case("windows", "lecture-notes-long-formula")
def notes_long_formula(box: Box):
    "A formula as long as a page does not hold up the window."
    limits(box)
    box.write(f"{LIMITS}.notes.md", "# Study notes\n\n$" + "x^2+" * 2000 + "1$\n")
    drive(box, "page Lectures", "open-lecture 0", "click Notes", "picked Notes")
    untimed()
    clicked = next(s for s in load_json(next(box.out.glob("window-*/go/steps.json")))["steps"] if s["step"] == "click Notes")
    expect(clicked["cpuMs"] < 2000, f"Notes took {clicked['cpuMs']} ms of work")


NOTHING = ["This recording has no transcript text yet."]
DAMAGED = {
    "cut off, with its Markdown": ('{"engine":"cohere-asr","turns":[{"te', ["words from the Markdown"]),
    "empty": ("", NOTHING),
    "a list": ("[1, 2]", NOTHING),
    "all null": ('{"engine":null,"class":null,"turns":null,"marks":null,"chapters":null,"duration":null}', NOTHING),
    "odd types": ('{"duration":"12","turns":[{"speaker":null,"start":"1.5","text":"odd"},{"text":" "},7],"marks":[{"label":"m"},{"t":3}],'
                  '"chapters":[{"turn":9,"heading":"Beyond"}]}', None),
    "an old draft": ('{"turns":[{"speaker":"SPEAKER_00","start":0,"end":3,"text":"[unclear] from version one"}]}',
                     ["SPEAKER_00", "00:00 [unclear] from version one"])}


@case("windows", "lecture-damaged")
def lecture_damaged(box: Box):
    "A transcript that is cut off, empty or from an old version still has its row and opens to what can be read, not to a crash."
    for day, (name, (text, _)) in enumerate(DAMAGED.items(), 1):
        box.write(f"meetings/Transcripts/Calculus/2026-09-{day:02d} 10.00 Calculus – {name}.json", text)
    box.write("meetings/Transcripts/Calculus/2026-09-01 10.00 Calculus – cut off, with its Markdown.md",
              "# Calculus\n\n---\n\nwords from the Markdown\n")
    newest_first = list(reversed(DAMAGED))
    dumps = drive(box, "page Lectures", *(s for i in range(len(DAMAGED)) for s in (f"open-lecture {i}", f"dump {i}")))
    same([r.split(" | ")[:2] for r in dumps["0"]["rows"]], [[n, "Draft"] for n in newest_first], "rows")
    for i, name in enumerate(newest_first):
        want = DAMAGED[name][1]
        if want:
            same(reader(dumps[str(i)]), want, f"the lecture that is {name}")


@case("windows", "lecture-list")
def lecture_list(box: Box):
    "The list is newest first across classes, under the day or month, undated ones last, without kept drafts; a class shows its own, and so do the unsorted."
    turns = {"turns": [{"speaker": "A", "start": 0, "end": 1, "text": "hello"}]}
    for name, engine in {"Physics/2026-09-08 09.00 Physics – units": "qwen3-asr", "Calculus/2026-09-08 10.00 Calculus – chain rule": "",
                         "Physics/2026-09-07 Physics – no time": "cloud-asr", "Calculus/2025-08-30 10.00 Calculus": "cloud-asr",
                         "voice memo": "import", "2026-09-09 08.00 Coffee": "cohere-asr", "Calculus/2026-09-06 10.00 Calculus": "cohere-asr"}.items():
        box.json(f"meetings/Transcripts/{name}.json", {"engine": engine, **turns})
    box.json("meetings/Transcripts/Calculus/2025-08-30 10.00 Calculus.fast.json", turns)
    recent = [dt.datetime.now() - dt.timedelta(days=d) for d in (0, 1, 3)]
    for day in recent:
        box.json(f"meetings/Transcripts/Chess/{day:%Y-%m-%d} 00.00 Chess.json", {"engine": "cohere-asr", **turns})
    dumps = drive(box, "page Lectures", "dump all", *(s for c in ("Unsorted", "Physics") for s in (f"class {c}", f"dump {c}")))
    same(dumps["all"]["list"], ["# Today", "Chess | Chess · 00:00", "# Yesterday", "Chess | Chess · 00:00",
                                "# Last 7 days", f"Chess | Chess · {recent[2]:%a} 00:00",
                                SEPTEMBER, "Coffee | Unsorted · Wed Sep 9", "chain rule | Draft | Calculus · Tue Sep 8", "units | Physics · Tue Sep 8",
                                "no time | Physics · Mon Sep 7", "Calculus | Calculus · Sun Sep 6",
                                "# August 2025", "Calculus | Calculus · Sat Aug 30", "# No date", "voice memo | Draft | Unsorted"], "every lecture")
    same([dumps[c]["list"] for c in ("Unsorted", "Physics")],
         [[SEPTEMBER, "Coffee | Wed Sep 9", "# No date", "voice memo | Draft"], [SEPTEMBER, "units | Tue Sep 8", "no time | Mon Sep 7"]], "one class at a time")
    same([window_title(dumps[c]) for c in ("Unsorted", "Physics")], ["Unsorted", "Physics"], "the title of the window")


@case("windows", "class-icon")
def class_icon(box: Box):
    "A class can have an icon in place of its dot, apart from its colour and from other classes; a saved one this version does not know is a dot."
    for name in ("Calculus", "Physics", "Chess"):
        box.write(f"meetings/Transcripts/{name}/2026-09-08 10.00 {name}.json", transcript("hello"))
    preset(box, "classIcons", "-dict", "Physics", "atom", "Chess", "no.such.symbol")
    drive(box, "page Lectures", "class-chosen Calculus = Icon > Dot", "class-chosen Physics = Icon > Atom", "class-chosen Chess = Icon > Dot",
          "class-choose Calculus = Icon > Function", "class-choose Calculus = Colour > Teal", "class-chosen Calculus = Icon > Function",
          "class-chosen Physics = Icon > Atom", "open-lecture 0", "picture icons", "page Today", "picture today",
          "class-choose Physics = Icon > Dot", "class-chosen Calculus = Icon > Function", "class-chosen Calculus = Colour > Teal")


def shelf(box: Box) -> list[str]:
    """Four lectures, newest first as in the list, each with words of its own."""
    names = [f"Calculus/2026-09-0{day} 10.00 Calculus" for day in (8, 7, 6, 5)]
    for name in names:
        box.write(f"meetings/Transcripts/{name}.json", transcript(f"the words of {name[9:19]}"))
    return names


def reading(dump: dict) -> str:
    """The last words of the lecture that is open, without their time."""
    return reader(dump)[-1].split(" ", 1)[1]


@case("windows", "lecture-stays-open-when-one-arrives")
def stays_open_new(box: Box):
    "A new transcript goes on top of the list; the lecture that is being read stays open."
    shelf(box)
    changes(box, {"meetings/Transcripts/Calculus/2026-09-09 10.00 Calculus.json": transcript("the new lecture")})
    dumps = drive(box, "page Lectures", "open-lecture 1", "dump before", "refresh", "dump after")
    same([len(dumps[n]["rows"]) for n in ("before", "after")], [4, 5], "lectures in the list")
    same([reading(dumps[n]) for n in ("before", "after")], ["the words of 2026-09-07"] * 2, "the open lecture")


@case("windows", "lecture-stays-open-in-a-search")
def stays_open_search(box: Box):
    "A search that still lists the lecture being read leaves it open."
    shelf(box)
    dumps = drive(box, "page Lectures", "open-lecture 2", "dump before", "find 2026-09-06", "dump one", "find ", "dump all")
    same([len(dumps[n]["rows"]) for n in dumps], [4, 1, 4], "lectures in the list")
    same([reading(dumps[n]) for n in dumps], ["the words of 2026-09-06"] * 3, "the open lecture")


@case("windows", "lecture-last-of-its-class")
def last_of_its_class(box: Box):
    "When the class that is picked loses its last lecture, the window goes back to all lectures."
    shelf(box)
    changes(box, {}, gone=box.write("meetings/Transcripts/Chess/2026-09-09 10.00 Chess.json", transcript("an opening")))
    dumps = drive(box, "page Lectures", "class Chess", "dump before", "refresh", "dump after")
    same([(window_title(dumps[n]), len(dumps[n]["rows"])) for n in ("before", "after")], [("Chess", 1), ("All Lectures", 4)],
         "the title of the window and the lectures in it")


@case("windows", "lecture-none")
def lecture_none(box: Box):
    "Before the first recording, Lectures says when transcripts will show up and has nothing to click."
    dump = drive(box, "page Lectures", "rows 0", "dump")["dump"]
    same(page(dump), ["No lectures yet", "Record a class, or drop a recording on this window. Its transcript shows up here a few minutes later."],
         "Lectures")


@case("windows", "lecture-upgraded")
def lecture_upgraded(box: Box):
    "Opening a lecture again shows the words the accurate pass has written since the window opened."
    path = box.json("meetings/Transcripts/Calculus/2026-09-07 10.00 Calculus.json",
                    {"turns": [{"speaker": "A", "start": 0, "end": 1, "text": "the draft words"}]})
    box.json("meetings/Transcripts/Calculus/2026-09-06 10.00 Calculus.json", {"turns": []})

    def accurate_pass():
        box.until("the lecture was not opened", lambda: any(box.out.glob("window-*/go/before.dump.json")))
        path.write_text(json.dumps({"engine": "cohere-asr", "turns": [{"speaker": "A", "start": 0, "end": 1, "text": "the accurate words"}]}))
    writer = Thread(target=accurate_pass)
    writer.start()
    dumps = drive(box, "page Lectures", "open-lecture 0", "dump before", "wait 1800", "open-lecture 1", "open-lecture 0", "dump after")
    writer.join()
    same([reading(dumps[n]) for n in ("before", "after")], ["the draft words", "the accurate words"], "the words")


def changes(box: Box, *steps: dict[str, str], gone: Path = Path("/nowhere")) -> None:
    """What the pipeline has written by the first `refresh` of a script, by the second, and so on: {file: text}.
    The file `gone` is taken away with the last of them.
    The app runs the watchdog before it reads any file, so the watchdog here puts them in place."""
    for run, files in enumerate(steps, 2):   # the first run is the one that fills the window at the start
        for name, text in files.items():
            box.write(f"later/{run}/{name}", text)
    box.write("watchdog.sh", f"""#!/bin/zsh -f
run=$(( $(cat {box.root}/runs 2>/dev/null) + 1 ))
print $run > {box.root}/runs
[[ -d {box.root}/later/$run ]] && cp -R {box.root}/later/$run/ {box.root}/
[[ $run == {len(steps) + 1} ]] && rm -f {shlex.quote(str(gone))}
print 'All good.'
""")


def transcript(text: str, **more) -> str:
    return json.dumps({**more, "turns": [{"speaker": "A", "start": 0, "end": 1, "text": text}]})


@case("windows", "refresh")
def refresh(box: Box):
    "While the window is open, the list, the open lecture and Activity follow what the pipeline writes."
    draft, new = (f"meetings/Transcripts/{n}.json" for n in ("Calculus/2026-09-07 10.00 Calculus", "Physics/2026-09-08 09.00 Physics – units"))
    status, now = "caches/meeting-transcriber.status", int(time.time())
    box.write(draft, transcript("the draft words"))
    box.write(status, f"draft {now} 1200 {box.root / draft}\n")
    arrived = box.write("meetings/Inbox/new.m4a", "x")
    changes(box, {draft: transcript("the accurate words", engine="cohere-asr"), status: ""},
            {new: transcript("the new lecture")}, gone=arrived)
    dumps = drive(box, "page Activity", "dump two waiting", "page Lectures", "open-lecture 0", "dump draft", "refresh", "dump accurate",
                  "refresh", "dump new", "page Activity", "dump none waiting")
    final = "Calculus | Calculus · Mon Sep 7"
    same([dumps[n]["rows"] for n in ("draft", "accurate", "new")],
         [["Calculus | Draft | Calculus · Mon Sep 7"], [final], ["units | Draft | Physics · Tue Sep 8", final]], "rows")
    same([reading(dumps[n]) for n in ("draft", "accurate", "new")], ["the draft words", "the accurate words", "the accurate words"], "the open lecture")
    same(page(dumps["two waiting"], "Waiting", "Accurate pass"), ["new.m4a", "Arrived just now", "For its draft",
                                                                  "Calculus", "Draft just now", "For the accurate pass"], "what waits at first")
    expect("Waiting" not in page(dumps["none waiting"]), f"Activity still has something waiting: {page(dumps['none waiting'])}")


@case("windows", "refresh-waits-while-covered")
def refresh_covered(box: Box):
    "A window that nobody can see is not kept up to date every 15 s, and catches up as soon as it can be seen again."
    old, new = (box.root / f"meetings/Transcripts/Physics/2026-09-0{n} 09.00 Physics.json" for n in (7, 8))
    box.write(str(old), transcript("the old lecture"))
    later, sight = box.write("later.json", transcript("the new lecture")), box.write("sight", "seen")
    dumps = drive(box, "page Lectures", "open-window", f"shell echo covered > '{sight}'", "wait 1200", f"shell mv '{later}' '{new}'",
                  "wait 16000", "dump covered", f"shell echo seen > '{sight}'", "wait 6000", "dump seen", env={"LECTERN_TEST_COVERED": sight})
    same([len(dumps[n]["rows"]) for n in ("covered", "seen")], [1, 2], "lectures in the list")


def open_while(box: Box, *arrives: dict[str, str]) -> dict[str, dict]:
    """A finished lecture is open while files arrive: {"0": before, "1": after the first ones, …}"""
    box.write(f"{LIMITS}.json", transcript("the words of one model", engine="qwen3-asr"))
    changes(box, *arrives)
    return drive(box, "page Lectures", "open-lecture 0", "dump 0", *(s for n in range(1, len(arrives) + 1) for s in ("refresh", f"dump {n}")))


@case("windows", "refresh-newer-lecture")
def refresh_newer(box: Box):
    "A lecture that is being read stays open when a newer one arrives above it in the list."
    dumps = open_while(box, {"meetings/Transcripts/Physics/2026-09-08 09.00 Physics.json": transcript("the new lecture")})
    same(len(dumps["1"]["rows"]), 2, "rows after it arrived")
    same(reading(dumps["1"]), "the words of one model", "the open lecture")


@case("windows", "refresh-second-pass")
def refresh_second_pass(box: Box):
    "An open lecture shows the words of a second accurate pass."
    dumps = open_while(box, {f"{LIMITS}.json": transcript("the words of another model", engine="cohere-asr")})
    same(reading(dumps["1"]), "the words of another model", "the open lecture")


def long_lecture(box: Box, word: str, repeats: int) -> str:
    """Forty turns of half a minute. Each starts with its number, and has this word so many times."""
    return json.dumps({"engine": "cohere-asr", "duration": 1200, "audio": str(box.root / "long.wav"), "quality": {"rating": "good"}, "turns": [
        {"speaker": "Instructor", "start": n * 30, "end": n * 30 + 29, "text": f"Turn {n} " + f"{word} " * repeats} for n in range(40)]})


@case("windows", "refresh-keeps-the-place")
def refresh_place(box: Box):
    "When the open lecture is written again, the page stays at what was being said there and the recording plays on, also while the notes are up."
    tone(box.root / "long.wav", 1200, volume=0)
    box.write(f"{LIMITS}.json", long_lecture(box, "short", 20))
    box.write(f"{LIMITS}.notes.md", "# Study notes\n")
    changes(box, {f"{LIMITS}.json": long_lecture(box, "considerably", 60)}, {f"{LIMITS}.json": long_lecture(box, "brief", 10)})
    dumps = drive(box, "page Lectures", "open-lecture 0", "click Play", "scroll-reader Turn 25", "dump before", "refresh", "dump longer",
                  "click Notes", "refresh", "dump notes", "click Transcript", "dump shorter")
    same([word in dumps[n]["reader"] for n, word in (("before", "short"), ("longer", "considerably"), ("notes", "Study notes"), ("shorter", "brief"))],
         [True] * 4, "whether each look shows the text of its time")
    same([re.search(r"Turn \d+", dumps[n]["readerTop"] or "")[0] for n in ("before", "longer", "shorter")], ["Turn 25"] * 3, "the turn at the top of the page")
    same([dumps[n]["playing"] for n in dumps], [True] * 4, "whether it plays")
    times = [dumps[n]["player"] for n in ("before", "longer", "notes", "shorter")]
    expect(0 < times[0] and times == sorted(times), f"playback did not go on from where it was: {times}")


@case("windows", "refresh-under-another-name")
def refresh_renamed(box: Box):
    "When the notes give the open lecture its topic, and so another name, it stays open at the same place and plays on."
    tone(box.root / "long.wav", 1200, volume=0)
    box.write(f"{LIMITS}.json", long_lecture(box, "short", 20))
    box.write("meetings/Transcripts/Physics/2027-09-08 09.00 Physics.json", transcript("another lecture", engine="cohere-asr"))   # higher in the list
    was = LIMITS.removeprefix("meetings/Transcripts/")
    changes(box, {f"{LIMITS} – Rates.json": long_lecture(box, "short", 20), f"{LIMITS} – Rates.notes.md": "# Study notes\n",
                  "meetings/renames.json": json.dumps({was: f"{was} – Rates"})}, gone=box.root / f"{LIMITS}.json")
    dumps = drive(box, "page Lectures", "open-lecture 1", "click Play", "scroll-reader Turn 25", "dump before", "refresh", "dump after")
    same([re.search(r"Turn \d+", dumps[n]["readerTop"] or "none")[0] if "Turn" in (dumps[n]["readerTop"] or "") else dumps[n]["readerTop"] for n in ("before", "after")],
         ["Turn 25"] * 2, "the turn at the top of the page")
    same((dumps["after"]["playing"], "Notes" in page(dumps["after"])), (True, True), "whether it plays, and whether it has its notes")


@case("windows", "refresh-in-a-search")
def refresh_searched(box: Box):
    "A lecture opened from a search stays open when its new words no longer match."
    box.write(f"{LIMITS}.json", transcript("the serum of one model", engine="qwen3-asr"))
    box.write("meetings/Transcripts/Physics/2027-09-08 09.00 Physics.json", transcript("another serum", engine="cohere-asr"))
    changes(box, {f"{LIMITS}.json": transcript("the theorem of another model", engine="cohere-asr")})
    dumps = drive(box, "page Lectures", "search serum", "open-lecture 1", "dump 0", "refresh", "dump 1")
    same([reading(dumps[n]) for n in "01"], ["the serum of one model", "the theorem of another model"], "the open lecture")


@case("windows", "odd-transcripts")
def odd_transcripts(box: Box):
    "The list and the search leave out the words of a transcript without reading less strictly: damage in there still counts, and an unusual file is read whole."
    word = '{"text": "w", "start": 0.12}'
    whole = '{"class": "Calculus", "all_turns": [], "turns": [{"text": "a needle here", "words": [%s]}], "duration": 3000}'
    read = {"plain": whole % word, "pair": whole % r'{"text": "\ud835\udc65 \" ]}"}', "accent": whole % '{"text": "é"}', "comma": whole % f"{word},",
            "exponent": whole % "1e5, 1e-5", "mark": "\ufeff" + whole % word, "escaped key": (whole % word).replace('"words"', r'"w\u006frds"').replace('"turns"', r'"t\u0075rns"'),
            "twice": (whole % word).replace('"duration"', '"turns": [{"text": "a needle too"}], "duration": 3000, "duration"')}
    refused = {"cut short": (whole % word)[:70], "two commas": whole % f"{word},,", "no colon": whole % '{"text" "w"}', "zero": whole % "01", "minus": whole % "1-2", "too large": whole % "1e999", "too small": whole % "1e-9999",
               "half a pair": whole % r'"\ud835"', "escape": whole % r'"\q"', "line break": whole % '"\n"', "after the end": whole % word + "}", "deep": whole % ("[" * 600 + "]" * 600),
               "empty": "", "a list": f"[{whole % word}]"}
    for name, text in (read | refused).items():
        box.write(f"meetings/Transcripts/Calculus/2026-09-07 10.00 Calculus – {name}.json", text)
    dumps = drive(box, "page Lectures", "dump all", "search needle", "dump found")
    names = {n: [row.split(" | ")[0] for row in dumps[n]["rows"] if n == "found" or row.endswith("50 min")] for n in dumps}
    same(len(dumps["all"]["rows"]), len(read | refused), "how many are listed")
    same(sorted(names["all"]), sorted(read), "listed with their length")
    same(sorted(names["found"]), sorted(read), "found by a word said in them")


def odd_letters(box: Box, texts: dict[str, dict]) -> None:
    """A lecture each, newest first: {its topic: its turn}."""
    for n, (topic, turn) in enumerate(texts.items()):
        box.json(f"meetings/Transcripts/Calculus/2026-09-{20 - n:02d} 10.00 Calculus – {topic}.json",
                 {"engine": "cohere-asr", "turns": [{"speaker": "A", "start": 0, "end": 1, **turn}]})


@case("windows", "search-words-around-the-match")
def search_words(box: Box):
    "A search shows the words around the first match with the match in bold, also after letters that get longer or shorter in lower case."
    long = "one two three four five six seven eight "
    odd_letters(box, {
        "plain": {"text": f"{long}Derivative of x {long * 4}"},
        "longer": {"text": f"İİİİ {long}DERIVATIVE of it"},            # İ is two letters in lower case
        "shorter": {"text": f"300 \u212a, 2 \u2126, 5 \u212b {long}derivative of it"},   # the signs for kelvin, ohm and angstrom
        "accents": {"text": f"Bézier’s naïve cafe\u0301 {long}derivative’s"},
        "maths": {"text": "Nothing else", "math": "The rate $\\frac{d}{dx} x^2$ is a derivative"},
        "sharp": {"text": "Die Straße und die Gasse"},
        "ligature": {"text": "The \ufb01nal field"},
    })
    dumps = drive(box, "page Lectures", "search derivative", "dump derivative", "search ss", "dump ss", "search fi", "dump fi",
                  "search é", "dump accent", "search frac", "dump frac", "search ;", "dump none")
    # What the plain search of the whole text showed, before there was a faster one.
    same(dumps["derivative"]["found"], [
        "…five six seven eight «Derivative» of x one two three four five six seven eight one two three four five six seven eight one ",
        "…five six seven eight «DERIVATIVE» of it",
        "…five six seven eight «derivative» of it",
        "…five six seven eight «derivative»’s",
        "…rate d/dx x² is a «derivative»"], "derivative")
    same(dumps["ss"]["found"], ["Die Stra«ß»e und die Gasse"], "ss")
    same(dumps["fi"]["found"][-1], "The «\ufb01»nal field", "fi")
    same(dumps["accent"]["found"], ["B«é»zier’s naïve cafe\u0301 one two three four five six seven eight derivative’s"], "é")
    same(dumps["frac"]["found"], ["…The rate $\\«frac»{d}{dx} x^2$ is a derivative"], "frac")
    same(dumps["none"]["found"], [], "a semicolon")


@case("windows", "search-marks-the-page")
def search_marks(box: Box):
    "A search marks each match in the open lecture, and the formulas of a turn that says it where the page has maths. The page goes to the first one, near the start, far down or at the end."
    turns = [{"speaker": "Instructor", "start": n * 10, "end": n * 10 + 9, "text": f"Turn {n} goes on with the same thing."} for n in range(400)]
    turns[0]["text"] = "Turn 0 has the Serum and the serum."
    turns[5]["text"] = "Turn 5 says x squared and then plus."
    turns[6]["text"] = "Turn 6 says squared alone."
    turns[300]["text"] = "Turn 300 has the theorem."
    turns[399]["text"] = "Turn 399 has the corollary."
    box.json(f"{LIMITS}.json", {"engine": "cohere-asr", "duration": 4000, "turns": turns})
    dumps = drive(box, "page Lectures", "open-lecture 0", "search serum", "dump serum", "search squared", "dump squared", "search x squared", "dump formula",
                  "search ^2", "dump latex", "search theorem", "dump theorem", "search corollary", "dump corollary", "search nowhere", "dump nowhere")
    same({n: dumps[n]["marked"] for n in dumps}, {
        "serum": ["Serum", "serum"], "squared": ["x\u00b2", "squared"], "formula": ["x\u00b2"], "latex": ["x\u00b2"],
        "theorem": ["theorem"], "corollary": ["corollary"], "nowhere": []}, "what is marked")
    same(dumps["serum"]["readerTop"], "", "the line at the top for a match near the start")
    for name, turn in (("theorem", 300), ("corollary", 399)):
        top = re.search(r"Turn (\d+)", dumps[name]["readerTop"] or "")
        expect(top and turn - 25 < int(top[1]) < turn, f"the page for {name}, in turn {turn}, starts at {dumps[name]['readerTop']!r}")


@case("windows", "search-while-reading")
def search_while_reading(box: Box):
    "Until the lectures are read a search lists those with the word in their title, and what was open stays open. Then come the rest."
    odd_letters(box, {"open": {"text": "serum here"}, "other": {"text": "nothing"}, "serum": {"text": "a theorem"}, "last": {"text": "serum there"}})
    dumps = drive(box, "page Lectures", "open-lecture 1", "dump before", "start-search serum", "dump early", "finish-search", "dump late")
    same([[line.split(" | ")[0] for line in dumps[n]["list"]] for n in ("early", "late")],
         [["# Searching…", "serum"], ["# 3 lectures", "open", "serum", "last"]], "the list")
    same([dumps[n]["found"] for n in ("early", "late")], [[], ["«serum» here", "«serum» there"]], "the words in the rows")
    same([reading(dumps[n]) for n in ("before", "early", "late")], ["nothing", "nothing", "serum here"], "the open lecture")


@case("windows", "search-typed-on")
def search_typed_on(box: Box):
    "What was typed last is what is found, though the lectures were still being read for something else. A list with no title to show stays as it was."
    odd_letters(box, {"one": {"text": "the serum"}, "two": {"text": "the theorem"}, "three": {"text": "the theorem again"}})
    dumps = drive(box, "page Lectures", "open-lecture 2", "dump before", "start-search serum", "start-search ", "wait 500", "dump late")
    same((dumps["late"]["list"], reading(dumps["late"])), (dumps["before"]["list"], "the theorem again"), "the list after the search was cleared")
    # This one takes about a second to read, so the second search comes in the middle of it.
    box.json("meetings/Transcripts/Calculus/2026-09-01 10.00 Calculus – long.json", {"engine": "cohere-asr", "turns": [
        {"speaker": "A", "start": n, "end": n + 1, "text": "so we go on with this " * 250} for n in range(300)]})
    dumps = drive(box, "page Lectures", "open-lecture 2", "dump before", "start-search serum", "dump early", "start-search theorem", "dump typed on", "finish-search", "dump late")
    same(dumps["early"]["list"], dumps["before"]["list"], "the list while the lectures are read")
    expect(dumps["typed on"]["list"][0] != "# 2 lectures", "the lectures were read before the second search, so this says nothing about it")
    same([line.split(" | ")[0] for line in dumps["late"]["list"]], ["# 2 lectures", "two", "three"], "the list")
    same(dumps["late"]["found"], ["the «theorem»", "the «theorem» again"], "the words in the rows")
    same(reading(dumps["late"]), "the theorem again", "the open lecture")


@case("windows", "refresh-notes")
def refresh_notes(box: Box):
    "An open lecture offers its study notes once they are written."
    dumps = open_while(box, {f"{LIMITS}.notes.md": "# Study notes\n"})
    same(["Notes" in page(dumps[n]) for n in ("0", "1")], [False, True], "whether there is a Notes tab, before and after")


# ---------------------------------------------------------------- the windows Settings opens


OPENED = {"Set up…": 2, "Rerun onboarding…": 5, "Advanced settings…": 1, "Edit naming scheme…": 1, "Customize menu…": 1}


def laid_out(box: Box, count: int) -> None:
    """Every page was looked at in both looks, and none has a fault."""
    pages = list(box.out.glob("window-*/go/*.audit.json"))
    same(len(pages), 2 * count, "pages looked at")
    same([p.name for p in pages if load_json(p)["look"] != p.name.split()[0]], [], "pages in the other look")
    found = {p.name: faults(p) for p in pages}
    same({name: f for name, f in found.items() if f}, {}, "layout faults")


for title, count in OPENED.items():
    @case("windows", f"layout-{title.lower().replace(' ', '-').removesuffix('…')}", args=(title, count))
    def opened_layout(box: Box, title, count):
        "In light and in dark, no text in the window is cut off, faint, outside it or on top of another, and every button has a name."
        set_up(box)
        for look in ("light", "dark"):
            steps = [s for n in range(1, count + 1) for s in ("click Continue", f"audit {look} {n}")][1:]
            pane = {"Edit naming scheme…": "Recording", "Customize menu…": "Menu bar"}.get(title, "General")
            drive(box, f"appearance {look}", f"page {pane}", f"click {title}", *steps)
        laid_out(box, count)


@case("windows", "layout-choices")
def choices_layout(box: Box):
    "The same holds for the choices on General: with a class being added, with a login that is none, and with another machine."
    set_up(box)
    for look in ("light", "dark"):
        drive(box, f"appearance {look}", "page General", "click Add a class", f"audit {look} 1",
              "choose Accurate pass = Another machine", "type name@host = not a login", f"audit {look} 2",
              "type name@host = student@workstation.physics.example.edu", f"audit {look} 3", "choose Accurate pass = This Mac")
    laid_out(box, 3)


@case("windows", "layout-first-setup")
def first_layout(box: Box):
    "The same holds on a new Mac, for its two questions and for the walkthrough with the download line under it."
    for look in ("light", "dark"):
        set_up(box, completed=False)
        drive(box, f"appearance {look}", "page General", "click Set up…", f"audit {look} 1", "click Continue", "until 5 Which model?", f"audit {look} 2",
              *(s for n in range(3, 8) for s in ("click Continue", f"audit {look} {n}")), "sees Everything Lectern needs is on this Mac.", "click Open Lectern")
    laid_out(box, 7)


# ---------------------------------------------------------------- the reminder, the menu, an import


def notes(box: Box, step: str) -> list[str]:
    """What the steps of one kind noted, over all scripts so far, in order."""
    runs = sorted(box.out.glob("window-*/go/steps.json"), key=lambda p: p.stat().st_mtime)
    return [s["note"] for p in runs for s in load_json(p)["steps"] if s["step"].split(" ")[0] == step]


@case("windows", "reminder")
def reminder(box: Box):
    "Twelve minutes into a class Lectern asks once, also over a restart, and Record there records that class."
    start = morning()[1] - dt.timedelta(minutes=12)
    on = f"0, {start:%H:%M}–{start + dt.timedelta(hours=1):%H:%M} · class ·"
    with timetable(box, f"{on} MATH101 lecture L1 · Calculus · Hall 1", f"{on} PHYS110 lecture L1 · Physics · Lab 2") as (env, _):
        env["LECTERN_FILE_MIC"] = tone(box.root / "tone.wav", 20)
        drive(box, *read_classes(box), "remind Not now", env=env)
        drive(box, *read_classes(box), "remind Record", "wait 1200", "stop", "remind", env=env)
    asked = [f"Record the {c} lecture? | Started {start:%H:%M} in {room} · saved as “{name}” | Not now | Record"
             for c, room, name in (("MATH101", "Hall 1", "Calculus"), ("PHYS110", "Lab 2", "Physics"))]
    same(notes(box, "remind"), [*asked, ""], "what the reminder said each time")
    same([f[17:] for f in box.files(box.inbox) if f.endswith((".m4a", ".slot.json"))], ["Physics.m4a", "Physics.slot.json"], "recordings")


@case("windows", "menu-warning")
def menu_warning(box: Box):
    "The menu bar menu warns about a recording that the lid cut short, and not about one that was stopped."
    sound = tone(box.root / "tone.wav", 20)
    drive(box, "page Today", "open-window", "record", "wait 1200", "stop", "until 10 transcribing in the background", "menu", env={"LECTERN_FILE_MIC": sound})
    lid = box.write("lid", "open")
    drive(box, "page Today", "record", "wait 1200", f"shell echo closed > '{lid}'", "wait 1500", "menu", env={"LECTERN_FILE_MIC": sound, "LECTERN_TEST_LID": lid})
    idle = "●  Record | Record system audio | One-off recording"
    same(notes(box, "menu"), [f"{idle} | Open Lectern | Quit", f"{idle} | ⚠  Recording stopped: lid closed | Open Lectern | Quit"], "the menu")


@case("windows", "transfer-skip")
def transfer_skip(box: Box):
    "A lecture left out with Skip is not imported from another app's export, and the others are."
    for name in ("Calc", "Physics"):
        tone(box.root / f"export/{name}_otter_ai.mp3", 2)
        box.write(f"export/{name}_transcript.txt", f"Fri, Sep 25, 2026 11:12AM • 47:08\nSpeaker 1  00:01\nThe {name} words.\n")
    drive(box, "page Integrations", f"drop Drop an export here = {box.root / 'export'}", "until 20 2 lectures recognised", "click Skip", "sees skipped",
          "click Import", "until 20 Import finished.", "sees Imported 1 lecture.")
    same(sorted({name for f in box.files(box.inbox) for name in ("Calc", "Physics") if name in f}), ["Physics"], "lectures in the Inbox")


@case("windows", "transfer-failed")
def transfer_failed(box: Box):
    "An import that fails is named with the reason, what else was in the export is imported, and the failed file is listed under Activity."
    box.write("export/Empty.vtt", "WEBVTT\n")
    box.write("export/Good.vtt", "WEBVTT\n\n00:01.000 --> 00:03.000\nWelcome.\n")
    box.write("export/meeting_saved_chat.txt", "14:02:11\t From Jane Doe : Here is the link\n")
    dumps = drive(box, "page Integrations", f"drop Drop an export here = {box.root / 'export'}", "until 20 2 lectures recognised", "sees Left out: a chat, not what was said",
                  "click Import", "until 30 Import finished.", "sees Imported 1 lecture.",
                  "sees Could not import Empty: no words in Empty.vtt. Its file is in the Failed folder.", "page Activity", "until 20 Moved to Failed", "dump")
    expect("Empty" in page(dumps["dump"]), page(dumps["dump"]))
    same(sorted(p.name for p in box.transcripts.glob("*.md")), ["Good.md"], "the lectures")


@case("windows", "transfer-pair")
def transfer_pair(box: Box):
    "A transcript that no name joins to a recording can be given to it in the preview, and taken away again. It is then no lecture of its own."
    say = "WEBVTT\n\n00:01.000 --> 00:03.000\n{}\n".format
    for name in ("Monday", "Tuesday"):
        tone(box.root / f"export/{name}.m4a", 2)
    box.write("export/Tuesday.vtt", say("Tuesday's words."))
    box.write("export/first talk.vtt", say("The first talk."))
    box.write("export/notes.txt", "Bring the model.")
    dumps = drive(box, "page Integrations", f"drop Drop an export here = {box.root / 'export'}", "until 20 3 lectures recognised", "dump before",
                  "choose Monday = first talk.vtt", "choose Tuesday = No transcript", "sees Left out: taken away from its recording",
                  "choose Monday = Tuesday.vtt", "dump swapped", "choose Monday = first talk.vtt", "dump after", "click Import", "until 20 Import finished.")
    same([{c["row"]: c["value"] for c in dumps[when]["controls"] if c["row"] in ("Monday", "Tuesday", "first talk") and c["kind"] == "NSPopUpButton" or c["row"] == "first talk" and c["name"] == "Skip"}
          for when in ("before", "swapped", "after")],
         [{"first talk": "0", "Monday": "Pair transcript…", "Tuesday": "Tuesday.vtt"}, {"first talk": "0", "Monday": "Tuesday.vtt", "Tuesday": "Pair transcript…"}, {"Monday": "first talk.vtt", "Tuesday": "Pair transcript…"}], "the rows")
    same([f for f in box.files(box.inbox) if not f.endswith(".ready")], ["Monday.m4a", "Monday_transcript.vtt", "Tuesday.m4a"], "the Inbox")


# ---------------------------------------------------------------- every page at once


@case("windows", "every-page-damaged-files")
def damaged_files(box: Box):
    "With all of its settings files cut off, the window opens, every page says what it says on a new Mac, and no file is replaced."
    pages = [s for name in PAGES for s in (f"page {name}", f"dump {name}")]
    set_up(box)
    new = drive(box, *pages)
    set_up(box, completed=False)   # nothing says any more that Set up… was finished, and General says what waits for it
    new |= drive(box, "page General", "dump General")
    clients(box)
    files = [f"work/{n}.json" for n in ("models", "setup", "cloud-clients", "cloud-keys", "canvas", "canvas-token", "classes", "class-list",
                                        "schedule-upload")] + ["naming.json"]
    for name in files:
        box.write(name, '{"fast": "v2", "preset": "course-number", "clients": [{"id"')
    damaged = drive(box, *pages)
    for name in PAGES:
        same(page(damaged[name]), page(new[name]), name)
    same({(box.root / n).read_text() for n in files}, {'{"fast": "v2", "preset": "course-number", "clients": [{"id"'}, "the damaged files")


@case("windows", "every-page-long-names")
def long_names(box: Box):
    "With long names for the class, a missed one too, the lecture, the speaker, the cloud client and the problems, no text is cut off or on top of another."
    long = "Introduction to the Mathematical Foundations of Engineering Thermodynamics and Kinetics"
    clients(box)
    store = load_json(box.work / "cloud-clients.json")
    store["clients"][0].update(name=long, model="whisper-" + "x" * 70)
    box.json("work/cloud-clients.json", store)
    box.write(f"meetings/Vocab/{long}.txt", "@match: ABC123\n" + "\n".join(f"term {i} of the course" for i in range(60)))
    box.json("work/class-list.json", [long])
    box.json("work/canvas.json", {"url": "https://canvas.long-university-name.example.edu", "user": long, "ignored": [],
                                  "courses": [{"id": 1, "code": "ABC123H1 F LEC0101", "name": long, "className": long}]})
    box.json("work/canvas-token.json", {"token": "x"})
    box.json(f"meetings/Transcripts/{long}/2026-09-07 10.00 {long} – {long}.json", {
        "class": long, "turns": [{"speaker": long, "start": 0, "end": 1, "text": long}], "chapters": [{"turn": 0, "heading": long}],
        "marks": [{"t": 0, "label": long}], "slides": [{"turn": 0, "marker": long}]})
    for folder in ("Inbox", "Failed"):
        box.write(f"meetings/{folder}/2026-09-08 10.00 {long}.m4a", "x")
    box.write("watchdog.sh", "#!/bin/zsh -f\n" + f"print {json.dumps(long * 2)}\n" * 3)
    week = box.write("week.txt", f"{dt.date.today() - dt.timedelta(days=1):%A}\n08:00 - 09:00 ABC123 lecture\n")   # held yesterday, and missed
    drive(box, "page Schedule", f"drop {TIMETABLE} = {week}", "until 10 Start of classes", "close", "refresh",
          "resize 720x480", *(s for name in PAGES for s in (f"page {name}", f"audit {name}")), "page Schedule", f"sees {long}", "sees No recording",
          "page Lectures", "open-lecture 0", "audit the lecture")
    audits = {p.name.removesuffix(".audit.json"): p for p in box.out.glob("window-*/go/*.audit.json")}
    same({name: load_json(p)["window"] for name, p in audits.items()},
         {**{name: name for name in PAGES}, "Lectures": "All Lectures", "the lecture": "All Lectures"}, "the windows it looked at")
    found = {name: faults(p) for name, p in audits.items()}
    same({name: f for name, f in found.items() if f}, {}, "layout faults")

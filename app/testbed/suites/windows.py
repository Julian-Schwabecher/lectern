"""What the window says and does: each page's controls, the windows Settings opens, and what they leave on disk.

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
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from bed import REPO, Box, Stuck, alone, case, expect, load_json, same, tone
from suites.ui import faults, library

SIDEBAR = ["Overview", "Jobs", "Lectures", "Schedule", "Dictionary", "Models", "Integrations", "Settings"]
CATALOG = load_json(REPO / "models.json")
AGENT = f"com.{getpass.getuser()}.meeting-transcriber"
PIPELINE_AGENTS = ("", ".nightly", ".watchdog")
SETTINGS = ("audioQuality", "menuBar", "reminder", "schedule", "micInput", "appIcon")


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


def around_sidebar(dump: dict) -> tuple[list[str], list[str]]:
    lines = [s for line in dump["text"].splitlines() if (s := line.strip())]
    at = [i for i in range(len(lines)) if lines[i:i + len(SIDEBAR)] == SIDEBAR]
    expect(at, f"the sidebar is not {SIDEBAR}: {lines[-20:]}")
    return lines[:at[-1]], lines[at[-1] + len(SIDEBAR):]


def card(dump: dict) -> list[str]:
    """The small card over the page that follows a draft: its lines and buttons, or nothing."""
    return around_sidebar(dump)[1]


def page(dump: dict, start: str = "", end: str = "") -> list[str]:
    """The lines on screen without the sidebar, front window first: all of them, or those between two lines."""
    lines = around_sidebar(dump)[0]
    for mark in filter(None, (start, end)):
        expect(mark in lines, f"nothing says {mark}: {lines}")
    lines = lines[lines.index(start) + 1:] if start else lines
    return lines[:lines.index(end)] if end else lines


def said(dump: dict, label: str) -> str:
    """The line after a label: a row's value or its subtitle."""
    return page(dump, label)[0]


def controls(dump: dict, *kinds: str) -> dict[str, str]:
    """{row: value} of a kind of control, with (off) after the value when it cannot be used."""
    return {c["row"]: c["value"] + ("" if c["enabled"] else " (off)") for c in dump["controls"] if c["kind"] in kinds}


def saved_settings(box: Box) -> dict:
    """What the app keeps in its preferences, without what macOS adds."""
    out = subprocess.run(["/usr/bin/defaults", "export", box.binary.parents[3].name, "-"], capture_output=True).stdout
    return {k: v for k, v in plistlib.loads(out).items() if k.startswith(SETTINGS)}


def install_agents(box: Box, **env: str) -> None:
    for name in PIPELINE_AGENTS:
        (box.agents / f"{AGENT}{name}.plist").write_bytes(
            plistlib.dumps({"Label": AGENT + name, "EnvironmentVariables": {"MEETINGS_DIR": str(box.meetings), **env}}))


def agent(box: Box, name: str = "") -> dict:
    env = plistlib.loads((box.agents / f"{AGENT}{name}.plist").read_bytes())["EnvironmentVariables"]
    return {k: v for k, v in env.items() if k != "MEETINGS_DIR"}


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
                         ("page Models", f"choose {now} = {title}", f"dump models {title}", "page Settings", f"dump settings {title}",
                          "click Edit naming scheme…", f"dump editor {title}", "click Done")))
    for title, example in menu.items():
        models = page(dumps[f"models {title}"], "Naming scheme")
        same([models[models.index("Preview") + 1], said(dumps[f"editor {title}"], "Preview"),
              said(dumps[f"settings {title}"], "Edit naming scheme…")], [example, example, f"{title}. {example}"], f"previews of {title}")
    same(load_json(box.root / "naming.json")["preset"], "course-number", "naming.json")


@case("windows", "naming-editor")
def naming_editor(box: Box):
    "Words typed into the name and blocks taken out of it are saved at once as a custom scheme, and are there after a restart."
    dumps = drive(box, "page Settings", "click Edit naming scheme…", "type Scheme = Week 1", "dump typed", "click Remove",
                  "dump removed", "click Done", "dump closed")
    same([said(dumps["typed"], "Preview"), said(dumps["removed"], "Preview")],
         ["Week 12026-10-19 15.28 Calculus – Constant multiple rule", "Week 1 15.28 Calculus – Constant multiple rule"], "previews")
    same(page(dumps["closed"])[:2], ["Settings", "Audio"], "the page after Done")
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


# Classes that arrive fill the page only while the window is on screen, so there is nothing to wait for but time.
READ_CLASSES = ["page Schedule", "answer Clear", "click Clear schedule", "page Settings", "page Schedule",
                "click Use calendar", "wait 900", "refresh"]


@case("windows", "schedule-classes")
def schedule_classes(box: Box):
    "Schedule names the next class and every class once, and Overview lists what is left of today in order of time."
    with timetable(box, "0, 07:00–08:00 · class · CHEM5 lecture L1 · Chemistry · Room 3",
                   "0, 15:00–16:00 · class · PHYS110 tutorial T1 · Physics · Lab 2",
                   "0, 11:00–12:00 · class · MATH101 lecture L1 · Calculus · Hall 1",
                   "0, 13:00–14:00 · class · MATH101 tutorial T2 · Calculus · Hall 1",
                   "0, 23:59 · due · MATH101 problem set",
                   "1, 10:00–11:00 · class · MATH101 lecture L1 · Calculus · Hall 1") as (env, now):
        dumps = drive(box, *READ_CLASSES, "page Schedule", "dump schedule", "page Overview", "dump overview", env=env)
    day = now.strftime("%a %b %-d")
    same(page(dumps["schedule"], "Schedule", "Missed"),
         ["Schedule", "Class times from", "Calendar", "Next up", f"MATH101 lecture, Hall 1 ({day} 11:00), asks at 11:10"], "Schedule")
    lines = page(dumps["schedule"], "Next month", "Drop a timetable here")
    missed = lines.index("Add recording…")
    same(lines[missed - 2:], ["CHEM5", f"CHEM5 lecture, Room 3 ({day} 07:00) · No recording", "Add recording…",
                              "This month and last month. A recording still in the Inbox, or one that failed, still counts.",
                              "Class list", "CHEM5", "Calculus", "Physics"], "the class that was missed, and the classes")
    same(page(dumps["overview"], "Today", "Class times"),
         ["Calculus", f"MATH101 lecture, Hall 1 ({day} 11:00)", "Record",
          "Physics", f"PHYS110 tutorial, Lab 2 ({day} 15:00)", "Record"], "Today on Overview")
    same(page(dumps["overview"])[1:3], ["Calculus", f"MATH101 lecture, Hall 1 ({day} 11:00), asks at 11:10"], "the top of Overview")


@case("windows", "schedule-class-on-now",
      known="while a class is on, the top of Overview has that class's name over the time and room of the next one")
def class_on_now(box: Box):
    "During a class, the top of Overview has that class's own time and room under its name, next to its Record button."
    with timetable(box, "0, 08:30–10:30 · class · MATH101 lecture L1 · Calculus · Hall 1",
                   "0, 15:00–16:00 · class · PHYS110 lecture L1 · Physics · Lab 2") as (env, now):
        dumps = drive(box, *READ_CLASSES, "page Overview", "dump", env=env)
    lines = page(dumps["dump"])[1:3]
    same(lines[0], "Calculus", "the class at the top of Overview")
    same(lines[1], f"MATH101 lecture, Hall 1 ({now:%a %b %-d} 08:30)", "the line under Calculus")


@case("windows", "schedule-record-now")
def record_now(box: Box):
    "Automatic records for the class that started last, and a one-off after it is filed on its own, without that class."
    with timetable(box, "0, 08:01–10:00 · class · PHYS110 lecture L1 · Physics · Lab 2",
                   "0, 09:00–10:00 · class · MATH101 lecture L1 · Calculus · Hall 1") as (env, now):
        drive(box, *READ_CLASSES, "page Overview", "choose Record now = Automatic", "record", "wait 1200", "stop",
              "until 5 Record now", "click One-off", "until 5 Stop & save", "wait 1200", "stop",
              env={**env, "LECTERN_FILE_MIC": tone(box.root / "tone.wav", 20)})
    names = [re.sub(r"\d{4}-\d\d-\d\d \d\d\.\d\d ", "", f) for f in box.files(box.inbox) if f.endswith((".m4a", ".caf", ".slot.json"))]
    same(names, ["Calculus.m4a", "Calculus.slot.json", "One-off/One-off.m4a"], "recordings, and the classes they are for")
    slot = load_json(next(box.inbox.glob("*.slot.json")))
    same([slot[k] for k in ("class", "course", "kind", "room")] + [slot["scheduled_start"][:16]],
         ["Calculus", "MATH101", "lecture", "Hall 1", f"{now:%Y-%m-%d}T09:00"], "the class of the recording")


# Google Calendar… reads the classes again after a lecture is removed there, which is the only way a script can ask for it.
REMOVE_LECTURE = ["page Schedule", "click Google Calendar…", "click Remove", "refresh"]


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
        dump = drive(box, *REMOVE_LECTURE, "page Schedule", "dump", env={"TZ": zone})["dump"]
        says[name] = [said(dump, "Class times from"), said(dump, "Next up"), len(load_json(box.work / "classes.json"))]
    label = lambda n: f"MATH101 lecture, Hall 1130 ({now + dt.timedelta(days=n):%a %b %-d} 15:00), asks at 15:10"
    long = lambda n: f"{now + dt.timedelta(days=n):%b %-d}"
    same(says, {"no dates": ["week.txt · 14 in the next 14 days", label(0), 14],
                "ends": [f"week.txt · 4 in the next 14 days · through {long(3)}", label(0), 4],
                "starts": [f"week.txt · starts {long(12)} · 14 classes", label(12), 14],
                "over": [f"week.txt · ended {long(-1)}", "None in the next 14 days", 0]}, "Schedule, and the classes Lectern asks about")


@case("windows", "schedule-term-dates")
def schedule_term_dates(box: Box):
    "The first and last day of classes are set in the Lecture schedule window; dates that leave no class are refused and nothing changes."
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101, Calculus\n")
    day = lambda n: dt.date.today() + dt.timedelta(days=n)
    week = "".join(f"{d}\n15:00 - 16:00 MATH101 lecture\n" for d in ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"))
    term = lambda: {k: v for k, v in load_json(box.work / "schedule-upload.json").items() if k.endswith("Date")}
    says = lambda dump: said(dump, "Class times from")
    upload = ["page Schedule", f"drop Drop a timetable here = {box.write('week.txt', week)}", "until 10 Start of classes"]
    dumps = drive(box, *upload, "switch End of classes = on", f"type End of classes = {day(5)}", "refresh", "page Schedule", "dump ends",
                  "switch Start of classes = on", f"type Start of classes = {day(9)}", "dialog Those dates don't meet", "refresh", "dump refused",
                  "switched End of classes = on", "switch End of classes = off", "refresh", "dump open")
    through = f"through {day(5):%b} {day(5).day}"
    expect(says(dumps["ends"]).endswith(through), f"Schedule says {says(dumps['ends'])}")
    expect(says(dumps["refused"]).endswith(through), f"after the refused start Schedule says {says(dumps['refused'])}")
    expect("through" not in says(dumps["open"]), f"without a last day Schedule says {says(dumps['open'])}")
    same(term(), {"startDate": str(day(0))}, "the days that are kept: today from ticking the box, not the refused one, and no last day")


@case("windows", "schedule-clear")
def schedule_clear(box: Box):
    "Clear schedule asks first. Then the upload and the class names are gone, and only Use calendar brings classes back."
    box.json("work/class-list.json", ["Calculus", "Physics"])
    files = {n: box.json(f"work/{n}", v) for n, v in {"classes.json": [], "class-list.json": ["Calculus", "Physics"],
             "schedule-upload.json": {"fileName": "week.txt", "text": "Monday 10:00 MATH101 lecture"}}.items()}
    before = [f.read_text() for f in files.values()]
    dump = drive(box, "page Schedule", "click Clear schedule", "dialog Clear the class schedule?", "page Settings", "page Schedule",
                 "dump")["dump"]
    same([f.read_text() for f in files.values()], before, "the schedule files after Cancel")
    same(page(dump, "Class list", "Drop a timetable here"), ["Calculus", "Physics"], "the class list after Cancel")
    drive(box, "page Schedule", "answer Clear", "click Clear schedule")
    same([files["schedule-upload.json"].exists(), load_json(files["classes.json"]), load_json(files["class-list.json"])],
         [False, [], []], "the upload, the class times and the class names")
    dumps = drive(box, "page Schedule", "sees None (cleared)", "sees No classes on the calendar yet", "dump cleared",
                  "click Use calendar", "page Settings", "page Schedule", "dump calendar")
    offered = {name: [c["name"] for c in dumps[name]["controls"] if c["name"] in ("Use calendar", "Clear schedule")] for name in dumps}
    same(offered, {"cleared": ["Use calendar"], "calendar": ["Clear schedule"]}, "what is offered next")


# ---------------------------------------------------------------- Dictionary


@case("windows", "dictionary-lists")
def dictionary_lists(box: Box):
    "Dictionary shows each class's own terms, by where they came from, and leaves out shared lists and lists that are no class."
    box.write("meetings/Vocab/Calculus.txt", "# a note\n@match: Calc, MATH101\nderivative: dee ex\n\n# from: Canvas documents\nJacobian\n"
              "# from: syllabus\nEpsilon delta\n# from: hand-edited word list\nHessian\n")
    box.write("meetings/Vocab/Physics.txt", "@match: PHYS110\n")
    box.write("meetings/Vocab/_shared.txt", "shared word\n")
    box.write("meetings/Vocab/Friends.txt", "@noclass\nparty\n")
    lines = page(drive(box, "page Dictionary", "dump")["dump"])[2:]
    drop = {"Word list", "Refresh from documents", "Open word list", "No documents on this Mac yet. Refresh can read Canvas or a syllabus folder."}
    same([s for s in lines if s not in drop],
         ["Calculus", "Calculus", "4 terms", f"{box.vocab}/Calculus.txt".removeprefix("/private"),
          "syllabus", "Epsilon delta", "Canvas documents", "Jacobian", "hand-edited word list", "derivative: dee ex", "Hessian",
          "Physics", "Physics", "No terms yet", f"{box.vocab}/Physics.txt".removeprefix("/private"), "No terms gathered yet",
          "Refresh reads this class's Canvas documents or syllabus."], "Dictionary")


@case("windows", "dictionary-empty")
def dictionary_empty(box: Box):
    "Without a class, Dictionary says how to get one and has no button that would do nothing."
    dump = drive(box, "page Dictionary", "dump")["dump"]
    same(page(dump)[2:], ["Add a class to start a dictionary", "Connect Canvas on Integrations, or add a class on Schedule. "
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
    same(lines[:10], ["Canvas", f"Ada · {url}", "2 classes", "Classes", "MATH101", "Calculus I", "Remove", "PHYS110", "Mechanics", "Remove"],
         "Canvas on Integrations")
    same(lines[-1], "Connected. 2 classes.", "the message")
    account = load_json(box.work / "canvas.json")
    same([account["url"], account["user"], [c["className"] for c in account["courses"]]], [url, "Ada", ["MATH101", "PHYS110"]], "canvas.json")
    same(load_json(box.work / "canvas-token.json"), {"token": "right"}, "the token")
    same(oct((box.work / "canvas-token.json").stat().st_mode & 0o777), "0o600", "who can read the token")
    expect("right" not in (box.work / "canvas.json").read_text() + dumps["dump"]["text"], "the token shows outside its file")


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


@case("windows", "canvas-word-lists-page",
      known="a class Canvas has no documents for is sent to Schedule to make word lists, and that button is on Integrations")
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
    sys.path.insert(0, str(REPO))
    from import_transfer import SOURCE_LABELS
    labels = list(SOURCE_LABELS.values())
    dumps = drive(box, "page Integrations", *(f"choose {a} = {b}" for a, b in zip(labels, labels[1:])), "page Settings",
                  "page Integrations", "dump")
    same(controls(dumps["dump"], "NSPopUpButton")["Source"], labels[-1], "the source")


# ---------------------------------------------------------------- Settings


SHIPPED = {"Input": "Automatic", "Quality": "Standard (96 kbps)", "Show Lectern in the menu bar": "1", "Icon": "Microphone",
           "Show the red dot while recording": "1", "Show the elapsed time while recording": "1",
           "Ask to record on this Mac when a class starts": "1", "Ask": "10 min after it starts"}
CHANGED = {"Input": "Automatic", "Quality": "Compact (64 kbps)", "Show Lectern in the menu bar": "0", "Icon": "Waveform (off)",
           "Show the red dot while recording": "0 (off)", "Show the elapsed time while recording": "0 (off)",
           "Ask to record on this Mac when a class starts": "0", "Ask": "at the start (off)"}
CHANGE = ["page Settings", "choose Quality = Compact (64 kbps)", "choose Icon = Waveform", "switch Show the red dot while recording = off",
          "switch Show the elapsed time while recording = off", "switch Show Lectern in the menu bar = off", "choose Ask = at the start",
          "switch Ask to record on this Mac when a class starts = off", "click Amber", "click Teal"]


def choices(dump: dict) -> dict[str, str]:
    return controls(dump, "NSPopUpButton", "NSSwitch")


@case("windows", "settings-kept")
def settings_kept(box: Box):
    "Every switch and menu in Settings is saved as it is changed and shown again after a restart; what it turns off is greyed out."
    same(choices(drive(box, "page Settings", "dump")["dump"]), SHIPPED, "Settings on a new Mac")
    drive(box, *CHANGE)
    dump = drive(box, "page Settings", "dump")["dump"]
    same(choices(dump), CHANGED, "Settings after a restart")
    same(page(dump, "App icon")[0], "Teal", "the app icon")
    same(saved_settings(box), {"audioQuality": "compact", "menuBarDotOn": False, "menuBarIcon": "waveform", "menuBarOn": False,
                               "menuBarTimeOn": False, "reminderMinutes": 0, "reminderOn": False, "appIconColour": "teal"}, "preferences")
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
    dumps = drive(box, "page Settings", "click Customize menu…", "dump all", "click Record", "click Open Lectern", "dump fewer", "click Done",
                  "dump closed")
    same(menus(dumps["all"]), [["Every button is on the menu."], IDLE, WHILE], "the menus at first")
    fewer = [["Record", "Open Lectern"], [s for s in IDLE if s not in ("Record", "Open Lectern")], [s for s in WHILE if s != "Open Lectern"]]
    same(menus(dumps["fewer"]), fewer, "the menus without Record and Open Lectern")
    same(page(dumps["closed"])[:2], ["Settings", "Audio"], "the page after Done")
    again = drive(box, "page Settings", "click Customize menu…", "dump")["dump"]
    same(menus(again), fewer, "the menus after a restart")
    removable = [c["row"] for c in again["controls"] if c["name"] == "Remove"]
    same(removable, fewer[1] + [s for s in fewer[2] if s != "Stop & save"], "commands that can be taken off")
    drive(box, "page Settings", "click Customize menu…", "click Deadline")
    last = menus(drive(box, "page Settings", "click Customize menu…", "dump")["dump"])
    same(last, [["Record", "Deadline", "Open Lectern"], fewer[1], [s for s in fewer[2] if s != "Deadline"]], "the menus without one of the marks")


@case("windows", "shortcut-cleared")
def shortcut_cleared(box: Box):
    "The recording shortcut is shown as it was set, and Clear takes it away for good."
    for key, value in {"recordHotKeyCode": 15, "recordHotKeyModifiers": (1 << 18) + (1 << 19) + (1 << 20)}.items():
        subprocess.run(["/usr/bin/defaults", "write", box.binary.parents[3].name, key, "-int", str(value)], check=True)
    with alone("shortcut"):
        drive(box, "page Settings", "sees ⌃⌥⌘R starts a microphone recording from any app", "click Clear", "sees No global shortcut", "disabled Clear")
    drive(box, "page Settings", "sees No global shortcut", "refute ⌃⌥⌘R", "disabled Clear")


# ---------------------------------------------------------------- Advanced settings…


@case("windows", "advanced-refused")
def advanced_refused(box: Box):
    "A value that is no number is refused by name and nothing is saved; Cancel saves nothing either."
    install_agents(box)
    before = {n: (box.root / n).read_bytes() for n in [f"work/{f}" for f in box.files(box.work)] + [f"agents/{f}" for f in box.files(box.agents)]}
    settle = "Wait for a file to finish (seconds)"
    dumps = drive(box, "page Settings", "click Advanced settings…", f"type {settle} = soon", "click Save", "dump word",
                  f"type {settle} = -5", "click Save", "dump negative", f"type {settle} = 30",
                  "type Word list match (0–1) = high", "click Save", "dump number", "click Cancel", "dump closed",
                  "click Advanced settings…", "dump again")
    same([next(s for s in page(dumps[n]) if s.endswith("please.")) for n in ("word", "negative", "number")],
         [f"{settle}: a whole number, please."] * 2 + ["Word list match (0–1): a number, please."], "messages")
    same(page(dumps["closed"])[:2], ["Settings", "Audio"], "the page after Cancel")
    same({k: v for k, v in controls(dumps["again"], "NSTextField").items() if v}, {}, "fields after Cancel")
    same({n: (box.root / n).read_bytes() for n in before}, before, "Lectern's files and agents")


@case("windows", "advanced-saved")
def advanced_saved(box: Box):
    "Saved values reach setup.json and the agents they belong to, are shown again, and Use defaults takes them out."
    install_agents(box)
    set_up(box, host="me@gpu")
    drive(box, "page Settings", "click Advanced settings…", "type Wait for a file to finish (seconds) = 30",
          "choose Speaker labels = nemotron", "type Draft for too long (days) = 5", "type Least score = 0.8", "click Save")
    chosen = {"DIARIZER": "nemotron", "SETTLE_SECONDS": "30", "DRAFT_DAYS": "5"}
    setup = load_json(box.work / "setup.json")
    same([setup["advanced"], setup["host"], setup["completed"]], [chosen, "me@gpu", True], "setup.json, where a default is not written")
    pipeline = {k: chosen[k] for k in ("DIARIZER", "SETTLE_SECONDS")}
    same([agent(box, name) for name in PIPELINE_AGENTS], [pipeline, pipeline, {"DRAFT_DAYS": "5"}], "the agents")
    dumps = drive(box, "page Settings", "click Advanced settings…", "dump saved", "click Use defaults", "click Save", "dump closed")
    same({k: v for k, v in controls(dumps["saved"], "NSTextField").items() if v},
         {"Wait for a file to finish (seconds)": "30", "Draft for too long (days)": "5"}, "fields after a restart")
    same(load_json(box.work / "setup.json").get("advanced", {}), {}, "advanced values in setup.json")
    same([agent(box, name) for name in PIPELINE_AGENTS], [{}, {}, {}], "the agents after Use defaults")


# ---------------------------------------------------------------- Set up…, More settings…, the walkthrough


def configured(box: Box) -> dict:
    """What the setup windows can change, as the rest of Lectern reads it."""
    return {"models": load_json(box.work / "models.json"), "agents": [agent(box, name) for name in PIPELINE_AGENTS],
            "folder": load_json(box.work / "setup.json")["meetingsDir"].removeprefix("/private"),
            "reminder": saved_settings(box).get("reminderOn", True)}


# Where to save, the models, whether to wake at night, and the downloads, which in a sandbox are always done.
SET_UP = ["page Settings", "click Set up…", *["click Continue"] * 3, "click Start"]


@case("windows", "setup-unchanged")
def setup_unchanged(box: Box):
    "Going through Set up… and More settings… without touching anything changes nothing, whatever was chosen before."
    install_agents(box, CLASSIFIER="haiku", NOTES="1", SETTLE_SECONDS="30", ONLY_ON_AC="1", TRANSCRIBE_WHEN="plugged", NIGHT_START="1",
                   NIGHT_END="7", ACCURATE_HOST="me@gpu")
    set_up(box, when="plugged", host="me@gpu", claudeSort=True, claudeNotes=True, advanced={"SETTLE_SECONDS": "30"}, fastModel="v2",
           accurateModel="qwen06", schedule="none")
    box.json("work/models.json", {"fast": "v2", "accurate": "qwen06"})
    drive(box, "page Settings", "switch Ask to record on this Mac when a class starts = off")
    before = configured(box)
    dumps = drive(box, "page Settings", "click Set up…", "click Not now", "dump closed", "click More settings…", "dump more", "click Cancel")
    same(page(dumps["closed"])[:2], ["Settings", "Audio"], "the page after Not now")
    same(configured(box), before, "settings after Not now and Cancel")
    drive(box, *SET_UP)
    same(configured(box), before, "settings after Set up…")
    pages = int(next(s for s in page(dumps["more"]) if s.startswith("1 of "))[5:])
    drive(box, "page Settings", "click More settings…", *["click Continue"] * (pages - 1), "click Finish")
    same(configured(box), before, "settings after More settings…")


@case("windows", "setup-outdated",
      known="Set up… switches the class reminders back to what they were when it was last finished, over a later change in Settings")
def setup_outdated(box: Box):
    "Set up… starts from the models and reminders in use now, not from those picked the last time it was finished."
    install_agents(box)
    set_up(box)
    drive(box, *SET_UP)
    accurate = CATALOG["accurate"][-1]
    drive(box, "page Models", "click Parakeet v2", f"click {accurate['name']}", "page Settings",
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
    drive(box, *SET_UP)
    same(load_json(box.work / "models.json"), now, "models.json after going through Set up… again")


@case("windows", "setup-choices")
def setup_choices(box: Box):
    "What is picked in the setup windows reaches models.json and the agents once Start or Finish is clicked, not after Not now or Cancel."
    install_agents(box, CLASSIFIER="rules", NOTES="0")
    set_up(box)
    before = configured(box)
    small = CATALOG["levels"][0]
    nano = next(m["name"] for m in CATALOG["accurate"] if m["id"] == small["accurate"])
    pick = ["page Settings", "click Set up…", "click Continue", f"click {nano}", "click Continue", "click Don't wake this Mac", "picked Don't wake this Mac", "click Continue"]
    drive(box, *pick, "click Back", "click Back", "click Back", "click Not now", "click More settings…", "click No classes", "click Cancel")
    same(configured(box), before, "settings after Not now and Cancel")
    drive(box, *pick, "sees Everything Lectern needs is on this Mac", "click Start")
    models = {"fast": small["fast"], "accurate": small["accurate"], "level": small["id"]}
    same(load_json(box.work / "models.json"), models, "models.json")
    dumps = drive(box, "page Settings", "click More settings…", "click No classes", "click Continue", "click Continue",
                  "click Only when plugged in", "click Continue", "click This Mac", "click Continue", "click Fast drafts only", "click Continue",
                  "click Write study notes", "click Continue", "dump review", "click Finish")
    same(page(dumps["review"], "Ready", "Back"),
         [f"Recordings and transcripts go in {before['folder']}.", "Audio from this Mac and files dropped in the Inbox.",
          f"Draft: {nano}. Accurate pass: {nano}.", "No class schedule. Meetings only.", "No word list from course files.",
          "Lectern is the Dock app. The mic stays in the menu bar.", "Transcribes while this Mac is plugged in.",
          "No overnight pass on this Mac. Fast drafts only.", "Claude writes study notes. Sorting stays on this Mac."], "the last page")
    claude = {"CLASSIFIER": "rules", "NOTES": "1"}
    same(configured(box), {"models": models, "folder": before["folder"], "reminder": False, "agents": [
        {**claude, "ONLY_ON_AC": "1", "TRANSCRIBE_WHEN": "plugged"},
        {**claude, "ACCURATE_HOST": "", "NIGHT_START": "0", "NIGHT_END": "0"}, {"CLASSIFIER": "rules", "NOTES": "0"}]}, "settings after Finish")


@case("windows", "setup-accurate-off")
def setup_accurate_off(box: Box):
    "Without an accurate pass Set up… does not ask about the night, and turning it back on brings that page back."
    install_agents(box)
    set_up(box)
    accurate = next(m["name"] for m in CATALOG["accurate"] if m["id"] == CATALOG["levels"][0]["accurate"])
    models = ["page Settings", "click Set up…", "click Continue", "click Off, keep the draft"]
    dumps = drive(box, *models, "dump off", "click Continue", "dump next", "click Back", f"click {accurate}", "dump on", "click Continue", "dump night",
                  "click Back", "click Back", "click Not now")
    same([next(s for s in page(dumps[n]) if re.fullmatch(r"\d of \d", s)) for n in ("off", "next", "on", "night")],
         ["2 of 3", "3 of 3", "2 of 4", "3 of 4"], "the page numbers")
    expect("Downloading what Lectern needs" in page(dumps["next"]) and "Wake it at 1:30" in page(dumps["night"]), "the page after the models")
    drive(box, *models, "click Continue", "click Start")
    same(load_json(box.work / "models.json")["accurate"], "off", "the accurate pass after Start")


@case("windows", "setup-wake-refused")
def setup_wake_refused(box: Box):
    "When macOS does not allow the nightly wake, setup says so at the end, and the rest of the answers count."
    install_agents(box)
    set_up(box, overnight="leave")
    dumps = drive(box, "page Settings", "click Set up…", "click Continue", "click Continue", "click Wake it at 1:30", "click Continue", "click Start",
                  "dump done", "click Close", "dump closed")
    expect(any(s.startswith("The wake was not set (") for s in page(dumps["done"])), f"nothing says the wake was not set: {page(dumps['done'])}")
    same(page(dumps["closed"])[0], "Settings", "the page after Close")
    setup = load_json(box.work / "setup.json")
    same((setup["completed"], setup["overnight"]), (True, "wake"), "setup.json")


@case("windows", "setup-unfinished")
def setup_unfinished(box: Box):
    "A first setup that is left on the download page keeps its answers: the next launch goes on from them and nothing counts as finished."
    install_agents(box)
    set_up(box, completed=False)
    small = CATALOG["levels"][0]
    nano = next(m["name"] for m in CATALOG["accurate"] if m["id"] == small["accurate"])
    drive(box, "page Settings", "click Set up…", "click Skip", "click Continue", f"click {nano}", "click Continue", "click Wake it at 1:30",
          "click Continue", "sees Downloading what Lectern needs")   # and the app quits here
    setup = load_json(box.work / "setup.json")
    same([setup[k] for k in ("completed", "fastModel", "accurateModel", "overnight")], [False, small["fast"], small["accurate"], "wake"], "setup.json")
    drive(box, "page Settings", "click Set up…", "click Skip", "click Continue", "click Continue", "click Continue", "click Start", "click Close")
    setup = load_json(box.work / "setup.json")
    same([setup[k] for k in ("completed", "overnight")], [True, "wake"], "setup.json after Start")


@case("windows", "tour")
def tour(box: Box):
    "Rerun onboarding… plays its five pages forwards and back, and leaves everything as it was."
    set_up(box)
    before = {n: (box.work / n).read_text() for n in box.files(box.work)}
    dumps = drive(box, "page Settings", "click Rerun onboarding…", "dump 1", *(s for n in range(2, 6) for s in ("click Continue", f"dump {n}")),
                  "click Back", "dump back")
    titles = [page(dumps[str(n)])[0] for n in range(1, 6)]
    same([len(set(titles)), page(dumps["back"])[0] == titles[3]], [5, True], "pages, and the one Back goes to")
    same([next(s for s in page(dumps[str(n)]) if s.endswith(" of 5")) for n in range(1, 6)], [f"{n} of 5" for n in range(1, 6)], "page numbers")
    same({n: (box.work / n).read_text() for n in box.files(box.work)}, before, "Lectern's own files")


# ---------------------------------------------------------------- Factory reset…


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
    kept = ("meetings", "fluid-models", "hf-hub")
    before = {n: (box.root / n).read_bytes() for n in box.files() if n.startswith(kept)}
    dumps = drive(box, "page Settings", "answer Reset", "click Reset", "dialog Factory reset Lectern?",
                  "dialog Recordings, transcripts, word lists, downloaded models, and the recordings folder stay.", "wait 300", "dump",
                  "page Models", "page Overview")
    same({n: (box.root / n).read_bytes() for n in box.files() if n.startswith(kept)}, before, "recordings, transcripts, word lists and downloads")
    same(box.files(box.work), ["2026-12-01 10.00.caf", "models.json", "setup.json"], "Lectern's own files")
    same([choices(dumps["dump"]), page(dumps["dump"], "App icon")[0], saved_settings(box)], [SHIPPED, "Amber", {}], "Settings")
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
    "After Factory reset the classes of the old timetable are gone from Schedule and Overview, and nothing asks about them."
    uploaded(box)
    dumps = drive(box, *REMOVE_LECTURE, "page Schedule", "dump before", "page Settings", "answer Reset", "click Reset", "wait 300",
                  "refresh", "page Schedule", "dump schedule", "page Overview", "dump overview", env={"TZ": morning()[0]})
    same(said(dumps["before"], "Class times from"), "week.txt · 14 in the next 14 days", "the timetable before the reset")
    same([said(dumps["schedule"], "Class times from"), said(dumps["schedule"], "Next up")], ["Calendar", "None in the next 14 days"], "Schedule")
    same(page(dumps["overview"], "Today", "Class times"), ["No classes left today", "None in the next 14 days"], "Today on Overview")


@case("windows", "factory-reset-recording")
def reset_recording(box: Box):
    "Factory reset waits while a recording runs: it says so, resets nothing, and the recording is still saved."
    drive(box, "page Settings", "choose Quality = High (160 kbps)")
    drive(box, "page Overview", "record", "wait 1200", "page Settings", "answer Reset", "click Reset", "dialog Stop the recording first",
          "chosen Quality = High (160 kbps)", "stop", "wait 1200", env={"LECTERN_FILE_MIC": tone(box.root / "tone.wav", 10)})
    same(saved_settings(box)["audioQuality"], "high", "the recording quality")
    same([f.rsplit(".", 1)[1] for f in box.files(box.inbox) if f.endswith(".m4a")], ["m4a"], "recordings in the Inbox")


# ---------------------------------------------------------------- Overview


def flight(dump: dict) -> dict[str, str]:
    lines = page(dump, "In flight", "Today")
    return dict(zip(lines[::2], lines[1::2]))


@case("windows", "overview-waiting")
def overview_waiting(box: Box):
    "Overview counts what waits, says every problem the watchdog finds, and that the GPU host does not answer."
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
    dump = drive(box, "page Overview", "dump")["dump"]
    same(page(dump)[1:5], ["Needs attention", *problems, "Record"], "the top of Overview")
    same(flight(dump), {"Inbox": "2 waiting", "Drafts": "1 waiting for the accurate pass", "Failed": "2 recordings",
                        "Accurate pass": "GPU host unreachable, drafts wait (me@gpu), 1 out", "Last run": "just now"}, "In flight")


WATCHDOGS = {"silent": ("exit 1", "The watchdog printed nothing"), "missing": (None, "watchdog.sh is missing")}
for name, (body, says) in WATCHDOGS.items():
    @case("windows", f"overview-watchdog-{name}", args=(body, says))
    def overview_watchdog(box: Box, body, says):
        "A watchdog that cannot answer is a problem on Overview, never All good."
        script = box.root / "watchdog.sh"
        script.write_text(f"#!/bin/zsh -f\n{body}\n") if body else script.unlink()
        lines = page(drive(box, "page Overview", "dump")["dump"])
        same([lines[1], lines[2][:len(says)]], ["Needs attention", says], "the top of Overview")


@case("windows", "overview-unsaved")
def overview_unsaved(box: Box):
    "Recordings a crash left unsaved are counted on Overview and left where they are; an empty file is not one."
    names = ["2026-12-01 10.00.caf", "2026-12-02 11.00.m4a"]
    for name in names:
        tone(box.work / name, 2)
    box.write("work/empty.caf", "")
    lines = page(drive(box, "page Overview", "dump")["dump"])
    same(lines[2], "2 unsaved recording(s) in Application Support/Lectern: see README “Recovering”", "the message")
    expect(all((box.work / n).stat().st_size > 1000 for n in names), "an unsaved recording was touched")


@case("windows", "overview-active")
def overview_active(box: Box):
    "While another process runs the accurate pass, Overview says so and does not offer to start a second one."
    with open(box.caches / "meeting-transcriber-nightly.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        dump = drive(box, "page Overview", "disabled Accurate pass running…", "dump")["dump"]
    same(flight(dump)["Accurate pass"], "Processing", "the accurate pass")
    drive(box, "page Overview", "enabled Run accurate pass now")


RUNS = {"done": ('print("2026-12-21 10:00:00 accurate pass: upgraded 2 transcript(s), 0 draft(s) left")',
                 "Accurate pass: upgraded 2 transcript(s), 0 draft(s) left"),
        "no-audio": ('print("2026-12-21 10:00:00 accurate pass: no audio for a (x.m4a), skipping")', "Accurate pass finished: no audio for 1 draft"),
        "one-failed": ('print("2026-12-21 10:00:00 accurate pass FAILED 2026-09-07 10.00 Calculus: no memory")',
                       "Accurate pass FAILED 2026-09-07 10.00 Calculus: no memory"),
        "crash": ('raise SystemExit("no disk space")', "Accurate pass failed: see the log"),
        "killed": ('print("2026-12-21 10:00:00 accurate pass: 2026-09-07 10.00 Calculus (cohere, class: Calculus)")\ntime.sleep(0.3)\n'
                   "os.kill(os.getpid(), 9)", "Accurate pass failed: see the log")}
for name, (body, says) in RUNS.items():
    @case("windows", f"overview-run-{name}", args=(body, says, name), known="" if name != "killed" else
          "when the pipeline process itself dies during an accurate pass started from Overview, Overview shows the last lecture's name as if it had worked; a model process that is killed is reported as FAILED")
    def overview_run(box: Box, body, says, name):
        "A pass started from Overview is shown while it runs, and then what came of it; the log has its output."
        script = box.write("stub/transcribe_meetings.py", "import atexit, json, os, sys, time\natexit.register(time.sleep, 0.2)\n"
                           f"json.dump(sys.argv[1:], open({str(box.out / 'args.json')!r}, 'w'))\ntime.sleep(2)\n{body}\n")
        dumps = drive(box, "open-window", "page Overview", "click Run accurate pass now", "until 5 Accurate pass running…",
                      "disabled Accurate pass running…", "dump during", "until 15 Run accurate pass now", "enabled Run accurate pass now",
                      "wait 1000" if name == "killed" else f"until 5 {says}", "dump after", env={"TRANSCRIBER": script})
        # The first is what a click says, the second what the next look at the pipeline says.
        expect(page(dumps["during"])[2] in ("Accurate pass running", "The accurate pass is running."), f"the top of Overview while it runs: {page(dumps['during'])[:4]}")
        same(flight(dumps["during"])["Accurate pass"], "Processing", "In flight while it runs")
        same(page(dumps["after"])[2], says, "what came of it")
        same(load_json(box.out / "args.json"), ["--nightly", "--force"], "how the pipeline was started")
        log = (box.home / "Library/Logs/meeting-transcriber.log").read_text()
        expect(body.split('"')[1] in log, f"the log says {log!r}")


@case("windows", "overview-accurate-off",
      known="Overview says the accurate pass runs on this Mac overnight when it is turned off, or given to a cloud client")
def overview_accurate_off(box: Box):
    "Overview does not promise an overnight pass on this Mac when there is none."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    off = flight(drive(box, "page Overview", "dump")["dump"])["Accurate pass"]
    clients(box, accurate="c1")
    cloud = flight(drive(box, "page Overview", "dump")["dump"])["Accurate pass"]
    same([s for s in (off, cloud) if s.startswith("On this Mac")], [], "where Overview says the pass runs, once off and once in the cloud")


# ---------------------------------------------------------------- Lectures


LIMITS = "meetings/Transcripts/Calculus/2026-09-07 10.00 Calculus – limits"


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
    dumps = drive(box, "page Lectures", "rows 1", "row Calculus – limits | Final | Mon Sep 7, 10:00 · Audio good", "open-lecture 0", "dump")
    lines = page(dumps["dump"])
    same(lines[lines.index("00:00 / 1:01:40") + 1:],
         ["Notes", "Slides…", "Copy transcript", "Share…", "Show file", "Limits", "▸ Slides: week 1, page 4", "Instructor  00:00",
          "The limit of x² is four", "Mark  00:02  this matters", "Student 1  00:04", "[unclear] why is that", "Continuity",
          "Instructor  1:00:00", "because it is continuous", "Mark  1:00:01  deadline"], "the lecture")
    expect("Mon Sep 7, 10:00 · Calculus · Audio good · 1:01:40 · Slides: week 1.pdf" in lines, f"the line under the title: {lines}")


@case("windows", "lecture-seek")
def lecture_seek(box: Box):
    "Clicking the first word of a lecture plays the recording from where that word was said, and Pause stops it there."
    limits(box)
    drive(box, "page Lectures", "open-lecture 0", "enabled Play", "seek-word", "click Pause", "enabled Play")
    steps = load_json(next(box.out.glob("window-*/go/steps.json")))["steps"]
    # The player may be a moment past the word already, and a slow sound device a moment before it.
    word, player = (float(x) for x in re.findall(r"[\d.]+", steps[-3]["note"]))
    expect(word == 1.5 and abs(player - word) < 0.1, f"the word's time and the player's: {steps[-3]['note']}")


@case("windows", "lecture-notes", known="the Notes button does nothing visible: the page keeps showing the transcript (and Copy then takes the notes)")
def lecture_notes(box: Box):
    "Notes shows the study notes in place of the transcript, and Transcript goes back."
    limits(box)
    dumps = drive(box, "page Lectures", "open-lecture 0", "click Notes", "dump notes")
    lines = page(dumps["notes"], "Show file")
    same(lines, ["# Study notes", "A limit is x²."], "the page after Notes")
    dumps = drive(box, "page Lectures", "open-lecture 0", "click Notes", "click Transcript", "dump")
    expect("The limit of x² is four" in page(dumps["dump"]), "Transcript does not bring the words back")


NOTHING = ["This recording has no transcript text yet."]
DAMAGED = {
    "cut off, with its Markdown": ('{"engine":"cohere-asr","turns":[{"te', ["words from the Markdown"]),
    "empty": ("", NOTHING),
    "a list": ("[1, 2]", NOTHING),
    "all null": ('{"engine":null,"class":null,"turns":null,"marks":null,"chapters":null,"duration":null}', NOTHING),
    "odd types": ('{"duration":"12","turns":[{"speaker":null,"start":"1.5","text":"odd"},{"text":" "},7],"marks":[{"label":"m"},{"t":3}],'
                  '"chapters":[{"turn":9,"heading":"Beyond"}]}', None),
    "an old draft": ('{"turns":[{"speaker":"SPEAKER_00","start":0,"end":3,"text":"[unclear] from version one"}]}',
                     ["SPEAKER_00  00:00", "[unclear] from version one"])}


@case("windows", "lecture-damaged")
def lecture_damaged(box: Box):
    "A transcript that is cut off, empty or from an old version still has its row and opens to what can be read, not to a crash."
    for day, (name, (text, _)) in enumerate(DAMAGED.items(), 1):
        box.write(f"meetings/Transcripts/Calculus/2026-09-{day:02d} 10.00 Calculus – {name}.json", text)
    box.write("meetings/Transcripts/Calculus/2026-09-01 10.00 Calculus – cut off, with its Markdown.md",
              "# Calculus\n\n---\n\nwords from the Markdown\n")
    newest_first = list(reversed(DAMAGED))
    dumps = drive(box, "page Lectures", *(s for i in range(len(DAMAGED)) for s in (f"open-lecture {i}", f"dump {i}")))
    same([r.split(" | ")[:2] for r in dumps["0"]["rows"]], [[f"Calculus – {n}", "Draft"] for n in newest_first], "rows")
    for i, name in enumerate(newest_first):
        want = DAMAGED[name][1]
        if want:
            same(page(dumps[str(i)], "Show file"), want, f"the lecture that is {name}")


@case("windows", "lecture-list")
def lecture_list(box: Box):
    "The list is newest first across classes, undated ones last, without kept drafts; the class menu has the unsorted ones apart."
    turns = {"turns": [{"speaker": "A", "start": 0, "end": 1, "text": "hello"}]}
    for name, engine in {"Physics/2026-09-08 09.00 Physics – units": "qwen3-asr", "Calculus/2026-09-08 10.00 Calculus – chain rule": "",
                         "Calculus/2026-08-30 10.00 Calculus": "cloud-asr", "voice memo": "import",
                         "2026-09-09 08.00 Coffee": "cohere-asr"}.items():
        box.json(f"meetings/Transcripts/{name}.json", {"engine": engine, **turns})
    box.json("meetings/Transcripts/Calculus/2026-08-30 10.00 Calculus.fast.json", turns)
    dumps = drive(box, "page Lectures", "dump all", "choose All classes = Unsorted", "dump unsorted", "choose Unsorted = Physics", "dump physics")
    rows = ["Coffee | Final | Wed Sep 9, 08:00 · Unsorted · Accurate", "Calculus – chain rule | Draft | Tue Sep 8, 10:00 · Fast draft",
            "Physics – units | Final | Tue Sep 8, 09:00 · Accurate", "Calculus | Final | Sun Aug 30, 10:00 · Accurate",
            "voice memo | Draft | Unsorted · Imported text"]
    same([dumps[n]["rows"] for n in ("all", "unsorted", "physics")], [rows, [rows[0], rows[4]], [rows[2]]], "rows")


def shelf(box: Box) -> list[str]:
    """Four lectures, newest first as in the list, each with words of its own."""
    names = [f"Calculus/2026-09-0{day} 10.00 Calculus" for day in (8, 7, 6, 5)]
    for name in names:
        box.write(f"meetings/Transcripts/{name}.json", transcript(f"the words of {name[9:19]}"))
    return names


def reading(dump: dict) -> str:
    """The words of the lecture that is open."""
    return page(dump, "Show file")[-1]


@case("windows", "lecture-stays-open-when-one-arrives", known="a transcript that arrives closes the lecture being read and opens the one at the top")
def stays_open_new(box: Box):
    "A new transcript goes on top of the list; the lecture that is being read stays open."
    shelf(box)
    changes(box, {"meetings/Transcripts/Calculus/2026-09-09 10.00 Calculus.json": transcript("the new lecture")})
    dumps = drive(box, "page Lectures", "open-lecture 1", "dump before", "refresh", "dump after")
    same([len(dumps[n]["rows"]) for n in ("before", "after")], [4, 5], "lectures in the list")
    same([reading(dumps[n]) for n in ("before", "after")], ["the words of 2026-09-07"] * 2, "the open lecture")


@case("windows", "lecture-stays-open-in-a-search", known="clearing the search closes the lecture being read and opens the one at the top")
def stays_open_search(box: Box):
    "A search that still lists the lecture being read leaves it open."
    shelf(box)
    dumps = drive(box, "page Lectures", "open-lecture 2", "dump before", "type Search recordings = 2026-09-06", "dump one", "type Search recordings =", "dump all")
    same([len(dumps[n]["rows"]) for n in dumps], [4, 1, 4], "lectures in the list")
    same([reading(dumps[n]) for n in dumps], ["the words of 2026-09-06"] * 3, "the open lecture")


@case("windows", "lecture-none")
def lecture_none(box: Box):
    "Before the first recording, Lectures says when transcripts will show up and has nothing to click."
    dump = drive(box, "page Lectures", "rows 0", "dump")["dump"]
    same(page(dump)[-1], "Transcripts show up here once a recording has been through the fast pass.", "Lectures")
    same([c["name"] for c in dump["controls"] if c["kind"] == "NSButton" and c["name"] not in ("", "search")], [], "buttons")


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
    same([page(dumps[n], "Show file")[-1] for n in ("before", "after")], ["the draft words", "the accurate words"], "the words")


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
    "While the window is open, the list, the open lecture and Overview follow what the pipeline writes."
    draft, new = (f"meetings/Transcripts/{n}.json" for n in ("Calculus/2026-09-07 10.00 Calculus", "Physics/2026-09-08 09.00 Physics – units"))
    status, now = "caches/meeting-transcriber.status", int(time.time())
    box.write(draft, transcript("the draft words"))
    box.write(status, f"draft {now} 1200 {box.root / draft}\n")
    arrived = box.write("meetings/Inbox/new.m4a", "x")
    changes(box, {draft: transcript("the accurate words", engine="cohere-asr"), status: ""},
            {new: transcript("the new lecture")}, gone=arrived)
    dumps = drive(box, "page Overview", "dump two waiting", "page Lectures", "open-lecture 0", "dump draft", "refresh", "dump accurate",
                  "refresh", "dump new", "page Overview", "dump none waiting")
    final = "Calculus | Final | Mon Sep 7, 10:00 · Accurate"
    same([dumps[n]["rows"] for n in ("draft", "accurate", "new")],
         [["Calculus | Draft | Mon Sep 7, 10:00 · Fast draft"], [final], ["Physics – units | Draft | Tue Sep 8, 09:00 · Fast draft", final]], "rows")
    same([page(dumps[n], "Show file")[-1] for n in ("draft", "accurate")], ["the draft words", "the accurate words"], "the open lecture")
    same([[flight(dumps[n])[k] for k in ("Inbox", "Drafts")] for n in ("two waiting", "none waiting")],
         [["1 waiting", "1 waiting for the accurate pass"], ["Empty", "None waiting"]], "In flight on Overview")


def open_while(box: Box, *arrives: dict[str, str]) -> dict[str, dict]:
    """A finished lecture is open while files arrive: {"0": before, "1": after the first ones, …}"""
    box.write(f"{LIMITS}.json", transcript("the words of one model", engine="qwen3-asr"))
    changes(box, *arrives)
    return drive(box, "page Lectures", "open-lecture 0", "dump 0", *(s for n in range(1, len(arrives) + 1) for s in ("refresh", f"dump {n}")))


@case("windows", "refresh-newer-lecture",
      known="when a newer lecture arrives, the window leaves the lecture being read and opens the one that is now in its row")
def refresh_newer(box: Box):
    "A lecture that is being read stays open when a newer one arrives above it in the list."
    dumps = open_while(box, {"meetings/Transcripts/Physics/2026-09-08 09.00 Physics.json": transcript("the new lecture")})
    same(len(dumps["1"]["rows"]), 2, "rows after it arrived")
    same(page(dumps["1"], "Show file")[-1], "the words of one model", "the open lecture")


@case("windows", "refresh-second-pass",
      known="an open Final lecture keeps showing the old words when its transcript is written again, until another lecture is opened")
def refresh_second_pass(box: Box):
    "An open lecture shows the words of a second accurate pass."
    dumps = open_while(box, {f"{LIMITS}.json": transcript("the words of another model", engine="cohere-asr")})
    same(page(dumps["1"], "Show file")[-1], "the words of another model", "the open lecture")


@case("windows", "refresh-notes", known="study notes written while their lecture is open bring no Notes button until another lecture is opened")
def refresh_notes(box: Box):
    "An open lecture offers its study notes once they are written."
    dumps = open_while(box, {f"{LIMITS}.notes.md": "# Study notes\n"})
    same(["Notes" in page(dumps[n]) for n in ("0", "1")], [False, True], "whether there is a Notes button, before and after")


# ---------------------------------------------------------------- the windows Settings opens


OPENED = {"Set up…": 3, "More settings…": 7, "Rerun onboarding…": 5, "Advanced settings…": 1, "Edit naming scheme…": 1, "Customize menu…": 1}
HELP = "in Advanced settings…, the help of Semantic similarity is two lines tall and needs three, so its end is cut off"
for title, count in OPENED.items():
    @case("windows", f"layout-{title.lower().replace(' ', '-').removesuffix('…')}", args=(title, count),
          known=HELP if title == "Advanced settings…" else "")
    def opened_layout(box: Box, title, count):
        "In light and in dark, no text in the window is cut off, faint, outside it or on top of another, and every button has a name."
        set_up(box)
        for look in ("light", "dark"):
            steps = [s for n in range(1, count + 1) for s in ("click Continue", f"audit {look} {n}")][1:]
            drive(box, f"appearance {look}", "page Settings", f"click {title}", *steps)
        pages = list(box.out.glob("window-*/go/*.audit.json"))
        same(len(pages), 2 * count, "pages looked at")
        same([p.name for p in pages if load_json(p)["look"] != p.name.split()[0]], [], "pages in the other look")
        found = {p.name: faults(p) for p in pages}
        same({name: f for name, f in found.items() if f}, {}, "layout faults")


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
        drive(box, *READ_CLASSES, "remind Not now", env=env)
        drive(box, *READ_CLASSES, "remind Record", "wait 1200", "stop", "remind", env=env)
    asked = [f"Record the {c} lecture? | Started {start:%H:%M} in {room} · saved as “{name}” | Record | Not now"
             for c, room, name in (("MATH101", "Hall 1", "Calculus"), ("PHYS110", "Lab 2", "Physics"))]
    same(notes(box, "remind"), [*asked, ""], "what the reminder said each time")
    same([f[17:] for f in box.files(box.inbox) if f.endswith((".m4a", ".slot.json"))], ["Physics.m4a", "Physics.slot.json"], "recordings")


@case("windows", "menu-warning")
def menu_warning(box: Box):
    "The menu bar menu warns about a recording that the lid cut short, and not about one that was stopped."
    sound = tone(box.root / "tone.wav", 20)
    drive(box, "page Overview", "record", "wait 1200", "stop", "menu", env={"LECTERN_FILE_MIC": sound})
    drive(box, "page Overview", "record", "wait 2500", "menu", env={"LECTERN_FILE_MIC": sound, "LECTERN_TEST_LID": "closed"})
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


# ---------------------------------------------------------------- every page at once


@case("windows", "every-page-damaged-files")
def damaged_files(box: Box):
    "With all of its settings files cut off, the window opens, every page says what it says on a new Mac, and no file is replaced."
    pages = [s for name in SIDEBAR for s in (f"page {name}", f"dump {name}")]
    set_up(box)
    new = drive(box, *pages)
    clients(box)
    files = [f"work/{n}.json" for n in ("models", "setup", "cloud-clients", "cloud-keys", "canvas", "canvas-token", "classes", "class-list",
                                        "schedule-upload")] + ["naming.json"]
    for name in files:
        box.write(name, '{"fast": "v2", "preset": "course-number", "clients": [{"id"')
    damaged = drive(box, *pages)
    for name in SIDEBAR:
        same(page(damaged[name]), page(new[name]), name)
    same({(box.root / n).read_text() for n in files}, {'{"fast": "v2", "preset": "course-number", "clients": [{"id"'}, "the damaged files")


@case("windows", "every-page-long-names")
def long_names(box: Box):
    "With long names for the class, the lecture, the speaker, the cloud client and the problems, no text is cut off or on top of another."
    long = "Introduction to the Mathematical Foundations of Engineering Thermodynamics and Kinetics"
    clients(box)
    store = load_json(box.work / "cloud-clients.json")
    store["clients"][0].update(name=long, model="whisper-" + "x" * 70)
    box.json("work/cloud-clients.json", store)
    box.write(f"meetings/Vocab/{long}.txt", "@match: ABC\n" + "\n".join(f"term {i} of the course" for i in range(60)))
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
    drive(box, "resize 720x480", *(s for name in SIDEBAR for s in (f"page {name}", f"audit {name}")),
          "page Lectures", "open-lecture 0", "audit the lecture")
    # This caption is cut off with any names, which ui-layout-models-small has as a known bug.
    found = {p.name: faults(p, but="A title you typed stays.") for p in box.out.glob("window-*/go/*.audit.json")}
    same({name: f for name, f in found.items() if f}, {}, "layout faults")

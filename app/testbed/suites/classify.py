"""How a recording finds its class: folder, name, weekly slot, what was said, Claude. A wrong folder is worse than none."""
import json
import os
import re
import shutil
from pathlib import Path

from bed import PIPELINE, REPO, RUN, Box, case, expect, load_json, same, tone

RULES = {"CLASSIFIER": "rules", "NOTES": "0", "SETTLE_SECONDS": "0", "MODEL_FAST": "v2", "MODEL_ACCURATE": "off",
         "EMBED_BIN": "/usr/bin/false"}   # the embedding has its own cases
HAIKU = {"CLASSIFIER": "haiku"}
NIGHT = {"NOTES": "0", "MODEL_ACCURATE": "cohere2"}
CALCULUS = ("@match: Calc, MATH101\n@about: MATH101 Calculus I: limits, derivatives and integrals.\n"
            "derivative\nchain rule\ntangent line\nlimit\nsqueeze theorem: squeeze serum\n")
SCHOOL = {"Calculus": CALCULUS + "@folder: ~/School/MATH101/Lectures\n"}
PHYSICS = ("@match: PHYS110\n@about: PHYS110 Mechanics: forces, energy and momentum.\n"
           "momentum\nfriction\nnet force\nkinetic energy\npendulum\n")
CHESS = "@noclass\n@match: Chess\nopening\nendgame\nrook\ncheckmate\npawn\n"
CALC_TALK = "The chain rule gives the derivative and the tangent line touches the curve where the limit exists."
PHYS_TALK = "Momentum stays the same when the net force is zero and friction takes kinetic energy out of the pendulum."
CHESS_TALK = "The opening gives the rook a file and the endgame with one pawn is checkmate or a draw."
CHATTER = "Thanks for coming everyone please sign the sheet and put your chairs back before you leave."
OTTER = "Notes\nWed, {} 2:10PM\n\nSpeaker 1: {}\n"   # an export, with its date and its words
WED = "2026-11-04 14.10"
MEETING = f"{WED} Meeting.m4a"
NOT_YET = "timetable: nothing recorded before on Wed around 14:10; "
NO_EMBED = "semantic similarity: semantic similarity unavailable"
NO_TERMS = f"content: no class terms found; {NO_EMBED}"
CALC_SLOT = {"Calculus": ["2026-10-21 14.10", "2026-10-28 14.12"]}
SURE = {"class": "Calculus", "confidence": 0.9, "reason": "Derivatives are taught."}


def lists(box: Box, vocab: dict = {}) -> None:
    """The word lists of Calculus and Physics, and the ones this case changes or adds."""
    for name, text in {"Calculus": CALCULUS, "Physics": PHYSICS, **vocab}.items():
        (box.vocab / f"{name}.txt").write_bytes(text if isinstance(text, bytes) else text.encode())


def held(box: Box, slots: dict) -> None:
    """Earlier recordings, already in their folders."""
    for folder, starts in slots.items():
        for start in starts:
            box.json(f"meetings/Transcripts/{folder}/{start} {folder}.json", {"class": folder, "engine": "cohere-asr", "turns": []})


def sort(box: Box, *names: str, text: str = CHATTER, **env) -> dict:
    """Run recordings through the Inbox. The class and the logged reason of each, after checking that its files,
    its transcript and the catalog all say that class. The reason is empty when the name or the folder decided."""
    box.plan("fluidaudiocli", {"text": text})
    sound = tone(box.root / "sound.m4a", 3)
    before = set(box.files(box.meetings)) - {"Transcripts/index.json"}
    for name in names or (MEETING,):
        (box.inbox / name).parent.mkdir(exist_ok=True)
        shutil.copy(sound, box.inbox / name)
    done = box.pipeline(env={**RULES, **env})
    why, now = {}, ""
    for line in done.stdout.splitlines():
        if start := re.search(r"processing (.+\.m4a) \(", line):
            now = start[1]
            why[now] = ""
        elif reason := re.match(r"\S+ \S+ class: .+? \((.*)\)$", line):
            why[now] = reason[1]
    catalog = {r["json"]: r for r in load_json(box.transcripts / "index.json")["lectures"]}
    found, files = {}, {"Transcripts/index.json"}
    for path in box.transcripts.rglob("*.json"):
        name = str(path.relative_to(box.transcripts))
        if f"Transcripts/{name}" in before | files:
            continue
        said = load_json(path)
        cls, at = said["class"], f"{said['class']}/" if said["class"] else ""
        same((catalog[name]["class"], catalog[name]["unsorted"], said["kind"] == "unsorted"), (cls, not cls, not cls),
             "the catalog's class, whether it is unsorted there, and in the transcript")
        files |= {f"Processed/{at}{said['source']}", *(f"Transcripts/{at}{path.stem}{e}" for e in (".json", ".md", ".srt"))}
        slot = f"{Path(said['source']).stem}.slot.json"   # what the recorder noted goes along with the recording
        files |= {f"Processed/{at}{slot}"} if f"Inbox/{slot}" in before else set()
        found[said["source"]] = (cls, why[said["source"]])
    same(sorted(set(box.files(box.meetings)) - before), sorted(files), "new files in Meetings")
    return found


# ---------------------------------------------------------------- folder and name


@case("classify", "names")
def names(box: Box):
    "The longest class name or nickname that starts a word in the file name wins, courses before events."
    lists(box, {"Physics": PHYSICS.replace("PHYS110", "PHYS110, 14.01"), "Calculus II": "@match: MATH102\n",
                "Chess Club": CHESS, "_common": "@match: Common\n", "C++": "@match:\n"})
    want = {
        "2026-11-04 14.10 Calculus": "Calculus", "Calc_otter_ai (1)": "Calculus", "MATH101 week 3": "Calculus",
        "calculus ii review": "Calculus II", "Review of Calculus II and MATH101": "Calculus II",
        "2026-11-04 14.01 Meeting": None, "2026-11-04 14.10 14.01 problem set": "Physics",
        "Precalculus review": None, "C++ templates": "C++", "Common room": None, "Meeting": None,
        "Chess Club finals": "Chess Club", "chess": "Chess Club", "Chess with the Physics students": "Physics",
    }
    same(box.python("from transcribe_meetings import detect_class\n"
                    "out({n: detect_class(Path('/tmp') / (n + '.m4a')) for n in json.loads(sys.argv[1])})",
                    json.dumps(list(want))), want, "class by file name")


@case("classify", "names-number-codes")
def number_codes(box: Box):
    "A class called 18.06, 15-112 or MATH1A is found by its code, not by an hour, a date or a longer number, and MATH 1A and MATH1A are one name."
    lists(box, {c: f"@match: {c}\n" for c in ("18.06", "14.01", "21M.301", "6.S081", "15-112", "MATH1")} | {"Honors": "@match: MATH 1A\n", "Calc 1": "@match: Precalc\n"})
    want = {
        "2026-11-04 18.06 18.06": "18.06", "2026-11-04 14.10 18.06 – Eigenvalues": "18.06", "18.06_lecture 3": "18.06", "18.06L3": "18.06",
        "2026-11-04 18.06 Meeting": None, "2026-11-04 14.01 Meeting": None, "2026-11-04 14.01": None, "Recording 18.06.2026": None, "18.0651": None,
        "2026-11-04 14.10 21M.301": "21M.301", "21m.301 week 2": "21M.301", "21M.3010": None, "6.S081 lab talk": "6.S081",
        "2026-11-04 14.10 15-112": "15-112", "15-1125": None, "115-112": None,
        "2026-11-04 14.10 MATH1": "MATH1", "MATH 1 review": "MATH1", "2026-11-04 14.10 MATH1A": "Honors", "Math 1A": "Honors",
        "2026-11-04 14.10 MATH101": "Calculus", "MATH102": None, "MATH1B": None, "calc 1 week 3": "Calc 1",
    }
    same(box.python("from transcribe_meetings import detect_class\n"
                    "out({n: detect_class(Path('/tmp') / (n + '.m4a')) for n in json.loads(sys.argv[1])})",
                    json.dumps(list(want))), want, "class by file name")


@case("classify", "slot-of-a-number-code")
def slot_of_number_code(box: Box):
    "Lectures named 2026-10-21 18.06 04 were not recorded at 18:06, so an evening recording is not sorted into 18.06 by them."
    lists(box, {"18.06": "@match: 18.06\neigenvalue\n"})
    held(box, {"18.06": ["2026-10-21 14.10", "2026-10-28 14.10"]})
    folder = box.transcripts / "18.06"
    for n, old in enumerate(sorted(folder.glob("*.json"))):
        old.rename(folder / f"{old.name[:10]} 18.06 0{n + 1}.json")
    evening = "2026-11-04 18.10 Meeting.m4a"
    same(sort(box, evening), {evening: (None, f"timetable: nothing recorded before on Wed around 18:10; {NO_TERMS}")}, "class and reason")


@case("classify", "name-and-folder-first")
def name_first(box: Box):
    "A class in the file name beats slot and content, the Inbox folder beats the name, and Claude is not asked."
    lists(box, {"One-off": "@noclass\n"})
    held(box, CALC_SLOT)
    named, dropped, event = f"{WED} Physics.m4a", f"{WED} PHYS110 week 9.m4a", "2026-11-04 14.11 Meeting.m4a"
    same(sort(box, named, f"Calculus/{dropped}", f"One-off/{event}", text=CALC_TALK, **HAIKU),
         {named: ("Physics", ""), dropped: ("Calculus", ""), event: ("One-off", "")}, "classes")
    same(box.calls("claude"), [], "questions to Claude")
    same({d["class"]: d["kind"] for d in map(load_json, box.transcripts.rglob("2026-11-*.json"))},
         {"Physics": "class", "Calculus": "class", "One-off": "one-off"}, "kinds")


@case("classify", "folder-in-other-case", known="Inbox/calculus files under a second class called calculus")
def folder_case(box: Box):
    "Inbox/calculus is the class Calculus: on a Mac those are one folder."
    lists(box)
    same(sort(box, f"calculus/{MEETING}"), {MEETING: ("Calculus", "")}, "class")


@case("classify", "shared-nickname", known="when two word lists claim the same nickname, one of them gets every recording with that name, by the order of the files on disk and without a log line")
def shared_nickname(box: Box):
    "A nickname that two classes share does not name a class: what was said decides."
    lists(box, {"Physics": PHYSICS + "@match: Sci\n", "Calculus": CALCULUS + "@match: Sci\n"})
    same([sort(box, name, text=text)[name][0] for name, text in (("Sci 1.m4a", CALC_TALK), ("Sci 2.m4a", PHYS_TALK))],
         ["Calculus", "Physics"], "classes")


for name, files, want in (
        ("a-class", {"CHEM5": {"class": "CHEM5", "kind": "lecture"}, "Lab 2": {"class": "Lab 2", "kind": "tutorial"}}, ["CHEM5", "Lab 2"]),
        ("a-longer-name", {"Physics for Poets": {"class": "Physics for Poets", "kind": "lecture"}}, ["Physics for Poets"]),
        ("a-renamed-recording", {"Guest talk": {"class": "CHEM5", "kind": "lecture"}, "Second talk": {"class": "math101", "kind": "lecture"}}, ["CHEM5", "Calculus"]),
        ("an-event", {"Career Fair": {"class": "Career Fair", "kind": "event"}, "Meeting": {"kind": "none"}}, [None, None]),
        ("a-path", {"Talk": {"class": "../CHEM/5: A", "kind": "lecture"}}, ["-CHEM-5. A"])):
    @case("classify", f"timetable-says-{name}", args=(files, want))
    def by_the_timetable(box: Box, files, want):
        "The recorder saves which class of the timetable a recording is for. One without a word list is filed under it all the same; an event stays out of the classes."
        lists(box)
        for name, slot in files.items():
            box.json(f"meetings/Inbox/{WED} {name}.slot.json", {"course": "", "room": "", "scheduled_start": "2026-11-04T14:10:00-05:00", **slot})
        got = sort(box, *(f"{WED} {name}.m4a" for name in files))
        same([got[f"{WED} {name}.m4a"][0] for name in files], want, "the classes")   # by name: a disk lists its files in any order


@case("classify", "event-from-the-app")
def event(box: Box):
    "The word list the app writes for a one-off event files a later recording by its name, and sorts nothing else into it."
    lists(box)
    box.app("--selftest-event", "Career Fair", box.out / "event.json")
    held(box, {"Career Fair": ["2026-10-21 14.10", "2026-10-28 14.10"]})
    fair = "2026-11-05 18.00 career fair day 2.m4a"
    same(sort(box, fair, MEETING), {fair: ("Career Fair", ""), MEETING: (None, NOT_YET + NO_TERMS)}, "classes")


# ---------------------------------------------------------------- the rules


BOTH_TALK = f"{CALC_TALK} After the break we go on. {PHYS_TALK}"
for name, slots, text, want in (
    ("slot", CALC_SLOT, CHATTER, ("Calculus", "timetable: 2 earlier Calculus recordings on Wed around 14:10")),
    ("content", {}, CALC_TALK, ("Calculus", "content: Calculus 148.8 vs Physics 0.0 (xinf)")),
    ("slot-and-content-agree", CALC_SLOT, CALC_TALK,
     ("Calculus", "timetable: 2 earlier Calculus recordings on Wed around 14:10")),
    ("slot-against-content", CALC_SLOT, PHYS_TALK,
     (None, "timetable says Calculus (2 earlier Calculus recordings on Wed around 14:10) but content says Physics "
            "(Physics 186.1 vs Calculus 0.0 (xinf))")),
    ("two-classes-in-one-recording", {}, BOTH_TALK, (None, NOT_YET + "content: unsure: Physics 84.2 vs Calculus 60.2 (x1.4); " + NO_EMBED)),
    ("slot-settles-two-classes", CALC_SLOT, BOTH_TALK,
     ("Calculus", "timetable: 2 earlier Calculus recordings on Wed around 14:10")),
):
    @case("classify", f"rules-{name}", args=(slots, text, want))
    def rules(box: Box, slots: dict, text: str, want: tuple):
        "The weekly slot decides, then what was said. When they disagree, or two classes fit, the recording stays unsorted."
        lists(box)
        held(box, slots)
        same(sort(box, text=text), {MEETING: want}, "class and reason")


@case("classify", "slot-edges")
def slot_edges(box: Box):
    "A start within 25 minutes of the slot is that class, one minute more is not. No time in the name, no slot."
    lists(box)
    held(box, {"Calculus": ["2026-10-21 14.10", "2026-10-28 14.10"]})
    starts = {f"2026-11-04 {t} Meeting.m4a": c for t, c in
              (("13.44", None), ("13.45", "Calculus"), ("14.35", "Calculus"), ("14.36", None))}
    got = sort(box, *starts, "Voice memo.m4a")
    same({n: got[n][0] for n in starts}, starts, "classes")
    same(got["Voice memo.m4a"], (None, f"timetable: no start time in the file name; {NO_TERMS}"), "no time in the name")


@case("classify", "slot-needs-two-weeks-of-one-class")
def slot_history(box: Box):
    "One week, another weekday, the same day, a kept draft, an event, a deleted class or a slot two classes share is no slot."
    lists(box, {"Chess Club": CHESS})
    held(box, {"Calculus": ["2026-10-28 08.10", "2026-10-28 08.10 Calculus.fast", "2026-10-27 09.10", "2026-10-29 09.10",
                            "2026-11-04 10.05", "2026-11-04 10.06", "2026-10-21 13.10", "2026-10-28 13.10"],
               "Physics": ["2026-10-14 13.10"], "Chess Club": ["2026-10-21 11.10", "2026-10-28 11.10"],
               "Dropped": ["2026-10-21 12.10", "2026-10-28 12.10"]})
    (box.transcripts / "Calculus/2026-10-28 08.10 Calculus.fast Calculus.json").rename(
        box.transcripts / "Calculus/2026-10-28 08.10 Calculus.fast.json")
    nothing = "nothing recorded before on Wed around {}"
    want = {"08.10": "only 1 earlier Calculus recording on Wed around 08:10", "09.10": nothing.format("09:10"),
            "10.10": nothing.format("10:10"), "11.10": nothing.format("11:10"), "12.10": nothing.format("12:10"),
            "13.10": "Wed around 13:10 has held Calculus, Physics"}
    same(sort(box, *(f"2026-11-04 {t} Meeting.m4a" for t in want)),
         {f"2026-11-04 {t} Meeting.m4a": (None, f"timetable: {why}; {NO_TERMS}") for t, why in want.items()}, "reasons")


for name, knob, value, text in (
    ("margin", "CLASSIFY_MARGIN", "1.5", "derivative chain rule tangent line momentum friction and some more words"),   # 3 terms to 2
    ("floor", "CLASSIFY_MIN_SCORE", "0.5", "derivative " + "the speaker went on about something else entirely " * 60),  # 1 in 481 words
    ("breadth", "CLASSIFY_BREADTH", "1", "limit " * 10 + "momentum friction net force kinetic energy pendulum"),       # 1 term, 10 times
):
    @case("classify", f"knob-{name}", args=(knob, value, text))
    def knobs(box: Box, knob: str, value: str, text: str):
        "Too close to another class, too little of any class, or one word over and over leaves it unsorted, until the setting says so."
        lists(box)
        same([sort(box, name, text=text, **env)[name][0] for name, env in (("1.m4a", {}), ("2.m4a", {knob: value}))],
             [None, "Calculus"], f"class as shipped, and with {knob}={value}")


@case("classify", "event-words")
def event_words(box: Box):
    "Nothing is sorted into a one-off event by what was said."
    lists(box, {"Chess Club": CHESS})
    same(sort(box, text=CHESS_TALK)[MEETING][0], None, "class")


# ---------------------------------------------------------------- what the class changes


@case("classify", "aliases-and-copies")
def aliases_and_copies(box: Box):
    "Sorted by its slot, a lecture gets that class's corrections and course-folder copies. An unsorted one gets neither."
    lists(box, SCHOOL)
    held(box, CALC_SLOT)
    lecture, other = MEETING, "2026-11-05 09.00 Meeting.m4a"
    got = sort(box, lecture, other, text="Now the squeeze serum please.")
    same({n: c for n, (c, _) in got.items()}, {lecture: "Calculus", other: None}, "classes")
    spoken = {d["source"]: " ".join(t["text"] for t in d["turns"])
              for d in map(load_json, box.transcripts.rglob("2026-11-*.json"))}
    same(spoken, {lecture: "Now the squeeze theorem please.", other: "Now the squeeze serum please."}, "words")
    stem = next(box.transcripts.glob("Calculus/2026-11-04*.md")).stem
    same(box.files(box.home / "School"), [f"MATH101/Lectures/{stem}{e}" for e in (".json", ".md", ".srt")], "copies")


# ---------------------------------------------------------------- the on-device embedding


FLUIDS = "Classical mechanics today is fluids and gravitation. Pressure in a fluid, and the orbit of a satellite under gravity."
CLUB = ("The film club is meeting to pick next month's screenings and who brings snacks. "
        "Please sign up for the poster board and remember dues are ten dollars.")
for name, text, slots, env, want in (
    ("finds", FLUIDS, {}, {}, ("Physics", "content: semantic similarity: Physics")),
    ("not-a-class", CLUB, {}, {}, (None, NOT_YET + "content: no class terms found; semantic similarity: not close to a class")),
    ("too-strict", FLUIDS, {}, {"SEM_MIN": "0.9"},
     (None, NOT_YET + "content: no class terms found; semantic similarity: not close to a class")),
    ("against-the-slot", FLUIDS, CALC_SLOT, {},
     (None, "timetable says Calculus (2 earlier Calculus recordings on Wed around 14:10) but content says Physics (semantic similarity")),
):
    @case("classify", f"semantic-{name}", args=(text, slots, env, want))
    def semantic(box: Box, text: str, slots: dict, env: dict, want: tuple):
        "Words on no list still find the class whose description they fit. A club meeting fits none, and the slot still counts."
        for cls in ("Calculus", "Physics"):
            shutil.copy(REPO / f"examples/vocab/{cls}.txt", box.vocab)
        held(box, slots)
        cls, why = sort(box, text=text, **{"EMBED_BIN": box.env["EMBED_BIN"], **env})[MEETING]
        same((cls, why[:len(want[1])]), want, "class and reason")


@case("classify", "semantic-broken")
def semantic_broken(box: Box):
    "An embedding helper that answers nonsense or nothing leaves the recording unsorted, not failed."
    lists(box)
    why = f"timetable: no start time in the file name; {NO_TERMS}"
    same({**sort(box, "1.m4a", EMBED_BIN="/bin/cat"), **sort(box, "2.m4a", EMBED_BIN="/usr/bin/true")},
         {"1.m4a": (None, why), "2.m4a": (None, why)}, "classes and reasons")


# ---------------------------------------------------------------- Claude


@case("classify", "claude-question")
def claude_question(box: Box):
    "Claude gets the courses, the slot history, the title and the words, in an empty folder, without tools or an API key."
    terms = [f"term {i}" for i in range(30)]
    lists(box, {"Physics": "# Forces and motion. Format: one term per line.\n" + "\n".join(terms), "Chess Club": CHESS})
    held(box, {**CALC_SLOT, "Physics": ["2026-10-14 14.20"]})
    box.plan("claude", {"answers": [SURE]})
    same(sort(box, f"{WED} Main Campus 27.m4a", text=CALC_TALK, **HAIKU, ANTHROPIC_API_KEY="sk-1", ANTHROPIC_AUTH_TOKEN="t"),
         {f"{WED} Main Campus 27.m4a": ("Calculus", "haiku 0.90: Derivatives are taught.")}, "class and reason")
    [call] = box.calls("claude")
    same(call["stdin"].splitlines(), [
        "<courses>",
        '<course name="Calculus">MATH101 Calculus I: limits, derivatives and integrals. Typical terms: derivative, '
        "chain rule, tangent line, limit, squeeze theorem.</course>",
        f'<course name="Physics">Forces and motion. Typical terms: {", ".join(terms[:25])}.</course>',
        "</courses>", "", "<recording>",
        "Started: Wednesday 2026-11-04 at 14:10",
        "Timetable hint: earlier recordings that started on Wednesdays around 14:10 were for: Calculus (2), Physics (1)",
        "Length: 0 minutes",
        'Title: "Main Campus 27" (often an automatic location label that says nothing about the content)',
        "</recording>", "", "<excerpts>", '<excerpt position="whole recording">', CALC_TALK, "</excerpt>", "</excerpts>",
        "", "Which course is this recording for?"], "the question")
    given = dict(zip(call["argv"], call["argv"][1:]))
    same((given["--model"], given["--tools"], given["--setting-sources"], "--strict-mcp-config" in given,
          re.findall(r'"enum": (\[.*?\])', given["--json-schema"])),
         ("haiku", "", "project", True, ['["Calculus", "Physics", "none"]']), "model, tools, settings, answers allowed")
    same([k for k in call["env"] if k.startswith("ANTHROPIC_")], [], "keys in Claude's environment")
    expect(call["cwd"].startswith(str(box.home)) and not os.listdir(call["cwd"]), f"it ran in {call['cwd']}")


@case("classify", "claude-long-lecture")
def claude_long(box: Box):
    "Of a long lecture, three pieces of 350 words are sent, from the start, the middle and the end, and nothing more."
    lists(box)
    words = [f"w{i}" for i in range(3000)]
    box.plan("claude", {"answers": [SURE]})
    sort(box, text=" ".join(words), **HAIKU)
    sent = re.findall(r'<excerpt position="(.+?)">\n(.*?)\n</excerpt>', box.calls("claude")[0]["stdin"])
    same([(where, body.split()) for where, body in sent],
         [(where, words[i:i + 350]) for where, i in (("near the start", 240), ("middle", 1350), ("late", 2400))], "excerpts")
    same(len(re.findall(r"\bw\d+", box.calls("claude")[0]["stdin"])), 1050, "words of the lecture in the question")


SHARED = {"Calculus": ["2026-10-21 14.10", "2026-10-28 14.10"], "Physics": ["2026-10-14 14.10"]}
for name, answer, slots, text, want in (
    ("sure", {}, {}, CHATTER, ("Calculus", "haiku 0.90: Derivatives are taught.")),
    ("just-sure-enough", {"confidence": 0.7}, {}, CHATTER, ("Calculus", "haiku 0.70: Derivatives are taught.")),
    ("not-sure", {"confidence": 0.69}, CALC_SLOT, CALC_TALK, (None, "haiku unsure (Calculus 0.69): Derivatives are taught.")),
    ("not-a-class", {"class": "none", "reason": "A club."}, CALC_SLOT, CALC_TALK,
     (None, "haiku: not a course session (0.90): A club.")),
    ("over-content", {"class": "Physics"}, {}, CALC_TALK, ("Physics", "haiku 0.90: Derivatives are taught.")),
    ("never-against-the-slot", {"class": "Physics", "confidence": 1}, CALC_SLOT, PHYS_TALK,
     (None, "haiku says Physics (1.00) but this weekly slot has only held Calculus: Derivatives are taught.")),
    ("one-of-a-shared-slot", {"class": "Physics"}, SHARED, CHATTER, ("Physics", "haiku 0.90: Derivatives are taught.")),
):
    @case("classify", f"claude-{name}", args=(answer, slots, text, want))
    def claude_says(box: Box, answer: dict, slots: dict, text: str, want: tuple):
        "Claude's answer stands when it is sure and the slot has held that class. Otherwise the recording stays unsorted."
        lists(box)
        held(box, slots)
        box.plan("claude", {"answers": [{**SURE, **answer}]})
        same(sort(box, text=text, **HAIKU), {MEETING: want}, "class and reason")


for name, answers in {
    "usage-limit": {"error": "Claude AI usage limit reached", "exit": 1},
    "not-json": {"raw": "I think this is Physics."},
    "nothing": {"raw": ""},
    "no-confidence": {"answers": [{"class": "Physics"}]},
    "unknown-class": {"answers": [{**SURE, "class": "Chemistry"}]},
    "an-event": {"answers": [{**SURE, "class": "Chess Club"}]},
    "missing": None,
}.items():
    @case("classify", f"claude-fails-{name}", args=(answers,))
    def claude_fails(box: Box, answers: dict):
        "When Claude cannot be asked or answers nonsense, the rules decide, and the recording is filed all the same."
        lists(box, {"Chess Club": CHESS})
        box.plan("claude", answers)
        own = {} if answers else {"CLAUDE_BIN": box.root / "no-claude"}
        same(sort(box, text=CALC_TALK, **HAIKU, **own), {MEETING: ("Calculus", "content: Calculus 148.8 vs Physics 0.0 (xinf)")},
             "class and reason")
        same(len(box.calls("claude")), 1 if answers else 0, "questions")


@case("classify", "claude-hangs", timeout=20)
def claude_hangs(box: Box):
    "Claude has CLASSIFIER_TIMEOUT seconds. Then the rules decide, and nothing it started keeps running."
    lists(box)
    stuck = box.write("stuck", f"#!/bin/sh\nsleep 90 &\necho $! > '{box.root}/pid'\nwait\n")
    stuck.chmod(0o755)
    same(sort(box, text=CALC_TALK, CLAUDE_BIN=stuck, CLASSIFIER_TIMEOUT="3", **HAIKU)[MEETING][0], "Calculus", "class")

    def gone():
        try:
            os.kill(int((box.root / "pid").read_text()), 0)
        except ProcessLookupError:
            return True
    box.until("what Claude started is still running", gone, 3)


@case("classify", "killed-while-asking")
def killed(box: Box):
    "Power lost while Claude thinks: the recording is still in the Inbox, and the next run files it once."
    lists(box)
    (box.root / "tmp").mkdir(exist_ok=True)
    box.plan("fluidaudiocli", {"text": CHATTER})
    box.plan("claude", {"answers": [SURE], "sleep": 4})
    tone(box.inbox / MEETING, 3)
    first = box.start([RUN.python, PIPELINE], env={**RULES, **HAIKU, "TMPDIR": box.root / "tmp"})
    box.until("Claude was never asked", lambda: box.calls("claude"))
    box.stop(first)
    same([f for f in box.files(box.meetings) if not f.startswith("Vocab/")], [f"Inbox/{MEETING}"], "files after the crash")
    box.plan("claude", {"answers": [SURE]})
    box.pipeline(env={**RULES, **HAIKU})
    same([f for f in box.files(box.meetings) if f.endswith((".m4a", ".md"))],
         [f"Processed/Calculus/{MEETING}", f"Transcripts/Calculus/{WED} Calculus – Thanks coming everyone please sign sheet.md"],
         "recording and transcripts after the next run")


for name in ("by-hand", "import"):   # the other ways to Claude are in the privacy suite
    @case("classify", f"claude-is-opt-in-{name}", args=(name,))
    def opt_in(box: Box, how: str):
        "Nothing is sent to Claude until sorting with Claude is turned on."
        lists(box)
        box.plan("claude", {"answers": [SURE]})
        if how == "by-hand":
            sort(box, CLASSIFIER=None)
        else:
            box.write("export/Week 8_otter_ai.txt", OTTER.format("Nov 4, 2026", CHATTER))
            box.pipeline("--import-inbox", "--from", "otter", box.root / "export")   # as Integrations calls it
        same(len(box.calls("claude")), 0, "questions to Claude")


# ---------------------------------------------------------------- imported lectures


@case("classify", "import-uses-the-time-in-the-export")
def import_time(box: Box):
    "An Otter export has its start time in the text, not in its name: it is sorted by its slot, and later counts for that slot."
    lists(box)
    for day in ("21", "28"):
        box.write(f"meetings/Transcripts/Calculus/2026-10-{day} Calculus.json", '{"class": "Calculus", "turns": []}')
        box.write(f"meetings/Transcripts/Calculus/2026-10-{day} Calculus.otter.txt", OTTER.format(f"Oct {day}, 2026", CHATTER))
    box.write("meetings/Inbox/Voice memo_otter_ai.txt", OTTER.format("Nov 4, 2026", CHATTER))
    tone(box.inbox / "Voice memo_otter_ai.m4a", 3)
    done = box.pipeline(env=RULES)
    expect(" class: Calculus (timetable: 2 earlier Calculus recordings on Wed around 14:10)\n" in done.stdout, done.stdout)
    same([f for f in box.files(box.meetings) if "Voice" in f or "2026-11" in f],
         ["Processed/Calculus/Voice memo_otter_ai.m4a", "Processed/Calculus/Voice memo_otter_ai.txt",
          *(f"Transcripts/Calculus/2026-11-04 Calculus Voice memo{e}" for e in (".json", ".md", ".otter.txt", ".srt"))], "files")


@case("classify", "import-by-content")
def import_content(box: Box):
    "An imported text transcript is sorted by what it says, and the export folder is left as it was."
    lists(box)
    export = box.write("export/Week 8_otter_ai.txt", OTTER.format("Nov 4, 2026", CALC_TALK)).parent
    done = box.pipeline("--import-inbox", "--from", "otter", export, env=RULES)
    expect(" class: Calculus (content: Calculus " in done.stdout + done.stderr, done.stdout)
    same([f for f in box.files(box.meetings) if not f.startswith("Vocab/")],
         ["Processed/Calculus/Week 8_otter_ai.txt",
          *(f"Transcripts/Calculus/2026-11-04 Calculus Week 8{e}" for e in (".json", ".md", ".otter.txt", ".srt")),
          "Transcripts/index.json"], "files in Meetings")
    same(box.files(export), ["Week 8_otter_ai.txt"], "the export")


@case("classify", "import-answer")
def import_answer(box: Box):
    "What an import prints is the report the app reads, and nothing else."
    lists(box)
    box.write("export/Week 8_otter_ai.txt", OTTER.format("Nov 4, 2026", CALC_TALK))
    done = box.pipeline("--import-inbox", "--from", "otter", box.root / "export", env=RULES)
    expect(done.stdout.startswith("{"), done.stdout[:300])
    same([(row["title"], row["text_only"]) for row in json.loads(done.stdout)["landed"]], [("Week 8", True)], "the report")


@case("classify", "import-without-a-time")
def import_midnight(box: Box):
    "An imported text that gives a date and no time has no weekly slot: only what was said can sort it."
    lists(box)
    for name, day in (("Calculus 8", "October 21"), ("Calculus 9", "October 28"), ("Chess evening", "November 4")):
        box.write(f"meetings/Inbox/{name}.txt", f"{day}, 2026\n\nSpeaker 1: {CHATTER}\n")
        box.pipeline(box.inbox / f"{name}.txt", env=RULES)
    same([f for f in box.files(box.transcripts) if f.endswith("Chess evening.md")], ["2026-11-04 Chess evening.md"], "the transcript")


# ---------------------------------------------------------------- correcting a class


def move(box: Box, stem: str, folder: str) -> None:
    """What the guide says to do by hand: the .md, .json and .srt together."""
    (box.transcripts / folder).mkdir(exist_ok=True)
    for path in [p for p in box.transcripts.rglob(f"{stem}*") if p.is_file()]:
        path.rename(box.transcripts / folder / path.name)


@case("classify", "unsorted-moved-into-a-class")
def moved_in(box: Box):
    "An unsorted draft moved into a class folder is that class from then on: its corrections, its copies, and next week's slot."
    lists(box, SCHOOL)
    for day in ("2026-10-21", "2026-10-28"):
        name = f"{day} 14.10 Lecture hall.m4a"
        same(sort(box, name, text="Now the squeeze serum please.", MODEL_ACCURATE="cohere2")[name][0], None, "class")
        move(box, day, "Calculus")
    box.pipeline("--nightly", "--force", env={**RULES, **NIGHT})
    stems = ["2026-10-21 14.10 Lecture hall", "2026-10-28 14.10 Lecture hall"]
    same([(r["stem"], r["class"], r["pass"], r["unsorted"]) for r in load_json(box.transcripts / "index.json")["lectures"]],
         [(s, "Calculus", "accurate", False) for s in reversed(stems)], "the catalog")
    made = [load_json(box.transcripts / f"Calculus/{s}.json") for s in stems]
    same([(d["class"], d["kind"], [t["text"] for t in d["turns"]]) for d in made],
         [("Calculus", "class", ["Now the squeeze theorem please."])] * 2, "class, kind and words")
    same(box.files(box.home / "School"), [f"MATH101/Lectures/{s}{e}" for s in stems for e in (".json", ".md", ".srt")], "copies")
    same(sort(box), {MEETING: ("Calculus", "timetable: 2 earlier Calculus recordings on Wed around 14:10")}, "the week after")


@case("classify", "wrong-class-moved")
def moved_over(box: Box):
    "A lecture filed under the wrong class and moved to the right folder is the right class from then on."
    lists(box, {c: v + f"@folder: ~/School/{c}/Lectures\n" for c, v in (("Calculus", CALCULUS), ("Physics", PHYSICS))})
    held(box, CALC_SLOT)
    same(sort(box, MODEL_ACCURATE="cohere2")[MEETING][0], "Calculus", "class")
    move(box, WED, "Physics")
    shutil.rmtree(box.home / "School")
    box.pipeline("--nightly", "--force", env={**RULES, **NIGHT})
    row = next(r for r in load_json(box.transcripts / "index.json")["lectures"] if r["json"].startswith("Physics/"))
    copies = {p.parent.parent.name for p in (box.home / "School").rglob(f"{WED}*")}
    same((row["class"], sorted(copies)), ("Physics", ["Physics"]), "the catalog's class, and whose course folder has the copies")


@case("classify", "finished-lecture-moved")
def moved_finished(box: Box):
    "A finished lecture that is moved to another class gets that class at once in the catalog and by the next night in its file. The copies change folders, and what was corrected in one is kept."
    lists(box, {c: v + f"@folder: ~/School/{c}/Lectures\n" for c, v in (("Calculus", CALCULUS), ("Physics", PHYSICS))})
    held(box, CALC_SLOT)
    sort(box, MODEL_ACCURATE="cohere2")
    box.pipeline("--nightly", "--force", env={**RULES, **NIGHT})
    copies = lambda: [f for f in box.files(box.home / "School") if WED in f]
    before = copies()
    same({f.split("/")[0] for f in before}, {"Calculus"}, "whose course folder has the copies at first")
    mine = box.home / "School" / next(f for f in before if f.endswith(".md"))
    mine.write_text(mine.read_text() + "The exam is on Monday.\n")
    corrected = mine.read_text()
    move(box, WED, "Physics")
    j = next(p for p in (box.transcripts / "Physics").glob(f"{WED}*.json") if not p.name.endswith(".fast.json"))
    said = j.stat().st_mtime
    row = lambda: next(r["class"] for r in load_json(box.transcripts / "index.json")["lectures"] if r["json"].startswith("Physics/"))
    box.pipeline("--write-index")
    same(row(), "Physics", "the class in the catalog")
    box.pipeline("--nightly", env={**RULES, **NIGHT})
    same((row(), load_json(j)["class"], load_json(j.with_name(f"{j.stem}.fast.json"))["class"]), ("Physics",) * 3, "the class in the catalog, the lecture and its draft")
    same(j.stat().st_mtime, said, "the date of the lecture, by which its notes would be written again")
    same(copies(), [f.replace("Calculus/", "Physics/", 1) for f in before], "the copies")
    same([p.read_text() for p in (box.meetings / "Replaced").rglob("*.md")], [corrected], "what is in Replaced")


def finished_in(box: Box, folder: str) -> tuple:
    """A finished lecture with its copies in Calculus's course folder: its name, and what the course folders have of it."""
    lists(box, {c: v + f"@folder: ~/School/{c}/Lectures\n" for c, v in (("Calculus", CALCULUS), ("Physics", PHYSICS))})
    text = json.dumps({"engine": "cohere-asr", "pipeline": 99, "math": 99, "class": "Calculus" if folder else None, "kind": "class" if folder else "unsorted",
                       "duration": 60, "turns": [{"speaker": "Speaker 1", "start": 0, "end": 4, "text": "So it begins."}]})
    for ext, said in ((".json", text), (".md", "# A lecture\n"), (".srt", "1\n")):
        box.write(f"meetings/Transcripts/{folder}/{WED} Calculus{ext}", said)
    box.pipeline("--publish-all", env=RULES)
    return f"{WED} Calculus", lambda: sorted({f.split("/")[0] for f in box.files(box.home / "School")})


@case("classify", "finished-unsorted-moved")
def moved_finished_unsorted(box: Box):
    "A finished lecture without a class that is moved into a class's folder gets that class in its file, and its copies."
    stem, copies = finished_in(box, "")
    same(copies(), [], "copies while it has no class")
    move(box, stem, "Physics")
    box.pipeline("--nightly", env={**RULES, **NIGHT})
    d = load_json(box.transcripts / f"Physics/{stem}.json")
    same((d["class"], d["kind"], copies()), ("Physics", "class", ["Physics"]), "class, kind, and whose course folder has copies")


@case("classify", "copied-to-another-class")
def copied_over(box: Box):
    "A lecture that was copied to another class's folder, and not moved, keeps its copies in the first one's course folder."
    stem, copies = finished_in(box, "Calculus")
    (box.transcripts / "Physics").mkdir()
    for f in (box.transcripts / "Calculus").glob(f"{stem}.*"):
        shutil.copy2(f, box.transcripts / "Physics" / f.name)
    box.pipeline("--nightly", env={**RULES, **NIGHT})
    same((load_json(box.transcripts / f"Physics/{stem}.json")["class"], copies()), ("Physics", ["Calculus", "Physics"]), "the copy's class, and whose course folders have it")


@case("classify", "moved-while-the-course-folder-is-away")
def moved_away(box: Box):
    "When the disk of the old class's course folder is not connected, the copies there go once it is back."
    stem, copies = finished_in(box, "Calculus")
    move(box, stem, "Physics")
    away = (box.home / "School/Calculus").rename(box.root / "away")
    box.pipeline("--nightly", env={**RULES, **NIGHT})
    away.rename(box.home / "School/Calculus")
    box.pipeline("--nightly", env={**RULES, **NIGHT})
    same((load_json(box.transcripts / f"Physics/{stem}.json")["class"], copies()), ("Physics", ["Physics"]), "class, and whose course folder has copies")


@case("classify", "moved-and-then-renamed")
def moved_renamed(box: Box):
    "A lecture that is renamed before a night has seen that it was moved leaves no copy under its old name in the old class's course folder."
    stem, copies = finished_in(box, "Calculus")
    move(box, stem, "Physics")
    box.pipeline("--rename-all", env=RULES)
    made = [p.stem for p in (box.transcripts / "Physics").glob("*.srt")]
    expect(made != [stem], "it was not renamed, so this shows nothing")
    same((copies(), {Path(f).stem for f in box.files(box.home / "School")}), (["Physics"], set(made)), "whose course folder has copies, and their names")


@case("classify", "moved-into-a-folder-inside-the-class")
def moved_inside(box: Box):
    "A folder of your own, inside a class's folder or beside it, does not change the class. One for an event with a word list does."
    lists(box, {**SCHOOL, "Chess Club": CHESS})
    held(box, CALC_SLOT)
    sort(box)
    row = lambda: next(r["class"] for r in load_json(box.transcripts / "index.json")["lectures"] if r["stem"].startswith(WED))
    for folder, cls in (("Calculus/Week 9", "Calculus"), ("Week 9", "Calculus"), ("Chess Club", "Chess Club")):
        (box.transcripts / folder).mkdir(parents=True)
        move(box, WED, folder)
        box.pipeline("--write-index")
        same(row(), cls, f"the class in {folder}")


# ---------------------------------------------------------------- two recordings of one lecture


def lecture(box: Box, start: str, words: int) -> str:
    """A ten-minute draft with its audio, ready for the accurate pass."""
    stem, audio = f"{start} Calculus", f"Processed/Calculus/{start} raw.flac"
    turn = {"speaker": "Speaker 1", "start": 0.0, "end": 605.0, "text": " ".join(f"w{i}" for i in range(words))}
    box.json(f"meetings/Transcripts/Calculus/{stem}.json",
             {"source": f"{start} raw.flac", "audio": audio, "duration": 605.0, "engine": "parakeet", "class": "Calculus",
              "acoustics": {"peak_dbfs": -3.0}, "turns": [turn]})
    tone(box.meetings / audio, 605)
    return stem


def alternates(box: Box) -> dict:
    return {r["stem"]: r["alternate_of"] for r in load_json(box.transcripts / "index.json")["lectures"]}


for name, first, second in (("first", 1500, 1200), ("second", 1200, 1500)):
    @case("classify", f"alternates-{name}-is-clearer", args=(first, second))
    def clearer(box: Box, first: int, second: int):
        "Of two recordings of one lecture, the one with more words stays in the course folder. The other says which one that is."
        lists(box, SCHOOL)
        a, b = lecture(box, WED, first), lecture(box, "2026-11-04 14.12", second)
        box.pipeline("--nightly", "--force", env={**RULES, **NIGHT})
        best, other = (a, b) if first > second else (b, a)
        same(alternates(box), {best: None, other: best}, "alternates in the catalog")
        same(box.files(box.home / "School"), [f"MATH101/Lectures/{best}{e}" for e in (".json", ".md", ".srt")], "course folder")
        same(box.files(box.transcripts / "Calculus"), sorted(f"{s}{e}" for s in (a, b) for e in (".fast.json", ".json", ".md", ".srt")),
             "transcripts kept")
        heads = {s: re.findall(r"- Second recording.*", (box.transcripts / f"Calculus/{s}.md").read_text()) for s in (a, b)}
        same(heads, {best: [], other: [f"- Second recording of this lecture; the clearer one is `{best}.md`"]}, "headers")


@case("classify", "alternates-stay-out")
def alternates_stay_out(box: Box):
    "Copying every transcript to the course folders again leaves the second recording of a lecture out, as the accurate pass did."
    lists(box, SCHOOL)
    best, other = lecture(box, WED, 1500), lecture(box, "2026-11-04 14.12", 1200)
    box.pipeline("--nightly", "--force", env={**RULES, **NIGHT})
    same(alternates(box), {best: None, other: best}, "alternates in the catalog")
    box.pipeline("--publish-all", env=RULES)
    same(box.files(box.home / "School"), [f"MATH101/Lectures/{best}{e}" for e in (".json", ".md", ".srt")], "course folder")


# ---------------------------------------------------------------- odd word lists


CODED, NAMED = f"{WED} MATH101.m4a", "2026-11-05 14.10 Calculus.m4a"


def with_lists(box: Box) -> tuple:
    """What the lists change: the class by nickname and by name, the words, the copies, and that a club is no class."""
    got = sort(box, CODED, NAMED, text="Welcome to Calc and the squeeze serum.")
    words = [" ".join(t["text"] for t in load_json(p)["turns"]) for p in sorted(box.transcripts.rglob("2026-11-*.json"))]
    copies = box.files(box.home / "School")
    return got[CODED][0], got[NAMED][0], words, copies, sort(box, "club.m4a", text=CHESS_TALK)["club.m4a"][0]


AS_WRITTEN = ("Calculus", "Calculus", ["Welcome to Calc and the squeeze theorem."] * 2,
              [f"MATH101/Lectures/2026-11-0{d} 14.10 Calculus{e}" for d in (4, 5) for e in (".json", ".md", ".srt")], None)


@case("classify", "list-with-windows-lines")
def crlf(box: Box):
    "A word list saved with Windows line endings names, corrects, copies and keeps out just the same."
    lists(box, {n: t.replace("\n", "\r\n") for n, t in {**SCHOOL, "Chess Club": CHESS}.items()})
    same(with_lists(box), AS_WRITTEN, "classes, words, copies, club")


@case("classify", "list-with-a-byte-order-mark")
def bom(box: Box):
    "A word list saved with a byte order mark names, corrects, copies and keeps out just the same."
    lists(box, {n: "\ufeff" + t for n, t in {**SCHOOL, "Chess Club": CHESS}.items()})
    same(with_lists(box), AS_WRITTEN, "classes, words, copies, club")


@case("classify", "list-that-cannot-be-read")
def latin1(box: Box):
    "One word list that is not UTF-8 does not stop the recordings of the other classes."
    lists(box, {"Quantum": "@match: PHY250\nSchr\u00f6dinger\n".encode("latin-1")})
    same(sort(box, f"{WED} Calculus.m4a"), {f"{WED} Calculus.m4a": ("Calculus", "")}, "class")


@case("classify", "lists-without-words")
def empty_lists(box: Box):
    "An empty word list still names its class and never wins on content. With no lists at all, everything stays unsorted."
    (box.vocab / "Empty.txt").write_text("")
    (box.vocab / "Notes.txt").write_text("# only a comment\n\n")
    named = f"{WED} Empty.m4a"
    same(sort(box, named, MEETING, text=CALC_TALK, **HAIKU, CLAUDE_BIN="/none"),
         {named: ("Empty", ""), MEETING: (None, f"{NOT_YET}content: no classes; {NO_EMBED}")},
         "classes")
    shutil.rmtree(box.vocab)
    box.plan("claude", {"answers": [SURE]})
    later = "2026-11-05 14.10 Meeting.m4a"
    same(sort(box, later, text=CALC_TALK, **HAIKU), {later: (None, (
        "timetable: nothing recorded before on Thu around 14:10; content: no classes; semantic similarity: no classes"))}, "no lists")
    same(box.calls("claude"), [], "questions to Claude")


@case("classify", "calendar-with-windows-lines")
def calendar_crlf(box: Box):
    "The calendar finds a class by every name on its list, however the list was saved."
    titles = ("Calc", "MATH101", "MATH101 Tutorial", "PHYS110", "Chess")
    week = box.json("week.json", [{"summary": t, "status": "confirmed", "start": {"dateTime": f"2026-11-04T{9 + i:02}:00:00-05:00"}}
                                  for i, t in enumerate(titles)])
    want = [("Calculus", "lecture"), ("Calculus", "lecture"), ("Calculus", "tutorial"), ("Physics", "lecture"), ("Chess Club", "event")]
    saved = {}
    for how, change in (("Mac", lambda t: t), ("Windows", lambda t: t.replace("\n", "\r\n"))):
        lists(box, {n: change(t) for n, t in (("Calculus", CALCULUS + "@remind: lectures, tutorials\n"), ("Physics", PHYSICS), ("Chess Club", CHESS))})
        box.app("--selftest-calendar", week, box.out / f"{how}.json")
        saved[how] = [(s["className"], s["kind"]) for s in load_json(box.out / f"{how}.json")["slots"]]
    same(saved, {"Mac": want, "Windows": want}, "classes on the calendar")

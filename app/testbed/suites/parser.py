"""Every timetable in the parser corpus (app/testdata/parser-db)."""
import hashlib
import json
import re
import time
import unicodedata

from bed import APP, CACHE, PARSER, Box, Known, case, expect, load_json, photo_reader, same

SET = ["-reminderOn", "YES", "-reminderMinutes", "10"]


def parse(box: Box, spec: dict):
    # Calendars give some times in UTC, and the catalog says what they are in Toronto.
    out = box.out / "slots.json"
    # The same photo is recognized once, not on every run. What another version of the reader made of it does not count.
    reader = hashlib.sha256(b"".join(p.read_bytes() for p in sorted(APP.glob("schedule*.swift")))).hexdigest()[:12]
    photos = CACHE / "ocr" / reader
    photos.mkdir(parents=True, exist_ok=True)
    pictures = (PARSER / spec["source"]).suffix in (".png", ".jpg", ".pdf")
    binary, env = photo_reader() if pictures else (box.binary, {})
    box.run([binary, "--selftest-import", PARSER / spec["source"], spec["asOf"], out, *SET],
            env={**env, "TZ": "America/Toronto", "MEETINGS_DIR": PARSER / "vocab" / spec["vocab"], "CACHES_DIR": photos})
    got = sorted(slot["key"] for slot in load_json(out)["slots"])
    want = sorted(spec.get("expect") or [])
    if spec.get("knownGap"):
        same(got == want, False, "this timetable is read now, so its knownGap mark can go; read in full")
        raise Known(f"known gap: {len(set(got) & set(want))} of {len(want)} classes")
    missing, extra = [k for k in want if k not in got], [k for k in got if k not in want]
    same({"missing": missing, "extra": extra}, {"missing": [], "extra": []}, "classes")
    same(got, want, "classes, with repeats")


for spec in load_json(PARSER / "catalog.json")["cases"]:
    case("parser", spec["id"], args=(spec,), timeout=120)(parse)


# ---------------------------------------------------------------- many small timetables, as people paste them

DAYS = dict(zip("MTWRFSU", ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")))
WANT = re.compile(r"([MTWRFSU]+) (\d+:\d\d)(?:-(\d+:\d\d))? (\S.*?)(?: (tutorial|event))?(?: \[(.*?)\])?(?: @ (.*))?$")


def samples(name: str) -> list:
    """What to call each timetable in lists/<name>.txt, its text, and what a person reads in it."""
    text = (PARSER / "lists" / f"{name}.txt").read_text(encoding="utf-8")
    if name == "lines":
        rows = [line.rsplit(" => ", 1) for line in text.splitlines() if not line.startswith("# ")]
        return [(line, line.replace("<tab>", "\t"), want.split(" ; ")) for line, want in rows]
    out = []
    for block in text.rstrip("\n").split("\n=====\n")[1:]:
        shown, want = block.rsplit("\n-----\n", 1)
        title, _, rest = shown.partition("\n") if shown.startswith("## ") else ("", "", shown)
        out.append((title[3:] or shown.replace("\n", " / ")[:90], rest, want.split("\n")))
    return out


def readings(box: Box, texts: list, words=None, day="2026-09-14", args=()) -> list:
    "The lines the app writes for each of these timetables, read on that day."
    ask, answer = box.out / "asked.txt", box.out / "read.txt"
    ask.write_text("\n=====\n".join(texts), encoding="utf-8")
    box.run([box.binary, "--selftest-lists", ask, day, answer, *args], env={"TZ": "America/Toronto", "MEETINGS_DIR": words or box.out / "no word lists"})
    answers = answer.read_text(encoding="utf-8").split("\n=====\n")
    same(len(answers), len(texts), "timetables read")
    return answers


def word_lists(box: Box, lists: dict):
    """A folder with these word lists, {class: its names}, to read a timetable with."""
    folder = box.out / f"word lists {len(list(box.out.glob('word lists *')))}"
    (folder / "Vocab").mkdir(parents=True)
    for name, match in lists.items():
        (folder / "Vocab" / f"{name}.txt").write_text(f"@match: {match}\n", encoding="utf-8")
    return folder


def compared(box: Box, asked: list, words=None) -> list:
    """(what it is called, what is read, what a person reads) for each of these samples. A room of "?" is not compared."""
    out = []
    for (title, _, want), read in zip(asked, readings(box, [text for _, text, _ in asked], words)):
        have = {}
        for line in filter(None, read.split("\n")):
            day, start, end, course, kind, called, room = line.split("\t")
            have[(day, start, end, course, kind, "" if called == course else called)] = room
        wanted = {}
        for line in want if want != ["-"] else []:
            days, start, end, course, kind, called, room = WANT.match(line).groups(default="")
            for day in days:
                key = (DAYS[day], start.zfill(5), end and end.zfill(5), course, kind or "lecture", called)
                wanted[key] = have.get(key, "") if room == "?" else room
        out.append((title, have, wanted))
    return out


def all_right(rows: list) -> None:
    def said(classes: dict) -> str:
        return "; ".join(" ".join(filter(None, key)) + (f" @ {room}" if room else "") for key, room in sorted(classes.items())) or "nothing"
    wrong = [f"{title}: read {said(have)}, not {said(want)}" for title, have, want in rows if have != want]
    expect(not wrong, f"{len(wrong)} timetables are read in another way than a person reads them.\n" + "\n".join(wrong[:8]))


@case("parser", "lists-lines", timeout=120)
def lists_lines(box: Box):
    "A class in one line is read with its days, hours, kind and room, however they are written."
    all_right(compared(box, samples("lines")))


@case("parser", "lists-pasted", timeout=120)
def lists_pasted(box: Box):
    "Pasted timetables of many kinds give their classes, and what is no class stays out."
    all_right(compared(box, samples("lists")))


HEAD = ["Example University", "Jane Doe Student ID 1234567", "Fall 2026 Class Schedule"]
ON_A_PAGE = {
    "a heading over it": lambda ls: ["Fall 2026", *ls],
    "lines under it": lambda ls: [*ls, "Total credits: 15", "© 2026 Example University"],
    "a margin": lambda ls: ["    " + line for line in ls],
    # Not a table with commas, nor days that are one letter in each line: no page ends in there.
    "a second page": lambda ls: [*HEAD, *ls[:len(ls) // 2], "Page 1 of 2", *HEAD, *ls[len(ls) // 2:], "Page 2 of 2"]
                     if len(ls) > 3 and ls[0].count(",") < 3 and all(len(line) != 1 for line in ls) else ls,
}


RANGE = re.compile(r"(?i)(\d[:.]\d\d(?: ?[ap]\.?m\.?)?|\d ?[ap]\.?m\.?) ?[-–] ?(?=\d{1,2}(?:[:.]\d\d| ?[ap]\.?m))")


@case("parser", "lists-till", timeout=120)
def lists_till(box: Box):
    "Where a word stands between two times, \"till\" and \"untill\" read as \"until\" does, in capitals too."
    asked = [(title, text) for title, text, _ in samples("lists") if RANGE.search(text)]
    expect(len(asked) > 500, f"only {len(asked)} timetables have a range of times")
    until, *others = ([sorted(answer.split("\n")) for answer in readings(box, [RANGE.sub(rf"\1 {word} ", text) for _, text in asked])]
                      for word in ("until", "till", "TILL", "untill"))
    wrong = [f"{title}: {got}, not {want}" for other in others for (title, _), got, want in zip(asked, other, until) if got != want]
    expect(not wrong, f"{len(wrong)} timetables are read in another way.\n" + "\n".join(wrong[:8]))


@case("parser", "lists-on-a-page", timeout=180)
def lists_on_a_page(box: Box):
    "What stands around a pasted timetable changes nothing in it: a heading, a total, a margin, the foot and the head of a page in the middle."
    asked = [(title, text.split("\n")) for title, text, _ in samples("lists")]
    # One run for each page: all of them in one would come close to the limit on a slow Mac.
    read = [sorted(answer.split("\n")) for put in (list, *ON_A_PAGE.values()) for answer in readings(box, ["\n".join(put(lines)) for _, lines in asked])]
    wrong = [f"{how}: {title}: {read[len(asked) * n + i]}, not {read[i]}" for n, how in enumerate(ON_A_PAGE, 1) for i, (title, _) in enumerate(asked)
             if read[len(asked) * n + i] != read[i]]
    expect(not wrong, f"{len(wrong)} timetables are read in another way on a page.\n" + "\n".join(wrong[:8]))


@case("parser", "lists-weeks-later", timeout=120)
def lists_weeks_later(box: Box):
    "A timetable of a week under the date it was printed says the same three weeks later: the app reads it again at each launch."
    dated = re.compile(r"(?i)\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b|\d/\d|20\d\d")
    asked = [(title, "September 14, 2026\n" + text) for title, text, want in samples("lists")
             if not dated.search(text) and len({day for line in want if line != "-" for day in line.split()[0]}) > 1]
    first, later = ([sorted(answer.split("\n")) for answer in readings(box, [text for _, text in asked], day=day)] for day in ("2026-09-14", "2026-10-05"))
    wrong = [f"{title}: {then}, not {now}" for (title, _), now, then in zip(asked, first, later) if then != now]
    expect(len(asked) > 300, f"only {len(asked)} timetables of a week")
    expect(not wrong, f"{len(wrong)} timetables say something else three weeks later.\n" + "\n".join(wrong[:8]))


@case("parser", "big-and-odd-files", timeout=120)
def big_and_odd_files(box: Box):
    "A long timetable, empty rows, a line of dots, and a file that is one long line are read in seconds, also with word lists: the app reads its timetable again at each launch, and waits for it."
    classes = "Course,Title,Days,Start Time,End Time,Room\n" + "".join(f"MATH{100 + i},Calculus,MWF,{8 + i}:00,{8 + i}:50,Hall 1{i}0\n" for i in range(6))
    odd = {
        "a thousand empty rows": classes + ",,,,,\n" * 1000,
        "a wide empty table": "Mon\tTue\tWed\n" + ("\t" * 255 + "\n") * 300,
        "six hundred classes": "".join(f"MATH {100 + i}\nSection 001\nMWF {8 + i % 9}:00 - {8 + i % 9}:50\nHall {i}\nStaff\n" for i in range(600)),
        "an unknown kind in one line": json.dumps([{"name": f"MATH{100 + i % 6} Lecture", "from": f"{8 + i % 10}:00", "to": f"{8 + i % 10}:50", "on": "Mon"} for i in range(1000)]),
        "times in one line": " ".join(f"{8 + i % 10}:{i % 60:02}" for i in range(650)),
        "times in one longer line": " ".join(f"{8 + i % 10}:{i % 60:02}" for i in range(5000)),
        # "Total ........ 100 points": a pattern that can take such a line apart in many ways tries them all.
        "lines of dots": "MATH 101 MWF 9:00-9:50\n" + "\n".join(f"{word} {sign * 60} 100 points" for word in ("Total", "Credits: 3", "Fall 2026", "Page")
                                                                 for sign in (".", ". ", "-", "_", "*", "/", ",", "1.", "1 ", "2026-", "2026 ", "Fall ", "a ", "A1 ", "Mon ")),
        # A web page keeps the blanks of its source before each line. A pattern that can begin at any of them tries the whole line from each.
        "a page with wide margins": "MATH 101 MWF 9:00-9:50\n" + "\n".join(" " * 3000 + f"Notes for part {i} of the outline, to be read before the lecture" for i in range(150)),
        # Each line that can be a room asks what stands under the lines beside it, and the word lists are asked for every one.
        "a thousand lines like Topic 4": "MATH 101\nMWF 9:00 AM - 9:50 AM\n" + "".join(f"Topic {1 + i % 9}\n" for i in range(1000)) + "TR 11:00 AM - 12:15 PM\n",
        "a thousand codes under a time": "MATH 101\nMWF 9:00 AM - 9:50 AM\n" + "".join(f"KIN {100 + i % 800}\n" for i in range(1000)),
    }
    slow, lists = {}, word_lists(box, {f"MATH{100 + i}": f"MATH{100 + i}" for i in range(20)})
    for what, text in odd.items():
        began = time.monotonic()
        read = readings(box, [text], lists)[0]
        slow[what] = round(time.monotonic() - began, 1)
        if what == "a thousand empty rows":
            same(len(read.split("\n")), 18, "classes in a week, from a table with a thousand empty rows")
    same({what: seconds for what, seconds in slow.items() if seconds > 15}, {}, "seconds, where it took more than 15")


@case("parser", "accents-written-two-ways", timeout=120)
def accents_written_two_ways(box: Box):
    "An accent is one character or a letter and a mark. What was read in a line written the one way is not taken for the same line written the other way, where all places are others."
    text = "MATH 101 Séance élégante é MWF 9:00-9:50"     # the time last, so that a place of the longer line is none of the shorter one
    both = [unicodedata.normalize(form, text) for form in ("NFD", "NFC")]
    alone = [readings(box, [one])[0] for one in both]
    same([len(read.split("\n")) for read in alone], [3, 3], "classes in a week")
    same(readings(box, both + both[::-1]), alone + alone[::-1], "the same timetables, read after each other")


@case("parser", "lists-names", timeout=120)
def lists_names(box: Box):
    "Timetables that call a class by a name are read with the names in the word lists."
    all_right(compared(box, samples("names"), PARSER / "vocab" / "names"))


@case("parser", "lists-word-lists", timeout=120)
def lists_word_lists(box: Box):
    "A timetable keeps its classes once they have word lists, made by a first recording, on the Canvas card or by hand: a title in them can stand on a line of its own, and be the name of a building too."
    rows = []
    for title, text, want in samples("listed"):
        lists, _, text = text.partition("\n")
        words = word_lists(box, dict(one.split(" = ") for one in lists.removeprefix("word lists: ").split("; ")))
        rows += compared(box, [(title, text, want)], words)
    all_right(rows)


def lists_after_recordings(box: Box, half: int):
    "The first recording of a class gives it a word list with its code. The timetable says the same when it is read again, whether all classes have one or only some."
    asked = [one for one in samples("lists") if "BEGIN:VEVENT" not in one[1]]   # in a calendar every event about a known class counts
    classes = [set(re.findall(r"(?m)^\S+ \S+ ([A-Z]+\d\w*)", "\n".join(want))) for _, _, want in asked]

    def is_only_a_class(code: str, group: range) -> bool:
        "No timetable read with it has a room that is written like it."
        letters, number = re.match(r"([A-Z]+)(.*)", code).groups()
        written = re.compile(rf"(?i)(?<![a-z]){letters}[^a-z0-9\n]{{0,3}}{number}(?!\d)")
        return all(code in classes[i] for i in group if written.search(asked[i][1]))

    def said(answers: list) -> list:
        return [sorted(line.split("\t")[:5] for line in answer.split("\n")) for answer in answers]
    # Only a few at once: a code that is a class in one timetable is a room in another, and each word list takes time.
    groups = [range(at, min(at + 25, len(asked))) for at in range(0, len(asked), 25)][half::2]
    before, wrong, complete = said(readings(box, [asked[i][1] for group in groups for i in group])), [], 0
    for group in groups:
        own = sorted(code for code in set().union(*(classes[i] for i in group)) if is_only_a_class(code, group))
        complete += sum(bool(classes[i]) and classes[i] <= set(own) for i in group)
        first, before = before[:len(group)], before[len(group):]
        for some, which in {"": own, " of some classes": own[::2]}.items():
            after = said(readings(box, [asked[i][1] for i in group], word_lists(box, {code: code for code in which})))
            wrong += [f"{asked[i][0]}{some}: {now}, not {then}" for i, then, now in zip(group, first, after) if then != now]
    read = sum(map(len, groups))
    expect(complete > read / 2, f"only {complete} of {read} timetables have a word list for each class")
    expect(not wrong, f"{len(wrong)} timetables say something else after the first recordings.\n" + "\n".join(wrong[:8]))


for half in (0, 1):   # every other 25 timetables each: all of them in one case took most of its time on GitHub's Macs
    case("parser", f"lists-after-recordings-{half + 1}", timeout=180, args=(half,))(lists_after_recordings)


@case("parser", "lists-open", timeout=120)
def lists_open(box: Box):
    "The timetables that are not read right yet are the ones noted in lists/open.txt."
    rows = compared(box, samples("open"))
    same([title for title, have, want in rows if have == want], [], "read right now, so they belong in lists/lists.txt")
    raise Known(f"{len(rows)} timetables that are not read right yet")


CALENDARS = {"Buddhist": ("th_TH@calendar=buddhist", "buddhist"), "Japanese": ("ja_JP@calendar=japanese", "japanese"),
             "Islamic": ("ar_SA@calendar=islamic-umalqura", "islamic-umalqura"), "Hebrew": ("he_IL@calendar=hebrew", "hebrew")}


@case("parser", "other-calendars", timeout=180)
def other_calendars(box: Box):
    "A Mac with another calendar than the Gregorian one reads the same classes on the same days in every timetable."
    lists = [text for _, text, _ in samples("lists") if re.search(r"20\d\d|\d/\d|(?i:jan|feb|sep|oct|nov|dec)", text)]
    expect(len(lists) > 50, f"only {len(lists)} timetables with a date")
    specs = [s for s in load_json(PARSER / "catalog.json")["cases"]
             if s.get("expect") and not s.get("knownGap") and (PARSER / s["source"]).suffix not in (".png", ".jpg", ".pdf")]
    kinds = {}
    for s in specs:
        kinds.setdefault((PARSER / s["source"]).suffix, []).append(s)
    files = [s for of_kind in kinds.values() for s in of_kind[:2]]
    # "## Thu Oct 22", as the command of an MCP server says it, for a week that goes into the next year
    week = APP / "testdata" / "schedule-newyear.txt"

    def read(name: str, args: tuple) -> dict:
        got = {"lists": readings(box, lists, args=args)}
        out = box.out / "slots.json"
        for s in files:
            box.app("--selftest-import", PARSER / s["source"], s["asOf"], out, *SET, *args,
                    env={"TZ": "America/Toronto", "MEETINGS_DIR": PARSER / "vocab" / s["vocab"]})
            got[s["id"]] = sorted(slot["key"] for slot in load_json(out)["slots"])
        box.app("--selftest-schedule", week, "2026-12-30", out, *SET, *args)
        got["the week of new year"] = sorted(slot["key"] for slot in load_json(out)["slots"])
        return got

    usual = read("Gregorian", ())
    expect(usual["the week of new year"], "nothing is read in the week of new year")
    wrong = [f"{name}: {what}: {str(got)[:300]}, not {str(usual[what])[:300]}"
             for name, (locale, calendar) in CALENDARS.items()
             for what, got in read(name, ("-AppleLocale", locale, "-AppleCalendar", calendar)).items() if got != usual[what]]
    expect(not wrong, f"{len(wrong)} are read differently.\n" + "\n".join(wrong[:8]))

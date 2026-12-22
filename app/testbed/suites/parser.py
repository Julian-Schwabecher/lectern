"""Every timetable in the parser corpus (app/testdata/parser-db)."""
import hashlib
import re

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


def compared(box: Box, name: str, words=None) -> list:
    """(what it is called, what is read, what a person reads) for each timetable in lists/<name>.txt. A room of "?" is not compared."""
    asked = samples(name)
    ask, answer = box.out / "asked.txt", box.out / "read.txt"
    ask.write_text("\n=====\n".join(text for _, text, _ in asked), encoding="utf-8")
    box.run([box.binary, "--selftest-lists", ask, "2026-09-14", answer], env={"TZ": "America/Toronto", "MEETINGS_DIR": words or box.out / "no word lists"})
    answers = answer.read_text(encoding="utf-8").split("\n=====\n")
    same(len(answers), len(asked), "timetables read")
    out = []
    for (title, _, want), read in zip(asked, answers):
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


def all_right(box: Box, name: str, words=None) -> None:
    def said(classes: dict) -> str:
        return "; ".join(" ".join(filter(None, key)) + (f" @ {room}" if room else "") for key, room in sorted(classes.items())) or "nothing"
    wrong = [f"{title}: read {said(have)}, not {said(want)}" for title, have, want in compared(box, name, words) if have != want]
    expect(not wrong, f"{len(wrong)} timetables are read in another way than a person reads them.\n" + "\n".join(wrong[:8]))


@case("parser", "lists-lines", timeout=120)
def lists_lines(box: Box):
    "A class in one line is read with its days, hours, kind and room, however they are written."
    all_right(box, "lines")


@case("parser", "lists-pasted", timeout=120)
def lists_pasted(box: Box):
    "Pasted timetables of many kinds give their classes, and what is no class stays out."
    all_right(box, "lists")


@case("parser", "lists-names", timeout=120)
def lists_names(box: Box):
    "Timetables that call a class by a name are read with the names in the word lists."
    all_right(box, "names", PARSER / "vocab" / "names")


@case("parser", "lists-open", timeout=120)
def lists_open(box: Box):
    "The timetables that are not read right yet are the ones noted in lists/open.txt."
    rows = compared(box, "open")
    same([title for title, have, want in rows if have == want], [], "read right now, so they belong in lists/lists.txt")
    raise Known(f"{len(rows)} timetables that are not read right yet")

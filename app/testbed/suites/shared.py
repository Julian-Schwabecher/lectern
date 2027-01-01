"""The cases that both apps have to answer alike (app/testdata/shared). SharedCasesTests.cs runs them for Windows."""
import json
import re
import unicodedata

from bed import TESTDATA, Box, case, load_json, same
from suites.account_client import Mac, Nowhere

SHARED = TESTDATA / "shared"


def register(name: str, suite: str, fn) -> None:
    """One case of the bed for each in the file. Where the Mac is the one that is wrong, it is a known bug of this case."""
    for spec in load_json(SHARED / name)["cases"]:
        def run(box: Box, spec=spec):
            fn(box, spec)
        run.__doc__ = spec["about"]
        known = spec.get("known", {})
        case("shared", f"{suite}-{spec['id']}", known=known["why"] if known.get("app") == "mac" else "")(run)


def lines(found) -> list:
    """In one order, and an accent in one form: a Mac gives the name of a file as it was written."""
    return sorted(unicodedata.normalize("NFC", line) for line in found)


def word_lists(box: Box, spec: dict) -> dict:
    for name, text in spec["lists"].items():
        (box.vocab / f"{name}.txt").write_bytes(text.encode())
    return {"TZ": "America/Toronto", "MEETINGS_DIR": box.meetings}


# ---------------------------------------------------------------- the account


def typed(answer):
    """What a typed recovery key came to, as account.json says it: "key", "typing", "length 55" or "character 3"."""
    if answer == KEYS["key"]:
        return "key"
    return re.sub(r"^error (\w+)(?:\((?:group: )?(\d+)\))?$", lambda m: " ".join(filter(None, m.groups())), str(answer))


def opened(answer):
    return answer.removeprefix("error ") if isinstance(answer, str) else answer


KEYS = load_json(SHARED / "account.json")


def answers(box: Box, what: str, steps: list, read=lambda answer: answer) -> None:
    """Every row of one list in account.json, in one run of the app. A row names what is wrong by its "about"."""
    rows = KEYS[what]
    got = [read(a) for a in Mac(box, Nowhere).do(*steps)]
    want = [row["want"] if "want" in row else row["sealed"] if what == "seals" else row["record_id"] for row in rows]
    same(len(got), len(rows), f"answers for {what}")
    name = lambda i, row: f"{i + 1}: {row.get('about') or row['kind'] + ' ' + row['id']}"
    wrong = {name(i, row): (g, w) for i, (row, g, w) in enumerate(zip(rows, got, want)) if g != w}
    same({k: g for k, (g, _) in wrong.items()}, {k: w for k, (_, w) in wrong.items()}, what)


# A known difference where the Mac is wrong would need a case of its own here, as the cases of the other files have.
same([row["about"] for rows in KEYS.values() if isinstance(rows, list) for row in rows if row.get("known", {}).get("app") == "mac"], [], "known bugs of the Mac in account.json")


@case("shared", "account-names")
def account_names(box: Box):
    "The id a class or a lecture has on the server, the key check and the recovery key are what both apps make of one key."
    same(Mac(box, Nowhere, "key").do(["key-check", KEYS["key"]], ["recovery", KEYS["key"]]), [KEYS["key_check"], KEYS["recovery"]], "key check, recovery key")
    answers(box, "ids", [["record-id", KEYS["key"], {"kind": r["kind"], "id": r["id"]}] for r in KEYS["ids"]])


@case("shared", "account-sealing")
def account_sealing(box: Box):
    "With the same random bytes, a record is sealed byte for byte as the other app seals it."
    answers(box, "seals", [["seal-fixed", KEYS["key"], r["item"], r["rev"]] for r in KEYS["seals"]])
    names = Mac(box, Nowhere, "names").do(*(["record-id", KEYS["key"], r["item"]] for r in KEYS["seals"]))
    again = Mac(box, Nowhere, "again").do(*(["open", KEYS["key"], r["sealed"], name, r["rev"]] for r, name in zip(KEYS["seals"], names)))
    same(again, [r["item"] for r in KEYS["seals"]], "opened again")


@case("shared", "account-opening")
def account_opening(box: Box):
    "Records from before and from the other app open, and damaged, swapped and newer ones are told apart."
    names = Mac(box, Nowhere, "names").do(*(["record-id", KEYS["key"], {"kind": r["kind"], "id": r["id"]}] for r in KEYS["opens"]))
    answers(box, "opens", [["open", KEYS["key"], r["sealed"], name, r["rev"]] for r, name in zip(KEYS["opens"], names)], opened)


@case("shared", "account-typed-key")
def account_typed_key(box: Box):
    "A recovery key is read as people type it, and both apps name the same mistake."
    answers(box, "typed", [["typed", r["typed"]] for r in KEYS["typed"]], typed)


# ---------------------------------------------------------------- a calendar


def calendar(box: Box, spec: dict):
    "The events of a calendar that are classes: which class, which kind, when and where."
    env = word_lists(box, spec)
    events, picks, out = box.out / "events.json", box.out / "picks.json", box.out / "slots.json"
    events.write_text(json.dumps(spec["events"]), encoding="utf-8")
    picks.write_text(json.dumps(spec.get("picks", [])), encoding="utf-8")
    box.app("--selftest-google-lectures", events, picks, out, env=env)
    got = []
    for slot in load_json(out)["slots"]:
        # "MATH101 lecture, Hall 1130 (Thu Oct 22 14:00)", and an event without its kind
        room = re.search(r"^.*?(?:, (.*))? \(\w{3} \w{3} \d+ \d\d:\d\d\)$", slot["label"])[1]
        got.append(" | ".join(filter(None, [slot["key"], slot["className"], room])))
    same(lines(got), lines(spec["want"]), "classes")


register("calendar.json", "calendar", calendar)


# ---------------------------------------------------------------- recordings


def recordings(box: Box, spec: dict):
    "Which classes of a timetable have a recording, which were missed, and which one a new recording is for."
    env = word_lists(box, spec)
    for name, text in spec["files"].items():
        file = box.meetings / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(text.encode())
    asked = spec["want"].get("record_for") or {"": ""}
    for n, (name, want) in enumerate(asked.items()):
        # Lectern was opened first today, so the first recording is where looking for missed classes begins, as on Windows.
        plan = {"now": spec["now"], "since": spec["now"], "slots": spec["slots"], "recordNamed": name}
        if "recording" in spec:
            plan["recording"] = spec["recording"]
        (box.root / "case.json").write_text(json.dumps(plan), encoding="utf-8")
        out = box.out / f"missed{n}.json"
        box.app("--selftest-missed", box.root, out, env=env)
        said = load_json(out)
        if n == 0:
            same({"recorded": lines(said["matched"]), "missed": lines(slot["key"] for slot in said["missed"])},
                 {what: lines(spec["want"][what]) for what in ("recorded", "missed")}, "classes")
        same(said["recordFor"], want, f"Record for {name}")


register("recordings.json", "recordings", recordings)

"""What somebody changes in a transcript in the app: it gets into every file of the lecture, and the accurate pass keeps it."""
from __future__ import annotations

import json
import os

from bed import PIPELINE, RUN, Box, case, expect, load_json, same, tone
from suites.fastpass import CALC, REC, go, lecture
from suites.nightly import NEWEST, NIGHT, STEM, accurate, course, draft, night, turn
from suites.questions import talk
from suites.saving import sweep
from suites.windows import drive, reader

TALKS = [turn(0, 20, "Shall we begin with the first problem."), turn(20, 32, "I did not get the second one.", "Speaker 2"),
         turn(32, 50, "Then we look at that one together."), turn(50, 58, "Mine came out as zero.", "Speaker 3")]


def edit(box: Box, j, n: int, do: str = "name", ok: bool | None = True, **more) -> dict:
    """One edit, as the app asks for it: about turn n as it is on the page now, unless `seen` says otherwise."""
    d = load_json(j) if j.exists() else {}
    t = d["turns"][n] if d else {}
    asked = {"do": do, "id": d.get("id"), "turn": n, "seen": {k: t.get(k) for k in ("start", "speaker", "text")}, **more}
    said = box.pipeline("--edit", j, stdin=json.dumps(asked), ok=ok)
    return json.loads(said.stdout.splitlines()[-1])


def who(j, key: str = "turns") -> list:
    """Who speaks, turn by turn, with Lectern's own label where there is another name."""
    return [f"{t['speaker']} ({t['label']})" if "label" in t else t["speaker"] for t in load_json(j)[key]]


def said_by(path, *names) -> list[int]:
    """How often each name stands in a file."""
    text = path.read_text()
    return [text.count(n) for n in names]


@case("edits", "name-in-every-file")
def in_every_file(box: Box):
    "A new name is in the .md, .srt and .json, also where a lecture leaves speech out, and in the course folder's copies. An emptied name brings the label back, and then every file is as it was."
    school = box.root / "school"
    talk(box, slot={"class": "Calculus", "kind": "lecture"})
    go(box, classes={"Calculus": CALC + f"@folder: {school}\n"})
    j = box.transcripts / f"Calculus/{REC}.json"
    files = [f.with_suffix(ext) for f in (j, school / j.name) for ext in (".md", ".srt", ".json")]
    os.utime(j.with_suffix(".md"), (1e9, 1e9))
    was, shown, every = {f: f.read_bytes() for f in files}, who(j), who(j, "all_turns")
    asker = shown[1]
    same(edit(box, j, 1, name="  Alex   *Kim* "), {"ok": True, "path": str(j), "shared": True}, "the answer")
    same(who(j), [shown[0], f"Alex Kim ({asker})", shown[2]], "who speaks")
    same(sorted(set(who(j, "all_turns")) - set(every)), [f"Alex Kim ({every[2]})"], "who speaks in everything that was said")
    same([w for w, e in zip(who(j, "all_turns"), every) if w != e], [f"Alex Kim ({every[2]})"], "only the asker has the name there")
    same(load_json(j)["speakers"], [shown[0], "Alex Kim"], "the list of speakers")
    for f in files[:2]:
        same(said_by(f, "Alex Kim", asker), [2 if f.suffix == ".md" else 1, 0], f.name)
    same({f.name: f.read_bytes() for f in files[3:]}, {f.name: f.read_bytes() for f in files[:3]}, "the course folder")
    same(int(j.with_suffix(".md").stat().st_mtime), 10 ** 9, "the date of the page: study notes made from it are not old now")
    edit(box, j, 1, name=" ")
    same({f: f.read_bytes() == b for f, b in was.items()}, dict.fromkeys(files, True), "the files after the name was emptied")
    same(box.files(box.meetings / "Replaced"), [], "copies of files nobody had changed")


@case("edits", "two-with-one-name")
def one_name(box: Box):
    "Two speakers can have one name, and each can get its own label back, or both together."
    j = draft(box, turns=TALKS)
    edit(box, j, 1, name="Alex")
    edit(box, j, 3, name="Alex")
    same((who(j), load_json(j)["speakers"]), (["Speaker 1", "Alex (Speaker 2)", "Speaker 1", "Alex (Speaker 3)"], ["Speaker 1", "Alex"]), "both")
    edit(box, j, 3, name="")
    same(who(j), ["Speaker 1", "Alex (Speaker 2)", "Speaker 1", "Speaker 3"], "one of them undone")
    edit(box, j, 3, name="Alex")
    edit(box, j, 1, name="Sam", all=True)
    same(who(j), ["Speaker 1", "Sam (Speaker 2)", "Speaker 1", "Sam (Speaker 3)"], "both at once")
    edit(box, j, 1, name="Speaker 1")   # the name of another speaker is a name like any other
    same(who(j), ["Speaker 1", "Speaker 1 (Speaker 2)", "Speaker 1", "Sam (Speaker 3)"], "named like another")
    edit(box, j, 1, name="")
    same(who(j)[1], "Speaker 2", "and back")


@case("edits", "page-changed-by-hand")
def by_hand(box: Box):
    "Notes, fixed words and a single renamed line that somebody wrote into the .md stay. A name put there by find and replace gives way. A changed .srt is kept in Replaced."
    j = draft(box, turns=TALKS)
    md, srt = j.with_suffix(".md"), j.with_suffix(".srt")
    mine = (md.read_text().replace("Speaker 2", "Alx").replace("came out as zero", "came out as **zero**")
            .replace("**Speaker 1** [00:32]", "**Kim** [00:32]") + "Ask about this in office hours.\n\n**Speaker 1** was late.\n")
    md.write_text(mine)
    old = srt.read_text()   # not as Lectern writes it
    edit(box, j, 1, name="Alex")
    edit(box, j, 0, name="Robin")
    same(md.read_text(), mine.replace("Alx", "Alex").replace("**Speaker 1** [00:00]", "**Robin** [00:00]"), "the page")
    same([p.read_text() for p in (box.meetings / "Replaced/edited/Calculus").iterdir()], [old], "the kept subtitles")
    same([n > 0 for n in said_by(srt, "Robin: ", "Alex: ", "Speaker 3: ", "Speaker 1", "Speaker 2")], [True] * 3 + [False] * 2, "the new subtitles")


@case("edits", "not-what-was-seen")
def not_seen(box: Box):
    "Nothing changes when the transcript is another one by now, is gone, or the name can't be used, and the app is told why. One that was only renamed is found."
    j = draft(box, turns=TALKS)
    files = {f: f.read_bytes() for f in j.parent.iterdir()}
    ask = lambda **more: edit(box, j, 1, ok=False, **{"name": "Alex", **more})
    seen = {"start": 20, "speaker": "Speaker 2", "text": TALKS[1]["text"]}
    same([ask(seen={**seen, **other})["why"] for other in ({"start": 21}, {"speaker": "Speaker 1"}, {"text": "Else."})], ["changed"] * 3, "another transcript")
    same([ask(turn=n)["why"] for n in (0, 9, -3, None)], ["changed"] * 4, "another turn")
    same(ask(id="another")["why"], "gone", "another lecture")
    refused = [ask(name=n) for n in ("Mark", "x" * 81)] + [ask(do="dance")]
    same([(r["why"], bool(r["say"])) for r in refused], [("refused", True)] * 3, "names that can't be")
    same({f: f.read_bytes() for f in j.parent.iterdir()}, files, "the files")
    d = load_json(j)
    new = j.with_name(f"{STEM} – Limits.json")
    for ext in (".json", ".md", ".srt"):
        j.with_suffix(ext).rename(new.with_name(new.stem + ext))
    said = box.pipeline("--edit", j, stdin=json.dumps({"do": "name", "id": d["id"], "turn": 1, "seen": seen, "name": "Alex"}))
    same((json.loads(said.stdout.splitlines()[-1])["path"], who(new)[1]), (str(new), "Alex (Speaker 2)"), "the renamed one")


@case("edits", "name-after-the-accurate-pass")
def after_the_pass(box: Box):
    "The accurate pass calls the lecturer Instructor and numbers the others again. The names stay on the right people, in every file and in the course folder, and the draft keeps them too."
    school = course(box)
    j = draft(box, turns=[turn(0, 3, "Mine is zero.", "Speaker 1"), turn(3, 40, "Zero is right because both sides agree there.", "Speaker 2"),
                          turn(40, 44, "And at one?", "Speaker 3"), turn(44, 60, "There it is two.", "Speaker 2")], duration=60, meeting="tutorial")
    edit(box, j, 1, name="Dr. Ode")
    edit(box, j, 2, name="Alex")
    night(box)
    same((load_json(j)["status"], who(j)), ("accurate", ["Student 1", "Dr. Ode (Instructor)", "Alex (Student 2)", "Dr. Ode (Instructor)"]), "who speaks")
    same(load_json(j)["speakers"], ["Dr. Ode", "Student 1", "Alex"], "the list of speakers")
    for folder in (j.parent, school):
        same(said_by(folder / f"{STEM}.md", "**Dr. Ode**", "**Alex**", "Instructor", "Student 2"), [3, 2, 0, 0], f"the page in {folder.name}")
        same([n > 0 for n in said_by(folder / f"{STEM}.srt", "Dr. Ode: ", "Alex: ", "Instructor", "Student 2")], [True, True, False, False], f"the subtitles in {folder.name}")
    same((load_json(school / j.name)["turns"], who(j.with_name(f"{STEM}.fast.json"))[2]), (load_json(j)["turns"], "Alex (Speaker 3)"), "the copy, and the draft")
    given = {s[2] for call in box.calls("venv-python") for s in (call["stdin"] or {}).get("segments", [])}
    same(sorted(given), ["Speaker 1", "Speaker 2", "Speaker 3"], "whose voices the accurate model was told of")


@case("edits", "name-during-the-accurate-pass")
def during_the_pass(box: Box):
    "A name given while the accurate pass is at work is saved at once, and is still there when the pass is through."
    j = draft(box, turns=TALKS, duration=58, cls=None)
    box.plan("venv-python", {"sleep": 6})
    run = box.start([RUN.python, PIPELINE, "--nightly"], env=NIGHT)
    box.until("the accurate model was started", lambda: box.calls("venv-python"))
    edit(box, j, 1, name="Alex")
    same((load_json(j)["status"], who(j)[1]), ("draft", "Alex (Speaker 2)"), "the draft, at once")
    run.wait(40)
    same((load_json(j)["status"], who(j)), ("accurate", ["Speaker 1", "Alex (Speaker 2)", "Speaker 1", "Speaker 3"]), "after the pass")
    same(said_by(j.with_suffix(".md"), "**Alex**", "Speaker 2"), [2, 0], "the page")


KILLED = '''
import transcribe_meetings as t
move = t.move
def once(source, target):   # the first file gets its place, and then the power is gone
    move(source, target)
    os._exit(9)
t.move = once
t.edit_cli(sys.argv[1:])
'''


@case("edits", "name-stopped-during-the-accurate-pass")
def stopped_during_the_pass(box: Box):
    "Lectern is stopped halfway through saving a name while the accurate pass is at work. The pass finishes that save first, so the name is kept and no later run puts the draft back."
    j = draft(box, turns=TALKS, duration=58, cls=None)
    asked = box.json("work/edit.json", {"do": "name", "id": load_json(j)["id"], "turn": 1, "name": "Alex",
                                        "seen": {"start": 20, "speaker": "Speaker 2", "text": TALKS[1]["text"]}})
    box.plan("venv-python", {"sleep": 6})
    run = box.start([RUN.python, PIPELINE, "--nightly"], env=NIGHT)
    box.until("the accurate model was started", lambda: box.calls("venv-python"))
    box.python(KILLED, j, asked, ok=False)
    same((load_json(j)["status"], who(j)[1]), ("draft", "Speaker 2"), "the save was stopped before the JSON")
    run.wait(40)
    for when in ("after the pass", "after the next run"):
        same((load_json(j)["status"], who(j)[1], said_by(j.with_suffix(".md"), "**Alex**")), ("accurate", "Alex (Speaker 2)", [2]), when)
        night(box)


REDO = '''
import transcribe_meetings as t
from pathlib import Path
find, asked = t.find_audio, json.loads(sys.argv[2])
def slow(*a, **k):   # while it looks for the recording, somebody gives a name
    global asked
    if asked:
        edit, asked = asked, None
        out(t.edit_lecture(Path(sys.argv[1]), edit))
    return find(*a, **k)
t.find_audio = slow
sys.argv = ["transcribe_meetings.py", "--redo-all"]
sys.exit(t.main())
'''


@case("edits", "name-during-a-redo")
def during_a_redo(box: Box):
    "A name given while --redo-all looks for the recording goes along to the draft."
    j = accurate(box, version=NEWEST - 1, was=TALKS, turns=TALKS, duration=58)
    tone(box.meetings / load_json(j)["audio"], 58)
    said = box.python(REDO, j, json.dumps({"do": "name", "id": load_json(j).get("id"), "turn": 1, "name": "Alex",
                                           "seen": {"start": 20, "speaker": "Speaker 2", "text": TALKS[1]["text"]}}), env=NIGHT)
    same((said["ok"], load_json(j)["status"], who(j)[1]), (True, "draft", "Alex (Speaker 2)"), "the draft")
    same(said_by(j.with_suffix(".md"), "**Alex**", "Speaker 2"), [1, 0], "its page")


CARRY = '''
import edits
def data(turns, every=None):
    make = lambda rows: [{"speaker": w, "start": a, "end": b, "text": x, **({"label": l} if l else {})} for w, a, b, x, l in rows]
    return {"turns": make(turns), **({"all_turns": make(every)} if every else {})}
got = {}
for name, old, new in json.loads(sys.argv[1]):
    old, new = data(*old), data(*new)
    edits.carry_edits(old, new)
    got[name] = [[[t["speaker"], t.get("label")] for t in new["turns"]], [[t["speaker"], t.get("label")] for t in new.get("all_turns", [])],
                 [[e["name"], e["spans"]] for e in new.get("unplaced_edits", [])]]
    again = data(*[[[t["speaker"], t["start"], t["end"], t["text"], t.get("label")] for t in old["turns"]]])
    if new.get("unplaced_edits"):   # and back to the first version, which is what a redo does
        edits.carry_edits(new, again)
        got[name].append([[t["speaker"], t.get("label")] for t in again["turns"]])
out(got)
'''


@case("edits", "never-on-the-wrong-person")
def right_person(box: Box):
    "Another numbering, one voice split in two, a question inside a longer turn: the name goes to who talked then. Where two people became one voice, nobody gets the name, and it is kept to ask about."
    A, B, C = "Speaker 1", "Speaker 2", "Speaker 3"
    old = [[A, 0, 60, "a", None], ["Alex", 60, 90, "b", B], [C, 90, 120, "c", None]]
    new = lambda *rows: [[[w, a, b, x, None] for w, a, b, x in rows]]
    cases = [
        ("numbered again", [old], new((C, 0, 61, "a"), (A, 61, 89, "b"), (B, 89, 120, "c"))),
        ("split", [old], new((A, 0, 60, "a"), (B, 60, 75, "b"), (C, 75, 90, "b"), ("Speaker 4", 90, 120, "c"))),
        ("merged", [old], new((A, 0, 60, "a"), (B, 60, 120, "b c"))),
        ("hardly heard before", [old], new((A, 0, 60, "a"), (B, 85, 90, "b"), (C, 90, 120, "c"), (B, 130, 190, "new"))),
        ("inside", [[[A, 0, 60, "a", None], ["Alex", 20, 23, "b?", B]]], new((B, 0, 60, "a"), (A, 20.2, 23, "b?"))),
        ("merged into a long paragraph", [[[A, 0, 60, "a", None], ["Alex", 60, 65, "b", B]]], new((C, 0, 10, "a"), (B, 10, 15, "a"), (C, 15, 30, "a"), (B, 30, 35, "a"),
            (C, 35, 50, "a"), (B, 50, 55, "a"), (C, 55, 60, "a"), (B, 60, 65, "b"))),
        ("questions all through", [[["Alex", 0, 60, "a", A], *([C, n, n + 4, "c?", None] for n in range(5, 55, 10))]],
         new((B, 0, 61, "a"), *((A, n, n + 4, "c?") for n in range(5, 55, 10)))),
        ("a short question with other edges", [[[A, 0, 30, "a", None], ["Alex", 30, 32, "b?", B], [A, 32, 60, "c", None]]], new((C, 0, 29.7, "a"), (A, 29.7, 32.3, "b?"), (C, 32.3, 60, "c"))),
        ("more of the lecturer than edges", [[[A, 0, 30, "a", None], ["Alex", 30, 31, "b?", B], [A, 31, 60, "c", None]]], new((C, 0, 29.2, "a"), (A, 29.2, 31.8, "b?"), (C, 31.8, 60, "c"))),
        ("undone before", [[[A, 0, 60, "a", None]]], [[["Alex", 0, 60, "a", A]]]),
        ("students counted again", [[["Alex", 10, 14, "why?", "Student 1"]], ], [[["Instructor", 0, 10, "a", None], ["Student 1", 10, 14, "why?", None]],
            [["Instructor", 0, 10, "a", None], ["Student 1", 4, 5, "yes.", None], ["Student 2", 10, 14, "why?", None]]]),
    ]
    got = box.python(CARRY, json.dumps(cases))
    same(got["numbered again"], [[[C, None], ["Alex", A], [B, None]], [], []], "numbered again")
    same(got["split"], [[[A, None], ["Alex", B], ["Alex", C], ["Speaker 4", None]], [], []], "split")
    lost = [["Alex", [[60, 90]]]]
    was = [[A, None], ["Alex", B], [C, None]]
    same(got["merged"], [[[A, None], [B, None]], [], lost, was], "merged, and back in the first version")
    same(got["hardly heard before"], [[[A, None], [B, None], [C, None], [B, None]], [], lost, was], "hardly heard before")
    same(got["inside"], [[[B, None], ["Alex", A]], [], []], "a question inside a turn")
    same(got["merged into a long paragraph"][:3], [[[w, None] for w in (C, B, C, B, C, B, C, B)], [], [["Alex", [[60, 65]]]]], "a voice that is mostly the lecturer")
    same(got["questions all through"], [[["Alex", B]] + [[A, None]] * 5, [], []], "a lecturer asked something all the time")
    same(got["a short question with other edges"], [[[C, None], ["Alex", A], [C, None]], [], []], "a short question that begins and ends a little elsewhere")
    same(got["more of the lecturer than edges"][:3], [[[C, None], [A, None], [C, None]], [], [["Alex", [[30, 31]]]]], "one with more of the lecturer in it than the question")
    same(got["undone before"], [[[A, None]], [], []], "a name that was taken back")
    same(got["students counted again"], [[["Instructor", None], ["Alex", "Student 1"]], [["Instructor", None], ["Student 1", None], ["Alex", "Student 2"]], []],
         "numbered one way on the page and another in all_turns")


@case("edits", "name-that-could-not-be-placed")
def not_placed(box: Box):
    "Two people became one voice in the accurate version: it keeps Lectern's label, the name waits in the JSON, and it goes when it is given again or put aside. The log names nobody."
    j = draft(box, turns=TALKS, duration=58, cls=None)
    edit(box, j, 1, name="Alex")
    edit(box, j, 3, name="Kim")
    box.plan("venv-python", {"turns": [{**{k: t[k] for k in ("start", "end", "text")}, "kept_draft": False, "speaker": "Speaker 1" if n % 2 == 0 else "Speaker 2"}
                                       for n, t in enumerate(TALKS)]})
    said = night(box).stdout
    same(who(j), ["Speaker 1", "Speaker 2", "Speaker 1", "Speaker 2"], "who speaks")
    same([(e["do"], e["name"], e["spans"]) for e in load_json(j)["unplaced_edits"]], [("name", "Alex", [[20, 32]]), ("name", "Kim", [[50, 58]])], "what waits")
    expect("could not be placed" in said and "Alex" not in said, said)
    edit(box, j, 1, name="Alex")
    same([e["name"] for e in load_json(j)["unplaced_edits"]], ["Kim"], "after it was given again")
    edit(box, j, 0, "forget", kind="name")
    same("unplaced_edits" in load_json(j), False, "after it was put aside")


@case("edits", "name-after-a-redo")
def after_a_redo(box: Box):
    "--redo-all makes a draft of a finished lecture again. The names it has now go along, not those the draft had, and the next pass keeps them. --questions leaves such a lecture alone."
    course(box)
    was = [{**t, "speaker": "Old name", "label": t["speaker"]} if t["speaker"] == "Speaker 2" else t for t in TALKS]
    names = {"Speaker 1": "Instructor", "Speaker 2": "Student 1", "Speaker 3": "Student 2"}
    j = accurate(box, version=NEWEST - 1, was=was, turns=[{**t, "speaker": names[t["speaker"]]} for t in TALKS], duration=58, meeting="lecture")
    tone(box.meetings / load_json(j)["audio"], 58)
    edit(box, j, 3, name="Kim")
    before = j.read_bytes()
    expect("has been edited" in box.pipeline("--questions").stdout and j.read_bytes() == before, "--questions changed it")
    box.pipeline("--redo-all")
    same((load_json(j)["status"], who(j)), ("draft", ["Speaker 1", "Speaker 2", "Speaker 1", "Kim (Speaker 3)"]), "the draft")
    same(said_by(j.with_suffix(".md"), "**Kim**", "**Speaker 3**", "Old name"), [1, 0, 0], "its page")
    same(box.files(j.parent), sorted(f"{STEM}{e}" for e in (".json", ".md", ".srt")), "the files")


@case("edits", "name-in-the-window")
def in_the_window(box: Box):
    "A click on a speaker's name gives it another one, on the page and in the files, and gives the label back. A name that can't be used is refused with the reason, and a student who got a name is still shown as one."
    j = draft(box, turns=[TALKS[0], {**TALKS[1], "speaker": "Student 1", "text": "Why is that zero?"}, TALKS[2]], duration=50)
    dumps = drive(box, "page Lectures", "open-lecture 0", "name-speaker 1 = Alex", "dump named", "refused-speaker 1 = Mark", "name-speaker 1 = (nothing)", "dump emptied",
                  "refused-speaker 1 = (nothing)", "name-speaker 1 = Alex", "name-speaker 0 = Dr. Ode", "dump both", "name-speaker 1 = (own)", "dump back")
    names = lambda dump: [line for line in reader(dump) if not line[:1].isdigit()]
    same(names(dumps["named"]), ["Speaker 1", "Alex", "Speaker 1"], "the page after the first name")
    same(names(dumps["emptied"]), ["Speaker 1", "Student 1", "Speaker 1"], "the page after the name was emptied")
    same(names(dumps["both"]), ["Dr. Ode", "Alex", "Dr. Ode"], "the page after the second")
    same(names(dumps["back"]), ["Dr. Ode", "Student 1", "Dr. Ode"], "the page after the label came back")
    same(who(j), ["Dr. Ode (Speaker 1)", "Student 1", "Dr. Ode (Speaker 1)"], "the JSON")
    same(said_by(j.with_suffix(".md"), "**Dr. Ode**", "**Student 1**", "Alex", "Speaker 1"), [2, 1, 0, 0], "the Markdown")


@case("edits", "waiting-name-in-the-window")
def waiting_in_the_window(box: Box):
    "A name the accurate version could not be given stands above the transcript until it is dismissed, also after another speaker was named."
    j = draft(box, turns=TALKS, unplaced_edits=[{"do": "name", "name": n, "spans": [[0, 9]]} for n in ("Alex", "Kim")], duration=58)
    dumps = drive(box, "page Lectures", "open-lecture 0", "dump two", "name-speaker 1 = Alex", "dump one", "forget-names", "dump none")
    first = lambda name: reader(dumps[name])[0]
    expect("who “Alex” and “Kim” are" in first("two"), first("two"))
    expect("who “Kim” is" in first("one") and "Alex" not in first("one"), first("one"))
    same((first("none"), "unplaced_edits" in load_json(j)), ("Speaker 1", False), "after Dismiss")


def named(box: Box, *how):
    "Whatever happens while a new name is saved, the lecture is in the list with its text, and the same edit made again finishes it."
    course(box)
    j = draft(box, turns=TALKS)
    box.pipeline("--publish-all")
    asked = box.json("work/edit.json", {"do": "name", "id": load_json(j)["id"], "turn": 1, "name": "Alex",
                                        "seen": {"start": 20, "speaker": "Speaker 2", "text": TALKS[1]["text"]}})
    sweep(box, *how, "--edit", j, asked)


for how in ("killed", "failed", "full", "refused"):
    for part in (1, 2):
        case("edits", f"name-{how}-{part}", args=(how, (part, 2)), timeout=150)(named)

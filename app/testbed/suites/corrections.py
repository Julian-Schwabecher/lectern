"""A corrected paragraph: it is in every file, a click on a word still finds it, later versions keep it, and the word list is offered terms only."""
from __future__ import annotations

import json

from bed import PIPELINE, RUN, Box, case, expect, load_json, same, tone
from suites.edits import edit
from suites.nightly import NEWEST, NIGHT, STEM, accurate, course, draft, night, turn
from suites.saving import sweep
from suites.windows import drive, reader

HEARD = "Today we look at the fury a series of a function and it is even."
RIGHT = HEARD.replace("fury a", "Fourier")
TALK = [turn(0, 14, HEARD), turn(14, 20, "Is that always so?", "Speaker 2"), turn(20, 34, "Only when the function is even on both sides.")]


def correct(box: Box, j, n: int, text: str, **more) -> dict:
    return edit(box, j, n, "text", text=text, **more)


def texts(j, key: str = "turns") -> list[str]:
    return [t["text"] for t in load_json(j)[key]]


def said(path) -> str:
    """The words of the subtitles, one after the other, without who says them."""
    return " ".join(line.split(": ", 1)[-1] for line in path.read_text().splitlines() if line and "-->" not in line and not line.isdigit())


def fit(j) -> list[str]:
    """What is wrong with the word times: one for each word, in order, inside the turn."""
    bad = []
    for t in load_json(j)["turns"]:
        words, spoken = t["words"], [w for w in t["text"].split() if w != "[unclear]"]
        if [w["text"] for w in words] != spoken:
            bad.append(f"{[w['text'] for w in words]} for {spoken}")
        if any(a["start"] > b["start"] for a, b in zip(words, words[1:])) or words[0]["start"] < t["start"] or words[-1]["end"] > t["end"] + 0.01:
            bad.append(f"times {[w['start'] for w in words]} in {t['start']}–{t['end']}")
    return bad


@case("corrections", "text-in-every-file")
def in_every_file(box: Box):
    "A corrected paragraph is in the .md, .srt and .json and in the course folder's copies, with a time for each word. The other paragraphs stay, and Lectern's own text again leaves every file as it was."
    school = course(box)
    j = draft(box, turns=TALK, duration=34, slides=[{"turn": 2, "marker": "▸ Slides: a.pdf p. 1"}])
    edit(box, j, 1, name="Speaker 2")   # so that the subtitles are as Lectern writes them
    correct(box, j, 0, "Something else.")
    correct(box, j, 0, HEARD)
    files = [folder / f"{STEM}{ext}" for folder in (j.parent, school) for ext in (".md", ".srt", ".json")]
    before = {f: f.read_bytes() for f in files}
    correct(box, j, 0, RIGHT)
    same((texts(j), fit(j)), ([RIGHT, *(t["text"] for t in TALK[1:])], []), "the turns")
    old, new = ({w["text"]: w["start"] for w in t["words"]} for t in (TALK[0], load_json(j)["turns"][0]))
    same({w: new[w] for w in new if w != "Fourier"}, {w: old[w] for w in new if w != "Fourier"}, "the times of the words nobody touched")
    same(new["Fourier"], old["fury"], "the time of the corrected one")
    same(load_json(j)["slides"], [{"turn": 2, "marker": "▸ Slides: a.pdf p. 1"}], "the slides")
    for folder in (j.parent, school):
        same((folder / f"{STEM}.md").read_text(), before[folder / f"{STEM}.md"].decode().replace(HEARD, RIGHT), f"the page in {folder.name}")
        same(said(folder / f"{STEM}.srt").count("fury"), 0, f"the old word in the subtitles in {folder.name}")
        expect("Fourier series" in said(folder / f"{STEM}.srt").replace("\n", " "), said(folder / f"{STEM}.srt"))
        same(texts(folder / f"{STEM}.json")[0], RIGHT, f"the JSON in {folder.name}")
    correct(box, j, 0, HEARD)
    same({str(f): f.read_bytes() == b for f, b in before.items()}, {str(f): True for f in files}, "the files after it was undone")


@case("corrections", "maths-unclear-and-parts")
def maths_and_marks(box: Box):
    "Spoken maths is read again after a correction, [unclear] goes when it is deleted from the text, a question that is part of a longer turn is corrected in both, and an empty paragraph is refused."
    whole = turn(20, 40, "I was away. What is a fury a series? Thanks a lot.", "Speaker 2")
    part = {**turn(26, 36, "What is a fury a series?", "Speaker 2"), "words": whole["words"][3:9]}
    part["start"], part["end"] = part["words"][0]["start"], part["words"][-1]["end"]
    first = turn(0, 10, "So we take ex squared here.")
    j = draft(box, turns=[first, {**turn(10, 20, "[unclear] and then it is ate.", kept_draft=True), "words": turn(10, 20, "and then it is ate.")["words"]}, part],
              all_turns=[first, turn(10, 20, "and then it is ate."), whole], duration=40)
    correct(box, j, 0, "So we take x squared here.")
    same(load_json(j)["turns"][0].get("math"), "So we take $x^2$ here.", "the maths")
    correct(box, j, 1, "[unclear] and then it is eight.")
    same(load_json(j)["turns"][1].get("kept_draft"), True, "the mark, while it is in the text")
    correct(box, j, 1, "and then it is eight.")
    same((load_json(j)["turns"][1].get("kept_draft"), texts(j)[1]), (None, "and then it is eight."), "the mark, deleted")
    correct(box, j, 2, "What is a Fourier series?")
    same((texts(j)[2], texts(j, "all_turns")[2], fit(j)), ("What is a Fourier series?", "I was away. What is a Fourier series? Thanks a lot.", []), "the question")
    files = j.read_bytes()
    same(correct(box, j, 0, "  ", ok=False)["why"], "refused", "an empty paragraph")
    same(j.read_bytes(), files, "the file after that")


def heard_again(*rows, kept=False) -> dict:
    return {"turns": [{"start": a, "end": b, "text": text, "kept_draft": kept, "speaker": who} for a, b, text, who in rows]}


@case("corrections", "text-after-the-accurate-pass")
def after_the_pass(box: Box):
    "The accurate pass mishears the word again, cuts the paragraphs elsewhere and hears the rest better. The correction stands, the better words stay, and it is all in every file and in the course folder."
    school = course(box)
    j = draft(box, turns=TALK, duration=34)
    correct(box, j, 0, RIGHT)
    box.plan("venv-python", heard_again((0, 14, "Today, we look at the furry A series of a function, and it is odd.", "Speaker 1"),
                                        (14, 20, "Is that always so?", "Speaker 2"), (20, 34, "Only when the function is even on both sides.", "Speaker 1")))
    night(box)
    want = "Today, we look at the Fourier series of a function, and it is odd."
    d = load_json(j)
    same((d["status"], d["turns"][0]["text"], d["turns"][0]["was"]["text"], fit(j)),
         ("accurate", want, "Today, we look at the furry A series of a function, and it is odd.", []), "the accurate version")
    for folder in (j.parent, school):
        expect(want in (folder / f"{STEM}.md").read_text(), f"the page in {folder}")
        expect("Fourier" in said(folder / f"{STEM}.srt") and "furry" not in said(folder / f"{STEM}.srt"), said(folder / f"{STEM}.srt"))
    same(texts(j.with_name(f"{STEM}.fast.json"))[0], RIGHT, "the kept draft")
    correct(box, j, 0, d["turns"][0]["was"]["text"])
    same("was" in load_json(j)["turns"][0], False, "put back to what the accurate pass heard")


@case("corrections", "text-in-parts-of-a-turn")
def in_parts(box: Box):
    "Two questions shown from one long turn: a correction gets to the one it is in and to the whole turn, and not to the other. Paragraphs nowhere near it are not searched for, so many corrections don't take long."
    got = box.python("""
import copy, corrections
turn = lambda text, start: corrections._turn(text, start)
long = "I was away. What is a fury a series? Thanks. And is the fury a transform the same?"
far = [turn(f"Paragraph {n} is about something else entirely.", 100.0 + 10 * n) for n in range(40)]
new = {"all_turns": [turn(long, 0.0), *far], "turns": [turn("What is a fury a series?", 1.5), turn("And is the fury a transform the same?", 5.0), *copy.deepcopy(far)]}
old = copy.deepcopy(new)
corrections.correct_text(old, {"turn": 0, "text": "What is a Fourier series?"})
looked, whole_of = [], corrections.whole_of
corrections.whole_of = lambda part, whole: looked.append(part["text"]) or whole_of(part, whole)
untouched = copy.deepcopy(new["turns"][1:])
left = corrections.carry_text(old, new)
out([left, [t["text"] for t in new["turns"][:2]], new["all_turns"][0]["text"], new["turns"][1:] == untouched, new["all_turns"][1:] == far, sorted(looked)])
""")
    same(got, [0, ["What is a Fourier series?", "And is the fury a transform the same?"],
               "I was away. What is a Fourier series? Thanks. And is the fury a transform the same?", True, True,
               ["And is the fury a transform the same?", "What is a fury a series?"]], "the two questions, the whole turn, the rest, and what was looked for")


@case("corrections", "text-that-has-no-place")
def without_a_place(box: Box):
    "Where the accurate version says something else altogether, the correction is not guessed in: it waits in the JSON, the log says so without its words, and the next version it fits takes it."
    j = draft(box, turns=TALK, duration=34, cls=None)
    correct(box, j, 0, RIGHT)
    box.plan("venv-python", heard_again((0, 14, "Bonjour tout le monde, on va commencer avec quelque chose de tout autre maintenant.", "Speaker 1"),
                                        (20, 34, "Only when the function is even on both sides.", "Speaker 1")))
    log = night(box).stdout
    waits = load_json(j)["unplaced_edits"]
    same([(e["do"], e["seen"]["text"], e["text"]) for e in waits], [("text", HEARD, RIGHT)], "what waits")
    expect("could not be placed" in log and "Fourier" not in log, log)
    dump = drive(box, "page Lectures", "open-lecture 0", "dump")["dump"]
    expect(any("Fourier" in line and "accurate version" in line for line in reader(dump)), f"the page does not tell: {reader(dump)}")


@case("corrections", "text-during-the-accurate-pass")
def during_the_pass(box: Box):
    "Typed while the accurate pass works: saved in time it is carried over, and saved after it has finished it still finds its paragraph."
    j = draft(box, turns=TALK, duration=34, cls=None)
    seen = {"start": 0, "end": 14, "speaker": "Speaker 1", "text": HEARD}
    last = {"start": 20, "end": 34, "speaker": "Speaker 1", "text": TALK[2]["text"]}
    box.plan("venv-python", {**heard_again((0, 14, "Today, we look at the furry A series of a function, and it is odd.", "Speaker 1"),
                                           (14, 20, "Is that always so?", "Speaker 2"),
                                           (20, 34, "Only when the function's even, on both sides.", "Speaker 1")), "sleep": 6})
    run = box.start([RUN.python, PIPELINE, "--nightly"], env=NIGHT)
    box.until("the accurate model was started", lambda: box.calls("venv-python"))
    correct(box, j, 0, RIGHT, seen=seen)
    same((load_json(j)["status"], texts(j)[0]), ("draft", RIGHT), "the draft, at once")
    run.wait(60)
    same((load_json(j)["status"], texts(j)[0]), ("accurate", "Today, we look at the Fourier series of a function, and it is odd."), "after the pass")
    correct(box, j, 2, last["text"].replace("sides", "slides"), seen=last)
    same((texts(j)[2], fit(j)), ("Only when the function's even, on both slides.", []), "typed on the draft, saved on the accurate version")


@case("corrections", "text-after-a-redo")
def after_a_redo(box: Box):
    "--redo-all goes back to the draft. A correction of the accurate version goes along, and the next pass keeps it."
    j = accurate(box, version=NEWEST - 1, was=TALK, turns=[{**TALK[0], "text": HEARD, "speaker": "Speaker 1"}, *TALK[1:]], duration=34)
    tone(box.meetings / load_json(j)["audio"], 34)
    correct(box, j, 0, RIGHT)
    box.pipeline("--redo-all")
    same((load_json(j)["status"], texts(j)[0]), ("draft", RIGHT), "the draft")
    night(box)
    same((load_json(j)["status"], texts(j)[0]), ("accurate", RIGHT), "the next accurate version")


OFFERS = [   # heard, corrected, and what is offered: the line with the mishearing, the word alone, a word of the note
    ("the fury a series", "the Fourier series", "Fourier: fury a", "Fourier", "Every “fury a”"),
    ("the fury series", "the Fourier series", None, "Fourier", "ordinary word"),
    ("the for year series", "the Fourier series", "Fourier: for year", "Fourier", "Careful"),
    ("your offski's rule", "Jourawski's rule", "Jourawski: your offski", "Jourawski", "Every “your offski”"),
    ("take some epsolom here", "take some epsilon here", "epsilon: epsolom", "epsilon", "Every “epsolom”"),
    ("a Toolmin argument", "a Toulmin argument", "Toulmin: tool man, Toolmin", None, "Every “Toolmin”"),
    *((f"it is {heard} here", f"it is {term} here", None, term, "ordinary word") for heard, term in (
        ("feet", "Feit"), ("French", "Fréchet"), ("women", "Wyman"), ("English", "Englert"), ("wasn't", "Wasserstein"))),
    ("the squeeze thm", "the Squeeze theorem", None, None, ""),            # in the list already
    ("it is their turn", "it is there turn", None, None, ""),              # both are ordinary
    ("ten kilonewton down", "ten kilonewtons down", None, None, ""),       # the same word
    ("the fourier series", "the Fourier series", None, None, ""),          # only a capital
    ("the big matrix here", "the Jacobian matrix here", None, None, ""),   # another word, not a mishearing
    ("so we do this now and then that", "first take Jourawski and apply his rule to beams", None, None, ""),
    ("um the uh series is", "the series is", None, None, ""),
    ("ask Toulmin about it", "ask Toulmyn about it", None, "Toulmyn", "is a term in the word list"),
]


@case("corrections", "what-the-word-list-is-offered")
def offers(box: Box):
    "A misheard term is offered with exactly the line that would be written. A rewritten sentence, a small fix and a known word are not, and an ordinary word is never offered as a mishearing."
    box.write("meetings/Vocab/Rhetoric.txt", "@match: ESC101\nsqueeze theorem: squeeze thm\nToulmin: tool man\n")
    box.write("meetings/Vocab/Statics.txt", "@match: CIV102\nJourawski\n")
    rows = box.json("rows.json", [[old, new, "Rhetoric"] for old, new, *_ in OFFERS])
    box.app("--selftest-word-offer", rows, box.out / "offers.json")
    got = load_json(box.out / "offers.json")
    for (old, new, both, term, note), found in zip(OFFERS, got):
        offer = found[0] if found else {}
        same((len(found), offer.get("both"), offer.get("term")), (int(bool(both or term)), both, term), f"{old} → {new}")
        expect(note in offer.get("note", ""), f"{old} → {new}: {offer.get('note')}")
    same(got[5][0]["replaces"], "Toulmin: tool man", "the line that is changed")
    expect("Another class" in got[3][0]["note"], got[3][0]["note"])


@case("corrections", "what-the-word-list-gets")
def list_written(box: Box):
    "A click writes that one line and leaves the rest of the list as it is, taking it back leaves the file as it was, and the next lecture is corrected by it."
    text = "# mine\r\n@match: ESC101\r\n# from: syllabus\r\nToulmin: tool man\r\n civility"
    file = box.vocab / "Rhetoric.txt"
    file.parent.mkdir(parents=True, exist_ok=True)

    def press(old, new, *how) -> str:
        file.write_bytes(text.encode())
        box.app("--selftest-word-offer", box.json("rows.json", [[old, new, "Rhetoric", *how]]), box.out / "offers.json")
        return file.read_bytes().decode()

    same(press("a fury a series", "a Fourier series", "both"), text + "\r\n# from: hand-edited word list\r\nFourier: fury a\r\n", "a new term")
    same(press("a fury a series", "a Fourier series", "term"), text + "\r\n# from: hand-edited word list\r\nFourier\r\n", "the word alone")
    same(press("a Toolmin argument", "a Toulmin argument", "both"), text.replace("tool man", "tool man, Toolmin"), "a line that was there")
    same(press("a fury a series", "a Fourier series", "both", "undo"), text, "taken back")
    same(press("a fury a series", "a Fourier series"), text, "without a click")
    press("a fury a series", "a Fourier series", "both")
    said_now = box.python("import transcribe_meetings as t\nv = t.build_vocab('Rhetoric', Path(sys.argv[1]))\nout(t.apply_aliases('The fury A series.', v))", box.out / "v.txt")
    same(said_now, "The Fourier series.", "a later lecture")


def lecture(box: Box) -> object:
    """TALK as a finished lecture with sound, whose class has a word list."""
    box.write("meetings/Vocab/Calculus.txt", "@match: MATH101\nderivative\n")
    tone(box.meetings / f"Processed/Calculus/{STEM}.m4a", 34, volume=0)
    return accurate(box, turns=TALK, duration=34)


@case("corrections", "setting-arrives-in-a-search")
def setting_in_a_search(box: Box):
    "A lecture found by a word that is then corrected stays open when a setting arrives from the account."
    lecture(box)
    accurate(box, "Physics", "2026-09-07 09.00 Physics", turns=[turn(0, 5, "The fury of the storm.")])
    dumps = drive(box, "open-window", "page Lectures", "search fury", "open-lecture 0", "dump found", "correct fury", "retype fury a = Fourier", "click Save",
                  "until 20 Corrected in the transcript", "dump corrected", 'synced colour:Calculus = "Teal"', "dot Calculus = Teal", "dump after")
    expect(f"00:00 {HEARD}" in reader(dumps["found"]), f"the lecture that was found: {reader(dumps['found'])}")
    for name in ("corrected", "after"):
        expect(f"00:00 {RIGHT}" in reader(dumps[name]), f"{name}: {reader(dumps[name])}")


@case("corrections", "in-the-window", timeout=180)
def in_the_window(box: Box):
    "The pencil opens a paragraph, Save writes it and says so, a word plays from its own time, the word list gets its line after a click, and Undo puts the text back."
    j = lecture(box)
    dumps = drive(box, "resize 1100x760", "page Lectures", "open-lecture 0", "correct fury", "sees Return saves", "disabled Save", "picture editor",
                  "retype fury a = Fourier", "enabled Save", "audit editor", "click Save", "until 20 Corrected in the transcript", "dump saved", "picture offer", "audit offer",
                  "sees Fourier: fury a", "seek-word", "click Pause", "click Add", "sees In the Calculus word list now", "shell cp '" + str(box.vocab / "Calculus.txt") + "' '" + str(box.out / "list.txt") + "'",
                  "click Take back", "sees Taken out", "click Undo", "until 20 Put back", "dump undone",
                  "correct fury", "retype fury a = Fourier", "click Save", "until 20 Corrected in", "correct Fourier = Put Back What Lectern Heard", "until 20 Corrected in", "dump back")
    expect(f"00:00 {RIGHT}" in reader(dumps["saved"]), f"the page after Save: {reader(dumps['saved'])}")
    same((box.out / "list.txt").read_text(), "@match: MATH101\nderivative\nFourier: fury a\n", "the word list")
    same((box.vocab / "Calculus.txt").read_text(), "@match: MATH101\nderivative\n", "the word list, taken back")
    for name in ("undone", "back"):
        expect(f"00:00 {HEARD}" in reader(dumps[name]), f"{name}: {reader(dumps[name])}")
    same((texts(j)[0], "was" in load_json(j)["turns"][0]), (HEARD, False), "the JSON at the end")


@case("corrections", "typed-and-left", timeout=180)
def typed_and_left(box: Box):
    "What was typed and not saved is there again after another lecture was open, and a transcript that is written again meanwhile does not take it away. Cancel leaves the files alone."
    lecture(box)
    accurate(box, stem="2026-11-05 14.10 Calculus", turns=[turn(0, 4, "Another day.")])
    j = box.transcripts / f"Calculus/{STEM}.json"
    before = j.read_bytes()
    dumps = drive(box, "resize 1100x760", "page Lectures", "open-lecture 1", "correct fury", "retype fury a = Fourier", "open-lecture 0", "refute Return saves",
                  "open-lecture 1", "sees Return saves", "enabled Save", f"shell touch '{j}'", "refresh", "sees Return saves", "enabled Save", "click Cancel", "refute Return saves",
                  "open-lecture 0", "open-lecture 1", "refute Return saves", "dump")
    expect(f"00:00 {HEARD}" in reader(dumps["dump"]), str(reader(dumps["dump"])))
    same(j.read_bytes(), before, "the file")


@case("corrections", "typed-in-two-paragraphs", timeout=180)
def typed_in_two(box: Box):
    "What is typed in one paragraph and not saved stays when another one is opened, saved, cancelled, put back from the menu or undone."
    j = lecture(box)
    typed = "retype always so = ever so"
    back = ("sees Return saves", "enabled Save", "retype ever so = ever so")   # the second paragraph is open again, with what was typed
    drive(box, "resize 1100x760", "page Lectures", "open-lecture 0", "correct always so", typed,
          "correct fury", "retype fury a = Fourier", "click Save", "until 20 Corrected in", *back,
          "click Undo", "until 20 Put back", *back,
          "correct fury", "click Cancel", *back,
          "correct fury", "retype fury a = Fourier", "click Save", "until 20 Corrected in", *back,
          "correct Fourier = Put Back What Lectern Heard", "until 20 Corrected in", *back,
          "correct Only when", "correct always so", *back, "click Save", "until 20 Corrected in", "refute Return saves")
    same(texts(j), [HEARD, "Is that ever so?", TALK[2]["text"]], "the JSON at the end")


@case("corrections", "typed-and-renamed", timeout=180)
def typed_and_renamed(box: Box):
    "What was typed in one paragraph is still there after the lecture got its topic, and with it another name, while another one was being corrected."
    j = lecture(box)
    now = j.with_name(f"{STEM} – Series.json")
    box.write("meetings/renames.json", json.dumps({f"Calculus/{STEM}": f"Calculus/{STEM} – Series"}))
    drive(box, "resize 1100x760", "page Lectures", "open-lecture 0", "correct always so", "retype always so = ever so", "correct fury",
          f"shell for e in md srt json; do mv '{j.with_suffix('')}'.$e '{now.with_suffix('')}'.$e; done", "refresh",
          "sees Return saves", "click Cancel", "sees Return saves", "retype ever so = ever so", "click Save", "until 20 Corrected in")
    same(texts(now), [HEARD, "Is that ever so?", TALK[2]["text"]], "the JSON under its new name")


def stopped(box: Box, *how):
    "Whatever happens while a correction is saved, the lecture is in the list with its text, and the same correction made again finishes it."
    course(box)
    j = draft(box, turns=TALK, duration=34)
    box.pipeline("--publish-all")
    asked = box.json("work/edit.json", {"do": "text", "id": load_json(j)["id"], "turn": 0, "text": RIGHT,
                                        "seen": {"start": 0, "speaker": "Speaker 1", "text": HEARD}})
    sweep(box, *how, "--edit", j, asked)


for how in ("killed", "failed", "full", "refused"):
    for part in (1, 2):
        case("corrections", f"text-{how}-{part}", args=(how, (part, 2)), timeout=150)(stopped)

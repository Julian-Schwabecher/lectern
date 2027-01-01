"""Hand Over Lectures: a class's transcripts in one file for a study tool. What is in it, what is said to be missing, and that
the transcripts stay as they are."""
import hashlib
import json
import re
import unicodedata
from pathlib import Path
from typing import Union

from bed import Box, case, expect, same
from suites.windows import drive, page, preset

NOTE = "These tools run in the cloud"


def lecture(box: Box, name: str, *said: str, final: bool = True, md: Union[bool, str] = True, **more) -> Path:
    """A saved lecture, as the pipeline leaves it: Transcripts/<name>.json and .md."""
    turns = [{"speaker": "Instructor" if i % 2 == 0 else "Student 1", "start": 65.0 * i, "end": 65.0 * i + 60, "text": t} for i, t in enumerate(said)]
    path = box.json(f"meetings/Transcripts/{name}.json", {"engine": "qwen3-asr" if final else "parakeet", "duration": 65 * len(said), "turns": turns, **more})
    if md:
        body = "\n\n".join(f"**{t['speaker']}** [{int(t['start']) // 60:02d}:{int(t['start']) % 60:02d}]: {t['text']}" for t in turns)
        path.with_suffix(".md").write_text(md if isinstance(md, str) else f"# {path.stem}\n\n- Recorded file: `secret-name.m4a`\n- Speakers (1):\n"
                                           f"  - **Instructor** (00:10 talking) — first said: “hello”\n\n---\n\n{body}\n", encoding="utf-8")
    return path


def noted(box: Box) -> None:
    """The note about the cloud was read before."""
    preset(box, "handOverNoted", "-bool", "YES")


def saves(box: Box) -> tuple[Path, dict]:
    """Where the save panel would put it, and what tells the app so."""
    folder = box.root / "saved"
    folder.mkdir()
    return folder, {"LECTERN_TEST_SAVE_TO": str(folder / "Calculus.txt")}


def prints(box: Box) -> dict[str, str]:
    return {str(p.relative_to(box.meetings)): hashlib.sha256(p.read_bytes()).hexdigest() + str(p.stat().st_mtime_ns)
            for p in sorted(box.meetings.rglob("*")) if p.is_file()}


def between(text: str, start: str, end: str) -> list[str]:
    return text.split(start, 1)[1].split(end, 1)[0].strip().splitlines()


def listed(text: str) -> list[str]:
    return between(text, "In this file:\n", "\n\n")


def missing(text: str) -> list[str]:
    return between(text, "what was said there:\n", "\n\n") if "Not in this file" in text else []


def term(box: Box) -> None:
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101\n")
    box.write("meetings/Vocab/Physics.txt", "@match: PHYS110\n")
    lecture(box, "Calculus/2026-09-15 09.10 Calculus – Chain rule", "The chain rule is next.", "Why is that?", final=False)
    lecture(box, "Calculus/2026-09-08 09.10 Calculus – Limits", "A limit is a promise.", "Is it kept?")
    lecture(box, "Calculus/2026-10-06 09.10 Calculus – Integrals", "An integral adds up.")
    lecture(box, "Physics/2026-09-09 09.10 Physics – Units", "A metre is a metre.")


@case("handover", "whole-class")
def whole_class(box: Box):
    "One file has every lecture of the class and of no other, oldest first, with class, date, title and times, and nothing is changed."
    term(box)
    noted(box)
    folder, env = saves(box)
    before = prints(box)
    dump = drive(box, "page Lectures", "hand-over Calculus", "until 5 Drag it into", "rows 3", "dump", "click Save…", "sees Saved:", env=env)["dump"]
    same([Path(p).name for p in map(str, folder.iterdir())], ["Calculus.txt"], "what was saved")
    text = (folder / "Calculus.txt").read_text(encoding="utf-8")
    same(listed(text), ["1. 2026-09-08 09:10, Limits", "2. 2026-09-15 09:10, Chain rule, draft", "3. 2026-10-06 09:10, Integrals"], "the list at the top")
    same(missing(text), [], "what is missing")
    rule = "=" * 60
    same(text[text.index(rule):], "\n".join([
        rule, "LECTURE 1 OF 3", "Class: Calculus", "Date: Tuesday 2026-09-08 09:10", "Title: Limits", rule, "",
        "**Instructor** [00:00]: A limit is a promise.", "", "**Student 1** [01:05]: Is it kept?", "",
        rule, "LECTURE 2 OF 3", "Class: Calculus", "Date: Tuesday 2026-09-15 09:10", "Title: Chain rule",
        "Transcript: a draft, with more mistakes than a final one", rule, "",
        "**Instructor** [00:00]: The chain rule is next.", "", "**Student 1** [01:05]: Why is that?", "",
        rule, "LECTURE 3 OF 3", "Class: Calculus", "Date: Tuesday 2026-10-06 09:10", "Title: Integrals", rule, "",
        "**Instructor** [00:00]: An integral adds up.", ""]), "the lectures")
    expect("secret-name" not in text and "metre" not in text, "the file has more than the class's lectures")
    expect("1 picked lecture is a draft" in "\n".join(page(dump)), f"the window does not mention the draft: {page(dump)}")
    expect("Calculus lectures 2026-09-08 to 2026-10-06.txt" in page(dump), f"the name of the file: {page(dump)}")
    same(prints(box), before, "the recordings folder")


@case("handover", "dates-and-picks")
def dates_and_picks(box: Box):
    "Two weeks or a few lectures are what the file holds, what was in sight and not picked is named, and new choices need no new window."
    term(box)
    noted(box)
    folder, env = saves(box)
    drag = [box.root / f"drag{i}" for i in range(4)]
    for d in drag:
        d.mkdir()
    drive(box, "page Lectures", "hand-over Calculus", "until 5 Drag it into",
          "type To = 2026-09-20", "rows 2", "sees 2 of 2 picked", f"drag-out {drag[0]}",
          "switch Limits = off", "sees 1 of 2 picked", f"drag-out {drag[1]}",
          "switch Chain rule = off", "sees Nothing to hand over", "disabled Save…", "disabled Share…",
          "click Select all", "sees 2 of 2 picked", "choose Make = One file per lecture", "sees 2 text files", f"drag-out {drag[2]}",
          "choose Class = Physics", "rows 1", "choose Make = One file for all lectures", "until 5 Drag it into", f"drag-out {drag[3]}", env=env)
    got = [sorted(p.name for p in d.iterdir()) for d in drag]
    same(got, [["Calculus lectures 2026-09-08 to 2026-09-15.txt"], ["Calculus lectures 2026-09-15.txt"],
               ["2026-09-08 09.10 Calculus – Limits.txt", "2026-09-15 09.10 Calculus – Chain rule.txt"], ["Physics lectures 2026-09-09.txt"]], "the files")
    one = (drag[1] / got[1][0]).read_text()
    same([listed(one), missing(one)], [["1. 2026-09-15 09:10, Chain rule, draft"], ["- 2026-09-08 09:10, Limits: not picked"]], "after one was taken out")
    expect("promise" not in one, "a lecture that was not picked is in the file")
    each = [(drag[2] / n).read_text() for n in got[2]]
    expect("Title: Limits" in each[0] and "promise" in each[0] and "chain" not in each[0].lower(), "the first of two files")


@case("handover", "from-a-lecture")
def from_a_lecture(box: Box):
    "From a lecture's own menu only that one is ticked. The toolbar takes the class that is open."
    term(box)
    noted(box)
    got = drive(box, "page Lectures", "hand-over 1", "until 5 Drag it into", "rows 3", "switched Chain rule = on", "switched Limits = off", "sees 1 of 3 picked", "close",
                "class Physics", "hand-over toolbar", "until 5 Drag it into", "rows 1", "sees 1 of 1 picked", "dump")["dump"]
    same(got["windows"][0]["title"], "Hand Over Lectures", "the window in front")


@case("handover", "missing")
def missing_transcripts(box: Box):
    "A recording without a transcript is listed with the reason, in the window and in the file. The words of a lost .md come from the JSON."
    term(box)
    noted(box)
    folder, env = saves(box)
    lecture(box, "Calculus/2026-09-16 09.10 Calculus – Silent", md="# Silent\n\n- Length: 0\n\n---\n\n")
    box.write("meetings/Transcripts/Calculus/2026-09-17 09.10 Calculus – Broken.json", "{")
    lecture(box, "Calculus/2026-09-18 09.10 Calculus – No md", "Only the JSON says this.", "And this?", md=False,
            marks=[{"t": 30, "label": "this matters"}], chapters=[{"turn": 1, "start": 65, "heading": "Questions"}], slides=[{"turn": 1, "marker": "▸ Slides: Sums, p. 2"}],
            all_turns=[{"speaker": "Student 9", "start": 0, "end": 1, "text": "a side remark"}])
    lecture(box, "Calculus/2026-09-08 09.12 Calculus – Limits again", "The same promise.", alternate_of="2026-09-08 09.10 Calculus – Limits")
    for name in ("Inbox/2026-10-07 09.10 Calculus", "Inbox/2026-10-08 09.10 Physics", "Inbox/Voice 12", "Failed/2026-10-09 09.10 rec"):
        box.write(f"meetings/{name}.m4a", "sound")
    box.json("meetings/Failed/2026-10-09 09.10 rec.slot.json", {"class": "Calculus"})
    before = prints(box)
    dump = drive(box, "page Lectures", "hand-over Calculus", "until 5 Drag it into", "dump", "click Save…", "sees Saved:", env=env)["dump"]
    text = (folder / "Calculus.txt").read_text()
    same(listed(text), ["1. 2026-09-08 09:10, Limits", "2. 2026-09-15 09:10, Chain rule, draft", "3. 2026-09-18 09:10, No md", "4. 2026-10-06 09:10, Integrals"], "in the file")
    no = "no transcript. "
    same(missing(text), ["- 2026-09-08 09:12, Limits again: not picked", f"- 2026-09-16 09:10, Silent: {no}Its transcript has no words, or can't be read.",
                         f"- 2026-09-17 09:10, Broken: {no}Its transcript has no words, or can't be read.", f"- 2026-10-07, Calculus: {no}Not transcribed yet.",
                         f"- 2026-10-09, rec: {no}Transcribing failed.", f"- no date, Voice 12: {no}Not transcribed yet. Its class is not known yet."], "not in the file")
    expect("**Instructor** [00:00]: Only the JSON says this.\n\n## Questions\n\n**Mark** [00:30]: this matters\n\n*▸ Slides: Sums, p. 2*\n\n**Student 1** [01:05]: And this?" in text,
           f"what the JSON says: {text[-900:]}")
    expect("side remark" not in text, "what the transcript leaves out is in the file")
    same(len(dump["rows"]), 10, "the rows of the window")
    expect("5 recordings have no transcript and are left out." in "\n".join(page(dump)), f"the window: {page(dump)}")
    same(prints(box), before, "the recordings folder")


@case("handover", "edited")
def edited(box: Box):
    "Words changed by hand come along, also while the window is open, and a transcript whose top was deleted loses nothing. One that vanished is not left out in silence."
    noted(box)
    folder, env = saves(box)
    turn = "**Prof. Åström** [00:00]: Corrected words."
    a = lecture(box, "Calculus/2026-09-08 09.10 Calculus – A", "Old words.", md=f"{turn}\n\n---\n\n**Mia** [00:20]: After a line.\n")
    b = lecture(box, "Calculus/2026-09-09 09.10 Calculus – B", "Other words.").with_suffix(".md")
    out = box.root / "late"
    out.mkdir()
    drive(box, "page Lectures", "hand-over Calculus", "until 5 Drag it into", "click Save…", "sees Saved:",
          f"shell sed -i '' 's/Other words/Later words/' '{b}'", f"drag-out {out}",
          f"shell rm '{b}' '{b.with_suffix('.json')}'", "click Save…", "dialog has no transcript any more", "sees 1 of 2 picked", env=env)
    text = (folder / "Calculus.txt").read_text()
    expect(turn in text and "**Mia** [00:20]: After a line." in text and "Old words" not in text, f"the edited transcript: {text[-500:]}")
    late = next(out.iterdir()).read_text()
    expect("Later words." in late and "Other words." not in late, "the drag has the transcript as it was before the change")
    expect("Other words." in text, "after the lecture was gone, a file without it took the place of the first")
    expect(a.exists(), "a transcript is gone")


TOP = """- Recorded file: `secret-name.m4a`
- Length: 48:10  ·  Transcribed 2026-09-08 12:00
- Audio quality: good (secret reason)
- Left out: 12 words from other speakers that were not questions (kept in the JSON as `all_turns`)
- Speakers (1) — find/replace “Speaker N” to add names:
  - **Instructor** (00:10 talking) — first said: “secret words”"""
LINE = "**Instructor** [00:00]: The kept words."
EDITS = {   # what somebody made of a .md, and what the file has of it
    "no times left": (f"# T\n\n{TOP}\n\n---\n\nInstructor: The kept words.\n", "Instructor: The kept words."),
    "own prose": ("My summary.\n\n---\n\nThe kept words.\n", "My summary.\n\nThe kept words."),
    "properties": (f"---\ntags: [x]\nsecret: yes\n---\n# T\n\n{TOP}\n\n---\n\n{LINE}\n", LINE),
    "no line under the top": (f"# T\n\n{TOP}\n\n{LINE}\n", LINE),
    "a note at the top": (f"# T\n\n{TOP}\n\nAsk about this!\n\n--- \n\n{LINE}\n\n---\n\nMore.\n", f"Ask about this!\n\n{LINE}\n\n---\n\nMore."),
    "a second recording": (f"# T\n\n{TOP}\n- Second recording of this lecture; the clearer one is `secret.md`\n\n---\n\n## One\n\n{LINE}\n", f"## One\n\n{LINE}"),
    "another language": (f"# T\n\n{TOP}\n- Language: French\n\n---\n\n{LINE}\n", LINE),
    "a heading at the top": (f"# T\n\n## Mine\n\nAsk.\n\n{TOP}\n\n---\n\n{LINE}\n", f"## Mine\n\nAsk.\n\n\n{LINE}".replace("\n\n\n", "\n\n")),
    "no properties": ("---\n\nInstructor: The kept words.\n\n---\n\nMore.\n", "Instructor: The kept words.\n\n---\n\nMore."),
    "Windows line ends": (f"# T\n\n{TOP}\n\n---\n\n{LINE}\n\n{LINE}\n".replace("\n", "\r\n"), f"{LINE}\n\n{LINE}"),
}


@case("handover", "hand-edits")
def hand_edits(box: Box):
    "Whatever somebody made of a .md is what goes along: never the older words of the JSON, and never the facts Lectern wrote at the top."
    noted(box)
    folder, env = saves(box)
    for i, (md, _) in enumerate(EDITS.values()):
        path = lecture(box, f"Calculus/2026-08-{i + 10} 09.10 Calculus – L{i}", "Old words of the JSON.")
        path.with_suffix(".md").write_bytes(md.encode())
    path = lecture(box, "Calculus/2026-09-09 09.10 Calculus – Latin", "Old words of the JSON.")
    path.with_suffix(".md").write_bytes(f"# T\n\n---\n\n{LINE} Café.\n".encode("cp1252"))
    path = lecture(box, "Calculus/2026-09-10 09.10 Calculus – Wide", "Old words of the JSON.")
    path.with_suffix(".md").write_bytes(f"# T\n\n{TOP}\n\n---\n\n{LINE}\n".encode("utf-16"))
    drive(box, "page Lectures", "hand-over Calculus", "until 5 Drag it into", "click Save…", "sees Saved:", env=env)
    text = (folder / "Calculus.txt").read_text()
    got = [part.split("=" * 60, 1)[1].strip() for part in re.split(r"=" * 60 + r"\nLECTURE \d+ OF \d+\n", text)[1:]]
    same(dict(zip([*EDITS, "another encoding", "UTF-16"], got)), {**{k: want for k, (_, want) in EDITS.items()}, "another encoding": f"{LINE} Café.", "UTF-16": LINE}, "each lecture")
    expect("secret" not in text and "Old words" not in text, "facts from the top, or the older words, are in the file")


@case("handover", "kept-up", timeout=90)
def kept_up(box: Box):
    "The window follows the lectures while it is open, also when the main window is closed: a new one is ticked, or named when only some were picked."
    term(box)
    noted(box)
    new, late = (f"meetings/Transcripts/Calculus/2026-10-{d} 09.10 Calculus – {t}" for d, t in (("08", "Series"), ("09", "Sums")))
    box.write("meetings/Inbox/2026-10-10 09.10 Calculus.lectern-import.json", "{}")
    for name in (new, late):
        path = lecture(box, name.removeprefix("meetings/Transcripts/"), "Later words.")
        for end in (".json", ".md"):
            path.with_suffix(end).rename(box.root / (path.stem + end))
    arrive = lambda name: "shell " + " && ".join(f"mv '{box.root / Path(name).name}{end}' '{box.root / name}{end}'" for end in (".json", ".md"))
    drive(box, "open-window", "page Lectures", "hand-over Calculus", "until 5 Drag it into", "rows 4", "row Not imported yet.", "sees 3 of 4 picked",
          arrive(new), "refresh", "until 5 4 of 5 picked", "until 5 Series", "switched Series = on", "switch Limits = off", "close-main", arrive(late),
          "until 20 3 of 6 picked", "until 5 Sums", "switched Sums = off")


@case("handover", "renamed")
def renamed(box: Box):
    "A lecture that gets another name while the window is open keeps its tick, and one that was not picked stays out. A copy with the same id is a lecture of its own."
    noted(box)
    folder, env = saves(box)
    for day, title in ((8, "Limits"), (9, "Series"), (10, "Sums")):
        lecture(box, f"Calculus/2026-09-{day:02d} 09.10 Calculus – {title}", f"About {title}.", id=f"id of {title}")
    for title in ("Twin", "Twin copy"):
        lecture(box, f"Calculus/2026-09-11 09.10 Calculus – {title}", f"About {title}.", id="one id")
    rename = lambda day, a, b: "shell " + " && ".join(
        f"mv '{box.transcripts}/Calculus/2026-09-{day} 09.10 Calculus – {a}{end}' '{box.transcripts}/Calculus/2026-09-{day} 09.10 Calculus – {b}{end}'" for end in (".json", ".md"))
    drive(box, "page Lectures", "hand-over Calculus", "until 5 Drag it into", "rows 5", "switch Series = off", "switch Twin copy = off", "sees 3 of 5 picked",
          rename("08", "Limits", "What a limit is"), rename("09", "Series", "What a series is"), "refresh", "until 5 What a limit is", "until 5 3 of 5 picked",
          "switched What a limit is = on", "switched What a series is = off", "switched Twin = on", "switched Twin copy = off", "click Save…", "sees Saved:", env=env)
    text = (folder / "Calculus.txt").read_text()
    same(listed(text), ["1. 2026-09-08 09:10, What a limit is", "2. 2026-09-10 09:10, Sums", "3. 2026-09-11 09:10, Twin"], "in the file")
    expect("About Limits." in text and "About Series." not in text, "the wrong words are in the file")


@case("handover", "imported")
def imported(box: Box):
    "A transcript from another app is called imported, not a draft, also when it is a second recording."
    noted(box)
    folder, env = saves(box)
    lecture(box, "Calculus/2026-09-08 09.10 Calculus – Limits", "Typed by hand.", engine="import")
    lecture(box, "Calculus/2026-09-08 09.12 Calculus – Again", "Also typed.", engine="import", alternate_of="2026-09-08 09.10 Calculus – Limits")
    lecture(box, "Calculus/2026-09-09 09.10 Calculus – Series", "Heard.", final=False)
    dump = drive(box, "page Lectures", "hand-over Calculus", "until 5 Drag it into", "until 5 Again", "switch Again = on", "dump", "click Save…", "sees Saved:", env=env)["dump"]
    text = (folder / "Calculus.txt").read_text()
    same(listed(text), ["1. 2026-09-08 09:10, Limits, imported", "2. 2026-09-08 09:12, Again, imported, second recording", "3. 2026-09-09 09:10, Series, draft"], "the list at the top")
    same([text.count("Transcript: a draft"), text.count("Transcript: imported from another app")], [1, 2], "what is said over the lectures")
    same(["Draft" in row for row in dump["rows"]], [False, False, True], "the badges")
    expect("1 picked lecture is a draft" in "\n".join(page(dump)), f"the window counts other drafts: {page(dump)}")


@case("handover", "note-first")
def note_first(box: Box):
    "Before the first file leaves the window, by a button or a drag, one note says where such tools run. Declined, nothing is made; accepted, it does not come back."
    term(box)
    folder, env = saves(box)
    drag = box.root / "drag"
    drag.mkdir()
    dumps = drive(box, "page Lectures", "hand-over Calculus", "until 5 Drag it into", "click Save…", f"dialog {NOTE}", "refute Saved:", "click Share…", f"dialog {NOTE}",
                  f"drag-out {drag}", f"dialog {NOTE}", "answer Continue", f"drag-out {drag}", f"dialog {NOTE}", "dump asked", f"drag-out {drag}", "click Save…", "sees Saved:", "dump", env=env)
    asked = [d for d in dumps["dump"]["dialogs"] if NOTE in d]
    same([len(asked), len(dumps["asked"]["dialogs"])], [4, 4], "how often the note came")
    for words in ("leaves this Mac", "lecturer", "students", "Some courses forbid", "Lectern itself sends nothing"):
        expect(words in asked[0], f"the note does not say {words}: {asked[0]}")
    same([len(list(drag.iterdir())), len(list(folder.iterdir()))], [1, 1], "files after the note was accepted")


@case("handover", "odd-names")
def odd_names(box: Box):
    "Odd characters in a class or title make no odd file name and no lost lecture, and a long name still fits."
    noted(box)
    cls = 'Économie “A?B" 100% #1'
    titles = ['What? *is* <"x">', "What is x", "微分積分 📐", "x" * 120 + "é" * 30, ".hidden"]
    for i, title in enumerate(titles):
        lecture(box, f"{cls}/2026-09-0{max(i, 1)} 09.10 {cls} – {title}", f"Words {i}.")   # the first two get one name
    lecture(box, "2026-09-09 09.10 Coffee", "No class here.")
    drag = [box.root / f"drag{i}" for i in range(3)]
    for d in drag:
        d.mkdir()
    drive(box, "page Lectures", f"hand-over {cls}", "until 5 Drag it into", f"drag-out {drag[0]}", "choose Make = One file per lecture", f"drag-out {drag[1]}",
          "choose Class = Unsorted", "choose Make = One file for all lectures", "until 5 Drag it into", f"drag-out {drag[2]}")
    names = [sorted(unicodedata.normalize("NFC", p.name) for p in d.iterdir()) for d in drag]   # macOS takes letters apart
    same([names[0], len(names[1]), names[2]], [["Économie “A B 100% #1 lectures 2026-09-01 to 2026-09-04.txt"], 5, ["Unsorted lectures 2026-09-09.txt"]], "the names")
    for name in names[0] + names[1]:
        expect(not re.search(r'[/\\:*?"<>|\x00-\x1f]', name) and len(name.encode()) <= 210, f"an odd name: {name}")
    text = next(drag[0].iterdir()).read_text()
    same([f"Words {i}." in text for i in range(5)], [True] * 5, "the lectures in the file")
    expect(f"Class: {cls}\n" in text and f"Title: {titles[0]}\n" in text and "Title: 微分積分 📐\n" in text, "the names inside the file")


@case("handover", "semester", timeout=120)
def semester(box: Box):
    "A semester of sixty long lectures is split between lectures before the 500,000 words that Gemini Notebook takes, and the window stays quick."
    noted(box)
    folder, env = saves(box)
    long = " ".join(f"word{i}" for i in range(500))
    for i in range(60):
        lecture(box, f"Calculus/2026-{9 + i // 25:02d}-{1 + i % 25:02d} 09.10 Calculus – Part {i:02d}", *[long] * 19, f"The end of {i:02d}.")
    (box.root / "saved/Calculus").mkdir()
    box.write("saved/Calculus/mine.txt", "mine")
    drive(box, "page Lectures", "hand-over Calculus", "until 20 Drag them into", "rows 60", "sees They make 2 files", "click Save…", "sees Saved:",
          env={"LECTERN_TEST_SAVE_TO": str(folder / "Calculus")})
    same(sorted(p.name for p in folder.iterdir()), ["Calculus", "Calculus (2)"], "folders; the one that was there stays")
    same((folder / "Calculus/mine.txt").read_text(), "mine", "the folder that was there")
    parts = sorted((folder / "Calculus (2)").iterdir())
    same([p.name for p in parts], [f"Calculus lectures 2026-09-01 to 2026-11-10 (part {i} of 2).txt" for i in (1, 2)], "the parts")
    texts = [p.read_text() for p in parts]
    expect(all(len(t.split()) <= 401_000 for t in texts), f"words in each part: {[len(t.split()) for t in texts]}")
    same(re.findall(r"The end of (\d\d)", "".join(texts)), [f"{i:02d}" for i in range(60)], "every lecture whole, once and in order")
    steps = json.loads(next(box.out.glob("window-*/go/steps.json")).read_text())["steps"]
    slow = {s["step"]: s["cpuMs"] for s in steps if s["step"] in ("hand-over Calculus", "click Save…") and s["cpuMs"] > 3000}
    same(slow, {}, "steps that took more than 3 s of the processor")


@case("handover", "own-folders")
def own_folders(box: Box):
    "Nothing is saved into the folders Lectern works in, where it could be taken for a transcript, and a full or closed folder is said."
    term(box)
    noted(box)
    before = prints(box)
    for place, words in ((box.inbox / "x.txt", "Pick another folder"), (box.transcripts / "Calculus/2026-09-08 09.10 Calculus – Limits.txt", "Pick another folder"),
                         (box.root / "nowhere/x.txt", "could not be saved")):
        drive(box, "page Lectures", "hand-over Calculus", "until 5 Drag it into", "click Save…", f"dialog {words}", "refute Saved:", env={"LECTERN_TEST_SAVE_TO": str(place)})
    same(prints(box), before, "the recordings folder")


@case("handover", "looks")
def looks(box: Box):
    "The window has no text cut off and nothing on top of another thing, small and large, light and dark."
    noted(box)
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101\n")
    for i, title in enumerate(("Functions and graphs", "Limits", "Continuity", "The derivative", "Chain rule", "Implicit differentiation", "Related rates")):
        day = ("08", "10", "15", "17", "22", "24", "29")[i]
        lecture(box, f"Calculus/2026-09-{day} 09.10 Calculus – {title}", *["word " * (170 + 9 * i)] * 45, final=i < 5)
    box.write("meetings/Inbox/2026-10-01 09.10 Calculus.m4a", "sound")
    drive(box, "page Lectures", "hand-over Calculus", "until 5 Drag it into", "picture hand-over", "audit default", "resize 480x460", "audit small", "picture small",
          "appearance dark", "resize 800x700", "audit dark")
    folder = next(box.out.glob("window-*/go"))
    for name in ("default", "small", "dark"):
        report = json.loads((folder / f"{name}.audit.json").read_text())
        same({k: report[k] for k in ("cut", "faint", "outside", "overlapping", "unnamed")},
             {k: [] for k in ("cut", "faint", "outside", "overlapping", "unnamed")}, f"faults of the {name} window")

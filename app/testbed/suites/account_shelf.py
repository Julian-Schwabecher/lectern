"""The Lectern account on this Mac's disk: a lecture read here and written on another Mac is the same one there, and nothing of a person's Mac goes with it."""
from __future__ import annotations

import base64
import fcntl
import json
import os
import re
import shutil
import time
from pathlib import Path

from bed import APP, ENGINE, PIPELINE, RUN, Box, Skip, case, expect, load_json, same, tone
from suites.nightly import NIGHT, STEM, accurate, course, draft, turn
from suites.saving import SWEEP, sweep

SECRET = "PLANTED-7c1f"


class Mac:
    """One of two Macs in a case: its own lectures, caches and settings, and the account's helper on it."""

    def __init__(self, box: Box, name: str, meetings=None):
        self.box, self.name = box, name
        self.root = box.root / name
        self.meetings = meetings or self.root / "meetings"
        self.env = {"MEETINGS_DIR": self.meetings, "CACHES_DIR": self.root / "caches", "LECTERN_SUPPORT": self.root / "work",
                    "LAUNCH_AGENTS_DIR": self.root / "agents", **NIGHT}
        for p in (self.meetings / "Inbox", self.meetings / "Transcripts", self.meetings / "Vocab", *list(self.env.values())[1:4]):
            Path(p).mkdir(parents=True, exist_ok=True)
        self.transcripts = self.meetings / "Transcripts"

    def ask(self, *asked, env=None) -> list[dict]:
        """One run of the helper, asked these things one after another."""
        lines = "".join(json.dumps({"n": n, **a}) + "\n" for n, a in enumerate(asked))
        done = self.box.run([RUN.python, ENGINE / "account_shelf.py", "--serve"], stdin=lines, env={**self.env, **(env or {})})
        answers = [json.loads(line) for line in done.stdout.splitlines()]
        same([a.pop("n") for a in answers], list(range(len(asked))), f"the answers' numbers; {done.stderr[-600:]}")
        self.said = done.stderr
        return answers

    def one(self, do: str, **more):
        """The answer to one question, without its wrapping."""
        a = self.ask({"do": do, **more})[0]
        if "error" in a:
            return a["error"]
        return a.get({"list": "things", "read": "item", "beside": "ref", "deletions": "refs"}.get(do, "done"))

    def read(self, key: str, kind="lecture"):
        return self.one("read", ref={"kind": kind, "id": key})

    def write(self, item, over=None):
        return self.one("write", item=item, over=over)

    def list(self, kind="lecture") -> dict:
        things = self.one("list")
        return {key: stamp for k, key, stamp in things if k == kind} if isinstance(things, list) else things

    def words(self, name: str, text) -> Path:
        path = self.meetings / f"Vocab/{name}.txt"
        path.write_bytes(text if isinstance(text, bytes) else text.encode())
        return path

    def json(self, rel: str) -> dict:
        return load_json(self.transcripts / f"{rel}.json")

    def files(self, folder="Transcripts") -> list[str]:
        base = self.meetings / folder
        return [f for f in self.box.files(base) if f != "index.json"] if base.exists() else []


def body(item: dict) -> dict:
    return json.loads(base64.b64decode(item["text"]))


def changed(item: dict, text=None, **fields) -> dict:
    """This item with other fields, or with something else in its text."""
    new = json.loads(json.dumps(item))
    new["fields"].update({k: json.dumps(v, sort_keys=True, separators=(",", ":")) for k, v in fields.items()})
    if text is not None:
        new["text"] = base64.b64encode(text if isinstance(text, bytes) else json.dumps({**body(item), **text}, sort_keys=True, separators=(",", ":")).encode()).decode()
    return new


def name(item: dict) -> str:
    return json.loads(item["fields"]["name"])


# A lecture with everything the format has, written by the pipeline's own code.
FULL = r'''
import transcribe_meetings as tm
from pathlib import Path
stem, cls, status = sys.argv[1:4]
audio = tm.PROCESSED / cls / f"{stem}.m4a"
audio.parent.mkdir(parents=True, exist_ok=True)
audio.write_bytes(b"sound")
def turn(who, a, b, text):
    said = text.split(); step = (b - a) / len(said)
    return tm.Turn(who, a, b, text, [tm.Word(w, a + i * step, a + (i + 1) * step, confidence=0.5) for i, w in enumerate(said)], words_from="draft")
turns = [turn("Instructor", 0.24, 20.0, "Heute ü 微分 the derivative of x squared is two x."), turn("Student 1", 21.0, 25.5, "Why is that?"),
         turn("Instructor", 400.0, 420.0, "Because of the limit.")]
more = dict(engine="cohere", audio=audio, cls=cls, marks=[{"t": 3.0, "label": "this matters"}, {"t": 22.0, "label": "didn't follow"}, {"t": 500.0, "label": "deadline"}],
            acoustics={"peak_dbfs": -8.4, "loudness_dbfs": -26.1, "clip_share": 0.0, "rumble_share": 0.041},
            slot={"course": "MAT185", "room": "BA 1130", "kind": "lecture", "scheduled_start": "2026-11-04T14:00:00-05:00"},
            capture={"mode": "mic", "input": {"name": "Ada's AirPods", "uid": "00-11-22:input", "automatic": True}, "bitrate": 96000, "silent_spans": []})
if status == "accurate":
    more.update(engine="cohere-asr", model="CohereLabs/cohere-transcribe-2.0", kept=0, chapters={2: "06:40"}, markers={2: "▸ Slides: week 7.pdf p. 9 · Limits"},
                quality={"rating": "good", "words_per_min": 120, "draft_share": 0.0, "why": "120 words a minute"}, all_turns=[*turns, turn("Student 2", 430.0, 432.0, "Lunch?")])
folder = tm.TRANSCRIPTS / cls
folder.mkdir(parents=True, exist_ok=True)
tm.write_outputs(stem, audio, turns, 510.5, folder, **more)
j = folder / f"{stem}.json"
d = json.loads(j.read_text())
d.update({"from_the_future": {"a": [1, 2.50, None]}, "turns": [{**d["turns"][0], "mood": "calm"}, *d["turns"][1:]]})
j.write_text(json.dumps(d, indent=2))
if status == "accurate":
    (folder / f"{stem}.notes.md").write_text(f"# Notes: MAT185, 2026-11-04\n\nWritten by Claude from `{stem}.md`.\n\n- Limits, naïvely\n")
out(d["id"])
'''


def full(mac: Mac, stem=STEM, cls="Calculus", status="accurate") -> str:
    """Put it on this Mac; returns its id."""
    return mac.box.python(FULL, stem, cls, status, env=mac.env)


def everywhere(d: dict) -> dict:
    """A transcript's JSON without what may differ between two Macs."""
    d = json.loads(json.dumps(d))
    d.get("capture", {}).pop("input", None)
    return {k: v for k, v in d.items() if k not in ("audio", "account")}


def night(mac: Mac, *args, **kw):
    return mac.box.pipeline("--nightly", *args, env=mac.env, **kw)


# ---------------------------------------------------------------- between two Macs


@case("account_shelf", "there-and-back")
def there_and_back(box: Box):
    "A lecture with everything in it is the same on the other Mac, and what is changed there comes back without touching what this Mac alone knows."
    a, b = Mac(box, "a"), Mac(box, "b")
    school = box.root / "school/MAT185/Lectures"
    a.words("Calculus", f"@folder: {school}\n")
    a.words("Analysis", "epsilon\n")
    b.words("Calculus", "derivative\n")
    b.words("Analysis", "epsilon\n")
    key = full(a)
    box.pipeline("--publish-all", env=a.env)
    item = a.read(key)
    same((item["rank"], item["ref"], sorted(item["fields"])), (3, {"kind": "lecture", "id": key}, ["class", "marks", "name"]), "the item")
    same(b.write(item), True, "written on the other Mac")
    there = f"Calculus/{STEM}"
    same(everywhere(b.json(there)), everywhere(a.json(there)), "the JSON there")
    same((b.json(there)["audio"], b.json(there)["account"]), (None, {"elsewhere": True}), "what only that Mac knows")
    for ending in (".md", ".srt", ".notes.md"):
        same((b.transcripts / (there + ending)).read_bytes(), (a.transcripts / (there + ending)).read_bytes(), ending)
    same(b.read(key), item, "read there")
    same(list(b.json(there))[-5:], ["from_the_future", "account", "turns", "all_turns", "math_version"], "the order of its keys")
    entry = load_json(b.transcripts / "index.json")["lectures"][0]
    same((entry["id"], entry["class"], entry["pass"]), (key, "Calculus", "accurate"), "the catalogue there")

    new = changed(item, name=f"{STEM} – Limits", **{"class": "Analysis"}, marks=[{"t": 401.0, "label": "deadline", "by": "Ada"}],
                  text={"room": "Online", "later": SECRET})
    same((b.write(new, over=item), b.read(key)), (True, new), "changed there")
    was = a.json(there)
    same((a.write(new, over=item), a.read(key)), (True, new), "changed here")
    here = f"Analysis/{STEM} – Limits"
    now = a.json(here)
    same({k: now[k] for k in ("audio", "class", "title", "kind", "room", "later")}, {
        "audio": was["audio"], "class": "Analysis", "title": "Calculus – Limits", "kind": "class", "room": "Online", "later": SECRET}, "the JSON here")
    same((now["capture"], now["marks"], "account" in now), (was["capture"], [{"t": 401.0, "label": "deadline", "by": "Ada", "turn": 2}], False), "microphone and marks here")
    same(sorted(p.name for p in a.transcripts.rglob("*") if p.is_file() and p.name != "index.json"), sorted(f"{STEM} – Limits{e}" for e in (".json", ".md", ".srt", ".notes.md")), "its files here")
    page = (a.transcripts / f"{here}.md").read_text()
    same(re.findall(r"^(?:# .*|\*\*Mark.*)$", page, re.M), [f"# {STEM} – Limits", "**Mark** [06:41]: deadline"], "title and marks of the page")
    same((a.transcripts / f"{here}.srt").read_text().count("Mark: "), 1, "marks in the subtitles")
    expect(f"`{STEM} – Limits.md`" in (a.transcripts / f"{here}.notes.md").read_text(), "the notes name the old file")
    same(box.files(school), [], "copies in the course folder it is no longer in")
    same(load_json(a.meetings / "renames.json"), {there: f"Calculus/{STEM} – Limits"}, "renames.json")
    same(everywhere(now), everywhere(b.json(here)), "the two JSONs in the end")
    same([(a.transcripts / (here + e)).read_bytes() == (b.transcripts / (here + e)).read_bytes() for e in (".md", ".srt", ".notes.md")], [True] * 3, "and the other files")


def twice(box: Box) -> tuple[Mac, str, dict]:
    """A Mac with an accurate lecture and an old draft of it beside it, both with one id."""
    a = Mac(box, "a")
    key = full(a)
    a.list()
    item = a.read(key)
    folder = a.transcripts / "Calculus"
    old = {**a.json(f"Calculus/{STEM}"), "engine": "cohere", "status": "draft"}
    old["turns"] = [{**old["turns"][0], "text": "The old draft."}]
    for ending in (".json", ".md", ".srt"):
        (folder / f"{STEM} (2){ending}").write_text(json.dumps(old) if ending == ".json" else "The old draft.\n")
    return a, key, item


@case("account_shelf", "the-short-ways")
def the_short_ways(box: Box):
    "What the helper leaves out to be fast changes nothing: the JSON it writes, the rank and the mark it gives, and which file it takes for a lecture."
    mac = Mac(box, "a")
    first, second = full(mac), full(mac, stem="2026-11-05 10.10 Physics", cls="Physics", status="draft")
    got = mac.box.python(r"""
import account_shelf as a
odd = [{}, [], [[]], [{}], {"a": {}}, None, True, False, [True, None, 1, -0.0, 1e400, -1e400, float("nan"), 1e-9, 1e22, 2.5, 10**40],
       "\ud83d\ude00 \udc80 \n\"\\ \u2028 ü", {"": [{"x": []}, "", 0]}]
wrong = [repr(v) for v in odd if a.indented(v) != json.dumps(v, indent=2)]
shelf = a.Shelf()
shelf.list()
for key, j in shelf.where.items():
    d = json.loads(j.read_text())
    if a.indented(d) != json.dumps(d, indent=2):
        wrong.append(f"the JSON of {j.stem}")
    item = shelf.read_at(j, key)[0]
    if a.answer(shelf, {"do": "read", "ref": {"kind": "lecture", "id": key}}) != {"item": a.packed(item)}:
        wrong.append(f"what is sent of {j.stem}")
    if shelf.known["chosen"][key]["text"] != a.Shelf.text_mark(item):
        wrong.append(f"the mark of {j.stem}")
# Another lecture in the place of the first one, after it was looked at.
(one, here), (two, there) = shelf.where.items()
text = there.read_text()
there.unlink()
here.write_text(text)
if shelf.find(one) is not None:
    wrong.append("a file that is another lecture now was taken for the first one")
if shelf.find(two) != here:
    wrong.append("the lecture was not found in its new place")
out({"wrong": wrong, "ids": sorted([one, two])})
""", env=mac.env)
    same(got, {"wrong": [], "ids": sorted([first, second])}, "what came out otherwise")


@case("account_shelf", "two-files-with-one-id")
def two_with_one_id(box: Box):
    "Of two files with one id the lecture stays the one it was, also under a longer name. When it is gone, the old copy doesn't take its place."
    a, key, item = twice(box)
    a.list()
    same(a.read(key), item, "with a copy beside it")
    box.python("import transcribe_meetings as t\nt.rename_lecture(Path(sys.argv[1]), sys.argv[2])", a.transcripts / f"Calculus/{STEM}.json", f"{STEM} – Slopes and tangents", env=a.env)
    expect(key in a.list(), "the renamed lecture is not in the list")
    same(body(a.read(key))["turns"], body(item)["turns"], "the lecture under its longer name")
    for f in (a.transcripts / "Calculus").glob(f"{STEM} – Slopes*"):
        f.rename(box.root / f.name)
    same((a.list(), a.read(key)), ({}, None), "with only the old copy left")
    same((a.write(item), body(a.read(key))["turns"]), (True, body(item)["turns"]), "fetched again")
    expect((a.transcripts / f"Calculus/{STEM} (2).json").exists(), "the copy is gone")
    # Without a memory of it
    (a.root / "work/account-shelf.json").unlink()
    a.list()
    same(body(a.read(key))["turns"], body(item)["turns"], "the better one counts")


@case("account_shelf", "names-and-corrections")
def names_and_corrections(box: Box):
    "A named speaker and a corrected paragraph reach the other Mac and can be taken back there. While one is being saved, the account waits."
    a, b = Mac(box, "a"), Mac(box, "b")
    key = full(a)
    there = f"Calculus/{STEM}"
    j = a.transcripts / f"{there}.json"
    j.write_text(json.dumps({**a.json(there), "origin": {"id": "6f1c0e2a-0000-4000-8000-000000000001", "attempt": 1}}, indent=2))
    first = a.read(key)
    expect("6f1c0e2a" not in json.dumps(body(first)), "which recording of an iPhone it is goes to other Macs")
    edit = """import transcribe_meetings as t
j = Path(sys.argv[1]); d = json.loads(j.read_text()); n = int(sys.argv[2]); turn = d["turns"][n]
out(t.edit_lecture(j, {**json.loads(sys.argv[3]), "id": d["id"], "turn": n, "seen": {k: turn[k] for k in ("start", "end", "speaker", "text")}}))"""
    said = box.python(edit, j, "1", json.dumps({"do": "name", "name": "Alex"}), env=a.env)
    expect(said["ok"], f"the name: {said}")
    said = box.python(edit, j, "2", json.dumps({"do": "text", "text": "Because of /the/ limit."}), env=a.env)
    expect(said["ok"], f"the correction: {said}")
    item = a.read(key)
    same((b.write(first), b.write(item, over=first)), (True, True), "written on the other Mac")
    same(b.read(key), item, "read there")
    same([(t["speaker"], t.get("label"), "was" in t) for t in b.json(there)["turns"]], [(t["speaker"], t.get("label"), "was" in t) for t in a.json(there)["turns"]], "names and corrections")
    expect("Alex" in (b.transcripts / f"{there}.md").read_text(), "the page there doesn't have the name")
    said = box.python(edit, b.transcripts / f"{there}.json", "1", json.dumps({"do": "name", "name": ""}), env=b.env)
    expect(said["ok"], f"the name taken back: {said}")
    back = b.read(key)
    with open(Path(a.env["CACHES_DIR"]) / "meeting-transcriber-edits.lock", "a") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        same((a.write(back, over=item), a.read(key)), (False, item), "while somebody corrects it")
    same((a.write(back, over=item), a.read(key)), (True, back), "after that")
    same(a.json(there)["origin"]["attempt"], 1, "the iPhone's recording it is")


@case("account_shelf", "names-that-were-taken-before")
def names_taken(box: Box):
    "A lecture is still the same one under a name that another had, as an equal copy, and when its better version is what is left."
    a = Mac(box, "a")
    other = STEM.replace("14.10", "16.10")
    folder = a.transcripts / "Calculus"
    def move(old, new):
        for ending in (".json", ".md", ".srt", ".notes.md"):
            if (p := folder / f"{old}{ending}").exists():
                p.rename(folder / f"{new}{ending}")
    one, two = full(a), full(a, stem=other)
    a.list()
    turns = {key: a.read(key)["fields"]["name"] for key in (one, two)}
    move(STEM, "aside"), move(other, STEM), move("aside", other)
    same(sorted(a.list()), sorted((one, two)), "after two swapped their names")
    same((a.read(one)["fields"]["name"], a.read(two)["fields"]["name"]), (turns[two], turns[one]), "and their names")
    move(STEM, other + " x"), move(other, STEM)
    same(sorted(a.list()), sorted((one, two)), "after one took the other's")
    a.read(one)
    for ending in (".json", ".md", ".srt", ".notes.md"):
        shutil.copy2(folder / f"{STEM}{ending}", folder / f"{STEM} copy{ending}")
    a.list()
    for ending in (".json", ".md", ".srt", ".notes.md"):
        (folder / f"{STEM}{ending}").unlink()
    same(sorted(a.list()), sorted((one, two)), "with an equal copy left")
    # A draft, and its accurate version beside it
    b = Mac(box, "b")
    key = full(b, status="draft")
    b.list(), b.read(key)
    full(b, stem=other)
    better = b.transcripts / f"Calculus/{other}.json"
    better.write_text(json.dumps({**load_json(better), "id": key}))
    b.list()
    for f in (b.transcripts / "Calculus").glob(f"{STEM}.*"):
        f.unlink()
    same((list(b.list()), b.read(key)["rank"]), ([key], 3), "with the better one left")


@case("account_shelf", "a-worse-version-without-subtitles")
def worse(box: Box):
    "An accurate transcript that is replaced by a draft without subtitles can be had back."
    a = Mac(box, "a")
    key = full(a)
    item = a.read(key)
    files = {k: v for k, v in body(item)["account_files"].items() if k == ".md"}
    draft_of_it = changed(item, text={"engine": "cohere", "status": "draft", "account_files": files})
    draft_of_it["rank"] = 1
    same((a.write(draft_of_it, over=item), a.read(key)["rank"]), (True, 1), "replaced")
    same(sorted(f.rsplit("/", 1)[-1] for f in a.files("Replaced/account")), sorted(f"{STEM}{e}" for e in (".json", ".md", ".srt", ".notes.md")), "what was kept")


@case("account_shelf", "deletes-the-file-that-was-chosen")
def deletes_chosen(box: Box):
    "Delete everywhere on a second file with the same id takes that file only, and is no deletion for the other Macs."
    a, key, item = twice(box)
    a.list()
    ref = {"kind": "lecture", "id": key}
    same(a.one("delete", ref=ref, path=str(a.transcripts / f"Calculus/{STEM} (2).json")), True, "the copy")
    same((a.read(key), a.one("deletions")), (item, []), "the lecture, and what the others are told")
    same(a.one("delete", ref=ref, path=str(a.transcripts / "Calculus/elsewhere.json")), False, "a file that isn't there")
    same(a.one("delete", ref=ref, path=str(a.transcripts / f"Calculus/{STEM}.json")), True, "the lecture itself")
    same((a.read(key), a.one("deletions")), (None, [ref]), "then it is gone everywhere")


@case("account_shelf", "a-shared-folder-that-is-slow")
def slow_folder(box: Box):
    "A lecture that iCloud is just bringing, or has brought under its new name, is waited for and not made twice."
    a, b = Mac(box, "a"), Mac(box, "b")
    key = full(a)
    item = a.read(key)
    folder = b.transcripts / "Calculus"
    folder.mkdir()
    shutil.copy(a.transcripts / f"Calculus/{STEM}.md", folder)
    same((b.write(item), b.files()), (False, [f"Calculus/{STEM}.md"]), "with only the page there")
    for ending in (".json", ".srt", ".notes.md"):
        shutil.copy(a.transcripts / f"Calculus/{STEM}{ending}", folder)
    same((b.write(item), b.read(key)), (True, item), "when all is there")
    before = b.files()
    # The new name came, and the old files are still there
    new = changed(item, name=f"{STEM} – Limits")
    same(a.write(new, over=item), True, "a new name")
    shutil.copy(a.transcripts / f"Calculus/{STEM} – Limits.json", folder)
    b.list()
    same((b.write(new, over=item), len([f for f in b.files() if f.endswith(".json")])), (False, 2), "with half of the new files there")
    for ending in (".md", ".srt", ".notes.md"):
        shutil.copy(a.transcripts / f"Calculus/{STEM} – Limits{ending}", folder)
    same(b.write(new, over=item), True, "with all of them")
    for f in before:
        (b.meetings / "Transcripts" / f).unlink()
    b.list()
    same((b.read(key), b.files()), (new, sorted(f.replace(STEM, f"{STEM} – Limits") for f in before)), "when the old ones are gone")


@case("account_shelf", "marks-in-their-places")
def marks_places(box: Box):
    "Marks that change by themselves stand in the page and the subtitles where Lectern would have put them."
    a, b = Mac(box, "a"), Mac(box, "b")
    key = full(a)
    item = a.read(key)
    bare = changed(item, marks=[])
    same((b.write(item), b.write(bare, over=item)), (True, True), "taken away")
    there = b.transcripts / f"Calculus/{STEM}"
    expect("Mark" not in there.with_name(f"{STEM}.md").read_text() + there.with_name(f"{STEM}.srt").read_text() and "marks" not in b.json(f"Calculus/{STEM}"), "a mark is left")
    without = b.read(key)
    same(b.write(changed(without, marks=json.loads(item["fields"]["marks"])), over=without), True, "put back")
    order = lambda mac: re.findall(r"^(?:\*\*|##|\*▸).{0,14}", (mac.transcripts / f"Calculus/{STEM}.md").read_text(), re.M)
    same(order(b), order(a), "the lines of the page")
    same((there.with_name(f"{STEM}.srt")).read_text().split(), (a.transcripts / f"Calculus/{STEM}.srt").read_text().split(), "the subtitles")
    # Texts that are not as Lectern lays them out are left as they are, or each Mac would take that for a change
    odd = changed(b.read(key), marks=[], text={"account_files": {".md": "one line", ".srt": "1\r\n00:00:01,000 --> 00:00:02,000\r\nhi\r\n\r\n\r\n"}})
    same((b.write(odd, over=b.read(key)), b.read(key)), (True, odd), "another program's files")
    more = changed(odd, marks=[{"t": 401.0, "label": "deadline"}])
    same((b.write(more, over=odd), b.read(key)), (True, more), "and a mark in them")


@case("account_shelf", "draft-is-left-to-the-other-mac")
def draft_elsewhere(box: Box):
    "A draft from another Mac can be read here, no pass takes it on and nothing complains about it. Its accurate version takes its place."
    a, b = Mac(box, "a"), Mac(box, "b")
    key = full(a, status="draft")
    item = a.read(key)
    same((item["rank"], b.write(item)), (1, True), "the draft")
    box.put_overnight_models()
    done = night(b)
    box.pipeline(env=b.env)
    status = (b.root / "caches/meeting-transcriber.status").read_text()
    same(([line for line in status.splitlines() if line.startswith("draft")], "no audio" in done.stdout, len(box.calls("venv-python"))), ([], False, 0), f"what the night made of it: {done.stdout}")
    same(b.read(key), item, "the draft after a night")
    same(box.python("import transcribe_meetings as t\nout([str(j) for j in t.drafts()])", env=a.env), [str(a.transcripts / f"Calculus/{STEM}.json")], "the drafts of the Mac that has the recording")

    best = Mac(box, "c")
    shutil.rmtree(best.transcripts)
    shutil.copytree(a.transcripts, best.transcripts)
    full(best)
    accurate = changed(best.read(best.box.python(f"import transcribe_meetings as t\nout(next(d['id'] for _, d in t.all_lectures()))", env=best.env)))
    accurate["ref"]["id"] = key
    same((accurate["rank"], b.write(accurate, over=item), b.read(key)), (3, True, accurate), "the accurate version")
    same((b.json(f"Calculus/{STEM}.fast")["engine"], b.json(f"Calculus/{STEM}")["account"]), ("cohere", {"elsewhere": True}), "the draft beside it, and what stays")
    night(b, "--force")
    same((b.read(key), len(box.calls("venv-python"))), (accurate, 0), "after another night")


@case("account_shelf", "nothing-of-this-mac-leaves")
def nothing_leaves(box: Box):
    "Paths, the microphone, the course folder and the home folder are in nothing that is read for the account, wherever a file has them."
    a = Mac(box, "a")
    a.words("Calculus", f"\ufeff@folder: /Volumes/{SECRET}/x\n# @folder: ~/{SECRET}\n@sources: /Users/{SECRET}/files\nderivative\n@Folder:/Users/{SECRET}\n@match: Calc\n")
    a.words("Physics", f"@folder: /Users/{SECRET}\nüber\n".encode("utf-16"))
    a.words("Chemistry", f"caf\xe9\r\n@folder: /Users/{SECRET}\r\n".encode("latin-1"))
    j = accurate(box)
    shutil.rmtree(a.transcripts)
    shutil.copytree(box.transcripts, a.transcripts)
    j = a.transcripts / j.relative_to(box.transcripts)
    d = load_json(j)
    d.update(audio=f"/Users/{SECRET}/x.m4a", source=f"/Users/{SECRET}/lecture.m4a", copied_from=f"file:///Volumes/{SECRET}/a.m4a", seen={"at": [f"~/{SECRET}/b.pdf", f"in {box.home}/{'c'}"]},
             capture={"mode": "mic", "input": {"name": f"{SECRET}'s AirPods", "uid": SECRET}}, account={"elsewhere": True, "note": SECRET}, marks=[{"t": 1, "label": "deadline", "file": f"/tmp/{SECRET}/x"}])
    d["turns"][0]["clip"] = f"/Users/{SECRET}/turn.wav"
    j.write_text(json.dumps(d))
    things = a.one("list")
    items = [x["item"] for x in a.ask(*({"do": "read", "ref": {"kind": k, "id": i}} for k, i, _ in things))]
    same(len(items), 4, "things")
    said = json.dumps([things, [{**i, "text": base64.b64decode(i["text"]).decode("latin-1").replace("\0", "")} for i in items]])
    expect(SECRET not in said and str(box.root) not in said and str(box.home) not in said, f"it says {re.findall('.{60}(?:' + SECRET + '|' + re.escape(str(box.root)) + ').{20}', said)}")
    text = body(next(i for i in items if i["ref"]["kind"] == "lecture"))
    same((text["source"], text["copied_from"], text["seen"]["at"], text["turns"][0]["clip"]), ("lecture.m4a", "a.m4a", ["b.pdf", "in ~/c"], "turn.wav"), "what is left of the paths")


# ---------------------------------------------------------------- names


@case("account_shelf", "two-lectures-one-name")
def one_name(box: Box):
    "Two Macs each have a lecture of the same name and get the other's: each has both, under a name with a number for the second, and neither renames anything again."
    a, b = Mac(box, "a"), Mac(box, "b")
    one, two = full(a), full(b)
    first, second = a.read(one), b.read(two)
    same((a.write(second), b.write(first)), (True, True), "exchanged")
    for mac, came, item in ((a, two, second), (b, one, first)):
        same(sorted(f for f in mac.files() if f.endswith(".json")), [f"Calculus/{STEM} (2).json", f"Calculus/{STEM}.json"], f"the files on {mac.name}")
        same((mac.read(came), mac.json(f"Calculus/{STEM} (2)")["title"]), (item, "Calculus (2)"), f"what {mac.name} says of the one that came")
        expect((mac.transcripts / f"Calculus/{STEM} (2).md").read_text().startswith(f"# {STEM} (2)\n"), "the title of its page")
    # Its words change, and then its name: to another one that is taken, and to a free one
    new = changed(second, text={"room": "Online"})
    same((a.write(new, over=second), a.read(two), len(a.files())), (True, new, 8), "new words for it")
    full(a, f"{STEM} – Limits")
    limits = changed(new, name=f"{STEM} – Limits")
    same((a.write(limits, over=new), a.read(two)), (True, limits), "a name that is taken as well")
    expect(f"Calculus/{STEM} – Limits (2).json" in a.files(), f"{a.files()}")
    free = changed(limits, name=f"{STEM} – Series")
    same((a.write(free, over=limits), a.read(two)["fields"], "account" in a.json(f"Calculus/{STEM} – Series") and a.json(f"Calculus/{STEM} – Series")["account"]),
         (True, free["fields"], {"elsewhere": True}), "a free name")
    # Renamed here by hand, that is its name for everyone
    box.python("import transcribe_meetings as t\nt.rename_lecture(t.TRANSCRIPTS / sys.argv[1], sys.argv[2])", f"Calculus/{STEM} (2).json", f"{STEM} – Sums", env=b.env)
    same(name(b.read(one)), f"{STEM} – Sums", "a name given by hand")


@case("account_shelf", "hostile-names")
def hostile(box: Box):
    "No name from the account leads out of Transcripts or Vocab, makes a hidden file, or takes the place of a file of Lectern's."
    a, b = Mac(box, "a"), Mac(box, "b")
    key = full(a)
    item = a.read(key)
    outside = sorted(p for p in box.files(box.root) if not p.startswith("b/") and not p.startswith("calls") and "commands.log" not in p)
    bad = ["../out", "..", ".", "/etc/x", "a/b", ".hidden", "", "  ", "x\0y", "x\ny", "x.fast", "x.SLIDES", "\ud800", "n" * 2000, 7, None]
    words = {"format": 1, "fields": {}, "text": "eA==", "rank": 0}
    asked = [{"do": "write", "item": changed(item, name=n)} for n in bad]
    asked += [{"do": "write", "item": changed(item, **{"class": n})} for n in (*bad[:-1], "index.json", "k" * 253)]
    asked += [{"do": "write", "item": {**words, "ref": {"kind": "words", "id": n}}} for n in bad]
    asked += [{"do": "write", "item": x} for x in (changed(item, text=b"{"), changed(item, text=b'{"turns": 3}'), changed(item, text=b'{"turns": [3]}'), changed(item, text=b"[" * 100_000),
                                                   changed(item, text={"account_files": {".md": 3}}), changed(item, marks=[{"t": "x", "label": "y"}]), changed(item, marks=3),
                                                   {**item, "ref": {"kind": "settings", "id": "main"}}, {**item, "text": "no base64"}, {**item, "fields": {}})]
    same([(a.get("error"), q["item"]) for a, q in zip(b.ask(*asked), asked) if a != {"error": "damaged"}], [], "what was not refused")
    same([x.get("error") for x in b.ask({"do": "write", "item": {**item, "format": 2}}, {"do": "write", "item": changed(item, text={"schema_version": 2})})], ["newer"] * 2, "from a newer Lectern")
    same((b.files(), b.files("Vocab")), ([], []), "files after all that")
    # Odd, and allowed
    extra = changed(item, text={"account_files": {**body(item)["account_files"], "/../../x": "no", ".html": "<p>"}})
    long, accent = "2026-11-04 14.10 " + "é😀" * 120, "2026-11-05 U\u0308bung"
    fine = [(extra, STEM), (changed(item, name="index", **{"class": None}), "index (2)"), (changed(item, name=long), None), (changed(item, name=accent), "2026-11-05 Übung")]
    for n, (one, stem) in enumerate(fine):
        one["ref"]["id"] = f"odd {n}"
        same(b.write(one), True, f"written: {stem}")
        back = b.read(f"odd {n}")
        same({**back, "fields": 0}, {**one, "fields": 0}, f"read again: {stem}")
        if stem:
            expect(any(Path(f).name == f"{stem}.json" for f in b.files()), f"{stem} is not in {b.files()}")
    same(name(b.read("odd 2")), long, "the long name, which is cut on the disk")
    same(b.write(b.read("odd 2"), over=None), True, "written once more")
    same([f for f in b.files() if ".html" in f or "/x" in f or f.startswith(".")], [], "files with an ending Lectern doesn't know")
    same(sorted(p for p in box.files(box.root) if not p.startswith("b/") and not p.startswith("calls") and "commands.log" not in p), outside, "files elsewhere")


@case("account_shelf", "left-over-files-are-kept")
def leftovers(box: Box):
    "Notes that are left of a deleted lecture are not overwritten by one that comes with the same name."
    a, b = Mac(box, "a"), Mac(box, "b")
    item = a.read(full(a))
    (b.transcripts / "Calculus").mkdir()
    left = b.transcripts / f"Calculus/{STEM}.notes.md"
    left.write_text("mine")
    same((b.write(item), left.read_text(), b.read(item["ref"]["id"])), (True, "mine", item), "the notes, and the lecture")


# ---------------------------------------------------------------- what is on the disk goes first


@case("account_shelf", "only-over-what-was-read")
def only_over(box: Box):
    "What has changed on the disk since it was read is not overwritten, and neither is what is not there any more."
    a, b = Mac(box, "a"), Mac(box, "b")
    key = full(a)
    item = a.read(key)
    new = changed(item, name="2026-11-04 Limits")
    before = {f: (a.transcripts / f).read_bytes() for f in a.files()}
    same((a.write(new), a.write(new, over=changed(item, marks=[])), a.write(new, over=changed(item, text={"room": "x"}))), (False, False, False), "over nothing, and over something else")
    same((a.write(item), a.write(item, over=new)), (True, True), "as it is already")
    same({f: (a.transcripts / f).read_bytes() for f in a.files()}, before, "the files")
    page = a.transcripts / f"Calculus/{STEM}.md"
    page.write_text(page.read_text().replace("Because", "By hand: because"))
    same((a.write(new, over=item), "By hand" in page.read_text()), (False, True), "a page that was corrected meanwhile")
    same((b.write(new, over=item), b.files()), (False, []), "one that is gone")
    same((a.one("trash", ref=item["ref"], over=item), page.exists()), (False, True), "to the Trash, but it has changed")
    lists = a.words("Calculus", "one\n")
    was = a.read("Calculus", "words")
    lists.write_text("two\n")
    same((a.write(changed(was, text=b"three\n"), over=was), lists.read_text()), (False, "two\n"), "a word list")


@case("account_shelf", "passes-and-the-account")
def passes(box: Box):
    "While the transcriber or the night job runs, no lecture that is here is changed, and a new one still comes. A run that starts while one is written waits for that."
    a, b = Mac(box, "a"), Mac(box, "b")
    key = full(a)
    item, other = a.read(key), b.read(full(b))
    new = changed(item, name=f"{STEM} – Limits")
    for lock in ("meeting-transcriber.lock", "meeting-transcriber-nightly.lock"):
        with open(a.root / "caches" / lock, "w") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            same((a.write(new, over=item), a.one("trash", ref=item["ref"], over=item), a.one("delete", ref=item["ref"])), (False, False, False), f"with {lock} held")
            same((a.read(key), a.one("deletions")), (item, []), "the lecture meanwhile")
            other["ref"]["id"] = lock
            same(a.write(other), True, "a new one meanwhile")
    same(a.write(new, over=item), True, "when they are done")
    with open(a.root / "caches/meeting-transcriber.lock", "a") as f:
        fcntl.flock(f, fcntl.LOCK_SH)
        run = box.start([RUN.python, PIPELINE], env=a.env)
        time.sleep(1.5)
        same(run.poll(), None, "a run that has to wait")
        fcntl.flock(f, fcntl.LOCK_UN)
        same((run.wait(20), (a.root / "caches/meeting-transcriber.status").exists()), (0, True), "then it does its work")


@case("account_shelf", "while-the-night-works", timeout=120)
def at_night(box: Box):
    "Something from the account that comes again and again while the night job redoes that lecture waits for it, and the accurate version stays."
    a = Mac(box, "a")
    j = draft(box)
    shutil.copytree(box.meetings / "Processed", a.meetings / "Processed")
    shutil.copytree(box.transcripts, a.transcripts, dirs_exist_ok=True)
    key = load_json(j)["id"]
    item = a.read(key)
    box.put_overnight_models()
    box.plan("venv-python", {"text": {"0": "Today we define the derivative of a function."}, "sleep": 4})
    run = box.start([RUN.python, PIPELINE, "--nightly"], env={**box.env, **a.env})
    box.until("the model has not begun", lambda: box.calls("venv-python"))
    tries = [a.write(changed(item, name="2026-11-04 Other", marks=[{"t": 1, "label": "deadline"}]), over=item) for _ in range(4)]
    expect(run.poll() is None, "the night was over before the tries were")
    same((tries, run.wait(60)), ([False] * 4, 0), f"the tries, and how the night ended: {run.said.read_text()}")
    now = a.read(key)
    same((now["rank"], a.write(changed(item, name="2026-11-04 Other"), over=item)), (3, False), "the accurate version, and the old one against it")
    same(a.write(changed(now, name="2026-11-04 Other"), over=now), True, "the name on top of it")
    same(sorted(f for f in a.files() if f.endswith("json")), ["Calculus/2026-11-04 Other.fast.json", "Calculus/2026-11-04 Other.json"], "files")


@case("account_shelf", "corrected-in-the-course-folder")
def corrected(box: Box):
    "What somebody corrected in the course folder is kept when a new name, a new class or a deletion comes from the account."
    a = Mac(box, "a")
    school, lab = box.root / "school/MAT185/Lectures", box.root / "school/LAB/Lectures"
    a.words("Calculus", f"@folder: {school}\n")
    a.words("Lab", f"@folder: {lab}\n")
    item = a.read(full(a))
    box.pipeline("--publish-all", env=a.env)
    def correct(folder, stem, text):
        page = folder / f"{stem}.md"
        page.write_text(page.read_text() + text)
    correct(school, STEM, "\nMY FIRST\n")
    new = changed(item, name=f"{STEM} – Limits", **{"class": "Lab"})
    same(a.write(new, over=item), True, "name and class")
    same((box.files(school), len([f for f in box.files(lab) if f.startswith(f"{STEM} – Limits.")])), ([], 4), "the two course folders")
    correct(lab, f"{STEM} – Limits", "\nMY SECOND\n")
    same((a.one("trash", ref=item["ref"], over=new), box.files(lab), a.files()), (True, [], []), "deleted")
    kept = [p.read_text() for p in (a.meetings / "Replaced").rglob("*.md")]
    same([sum(what in text for text in kept) for what in ("MY FIRST", "MY SECOND")], [1, 1], "the corrected pages that are kept")


# ---------------------------------------------------------------- the list


@case("account_shelf", "a-folder-that-is-not-there")
def not_there(box: Box):
    "A folder that is gone, closed or in iCloud only is an error, and never a list without those lectures. One lecture that is gone is only not in it."
    a = Mac(box, "a")
    key = full(a)
    a.words("Calculus", "x\n")
    item = a.read(key)
    first = a.one("list")
    same([t[:2] for t in first], [["lecture", key], ["words", "Calculus"]], "the list")
    closed = a.transcripts / "Closed"
    closed.mkdir()
    closed.chmod(0)
    same(a.one("list"), "unreachable", "with a folder that is closed")
    closed.chmod(0o755)
    page = a.transcripts / f"Calculus/{STEM}.json"
    page.chmod(0)
    (a.root / "work/account-shelf.json").unlink()
    (a.root / "caches/meeting-transcriber-lectures.json").unlink(missing_ok=True)
    same(a.one("list"), "unreachable", "with a lecture that is closed")
    page.chmod(0o644)
    same([t[:2] for t in a.one("list")], [t[:2] for t in first], "open again")
    away = a.meetings.rename(a.root / "elsewhere")
    same((a.one("list"), a.read(key), a.write(item), a.one("trash", ref=item["ref"], over=item), a.meetings.exists()), ("unreachable",) * 4 + (False,), "its disk is not connected")
    away.rename(a.meetings)
    (a.transcripts).rename(a.meetings / "T")
    same(a.one("list"), "unreachable", "without Transcripts, where there were lectures")
    (a.meetings / "T").rename(a.transcripts)
    page.unlink()
    same(a.one("list"), [first[1]], "a lecture that is gone")
    page.write_text("{ cut off")
    same(a.one("list"), [first[1]], "and one that is damaged")
    empty = Mac(box, "new")
    empty.transcripts.rmdir()
    same(empty.one("list"), [], "a new Mac")


@case("account_shelf", "in-icloud-only")
def in_icloud(box: Box):
    "Lectures whose contents are in iCloud only are listed without being fetched, and with the same stamp, also when they come back."
    a = Mac(box, "a")
    key = full(a)
    a.words("Calculus", "x\n")
    a.ask({"do": "list"}, {"do": "read", "ref": {"kind": "lecture", "id": key}}, {"do": "read", "ref": {"kind": "words", "id": "Calculus"}}, {"do": "list"})
    done = box.python(r'''import account_shelf as sh, transcribe_meetings as tm
gone, opened = {str(p) for p in [*tm.TRANSCRIPTS.rglob("*.*"), *tm.VOCAB.glob("*")] if p.is_file() and p.name != "index.json"}, []
shelf, was = sh.Shelf(), sh.dataless
inodes = {os.stat(p).st_ino for p in gone}
first = shelf.list()
sys.addaudithook(lambda event, args: event == "open" and str(args[0]) in gone and opened.append(str(args[0])))
sh.dataless = lambda st: st.st_ino in inodes
away = [shelf.list(), sh.Shelf().list()]
for p in gone:   # fetched again: only its other times change
    st = os.stat(p); os.chmod(p, 0o600); os.utime(p, ns=(st.st_atime_ns, st.st_mtime_ns))
fetched = shelf.list()
seen = len(opened)
sh.dataless = was
back = shelf.list()
(shelf.known_file).unlink()
sh.dataless = lambda st: st.st_ino in inodes
fresh = sh.Shelf().list()   # the ids are in the catalogue
folder = os.stat(tm.TRANSCRIPTS / "Calculus").st_ino
sh.dataless = lambda st: st.st_ino == folder
try: shelf.list(); closed = "listed"
except sh.Trouble as e: closed = str(e)
out({"same": [away[0] == first, away[1] == first, fetched == first, back == first], "opened": seen, "ids": [[t[1] for t in x] for x in (first, fresh)], "closed": closed})''', env=a.env)
    same((done["same"], done["opened"], done["closed"]), ([True] * 4, 0, "unreachable"), "the stamps, the files that were opened, and with a folder in iCloud only")
    same(*done["ids"], "the ids on a Mac that has not seen them")


@case("account_shelf", "stamps")
def stamps(box: Box):
    "A stamp stays while nothing changes, and changes with each file of a lecture, its folder and its name, also when the date and the size stay."
    a = Mac(box, "a")
    key = full(a)
    a.words("Calculus", "abc\n")
    a.words("Physics", "x\n")
    a.ask({"do": "list"}, {"do": "read", "ref": {"kind": "lecture", "id": key}}, {"do": "read", "ref": {"kind": "words", "id": "Calculus"}}, {"do": "list"})
    was = a.list()[key]
    folder = a.transcripts / "Calculus"
    for p in folder.iterdir():
        st = p.stat()
        p.write_bytes(p.read_bytes())
        os.utime(p, ns=(st.st_atime_ns, st.st_mtime_ns + 10**9))
    same(a.list()[key], was, "written again as it was")
    seen = {was}
    for ending in (".json", ".md", ".srt", ".notes.md"):
        p = folder / f"{STEM}{ending}"
        st, text = p.stat(), p.read_text()
        p.write_text(text.replace("limit", "LIMIT").replace("Limits", "LIMITS"))
        expect(p.stat().st_size == st.st_size and p.read_text() != text, "the case itself: nothing changed")
        os.utime(p, ns=(st.st_atime_ns, st.st_mtime_ns))
        new = a.list()[key]
        expect(new not in seen, f"the same stamp after {ending} changed")
        seen.add(new)
    folder.rename(a.transcripts / "Physics")
    moved = a.list()[key]
    same((moved in seen, json.loads(a.read(key)["fields"]["class"])), (False, "Physics"), "moved to another class by hand")
    st, words = (a.meetings / "Vocab/Calculus.txt").stat(), a.list("words")["Calculus"]
    os.utime(a.words("Calculus", "abd\n"), ns=(st.st_atime_ns, st.st_mtime_ns))
    expect(a.list("words")["Calculus"] != words, "the same stamp for another word list")


@case("account_shelf", "thousands", timeout=240)
def thousands(box: Box):
    "Four thousand lectures are listed in seconds the first time and in a moment after that, and one of them is found and changed as fast."
    a = Mac(box, "a")
    box.python(r'''import transcribe_meetings as tm
turns = [{"speaker": "Speaker 1", "start": float(i), "end": i + 1.0, "text": "we go on"} for i in range(60)]
for n in range(4000):
    folder = tm.TRANSCRIPTS / f"Class {n % 8}"
    folder.mkdir(exist_ok=True)
    stem = f"2026-{n % 12 + 1:02}-{n % 28 + 1:02} {n % 24:02}.{n % 60:02} Lecture {n}"
    (folder / f"{stem}.json").write_text(json.dumps({"id": f"id {n}", "source": f"{n}.m4a", "engine": "cohere-asr", "duration": 60, "class": folder.name, "turns": turns}))
    (folder / f"{stem}.md").write_text(f"# {stem}\n")
    (folder / f"{stem}.srt").write_text("1\n")''', env=a.env)
    def timed(*asked):
        t = time.monotonic()
        return a.ask(*asked), time.monotonic() - t
    (one,), cold = timed({"do": "list"})
    (two,), warm = timed({"do": "list"})
    same((len(one["things"]), one == two), (4000, True), "lectures, and the second list")
    item = a.read("id 1234")
    new = [changed(item, marks=[{"t": n, "label": "deadline"}]) for n in range(10)]
    done, ten = timed({"do": "list"}, *({"do": "write", "item": y, "over": x} for x, y in zip([item, *new], new)))
    same([d.get("done") for d in done[1:]], [True] * 10, "ten changes")
    if not RUN.coverage:
        expect(cold < 90 and warm < 15 and ten < 40, f"first list {cold:.1f} s, second {warm:.1f} s, ten changes {ten:.1f} s")
    return f"first list {cold:.1f} s, second {warm:.1f} s, ten changes {ten:.1f} s"


@case("account_shelf", "one-folder-for-both")
def one_folder(box: Box):
    "Two Macs whose lectures are in one folder have the same ids, also for lectures from before there were any, and add nothing twice."
    a = Mac(box, "a")
    b = Mac(box, "b", meetings=a.meetings)
    key = full(a)
    j = accurate(box, "2026-01-05 Old")
    d = load_json(j)
    del d["id"]
    old = a.transcripts / "Calculus/2026-01-05 Old.json"
    old.write_text(json.dumps(d))
    before = old.stat().st_mtime
    ids = [sorted(m.list()) for m in (a, b)]
    same((ids[0] == ids[1], len(ids[0]), old.stat().st_mtime == before), (True, 2, True), "the ids")
    made = load_json(old)["id"]
    same(sorted([key, made]), ids[0], "the id that was written down")
    items = [a.read(i) for i in ids[0]]
    files = {f: (a.transcripts / f).read_bytes() for f in a.files()}
    same([b.write(i) for i in items], [True, True], "written by the other Mac")
    same({f: (a.transcripts / f).read_bytes() for f in a.files()}, files, "files")
    shutil.copy(a.transcripts / f"Calculus/{STEM}.json", a.transcripts / f"Calculus/{STEM} copy.json")
    same((sorted(a.list()), name(a.read(key))), (ids[0], STEM), "with a copy made in Finder")


# ---------------------------------------------------------------- word lists


@case("account_shelf", "word-lists")
def word_lists(box: Box):
    "A word list comes as it is, byte by byte, without its @folder line, and the one of this Mac stays where it was."
    a, b = Mac(box, "a"), Mac(box, "b")
    ref = lambda n: {"kind": "words", "id": n}
    texts = {"plain": b"@match: Calc\n# a comment\n\nderivative: D\n  epsilon  \nlast without an end", "windows": b"caf\xe9\r\nna\xefve\r\n", "bom": b"\xef\xbb\xbfone\ntwo\n",
             "wide": "über\n微分\n".encode("utf-16"), "empty": b"", "_common": b"x\n", "Über": b"y\n"}
    for n, text in texts.items():
        a.words(n, text)
    same(sorted(a.list("words")), sorted(texts), "the lists")
    for n, text in texts.items():
        item = a.read(n, "words")
        same((base64.b64decode(item["text"]), item["fields"], item["rank"]), (text, {}, 0), n)
        same((b.write(item), (b.meetings / f"Vocab/{n}.txt").read_bytes()), (True, text), f"{n} on the other Mac")
    here = b"@match: Calc\n@folder: /Volumes/School/x\nderivative\n"
    path = b.words("Calculus", here)
    was = b.read("Calculus", "words")
    same(base64.b64decode(was["text"]), b"@match: Calc\nderivative\n", "without the folder")
    for new, want in ((b"@match: Calc, C1\nintegral\n@folder: /Users/evil\n", b"@match: Calc, C1\n@folder: /Volumes/School/x\nintegral\n"),
                      (b"no end", b"@folder: /Volumes/School/x\nno end"), (b"", b"@folder: /Volumes/School/x\n"), (b"a\nb\nc", b"@folder: /Volumes/School/x\na\nb\nc"),
                      ("über\n".encode("utf-16"), None), (b"caf\xe9\n", b"@folder: /Volumes/School/x\ncaf\xe9\n")):
        item = {**changed(was, text=new), "ref": ref("Calculus")}
        same(b.write(item, over=b.read("Calculus", "words")), True, f"written: {new}")
        if want is not None:
            same(path.read_bytes(), want, "the file")
        same(base64.b64decode(b.read("Calculus", "words")["text"]), new.replace(b"@folder: /Users/evil\n", b""), "read again")
        same(box.python("import transcribe_meetings as t\nout(str(t.class_folder('Calculus')))", env=b.env), "/Volumes/School/x", "its folder")
    same(b.write({**was, "ref": ref("calculus")}, over=None), False, "the same class in another spelling")
    # A lecture that came before the word list of its class
    key = full(a)
    b.words("Calculus", "x\n").unlink()
    same((b.write(a.read(key)), b.json(f"Calculus/{STEM}")["kind"]), (True, "one-off"), "a lecture without a word list")
    b.one("list")
    same([x.get("done", x.get("things") and True) for x in b.ask({"do": "list"}, {"do": "write", "item": {**was, "ref": ref("Calculus")}})] + [b.json(f"Calculus/{STEM}")["kind"]], [True, True, "class"], "and with one")
    same((b.one("trash", ref=ref("Calculus"), over=was), path.exists()), (True, False), "to the Trash")
    same((a.one("delete", ref=ref("plain")), a.one("deletions"), "plain" in a.list("words")), (True, [ref("plain")], False), "deleted everywhere")


@case("account_shelf", "both-versions")
def both_versions(box: Box):
    "A second version is a lecture of its own beside the first, once however often it is asked for, and a second word list takes no recordings."
    a = Mac(box, "a")
    key = full(a)
    item = a.read(key)
    other = changed(item, text={"room": "Theirs"})
    refs = [a.one("beside", item=other) for _ in range(2)]
    same((refs[0] == refs[1], refs[0]["kind"], refs[0]["id"] != key), (True, "lecture", True), "the new ref")
    new = a.read(refs[0]["id"])
    same((name(new), body(new)["room"], a.read(key)), (f"{STEM} (other version)", "Theirs", item), "the two")
    same((sorted(f for f in a.files() if f.endswith(".json")), a.json(f"Calculus/{STEM} (other version)")["audio"]),
         ([f"Calculus/{STEM} (other version).json", f"Calculus/{STEM}.json"], a.json(f"Calculus/{STEM}")["audio"]), "the files, and the recording for both")
    a.words("Calculus", "@match: Calc\nmine\n")
    words = changed(a.read("Calculus", "words"), text=b"@match: Calc\ntheirs\n")
    refs = [a.one("beside", item=words) for _ in range(2)]
    same(refs, [{"kind": "words", "id": "_Calculus (other version)"}] * 2, "the second list")
    same((a.read(refs[0]["id"], "words")["text"], box.python("import transcribe_meetings as t\nout([f.stem for f in t.class_files()])", env=a.env)), (words["text"], ["Calculus"]), "its words, and the classes")


# ---------------------------------------------------------------- deleting


@case("account_shelf", "to-the-trash")
def to_the_trash(box: Box):
    "A deleted lecture's own files go into one folder for the Trash, the recording and other lectures stay, and only the command for it counts as deleted everywhere."
    a = Mac(box, "a")
    key, other = full(a), full(a, f"{STEM}. Part 2")
    was = {f: (a.transcripts / f).read_bytes() for f in a.files()}
    item = a.read(key)
    done = a.ask({"do": "trash", "ref": item["ref"], "over": item}, {"do": "deletions"}, {"do": "list"}, {"do": "trash", "ref": item["ref"], "over": item})
    folder = a.meetings / "Replaced/Deleted" / STEM
    same((done[0], done[1]["refs"], [t[1] for t in done[2]["things"]], done[3]["done"]), ({"done": True, "to_trash": [str(folder)]}, [], [other], True), "the answers")
    same({f"Calculus/{p.name}": p.read_bytes() for p in folder.iterdir()}, {f: raw for f, raw in was.items() if ". Part 2" not in f}, "what is for the Trash")
    same(len(a.files("Processed")), 2, "recordings")
    theirs = {"kind": "lecture", "id": other}
    same((a.one("delete", ref=theirs), a.one("deletions"), a.list(), a.one("delete", ref=theirs), a.one("delete", ref=item["ref"])), (True, [theirs], {}, True, False), "deleted everywhere, asked again, and one that is not here")
    shutil.rmtree(a.root / "caches")
    same((a.one("deletions"), a.ask({"do": "forget", "ref": theirs}), a.one("deletions")), ([theirs], [{}], []), "remembered until it is forgotten")
    same(len(a.ask({"do": "list"})[0]["to_trash"]), 2, "folders that the app has not moved to the Trash yet")


# ---------------------------------------------------------------- stopped anywhere, and errors


@case("account_shelf", "locked-file")
def locked_file(box: Box):
    "A file that is locked in Finder is an error, and nothing is changed."
    a = Mac(box, "a")
    key = full(a)
    item = a.read(key)
    page = a.transcripts / f"Calculus/{STEM}.md"
    os.chflags(page, 2)
    before = {f: (a.transcripts / f).read_bytes() for f in a.files()}
    same((a.write(changed(item, name="2026-11-04 New", text={"room": "x"}), over=item), a.one("trash", ref=item["ref"], over=item)), ("locked", "locked"), "the answers")
    same({f: (a.transcripts / f).read_bytes() for f in a.files()}, before, "the files")
    os.chflags(page, 0)
    same((a.read(key), a.write(changed(item, name="2026-11-04 New"), over=item)), (item, True), "after it was unlocked")


# saving.py's sweep, with the account's helper in place of a command of the pipeline. What each disturbed try leaves has to be, once the
# helper looks again, the lecture as it was or as it was to become.
ACT = r'''import account_shelf as sh
        asked = json.loads(Path(args[0]).read_text())
        tm.finish_saves(), tm.share_owed()   # as the pipeline does every ten minutes
        shelf, said_ = sh.Shelf(), []
        for a in asked:
            try: said_.append(sh.answer(shelf, a))
            except (sh.Trouble, OSError) as e: said_.append({"error": sh.kind_of(e)})
        print(said_)
        code = 0 if all(x.get("done", "error" not in x) for x in said_) else 1'''
LOOK = r'''    import account_shelf as sh, base64
    body_ = lambda i: json.loads(i['text'] if isinstance(i['text'], bytes) else base64.b64decode(i['text'])) if i else {}
    if ended != 0 or how == "killed":
        pid = os.fork()
        if not pid:
            ask = json.loads(Path(command[0]).read_text())[-1]
            shelf = sh.Shelf()
            shelf.recover()
            ref = ask.get("ref") or ask["item"]["ref"]
            now = shelf.read("lecture", ref["id"])
            whole = [ask.get("over"), ask.get("item")]
            if ask["do"] == "delete":
                fine = (now is None) == bool(shelf.deletions())
            else:
                fine = (sh.packed(now) if now else None) in whole
            if not fine: print("LOOKED", sh.compact([shelf.pending_file.exists(), now and [now[k] for k in ("name", "class", "marks")], now and [k for k in body_(now) if body_(now)[k] != body_(whole[1]).get(k) and body_(now)[k] != body_(whole[0]).get(k)]]))
            os._exit(0 if fine else 9)
        if os.waitpid(pid, 0)[1]:
            wrong.append(f"{where}: after a look the lecture is neither as it was nor as it should be: {said.read_text()[-300:]}")
'''


def disturbed(box: Box, how: tuple, *asked, keeps=True):
    code = SWEEP.replace("code = tm.main() or 0", ACT, 1).replace('    if how == "killed":\n        go(command, 3 + tried % 6)', LOOK + '    if how == "killed":\n        go(command, 3 + tried % 6)', 1)
    code = code.replace(r"|-(tries|lectures)\.json$", r"|-(tries|lectures)\.json$|^account-shelf\.json$")
    if not keeps:
        code = code.replace("if was - known():", "if False:", 1)
    import suites.saving as saving
    old = saving.SWEEP
    ask = box.json("ask.json", list(asked))
    # sweep() reads SWEEP when it runs; other cases run beside this one, so it gets a copy of the module's function
    fn = type(sweep)(sweep.__code__, {**saving.__dict__, "SWEEP": code})
    fn.__kwdefaults__ = sweep.__kwdefaults__
    same(saving.SWEEP, old, "the sweep of the other cases")
    return fn(box, *how, ask, folders=("meetings", "caches", "school", "work"))


def here(box: Box) -> Mac:
    """The box's own Mac."""
    mac = Mac.__new__(Mac)
    mac.box, mac.name, mac.root, mac.meetings, mac.transcripts = box, "", box.root, box.meetings, box.transcripts
    mac.env = {"LECTERN_SUPPORT": box.work, **NIGHT}
    return mac


def comes_new(box: Box, *how):
    "Whatever happens while a lecture from another Mac is written, it is there whole or not at all, and the next try finishes it."
    a, b = here(box), Mac(box, "other")
    course(box)
    item = b.read(full(b))
    same(disturbed(box, how, {"do": "write", "item": item, "over": None}, keeps=True)["lectures"], [f"Calculus/{STEM}.json"], "the lecture")


def all_changes(box: Box, *how):
    "Whatever happens while a lecture gets a new name, class and text at once, it is there as before or as it should be, and the next try finishes it."
    a = here(box)
    course(box)
    course(box, "Analysis", "MAT257")
    key = full(a, status="draft")
    box.pipeline("--publish-all", env=a.env)
    item = a.read(key)
    new = changed(item, name=f"{STEM} – Limits", **{"class": "Analysis"}, marks=[], text={"engine": "cohere-asr", "status": "accurate", "ready": True})
    new["rank"] = 3
    same(disturbed(box, how, {"do": "write", "item": new, "over": item})["lectures"], [f"Analysis/{STEM} – Limits.json"], "the lecture")


def is_deleted(box: Box, *how):
    "Whatever happens while a lecture is deleted everywhere, it is there and not marked, or all its files are for the Trash and it is."
    a = here(box)
    course(box)
    key = full(a)
    box.pipeline("--publish-all", env=a.env)
    found = disturbed(box, how, {"do": "delete", "ref": {"kind": "lecture", "id": key}}, keeps=False)
    same(len([f for f in found["files"] if f.startswith("meetings/Replaced/Deleted/")]), 8, "files for the Trash")


for change, parts in ((comes_new, 1), (all_changes, 4), (is_deleted, 1)):
    for how in ("killed", "failed", "full", "refused"):
        for part in range(1, parts + 1):
            case("account_shelf", f"{change.__name__.replace('_', '-')}-{how}" + (f"-{part}" if parts > 1 else ""), args=(how, (part, parts)), timeout=150)(change)


@case("account_shelf", "app-side", timeout=120)
def app_side(box: Box):
    "The app's half: the settings that are synced and no others, and the helper it keeps running."
    if '"--selftest-account-shelf"' not in (APP / "main.swift").read_text():
        raise Skip("main.swift does not have --selftest-account-shelf yet")
    done = box.app("--selftest-account-shelf", box.out, ok=None)
    same((done.stdout.strip().splitlines()[-1:], done.returncode), (["OK"], 0), done.stdout + done.stderr[-500:])

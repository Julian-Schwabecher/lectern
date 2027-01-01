#!/usr/bin/env python3
"""Lectures and word lists for the optional Lectern account: read for the sync, and written by it. See app/account_types.swift.

app/account_shelf.swift starts this once and asks it things: one JSON object per line on stdin, one back on stdout.
Everything goes through transcribe_meetings.py, so a lecture from another Mac is saved, renamed and filed as one of this Mac's.

What a lecture is on its way:
  fields  name (the file name without its ending), class, marks
  text    its JSON without those, without what follows from them, and without what is only true on this Mac, plus
          "account_files": {ending: text} with the Markdown, the subtitles and the notes. The marks are a field, so they are
          taken out of the first two, and put back in where lecture_files() has them
What is only true here stays in the JSON here: the path of the recording, the microphone, and "account":
  elsewhere   it was made on another Mac, which has the recording. No pass of this Mac takes it on
  class, class_here   the same for its class, on Windows
  name, here  another lecture had the name already, or Windows does not take it: what it is called everywhere else, and here
A class has one name on this machine too when Windows does not take its own: see class_here().
"""

from __future__ import annotations

import base64
import contextlib
import errno
import hashlib
import json
import math
import os
import re
import shutil
import sys
import time
import traceback
import uuid
from pathlib import Path
from typing import Iterator

sys.dont_write_bytecode = True   # before the next line, or Python would write into the app
import osdep
if __name__ == "__main__":
    osdep.begin()
import transcribe_meetings as tm
from runtime import app_support, fit_name

FORMAT = 1
FILES = "account_files"
MINE = "account"
# Not in the text: the path of the recording, which one of an iPhone it is (only the Mac that has it answers that iPhone), what is a field, and what follows from the name and the class.
NOT_TEXT = {"audio", "origin", MINE, "id", "title", "started_at", "kind", "class", "marks"}
TEXTS = (".md", ".srt", ".notes.md", ".otter.txt", ".import.txt", ".otter-summary.txt", ".import-summary.txt")
FAMILY = (".json", *TEXTS, ".fast.json", ".fast.md", ".fast.srt", ".slides.json", ".slides")
NAME = "\ue000name\ue000"   # stands for the lecture's name in its Markdown

HEAD = ("source", "duration", "engine", "asr_model", "class", "audio", "speakers", "id", "title", "started_at", "kind", "course", "room",
        "scheduled_start", "meeting", "schema_version", "status", "ready", "accurate_model", "model", "draft_turns_kept", "pipeline",
        "quality", "acoustics", "slides", "deck", "marks", "capture", "chapters")
TAIL = ("turns", "all_turns", "math_version")
TURN = ("speaker", "start", "end", "text", "words")
WORD = ("text", "start", "end", "guessed", "confidence")


class Trouble(Exception):
    """What the app is told: unreachable, busy, damaged, newer, full, locked or other."""


def dataless(st: os.stat_result) -> bool:
    return osdep.in_cloud_only(st)


def compact(value) -> str:
    return json.dumps(value, sort_keys=True, separators=(",", ":"))


_quoted = json.encoder.encode_basestring_ascii


def indented(value, line: str = "\n") -> str:
    """json.dumps(value, indent=2) for what json.loads() gives, in half the time: with an indent the Python that Lectern installs (3.12)
    does not use its fast encoder, and that was most of the time it took to save a lecture. 3.13 does, and is faster than this."""
    if sys.version_info >= (3, 13):
        return json.dumps(value, indent=2)
    kind = type(value)
    if kind is str:
        return _quoted(value)
    if kind is int or kind is float and math.isfinite(value):
        return repr(value)
    if not value or kind is not dict and kind is not list:
        return json.dumps(value)
    inner = line + "  "
    if kind is dict:
        return "{" + inner + ("," + inner).join([f"{_quoted(k)}: {indented(v, inner)}" for k, v in value.items()]) + line + "}"
    return "[" + inner + ("," + inner).join([indented(v, inner) for v in value]) + line + "]"


def in_order(d: dict, first: tuple, last: tuple = ()) -> dict:
    """The keys as the pipeline writes them, and those it doesn't know in between."""
    keys = [k for k in first if k in d] + [k for k in d if k not in first and k not in last] + [k for k in last if k in d]
    return {k: d[k] for k in keys}


# ---------------------------------------------------------------- what comes from another Mac


def good_name(name, longest: int = 1000) -> str:
    """A name that can only be a file or folder right where it is put. Anything else is not from Lectern."""
    if (not isinstance(name, str) or not name.strip() or name.startswith(".") or len(name) > longest
            or re.search(r"[/\x00-\x1f\x7f]", name) or name.lower().endswith((".fast", ".slides"))):
        raise Trouble("damaged")
    try:
        name.encode()
    except UnicodeEncodeError:
        raise Trouble("damaged") from None
    return tm.nfc(name)


def possible(name: str) -> str:
    """The name Lectern gives a file or folder here, when it is this elsewhere. On the Mac it is the same one."""
    if not osdep.WINDOWS_NAMES:
        return name
    name = osdep.possible_name(name)
    if name.startswith("."):   # what is left of "?.": Lectern does not look at such a file
        name = f"_{name}"
    return f"{name}_" if name.lower().endswith((".fast", ".slides")) else name


# {class here: class everywhere else}, for the few whose name Windows does not take. It is in the recordings folder, because it is about the
# folders in there: another PC with the same folder needs it, and so does this one after Lectern was removed and came back. Each lecture
# of such a class says it too (see Shelf.learn), for when the file is gone or has not arrived yet.
_classes: tuple[tuple | None, dict[str, str]] = (None, {})   # what stat() said of the file, and what was in it
_learn = None      # finds these names in the lectures. Asked once before a name is given, and again when the file is gone
_learned = False
LONGEST_CLASS = 100   # on Windows, where the whole path counts


def _classes_file() -> Path:
    return tm.MEETINGS_DIR / "account-classes.json"


def _class_names() -> dict[str, str]:
    global _classes, _learned
    path = _classes_file()
    try:
        st = path.stat()
        now = (st.st_size, st.st_mtime_ns, st.st_ino)
        if now != _classes[0]:
            kept = json.loads(path.read_text(encoding="utf-8"))
            _classes = now, {here: there for here, there in kept.items() if isinstance(there, str)}
    except (FileNotFoundError, ValueError, AttributeError):   # gone or damaged: the lectures know
        if _classes[0] is not None:
            _learned = False
        _classes = None, {}
    except OSError as e:   # going on would give these classes other names, here and elsewhere
        raise Trouble("unreachable") from e
    return _classes[1]


def _keep_classes(more: dict[str, str]) -> None:
    try:
        tm.save((_classes_file(), json.dumps({**_class_names(), **more}, indent=2)))
    except OSError as e:
        raise Trouble(kind_of(e)) from e


def class_there(name: str | None) -> str | None:
    """What a class of this machine is called on the others."""
    if not name or not osdep.WINDOWS_NAMES:
        return name
    want = tm.nfc(name).casefold()
    return next((there for here, there in _class_names().items() if here.casefold() == want), name)


def class_here(name: str | None, others: frozenset = frozenset()) -> str | None:
    """What a class of the others is called here. Two of theirs are never one here. `others`: names that are in use besides."""
    if not name or not osdep.WINDOWS_NAMES:
        return name
    global _learned
    known = _class_names()
    if _learn and not _learned:
        _learned = True
        try:
            _learn()
        except BaseException:
            _learned = False
            raise
        known = _class_names()
    for here, there in known.items():
        if there == name:
            return here
    fits = fit_name(possible(name), LONGEST_CLASS).rstrip(" .")
    taken = {here.casefold() for here in known}
    if fits == name and name.casefold() not in taken:
        return name
    taken |= others
    with contextlib.suppress(OSError):
        taken |= {tm.nfc(p.name).casefold() for p in tm.TRANSCRIPTS.iterdir() if p.is_dir()}
    with contextlib.suppress(OSError):
        taken |= {tm.nfc(p.name[:-len(".txt")]).casefold() for p in tm.VOCAB.glob("*.txt")}
    here, n = fits, 2
    while here.casefold() in taken:
        here, n = f"{fits} ({n})", n + 1
    _keep_classes({here: name})   # before anything is called so, or a power cut would make two of it
    return here


def classes_here(names: list) -> list[str]:
    """For the app, which keeps colours and icons by class. They can come before the first lecture of their class does."""
    def good(name) -> bool:
        try:
            return good_class(name) is not None
        except Trouble:
            return False
    plain = frozenset(n.casefold() for n in names if good(n) and possible(n) == n)
    return [class_here(n, plain) if good(n) else n for n in names]


def class_dir(name: str | None) -> Path:
    """The folder of a class, in whatever spelling the disk has it: Windows takes é as one letter and as two for different names."""
    if not name:
        return tm.TRANSCRIPTS
    folder = tm.TRANSCRIPTS / name
    if osdep.WINDOWS_NAMES and not folder.exists():
        with contextlib.suppress(OSError):
            return next((p for p in tm.TRANSCRIPTS.iterdir() if p.is_dir() and tm.nfc(p.name).casefold() == name.casefold()), folder)
    return folder


def good_class(name) -> str | None:
    if name is None:
        return None
    name = good_name(name)
    if name.lower() == "index.json" or fit_name(name, tm.MAX_NAME - len(".txt")) != name:
        raise Trouble("damaged")
    return name


def good_item(raw: dict) -> dict:
    """An item as the app sends it, checked and unpacked."""
    try:
        if raw["format"] > FORMAT:
            raise Trouble("newer")
        kind, key = raw["ref"]["kind"], raw["ref"]["id"]
        text = base64.b64decode(raw["text"], validate=True) if raw.get("text") is not None else None
        fields = {k: json.loads(v) for k, v in raw["fields"].items()}
        if not isinstance(key, str) or not key.strip() or len(key) > 200 or text is None:
            raise Trouble("damaged")
        if kind == "words":
            good_class(key)
            return {"kind": kind, "id": class_here(key), "text": text}
        if kind != "lecture":
            raise Trouble("damaged")
        body = json.loads(text)
        if not isinstance(body, dict) or not isinstance(body.get("turns"), list):
            raise Trouble("damaged")
        if isinstance(body.get("schema_version"), int) and body["schema_version"] > tm.SCHEMA_VERSION:
            raise Trouble("newer")
        if not all(isinstance(t, dict) for k in TAIL[:2] for t in body.get(k) or []):
            raise Trouble("damaged")
        tm.turns_from_json(body)
        files, marks = body.get(FILES) or {}, fields["marks"]
        for ending, said in files.items():
            said.encode("utf-8", "surrogateescape")
        for m in marks:
            if not math.isfinite(m["t"]) or not isinstance(m["label"], str):
                raise Trouble("damaged")
        return {"kind": kind, "id": key, "name": good_name(fields["name"]), "class": class_here(good_class(fields["class"])),
                "marks": marks, "text": text}
    except Trouble:
        raise
    except Exception:   # whatever is wrong with it
        raise Trouble("damaged") from None


def packed(item: dict, its_rank: int | None = None) -> dict:
    """The other way round: what the app reads as an AccountItem. `its_rank`: for who knows it, or the text is parsed for it."""
    fields = {k: compact(class_there(item[k]) if k == "class" else item[k]) for k in ("name", "class", "marks") if k in item}
    return {"format": FORMAT, "ref": sent_ref(item["kind"], item["id"]), "fields": fields,
            "text": base64.b64encode(item["text"]).decode(), "rank": rank(item) if its_rank is None else its_rank}


def sent_ref(kind: str, key: str) -> dict:
    return {"kind": kind, "id": class_there(key) if kind == "words" else key}


def own_ref(ref: dict) -> dict:
    """The other way round, for what the app asks about."""
    return {**ref, "id": class_here(ref["id"])} if ref.get("kind") == "words" else ref


def rank(item: dict) -> int:
    if item["kind"] != "lecture":
        return 0
    return rank_of(json.loads(item["text"]))


def rank_of(d: dict) -> int:
    if tm.is_accurate(d):
        return 3
    return 2 if d.get("status") == "draft-only" or not tm.is_draft(d) else 1


def alike(a: dict | None, b: dict | None) -> bool:
    return a == b or bool(a and b) and {**a, "text": 0} == {**b, "text": 0} and a["kind"] == "lecture" and json.loads(a["text"]) == json.loads(b["text"])


# ---------------------------------------------------------------- what leaves this Mac


def without_paths(value):
    """A path becomes the name at its end, and the home folder a ~. Lectern stores none but `audio`. Older files and other
    programs may."""
    if isinstance(value, str):
        if re.match(r"file://\S|~?/[^/\s]", value):
            return value.rstrip("/").rsplit("/", 1)[-1]
        if osdep.WINDOWS:
            if re.match(r"[A-Za-z]:[\\/]|\\\\[^\\\s]|~\\", value):
                return re.split(r"[\\/]", value.rstrip("\\/"))[-1]
            return re.sub(re.escape(str(Path.home())), "~", value, flags=re.I)
        return value.replace(str(Path.home()), "~")
    if isinstance(value, list):
        return [without_paths(v) for v in value]
    if isinstance(value, dict):
        return {without_paths(k): without_paths(v) for k, v in value.items()}
    return value


SPOKEN = {"speaker", "label", "text", "words", "was", "math", "math_spans"}


def shared(d: dict) -> dict:
    """The part of a transcript's JSON that is the same on every Mac."""
    out = {}
    for k, v in d.items():
        if k in NOT_TEXT or k == FILES:
            continue
        if k == "capture" and isinstance(v, dict):
            v = {x: y for x, y in v.items() if x != "input"}   # the microphone's name and serial number
        if k in ("turns", "all_turns") and isinstance(v, list):
            v = [{x: y if x in SPOKEN else without_paths(y) for x, y in t.items()} if isinstance(t, dict) else t for t in v]
        else:
            v = without_paths(v)
        out[without_paths(k)] = v
    return out


def renamed_text(text: str, old: str, new: str) -> str:
    """The places in a lecture's Markdown where Lectern writes its name: the title, and links to its own files."""
    first, line, rest = text.partition("\n")
    if first == f"# {old}":
        first = f"# {new}"
    return first + line + re.sub(rf"(?<=[`\[(/]){re.escape(old)}(?=(?:\.fast|\.notes)?\.md\b)", lambda _: new, rest)


def item_at(j: Path, key: str, d: dict, files: dict[str, bytes]) -> dict:
    said = {}
    for ending, raw in files.items():
        text = raw.decode("utf-8", "surrogateescape")
        if d.get("marks"):
            text = marked_markdown(text, [], []) if ending == ".md" else marked_subtitles(text, []) if ending == ".srt" else text
        said[ending] = renamed_text(text, j.stem, NAME) if ending.endswith(".md") else text
    mine = d.get(MINE) if isinstance(d.get(MINE), dict) else {}
    marks = [{k: without_paths(v) for k, v in m.items() if k != "turn"} for m in d.get("marks") or [] if isinstance(m, dict)]
    stem = tm.nfc(j.stem)
    cls = tm.draft_class(j, d)
    more = mine.get("files")
    return {"kind": "lecture", "id": key, "name": mine["name"] if mine.get("here") == stem and mine.get("name") else stem,
            "class": tm.nfc(cls) if cls else None, "marks": marks,
            "text": compact({**shared(d), FILES: {**(more if isinstance(more, dict) else {}), **said}}).encode()}


# ---------------------------------------------------------------- locks


@contextlib.contextmanager
def alone() -> Iterator[None]:
    """One shelf at a time, should there be two of these."""
    tm.CACHES.mkdir(parents=True, exist_ok=True)
    with open(tm.CACHES / "meeting-transcriber-account.lock", "a") as f:
        for _ in range(600):
            try:
                osdep.lock(f)
                break
            except OSError:
                time.sleep(0.1)
        else:
            raise Trouble("busy")
        yield


@contextlib.contextmanager
def passes_rest() -> Iterator[bool]:
    """Whether neither pass is at work, and then none starts until this is over: a pass reads a lecture long before it writes
    it. Held as a shared lock, which tells a pass that starts now to wait for it (take_lock in transcribe_meetings.py)."""
    with contextlib.ExitStack() as held:
        free = True
        for path in (tm.LOCK_PATH, tm.NIGHT_LOCK_PATH):
            path.parent.mkdir(parents=True, exist_ok=True)
            f = held.enter_context(open(path, "a"))
            try:
                osdep.lock_shared(f)
            except OSError:
                free = False
                break
        if free:   # nor does somebody correct a word or name a speaker meanwhile
            try:
                held.enter_context(tm.changing(5, must=True))
            except tm.Busy:
                free = False
        yield free


# ---------------------------------------------------------------- the shelf


def made_id(d: dict) -> str:
    """The id of a transcript from before they had one: the same on every Mac that has this transcript."""
    first = next((t for t in d.get("turns") or [] if isinstance(t, dict)), {})
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "lectern:" + compact([d.get("source"), d.get("duration"), first.get("start"), first.get("text")])))


def own_id(d: dict) -> str | None:
    key = d.get("id")
    return key if isinstance(key, str) and key.strip() and len(key) <= 200 else None


def label_of(d: dict) -> list | None:
    """[its class here, its class everywhere else], where Windows does not take the name of the class."""
    mine = d.get(MINE) if osdep.WINDOWS_NAMES and isinstance(d.get(MINE), dict) else {}
    return [mine["class_here"], mine["class"]] if all(isinstance(mine.get(k), str) for k in ("class_here", "class")) else None


def numbered(name: str) -> str:
    return re.sub(r" \(\d+\)$", "", name)


KNOWN = ("lectures", "words", "chosen")
ARRIVES = 3600   # so many seconds after a file came, the rest of its lecture may still be on its way from iCloud


class Shelf:
    def __init__(self) -> None:
        support = app_support()
        self.known_file = support / "account-shelf.json"
        self.deleted_file = support / "account-deletions.json"
        self.pending_file = support / "account-pending.json"
        self.deleted_folder = tm.REPLACED / "Deleted"
        self.where: dict[str, Path] = {}
        self.owes_index = self.known_changed = False
        global _learn
        _learn = self.lectures
        try:
            kept = json.loads(self.known_file.read_text())
            self.known = {k: dict(kept.get(k) or {}) if kept["version"] == 1 else {} for k in KNOWN}
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            self.known = {k: {} for k in KNOWN}

    # what is there

    def look(self) -> dict[str, dict[str, os.stat_result]]:
        """{folder: {file: stat}} of everything in Transcripts. One folder that can't be read is an error: what is in it would
        look as if it were gone."""
        found: dict[str, dict[str, os.stat_result]] = {}
        try:
            if not tm.TRANSCRIPTS.exists():
                os.scandir(tm.MEETINGS_DIR).close()
                if self.known["lectures"]:
                    raise Trouble("unreachable")
                return {}
            todo = [tm.TRANSCRIPTS]
            while todo:
                folder = todo.pop()
                if dataless(folder.stat()):
                    raise Trouble("unreachable")
                here = found[str(folder)] = {}
                with os.scandir(folder) as entries:
                    for e in entries:
                        if e.is_dir(follow_symlinks=False):
                            if not e.name.startswith(".") and not e.name.endswith(".slides"):
                                todo.append(folder / e.name)
                            continue
                        with contextlib.suppress(FileNotFoundError):   # deleted meanwhile
                            here[e.name] = osdep.stat_entry(e)
        except OSError as e:
            raise Trouble("unreachable") from e
        return found

    def mark(self, path: Path, st: os.stat_result, known: list | None) -> list:
        """[what stat() says, digest or None, a mark that stays while the contents do]. A date alone doesn't tell: save(), sync
        and people keep it. iCloud taking the contents away or bringing them back changes the rest of stat(), and is no change."""
        now = [st.st_size, st.st_mtime_ns, st.st_ctime_ns, st.st_ino, dataless(st)]
        if known and known[0] == now:
            return known
        self.known_changed = True
        if now[4]:   # nothing here may read it: that would download it
            if known and known[0][:2] == now[:2]:
                return [now, known[1], known[2]]
        elif known and known[1]:
            digest = tm.digest(path.read_bytes())
            return [now, digest, known[2] if digest == known[1] else digest]
        return [now, None, "-".join(map(str, now[:4]))]

    def catalogue(self) -> dict[str, str]:
        """{path in Transcripts: id} from index.json, for what is in iCloud only."""
        try:
            return {str(Path(e["json"])): e["id"] for e in json.loads((tm.TRANSCRIPTS / "index.json").read_text())["lectures"] if e.get("id")}
        except (OSError, ValueError, KeyError, TypeError):
            return {}

    def lectures(self) -> dict[str, tuple[Path, str]]:
        """{id: (its .json, stamp)}. Reads only what this Mac has not seen yet or what has changed."""
        entries, catalogue, seen, nameless = {}, None, self.known["lectures"], []
        silent = []   # of a class with another name here, and don't say so
        for folder, files in self.look().items():
            away = {n[1:-len(".icloud")] for n in files if n.startswith(".") and n.endswith(".icloud")}   # older macOS
            names = [n for n in {*files, *away} if n.endswith(".json") and not n.startswith(".") and not n.endswith((".fast.json", ".slides.json"))]
            for name in names:
                j = Path(folder) / name
                rel, st = str(j.relative_to(tm.TRANSCRIPTS)), files.get(name)
                if rel == "index.json":
                    continue
                known = seen.get(rel) or {"files": {}}
                if st is None or dataless(st):
                    key, said, label = known.get("id"), known.get("class"), known.get("label")
                    if not key:
                        catalogue = self.catalogue() if catalogue is None else catalogue
                        key = catalogue.get(rel)
                    if not key and st is None:
                        raise Trouble("unreachable")
                else:
                    key = None
                if not key:
                    head = tm.lecture_head(j)
                    if head is None:
                        with contextlib.suppress(FileNotFoundError):
                            try:
                                j.read_bytes()
                            except FileNotFoundError:
                                raise
                            except OSError as e:
                                raise Trouble("unreachable") from e
                        continue   # another program's file, or a damaged one
                    key, said, label = own_id(head), head.get("class"), label_of(head)
                    if not key:
                        key = known.get("id") or made_id(tm.read_lecture(j) or {})
                        nameless.append((j, key))
                marks = {}
                for ending in (".json", *TEXTS):
                    n = j.stem + ending
                    if n in files:
                        try:
                            marks[ending] = self.mark(j.with_name(n), files[n], known["files"].get(ending))
                        except FileNotFoundError:
                            continue
                        except OSError as e:
                            raise Trouble("unreachable") from e
                    elif n in away:
                        marks[ending] = known["files"].get(ending) or [None, None, "away"]
                entries[rel] = {"id": key, "class": said, "files": marks, **({"label": label} if label else {})}
        if entries != seen:
            self.known["lectures"], self.known_changed = entries, True
        if osdep.WINDOWS_NAMES:
            silent = self.learn(entries)
        out: dict[str, tuple[Path, str]] = {}
        with_id: dict[str, list[str]] = {}
        for rel in sorted(entries, key=lambda r: (len(r), r)):
            with_id.setdefault(entries[rel]["id"], []).append(rel)
        for key, rels in with_id.items():
            rel = self.pick(key, rels, seen)
            if rel is None:
                continue
            e = entries[rel]
            j = tm.TRANSCRIPTS / rel
            cls = tm.draft_class(j, {"class": e["class"]})
            out[key] = (j, tm.digest(compact([rel, cls, {k: m[2] for k, m in e["files"].items()}]).encode()))
        self.where = {key: j for key, (j, _) in out.items()}
        if nameless:
            self.give_ids(nameless)
        if silent:
            self.label(silent)
        return out

    def learn(self, entries: dict) -> list[Path]:
        """The names of classes that the lectures say and the file does not. Returns the lectures that should say it and don't."""
        known, new, silent = {here.casefold(): there for here, there in _class_names().items()}, {}, []
        ours = []
        for rel, e in entries.items():
            cls = tm.nfc(tm.draft_class(tm.TRANSCRIPTS / rel, {"class": e["class"]}) or "")
            ours.append((rel, e, cls))
            label = e.get("label")   # one that was moved to another class since still names the old one
            if label and cls and label[0].casefold() == cls.casefold() and cls.casefold() not in known:
                known[cls.casefold()] = new[cls] = label[1]
        if new:
            _keep_classes(new)
        for rel, e, cls in ours:
            if cls.casefold() in known and e.get("label") != [cls, known[cls.casefold()]] and not self.in_cloud(rel):
                silent.append(tm.TRANSCRIPTS / rel)
        return silent

    @staticmethod
    def label(lectures: list[Path]) -> None:
        """Such as one that was recorded here. Nothing of this leaves the PC."""
        with passes_rest() as free:
            for j in lectures if free else []:
                d = tm.read_lecture(j)
                cls = tm.nfc(tm.draft_class(j, d) or "") if d is not None else ""
                if class_there(cls) != cls:
                    mine = d.get(MINE) if isinstance(d.get(MINE), dict) else {}
                    with contextlib.suppress(OSError):
                        tm.write_json(j, in_order({**d, MINE: {**mine, "class": class_there(cls), "class_here": cls}}, HEAD, TAIL), dated=j)

    def pick(self, key: str, rels: list[str], seen: dict) -> str | None:
        """Which of the files with this id is the lecture: Duplicate in Finder makes two, and so can a slow iCloud. It stays the
        same one, whatever it is called. None: that one is gone, and what is left may be an old copy, which must not replace the
        lecture on the other Macs."""
        was, chosen = self.known["chosen"].get(key), None
        if was and was["at"] in rels:
            chosen = was["at"]
        else:
            # It was renamed. Or it was never read here
            new = [r for r in rels if (seen.get(r) or {}).get("id") != key] if was and was["text"] else rels
            may = new or [r for r in rels if self.text_at(r, key, Path(was["at"]).stem) == was["text"]
                          or not self.in_cloud(r) and self.worth(r)[0] > was["rank"]]
            best = min(may, key=lambda r: (-self.worth(r)[0], self.worth(r)[1], -self.date(r), len(r), r), default=None)
            if best is None or was and was["text"] and len(rels) > 1 and self.worth(best)[0] < was["rank"]:
                return None
            chosen = best
        mark = (self.known["lectures"][chosen]["files"].get(".json") or [None, None, None])[2]
        if not was or was["at"] != chosen or was["mark"] != mark:
            self.chose(key, tm.TRANSCRIPTS / chosen, self.worth(chosen)[0], mark)
        return chosen

    def chose(self, key: str, j: Path, rank: int, mark: str | None = None, text: str | None = None) -> None:
        self.where[key] = j
        text = text or (self.known["chosen"].get(key) or {}).get("text")
        self.known["chosen"][key] = {"at": str(j.relative_to(tm.TRANSCRIPTS)), "mark": mark, "rank": rank, "text": text}
        self.known_changed = True

    def in_cloud(self, rel: str) -> bool:
        """Its contents are not on this Mac, and reading them would download it."""
        st = (self.known["lectures"][rel]["files"].get(".json") or [None])[0]
        return not st or bool(st[4])

    def worth(self, rel: str) -> tuple[int, bool]:
        """(its rank, whether it came from another Mac)"""
        head = None if self.in_cloud(rel) else tm.lecture_head(tm.TRANSCRIPTS / rel)
        return (rank_of(head), tm.made_elsewhere(head)) if head else (3, False)

    def date(self, rel: str) -> int:
        st = (self.known["lectures"][rel]["files"].get(".json") or [None])[0]
        return st[1] if st else 0

    @staticmethod
    def text_mark(item: dict, old: str | None = None) -> str:
        """A digest of the text. `old`: a name that the pages may still have in them, as in a copy made by Finder."""
        d = json.loads(item["text"])
        if old and isinstance(d.get(FILES), dict):
            d[FILES] = {k: renamed_text(v, old, NAME) if k.endswith(".md") else v for k, v in d[FILES].items()}
        return tm.digest(compact(d).encode())

    def text_at(self, rel: str, key: str, old: str) -> str | None:
        if self.in_cloud(rel):
            return None
        try:
            return self.text_mark(self.read_at(tm.TRANSCRIPTS / rel, key)[0], old)
        except (Trouble, OSError):
            return None

    def others(self, key: str, j: Path | None) -> list[str]:
        """The other files with the id of this lecture, as they are now."""
        self.lectures()
        return [r for r, e in self.known["lectures"].items() if e["id"] == key and tm.TRANSCRIPTS / r != j]

    def is_there(self, item: dict, others: list[str]) -> bool:
        """Whether one of these is the item already: iCloud was faster. Then that is the lecture from now on."""
        for rel in others:
            with contextlib.suppress(Trouble, OSError):
                j = tm.TRANSCRIPTS / rel
                if not self.in_cloud(rel) and alike(self.read_at(j, item["id"])[0], item):
                    self.chose(item["id"], j, rank(item), text=self.text_mark(item))
                    return True
        return False

    @staticmethod
    def came_just_now(p: Path) -> bool:
        try:
            return time.time() - p.stat().st_ctime < ARRIVES
        except OSError:
            return False

    def arriving(self, item: dict) -> bool:
        """Files of this name without their .json, which came a moment ago: iCloud is still bringing the lecture itself."""
        folder = class_dir(item["class"])
        stem = self.short(item["name"], folder)
        parts = [folder / f"{stem}{ending}" for ending in (".md", ".srt")]   # each lecture has these. Notes can be all that is left of one
        return not (folder / f"{stem}.json").exists() and any(self.came_just_now(p) for p in parts)

    def give_ids(self, lectures: list[tuple[Path, str]]) -> None:
        """Written down, or the accurate pass would make up another one."""
        with passes_rest() as free:
            for j, key in lectures if free else []:
                d = tm.read_lecture(j)
                if d is not None and not own_id(d):
                    with contextlib.suppress(OSError):
                        tm.write_json(j, {**d, "id": key}, dated=j)

    def lists(self) -> dict[str, tuple[Path, str]]:
        """{class: (its word list, stamp)}."""
        out, seen, marks = {}, self.known["words"], {}
        try:
            with os.scandir(tm.VOCAB) as entries:
                files = [(e.name, osdep.stat_entry(e)) for e in entries if e.is_file()]
        except FileNotFoundError:
            files = []
        except OSError as e:
            raise Trouble("unreachable") from e
        for name, st in files:
            if name.startswith(".") and name.endswith(".txt.icloud") and name[1:-len(".icloud")] in seen:
                name = name[1:-len(".icloud")]
                marks[name] = seen[name]
            elif name.endswith(".txt") and not name.startswith("."):
                try:
                    marks[name] = self.mark(tm.VOCAB / name, st, seen.get(name))
                except OSError as e:
                    raise Trouble("unreachable") from e
            else:
                continue
            out[tm.nfc(name[:-len(".txt")])] = (tm.VOCAB / name, tm.digest(marks[name][2].encode()))
        if marks != seen:
            self.known["words"], self.known_changed = marks, True
        return out

    def list(self) -> list:
        if not tm.MEETINGS_DIR.is_dir():
            raise Trouble("unreachable")
        self.recover()
        found = [["lecture", key, stamp] for key, (_, stamp) in self.lectures().items()]
        found += [["words", key, stamp] for key, (_, stamp) in self.lists().items()]
        self.remember()
        return found

    def remember(self) -> None:
        if self.known_changed:
            tm._write_cache_json(self.known_file, {"version": 1, **self.known})
            self.known_changed = False

    def find(self, key: str) -> Path | None:
        """The .json of this lecture."""
        j = self.where.get(key)
        # Without reading it again, if it has not changed since. What is done with it then begins with reading all of it: see read_at().
        if j and (head := tm.lecture_head(j)) and own_id(head) == key:
            return j
        if j and (d := tm.read_lecture(j)) and (own_id(d) or made_id(d)) == key:
            return j
        return self.lectures().get(key, (None, ""))[0]

    # reading

    def read_at(self, j: Path, key: str) -> tuple[dict, dict]:
        """A lecture as it goes to other Macs, and its JSON as it is here. All its files from one moment."""
        for _ in range(40):
            paths = {ending: j.with_name(j.stem + ending) for ending in (".json", *TEXTS)}
            def looks() -> dict:
                out = {}
                for ending, p in paths.items():
                    with contextlib.suppress(FileNotFoundError):
                        st = p.stat()
                        out[ending] = (st.st_size, st.st_mtime_ns, st.st_ino)
                return out
            try:
                before = looks()
                raw = {ending: paths[ending].read_bytes() for ending in before}
                d = json.loads(raw.pop(".json"))
            except (FileNotFoundError, KeyError):
                raise Trouble("busy") from None
            except (ValueError, RecursionError):
                raise Trouble("damaged") from None
            if looks() == before and not tm.being_saved(j):
                break
            time.sleep(0.05)
        else:
            raise Trouble("busy")
        if not isinstance(d, dict) or not isinstance(d.get("turns"), list):
            raise Trouble("damaged")
        entry = self.known["lectures"].get(str(j.relative_to(tm.TRANSCRIPTS)))
        for ending, text in {**raw, ".json": None}.items() if entry else []:   # so that iCloud can take it away and bring it back
            m = entry["files"].get(ending)
            with contextlib.suppress(OSError):
                st = paths[ending].stat()
                if m and not m[1] and m[0] and m[0][:2] == [st.st_size, st.st_mtime_ns]:
                    m[1], self.known_changed = tm.digest(text if text is not None else paths[ending].read_bytes()), True
        try:
            item = item_at(j, key, d, raw)
            c = self.known["chosen"].get(key)
            if c and tm.TRANSCRIPTS / c["at"] == j and c["text"] != (text := tm.digest(item["text"])):   # as text_mark(), for a text that compact() has just made
                c["text"], self.known_changed = text, True
            return item, d
        except (TypeError, ValueError, AttributeError, KeyError):   # not as Lectern writes it
            raise Trouble("damaged") from None

    def read(self, kind: str, key: str) -> dict | None:
        return self.ranked(kind, key)[0]

    def ranked(self, kind: str, key: str) -> tuple[dict | None, int]:
        """What read() gives, and its rank."""
        if kind == "words":
            path = self.list_file(key)
            return self.words_at(path, key)[0] if path else None, 0
        j = self.find(key)
        if j is None:
            return None, 0
        item, d = self.read_at(j, key)
        return item, rank_of(shared(d))

    # writing

    def write(self, item: dict, over: dict | None) -> bool:
        with alone():
            self.recover()
            if item["kind"] == "words":
                return self.write_words(item, over)
            j = self.find(item["id"])
            if j is None:
                if over is not None:
                    return False
                others = self.others(item["id"], None)
                if self.is_there(item, others):
                    return True
                if any(self.in_cloud(r) and self.came_just_now(tm.TRANSCRIPTS / r) for r in others) or self.arriving(item):
                    return False
                self.create(item)
                return True
            if alike(self.read_at(j, item["id"])[0], item):
                return True
            with passes_rest() as free:
                if not free or over is None:
                    return False
                now, d = self.read_at(j, item["id"])
                if not alike(now, over):
                    return False
                if now["name"] != item["name"] or now["class"] != item["class"]:
                    others = self.others(item["id"], j)   # iCloud may have brought it under its new name, and not taken the old one away yet
                    if self.is_there(item, others):
                        return True
                    if any(self.came_just_now(tm.TRANSCRIPTS / r) for r in others):
                        return False
                    # More than one save: see recover()
                    tm.save((self.pending_file, json.dumps({"item": packed(item), "over": packed(over)})))
                self.change(j, d, now, item)
                self.pending_file.unlink(missing_ok=True)
                return True

    def recover(self) -> None:
        """Finish what was stopped halfway: one save, or a change that takes several, as with a new name and a new text."""
        tm.finish_saves()
        if not self.pending_file.exists():
            return
        try:
            kept = json.loads(self.pending_file.read_text())
            item, over = good_item(kept["item"]), good_item(kept["over"])
            with passes_rest() as free:
                if not free:
                    return
                j = self.find(item["id"])
                now, d = self.read_at(j, item["id"]) if j else (None, None)
                started = j and all(now[k] in (item[k], over[k]) for k in ("class", "marks", "text")) and (
                    now["name"] in (item["name"], over["name"])
                    or numbered(now["name"]) in {numbered(self.short(item["name"], f)) for f in (j.parent, class_dir(item["class"]))})
                if started and not alike(now, over):   # also when it is the item: a copy may still have to go
                    self.change(j, d, now, item, named=now["name"] != over["name"])
        except OSError as e:   # no room, say: the next time
            tm.log(f"account: could not finish a change yet: {e}")
            return
        except (Trouble, ValueError, KeyError, TypeError) as e:
            tm.log(f"account: gave up a change that was stopped: {e}")
        self.pending_file.unlink(missing_ok=True)

    @staticmethod
    def short(name: str, folder: Path) -> str:
        if osdep.WINDOWS_NAMES:
            return possible(fit_name(possible(name), tm.longest_stem(folder) - 1).rstrip(" ."))
        return fit_name(name, tm.LONGEST_STEM)

    def free_stem(self, folder: Path, name: str, but: Path | None = None) -> str:
        """This name, or one with a number where anything in the folder has it, also what is left of a deleted lecture."""
        try:
            taken = {tm.nfc(n).lower().lstrip(".") for n in os.listdir(folder)}
        except FileNotFoundError:
            taken = set()
        if but and but.parent == folder:
            taken -= {tm.nfc(f"{but.stem}{ending}").lower() for ending in FAMILY}
        name = self.short(name, folder)
        stem, n = name, 2
        while f"{stem.lower()}.json" == "index.json" and folder == tm.TRANSCRIPTS or any(
                f"{stem.lower()}{ending}" in taken or f"{stem.lower()}{ending}.icloud" in taken for ending in FAMILY) or self.another(folder, stem, but):
            stem, n = f"{name} ({n})", n + 1
        return stem

    @staticmethod
    def another(folder: Path, stem: str, but: Path | None) -> bool:
        """Whether Windows finds a file under this name although none is called so: LIMITS~1.JSON is the short name of another."""
        if not osdep.WINDOWS_NAMES or "~" not in stem:
            return False
        mine = {tm.nfc(f"{but.stem}{ending}").lower() for ending in FAMILY} if but and but.parent == folder else set()
        return any(f"{stem}{ending}".lower() not in mine and os.path.lexists(folder / f"{stem}{ending}") for ending in FAMILY)

    def built(self, item: dict, j: Path, old: dict | None, audio: str | None = None) -> tuple[dict, dict[str, bytes]]:
        """The JSON and the other files of this item as the lecture j. What only this Mac knows is kept from `old`."""
        body = json.loads(item["text"])
        files = body.pop(FILES, None) or {}
        was = shared(old) if old else {}
        data = {k: old[k] if old and k in old and was.get(k) == v else v for k, v in body.items() if k not in NOT_TEXT}
        # By its folder, or by its JSON: a class that an unplugged course folder still holds back stays as it is (adopt)
        data["class"] = old["class"] if old and "class" in old and tm.draft_class(j, old) == item["class"] else item["class"]
        data.update(tm.identity_fields(j.stem, item["class"], {"id": item["id"]}))
        data["audio"] = old.get("audio") if old else audio
        if old and "origin" in old:
            data["origin"] = old["origin"]
        turns = tm.turns_from_json(data)
        for t in [*data["turns"], *(data.get("all_turns") or [])]:
            if isinstance(t.get("words"), list):
                t["words"] = [in_order(w, WORD) if isinstance(w, dict) else w for w in t["words"]]
        for k in TAIL[:2]:
            if data.get(k):
                data[k] = [in_order(t, TURN) for t in data[k]]
        if item["marks"]:
            data["marks"] = []
            for m in item["marks"]:
                turn = tm.mark_turn(m["t"], turns)
                data["marks"].append({**in_order(m, ("t", "label")), **({} if turn is None else {"turn": turn})})
        mine = dict(old.get(MINE) or {}) if old and isinstance(old.get(MINE), dict) else {} if old else {"elsewhere": True}
        for k in ("name", "here", "files"):
            mine.pop(k, None)
        if osdep.WINDOWS_NAMES:
            for k in ("class", "class_here"):
                mine.pop(k, None)
            if (there := class_there(item["class"])) != item["class"]:
                mine.update({"class": there, "class_here": tm.nfc(item["class"])})
        stem = tm.nfc(j.stem)
        if stem != item["name"]:
            mine.update(name=item["name"], here=stem)
        if more := {k: v for k, v in files.items() if k not in TEXTS}:   # from a newer Lectern
            mine["files"] = more
        if mine:
            data[MINE] = mine
        said = {k: renamed_text(v, NAME, j.stem) if k.endswith(".md") else v for k, v in files.items() if k in TEXTS}
        if item["marks"]:   # but only where item_at() can take them out again, or this Mac would seem to have changed the text
            if ".md" in said and marked_markdown(new := marked_markdown(said[".md"], item["marks"], turns), [], []) == said[".md"]:
                said[".md"] = new
            if ".srt" in said and marked_subtitles(new := marked_subtitles(said[".srt"], item["marks"]), []) == said[".srt"]:
                said[".srt"] = new
        return in_order(data, HEAD, TAIL), {k: v.encode("utf-8", "surrogateescape") for k, v in said.items()}

    def create(self, item: dict, audio: str | None = None) -> Path:
        folder = class_dir(item["class"])
        os.scandir(tm.MEETINGS_DIR).close()   # or its disk is gone, and this would make a folder in its place
        with tm.naming():
            j = folder / f"{self.free_stem(folder, item['name'])}.json"
            data, files = self.built(item, j, None, audio)
            cls = None if data.get("alternate_of") else item["class"]
            tm.save(*((j.with_name(j.stem + ending), text) for ending, text in files.items()), *tm.owe_copy(j, cls), (j, indented(data)))
        self.chose(item["id"], j, rank(item), text=self.text_mark(item))
        self.owes_index = True
        tm.share(j, cls)
        return j

    def change(self, j: Path, d: dict, now: dict, item: dict, named: bool = False) -> None:
        """Make this lecture the item, by the pipeline's own steps: its name, its class, then the rest in one save."""
        self.owes_index = True
        self.pay(j)   # from a run that was stopped
        moves = now["class"] != item["class"]
        folder = j.parent if not moves else class_dir(item["class"])
        if now["name"] != item["name"] and not named or moves:
            want = item["name"] if now["name"] != item["name"] and not named else j.stem
            stem = self.free_stem(folder, want, but=j)
            if moves and stem != tm.nfc(j.stem):   # free in both
                while (other := self.free_stem(j.parent, stem, but=j)) != stem:
                    stem = self.free_stem(folder, other, but=j)
            if stem != tm.nfc(j.stem):
                j = tm.rename_lecture(j, stem)
                self.chose(item["id"], j, rank_of(d))
        if moves:
            if not self.pay(j) and (course := tm.class_folder(d.get("class"))) and course.is_dir():
                raise PermissionError(errno.EACCES, "its copies in the course folder can't be changed", str(course))
            if folder != j.parent:
                folder.mkdir(parents=True, exist_ok=True)
                family = [ending for ending in FAMILY if ending != ".json" and os.path.lexists(j.with_name(j.stem + ending))]
                tm.save(*((folder / (j.stem + ending), j.with_name(j.stem + ending)) for ending in [*family, ".json"]))
                j = folder / j.name
                self.chose(item["id"], j, rank_of(d))
        d = json.loads(j.read_text())
        if moves or tm.nfc(str(d.get("class") or "")) != (item["class"] or ""):   # or a run was stopped right here
            tm.adopt(j, d, to=item["class"])
            d = json.loads(j.read_text())
            was = tm.class_folder(d.get("class"))
            if tm.being_saved(j) or tm.nfc(str(d.get("class") or "")) != (item["class"] or "") and (not was or was.is_dir()):   # adopt() has logged why
                raise PermissionError(errno.EACCES, "it can't be given its class", str(j))
        data, files = self.built(item, j, d)
        steps, rel = [], j.parent.relative_to(tm.TRANSCRIPTS)
        better = tm.is_draft(d) and tm.is_accurate(data)
        if better:   # the draft is kept beside it, as finish() does
            steps += [(p.with_name(f"{j.stem}.fast{ending}"), p.read_bytes(), p) for ending in (".md", ".srt") if (p := j.with_name(j.stem + ending)).exists()]
            steps.append((j.with_name(f"{j.stem}.fast.json"), indented(tm.stamped(d, "draft")), j))
        if tm.is_accurate(d) and not tm.is_accurate(data):   # hardly meant: the better one can be had back
            steps += [(tm.unique_dest(tm.REPLACED / "account" / rel, p.name), p.read_bytes())
                      for ending in (".json", ".md", ".srt") if (ending == ".json" or ending in files) and (p := j.with_name(j.stem + ending)).exists()]
        for ending in TEXTS:
            p = j.with_name(j.stem + ending)
            if ending in files:
                if not p.exists() or p.read_bytes() != files[ending]:
                    steps.append((p, files[ending]))
            elif p.exists():
                steps.append((tm.unique_dest(tm.REPLACED / "account" / rel, p.name), p))
        if not steps and data == d:
            return
        cls = None if data.get("alternate_of") else item["class"]
        dated = [] if better else [j]   # study notes newer than the transcript stay current
        tm.save(*steps, *tm.owe_copy(j, cls), (j, indented(data), *dated))
        self.chose(item["id"], j, rank(item), text=self.text_mark(item))
        tm.share(j, cls)

    @staticmethod
    def pay(j: Path) -> bool:
        """Make the copy this lecture's course folder still waits for. The note of it also says what the copies were called, and is
        for this file only: after a move nobody would find those."""
        tm.finish_saves()   # a copy that was stopped halfway, before what it is about goes elsewhere
        if tm.owed_copy(j).exists() and (d := tm.read_lecture(j)):
            return tm.share(j, tm.copied_for(j, d))
        return True

    def beside(self, item: dict) -> tuple[str, str]:
        """The other version as a thing of its own. Its id follows from what is in it, so that asking twice, or two Macs that keep
        the same version, make one."""
        with alone():
            self.recover()
            what = tm.digest(compact(packed(item)).encode())
            if item["kind"] == "words":   # with a _ it is no class: with two lists for one class nothing would be sorted into it
                name = f"_{fit_name(class_there(item['id']).lstrip('_'), 200)} (other version)"
                name = class_here(name)
                n, free = 2, name
                while (path := self.list_file(free)) and self.words_at(path, free)[0]["text"] != item["text"]:
                    free, n = f"{name} ({n})", n + 1
                if not path:
                    tm.save((tm.VOCAB / f"{free}.txt", without_folder(item["text"])))
                return "words", free
            key = str(uuid.uuid5(uuid.NAMESPACE_URL, f"lectern:{what}"))
            if self.find(key) is None:
                j = self.find(item["id"])
                d = tm.read_lecture(j) if j else None
                same = d and d.get("audio") and d.get("source") == json.loads(item["text"]).get("source")
                name = f"{fit_name(item['name'], tm.LONGEST_STEM - len(' (other version)'))} (other version)"
                self.create({**item, "id": key, "name": name}, d["audio"] if same else None)
            return "lecture", key

    # word lists

    def list_file(self, name: str) -> Path | None:
        """The word list of this class, in whatever spelling the disk has it."""
        want = tm.nfc(name).casefold()
        found = {tm.nfc(p.name[:-len(".txt")]): p for p in tm.VOCAB.glob("*.txt") if not p.name.startswith(".")} if tm.VOCAB.is_dir() else {}
        return found.get(tm.nfc(name)) or next((p for n, p in sorted(found.items()) if n.casefold() == want), None)

    def words_at(self, path: Path, key: str) -> tuple[dict, bytes]:
        raw = path.read_bytes()
        m = self.known["words"].get(path.name)
        if m and not m[1]:
            m[1], self.known_changed = tm.digest(raw), True
        return {"kind": "words", "id": key, "text": without_folder(raw)}, raw

    def write_words(self, item: dict, over: dict | None) -> bool:
        path = self.list_file(item["id"])
        text = without_folder(item["text"])
        if path is None:
            if over is not None:
                return False
            os.scandir(tm.MEETINGS_DIR).close()
            tm.save((tm.VOCAB / f"{tm.nfc(item['id'])}.txt", text))
        else:
            now, raw = self.words_at(path, item["id"])
            if now["text"] == text:
                return True
            if not alike(now, over):
                return False
            tm.save((path, with_folder(text, raw)))
        self.right_kinds(tm.nfc(item["id"]))
        return True

    def right_kinds(self, cls: str) -> None:
        """A class has a word list now, or it says @noclass: its lectures that were here first say what kind they are."""
        kind = tm.lecture_kind(cls)
        with passes_rest() as free:
            for rel, e in list(self.known["lectures"].items()) if free else []:
                j = tm.TRANSCRIPTS / rel
                if e["class"] and tm.nfc(str(e["class"])) == cls and not (j.exists() and dataless(j.stat())) and (
                        head := tm.lecture_head(j)) and head.get("kind", kind) != kind and (d := tm.read_lecture(j)):
                    with contextlib.suppress(OSError):
                        tm.save(*tm.owe_copy(j, tm.copied_for(j, d)), (j, json.dumps({**d, "kind": kind}, indent=2), j))
                        tm.share(j, tm.copied_for(j, d))

    # deleting

    def trash(self, kind: str, key: str, over: dict | None, everywhere: bool = False, at: str | None = None) -> bool:
        """Put the thing's files in a folder of their own in Replaced/Deleted, which the app moves to the Trash. The recording stays
        in Processed: it can't be made again, no server has it, and the person who deleted the lecture may have been on a Mac
        that never had it. `at`: the file that the person chose. If another one has the same id, only this one goes, and
        nothing is deleted on other Macs."""
        with alone():
            self.recover()
            path = self.list_file(key) if kind == "words" else self.find(key)
            if at and kind == "lecture":
                files = [tm.TRANSCRIPTS / r for r in self.others(key, None)]
                path = next((p for p in files if p.exists() and os.path.samefile(p, at)), None) if os.path.exists(at) else None
                if path is None:
                    return False
                noted = len(files) == 1
            else:
                noted = everywhere
            if path is None:
                return not everywhere or {"kind": kind, "id": key} in self.deletions()
            with passes_rest() as free:
                if not free:
                    return False
                now, d = self.words_at(path, key) if kind == "words" else self.read_at(path, key)
                if not everywhere and not alike(now, over):
                    return False
                name = path.stem
                if osdep.WINDOWS_NAMES:   # the path gets longer by the folder. Its files need room for "Course folder", and that of slides for its pictures
                    room = osdep.PATH_LIMIT - len(os.path.abspath(self.deleted_folder)) - len(name) - 40
                    name = fit_name(name, max(12, room)).rstrip(" .") or "_"
                folder = self.deleted_folder / name
                n = 2
                while any(p.is_file() for p in folder.rglob("*")):   # an empty one is from a run that was stopped
                    folder, n = self.deleted_folder / f"{name} ({n})", n + 1
                folder.mkdir(parents=True, exist_ok=True)
                steps, gone = [(folder / path.name, path)], []
                if kind == "lecture":
                    steps += [(folder / p.name, p) for ending in FAMILY[1:] if os.path.lexists(p := path.with_name(path.stem + ending))]
                    course = tm.class_folder(tm.copied_for(path, d))
                    copies = [p for ending in tm.PUBLISH_EXTS if (p := course / (path.stem + ending)).exists()] if course else []
                    if copies:
                        (folder / "Course folder").mkdir(exist_ok=True)
                        steps += [(folder / "Course folder" / p.name, p.read_bytes(), p) for p in copies]
                        gone += [(p, None) for p in (*copies, tm.made_copies(course, path.stem))]
                    gone += [(p, None) for p in (tm.owed_copy(path), tm.owed_name(path))]
                if noted:   # in the same save, so that one never happens without the other
                    steps.append((self.deleted_file, compact([*self.deletions(), {"kind": kind, "id": key}])))
                tm.save(*steps, *gone)
                if self.where.get(key) == path:
                    self.where.pop(key)
                self.owes_index = True
                return True

    def deletions(self) -> list[dict]:
        try:
            return [{"kind": r["kind"], "id": r["id"]} for r in json.loads(self.deleted_file.read_text())]
        except FileNotFoundError:
            return []

    def forget(self, ref: dict) -> None:
        with alone():
            left = [r for r in self.deletions() if r != {"kind": ref["kind"], "id": ref["id"]}]
            tm.save((self.deleted_file, compact(left)))

    def to_trash(self) -> list[str]:
        """The folders of deleted things that are whole, for the app to move to the Trash. One that a crash left is among them."""
        out = []
        with contextlib.suppress(OSError):
            plans = [p.read_text() for p in tm.SAVES.iterdir()] if tm.SAVES.is_dir() else []
            for p in sorted(self.deleted_folder.iterdir()) if self.deleted_folder.is_dir() else []:
                if p.is_dir() and not any(json.dumps(f"{p}{os.sep}")[:-1] in plan for plan in plans):
                    if any(f.is_file() for f in p.rglob("*")):
                        out.append(str(p))
                    else:
                        shutil.rmtree(p)
        return out

    def rest(self) -> None:
        """Between two questions, when there is time."""
        self.remember()
        if self.owes_index:
            self.owes_index = False
            tm.write_index()


# ---------------------------------------------------------------- texts


def list_lines(raw: bytes) -> tuple[list[str], str]:
    """The lines of a word list with their ends, and how to write them again byte by byte."""
    for how in ("utf-16",) if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else ("utf-8", "latin-1"):
        with contextlib.suppress(UnicodeDecodeError):
            how = {b"\xff\xfe": "utf-16-le", b"\xfe\xff": "utf-16-be"}[raw[:2]] if how == "utf-16" else how
            return raw.decode(how).splitlines(keepends=True), how
    raise Trouble("damaged")


def names_folder(line: str) -> bool:
    return re.match(r"[\s\ufeff#]*@(folder|sources)\s*:", line, re.I) is not None   # also one that was switched off with a #


def without_folder(raw: bytes) -> bytes:
    """A word list without the lines that name a folder of this Mac, and otherwise untouched."""
    lines, how = list_lines(raw)
    if not any(map(names_folder, lines)):
        return raw
    bom = "\ufeff" if lines[0].startswith("\ufeff") and names_folder(lines[0]) else ""
    return (bom + "".join(line for line in lines if not names_folder(line))).encode(how)


def with_folder(text: bytes, was: bytes) -> bytes:
    """The new text with this Mac's own @folder and @sources lines where they were."""
    old, _ = list_lines(was)
    mine = [i for i, line in enumerate(old) if names_folder(line)]
    if not mine:
        return text
    lines, how = list_lines(text)
    at = min(mine[0], len(lines))
    folder = [old[i].lstrip("\ufeff").rstrip("\r\n") + "\n" for i in mine]
    if at == len(lines) and lines and not lines[-1].endswith(("\n", "\r")):   # it must stay the last one, or it would get an end
        at -= 1
    if at == 0 and lines and lines[0].startswith("\ufeff"):
        lines[0], folder[0] = lines[0][1:], "\ufeff" + folder[0]
    new = "".join(lines[:at] + folder + lines[at:])
    try:
        return new.encode(how)
    except UnicodeEncodeError:   # an old text in another encoding, and a folder it has no letters for
        return new.encode()


_MARK_LINE = re.compile(r"\*\*Mark\*\* \[")


def marked_markdown(md: str, marks: list[dict], turns: list[tm.Turn]) -> str:
    """A transcript's Markdown with these marks in place of those it has, where lecture_files() puts them."""
    out, skip = [], False
    for line in md.split("\n"):
        if skip and not line:
            skip = False
            continue
        skip = bool(_MARK_LINE.match(line))
        if not skip:
            out.append(line)
    at = [i for i, line in enumerate(out) if tm._TURN_LINE.match(line)]
    if len(at) != len(turns):   # somebody joined two, say: then they all go to the end
        at, turns = [], []
    before, after, end = {}, {}, []
    n = 0
    for m in marks:
        while n < len(turns) and m["t"] > turns[n].end and m["t"] >= turns[n].start:
            n += 1
        where = end if n == len(turns) else (before if m["t"] < turns[n].start else after).setdefault(at[n], [])
        where += [f"**Mark** [{tm.hms(m['t'])}]: {m['label']}", ""]
    for i in reversed(at):
        out[i + 2:i + 2] = after.get(i, [])
        first = i
        while first >= 2 and out[first - 1] == "" and tm._SLIDE_LINE.match(out[first - 2]):
            first -= 2
        out[first:first] = before.get(i, [])
    return "\n".join(out + end)


def marked_subtitles(srt: str, marks: list[dict]) -> str:
    """The same for the subtitles, numbered again."""
    cues = [c.split("\n", 2) for c in re.split(r"\n\n+", srt.strip("\n")) if c]
    kept = [(c[1], c[2]) for c in cues if len(c) == 3 and not c[2].startswith("Mark: ")]
    if not marks and not any(c[2:] and c[2].startswith("Mark: ") for c in cues):
        return srt
    kept += [(f"{tm.srt_time(m['t'])} --> {tm.srt_time(m['t'] + 1)}", f"Mark: {m['label']}") for m in marks]
    kept.sort(key=lambda c: (c[0].split(" --> ")[0], c[1].startswith("Mark: "), c[0]))
    return "\n".join(line for n, (when, said) in enumerate(kept, 1) for line in (str(n), when, said, ""))


# ---------------------------------------------------------------- the app's questions


def answer(shelf: Shelf, asked: dict) -> dict:
    do, ref = asked["do"], own_ref(asked.get("ref") or {})
    over = good_item(asked["over"]) if asked.get("over") else None
    if do == "list":
        return {"things": [[kind, sent_ref(kind, key)["id"], stamp] for kind, key, stamp in shelf.list()], "to_trash": shelf.to_trash()}
    if do == "read":
        item, its_rank = shelf.ranked(ref["kind"], ref["id"])
        return {"item": packed(item, its_rank) if item else None}
    if do == "write":
        return {"done": shelf.write(good_item(asked["item"]), over)}
    if do == "beside":
        kind, key = shelf.beside(good_item(asked["item"]))
        return {"ref": sent_ref(kind, key)}
    if do == "trash":
        return {"done": over is not None and shelf.trash(ref["kind"], ref["id"], over), "to_trash": shelf.to_trash()}
    if do == "delete":
        return {"done": shelf.trash(ref["kind"], ref["id"], None, everywhere=True, at=asked.get("path")), "to_trash": shelf.to_trash()}
    if do == "classes":
        return {"names": classes_here(asked["names"])}
    if do == "deletions":
        shelf.recover()
        return {"refs": [sent_ref(r["kind"], r["id"]) for r in shelf.deletions()]}
    if do == "forget":
        shelf.forget(ref)
        return {}
    raise Trouble("other")


def kind_of(e: BaseException) -> str:
    if isinstance(e, Trouble):
        return str(e)
    if isinstance(e, OSError):
        if e.errno in (errno.ENOSPC, errno.EDQUOT) or getattr(e, "winerror", None) in (39, 112):   # ERROR_HANDLE_DISK_FULL, ERROR_DISK_FULL
            return "full"
        if osdep.WINDOWS and getattr(e, "winerror", None) in (32, 33):   # another program has it open
            return "busy"
        if isinstance(e, PermissionError) and tm.MEETINGS_DIR.is_dir() and not tm.away():
            return "locked"
        return "unreachable"
    return "other"


def serve() -> int:
    """Until stdin is closed. What is printed on the way goes to stderr, which the app sends to the log."""
    sys.stdout.flush()
    out = os.fdopen(os.dup(1), "w", newline="\n")
    os.dup2(2, 1)
    shelf, buffer = Shelf(), bytearray()
    looked = 0
    while True:
        end = buffer.find(b"\n", looked)
        if end < 0:
            looked = len(buffer)
            if not osdep.readable(0, 1):
                shelf.rest()
                osdep.readable(0)
            more = os.read(0, 1 << 20)
            if not more:
                shelf.rest()
                return 0
            buffer += more
            continue
        line, looked = bytes(buffer[:end]), 0
        del buffer[:end + 1]
        said: dict = {"n": None}
        try:
            asked = json.loads(line)
            said["n"] = asked.get("n")
            said.update(answer(shelf, asked))
        except Exception as e:
            said["error"] = kind_of(e)
            if not isinstance(e, Trouble):
                tm.log(f"account: {type(e).__name__} in {traceback.extract_tb(e.__traceback__)[-1].name}: {e}")
        print(json.dumps(said), file=out, flush=True)


if __name__ == "__main__":
    sys.exit(serve() if sys.argv[1:] == ["--serve"] else "account_shelf.py is started by Lectern")

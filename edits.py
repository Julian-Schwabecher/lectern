"""What somebody changes in a transcript in Lectern: the changes to its JSON and its Markdown, and how they get onto another
version of the lecture. No file is read or written here; edit_lecture() and finish() in transcribe_meetings.py do that.

An edit is kept in the lecture's JSON, in the turns it is about, so it goes wherever that file goes:
  "speaker": "Alex", "label": "Speaker 2"   a renamed speaker, and what Lectern itself calls that voice
  "unplaced_edits": [...]                   what could not be put on the newer version without guessing
An edit never adds, removes or moves a turn: chapters, slides and marks count them."""
from __future__ import annotations

import re
from bisect import bisect_left
from difflib import SequenceMatcher
from itertools import accumulate

import corrections

NAME_LENGTH = 80


class Refused(Exception):
    """An edit that is not made. The text is for the person who asked for it."""


def hms(t: float) -> str:
    t = int(t)
    h, m, s = t // 3600, t // 60 % 60, t % 60
    return f"{h}:{m:02d}:{s:02d}" if h else f"{m:02d}:{s:02d}"


def own_label(turn: dict) -> str:
    """What Lectern calls the voice of this turn, whatever name somebody gave it."""
    return turn.get("label") or turn["speaker"]


def is_edited(data: dict) -> bool:
    """Whether somebody changed this transcript in Lectern."""
    return bool(data.get("unplaced_edits")) or any(
        "label" in t or "was" in t for key in ("turns", "all_turns") for t in data.get(key) or [])


# ---------------------------------------------------------------- speakers


def speaker_order(label: str) -> tuple[int, int]:
    """Instructor first, then Student N / Speaker N by number."""
    last = label.split()[-1] if label.split() else ""
    return (0 if label == "Instructor" else 1, int(last) if last.isdecimal() else 0)


def speakers_of(turns: list[dict]) -> list[str]:
    """The names in these turns, in the order of Lectern's own labels. Two voices with one name count once."""
    first: dict[str, tuple[int, int]] = {}
    for t in turns:
        order = speaker_order(own_label(t))
        first[t["speaker"]] = min(first.get(t["speaker"], order), order)
    return sorted(first, key=first.get)


def clean_name(raw: object) -> str:
    """A name as it is saved. An empty one means Lectern's own label again."""
    name = " ".join(str(raw or "").replace("*", " ").split())
    if len(name) > NAME_LENGTH:
        raise Refused(f"That name is too long. {NAME_LENGTH} letters is the most.")
    if name.lower() == "mark":   # "**Mark** [12:34]: …" is a mark made while recording, for Lectern and for other tools
        raise Refused("Lectern uses “Mark” for the marks you make while recording. Add a last name or an initial.")
    return name


def call(turns: list[dict], label: str, name: str) -> None:
    """Give one voice a name, or its own label back."""
    for t in turns:
        if own_label(t) == label:
            t["speaker"] = name or label
            t.pop("label", None)
            if t["speaker"] != label:
                t["label"] = label


def voices_behind(data: dict) -> dict[str, str]:
    """The label in all_turns for each label in turns. Students are numbered again once those who ask nothing are left
    out, so "Student 1" can be "Student 3" there. What is shown was cut from the turn that was said at that time."""
    every, found = data.get("all_turns") or [], {}
    votes: dict[str, dict[str, float]] = {}
    for t in data["turns"]:
        around = [a for a in every if a["start"] - 0.01 <= t["start"] and t["end"] <= a["end"] + 0.01]
        same = [a for a in around if t["text"] in a["text"]] or around
        # Two people can talk at once: the turn that fits the closest is the one.
        for a in sorted(same, key=lambda a: a["end"] - a["start"])[:1]:
            tally = votes.setdefault(own_label(t), {})
            tally[own_label(a)] = tally.get(own_label(a), 0) + t["end"] - t["start"] + 0.001
    for label, tally in votes.items():
        found[label] = max(tally, key=tally.get)
    return found


def name_speaker(data: dict, edit: dict) -> None:
    """{"turn": 3, "name": "Alex"}: every turn of that voice gets the name. With "all", so does every other voice that
    has the same name now: the diarizer can hear one person as two."""
    name, turn = clean_name(edit.get("name")), data["turns"][edit["turn"]]
    labels = {own_label(turn)}
    if edit.get("all"):
        labels |= {own_label(t) for t in data["turns"] if t["speaker"] == turn["speaker"]}
    behind = voices_behind(data) if data.get("all_turns") else {}
    for label in labels:
        call(data["turns"], label, name)
        if label in behind:
            call(data["all_turns"], behind[label], name)
    waits = [e for e in data.get("unplaced_edits") or [] if not (e.get("do") == "name" and e.get("name") == name)]
    set_unplaced(data, waits)


def set_unplaced(data: dict, waits: list[dict]) -> None:
    data.pop("unplaced_edits", None)
    if waits:
        data["unplaced_edits"] = waits


def forget_unplaced(data: dict, edit: dict) -> None:
    """{"do": "forget", "kind": "name"}: the person has seen which edits of that kind could not be placed."""
    set_unplaced(data, [e for e in data.get("unplaced_edits") or [] if e.get("do") != edit.get("kind")])


SAME_VOICE = 0.8   # a voice gets a name when at least this much of what it says was said under that name before
HEARD_BEFORE = 0.5   # and when at least this much of it was heard before at all
EDGE = 1.0   # seconds by which a turn can begin or end elsewhere in another version


def carry_names(old: dict, new: dict) -> None:
    """Give the speakers of `new`, another version of the lecture, the names they have in `old`. Speakers are found
    by when they talk, never by their number, which can be another in each version. One that was split in two gets the
    name twice. Where the speech of two people became one voice, or a voice was hardly there before, nobody gets the
    name: it goes to unplaced_edits, with the times at which that person talked."""
    for key in ("turns", "all_turns"):
        for t in new.get(key) or []:
            t["speaker"] = own_label(t)
            t.pop("label", None)
    waits = [e for e in old.get("unplaced_edits") or [] if e.get("do") == "name"]
    rest = [e for e in new.get("unplaced_edits") or [] if e.get("do") != "name"]
    set_unplaced(new, rest)
    waiting = [(a, b, e["name"]) for e in waits for a, b in e["spans"]]
    was: list[tuple[float, float, str | None]] = list(waiting)   # who talked when, by the name somebody gave them
    for t in old.get("all_turns") or old["turns"]:
        if "label" in t:
            was.append((t["start"], t["end"], t["speaker"]))
            continue
        at = t["start"]   # a voice that was two people: the time of the one whose name waits is not the other's
        for a, b, _ in sorted(w for w in waiting if w[0] < t["end"] and w[1] > t["start"]):
            if a > at:
                was.append((at, a, None))
            at = max(at, b)
        if at < t["end"] or at == t["start"]:
            was.append((at, t["end"], None))
    was.sort(key=lambda row: row[:2])
    if not any(name for _, _, name in was):
        return
    ends = list(accumulate((end for _, end, _ in was), max))
    said: dict[str, float] = {}
    heard: dict[str, float] = {}
    under: dict[str, dict[str | None, float]] = {}
    for t in new.get("all_turns") or new["turns"]:
        label, length = own_label(t), max(t["end"] - t["start"], 0.01)
        tally, then = under.setdefault(label, {}), []
        for i in range(bisect_left(ends, t["start"]), len(was)):
            start, end, name = was[i]
            if start >= t["end"]:
                break
            both = min(t["end"], end) - max(t["start"], start)
            if both > 0:
                then.append((both * both / (end - start), start, end, name))
        # A question asked while the lecturer talks lies inside both turns. It was the one that is as short: where two
        # talked at once, the time counts for the turn that fits this one best, and only for that one.
        free, pieces = [(t["start"], t["end"])], []
        for _, start, end, name in sorted(then, key=lambda row: -row[0]):
            for a, b in free:
                if (both := min(b, end) - max(a, start)) > 0:
                    moved = start < t["start"] or end > t["end"]   # that turn goes on outside this one
                    pieces.append((name, both, moved and both <= EDGE))
                    heard[label] = heard.get(label, 0) + both
            free = [piece for a, b in free for piece in ((a, min(b, start)), (max(a, end), b)) if piece[1] > piece[0]]
        # A short question that begins a little earlier now has a bit of the lecturer's turn. That says nothing about who asks.
        edges = sum(both for _, both, edge in pieces if edge)
        for name, both, edge in pieces:
            if not edge or edges >= sum(b for _, b, _ in pieces) / 2:
                tally[name] = tally.get(name, 0) + both
        said[label] = said.get(label, 0) + length
    behind, given = voices_behind(new) if new.get("all_turns") else {}, set()
    for label, tally in under.items():
        name = max(tally, key=tally.get, default=None)
        if not name or tally[name] < SAME_VOICE * sum(tally.values()) or heard.get(label, 0) < HEARD_BEFORE * said[label]:
            continue
        given.add(name)
        if new.get("all_turns"):
            call(new["all_turns"], label, name)
            for shown in [s for s, b in behind.items() if b == label]:
                call(new["turns"], shown, name)
        else:
            call(new["turns"], label, name)
    lost = [{"do": "name", "name": name, "spans": [[start, end] for start, end, n in was if n == name]}
            for name in dict.fromkeys(n for _, _, n in was if n and n not in given)]
    set_unplaced(new, rest + lost)


# ---------------------------------------------------------------- every kind of edit

# What changes the JSON for each kind: f(data, edit). It may raise Refused, and then nothing is saved.
EDITS = {"name": name_speaker, "text": corrections.correct_text, "forget": forget_unplaced}
# For a kind where a newer version came while somebody was typing: f(data, edit) puts the edit there, or returns False.
PLACE = {"text": corrections.place_text}
# What takes the edits of one version of a lecture to another: f(old, new) changes new. Each cares for its own kind only.
CARRY = [carry_names, corrections.carry_text]


def is_as_seen(data: dict, edit: dict) -> bool:
    """Whether the turn an edit is about is still what the person saw. It is too where the edit is made already."""
    n, seen = edit.get("turn"), edit.get("seen") or {}
    if edit.get("do") == "forget":
        return True
    if not isinstance(n, int) or not 0 <= n < len(data["turns"]):
        return False
    t = data["turns"][n]
    return (seen.get("start") == t["start"] and seen.get("speaker") in (t["speaker"], own_label(t))
            and seen.get("text") in (t["text"], t["text"].strip()) or (
                edit.get("do") == "text" and seen.get("start") == t["start"] and edit.get("text") == t["text"]))


def make_edit(data: dict, edit: dict) -> bool:
    """Change `data` as asked. False: the transcript is no longer what the person saw, and nothing was changed."""
    change = EDITS.get(edit.get("do"))
    if not change:
        raise Refused(f"This version of Lectern can't do that ({edit.get('do')}).")
    if is_as_seen(data, edit):
        change(data, edit)
    elif not (edit.get("do") in PLACE and PLACE[edit["do"]](data, edit)):
        return False
    data["speakers"] = speakers_of(data["turns"])
    return True


def carry_edits(old: dict, new: dict) -> None:
    """Put what somebody changed in `old` on `new`, another version of the same lecture."""
    for carry in CARRY:
        carry(old, new)
    new["speakers"] = speakers_of(new["turns"])


# ---------------------------------------------------------------- the Markdown

_WRITTEN = re.compile(r"^\*\*(.+?)\*\* \[([\d:]+)\]: (.*)$")   # a turn or a mark
SPEAKERS_LINE = "- Speakers ({}) — click a name in Lectern to change it:"


def speaker_lines(turns: list[dict]) -> list[str]:
    """Who speaks, for the top of the page: how long each talks, and what they say first."""
    out = []
    for s in speakers_of(turns):
        theirs = [t for t in turns if t["speaker"] == s]
        first = theirs[0]["text"]
        first = first if len(first) <= 80 else first[:77] + "…"
        out.append(f"  - **{s}** ({hms(sum(t['end'] - t['start'] for t in theirs))} talking) — first said: “{first}”")
    return out


def patch_markdown(md: str, before: dict, after: dict) -> tuple[str, bool]:
    """The page with the edits that lead from `before` to `after`, line by line: what somebody wrote in it by hand stays.
    So does a name somebody changed in one line only. A name put on every line of a speaker by find and replace is that
    speaker's, and changes. Also whether words changed by hand had to go, because the edit is about the same turn."""
    lines, was, now, lost = md.split("\n"), before["turns"], after["turns"], False
    body = lines.index("---") + 1 if "---" in lines else 0
    marks = {(hms(m["t"]), m["label"]) for m in before.get("marks") or []}
    written = [(i, m) for i, m in ((i, _WRITTEN.match(lines[i])) for i in range(body, len(lines)))
               if m and not (m[1] == "Mark" and (m[2], m[3]) in marks)]
    stamps, times = [m[2] for _, m in written], [hms(t["start"]) for t in was]
    pairs = [(written[a + k], b + k) for a, b, size in SequenceMatcher(None, stamps, times, autojunk=False).get_matching_blocks()
             for k in range(size)]
    by_hand: dict[str, set[str]] = {}
    for (_, m), n in pairs:
        by_hand.setdefault(own_label(was[n]), set()).add(m[1])
    for (i, m), n in pairs:
        name, text, b, a = m[1], m[3], was[n], now[n]
        if b["speaker"] != a["speaker"] and (name == b["speaker"] or len(by_hand[own_label(b)]) == 1):
            name = a["speaker"]
        if b["text"] != a["text"]:
            lost = lost or text not in (b["text"], a["text"])
            text = a["text"]
        lines[i] = f"**{name}** [{m[2]}]: {text}"
    at = next((i for i in range(body) if lines[i].startswith("- Speakers (")), None)
    if at is not None:
        end = at + 1
        while end < body and lines[end].startswith("  - **"):
            end += 1
        if sorted(lines[at + 1:end]) == sorted(speaker_lines(was)):
            lines[at:end] = [SPEAKERS_LINE.format(len(speakers_of(now))), *speaker_lines(now)]
        else:   # changed by hand: only the names
            names = {b["speaker"]: a["speaker"] for b, a in zip(was, now)}
            for i in range(at + 1, end):
                lines[i] = re.sub(r"^  - \*\*(.+?)\*\*", lambda m: f"  - **{names.get(m[1], m[1])}**", lines[i], count=1)
    return "\n".join(lines), lost

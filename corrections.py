"""A paragraph somebody corrected: its new word times, and its place in another version of the lecture.

Nothing here reads or writes a file. A transcript is the dict in its JSON, and is changed where it stands.
A corrected turn carries `was`: the text and the words as Lectern had them. What was corrected is the difference
between the two, word by word.

- correct_text(): a paragraph gets the text somebody typed, in `turns` and in `all_turns`.
- carry_text(): the corrections of one version are put on another one, which the accurate pass has just written, say.
  Only the words somebody changed are carried. The rest of a paragraph stays as the new version heard it. A correction
  whose place can't be found goes to `unplaced_edits`.
- place_text(): the same for one correction, typed while the lecture was written again.

A turn keeps its start and its end, and none is added or taken away: chapters, slides and marks point at them.
"""

from __future__ import annotations

import copy
import difflib
import re
import sys

import languages

UNCLEAR = "[unclear]"
KEPT = ("text", "words", "kept_draft")   # what `was` holds of a turn
WINDOW = 2.0         # seconds around a paragraph in which another version may have its words
SAME_MOMENT = 2.5    # two versions put a word this far apart at most
FOUND = 0.3          # share of the words nobody changed that another version has to have too
EDGE = 0.3           # seconds by which a paragraph can end later, or begin earlier, in another version
SMALL_GAP = 0.12     # seconds: a word needs this much, or it takes a part of its neighbour's


def tokens(text: str) -> list[str]:
    """The spoken words of a turn: the mark at its start is none."""
    bits = languages.split(text or "")
    return bits[1:] if bits and bits[0] == UNCLEAR else bits


def with_mark(like: str, words: list[str]) -> str:
    marked = (like or "").split()[:1] == [UNCLEAR]
    return languages.join(([UNCLEAR] if marked else []) + words)


def plain(word: str) -> str:
    return re.sub(r"[^\w]", "", word.lower()) or word


def changes(old: list[str], new: list[str], key=plain) -> list[tuple[int, int, int, int]]:
    """(i1, i2, j1, j2): old[i1:i2] became new[j1:j2]."""
    sm = difflib.SequenceMatcher(None, [key(w) for w in old], [key(w) for w in new], autojunk=False)
    return [tuple(rest) for op, *rest in sm.get_opcodes() if op != "equal"]


# ---------------------------------------------------------------- word times


def spread(words: list[str], start: float, end: float) -> list[dict]:
    """These words over that time, a long word longer than a short one. Nobody heard when each was said."""
    sizes = [len(w) + 1 for w in words]
    total, at, out = sum(sizes), start, []
    for word, size in zip(words, sizes):
        to = at + (end - start) * size / total
        out.append({"text": word, "start": round(at, 3), "end": round(to, 3), "guessed": True, "confidence": None})
        at = to
    return out


def heard_words(turn: dict) -> list[dict] | None:
    """The words of a turn with their times, one for each word of its text. None when it has no times."""
    said = []
    for w in turn.get("words") or []:
        if not isinstance(w, dict) or not str(w.get("text") or "").strip() or w["text"] == UNCLEAR:
            continue
        parts, start = languages.split(str(w["text"])), float(w.get("start") or 0)
        end = float(w["end"]) if w.get("end") is not None else start
        said += spread(parts, start, end) if len(parts) > 1 else [{**w, "text": parts[0], "start": start, "end": end}]
    if not said:
        return None
    text = tokens(turn.get("text", ""))
    return said if [w["text"] for w in said] == text else retimed(said, text, float(turn["start"]), float(turn["end"]))


def retimed(words: list[dict], text: list[str], start: float, end: float) -> list[dict]:
    """Times for `text`, from the timed words it was before. A word that is still there keeps its time and its score.
    Words in the place of others share the time of those. Added words get the pause they stand in or, without one, a
    part of the time of the word before. A word that is gone leaves its time empty."""
    out: list[dict] = []
    sm = difflib.SequenceMatcher(None, [plain(w["text"]) for w in words], [plain(w) for w in text], autojunk=False)
    for op, i1, i2, j1, j2 in sm.get_opcodes():
        new = text[j1:j2]
        if op == "equal":
            out += [{**w, "text": t} for w, t in zip(words[i1:i2], new)]
        elif op == "replace" and i2 - i1 == j2 - j1:
            out += [{"text": t, "start": w["start"], "end": w["end"], "guessed": True, "confidence": None}
                    for w, t in zip(words[i1:i2], new)]
        elif op == "replace":
            out += spread(new, words[i1]["start"], max(w["end"] for w in words[i1:i2]))
        elif op == "insert":
            before = out[-1]["end"] if out else start
            after = words[i1]["start"] if i1 < len(words) else max(end, before)
            if after - before >= SMALL_GAP * len(new):
                out += spread(new, before, after)
            elif out:
                last = out.pop()
                shared = spread([last["text"], *new], last["start"], max(after, last["end"]))
                out += [{**last, "end": shared[0]["end"]}, *shared[1:]]
            else:   # before the first word, which gives up a part of its time
                first = words[i1]
                shared = spread([*new, first["text"]], min(start, first["start"]), first["end"])
                words = [*words[:i1], {**first, "start": shared[-1]["start"]}, *words[i1 + 1:]]
                out += shared[:-1]
    return out


# ---------------------------------------------------------------- one turn


def set_text(turn: dict, text: str) -> bool:
    """Give a turn this text. Its times come from the words Lectern heard, however often it was corrected, and with
    Lectern's own text it is as it was. Whether anything changed."""
    text = " ".join(text.split())
    if text == turn.get("text"):
        return False
    was = turn.get("was") or {key: copy.deepcopy(turn[key]) for key in KEPT if key in turn}
    for key in KEPT:
        turn.pop(key, None)
    turn.update(copy.deepcopy(was))
    turn.pop("was", None)
    if text == " ".join((was.get("text") or "").split()):
        return True
    words = heard_words(turn)
    turn["text"], turn["was"] = text, was
    turn["words"] = retimed(words, tokens(text), float(turn["start"]), float(turn["end"])) if words else None
    if turn.get("kept_draft") and text.split()[:1] != [UNCLEAR]:   # somebody listened, and took the mark away
        del turn["kept_draft"]
    return True


def replaced(words: list[str], ops: list[tuple[int, int, list[str]]]) -> list[str]:
    """words, with each (a, b, new) done: new in the place of words[a:b]."""
    out = list(words)
    for a, b, new in sorted(ops, key=lambda op: op[:2], reverse=True):
        out[a:b] = new
    return out


def may_hold(whole: dict, part: dict) -> bool:
    """Whether a turn was said while the other one was, so that it can be a part of that."""
    return not (float(whole["start"]) > float(part["start"]) + 0.01 or float(whole["end"]) < float(part["end"]) - 0.01)


def is_tidy(text: str) -> bool:
    """Whether a text stays as it is when it is put together again from its words."""
    return " ".join(with_mark(text, tokens(text)).split()) == text


def whole_of(part: dict, whole: list[dict]) -> tuple[dict, list[int]] | None:
    """The turn in `all_turns` that a shown one is, or is a part of, and where each of its words is in there."""
    want = [plain(w) for w in tokens(part["text"])]
    for turn in whole:
        if not may_hold(turn, part):
            continue
        have = [plain(w) for w in tokens(turn["text"])]
        at = [b + i for a, b, size in difflib.SequenceMatcher(None, want, have, autojunk=False).get_matching_blocks()
              for i in range(size)]
        if want and len(at) == len(want):
            return turn, at
    return None


def ops_in_part(ops: list[tuple[int, int, list[str]]], at: list[int]) -> list[tuple[int, int, list[str]]]:
    """Changes to a whole turn, as changes to the part of it whose words are at these places."""
    out = []
    for a, b, new in ops:
        inside = [i for i, place in enumerate(at) if a <= place < b]
        if inside:
            out.append((inside[0], inside[-1] + 1, new))
        elif a == b and a - 1 in at:
            out.append((at.index(a - 1) + 1, at.index(a - 1) + 1, new))
        elif a == b and a in at:
            out.append((at.index(a), at.index(a), new))
    return out


# ---------------------------------------------------------------- a correction, typed


def correct_text(data: dict, edit: dict) -> None:
    """edit["text"] is what the paragraph edit["turn"] says now. Lectern's own text again takes the correction back."""
    turn, text = data["turns"][edit["turn"]], " ".join(str(edit["text"]).split())
    if not tokens(text):
        from edits import Refused
        raise Refused("A paragraph needs at least one word.")
    full = [t for t in data.get("all_turns") or [] if isinstance(t, dict)]
    found = whole_of(turn, full)
    if found and found[0]["start"] == turn["start"] and found[0]["end"] == turn["end"] and found[0]["text"] == turn["text"]:
        set_text(found[0], text)
    elif found:
        whole, at = found
        new, ops = tokens(text), []
        for i1, i2, j1, j2 in changes(tokens(turn["text"]), new, key=str):
            if i1 == i2:
                a = b = at[i1 - 1] + 1 if i1 else at[0]
                ops.append((a, b, new[j1:j2]))
            else:   # a question can be two sentences with others between them: those stay
                ops.append((at[i1], at[i1] + 1, new[j1:j2]))
                ops += [(at[i], at[i] + 1, []) for i in range(i1 + 1, i2)]
        set_text(whole, with_mark(whole["text"], replaced(tokens(whole["text"]), ops)))
    set_text(turn, text)


# ---------------------------------------------------------------- the same correction in another version


def shared_time(a: dict, b: dict) -> float:
    return max(0.0, min(float(a["end"]), float(b["end"])) - max(float(a["start"]), float(b["start"])))


def is_anothers(turn: dict, old: dict, others: list[dict]) -> bool:
    """Whether this turn of the other version is what another turn was before, and not the corrected one."""
    def alike(was: dict) -> float:
        both = shared_time(turn, was)
        return both / max(float(turn["end"]) - float(turn["start"]) + float(was["end"]) - float(was["start"]) - both, 0.01)
    return max(map(alike, others), default=0.0) > max(0.6, alike(old))


def words_beside(old: dict, others: list[dict]) -> tuple[list[dict], list[dict]]:
    """The last words said before the corrected paragraph, and the first ones after it. They are not its own."""
    start, end = float(old["start"]), float(old["end"])
    said = sorted((w for t in others for w in heard_words(t) or []), key=lambda w: w["start"])
    middle = lambda w: (w["start"] + w["end"]) / 2
    return ([w for w in said if start - WINDOW <= middle(w) < start][-4:], [w for w in said if end < middle(w) <= end + WINDOW][:4])


def lined_up(old: dict, turns: list[dict], others: list[dict] | None = None) -> dict[int, list[tuple[int, int, list[str]]]] | None:
    """Where the corrected turn `old` is in `turns`, and what has to change there: {turn: changes to its words}. None
    when that can't be said. `others` are the other turns of the version it was corrected in: what they said stays."""
    was, new = tokens(old["was"]["text"]), tokens(old["text"])
    start, end = float(old["start"]), float(old["end"])
    times = heard_words(old)
    near = SAME_MOMENT if times else max(SAME_MOMENT, (end - start) / 4)
    times = times or spread(new, start, end)
    others = [t for t in others or [] if float(t["end"]) > start - 2 * WINDOW and float(t["start"]) < end + 2 * WINDOW]
    said = []   # (turn, place in it, word, start, end) of the other version around that time
    for t, turn in enumerate(turns):
        if float(turn["end"]) < start - WINDOW or float(turn["start"]) > end + WINDOW or is_anothers(turn, old, others):
            continue
        text = tokens(turn["text"])
        for i, w in enumerate(heard_words(turn) or spread(text, float(turn["start"]), float(turn["end"])) if text else []):
            if start - WINDOW <= (w["start"] + w["end"]) / 2 <= end + WINDOW:
                said.append((t, i, w["text"], w["start"], w["end"]))
    if not said:
        return None
    if not others:   # who talked at the same time is not known, so the words could be anybody's
        spans = [turns[t] for t in dict.fromkeys(s[0] for s in said)]
        if any(shared_time(a, b) > EDGE for i, a in enumerate(spans) for b in spans[i + 1:]):
            return None

    edits = changes(was, new, key=str)
    touched = {j for _, _, j1, j2 in edits for j in range(j1, j2)}
    before, after = words_beside(old, others)
    line, own = [*before, *times, *after], len(before)   # the paragraph between its neighbours' words; it begins at `own`
    spoken = [plain(w["text"]) for w in before] + [plain(w) for w in new] + [plain(w["text"]) for w in after]
    heard = [plain(s[2]) for s in said]
    far = lambda i, k: abs(line[i]["start"] - said[k][3])
    mine = range(own, own + len(new))

    def can_be(i: int, k: int) -> bool:
        """Whether the word i of `line` can be the word k of `said`. A neighbour's is not one that the paragraph itself has there."""
        return (i - own not in touched and heard[k] == spoken[i] and far(i, k) <= near
                and (i in mine or not any(spoken[j] == spoken[i] and far(j, k) < far(i, k) for j in mine)))

    pairs = {}   # words nobody changed: their place in `line` -> in `said`
    for i, k, size in difflib.SequenceMatcher(None, spoken, heard, autojunk=False).get_matching_blocks():
        pairs.update({i + n: k + n for n in range(size) if can_be(i + n, k + n)})
    if sum(i in mine for i in pairs) < FOUND * (len(new) - len(touched)):
        return None
    # "... what is that" "that fury a series": of the same word twice, the one that was said at that time.
    for _ in range(2):
        nexts, k = {}, len(said)
        for i in reversed(range(len(line))):
            nexts[i], k = k, pairs.get(i, k)
        last = -1
        for i in range(len(line)):
            same = [k for k in range(last + 1, nexts[i]) if can_be(i, k)]
            if same:
                pairs[i] = min(same, key=lambda k: far(i, k))
            last = pairs.get(i, last)
    match = {i - own: k for i, k in pairs.items() if i in mine}
    first_said = max((k + 1 for i, k in pairs.items() if i < own), default=0)   # what is between the words of the neighbours
    last_said = min((k for i, k in pairs.items() if i >= own + len(new)), default=len(said))
    anchored = {said[k][0] for k in match.values()}

    def is_its_own(word: tuple) -> bool:
        """Whether a word beyond the last one both versions have can be of this paragraph. Else it is a neighbour's, and stays."""
        turn, middle = turns[word[0]], (word[3] + word[4]) / 2
        a, b = float(turn["start"]), float(turn["end"])
        if start <= (a + b) / 2 <= end and a >= start - 2 * EDGE and b <= end + 2 * EDGE:
            return start - EDGE <= middle <= end + EDGE
        return start <= middle <= end and (word[0] in anchored or shared_time(turn, old) >= (b - a) / 2)

    # From the last word before a correction that both versions have, to the first one after it.
    gaps: list[list] = []
    swapped = set()   # the gaps in which something was heard that is not in the corrected text
    for i1, i2, j1, j2 in edits:
        left = max((j for j in match if j < j1), default=None)
        right = min((j for j in match if j >= j2), default=None)
        if i2 > i1:
            swapped.add((left, right))
        if gaps and gaps[-1] == [left, right]:
            continue
        gaps.append([left, right])
    todo: dict[int, list[tuple[int, int, list[str]]]] = {}
    for left, right in gaps:
        text = new[0 if left is None else left + 1:len(new) if right is None else right]
        since = start - EDGE if left is None else times[left]["end"] - 1
        until = end + EDGE if right is None else times[right]["start"] + 1
        first = first_said if left is None else match[left] + 1
        last = last_said if right is None else match[right]
        gone = [s for s in said[first:last] if since <= (s[3] + s[4]) / 2 <= until
                and (left is not None and right is not None or is_its_own(s))]
        if [s[2] for s in gone] == text:
            continue   # it heard that by itself
        if gone:
            places = [s[0] for s in gone]
            home = max(dict.fromkeys(places), key=places.count)
            for t in dict.fromkeys(places):
                at = [s[1] for s in gone if s[0] == t]
                todo.setdefault(t, []).append((at[0], at[-1] + 1, text if t == home else []))
        elif text and (left is None or right is None) and (left, right) in swapped:
            return None   # what was misheard is not here: in the next paragraph, say, where it would stay beside its correction
        elif left is not None:
            t, i = said[match[left]][:2]
            todo.setdefault(t, []).append((i + 1, i + 1, text))
        elif right is not None:
            t, i = said[match[right]][:2]
            todo.setdefault(t, []).append((i, i, text))
        else:
            return None
    if any(not replaced(tokens(turns[t]["text"]), ops) for t, ops in todo.items()):
        return None   # a turn would be left without a word
    return todo


def put(data: dict, old: dict, others: list[dict] | None = None) -> bool:
    """Put what was corrected in the turn `old` on this version of the lecture. False when its place is not there."""
    shown = [t for t in data.get("turns") or [] if isinstance(t, dict)]
    full = [t for t in data.get("all_turns") or [] if isinstance(t, dict)]
    todo = lined_up(old, full or shown, others)
    if todo is None:
        return False
    before = {id((full or shown)[t]): ops for t, ops in todo.items()}
    # Found before anything changes: a shown turn is found by its words. Looking for those takes long, and most turns are
    # nowhere near a change.
    changing = [full[t] for t in todo] if full else []
    parts = [(turn, *found) for turn in shown if full and (any(may_hold(whole, turn) for whole in changing) or not is_tidy(turn["text"]))
             and (found := whole_of(turn, full))]
    for turn, whole, at in parts:
        words = replaced(tokens(turn["text"]), ops_in_part(before.get(id(whole), []), at))
        if words:
            set_text(turn, with_mark(turn["text"], words))
    for t, ops in todo.items():
        turn = (full or shown)[t]
        set_text(turn, with_mark(turn["text"], replaced(tokens(turn["text"]), ops)))
    return True


def as_turn(edit: dict) -> dict:
    """An edit whose turn is not there any more, as the turn it was made on."""
    seen = edit["seen"]
    return {"start": seen["start"], "end": seen["end"], "text": " ".join(edit["text"].split()), "was": {"text": seen["text"]}}


def place_text(data: dict, edit: dict) -> bool:
    """A correction of a version that is gone, because the lecture was written again while somebody typed."""
    try:
        old = as_turn(edit)
        return bool(tokens(old["text"])) and put(data, old)
    except (KeyError, TypeError, ValueError):   # the app did not say where it was
        return False


def carry_text(old: dict, new: dict) -> int:
    """Put every correction of `old` on `new`. How many are in new["unplaced_edits"] now, because their place is gone."""
    turns = [t for t in old.get("all_turns") or old.get("turns") or [] if isinstance(t, dict)]
    made = [(t, {"do": "text", "seen": {"start": t["start"], "end": t["end"], "speaker": t.get("speaker"), "text": t["was"]["text"]},
                 "text": t["text"]})
            for t in turns if isinstance(t.get("was"), dict)]
    waiting = [e for e in old.get("unplaced_edits") or [] if isinstance(e, dict) and e.get("do") == "text"]
    left = []
    for turn, edit in [*made, *((None, e) for e in waiting)]:
        if not (put(new, turn, [t for t in turns if t is not turn]) if turn else place_text(new, edit)):
            left.append(edit)
    others = [e for e in new.get("unplaced_edits") or [] if e not in left]
    if others or left:
        new["unplaced_edits"] = others + left
    return len(left)


# ---------------------------------------------------------------- self-test


def _turn(text: str, start: float = 0.0, step: float = 0.5, **more) -> dict:
    said = tokens(text)
    return {"speaker": "Speaker 1", "start": start, "end": start + step * len(said), "text": text,
            "words": [{"text": w, "start": start + i * step, "end": start + i * step + step * 0.8, "confidence": 0.9}
                      for i, w in enumerate(said)], **more}


def _fits(turn: dict) -> bool:
    """One time for each word, in order and inside the turn."""
    words = turn["words"]
    return ([w["text"] for w in words] == tokens(turn["text"])
            and all(a["start"] <= b["start"] for a, b in zip(words, words[1:]))
            and all(turn["start"] <= w["start"] <= w["end"] <= turn["end"] + 1e-6 for w in words))


def selftest() -> int:
    bad = []

    def check(got, want, what: str) -> None:
        if got != want:
            bad.append(f"{what}:\n  got  {got!r}\n  want {want!r}")

    def corrected(text: str, new: str, **more) -> dict:
        data = {"turns": [_turn(text, **more)]}
        correct_text(data, {"turn": 0, "text": new})
        return data["turns"][0]

    def at(turn: dict) -> dict:
        return {w["text"]: w["start"] for w in turn["words"]}

    said = "so the fury a series converges here"
    for new, what in ((said.replace("fury a", "Fourier"), "two words to one"), (said.replace("fury", "Fourier or something like it"), "one to many"),
                      (said.replace("series ", ""), "a word gone"), ("Well, " + said, "a word before the first"),
                      (said + " and there", "words after the last"), (said.replace("the", "the very"), "a word without a pause"),
                      ("something else entirely", "another sentence"), ("here", "one word left")):
        t = corrected(said, new)
        check((t["text"], _fits(t), t["was"]["text"], t["start"], t["end"]), (new, True, said, 0.0, 3.5), what)
    t = corrected(said, "so the Fourier series converges here")
    check(at(t), {"so": 0, "the": .5, "Fourier": 1.0, "series": 2.0, "converges": 2.5, "here": 3.0}, "times of the words around a correction")
    check([w.get("guessed", False) for w in t["words"]], [False, False, True, False, False, False], "which times are guesses")
    check([w["confidence"] for w in t["words"]], [.9, .9, None, .9, .9, .9], "the scores")

    # Twice corrected and back again: as Lectern had it, to the letter.
    data, first = {"turns": [_turn("[unclear] " + said, kept_draft=True)]}, _turn("[unclear] " + said, kept_draft=True)
    correct_text(data, {"turn": 0, "text": "[unclear] so the Fourier series converges here"})
    check((data["turns"][0].get("kept_draft"), _fits(data["turns"][0])), (True, True), "the mark stays while it is in the text")
    correct_text(data, {"turn": 0, "text": "so the Fourier series diverges here"})
    check((data["turns"][0].get("kept_draft"), data["turns"][0]["was"]["text"]), (None, "[unclear] " + said), "the mark taken away")
    correct_text(data, {"turn": 0, "text": "[unclear] " + said})
    check(data["turns"][0], first, "taken back")
    none = {"turns": [{**_turn(said), "words": None}]}
    correct_text(none, {"turn": 0, "text": "so the Fourier series converges here"})
    check((none["turns"][0]["words"], none["turns"][0]["was"]), (None, {"text": said, "words": None}), "a turn without times")
    try:
        corrected(said, "  [unclear] ")
        bad.append("an empty paragraph was taken")
    except Exception as e:
        check(str(e), "A paragraph needs at least one word.", "an empty paragraph")

    # A shown question that is a part of a longer turn.
    whole = _turn("I was away. What is a fury a series? Thanks.")
    part = {**_turn("What is a fury a series?", 1.5)}
    data = {"turns": [part], "all_turns": [whole]}
    correct_text(data, {"turn": 0, "text": "What is a Fourier series?"})
    check((data["turns"][0]["text"], data["all_turns"][0]["text"], _fits(data["all_turns"][0])),
          ("What is a Fourier series?", "I was away. What is a Fourier series? Thanks.", True), "a part of a turn")

    # On the accurate version, whose paragraphs begin and end elsewhere and whose times are a little off.
    draft = {"turns": [_turn("today we look at the fury a series of a function and it is even")]}
    correct_text(draft, {"turn": 0, "text": "today we look at the Fourier series of a function and it is even"})

    def carried(*turns: dict, old: dict = draft, **more) -> tuple:
        new = {"turns": list(turns), **more}
        n = carry_text(old, new)
        if not all(_fits(t) for t in new["turns"] + new.get("all_turns", [])):
            bad.append(f"times do not fit: {new}")
        return n, [t["text"] for t in new["turns"]], new

    n, text, new = carried(_turn("Today, we look at the fury A series of a function, and it is odd.", 0.2))
    check((n, text), (0, ["Today, we look at the Fourier series of a function, and it is odd."]), "misheard again, the rest heard better")
    check(new["turns"][0]["was"]["text"], "Today, we look at the fury A series of a function, and it is odd.", "what the new version had")
    n, text, new = carried(_turn("Today, we look at the for you're a series of a function, and it is odd.", 0.2, .47))
    check((n, text), (0, ["Today, we look at the Fourier series of a function, and it is odd."]), "misheard in another way")
    n, text, new = carried(_turn("Today, we look at the Fourier series of a function, and it is odd.", 0.2, .54))
    check((n, text, "was" in new["turns"][0]), (0, ["Today, we look at the Fourier series of a function, and it is odd."], False), "heard right")
    n, text, _ = carried(_turn("Hello. Today, we look at the", -0.3), _turn("fury a series of a function,", 2.7), _turn("and it is odd.", 5.7))
    check((n, text), (0, ["Hello. Today, we look at the", "Fourier series of a function,", "and it is odd."]), "other paragraphs")
    n, text, new = carried(_turn("Bonjour tout le monde, on va commencer avec quelque chose de tout autre maintenant."))
    check((n, len(new["unplaced_edits"]), new["unplaced_edits"][0]["text"], "was" in new["turns"][0]),
          (1, 1, draft["turns"][0]["text"], False), "nothing of it is there")
    later = {"turns": [_turn("Today we look at the fury a series of a function and it is even.")]}
    check((carry_text(new, later), later["turns"][0]["text"]), (0, "Today we look at the Fourier series of a function and it is even."),
          "one that had no place finds it in the next version")
    check(carried(_turn("Today we look at the fury a series.", 60))[0], 1, "the same words a minute later are another place")

    gone = {"turns": [_turn("the the limit uh uh exists at zero because it is continuous")]}
    correct_text(gone, {"turn": 0, "text": "the limit exists at zero because it is continuous"})
    check(carried(_turn("The the limit uh exists at 0 because it's continuous."), old=gone)[1],
          ["the limit exists at 0 because it's continuous."], "words that were taken out")
    whole_new = {"turns": [_turn("mumble mumble mumble mumble")]}
    correct_text(whole_new, {"turn": 0, "text": "this is what they really said"})
    check(carried(_turn("Hum bull mum bull."), _turn("Next one.", 2.4), old=whole_new)[1],
          ["this is what they really said", "Next one."], "a paragraph written anew")
    twice = {"turns": [_turn("the fury a series and the fury a transform are due to fury a himself")]}
    correct_text(twice, {"turn": 0, "text": "the Fourier series and the Fourier transform are due to Fourier himself"})
    check(carried(_turn("The fury a series and the Fourier transform are due to furry himself."), old=twice)[1],
          ["The Fourier series and the Fourier transform are due to Fourier himself."], "the same word three times")
    n, text, new = carried(_turn("What is a fury a series?", 1.5), old={"turns": [data["turns"][0]]},
                           all_turns=[_turn("I was away. What is a fury a series? Thanks.")])
    check((n, text, new["all_turns"][0]["text"]), (0, ["What is a Fourier series?"], "I was away. What is a Fourier series? Thanks."),
          "a question and the turn it is from")
    # A correction at the edge of a paragraph takes nothing from the ones beside it, however close they are.
    def beside(first: str, right: str, again: str, *, gap: float, edit: int = 0, second: str = "Is that the one with sines?") -> tuple:
        rows = lambda a, b: [_turn(a), {**_turn(b, len(a.split()) * .5 - .1 + gap), "speaker": "Speaker 2"}]
        was = {"turns": rows(first, second)}
        correct_text(was, {"turn": edit, "text": right})
        now = {"turns": rows(*((again, second) if edit == 0 else (first, again)))}
        for t in now["turns"]:
            t["end"] -= .1
        for t in was["turns"]:
            t["end"] -= .1
        return carry_text(was, now), [t["text"] for t in now["turns"]]

    says, sines = "Today we look at the series of fury a", "Is that the one with sines?"
    for gap in (0.0, 0.05, 0.15, 0.3, 1.0):
        check(beside(says, "Today we look at the series of Fourier", says, gap=gap),
              (0, ["Today we look at the series of Fourier", sines]), f"the last word, {gap} s before the next speaker")
        check(beside(says, "Today we look at the series of Fourier", "Today we look at the series of Fourier", gap=gap),
              (0, ["Today we look at the series of Fourier", sines]), f"heard right, {gap} s before the next speaker")
        check(beside("and that is even uh", "and that is even", "and that is even", gap=gap, second="So what is that good for"),
              (0, ["and that is even", "So what is that good for"]), f"a last word taken out, {gap} s before the next speaker")
        check(beside(says, "Today we look at the series of Fourier", says, gap=gap, second="Yes."),
              (0, ["Today we look at the series of Fourier", "Yes."]), f"{gap} s before a single word")
        check(beside("That is all of it", "Fourier is what we need", "fury is what we need", gap=gap, edit=1, second="fury a is what we need"),
              (0, ["That is all of it", "Fourier is what we need"]), f"the first word, {gap} s after another speaker")
        check(beside("what is that", "that Fourier is what we need", "that fury is what we need", gap=gap, edit=1, second="that fury a is what we need"),
              (0, ["what is that", "that Fourier is what we need"]), f"the same word on both sides of {gap} s")
    moved = {"turns": [_turn("today we look at the series of fury"), {**_turn("so what is that good for", 3.55), "speaker": "Speaker 2"}]}
    correct_text(moved, {"turn": 0, "text": "today we look at the series of Fourier"})
    check(carried(_turn("today we look at the series of"), {**_turn("fury so what is that good for", 3.05), "speaker": "Speaker 2"}, old=moved)[:2],
          (1, ["today we look at the series of", "fury so what is that good for"]), "the misheard word is in the next paragraph now")
    talk = [_turn("that is small because it decays", 0.0), {**_turn("wait does it decay", 1.6), "speaker": "Speaker 2"}]
    both = {"turns": copy.deepcopy(talk)}
    correct_text(both, {"turn": 0, "text": "that is small because it is bounded"})
    check(carried(*copy.deepcopy(talk), old=both)[:2], (0, ["that is small because it is bounded", "wait does it decay"]), "two who talk at once")
    joined = {"turns": [_turn("we need the fury a"), _turn("Then we go on with it", 2.45)]}
    correct_text(joined, {"turn": 0, "text": "we need the Fourier"})
    check(carried(_turn("we need the fury a Then we go on with it"), old=joined)[1], ["we need the Fourier Then we go on with it"],
          "two paragraphs that are one now")

    late = {"turns": [_turn("Today, we look at the fury A series of a function, and it is odd.", 0.2)]}
    edit = {"turn": 0, "seen": {"start": 0.0, "end": 7.5, "text": "today we look at the fury a series of a function and it is even"},
            "text": "today we look at the Fourier series of a function and it is even"}
    check((place_text(late, edit), late["turns"][0]["text"]), (True, "Today, we look at the Fourier series of a function, and it is odd."),
          "typed while the lecture was written again")
    check(place_text(late, {"turn": 0, "text": "x"}), False, "no place said")

    for line in bad:
        print(line)
    print("NOT OK" if bad else "OK")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(selftest())

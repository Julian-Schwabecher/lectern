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

UNCLEAR = "[unclear]"
KEPT = ("text", "words", "kept_draft")   # what `was` holds of a turn
WINDOW = 2.0         # seconds around a paragraph in which another version may have its words
SAME_MOMENT = 2.5    # two versions put a word this far apart at most
FOUND = 0.3          # share of the words nobody changed that another version has to have too
SMALL_GAP = 0.12     # seconds: a word needs this much, or it takes a part of its neighbour's


def tokens(text: str) -> list[str]:
    """The spoken words of a turn: the mark at its start is none."""
    bits = (text or "").split()
    return bits[1:] if bits and bits[0] == UNCLEAR else bits


def with_mark(like: str, words: list[str]) -> str:
    marked = (like or "").split()[:1] == [UNCLEAR]
    return " ".join(([UNCLEAR] if marked else []) + words)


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
        parts, start = str(w["text"]).split(), float(w.get("start") or 0)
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


def whole_of(part: dict, whole: list[dict]) -> tuple[dict, list[int]] | None:
    """The turn in `all_turns` that a shown one is, or is a part of, and where each of its words is in there."""
    want = [plain(w) for w in tokens(part["text"])]
    for turn in whole:
        if float(turn["start"]) > float(part["start"]) + 0.01 or float(turn["end"]) < float(part["end"]) - 0.01:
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


def lined_up(old: dict, turns: list[dict]) -> dict[int, list[tuple[int, int, list[str]]]] | None:
    """Where the corrected turn `old` is in `turns`, and what has to change there: {turn: changes to its words}. None
    when that can't be said."""
    was, new = tokens(old["was"]["text"]), tokens(old["text"])
    start, end = float(old["start"]), float(old["end"])
    times = heard_words(old)
    near = SAME_MOMENT if times else max(SAME_MOMENT, (end - start) / 4)
    times = times or spread(new, start, end)
    said = []   # (turn, place in it, word, start, end) of the other version around that time
    for t, turn in enumerate(turns):
        if float(turn["end"]) < start - WINDOW or float(turn["start"]) > end + WINDOW:
            continue
        text = tokens(turn["text"])
        for i, w in enumerate(heard_words(turn) or spread(text, float(turn["start"]), float(turn["end"])) if text else []):
            if start - WINDOW <= (w["start"] + w["end"]) / 2 <= end + WINDOW:
                said.append((t, i, w["text"], w["start"], w["end"]))
    if not said:
        return None

    edits = changes(was, new, key=str)
    touched = {j for _, _, j1, j2 in edits for j in range(j1, j2)}
    match = {}   # words nobody changed: their place in `new` -> in `said`
    sm = difflib.SequenceMatcher(None, [plain(w) for w in new], [plain(s[2]) for s in said], autojunk=False)
    for j, k, size in sm.get_matching_blocks():
        match.update({j + n: k + n for n in range(size)
                      if j + n not in touched and abs(times[j + n]["start"] - said[k + n][3]) <= near})
    if len(match) < FOUND * (len(new) - len(touched)):
        return None

    # From the last word before a correction that both versions have, to the first one after it.
    gaps: list[list] = []
    for _, _, j1, j2 in edits:
        left = max((j for j in match if j < j1), default=None)
        right = min((j for j in match if j >= j2), default=None)
        if gaps and gaps[-1] == [left, right]:
            continue
        gaps.append([left, right])
    todo: dict[int, list[tuple[int, int, list[str]]]] = {}
    for left, right in gaps:
        text = new[0 if left is None else left + 1:len(new) if right is None else right]
        since = start - 0.3 if left is None else times[left]["end"] - 1
        until = end + 0.3 if right is None else times[right]["start"] + 1
        first = 0 if left is None else match[left] + 1
        last = len(said) if right is None else match[right]
        gone = [s for s in said[first:last] if since <= (s[3] + s[4]) / 2 <= until]
        if [s[2] for s in gone] == text:
            continue   # it heard that by itself
        if gone:
            places = [s[0] for s in gone]
            home = max(dict.fromkeys(places), key=places.count)
            for t in dict.fromkeys(places):
                at = [s[1] for s in gone if s[0] == t]
                todo.setdefault(t, []).append((at[0], at[-1] + 1, text if t == home else []))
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


def put(data: dict, old: dict) -> bool:
    """Put what was corrected in the turn `old` on this version of the lecture. False when its place is not there."""
    shown = [t for t in data.get("turns") or [] if isinstance(t, dict)]
    full = [t for t in data.get("all_turns") or [] if isinstance(t, dict)]
    todo = lined_up(old, full or shown)
    if todo is None:
        return False
    # Found before anything changes: a shown turn is found by its words.
    parts = [(turn, *found) for turn in shown if full and (found := whole_of(turn, full))]
    before = {id((full or shown)[t]): ops for t, ops in todo.items()}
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
    made = [(t, {"do": "text", "seen": {"start": t["start"], "end": t["end"], "speaker": t.get("speaker"), "text": t["was"]["text"]},
                 "text": t["text"]})
            for t in old.get("all_turns") or old.get("turns") or [] if isinstance(t, dict) and isinstance(t.get("was"), dict)]
    waiting = [e for e in old.get("unplaced_edits") or [] if isinstance(e, dict) and e.get("do") == "text"]
    left = []
    for turn, edit in [*made, *((None, e) for e in waiting)]:
        if not (put(new, turn) if turn else place_text(new, edit)):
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

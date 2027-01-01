"""The language a lecture is in: what a class's word list says, and what is written differently in it.

A class says its language in its word list (Vocab/<Class>.txt): "@language: fr". Without that line it is English. A
transcript in another language says so in its JSON ("language": "fr"); an English one has no such key.

Which languages a speech model knows is in models.json. This file knows no model.

The rules for sentences, word counts and spaces are those of `now`, which spoken() sets for as long as one lecture is
worked on. In English every function here does what Python's own split(), join() and len() do.

accurate_worker.py takes this file with it to a GPU host, so it needs nothing but Python.
"""

from __future__ import annotations

import contextlib
import difflib
import re
import unicodedata

ENGLISH = "en"
# As Qwen3-ASR calls them, too.
NAMES = {
    "ar": "Arabic", "bg": "Bulgarian", "cs": "Czech", "da": "Danish", "de": "German", "el": "Greek", "en": "English",
    "es": "Spanish", "et": "Estonian", "fi": "Finnish", "fr": "French", "hr": "Croatian", "hu": "Hungarian",
    "it": "Italian", "ja": "Japanese", "ko": "Korean", "lt": "Lithuanian", "lv": "Latvian", "mt": "Maltese",
    "nl": "Dutch", "pl": "Polish", "pt": "Portuguese", "ro": "Romanian", "ru": "Russian", "sk": "Slovak",
    "sl": "Slovenian", "sv": "Swedish", "uk": "Ukrainian", "vi": "Vietnamese", "zh": "Chinese",
}
NO_SPACES = {"ja", "zh"}
# How many of what split() gives make up an English word. The limits for a passage that is too long, too short or said
# too fast were measured in English words. In Vietnamese each syllable stands alone.
PER_WORD = {"ja": 2.5, "zh": 1.7, "vi": 1.4}

now = ENGLISH


@contextlib.contextmanager
def spoken(language: str | None):
    """Work on a lecture in this language. None, as in the JSON of an English lecture, is English."""
    global now
    before, now = now, language or ENGLISH
    try:
        yield now
    finally:
        now = before


def name(code: str) -> str:
    return NAMES.get(code, f"“{code}”")


def code_of(said: str) -> str:
    """"fr", "FR-CA" and "French" are all fr. What is no language here stays as it was written, and no model knows it."""
    said = " ".join(said.split()).strip("\"'“”.")
    low = said.lower()
    known = {n.lower(): c for c, n in NAMES.items()}
    return known.get(low) or (short if (short := re.split(r"[-_]", low)[0]) in NAMES else low)


def of_list(text: str) -> str:
    """The language a class's word list names."""
    for line in text.splitlines():
        if line.strip().lower().startswith("@language:"):
            return code_of(line.split(":", 1)[1]) or ENGLISH
    return ENGLISH


# ---------------------------------------------------------------- words and spaces

_LETTER = "\u3005-\u3007\u3040-\u30ff\u31f0-\u31ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uff66-\uff9f\U00020000-\U0003ffff"
_MARK = "\u3001-\u3003\u3008-\u301f\u30fb\uff01-\uff0f\uff1a-\uff20\uff3b-\uff40\uff5b-\uff65"
_OPENS = "\u3008\u300a\u300c\u300e\u3010\u3014\u3016\uff08\uff3b\uff5b\uff62"
# One letter with the marks around it, or a word in Latin letters, or marks alone.
_PIECE = re.compile(rf"[{_OPENS}]*[{_LETTER}](?:[^\S\n]*(?![{_OPENS}])[{_MARK}…])*|[^\s{_LETTER}]+")
_FULL = re.compile(rf"[{_LETTER}{_MARK}]")
_LETTERS = re.compile(rf"[{_LETTER}]")


def no_spaces() -> bool:
    return now in NO_SPACES


def split(text: str) -> list[str]:
    """The words of a text. In Japanese and Chinese each letter counts as one, together with the marks behind it."""
    if not no_spaces():
        return text.split()
    return [p for p in ("".join(m.group(0).split()) for m in _PIECE.finditer(text)) if p]


def glue(before: str, word: str) -> str:
    """A text with one word more."""
    if not before:
        return word
    if no_spaces() and word and not before.endswith("[unclear]") and (_FULL.match(before[-1]) or _FULL.match(word[0])):
        return before + word
    return f"{before} {word}"


def join(words) -> str:
    if not no_spaces():
        return " ".join(words)
    text = ""
    for word in words:
        text = glue(text, word)
    return text


def count(text: str) -> int:
    return len(split(text))


def amount(text: str) -> float:
    """How much was said, in English words."""
    return count(text) / PER_WORD.get(now, 1)


def width(text: str) -> int:
    """How much room a line takes, in Latin letters."""
    return len(text) + len(_FULL.findall(text)) if no_spaces() else len(text)


def per_word(count_of_words: float) -> float:
    """A limit that was measured in English words, in the words of this language."""
    return count_of_words * PER_WORD.get(now, 1)


_NEVER_FIRST = set("ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶーん々ゝゞヽヾン")


def seam(before: str, after: str) -> float:
    """How good a place between two words is to cut a line or a sentence, -1 to 1. In a language with spaces they are all
    alike. In Japanese a word tends to end where hiragana do, and seldom inside a row of katakana or before its own ending."""
    if not no_spaces() or not before or not after:
        return 0
    if _FULL.match(before[-1]) and not _LETTERS.match(before[-1]):
        return 1   # behind a mark
    if after[0] in _NEVER_FIRST:
        return -1
    hiragana, katakana = (lambda c, a=a, b=b: a <= c <= b for a, b in (("\u3041", "\u309f"), ("\u30a1", "\u30ff")))
    if katakana(before[-1]) and katakana(after[0]):
        return -1
    if hiragana(after[0]):
        return 0 if hiragana(before[-1]) else -0.5
    return 0.5 if hiragana(before[-1]) else -0.2


def alone(word: str) -> str:
    """A pattern for a word that is no part of a longer one. Japanese and Chinese have no spaces to tell, and in Korean the
    endings are written on to the word."""
    free = r"(?<!\w)", r"(?!\w)"
    if no_spaces():
        free = tuple("" if _FULL.match(c) else edge for c, edge in ((word[:1], "(?<![A-Za-z0-9])"), (word[-1:], "(?![A-Za-z0-9])")))
    elif now == "ko" and "\uac00" <= word[-1:] <= "\ud7a3":
        free = free[0], ""
    return free[0] + re.escape(word) + free[1]


def plain_words(text: str) -> list[str]:
    """The words of a text in any language but English, for comparing: small letters, no marks."""
    out = []
    for word in split(unicodedata.normalize("NFKC", text or "").casefold()):
        letters = "".join(c for c in word if c.isalnum() or unicodedata.category(c) in ("Mn", "Mc"))
        if letters:
            out.append(letters)
    return out


def on_times(text: str | None, pieces: list[tuple[str, float, float]]) -> list[tuple[str, float, float, bool]]:
    """Japanese or Chinese text as (word, start, end, guessed), from the pieces a model timed. They are parts of words with no
    spaces, so only the text says that "deep" and "learning" are two words and "A" and "PI" are one. A letter that no
    piece has gets the time between its neighbours."""
    heard = []
    for piece, start, end in pieces:
        letters = "".join(piece.split())
        step = (end - start) / max(1, len(letters))
        heard += [(c, start + i * step, start + (i + 1) * step) for i, c in enumerate(letters)]
    words = split(text if text and text.strip() else join(p for p, _, _ in pieces))
    if not heard or not words:
        return []
    letters = "".join(words)
    times: list = [None] * len(letters)
    for i, j, n in difflib.SequenceMatcher(None, [h[0] for h in heard], letters, autojunk=False).get_matching_blocks():
        for k in range(n):
            times[j + k] = heard[i + k][1:]
    out, at, last = [], 0, heard[0][1]
    for w, word in enumerate(words):
        own = [t for c, t in zip(word, times[at:at + len(word)]) if t and c.isalnum()] or [t for t in times[at:at + len(word)] if t]
        at += len(word)
        if own:
            out.append((word, own[0][0], max(own[-1][1], own[0][0]), False))
            last = out[-1][2]
        else:
            after = next((t[0] for t in times[at:] if t), heard[-1][2])
            out.append((word, last, max(last, min(after, last + 0.3)), True))
            last = out[-1][2]
    return out


# ---------------------------------------------------------------- sentences

_ENDS = re.compile(r"""[.?!。！？｡؟…]["')\]»”’）」』]*$""")
_ENDS_GREEK = re.compile(r"""[.?!;\u037e…]["')\]»”’]*$""")
# "Prof." ends no sentence. The list for English is in transcribe_meetings.py: its "no.", "us." and "al." are words elsewhere.
ABBREVIATIONS = {"dr", "prof", "etc", "vs", "fig", "eq"}


def ends_sentence(word: str) -> bool:
    """Whether a word has the mark that ends a sentence, in any language but English."""
    return bool((_ENDS_GREEK if now == "el" else _ENDS).search(word))


# ---------------------------------------------------------------- self-test


def selftest() -> int:
    problems = []

    def check(what, got, want):
        if got != want:
            problems.append(f"{what}: want {want!r}, got {got!r}")

    check("codes", [code_of(s) for s in ("fr", "FR-ca", " French ", "zh_Hans", "Klingon", "")], ["fr", "fr", "fr", "zh", "klingon", ""])
    check("a list", [of_list(t) for t in ("@match: Calc\n@Language: japanese\nlimit", "limit\n", "@language:\n")], ["ja", "en", "en"])
    said = "We say 你好 now。 [unclear] x"
    check("English is Python's own", (split(said), join(said.split()), count(said), width(said), per_word(12), glue("a", "你")),
          (said.split(), said, len(said.split()), len(said), 12, "a 你"))
    with spoken("ja"):
        text = "「今日は、deep learning の API」を使う。A"
        check("Japanese words", split(text), ["「今", "日", "は、", "deep", "learning", "の", "API」", "を", "使", "う。", "A"])
        check("and back", join(split(text)), "「今日は、deep learningのAPI」を使う。A")
        check("the mark of a doubtful turn keeps its space", join(["[unclear]", "今", "日"]), "[unclear] 今日")
        check("a line's room", width("今日 ok"), 7)
        check("a listed word", [re.sub(alone(a), "X", "API関数はAPIsと微分") for a in ("API", "微分", "関数")], ["X関数はAPIsと微分", "API関数はAPIsとX", "APIXはAPIsと微分"])
        check("where to cut", [seam(*p) for p in ("、今", "は今", "今日", "切っ", "プイ", "飛び", "はな")], [1, .5, -.2, -1, -1, -.5, 0])
        check("times by the text", on_times("深いAPI learning。", [("深い", 0, 1), ("A", 1, 1.2), ("PI", 1.2, 1.6), ("lear", 2, 2.4), ("ning", 2.4, 2.8), ("。", 3, 3.4)]),
              [("深", 0, .5, False), ("い", .5, 1, False), ("API", 1, 1.6, False), ("learning。", 2, 2.8, False)])
        check("a letter no piece has", on_times("深鬱い", [("深", 0, 1), ("\ufffd", 1, 1.2), ("い", 2, 3)]),
              [("深", 0, 1, False), ("鬱", 1, 1.3, True), ("い", 2, 3, False)])
        check("without the text", [w for w, *_ in on_times(None, [("今日", 0, 1), ("は。", 1, 2)])], ["今", "日", "は。"])
        check("sentences", [ends_sentence(w) for w in ("う。", "は、", "か？」")], [True, False, True])
        check("words to compare", plain_words("ＡＰＩは、Deep。"), ["api", "は", "deep"])
    with spoken("ko"):
        check("a Korean word with its ending", re.sub(alone("미분"), "X", "미분은 전미분"), "X은 전미분")
    with spoken("ar"):
        check("vowel marks stay with their word", plain_words("مُحَمَّد، نعم؟"), ["مُحَمَّد", "نعم"])
        check("an Arabic question", ends_sentence("نعم؟"), True)
    with spoken("el"):
        check("a Greek question", [ends_sentence(w) for w in ("γιατί;", "γιατί,")], [True, False])
    check("and English again", now, ENGLISH)
    print("FAILED: " + "; ".join(problems) if problems else "OK")
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(selftest())

"""Turn spoken maths in a lecture transcript into LaTeX.

The spoken words stay in each turn's `text`, and in the Markdown and SRT.
This module writes `math` (the same turn with formulas as $...$) and
`math_spans` (which spoken words each formula replaces) so Lectures can
render the notation and still seek to the original words.

    python3 math_latex.py transcript.json          annotate that JSON in place
    python3 math_latex.py --text "x squared"       print the converted line

Every lecture comes through here, whatever its subject, so a formula is written only where the
words leave no doubt. "Three times a week", "U of T", "x one plus x two" and a square root that may
or may not reach past the next plus stay as they were said.

The app has the same rules in app/math.swift, for transcripts without `math`. Change both together.
"""

from __future__ import annotations

import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path

MATH_VERSION = 3
# A finished lecture keeps the formulas that this version or a later one wrote. The nightly run would
# otherwise write every old transcript again after a change here. The app shows them from it on too.
KEPT_VERSION = 2

_PUNCT = re.compile(r"^(.*?)([.,;:!?]+)?$")
_NUM_VAR = re.compile(r"^(\d+(?:\.\d+)?)([A-Za-z])$")
_NUMBER = re.compile(r"^\d+(?:\.\d+)?$")
_LETTER = re.compile(r"^[A-Za-z]$")

# Isolated letters that are English words unless the surrounding tokens are maths.
_ENGLISH_LETTERS = {"a", "i"}
# What follows "a" or "i" when it is a variable: "b times a is", not "three times a week".
_AFTER_A = {
    "squared", "cubed", "plus", "minus", "times", "over", "divided", "equals", "equal", "is", "less",
    "greater", "to", "raised", "all", "and", "or", "are", "so", "then", "in", "we", "which", "if", "for",
    "that", "because", "but", "when", "where", "as", "from", "by", "with", "on", "at", "of", "will",
    "would", "was", "goes", "gives", "becomes", "here", "okay", "ok", "right",
}
_AFTER_I = {
    "squared", "cubed", "plus", "minus", "times", "over", "divided", "equals", "equal", "is", "less",
    "greater", "to", "raised", "all", "and", "or", "from", "goes",
}
_AFTER_CAPITAL_I = {"squared", "cubed", "plus", "minus", "times", "over", "divided", "equals", "is", "raised"}
_DETERMINER_NOUNS = {
    "function", "functions", "number", "numbers", "product", "lot", "bit",
    "few", "couple", "limit", "rule", "proof", "graph", "line", "lines",
    "point", "constant", "variable", "factor", "term", "root", "roots",
    "power", "fraction", "minute", "second", "hour", "day", "off", "away",
}

_GREEK = {
    "alpha": r"\alpha", "beta": r"\beta", "gamma": r"\gamma", "delta": r"\delta",
    "epsilon": r"\epsilon", "theta": r"\theta", "lambda": r"\lambda", "mu": r"\mu",
    "pi": r"\pi", "sigma": r"\sigma", "phi": r"\phi", "psi": r"\psi", "omega": r"\omega",
    "rho": r"\rho", "tau": r"\tau", "eta": r"\eta", "kappa": r"\kappa", "nu": r"\nu",
}

_FUNCS = {
    "sine": r"\sin", "sin": r"\sin",
    "cosine": r"\cos", "cos": r"\cos",
    "tangent": r"\tan", "tan": r"\tan",
    "secant": r"\sec", "sec": r"\sec",
    "cosecant": r"\csc", "csc": r"\csc",
    "cotangent": r"\cot", "cot": r"\cot",
    "arcsin": r"\arcsin", "arccos": r"\arccos", "arctan": r"\arctan",
    "log": r"\log", "ln": r"\ln", "exp": r"\exp",
}
# Bare names that are also ordinary lecture English ("tangent line", "secant line").
_FUNCS_NEED_OF = {"tangent", "tan", "secant", "sec", "cosecant", "csc", "cotangent", "cot"}

_ORDINALS = {
    "first": "1", "second": "2", "third": "3", "fourth": "4", "fifth": "5",
    "sixth": "6", "seventh": "7", "eighth": "8", "ninth": "9", "tenth": "10",
}
_FRACTIONS = {**{w: n for w, n in _ORDINALS.items() if w not in {"first", "second"}}, "half": "2", "quarter": "4"}
_NUMBER_WORDS = {
    "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
    "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10",
    "eleven": "11", "twelve": "12",
}

# A number before one of these is only the start of a number: "two hundred", "five point three", "two thirds".
_NUMBER_GOES_ON = {
    "hundred", "thousand", "million", "billion", "trillion", "dozen", "point", "half", "halves", "quarter",
    "quarters", "thirds", "fourths", "fifths", "sixths", "sevenths", "eighths", "ninths", "tenths",
    "hundredths", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
}
# ... and one after these is only the end of it: "twenty five".
_NUMBER_BEFORE = {
    "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty",
    "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million", "billion",
    "trillion", "point",
}
# A mark on the letter before it, which has no notation here: "x sub one", "f prime of x".
_LETTER_MARKS = {"sub", "subscript", "prime", "inverse", "nought", "naught", "hat", "bar", "tilde", "dot", "star"}
# The letter or number after these is a name: "vitamin c", "section b at 3", "chapter 4 over the break".
_LABELS = {
    "plan", "plans", "vitamin", "vitamins", "option", "options", "section", "sections", "group", "groups",
    "type", "types", "grade", "grades", "part", "parts", "question", "questions", "appendix", "exhibit",
    "figure", "figures", "table", "tables", "building", "room", "rooms", "hepatitis", "team", "teams",
    "class", "version", "item", "items", "chapter", "chapters", "page", "pages", "week", "weeks", "unit",
    "units", "lecture", "lectures", "problem", "problems", "exercise", "exercises", "step", "steps",
    "slide", "slides", "lab", "day", "level", "phase", "stage", "block",
    "gate", "platform", "recitation", "seat", "seed", "session", "verse", "verses",
}
_UNITS = {
    "second", "seconds", "minute", "minutes", "hour", "hours", "day", "days", "week", "weeks", "month",
    "months", "year", "years", "semester", "semesters", "weekend", "weekends", "percent", "degree",
    "degrees", "point", "points", "dollar", "dollars", "people", "students", "mile", "miles", "kilometers",
    "kilometres", "page", "pages", "bucks", "times",
}
# "Go from b to the second floor" has no power in it.
_COUNTED = _UNITS | {
    "floor", "row", "column", "one", "ones", "half", "person", "question", "problem", "part", "chapter",
    "section", "line", "group", "team", "time", "level", "step", "slide", "edition", "item", "class",
    "lecture", "grade", "round", "place", "quarter", "generation", "student", "other", "others", "thing",
    "things", "case", "cases", "example", "examples", "side", "end", "option", "party", "period", "stage",
}
# These name a formula that ends before the equals sign: "the derivative of x squared equals 2x".
_MADE_OF = {
    "antiderivative", "average", "conjugate", "cube", "curl", "degree", "derivative", "derivatives",
    "determinant", "dimension", "divergence", "expectation", "gradient", "integral", "inverse", "limit",
    "magnitude", "mean", "median", "modulus", "norm", "probability", "rank", "reciprocal", "square", "trace",
    "transpose", "variance",
}
# The number after a month is a day: "from March 3 to the ninth".
_MONTHS = {
    "april", "august", "december", "february", "january", "july", "june", "march", "may", "november",
    "october", "september",
}
# The "to" after one of these is its own: "add y to the x axis", "go from b to the fourth".
_TO_VERBS = {
    "add", "added", "adding", "adds", "applied", "apply", "attach", "attached", "change", "changed", "changes",
    "changing", "compare", "compared", "compares", "comparing", "connect", "connected", "connects", "from",
    "go", "goes", "going", "map", "mapped", "maps", "move", "moved", "moves", "moving", "relate", "relates",
    "send", "sends", "sent", "went",
}
# "X to the y axis" is no power.
_AXES = {
    "axes", "axis", "chord", "chromosome", "chromosomes", "component", "coordinate", "coordinates",
    "direction", "key", "node", "note", "plane", "position", "string", "vertex",
}
# Pi is a kind of these, and the number before it counts them: "two pi bonds".
_PI_NOUNS = {
    "bond", "bonding", "bonds", "day", "days", "electron", "electrons", "meson", "mesons", "orbital",
    "orbitals", "system", "systems",
}
# "P of A given B": what is inside the brackets goes on after the first letter.
_EVENTS = {
    "e", "expectation", "p", "pr", "probability",
}
# "I prefer x over y" divides nothing.
_CHOICES = {
    "choose", "chooses", "chose", "chosen", "favor", "favors", "favour", "favours", "pick", "picked", "picks",
    "prefer", "preferred", "prefers",
}
# A root of an equation, not of the number after it: "the root x".
_ONE_ROOT = {
    "a", "double", "each", "every", "first", "one", "other", "second", "that", "the", "third", "this",
}
_SUMS = {"sum", "summation", "product"}
# Greek letters that are plain words too: "the beta version", "delta airlines", "omega three".
_GREEK_WORDS = {"alpha", "beta", "gamma", "delta", "sigma", "omega", "pi"}
# Letters that stand for something without a formula around them, after a number (3x, not 5k) and before "of" and a number.
_AFTER_NUMBER = set("hnrtuvwxyz")
_FUNCTION_LETTERS = set("fghprsvxy")
_FUNCTIONS_AT = {"f", "g", "h", "sine", "sin", "cosine", "cos", "tangent"}
# Put in a formula that can be read in two ways. It is never shown.
_UNSURE = "\0"

_STOP = {
    "the", "a", "an", "of", "and", "or", "to", "in", "on", "for", "with", "is",
    "are", "was", "were", "be", "this", "that", "it", "we", "you", "i", "as",
    "so", "if", "then", "than", "from", "by", "at", "its", "it's", "that's",
    "there's", "here", "there", "what", "which", "when", "where", "who",
    "because", "about", "into", "over", "under", "after", "before", "just",
    "also", "very", "really", "some", "any", "each", "every", "both", "all",
    "not", "no", "yes", "do", "does", "did", "can", "could", "would", "should",
    "will", "have", "has", "had", "been", "being", "our", "their", "my",
    "your", "his", "her", "them", "they", "he", "she", "but", "how", "why",
    "these", "those", "such", "same", "other", "another", "more", "most",
    "less", "least", "only", "even", "still", "already", "now", "well",
    "okay", "ok", "um", "uh", "like", "let", "let's", "lets", "going",
    "goes", "go", "get", "got", "make", "see", "look", "take", "say",
    "said", "says", "want", "need", "know", "think", "called", "what's",
}
# What can follow a number that ends a formula. Any other word is what the number counts:
# "log 3 entries", "4 over 3 seasons", "up to the fourth string".
_GOES_ON = (_STOP - {"of", "after", "another", "other", "more", "most", "same", "such"}) | {
    "becomes", "cubed", "d", "divided", "dt", "dx", "dy", "equal", "equals", "evaluated", "factorial", "gives",
    "means", "minus", "over", "plus", "raised", "right", "squared", "term", "terms", "times",
}

# Only these, a letter and a number matter to _spans_in as the next word. Nearly every word of a lecture is another one.
_STARTERS = _SUMS | set(_GREEK) | set(_FUNCS) | set(_NUMBER_WORDS) | {
    "the", "minus", "negative", "square", "cube", "nth", "absolute", "limit", "quantity", "d", "dx", "dy", "root",
    "given", "and", "or", "intersect", "union",
}


@dataclass
class Tok:
    raw: str
    word: str   # in small letters, to compare
    said: str   # as it is written
    punct: str
    index: int


@dataclass
class Span:
    start: int  # inclusive token index
    end: int    # exclusive
    latex: str


def tokenize(text: str) -> list[Tok]:
    toks: list[Tok] = []
    for i, raw in enumerate(text.split()):
        m = _PUNCT.match(raw)
        body, punct = (m.group(1), m.group(2) or "") if m else (raw, "")
        toks.append(Tok(raw=raw, word=body.lower(), said=body, punct=punct, index=i))
    return toks


def _is_plain_number(tok: Tok | None) -> bool:
    return tok is not None and bool(_NUMBER.match(tok.word) or tok.word in _NUMBER_WORDS)


def _is_letter(tok: Tok) -> bool:
    return bool(_LETTER.match(tok.word))


def _atom_latex(tok: Tok) -> str | None:
    if _NUM_VAR.match(tok.word) or _NUMBER.match(tok.word) or _is_letter(tok):
        return tok.said
    return _NUMBER_WORDS.get(tok.word) or _GREEK.get(tok.word)


_RELOPS = (
    (("is", "less", "than", "or", "equal", "to"), r"\leq"),
    (("less", "than", "or", "equal", "to"), r"\leq"),
    (("is", "greater", "than", "or", "equal", "to"), r"\geq"),
    (("greater", "than", "or", "equal", "to"), r"\geq"),
    (("is", "equal", "to"), "="),
    (("equal", "to"), "="),
    (("equals",), "="),
    (("is", "less", "than"), "<"),
    (("less", "than"), "<"),
    (("is", "greater", "than"), ">"),
    (("greater", "than"), ">"),
)


class Parser:
    """Reads the words between two punctuation marks."""

    def __init__(self, toks: list[Tok], paused: bool = False):
        self.toks = toks
        self.paused = paused  # something was said before the first word
        self.n = len(toks)
        # What parse_factor found at each word. A minus is tried before it is read, so
        # without this every one inside another doubles the work.
        self.factors: dict[int, tuple[str, int] | None] = {}

    def peek(self, i: int) -> Tok | None:
        return self.toks[i] if 0 <= i < self.n else None

    def word(self, i: int) -> str:
        t = self.peek(i)
        return t.word if t else ""

    def match_words(self, i: int, words: tuple[str, ...]) -> int | None:
        for k, w in enumerate(words):
            if self.word(i + k) != w:
                return None
        return i + len(words)

    def is_letter(self, i: int) -> bool:
        t = self.peek(i)
        return t is not None and _is_letter(t)

    def is_number(self, i: int) -> bool:
        return _is_plain_number(self.peek(i))

    def is_variable(self, i: int) -> bool:
        """This letter stands for something. "a" can also be the article and "I" the speaker, "x" before a
        number can be a numbered variable, and one before "prime" or "sub" goes on."""
        if not self.is_letter(i) or self.is_number(i + 1) or self.word(i + 1) in _LETTER_MARKS:
            return False
        if self.match_words(i + 1, ("double", "prime")) or self.match_words(i + 1, ("plus", "plus")):
            return False
        if self.word(i) not in _ENGLISH_LETTERS or i + 1 == self.n:
            return True
        after = _AFTER_A if self.word(i) == "a" else _AFTER_CAPITAL_I if self.toks[i].said == "I" else _AFTER_I
        return (self.word(i + 1) in after or self.is_letter(i + 1) or bool(_NUM_VAR.match(self.word(i + 1)))
                or self.word(i + 1) in _FUNCS or self.word(i + 1) in _GREEK)

    def is_marked(self, i: int) -> bool:
        """The letter here goes on: "x one", "mu 0", "epsilon naught", "theta dot"."""
        return self.is_number(i + 1) or self.word(i + 1) in _LETTER_MARKS

    def is_whole_number(self, i: int, fraction: bool = False) -> bool:
        """This number is said in one word. With fraction, "one fourth" may follow, which the caller reads."""
        if not self.is_number(i) or self.is_number(i + 1):
            return False
        nxt = self.word(i + 1)
        if nxt in _NUMBER_GOES_ON and not (fraction and nxt in _FRACTIONS):
            return False
        return not (nxt == "and" and self.word(i + 2) in {"a", "one"} and self.word(i + 3) in _FRACTIONS)

    def starts_function(self, i: int) -> bool:
        w = self.word(i)
        if w in _FUNCS:
            return True
        if i + 2 >= self.n or not (self.is_letter(i) or _NUM_VAR.match(w)):
            return False
        return self.word(i + 1) == "of" or (self.word(i + 1) == "at" and w[-1] in _FUNCTIONS_AT)

    def parse_delta(self, i: int) -> tuple[str, int] | None:
        if self.word(i) != "delta":
            return None
        if self.is_variable(i + 1):
            return rf"\Delta {self.toks[i + 1].said}", i + 2
        if self.is_letter(i + 1) and self.word(i + 1) not in _ENGLISH_LETTERS:
            return None  # "delta x one"
        if self.is_marked(i):
            return None
        return r"\Delta", i + 1

    def parse_atom(self, i: int, fraction: bool = False) -> tuple[str, int] | None:
        if i >= self.n:
            return None
        if self.word(i) == "delta":
            return self.parse_delta(i)
        if self.is_letter(i) and not self.is_variable(i):
            return None
        if self.is_number(i) and not self.is_whole_number(i, fraction):
            return None
        if self.word(i) in _GREEK and self.is_marked(i):
            return None
        latex = _atom_latex(self.toks[i])
        if latex is not None:
            return latex, i + 1
        if self.word(i) in _FUNCS and self.word(i + 1) in {"squared", "cubed"}:
            return _FUNCS[self.word(i)], i + 1
        return None

    def parse_exponent(self, i: int, named: bool = False) -> tuple[str, int] | None:
        """Exponent after 'to the power of' / 'raised to': n, 1/n, -1/4, m."""
        j = i
        sign = ""
        if self.word(j) in {"negative", "minus"}:
            sign = "-"
            j += 1
        left = self.parse_atom(j, fraction=True)
        # one over n, 1 over n
        if left and self.word(left[1]) == "over":
            right = self.parse_atom(left[1] + 1)
            if right:
                # "x to the n over n factorial", "e to the minus E over k T": where the exponent ends is not said.
                sure = (sign or self.word(i - 1) in {"power", "of"} or left[0] == "1"
                        or (self.is_number(j) and self.is_number(left[1] + 1)))
                more = not sure or self._joins_product(right[1]) or self.word(right[1]) == "factorial"
                return rf"{sign}\frac{{{left[0]}}}{{{right[0]}}}" + (_UNSURE if more else ""), right[1]
        # "one fourth" / "negative one fourth"
        if left and self.is_number(j) and self.word(left[1]) in _FRACTIONS:
            return rf"{sign}\frac{{{left[0]}}}{{{_FRACTIONS[self.word(left[1])]}}}", left[1] + 1
        named = named or self.word(i - 1) in {"power", "of"}
        if self.word(j) in _ORDINALS or self.is_number(j):  # "x to the fourth", "two to the ten"
            exp = _ORDINALS.get(self.word(j)) or (left[0] if left else "")
            k = j + 1
            if self.word(j) in _ORDINALS and self.word(k) == "power":
                named, k = True, k + 1
            if not exp or (not named and (not self._ends_exponent(k) or (exp == "1" and not sign))):
                return None
            return sign + exp, k
        if left and (named or not (self.word(left[1]) in _AXES or self._is_counted(left[1]))):
            return sign + left[0], left[1]
        return None

    def _is_counted(self, k: int) -> bool:
        """"To the second floor", "to the ten times a week", but not "to the ten times x"."""
        return self.word(k) in _COUNTED and not (self.word(k) == "times" and self.parse_factor(k + 1))

    def _ends_exponent(self, k: int) -> bool:
        """The number before this word can be an exponent, and is not a place or a count: "to the fourth string"."""
        w = self.word(k)
        if self._is_counted(k):
            return False
        return (k >= self.n or w in _GOES_ON or w in _GREEK or w in _FUNCS or self.is_letter(k)
                or bool(_NUM_VAR.match(w)))

    def _goes_to(self, start: int, j: int) -> bool:
        """The "to" at j is not a power of what began at start: "from March 3 to the ninth"."""
        prev, before = self.word(start - 1), self.word(start - 2)
        if prev in _TO_VERBS or before in _TO_VERBS:
            return True
        if self.is_number(start) and (prev in _MONTHS or prev in _LABELS):
            return True
        # "from the n equals 3 to the n equals 2 level"
        return prev == "equals" and before == self.word(j + 2) and self.match_relop(j + 3) is not None

    def _ends_alone(self, k: int) -> bool:
        """One letter that nothing belongs to: the y of "e to the x plus y", not of "x to the n plus y to the n"."""
        return (self.is_letter(k) and self.word(k) != "c" and not self._can_juxtapose(k + 1)
                and self.word(k + 1) not in {"to", "raised", "squared", "cubed", "times", "of", "at"})

    def _apply_powers(self, latex: str, j: int, start: int) -> tuple[str, int]:
        while j < self.n:
            w = self.word(j)
            if w == "squared":
                # "a squared product" is English
                if self.word(j + 1) in _DETERMINER_NOUNS:
                    break
                latex = _power(latex, "2")
                j += 1
                continue
            if w == "cubed":
                latex = _power(latex, "3")
                j += 1
                continue
            exp_at = None
            if w == "to" and self.word(j + 1) == "the":
                k = j + 2
                if self.word(k) == "power":
                    k += 1
                    if self.word(k) == "of":
                        k += 1
                exp_at = None if k == j + 2 and self._goes_to(start, j) else k
            elif w == "raised" and self.word(j + 1) == "to":
                k = j + 2
                if self.word(k) == "the":
                    k += 1
                if self.word(k) == "power":
                    k += 1
                    if self.word(k) == "of":
                        k += 1
                exp_at = k
            if exp_at is not None:
                exp = self.parse_exponent(exp_at, named=latex == "10" and self.word(start - 1) == "times")  # 6 times 10 to the 23 atoms
                if exp:
                    power, j = exp
                    natural = latex == "e"
                    if natural:  # "e to the i pi", "e to the minus r t"
                        power, j = self._with_factors(power, j)
                    # "x to the n minus one" has the one in the exponent, "e to the x plus c" does not.
                    op = self._take_op(j) if self.is_letter(j - 1) else None
                    more = (self._joins_product(j) or self.word(j) in {"squared", "cubed"}
                            or (op and (self.is_number(j + 1) or self._ends_alone(op[1])))
                            or (natural and self._take_div(j) is not None))
                    latex = _power(latex, power) + (_UNSURE if more else "")
                    continue
            break
        return latex, j

    def root_starts(self, i: int) -> tuple[str, int] | None:
        """The root sign and where the words under it begin."""
        j = i + 1 if self.word(i) == "the" else i
        if self.word(j) == "square" and self.word(j + 1) in {"root", "roots"}:
            # plural "square roots" with no argument stays English
            if self.word(j + 1) == "roots" and self.word(j + 2) != "of":
                return None
            sign, k = r"\sqrt", j + 2
        elif self.word(j) == "cube" and self.word(j + 1) == "root":
            sign, k = r"\sqrt[3]", j + 2
        elif self.word(j) == "nth" and self.word(j + 1) == "root":
            sign, k = r"\sqrt[n]", j + 2
        elif self.word(j) == "n" and self.word(j + 1) == "th" and self.word(j + 2) == "root":
            sign, k = r"\sqrt[n]", j + 3
        else:
            return None
        return sign, k + 1 if self.word(k) == "of" else k

    def parse_sqrt(self, i: int) -> tuple[str, int] | None:
        root = self.root_starts(i)
        inner = root and self.parse_factor(root[1])
        if not inner:
            return None
        latex, j = rf"{root[0]}{{{inner[0]}}}", inner[1]
        # How far the root reaches is not said: "the square root of x plus one", "... of k over m".
        op = self._take_op(j)
        more = self._can_juxtapose(j) or self.word(j) == "times" or (op and not self.root_starts(op[1]))
        div = self._take_div(j)
        if div is not None and not (inner[0].isdigit() and self.is_number(div)):
            more = True
        return latex + (_UNSURE if more else ""), j

    def parse_sigma(self, i: int) -> tuple[str, int] | None:
        """The sum from i equals one to n of i squared; the sum as i goes from one to n of i squared."""
        j = i + 1 if self.word(i) == "the" else i
        if self.word(j) not in {"sum", "summation"}:
            return None
        if self.word(j + 1) == "from" and self.is_letter(j + 2):
            var, rel = j + 2, self.match_relop(j + 3)
            low = rel[1] if rel and rel[0] == "=" else None
        elif self.word(j + 1) == "as" and self.is_letter(j + 2) and self.match_words(j + 3, ("goes", "from")):
            var, low = j + 2, j + 5
        else:
            return None
        start = self.parse_atom(low) if low else None
        if not start or self.word(start[1]) != "to":
            return None
        end = (r"\infty", start[1] + 2) if self.word(start[1] + 1) == "infinity" else self.parse_atom(start[1] + 1)
        while end and self.word(end[1]) in {"plus", "minus"}:
            more = self.parse_atom(end[1] + 1)
            end = more and (f"{end[0]} {'+' if self.word(end[1]) == 'plus' else '-'} {more[0]}", more[1])
        if not end or self.word(end[1]) != "of":
            return None
        body = self.parse_term(end[1] + 1)
        if not body:
            return None
        # Whether "of i squared plus one" ends before the plus is not said.
        more = self._take_op(body[1]) or self._take_div(body[1]) is not None
        return (rf"\sum_{{{self.toks[var].said} = {start[0]}}}^{{{end[0]}}} {body[0]}" + (_UNSURE if more else ""), body[1])

    def parse_abs(self, i: int) -> tuple[str, int] | None:
        j = i
        if self.word(j) == "the":
            j += 1
        if self.word(j) == "absolute" and self.word(j + 1) in {"value", "values"}:
            k = j + 2
            if self.word(k) == "of":
                k += 1
            inner = self.parse_sum(k)
            if not inner:
                return None
            return rf"|{inner[0]}|", inner[1]
        return None

    def parse_deriv(self, i: int) -> tuple[str, int] | None:
        if self.word(i) == "d" and self.word(i + 1) == "by" and self.word(i + 2) in {"dx", "dt", "dy"}:
            var = self.word(i + 2)[1]
            j = i + 3
            if self.word(j) == "of":
                j += 1
            inner = self.parse_arith(j)
            if not inner:
                return rf"\frac{{d}}{{d{var}}}", j
            return rf"\frac{{d}}{{d{var}}}({inner[0]})", inner[1]
        if self.word(i) == "d" and self.word(i + 1) in {"dx", "dt"}:
            var = self.word(i + 1)[1]
            j = i + 2
            if self.word(j) == "of":
                j += 1
            inner = self.parse_arith(j)
            if not inner:
                return None
            return rf"\frac{{d}}{{d{var}}}({inner[0]})", inner[1]
        if self.word(i) in {"dy", "dx"} and self.word(i + 1) == "by" and self.word(i + 2) in {"dx", "dy", "dt"}:
            return rf"\frac{{{self.word(i)}}}{{{self.word(i + 2)}}}", i + 3
        return None

    def parse_func(self, i: int) -> tuple[str, int] | None:
        w = self.word(i)
        name = None
        coeff = ""
        m = _NUM_VAR.match(w)
        trig = w in _FUNCS
        if trig:
            name = _FUNCS[w]
        elif m and m.group(2) not in _ENGLISH_LETTERS:
            coeff, name = m.group(1), self.toks[i].said[-1]
        elif self.is_letter(i):
            name = self.toks[i].said
        else:
            return None
        j = i + 1
        if self.word(j) == "of" or (self.word(j) == "at" and (w if trig else w[-1]) in _FUNCTIONS_AT):
            arg = self.parse_arg(j + 1, product=trig)
            if not arg:
                return None
            body, k = arg
            # "cosine of pi over two" → cos(π/2); not "f of x over delta x"
            if trig:
                div = self._take_div(k)
                if div is not None:
                    den = self.parse_factor(div)
                    if den:
                        more = self._joins_product(den[1])  # "cosine of pi over 2 n"
                        body = rf"\frac{{{body}}}{{{den[0]}}}" + (_UNSURE if more else "")
                        k = den[1]
            core = f"{name}({body})"
            return (f"{coeff}{core}" if coeff else core), k
        # "sine x", "sin 0", "cosine pi"
        if trig and w not in _FUNCS_NEED_OF:
            arg = self.parse_factor(j)
            if arg:
                body, k = self._with_factors(*arg)
                return f"{name}({body})", k
        return None

    def parse_arg(self, i: int, product: bool) -> tuple[str, int] | None:
        """Argument of f of … . 'negative x' stays inside; a following function does not.
        With product, "omega t" is one argument."""
        sign = ""
        j = i
        if self.word(j) in {"negative", "minus"}:
            sign = "-"
            j += 1
        first = self.parse_factor(j)
        if not first:
            return None
        latex, j = self._with_factors(*first) if product else first
        if self._joins_product(j):
            latex += _UNSURE  # "f of x y"
        if sign:
            latex = f"-{latex}" if not latex.startswith("-") else latex
        while j < self.n and self.word(j) in {"plus", "minus"}:
            if self.starts_function(j + 1) or (self.starts_function(j + 2) and self._can_juxtapose(j + 2)):
                break  # "f of x plus 2 g of x"
            if self.match_words(j, ("plus", "or", "minus")):
                latex += _UNSURE  # inside the brackets or after them
                break
            op = "+" if self.word(j) == "plus" else "-"
            nxt = self.parse_factor(j + 1)
            if nxt and product:
                nxt = self._with_factors(*nxt)  # "k x minus omega t"
            if not nxt:
                break
            if self.word(nxt[1]) in {"times", "over", "divided"}:
                latex += _UNSURE if product else ""  # "sine of x plus y over 2"
                break
            if nxt[1] == j + 2 and self.word(j + 1) in {"c", "k", "l"}:
                latex += _UNSURE  # "F of x plus C" adds it to the function, "f of x plus h" does not
                break
            latex = f"{latex} {op} {nxt[0]}"
            j = nxt[1]
        return latex, j

    def parse_factor(self, i: int) -> tuple[str, int] | None:
        if i >= self.n:
            return None
        if i in self.factors:
            return self.factors[i]
        sign = ""
        j = i
        if self.word(j) in {"minus", "negative"} and self.parse_factor(j + 1):
            # unary minus, but not a binary minus after a completed term (caller handles that)
            sign = "-"
            j += 1
        got = None
        for trial in (self.parse_deriv, self.parse_abs, self.parse_sqrt, self.parse_sigma, self.parse_func, self.parse_atom):
            got = trial(j)
            if got:
                break
        if not got and self.word(j) == "quantity":
            inner = self.parse_arith(j + 1)
            if inner and ("+" in inner[0] or "-" in inner[0]):
                # Where the quantity ends is not said: "x plus h squared", "x plus one over two".
                more = (any(s in inner[0] for s in ("^", r"\cdot", r"\frac")) or self._take_div(inner[1]) is not None
                        or self.word(inner[1]) == "times")
                got = rf"({inner[0]})" + (_UNSURE if more else ""), inner[1]
        if got:
            latex, k = self._apply_powers(got[0], got[1], j)
            got = sign + latex, k
        self.factors[i] = got or None
        return self.factors[i]

    def parse_term(self, i: int) -> tuple[str, int] | None:
        first = self.parse_factor(i)
        if not first:
            return None
        latex, j = first
        while j < self.n:
            w = self.word(j)
            if w == "times":
                nxt = self.parse_factor(j + 1)
                if not nxt:
                    break
                latex = rf"{latex} \cdot {nxt[0]}"
                j = nxt[1]
                # "two times a b"
                while self._can_juxtapose(j):
                    more = self.parse_factor(j)
                    if not more:
                        break
                    latex = rf"{latex} {more[0]}"
                    j = more[1]
                continue
            if self._can_juxtapose(j):
                nxt = self.parse_factor(j)
                if not nxt:
                    break
                latex = _product(latex, nxt[0])
                j = nxt[1]
                continue
            break
        return latex, j

    def _can_juxtapose(self, j: int) -> bool:
        """The word here is multiplied with the one before it: 2x, m a, 2 pi r. Two numbers never are."""
        if j <= 0 or j >= self.n:
            return False
        left, right = self.toks[j - 1], self.toks[j]
        if not (_is_plain_number(left) or _is_letter(left) or _NUM_VAR.match(left.word) or left.word in _GREEK):
            return False
        return self.starts_function(j) or self.is_variable(j) or right.word in _GREEK

    def _joins_product(self, j: int) -> bool:
        """The letter here belongs to the exponent or argument before it. A function or a "d x" starts anew."""
        return self._can_juxtapose(j) and not self.starts_function(j) and self.word(j) != "d"

    def _with_factors(self, latex: str, j: int) -> tuple[str, int]:
        while self._joins_product(j):
            nxt = self.parse_factor(j)
            if not nxt:
                break
            latex, j = _product(latex, nxt[0]), nxt[1]
        return latex, j

    def parse_denom(self, i: int) -> tuple[str, int] | None:
        first = self.parse_term(i)
        if not first:
            return None
        latex, j = first
        # "x plus one all squared" is one denominator; "a squared plus y squared" is not.
        k = j
        grouped = False
        while k < self.n and self.word(k) in {"plus", "minus"}:
            nxt = self.parse_term(k + 1)
            if not nxt:
                break
            k = nxt[1]
            if self.word(k) == "all" and self.word(k + 1) in {"squared", "cubed"}:
                grouped = True
                break
            if self._take_div(k) is not None or self.match_relop(k):
                break
        if grouped:
            while j < self.n and self.word(j) in {"plus", "minus"}:
                nxt = self.parse_term(j + 1)
                if not nxt:
                    break
                op = "+" if self.word(j) == "plus" else "-"
                latex = f"{latex} {op} {nxt[0]}"
                j = nxt[1]
        if self.word(j) == "all" and self.word(j + 1) in {"squared", "cubed"}:
            latex = _power(f"({latex})", "2" if self.word(j + 1) == "squared" else "3")
            j += 2
        elif self.word(j) in {"squared", "cubed"}:
            latex, j = self._apply_powers(latex, j, i)
        return latex, j

    def _take_div(self, j: int) -> int | None:
        if self.word(j) == "over":
            return j + 1
        if self.word(j) == "divided" and self.word(j + 1) == "by":
            return j + 2
        return None

    def _take_op(self, j: int) -> tuple[str, int] | None:
        if self.match_words(j, ("plus", "or", "minus")):
            return r"\pm", j + 3
        return {"plus": ("+", j + 1), "minus": ("-", j + 1)}.get(self.word(j))

    def _take_whole_div(self, j: int) -> int | None:
        """"All over two a": what is divided is everything before it."""
        return j + 2 if self.word(j) == "all" and self.word(j + 1) == "over" else None

    def parse_sum(self, i: int) -> tuple[str, int] | None:
        first = self.parse_term(i)
        if not first:
            return None
        latex0, j = first
        # "sine x all squared" — a single term raised as a whole
        if self.word(j) == "all" and self.word(j + 1) in {"squared", "cubed"}:
            latex0 = _power(f"({latex0})", "2" if self.word(j + 1) == "squared" else "3")
            j += 2
        parts = [latex0]
        ops: list[str] = []
        divided: list[int] = []  # the parts that are a fraction
        grouped = False
        # term-level fractions: "x squared over a squared"
        j = self._divide_last(parts, divided, j)
        while True:
            while j < self.n:
                op = self._take_op(j)
                if not op:
                    break
                if op[0] == r"\pm":
                    both = self.parse_plus_minus(_joined(parts, ops), op[1])
                    if both:
                        return both
                    if self.word(op[1]) == "root":
                        return _joined(parts, ops) + _UNSURE, j
                    break
                nxt = self.parse_term(op[1])
                if not nxt:
                    break
                ops.append(op[0])
                parts.append(nxt[0])
                j = self._divide_last(parts, divided, nxt[1])
            latex = _joined(parts, ops)
            # "a plus b all squared"
            if self.word(j) != "all" or self.word(j + 1) not in {"squared", "cubed"}:
                break
            latex = _power(f"({latex})", "2" if self.word(j + 1) == "squared" else "3") + (_UNSURE if grouped else "")
            j += 2
            if not self._take_op(j):
                break
            # "x plus h all squared minus x squared"
            parts, ops, divided, grouped = [latex], [], [], True
        if len(divided) == 1 and 0 < divided[0] < len(parts) - 1:
            latex += _UNSURE  # "x plus one over x plus two"
        # "four x plus one divided by …" — division after a sum belongs to the whole sum
        div = self._take_div(j) if ops else None
        whole = self._take_whole_div(j)
        den = self.parse_denom(div or whole) if div or whole else None
        if den:
            # "x minus one all over x plus one": where what is under the bar ends is not said
            latex = rf"\frac{{{latex}}}{{{den[0]}}}" + (_UNSURE if whole and self._take_op(den[1]) else "")
            j = den[1]
        elif ops and parts[-1].startswith(r"\frac") and not any(p.startswith(r"\frac") for p in parts[:-1]):
            latex, j = self._lift_last_fraction(parts, ops, j)
        latex, j = self._lift_difference_quotient(latex, j)
        return latex, j

    def _divide_last(self, parts: list[str], divided: list[int], j: int) -> int:
        """Puts the last part over what follows "over", and returns where that ends."""
        div = self._take_div(j)
        den = self.parse_denom(div) if div is not None else None
        if not den:
            return j
        # "4 over 3 pi r cubed" has r cubed beside the fraction, "1 over 2 pi r" has r under it.
        more = _NUMBER.match(parts[-1].lstrip("-")) and self.is_number(div) and self._can_juxtapose(div + 1)
        parts[-1] = rf"\frac{{{parts[-1]}}}{{{den[0]}}}" + (_UNSURE if more else "")
        divided.append(len(parts) - 1)
        return den[1]

    def parse_plus_minus(self, before: str, i: int) -> tuple[str, int] | None:
        """What follows "plus or minus". The roots of a quadratic are read as one fraction with the whole
        sum under the root. Any other sum or division after it can be read in two ways."""
        root = self.root_starts(i)
        first = self.parse_term(root[1] if root else i)
        if not first:
            return None
        inner, j = first
        op = self._take_op(j) if root else None
        summed = False
        while op and op[0] != r"\pm":
            nxt = self.parse_term(op[1])
            if not nxt:
                return before + _UNSURE, j
            inner, j, summed = f"{inner} {op[0]} {nxt[0]}", nxt[1], True
            op = self._take_op(j)
        latex = rf"{before} \pm " + (rf"{root[0]}{{{inner}}}" if root else inner)
        div, whole = self._take_div(j), self._take_whole_div(j)
        den = self.parse_denom(div or whole) if div or whole else None
        negative = before.startswith("-")
        sure = (den or not summed) and (whole or not den or negative) and not (den and self._take_op(den[1]))
        if den:
            latex, j = rf"\frac{{{latex}}}{{{den[0]}}}", den[1]
        return latex + ("" if sure else _UNSURE), j

    def _lift_last_fraction(self, parts: list[str], ops: list[str], j: int) -> tuple[str, int]:
        last = parts[-1]
        m = re.match(r"\\frac\{(.+)\}\{(.+)\}$", last)
        if not m:
            return _joined(parts, ops), j
        head = _joined(parts[:-1], ops[:-1])
        return rf"\frac{{{head} {ops[-1]} {m.group(1)}}}{{{m.group(2)}}}", j

    def _lift_difference_quotient(self, latex: str, j: int) -> tuple[str, int]:
        m = re.search(r"^(.*) ([+-]) \\frac\{(.+)\}\{(\\Delta [^}]+|\\Delta|h|dx)\}$", latex)
        if m and (r"\Delta" in m.group(4) or m.group(4) in {"h", "dx"}):
            return rf"\frac{{{m.group(1)} {m.group(2)} {m.group(3)}}}{{{m.group(4)}}}", j
        return latex, j

    def parse_arith(self, i: int) -> tuple[str, int] | None:
        return self.parse_sum(i)

    def match_relop(self, i: int) -> tuple[str, int] | None:
        for words, op in _RELOPS:
            end = self.match_words(i, words)
            if end is not None:
                return op, end
        return None

    def parse_relation(self, i: int) -> tuple[str, int] | None:
        first = self.parse_arith(i)
        if not first:
            return None
        latex, j = first
        while True:
            rel = self.match_relop(j)
            if not rel:
                break
            rhs = self.parse_arith(rel[1])
            if not rhs:
                break
            latex = f"{latex} {rel[0]} {rhs[0]}"
            j = rhs[1]
        return latex, j

    def parse_expr(self, i: int) -> tuple[str, int] | None:
        return self.parse_relation(i)

    def parse_limit(self, i: int) -> tuple[str, int] | None:
        j = i
        if self.word(j) == "the":
            j += 1
        if self.word(j) != "limit":
            return None
        j += 1
        said = self.word(j) == "as"  # "limit x to 3" sets a bound
        if said:
            j += 1
        var = None if self.is_number(j) else self.parse_atom(j)
        if not var:
            return None
        body, j = var
        if self.word(j) == "goes" and self.word(j + 1) == "to":
            j += 2
        elif said and self.word(j) == "to":
            j += 1
        else:
            return None
        dest = self.parse_atom(j)
        if not dest:
            if self.word(j) == "infinity":
                dest_latex, j = r"\infty", j + 1
            else:
                return None
        else:
            dest_latex, j = dest
        return rf"\lim_{{{body} \to {dest_latex}}}", j


def _joined(parts: list[str], ops: list[str]) -> str:
    return parts[0] + "".join(f" {op} {part}" for op, part in zip(ops, parts[1:]))


def _product(left: str, right: str) -> str:
    tight = left[-1:].isdigit() and (right[:1].isalpha() or right.startswith("\\"))
    return f"{left}{right}" if tight else f"{left} {right}"


def _power(base: str, exp: str) -> str:
    exp = exp if len(exp) == 1 else f"{{{exp}}}"
    bare = (len(base) == 1 or (base.startswith("(") and base.endswith(")")) or _NUM_VAR.match(base)
            or _NUMBER.match(base) or (base.startswith("\\") and "{" not in base and "(" not in base))
    return f"{base}^{exp}" if bare else f"({base})^{exp}"


def _may_start(p: Parser, i: int) -> bool:
    """Whether a formula can begin at this word, going by the words before it."""
    w, nxt, prev, before = p.word(i), p.word(i + 1), p.word(i - 1), p.word(i - 2)
    if w in _STOP and w not in {"the"} and w not in _ENGLISH_LETTERS:
        return False
    if w in _ENGLISH_LETTERS and nxt not in {"squared", "cubed", "plus", "minus", "times", "over", "equals",
                                             "divided", "to", "raised", "is"}:
        return False
    if prev in {"sub", "subscript", "base"}:
        return False
    if w == "minus" and i == 0 and p.paused:
        return False      # "f of b, minus f of a" takes it away from what came before the pause
    if prev in _LABELS and nxt not in {"equals", "squared", "cubed"} and (p.is_letter(i) or p.is_number(i)):
        return False
    if p.is_number(i):
        # The end of a longer number, or of a numbered variable.
        if p.is_number(i - 1) or p.is_letter(i - 1) or prev in _NUMBER_BEFORE or prev in _GREEK:
            return False
        if w == "one" and nxt in {"is", "equals", "less", "greater"} and prev not in {"", "say", "so", "and", "that"}:
            return False  # "no one is less than …"
    if w in set("abcdef") and nxt in {"plus", "minus"} and prev in {"a", "an"}:
        return False      # "she got an A minus"
    if w == "minus" and (p.is_letter(i - 1) or p.is_number(i - 1) or (prev == "or" and before == "plus")):
        return False      # it takes something away from what was not read
    limits = {"to", "over", "from"}
    if p.is_letter(i) and nxt == "of" and prev in limits and w not in _FUNCTIONS_AT:
        return False      # "the integral from a to b of f of x"
    if prev == "of" and p.word(i - 3) not in limits and (p.is_letter(i - 2) or before in _LETTER_MARKS or before in _FUNCS):
        return False      # what is inside the brackets of a function that was not read
    return True


def _is_formula(p: Parser, start: int, end: int, latex: str) -> bool:
    """Whether what was read as a formula is one, and not everyday words that can be read that way."""
    toks = p.toks[start:end]
    words = [t.word for t in toks]
    first, nxt = toks[0], p.word(end)
    small = first.said == first.word
    prev = p.word(start - 1)
    if len(toks) == 1:
        if _NUM_VAR.match(first.word):
            return small and first.word[-1] in _AFTER_NUMBER
        if _is_letter(first):
            return small and first.word not in _ENGLISH_LETTERS and (first.word in _AFTER_NUMBER or not p.is_number(start - 1))
        return first.word in _GREEK and first.word not in _GREEK_WORDS
    if first.said == "I" and "=" not in latex and "^" not in latex:
        return False      # "my wife and I plus two kids"
    if nxt == "factorial" or (words[-1] == "pi" and nxt in _PI_NOUNS):
        return False      # "one over n factorial", "two pi bonds"
    if words[0] in _FUNCS and prev.endswith(("'s", "\u2019s")):
        return False      # "the captain's log of 1805"
    if len(toks) == 3 and words[1] == "over" and _CHOICES & {prev, p.word(start - 2), p.word(start - 3)}:
        return False
    numbers = [_is_plain_number(t) for t in toks]
    letters = [_is_letter(t) for t in toks]
    greek = [w in _GREEK for w in words]
    if all(a or b for a, b in zip(letters, greek)):
        if words[0] == "delta":
            return len(toks) == 2 and letters[1]
        return any(letters) and all(t.said == t.word for t in toks) and not (_GREEK_WORDS - {"pi"}) & set(words)
    if numbers[0] and all(a or b for a, b in zip(letters[1:], greek[1:])):
        return first.word != "one" and all(t.said == t.word and (t.word in _AFTER_NUMBER or t.word == "pi") for t in toks[1:])
    if letters[0] and words[1] == "of":
        if first.word == "u" and "=" not in latex:
            return False  # "U of T"
        if len(toks) == 3 and letters[2] and not small and toks[2].said != toks[2].word:
            return first.word in {"f", "g", "h", "p"}
        if len(toks) == 3 and numbers[2]:
            return first.word in _FUNCTION_LETTERS and prev not in {"a", "an"}  # "a p of 0.03" is its value
    counted = not any(letters) and not any(greek) and not any(_NUM_VAR.match(w) for w in words)
    plain = "^" not in latex and r"\sqrt" not in latex and end < p.n and nxt not in _GOES_ON
    if counted and (nxt in _UNITS or plain) and ({"over", "times"} | set(_FUNCS)) & set(words):
        return False      # "we did 3 over 2 weeks", "log three entries", "the sin of one man"
    if nxt in _UNITS and first.word == "a" and numbers[-1]:
        return False      # "a minus five degree day"
    than = {"less", "greater", "than", "or", "equal", "to"}
    if {"less", "greater"} & set(words) and "is" not in words and all(n or w in than for n, w in zip(numbers, words)):
        return False      # "five less than ten"
    if prev in {"over", "times", "by", "minus"} and ({"plus", "minus"} & set(words) or set(latex) & set("=<>")
                                                     or r"\leq" in latex or r"\geq" in latex):
        return False      # it divides by, or takes away, the first of them only
    return True


def find_spans(text: str) -> list[Span]:
    toks = tokenize(text)
    spans: list[Span] = []
    at = 0
    for i, tok in enumerate(toks):
        if tok.punct or i + 1 == len(toks):  # a formula ends at the latest where the speaker paused
            spans += [Span(at + s.start, at + s.end, s.latex) for s in _spans_in(toks[at:i + 1], at > 0)]
            at = i + 1
    return spans


def _made_of(p: Parser, i: int) -> bool:
    """A formula here ends before the equals sign: "the rank of A equals 2", "log base 2 of 8 equals 3"."""
    if p.word(i - 1) != "of":
        return False
    return p.word(i - 2) in _MADE_OF or p.word(i - 3) == "base" or p.word(i - 4) == "respect"


def _event_goes_on(p: Parser, k: int) -> bool:
    """The brackets of a probability were not closed before this word: "P of A given B", "P of A and B"."""
    w = p.word(k)
    if w == "given":
        return any(p.word(m) in _EVENTS and p.word(m + 1) == "of" for m in range(max(k - 6, 0), k - 1))
    return (w in {"and", "or", "intersect", "union"} and p.is_letter(k - 1) and p.word(k - 2) == "of"
            and p.word(k - 3) in _EVENTS and p.is_letter(k + 1) and p.word(k + 2) != "of")


def _breaks_off(p: Parser, k: int) -> bool:
    """What is multiplied here has a mark or a number that was not read: "4 pi epsilon 0"."""
    left, w = p.word(k - 1), p.word(k)
    return ((p.is_letter(k) and w not in _ENGLISH_LETTERS or w in _GREEK) and p.is_marked(k)
            and (p.is_letter(k - 1) or p.is_number(k - 1) or bool(_NUM_VAR.match(left)) or left in _GREEK))


def _spans_in(toks: list[Tok], paused: bool) -> list[Span]:
    p = Parser(toks, paused)
    spans: list[Span] = []
    i = 0
    while i < p.n:
        if p.word(i) not in _STARTERS and not _is_letter(toks[i]) and _atom_latex(toks[i]) is None:
            i += 1
            continue
        parsed = None
        if _may_start(p, i):
            read = p.parse_arith if _made_of(p, i) else p.parse_expr
            parsed = p.parse_limit(i) or read(i)
        if parsed and _UNSURE in parsed[0] or _event_goes_on(p, parsed[1] if parsed else i):
            break  # and the rest of it would be half a formula
        if parsed and parsed[1] - i > 1 and _breaks_off(p, parsed[1]):
            break
        if (not parsed and p.word(i) == "root" and (p.is_number(i + 1) or p.word(i - 1) not in _ONE_ROOT)
                and p.parse_factor(i + 1)):
            break  # "root 2 over 2"
        if parsed and _is_formula(p, i, parsed[1], parsed[0]):
            spans.append(Span(i, parsed[1], parsed[0]))
        elif not parsed and p.word(i) in _SUMS and p.word(i + 1) in {"from", "over", "as"}:
            break
        i = parsed[1] if parsed else i + 1
    return spans


def apply_spans(text: str, spans: list[Span]) -> str:
    toks = tokenize(text)
    if not spans:
        return text
    pieces: list[str] = []
    i = 0
    si = 0
    while i < len(toks):
        if si < len(spans) and spans[si].start == i:
            sp = spans[si]
            last = toks[sp.end - 1]
            pieces.append(f"${sp.latex}$" + last.punct)
            i = sp.end
            si += 1
            continue
        pieces.append(toks[i].raw)
        i += 1
    return " ".join(pieces)


def convert_text(text: str) -> tuple[str, list[dict]]:
    """Spoken turn → (text with $LaTeX$, spans as dicts). Unchanged text returns itself."""
    spans = find_spans(text)
    if not spans:
        return text, []
    math = apply_spans(text, spans)
    encoded = [{"from": s.start, "to": s.end, "latex": s.latex} for s in spans]
    return math, encoded


def annotate_turn(turn: dict) -> dict:
    text = turn.get("text") or ""
    math, spans = convert_text(text)
    if spans:
        turn["math"] = math
        turn["math_spans"] = spans
    else:
        turn.pop("math", None)
        turn.pop("math_spans", None)
    return turn


def annotate_transcript(data: dict) -> dict:
    """Add math fields to a transcript dict. Leaves spoken `text` alone."""
    turns = data.get("turns")
    if not isinstance(turns, list):
        return data
    for turn in turns:
        if isinstance(turn, dict):
            annotate_turn(turn)
    data["math_version"] = MATH_VERSION
    return data


def annotate_file(path: Path) -> bool:
    data = json.loads(path.read_text())
    if not isinstance(data, dict) or "turns" not in data:
        return False
    annotate_transcript(data)
    path.write_text(json.dumps(data, indent=2) + "\n")
    return True


def selftest() -> int:
    cases = [
        ("x squared", "$x^2$"),
        ("the function x squared", "the function $x^2$"),
        ("d by dx of 3x squared", r"$\frac{d}{dx}(3x^2)$"),
        ("c times f of x", r"$c \cdot f(x)$"),
        ("the derivative of f of x", "the derivative of $f(x)$"),
        ("square root of x", r"$\sqrt{x}$"),
        ("sine of x", r"$\sin(x)$"),
        ("f of x plus delta x", r"$f(x + \Delta x)$"),
        ("y equals f of x", "$y = f(x)$"),
        ("limit as delta x goes to 0", r"$\lim_{\Delta x \to 0}$"),
        ("2f of x", "$2f(x)$"),
        ("the tangent line", "the tangent line"),
        ("the slope of the secant line", "the slope of the secant line"),
        ("c times f of x plus delta x minus c times f of x divided by delta x",
         r"$\frac{c \cdot f(x + \Delta x) - c \cdot f(x)}{\Delta x}$"),
        ("f of x plus delta x minus f of x over delta x",
         r"$\frac{f(x + \Delta x) - f(x)}{\Delta x}$"),
        ("x squared over two", r"$\frac{x^2}{2}$"),
        ("a plus b all squared", r"$(a + b)^2$"),
        ("a plus b all squared is equal to a squared plus b squared plus two times a b",
         r"$(a + b)^2 = a^2 + b^2 + 2 \cdot a b$"),
        ("a squared plus b squared", "$a^2 + b^2$"),
        ("x squared over a squared plus y squared over b squared is equal to one",
         r"$\frac{x^2}{a^2} + \frac{y^2}{b^2} = 1$"),
        ("f of negative x", "$f(-x)$"),
        ("f of minus x", "$f(-x)$"),
        ("g of f of x", "$g(f(x))$"),
        ("sine x all squared", r"$(\sin(x))^2$"),
        ("x plus one all squared", r"$(x + 1)^2$"),
        ("x to the power of one over n", r"$x^{\frac{1}{n}}$"),
        ("m to the power of negative one fourth", r"$m^{-\frac{1}{4}}$"),
        ("absolute value of x minus three", r"$|x - 3|$"),
        ("two is less than six", "$2 < 6$"),
        ("one plus three is equal to four", "$1 + 3 = 4$"),
        ("square roots", "square roots"),
        ("a squared product", "a squared product"),
        ("Welcome to recitation.", "Welcome to recitation."),
        ("The limit of a function is the value it approaches.",
         "The limit of a function is the value it approaches."),
    ]
    problems = []
    for spoken, want in cases:
        got, _ = convert_text(spoken)
        if got != want:
            problems.append(f"{spoken!r}: want {want!r}, got {got!r}")
    # calculus phrases from the OCW demo
    demo = (
        "suppose that c were 3 and f of x were the function x squared. "
        "This says that the derivative d by dx of 3x squared is equal to 3 times "
        "the derivative of d by dx of x squared."
    )
    got, spans = convert_text(demo)
    for needle in ("$f(x)$", "$x^2$", r"\frac{d}{dx}(3x^2)", r"\frac{d}{dx}(x^2)"):
        if needle not in got:
            problems.append(f"demo missing {needle} in {got!r}")
    if "x squared" in got or "f of x" in got or "d by dx" in got:
        problems.append(f"demo still spoken: {got!r}")
    if r"\frac{d}{dx}(3x^2)" not in got:
        problems.append(f"demo missing derivative in {got!r}")
    if not spans:
        problems.append("demo produced no spans")
    if problems:
        print("FAILED: " + "; ".join(problems))
        return 1
    print("OK")
    return 0


def main(argv: list[str]) -> int:
    if "--selftest" in argv:
        return selftest()
    if "--text" in argv:
        i = argv.index("--text")
        text = argv[i + 1] if i + 1 < len(argv) else ""
        math, spans = convert_text(text)
        print(math)
        return 0
    if not argv:
        print("usage: math_latex.py transcript.json | --text LINE | --selftest", file=sys.stderr)
        return 2
    path = Path(argv[0])
    annotate_file(path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

"""Turn spoken maths in a lecture transcript into LaTeX.

The spoken words stay in each turn's `text`, and in the Markdown and SRT.
This module writes `math` (the same turn with formulas as $...$) and
`math_spans` (which spoken words each formula replaces) so Lectures can
render the notation and still seek to the original words.

    python3 math_latex.py transcript.json          annotate that JSON in place
    python3 math_latex.py --text "x squared"       print the converted line
"""

from __future__ import annotations

import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path

MATH_VERSION = 2

_PUNCT = re.compile(r"^(.*?)([.,;:!?]+)?$")
_NUM_VAR = re.compile(r"^(\d+(?:\.\d+)?)([A-Za-z])$")
_NUMBER = re.compile(r"^\d+(?:\.\d+)?$")
_LETTER = re.compile(r"^[A-Za-z]$")

# Isolated letters that are English words unless the surrounding tokens are maths.
_ENGLISH_LETTERS = {"a", "i"}
_DETERMINER_NOUNS = {
    "function", "functions", "number", "numbers", "product", "lot", "bit",
    "few", "couple", "limit", "rule", "proof", "graph", "line", "lines",
    "point", "constant", "variable", "factor", "term", "root", "roots",
    "power", "fraction", "minute", "second", "hour", "day",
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
_NUMBER_WORDS = {
    "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
    "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10",
    "eleven": "11", "twelve": "12",
}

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


@dataclass
class Tok:
    raw: str
    word: str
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
        toks.append(Tok(raw=raw, word=body.lower(), punct=punct, index=i))
    return toks


def _is_number(tok: Tok) -> bool:
    return bool(_NUMBER.match(tok.word) or _NUM_VAR.match(tok.word) or tok.word in _NUMBER_WORDS)


def _is_letter(tok: Tok) -> bool:
    return bool(_LETTER.match(tok.word))


def _is_var(tok: Tok, *, math_context: bool = False) -> bool:
    if _NUM_VAR.match(tok.word):
        return True
    if not _is_letter(tok):
        return False
    if tok.word in _ENGLISH_LETTERS:
        return math_context
    return True


def _atom_latex(tok: Tok) -> str | None:
    m = _NUM_VAR.match(tok.word)
    if m:
        return m.group(1) + m.group(2)
    if _NUMBER.match(tok.word):
        return tok.word
    if tok.word in _NUMBER_WORDS:
        return _NUMBER_WORDS[tok.word]
    if tok.word in _GREEK:
        return _GREEK[tok.word]
    if _is_var(tok, math_context=True):
        return tok.word
    return None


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
    def __init__(self, toks: list[Tok]):
        self.toks = toks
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

    def starts_function(self, i: int) -> bool:
        w = self.word(i)
        if w in _FUNCS:
            return True
        tok = self.peek(i)
        if tok and _is_letter(tok) and self.word(i + 1) in {"of", "at"} and i + 2 < self.n:
            return True
        if _NUM_VAR.match(w) and self.word(i + 1) == "of" and i + 2 < self.n:
            return True
        return False

    def parse_delta(self, i: int) -> tuple[str, int] | None:
        if self.word(i) != "delta":
            return None
        nxt = self.peek(i + 1)
        if nxt and _is_letter(nxt):
            return rf"\Delta {nxt.word}", i + 2
        return r"\Delta", i + 1

    def parse_atom(self, i: int) -> tuple[str, int] | None:
        if i >= self.n:
            return None
        d = self.parse_delta(i)
        if d:
            return d
        t = self.toks[i]
        if t.word in _ENGLISH_LETTERS:
            nxt = self.word(i + 1)
            if nxt in _DETERMINER_NOUNS:
                return None
            # "a squared" is maths; "a function" is not.
            if nxt not in {"squared", "cubed", "plus", "minus", "times", "over",
                           "equals", "divided", "to", "raised"} and not (
                    self.peek(i + 1) and (_is_var(self.toks[i + 1], math_context=True)
                                          or _NUMBER.match(self.word(i + 1)))):
                # still allow "a" as a variable when a previous maths token is implied by caller
                if nxt not in {"squared", "cubed"}:
                    return t.word, i + 1
        latex = _atom_latex(t)
        if latex is not None:
            return latex, i + 1
        if t.word in _FUNCS and t.word not in _FUNCS_NEED_OF and self.word(i + 1) not in {"of", "at"}:
            if self.peek(i + 1) and (self.parse_atom(i + 1) or self.starts_function(i + 1)):
                return None  # "sine x" is handled as a function application
            return _FUNCS[t.word], i + 1
        return None

    def parse_exponent(self, i: int) -> tuple[str, int] | None:
        """Exponent after 'to the power of' / 'raised to': n, 1/n, -1/4, m."""
        j = i
        sign = ""
        if self.word(j) in {"negative", "minus"}:
            sign = "-"
            j += 1
        left = self.parse_atom(j)
        # one over n, 1 over n
        if left and self.word(left[1]) == "over":
            right = self.parse_atom(left[1] + 1)
            if right:
                body = rf"\frac{{{left[0]}}}{{{right[0]}}}"
                return (sign + body if sign else body), right[1]
        # "one fourth" / "negative one fourth"
        if left and self.word(left[1]) in _ORDINALS:
            den = _ORDINALS[self.word(left[1])]
            body = rf"\frac{{{left[0]}}}{{{den}}}"
            return (sign + body if sign else body), left[1] + 1
        if self.word(j) in _ORDINALS:
            return (sign + _ORDINALS[self.word(j)]), j + 1
        if left:
            return (sign + left[0] if sign else left[0]), left[1]
        return None

    def _apply_powers(self, latex: str, j: int) -> tuple[str, int]:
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
                exp_at = k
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
                exp = self.parse_exponent(exp_at)
                if exp:
                    latex = _power(latex, exp[0])
                    j = exp[1]
                    continue
            break
        return latex, j

    def parse_sqrt(self, i: int) -> tuple[str, int] | None:
        j = i
        if self.word(j) == "the":
            j += 1
        if self.word(j) == "square" and self.word(j + 1) in {"root", "roots"}:
            # plural "square roots" with no argument stays English
            if self.word(j + 1) == "roots" and self.word(j + 2) != "of":
                return None
            k = j + 2
            if self.word(k) == "of":
                k += 1
            inner = self.parse_factor(k)
            if not inner:
                return None
            return rf"\sqrt{{{inner[0]}}}", inner[1]
        if self.word(j) == "cube" and self.word(j + 1) == "root":
            k = j + 2
            if self.word(k) == "of":
                k += 1
            inner = self.parse_factor(k)
            if not inner:
                return None
            return rf"\sqrt[3]{{{inner[0]}}}", inner[1]
        if self.word(j) in {"nth", "n"} and self.word(j + 1) in {"th", "root"}:
            k = j + 1
            if self.word(k) == "th":
                k += 1
            if self.word(k) == "root":
                k += 1
                if self.word(k) == "of":
                    k += 1
                inner = self.parse_factor(k)
                if inner:
                    return rf"\sqrt[n]{{{inner[0]}}}", inner[1]
        return None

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
        elif m and m.group(2).lower() not in _ENGLISH_LETTERS:
            coeff, name = m.group(1), m.group(2)
        elif self.peek(i) and _is_letter(self.toks[i]):
            name = w
        else:
            return None
        j = i + 1
        if self.word(j) in {"of", "at"}:
            arg = self.parse_arg(j + 1)
            if not arg:
                return None
            body, k = arg
            # "cosine of pi over two" → cos(π/2); not "f of x over delta x"
            if trig:
                div = self._take_div(k)
                if div is not None:
                    den = self.parse_factor(div)
                    if den:
                        body = rf"\frac{{{body}}}{{{den[0]}}}"
                        k = den[1]
            core = f"{name}({body})"
            return (f"{coeff}{core}" if coeff else core), k
        # "sine x", "sin 0", "cosine pi"
        if trig and w not in _FUNCS_NEED_OF:
            arg = self.parse_factor(j)
            if arg:
                return f"{name}({arg[0]})", arg[1]
        return None

    def parse_arg(self, i: int) -> tuple[str, int] | None:
        """Argument of f of … . 'negative x' stays inside; a following function does not."""
        sign = ""
        j = i
        if self.word(j) in {"negative", "minus"}:
            sign = "-"
            j += 1
        first = self.parse_factor(j)
        if not first:
            return None
        latex, j = first
        if sign:
            latex = f"-{latex}" if not latex.startswith("-") else latex
        while j < self.n and self.word(j) in {"plus", "minus"}:
            if self.starts_function(j + 1) or self.word(j + 1) in _FUNCS:
                break
            op = "+" if self.word(j) == "plus" else "-"
            nxt = self.parse_factor(j + 1)
            if not nxt:
                break
            if self.word(nxt[1]) in {"times", "over", "divided"}:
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
        for trial in (self.parse_deriv, self.parse_abs, self.parse_sqrt, self.parse_func, self.parse_atom):
            got = trial(j)
            if got:
                break
        if not got and self.word(j) == "quantity":
            inner = self.parse_relation(j + 1)
            got = inner and (rf"({inner[0]})", inner[1])
        if got:
            latex, k = self._apply_powers(got[0], got[1])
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
                rhs = nxt[0]
                if latex[-1:].isdigit() and (rhs[:1].isalpha() or rhs.startswith("\\") or rhs[:1].isdigit()):
                    latex = f"{latex}{rhs}"
                else:
                    latex = f"{latex} {rhs}"
                j = nxt[1]
                continue
            break
        return latex, j

    def _can_juxtapose(self, j: int) -> bool:
        if j <= 0 or j >= self.n:
            return False
        left, right = self.toks[j - 1], self.toks[j]
        if left.punct:
            return False
        if right.word in _STOP and right.word not in _ENGLISH_LETTERS:
            return False
        if (_NUMBER.match(left.word) or left.word in _NUMBER_WORDS or _is_var(left, math_context=True)):
            if self.starts_function(j) or _is_var(right, math_context=True) or right.word in _FUNCS:
                return True
            if _NUMBER.match(right.word) or _NUM_VAR.match(right.word):
                return True
        return False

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
            latex, j = self._apply_powers(latex, j)
        return latex, j

    def _take_div(self, j: int) -> int | None:
        if self.word(j) == "over":
            return j + 1
        if self.word(j) == "divided" and self.word(j + 1) == "by":
            return j + 2
        return None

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
        # term-level fractions: "x squared over a squared"
        div = self._take_div(j)
        if div is not None:
            den = self.parse_denom(div)
            if den:
                parts[-1] = rf"\frac{{{parts[-1]}}}{{{den[0]}}}"
                j = den[1]
        while j < self.n and self.word(j) in {"plus", "minus"}:
            nxt = self.parse_term(j + 1)
            if not nxt:
                break
            ops.append("+" if self.word(j) == "plus" else "-")
            term, j = nxt
            parts.append(term)
            div = self._take_div(j)
            if div is not None:
                den = self.parse_denom(div)
                if den:
                    parts[-1] = rf"\frac{{{parts[-1]}}}{{{den[0]}}}"
                    j = den[1]
        latex = parts[0]
        for op, part in zip(ops, parts[1:]):
            latex = f"{latex} {op} {part}"
        # "a plus b all squared"
        if self.word(j) == "all" and self.word(j + 1) in {"squared", "cubed"}:
            latex = _power(f"({latex})", "2" if self.word(j + 1) == "squared" else "3")
            j += 2
        # "four x plus one divided by …" — division after a sum belongs to the whole sum
        div = self._take_div(j)
        if div is not None and ops:
            den = self.parse_denom(div)
            if den:
                latex = rf"\frac{{{latex}}}{{{den[0]}}}"
                j = den[1]
        elif ops and parts[-1].startswith(r"\frac") and not any(p.startswith(r"\frac") for p in parts[:-1]):
            latex, j = self._lift_last_fraction(parts, ops, j)
        latex, j = self._lift_difference_quotient(latex, j)
        return latex, j

    def _lift_last_fraction(self, parts: list[str], ops: list[str], j: int) -> tuple[str, int]:
        last = parts[-1]
        m = re.match(r"\\frac\{(.+)\}\{(.+)\}$", last)
        if not m:
            latex = parts[0]
            for op, part in zip(ops, parts[1:]):
                latex = f"{latex} {op} {part}"
            return latex, j
        head = parts[0]
        for op, part in zip(ops[:-1], parts[1:-1]):
            head = f"{head} {op} {part}"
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
        if self.word(j) == "as":
            j += 1
        var = self.parse_delta(j) or self.parse_atom(j)
        if not var:
            return None
        body, j = var
        if self.word(j) == "goes" and self.word(j + 1) == "to":
            j += 2
        elif self.word(j) == "to":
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


def _power(base: str, exp: str) -> str:
    if base.startswith("(") and base.endswith(")"):
        return f"{base}^{exp}" if len(exp) == 1 else f"{base}^{{{exp}}}"
    if len(base) == 1 or (len(base) == 2 and base[0].isdigit()):
        return f"{base}^{exp}" if len(exp) == 1 else f"{base}^{{{exp}}}"
    if base.startswith("\\") and "{" not in base and "(" not in base:
        return f"{base}^{exp}" if len(exp) == 1 else f"{base}^{{{exp}}}"
    if base.startswith("-") and len(base) == 2:
        return f"({base})^{exp}" if len(exp) == 1 else f"({base})^{{{exp}}}"
    return f"({base})^{exp}" if len(exp) == 1 else f"({base})^{{{exp}}}"


def _needs_parens(body: str) -> bool:
    return any(c in body for c in " +-=") or r"\cdot" in body or r"\frac" in body


def _math_enough(toks: list[Tok], start: int, end: int, latex: str) -> bool:
    if end <= start:
        return False
    words = [toks[k].word for k in range(start, end)]
    n = end - start
    markers = {
        "squared", "cubed", "plus", "minus", "times", "over", "equals", "divided",
        "root", "square", "cube", "sine", "cosine", "tangent", "sin", "cos", "tan",
        "log", "ln", "delta", "limit", "derivative", "dx", "of", "to",
    }
    if n == 1:
        w = words[0]
        # standalone variable or number-with-variable: x, 3x, y
        if w in _ENGLISH_LETTERS or w in _STOP:
            return False
        if _NUM_VAR.match(w) or w in _GREEK or w in _FUNCS:
            return True
        if _LETTER.match(w) and w not in _ENGLISH_LETTERS:
            return True
        return False
    if any(w in markers or w in _FUNCS or w in _GREEK or w in {
        "equal", "less", "greater", "absolute", "negative", "raised", "all",
    } for w in words):
        return True
    if any(op in latex for op in (r"\frac", r"\sqrt", r"\Delta", "^", "=", "<", ">", r"\leq", r"\geq", "|")):
        return True
    if "(" in latex:
        return True
    return n >= 2 and all(_atom_latex(toks[k]) or toks[k].word in {"times", "plus"} for k in range(start, end))


def find_spans(text: str) -> list[Span]:
    toks = tokenize(text)
    p = Parser(toks)
    spans: list[Span] = []
    i = 0
    while i < len(toks):
        # Don't start math on a stop-word, except "the limit", "square root", "d by dx"
        w = toks[i].word
        nxt = toks[i + 1].word if i + 1 < len(toks) else ""
        start_ok = (
            w not in _STOP
            or w in {"square", "the", "d", "limit", "absolute"}
            or w in _FUNCS
            or (w in _ENGLISH_LETTERS and nxt in {
                "squared", "cubed", "plus", "minus", "times", "over", "equals",
                "divided", "to", "raised", "is",
            })
        )
        parsed = None
        if start_ok:
            parsed = p.parse_limit(i) or p.parse_expr(i)
        if parsed:
            latex, end = parsed
            # drop trailing punctuation tokens that the parser didn't consume as math;
            # parser works on words, so end is after the last math token
            if _math_enough(toks, i, end, latex) and end > i:
                spans.append(Span(i, end, latex))
                i = end
                continue
        i += 1
    return _merge_spans(spans)


def _merge_spans(spans: list[Span]) -> list[Span]:
    if not spans:
        return []
    out = [spans[0]]
    for s in spans[1:]:
        if s.start < out[-1].end:
            continue
        out.append(s)
    return out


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

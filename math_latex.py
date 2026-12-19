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

MATH_VERSION = 1

_PUNCT = re.compile(r"^(.*?)([.,;:!?]+)?$")
_NUM_VAR = re.compile(r"^(\d+(?:\.\d+)?)([A-Za-z])$")
_NUMBER = re.compile(r"^\d+(?:\.\d+)?$")
_LETTER = re.compile(r"^[A-Za-z]$")

# Isolated letters that are English words, not variables.
_ENGLISH_LETTERS = {"a", "i"}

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


def _is_var(tok: Tok) -> bool:
    if _NUM_VAR.match(tok.word):
        return True
    if not _is_letter(tok):
        return False
    return tok.word not in _ENGLISH_LETTERS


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
    if _is_var(tok):
        return tok.word
    return None


class Parser:
    def __init__(self, toks: list[Tok]):
        self.toks = toks
        self.n = len(toks)

    def peek(self, i: int) -> Tok | None:
        return self.toks[i] if 0 <= i < self.n else None

    def word(self, i: int) -> str:
        t = self.peek(i)
        return t.word if t else ""

    def starts_function(self, i: int) -> bool:
        w = self.word(i)
        if w in _FUNCS:
            return True
        if _is_letter(self.toks[i]) and self.word(i + 1) == "of" and i + 2 < self.n:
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
        latex = _atom_latex(t)
        if latex is not None:
            return latex, i + 1
        if t.word in _FUNCS and t.word not in _FUNCS_NEED_OF and self.word(i + 1) != "of":
            # bare "sine" / "cosine" as a named function
            return _FUNCS[t.word], i + 1
        return None

    def parse_power(self, i: int) -> tuple[str, int] | None:
        base = self.parse_atom(i)
        if not base:
            # f(x) squared, (quantity) squared: handled by callers via parse_factor
            return None
        latex, j = base
        return self._apply_powers(latex, j)

    def _apply_powers(self, latex: str, j: int) -> tuple[str, int]:
        while j < self.n:
            w = self.word(j)
            if w == "squared":
                latex = _power(latex, "2")
                j += 1
                continue
            if w == "cubed":
                latex = _power(latex, "3")
                j += 1
                continue
            if w == "to" and self.word(j + 1) == "the":
                k = j + 2
                exp = None
                if self.word(k) == "power":
                    k += 1
                    if self.word(k) == "of":
                        k += 1
                if self.word(k) in _ORDINALS:
                    exp = _ORDINALS[self.word(k)]
                    k += 1
                elif self.peek(k) and (_NUMBER.match(self.word(k)) or _is_var(self.toks[k])):
                    exp = _atom_latex(self.toks[k]) or self.word(k)
                    k += 1
                if exp:
                    latex = _power(latex, exp)
                    j = k
                    continue
            break
        return latex, j

    def parse_sqrt(self, i: int) -> tuple[str, int] | None:
        if self.word(i) == "square" and self.word(i + 1) == "root":
            j = i + 2
            if self.word(j) == "of":
                j += 1
            inner = self.parse_factor(j) or self.parse_atom(j)
            if not inner:
                return None
            body, k = inner
            return rf"\sqrt{{{body}}}", k
        if self.word(i) == "cube" and self.word(i + 1) == "root":
            j = i + 2
            if self.word(j) == "of":
                j += 1
            inner = self.parse_factor(j) or self.parse_atom(j)
            if not inner:
                return None
            body, k = inner
            return rf"\sqrt[3]{{{body}}}", k
        return None

    def parse_deriv(self, i: int) -> tuple[str, int] | None:
        # d by dx of EXPR / d dx of EXPR / dy by dx
        if self.word(i) == "d" and self.word(i + 1) == "by" and self.word(i + 2) in {"dx", "dt", "dy"}:
            var = self.word(i + 2)[1]
            j = i + 3
            if self.word(j) == "of":
                j += 1
            inner = self.parse_expr(j)
            if not inner:
                return rf"\frac{{d}}{{d{var}}}", j
            body, k = inner
            return rf"\frac{{d}}{{d{var}}}({body})", k
        if self.word(i) == "d" and self.word(i + 1) in {"dx", "dt"}:
            var = self.word(i + 1)[1]
            j = i + 2
            if self.word(j) == "of":
                j += 1
            inner = self.parse_expr(j)
            if not inner:
                return None
            body, k = inner
            return rf"\frac{{d}}{{d{var}}}({body})", k
        if self.word(i) in {"dy", "dx"} and self.word(i + 1) == "by" and self.word(i + 2) in {"dx", "dy", "dt"}:
            return rf"\frac{{{self.word(i)}}}{{{self.word(i + 2)}}}", i + 3
        return None

    def parse_func(self, i: int) -> tuple[str, int] | None:
        w = self.word(i)
        name = None
        coeff = ""
        m = _NUM_VAR.match(w)
        if w in _FUNCS:
            name = _FUNCS[w]
        elif m and m.group(2).lower() not in _ENGLISH_LETTERS:
            # "2f of x" from the recogniser, one token
            coeff, name = m.group(1), m.group(2)
        elif _is_letter(self.toks[i]) and w not in _ENGLISH_LETTERS:
            name = w
        else:
            return None
        if self.word(i + 1) != "of":
            return None
        arg = self.parse_arg(i + 2)
        if not arg:
            return None
        body, k = arg
        core = f"{name}({body})"
        return (f"{coeff}{core}" if coeff else core), k

    def parse_arg(self, i: int) -> tuple[str, int] | None:
        """Argument of f of … . Stops before times/over/divided so those stay outside f."""
        first = self.parse_factor(i)
        if not first:
            return None
        latex, j = first
        while j < self.n and self.word(j) in {"plus", "minus"}:
            # "f of x plus g of x" is f(x)+g(x), not f(x+g(x))
            if self.starts_function(j + 1) or self.word(j + 1) in _FUNCS:
                break
            # "f of x plus delta x" stays inside the argument
            op = "+" if self.word(j) == "plus" else "-"
            nxt = self.parse_factor(j + 1)
            if not nxt:
                break
            rhs, k = nxt
            # "f of x plus delta x minus c times …" — the minus starts a new term
            if self.word(k) in {"times", "over", "divided"}:
                break
            latex = f"{latex} {op} {rhs}"
            j = k
        return latex, j

    def parse_factor(self, i: int) -> tuple[str, int] | None:
        if i >= self.n:
            return None
        for trial in (self.parse_deriv, self.parse_sqrt, self.parse_func, self.parse_power):
            got = trial(i)
            if got:
                latex, j = got
                # powers on a function: f of x squared → f(x)^2? usually (f(x))^2 or f(x^2).
                # "f of x squared" in speech is often f(x^2) if "x squared" groups first.
                # parse_func already takes parse_arg, which uses parse_term, which uses parse_factor,
                # so "f of x squared" is handled as f(x^2) because parse_power eats "x squared".
                return self._apply_powers(latex, j) if trial is not self.parse_power else (latex, j)
        # parenthetical "quantity"
        if self.word(i) == "quantity":
            inner = self.parse_expr(i + 1)
            if inner:
                body, k = inner
                return self._apply_powers(rf"({body})", k)
        return None

    def parse_term(self, i: int) -> tuple[str, int] | None:
        first = self.parse_factor(i)
        if not first:
            return None
        latex, j = first
        saw_op = False
        while j < self.n:
            w = self.word(j)
            if w == "times":
                nxt = self.parse_factor(j + 1)
                if not nxt:
                    break
                rhs, k = nxt
                latex = rf"{latex} \cdot {rhs}"
                j = k
                saw_op = True
                continue
            # juxtaposition: 3 x, 2 f(x), c f(x) already handled by times; "3x" is one token
            if not saw_op:
                nxt = self.parse_factor(j)
                if nxt and self._can_juxtapose(i, j):
                    rhs, k = nxt
                    latex = f"{latex} {rhs}" if not latex[-1:].isdigit() else f"{latex}{rhs}"
                    # 3 x → 3x; 2 f(x) → 2 f(x)
                    if _NUMBER.match(self.word(i) or "") or _NUM_VAR.match(self.toks[i].word):
                        latex = latex.replace(" ", "", 1) if rhs[:1].isalpha() or rhs.startswith("\\") else latex
                    j = k
                    continue
            break
        return latex, j

    def _can_juxtapose(self, start: int, j: int) -> bool:
        left = self.toks[j - 1] if j > 0 else None
        right = self.peek(j)
        if not left or not right:
            return False
        if left.punct:
            return False
        # 3 x, 2 f of x, c f of x
        if _NUMBER.match(left.word) and (self.starts_function(j) or _is_var(right) or right.word in _FUNCS):
            return True
        if _is_var(left) and self.starts_function(j):
            return True
        return False

    def parse_expr(self, i: int) -> tuple[str, int] | None:
        first = self.parse_term(i)
        if not first:
            return None
        latex, j = first
        while j < self.n and self.word(j) in {"plus", "minus", "equals"}:
            op = {"plus": "+", "minus": "-", "equals": "="}[self.word(j)]
            nxt = self.parse_term(j + 1)
            if not nxt:
                break
            rhs, k = nxt
            latex = f"{latex} {op} {rhs}"
            j = k
        # "x squared over two", and difference quotients: the whole left side over the right
        if j < self.n and self.word(j) in {"over", "divided"}:
            k0 = j + 1
            if self.word(j) == "divided":
                if self.word(k0) != "by":
                    return latex, j
                k0 += 1
            nxt = self.parse_factor(k0)
            if nxt:
                rhs, k = nxt
                latex = rf"\frac{{{latex}}}{{{rhs}}}"
                j = k
        return latex, j

    def parse_limit(self, i: int) -> tuple[str, int] | None:
        # limit as delta x goes to 0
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
    if len(base) == 1 or (len(base) == 2 and base[0].isdigit()):
        return f"{base}^{exp}" if len(exp) == 1 else f"{base}^{{{exp}}}"
    if base.startswith("\\") and "{" not in base and "(" not in base:
        return f"{base}^{exp}" if len(exp) == 1 else f"{base}^{{{exp}}}"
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
    if any(w in markers or w in _FUNCS or w in _GREEK for w in words):
        return True
    if r"\frac" in latex or r"\sqrt" in latex or r"\Delta" in latex or "^" in latex:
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
        start_ok = (
            w not in _STOP
            or w in {"square", "the", "d", "limit"}
            or w in _FUNCS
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
    for needle in ("$f(x)$", "$x^2$", r"$\frac{d}{dx}(3x^2)$", r"$\frac{d}{dx}(x^2)$"):
        if needle not in got:
            problems.append(f"demo missing {needle} in {got!r}")
    if "x squared" in got or "f of x" in got or "d by dx" in got:
        problems.append(f"demo still spoken: {got!r}")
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

#!/usr/bin/env python3
"""Lecture naming schemes built from date, class, course code, lecture number, and topic.

The choice lives in ~/Library/Application Support/Lectern/naming.json
({"preset": "current"} or {"preset": "custom", "tokens": ["date", "text: ", "class"]}).
A token is a field such as date, or static text stored as "text:…".
NAMING_CONFIG overrides that file for one run. With no file, Current stays: the
existing date, time, class, and topic name.
"""

from __future__ import annotations

import json
import os
import re
from pathlib import Path

TOKENS = (
    ("date", "Date"),
    ("time", "Time"),
    ("course_code", "Course code"),
    ("class", "Class name"),
    ("kind", "Lecture kind"),
    ("number", "Lecture number"),
    ("content", "Content"),
    ("content_2", "Content, 2 words"),
    ("content_3", "Content, 3 words"),
    ("content_4", "Content, 4 words"),
    ("sep_dash", "Dash"),
    ("sep_hyphen", "Hyphen"),
    ("sep_comma", "Comma"),
    ("sep_underscore", "Underscore"),
    ("sep_dot", "Period"),
    ("sep_space", "Space"),
    ("fmt_upper", "Uppercase next"),
    ("fmt_lower", "Lowercase next"),
)
TOKEN_IDS = {tid for tid, _ in TOKENS}
TOKEN_LABELS = dict(TOKENS)
SEPARATORS = {
    "sep_dash": " – ",
    "sep_hyphen": "-",
    "sep_comma": ", ",
    "sep_underscore": "_",
    "sep_dot": ".",
    "sep_space": " ",
}
FORMATS = {"fmt_upper", "fmt_lower"}
REPEATABLE = set(SEPARATORS) | FORMATS
TEXT_PREFIX = "text:"
FIELD_TOKENS = TOKEN_IDS - set(SEPARATORS) - FORMATS
SEPARATOR_TEXT = re.compile(r"[\s\u2013\u2014\-,_.:]+")

PRESETS = {
    "current": {
        "name": "Current",
        "tokens": None,
        "blurb": "Date, time, class, then a topic after a dash. The name Lectern already uses.",
    },
    "course-number": {
        "name": "Course and lecture number",
        "tokens": ["date", "course_code", "number"],
        "blurb": "Strict: date, course code, lecture number. Example: 2026-10-19 MAT101 04",
    },
    "short-topic": {
        "name": "Date, class, and 3-word topic",
        "tokens": ["date", "class", "content_3"],
        "blurb": "Strict: date, class name, three content words. Example: 2026-10-19 Calculus Constant multiple rule",
    },
    "custom": {
        "name": "Custom",
        "tokens": ["date", "class", "content_2"],
        "blurb": "Build a name from the pieces below, in the order you set.",
    },
}

CONTENT_TOKENS = {"content", "content_2", "content_3", "content_4"}
CONTENT_WORDS = {"content": 6, "content_2": 2, "content_3": 3, "content_4": 4}


def app_support() -> Path:
    if os.environ.get("LECTERN_SUPPORT"):
        return Path(os.environ["LECTERN_SUPPORT"])
    new = Path.home() / "Library/Application Support/Lectern"
    old = Path.home() / "Library/Application Support/MeetingRecorder"
    if new.exists() or not old.exists():
        return new
    return old


def config_path() -> Path:
    if os.environ.get("NAMING_CONFIG"):
        return Path(os.environ["NAMING_CONFIG"])
    return app_support() / "naming.json"


def is_text_token(tid: str) -> bool:
    return tid.startswith(TEXT_PREFIX)


def text_value(tid: str) -> str:
    return tid[len(TEXT_PREFIX):]


def text_token(value: str) -> str:
    return TEXT_PREFIX + value


def clean_text_value(value: str) -> str:
    return value.replace("/", " ").replace(":", " ").replace("\n", " ").replace("\r", " ")


def is_separator_text(value: str) -> bool:
    return bool(value) and SEPARATOR_TEXT.fullmatch(value) is not None


def clean_tokens(raw) -> list[str]:
    out = []
    seen = set()
    for item in raw or []:
        tid = str(item)
        if is_text_token(tid):
            lit = clean_text_value(text_value(tid))
            if lit == "":
                continue
            if out and is_text_token(out[-1]):
                out[-1] = text_token(text_value(out[-1]) + lit)
            else:
                out.append(text_token(lit))
            continue
        tid = tid.strip()
        if tid not in TOKEN_IDS:
            continue
        if tid in REPEATABLE or tid not in seen:
            if tid not in REPEATABLE:
                seen.add(tid)
            out.append(tid)
    return out


def load() -> dict:
    """The saved scheme. Missing or unreadable files keep Current."""
    preset, tokens = "current", list(PRESETS["custom"]["tokens"])
    try:
        raw = json.loads(config_path().read_text())
    except (OSError, ValueError):
        raw = {}
    if isinstance(raw, dict):
        if raw.get("preset") in PRESETS:
            preset = raw["preset"]
        custom = clean_tokens(raw.get("tokens"))
        if custom:
            tokens = custom
    if preset != "custom":
        tokens = list(PRESETS[preset]["tokens"] or [])
    return {"preset": preset, "tokens": tokens, "name": PRESETS[preset]["name"]}


def save(preset: str, tokens: list[str] | None = None) -> dict:
    if preset not in PRESETS:
        raise ValueError(f"unknown naming preset {preset}")
    data = {"preset": preset}
    if preset == "custom":
        data["tokens"] = clean_tokens(tokens) or list(PRESETS["custom"]["tokens"])
    path = config_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n")
    return load()


def clip_content(topic: str, n: int) -> str:
    words = re.findall(r"[A-Za-z0-9']+", topic or "")
    return " ".join(words[:n])


def needs_content(scheme: dict | None = None) -> bool:
    scheme = scheme or load()
    if scheme["preset"] == "current":
        return True
    return any(tid in CONTENT_TOKENS for tid in scheme["tokens"])


def lecture_number(stem: str, cls: str | None, transcripts: Path) -> str:
    """LEC0101 from the recording name, else this class's lecture count by date."""
    found = re.search(r"\b(?:LEC|TUT|PRA)(\d{2,4})\b", stem, re.I)
    if found:
        n = int(found.group(1))
        return f"{n:02d}" if n < 100 else str(n)
    folder = transcripts / cls if cls else transcripts
    stamps = []
    if folder.is_dir():
        for path in folder.glob("*.json"):
            if path.name.endswith(".fast.json"):
                continue
            stamps.append(path.stem)
    if stem not in stamps:
        stamps.append(stem)
    stamps.sort()
    try:
        n = stamps.index(stem) + 1
    except ValueError:
        n = len(stamps)
    return f"{n:02d}"


def field_value(tid: str, fields: dict[str, str]) -> str:
    if tid in CONTENT_TOKENS:
        return clip_content(fields.get("content") or "", CONTENT_WORDS[tid])
    return (fields.get(tid) or "").strip()


def format_scheme(tokens: list[str], fields: dict[str, str]) -> str:
    chunks: list[tuple[str, str]] = []
    pending_fmt: str | None = None
    for tid in tokens:
        if is_text_token(tid):
            chunks.append(("glue", text_value(tid)))
            continue
        if tid in SEPARATORS:
            chunks.append(("glue", SEPARATORS[tid]))
            continue
        if tid in FORMATS:
            pending_fmt = tid
            continue
        if tid not in FIELD_TOKENS:
            continue
        value = field_value(tid, fields)
        if not value:
            if chunks and chunks[-1][0] == "glue" and is_separator_text(chunks[-1][1]):
                chunks.pop()
            pending_fmt = None
            continue
        if pending_fmt == "fmt_upper":
            value = value.upper()
        elif pending_fmt == "fmt_lower":
            value = value.lower()
        pending_fmt = None
        chunks.append(("field", value))
    while chunks and chunks[0][0] == "glue" and is_separator_text(chunks[0][1]):
        chunks.pop(0)
    while chunks and chunks[-1][0] == "glue" and is_separator_text(chunks[-1][1]):
        chunks.pop()
    parts: list[str] = []
    last_field = False
    for kind, value in chunks:
        if kind == "field":
            if parts and last_field:
                prev = "".join(parts)
                if prev and not prev[-1].isspace():
                    parts.append(" ")
            parts.append(value)
            last_field = True
        else:
            parts.append(value)
            last_field = False
    return "".join(parts).strip()


def preview(tokens: list[str] | None = None) -> str:
    scheme = load()
    use = tokens if tokens is not None else (scheme["tokens"] or ["date", "time", "class", "content"])
    return format_scheme(use, {
        "date": "2026-10-19",
        "time": "15.28",
        "course_code": "MAT101",
        "class": "Calculus",
        "kind": "Lecture",
        "number": "04",
        "content": "Constant multiple rule",
    }) or "2026-10-19 15.28 Calculus"


def apply(stem: str, cls: str | None, topic: str | None, fields: dict[str, str],
          scheme: dict | None = None) -> str:
    scheme = scheme or load()
    tokens = scheme["tokens"]
    if not tokens:
        return stem
    filled = dict(fields)
    if topic:
        filled["content"] = topic
    name = format_scheme(tokens, filled)
    return name or stem


def selftest() -> int:
    problems = []
    if format_scheme(["date", "course_code", "number"], {
        "date": "2026-10-19", "course_code": "MAT101", "number": "04",
    }) != "2026-10-19 MAT101 04":
        problems.append("course-number")
    if format_scheme(["date", "class", "content_3"], {
        "date": "2026-10-19", "class": "Calculus", "content": "Constant multiple rule today",
    }) != "2026-10-19 Calculus Constant multiple rule":
        problems.append("content_3")
    if format_scheme(["course_code", "content_2"], {
        "course_code": "MAT101", "content": "Constant multiple rule",
    }) != "MAT101 Constant multiple":
        problems.append("content_2")
    if clean_tokens(["date", "nope", "date", "class"]) != ["date", "class"]:
        problems.append("clean tokens")
    if clean_tokens(["date", "sep_dash", "class", "sep_dash", "content_3"]) != [
        "date", "sep_dash", "class", "sep_dash", "content_3",
    ]:
        problems.append("repeat dash")
    if format_scheme(["date", "sep_dash", "class", "sep_dash", "content_3"], {
        "date": "2026-10-19", "class": "Calculus", "content": "Constant multiple rule",
    }) != "2026-10-19 – Calculus – Constant multiple rule":
        problems.append("dash format")
    if format_scheme(["course_code", "sep_comma", "content_2"], {
        "course_code": "MAT101", "content": "Constant multiple rule",
    }) != "MAT101, Constant multiple":
        problems.append("comma format")
    if format_scheme(["fmt_upper", "class", "sep_hyphen", "number"], {
        "class": "Calculus", "number": "04",
    }) != "CALCULUS-04":
        problems.append("uppercase format")
    if format_scheme(["course_code", "sep_comma", "content_2"], {
        "course_code": "MAT101", "content": "",
    }) != "MAT101":
        problems.append("missing content drops comma")
    if clean_tokens(["date", "text: – ", "class", "text: nope"]) != [
        "date", "text: – ", "class", "text: nope",
    ]:
        problems.append("static text")
    if format_scheme(["date", "text: – ", "class", "text: ", "content_3"], {
        "date": "2026-10-19", "class": "Calculus", "content": "Constant multiple rule",
    }) != "2026-10-19 – Calculus Constant multiple rule":
        problems.append("typed dash")
    if format_scheme(["text:LEC", "number"], {"number": "04"}) != "LEC04":
        problems.append("typed prefix")
    if format_scheme(["date", "text: – ", "content_3"], {
        "date": "2026-10-19", "content": "",
    }) != "2026-10-19":
        problems.append("missing content drops typed dash")
    if problems:
        print("FAILED: " + "; ".join(problems))
        return 1
    print("OK")
    return 0


if __name__ == "__main__":
    import sys
    if "--selftest" in sys.argv:
        raise SystemExit(selftest())
    if "--preview" in sys.argv:
        print(preview())
        raise SystemExit(0)
    print(json.dumps(load()))

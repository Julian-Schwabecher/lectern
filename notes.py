"""Study notes for one lecture transcript, written by Claude through `claude -p` (Max login).

build() returns the Markdown for <stem>.notes.md and the logistics notices found in it:
  - a short summary,
  - key terms with the definitions given in class,
  - formulas as LaTeX (spoken maths like "x squared over two" becomes $x^2/2$),
  - logistics: deadlines, tests, changes, room or time moves, each with the words used and
    when in the lecture they were said,
  - questions students asked and what the answer was,
  - Anki cloze suggestions ({{c1::...}}), for an Anki deck.
The transcript has recognition errors, so the model may only use what is in it, marks words
it isn't sure of with (?), and reports logistics only when they are said outright.
"""

from __future__ import annotations

import json

import languages

SYSTEM = """You turn a university lecture transcript into study notes for the student who recorded it.
Use only what the transcript says; never add facts from your own knowledge. The transcript was
made by speech recognition and has errors: where a technical term is probably misheard, give
the likely word followed by (?). Turns marked [unclear] were hard to hear and are least
reliable: don't build notes on them alone. Write maths in LaTeX with $...$. Logistics are only actionable
things the instructor says outright: deadlines, tests, quizzes, labs, what to bring or prepare,
room or time changes. Skip routine remarks like "see you Thursday". Quote the words used.
The title names the lecture's main topic in 2 to 6 words, sentence case, no punctuation, e.g.
"Rotational kinematics and rolling"; it becomes the file name.
Anki items are cloze deletions in Anki syntax, one fact each, e.g.
"Centripetal acceleration has magnitude {{c1::$v^2/r$}} and points {{c2::toward the centre}}."
Be concise."""

SCHEMA = {
    "type": "object", "additionalProperties": False,
    "required": ["title", "summary", "key_terms", "formulas", "logistics", "questions", "anki"],
    "properties": {
        "title": {"type": "string"},
        "summary": {"type": "array", "items": {"type": "string"}, "maxItems": 8},
        "key_terms": {"type": "array", "items": {
            "type": "object", "additionalProperties": False, "required": ["term", "definition"],
            "properties": {"term": {"type": "string"}, "definition": {"type": "string"}}}},
        "formulas": {"type": "array", "items": {
            "type": "object", "additionalProperties": False, "required": ["latex", "meaning"],
            "properties": {"latex": {"type": "string"}, "meaning": {"type": "string"}}}},
        "logistics": {"type": "array", "items": {
            "type": "object", "additionalProperties": False, "required": ["what", "when", "quote", "at"],
            "properties": {"what": {"type": "string"}, "when": {"type": "string"},
                           "quote": {"type": "string"}, "at": {"type": "string"}}}},
        "questions": {"type": "array", "items": {
            "type": "object", "additionalProperties": False, "required": ["question", "answer", "at"],
            "properties": {"question": {"type": "string"}, "answer": {"type": "string"},
                           "at": {"type": "string"}}}},
        "anki": {"type": "array", "items": {"type": "string"}, "maxItems": 12},
    },
}


def mmss(t: float) -> str:
    return f"{int(t // 3600)}:{int(t // 60) % 60:02d}:{int(t % 60):02d}" if t >= 3600 \
        else f"{int(t // 60):02d}:{int(t % 60):02d}"


def prompt(transcript: dict, course: str, lecture: str) -> str:
    lines = []
    marks = {s["turn"]: s["marker"] for s in transcript.get("slides", [])}
    for i, t in enumerate(transcript["turns"]):
        if i in marks:
            lines.append(marks[i])
        spoken = t["text"]
        # Older JSON put [unclear] in the text. Newer JSON keeps the spoken words and sets kept_draft.
        unclear = bool(t.get("kept_draft")) or spoken.startswith("[unclear]")
        mark = "[unclear] " if unclear and not spoken.startswith("[unclear]") else ""
        lines.append(f"[{mmss(t['start'])}] {t['speaker']}: {mark}{spoken}")
    code = transcript.get("language")   # only there when it is not English
    language = f"The lecture is in {languages.name(code)}: write the notes in {languages.name(code)}. " if code else ""
    return (f"Course: {course}\nLecture: {lecture}\n\nWrite the study notes for this transcript. {language}"
            f"'at' is the [mm:ss] where it was said; 'when' is the date or time the notice is about, "
            f"as said (or \"\" if none).\n\n" + "\n".join(lines))


def render(ans: dict, course: str, lecture: str, transcript_name: str) -> str:
    md = [f"# Notes: {course}, {lecture}", "",
          f"Written by Claude from `{transcript_name}` (speech recognition, so check anything "
          "surprising against the recording). Words marked (?) were probably misheard.", ""]
    if ans["summary"]:
        md += ["## Summary", ""] + [f"- {s}" for s in ans["summary"]] + [""]
    if ans["logistics"]:
        md += ["## Logistics", ""]
        md += [f"- **{n['what']}**" + (f" ({n['when']})" if n["when"] else "") +
               f" · [{n['at']}] “{n['quote']}”" for n in ans["logistics"]] + [""]
    if ans["key_terms"]:
        md += ["## Key terms", ""] + [f"- **{k['term']}**: {k['definition']}" for k in ans["key_terms"]] + [""]
    if ans["formulas"]:
        md += ["## Formulas", ""] + [f"- ${f['latex'].strip('$')}$: {f['meaning']}" for f in ans["formulas"]] + [""]
    if ans["questions"]:
        md += ["## Questions asked", ""] + [f"- [{q['at']}] {q['question']} → {q['answer']}"
                                            for q in ans["questions"]] + [""]
    if ans["anki"]:
        md += ["## Anki cloze ideas", ""] + [f"- {c}" for c in ans["anki"]] + [""]
    return "\n".join(md)


def build(transcript: dict, course: str, lecture: str, ask) -> dict:
    """ask(system, schema, prompt) -> dict (the claude -p call). Returns the answer; render() it
    once the transcript has its final name (the title goes into that name)."""
    return ask(SYSTEM, SCHEMA, prompt(transcript, course, lecture))


if __name__ == "__main__":  # render a saved answer: notes.py answer.json
    import sys
    print(render(json.load(open(sys.argv[1])), "Course", "Lecture", "transcript.md"))

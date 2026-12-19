"""Match a lecture to the course's slides and notes, page by page, by what was said.

The pages are every PDF in Slides/, Resources/ and Other/ of the class's course folder
(the parent of its @folder), except course admin (syllabus, schedule, office hours, ...).
When that folder has no such PDFs, the PDFs saved from Canvas under Meetings/Canvas/<class>/
are used instead.
Pages are compared with the transcript by TF-IDF cosine similarity, plain Python.

- markers(): where the lecture moves on to another page, the line to put above that turn,
  "▸ Slides: class07preclass.pdf p. 4 · Rolling without slipping". Only pages of the two
  files that match the whole lecture best, so a stray textbook page doesn't interrupt.
- terms(): distinctive words of the best-matching pages, in their usual capitalisation, as
  extra hotwords for the accurate model (off unless SLIDE_TERMS=1, until measured).

Needs pdftotext (poppler, from Homebrew). Without it, or without PDFs, both return nothing.
Extracted text is cached per file in ~/Library/Caches/meeting-transcriber-slides/.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import shutil
import subprocess
from collections import Counter, defaultdict
from pathlib import Path

CACHE = Path.home() / "Library/Caches/meeting-transcriber-slides"
FOLDERS = ("Slides", "Resources", "Other")
ADMIN = re.compile(r"syllabus|outline|schedule|office|assignment|lists|rubric|demo|basic information", re.I)
MIN_SIM = 0.28      # weakest 2-minute match that earns a marker (2026-10-22: lectures with their own
                    # slides scored 0.29-0.77 where the slide changed; one without, at most 0.26)
WINDOW = 120.0      # seconds of transcript matched against the pages at a time
STOP = set("""
about above after again against also although always among another because been before being
below between both cannot could does doing down during each either else ever every from further
have having here hers herself himself however into itself just know like look make many might
more most much must myself need never once only other ought ours ourselves over own really right
same shall should since some still such than that thats their theirs them themselves then there
these they thing things think this those though through thus together under until upon very want
well were what when where whether which while whom whose will with within without would yeah your
yours yourself okay going gonna kind sort actually basically maybe pretty little lots people
something anything everything nothing someone anyone time times first second third next last
""".split())


def words(text: str) -> list[str]:
    return [w for w in re.findall(r"[a-z][a-z'-]{2,}", text.lower()) if w not in STOP]


def pdf_pages(pdf: Path) -> list[str]:
    """Text of each page, cached by path + size + modification time."""
    st = pdf.stat()
    key = hashlib.sha1(f"{pdf}|{st.st_size}|{st.st_mtime_ns}".encode()).hexdigest()
    cached = CACHE / f"{key}.json"
    if cached.exists():
        return json.loads(cached.read_text())
    exe = shutil.which("pdftotext") or "/opt/homebrew/bin/pdftotext"
    p = subprocess.run([exe, "-q", str(pdf), "-"], capture_output=True, text=True, timeout=120)
    pages = p.stdout.split("\f") if p.returncode == 0 else []
    CACHE.mkdir(parents=True, exist_ok=True)
    cached.write_text(json.dumps(pages))
    return pages


class Pages:
    """TF-IDF vectors of every page of a course's PDFs. background: the text of the class's
    other lectures. A query word is weighted by how distinctive it is for this lecture among
    them too, so words every lecture uses ("notes", "example", "class") stop matching pages:
    without that, a Calculus lecture with no slides of its own matched the intro slides
    better (0.29) than a Physics lecture matched its own deck (0.28)."""

    def __init__(self, course: Path, background: list[str] = ()):
        self.items: list[tuple[str, int, str]] = []  # (file name, page number, text)
        for sub in FOLDERS:
            for pdf in sorted((course / sub).rglob("*.pdf")) if (course / sub).is_dir() else []:
                if ADMIN.search(pdf.name):
                    continue
                try:
                    pages = pdf_pages(pdf)
                except (OSError, subprocess.SubprocessError):
                    continue
                self.items += [(pdf.name, i, t) for i, t in enumerate(pages, 1) if len(words(t)) >= 8]
        df = Counter(w for _, _, t in self.items for w in set(words(t)))
        n = max(len(self.items), 1)
        self.idf = {w: math.log(n / c) + 1 for w, c in df.items()}
        self.vecs = [self.vector(t) for _, _, t in self.items]
        ldf = Counter(w for t in background for w in set(words(t)))
        self.lidf = {w: math.log((len(background) + 1) / (c + 1)) for w, c in ldf.items()} \
            if len(background) >= 3 else {}

    def vector(self, text: str, query: bool = False) -> dict[str, float]:
        tf = Counter(w for w in words(text) if w in self.idf)
        v = {w: (1 + math.log(c)) * self.idf[w] for w, c in tf.items()}
        if query and self.lidf:
            top = max(self.lidf.values())
            v = {w: x * self.lidf.get(w, top) for w, x in v.items()}
        norm = math.sqrt(sum(x * x for x in v.values())) or 1.0
        return {w: x / norm for w, x in v.items()}

    def ranked(self, text: str, files: set[str] | None = None) -> list[tuple[float, int]]:
        q = self.vector(text, query=True)
        scores = []
        for i, v in enumerate(self.vecs):
            if files is None or self.items[i][0] in files:
                scores.append((sum(x * v.get(w, 0.0) for w, x in q.items()), i))
        return sorted(scores, reverse=True)


def course_dir(lectures_folder: Path | None) -> Path | None:
    """~/School/PHYS110 from the class's @folder ~/School/PHYS110/Lectures."""
    return lectures_folder.parent if lectures_folder else None


def meetings_dir() -> Path:
    return Path(os.environ.get(
        "MEETINGS_DIR",
        Path.home() / "Library/Mobile Documents/com~apple~CloudDocs/Meetings",
    )).expanduser()


def has_slide_pdfs(course: Path | None) -> bool:
    if not course:
        return False
    for sub in FOLDERS:
        folder = course / sub
        if not folder.is_dir():
            continue
        for pdf in folder.rglob("*.pdf"):
            if not ADMIN.search(pdf.name):
                return True
    return False


def canvas_course_dir(cls: str | None) -> Path | None:
    """Meetings/Canvas/<class>/, where Make word lists keeps that class's Canvas files."""
    if not cls or "/" in cls or cls in (".", ".."):
        return None
    folder = meetings_dir() / "Canvas" / cls
    return folder if folder.is_dir() else None


def slides_dir(lectures_folder: Path | None, cls: str | None = None) -> Path | None:
    """The @folder course if it has slide PDFs; otherwise the saved Canvas files."""
    course = course_dir(lectures_folder)
    if has_slide_pdfs(course):
        return course
    canvas = canvas_course_dir(cls)
    if has_slide_pdfs(canvas):
        return canvas
    return course


def best_files(pages: Pages, text: str, n: int = 2) -> set[str]:
    score: dict[str, float] = defaultdict(float)
    for s, i in pages.ranked(text)[:12]:
        score[pages.items[i][0]] += s
    return set(sorted(score, key=score.get, reverse=True)[:n])


def title(text: str) -> str:
    line = next((l.strip() for l in text.splitlines() if len(l.strip()) > 3), "")
    return line if len(line) <= 60 else line[:57] + "…"


def markers(turns: list, folder: Path | None, background: list[str] = (), cls: str | None = None) -> dict[int, str]:
    """Turn index -> marker line, where the best-matching page changes. turns have .start/.text;
    background: the text of the class's other lectures."""
    course = slides_dir(folder, cls)
    if not course or not turns:
        return {}
    pages = Pages(course, background)
    if not pages.items:
        return {}
    files = best_files(pages, " ".join(t.text for t in turns))
    out, last, i, strong = {}, None, 0, 0
    while i < len(turns):
        j, end = i, turns[i].start + WINDOW
        while j < len(turns) and turns[j].start < end:
            j += 1
        j = max(j, i + 1)
        ranked = pages.ranked(" ".join(t.text for t in turns[i:j]), files)
        if ranked and ranked[0][0] >= MIN_SIM:
            strong += 1
            name, page, text = pages.items[ranked[0][1]]
            if (name, page) != last:
                out[i] = f"▸ Slides: {name} p. {page}" + (f" · {title(text)}" if title(text) else "")
                last = (name, page)
        i = j
    return out if strong >= 2 else {}  # one lucky window is not a lecture that follows these slides


def terms(text: str, folder: Path | None, background: list[str] = (), limit: int = 40, cls: str | None = None) -> list[str]:
    """Distinctive words of the pages that best match this lecture, as they are capitalised there."""
    course = slides_dir(folder, cls)
    if not course:
        return []
    pages = Pages(course, background)
    top = [i for s, i in pages.ranked(text)[:8] if s >= MIN_SIM]
    if not top:
        return []
    weight: Counter = Counter()
    forms: dict[str, Counter] = defaultdict(Counter)
    for i in top:
        for raw in re.findall(r"[A-Za-z][A-Za-z'-]{4,}", pages.items[i][2]):
            w = raw.lower()
            if w in STOP or w not in pages.idf:
                continue
            weight[w] += pages.idf[w]
            forms[w][raw] += 1
    common = math.log(max(len(pages.items), 1) / 20) + 1  # in more than 1 page of 20: too common
    picked = [w for w, _ in weight.most_common() if pages.idf[w] > common]
    return [forms[w].most_common(1)[0][0] for w in picked[:limit]]

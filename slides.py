"""Match a lecture to slides, page by page, by what was said.

A recording can carry its own deck: PDF or PPTX files copied beside the audio, listed in
`<stem>.slides.json`. That deck is the slide source for that lecture. When none is attached,
the pages are every PDF in Slides/, Resources/ and Other/ of the class's course folder
(the parent of its @folder), except course admin (syllabus, schedule, office hours, ...).
When that folder has no such PDFs, the PDFs saved from Canvas under Meetings/Canvas/<class>/
are used instead.
Pages are compared with the transcript by TF-IDF cosine similarity, plain Python.

- markers(): where the lecture moves on to another page, the line to put above that turn,
  "▸ Slides: class07preclass.pdf p. 4 · Rolling without slipping". For a course folder, only
  pages of the two files that match the whole lecture best, so a stray textbook page doesn't
  interrupt. An attached deck uses every file the student named.
- terms(): distinctive words of the best-matching pages, in their usual capitalisation, as
  extra hotwords for the accurate model. Course-folder terms stay off unless SLIDE_TERMS=1.
  An attached deck always contributes its terms: the student named that lecture's slides.

PDF pages are read with PDFKit, which is part of macOS, through the small program tools/pdftext.swift.
On Windows it is pypdf, which comes with Lectern's Python. PPTX pages are read from the slide XML.
Extracted text is cached per file in ~/Library/Caches/meeting-transcriber-slides/; what an earlier
version stored there from pdftotext stays in use, because the markers come out as good.
A file that can't be read (damaged, or locked with a password) is left out, and tried again the
next time. One with only pictures has no words to match, so it gives no markers.
"""

from __future__ import annotations

import contextlib
import hashlib
import json
import math
import os
import re
import shutil
import subprocess
import zipfile
from collections import Counter, defaultdict
from pathlib import Path
from xml.etree import ElementTree

import sys
sys.dont_write_bytecode = True  # a compiled copy beside it would break the Mac app's signature
import osdep
from runtime import beside, own_program

CACHE = Path(os.environ.get("CACHES_DIR") or osdep.caches_dir()).expanduser() / "meeting-transcriber-slides"
FOLDERS = ("Slides", "Resources", "Other")
ADMIN = re.compile(r"syllabus|outline|schedule|office|assignment|lists|rubric|demo|basic information", re.I)
MIN_SIM = 0.28      # weakest 2-minute match that earns a marker (2026-10-22: lectures with their own
                    # slides scored 0.29-0.77 where the slide changed; one without, at most 0.26)
WINDOW = 120.0      # seconds of transcript matched against the pages at a time
DECK_EXTS = {".pdf", ".pptx"}
MAX_DECK_BYTES = 15 * 1024 * 1024
MAX_PPTX_SLIDES = 200
A_T = re.compile(r"<a:t(?:\s[^>]*)?>(.*?)</a:t>", re.S)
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


def _cache_key(path: Path) -> str:
    st = path.stat()
    return hashlib.sha1(f"{path}|{st.st_size}|{st.st_mtime_ns}".encode()).hexdigest()


def _read_cache(cached: Path) -> list[str] | None:
    """The stored pages, or None when they have to be read from the file again: nothing is stored,
    it was written only halfway, or it is the empty list that a failed read once left there."""
    try:
        pages = json.loads(cached.read_text())
    except (OSError, ValueError):
        return None
    whole = isinstance(pages, list) and pages and all(isinstance(p, str) for p in pages)
    return pages if whole else None


def _write_cache(cached: Path, pages: list[str]) -> None:
    """Store the pages in one step, so that a run that is stopped leaves the whole file or none.
    Without room for it the lecture still gets its markers: the pages are read again next time."""
    part = cached.with_name(f"{cached.name}.part")   # one name, so that the next run writes over what a stopped one left
    try:
        CACHE.mkdir(parents=True, exist_ok=True)
        part.write_text(json.dumps(pages))
        osdep.replace(part, cached)
    except OSError:
        with contextlib.suppress(OSError):
            part.unlink()


def _cached_pages(path: Path, extract) -> list[str]:
    cached = CACHE / f"{_cache_key(path)}.json"
    pages = _read_cache(cached)
    if pages is None:
        pages = extract()
        if pages:
            _write_cache(cached, pages)
    return pages


def pdf_pages(pdf: Path) -> list[str]:
    """Text of each page, cached by path + size + modification time. Raises when it can't be read."""
    def extract() -> list[str]:
        kit = None if osdep.WINDOWS else own_program("pdftext", "PDFKit")
        if kit:
            p = subprocess.run([str(kit), str(pdf)], capture_output=True, timeout=120, check=True)
            return json.loads(p.stdout)["pages"]
        exe = shutil.which("pdftotext")
        if osdep.WINDOWS and not exe:   # as good as nobody has it there. pypdf comes with Lectern's Python
            import pypdf
            return [page.extract_text() for page in pypdf.PdfReader(pdf).pages]
        # Linux, or a checkout on a Mac without a Swift compiler
        p = subprocess.run([exe or "pdftotext", "-q", str(pdf), "-"], capture_output=True, encoding="utf-8", errors="replace",
                           timeout=120, check=True)
        return p.stdout.split("\f")
    return _cached_pages(pdf, extract)


def _unescape_xml(text: str) -> str:
    return (text.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">")
            .replace("&quot;", '"').replace("&apos;", "'").replace("&#39;", "'"))


def _pptx_slide_text(xml: str) -> str:
    bits = [_unescape_xml(re.sub(r"<[^>]+>", "", m)).strip() for m in A_T.findall(xml)]
    text = "\n".join(b for b in bits if b)
    if text:
        return text
    # Some decks put text in other runs. Fall back to every element's text.
    try:
        root = ElementTree.fromstring(xml)
    except ElementTree.ParseError:
        return ""
    return "\n".join(t.strip() for t in root.itertext() if t and t.strip())


def pptx_pages(pptx: Path) -> list[str]:
    """Text of each slide, cached by path + size + modification time."""
    def extract() -> list[str]:
        pages: list[str] = []
        with zipfile.ZipFile(pptx) as zf:
            for i in range(1, MAX_PPTX_SLIDES + 1):
                try:
                    xml = zf.read(f"ppt/slides/slide{i}.xml").decode("utf-8", "replace")
                except KeyError:
                    break
                pages.append(_pptx_slide_text(xml))
        return pages
    return _cached_pages(pptx, extract)


def deck_pages(path: Path) -> list[str]:
    ext = path.suffix.lower()
    if ext == ".pdf":
        return pdf_pages(path)
    if ext == ".pptx":
        return pptx_pages(path)
    return []


def sidecar_path(anchor: Path) -> Path:
    """`lecture.m4a` or `lecture.json` → `lecture.slides.json`."""
    return beside(anchor, ".slides.json")


def folder_path(anchor: Path) -> Path:
    """`lecture.m4a` or `lecture.json` → `lecture.slides/`."""
    return beside(anchor, ".slides")


def load_attached(anchor: Path | None) -> list[tuple[str, Path]]:
    """Original file name and stored path of each deck attached beside `anchor`."""
    if anchor is None:
        return []
    side = sidecar_path(anchor)
    folder = folder_path(anchor)
    if not side.is_file():
        return []
    try:
        data = json.loads(side.read_text())
    except (OSError, ValueError):
        return []
    raw = data.get("files") if isinstance(data, dict) else data
    if not isinstance(raw, list):
        return []
    out: list[tuple[str, Path]] = []
    for item in raw:
        if isinstance(item, str):
            name, stored = item, item
        elif isinstance(item, dict):
            stored = str(item.get("stored") or item.get("name") or "").strip()
            name = str(item.get("name") or stored).strip()
        else:
            continue
        if not stored or "/" in stored or "\\" in stored or stored in (".", ".."):
            continue
        path = folder / stored
        if path.is_file() and path.suffix.lower() in DECK_EXTS:
            out.append((name or stored, path))
    return out


def attached_names(anchor: Path | None) -> list[str]:
    return [name for name, _ in load_attached(anchor)]


def decks_for(audio: Path | None = None, transcript: Path | None = None) -> list[tuple[str, Path]]:
    """Attached decks beside the audio, or beside the transcript when the audio has none."""
    decks = load_attached(audio)
    if decks:
        return decks
    return load_attached(transcript)


def move_attached(src: Path, dest: Path) -> None:
    """Keep the slides sidecar and copied decks with the audio when the recording is moved."""
    for side, new in ((sidecar_path(src), sidecar_path(dest)), (folder_path(src), folder_path(dest))):
        if not side.exists():
            continue
        if new.exists():
            if new.is_dir():
                shutil.rmtree(new)
            else:
                new.unlink()
        shutil.move(str(side), str(new))


class Pages:
    """TF-IDF vectors of every page of a course's PDFs, or of an attached deck.
    background: the text of the class's other lectures. A query word is weighted by how
    distinctive it is for this lecture among them too, so words every lecture uses
    ("notes", "example", "class") stop matching pages: without that, a Calculus lecture
    with no slides of its own matched the intro slides better (0.29) than a Physics
    lecture matched its own deck (0.28)."""

    def __init__(self, course: Path | None, background: list[str] = (),
                 decks: list[tuple[str, Path]] | None = None):
        self.items: list[tuple[str, int, str]] = []  # (file name, page number, text)
        if decks:
            for name, path in decks:
                try:
                    pages = deck_pages(path)
                except Exception:  # damaged inside, locked, no such tool: the other decks still count
                    continue
                self.items += [(name, i, t) for i, t in enumerate(pages, 1) if len(words(t)) >= 8]
        elif course:
            for sub in FOLDERS:
                for pdf in sorted((course / sub).rglob("*.pdf")) if (course / sub).is_dir() else []:
                    if ADMIN.search(pdf.name):
                        continue
                    try:
                        pages = pdf_pages(pdf)
                    except Exception:
                        continue
                    self.items += [(pdf.name, i, t) for i, t in enumerate(pages, 1) if len(words(t)) >= 8]
        said = [words(t) for _, _, t in self.items]
        df = Counter(w for page in said for w in set(page))
        n = max(len(self.items), 1)
        self.idf = {w: math.log(n / c) + 1 for w, c in df.items()}
        # file name -> word -> the pages it is on, and its weight there
        self.on: dict[str, dict[str, list[tuple[int, float]]]] = defaultdict(lambda: defaultdict(list))
        for i, page in enumerate(said):
            there = self.on[self.items[i][0]]
            for w, x in self._weights(page).items():
                there[w].append((i, x))
        ldf = Counter(w for t in background for w in set(words(t)))
        self.lidf = {w: math.log((len(background) + 1) / (c + 1)) for w, c in ldf.items()} \
            if len(background) >= 3 else {}

    def _weights(self, said: list[str], query: bool = False) -> dict[str, float]:
        tf = Counter(w for w in said if w in self.idf)
        v = {w: (1 + math.log(c)) * self.idf[w] for w, c in tf.items()}
        if query and self.lidf:
            top = max(self.lidf.values())
            v = {w: x * self.lidf.get(w, top) for w, x in v.items()}
        norm = math.sqrt(sum(x * x for x in v.values())) or 1.0
        return {w: x / norm for w, x in v.items()}

    def ranked(self, text: str, files: set[str] | None = None) -> list[tuple[float, int]]:
        q = self._weights(words(text), query=True)
        both: dict[int, list[float]] = {i: [] for i, item in enumerate(self.items) if files is None or item[0] in files}
        for name, there in self.on.items():
            if files is None or name in files:
                for w, x in q.items():
                    for i, y in there.get(w, ()):
                        both[i].append(x * y)
        return sorted(((sum(products), i) for i, products in both.items()), reverse=True)


def course_dir(lectures_folder: Path | None) -> Path | None:
    """~/School/PHYS110 from the class's @folder ~/School/PHYS110/Lectures."""
    return lectures_folder.parent if lectures_folder else None


def meetings_dir() -> Path:
    return Path(os.environ.get(
        "MEETINGS_DIR",
        osdep.meetings_dir(),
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
    if not cls or "/" in cls or "\\" in cls or cls in (".", ".."):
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


def _pages_for(folder: Path | None, background: list[str], cls: str | None,
               audio: Path | None, transcript: Path | None) -> tuple[Pages | None, bool]:
    decks = decks_for(audio, transcript)
    if decks:
        pages = Pages(None, background, decks=decks)
        return (pages if pages.items else None), True
    course = slides_dir(folder, cls)
    if not course:
        return None, False
    pages = Pages(course, background)
    return (pages if pages.items else None), False


def markers(turns: list, folder: Path | None, background: list[str] = (), cls: str | None = None,
            audio: Path | None = None, transcript: Path | None = None) -> dict[int, str]:
    """Turn index -> marker line, where the best-matching page changes. turns have .start/.text;
    background: the text of the class's other lectures."""
    if not turns:
        return {}
    pages, attached = _pages_for(folder, background, cls, audio, transcript)
    if not pages:
        return {}
    files = None if attached else best_files(pages, " ".join(t.text for t in turns))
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


def terms(text: str, folder: Path | None, background: list[str] = (), limit: int = 40,
          cls: str | None = None, audio: Path | None = None,
          transcript: Path | None = None) -> list[str]:
    """Distinctive words of the pages that best match this lecture, as they are capitalised there."""
    pages, _attached = _pages_for(folder, background, cls, audio, transcript)
    if not pages:
        return []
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


def has_attached(audio: Path | None = None, transcript: Path | None = None) -> bool:
    return bool(decks_for(audio, transcript))

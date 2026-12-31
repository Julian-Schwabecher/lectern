"""The text of a class's documents, for the word lists that the app makes from them.

    echo '["C:\\\\Course\\\\syllabus.pdf", "C:\\\\Course\\\\week 1.docx"]' | PY ENGINE\\read_documents.py

Prints one line for each file, in their order and as soon as it is read: {"path": "…", "text": "…"}, or {"path": "…", "error": "…"}
for one that can't be read. HTML stays as it is: the app takes the tags out. The readers are the engine's own: slides.py for PDF
and PPTX, osdep.py for DOCX and RTF, import_transfer.py for plain text in any encoding.
"""
from __future__ import annotations

import json
import logging
import sys
import zipfile
from pathlib import Path

sys.dont_write_bytecode = True
import import_transfer
import osdep
import slides

PAGES = 40                  # of a PDF or a deck. A textbook's later pages would only cost time
LETTERS = 2_000_000
UNPACKED = 200_000_000      # a .docx or .pptx that says it is larger than this is no document


def pdf_text(path: Path) -> str:
    if osdep.WINDOWS:
        import pypdf
        pages = pypdf.PdfReader(path).pages
        if len(pages) > PAGES:      # slides.py reads and keeps all of them
            return "\n".join(pages[i].extract_text() for i in range(PAGES))
    return "\n".join(slides.pdf_pages(path)[:PAGES])


def text_of(path: Path) -> str:
    kind = path.suffix.lower()
    if kind in (".docx", ".pptx"):
        with zipfile.ZipFile(path) as z:
            if sum(i.file_size for i in z.infolist() if i.filename.endswith(".xml")) > UNPACKED:
                raise ValueError("too large when it is unpacked")
    if kind == ".pdf":
        return pdf_text(path)
    if kind == ".pptx":
        return "\n".join(slides.pptx_pages(path)[:PAGES])
    if kind in (".docx", ".rtf"):
        return osdep.document_text(path)
    return import_transfer.decode(path.read_bytes())


def whole(text: str) -> str:
    """Half of a surrogate pair is no character, and the app's JSON reader refuses it. pypdf gives one for some formulas."""
    return text.encode("utf-16-le", "surrogatepass").decode("utf-16-le", "replace")


def main() -> int:
    logging.getLogger("pypdf").setLevel(logging.CRITICAL)   # it says a lot about PDFs that are read well all the same
    for name in json.loads(sys.stdin.read()):
        said = {"path": name}
        try:
            said["text"] = whole(text_of(Path(name))[:LETTERS])
        except Exception as e:   # damaged, locked with a password, gone: the others still count
            said["error"] = whole(str(e) or type(e).__name__)
            print(f"read_documents: {Path(name).name}: {said['error']}", file=sys.stderr)
        print(json.dumps(said), flush=True)
    return 0


if __name__ == "__main__":
    osdep.begin()
    sys.exit(main())

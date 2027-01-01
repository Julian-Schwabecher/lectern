"""The text of a PDF timetable, with where it stands on the page: `read_timetable.py file.pdf`.

Prints one JSON object, {"pages": [{"text": "...", "items": [{"text", "x", "y", "w", "h"}]}]} or {"error": "a sentence"}, and writes nothing.
A position is a part of the page as it is shown, from 0 to 1, its origin at the bottom left. pypdf's own text visitor gives a whole row of a
table as one piece, so the glyphs are placed here (text matrix x current transformation matrix, with the widths of pypdf's fonts) and joined
again: what stands on one baseline and belongs together is one item, and the columns of a grid stay apart.
"""
from __future__ import annotations

import json
import math
import sys
from pathlib import Path

sys.dont_write_bytecode = True   # before the next lines, or Python would write beside the engine
HERE = Path(__file__).resolve().parent
if not (HERE / "osdep.py").is_file():   # in the repository; installed, the engine is one folder
    sys.path.append(str(HERE.parent.parent / "engine"))

import osdep  # noqa: E402

PAGES = 12
GLYPHS = 100_000   # on one page: more is no timetable
IDENTITY = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)
LOCKED = "That PDF is locked with a password. Save a copy without one, and add that."
DAMAGED = "That PDF is damaged, or is no PDF, so it can't be read."


def times(m, n):
    """The matrix that does m and then n."""
    return (m[0] * n[0] + m[1] * n[2], m[0] * n[1] + m[1] * n[3], m[2] * n[0] + m[3] * n[2], m[2] * n[1] + m[3] * n[3],
            m[4] * n[0] + m[5] * n[2] + n[4], m[4] * n[1] + m[5] * n[3] + n[5])


def glyphs(page, reader) -> list:
    """Every character of the page: (character, start, end, size, which text object), the two points in the page's own space."""
    from pypdf.generic import ContentStream
    from pypdf.generic._font import Font

    out: list = []
    block = 0

    def fonts_of(resources) -> dict:
        found = {}
        for name, font in (resources.get("/Font") or {}).items():
            try:
                found[name] = Font.from_font_resource(font.get_object())
            except Exception:   # a font that can't be read leaves its text out
                pass
        return found

    def walk(operations, resources, ctm, depth) -> None:
        nonlocal block
        fonts = fonts_of(resources)
        # The graphics state: font, size, character and word spacing, horizontal scaling, leading, rise.
        font, size, tc, tw, tz, tl, ts = None, 0.0, 0.0, 0.0, 100.0, 0.0, 0.0
        saved: list = []
        tm = line = IDENTITY

        def move(x, y) -> None:
            nonlocal tm, line
            tm = line = times((1, 0, 0, 1, x, y), line)

        def show(value) -> None:
            nonlocal tm
            if font is None:
                return
            data = getattr(value, "original_bytes", value)
            raw = font.decode(data) if isinstance(data, bytes) else data
            for code in raw:
                if len(out) >= GLYPHS:
                    return
                advance = font.get_advance(code, font_size=size, character_spacing=tc, word_spacing=tw, horizontal_scaling=tz / 100) / 1000
                at = times(tm, ctm)
                start = (ts * at[2] + at[4], ts * at[3] + at[5])
                end = (start[0] + advance * at[0], start[1] + advance * at[1])
                height = abs(size) * math.hypot(at[2], at[3])
                for char in "".join(font.get_unicode_characters(code)):
                    out.append((char, start, end, height, block))
                tm = times((1, 0, 0, 1, advance, 0), tm)

        for operands, op in operations:
            try:
                if op == b"q":
                    saved.append((ctm, font, size, tc, tw, tz, tl, ts))
                elif op == b"Q" and saved:
                    ctm, font, size, tc, tw, tz, tl, ts = saved.pop()
                elif op == b"cm":
                    ctm = times(tuple(float(v) for v in operands), ctm)
                elif op == b"BT":
                    tm = line = IDENTITY
                    block += 1
                elif op == b"Tf":
                    font, size = fonts.get(operands[0]), float(operands[1])
                elif op == b"Tc":
                    tc = float(operands[0])
                elif op == b"Tw":
                    tw = float(operands[0])
                elif op == b"Tz":
                    tz = float(operands[0])
                elif op == b"TL":
                    tl = float(operands[0])
                elif op == b"Ts":
                    ts = float(operands[0])
                elif op in (b"Td", b"TD"):
                    if op == b"TD":
                        tl = -float(operands[1])
                    move(float(operands[0]), float(operands[1]))
                    block += 1
                elif op == b"Tm":
                    tm = line = tuple(float(v) for v in operands)
                    block += 1
                elif op == b"T*":
                    move(0, -tl)
                elif op == b"Tj":
                    show(operands[0])
                elif op in (b"'", b'"'):
                    if op == b'"':
                        tw, tc = float(operands[0]), float(operands[1])
                    move(0, -tl)
                    show(operands[-1])
                elif op == b"TJ":
                    for piece in operands[0]:
                        if isinstance(piece, (str, bytes)):
                            show(piece)
                        else:
                            tm = times((1, 0, 0, 1, -float(piece) / 1000 * size * tz / 100, 0), tm)
                elif op == b"Do" and depth < 8:
                    form = (resources.get("/XObject") or {})[operands[0]].get_object()
                    if form.get("/Subtype") == "/Form":
                        matrix = tuple(float(v) for v in form.get("/Matrix", IDENTITY))
                        inner = form.get("/Resources")
                        walk(ContentStream(form, reader).operations, inner.get_object() if inner is not None else resources, times(matrix, ctm), depth + 1)
            except (ArithmeticError, IndexError, KeyError, TypeError, ValueError):
                continue   # one broken operator is no reason to lose the page

    contents = page.get_contents()
    if contents is not None:
        resources = page.get("/Resources")
        inherited = page
        while resources is None and "/Parent" in inherited:
            inherited = inherited["/Parent"].get_object()
            resources = inherited.get("/Resources")
        walk(contents.operations, resources.get_object() if resources is not None else {}, IDENTITY, 0)
    return out


def shown(page):
    """A point of the page's space to where it is seen: turned as /Rotate says, cut to the crop box, 0 to 1 from the bottom left."""
    box = page.cropbox
    left, bottom, right, top = float(box.left), float(box.bottom), float(box.right), float(box.top)
    width, height = abs(right - left) or 1.0, abs(top - bottom) or 1.0
    turn = int(page.get("/Rotate", 0) or 0) % 360
    across, up = (height, width) if turn in (90, 270) else (width, height)

    def place(point):
        u, v = point[0] - min(left, right), point[1] - min(bottom, top)
        x, y = (v, width - u) if turn == 90 else (width - u, height - v) if turn == 180 else (height - v, u) if turn == 270 else (u, v)
        return x, y
    return place, across, up


def items(found: list, place, across: float, up: float) -> list[dict]:
    """The words of one baseline that belong together. A gap wider than a letter is high parts two columns."""
    level, turned = [], []
    for char, start, end, size, block in found:
        a, b = place(start), place(end)
        upright = b[0] >= a[0] and abs(b[1] - a[1]) <= abs(b[0] - a[0]) * 0.1
        (level if upright else turned).append((char, a, b, size, block))

    # The rows, from the top: what is within a third of a letter's height stands on one baseline.
    rows: list[list] = []
    for glyph in sorted(level, key=lambda g: -g[1][1]):
        if rows and rows[-1][0][1][1] - glyph[1][1] <= 0.3 * max(rows[-1][0][3], glyph[3]):
            rows[-1].append(glyph)
        else:
            rows.append([glyph])
    pieces: list[list] = []   # text, x0, x1, baseline, size, block
    for row in rows:
        last, space = None, False
        for char, a, b, size, block in sorted(row, key=lambda g: g[1][0]):
            if char.isspace() or not char.isprintable():
                space = True
                continue
            gap = a[0] - last[2] if last else 0.0
            high = max(size, last[4]) if last else size
            if last and char == last[0][-1] and abs(a[0] - last[6]) < 0.2 * high:
                continue   # drawn twice, to look bold
            if last is None or gap > 0.9 * high or (block != last[5] and gap > 0.45 * high):
                last = [char, a[0], b[0], a[1], size, block, a[0]]
                pieces.append(last)
            else:
                last[0] += (" " if space or gap > 0.17 * high else "") + char
                last[2], last[4], last[5], last[6] = max(last[2], b[0]), max(last[4], size), block, a[0]
            space = False

    out = []

    def add(text, x0, y0, x1, y1) -> None:
        if text.strip() and 0 <= (x0 + x1) / 2 <= across and 0 <= (y0 + y1) / 2 <= up:
            out.append({"text": clean(text.strip()), "x": round(x0 / across, 5), "y": round(y0 / up, 5),
                        "w": round((x1 - x0) / across, 5), "h": round((y1 - y0) / up, 5)})
    for text, x0, x1, base, size, *_ in pieces:
        add(text, x0, base - 0.2 * size, x1, base + 0.8 * size)
    # Text that runs up or down the page (day names beside a grid): one item for each text object.
    sideways: dict[int, list] = {}
    for glyph in turned:
        sideways.setdefault(glyph[4], []).append(glyph)
    for run in sideways.values():
        xs = [p[0] for g in run for p in (g[1], g[2])]
        ys = [p[1] for g in run for p in (g[1], g[2])]
        half = max(g[3] for g in run) / 2
        add("".join(g[0] for g in run), min(xs) - half, min(ys), max(xs) + half, max(ys))
    return out


def clean(text: str) -> str:
    """Without the halves of characters that a broken font table can give, which no JSON reader takes."""
    return text.encode("utf-8", "replace").decode("utf-8")


def read(path: str) -> dict:
    try:
        import pypdf
    except ImportError:
        return {"error": "Lectern's PDF reader is missing. Install Lectern again."}
    try:
        reader = pypdf.PdfReader(path)
        if reader.is_encrypted:
            try:
                opened = reader.decrypt("")   # many are only locked against changes
            except Exception:   # AES needs a package that the installer does not have
                opened = 0
            if not opened:
                return {"error": LOCKED}
        pages = []
        for number in range(min(len(reader.pages), PAGES)):
            page = reader.pages[number]
            try:
                text = clean(page.extract_text())
                place, across, up = shown(page)
                pages.append({"text": text, "items": items(glyphs(page, reader), place, across, up)})
            except Exception as e:   # this page is read as a picture instead
                print(f"page {number + 1}: {type(e).__name__}: {e}", file=sys.stderr)
                pages.append({"text": "", "items": []})
        return {"pages": pages}
    except Exception as e:   # pypdf raises all sorts on a broken file
        print(f"{type(e).__name__}: {e}", file=sys.stderr)
        return {"error": DAMAGED}


def main() -> int:
    osdep.begin()
    if len(sys.argv) != 2:
        print("usage: read_timetable.py file.pdf", file=sys.stderr)
        return 2
    print(json.dumps(read(sys.argv[1])))
    return 0


if __name__ == "__main__":
    sys.exit(main())

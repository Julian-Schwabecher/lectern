"""The main text of a Word 97-2003 .doc, for Windows, where no textutil reads it. After [MS-CFB] and [MS-DOC].

A .doc is a small file system (FAT, directory, streams) with the text in pieces that a table points to. Every number
in it can be wrong, so everything is checked, and whatever does not add up ends in a ValueError with a sentence for
the person who imports it. Headers, footnotes and text boxes are not part of the lecture and are left out.

`python3 word_doc.py --selftest` makes its own files and reads them.
"""

from __future__ import annotations

import html
import re
import struct
import sys
from pathlib import Path

_MAGIC = b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1"
_LIMIT = 200 << 20      # bytes of a file: pictures make a .doc big, its text never
_CHARS = 10_000_000     # of text
_LAST = 0xFFFFFFFA      # sector numbers above it are marks: end of a chain, free
# What the one byte per letter of a compressed piece stands for, where it is not the letter of that number.
_ONE_BYTE = dict(zip((0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x8B, 0x8C, 0x91, 0x92, 0x93, 0x94, 0x95,
                      0x96, 0x97, 0x98, 0x99, 0x9A, 0x9B, 0x9C, 0x9F),
                     "\u201a\u0192\u201e\u2026\u2020\u2021\u02c6\u2030\u0160\u2039\u0152\u2018\u2019\u201c\u201d\u2022"
                     "\u2013\u2014\u02dc\u2122\u0161\u203a\u0153\u0178"))


class _Unreadable(ValueError):
    pass


def _need(true, why: str = "is damaged") -> None:
    if not true:
        raise _Unreadable(why)


def text(path: Path) -> str:
    """Raises ValueError with a sentence to show."""
    try:
        with open(path, "rb") as f:
            data = f.read(_LIMIT + 1)
        _need(len(data) <= _LIMIT, "is too large")
        if not data or not _MAGIC.startswith(data[:2]):
            return _not_word(data)
        return _word(_streams(data))
    except _Unreadable as e:
        why = str(e)
    except (struct.error, IndexError):
        why = "is damaged"
    if why == "password":
        raise ValueError(f"{path.name} is protected with a password. Open it in Word and save it as .docx")
    raise ValueError(f"{path.name} {why}. Open it in Word and save it as .docx")


def _is_page(top: str) -> bool:
    """Whether it begins as a web page, after any comments. By hand: a pattern for that tries every way to divide them."""
    at = 0
    while True:
        at += len(top[at:]) - len(top[at:].lstrip())
        if not top.startswith("<!--", at):
            return bool(re.compile(r"<(?:!doctype html|html|head|body)\b", re.I).match(top, at))
        end = top.find("-->", at + 4)
        if end < 0:
            return False
        at = end + 3


def _not_word(data: bytes) -> str:
    """Other programs give a web page or plain text the name .doc. (RTF and .docx are seen to before this.)"""
    wide = data[:2] in (b"\xff\xfe", b"\xfe\xff")
    _need(data and (wide or b"\0" not in data), "is not a Word document")
    try:
        raw = data.decode("utf-16" if wide else "utf-8-sig")
    except UnicodeDecodeError:
        raw = data.decode("cp1252", "replace")
    if _is_page(raw[:4000]):
        # Not one pattern for a whole <style> block: without its end, that looks to the end again from every start.
        parts = re.split(r"(?i)(</?(?:script|style)\b)", raw)
        hidden, kept = False, []
        for part in parts:
            if re.fullmatch(r"(?i)</?(?:script|style)", part):
                hidden = part[1] != "/"
                kept.append("<x")
            else:
                kept.append(re.sub(r"[^>]+", "", part, count=1) if hidden else part)
        raw = re.sub(r"(?i)<br\b[^<>]*>|</(?:p|div|tr|li|h[1-6])\s*>", "\n", "".join(kept))
        raw = html.unescape(re.sub(r"<[^<>]*>", "", raw))
    return raw


# ---------------------------------------------------------------- the file system in the file

def _streams(data: bytes):
    """A function that gives the stream of that name in the top folder. A document that is embedded in this one has a
    WordDocument of its own, further down."""
    _need(data[:8] == _MAGIC and len(data) >= 512)
    shift, mini_shift = struct.unpack_from("<HH", data, 30)
    _need(shift in (9, 12) and mini_shift == 6)
    size = 1 << shift
    count = len(data) // size   # no chain can be longer
    first_dir, = struct.unpack_from("<I", data, 48)
    cutoff, first_mini, _, difat, _ = struct.unpack_from("<5I", data, 56)

    def sector(n: int) -> bytes:
        got = data[(n + 1) * size:(n + 2) * size]
        _need(n <= _LAST and len(got) == size, "is cut off")
        return got

    def numbers(raw: bytes) -> tuple:
        return struct.unpack(f"<{len(raw) // 4}I", raw)

    # Which sectors the table of chains is in: 109 of them are named in the header, the rest in a chain of its own.
    places, more = list(struct.unpack_from("<109I", data, 76)), set()
    while difat <= _LAST:
        _need(difat not in more and len(more) < count)
        more.add(difat)
        *here, difat = numbers(sector(difat))
        places += here
        _need(len(places) <= count + size)
    places = [n for n in places if n <= _LAST]
    _need(len(places) <= count)
    fat = [n for place in places for n in numbers(sector(place))]

    def chain(table: list, start: int, most: int, piece) -> bytes:
        got, n, seen = [], start, set()
        while n <= _LAST and len(got) < most:
            _need(n < len(table) and n not in seen)     # a chain must not go in a circle
            seen.add(n)
            got.append(piece(n))
            n = table[n]
        return b"".join(got)

    directory = chain(fat, first_dir, count, sector)
    entries = [directory[i:i + 128] for i in range(0, len(directory) - 127, 128)]
    _need(entries)

    def start_and_length(entry: bytes) -> tuple[int, int]:
        start, length = struct.unpack_from("<II", entry, 116)   # the upper half of the length is junk in small files
        _need(length <= len(data), "is cut off")
        return start, length

    found, todo, seen = {}, [struct.unpack_from("<I", entries[0], 76)[0]], set()
    while todo:
        n = todo.pop()
        if n > _LAST or n in seen:
            continue
        _need(n < len(entries))
        seen.add(n)
        entry = entries[n]
        name = entry[:max(0, min(struct.unpack_from("<H", entry, 64)[0], 64) - 2)].decode("utf-16-le", "replace")
        if entry[66] == 2:
            found[name.lower()] = entry
        todo += struct.unpack_from("<II", entry, 68)

    def stream(name: str) -> bytes | None:
        entry = found.get(name.lower())
        if entry is None:
            return None
        start, length = start_and_length(entry)
        if length >= cutoff:
            got = chain(fat, start, -(-length // size), sector)
        else:
            # Small streams share one stream, the root's, in pieces of 64 bytes with a table of their own.
            root_start, root_length = start_and_length(entries[0])
            small = chain(fat, root_start, -(-root_length // size), sector)
            table = list(numbers(chain(fat, first_mini, count, sector)))

            def bit(n: int) -> bytes:
                got = small[n * 64:n * 64 + 64]
                _need(len(got) == 64, "is cut off")
                return got
            got = chain(table, start, -(-length // 64), bit)
        _need(len(got) >= length, "is cut off")
        return got[:length]
    return stream


# ---------------------------------------------------------------- the document in the streams

def _word(stream) -> str:
    if stream("EncryptedPackage") is not None:
        raise _Unreadable("password")
    doc = stream("WordDocument")
    _need(doc is not None and len(doc) >= 32, "has no Word text in it")
    ident, version = struct.unpack_from("<HH", doc)
    _need(ident != 0xA5DC and (ident != 0xA5EC or version >= 101), "is from Word 95 or older, which Lectern cannot read")
    _need(ident == 0xA5EC, "has no Word text in it")
    flags, = struct.unpack_from("<H", doc, 10)
    if flags & 0x0100:
        raise _Unreadable("password")
    table = stream("1Table" if flags & 0x0200 else "0Table")
    _need(table is not None and len(doc) >= 0x1AA)
    length, = struct.unpack_from("<i", doc, 0x4C)       # ccpText: how many letters the main text has
    at, size = struct.unpack_from("<II", doc, 0x1A2)    # fcClx, lcbClx
    _need(0 <= length <= _CHARS and at + size <= len(table))
    clx = table[at:at + size]
    i = 0
    while i < len(clx) and clx[i] == 1:                 # changes of formatting, before the piece table
        i += 3 + struct.unpack_from("<H", clx, i + 1)[0]
    _need(i < len(clx) and clx[i] == 2)
    size, = struct.unpack_from("<I", clx, i + 1)
    pieces = clx[i + 5:i + 5 + size]
    _need(len(pieces) == size and size % 12 == 4)
    n = size // 12
    starts = struct.unpack_from(f"<{n + 1}I", pieces)
    out, done = [], 0
    for k in range(n):
        if done >= length:
            break
        _need(starts[k] == done and starts[k + 1] >= done)
        letters = min(starts[k + 1], length) - done
        fc, = struct.unpack_from("<I", pieces, 4 * (n + 1) + 8 * k + 2)
        one_byte = bool(fc & 0x40000000)
        fc &= 0x3FFFFFFF
        fc, wide = (fc // 2, 1) if one_byte else (fc, 2)
        raw = doc[fc:fc + letters * wide]
        _need(len(raw) == letters * wide, "is cut off")
        out.append(raw.decode("latin-1").translate(_ONE_BYTE) if one_byte else raw.decode("utf-16-le", "surrogatepass"))
        done += letters
    _need(done == length)
    # A letter of two halves can be split between two pieces.
    return _plain("".join(out).encode("utf-16-le", "surrogatepass").decode("utf-16-le", "replace"))


def _plain(raw: str) -> str:
    """Word's marks as text. A field is 0x13, what to do, 0x14, what it shows, 0x15: only what it shows is text."""
    fields: list[bool] = []     # for each open field: still in what to do
    hidden, out = 0, []
    for part in re.split("([\x13\x14\x15])", raw):
        if part == "\x13":
            fields.append(True)
            hidden += 1
        elif part in ("\x14", "\x15"):
            if fields and fields[-1]:
                fields[-1] = False
                hidden -= 1
            if part == "\x15" and fields:
                fields.pop()
        elif not hidden:
            out.append(part)
    # A cell ends with 0x07, and a row with one more. (An empty cell looks the same and becomes a new line too.)
    kept = "".join(out).replace("\x07\x07", "\n").replace("\x07", "\t")
    kept = kept.translate({0x0D: "\n", 0x0B: "\n", 0x0C: "\n", 0x0E: "\n", 0x1E: "-"})
    return re.sub("[\x00-\x08\x0f-\x1f]", "", kept)


# ---------------------------------------------------------------- tests

def _ole(streams: dict[str, bytes], shift: int = 9) -> bytes:
    """A compound file with these streams, as small as the tests can do with."""
    size, end = 1 << shift, 0xFFFFFFFE
    sectors: list[bytes] = []
    fat: list[int] = []

    def add(raw: bytes) -> int:
        if not raw:
            return end
        start = len(sectors)
        for i in range(0, len(raw), size):
            sectors.append(raw[i:i + size].ljust(size, b"\0"))
            fat.append(len(sectors))
        fat[-1] = end
        return start

    def entry(name: str, kind: int, right: int, child: int, start: int, length: int) -> bytes:
        wide = (name + "\0").encode("utf-16-le")
        return struct.pack("<64sHBBIII36xII4x", wide, len(wide), kind, 1, 0xFFFFFFFF, right, child, start, length)

    small, table, entries = b"", [], []
    for k, (name, raw) in enumerate(streams.items()):
        if len(raw) < 4096:
            start = len(small) // 64
            units = -(-len(raw) // 64)
            table += [start + i + 1 for i in range(units - 1)] + [end] * bool(units)
            small += raw.ljust(units * 64, b"\0")
        else:
            start = add(raw)
        entries.append(entry(name, 2, k + 2 if k + 1 < len(streams) else 0xFFFFFFFF, 0xFFFFFFFF, start, len(raw)))
    root_start = add(small)
    mini_start = add(struct.pack(f"<{len(table)}I", *table))
    directory = add(entry("Root Entry", 5, 0xFFFFFFFF, 1, root_start, len(small)) + b"".join(entries))
    per, n, m = size // 4, 1, 0
    while n * per < len(fat) + n + m or max(0, n - 109) > m * (per - 1):
        n += 1
        m = -(-max(0, n - 109) // (per - 1))
    fats = [len(sectors) + i for i in range(n)]
    fat += [0xFFFFFFFD] * n + [0xFFFFFFFC] * m
    fat += [0xFFFFFFFF] * (n * per - len(fat))
    sectors += [struct.pack(f"<{per}I", *fat[i * per:(i + 1) * per]) for i in range(n)]
    difat = len(sectors) if m else end
    for i in range(m):
        here = fats[109 + i * (per - 1):109 + (i + 1) * (per - 1)]
        sectors.append(struct.pack(f"<{per}I", *here, *[0xFFFFFFFF] * (per - 1 - len(here)), len(sectors) + 1 if i + 1 < m else end))
    header = struct.pack("<8s16xHHHHH6xIIIIIIIII", _MAGIC, 0x3E, 4 if shift == 12 else 3, 0xFFFE, shift, 6,
                         0, n, directory, 0, 4096, mini_start, int(bool(table)), difat, m)
    header += struct.pack("<109I", *(fats[:109] + [0xFFFFFFFF] * (109 - len(fats[:109]))))
    return header.ljust(size, b"\0") + b"".join(sectors)


def _doc(pieces: list[tuple[str, bool]], in_file: list[int] | None = None, flags: int = 0x0200, ident: int = 0xA5EC,
         shift: int = 9, after: str = "", extra: dict[str, bytes] | None = None) -> bytes:
    """A .doc with these pieces of (text, one byte per letter), written in the order `in_file`. `after`: text of the
    footnotes, which follows the main one."""
    pieces = pieces + [(after, False)] * bool(after)
    back = {v: k for k, v in _ONE_BYTE.items()}
    body, where = bytearray(1024), [0] * len(pieces)
    for i in in_file or range(len(pieces)):
        words, one = pieces[i]
        where[i] = len(body) * 2 | 0x40000000 if one else len(body)
        body += bytes(back.get(c, ord(c)) for c in words) if one else words.encode("utf-16-le")
    cps = [0]
    for words, one in pieces:
        cps.append(cps[-1] + (len(words) if one else len(words.encode("utf-16-le")) // 2))
    plc = struct.pack(f"<{len(cps)}I", *cps) + b"".join(struct.pack("<HIH", 0, at, 0) for at in where)
    clx = b"\x01\x02\x00ab" + b"\x02" + struct.pack("<I", len(plc)) + plc
    struct.pack_into("<HH", body, 0, ident, 0xC1 if ident == 0xA5EC else 0x65)
    struct.pack_into("<H", body, 10, flags)
    struct.pack_into("<i", body, 0x4C, cps[-2] if after else cps[-1])
    struct.pack_into("<II", body, 0x1A2, 4, len(clx))
    return _ole({"WordDocument": bytes(body), "1Table" if flags & 0x0200 else "0Table": b"\0" * 4 + clx, **(extra or {})}, shift)


def _selftest() -> None:
    import random
    import tempfile
    import time
    import zipfile

    import osdep
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "a.doc"

        def read(data: bytes, by=text) -> str:
            path.write_bytes(data)
            return by(path)

        def same(got, want, what: str) -> None:
            if got != want:
                raise AssertionError(f"{what}: {got[:200]!r}, expected {want[:200]!r}")

        def refused(data: bytes, word: str, what: str) -> None:
            try:
                got = read(data)
            except ValueError as e:
                same(word in str(e) and ".docx" in str(e), True, f"{what}: {e}")
                return
            raise AssertionError(f"{what} was read: {got[:200]!r}")

        same(read(_doc([("Entropie \u201cup\u201d \u2013 caf\u00e9\r", True)])), "Entropie \u201cup\u201d \u2013 caf\u00e9\n", "compressed")
        same(read(_doc([("\u0394S \u2265 0 \U0001d465\r", False)], flags=0)), "\u0394S \u2265 0 \U0001d465\n", "UTF-16, 0Table")
        mixed = [("One, ", True), ("\u03b4\u03cd\u03bf, ", False), ("three.\r", True)]
        same(read(_doc(mixed, [2, 0, 1], after="a footnote\r")), "One, \u03b4\u03cd\u03bf, three.\n", "pieces out of order")
        same(read(_doc(mixed, shift=12)), "One, \u03b4\u03cd\u03bf, three.\n", "4096-byte sectors")
        long = "Heat flows from warm to cold.\r" * 3000
        same(read(_doc([(long, True)])), long.replace("\r", "\n"), "a long text")
        same(read(_doc([(long, False)], extra={"Data": bytes(8 << 20)})), long.replace("\r", "\n"), "a big file, with a DIFAT")
        fields = 'See \x13 HYPERLINK "x" \x14the page\x15, p.\x13 PAGE \x13 X \x14 1\x15 \x14 7\x15\x13 TOC \x15.\r'
        same(read(_doc([(fields, True)])), "See the page, p. 7.\n", "fields")
        marks = "Ada\x07Hello\x07\x07Bo\x07Hi\x07\x07non\x1estop so\x1fft\x0bnew\x0cpage\x01\x08\xa0.\r"
        same(read(_doc([(marks, True)])), "Ada\tHello\nBo\tHi\nnon-stop soft\nnew\npage\xa0.\n", "cells and marks")

        good = _doc([("secret\r", True)])
        refused(_doc([("x\r", True)], flags=0x0300), "password", "encrypted")
        refused(_ole({"EncryptedPackage": b"x" * 100}), "password", "an encrypted .docx")
        refused(_doc([("x\r", True)], ident=0xA5DC), "Word 95", "Word 95")
        refused(_ole({"Workbook": b"x" * 100}), "no Word text", "another OLE file")
        refused(b"\0\x01\x02", "not a Word", "junk")
        refused(b"", "not a Word", "an empty file")
        circle = bytearray(_doc([(long, True)]))
        fat = struct.unpack_from("<I", circle, 76)[0]
        struct.pack_into("<I", circle, (fat + 1) * 512 + 4, 0)
        refused(bytes(circle), "damaged", "a FAT that goes in a circle")
        loop = bytearray(_ole({"Workbook": b"x" * 5000}))
        struct.pack_into("<I", loop, 68, 0)
        struct.pack_into("<I", loop, 512 + 508, 0)
        refused(bytes(loop), "damaged", "a DIFAT that goes in a circle")
        for cut in [1, 2, 7, 8, 100, 511, 512, *range(513, len(good), 61)]:
            try:
                same(read(good[:cut]), "secret\n", f"cut at {cut}")
            except ValueError:
                pass
        dice = random.Random(1)
        for _ in range(1500):   # nothing but ValueError may come out
            broken = bytearray(good)
            for _ in range(dice.randint(1, 6)):
                at = dice.randrange(8, len(broken) - 4)
                broken[at:at + 4] = struct.pack("<I", dice.choice((0, 1, 2, 0x7FFFFFFF, 0xFFFFFFFE, dice.getrandbits(32))))
            try:
                read(bytes(broken))
            except ValueError:
                pass

        # Other things under the name .doc, through the engine's door.
        same(read(rb"{\rtf1\ansi Rich\par}", osdep.document_text), "Rich\n", "RTF named .doc")
        with zipfile.ZipFile(path, "w") as z:
            z.writestr("word/document.xml", '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
                       "<w:body><w:p><w:r><w:t>Zipped</w:t></w:r></w:p></w:body></w:document>")
        same(osdep.document_text(path), "Zipped\n", ".docx named .doc")
        page = b"<html><head><style>p {a: b}</style></head><body><p>Web &amp; page</p></body></html>"
        same(read(page, osdep.document_text).strip(), "Web & page", "HTML named .doc")
        same(read(b"<!-- a -->\n<!-- b --> " + page, osdep.document_text).strip(), "Web & page", "HTML after comments")
        began = time.monotonic()
        read(b"<!---->" * 500 + b"x")
        read(b"<!-- -->" * 500 + b"<")
        same(time.monotonic() - began < 2, True, "many comments take no time")
        same(read("Just text, \u00e9".encode(), osdep.document_text), "Just text, \u00e9", "text named .doc")
        same(read(good, osdep.document_text), "secret\n", "a .doc")
    print("OK")


if __name__ == "__main__":
    if sys.argv[1:] != ["--selftest"]:
        raise SystemExit("usage: word_doc.py --selftest")
    _selftest()

"""Every timetable in the parser corpus (app/testdata/parser-db)."""
import hashlib

from bed import APP, CACHE, PARSER, Box, Known, case, load_json, photo_reader, same

SET = ["-reminderOn", "YES", "-reminderMinutes", "10"]


def parse(box: Box, spec: dict):
    # Calendars give some times in UTC, and the catalog says what they are in Toronto.
    out = box.out / "slots.json"
    # The same photo is recognized once, not on every run. What another version of the reader made of it does not count.
    reader = hashlib.sha256(b"".join(p.read_bytes() for p in sorted(APP.glob("schedule*.swift")))).hexdigest()[:12]
    photos = CACHE / "ocr" / reader
    photos.mkdir(parents=True, exist_ok=True)
    pictures = (PARSER / spec["source"]).suffix in (".png", ".jpg", ".pdf")
    binary, env = photo_reader() if pictures else (box.binary, {})
    box.run([binary, "--selftest-import", PARSER / spec["source"], spec["asOf"], out, *SET],
            env={**env, "TZ": "America/Toronto", "MEETINGS_DIR": PARSER / "vocab" / spec["vocab"], "CACHES_DIR": photos})
    got = sorted(slot["key"] for slot in load_json(out)["slots"])
    want = sorted(spec.get("expect") or [])
    if spec.get("knownGap"):
        same(got == want, False, "this timetable is read now, so its knownGap mark can go; read in full")
        raise Known(f"known gap: {len(set(got) & set(want))} of {len(want)} classes")
    missing, extra = [k for k in want if k not in got], [k for k in got if k not in want]
    same({"missing": missing, "extra": extra}, {"missing": [], "extra": []}, "classes")
    same(got, want, "classes, with repeats")


for spec in load_json(PARSER / "catalog.json")["cases"]:
    case("parser", spec["id"], args=(spec,), timeout=120)(parse)

#!/usr/bin/env python3
"""Check Lectern transcript JSON against the schema in docs/schema/.

    python3 app/testdata/check_transcript.py                 the self-test app/selftest.sh runs
    python3 app/testdata/check_transcript.py lecture.json    check transcripts of your own

The self-test writes transcripts with the pipeline's own code into a temporary folder and holds
them, and the examples in the guide, to docs/schema/transcript-v<N>.schema.json. It prints OK,
or FAILED and what is wrong.

Standard library only, on the Python 3.9 that macOS ships, so it carries a small checker for the
JSON Schema keywords the transcript schema uses instead of needing a package.
"""
from __future__ import annotations

import array
import contextlib
import copy
import io
import json
import math
import os
import re
import shutil
import sys
import tempfile
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCHEMAS = ROOT / "docs" / "schema"
GUIDE = ROOT / "docs" / "GUIDE.md"

# Keywords that say nothing about a value.
NOTES = {"$schema", "$id", "$defs", "title", "description"}
TYPES = {
    "object": lambda v: isinstance(v, dict),
    "array": lambda v: isinstance(v, list),
    "string": lambda v: isinstance(v, str),
    "boolean": lambda v: isinstance(v, bool),
    "null": lambda v: v is None,
    "number": lambda v: isinstance(v, (int, float)) and not isinstance(v, bool),
    "integer": lambda v: (isinstance(v, int) and not isinstance(v, bool))
    or (isinstance(v, float) and v.is_integer()),
}


def schema_path(version: int) -> Path:
    return SCHEMAS / f"transcript-v{version}.schema.json"


def resolve(schema: dict, root: dict) -> dict:
    """Follow `$ref` to the definition it names (`#/$defs/turn`)."""
    while "$ref" in schema:
        ref = schema["$ref"]
        if not ref.startswith("#/"):
            raise ValueError(f"$ref {ref!r} points outside the schema file")
        schema = root
        for part in ref[2:].split("/"):
            schema = schema[part]
    return schema


def same(a, b) -> bool:
    """JSON equality: Python calls True == 1, JSON does not."""
    if isinstance(a, bool) or isinstance(b, bool):
        return a is b
    return a == b


def show(value) -> str:
    text = json.dumps(value, ensure_ascii=False)
    return text if len(text) <= 60 else text[:57] + "..."


def schema_errors(value, schema: dict, root: dict | None = None, at: str = "$") -> list[str]:
    """What in `value` breaks `schema`. Covers the keywords the transcript schema uses. A keyword
    it does not know is reported, so the schema cannot grow past this checker unnoticed."""
    root = schema if root is None else root
    number = TYPES["number"](value)
    errors: list[str] = []
    for key, rule in schema.items():
        if key in NOTES or key in ("then", "else"):
            continue
        if key == "$ref":
            errors += schema_errors(value, resolve(schema, root), root, at)
        elif key == "type":
            names = rule if isinstance(rule, list) else [rule]
            if not any(TYPES[n](value) for n in names):
                errors.append(f"{at}: want {' or '.join(names)}, got {show(value)}")
        elif key == "const":
            if not same(value, rule):
                errors.append(f"{at}: want {show(rule)}, got {show(value)}")
        elif key == "enum":
            if not any(same(value, r) for r in rule):
                errors.append(f"{at}: want one of {show(rule)}, got {show(value)}")
        elif key == "required":
            if isinstance(value, dict):
                errors += [f"{at}: `{name}` is missing" for name in rule if name not in value]
        elif key == "properties":
            if isinstance(value, dict):
                for name, sub in rule.items():
                    if name in value:
                        errors += schema_errors(value[name], sub, root, f"{at}.{name}")
        elif key == "items":
            if isinstance(value, list):
                for i, item in enumerate(value):
                    errors += schema_errors(item, rule, root, f"{at}[{i}]")
        elif key == "minimum":
            if number and value < rule:
                errors.append(f"{at}: {value} is below {rule}")
        elif key == "maximum":
            if number and value > rule:
                errors.append(f"{at}: {value} is above {rule}")
        elif key == "minLength":
            if isinstance(value, str) and len(value) < rule:
                errors.append(f"{at}: shorter than {rule} character(s)")
        elif key == "pattern":
            if isinstance(value, str) and not re.search(rule, value):
                errors.append(f"{at}: {show(value)} does not match {rule}")
        elif key == "allOf":
            for sub in rule:
                errors += schema_errors(value, sub, root, at)
        elif key == "if":
            branch = "else" if schema_errors(value, rule, root, at) else "then"
            errors += schema_errors(value, schema.get(branch, {}), root, at)
        else:
            errors.append(f"{at}: the schema uses `{key}`, which this checker does not know")
    return errors


def json_paths(value, at: str = "") -> set[str]:
    """Every key in a JSON value, as a path such as `turns[].words[].start`."""
    out: set[str] = set()
    if isinstance(value, list):
        for item in value:
            out |= json_paths(item, at)
    elif isinstance(value, dict):
        for key, sub in value.items():
            out.add(at + key)
            out |= json_paths(sub, f"{at}{key}[]." if isinstance(sub, list) else f"{at}{key}.")
    return out


def schema_paths(schema: dict, root: dict | None = None, at: str = "") -> set[str]:
    """Every key the schema lists, as the same kind of path."""
    root = schema if root is None else root
    out: set[str] = set()
    for key, sub in resolve(schema, root).get("properties", {}).items():
        sub = resolve(sub, root)
        out.add(at + key)
        out |= schema_paths(sub, root, f"{at}{key}.")
        if "items" in sub:
            out |= schema_paths(sub["items"], root, f"{at}{key}[].")
    return out


def guide_section() -> str:
    """The guide's "The transcript JSON" section, up to the next section."""
    text = GUIDE.read_text()
    start = text.index("\n## The transcript JSON\n")
    end = text.find("\n## ", start + 1)
    return text[start:end if end != -1 else len(text)]


def check_file(path: Path) -> tuple[bool, str]:
    """(passed, what to print) for one transcript of the user's."""
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError) as e:
        return False, f"cannot be read as JSON ({e})"
    if not isinstance(data, dict) or "schema_version" not in data:
        return True, "no schema_version: written before the format was versioned, not checked"
    version = data["schema_version"]
    if not TYPES["integer"](version) or not schema_path(int(version)).is_file():
        return False, f"schema_version {show(version)} has no schema file in {SCHEMAS}"
    errors = schema_errors(data, json.loads(schema_path(int(version)).read_text()))
    if errors:
        return False, f"does not match version {int(version)}:\n    " + "\n    ".join(errors)
    return True, f"matches version {int(version)}"


def selftest() -> int:
    root = Path(tempfile.mkdtemp(prefix="lectern-schema-"))
    # Before the pipeline is imported: it works out its folders from these, so nothing below
    # reads or writes the real Meetings folder, the saved model choice, or the cloud clients.
    choice = root / "models.json"
    os.environ.update(MEETINGS_DIR=str(root), MODEL_CONFIG=str(choice),
                      CLOUD_CLIENTS=str(root / "cloud-clients.json"), ASR_MODEL="cohere-nano")
    for name in ("MODEL_FAST", "MODEL_ACCURATE", "ACCURATE_MODEL", "ACCURATE_HOST", "MODEL_CATALOG"):
        os.environ.pop(name, None)
    sys.path.insert(0, str(ROOT / "engine"))
    import transcribe_meetings as t

    problems: list[str] = []
    try:
        problems = run_checks(t, root, choice)
    except Exception as e:  # a crash is a failed check, with the line that crashed
        tb = e.__traceback__
        while tb.tb_next:
            tb = tb.tb_next
        problems = [f"{type(e).__name__}: {e} ({Path(tb.tb_frame.f_code.co_filename).name}:{tb.tb_lineno})"]
    finally:
        shutil.rmtree(root, ignore_errors=True)
    if problems:
        print("FAILED: " + "; ".join(problems))
        return 1
    print("OK")
    return 0


def run_checks(t, root: Path, choice: Path) -> list[str]:
    problems: list[str] = []
    version = t.SCHEMA_VERSION
    if not schema_path(version).is_file():
        return [f"SCHEMA_VERSION is {version} and {schema_path(version)} does not exist"]
    schema = json.loads(schema_path(version).read_text())
    written: dict[str, dict] = {}

    def take(label: str, path: Path) -> dict:
        """Read a transcript the pipeline wrote and hold it to the schema."""
        data = json.loads(path.read_text())
        written[label] = data
        problems.extend(f"{label}: {e}" for e in schema_errors(data, schema))
        return data

    def check(name: str, got, want) -> None:
        if not same(got, want):
            problems.append(f"{name}: want {want!r}, got {got!r}")

    def quiet(fn, *args, **kwargs):
        """Run a pipeline step without its log lines: this script prints one line."""
        with contextlib.redirect_stdout(io.StringIO()):
            return fn(*args, **kwargs)

    def turn(speaker: str, start: float, text: str, timed: bool = True, **flags):
        spoken = text.split()
        words = [t.Word(w, round(start + 0.5 * i, 2), round(start + 0.5 * i + 0.4, 2), confidence=0.93)
                 for i, w in enumerate(spoken)] if timed else None
        return t.Turn(speaker, start, round(start + 0.5 * len(spoken), 2), text, words, **flags)

    # A class with a course folder and an alias, as a real word list has them.
    t.VOCAB.mkdir(parents=True, exist_ok=True)
    (t.VOCAB / "Calc.txt").write_text(f"@folder: {root / 'MAT101' / 'Lectures'}\nL'Hôpital: lopital\n")
    out = t.TRANSCRIPTS / "Calc"
    stem = "2026-11-04 14.10 Calc"
    audio = t.PROCESSED / "Calc" / f"{stem}.m4a"
    spoken = [turn("Speaker 1", 0.0, "Okay, last time we finished the definition of a limit."),
              turn("Speaker 2", 6.0, "Does the squeeze theorem need both bounds?", timed=False),
              turn("Speaker 1", 10.0, "Yes. Today we use the lopital rule on the same limit.")]
    marks = [{"t": 3.0, "label": "this matters"}]
    # What the recorder and the fast pass leave beside a recording: the timetable slot it
    # matched, and a WAV to measure.
    audio.parent.mkdir(parents=True, exist_ok=True)
    t.slot_sidecar(audio).write_text(json.dumps({
        "class": "Calc", "course": "MAT101", "room": "BA 1130",
        "scheduled_start": "2026-11-04T14:10:00-05:00", "kind": "lecture"}))
    t.capture_sidecar(audio).write_text(json.dumps({
        "mode": "mic",
        "input": {"name": "MacBook Pro Microphone", "uid": "BuiltInMicrophoneDevice", "automatic": True},
        "bitrate": 96000, "volume": 0.58, "silent_spans": [{"start": 1.0, "end": 3.5}],
    }))
    # And what the app leaves beside a recording from the iPhone or iPad.
    t.origin_sidecar(audio).write_text(json.dumps({"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "attempt": 1}))
    wav = root / "tone.wav"
    with wave.open(str(wav), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(16000)
        w.writeframes(array.array("h", [int(3000 * math.sin(i / 3)) for i in range(8000)]).tobytes())

    # 1. Fast drafts, one per draft engine, while an accurate pass is still due.
    choice.write_text(json.dumps({"fast": "cohere-nano", "accurate": "cohere2"}))
    for n, engine in enumerate(sorted(t.DRAFT_ENGINES - {"cohere"})):
        name = f"2026-11-0{n + 1} 09.00 Calc"
        quiet(t.write_outputs, name, Path(f"{name}.m4a"), spoken, 16.0, out, engine=engine, cls="Calc")
        check(f"{engine} draft engine", take(f"{engine} draft", out / f"{name}.json")["engine"], engine)
    quiet(t.write_outputs, stem, audio, spoken, 16.0, out, engine="cohere", audio=audio,
          cls="Calc", marks=marks, acoustics=t.measure_acoustics(wav), slot=t.load_slot(audio),
          capture=t.load_capture(audio), origin=t.load_origin(audio))
    draft = take("draft", out / f"{stem}.json")
    check("draft status", (draft["status"], draft["ready"]), ("draft", False))

    # 2. The accurate pass's own last step: the draft becomes .fast.json, <name>.json is rewritten.
    raw = [{"speaker": s.speaker, "start": s.start, "end": s.end, "text": s.text,
            "kept_draft": i == 1} for i, s in enumerate(spoken)]
    quiet(t.finish, out / f"{stem}.json", audio, raw, 16.0, "self-test",
          model="CohereLabs/cohere-transcribe-2.0")
    accurate = take("accurate", out / f"{stem}.json")
    kept = take(".fast.json", out / f"{stem}.fast.json")
    check("accurate engine", accurate["engine"], "cohere-asr")
    check("accurate status", (accurate["status"], accurate["ready"]), ("accurate", True))
    check("the accurate file keeps the draft's id", accurate["id"], draft["id"])
    carried = ("course", "meeting", "room", "scheduled_start", "acoustics", "capture", "origin")
    check("the accurate file keeps the timetable slot, the acoustics, and which recording it is",
          [accurate.get(k) for k in carried], [draft[k] for k in carried])
    check(".fast.json is the draft, unchanged", kept, draft)
    check("the course folder's copy is the accurate file",
          json.loads((root / "MAT101" / "Lectures" / f"{stem}.json").read_text()), accurate)

    # 3. Everything optional at once, for the other accurate engines: slides, chapters, marks,
    #    a turn that kept the draft, a turn an alias rewrote, no audio path.
    full = [turn("Instructor", 0.0, "Okay, L'Hôpital and the squeeze theorem, then limits at infinity. The derivative of x squared is 2x.", alias=True),
            turn("Student 1", 400.0, "[unclear] Does it need both bounds?", timed=False, kept_draft=True)]
    pair = ["2026-11-05 09.10 Calc", "2026-11-05 09.11 Calc iPad"]
    import slides
    for name, engine, model in zip(pair, ("qwen3-asr", "cloud-asr"),
                                   ("mlx-community/Qwen3-ASR-1.7B-8bit", "Some Cloud (model-1)")):
        rec = t.PROCESSED / "Calc" / f"{name}.m4a"
        rec.write_bytes(b"x")
        folder = slides.folder_path(rec)
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "week3.pdf").write_bytes(b"%PDF-1.4\n")
        slides.sidecar_path(rec).write_text(json.dumps({
            "files": [{"name": "week3.pdf", "stored": "week3.pdf"}],
        }))
        quiet(t.write_outputs, name, rec, full, 700.0, out, engine=engine, cls="Calc",
              kept=1, quality=t.rate_quality(full, 700.0, 1), model=model, marks=marks,
              markers={0: "▸ Slides: week3.pdf p. 2 · Limits"}, chapters={1: t.hms(full[1].start)},
              audio=rec)
        written_full = take(f"{engine} with everything", out / f"{name}.json")
        check(f"{engine} deck names", written_full.get("deck"), ["week3.pdf"])
    # A lecture whose student comments were left out of turns: all_turns has every word.
    said = full + [turn("Student 2", 420.0, "I used the ratio test instead.")]
    name = "2026-11-07 09.10 Calc Lecture"
    quiet(t.write_outputs, name, Path(f"{name}.m4a"), full, 700.0, out, engine="cohere", cls="Calc", all_turns=said)
    filtered = take("a filtered lecture", out / f"{name}.json")
    check("all_turns has what turns leaves out", (len(filtered["turns"]), len(filtered["all_turns"])), (2, 3))
    check("nothing left out, no all_turns", "all_turns" in draft, False)
    # Two long recordings of one lecture: the second is marked as the alternate.
    quiet(t.pick_alternates, out / f"{pair[1]}.json")
    after = [take(f"alternates, {name}", out / f"{name}.json") for name in pair]
    check("one of two overlapping recordings is the alternate",
          sorted("alternate_of" in d for d in after), [False, True])

    # 4. Accurate pass off: the draft is the finished transcript. No class, no date in the name.
    choice.write_text(json.dumps({"fast": "v2", "accurate": "off"}))
    quiet(t.write_outputs, "notes", Path("notes.m4a"), spoken, 16.0, t.TRANSCRIPTS, engine="parakeet")
    only = take("draft-only", t.TRANSCRIPTS / "notes.json")
    check("draft-only status", (only["status"], only["ready"]), ("draft-only", True))
    check("draft-only has no class or start", (only["class"], only["started_at"], only["kind"]),
          (None, None, "unsorted"))

    # A class in another language says so. An English one, like all of the above, does not.
    check("English says nothing of its language", "language" in only, False)
    with t.languages.spoken("fr"):
        quiet(t.write_outputs, "analyse", Path("analyse.m4a"), [turn("Speaker 1", 0.0, "La limite existe.")], 4.0, t.TRANSCRIPTS, engine="cohere")
    check("the language", take("a French lecture", t.TRANSCRIPTS / "analyse.json").get("language"), "fr")

    # A speaker who got a name in the app, and one whose name finds two people in one voice in the next version.
    two = [t.Turn("Speaker 1", 0.0, 8.0, "We take the limit."), t.Turn("Speaker 2", 8.0, 16.0, "Of which one?")]
    quiet(t.write_outputs, "named", Path("named.m4a"), two, 16.0, t.TRANSCRIPTS, engine="parakeet")
    named = t.TRANSCRIPTS / "named.json"
    first = json.loads(named.read_text())["turns"][0]
    quiet(t.edit_lecture, named, {"do": "name", "turn": 0, "seen": first, "name": "Alex"})
    was = take("a named speaker", named)
    check("the name and Lectern's own label", [(x["speaker"], x.get("label")) for x in was["turns"]], [("Alex", "Speaker 1"), ("Speaker 2", None)])
    quiet(t.write_outputs, "named", Path("named.m4a"), [t.Turn("Speaker 1", 0.0, 16.0, "We take the limit. Of which one?")], 16.0,
          t.TRANSCRIPTS, engine="parakeet", was=was)
    check("a name that fits nobody", [e["name"] for e in take("a name that waits", named).get("unplaced_edits", [])], ["Alex"])

    # A corrected paragraph, and a correction that finds no place in the next version.
    unsure = turn("Speaker 1", 0.0, "Then we take the lopital rule here.")
    unsure.text, unsure.kept_draft, unsure.words[0].guessed = f"[unclear] {unsure.text}", True, True
    quiet(t.write_outputs, "fixed", Path("fixed.m4a"), [unsure], 4.0, t.TRANSCRIPTS, engine="parakeet")
    fixed = t.TRANSCRIPTS / "fixed.json"
    first = json.loads(fixed.read_text())["turns"][0]
    quiet(t.edit_lecture, fixed, {"do": "text", "turn": 0, "seen": first, "text": "Then we take L'Hôpital's rule here."})
    was = take("a corrected paragraph", fixed)
    check("the paragraph and what Lectern heard", [(x["text"], x["was"]["text"]) for x in was["turns"]],
          [("Then we take L'Hôpital's rule here.", "[unclear] Then we take the lopital rule here.")])
    quiet(t.write_outputs, "fixed", Path("fixed.m4a"), [turn("Speaker 1", 0.0, "Nobody said any such thing at all.")], 4.0, t.TRANSCRIPTS,
          engine="parakeet", was=was)
    check("a correction without a place", [e["text"] for e in take("a correction that waits", fixed).get("unplaced_edits", [])],
          ["Then we take L'Hôpital's rule here."])

    # 5. A rewrite, a rename, and a status stamp all set the current schema_version.
    def rename(path: Path, stem: str) -> None:
        path.write_text(json.dumps(t.renamed(json.loads(path.read_text()), path.parent, stem)))

    stale = out / "2026-11-06 10.00 Calc.json"
    stale.write_text(json.dumps({"schema_version": 99, "id": "kept-id", "engine": "cohere", "turns": []}))
    quiet(t.write_outputs, stale.stem, Path(f"{stale.stem}.m4a"), spoken, 16.0, out, engine="cohere", cls="Calc")
    rewritten = take("rewrite over another version", stale)
    check("a rewrite sets the current number and keeps the id",
          (rewritten["schema_version"], rewritten["id"]), (version, "kept-id"))
    rename(stale, stale.stem)
    take("after a rename", stale)
    for label, text in (("a file from before versioning", {"id": "old", "engine": "cohere", "turns": []}),
                        ("a file with another number", {"schema_version": 99, "id": "x", "engine": "cohere", "turns": []})):
        for step in ("status stamp", "rename"):
            path = out / "2026-10-01 09.00 Calc.fast.json"
            path.write_text(json.dumps(text))
            if step == "status stamp":
                quiet(t.stamp_transcript_json, path, "draft")
            else:
                rename(path, "2026-10-01 09.00 Calc")
            check(f"{label} gets the current schema_version through a {step}",
                  json.loads(path.read_text()).get("schema_version"), version)

    # 6. The schema lists every key the pipeline writes, and nothing it never writes.
    #    all_turns has the shape of turns, so its fields count as those of turns.
    def shared(paths: set[str]) -> set[str]:
        return {p.replace("all_turns[].", "turns[].", 1) for p in paths}

    seen = shared(set().union(*(json_paths(d) for d in written.values())))
    listed = shared(schema_paths(schema))
    if seen - listed:
        problems.append(f"written but not in the schema: {', '.join(sorted(seen - listed))}")
    if listed - seen:
        problems.append(f"in the schema but never written here: {', '.join(sorted(listed - seen))}")
    check("the schema's number", schema["properties"]["schema_version"].get("const"), version)
    check("the schema's file name is in its $id", schema.get("$id", "").rsplit("/", 1)[-1],
          schema_path(version).name)
    check("the schema's engines", sorted(schema["properties"]["engine"]["enum"]),
          sorted(t.DRAFT_ENGINES | t.ACCURATE_ENGINES))
    check("the engines the schema takes for the accurate pass",
          sorted(schema["allOf"][0]["if"]["properties"]["engine"]["enum"]), sorted(t.ACCURATE_ENGINES))

    # 7. The guide: its examples match the schema, and it names every key the schema lists.
    section = guide_section()
    examples = re.findall(r"```json\n(.*?)```", section, re.S)
    check("JSON examples in the guide's section", len(examples) >= 2, True)
    checked = 0
    for n, block in enumerate(examples, 1):
        example = json.loads(block)
        if "schema_version" not in example:
            continue  # live-draft.json is a different handoff
        checked += 1
        problems.extend(f"guide example {n}: {e}" for e in schema_errors(example, schema))
        if json_paths(example) - listed:
            problems.append(f"guide example {n} has keys the schema does not list: "
                            f"{', '.join(sorted(json_paths(example) - listed))}")
    check("guide transcript JSON examples", checked >= 2, True)
    unnamed = sorted({p.split(".")[-1] for p in listed
                      if not re.search(rf"`{re.escape(p.split('.')[-1])}(?![A-Za-z0-9_])", section)})
    if unnamed:
        problems.append(f"in the schema but not named in the guide: {', '.join(unnamed)}")
    if schema_path(version).name not in section:
        problems.append(f"the guide does not point to {schema_path(version).name}")

    # 8. The schema says no to broken files, and yes to a field it has never heard of.
    def broken(change) -> list[str]:
        data = copy.deepcopy(accurate)
        change(data)
        return schema_errors(data, schema)

    bad = {
        "no schema_version": lambda d: d.pop("schema_version"),
        "another schema_version": lambda d: d.update(schema_version=version + 1),
        "schema_version as text": lambda d: d.update(schema_version=str(version)),
        "schema_version true": lambda d: d.update(schema_version=True),
        "an unknown engine": lambda d: d.update(engine="whisper"),
        "an accurate file without quality": lambda d: d.pop("quality"),
        "an accurate file with status draft": lambda d: d.update(status="draft", ready=False),
        "ready false on a finished file": lambda d: d.update(ready=False),
        "a start time with a space": lambda d: d.update(started_at="2026-11-04 14:10"),
        "a negative duration": lambda d: d.update(duration=-1),
        "a turn without words": lambda d: d["turns"][0].pop("words"),
        "a word time as text": lambda d: d["turns"][0]["words"][0].update(start="0.0"),
        "a word confidence above 1": lambda d: d["turns"][0]["words"][0].update(confidence=1.5),
        "a meeting that does not exist": lambda d: d.update(meeting="seminar"),
        "acoustics without loudness": lambda d: d["acoustics"].pop("loudness_dbfs"),
        "a rating that does not exist": lambda d: d["quality"].update(rating="great"),
        "turns as an object": lambda d: d.update(turns={}),
    }
    for name, change in bad.items():
        if not broken(change):
            problems.append(f"the schema accepted {name}")
    extra = broken(lambda d: (d.update(added_later=1), d["turns"][0].update(added_later=1)))
    if extra:
        problems.append(f"the schema refused a field it does not list: {extra[0]}")
    return problems


def main() -> int:
    files = [Path(a) for a in sys.argv[1:]]
    if not files:
        return selftest()
    failed = 0
    for path in files:
        ok, line = check_file(path)
        failed += not ok
        print(f"{path}: {line}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

"""Transfer assistant: recognise lecture exports from other transcription apps.

Otter, Descript, Rev, Fireflies, Notta, Trint, Sonix, Happy Scribe, Temi,
MacWhisper, Word / OneNote / Teams, Zoom, Google Meet / Recorder, Grain,
tl;dv, and Fathom all leave a folder or zip of audio plus a transcript
sidecar. This module scans that export, pairs files, and copies them into
the Inbox. Lectern still transcribes the audio. The original text is kept
beside Lectern's transcript for pairing, dates, keywords, and comparison.

The export folder is never rewritten.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile
import zipfile
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

AUDIO_EXTS = {
    ".m4a", ".mp3", ".wav", ".caf", ".aac", ".aiff", ".aif", ".flac", ".ogg",
    ".opus", ".webm", ".mp4", ".mov", ".3gp", ".amr", ".wma", ".mka", ".qta",
}
COMPANION_EXTS = {
    ".docx", ".doc", ".rtf", ".txt", ".md", ".srt", ".vtt", ".sbv", ".json",
}
SKIP_JSON_SUFFIXES = (
    ".marks.json", ".slot.json", ".capture.json", ".draft.json",
    ".lectern-import.json",
)
SKIP_NAMES = {".ds_store", "thumbs.db", "desktop.ini"}

SOURCES = (
    "otter", "descript", "rev", "fireflies", "notta", "trint", "sonix",
    "happy-scribe", "temi", "macwhisper", "word", "onenote", "teams",
    "zoom", "meet", "recorder", "grain", "tldv", "fathom",
)
SOURCE_LABELS = {
    "auto": "Automatic",
    "otter": "Otter.ai",
    "descript": "Descript",
    "rev": "Rev",
    "fireflies": "Fireflies.ai",
    "notta": "Notta",
    "trint": "Trint",
    "sonix": "Sonix",
    "happy-scribe": "Happy Scribe",
    "temi": "Temi",
    "macwhisper": "MacWhisper",
    "word": "Microsoft Word",
    "onenote": "OneNote",
    "teams": "Microsoft Teams",
    "zoom": "Zoom",
    "meet": "Google Meet",
    "recorder": "Google Recorder",
    "grain": "Grain",
    "tldv": "tl;dv",
    "fathom": "Fathom",
}

# Suffixes stripped so "Calc_otter_ai (1)" and "Calc_transcript (1)" share a key.
_SUFFIX = re.compile(
    r"[ _.-]*("
    r"otter[ _.-]*ai|otter|transcript|transcription|captions?|subtitles?|"
    r"closed[ _.-]*captions?|summary|audio(?:[ _.-]*only)?|notes|recording|"
    r"descript|fireflies|notta|trint|sonix|temi|rev|whisper|macwhisper|"
    r"happy[ _.-]*scribe|zoom|meet|teams|grain|tldv|fathom"
    r")$",
    re.I,
)
_DUP = re.compile(r"^(.*?)\s*(\(\d+\))$")
_OTTER_TIME = re.compile(r"\b([A-Z][a-z]{2}) (\d{1,2}), (\d{4}) (\d{1,2}:\d{2}[AP]M)")
_LONG_DATE = re.compile(r"\b([A-Z][a-z]+ \d{1,2}, \d{4})\b")
_ISO_DATE = re.compile(r"\b(20\d{2}-\d{2}-\d{2})(?:[ T](\d{2})[:.](\d{2}))?")
_ZOOM_GMT = re.compile(r"GMT(20\d{2})(\d{2})(\d{2})[-_]?(\d{2})(\d{2})(\d{2})", re.I)
_SRT_TIME = re.compile(
    r"(\d{1,2}):(\d{2}):(\d{2})[,.](\d{1,3})\s*-->\s*(\d{1,2}):(\d{2}):(\d{2})[,.](\d{1,3})"
)
_VTT_TIME = re.compile(
    r"(?:(\d{1,2}):)?(\d{2}):(\d{2})[.](\d{1,3})\s*-->\s*(?:(\d{1,2}):)?(\d{2}):(\d{2})[.](\d{1,3})"
)
_SPEAKER_LINE = re.compile(
    r"^(?:\[)?(?:Speaker\s+\d+|Instructor|Student(?:\s+\d+)?)(?:\])?\s*[:\-–]?\s*",
    re.I,
)

IMPORT_JOB_SUFFIX = ".lectern-import.json"


def source_label(source: str | None) -> str:
    if not source or source == "auto":
        return "Automatic"
    return SOURCE_LABELS.get(source, source)


def split_title(stem: str) -> tuple[str, str]:
    """"Praxis_otter_ai (1)", "Praxis(1)_transcript" -> ("Praxis", "(1)")."""
    core, dup, prev = stem, "", None
    while prev != core:
        prev = core
        core = _SUFFIX.sub("", core)
        m = _DUP.match(core)
        if m:
            core, dup = m.group(1), m.group(2)
        # Zoom: GMT20240925-140000_Recording
        core = re.sub(r"^GMT20\d{12}[ _-]*", "", core, flags=re.I)
        core = re.sub(r"[ _-]*recording$", "", core, flags=re.I)
    title = core.strip(" ._-\t") or stem
    return title, dup


def pair_key(path: Path) -> tuple[str, str]:
    title, dup = split_title(path.stem)
    return title.lower(), dup


def is_audio(path: Path) -> bool:
    return path.suffix.lower() in AUDIO_EXTS


def is_companion(path: Path) -> bool:
    name = path.name.lower()
    if name in SKIP_NAMES or name.startswith("."):
        return False
    if any(name.endswith(suf) for suf in SKIP_JSON_SUFFIXES):
        return False
    if name == "index.json":
        return False
    return path.suffix.lower() in COMPANION_EXTS


# Converted documents. One import reads each of them more than once, and a conversion takes about 70 ms.
_converted: dict[tuple[str, int, int], str] = {}


def doc_text(path: Path) -> str:
    """Plain text of a transcript sidecar."""
    suf = path.suffix.lower()
    if suf in (".docx", ".doc", ".rtf"):
        try:
            st = path.stat()
            key = (str(path), st.st_mtime_ns, st.st_size)
        except OSError:
            key = None
        if key in _converted:
            return _converted[key]
        done = subprocess.run(
            ["textutil", "-convert", "txt", "-stdout", str(path)],
            capture_output=True, text=True,
        )
        if key and done.returncode == 0 and done.stdout.strip():  # a failed one is tried again
            _converted[key] = done.stdout
        return done.stdout
    raw = path.read_text(errors="replace")
    if suf in (".srt", ".vtt", ".sbv"):
        return subtitle_text(raw, suf)
    if suf == ".json":
        return json_transcript_text(raw) or raw
    return raw


def subtitle_text(raw: str, suf: str) -> str:
    lines = []
    for line in raw.splitlines():
        s = line.strip()
        if not s or s.upper() == "WEBVTT" or s.startswith("NOTE") or s.startswith("STYLE"):
            continue
        if s.isdigit() and suf == ".srt":
            continue
        if "-->" in s:
            continue
        if suf == ".sbv" and re.match(r"^\d+:\d{2}:\d{2}", s) and "," in s:
            continue
        if s.startswith("<") and s.endswith(">"):
            continue
        lines.append(re.sub(r"<[^>]+>", "", s))
    return "\n".join(lines)


def json_transcript_text(raw: str) -> str | None:
    try:
        data = json.loads(raw)
    except ValueError:
        return None
    chunks: list[str] = []

    def take(obj) -> None:
        if isinstance(obj, str) and obj.strip():
            chunks.append(obj.strip())
        elif isinstance(obj, dict):
            for key in ("text", "transcript", "sentence", "content", "caption"):
                val = obj.get(key)
                if isinstance(val, str) and val.strip():
                    speaker = obj.get("speaker") or obj.get("speaker_name") or obj.get("name")
                    chunks.append(f"{speaker}: {val.strip()}" if speaker else val.strip())
                    return
            for key in ("sentences", "segments", "utterances", "results", "monologues",
                        "paragraphs", "items", "words"):
                if key in obj:
                    take(obj[key])
                    return
        elif isinstance(obj, list):
            for item in obj:
                take(item)

    take(data)
    text = "\n".join(chunks).strip()
    return text or None


def parse_date(text: str, name: str = "") -> datetime | None:
    blob = f"{name}\n{text[:800]}"
    m = _OTTER_TIME.search(blob)
    if m:
        try:
            return datetime.strptime(" ".join(m.groups()), "%b %d %Y %I:%M%p")
        except ValueError:
            pass
    m = _ZOOM_GMT.search(blob)
    if m:
        y, mo, d, h, mi, s = (int(x) for x in m.groups())
        try:
            return datetime(y, mo, d, h, mi, s)
        except ValueError:
            pass
    m = _ISO_DATE.search(blob)
    if m:
        day, hh, mm = m.group(1), m.group(2), m.group(3)
        try:
            if hh and mm:
                return datetime.strptime(f"{day} {hh}:{mm}", "%Y-%m-%d %H:%M")
            return datetime.strptime(day, "%Y-%m-%d")
        except ValueError:
            pass
    m = _LONG_DATE.search(blob)
    if m:
        try:
            return datetime.strptime(m.group(1), "%B %d, %Y")
        except ValueError:
            pass
    return None


def otter_keywords(text: str) -> list[str] | None:
    m = re.search(r"SUMMARY KEYWORDS\s*\n(.+)", text)
    if not m:
        return None
    return [k.strip() for k in m.group(1).split(",") if len(k.strip()) >= 3]


@dataclass
class CompanionInfo:
    source: str = "auto"
    date: datetime | None = None
    keywords: list[str] | None = None
    transcript: str | None = None
    summary: str | None = None
    files: list[Path] = field(default_factory=list)

    @property
    def otter(self) -> bool:
        return self.source == "otter" or bool(self.keywords)


def read_companions(companions: list[Path], source: str = "auto") -> CompanionInfo:
    info = CompanionInfo(source=source if source != "auto" else detect_source(companions),
                         files=list(companions))
    for p in companions:
        try:
            text = doc_text(p)
        except OSError:
            continue
        if not text.strip():
            continue
        stem = p.stem.lower()
        if "summary" in stem or stem.endswith("notes"):
            info.summary = text
        elif not info.transcript:
            info.transcript = text
        else:
            # Keep the longer body as the transcript; a second file can be a summary.
            if len(text) > len(info.transcript):
                if not info.summary:
                    info.summary = info.transcript
                info.transcript = text
            elif not info.summary:
                info.summary = text
        if not info.date:
            info.date = parse_date(text, p.name)
        keys = otter_keywords(text)
        if keys:
            info.keywords = keys
            if info.source in ("auto", ""):
                info.source = "otter"
    if info.source in ("auto", "") and companions:
        info.source = detect_source(companions)
    return info


def detect_source(paths: list[Path], forced: str = "auto") -> str:
    if forced and forced != "auto":
        return forced
    scores: dict[str, int] = {s: 0 for s in SOURCES}
    names = " ".join(p.name.lower() for p in paths)
    parents = " ".join(p.parent.name.lower() for p in paths)
    blob = names + " " + parents
    if "otter" in blob:
        scores["otter"] += 8
    if "descript" in blob:
        scores["descript"] += 8
    if re.search(r"\brev\b", blob) or "rev.com" in blob:
        scores["rev"] += 6
    if "fireflies" in blob:
        scores["fireflies"] += 8
    if "notta" in blob:
        scores["notta"] += 8
    if "trint" in blob:
        scores["trint"] += 8
    if "sonix" in blob:
        scores["sonix"] += 8
    if "happyscribe" in blob or "happy scribe" in blob or "happy_scribe" in blob:
        scores["happy-scribe"] += 8
    if "temi" in blob:
        scores["temi"] += 8
    if "macwhisper" in blob or "whisper" in blob:
        scores["macwhisper"] += 5
    if "onenote" in blob:
        scores["onenote"] += 8
    if "teams" in blob:
        scores["teams"] += 6
    if "zoom" in blob or "audio_only" in blob or "gmt20" in blob:
        scores["zoom"] += 7
    if "google meet" in blob or "meet recording" in blob:
        scores["meet"] += 7
    if "recorder" in blob:
        scores["recorder"] += 5
    if "grain" in blob:
        scores["grain"] += 8
    if "tl;dv" in blob or "tldv" in blob:
        scores["tldv"] += 8
    if "fathom" in blob:
        scores["fathom"] += 8

    for p in paths:
        if not p.is_file() or is_audio(p):
            continue
        try:
            head = p.read_text(errors="replace")[:1200] if p.suffix.lower() not in (".docx", ".doc", ".rtf") else ""
        except OSError:
            head = ""
        if p.suffix.lower() in (".docx", ".doc", ".rtf"):
            try:
                head = doc_text(p)[:1200]
            except OSError:
                head = ""
        low = head.lower()
        if "otter.ai" in low or "summary keywords" in low or _OTTER_TIME.search(head):
            scores["otter"] += 6
        if "fireflies.ai" in low:
            scores["fireflies"] += 6
        if "transcribed by https://sonix.ai" in low or "sonix" in low:
            scores["sonix"] += 4
        if "happy scribe" in low:
            scores["happy-scribe"] += 5
        if p.suffix.lower() == ".vtt" and ("zoom" in blob or "audio_only" in blob):
            scores["zoom"] += 3
        if p.suffix.lower() == ".sbv":
            scores["meet"] += 4
        if p.suffix.lower() == ".json" and "fireflies" in low:
            scores["fireflies"] += 4
        if p.suffix.lower() in (".docx", ".doc") and "microsoft teams" in low:
            scores["teams"] += 5
        if p.suffix.lower() in (".docx", ".doc") and scores["otter"] == 0:
            scores["word"] += 1

    best = max(scores, key=lambda s: scores[s])
    return best if scores[best] > 0 else "auto"


def _safe_extract(zf: zipfile.ZipFile, dest: Path) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    root = dest.resolve()
    for info in zf.infolist():
        name = info.filename
        if name.startswith("__MACOSX") or Path(name).name.startswith("."):
            continue
        target = (dest / name).resolve()
        if root not in target.parents and target != root:
            continue
        if info.is_dir():
            target.mkdir(parents=True, exist_ok=True)
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        with zf.open(info) as src, open(target, "wb") as out:
            shutil.copyfileobj(src, out)


def collect_files(paths: list[Path], work: Path | None = None) -> tuple[list[Path], list[Path]]:
    """Walk folders and zips. Returns (files, temp dirs to clean)."""
    files: list[Path] = []
    temps: list[Path] = []
    seen: set[Path] = set()
    scanned: set[Path] = set()  # folders already looked through for companions

    def add_file(p: Path) -> None:
        try:
            key = p.resolve()
        except OSError:
            key = p
        if key in seen or not p.is_file():
            return
        if p.name.lower() in SKIP_NAMES or p.name.startswith("."):
            return
        seen.add(key)
        files.append(p)

    def walk(folder: Path) -> None:
        if not folder.is_dir():
            return
        for dirpath, dirnames, filenames in os.walk(folder):
            dirnames[:] = [d for d in dirnames if not d.startswith(".") and d != "__MACOSX"]
            for name in filenames:
                add_file(Path(dirpath) / name)

    for raw in paths:
        p = raw.expanduser()
        if p.is_dir():
            walk(p)
        elif p.is_file() and p.suffix.lower() == ".zip":
            tmp = Path(tempfile.mkdtemp(prefix="lectern-import-", dir=work))
            temps.append(tmp)
            try:
                with zipfile.ZipFile(p) as zf:
                    _safe_extract(zf, tmp)
                walk(tmp)
            except zipfile.BadZipFile:
                add_file(p)
        elif p.is_file():
            add_file(p)
            # A lone audio file still looks for companions beside it.
            if (is_audio(p) or is_companion(p)) and p.parent not in scanned:
                scanned.add(p.parent)
                for sib in p.parent.iterdir():
                    if sib.is_file() and (is_audio(sib) or is_companion(sib)):
                        add_file(sib)
    return files, temps


def _zoomish(folder: Path, members: list[Path]) -> bool:
    names = " ".join(p.name.lower() for p in members)
    return (
        "audio_only" in names
        or "gmt20" in names
        or any(p.suffix.lower() == ".vtt" for p in members) and "recording" in names
        or folder.name.lower().startswith("zoom")
    )


@dataclass
class LectureDraft:
    id: str
    title: str
    date: str | None
    source: str
    audio: str | None
    transcript: str | None
    summary: str | None
    extras: list[str]
    unmatched: bool = False
    skip: bool = False
    text_only: bool = False
    audio_only: bool = False
    note: str = ""

    def as_dict(self) -> dict:
        return {
            "id": self.id,
            "title": self.title,
            "date": self.date,
            "source": self.source,
            "source_label": source_label(self.source),
            "audio": self.audio,
            "transcript": self.transcript,
            "summary": self.summary,
            "extras": self.extras,
            "unmatched": self.unmatched,
            "skip": self.skip,
            "text_only": self.text_only,
            "audio_only": self.audio_only,
            "note": self.note,
        }


def _lecture_from_group(gid: str, title: str, audio: list[Path], docs: list[Path],
                        source: str) -> LectureDraft:
    audio_path = sorted(audio, key=lambda p: (0 if "audio_only" in p.name.lower() else 1, p.name))[0] if audio else None
    transcript = summary = None
    extras: list[Path] = []
    for p in sorted(docs, key=lambda x: x.name.lower()):
        stem = p.stem.lower()
        if "summary" in stem or (stem.endswith("notes") and transcript):
            if summary is None:
                summary = p
            else:
                extras.append(p)
        elif transcript is None:
            transcript = p
        else:
            extras.append(p)
    info = read_companions([p for p in (transcript, summary, *extras) if p], source)
    detected = source if source != "auto" else (info.source if info.source != "auto" else detect_source(
        [p for p in (audio_path, transcript, summary) if p]))
    date = info.date
    if not date and audio_path:
        date = parse_date("", audio_path.name)
    if not date and transcript:
        date = parse_date("", transcript.name)
    text_only = audio_path is None and transcript is not None
    audio_only = audio_path is not None and transcript is None
    unmatched = audio_path is None and transcript is None
    note = ""
    if text_only:
        note = "No audio to re-transcribe. The imported text becomes the lecture."
    elif audio_only:
        note = "Audio only. Lectern will transcribe it as a normal Inbox recording."
    display = title
    if audio_path and (title.lower() in {"audio only", "recording", "audio"} or not title):
        display = audio_path.parent.name if audio_path.parent.name not in (".", "") else audio_path.stem
    return LectureDraft(
        id=gid,
        title=display,
        date=date.strftime("%Y-%m-%d") if date else None,
        source=detected if detected != "auto" else "auto",
        audio=str(audio_path) if audio_path else None,
        transcript=str(transcript) if transcript else None,
        summary=str(summary) if summary else None,
        extras=[str(p) for p in extras],
        unmatched=unmatched,
        text_only=text_only,
        audio_only=audio_only,
        note=note,
    )


def preview(paths: list[Path], source: str = "auto") -> dict:
    files, temps = collect_files(paths)
    try:
        forced = source if source in SOURCES else "auto"
        detected = detect_source(files, forced)
        used: set[Path] = set()
        lectures: list[LectureDraft] = []

        # Zoom-style folders: one recording per subdirectory with generic names.
        by_parent: dict[Path, list[Path]] = {}
        for p in files:
            by_parent.setdefault(p.parent, []).append(p)
        for folder, members in sorted(by_parent.items(), key=lambda kv: str(kv[0])):
            audio = [p for p in members if is_audio(p)]
            docs = [p for p in members if is_companion(p)]
            if audio and docs and _zoomish(folder, members):
                gid = f"folder:{folder.name}|{','.join(sorted(p.name for p in audio + docs))}"
                lectures.append(_lecture_from_group(gid, folder.name, audio, docs, detected))
                used.update(audio)
                used.update(docs)

        groups: dict[tuple[str, str, str], dict[str, list[Path]]] = {}
        for p in files:
            if p in used:
                continue
            if not (is_audio(p) or is_companion(p)):
                continue
            title, dup = split_title(p.stem)
            key = (str(p.parent), title.lower(), dup)
            slot = groups.setdefault(key, {"audio": [], "docs": [], "title": title, "dup": dup})
            if is_audio(p):
                slot["audio"].append(p)
            else:
                slot["docs"].append(p)

        leftovers_audio: list[Path] = []
        leftovers_docs: list[Path] = []
        for (parent, _title, dup), slot in sorted(groups.items(), key=lambda kv: (kv[0][0], kv[0][1], kv[0][2])):
            audio, docs = slot["audio"], slot["docs"]
            title = slot["title"]
            if audio or docs:
                # Pair when the key matched at least one audio or a transcript with a known suffix.
                if audio and docs or (audio and not docs) or (docs and any(
                    _SUFFIX.search(p.stem) or p.suffix.lower() in {".srt", ".vtt", ".sbv", ".docx"}
                    for p in docs
                )):
                    names = ",".join(sorted(p.name for p in audio + docs))
                    gid = f"{title.lower()}|{dup}|{names}"
                    label = f"{title} {dup}".strip()
                    lectures.append(_lecture_from_group(gid, label, audio, docs, detected))
                    used.update(audio)
                    used.update(docs)
                    continue
            leftovers_audio.extend(audio)
            leftovers_docs.extend(docs)

        # Same folder, one leftover audio and one leftover transcript: pair them.
        by_folder_a: dict[Path, list[Path]] = {}
        by_folder_d: dict[Path, list[Path]] = {}
        for p in leftovers_audio:
            by_folder_a.setdefault(p.parent, []).append(p)
        for p in leftovers_docs:
            by_folder_d.setdefault(p.parent, []).append(p)
        for folder in set(by_folder_a) | set(by_folder_d):
            a, d = by_folder_a.get(folder, []), by_folder_d.get(folder, [])
            if len(a) == 1 and len(d) >= 1:
                gid = f"loose:{a[0].name}|{','.join(sorted(p.name for p in d))}"
                lectures.append(_lecture_from_group(gid, split_title(a[0].stem)[0], a, d, detected))
                used.update(a)
                used.update(d)
                leftovers_audio = [p for p in leftovers_audio if p not in a]
                leftovers_docs = [p for p in leftovers_docs if p not in d]

        unmatched = []
        for p in files:
            if p in used:
                continue
            if is_audio(p) or is_companion(p):
                unmatched.append({
                    "path": str(p),
                    "name": p.name,
                    "kind": "audio" if is_audio(p) else "transcript",
                })
            elif p.suffix.lower() not in {".zip"}:
                unmatched.append({"path": str(p), "name": p.name, "kind": "other"})

        lectures.sort(key=lambda lec: (lec.date or "", lec.title.lower(), lec.id))
        return {
            "source": detected,
            "source_label": source_label(detected),
            "forced": forced,
            "lectures": [lec.as_dict() for lec in lectures],
            "unmatched": unmatched,
            "files": [str(p) for p in files],
        }
    finally:
        for tmp in temps:
            shutil.rmtree(tmp, ignore_errors=True)


def apply_pairings(plan: dict, pairings: dict | None) -> dict:
    if not pairings:
        return plan
    rows = {row["id"]: row for row in pairings.get("lectures", []) if "id" in row}
    skip_ids = set(pairings.get("skip", []))
    for lec in plan["lectures"]:
        over = rows.get(lec["id"], {})
        if lec["id"] in skip_ids or over.get("skip"):
            lec["skip"] = True
        if "audio" in over:
            lec["audio"] = over["audio"] or None
        if "transcript" in over:
            lec["transcript"] = over["transcript"] or None
        if "summary" in over:
            lec["summary"] = over["summary"] or None
        # Pairing files from the window may still name a vanished zip temp path; keep the name.
        for key in ("audio", "transcript", "summary"):
            raw = lec.get(key)
            if isinstance(raw, str) and raw and not Path(raw).is_file():
                lec[key] = raw
        if over.get("title"):
            lec["title"] = over["title"]
        lec["text_only"] = not lec.get("audio") and bool(lec.get("transcript"))
        lec["audio_only"] = bool(lec.get("audio")) and not lec.get("transcript")
        if lec["text_only"]:
            lec["note"] = "No audio to re-transcribe. The imported text becomes the lecture."
        elif lec["audio_only"]:
            lec["note"] = "Audio only. Lectern will transcribe it as a normal Inbox recording."
        else:
            lec["note"] = lec.get("note") or ""
    return plan


def unique_dest(folder: Path, name: str) -> Path:
    folder.mkdir(parents=True, exist_ok=True)
    dest = folder / name
    n = 2
    while dest.exists():
        dest = folder / f"{Path(name).stem} ({n}){Path(name).suffix}"
        n += 1
    return dest


def _copy(src: Path, dest_dir: Path) -> Path:
    dest = unique_dest(dest_dir, src.name)
    shutil.copy2(src, dest)
    return dest


def import_to_inbox(paths: list[Path], inbox: Path, source: str = "auto",
                    pairings: dict | None = None) -> dict:
    """Copy recognised lectures into the Inbox. The export folder is left alone."""
    # Preview extracts zips to a temp dir; collect again so copies come from real files.
    files, temps = collect_files(paths)
    try:
        plan = preview(paths, source)
        apply_pairings(plan, pairings)
        inbox.mkdir(parents=True, exist_ok=True)
        landed, skipped = [], []
        copied: dict[str, str] = {}

        def copy_one(path_str: str | None) -> str | None:
            if not path_str:
                return None
            src = Path(path_str)
            if not src.is_file():
                # Zip preview paths vanish after preview(); find by name in this collect.
                matches = [p for p in files if p.name == src.name]
                src = matches[0] if matches else src
            if not src.is_file():
                return None
            key = str(src.resolve())
            if key in copied:
                return copied[key]
            dest = _copy(src, inbox)
            copied[key] = str(dest)
            if dest.suffix.lower() in AUDIO_EXTS:
                dest.with_name(dest.name + ".ready").write_text("")
            return str(dest)

        for lec in plan["lectures"]:
            if lec.get("skip"):
                skipped.append({"title": lec["title"], "why": "skipped"})
                continue
            audio = copy_one(lec.get("audio"))
            transcript = copy_one(lec.get("transcript"))
            summary = copy_one(lec.get("summary"))
            extras = [copy_one(p) for p in lec.get("extras") or []]
            extras = [p for p in extras if p]
            if not audio and not transcript:
                skipped.append({"title": lec["title"], "why": "nothing to import"})
                continue
            row = {
                "title": lec["title"],
                "date": lec.get("date"),
                "source": lec.get("source"),
                "audio": audio,
                "transcript": transcript,
                "summary": summary,
                "text_only": not audio and bool(transcript),
            }
            if row["text_only"]:
                job = inbox / f"{Path(transcript).stem}{IMPORT_JOB_SUFFIX}"
                job.write_text(json.dumps({
                    "title": lec["title"],
                    "date": lec.get("date"),
                    "source": lec.get("source") or source,
                    "transcript": transcript,
                    "summary": summary,
                    "extras": extras,
                }, indent=2) + "\n")
                row["job"] = str(job)
                row["note"] = "No audio to re-transcribe. The imported text becomes the lecture."
            landed.append(row)

        for item in plan.get("unmatched") or []:
            skipped.append({"title": item["name"], "why": f"unmatched {item['kind']}"})
        return {"landed": landed, "skipped": skipped, "source": plan.get("source"),
                "inbox": str(inbox)}
    finally:
        for tmp in temps:
            shutil.rmtree(tmp, ignore_errors=True)


def find_companions(src: Path, extra_dirs: list[Path] | None = None) -> list[Path]:
    key = [s.lower() for s in split_title(src.stem)]
    found: set[Path] = set()
    folders = [src.parent, *(extra_dirs or [])]
    for folder in folders:
        if not folder.is_dir():
            continue
        for p in folder.iterdir():
            if p.is_file() and is_companion(p) and [s.lower() for s in split_title(p.stem)] == key:
                found.add(p)
    return sorted(found)


def sidecar_names(source: str) -> tuple[str, str]:
    if source == "otter":
        return ".otter.txt", ".otter-summary.txt"
    return ".import.txt", ".import-summary.txt"


def write_minimal_docx(path: Path, text: str) -> None:
    """A tiny Word file the self-test can drop in as a transcript."""
    document = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        "<w:body><w:p><w:r><w:t>"
        + (text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;"))
        + "</w:t></w:r></w:p></w:body></w:document>"
    )
    content_types = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/word/document.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        "</Types>"
    )
    rels = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        "</Relationships>"
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("[Content_Types].xml", content_types)
        zf.writestr("_rels/.rels", rels)
        zf.writestr("word/document.xml", document)


def selftest(root: Path | None = None) -> int:
    """Pairing, unmatched files, Otter repeats, DOCX/TXT, SRT/VTT, text-only."""
    problems: list[str] = []

    def check(name: str, got, want) -> None:
        if got != want:
            problems.append(f"{name}: want {want!r}, got {got!r}")

    check("otter audio title", split_title("Calc_otter_ai (1)"), ("Calc", "(1)"))
    check("otter transcript title", split_title("Calc_transcript (1)"), ("Calc", "(1)"))
    check("plain vtt title", split_title("Physics week 3"), ("Physics week 3", ""))

    tmp = Path(tempfile.mkdtemp(prefix="lectern-transfer-")) if root is None else root
    tmp.mkdir(parents=True, exist_ok=True)
    try:
        otter = tmp / "otter"
        otter.mkdir()
        (otter / "Calc_otter_ai.mp3").write_bytes(b"ID3")
        (otter / "Calc_otter_ai (1).mp3").write_bytes(b"ID3")
        write_minimal_docx(otter / "Calc_transcript.docx",
                           "Fri, Sep 25, 2026 11:12AM • 47:08\nWelcome to calculus.")
        write_minimal_docx(otter / "Calc_transcript (1).docx",
                           "Fri, Oct 2, 2026 11:12AM • 47:08\nLimits again.")
        (otter / "Calc_summary.txt").write_text(
            "September 25, 2026\n\nSUMMARY KEYWORDS\nlimit, derivative, squeeze theorem\n")
        (otter / "Calc_summary (1).txt").write_text(
            "October 2, 2026\n\nSUMMARY KEYWORDS\nlimit, continuity\n")
        (otter / "readme.pdf").write_bytes(b"%PDF")
        plan = preview([otter], "auto")
        check("otter detects Otter", plan["source"], "otter")
        titles = sorted(lec["title"] for lec in plan["lectures"])
        check("otter pairs both repeats", titles, ["Calc", "Calc (1)"])
        first = next(lec for lec in plan["lectures"] if lec["title"] == "Calc")
        check("otter date", first["date"], "2026-09-25")
        check("otter audio name", Path(first["audio"]).name, "Calc_otter_ai.mp3")
        check("otter transcript name", Path(first["transcript"]).name, "Calc_transcript.docx")
        check("otter unmatched pdf", any(u["name"] == "readme.pdf" for u in plan["unmatched"]), True)
        comps = find_companions(otter / "Calc_otter_ai (1).mp3")
        check("otter (1) companions",
              sorted(p.name for p in comps),
              ["Calc_summary (1).txt", "Calc_transcript (1).docx"])
        info = read_companions(comps, "otter")
        check("otter keywords", info.keywords, ["limit", "continuity"])

        descript = tmp / "descript"
        descript.mkdir()
        (descript / "Praxis.wav").write_bytes(b"RIFF")
        write_minimal_docx(descript / "Praxis.docx", "Welcome to Praxis studio.")
        (descript / "syllabus.txt").write_text("Week 1 outline")
        dplan = preview([descript], "auto")
        praxis = next(lec for lec in dplan["lectures"] if lec["title"] == "Praxis")
        check("descript pairs wav+docx", Path(praxis["audio"]).name, "Praxis.wav")
        check("descript transcript", Path(praxis["transcript"]).name, "Praxis.docx")
        check("descript unmatched syllabus",
              any(u["name"] == "syllabus.txt" for u in dplan["unmatched"]), True)

        zoom = tmp / "zoom" / "2026-09-25 14.00 Calculus"
        zoom.mkdir(parents=True)
        (zoom / "audio_only.m4a").write_bytes(b"m4a")
        (zoom / "GMT20260925-140000_Recording.transcript.vtt").write_text(
            "WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nThe squeeze theorem needs both bounds.\n")
        zplan = preview([tmp / "zoom"], "auto")
        check("zoom detects Zoom", zplan["source"], "zoom")
        check("zoom one lecture", len(zplan["lectures"]), 1)
        check("zoom audio", Path(zplan["lectures"][0]["audio"]).name, "audio_only.m4a")
        check("zoom vtt", Path(zplan["lectures"][0]["transcript"]).suffix, ".vtt")
        check("zoom date", zplan["lectures"][0]["date"], "2026-09-25")

        text_only = tmp / "word"
        text_only.mkdir()
        write_minimal_docx(text_only / "MATH101 lecture.docx",
                           "Monday notes: related rates and implicit differentiation.")
        tplan = preview([text_only], "word")
        check("text-only lecture", tplan["lectures"][0]["text_only"], True)
        check("text-only has no audio", tplan["lectures"][0]["audio"], None)

        inbox = tmp / "Inbox"
        export_before = sorted(p.name for p in otter.iterdir())
        report = import_to_inbox([otter], inbox, "otter")
        check("import copies two otter lectures", len(report["landed"]), 2)
        check("export folder unchanged", sorted(p.name for p in otter.iterdir()), export_before)
        check("inbox has otter audio", (inbox / "Calc_otter_ai.mp3").is_file(), True)
        check("inbox has (1) transcript", (inbox / "Calc_transcript (1).docx").is_file(), True)

        text_inbox = tmp / "Inbox-text"
        treport = import_to_inbox([text_only], text_inbox, "word")
        check("text-only lands", treport["landed"][0]["text_only"], True)
        check("text-only job written",
              any(p.name.endswith(IMPORT_JOB_SUFFIX) for p in text_inbox.iterdir()), True)

        skipped = preview([otter], "otter")
        apply_pairings(skipped, {"skip": [skipped["lectures"][0]["id"]]})
        check("skip marks a row", skipped["lectures"][0]["skip"], True)
    finally:
        if root is None:
            shutil.rmtree(tmp, ignore_errors=True)

    if problems:
        print("FAILED: " + "; ".join(problems))
        return 1
    print("OK")
    return 0


if __name__ == "__main__":
    import sys
    if "--selftest" in sys.argv:
        raise SystemExit(selftest())
    src = sys.argv[2] if len(sys.argv) > 2 and sys.argv[1] == "--from" else "auto"
    args = [a for a in sys.argv[1:] if a not in ("--from", src) and not a.startswith("--")]
    print(json.dumps(preview([Path(a) for a in args], src), indent=2))

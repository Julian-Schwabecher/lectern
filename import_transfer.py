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

import bisect
import codecs
import csv
import errno
import functools
import html
import io
import json
import os
import re
import shutil
import stat
import subprocess
import tempfile
import unicodedata
import zipfile
import zlib
from collections import Counter
from dataclasses import asdict, dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path

import sys
sys.dont_write_bytecode = True  # a compiled copy beside it would break the Mac app's signature
import osdep

AUDIO_EXTS = {
    ".m4a", ".mp3", ".wav", ".caf", ".aac", ".aiff", ".aif", ".flac", ".ogg",
    ".opus", ".webm", ".mp4", ".mov", ".3gp", ".amr", ".wma", ".mka", ".qta",
}
COMPANION_EXTS = {
    ".docx", ".doc", ".rtf", ".txt", ".md", ".srt", ".vtt", ".sbv", ".json", ".csv",
}
SKIP_JSON_SUFFIXES = (
    ".marks.json", ".slot.json", ".capture.json", ".draft.json", ".slides.json",
    ".origin.json", ".lectern-import.json",
)
SKIP_NAMES = {".ds_store", "thumbs.db", "desktop.ini", "recording.conf", "playback.m3u", "zoomver.tag"}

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

IMPORT_JOB_SUFFIX = ".lectern-import.json"


def source_label(source: str | None) -> str:
    if not source or source == "auto":
        return "Automatic"
    return SOURCE_LABELS.get(source, source)


# ---------------------------------------------------------------- what an export's text says
#
# Every app writes who spoke and when in its own way, and most can be told apart by how the lines are
# built. Where that is not certain, a line stays a line of words: nothing said is left out, and no
# name and no time is made up.


@dataclass
class Said:
    """One thing that was said: a subtitle, or a paragraph. None where the file does not tell."""
    text: str
    speaker: str | None = None
    start: float | None = None
    end: float | None = None


@dataclass
class Words:
    """What a transcript file holds."""
    text: str                                      # as it is kept beside the lecture
    said: list[Said] = field(default_factory=list)
    kind: str = ""                                 # "chat" or "summary" when the text itself shows that
    clock: float | None = None                     # its times were times of day: when the first one was
    problem: str = ""                              # why there are none, when the file could not be read

    @property
    def timed(self) -> bool:
        return any(s.start is not None for s in self.said)


UNKNOWN = "Unknown Speaker"  # someone the app could not name, among others it could


def decode(raw: bytes) -> str:
    """The text of a file in whatever encoding it was saved. Most are UTF-8 or say what they are; Notepad
    and older tools write UTF-16, or one byte for each letter as Windows or old Macs had them."""
    text = None
    for mark, name in ((codecs.BOM_UTF8, "utf-8"), (codecs.BOM_UTF32_LE, "utf-32-le"), (codecs.BOM_UTF32_BE, "utf-32-be"),
                       (codecs.BOM_UTF16_LE, "utf-16-le"), (codecs.BOM_UTF16_BE, "utf-16-be")):
        if raw.startswith(mark):
            text = raw[len(mark):].decode(name, errors="replace")
            break
    head = raw[:4000]
    if text is None and head.count(0) > len(head) / 4:  # UTF-16 without its mark: every other byte of plain letters is 0
        text = raw.decode("utf-16-be" if head[::2].count(0) > head[1::2].count(0) else "utf-16-le", errors="replace")
    if text is None:
        text = raw.decode("utf-8", errors="replace")
        # A damaged spot in a UTF-8 file costs that spot, not every accent in it.
        if "\ufffd" in text and sum(c > "\x7f" for c in text) <= 2 * text.count("\ufffd"):
            for name, only_there in (("cp932", "[ぁ-んァ-ヶ]"), ("gb18030", "[，。]")):  # Windows in Japan and in China
                try:
                    asian = raw.decode(name)
                except UnicodeDecodeError:
                    continue
                if len(re.findall(only_there, asian)) > len(asian) / 50 and len(re.findall("[぀-ヿ一-鿿，。、]", asian)) > len("".join(asian.split())) / 3:
                    return asian.replace("\r\n", "\n").replace("\r", "\n")
            inside = re.findall(rb"(?<=[A-Za-z])[\x80-\xff](?=[A-Za-z])", raw)
            mac = sum(b in b"\x8e\x8a\x9a\x9f\xd5\x8f\x9d\x8d\x90" for b in inside)  # é ä ö ü ’ è ù ç ê on an old Mac
            try:
                text = raw.decode("mac_roman" if mac > len(inside) / 2 else "cp1252")
            except UnicodeDecodeError:
                text = raw.decode("mac_roman")
    return text.replace("\r\n", "\n").replace("\r", "\n")


# "00:00:03,000 --> 00:00:06,000" with anything after it, in VTT without hours, and YouTube's
# "0:00:01.000,0:00:03.000". "10:30 --> 11:00" can be a line of text.
_CUE_TIME = r"-?\d{1,3}:\d{1,2}:\d{1,2}(?:[.,]\d{1,3})?|\d{1,3}:\d{1,2}[.,]\d{1,3}"
_CUE = re.compile(rf"^\s*({_CUE_TIME})\s*-{{1,2}}>\s*({_CUE_TIME})(?:\s.*)?$")
_SBV_CUE = re.compile(r"^\s*(\d+:\d{2}:\d{2}\.\d{3}),(\d+:\d{2}:\d{2}\.\d{3})\s*$")
_VOICE = re.compile(r"<v(?:\.[^\s>]*)?(?:\s+|(?=speaker|>))([^>]*)>", re.I)  # not "<vector>", in a lecture about C++
_WORD_TIME = re.compile(r"<(?:\d+:)?\d{1,2}:\d{2}[.,]\d{3}>")
_TAG = re.compile(r"</?(?:v|c|i|b|u|s|em|strong|font|span|ruby|rt|lang|p)(?:[.\s][^<>]*)?/?>|\{\\[^{}]*\}", re.I)
_CUE_NOTE = re.compile(r"^(?:NOTE(?:\s|$)|STYLE\s*$|REGION\s*$)")
_BY_MACHINE = re.compile(r"^\[[^\]]*[.。][^\]]*\]$")  # Panopto: "[Auto-generated transcript. Edits may …]"
_AN_ID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f-]{20,}(?:@.*)?", re.I)  # Teams, for a person it only knows by number


def seconds(clock: str) -> float:
    """"1:02:03.5" -> 3723.5"""
    total = 0.0
    for part in clock.lstrip("-").replace(",", ".").split(":"):
        total = total * 60 + float(part)
    return 0.0 if clock.startswith("-") else round(total, 3)  # subtitles that were moved can start before the sound


def _cue_seconds(clock: str, loose: bool) -> float:
    """Until 2023 Teams wrote 0:14:34.20 for 14 minutes and 34.020 seconds: nothing filled up with zeros."""
    whole, dot, part = clock.replace(",", ".").partition(".")
    return seconds(f"{whole}.{part.zfill(3)}" if loose and dot else clock)


def _plain(text: str) -> str:
    """A line without tags, entities and marks that are not seen. "x < 3" is not a tag."""
    if "<" in text or "[" in text or "{" in text:   # nearly all lines have none, and there are many
        text = _TAG.sub("", _WORD_TIME.sub("", re.sub(r"\[br\]|<br\s*/?>", " ", text, flags=re.I)))
    if "&" in text:
        text = re.sub(r"&(?:#\d+|#x[0-9a-f]+|[a-z]\w+);", lambda m: html.unescape(m.group()), text, flags=re.I)
    if "[" in text:
        text = re.sub(r"\[(?:BLANK_AUDIO|SPEAKER_TURN)\]", "", text)
    return " ".join(re.sub("[\u200b\u200e\u200f\u2060\ufeff]", "", text).split())


def is_subtitles(raw: str) -> bool:
    """SRT, WebVTT or SBV, whatever the file is called: Panopto writes SRT into a .txt."""
    lines = [line for line in raw[:5000].splitlines() if line.strip()][:60]
    return bool(lines) and (lines[0].lstrip().startswith("WEBVTT") or any(_CUE.match(x) or _SBV_CUE.match(x) for x in lines[:3]))


def subtitle_said(raw: str) -> list[Said]:
    """The cues of an SRT, WebVTT or SBV file. What stands between two time lines was said, apart from
    the next cue's own number or id, and a VTT file's notes and styles. A number can be said too."""
    lines = raw.splitlines()
    vtt = bool(lines) and lines[0].lstrip().startswith("WEBVTT")
    cue = _CUE if any(_CUE.match(line) for line in lines) else _SBV_CUE
    times = [(i, m) for i, m in ((i, cue.match(line)) for i, line in enumerate(lines)) if m]
    loose = any(re.search(r":\d(?:[:.,]|$)", m[1]) for _, m in times)
    cues: list[tuple[float, float, list[str]]] = []
    for (i, m), (following, _) in zip(times, [*times[1:], (len(lines), None)]):
        body = lines[i + 1:following]
        if following < len(lines) and body and body[-1].strip():
            alone = len(body) > 1 and not body[-2].strip()
            number = body[-1].strip().isdigit() and (len(body) > 1 or int(body[0]) == len(cues) + 2)
            if number or (vtt and alone):
                body = body[:-1]
        if vtt:  # the first block is the cue's own text, whatever it starts with
            blocks: list[list[str]] = [[]]
            for line in body:
                blocks[-1].append(line) if line else blocks.append([])
            body = [line for n, block in enumerate(blocks) for line in block if n == 0 or not _CUE_NOTE.match(block[0])]
        cues.append((_cue_seconds(m[1], loose), _cue_seconds(m[2], loose), [line for line in body if line.strip() and not (vtt and line.startswith("WEBVTT"))]))
    if cues and len(cues[0][2]) > 1 and _BY_MACHINE.match(cues[0][2][0].strip()):
        cues[0] = (*cues[0][:2], cues[0][2][1:])
    # Two people at once can stand in the wrong order. Where all that follows is a long way back, the next recording
    # in the same file begins. One time that does not fit is a mistake in that time.
    ahead, moved = 0.0, []
    for i, (start, end, body) in enumerate(cues):
        start, end = start + ahead, end + ahead
        if moved and start < moved[-1][0] - 60:
            last, coming = moved[-1][0], [c[0] + ahead for c in cues[i + 1:i + 3]]
            if len(moved) > 1 and start > moved[-2][0]:  # the one before was too late
                moved[-1] = (moved[-2][0], start, moved[-1][2])
            elif coming and all(t < last - 60 for t in coming):
                began, ahead = ahead, max(c[1] for c in moved)
                start, end = start - began + ahead, end - began + ahead
            else:
                start, end = last, last + min(max(end - start, 0), 10)
        moved.append((start, end, body))
    cues = _said_once(sorted(moved, key=lambda c: c[0]))
    # The Word files Teams used to write have the speaker's name on a line above the words.
    heads = Counter(" ".join(body[0].split()) for _, _, body in cues if len(body) > 1)
    heads = Counter({name: n for name, n in heads.items() if _is_person(name) or _name_like(name)})
    above = sum(heads.values()) >= 0.8 * len(cues) and sum(n for name, n in heads.items() if n > 1 or _is_person(name)) >= 0.5 * len(cues)
    said: list[Said] = []
    ids: dict[str, str] = {}
    for start, end, body in cues:
        first = None
        if above and len(body) > 1 and " ".join(body[0].split()) in heads:
            first, body = " ".join(body[0].split()), body[1:]
        parts = _VOICE.split("\n".join(body))
        for n in range(0, len(parts), 2):
            voice = _plain(parts[n - 1]).strip("/ ") if n else first
            if voice is not None:
                voice = ids.setdefault(voice, f"Speaker {len(ids) + 1}") if _AN_ID.fullmatch(voice) else _who(voice)
            text = " ".join(filter(None, (_plain(line) for line in parts[n].split("\n"))))
            if text.startswith("{") and '"spokenText"' in text:  # what Microsoft gives to scripts
                try:
                    inside = json.loads(text)
                    text, voice = _plain(inside["spokenText"]), _who(str(inside.get("speakerName") or ""))
                except (ValueError, KeyError, TypeError):
                    pass
            if voice and text.startswith(f"//{voice}:"):  # noScribe, for someone who talks at the same time
                text = text[len(voice) + 3:].strip(" /")
            if text:
                said.append(Said(text, voice, start, max(start, end)))
    # YouTube's captions stay on the screen until the one after the next: that is not how long they were said.
    for a, b in zip(said, said[1:]):
        if a.speaker == b.speaker and a.start < b.start < a.end:
            a.end = b.start
    return said


def _said_once(cues: list[tuple[float, float, list[str]]]) -> list[tuple[float, float, list[str]]]:
    """Captions that scroll show each line again above the next one, and Whisper can write a line once for
    each of its words. Only a file that surely does is thinned out: a thing can be said twice."""
    plain = [[line for line in (_plain(line) for line in _VOICE.sub("", "\n".join(body)).split("\n")) if line] for _, _, body in cues]
    word_times = sum(bool(_WORD_TIME.search("\n".join(body))) for _, _, body in cues)
    bridges = sum(end - start <= 0.02 and bool(now) and now == before[-len(now):]
                  for (start, end, _), now, before in zip(cues[1:], plain[1:], plain))
    marked = sum("<u>" in "\n".join(body) for _, _, body in cues)
    if word_times < 3 and not (bridges >= 2 and bridges >= len(cues) / 5):
        if marked < 3:
            return cues
        out: list[tuple[float, float, list[str]]] = []
        for k, (start, end, body) in enumerate(cues):
            if k and plain[k] == plain[k - 1] and start - cues[k - 1][1] <= 0.05:
                out[-1] = (out[-1][0], end, out[-1][2])
            else:
                out.append((start, end, body))
        return out
    out, before = [], []
    for (start, end, _), now in zip(cues, plain):
        again = next((n for n in range(min(len(now), len(before)), 0, -1) if now[:n] == before[-n:]), 0)
        out.append((start, end, now[again:]))
        before = now or before
    return out


# Who speaks. "Speaker 1" is one anywhere. Any other name counts only where the labels of a file are surely its
# speakers: in lecture notes "Newton: F = ma" and "Theorem 3: …" are not two people.
_NUMBERED = re.compile(
    r"(?:unknown |unidentified |unnamed )(?:speaker|participant)|S\d\d|"
    r"(?:(?:unknown |unidentified |unnamed )?(?:speaker|participant)|instructor|professor|lecturer|teacher|student|host|guest|moderator|"
    r"interviewer|interviewee|questioner)(?:[ _#-]*(?:speaker_)?\d{1,3}|[ _#-]+(?:[A-Z]|\?))", re.I)
_ROLE = re.compile(r"unknown|speaker|participant|instructor|professor|lecturer|teacher|student|host|guest|moderator|interviewer|interviewee|questioner|audience", re.I)
_ONCE = {"audience", "host", "guest", "student", "participant"}  # "Audience: who do you write for?" is one sentence of a talk
_NOT_A_NAME = re.compile(
    r"(?:agenda|answers?|appendix|assignments?|attendees|break|case|chapter|class|conclusion|cor(?:ollary)?|course|date|day|def(?:inition)?s?|"
    r"duration|e\.?g\.?|eq(?:uation)?s?|ex|exam|examples?|exercises?|fig(?:ure)?|find|given|goals?|hints?|homework|https?|i\.?e\.?|important|input|intro|"
    r"introduction|key ?(?:words?|points?|ideas?)|known|lab|law|lectures?|lemma|length|location|lunch|(?:main|big) (?:points?|ideas?)|meeting|midterm|module|"
    r"(?:mon|tues|wednes|thurs|fri|satur|sun)day|next(?: (?:time|week|lecture|class))?|notes?|now|objectives?|office hours?|okay|outline|output|overview|page|part|"
    r"participants|pf|problems?|proof|prop(?:osition)?|questions?|quiz|reading|recall|recorded|recording|remarks?|remember|results?|room|rule|second|section|"
    r"slides?|so|sol(?:ution)?s?|source|steps?|summary|table|th(?:eore)?m|third|first|(?:last |next )?time|tips?|title|today|to ?do|tomorrow|topics?|transcript|"
    r"tutorial|unit|warning|(?:last |this )?week|yesterday|a|q|the|this|that|then|here|where|at|from|until|music|applause|laughter|inaudible|crosstalk|silence|noise)"
    r"(?: ?#?\d+(?:\.\d+)*[a-z]?| (?:[A-Z]|[IVX]+|one|two|three|four|five))?", re.I)
_A_SENTENCE = re.compile(r"(?:the|this|that|then|here|there|where|if|when|what|how|why|because|but|and)\s", re.I)
_PARTICLE = {"al", "and", "bin", "da", "de", "del", "della", "den", "der", "di", "do", "dos", "du", "el", "ibn", "la", "le", "of",
             "ten", "ter", "the", "van", "von", "y", "zu"}
_NAME = r"[^\W\d_][^\n:：\[\]|<>*]{0,58}?"
_ANY_NAME = r"(?:[^\W\d_][^\n:：<>*]{0,58}?|\+?\d[\d ()*-]{6,20}\d)"  # "Jane Doe [TA]", "Jane | Room 4", and who joined by phone
_LABEL = re.compile(rf"^(?:>>\s*|[-–*•]\s+|\d{{1,3}}[.)]\s+)?(?:(?:\[\[?(?P<b>{_NAME})\]\]?|\((?P<p>{_NAME})\))\s*[:：]?\s*|"
                    rf"(?P<n>{_ANY_NAME})\s*(?::(?:\s+|$|(?P<tight>(?=[^\s:/\\])))|：\s*))(?P<r>.*)$")
_T = r"(?:\d{1,3}:)?\d{1,2}:\d{2}(?:[.,]\d{1,3})?(?!\s*(?:[AP]\.?M|[ap]\.?m(?! [Ii]\b))\b)"  # "10:02 AM" is no time in a recording, and "10:02 Am I" is one
_TO = rf"(?:\s*(?:-{{1,2}}>|[-–—])\s*(?P<e>{_T}))?"
# How apps write from when a paragraph is, with its speaker or without: how, and whether a line that looks
# like it can be taken for that at once ("sure"), because no sentence does.
_TIMED = tuple((re.compile(f"^{how}$"), sure) for how, sure in (
    (rf"(?P<n>\S[^\n]{{0,80}}?)(?:\s{{2,}}|\s*\t\s*)(?P<t>{_T})", True),              # Jane Doe  0:03
    (rf"\[(?P<n>[^\n]{{1,120}})\]\s*[\[(]?(?P<t>{_T}){_TO}[\])]?", True),              # [Jane Doe] 14:02:11, [Speaker 1] (0:00 - 0:05)
    (rf"[\[(](?P<t>{_T}){_TO}[\])]\s*[-–—:]?\s*(?P<r>.*)", True),                     # [00:03] Jane Doe: …
    (rf"(?P<n>{_NAME})\s*:?\s*[\[(](?P<t>{_T}){_TO}[\])]\s*:?\s*(?P<r>.*)", False),   # Jane Doe (00:03): …
    (rf"(?P<n>{_NAME})\s*:(?!\d)\s*(?P<t>{_T})(?:\s+(?P<r>.*))?", False),             # Jane Doe: 0:03 …
    (rf"(?P<t>{_T}){_TO}", False),                                                    # 0:03
    (rf"(?P<n>{_NAME})(?:,|\s[-–—|·])?\s(?P<t>{_T})", False),                         # Jane Doe 0:03
    (rf"(?P<n>{_NAME})(?:,|\s[-–—|·])?\s(?P<t>\d{{1,2}}:\d{{2}}:\d{{2}}(?:[.,]\d{{1,3}})?)\s+(?P<r>.+)", False),   # Jane Doe 00:00:03 …
    (rf"(?P<t>{_T}){_TO}\s*(?:[-–—|]\s*|\s)(?P<r>.+)", False),                        # 0:03 - Jane Doe
))
_ONLY_TIME = re.compile(rf"^(?P<b>[\[(])?(?P<t>{_T})(?(b)[\])]:?)$")
_HAS_TIME = re.compile(rf"\s[\[(]?{_T}[\])]?$|^[\[(]?{_T}(?!\d)")
_TIME_INSIDE = re.compile(r"\s*\[(\d{1,2}:\d{2}:\d{2}(?:\.\d{1,3})?)\]\s*")
# Lines the apps add at either end. Said in the middle, "generated by the changing flux" is part of a lecture.
_AN_APP = (r"(?:https?://\S+|(?:www\.)?[\w-]+\.(?:ai|com|io|app|net|org|fm|tv)\b|otter|descript|rev|fireflies|notta|trint|sonix|happy ?scribe|temi|\w*whisper\w*|"
           r"microsoft|google|gemini|zoom|teams|grain|tl;?dv|fathom|turboscribe|riverside|tactiq|atrain|noscribe|assemblyai|deepgram)\b.{0,90}")
_NOT_SAID = re.compile(
    rf"^\(?(?:(?:transcribed|exported|created|generated|recorded|powered) (?:by|with|using|from) (?:the )?{_AN_APP}|"
    r"this file is longer than \d+ minutes\..*|(?:meeting|transcription) ended (?:at|after) .{0,60}|"
    r"this (?:editable )?transcript was (?:computer generated|exported) .*|transcript by \S+|view recording - .*)$", re.I)
_STARTED = re.compile(r"^(?:(?P<who>.{1,80}?) )?(?:started|stopped) transcription$", re.I)  # Teams
_STOPPED = re.compile(r"^(?P<who>.{1,80}?) (?:\S+ ){0,6}(?:transcri|transkri|trascri)\w*$", re.I)  # and in other languages
_NOT_SAID_PART = re.compile(r"(?:ACTION ITEM|SCREEN SHARING|HIGHLIGHT|BOOKMARK): .*? - WATCH: https?://\S+\s*")  # Fathom
_TALK_BEGINS = re.compile(r"^[\W_]*(?:full )?(?:transcript|transkript|transcripción|transcription|trascrizione|transcrição)[\s:*#=–—-]*$", re.I)
_LISTED = re.compile(r"^(?:meeting )?(?:participants|attendees|speakers)\s*:?\s*(.*)$", re.I)


def _is_person(name: str) -> bool:
    """Who speaks, by what they do there: "Speaker 2", "Host"."""
    return bool(_NUMBERED.fullmatch(name) or _ROLE.fullmatch(name))


def _who(name: str) -> str:
    """A speaker's name as it is shown."""
    name = re.sub(r"^@(\d+)$", r"Speaker \1", " ".join(name.split()))  # Teams, for a voice it does not know
    if re.fullmatch(r"(?:unknown(?: speaker)?|(?:speaker|participant)?[ _]*\?+)?", name, re.I):
        return UNKNOWN
    return name[:1].upper() + name[1:] if _is_person(name) else name


def _name_like(name: str) -> bool:
    words = name.split()
    return (0 < len(words) <= 6 and not _NOT_A_NAME.fullmatch(name) and not _A_SENTENCE.match(name)
            and not re.search(r"[!?;=…]|(?<![A-Z])(?<!\b[JSD]r)\.$", name)
            and all(not w[0].islower() or w.lower() in _PARTICLE for w in words))


def _people(found: list[str], of: int, listed: set[str] = frozenset(), sure: bool = False) -> set[str]:
    """Which of the labels in front of lines are people. `of`: how many lines or paragraphs there are. `sure`: the
    file is surely a transcript. In any other text some of the names have to come back."""
    surely = {name for name in {*found} if _NUMBERED.fullmatch(name) or name.lower() in listed
              or sure and _ROLE.fullmatch(name) and name.lower() != "unknown"}
    if len(surely) == 1 and not any(n > 1 and _name_like(name) for name, n in Counter(found).items()):
        surely -= {name for name in surely if name.lower() in _ONCE - listed and not name.isupper() and found.count(name) == 1}
    if sure:  # captions that name a speaker only at a change: the lecturer comes back after each question
        first, roles = next(filter(_name_like, found), None), {*surely}
        for name in filter(_name_like, dict.fromkeys(found)):
            between = roles & {*found[found.index(name):len(found) - found[::-1].index(name)]}
            if between and (name.isupper() if any(role.isupper() for role in between) else name == first):
                surely.add(name)  # "Option A:" can come twice as well, and is nobody
    count = Counter(name for name in found if name in surely or not _NOT_A_NAME.fullmatch(name) and name.lower() != "unknown")
    labels, of = sum(count.values()), max(of, len(found), 1)
    if sure or sum(n for name, n in count.items() if n > 1 or name in surely) >= labels / 2:
        if labels > 1 and labels >= 0.8 * of:  # nearly every line has one: they are names, however they are written
            surely |= {*count}
        like = {name: n for name, n in count.items() if _name_like(name) or n > 2}
        share = sum(like.values()) / of
        surely |= {name for name, n in like.items() if share >= 0.4 or (share >= 0.15 and n >= 3)}
    return surely | {name for name in {*found} if surely and name.lower() == "unknown"}


def _in_order(times: list[float]) -> set[int]:
    """The places of the longest run of times that never goes back. A time of day in a sentence is not in it."""
    ends: list[float] = []   # of the best run of each length: its last time, and where that is
    at: list[int] = []
    before: list[int] = []
    for i, t in enumerate(times):
        n = bisect.bisect_right(ends, t)
        before.append(at[n - 1] if n else -1)
        ends[n:n + 1], at[n:n + 1] = [t], [i]
    kept, i = set(), at[-1] if at else -1
    while i >= 0:
        kept.add(i)
        i = before[i]
    return kept


def _clock(times: list[str]) -> list[float]:
    """The times of a file's lines, in seconds. A clock goes on after midnight, and where the transcripts
    of two recordings stand one after the other, the second begins where the first ends."""
    raw, out, add = [seconds(t) for t in times], [], 0.0
    for i, t in enumerate(raw):
        if out and t < raw[i - 1]:
            ahead, behind = raw[i:i + 5], raw[max(i - 3, 0):i]
            if raw[0] >= 3600 and t < raw[i - 1] - 43200:
                add += 86400
            elif len(ahead) > 3 and len(behind) > 2 and ahead == sorted(ahead) and behind == sorted(behind) and ahead[-1] < behind[0]:
                add = out[-1]
        out.append(t + add)
    return out


def _timed_lines(lines: list[str], listed: set[str]) -> tuple[dict[int, Said], float]:
    """Line number -> who speaks from when, and the words on that same line; and the time of day of the
    first. A file writes its times in one way: of the ways that fit, the one that fits most lines."""
    full = [i for i, line in enumerate(lines) if line]
    with_time = [i for i in full if re.search(r"\d:\d\d", lines[i])]
    under, over = dict(zip(full, full[1:])), dict(zip(full[1:], full))
    best: dict[int, Said] = {}
    most, clock = 0, 0.0

    def known(names: list[str]) -> float:
        """The share of them that are surely people: "Speaker 2", or one that comes back."""
        count = Counter(name for name in names if not _NOT_A_NAME.fullmatch(name))
        return sum(_is_person(n) or n.lower() in listed or count[n] > 1 for n in names) / max(len(names), 1)

    for how, sure in _TIMED:
        found = {i: m.groupdict() for i, m in ((i, how.match(lines[i])) for i in with_time) if m}
        again = Counter(g.get("n") for g in found.values())
        if sure:
            found = {i: g for i, g in found.items() if "n" not in g or lines[i][0] == "["
                     or not (_NOT_A_NAME.fullmatch(g["n"]) or re.search(r"[?!,;:]$", g["n"]) or g["n"].endswith(".") and not _name_like(g["n"]))}
        else:
            found = {i: g for i, g in found.items() if "n" not in g or _is_person(g["n"]) or _name_like(g["n"])
                     or (again[g["n"]] > 1 and len(g["n"].split()) <= 4 and not _NOT_A_NAME.fullmatch(g["n"]))}
        if "n" not in how.groupindex and "r" not in how.groupindex:  # the line under a time is words, also when it is "2:30"
            found = {i: g for i, g in found.items() if i - 1 not in found}
        at = _clock([g["t"] for g in found.values()])
        kept = _in_order(at)
        if not found or len(kept) < 0.8 * len(found):
            continue
        # Some write the time of day. The first line is then where the lecture starts.
        first = min(kept)
        zero = at[first] if at[first] >= 3600 and re.match(r"\d\d:\d\d:\d\d", [*found.values()][first]["t"]) else 0.0
        rows = {i: Said(g.get("r") or "", g.get("n"), round(at[k] - zero, 3), at[k] - zero + seconds(g["e"]) - seconds(g["t"]) if g.get("e") else None)
                for k, (i, g) in enumerate(found.items()) if k in kept}
        nameless = {i for i, r in rows.items() if not r.speaker}
        # "0:03 - Jane Doe", with what she says on the next line.
        bare = {i: rows[i].text for i in nameless if i in under and under[i] not in rows
                and (_is_person(rows[i].text) or _name_like(rows[i].text))}
        if len(bare) >= 0.7 * len(rows) and known([*bare.values()]) >= 0.5:
            for i, name in bare.items():
                rows[i].speaker, rows[i].text = name, ""
        # Words have to follow. In a timetable the next line is the next time.
        if sum(bool(r.text) or (i in under and under[i] not in rows) for i, r in rows.items()) < 0.7 * len(rows):
            continue
        names = [r.speaker for r in rows.values() if r.speaker]
        if len(rows) == 1 and not known(names) and not (sure and full[0] in rows):
            continue
        if not sure and names and known(names) < 0.5:
            continue
        exact = all(g["t"].count(":") == 2 for g in found.values())
        if not sure and not names and any(r.text for r in rows.values()) and ((len(rows) < 3 and not exact) or len(rows) < 0.6 * len(full)):
            continue
        if len(rows) <= most:
            continue
        best, most, clock = rows, len(rows), zero
        if sure:  # a line with a time that can't be right still says who goes on
            best.update({i: Said(g.get("r") or "", g.get("n")) for i, g in found.items() if i not in rows})
        # "Jane Doe", "0:03" and the words, each on a line of its own.
        above = {i: lines[over[i]] for i in nameless if not rows[i].text and over.get(i) == i - 1
                 and (_is_person(lines[i - 1]) or _name_like(lines[i - 1]))}
        if len(above) >= 0.7 * len(rows) and known([*above.values()]) >= 0.5:
            for i, name in above.items():
                best[i - 1] = Said("", name, rows[i].start, rows[i].end)
                best[i] = Said("", name, rows[i].start, rows[i].end)
    # A time with no name among lines that have one: with Rev the same person goes on, "(02:29)", and Word
    # and OneNote did not know who it was, "00:03:03".
    if any(r.speaker for r in best.values()):
        at_rows = sorted(best)
        for i in with_time:
            m = _ONLY_TIME.match(lines[i]) if i not in best else None
            if m and (m["b"] or i - 1 not in best or best[i - 1].text):
                n, t = bisect.bisect(at_rows, i), seconds(m["t"]) - clock
                low = next((best[k].start for k in reversed(at_rows[:n]) if best[k].start is not None), None)
                high = next((best[k].start for k in at_rows[n:] if best[k].start is not None), float("inf"))
                if low is not None and low <= t <= high:
                    best[i] = Said("", None if m["b"] else UNKNOWN, t)
    return dict(sorted(best.items())), clock


def _label(text: str, known: set[str] = frozenset()) -> tuple[str, str] | None:
    """"Jane Doe: Welcome." -> ("Jane Doe", "Welcome."), and the forms Whisper tools write. In "at 4:1" the
    colon is none, unless what is before it is `known` to be a name."""
    m = _LABEL.match(text)
    if not m:
        return None
    name = " ".join(re.sub(r"^speaker\s+(?=speaker_)", "", m["b"] or m["p"] or m["n"], flags=re.I).split())
    if not m["n"] and not _is_person(name):  # "[Music] …", "(laughs) …"
        return None
    if m["tight"] is not None and m["r"][:1].isdigit() and name not in known:
        return None
    return name, m["r"].strip()


def _split_labels(said: list[Said]) -> list[Said]:
    """Subtitles with the speaker in the text. Where nearly all have one, one without is someone unknown.
    Where only a change of speaker is marked, it is still the one before."""
    marks = [None if s.speaker else _label(s.text) for s in said]
    people = _people([m[0] for m in marks if m], len(said), sure=True)
    marks = [None if s.speaker else m if m and m[0] in people else _label(s.text, people) if m is None else None for s, m in zip(said, marks)]
    each = sum(map(bool, marks)) >= 0.8 * len(said)
    change = any(m and s.text.startswith(">>") for s, m in zip(said, marks))  # in these ">>" says that someone else begins
    out, last = [], None
    for s, m in zip(said, marks):
        if m:
            last = _who(m[0])
            s = Said(m[1], last, s.start, s.end)
        elif not s.speaker and last:
            last = UNKNOWN if change and s.text.startswith(">>") else last
            s = Said(s.text, UNKNOWN if each else last, s.start, s.end)
        if s.text:
            out.append(s)
    return out


def _name_lines(lines: list[str]) -> dict[int, str]:
    """The lines that are only a name, with what that person says under it. "Speaker 1" is one anywhere;
    other names have to come back, and to stand above most of the text."""
    bare = {i: re.sub(r"^\[(.+)\]$", r"\1", line) for i, line in enumerate(lines[:-1]) if line and lines[i + 1]}
    heads = {i: name for i, name in bare.items() if _is_person(name) or _name_like(name)}
    count = Counter(heads.values())
    surely = {i for i, name in heads.items() if _NUMBERED.fullmatch(name)}
    known = surely | {i for i, name in heads.items() if count[name] > 1}
    blocks = {i for i, line in enumerate(lines) if line and (not i or not lines[i - 1])}
    starts = {*heads} & blocks
    if len(blocks) > 1 and len(starts) >= 0.8 * len(blocks) and len(starts & known) >= 0.5 * len(starts):
        surely |= starts
    elif len(known) >= 3 and len(known) >= 0.35 * sum(map(bool, lines)):
        surely = known
    return {i: heads[i] for i in surely}


def _above(lines: list[str]) -> tuple[int, int, set[str]]:
    """How many lines at the top are about the recording, such as Otter's title, date and keywords or the notes an
    AI wrote; how many if this is a transcript at all; and the speakers they list."""
    top, maybe, listed = 0, 0, set()
    if lines and lines[0] == "---":  # what Markdown files have about themselves
        top = next((i + 1 for i, line in enumerate(lines[1:60], 1) if line == "---"), 0)
    first = [i for i, line in enumerate(lines[:20]) if line][:4]
    for n, i in enumerate(first):
        if _only_a_date(lines[i]) and n <= 1 + (first[0] < top) and all(len(lines[k]) <= 120 for k in first[:n]):
            maybe = max(maybe, i + 1)
            after = first[n + 1] if n + 1 < len(first) else i
            if re.fullmatch(r"(?:\d+ ?(?:h|hrs?|hours?|m|mins?|minutes?|s|secs?|seconds?)\b ?)+", lines[after]):  # Teams
                top = max(top, after + 1)
            elif "•" in lines[i]:  # Otter
                top = max(top, i + 1)
    said = 0
    for i, line in enumerate(lines[:60]):
        m = _LISTED.match(line)
        if m:
            listed |= {name.strip().lower() for name in (m[1] or (lines[i + 1] if i + 1 < len(lines) else "")).split(",")}
        if line == "SUMMARY KEYWORDS" and said <= 4 or line in ("KEYWORDS", "SPEAKERS") and maybe and sum(map(bool, lines[max(top, maybe):i])) == 0:
            top = i + 1
            while top < len(lines) and lines[top] and not _HAS_TIME.search(lines[top]):
                top += 1
                if "" not in lines[:60]:  # a document without empty lines: the list is one paragraph
                    break
            maybe = max(top, maybe)
        said += bool(line)
    # Notes above the heading "Transcript" are shorter than the talk. The same word can also be all there is on a line.
    size = [len(line) for line in lines]
    for i, line in enumerate(lines):
        if _TALK_BEGINS.match(line) and not line.lstrip("#*_=-: ")[:1].islower() and sum(size[i + 1:]) > sum(size[:i]) / 2:
            maybe = max(maybe, i + 1)
            if re.search(r"trans[ck]ript\b", line, re.I):  # "Transcription" is also a chapter of biology
                top = max(top, i + 1)
            break
    return top, max(top, maybe), listed - {""}


def _bare_line(line: str) -> str:
    """A line without the marks of Markdown and what Fathom writes between the words."""
    line = line.replace("\xa0", " ").strip()
    if "**" in line:  # and not in "r**2". Teams: "**Jane Doe   **0:03"
        line = re.sub(r"^\*\*(?=[^\s*])(.+?)\*\*(?!\*)", r"\1", line)
        line = re.sub(r"(?<![\w*])\*\*(?=[^\s*])(.+?)(?<=\S)\*\*(?![\w*])", r"\1", line)
    if "~~" in line:
        line = re.sub(r"~~(.*?)~~", r"\1", line)
    if "WATCH: http" in line:
        line = _NOT_SAID_PART.sub("", line)
    if line.endswith("\\"):
        line = re.sub(r"\s*\\$", "", line)
    if line.startswith("#"):
        line = re.sub(rf"^#{{1,6}}\s+(?=[\[(]?{_T}[\])]?$)", "", line)
    if "\t" in line:
        line = re.sub(rf"^({_T}\s*[-–—]\s*{_T})\t([^\t]+)\t", r"\1 \2: ", line)  # NVivo's columns
    spoken = line.endswith(("second", "seconds")) and re.match(r"^(\S.{0,80}?) (?:(\d+) hours? )?(\d+) minutes? (\d+) seconds?$", line)  # Teams, copied from its window
    if spoken and _name_like(spoken[1]):
        line = f"{spoken[1]}  {spoken[2] or 0}:{int(spoken[3]):02}:{int(spoken[4]):02}"
    return "" if line[:1] in ("p", "P") and re.fullmatch(r"page \d+ of \d+", line, re.I) else line


def _without_header(lines: list[str], timed: dict[int, Said]) -> None:
    """What stands above the first time is a title and the like, unless it ends as a sentence does or someone
    says it. Where the first time comes late or the times are marks at even distances, it is how the talk begins."""
    first, *rest = sorted(timed)
    began = timed[first].start or 0.0
    steps = {round(b - a) for a, b in zip([began] + [timed[i].start for i in rest], [timed[i].start for i in rest]) if a is not None and b is not None}
    if began > 14 or steps == {round(began)}:
        return
    for i in range(first):
        label = _label(lines[i])
        if lines[i] and lines[i][-1] not in ".?!。？！" and len(lines[i]) <= 120 and (not label or _NOT_A_NAME.fullmatch(label[0]) or not label[1]):
            lines[i] = ""


def text_said(text: str, sure: bool = False) -> tuple[list[Said], float]:
    """The paragraphs of a plain transcript, and the time of day of the first where its times are that. `sure`: the
    file's name says that it is a transcript."""
    lines = [_bare_line(line) for line in text.splitlines()]
    full = [i for i, line in enumerate(lines) if line]
    for i in {*full[:8], *full[-5:]}:
        started = _STARTED.match(lines[i])
        if _NOT_SAID.match(lines[i]) or started and (not started["who"] or _name_like(started["who"])):
            lines[i] = ""
    top, maybe, listed = _above(lines)
    said, clock = _paragraphs([""] * maybe + lines[maybe:], listed, sure)
    if top < maybe and not any(s.speaker or s.start is not None for s in said):
        said, clock = _paragraphs([""] * top + lines[top:], listed, sure)
    return said, clock


def _paragraphs(lines: list[str], listed: set[str], sure: bool) -> tuple[list[Said], float]:
    lines = ["" if re.fullmatch(r"[-–—_*=]{3,}", line) else line for line in lines]
    timed, clock = _timed_lines(lines, listed)
    if timed:
        _without_header(lines, timed)
        names = {row.speaker for row in timed.values() if row.speaker}
        full = [i for i, line in enumerate(lines) if line and i not in timed]
        for i in full:
            m = _STARTED.match(lines[i]) or (_STOPPED.match(lines[i]) if i == full[-1] else None)
            if m and any(m["who"] == name or (m["who"] or "").startswith(f"{name} ") for name in names):
                lines[i] = ""
    labels: dict[int, tuple[str, str]] = {}
    if not any(row.speaker for row in timed.values()):
        said_at = {i: timed[i].text if i in timed else line for i, line in enumerate(lines)}
        labels = {i: m for i, m in ((i, _label(line)) for i, line in said_at.items()) if m}
        times = {i for i in timed if not timed[i].text}  # on a line of their own, and what stands under them begins a paragraph
        full = [i for i, line in enumerate(lines) if line and i not in times]
        paragraphs = [i for i in full if not i or not lines[i - 1] or i - 1 in times]
        # Word documents and many exports have a paragraph on each line, and nothing between them.
        named = [i for i, (name, _) in labels.items() if _is_person(name) or _name_like(name)]
        of = len(paragraphs) if len(paragraphs) > len(full) / 4 and {*named} <= {*paragraphs} else len(full)
        if of < len(full):  # a colon inside a paragraph is one in a sentence, unless paragraphs begin with that name too
            heads, often = {labels[i][0] for i in paragraphs if i in labels}, Counter(name for name, _ in labels.values())
            each = len(labels) >= 0.8 * len(full)
            labels = {i: m for i, m in labels.items() if m[0] in heads or m[0].lower() in listed or each and often[m[0]] > 1}
        people = _people([name for name, _ in labels.values()], of, listed, sure or bool(timed))
        labels = {i: m for i, m in ((i, _label(line, people)) for i, line in said_at.items()) if m and m[0] in people}
        if not labels:
            labels = {i: (name, "") for i, name in _name_lines(["" if i in timed else line for i, line in enumerate(lines)]).items()}
    said: list[Said] = []
    who, now = None, None

    def begin(words: str, start: float | None = None, end: float | None = None) -> Said:
        if said and not said[-1].text:  # a time on its own line is the next line's
            last = said.pop()
            start, end = (last.start, last.end) if start is None else (start, end)
        said.append(Said(words, who, start, end))
        return said[-1]

    for i, line in enumerate(lines):
        if i in timed:
            row = timed[i]
            who, words = (_who(labels[i][0]), labels[i][1]) if i in labels else (_who(row.speaker) if row.speaker else who, row.text)
            now = begin(words, row.start, row.end)
        elif i in labels:
            who, words = _who(labels[i][0]), labels[i][1]
            now = begin(words)
        elif not line:
            now = now if now and not now.text else None
        elif re.match(r"#{1,6}\s+\S", line):  # "## Introduction": a heading. Nobody said that, and beside times it is the app's
            if not timed:
                begin(line.lstrip("# ")).speaker = None
            now = None
            continue
        elif now:
            now.text = f"{now.text} {line}".strip()
        else:
            now = begin(line)
        if now and now.text:
            now.speaker = who
    said = [Said(" ".join(s.text.split()), s.speaker, s.start, s.end) for s in said if s.text]
    return _times_inside(said), clock


def _times_inside(said: list[Said]) -> list[Said]:
    """Descript and others write "[00:01:00]" into the text every minute: it says when what follows was said."""
    times = [seconds(t) for s in said for t in _TIME_INSIDE.findall(s.text)]
    if len(times) < 2 or len(_in_order(times)) < len(times):
        return said
    out: list[Said] = []
    for s in said:
        first, *rest = _TIME_INSIDE.split(s.text)
        for text, start, end in [(first, s.start, s.end if not rest else None), *((t, seconds(at), None) for at, t in zip(rest[::2], rest[1::2]))]:
            if text.strip():
                out.append(Said(text.strip(), s.speaker, start, end))
    return out


def with_times(said: list[Said]) -> list[Said]:
    """The same with a start and an end for each, where the file has any times. A paragraph without its own
    lies between its neighbours, by its number of words."""
    known = [i for i, s in enumerate(said) if s.start is not None]
    if not known:
        return said
    out: list[Said] = []
    begins = known if known[0] == 0 else [0, *known]
    for a, b in zip(begins, [*begins[1:], len(said)]):
        group = said[a:b]
        begin = group[0].start or 0.0
        count = [max(len(s.text.split()), 1) for s in group]
        if group[0].end is not None and len(group) == 1:
            span = group[0].end - begin
        elif b < len(said):  # up to the next one, unless that would be a long silence
            span = min(said[b].start - begin, max(2.0, sum(count) * 1.0))
        else:
            span = max(2.0, sum(count) * 0.4)
        done = 0
        for s, n in zip(group, count):
            at, to = begin + max(span, 0) * done / sum(count), begin + max(span, 0) * (done + n) / sum(count)
            out.append(Said(s.text, s.speaker, at, max(to, at + 0.1)))
            done += n
    return out


# Where the words lie in the JSON of Whisper tools, MacWhisper, Fireflies, Rev, Deepgram, AssemblyAI, AWS and
# others: first what has a speaker and a time for each piece, then a piece's own text, then what is around either.
_JSON_PIECES = ("monologues", "utterances", "sentences", "segments", "speaker_blocks", "audio_segments", "transcription", "captions", "paragraphs", "entries")
_JSON_TEXT = ("text", "transcript", "sentence", "content", "caption")
_JSON_AROUND = ("results", "result", "channels", "alternatives", "transcripts", "transcript", "data", "items", "words", "elements")
_JSON_START = ("start", "start_time", "startTime", "startOffset", "ts", "begin", "from", "time", "timestamp")
_JSON_END = ("end", "end_time", "endTime", "endOffset", "end_ts", "to")
_JSON_WHO = ("speaker_name", "speakerName", "speakerDisplayName", "speaker", "speaker_label", "speakerLabel")


class _Written(float):
    """Seconds that were written as "0:03", so that is what they are. A bare number can be anything."""


def _json_time(obj: dict, names: tuple[str, ...]) -> float | None:
    for name in names:
        value = obj.get(name)
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            return float(value)
        if isinstance(value, str):
            if re.fullmatch(r"\d+(?:\.\d+)?s?", value):
                return float(value.rstrip("s"))
            if re.fullmatch(r"(?:\d+:)?\d{1,2}:\d{2}(?:[.,]\d+)?", value.strip()):
                return _Written(seconds(value.strip()))
    return None


def _json_who(obj: dict, own: bool = False) -> str | None:
    """Who speaks. `own`: this is what was said, so a "name" is a person's, and not the recording's."""
    for name in (*_JSON_WHO, *(("name",) if own else ())):
        value = obj.get(name)
        if isinstance(value, dict):
            value = value.get("name") or value.get("label")
        if isinstance(value, int) and not isinstance(value, bool) or isinstance(value, str) and re.fullmatch(r"\d{1,3}|[A-Z]", value.strip()):
            return f"Speaker {value}".strip()
        if isinstance(value, str) and value.strip():
            return " ".join(value.split())
    return None


def _json_words(items: list[dict], who: str | None) -> list[Said]:
    """Single words, with a speaker on each or on all of them."""
    out: list[Said] = []
    for item in items:
        others = item.get("alternatives")
        inner = others[0] if isinstance(others, list) and others and isinstance(others[0], dict) else item
        text = next((inner[k] for k in ("punctuated_word", "word", "value", "text", "content") if isinstance(inner.get(k), str)), "")
        speaker = _json_who(item) or who
        start, end = _json_time(item, _JSON_START), _json_time(item, _JSON_END)
        glued = item.get("type") in ("punct", "punctuation") or text.startswith(" ")
        # A sentence or a pause ends a piece where the times are known: what follows keeps its own.
        ended = out and start is not None and out[-1].end is not None and (out[-1].text.rstrip()[-1:] in ".?!" or start - out[-1].end > 1)
        if out and (speaker == out[-1].speaker and not ended or not text.strip() or item.get("type") in ("punct", "punctuation")):
            out[-1].text += text if glued else f" {text}"
            out[-1].end = end if end is not None else out[-1].end
            out[-1].start = start if out[-1].start is None else out[-1].start
        elif text.strip():
            out.append(Said(text, speaker, start, end))
    return [Said(" ".join(s.text.split()), s.speaker, s.start, s.end) for s in out if s.text.strip()]


def _json_said(obj, who: str | None = None, name: str = "") -> list[Said]:
    if isinstance(obj, str):
        return [Said(" ".join(obj.split()), who)] if obj.strip() and name else []
    if isinstance(obj, list):
        if name == "alternatives":  # the same words once more, less sure
            obj = obj[:1]
        if name in ("words", "items", "elements") and all(isinstance(x, dict) for x in obj):
            return _json_words(obj, who)
        return [s for x in obj for s in _json_said(x, who, name or "list")]
    if not isinstance(obj, dict):
        return []
    who = _json_who(obj, name in _JSON_PIECES) or who
    for key in _JSON_PIECES:
        got = _json_said(obj[key], who, key) if isinstance(obj.get(key), (list, dict)) else []
        if got:
            return got
    text = next((obj[k] for k in (*_JSON_TEXT, "words") if isinstance(obj.get(k), str) and obj[k].strip()), None)
    if text:
        who = _json_who(obj, bool(name)) or who
        start, end = _json_time(obj, _JSON_START), _json_time(obj, _JSON_END)
        if start is None and isinstance(obj.get("words"), list):  # Deepgram: the words have what the text lacks
            got = _json_said(obj["words"], who, "words")
            if any(s.start is not None for s in got):
                return got
        offsets, both = obj.get("offsets"), re.fullmatch(rf"({_T})\s*-\s*({_T})", str(obj.get("timestamp")))
        if isinstance(offsets, dict) and isinstance(offsets.get("from"), int) and isinstance(offsets.get("to"), int):  # whisper.cpp
            start, end = offsets["from"] / 1000, offsets["to"] / 1000
        elif both:  # MacWhisper
            start, end = _Written(seconds(both[1])), _Written(seconds(both[2]))
        return [Said(" ".join(text.split()), who, start, end)]
    for key in _JSON_AROUND:
        got = _json_said(obj[key], who, key) if isinstance(obj.get(key), (list, dict)) else []
        if got:
            return got
    return []


def json_said(raw: str) -> list[Said]:
    """The words in a transcript app's JSON, or nothing when it holds none that are surely words."""
    try:
        return _measured(_json_said(json.loads(raw)))
    except (ValueError, RecursionError, AttributeError, TypeError, KeyError, IndexError):  # some other app's file
        return []


# "Start Time", "start_time" and "startTime" are the same column.
_COLUMN = {re.sub(r"[ _]", "", name).lower(): name for names in (_JSON_START, _JSON_END, _JSON_TEXT, (*_JSON_WHO, "name")) for name in reversed(names)}
_COLUMN["utterance"] = _COLUMN["dialogue"] = "text"


def csv_said(raw: str) -> list[Said]:
    """The rows of a table with a column for the words, as Fireflies and Sonix write it."""
    try:
        head = raw.lstrip().split("\n", 1)[0]
        rows = [{_COLUMN.get(re.sub(r"[ _]", "", str(k)).lower(), str(k)): v for k, v in row.items()}
                for row in csv.DictReader(io.StringIO(raw.lstrip()), delimiter=max(",;\t", key=head.count))]  # Excel in German writes ";"
    except csv.Error:
        return []
    if not rows or not {*rows[0]} & {*_JSON_TEXT}:
        return []
    return _measured([s for row in rows for s in _json_said(row, None, "row")])


def _measured(said: list[Said]) -> list[Said]:
    """The same with its times in seconds from the start, where their unit is plain: people say two or three
    words a second, not in a thousandth of one."""
    timed = [s for s in said if s.start is not None]
    unit: float | None = 1.0
    if not all(isinstance(s.start, _Written) for s in timed):
        spans = [(max(len(s.text.split()), len(s.text) / 5), (s.end if s.end is not None else after.start if after else s.start) - s.start)
                 for s, after in zip(timed, [*timed[1:], None])]
        spans = [(n, length) for n, length in spans if length > 0]
        pace = sum(n for n, _ in spans) / max(sum(length for _, length in spans), 1e-9)
        unit = 1.0 if 0.1 <= pace <= 20 else 1000.0 if 0.1 <= pace * 1000 <= 20 else None
    began = min((s.start for s in timed), default=0) / (unit or 1)
    began = began if began > 1e8 else 0.0  # the seconds since 1970
    for s in said:
        s.start = s.start / unit - began if unit and s.start is not None else None
        s.end = s.end / unit - began if s.start is not None and s.end is not None else None
    return said


# ---------------------------------------------------------------- what a file's name says

# What apps add to a file's name, as a word of its own: "Calc_otter_ai (1)", "Calc_transcript (1)" and "CalcTranscript"
# share a title, and "Keynotes" keeps its last five letters.
_SUFFIX = re.compile(
    r"(?:[ _.-]+("
    r"otter[ _.-]*ai|otter|transcript|transcription|captions?|subtitles?|"
    r"closed[ _.-]*captions?|summary|audio(?:[ _.-]*only)?|notes|recording|"
    r"descript|fireflies|notta|trint|sonix|temi|rev|whisper|macwhisper|"
    r"happy[ _.-]*scribe|zoom|meet|teams|grain|tldv|fathom"
    r")|(?-i:(?<=[a-z0-9])(?:Transcript|Transcription|Captions|Subtitles|Summary|Audio|Notes|Recording)))$",
    re.I,
)
_DUP = re.compile(r"^(.*?)\s*(\(\d{1,3}\))$")
# Names an app gives the files of every recording. What the recording is stands in its folder's name, or nowhere.
_NO_TITLE = re.compile(
    r"audio[ _]?only(?:_\d+)?|(?:audio|video)(?:\d{6,})?|zoom_\d+|recording|playback|shared[ _]screen.*|"
    r"(?:meeting_saved_)?(?:closed_caption|new_chat|chat)s?|captions?|subtitles?|transcript|summary", re.I)
_ZOOM_FILE = re.compile(r"audio_only.*|(?:audio|video)\d{6,}|zoom_\d+|(?:meeting_saved_)?(?:closed_caption|new_chat)|GMT20\d{6}-\d{6}.*", re.I)
_NO_FOLDER_TITLE = {"", "downloads", "desktop", "documents", "movies", "music", "zoom", "recordings", "inbox", "volumes"}
# What only a transcript's name has: "Week 3.wav.srt" (Whisper), "Week 3.en.vtt" (YouTube), "Week 3_Captions_English
# (United States).txt" (Panopto), "Week 3_chat.txt".
_LANGUAGE = r"(?:ar|bg|bn|ca|cs|da|de|el|en|es|et|fa|fi|fr|he|hi|hr|hu|id|is|it|ja|ko|lt|lv|ms|nb|nl|no|pl|pt|ro|ru|sk|sl|sr|sv|ta|te|th|tr|uk|ur|vi|zh)"
_DOC_END = re.compile(
    r"(?:\.(?:" + "|".join(sorted(e[1:] for e in AUDIO_EXTS)) + rf")|\.{_LANGUAGE}(?:-[A-Za-z]{{2,4}}|-orig)?|"
    r"_Captions_\w[\w ]*(?:\([^)]*\))?|_default|(?:_| - )[Cc]hat)$")
_ZOOM_GMT = re.compile(r"(?<![A-Za-z0-9])GMT(20\d{2})(\d{2})(\d{2})[-_]?(\d{2})(\d{2})(\d{2})(?!\d)", re.I)
# What Zoom writes after that moment, before and behind the words that someone else added.
_ZOOM_SAYS = (r"(?:recording(?:newchat)?|as|avo|gvo|gallery|active|speaker|shared|screen|with|view|separate\d*|\d{3,4}x\d{3,4}|transcript|cc|captions?|"
              r"new_?chat|chat|audio|only|summary|cutfile|\d{14,})")
_ZOOM_SAYS = re.compile(rf"^(?:[_.-]+{_ZOOM_SAYS}(?![^\W_]))+|(?:[_.-]+{_ZOOM_SAYS})+$", re.I)
_TEAMS_STAMP = re.compile(r"^(.+?)-(20\d{2})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})(UTC)?-\D{3,40}$", re.I)
_MEET_STAMP = re.compile(r"^(.+?)\s*(?:-|\()\s*(20\d{2})[-_/](\d{2})[-_/](\d{2}) (\d{2})[_:](\d{2})"
                         r"(?: (?:(UTC|GMT(?![+-]))|[A-Z]{2,5}|GMT([+-]\d{1,2})(?:[_:]?(\d{2}))?))?\)?(?:\s*-\s*\D+)?$")
_ZOOM_FOLDER = re.compile(r"^(20\d{2})-(\d{2})-(\d{2}) (\d{2})\.(\d{2})\.(\d{2})(?: (.*?))?(?: \d{9,12})?$")


def _moment(parts, zone: timezone | None = None) -> datetime | None:
    """A time as it was on this Mac's clock. `zone`: what the numbers are in, when that is another."""
    try:
        when = datetime(*(int(x) for x in parts))
        return when.replace(tzinfo=zone).astimezone().replace(tzinfo=None) if zone else when
    except (ValueError, OverflowError, OSError):
        return None


def _own(stem: str) -> str:
    """A file's name without the number of a copy. An "é" can be one letter or two, and looks the same."""
    return _DUP.sub(r"\1", unicodedata.normalize("NFC", stem))


def _behind_zoom(rest: str) -> str:
    """The words someone wrote behind Zoom's moment, without what Zoom and other apps put there."""
    before = None
    while rest != before:
        before = rest
        rest = _ZOOM_SAYS.sub("", _DOC_END.sub("", split_title(f"x{rest}")[0][1:]))
    return "" if re.fullmatch(r"\W*(?:copy)?\W*\d{0,2}", rest) else rest  # "Recording 2", "Recording copy": the Finder's


def _stamp(stem: str) -> tuple[datetime, str] | None:
    """When a recording began, in this Mac's time, and its title, from a name that Zoom, Teams or Google Meet gave it."""
    stem, when, title = _own(stem), None, ""
    if zoom := _ZOOM_GMT.search(stem):
        when, title = _moment(zoom.groups(), timezone.utc), stem[:zoom.start()].strip(" _-") or _behind_zoom(stem[zoom.end():])
    elif teams := _TEAMS_STAMP.match(stem):
        when, title = _moment(teams.groups()[1:7], timezone.utc if teams[8] else None), teams[1]
    elif meet := _MEET_STAMP.match(stem):
        ahead = int(meet[8]) if meet[8] else 0
        zone = timezone(timedelta(hours=ahead, minutes=int(meet[9] or 0) * (-1 if ahead < 0 else 1))) if meet[7] or meet[8] else None
        when, title = _moment(meet.groups()[1:6], zone), meet[1]
    elif folder := _ZOOM_FOLDER.match(stem):
        when, title = _moment(folder.groups()[:6]), folder[7] or ""
    return (when, title.strip(" _-")) if when else None


def tidy_stem(stem: str) -> str:
    """Such a name as Lectern would have written it. "GMT20260925-181000_Recording" -> "2026-09-25 14.10",
    "Statics-20260925_141000-Meeting Recording" -> "2026-09-25 14.10 Statics". Any other name stays."""
    found = _stamp(stem)
    return f"{found[0]:%Y-%m-%d %H.%M} {found[1]}".strip() if found else stem


def split_title(stem: str) -> tuple[str, str]:
    """"Praxis_otter_ai (1)", "Praxis(1)_transcript" -> ("Praxis", "(1)")."""
    stem = unicodedata.normalize("NFC", stem)
    core, dup, prev = stem, "", None
    while prev != core:
        prev = core
        core = _SUFFIX.sub("", core)
        m = _DUP.match(core)
        if m:  # "Calc (1) (2)" is the second copy of "Calc (1)", not of "Calc (2)"
            core, dup = m.group(1), f"{m.group(2)} {dup}".strip()
    title = core.strip(" ._-\t") or stem
    return title, dup


def pair_keys(path: Path) -> list[tuple[str, str]]:
    """What the files of one lecture have in common: a title and the number of a copy, or the moment that Zoom's have
    in their names. A transcript can have two: "jane.de.txt" is that of "jane.de.m4a", or the German one of "jane.m4a"."""
    return list(_pair_keys(path.name))


@functools.lru_cache(maxsize=None)   # an import looks at each name in the Inbox again for every lecture
def _pair_keys(name: str) -> tuple[tuple[str, str], ...]:
    path = Path(name)
    if zoom := _ZOOM_GMT.search(path.stem):
        name = _DOC_END.sub("", path.stem) if is_companion(path) else path.stem
        copy, moment = split_title(name)[1], path.stem[:zoom.end()].lower()
        return tuple((moment, dup) for dup in dict.fromkeys(["", copy] if is_companion(path) else [copy]))
    keys, stem, dup = [], path.stem, ""
    while True:
        title, inner = split_title(stem)
        keys.append((title.lower(), f"{inner} {dup}".strip()))
        m = re.match(r"^(.*?)\s*(\(\d{1,3}\)(?: \(\d{1,3}\))*)$", stem)  # a copy can have been copied again: "(1) (2)"
        cut = _DOC_END.sub("", m[1] if m else stem) if is_companion(path) else ""
        if not cut or cut == (m[1] if m else stem):
            return tuple(dict.fromkeys(keys))
        stem, dup = cut, f"{m[2] if m else ''} {dup}".strip()


def pair_key(path: Path) -> tuple[str, str]:
    return pair_keys(path)[-1]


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


# ---------------------------------------------------------------- when a lecture was

_MONTH = r"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|June?|July?|Aug(?:ust)?|Sept?(?:ember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\b\.?"
_MONTH_DATE = re.compile(
    rf"\b(?:(?P<m>{_MONTH}) (?P<d>\d{{1,2}})(?:st|nd|rd|th)?,? (?P<y>20\d{{2}})|(?P<d2>\d{{1,2}})(?:st|nd|rd|th|\.)? (?P<m2>{_MONTH}),? (?P<y2>20\d{{2}}))"
    r"(?:(?:,| at|,? [•·|-])?\s*(?P<h>\d{1,2}):(?P<min>\d{2})(?::\d{2})?(?:\s*(?P<ap>[AP])\.?M\b\.?)?)?", re.I)
_ISO_DATE = re.compile(r"\b(20\d{2}-\d{2}-\d{2})(?:[ T](\d{2})[:.](\d{2})(?::\d{2}(?:\.\d+)?(Z)?)?)?")
# The first lines of Teams' Word files are in Greenwich time: "May 4, 2026, 2:01AM" was the evening before in Toronto.
# Only the day is taken from it.
_TEAMS_HEAD = re.compile(r"20\d{2}, \d{1,2}:\d{2}[ap]\.?m\b", re.I)


def _dates(line: str) -> list[tuple[datetime, bool, int, int]]:
    """The dates in a line: when, whether it has a time of day, and from where to where it stands."""
    found = []
    for m in _MONTH_DATE.finditer(line):
        month = 1 + "janfebmaraprmayjunjulaugsepoctnovdec".index((m["m"] or m["m2"])[:3].lower()) // 3
        hour = int(m["h"] or 0) % (12 if m["ap"] else 24) + (12 if (m["ap"] or "").lower() == "p" else 0)
        teams = _TEAMS_HEAD.search(m.group())
        when = _moment((m["y"] or m["y2"], month, m["d"] or m["d2"], hour, m["min"] or 0), timezone.utc if teams else None)
        if when:
            timed = bool(m["h"]) and int(m["h"]) < 24 and not teams  # "Sep 25, 2026 • 50:12" says how long it was
            found.append((when if timed else when.replace(hour=0, minute=0), timed, *m.span()))
    for m in _ISO_DATE.finditer(line):
        when = _moment((*m[1].split("-"), m[2] or 0, m[3] or 0), timezone.utc if m[4] else None)
        if when:
            found.append((when, bool(m[2]), *m.span()))
    return found


def _only_a_date(line: str) -> bool:
    """"Fri, Sep 25, 2026 2:10PM • 50:12": a line that says when it was and how long, and nothing else."""
    found = _dates(line)
    if not found:
        return False
    rest = line[:found[0][2]] + line[found[0][3]:]
    rest = re.sub(r"\b(?:(?:mon|tues?|wed(?:nes)?|thu(?:rs)?|fri|sat(?:ur)?|sun)(?:day)?|date|recorded|on|at|\d+ ?(?:h|hrs?|hours?|m|mins?|minutes?|s|secs?|seconds?)|"
                  r"[\d:]+|[ap]m)\b", "", rest, flags=re.I)
    return not re.search(r"\w", rest)


def parse_date(text: str, name: str = "") -> datetime | None:
    """When a lecture was, by the name of its file and what stands at the top of its text. With no time of
    day in it, that is midnight. A date in a sentence is something that was said, not when."""
    lines = [tidy_stem(Path(name).stem).replace("_", " ")]
    for line in text[:800].splitlines():
        line = tidy_stem(line.strip(" *#"))
        for when, timed, start, end in _dates(line)[:1]:
            others = len((line[:start] + line[end:]).split())
            if (timed and len(line[:start].split()) <= 2) or _only_a_date(line) or (others <= 6 and not line.rstrip().endswith((".", "?", "!"))):
                lines.append(line)
    found = [d for line in lines for d in _dates(line)]
    return next((when for when, timed, *_ in found if timed), found[0][0] if found else None)


def has_time(when: datetime | None) -> bool:
    return bool(when and (when.hour or when.minute))


def otter_keywords(text: str) -> list[str] | None:
    m = re.search(r"SUMMARY KEYWORDS\s*\n(.+)", text)
    if not m:
        return None
    return [k.strip() for k in m.group(1).split(",") if len(k.strip()) >= 3]


# ---------------------------------------------------------------- reading a transcript, and which file is it

# What was read. One import looks at each file more than once, and converting a document takes about 70 ms.
_read: dict[tuple[str, int, int], Words] = {}
# Zoom's chat has names and times too, and nobody said it: "14:03:10<tab> From Jane Doe : The slides are …".
_CHAT_LINE = re.compile(r"^(?:20\d{2}-\d{2}-\d{2} )?\d{1,2}:\d{2}:\d{2}(?:\s+From\s|\t\s+\S|\t[^\t]+:\t)")
_A_SUMMARY = re.compile(r"^(?:Generated by \S*otter\.ai|Meeting summary for .*|\[(?:Highlight|Comments)\]|You should review Gemini's notes.*|VIEW RECORDING - .*)$|"
                        r"^Quick recap[ \t]*$(?=[\s\S]*^(?:Next steps|Summary)[ \t]*$)", re.M)


def read_words(path: Path) -> Words:
    """What a transcript file says. Without any words `said` is empty, also when the file cannot be read: one
    such file must not keep the rest of an export from being imported."""
    try:
        st = path.stat()
        key = (str(path), st.st_mtime_ns, st.st_size)
        words = _read.get(key) or _read_words(path)
    except OSError as e:
        return Words("", problem=e.strerror or str(e))
    if key not in _read:
        if not words.text.strip():  # a conversion that failed is tried again
            return words
        _read[key] = words
    return _read[key]


def _read_words(path: Path) -> Words:
    suf = path.suffix.lower()
    if suf in (".docx", ".doc", ".rtf"):
        with open(path, "rb"):  # textutil says nothing when it may not
            pass
        if osdep.WINDOWS:
            try:
                raw = osdep.document_text(path)
            except OSError:
                raise
            except ValueError as e:   # says itself what is wrong
                return Words("", problem=str(e))
            except Exception as e:   # a damaged or encrypted zip fails in many ways, and is one file of many here
                return Words("", problem=f"it is damaged or protected with a password ({type(e).__name__})")
        else:
            raw = decode(subprocess.run(["textutil", "-convert", "txt", "-stdout", str(path)], capture_output=True).stdout)
    else:
        raw = decode(path.read_bytes())
    if suf in (".json", ".csv"):
        said = json_said(raw) if suf == ".json" else csv_said(raw)
        return Words("\n".join(f"{s.speaker}: {s.text}" if s.speaker else s.text for s in said), said)
    if is_subtitles(raw):
        said = subtitle_said(raw)
        text = "\n".join(f"{s.speaker}: {s.text}" if s.speaker and (not n or said[n - 1].speaker != s.speaker) else s.text
                         for n, s in enumerate(said))
        return Words(text, _split_labels(said))
    said, clock = text_said(raw, bool(re.search(r"transcri|transkri|trascri", path.stem, re.I)))
    stamped = [line for line in raw.splitlines() if re.match(r"(?:20\d{2}-\d{2}-\d{2} )?\d{1,2}:\d{2}:\d{2}\s", line)]
    kind = ""
    if stamped and sum(bool(_CHAT_LINE.match(line)) for line in stamped) > len(stamped) / 2:
        kind = "chat"
    elif not any(s.start is not None or s.speaker for s in said) and _A_SUMMARY.search(raw):
        kind = "summary"
    return Words(raw, said, kind, clock or None)


def _read_ahead(paths: list[Path]) -> None:
    """Reads the Word files among these, several at once: almost all of the time is spent waiting for textutil, which is
    started for each. What goes wrong is left for whoever reads that file next. Windows starts nothing for them."""
    documents = [p for p in paths if p.suffix.lower() in (".docx", ".doc", ".rtf") and is_companion(p)]
    if osdep.WINDOWS or len(documents) < 2:
        return
    from concurrent.futures import ThreadPoolExecutor
    with ThreadPoolExecutor(min(8, os.cpu_count() or 4)) as pool:
        for reading in [pool.submit(read_words, p) for p in documents]:
            reading.exception()


def doc_text(path: Path) -> str:
    """Plain text of a transcript sidecar."""
    return read_words(path).text


def _role(path: Path) -> str:
    """What a text file is to its lecture: its transcript, or a summary, notes or a chat beside it."""
    stem = _DUP.sub(r"\1", path.stem.lower())
    kind = read_words(path).kind
    if kind:
        return kind
    if "summary" in stem:
        return "summary"
    if re.search(r"^(?:meeting_saved_(?:new_)?)?chat$|^gmt20\d{6}.*newchat$| - chat$", stem):  # Zoom's and Google Meet's
        return "chat"
    return "notes" if re.search(r"(?:^|[ _.-])notes$", stem) else "transcript"


def sort_out(docs: list[Path], alone: bool = True) -> tuple[Path | None, Path | None, list[Path]]:
    """The transcript, the summary, and the rest of one lecture's text files. The same words often come in
    several formats: the one that says when each thing was said is the best. `alone`: there is no
    recording, so notes will do for want of a transcript."""
    roles = {p: _role(p) for p in docs}

    def best(p: Path) -> tuple:
        words = read_words(p)
        return (not words.said, "cutfile" in p.name, p.stem.lower().endswith("_chat"), not words.timed, not any(s.speaker for s in words.said),
                not any(s.end is not None for s in words.said), not re.search(r"transcript|caption|subtitle", p.stem, re.I),
                -len(words.text), p.name.lower())

    talks = sorted((p for p in docs if roles[p] == "transcript"), key=best)
    notes = sorted((p for p in docs if roles[p] == "notes"), key=best)
    if alone and notes and (not talks or not read_words(talks[0]).said):
        talks, notes = notes[:1] + talks, notes[1:]
    transcript = talks[0] if talks else None
    summary = next(iter([*(p for p in docs if roles[p] == "summary"), *notes]), None)
    if not summary and transcript:  # much shorter than the transcript: not the same words once more
        size = len(read_words(transcript).text.split())
        summary = next((p for p in talks[1:] if 0 < len(read_words(p).text.split()) < size / 2), None)
    return transcript, summary, [p for p in docs if p not in (transcript, summary)]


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


def read_companions(companions: list[Path], source: str = "auto", transcript: Path | None = None) -> CompanionInfo:
    """What the files beside a recording say about it. `transcript`: the one that was chosen, when that is known."""
    here = [p for p in companions if p.is_file()]
    info = CompanionInfo(source=source if source != "auto" else detect_source(here), files=list(companions))
    first, summary, rest = sort_out([p for p in here if p != transcript], alone=False)
    if transcript:
        summary, first = summary or first, transcript
    dates = []
    for p in dict.fromkeys(p for p in (first, summary, *here) if p):
        text = read_words(p).text
        dates.append(parse_date(text, p.name))
        keys = otter_keywords(text)
        if keys:
            info.keywords = info.keywords or keys
            if info.source in ("auto", ""):
                info.source = "otter"
    info.transcript = read_words(first).text or None if first else None
    info.summary = read_words(summary).text or None if summary else None
    info.date = next(filter(has_time, dates), None) or next(filter(None, dates), None)
    return info


_OTTER_TIME = re.compile(r"\b([A-Z][a-z]{2}) (\d{1,2}), (\d{4}) (\d{1,2}:\d{2}[AP]M)")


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
    if re.search(r"zoom|audio_only|gmt20|closed_caption", blob):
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
        document = p.suffix.lower() in (".docx", ".doc", ".rtf")
        try:
            with open(p, "rb") as f:
                head = (doc_text(p) if document else decode(f.read(4800)))[:1200]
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
        if (document and re.search(r"microsoft teams|(?:started|stopped) transcription", low)) or re.search(r"^<v [^>]+>.*</v>$", head, re.M):
            scores["teams"] += 5
        if p.suffix.lower() in (".docx", ".doc") and scores["otter"] == 0:
            scores["word"] += 1

    best = max(scores, key=lambda s: scores[s])
    return best if scores[best] > 0 else "auto"


class Export:
    """The files of an export, with its zips unpacked for as long as this is open. The export itself is only read."""

    def __init__(self, paths: list[Path], work: Path | None = None):
        self.files: list[Path] = []
        self.temps: list[Path] = []
        self.problems: list[dict] = []  # zips that could not be opened, wholly or in part
        self._seen: set[Path] = set()
        self.beside: set[Path] = set()  # not chosen: they only lie beside a file that was
        chosen = {p.expanduser().resolve() for p in paths}
        scanned: set[Path] = set()  # folders already looked through for companions
        for raw in paths:
            p = raw.expanduser()
            if p.is_dir():
                self._walk(p)
            elif p.is_file() and p.suffix.lower() == ".zip":
                self._unzip(p, work)
            elif p.is_file():
                self._add(p)
                # A lone audio file still looks for companions beside it.
                if (is_audio(p) or is_companion(p)) and p.parent not in scanned:
                    scanned.add(p.parent)
                    for sib in p.parent.iterdir():
                        if sib.is_file() and (is_audio(sib) or is_companion(sib)):
                            self._add(sib)
                            if sib.resolve() not in chosen:
                                self.beside.add(sib)

    def __enter__(self) -> Export:
        return self

    def __exit__(self, *_) -> None:
        for tmp in self.temps:
            shutil.rmtree(tmp, ignore_errors=True)

    def _add(self, p: Path) -> None:
        try:
            key = p.resolve()
        except OSError:
            key = p
        if key in self._seen or not p.is_file():
            return
        if p.name.lower() in SKIP_NAMES or p.name.startswith("."):
            return
        self._seen.add(key)
        self.files.append(p)

    def _walk(self, folder: Path) -> None:
        for dirpath, dirnames, filenames in os.walk(folder):
            dirnames[:] = sorted(d for d in dirnames if not d.startswith(".") and d != "__MACOSX")
            for name in sorted(filenames):
                self._add(Path(dirpath) / name)

    def _unzip(self, p: Path, work: Path | None) -> None:
        """Into a folder with the zip's name: what lies at its top has no other folder to be named after."""
        tmp = Path(tempfile.mkdtemp(prefix=f"lectern-import-{len(self.temps) + 1}-", dir=work))
        self.temps.append(tmp)
        why = "it is damaged or not a zip"
        try:
            with zipfile.ZipFile(p) as zf:
                lost = _safe_extract(zf, tmp / p.stem)
                locked = any(i.flag_bits & 1 for i in zf.infolist())
            if lost:
                why = "it is locked with a password" if locked else f"it is damaged, so {', '.join(lost[:3])}{' and others' if len(lost) > 3 else ''} could not be read"
        except (zipfile.BadZipFile, OSError, ValueError, NotImplementedError) as e:
            lost = [p.name]
            if isinstance(e, OSError):
                why = e.strerror or str(e)
        if lost:
            self.problems.append({"path": str(p), "name": p.name, "kind": "zip", "why": f"could not be opened: {why}"})
        self._walk(tmp / p.stem)

    def unpacked(self, path: str | None) -> bool:
        """Whether this file will be gone when the export is closed."""
        return bool(path) and any(tmp in Path(path).parents for tmp in self.temps)

    def find(self, path: str | None) -> Path | None:
        """The file a preview named. What it found in a zip was unpacked somewhere else then, and perhaps as another
        one of several zips: below that, its path begins with the zip's name."""
        if not path:
            return None
        p = Path(path)
        for n, part in enumerate(p.parts):
            m = re.match(r"lectern-import-(\d+)-", part)
            if m and not p.is_file():
                same = [t for k, t in enumerate(self.temps, 1) if k == int(m[1])]
                return next((q for q in (t.joinpath(*p.parts[n + 1:]) for t in same + self.temps) if q.is_file()), None)
        return p if p.is_file() else None


def _safe_extract(zf: zipfile.ZipFile, dest: Path) -> list[str]:
    """Unpack into `dest` and nowhere else. Returns the names that could not be read."""
    dest.mkdir(parents=True, exist_ok=True)
    root, lost = dest.resolve(), []
    for info in zf.infolist():
        name = info.filename
        if not info.flag_bits & 0x800:  # not marked as UTF-8, which most of today's tools write all the same
            try:
                name = name.encode("cp437").decode("utf-8")
            except UnicodeError:
                pass
        if name.startswith("__MACOSX") or Path(name).name.startswith("."):
            continue
        if osdep.WINDOWS:
            name = "/".join(osdep.possible_name(part) for part in re.split(r"[/\\]", name) if part not in ("", ".", ".."))
        target = (dest / name).resolve()
        if root not in target.parents and target != root:
            continue
        if info.is_dir():
            target.mkdir(parents=True, exist_ok=True)
            continue
        try:
            target.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info) as src, open(target, "wb") as out:
                shutil.copyfileobj(src, out)
        except OSError as e:
            if e.errno == errno.ENOSPC:
                raise
            lost.append(Path(name).name)
        except (RuntimeError, NotImplementedError, zipfile.BadZipFile, zlib.error, EOFError):
            target.unlink(missing_ok=True)
            lost.append(Path(name).name)
    return lost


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
    start: str | None = None   # "2026-09-25 14.10", when the file's or folder's name says so
    renamed: bool = False      # its files get the title as their name: their own say nothing
    unmatched: bool = False
    skip: bool = False
    text_only: bool = False
    audio_only: bool = False
    note: str = ""

    def as_dict(self) -> dict:
        return {**asdict(self), "source_label": source_label(self.source)}


TEXT_ONLY = "No audio to re-transcribe. The imported text becomes the lecture."
AUDIO_ONLY = "Audio only. Lectern will transcribe it as a normal Inbox recording."


@dataclass
class _Group:
    """Files of one folder that belong together."""
    title: str
    dup: str = ""
    audio: list[Path] = field(default_factory=list)
    docs: list[Path] = field(default_factory=list)
    start: str | None = None
    nameless: bool = False  # named by an app: the folder says what it is


_START = re.compile(r"^(\d{4}-\d{2}-\d{2} \d{2}\.\d{2})(?: (.*))?$")
_VIDEO = {".mp4", ".mov", ".webm"}


def _count_up(p: Path) -> list:
    """zoom_10.mp4 comes after zoom_9.mp4."""
    return [int(x) if x.isdigit() else x for x in re.split(r"(\d+)", p.name)]


def _day(p: Path) -> datetime | None:
    """When a file says that its lecture was: a recording by its name, a transcript also by its first lines."""
    return parse_date("" if is_audio(p) else doc_text(p), p.name)


def _same_day(a: _Group, g: _Group) -> bool:
    """Whether nothing says that a recording and a transcript are of different days."""
    day = parse_date(a.start or "") or next(filter(None, map(_day, a.audio)), None)
    others = [when for when in map(_day, g.docs) if when] or [parse_date(g.start or "")]
    return all(not day or not other or other.date() == day.date() for other in others)


def _may_belong(a: _Group, g: _Group) -> bool:
    """Whether nothing speaks against it: another day, or "Week 3" and "Week 4"."""
    numbers = [[int(n) for n in re.findall(r"\d+", x.title)] for x in (a, g)]
    return _same_day(a, g) and (a.nameless or g.nameless or not all(numbers) or numbers[0] == numbers[1])


_JUST_NOTES = re.compile(r"(?:my|our|own|class|lecture|course)?(?:[ _-]*notes?)?", re.I)
_OTHER_TEXT = re.compile(r"\b(?:read ?me|syllabus|(?:course )?outline|essay|homework|assignment|problem set|cheat ?sheet|receipt|licen[cs]e)\b", re.I)


def _groups(folder: Path, members: list[Path], beside: set[Path] = frozenset()) -> list[_Group]:
    """The lectures in one folder. A transcript belongs to the recording that has its name. An app that gives
    the two other names says in them when the recording began, or has a folder for each."""
    m = _START.match(tidy_stem(folder.name))
    folder_start, folder_title = (m[1], m[2] or "") if m else (None, folder.name)
    if folder_title.lower() in _NO_FOLDER_TITLE or re.match(r"(?:drive-download-|onedrive_)\d", folder_title, re.I):
        folder_title = "Recording"
    zoom = (any(_ZOOM_FILE.fullmatch(_own(p.stem)) for p in members) or bool(_ZOOM_FOLDER.match(folder.name))
            or any((folder / name).is_file() for name in ("recording.conf", "playback.m3u")))

    def nameless(p: Path) -> bool:
        return bool(_NO_TITLE.fullmatch(_own(p.stem)) or _NO_TITLE.fullmatch(pair_key(p)[0]) or zoom and re.fullmatch(r"(?:audio|video)\d*", _own(p.stem), re.I))

    sounds = [p for p in members if is_audio(p)]
    recorded = {pair_key(p) for p in sounds}
    key_of = {p: next((k for k in pair_keys(p) if k in recorded), pair_key(p)) for p in members}
    found: dict[tuple, _Group] = {}
    # "Recording 1" and "Recording 2" are two parts of a meeting. "Recording" and "Recording 2" are the same twice.
    part_of = {p: m[1] for p in members if _ZOOM_GMT.search(p.stem) and (m := re.search(r"[ -](\d{1,2})$", split_title(p.stem)[0]))}
    parts = {part_of[p] for p in sounds if p in part_of}
    unnamed = [p for p in members if not _stamp(p.stem) and nameless(p)]
    for p in members:
        title, dup = key = key_of[p]
        if stamp := _stamp(p.stem):
            if len(parts) > 1 and not stamp[1]:
                stamp = stamp[0], part_of.get(p, "")
            group = found.setdefault((stamp[1].lower(), str(stamp[0])),
                                     _Group(stamp[1] or folder_title, start=f"{stamp[0]:%Y-%m-%d %H.%M}", nameless=not stamp[1] and bool(_ZOOM_GMT.search(p.stem))))
        elif p in unnamed:
            continue
        else:
            # The title as it is written, not in the small letters of its key.
            plain = split_title(_own(p.stem))[0]
            at = plain.lower().find(title)
            group = found.setdefault(key, _Group(plain[at:at + len(title)] if at >= 0 else title, dup))
        (group.audio if is_audio(p) else group.docs).append(p)

    for key in [key for key, g in found.items() if g.nameless]:  # Zoom's moment is enough, when one of the names also has a title
        titled = [g for (title, at), g in found.items() if title and at == key[1]]
        if len(titled) == 1:
            titled[0].audio += found[key].audio
            titled[0].docs += found.pop(key).docs
    groups = [found[k] for k in sorted(found)]
    # Zoom writes the sound of a meeting and its video. When it was stopped and started again there are several of
    # each, and every one is a recording of its own. Elsewhere "audio" and "video" need not be the same thing.
    for dup in sorted({key_of[p][1] for p in unnamed}):
        same = sorted((p for p in unnamed if key_of[p][1] == dup), key=_count_up)
        videos = [p for p in same if is_audio(p) and p.suffix.lower() in _VIDEO]
        parts = [p for p in same if is_audio(p) and p not in videos]
        if zoom:
            parts = parts if len(parts) >= len(videos) else videos
        else:
            parts += [p for p in videos if key_of[p] not in {key_of[q] for q in parts}]
        formats: dict[str, list[Path]] = {}  # "Recording.m4a" and "Recording.mp3" are the same sound
        for p in parts:
            formats.setdefault(_own(p.stem).lower(), []).append(p)
        new = [_Group(folder_title, dup if n == 1 else f"({n})", sound, start=folder_start, nameless=True) for n, sound in enumerate(formats.values(), 1)]
        for p in (p for p in same if not is_audio(p)):
            own = [g for g in new if g.audio and key_of[g.audio[0]] == key_of[p]]
            if not new:
                new = [_Group(folder_title, dup, start=folder_start, nameless=True)]
            (own or new)[0].docs.append(p)
        groups += new

    def silent(g: _Group) -> bool:
        """Has a recording, and no transcript yet: a chat is none."""
        return bool(g.audio) and not sort_out(g.docs, alone=False)[0]

    def talk(g: _Group) -> bool:
        return not g.audio and bool(sort_out(g.docs)[0])

    def join(a: _Group, b: _Group) -> None:
        a.docs += b.docs
        groups.remove(b)

    # An app's own names for the recording and for the captions differ, and there is one of each.
    alone = [g for g in groups if g.audio]
    if len(alone) == 1 and alone[0].nameless:
        near = [g for g in groups if g.nameless and not g.audio and _same_day(alone[0], g)]
        talks = [g for g in near if talk(g)]
        for g in near:
            if g not in talks or len(talks) == 1 and silent(alone[0]) and not beside & {*alone[0].audio, *g.docs}:
                join(alone[0], g)
    # What someone wrote themselves goes with the only recording of a folder when it has its name or none, or lies in
    # Zoom's folder of the meeting. It is not what was said. "Bio notes.txt" in Downloads has nothing to do with it.
    for g in [g for g in groups if len(alone) == 1 and g.docs and not g.audio and all(_role(p) in ("notes", "summary") for p in g.docs)]:
        if ((folder_start or g.title.lower() in {folder_title.lower(), alone[0].title.lower()} or folder_title != "Recording" and _JUST_NOTES.fullmatch(g.title))
                and _may_belong(alone[0], g) and not beside & {*alone[0].audio, *g.docs}):
            join(alone[0], g)
    # Teams puts the start into the recording's name and not into the transcript's, and Google Meet's two
    # can be some minutes apart.
    for g in [g for g in groups if talk(g)]:
        same = [a for a in groups if a.title.lower() == g.title.lower() and (a.start or a.dup == g.dup) and silent(a) and _same_day(a, g)
                and not ((a.nameless or g.nameless) and beside & {*a.audio, *g.docs})]
        if len(same) == 1 and sum(b.title.lower() == g.title.lower() and talk(b) and _same_day(same[0], b) for b in groups) == 1:
            join(same[0], g)
    # A folder with one recording and one transcript, whatever they are called, unless something speaks against it.
    alone, texts = [g for g in groups if g.audio], [g for g in groups if talk(g)]
    texts = [g for g in texts if any(_role(p) == "transcript" for p in g.docs)] or texts  # own notes are no second one
    if len(alone) == 1 and len(texts) == 1 and silent(alone[0]) and not beside & {*alone[0].audio, *texts[0].docs}:
        if _may_belong(alone[0], texts[0]) and not any(_OTHER_TEXT.search(p.stem.replace("_", " ")) for p in texts[0].docs):
            join(alone[0], texts[0])
    recorded = [g for g in groups if g.audio]
    if folder_start and len(recorded) == 1 and not recorded[0].start and not _dates(recorded[0].audio[0].stem):
        recorded[0].start = folder_start
        recorded[0].nameless = True
    return groups


def _is_lecture(g: _Group) -> bool:
    """Whether text without a recording was meant to be one. A readme.txt is not."""
    transcript = sort_out(g.docs)[0]
    if g.audio or not transcript:
        return bool(g.audio)
    return (g.nameless or any(_SUFFIX.search(p.stem) or p.suffix.lower() in {".srt", ".vtt", ".sbv", ".docx"} for p in g.docs)
            or read_words(transcript).timed)


def _recording(g: _Group) -> Path | None:
    """The one that is imported, of several with the same name."""
    return min(g.audio, key=lambda p: ("cutfile" in p.name, "audio_only" not in p.name.lower(), p.suffix.lower() in _VIDEO, p.name), default=None)


def _lecture(g: _Group, source: str) -> LectureDraft:
    audio = _recording(g)
    transcript, summary, extras = sort_out(g.docs, alone=not audio)
    if transcript and not audio and g.start and read_words(transcript).clock:
        # Zoom makes the folder when the captions are first saved, which can be at the end of the meeting.
        first = datetime.fromisoformat(g.start[:10]) + timedelta(seconds=read_words(transcript).clock)
        g.start = min(g.start, f"{first:%Y-%m-%d %H.%M}")
    info = read_companions(g.docs, source)
    detected = info.source if info.source != "auto" else detect_source([p for p in (audio, transcript, summary) if p])
    date = parse_date(g.start or "") or info.date or next(filter(None, (parse_date("", p.name) for p in (audio, transcript) if p)), None)
    title = f"{g.title} {g.dup}".strip()
    names = ",".join(sorted(p.name for p in g.audio + g.docs))
    return LectureDraft(
        id=f"{title.lower()}|{names}", title=title, date=f"{date:%Y-%m-%d}" if date else None, source=detected,
        audio=str(audio) if audio else None, transcript=str(transcript) if transcript else None,
        summary=str(summary) if summary else None, extras=[str(p) for p in extras], start=g.start,
        renamed=g.nameless or any(len(p.name) > 220 for p in g.audio + g.docs),  # macOS allows 255, and the Inbox adds to a name
        text_only=not audio, audio_only=bool(audio) and not transcript,
        note=TEXT_ONLY if not audio else "" if transcript else AUDIO_ONLY)


def make_plan(export: Export, source: str = "auto") -> dict:
    """The lectures in an export, and what fits nowhere."""
    forced = source if source in SOURCES else "auto"
    _read_ahead(export.files)
    detected = detect_source(export.files, forced)
    folders: dict[Path, list[Path]] = {}
    for p in export.files:
        if is_audio(p) or is_companion(p) and not read_words(p).problem:
            folders.setdefault(p.parent, []).append(p)
    used: set[Path] = set()
    again: set[Path] = set()
    lectures: list[LectureDraft] = []
    for folder, members in sorted(folders.items()):
        if folder.name == "Audio Record" and folder.parent in folders:
            continue  # Zoom's sound of each person, beside the recording of all of them
        groups = _groups(folder, members, export.beside)
        for g in groups:
            if _is_lecture(g):
                lectures.append(_lecture(g, detected))
                used.update(g.docs)
                audio = _recording(g)  # the others are the same: its video, or its sound in another format
                same = [p for p in g.audio if p == audio or _own(p.stem) == _own(audio.stem) or {p.suffix.lower(), audio.suffix.lower()} & _VIDEO]
                used.update(same)
                again.update(p for p in g.audio if p not in same)
        if any(g.nameless and g.audio for g in groups):  # the meetings of a Zoom folder as videos, beside their sound
            left = [p for p in members if is_audio(p) and not any(p in g.audio for g in groups)]
            used.update(p for p in left if p.suffix.lower() in _VIDEO)
    lectures.sort(key=lambda lec: (lec.date or "", lec.title.lower(), lec.id))
    seen: Counter = Counter()
    for lec in lectures:  # two meetings can have the same name and the same files
        seen[lec.id] += 1
        if seen[lec.id] > 1:
            lec.id += f"#{seen[lec.id]}"
    unmatched = []
    for p in export.files:
        if p in used:
            continue
        item = {"path": str(p), "name": p.name, "kind": "audio" if is_audio(p) else "transcript" if is_companion(p) else "other"}
        if p.suffix.lower() == ".zoom":
            item["why"] = "not finished: open the meeting in Zoom, which then makes the recording"
        elif p in again:
            item["why"] = "another recording of the same name is imported"
        elif item["kind"] == "transcript" and read_words(p).problem:
            item["why"] = f"it cannot be read: {read_words(p).problem}"
        elif item["kind"] == "transcript" and _role(p) in ("summary", "chat"):
            item["why"] = f"a {_role(p)}, not what was said"
        unmatched.append(item)
    return {
        "source": detected,
        "source_label": source_label(detected),
        "forced": forced,
        "lectures": [lec.as_dict() for lec in lectures],
        "unmatched": export.problems + unmatched,
        "files": [str(p) for p in export.files],
    }


def preview(paths: list[Path], source: str = "auto") -> dict:
    with Export(paths) as export:
        return make_plan(export, source)


def apply_pairings(plan: dict, pairings: dict | None, find=lambda path: path) -> dict:
    """What was changed in the preview: rows left out, and other files for a lecture. `find`: where a file is
    that the preview named. One that is gone changes nothing."""
    if not pairings:
        return plan
    rows = {row["id"]: row for row in pairings.get("lectures", []) if "id" in row}
    skip_ids = set(pairings.get("skip", []))
    given: dict[str | None, dict] = {}
    for lec in plan["lectures"]:
        over = rows.get(lec["id"], {})
        if lec["id"] in skip_ids or over.get("skip"):
            lec["skip"] = True
        changed = False
        for key in ("audio", "transcript", "summary"):
            other = str(find(over[key]) or "") if over.get(key) else None
            if key not in over or other in ("", lec[key]):
                continue
            lec[key], changed = other, True
            if key == "transcript":  # the one that was picked, or none. The transcription would take the best of all it finds
                lec["extras"] = [p for p in lec.get("extras") or [] if _role(Path(p)) != "transcript"]
                given[other] = lec
        if changed:  # the day of a transcript that was taken away goes with it
            when = parse_date(lec.get("start") or "") or next(filter(None, (_day(Path(lec[k])) for k in ("transcript", "summary", "audio") if lec.get(k))), None)
            lec["date"] = f"{when:%Y-%m-%d}" if when else None
        if over.get("title"):
            lec["title"] = over["title"]
        lec["text_only"] = not lec.get("audio") and bool(lec.get("transcript"))
        lec["audio_only"] = bool(lec.get("audio")) and not lec.get("transcript")
        if lec["text_only"]:
            lec["note"] = TEXT_ONLY
        elif lec["audio_only"]:
            lec["note"] = AUDIO_ONLY
        else:
            lec["note"] = lec.get("note") or ""
    for lec in plan["lectures"]:  # a transcript that was a lecture of its own, and now belongs to a recording
        to = given.get(lec["transcript"]) if lec["text_only"] else None
        if to and to is not lec:
            lec.update(skip=True, why=f"it is the transcript of {to['title']} now")
    return plan


@functools.lru_cache(maxsize=None)
def _in_the_way(name: str) -> tuple[bool, frozenset]:
    """Whether a file in the Inbox is a recording, and by what it is paired. Nothing for one that is never paired."""
    sound = is_audio(Path(name))
    return sound, frozenset(_pair_keys(name) if sound or is_companion(Path(name)) else ())


def unique_dest(folder: Path, name: str) -> Path:
    folder.mkdir(parents=True, exist_ok=True)
    dest = folder / name
    n = 2
    while dest.exists():
        dest = folder / f"{Path(name).stem} ({n}){Path(name).suffix}"
        n += 1
    return dest


def dated_title(lec: dict) -> str:
    """"2026-09-25 14.10 Statics" when it is known when the lecture began, else its title."""
    return f"{lec['start']} {lec['title']}" if lec.get("start") else lec["title"]


def keeps_names(lec: dict) -> bool:
    """Whether a lecture's transcripts are found by their names beside its recording, as they are."""
    audio, docs = lec.get("audio"), [p for p in (lec.get("transcript"), lec.get("summary")) if p]
    return not lec.get("renamed") and (not audio or all(pair_key(Path(audio)) in pair_keys(Path(p)) for p in docs))


def _landing_names(lec: dict) -> dict[Path, str]:
    """What the files of a lecture are called in the Inbox. The transcription finds a recording's texts by
    their names, so one that would not be found is named after its recording."""
    title = " ".join(re.sub(r"[/:\x00-\x1f]", " ", dated_title(lec)).split())[:150].strip(". ") or "Lecture"
    audio, transcript, summary = (Path(lec[k]) if lec.get(k) else None for k in ("audio", "transcript", "summary"))
    if audio and lec.get("date") and not _dates(title):  # it can stand in the name of the transcript alone, which gets another
        title = f"{lec['date']} {title}"
    names: dict[Path, str] = {}
    lead = audio or transcript
    if lec.get("renamed"):
        names[lead] = f"{title}{lead.suffix}" if audio else f"{title}_transcript{lead.suffix}"
    else:
        names[lead] = lead.name
        title = " ".join(filter(None, split_title(lead.stem)))
    for p in dict.fromkeys(p for p in (transcript, summary, *map(Path, lec.get("extras") or [])) if p and p != lead):
        role = "summary" if p == summary else "transcript" if p == transcript else _role(p)
        ends = dict.fromkeys((role, "transcript", "captions", "subtitles", "notes", "transcription", "closed captions"))
        taken = {n.lower() for n in names.values()}
        fits = not lec.get("renamed") and pair_key(lead) in pair_keys(p)[-1 if _ZOOM_GMT.search(p.stem) else 0:] and not (p == summary and _role(p) == "transcript")
        names[p] = next(n for n in ([p.name] if fits else []) + [f"{title}_{end}{p.suffix}" for end in ends] + [f"{title}{f'_{role}' * k}{p.suffix}" for k in range(2, 99)]
                        if n.lower() not in taken)
    return names


def land(lec: dict, inbox: Path, source: str = "auto") -> dict:
    """Copy one lecture of a plan into the Inbox, and say what landed. Its files stay together: when one of
    their names is taken there, all of them get the same number."""
    inbox.mkdir(parents=True, exist_ok=True)
    names = _landing_names(lec)
    audio = Path(lec["audio"]) if lec.get("audio") else None
    here = [_in_the_way(name) for name in os.listdir(inbox)]
    n = 1
    while True:
        dests = {p: inbox / (name if n == 1 else f"{Path(name).stem} ({n}){Path(name).suffix}") for p, name in names.items()}
        keys = {pair_key(d) for d in dests.values()}
        job = None if audio else inbox / f"{dests[Path(lec['transcript'])].stem}{IMPORT_JOB_SUFFIX}"
        if not any(d.exists() for d in filter(None, (*dests.values(), job))) and not (
                audio and any(keys & theirs and (sound or len(dests) > 1) for sound, theirs in here)):
            break
        n += 1
    at = {key: str(dests[Path(lec[key])]) if lec.get(key) else None for key in ("audio", "transcript", "summary")}
    row = {"id": lec.get("id"), "title": lec["title"], "date": lec.get("date"), "source": lec.get("source"), **at, "text_only": not audio,
           "files": [p.name for p in filter(None, (*dests.values(), job))]}
    done: list[Path] = []
    try:
        for p, dest in sorted(dests.items(), key=lambda kv: kv[0] == audio):  # the recording last: it is taken as soon as it is there
            done.append(dest)
            shutil.copy2(p, dest)
            if osdep.WINDOWS:
                osdep.unlock(dest)   # "Read-only" is copied too
            elif locked := getattr(dest.stat(), "st_flags", 0) & (stat.UF_IMMUTABLE | stat.UF_APPEND):  # Finder's "Locked" is copied too
                os.chflags(dest, dest.stat().st_flags & ~locked)
        if audio:
            done.append(dests[audio].with_name(dests[audio].name + ".ready"))
            done[-1].write_text("")
        else:
            done.append(job.with_name(f".{job.name}.part"))  # whoever looks here now finds all of it or nothing
            done[-1].write_text(json.dumps({
                "title": dated_title(lec),
                "date": lec.get("date"),
                "source": lec.get("source") or source,
                "transcript": at["transcript"],
                "summary": at["summary"],
                "extras": [str(dests[Path(p)]) for p in lec.get("extras") or []],
            }, indent=2) + "\n")
            osdep.replace(done[-1], job)
            row.update(job=str(job), note=TEXT_ONLY)
    except OSError:
        for dest in done:
            osdep.delete(dest)
        raise
    return row


def import_to_inbox(paths: list[Path], inbox: Path, source: str = "auto",
                    pairings: dict | None = None) -> dict:
    """Copy recognised lectures into the Inbox. The export folder is left alone."""
    landed, skipped, failed = [], [], []
    with Export(paths) as export:
        plan = apply_pairings(make_plan(export, source), pairings, export.find)
        used: set[str] = set()
        for lec in plan["lectures"]:
            if lec.get("skip"):
                skipped.append({"title": lec["title"], "why": lec.get("why") or "skipped"})
                continue
            for key in ("audio", "transcript", "summary"):
                found = export.find(lec.get(key))
                lec[key] = str(found) if found else None
            lec["extras"] = [p for p in lec.get("extras") or [] if p not in (lec["transcript"], lec["summary"])]
            used.update(filter(None, (lec["audio"], lec["transcript"], lec["summary"])))
            if not lec["audio"] and not lec["transcript"]:
                skipped.append({"title": lec["title"], "why": "nothing to import"})
                continue
            try:
                landed.append(land(lec, inbox, source))
            except OSError as e:
                failed.append({"title": lec["title"], "why": f"could not be copied into the Inbox: {e.strerror or e}"})
        for item in plan["unmatched"]:
            if item["path"] not in used:
                skipped.append({"title": item["name"], "why": item.get("why") or f"unmatched {item['kind']}"})
        return {"landed": landed, "skipped": skipped, "failed": failed, "source": plan.get("source"), "inbox": str(inbox)}


def find_companions(src: Path, extra_dirs: list[Path] | None = None) -> list[Path]:
    """The text files another app made of this recording, beside it or in one of the other folders."""
    key, own = pair_key(src), _own(src.stem).lower()
    anyones = bool(_NO_TITLE.fullmatch(key[0]) or _NO_TITLE.fullmatch(own))
    zoom = bool(_ZOOM_GMT.search(src.stem))

    def belongs(p: Path, others: set[tuple[str, str]]) -> bool:
        """"transcript.txt" can be anyone's beside "recording.m4a", and "recording_transcript.txt" is not. "jane.de.txt"
        is that of "jane.m4a" unless there is a "jane.de.m4a", and of Zoom's copies each has its own."""
        name, keys = _own(p.stem).lower(), pair_keys(p)
        if zoom:
            return keys[-1][0] == key[0] and (keys[-1] == key or keys[-1] not in others)
        if key not in keys or any(len(k[0]) > len(key[0]) for k in others & {*keys}):
            return False
        return not anyones or name == own or name.startswith(own) and split_title(f"x{name[len(own):]}")[0] == "x"

    found: set[Path] = set()
    for folder in [src.parent, *(extra_dirs or [])]:
        if folder.is_dir():
            files = [p for p in folder.iterdir() if p.is_file()]
            others = {pair_key(p) for p in files if is_audio(p)}
            found.update(p for p in files if is_companion(p) and belongs(p, others))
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

"""The fast pass on whole recordings, with stand-ins for the models: what lands where, what it says, and what a failure leaves behind."""
from __future__ import annotations

import array
import fcntl
import json
import os
import plistlib
import re
import shutil
import stat
import struct
import threading
import time
import unicodedata
import wave
import zipfile
from datetime import datetime, timezone
from functools import partial
from pathlib import Path

from bed import FAKES, PIPELINE, RUN, Box, case, checked, expect, ffmpeg, load_json, same, tone
from suites.nightly import Cloud

REC = "2026-11-04 14.10 Calculus"
TALK = "Today we continue with the derivative."
CALC = "@match: Calc, MATH101\n"
WHOLE = [".json", ".md", ".srt"]   # what a finished recording has in Transcripts


def say(text: str, start: float = 0, step: float = 0.5) -> list:
    """Words for the speech model: one every `step` seconds, each a little shorter than that."""
    return [[w, round(start + i * step, 2), round(start + (i + 0.8) * step, 2), 0.9] for i, w in enumerate(text.split())]


def drop(box: Box, name: str = f"{REC}.m4a", seconds: float = 2, age: float = 600, **sides: object) -> Path:
    """A recording in the Inbox since `age` seconds ago, with the files Lectern leaves beside it."""
    audio = tone(box.inbox / name, seconds)
    os.utime(audio, (time.time() - age,) * 2)
    for side, value in sides.items():
        box.json(audio.with_name(f"{audio.stem}.{side}.json"), value)
    return audio


def go(box: Box, *args, fast: str = "v2", accurate: str = "off", classes: dict | None = None, kb: int = 0, **more):
    """One run, with the settings Lectern writes into the launch agent. More settings are in capitals; the rest goes to box.run.
    With `kb` no file can grow past that size."""
    for name, text in (classes if classes is not None else {"Calculus": CALC}).items():
        box.write(f"meetings/Vocab/{name}.txt", text)
    box.json("work/models.json", {"fast": fast, "accurate": accurate})
    run = partial(box.cramped, kb=kb) if kb else box.run
    return run([RUN.python, PIPELINE, *args],
               env={"CLASSIFIER": "rules", "NOTES": "0", "DIARIZER": "pyannote", "EMBED_BIN": "/usr/bin/false",
                    **{k: v for k, v in more.items() if k.isupper()}},
               **{"timeout": 40, **{k: v for k, v in more.items() if not k.isupper()}})


# Read by the pipeline's Python before anything else: what macOS does with the Meetings folder. "asks" holds the first look
# into it until <root>/answer is there.
PRIVACY = """
import errno, os, pathlib, time
def kept(real):
    def call(path=".", *args, **more):
        if isinstance(path, (str, os.PathLike)) and (os.fspath(path) + "/").startswith(os.environ["MEETINGS_DIR"] + "/"):
            answer = os.path.join(os.environ["BED_PLANS"], "answer")
            if os.environ["MACOS"] == "asks":
                while not there(answer):
                    time.sleep(0.05)
            if os.environ["MACOS"] == "refuses" or open(answer).read() == "no":
                raise PermissionError(errno.EPERM, "Operation not permitted", os.fspath(path))
        return real(path, *args, **more)
    return call
real_stat = os.stat
def there(path):
    try:
        return bool(real_stat(path))
    except OSError:
        return False
for name in os.environ["MACOS_KEEPS"].split():
    # As a static method where pathlib keeps it in a class (Python 3.9), or it would be handed that class as well.
    setattr(os, name, kept(getattr(os, name)))
    if hasattr(pathlib, "_NormalAccessor") and hasattr(pathlib._NormalAccessor, name):
        setattr(pathlib._NormalAccessor, name, staticmethod(getattr(os, name)))
"""
LISTING, EVERYTHING = "listdir scandir", "listdir scandir mkdir stat"


def privacy(box: Box, does: str, keeps: str = LISTING) -> dict:
    """The settings for a run whose Python macOS keeps out of the Meetings folder, or asks about it."""
    box.write("privacy/sitecustomize.py", PRIVACY)
    return {"PYTHONPATH": str(box.root / "privacy"), "MACOS": does, "MACOS_KEEPS": keeps}


def held(path: Path) -> bool:
    """Whether a run has its lock on this file."""
    try:
        with open(path) as f:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except FileNotFoundError:
        return False
    except BlockingIOError:
        return True
    return False


def tree(box: Box) -> list[str]:
    """Everything in the Meetings folder but the word lists."""
    return [f for f in box.files(box.meetings) if not f.startswith("Vocab/")]


def made(*stems: str) -> list[str]:
    """The files of finished transcripts, and the catalog."""
    return sorted([f"Transcripts/{s}{ext}" for s in stems for ext in WHOLE] + ["Transcripts/index.json"])


def notices(box: Box) -> list[str]:
    return [c["argv"][1] for c in box.calls("osascript")]


def notice(title: str, body: str) -> str:
    return f'display notification "{body}" with title "{title}"'


def heard(box: Box, command: str) -> list[list[str]]:
    """How often a speech or speaker command ran, and with what."""
    return [c["argv"] for c in box.calls("fluidaudiocli") if c["argv"][0] == command]


def fluid(box: Box, first: str) -> Path:
    """The speech program, with a line of zsh before it."""
    path = box.write("fluid", f'#!/bin/zsh -f\n{first}\nexec fluidaudiocli "$@"\n')
    path.chmod(0o755)
    return path


KEEP_LIST = '[[ $1 == transcribe ]] && { cat "${@[$@[(i)--custom-vocab]+1]}"; print } >> $HOME/lists.txt'   # it is gone when the run ends


def lecture(box: Box, stem: str) -> dict:
    return load_json(box.transcripts / f"{stem}.json")


def header(box: Box, stem: str) -> str:
    """The line of the Markdown that says what made it."""
    return (box.transcripts / f"{stem}.md").read_text().splitlines()[4]


def spoken(d: dict) -> str:
    return " ".join(t["text"] for t in d["turns"])


# ---------------------------------------------------------------- what comes out


@case("fastpass", "one-recording")
def one_recording(box: Box):
    "A recording named after its class is transcribed, filed under the class and moved to Processed, and you are told once."
    box.plan("fluidaudiocli", {"text": TALK})
    drop(box)
    go(box, accurate="cohere2")
    same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")
    data = lecture(box, f"Calculus/{REC}")
    same((data["class"], spoken(data)), ("Calculus", TALK), "class and words")
    same(notices(box), [notice("Meeting transcribed", REC)], "notifications")
    same([c["argv"][0] for c in box.calls("launchctl")], ["kickstart"], "the accurate pass is woken for the new draft")
    go(box, accurate="cohere2")
    same((len(heard(box, "transcribe")), len(notices(box)), len(box.calls("launchctl"))), (1, 1, 1),
         "calls after a second run with nothing new")


TWO = {"words": [["Welcome", 0.2, 0.6, 0.9], ["back.", 0.7, 1.1, 0.8], ["Any", 3.0, 3.3, 0.9], ["questions?", 3.4, 3.9, 0.9],
                 ["Is", 4.5, 4.8, 0.9], ["it", 5.0, 5.2, 0.9], ["graded?", 5.3, 5.8, 0.9], ["Thanks.", 7.5, 7.6, 0.9],
                 ["Yes,", 7.7, 8.5, 0.9], ["it", 8.6, 8.8, 0.9], ["counts.", 8.9, 9.4, 0.9], ["Goodbye.", 3700.2, 3700.7, None]],
       "segments": [["S9", 0, 4], ["S3", 5, 7.8], ["S9", 8, 12]]}   # "Is" falls between two voices, "Yes," on both


@case("fastpass", "two-speakers")
def two_speakers(box: Box):
    "Two voices become Speaker 1 and 2 in the order they speak, each word goes to the voice it overlaps most or is nearest to, and all three files agree."
    box.plan("fluidaudiocli", TWO)
    drop(box, f"{REC}.wav")
    go(box)
    folder = box.transcripts / "Calculus"
    md = re.sub(r"Transcribed \d{4}-\d\d-\d\d \d\d:\d\d", "Transcribed NOW", (folder / f"{REC}.md").read_text())
    same(md, f"""# {REC}

- Recorded file: `{REC}.wav`
- Length: 00:02  ·  Transcribed NOW
- Fast draft (Parakeet v2); the accurate pass is off, so this is the transcript
- Left out: 1 words from other speakers that were not questions (kept in the JSON as `all_turns`)
- Speakers (2) — click a name in Lectern to change it:
  - **Speaker 1** (00:05 talking) — first said: “Welcome back. Any questions?”
  - **Speaker 2** (00:01 talking) — first said: “Is it graded?”

---

**Speaker 1** [00:00]: Welcome back. Any questions?

**Speaker 2** [00:04]: Is it graded?

**Speaker 1** [00:07]: Yes, it counts.

**Speaker 1** [1:01:40]: Goodbye.
""", "the Markdown")
    same((folder / f"{REC}.srt").read_text(), """1
00:00:00,200 --> 00:00:01,100
Speaker 1: Welcome back.

2
00:00:03,000 --> 00:00:03,900
Speaker 1: Any questions?

3
00:00:04,500 --> 00:00:05,800
Speaker 2: Is it graded?

4
00:00:07,700 --> 00:00:09,400
Speaker 1: Yes, it counts.

5
01:01:40,200 --> 01:01:41,033
Speaker 1: Goodbye.
""", "the subtitles")
    data = lecture(box, f"Calculus/{REC}")
    data["duration"] = round(data["duration"], 1)
    expect(re.fullmatch(r"[0-9a-f-]{36}", data.pop("id")), "no lecture id")
    words = [dict(zip(("text", "start", "end", "confidence"), w)) for w in TWO["words"]]
    turns = [("Speaker 1", words[:4]), ("Speaker 2", words[4:7]), ("Speaker 1", words[8:11]), ("Speaker 1", words[11:])]
    as_turn = lambda who, said: {"speaker": who, "start": said[0]["start"], "end": said[-1]["end"], "text": " ".join(w["text"] for w in said),
                                 "words": said, "words_from": "draft"}
    same(data, {
        "source": f"{REC}.wav", "duration": 2.0, "engine": "parakeet", "asr_model": "v2", "class": "Calculus",
        "audio": f"Processed/Calculus/{REC}.wav", "speakers": ["Speaker 1", "Speaker 2"],
        "title": "Calculus", "started_at": "2026-11-04T14:10:00", "kind": "class",
        "schema_version": 1, "status": "draft-only", "ready": True, "accurate_model": "off",
        "acoustics": {"peak_dbfs": -10.5, "loudness_dbfs": -13.5, "clip_share": 0.0, "rumble_share": 0.031},
        "turns": [as_turn(*t) for t in turns], "all_turns": [as_turn(*t) for t in (turns[0], ("Speaker 2", words[4:8]), *turns[2:])],
        "math_version": data["math_version"]}, "the JSON")


@case("fastpass", "long-monologue")
def long_monologue(box: Box):
    "Three minutes of one voice are cut into paragraphs at sentence ends and into subtitles of at most 7 s and two lines, with no word lost."
    text = [f"{'Now' if i == 6 else 'Thus'} we take step number {i} of this proof, carefully." for i in range(18)]
    words = [w for i, line in enumerate(text) for w in say(line, i * 10, 1)]
    box.plan("fluidaudiocli", {"words": words})
    drop(box)
    go(box)
    data = lecture(box, f"Calculus/{REC}")
    same([(t["start"], t["text"]) for t in data["turns"]],
         [(0.0, " ".join(text[:6])), (60.0, " ".join(text[6:15])), (150.0, " ".join(text[15:]))], "the paragraphs")
    cues = [c.split("\n") for c in (box.transcripts / f"Calculus/{REC}.srt").read_text().strip().split("\n\n")]
    seconds = lambda t: sum(float(x) * n for x, n in zip(t.replace(",", ".").split(":"), (3600, 60, 1)))
    times = [[seconds(t) for t in c[1].split(" --> ")] for c in cues]
    same(" ".join(" ".join(c[2:]).removeprefix("Speaker 1: ") for c in cues), " ".join(text), "the words in the subtitles")
    same([c for c, (a, b) in zip(cues, times) if not 0 < b - a <= 7 or len(c) > 4 or max(map(len, c[2:])) > 42], [], "subtitles too long to read")
    same([t for t, later in zip(times, times[1:]) if t[1] > later[0]], [], "subtitles that overlap the next")


@case("fastpass", "full-stops-inside-a-sentence")
def full_stops(box: Box):
    "Dr., an initial, Fig. and 2.5 do not end a sentence, so no subtitle breaks off after them."
    box.plan("fluidaudiocli", {"words": say("As Dr. Lee and J. Smith show, see Fig. 12. That took 2.5 pages.", step=0.4)})
    drop(box)
    go(box)
    same([" ".join(c.split("\n")[2:]) for c in (box.transcripts / f"Calculus/{REC}.srt").read_text().strip().split("\n\n")],
         ["Speaker 1: As Dr. Lee and J. Smith show, see Fig. 12.", "Speaker 1: That took 2.5 pages."], "the subtitles")


@case("fastpass", "word-lists")
def word_lists(box: Box):
    "Misheard names are replaced from the class's list and the common one, keep the time they were said, and lose the model's score."
    box.plan("fluidaudiocli", {"words": say("The Toolman model by you clid. And the toolmanship.")})
    drop(box)
    go(box, classes={"Calculus": CALC + "# names\nToulmin: Toolman, Tolman\n", "_common": "Euclid: you clid\n", "Physics": "model: modal, the\n"})
    data = lecture(box, f"Calculus/{REC}")
    same(spoken(data), "The Toulmin model by Euclid. And the toolmanship.", "the words")
    same([(w["text"], w["start"], w["confidence"], w.get("guessed")) for w in data["turns"][0]["words"]][:6],
         [("The", 0.0, 0.9, None), ("Toulmin", 0.5, None, True), ("model", 1.0, 0.9, None), ("by", 1.5, 0.9, None),
          ("Euclid.", 2.0, None, True), ("And", 3.0, 0.9, None)], "word times")


@case("fastpass", "word-lists-any-case")
def word_lists_any_case(box: Box):
    "A misheard name is replaced however it is capitalized, and the words that replace it fill the time it was said in, also when they are more or fewer."
    box.plan("fluidaudiocli", {"words": say("Toolman said remansum and YOU CLID agreed.")})
    drop(box)
    go(box, classes={"Calculus": CALC + "Toulmin: toolman\nRiemann sum: remansum\nEuclid: you clid\n"})
    (turn,) = lecture(box, f"Calculus/{REC}")["turns"]
    same(turn["text"], "Toulmin said Riemann sum and Euclid agreed.", "the words")
    same([(w["text"], round(w["start"], 2), round(w["end"], 2)) for w in turn["words"]],
         [("Toulmin", 0.0, 0.4), ("said", 0.5, 0.9), ("Riemann", 1.0, 1.2), ("sum", 1.2, 1.4), ("and", 1.5, 1.9),
          ("Euclid", 2.0, 2.9), ("agreed.", 3.0, 3.4)], "word times")


@case("fastpass", "words-that-overlap")
def words_that_overlap(box: Box):
    "Where the model's word times run into each other, as Parakeet's do, a subtitle waits for the one before it, and stays as long as it was said."
    box.plan("fluidaudiocli", {"words": [["Wait.", 0.0, 1.4, 0.9], ["Yes.", 1.2, 1.3, 0.9], ["Look", 1.25, 2.2, 0.9], ["here.", 2.3, 2.8, 0.9]]})
    drop(box)
    go(box)
    same([tuple(c.split("\n")[1:]) for c in (box.transcripts / f"Calculus/{REC}.srt").read_text().strip().split("\n\n")],
         [("00:00:00,000 --> 00:00:01,400", "Speaker 1: Wait."), ("00:00:01,400 --> 00:00:01,500", "Speaker 1: Yes."),
          ("00:00:01,500 --> 00:00:02,800", "Speaker 1: Look here.")], "the subtitles")


@case("fastpass", "draft-model-v2")
def model_v2(box: Box):
    "Parakeet gets the merged word list, without its @ lines, and the header and the JSON name the model that ran."
    drop(box)
    go(box, accurate="cohere2", classes={"Calculus": CALC + "epsilon-delta\n", "_common": "Lectern\n"}, FLUIDAUDIO_BIN=fluid(box, KEEP_LIST))
    (args,) = heard(box, "transcribe")
    same([a for a in args if "/" not in a], ["transcribe", "--model-version", "v2", "--word-timestamps", "--output-json",
                                             "--custom-vocab", "--vocab-min-similarity", "0.85"], "options")
    same((box.home / "lists.txt").read_text().split(), ["Lectern", "epsilon-delta"], "the word list the model got")
    data = lecture(box, f"Calculus/{REC}")
    same([data[k] for k in ("engine", "asr_model", "accurate_model", "status", "ready")], ["parakeet", "v2", "cohere2", "draft", False], "the JSON")
    same(header(box, f"Calculus/{REC}"), "- Fast draft (Parakeet v2); an accurate version replaces it overnight while plugged in", "the header")


def cohere_ready(box: Box) -> Path:
    """The Cohere Nano weights, as far as the pipeline looks: the names of the files."""
    folder = box.root / "fluid-models/cohere-transcribe-2.0-nano/q8"
    for name in ("cohere_encoder_v3.mlmodelc", "cohere_decoder_cache_external_v5_int8.mlmodelc", "cohere_cross_kv.mlmodelc",
                 "vocab.json", "cohere_alignment_head.mlmodelc", "alignment_tokenizer.json"):
        (folder / name).mkdir(parents=True, exist_ok=True)
    return folder


def models_here(box: Box) -> None:
    """Every model a draft needs, as far as the pipeline looks. While one is missing, a tool that fails means just that."""
    cohere_ready(box)
    for name in ("parakeet-tdt-0.6b-v2/Encoder", *(f"speaker-diarization/{m}" for m in ("Segmentation", "FBank", "Embedding", "PldaRho"))):
        box.write(f"fluid-models/{name}.mlmodelc/coremldata.bin", "")
    box.write("fluid-models/speaker-diarization/plda-parameters.json", "{}")


@case("fastpass", "draft-model-cohere")
def model_cohere(box: Box):
    "The default draft model is asked for verbatim words with times; it gives no scores, and the word list still applies."
    weights = cohere_ready(box)
    box.plan("fluidaudiocli", {"words": say("The Toolman model.")})
    drop(box)
    go(box, fast="cohere-nano", accurate="cohere2", classes={"Calculus": CALC + "Toulmin: Toolman\n"})
    (args,) = heard(box, "cohere-transcribe")
    same(args[2:], ["--model", "2.0-nano", "--model-dir", str(weights), "--language", "en", "--transcript-mode", "verbatim", "--timestamps"], "options")
    data = lecture(box, f"Calculus/{REC}")
    same([data[k] for k in ("engine", "asr_model", "status")], ["cohere", "cohere-nano", "draft"], "the JSON")
    same(header(box, f"Calculus/{REC}"), "- Fast draft (Cohere Transcribe 2.0 Nano); an accurate version replaces it overnight while plugged in", "the header")
    same([(w["text"], w["start"], w["confidence"]) for w in data["turns"][0]["words"]],
         [("The", 0.0, None), ("Toulmin", 0.5, None), ("model.", 1.0, None)], "words")


@case("fastpass", "draft-before-the-questions")
def before_the_questions(box: Box):
    """After Not now, and with Fast drafts only, nothing comes overnight, so the draft says what brings the accurate version.
    With a model picked, or the questions answered, it says when."""
    coming = "- Fast draft (Parakeet v2); an accurate version replaces it overnight while plugged in"
    for day, chosen, setup, says in (
            (4, "", {"completed": False, "notNow": True}, "- Fast draft (Parakeet v2); finish setting up Lectern in the menu bar for an accurate version overnight"),
            (5, "cohere2", {"completed": False, "notNow": True}, coming), (6, "", {"completed": True}, coming),
            (7, "cohere2", {"completed": True, "overnight": "skip"}, "- Fast draft (Parakeet v2); Run now on Lectern's Activity page makes an accurate version")):
        box.json("work/setup.json", setup)
        drop(box, f"2026-11-0{day} 14.10 Calculus.m4a")
        go(box, accurate=chosen, VENV_PYTHON=box.root / "gone/python")
        same(header(box, f"Calculus/2026-11-0{day} 14.10 Calculus"), says, f"the header with {setup} and the model {chosen or 'nobody chose'}")


@case("fastpass", "speaker-model-nemotron")
def nemotron(box: Box):
    "The other speaker model answers in another format and takes no headcount; the turns come out the same."
    box.plan("fluidaudiocli", TWO)
    drop(box, "2026-11-04 14.10 Calculus (2 people).m4a")
    box.put_fluid_model("nemotron-3-diarization", ("monolithic/v2/Nemotron3Diarizer_offline",), ("learnable_sil_emb.bin",))
    go(box, DIARIZER="nemotron")
    ((_, _, *args),) = heard(box, "nemotron3-diarize")
    folder = box.root / "fluid-models/nemotron-3-diarization/monolithic/v2"
    same((args[:5], heard(box, "process")), (["--variant", "offline", "--models", str(folder), "--output"], []), "how the speaker models ran")
    same((folder / "learnable_sil_emb.bin").read_text(), "{}", "the file that belongs beside the model")
    data = load_json(next((box.transcripts / "Calculus").glob("*.json")))
    same([(t["speaker"], t["text"]) for t in data["turns"]],
         [("Speaker 1", "Welcome back. Any questions?"), ("Speaker 2", "Is it graded?"),
          ("Speaker 1", "Yes, it counts."), ("Speaker 1", "Goodbye.")], "turns")
    same(data["all_turns"][1]["text"], "Is it graded? Thanks.", "all that Speaker 2 said")


@case("fastpass", "word-in-a-silence")
def word_in_a_silence(box: Box):
    "A word said where the speaker model hears nobody, more than a second from any voice, stays with the one who was talking."
    box.plan("fluidaudiocli", {"words": say("We continue.", 1) + say("Quietly.", 17) + say("Question?", 21), "segments": [["A", 0, 4], ["B", 20, 24]]})
    drop(box)
    go(box)
    same([(t["speaker"], t["text"]) for t in lecture(box, f"Calculus/{REC}")["turns"]],
         [("Speaker 1", "We continue."), ("Speaker 1", "Quietly."), ("Speaker 2", "Question?")], "turns")


@case("fastpass", "nobody-found")
def nobody_found(box: Box):
    "When the speaker model finds no voice at all, the words are kept as one speaker's."
    box.plan("fluidaudiocli", {"text": TALK})
    drop(box)
    go(box, FLUIDAUDIO_BIN=fluid(box, """[[ $1 == process ]] && { print '{"segments": []}' > "${@[$@[(i)--output]+1]}"; exit }"""))
    same([(t["speaker"], t["text"]) for t in lecture(box, f"Calculus/{REC}")["turns"]], [("Speaker 1", TALK)], "turns")


def headcount(box: Box, names: dict) -> None:
    for i, name in enumerate(names):   # each a sound of its own: about the same one the speaker model is asked only once
        drop(box, f"{name}.m4a", 2 + i / 10)
    go(box, classes={})
    asked = [args[args.index("--num-speakers") + 1] if "--num-speakers" in args else None for args in heard(box, "process")]
    same(dict(zip(sorted(names), asked)), names, "speakers asked for")


@case("fastpass", "headcount-in-the-name")
def headcounts(box: Box):
    "A headcount in the file name is passed to the speaker model, and other numbers are not."
    headcount(box, {"Game night (5 people)": "5", "Standup 3 speakers": "3", "Quiz 4p": "4", "Panel 40 people": None,
                    "2026-11-04 14.10 Chapter 7": None})


@case("fastpass", "headcount-is-not-the-clock")
def headcount_clock(box: Box):
    "The date or a time in a name is not a headcount, and a headcount after it still is."
    headcount(box, {"2026-11-04 14.10 People and politics": None, "2026-11-05 14.10 P versus NP": None, "2026-11-06 14.05 Speakers corner": None,
                    "2026-11-07 People": None, "Meeting 2026-11-08 People and politics": None, "2026_11_09 People": None, "2026-11-10 14-10 People": None,
                    "Talk 2026-11-11 (4 people)": "4", "Seminar 14.10 people": None, "Lab at 2 p.m.": None,
                    "2026-11-04 15.10 5 people": "5", "2026-11-04 16.10 People and politics (6 speakers)": "6"})


# ---------------------------------------------------------------- what the recorder leaves beside a recording

CAPTURE = {"mode": "mic", "input": {"name": "MacBook Pro Microphone", "uid": "BuiltIn", "automatic": True}, "bitrate": 96000,
           "volume": 0.6, "silent_spans": [{"start": 2.0, "end": 9.5}]}
SLOT = {"kind": "tutorial", "course": "MATH101", "room": "BA 1130", "scheduled_start": "2026-11-04T14:00:00-05:00", "class": "Calculus"}


@case("fastpass", "sidecars")
def sidecars(box: Box):
    "Marks, the timetable slot, how it was recorded and the slides end up in the transcript and move with the recording; the draft's files go."
    box.plan("fluidaudiocli", {"words": say("First point.", 1) + say("Second point.", 10)})
    audio = drop(box, marks={"marks": [{"t": 99, "label": "this matters"}, {"t": 5, "label": "deadline"}, {"t": 1.5, "label": "didn't follow"},
                                       {"t": 0.5, "label": "this matters"}, {"t": "soon", "label": "x"}, {"t": 3, "label": " "}]},
                 slot=SLOT, capture=CAPTURE, slides={"files": [{"name": "Week 5.pdf", "stored": "Week 5-2.pdf"}, {"name": "gone.pdf", "stored": "gone.pdf"}]},
                 draft={"model": "v2", "complete": False, "committed": 1, "words": []})
    box.write(f"meetings/Inbox/{REC}.slides/Week 5-2.pdf", "not a real PDF")
    box.write(f"meetings/Inbox/{audio.name}.ready", "")
    box.write("meetings/live-draft.json", '{"complete": true}')
    beside = {f: (box.inbox / f).read_bytes() for f in box.files(box.inbox) if not f.endswith((".ready", ".draft.json"))}
    go(box)
    same(tree(box), sorted([f"Processed/Calculus/{f}" for f in beside] + made(f"Calculus/{REC}")), "the Meetings folder")
    same({f: (box.meetings / "Processed/Calculus" / f).read_bytes() for f in beside}, beside, "the files moved with the recording")
    data = lecture(box, f"Calculus/{REC}")
    same({k: data.get(k) for k in ("marks", "capture", "deck", "slides", "course", "room", "scheduled_start", "meeting", "kind")}, {
        "marks": [{"t": 0.5, "label": "this matters", "turn": 0}, {"t": 1.5, "label": "didn't follow", "turn": 0},
                  {"t": 5.0, "label": "deadline", "turn": 0}, {"t": 99.0, "label": "this matters", "turn": 1}],
        "capture": CAPTURE, "deck": ["Week 5.pdf"], "slides": None, "course": "MATH101", "room": "BA 1130",
        "scheduled_start": "2026-11-04T14:00:00-05:00", "meeting": "tutorial", "kind": "class"}, "what the JSON took from them")
    same((box.transcripts / f"Calculus/{REC}.md").read_text().split("\n---\n\n")[1].strip().split("\n\n"),
         ["**Mark** [00:00]: this matters", "**Speaker 1** [00:01]: First point.", "**Mark** [00:01]: didn't follow",
          "**Mark** [00:05]: deadline", "**Speaker 1** [00:10]: Second point.", "**Mark** [01:39]: this matters"], "the Markdown")
    same([c.split("\n")[2] for c in (box.transcripts / f"Calculus/{REC}.srt").read_text().strip().split("\n\n")],
         ["Mark: this matters", "Speaker 1: First point.", "Mark: didn't follow", "Mark: deadline",
          "Speaker 1: Second point.", "Mark: this matters"], "the subtitles")


@case("fastpass", "sidecars-broken")
def sidecars_broken(box: Box):
    "Files beside the recording that cannot be read cost their own field, not the transcript, and still move with it."
    drop(box, slot=["not", "a slot"], capture={"mode": "phone"}, slides={"files": "none"})
    box.write(f"meetings/Inbox/{REC}.marks.json", '{"marks": [{"t": 1,')
    box.write(f"meetings/Inbox/{REC}.draft.json", "")
    go(box)
    data = lecture(box, f"Calculus/{REC}")
    same([k for k in ("marks", "capture", "deck", "slides", "course", "room", "meeting") if k in data], [], "fields from broken files")
    same(tree(box), sorted([f"Processed/Calculus/{REC}{e}" for e in (".m4a", ".marks.json", ".slot.json", ".capture.json", ".slides.json")]
                           + made(f"Calculus/{REC}")), "the Meetings folder")


PAGES = {"Rolling without slipping": "The contact point of the wheel has zero velocity, friction does zero work, torque turns the cylinder.",
         "Gyroscope precession": "Angular momentum rotates sideways under gravity, a spinning bicycle wheel hangs from one rope."}


@case("fastpass", "slides-attached")
def slides_attached(box: Box):
    "With a deck attached, the page being talked about is noted above the turn where the lecture moves on to it."
    drop(box, slides={"files": [{"name": "Week 5.pptx", "stored": "Week 5.pptx"}]})
    deck = box.write(f"meetings/Inbox/{REC}.slides/Week 5.pptx", "")
    with zipfile.ZipFile(deck, "w") as z:
        for i, (title, text) in enumerate(PAGES.items(), 1):
            z.writestr(f"ppt/slides/slide{i}.xml", f"<p:sld><a:t>{title}</a:t><a:t>{text}</a:t></p:sld>")
    box.plan("fluidaudiocli", {"words": [w for i, page in enumerate(PAGES.items()) for w in say(". ".join(page), i * 130)]})
    go(box)
    data = lecture(box, f"Calculus/{REC}")
    marks = [f"▸ Slides: Week 5.pptx p. {i} · {title}" for i, title in enumerate(PAGES, 1)]
    same(data.get("slides"), [{"turn": i, "marker": m} for i, m in enumerate(marks)], "slide markers")
    same([line.strip("*") for line in (box.transcripts / f"Calculus/{REC}.md").read_text().splitlines() if "▸" in line], marks, "in the Markdown")


@case("fastpass", "live-draft-used")
def live_draft_used(box: Box):
    "Words drafted while recording are waited for and used, so the model does not hear the recording a second time."
    audio = drop(box, age=0)
    pending = box.write(f"meetings/Inbox/{REC}.draft-pending", "")
    box.write(f"meetings/Inbox/{audio.name}.ready", "")
    box.write("meetings/live-draft.json", '{"complete": true}')

    def app_finishes():
        time.sleep(1.5)
        box.json(f"meetings/Inbox/{REC}.draft.json", {"model": "v2", "complete": True, "committed": 2.0, "words": [
            {"text": w, "start": a, "end": b, "guessed": False, "confidence": c} for w, a, b, c in say("Drafted by the Toolman.", 0.1, 0.4)]})
        pending.unlink()
    app = threading.Thread(target=app_finishes)
    app.start()
    go(box, classes={"Calculus": CALC + "Toulmin: Toolman\n"})
    app.join()
    same((spoken(lecture(box, f"Calculus/{REC}")), heard(box, "transcribe")), ("Drafted by the Toulmin.", []), "words, and what the model was asked")
    same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")


GOOD = {"model": "v2", "complete": True, "committed": 5.9, "words": [{"text": "cached", "start": 0.1, "end": 0.5}]}
for name, cache in {"other-model": {**GOOD, "model": "cohere-nano"}, "cut-off": {**GOOD, "complete": False}, "too-short": {**GOOD, "committed": 2.0},
                    "no-words": {**GOOD, "words": []}}.items():
    @case("fastpass", f"live-draft-{name}", args=(cache,))
    def live_draft_unusable(box: Box, cache: dict):
        "A live draft from another model, or one that misses part of the recording, is thrown away and the whole recording is heard."
        box.plan("fluidaudiocli", {"text": TALK})
        drop(box, seconds=6, draft=cache)
        go(box)
        same(spoken(lecture(box, f"Calculus/{REC}")), TALK, "the words")
        same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")


@case("fastpass", "live-draft-of-another")
def live_draft_of_another(box: Box):
    "The live draft of a lecture that is still being recorded is left alone when an earlier recording is finished."
    live = box.json("meetings/live-draft.json", {"stage": "live", "source": "meeting-7c2e.caf", "title": "Physics", "class": "Physics",
                                                 "complete": False, "words": []})
    drop(box)
    go(box)
    expect(live.exists(), "live-draft.json of the Physics lecture is gone")
    box.json("meetings/live-draft.json", {**load_json(live), "complete": True, "started_at": "2026-11-05T09:00:00"})   # just stopped
    drop(box, "Talk.m4a")
    go(box)
    expect(live.exists(), "live-draft.json of the Physics lecture is gone after a recording without a date in its name")


@case("fastpass", "back-from-processed")
def back_from_processed(box: Box):
    "A recording that is moved from Processed back to the Inbox gets its marks and room again."
    drop(box, marks=SIDES["marks"], slot=SIDES["slot"])
    go(box)
    for f in (box.transcripts / "Calculus").iterdir():
        f.unlink()
    want = [f"Processed/Calculus/{REC}.{e}" for e in ("m4a", "marks.json", "slot.json")]
    same([f for f in tree(box) if f.startswith("Processed/")], want, "what is in Processed")
    (box.meetings / want[0]).rename(box.inbox / f"{REC}.m4a")
    go(box)
    data = lecture(box, f"Calculus/{REC}")
    same((data["marks"][0]["label"], data["room"], [f for f in tree(box) if f.startswith(("Processed/", "Inbox/"))]), ("deadline", "BA 1130", want), "the transcript, and the files")


def being_recorded(seconds: range) -> bytes:
    """Sound as Lectern writes it during class, 48 kHz and 16 bit. How high it is tells which second it is."""
    wave_of = lambda hz: array.array("h", [8000 if (i * hz // 24000) % 2 else -8000 for i in range(48000)]).tobytes()
    return b"".join(wave_of(100 * (n + 1)) for n in seconds)


def second_heard(sound: array.array) -> int:
    """Which second of being_recorded a tenth of a second at 16 kHz is from, counted from 1."""
    return round(sum(a < 0 <= b for a, b in zip(sound, sound[1:])) / 10)


def live(box: Box, stretches: list, *, fast: str = "v2", first: str = ":") -> tuple[list, dict]:
    """A class of 17 s, drafted while it is recorded in windows of 10 s, one every 5 s: 0 to 10 s, 5 to 15 s, and after Stop from 10 s on. The 2.5 s at the
    end of a window are heard again in the next one, and count there. `stretches` are the words the model hears in each, timed from its start, and `first`
    is a line of zsh before each start of the model. Returns what live-draft.json said on the way, and the file at the end."""
    caf, stop, published = box.work / "meeting-7c2e.caf", box.work / "meeting-7c2e.stop", box.meetings / "live-draft.json"
    chunk = lambda name, data, size=None: name + struct.pack(">q", len(data) if size is None else size) + data
    head = b"caff\0\1\0\0" + chunk(b"desc", struct.pack(">d4sIIIII", 48000, b"lpcm", 2, 2, 1, 1, 16))
    caf.write_bytes(head + chunk(b"free", bytes(4096 - len(head) - 28)) + chunk(b"data", bytes(4), -1) + being_recorded(range(11)))
    box.write("meetings/Vocab/Calculus.txt", CALC)
    box.json("work/models.json", {"fast": fast, "accurate": "off"})
    box.plan("fluidaudiocli", {"words": stretches[0]})
    run = box.start([RUN.python, PIPELINE, "--live", caf, "--cache", box.work / "meeting-7c2e.draft.json", "--stop-file", stop, "--publish", published,
                     "--title", "Calculus", "--started-at", "2026-11-04T14:10:00-05:00", "--class", "Calculus"],
                    env={"LIVE_CHUNK_S": "5", "LIVE_HOLD_S": "1", "LIVE_POLL_S": "0.1", "TRANSCRIBE_WHEN": "soon", "FLUIDAUDIO_BIN": fluid(box, first)})

    def at(seconds: float):
        box.until(f"the first {seconds} s were not drafted", lambda: run.poll() is not None or (
            published.exists() and load_json(published)["committed"] == seconds))
        expect(run.poll() is None, f"it ended before {seconds} s were drafted: {run.said.read_text()[-400:]}")
    at(7.5)
    seen = [load_json(published)]
    box.plan("fluidaudiocli", {"words": stretches[1]})
    with open(caf, "ab") as f:
        f.write(being_recorded(range(11, 16)))
    at(12.5)
    seen.append(load_json(published))
    box.plan("fluidaudiocli", {"words": stretches[2]})
    with open(caf, "ab") as f:
        f.write(being_recorded(range(16, 17)))
    stop.touch()
    same(run.wait(20), 0, f"exit code ({run.said.read_text()[-400:]})")
    return seen, load_json(published)


@case("fastpass", "live-draft-grows")
def live_draft_grows(box: Box):
    "During class each window starts before the last one ended, no word is doubled, lost or cut where two meet, and after Stop the rest follows; the finished draft then needs no second hearing."
    seen, last = live(box, [[["Limits", 0.5, 0.9], ["come", 2.0, 2.4], ["first.", 6.7, 7.1], ["Th", 9.7, 10.0]],
                            [["first.", 1.7, 2.1], ["Then", 4.7, 5.1], ["the", 6.5, 6.7], ["rules.", 9.0, 9.4]],
                            [["the", 1.5, 1.7], ["rules.", 4.0, 4.4], ["Goodbye.", 6.2, 6.8]]], first="[[ $1 == transcribe ]] && cp $2 $HOME/$$.wav")
    said = [("Limits", 0.5), ("come", 2.0), ("first.", 6.7), ("Then", 9.7), ("the", 11.5), ("rules.", 14.0), ("Goodbye.", 16.2)]
    same([[(w["text"], round(w["start"], 2)) for w in d["words"]] for d in (*seen, last)], [said[:3], said[:5], said], "the words on the way, and after Stop")
    stretches = []
    for f in sorted(box.home.glob("*.wav"), key=lambda f: f.stat().st_mtime_ns):
        with wave.open(str(f)) as w:
            sound = array.array("h", w.readframes(w.getnframes()))
        stretches.append((second_heard(sound[800:2400]) - 1, second_heard(sound[-2400:-800])))
    same(stretches, [(0, 10), (5, 15), (10, 17)], "from where to where the model heard the recording, in seconds")
    same({k: v for k, v in last.items() if k != "words"}, {
        "schema": 1, "stage": "live", "source": "meeting-7c2e.caf", "title": "Calculus", "started_at": "2026-11-04T14:10:00-05:00", "duration": 17.0,
        "committed": 17.0, "complete": True, "engine": "parakeet", "asr_model": "v2", "class": "Calculus"}, "live-draft.json after Stop")
    same([(d["complete"], d["committed"]) for d in seen], [(False, 7.5), (False, 12.5)], "live-draft.json during class")
    drop(box, seconds=17)
    (box.work / "meeting-7c2e.draft.json").rename(box.inbox / f"{REC}.draft.json")   # what the app does after Stop
    go(box)
    same((spoken(lecture(box, f"Calculus/{REC}")), len(heard(box, "transcribe"))), (" ".join(w for w, _ in said), 3), "the transcript, and how often the model ran")


ONCE = "[[ $2 == --serve ]] && { print READY; read; print '[0.5 - 0.9]  Limits\\n[2.5 - 2.9]  rule.\\n---END---'; exit }"
for name, first, servers, others in (
        ("stays-open", ":", 1, 0), ("dies", "[[ $2 == --serve ]] && { print READY; read; exit 1 }", 0, 3),
        ("does-not-start", "[[ $2 == --serve ]] && exit 1", 0, 3), ("dies-between", ONCE, 0, 2)):
    @case("fastpass", f"live-draft-model-{name}", args=(first, servers, others))
    def live_draft_model(box: Box, first: str, servers: int, others: int):
        "The default model is loaded once for a whole class, and when it stops in the middle each stretch is heard by a new one, with nothing lost."
        cohere_ready(box)
        _, last = live(box, [[["Limits", 0.5, 0.9], ["rule.", 2.5, 2.9]]] * 3, fast="cohere-nano", first=first)
        same([(w["text"], w["start"]) for w in last["words"]], [("Limits", 0.5), ("rule.", 2.5), ("rule.", 7.5), ("rule.", 12.5)], "the words")
        same((last["complete"], last["engine"], last["asr_model"]), (True, "cohere", "cohere-nano"), "live-draft.json")
        ran = ["--serve" in args for args in heard(box, "cohere-transcribe")]
        same((sum(ran), len(ran) - sum(ran)), (servers, others), "models that stayed open, models for one stretch")


@case("fastpass", "live-draft-on-battery")
def live_draft_on_battery(box: Box):
    "Set to transcribe only when plugged in, nothing is drafted during class on battery either."
    box.plan("pmset", {"ac": False})
    caf = tone(box.work / "meeting-7c2e.caf", 6)
    (box.work / "stop").touch()
    go(box, "--live", caf, "--cache", box.work / "draft.json", "--stop-file", box.work / "stop", TRANSCRIBE_WHEN="plugged")
    same((box.calls("fluidaudiocli"), (box.work / "draft.json").exists(), tree(box)), ([], False, []), "models used, the draft, the Meetings folder")


# ---------------------------------------------------------------- names and folders


@case("fastpass", "names")
def names(box: Box):
    "Each recording is named and filed by its folder, its own name, or what was said."
    box.plan("fluidaudiocli", {"text": "Okay, so today we bake sourdough bread at home. Then we eat."})
    said = "today bake sourdough bread at home"
    for name in ("2026-11-04 14.10 Meeting.m4a", "MATH101 week 3.MP3", "2026-11-05 09.00 Guest lecture on bridges.m4a", "2026-11-06 10.00 MATH101 TUT0102.wav",
                 "Calculus/2026-11-07 11.00 New Recording 5.m4a", "One-off/2026-11-08 12.00 One-off.m4a"):
        drop(box, name)
    go(box, classes={"Calculus": CALC, "One-off": "@noclass\n"})
    want = {f"2026-11-04 14.10 {said}": (None, "unsorted", said, "2026-11-04T14:10:00"),
            "2026-11-05 09.00 Guest lecture on bridges": (None, "unsorted", "Guest lecture on bridges", "2026-11-05T09:00:00"),
            "Calculus/2026-11-06 10.00 Calculus Tutorial": ("Calculus", "class", "Calculus Tutorial", "2026-11-06T10:00:00"),
            f"Calculus/2026-11-07 11.00 Calculus – {said}": ("Calculus", "class", f"Calculus – {said}", "2026-11-07T11:00:00"),
            "Calculus/MATH101 week 3": ("Calculus", "class", "MATH101 week 3", None),
            f"One-off/2026-11-08 12.00 {said}": ("One-off", "one-off", said, "2026-11-08T12:00:00")}
    got = {f[:-5]: lecture(box, f[:-5]) for f in box.files(box.transcripts) if f.endswith(".json") and f != "index.json"}
    same({k: tuple(d[f] for f in ("class", "kind", "title", "started_at")) for k, d in got.items()}, want, "class, kind, title and start")
    same([f for f in tree(box) if f.startswith(("Processed", "Inbox"))], sorted(
        ["Processed/2026-11-04 14.10 Meeting.m4a", "Processed/2026-11-05 09.00 Guest lecture on bridges.m4a", "Processed/Calculus/MATH101 week 3.MP3",
         "Processed/Calculus/2026-11-06 10.00 MATH101 TUT0102.wav", "Processed/Calculus/2026-11-07 11.00 New Recording 5.m4a",
         "Processed/One-off/2026-11-08 12.00 One-off.m4a"]), "the recordings")


@case("fastpass", "sorted-by-what-was-said")
def sorted_by_content(box: Box):
    "A recording whose name says nothing is filed by its words, and then gets that class's corrections too."
    box.plan("fluidaudiocli", {"text": "Raleigh gives the chain rule, the derivative and the limit."})
    drop(box, "2026-11-04 14.10 Meeting.m4a")
    go(box, classes={"Calculus": "derivative\nchain rule\nlimit\nRolle: Raleigh\n", "Physics": "momentum\n"})
    stem = "Calculus/2026-11-04 14.10 Calculus – Rolle gives chain rule derivative limit"
    same(tree(box), sorted(["Processed/Calculus/2026-11-04 14.10 Meeting.m4a", *made(stem)]), "the Meetings folder")
    same(spoken(lecture(box, stem)), "Rolle gives the chain rule, the derivative and the limit.", "the words")


for name, answer, topic in (("used", {"print": {"--topic": "Chain rule practice"}}, " – Chain rule practice"),
                            ("too-long", {"print": {"--topic": "Here is a topic for this lecture: the chain rule"}}, ""),
                            ("fails", {"print": {"--topic": "Chain rule practice"}, "run": {"--topic": 1}}, "")):
    @case("fastpass", f"topic-{name}", args=(answer, topic))
    def topic(box: Box, answer: dict, topic: str):
        "The topic the naming model finds goes after the class; without a usable one the recording keeps its plain name."
        box.plan("venv-python", answer)
        box.plan("fluidaudiocli", {"text": "Today we practise the chain rule on many examples together."})
        drop(box)
        go(box, NAMER="1")
        same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}{topic}")]), "the Meetings folder")
        same(lecture(box, f"Calculus/{REC}{topic}")["title"], f"Calculus{topic}", "the title")


@case("fastpass", "naming-tools-alone")
def naming_tools(box: Box):
    "Download beside Lecture naming leaves a venv without the overnight pass's tools: lectures get their topic, and nothing takes the pass for ready."
    venv = box.write("venv/bin/python", f'#!/bin/zsh -f\nexec "{FAKES}/bin/venv-python" "$@"\n')
    venv.chmod(0o755)
    box.write("venv/lib/python3.12/site-packages/mlx_lm/__init__.py", "")
    box.plan("venv-python", {"print": {"--topic": "Chain rule practice"}})
    box.plan("fluidaudiocli", {"text": "Today we practise the chain rule on many examples together."})
    for day, setup, says, why, waits in (
            (4, {"completed": False, "notNow": True}, "finish setting up Lectern in the menu bar for an accurate version overnight",
             "no model is chosen yet", "accurate off"),
            (5, {"completed": True}, "an accurate version replaces it overnight while plugged in", f"{venv} is not complete", "accurate waits")):
        box.json("work/setup.json", setup)
        drop(box, f"2026-11-0{day} 14.10 Calculus.m4a")
        go(box, accurate="", NAMER="1", VENV_PYTHON=venv)
        same(header(box, f"Calculus/2026-11-0{day} 14.10 Calculus – Chain rule practice"), f"- Fast draft (Parakeet v2); {says}", f"the header with {setup}")
        night = go(box, "--nightly", accurate="", VENV_PYTHON=venv, NIGHT_START="0", NIGHT_END="24")
        expect(f"accurate pass skipped: {why}" in night.stdout and "download" not in night.stdout, f"the night job with {setup}: {night.stdout}")
        go(box, accurate="", VENV_PYTHON=venv)
        same(status(box)[-1], waits, f"what the watchdog reads with {setup}")
        go(box, accurate="", VENV_PYTHON=venv, ACCURATE_HOST="me@gpu")
        same(status(box)[-1], "accurate waits", f"... with a GPU machine in the night job, which does the drafts whatever {setup} says")


@case("fastpass", "topic-beside-a-stopped-install")
def topic_half_installed(box: Box):
    "After an install of the overnight tools that was stopped, a naming model that is here still names lectures, and nothing is added to those tools."
    venv = box.write("venv/bin/python", f'#!/bin/zsh -f\nexec "{FAKES}/bin/venv-python" "$@"\n')
    venv.chmod(0o755)
    box.write("venv/.installing", "")
    box.plan("venv-python", {"print": {"--topic": "Chain rule practice"}})
    box.plan("fluidaudiocli", {"text": "Today we practise the chain rule on many examples together."})
    drop(box)
    go(box, NAMER="1", VENV_PYTHON=venv)
    same((tree(box), [c["argv"][1:] for c in box.calls("venv-python")]),
         (sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC} – Chain rule practice")]), [["--topic"]]), "the Meetings folder, and how the namer was asked")


UNICODE = "2026-11-04 14.10 線形代数 – Räume & “Körper” 🎲"


@case("fastpass", "name-in-any-script")
def any_script(box: Box):
    "A name in Japanese, with quotes and an emoji, comes through whole, also with the bare environment launchd gives."
    box.plan("fluidaudiocli", {"text": "Der Kern ist ein Unterraum. 次は行列です。"})
    drop(box, f"{UNICODE}.m4a", marks={"marks": [{"t": 1, "label": "verpaßt"}]})
    go(box, classes={"線形代数": "@match: LinAlg\n"}, LANG=None, PYTHONUTF8=None)
    stem = f"線形代数/{UNICODE}"
    same(tree(box), sorted([f"Processed/{stem}.m4a", f"Processed/{stem}.marks.json", *made(stem)]), "the Meetings folder")
    data = lecture(box, stem)
    same((data["class"], data["audio"], spoken(data), data["marks"][0]["label"]),
         ("線形代数", f"Processed/{stem}.m4a", "Der Kern ist ein Unterraum. 次は行列です。", "verpaßt"), "the JSON")
    same(load_json(box.transcripts / "index.json")["lectures"][0]["md"], f"{stem}.md", "the catalog")


@case("fastpass", "named-in-another-language")
def named_in_german(box: Box):
    "A recording without a name gets one from what was said, spelled as it was said, in any language the draft model knows."
    box.plan("fluidaudiocli", {"text": "Heute prüfen wir gekoppelte Schwingungen. Danach Pause."})
    drop(box, "2026-11-04 14.10 Meeting.m4a")
    go(box)
    same(tree(box), sorted(["Processed/2026-11-04 14.10 Meeting.m4a", *made("2026-11-04 14.10 Heute prüfen wir gekoppelte Schwingungen")]), "the Meetings folder")


@case("fastpass", "named-in-japanese")
def named_in_japanese(box: Box):
    "A language without spaces gives a name of a few words too, not none and not the whole sentence, and the naming model gets to read it."
    box.plan("fluidaudiocli", {"text": "今日は線形代数の固有値について話します、そして行列の対角化も説明します。次は行列です。"})
    drop(box, "2026-11-04 14.10 Meeting.m4a")
    go(box)
    name = "2026-11-04 14.10 今日は線形代数の固有値について話します"
    same(tree(box), sorted(["Processed/2026-11-04 14.10 Meeting.m4a", *made(name)]), "the Meetings folder")
    box.plan("venv-python", {"print": {"--topic": "固有値と対角化"}})
    drop(box, "2026-11-05 14.10 Meeting.m4a")
    go(box, NAMER="1")
    same([f for f in tree(box) if "11-05" in f and f.endswith(".md")], ["Transcripts/2026-11-05 14.10 固有値と対角化.md"], "with the naming model")
    box.plan("venv-python", {"print": {"--topic": "二次方程式の解の公式と判別式"}})   # the longest that namer.py gives
    drop(box, "2026-11-06 14.10 Meeting.m4a")
    go(box, NAMER="1")
    same([f for f in tree(box) if "11-06" in f and f.endswith(".md")], ["Transcripts/2026-11-06 14.10 二次方程式の解の公式と判別式.md"], "with a long topic")


@case("fastpass", "accent-spelled-two-ways")
def accents(box: Box):
    "The Mac spells é as e and an accent, other systems as one character: a recording finds its class either way, by name or nickname, and its name is not doubled."
    for day, (listed, file) in enumerate((("NFD", "NFC"), ("NFC", "NFD"), ("NFC", "NFC"), ("NFD", "NFD")), 1):
        for hour, title in (("09", "Économie"), ("14", "Méca"), ("16", "Économie politique")):
            drop(box, unicodedata.normalize(file, f"2026-11-0{day} {hour}.10 {title}.m4a"))
        vocab = {unicodedata.normalize(listed, k): unicodedata.normalize(listed, v) for k, v in
                 (("Économie", "marché\n"), ("Physique", "@match: Méca\n"))}
        for old in (box.meetings / "Vocab").glob("*.txt"):
            old.unlink()   # writing over it would keep the spelling of its name
        go(box, classes=vocab)
        got = [load_json(p) for p in sorted(box.transcripts.rglob(f"2026-11-0{day}*.json"), key=lambda p: p.name)]
        same([unicodedata.normalize("NFC", d["class"] or "unsorted") for d in got], ["Économie", "Physique", "Économie"], f"classes, list {listed}, file {file}")
        same([unicodedata.normalize("NFC", p.stem) for p in sorted(box.transcripts.rglob(f"2026-11-0{day}*.md"), key=lambda p: p.name)],
             [f"2026-11-0{day} 09.10 Économie", f"2026-11-0{day} 14.10 Physique", f"2026-11-0{day} 16.10 Économie politique"], f"names, list {listed}, file {file}")


for length in (200, 240, 251):
    @case("fastpass", f"name-of-{length}-letters", args=(length,))
    def long_name(box: Box, length: int):
        "However long its name, a recording is transcribed whole or kept in Failed, you are told, and the next one is still done."
        drop(box, REC.ljust(length, "x") + ".m4a")
        drop(box, "2026-11-05 14.10 Calculus.m4a")
        done = go(box, ok=None)
        kinds = sorted((Path(f).parts[0], Path(f).suffix) for f in tree(box) if "xxx" in f)
        expect(kinds in ([("Failed", ".m4a")], [("Processed", ".m4a")] + [("Transcripts", e) for e in WHOLE]), f"its files: {kinds}")
        same((done.returncode, len(notices(box)), notices(box)[1:]), (0, 2, [notice("Meeting transcribed", "2026-11-05 14.10 Calculus")]),
             "exit code, how many notifications, and the last one")


# ---------------------------------------------------------------- when it runs, and what it leaves alone


@case("fastpass", "twice")
def twice(box: Box):
    "A second recording with the same name gets a number, and nothing of the first is overwritten."
    box.plan("fluidaudiocli", {"text": "The first hour."})
    drop(box, marks={"marks": [{"t": 1, "label": "deadline"}]})
    go(box)
    first = {f: (box.meetings / f).read_bytes() for f in tree(box) if "index" not in f}
    box.plan("fluidaudiocli", {"text": "The second hour."})
    drop(box, f"Calculus/{REC}.m4a", seconds=3, marks={"marks": [{"t": 2, "label": "this matters"}]})
    go(box)
    second = f"Calculus/{REC} (2)"
    same(tree(box), sorted([*first, f"Processed/{second}.m4a", f"Processed/{second}.marks.json", *made(second)]), "the Meetings folder")
    same({f: (box.meetings / f).read_bytes() for f in first}, first, "the first recording and transcript")
    a, b = lecture(box, f"Calculus/{REC}"), lecture(box, second)
    same((spoken(b), b["audio"], b["marks"][0]["label"], b["id"] == a["id"]),
         ("The second hour.", f"Processed/{second}.m4a", "this matters", False), "the second transcript")


@case("fastpass", "still-arriving")
def still_arriving(box: Box):
    "A file that is still being copied is left alone until it stops growing, while a finished one goes ahead, all in one run."
    drop(box, "2026-11-04 09.00 Calculus.wav")
    whole = tone(box.root / "source.wav", 8).read_bytes()
    arriving = box.inbox / f"{REC}.wav"
    arriving.write_bytes(whole[:4096])

    def copy():
        step = len(whole) // 22
        for at in range(4096, len(whole), step):
            time.sleep(0.2)
            with open(arriving, "ab") as f:
                f.write(whole[at:at + step])
    copying = threading.Thread(target=copy)
    copying.start()
    go(box, SETTLE_SECONDS="3")
    copying.join()
    same(tree(box), sorted([f"Processed/Calculus/{REC}.wav", "Processed/Calculus/2026-11-04 09.00 Calculus.wav",
                            *made(f"Calculus/{REC}", "Calculus/2026-11-04 09.00 Calculus")]), "the Meetings folder")
    same((box.meetings / f"Processed/Calculus/{REC}.wav").read_bytes() == whole, True, "the whole file was there when it was taken")
    same(round(lecture(box, f"Calculus/{REC}")["duration"]), 8, "seconds transcribed")
    same(notices(box), [notice("Meeting transcribed", n) for n in ("2026-11-04 09.00 Calculus", REC)], "notifications")


@case("fastpass", "ready-marker")
def ready_marker(box: Box):
    "A recording Lectern has just saved is not made to wait for the file to settle."
    audio = drop(box, age=0)
    box.write(f"meetings/Inbox/{audio.name}.ready", "")
    go(box, SETTLE_SECONDS="60")
    same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")


@case("fastpass", "dated-in-the-future")
def future_date(box: Box):
    "A recorder whose clock is a day ahead does not keep its recording in the Inbox."
    drop(box, age=-86400)
    go(box, SETTLE_SECONDS="2")
    same(box.files(box.inbox), [], "still in the Inbox")


@case("fastpass", "still-arriving-from-the-future")
def future_arriving(box: Box):
    "A recording dated in the future that is still being copied is not taken before the whole of it is there."
    whole = tone(box.root / "source.wav", 8).read_bytes()
    arriving, ahead = box.inbox / f"{REC}.wav", (time.time() + 86400,) * 2

    def copy():
        for at in range(0, len(whole), len(whole) // 20):
            with open(arriving, "ab") as f:
                f.write(whole[at:at + len(whole) // 20])
            os.utime(arriving, ahead)
            time.sleep(0.2)
    copying = threading.Thread(target=copy)
    copying.start()
    box.until("the copy did not start", arriving.exists)
    go(box, SETTLE_SECONDS="3")
    copying.join()
    same(box.files(box.inbox), [], "still in the Inbox")
    same((box.meetings / f"Processed/Calculus/{REC}.wav").read_bytes() == whole, True, "the whole file was there when it was taken")


@case("fastpass", "written-to-while-the-inbox-is-read")
def written_meanwhile(box: Box):
    "A recording that grows between the start of a run and the look at its date is still arriving, and is left alone."
    drop(box, age=600)
    ready = box.python("""import time, transcribe_meetings as t
real = t.inbox_entries
def entries():
    found = list(real())
    time.sleep(0.05)
    for p in found:
        with open(p, "ab") as f: f.write(b"more")
    return found
t.inbox_entries = entries
files, wait = t.pending_files()
out([[p.name for p in files], wait > 0])""", env={"SETTLE_SECONDS": "60"})
    same(ready, [[], True], "what is ready, and whether the run waits for the rest")


ALWAYS, NEVER = {"NIGHT_START": "0", "NIGHT_END": "24"}, {"NIGHT_START": "0", "NIGHT_END": "0"}   # so the clock decides nothing
for name, runs, ac, env in (("soon-on-battery", True, False, {"TRANSCRIBE_WHEN": "soon"}),
                            ("plugged-on-battery", False, False, {"TRANSCRIBE_WHEN": "plugged"}),
                            ("plugged-on-power", True, True, {"TRANSCRIBE_WHEN": "plugged", **NEVER}),
                            ("older-power-setting", False, False, {"ONLY_ON_AC": "1", "TRANSCRIBE_WHEN": "soon"}),
                            ("overnight-by-day", False, True, {"TRANSCRIBE_WHEN": "overnight", **NEVER}),
                            ("overnight-on-battery", False, False, {"TRANSCRIBE_WHEN": "overnight", **ALWAYS}),
                            ("overnight-at-night", True, True, {"TRANSCRIBE_WHEN": "overnight", **ALWAYS})):
    @case("fastpass", f"when-{name}", args=(runs, ac, env))
    def when(box: Box, runs: bool, ac: bool, env: dict):
        "Recordings are transcribed only when the setting allows it; until then they wait in the Inbox, and the watchdog can see them."
        box.plan("pmset", {"ac": ac})
        drop(box)
        go(box, **env)
        if runs:
            same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")
        else:
            same(tree(box), [f"Inbox/{REC}.m4a", "Transcripts/index.json"], "the Meetings folder")
            night = ["overnight"] if env["TRANSCRIBE_WHEN"] == "overnight" else []
            same(status(box), [*night, f"inbox {(box.inbox / f'{REC}.m4a').stat().st_ctime:.0f} {REC}.m4a", "accurate off"], "what the watchdog reads")
        same((len(box.calls("fluidaudiocli")) > 0, len(notices(box))), (runs, int(runs)), "models used, notifications")


for name, runs, hour in (("night", True, 3), ("day", False, 14)):
    @case("fastpass", f"drafts-only-overnight-by-{name}", args=(runs, hour))
    def drafts_only_overnight(box: Box, runs: bool, hour: int):
        "With Overnight for the draft and Fast drafts only after it, a recording is transcribed the next night and not by day."
        ahead = (hour - datetime.now(timezone.utc).hour + 12) % 24 - 12
        off = {"CLASSIFIER": "rules", "NOTES": "0"}
        drafts = {**off, "TRANSCRIBE_WHEN": "overnight", "ONLY_ON_AC": "1"}
        # The two agents as Lectern writes them for these choices.
        for agent, settings in (("", drafts), (".nightly", {**off, **NEVER})):
            path = box.agents / f"com.{os.environ['USER']}.meeting-transcriber{agent}.plist"
            path.write_bytes(plistlib.dumps({"EnvironmentVariables": settings}))
        box.plan("pmset", {"ac": True})
        drop(box)
        go(box, **drafts, TZ=f"Etc/GMT{-ahead:+d}" if ahead else "UTC")
        same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]) if runs
             else [f"Inbox/{REC}.m4a", "Transcripts/index.json"], "the Meetings folder")


def status(box: Box) -> list[str]:
    """What the watchdog reads after a run, without the line that says when it was."""
    return (box.caches / "meeting-transcriber.status").read_text().splitlines()[1:]


@case("fastpass", "named-file")
def named_file(box: Box):
    "A file named on the command line is transcribed whatever the power setting says, and stays where it is with everything beside it."
    box.plan("pmset", {"ac": False})
    audio = tone(box.root / "Downloads" / f"{REC}.m4a", 2)
    box.json(f"Downloads/{REC}.marks.json", {"marks": [{"t": 1, "label": "deadline"}]})
    go(box, audio, TRANSCRIBE_WHEN="overnight", **NEVER)
    same(box.files(box.root / "Downloads"), [f"{REC}.m4a", f"{REC}.marks.json"], "the folder it came from")
    same(tree(box), made(f"Calculus/{REC}"), "the Meetings folder")
    data = lecture(box, f"Calculus/{REC}")
    same((data["audio"], [m["label"] for m in data["marks"]]), (str(audio), ["deadline"]), "where the JSON finds the sound, and the marks")


@case("fastpass", "lands-while-busy")
def lands_while_busy(box: Box):
    "A recording that lands during a run is transcribed by that run; the second run launchd starts leaves both alone."
    box.plan("fluidaudiocli", {"text": TALK, "sleep": 1})
    drop(box)
    box.write("meetings/Vocab/Calculus.txt", CALC)
    first = box.start([RUN.python, PIPELINE], env={"MODEL_FAST": "v2", "MODEL_ACCURATE": "off"})
    box.until("the first run did not start", lambda: box.calls("fluidaudiocli"))
    drop(box, "2026-11-05 14.10 Calculus.m4a")
    same((go(box, classes={}).stdout, first.poll()), ("", None), "what the second run says, while the first goes on")
    same(first.wait(40), 0, "exit code of the first run")
    same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", "Processed/Calculus/2026-11-05 14.10 Calculus.m4a",
                            *made(f"Calculus/{REC}", "Calculus/2026-11-05 14.10 Calculus")]), "the Meetings folder")
    same(notices(box), [notice("Meeting transcribed", n) for n in (REC, "2026-11-05 14.10 Calculus")], "notifications")


@case("fastpass", "named-file-while-busy", known="a file named on the command line during another run is not transcribed, with exit code 0 and no word about it")
def named_while_busy(box: Box):
    "Asked for a file while another run is going, it either transcribes the file or says that it did not."
    box.plan("fluidaudiocli", {"sleep": 3})
    drop(box)
    box.start([RUN.python, PIPELINE], env={"MODEL_FAST": "v2", "TMPDIR": box.root})
    box.until("the first run did not start", lambda: box.calls("fluidaudiocli"))
    done = go(box, tone(box.root / "Downloads/2026-11-05 14.10 Calculus.m4a", 2), ok=None)
    expect(done.returncode or done.stdout or done.stderr or (box.transcripts / "Calculus/2026-11-05 14.10 Calculus.md").exists(),
           "exit code 0, no output, no transcript")


# ---------------------------------------------------------------- when something goes wrong

SIDES = {"marks": {"marks": [{"t": 1, "label": "deadline"}]}, "slot": SLOT, "capture": CAPTURE,
         "slides": {"files": [{"name": "Week 5.pdf", "stored": "Week 5.pdf"}]}, "draft": {"model": "v3", "complete": True, "words": []}}
OFFLINE = {"HTTPS_PROXY": "http://127.0.0.1:9"}


@case("fastpass", "cloud-client-refuses")
def cloud_client_refuses(box: Box):
    "While the cloud client for drafts takes nothing, recordings wait in the Inbox with everything beside them. It is asked once a run, and nothing notifies. Then they are done."
    beside = drop_all(box)
    drop(box, "2026-11-05 14.10 Calculus.m4a")
    why = "blocked Deepgram (nova-3) takes no recordings now, so they wait in the Inbox. Check its API key in Settings → Models."
    with Cloud(box, [401, 401, TALK]) as service:
        box.json("work/cloud-clients.json", {**load_json(box.work / "cloud-clients.json"), "draft": "dg", "accurate": None})
        for n in (1, 2):
            go(box)
            same(tree(box), sorted([f"Inbox/{f}" for f in beside] + ["Inbox/2026-11-05 14.10 Calculus.m4a", "Transcripts/index.json"]), f"the Meetings folder after run {n}")
            same((len(service.asked), status(box)[0], notices(box)), (n, why, []), f"times asked, the status and the notifications after run {n}")
        # On battery this Mac may not transcribe. It tries nothing, so the reason is still the same.
        box.plan("pmset", {"ac": False})
        go(box, TRANSCRIBE_WHEN="plugged")
        same((len(service.asked), status(box)[0]), (2, why), "times asked and the status on battery")
        go(box)
    same([f for f in tree(box) if f.startswith(("Inbox/", "Failed/"))], [], "left in the Inbox, or failed")
    same(lecture(box, f"Calculus/{REC}")["marks"][0]["label"], "deadline", "the mark made in class")
    expect(not any(line.startswith("blocked") for line in status(box)), f"the status still says it is blocked: {status(box)}")


def drop_all(box: Box) -> dict[str, bytes]:
    """A recording with every kind of file that can lie beside it. {name in the Inbox: what is in it}"""
    audio = drop(box, **SIDES)
    box.write(f"meetings/Inbox/{REC}.slides/Week 5.pdf", "not a real PDF")
    box.write(f"meetings/Inbox/{audio.name}.ready", "")
    return {f: (box.inbox / f).read_bytes() for f in box.files(box.inbox)}


def works_now(box: Box, fast: str, beside: dict[str, bytes]) -> None:
    """The next run makes the transcript, with all that lay beside the recording."""
    box.plan("fluidaudiocli", {"text": TALK})
    go(box, fast=fast)
    same(tree(box), sorted([f"Processed/Calculus/{f}" for f in beside if not f.endswith((".ready", ".draft.json"))] + made(f"Calculus/{REC}")),
         "the Meetings folder after the second try")
    data = lecture(box, f"Calculus/{REC}")
    same((spoken(data), data["marks"][0]["label"], data["room"], data["deck"]), (TALK, "deadline", "BA 1130", ["Week 5.pdf"]), "the transcript")


for name, fast, plan, why, *part in (("model-breaks", "v2", {"fail": {"transcribe": "out of memory"}}, "fluidaudiocli transcribe failed:\\nout of memory"),
                              ("model-breaks-and-only-the-recording-is-put-back", "v2", {"fail": {"transcribe": "out of memory"}}, "fluidaudiocli transcribe failed:\\nout of memory", False),
                              ("speaker-model-breaks", "v2", {"fail": {"process": "bad \"model\""}}, 'fluidaudiocli process failed:\\nbad \\"model\\"'),
                              ("nothing-heard", "v2", {"words": []}, "no speech recognised"),
                              ("nothing-heard-cohere", "cohere-nano", {"words": []}, "Cohere Transcribe returned no word timestamps")):
    @case("fastpass", name, args=(fast, plan, why, not part))
    def fails(box: Box, fast: str, plan: dict, why: str, all_of_it: bool):
        "The recording goes to Failed with everything beside it, no half transcript is left, you are told why, and put back in the Inbox it works."
        models_here(box)
        box.plan("fluidaudiocli", plan)
        beside = drop_all(box)
        go(box, fast=fast, **OFFLINE)
        same(tree(box), sorted([f"Failed/{f}" for f in beside] + ["Transcripts/index.json"]), "the Meetings folder")
        same(notices(box), [notice("Meeting transcription failed", f"{REC}.m4a: {why}")], "notifications")
        same((load_json(box.transcripts / "index.json")["lectures"], status(box), box.calls("launchctl")), ([], ["accurate off"], []),
             "the catalog, what the watchdog reads, and the accurate pass")
        same({f: (box.meetings / "Failed" / f).read_bytes() for f in beside}, beside, "the files in Failed")
        same({f: d["reason"] for f, d in load_json(box.caches / "meeting-transcriber-failed.json").items()},
             {f"{REC}.m4a": why.replace("\\n", " ").replace('\\"', '"')}, "the reason Activity shows")
        for f in (box.meetings / "Failed").iterdir():
            if all_of_it or f.name == f"{REC}.m4a":
                f.rename(box.inbox / f.name)
        works_now(box, fast, beside)


@case("fastpass", "model-not-downloaded")
def no_model(box: Box):
    "Without its model a recording waits in the Inbox with everything beside it, the status says why and nothing claims it failed. Then it works."
    beside = drop_all(box)
    drop(box, "2026-11-05 14.10 Calculus.m4a")
    for _ in range(2):
        go(box, fast="cohere-nano", **OFFLINE)
    same(tree(box), sorted([f"Inbox/{f}" for f in beside] + ["Inbox/2026-11-05 14.10 Calculus.m4a", "Transcripts/index.json"]), "the Meetings folder")
    same({f: (box.inbox / f).read_bytes() for f in beside}, beside, "the files in the Inbox")
    same(notices(box), [], "notifications")
    same([re.sub(r" \d+ ", " ", line) for line in status(box)],
         ["blocked The speech model is not on this Mac yet, so recordings wait in the Inbox. Lectern needs the internet once to download it.",
          f"inbox {REC}.m4a", "inbox 2026-11-05 14.10 Calculus.m4a", "accurate off"], "what the watchdog and the app read")
    (box.inbox / "2026-11-05 14.10 Calculus.m4a").unlink()
    # The next runs come on battery, when this Mac may not transcribe. They try nothing, so the reason is still the same.
    box.plan("pmset", {"ac": False})
    on_battery = lambda: go(box, fast="cohere-nano", TRANSCRIBE_WHEN="plugged", **OFFLINE) and [line for line in status(box) if line.startswith("blocked ")]
    why = [line for line in status(box) if line.startswith("blocked ")]
    same((on_battery(), on_battery()), (why, why), "the reason after two runs on battery")
    expect(not (cohere_ready(box) / ".downloading").exists(), "a download that got no answer says that it has begun")
    models_here(box)
    same(on_battery(), [], "the reason once the model is here")
    full = "blocked This Mac's disk is too full to transcribe, so recordings wait in the Inbox."
    box.write("caches/meeting-transcriber.status", f"# now\n{full}\n")
    same(on_battery(), [full], "the reason with the model here and the disk full")
    works_now(box, "cohere-nano", beside)
    expect(not any(line.startswith("blocked") for line in status(box)), f"the status still says it is blocked: {status(box)}")
    box.write("caches/meeting-transcriber.status", f"# now\n{full}\n")
    same(on_battery(), [], "the reason once no recording waits")


@case("fastpass", "no-room-for-the-model")
def no_room(box: Box):
    "Without room for its model the speech tool is not started, the recording waits in the Inbox, and the status says why."
    box.draft_model = False
    drop(box)
    box.write("meetings/Vocab/Calculus.txt", CALC)
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    box.plan("fluidaudiocli", {"text": TALK})
    box.python("""import shutil
import transcribe_meetings as t
real = shutil.disk_usage
shutil.disk_usage = lambda where: real(where)._replace(free=600_000_000)
sys.argv[0] = "transcribe_meetings.py"
t.main()""", env={"CLASSIFIER": "rules", "NOTES": "0", "DIARIZER": "pyannote", "EMBED_BIN": "/usr/bin/false"})
    same(tree(box), [f"Inbox/{REC}.m4a", "Transcripts/index.json"], "the Meetings folder")
    expect("transcribe" not in [c["argv"][0] for c in box.calls("fluidaudiocli")], "the speech tool was started, and fetches its model")
    same(status(box)[0], "blocked The speech model is not on this Mac yet, so recordings wait in the Inbox. This Mac's disk is too full to download it.", "the status")


@case("fastpass", "model-gone-halfway")
def model_gone(box: Box):
    "When the model goes missing between two recordings the second waits, and the accurate pass is woken for the first."
    models_here(box)
    drop(box)
    drop(box, "2026-11-05 14.10 Calculus.m4a")
    box.plan("fluidaudiocli", {"text": TALK})
    once = f'[[ $1 == transcribe && -e {box.root}/once ]] && {{ rm -rf {box.root}/fluid-models/parakeet-tdt-0.6b-v2; print -u2 "Model file not found"; exit 1 }}; [[ $1 == transcribe ]] && touch {box.root}/once'
    go(box, accurate="cohere2", FLUIDAUDIO_BIN=fluid(box, once), **OFFLINE)
    same((sum(f.startswith("Inbox/") for f in tree(box)), sum(f.startswith("Processed/") for f in tree(box)), [c["argv"][0] for c in box.calls("launchctl")]),
         (1, 1, ["kickstart"]), "recordings that wait, that are done, and the accurate pass")


@case("fastpass", "unreadable-files")
def unreadable(box: Box):
    "An empty file, a cut-off one and one that is no sound go to Failed, each reported once and none over an older one, and the good one is still done."
    whole = drop(box, "2026-11-04 09.00 cut off.m4a", 5)
    whole.write_bytes(whole.read_bytes()[:-3000])
    (box.inbox / "2026-11-04 08.00 empty.m4a").touch()
    box.write("meetings/Inbox/2026-11-04 10.00 letter.mp3", "Dear reader, this is a letter and not a recording. " * 40)
    older = box.write("meetings/Failed/2026-11-04 08.00 empty.m4a", "an older failure")
    for f in box.inbox.iterdir():
        os.utime(f, (time.time() - 600,) * 2)
    drop(box)
    go(box)
    same(tree(box), sorted(["Failed/2026-11-04 08.00 empty.m4a", "Failed/2026-11-04 08.00 empty (2).m4a", "Failed/2026-11-04 09.00 cut off.m4a",
                            "Failed/2026-11-04 10.00 letter.mp3", f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")
    same(older.read_text(), "an older failure", "the older failure")
    same([re.sub(r": ffmpeg .*?(?=\" with)", "", n) for n in notices(box)],
         [notice("Meeting transcription failed", n) for n in ("2026-11-04 08.00 empty.m4a", "2026-11-04 09.00 cut off.m4a", "2026-11-04 10.00 letter.mp3")]
         + [notice("Meeting transcribed", REC)], "notifications")


@case("fastpass", "disk-full")
def disk_full(box: Box):
    "When the transcript does not fit on the disk no part of it is left, and once there is room the recording is done under its own name."
    cohere_ready(box)
    box.plan("fluidaudiocli", {"words": say(" ".join(f"word{i}" for i in range(1500)))})   # one word 1500 times would be a loop, which goes
    drop(box)
    go(box, fast="cohere-nano", kb=100)
    same([f for f in tree(box) if f.startswith("Failed/")], [f"Failed/{REC}.m4a"], "in Failed")
    (box.meetings / f"Failed/{REC}.m4a").rename(box.inbox / f"{REC}.m4a")
    go(box, fast="cohere-nano")
    same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder after the second try")


for name, breaks in (("the-sound", "command_failed(['ffmpeg', '-i'], subprocess.CompletedProcess([], 1, '', 'audio.wav: No space left on device'))"),
                     ("the-transcript", "OSError(errno.ENOSPC, 'No space left on device')")):
    @case("fastpass", f"no-room-for-{name}", args=(name, breaks))
    def no_room(box: Box, name: str, breaks: str):
        "While the disk is full, recordings wait in the Inbox with everything beside them and the status says why. Nothing goes to Failed, and nothing notifies."
        models_here(box)
        beside = drop_all(box)
        drop(box, "2026-11-05 14.10 Calculus.m4a")
        box.write("meetings/Vocab/Calculus.txt", CALC)
        box.json("work/models.json", {"fast": "v2", "accurate": "off"})
        box.plan("fluidaudiocli", {"text": TALK})
        for _ in range(2):
            box.python(f"""import errno, subprocess
import transcribe_meetings as t
def full(*_, **__):
    raise t.{breaks}
t.{'to_wav' if name == 'the-sound' else 'save'} = full
sys.argv[0] = "transcribe_meetings.py"
t.main()""".replace("t.OSError", "OSError"), env={"CLASSIFIER": "rules", "NOTES": "0", "DIARIZER": "pyannote", "EMBED_BIN": "/usr/bin/false"})
        same(tree(box), sorted([f"Inbox/{f}" for f in beside] + ["Inbox/2026-11-05 14.10 Calculus.m4a", "Transcripts/index.json"]), "the Meetings folder")
        same((status(box)[0], notices(box)), ("blocked This Mac's disk is too full to transcribe, so recordings wait in the Inbox.", []), "the status, and notifications")
        (box.inbox / "2026-11-05 14.10 Calculus.m4a").unlink()
        works_now(box, "v2", beside)
        expect(not any(line.startswith("blocked") for line in status(box)), f"the status still says it is blocked: {status(box)}")


@case("fastpass", "locked-in-finder")
def locked(box: Box):
    "A recording and a text file beside it that are locked in Finder become a lecture like any other."
    drop(box)
    text = box.write(f"meetings/Inbox/{REC}.txt", "Speaker 1  00:00\nToday we begin.\n")
    for f in (box.inbox / f"{REC}.m4a", text):
        os.chflags(f, stat.UF_IMMUTABLE)
    go(box)
    same([f for f in tree(box) if f.startswith(("Inbox/", "Failed/"))], [], "left in the Inbox, or failed")
    expect(f"Processed/Calculus/{REC}.m4a" in tree(box), tree(box))
    same(len([f for f in tree(box) if re.fullmatch(r"Transcripts/Calculus/[^/]*\.json", f)]), 1, "lectures")


@case("fastpass", "locked-in-finder-and-fails")
def locked_and_fails(box: Box):
    "A recording and a text file beside it that are locked in Finder go to Failed when the model breaks, and do not come round again."
    models_here(box)
    box.plan("fluidaudiocli", {"fail": {"transcribe": "out of memory"}})
    for f in (drop(box), box.write(f"meetings/Inbox/{REC}.txt", "Speaker 1  00:00\nToday we begin.\n")):
        os.chflags(f, stat.UF_IMMUTABLE)
    go(box)
    same(tree(box), [f"Failed/{REC}.m4a", f"Failed/{REC}.txt", "Transcripts/index.json"], "the Meetings folder")


@case("fastpass", "not-recordings")
def not_recordings(box: Box):
    "Other files in the Inbox are left alone and not reported, and a recording iCloud has not fetched yet is asked for and counted as waiting."
    for name in ("syllabus.pdf", "Week 5.key", ".hidden.m4a", "Calculus/notes.txt", "song.m4a.download", f".{REC}.m4a.icloud"):
        box.write(f"meetings/Inbox/{name}", "x")
    box.write("bin/brctl", f"#!/bin/zsh -f\nprint -r -- \"$@\" >> {box.root}/brctl.txt\n").chmod(0o755)
    before = box.files(box.inbox)
    go(box, SETTLE_SECONDS="0", PATH=f"{box.root}/bin:{box.env['PATH']}")
    same(tree(box), sorted([f"Inbox/{f}" for f in before] + ["Transcripts/index.json"]), "the Meetings folder")
    same((box.root / "brctl.txt").read_text(), f"download {box.inbox}/{REC}.m4a\n", "asked of iCloud")
    same((notices(box), [re.sub(r" \d+ ", " ", line) for line in status(box)]), ([], [f"inbox {REC}.m4a", "accurate off"]), "notifications and status")


@case("fastpass", "killed-halfway")
def killed_halfway(box: Box):
    "When the Mac goes down in the middle of a recording, it is still in the Inbox with everything beside it, and the next run does it."
    box.plan("fluidaudiocli", {"sleep": 30})
    drop(box, marks=SIDES["marks"])
    before = tree(box)
    run = box.start([RUN.python, PIPELINE], env={"MODEL_FAST": "v2", "TMPDIR": box.root})   # what a killed run leaves stays in the sandbox
    box.until("the model was not started", lambda: box.calls("fluidaudiocli"))
    box.stop(run)
    same(tree(box), before, "the Meetings folder after the crash")
    box.plan("fluidaudiocli", {"text": TALK})
    go(box)
    same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", f"Processed/Calculus/{REC}.marks.json", *made(f"Calculus/{REC}")]), "the Meetings folder")
    same(spoken(lecture(box, f"Calculus/{REC}")), TALK, "the words")


@case("fastpass", "quiet")
def quiet(box: Box):
    "Asked not to notify, it only speaks up about a recording that failed."
    drop(box)
    drop(box, "2026-11-05 14.10 Calculus.m4a").write_bytes(b"")
    os.utime(box.inbox / "2026-11-05 14.10 Calculus.m4a", (0, 0))
    go(box, "--no-notify")
    same([re.sub(r": .*", "", n) for n in notices(box)], ['display notification "2026-11-05 14.10 Calculus.m4a'], "notifications")


@case("fastpass", "no-program")
def no_program(box: Box):
    "Without the speech program the run fails, where the watchdog sees it, and the recordings stay in the Inbox."
    drop(box)
    go(box, FLUIDAUDIO_BIN=box.root / "gone", ok=False)
    same(tree(box), [f"Inbox/{REC}.m4a"], "the Meetings folder")


@case("fastpass", "no-meetings-folder")
def no_meetings(box: Box):
    "A missing Meetings folder is made anew, empty; one on a drive that is not there is an error, not a silent success."
    shutil.rmtree(box.meetings)
    go(box, classes={})
    same(sorted(p.name for p in box.meetings.iterdir()), ["Inbox", "Processed", "Transcripts", "Vocab"], "folders")
    same((tree(box), load_json(box.transcripts / "index.json")["lectures"], notices(box)), (["Transcripts/index.json"], [], []), "files, catalog, notifications")
    (box.root / "drive").mkdir(mode=0o555)
    go(box, classes={}, MEETINGS_DIR=box.root / "drive/Meetings", ok=False)


@case("fastpass", "notification-in-any-script")
def notification_script(box: Box):
    "A lecture named with its topic, which Lectern puts after a dash, is announced like any other."
    drop(box, "2026-11-04 14.10 Calculus – Chain rule.m4a")
    go(box)
    same(notices(box), [notice("Meeting transcribed", "2026-11-04 14.10 Calculus – Chain rule")], "the AppleScript")


@case("fastpass", "notification-with-quotes")
def notification_quotes(box: Box):
    "Quotes, backslashes and other letters in a name reach AppleScript as they are, and nothing in a name is run as a script."
    name = '2026-11-04 14.10 Calculus "limit" \\ é \' & (do shell script "touch x") & "'
    drop(box, f"{name}.m4a")
    go(box)
    escaped = name.replace("\\", "\\\\").replace('"', '\\"')   # the two that mean something between AppleScript's quotes
    same([unicodedata.normalize("NFC", s) for s in notices(box)], [f'display notification "{escaped}" with title "Meeting transcribed"'], "the AppleScript")


# ---------------------------------------------------------------- the catalog, the course folder, and files that came along


@case("fastpass", "catalog")
def catalog(box: Box):
    "index.json lists every current lecture, newest first, keeps what others wrote in it, and is made anew when it is damaged; drafts are in the status file."
    old = {"id": "abc", "class": "Physics", "engine": "cohere-asr", "quality": {"rating": "fair"}, "alternate_of": "other", "turns": []}
    for name in ("2026-10-01 09.00 Physics", "2026-10-01 09.00 Physics.fast"):
        box.json(f"meetings/Transcripts/Physics/{name}.json", old)
    box.json("meetings/Transcripts/index.json", {"pinned": ["x"], "lectures": ["stale"]})
    box.write("meetings/Transcripts/broken.json", "{")
    drop(box)
    drop(box, "2026-11-05 09.00 Bridges.m4a")
    box.put_overnight_models()
    go(box, accurate="cohere2", classes={"Calculus": CALC, "Physics": ""})

    def entry(cls, name, files=True, **more):
        rel = f"{cls}/{name}" if cls else name
        return {"stem": name, "class": cls, "json": f"{rel}.json", "md": f"{rel}.md" if files else None, "srt": f"{rel}.srt" if files else None,
                "pass": "draft", "quality": None, "unsorted": cls is None, "alternate_of": None,
                "updated": int((box.transcripts / f"{rel}.json").stat().st_mtime), "id": lecture(box, rel)["id"], **more}
    want = [entry(None, "2026-11-05 09.00 Bridges"), entry("Calculus", REC),
            entry("Physics", "2026-10-01 09.00 Physics", False, **{"pass": "accurate"}, quality="fair", alternate_of="other")]
    index = load_json(box.transcripts / "index.json")
    expect(abs(index.pop("updated") - time.time()) < 60, "the catalog's own date")
    same(index, {"pinned": ["x"], "lectures": want}, "the catalog")
    drafts = [box.transcripts / w["json"] for w in want[:2]]
    same(sorted(status(box)), sorted(f"draft {j.stat().st_mtime:.0f} 2 {j.relative_to(box.transcripts)}" for j in drafts), "what the watchdog reads")
    box.write("meetings/Transcripts/index.json", '{"lectures": [')
    go(box, accurate="cohere2")
    same(load_json(box.transcripts / "index.json")["lectures"], want, "the catalog made anew")


@case("fastpass", "catalog-of-a-closed-folder")
def catalog_of_a_closed_folder(box: Box):
    "When macOS does not let the run read Transcripts, index.json keeps the lectures it lists, and the log says why."
    box.json("meetings/Transcripts/Physics/2026-10-01 09.00 Physics.json", {"class": "Physics", "engine": "cohere-asr", "turns": []})
    go(box, classes={"Physics": ""})
    before = load_json(box.transcripts / "index.json")
    same([r["stem"] for r in before["lectures"]], ["2026-10-01 09.00 Physics"], "the catalog of the open folder")
    box.transcripts.chmod(0o300)   # as macOS does it: no reading, but a new file may be written
    try:
        said = go(box, classes={"Physics": ""})
    finally:
        box.transcripts.chmod(0o755)
    same(load_json(box.transcripts / "index.json"), before, "the catalog of the closed folder")
    expect("could not write" in said.stdout and "index.json" in said.stdout, said.stdout)


@case("fastpass", "closed-meetings-folder", args=(True,))
@case("fastpass", "unplugged-meetings-folder", args=(False,))
def meetings_folder_out_of_reach(box: Box, closed: bool):
    "A Meetings folder nothing can be made in gives one line that says what to do, and Full Disk Access only where that helps."
    disk = box.root / "disk"
    disk.mkdir()
    # Without its disk, the folder would have to be made in /Volumes, where only the system may.
    if closed:
        os.chflags(disk, stat.UF_IMMUTABLE)
    else:
        disk.chmod(0o555)
    try:
        done = go(box, MEETINGS_DIR=str(disk / "Meetings"), ok=closed)   # what macOS keeps closed is said in the status file
    finally:
        os.chflags(disk, 0)
        disk.chmod(0o755)
    said = (done.stdout + done.stderr).strip().splitlines()
    same(len(said), 1, f"lines: {said}")
    expect(f"cannot make {disk}/Meetings" in said[0], said[0])
    same(("Files & Folders" in said[0], "Full Disk Access" in said[0]), (closed, closed), said[0])
    same([line.startswith("blocked macOS does not let the transcriber open") for line in status(box)] if closed else (box.caches / "meeting-transcriber.status").exists(),
         [True, False] if closed else False, "the status file")


@case("fastpass", "macos-refuses-the-listing", args=(LISTING,))
@case("fastpass", "macos-refuses-everything", args=(EVERYTHING,))
def macos_refuses(box: Box, keeps: str):
    "When macOS keeps this Python out of the Meetings folder, both agents end well, the status file says which switch helps, and the next run after that starts over."
    drop(box)
    env = privacy(box, "refuses", keeps)
    go(box, **env)
    said = [line for line in status(box) if line.startswith("blocked ")]
    same(len(said), 1, f"reasons in {status(box)}")
    words = ["macOS does not let the transcriber open ", "Files & Folders", "python3 (it may be shown as python3.", "Full Disk Access"]
    at = [said[0].find(w) for w in words]
    expect(-1 not in at and at == sorted(at), f"the reason: {said[0]}")
    night = go(box, "--nightly", accurate="cohere2", **env)
    expect("accurate pass skipped: cannot " in night.stdout, night.stdout)
    same([line for line in status(box) if line.startswith("blocked ")], said, "the reason after the accurate pass")
    same(box.files(box.inbox), [f"{REC}.m4a"], "the Inbox")
    go(box)
    same((tree(box), [line for line in status(box) if line.startswith("blocked ")]),
         (sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), []), "the Meetings folder and the reasons, once it may")


@case("fastpass", "a-refusal-by-hand")
def refusal_by_hand(box: Box):
    "A command somebody types still fails when macOS keeps the folder closed."
    said = go(box, "--rename-all", ok=False, **privacy(box, "refuses", EVERYTHING))
    expect("cannot make " in said.stdout, said.stdout)


@case("fastpass", "macos-asks", args=("yes", LISTING))
@case("fastpass", "macos-asks-and-no", args=("no", LISTING))
@case("fastpass", "macos-asks-before-the-folders", args=("yes", EVERYTHING))
def macos_asks(box: Box, answer: str, keeps: str):
    "While macOS asks about the Meetings folder, a locked file names that folder. After the answer the same run goes on, and the file is gone."
    mark = box.caches / "meeting-transcriber.opening"
    drop(box)
    box.write("meetings/Vocab/Calculus.txt", CALC)
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    run = box.start([RUN.python, PIPELINE], env={"CLASSIFIER": "rules", "NOTES": "0", "EMBED_BIN": "/usr/bin/false", **privacy(box, "asks", keeps)})
    box.until("no file says that the folder is being opened", lambda: held(mark) and mark.read_text())
    same(mark.read_text(), f"{box.meetings}\n", "the folder it names")
    go(box)   # a second run changes nothing about the first one's question
    expect(held(mark) and run.poll() is None, "the first run is not waiting any more")
    box.write("plans/answer", answer)
    box.until("the run did not end after the answer", lambda: run.poll() is not None, 40)
    same((run.returncode, mark.exists()), (0, False), "how it ended, and whether the file is still there")
    if answer == "no":
        same([line.split(" open ")[0] for line in status(box) if line.startswith("blocked ")], ["blocked macOS does not let the transcriber"], "the reason")
    else:
        same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")


@case("fastpass", "killed-while-macos-asks")
def killed_while_asking(box: Box):
    "The file of a run that was killed over the question is not locked any more, and the next run clears it away."
    mark = box.caches / "meeting-transcriber.opening"
    run = box.start([RUN.python, PIPELINE], env=privacy(box, "asks"))
    box.until("no file says that the folder is being opened", lambda: held(mark))
    box.stop(run)
    same((mark.exists(), held(mark)), (True, False), "the file is there, and locked")
    go(box)
    same(mark.exists(), False, "the file after the next run")


@case("fastpass", "course-folder")
def course_folder(box: Box):
    "A class with a course folder gets copies of the three files there, and what else is in that folder is left alone."
    box.write("home/School/MATH101/Lectures/my notes.md", "mine")
    drop(box)
    go(box, classes={"Calculus": CALC + "@folder: ~/School/MATH101/Lectures\n"})
    folder = box.home / "School/MATH101/Lectures"
    same(box.files(box.home / "School"), sorted([f"MATH101/Lectures/{REC}{e}" for e in WHOLE] + ["MATH101/Lectures/my notes.md"]), "the course folder")
    same([(folder / f"{REC}{e}").read_bytes() == (box.transcripts / f"Calculus/{REC}{e}").read_bytes() for e in WHOLE], [True] * 3, "same as in Transcripts")
    same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")


@case("fastpass", "course-folder-refused")
def course_folder_refused(box: Box):
    "A course folder that cannot be written costs the copies there, and the recording still ends where its transcript says it is."
    (box.root / "school").mkdir(mode=0o555)
    drop(box)
    go(box, classes={"Calculus": CALC + f"@folder: {box.root}/school/MATH101/Lectures\n"})
    data = lecture(box, f"Calculus/{REC}")
    expect((box.meetings / data["audio"]).exists(), f"the transcript says {data['audio']}; the files are {tree(box)}")
    (box.root / "school").chmod(0o755)   # connected again
    go(box, classes={"Calculus": CALC + f"@folder: {box.root}/school/MATH101/Lectures\n"})
    copies = box.root / "school/MATH101/Lectures"
    same({f: (copies / f).read_bytes() for f in box.files(copies)},
         {f"{REC}{e}": (box.transcripts / f"Calculus/{REC}{e}").read_bytes() for e in WHOLE}, "the copies, after the next run")


OTTER = "{0}\n{1}\n11 mins\n\nSUMMARY KEYWORDS\nchain rule, quotient\n\nSPEAKERS\nSpeaker 1\n\nSpeaker 1: What Otter heard.\n"


@case("fastpass", "title-not-in-utf-8")
def odd_title(box: Box):
    "A recorder wrote the title into the file as Windows does. ffmpeg repeats it, and the recording is transcribed all the same."
    sound = box.inbox / "Lecture.wav"
    ffmpeg("-i", tone(box.root / "tone.wav", 3), "-metadata", "title=TITLE", sound)
    raw = sound.read_bytes()
    expect(raw.count(b"TITLE") == 1, "the title is not in the file")
    sound.write_bytes(raw.replace(b"TITLE", b"\xfcber "))
    done = go(box, SETTLE_SECONDS="0")
    same((box.files(box.meetings / "Failed"), [p.name for p in box.transcripts.rglob("*.md")]), ([], ["Lecture.md"]), done.stdout)


@case("fastpass", "came-with-a-transcript")
def companions(box: Box):
    "An Otter export is paired by name, dated by its text, keeps Otter's words beside ours, and all of it moves to Processed; other notes stay."
    drop(box, "Calc_otter_ai.mp3")
    drop(box, "Calc_otter_ai (1).mp3")
    first, second = OTTER.format("Calc", "Fri, Sep 25, 2026 2:10PM"), OTTER.format("Calc", "Mon, Sep 28, 2026 9:00AM")
    for name, text in {"Calc_transcript.txt": first, "Calc_summary.txt": "Limits.", "Calc_transcript (1).txt": second, "Physics_transcript.txt": first}.items():
        box.write(f"meetings/Inbox/{name}", text)
    go(box, FLUIDAUDIO_BIN=fluid(box, KEEP_LIST))
    a, b = "Calculus/2026-09-25 Calculus", "Calculus/2026-09-28 Calculus"
    same(tree(box), sorted(["Inbox/Physics_transcript.txt", *(f"Processed/Calculus/{f}" for f in (
        "Calc_otter_ai.mp3", "Calc_otter_ai (1).mp3", "Calc_transcript.txt", "Calc_transcript (1).txt", "Calc_summary.txt")),
        *made(a, b), f"Transcripts/{a}.otter.txt", f"Transcripts/{a}.otter-summary.txt", f"Transcripts/{b}.otter.txt"]), "the Meetings folder")
    same([(box.transcripts / f"{a}.otter.txt").read_text(), (box.transcripts / f"{a}.otter-summary.txt").read_text(),
          (box.transcripts / f"{b}.otter.txt").read_text()], [first, "Limits.", second], "what Otter heard")
    same([line for line in (box.home / "lists.txt").read_text().splitlines() if line], ["chain rule", "quotient"] * 2, "Otter's keywords, as hints for the model")


@case("fastpass", "came-with-the-same-names")
def same_names(box: Box):
    "Next week's export has the same file names: last week's text in Processed is not written over."
    week = {n: OTTER.format("Calc", f"Fri, {day}, 2026 2:10PM") for n, day in ((1, "Sep 25"), (2, "Oct 2"))}
    for n, text in week.items():
        drop(box, "Calc_otter_ai.mp3")
        box.write("meetings/Inbox/Calc_transcript.txt", text)
        go(box)
    done = box.meetings / "Processed/Calculus"
    same(box.files(done), ["Calc_otter_ai (2).mp3", "Calc_otter_ai.mp3", "Calc_transcript (2).txt", "Calc_transcript.txt"], "Processed")
    same([(done / f"Calc_transcript{e}.txt").read_text() for e in ("", " (2)")], [week[1], week[2]], "the texts there")


@case("fastpass", "came-with-a-transcript-dated")
def companion_dated(box: Box):
    "A recording that already has its date and time in its name keeps them when a text file comes with it."
    drop(box)
    box.write(f"meetings/Inbox/{REC}.txt", "Speaker 1: What the other app heard.")
    go(box)
    same(tree(box), sorted([f"Processed/Calculus/{REC}.m4a", f"Processed/Calculus/{REC}.txt", *made(f"Calculus/{REC}"),
                            f"Transcripts/Calculus/{REC}.import.txt"]), "the Meetings folder")


@case("fastpass", "text-import-moved-along")
def moved_import(box: Box):
    "A text without a recording that waited when the recordings folder changed becomes a lecture in the new one."
    box.write("meetings/Inbox/Week 1.txt", "Speaker 1: Today we define the derivative of a function at a point.")
    box.write("meetings/Inbox/Week 1 notes.txt", "The derivative.")
    old = box.root / "old folder/Inbox"
    box.json("meetings/Inbox/Week 1.lectern-import.json", {"title": "Week 1", "source": "auto", "transcript": str(old / "Week 1.txt"),
                                                           "summary": str(old / "Week 1 notes.txt"), "extras": []})
    go(box)
    same([f for f in tree(box) if f.startswith("Inbox/")], [], "what is left in the Inbox")
    expect("derivative of a function" in "".join(p.read_text() for p in box.transcripts.rglob("*Week 1*.md")), "no lecture: " + str(tree(box)))


@case("fastpass", "text-import-before-the-folder")
def import_before_the_folder(box: Box):
    "A text that is imported before anyone has chosen the recordings folder waits in the Inbox, and becomes a lecture in the folder that is chosen."
    box.write("export/Week 1.vtt", "WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nToday we define the derivative of a function at a point.\n")
    first = box.root / "first folder"
    report = json.loads(box.pipeline("--import-inbox", "--later", "--from", "word", box.root / "export", env={"MEETINGS_DIR": first}).stdout)
    same([(row["title"], row["text_only"]) for row in report["landed"]], [("Week 1", True)], "what landed")
    waiting = box.files(first)
    same(waiting, ["Inbox/Week 1.lectern-import.json", "Inbox/Week 1.vtt"], "the first folder")
    for f in waiting:   # as the app does when the answer is another folder
        (first / f).rename(box.inbox / Path(f).name)
    go(box)
    same([f for f in tree(box) if f.startswith("Inbox/")], [], "what is left in the Inbox")
    expect("derivative of a function" in "".join(p.read_text() for p in box.transcripts.rglob("*Week 1*.md")), "no lecture: " + str(tree(box)))
    same(box.files(first), [], "what is left in the first folder")


@case("fastpass", "text-import-from-a-closed-folder")
def import_from_closed_folder(box: Box):
    "The text that was moved along is found also when the pass may not look into the old folder."
    box.write("meetings/Inbox/Week 1.txt", "Speaker 1: Today we define the derivative of a function at a point.")
    old = box.root / "old folder"
    old.mkdir()
    box.json("meetings/Inbox/Week 1.lectern-import.json", {"title": "Week 1", "source": "auto", "transcript": str(old / "Inbox/Week 1.txt"),
                                                           "summary": None, "extras": []})
    old.chmod(0)
    try:
        go(box, timeout=20)
    finally:
        old.chmod(0o755)
    expect("derivative of a function" in "".join(p.read_text() for p in box.transcripts.rglob("*Week 1*.md")), "no lecture: " + str(tree(box)))


@case("fastpass", "text-import-whose-text-stayed")
def import_whose_text_stayed(box: Box):
    "When the new folder has another text of that name, the waiting one stays behind, and the lecture is still made from it."
    own = box.write("old folder/Inbox/Week 1.txt", "Speaker 1: Today we define the derivative of a function at a point.")
    other = box.write("meetings/Inbox/Week 1.txt", "Speaker 1: Bond markets and interest rates are the subject today.")
    box.json("meetings/Inbox/Week 1.lectern-import.json", {"title": "Week 1", "source": "auto", "transcript": str(own), "summary": None, "extras": []})
    go(box)
    lecture = "".join(p.read_text() for p in box.transcripts.rglob("*Week 1*.md"))
    expect("derivative of a function" in lecture and "Bond" not in lecture, f"the lecture says {lecture}")
    expect(other.exists(), "the other text is gone")


@case("fastpass", "empty-import")
def empty_import(box: Box):
    "A text import that fails does not keep the run from ending, or the recordings from being done."
    text = box.write("meetings/Inbox/Week 1.txt", "")
    box.json("meetings/Inbox/Week 1.lectern-import.json", {"title": "Week 1", "source": "auto", "transcript": str(text), "summary": None, "extras": []})
    drop(box)
    with checked():
        go(box, timeout=6)
    same([f for f in tree(box) if "Week 1" not in f], sorted([f"Processed/Calculus/{REC}.m4a", *made(f"Calculus/{REC}")]), "the Meetings folder")

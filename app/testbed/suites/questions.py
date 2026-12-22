"""Lectures keep the lecturer, and students only when they ask something. Nothing that was said may be lost by it."""
from __future__ import annotations

import json
import os
import time
import wave
from array import array
from math import log10, sqrt

from bed import Box, case, expect, ffmpeg, load_json, same
from suites.fastpass import CALC, REC, drop, fluid, go, lecture, say, spoken
from suites.nightly import NIGHT

# The lecturer (S1) talks most of the time. S2 says something in passing, S3 asks.
SPOKEN = [("S1", 0, "Today we continue with the derivative and then we take the limit of the quotient on both sides."),
          ("S2", 12, "I did that one with the ratio test."),
          ("S3", 18, "Yeah okay. Does the limit exist at zero?"),
          ("S1", 26, "It does because both sides agree there and the function is continuous.")]
WORDS = [w for _, at, text in SPOKEN for w in say(text, at)]
VOICES = [[who, at, at + len(text.split()) * 0.5] for who, at, text in SPOKEN]
SHOWN = [SPOKEN[0][2], "Does the limit exist at zero?", SPOKEN[3][2]]
EVERYTHING = " ".join(text for _, _, text in SPOKEN)


def talk(box: Box, name: str = f"{REC}.m4a", **sides) -> None:
    box.plan("fluidaudiocli", {"words": WORDS, "segments": VOICES})
    drop(box, name, 34, **sides)


def shown(d: dict) -> list[str]:
    """What the page shows, with the asker told apart from the lecturer."""
    who = [t["speaker"] for t in d["turns"]]
    expect(len(who) == 3 and who[0] == who[2] != who[1], f"the speakers are {who}")
    return [t["text"] for t in d["turns"]]


def everything(d: dict) -> str:
    return " ".join(t["text"] for t in d["all_turns"])


@case("questions", "lecture")
def of_a_lecture(box: Box):
    "The page, the subtitles and the course folder show the lecturer and the question; the JSON still has every word."
    school = box.root / "school"
    talk(box, slot={"class": "Calculus", "kind": "lecture"})
    go(box, classes={"Calculus": CALC + f"@folder: {school}\n"})
    data = lecture(box, f"Calculus/{REC}")
    same(shown(data), SHOWN, "what is shown")
    same(everything(data), EVERYTHING, "everything that was said")
    for folder in (box.transcripts / "Calculus", school):
        for kind in ("md", "srt"):
            text = " ".join((folder / f"{REC}.{kind}").read_text().split())
            expect("Does the limit exist" in text and "ratio test" not in text and "Yeah okay" not in text, f"{folder.name}/{kind}: {text}")
    expect("- Left out: 10 words from other speakers" in (school / f"{REC}.md").read_text(), "the page does not say what was left out")


@case("questions", "accurate-pass")
def accurate_pass(box: Box):
    "The accurate pass hears every voice again, also those the draft left out, and then shows the same cut."
    talk(box, slot={"class": "Calculus", "kind": "lecture"})
    go(box, accurate="cohere2")
    box.pipeline("--nightly", env=NIGHT)
    asked = [s for call in box.calls("venv-python") for s in (call["stdin"] or {}).get("segments", [])]
    same(" ".join(s[3] for s in asked), EVERYTHING, "what the accurate model was given")
    data = lecture(box, f"Calculus/{REC}")
    same(shown(data), SHOWN, "what is shown")
    same((data["status"], everything(data)), ("accurate", EVERYTHING), "everything that was said")


for kind, name, sides in (("tutorial", f"{REC}.m4a", {"slot": {"class": "Calculus", "kind": "tutorial"}}),
                          ("office-hours", f"{REC} Office hours.m4a", {}),
                          ("meeting", "2026-11-04 14.10 Meeting.m4a", {})):
    @case("questions", f"{kind}-keeps-everyone", args=(name, sides))
    def keeps_everyone(box: Box, name: str, sides: dict):
        "Where the discussion is the point, nobody is left out."
        talk(box, name, **sides)
        go(box, CLASSIFIER="off")
        (made,) = [p for p in box.transcripts.rglob("*.json") if p.name != "index.json"]
        data = load_json(made)
        same((spoken(data), "all_turns" in data), (EVERYTHING, False), "the words, and whether some are kept apart")


@case("questions", "lectures-already-there")
def already_there(box: Box):
    "--questions cuts older lectures: a dry run changes nothing, an edited page is left alone, and the old files are kept."
    school = box.root / "school"
    other = "2026-11-05 14.10 Calculus"
    for name in (REC, other):
        talk(box, f"{name}.m4a", slot={"class": "Calculus", "kind": "lecture"})
    go(box, classes={"Calculus": CALC + f"@folder: {school}\n"})
    folder = box.transcripts / "Calculus"
    for name in (REC, other):   # as an older Lectern wrote them: everyone in `turns`
        data = load_json(folder / f"{name}.json")
        data["turns"] = data.pop("all_turns")
        (folder / f"{name}.json").write_text(json.dumps(data))
        head = (folder / f"{name}.md").read_text().split("\n---\n")[0]
        body = "".join(f"**{t['speaker']}** [00:{int(t['start']):02}]: {t['text']}\n\n" for t in data["turns"])
        (folder / f"{name}.md").write_text(f"{head}\n---\n\n{body}")
    edited = folder / f"{other}.md"
    edited.write_text(edited.read_text() + "Ask about this in office hours.\n")
    before = {p: p.read_text() for p in folder.iterdir()}
    said = box.pipeline("--questions", "--dry-run")
    same({p: p.read_text() for p in folder.iterdir()}, before, f"the files after a dry run ({said.stdout[-200:]})")
    box.pipeline("--questions")
    data = load_json(folder / f"{REC}.json")
    same((shown(data), everything(data)), (SHOWN, EVERYTHING), "the lecture")
    same({p.name: p.read_text() for p in folder.glob(f"{other}*")}, {p.name: t for p, t in before.items() if other in p.name}, "the edited lecture")
    kept = box.meetings / "Replaced/questions/Calculus"
    same({p.name: p.read_text() for p in kept.iterdir()}, {p.name: t for p, t in before.items() if REC in p.name}, "the files it replaced")
    expect("ratio test" not in (school / f"{REC}.md").read_text(), "the course folder still has the old page")


def level(path) -> float:
    """How loud a recording is, in dB below full scale."""
    with wave.open(str(path)) as f:
        s = array("h", f.readframes(f.getnframes()))
        same((f.getframerate(), f.getnchannels()), (16000, 1), "rate and channels")
    return 20 * log10(sqrt(sum(x * x for x in s) / len(s)) / 32768)


@case("questions", "quiet-recording")
def quiet_recording(box: Box):
    "The draft model hears a quiet recording at the level it was recorded, because evening it out did not help. The file you keep, and what the transcript says about it, stay as recorded."
    quiet = box.inbox / f"{REC}.wav"
    ffmpeg("-f", "lavfi", "-i", "sine=frequency=440:duration=6:sample_rate=16000", "-af", "volume=-24dB", "-ac", "1", quiet)
    os.utime(quiet, (time.time() - 600,) * 2)
    was, sound = level(quiet), quiet.read_bytes()
    go(box, FLUIDAUDIO_BIN=fluid(box, '[[ $1 == transcribe ]] && cp "$2" $HOME/heard.wav'))
    now = level(box.home / "heard.wav")
    expect(was < -40 and abs(now - was) < 0.5, f"recorded at {was:.1f} dB, heard at {now:.1f} dB")
    same((box.meetings / f"Processed/Calculus/{REC}.wav").read_bytes(), sound, "the recording that is kept")
    measured = lecture(box, f"Calculus/{REC}")["acoustics"]["loudness_dbfs"]
    expect(abs(measured - was) < 1, f"the transcript says {measured} dB, it was recorded at {was:.1f} dB")

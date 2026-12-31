"""A made-up semester for timing the app and the engine: semester.py FOLDER [LECTURES] [MINUTES]

Writes a Meetings folder with LECTURES (200) transcripts of MINUTES (60) each, about 150 words a minute, with the fields
transcribe_meetings.py writes. The same arguments always give the same files. No word of it was said by anybody. The
recordings in Processed are a second of silence: nothing here is for measuring speech."""
import datetime as dt
import json
import random
import sys
import uuid
import wave
from pathlib import Path

CLASSES = ("Calculus", "Physics", "Linear Algebra", "Programming", "Economics", "Philosophy")
COMMON = "the of and to a in that is we it for this you with as on so be are have can if not what then from one will now".split()
STARTS, ENDS = ("con", "de", "in", "pro", "re", "sub", "trans", "per", "ob", "ex"), ("tion", "ment", "ive", "al", "ing", "ity", "or", "ure")
MIDDLES = ("struc", "duc", "ject", "spec", "vers", "tract", "form", "plic", "scrip", "puls", "grad", "fer")
RARE = [a + b + c for a in STARTS for b in MIDDLES for c in ENDS]


def sentence(rng: random.Random) -> list[str]:
    words = [rng.choice(COMMON) if rng.random() < 0.6 else rng.choice(RARE) for _ in range(rng.randint(6, 22))]
    return [words[0].capitalize(), *words[1:-1], words[-1] + rng.choice("...?")]


def turns(rng: random.Random, seconds: float) -> list[dict]:
    out, at = [], 1.0
    while at < seconds:
        words, start = [], at
        for _ in range(rng.randint(2, 10)):
            for text in sentence(rng):
                long = 0.12 + 0.04 * len(text)
                words.append({"text": text, "start": round(at, 2), "end": round(at + long, 2), "confidence": round(rng.uniform(0.6, 1), 3)})
                at += long + 0.05
        out.append({"speaker": rng.choices(("Instructor", "Student 1", "Student 2"), (8, 1, 1))[0], "start": start, "end": round(at, 2),
                    "text": " ".join(w["text"] for w in words), "words": words})
        at += rng.uniform(0.5, 3)
    return out


def clock(seconds: float) -> str:
    return f"{int(seconds) // 3600:02}:{int(seconds) // 60 % 60:02}:{int(seconds) % 60:02}"


def main(folder: Path, lectures: int = 200, minutes: int = 60) -> None:
    rng = random.Random(7)
    for name in ("Inbox", "Failed", "Vocab", *(f"{a}/{c}" for a in ("Transcripts", "Processed") for c in CLASSES)):
        (folder / name).mkdir(parents=True, exist_ok=True)
    for name in CLASSES:
        (folder / "Vocab" / f"{name}.txt").write_text(f"@match: {name}\n" + "\n".join(rng.sample(RARE, 30)) + "\n", encoding="utf-8")
    for i in range(lectures):
        cls, day = CLASSES[i % len(CLASSES)], dt.datetime(2026, 9, 7, 9 + i % 6, 10) + dt.timedelta(days=i // 6 * 7 // 5)
        stem = f"{day:%Y-%m-%d %H.%M} {' '.join(rng.sample(RARE, 3)).capitalize()}"
        said = turns(rng, minutes * 60)
        base = folder / "Transcripts" / cls / stem
        audio = folder / "Processed" / cls / f"{stem}.wav"
        with wave.open(str(audio), "wb") as w:
            w.setparams((1, 2, 16000, 0, "NONE", ""))
            w.writeframes(bytes(32000))
        data = {"schema_version": 1, "status": "accurate", "ready": True, "id": str(uuid.UUID(int=rng.getrandbits(128))),
                "title": stem, "class": cls, "kind": "class", "duration": minutes * 60.0, "audio": f"Processed/{cls}/{audio.name}",
                "source": audio.name, "engine": "cohere-asr", "started_at": f"{day:%Y-%m-%dT%H:%M:%S}Z",
                "marks": [{"t": 600.0 * n, "label": "Matters"} for n in range(1, minutes // 10)],
                "chapters": [{"start": 900.0 * n, "heading": " ".join(rng.sample(RARE, 2)).capitalize()} for n in range(minutes // 15)],
                "turns": said}
        base.with_name(stem + ".json").write_text(json.dumps(data, indent=2), encoding="utf-8")
        base.with_name(stem + ".md").write_text(f"# {stem}\n\n- Recorded file: `{audio.name}`\n\n" + "\n\n".join(
            f"**[{clock(t['start'])}] {t['speaker']}:** {t['text']}" for t in said) + "\n", encoding="utf-8")
        base.with_name(stem + ".srt").write_text("\n".join(
            f"{n}\n{clock(t['start'])},000 --> {clock(t['end'])},000\n{t['speaker']}: {t['text']}\n" for n, t in enumerate(said, 1)), encoding="utf-8")


if __name__ == "__main__":
    main(Path(sys.argv[1]), *map(int, sys.argv[2:]))

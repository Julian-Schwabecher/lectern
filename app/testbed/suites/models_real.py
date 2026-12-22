"""The real models on real speech. Optional: they need the downloaded models and take minutes.

    transcribe   every lecture clip becomes a transcript in the right class that holds its keywords
    accuracy     words this Mac speaks itself, so what was said is known: how many come back wrong
    hardware     the microphone inputs of this Mac, and a short recording from one
"""
import re
import subprocess

from bed import BUILT_APP, REAL_HOME, REAL_SUPPORT, Box, Skip, case, clip, expect, lecture_cases, load_json, same
from suites.lectures import VOCAB

SCRIPT = ("Good morning everyone. Today we continue with the derivative. The derivative of a function is its rate of change. "
          "Remember that the problem set is due on Friday at noon. Next week we will prove the chain rule, and then we will "
          "look at how a bridge carries the weight of the cars that cross it.")


def real(box: Box) -> dict:
    """The installed models and tools, for reading only."""
    fluid = BUILT_APP / "Contents/MacOS/fluidaudiocli"
    models = REAL_HOME / "Library/Application Support/FluidAudio/Models"
    if not fluid.exists() or not models.is_dir():
        raise Skip("the speech models are not on this Mac")
    # fluidaudiocli looks for them in the home folder. The guard refuses any write behind this link.
    link = box.home / "Library/Application Support/FluidAudio"
    link.parent.mkdir(parents=True, exist_ok=True)
    link.symlink_to(models.parent)
    choice = REAL_SUPPORT / "models.json"
    if choice.exists():
        box.write("work/models.json", choice.read_text())
    return {"FLUIDAUDIO_BIN": fluid, "FLUIDAUDIO_MODELS": models, "CLASSIFIER": "off", "NOTES": "0",
            "VENV_PYTHON": REAL_SUPPORT / "venv/bin/python"}


def transcript(box: Box, audio) -> dict:
    env = real(box)
    box.pipeline("--no-notify", audio, env=env)
    made = [f for f in box.files(box.transcripts) if f.endswith(".json") and not f.endswith(("index.json", ".fast.json"))]
    same(len(made), 1, "transcripts")
    return load_json(box.transcripts / made[0])


def words(text: str) -> list[str]:
    return re.findall(r"[a-z0-9']+", text.lower())


def wrong_words(said: list[str], heard: list[str]) -> float:
    """Word error rate: insertions, deletions and substitutions over the words that were said."""
    line = list(range(len(heard) + 1))
    for i, a in enumerate(said, 1):
        before, line = line, [i]
        for j, b in enumerate(heard, 1):
            line.append(min(before[j] + 1, line[j - 1] + 1, before[j - 1] + (a != b)))
    return line[-1] / len(said)


def lecture(box: Box, spec: dict):
    "A clip of a real lecture is filed under its class and its keywords are in the text."
    import shutil
    shutil.copytree(VOCAB, box.vocab, dirs_exist_ok=True)
    audio = box.inbox / spec["recording"]
    shutil.copy2(clip(spec["id"]), audio)
    data = transcript(box, audio)
    text = " ".join(t["text"] for t in data["turns"]).lower()
    same(data["class"], spec["className"], "class")
    expect(any(k.lower() in text for k in spec["keywords"]), f"none of {spec['keywords']} in: {text[:300]}")


for spec in lecture_cases():
    case("transcribe", spec["id"], args=(spec,), timeout=300, serial=True)(lecture)


def spoken(box: Box, voice: str, worst: float):
    "Known words come back with few mistakes, in order, with times inside the recording."
    sound = box.inbox / "speech.wav"
    made = subprocess.run(["/usr/bin/say", "-v", voice, "-o", str(sound), "--data-format=LEI16@16000", SCRIPT], capture_output=True)
    if made.returncode or not sound.exists():
        raise Skip(f"this Mac has no voice called {voice}")
    data = transcript(box, sound)
    rate = wrong_words(words(SCRIPT), words(" ".join(t["text"] for t in data["turns"])))
    expect(rate <= worst, f"{rate:.0%} of the words are wrong, {worst:.0%} allowed")
    times = [w for t in data["turns"] for w in t.get("words", [])]
    expect(times and all(a["start"] <= b["start"] for a, b in zip(times, times[1:])), "word times are missing or out of order")
    expect(times[-1]["end"] <= data["duration"] + 0.5, "words after the end of the recording")
    return f"{rate:.1%} of the words wrong"


for voice in ("Samantha", "Daniel", "Karen"):
    case("accuracy", voice.lower(), args=(voice, 0.12), timeout=300, serial=True)(spoken)


@case("hardware", "inputs", serial=True)
def inputs(box: Box):
    "The microphone rules hold for the inputs this Mac really has."
    box.app("--selftest-mic-input", box.out, env={"LECTERN_TEST_LID": None})
    same((box.out / "mic-input-status.txt").read_text().strip(), "OK", "the microphone self-test")

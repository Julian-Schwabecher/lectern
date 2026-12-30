#!/usr/bin/env python3
"""How fast and how good the speech engine for Intel Macs is (intel_engine.py), on speech whose speakers are known.

    intel_speech.py make DIR [--minutes 90]     public-domain LibriVox readers → DIR/solo.wav, class.wav, talk.wav and who spoke when
    intel_speech.py say DIR [--minutes 20]      macOS's own voices → DIR/said.wav, with its text and when each sentence begins
    intel_speech.py speakers WAV --model DIR [--threads N] [--embedding FILE] [--shift 0.1,0.25] [--apart 0.5,0.7]
    intel_speech.py speech WAV --model DIR [--threads 2,4] [--window 35]
    intel_speech.py nano WAV --model DIR        Cohere Nano, for its speed only: it gives no times

`solo` is one reader, `class` that reader with short questions from four others, `talk` four readers in turn. The readers
come from their own recordings, so telling them apart is easier than in one room: the numbers compare settings, and are
not what a lecture gets.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import random
import re
import resource
import subprocess
import sys
import time
import urllib.parse
import urllib.request
import wave
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import intel_engine

RATE = 16000
READERS = {   # archive.org item: how many of its files, after the first (each begins with the LibriVox notice)
    "communist_manifesto_mfs_librivox": 9, "roughing_it_jg": 1, "big_bow_ap_librivox": 1,
    "solo_pride_librivox": 1, "adventures_sherlock_holmes_rg_librivox": 1, "prideandprejudice_1005_librivox": 3}
MAIN, *OTHERS = READERS


def fetch(item: str, folder: Path) -> list[Path]:
    said = json.loads(urllib.request.urlopen(f"https://archive.org/metadata/{item}", timeout=60).read())
    files = sorted((f for f in said["files"] if f["name"].endswith("64kb.mp3")), key=lambda f: f["name"])
    files = files[1:1 + READERS[item]] or files
    out = []
    for f in files:
        dest = folder / f["name"]
        if not dest.exists():
            url = f"https://archive.org/download/{item}/{urllib.parse.quote(f['name'])}"
            data = urllib.request.urlopen(url, timeout=300).read()
            assert hashlib.sha1(data).hexdigest() == f["sha1"], f"{dest.name} arrived damaged"
            dest.write_bytes(data)
        out.append(dest)
    return out


def sound(files: list[Path], minutes: float) -> bytes:
    """One reader's files as 16-bit sound, without the notice each begins with, all at one level."""
    parts = []
    for f in files:
        cut = ["ffmpeg", "-nostdin", "-hide_banner", "-ss", "25", "-t", str(minutes * 60), "-i", str(f), "-ac", "1", "-ar", str(RATE)]
        said = subprocess.run([*cut, "-af", "volumedetect", "-f", "null", "-"], capture_output=True, text=True, check=True).stderr
        louder = -23 - float(re.search(r"mean_volume: (\S+) dB", said)[1])
        parts.append(subprocess.run([*cut, "-af", f"volume={louder}dB", "-f", "s16le", "-"], capture_output=True, check=True).stdout)
    return b"".join(parts)


def write(path: Path, pieces: list[bytes]) -> None:
    with wave.open(str(path), "wb") as w:
        w.setparams((1, 2, RATE, 0, "NONE", None))
        for piece in pieces:
            w.writeframes(piece)


def make(folder: Path, minutes: float) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(6) as pool:
        voices = dict(zip(READERS, pool.map(lambda item: sound(fetch(item, folder), minutes if item == MAIN else 12), READERS)))
    dice, at = random.Random(7), dict.fromkeys(READERS, 0)

    def take(who: str, seconds: float) -> bytes:
        size = int(seconds * RATE) * 2
        if at[who] + size > len(voices[who]):
            at[who] = 0
        at[who] += size
        return voices[who][at[who] - size:at[who]]

    def mix(name: str, minutes: float, turns) -> None:
        at.update(dict.fromkeys(READERS, 0))
        pieces, ref, now = [], [], 0.0
        while now < minutes * 60:
            who, seconds = turns()
            pieces.append(take(who, seconds))
            ref.append([who, now, now + seconds])
            now += seconds
            pieces.append(bytes(int(0.4 * RATE) * 2))
            now += 0.4
        write(folder / f"{name}.wav", pieces)
        (folder / f"{name}.json").write_text(json.dumps(ref))
        print(f"{name}: {now / 60:.1f} minutes, {len({r[0] for r in ref})} speakers")

    turn = [0]

    def in_class():
        turn[0] += 1
        return (MAIN, dice.uniform(30, 150)) if turn[0] % 2 else (dice.choice(OTHERS[:4]), dice.uniform(2, 9))
    mix("solo", minutes, lambda: (MAIN, 60.0))
    mix("class", minutes, in_class)
    mix("talk", min(minutes, 15), lambda: (dice.choice([MAIN, *OTHERS[:3]]), dice.uniform(3, 40)))


SENTENCES = """Good morning everyone. Today we continue with the derivative of a function.
The derivative at a point is the slope of the tangent line at that point.
Remember that the problem set is due on Friday at noon, and that late work loses ten percent.
If the function is continuous on a closed interval, it reaches its maximum somewhere on that interval.
Next week we will prove the chain rule, and then we will look at how a bridge carries the weight of the cars.
Can you say again why the limit has to exist from both sides?
That is a good question. Think of a step: from the left you arrive at one height, and from the right at another.
Energy is conserved, so the ball that rolls down the hill gains exactly the speed it needs to come back up.
Write this down, because it will be on the midterm: a matrix is invertible when its determinant is not zero.
The cell membrane lets water through, but it keeps most of the larger molecules out.""".splitlines()


def say(folder: Path, minutes: float) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    there = subprocess.run(["say", "-v", "?"], capture_output=True, text=True).stdout
    voices = [v for v in ("Samantha", "Daniel", "Karen", "Fred", "Moira", "Rishi") if re.search(rf"^{v}\b", there, re.M)][:3]
    clips = {}
    for v in voices:
        for i, text in enumerate(SENTENCES):
            out = folder / f"{v}-{i}.wav"
            subprocess.run(["say", "-v", v, "-o", str(out), "--file-format=WAVE", f"--data-format=LEI16@{RATE}", text], check=True)
            raw = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(out), "-ac", "1", "-ar", str(RATE), "-f", "s16le", "-"],
                                 capture_output=True, check=True).stdout
            clips[v, i] = raw
            out.unlink()
    dice, pieces, ref, now = random.Random(3), [], [], 0.0
    while now < minutes * 60:
        v = voices[0] if dice.random() < 0.7 else dice.choice(voices[1:] or voices)
        i = dice.randrange(len(SENTENCES))
        ref.append([v, now, now + len(clips[v, i]) / 2 / RATE, SENTENCES[i]])
        gap = dice.uniform(0.3, 1.2)
        pieces += [clips[v, i], bytes(int(gap * RATE) * 2)]
        now += len(clips[v, i]) / 2 / RATE + int(gap * RATE) / RATE
    write(folder / "said.wav", pieces)
    (folder / "said.json").write_text(json.dumps(ref))
    print(f"said: {now / 60:.1f} minutes, voices {', '.join(voices)}")


def length(path: str) -> float:
    with wave.open(path, "rb") as w:
        return w.getnframes() / w.getframerate()


def compare(ref: list, found: list) -> dict:
    """The share of the time that is given to the wrong speaker or to nobody, each found speaker being the real one it
    fits best, one to one, and how many speakers there are with more than 2 seconds."""
    step, end = 0.1, max(r[2] for r in ref)
    said, heard = [None] * int(end / step), [None] * int(end / step)
    for line, rows in ((said, ref), (heard, found)):
        for who, a, b, *_ in rows:
            for i in range(int(a / step), min(int(b / step), len(line))):
                line[i] = who
    pairs: dict = {}
    for a, b in zip(said, heard):
        if a and b:
            pairs[a, b] = pairs.get((a, b), 0) + 1
    match, right = {}, 0
    for (a, b), n in sorted(pairs.items(), key=lambda p: -p[1]):
        if a not in match and b not in match.values():
            match[a], right = b, right + n
    total = sum(1 for a in said if a)
    size: dict = {}
    for b in heard:
        if b:
            size[b] = size.get(b, 0) + step
    main = max({r[0] for r in ref}, key=lambda who: sum(r[2] - r[1] for r in ref if r[0] == who))
    of_main = sum(n for (a, _), n in pairs.items() if a == main)
    return {"wrong": round(1 - right / total, 3), "speakers": len({r[0] for r in ref}), "found": sum(s > 2 for s in size.values()),
            "main_in_one": round(max(n for (a, _), n in pairs.items() if a == main) / of_main, 3)}


def one(job: tuple) -> dict:
    wav, model, embedding, threads, shift, apart = job
    intel_engine.WINDOW_SHIFT, intel_engine.SPEAKERS_APART = shift, apart
    began = time.monotonic()
    engine = intel_engine.diarizer(Path(model), threads, None)
    found = [[f"s{s.speaker}", s.start, s.end] for s in engine.process(intel_engine.samples(wav)).sort_by_start_time()]
    took = time.monotonic() - began
    peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    out = {"wav": Path(wav).stem, "minutes": round(length(wav) / 60, 1), "embedding": Path(embedding).stem if embedding else "default",
           "threads": threads, "shift": shift, "apart": apart, "seconds": round(took), "rtf": round(took / length(wav), 3),
           "peak_mb": round(peak / (1e6 if sys.platform == "darwin" else 1e3))}
    ref = Path(wav).with_suffix(".json")
    return {**out, **compare(json.loads(ref.read_text()), found)} if ref.exists() else out


def numbers(text: str) -> list[float]:
    return [float(x) for x in text.split(",")]


def plain(text: str) -> list[str]:
    return re.findall(r"[a-z0-9']+", text.lower())


def wrong_words(said: list[str], heard: list[str]) -> float:
    import difflib   # close enough for a benchmark, and quick on thousands of words
    same = sum(m.size for m in difflib.SequenceMatcher(None, said, heard, autojunk=False).get_matching_blocks())
    return 1 - same / max(len(said), 1)


def speech(wav: str, model: str, threads: int, window: float) -> dict:
    """The recording through the engine as the pipeline does it: a process of its own, and windows of a WAV each."""
    import transcribe_meetings as tm
    tm.WINDOW_S, tm.HOP_S, tm.SEAM_S, tm.ASR_MODEL = window, window - 5, 2.5, "cohere-nano"   # so that windows() cuts
    engine = subprocess.Popen(["/usr/bin/time", "-l" if sys.platform == "darwin" else "-v", sys.executable, intel_engine.__file__, "serve",
                               "--model", model, "--threads", str(threads)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    began = time.monotonic()
    assert engine.stdout.readline().strip() == "READY", engine.stderr.read()
    loaded = time.monotonic() - began
    clip = Path(wav).with_name(f"clip-{threads}-{window:.0f}.wav")

    def listen(a: float, b: float) -> list:
        tm.extract_wav(Path(wav), clip, a, b)
        engine.stdin.write(f"{clip}\n")
        engine.stdin.flush()
        said = json.loads(engine.stdout.readline())
        if "error" in said:
            raise RuntimeError(said["error"])
        return [tm.Word(t, s + a, e + a, confidence=c) for t, s, e, c in said["words"]]
    began, words, heard = time.monotonic(), [], 0.0
    for a, b in tm.windows(0.0, length(wav)):
        words = tm.join_words(words, listen(max(0.0, a), b), (a + heard) / 2)
        heard = b
    took = time.monotonic() - began
    engine.stdin.close()
    said = engine.stderr.read()
    peak = re.search(r"(\d+)\s+maximum resident set size|Maximum resident set size \(kbytes\): (\d+)", said)
    out = {"model": Path(model).name, "wav": Path(wav).stem, "minutes": round(length(wav) / 60, 1), "threads": threads, "window": window,
           "load_s": round(loaded, 1), "seconds": round(took), "rtf": round(took / length(wav), 3),
           "peak_mb": round(int(peak[1]) / 1e6 if peak[1] else int(peak[2]) / 1e3), "words": len(words)}
    ref = json.loads(Path(wav).with_suffix(".json").read_text())
    if len(ref[0]) == 4:
        out["wrong_words"] = round(wrong_words(plain(" ".join(r[3] for r in ref)), plain(" ".join(w.text for w in words))), 4)
        begins = [min((abs(w.start - r[1]) for w in words if plain(w.text)[:1] == plain(r[3])[:1]), default=9.0) for r in ref]
        ends = [min((abs(w.end - r[2]) for w in words if plain(w.text)[-1:] == plain(r[3])[-1:]), default=9.0) for r in ref]
        out["first_word_off_s"], out["last_word_off_s"] = (round(sorted(x)[len(x) // 2], 3) for x in (begins, ends))
        out["first_word_off_s_95"] = round(sorted(begins)[int(len(begins) * 0.95)], 3)
        out["out_of_order"] = sum(a.start > b.start for a, b in zip(words, words[1:]))
        out["no_length"] = sum(w.end <= w.start for w in words)
    return out


def nano(wav: str, model: str, threads: int, window: float) -> dict:
    import sherpa_onnx
    folder = Path(model)
    began = time.monotonic()
    engine = sherpa_onnx.OfflineRecognizer.from_cohere_transcribe(
        encoder=str(folder / "cohere-encoder.int8.onnx"), decoder=str(folder / "cohere-decoder.int8.onnx"),
        tokens=str(folder / "tokens.txt"), language="en", num_threads=threads)
    loaded, sound_, text, timed = time.monotonic() - began, intel_engine.samples(wav), [], 0
    began = time.monotonic()
    for i in range(0, len(sound_), int((window - 5) * RATE)):
        stream = engine.create_stream()
        stream.accept_waveform(RATE, sound_[i:i + int(window * RATE)])
        engine.decode_stream(stream)
        text.append(stream.result.text)
        timed += len(stream.result.timestamps)
    took = time.monotonic() - began
    peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / (1e6 if sys.platform == "darwin" else 1e3)
    return {"model": "cohere-nano", "minutes": round(length(wav) / 60, 1), "threads": threads, "window": window, "load_s": round(loaded, 1),
            "seconds": round(took), "rtf": round(took / length(wav), 3), "peak_mb": round(peak), "words": len(" ".join(text).split()),
            "words_with_a_time": timed, "text": text[0][:200]}


def main() -> int:
    ask = argparse.ArgumentParser()
    ask.add_argument("command", choices=("make", "say", "speakers", "speech", "nano"))
    ask.add_argument("what")
    ask.add_argument("--minutes", type=float, default=90)
    ask.add_argument("--model")
    ask.add_argument("--embedding")
    ask.add_argument("--threads", default="4")
    ask.add_argument("--shift", type=numbers, default=[intel_engine.WINDOW_SHIFT])
    ask.add_argument("--apart", type=numbers, default=[intel_engine.SPEAKERS_APART])
    ask.add_argument("--window", type=numbers, default=[35.0])
    ask.add_argument("--at-once", type=int, default=1)
    a = ask.parse_args()
    threads = [int(n) for n in a.threads.split(",")]
    if a.command in ("make", "say"):
        (make if a.command == "make" else say)(Path(a.what), a.minutes)
        return 0
    if a.command == "speakers":
        if a.embedding:   # another model for the voices, beside the same one for who speaks when
            folder = Path(a.model) / f"with-{Path(a.embedding).stem}"
            folder.mkdir(exist_ok=True)
            for name, target in (("segmentation.onnx", Path(a.model) / "segmentation.onnx"), ("embedding.onnx", Path(a.embedding))):
                (folder / name).unlink(missing_ok=True)
                (folder / name).symlink_to(target.resolve())
            a.model = folder
        jobs = [(a.what, a.model, a.embedding, n, s, x) for n in threads for s in a.shift for x in a.apart]
        with ProcessPoolExecutor(a.at_once, max_tasks_per_child=1) as pool:   # each in a new process, for its peak memory
            for got in pool.map(one, jobs):
                print(json.dumps(got), flush=True)
        return 0
    for n in threads:
        for w in a.window:
            print(json.dumps((speech if a.command == "speech" else nano)(a.what, a.model, n, w)), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())

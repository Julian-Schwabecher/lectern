#!/usr/bin/env python3
"""Speech and speaker labels without Apple's Neural Engine: sherpa-onnx on the processor, and transcribe.cpp for a
speech model in a .gguf file, which is how Cohere Transcribe runs without a graphics card.

transcribe_meetings.py starts this with the Python that has these packages, as it starts fluidaudiocli on a
Mac with Apple Silicon. In a process of its own, because the library ends the process on some errors, and one bad
recording must not take the night's other recordings with it.

    intel_engine.py serve --model FOLDER --threads N [--language fr]
        READY once the model is loaded. Then a WAV's path on each line in, and one line of JSON out:
        {"words": [["Hello", 0.24, 0.56, 0.98], ...]} (text, start, end, confidence), or {"error": "..."}.
        With them the "text" where the language has no spaces between words. Only a .gguf is told the language.
    intel_engine.py diarize WAV --model FOLDER --threads N [--speakers N]
        READY, then {"done": 120, "of": 5400} now and then, and at the end {"segments": [["speaker_00", 0.03, 4.2], ...]}.

It exits with NO_ENGINE when the package can't be loaded. An end before READY is never about the recording.

Nothing here is about one system or about when to work: the caller names the folder of the model and the number of
threads. WAVs are 16 kHz, mono, 16 bits.
"""

from __future__ import annotations

import argparse
import array
import json
import math
import os
import sys
import time
import wave
from pathlib import Path

NO_ENGINE = 3

RATE = 16000
SPEECH_FILES = ("encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt")
SPEAKER_FILES = ("segmentation.onnx", "embedding.onnx")
FRAME_S = 0.08        # what one step of Parakeet's encoder covers, so the shortest a word can be
MARKS = set(".,?!;:…")

# How speakers are told apart: the voices in windows of 10 s are compared, one window every WINDOW_SHIFT of that. On
# readings put together with bench/intel_speech.py, 0.1 found the same speakers as 0.5 in five times the time.
WINDOW_SHIFT = 0.5
# Two voices further apart than this are two people. From 0.7 to 0.9 those readings came out the same. Below that one
# reader became several people, which costs a lecture its text: only the main speaker's turns are all kept.
SPEAKERS_APART = 0.8


def say(value: object) -> None:
    print(value if isinstance(value, str) else json.dumps(value, ensure_ascii=False), flush=True)


def samples(path: str) -> array.array:
    """The sound of a WAV as the library wants it: numbers from -1 to 1."""
    with wave.open(path, "rb") as w:
        if (w.getnchannels(), w.getsampwidth(), w.getframerate()) != (1, 2, RATE):
            raise ValueError(f"{Path(path).name} is not a 16 kHz mono WAV of 16 bits")
        raw = array.array("h", w.readframes(w.getnframes()))
    if sys.byteorder == "big":
        raw.byteswap()
    return array.array("f", (s / 32768 for s in raw))


def join_tokens(tokens: list[str], starts: list[float], lengths: list[float], log_probs: list[float]) -> list[list]:
    """The words of a transducer's tokens: [text, start, end, confidence]. A token that begins with a space, which the
    model writes as ▁, begins a word. A word ends with its last letter: a full stop is written after the pause."""
    words: list[list] = []
    scores: list[list[float]] = []
    for i, token in enumerate(tokens):
        if token.startswith("<") and token.endswith(">"):   # <unk>
            continue
        text = token.replace("▁", " ")
        start = float(starts[i])
        end = start + (float(lengths[i]) if i < len(lengths) else 0.0)
        if text.startswith(" ") or not words:
            words.append(["", start, start + FRAME_S])
            scores.append([])
        text = text.strip()
        if not text:
            continue
        word = words[-1]
        if not word[0]:   # the space was a token of its own: the word begins here
            word[1], word[2] = start, start + FRAME_S
        word[0] += text
        if not set(text) <= MARKS:
            word[2] = max(word[2], end)
        if i < len(log_probs):
            scores[-1].append(math.exp(min(0.0, float(log_probs[i]))))
    out = []
    for word, score in zip(words, scores):
        if word[0]:
            out.append([word[0], round(word[1], 3), round(word[2], 3), round(sum(score) / len(score), 4) if score else None])
    for word, after in zip(out, out[1:]):   # a length is the model's guess, and must not reach into the next word
        if word[1] < after[1] < word[2]:
            word[2] = after[1]
    return out


def recognizer(folder: Path, threads: int):
    import sherpa_onnx
    encoder, decoder, joiner, tokens = (str(folder / name) for name in SPEECH_FILES)
    return sherpa_onnx.OfflineRecognizer.from_transducer(
        encoder=encoder, decoder=decoder, joiner=joiner, tokens=tokens, num_threads=threads,
        sample_rate=RATE, feature_dim=80, decoding_method="greedy_search", model_type="nemo_transducer")


def gguf(folder: Path) -> Path | None:
    """The model's file, where this folder has one for transcribe.cpp."""
    return next(folder.glob("*.gguf"), None)


class Gguf:
    """A model in transcribe.cpp, on the processor. It could use a graphics card too, but no other card than one was tried."""

    def __init__(self, file: Path, threads: int) -> None:
        import transcribe_cpp
        self.cut_off = transcribe_cpp.OutputTruncated   # also the one for a model that goes round in circles
        transcribe_cpp.set_log_callback(lambda level, line: level == 3 and print(line.strip(), file=sys.stderr))
        self.model = transcribe_cpp.Model(str(file), backend="cpu")
        self.session = self.model.session(n_threads=threads)

    def read(self, sound, language: str = "en") -> tuple[str, list[list], bool]:
        """The text of up to 35 s of sound, its words as [text, start, end, confidence], and whether it got to the end."""
        try:
            return self.heard(self.session.run(sound, language=language, timestamps="word", transcript_style="verbatim"))
        except self.cut_off as e:
            return self.heard(e)

    def read_together(self, sounds, language: str = "en") -> list[tuple[str, list[list], bool]]:
        """What read() gives for each, to the letter. Of sounds up to 30 s Cohere writes all the texts at once, and so goes
        through its weights once for a token of each."""
        found = self.session.run_batch(sounds, language=language, timestamps="word", transcript_style="verbatim", return_exceptions=True)
        for said in found:
            if isinstance(said, Exception) and not isinstance(said, self.cut_off):
                raise said
        return [self.heard(said) for said in found]

    def heard(self, said) -> tuple[str, list[list], bool]:
        whole = not isinstance(said, self.cut_off)
        if not whole:
            said = said.partial_result
        if not said:
            return "", [], whole
        words = []
        for w in said.words:
            sure = [t.p for t in said.tokens[w.first_token:w.first_token + w.n_tokens] if t.p == t.p]   # not a NaN
            if w.text.strip():
                words.append([w.text.strip(), w.t0_ms / 1000, w.t1_ms / 1000, round(sum(sure) / len(sure), 4) if sure else None])
        return said.text.strip(), words, whole


def hear(engine, path: str, language: str = "en") -> tuple[str, list[list], bool]:
    """The text and the words of one short WAV, and whether the model got to its end."""
    sound = samples(path)
    if len(sound) < RATE // 10:   # the model fails on less than a few frames, and nobody says anything in it
        return "", [], True
    if isinstance(engine, Gguf):
        return engine.read(sound, language)
    stream = engine.create_stream()
    stream.accept_waveform(RATE, sound)
    engine.decode_stream(stream)
    said = stream.result
    if len(said.timestamps) != len(said.tokens):
        raise RuntimeError("the model gave no times for its words")
    return "", join_tokens(said.tokens, said.timestamps, said.durations, said.ys_log_probs), True


def serve(folder: Path, threads: int, language: str = "en") -> int:
    file = gguf(folder)
    engine = Gguf(file, threads) if file else recognizer(folder, threads)
    say("READY")
    for line in sys.stdin:
        path = line.rstrip("\n")
        if not path:
            continue
        try:
            text, words, whole = hear(engine, path, language)
            say({"words": words, **({} if whole else {"cut_off": True}), **({"text": text} if language in ("ja", "zh") else {})})
        except Exception as e:  # the next clip may be fine
            say({"error": f"{type(e).__name__}: {e}"})
    return 0


def diarizer(folder: Path, threads: int, speakers: int | None):
    import sherpa_onnx as so
    segmentation, embedding = (str(folder / name) for name in SPEAKER_FILES)
    config = so.OfflineSpeakerDiarizationConfig(
        segmentation=so.OfflineSpeakerSegmentationModelConfig(
            pyannote=so.OfflineSpeakerSegmentationPyannoteModelConfig(model=segmentation, window_shift_ratio=WINDOW_SHIFT),
            num_threads=threads),
        embedding=so.SpeakerEmbeddingExtractorConfig(model=embedding, num_threads=threads),
        clustering=so.FastClusteringConfig(num_clusters=speakers or -1, threshold=SPEAKERS_APART),
        min_duration_on=0.3, min_duration_off=0.5)
    if not config.validate():
        raise RuntimeError(f"the speaker models in {folder} can't be used")
    return so.OfflineSpeakerDiarization(config)


def diarize(path: str, folder: Path, threads: int, speakers: int | None) -> int:
    engine = diarizer(folder, threads, speakers)
    say("READY")
    told = time.monotonic()

    def progress(done: int, of: int) -> int:
        nonlocal told
        if time.monotonic() - told > 10:
            told = time.monotonic()
            say({"done": done, "of": of})
        return 0

    found = engine.process(samples(path), callback=progress).sort_by_start_time()
    say({"segments": [[f"speaker_{s.speaker:02}", round(s.start, 3), round(s.end, 3)] for s in found]})
    return 0


def main(argv: list[str] | None = None) -> int:
    ask = argparse.ArgumentParser(description="Speech and speaker labels on the processor.")
    ask.add_argument("command", choices=("serve", "diarize"))
    ask.add_argument("wav", nargs="?")
    ask.add_argument("--model", required=True, type=Path)
    ask.add_argument("--threads", type=int, default=1)
    ask.add_argument("--speakers", type=int)
    ask.add_argument("--language", default="en")
    args = ask.parse_args(argv)
    try:
        if args.command == "serve" and gguf(args.model):
            import transcribe_cpp  # noqa: F401
        else:
            import sherpa_onnx  # noqa: F401
    except ImportError as e:
        print(f"the speech engine can't be loaded: {e}", file=sys.stderr)
        return NO_ENGINE
    if sys.platform == "win32":   # the library opens tokens.txt by the bytes of its name, and a user's name can have an é in it
        args.wav = args.wav and os.path.abspath(args.wav)
        os.chdir(args.model)
        args.model = Path(".")
    if args.command == "serve":
        return serve(args.model, args.threads, args.language)
    if not args.wav:
        ask.error("diarize needs a WAV")
    return diarize(args.wav, args.model, args.threads, args.speakers)


if __name__ == "__main__":
    sys.exit(main())

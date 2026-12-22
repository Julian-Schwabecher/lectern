"""The live draft: words that appear while the lecture is still being recorded.

The recording is one beep a second, each at its own pitch, and the stand-in model answers with the beeps it really
hears in the sound it is given. So a chunk cut at the wrong place, a word heard twice and a word lost all show.
"""
from __future__ import annotations

import json
import subprocess
import threading
import time
from pathlib import Path

from bed import FAKES, PIPELINE, RUN, Box, at_work, case, expect, ffmpeg, load_json, same

EAR = r'''#!/usr/bin/python3
"""Hears beeps: a beep at 300 + 100 k Hz is the word "w<k>"."""
import array, json, os, sys, wave
from pathlib import Path


def heard(path):
    with wave.open(path) as f:
        rate, s = f.getframerate(), array.array("h", f.readframes(f.getnframes()))
    step, found, i = rate // 50, [], 0
    loud = [max((abs(x) for x in s[j:j + step]), default=0) > 1500 for j in range(0, len(s), step)]
    while i < len(loud):
        if not loud[i]:
            i += 1
            continue
        end = i
        while end < len(loud) and loud[end]:
            end += 1
        part = s[i * step:end * step]
        if end - i >= 5:   # a tenth of a second, or it is not a word
            crossings = sum(1 for a, b in zip(part, part[1:]) if a < 0 <= b)
            found.append(("w%d" % round((crossings * rate / len(part) - 300) / 100), i / 50, end / 50))
        i = end
    return found


args, home = sys.argv[1:], Path(os.environ["BED_PLANS"])
if args[0] not in ("transcribe", "cohere-transcribe"):   # who speaks when: the usual stand-in knows
    os.execv(os.environ["BED_FLUID"], [os.environ["BED_FLUID"], *args])
with open(home / "ear.log", "a") as f:
    f.write(" ".join(args[:2]) + "\n")
if (home / "deaf").exists():
    sys.exit("the model cannot be loaded")
if args[0] == "cohere-transcribe" and "--serve" in args:
    print("READY", flush=True)
    for n, line in enumerate(sys.stdin):
        if line.strip() == "QUIT" or (n == 1 and (home / "dies").exists()):
            break
        for w in heard(line.strip()):
            print("[%.3f - %.3f] %s" % (w[1], w[2], w[0]), flush=True)
        print("---END---", flush=True)
elif args[0] == "cohere-transcribe":
    for w in heard(args[1]):
        print("[%.3f - %.3f] %s" % (w[1], w[2], w[0]))
else:
    words = [{"word": w, "startTime": a, "endTime": b, "confidence": 0.9} for w, a, b in heard(args[1])]
    Path(args[args.index("--output-json") + 1]).write_text(json.dumps({"text": " ".join(w["word"] for w in words), "wordTimings": words}))
'''
FAST = {"LIVE_CHUNK_S": 2, "LIVE_POLL_S": 0.05, "LIVE_HOLD_S": 0.5, "LIVE_OVERLAP_S": 1, "MODEL_FAST": "v2"}


class Lecture:
    """A recording that grows, and the live worker that follows it."""

    def __init__(self, box: Box, seconds: int, **env):
        self.box, self.seconds = box, seconds
        self.audio, self.cache = box.work / "meeting-7c2e.caf", box.work / "meeting-7c2e.draft.json"
        self.stop, self.publish = box.work / "meeting-7c2e.stop", box.meetings / "live-draft.json"
        ear = box.write("ear", EAR)
        ear.chmod(0o755)
        whole = box.root / "whole.caf"
        ffmpeg("-f", "lavfi", "-i", f"aevalsrc='if(lt(mod(t,1),0.6),0.5*sin(2*PI*(300+100*floor(t))*t),0)':d={seconds}:s=48000",
               "-c:a", "pcm_s16le", whole)
        self.sound = whole.read_bytes()
        self.header = len(self.sound) - seconds * 96000
        self.grow(0.2)
        self.worker = box.start([RUN.python, PIPELINE, "--live", self.audio, "--cache", self.cache, "--stop-file", self.stop,
                                 "--publish", self.publish, "--title", "Calculus", "--class", "Calculus",
                                 "--started-at", "2026-11-04T14:10:00Z"], env={**FAST, "FLUIDAUDIO_BIN": ear, **env})

    def grow(self, to: float) -> None:
        with open(self.audio, "ab") as f:
            f.write(self.sound[self.audio.stat().st_size:self.header + int(to * 48000) * 2])

    def drafted(self, to: float) -> dict:
        """Grow the recording and wait until the draft has caught up."""
        self.grow(to)
        return self.box.until(f"the draft did not reach {to} s: {self.worker.said.read_text()[-300:]}", lambda: self.reads(to - 0.8))

    def reads(self, least: float) -> dict | None:
        data = load_json(self.publish) if self.publish.exists() else {}
        return data if data.get("committed", 0) >= least else None

    def end(self, code: int = 0) -> dict:
        self.stop.touch()
        same(self.worker.wait(20), code, f"the worker's exit ({self.worker.said.read_text()[-300:]})")
        return load_json(self.publish)


def told(data: dict) -> list[str]:
    return [w["text"] for w in data["words"]]


def all_words(seconds: int) -> list[str]:
    return [f"w{k}" for k in range(seconds)]


def on_time(data: dict) -> None:
    off = {w["text"]: w["start"] for w in data["words"] if abs(w["start"] - int(w["text"][1:])) > 0.15}
    same(off, {}, "words with a wrong time")


@case("live", "every-word-once")
def every_word(box: Box):
    "Every word is drafted once, in order, at its own time, however the recording was cut into chunks."
    lecture = Lecture(box, 12)
    for to in (3.4, 6.4, 9.4):
        data = lecture.drafted(to)
        same(told(data), all_words(int(to)), f"words after {to} s")
        same(data["complete"], False, "complete while recording")
    lecture.grow(12)
    data = lecture.end()
    same(told(data), all_words(12), "words after Stop")
    on_time(data)


@case("live", "a-word-at-the-cut", known="a word that starts just before a chunk ends is in neither chunk, so it is missing from the draft")
def at_the_cut(box: Box):
    "A word that begins just as a chunk ends is heard in the next one."
    lecture = Lecture(box, 8)
    lecture.drafted(4.55)   # the chunk ends half a second earlier, 0.05 s into w4
    lecture.grow(8)
    same(told(lecture.end()), all_words(8), "words")


@case("live", "the-documented-file")
def documented(box: Box):
    "live-draft.json has exactly the fields the guide lists, and says how far the draft has got."
    lecture = Lecture(box, 5)
    data = lecture.drafted(3.4)
    words, duration, committed = data.pop("words"), data.pop("duration"), data.pop("committed")
    same(data, {"schema": 1, "stage": "live", "source": "meeting-7c2e.caf", "title": "Calculus",
                "started_at": "2026-11-04T14:10:00Z", "complete": False, "engine": "parakeet", "asr_model": "v2",
                "class": "Calculus"}, "the fields")
    expect(abs(duration - 3.4) < 0.1 and abs(committed - 2.9) < 0.1, f"duration {duration}, committed {committed}")
    expect({"text", "start", "end", "confidence"} <= set(words[0]), f"a word has {sorted(words[0])}")
    last = lecture.end()
    same((last["complete"], round(last["committed"]), round(last["duration"])), (True, 3, 3), "the file after Stop")


@case("live", "never-half-a-file")
def never_half(box: Box):
    "Someone who reads live-draft.json at any moment gets whole JSON."
    lecture = Lecture(box, 10, LIVE_CHUNK_S=0.5, LIVE_HOLD_S=0.1)
    broken, reads, over = [], [], threading.Event()

    def reader():
        while not over.is_set():
            try:
                reads.append(len(json.loads(lecture.publish.read_text())["words"]))
            except FileNotFoundError:
                pass
            except ValueError as e:
                broken.append(str(e))
    watcher = threading.Thread(target=reader)
    watcher.start()
    try:
        for n in range(2, 21):
            seen, end = len(set(reads)), time.monotonic() + 1.5
            lecture.grow(n / 2)
            while len(set(reads)) == seen < 8 and time.monotonic() < end:   # a busy Mac takes longer to hear it
                time.sleep(0.02)
        lecture.end()
    finally:
        over.set()
        watcher.join()
    same(broken[:3], [], f"broken reads out of {len(reads)}")
    expect(len(set(reads)) >= 3, f"the file did not grow while it was read: {sorted(set(reads))}")


@case("live", "speech-process-dies")
def process_dies(box: Box):
    "When the speech process that is kept open dies in the middle, no word is lost."
    from suites.fastpass import cohere_ready
    cohere_ready(box)
    (box.plans / "dies").touch()
    lecture = Lecture(box, 9, MODEL_FAST="cohere-nano")
    lecture.drafted(3.4)
    lecture.drafted(6.4)
    lecture.grow(9)
    data = lecture.end()
    same(told(data), all_words(9), "words")
    log = (box.plans / "ear.log").read_text()
    expect("--serve" in log and log.count("cohere-transcribe /") >= 1, f"the model was called so: {log}")


@case("live", "no-model")
def no_model(box: Box):
    "Without a working model the worker gives up and says so, and leaves no draft that looks finished."
    (box.plans / "deaf").touch()
    lecture = Lecture(box, 4)
    lecture.grow(4)
    same(lecture.worker.wait(20), 1, "the worker's exit")
    expect("live draft FAILED" in lecture.worker.said.read_text(), lecture.worker.said.read_text())
    same(load_json(lecture.publish)["complete"], False, "live-draft.json says it is complete")
    expect(not lecture.cache.exists(), "a draft was left for the fast pass")


@case("live", "waits-for-power")
def waits(box: Box):
    "On battery, with Transcribe set to plugged in, nothing is drafted and the model is not started."
    box.plan("pmset", {"ac": False})
    lecture = Lecture(box, 3, TRANSCRIBE_WHEN="plugged")
    lecture.grow(3)
    same(lecture.worker.wait(20), 0, "the worker's exit")
    expect(not lecture.publish.exists() and not (box.plans / "ear.log").exists(), "something was drafted")


@case("live", "stopped-before-any-sound")
def no_sound(box: Box):
    "A recording that never got a file ends without words and without an error."
    lecture = Lecture(box, 3)
    lecture.audio.unlink()
    data = lecture.end()
    same((data["words"], data["complete"]), ([], True), "the draft")


def ears(box: Box) -> Path:
    """The runtime the app brings, with the model that hears beeps."""
    runtime = box.work / "runtime"
    for name, target in (("python/bin/python3", RUN.python), ("bin/ffmpeg", ffmpeg.exe), ("bin/ffprobe", ffmpeg.exe.replace("ffmpeg", "ffprobe"))):
        (runtime / name).parent.mkdir(parents=True, exist_ok=True)
        (runtime / name).symlink_to(target)
    ear = box.write("ear", EAR)
    ear.chmod(0o755)
    return ear


def recording(box: Box, seconds: int, ear: Path, when: str = ""):
    """The app while it records a beep a second, and the file its live draft is in."""
    import suites.flow as flow
    sound = box.root / "lecture.wav"
    ffmpeg("-f", "lavfi", "-i", f"aevalsrc='if(lt(mod(t,1),0.6){when},0.5*sin(2*PI*(300+100*floor(t))*t),0)':d={seconds}:s=48000", sound)
    env = {**FAST, "LIVE_CHUNK_S": 4, "LIVE_DRAFT": "1", "FLUIDAUDIO_BIN": ear, "LECTERN_FILE_MIC": sound}
    app = box.start([box.binary, "--uitest-flow", sound, box.out, "--class", "Calculus", *flow.SET], env=env)
    return app, box.meetings / "live-draft.json"


def command_of(pid: int) -> str:
    return subprocess.run(["/bin/ps", "-wwo", "command=", "-p", str(pid)], capture_output=True, text=True).stdout


@case("live", "app-dies", timeout=60, known="After a crash in a recording the live draft's process never ends: it waits "
      "for a stop file that only the app writes, and holds the speech model until the Mac restarts (live_draft in transcribe_meetings.py)")
def app_dies(box: Box):
    "When the app dies while recording, the process that writes the live draft ends too, at the latest when the app is opened again."
    from suites.ui import click_through
    app, live = recording(box, 30, ears(box))
    box.until("no words while it was recording", lambda: live.exists() and told(load_json(live)))
    helper = [pid for pid, _ in at_work(box.plans) if "--live" in command_of(pid)]
    same(len(helper), 1, "processes that write the live draft")
    box.stop(app)
    click_through(box, {"next": ["page Overview", "dump"]})
    box.until("the live draft's process still runs, with the app gone", lambda: "--live" not in command_of(helper[0]), 5)


@case("live", "app-to-transcript", timeout=90)
def app_to_transcript(box: Box):
    "In the app: words appear while it records, and after Stop the transcript has every word, whether the draft was finished or not."
    ear = ears(box)
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101\n")
    # Quiet from 2.6 s to 6 s, so the end of the first chunk (4 to 5.5 s) cuts no word.
    said = ["w0", "w1", "w2", "w6", "w7"]
    app, live = recording(box, 8, ear, "*(lt(t,3)+gte(t,6))")
    early = box.until("no words while it was recording", lambda: live.exists() and app.poll() is None and told(load_json(live)))
    same(early, said[:3], "the words while it was recording")
    app.wait(40)
    saved = next(box.inbox.glob("*.m4a"))
    # The flow ends the app right after Stop, before it hands the draft over, so do what the app does next.
    for cache in box.work.glob("*.draft.json"):
        cache.rename(saved.with_suffix(".draft.json"))
    for left in box.inbox.glob("*.draft-pending"):
        left.unlink()
    box.plan("fluidaudiocli", {"segments": [["1", 0, 8]]})
    box.pipeline(saved, env={**FAST, "FLUIDAUDIO_BIN": ear, "CLASSIFIER": "off", "NOTES": "0", "BED_FLUID": FAKES / "bin/fluidaudiocli"})
    data = load_json(next((box.transcripts / "Calculus").glob("*[!t].json")))
    same(" ".join(t["text"] for t in data["turns"]).lower().replace(".", ""), " ".join(said), "the transcript")
    same(live.exists(), False, "live-draft.json is still there after the transcript")

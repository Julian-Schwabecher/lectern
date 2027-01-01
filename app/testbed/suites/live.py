"""The live draft: words that appear while the lecture is still being recorded.

The recording is one beep a second, each at its own pitch, and the stand-in model answers with the beeps it really
hears in the sound it is given. So a window cut at the wrong place, a word heard twice and a word lost all show.

With LIVE_CHUNK_S=2 the model hears 7 s at a time, one window every 2 s: 2.5 s on either side of a window are heard
again in the next, and count there. The end of a recording that goes on is left alone for LIVE_HOLD_S.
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
import array, json, os, sys, time, wave
from pathlib import Path


def heard(path):
    with wave.open(path) as f:
        rate, s = f.getframerate(), array.array("h", f.readframes(f.getnframes()))
    with open(home / "clips.log", "a") as f:
        f.write("%.1f\n" % (len(s) / rate))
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
if (home / "slow").exists():
    time.sleep(60)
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
FAST = {"LIVE_CHUNK_S": 2, "LIVE_POLL_S": 0.05, "LIVE_HOLD_S": 0.5, "MODEL_FAST": "v2"}


class Lecture:
    """A recording that grows, and the live worker that follows it."""

    def __init__(self, box: Box, seconds: int, early: float = 0, pitches: int = 100, rate: int = 48000, **env):
        self.box, self.seconds, self.rate = box, seconds, rate
        self.audio, self.cache = box.work / "meeting-7c2e.caf", box.work / "meeting-7c2e.draft.json"
        self.stop, self.publish = box.work / "meeting-7c2e.stop", box.meetings / "live-draft.json"
        ear = box.write("ear", EAR)
        ear.chmod(0o755)
        whole = box.root / "whole.caf"
        at = f"(t+{early})"   # every beep that much before its second
        pitch = f"300+100*mod(floor({at})+floor({at}/{pitches}),{pitches})"   # one further each time round, or it would be a loop
        ffmpeg("-f", "lavfi", "-i", f"aevalsrc='if(lt(mod({at},1),0.6),0.5*sin(2*PI*({pitch})*t),0)':d={seconds}:s={rate}",
               "-c:a", "pcm_s16le", whole)
        self.sound = whole.read_bytes()
        self.header = len(self.sound) - seconds * rate * 2
        self.grow(0.2)
        self.worker = box.start([RUN.python, PIPELINE, "--live", self.audio, "--cache", self.cache, "--stop-file", self.stop,
                                 "--publish", self.publish, "--title", "Calculus", "--class", "Calculus",
                                 "--started-at", "2026-11-04T14:10:00Z"], env={**FAST, "FLUIDAUDIO_BIN": ear, **env})

    def grow(self, to: float) -> None:
        with open(self.audio, "ab") as f:
            f.write(self.sound[self.audio.stat().st_size:self.header + int(to * self.rate) * 2])

    def drafted(self, to: float, reaches: float) -> dict:
        """Grow the recording and wait until the draft has caught up."""
        self.grow(to)
        return self.box.until(f"with {to} s recorded the draft did not reach {reaches} s: {self.worker.said.read_text()[-300:]}",
                              lambda: self.reads(reaches))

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
    "Every word is drafted once, in order, at its own time, however the recording was cut into windows."
    lecture = Lecture(box, 16)
    for to, reaches in ((7.6, 4.5), (9.6, 6.5), (13.6, 10.5)):   # one window, one more, and two at once
        data = lecture.drafted(to, reaches)
        same((told(data), data["committed"]), (all_words(int(reaches) + 1), reaches), f"words after {to} s")
        same(data["complete"], False, "complete while recording")
    lecture.grow(16)
    data = lecture.end()
    same(told(data), all_words(16), "words after Stop")
    on_time(data)


@case("live", "the-usual-windows")
def usual_windows(box: Box):
    "With the usual model and settings, a draft is made as soon as three whole windows of 35 s are there, one every 30 s, and every word comes out once."
    from suites.fastpass import cohere_ready
    cohere_ready(box)
    lecture = Lecture(box, 100, pitches=15, MODEL_FAST="cohere-nano", LIVE_CHUNK_S=None)   # its pitches are too close to tell 100 apart
    words = [f"w{(k + k // 15) % 15}" for k in range(100)]
    lecture.grow(95)
    box.until("the worker did not start", lecture.publish.exists)
    time.sleep(0.5)   # it looks every 0.05 s, and must not begin with the two windows that are whole
    same(told(lecture.drafted(96, 92.5)), words[:93], "words after 96 s")
    first = next(line for line in lecture.worker.said.read_text().splitlines() if "cached" in line)
    expect("93 words" in first, f"the first draft was made too early: {first}")
    lecture.grow(100)
    data = lecture.end()
    same(told(data), words, "words after Stop")
    same([k for k, w in enumerate(data["words"]) if abs(w["start"] - k) > 0.15], [], "words with a wrong time")
    same((box.plans / "clips.log").read_text().split(), ["35.0"] * 3 + ["10.0"], "the windows")


@case("live", "asks-ffprobe-only-when-it-matters")
def asks_seldom(box: Box):
    "While a recording is too short for the next window, no ffprobe is started to find that out. A file of another kind is still asked for its length."
    asked = box.plans / "ffprobe.log"
    probe = box.write("ffprobe", f'#!/bin/sh\necho x >> "{asked}"\nexec "{ffmpeg.exe.replace("ffmpeg", "ffprobe")}" "$@"\n')
    probe.chmod(0o755)
    times = lambda: len(asked.read_text().split())
    lecture = Lecture(box, 12, FFPROBE=probe)
    box.until("the worker did not start", lecture.publish.exists)
    lecture.grow(7.3)   # the first window needs 7.5 s
    time.sleep(1)   # it looks every 0.05 s
    same(times(), 1, "times ffprobe was started, the one before the first look included")
    same(told(lecture.drafted(7.6, 4.5)), all_words(5), "words after 7.6 s")
    before = times()
    lecture.grow(9.3)
    time.sleep(1)
    same(times(), before, "times ffprobe was started, once the first window was drafted")
    lecture.grow(12)
    same(told(lecture.end()), all_words(12), "words after Stop")
    lecture.publish.unlink()
    lecture.stop.unlink()
    lecture.audio.unlink()
    other = Lecture(box, 8, rate=24000, FFPROBE=probe)   # half the bytes a second, so its size would say 4 s
    same(told(other.drafted(8, 4.5)), all_words(5), "words of a recording at 24 kHz")
    other.end()


@case("live", "a-word-at-the-cut")
def at_the_cut(box: Box):
    "A word that is being said where a window ends is heard whole in the next one."
    lecture = Lecture(box, 12, early=0.2)   # the first window ends at 7 s, between the start of w7 at 6.8 s and its end at 7.4 s
    lecture.drafted(7.6, 4.5)
    lecture.drafted(9.6, 6.5)
    lecture.grow(12)
    same(told(lecture.end()), all_words(13), "words")


@case("live", "the-documented-file")
def documented(box: Box):
    "live-draft.json has exactly the fields the guide lists, and says how far the draft has got."
    lecture = Lecture(box, 8)
    data = lecture.drafted(7.6, 4.5)
    words, duration, committed = data.pop("words"), data.pop("duration"), data.pop("committed")
    same(data, {"schema": 1, "stage": "live", "source": "meeting-7c2e.caf", "title": "Calculus",
                "started_at": "2026-11-04T14:10:00Z", "complete": False, "engine": "parakeet", "asr_model": "v2",
                "class": "Calculus"}, "the fields")
    expect(abs(duration - 7.6) < 0.1 and committed == 4.5, f"duration {duration}, committed {committed}")
    expect({"text", "start", "end", "confidence"} <= set(words[0]), f"a word has {sorted(words[0])}")
    last = lecture.end()
    same((last["complete"], round(last["committed"], 1), round(last["duration"], 1)), (True, 7.6, 7.6), "the file after Stop")


@case("live", "never-half-a-file")
def never_half(box: Box):
    "Someone who reads live-draft.json at any moment gets whole JSON."
    lecture = Lecture(box, 15, LIVE_CHUNK_S=1, LIVE_HOLD_S=0.1)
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
        for n in range(7, 16):   # the first window is heard at 6.1 s, and then one every second
            seen, end = len(set(reads)), time.monotonic() + 1.5
            lecture.grow(n)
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
    lecture = Lecture(box, 12, MODEL_FAST="cohere-nano")
    lecture.drafted(7.6, 4.5)
    lecture.drafted(9.6, 6.5)
    lecture.grow(12)
    data = lecture.end()
    same(told(data), all_words(12), "words")
    log = (box.plans / "ear.log").read_text()
    expect("--serve" in log and log.count("cohere-transcribe /") >= 1, f"the model was called so: {log}")


@case("live", "no-model")
def no_model(box: Box):
    "Without a working model the worker gives up and says so, and leaves no draft that looks finished."
    (box.plans / "deaf").touch()
    lecture = Lecture(box, 8)
    lecture.grow(8)
    same(lecture.worker.wait(20), 1, "the worker's exit")
    expect("live draft FAILED" in lecture.worker.said.read_text(), lecture.worker.said.read_text())
    same(load_json(lecture.publish)["complete"], False, "live-draft.json says it is complete")
    expect(not lecture.cache.exists(), "a draft was left for the fast pass")


@case("live", "takes-too-long-after-stop")
def too_long(box: Box):
    "When the worker takes too long after Stop, Lectern ends it. The recording's second name goes then too, or the deleted sound would stay on the disk."
    lecture, log = Lecture(box, 12), box.plans / "ear.log"
    lecture.drafted(7.6, 4.5)
    names = lambda: [p.name for p in (box.root / "temp").glob("meeting-live-*/*")]
    expect("meeting-7c2e.caf" in names(), f"no second name to look for: {names()}")
    (box.plans / "slow").touch()
    before = log.read_text()
    lecture.grow(12)
    lecture.stop.touch()
    box.until("the model was not asked for the rest", lambda: log.read_text() != before)
    lecture.worker.terminate()
    same((lecture.worker.wait(10), names()), (1, []), "the worker's exit, and what it leaves in the temporary folder")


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
    box.put_draft_models()   # the app starts the live draft itself
    sound = box.root / "lecture.wav"
    ffmpeg("-f", "lavfi", "-i", f"aevalsrc='if(lt(mod(t,1),0.6){when},0.5*sin(2*PI*(300+100*floor(t))*t),0)':d={seconds}:s=48000", sound)
    env = {**FAST, "LIVE_CHUNK_S": 4, "LIVE_DRAFT": "1", "FLUIDAUDIO_BIN": ear, "LECTERN_FILE_MIC": sound}
    app = box.start([box.binary, "--uitest-flow", sound, box.out, "--class", "Calculus", *flow.SET], env=env)
    return app, box.meetings / "live-draft.json"


def command_of(pid: int) -> str:
    return subprocess.run(["/bin/ps", "-wwo", "command=", "-p", str(pid)], capture_output=True, text=True).stdout


@case("live", "app-dies", timeout=60)
def app_dies(box: Box):
    "When the app dies while recording, the process that writes the live draft ends too, at the latest when the app is opened again."
    from suites.ui import click_through
    app, live = recording(box, 30, ears(box))
    box.until("no words while it was recording", lambda: live.exists() and told(load_json(live)))
    helper = [pid for pid, _ in at_work(box.plans) if "--live" in command_of(pid)]
    same(len(helper), 1, "processes that write the live draft")
    box.stop(app)
    click_through(box, {"next": ["page Today", "dump"]})
    box.until("the live draft's process still runs, with the app gone", lambda: "--live" not in command_of(helper[0]), 5)


@case("live", "app-to-transcript", timeout=90)
def app_to_transcript(box: Box):
    "In the app: words appear while it records, and after Stop the transcript has every word, whether the draft was finished or not."
    ear = ears(box)
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101\n")
    # The first window is the first 9 s, and its words count up to 6.5 s. Quiet from 5.6 s to 8 s, so a recording that starts late has the same words there.
    said = [f"w{k}" for k in range(13) if k not in (6, 7)]
    app, live = recording(box, 13, ear, "*(lt(t,6)+gte(t,8))")
    early = box.until("no words while it was recording", lambda: live.exists() and app.poll() is None and told(load_json(live)))
    same(early, said[:6], "the words while it was recording")
    app.wait(40)
    saved = next(box.inbox.glob("*.m4a"))
    # The flow ends the app right after Stop, before it hands the draft over, so do what the app does next.
    for cache in box.work.glob("*.draft.json"):
        cache.rename(saved.with_suffix(".draft.json"))
    for left in box.inbox.glob("*.draft-pending"):
        left.unlink()
    box.plan("fluidaudiocli", {"segments": [["1", 0, 13]]})
    box.pipeline(saved, env={**FAST, "FLUIDAUDIO_BIN": ear, "CLASSIFIER": "off", "NOTES": "0", "BED_FLUID": FAKES / "bin/fluidaudiocli"})
    data = load_json(next((box.transcripts / "Calculus").glob("*[!t].json")))
    same(" ".join(t["text"] for t in data["turns"]).lower().replace(".", ""), " ".join(said), "the transcript")
    same(live.exists(), False, "live-draft.json is still there after the transcript")


@case("live", "each-recording-has-its-own-draft", timeout=90)
def each_has_its_own(box: Box):
    "The app gives each recording the draft of its own words, also when the next one is recorded while it is saved."
    from suites.flow import clicked, held_ffmpeg, sounds
    ear = ears(box)
    (box.work / "runtime/bin/ffmpeg").unlink()
    go = held_ffmpeg(box, 1)
    box.put_draft_models()
    sound, other = box.root / "lecture.wav", box.root / "other.wav"
    # The first one says w0 w1 w2 and so on, the other one w8 w9 w8 w9.
    for file, hz in ((sound, "300+100*floor(t)"), (other, "1100+100*mod(floor(t),2)")):
        ffmpeg("-f", "lavfi", "-i", f"aevalsrc='if(lt(mod(t,1),0.6),0.5*sin(2*PI*({hz})*t),0)':d=30:s=48000", file)
    over = f"[ -z \"$(ls '{box.work}' | grep draft.json)\" ] && [ -z \"$(ls '{box.inbox}' | grep draft-pending)\" ]"
    clicked(box, "page Today", "open-window", "record", "wait 6500", "stop", f"shell mv '{other}' '{sound}'", "wait 600", "hotkey", "wait 6500", "sees Saving", f"shell touch '{go}'",
            "gone 20 Saving", "sees Stop & save", "click Stop & save", "until 20 transcribing in the background", *["wait 1000"] * 5, f"shell {over} && touch '{box.root}/handed'",
            **{**FAST, "LIVE_CHUNK_S": 4}, LIVE_DRAFT="1", FLUIDAUDIO_BIN=ear, LECTERN_FILE_MIC=sound)
    expect((box.root / "handed").exists(), f"a draft was not handed over: {box.files(box.work)} {box.files(box.inbox)}")
    saved = sounds(box)
    same(len(saved), 2, "recordings in the Inbox")
    for file, words in zip(saved, (all_words(8), ["w8", "w9"] * 4)):
        draft = load_json(file.with_suffix(".draft.json"))
        said = told(draft)
        expect(len(said) >= 6 and said == words[:len(said)] and draft["complete"], f"the draft of {file.name}: {said}")

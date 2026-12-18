<p align="center">
  <img src="docs/images/icon-256.png" width="128" height="128" alt="Lectern icon">
</p>

<h1 align="center">Lectern</h1>

<p align="center">
  <b>Lecture transcription that runs on your MacBook.</b><br>
  Record a class from the menu bar. Get a speaker-labelled transcript in minutes, and a more accurate one overnight, sorted into the right class.
</p>

<p align="center">
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-required-black">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
  <img alt="Runs locally" src="https://img.shields.io/badge/audio-stays%20on%20your%20Mac-2ea44f">
</p>

---

Lectern is a small set of tools for students who bring a MacBook to class. You record from
the menu bar, and the same Mac transcribes the lecture on its Neural Engine and GPU, with
nothing uploaded and no subscription. Each transcript is filed under its course and comes with
study material.

> **Mac only, for now.** Lectern is built around one MacBook that records and transcribes.
> There is no iPhone or iPad support at the moment.

<p align="center">
  <img src="docs/images/status-window.png" width="560" alt="Lectern's status window: pipeline health, recent lectures with audio quality and notes, and reminder settings">
</p>

## What it does

- **Record from the menu bar.** One click on the Lectern menu bar button, or **Record for
  class ▸** to name it after the class. The file goes straight into Lectern's Inbox when you
  stop. You can also drop in any audio or video file you already have.
- **A fast draft in minutes.** [Parakeet TDT](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2)
  on the Apple Neural Engine transcribes an hour-long lecture in about 80 seconds, with word
  timestamps and speaker labels (pyannote community-1). Both run through
  [FluidAudio](https://github.com/FluidInference/FluidAudio).
- **An accurate version overnight.** While the Mac is plugged in at night,
  [Qwen3-ASR 1.7B](https://huggingface.co/Qwen/Qwen3-ASR-1.7B) runs a second pass, using your
  course vocabulary as hotwords. Where that model fails, the draft's text is kept and marked
  `[unclear]`, never made up. If you have a Linux box with an NVIDIA GPU, the pass can run
  there over SSH instead, about 100 s per lecture.
- **Course vocabulary.** Each class has a plain-text word list: terms to boost, plus known
  mishearings to fix (`Toulmin: Toolman, Tolman`).
- **Sorted automatically.** Lectern learns your weekly timetable from what it has already
  sorted and scores each transcript against every class's vocabulary. In one student's
  semester it filed 37 of 42 lectures correctly and the other 5 as unsorted, never into the
  wrong class.
- **Reminds you to record.** When a class on your calendar starts and you're at your Mac, a
  quiet banner asks whether to record it.
- **Tells you when something breaks.** A watchdog notifies you when a recording is stuck, an
  agent can't start, or drafts are waiting too long. The status window shows the rest.
- **Extras.** Rates each lecture's audio quality, keeps the clearer of two recordings of the
  same lecture, adds slide markers from the course PDFs, labels the Instructor and Students,
  writes `.srt` subtitles, and imports Otter.ai exports.

A transcript looks like this:

```markdown
# 2026-11-04 14.10 Calculus – Limits and continuity

**Instructor** [00:00]: Okay, last time we finished the epsilon-delta definition of a limit…
**Student 1** [04:12]: Does the squeeze theorem need both bounds to be continuous?
**Instructor** [04:18]: Good question. No, only that they have the same limit at that point…
```

## Privacy

By default, **audio and transcripts never leave your Mac**: recording, transcription,
speaker labels and sorting all run on it. Lectern's folder lives in your own iCloud Drive.

Some optional features send data off the Mac. Each is off until you turn it on:

| Setting | What leaves the Mac |
|---|---|
| `ACCURATE_HOST=me@gpu-box` | Audio goes over SSH to your own GPU machine for the accurate pass |
| `CLASSIFIER=haiku` | ~1,000 words of an unsorted transcript go to Claude Haiku (via the [Claude Code](https://claude.com/claude-code) CLI) to pick its class |
| `NOTES=1` | The transcript's text goes to Claude to write study notes: summary, key terms, formulas, logistics, Anki cloze cards |

> **Record responsibly.** Many schools require the instructor's permission to record a
> class, and some courses forbid uploading course material to AI services. Check your
> school's and your instructors' rules before recording, and before turning on `CLASSIFIER=haiku`
> or `NOTES=1`.

## Requirements

- A Mac with Apple Silicon (M1 or later), macOS 13 or later
- Xcode Command Line Tools (`xcode-select --install`) for Swift
- [Homebrew](https://brew.sh) with Python 3.12+ and ffmpeg: `brew install python@3.12 ffmpeg`
- Optional: `poppler` for slide markers, the [Claude Code](https://claude.com/claude-code) CLI
  for Haiku sorting and notes, a Linux machine with an NVIDIA GPU for the fast accurate pass

## Install

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

The base install is the minimum: it builds the FluidAudio CLI, creates
`iCloud Drive/Meetings/{Inbox,Transcripts,Processed,Vocab}` and loads one launchd agent that
transcribes whatever lands in `Inbox/`. The installer then asks about each optional part, with
a short explanation. Everything defaults to **no**:

| Part | What it adds |
|---|---|
| `accurate` | The overnight second pass on this Mac (Qwen3-ASR, ~2.5 GB download) |
| `gpu` | The same pass on your own Linux machine with an NVIDIA GPU, over SSH |
| `watchdog` | A notification when a recording gets stuck or an agent stops |
| `recorder` | The menu bar app: Record button, status window, record reminder |
| `sorting` | Claude Haiku sorts recordings the local rules can't (sends ~1,000 words) |
| `notes` | Claude writes study notes from each transcript (sends the transcript text) |

The installer still offers an `importer` part, left over from an earlier iPhone/iPad
setup. It isn't supported for now: answer no.

Change your mind at any time: `./install.sh --with watchdog,recorder` adds parts,
`./install.sh --remove notes` takes them out, `./install.sh --status` shows what's on, and
`./install.sh --minimal` installs the base without asking. Models download on first use; no
Hugging Face token is needed.

**The recorder is a menu bar app.** It has no Dock icon and opens no window: look for the mic
icon at the top right of the screen. Its menu has **Record…**, **Record for class ▸** and
**Status…** (⌘,). It starts at login; to open it after quitting, run
`open ~/Applications/MeetingRecorder.app` (Spotlight finds it as *MeetingRecorder*).

**Keep the lid open while you record.** A MacBook cuts its built-in microphone in hardware
when the lid closes, so Lectern stops and saves the recording at that point.

Then add your classes: copy a file from [`examples/vocab/`](examples/vocab/) into
`iCloud Drive/Meetings/Vocab/`, rename it to the class (`Calculus.txt`), and edit its `@match:`
line to the names you use on your calendar and in file names (`Calc, MATH101`).

## How it works

```
 MacBook (menu bar / terminal) ─┐
 audio files, Otter.ai exports ─┴──▶ iCloud Drive/Meetings/Inbox
                                             │ launchd sees new files
                                             ▼
                      Fast pass: Parakeet TDT + pyannote on the Neural Engine
                                             │  sort into a class (timetable + vocabulary)
                                             ▼
                      Transcripts/<Class>/2026-11-04 14.10 Calculus.md  (+ .srt, .json)
                                             │  overnight, on power (or on your GPU box)
                                             ▼
                      Accurate pass: Qwen3-ASR 1.7B with class hotwords
                      → Instructor/Student labels, audio rating, slide markers, notes
                      → a copy in your course folder (@folder)
```

Everything is plain files: Markdown transcripts, JSON, and word lists you can edit by hand.
The pipeline is a Python script driven by launchd agents. The recorder is a small Swift app.

## Accuracy

Qwen3-ASR 1.7B on public test sets, measured with the tools in [`bench/`](bench/):

| Set | Mac (MLX 8-bit) | NVIDIA GPU (bf16) |
|---|---|---|
| TED-LIUM 3, whole talks (lecture-like) | 2.06% WER | 2.04% WER |
| AMI, single distant mic (a far-off recorder) | 19.86% WER | 19.48% WER |

Real lecture halls are harder than both sets. The [guide](docs/GUIDE.md#measuring-accuracy)
compares five other open models and describes how to measure on your own corrected clips.

## Documentation

The **[full guide](docs/GUIDE.md)** covers every setting, the record reminder, the
GPU host setup, how sorting decides, writing good word lists, importing from Otter,
troubleshooting and uninstalling.

## Credits

Lectern is built on
[FluidAudio](https://github.com/FluidInference/FluidAudio) (Parakeet and pyannote on Core ML),
[mlx-audio](https://github.com/Blaizzy/mlx-audio) and
[Qwen3-ASR](https://huggingface.co/Qwen/Qwen3-ASR-1.7B), whose licences apply to those components and models.

## License

[MIT](LICENSE) © 2026 Julian Schwabecher

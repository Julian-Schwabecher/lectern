<p align="center">
  <img src="docs/images/icon-256.png" width="128" height="128" alt="Lectern icon">
</p>

<h1 align="center">Lectern</h1>

<p align="center">
  <b>Lecture transcription that runs on your MacBook.</b><br>
  Record a class from the menu bar. Get a speaker-labelled transcript in seconds, and a more accurate one overnight, sorted into the right class.
</p>

<p align="center">
  <a href="https://julian-schwabecher.github.io/lectern/">Website</a>
  ·
  <a href="docs/GUIDE.md">Guide</a>
  ·
  <a href="https://github.com/Julian-Schwabecher/lectern/releases">Releases</a>
</p>

<p align="center">
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-required-black">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
  <img alt="Runs locally" src="https://img.shields.io/badge/audio-stays%20on%20your%20Mac-2ea44f">
</p>

---

Lectern is for students who bring a MacBook to class. You record from the menu bar, and the same Mac transcribes the lecture, with nothing uploaded and no subscription.

> **Mac only, for now.** Lectern is built around one MacBook that records and transcribes. There is no iPhone or iPad support at the moment.

<p align="center">
  <img src="docs/images/demo-poster.png" width="560" alt="Lectern recording a Calculus lecture: Overview shows the timer, pipeline health, and the next class">
</p>

## What it does

- **Record from the menu bar.** One click, or drop in an audio or video file you already have.
- **A fast draft in seconds.** Speaker-labelled on this Mac, starting while you record.
- **An accurate version overnight.** A second pass while the Mac is plugged in. Unclear stretches stay marked `[unclear]`.
- **Course vocabulary.** Each class has a word list of known mishearings, such as `Toolman` → `Toulmin`.
- **Sorted into the right class.** Timetable plus vocabulary. Unsure files stay unsorted. In one student's semester it filed 37 of 42 lectures correctly and left the other 5 unsorted.
- **Reminds you to record.** A quiet banner when a class on your calendar starts.
- **Read it in the app.** Search, play from a clicked word, copy with speaker and time.
- **Also included.** System-audio recording, one-off events, slide markers, `.srt` subtitles, Otter.ai import, and a watchdog if something stalls.

A transcript looks like this:

```markdown
# 2026-11-04 14.10 Calculus – Limits and continuity

**Instructor** [00:00]: Okay, last time we finished the epsilon-delta definition of a limit…
**Student 1** [04:12]: Does the squeeze theorem need both bounds to be continuous?
**Instructor** [04:18]: Good question. No, only that they have the same limit at that point…
```

## Privacy

By default, **audio and transcripts never leave your Mac**. Recording, transcription, speaker labels and sorting all run on it. Lectern's folder lives in your own iCloud Drive.

Some optional features send data off the Mac. Each is off until you turn it on:

| Choice in More settings… | What leaves the Mac |
|---|---|
| An always-on machine → Another machine | Audio goes over SSH to your own GPU machine for the accurate pass |
| Models → Cloud clients | Audio for the assigned pass goes to that transcription API |
| Claude → Sort recordings with Claude Haiku | ~1,000 words of an unsorted transcript go to Claude Haiku (via the [Claude Code](https://claude.com/claude-code) CLI) to pick its class |
| Claude → Write study notes | The transcript's text goes to Claude to write study notes: summary, key terms, formulas, logistics, Anki cloze cards |
| Schedule → Canvas | The access token goes to your school's Canvas. Lectern reads your classes and their documents, then keeps the files and word lists on this Mac |

> **Record responsibly.** Many schools require the instructor's permission to record a class, and some courses forbid uploading course material to AI services. Check your school's and your instructors' rules before recording, and before turning on Claude sorting or study notes, or before assigning a cloud client.

## Install

You need an Apple Silicon Mac (M1 or later) on macOS 13 or later, [Xcode Command Line Tools](https://developer.apple.com/xcode/resources/) (`xcode-select --install`), and [Homebrew](https://brew.sh). The installer adds Python 3.12+ and ffmpeg if they are missing.

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

The installer sets up Lectern.app: the Dock app, the menu bar, and the transcriber. It starts at login. Models download on first use.

On first launch, **Set up…** asks where recordings go, which models to use, and whether to wake this Mac at 1:30 for the overnight pass. That pass runs only while the Mac is plugged in.

**Keep the lid open while you record the microphone.** A MacBook cuts its built-in microphone when the lid closes, so Lectern stops and saves that recording. A lecture is recorded from this Mac's microphone, or a USB desk mic, even when AirPods are connected.

Then add your classes. Copy a file from [`examples/vocab/`](examples/vocab/) into `iCloud Drive/Meetings/Vocab/`, rename it to the class (`Calculus.txt`), and edit its `@match:` line to the names you use on your calendar (`Calc, MATH101`). **Schedule → Canvas** can write those word lists from an access token.

The [guide](docs/GUIDE.md) covers recording modes, audio input, models, Canvas, and every setting.

Optional extras: `poppler` for slide markers, the [Claude Code](https://claude.com/claude-code) CLI for Haiku sorting and notes, and a Linux machine with an NVIDIA GPU for a faster accurate pass.

## How it works

```
 MacBook (menu bar / terminal) ─┐
 audio files, Otter.ai exports ─┴──▶ iCloud Drive/Meetings/Inbox
                                             │ launchd sees new files
                                             ▼
                      Fast pass: Cohere Transcribe 2.0 Nano + pyannote on the Neural Engine
                                             │  sort into a class (timetable + vocabulary)
                                             ▼
                      Transcripts/<Class>/2026-11-04 14.10 Calculus.md  (+ .srt, .json)
                                             │  overnight, on power (or on your GPU box)
                                             ▼
                      Accurate pass: Cohere Transcribe 2.0
                      → Instructor/Student labels, audio rating, slide markers, notes
                      → a copy in your course folder (@folder)
```

Everything is plain files: Markdown transcripts, JSON, and word lists you can edit by hand.

## Accuracy

Qwen3-ASR 1.7B on public test sets, measured with the tools in [`bench/`](bench/):

| Set | Mac (MLX 8-bit) | NVIDIA GPU (bf16) |
|---|---|---|
| TED-LIUM 3, whole talks (lecture-like) | 2.06% WER | 2.04% WER |
| AMI, single distant mic (a far-off recorder) | 19.86% WER | 19.48% WER |

Real lecture halls are harder than both sets. The [guide](docs/GUIDE.md#measuring-accuracy) compares five other open models and describes how to measure on your own corrected clips.

## Documentation

- **[Website](https://julian-schwabecher.github.io/lectern/)** — overview, demo, and FAQ
- **[Guide](docs/GUIDE.md)** — every setting, recording, models, sorting, word lists, troubleshooting, uninstall
- **[FORMAT.md](docs/FORMAT.md)** — transcript format for tools that read Lectern's output
- **[JSON Schema](docs/schema/transcript-v1.schema.json)** — `schema_version` 1

## Credits

Lectern is built on
[FluidAudio](https://github.com/FluidInference/FluidAudio) (Cohere Transcribe, Parakeet and pyannote on Core ML),
[mlx-audio](https://github.com/Blaizzy/mlx-audio),
[Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) and
[Qwen3-ASR](https://huggingface.co/Qwen/Qwen3-ASR-1.7B), whose licences apply to those components and models.

## License

[MIT](LICENSE) © 2026 Julian Schwabecher

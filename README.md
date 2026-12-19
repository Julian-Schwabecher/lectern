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
  <img src="docs/images/demo-poster.png" width="560" alt="Lectern recording a Calculus lecture: Overview shows the timer, pipeline health, and the next class">
</p>

## What it does

- **Record from the menu bar.** One click starts recording. If a class or known event is on
  now, that names the file; otherwise the transcript names it from what was said. **Record for class ▸**
  still names it after a class you pick. **⋯** on the Record card, or **More ▸ One-off recording**,
  starts a career fair, a guest talk, or anything that isn't a class: the transcript stays in
  its own folder and is never filed as a course. **Record system audio**
  is a separate mode for one app: a class in a browser, or a call on headphones. The file goes
  straight into Lectern's Inbox when you stop. You can also drop in any audio or video file
  you already have. A microphone recording uses this Mac's built-in mic, or a USB desk mic
  if one is plugged in, even when AirPods are connected. **Settings → Audio** can
  pick a different input, and set volume, quality, the silence warning, and lid-close stop.
- **A fast draft in minutes.** [Cohere Transcribe 2.0 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano)
  on the Apple Neural Engine transcribes a lecture with word timestamps and speaker labels
  (pyannote community-1). Both run through
  [FluidAudio](https://github.com/FluidInference/FluidAudio). While you record, Lectern
  already drafts finished stretches of the lecture in short full-speed bursts, so Stop only
  has the tail and the speaker labels left. Other tools can read `Meetings/live-draft.json`
  while the class is still going.
- **An accurate version overnight.** While the Mac is plugged in at night,
  [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) runs a second pass.
  Where that model fails, the draft's text is kept and marked
  `[unclear]`, never made up. If you have a Linux box with an NVIDIA GPU, the pass can run
  there over SSH instead. **Models → Cloud clients** can add OpenAI, Groq, Deepgram,
  AssemblyAI, or a compatible server, and assign one to the draft or the accurate pass.
  The status window can switch both passes
  to a smaller model when the Mac has less memory. The [guide](docs/GUIDE.md#models) lists them.
- **Course vocabulary.** Each class has a plain-text word list: known
  mishearings to fix (`Toulmin: Toolman, Tolman`). Qwen3-ASR, if you pick it, also uses the list as hotwords.
  **Schedule → Canvas** takes the school's Canvas address and an access token, lists your
  classes, and writes a word list per class from that class's documents. A word two classes
  share is left out.
- **Sorted automatically.** Lectern learns your weekly timetable from what it has already
  sorted and scores each transcript against every class's vocabulary. In one student's
  semester it filed 37 of 42 lectures correctly and the other 5 as unsorted, never into the
  wrong class.
- **Reminds you to record.** When a class starts and you're at your Mac, a quiet banner asks
  whether to record it. The times come from your calendar, or from a schedule you upload
  (a photo, PDF or calendar file).
- **Read transcripts in the app.** Lectures lists every recording. Pick one to read the
  speaker-labelled transcript, search by class or by what was said, and play the audio if the file is still there.
  Hover a word and click it to start playback from that word. Copying a selection keeps
  the speaker and the timestamp. **Show file** lists the
  transcript, recording, notes and other files, and reveals the one you pick in Finder.
- **Tells you when something breaks.** A watchdog notifies you when a recording is stuck, an
  agent can't start, or drafts are waiting too long. The status window shows the rest.
- **Extras.** Rates each lecture's audio quality, writes peak, loudness, clipping, and rumble
  into the transcript JSON, keeps the clearer of two recordings of the same lecture, adds slide
  markers from the course PDFs, labels the Instructor and Students, writes `.srt` subtitles
  split into short cues, and imports Otter.ai exports.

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

| Choice in More settings… | What leaves the Mac |
|---|---|
| An always-on machine → Another machine | Audio goes over SSH to your own GPU machine for the accurate pass |
| Models → Cloud clients | Audio for the assigned pass goes to that transcription API |
| Claude → Sort recordings with Claude Haiku | ~1,000 words of an unsorted transcript go to Claude Haiku (via the [Claude Code](https://claude.com/claude-code) CLI) to pick its class |
| Claude → Write study notes | The transcript's text goes to Claude to write study notes: summary, key terms, formulas, logistics, Anki cloze cards |
| Schedule → Canvas | The access token goes to your school's Canvas. Lectern reads your classes and their documents, then keeps the files and word lists on this Mac |

> **Record responsibly.** Many schools require the instructor's permission to record a
> class, and some courses forbid uploading course material to AI services. Check your
> school's and your instructors' rules before recording, and before turning on Claude sorting
> or study notes, or before assigning a cloud client.

## Requirements

- A Mac with Apple Silicon (M1 or later), macOS 13 or later
- Xcode Command Line Tools (`xcode-select --install`) for Swift
- [Homebrew](https://brew.sh) (the installer adds Python 3.12+ and ffmpeg if they are missing)
- Optional: `poppler` for slide markers, the [Claude Code](https://claude.com/claude-code) CLI
  for Haiku sorting and notes, a Linux machine with an NVIDIA GPU for the fast accurate pass

## Install

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

`install.sh` has no options. It installs the least needed for a first transcript: FluidAudio,
then Lectern.app, which is the Dock app, the menu bar, and the transcriber. It starts at login.
Models download on first use; no Hugging Face token is needed. **Open Lectern → Models**
is a marketplace: it recommends a draft and an accurate model for this Mac, can
remove unused downloads, and can add cloud clients for either pass.

Everything else is in the app. Its first launch walks through how a recording becomes a
transcript, then opens **Set up…**: where recordings go, which models, and whether to wake
this Mac at 1:30 for the more accurate pass, which runs only while it is plugged in.
Everything else starts at its default. The menu bar records, stops, and opens the app.
**More settings…** in the app has the rest: a class schedule, word lists, when to transcribe,
a GPU machine, and Claude (off unless you tick it). **Schedule → Canvas** can list your
classes from an access token and write those word lists from the course documents. Finishing either installs what the choices need, such as the accurate
pass's tools. **Advanced settings…** has the tuning knobs. **Settings** also has the app
icon in nine colours, each light or dark, and the menu bar: show it, its icon, the
recording display, and which commands it offers.

**Keep the lid open while you record the microphone.** A MacBook cuts its built-in microphone
in hardware when the lid closes, so Lectern stops and saves that recording at that point.
Connected AirPods stay available for playback; the lecture is recorded from this Mac's
microphone, or from a USB desk mic if one is plugged in. **Settings → Audio** can
choose another input, including AirPods, and set volume, quality, the silence
warning, and whether closing the lid stops the recording.
**Record system audio** is a separate mode and is not tied to the built-in microphone.

Then add your classes: copy a file from [`examples/vocab/`](examples/vocab/) into
`iCloud Drive/Meetings/Vocab/`, rename it to the class (`Calculus.txt`), and edit its `@match:`
line to the names you use on your calendar and in file names (`Calc, MATH101`).
**Open Lectern → Schedule → Canvas** can do this from an access token: it lists your
classes and writes a word list per class from the documents on Canvas.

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
Lectern.app does the recording and the transcription. Launchd runs the pipeline that ships inside the app.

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
GPU host setup, cloud clients, how sorting decides, writing good word lists, importing from Otter,
troubleshooting and uninstalling. **[FORMAT.md](docs/FORMAT.md)** is the transcript format
for tools that read Lectern's output. The transcript JSON carries `schema_version` and has a
[JSON Schema](docs/schema/transcript-v1.schema.json).

## Credits

Lectern is built on
[FluidAudio](https://github.com/FluidInference/FluidAudio) (Cohere Transcribe, Parakeet and pyannote on Core ML),
[mlx-audio](https://github.com/Blaizzy/mlx-audio),
[Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) and
[Qwen3-ASR](https://huggingface.co/Qwen/Qwen3-ASR-1.7B), whose licences apply to those components and models.

## License

[MIT](LICENSE) © 2026 Julian Schwabecher

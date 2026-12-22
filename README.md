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
  <a href="https://julian-schwabecher.github.io/lectern/guide/">Docs</a>
  ·
  <a href="https://github.com/Julian-Schwabecher/lectern/releases">Releases</a>
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-required-black">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
  <img alt="Runs locally" src="https://img.shields.io/badge/audio-stays%20on%20your%20Mac-2ea44f">
</p>

---

Lectern is for students who bring a MacBook to class. You record from the menu bar, and the same Mac transcribes the lecture, with nothing uploaded and no subscription.

> **Mac only, for now.** Lectern is built around one MacBook that records and transcribes. There is no iPhone or iPad support at the moment.

<p align="center">
  <img src="docs/images/demo-poster.png" width="560" alt="Lectern recording a Calculus lecture: Today shows the running time, the marks, and the live transcript">
</p>

## What it does

- **Record from the menu bar.** One click, a global shortcut, or drop in an audio or video file you already have.
- **A fast draft in seconds.** Speaker-labelled on this Mac, starting while you record.
- **An accurate version overnight.** A second pass while the Mac is plugged in. Unclear stretches stay marked `[unclear]`.
- **Course vocabulary.** Each class has a word list of known mishearings, such as `Toolman` → `Toulmin`. **Settings → Dictionary** lists those terms.
- **Sorted into the right class.** Timetable plus vocabulary. Unsure files stay unsorted. In one student's semester it filed 37 of 42 lectures correctly and left the other 5 unsorted.
- **Reminds you to record.** A quiet banner when a class on your calendar starts.
- **Read it in the app.** Search, play from a clicked word, copy with speaker and time. Spoken maths is shown as notation.
- **Also included.** System-audio recording, one-off events, lecture names from Qwen3-0.6B, slide markers, attaching a PDF or PowerPoint deck to a recording, `.srt` subtitles, a transfer assistant for Otter and other transcription apps (**Settings → Integrations**), and a watchdog if something stalls.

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

| Choice in the app | What leaves the Mac |
|---|---|
| More settings… → An always-on machine → Another machine | Audio goes over SSH to your own GPU machine for the accurate pass |
| Settings → Models → Cloud clients | Audio for the assigned pass goes to that transcription API |
| More settings… → Claude → Sort recordings with Claude Haiku | ~1,000 words of an unsorted transcript go to Claude Haiku (via the [Claude Code](https://claude.com/claude-code) CLI) to pick its class |
| More settings… → Claude → Write study notes | The transcript's text goes to Claude to write study notes: summary, key terms, formulas, logistics, Anki cloze cards |
| Settings → Integrations → Canvas | The access token goes to your school's Canvas. Lectern reads your classes and their documents, then keeps the files and word lists on this Mac |

A PDF or PowerPoint deck you attach to a recording stays on this Mac. Lectern uses it as extra context for that lecture.

> **Record responsibly.** Many schools require the instructor's permission to record a class, and some courses forbid uploading course material to AI services. Check your school's and your instructors' rules before recording, and before turning on Claude sorting or study notes, or before assigning a cloud client.

## Install

You need an Apple Silicon Mac (M1 or later) on macOS 14 or later.

1. Download [Lectern.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg).
2. Open the disk image and drag **Lectern** into **Applications**.
3. Open Lectern from Applications. The first launch puts a private Python and ffmpeg in Lectern's own folder. Set up… downloads those tools and the models before it finishes. It does not install Homebrew packages or change the system Python.

Lectern is the Dock app, the menu bar, and the transcriber. It starts at login.

To build from source instead, install [Xcode Command Line Tools](https://developer.apple.com/xcode/resources/) (`xcode-select --install`), then:

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

On first launch, **Set up…** asks where recordings go, which models to use, and whether to wake this Mac at 1:30 for the overnight pass. That pass runs only while the Mac is plugged in. The last page downloads Python, ffmpeg, and the models. These files stay on this Mac, and **Start** waits until they are ready.

**Keep the lid open while you record the microphone.** A MacBook cuts its built-in microphone when the lid closes, so Lectern stops and saves that recording. A lecture is recorded from this Mac's microphone, or a USB desk mic, even when AirPods are connected.

Then add your classes. Copy a file from [`examples/vocab/`](examples/vocab/) into `iCloud Drive/Meetings/Vocab/`, rename it to the class (`Calculus.txt`), and edit its `@match:` line to the names you use on your calendar (`Calc, MATH101`). **Settings → Integrations → Canvas** can write those word lists from an access token.

The [docs](https://julian-schwabecher.github.io/lectern/guide/) cover recording modes, audio input, models, Canvas, importing from other apps, and every setting. The pages are also in [`docs/guide/`](docs/guide/). The full Markdown source is [`docs/GUIDE.md`](docs/GUIDE.md).

Optional extras: `poppler` for slide markers, the [Claude Code](https://claude.com/claude-code) CLI for Haiku sorting and notes, and a Linux machine with an NVIDIA GPU for a faster accurate pass.

## How it works

<p align="center">
  <img src="docs/images/pipeline.png" width="980" alt="Pipeline diagram: a Calculus lecture enters as audio, Cohere Nano drafts the words, pyannote adds speaker labels, Qwen names the lecture, then the draft waits overnight. Cohere Transcribe 2.0 rereads it, and the Calculus word list corrects epsilon delta to epsilon-delta.">
</p>

The accurate pass can also run on your own GPU machine as soon as a draft is ready. Everything is plain files: Markdown transcripts, JSON, and word lists you can edit by hand.

## Accuracy

Word error rate (WER) is the share of words a transcript gets wrong: substitutions, deletions and insertions, divided by the words in the human transcript. Lower is better. 2% WER is about two wrong words in a hundred. Before scoring, the usual English normalizer lowercases the text, drops punctuation, and removes fillers such as “um” ([Srivastav et al., 2026](https://arxiv.org/abs/2510.06961); [Mack et al., 2026](https://arxiv.org/abs/2612.19230)).

The default accurate pass is [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) on a 16 GB Mac or a GPU host, and [Cohere Transcribe 2.0 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) on an 8 GB Mac. Both are Apache 2.0. Published scores:

| Set | Recording the score assumes | Cohere 2.0 | Nano |
|---|---|---|---|
| TED-LIUM 3 | Long-form TED talks: one prepared speaker, close microphone, lecture-like content ([Hernandez et al., 2018](https://doi.org/10.1007/978-3-319-99579-3_21); [Mack et al., 2026, Table 14](https://arxiv.org/abs/2612.19230)) | 1.88% WER | 2.00% WER |
| AMI | Spontaneous meetings on each speaker’s headset microphone, cut into short clips ([Carletta et al., 2006](https://doi.org/10.1007/11677482_3); [Gandhi et al., 2022](https://arxiv.org/abs/2210.13352); [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard)) | 6.52% WER | 7.70% WER |
| Far-field ASR | Hidden-test far-field speech, scored independently of the model authors ([Saini et al., 2026](https://arxiv.org/abs/2609.38897); [model card](https://huggingface.co/CohereLabs/cohere-transcribe-2.0)) | 8.13% WER | 12.95% WER |

TED-LIUM is the closest of these to a lecture in content, and the easiest in recording: a presenter on a stage microphone. AMI on the leaderboard is meeting speech, but from headset mics, not a laptop across the room. Far-field is the nearer match to a MacBook in a hall. A real lecture can still be harder than all three: room noise, a distant built-in mic, and overlapping student questions.

These are the models’ published GPU scores, not a run of Lectern’s Mac pipeline. The [accuracy notes](https://julian-schwabecher.github.io/lectern/guide/accuracy.html) keep Lectern’s own measurements, including AMI from a single distant microphone, and how to score a model on your clips.

## Documentation

The docs are at **[julian-schwabecher.github.io/lectern/guide](https://julian-schwabecher.github.io/lectern/guide/)**. The same pages live in [`docs/guide/`](docs/guide/).

- **[Website](https://julian-schwabecher.github.io/lectern/)** — overview, demo, and FAQ
- **Start:** [Install](https://julian-schwabecher.github.io/lectern/guide/install.html), [First recording](https://julian-schwabecher.github.io/lectern/guide/first-recording.html)
- **Use:** [Recording](https://julian-schwabecher.github.io/lectern/guide/recording.html), [Classes and word lists](https://julian-schwabecher.github.io/lectern/guide/classes.html), [Schedule and reminders](https://julian-schwabecher.github.io/lectern/guide/schedule.html), [Import recordings](https://julian-schwabecher.github.io/lectern/guide/import.html), [Transcripts](https://julian-schwabecher.github.io/lectern/guide/transcripts.html)
- **Understand:** [How transcription works](https://julian-schwabecher.github.io/lectern/guide/pipeline.html), [Privacy](https://julian-schwabecher.github.io/lectern/guide/privacy.html), [Accuracy](https://julian-schwabecher.github.io/lectern/guide/accuracy.html), [Models](https://julian-schwabecher.github.io/lectern/guide/models.html)
- **Reference:** [Settings](https://julian-schwabecher.github.io/lectern/guide/settings.html), [Transcript JSON](https://julian-schwabecher.github.io/lectern/guide/json.html), [Transcript format](https://julian-schwabecher.github.io/lectern/guide/format.html), [Troubleshooting](https://julian-schwabecher.github.io/lectern/guide/troubleshooting.html), [Uninstall](https://julian-schwabecher.github.io/lectern/guide/uninstall.html), [iPhone and iPad](https://julian-schwabecher.github.io/lectern/guide/platforms.html)
- **[Guide source](docs/GUIDE.md)** — the full Markdown the docs are built from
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

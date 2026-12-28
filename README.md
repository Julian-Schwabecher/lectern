<p align="center">
  <img src="docs/images/icon-256.png" width="96" height="96" alt="Lectern icon">
</p>

<h1 align="center">Lectern</h1>

<p align="center">
  <b>Lecture transcription that runs on your MacBook.</b><br>
  Record a class from the menu bar. Get a speaker-labelled draft minutes after class, and a more careful transcript overnight, sorted into the right class.
</p>

<p align="center">
  <a href="https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg"><img src="https://img.shields.io/badge/Download%20for%20Mac-C2410C?style=for-the-badge&logo=apple&logoColor=white" height="36" alt="Download Lectern for Mac"></a>
</p>

<p align="center">
  For lectures in English, on a Mac with an M1 chip or newer.<br>
  macOS blocks it the first time you open it. <a href="#install">How to get past that</a>
</p>

<p align="center">
  <a href="https://julian-schwabecher.github.io/lectern/">Website</a>
  ·
  <a href="https://julian-schwabecher.github.io/lectern/#demo">Preview</a>
  ·
  <a href="https://julian-schwabecher.github.io/lectern/guide/">Docs</a>
  ·
  <a href="https://github.com/Julian-Schwabecher/lectern/releases">Releases</a>
  ·
  <a href="#feedback">Feedback</a>
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple">
  <img alt="Apple Silicon required" src="https://img.shields.io/badge/Apple%20Silicon-required-black">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
  <img alt="Transcribed on your Mac" src="https://img.shields.io/badge/transcribed-on%20your%20Mac-2ea44f">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
    <img src="docs/images/window-light.png" width="900" alt="Lectern's window with a sample calculus lecture: the transcript with a student's question, notation and a mark, and beside it the lecture's chapters, marks and questions">
  </picture>
</p>

Lectern is for students who bring a MacBook to class. The same Mac records the lecture and transcribes it, so no transcription service gets your audio. It is free and open source, and you don't need an account. It is [Mac only](https://julian-schwabecher.github.io/lectern/guide/platforms.html) for now.

## What it does

### In class

- Record from the menu bar, the window or a keyboard shortcut you set. For an online class, record one app's sound instead of the microphone.
- Forgot to start? Ten minutes into a class on your timetable, a silent banner offers to record it.
- Mark a moment as *Didn't follow*, *This matters* or *Deadline*.

### After class

- The draft is written while you record, so it is ready soon after you stop. It shows who spoke.
- Each lecture gets a title and is filed under its class, or left unsorted if Lectern can't tell. In one student's semester, 37 of 42 were filed correctly and 5 were left unsorted.
- Overnight, while the Mac is plugged in, a slower second pass replaces the draft. What it isn't sure of is marked `[unclear]`.

### When you study

- Click a word to hear it. Search every lecture by what was said.
- After the second pass, see who is the instructor and jump to the questions students asked. This needs a class word list that names a [course folder](https://julian-schwabecher.github.io/lectern/guide/classes.html#copies-in-course-folders). Drafts, and classes without one, show Speaker 1, Speaker 2 and so on.
- Spoken maths is shown as notation: "x squared" becomes x².
- Attach the slides to see which page each part was about. (PDFs need `brew install poppler`.)
- Add recordings you already have, or [import](https://julian-schwabecher.github.io/lectern/guide/import.html) from Otter, Zoom, Teams and other apps.
- Everything is saved as plain files in a folder you choose: `.srt` subtitles, JSON, and Markdown like this:

```markdown
# 2026-11-04 14.10 Calculus – Limits and continuity

**Instructor** [00:00]: Okay, last time we finished the epsilon-delta definition of a limit…
**Student 1** [04:12]: Does the squeeze theorem need both bounds to be continuous?
**Instructor** [04:18]: Good question. No, only that they have the same limit at that point…
```

## Install

You need an Apple Silicon Mac (M1 or later) with macOS 14 or later. The models are a one-time download: about 2 GB on a Mac with 8 GB of memory, 5.4 GB with 16 GB or more.

1. Download [Lectern.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg), open it, and drag **Lectern** into **Applications**.
2. Open Lectern. macOS blocks it the first time, because it is not notarized: Apple hasn't checked it. Close the message (don't move Lectern to the Trash), open **System Settings → Privacy & Security**, scroll down, click **Open Anyway** and enter your password. The button is there for about an hour. If it is gone, open Lectern again and it comes back. See [Apple's instructions](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).
3. Choose where recordings go (iCloud Drive or only this Mac) and which model to use. A short walkthrough then shows how Lectern works while it downloads what it needs. You can already record, and transcripts start once the first 0.6 GB is there. Lectern leaves Homebrew and the system Python alone. From then on it opens at login.
4. Drop your timetable on the walkthrough's first picture, or later on the window: a screenshot, a PDF or an `.ics` file. Recordings are then named after your classes, and you get the reminders. Lectern can also read your [calendar](https://julian-schwabecher.github.io/lectern/guide/schedule.html#calendar), for classes that have a word list.

**Before your first class**

- Keep the lid open. Closing it cuts the Mac's own microphone, so Lectern stops and saves.
- Plug the Mac in at night. The second pass runs between 1:00 and 7:00 while the Mac is awake. A switch in setup lets it wake by itself at 1:30. Once it has started, Lectern keeps a plugged-in Mac awake until it is done or the night is over.
- Give each class a word list. It tells Lectern which class it is hearing and fixes mishearings, such as `Toolman` → `Toulmin`. A class on your timetable gets a list with its first recording, ready for your words. Lectern can also [start the lists from Canvas](https://julian-schwabecher.github.io/lectern/guide/classes.html#canvas) (you add the misheard versions), or you can start from an [example](examples/vocab/).

## Privacy

Recording, transcription, speaker labels and sorting all happen on your Mac. The files go in the folder you chose. Unless you change it, that is your own iCloud Drive, so Apple syncs them. **This Mac only** means `Documents/Lectern`, which iCloud copies too if it syncs your Documents. By default, Lectern itself goes online only to download models and tools and to check for updates.

These features do send something. Each is off until you set it up:

| Feature | What leaves your Mac | Where to set it up |
|---|---|---|
| Your own GPU machine | The audio and its draft, with terms from the class's word list and slides, over SSH, to a computer you run | More settings… |
| Cloud transcription | The audio, with up to 40 terms from the class's word list and slides, to the service you pick | Settings → Models |
| Sorting with Claude | About 1,000 words of each lecture whose name doesn't already give its class, with its name, time and length, which classes you recorded at that hour before, and each class's name, description and terms | More settings… |
| Study notes from Claude | The transcript's text, never the audio | More settings… |
| Canvas | Your access token, to your school's Canvas | Settings → Integrations |
| Google Calendar, signed in to directly | A sign-in with a Google client of your own, and read-only requests for your events. A Google account in the Mac's Calendar app needs none of this | Schedule |

> [!IMPORTANT]
> Ask before you record. Many schools require the instructor's permission, and some courses forbid uploading course material to AI services. Check both before you record, and before you turn on cloud transcription or Claude.

## How it works

<p align="center">
  <img src="docs/images/pipeline.png" width="980" alt="Pipeline diagram: a Calculus lecture enters as audio, Cohere Nano drafts the words, Qwen names the lecture, pyannote adds speaker labels, then the draft waits overnight. Cohere Transcribe 2.0 rereads it, and the Calculus word list corrects epsilon delta to epsilon-delta.">
</p>

[How transcription works](https://julian-schwabecher.github.io/lectern/guide/pipeline.html) explains each step. If you have a Linux machine with an NVIDIA GPU, it can run the second pass as soon as the draft is ready.

## Accuracy

Drafts use [Cohere Transcribe 2.0 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano). The second pass uses the full [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0), or Nano again on an 8 GB Mac. Both are open models, and you can pick [others](https://julian-schwabecher.github.io/lectern/guide/models.html).

Below are their published word error rates: the share of words a transcript gets wrong, leaves out or adds.[^wer] 2% is about two words in a hundred.

| Test | What the recordings are like | Cohere 2.0 | Nano |
|---|---|---|---|
| TED-LIUM 3[^ted] | TED talks: one prepared speaker, close to the microphone | 1.88% | 2.00% |
| AMI[^ami] | Meetings: people talking freely, each wearing a headset microphone | 6.52% | 7.70% |
| Far-field ASR[^far] | Sentences read aloud, with the echo and noise of simulated rooms such as offices and classrooms | 8.13% | 12.95% |

A lecture is like the TED talks in content and like the far-field test in sound, and it can be harder than both. The far-field score averages four conditions, from close up (3.6%, Nano 4.0%) to the noisiest rooms (16.3%, Nano 27.6%).

These are the models’ published GPU scores, not a run of Lectern’s pipeline. On 17 real lectures (11.4 hours, recorded from a student’s seat) the draft gets 12.3% of the words wrong and the accurate pass with Cohere 2.0 gets 9.2%. In version 0.0.18 that was 13.5% and 15.2%. This is measured against what most of five speech models heard on the room’s own microphone, which nobody has checked by ear. The accurate pass was scored on a GPU machine; four of the lectures were also run on a Mac and came out about the same (5.0% against 5.1%). The [accuracy notes](https://julian-schwabecher.github.io/lectern/guide/accuracy.html) say how that was measured, what was tried on the sound, and how to score a model on your clips.

[^wer]: Capitals, punctuation and fillers such as "um" don't count. Rules: Srivastav et al., [Open ASR Leaderboard](https://arxiv.org/abs/2510.06961), 2026, and Mack et al., [cohere-transcribe-2.0](https://arxiv.org/abs/2612.19230), 2026.
[^ted]: Hernandez et al., [TED-LIUM 3](https://doi.org/10.1007/978-3-319-99579-3_21), 2018. Scores: [Mack et al., 2026](https://arxiv.org/abs/2612.19230), Table 14.
[^ami]: Carletta et al., [The AMI Meeting Corpus](https://doi.org/10.1007/11677482_3), 2006, cut into short clips as in Gandhi et al., [ESB](https://arxiv.org/abs/2210.13352), 2022. Scores: [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard).
[^far]: Saini et al., [FFASR](https://arxiv.org/abs/2609.38897), 2026. The test audio is kept secret, and the leaderboard scores the models itself. Scores: [Mack et al., 2026](https://arxiv.org/abs/2612.19230), Table 17.

## Feedback

Lectern is an early project by one student, and so far it has been measured on one student's lectures. What helps most is hearing how it does in yours: names and terms it got wrong, a lecture filed under the wrong class, or a step of the setup where you got stuck.

- [Report a problem](https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem.yml)
- [Lectern read your timetable wrong](https://github.com/Julian-Schwabecher/lectern/issues/new?template=timetable.yml): every school's looks different, and yours can become a test
- [Suggest something](https://github.com/Julian-Schwabecher/lectern/issues/new?template=idea.yml)
- [Help out](CONTRIBUTING.md), with or without code

The forms need a free GitHub account. Reports are public, so describe what went wrong, and leave out recordings, transcripts and names.

If Lectern is useful to you, a star on this page helps other students find it.

## Documentation

| To | Read |
|---|---|
| Get started | [Install](https://julian-schwabecher.github.io/lectern/guide/install.html) · [First recording](https://julian-schwabecher.github.io/lectern/guide/first-recording.html) |
| Use it every day | [Recording](https://julian-schwabecher.github.io/lectern/guide/recording.html) · [Classes and word lists](https://julian-schwabecher.github.io/lectern/guide/classes.html) · [Schedule and reminders](https://julian-schwabecher.github.io/lectern/guide/schedule.html) · [Import recordings](https://julian-schwabecher.github.io/lectern/guide/import.html) · [Transcripts](https://julian-schwabecher.github.io/lectern/guide/transcripts.html) |
| Know how it works | [How transcription works](https://julian-schwabecher.github.io/lectern/guide/pipeline.html) · [Models](https://julian-schwabecher.github.io/lectern/guide/models.html) · [Accuracy](https://julian-schwabecher.github.io/lectern/guide/accuracy.html) · [Privacy](https://julian-schwabecher.github.io/lectern/guide/privacy.html) |
| Look something up | [Settings](https://julian-schwabecher.github.io/lectern/guide/settings.html) · [Troubleshooting](https://julian-schwabecher.github.io/lectern/guide/troubleshooting.html) · [Uninstall](https://julian-schwabecher.github.io/lectern/guide/uninstall.html) |
| Use transcripts in other tools | [Transcript format](https://julian-schwabecher.github.io/lectern/guide/format.html) · [Transcript JSON](https://julian-schwabecher.github.io/lectern/guide/json.html) · [JSON Schema](docs/schema/transcript-v1.schema.json) |

The whole guide is also [one Markdown file](docs/GUIDE.md).

## Build from source

Install Apple's Command Line Tools with `xcode-select --install`, then:

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

This puts Lectern in `~/Applications`. The tests run with `app/testbed.sh --build`; [their README](app/testbed/README.md) says what they cover and need.

## Credits

Lectern is built on [FluidAudio](https://github.com/FluidInference/FluidAudio), [mlx-audio](https://github.com/Blaizzy/mlx-audio) and [Sparkle](https://sparkle-project.org). It runs [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0), [Qwen3](https://huggingface.co/Qwen/Qwen3-0.6B) and [Qwen3-ASR](https://huggingface.co/Qwen/Qwen3-ASR-1.7B) (Apache 2.0), and [pyannote community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) and [NVIDIA Parakeet](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0). Their licences apply to those parts.

## License

[MIT](LICENSE) © 2026 Julian Schwabecher

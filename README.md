<p align="center">
  <img src="docs/images/icon-256.png" width="96" height="96" alt="Lectern icon">
</p>

<h1 align="center">Lectern</h1>

<p align="center">
  <b>The lecture recorder for students with a MacBook.</b><br>
  Record class from the menu bar and read it a few minutes later. Before the exam, search the whole semester and replay the part you didn't follow.
</p>

<p align="center">
  <a href="https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg"><img src="https://img.shields.io/badge/Download%20for%20Mac-C2410C?style=for-the-badge&logo=apple&logoColor=white" height="36" alt="Download Lectern for Mac"></a>
</p>

<p align="center">
  For lectures in English, on a Mac with an M1 chip or newer.<br>
  Intel Mac? <a href="https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern-Intel.dmg">Download the version for Intel</a>, which <a href="https://julian-schwabecher.github.io/lectern/guide/intel.html">transcribes only at night</a>.<br>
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
  <img alt="Apple Silicon or Intel" src="https://img.shields.io/badge/Mac-Apple%20Silicon%20or%20Intel-black">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
  <img alt="Transcribed on your Mac" src="https://img.shields.io/badge/transcribed-on%20your%20Mac-2ea44f">
</p>

<p align="center">
  <a href="https://julian-schwabecher.github.io/lectern/images/lectern-tour.mp4"><img src="docs/images/lectern-search.gif" width="900" alt="A search for “midterm” finds six lectures. One is opened at the sentence with that word, under it the mark “This matters” from class, and a click on a word plays the lecture from there, with each word lit up as it is said"></a><br>
  <a href="https://julian-schwabecher.github.io/lectern/images/lectern-tour.mp4">Watch the whole tour</a> (half a minute, no sound), or just <a href="https://julian-schwabecher.github.io/lectern/images/lectern-record.mp4">recording a class</a> or <a href="https://julian-schwabecher.github.io/lectern/images/lectern-search.mp4">searching</a>. On <a href="https://julian-schwabecher.github.io/lectern/#watch">the website</a> it plays as you scroll.
</p>

Lectern records your lectures, transcribes them on your own Mac and files them by class. It is free and open source, with no account, no subscription and no limit on minutes. It is made for lectures in English ([other languages](https://julian-schwabecher.github.io/lectern/guide/models.html#languages)) and is [Mac only](https://julian-schwabecher.github.io/lectern/guide/platforms.html) for now.

What follows is about Macs with Apple Silicon. On an Intel Mac, Lectern records by day and transcribes once, at night: [what is different there](https://julian-schwabecher.github.io/lectern/guide/intel.html).

## What it does for you

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
    <img src="docs/images/window-light.png" width="900" alt="Lectern's window with a sample calculus lecture: the transcript with a student's question, notation and a mark, and beside it the lecture's chapters, marks and questions">
  </picture>
</p>

### Before the semester

- **Add your timetable once.** Drop in a screenshot, a PDF or your school's `.ics` file. Lectern then names each recording after its class and knows when to remind you.
- **Start from Canvas.** Lectern can [collect the terms of each course](https://julian-schwabecher.github.io/lectern/guide/classes.html#canvas) from its Canvas documents, which helps it tell your classes apart.

### In class

- **Record in one click**, from the menu bar or with a keyboard shortcut you set. Your notes stay in front.
- **Get a reminder if you forget.** Ten minutes into a class, a silent banner offers to record it.
- **Mark the moment** as *Didn't follow*, *This matters* or *Deadline*, and find it again later.
- **Add the slides**, and the transcript shows which page each part was about. (PDFs need `brew install poppler`; PowerPoint works without it.)
- **Take class online.** Record the sound of one app, such as your browser or a call, instead of the microphone.
- **Keep what you recorded.** Lectern warns you when no sound arrives or the disk is filling up. If you close the lid, it saves, and offers to record the rest if class is still on when you open it.

### After class

- **Read it the same day.** Lectern writes the draft while it records, so it is ready a few minutes after you stop, with a label for each speaker. From students, a lecture's transcript keeps only the questions; the rest stays in the JSON file.
- **Find it under the right class.** Each lecture gets a title and is filed for you, or left unsorted if Lectern can't tell. In one student's semester, 37 of 42 were filed correctly and 5 were left unsorted.
- **Wake up to a better version.** While your Mac charges overnight, a slower second pass replaces the draft. Where it can't follow a sentence, the draft's words stay and are marked `[unclear]`, so you know where to listen again. Other mistakes aren't marked.
- **See what you missed.** Classes without a recording are marked on a calendar. Add a classmate's recording and it is transcribed like your own.

### When you study

- **Search every lecture** by what was said.
- **Click a word to hear it**, skip back 15 seconds, or change the speed.
- **Jump around a long lecture** by its chapters, your marks and the questions students asked.\*
- **Read maths as maths.** "x squared" is shown as x².
- **Get study notes and flashcards.**\* A summary, key terms, formulas, deadlines and Anki cards, written by Claude from the transcript. This is [off until you turn it on](https://julian-schwabecher.github.io/lectern/guide/transcripts.html#study-notes) and needs Claude Code on your Mac.
- **Bring your old lectures**, as audio or video files or as [exports](https://julian-schwabecher.github.io/lectern/guide/import.html) from Otter, Zoom, Teams and other apps.
- **Keep everything.** Each lecture is saved as plain files in a folder you choose: subtitles (`.srt`), JSON, and Markdown that opens in any notes app:

```markdown
# 2026-11-04 14.10 Calculus – Limits and continuity

**Instructor** [00:00]: Okay, last time we finished the epsilon-delta definition of a limit…
**Student 1** [04:12]: Does the squeeze theorem need both bounds to be continuous?
**Instructor** [04:18]: Good question. No, only that they have the same limit at that point…
```

\* The list of questions, the Instructor and Student labels, and study notes need a [course folder](#before-your-first-class) for the class. They come with the second pass, and so do the chapters.

## Install

You need a Mac with macOS 14 or later. **Apple menu → About This Mac** shows its version and its chip.

- **Apple M1 or later:** take Lectern.dmg, below.
- **Intel:** take [Lectern-Intel.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern-Intel.dmg) instead, and read [Lectern on an Intel Mac](https://julian-schwabecher.github.io/lectern/guide/intel.html). It records by day and makes its transcripts at night, while the Mac is awake, plugged in and open. It downloads about 0.8 GB.

On Apple Silicon the models are a one-time download: about 2 GB on a Mac with 8 GB of memory, 5.4 GB with 16 GB or more.

1. Download [Lectern.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg), open it, and drag **Lectern** into **Applications**.
2. Open Lectern. macOS blocks it the first time, because it is not notarized: Apple hasn't checked it. Close the message (don't move Lectern to the Trash), open **System Settings → Privacy & Security**, scroll down, click **Open Anyway** and enter your password. The button is there for about an hour. If it is gone, open Lectern again and it comes back. See [Apple's instructions](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).
3. Choose where recordings go (iCloud Drive or only this Mac) and which model to use. A short walkthrough then shows how Lectern works while it downloads what it needs. You can already record, and transcripts start once the first 0.6 GB is there. Lectern leaves Homebrew and the system Python alone. From then on it opens at login.
4. Drop your timetable on the walkthrough's first picture, or later on the window: a screenshot, a PDF or an `.ics` file. Recordings are then named after your classes, and you get the reminders. Lectern can also read your [calendar](https://julian-schwabecher.github.io/lectern/guide/schedule.html#calendar), for classes that have a word list.

### Before your first class

> [!IMPORTANT]
> Ask before you record. Many schools require the instructor's permission, and some courses forbid uploading course material to AI services. Check both before you record, and before you turn on cloud transcription or Claude.

- **Keep the lid open.** Closing it cuts the Mac's own microphone, so Lectern stops and saves.
- **Plug the Mac in at night.** The second pass runs between 1:00 and 7:00 while the Mac is awake. A switch in setup lets it wake by itself at 1:30. Once it has started, Lectern keeps a plugged-in Mac awake until it is done or the night is over.
- **Teach it your course's words.** Each class has a word list, a text file that Lectern starts with the first recording of a class on your timetable. Add the names it gets wrong and how it misheard them, and it corrects them from then on. There are [examples](examples/vocab/) to copy.
- **Give each class a course folder.** An `@folder:` line in its word list unlocks the features marked \* above, and puts a copy of each transcript there. A word list with one correction and a folder looks like this:

```
Toulmin: Toolman, Tolman
@folder: ~/School/MATH101/Lectures
```

## Privacy

Recording, transcription, speaker labels and sorting all happen on your Mac, so no transcription service gets your lectures. The files go in the folder you chose. Unless you change it, that is your own iCloud Drive, so Apple syncs them. **This Mac only** means `Documents/Lectern`, which iCloud copies too if it syncs your Documents. By default, Lectern itself goes online only to download models and tools and to check for updates.

These features do send something. Each is off until you set it up:

| Feature | What leaves your Mac | Where to set it up |
|---|---|---|
| Your own GPU machine | The audio and its draft, with terms from the class's word list and slides, over SSH, to a computer you run | Settings → General → Transcription |
| Cloud transcription | The audio, with up to 40 terms from the class's word list and slides, to the service you pick | Settings → Models |
| Sorting with Claude | About 1,000 words of each lecture whose name doesn't already give its class, with its name, time and length, which classes you recorded at that hour before, and each class's name, description and terms | Settings → General → Claude |
| Study notes from Claude | The transcript's text, never the audio | Settings → General → Claude |
| Canvas | Your access token, to your school's Canvas | Settings → Integrations |
| The link to your iPhone and iPad | The transcript and state of each recording from your iPhone or iPad, and this Mac's name, to your own private iCloud | Settings → Integrations |
| Google Calendar, signed in to directly | A sign-in with a Google client of your own, and read-only requests for your events. A Google account in the Mac's Calendar app needs none of this | Schedule |

## How accurate is it?

It depends mostly on the room and on how close you sit. There is no human transcript to measure against yet. On 17 real lectures (11.4 hours), recorded from a student's seat, this many words in a hundred differed from what most of five speech models heard on the room's own microphone:

| | Words that differ |
|---|---|
| Draft, a few minutes after class | 12.3% |
| Second pass on a Mac with 16 GB of memory or more | 9.2% |
| Second pass on a Mac with 8 GB | 12.5% |

So on an 8 GB Mac the second pass gets about as many words wrong as the draft, and **Draft only** is a fair choice in setup.

Take these as a rough guide. Nobody has checked the five models' text by ear, and one of the five is the model of the 16 GB second pass. Nearly all the lectures are from two courses. Stretches where only the laptop heard someone speak are left out; with them it is 15.9% for the draft and 13.3% for the 16 GB second pass. The second pass was scored on a GPU machine. Four of the lectures were also run on a Mac with the 16 GB model and came out about the same (5.0% against 5.1%). The [accuracy notes](https://julian-schwabecher.github.io/lectern/guide/accuracy.html) have the method, the models' published scores and what was tried on the sound.

## How it works

<p align="center">
  <img src="docs/images/pipeline.png" width="980" alt="Pipeline diagram: a Calculus lecture enters as audio, Cohere Nano drafts the words, Qwen names the lecture, pyannote adds speaker labels, then the draft waits overnight. Cohere Transcribe 2.0 rereads it, and the Calculus word list corrects epsilon delta to epsilon-delta.">
</p>

[How transcription works](https://julian-schwabecher.github.io/lectern/guide/pipeline.html) explains each step, and [Models](https://julian-schwabecher.github.io/lectern/guide/models.html) lists the models you can pick. If you have a Linux machine with an NVIDIA GPU, it can run the second pass as soon as the draft is ready.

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
| Get started | [Install](https://julian-schwabecher.github.io/lectern/guide/install.html) · [Intel Mac](https://julian-schwabecher.github.io/lectern/guide/intel.html) · [First recording](https://julian-schwabecher.github.io/lectern/guide/first-recording.html) |
| Use it every day | [Recording](https://julian-schwabecher.github.io/lectern/guide/recording.html) · [Classes and word lists](https://julian-schwabecher.github.io/lectern/guide/classes.html) · [Schedule and reminders](https://julian-schwabecher.github.io/lectern/guide/schedule.html) · [Import recordings](https://julian-schwabecher.github.io/lectern/guide/import.html) · [Transcripts](https://julian-schwabecher.github.io/lectern/guide/transcripts.html) |
| Know how it works | [How transcription works](https://julian-schwabecher.github.io/lectern/guide/pipeline.html) · [Models](https://julian-schwabecher.github.io/lectern/guide/models.html) · [Accuracy](https://julian-schwabecher.github.io/lectern/guide/accuracy.html) · [Privacy](https://julian-schwabecher.github.io/lectern/guide/privacy.html) |
| Look something up | [Settings](https://julian-schwabecher.github.io/lectern/guide/settings.html) · [Troubleshooting](https://julian-schwabecher.github.io/lectern/guide/troubleshooting.html) · [Uninstall](https://julian-schwabecher.github.io/lectern/guide/uninstall.html) |
| Use transcripts in other tools | [Transcript format](https://julian-schwabecher.github.io/lectern/guide/format.html) · [Transcript JSON](https://julian-schwabecher.github.io/lectern/guide/json.html) · [JSON Schema](docs/schema/transcript-v1.schema.json) |

The whole guide is also [one Markdown file](docs/GUIDE.md).

## Build from source

Install Apple's Command Line Tools with `xcode-select --install`. Lectern needs Swift 6.3, which comes with version 26.4 of the tools and needs macOS 26.2. An Intel Mac on macOS 14 or 15 has to use the download. Then:

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

This puts Lectern in `~/Applications`. The tests run with `app/testbed.sh --build`; [their README](app/testbed/README.md) says what they cover and need.

## Credits

Lectern is built on [FluidAudio](https://github.com/FluidInference/FluidAudio), [mlx-audio](https://github.com/Blaizzy/mlx-audio) and [Sparkle](https://sparkle-project.org). It runs [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0), [Qwen3](https://huggingface.co/Qwen/Qwen3-0.6B) and [Qwen3-ASR](https://huggingface.co/Qwen/Qwen3-ASR-1.7B) (Apache 2.0), and [pyannote community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) and [NVIDIA Parakeet](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0). On an Intel Mac it runs with [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) (Apache 2.0) instead of FluidAudio and mlx-audio, and uses [NVIDIA Parakeet v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) (CC BY 4.0), [pyannote segmentation 3.0](https://huggingface.co/pyannote/segmentation-3.0) (MIT) and [WeSpeaker's ResNet34-LM](https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM), trained on VoxCeleb (CC BY 4.0). Their licences apply to those parts.

## License

[MIT](LICENSE) © 2026 Julian Schwabecher

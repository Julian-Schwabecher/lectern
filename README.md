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
  Intel Mac? <a href="https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern-Intel.dmg">Download the version for Intel</a>, which <a href="https://lecternrecord.app/guide/intel.html">transcribes only at night</a>.
</p>

<p align="center">
  <a href="https://lecternrecord.app/">Website</a>
  ·
  <a href="https://lecternrecord.app/#demo">Preview</a>
  ·
  <a href="https://lecternrecord.app/guide/">Docs</a>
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
  <a href="https://lecternrecord.app/images/lectern-tour.mp4"><img src="docs/images/lectern-search.gif" width="900" alt="A search for “midterm” finds six lectures. One is opened at the sentence with that word, under it the mark “This matters” from class, and a click on a word plays the lecture from there, with each word lit up as it is said"></a><br>
  <a href="https://lecternrecord.app/images/lectern-tour.mp4">Watch the whole tour</a> (half a minute, no sound), or just <a href="https://lecternrecord.app/images/lectern-record.mp4">recording a class</a> or <a href="https://lecternrecord.app/images/lectern-search.mp4">searching</a>. On <a href="https://lecternrecord.app/#watch">the website</a> it plays as you scroll.
</p>

Lectern records your lectures, transcribes them on your own Mac and files them by class. It is free and open source, with no account, no subscription and no limit on minutes. It is made for lectures in English, a class can have [another language](https://lecternrecord.app/guide/models.html#languages), and it is made for the Mac. For Windows there is a [test version](https://github.com/Julian-Schwabecher/lectern/releases?q=windows-v), which isn't ready to rely on.

What follows is about Macs with Apple Silicon. On an Intel Mac, Lectern records by day and transcribes once, at night: [what is different there](https://lecternrecord.app/guide/intel.html).

## What it does for you

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
    <img src="docs/images/window-light.png" width="900" alt="Lectern's window with a sample calculus lecture: the transcript with a student's question, notation and a mark, and beside it the lecture's chapters, marks and questions">
  </picture>
</p>

### Before the semester

- **Add your timetable once.** Drop in a screenshot, a PDF or your school's `.ics` file. Lectern then names each recording after its class and knows when to remind you.
- **Start from Canvas.** Lectern can [collect the terms of each course](https://lecternrecord.app/guide/classes.html#canvas) from its Canvas documents, which helps it tell your classes apart.

### In class

- **Record in one click**, from the menu bar or with a keyboard shortcut you set. Your notes stay in front.
- **Get a reminder if you forget.** Ten minutes into a class, a silent banner offers to record it.
- **Mark the moment** as *Didn't follow*, *This matters* or *Deadline*, and find it again later.
- **Add the slides**, and the transcript shows which page each part was about. PDF and PowerPoint both work.
- **Take class online.** Record the sound of one app, such as your browser or a call, instead of the microphone.
- **Keep what you recorded.** Lectern warns you when no sound arrives or the disk is filling up. If you close the lid, it saves, and offers to record the rest if class is still on when you open it.

### After class

- **Read it the same day.** Lectern writes the draft while it records, so it is ready a few minutes after you stop, with a label for each speaker. From students, a lecture's transcript keeps only the questions; the rest stays in the JSON file.
- **Find it under the right class.** Each lecture gets a title and is filed for you, or left unsorted if Lectern can't tell. In one student's semester, 37 of 42 were filed correctly and 5 were left unsorted.
- **Wake up to a better version.** While your Mac charges overnight, a slower second pass replaces the draft. Where it can't follow a sentence, the draft's words stay and are marked `[unclear]`, so you know where to listen again. Other mistakes aren't marked.
- **Correct it.** Fix a paragraph or [name a speaker](https://lecternrecord.app/guide/transcripts.html#names-and-speakers) in Lectern. The second pass keeps your changes, or tells you which it could not place.
- **See what you missed.** Classes without a recording are marked on a calendar. Add a classmate's recording and it is transcribed like your own.

### When you study

- **Search every lecture** by what was said.
- **Click a word to hear it**, skip back 15 seconds, or change the speed.
- **Jump around a long lecture** by its chapters, your marks and the questions students asked.\*
- **Read maths as maths.** "x squared" is shown as x².
- **Get study notes and flashcards.**\* A summary, key terms, formulas, deadlines and Anki cards, written by Claude from the transcript. This is [off until you turn it on](https://lecternrecord.app/guide/transcripts.html#study-notes) and needs Claude Code on your Mac.
- **Use your own study tool.** [Put a class's transcripts into one file](https://lecternrecord.app/guide/study-tools.html) for Gemini Notebook, ChatGPT or Claude. Lectern itself sends nothing.
- **Bring your old lectures**, as audio or video files or as [exports](https://lecternrecord.app/guide/import.html) from Otter, Zoom, Teams and other apps.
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
- **Intel:** take [Lectern-Intel.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern-Intel.dmg) instead, and read [Lectern on an Intel Mac](https://lecternrecord.app/guide/intel.html). It records by day and makes its transcripts at night, while the Mac is awake, plugged in and open. It downloads about 0.8 GB.

On Apple Silicon the models are a one-time download: about 3.7 GB on a Mac with 8 GB of memory, 5.4 GB with 16 GB or more.

1. Download [Lectern.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg), open it, and drag **Lectern** into **Applications**.
2. Open Lectern. The first time, macOS says that it was downloaded from the Internet and asks if you want to open it. Click **Open**.
3. Choose where recordings go (iCloud Drive or only this Mac) and which model to use. A short walkthrough then shows how Lectern works while it downloads what it needs. You can already record, and transcripts start once the first 0.6 GB is there. Lectern leaves Homebrew and the system Python alone. From then on it opens at login.
4. Drop your timetable on the walkthrough's first picture, or later on the window: a screenshot, a PDF or an `.ics` file. Recordings are then named after your classes, and you get the reminders. Lectern can also read your [calendar](https://lecternrecord.app/guide/schedule.html#calendar), for classes that have a word list.

The [test version for Windows](https://github.com/Julian-Schwabecher/lectern/releases?q=windows-v) says in its release notes how to install it.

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
| Study notes from Claude | The transcript's text with the speakers' names and times, the slide markers, the class's name, the name of the folder its course folder is in, and the lecture's date and time (or its name, without a date), never the audio | Settings → General → Claude |
| Canvas | Your access token, to your school's Canvas | Settings → Integrations |
| The link to your iPhone and iPad, which can't be turned on in 0.0.22 yet | The transcript and state of each recording from your iPhone or iPad, this Mac's name, and the names, times and rooms of your classes and one-off events, also those from Google Calendar, to your own private iCloud | Settings → Integrations |
| Google Calendar, signed in to directly | A sign-in with a Google client of your own, and read-only requests for your events. A Google account in the Mac's Calendar app needs none of this | Schedule |

**Report a problem…** and **Suggest something…** in the Help menu open a form on GitHub in your browser. The link holds the version of Lectern and, for a problem, your macOS, chip and memory.

## How accurate is it?

It depends mostly on the room and on how close you sit. There is no human transcript to measure against yet. On 17 real lectures (11.4 hours), recorded from a student's seat, this many words in a hundred differed from what most of five speech models heard on the room's own microphone:

| | Words that differ |
|---|---|
| Draft, a few minutes after class | 12.3% |
| Second pass, Cohere Transcribe 2.0 | 9.2% |
| Second pass, the smaller Cohere Transcribe 2.0 Nano | 12.5% |

A Mac with 8 GB of memory runs Cohere Transcribe 2.0 in 8 bits. That build was not part of this measurement. On 26 other recordings, 6.5 hours of public lectures and meetings with human transcripts, it got as many words wrong as the full-size model: 10.4%, against 12.9% for Nano.

Take these as a rough guide. Nobody has checked the five models' text by ear, and one of the five is the model of the second pass. Nearly all the lectures are from two courses. Stretches where only the laptop heard someone speak are left out; with them it is 15.9% for the draft and 13.3% for the second pass with Cohere Transcribe 2.0. The second pass was scored on a GPU machine. Four of the lectures were also run on a Mac with the same model and came out about the same (5.0% against 5.1%). The [accuracy notes](https://lecternrecord.app/guide/accuracy.html) have the method, the models' published scores and what was tried on the sound.

## How it works

<p align="center">
  <img src="docs/images/pipeline.png" width="980" alt="Pipeline diagram: a Calculus lecture enters as audio, Cohere Nano drafts the words, Qwen names the lecture, pyannote adds speaker labels, then the draft waits overnight. Cohere Transcribe 2.0 rereads it, and the Calculus word list corrects epsilon delta to epsilon-delta.">
</p>

[How transcription works](https://lecternrecord.app/guide/pipeline.html) explains each step, and [Models](https://lecternrecord.app/guide/models.html) lists the models you can pick. If you have a Linux machine with an NVIDIA GPU, it can run the second pass as soon as the draft is ready.

## Feedback

Lectern is an early project by one student, and so far it has been measured on one student's lectures. What helps most is hearing how it does in yours: names and terms it got wrong, a lecture filed under the wrong class, or a step of the setup where you got stuck.

- [Report a problem](https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem.yml), or [one with the test version for Windows](https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem-windows.yml)
- [Lectern read your timetable wrong](https://github.com/Julian-Schwabecher/lectern/issues/new?template=timetable.yml): every school's looks different, and yours can become a test
- [Suggest something](https://github.com/Julian-Schwabecher/lectern/issues/new?template=idea.yml)
- [Help out](CONTRIBUTING.md), with or without code

The forms need a free GitHub account. Reports are public, so describe what went wrong, and leave out recordings, transcripts and names.

If Lectern is useful to you, a star on this page helps other students find it.

## Documentation

| To | Read |
|---|---|
| Get started | [Install](https://lecternrecord.app/guide/install.html) · [Intel Mac](https://lecternrecord.app/guide/intel.html) · [First recording](https://lecternrecord.app/guide/first-recording.html) |
| Use it every day | [Recording](https://lecternrecord.app/guide/recording.html) · [Classes and word lists](https://lecternrecord.app/guide/classes.html) · [Schedule and reminders](https://lecternrecord.app/guide/schedule.html) · [Import recordings](https://lecternrecord.app/guide/import.html) · [Transcripts](https://lecternrecord.app/guide/transcripts.html) |
| Know how it works | [How transcription works](https://lecternrecord.app/guide/pipeline.html) · [Models](https://lecternrecord.app/guide/models.html) · [Accuracy](https://lecternrecord.app/guide/accuracy.html) · [Privacy](https://lecternrecord.app/guide/privacy.html) |
| Look something up | [Settings](https://lecternrecord.app/guide/settings.html) · [Troubleshooting](https://lecternrecord.app/guide/troubleshooting.html) · [Uninstall](https://lecternrecord.app/guide/uninstall.html) |
| Use transcripts in other tools | [Transcript format](https://lecternrecord.app/guide/format.html) · [Transcript JSON](https://lecternrecord.app/guide/json.html) · [JSON Schema](docs/schema/transcript-v1.schema.json) |

The whole guide is also [one Markdown file](docs/GUIDE.md).

## Build from source

Install Apple's Command Line Tools with `xcode-select --install`. Lectern needs Swift 6.3, which comes with version 26.4 of the tools and needs macOS 26.2. An Intel Mac on macOS 14 or 15 has to use the download. Then:

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

This puts Lectern in `~/Applications`. The tests run with `app/testbed.sh --build`; [their README](app/testbed/README.md) says what they cover and need. [windows/README.md](windows/README.md) says how to build Lectern for Windows.

## Credits

Lectern is built on [FluidAudio](https://github.com/FluidInference/FluidAudio), [mlx-audio](https://github.com/Neywa-Labs/mlx-audio) and [Sparkle](https://sparkle-project.org). It runs [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0), [Qwen3](https://huggingface.co/Qwen/Qwen3-0.6B) and [Qwen3-ASR](https://huggingface.co/Qwen/Qwen3-ASR-1.7B) (Apache 2.0), and [pyannote community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) and [NVIDIA Parakeet](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0). On an Intel Mac it runs with [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) (Apache 2.0) instead of FluidAudio and mlx-audio, and uses [NVIDIA Parakeet v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) (CC BY 4.0), [pyannote segmentation 3.0](https://huggingface.co/pyannote/segmentation-3.0) (MIT) and [WeSpeaker's ResNet34-LM](https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM), trained on VoxCeleb (CC BY 4.0). Their licences apply to those parts.

## License

[MIT](LICENSE) © 2026 Julian Schwabecher

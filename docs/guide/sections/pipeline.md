# How transcription works

Follow a recording from the live draft to the overnight accurate pass.

Lectern transcribes every recording twice on the same Mac that recorded it. The first pass is a fast draft you can read in minutes. The second pass is a more accurate reread, usually overnight while the Mac is plugged in. An optional GPU machine can run that second pass as soon as a draft is ready.

<p align="center">
  <img src="images/pipeline-detail.png" width="960" alt="Detailed Lectern pipeline: capture, live Nano draft, fast pass with pyannote and Qwen naming, overnight hold, then the accurate pass.">
</p>

The default models are [Cohere Transcribe 2.0 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) for the draft and [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) for the accurate pass. Both run on this Mac unless you assign a [cloud client](models.html) or name a GPU machine. Speaker labels, lecture naming, and sorting stay on the Mac. [Privacy](privacy.html) lists the extras that send data elsewhere.

## While you record

While a lecture is recording, Lectern writes a PCM CAF that can be read before you press Stop. About every 90 seconds it transcribes the finished stretch at full speed, caches the words, and sleeps. It does not slow the model down to realtime: a short burst uses less energy than keeping the Neural Engine busy for the whole class.

Those live words land in `Meetings/live-draft.json` so other tools can follow the class as it happens. Speakers and turns wait for the full recording. After Stop, Lectern finishes the tail of the live draft. There is no switch for the live draft. [Advanced settings…](settings.html#advanced-settings) says how to start Lectern without it; the draft then starts after Stop.

Keep the lid open for a microphone recording. A MacBook cuts its built-in microphone when the lid closes, so Lectern stops and saves that recording. See [Recording](recording.html).

## Fast draft

After the file is in the Inbox, the fast pass writes the first transcript. Before either pass, ffmpeg writes a 16 kHz mono WAV and normalizes loudness to −16 LUFS, with peaks limited to −1.5 dBTP. The stored recording is unchanged. Cohere Transcribe 2.0 Nano runs on the Neural Engine.

The same pass labels who spoke when, with pyannote community-1 by default, or NVIDIA Nemotron 3 if you pick that in Advanced settings…. A headcount in the file name, such as `Game night (5 people)`, helps those labels. Then Qwen3-0.6B, a small model that also runs on this Mac, reads the transcript and writes a short topic for the file name. If that model is missing, Lectern downloads it the first time a lecture needs a name, which can hold up that one draft for up to 10 minutes. If that fails, the lecture is finished without a topic.

The header of the Markdown file says **Fast draft**. You also get `.srt` subtitles and `.json`. On a lecture, the draft keeps only those sentences of a student that ask something. The accurate pass still rereads every speaker. A recording Lectern itself saved skips the 60-second Inbox settle wait. Dropped files still wait until they have been unchanged that long.

The fast pass starts soon after a recording lands, on battery too, unless you change when transcription runs in More settings…. Speed on an M3 is about 80 seconds per 47-minute lecture, so 10 hours of audio takes roughly 20 minutes.

**Activity** in the Lectern window shows the draft while it is being written, and anything still waiting in the Inbox. The running job lists the steps: preparing the audio, transcribing, sorting the class when the name does not already say it, naming the lecture, labeling speakers, matching slides when a deck is attached, and writing the transcript. The accurate pass lists preparing, labeling speakers, rereading the draft, and writing. A card at the top right of the window names the current step, and says when that draft transcript is ready.

## Overnight accurate pass

The draft is meant to be useful the same day. The accurate pass is a second, heavier reread. On this Mac it runs between 01:00 and 07:00, while the Mac is awake and on AC power. A second launchd job, `com.$USER.meeting-transcriber.nightly`, checks every 30 minutes.

The Mac has to be awake for that pass. **Wake it at 1:30** in More settings… asks macOS to wake this Mac for it. One night awake and plugged in clears more than a week of lectures. If drafts are still waiting after 3 days, the watchdog says so. The pass stops at 07:00, or when you unplug, and picks up where it left off the next night.

On this Mac the default accurate model is Cohere Transcribe 2.0, through mlx-audio. An 8 GB Mac uses Cohere Transcribe 2.0 Nano for that pass instead. The pass works in this order:

1. It takes each sentence of the fast draft's turns, plus any speech pyannote hears that the draft has no words for.
2. It transcribes those stretches in pieces of at most 30 seconds, cut at the quietest moment.
3. It applies the class aliases. Qwen3-ASR, if you pick it instead, also gets the class vocabulary as hotwords.
4. It checks each sentence against the draft. When the model loops, or returns far fewer or far more words than the draft for the same stretch, it redoes the sentence in 15-second pieces. If that fails too, it keeps the draft's text for that sentence, marked `[unclear]`. The header says how many turns did. The `.json` marks that sentence `kept_draft`.
5. It keeps the draft as `<name>.fast.md`, `.fast.json`, and `.fast.srt`, and writes the accurate text as the current transcript.

Before 2026-10-21 the accurate pass transcribed only what pyannote called speech, which on some lectures was 6–45% of the audio, and it let the model's loops through. 19 of the first 62 accurate transcripts came out worse than their drafts. The current pass rereads the draft's sentences and keeps `[unclear]` when a stretch is still hard to hear.

To run the accurate pass right now, regardless of time or power, press **Run now** on **Activity**. The same [by hand](settings.html#running-a-script-by-hand), here for at most 4 lectures:

```sh
./transcribe_meetings.py --nightly --force --limit 4
```

## After the accurate pass

In a class with an `@folder:` line ([Classes and word lists](classes.html#copies-in-course-folders)), a voice with at least 60% of the talking time is labelled **Instructor**, and the others **Student 1**, **Student 2**, and so on, in the order they first speak. All other recordings keep `Speaker N`. On a lecture, only the sentences in which a student asks something are kept, and a co-lecturer or guest who speaks at length is kept in full. Tutorials, practicals, events, and meetings keep every speaker.

The header also gets an audio-quality line: `good`, `fair`, or `poor`, with the words per minute and how many turns the accurate model failed on. Clear lectures run 100–190 words a minute; very noisy ones come out near 70. *Poor* is under 85 words a minute, or more than 12% of turns failed. In a class with an `@folder:` line, a poor lecture of 10 minutes or longer also sends a notification.

If you attached a PDF or PowerPoint deck to that recording, Lectern matches the lecture against those pages first. Otherwise it can match the lecture against the course's PDFs. Either way it puts slide markers in the transcript. PDFs need `pdftotext` from Homebrew's `poppler`; PowerPoint decks do not. Chapter breaks are cut at a long pause, about every few minutes, with no language model. Study notes stay off unless you turn them on; that extra sends the transcript to Claude, and the class needs an `@folder:` line. See [Privacy](privacy.html) and [Transcripts](transcripts.html).

## A GPU machine

You can name your own Linux machine with an NVIDIA GPU in More settings… → **An always-on machine** → **Another machine**. The accurate pass then runs there whenever a draft is waiting, including during the day. The Mac hands the job off and can sleep.

Each run of the nightly agent first collects finished jobs, then sends every draft that has no job yet: the original recording, the segment list, the worker, and a small runner script. That takes about 25 seconds per lecture. The fast pass starts the agent as soon as it has made a draft, and a run keeps collecting for up to 10 minutes. A lecture's accurate version usually arrives a few minutes after the recording. The 30-minute schedule is the fallback.

The host runs jobs one at a time. On a GPU host the accurate pass uses Cohere Transcribe 2.0 at full precision (bf16, Transformers). A job waits while another process on the host holds 1 GiB or more of GPU memory. A failed job is tried again after 24 hours. While the host is unreachable, drafts wait, and the watchdog speaks up after 3 days.

The audio leaves the Mac for that machine, over SSH. A VPN such as Tailscale keeps it off the open internet. That is one of the optional extras on [Privacy](privacy.html).

The GPU machine needs `ffmpeg`, `flock`, and `setsid`. One-time setup:

```sh
curl -LsSf https://astral.sh/uv/install.sh | sh
uv venv --python 3.12 ~/meeting-asr/venv
uv pip install --python ~/meeting-asr/venv/bin/python 'transformers[torch,audio]>=5.27.0' soundfile numpy
~/meeting-asr/venv/bin/python -c "from huggingface_hub import snapshot_download; snapshot_download('CohereLabs/cohere-transcribe-2.0')"
```

Then authorize the Mac's key on it (`ssh-copy-id me@gpu-box`) and name it in More settings…, for example `me@gpu-box`. Jobs in progress are listed in `~/Library/Caches/meeting-transcriber-remote/`, and on the host in `~/meeting-asr/jobs/`.

A cloud client assigned to the accurate pass also rereads each draft whenever a draft is waiting, the same way a GPU host does. The audio then goes to that API. See [Models](models.html).

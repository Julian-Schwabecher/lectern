# How transcription works

Follow a recording from the live draft to the overnight accurate pass.

This page is about Macs with Apple Silicon. An Intel Mac transcribes once, at night, with another model: see [Lectern on an Intel Mac](intel.html).

Lectern transcribes every recording twice on the same Mac that recorded it. The first pass is a fast draft you can read in minutes. The second pass is a more accurate reread, usually overnight while the Mac is plugged in. An optional GPU machine can run that second pass as soon as a draft is ready.

<figure class="diagram">
<div class="diagram-scroll" role="region" tabindex="0" aria-label="Pipeline diagram. It scrolls sideways on a small screen.">
<a href="images/pipeline-detail.svg"><img src="images/pipeline-detail.svg" width="1400" height="920" loading="lazy" alt="Detailed Lectern pipeline: capture, live Nano draft, fast pass with sorting into a class, Qwen naming and pyannote speaker labels, overnight hold, then the accurate pass."></a>
</div>
<figcaption>Select the diagram to open it full size. On a phone it scrolls sideways.</figcaption>
</figure>

The default models are [Cohere Transcribe 2.0 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) for the draft and [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) for the accurate pass. Both run on this Mac unless you assign a [cloud client](models.html) or name a GPU machine. Speaker labels, lecture naming, and sorting stay on the Mac. [Privacy](privacy.html) lists the extras that send data elsewhere.

## While you record

While a lecture is recording, Lectern writes a PCM CAF that can be read before you press Stop. About every 90 seconds it transcribes what is new at full speed, caches the words, and sleeps. It hears the lecture in the same windows as a draft made after Stop. It does not slow the model down to realtime: a short burst uses less energy than keeping the Neural Engine busy for the whole class.

Those live words land in `Meetings/live-draft.json` so other tools can follow the class as it happens. Speakers and turns wait for the full recording. After Stop, Lectern finishes the tail of the live draft. There is no switch for the live draft. [Advanced settings…](settings.html#advanced-settings) says how to start Lectern without it; the draft then starts after Stop.

Keep the lid open while this Mac's own microphone records. A MacBook cuts it when the lid closes, so Lectern stops and saves that recording. See [Recording](recording.html).

## Fast draft

After the file is in the Inbox, the fast pass writes the first transcript. Before either pass, ffmpeg writes a 16 kHz mono WAV. Nothing else is done to the sound, with one exception. On this Mac and on a GPU machine, the accurate pass raises a recording that is very quiet as a whole (`loudness_dbfs` in the `.json` under −40) to −26 dBFS, by one constant gain of at most 30 dB. The stored recording is not changed, and a cloud client gets the sound as it was recorded. Evening out the loudness, as 0.0.18 did, made the drafts no better and the accurate pass probably slightly worse, and removing the noise made both much worse ([Accuracy](accuracy.html)).

Cohere Transcribe 2.0 Nano runs on the Neural Engine. It hears at most 35 seconds at once, so it hears the recording in 35-second windows, one every 30 seconds. Lectern joins them by the time each word was said. Up to 0.0.18 they were joined where their texts matched. Some words then stood there twice, and when a phrase was said twice near a seam, everything between the two was lost: up to 4% of a lecture.

Now and then the model gets stuck in a window and writes one phrase over and over. It then hears the two halves of that window on their own. If a half gets stuck as well, one copy of the phrase stays. (A phrase someone really says at least four times in a row can be cut to one copy too.) And sometimes the model writes nothing although someone speaks, mostly in a very noisy recording. So a stretch of more than 10 seconds without a word is heard once more, with 10 seconds before and after it.

A [cloud client](models.html#cloud-clients) assigned to the draft writes the words instead. OpenAI's model gives no times, so they come from the live draft, or from a draft this Mac makes just for them. The text is OpenAI's.

When the words are there, Lectern sorts the recording into a class, unless its name or folder already says which. Then Qwen3-0.6B, a small model that also runs on this Mac, reads the words and writes a short topic for the file name. Lectern downloads that model by itself, at the latest when the first lecture needs a name, which can hold up that one draft for up to 10 minutes. With **Draft only**, or when a GPU machine does the accurate pass, click **Download** under **Lecture naming** in **Settings → Models** instead. Without the model, a lecture is finished without a topic.

Last, the same pass labels who spoke when, with pyannote community-1 by default, or NVIDIA Nemotron 3 if you pick that in Advanced settings…. A headcount in the file name, such as `Game night (5 people)`, helps those labels.

The header of the Markdown file says **Fast draft**. You also get `.srt` subtitles and `.json`. On a lecture, the draft keeps only those sentences of a student that ask something. The accurate pass still rereads every speaker. A recording Lectern itself saved skips the 60-second Inbox settle wait. Dropped files still wait until they have been unchanged that long.

The fast pass starts soon after a recording lands, on battery too. **Draft** in **Settings → General** changes when transcription runs. Speed on an M3 is about 80 seconds per 47-minute lecture, so 10 hours of audio takes roughly 20 minutes.

**Activity** in the Lectern window shows the draft while it is being written, and anything still waiting in the Inbox. The running job lists the steps: preparing the audio, transcribing, sorting the class when the name does not already say it, naming the lecture, labeling speakers, matching slides when a deck is attached, and writing the transcript. The accurate pass lists preparing, labeling speakers, rereading the draft, and writing. A card at the top right of the window names the current step, and says when that draft transcript is ready.

## Overnight accurate pass

The draft is meant to be useful the same day. The accurate pass is a second, heavier reread. On this Mac it runs between 01:00 and 07:00, while the Mac is awake and on AC power. A second launchd job, `com.$USER.meeting-transcriber.nightly`, checks every 30 minutes and at 1:30.

The Mac has to be awake for that pass. The switch in Set up…, or **Wake it at 1:30** in Settings → General, asks macOS to wake this Mac for it. One night awake and plugged in clears more than a week of lectures. If drafts are still waiting after 3 days, the watchdog says so. The pass stops at 07:00, or when you unplug, and picks up where it left off the next night.

While that pass has a lecture to work on, Lectern keeps this Mac awake, as long as it is on power. The display can still sleep. Once the pass is done, the night is over or you unplug the Mac, it sleeps as usual again. **Run now** does the same at any hour, and so does a draft that is set to run overnight. While a GPU machine does the work, this Mac can sleep.

On a night that matters, leave the lid open. A Mac on power may keep working with the lid shut, but macOS puts it to sleep when it gets too warm.

A plugged-in Mac that sleeps can also start the pass without the 1:30 wake, because macOS wakes it for a moment now and then. To let it sleep through the night, unplug it or choose **Fast drafts only** in Settings → General. A draft that is set to run overnight still keeps it awake for the few minutes it takes.

On this Mac the default accurate model is Cohere Transcribe 2.0, through mlx-audio. An 8 GB Mac uses the same model in 8 bits, which needs less memory. The pass works in this order:

1. It reads the whole recording, start to end, in pieces of up to 30 seconds, each cut at the quietest moment. That includes stretches where neither the draft nor pyannote heard anyone: in a noisy hall both miss real speech. Qwen3-ASR and cloud clients leave out a piece in which nobody was heard at all, because a model can make up words in silence.
2. It checks each piece against the draft's words there. A draft made by an older version often has no times for its words, only for whole paragraphs. Its words get their times from where the model reads the same ones. When the model loops, returns less than half the draft's words where the draft has 12 or more, or returns more words than anyone can say in that time, the piece is redone in 15-second pieces, and after that sentence by sentence (in 7.5-second pieces if the draft has no times for its words). A sentence that still fails keeps the draft's text, marked `[unclear]`. The header says how many turns did. The `.json` marks that sentence `kept_draft`. If the model leaves out a single sentence and the rest of the piece matches, nothing marks the gap. In 17 lectures that happened about twice per lecture to a sentence of four words or more, and more than half of those were words the draft had made up.
3. Each word goes to the draft sentence it was said in, or the nearest one, which gives it its speaker. Speech that neither the draft nor pyannote had heard goes to the lecturer when one voice has at least 60% of the talking time, and to the nearest speaker in any other recording.
4. It applies the class aliases. Qwen3-ASR, if you pick it instead, also gets the class vocabulary as hotwords.
5. It keeps the draft as `<name>.fast.md`, `.fast.json`, and `.fast.srt`, and writes the accurate text as the current transcript. If it is stopped there, or the disk is full, the draft stays the transcript until a later run has finished it ([Troubleshooting](troubleshooting.html#if-lectern-is-stopped-or-the-disk-is-full-while-it-saves)).

Two earlier versions lost accuracy by choosing what the model hears:

- Until 2026-10-21 it transcribed only what pyannote called speech, which on some lectures was 6–45% of the audio, and it let the model's loops through. 19 of the first 62 accurate transcripts came out worse than their drafts.
- From 0.0.10 to 0.0.18 it sent every draft sentence as a clip of its own, half of them under 3 seconds long. Without the words around it the model made about 55% more errors on the same sound, and 66% more than now with the loudness step 0.0.18 added. In a lecture hall those accurate transcripts are mostly worse than their drafts (13 of the 17 measured with 0.0.18). On clear recordings it is even ([Accuracy](accuracy.html)).

A transcript's `.json` says which version of the pass made it (`pipeline`: 4 in 0.0.18, 5 after it). An update of Lectern does not redo finished transcripts. While their recordings are still in `Processed/`, you can redo the ones made by older versions [by hand](settings.html#running-a-script-by-hand). This lists them:

```sh
./transcribe_meetings.py --redo-all --dry-run
```

This turns them back into drafts for the next accurate pass:

```sh
./transcribe_meetings.py --redo-all
```

Until the next accurate pass those lectures show their draft again. The old versions go to `Meetings/Replaced/v<N>/`, with any names or corrections you typed into the files: those are not carried over. Names and corrections you made in Lectern are. A copy in the course folder that you changed goes there too, as `<name> (course folder).md`, and so does a copy of the study notes. With study notes turned on, new ones are written after the accurate pass, 4 lectures per run. You can stop the command and start it again. It is for all lectures at once: with a lecture's name or `--limit` it changes nothing.

Add `--audio-dir DIR` when the recordings are somewhere else, such as a voice-memo folder. A transcript stays as it is when its recording is gone or can't be read, when the file with that name is not as long as the transcript, or when its course folder is on a disk that is not connected. While the accurate pass is **Off**, the command changes nothing. With **Fast drafts only**, the lectures stay drafts until you press **Run now** on **Activity**.

Transcribing a 50-minute lecture takes about a minute and a half on an M3 Mac, and less on a GPU host. With Cohere 2.0 the pass uses about 5 GB of memory while it runs, in 8 bits up to about 4 GB, and with Nano about 1.9 GB.

To run the accurate pass right now, regardless of time or power, press **Run now** on **Activity**. The same [by hand](settings.html#running-a-script-by-hand), here for at most 4 lectures:

```sh
./transcribe_meetings.py --nightly --force --limit 4
```

From 0.0.19 on, commands like these go by your choices in Lectern, such as the meetings folder and whether a lecture may go to Claude. In 0.0.18 they don't: [Running a script by hand](settings.html#running-a-script-by-hand) has the lines that set both.

## After the accurate pass

In a class with an `@folder:` line ([Classes and word lists](classes.html#copies-in-course-folders)), a voice with at least 60% of the talking time is labelled **Instructor**, and the others **Student 1**, **Student 2**, and so on, in the order they first speak. All other recordings keep `Speaker N`. On a lecture, only the sentences in which a student asks something are kept, and a co-lecturer or guest who speaks at length is kept in full. Tutorials, practicals, events, and meetings keep every speaker.

The header also gets an audio-quality line: `good`, `fair`, or `poor`, with the words per minute and how many turns the accurate model failed on. Clear lectures run 100–190 words a minute; very noisy ones come out near 70. *Poor* is under 85 words a minute, or more than 12% of turns failed. In a class with an `@folder:` line, a poor lecture of 10 minutes or longer also sends a notification.

If you attached a PDF or PowerPoint deck to that recording, Lectern matches the lecture against those pages first. Otherwise it can match the lecture against the course's PDFs. Either way it puts slide markers in the transcript. Chapter breaks are cut at a long pause, about every few minutes, with no language model. Study notes stay off unless you turn them on; that extra sends the transcript to Claude, and the class needs an `@folder:` line. See [Privacy](privacy.html) and [Transcripts](transcripts.html).

## A GPU machine

You can name your own Linux machine with an NVIDIA GPU in Settings → General → **Accurate pass** → **Another machine**. The accurate pass then runs there whenever a draft is waiting, including during the day. The Mac hands the job off and can sleep.

Each run of the nightly agent first collects finished jobs, then sends every draft that has no job yet: the original recording, the segment list, the worker, and a small runner script. That takes about 25 seconds per lecture. The fast pass starts the agent as soon as it has made a draft, and a run keeps collecting for up to 10 minutes. A lecture's accurate version usually arrives a few minutes after the recording. The 30-minute schedule is the fallback.

The host runs jobs one at a time. On a GPU host the accurate pass uses Cohere Transcribe 2.0 at full precision (bf16, Transformers). A job waits while another process on the host holds 1 GiB or more of GPU memory. A failed job is tried again after 24 hours. A job sent before Lectern was updated to a new version of the pass is sent again. While the host is unreachable, drafts wait, and the watchdog speaks up after 3 days.

The audio leaves the Mac for that machine, over SSH. A VPN such as Tailscale keeps it off the open internet. That is one of the optional extras on [Privacy](privacy.html).

The GPU machine needs `ffmpeg`, `flock`, and `setsid`. One-time setup:

```sh
curl -LsSf https://astral.sh/uv/install.sh | sh
uv venv --python 3.12 ~/meeting-asr/venv
uv pip install --python ~/meeting-asr/venv/bin/python 'transformers[torch,audio]>=5.27.0' soundfile numpy
~/meeting-asr/venv/bin/python -c "from huggingface_hub import snapshot_download; snapshot_download('CohereLabs/cohere-transcribe-2.0', revision='e7a14c47621a0b2f905fe22e42f601ac0e218201')"
```

Then authorize the Mac's key on it (`ssh-copy-id me@gpu-box`) and name it in Settings → General, for example `me@gpu-box`. Jobs in progress are listed in `~/Library/Caches/meeting-transcriber-remote/`, and on the host in `~/meeting-asr/jobs/`.

A cloud client assigned to the accurate pass also rereads each draft whenever a draft is waiting, the same way a GPU host does. The audio then goes to that API. See [Models](models.html).

- When a few pieces of a lecture come back without a text, those sentences keep the draft's words, marked `[unclear]`.
- When the service is overloaded, gets too many requests, or can't be reached, Lectern asks again for one to four minutes.
- When that doesn't help, or the service refuses the key, has no credit left, or does not know the model, the drafts stay. So they do when it doesn't answer for ten pieces in a row or for more than half of a lecture. The log says why.
- A draft also stays when the service hears next to nothing of what the draft did in most of a lecture, where pieces without an answer count as well. The first ten pieces come from all over the lecture, so that a service that hears nothing shows early. It charges for those answers too, so Lectern asks it about that lecture again only after a day, then after two, four, and so on. **Run now** on **Activity** asks at once.
- The next run is at most 30 minutes later. It asks only for what is missing: the answers so far are kept in `~/Library/Caches/meeting-transcriber-cloud/` until the lecture is done, or until no cloud client does the accurate pass any more. Lectures take turns, so one the client can't do does not hold up the others.

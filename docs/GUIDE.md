# Lectern: the full guide

The [README](../README.md) is the short version. This is everything: how each part works, every
setting, and the measurements behind the defaults.

Record on your MacBook, from the menu bar or the terminal, or drop in an audio
file. The same Mac transcribes it with speaker labels whenever it's awake.
Recording, transcription and speaker labelling all run on the Mac, and the audio
never leaves your own iCloud, unless you set `ACCURATE_HOST`: then the accurate pass
runs on a GPU machine of yours, and the audio goes there over SSH.

Two optional steps call out, and both are off unless you turn them on: sorting a
recording into its class with Claude Haiku (`CLASSIFIER=haiku`: about 1,000 words of
the transcript go to Claude through the Claude Code CLI, `claude -p`, and only for
recordings whose folder and file name don't already name a class), and study notes
(`NOTES=1`: the transcript's text goes to Claude). With the defaults, sorting uses
the timetable and word lists alone and nothing leaves the Mac.

```
MacBook ──record──▶ iCloud Drive/Meetings/Inbox
                                          │  (launchd notices new files, or checks every 10 min)
                                          ▼
                    Mac: Parakeet TDT (speech→text, word timestamps)
                           + pyannote community-1 or Nemotron 3 (who spoke when)
                                          │
                                          ▼
                    iCloud Drive/Meetings/Transcripts/<name>.md  (+ .srt, .json)
```

Models run on the Apple Neural Engine through [FluidAudio](https://github.com/FluidInference/FluidAudio).
They download automatically the first time. No Hugging Face token needed.

**Mac only, for now.** Lectern is built around one MacBook that records and transcribes.
iPhone and iPad aren't supported at the moment. Some pieces from an earlier iPhone/iPad
setup are still in the repo (the `importer` part, an iPad reminder file); they are described
under [Not supported for now](#not-supported-for-now-iphone-and-ipad) and may be removed.

## Install (once, on the Mac)

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

The base install, always done:
- builds the FluidAudio CLI
- creates `iCloud Drive/Meetings/{Inbox,Transcripts,Processed,Vocab}`
- loads a launchd agent, `com.$USER.meeting-transcriber`, run by Homebrew's
  version-pinned Python (`/opt/homebrew/opt/python@3.14/bin/python3.14`, or 3.13/3.12),
  never the `python3` on PATH: a brew upgrade on 2026-10-13 left
  `/opt/homebrew/bin/python3` unlinked and launchd could not start the agent for a
  week (`launchctl list` showed exit 78). If that ever happens again, re-run
  `./install.sh`.

Then it asks about each optional part (Enter keeps what you have now; on a new install
everything is off). `./install.sh --help` lists the options.

| Part | Installs | Section |
|---|---|---|
| `accurate` | the nightly agent `com.$USER.meeting-transcriber.nightly` and the mlx-audio venv in `vendor/venv` | [Fast draft now, accurate version overnight](#fast-draft-now-accurate-version-overnight) |
| `gpu` | the same agent with `ACCURATE_HOST` set (asks for the SSH login); no venv on the Mac | [On a GPU machine instead](#on-a-gpu-machine-instead-accurate_host) |
| `watchdog` | `com.$USER.meeting-transcriber.watchdog` | [If something stops](#if-something-stops-the-watchdog) |
| `recorder` | `~/Applications/MeetingRecorder.app`, started at login | [Mac: menu bar button](#mac-menu-bar-button-lectern-built-as-meetingrecorderapp) |
| `importer` | not supported for now: `~/Applications/VoiceMemoImporter.app` and its two agents | [Not supported for now](#not-supported-for-now-iphone-and-ipad) |
| `sorting` | `CLASSIFIER=haiku` in the agents | [Haiku](#haiku-classifierhaiku-opt-in) |
| `notes` | `NOTES=1` in the agents (offered only with an accurate pass) | [What you get](#what-you-get) |

```sh
./install.sh                      # ask about each part
./install.sh --minimal            # the base only, no questions (installed parts are kept)
./install.sh --with accurate,watchdog,recorder
./install.sh --remove watchdog    # take a part out; recordings and transcripts are not touched
./install.sh --status             # what is installed
./install.sh --rebuild            # also rebuild the apps (macOS asks for mic/Full Disk Access again)
./install.sh --upgrade            # upgrade the accurate pass's Python packages
```

Re-running keeps every part and setting you have. Installed apps are not rebuilt unless you
pass `--rebuild`: a rebuild changes their signature, so macOS asks for the microphone again and
the importer loses Full Disk Access. Without the accurate pass, the fast drafts are the final
transcripts and the watchdog doesn't count them as late.

The log is in `~/Library/Logs/meeting-transcriber.log`. No `processing` lines while
recordings sit in `Meetings/Inbox` means the agent isn't starting: check
`launchctl list | grep meeting-transcriber`.

### If something stops: the watchdog

`watchdog.sh` runs every 30 minutes and posts a "Lectern needs a look"
notification when:
- an agent of the pipeline (`meeting-transcriber`, `.nightly`, `voicememo-import`,
  `voicememo-sync`) isn't loaded or its last run failed. Exit 78 means launchd could not
  start the program at all, as in the 2026-10-13 outage;
- the fast pass hasn't finished a run for an hour (`STALE_MINUTES`) while the Mac has been
  awake;
- a recording has sat in `Meetings/Inbox` for over 2 hours (`STUCK_MINUTES`);
- a lecture (2 minutes or longer) is still a fast draft after 3 days (`DRAFT_DAYS`): leave
  the Mac open and plugged in overnight, or run the accurate pass by hand (below).

A problem has to turn up on two checks in a row before it notifies, so the first check
after a wake doesn't fire before the transcriber has caught up. After that it repeats at
most every 6 hours (`REPEAT_HOURS`), drafts once a day. Every finding is also a
`watchdog:` line in the log.

The watchdog uses only zsh and system tools, so it keeps running when Homebrew's Python
breaks. macOS doesn't let zsh under launchd into iCloud Drive (`Operation not permitted`),
so the transcriber writes what's in the Inbox and which transcripts are drafts to
`~/Library/Caches/meeting-transcriber.status` after every run, and the watchdog reads that.
The file going stale is itself a warning.

- `./watchdog.sh --dry-run` prints what is wrong right now, without notifying.
- `./watchdog.sh --install` (re)loads only the watchdog, without re-running `install.sh`.

If the log shows `Operation not permitted` on the iCloud folder, open System
Settings → Privacy & Security → Full Disk Access and add the agent's Python
(`/opt/homebrew/opt/python@3.14/Frameworks/Python.framework/Versions/3.14/bin/python3.14`
if the symlink isn't accepted).

## Recording

**Tip for better speaker labels:** put the headcount in the name, e.g.
`Game night (5 people)`. The transcriber reads `N people`, `N speakers` or `Np`.

### Mac: menu bar button (Lectern, built as MeetingRecorder.app)

The app icon (a lectern with a waveform on its front) is `app/icon/lectern.svg`;
`app/icon/make_icon.sh` renders it to the committed `Lectern.icns` after an edit.

A mic icon in the menu bar. Click it → **Record…** (name the meeting, e.g.
`Design review (3 people)`) or **Record for class ▸** (one click, named after the
class). While recording, the icon turns into a red dot with the elapsed time.
Click → **Stop & save** and the file lands in `Inbox/`, where the transcriber
picks it up within minutes. The menu also opens the Transcripts/Inbox folders and
the log, and can start the accurate pass by hand (with a GPU host set, that starts
the nightly agent, which knows the host).

**Status…** (⌘,) opens a window with:
- **Health:** "All good", or the problems `watchdog.sh --dry-run` finds (the same check
  that notifies).
- **Pipeline:** the recording in progress, what waits in the Inbox, drafts waiting for
  the accurate pass, where that pass runs and how many jobs are out, when the transcriber
  last ran, and the next class with when it will ask.
- **Recent lectures:** the newest six with their audio rating. Click the class for the
  transcript, or **Notes** for the notes.
- **Settings:** whether this Mac asks to record when a class starts, and how long after
  the start it asks (10 minutes by default).

The menu has no status line. A message that needs seeing, such as unsaved recordings, no
microphone access, a failed save or a recording cut short by the lid, appears as a ⚠ item
that opens the window.

```sh
app/build.sh              # build, install to ~/Applications, launch
app/build.sh --login      # same, and start it at every login
app/build.sh --when-idle  # same, but wait for a recording in progress to finish first
app/build.sh --build-only # compile and sign only
```

Installing quits the running app, which would end a recording in progress, so
`build.sh` refuses to install while one is running unless given `--when-idle`.
While recording, the menu bar shows a red dot and the elapsed time in red (the
colour is baked into the symbol; a tinted template image came out black on the
dark menu bar).

The first Record after each rebuild asks for microphone permission. The Mac
won't idle-sleep while recording. It records the mic only; for a Zoom/Discord
call you're in, use Craig (Discord) or a system-audio app like Meetily instead.

**Closing the lid ends the recording.** A MacBook disconnects its built-in mic
in hardware when the lid closes, so anything recorded after that would be
digital silence. The app checks the lid once a second while recording
(`AppleClamshellState`) and, when it closes, stops and saves to the Inbox
exactly as Stop & save would. Two further guards:
- if the Mac goes to sleep for any other reason, the recording is stopped and
  saved first;
- after 10 s of dead-silent input with the lid open (muted or wrong input
  device) the app plays an alert sound and the menu bar shows `⚠ no audio`.

So keep the lid open for the whole class. There is no way to record with the laptop shut.

Self-tests (not run by `app/build.sh`; run them after changing the app):
- `MeetingRecorder --selftest <folder>` records 3 s into that folder and quits:
  record → stop → save works and the menu thread stays free (the first version
  froze its own menu while recording).
- `MeetingRecorder --selftest-lid <folder>` simulates a lid close 2 s in; the
  status file must say `stopped because the lid was closed`.

#### Recovering an unsaved recording

In-progress audio lives in `~/Library/Application Support/MeetingRecorder/`
until Stop moves it to the Inbox. If the app is killed mid-recording, that
`.m4a` has all the audio but no index ("moov atom not found"). To rebuild it:

```sh
brew install faad2
cc -O2 -I/opt/homebrew/include -L/opt/homebrew/lib -o tools/recover_aac tools/recover_aac.c -lfaad
tools/recover_aac broken.m4a 61440 out.aac     # 61440 = where the audio starts
ffmpeg -i out.aac -c copy fixed.m4a
```

It walks the raw AAC frames with a decoder and should report `errors 0` and an
end position equal to the file size.

### Mac: terminal

```sh
./record-meeting "Game night (5 people)"     # Ctrl-C to stop
./record-meeting --list                      # pick another mic with MIC=<n>
```

Or save a QuickTime or Voice Memos recording into the Inbox folder. Any
common audio or video format works: m4a, mp3, wav, mp4, mov, and so on.

### Discord calls

Record with the [Craig bot](https://craig.chat). It gives one track per
person, and you can drop the mixed file into the Inbox.

### Record reminder

Ten minutes after a lecture is due to start (10 past the hour), your Mac asks
whether to record it. Tutorials count only for classes that ask for them;
labs, office hours and the like are left out.

- **Schedule: your calendar.** At launch and every 6 hours, Lectern reads the next
  14 days of the calendars in the macOS Calendar app (iCloud, Google, Exchange:
  whatever you've added there; it asks for access once), so a class you move or
  cancel is followed. An event counts when its title is a vocab class's `@match:`
  name, like `Calc` or `MATH101` (a lecture; `Calc Lecture` too), or that plus
  `Tut`/`Tutorial` (a tutorial, kept only when the class's vocab file has
  `@remind: lectures, tutorials`). `Calc Lab`, `Physics Practical`,
  `Calc Office hours`, all-day and cancelled events don't. The recording is named
  after that vocab class (Calc → Calculus). The last schedule is cached in
  `~/Library/Application Support/MeetingRecorder/classes.json`; if the calendar
  can't be read, the cache stays.
  - Alternatives: if `~/.config/google-calendar-mcp/` holds a
    [Google Calendar MCP](https://github.com/nspady/google-calendar-mcp) sign-in
    (`GOOGLE_CALENDAR_MCP_DIR`), Lectern reads your primary Google Calendar through
    Google's API instead. `CANVAS_MCP_URL` can name an MCP server with a
    `class_schedule` tool, used only when there's no schedule at all yet.
- **Mac.** From 10 to 17 minutes after a class's calendar start (the 10 is a
  setting in the **Status…** window, which can also turn this off), if you've used the Mac
  in the last 2 minutes, the lid is open, the screen is unlocked and nothing is
  recording, a banner in the top-right corner asks "Record the MATH101
  lecture?". **Record** starts recording under the class's name; **Not
  now**, or ignoring it, skips. It makes no sound, doesn't take the keyboard
  from your notes, and closes by itself at the end of the window or when a
  recording starts. Each class is asked about once. (It's the app's own banner,
  not a system notification: macOS refuses notifications to this ad-hoc signed
  app: "Notifications are not allowed for this application".)
- The app also writes `Meetings/record-reminder.json` to iCloud Drive (every
  minute of every reminder window → the class). It was read by an iPad
  automation that isn't supported for now
  ([iPad record reminder](#ipad-record-reminder)).
- Log lines start with `record-reminder:` in `~/Library/Logs/meeting-transcriber.log`.
- Tests: `app/build.sh --build-only && app/selftest.sh` (schedule parsing on
  `app/testdata/`, the iPad table, December → January, the reminder's decisions
  with a stand-in, the real banner opening and closing, the settings, and the
  status window on a made-up pipeline).
  `--selftest-status <folder>` draws that window with the real data, with no mic,
  to `<folder>/status.png`.
  `open -a MeetingRecorder --args --test-reminder` shows a sample banner for
  20 s; its Record button only writes a log line.

## What you get

`Transcripts/<name>.md` has:
- a header listing each speaker, their talk time and the first thing they said,
  so you can tell who "Speaker 2" is
- the conversation, laid out like this:

```
**Speaker 1** [00:00]: Okay so are we doing the camping trip next weekend or not?
**Speaker 2** [00:05]: I think we should, but the weather forecast looks pretty rough…
```

**Names.** Course recordings are named like
`2026-10-19 15.28 Physics – Rotational kinematics and rolling.md`:
- the date and time first, since the timetable goes by that prefix;
- then the class (the vocab file's name);
- then Lecture, Tutorial or Practical, where the recording's own name said so (Otter's
  `LEC0101`, "Calc Tut");
- then the topic, a 2–6-word title from the notes pass.

Some parts of a recording's own name are dropped and some kept:
- **Dropped:** generic titles, meaning Voice Memos' place name ("University of
  Somewhere - Main Campus 27"), "New Recording 5", and the class's own names ("Calc").
- **Kept:** a real title you gave a recording, and then no topic is added. A name that has a
  topic keeps it, so rewriting the notes won't rename the lecture again, and a topic you set
  by hand stays.
- **Unchanged:** other recordings, like a conference or unsorted ones.

A rename moves the transcript's whole family of files and its course-folder copies. It also
updates `notices.json`, the reference clips, a job waiting on the GPU host and links from
alternates. Old → new names are logged in `Meetings/renames.json`.
`./transcribe_meetings.py --rename-all [--dry-run]` renames existing transcripts. Longest
recordings go first, so where two land on one name the lecture keeps the plain one and a
scrap gets ` (2)`.

After the accurate pass, two more things change in course recordings:
- **Speaker labels.** When one voice has at least 60% of the talking time (true of every
  lecture so far), it is labelled **Instructor**, and the others **Student 1, 2, …** in the
  order they first speak. Other recordings keep `Speaker N`.
- **An audio-quality line** in the header: `good`, `fair` or `poor`, with the words per
  minute and how many turns the accurate model failed on. Clear lectures run 100–190 words a
  minute; very noisy ones come out near 70. *Poor* (under 85 words a minute, or more than 12%
  of turns failed) also sends a notification, because an instructor recording of that
  lecture, if there is one, will be more accurate.

- **Slide markers.** `slides.py` matches the lecture, two minutes at a time, against every page
  of the course's PDFs in `Slides/`, `Resources/` and `Other/` (syllabi, schedules and other
  admin files are skipped). Wherever the lecture moves on to another page, it puts a line
  like `▸ Slides: class17preclass.pdf p. 9 · Rotational Kinematics` above that turn.
  - Words that every lecture of the class uses ("notes", "example") don't count, and a
    lecture needs two strong matches before it gets any markers. So a lecture whose slides
    aren't in its course folder gets none, rather than wrong ones.
  - It needs `pdftotext` (Homebrew `poppler`); the extracted text is cached in
    `~/Library/Caches/meeting-transcriber-slides/`.
  - `SLIDE_TERMS=1` also gives the accurate model the matched pages' distinctive words as
    hotwords. It's off until the reference clips show whether it helps.

- **Study notes**, `<name>.notes.md`, copied to the course folder next to the transcript.
  Off unless `NOTES=1`. `notes.py` asks Claude (`claude -p`, Sonnet, your claude.ai login) to turn the transcript into
  notes, using only what it says, with words that were probably misheard marked (?):
  - a summary; key terms with the definitions given in class; formulas in LaTeX;
  - **logistics** (deadlines, tests, labs, what to prepare, room or time changes), each with
    the words used and when they were said;
  - questions students asked and the answers; Anki cloze cards (`{{c1::…}}`).

  The notes pass runs after the accurate pass, at most 4 lectures per run
  (`NOTES_PER_RUN`), so a big `--redo-all` doesn't use up the plan's limits.
  - Logistics also go into `Meetings/notices.json`. Those from lectures of the last 7 days
    send a notification.
  - `./transcribe_meetings.py --notes [--limit N]` writes notes by hand; `NOTES=0` turns them off.
  - Only the transcript's text goes to Claude, never the audio. A 50-minute lecture takes
    about 25 s.

- **Two recordings of one lecture** (the menu bar app and a file you dropped in, say) are
  recognised after the accurate pass: same class, at least 10 minutes each, similar
  lengths, overlapping by at least half the shorter one.
  - The clearer one (more words a minute, then fewer failed turns) stays in the course folder.
  - The other is marked an alternate: `alternate_of` in its JSON, a line in its header, and
    no notes. Its copy leaves the course folder, but it stays in iCloud `Transcripts/`.
  - Piecing together the better stretches of each is left until there are real pairs to
    tune it on.

To rename speakers, find/replace `Speaker 2` → `Alex`. You also get `.srt`
(subtitles) and `.json`.

After processing, originals move to `Processed/`. Files that fail move to
`Failed/`, and you get a macOS notification either way.

## Fast draft now, accurate version overnight

Every recording is transcribed twice:

1. **Fast draft (minutes).** Parakeet runs on the Neural Engine in about 80 s per
   hour-long lecture. The header says "Fast draft".
2. **Accurate pass (overnight, plugged in).** A second launchd job,
   `com.$USER.meeting-transcriber.nightly`, checks every 30 minutes. Between
   01:00 and 07:00, while on AC power, it re-transcribes every draft with
   **Qwen3-ASR 1.7B** (mlx-audio, `vendor/venv`), about 5–6 minutes per
   lecture. It works in this order:
   - takes the fast draft's turns (who spoke when), plus any speech pyannote hears that the
     draft has no words for;
   - transcribes them in pieces of at most 30 s, cut at the quietest moment;
   - passes the class vocab as hotwords, then applies the aliases;
   - checks each turn against the draft. When the model loops ("wait wait wait …") or
     returns far fewer or far more words than the draft for the same stretch, it redoes the
     turn in 15 s pieces. If that fails too, it keeps the draft's text for that turn, marked
     `[unclear]` (that stretch was hard to hear), and the header says how many turns did;
   - keeps the draft as `<name>.fast.md` / `.fast.json` / `.fast.srt`.

   Before 2026-10-21 it transcribed only what pyannote called speech, which on some lectures
   was 6–45% of the audio, and it let the model's loops through. 19 of the first 62 accurate
   transcripts came out worse than their drafts. `./transcribe_meetings.py
   --redo-damaged` turns those back into drafts, so the accurate pass redoes them, and moves
   the bad versions to `Meetings/Replaced/`. `--dry-run` lists them first.

   Each accurate transcript records the version of the pass that made it (`pipeline` in the
   JSON). When the pass improves, `./transcribe_meetings.py --redo-all` turns every transcript
   from an older version back into a draft, so all of them get the improvement, and keeps the
   old versions in `Meetings/Replaced/v<N>/`. On a GPU host that costs about 80 s per lecture.

   It stops at 07:00, or when you unplug, and picks up where it left off the
   next night.

The Mac has to be awake for the accurate pass. To wake it every night, run once:
`sudo pmset repeat wakeorpoweron MTWRFSU 01:30:00`. One night awake and plugged in
clears more than a week of lectures. If drafts are still waiting after 3 days, the watchdog
says so.

To run it right now, regardless of time or power:
`./transcribe_meetings.py --nightly --force [--limit N]`

### On a GPU machine instead (`ACCURATE_HOST`)

Set `ACCURATE_HOST` to an SSH login on a Linux machine with an NVIDIA GPU, for example
`me@gpu-box`. The accurate pass then runs there
whenever a draft is waiting, not only at night:

- **The Mac hands off, then can sleep.** Each run of the nightly agent first collects
  finished jobs. Then it sends every draft that has no job yet: the original recording, the
  segment list, the worker and a small runner script. That takes about 25 s per lecture.
  The fast pass starts the agent as soon as it has made a draft, and a run keeps collecting
  (and sending new drafts) every 30 s for up to 10 minutes (`ACCURATE_WAIT_MINUTES`). So a
  lecture's accurate version usually arrives a few minutes after the recording, and the
  30-minute schedule is only the fallback.
- **The host runs the jobs one at a time** (`flock`), using Qwen3-ASR 1.7B at full
  precision (bf16, the `qwen-asr` package) instead of the Mac's 8-bit MLX build. On an RTX
  3090 a 49-minute lecture takes about 100 s, against 7–20 minutes on the Mac.
- **Large GPU jobs go first.** A job doesn't start while any other process on the host holds
  1 GiB or more of GPU memory; it checks once a minute. A job already running isn't
  interrupted if a large job starts after it.
- **Failures and outages.** A failed job is tried again after 24 hours, and a job with no
  result after 6 hours is sent again, unless it is still queued or waiting on the host.
  While the host is unreachable, drafts wait. That's one
  log line per outage, and the watchdog speaks up after 3 days.
- **The audio leaves the Mac** for that machine, over SSH (a VPN such as Tailscale keeps it off the open internet).

One-time setup on the GPU machine. It needs `ffmpeg`, `flock` and `setsid` (most
Linux distributions have them):
```sh
curl -LsSf https://astral.sh/uv/install.sh | sh
uv venv --python 3.12 ~/meeting-asr/venv
uv pip install --python ~/meeting-asr/venv/bin/python qwen-asr soundfile numpy
~/meeting-asr/venv/bin/python -c "from huggingface_hub import snapshot_download; snapshot_download('Qwen/Qwen3-ASR-1.7B')"
```
Then authorize the Mac's key on it (`ssh-copy-id me@gpu-box`) and choose the `gpu` part:
```sh
ACCURATE_HOST=me@gpu-box ./install.sh --with gpu
```
(Without `ACCURATE_HOST`, the installer asks for the login.) It replaces the accurate pass on
this Mac if you had that; `./install.sh --with accurate` switches back.
Jobs in progress are listed in `~/Library/Caches/meeting-transcriber-remote/`, and on the
host in `~/meeting-asr/jobs/`.

In a test on a design-course excerpt, Qwen3-ASR fixed errors like
"design conditions" → "design decisions", "vector research" → "secondary research"
and "getting more fake news" → "that they were fake news". The Granite and
Cohere MLX versions available in Sept 2026 produced empty or garbled output.

## Measuring accuracy

Change the model or the pass only when it measurably helps. The tools are in `bench/`; the
scoring runs in the bench venv on the GPU host (`~/meeting-asr/bench-venv`: `datasets`,
`soundfile`, `jiwer`, `whisper-normalizer`).

- **Public sets with human transcripts.** `bench/prep_sets.py ted_long ami_sdm` saves:
  - the 11 TED-LIUM 3 test talks whole (148 min, lecture-like);
  - 250 random AMI meeting clips from a single distant microphone (20 min, like a laptop at
    the back of a hall).
- **Your own lectures.** Six 3-minute reference clips live in `iCloud Drive/Meetings/Reference/`,
  from clear to very noisy audio. Each `.md` holds the current transcript of its clip:
  - fix it by ear and set `status: done`;
  - `bench/reference.py` then writes `Reference/audio16k/refs.jsonl`, plus what the
    pipeline and the draft said over the same turns.
- **Run and score.**
  - `bench/run.py <mlx|cuda> <worker dir> <set dir> <out.jsonl>` transcribes a set with the
    worker's model class.
  - `bench/score.py <set dir> <hyp.jsonl>...` prints each system's WER, and how the second
    and later systems differ from the first (95% paired bootstrap).

Results on 2026-10-21, Qwen3-ASR 1.7B with no hotwords:

| Set | Mac (MLX 8-bit) | GPU host (CUDA bf16) |
|---|---|---|
| TED-LIUM long-form | 2.06% | 2.04% |
| AMI single distant mic | 19.86% | 19.48% |

Both backends are the same model: the GPU host's gain is speed, not accuracy. On the
lectures themselves the two disagree on 10% (clear) to 57% (very noisy) of the words: those
recordings are much harder than these sets.

Other models on the same sets (RTX 3090, 2026-10-22):

| Model | TED | AMI distant mic | Notes |
|---|---|---|---|
| Qwen3-ASR 1.7B (in use) | 2.04% | 19.48% | |
| IBM Granite Speech 5.0 2B | 3.17% | 14.13% | AMI is in its training data, so that number flatters it; on TED it drops small words ("the", "and") |
| IBM Granite Speech 4.1 2B | 3.23% | 14.42% | the same pattern |
| NVIDIA Canary-Qwen 2.5B | 2.45% | 22.01% | |
| Microsoft VibeVoice-ASR | 1.97% (whole talk) | 42.68% | invents words on short clips |
| Mistral Voxtral Small 24B, 4-bit | 2.95% | 25.12% | bigger is not better |

A three-model majority vote never beat the best single model on either set, so the pipeline
doesn't vote. Granite 5.0 is the only candidate left, and only the corrected lecture clips
can say whether it helps on real lectures.

## Settings

Pass these as environment variables to `install.sh`, e.g. `DIARIZER=nemotron ./install.sh --minimal`.
`CLASSIFIER` and `NOTES` are set by the `sorting` and `notes` parts, and `ACCURATE_HOST` by `gpu`.
Re-running the installer keeps the values the agents already have:

| Variable | Default | Meaning |
|---|---|---|
| `DIARIZER` | `pyannote` | `pyannote` = community-1: any number of speakers, uses the headcount hint. `nemotron` = NVIDIA Nemotron 3: at most 8 speakers, ignores the hint |
| `ASR_MODEL` | `v2` | Parakeet `v2` (English only, most accurate) or `v3` (25 European languages) |
| `MEETINGS_DIR` | iCloud Drive/Meetings | Any synced folder, e.g. Dropbox, Google Drive or Syncthing (use this for Android) |
| `SETTLE_SECONDS` | `60` | A file must be unchanged this long before it's processed (still being written or synced). The job waits this out in the same run rather than leaving the file for the 10-minute fallback |
| `ONLY_ON_AC` | `0` | `1` = only process while plugged in |
| `VOCAB_MIN_SIM` | `0.85` | How closely a heard word must match a vocab term before it's swapped |
| `NIGHT_START` / `NIGHT_END` | `1` / `7` | Hours when the accurate pass may run |
| `CLASSIFIER` | `rules` | `rules` = timetable and word lists only, nothing leaves the Mac; `haiku` = ask Claude Haiku via `claude -p`, falling back to the rules |
| `CLASSIFIER_MIN_CONFIDENCE` | `0.7` | Below this, Haiku's answer counts as "don't know" and the file stays unsorted |
| `CLASSIFIER_TIMEOUT` | `90` | Seconds to wait for Haiku before using the rules |
| `CLASSIFIER_MODEL` / `CLAUDE_BIN` | `haiku` / auto | Model alias for `claude -p`, and where the `claude` binary is (default `~/.local/bin/claude`) |
| `CLASSIFY_MARGIN` | `2.0` | (Rules) How clearly the best class must beat the runner-up before a file is auto-sorted by content |
| `CLASSIFY_MIN_SCORE` | `0.8` | The least a class must score at all before a file is auto-sorted into it |
| `CLASSIFY_BREADTH` | `10` | Different class terms that must be heard for a full score |
| `TIMETABLE_WINDOW` / `TIMETABLE_MIN` | `25` / `2` | Minutes either side of a start time that count as the same weekly slot / earlier recordings needed in it |
| `ACCURATE_MODEL` | `mlx-community/Qwen3-ASR-1.7B-8bit` | MLX model for the accurate pass (on a GPU host: `Qwen/Qwen3-ASR-1.7B`) |
| `ACCURATE_HOST` | (empty) | SSH login on a machine with an NVIDIA GPU to run the accurate pass on, whenever a draft waits. Empty = this Mac, overnight |
| `ACCURATE_REMOTE_DIR` | `meeting-asr` | On that host, the folder under `$HOME` holding `venv/` and `jobs/` |
| `ACCURATE_WAIT_MINUTES` | `10` | How long one run keeps collecting the jobs it sent before it hands back to the 30-minute schedule |
| `SLIDE_TERMS` | `0` | `1` = add the matched slides' distinctive words to the accurate model's hotwords |
| `NOTES` / `NOTES_MODEL` / `NOTES_PER_RUN` | `0` / `sonnet` / `4` | Study notes after the accurate pass: on/off, the `claude -p` model, how many lectures per run |
| `STUCK_MINUTES` | `120` | (Watchdog) How long a recording may sit in the Inbox |
| `STALE_MINUTES` | `60` | (Watchdog) How long the Mac may be awake without the fast pass finishing a run |
| `DRAFT_DAYS` | `3` | (Watchdog) Days a lecture may stay a fast draft |
| `REPEAT_HOURS` | `6` | (Watchdog) Hours between repeat notifications for the same problem (drafts: 24) |

To transcribe a file by hand, without moving it anywhere:
`./transcribe_meetings.py ~/Downloads/call.m4a`

## Uninstall

```sh
for l in com.$USER.meeting-transcriber com.$USER.meeting-transcriber.nightly com.$USER.meeting-transcriber.watchdog com.$USER.voicememo-import com.$USER.voicememo-sync; do
  launchctl bootout gui/$(id -u)/$l; rm ~/Library/LaunchAgents/$l.plist
done
```

## Classes and custom vocabulary

A class is simply a word list at `iCloud Drive/Meetings/Vocab/<Class>.txt`: the file name is the
class's name, used for its `Transcripts/` and `Processed/` folders, the recorder's menu and
transcript names. Start from the examples in [`examples/vocab/`](../examples/vocab/) (copy one,
rename it, edit its `@` lines). There is also an optional
`Vocab/_common.txt`, which applies to every recording.

| Line | Meaning |
|---|---|
| `@match: Calc, MATH101` | Other names in file names and calendar events that mean this class |
| `@about: …` | One line on the course, used when telling classes apart |
| `@folder: ~/School/MATH101/Lectures` | Where copies of its transcripts go (optional) |
| `@remind: lectures, tutorials` | Which calendar events get a record reminder (default: lectures) |
| `@noclass` | Vocabulary for a folder that isn't a class (see below) |

```
Toulmin: Toolman, Tolman        # term, then misheard versions that are always replaced
steelmanning: seal manning
Perry scheme: Perry screen
civility                        # term alone = boost recognition only
```

A recording belongs to a class if either of these holds:
1. it's dropped into `Inbox/<Class>/`;
2. its file name contains the class name or an `@match` name (`Calc_otter_ai.mp3`, `MATH101 week 3.m4a`).

Otherwise the class is worked out after the fast pass, by Claude Haiku when it
can be reached and by the rules below when it can't.

#### Haiku (`CLASSIFIER=haiku`, opt-in)

`claude -p --model haiku` is given each class's `@about:` description and first
25 terms, the recording's start time and length, the weekly-slot history as a
hint, and three 350-word excerpts (near the start, the middle, late on). It
answers with one class or `none`, a confidence, and a one-sentence reason, which
goes in the log:

```
class: unsorted (haiku: not a course session (0.95): an Edge Impulse campus ambassador workshop, explicitly not a course …)
class: Design (haiku 0.95: the lecturer discusses the Toulmin model and dignity safety …)
```

The answer is used unless:
- its confidence is under 0.7 (`CLASSIFIER_MIN_CONFIDENCE`): unsorted;
- the weekly slot has history and none of it is for the class Haiku chose:
  unsorted. Haiku is never allowed to file against the timetable, because
  courses overlap and a confident answer can still be the wrong course (a
  structures lecture on dynamics was called Physics at 0.85).

It runs on the claude.ai login that Claude Code uses; any `ANTHROPIC_API_KEY`
in the environment is removed for the call, so it can't bill per token. The
call has no tools and a fixed answer schema, and the transcript is passed as
data. If `claude` is missing, logged out, offline, throttled or slower than 90
seconds (`CLASSIFIER_TIMEOUT`), the log says `haiku unavailable (…); using the
rules` and the rules decide instead. Expect about 10 seconds per recording.

Measured 2026-10-05 on one student's 45 course sessions and 6 non-course recordings (a club
meeting and five conference talks), each treated as if new, with titles hidden
and same-day recordings left out of the hint:

| | Right | Unsorted | Wrong | Non-course kept out |
|---|---|---|---|---|
| Haiku with the timetable hint | 44 of 45 | 1 | 0 | 6 of 6 |
| Haiku on content alone | 43 of 45 | 2 | 0 | 6 of 6 |
| The rules alone | 37 of 42 | 5 | 0 | 6 of 6 |

Haiku's answers vary a little between runs: an earlier prompt, before it was
told that courses overlap, got 42 of 44 with one wrong. A burst of 100 calls in
seven minutes was followed by one call timing out, which is the throttling case
the fallback exists for; normal use is a handful of calls a day.

To re-check after changing the prompt or the class descriptions, classify the
existing transcripts again and compare with the folders they are in.

#### The rules (`CLASSIFIER=rules`, the default)

3. **it started in a weekly slot that has always been one class.** The start time
   comes from the file name (`2026-10-02 14.11 …`, which the menu bar recorder
   produces). If at least 2 earlier recordings
   (`TIMETABLE_MIN`) began on the same weekday within 25 minutes
   (`TIMETABLE_WINDOW`), and all are in one class, that's the class. Nothing to
   configure: the timetable is read from what's already sorted. Measured on 41
   timed lectures: 22 weekly slots, none shared between courses.
4. **its content matches one class's vocabulary clearly.** After the fast pass, the
   transcript is scored against every `Vocab/<Class>.txt`; the winner must beat the
   runner-up by 2× (`CLASSIFY_MARGIN`) **and** score at least 0.8 itself
   (`CLASSIFY_MIN_SCORE`). The score is vocabulary hits per 1000 words, scaled
   down when fewer than 10 different terms are heard (`CLASSIFY_BREADTH`). Real
   lectures score a median of about 11; without the floor, two AI-conference
   talks with tiny scores were once filed as Programming.

If the timetable and the content each name a different class, the file is left
unsorted. Unsorted files land in `Transcripts/` directly and the log says why
(`class: unsorted (timetable: nothing recorded before on Sat around 10:09; content: …)`).
Pretending each of 42 course lectures was new: 37 sorted correctly, 5 unsorted,
0 wrong.

Why both: word lists go stale as a course moves on (a derivatives lecture scored
too low against a Calculus list written during the limits unit), while the
timetable needs a couple of weeks of history per slot before it can decide. A
recording made at a class's usual time that *isn't* that class (a club meeting
in the same slot) will be filed as the class unless its content clearly says
otherwise; name it or move it if that happens.

So you can just record with any name; only one-off sessions at unusual times with
little course vocabulary (e.g. a 9-minute logistics talk) need a class in the name.

### Copies in your course folders

A class's vocab file can name a destination folder:

```
@folder: ~/School/MATH101/Lectures
```

After the fast pass, the transcript `.md` (and Otter's summary, if any) is
copied there; the nightly accurate pass overwrites that copy when it upgrades
the draft. iCloud `Transcripts/` remains the source of truth, so deleting a copy
in the course folder loses nothing. A class without an `@folder` line stays in iCloud only.
Unsorted recordings aren't copied anywhere.

To (re)copy every existing transcript: `./transcribe_meetings.py --publish-all`. Content matching works better the more
distinctive terms each vocab file has, so avoid generic words ("friction",
"uncertainty") that several classes share.

Its transcript goes to `Transcripts/<Class>/`.

**Only list aliases that would never be a correct word in that class.** For
example, alias "Toolman", never "stability", because aliases are always replaced.

Plain terms (no aliases) are matched by sound. `VOCAB_MIN_SIM` (default 0.85)
controls how strict that is. Lower values catch more but start swapping in
ordinary words: at FluidAudio's own default, "two minutes" became "Toulmin".

To add a class, create `Vocab/<ClassName>.txt`.

### What goes in a word list

Each list holds terms already heard plus, since 2026-10-04, topics still to come,
taken from the course syllabus. The
accurate pass gets up to 120 of them as hints. Rules that the testing behind
those additions produced:

- **Keep terms distinctive to the course.** A term two courses share can't help
  tell them apart: "free body diagram" was in both Physics and Structures until
  it was removed from Physics. "potential energy", "center of mass" and
  "resonance" were left out of Physics for the same reason.
- **Avoid a term that is just a common word in another form.** "kilonewton"
  made the fast pass write "kilonewton" for "kilonewtons", and "method of
  sections" turned "section" into "sections". Both were removed.
- **Prefer names and jargon to everyday words.** The models already know
  "velocity"; they don't know "Jourawski", "Bunyakovsky" or "Bouwmeester".
- Adding terms does not lower a class's sorting score (it counts different terms
  heard, not the share of the list), so listing future topics is safe.

After editing a list by more than a few terms, it is worth comparing a clip
transcribed with the old and new list. On 12 five-minute clips (8,075 words)
the syllabus additions changed one word in the fast pass.

### Things that aren't courses (conferences, clubs)

These stay unsorted in `Transcripts/` by default. To group some, make a folder
and move the files in (move the `.md`, `.json` and `.srt` together); the nightly
pass finds drafts in any subfolder.

Such a folder can have its own vocabulary without becoming a class: create
`Vocab/<same folder name>.txt` with a line `@noclass`. Nothing is ever
auto-sorted into it, the recorder's "Record for class" menu leaves it out, and
its terms and aliases are used when the accurate pass re-transcribes that
folder's recordings.

Once finished with, they can leave the pipeline altogether: move the folder, with its
transcripts, audio and word list, out of `Meetings/` (say to `Meetings/Other/`).

## Importing old recordings (e.g. from Otter)

Drop Otter exports into `iCloud Drive/Meetings/Inbox`: the audio **plus**
its transcript and summary. Any number of lectures at once is fine:

```
Calc_otter_ai.mp3        Calc_transcript.docx        Calc_summary.txt
Calc_otter_ai (1).mp3    Calc_transcript (1).docx    Calc_summary (1).txt
```

For each recording, the transcriber does the following:
- **pairs it with its Otter files** by name (`Calc…` ↔ `Calc…`, `(1)` ↔ `(1)`)
- **names the output by Otter's date**, e.g. `Transcripts/Calculus/2026-09-25 Calculus.md`
- **saves Otter's text next to ours**, as `….otter.txt` and `….otter-summary.txt`, for comparison
- **adds Otter's "SUMMARY KEYWORDS"** for that lecture to the vocabulary for that run
- moves the recording and its Otter files to `Processed/<Class>/`

If the files are already on the Mac, you can skip the iCloud upload with
`./transcribe_meetings.py ~/Downloads/otter/*.mp3`. Transcripts still land in
`Meetings/Transcripts`, and the originals aren't moved.

Speed is about 80 s per 47-minute lecture on an M3, so 10 hours of audio takes
roughly 20 minutes.

## Not supported for now: iPhone and iPad

Lectern is focused on recording with a MacBook, and nothing below is supported or tested at the
moment. It describes code still in the repo from an earlier setup and may be removed. To
transcribe a recording made elsewhere, copy the file into `iCloud Drive/Meetings/Inbox`.

### Voice Memos importer

Record in **Voice Memos** and stop. That's all: the memo syncs to the Mac
through iCloud, and `VoiceMemoImporter.app` copies it into `Inbox/` within
5 minutes of arriving, as `2026-10-01 14.15 <memo title>.m4a`. Voice Memos keeps
recording with the screen locked, which the Shortcuts "Record Audio" action is
reported not to do.

One-time setup:
1. On each device, and on the Mac: Settings → *your name* → iCloud → **Voice Memos** on.
2. On the Mac: `./install.sh --with importer`, then System Settings → Privacy & Security →
   **Full Disk Access** → `+` → `~/Applications/VoiceMemoImporter.app`. macOS
   protects the Voice Memos folder; this grants access to that one small tool
   rather than to Python. Repeat the grant after any rebuild of the importer.

Details:
- **Voice Memos stays open on the Mac, hidden.** This Mac only downloads memos
  from iCloud while the Voice Memos app is running (measured: nothing arrived
  for 20 minutes until it was opened; nudging `voicememod` alone did nothing).
  `importer/build.sh` installs a second job, `com.$USER.voicememo-sync`, that
  starts the app hidden every 5 minutes if it isn't running. You'll see its
  Dock icon; quitting it is harmless, it comes back.
- Only memos recorded **after the first run** are imported, so your existing
  memos stay private. For older ones: `VoiceMemoImporter --since 2026-09-01`.
  `--dry-run` shows what would be imported.
- Renaming a memo to include the course (`Calc`, `Physics`…) or a headcount is
  optional; the class is detected from content. An untitled memo is imported as
  `… Voice Memo.m4a` (Voice Memos labels those with a raw timestamp, which is
  ignored).
- A memo with no speech in it ends up in `Meetings/Failed/` ("no speech
  recognised"), with a notification.
- A memo is left alone until it has been unchanged for 2 minutes, so nothing is
  imported mid-recording or mid-sync.
- Every memo is imported, class or not. Non-class memos just end up unsorted in
  `Transcripts/`; delete what you don't want.
- Log lines start with `voicememo-import:` in `~/Library/Logs/meeting-transcriber.log`.

Without the importer: open the memo → Share → **Save to Files** →
`iCloud Drive/Meetings/Inbox`.

### iPad record reminder

The Mac app writes `Meetings/record-reminder.json` to iCloud Drive: every minute of every
reminder window → the class, e.g. `"2026-10-22 14:10": "MATH101 lecture, Hall 1130 (Thu Oct 22 14:00)"`.
This Shortcuts automation read it when GoodNotes opened and offered to start a Voice Memos
recording. Setup: Shortcuts → **Automation** → **+** →
**App** → GoodNotes → **Is Opened** → **Run Immediately** → Next → **New
Blank Automation**, then add:

1. **Get File**: iCloud Drive, path `Meetings/record-reminder.json`; turn off
   *Error If Not Found*.
2. **Get Dictionary from Input** (the file).
3. **Format Date**: *Current Date*, custom format `yyyy-MM-dd HH:mm`.
4. **Get Dictionary Value**: get *Value* for *Formatted Date* in *Dictionary*.
5. **If** *Dictionary Value* has any value:
   1. **Get File**: iCloud Drive, path `Shortcuts/record-reminder-asked.txt`;
      turn off *Error If Not Found*.
   2. **If** *File* contains *Dictionary Value* → **Stop This Shortcut**.
      End If.
   3. **Save File**: the text *Dictionary Value* to iCloud Drive,
      `Shortcuts/record-reminder-asked.txt`; *Ask Where to Save* off,
      *Overwrite If File Exists* on. (So you're asked once per class, however
      often you open GoodNotes.)
   4. **Choose from Menu**, prompt "Record the *Dictionary Value*?", items
      **Record** and **Not now**. Under Record: **Record a new voice memo**
      (Voice Memos). Under Not now: nothing.
6. End If.

Keep a Smart Folio-style cover open while recording: closed, it cuts the iPad's mic in hardware.

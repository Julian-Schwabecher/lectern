# The engine on Windows

The same Python as on the Mac. What Windows does differently is in `osdep.py`; its speech engines are transcribe.cpp and sherpa-onnx.
This page is the contract between the app (`Lectern.Core`) and the engine: which commands there are, what they print, and
which files they leave.

`PY` is `%LOCALAPPDATA%\Lectern\runtime\python\python.exe`, `ENGINE` the folder with these Python files.

## Starting it

In the installed app `PY -m transcribe_meetings …`, with `ENGINE` as the working folder, does the same as `PY ENGINE\transcribe_meetings.py …`
below and starts twice as fast: Python then takes the compiled copy that `windows/setup/build.py` puts beside each module. A script it compiles anew
each time. Lectern starts all of them like that.

Always start `PY` with `CreateNoWindow`, and with this environment:

| Variable | Value |
|---|---|
| `PYTHONUTF8` | `1`. Without it the engine starts itself a second time to get UTF-8, which costs a process. |
| `LECTERN_SUPPORT` | the support folder, `%LOCALAPPDATA%\Lectern`. Left out: that one. |
| `MEETINGS_DIR` | the Meetings folder. Left out: what the agents' files say, then `Documents\Lectern`. |
| `LECTERN_AGENT` | `draft` or `nightly`, only from `Lectern.exe --agent …`. It marks an agent's own run: that needs its yes to Claude on disk. |
| everything in the agent's `EnvironmentVariables` | as it stands in the file |

The names in the agents' files, all text: `MEETINGS_DIR`, `TRANSCRIBE_WHEN` (`soon`, `plugged`, `overnight`; draft only), `NIGHT_START`,
`NIGHT_END` (hours; the same hour twice is never; in the draft agent's file they are for `overnight`), `CLASSIFIER` (`rules` or `haiku`), `NOTES` (`0` or `1`), `ACCURATE_HOST`
(`me@gpu-box`, or left out), `ACCURATE_REMOTE_DIR`, `DIARIZER` (`pyannote`). Which models run is not in there but in `models.json` in the
support folder: `{"fast": "<id>", "accurate": "<id>"}`.

`Lectern.Core/AdvancedSettings.cs` has the names that Settings, Advanced can change (`SETTLE_SECONDS`, `CLASSIFY_MARGIN` and so on), with the defaults of
`transcribe_meetings.py`. They and `ACCURATE_…` are only in these files: Lectern writes what was changed there and leaves every other name alone.
`settings.json` has a copy under `agentValues`, for a file that is gone or broken. `STUCK_MINUTES`, `STALE_MINUTES`, `DRAFT_DAYS` and `REPEAT_HOURS` are in
`agents\meeting-transcriber.watchdog.json` and are for the watchdog in the app (`Lectern.Core/Watchdog.cs`), which has the rules of the Mac's `watchdog.sh`.
How the agents' last runs ended is in `Caches\agent-draft.json` and `agent-nightly.json`: `{"ended", "code"}`. When the pass that is at work began is in
`Caches\meeting-transcriber.began` and `meeting-transcriber-nightly.began`, in epoch seconds. Only the run that has the lock writes it.

Standard output and standard error are the log: append both to `Logs\meeting-transcriber.log`. The commands below that print JSON
print nothing else on standard output; their log is on standard error.

**Stopping.** `TerminateProcess` on the process is the way to stop any of these commands. Everything it started ends with it (a job
object), its locks go free, a save it was in the middle of is finished by the next run, and a download goes on where it was. Only the
live draft is asked first, through its stop file.

**Open files.** Open everything in Meetings and every recording with `FileShare.ReadWrite | FileShare.Delete`, and not for longer than
needed. Windows does not let the engine rename or replace a file that is open without that. The engine tries for some seconds; then
the recording waits in the Inbox, or the next run finishes the save. The player is the one that matters: close the file when it stops.

## A pass

| Command | What it does | Exit code |
|---|---|---|
| `PY ENGINE\transcribe_meetings.py` | drafts for all of the Inbox. Every 10 minutes, and at once after a recording or import. A second one that finds the first at work ends with 0. | 0; 1 when it can't work at all (the log says why) |
| `… --nightly` | the accurate pass, inside its hours and on power; with a GPU host or a cloud client at any time | 0, 1 |
| `… --nightly --force` | the same, now (Run now) | 0, 1 |
| `… FILE…` | drafts of these files, wherever they are, whatever the hour | 0 |
| `… --write-index` | `Transcripts\index.json` anew, after a rename, move or deletion | 0 |
| `… --rename OLD.json NEW` | gives a lecture another title: all its files, its course copy and `renames.json`. NEW is the whole new name without an ending. Prints `{"transcript": "<path of the .json>"}` or `{"error": "…"}` | 0, 1 |
| `… --retry NAME…` | takes files with these names from `Failed` back to where they were in the Inbox. Prints `{"moved": […], "failed": [{"name", "why"}]}`. Start a draft pass afterwards. | 0, 1 |

A recording that the app itself puts in the Inbox gets an empty `<recording>.<ext>.ready` file beside it (`Physics.m4a` →
`Physics.m4a.ready`), so it is taken at once. Any other file waits until it has been still for 60 seconds. Write the recording under a name that starts with a
full stop and rename it when it is whole. The other files beside it (`.marks.json`, `.slot.json`, `.capture.json`, …) are the Mac's.

## What a pass tells

All in `Caches\`, each replaced in one step. Names starting with a full stop are half-written files: leave them.

| File | Contents |
|---|---|
| `meeting-transcriber.job` (draft), `meeting-transcriber-nightly.job` (accurate) | the lecture at hand: `{"kind": "draft"\|"accurate", "name", "started": epoch seconds, "stage", "stages": […], "detail"?}`. Stages: `preparing`, `transcribing`, `sorting`, `naming`, `labeling`, `slides`, `rereading`, `checking`, `writing`. `detail` is short text such as `42%`. Not there: nothing is being done. A run that was killed leaves it: it counts only while the pass runs. |
| `meeting-transcriber.ready` | the last draft or import that finished: `{"kind", "name", "finished", "title", "transcript"}`, or with `"failed": "<why>"` |
| `meeting-transcriber.status` | text, a line each: `blocked <sentence>` (why nothing can be transcribed), `overnight`, `inbox <arrived> <name>`, `draft <written> <seconds> <path under Transcripts>`, `accurate off` / `accurate waits` / `accurate on <client>` |
| `meeting-transcriber-failed.json` | `{"<name in Failed>": {"reason", "folder"?}}` |
| `notices\*.json` | what the Mac shows as a notification: `{"title", "body", "at": epoch seconds}`. Show it and delete the file. The engine deletes those older than a day. |
| `meeting-transcriber.lock`, `meeting-transcriber-nightly.lock` | locked while that pass runs |

Running or not: ask Task Scheduler, or start the pass; a second one ends at once.

## A timetable in a PDF

    PY ENGINE\read_timetable.py FILE.pdf

prints `{"pages": [{"text": "…", "items": [{"text", "x", "y", "w", "h"}]}]}`, or `{"error": "<sentence>"}` for a PDF that is locked or damaged, and writes nothing.
The items are what stands together on one baseline, so the columns of a grid stay apart; positions go from 0 to 1 over the page as it is shown, its origin at
the bottom left. At most 12 pages. The app draws a page with hardly any text and reads it as a picture, with Windows' own text recognition.

## Cloud clients

`cloud-clients.json` in the support folder is the Mac's, written by the app (`CloudClients.cs`). `cloud-keys.json` beside it is
`{"<client id>": "<key>"}`. Here a value is `dpapi:<base64>`: what `CryptProtectData` makes of the UTF-8 key for the current
user, without entropy. A value without that prefix is read as the key itself. One that can't be unprotected (another account
or PC) counts as no key, and the pass stays on this PC.

## The live draft

    PY ENGINE\transcribe_meetings.py --live <recording> --cache <base>.draft.json --stop-file <base>.stop
       --publish <Meetings>\live-draft.json --title <title> --started-at 2026-11-04T19:10:00Z [--class <class>]

with the draft agent's environment. `<recording>` is the file the recorder is writing: a WAV (16-bit or 32-bit float PCM, any rate
and channels). Its header may say 0 or an old length; the engine goes by the size of the file. Flush at least every few seconds.

`live-draft.json` is replaced after each stretch of about 90 seconds: `{"schema": 1, "stage": "live", "source", "title", "started_at", "duration",
"committed", "complete", "engine", "asr_model", "class", "words": [{"text", "start", "end", "guessed", "confidence"}]}`.

After Stop: create the stop file, put the finished recording in the Inbox with an empty `<name>.draft-pending` beside it, wait for the process
(3 minutes at most, then terminate it), move the cache to `<name>.draft.json` beside the recording, delete `<name>.draft-pending`, and start a draft pass. If the
process ended with another code than 0 there is no usable cache: leave it out. The pass then reads the recording itself.

## Models

| Command | What it prints |
|---|---|
| `PY ENGINE\models.py choices --json` | what this PC is offered, see below |
| `PY ENGINE\models.py download --draft --progress` | fetches what a draft needs; `--overnight` only the accurate pass's model; neither: both. Goes on where a stopped one was. |
| `PY ENGINE\models.py status --json` | `{"fast", "accurate", "fast_ready", "diarizer_ready", "accurate_ready", "missing": ["draft:<id>", "diarizer:pyannote", "accurate:<id>"]}` |
| `PY ENGINE\models.py inventory --json` | what is on the disk: `{"total_bytes", "unused_bytes", "items": [{"id", "name", "role", "status", "bytes", "can_remove"}]}` |
| `PY ENGINE\models.py remove <id> --json` | deletes one that is not in use |

With `--no-fast`, `download` (with or without `--progress`) and `status` leave the draft model out: a cloud client makes the drafts.
The speaker labels stay. When a client does the accurate pass, `--accurate off` leaves that model out. With `ACCURATE_HOST`,
in the environment or else in the nightly agent's file, neither the model nor the tools are needed here.

`download` also takes the draft model's id by itself: `download --draft v2`. `--fast ID` and `--accurate ID` ask or fetch for another choice than the saved one.

    {"gpu": {"name": "NVIDIA GeForce RTX 3060", "memory_gb": 12.0} or null, "speakers_ready": true,
     "fast":     [{"id", "name", "description", "download_bytes", "ready", "fits", "why_not", "selected", "recommended",
                   "languages", "memory_gb", "on_card"}],
     "accurate": [the same; the first is "off"]}

`languages` is how many it writes. `memory_gb` is what it takes while it runs: of the graphics card's memory when `on_card`,
otherwise of the PC's.

`fits` is false when this PC can't run it, and `why_not` says so in a sentence. On a PC without a suitable NVIDIA GPU that is so for `cohere2` and
`cohere-nano`, unless a GPU host is set; `cohere2-cpu` runs on every PC. Only a model with a
`cuda` entry in `models.json` needs `<support>\venv` (`install_accurate.py`): never install those 3.5 GB for `cohere2-cpu`.

`download --progress` prints one JSON object per line, at most two a second:

    {"what": "Parakeet v2", "done": 104857600, "total": 482000000}
    {"finished": true}
    {"error": "…", "code": 28}

`done` and `total` are bytes over everything this command fetches. The exit code is 0, 28 when the disk is full, 75 when nothing answers (offline), 69 when the server no longer has that
version of a model, 1 for anything else. Checking a file that has arrived takes some seconds in which `done` stands still.

## Lecture names

Qwen3-0.6B (4-bit GGUF) in llama.cpp's own Windows build names a lecture from its transcript. It is never fetched by itself:

| Command | What it does |
|---|---|
| `PY ENGINE\models.py download --namer --only-namer --progress` | fetches the model and its program, 424 MB, into `Models\hub` and `Models\llama.cpp`. JSON lines and exit codes as above, and 69 when a file is gone from its server. |
| `PY ENGINE\models.py inventory --json` | lists it with `"role": "Lecture naming"`, `can_remove` always, and `complete` false while a part is missing |
| `PY ENGINE\models.py remove hf:unsloth/Qwen3-0.6B-GGUF --json` | deletes both |
| `PY ENGINE\namer.py --ready` | exit 0 when both are here |

A pass then asks `namer.py --topic` itself. It reads up to about 7,700 tokens of a lecture, its head and tail, and gets them in a file in
`Caches` that is deleted, never on the command line. It runs below normal priority on 4 threads at most.

For a lecture of 10,000 words that took about 40 s and 960 MB of memory (Ryzen 9 5900X with other work on it, 4 threads; the memory
is that of llama.cpp's Linux build of the same release). Reading 12,000 tokens took twice as long, and 1.2 GB.

## Importing

    PY ENGINE\transcribe_meetings.py --preview-import [--from SOURCE] PATH…
    PY ENGINE\transcribe_meetings.py --import-inbox   [--from SOURCE] [--pairings FILE] PATH…

PATH is a file, folder or zip. Both print one JSON object. The preview changes nothing:
`{"source", "lectures": [{"title", "date", "audio", "transcript", "summary", "extras", "source", "text_only", …}], "unmatched": [{"name", "kind", "why"?}], …}`.
The import copies into the Inbox and prints `{"landed": […], "skipped": […], "failed": [{"title", "why"}]}`; start a draft pass when something landed.
Never copy into the Inbox by hand what the preview paired: the pairs would lose each other.

`--pairings FILE` is what somebody arranged after the preview: `{"lectures": [{"id", "skip", "title", "transcript"?}]}`. `transcript` is there only
when another one was picked, and `null` when none is wanted. With `--later` a text without a recording waits in the Inbox like a recording. The app imports into
a folder of its own first (`MEETINGS_DIR`) and moves the result into `Inbox` or `Inbox\<class>`.

A Word 97-2003 `.doc` is read by `word_doc.py`, a `.docx` and an `.rtf` by `osdep.py`. One with a password, or from Word 95, says so.

## Changing a lecture

    PY ENGINE\transcribe_meetings.py --edit LECTURE.json      the request on standard input
    PY ENGINE\transcribe_meetings.py --slides LECTURE.json    new slide markers, after slides were added or removed

The request is `{"do": "text"|"name"|"forget", "id", "turn", "seen": {"start", "end", "speaker", "text"}, …}` with `text`, `name` and `all`, or `kind`. The last line
printed is `{"ok": true, "path"}` or `{"ok": false, "why": "changed"|"gone"|"busy"|"refused"|"failed", "say"?}`. Slides lie beside the recording as
`<name>.slides\` with their list in `<name>.slides.json`, or beside the transcript when there is no recording.

## Documents of a class

`PY ENGINE\read_documents.py` takes a JSON list of paths on standard input and prints one line of JSON for each file, in their order:
`{"path", "text"}`, or `{"path", "error"}` for one that can't be read. It reads PDF, PPTX, DOCX, RTF and plain text; HTML comes back with its tags.
The app picks the words for the word lists out of it.

## The optional account

    PY ENGINE\account_shelf.py --serve

runs while the account syncs (`Lectern.Core/AccountShelf.cs`): one JSON object per line on standard input, one back on standard output, its log on standard
error. It ends when its input is closed. The questions are `list`, `read`, `write`, `beside`, `trash`, `delete`, `deletions`, `forget` and `classes`; they and what a lecture
is on its way are at the top of the file and in `app/account_types.swift`. It is the Mac's, with these differences on Windows:

- A name that Windows doesn't take, such as `Why?` or `CON`, gets another one here. A lecture keeps its real one in its JSON (`account`: `name`, `here`), a class in
  `account-classes.json` in the recordings folder (`{"What is art": "What is art?"}`), and each of its lectures says it too (`account`: `class`, `class_here`). So the other computers never see the changed one.
- It shares the locks of the two passes while it writes. A pass that starts then waits for it, and while one is at work nothing is written.
- What is deleted lies in a folder in `Replaced\Deleted` until the app has moved that to the Recycle Bin, or to `Replaced\No Recycle Bin` where there is none.

## Speech and speaker labels

Both run in `intel_engine.py` on the processor, below normal priority, on as many threads as it has cores, 8 at most: Cohere and
Parakeet v2 in transcribe.cpp, Parakeet Ultra and the speaker labels in sherpa-onnx.
Drafts are made by day. The live draft takes half of the threads, 4 at most.

Measured on a quiet Ryzen 9 5900X:

| | An hour of sound, 4 threads | 8 threads | Memory | Download | Wrong words |
|---|---|---|---|---|---|
| Cohere Nano (what a PC starts with) | 3 min | 2 min | 1.0 GB | 528 MB | 12.2% |
| Parakeet Ultra | 2.3 min | 1.6 min | 1.4 GB | 672 MB | 16.0% |
| Parakeet v2 | 3.6 min | 2.1 min | 1.5 GB | 730 MB | 17.3% |
| Cohere 2.0, by night | 11.3 min | 6.9 min | 2.9 GB | 2.35 GB | 9.3% |
| Speaker labels | 1.5 min | | 1.5 GB for 90 min | 33 MB | |

Wrong words are counted as in the guide's [Accuracy](../../docs/guide/sections/accuracy.md): 17 lectures recorded from a student's seat, with the same
reference and the same stretches left out. The Mac's draft gets 12.3% there. All but Ultra were counted with the same files on a graphics card, which is quicker.

Parakeet v2 was in sherpa-onnx first, as `csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8`, and got 24.1%, mostly by leaving words out. Ultra loses nothing
there. Cohere Nano does not work in sherpa-onnx 2.0.4. In plain onnxruntime it takes 2.5 min and in torch on the processor 6.4 min for an hour, on 4 threads;
both need far more on the disk.

## Downloads

The app (`Engine.Downloads.cs`) runs them one at a time, in this order: `download --draft`, `install_accurate.py` when the
chosen model needs tools, `download --overnight`. One that stops is tried again by itself. On a metered network the last two
wait, unless somebody pressed a button for them.

## The accurate pass

`cohere2-cpu` runs in `accurate_worker.py` in Lectern's own Python, with `ACCURATE_BACKEND=cpu`, and needs only its model. Five hours of lectures take it
about an hour on 4 threads. It is recommended wherever Cohere 2.0 has no card to run on.

The other two need an NVIDIA card from 2018 or later (GTX 16, RTX 20 and up), driver 580 or later, and 4 GB of its memory for Cohere Nano or 8 GB for
Cohere 2.0. `choices` works that out. Peaks on an RTX 3090: 1.6 GB and 4.9 GB. Without such a card they become `off`, unless there is a GPU host.

1. `install_accurate.py` makes `<support>\venv` from `accurate-cuda.txt`, in which every package has its hash.
2. `models.py download --overnight --progress` fetches the model into `Models\hub`. The two can run at the same time.
3. The nightly agent does the rest: `accurate_worker.py` runs in that venv and is not let onto the internet.

Until both are there a nightly pass says so in the log and ends. It fetches a missing model itself, not missing tools.
`LECTERN_GPU="GeForce RTX 3060,12288,591.44,8.6"` (name, MB, driver, architecture) or `none` stands in for the card in a test.

## Installing

The private Python (3.12, x64) has `sherpa_onnx`, `sherpa_onnx_core`, `transcribe_cpp`, `transcribe_cpp_native` and `numpy` in it, and `pypdf` for slides in a PDF: without that a PDF is kept and
gets no slide markers. `windows/setup/build.py` puts them there with their hashes. `ggml-vulkan.dll` stays out: it needs a DLL that not every Windows has.

## Testing

    runtime\python\python.exe windows\engine\test.py [word…]

Everything with the real models and Windows' own voices, on GitHub at every push. `--list` says what there is.

# Transcript JSON

The JSON file other tools should read for each lecture.

`<name>.json` sits next to the Markdown transcript in `Transcripts/` (or `Transcripts/<Class>/`). It is the handoff: class, speakers, turns, slide markers, audio quality, acoustic measurements, and which turns kept the draft. Times in the file are seconds from the start of the recording. Lectern writes it pretty-printed.

The short contract is [Transcript format](format.html). How the files are read in the app is [Transcripts](transcripts.html).

## Where the files are

Each lecture has `<name>.json` beside `<name>.md` and `<name>.srt`, in `Meetings/Transcripts/` (unsorted) or `Meetings/Transcripts/<Class>/`. When the class has an `@folder`, the current `.json` and `.srt` are copied there beside the Markdown. `.fast.json` is not.

- Read `<name>.json`. It is always the newest version of the lecture.
- Skip `<name>.fast.json`. After the accurate pass, the draft is kept as `<name>.fast.json` and `<name>.json` is rewritten with the accurate text.
- Other `.json` files are not transcripts. `<name>.marks.json`, `<name>.slot.json`, `<name>.capture.json`, `<name>.slides.json`, and `<name>.origin.json` sit beside the recording, and `notices.json` and `renames.json` are in `Meetings/`. A transcript is a file that has `schema_version` (or, before version 1, `turns`).
- Beside a recording from your iPhone or iPad, `<name>.origin.json` says which one it is. It moves with the recording, and the transcript has the same as `origin`.
- `Transcripts/index.json` is the [catalog](#the-catalog) of the current lectures. Other tools can read this file instead of walking folders.
- While a lecture is still recording, `Meetings/live-draft.json` is the live handoff.

Lectern rewrites a transcript in place: once when the accurate pass finishes, and again after a rename (`--rename-all`) or a redo (`--redo-damaged`, `--redo-all`), and whenever somebody changes it in Lectern. An update of Lectern does not rewrite finished text; the nightly run only adds missing chapters and formulas. Key your own records on `id`, not on the file name.

### The catalog

Lectern replaces `Transcripts/index.json` atomically whenever it writes or renames a transcript. The file holds `updated`, the time of that write in seconds since 1970, and `lectures`, newest first. `.fast.json` files are not listed.

| Field | Meaning |
|---|---|
| `stem` | File name of the lecture, without an extension |
| `id` | The lecture's `id`. Omitted when its JSON has none |
| `class` | Class name. `null` when the recording stayed unsorted |
| `language` | The language it was transcribed in, as a code such as `fr`. Omitted when that is English |
| `unsorted` | `true` when there is no class |
| `json`, `md`, `srt` | Paths relative to `Transcripts/`. `null` when that file is not there |
| `pass` | `accurate` after the accurate pass, `draft` for everything else, also when that pass is off |
| `quality` | Audio-quality rating: `good`, `fair`, or `poor`. `null` on a draft |
| `alternate_of` | Stem of the clearer recording, when this is the second recording of a lecture. `null` otherwise |
| `updated` | When the JSON was last changed, in seconds since 1970 |

## Live draft

`Meetings/live-draft.json` is the handoff during class. Lectern rewrites it after each live burst, and once more when recording stops. The file is pretty-printed and replaced atomically, so a reader never sees a half write. It stays until the recording's own `<name>.json` is written after Stop, then Lectern removes it. Before the first launch's question about the folder is answered, the file is in `~/Library/Application Support/Lectern/` instead. Speakers and turns are not in this file: those wait for the full recording.

| Field | Meaning |
|---|---|
| `schema` | Live-draft schema version. This version writes `1` |
| `stage` | Always `live` |
| `source` | File name of the in-progress CAF |
| `title` | Recording name, often the class. Empty when none was given |
| `started_at` | When recording started, ISO 8601, or `null` |
| `duration` | Seconds of audio written so far |
| `committed` | Seconds of audio already drafted |
| `complete` | `false` while recording, `true` after Stop finishes the tail |
| `engine` | `cohere` for the default draft, `parakeet` when a Parakeet model runs. This Mac makes the live draft, also when a cloud client writes the one after Stop |
| `asr_model` | Draft model id that runs |
| `class` | Class or recording name passed at start. `null` when none was given |
| `language` | The language it is heard in, as a code such as `fr`. Omitted when that is English |
| `words` | Words drafted so far, each with `text`, `start`, `end`, `guessed` (`true` when the time was filled in, not measured), and `confidence` (`null` when the model gave none) |

```json
{
  "schema": 1,
  "stage": "live",
  "source": "meeting-7c2e1a90.caf",
  "title": "Calculus",
  "started_at": "2026-12-19T16:00:00Z",
  "duration": 188.1,
  "committed": 182.5,
  "complete": false,
  "engine": "cohere",
  "asr_model": "cohere-nano",
  "class": "Calculus",
  "words": [
    {"text": "Okay,", "start": 0.24, "end": 0.51, "guessed": false, "confidence": null}
  ]
}
```

## Fast draft and the accurate pass

Until the accurate pass finishes, `<name>.json` is the fast draft. After that pass, the draft is kept as `<name>.fast.json` and `<name>.json` is rewritten with the accurate text. If the accurate pass is off, the draft JSON is the finished transcript. Skip files whose names end in `.fast.json` when you want the current lecture. Every one of those JSON files carries `schema_version`, `status`, and `ready`: `draft` on the fast draft and on `.fast.json`, `draft-only` when the accurate pass is off, `accurate` after the accurate pass. `ready` is `true` when the file is the finished transcript. Turning the accurate pass off does not change drafts that are already written: they keep `draft`, and `ready` stays `false`.

The accurate JSON keeps the draft fields and adds the rest. `status` becomes `accurate` and `ready` becomes `true`. `engine` becomes `cohere-asr`, `qwen3-asr` when Qwen3-ASR ran, or `cloud-asr` when a cloud client ran. `asr_model` stays the draft model id. When the class has an `@folder` and one voice has at least 60% of the talking time, `speakers` and each turn's `speaker` become `Instructor` and `Student 1`, `Student 2`, … in the order they first speak. Other recordings keep `Speaker N`. On a lecture, `turns` keeps only the questions students ask, on the draft as well. A co-lecturer or guest who speaks at length is kept in full.

A finished lecture always has `draft_turns_kept`, `pipeline`, and `quality` after the accurate pass. `acoustics` is kept from the draft, or measured then if the draft had none. `slides` appears only when markers were found. `deck` appears when a PDF or PowerPoint deck was attached to the recording. `chapters` appears when the accurate pass cut a break. `marks` appears when a mark was made while recording. `capture` appears when the recorder wrote how the file was made. `origin` appears on a recording from your iPhone or iPad. `alternate_of` appears only on the second recording of a lecture.

Other tools should read `status` and `ready` rather than infer them from `engine` or from a `.fast.json` beside the file. `asr_model` is the draft model. After the accurate pass, `accurate_model` and `model` name the model that wrote the current text.

Text you import without a recording has `engine` set to `import`, and it is finished as it is: `status` is `draft-only`, `ready` is `true`, and `accurate_model` is `off`. `source` is the name of the text file, `audio` is `null`, and there is no `acoustics`. When the text says when each part was said, as subtitles do, `duration` and the turns have those times, and every word in `words` has `guessed` set to `true`: the words of a part are spread over its time. When it does not, all times are estimated from the number of words, and `words` is `null` except in a paragraph that was too long and was split.

## Fields and schema

`schema_version` is the version of this format, a whole number. This version writes `1`. The same format is written down as a JSON Schema in [`docs/schema/transcript-v1.schema.json`](../schema/transcript-v1.schema.json), published at `https://lecternrecord.app/schema/transcript-v1.schema.json`. One schema covers the draft, `.fast.json`, and the accurate file.

- The number goes up when a field is removed or renamed, or when its type or meaning changes. Each number has its own schema file.
- A new field does not raise the number, and neither does a new `engine` name. Both are added to the current schema file and to the tables below. The schema lets fields it does not list through, so read the fields you know and ignore the rest, and tell a draft from a finished transcript by `status` and `ready`, not by `engine`.
- If the number is higher than the one your tool was written for, stop or warn rather than guess.
- A file with no `schema_version` was written before the format was versioned and can lack fields. Lectern also writes the number into such a file when it renames the lecture or keeps it as `.fast.json`, and does not add the missing fields. So check that a field is there before you use it.

A mark made while recording is also in this file, as `marks`. After the accurate pass the file can also carry `chapters`, and a turn can carry `kept_draft` or `alias`.

### Fast draft, and `.fast.json`

The draft JSON, and the `.fast.json` kept after the accurate pass, have these fields:

| Field | Meaning |
|---|---|
| `schema_version` | Handoff version of this JSON. This version writes `1` |
| `status` | `draft` while the accurate pass is still due, `draft-only` when that pass is off, or its model does not know the lecture's language, and the draft is the transcript, `accurate` after the accurate pass |
| `ready` | `true` when this file is the finished transcript (`draft-only` or `accurate`). `false` while a draft is waiting |
| `id` | Stable lecture id. It stays the same when the transcript is renamed or rewritten |
| `title` | The readable name, the file stem without its date and start time |
| `started_at` | Local start from the file name, such as `2026-11-04T14:10:00`. Midnight when the name has a date but no time, `null` when it has no date |
| `kind` | `class`, `one-off`, or `unsorted` |
| `course` | Course code from the matched timetable slot, such as `MATH101`. Omitted when the recording matched no slot |
| `meeting` | `lecture`, `tutorial`, or `event` from the matched timetable slot. Omitted when the recording matched no slot |
| `room` | Room from the matched timetable slot. Omitted when the recording matched no slot |
| `scheduled_start` | Scheduled start of the matched slot, such as `2026-10-22T14:00:00-04:00`. Omitted when the recording matched no slot |
| `source` | File name of the recording that was transcribed |
| `duration` | Length of the recording, in seconds |
| `engine` | `cohere` for the default draft, `parakeet` when a Parakeet model ran, `cloud` when a cloud client wrote the draft, or `import` for text without a recording |
| `asr_model` | Draft model id that ran: `cohere-nano`, `v2`, `110m`, `ultra`, `v3`, or `redux` (see [Models](models.html)). Below macOS 15, a Redux choice writes `v3`. A cloud draft writes the client's name and model |
| `accurate_model` | Accurate-pass choice: a catalogue id such as `cohere2`, `off` when that pass is off, or a cloud client's name and model. On a draft this is the pass that will run |
| `class` | Class name, the vocab file's name. `null` when the recording stayed unsorted |
| `language` | The language it was transcribed in, as a code such as `fr`. Omitted when that is English |
| `audio` | Meetings-relative path to the recording after processing (`Processed/…`), or an absolute path when the file was transcribed in place outside Meetings. Older files may still hold an absolute path. `null` if no path was stored |
| `speakers` | The names used in `turns`: `Instructor` first when there is one, then the others by number. A name somebody gave stands where Lectern's own label would |
| `turns` | The conversation, in time order. One speaker per turn, split at sentence ends into paragraphs of about a minute. On a lecture, only the questions students ask are kept, and a co-lecturer or guest who speaks at length is kept in full |
| `all_turns` | Every turn of a filtered lecture, including the speech `turns` left out, without `math`. Omitted when nothing was left out. The students who stay in `turns` are numbered again, so match the two by time, not by label. Other tools should read `turns` |
| `math_version` | Version of the spoken-maths pass that went over `turns`. Omitted on files from before that pass, and on lectures in another language than English. A finished transcript keeps the formulas and the version it has when the pass changes |
| `unplaced_edits` | Changes made in Lectern that the accurate pass could not place for certain. A name has `do` (`name`), `name`, and `spans`, the `[start, end]` times at which that person talked. A corrected paragraph has `do` (`text`), `seen`, and `text`: see [After the accurate pass](#after-the-accurate-pass). Omitted when there are none |
| `acoustics` | Peak, loudness, clipping, and rumble of the recording, as a 16 kHz WAV. Omitted when the measurement failed |
| `marks` | Marks made while recording. Omitted when there were none |
| `capture` | How the recording was made: mode, input, bitrate, volume, silent spans. Omitted when the recorder wrote no sidecar |
| `origin` | Which recording from your iPhone or iPad this is. It stays through the accurate pass, renames and redos. Omitted for any other recording |
| `deck` | File names of the PDF or PowerPoint decks attached to this recording. Omitted when none were attached |
| `slides` | Slide markers, when an attached deck matched. Course PDFs are matched only on the accurate pass. Omitted when there are none |

`acoustics` is measured on the 16 kHz mono copy made for the models, at the level that was recorded. It does not change the audio or the words. On this Mac and on a GPU machine, the accurate pass raises a recording whose `loudness_dbfs` is under −40 before the model hears it. `quality` is still the transcript rating (words a minute, and how often the accurate model kept the draft).

| Field | Meaning |
|---|---|
| `peak_dbfs` | Loudest sample, in dB relative to full scale. `0` is the rail; silence is `-120` |
| `loudness_dbfs` | RMS level of the whole recording, same scale |
| `clip_share` | Fraction of samples at full scale |
| `rumble_share` | Fraction of energy an 80 Hz high-pass removes: HVAC, desk thumps, projector rumble |

Each mark:

| Field | Meaning |
|---|---|
| `t` | Seconds from the start of the recording |
| `label` | `didn't follow`, `this matters`, or `deadline` |
| `turn` | Index into `turns`, counting from 0, of the turn that overlaps `t`. If `t` falls in a gap, the nearest turn. Recomputed when the accurate pass rewrites the turns. Omitted when there are no turns |

`capture`:

| Field | Meaning |
|---|---|
| `mode` | `mic` for a microphone recording, `system_audio` for this Mac's playback |
| `input` | Microphone used: `name`, `uid`, and `automatic` (`true` when Settings was Automatic). `null` for system audio |
| `bitrate` | AAC bitrate of the Inbox file, in bits per second |
| `volume` | Input volume from 0 to 1 when the microphone has a volume control. `null` otherwise |
| `silent_spans` | Stretches quieter than the silence threshold, each with `start` and `end` in seconds |

`origin`:

| Field | Meaning |
|---|---|
| `id` | The recording's UUID on the iPhone or iPad. Not the `id` of the transcript |
| `attempt` | `1`, and one more each time the recording was sent again |

Each turn:

| Field | Meaning |
|---|---|
| `speaker` | Who spoke, matching an entry in `speakers` |
| `label` | Lectern's own label for this voice, such as `Speaker 2`, when somebody gave it a name in Lectern. `speaker` is then that name. Two voices can have one name. Omitted when nobody did |
| `start` | When the turn starts, in seconds |
| `end` | When the turn ends, in seconds |
| `text` | What was said. Spoken maths stays in this field |
| `math` | The same turn with formulas as LaTeX in `$...$`. Omitted when the turn has no maths |
| `math_spans` | Which spoken words each formula replaces: `from` and `to` (whitespace tokens in `text`) and `latex`. Omitted with `math` |
| `words` | The words of the turn, each with `text`, `start`, `end`, and `confidence`. The fast draft uses the draft model's times, also under the text of a cloud model that gives none, such as OpenAI's `gpt-transcribe`. `confidence` is the draft model's score from 0 to 1 when Parakeet wrote one, and `null` when the model gave none, a cloud client wrote the text, or the word was rewritten. A word whose time was filled in, not measured, has `guessed: true`. `null` when that turn has no word times |
| `words_from` | Where those times came from. `draft`: the draft model's own times. `aligned`: those times moved onto the accurate text. `accurate`: the accurate model's own times. Omitted when `words` is `null`, or when `--backfill-words` wrote the times |

The Markdown transcript and the SRT keep the spoken words. Lectern reads `math` when it is there and draws the LaTeX as notation.

The examples below keep one or two turns, and one word of each, so the shape is easy to read.

```json
{
  "schema_version": 1,
  "status": "draft",
  "ready": false,
  "source": "2026-11-04 14.10 Calculus.m4a",
  "duration": 2962.157125,
  "engine": "cohere",
  "asr_model": "cohere-nano",
  "accurate_model": "cohere2",
  "id": "7c2e1a90-4b3d-4f1a-9c8e-2d6f0a1b5c44",
  "title": "Calculus",
  "started_at": "2026-11-04T14:10:00",
  "kind": "class",
  "course": "MAT185",
  "meeting": "lecture",
  "room": "BA 1130",
  "scheduled_start": "2026-11-04T14:00:00-05:00",
  "class": "Calculus",
  "audio": "Processed/Calculus/2026-11-04 14.10 Calculus.m4a",
  "speakers": ["Speaker 1", "Speaker 2"],
  "acoustics": {
    "peak_dbfs": -8.4,
    "loudness_dbfs": -26.1,
    "clip_share": 0.0,
    "rumble_share": 0.041
  },
  "turns": [
    {
      "speaker": "Speaker 1",
      "start": 0.24,
      "end": 24.32,
      "text": "Okay, last time we finished the epsilon-delta definition of a limit.",
      "words": [
        {"text": "Okay,", "start": 0.24, "end": 0.51, "confidence": null}
      ],
      "words_from": "draft"
    }
  ],
  "math_version": 3
}
```

### After the accurate pass

| Field | Meaning |
|---|---|
| `accurate_model` | Catalogue id of the accurate model that ran, such as `cohere2`, or a cloud client's name and model |
| `model` | Accurate-pass model repo, for example `CohereLabs/cohere-transcribe-2.0`. A cloud client writes its name and model |
| `draft_turns_kept` | How many sentences kept the draft's text because the accurate model failed. Those turns' `text` starts with `[unclear] ` |
| `pipeline` | Version of the accurate pass that wrote the file. 0.0.18 writes `4`, later versions `5` |
| `quality` | How readable the recording was. See below |
| `slides` | Slide markers, when the lecture matched an attached deck or course PDFs. The key is omitted when there are none |
| `deck` | File names of the PDF or PowerPoint decks attached to this recording. The key is omitted when none were attached |
| `chapters` | Chapter breaks, one every five minutes or more, at a long pause when there is one. The key is omitted when there are none |
| `alternate_of` | Stem of the clearer recording of the same lecture, when this file is the second recording. Added after the accurate pass, in a class with an `@folder`. The key is omitted otherwise |

Each `chapters` entry:

| Field | Meaning |
|---|---|
| `turn` | Index into `turns`, counting from 0, of the turn the chapter starts on |
| `start` | When that turn starts, in seconds |
| `heading` | The Markdown heading, such as `12:34` |

An accurate turn keeps `words`. When a Cohere model ran, those times are the accurate model's own, and `confidence` is `null` because it gives no score. When the accurate model returned text only, the draft's times are kept, aligned onto the new text if the model replaced the draft. A word whose text stayed the same keeps the draft's `confidence`. A rewritten word has `confidence: null`, because that score belonged to the old wording. A word whose time was filled in, not measured, has `guessed: true`. A sentence the accurate pass was unsure about stays its own turn, with `kept_draft: true`, and its `text` starts with `[unclear] `. Neighbouring clear sentences stay in their paragraphs. A turn whose words an alias rewrote has `alias: true`. Those two keys are omitted when they are false.

A paragraph that was corrected in the app has `was`: its `text` and `words` as Lectern had them, and `kept_draft` if it had that. `text` and `words` are the corrected ones. A word that was typed has `guessed: true` and `confidence: null`. `unplaced_edits` at the top level then can also hold corrections, as `{"do": "text", "seen": {"start", "end", "speaker", "text"}, "text"}`: `seen` is the paragraph as it was, and `text` what it was corrected to.

`quality`:

| Field | Meaning |
|---|---|
| `rating` | `good`, `fair`, or `poor` |
| `words_per_min` | Words said divided by the recording length in minutes, rounded |
| `draft_share` | Share of the turns that kept the draft's text, rounded to three decimals |
| `why` | The same numbers as a sentence, matching the Markdown header |

These count everything that was said, also what a filtered lecture leaves out of `turns`. So `draft_share` can differ from `draft_turns_kept` divided by the length of `turns`.

Each `slides` entry:

| Field | Meaning |
|---|---|
| `turn` | Index into `turns`, counting from 0, of the turn the marker sits above |
| `marker` | The same line the Markdown shows, such as `▸ Slides: class17preclass.pdf p. 9 · Rotational Kinematics` |

```json
{
  "schema_version": 1,
  "status": "accurate",
  "ready": true,
  "source": "2026-11-04 14.10 Calculus.m4a",
  "duration": 2962.157125,
  "engine": "cohere-asr",
  "accurate_model": "cohere2",
  "asr_model": "cohere-nano",
  "id": "7c2e1a90-4b3d-4f1a-9c8e-2d6f0a1b5c44",
  "title": "Calculus",
  "started_at": "2026-11-04T14:10:00",
  "kind": "class",
  "course": "MAT185",
  "meeting": "lecture",
  "room": "BA 1130",
  "scheduled_start": "2026-11-04T14:00:00-05:00",
  "class": "Calculus",
  "audio": "Processed/Calculus/2026-11-04 14.10 Calculus.m4a",
  "speakers": ["Instructor", "Student 1"],
  "acoustics": {
    "peak_dbfs": -8.4,
    "loudness_dbfs": -26.1,
    "clip_share": 0.0,
    "rumble_share": 0.041
  },
  "model": "CohereLabs/cohere-transcribe-2.0",
  "draft_turns_kept": 1,
  "pipeline": 5,
  "quality": {
    "rating": "good",
    "words_per_min": 160,
    "draft_share": 0.023,
    "why": "160 words a minute; the accurate model failed on 1 of 44 turns"
  },
  "slides": [
    {
      "turn": 0,
      "marker": "▸ Slides: class17preclass.pdf p. 9 · Rotational Kinematics"
    }
  ],
  "turns": [
    {
      "speaker": "Instructor",
      "start": 0.24,
      "end": 24.32,
      "text": "Okay, last time we finished the epsilon-delta definition of a limit.",
      "words": [
        {"text": "Okay,", "start": 0.24, "end": 0.51, "confidence": null}
      ],
      "words_from": "accurate"
    },
    {
      "speaker": "Student 1",
      "start": 252.1,
      "end": 258.4,
      "text": "[unclear] Does the squeeze theorem need both bounds to be continuous?",
      "words": [
        {"text": "Does", "start": 252.1, "end": 252.34, "confidence": null}
      ],
      "kept_draft": true,
      "words_from": "draft"
    }
  ],
  "math_version": 3
}
```

### Transcripts from older versions

Transcripts already on disk may omit `schema_version`, `status`, `ready`, `asr_model`, `accurate_model`, `model`, `words`, `chapters`, and `acoustics` until they are written again: those keys are part of the JSON this version writes. The nightly run adds missing `chapters`, `math`, and `math_spans` by itself, and leaves the spoken `text` as it is.

Two commands bring other parts of old transcripts up to date. Set up Terminal as in [Running a script by hand](settings.html#running-a-script-by-hand) first. With `--dry-run`, each only lists the lectures it would change.

```sh
./transcribe_meetings.py --backfill-words --dry-run
./transcribe_meetings.py --questions --dry-run
```

- `--backfill-words` fills in missing `words`, so a click on a word in the app can start at that word. It keeps the transcript text. The times come from the `.fast.json` draft when it has them. Otherwise the draft model hears the recording again, and its times are aligned onto each turn. When there is no recording either, each turn's time is spread evenly over its words, which get `guessed: true`. `--guess-only` never hears a recording, and `--limit 4` stops after four lectures.
- `--questions` applies the lecture cut, which keeps only the questions students ask, to lectures already on disk. What it leaves out stays in `all_turns`. The files it replaces are kept in `Meetings/Replaced/questions/`, and Markdown you edited is skipped.

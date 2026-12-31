# Transcript format

The short contract for schema_version 1.

This is the contract for tools that read Lectern's transcripts. [Transcript JSON](json.html) describes every field. This page says which fields a tool can rely on, what `status` means, and how the format changes.

Current version: **`schema_version: 1`**. The same format is written down as a JSON Schema in [`docs/schema/transcript-v1.schema.json`](../schema/transcript-v1.schema.json), published at `https://lecternrecord.app/schema/transcript-v1.schema.json`.

## Where the files are

Each lecture has `<name>.json` beside `<name>.md` and `<name>.srt`, in `Meetings/Transcripts/` (unsorted) or `Meetings/Transcripts/<Class>/`. When the class has an `@folder`, the current `.json`, `.md` and `.srt` are also copied there.

- Read `<name>.json`. It is always the newest version of the lecture.
- Skip `<name>.fast.json`. It is the draft, kept for comparison after the accurate pass replaced it.
- Other `.json` files are not transcripts, such as `<name>.marks.json` beside the recording and `notices.json` in `Meetings/`. A transcript is a file that has `schema_version` (or, before version 1, `turns`).
- Beside a recording from your iPhone or iPad, `<name>.origin.json` says which one it is. It moves with the recording, and the transcript has the same as `origin`.
- `Transcripts/index.json` lists the current lectures. Other tools can read it instead of walking folders. [Its fields](json.html#the-catalog) are on Transcript JSON.
- While a lecture is still recording, `Meetings/live-draft.json` is the live handoff. See [Transcript JSON](json.html).

Lectern rewrites a transcript in place: once when the accurate pass finishes, and again after a rename (`--rename-all`) or a redo (`--redo-damaged`, `--redo-all`), and whenever somebody changes it in Lectern. An update of Lectern does not rewrite finished text; the nightly run only adds missing chapters and formulas. Key your own records on `id`, not on the file name.

## Fields every version-1 transcript has

The last six, `language`, `all_turns`, `math_version`, `deck`, `origin`, and `unplaced_edits`, are there only when they apply.

| Field | Type | Meaning |
|---|---|---|
| `schema_version` | integer | `1`. See [Versioning](#versioning) |
| `status` | `"draft"`, `"draft-only"`, or `"accurate"` | See [Status](#status) |
| `ready` | boolean | `true` when this file is the finished transcript |
| `id` | string (UUID) | Stable lecture id. The same through the draft, the accurate pass, renames and redos |
| `title` | string | The file name without its date and start time |
| `started_at` | string or `null` | The date and time in the file name, local, no offset (`2026-11-04T14:10:00`). Midnight when the name has a date but no time, `null` when it has no date |
| `kind` | `"class"`, `"one-off"` or `"unsorted"` | What `class` is: a course, a one-off folder (`@noclass`), or none |
| `class` | string or `null` | The class it was filed under (a vocab file's name). `null` when it stayed unsorted |
| `source` | string | File name of the recording that was transcribed |
| `duration` | number | Length of the recording, in seconds |
| `engine` | string | Which pass wrote the file: a draft engine (`cohere`, `parakeet`, `cloud`), imported text (`import`), or an accurate one (`cohere-asr`, `qwen3-asr`, `cloud-asr`) |
| `asr_model` | string | Draft model that ran |
| `accurate_model` | string | Accurate-pass choice, or `off` |
| `audio` | string or `null` | Meetings-relative path after processing (`Processed/…`), or an absolute path outside Meetings |
| `speakers` | array of strings | The names used in `turns`: `Instructor` first when there is one, then the others by number |
| `turns` | array | The transcript Lectern shows. Each turn has `speaker`, `start`, `end`, `text`, and `words`. Spoken maths may also carry `math` and `math_spans`. On a lecture, what students say is left out unless it is a question |
| `language` | string | The language it was transcribed in, as a code such as `fr`. Present only when that is not English |
| `all_turns` | array | Everything that was said, in the same shape as `turns` but without `math`. Present only when `turns` leaves speech out |
| `math_version` | integer | Present after the maths pass. `turns[].text` stays the spoken words |
| `deck` | array of strings | File names of the PDF or PowerPoint decks attached to this recording. Omitted when none were attached |
| `origin` | object | Present only on a recording from your iPhone or iPad: the `id` it has there (a UUID) and the `attempt`, which is 1, and one more each time it was sent again. It stays through the accurate pass, renames and redos |
| `unplaced_edits` | array | Changes made in Lectern that the accurate pass could not place for certain. See [Named speakers](#named-speakers) and [Corrected paragraphs](#corrected-paragraphs) |

Read `status` and `ready` rather than inferring them from `engine` or from a `.fast.json` beside the file.

## Status

| `status` | `ready` | Meaning |
|---|---|---|
| `draft` | `false` | Fast draft. The accurate pass is still due. `.fast.json` stays `draft`, and so does a draft written before the accurate pass was turned off |
| `draft-only` | `true` | The accurate pass is off, or its model does not know the lecture's language, so the draft is the finished transcript. Imported text without a recording always says this |
| `accurate` | `true` | The accurate pass wrote this file |

## Versioning

- The number goes up when a field is removed or renamed, or when its type or meaning changes.
- A new field does not raise the number. Read the fields you know and ignore the rest.
- Lectern 0.0.18 left the number at `1`. `turns` is still the transcript Lectern shows, and a file whose `turns` leaves speech out carries `all_turns`. A tool that needs every word reads `all_turns` when it is there, and `turns` when it is not.
- If the number is higher than the one your tool was written for, stop or warn rather than guess.
- A file with no `schema_version` was written before the format was versioned. Lectern also writes the number into such a file when it renames the lecture or keeps it as `.fast.json`, without adding the fields it lacks. So check that a field is there before you use it.

`pipeline` is the accurate-pass version, not the format version.

## Spoken maths

`turns[].text` is always what was said. After a lecture in English is written, Lectern may add:

- `math`: the same turn with formulas as LaTeX in `$...$`
- `math_spans`: `{from, to, latex}` — `from`/`to` are whitespace-token indexes into `text`
- `math_version`: converter version. A finished transcript keeps its formulas when the converter changes

The Markdown and SRT stay spoken. Lectern shows `math` as notation. Tools that want the spoken words keep reading `text`.

Every lecture in English goes through this pass, whatever its subject, so only words that can mean one formula become one: "F equals m a" is `$F = m a$`, and "the sum from i equals one to n of i squared" is `$\sum_{i = 1}^{n} i^2$`. Where the words can be read in two ways, they stay words. That goes for numbered variables ("x one plus x two"), a root or a fraction whose end is not said ("the square root of x plus one", "4 over 3 pi r cubed"), a probability with a condition ("P of A given B"), and everyday phrases such as "three times a week" or "U of T".

## Named speakers

Somebody can give a speaker a name in Lectern. Then `turns[].speaker` is that name, and `turns[].label` is Lectern's own label for the voice, such as `Speaker 2`. The same in `all_turns`. A turn nobody named has no `label`. Two voices can have one name, so tell voices apart by `label` when it is there, and by `speaker` when it is not. To ask whether someone is the instructor or a student, look at the label.

The accurate pass puts the names on its own turns. One it can't put on one speaker for certain goes to `unplaced_edits`, as `{"do": "name", "name": "Alex", "spans": [[20.0, 32.0]]}`, with the times at which that person talked. `do` can get other values later: skip those you do not know.

## Corrected paragraphs

Somebody can correct a paragraph in Lectern. Then `text` and `words` of that turn are the corrected ones, and `was` has its `text` and `words` as Lectern heard them. The same in `all_turns`. `start` and `end` stay. A word that was typed has `guessed: true` and `confidence: null`, and there is one entry in `words` for each word.

The accurate pass puts the changed words on its own turns. One that finds no place there goes to `unplaced_edits`, as `{"do": "text", "seen": {"start": 0.0, "end": 14.0, "speaker": "Speaker 1", "text": "…"}, "text": "…"}`: `seen` is the paragraph as it was, and `text` what it was corrected to.

## Attached slides

When a PDF or PowerPoint deck is attached to the recording, `deck` has the original file names. `slides` has the marker lines, from an attached deck or, after the accurate pass, from the course's PDFs. Both keys are omitted when they do not apply.

# Classes and word lists

Name a class, keep its word list, and let Lectern file lectures into the right course.

A class is a word list. The file name is the class name used for folders, the recorder's menus, and transcript names. Word lists also correct known mishearings, such as `Toolman` → `Toulmin`. How a lecture is named after it is filed is on [Transcripts](transcripts.html). The timetable that names **Record for class** is on [Schedule and reminders](schedule.html).

## What a class is

A class is a word list at `Meetings/Vocab/<Class>.txt`. The default Meetings folder is `iCloud Drive/Meetings`. The file name is the class's name, used for its `Transcripts/` and `Processed/` folders, the recorder's menu, and transcript names.

Start from the examples in [`examples/vocab/`](https://github.com/Julian-Schwabecher/lectern/tree/main/examples/vocab/). Copy one into `Meetings/Vocab/`, rename it to the class (`Calculus.txt`), and edit its `@` lines. There is also an optional `Vocab/_common.txt`, which applies to every recording.

| Line | Meaning |
|---|---|
| `@match: Calc, MATH101` | Other names in file names and calendar events that mean this class |
| `@about: …` | One line on the course, used when telling classes apart |
| `@folder: ~/School/MATH101/Lectures` | The class's folder for lectures (optional). Copies of its transcripts go there, and it turns on Instructor and Student labels, study notes, and more: see [Copies in course folders](#copies-in-course-folders) |
| `@sources: ~/School/MATH101` | A folder of course files that **Refresh from documents** reads for new terms (optional) |
| `@language: fr` | The language of the class's lectures, when it is not English: a code (`fr`) or a name (`French`). The Dictionary page writes this line. See [Languages](models.html#languages) |
| `@remind: lectures, tutorials` | Which calendar events get a record reminder (default: lectures) |
| `@noclass` | Vocabulary for a folder that is not a class. **One-off recording** writes this. |

A class on your timetable gets its file by itself. The first recording of `MATH101` writes `Vocab/MATH101.txt` with `@match: MATH101`, and the lecture is filed in `Transcripts/MATH101/`. To call the class something else, rename the file, for example to `Calculus.txt`, and leave its `@match:` line. New lectures then go in `Transcripts/Calculus/`, and the ones already filed stay where they are.

If you wrote a `Calculus.txt` yourself, put `MATH101` on its `@match:` line before you record. Otherwise Lectern starts a second class, unless `MATH101` recordings are already filed under Calculus.

To add a class by hand, create `Vocab/<ClassName>.txt`. **Settings → Integrations → Canvas** can write one per class from that class's Canvas documents.

The Schedule page's **Class list** names the courses from the calendar or an uploaded schedule. Canvas courses stay on the Canvas card. **Record for class** reads the schedule list, not the word lists alone.

## Word lists

Each line is one term. After a colon come misheard versions of it, which Lectern always replaces with the term:

```
Toulmin: Toolman, Tolman
steelmanning: seal manning
Perry scheme: Perry screen
civility
```

A comment needs a line of its own that starts with `#`. Anything else on a term's line becomes part of the term.

Only list misheard versions that would never be a correct word in that class. For example, list `Toolman`, never `stability`, because they are always replaced.

The app can write such a line for you: [correct the word in a transcript](transcripts.html#correct-a-paragraph), and it offers to add it.

A term with nothing after it, such as `civility`, helps Lectern tell which class a recording belongs to. What else it does depends on the model:

- **Cohere**, the default for both passes, takes no hints. If it keeps getting a name wrong, add the wrong spelling after a colon.
- **Parakeet** drafts match terms by sound. `VOCAB_MIN_SIM` (default 0.85) sets how strict that is. Lower values catch more but start swapping in ordinary words: at FluidAudio's own default, "two minutes" became "Toulmin". On an [Intel Mac](intel.html) Parakeet does not do this: only the misheard versions you list are replaced.
- **Qwen3-ASR** gets up to 120 of the terms as hints.
- **Cloud clients** get the first 40. OpenAI, Groq, and custom servers get them up to 800 characters in all, and Deepgram's Nova-3 up to about 1,000. Deepgram's older models take only the ones that are a single word, and AssemblyAI none of more than six words.

### What to put on a list

Keep terms distinctive to the course. A term two courses share cannot help tell them apart: "free body diagram" was in both Physics and Structures until it was removed from Physics. "potential energy", "center of mass" and "resonance" were left out of Physics for the same reason.

With a Parakeet draft, avoid a term that is just a common word in another form. "kilonewton" made it write "kilonewton" for "kilonewtons", and "method of sections" turned "section" into "sections". Both were removed.

Prefer names and jargon to everyday words. The models already know "velocity"; they do not know "Jourawski", "Bunyakovsky" or "Bouwmeester".

Adding terms does not lower a class's sorting score (it counts different terms heard, not the share of the list), so listing future topics from the syllabus is safe. After editing a list by more than a few terms, it is worth comparing a clip transcribed with the old and new list. On 12 five-minute clips (8,075 words) the syllabus additions changed one word in the fast pass.

Content matching works better the more distinctive terms each vocab file has, so avoid generic words ("friction", "uncertainty") that several classes share.

### Dictionary

**Settings → Dictionary** (⌘,) shows one dictionary per class. Each class's terms live in `Meetings/Vocab/<Class>.txt`. The pane shows the terms Lectern gathered as wrapping chips grouped by source: Canvas documents, a syllabus, or a hand-edited word list.

**Language** is what the class's lectures are in. The menu has the languages that both chosen models know, and the line under it says what is left out in another language than English. [Languages](models.html#languages) says what happens to recordings you already have.

**Refresh from documents** reads that class's Canvas files, syllabus, or `@sources:` folder and adds new terms. **Open word list** opens the same file so it can still be edited by hand.

## Canvas

**Settings → Integrations → Canvas** can write the word lists from an access token.

1. Paste the school's Canvas address in **Canvas URL**.
2. In Canvas, go to Account → Settings → New Access Token, then paste the token.
3. Click **Connect**. Lectern checks the token and lists the classes that token can see.
4. Click **Make word lists**. Lectern pulls each class's syllabus, files, and pages onto this Mac and writes `Vocab/<course code>.txt` with `@match` names and the terms that appear in only that class.

A word two classes share is left out. **Settings → Dictionary** lists the terms. Canvas writes terms only, with no misheard versions, so with the default Cohere models these lists help Lectern sort recordings but don't change the words of a transcript. Add the misheard versions you see after a colon. Canvas doesn't write an `@folder:` line either: add one if you want [Instructor and Student labels](#copies-in-course-folders). The documents themselves stay in `Meetings/Canvas/<class>/` (PDFs in `Slides/`, the rest in `Resources/`).

The token goes to your school's Canvas. Lectern reads your classes and their documents, then keeps the files and word lists beside your recordings. The token is kept in `~/Library/Application Support/Lectern/canvas-token.json` (readable only by you), and only after Canvas accepts it. A failed Connect leaves the URL and token in the fields.

**Check classes** reads the courses this token can see again. **Disconnect** asks first, then forgets the token. Word lists already written stay.

The class list can collapse. **Remove** drops a Canvas course that is not a class. Check classes will not bring it back. Its Canvas files, and a word list for that course, are deleted. Transcripts stay.

Canvas is an optional call. What leaves the Mac is on [Privacy](privacy.html).

## How a recording is filed

A recording belongs to a class if one of these holds:

1. It is dropped into `Inbox/<Class>/`.
2. Its file name contains the class name or an `@match` name (`Calc_otter_ai.mp3`, `MATH101 week 3.m4a`).
3. Lectern recorded it for a class of your timetable, also when that class has no word list yet. If the lectures of that class are already filed under another one, the rules below decide, as they did for those.

Otherwise the class is worked out after the fast pass. The default is the rules (`CLASSIFIER=rules`): timetable and word lists only, and nothing leaves the Mac. **Settings → General → Claude → Sort recordings with Claude Haiku** is opt-in. When Haiku can be reached it decides; when it cannot, the rules decide. Haiku sends about 1,000 words of an unsorted transcript to Claude through the Claude Code CLI. See [Privacy](privacy.html) and [Settings](settings.html).

### The rules

The rules look, in order, at:

1. **A weekly slot that has always been one class.** The start time comes from the file name (`2026-10-02 14.11 …`, which the menu bar recorder produces). If at least 2 earlier recordings began on the same weekday within 25 minutes, and all are in one class, that is the class. Nothing to configure: the timetable is read from what is already sorted.
2. **Content that matches one class's vocabulary clearly.** After the fast pass, the transcript is scored against every `Vocab/<Class>.txt`. The winner must beat the runner-up by 2× and score at least 0.8 itself. The score is vocabulary hits per 1,000 words, scaled down when fewer than 10 different terms are heard. Real lectures score a median of about 11.
3. **What was said is semantically close to one class.** When the word list does not decide, the transcript is compared with each class's `@about` line and terms by the Mac's on-device sentence embedding. Nothing is uploaded. The nearest class is used only when it scores at least 0.55, leads the runner-up by 0.05, and is closer than a club meeting, a conference talk, or a deadline announcement. This rule works for lectures in English only.

A recording whose name already contains the class is not re-sorted. **New recording** on **Today** names no class, so these rules sort it. If you choose it while a class is on, the weekly slot doesn't count, only what was said.

If the timetable and the content each name a different class, the file is left unsorted. Unsorted files land in `Transcripts/` directly, and the log says why.

Pretending each of 42 course lectures was new: 37 sorted correctly, 5 unsorted, 0 wrong. Word lists go stale as a course moves on, while the timetable needs a couple of weeks of history per slot before it can decide. A recording made at a class's usual time that is not that class (a club meeting in the same slot) will be filed as the class unless its content clearly says otherwise; name it or move it if that happens.

To move a lecture to another class, move its files (`.md`, `.json`, `.srt` and, if there are any, `.fast.*` and `.notes.md`) from `Transcripts/<Class>/` to the other class's folder. The list goes by the folder. A folder without a word list in `Vocab/` is no class, and a lecture in one keeps the class it had. Within about half an hour Lectern writes the new class in the `.json` and moves the copies from the old course folder to the new one.

You can record with any name. Only one-off sessions at unusual times with little course vocabulary (for example a 9-minute logistics talk) need a class in the name.

### Haiku

When Haiku is on, `claude -p --model haiku` is given each class's name, `@about:` description and first 25 terms, the recording's title, start time and length, the weekly-slot history as a hint, and three 350-word excerpts. It answers with one class or `none`, a confidence, and a one-sentence reason, which goes in the log.

The answer is used unless:

- its confidence is under 0.7: unsorted;
- the weekly slot has history and none of it is for the class Haiku chose: unsorted. Haiku is never allowed to file against the timetable.

If `claude` is missing, logged out, offline, throttled, or slower than 90 seconds, the log says `haiku unavailable (…); using the rules` and the rules decide instead. Expect about 10 seconds per recording.

Measured 2026-10-05 on one student's 45 course sessions and 6 non-course recordings:

| Sorting by | Right | Unsorted | Wrong | Non-course kept out |
|---|---|---|---|---|
| Haiku with the timetable hint | 44 of 45 | 1 | 0 | 6 of 6 |
| Haiku on content alone | 43 of 45 | 2 | 0 | 6 of 6 |
| The rules alone | 37 of 42 | 5 | 0 | 6 of 6 |

## Copies in course folders

A class's word list can name the folder where you keep its lectures:

```
@folder: ~/School/MATH101/Lectures
```

After the fast pass, the transcript `.md`, the current `.json`, the `.srt`, study notes, and the summary of an imported lecture are copied there. The accurate pass replaces those copies when it upgrades the draft. If you corrected one, your version is kept first, in `Meetings/Replaced/<Class>/` as `<name> (course folder).md`, and the log says so. The draft kept as `.fast.json` stays in `Meetings/Transcripts/` only. `Meetings/Transcripts/` remains the source of truth, so deleting a copy in the course folder loses nothing. While the folder can't be reached, because its disk is not connected, the lecture is finished without the copy, and each later run tries to make it.

The line does more than copy. Only a class with `@folder` gets:

- **Instructor** and **Student** labels instead of numbered speakers;
- [study notes](transcripts.html#study-notes), when they are turned on;
- slide markers from the PDFs beside that folder, such as `~/School/MATH101/Slides/`. A deck you attach, and slides from Canvas, work without it;
- a notification when a lecture's audio is poor;
- the check for [two recordings of one lecture](transcripts.html#two-recordings-of-one-lecture);
- lecture names that use the course code, which is the folder above (`MATH101`). Without the line they use the class's own name.

A class without an `@folder` line stays in `Meetings/Transcripts/<Class>/` only. Unsorted recordings are not copied anywhere.

To copy every existing transcript again, [run this by hand](settings.html#running-a-script-by-hand):

```sh
./transcribe_meetings.py --publish-all
```

## Events that are not classes

Conferences, clubs, and similar recordings stay unsorted in `Transcripts/` by default. To group some, make a folder and move the files in (move the `.md`, `.json`, and `.srt` together). The nightly pass finds drafts in any subfolder.

**One-off recording** does this for you: it starts at once, files the recording in `Inbox/One-off/` (or `Inbox/<event>/` when that event is on the calendar now), and writes the matching `Vocab` file with `@noclass`. A one-off is then named from what was said; an event keeps its own name. For Lectern to know an event on your calendar, make its word list yourself: see [One-off recordings](recording.html#one-off-recordings).

Nothing is ever auto-sorted into an `@noclass` folder. The recorder's **Record for class** menu leaves it out. Its terms and aliases are used when the accurate pass re-transcribes that folder's recordings. A later file whose name contains the event is filed there too.

Once finished with, they can leave the pipeline altogether: move the folder, with its transcripts, audio, and word list, out of `Meetings/` (say to `Meetings/Other/`).

How to start a one-off from the menu bar is on [Recording](recording.html).

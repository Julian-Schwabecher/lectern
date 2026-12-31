# Transcripts

Read, search, copy, and find the files Lectern writes for each lecture.

A finished lecture is a Markdown transcript, JSON, and subtitles. The app is the place to read it. Other tools should read the JSON; see [Transcript JSON](json.html) and [Transcript format](format.html). How the draft and the overnight pass write those files is on [How transcription works](pipeline.html). Some of what follows works only for lectures in English, such as maths, slide markers and leaving out what students say: [Languages](models.html#languages) has the list.

## Reading in the app

The sidebar has **All Lectures**, each class with its number of lectures, and **Unsorted** when something could not be placed. The list is newest first, under Today, Yesterday, Last 7 days, and then by month. Search in the toolbar by title, class, date, or the words that were spoken: the list then shows where in the lecture the words are, and the transcript marks them. While a draft is still being written, **Activity** shows it; the top-right card offers **Open** when the transcript is ready.

Pick a recording to read the transcript in the window: speakers, times, slide lines, and marks. **Contents** on the right lists the chapters, your marks, and the questions students asked; click one to go there. In a narrow window the same list opens from its button. View → Bigger Text and Smaller Text change the size of the text. The buttons above the transcript are icons; hold the pointer over one to see its name. **Add slides…** attaches a PDF or PowerPoint deck to that recording, or **Slides…** adds another file or removes the deck. Spoken maths such as "x squared" or "a plus b all squared" is shown as notation. The Markdown and SRT stay the spoken words.

The line under the title ends with a **Draft** or **Final** badge; in the list, only a draft has one. Draft is the fast pass's text, which the accurate pass replaces when it runs. Final means the accurate pass wrote it, so no later pass replaces it. On an [Intel Mac](intel.html), the night's transcript is Final, unless a GPU machine or a cloud client does the accurate pass. If the accurate pass is off, the draft is the finished transcript; see [How transcription works](pipeline.html).

If the audio file is still on this Mac, **Play** plays it. The timeline shows the chapters, your marks as dots, and in blue where a student speaks. Click it to go there; the text follows. A time in the transcript jumps there too. Hover a word, then click it, to start playback from that word. The buttons beside **Play** go back or forward 15 seconds, and **1×** changes the speed. The **Lecture** menu has play, the 15-second steps, and your marks with shortcuts, such as ⌥⌘P for play and ⌥⌘↓ for the next mark.

A lecture with study notes has two tabs, **Transcript** and **Notes**. Study notes are off until you turn on **Write study notes** in **Settings → General**.

The Markdown looks like this:

```markdown
# 2026-11-04 14.10 Calculus – Limits and continuity

**Instructor** [00:00]: Okay, last time we finished the epsilon-delta definition of a limit…
**Student 1** [04:12]: Does the squeeze theorem need both bounds to be continuous?
**Instructor** [04:18]: Good question. No, only that they have the same limit at that point…
```

The header lists each speaker, their talk time, and the first thing they said, so you can tell who "Speaker 2" is. Turns follow the speaker, then split on sentence ends into paragraphs of about a minute. On a lecture, a student is kept only when they ask a question (see below).

Unclear stretches stay marked `[unclear]`. After the accurate pass, the header also has an audio-quality line: `good`, `fair`, or `poor`, with the words per minute and how many turns the accurate model failed on. Clear lectures run 100–190 words a minute; very noisy ones come out near 70. *Poor* is under 85 words a minute, or more than 12% of turns failed. In a class with an `@folder:` line, a poor lecture of 10 minutes or longer also sends a notification, because an instructor recording of that lecture, if there is one, will be more accurate.

## Names and speakers

Course recordings are named like `2026-10-19 15.28 Physics – Rotational kinematics and rolling.md`:

- the date and time first, since the timetable goes by that prefix;
- then the class (the vocab file's name);
- then Lecture, Tutorial, or Practical, where the recording's own name said so (Otter's `LEC0101`, "Calc Tut");
- then the topic, a 2–6-word title from Qwen3-0.6B, which runs on this Mac, or from the study notes.

**Settings → Recording → Naming scheme** is the editor. **Settings → Models → Naming scheme** shows the same choice. It picks how a generic lecture is named.

- **Current** is the name above.
- **Course and lecture number** writes names like `2026-10-19 MAT101 04`.
- **Date, class, and 3-word topic** writes names like `2026-10-19 Calculus Constant multiple rule`.
- **Custom** builds a name from Date, Time, Course code, Class name, Lecture kind, Lecture number, and Content in 2, 3, 4, or up to 6 words. **Edit naming scheme…** opens an editor where the name is a string: type anything that should stay the same, such as a dash, a comma, or a space, and drag in blocks such as Date or Content. **Uppercase next** and **Lowercase next** change the block after them.

A title you typed stays. Some parts of a recording's own name are dropped and some kept:

- **Dropped:** generic titles, meaning Voice Memos' place name ("University of Somewhere - Main Campus 27"), "New Recording 5", and the class's own names ("Calc").
- **Kept:** a real title you gave a recording, and then no topic is added. A name that has a topic keeps it, so a later naming pass or rewritten notes will not rename the lecture again, and a topic you set by hand stays.
- **If Qwen3-0.6B is missing or fails:** the lecture is transcribed all the same. With **Current**, a course recording is named by date, time, and class, and a Meeting or One-off by its first sentence. A scheme with Content takes those words from the first sentence too.
- **Languages written without spaces**, such as Chinese, Japanese, and Thai: a word counts as a few letters, so a topic there is about as long as one of so many words, and it can end in the middle of a word.
- **Unchanged:** other recordings, like a conference or unsorted ones.

A rename moves the transcript's whole family of files and its course-folder copies. Old → new names are logged in `Meetings/renames.json`. To rename existing transcripts, [run these by hand](settings.html#running-a-script-by-hand). They give each course recording its **Current** name, also when you chose another scheme. The first only lists what would change:

```sh
./transcribe_meetings.py --rename-all --dry-run
./transcribe_meetings.py --rename-all
```

Longest recordings go first, so where two land on one name the lecture keeps the plain one and a scrap gets ` (2)`.

After the accurate pass, in a class with an `@folder:` line, a voice with at least 60% of the talking time (true of every lecture so far) is labelled **Instructor**, and the others **Student 1, 2, …** in the order they first speak. All other recordings keep `Speaker N`.

To name a speaker, click the name in Lectern and type another. It changes in the `.md`, the `.srt` and the `.json`, and in the course folder's copies, and it counts for that lecture only. Two speakers can have one name, for when one person was heard as two. To go back, click the name again and choose **Use “Speaker 2”**, or empty the field.

The accurate pass keeps the names, also one you give while it runs. It can number the speakers in another way, so Lectern finds each person again by when they talked. Where that is not certain, because two people became one voice, say, it names nobody, and a line above the transcript tells you which name to set again.

What you change in the `.md` by hand stays when you name a speaker in Lectern: notes, fixed words, and a name you changed in a single line. The accurate pass still writes a new `.md`, and keeps yours as `.fast.md`. An `.srt` you changed is kept in `Meetings/Replaced/edited/` first.

On a lecture, the transcript keeps the instructor in full. From another speaker it keeps only the sentences that ask something, such as "Does the squeeze theorem need both bounds?" Speech recognition often drops the question mark, so a sentence that starts like a question is kept as well. A co-lecturer or guest who speaks at length is kept in full. Remaining students are numbered again from Student 1. Tutorials, practicals, labs, seminars, events, and meetings keep every speaker. The draft uses the same lecture cut, so the recording is readable the same day.

Nothing is thrown away. The header says how many words were left out, and every turn stays in the JSON as `all_turns`.

Lectures already on disk stay as they are. To apply the same cut to them, without transcribing again:

```sh
./transcribe_meetings.py --questions --dry-run
./transcribe_meetings.py --questions
```

The first line only lists what would change. The files the second one replaces are kept in `Meetings/Replaced/questions/`, and Markdown you edited is skipped.

Until the accurate pass, speakers stay as the draft labelled them. Draft vs Final is the badge under the title.

## Correct a paragraph

Open the lecture on **Lectures**, point at a paragraph and click the pencil beside it. A right click on the paragraph and **Lecture → Correct Paragraph…** (⌘E) do the same. Type the right words, then press Return or **Save**. Esc leaves the paragraph as it was. The recording can play while you type (⌥⌘P).

The new text goes into the `.md`, the `.srt` and the `.json`, and into the copies in the course folder. In the `.md` only that paragraph's line changes, so what you wrote there by hand stays. Clicking a word still plays it: words you did not touch keep their times, and new ones share the time of what they replaced.

- **Undo:** press **Undo** on the card that appears, or ⌘Z. Later, right-click the paragraph and choose **Put Back What Lectern Heard**.
- **The accurate pass keeps your correction.** Only the words you changed are carried over. The rest of the paragraph is what the accurate pass heard, which may be better than the draft. It does not matter whether you save before the pass, while it runs, or after it. If the accurate version says something else at that place, Lectern does not guess. It keeps your correction in the JSON and tells you above the transcript. The draft with your correction stays beside it as `.fast.*`.
- **Maths:** you correct the words as they were said, such as `x squared`. The formula is made again from them.
- **`[unclear]`:** delete the mark when you have listened and the sentence is right. Leave it, and it stays.
- **Not in the app:** a paragraph can't be deleted, split or joined, and study notes are not written again after a correction.

### Add the word to the class's word list

When you replaced a misheard term, the card also offers it to the class's word list, so that later lectures get it right. It shows the exact line, such as `Fourier: fury a`, and adds nothing until you click. Lectures you already have stay as they are.

- **Not offered:** a sentence you rewrote, a change of punctuation or capitals, another form of the same word, and one ordinary word for another ("there" for "their").
- **An ordinary word is never offered as a mishearing.** Where "fury" stood for "Fourier", the card offers only `Fourier`, because every later "fury" would be replaced too. With several ordinary words, such as "for year", it warns you and lets you choose.

## Slides, marks, and notes

### Slide markers

If you attached a PDF or PowerPoint deck to that recording (**Add slides…** while it is running, or later on the lecture), Lectern matches the lecture against those pages first. The files sit beside the audio as `<name>.slides/` and `<name>.slides.json`, and move with the recording into `Processed/`. An attached deck is matched on the fast draft as well as the accurate pass.

Otherwise the accurate pass matches the lecture, two minutes at a time, against every page of the course's PDFs. It looks in `Slides/`, `Resources/`, and `Other/` beside the class's `@folder` (`~/School/MATH101/Slides/`). If there are none, or the class has no `@folder`, it uses the PDFs saved from Canvas in `Meetings/Canvas/<class>/`. Syllabi, schedules, and other admin files are skipped. Wherever the lecture moves on to another page, it puts a line like `▸ Slides: class17preclass.pdf p. 9 · Rotational Kinematics` above that turn.

Words that every lecture of the class uses ("notes", "example") do not count, and a lecture needs two strong matches before it gets any markers. A lecture whose slides are not in its course folder and has no attached deck gets none, rather than wrong ones.

PDF and PowerPoint decks both work, and nothing has to be installed for them. A PDF that is damaged, needs a password, or holds only pictures (a scan) gives no markers. The extracted text is cached in `~/Library/Caches/meeting-transcriber-slides/`. A deck that cannot be read is left out, the others still count, and it is tried again the next time. When the accurate model is Qwen3-ASR or a cloud client, it also gets the distinctive words of an attached deck as hints; Cohere takes none. A cloud client gets 40 terms in all, and the class's word list comes first. Attach or remove a deck after the transcript exists and Lectern rewrites the markers from the turns already in the JSON (`./transcribe_meetings.py --slides lecture.json`).

### Chapter breaks

After the accurate pass, a heading is cut at a long pause, about every few minutes, with no language model. The `.md` gets a line like `## 12:34`. Slide markers stay when a course PDF matches. A lecture whose slides are not in the course folder still gets these breaks.

The nightly pass also adds them to older accurate transcripts that have none, from the turns already in the JSON, without transcribing again. To do that now:

```sh
./transcribe_meetings.py --chapters --dry-run
./transcribe_meetings.py --chapters
```

### Marks

A mark made while recording is its own line in the `.md` (`**Mark** [mm:ss]: didn't follow`) and the `.srt` (`Mark: didn't follow`, in time order with the speech cues). The three marks are **Didn't follow**, **This matters**, and **Deadline**. See [Recording](recording.html).

### Study notes

Study notes are `<name>.notes.md`, copied to the course folder next to the transcript. They stay off unless you turn on **Write study notes** in **Settings → General**. Then every lecture of 10 minutes or longer in a class with an `@folder:` line gets them after the accurate pass, or on an [Intel Mac](intel.html) after the night's transcript. Lectern asks Claude (`claude -p`, Sonnet, your claude.ai login) to turn the transcript into notes, using only what it says, with words that were probably misheard marked (?):

- a summary; key terms with the definitions given in class; formulas in LaTeX;
- **logistics** (deadlines, tests, labs, what to prepare, room or time changes), each with the words used and when they were said;
- questions students asked and the answers; Anki cloze cards (`{{c1::…}}`).

At most 4 lectures are done per run. Logistics also go into `Meetings/notices.json`. Those from lectures of the last 7 days send a notification. Claude gets the whole transcript with its speakers' names and times, the slide markers, the class's name, the name of the folder its course folder is in, and the lecture's date and time (or its name, without a date), never the audio. A 50-minute lecture takes about 25 s.

To write the notes that are still missing now:

```sh
NOTES=1 ./transcribe_meetings.py --notes --limit 4
```

Unticking the box turns notes off. What leaves the Mac is on [Privacy](privacy.html).

### Two recordings of one lecture

Two recordings of one lecture (the menu bar app and a file you dropped in, say) are recognised after the accurate pass: the same class, with an `@folder:` line, at least 10 minutes each, similar lengths, overlapping by at least half the shorter one.

The clearer one (more words a minute that the accurate pass read itself) stays in the course folder. The other is marked an alternate: a line in its header, and no notes. Its copy leaves the course folder, but it stays in `Meetings/Transcripts/`. The list of lectures shows **Second recording** on that row.

## Files on disk

Each lecture has `<name>.json` beside `<name>.md` and `<name>.srt`, in `Meetings/Transcripts/` (unsorted) or `Meetings/Transcripts/<Class>/`. When the class has an `@folder`, the current `.json`, `.md`, `.srt`, and study notes are also copied there. See [Classes and word lists](classes.html).

- Read `<name>.json`. It is always the newest version of the lecture.
- Skip `<name>.fast.json`. It is the draft, kept for comparison after the accurate pass replaced it.
- Other `.json` files in those folders (`<name>.marks.json`, `notices.json`, …) are not transcripts. A transcript is the file that has `schema_version` (or, before version 1, `turns`).
- `Transcripts/index.json` lists the current lectures. Other tools can read it instead of walking folders.
- While a lecture is still recording, `Meetings/live-draft.json` is the live handoff.

Until the accurate pass finishes, `<name>.json` is the fast draft. After that pass, the draft is kept as `<name>.fast.md` / `.fast.json` / `.fast.srt` and `<name>.json` is rewritten with the accurate text.

After processing, originals move to `Processed/`. Files that fail move to `Failed/`, and **Activity** says why.

**Show file** (the folder icon above the transcript) lists the files that belong to that lecture and are still on this Mac: the transcript, the recording, notes, subtitles, JSON, and the copy in the course folder. Each item shows its path; pick one to reveal it in Finder.

Lectern rewrites a transcript in place: once when the accurate pass finishes, and again after a rename or a redo, and whenever somebody changes it in Lectern. An update of Lectern does not rewrite finished text; the nightly run only adds missing chapters and formulas. Tools should key their own records on `id`, not on the file name. The contract is on [Transcript format](format.html).

## Copy, share, and subtitles

To use a transcript in another app:

- **Copy** (the page icon) puts its Markdown on the clipboard, or the notes' Markdown while the notes are showing.
- **Share** (the arrow icon) hands the `.md` file to the share menu (Mail, Messages, AirDrop, Notes, and so on).
- Dragging a row out of the list drops the transcript's `.md` file into Finder, an editor, or a chat. A recording with no `.md` drags its JSON.

To hand several lectures of a class to Gemini Notebook, ChatGPT or Claude at once, see [Study tools](study-tools.html).

Copying a selection in the transcript writes the speaker and timestamp with the text, as `**Instructor** [00:00]: …`.

You also get `.srt` subtitles. The `.srt` is shorter than the Markdown: one sentence or clause per cue, at most 7 seconds. A mark is a cue of its own, in time order with the speech.

While a lecture is still recording, the same tools can read `Meetings/live-draft.json`. That file has the words drafted so far. Speakers and turns wait for the full recording.

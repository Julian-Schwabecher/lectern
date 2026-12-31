# Import recordings

Bring lectures over from Otter and the other transcription apps.

Lectern's own transcript stays the source of truth. Imported text is kept beside it for pairing, dates, keywords, and comparison. The export folder is not rewritten. If the export has audio, Lectern re-transcribes it on this Mac.

A plain recording with no companion transcript can be dropped anywhere on the main window. See [Recording](recording.html). How a filed lecture is named is on [Transcripts](transcripts.html).

## Transfer / Import

**Settings → Integrations → Transfer / Import**.

1. Leave **Source** on **Automatic**, or pick the app if the guess is wrong. Automatic reads the file names and the transcript.
2. Drop a folder or zip on **Drop an export here**, or click **Choose…** and pick a folder, zip, or set of files.
3. Check the preview: detected source, each lecture's date, audio, and transcript, and any unmatched files.
4. **Skip** a row to leave it out. **Include** puts it back.
5. Click **Import**. Lectern copies the files into the Inbox and starts the usual transcription.

Lectern puts a transcript and a recording together when their names say so, such as `Calc.m4a` and `Calc_transcript.docx`, or when a folder you import has one recording and one transcript. If it can't tell, it does not guess: the transcript is shown as a lecture of its own, marked **no audio**, or as unmatched. A plain text file without times counts as a transcript only when its name says so: call it `Week 1_transcript.txt` and drop it again. To join the two, pick the transcript with **Pair transcript…** in the recording's row. **No transcript** in the same menu takes one away again, and it can then be given to another recording.

What is left out is listed under the lectures with the reason: a summary, a chat, a file that can't be read, or a recording Zoom has not finished.

If the export has audio, Lectern re-transcribes it, and the original text is kept beside our transcript. If it only has text, the imported text becomes a lecture you can still file and read, and the assistant says there is no audio to re-transcribe. Audio with no transcript is a normal Inbox recording.

Speed is about 80 s per 47-minute lecture on an M3, so 10 hours of audio takes roughly 20 minutes.

### If something can't be imported

The rest of the export is imported all the same. The report under the preview names each file that failed and the reason, such as `no words in Week 1.vtt`, and a transcript that failed is moved to `Meetings/Failed`. **Activity** lists it there. To try again, put it right and drop it on **Transfer / Import** once more. Text without a recording that waits in the Inbox and fails later gives a notification with the reason.

When a recording fails, its transcript goes to `Meetings/Failed` with it. It follows when you click **Try again** on **Activity**, or move the recording back into `Inbox/`.

## Supported exports

The assistant recognises:

- Otter.ai
- Descript
- Rev
- Fireflies.ai
- Notta
- Trint
- Sonix
- Happy Scribe
- Temi
- MacWhisper
- Microsoft Word, OneNote, and Microsoft Teams
- Zoom
- Google Meet and Google Recorder
- Grain, tl;dv, and Fathom, when the export is a normal audio plus transcript bundle

Otter exports look like this. Other apps pair the same way, including repeats with ` (1)`:

```
Calc_otter_ai.mp3        Calc_transcript.docx        Calc_summary.txt
Calc_otter_ai (1).mp3    Calc_transcript (1).docx    Calc_summary (1).txt
```

Transcripts can be `.txt`, `.md`, `.docx`, `.doc`, `.rtf`, `.srt`, `.vtt`, `.sbv`, `.json`, or `.csv`.

<span id="zoom"></span>

### Zoom, Teams, and Google Meet

You don't have to rename anything, and you can import many meetings at once.

- **Zoom on your computer** gives the files of every meeting the same names, such as `audio_only.m4a` and `meeting_saved_closed_caption.txt`. Drop the meeting's folder, or the folder with all of them. Each lecture is named after its folder: `2026-09-25 14.10.33 Statics` becomes `2026-09-25 14.10 Statics`.
- **Zoom's cloud recordings** have Greenwich time (GMT) in their names. Lectern turns it into this Mac's: `GMT20260925-181000_Recording.m4a` becomes `2026-09-25 14.10` in Toronto. The title is the name of the folder they are in.
- **Teams** and **Google Meet** put the date and time into the name of the recording. Lectern uses both. The clock time inside a Teams Word file is Greenwich time too, so Lectern takes only the day from it, as it was on this Mac.

When a meeting has several transcripts, Lectern takes the one with speakers and times. In a folder of its own, a recording keeps your notes when they have its name or none of their own, such as `notes.docx`. Beside a recording that has a transcript, `Bio notes.txt` stays a text of its own.

### Smart glasses {#smart-glasses}

What you can bring over depends on what the glasses' app lets you export:

- **A transcript**, such as one from Conversate on the Even Realities G2: export it as DOCX or TXT. Lectern does not read PDF transcripts. If the text has no times in it, put `transcript` in the file's name, such as `Calc_transcript.txt`. Without a recording, the text becomes the lecture, and there is nothing to play or transcribe again.
- **A video**, such as one from Ray-Ban Meta: drop the MP4 or MOV on the main window, and Lectern transcribes its sound. These glasses stop a video after a few minutes, so record a whole class on the Mac.

For which microphone Lectern uses while you wear them, see [Recording](recording.html#smart-glasses).

### Speakers and times

When there is a recording, Lectern labels the speakers and measures the times itself. In a lecture that is only text, both come from the imported transcript. When it has none, Lectern does not guess:

- Without speakers, everything is `Speaker 1`. When only some of it has a name, the rest is `Unknown Speaker`.
- Without times, they are estimated from the number of words.
- In your own notes, `Newton: F = ma` or `Theorem 3: …` stays a line of text. A name before a colon counts as a speaker when it comes back later in the text, or when the name of the file says that it is a transcript.

## Dropping files into the Inbox

You can still drop files straight into `Meetings/Inbox` (the default is `iCloud Drive/Meetings/Inbox`). The transcriber pairs a recording with its companion files by name. A transcript without a recording, and the files of Zoom on your computer, need **Transfer / Import**.

If the files are already on the Mac, you can skip the iCloud upload and [run the script by hand](settings.html#running-a-script-by-hand):

```sh
./transcribe_meetings.py ~/Downloads/otter/
./transcribe_meetings.py --from zoom ~/Downloads/zoom-export
./transcribe_meetings.py --preview-import ~/Downloads/otter/
```

Automatic is the default. `--from` takes a source such as `otter` or `zoom`. Transcripts still land in `Meetings/Transcripts`, and the originals are not moved. What is in a zip, or in a Zoom folder, is copied into the Inbox first and ends up in `Processed`. `--preview-import` prints what would be paired.

A recording whose file name contains the class name or an `@match` name (`Calc_otter_ai.mp3`) is filed into that class. See [Classes and word lists](classes.html).

## What Lectern keeps

For each recording, the transcriber:

- pairs it with its companion files by name (`Calc…` ↔ `Calc…`, `(1)` ↔ `(1)`)
- names the output by the date and time in the file's name, or else by the date in the transcript, for example `Transcripts/Calculus/2026-09-25 Calculus.md`
- saves the original text next to ours, as `….otter.txt` and `….otter-summary.txt` for Otter, or `….import.txt` for the other apps
- adds Otter's "SUMMARY KEYWORDS" for that lecture to the vocabulary for that run
- moves the recording and its companion files to `Processed/<Class>/` when they came through the Inbox

When the class has an `@folder`, Otter's summary is copied to the course folder with the transcript. Lectern does not rewrite the export you dropped or chose.

Read the imported lecture under **All Lectures**, or under its class in the sidebar, like any other transcript. See [Transcripts](transcripts.html).

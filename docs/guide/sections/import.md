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

The transcriber matches a transcript to its recording by file name, such as `Calc.m4a` and `Calc_transcript.docx`. If the preview shows a transcript as unmatched, rename it that way and drop the export again. **Pair transcript…** joins the two in the preview only: under another name, the text stays in the Inbox unused.

Lectern still transcribes the audio. The original text is kept beside our transcript.

If the export has audio, Lectern re-transcribes it. If it only has text, the imported text becomes a lecture you can still file and read, and the assistant says there is no audio to re-transcribe. Audio with no transcript is a normal Inbox recording.

Speed is about 80 s per 47-minute lecture on an M3, so 10 hours of audio takes roughly 20 minutes.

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

### Zoom

Zoom gives the files of every meeting the same names, such as `audio_only.m4a` and `meeting_saved_closed_caption.txt`, and those two do not pair. Rename both after the lecture first, for example `2026-09-25 14.00 Calculus.m4a` and `2026-09-25 14.00 Calculus_transcript.txt`. Import one meeting at a time.

## Dropping files into the Inbox

You can still drop files straight into `Meetings/Inbox` (the default is `iCloud Drive/Meetings/Inbox`). The transcriber pairs companion files by name, the same way Transfer / Import does.

If the files are already on the Mac, you can skip the iCloud upload and [run the script by hand](settings.html#running-a-script-by-hand):

```sh
./transcribe_meetings.py ~/Downloads/otter/
./transcribe_meetings.py --from zoom ~/Downloads/zoom-export
./transcribe_meetings.py --preview-import ~/Downloads/otter/
```

Automatic is the default. `--from` takes a source such as `otter` or `zoom`. Transcripts still land in `Meetings/Transcripts`, and the originals are not moved. `--preview-import` prints what would be paired.

A recording whose file name contains the class name or an `@match` name (`Calc_otter_ai.mp3`) is filed into that class. See [Classes and word lists](classes.html).

## What Lectern keeps

For each recording, the transcriber:

- pairs it with its companion files by name (`Calc…` ↔ `Calc…`, `(1)` ↔ `(1)`)
- names the output by the export's date when it finds one, for example `Transcripts/Calculus/2026-09-25 Calculus.md`
- saves the original text next to ours, as `….otter.txt` and `….otter-summary.txt` for Otter, or `….import.txt` for the other apps
- adds Otter's "SUMMARY KEYWORDS" for that lecture to the vocabulary for that run
- moves the recording and its companion files to `Processed/<Class>/` when they came through the Inbox

When the class has an `@folder`, Otter's summary is copied to the course folder with the transcript. Lectern does not rewrite the export you dropped or chose.

Read the imported lecture under **All Lectures**, or under its class in the sidebar, like any other transcript. See [Transcripts](transcripts.html).

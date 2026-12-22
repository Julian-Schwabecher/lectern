<!--
  Writer: this file is the source for first-recording.html.
  Fill the headings, remove the waiting note, then run:
    python3 tools/build_docs.py
-->

# First recording

Record one short lecture from the menu bar and read the draft.

Install Lectern and finish [Set up…](install.html) first. A first recording can be a few sentences spoken at your desk. Classes, Canvas, and a timetable can wait until that first draft exists.

## Before you record

Many schools require the instructor's permission to record a class, and some courses forbid uploading course material to AI services. Check your school's and your instructors' rules before you record.

Keep the lid open for a microphone recording of a class in the room. A MacBook cuts its built-in microphone when the lid closes, so Lectern stops and saves that recording.

With AirPods or another headset connected, Lectern still records from this Mac's microphone, or from a USB desk mic if one is plugged in, so the room is captured. **Today** names the microphone it will use.

The first **Record** asks for microphone access. Allow it when macOS asks. If access was denied, Lectern opens **System Settings → Privacy & Security → Microphone** and does not start. Turn Lectern on there, then try **Record** again.

## Record

1. Click the microphone in the menu bar, or open Lectern from the Dock.
2. Choose **Record**. In the window, the red **Record** button is on **Today**, and in the toolbar of every other page. If a class is on now, that names the recording. The menu beside the button lists the classes on the schedule.
3. Allow the microphone the first time.
4. Leave the lid open. While recording, the menu bar shows a red dot and the elapsed time. **Today** shows the sound arriving, and the words as they are transcribed.
5. Speak for a short stretch, then choose **Stop & save**. **Today** has the same button. On another page, the toolbar button with the running time stops and saves.

The file lands in the Inbox, and the draft starts. **Activity** in the sidebar shows that draft while it runs, and a card at the top right says when the transcript is ready.

If the menu bar shows `⚠ no audio`, or the status says `No audio is reaching the mic: is the lid closed or the input muted?`, check the lid and the input, then record again.

Other ways to capture a lecture, including system audio and a dropped file, are on [Recording](recording.html).

## Read the draft

The fast draft usually appears within minutes. An hour of lecture comes back in about a minute and a half, with who spoke.

1. Open Lectern. When the top-right card says the draft is ready, choose **Open**, or go to **All Lectures** or the class in the sidebar.
2. Pick the recording. It has a **Draft** badge until the accurate pass replaces it.
3. Read the speaker-labelled transcript. A first draft labels voices **Speaker 1**, **Speaker 2**, and so on.
4. If the audio is still on this Mac, click **Play**, click a word to start playback from that word, or click anywhere on the timeline.

The draft is the fast pass. Overnight, while the Mac is plugged in, a second pass rereads the lecture. Where that pass is unsure, the draft's wording stays and is marked `[unclear]`. After that pass, a course recording with one main voice is labelled **Instructor** and **Student 1**, **Student 2**, …. On a lecture, a student is kept only when they ask a question. How the two passes work is on [How transcription works](pipeline.html). Reading, search, and copy are on [Transcripts](transcripts.html).

The transcript file is also in the Meetings folder you chose in Set up…, under `Transcripts/`.

## After the first transcript

Add your classes so the next lecture can be named, reminded, and filed. A class is a word list.

Copy a file from [`examples/vocab/`](https://github.com/Julian-Schwabecher/lectern/tree/main/examples/vocab) into `iCloud Drive/Meetings/Vocab/` (or the Meetings folder you chose), rename it to the class (`Calculus.txt`), and edit its `@match:` line to the names you use on your calendar (`Calc, MATH101`). **Settings → Integrations → Canvas** can write those word lists from an access token.

Give Lectern a timetable from the calendar or an uploaded schedule so it can remind you to record. See [Classes and word lists](classes.html) and [Schedule and reminders](schedule.html).

# Lectern test suite

This folder holds the schedules and lecture recordings used to test Lectern.

- `parser-db/` is the schedule corpus: photos, PDFs, `.ics`, CSV, HTML, JSON, and plain text, with the classes Lectern should keep from each one.
- `shared/` holds cases that the Mac app and Lectern for Windows have to answer alike: an account's sealed records, the classes in a calendar, and which classes were recorded. Its README says how to add one.
- `lectures/` is the YouTube lecture corpus: catalog, attribution, class word lists, and a fetch script that writes two-minute clips.
- `canvas/` is a mock Canvas (`serve.py`) with two classes and their documents, used by `app/selftest.sh`.
- `slides/locked.pdf` is a one-page PDF that asks for a password (it is `x`).
- `check_transcript.py` holds the transcript JSON to its schema in `docs/schema/`. With no arguments it is the check `app/selftest.sh` runs.

Build the app, fetch the lecture clips, then run the suite:

```
app/build.sh --build-only
python3 app/testdata/lectures/fetch.py
python3 app/testdata/run.py
```

`run.py` checks every schedule case, then checks that each lecture clip is readable, files under its class when the recording is named after that class, and sits on the lecture-week timetable. `--transcribe` also runs the fast pass on three clips. `--transcribe-all` does every clip.

The fast app self-test is still `app/selftest.sh`. The suite here is the larger corpus.

The test bed runs those checks and the rest of the suites, each case in its own sandbox. `app/testbed/README.md` says what it covers:

```
app/testbed.sh --list
app/testbed.sh
app/testbed.sh parser
```

Programmatic flow and UI checks, isolated from the installed app:

```
app/uitest.sh
app/uitest.sh flow ~/Desktop/lecture.m4a
app/uitest.sh ui
app/uitest.sh speed
```

`flow` plays the file through the same recorder path as the microphone, saves the Inbox m4a and sidecars, then runs the fast pass. `ui` clicks through the window off screen and writes pictures. `speed` times those clicks.

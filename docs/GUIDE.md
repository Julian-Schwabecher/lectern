# Lectern: the full guide

The same documentation in pages, with search, is at
<https://lecternrecord.app/guide/>. Those pages are built from
`guide/sections/*.md`. The build does not read this file, so the two are kept in step by hand:
[How to change those pages](guide/README.md).

The [README](../README.md) is the short version. This is everything: how each part works, every
setting, and the measurements behind the defaults.

Record on your MacBook, from the menu bar (the microphone, or this Mac's audio)
or the terminal, or drop in an audio file. The same Mac transcribes it with
speaker labels whenever it's awake. (An Intel Mac does that only at night: see
[On an Intel Mac](#on-an-intel-mac).)
Recording, transcription and speaker labelling all run on the Mac. By default the Meetings
folder is in your own iCloud Drive, so iCloud syncs the audio and the transcripts to your other
devices. **This Mac only** in Set up… puts them in `~/Documents/Lectern` instead, which stays off
iCloud unless iCloud syncs your Documents folder. With **Another folder**, they are wherever that
folder is: in a Dropbox or Google Drive folder, that service gets a copy. After a change of
folder, what is already transcribed stays in the old one, and Lectern shows only what is in the new
one. To see your old lectures in Lectern again, move the files from each old folder (`Transcripts`,
`Processed` and so on, but not `Vocab`) into the folder of the same name in the new one. If Finder
finds a folder with the same name there, such as a class's, don't choose **Replace**: that deletes the new one with
everything in it. The lectures can take about ten minutes to show up. Then look at the word lists in
the new `Vocab` folder: if your own words are missing, copy your old lists over them. Apart from that
folder, the audio leaves the Mac only if you name a GPU machine in Settings → General (`ACCURATE_HOST`):
then the accurate pass runs there, and the audio goes there over SSH. A cloud client
in **Settings → Models** is the other way audio can leave: the pass you assign it to is
sent to that API, and speaker labels still run on this Mac. The
[link to your iPhone and iPad](#recordings-from-your-iphone-or-ipad), which can't be turned on in
0.0.22 yet, will store data in your private iCloud database, whichever recordings folder you chose.

Two optional steps call out, and both are off unless you tick them on the Claude page of
Settings → General: sorting a recording into its class with Claude Haiku (`CLASSIFIER=haiku`: about
1,000 words of the transcript and a short description of each class go to Claude through the
Claude Code CLI, `claude -p`, and only for recordings whose folder and file name don't already
name a class), and study notes (`NOTES=1`: the whole transcript goes to Claude). The guide's
[Privacy page](guide/sections/privacy.md) lists what goes with each. With the defaults, sorting uses
the timetable and word lists alone and nothing leaves the Mac. That holds for imported transcripts
too. (In 0.0.18, an imported transcript whose title named no class could go to Claude with the box
unticked, if Claude Code was installed. That is repaired.)

**Settings → Integrations → Canvas** is another optional call: the access token goes to your school's
Canvas, and Lectern reads your classes and their documents to write the word lists.
The documents stay beside your recordings, in the folder you chose. A Google Calendar sign-in of
Lectern's own (**Google Calendar…** in Schedule, with a Google client of yours) asks Google for your
calendars and their events, read-only. Calendars in the macOS Calendar app need no such sign-in.

A PDF or PowerPoint deck you attach to a recording stays beside that recording. Lectern
reads it as extra context for that lecture. The files are not sent to Claude.

<p align="center">
  <img src="images/pipeline-detail.png" width="960" alt="Detailed Lectern pipeline: capture, live Nano draft, fast pass with sorting into a class, Qwen naming and pyannote speaker labels, overnight hold, then the accurate pass.">
</p>

```
MacBook ──record──▶ PCM CAF (readable while the class is still going)
                       │  every ~90 s: draft that stretch at full speed, then sleep
                       ▼
                    Stop → Inbox .m4a  (launchd notices new files, or checks every 10 min)
                                          ▼
                    Mac: cached words, or Cohere Transcribe 2.0 Nano if there is no cache
                           + pyannote community-1 or Nemotron 3 (who spoke when)
                                          │
                                          ▼
                    iCloud Drive/Meetings/Transcripts/<name>.md  (+ .srt, .json)
```

On Apple Silicon, models run on the Neural Engine through [FluidAudio](https://github.com/FluidInference/FluidAudio).
On an Intel Mac they run on the processor through [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx).
Lectern downloads them in the background after the first launch's two questions. No Hugging Face
token needed.

**Lectern runs on a Mac.** It is built around one MacBook that records and transcribes. A recording
from another device can be copied into its Inbox: see [iPhone and iPad](#iphone-and-ipad).

## Install (once, on the Mac)

Lectern needs macOS 14 or later. This is for a Mac with Apple Silicon (M1 or later). If Apple menu → About This Mac
shows an Intel processor, take the download under [On an Intel Mac](#on-an-intel-mac) instead.

Download [Lectern.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg), open it, and drag **Lectern** into **Applications**. Open that copy.

The first time, macOS says that Lectern was downloaded from the Internet and asks if you want to open it. Click
**Open**. Apple checks each release for malware (notarization). Lectern 0.0.21 and earlier were not notarized, so macOS
blocks an old download of those: get the current one.

The first launch asks two questions: where recordings go, and which model. A short walkthrough then shows how
Lectern works, while its private Python and ffmpeg and the models download. You can record meanwhile.

To build from source, with Swift 6.3 or later (Xcode 26.4 or its Command Line Tools, on macOS 26.2):

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

A copy you build yourself can't have the [link to your iPhone and iPad](#recordings-from-your-iphone-or-ipad):
iCloud lets in only an app signed by the developer account that owns the storage. Its switch is disabled.

`install.sh` has no options. It builds the app:
- checks for the Command Line Tools
- builds the FluidAudio CLI (the draft and speaker labels) into the app, except on an Intel Mac
- builds **Lectern.app** and installs it to `~/Applications`. It is the Dock app and the menu bar,
  and the transcriber is inside it
- starts Lectern, now and at every login. Its first launch asks the two questions, then walks through the timetable, a recording, the draft, sorting and the overnight pass.

The app does the rest. It puts a private Python 3.12 and static `ffmpeg`/`ffprobe` in
`~/Library/Application Support/Lectern/runtime`; Homebrew and the system Python are left alone. Once those are
there and you have said where recordings go (or clicked **Not now**), it loads two launchd agents,
`com.$USER.meeting-transcriber` (the draft) and `.nightly` (the accurate pass), for that folder. They run the private Python
(`~/Library/Application Support/Lectern/runtime/python/bin/python3`), never the `python3` on PATH, and send nothing
to Claude unless you turn that on. The watchdog, `com.$USER.meeting-transcriber.watchdog` (see below), comes with them.
After the second question the app downloads the models you chose.

A released Lectern checks `https://julian-schwabecher.github.io/lectern/appcast.xml` (on an Intel Mac `appcast-intel.xml`) about once
an hour and downloads a newer GitHub release by itself. It installs when Lectern quits; after about a week without
that, a window offers it. **Check for Updates…** in the Lectern menu checks immediately and can install at once. The relaunch then waits until the current recording has been saved.
The update prompt shows that version's release notes, and an up-to-date check can open the
full notes. Write those notes in `docs/releases/<version>.md` first.
`app/release.sh 0.0.12 11` builds `Lectern-0.0.12.zip` and `Lectern-0.0.12.dmg`, and the same for Intel Macs (`Lectern-Intel-0.0.12.zip`, …), has Apple notarize them, signs the zips with the Sparkle
key in the login keychain, and adds that version and its notes to `docs/appcast.xml` and `docs/appcast-intel.xml`. It needs a Developer ID (see
[NOTARIZING.md](https://github.com/Julian-Schwabecher/lectern/blob/main/app/NOTARIZING.md)). Without one, `app/release.sh --not-notarized 0.0.12 11` makes a release with the ad-hoc
signature, as up to 0.0.21. If Apple takes too long to answer, `--continue` goes on later with the same build. Then commit `app/Info.plist`, both feeds,
`docs/releases/`, and `README.md` and the pages in `docs/` if it changed their download links, push that commit to the branch `mac-tests/<version>` and wait for the Mac tests, publish both zips and all four DMGs on the GitHub
release `v0.0.12` with its tag on that commit (`--target`), and push the same commit to `main` and to the branch `website` last
(`git push --atomic origin HEAD:main HEAD:website`). Pages serves `website`, so the new feeds are there only once the files are. The private key stays in the keychain; the public key is `SUPublicEDKey` in the app.

`install-agents.sh` only builds FluidAudio. Lectern.app points the agents at the pipeline in its own bundle, and
does so again at every launch. An agent that already exists keeps its settings.

Everything else is a choice in the app (the **Lectern** menu, or **Settings → General**):
- **Set up…**: the first launch's two questions again. Where recordings go, and which model, with a
  switch on the same page that wakes this Mac at 1:30 for the more accurate pass. The switch is off
  until you turn it on, and that pass runs only while the Mac is awake and plugged in. After a change of folder,
  what is transcribed already stays where it is, and a draft there stays a draft. New recordings go in the new folder.
  Recordings that still wait, and those that failed, move there with their slides, and the word lists are copied if that folder has none. If something
  can't be moved, the window says how many recordings stayed, and where. For a folder on a disk that isn't connected, the page asks you to connect it. Classes from before the change are no longer
  listed as missed, because their recordings are in the old folder. A pass that a cloud client does stays with it, and the page names that client. Everything else starts at its default.
- **Downloads** run in the background, at the first launch and whenever a choice needs something new:
  Python and ffmpeg (80 MB), the draft model and speaker labels (about 550 MB), then the accurate pass's tools
  (`install-accurate.sh`: mlx-audio in `~/Library/Application Support/Lectern/venv`, in the exact versions that
  `accurate-tools.txt` names; tools that work already stay as they are), the model that names
  lectures, and the accurate model. Those three don't come with **Draft only**, nor when a GPU machine does the accurate
  pass. With a cloud client they do, so this Mac can take that pass over. Until the first two are here, and until the
  question about the folder is answered, recordings and imported files wait in the Inbox. `Lectern's Python is missing.` means
  that this Python is still to come: the model list, slides, imports and **Run now** for the accurate pass work once it is here.
  Where this Mac makes the accurate version itself, **Run now** also needs the tools of the overnight pass, which come after the draft model.
  A download that fails is tried again by itself and goes on where it stopped. Downloads stop when
  Lectern quits, and go on at the next launch. On a hotspot or in Low Data Mode the overnight model waits for
  another network. **Download now**, under the walkthrough and beside that line on **Today**, fetches it at once, and so
  does choosing another model in **Set up…** or another accurate model in **Settings → Models**. The overnight pass
  itself waits the same way and never starts that download on a hotspot. **Today** says what is missing. After **Not now**
  only Lectern's own tools come, and the draft model once something is recorded; there is no accurate pass until the
  questions are answered or a model is picked in **Settings → Models**.
- **Help → How Lectern works…** plays the walkthrough again. It changes nothing.
- **Settings → General** has the rest: when to transcribe, a GPU machine, the same wake, Claude,
  where class times come from, and word lists from course files. A change counts at once, and
  what it still needs downloads in the background.
- **Advanced settings…**: speaker labels, sorting thresholds, Claude's models and timeouts, the
  GPU machine's folder, the watchdog's thresholds. See [Settings](#settings).

Re-running `install.sh` is safe: it refreshes the program paths in an existing agent and applies the
choices in `setup.json` again. What else is set in the agent stays.

The log is in `~/Library/Logs/meeting-transcriber.log`. On a new Mac nothing is
processed until Lectern's tools have arrived; **Today** says what is still downloading. After that, no `processing` lines
while recordings sit in `Meetings/Inbox` means the agent isn't starting: check
`launchctl list | grep meeting-transcriber`.

### On an Intel Mac

Download [Lectern-Intel.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern-Intel.dmg).
It records, reminds, files and searches by day, and transcribes from 1:00 to 7:00, while the Mac is awake and plugged
in. There is no live draft and no draft after class. It updates itself from a feed of its own.

- **Each night:** plug the Mac in, leave the lid open, and leave it awake or let it wake at 1:30 (Set up… asks).
  With the lid shut it has not been tested. A recording that has begun may finish after 7:00. What didn't get its
  turn waits for the next night, and so do imported files, imported text and drafts by a cloud client.
- **At once:** a file given on the command line, `./transcribe_meetings.py ~/Downloads/lecture.m4a`, at any hour.
- **One pass**, with Parakeet v2, for English only, with word times and `Speaker N` labels. Tools (105 MB), speech
  model (662 MB) and speaker labels (33 MB) are about 0.8 GB together.
- **Not there:** the accurate pass and what comes with it, which is chapters, the list of questions, the
  Instructor/Student labels, `[unclear]` marks, the audio rating, slide markers from the course folder, and the check for two recordings
  of one lecture. A GPU machine or a cloud client assigned to the accurate pass brings them. Nor is there a topic in a
  lecture's name, unless study notes give it one. Word lists replace only the misheard versions they list.
- **Study notes work** once they are turned on, from the night's transcript, for a class with an `@folder:` line.
- **Speed:** on GitHub's Intel Mac (i7-8700B, a desktop processor) 20 minutes of sound took 160 to 223 s to transcribe,
  the speakers of a 90-minute recording 429 s, and a 5-minute recording 177 s from start to end. Five hours should take
  1 to 3 hours there. A laptop has not been measured, nor has the accuracy on lectures.

The page [Lectern on an Intel Mac](guide/sections/intel.md) says the same with more detail.

### If something stops: the watchdog

`watchdog.sh` runs every 30 minutes and posts a "Lectern needs a look"
notification when:
- an agent of the pipeline (`meeting-transcriber`, `.nightly`, and on older installs
  `voicememo-import` and `voicememo-sync`) isn't loaded or its last run failed. Exit 78 means launchd could not
  start the program at all, as in the 2026-10-13 outage;
- the fast pass hasn't finished a run for an hour (`STALE_MINUTES`) while the Mac has been
  awake;
- the fast pass or the accurate pass is running but has got nowhere for 6 hours, counted while
  the Mac is awake. Until that run ends, no new recording gets a draft, or no draft gets its
  accurate version. Restarting the Mac ends it;
- a recording has sat in `Meetings/Inbox` for over 2 hours (`STUCK_MINUTES`), or a day longer where it waits for the night;
- a lecture (2 minutes or longer) is still a fast draft after 3 days (`DRAFT_DAYS`): leave
  the Mac open and plugged in overnight, or run the accurate pass by hand (below). When a
  cloud client does that pass, the message names it. If the overnight model isn't on this Mac
  yet, the message says that instead. With the accurate pass off, or **Fast drafts only** in
  Settings → General, no draft is late;
- the transcriber says what stops it: macOS doesn't let it open the recordings folder, its
  speech model isn't on this Mac yet, the cloud client can't be reached or refuses its key, or the disk is full;
- the recordings folder has been opening for more than half a minute. macOS may be asking whether
  python3 may open it (below).

A problem has to turn up on two checks in a row before it notifies, so the first check
after a wake doesn't fire before the transcriber has caught up. After that it repeats at
most every 6 hours (`REPEAT_HOURS`), drafts once a day. Every finding is also a
`watchdog:` line in the log.

The watchdog uses only zsh and system tools, so it keeps running when Lectern's Python
is missing. macOS doesn't let zsh under launchd into iCloud Drive (`Operation not permitted`),
so the transcriber writes what's in the Inbox and which transcripts are drafts to
`~/Library/Caches/meeting-transcriber.status` after every run, and the watchdog reads that.
The file going stale is itself a warning.

When the transcriber can't open the recordings folder, it leaves `Transcripts/index.json`, the list of
lectures, as it was, and skips the accurate pass, so that finished work waiting on a GPU host or from a
cloud client is not taken for that of deleted drafts. When it can't make the folder, the log says
`cannot make …` and why: macOS keeps it closed (see below), or its disk is not connected.
While a disk is not connected, Lectern can't show the lectures on it. They are back once you connect it.

- `./watchdog.sh --dry-run` prints what is wrong right now, without notifying.
- `./watchdog.sh --install` (re)loads only the watchdog, without re-running `install.sh`.

The app and its transcriber are two programs, and macOS can ask about the recordings folder for
each: once for Lectern, once for python3 (it may be shown as python3.12). Click **Allow** for both.

While the question about python3 is open, nothing is transcribed. After half a minute **Today** says
`macOS may be asking whether python3 … may open` your folder. Look for the question, also behind
other windows. After **Allow** the same run goes on, with every recording that waits. If there is no
question, the folder is only slow to open, for example on a disk that was asleep or while iCloud
fetches it.

If **Today** says `macOS does not let the transcriber open …`, or the log shows `Operation not
permitted` on that folder, open System Settings → Privacy & Security → Files & Folders and turn on
the folder for python3 (it may be shown as python3.12). If it is not listed there, or that does not
help, go to Full Disk Access next to it, click **+**, press Command-Shift-G, paste
`~/Library/Application Support/Lectern/runtime/python/bin/python3`, press Return, and click
**Open**. You don't have to restart anything. The transcriber tries again when you go back to
Lectern, and every 10 minutes.

If **Today** says `meeting-transcriber is not loaded`, look in System Settings → General → Login
Items & Extensions. If Lectern's background jobs are off there (they may be shown as python3), turn
them on: Lectern leaves them off until you do. Then quit Lectern and open it again. It loads its
background jobs when it opens.

## Recording

**Tip for better speaker labels:** put the headcount in the name, e.g.
`Game night (5 people)`. The transcriber reads `N people`, `N speakers` or `Np`.

### Lectern.app (Dock and menu bar)

The app icon is a glass lectern on a warm tile: a desk, a column and a base plate,
each white at a different opacity. **Settings → General → App icon** shows the colour in use; open
it for the nine colours: Amber (the one it ships with), Coral, Red, Plum, Indigo, Teal,
Green, Navy and Graphite. Each comes on a light tile and on a dark one, where the lectern
takes the colour. **Appearance** under the colours is Light, Dark, or on macOS 26 and
later Automatic: dark when macOS shows its own icons dark (System Settings → Appearance →
Icon & widget style).

The colour shows in the Dock and the app switcher while Lectern is open. Finder and
Launchpad keep the Amber icon: they read the icon file inside the app, and changing that
file would break the signature that the microphone permission and the updater rely on.
With macOS's Clear or Tinted icon style, the Dock shows Lectern's own icon in that style,
whatever colour is chosen.

The drawing is `app/icon/lectern.svg`, with its colours named once at the top;
`lectern-32.svg` is the same mark without rims and shadows, for the smallest size.
`app/icon/palettes.tsv` lists the colours. `app/icon/make_icon.sh` renders the committed
`Lectern.icns`, `docs/images/icon-256.png` and `app/icon/tiles/`: every colour, light and
dark, once on the tile of macOS 11 to 15 and once on the rounder tile of macOS 26 with its
glass edge drawn in, because the Dock shows an icon a running app sets exactly as given.
To add a colour, add a row to `palettes.tsv` and run the script.

A mic icon in the menu bar. Click it → **Record** starts at once, or **Record for class ▸**
names it after the class. That list is the classes on the calendar, or on an uploaded schedule,
written to `class-list.json` when the schedule is read. If a class or known event is on now,
that names the recording. Otherwise the transcript is named from what was said, and a course
recording is filed by the class. **One-off recording**, on the status menu and in the
class menu on **Today**, starts a career fair, a guest talk, or anything that isn't a class. The file lands in
`Inbox/One-off/` unless a known event is on now, so the transcript is never sorted into a
course. The first one-off writes `Vocab/One-off.txt` with `@noclass`. After a named event
has been recorded, a calendar title that names it gets the same record reminder as a lecture.
**Record system audio** is a separate mode: it records one app, not the
microphone and not the whole Mac mix, so a class in a browser or a call on
headphones lands in the same Inbox. Lectern asks which app to capture. While either mode is recording, the icon turns into a red
dot with the elapsed time; system audio also shows `Mac` beside the time, and the
menu names the mode. **Settings → Menu bar** can hide Lectern from the menu bar, change the idle icon, turn the red dot or the time off, and open **Customize menu…** to edit which commands the menu offers. Click → **Stop & save** and the file lands in `Inbox/`, where
the transcriber picks it up within minutes. While recording, the menu also offers
three marks: **Didn't follow**, **This matters**, and **Deadline**. Each mark is a
timestamp written beside the audio as `<name>.marks.json`. The idle menu is
otherwise **Record**, **Record system audio**, **Record for class**, **One-off recording**, **Open Lectern** and **Quit**.
Schedule, settings, folders, the log and running the accurate pass by hand are in the app.

**Open Lectern** opens the app. The sidebar has **Today**, **Schedule** and **Activity**, then
the lectures: **All Lectures**, one row per class with its colour and how many there are, and
**Unsorted**. Right-click a class to change its **Colour**, or to give it an **Icon** in place of the dot. Search is in the toolbar, and so is the red **Record** on every page but **Today**,
which has its own. In the toolbar, Record's arrow lists the classes, and it turns into **Stop**
while recording. Everything you set once is in **Settings**, at the bottom left of the window
or under **Lectern → Settings…** (⌘,): a window with six panes: **General**, **Recording**, **Menu bar**, **Models**, **Dictionary** and
**Integrations**. On macOS 26 and later the sidebar, toolbar and buttons are Liquid
Glass; older macOS gets the same layout in the previous look. **File → Record**
is ⌘R, and only works while Lectern is the front app. **Settings → Recording → Hotkeys** can set a
global shortcut that starts a microphone recording while another app is in front; the same
shortcut stops and saves if a recording is already running. The status
item stays **Record**, **Record system audio**, **Record for class**, **One-off recording**, **Open Lectern** and **Quit**.

- **Today:** one card to record with, then the day's classes. The card names the class that is
  on, or says what is next. The class is a menu (another class, **New recording**, or **One-off
  recording**), and the menu under it picks the microphone or one app on this Mac. While a
  lecture records, the card shows the running time, the sound arriving as moving bars, the three marks
  (⌥⌘1, ⌥⌘2, ⌥⌘3) and the words as they are transcribed. **Add slides…** attaches a PDF or
  PowerPoint deck to that recording, and **Stop & save** ends it. Under the card, a class that
  was recorded opens its transcript, and one that ended with no recording offers **Add
  recording…**, for a classmate's file. A class still in progress, or one whose recording is
  still running, is not counted as missed. A problem `watchdog.sh --dry-run` finds (the same
  check that notifies) is a line at the top of the page.
- **Schedule:** the week, each class in its own colour. Click a class that was recorded to open
  its transcript; a dashed outline is a class with no recording, and clicking it adds one. The
  arrows move between last month and the next two weeks. Below the week are **Missed** (slots
  that ended with no recording), the **Class list** (each course with its code, weekly times and
  rooms), and **Timetable**, which says where the class times come from. Drop a photo, PDF or
  calendar file on the window, upload or paste one, or go back to the calendar.
  **Clear schedule** forgets the upload and the class times: no reminders until you upload
  or paste a schedule, or choose **Use calendar** (the calendar isn't read in the meantime).
  A successful import shows the lecture schedule and the classes it detected. The start of classes and the end of classes can be set there. Click a cell to correct a lecture the photo got wrong, or to add one it missed; **Add a lecture…** takes any other day and time. Corrections are kept beside the upload, so a calendar keeps its breaks and later classes. After that window closes, **Show** on the **Lecture schedule** row opens it again.
  **Google Calendar…** connects Google Calendar and can add a repeating event as a lecture of one class, even when the event title is not one of that class's `@match:` names.
- **Activity:** what is processing now (the live draft, the fast draft, the accurate pass,
  and jobs on a GPU host), what is waiting in the Inbox or for the accurate pass, and
  what failed. A running draft or accurate pass lists its steps, such as transcribing,
  labeling speakers, and writing the transcript. The accurate pass's row says where and when it
  runs, or that it is off, and **Run now** starts it by hand; with a GPU host set and no cloud client on
  the accurate pass, that starts the nightly agent, which knows the host. After **Run now**, a line on the
  page says that the pass is running and, when it is done, how it ended: how many drafts it replaced, that
  it had no recording for a draft, or why it did not start.
  **Last run** is when the accurate pass last ran. While a draft is running, a card at the
  top right of the window names the current step; when the draft transcript is ready,
  that card offers **Open**. **Report a problem…** at the bottom, also in the **Help** menu
  beside **Suggest something…**, opens a form on GitHub in your browser, with the version of Lectern and, for a
  problem, macOS, the chip and the memory filled in. Nothing is posted until you submit it.
- **All Lectures:** every recording, newest first, under Today, Yesterday, Last 7 days, and then
  by month, including unsorted ones. A class in the sidebar lists only its own. Pick a lecture to
  read it in the window: speakers, times, slide lines and marks.
  **Transcript** and **Notes** take turns in the same place; Notes is there when study
  notes exist. The buttons beside them are icons; hold the pointer over one to see its name. **Add slides…**
  attaches a PDF or PowerPoint deck to that recording, or **Slides…** adds another file
  or removes the deck. Spoken maths
  such as “x squared” or “a plus b all squared” is shown as notation. If the audio file is
  still on this Mac, a player sits above the text: play, 15 seconds back or forward, the speed,
  and a timeline with the chapters, your marks as dots, and in blue where a student speaks. A time
  in the transcript jumps there, and clicking a word plays from that word. **Contents** (⌃⌘C)
  lists the chapters, your marks, and the questions students asked; click one to go there.
  Copying a selection writes the
  speaker and timestamp with the text, as `**Instructor** [00:00]: …`. Click a speaker's name to
  change it. To [correct a paragraph](#correct-a-paragraph), point at it and click the pencil, or press ⌘E. **Show file** lists the files that
  belong to that lecture and are still on this Mac: the transcript, the recording, notes,
  subtitles, JSON, and the copy in the course folder. Each item shows its path; pick one
  to reveal it in Finder.
  Search (⌥⌘F) looks in titles, classes and the words that were spoken, and shows the sentence
  it found; **Edit → Find in Transcript…** (⌘F) searches the open one.
  The line under the title says **Draft** or **Final**.
  Draft is the fast pass's text, which the accurate pass replaces when it runs; Final means
  the accurate pass wrote it, so no later pass replaces it. [On an Intel Mac](#on-an-intel-mac), the
  night's transcript is Final, unless a GPU machine or a cloud client does the accurate pass. To use a transcript in another app:
  **Copy** (⇧⌘C) puts its Markdown on the clipboard, or the notes' Markdown while
  the notes are showing. **Share** (the arrow icon) hands the `.md` file to the share menu
  (Mail, Messages, AirDrop, Notes and so on). Dragging a row out of the list drops the
  transcript's `.md` file into Finder, an editor or a chat; a recording with no `.md` drags
  its JSON.

  **Hand Over Lectures…** puts several lectures of a class into one `.txt` for Gemini Notebook,
  ChatGPT or Claude. It is in the right-click menu of a class and of a lecture, in the
  **Lecture** menu, and beside the search field on the lecture pages. Pick the class, the dates
  and the lectures, then drag the file out, or use **Save…** or **Share…**. Each lecture starts
  with its class, date and title, and keeps its times, marks and slide markers. Drafts are
  marked. Recordings without a transcript, and lectures of these dates that you didn't pick,
  are listed at the top. **One file per lecture** makes one `.txt` for each, without that list. A file that would
  come near the 500,000 words Gemini Notebook takes is split between two lectures. The
  transcripts themselves are not changed. These tools run in the cloud, and some courses
  forbid uploading; a note says so before the first file. Lectern itself sends nothing. The
  steps for each tool are in [the guide](https://lecternrecord.app/guide/study-tools.html).

Drop audio or video anywhere on the window to put it in the Inbox, or choose it with **File →
Add Recording or Timetable…** (⌘O); a photo, PDF, or calendar file is read as a timetable.
Attach lecture slides with **Add slides…**, not by dropping a PDF. The Transcripts and Inbox
folders and the log open from the **File** menu.

In **Settings**:

- **Dictionary:** one dictionary per class. Each class's terms live in
  `Meetings/Vocab/<Class>.txt`, which is the list a lecture of that class uses
  when it is parsed. The pane shows the terms Lectern gathered as wrapping chips
  grouped by source: Canvas documents, a syllabus, or a hand-edited word list.
  **Language** is what the class's lectures are in: see [Languages](#languages).
  **Refresh from documents** reads that class's Canvas
  files, syllabus, or `@sources:` folder and adds new terms. **Open word list**
  opens the same file so it can still be edited by hand.
- **Models:** a marketplace of draft and accurate models, with a pair recommended
  from this Mac's memory, macOS, and GPU host. **Naming scheme** picks Current,
  a strict default, or a custom name built from course code, class, date, lecture
  number, and a 2–6 word topic. **Lecture naming** can download
  Qwen3-0.6B, which reads a transcript on this Mac and writes a short topic.
  **On this Mac** lists every download
  and its size, and can remove unused ones. See [Models](#models).
- **Integrations:** **Transfer / Import** brings lectures over from Otter, Descript, Zoom, Teams,
  and the other transcription apps. Pick the source or leave it on Automatic, drop the export,
  check the preview, then import. **Canvas** takes the school's address and an access token (Canvas: Account → Settings →
  New Access Token), lists the classes that token can see, and writes a word list per class
  from the syllabus, files and pages. A word two classes share is left out.
  The class list can collapse. **Remove** drops a Canvas course that is not a class. **iPhone and iPad**
  has one switch, off until you turn it on, for [recordings and class times](#recordings-from-your-iphone-or-ipad).
- **Recording:** the audio input, its volume, recording quality, the microphone mode, **Soften my typing** (off by default: a second copy for
  playback, with the clicks of your own keys turned down), a global shortcut that starts a
  recording, whether this Mac asks to record when a class starts,
  how long after the start it asks (10 minutes by default), and **Naming scheme**
  for lecture names. **Edit naming scheme…** opens an editor where the name is a string: type static text and drag in blocks such as Date or Content. **Automatic** uses this
  Mac's microphone, or a desk mic, while AirPods are connected. A named input is used
  until it is unplugged. Quality is Compact (64 kbps), Standard (96 kbps) or High
  (160 kbps).
- **Menu bar:** show Lectern there or not, its icon, the recording
  display, and **Customize menu…** for the idle and recording menus.
- **General:** **App icon** (the
  colour in use, which opens to the nine colours, light or dark), **Rerun onboarding…**, when to transcribe and on which machine
  (**Transcription**), **Claude**, **Classes**, **Set up…**, **Advanced settings…**, **Factory reset…**, and the folders. **Rerun onboarding…**
  plays the first-launch walkthrough again, like **Help → How Lectern works…**. **Factory reset…** asks first, then puts
  every setting back to how Lectern shipped. Recordings, transcripts, word lists,
  downloaded models, and the recordings folder stay. It first turns off the link to your iPhone and iPad.

The menu says while the last recording is being saved. It has no other status line. A message that needs seeing, such as unsaved recordings, no
microphone access, no permission to record system audio, a failed save, a disk that is almost full,
Voice Isolation, or a recording cut short by the lid, appears as a ⚠ item that opens the app.

`app/build.sh` builds the app, installs it to `~/Applications` and opens it. Options:

- `--login` also starts it at every login;
- `--when-idle` waits for a recording in progress to finish first;
- `--build-only` compiles and signs, and installs nothing.

Installing quits the running app, which would end a recording in progress, so
`build.sh` refuses to install while a recording file is open unless given `--when-idle`.
Leftover files from a crash do not count as a recording in progress.
While recording, the menu bar shows a red dot and the elapsed time in red (the
colour is baked into the symbol; a tinted template image came out black on the
dark menu bar). **Settings → Menu bar** turns the red dot and the elapsed time
on or off separately. With both off, a recording still shows the red mark, and the menu still has
**Stop & save**. The same page can hide Lectern from the menu bar, pick another
idle icon, and edit the menus: drag buttons from **Available buttons** onto the
**Idle menu** or **While recording** preview, drag to reorder, and drag a button
off the menu (or use **Remove**) to take it away. The two previews share one
order. **Stop & save** stays on the recording menu even if every other item is
off. If **Open Lectern** is off the menu, the Dock icon and the app window still
open Lectern.

The first **Record** asks for microphone permission. macOS asks once more after the update to 0.0.22,
the first notarized version. Later updates should not ask again, but a copy you rebuild yourself can. **Record system audio** asks for Screen & System Audio Recording (macOS uses that setting
for system audio; Lectern saves only the audio, not the screen). If permission
was denied, Lectern opens that Settings pane and does not start. The Mac won't
idle-sleep while recording. Lectern never starts either mode on its own. While
a recording is running, the menu bar shows the red dot when that display is on.

A microphone recording uses the input chosen on **Today** or in **Settings → Recording**;
it is the same choice. **Automatic** picks the input: this Mac's built-in microphone when AirPods, smart glasses or another headset is
connected, so a class in the room is captured, or a USB or Thunderbolt desk
mic when one is plugged in. A named input is used until it is unplugged.
AirPods stay the system default for playback and for other apps. Display glasses on USB
(XREAL, VITURE, RayNeo, Rokid) are known by name and count as a headset, not as a desk mic. **Today**
names the microphone Lectern will use. Input volume and quality are in
**Settings → Recording** too.

**Closing the lid ends a recording from this Mac's own microphone.** A MacBook disconnects
it in hardware when the lid closes, so anything recorded after
that would be digital silence. The app checks the lid once a second while that
microphone is recording (`AppleClamshellState`) and, when it closes, stops and
saves to the Inbox exactly as Stop & save would. With the lid closed, such a recording does
not start. A USB or Thunderbolt microphone and system audio go on for as long as the Mac stays
awake. Further guards:
- quitting Lectern, logging out, restarting or shutting down saves the running recording first; at
  the end of a session as a larger `.caf`, because there is no time to convert it;
- a recording that was stopped is saved in the background, and the next one can start at once.
  Quitting waits for it. During the next recording, at the end of a session and after a crash it
  is saved when Lectern opens again;
- if the Mac goes to sleep, either recording is stopped and saved first;
- when the lid, sleep or an unplugged microphone ended a recording and its class is still on,
  Lectern asks to record the rest, under the same class, once you are back at the Mac;
- while it records, Lectern needs about 0.4 GB an hour on the startup disk. **Today** says how much
  still fits when that is less than a lecture, and with less than 20 minutes left the menu bar does too;
- after 10 s of absolute silence (`averagePower` below `-100`: muted or wrong
  microphone, closed lid, or nothing playing in the chosen app) Lectern shows a
  silent warning. The status text says `No audio is reaching the mic: is the lid
  closed or the input muted?` for a microphone recording, `No audio is coming
  from …` when the microphone delivers nothing at all, or `No audio is playing in …` for system audio. When the recording display is on, the menu bar shows
  `⚠ no audio`. Silent spans are still written into the capture sidecar. There
  is no alert sound.

**Voice Isolation can lose the lecturer.** macOS has a microphone mode for each app: Standard,
Wide Spectrum or Voice Isolation. Voice Isolation is made for calls: it keeps the voice nearest to
the Mac and filters out everything else. In a class that can remove the lecturer, who is across the
room. When it is on while the microphone records, **Today** and the menu bar say so, and **Microphone mode…** on **Today** opens
the choice. **Settings → Recording → Microphone mode** shows the mode and opens the same choice.
Pick Standard or Wide Spectrum. Lectern cannot pick it for you, and on some versions of macOS the
choice is only there while something records.

Keep the lid open while this Mac's own microphone records.

Self-tests (not run by `app/build.sh`; run them after changing the app): Lectern
started with a `--selftest…` or `--uitest…` argument stays out of the way: no visible
window, no Dock or menu bar icon, no focus taken, no sound. Never test with a copy
started without one of them.
- `Lectern --selftest <folder>` records 3 s into that folder and quits:
  record → stop → save works and the menu thread stays free (the first version
  froze its own menu while recording).
- `Lectern --selftest-lid <folder>` simulates a lid close 2 s in; the
  status file must say `stopped because the lid was closed`.
- `Lectern --selftest-system-audio <folder>` writes the same `.m4a` the
  Inbox expects, checks that system audio records one app and does not use the
  lid-close rule, and with `LECTERN_TEST_CAPTURE=1` records a few seconds of
  that app when permission is already granted.
- `Lectern --selftest-marks <folder>` records, places the three marks, and
  stops; `<name>.marks.json` beside the saved audio must hold those marks.
  `<name>.capture.json` beside the same file must name the mode, input,
  bitrate, volume, and silent spans.
- `Lectern --selftest-slot <folder>` records a made-up MATH101 lecture and
  stops; `<name>.slot.json` beside the saved audio must hold that class slot.
- `Lectern --selftest-mic-input <folder>` checks which microphone a lecture
  would use: Automatic prefers the built-in mic over AirPods and smart glasses, a USB desk mic
  wins, and a Settings choice of AirPods is kept. It also checks how the microphone
  modes of macOS are read. Nothing is recorded.
- `Lectern --selftest-menubar <folder>` writes what the menu bar shows idle
  and while a recording is drawn, including with the recording display off, the
  status item hidden, another icon, commands left off the menu, or a saved order.
  `menu.txt` is the idle menu, `menu-recording.txt` is the recording menu, and
  `menu-order.txt` is the saved membership.
- `Lectern --selftest-hotkey <folder>` stores and reads the global start-recording
  shortcut, dumps what Settings shows, and checks that a taken shortcut keeps the
  previous one. It does not need a real keypress.
- `Lectern --selftest-transcript <json> <out>` writes each transcript word and
  the time a click on it would start playback from, and the text a copy of a
  selection would put on the pasteboard.

#### Recovering an unsaved recording

A recording in progress lives in `~/Library/Application Support/Lectern/` until Stop moves it
to the Inbox: a `.caf` for the microphone, which Stop converts to `.m4a`; for system audio an
`.m4a`, plus a `.live.caf` with the same sound for the draft. If Lectern or the Mac crashes,
the sound up to that moment is still there. The next time Lectern opens, **Today** lists the
recording: **Save** brings it into the Inbox under its proper name, with its marks, class and
slides. A recording that could not be saved is listed there too, with the reason and **Try again**,
and Lectern tries again by itself each time it opens. A cut-off `.m4a` whose `.live.caf` was saved
stays on the list until you click **Move to Trash**.

By hand:

1. In Finder, choose **Go → Go to Folder…** and paste `~/Library/Application Support/Lectern`.
2. Find the file that starts with `meeting-` and ends in `.caf`. For system audio that is the
   `.live.caf`; the `.m4a` beside it will not open.
3. Rename it like Lectern's own recordings, for example `2026-11-04 14.10 Calculus.caf`. The
   name gives the transcript its date, time and class.
4. Move it into `Meetings/Inbox/`. It is transcribed like any other recording.
5. When the transcript is there, delete what is left of that recording. The `.m4a` of system audio
   stays on the list on **Today** until it is gone.

If the disk is full when you stop a system-audio recording, Lectern saves the `.live.caf` by itself,
up to the moment the disk was full. The `.m4a` stays in the folder, because it can hold a little
more. When you don't need that, delete it.

If only the `.m4a` is left: it has all the sound but no index, so players and `ffmpeg` refuse
it ("moov atom not found"). `tools/recover_aac.c` can rebuild it. Put the file in Downloads as
`broken.m4a`, then paste this into Terminal. If macOS offers to install its command line tools,
accept, and paste it again when they are installed.

```sh
cd ~/Downloads
curl -LO https://raw.githubusercontent.com/Julian-Schwabecher/lectern/main/tools/recover_aac.c
curl -LO https://github.com/FreewareAdvancedAudio/faad2/archive/refs/tags/2.11.4.tar.gz
tar xf 2.11.4.tar.gz
cc -O2 -w -DHAVE_STDINT_H -DPACKAGE_VERSION='"2.11.4"' -Ifaad2-2.11.4/include -Ifaad2-2.11.4/libfaad -o recover_aac recover_aac.c faad2-2.11.4/libfaad/*.c
./recover_aac broken.m4a 61440 fixed.aac
"$HOME/Library/Application Support/Lectern/runtime/bin/ffmpeg" -i fixed.aac -c copy fixed.m4a
```

`61440` is where the sound starts in the file. The tool walks the raw AAC frames with a decoder
and should print `errors 0` and about the length of the lecture. Then rename `fixed.m4a` and
move it into the Inbox as above. Homebrew's faad2 cannot do this since version 2.12: the tool
then prints `frames 1 (0.0 s = 0.0 min)`.

### Mac: terminal

`record-meeting` is a small recorder for Terminal. It is in Lectern's source code, not in the
app, and uses the `ffmpeg` that Lectern installed, or one from Homebrew. In the source folder:

```sh
./engine/record-meeting "Game night (5 people)"
```

Press **Ctrl-C** or **q** to stop and save, or close the window. `./engine/record-meeting --list` lists the microphones, and
`MIC=2 ./engine/record-meeting "Game night"` records with number 2. The file goes to the Inbox of the
folder you chose in Lectern, unless `MEETINGS_DIR` names another one. If it can't be saved there,
the last line says where the recording is.

Or save a QuickTime or Voice Memos recording into the Inbox folder. Any
common audio or video format works: m4a, mp3, wav, mp4, mov, and so on.

### Discord calls

Record with the [Craig bot](https://craig.chat). It gives one track per
person, and you can drop the mixed file into the Inbox.

### Recordings from your iPhone or iPad

> **Not in Lectern 0.0.22 yet.** The switch for this is there but can't be turned on, and the iPhone and iPad app isn't out. It is planned for a later update.

**Settings → Integrations → iPhone and iPad** has one switch, **Recordings and class times**,
off until you turn it on. While it is off, Lectern makes no call to iCloud for it at all.

While it is on, a recording from your iPhone or iPad waits in your private iCloud database until this
Mac has it. Lectern looks when it opens, when the Mac wakes, when it comes to the front, and about
every 2 minutes, only while Lectern is open. **Check now** looks at once. It puts the recording in the
Inbox (a one-off in its own folder there), with its class and marks, and it is transcribed like any
other recording. When the audio is safely in the Inbox, it is deleted from iCloud. The state of the
recording (taken, being transcribed, draft, final, or failed with the reason) and its transcript go
back through iCloud. They are updated when the accurate pass finishes, or when the lecture is
transcribed again or renamed. The card shows when iCloud last answered, the recording on its way, and
how many wait in iCloud.

This Mac also sends your classes through iCloud: their names, times and rooms, including those from
Google Calendar, from the first day of last month to 8 weeks ahead, and whether it has a recording of
each. An event that is not a class is sent the same way once it has a word list of its own, with
`@noclass`. It sends them when they change, and otherwise once a day. They go one way: change classes on
this Mac. If a calendar can't be read, the classes that were sent last stay. **Clear schedule** empties
them.

- Turning it off removes this Mac and its class times from iCloud. Recordings that still wait stay in iCloud, and
  transcripts already sent stay until you delete the lecture on your iPhone or iPad. Recordings this
  Mac already has stay on it.
- After a change of the recordings folder, new recordings go to the new folder's Inbox. The link
  doesn't use iCloud Drive, so it doesn't matter whether that folder is in it.
- If another Apple Account is signed in on the Mac, the link turns itself off and the card says so.
  Turn it on again to use the new account's iCloud.
- With two Macs that have it on, one of them takes each recording. Each sends its own classes.
- A copy you build yourself can't have it: the switch is disabled there. It takes a build that is
  signed for it.

**What is stored** in your private iCloud database:

- A recording that waits for this Mac: the audio with its file name, start time and time zone,
  length, class slot in the timetable, and marks. This Mac deletes it once it has the recording.
- Then its state and the transcript (JSON), written by this Mac with a number that stands for this
  Mac, until you delete the lecture on your iPhone or iPad.
- This Mac's name and when it was last seen, written at most once a day. This Mac deletes them when
  you turn the link off.
- The classes on your timetable: names, course codes, times and rooms, also those from Google Calendar
  and the other calendars Lectern reads, and whether this Mac has a recording of each. An event that
  is not a class is sent the same way once it has a word list of its own. With them, the
  names of your word lists and the names on their `@match:` lines, but not the words in them, nor the
  timetable's own text or file. This Mac deletes them when you turn the link off.

It takes up your iCloud space, and Lectern's makers can't read it. Apple holds it as it holds
your other iCloud data: encrypted in transit and on Apple's servers, with Apple holding the keys. If
you use Advanced Data Protection, all that says something about you or your classes is end-to-end
encrypted, and Apple can't read it: the audio, the transcripts, file names, start times, lengths, the
class, marks, this Mac's name, and your classes and one-off events with their times and rooms. What stays readable is how big a recording is, how far it is, when
that changed or a Mac was last seen, and the numbers that stand for recordings and Macs.

To delete all of it, get the recordings that still wait onto this Mac first, turn the link off, then
open **System Settings → your name → iCloud → Storage** (**Manage…**) **→ Lectern** and delete it. If
the link is still on somewhere, that device writes its part again. Recordings that still wait are lost
when you delete, unless your iPhone or iPad still has them.

If you ever reset the encrypted data of your Apple Account, nobody can read what was there before.
Lectern then deletes it and starts again. What is on this Mac stays.

**When it does not work**, the card says **The link does not work now**, with what is wrong:

- No network, or iCloud doesn't answer: Lectern tries again by itself, and nothing is lost.
- Not signed in to iCloud on this Mac: sign in under System Settings.
- iCloud is not allowed on this Mac, by a profile or Screen Time: lift that restriction, or ask
  whoever manages this Mac.
- Your iCloud storage is full: this Mac can't answer your iPhone or iPad, so it takes no new recordings
  from iCloud either. They stay there. Free up or buy storage, and the link goes on by itself.
- This Mac's disk is full, or the recordings folder can't be reached, on an unplugged disk, say: the
  recordings stay in iCloud until there is room, or the folder is back.
- iCloud isn't set up for this build of Lectern: update Lectern.

If a recording doesn't arrive, check that Lectern is open and the switch is on, look whether the card
says that one waits, click **Check now**, and check that your iPhone or iPad and this Mac use the same
Apple Account.

### Record reminder

Ten minutes after a lecture is due to start (10 past the hour), your Mac asks
whether to record it. Tutorials count only for classes that ask for them;
labs, office hours and the like are left out.

- **Schedule: your calendar, or a file you upload.** A new Lectern has no class times. After **Use calendar**
  on the Schedule page, it reads the next 14 days of the calendars in the macOS Calendar app (iCloud, Google, Exchange:
  whatever you've added there; macOS asks for access the first time) at launch and every 6 hours, so a class you move or
  cancel is followed. An event counts only for a class that has a word list. A new Lectern has none, so upload
  a timetable or write the list first; a class you have recorded once has one. The event's title is one of its `@match:`
  names, like `Calc` or `MATH101` (a lecture; `Calc Lecture` too), or that plus
  `Tut`/`Tutorial` (a tutorial, kept only when the class's vocab file has
  `@remind: lectures, tutorials`). `Calc Lab`, `Physics Practical`,
  `Calc Office hours`, all-day and cancelled events don't. The recording is named
  after the class, not after the event (Calc → Calculus). An event that is not a class
  counts once it has a word list of its own, `Vocab/<name>.txt` with the line `@noclass`,
  and keeps its own name. The last schedule is cached in
  `~/Library/Application Support/Lectern/classes.json`; if the calendar
  can't be read, the cache stays. If Calendar access was refused, Today and Schedule say so: allow Lectern in
  System Settings → Privacy & Security → Calendars. Ended slots from this calendar month and the previous
  month stay in `past-classes.json`. After a slot ends with no matching recording,
  Today and Schedule list it as missed. A recording
  matches by the `<name>.slot.json` file beside it, or by start time and class name. Inbox,
  failed, and unsorted files still count. Classes from before the day Lectern was first opened on this Mac
  are not listed, unless you already had recordings from then.
  - Alternatives: **Google Calendar…** under **Timetable** can sign in to Google directly. That
    needs a Google client on this Mac: the one of a
    [Google Calendar MCP](https://github.com/nspady/google-calendar-mcp) in
    `~/.config/google-calendar-mcp/` (`GOOGLE_CALENDAR_MCP_DIR`), or your own as
    `google-oauth.keys.json` in `~/Library/Application Support/Lectern/`. Once you are signed in
    there, or in that MCP, Lectern reads only that Google account and no longer the Calendar app.
    Class names are matched on its primary calendar, and **Add as lecture** makes a repeating
    event on any of its calendars a lecture of one class. That button has no effect on events of
    the Calendar app: put their title on the class's `@match:` line instead.
    `CANVAS_MCP_URL` can name an MCP server with a
    `class_schedule` tool. Lectern asks it only when it takes the class times from a calendar, cannot read that
    calendar, and has no schedule yet. A new Lectern does not read the calendar, so choose **Use calendar** first.
  - **Or upload one.** **Open Lectern**, and the first picture of the first launch's walkthrough, take a
    photo or screenshot, a PDF, an `.ics`, a `.csv`, a `.json`, or plain text. Lectern looks for a
    class next to a start time: a course code (`MATH101`, `MATH 1300`, `MATH-1300-01` or `Math 101`),
    or a name from a class's `@match:` list, before its room. Labs, practicals, studios, seminars, workshops
    and tutorials you didn't ask for are left out. A code that is also a building (`BA 101`, `MS 205`) is read as a room
    in a picture or in text; an `.ics` with the room in a field of its own keeps them apart, when the title starts with the code.
    Days can be written `Monday`, `Mon`, `MWF`, `MoWeFr` or `T/Th`, and hours `14:00`, `2-3 pm`, `9-9:50`, `9:00-9:50` or `1100-1215`;
    a first and a last day beside them (`08/24/2026 - 12/11/2026`) are when the class begins and ends. A Workday export saved as `.csv`,
    a weekly grid saved as `.csv` or copied from a spreadsheet, and the class list copied from a PeopleSoft site work too, and so do lists with the class on one line and its days, hours and
    room below it, or each time above its class. Or type a line for each class (`Mon 10:00 MATH101`),
    copy the lines, and click **Paste schedule**. The next 14 days are kept, or the first two weeks of a term that is still ahead,
    and the file is read again every 6 hours, so a
    weekly timetable moves forward and later dates in a term list come up on their own. A class
    without a word list gets one with its first recording (`Vocab/MATH101.txt`), so its lectures have a folder of their own. The
    lecture schedule opens as soon as the file is read; in the walkthrough, **Check the week…** opens it. On that window you can set the start
    of classes and the end of classes. Reminders wait until the start, and the uploaded schedule
    stops after the end; the next term's timetable starts without those dates. Click a cell to correct a lecture the photo got wrong, or to add one it missed;
    **Add a lecture…** takes any other day and time, and a course that is not in the list is typed. Corrections are kept beside
    the upload, which stays as it was: a calendar keeps its breaks, its classes of every second week and those that start later,
    and a lecture you add ends with the timetable's own. The next import starts without them.
    After that window closes, **Show** on the **Lecture schedule** row under **Timetable** opens it
    again. If the timetable itself changes, upload it again: Lectern keeps going through the copy it
    saved. While an upload is loaded it replaces the calendar; **Use calendar** forgets it and goes
    back.
    **Clear schedule** forgets the upload and the class times: no reminders until you upload or paste a
    schedule, or choose **Use calendar**. You can also drop a timetable anywhere on the window to upload it. Ten minutes into each
    class, a banner asks you to record it.
  - **Canvas.** Paste the school's Canvas address and an access token in **Settings → Integrations**.
    **Connect** checks the token and lists your active classes. **Make word lists** then
    pulls each class's syllabus, files and pages onto this Mac and writes
    `Vocab/<course code>.txt` with `@match` names and the terms that appear in only that class.
    **Settings → Dictionary** lists those terms. Canvas writes terms only, with no misheard versions,
    so with the default Cohere models these lists help Lectern sort recordings but don't change the
    words of a transcript. Add the misheard versions you see after a colon. Canvas doesn't write an
    `@folder:` line either: add one if you want Instructor and Student labels.
    The documents themselves stay in `Meetings/Canvas/<class>/` (PDFs in `Slides/`, the rest in
    `Resources/`). The token is kept in
    `~/Library/Application Support/Lectern/canvas-token.json` (readable only by you), and only
    after Canvas accepts it. A failed Connect leaves the URL and token in the fields. Disconnect
    asks first, then forgets the token. Word lists already written stay. Canvas courses stay
    on the Canvas card; Class list keeps the timetable names. **Remove** on a listed course
    drops one that is not a class. Check classes will not bring it back. Its Canvas files, and
    a word list for that course, are deleted. Transcripts stay.
- **Mac.** From 10 to 17 minutes after a class's start (the 10 is a
  setting in **Settings → Recording → Record reminder**, which can also turn this off), if you've used the Mac
  in the last 2 minutes, the lid is open (or the input works with it closed), the screen is unlocked and nothing is
  recording, a banner in the top-right corner asks "Record the MATH101
  lecture?". **Record** starts recording under the class's name; **Not
  now**, or ignoring it, skips. It makes no sound, doesn't take the keyboard
  from your notes, and closes by itself at the end of the window or when a
  recording starts. Each class is asked about once. (It's the app's own banner,
  not a system notification.)
- Log lines start with `record-reminder:` in `~/Library/Logs/meeting-transcriber.log`.
- Tests: `app/build.sh --build-only && app/selftest.sh` (schedule parsing on
  `app/testdata/`, the reminder windows, December → January, the reminder's decisions
  with a stand-in, the real banner opening and closing, the settings, and the
  status window on a made-up pipeline).
  The larger corpus is `python3 app/testdata/lectures/fetch.py && python3 app/testdata/run.py`:
  more schedules in `app/testdata/parser-db/`, and short clips of public YouTube
  lectures in `app/testdata/lectures/`. `--transcribe` also runs the fast pass on a few clips.
  `--selftest-status <folder>` draws that window with the real data, with no mic,
  to `<folder>/status.png`.
  `app/uitest.sh` plays a saved audio file through the mic recorder, checks the
  Inbox file and sidecars, then clicks through the window off screen and writes
  pictures and timings.
  `app/testbed.sh` runs all of these and more, each case in its own sandbox: the
  pipeline on whole recordings with stand-ins for the models, the watchdog and the
  install scripts, the recorder when the lid closes or the app dies, and every page
  of the window. `app/testbed/README.md` says what each suite covers and how to add
  a case.
  GitHub runs the test bed on two of its own Macs and three Linux machines for `main` and for every pull
  request that is ready for review and changes something they read (`.github/workflows/mac-tests.yml` says how to start it
  for another branch), so it need not run on yours: `gh run watch` follows
  a run, `gh run download` fetches its logs and pictures. The cases that play a lecture
  clip are skipped there. Models and the microphone are only tested on a real Mac.
  With Lectern quit, `open -a Lectern --args --test-reminder` shows a sample banner for
  20 s; its Record button only writes a log line.

## What you get

Some of this works only for lectures in English, such as maths, slide markers and leaving out what
students say: [Languages](#languages) has the list.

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
- then the topic, a 2–6-word title from Qwen3-0.6B, which runs on this Mac, or from the
  study notes.

**Naming scheme.** **Settings → Recording → Naming scheme** opens the editor, and Settings → Models
shows the same choice. It picks how a generic lecture is named.
**Current** is the name above. Two strict defaults are **Course and lecture number**
(`2026-10-19 MAT101 04`) and **Date, class, and 3-word topic**
(`2026-10-19 Calculus Constant multiple rule`). **Custom** builds a name from
Date, Time, Course code, Class name, Lecture kind, Lecture number, and Content
in 2, 3, 4, or up to 6 words. Type anything that should stay the same, such as a dash, a comma
or a space, and drag the blocks in. **Uppercase next** and **Lowercase next** change the block
after them. A title you typed stays. The choice is
`~/Library/Application Support/Lectern/naming.json`.

Some parts of a recording's own name are dropped and some kept:
- **Dropped:** generic titles, meaning Voice Memos' place name ("University of
  Somewhere - Main Campus 27"), "New Recording 5", and the class's own names ("Calc").
- **Kept:** a real title you gave a recording, and then no topic is added. A name that has a
  topic keeps it, so a later naming pass or rewritten notes won't rename the lecture again,
  and a topic you set by hand stays.
- **If Qwen3-0.6B is missing or fails:** the lecture is transcribed all the same. With
  **Current**, a course recording is named by date, time and class, and a Meeting or One-off by
  its first sentence. A scheme with Content takes those words from the first sentence too.
- **Unchanged:** other recordings, like a conference or unsorted ones.

A rename moves the transcript's whole family of files and its course-folder copies. It also
updates `notices.json`, the reference clips, a job waiting on the GPU host and links from
alternates. Old → new names are logged in `Meetings/renames.json`.
`./transcribe_meetings.py --rename-all [--dry-run]` gives existing course recordings their **Current**
name, also when you chose another scheme. Longest
recordings go first, so where two land on one name the lecture keeps the plain one and a
scrap gets ` (2)`.

After the accurate pass, two more things change:
- **Speaker labels.** In a class with an `@folder:` line, a voice with at least 60% of the
  talking time (true of every lecture so far) is labelled **Instructor**, and the others
  **Student 1, 2, …** in the order they first speak. All other recordings keep `Speaker N`. On a
  lecture, only the sentences in which a student asks something are kept, and a co-lecturer or
  guest who speaks at length is kept in full. Tutorials, practicals, events, and meetings keep
  every speaker.
- **An audio-quality line** in the header: `good`, `fair` or `poor`, with the words per
  minute and how many turns the accurate model failed on. Clear lectures run 100–190 words a
  minute; very noisy ones come out near 70. *Poor* is under 85 words a minute, or more than 12%
  of turns failed. In a class with an `@folder:` line, a poor lecture of 10 minutes or longer
  also sends a notification, because an instructor recording of that lecture, if there is one,
  will be more accurate.

- **Slide markers.** `slides.py` matches the lecture, two minutes at a time, against slide
  pages. If you attached a PDF or PowerPoint deck to that recording (**Add slides…** while
  recording, or later on the lecture), those files are the pages. They sit beside the audio as
  `<name>.slides/` and `<name>.slides.json`, and move with the recording into `Processed/`.
  Otherwise it uses every page of the course's PDFs in `Slides/`, `Resources/` and `Other/` beside
  the class's `@folder` (`~/School/MATH101/Slides/`). If there are none, or the class has no
  `@folder`, it uses the PDFs saved from Canvas in `Meetings/Canvas/<class>/`. Syllabi, schedules
  and other admin files are skipped. Wherever the
  lecture moves on to another page, it puts a line like
  `▸ Slides: class17preclass.pdf p. 9 · Rotational Kinematics` above that turn.
  - An attached deck is matched on the fast draft as well as the accurate pass. Course-folder
    PDFs are matched on the accurate pass only.
  - Words that every lecture of the class uses ("notes", "example") don't count, and a
    lecture needs two strong matches before it gets any markers. So a lecture whose slides
    aren't in its course folder gets none, rather than wrong ones.
  - PDF pages are read with PDFKit, which is part of macOS, and PowerPoint decks from the slide XML.
    Nothing has to be installed. The extracted text is cached in `~/Library/Caches/meeting-transcriber-slides/`.
    A PDF that is damaged, needs a password, or holds only pictures (a scan) gives no markers.
  - When the accurate model is Qwen3-ASR or a cloud client, it also gets the distinctive words of
    an attached deck as hints. Cohere takes none. A cloud client gets 40 terms in all, and the
    class's word list comes first. `SLIDE_TERMS=1` does the same for matched
    course-folder pages. It's off until the reference clips show whether course-folder terms help.
  - Attach or remove a deck after the transcript exists and Lectern rewrites the markers
    from the turns already in the JSON (`./transcribe_meetings.py --slides lecture.json`).
    Hotwords cannot change a finished accurate transcript unless that pass is run again.
  - Dropping a PDF on the window still reads it as a timetable. Attach lecture slides from
    **Today** while recording, or from the lecture.

- **Chapter breaks.** After the accurate pass, a heading is cut at a long pause, about every
  few minutes, with no language model. The `.md` gets a line like `## 12:34`, and the `.json`
  gets a `chapters` list (`turn`, `start`, `heading`). Slide markers stay when a course PDF
  matches. A lecture whose slides aren't in the course folder still gets these breaks.
  The nightly pass also adds them to older accurate transcripts that have none, from the turns
  already in the JSON, without transcribing again. `./transcribe_meetings.py --chapters
  [--dry-run]` does that now.

- **Study notes**, `<name>.notes.md`, copied to the course folder next to the transcript.
  Off unless you turn on **Write study notes** in Settings → General (`NOTES=1`). Then every lecture of
  10 minutes or longer in a class with an `@folder:` line gets them after the accurate pass, or on an Intel Mac after the night's transcript.
  `notes.py` asks Claude (`claude -p`, Sonnet, your claude.ai login) to turn the transcript into
  notes, using only what it says, with words that were probably misheard marked (?):
  - a summary; key terms with the definitions given in class; formulas in LaTeX;
  - **logistics** (deadlines, tests, labs, what to prepare, room or time changes), each with
    the words used and when they were said;
  - questions students asked and the answers; Anki cloze cards (`{{c1::…}}`).

  At most 4 lectures are done per run (`NOTES_PER_RUN`), so a big `--redo-all` doesn't use up the plan's limits.
  - Logistics also go into `Meetings/notices.json`. Those from lectures of the last 7 days
    send a notification.
  - `NOTES=1 ./transcribe_meetings.py --notes [--limit N]` writes the notes that are still missing
    [by hand](#running-a-script-by-hand). Unticking the box turns them off.
  - Claude gets the whole transcript with its speakers' names and times, the slide markers,
    the class's name, the name of the folder its course folder is in, and the lecture's date and time (or its
    name, without a date), never the audio. A 50-minute lecture takes about 25 s.

- **Two recordings of one lecture** (the menu bar app and a file you dropped in, say) are
  recognised after the accurate pass: the same class, with an `@folder:` line, at least 10
  minutes each, similar lengths, overlapping by at least half the shorter one.
  - The clearer one (more words a minute that the accurate pass read itself) stays in the
    course folder.
  - The other is marked an alternate: `alternate_of` in its JSON, a line in its header, and
    no notes. Its copy leaves the course folder, but it stays in `Meetings/Transcripts/`.
  - Piecing together the better stretches of each is left until there are real pairs to
    tune it on.

To name a speaker, click the name in Lectern and type another. It changes in the `.md`, the `.srt`
and the `.json`, and in the course folder's copies, and it counts for that lecture only. Two
speakers can have one name, for when one person was heard as two. To go back, click the name again
and choose **Use “Speaker 2”**, or empty the field.

The accurate pass keeps the names, also one you give while it runs. It can number the speakers in
another way, so Lectern finds each person again by when they talked. Where that is not certain,
because two people became one voice, say, it names nobody, and a line above the transcript tells
you which name to set again.

What you change in the `.md` by hand stays when you name a speaker in Lectern: notes, fixed words,
and a name you changed in a single line. The accurate pass still writes a new `.md`, and keeps
yours as `.fast.md`. An `.srt` you changed is kept in `Meetings/Replaced/edited/` first.

You also get `.srt`
(subtitles) and `.json`. Other services should read the JSON; see
[The transcript JSON](#the-transcript-json). While a lecture is still
recording, the same tools can read `Meetings/live-draft.json`. Each turn lists `words` with `text`,
`start`, `end`, and `confidence`. A guessed time is marked `guessed`. Turns follow the speaker, then split on sentence ends into
paragraphs of about a minute, so a lecture monologue is readable. The `.srt` is
shorter still: one sentence or clause per cue, at most 7 seconds. A mark made
while recording is its own line in the `.md` (`**Mark** [mm:ss]: didn't follow`)
and the `.srt` (`Mark: didn't follow`, in time order with the speech cues),
and a `marks` entry in the `.json` (`t` in seconds, `label`, and `turn`).

After processing, originals move to `Processed/`. Files that fail move to
`Failed/`, and you get a macOS notification either way. A recording that only misses its speech
model waits in the Inbox until the model has arrived.

### Correct a paragraph

Open the lecture on **Lectures**, point at a paragraph and click the pencil beside it. A right
click on the paragraph and **Lecture → Correct Paragraph…** (⌘E) do the same. Type the right
words, then press Return or **Save**. Esc leaves the paragraph as it was. The recording can play
while you type (⌥⌘P).

The new text goes into the `.md`, the `.srt` and the `.json`, and into the copies in the course
folder. In the `.md` only that paragraph's line changes, so what you wrote there by hand stays.
Clicking a word still plays it: words you did not touch keep their times, and new ones share the
time of what they replaced.

- **Undo:** press **Undo** on the card that appears, or ⌘Z. Later, right-click the paragraph and
  choose **Put Back What Lectern Heard**.
- **The accurate pass keeps your correction.** Only the words you changed are carried over. The
  rest of the paragraph is what the accurate pass heard, which may be better than the draft. It
  does not matter whether you save before the pass, while it runs, or after it. If the accurate
  version says something else at that place, Lectern does not guess. It keeps your correction in
  the JSON and tells you above the transcript. The draft with your correction stays beside it as
  `.fast.*`.
- **Maths:** you correct the words as they were said, such as `x squared`. The formula is made
  again from them.
- **`[unclear]`:** delete the mark when you have listened and the sentence is right. Leave it,
  and it stays.
- **Not in the app:** a paragraph can't be deleted, split or joined, and study notes are not
  written again after a correction.

#### Add the word to the class's word list

When you replaced a misheard term, the card also offers it to the class's word list, so that
later lectures get it right. It shows the exact line, such as `Fourier: fury a`, and adds
nothing until you click. Lectures you already have stay as they are.

- **Not offered:** a sentence you rewrote, a change of punctuation or capitals, another form of
  the same word, and one ordinary word for another ("there" for "their").
- **An ordinary word is never offered as a mishearing.** Where "fury" stood for "Fourier", the
  card offers only `Fourier`, because every later "fury" would be replaced too. With several
  ordinary words, such as "for year", it warns you and lets you choose.

### If Lectern is stopped, or the disk is full, while it saves

A lecture is saved in one go: the new files are written in full beside the old ones, and only then
take their places. Until then the draft is the lecture.

- **The disk is full.** Nothing changes. A draft stays a draft, and a later accurate pass does the lecture
  again. A new recording waits in the Inbox, and **Today** says why. Make room, and a later run
  transcribes it. You don't have to move anything.
- **Lectern, or the Mac, is stopped in the middle.** The next run finishes what was being saved, or
  starts that lecture again. You don't have to do anything. If you renamed the class's folder in the
  meantime, a new recording can stay out of the list for a day, and is then transcribed again.
- **One lecture can't be done**, because its files are damaged or locked in Finder, say, or because the model hears next to
  nothing in it or isn't done after an hour (or three times the lecture's length, if that is longer). The log names it, its draft stays, and the others go on. The accurate
  pass on this Mac tries it again after the others, three times in all. Then it waits until the next
  night, and after that it tries every second night. **Run now** on **Activity** tries it at once.
- **The course folder is away**, on a disk that is not connected, say. The lecture is saved in
  `Meetings/Transcripts/`, and each later run tries to make the copy.

#### Lectures that 0.0.18 and older lost

Up to 0.0.18, a stop or a full disk at the wrong moment could take a lecture out of the list. Its
recording and its draft (`<name>.fast.md`, `.fast.json` and `.fast.srt`) stayed on the disk. The accurate pass now
puts such a lecture back in the list by itself, when part of the finished version is there too: then it was
certainly being saved. If the copy in your course folder is whole, that is taken. Otherwise the draft
comes back and the lecture is transcribed again from its recording. What was there of the finished
version, its notes, and what you corrected in the course folder are kept in `Meetings/Replaced/stopped/`.

If only the draft and the recording are left, you may have deleted the lecture yourself, and Lectern leaves it alone.
This lists those lectures ([Running a script by hand](#running-a-script-by-hand) says where to type it):

```sh
./transcribe_meetings.py --bring-back --dry-run
```

`./transcribe_meetings.py --bring-back` puts all of them back, and with a name in quotes only that one:
`./transcribe_meetings.py --bring-back "2026-11-04 14.10 Calculus"`. It needs the lecture's
recording, unless the copy in the course folder is whole, and it leaves alone what was changed in the last hour. To delete a lecture for good, delete
its `.fast` files too.

A draft can have been cut off as well, and then there is nothing to put back. `--bring-back` names such
a lecture. Move its recording from `Meetings/Processed/` or `Meetings/Failed/` into `Meetings/Inbox/`, and it
is transcribed again.

## The transcript JSON

`<name>.json` sits next to the Markdown transcript in `Transcripts/` (or
`Transcripts/<Class>/`). It is the handoff: class, speakers, turns, slide
markers, audio quality, acoustic measurements, and which turns kept the draft.
Times in the file are seconds from the start of the recording. Lectern writes
it pretty-printed.

### Live draft, while the lecture is still recording

`Meetings/live-draft.json` is the handoff during class. Lectern rewrites it
after each live burst, and once more when recording stops. The file is
pretty-printed and replaced atomically, so a reader never sees a half write.
It stays until the recording's own `<name>.json` is written after Stop, then Lectern
removes it. Before the first launch's question about the folder is answered, the file is in
`~/Library/Application Support/Lectern/` instead. Speakers and turns are not in this file:
those wait for the full recording.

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

When the class has an `@folder`, the current `.json` and `.srt` are copied
there beside the Markdown. `.fast.json` is not.

Until the accurate pass finishes, `<name>.json` is the fast draft. After that
pass, the draft is kept as `<name>.fast.json` and `<name>.json` is rewritten
with the accurate text. If the accurate pass is off, the draft JSON is the
finished transcript. Skip files whose names end in `.fast.json` when you want
the current lecture. Every one of those JSON files carries `schema_version`,
`status`, and `ready`: `draft` on the fast draft and on `.fast.json`,
`draft-only` when the accurate pass is off, `accurate` after the accurate pass.
`ready` is `true` when the file is the finished transcript. Turning the accurate pass off
does not change drafts that are already written: they keep `draft`, and `ready` stays
`false`.

Text you import without a recording has `engine` set to `import`, and it is finished as it
is: `status` is `draft-only`, `ready` is `true`, and `accurate_model` is `off`. `source` is
the name of the text file, `audio` is `null`, and there is no `acoustics`. When the text says
when each part was said, as subtitles do, `duration` and the turns have those times, and every
word in `words` has `guessed` set to `true`: the words of a part are spread over its time. When
it does not, all times are estimated from the number of words, and `words` is `null` except in a
paragraph that was too long and was split.

### Format version and schema

`schema_version` is the version of this format, a whole number. This version
writes `1`. The same format is written down as a JSON Schema in
[`docs/schema/transcript-v1.schema.json`](schema/transcript-v1.schema.json),
published at
`https://lecternrecord.app/schema/transcript-v1.schema.json`.
One schema covers the draft, `.fast.json`, and the accurate file.

- The number goes up when a field is removed or renamed, or when its type or
  meaning changes. Each number has its own schema file.
- A new field does not raise the number, and neither does a new `engine`
  name. Both are added to the current schema file and to the tables below.
  The schema lets fields it does not list through, so read the fields you
  know and ignore the rest, and tell a draft from a finished transcript by
  `status` and `ready`, not by `engine`.
- If the number is higher than the one your tool was written for, stop or
  warn rather than guess.
- A file with no `schema_version` was written before the format was versioned
  and can lack fields. Lectern also writes the number into such a file when it
  renames the lecture or keeps it as `.fast.json`, and does not add the missing
  fields. So check that a field is there before you use it.

`Transcripts/index.json` is the catalog of the current lectures. Other tools can
read this file instead of walking folders. Lectern replaces it atomically whenever
it writes or renames a transcript. It holds `updated`, the time of that write in
seconds since 1970, and `lectures`, newest first. Each entry has `stem`, `id`,
`class`, `language` when it is not English, and `unsorted`; the `json`, `md` and `srt` paths relative to
`Transcripts/`; `pass`, which is `accurate` after the accurate pass and `draft`
for everything else, also when that pass is off; `quality`, the audio-quality
rating, `null` on a draft; `alternate_of`, `null` except on the second recording
of a lecture; and `updated`, when the JSON was last changed. `.fast.json` is not
listed.

A mark made while recording is also in this file, as `marks`. After the
accurate pass the file can also carry `chapters`, and a turn can carry
`kept_draft` or `alias`.

### Fast draft, and `.fast.json`

The draft JSON, and the `.fast.json` kept after the accurate pass, have these
fields:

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
| `asr_model` | Draft model id that ran: `cohere-nano`, `v2`, `110m`, `ultra`, `v3`, or `redux` (see [Models](#models)). Below macOS 15, a Redux choice writes `v3`. A cloud draft writes the client's name and model |
| `accurate_model` | Accurate-pass choice: a catalogue id such as `cohere2`, `off` when that pass is off, or a cloud client's name and model. On a draft this is the pass that will run |
| `class` | Class name, the vocab file's name. `null` when the recording stayed unsorted |
| `language` | The language it was transcribed in, as a code such as `fr`. Omitted when that is English |
| `audio` | Meetings-relative path to the recording after processing (`Processed/…`), or an absolute path when the file was transcribed in place outside Meetings. Older files may still hold an absolute path. `null` if no path was stored |
| `speakers` | The names used in `turns`: `Instructor` first when there is one, then the others by number. A name somebody gave stands where Lectern's own label would |
| `turns` | The conversation, in time order. One speaker per turn, split at sentence ends into paragraphs of about a minute. On a lecture, only the questions students ask are kept, and a co-lecturer or guest who speaks at length is kept in full |
| `all_turns` | Every turn of a filtered lecture, including the speech `turns` left out, without `math`. Omitted when nothing was left out. The students who stay in `turns` are numbered again, so match the two by time, not by label. Other tools should read `turns` |
| `math_version` | Version of the spoken-maths pass that went over `turns`. Omitted on files from before that pass, and on lectures in another language than English |
| `unplaced_edits` | Changes made in Lectern that the accurate pass could not place for certain. A name has `do` (`name`), `name`, and `spans`, the `[start, end]` times at which that person talked. A corrected paragraph has `do` (`text`), `seen`, and `text`: see [After the accurate pass](#after-the-accurate-pass). Omitted when there are none |
| `acoustics` | Peak, loudness, clipping, and rumble of the recording, as a 16 kHz WAV. Omitted when the measurement failed |
| `marks` | Marks made while recording. Omitted when there were none |
| `capture` | How the recording was made: mode, input, bitrate, volume, silent spans. Omitted when the recorder wrote no sidecar |
| `origin` | Which recording from your iPhone or iPad this is. It stays through the accurate pass, renames and redos. Omitted for any other recording |
| `deck` | File names of the PDF or PowerPoint decks attached to this recording. Omitted when none were attached |
| `slides` | Slide markers, when an attached deck matched. Course PDFs are matched only on the accurate pass. Omitted when there are none |

`acoustics` is measured on the 16 kHz mono copy made for the models, at the level that was
recorded. It does not change the audio or the words. On this Mac and on a GPU machine, the accurate
pass raises a recording whose `loudness_dbfs` is under −40 before the model hears it. `quality` is still the transcript rating
(words a minute, and how often the accurate model kept the draft).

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

The accurate JSON keeps the draft fields and adds the rest. `status` becomes
`accurate` and `ready` becomes `true`. `engine` becomes
`cohere-asr`, `qwen3-asr` when Qwen3-ASR ran, or `cloud-asr` when a cloud client ran.
`asr_model` stays the draft model id. When the class has an `@folder` and
one voice has at least 60% of the talking time, `speakers` and each turn's
`speaker` become `Instructor` and `Student 1`, `Student 2`, … in the order
they first speak. Other recordings keep `Speaker N`. On a lecture, `turns` keeps
only the questions students ask, on the draft as well. A co-lecturer or guest who
speaks at length is kept in full.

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

A paragraph that was corrected in the app has `was`: its `text` and `words` as Lectern had them,
and `kept_draft` if it had that. `text` and `words` are the corrected ones. A word that was
typed has `guessed: true` and `confidence: null`. `unplaced_edits` at the top level then can
also hold corrections, as `{"do": "text", "seen": {"start", "end", "speaker", "text"}, "text"}`:
`seen` is the paragraph as it was, and `text` what it was corrected to.

`quality`:

| Field | Meaning |
|---|---|
| `rating` | `good`, `fair`, or `poor` |
| `words_per_min` | Words said divided by the recording length in minutes, rounded |
| `draft_share` | Share of the turns that kept the draft's text, rounded to three decimals |
| `why` | The same numbers as a sentence, matching the Markdown header |

These count everything that was said, also what a filtered lecture leaves out of `turns`. So
`draft_share` can differ from `draft_turns_kept` divided by the length of `turns`.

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

A finished lecture always has `draft_turns_kept`, `pipeline`, and `quality`
after the accurate pass. `acoustics` is kept from the draft, or measured then
if the draft had none. `slides` appears only when markers were found.
`chapters` appears when the accurate pass cut a break. `marks` appears when
a mark was made while recording. `capture` appears when the recorder wrote
how the file was made. `deck` appears when a PDF or PowerPoint deck was
attached to the recording. `origin` appears on a recording from your iPhone
or iPad. `alternate_of` appears only on the second recording of a lecture.

Other tools should read `status` and `ready` rather than infer them from
`engine` or from a `.fast.json` beside the file. `asr_model` is the draft
model. After the accurate pass, `accurate_model` and `model` name the model
that wrote the current text.

Transcripts already on disk may omit `schema_version`, `status`, `ready`,
`asr_model`, `accurate_model`, `model`, `words`, `chapters`, and `acoustics` until they are
written again: those keys are part of the JSON this version writes. The nightly run adds
missing `chapters`, `math` and `math_spans` by itself, and leaves the spoken `text` as it is.

Two commands bring other parts of old transcripts up to date
([Running a script by hand](#running-a-script-by-hand)). With `--dry-run`, each only lists the
lectures it would change.

- `./transcribe_meetings.py --backfill-words` fills in missing `words`, so a click on a word in
  the app can start at that word. It keeps the transcript text. The times come from the
  `.fast.json` draft when it has them. Otherwise the draft model hears the recording again, and
  its times are aligned onto each turn. When there is no recording either, each turn's time is
  spread evenly over its words, which get `guessed: true`. `--guess-only` never hears a
  recording, and `--limit 4` stops after four lectures.
- `./transcribe_meetings.py --questions` applies the lecture cut, which keeps only the questions
  students ask, to lectures already on disk. What it leaves out stays in `all_turns`. The files
  it replaces are kept in `Meetings/Replaced/questions/`, and Markdown you edited is skipped.

## Fast draft now, accurate version overnight

On a Mac with Apple Silicon every recording is transcribed twice. An Intel Mac does it once, at night: see
[On an Intel Mac](#on-an-intel-mac).

1. **Fast draft (minutes).** ffmpeg first writes a 16 kHz mono WAV, at the level that
   was recorded. Cohere Transcribe 2.0 Nano then runs on the Neural Engine. It hears at
   most 35 seconds at once, so it hears the recording in 35-second windows, one every
   30 seconds, and Lectern joins them by the time each word was said. When the model
   gets stuck repeating a phrase, it hears the two halves of that window on their own, and if
   that fails too, one copy stays. A stretch of more than 10 seconds without a word is heard
   once more, with 10 seconds before and after it.
   The header says "Fast draft". While Lectern is recording, it writes a PCM CAF
   that can be read before Stop. About every 90 seconds it transcribes what is new at
   full speed, caches the words, and sleeps. It hears the lecture in the same windows as
   a draft made after Stop. It does not slow the model
   down to realtime: a short burst uses less energy than keeping the Neural Engine
   busy for the whole class. After Stop it finishes the tail, then labels speakers
   on the whole file. A recording Lectern itself saved skips the 60-second Inbox
   settle wait. Dropped files still wait.
2. **Accurate pass (overnight, plugged in).** A second launchd job,
   `com.$USER.meeting-transcriber.nightly`, checks every 30 minutes and at 1:30. Between
   01:00 and 07:00, while on AC power, it re-transcribes every draft with
   **Cohere Transcribe 2.0** (mlx-audio, in Application Support/Lectern/venv).
   It works in this order:
   - raises a recording that is very quiet as a whole (`loudness_dbfs` under −40) to −26 dBFS by one
     constant gain, at most 30 dB, because the model takes faint sound for silence. Any other stays as
     it was recorded, and a cloud client always gets the sound as it was recorded;
   - reads the whole recording, start to end, in pieces of up to 30 s, each cut at the quietest
     moment, also where neither the draft nor pyannote heard anyone. Qwen3-ASR and cloud clients
     leave out a piece in which nobody was heard at all, because a model can make up words in silence;
   - checks each piece against the draft's words there (a draft from an older version has no word
     times: its words get them from where the model reads the same ones). When the model loops
     ("wait wait wait …"), returns less than half the draft's words where the draft has 12 or more, or
     returns more words than anyone can say in that time, it redoes the piece in 15 s pieces, and
     after that sentence by sentence (in 7.5 s pieces if the draft has no word times). A sentence that still fails keeps the draft's text, marked `[unclear]` (that stretch
     was hard to hear), and the header says how many turns did. The `.json` marks that sentence
     `kept_draft`. If the model leaves out a single sentence and the rest of the piece matches,
     nothing marks the gap: about two sentences of four words or more per lecture, more than half of
     them words the draft had made up;
   - gives each word to the draft sentence it was said in, or the nearest one, which says who spoke.
     Speech that neither the draft nor pyannote had heard goes to the lecturer when one voice has at
     least 60% of the talking time, and to the nearest speaker in any other recording;
   - applies the class aliases, and marks a turn an alias rewrote `alias` in the `.json`.
     Qwen3-ASR, if you pick it instead, also gets the class vocab as hotwords;
   - keeps the draft as `<name>.fast.md` / `.fast.json` / `.fast.srt`. If it is stopped there, or the disk
     is full, the draft stays the transcript until a later run has finished it.

   Before 2026-10-21 it transcribed only what pyannote called speech, which on some lectures
   was 6–45% of the audio, and it let the model's loops through. 19 of the first 62 accurate
   transcripts came out worse than their drafts. `./transcribe_meetings.py
   --redo-damaged` turns those back into drafts, so the accurate pass redoes them, and moves
   the bad versions to `Meetings/Replaced/`. `--dry-run` lists them first.

   From 0.0.10 to 0.0.18 it sent every draft sentence to the model as a clip of its own, half
   of them under 3 s long. Without the words around it the model made about 55% more errors on the
   same sound, and 66% more than now with 0.0.18's loudness step (measured in
   [Accuracy](guide/sections/accuracy.md)).

   Each accurate transcript records the version of the pass that made it (`pipeline` in the
   JSON). When the pass improves, `./transcribe_meetings.py --redo-all` turns every transcript
   from an older version back into a draft, so all of them get the improvement. The old
   versions go to `Meetings/Replaced/v<N>/`, with what you typed into them, a changed copy from
   the course folder (`<name> (course folder).md`) and a copy of the study notes. With study notes
   turned on, new ones are written, 4 lectures per run. Names and corrections made in Lectern go along. The command can be stopped and started again.
   `--dry-run` lists the lectures first, and `--audio-dir DIR` also looks for recordings in another
   folder. It is for all lectures at once: with a lecture's name or `--limit` it changes nothing.
   A transcript stays as it is when its recording is gone or can't be read, when the file with that
   name is not as long as the transcript, or when its course folder is on a disk that is not
   connected. While the accurate pass is Off, the command changes nothing. With **Fast drafts
   only**, the lectures stay drafts until you press **Run now** on **Activity**.
   Transcribing a 50-minute lecture takes about a minute and a half on an M3 Mac, and less on a GPU host.

   It stops at 07:00, or when you unplug, and picks up where it left off the
   next night.

The Mac has to be awake for the accurate pass. To wake it every night, turn on the switch
in Set up…, or choose **Wake it at 1:30** in Settings → General (it runs `pmset repeat wakeorpoweron MTWRFSU 01:30:00`
and asks for your password). One night awake and plugged in
clears more than a week of lectures. If drafts are still waiting after 3 days, the watchdog
says so.

While the pass has a lecture to work on, Lectern keeps this Mac awake (`caffeinate`), as long as
it is on power. The display can still sleep. Once the pass is done, the night is over or you unplug
the Mac, it sleeps as usual again. **Run now** does the same at any hour, and so does a draft that
is set to run overnight. While a GPU machine does the work, this Mac can sleep. On a night that
matters, leave the lid open: a Mac on power may keep working with the lid shut, but macOS puts it
to sleep when it gets too warm.

A plugged-in Mac that sleeps can also start the pass without the 1:30 wake, because macOS wakes it
for a moment now and then. To let it sleep through the night, unplug it or choose **Fast drafts
only** in Settings → General. A draft that is set to run overnight still keeps it awake for the few
minutes it takes.

**Run now** on **Activity** starts it at any hour, plugged in or not. The command below does the
same; [Running a script by hand](#running-a-script-by-hand) says where to type it.

To run it right now, regardless of time or power:
`./transcribe_meetings.py --nightly --force [--limit N]`. From 0.0.19 on, commands like these go by
your choices in Lectern, such as the meetings folder and whether a lecture may go to Claude. In
0.0.18 they don't: the lines in [Running a script by hand](#running-a-script-by-hand) set both.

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
- **The host runs the jobs one at a time** (`flock`), using Cohere Transcribe 2.0
  at full precision (bf16, Transformers) instead of the Mac's MLX build.
- **Large GPU jobs go first.** A job doesn't start while any other process on the host holds
  1 GiB or more of GPU memory; it checks once a minute. A job already running isn't
  interrupted if a large job starts after it.
- **Failures and outages.** A failed job is tried again after 24 hours, and a job with no
  result after 6 hours is sent again, unless it is still queued or waiting on the host.
  A job sent before Lectern was updated to a new version of the pass is sent again as well.
  While the host is unreachable, drafts wait. That's one
  log line per outage, and the watchdog speaks up after 3 days.
- **The audio leaves the Mac** for that machine, over SSH (a VPN such as Tailscale keeps it off the open internet).

One-time setup on the GPU machine. It needs `ffmpeg`, `flock` and `setsid` (most
Linux distributions have them):
```sh
curl -LsSf https://astral.sh/uv/install.sh | sh
uv venv --python 3.12 ~/meeting-asr/venv
uv pip install --python ~/meeting-asr/venv/bin/python 'transformers[torch,audio]>=5.27.0' soundfile numpy
~/meeting-asr/venv/bin/python -c "from huggingface_hub import snapshot_download; snapshot_download('CohereLabs/cohere-transcribe-2.0', revision='e7a14c47621a0b2f905fe22e42f601ac0e218201')"
```
Then authorize the Mac's key on it (`ssh-copy-id me@gpu-box`) and name it in Settings → General →
**Accurate pass** → Another machine (`me@gpu-box`). That writes `ACCURATE_HOST` into
the nightly agent and reloads it.
Jobs in progress are listed in `~/Library/Caches/meeting-transcriber-remote/`, and on the
host in `~/meeting-asr/jobs/`.

The Granite and Cohere versions for the Mac that were available in September 2026 produced empty
or garbled output. The Cohere 2.0 version Lectern uses now does not.

## Measuring accuracy

Change the model or the pass only when it measurably helps. The tools are in `bench/`; the
scoring runs in the bench venv on the GPU host (`~/meeting-asr/bench-venv`: `datasets`,
`soundfile`, `jiwer`, `whisper-normalizer`).

- **Public sets with human transcripts.** `bench/prep_sets.py ted_long ami_sdm` saves:
  - the 11 TED-LIUM 3 test talks whole (148 min, lecture-like);
  - 250 random AMI meeting clips from a single distant microphone (20 min).
- **Your own lectures.** Six 3-minute reference clips live in `iCloud Drive/Meetings/Reference/`,
  from clear to very noisy audio. Each `.md` holds the current transcript of its clip:
  - fix it by ear and set `status: done`;
  - `bench/reference.py` then writes `Reference/audio16k/refs.jsonl`, plus what the
    pipeline and the draft said there.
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
| Qwen3-ASR 1.7B | 2.04% | 19.48% | |
| IBM Granite Speech 5.0 2B | 3.17% | 14.13% | AMI is in its training data, so that number flatters it; on TED it drops small words ("the", "and") |
| IBM Granite Speech 4.1 2B | 3.23% | 14.42% | the same pattern |
| NVIDIA Canary-Qwen 2.5B | 2.45% | 22.01% | |
| Microsoft VibeVoice-ASR | 1.97% (whole talk) | 42.68% | invents words on short clips |
| Mistral Voxtral Small 24B, 4-bit | 2.95% | 25.12% | bigger is not better |

A three-model majority vote never beat the best single model on either set, so the pipeline
doesn't vote.

On 17 real lectures (11.4 h, recorded from a student's seat), against what most of five speech
models heard on the room's own microphone (2026-12-21). Nobody has checked that by ear, one of the
five is Cohere 2.0, and nearly all the lectures are from two courses, so read the differences, not
the levels:

| | 0.0.18 | 0.0.19 | Difference in points (95% interval) |
|---|---|---|---|
| Fast draft, Cohere Nano | 13.5% | 12.3% | −1.2 (−2.0 to −0.6) |
| Accurate pass, Cohere 2.0 | 15.2% | 9.2% | −6.0 (−8.5 to −4.4) |
| Accurate pass, Cohere Nano (then the model for 8 GB Macs) | 18.8% | 12.5% | −6.4 (−7.5 to −5.2) |

80 of 1,883 stretches, where only the laptop heard someone speak, are left out. With them the draft
gets 15.9% wrong and the accurate pass with Cohere 2.0 13.3%.

[Accuracy](guide/sections/accuracy.md) says how that was measured, what is still missing, what
cleaning the sound did, and what the distance to the lecturer costs in a simulated hall.

## Models

This is about Apple Silicon. An Intel Mac has one model, Parakeet v2: see [On an Intel Mac](#on-an-intel-mac).

The default is Cohere Transcribe 2.0 Nano for the draft and Cohere Transcribe 2.0
for the accurate pass. Parakeet and Qwen3-ASR stay in the marketplace. Lectern needs
macOS 14, which is also what the Nano draft needs.

Switch in **Settings → Models**. The page is a marketplace: this Mac's
chip, memory and macOS at the top, then the pair recommended for those specs.
**8 GB** uses Nano for the draft and Cohere 2.0 in 8 bits overnight, which was as accurate as the
full-size build on 26 public recordings. **16 GB** and **24 GB** use Nano for the draft and Cohere 2.0 overnight.
With a GPU host, Lectern recommends Nano for the draft and 2.0 for the accurate pass. **Use recommended**
applies the recommended pair. Lectern does not check the memory of the GPU: 2.0 needs about 8 GB, so for a GPU
with 4 GB choose Nano for the accurate pass yourself. The draft marketplace is the fast
pass, minutes after a recording: Nano is the default, Parakeet v2 for clean English, Ultra, v3 or
Redux for 25 European languages (see Languages below), 110M or Redux when memory or disk is tight.
The accurate marketplace is the overnight pass, including Off. Each row says whether the model fits
this machine. **Use** picks that model for its task. The choice is saved to
`~/Library/Application Support/Lectern/models.json` and the next pipeline run reads
it. The app downloads that model. Transcripts already finished are left as they are.

**Lecture naming** is Qwen3-0.6B, a text model, not Qwen3-ASR. **Download** fetches the
4-bit MLX build (`mlx-community/Qwen3-0.6B-4bit`, about 335 MB) and mlx-lm if needed.
On a new Mac with an accurate pass, Lectern downloads it before the accurate model, and
the first lecture that needs a name may also download it. With **Draft only**, or when a
GPU machine does the accurate pass, lectures get no topic until you click
**Download**. After a transcript exists, the model reads the lecture on this Mac, with
thinking off, and writes a 2–6 word topic.
That topic is appended only when the current name is generic. Nothing leaves the Mac.

**On this Mac** lists what is already downloaded: the draft, the accurate pass, speaker
labels, lecture naming, and leftovers from older models. Each row shows the size and whether the current
choice still needs it. The naming model says **Not complete** when its download was cut off. **Download** then fetches it again. **Remove** deletes one unused download; **Remove unused** deletes
every download the current choice does not need. Models in use stay, except lecture naming,
which can be removed. A removed model downloads again the next time it is needed. Draft and speaker-label files live in
`~/Library/Application Support/FluidAudio/Models/`. Accurate-pass and lecture-naming weights live in the
Hugging Face cache (`~/.cache/huggingface/hub/`).
`models.json` names one exact version (a commit on Hugging Face) for every model, under `revisions`, so two Macs with the same
Lectern download the same files and a newer version comes only with an update. The pyannote speaker labels are the exception: the
version of FluidAudio inside the app names theirs. A model that is already here stays in use, whichever version it is,
and is not downloaded again. If Hugging Face no longer has a version, Lectern says so and the recording waits in the Inbox, or its
draft stays. A model of your own in `ACCURATE_MODEL` or `NAMER_MODEL` comes in its newest version.
`MODEL_FAST` and `MODEL_ACCURATE` override the file for one run (`110m`, `qwen06`, `off`, …).
With no file, `ASR_MODEL` / `ACCURATE_MODEL` still apply, which is how an existing install
behaves until the window is used.

### Cloud clients

**Settings → Models → Cloud clients** can add a transcription API: OpenAI, Groq,
Deepgram, AssemblyAI, or a custom OpenAI-compatible `/audio/transcriptions` server.
Setup is two steps. First pick the provider; Lectern fills in that service's usual
address and model, and says that audio for an assigned pass will leave this Mac.
Then a known provider asks only for the API key. Custom asks for a name, the base
URL, the model, and the key. Lectern checks the key without sending a lecture. A
working key marks the client **Ready**. A refused key is not saved, and the dialog
says the server refused it. The list is
`~/Library/Application Support/Lectern/cloud-clients.json`; the keys sit beside it in
`cloud-keys.json` (mode 0600).

The draft and the accurate pass each stay **On this Mac** until you assign a client.
An assigned draft sends the recording to that client after Stop and still labels speakers here. The
words that appear while you record come from the draft model on this Mac.
An assigned accurate pass sends the recording to that client in pieces of up to 30
seconds whenever a draft is waiting, the same way a GPU host does. Picking a local model for
that pass puts it back on this Mac. A draft of a long recording is sent in pieces of up to ten minutes.
Words from the class's word list go along with each request, so that the service can spell them.

When a few pieces of a lecture come back without a text, those sentences keep the draft's words,
marked `[unclear]`. When the service is overloaded, gets too many requests or can't be reached,
Lectern asks again for one to four minutes. When that doesn't help, or the service refuses the key,
has no credit left or does not know the model, the drafts stay. So they do when it doesn't answer
for ten pieces in a row or for more than half of a lecture. The log says why. The next run is at
most 30 minutes later and asks only for what is missing: the answers so far are kept in
`~/Library/Caches/meeting-transcriber-cloud/` until the lecture is done, or until no cloud client
does the accurate pass any more. Lectures take turns, so one the client can't do does not hold up
the others.

A draft also stays when the service hears next to nothing of what the draft did in most of a
lecture, where pieces without an answer count as well. The first ten pieces come from all over the
lecture, so that a service that hears nothing shows early. It charges for those answers too, so
Lectern asks it about that lecture again only after a day, then after two, four, and so on.
**Run now** on **Activity** asks at once.

For OpenAI, Lectern uses `gpt-transcribe`. That model doesn't say when each word was spoken. So for a
draft, Lectern takes the times from this Mac's own draft: the one made while you record or, when there
is none, one it makes then. The text is OpenAI's. Where OpenAI leaves out a long stretch that this Mac
heard, Lectern sends that piece once more, in two halves. What is still missing then stays as this Mac
heard it.

Lectern used `whisper-1` for OpenAI before. OpenAI shuts it down on February 26, 2027, so a client saved
with it is moved to `gpt-transcribe` when the new version of Lectern starts. Clients on other servers
keep their model, also when it is called `whisper-1`.

The audio leaves the Mac for the assigned pass. Check your school's rules before
turning a client on.

On a GPU host the accurate pass is full precision. A Nano job downloads
`CohereLabs/cohere-transcribe-2.0-nano` on the host the first time.

The window tags an accurate model **tight** when less than 6 GB would be left after it loads,
and **too big** under 4 GB. The tag uses this Mac's memory. Draft models all sit under 1 GB
on the Neural Engine, so the tag is about the accurate pass.

| Draft | Memory | What it is |
|---|---|---|
| 14 languages, Cohere Nano | ~0.6 GB | Cohere Transcribe 2.0 Nano. Word timestamps. macOS 14+. Default |
| English, Parakeet v2 | ~0.8 GB | English only. Highest English recall of these. LibriSpeech test-clean ~2.0% (Core ML int8, not this pipeline's lectures) |
| English, 110M | ~0.3 GB | English only. Test-clean ~3.0%, 102× realtime, peak 0.3 GB (FluidAudio, M2) |
| 25 languages, Ultra | ~0.8 GB | 25 European languages. LibriSpeech 2.13% / 3.81%, FLEURS mean 11.7% vs v3's 14.8% (FluidAudio, full sets) |
| 25 languages, v3 | ~0.8 GB | The previous multilingual draft. LibriSpeech 2.27% / 4.12% |
| 25 languages, Redux | 220 MB download | Same languages as v3, macOS 15+. Test-clean 2.71% and slower (84× vs 129×). For a small disk |

| Accurate pass | On this Mac | On a GPU host | What it is |
|---|---|---|---|
| Off | — | — | The draft stands. The watchdog does not call a draft late |
| Light, Cohere Nano | ~1.9 GB | Nano bf16, ~4 GB | Same 14 languages as 2.0, smaller and less exact |
| Standard, Cohere 2.0 | ~5 GB | 2.0 bf16, ~8 GB | Default on a 16 GB Mac and on a GPU host |
| Compact, Cohere 2.0 8-bit | up to ~4 GB | 2.0 bf16, ~8 GB | Default on an 8 GB Mac. As accurate as 2.0 on 26 public recordings |
| Smallest, 0.6B 4-bit | ~0.5 GB | 0.6B bf16, ~4 GB | Clean-English sample 2.37% vs 2.33% for 8-bit 0.6B. Not scored here |
| Light, 0.6B | ~1 GB | 0.6B bf16, ~4 GB | Same sample 2.33%, against 1.94% for 1.7B. Fits an 8 GB Mac |
| Compact, 1.7B 4-bit | ~2.5 GB | 1.7B bf16, ~8 GB | Faster than 8-bit. Not the build measured on TED and AMI |
| Standard, 1.7B 8-bit | ~3.3 GB | 1.7B bf16, ~8 GB | Measured here: TED-LIUM 2.06%, AMI distant mic 19.86% |
| Full, 1.7B | ~5 GB | 1.7B bf16, ~8 GB | Same weights as the host. TED 2.04% there, against 2.06% for 8-bit |

Sources for the rows that are not this pipeline's own table: FluidAudio's Parakeet Ultra and
Redux notes and the 110M model card; mlx-qwen3-asr's 100-clip LibriSpeech sample (Sept 2026);
an M5 MLX memory benchmark for the 1.7B peaks (4-bit 2.5 GB, 8-bit 3.3 GB, bf16 4.8 GB).
An 8 GB Mac can run the Nano draft and Cohere Transcribe 2.0 in 8 bits overnight. 16 GB fits
the full-size build.

### Languages

Each class has a language, and it is English until you choose another one under **Settings → Dictionary**. The menu there offers only the languages that the draft model and the accurate model you chose both know. Both passes and the live draft are then told that language, on this Mac and on a GPU host. So is a cloud client. The `language` in its entry in `cloud-clients.json` counts only for classes in English.

What the models know:

- **Cohere Transcribe 2.0 and Nano**, the default pair: 14 languages: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish, and Vietnamese.
- **Parakeet Ultra, v3, and Redux:** 25 European languages: Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian, Finnish, French, German, Greek, Hungarian, Italian, Latvian, Lithuanian, Maltese, Polish, Portuguese, Romanian, Russian, Slovak, Slovenian, Spanish, Swedish, and Ukrainian. They are not told which one it is; they find out by themselves.
- **Qwen3-ASR:** Arabic, Chinese, Czech, Danish, Dutch, English, Finnish, French, German, Greek, Hungarian, Italian, Japanese, Korean, Polish, Portuguese, Romanian, Russian, Spanish, Swedish, and Vietnamese. The model card lists more; these are the ones Lectern offers.
- **Parakeet v2 and 110M:** English only.

**When a model does not know the language.** If the draft model does not, a recording of that class waits in the Inbox, and **Activity** says why. It is never transcribed as English. If only the accurate model does not, the draft is the finished transcript. The Dictionary page warns about both. For Russian, Swedish, and the other languages that Cohere does not know, use Parakeet Ultra for the draft and a Qwen3-ASR model for the accurate pass, or turn that pass off.

**What is left out.** These steps are made for English, so a lecture in another language does not get them:

- Keeping only the questions of students. Everything that was said stays in the transcript.
- Spoken maths as formulas. It stays in words.
- Slide markers, from a deck you attached or from the course's PDFs.
- Words from the class's word list as a hint for Parakeet. Corrections after a colon still work.
- The offer to add a word you corrected to the word list.
- The words-a-minute part of the quality rating.
- Finding the class by the meaning of what was said. The other ways to sort a lecture still work.

The short topic in the file name is written in the lecture's language by the same small model. In a small try it was good in most languages and clumsy in Arabic, Greek, and Russian. Study notes, if you turned them on, are asked for in that language too; that has not been tried.

**A recording without a class.** Lectern has to know the language before it hears the words. It takes the class that your timetable has at that time. Without one, it takes the language that all your classes share, or else English. If the words then show that the recording belongs to a class in another language, it is transcribed again in that one.

**Changing the language later.** New recordings use the new language, and a draft that still waits for the accurate pass is made again. Finished transcripts stay as they are. To do those again too, type this in the [window for scripts](#running-a-script-by-hand). The old files move to `Replaced/language/`, and a recording that is gone keeps its transcript:

```sh
./transcribe_meetings.py --in-language "Calculus" --dry-run
./transcribe_meetings.py --in-language "Calculus"
```

How well it works is on [Accuracy](guide/accuracy.html#other-languages). No lecture in another language has been measured, only sentences read aloud.

## Settings

Every setting is in the app, except three that Lectern reads only when it starts (under
**Advanced settings…** below); `install.sh` takes none. The app writes pipeline choices into the launchd
agents' environment (`~/Library/LaunchAgents/com.$USER.meeting-transcriber*.plist`) and keeps a
copy in `~/Library/Application Support/Lectern/setup.json`, which a re-install applies
again.

**Set up…** (Lectern menu, or Settings → General):

| In the app | Variable | Default |
|---|---|---|
| Where should recordings go? | `MEETINGS_DIR` | iCloud Drive/Meetings. Any other folder works too, such as one that Dropbox, Google Drive or Syncthing keeps in sync |
| Which model? (and Settings → Models) | `models.json` choice; `ASR_MODEL` / `ACCURATE_MODEL` only without one | the pair recommended for this Mac |
| Cloud clients (Settings → Models) | `cloud-clients.json` | none: both passes stay on this Mac |

**Transcription** and **Claude** in Settings → General. A change counts at once. One about when, where, or
Claude starts the jobs again, so a pass that is running can start over:

| In the app | Variable | Default |
|---|---|---|
| Draft | `ONLY_ON_AC`, `TRANSCRIBE_WHEN` | soon, on battery too |
| Accurate pass | `ACCURATE_HOST` | empty: this Mac, overnight |
| When this Mac is asleep | `NIGHT_START` / `NIGHT_END` (`0`/`0` = fast drafts only, `22`/`5` = over midnight), the 1:30 wake | `1` / `7`, no wake |
| Claude → Sort recordings with Claude Haiku | `CLASSIFIER` | `rules`: timetable and word lists only, nothing leaves the Mac. On: `haiku`, falling back to the rules |
| Claude → Write study notes | `NOTES` | `0`. On: `1`, for lectures of 10 minutes or longer in a class with an `@folder:` line |

**App icon** (Settings → General) is kept with the app's own preferences
(`appIconColour`, `appIconLook`), not in the agents or `setup.json`: Amber, and Automatic on
macOS 26 and later.

**Factory reset…** (Settings → General) asks first, then puts every setting back
to how Lectern shipped: audio, hotkeys, the menu bar, the record reminder, the naming
scheme, Set up…, Transcription, Claude, Classes, Advanced settings…, the app icon, the recommended
models, and the integrations (Canvas, cloud clients, and Lectern's Google Calendar
sign-in). A timetable you added goes too. It first turns off the [link to your iPhone and iPad](#recordings-from-your-iphone-or-ipad),
the same way the switch does. Recordings, transcripts, word lists, downloaded models, the private runtime,
and the recordings folder stay. So does the 1:30 wake: turn it off in **Set up…**.

**Hotkeys** (Settings → Recording) is the same kind of preference. There is no
global shortcut by default (`recordHotKeyCode` is `-1`). Click the control, press a
shortcut that includes Control, Option, or Command, and it is saved as
`recordHotKeyCode` and `recordHotKeyModifiers` (the Cocoa modifier flags). Clear
removes it. The shortcut starts a microphone recording, the same as **Record**,
and works while another app is in front. If a recording is already running, the
same shortcut stops and saves it. **File → Record** stays ⌘R and still only works
while Lectern is open. A shortcut that is only a modifier, or a key with no
Control, Option, or Command, is refused. If another app already holds the
shortcut, Settings says so and keeps the previous one. Lectern registers it with
Carbon, so Accessibility permission is not needed.

**Menu bar** (a pane of Settings) is the same kind of preference, all on by
default except the icon, which starts as the microphone (`menuBarIcon`):
`menuBarOn` shows Lectern in the menu bar; `menuBarDotOn` and `menuBarTimeOn` are
the red dot and the elapsed time while recording; `menuBarItemRecord`,
`menuBarItemSystemAudio`, `menuBarItemClass`, `menuBarItemOneOff`,
`menuBarItemMarks`, `menuBarItemProblem`, `menuBarItemOpen` and `menuBarItemQuit`
choose the status menu. The three marks can also be set apart as
`menuBarItemMarkFollow`, `menuBarItemMarkMatters` and `menuBarItemMarkDeadline`.
`menuBarItemOrder` is the editor's comma-separated order (`stop`, `record`,
`systemAudio`, `class`, `oneOff`, `markFollow`, `markMatters`, `markDeadline`,
`problem`, `open`, `quit`). An install that has never saved an order still
follows the switches, in that default order. **Customize menu…** opens the
editor window. Off for the menu bar leaves the Dock app and the window.
**Stop & save** stays on the menu while a recording is running.

**Advanced settings…** (Lectern menu, or Settings → General). An empty field is the default.
`LIVE_DRAFT`, `LIVE_CHUNK_S` and `CANVAS_MCP_URL` are not in that window. Lectern reads them when
it starts: quit it, then open it from Terminal with the one you want, for example
`open --env LIVE_DRAFT=0 -a Lectern`. It applies until you quit Lectern again.

| Variable | Default | Meaning |
|---|---|---|
| `DIARIZER` | `pyannote` | `pyannote` = community-1: any number of speakers, uses the headcount hint. `nemotron` = NVIDIA Nemotron 3: at most 8 speakers, ignores the hint |
| `SETTLE_SECONDS` | `60` | A dropped or synced file must be unchanged this long before it's processed. A recording Lectern itself saved writes a `.ready` marker and skips this wait. The job waits out any remaining settle time in the same run rather than leaving the file for the 10-minute fallback |
| `LIVE_DRAFT` | `1` | `0` = do not draft while recording. The draft then starts after Stop, as before |
| `LIVE_CHUNK_S` | `90` | Seconds of new audio before the live draft bursts through the next stretch. A value over 30 is rounded up to the next multiple of 30. Below 30 the words come sooner, from shorter windows, and more of them are wrong |
| `VOCAB_MIN_SIM` | `0.85` | How closely a heard word must match a vocab term before it's swapped |
| `SLIDE_TERMS` | `0` | `1` = give the accurate model the distinctive words of the course slides that match a lecture. Only Qwen3-ASR and cloud clients take such hints. A deck you attached always adds its words |
| `CLASSIFY_MARGIN` | `2.0` | (Rules) How clearly the best class must beat the runner-up before a file is auto-sorted by content |
| `CLASSIFY_MIN_SCORE` | `0.8` | The least a class must score at all before a file is auto-sorted into it |
| `CLASSIFY_BREADTH` | `10` | Different class terms that must be heard for a full score |
| `SEM_MIN` / `SEM_GAP` | `0.55` / `0.05` | (Rules) How close what was said must be to one class, and how far ahead of the next, before semantic similarity sorts it |
| `TIMETABLE_WINDOW` / `TIMETABLE_MIN` | `25` / `2` | Minutes either side of a start time that count as the same weekly slot / earlier recordings needed in it |
| `CLASSIFIER_MODEL` | `haiku` | Model alias for `claude -p` when sorting |
| `CLASSIFIER_MIN_CONFIDENCE` | `0.7` | Below this, Haiku's answer counts as "don't know" and the file stays unsorted |
| `CLASSIFIER_TIMEOUT` | `90` | Seconds to wait for Haiku before using the rules |
| `NOTES_MODEL` / `NOTES_PER_RUN` / `NOTES_TIMEOUT` | `sonnet` / `4` / `420` | Study notes: the `claude -p` model, how many lectures per run, seconds per lecture |
| `CLAUDE_BIN` | auto | Where the `claude` binary is (default `~/.local/bin/claude`, or PATH) |
| `ACCURATE_REMOTE_DIR` | `meeting-asr` | On the GPU host, the folder under `$HOME` holding `venv/` and `jobs/` |
| `ACCURATE_WAIT_MINUTES` | `10` | How long one run keeps collecting the jobs it sent before it hands back to the 30-minute schedule |
| `STUCK_MINUTES` | `120` | (Watchdog) How long a recording may sit in the Inbox. With **Draft: Overnight**, and on an Intel Mac, a day longer |
| `STALE_MINUTES` | `60` | (Watchdog) How long the Mac may be awake without the fast pass finishing a run |
| `DRAFT_DAYS` | `3` | (Watchdog) Days a lecture may stay a fast draft |
| `REPEAT_HOURS` | `6` | (Watchdog) Hours between repeat notifications for the same problem (drafts: 24) |

`VOCAB_MIN_SIM` only changes drafts written by Parakeet on a Mac with Apple Silicon.

### Running a script by hand

You rarely need this. A file dropped on the window is transcribed by itself, and **Run now** on
**Activity** starts the accurate pass.

The scripts are inside the app. Paste these lines into a new Terminal window. After that, every
`./transcribe_meetings.py` and `./watchdog.sh` command in this guide works in that window as
printed.

```sh
cd /Applications/Lectern.app/Contents/Resources/Pipeline
export PATH="$HOME/Library/Application Support/Lectern/runtime/python/bin:$PATH"
export MEETINGS_DIR="$HOME/Library/Mobile Documents/com~apple~CloudDocs/Meetings"
export CLASSIFIER=rules NOTES=0
```

- The first line goes to the scripts. A Lectern you built yourself is in
  `~/Applications/Lectern.app`.
- The second puts Lectern's own Python first.
- The third is the default recordings folder. If you chose another one in **Set up…**, put that there.
- The last keeps Claude off in this window, also when its boxes are ticked. In 0.0.18 a script run
  by hand does not know which Claude boxes you ticked: without this line it sorts and writes study notes with Claude whenever
  the `claude` command is installed.

The models, the cloud clients and the naming scheme need no line. The scripts read those choices
themselves.

For one run by hand, the scripts still read environment variables: `MODEL_FAST` /
`MODEL_ACCURATE` override the saved model choice (a menu id such as `cohere-nano`, `cohere2`,
`v2`, `qwen17-8bit`, `off`), and any variable above works the same way. What you don't set is
taken from the overnight agent Lectern installed, so a run by hand uses your meetings folder and
follows the two Claude boxes. Up to 0.0.18 it did not. When that agent's file can't be read, the
draft's agent says it. Where neither says that a box is ticked, or there are no agents, nothing goes
to Claude: only `CLASSIFIER=haiku` and `NOTES=1`, written exactly like that, turn it on. Up to 0.0.18
a missing setting counted as ticked.

The two agents go by the same rule on their own runs, and look again before each lecture they send:
launchd can hold on to settings from before a change. A switch that Settings saved as off wins
over an agent's file that still says yes, and then `NOTES=1` typed for one run is not enough either:
tick the box first.

To transcribe a file by hand, without moving it anywhere:
`./transcribe_meetings.py ~/Downloads/call.m4a`

## Uninstall

If this Mac wakes at 1:30 for Lectern, turn that switch off in **Set up…** first. Without Lectern,
open Terminal and run `sudo pmset repeat cancel`. It asks for your login password and removes every repeating wake.

If the [link to your iPhone and iPad](#recordings-from-your-iphone-or-ipad) is on, turn it off first, in
**Settings → Integrations**. That removes this Mac and its class times from iCloud. Otherwise they stay there.

Open Terminal, paste this, and press Return:

```sh
for p in $(find ~/Library/LaunchAgents -name com.julian.lectern.plist -o -name 'com.*.meeting-recorder.plist' -o -name "com.$USER.meeting-transcriber*.plist" -o -name "com.$USER.voicememo-*.plist"); do
  launchctl bootout gui/$(id -u) "$p"; rm "$p"
done
osascript -e 'quit app "Lectern"' -e 'quit app "MeetingRecorder"'
rm -rf /Applications/Lectern.app ~/Applications/Lectern.app ~/Applications/MeetingRecorder.app ~/Applications/VoiceMemoImporter.app
```
Your recordings and transcripts stay where Set up… put them. What the link to your iPhone and iPad put
in iCloud can stay too; [this says how to delete it](#recordings-from-your-iphone-or-ipad). These
stay as well; delete them if you want nothing left:

- `~/Library/Application Support/Lectern/`: the app's choices, its private Python and ffmpeg, the
  accurate pass's tools, cloud client keys, the Canvas and Google sign-ins, and copies of recordings
  with your typing softened. A recording that was never saved would be here as well.
- `~/Library/Logs/meeting-transcriber.log`, and in `~/Library/Caches/` everything that starts with
  `meeting-transcriber` or `lectern`. `~/Library/Caches/pip/` has what is left from installing the accurate
  pass's tools; other Python programs on this Mac use the same folder.
- In `~/Library/Preferences/`, `Caches/`, `HTTPStorages/` and `WebKit/`, the items with
  `com.julian.lectern` or `meeting-recorder` in their names: the app's own preferences.
- The models. **Settings → Models** removes only those the current choice does not use. The rest are
  in `~/Library/Application Support/FluidAudio/Models/` and, in `~/.cache/huggingface/hub/`, in the
  folders with `cohere-transcribe`, `Qwen3-ASR` or `Qwen3-0.6B` in their names.

## Classes and custom vocabulary

A class is simply a word list at `iCloud Drive/Meetings/Vocab/<Class>.txt`: the file name is the
class's name, used for its `Transcripts/` and `Processed/` folders, the recorder's menu and
transcript names. A class on your timetable gets one with its first recording: `MATH101.txt`, with
`@match: MATH101`. Rename the file to call the class something else, and keep that line; lectures already
filed stay in the old folder. If you wrote a list for that class yourself, put `MATH101` on its `@match:` line,
or Lectern starts a second class (unless `MATH101` recordings are already filed under yours). To write one yourself, start from the examples in [`examples/vocab/`](../examples/vocab/) (copy one,
rename it, edit its `@` lines). There is also an optional
`Vocab/_common.txt`, which applies to every recording.

| Line | Meaning |
|---|---|
| `@match: Calc, MATH101` | Other names in file names and calendar events that mean this class |
| `@about: …` | One line on the course, used when telling classes apart |
| `@folder: ~/School/MATH101/Lectures` | The class's folder for lectures (optional). Copies of its transcripts go there, and it turns on Instructor and Student labels, study notes, and more: see [Copies in your course folders](#copies-in-your-course-folders) |
| `@sources: ~/School/MATH101` | A folder of course files that **Refresh from documents** reads for new terms (optional) |
| `@language: fr` | The language of the class's lectures, when it is not English: a code (`fr`) or a name (`French`). The Dictionary page writes this line. See [Languages](#languages) |
| `@remind: lectures, tutorials` | Which calendar events get a record reminder (default: lectures) |
| `@noclass` | Vocabulary for a folder that isn't a class (see below). **One-off recording** writes this. |

Every other line is one term. After a colon come misheard versions of it, which Lectern always
replaces with the term:

```
Toulmin: Toolman, Tolman
steelmanning: seal manning
Perry scheme: Perry screen
civility
```

A comment needs a line of its own that starts with `#`. Anything else on a term's line becomes
part of the term.

**Only list misheard versions that would never be a correct word in that class.** For example,
list "Toolman", never "stability", because they are always replaced.

The app can write such a line for you: [correct the word in a transcript](#correct-a-paragraph), and it
offers to add it.

A term with nothing after it, such as `civility`, helps Lectern tell which class a recording
belongs to. What else it does depends on the model. Cohere, the default for both passes, takes no
hints: if it keeps getting a name wrong, add the wrong spelling after a colon. Parakeet drafts
match terms by sound. `VOCAB_MIN_SIM` (default 0.85) sets how strict that is; lower values catch
more but start swapping in ordinary words: at FluidAudio's own default, "two minutes" became
"Toulmin". (On an Intel Mac Parakeet replaces only the misheard versions you list.) Qwen3-ASR gets up to 120 of the terms as hints, and a cloud client the first 40.
OpenAI, Groq, and custom servers get them up to 800 characters in all, and Deepgram's Nova-3 up to
about 1,000. Deepgram's older models take only the ones that are a single word, and AssemblyAI none
of more than six words.

A recording belongs to a class if one of these holds:
1. it's dropped into `Inbox/<Class>/`;
2. its file name contains the class name or an `@match` name (`Calc_otter_ai.mp3`, `MATH101 week 3.m4a`);
3. Lectern recorded it for a class of your timetable, also when that class has no word list yet. If the
   lectures of that class are already filed under another one, the rules below decide, as they did for those.

Otherwise the class is worked out after the fast pass, by the rules below. They use the timetable and the word
lists only, and nothing leaves the Mac. With Claude Haiku turned on, it decides when it can be reached, and the
rules when it can't.

#### Haiku (opt-in: Settings → General → Claude, `CLASSIFIER=haiku`)

`claude -p --model haiku` is given each class's name, `@about:` description and
first 25 terms, the recording's title, start time and length, the weekly-slot history
as a hint, and three 350-word excerpts (near the start, the middle, late on). It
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

#### The rules (the default, `CLASSIFIER=rules`)

A recording belongs to a class if, checked in this order:

1. **it started in a weekly slot that has always been one class.** The start time
   comes from the file name (`2026-10-02 14.11 …`, which the menu bar recorder
   produces). If at least 2 earlier recordings
   (`TIMETABLE_MIN`) began on the same weekday within 25 minutes
   (`TIMETABLE_WINDOW`), and all are in one class, that's the class. Nothing to
   configure: the timetable is read from what's already sorted. Measured on 41
   timed lectures: 22 weekly slots, none shared between courses.
2. **its content matches one class's vocabulary clearly.** After the fast pass, the
   transcript is scored against every `Vocab/<Class>.txt`; the winner must beat the
   runner-up by 2× (`CLASSIFY_MARGIN`) **and** score at least 0.8 itself
   (`CLASSIFY_MIN_SCORE`). The score is vocabulary hits per 1000 words, scaled
   down when fewer than 10 different terms are heard (`CLASSIFY_BREADTH`). Real
   lectures score a median of about 11; without the floor, two AI-conference
   talks with tiny scores were once filed as Programming.
3. **what was said is semantically close to one class.** When the word list doesn't
   decide, the transcript is compared with each class's `@about` line and terms by
   the Mac's on-device sentence embedding. Nothing is uploaded. The nearest class
   is used only when it scores at least 0.55 (`SEM_MIN`), leads the runner-up by
   0.05 (`SEM_GAP`), and is closer than a club meeting, a conference talk, or a
   deadline announcement. This rule works for lectures in English only. A recording whose name already contains the class is not
   re-sorted. **New recording** on **Today** names no class, so these rules sort it. If you choose it
   while a class is on, the weekly slot doesn't count, only what was said.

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

A class's word list can name the folder where you keep its lectures:

```
@folder: ~/School/MATH101/Lectures
```

After the fast pass, the transcript `.md`, the current `.json`, the `.srt`, study
notes, and the summary of an imported lecture are copied there. The accurate pass
replaces those copies when it upgrades the draft. If you corrected one, your version is kept first, in
`Meetings/Replaced/<Class>/` as `<name> (course folder).md`, and the log says so. The draft kept as `.fast.json`
stays in `Meetings/Transcripts/` only. `Meetings/Transcripts/` remains the source of
truth, so deleting a copy in the course folder loses nothing. While the folder can't be reached,
because its disk is not connected, the lecture is finished without the copy, and each later run
tries to make it.

The line does more than copy. Only a class with `@folder` gets:

- **Instructor** and **Student** labels instead of numbered speakers;
- study notes, when they are turned on;
- slide markers from the PDFs beside that folder, such as `~/School/MATH101/Slides/`.
  A deck you attach, and slides from Canvas, work without it;
- a notification when a lecture's audio is poor;
- the check for two recordings of one lecture;
- lecture names that use the course code, which is the folder above (`MATH101`).
  Without the line they use the class's own name.

A class without an `@folder` line stays in `Meetings/Transcripts/<Class>/` only.
Unsorted recordings aren't copied anywhere.

To copy every existing transcript again, [by hand](#running-a-script-by-hand):
`./transcribe_meetings.py --publish-all`.

To add a class, create `Vocab/<ClassName>.txt`. Settings → Integrations → Canvas can write one per class
from that class's Canvas documents. **Settings → Dictionary** shows each class's list, where
the terms came from, and **Refresh from documents** to gather terms again. A lecture of
that class uses `Vocab/<Class>.txt` for both passes, and every misheard version in it is replaced
after each pass.

### What goes in a word list

Terms already heard in the course, plus topics still to come from its syllabus. Rules that
testing produced:

- **Keep terms distinctive to the course.** A term two courses share can't help
  tell them apart: "free body diagram" was in both Physics and Structures until
  it was removed from Physics. "potential energy", "center of mass" and
  "resonance" were left out of Physics for the same reason. Avoid generic words too
  ("friction", "uncertainty").
- **With a Parakeet draft, avoid a term that is just a common word in another
  form.** "kilonewton" made it write "kilonewton" for "kilonewtons", and "method of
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

**One-off recording** does this for you: it starts at once, files the recording in
`Inbox/One-off/` (or `Inbox/<event>/` when that event is on the calendar now),
and writes the matching `Vocab` file with `@noclass`. A one-off is then named from
what was said; an event keeps its own name. For Lectern to know an event on your
calendar, make its word list yourself: `Vocab/Career fair.txt` with the single line
`@noclass`, named as the event is on the calendar. Nothing is ever auto-sorted into an `@noclass` folder, the
recorder's "Record for class" menu leaves it out, and its terms and aliases are
used when the accurate pass re-transcribes that folder's recordings. A later
file whose name contains the event is filed there too.

Once finished with, they can leave the pipeline altogether: move the folder, with its
transcripts, audio and word list, out of `Meetings/` (say to `Meetings/Other/`).

## Importing old recordings (Otter and other apps)

Open **Settings → Integrations** and use **Transfer / Import**. Pick the source
or leave it on Automatic, drop or choose the export (a folder, zip, or set of
files), check the preview, then import. A plain recording can still be dropped
anywhere on the main window.

Lectern puts a transcript and a recording together when their names say so, such as `Calc.m4a` and
`Calc_transcript.docx`, or when a folder you import has one recording and one transcript. If it
can't tell, it does not guess: the transcript is shown as a lecture of its own, marked **no audio**, or as
unmatched. A plain text file without times counts as a transcript only when its name says so: call it
`Week 1_transcript.txt` and drop it again. To join the two, pick the transcript with
**Pair transcript…** in the recording's row.
**No transcript** in the same menu takes one away again, and it can then be given to another recording. What is left out is listed under the
lectures with the reason: a summary, a chat, a file that can't be read, or a recording Zoom has not
finished.

You don't have to rename the files of Zoom, Teams, or Google Meet, and you can import many meetings
at once. Zoom on your computer gives the files of every meeting the same names, so each lecture is
named after its folder: `2026-09-25 14.10.33 Statics` becomes `2026-09-25 14.10 Statics`. Zoom's
cloud recordings have Greenwich time (GMT) in their names, and Lectern turns it into this Mac's:
`GMT20260925-181000_Recording.m4a` becomes `2026-09-25 14.10` in Toronto. Teams and Google Meet put
the date and time into the name of the recording. When a meeting has several transcripts, Lectern
takes the one with speakers and times. In a folder of its own, a recording keeps your notes when they
have its name or none of their own, such as `notes.docx`. Beside a recording that has a transcript,
`Bio notes.txt` stays a text of its own.

When there is a recording, Lectern labels the speakers and measures the times itself. In a lecture
that is only text, both come from the imported transcript. When it has none, Lectern does not guess:
all of it is `Speaker 1`, or `Unknown Speaker` where only some of it has a name, and the times are estimated from the number of words. A name before a colon counts as a speaker
when it comes back later in the text, or when the name of the file says that it is a transcript, so
`Newton: F = ma` in your own notes stays a line of text.

If something can't be imported, the rest of the export is imported all the same. The report under
the preview names each file that failed and the reason, such as `no words in Week 1.vtt`, and a
transcript that failed is moved to `Meetings/Failed`, where **Activity** lists it. Text without a
recording that waits in the Inbox and fails later gives a notification with the reason. When a
recording fails, its transcript goes to `Meetings/Failed` with it, and follows when you move the
recording back into `Inbox/`.

The assistant recognises Otter.ai, Descript, Rev, Fireflies.ai, Notta, Trint,
Sonix, Happy Scribe, Temi, MacWhisper, Word / OneNote / Teams, Zoom,
Google Meet / Google Recorder, and Grain, tl;dv, or Fathom when the export is
a normal audio plus transcript bundle. Lectern's own transcript stays the
source of truth: imported text is kept beside it for pairing, dates, keywords,
and comparison. The export folder is not rewritten.

If the export has audio, Lectern re-transcribes it. If it only has text, the
imported text becomes a lecture you can still file and read, and the assistant
says there is no audio to re-transcribe. Audio with no transcript is a normal
Inbox recording.

You can still drop files straight into `iCloud Drive/Meetings/Inbox`. There a recording is paired
with its companion files by name. A transcript without a recording, and the files of Zoom on your
computer, need **Transfer / Import**. Otter
exports look like this; other apps pair the same way, including repeats with
` (1)`:

```
Calc_otter_ai.mp3        Calc_transcript.docx        Calc_summary.txt
Calc_otter_ai (1).mp3    Calc_transcript (1).docx    Calc_summary (1).txt
```

For each recording, the transcriber does the following:
- **pairs it with its companion files** by name (`Calc…` ↔ `Calc…`, `(1)` ↔ `(1)`)
- **names the output by the date and time** in the file's name, or else by the date in the transcript, e.g. `Transcripts/Calculus/2026-09-25 Calculus.md`
- **saves the original text next to ours**, as `….otter.txt` and `….otter-summary.txt` for Otter, or `….import.txt` for the other apps
- **adds Otter's "SUMMARY KEYWORDS"** for that lecture to the vocabulary for that run
- moves the recording and its companion files to `Processed/<Class>/` when they came through the Inbox

If the files are already on the Mac, you can skip the iCloud upload,
[by hand](#running-a-script-by-hand), with
`./transcribe_meetings.py ~/Downloads/otter/` or
`./transcribe_meetings.py --from zoom ~/Downloads/zoom-export`.
Automatic is the default. Transcripts still land in `Meetings/Transcripts`,
and the originals aren't moved. What is in a zip, or in a Zoom folder, is copied into the Inbox
first and ends up in `Processed`. `--preview-import` prints what would be paired.

Speed is about 80 s per 47-minute lecture on an M3, so 10 hours of audio takes
roughly 20 minutes.

## iPhone and iPad

This guide is about Lectern on a Mac. For Windows there is a
[test version](https://github.com/Julian-Schwabecher/lectern/releases?q=windows-v), which isn't ready
to rely on. [Recordings from your iPhone or iPad](#recordings-from-your-iphone-or-ipad)
through your private iCloud are planned, and can't be turned on in 0.0.22 yet. Earlier versions had two
iPhone/iPad pieces, both removed in December 2026 and kept only in the git history:

- **The Voice Memos importer** (`importer/`, `VoiceMemoImporter.app`), which copied memos
  synced from an iPhone or iPad into the Inbox, and the **iPhone or iPad** choice that Set up… used to offer.
- **The iPad record reminder**: the app wrote `Meetings/record-reminder.json` for a Shortcuts
  automation that offered to start a Voice Memos recording when GoodNotes opened.

An older install keeps working until you remove it: the importer's agents
(`com.$USER.voicememo-import`, `com.$USER.voicememo-sync`) and the app stay where they are,
and the uninstall commands above still remove them. To transcribe a recording made on
another device, copy the file into `Meetings/Inbox`.

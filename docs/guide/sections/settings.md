# Settings

Every setting: where it is in the app, what it does, and its default.

Every setting is in the app, except three that Lectern reads only when it starts; those are under [Advanced settings…](#advanced-settings). `install.sh` takes none. **Settings** at the bottom left of the window, or **Lectern → Settings…** (⌘,), opens a window with six panes:

- **General**: the app icon, **Transcription**, **Claude**, **Classes**, **Set up…**, **Advanced settings…**, factory reset, and the folders
- **Recording**: the microphone, the shortcut, the record reminder, and how lectures are named
- **Menu bar**: whether Lectern is in the menu bar, its icon, what it shows while recording, and the commands in its menu
- **Models**: which model writes the draft and which one the accurate pass. See [Models](models.html)
- **Dictionary**: each class's word list. See [Classes and word lists](classes.html)
- **Integrations**: Canvas, lectures from other transcription apps, and the link to your iPhone and iPad. See [Integrations](#integrations)

The app writes pipeline choices into the launchd agents' environment (`~/Library/LaunchAgents/com.$USER.meeting-transcriber*.plist`) and keeps a copy in `~/Library/Application Support/Lectern/setup.json`, which a re-install applies again.

## Set up…

**Set up…** (the Lectern menu, or Settings → General) has the two questions of the [first launch](install.html): where recordings go, and which model, with the 1:30 wake on the same page. **Save** applies them, and what a new choice needs downloads in the background. Everything else starts at its default.

| In the app | Variable | Default |
|---|---|---|
| Where should recordings go? | `MEETINGS_DIR` | iCloud Drive/Meetings. Any other folder works too, such as one that Dropbox, Google Drive or Syncthing keeps in sync |
| Which model? (and Settings → Models) | `models.json` choice; `ASR_MODEL` / `ACCURATE_MODEL` only without one | the pair recommended for this Mac |
| Cloud clients (Settings → Models) | `cloud-clients.json` | none: both passes stay on this Mac |

**Where should recordings go?** offers **iCloud Drive**, **This Mac only** (`Documents/Lectern`), or **Another folder**. Transcripts go in the same folder as the recordings. After a change, what is transcribed already stays where it is, and a draft there stays a draft. New recordings go in the new folder, and those that still wait or that failed move there. A folder without word lists gets copies of yours. For a folder on a disk that isn't connected, the page asks you to connect it.

**Which model?** offers the pair recommended for this Mac, the other pair, and **Draft only**, each with the size of its download. A pair picked in **Settings → Models** has a row here too. When a cloud client does one of the passes, the page names it: that pass stays with the client, whatever you pick here. On an [Intel Mac](intel.html) this page is **Transcripts are made at night** and has one model. Parakeet, Qwen3-ASR, and the other models are on [Models](models.html). The choice is saved to `~/Library/Application Support/Lectern/models.json`.

**Would you like this Mac to wake at 1:30 am?** is a switch, off until you turn it on. The accurate pass runs overnight, only while this Mac is awake and plugged in. If you turn it on, macOS asks for your password when you click **Save**, and the wake replaces any other scheduled wake. Switching it off asks for your password too, and removes the wake. With **Draft only** or **Fast drafts only**, or when a cloud client or a GPU machine makes the accurate version, nothing runs at night on this Mac, so the switch is there only while the wake is still set. A draft that is set to wait for the night needs the wake too, and then the switch is always there. The same wake is also in [Transcription](#transcription-claude-and-classes).

Python and ffmpeg, the draft model, and speaker labels download first, then the accurate pass's tools and model. These files stay on this Mac. A download that fails is tried again by itself and goes on where it stopped. When Lectern quits, downloads stop until the next launch.

## Transcription, Claude and Classes

These three parts of **Settings → General** hold what **Set up…** doesn't ask: when to transcribe, a GPU machine, the overnight wake, Claude, where class times come from, and word lists from course files. A change counts at once, and what it still needs downloads in the background. A change under **Transcription** or **Claude**, except to the wake, starts Lectern's background jobs again, so a pass that is running can start over. Before **Set up…** is finished they can't be changed.

| In the app | Variable | Default |
|---|---|---|
| Draft | `ONLY_ON_AC`, `TRANSCRIBE_WHEN` | soon, on battery too |
| Accurate pass | `ACCURATE_HOST` | empty: this Mac, overnight |
| When this Mac is asleep | `NIGHT_START` / `NIGHT_END` (`0`/`0` = fast drafts only, `22`/`5` = over midnight), the 1:30 wake | `1` / `7`, no wake |
| Claude → Sort recordings with Claude Haiku | `CLASSIFIER` | `rules`: timetable and word lists only, nothing leaves the Mac. On: `haiku`, falling back to the rules |
| Claude → Write study notes | `NOTES` | `0`. On: `1`, for lectures of 10 minutes or longer in a class with an `@folder:` line |

**Draft** is when the fast draft is written:

- **Soon after a recording** — within a few minutes of the file landing, whenever this Mac is awake (`TRANSCRIBE_WHEN=soon`)
- **Only when plugged in** — the draft waits until this Mac is on power (`plugged`)
- **Overnight** — between 1:00 and 7:00, and only on power (`overnight`)

**Accurate pass** is **This Mac**, or **Another machine** with an SSH login such as `me@gpu-box`. Press Return after the login. That writes `ACCURATE_HOST`. The accurate pass then runs on that machine whenever a draft is waiting. On an [Intel Mac](intel.html) the first choice is **None**, and **Draft** is replaced by **Transcripts**, which says **At night**. Setup for the GPU host is in [How transcription works](pipeline.html). Audio leaves the Mac for that host; see [Privacy](privacy.html).

**When this Mac is asleep** offers **Don't wake it**, **Wake it at 1:30**, which asks for your password, and, when the accurate pass is on and this Mac runs it, **Fast drafts only** (`NIGHT_START` / `NIGHT_END` of `0` / `0`). That leaves every lecture a draft until you press **Run now** on **Activity**. A GPU host or a cloud client doesn't need this Mac at night, so there is a choice here only when the draft waits for the night, or while the wake is still set.

**Class times** is **Calendar or timetable**, **Not yet**, or **No classes**. A new Mac starts at **Not yet**, until a timetable or a calendar is there. Reminders are covered on [Schedule and reminders](schedule.html). **Word lists from course files** can start a class list from a folder with a syllabus, slides, or notes: **Add a class**, name it, choose the folder, and click **Make word lists**. A list that is there already stays as it is; the files themselves are on [Classes and word lists](classes.html).

Both Claude switches are off until you turn them on, and both need the Claude Code CLI (`claude`) on this Mac. Sorting sends about 1,000 words of an unsorted transcript, and a short description of each of your classes, to Claude Haiku. Study notes send the whole transcript to Claude Sonnet. [Privacy](privacy.html) lists everything that goes with them. Check your school's rules before turning either on.

## General, Recording and Menu bar {#general-and-recording}

These choices are kept with the app's own preferences, not in the agents or `setup.json`.

**Audio.** **Input** is Automatic (this Mac's microphone, or a desk mic, while AirPods are connected) or a named input until it is unplugged. **Input volume** is the level of the microphone a recording will use. **Quality** is Compact (64 kbps), Standard (96 kbps), or High (160 kbps). **Microphone mode** shows what macOS does to the sound of the microphone, and **Change…** opens the choice in Control Center; Voice Isolation can filter out a lecturer across the room. **Soften my typing** (`softenTyping`, off by default) saves a second copy of a microphone recording for playback, with the clicks of your own keys turned down. See [Recording](recording.html).

**Hotkeys.** There is no global shortcut by default (`recordHotKeyCode` is `-1`). Click the control, press a shortcut that includes Control, Option, or Command, and it is saved as `recordHotKeyCode` and `recordHotKeyModifiers` (the Cocoa modifier flags). Clear removes it. The shortcut starts a microphone recording, the same as **Record**, and works while another app is in front. If a recording is already running, the same shortcut stops and saves it. **File → Record** stays ⌘R and still only works while Lectern is open. A shortcut that is only a modifier, or a key with no Control, Option, or Command, is refused. If another app already holds the shortcut, Settings says so and keeps the previous one. Lectern registers it with Carbon, so Accessibility permission is not needed.

**Menu bar.** All on by default except the icon, which starts as the microphone (`menuBarIcon`): `menuBarOn` shows Lectern in the menu bar; `menuBarDotOn` and `menuBarTimeOn` are the red dot and the elapsed time while recording; `menuBarItemRecord`, `menuBarItemSystemAudio`, `menuBarItemClass`, `menuBarItemOneOff`, `menuBarItemMarks`, `menuBarItemProblem`, `menuBarItemOpen` and `menuBarItemQuit` choose the status menu. The three marks can also be set apart as `menuBarItemMarkFollow`, `menuBarItemMarkMatters` and `menuBarItemMarkDeadline`. `menuBarItemOrder` is the editor's comma-separated order (`stop`, `record`, `systemAudio`, `class`, `oneOff`, `markFollow`, `markMatters`, `markDeadline`, `problem`, `open`, `quit`). An install that has never saved an order still follows the switches, in that default order. **Customize menu…** opens the editor window. Off for the menu bar leaves the Dock app and the window. **Stop & save** stays on the menu while a recording is running.

**Record reminder.** **Ask to record on this Mac when a class starts** is on by default. **Ask** is how long after the start it asks (10 minutes by default). See [Schedule and reminders](schedule.html).

**Naming scheme** picks how a generic lecture is named. The same choice is on Models. It is kept in `~/Library/Application Support/Lectern/naming.json`. See [Transcripts](transcripts.html).

**App icon** is kept as `appIconColour` and `appIconLook`: Amber, and Automatic on macOS 26 and later. The nine colours are Amber, Coral, Red, Plum, Indigo, Teal, Green, Navy and Graphite. Each comes on a light tile and on a dark one. **Appearance** under the colours is Light, Dark, or on macOS 26 and later Automatic.

**Rerun onboarding…** plays the first-launch walkthrough again, like **Help → How Lectern works…**. It changes nothing.

**Factory reset…** asks first, then puts every setting back to how Lectern shipped: audio, hotkeys, the menu bar, the record reminder, the naming scheme, Set up…, Transcription, Claude, Classes, Advanced settings…, the app icon, the recommended models, and the integrations (Canvas, cloud clients, and Lectern's Google Calendar sign-in). A timetable you added goes too. It first turns off the [link to your iPhone and iPad](#iphone-and-ipad), the same way the switch does. Recordings, transcripts, word lists, downloaded models, the private runtime, and the recordings folder stay. So does the 1:30 wake: turn it off in **Set up…**.

## Advanced settings…

**Advanced settings…** (Settings → General). An empty field is the default. Most people never need these.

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

The window groups these as Transcription, Sorting into classes, Claude, GPU machine, and Watchdog. `VOCAB_MIN_SIM` only changes drafts written by Parakeet on a Mac with Apple Silicon. What each watchdog threshold is for is on [Troubleshooting](troubleshooting.html).

`LIVE_DRAFT`, `LIVE_CHUNK_S`, and `CANVAS_MCP_URL` (see [Schedule and reminders](schedule.html)) are not in the window. Lectern reads them when it starts. Quit Lectern, then open it from Terminal with the one you want:

```sh
open --env LIVE_DRAFT=0 -a Lectern
```

It applies until you quit Lectern again.

## Integrations

**Settings → Integrations** has [Canvas](classes.html#canvas), [lectures from other transcription apps](import.html), and the link to your iPhone and iPad.

### iPhone and iPad

> **Not in Lectern 0.0.22 yet.** The switch for this is there but can't be turned on, and the iPhone and iPad app isn't out. It is planned for a later update.

**Recordings and class times** is one switch for both, off until you turn it on. While it is off, Lectern makes no call to iCloud for it at all.

While it is on, a recording from your iPhone or iPad waits in your private iCloud database until this Mac has it. Lectern looks when it opens, when the Mac wakes, when it comes to the front, and about every 2 minutes, only while Lectern is open. **Check now** looks at once. The card shows when iCloud last answered, the recording on its way, and how many wait in iCloud. What happens to a recording is on [Recording](recording.html#recordings-from-your-iphone-or-ipad), and what is stored is on [Privacy](privacy.html#the-link-to-your-iphone-and-ipad).

This Mac also sends your classes through iCloud: their names, times and rooms, including those from Google Calendar, from the first day of last month to 8 weeks ahead, and whether it has a recording of each. It sends them when they change, and otherwise once a day. An event that is not a class is sent the same way once it has a word list of its own, with `@noclass`. They go one way: change classes on this Mac. If a calendar can't be read, the classes that were sent last stay. **Clear schedule** on the Schedule page empties them.

- **Turning it off** removes this Mac and its class times from iCloud. Recordings that still wait stay in iCloud. Transcripts already sent stay until you delete the lecture on your iPhone or iPad. Recordings this Mac already has stay on it.
- **If you change the recordings folder** while it is on, new recordings go to the new folder's Inbox. Whether that folder is in iCloud Drive makes no difference: the link doesn't use iCloud Drive.
- **If another Apple Account is signed in** on the Mac, the link turns itself off and the card says so. Turn it on again to use the new account's iCloud.
- **With two Macs** that have it on, one of them takes each recording. Each sends its own classes.

A copy you build yourself can't have it: iCloud lets in only an app signed by the developer account that owns the storage. There the switch is disabled, and the card says that this build can't use it. It takes a build that is signed for it.

## Running a script by hand

You rarely need this. A file dropped on the window is transcribed by itself, and **Run now** on **Activity** starts the accurate pass.

The scripts are inside the app. Paste these lines into a new Terminal window. After that, every `./transcribe_meetings.py` and `./watchdog.sh` command in these docs works in that window as printed.

```sh
cd /Applications/Lectern.app/Contents/Resources/Pipeline
export PATH="$HOME/Library/Application Support/Lectern/runtime/python/bin:$PATH"
export MEETINGS_DIR="$HOME/Library/Mobile Documents/com~apple~CloudDocs/Meetings"
export CLASSIFIER=rules NOTES=0
```

- The first line goes to the scripts. A Lectern you built yourself is in `~/Applications/Lectern.app`.
- The second puts Lectern's own Python first.
- The third is the default recordings folder. If you chose another one in **Set up…**, put that there.
- The last keeps Claude off in this window, also when its boxes are ticked. In 0.0.18 a script run by hand does not know which Claude boxes you ticked: without this line it sorts and writes study notes with Claude whenever the `claude` command is installed.

The models, the cloud clients, and the naming scheme need no line. The scripts read those choices themselves.

For one run by hand, the scripts still read environment variables: `MODEL_FAST` / `MODEL_ACCURATE` override the saved model choice (a menu id such as `cohere-nano`, `cohere2`, `v2`, `qwen17-8bit`, `off`), and any variable above works the same way. What you don't set is taken from the overnight agent Lectern installed, so a run by hand uses your meetings folder and follows the two Claude boxes. Up to 0.0.18 it did not. When that agent's file can't be read, the draft's agent says it. Where neither says that a box is ticked, or there are no agents, nothing goes to Claude: only `CLASSIFIER=haiku` and `NOTES=1`, written exactly like that, turn it on. Up to 0.0.18 a missing setting counted as ticked.

To transcribe a file by hand, without moving it anywhere:

```sh
./transcribe_meetings.py ~/Downloads/call.m4a
```

## Where settings are stored

| What | Where |
|---|---|
| Pipeline choices | `~/Library/Application Support/Lectern/setup.json`, and the agents' environment in `~/Library/LaunchAgents/com.$USER.meeting-transcriber*.plist` |
| Model pair | `~/Library/Application Support/Lectern/models.json` |
| Cloud clients | `~/Library/Application Support/Lectern/cloud-clients.json`; keys in `cloud-keys.json` (mode 0600) |
| Naming scheme | `~/Library/Application Support/Lectern/naming.json` |
| App icon, hotkeys, menu bar, reminder, audio, class colours and icons | the app's own preferences |
| Canvas | `~/Library/Application Support/Lectern/canvas.json`; the token in `canvas-token.json` (readable only by you) |
| Uploaded timetable | `~/Library/Application Support/Lectern/schedule-upload.json` |
| Google Calendar sign-in | `~/Library/Application Support/Lectern/google-calendar-tokens.json` (readable only by you) |

A re-install refreshes the program paths in an existing agent and applies the choices in `setup.json` again. What else is set in the agent stays.

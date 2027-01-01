# Lectern test bed

Every case runs in its own sandbox, and one report says what passed. Nothing on this Mac is changed: not the installed Lectern, its settings, the Meetings folder, or launchd.

```
app/testbed.sh --build                 build the app when the code is newer, then run the default suites
app/testbed.sh nightly watchdog        these suites
app/testbed.sh 'flow-*' ui-page-models these cases
app/testbed.sh --failed                what failed the last time it ran
app/testbed.sh --all                   also the suites that need the speech models or the microphone
app/testbed.sh --coverage              and list the code no case reaches
app/testbed.sh --part 1/3              a third of the work, so that several Macs share a run
app/testbed.sh --known                 the bugs that cases have found and that are not fixed yet
app/testbed.sh --list
```

It needs macOS 15 or later (for `/usr/bin/jq`), the Command Line Tools and `ffmpeg`. `--build` needs Swift 6.3, which comes with version 26.4 of the tools and needs macOS 26.2. The first build downloads Sparkle, and the first `--coverage` coverage.py. The lecture clips come from `python3 app/testdata/lectures/fetch.py`; without them the cases that play a clip are skipped, and the report counts them. GitHub runs all of it on two of its own Macs and three Linux machines, without the clips, for `main` and for every pull request that is ready for review; the top of `.github/workflows/mac-tests.yml` says how to start it for another branch.

A pull request that changes nothing the tests read starts no Mac. `.github/mac-tests-needed.sh` has the list of those paths: a case that reads one of them has to take it off.

## What each suite covers

| Suite | What it checks |
|---|---|
| `selftest` | The app's own checks (`app/selftest.sh`), one process for each part. |
| `parser` | Every timetable in `app/testdata/parser-db`: calendars, PDFs, pasted text and photos, and more than 1,200 small lists with what a person reads in them. |
| `shared` | The cases in `app/testdata/shared`, which Lectern for Windows has to answer alike: an account's sealed records, the classes in a calendar, and which classes were recorded. |
| `lectures` | Which class a recording's name leads to, and what a search on Lectures finds. |
| `ui` | Every page of the window and of Settings: what it says, its layout at three sizes, in light and in dark. |
| `windows` | What the controls do: models, cloud clients, naming, the menu, the schedule, Set up…, Factory reset, the link to the iPhone and iPad, the reminder, and files that change while the window is open. |
| `handover` | Hand Over Lectures: what is in the file for a study tool, what it says is missing, names, sizes and dates, the note before the first one, and that the transcripts stay as they are. |
| `intel_app` | The window on an Intel Mac, played by `LECTERN_INTEL=1`: Today, Activity and Settings say that transcripts are made at night. |
| `flow` | A real lecture clip played into the recorder, from Record to the saved file. |
| `jobs` | Activity, Today and the draft card during a real run, and the Missed calendar. |
| `account_page` | Settings → Account: creating, signing in, the recovery key, every state, when Lectern syncs, export, signing out, deleting, and that nothing is asked of a server without an account. The server is a stand-in inside the app. |
| `account_client`, `account_sync`, `account_shelf` | The account's parts: the server's calls and the key, what goes where, and the lectures' files. |
| `account_macs` | Two Macs with one account, and two people: everything real but the server and the Keychain. |
| `feedback` | What Report a problem… hands to the browser: the version, macOS and the Mac, and nothing about a lecture or a person. |
| `live` | The draft during a recording: every word once, a crash, the lid, a full stop. |
| `fastpass` | The first draft: turns, subtitles, word lists, import, power settings, and what happens when something breaks. |
| `language` | A class in another language: what the models are asked for, what is left out, a model that does not know the language, and a class whose language is changed. |
| `edits` | What somebody changes in a transcript in the app: that it is in every file and in the course folder, and that the accurate pass keeps it. |
| `corrections` | A corrected paragraph: every file has it, a click on a word still finds it, the accurate pass keeps it, and only a changed term is offered to the word list. |
| `intel` | A Mac with an Intel processor: recordings are worked through at night and on power only, by an engine of its own (`fakes/intel` stands in for it), and nothing of that on Apple Silicon. |
| `questions` | What stays in a lecture transcript when students speak, and how loud the models hear a quiet recording. |
| `classify` | Which class a recording is filed under: name, folder, time slot, content, Claude. |
| `privacy` | That nothing is sent to Claude, by any way there is, unless its box is ticked. |
| `nightly` | The accurate pass on this Mac: which turns are kept, notes, chapters, maths, names, full disks and stopped runs. |
| `saving` | Every way a transcript is saved, stopped before each change on the disk, with one failed write, with a full disk, and with a file that may not be changed. The next run has to end where an undisturbed one does. Without a sweep of their own: a cloud client's result (saved by the same step as this Mac's), and sending a lecture to a GPU host. |
| `remote` | The accurate pass on a GPU host: what is sent and fetched, and what happens when the host or the connection goes away. |
| `awake` | This Mac stays awake while a pass works at night, and only then: at its end, after a crash, on battery and in the morning macOS itself is asked what is still held. |
| `pipeline` | The self-tests of the pipeline's own modules. |
| `tools` | Models and downloads, cloud clients, imports from other apps, naming schemes, maths, slides. |
| `phone_inbox` | A recording from your iPhone or iPad in the recordings folder: its way into the Inbox with any name and any fault, and what the app says has become of it while the pipeline drafts it, finishes it, renames it, fails on it or does it again. |
| `imports` | Transcripts as Zoom, Teams, Otter and other apps write them: the words, names and times read from each, which recording each belongs to, and what happens to one that fails. |
| `phone_link` | The link to the iPhone and iPad, against an iCloud in a folder: a pass cut off at each of its steps, a network that goes away, two Macs, another account, a deleted zone, and the timetable that is sent there. Afterwards the audio is in the Inbox once, and was somewhere all the time. |
| `phone_trip` | The whole way of a recording from your iPhone or iPad with the real app and pipeline: Inbox, draft, night, a new name, and each state back in the iCloud in a folder. |
| `updates` | That the pipeline writes nothing into the app, so its signature stays valid. |
| `signing` | How the app is signed without a certificate, with one, and with a provisioning profile for iCloud, which profiles are refused, and that `check-signature.sh` refuses what Apple would. |
| `building` | That a built app is used again only when nothing it is built from has changed. |
| `watchdog`, `install`, `package` | The watchdog's reports, the install scripts and `record-meeting`, and what is inside the built app. |
| `guard` | The bed itself: nothing is written to this Mac, nothing shows on its screen, and no broken case or suite passes unnoticed. |
| `transcribe`, `accuracy`, `hardware` | Only with `--all` or by name: the real speech models, how many words they get wrong, and the microphone. |

Not covered: the look of a page beyond the layout faults that `audit` finds, macOS permission dialogs, updates through Sparkle, notarization, and real accounts (Google Calendar, Canvas, Claude and the cloud clients are stand-ins).

## While it runs

The windows a case opens are invisible, take no focus, make no sound and put nothing in the Dock or the menu bar (`uitestStayOutOfTheWay` in `app/uitest.swift`). `guard-out-of-the-way` fails when a window shows, takes the focus or gets a Dock icon. Sound and the menu bar have no check. Nothing listens to the room: a case that records gets a sound file. What a Mac plays is recorded only on GitHub's. The run has a low priority, so other work on the Mac goes first. Ctrl-C or a kill ends it with everything it started, and the next run removes what a crash left behind. Every process a case starts is ended with it, including what the app starts by itself.

Everything runs in the time zone of Toronto, wherever the Mac is. `TZ=Asia/Tokyo app/testbed.sh` tries another one. `BED_RESULTS=<folder>` puts the results elsewhere, for two runs at a time. What the whole Mac has only once, such as the global shortcut, is used by one case at a time (`alone` in `bed.py`), also between two runs. If the installed Lectern has ⌃⌥⌘R as its shortcut, quit it first: `selftest-controls` fails while another app holds those keys.

## Results

`results/summary.json` is the last run. `results/state.json` has the latest result of every case, so a run of one suite does not forget what failed in another. A failed case leaves its whole sandbox in `results/failures/<case>/`, with every command and its output in `commands.log`. One of the `ui` cases that share a window leaves what its steps saw. `results/ui/` has the pictures of the last window run.

| Result | Meaning |
|---|---|
| `ok` | It passed. |
| `FAIL` | It failed, crashed or ran out of time. The run goes on. |
| `known` | Its check fails because of a bug that is written down in the case. The day it passes, the case fails until the mark is removed. A case that breaks before it gets to the check, for example because a button has a new name, is a `FAIL` and not `known`. |
| `skip` | It could not run here, and the report says why. |

## How Macs share a run

`times.json` says how many seconds each case took on GitHub's Macs. `--part` gives each part the same amount of work by it, and every run starts with the longest cases. A new case counts as the middle one of its suite until it is timed. The file only decides where and when a case runs, never whether: `guard-parts-of-a-run` joins the parts and compares them with the full list, also with a file that is missing or damaged. To bring it up to date after the times have changed a lot, take the reports of a few green runs:

```
gh run download <run-id> -D /tmp/reports/<run-id>
app/testbed.sh --times /tmp/reports
```

### What runs on Linux

At most 5 of GitHub's Macs work at a time for all branches, so the cases in `linux.json` run on Linux (`--linux`), and the Macs leave them out (`--without-linux`). They are cases of the pipeline alone, which runs there unchanged: `fakes/linux/sitecustomize.py` stands in for the few calls that only macOS has. On your own Mac everything runs.

A new case runs on the Macs until it is on the list. What is about macOS, Finder, iCloud, a disk or the spelling of a file name stays there even if it passes on Linux (`MACS_OWN` in `run.py`), and so does a case with `mac=True`. A case on the list that does not exist, or is skipped on Linux, fails the run: nobody else would run it. To write the list anew, take the `summary.json` of a run or two on Linux:

```
python3 app/testbed/run.py nightly tools        in docker run --network none, with ffmpeg and zsh, best Ubuntu, whose sh is not bash
app/testbed.sh --learn-linux <folder>           with those reports in it
```

Passing is not enough: a case can pass there because nothing happened. So plant a bug in what a suite covers and see it fail on Linux before you move the suite. On Linux nothing refuses a write outside the sandbox, so `guard-real-files` speaks for the Macs only. Nothing refuses the internet either, so the bed only starts where there is none.

## How a case is kept apart from this Mac

- It gets a folder with its own home, Meetings folder, support folder, caches and launch agents.
- The app runs as a copy with its own bundle ID, so its settings are not the installed app's. Cases that run at the same time use different copies.
- `sandbox-exec` refuses writes to the real home folder, connections to anything but this Mac, the clipboard, opening other apps, and the real `launchctl` and `osascript`. `guard-real-files` fails when anything tried to write to Lectern's own files on this Mac.
- `fakes/bin` stands in for the programs around Lectern: the speech and speaker models (`fluidaudiocli`), the accurate and naming models (`venv-python`, with `fakes/lib` for the tools the night job looks for beside it), `claude`, `ssh` and `scp` to a GPU host that is a folder in the sandbox, `launchctl`, `osascript`, `brctl`, `pmset`, `caffeinate`, and `scutil` with `ifconfig` for the network. A case says what they answer with `box.plan(tool, …)` and reads how they were called with `box.calls(tool)`. Any case in which something is sent to `claude` without a plan for its answer fails, whatever it checks.

## Adding a case

Put it in a file in `suites/`. Every file there is loaded.

```python
from bed import Box, case, same, tone

@case("fastpass", "one-recording")
def one_recording(box: Box):
    "One line that says what has to be true."
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101\n")
    box.plan("fluidaudiocli", {"text": "Today we continue with the derivative."})
    audio = tone(box.inbox / "2026-11-04 14.10 Calculus.m4a", 6)
    box.pipeline(audio)
    ...
```

- `box.pipeline(...)`, `box.app(...)`, `box.run([...])` and `box.python("out(...)")` run something in the sandbox. They fail the case on a bad exit code unless it says `ok=False` or `ok=None`.
- `same(got, want, what)` and `expect(ok, message)` decide the case. Compare the whole answer, not a word in it. A check that also passes on an empty page or a missing file is not a check.
- Before you keep a case, break the code it covers and see it fail.
- A bug the case finds gets `known="what is wrong"` until it is fixed.
- `serial=True` runs a case alone, for the few that measure time or need the whole Mac.
- `Skip("why")` is for something this Mac does not have, never for something that went wrong.

The self-tests in `app/selftest.sh` run in the `selftest` suite, one process for each `part`.

## Window scripts

`Lectern --uitest-ui <folder> --script <file>` clicks through the window off screen. The `ui`, `windows` and `jobs` suites write those scripts. A control is found by its title, or by the words in its row, in the window in front before the ones behind it.

| Step | What it does |
|---|---|
| `page Today`, `page Models` | Opens a page of the sidebar (Today, Schedule, Activity, Lectures) and closes Settings, or opens a pane of Settings (General, Recording, Menu bar, Models, Dictionary, Integrations) in front of it. |
| `click Upload schedule…`, `enabled Record`, `disabled Record` | Presses a button, or checks that it can be pressed. `Use #3` is the third one with that name. |
| `click Calculus, Monday 11:00`, `click Notes`, `picked Notes` | Clicks a class in the week, or a tab, or checks which tab shows. |
| `click Draft only`, `picked Draft only` | Clicks a choice in Set up…, or checks that it is the one picked. |
| `drop Calculus · No recording = /path` | Drops a file on the area whose text has all these words. |
| `switch Row title = off`, `switched Row title = off` | Sets a switch, or checks it. |
| `choose Quality = Standard (96 kbps)`, `chosen …` | Picks from a menu, or checks what is picked. |
| `type Canvas URL = https://…`, `type End of classes = 2026-12-18` | Fills in a field, or a date by its name or the checkbox beside it. |
| `answer Reset`, `dialog text` | Names the button that closes the next dialog (it is cancelled otherwise), or checks what the dialog of the step before said. |
| `fill Time = 14:00` | What the field or menu with this name gets in the next dialog, before its button is pressed. |
| `sees text`, `refute text`, `until 5 text`, `gone 5 text` | The page, sheet or window in front says this, or will within 5 seconds; `refute`: no window does, and `gone` waits up to 5 seconds for that. The sidebar does not count: it says the same beside every page. |
| `open-window` | Opens the window as a click on the Dock icon does, still out of sight. It then keeps itself up to date and shows the draft card. With `LECTERN_TEST_COVERED=1`, or a file that says `covered`, it lies behind another window: the timers wait until the file says something else. |
| `close-main` | The red button of the main window, with other windows still open. |
| `timetable` | Reads the classes that were kept, which a test copy otherwise leaves alone. |
| `refresh` | What the window does every 15 seconds while it is open. |
| `remind`, `remind Record` | Asks about the class that is on, if it is time to, and presses a button of the banner. |
| `menu`, `menu Deadline` | The menu of the menu bar item, and picks a line of it. |
| `record-menu`, `record-menu Calculus` | The menu beside Record in the toolbar, and that it has this line. |
| `rows 4`, `row text` | How many rows the list has, or that one of them says this. Headings such as Yesterday are not rows. |
| `class Calculus`, `class Unsorted`, `class ` | The lectures of one class, those of none, or all of them. |
| `synced colour:Calculus = "Teal"`, `synced icon:Calculus = "atom"` | The account brings this setting from another Mac. The value is JSON. |
| `dot Calculus = Teal` | Checks the colour of a class's dot in the sidebar. |
| `class-choose Calculus = Icon > Atom`, `class-chosen …` | Picks from the menu a right click on a class opens, or checks which line has the tick. |
| `search text`, `find text` | Searches on Lectures, or in the toolbar from whatever page is up. |
| `start-search text`, `finish-search` | Searches on Lectures without waiting for the lectures to be read, and waits for that. What is between them sees the list of that moment. |
| `hand-over Calculus`, `hand-over 0`, `hand-over toolbar` | Hand Over Lectures… from the menu of a class, of a lecture in the list, or from the toolbar. |
| `drag-out /path` | Copies into this folder what a drag of the file in that window would give. |
| `open-lecture 0`, `seek-word` | Opens a lecture, and clicks one of its words. |
| `name-speaker 1 = Alex`, `name-speaker 1 = (own)`, `name-speaker 1` | Clicks the name above that turn and gives it another one, Lectern's own label again, or leaves the small window open. `refused-speaker 1 = Mark` wants it to be refused. `forget-names` clicks Dismiss. |
| `correct the fury`, `correct the fury = Put Back What Lectern Heard` | Presses the pencil of the paragraph that says this, or picks a line of the menu a right click on it opens. |
| `retype fury = Fourier` | Replaces these words in the paragraph being corrected, and checks that the field lies over nothing else. It doesn't save. |
| `scroll-reader text` | Scrolls the open lecture until this text is at the top edge. A `dump` says what is there in `readerTop`, and whether the recording plays. |
| `sweep-list` | Drags the edge of the list over all its widths and checks the rows at each. |
| `record`, `stop`, `mark deadline`, `wait 500` | A recording from the sound file in `LECTERN_FILE_MIC`. `stop` doesn't wait until it is saved, as in the app: `until 10 transcribing in the background` does. A script ends when everything is saved. Without that file nothing is recorded: a script never gets to the microphone. |
| `hotkey` | What the global shortcut does: starts a recording, or stops and saves. |
| `shell mv a b` | Runs a command, for what happens on the disk meanwhile. |
| `quit-event`, `quit-event rsdn` | Quits as the Dock does, or as macOS does when the Mac shuts down (`rrst` restart, `rlgo` logout). Nothing after it runs. |
| `phone-link working \| checked=300 \| waiting=2` | What the card about the iPhone and iPad shows: `off`, `starting`, `working`, `trouble` or `unavailable`, with `says=`, `note=` and `arriving=`. `phone-link itself` goes back to what this build says. |
| `phone-link-asked on, check, off` | What the card has asked of the link so far. Nothing of it reaches iCloud. |
| `phone-link-answers never` | What turning it off answers: a sentence, nothing, or never. |
| `phone-link-started`, `phone-link-started now` | That this run did not start the link; and starts it as any other launch does. |
| `quit-soon 500` | Quits after so many ms, also in the middle of a later step such as `stop`. |
| `level moving`, `level still` | Whether the sound level on Today is drawing new bars. The note says how many there are, and how many are loud. |
| `account start` | Starts the controller of the account as a launch does, with the stand-in server. It needs an `account-server.json` in the support folder. |
| `account set email=a@example.com \| key=1 \| account=1` | What the stand-in has: who is signed in, this Mac's key, whose key the account has, `lectures`, `waiting`, `unreadable`, `missing`, `note`, `agreed=yes` when uploading was agreed to, `in-use=yes` for a lecture that can't be deleted now, how many seconds a pass `takes`, `person=no` for a refused Touch ID, and `fail pass=offline` for the next answer of a call. |
| `account asked hello, pass` | What was asked of the stand-in since the last of these steps, all of it. It waits up to 8 seconds for that. `account asked-all` takes any order, and `account asked-any` forgets it. |
| `account real`, `account code <file>` | The real client, key and engine with made-up lectures, for `fakes/account_server.py`. The second waits for a file with the code that the server sent, and enters it. |
| `account real-disk 7` | The same with the lectures of this sandbox, as a launch has it. The number is the key that a new account gets. |
| `account status trouble \| says=… \| email=…` | Shows a status with nothing behind it (`UItestAccount.show`). |
| `account times 300 10 60 1` | Seconds between two looks, after a change, before a new code, and between two checks for a recording. |
| `account look`, `account recording on`, `account quit`, `account forget`, `account panes 7`, `account reset-warning text` | Looks as the timer does, a recording begins or ends, Lectern quits, everything starts over, how many panes Settings shows, and what Factory reset says. |
| `delete-everywhere 0`, `delete-everywhere none` | Picks Delete everywhere… for the first lecture, or checks that it isn't offered. |
| `close` | The red button of the window in front, for any window but the main one. |
| `resize 720x480`, `appearance dark` | The size of the window in front, and the look of every window. It is light until then. A window on screen gets no taller than the screen. The note says the size it took. |
| `snapshot name`, `picture name`, `dump name` | A picture of the page or of the window in front, always light, or every word and control as JSON: the windows from the front, the sidebar, the draft card, the list with its headings, the words a search found in each row («bold»), and the text of the open lecture. |
| `picture-dark name` | A picture of the window in front in dark mode. |
| `hidden` | Checks that no window of this was or is on the screen, and that it has no focus and no place in the Dock. |
| `audit name` | Layout faults of the window in front as JSON, with its title: text cut off or too faint, things that overlap or leave the window, buttons without a name. |

Every step records `ms` and `cpuMs`. Time limits go on `cpuMs`, because other work on the Mac stretches `ms`.

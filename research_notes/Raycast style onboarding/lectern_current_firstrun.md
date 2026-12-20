# Lectern current first-run, install, permissions, and setup

Product inventory of what a new Lectern user experiences today, from clone/install through first recording and first transcript, and the gaps versus a polished Raycast-like onboarding. Research only: local codebase and docs. Uncommitted working-tree changes are noted where they affect this path.

Sources are local files under `/Users/julian/projects/lectern`. Line numbers refer to the working tree as read on 2026-12-19.

## What install.sh does, and what the user still does by hand

### Takeaway
`install.sh` is a no-options bootstrap that checks Command Line Tools, installs Homebrew Python 3.12+ and ffmpeg if needed, builds FluidAudio and Lectern.app, starts the app at login, and leaves every product choice to the app. The user still has to clone, install Command Line Tools and Homebrew themselves, grant later macOS permissions, and add classes.

### Cited Findings
- The documented install is `git clone https://github.com/Julian-Schwabecher/lectern.git`, `cd lectern`, `./install.sh`. — [README.md:123-128](README.md); [docs/GUIDE.md:47-51](docs/GUIDE.md); [docs/index.html:961-967](docs/index.html)
- `install.sh` has no options. Comment at the top: least needed to get a first transcript; checks Command Line Tools, Homebrew Python 3.12+ and ffmpeg (installs the last two with brew); builds FluidAudio; builds Lectern.app and starts it at login; the app loads its own launchd agents and the watchdog. — [install.sh:1-10](install.sh)
- It runs `install-agents.sh`, then `app/build.sh --login`. If `setup.json` already exists, it runs `Lectern --apply-setup`. — [install.sh:20-31](install.sh)
- After success it prints: Lectern is the Dock app and the menu-bar microphone; Set up… is folder, models, and the 1:30 wake; More settings… is timing, GPU machine, Claude, class schedule, word lists; Advanced settings… is speaker labels, sorting thresholds, the watchdog. — [install.sh:37-45](install.sh)
- `install-agents.sh` exits if `xcode-select -p` fails, telling the user to run `xcode-select --install` and try again. It does not install the Command Line Tools. — [install-agents.sh:11-14](install-agents.sh)
- If Homebrew is missing and Python 3.12+ or ffmpeg is needed, it exits and tells the user to install Homebrew. It does not install Homebrew. — [install-agents.sh:15-16](install-agents.sh); [install-agents.sh:32-36](install-agents.sh)
- If Python 3.12/3.13/3.14 or ffmpeg is missing and Homebrew exists, it runs `brew install` for the missing pieces. — [install-agents.sh:29-38](install-agents.sh)
- It clones FluidAudio if `vendor/FluidAudio` is absent, may update it, applies a local `--serve` patch, and `swift build`s `fluidaudiocli`. — [install-agents.sh:42-70](install-agents.sh)
- `app/build.sh --login` compiles the Swift app, ad-hoc signs it, installs to `~/Applications/Lectern.app`, runs `Lectern --install-pipeline`, writes a login LaunchAgent `com.$USER.meeting-recorder` with `RunAtLoad`, and bootstraps it. — [app/build.sh:36-84](app/build.sh); [app/build.sh:141-160](app/build.sh)
- `--install-pipeline` points the draft, nightly, and watchdog agents at this app and quits; no window opens. — [app/main.swift:3294-3299](app/main.swift)
- The app, not `install.sh`, writes the launchd agents. Defaults on first write: `CLASSIFIER=rules`, `NOTES=0`, `ASR_MODEL=cohere-nano`, `ONLY_ON_AC=0`, `TRANSCRIBE_WHEN=soon`, `NIGHT_START=1`, `NIGHT_END=7`, `ACCURATE_HOST=""`. It also creates Inbox, Transcripts, Processed, and Vocab. — [app/main.swift:989-1016](app/main.swift)
- Before setup is completed, meetings default to `~/Library/Mobile Documents/com~apple~CloudDocs/Meetings`. — [app/onboarding.swift:157-158](app/onboarding.swift); [app/onboarding.swift:215-218](app/onboarding.swift)
- GUIDE says install defaults are `iCloud Drive/Meetings` (`~/Documents/Lectern` without iCloud Drive). The Swift first-launch path uses the iCloud Meetings path until Set up… is finished; `~/Documents/Lectern` is the “This Mac only” choice. — [docs/GUIDE.md:60-61](docs/GUIDE.md); [app/onboarding.swift:190-191](app/onboarding.swift); [app/onboarding.swift:215-218](app/onboarding.swift); [app/onboarding.swift:1004-1005](app/onboarding.swift)
- Accurate-pass tools (`install-accurate.sh`: mlx-audio venv) are not installed by `install.sh`. The app runs them after Set up… when the accurate pass stays on this Mac, and retries at later launches until they work. — [install.sh:8-9](install.sh); [install-accurate.sh:1-4](install-accurate.sh); [app/main.swift:1460-1479](app/main.swift); [docs/GUIDE.md:89-92](docs/GUIDE.md)
- Models download on first use; no Hugging Face token. — [README.md:133](README.md); [docs/GUIDE.md:39-40](docs/GUIDE.md)
- README still tells the user to copy a file from `examples/vocab/` into `iCloud Drive/Meetings/Vocab/`, rename it, and edit `@match:`. Canvas on Schedule can do this from a token. — [README.md:156-160](README.md)
- `install.sh` and `install-agents.sh` do not copy `examples/vocab/`. — [install.sh:1-46](install.sh); [install-agents.sh:1-71](install-agents.sh)
- Re-running `install.sh` is safe: existing agents keep settings; program paths are refreshed. — [install.sh:10](install.sh); [docs/GUIDE.md:96-97](docs/GUIDE.md)
- Requirements the user must already have or install: Apple Silicon, macOS 13+, Command Line Tools, Homebrew. Optional: poppler, Claude Code CLI, a Linux NVIDIA GPU machine. — [README.md:115-121](README.md)

### Inferences
- A first-time Mac user who has never used Terminal still has a multi-step preflight: GitHub clone, Xcode CLT dialog, Homebrew install, then `./install.sh`, which itself compiles Swift and may `brew install`.
- Because login `RunAtLoad` starts Lectern at the end of `build.sh --login`, first launch usually happens as part of install, not as a later Dock click. — [app/build.sh:143-160](app/build.sh)
- Until Set up… finishes, agents already point at the iCloud Meetings folder even if the user later chooses Documents/Lectern. — [app/main.swift:998-1015](app/main.swift); [app/onboarding.swift:215-218](app/onboarding.swift)

### Gaps
- This research did not run `install.sh` or time FluidAudio/`swiftc`/`brew` on a clean Mac, so wall-clock install duration is unknown.
- Whether a GitHub Release zip is offered as an alternative to clone is not in README’s Install section; Sparkle updates an already-installed app. — [README.md:123-128](README.md); [docs/GUIDE.md:70-78](docs/GUIDE.md)
- GUIDE’s “`~/Documents/Lectern` without iCloud Drive” as an install default is not what `initialMeetingsDirectory()` does before setup is completed. — [docs/GUIDE.md:61](docs/GUIDE.md); [app/onboarding.swift:215-218](app/onboarding.swift)

## What happens on first launch of Lectern.app

### Takeaway
On a new Meetings folder, launch writes pipeline agents, shows a four-scene tour, then a one-page Set up… sheet. The main Lectern window is not opened automatically. Calendar access is requested in the background on that same launch. Microphone is not requested until the first Record.

### Cited Findings
- Normal launch (not a `--selftest*` flag): migrate Application Support, `refreshPipelineAgents()`, `decideOnboarding()`, maybe `ensureAccurateTools` if setup is already completed, then `startReminders`. — [app/main.swift:1422-1428](app/main.swift)
- `decideOnboarding()`: if `setup.json` exists and `completed`, return. If it exists and is not completed, open setup. If there is no setup file and Meetings already has recordings, seed a completed setup and skip the tour. Otherwise open setup with a fresh `Setup()`. — [app/main.swift:1437-1448](app/main.swift)
- A new Meetings folder gets the setup window. An install that already has recordings does not. Set up… in the app opens it either way. — [app/main.swift:1436-1437](app/main.swift)
- `meetingsHaveRecordings` is true if `classes.json` exists, or Transcripts/Processed/Inbox contain a non-dot file. Seeded vocab alone is not enough. — [app/onboarding.swift:395-406](app/onboarding.swift)
- First-run present: `present(s, more: false)` and `!s.completed` starts the tour at scene 0. Later Set up… goes straight to the choices. — [app/onboarding.swift:735-747](app/onboarding.swift)
- The setup window is titled “Set up Lectern” on the choices page and “Lectern” during the tour. It is 560 pt wide, titled and closable. Continue is Return. — [app/onboarding.swift:678-704](app/onboarding.swift); [app/onboarding.swift:759](app/onboarding.swift); [app/onboarding.swift:1403](app/onboarding.swift)
- `applicationDidFinishLaunching` creates the menu-bar item and Dock activation, but does not call `statusWindow().show()`. The main window opens on Dock reopen if no windows are visible, or on Open Lectern / ⌘,. — [app/main.swift:1186-1215](app/main.swift); [app/main.swift:1426](app/main.swift); [app/main.swift:1537-1539](app/main.swift); [app/main.swift:2270-2271](app/main.swift); [app/main.swift:3310](app/main.swift)
- `startReminders` loads any cached schedule, then `fetchSchedule()`, which on a new install calls EventKit and requests calendar access. — [app/main.swift:1548-1557](app/main.swift); [app/main.swift:1607-1629](app/main.swift); [app/main.swift:277-283](app/main.swift)
- Default `reminderOn` is true. — [app/main.swift:49](app/main.swift)
- Microphone is requested in `start()`, not at launch: authorized → record; notDetermined → system prompt; otherwise deny path. — [app/main.swift:2456-2464](app/main.swift)
- After Set up… Start: `finishSetup` marks completed, refreshes agents, `applySetup`, maybe installs accurate tools, sets `reminderOn` from `schedule == "calendar"`. Default schedule is `"calendar"`, so first-run Start leaves reminders on. — [app/main.swift:1526-1534](app/main.swift); [app/onboarding.swift:25](app/onboarding.swift)
- If apply notes are empty, the setup window closes. If notes exist (word lists, wake result, accurate-tools install), a Done page lists them. — [app/onboarding.swift:1472-1477](app/onboarding.swift); [app/main.swift:1476-1479](app/main.swift)
- Closing the tour with Not now on scene 0, or Not now on the Set up page, closes the window without writing `completed`. Next launch opens setup again. — [app/onboarding.swift:1449-1457](app/onboarding.swift); [app/main.swift:1439-1441](app/main.swift)
- README: first launch walks through how a recording becomes a transcript, then Set up…: folder, models, 1:30 wake. Everything else starts at its default. — [README.md:137-140](README.md)
- GUIDE: first launch walks through recording, the draft, sorting and the overnight pass, then Set up…. — [docs/GUIDE.md:68](docs/GUIDE.md)

### Inferences
- First launch is two windows in sequence (tour, then Set up…), plus a possible Calendar TCC sheet, plus the menu-bar mic. The Overview/Lectures/Schedule window is a later, user-initiated step.
- After Start, if there are no notes, the user can be left with only the menu bar and Dock icon until they click Open Lectern or the Dock icon.
- A user who dismisses the tour with Not now is not “set up”; the next launch shows the tour again.

### Gaps
- This research did not launch Lectern.app, so the actual stacking of the Calendar prompt over the tour window was not observed.
- Whether Sparkle’s first update check appears during first launch was not traced beyond `LecternUpdates.shared.start()` on non-selftest launch. — [app/main.swift:1194-1196](app/main.swift)

## What the tour is: scenes, copy, skip, reduced motion

### Takeaway
The tour is four illustrated scenes about recording, the draft, sorting, and the overnight pass. Skip jumps to Set up…. Reduced motion freezes each scene on its last frame. The tour teaches the pipeline; it does not request permissions or start a recording.

### Cited Findings
- File comment: first launch, before Set up…. Four short scenes: menu-bar reminder, the draft, sorting into a class, the overnight pass. Picture is drawn so a frame can be seeked for the self-test. — [app/tour.swift:1-4](app/tour.swift)
- Scene 0 title: “Record from the menu bar”. Detail: “When a class on your calendar starts, Lectern can ask you to record it. One click records, and Record for class names the file. Leave the lid open: closing it turns the microphone off.” Picture: recording Calculus from the menu bar. — [app/tour.swift:36-39](app/tour.swift)
- Scene 1 title: “A draft, in about a minute”. Detail: hour of lecture in about a minute and a half, with who spoke; a dropped Inbox file takes the same path; runs on this Mac; audio is not uploaded. — [app/tour.swift:21-24](app/tour.swift)
- Scene 2 title: “Sorted into the class”. Detail: files under the course using calendar and each class’s word list; unsure lectures stay unsorted. — [app/tour.swift:26-29](app/tour.swift)
- Scene 3 title: “A second pass overnight”. Detail: plugged in, overnight, rereads with the course’s words; unsure stretches keep the draft wording marked unclear. — [app/tour.swift:31-34](app/tour.swift)
- Scene 0 animation draws a menu bar, a reminder banner “Record the MATH101 lecture?” / “Saved as Calculus” with Not now and Record, then a waveform and the name Calculus. — [app/tour.swift:130-213](app/tour.swift)
- Footer during the tour: Back is “Not now” on scene 0 (Escape) and “Back” after that; Skip is hidden on the last scene; Continue is “Set it up” on the last scene; page label is “N of 4”. Dots are clickable. — [app/onboarding.swift:812-820](app/onboarding.swift); [app/onboarding.swift:1426-1428](app/tour.swift wait: app/onboarding.swift:1426-1428)
- Skip calls `showPage` of the first flow page (Set up…). Last-scene Continue also goes to Set up…. — [app/onboarding.swift:1445-1446](app/onboarding.swift); [app/onboarding.swift:1462-1463](app/onboarding.swift)
- Not now on scene 0 closes the window. — [app/onboarding.swift:1451-1452](app/onboarding.swift)
- If `accessibilityDisplayShouldReduceMotion`, `play` seeks to progress 1 and does not animate. Recording scene otherwise keeps the waveform moving; other scenes finish and hold. Scene lengths: record 3.6 s, overnight 3.3 s, others 2.9 s. — [app/tour.swift:61-75](app/tour.swift); [app/tour.swift:100-104](app/tour.swift)
- Tour colours are the icon palette, not system appearance, so the stage reads the same in light and dark mode. — [app/tour.swift:3-4](app/tour.swift)
- After finishing Set up… with no notes, the window closes because “The tour already showed how it works.” — [app/onboarding.swift:1476](app/onboarding.swift)
- Self-test dumps settled tour frames `tour-0.png`…`tour-3.png` and mid-animation frames, plus `tour.txt`. — [app/onboarding.swift:863-882](app/onboarding.swift)

### Inferences
- The tour is the only first-run teaching of the lid-open rule, Record for class, calendar reminders, drop-in Inbox files, word lists, and overnight pass. None of those are choices on the first-run Set up… page.
- Skip is available, so a returning-feeling user can reach folder/model/wake without watching the four scenes. There is no “don’t show again” beyond completing setup.
- Reduced motion is respected for the illustrations; copy and buttons stay the same.

### Gaps
- Self-tests lock tour copy and pictures, not Skip, Not now, Escape, or reduced motion. — [app/selftest.sh:471-478](app/selftest.sh)
- The tour never asks the user to click the real menu-bar Record, so the first real Record is unguided after the window closes.

## Set up… vs More settings… vs Advanced settings…; first-run vs deferred

### Takeaway
First launch and later Set up… ask only where recordings go, which model pair, and whether to wake at 1:30. Schedule, word lists, transcription timing, GPU host, overnight skip, and Claude live in More settings…. Tuning knobs live in Advanced settings…. Audio, menu bar, reminder delay, Canvas, and the model marketplace live on the main window, not in those three sheets.

### Cited Findings
- `OnboardPage.quickFlow` is only the quick page. `moreFlow` is schedule, words, when, host, overnight, Claude, review. — [app/onboarding.swift:90-98](app/onboarding.swift)
- First-run / Set up… page heading “Set up Lectern”: “Where recordings go, which models, and whether this Mac wakes at 1:30 for the more accurate pass. Everything else starts at a sensible default: change it later in the app, More settings….” — [app/onboarding.swift:973-979](app/onboarding.swift)
- Save choices: iCloud Drive (disabled with “iCloud Drive is not turned on on this Mac” if CloudDocs is missing), This Mac only (`Documents/Lectern`), Another folder. Start stays disabled if iCloud is chosen and iCloud is off, or if Another folder has no path. — [app/onboarding.swift:993-1011](app/onboarding.swift); [app/onboarding.swift:836-838](app/onboarding.swift); [app/onboarding.swift:194-195](app/onboarding.swift)
- Model choice is hardware-level radios (8 GB / 16 GB / 24 GB / GPU rows), with “this Mac” marked. Other pairs, Parakeet, Qwen3-ASR, and Off are deferred to the status window. — [app/onboarding.swift:1028-1056](app/onboarding.swift)
- Wake question appears only if the accurate model is not off: “Wake it at 1:30” vs “Don't wake this Mac”. Wake runs `pmset repeat wakeorpoweron MTWRFSU 01:30:00` with administrator privileges. — [app/onboarding.swift:982-990](app/onboarding.swift); [app/onboarding.swift:594-606](app/onboarding.swift)
- Set up… footer: first page Back is “Not now”; last button is “Start”. More settings… first page Back is “Cancel”; last is “Finish”. — [app/onboarding.swift:826-828](app/onboarding.swift)
- More settings… pages: Class schedule (calendar / not yet / no classes); word lists from course files; when to transcribe (soon / plugged in / overnight); always-on GPU machine; when this Mac is asleep (leave awake / wake 1:30 / fast drafts only); Claude sort and notes, both off unless ticked. Then a Ready/Done review. — [app/onboarding.swift:1059-1233](app/onboarding.swift)
- Default Setup values: save icloud, sources mac+files, schedule calendar, useWordBank false, when soon, overnight leave, host empty, Claude nil. — [app/onboarding.swift:17-35](app/onboarding.swift)
- Settings page rows: Set up… “Where recordings go, which models, and the 1:30 wake.” More settings… “Schedule, audio, Claude, and when transcripts run.” Advanced settings… “Tuning for transcription, sorting and the watchdog.” — [app/window.swift:1321-1330](app/window.swift)
- The More settings… Settings subtitle mentions audio, but More settings… pages in `onboarding.swift` do not include microphone input, volume, quality, silence warning, or lid-close. Those are Settings → Audio. — [app/window.swift:1325-1326](app/window.swift); [app/onboarding.swift:97](app/onboarding.swift); [app/window.swift:1273-1284](app/window.swift)
- App menu also has Set up…, More settings…, Advanced settings…. — [app/main.swift:2120-2123](app/main.swift)
- Advanced settings… writes environment knobs (diarizer, settle seconds, vocab match, sorting thresholds, Claude models/timeouts, GPU folder, watchdog thresholds) into agents and `setup.json`. Empty field means default. — [app/advanced.swift:1-4](app/advanced.swift); [app/advanced.swift:22-40](app/advanced.swift); [docs/GUIDE.md:1139-1164](docs/GUIDE.md)
- GUIDE table: Set up… is folder and models (and Models page / cloud clients). More settings… is when to transcribe, GPU host, night window and 1:30 wake, Claude sort, Claude notes. — [docs/GUIDE.md:1108-1124](docs/GUIDE.md)
- `install.sh` summary matches: Set up… folder/models/1:30 wake; More settings… timing, GPU, Claude, class schedule, word lists; Advanced tuning. — [install.sh:39-41](install.sh)
- Self-test locks that Set up… page 0 asks where, which model, and the 1:30 wake, and does not show Class schedule or Claude. — [app/selftest.sh:417-422](app/selftest.sh)
- Finishing Set up… or More settings… installs what the choices need, including accurate-pass tools when that pass runs on this Mac. — [docs/GUIDE.md:89-92](docs/GUIDE.md); [app/main.swift:1526-1531](app/main.swift)

### Inferences
- First-run is intentionally short: three decisions, then Start. Class identity (schedule, vocab, Canvas) is deferred, so a first transcript can succeed without classes, but sorting and reminders will not.
- “More settings…” is a second wizard, not a live settings pane. Day-to-day audio and reminder delay are on Settings in the main window.
- The Settings subtitle for More settings… is slightly wrong about audio; the GUIDE and More settings pages are the reliable inventory.

### Gaps
- Whether a first-run user who never opens More settings… ever sees the class-schedule question is answered by the code: they do not, unless they open More settings… later. Reminder still defaults on and calendar is still read. — [app/main.swift:49](app/main.swift); [app/main.swift:1532](app/main.swift)

## When Microphone, Screen & System Audio, Calendar, Notifications, and iCloud permissions are requested

### Takeaway
Calendar is requested at launch with no priming UI. Microphone is requested on first Record. Screen & System Audio is requested on first Record system audio. Lectern does not request Notification permission; class reminders are an in-app banner because the ad-hoc signed app cannot post system notifications. iCloud is a folder-existence check and a save location, not a Lectern permission prompt; Full Disk Access for the pipeline Python is a documented recovery step if iCloud reads fail.

### Cited Findings
- Calendar: “The first call asks for calendar access.” EventKit `requestFullAccessToEvents` on macOS 14+, else `requestAccess(to: .event)`. Deny throws “no access to Calendar: allow it in System Settings → Privacy & Security → Calendars”. — [app/main.swift:277-286](app/main.swift)
- `fetchSchedule` runs at launch via `startReminders`, unless an uploaded schedule is loaded or the schedule was cleared. On calendar failure it logs and keeps the last cache, or none. — [app/main.swift:1428](app/main.swift); [app/main.swift:1607-1646](app/main.swift)
- If `~/.config/google-calendar-mcp/tokens.json` exists, Lectern reads Google Calendar instead of EventKit. — [app/main.swift:273-275](app/main.swift); [app/main.swift:1628-1629](app/main.swift)
- Usage strings: calendars “Lectern reads your class times from your calendar to remind you to record a lecture. Nothing is changed or sent anywhere.” Microphone: “Lectern records lectures and meetings into iCloud Drive/Meetings/Inbox for transcription on this Mac.” Screen capture: records audio playing on this Mac; the screen is not saved. — [app/Info.plist:25-36](app/Info.plist)
- Microphone deny: status “Microphone access denied: System Settings → Privacy & Security → Microphone” and opens that pane. Recording does not start. — [app/main.swift:2467-2470](app/main.swift)
- GUIDE: first Record after each rebuild asks for microphone permission (ad-hoc signature). If denied, Lectern opens that Settings pane and does not start. — [docs/GUIDE.md:264-267](docs/GUIDE.md); [app/build.sh:83-84](app/build.sh)
- Screen & System Audio: first use calls `CGRequestScreenCaptureAccess`. A previous denial is not re-prompted. Deny message tells the user to allow Lectern, then quit and reopen. Opens Screen Capture settings. — [app/main.swift:2537-2547](app/main.swift); [app/system_audio.swift:105-128](app/system_audio.swift)
- System audio also shows an app picker after permission: “Lectern records one app, not everything this Mac is playing.” — [app/main.swift:2591-2598](app/main.swift)
- No priming UI exists in onboarding or the tour for mic, screen, or calendar. Tour copy mentions calendar reminders but does not request access. — [app/tour.swift:36-38](app/tour.swift); [app/onboarding.swift:735-747](app/onboarding.swift)
- Class reminder is the app’s own banner, not a system notification: “macOS refuses notifications to this ad-hoc signed app: Notifications are not allowed for this application”. Banner: no sound, does not take keyboard focus. — [docs/GUIDE.md:406-409](docs/GUIDE.md); [app/main.swift:45-46](app/main.swift); [app/main.swift:1848-1849](app/main.swift)
- Pipeline and watchdog still call `osascript` `display notification` for “Meeting transcribed”, transcription failure, poor audio, logistics, and “Lectern needs a look”. — [transcribe_meetings.py:170-172](transcribe_meetings.py); [transcribe_meetings.py:4873](transcribe_meetings.py); [watchdog.sh:181-182](watchdog.sh)
- No `UNUserNotificationCenter` usage was found in the app Swift sources. — grep of `app/*.swift`
- iCloud: `iCloudDriveOn()` is whether `~/Library/Mobile Documents/com~apple~CloudDocs` exists. No iCloud entitlement prompt is in the Swift onboarding path. — [app/onboarding.swift:194-195](app/onboarding.swift)
- GUIDE: if the log shows `Operation not permitted` on the iCloud folder, add the agent’s Homebrew Python to Full Disk Access. Watchdog itself cannot read iCloud from launchd zsh. — [docs/GUIDE.md:121-132](docs/GUIDE.md)
- Problem menu item covers no microphone access and no system-audio permission. Saved success is not treated as a problem. — [app/main.swift:3074-3078](app/main.swift); [docs/GUIDE.md:244-246](docs/GUIDE.md)
- Bundle ID is `com.$USER.meeting-recorder` so macOS remembers microphone and calendar access across rebuilds; ad-hoc signing still re-asks for the mic after a rebuild. — [app/build.sh:13](app/build.sh); [app/build.sh:83](app/build.sh)

### Inferences
- The first permission a new user is likely to see is Calendar, possibly while the tour is on screen, with no Lectern explanation beyond the system usage string.
- Microphone priming is the system dialog at the moment of first Record, which is the right time, but deny recovery is “open System Settings”, not an in-app checklist.
- Notification permission is effectively unavailable for this signing model; first-transcript success may be silent except for Overview/Lectures if the user has the window open.
- iCloud Drive being off blocks Start on the default save choice; that is a setup constraint, not a TCC prompt.

### Gaps
- Whether macOS also prompts for Files and Folders / iCloud Drive when Lectern first creates `CloudDocs/Meetings` was not determined from code; no such request is in the Swift sources.
- Whether `osascript` notifications from the Python agent or watchdog succeed on a given Mac was not tested; GUIDE documents refusal only for the app’s own notifications. — [docs/GUIDE.md:408-409](docs/GUIDE.md)
- Calendar deny does not open System Settings, unlike microphone and screen-audio deny. — [app/main.swift:284-286](app/main.swift); [app/main.swift:1631-1632](app/main.swift)

## How the user learns the menu bar, Record, Record for class, lid-open rule, drop-in files, Canvas, and word lists

### Takeaway
The tour is the first-run teacher for menu-bar Record, Record for class, calendar ask, and the lid rule. Drop-in files, Canvas, and word lists are mostly discovered later in the main window, README, or GUIDE. Record for class stays hidden until a schedule or Canvas class list exists.

### Cited Findings
- Tour scene 0 is the only first-run UI that names menu-bar Record, Record for class, calendar ask, and lid open. — [app/tour.swift:36-39](app/tour.swift)
- Tour scene 1 mentions dropping a file in the Inbox. — [app/tour.swift:23](app/tour.swift)
- Tour scene 2 mentions calendar and each class’s word list. — [app/tour.swift:28](app/tour.swift)
- Idle menu bar: mic icon. Menu: Record, Record system audio, Record for class (only if `classNames()` is non-empty), More ▸ One-off recording, Open Lectern (⌘,), Quit. — [app/main.swift:2236-2276](app/main.swift); [app/menu_bar.swift:19-21](app/menu_bar.swift)
- `classNames()` comes from the schedule class list, plus Canvas courses. Record for class does not read vocab files directly. — [app/main.swift:3055-3071](app/main.swift)
- Calendar events count only when the title matches a vocab `@match:` name. Without vocab files, calendar access can succeed and still yield no classes. — [docs/GUIDE.md:363-366](docs/GUIDE.md); [app/main.swift:34-36](app/main.swift)
- Automatic Record uses the class or event on now; otherwise the file is named Meeting and the transcript names it from what was said. — [app/main.swift:2416-2428](app/main.swift); [README.md:36-38](README.md)
- Overview Record card: class popup defaulting to Automatic, Record, ⋯ one-off, Record system audio. Subtitle names the mic. It does not mention the lid. — [app/window.swift:618-652](app/window.swift)
- Lid rule in-app after first run: Settings → Audio “Stop when the lid closes” / “A MacBook cuts the built-in microphone when the lid shuts.” Default on. — [app/window.swift:1283-1284](app/window.swift); [docs/GUIDE.md:278-283](docs/GUIDE.md)
- README lid warning is in Install, after the first-launch paragraph. — [README.md:148-154](README.md)
- Drop zone on Overview: “Drop a recording here” / “Audio or video goes into the Inbox. A photo, PDF, or calendar file is read as a timetable.” Window-wide drop uses the same handler. — [app/window.swift:531-537](app/window.swift); [app/window.swift:11-12](app/window.swift); [app/main.swift:1702-1706](app/main.swift)
- Schedule page: upload/paste/drop a timetable; Canvas URL and access token; Connect lists classes and, in the working tree, pulls documents and writes word lists. — [app/window.swift:711-770](app/window.swift); [app/window.swift:876-890](app/window.swift); [docs/GUIDE.md:390-399](docs/GUIDE.md)
- Word lists: README copy-from-examples path; More settings… “Make a word list from course files”; Canvas; GUIDE vocab format. First-run Set up… does not mention word lists. — [README.md:156-160](README.md); [app/onboarding.swift:1070-1076](app/onboarding.swift); [app/onboarding.swift:973-976](app/onboarding.swift)
- `examples/vocab/Calculus.txt` documents `@match`, `@about`, `@folder`, `@remind`. — [examples/vocab/Calculus.txt:1-20](examples/vocab/Calculus.txt)
- Record reminder banner, if a matching class exists: “Record the MATH101 lecture?” Record / Not now, 10 minutes after start by default. — [app/main.swift:1866-1877](app/main.swift); [app/main.swift:49](app/main.swift); [docs/GUIDE.md:400-407](docs/GUIDE.md)
- Help menu opens `docs/GUIDE.md` in a development build, else the GitHub GUIDE URL. — [app/main.swift:2179-2204](app/main.swift)

### Inferences
- A user who finishes the tour and Set up… can record immediately from the menu bar, but Record for class, reminders, and sorting stay inert until classes exist via vocab `@match`, an uploaded timetable, or Canvas.
- Lid-open is taught once in the tour and again in README/GUIDE/Settings, not on the Record card used after first run.
- Canvas is the in-app path that can create classes and word lists without hand-editing files; it is not part of first-run Set up….

### Gaps
- There is no first-run empty-state copy that says “add classes on Schedule” when Record for class is missing; the menu item is simply omitted. — [app/main.swift:2242-2252](app/main.swift)
- Whether a brand-new user opens Help → Lectern Guide was not observed.

## Empty states, first-recording success, model download on first use, login item

### Takeaway
Empty Overview and Lectures copy tells the user a recording appears after the fast pass. Stop shows a menu-bar status “Saved …; transcribing in the background”. The first live draft or Inbox pass downloads the draft model with no in-app progress UI. Login start is installed by `install.sh` / `build.sh --login`.

### Cited Findings
- Overview Recent empty: “No lectures yet” / “A recording shows up here after the fast pass.” — [app/window.swift:514-516](app/window.swift)
- Overview Inbox empty: “Drop a recording here, or stop a lecture.” / “Empty”. Last run “Never”. Today: “No classes left today” / “None in the next 14 days”. Hero when all good and no lectures: “Recordings are transcribed as they come in.” — [app/window.swift:400-405](app/window.swift); [app/window.swift:444-446](app/window.swift); [app/window.swift:486](app/window.swift); [app/window.swift:492-495](app/window.swift)
- Lectures empty reader: “Transcripts show up here once a recording has been through the fast pass.” Unselected with lectures present: “Pick a recording to read its transcript.” — [app/recording.swift:684](app/recording.swift); [app/recording.swift:959-961](app/recording.swift)
- Schedule class list empty: “No classes on the calendar yet” / “Classes appear here when the calendar, an uploaded schedule, or Canvas has them.” Next up: “None in the next 14 days”. — [app/window.swift:720-728](app/window.swift)
- Models: “Nothing downloaded yet”; “The first run of a model downloads it.” Marketplace note: first use downloads; next run picks the choice up. — [app/window.swift:1100](app/window.swift); [app/window.swift:1398-1399](app/window.swift)
- Stop success status: `Saved “<filename>”; transcribing in the background`. Then `kickDraftAgent()` (`launchctl kickstart` of the draft agent). — [app/main.swift:3038](app/main.swift); [app/main.swift:2977](app/main.swift); [app/live_draft.swift:112-116](app/live_draft.swift)
- Dropped recording status: `Saved <name> into the Inbox`. — [app/main.swift:1723](app/main.swift)
- Success statuses starting with “Saved” are not shown as the ⚠ menu problem, unless the lid stopped the recording. — [app/main.swift:3076-3077](app/main.swift)
- Live draft starts during recording (`transcribe_meetings.py --live`), so the first Record can download the draft model while class is in session. Self-tests skip live draft. — [app/main.swift:2890-2905](app/main.swift)
- Cohere draft Core ML weights download on first use into `~/Library/Application Support/FluidAudio/Models/…`, logged as `downloading Cohere Transcribe {kind} Core ML weights`. — [transcribe_meetings.py:351-369](transcribe_meetings.py)
- Default draft disk size in the catalogue: Cohere Nano 585 MB. Accurate Cohere 2.0 about 5 GB RAM / default on 16 GB. — [models.json:10](models.json); [models.json:86-94](models.json)
- After the fast pass, the pipeline notifies “Meeting transcribed” with the transcript stem, if that notification path works. Failure notifies and moves the file to Failed. — [transcribe_meetings.py:4868-4883](transcribe_meetings.py)
- Accurate tools install after setup, in the background: “Installing the accurate pass's tools in the background (a few minutes). Drafts work meanwhile.” Failure retries next launch. — [app/main.swift:1476-1479](app/main.swift)
- Login item: `install.sh` calls `app/build.sh --login`, which writes `~/Library/LaunchAgents/com.$USER.meeting-recorder.plist` and prints `Starts at login`. — [install.sh:24](install.sh); [app/build.sh:143-160](app/build.sh)
- There is no in-app login-item toggle in the Settings inventory read for this task; start-at-login is an install/build flag. — [app/build.sh:6](app/build.sh); [app/window.swift:1321-1345](app/window.swift)
- `record-meeting` remains a terminal recorder into the iCloud Inbox, Ctrl-C to stop. — [record-meeting:1-21](record-meeting); [docs/GUIDE.md:339-347](docs/GUIDE.md)

### Inferences
- First-recording success is quiet: menu-bar status, Inbox kick, later a lecture row. There is no “your first transcript is ready” sheet that opens Lectures.
- The first Record is also the first model download, which can make the first live draft or first transcript much slower than the tour’s “about a minute and a half”.
- Login item is on by default after the documented install, which is Raycast-like for a menu-bar utility, but it is not explained in the tour.

### Gaps
- No first-run UI was found that shows model-download progress. Progress, if any, is in `~/Library/Logs/meeting-transcriber.log`. — [install.sh:43-45](install.sh); [transcribe_meetings.py:369](transcribe_meetings.py)
- Speaker-label model download on first diarize is implied by FluidAudio `process` and the Models inventory paths; the exact first-use download log line for pyannote was not confirmed in `transcribe_meetings.py` beyond the diarize command. — [transcribe_meetings.py:1605-1616](transcribe_meetings.py); [models.py:194-196](models.py); [docs/GUIDE.md:1039-1041](docs/GUIDE.md)
- Self-test status dumps use fixture lectures, so they do not lock the “No lectures yet” empty Overview. — [app/selftest.sh:201-216](app/selftest.sh)

## Existing tests and selftests that lock the current onboarding

### Takeaway
`app/selftest.sh --selftest-onboarding` locks Set up… copy, More settings… questions, iCloud folder rules, applying choices to agents, and the four tour scenes and pictures. Other selftests lock menu-bar commands, Canvas, models, and recording, but not permission priming or a live first-run journey.

### Cited Findings
- `--selftest-onboarding <folder>` writes page text, a word list from a syllabus, and the launchd environment a finished setup would write. Needs `LAUNCH_AGENTS_DIR`, `SETUP_FILE`, `MODEL_CONFIG`. — [app/main.swift:1314-1318](app/main.swift); [app/onboarding.swift:1483-1491](app/onboarding.swift)
- It dumps every `OnboardPage` to `pages.txt`, pictures `save.png` / `claude.png` / `review.png`, and the tour dump. — [app/onboarding.swift:1506-1515](app/onboarding.swift)
- Checks: where recordings go; iCloud folder rules; model recommendations; Set up… asks where, which model, and the 1:30 wake, and does not ask Class schedule or Claude; full question list including More settings pages; word-list extraction; applying sample setup to agents; skip overnight; model choice; setup saved; tour is not the setup page; tour titles and key phrases; tour pictures exist. — [app/selftest.sh:393-478](app/selftest.sh)
- `--apply-setup` is tested separately: notes on, sorting left as the agent had it, timing and advanced values. — [app/selftest.sh:495-508](app/selftest.sh)
- Advanced settings self-test is separate. — [app/selftest.sh:479-493](app/selftest.sh)
- Status self-test locks Settings rows for Set up… / More settings… / Advanced settings…, Canvas fields, drop zone, menu contents when a class list fixture exists. — [app/selftest.sh:290-337](app/selftest.sh)
- Menu-bar self-test locks idle mic, recording label/time, hide, icon, and leaving commands off. — [app/selftest.sh:541-567](app/selftest.sh)
- System-audio self-test records permission as `allowed` or `needed` rather than capturing silently. — [app/selftest.sh:527-539](app/selftest.sh)
- Canvas self-test, including uncommitted checks that Connect pulls documents and a bad token is not saved. — [app/selftest.sh:738-782](app/selftest.sh)
- GUIDE lists self-tests; `app/build.sh` does not run them. — [docs/GUIDE.md:294-318](docs/GUIDE.md); [docs/GUIDE.md:411-414](docs/GUIDE.md)
- Recording self-tests skip the permission prompt (`beginRecording()` straight in). — [app/main.swift:1233](app/main.swift)

### Inferences
- The locked first-run contract is: short tour, one-page Set up…, deferred More settings, iCloud folder semantics, and apply-to-agents. Permission timing, empty states, and “open Lectures after first transcript” are not locked.
- Changing tour copy or moving schedule onto first-run Set up… would fail current selftests.

### Gaps
- No selftest asserts that first launch requests calendar access, or that microphone is not requested until Record.
- No selftest covers Not now / Skip / incomplete setup reappearing on next launch.
- No selftest covers reduced-motion tour playback.

## Friction: git clone, Homebrew, Xcode CLT, model downloads, Canvas token, class vocab files, GPU host

### Takeaway
The documented path is a developer install: clone, CLT, Homebrew, compile, then several optional expert setups. A first transcript can happen without Canvas, vocab, or a GPU host, but class sorting, reminders, and the overnight accurate pass each add their own setup.

### Cited Findings
- Install friction: git clone; Command Line Tools; Homebrew; `./install.sh` which may brew-install Python and ffmpeg, clone and compile FluidAudio, compile Lectern, download Sparkle. — [README.md:115-128](README.md); [install-agents.sh:11-38](install-agents.sh); [install-agents.sh:47-70](install-agents.sh); [app/build.sh:24-43](app/build.sh)
- Command Line Tools and Homebrew are not installed by the script; the script stops and tells the user what to run. — [install-agents.sh:11-14](install-agents.sh); [install-agents.sh:33-36](install-agents.sh)
- Model download on first use: draft ~585 MB Nano; accurate Cohere 2.0 ~5 GB; no Hugging Face token. Accurate tools (mlx-audio) install after Set up…, “a few minutes”. — [models.json:10](models.json); [models.json:86-94](models.json); [README.md:133](README.md); [app/main.swift:1479](app/main.swift); [install-accurate.sh:1-4](install-accurate.sh)
- Vocab friction: copy `examples/vocab/`, rename, edit `@match:`. Without that, calendar titles do not become classes. — [README.md:156-158](README.md); [docs/GUIDE.md:363-366](docs/GUIDE.md)
- Canvas friction: school URL plus access token from Canvas Account → Settings → New Access Token. Working tree: Connect lists classes and pulls documents onto this Mac. Token stored only after Canvas accepts it. — [app/window.swift:876-890](app/window.swift); [docs/GUIDE.md:390-399](docs/GUIDE.md); [README.md:63-65](README.md)
- GPU host friction: Linux NVIDIA machine, `uv` venv, transformers, Hugging Face snapshot download, `ssh-copy-id`, then More settings… → Another machine. Audio leaves the Mac over SSH. — [docs/GUIDE.md:950-960](docs/GUIDE.md); [app/onboarding.swift:1140-1146](app/onboarding.swift)
- Claude friction: Claude Code CLI and the user’s Claude account; both Claude options off by default. — [app/onboarding.swift:1191-1201](app/onboarding.swift); [README.md:120](README.md)
- poppler/`pdftotext` is optional; word lists from PDFs fail without it. — [app/onboarding.swift:486-490](app/onboarding.swift); [app/onboarding.swift:554-555](app/onboarding.swift); [README.md:120](README.md)
- Full Disk Access for Homebrew Python is a documented recovery if iCloud reads fail under launchd. — [docs/GUIDE.md:130-132](docs/GUIDE.md)
- Ad-hoc signing: mic permission re-asked after each rebuild. — [docs/GUIDE.md:264](docs/GUIDE.md); [app/build.sh:83](app/build.sh)

### Inferences
- The happy path to a first unnamed transcript is: install, finish tour and Set up…, allow mic, Record, wait for model download and fast pass. Class features are a second project.
- GPU host and Claude are correctly deferred; they are not first-run blockers. Vocab/Canvas/calendar matching is the main deferred setup that affects whether Lectern feels like a class tool on day one.
- Compile-from-source install is the largest gap versus a Raycast-like “download app, open, grant mic, use” path.

### Gaps
- Download sizes for the accurate mlx weights on first overnight run were not measured here; catalogue RAM figures are the documented sizes. — [models.json:86-94](models.json)
- Time to compile FluidAudio on a clean Mac was not measured.

## What already feels Raycast-like, and what does not

### Takeaway
Lectern already has a quiet menu-bar recorder, keyboard shortcuts, deferred advanced settings, and local-first defaults. It does not yet have a packaged install, permission priming, a first-success moment, or class setup inside first run.

### Cited Findings
- Menu bar is the recorder: one click Record, red dot and elapsed time, Open Lectern ⌘,, Quit ⌘q. Defaults show the menu bar, mic icon, dot, and time. — [app/main.swift:2236-2276](app/main.swift); [app/menu_bar.swift:19-21](app/menu_bar.swift); [README.md:140](README.md)
- Keyboard: File Record ⌘R, Record system audio ⌘⇧R, Stop & Save ⌘S, Settings ⌘,, Open Transcripts ⌘⇧T, Open Inbox ⌘⇧I, View pages ⌘1…. Status item Open Lectern is also ⌘,. — [app/main.swift:2134-2148](app/main.swift); [app/main.swift:2164-2167](app/main.swift); [app/main.swift:2271](app/main.swift)
- Quiet defaults: transcribe soon on battery too; Claude off; notes off; reminder banner with no sound and no focus steal; menu has no status line until something needs seeing. — [app/main.swift:1003-1004](app/main.swift); [docs/GUIDE.md:19-20](docs/GUIDE.md); [docs/GUIDE.md:406-407](docs/GUIDE.md); [docs/GUIDE.md:244-246](docs/GUIDE.md)
- Settings live in the app; `install.sh` takes no options. — [docs/GUIDE.md:1102-1103](docs/GUIDE.md); [install.sh:2](install.sh)
- First-run Set up… is short: folder, models, 1:30 wake. — [app/onboarding.swift:94-95](app/onboarding.swift); [README.md:137-140](README.md)
- Tour is visual, skippable, reduced-motion aware, and explains local processing. — [app/tour.swift:1-4](app/tour.swift); [app/tour.swift:23](app/tour.swift); [app/tour.swift:64-66](app/tour.swift); [app/onboarding.swift:817](app/onboarding.swift)
- Main window: sidebar pages, Record in the toolbar, drop targets, Liquid Glass on macOS 26. — [app/window.swift:1-5](app/window.swift); [docs/GUIDE.md:184-187](docs/GUIDE.md)
- Login item after documented install. — [app/build.sh:143-160](app/build.sh)
- Not packaged: git clone and local compile, not a signed downloadable app as the README install path. — [README.md:123-128](README.md)
- Permissions: no priming; Calendar at launch; mic at first Record; deny opens System Settings for mic and screen audio. — [app/main.swift:2456-2470](app/main.swift); [app/main.swift:277-283](app/main.swift)
- First launch does not open the main window; after setup the user may only have the menu bar. — [app/main.swift:1426](app/main.swift); [app/onboarding.swift:1476](app/onboarding.swift)
- Class setup is deferred and partly file-based. — [README.md:156-160](README.md)
- Three settings surfaces plus Models, Schedule, Canvas, Audio, Menu bar. — [app/window.swift:1321-1330](app/window.swift); [docs/GUIDE.md:84-94](docs/GUIDE.md)
- More settings… Settings subtitle says “audio”, which is actually Settings → Audio. — [app/window.swift:1325-1326](app/window.swift); [app/window.swift:1273-1284](app/window.swift)

### Inferences
- Raycast-like pieces already present: menu-bar first, one primary action, shortcuts, quiet defaults, advanced knobs hidden, local processing.
- Raycast-like pieces missing from today’s first run: signed app install, permission checklist with why, open the product after setup, first-run class connection, visible model download, first transcript celebration, login-item explanation.
- The tour is the strongest existing onboarding asset; the install path and class setup are the weakest.

### Gaps
- Raycast’s actual current onboarding was not researched; the comparison here is against the assignment’s “polished Raycast-like onboarding” as a product bar, using Lectern’s own code as evidence of what Lectern does today.
- No usability session was run with a new user.

## Uncommitted local changes that affect onboarding

### Takeaway
The working tree does not modify `app/onboarding.swift` or `app/tour.swift`. Uncommitted work changes Canvas Connect, cloud-client setup, icon-picker Settings, and related README/GUIDE/selftest copy. Those affect later class and model setup, not the first-run tour or Set up… page.

### Cited Findings
- `git status` at research time: modified `README.md`, `app/canvas.swift`, `app/cloud_clients.swift`, `app/icon_picker.swift`, `app/main.swift`, `app/selftest.sh`, `app/window.swift`, `cloud_clients.py`, `docs/GUIDE.md`. Branch `main` tracking `origin/main`. — `git status` / `git diff --stat` in the project root
- `app/onboarding.swift` and `app/tour.swift` are not in that modified list.
- README Canvas bullet now says Connect lists classes, pulls documents onto this Mac, and writes a word list per class. — [README.md:63-65](README.md) vs committed README
- GUIDE Canvas: Connect checks the token, lists classes, pulls syllabus/files/pages, shows progress; token saved only after Canvas accepts it; failed Connect leaves URL and token in the fields. — [docs/GUIDE.md:390-399](docs/GUIDE.md)
- Working-tree `connectAndPullCanvas` checks Canvas, then pulls documents. — [app/canvas.swift:549-556](app/canvas.swift)
- Schedule Canvas UI shows pull progress; Connect help: “Connect lists your classes and pulls their documents onto this Mac.” — [app/window.swift:886-890](app/window.swift)
- Cloud clients GUIDE: two-step provider then key; refused key is not saved. Settings Models copy updated. — [docs/GUIDE.md:1047-1054](docs/GUIDE.md); `git diff docs/GUIDE.md`
- `app/main.swift` uncommitted diff is self-test only (`--selftest-cloud-check`, icon picker dump flags), not `decideOnboarding`. — `git diff app/main.swift`
- Selftest adds Canvas “Connect pulls the course documents”, cloud Ready/refused-key checks, and icon-picker collapse checks. Onboarding checks in `app/selftest.sh:393-478` were not part of the truncated onboarding-related diff hunks reviewed. — [app/selftest.sh:761-762](app/selftest.sh); `git diff app/selftest.sh`

### Inferences
- A report of “current first-run” can treat tour and Set up… as the committed design. Canvas is a deferred Schedule-page path, and the working tree makes that path more complete (Connect now writes word lists immediately).
- Cloud-client setup polish is also deferred (Models page), not first-run.

### Gaps
- `git diff` for `app/window.swift` and `app/selftest.sh` was truncated in the tool output; Canvas and icon/cloud hunks were confirmed, and onboarding/tour files were confirmed unmodified by `git status`. A full line-by-line window diff was not re-read after truncation.
- Whether the parent agent’s other researchers treat the working tree or `origin/main` as “today” should be stated in the synthesis: this inventory used the working tree.

## End-to-end journey today (clone → first transcript)

### Takeaway
A new user clones, satisfies CLT/Homebrew, runs `./install.sh`, sees the tour and Set up…, allows Calendar in the background, later allows the microphone on first Record, waits for a model download, and finds the transcript in Lectures after the fast pass. Classes, Canvas, vocab, overnight accuracy, and GPU/Claude are optional later work.

### Cited Findings
- Documented install commands. — [README.md:123-128](README.md)
- Install builds and starts the login app. — [install.sh:20-25](install.sh); [app/build.sh:143-160](app/build.sh)
- First launch: agents, tour, Set up…, reminders/calendar fetch. — [app/main.swift:1423-1428](app/main.swift); [app/onboarding.swift:742-744](app/onboarding.swift)
- First Record: mic prompt, live draft, menu-bar timer. Stop: save to Inbox, kick draft agent. — [app/main.swift:2456-2464](app/main.swift); [app/main.swift:2891](app/main.swift); [app/main.swift:3038](app/main.swift)
- Fast pass writes Markdown/JSON/SRT; Lectures empty until that finishes. — [docs/GUIDE.md:30-36](docs/GUIDE.md); [app/recording.swift:959-961](app/recording.swift)
- Accurate pass overnight on power, after mlx-audio tools install. — [docs/GUIDE.md:887-890](docs/GUIDE.md); [app/main.swift:1474-1479](app/main.swift)

### Inferences
- First transcript is reachable without classes, but the product’s class reminder, Record for class, and sorting story will look empty until vocab, upload, or Canvas exists.
- The largest first-run drop-offs visible from code are pre-app install friction, Calendar prompt during the tour, first-Record mic prompt, silent model download, and no automatic landing on the finished transcript.

### Gaps
- The journey was reconstructed from code and docs, not walked on a clean user account.

# Recording

Capture a lecture from the microphone, from one app's sound, or from a file you already have.

> Many schools require the instructor's permission to record a class. Check the rules before you record.

Lectern records on this Mac and saves the file in `Meetings/Inbox/`. The default folder is `iCloud Drive/Meetings` (`~/Documents/Lectern` without iCloud Drive). Set up… can point that folder somewhere else. After Stop, the transcriber picks the file up within minutes, or on an [Intel Mac](intel.html) the next night. How that draft becomes a finished transcript is on [How transcription works](pipeline.html).

For the first short lecture, start with [First recording](first-recording.html). This page is the day-to-day path.

## Menu bar and Dock

Lectern puts a mic icon in the menu bar and an app in the Dock. Click the menu bar icon for the idle menu:

- **Record** starts a microphone recording at once.
- **Record for class ▸** names the recording after a class on the calendar or on an uploaded schedule. That list is written to `class-list.json` when the schedule is read.
- **Record system audio** records one app playing on this Mac.
- **One-off recording** starts a career fair, a guest talk, or anything that is not a class.
- **Open Lectern** opens the app window.
- **Quit** leaves Lectern.

If a class or a known event is on now, **Record** names the file after that class or event. Otherwise the transcript is named from what was said, and a course recording is filed by the class. See [Classes and word lists](classes.html) and [Schedule and reminders](schedule.html).

**File → Record** is ⌘R and works while Lectern is the front app.

### In the window

**Today** has one card to record with. It names the class that is on, or says what is next. The class name is a menu: pick another class, **New recording** (named after what is said in it), or **One-off recording**. The menu under it picks the microphone, or one app on this Mac. Then click the red **Record**. On every other page the same button is in the toolbar, and its arrow lists the classes.

While a lecture records, that card shows the running time, the sound arriving, the three marks, and the words as they are transcribed. The sound is a row of moving bars: tall while someone speaks, flat when nothing reaches the microphone. **Add slides…** attaches a PDF or PowerPoint deck to that recording. Attach lecture slides there, not by dropping the deck: a PDF dropped on the window is read as a timetable. **Stop & save** ends it.

Under the card are today's classes in order. A class that was recorded opens its transcript. A class that ended with no recording offers **Add recording…**, for a classmate's file. Lectern does not start that recording on its own. See [Schedule and reminders](schedule.html).

While either mode is recording, the menu bar icon turns into a red dot with the elapsed time. System audio also shows `Mac` beside the time, and the menu names the mode. Click the icon, then **Stop & save**. The file lands in `Inbox/`.

Saving takes a moment, for a lecture of 50 minutes about half a minute. **Today** and the menu say so, and you don't have to wait for it: **Record** starts the next recording at once. Recordings are saved one after the other.

Apart from that, the menu has no status line. A message that needs seeing, such as an unsaved recording, no microphone access, no permission to record system audio, a failed save, Voice Isolation, or a recording cut short by the lid, appears as a ⚠ item that opens the app.

**Settings → Menu bar** can hide Lectern from the menu bar, change the idle icon, turn the red dot or the time off, and open **Customize menu…** to edit which commands the menu offers. **Stop & save** stays on the recording menu even if every other item is off. If **Open Lectern** is off the menu, the Dock icon and the app window still open Lectern. The rest of those choices are on [Settings](settings.html).

Lectern never starts a recording on its own. The Mac will not idle-sleep while a recording is running.

Quitting Lectern, logging out, restarting or shutting down while a recording is running saves it first, with its marks and class. At the end of a session there is no time to convert the sound, so the recording is then a larger `.caf`. If your recordings folder is on another disk, it is saved when Lectern opens again.

Quitting while the last recording is still being saved waits until it is. If the next one is already running, or the Mac logs out or shuts down, the last one is saved when Lectern opens again.

### Room on the disk

While it records, Lectern needs about 0.4 GB an hour on the startup disk. **Today** says how much still fits when that is less than the rest of the class, or two hours, and a quarter of an hour more. With less than 20 minutes left, the menu bar shows `⚠ 18 min left` beside the time, and the warning stays on **Today** and in the menu until there is room again.

## Microphone recording

**Record** on the menu bar, **Record** in the window, and the global shortcut all start a microphone recording. Use this for a class in the room.

The first **Record** asks for microphone permission. macOS asks once more after the update to 0.0.22, the first notarized version. Later updates should not ask again, but a copy you rebuild yourself can. If access was denied, Lectern opens System Settings → Privacy & Security → Microphone and does not start.

The menu under the class on **Today** names the microphone Lectern will use, and changes it. Input volume, quality and the [microphone mode](#microphone-mode) are in **Settings → Recording**. Quality is Compact (64 kbps), Standard (96 kbps), or High (160 kbps). Standard is enough for a lecture.

A microphone recording is written as a `.caf` while the class is going, so the live draft can read it. **Stop & save** converts it to `.m4a` and moves it into the Inbox. The `.caf` is deleted when the `.m4a` is there. If the disk is too full for both, the Inbox gets the `.caf`.

Keep the lid open when this Mac's own microphone records. Closing the lid ends that recording; see [Audio input and the lid](#audio-input-and-the-lid).

## System audio

**Record system audio** on the menu, or **System audio from one app** in the source menu on **Today**, is a separate mode. It records one app, so a class in a browser or a call on headphones lands in the same Inbox.

Lectern asks which app to capture:

> Lectern records one app, not everything this Mac is playing. Pick the browser, player, or call that has the class.

**Record system audio** asks for Screen & System Audio Recording. macOS uses that setting for system audio. Lectern saves only the audio. If permission was denied, Lectern opens that Settings pane and does not start.

While system audio is recording, the menu bar shows `Mac` beside the elapsed time. System audio writes `.m4a` as it goes, plus a `.live.caf` sidecar for the draft. Closing the lid does not stop this mode.

If nothing is playing in the chosen app for 10 seconds, Lectern shows `No audio is playing in …`. When the recording display is on, the menu bar shows `⚠ no audio`. There is no alert sound.

## One-off recordings

**One-off recording**, on the status menu and in the menu of classes on **Today**, starts a career fair, a guest talk, or anything that is not a class.

The recording starts at once, without asking for a name. The file lands in `Inbox/One-off/`, the transcript stays out of the course folders, and it is named from what was said. The first one-off writes `Vocab/One-off.txt` with `@noclass`.

An event on your calendar can have its own name and folder, and the same record reminder as a lecture. Create `Vocab/Career fair.txt` with the single line `@noclass`, and name the file as the event is named on the calendar. An event whose title only starts with that name counts too. While such an event is on, **One-off recording** goes under its name. More on `@noclass` is on [Classes and word lists](classes.html).

## Marks

While a recording is running, the menu and **Today** offer three marks:

- **Didn't follow**
- **This matters**
- **Deadline**

In the window, ⌥⌘1, ⌥⌘2 and ⌥⌘3 make the same marks. **Today** lists the last eight. Each mark is a timestamp written beside the audio as `<name>.marks.json`. In the finished transcript the mark is its own line, such as `**Mark** [mm:ss]: didn't follow`. Marks show on the lecture's timeline and in its text. See [Transcripts](transcripts.html).

## Audio input and the lid

A microphone recording uses the input chosen on **Today** or in **Settings → Recording**. It is the same choice.

**Automatic** picks the input: this Mac's built-in microphone when AirPods, smart glasses or another headset is connected, so a class in the room is captured, or a USB or Thunderbolt desk mic when one is plugged in. A named input is used until it is unplugged. AirPods stay the system default for playback and for other apps.

A MacBook disconnects its built-in microphone in hardware when the lid closes, so anything recorded after that would be digital silence. Lectern checks the lid once a second while that microphone is recording and, when it closes, stops and saves to the Inbox exactly as **Stop & save** would. With the lid closed, a recording from the built-in microphone does not start: Lectern says `The lid is closed, and that switches off this Mac's own microphone.`

A USB or Thunderbolt microphone works with the lid closed, and so does system audio. Lectern goes on recording for as long as the Mac stays awake, which it normally does with a display and power connected.

These guards apply to either mode:

- If the Mac goes to sleep, for example because its lid is closed with no display connected, the recording is stopped and saved first.
- When the lid, sleep or an unplugged microphone ended a recording and its class is still on, Lectern asks at the top right of the screen to record the rest once you are back at the Mac. **Record** saves it under the same class, as a second recording. **Not now** ends the question.
- After 10 seconds of absolute silence (muted or wrong microphone, or nothing playing in the chosen app) Lectern shows a silent warning. For a microphone recording the status text says `No audio is reaching the mic: is the lid closed or the input muted?`. When the microphone has stopped delivering anything at all, it says `No audio is coming from …`. Silent spans are still written into the capture sidecar. There is no alert sound.
- When the microphone is unplugged, the recording is stopped and saved, and the status says `Microphone stopped: … was disconnected.`

### Smart glasses

Record the class with the Mac's own microphone, or a USB desk mic, and leave the glasses for listening or as a screen. The microphones in glasses are there for the voice of the person wearing them, so a lecturer across the room is likely to come out worse.

- **Automatic** does this for you. It passes over glasses that connect by Bluetooth, such as Ray-Ban Meta, and display glasses on USB that it knows by name: XREAL (Nreal), VITURE, RayNeo and Rokid. This goes by the name the glasses give the Mac and has not been tried with every model, so check the microphone named on **Today** before class. If it is the glasses, choose the Mac's microphone there.
- **To record with the glasses anyway**, choose them on **Today** or in **Settings → Recording**. They have to show up as an input in **System Settings → Sound**. Glasses that only work with a phone app don't.
- **With the lid closed** and the glasses as your screen, the Mac's own microphone is off. Open the lid, plug in a desk mic, or choose the glasses.

Lectern has no app on the glasses themselves. To bring in a transcript or a video from them, see [Import recordings](import.html#smart-glasses).

### Microphone mode

macOS has a microphone mode for each app: Standard, Wide Spectrum, or Voice Isolation. Voice Isolation is made for calls: it keeps the voice nearest to the Mac and filters out everything else. In a class that can remove the lecturer, who is across the room.

When Voice Isolation is on while the microphone records, **Today** and the menu bar say so. Click **Microphone mode…** on **Today**, then pick Standard or Wide Spectrum. **Settings → Recording → Microphone mode** shows the mode and opens the same choice. Lectern cannot pick it for you, and on some versions of macOS the choice is only there while something records.

### Your own typing

If you take notes on the Mac that records, the microphone hears every key. **Settings → Recording → Soften my typing** turns those clicks down in a second copy of the recording, made after Stop. It is off by default and works for recordings made while it is on, from the microphone only.

**Play** then uses the softened copy. The menu under the playback speed has **Soften My Typing**, which switches to the recording as it was and back.

- Lectern notes when a key goes down or up. macOS does not tell it which key, and no permission is needed. The times stay in memory and are gone once the copy is made.
- A click is turned down only where it is louder than the sound around it. A soft trace can remain, and so can a click that Lectern could not find. Typing on another laptop is not touched.
- The recording itself is not changed, and transcripts are made from it. [Cleaning the sound](accuracy.html) has made transcripts worse so far, and this way of doing it has not been measured.
- The copy takes as much room as the recording: about 43 MB an hour at Standard quality. It stays in `~/Library/Application Support/Lectern/Softened/` on this Mac and is not in iCloud. After you delete a recording, Lectern deletes its copy when it next starts. It keeps the copy if there is no other recording left, or if you have changed the recordings folder since; delete the file in `Softened` yourself then.
- Without a copy, for example on another Mac or when Lectern quit too soon after Stop, the recording plays as it is.

## Shortcuts

**Settings → Recording → Hotkeys** can set a global shortcut that starts a microphone recording while another app is in front. There is no global shortcut by default. Click the control, press a shortcut that includes Control, Option, or Command, and it is saved. **Clear** removes it.

The same shortcut stops and saves if a recording is already running. A shortcut that is only a modifier, or a key with no Control, Option, or Command, is refused. If another app already holds the shortcut, Settings says so and keeps the previous one. Lectern registers it with Carbon, so Accessibility permission is not needed.

**File → Record** stays ⌘R and still only works while Lectern is the front app.

## Dropped files

Drop audio or video anywhere on the main window to put it in the Inbox, or choose it with **File → Add Recording or Timetable…** (⌘O). A photo, PDF, or calendar file dropped on the window is read as a timetable instead; see [Schedule and reminders](schedule.html).

You can also save a QuickTime or Voice Memos recording into the Inbox folder. Common audio and video formats work: `m4a`, `mp3`, `wav`, `mp4`, `mov`, and so on. A dropped or synced file must sit unchanged for 60 seconds before it is processed. A recording Lectern itself saved skips that wait.

To transcribe a recording made on another device, copy the file into `Meetings/Inbox`. Lectern itself has no app for your iPhone or iPad yet; see [iPhone and iPad](platforms.html). A link that brings recordings from your iPhone or iPad [through iCloud](#recordings-from-your-iphone-or-ipad) is planned.

`5 people`, `5 speakers`, or `5p` in a recording's name tells the speaker labels how many voices to expect. The date and the start time in a name are not read as a number of people.

For a Discord call, record with the [Craig bot](https://craig.chat). It gives one track per person. Drop the mixed file into the Inbox.

Exports from Otter and the other transcription apps go through **Settings → Integrations → Transfer / Import**. See [Import recordings](import.html).

To transcribe a file without moving it, see [Running a script by hand](settings.html#running-a-script-by-hand).

### Recording from Terminal

`record-meeting` is a small recorder for Terminal. It is in Lectern's source code, not in the app, and uses the `ffmpeg` that Lectern installed, or one from Homebrew. In the source folder:

```sh
./engine/record-meeting "Game night (5 people)"
```

Press **Ctrl-C** or **q** to stop and save. Closing the window does the same. If the recording can't be saved in the Inbox, the last line says where it is.

`./engine/record-meeting --list` lists the microphones, and `MIC=2 ./engine/record-meeting "Game night"` records with number 2. The file goes to the Inbox of the folder you chose in Lectern, unless `MEETINGS_DIR` names another one.

## Recordings from your iPhone or iPad

> **Not in Lectern 0.0.22 yet.** The switch for this is there but can't be turned on, and the iPhone and iPad app isn't out. It is planned for a later update.

With the link in **Settings → Integrations → iPhone and iPad** turned on, a recording from your iPhone or iPad waits in your private iCloud database until this Mac has it. While Lectern is open, it puts the recording in the Inbox, a one-off in its own folder there, with its class and marks. It is then transcribed like any other recording. When the audio is safely in the Inbox, it is deleted from iCloud.

The state of the recording (taken, being transcribed, draft, final, or failed with the reason) and its transcript go back through iCloud. They are updated when the accurate pass finishes, or when the lecture is transcribed again or renamed. When Lectern looks, and how to turn the link on, is in [Settings](settings.html#iphone-and-ipad).

## After you stop

**Stop & save** writes an `.m4a` named with the date, the start time, and the class or recording name, such as `2026-11-04 14.10 Calculus.m4a`. The transcriber picks it up within minutes and writes the draft. After processing, the original moves to `Processed/`. A file that fails moves to `Failed/`, and you get a macOS notification either way.

**Activity** lists what is processing now, what is waiting in the Inbox or for the accurate pass, and what failed and why. **Try again** beside a failed recording puts it back in the Inbox with everything that belongs to it. While a draft is running, a small card at the top right of the window says so; when the draft is ready, that card offers **Open**.

Read the draft under **All Lectures**, or under its class in the sidebar. See [Transcripts](transcripts.html).

## Unsaved recordings

A recording in progress lives in `~/Library/Application Support/Lectern/` until **Stop & save** moves it to the Inbox. If Lectern or the Mac crashes during a lecture, the sound up to that moment is still there, also after you have recorded something else. A recording that you had already stopped is saved by itself the next time Lectern opens. [Recovering an unsaved recording](troubleshooting.html#recovering-an-unsaved-recording) has the steps.

If something else stops, see [Troubleshooting](troubleshooting.html).

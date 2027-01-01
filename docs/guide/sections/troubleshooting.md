# Troubleshooting

What to check when recording, transcription, or sorting stops.

Start with the log and the watchdog. **Today** shows the same problems `watchdog.sh --dry-run` finds. **Activity** lists what is processing now and what is waiting. Thresholds for those checks are in [Settings](settings.html).

## The log

The log is in `~/Library/Logs/meeting-transcriber.log`. **Log** at the bottom of **Activity** opens it.

On a new Mac nothing is processed until Lectern's tools have arrived. **Today** says what is still downloading. After that, no `processing` lines while recordings sit in `Meetings/Inbox` means the agent isn't starting: check

```sh
launchctl list | grep meeting-transcriber
```

Record-reminder lines start with `record-reminder:`. Watchdog findings are `watchdog:` lines. After processing, originals move to `Processed/`. Files that fail move to `Failed/`, and you get a macOS notification either way. **Activity** says why each one failed, and **Try again** there puts it back in the Inbox.

## Report a problem or suggest something

If this page doesn't help, choose **Help → Report a problem…**, or click **Report a problem…** at the bottom of **Activity**. For a wish, choose **Help → Suggest something…**. Each opens a form on GitHub in your browser. Lectern fills in its own version and, for a problem, your version of macOS, the chip and the memory. You see all of it in the form and can change it. Nothing is posted until you submit the form.

You need a GitHub account, which is free. What you submit is public, so leave out names. Paste only the few lines of the log around the problem, and read them first. The log has the names of your recordings and classes, and it can have your user name, the names of other computers, and what a lecture was about. The form says what to take out. [Privacy](privacy.html#reporting-a-problem) has the details.

## Watchdog

`watchdog.sh` runs every 30 minutes and posts a "Lectern needs a look" notification when:

- an agent of the pipeline (`meeting-transcriber`, `.nightly`, and on older installs `voicememo-import` and `voicememo-sync`) isn't loaded or its last run failed. Exit 78 means launchd could not start the program at all, as in the 2026-10-13 outage;
- the fast pass hasn't finished a run for an hour (`STALE_MINUTES`) while the Mac has been awake;
- the fast pass or the accurate pass is running but has got nowhere for 6 hours, counted while the Mac is awake. Until that run ends, no new recording gets a draft, or no draft gets its accurate version. Restarting the Mac ends it;
- the transcriber says what stops it: macOS doesn't let it open the recordings folder, its speech model is not on this Mac yet, the cloud client can't be reached or refuses its key, or the disk is full;
- the recordings folder has been opening for more than half a minute. macOS may be asking whether python3 may open it: see [Permissions](#permissions);
- a recording has sat in `Meetings/Inbox` for over 2 hours (`STUCK_MINUTES`). With **Draft: Overnight**, and on an [Intel Mac](intel.html), it has a day longer, because it waits for the night;
- a lecture (2 minutes or longer) is still a fast draft after 3 days (`DRAFT_DAYS`): leave the Mac open and plugged in overnight, or run the accurate pass by hand with `./transcribe_meetings.py --nightly --force [--limit N]`. When a cloud client does that pass, the message names it. If the overnight model is not on this Mac yet, the message says that instead.

For a late draft, **Run now** on **Activity** starts the accurate pass at once, with no command.

A problem has to turn up on two checks in a row before it notifies, so the first check after a wake doesn't fire before the transcriber has caught up. After that it repeats at most every 6 hours (`REPEAT_HOURS`), drafts once a day. Every finding is also a `watchdog:` line in the log.

The watchdog uses only zsh and system tools, so it keeps running when Lectern's Python is missing. macOS doesn't let zsh under launchd into iCloud Drive (`Operation not permitted`), so the transcriber writes what's in the Inbox and which transcripts are drafts to `~/Library/Caches/meeting-transcriber.status` after every run, and the watchdog reads that. The file going stale is itself a warning.

Two commands are for a closer look. [Running a script by hand](settings.html#running-a-script-by-hand) says where to run them:

- `./watchdog.sh --dry-run` prints what is wrong right now, without notifying. It uses the thresholds you saved in **Advanced settings…**, as the watchdog itself does.
- `./watchdog.sh --install` (re)loads only the watchdog, without re-running `install.sh`.

When the accurate pass is **Off** or set to **Fast drafts only**, or the first launch's questions are not answered yet, the draft stands and the watchdog does not call a draft late. While a GPU host is unreachable or a cloud client can't be used, drafts wait; the log says why, and the watchdog speaks up after 3 days.

## Drafts that stay drafts

The accurate pass runs between 1:00 and 7:00 at night, while the Mac is awake and plugged in. On battery, asleep, at other hours, or with **Fast drafts only**, it just waits, and the log has no line about that. **Run now** on **Activity** starts it at any hour. A GPU machine or a cloud client that does the pass needs neither the night nor the power. If the pass had power and time and still did not start, the log says why on a line with `accurate pass skipped:`, and so does **Activity** after **Run now**:

- `no model is chosen yet`: choose **Finish setting up Lectern…** in the menu bar, or pick a model in **Settings → Models**.
- `its model waits for another network` or `its tools wait for another network`: this Mac is on a hotspot or in Low Data Mode. **Download now** on **Today** fetches the model anyway.
- `this Mac's disk is too full for its model`: free some space, or choose a smaller model in **Set up…**.
- `its model is not on this Mac yet, and nothing answers`: Lectern needs the internet once to download it.

It tries again by itself, and the drafts wait for it. One lecture that fails three times in a night waits until the next one: see **One lecture can't be done** under [If Lectern is stopped](#if-lectern-is-stopped-or-the-disk-is-full-while-it-saves).

## Permissions

The app and its transcriber are two programs, and macOS can ask about the recordings folder for each: once for Lectern, once for python3 (it may be shown as python3.12). Click **Allow** for both.

While the question about python3 is open, nothing is transcribed. After half a minute **Today** says `macOS may be asking whether python3 … may open` your folder. Look for the question, also behind other windows. After **Allow** the same run goes on, with every recording that waits. If there is no question, the folder is only slow to open, for example on a disk that was asleep or while iCloud fetches it.

If **Today** says `macOS does not let the transcriber open …`, or the log shows `Operation not permitted` on that folder, open System Settings → Privacy & Security → Files & Folders and turn on the folder for python3 (it may be shown as python3.12). If it is not listed there, or that does not help, go to Full Disk Access next to it, click **+**, press Command-Shift-G, paste `~/Library/Application Support/Lectern/runtime/python/bin/python3`, press Return, and click **Open**. You don't have to restart anything. The transcriber tries again when you go back to Lectern, and every 10 minutes.

If **Today** says `meeting-transcriber is not loaded`, look in System Settings → General → Login Items & Extensions. If Lectern's background jobs are off there (they may be shown as python3), turn them on: Lectern leaves them off until you do. Then quit Lectern and open it again. It loads its background jobs when it opens.

If the log shows `cannot read …` or `cannot make …` with the name of a folder, Lectern could not open or make your recordings folder. The rest of the line says why: macOS keeps the folder closed, or the disk it is on is not connected. Until that is put right, new recordings wait, the accurate pass is skipped, and no lecture is taken off your list. While a disk is not connected, Lectern can't show the lectures on it. They are back once you connect it.

The first **Record** asks for microphone permission. macOS asks once more after the update to 0.0.22, the first notarized version. Later updates should not ask again, but a copy you rebuild yourself can. **Record system audio** asks for Screen & System Audio Recording (macOS uses that setting for system audio; Lectern saves only the audio, not the screen). If permission was denied, Lectern opens that Settings pane and does not start. After the update to 0.0.22, turn Lectern on there again, then quit and reopen it. If it looks on already, turn it off and on.

A message that needs seeing, such as unsaved recordings, no microphone access, no permission to record system audio, a failed save, a disk that is almost full, Voice Isolation, or a recording cut short by the lid, appears as a ⚠ item on the menu bar that opens the app.

macOS asks about the calendar when you choose **Use calendar**, so Lectern can read class times. See [Schedule and reminders](schedule.html).

## Recovering an unsaved recording

A crash does not lose the lecture. If Lectern or the Mac crashes during a recording, the sound up to that moment is still on this Mac. The next time Lectern opens, **Today** lists that recording with its class, its date and how long it is. Click **Save**. The sound goes to the Inbox under its proper name, with its marks, class and slides, and is transcribed like any other. You can record other lectures before you do that.

If Lectern or the Mac went down after **Stop & save**, while the recording was being saved, there is nothing to click. Lectern saves it when it opens.

A recording that could not be saved, for example because the disk with your recordings folder was unplugged, is listed there too, with the reason. Connect the disk or make room, then click **Try again**. Lectern also tries again by itself each time it opens. The recording stays on the list until it is saved.

A recording that an older version of Lectern left has no note of its class. It gets the class that was on the timetable at that time, or the name Meeting.

If the disk is full when you stop a system-audio recording, or Lectern crashes during one, the `.m4a` is cut off and will not open. What gets saved then, by itself or after a crash with **Save**, is the `.live.caf` beside it, which has the same sound. The `.m4a` stays on the list, because it can hold a little more. When you don't need that, click **Move to Trash**.

### By hand

The files are in `~/Library/Application Support/Lectern/`. In Finder, choose **Go → Go to Folder…** and paste that. A microphone recording is a file that starts with `meeting-` and ends in `.caf`. Rename it like Lectern's own recordings, for example `2026-11-04 14.10 Calculus.caf`, and move it into `Meetings/Inbox/`. The name gives the transcript its date, time and class.

### If only the `.m4a` is left

A system-audio `.m4a` that was cut off, with no `.live.caf` beside it, is listed on **Today** with **Show in Finder**. It has all the sound but no index, so players and `ffmpeg` refuse it ("moov atom not found"). A small tool in Lectern's source code can rebuild it. Put the file in Downloads as `broken.m4a`, then paste this into Terminal. If macOS offers to install its command line tools, accept, and paste it again when they are installed.

```sh
cd ~/Downloads
curl -LO https://raw.githubusercontent.com/Julian-Schwabecher/lectern/main/tools/recover_aac.c
curl -LO https://github.com/FreewareAdvancedAudio/faad2/archive/refs/tags/2.11.4.tar.gz
tar xf 2.11.4.tar.gz
cc -O2 -w -DHAVE_STDINT_H -DPACKAGE_VERSION='"2.11.4"' -Ifaad2-2.11.4/include -Ifaad2-2.11.4/libfaad -o recover_aac recover_aac.c faad2-2.11.4/libfaad/*.c
./recover_aac broken.m4a 61440 fixed.aac
"$HOME/Library/Application Support/Lectern/runtime/bin/ffmpeg" -i fixed.aac -c copy fixed.m4a
```

`61440` is where the sound starts in the file. The tool should print `errors 0` and about the length of the lecture in minutes. Then rename `fixed.m4a` and move it into the Inbox as above.

Use faad2 2.11.4, as here, and not the one from Homebrew: since version 2.12 it cannot do this, and the tool then prints `frames 1 (0.0 s = 0.0 min)`.

## If Lectern is stopped, or the disk is full, while it saves

A lecture is saved in one go: the new files are written in full beside the old ones, and only then take their places. Until then the draft is the lecture.

- **The disk is full.** Nothing changes. A draft stays a draft, and a later accurate pass does the lecture again. A new recording waits in the Inbox, and **Today** says why. Make room, and a later run transcribes it. You don't have to move anything.
- **Lectern, or the Mac, is stopped in the middle.** The next run finishes what was being saved, or starts that lecture again. You don't have to do anything. If you renamed the class's folder in the meantime, a new recording can stay out of the list for a day, and is then transcribed again.
- **One lecture can't be done**, because its files are damaged or locked in Finder, say, or because the model hears next to nothing in it or isn't done after an hour (or three times the lecture's length, if that is longer). The log names it, its draft stays, and the others go on. The accurate pass on this Mac tries it again after the others, three times in all. Then it waits until the next night, and after that it tries every second night. **Run now** on **Activity** tries it at once.
- **The course folder is away**, on a disk that is not connected, say. The lecture is saved in `Meetings/Transcripts/`, and each later run tries to make the copy.

### Lectures that 0.0.18 and older lost

Up to 0.0.18, a stop or a full disk at the wrong moment could take a lecture out of the list. Its recording and its draft (`<name>.fast.md`, `.fast.json` and `.fast.srt`) stayed on the disk. The accurate pass now puts such a lecture back in the list by itself, when part of the finished version is there too: then it was certainly being saved. If the copy in your course folder is whole, that is taken. Otherwise the draft comes back and the lecture is transcribed again from its recording. What was there of the finished version, its notes, and what you corrected in the course folder are kept in `Meetings/Replaced/stopped/`.

If only the draft and the recording are left, you may have deleted the lecture yourself, and Lectern leaves it alone. This lists those lectures ([Running a script by hand](settings.html#running-a-script-by-hand) says where to type it):

```sh
./transcribe_meetings.py --bring-back --dry-run
```

`./transcribe_meetings.py --bring-back` puts all of them back, and with a name in quotes only that one: `./transcribe_meetings.py --bring-back "2026-11-04 14.10 Calculus"`. It needs the lecture's recording, unless the copy in the course folder is whole, and it leaves alone what was changed in the last hour. To delete a lecture for good, delete its `.fast` files too.

A draft can have been cut off as well, and then there is nothing to put back. `--bring-back` names such a lecture. Move its recording from `Meetings/Processed/` or `Meetings/Failed/` into `Meetings/Inbox/`, and it is transcribed again.

## Silent or broken recordings

**Keep the lid open while this Mac's own microphone records.** A MacBook cuts it when the lid closes, so Lectern stops and saves that recording. A USB microphone and system audio go on for as long as the Mac stays awake.

If the Mac goes to sleep, either recording is stopped and saved first. When you are back during the same class, Lectern asks to record the rest.

After 10 s of absolute silence (`averagePower` below `-100`: muted or wrong microphone, closed lid, or nothing playing in the chosen app) Lectern shows a silent warning. The status text says `No audio is reaching the mic: is the lid closed or the input muted?` for a microphone recording, `No audio is coming from …` when the microphone delivers nothing at all, or `No audio is playing in …` for system audio. When the recording display is on, the menu bar shows `⚠ no audio`. Silent spans are still written into the capture sidecar. There is no alert sound.

A lecture is recorded from this Mac's microphone, or a USB desk mic, even when AirPods or smart glasses are connected. **Today** names the input, and **Settings → Recording** has the rest of the audio choices. See [Recording](recording.html).

If the lecturer is faint or cut off while people near the Mac are clear, look at **Settings → Recording → Microphone mode**. Voice Isolation keeps the voice nearest to the Mac and filters out the rest. Standard and Wide Spectrum keep the room.

If a file lands in `Failed/`, **Activity** says why, and so does its class in the week on **Schedule**. On **Today**, click the class to get to **Activity**. **Try again** puts the recording back in the Inbox, with its marks, class, slides and another app's transcript. Moving the file back into `Inbox/` yourself does the same, but a recording that was in a folder there, such as `One-off/`, has to go back into that folder.

A recording does not go there for a fault that passes. While its speech model is missing, the cloud client can't be reached or refuses its key, or the disk is full, it waits in the Inbox. **Today** says what it waits for, and Lectern tries again every 10 minutes. What a cloud client has already transcribed of a long recording is kept meanwhile and not sent again. This Mac's own draft, which OpenAI's `gpt-transcribe` needs for the times, is kept too. A dropped or synced file waits `SETTLE_SECONDS` (60 by default) until it is unchanged; a recording Lectern itself saved skips that wait.

## The link to your iPhone and iPad

When the link is on and can't work, its card in **Settings → Integrations → iPhone and iPad** shows **The link does not work now**, with what is wrong:

- **No network, or iCloud doesn't answer.** Lectern tries again by itself. Nothing is lost.
- **This Mac is not signed in to iCloud.** Sign in under System Settings.
- **iCloud is not allowed on this Mac**, by a profile or Screen Time. Lift that restriction, or ask whoever manages this Mac.
- **Your iCloud storage is full.** This Mac can't answer your iPhone or iPad, so it takes no new recordings from iCloud either. They stay there. Free up or buy storage, and the link goes on by itself.
- **This Mac's disk is full.** Recordings stay in iCloud until there is room.
- **The recordings folder can't be reached**, on an unplugged disk, say. Recordings stay in iCloud until it is back.
- **iCloud isn't set up for this build of Lectern.** Update Lectern.

Other things to check:

- **Class times could not be sent**, or **the timetable is too large.** The card says so below the switch. Recordings and transcripts go on. For a timetable that is too large, Lectern first sends fewer weeks, and at least the next 2.
- **Classes are old or missing on your iPhone or iPad.** Lectern sends them only while it is open. If it can't read your calendar or word lists, the classes sent last stay. **Schedule** on this Mac shows which classes it knows.
- **The switch is grey.** A copy you build yourself can't have the link. See [iPhone and iPad](settings.html#iphone-and-ipad).
- **The link turned itself off.** Another Apple Account is signed in on this Mac, and the card says so. Turn it on again to use that account's iCloud.
- **A recording doesn't arrive.** Is Lectern open, and the switch on? Does the card say that a recording waits? Click **Check now**. Is the same Apple Account signed in on your iPhone or iPad and on this Mac? With two Macs that have the link on, the other one may have taken it.

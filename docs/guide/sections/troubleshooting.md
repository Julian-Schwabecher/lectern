# Troubleshooting

What to check when recording, transcription, or sorting stops.

Start with the log and the watchdog. **Today** shows the same problems `watchdog.sh --dry-run` finds. **Activity** lists what is processing now and what is waiting. Thresholds for those checks are in [Settings](settings.html).

## The log

The log is in `~/Library/Logs/meeting-transcriber.log`. **Log** at the bottom of **Activity** opens it.

On a new Mac nothing is processed until Lectern's tools have arrived. **Today** says what is still downloading. After that, no `processing` lines while recordings sit in `Meetings/Inbox` means the agent isn't starting: check

```sh
launchctl list | grep meeting-transcriber
```

Record-reminder lines start with `record-reminder:`. Watchdog findings are `watchdog:` lines. After processing, originals move to `Processed/`. Files that fail move to `Failed/`, and you get a macOS notification either way.

## Watchdog

`watchdog.sh` runs every 30 minutes and posts a "Lectern needs a look" notification when:

- an agent of the pipeline (`meeting-transcriber`, `.nightly`, and on older installs `voicememo-import` and `voicememo-sync`) isn't loaded or its last run failed. Exit 78 means launchd could not start the program at all, as in the 2026-10-13 outage;
- the fast pass hasn't finished a run for an hour (`STALE_MINUTES`) while the Mac has been awake;
- the transcriber says what stops it: macOS doesn't let it open the recordings folder, or its speech model is not on this Mac yet;
- a recording has sat in `Meetings/Inbox` for over 2 hours (`STUCK_MINUTES`);
- a lecture (2 minutes or longer) is still a fast draft after 3 days (`DRAFT_DAYS`): leave the Mac open and plugged in overnight, or run the accurate pass by hand with `./transcribe_meetings.py --nightly --force [--limit N]`. When a cloud client does that pass, the message names it. If the overnight model is not on this Mac yet, the message says that instead.

For a late draft, **Run now** on **Activity** starts the accurate pass at once, with no command.

A problem has to turn up on two checks in a row before it notifies, so the first check after a wake doesn't fire before the transcriber has caught up. After that it repeats at most every 6 hours (`REPEAT_HOURS`), drafts once a day. Every finding is also a `watchdog:` line in the log.

The watchdog uses only zsh and system tools, so it keeps running when Lectern's Python is missing. macOS doesn't let zsh under launchd into iCloud Drive (`Operation not permitted`), so the transcriber writes what's in the Inbox and which transcripts are drafts to `~/Library/Caches/meeting-transcriber.status` after every run, and the watchdog reads that. The file going stale is itself a warning.

Two commands are for a closer look. [Running a script by hand](settings.html#running-a-script-by-hand) says where to run them:

- `./watchdog.sh --dry-run` prints what is wrong right now, without notifying.
- `./watchdog.sh --install` (re)loads only the watchdog, without re-running `install.sh`.

When the accurate pass is **Off** or set to **Fast drafts only**, or the first launch's questions are not answered yet, the draft stands and the watchdog does not call a draft late. While a GPU host is unreachable or a cloud client can't be used, drafts wait; the log says why, and the watchdog speaks up after 3 days.

## Drafts that stay drafts

The accurate pass runs between 1:00 and 7:00 at night, while the Mac is awake and plugged in. If it does not start, the log says why on a line with `accurate pass skipped:`, and so does **Activity** after **Run now**:

- `no model is chosen yet`: choose **Finish setting up Lectern…** in the menu bar, or pick a model in **Settings → Models**.
- `its model waits for another network` or `its tools wait for another network`: this Mac is on a hotspot or in Low Data Mode. **Download now** on **Today** fetches the model anyway.
- `this Mac's disk is too full for its model`: free some space, or choose a smaller model in **Set up…**.
- `its model is not on this Mac yet, and nothing answers`: Lectern needs the internet once to download it.

It tries again by itself, and the drafts wait for it.

## Permissions

The app and its transcriber are two programs, and macOS can ask about the recordings folder for each: once for Lectern, once for python3. Click **Allow** for both. If **Today** says `macOS does not let the transcriber open …`, or the log shows `Operation not permitted` on that folder, open System Settings → Privacy & Security → Full Disk Access, click **+**, press Command-Shift-G, paste `~/Library/Application Support/Lectern/runtime/python/bin/python3`, press Return, and click **Open**.

The first **Record** asks for microphone permission, and macOS can ask again after Lectern is updated or rebuilt. **Record system audio** asks for Screen & System Audio Recording (macOS uses that setting for system audio; Lectern saves only the audio, not the screen). If permission was denied, Lectern opens that Settings pane and does not start.

A message that needs seeing, such as unsaved recordings, no microphone access, no permission to record system audio, a failed save or a recording cut short by the lid, appears as a ⚠ item on the menu bar that opens the app.

macOS asks about the calendar when you choose **Use calendar**, so Lectern can read class times. See [Schedule and reminders](schedule.html).

## Recovering an unsaved recording

If Lectern or the Mac crashes during a recording, the sound up to that moment is still in `~/Library/Application Support/Lectern/`. Do this before you record again: saving the next recording deletes every `.live.caf` file.

1. In Finder, choose **Go → Go to Folder…** and paste `~/Library/Application Support/Lectern`.
2. Find the file that starts with `meeting-` and ends in `.caf`. A microphone recording leaves one. System audio leaves an `.m4a` that will not open and a `.live.caf` with the same sound: take the `.live.caf`.
3. Rename it like Lectern's own recordings, for example `2026-11-04 14.10 Calculus.caf`. The name gives the transcript its date, time and class.
4. Move it into `Meetings/Inbox/`. It is transcribed like any other recording.
5. When the transcript is there, delete what is left of that recording. Lectern mentions it each time it opens until it is gone.

### If only the `.m4a` is left

A system-audio `.m4a` that was cut off has all the sound but no index, so players and `ffmpeg` refuse it ("moov atom not found"). A small tool in Lectern's source code can rebuild it. Put the file in Downloads as `broken.m4a`, then paste this into Terminal. If macOS offers to install its command line tools, accept, and paste it again when they are installed.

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

## Silent or broken recordings

**Keep the lid open while you record the microphone.** A MacBook cuts its built-in microphone when the lid closes, so Lectern stops and saves that recording. System audio is a separate mode and is not stopped by the lid.

If the Mac goes to sleep for any other reason, either recording is stopped and saved first.

After 10 s of absolute silence (`averagePower` below `-100`: muted or wrong microphone, closed lid, or nothing playing in the chosen app) Lectern shows a silent warning. The status text says `No audio is reaching the mic: is the lid closed or the input muted?` for a microphone recording, or `No audio is playing in …` for system audio. When the recording display is on, the menu bar shows `⚠ no audio`. Silent spans are still written into the capture sidecar. There is no alert sound.

A lecture is recorded from this Mac's microphone, or a USB desk mic, even when AirPods are connected. **Today** names the input, and **Settings → Recording** has the rest of the audio choices. See [Recording](recording.html).

If a file lands in `Failed/`, the log names the error. A recording that only misses its speech model does not go there. It waits in the Inbox, and is transcribed when the model has arrived. A dropped or synced file waits `SETTLE_SECONDS` (60 by default) until it is unchanged; a recording Lectern itself saved skips that wait.

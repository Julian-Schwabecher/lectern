# Troubleshooting

What to check when recording, transcription, or sorting stops.

Start with the log and the watchdog. **Today** shows the same problems `watchdog.sh --dry-run` finds. **Activity** lists what is processing now and what is waiting. Thresholds for those checks are in [Settings](settings.html).

## The log

The log is in `~/Library/Logs/meeting-transcriber.log`. **Log** at the bottom of **Activity** opens it.

No `processing` lines while recordings sit in `Meetings/Inbox` means the agent isn't starting: check

```sh
launchctl list | grep meeting-transcriber
```

Record-reminder lines start with `record-reminder:`. Watchdog findings are `watchdog:` lines. After processing, originals move to `Processed/`. Files that fail move to `Failed/`, and you get a macOS notification either way.

## Watchdog

`watchdog.sh` runs every 30 minutes and posts a "Lectern needs a look" notification when:

- an agent of the pipeline (`meeting-transcriber`, `.nightly`, and on older installs `voicememo-import` and `voicememo-sync`) isn't loaded or its last run failed. Exit 78 means launchd could not start the program at all, as in the 2026-10-13 outage;
- the fast pass hasn't finished a run for an hour (`STALE_MINUTES`) while the Mac has been awake;
- a recording has sat in `Meetings/Inbox` for over 2 hours (`STUCK_MINUTES`);
- a lecture (2 minutes or longer) is still a fast draft after 3 days (`DRAFT_DAYS`): leave the Mac open and plugged in overnight, or run the accurate pass by hand with `./transcribe_meetings.py --nightly --force [--limit N]`. When a cloud client does that pass, the message names it.

A problem has to turn up on two checks in a row before it notifies, so the first check after a wake doesn't fire before the transcriber has caught up. After that it repeats at most every 6 hours (`REPEAT_HOURS`), drafts once a day. Every finding is also a `watchdog:` line in the log.

The watchdog uses only zsh and system tools, so it keeps running when Lectern's Python is missing. macOS doesn't let zsh under launchd into iCloud Drive (`Operation not permitted`), so the transcriber writes what's in the Inbox and which transcripts are drafts to `~/Library/Caches/meeting-transcriber.status` after every run, and the watchdog reads that. The file going stale is itself a warning.

- `./watchdog.sh --dry-run` prints what is wrong right now, without notifying.
- `./watchdog.sh --install` (re)loads only the watchdog, without re-running `install.sh`.

When the accurate pass is **Off**, the draft stands and the watchdog does not call a draft late. While a GPU host is unreachable or a cloud client can't be used, drafts wait; the log says why, and the watchdog speaks up after 3 days.

## Permissions

If the log shows `Operation not permitted` on the iCloud folder, open System Settings → Privacy & Security → Full Disk Access and add the agent's Python (`~/Library/Application Support/Lectern/runtime/python/bin/python3`).

The first Record after each rebuild asks for microphone permission. **Record system audio** asks for Screen & System Audio Recording (macOS uses that setting for system audio; Lectern saves only the audio, not the screen). If permission was denied, Lectern opens that Settings pane and does not start.

A message that needs seeing, such as unsaved recordings, no microphone access, no permission to record system audio, a failed save or a recording cut short by the lid, appears as a ⚠ item on the menu bar that opens the app.

Calendar access is asked once, so Lectern can read class times. See [Schedule and reminders](schedule.html).

## Recovering an unsaved recording

In-progress audio lives in `~/Library/Application Support/Lectern/` until Stop moves it to the Inbox. A microphone recording is a `.caf` until Stop converts it to `.m4a`. System audio still writes `.m4a` as it goes, plus a `.live.caf` sidecar for the draft. If the app is killed mid-recording, a system-audio `.m4a` has all the audio but no index ("moov atom not found"). To rebuild it:

```sh
brew install faad2
cc -O2 -I/opt/homebrew/include -L/opt/homebrew/lib -o tools/recover_aac tools/recover_aac.c -lfaad
tools/recover_aac broken.m4a 61440 out.aac     # 61440 = where the audio starts
ffmpeg -i out.aac -c copy fixed.m4a
```

It walks the raw AAC frames with a decoder and should report `errors 0` and an end position equal to the file size.

## Silent or broken recordings

**Keep the lid open while you record the microphone.** A MacBook cuts its built-in microphone when the lid closes, so Lectern stops and saves that recording. System audio is a separate mode and is not stopped by the lid.

If the Mac goes to sleep for any other reason, either recording is stopped and saved first.

After 10 s of absolute silence (`averagePower` below `-100`: muted or wrong microphone, closed lid, or nothing playing in the chosen app) Lectern shows a silent warning. The status text says `No audio is reaching the mic: is the lid closed or the input muted?` for a microphone recording, or `No audio is playing in …` for system audio. When the recording display is on, the menu bar shows `⚠ no audio`. Silent spans are still written into the capture sidecar. There is no alert sound.

A lecture is recorded from this Mac's microphone, or a USB desk mic, even when AirPods are connected. **Today** names the input, and **Settings → Recording** has the rest of the audio choices. See [Recording](recording.html).

If a file lands in `Failed/`, the log names the error. A dropped or synced file waits `SETTLE_SECONDS` (60 by default) until it is unchanged; a recording Lectern itself saved skips that wait.

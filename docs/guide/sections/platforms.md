# iPhone and iPad

Lectern itself runs on a Mac. How a recording from another device gets there, and what was removed.

## Lectern runs on a Mac

Lectern is built around one MacBook that records and transcribes. Recording, the live draft, speaker labels, and the accurate pass all run on that Mac. See [Install](install.html) for the Mac you need: Apple Silicon with macOS 14 or later. An Intel Mac has [a version of its own](intel.html), which transcribes only at night and has no live draft or accurate pass.

You need the Mac awake to record and to transcribe. The overnight accurate pass also needs the Mac plugged in, unless another machine runs that pass. See [How transcription works](pipeline.html).

For Windows there is a [test version](https://github.com/Julian-Schwabecher/lectern/releases?q=windows-v), which isn't ready to rely on. These pages are about the Mac.

## Recordings from your iPhone or iPad

> **Not in Lectern 0.0.22 yet.** The switch for this is there but can't be turned on, and the iPhone and iPad app isn't out. It is planned for a later update.

A recording from your iPhone or iPad can come through your private iCloud into the Inbox, and its transcript goes back the same way. The names, times and rooms of your classes and one-off events are sent through iCloud too, including those from Google Calendar. This is off until you turn it on in **Settings → Integrations → iPhone and iPad**. See [Recordings from your iPhone or iPad](recording.html#recordings-from-your-iphone-or-ipad), and [Privacy](privacy.html#the-link-to-your-iphone-and-ipad) for what iCloud stores.

## What was removed

Earlier versions had two iPhone/iPad pieces, both removed in December 2026 and kept only in the git history:

- **The Voice Memos importer** (`importer/`, `VoiceMemoImporter.app`), which copied memos synced from an iPhone or iPad into the Inbox, and the **iPhone or iPad** choice that Set up… used to offer.
- **The iPad record reminder**: the app wrote `Meetings/record-reminder.json` for a Shortcuts automation that offered to start a Voice Memos recording when GoodNotes opened.

An older install keeps working until you remove it: the importer's agents (`com.$USER.voicememo-import`, `com.$USER.voicememo-sync`) and the app stay where they are, and the [Uninstall](uninstall.html) commands still remove them.

## Copying a file from another device

To transcribe a recording made on another device, copy the file into `Meetings/Inbox`. Any common audio or video format works: m4a, mp3, wav, mp4, mov, and so on. You can also drop the file on the Lectern window, or save a QuickTime or Voice Memos recording into the Inbox folder.

A dropped or synced file must sit unchanged for `SETTLE_SECONDS` (60 by default) before it is processed. See [Settings](settings.html).

If the Meetings folder itself is on Dropbox, Google Drive, or Syncthing, that is the path for a phone that syncs files onto the Mac. **Set up…** sets that folder. Lectern still transcribes on the Mac.

Lectern's own transcript stays the source of truth. To bring lectures over from Otter and the other transcription apps, use [Import recordings](import.html).

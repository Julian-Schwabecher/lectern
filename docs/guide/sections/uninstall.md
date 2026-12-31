# Uninstall

Remove the app and what it left on this Mac. Recordings stay where you put them.

Quit Lectern, unload the launchd agents, and delete the apps. Recordings, transcripts, and word lists stay in the folder Set up… chose.

If this Mac wakes at 1:30 for Lectern, turn that switch off in **Set up…** first. Without Lectern, open Terminal and run `sudo pmset repeat cancel`. It asks for your login password and removes every repeating wake.

If the [link to your iPhone and iPad](settings.html#iphone-and-ipad) is on, turn it off first, in **Settings → Integrations**. That removes this Mac and its class times from iCloud. Otherwise they stay there.

## Stop and remove the app

Open Terminal, paste this, and press Return:

```sh
for p in $(find ~/Library/LaunchAgents -name com.julian.lectern.plist -o -name 'com.*.meeting-recorder.plist' -o -name "com.$USER.meeting-transcriber*.plist" -o -name "com.$USER.voicememo-*.plist"); do
  launchctl bootout gui/$(id -u) "$p"; rm "$p"
done
osascript -e 'quit app "Lectern"' -e 'quit app "MeetingRecorder"'
rm -rf /Applications/Lectern.app ~/Applications/Lectern.app ~/Applications/MeetingRecorder.app ~/Applications/VoiceMemoImporter.app
```

The first lines unload Lectern's background jobs and its start at login. The names with `voicememo`, `MeetingRecorder`, and `VoiceMemoImporter` are from older installs; see [iPhone and iPad](platforms.html).

## What stays

Your recordings and transcripts stay where Set up… put them: `iCloud Drive/Meetings` by default, or `~/Documents/Lectern` without iCloud Drive, or the folder you chose. Word lists in `Vocab/` stay with that folder.

What the link to your iPhone and iPad put in iCloud can stay too: recordings that still wait, and transcripts already sent. [Privacy](privacy.html#the-link-to-your-iphone-and-ipad) says how to delete it.

These stay too. Delete them in Finder if you want nothing left (**Go → Go to Folder…** takes the path):

- `~/Library/Application Support/Lectern/`: the app's choices, its private Python and ffmpeg, the accurate pass's tools, cloud client keys, the Canvas and Google sign-ins, and copies of recordings with [your typing softened](recording.html#your-own-typing). A recording that was never saved would be here as well.
- `~/Library/Logs/meeting-transcriber.log`, and in `~/Library/Caches/` everything that starts with `meeting-transcriber` or `lectern`: the log and the caches.
- `~/Library/Caches/pip/`: what is left from installing the accurate pass's tools. Other Python programs on this Mac use the same folder.
- In `~/Library/Preferences/`, `Caches/`, `HTTPStorages/`, and `WebKit/`, the items with `com.julian.lectern` or `meeting-recorder` in their names: the app's own preferences.

## Downloaded models

The models take the most space, up to several gigabytes. **Settings → Models** removes only those the current choice does not use, so delete the rest in Finder:

- `~/Library/Application Support/FluidAudio/Models/`: the draft and speaker-label models.
- In `~/.cache/huggingface/hub/`, the folders with `cohere-transcribe`, `Qwen3-ASR`, or `Qwen3-0.6B` in their names: the accurate pass and lecture naming. Other programs that use Hugging Face keep their models in the same place.

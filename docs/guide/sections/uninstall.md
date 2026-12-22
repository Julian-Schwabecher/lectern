# Uninstall

Remove the app and agents. Recordings stay where you put them.

Quit Lectern, unload the launchd agents, and delete the apps. Recordings, transcripts, and word lists stay in the folder Set up… chose.

## Stop and remove the app

```sh
for l in com.$USER.meeting-transcriber com.$USER.meeting-transcriber.nightly com.$USER.meeting-transcriber.watchdog com.$USER.voicememo-import com.$USER.voicememo-sync com.$USER.meeting-recorder; do
  launchctl bootout gui/$(id -u)/$l; rm ~/Library/LaunchAgents/$l.plist
done
osascript -e 'quit app "Lectern"' -e 'quit app "MeetingRecorder"'
rm -rf /Applications/Lectern.app ~/Applications/Lectern.app ~/Applications/MeetingRecorder.app ~/Applications/VoiceMemoImporter.app
```

`voicememo-import`, `voicememo-sync`, `MeetingRecorder.app`, and `VoiceMemoImporter.app` are leftovers from older installs. The same commands remove them. See [iPhone and iPad](platforms.html).

## What stays

Your recordings and transcripts stay where Set up… put them: `iCloud Drive/Meetings` by default, or `~/Documents/Lectern` without iCloud Drive, or the folder you chose. Word lists in `Vocab/` stay with that folder.

The app's choices stay in `~/Library/Application Support/Lectern/`.

## Models and leftover agents

Downloaded models stay until you remove them in **Settings → Models**, or delete `~/Library/Application Support/FluidAudio/Models/` and the Lectern weights in `~/.cache/huggingface/hub/`.

Older installs may still have `com.$USER.voicememo-import`, `com.$USER.voicememo-sync`, and `VoiceMemoImporter.app`. The commands above unload and delete those as well. See [iPhone and iPad](platforms.html).

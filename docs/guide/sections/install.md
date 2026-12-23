# Install

Download Lectern on an Apple Silicon Mac and finish Set up….

## Requirements

Lectern runs on a Mac with Apple Silicon (M1 or later) and macOS 14 or later. There is no iPhone or iPad app for now; see [iPhone and iPad](platforms.html).

The first launch puts a private Python and ffmpeg in Lectern's own folder. Set up… downloads those tools and the models it needs before it finishes. Homebrew and the system Python stay as they are. You do not need a Hugging Face token.

Set up… recommends a model pair for this Mac's memory. An 8 GB Mac uses Cohere Transcribe 2.0 Nano for both passes. A 16 GB Mac uses Nano for the draft and Cohere Transcribe 2.0 overnight. See [Models](models.html).

## Install

Download [Lectern.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg), open it, and drag **Lectern** into **Applications**. Open that copy. Lectern starts at login. That app is the Dock icon, the menu bar microphone, and the transcriber.

To build from source instead, install Apple's [Xcode Command Line Tools](https://developer.apple.com/xcode/resources/), then:

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

`install.sh` takes no options. It checks for the Command Line Tools, builds the transcriber into the app, and installs **Lectern.app** in `~/Applications`. A second run keeps the settings already saved.

## First launch and Set up…

The first launch plays a short walkthrough: adding a timetable, recording from the menu bar, the draft, sorting into a class, and the overnight pass. Click **Continue**, then **Set it up**.

**Set up Lectern** asks one question per page. Everything else starts at its default. You can change the rest later in **More settings…**.

1. **Where should recordings go?** **iCloud Drive** is the usual choice. Recordings and transcripts go in `iCloud Drive/Meetings`. If iCloud Drive is off, choose **This Mac only** (`Documents/Lectern`) or **Another folder**.
2. **Which model?** The list shows the models by name. The one recommended for this Mac is highlighted. Parakeet, Qwen3-ASR, and the other models are in **Settings → Models**.
3. **Would you like this Mac to wake at 1:30?** This page is skipped when the accurate pass is off. The accurate pass runs overnight, only while this Mac is plugged in. A sleeping Mac doesn't run it. **Wake it at 1:30** asks for your password and replaces any other scheduled wake. **Don't wake this Mac** still runs the pass if you leave this Mac awake and plugged in.
4. **Downloading what Lectern needs.** Python, ffmpeg, the draft model, speaker labels, and, when the accurate pass runs on this Mac, the accurate-pass tools and model. These files stay on this Mac. **Start** waits until they are ready. If a download fails, **Try again** retries it.

Click **Start**. If Lectern has more to say, it shows a short **Done** note.

Lectern is ready to record. Open it from the Dock, or click the microphone in the menu bar and choose **Open Lectern**. **Set up…** stays in the Lectern menu and in **Settings → General**, if you want to change the folder, the models, or the wake later. Every setting is listed in [Settings](settings.html).

By default, audio and transcripts stay on this Mac. Optional extras that send data elsewhere are off until you turn them on. See [Privacy](privacy.html).

## Updates

A released Lectern checks for a newer GitHub release about once an hour and installs it by itself. If a recording is in progress, the relaunch waits until that recording has been saved.

To check now, open **Settings → General → Check for Updates…** (⌘,), or use **Check for Updates…** in the Lectern menu. The prompt shows that version's release notes.

## If install stops

**Python, ffmpeg, or a model did not download.** The app needs the network on first launch. Lectern shows `Lectern's private Python and ffmpeg did not install: see the log.` or `A model did not download: see the log. Lectern tries again at the next launch.` The log is `~/Library/Logs/meeting-transcriber.log`. You can also open it from **File → Open Log**. If the log says `Lectern's private tools are built for Apple Silicon.`, this Mac is not an M1 or later. Otherwise quit Lectern, open it again, and let the download retry.

**A source build stopped.** Read the last lines Terminal printed. If the Command Line Tools are missing, the installer prints `Lectern needs Apple's Command Line Tools (for Swift). Run: xcode-select --install, then this again.` Run that command, finish the dialog, then run `./install.sh` again from the `lectern` folder. If the app was built but not installed, it prints `The app was built but not installed (see above). Run app/build.sh --login when it can be.` A recording in progress also blocks a reinstall, because installing quits Lectern: `A recording is in progress`. Stop and save the recording, then run `./install.sh` again. If `git clone` fails, check the network, and that `git` is available after the Command Line Tools install.

**A message says `Lectern's Python is missing.`** Lectern is still downloading its Python, or the download stopped. You can record meanwhile. The model list, slides, imports and **Run now** for the accurate pass work once the download is done. Lectern does not use the Python that comes with the Mac in its place.

If recording or transcription stops after Lectern is installed, see [Troubleshooting](troubleshooting.html). When Set up… is finished, continue with [First recording](first-recording.html).

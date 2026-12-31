# Install

Download Lectern on your Mac, answer two questions, and record.

## Requirements

Lectern runs on a Mac with Apple Silicon (M1 or later) and macOS 14 or later. **Apple menu → About This Mac** shows the chip and the version of macOS.

If it shows an Intel processor, take [Lectern-Intel.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern-Intel.dmg) instead. That version records by day and transcribes only at night. It has one model, about 0.8 GB with its tools, so the table below is not for it. Read [Lectern on an Intel Mac](intel.html) next to this page.

Lectern itself doesn't run on an iPhone or iPad, but you can [copy recordings from yours](platforms.html#copying-a-file-from-another-device) into its Inbox.

Lectern brings its own Python and ffmpeg and keeps them in its own folder. Homebrew and the system Python stay as they are. You do not need a Hugging Face token.

How much it downloads depends on the model you choose. About 0.6 GB of that comes first, and is all the first transcript needs.

| Which model? | Recommended for | Download |
|---|---|---|
| Cohere Transcribe 2.0 | a Mac with 16 GB of memory or more | about 5.4 GB |
| Cohere Transcribe 2.0 8-bit | a Mac with 8 GB | about 3.7 GB |
| Draft only | when the draft is enough | about 0.6 GB |

The models are described on [Models](models.html). The 8-bit one is the same model with its numbers stored in less space: it needs less memory, and it got as many words right in [Lectern's comparison](accuracy.html#in-8-bits).

## Install

1. Download [Lectern.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg), open it, and drag **Lectern** into **Applications**.
2. Open Lectern from Applications, not from the disk image.
3. The first time, macOS says that Lectern was downloaded from the Internet and asks if you want to open it. Click **Open**.

Lectern is the Dock icon, the menu bar microphone, and the transcriber. It starts at login.

### If macOS won't open it {#macos-will-not-open-it-the-first-time}

Apple has checked Lectern for malware and found none. This is called notarization, and it is why macOS only asks before the first opening. If macOS says instead that it can't open Lectern, or that Apple could not verify it, it is one of these:

- **An old download.** Lectern 0.0.21 and earlier were not notarized, so macOS blocks a copy from one of those disk images the first time. Delete it and download [Lectern.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg) again. If your Lectern already opens, you don't have to do anything: it updates itself.
- **A Mac that opens only apps from the App Store.** In **System Settings → Privacy & Security**, under **Security**, the setting for allowed apps has to include known (or identified) developers. On a Mac from a school or an employer, that may be up to them.

Apple describes these messages on [Safely open apps on your Mac](https://support.apple.com/en-us/102445). A download from this page should not need **Open Anyway**. If macOS says that Lectern is damaged or contains malware, don't open it, and [report it](https://github.com/Julian-Schwabecher/lectern/issues).

### Build from source

To build from source instead, install Apple's [Xcode Command Line Tools](https://developer.apple.com/xcode/resources/). Lectern needs Swift 6.3 or later, which comes with version 26.4 of the tools and needs macOS 26.2; `swift --version` shows yours. Then:

```sh
git clone https://github.com/Julian-Schwabecher/lectern.git
cd lectern
./install.sh
```

`install.sh` takes no options. It checks for the Command Line Tools, builds the transcriber into the app, and installs **Lectern.app** in `~/Applications`. A second run keeps the settings already saved.

A copy you build yourself can't have the [link to your iPhone and iPad](settings.html#iphone-and-ipad): iCloud lets in only an app signed by the developer account that owns the storage. Its switch is disabled.

<span id="first-launch-and-set-up"></span>

## First launch

Lectern asks two questions. Everything else starts at its default, and you can change it later.

1. **Where should recordings go?** Recordings and transcripts go in the same folder. **iCloud Drive** is `iCloud Drive/Meetings`: iCloud keeps a copy too, and it uses your iCloud storage. **This Mac only** is `Documents/Lectern`. **Another folder** can be any folder, on an external disk too. If macOS asks to let Lectern or python3 (it may be shown as python3.12) use the folder, click **Allow**. It can ask for both. python3 writes the transcripts.
2. **Which model?** The one recommended for this Mac is highlighted, and each choice shows the size of its download. **Draft only** makes no overnight version. The overnight version is made only while this Mac is awake and plugged in, so the page also offers to wake it at 1:30 am. That switch is off until you turn it on. If you do, macOS asks for your password when you click **Continue**, and the wake replaces any other scheduled wake.

After the second question the downloads start, and a short walkthrough shows how Lectern works: your timetable, a recording, the draft, the class folders, and the overnight version. Drop a screenshot of your timetable on its first picture, or the `.ics` file from your school, and Lectern knows your classes. You can also do that later on the [Schedule](schedule.html) page.

You don't have to wait for the downloads. You can record at once, and a line under the pictures says how far they are. A recording made before they are done waits in the Inbox and is transcribed as soon as Lectern has what it needs. One made before you answer the first question is transcribed once Lectern knows where recordings go. A file you import before that waits too.

**Skip tour**, or **Open Lectern** on the last picture, opens Lectern's window. To record, click the microphone in the menu bar, or **Record** in that window.

**Not now** on the first question leaves a Lectern that can record and write drafts. It saves in `iCloud Drive/Meetings`, or in `Documents/Lectern` if iCloud Drive is off. Until the questions are answered, or a model is picked in **Settings → Models**, there is no overnight version, and the draft stays. The questions come back at each launch until something is recorded. After that, **Finish setting up Lectern…** in the menu bar opens them.

## Change it later

**Set up…**, in the Lectern menu and in **Settings → General**, has the same two questions, with **Save** at the end. When you choose another folder, what is transcribed already stays where it is. New recordings go in the new folder. Recordings that still wait, and those that failed, move there, and your word lists are copied if that folder has none. If something can't be moved, Lectern's window says how many recordings stayed, and where.

**Help → How Lectern works…** plays the walkthrough again, and so does **Rerun onboarding…** in **Settings → General**. It changes nothing. Every setting is listed in [Settings](settings.html).

By default, audio and transcripts stay on this Mac, or in your own iCloud Drive if you keep them there. Optional extras that send data elsewhere are off until you turn them on. See [Privacy](privacy.html).

## Updates

A released Lectern checks for a newer GitHub release about once an hour and downloads it by itself. It installs the update when you quit Lectern, so the next time you open it you have the new version. If Lectern stays open for about a week, a window offers the update.

To check now, choose **Lectern → Check for Updates…** in the menu bar. The prompt shows that version's release notes, and installs the update at once if you say so. If a recording is in progress, the relaunch waits until that recording has been saved.

## If install stops

**macOS says Lectern can't be opened.** On an Intel Mac, check that you have [the version for Intel](intel.html#which-download). Otherwise download the current version. If that one is blocked too, see [If macOS won't open it](#macos-will-not-open-it-the-first-time).

**A download stops.** Lectern tries again by itself and goes on where it stopped. **Try again** under the walkthrough does it at once. Downloads also stop when Lectern quits, and go on at the next launch. Until they are done, the walkthrough and **Today** say what is missing:

- `Waiting for the network to download what transcripts need.` Lectern has no internet connection, or the server does not answer. A campus network can ask you to sign in with a browser first.
- `Transcripts need … of free space, and this Mac has ….` Free some space. Until then, recordings wait in the Inbox.
- `The overnight model needs … of free space, and this Mac has ….` Free some space, or choose a smaller model in **Set up…**. Recording and drafts work meanwhile.
- `The overnight model waits, because this Mac is on a hotspot or in Low Data Mode.` Lectern saves the biggest download for another network, and until then drafts stay. It comes by itself on another network, or when Low Data Mode is off. **Download now**, under the walkthrough and beside this line on **Today**, fetches it at once. So does choosing another model in **Set up…**, or another accurate model in **Settings → Models**.
- `Lectern could not download …, and tries again by itself. Details are in the log.` The log is `~/Library/Logs/meeting-transcriber.log`, or **File → Open Log**.

**A source build stopped.** Read the last lines Terminal printed. If the Command Line Tools are missing, the installer prints `Lectern needs Apple's Command Line Tools (for Swift). Run: xcode-select --install, then this again.` Run that command, finish the dialog, then run `./install.sh` again from the `lectern` folder. If the app was built but not installed, it prints `The app was built but not installed (see above). Run app/build.sh --login when it can be.` A recording in progress also blocks a reinstall, because installing quits Lectern: `A recording is in progress`. Stop and save the recording, then run `./install.sh` again. If `git clone` fails, check the network, and that `git` is available after the Command Line Tools install.

**A message says `Lectern's Python is missing.`** Lectern is still downloading its Python, or the download stopped. You can record meanwhile. The model list, slides, imports and **Run now** for the accurate pass work once the download is done. Where this Mac makes the accurate version itself, **Run now** also needs the tools of the overnight pass, which Lectern downloads after the draft model. Lectern does not use the Python that comes with the Mac in its place.

If recording or transcription stops after Lectern is installed, see [Troubleshooting](troubleshooting.html).

Next, make your [first recording](first-recording.html).

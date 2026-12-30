# Windows

A test version of Lectern for Windows 10 and 11: what it does, how to install it, and what it leaves out.

> **This is a test version.** It has no release yet and is not on the download page. Keep a second recording of a lecture you can't do without.

## What it is

The same idea as on the Mac, with its own window and the same engine behind it. Lectern sits in the corner of the taskbar, records a lecture with one click, writes a draft within minutes, and files it by class. Recording and transcription happen on your PC.

The Meetings folder has the same layout and files on both, so a Mac and a PC can use one synced folder. Let only one of them transcribe it.

| | Needs |
|---|---|
| Windows | Windows 11, or Windows 10 version 2004 and later |
| Processor | 64-bit, Intel or AMD |
| Disk | about 1 GB for Lectern, about 0.6 GB for the draft's model |
| Accurate pass | on any PC: 3 GB of free memory and 2.4 GB of disk. On an NVIDIA graphics card with 4 GB of memory, better 8 GB: about 10 GB of disk |

An hour of lecture takes a processor with four free cores about 3 minutes for the draft and about 12 minutes for the accurate pass, which runs at night. Older laptops take longer. On the [17 lectures of the accuracy test](accuracy.html) the draft got 12.2% of the words wrong and the accurate pass on the processor 9.3%, about as many as on the Mac. An NVIDIA card makes the accurate pass quicker, not more exact. See [How transcription works](pipeline.html).

## Install

There is no download for everyone yet. Until there is, [build the installer](https://github.com/Julian-Schwabecher/lectern/tree/main/windows#build-the-installer) from the source, or take it from a run of the [Windows tests](https://github.com/Julian-Schwabecher/lectern/actions/workflows/windows-tests.yml), which needs a GitHub account.

1. Open `Lectern-Setup`. It asks for no administrator password and installs for your account only.
2. Windows warns you, because the installer is not signed. The next part says what to do.
3. Lectern opens, asks where recordings go, and downloads the model.

To update, run the newer installer. It closes Lectern first. If a recording is running, it asks, and saves the recording before it goes on.

### Windows warns about the installer

Lectern has no code-signing certificate, so Windows can't tell who made it. What you see depends on the PC:

- **"Windows protected your PC"** is SmartScreen. Click **More info**, then **Run anyway**. It can come back with each new version, because Windows judges every unsigned file by itself. Your browser may also want you to confirm that it should keep the file.
- **A message from Smart App Control** is stricter. That part of Windows 11 is on by itself on many newer PCs. It stops unsigned programs it doesn't know, and [Microsoft offers no exception for a single app](https://support.microsoft.com/en-us/windows/smart-app-control-frequently-asked-questions-285ea03d-fa88-4d56-882e-6698afdb7003). This version of Lectern does not run there. Turning Smart App Control off would help, but it protects the whole PC, and some PCs need a reset to turn it on again. We don't advise it for the sake of a test version.
- **A PC from a school or employer** may refuse unsigned programs altogether. Only its administrators can change that.

Click **Run anyway** only on an installer from this project's own GitHub pages.

## What this version leaves out

These are on the Mac and not on Windows:

- Canvas and Google Calendar.
- Reading a timetable from a picture or a PDF. Lectern takes an `.ics` file, or you type the class times in.
- Changing the menu bar, choosing an app icon, and icons for classes.
- The tour and the demo.
- Taking key clicks out of a recording.
- Updating itself. Lectern for Windows does not look for new versions.

Some more may be missing in a given build. The [list of what is done](https://github.com/Julian-Schwabecher/lectern/tree/main/windows) is kept with the source.

## Where things are

| Folder | What is in it |
|---|---|
| `Documents\Lectern` | recordings, transcripts and word lists, unless you chose another folder |
| `%LOCALAPPDATA%\Lectern` | settings, models, the log, Lectern's own Python and ffmpeg, and a recording that was never saved |
| `%LOCALAPPDATA%\Programs\Lectern` | the app |

Paste a path into the address bar of File Explorer to open it. Lectern leaves any Python you have alone.

## The speech models

Lectern downloads its models from Hugging Face. **Settings → About → Speech models** opens the credits, which are also in `licences\README.txt` beside the app.

- **Cohere Transcribe 2.0 and 2.0 Nano** by [Cohere and Cohere Labs](https://huggingface.co/CohereLabs), Apache 2.0. Without an NVIDIA card: converted to GGUF with 8-bit weights by handy-computer.
- **Parakeet Ultra** by [Moondream](https://huggingface.co/moondream/parakeet-ultra), made from [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) by NVIDIA, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Changed: converted to ONNX with 8-bit weights by the sherpa-onnx project.
- **Parakeet TDT 0.6B v2** by [NVIDIA](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Changed: converted to GGUF with 8-bit weights by handy-computer.
- **WeSpeaker ResNet34-LM**, trained on VoxCeleb, by the [WeSpeaker project](https://github.com/wenet-e2e/wespeaker), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Changed: converted to ONNX.
- **pyannote segmentation 3.0** by [pyannote](https://huggingface.co/pyannote/segmentation-3.0), MIT.

## Uninstall

Open **Settings → Apps → Installed apps**, find Lectern, and choose **Uninstall**. That removes the app, its Python and ffmpeg, the accurate pass's tools and its scheduled tasks. It asks whether the speech models and the settings should go too.

Recordings, transcripts and word lists stay where they are. A recording that was never saved stays too, in `%LOCALAPPDATA%\Lectern\Recording`. Models of the accurate pass may remain in `%USERPROFILE%\.cache\huggingface`, which other programs use as well.

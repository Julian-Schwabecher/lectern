# Lectern for Windows

A native app for Windows 10 (2004 and later) and 11 on x64, with the same Python engine as the Mac app. It is a test version:
[its releases](https://github.com/Julian-Schwabecher/lectern/releases?q=windows-v) are pre-releases, and the notes of each say what is missing and what nobody has tried on a real PC. The
guide is about the Mac app and has no page about this one yet. [CONTRIBUTING.md](../CONTRIBUTING.md) has the rules for code that both use, and
[RELEASING.md](RELEASING.md) the steps of a release.
[PARITY.md](PARITY.md) lists what this app and the Mac's can do, and what each lacks.

## What is where

| Folder | What it is |
|---|---|
| `app/Lectern.Core` | what needs no Windows: files, library, search, timetable, settings. `Contracts.cs` is what the window may ask of it |
| `app/Lectern.Windows` | sound, power, Task Scheduler, notifications, shortcuts |
| `app/Lectern.App` | `Lectern.exe`: the window (WPF), the tray icon, and the switches below |
| `app/Lectern.Tests` | tests of the core. They run on Linux too |
| `app/Lectern.Windows.Tests` | tests of `Lectern.Windows`, only on Windows |
| `engine/` | what the engine needs only on Windows. The engine itself is in `engine/` in the root of the repository |
| `setup/` | the installer, the accurate pass's tools, and the tests of both |

## The files of a recording

A recording is a `.wav` in `%LOCALAPPDATA%\Lectern\Recording`, with its ticket beside it. While the PC is plugged in, ffmpeg makes the
`.m4a` there at the same time (`<name>.early.m4a`, in `EarlyM4a.cs`), at the lowest priority and behind what is on the disk. So Stop & save
has only a few seconds of sound left to do. On battery it rests, and goes on when the PC is plugged in again.

The `.wav` is the recording until the `.m4a` is whole. If ffmpeg fails or hangs, the sound quality changes, or the disk has little
room, the early file is thrown away and Stop makes the `.m4a` from the `.wav`. After a crash the next start does that too. Both ways
give the same bytes: one list of ffmpeg's arguments serves both, and `EarlyM4aTests` compares them.

## Build the installer

On Windows, with the [.NET 10 SDK](https://dotnet.microsoft.com/download) and Python 3.11 or later:

```sh
python windows/setup/build.py
```

The result is `windows/setup/out/Lectern-Setup-<version>.exe`. The version is in `app/Directory.Build.props`. The first build downloads
about 170 MB into `windows/setup/cache`; every download is pinned by its SHA-256 at the top of `build.py`. Inno Setup is put into
that folder too and nowhere else.

`build.py` gathers four things:

- **The app**, published with its own .NET.
- **The engine**: `transcribe_meetings.py`, `models.py`, `accurate_worker.py` and every module of ours they import. A new module comes
  along by itself.
- **The runtime**: CPython 3.12 with sherpa-onnx, transcribe.cpp, numpy and pypdf in it, Microsoft's C++ runtime, and an LGPL build of ffmpeg.
  The build stops if a program in it needs a DLL that a new Windows does not have. GitHub's machines have many of those and would not
  notice.
- **The licences** of all of it.

### Why Inno Setup

It installs for one user without admin rights, runs silently for tests, and lets the script decide what an update may touch. Velopack,
the other candidate, keeps an app in `%LOCALAPPDATA%\<name>` and removes that whole folder on uninstall. For Lectern that is the folder
with the settings, the models and recordings that were never saved. It is worth another look when Lectern updates itself.

### What it promises

- **No recording is lost.** Before anything changes, Setup runs `Lectern.exe --quit`. If a recording is running, it asks, and then runs
  `--quit --save`. If Lectern doesn't end, Setup stops and changes nothing. It never kills it. Without anyone to ask (`/VERYSILENT`) it saves.
- **The runtime is never half replaced.** Python and ffmpeg are in `%LOCALAPPDATA%\Lectern\runtime`, not beside the app. A new one is
  unpacked as `runtime.new` and renamed at the end; the next Setup repairs an update that lost power in between. An update with the
  same runtime (`runtime\version.txt`) leaves it alone. The accurate pass's `venv` needs that path to stay the same.
- **Scheduled tasks rest** during an update and are as they were afterwards.
- **Uninstalling removes programs.** The task folder `\Lectern`, start at sign-in, the runtime and `venv` go. Models and settings
  go only after a yes (`/everything=yes` for a script). Everything else in `%LOCALAPPDATA%\Lectern` stays, and so does Meetings.

Setup's exit codes are Inno Setup's: 0 done, 7 Lectern did not close. 20 means that the app is new but the runtime could not be
replaced, which a second run mends.

### The accurate pass

On the processor (`cohere2-cpu`) it needs only its model: transcribe.cpp is in the installer. On an NVIDIA card
its tools are torch and what the model needs, a download of 2 GB and 3.5 GB on the disk, so they are not in the installer.
`runtime\python\python.exe engine\install_accurate.py` makes `%LOCALAPPDATA%\Lectern\venv` from `engine\accurate-cuda.txt`. It can be stopped at any
time and goes on in the middle of a file. Its exit codes and progress lines are at the top of `setup/install_accurate.py`.

### Credits

`setup/build.py` writes `licences\README.txt` with the credits of every speech model (`MODEL_CREDITS`). CC BY 4.0 asks for them, so a model that is
added to `models.json` needs its line there. Settings → About opens the file.

## Tests

A change that can reach this app, in `windows/`, the engine or `models.json`, runs
[windows-tests.yml](../.github/workflows/windows-tests.yml) on GitHub's Windows machines, also in a pull request from a fork:

| Job | What it does |
|---|---|
| App | builds everything, `Lectern.Tests`, `Lectern.exe --selftest`, `app/tests-of-the-exe.ps1` |
| Window | `Lectern.exe --uitest`: every page as a picture, on six machines: light, dark and high contrast, in two parts each (artifacts `window-pictures-<look>-<part>`) |
| Sound | `Lectern.Windows.Tests`, with a sound card made of software, and the reader's player with a real file |
| Engine | `engine/test.py` with the installer's own Python and ffmpeg, and `setup/test_accurate.py` |
| Installer | builds it (artifact `Lectern-Setup`), then `setup/test_install.py` twice (artifact `setup-logs`) |

**Windows tests result** sums them up, and always answers.

`test_install.py` first puts a stand-in in the place of `Lectern.exe` and checks the promises above: an update during a recording, a Lectern
that won't close, a power cut, uninstalling. Then it installs the real app, updates it while it records, puts a spoken clip into the Inbox,
waits for the transcript, uninstalls, and looks for processes, tasks and lost files. The clip is made on the spot by Windows' own voice.

A part that a branch doesn't have yet is skipped with a notice (`setup/parts.sh`).

What no machine of GitHub's can show: a real microphone, sleep and a shut lid, an NVIDIA card, SmartScreen, and a PC without developer tools.

**On Linux**, `windows/setup/wine.sh` makes the installer and runs `test_install.py` under Wine in Docker, with the stand-in and with the real
app, engine and models. It takes a minute or two and finds mistakes early. It has no Task Scheduler and no sound card, and Lectern can't be closed
there while it records, so it is not proof.

## Signing

The installer is not signed. SmartScreen warns about it, and Smart App Control blocks it with no way around for one app. Unsigned, each new
version starts without a reputation. A certificate lets reputation build up across versions, over weeks; no kind of certificate skips that,
EV included ([Microsoft](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/smartscreen-reputation)). Checked in December 2026:

| Way | Price | Publisher shown | Notes |
|---|---|---|---|
| [Azure Artifact Signing](https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart) | from $9.99 a month | the person's name | individuals in the US and Canada only; needs a paid Azure subscription and an identity check; signs from GitHub Actions |
| [SignPath Foundation](https://signpath.org/terms.html) | free | SignPath Foundation | for open source; an application they may refuse, a manual yes for each release, and a line on the website |
| [Certum Open Source](https://shop.certum.eu/code-signing.html) | €49 in the cloud, €69 as a set | a person, as open source developer | a certificate lasts 460 days at most |

Whichever it is, `Lectern.exe`, our DLLs, Setup **and** the uninstaller need the signature, and Smart App Control also looks at the DLLs and `.pyd`
files of Python, sherpa-onnx and ffmpeg. Inno Setup signs its own parts through the `SignTool` line of `[Setup]`.

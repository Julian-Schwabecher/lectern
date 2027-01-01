# Contributing to Lectern

This repository has two apps: Lectern for the Mac, and [Lectern for Windows](windows/README.md), which is a test version. They share the engine, the Python files in `engine/` that transcribe.

One student maintains Lectern beside their courses. Small, clear reports and small pull requests are the easiest to take.

**Never post a recording, transcript or slides of a class**, here or in a pull request. Other people's voices and course material are in them, and everything here is public.

## You don't have to write code

- **Something doesn't work:** fill in the problem form [for the Mac](https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem.yml) or [for Windows](https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem-windows.yml).
- **Lectern read your timetable wrong:** fill in [the timetable form](https://github.com/Julian-Schwabecher/lectern/issues/new?template=timetable.yml). Every school's looks different, and the text of yours can become a test.
- **You miss something:** say what you want to get done in [the idea form](https://github.com/Julian-Schwabecher/lectern/issues/new?template=idea.yml).
- **The guide is wrong or unclear:** the problem form is fine for that too. The guide is about the Mac app.

For a security problem, see [SECURITY.md](SECURITY.md).

## Code that is wanted

- Issues with the label [good first issue](https://github.com/Julian-Schwabecher/lectern/labels/good%20first%20issue) or [help wanted](https://github.com/Julian-Schwabecher/lectern/labels/help%20wanted), when there are any.
- Bugs that a test has found and nobody has fixed: `python3 app/testbed/run.py --known` lists them, also without a Mac or a build.
- Better accessibility, and fixes to the guide.

A fix for a clear bug needs no question first. For a new feature, or a change to how something looks or works, open an issue before you write it, so your work isn't wasted.

## Build and test

### On a Mac

- **To build**, you need Swift 6.3 or later. It comes with version 26.4 of the Command Line Tools (`xcode-select --install`), which needs macOS 26.2. `swift --version` shows yours.
- **To run the tests**, you need a Mac with Apple Silicon, macOS 15 or later, the Command Line Tools and `brew install ffmpeg`. They test the app you built.

Lectern itself runs on macOS 14.

```sh
app/build.sh --build-only              # builds app/build/Lectern.app and installs nothing
app/testbed.sh --list                  # every suite and case
app/testbed.sh --build parser          # builds if the code is newer, then runs one suite
app/testbed.sh --build 'windows-menu*' # or the cases with these names
```

`LECTERN_ARCH=x86_64 app/build.sh --build-only` builds the version for Intel Macs, in `app/build/intel`, also on Apple Silicon. On an Intel Mac that is what you get without it. The tests are for Apple Silicon; **Intel build** on GitHub runs a part of them on an Intel Mac.

The first build downloads Sparkle. The tests use stand-ins for the speech models and run apart from your own Lectern and its files. The [test bed's README](app/testbed/README.md) says what each suite covers and how to add a case.

`./install.sh` is different: it replaces the Lectern in `~/Applications` and starts it at login.

### On Windows

You need the [.NET 10 SDK](https://dotnet.microsoft.com/download), PowerShell 7 for the third test, and Python 3.11 or later for the installer.

```powershell
dotnet build windows/app/Lectern.slnx -c Release
dotnet test windows/app/Lectern.Tests            # the core: files, library, timetable, settings
dotnet test windows/app/Lectern.Windows.Tests    # Task Scheduler, power, notifications
pwsh -ExecutionPolicy Bypass -File windows/app/tests-of-the-exe.ps1   # the built Lectern.exe, in a folder of its own
python windows/setup/build.py                    # the installer, in windows/setup/out
```

`windows/setup/test_install.py` installs and removes Lectern on the PC it runs on, so leave it to GitHub or a test machine. [windows/README.md](windows/README.md) says what is where and what each test covers.

### On any computer

The first two lines for Windows work on Linux too. These work anywhere:

```sh
python3 engine/naming.py --selftest           # math_latex.py has one too
python3 tools/build_docs.py && python3 tools/check_docs.py   # after a change in docs/guide
```

On Linux, the test bed runs the engine's cases that need neither the app nor macOS. It needs `ffmpeg` and `zsh`, and runs only where there is no internet:

```sh
unshare -rn sh -c 'ip link set lo up; exec setpriv --bounding-set=-all python3 app/testbed/run.py --linux'
```

The guide's text is in `docs/guide/sections`. [Its README](docs/guide/README.md) says what else to change with it.

### Tests on GitHub

A pull request that is ready for review gets the **Mac tests** and the **Windows tests**, also from a fork, and so does every push to it. Only what the change can reach is run: a change in `windows/` starts no Mac, and one to only this page starts neither. A draft, or one that conflicts with `main`, gets none. On a pull request to `main`, **Mac tests result** and **Windows tests result** always answer, and both have to be green. One that was pointed at `main` later gets them at its next push. For a pull request from a fork, the maintainer may have to allow the run first.

To see the result before you open a pull request, run them in your fork:

1. Open the **Actions** tab of your fork and turn workflows on.
2. Push your branch, choose **Mac tests** or **Windows tests** and **Run workflow**, and pick the branch. Or from the command line: `git push -f origin HEAD:refs/heads/mac-tests/try`, or `windows-tests/try`.

The Mac tests take about half an hour. Without a Mac or a PC with Windows, this is how you test a change to that app.

## Code that both apps use

| What | Used by |
|---|---|
| The `*.py` files in `engine/`, and `models.json` there | both. Only `account_shelf.py` and `quick_start.py` are the Mac's alone |
| `docs/FORMAT.md` and `docs/schema` | both, and other people's tools |
| `app/`, and the `*.sh` files in the root | the Mac. The timetables in `app/testdata/parser-db` and the cases in `app/testdata/shared` are read by the tests of both |
| `windows/` | Windows |

A change to something both use needs the Mac tests **and** the Windows tests green, even if you only have one of the two.

- **What the systems do differently goes into `osdep.py`:** a function with one name that does the right thing on each, such as `osdep.replace()` or `osdep.keep_awake()`. On the Mac it has to do what the engine did before. Where there is only a line to choose, the engine asks `osdep.WINDOWS`. Rename, delete and lock files through `osdep`: on Windows, a virus scanner or OneDrive can hold them.
- **The app calls the engine by a contract.** [windows/engine/README.md](windows/engine/README.md) has the commands, what they print and the files they leave. If you change one of these, change that page and the callers in `app/*.swift` and `windows/app` with it.
- **A new module** has to import on Python 3.9, which macOS brings. For the Mac, add it to the list in `app/build.sh` and to `pipeline-python39` in `app/testbed/suites/pipeline.py`. The Windows installer takes along what the engine imports by itself.
- **A new Python package** has to be there on each side: `install-runtime.sh` or `accurate-tools.txt` for the Mac, `PINS` in `windows/setup/build.py` or `windows/engine/accurate-cuda.txt` for Windows, pinned like the others there.
- **A new model** goes into `engine/models.json`. The lists at the top are for Apple Silicon. `windows` has its own, as `intel` has for drafts, so a model at the top doesn't show up on Windows. Every download names one commit, in `revisions` or in `models.py`, where `ONNX_FILES` and `HUB_FILES` also have the size and SHA-256 of each file that Windows fetches. `python3 engine/models.py check` looks for that, for the system it runs on. A model for Windows also needs its credit in `MODEL_CREDITS` in `windows/setup/build.py`, one for the Mac in the README and the guide's Models page.
- **Saved files are a contract too.** A Meetings folder can be synced between a Mac and a PC. [docs/FORMAT.md](docs/FORMAT.md) says which fields of a transcript can be relied on and when `schema_version` goes up. A new field goes into that page, the schema and the guide. The word lists and the files beside a recording, such as `.slot.json` and `.marks.json`, are also read by both apps, so change their format in both. The names in `.marks.json`, `.slot.json`, `.capture.json` and `.origin.json` come from `docs/schema/recording-files-v1.schema.json`: change them there and run `python3 tools/shared_names.py`. Don't edit the files it makes.
- **A rule that is written in Swift and in C#** gets its test case in [app/testdata/shared](app/testdata/shared/README.md), which the tests of both apps run. If the apps differ, the case says so under `known`.

## New features: the Mac first, then Windows

A feature that both apps will have is built on the Mac first and ported to Windows once it has settled. So it isn't built twice while it still changes. [windows/PARITY.md](windows/PARITY.md) lists what each app has.

**Settled** means that it is out in a release for the Mac, that the faults people found in it are fixed, and that no change to how it works is planned.

**A port starts from what the Mac app does**, not from its Swift code:

- what it does, also when something goes wrong: no internet, a full disk, a file that is damaged or in use
- the files it saves, and the engine commands it calls
- its test cases, with the same input and the same expected result. Where both can read one file, as in `app/testdata/parser-db`, use that file
- a picture of it on the Mac. The Windows app shows the same things, in the way Windows does them

**Some things don't wait.** These go to both apps at once, in one pull request or in two that are merged together:

- a change to the engine that an app would notice. The Windows window for a new engine feature can come later
- a change to a saved file. An app that doesn't have the feature yet still has to open the file, and must not lose what it doesn't know
- a fix for a security problem or for lost data, if the other app has the fault too. If you can fix lost data in only one app, send that and say so in the pull request. Report a security problem in private first, as [SECURITY.md](SECURITY.md) says

**Some things are never ported**, because only one system has them: the installer, Task Scheduler and NVIDIA cards on Windows; Sparkle, the version for Intel Macs and the models for Apple Silicon on the Mac.

**You only have Windows?** Fixes for Windows and things that only Windows needs don't wait for the Mac. Send them as they are. You can also port a settled feature without a Mac. For a new feature that both apps could have, open an issue first, as for any other.

A pull request that adds, ports or removes a feature also changes its row in `windows/PARITY.md`.

## A good pull request

- It does one thing, and says what was wrong and what happens now.
- It has a test that fails without the change, or says why there is none.
- It says what you ran, and what you couldn't try.
- If it changes code that both apps use, it says what that means for the other one.
- A change you can see has a picture, with no real names or classes in it.
- Test data is made up: names, rooms and what is said.
- If the change makes the guide wrong, it fixes the guide too.

You may use AI tools. Read and test what they wrote before you send it, and be ready to explain it.

## What won't be taken

- Anything that sends audio, transcripts or usage data off the computer unless the user turns it on.
- An account, or a service that Lectern can't work without.
- A rewrite, a new framework, or reformatted files without another reason.

Your contribution is published under the [MIT license](LICENSE), like the rest of Lectern.

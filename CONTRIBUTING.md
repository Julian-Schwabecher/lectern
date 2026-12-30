# Contributing to Lectern

One student maintains Lectern beside their courses. Small, clear reports and small pull requests are the easiest to take.

**Never post a recording, transcript or slides of a class**, here or in a pull request. Other people's voices and course material are in them, and everything here is public.

## You don't have to write code

- **Something doesn't work:** fill in [the problem form](https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem.yml).
- **Lectern read your timetable wrong:** fill in [the timetable form](https://github.com/Julian-Schwabecher/lectern/issues/new?template=timetable.yml). Every school's looks different, and the text of yours can become a test.
- **You miss something:** say what you want to get done in [the idea form](https://github.com/Julian-Schwabecher/lectern/issues/new?template=idea.yml).
- **The guide is wrong or unclear:** the problem form is fine for that too.

For a security problem, see [SECURITY.md](SECURITY.md).

## Code that is wanted

- Issues with the label [good first issue](https://github.com/Julian-Schwabecher/lectern/labels/good%20first%20issue) or [help wanted](https://github.com/Julian-Schwabecher/lectern/labels/help%20wanted), when there are any.
- Bugs that a test has found and nobody has fixed: `app/testbed.sh --known` lists them, also without a build.
- Better accessibility, and fixes to the guide.

A fix for a clear bug needs no question first. For a new feature, or a change to how something looks or works, open an issue before you write it, so your work isn't wasted.

## Build and test

You need a Mac with Apple Silicon, macOS 15 or later, current Command Line Tools (`xcode-select --install`), and `brew install ffmpeg poppler`. Lectern itself runs on macOS 14, but its tests don't.

```sh
app/build.sh --build-only              # builds app/build/Lectern.app and installs nothing
app/testbed.sh --list                  # every suite and case
app/testbed.sh --build parser          # builds if the code is newer, then runs one suite
app/testbed.sh --build 'windows-menu*' # or the cases with these names
```

`LECTERN_ARCH=x86_64 app/build.sh --build-only` builds the version for Intel Macs, in `app/build/intel`, also on Apple Silicon. On an Intel Mac that is what you get without it, but the compiler has to be Swift 6.3 or later, which doesn't come with the tools for macOS 15. The tests are for Apple Silicon; **Intel build** on GitHub runs a part of them on an Intel Mac.

The first build downloads Sparkle. The tests use stand-ins for the speech models and run apart from your own Lectern and its files. The [test bed's README](app/testbed/README.md) says what each suite covers and how to add a case.

`./install.sh` is different: it replaces the Lectern in `~/Applications` and starts it at login.

Some changes need no Mac:

```sh
python3 naming.py --selftest           # math_latex.py and import_transfer.py have one too
python3 tools/build_docs.py && python3 tools/check_docs.py   # after a change in docs/guide
```

The guide's text is in `docs/guide/sections`. [Its README](docs/guide/README.md) says what else to change with it.

### Tests on GitHub

A pull request that is ready for review gets the **Mac tests** on GitHub's Macs, and so does every push to it. A draft, or one that conflicts with `main`, gets none. One that changes nothing the tests read, such as only this page, is passed without a Mac. For a pull request from a fork, the maintainer may have to allow the run first.

To see the result before you open a pull request, run them in your fork:

1. Open the **Actions** tab of your fork and turn workflows on.
2. Push your branch, choose **Mac tests** and **Run workflow**, and pick the branch. Or from the command line: `git push -f origin HEAD:refs/heads/mac-tests/try`.

A run takes about half an hour. Without a Mac, this is how you test a change to the app.

## A good pull request

- It does one thing, and says what was wrong and what happens now.
- It has a test that fails without the change, or says why there is none.
- It says what you ran, and what you couldn't try.
- A change you can see has a picture, with no real names or classes in it.
- Test data is made up: names, rooms and what is said.
- If the change makes the guide wrong, it fixes the guide too.

You may use AI tools. Read and test what they wrote before you send it, and be ready to explain it.

## What won't be taken

- Anything that sends audio, transcripts or usage data off the Mac unless the user turns it on.
- An account, or a service that Lectern can't work without.
- A rewrite, a new framework, or reformatted files without another reason.

Your contribution is published under the [MIT license](LICENSE), like the rest of Lectern.

# Release Lectern for Windows

`windows/release.py` does it, on Linux, with `git`, `gh` (signed in) and `openssl`. It takes the installer that GitHub built from a
commit on `main` whose Windows tests passed, signs it and publishes it. Nothing is built on your computer.

## Once: the key

```sh
windows/release.py --make-key
```

It signs every update, and the app installs nothing without that signature. It is not the Mac's Sparkle key. The command writes it to
`~/.config/lectern/windows-update-key.pem`, readable only by you, and prints its public half. That half goes into the app, in one
piece on one line; `release.py` refuses a version that doesn't hold it. `--public-key` prints it again. `LECTERN_WINDOWS_KEY` names
another file.

- **Back it up** before the first release: a copy of the file in your password manager, and one on a drive that is not plugged in. To
  put it back, copy it to the same place, run `chmod 600` on it, and compare `--public-key` with the one in the app.
- **If it is lost**, no Lectern out there can update itself any more. Make a new one, release a version with its public half, and ask
  people to download that by hand.
- **If someone else has it**, they still need this repository to reach anyone. Do the same as for a lost key, at once.

## Each release

1. On a branch: set the version in `windows/app/Directory.Build.props`, and write `windows/releases/<version>.md`. Its first line is
   `# Lectern for Windows <version>`. The app shows these notes, and GitHub does. They are not in `docs/releases`, which is the Mac's.
2. Merge it into `main` and wait for the Windows tests there. They build the installer, and GitHub keeps it for 14 days.
3. `windows/release.py 0.1.1` checks everything and prints the commands. Nothing on GitHub changes. Try the installer it downloaded.
4. `windows/release.py 0.1.1 --publish` makes a draft, uploads the installer, compares GitHub's checksum with the signed one, makes the
   release public, and only then publishes the feed. `--prerelease` marks GitHub's page as a pre-release; the feed offers it all the same.
5. A few minutes later, <https://julian-schwabecher.github.io/lectern/windows-update.json> has the new version.

It takes the newest Windows tests on `main` that built an installer. A push that can't matter to Windows builds none. If `main` has moved on, `--commit <sha>` takes those of an older commit.

**If it stops**, run the same command again. It goes on from where it was, and does nothing if the version is out. Until the last push,
no Lectern is offered anything. **If a version is bad**, release a higher one: a published file is never replaced.

## What keeps the two apps apart

- **"Latest" is the Mac's.** GitHub has one such label for all releases, and gives it to a new full release by itself. So
  every command by hand needs `--latest=false` too, for example `gh release edit windows-v0.1.0 --prerelease=false --latest=false`. If
  one is forgotten, the workflow `Releases` fails and says how to repair it. Each release for the Mac also lets the links on the
  website, in the guide and in the README name its version (`tools/build_releases.py`), so that they don't depend on the label. Until
  the first one that does, and for older links elsewhere, a wrong "latest" is a broken download.
- **The website is shared.** People see the branch `website`, not `main`. `release.py` adds only the feed to it and merges that into
  `main`, so a release for Windows publishes no page of the Mac's. A release for the Mac pushes all of `main` to `website`. So:
  **`docs/` on `main` says nothing about a Windows version that is not out. Such text waits on a branch until it is.**
- **Text for Windows that can't wait for the Mac's next release** goes on a branch made from `website`: push it to `website`, then merge
  `website` into `main`. Never push `main` to `website` for it.
- **`website` never has a commit that `main` lacks.** Otherwise the next Mac release can't be pushed. `release.py` checks it.
- **Whoever releases can push to `main` and `website` directly.** If `main` has a rule with required checks, they have to be on its
  bypass list. The commit with the feed is new, so it has no checks, and GitHub would refuse it after the installer is public.
- **`docs/windows-update.json` is written only by `release.py`**, never by hand and never before the release is public.

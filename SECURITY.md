# Security

## Report a problem in private

[Report a vulnerability](https://github.com/Julian-Schwabecher/lectern/security/advisories/new) on GitHub. You need a GitHub account. Only you and the maintainer can read the report.

Please don't describe the problem in a public issue. If that page doesn't open for you, fill in the problem form [for the Mac](https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem.yml) or [for Windows](https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem-windows.yml) and write only that you have a security report, with no details.

Say what someone could do, how to repeat it, and which version of Lectern and of macOS or Windows you used. Use made-up data. Don't send a recording or transcript of a class, or a real key.

Lectern is one student's project. There is no bounty and no promised response time.

## What counts

For example:

- Another person or program gets at recordings, transcripts, or the keys and tokens saved in Lectern.
- Something leaves the Mac or PC that the [privacy page](https://lecternrecord.app/guide/privacy.html) doesn't list, or before the user turned it on.
- A file that Lectern reads, such as a timetable, a transcript from another app or a set of slides, makes it run code or change files it shouldn't.
- An update or a model download can be swapped for something else.

These are known and are not reports:

- Recordings and transcripts are plain files. Anyone who can use your account on the Mac or PC can read them.
- The installer for Windows isn't signed, so Windows can't tell who made it. Its release notes have its SHA-256.

Anything else that goes wrong belongs in the problem form [for the Mac](https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem.yml) or [for Windows](https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem-windows.yml).

## Versions

Only the newest version of each app gets fixes. Older ones get none.

- **Mac:** the [latest release](https://github.com/Julian-Schwabecher/lectern/releases/latest).
- **Windows:** the newest [test version](https://github.com/Julian-Schwabecher/lectern/releases?q=windows-v). GitHub's "Latest" is always the Mac's. 0.1.0 doesn't update itself, so look there for a new one and install it over the old one.

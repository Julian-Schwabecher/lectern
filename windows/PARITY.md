# What the Mac app and the Windows app can do

The features a user would name, in both apps, as the code on `main` has them. Change this list in the pull request that adds or removes one, and with each release.

- **yes**, **partly**, **no**; **not planned** only where the repository says so; **doesn't apply** where the system has no such thing.
- **†** it is on `main`, but not, or not all of it, in the newest release. Those are v0.0.22 for the Mac and windows-v0.1.0, a pre-release. A release takes its † away.
- The code was read for this, not tried. [The notes of 0.1.0](https://github.com/Julian-Schwabecher/lectern/releases/tag/windows-v0.1.0) say what nobody has tried on a real PC.

| Feature | Mac | Windows | Note |
|---|---|---|---|
| **Recording** | | | |
| Record the microphone, or the sound of one app | yes | yes | |
| Pick the microphone that hears the room by itself | yes | yes | |
| Go on with another microphone when one is unplugged | no | yes | The Mac saves, and offers to record the rest: `microphoneStopped` in `app/main.swift` |
| Save at sleep, sign-out or a crash, and offer the rest of the class | yes | yes | |
| Warn about silence and a full disk | yes | yes | |
| Make the `.m4a` while it records, so that Stop & save is short | partly | yes † | Windows: only while the PC is plugged in. The Mac: system audio; a microphone's `.caf` is converted at Stop |
| Warn about Voice Isolation | yes | doesn't apply | A microphone mode of macOS |
| Marks, and one-off recordings | yes | yes | |
| Add slides while it records | yes | yes † | |
| Shortcut to record from anywhere | yes | yes | |
| Record from the menu bar or the notification area | yes | yes | Windows also has a small window there |
| Choose the icon and the commands of that menu | yes | yes † | |
| Input volume and sound quality | yes | yes † | |
| Soften my typing | yes | yes † | |
| Record from a terminal | partly | yes † | `record-meeting` is only in the source, not in the Mac app |
| **Live draft and transcription** | | | |
| Words while it records, and a draft soon after | yes | yes | On an Intel Mac there is one transcript, at night |
| Accurate pass at night, and the wake at 1:30 | yes | yes | |
| Choose the night hours in Settings | no | yes | The Mac has only 1:00 to 7:00, or never: `NIGHT_START` in `app/onboarding.swift` |
| Draft only when plugged in, or only at night | yes | yes † | 0.1.0 has only the first |
| Accurate pass on another machine | yes | yes † | Windows can also test the connection |
| Cloud clients | yes | yes † | |
| Models page: recommended pair, sizes, remove downloads | yes | yes † | 0.1.0 has two lists in Settings |
| A language for each class | yes | yes † | |
| Accurate pass in a language Cohere doesn't know, such as Russian | yes | no | No Qwen3-ASR under `windows` in `models.json` |
| Word list terms as hints for a Parakeet draft | yes | no | `onnx_engine()` in `transcribe_meetings.py`. An Intel Mac has none either |
| Choose the model for speaker labels | yes | no | Left out on purpose in `AdvancedSettings.cs` |
| Names for lectures from a small model on the computer | yes | yes † | On Windows only after a click on Download |
| Activity: what runs, waits or failed, and Try again | yes | yes | |
| Say so when recordings get stuck | yes | yes † | |
| **Library and reader** | | | |
| Lectures by class, and search in what was said | yes | yes | |
| Play from a word, timeline, speed, chapters, find in the text | yes | yes | |
| Spoken maths as notation, and study notes in a tab | yes | yes | |
| Correct a paragraph, name a speaker | yes | yes † | |
| Offer a corrected word to the word list | yes | yes † | |
| Add slides to a finished lecture | yes | yes † | |
| Share, or drag the file out of the list | yes | yes † | |
| Hand over a class's lectures in one file | yes | yes † | |
| Rename a lecture, move it to a class, delete it | no | yes | On the Mac only in Finder: `menuNeedsUpdate` in `app/library.swift` |
| **Schedule and calendars** | | | |
| Timetable from an `.ics` file | yes | yes | |
| Timetable from a picture, a PDF, a table or pasted text | yes | yes † | |
| Type class times by hand | partly | yes | On the Mac as text to paste, or as a correction of an uploaded timetable: `hasUpload()` in `app/window.swift` |
| Class times from the computer's own calendar | yes | no | The Mac reads its Calendar app. Windows has only the next row |
| Google Calendar, with a Google client of your own | yes | yes † | |
| Ask to record when a class has started | yes | yes | The choice of when is † on Windows |
| Classes without a recording, as a month | yes | yes † | 0.1.0 shows them in the week and on Today |
| **Classes** | | | |
| A word list and a course folder for each class | yes | yes | |
| Edit a word list in the app | partly | yes | The Mac shows it and opens the file: `dictionaryOpenClicked` in `app/window.swift` |
| Words from a class's documents | yes | yes † | |
| Colour of a class | yes | yes | |
| Icon of a class | yes | yes † | |
| Sort by timetable, by word list, or with Claude | yes | yes | |
| Sort by the meaning of what was said | yes | no | `embed_texts` in `transcribe_meetings.py` needs macOS |
| **Import** | | | |
| Recordings, and exports of other apps | yes | yes | `.doc` is † on Windows |
| Check and pair them before the import | yes | yes † | |
| **Settings and files** | | | |
| Choose the recordings folder | yes | partly | Windows leaves waiting and failed recordings and the word lists in the old one: `ChangeFolder` in `SettingsPage.cs`. The Mac's `moveWaiting` takes them along |
| Naming scheme | yes | yes † | |
| Advanced settings | yes | yes † | |
| Colour of the app icon | yes | yes † | |
| Factory reset | yes | yes † | |
| **Integrations and account** | | | |
| Canvas | yes | yes † | |
| Link to the iPhone and iPad | partly | no | In the Mac's code, but it can't be turned on yet |
| Lectern account, synced and encrypted | partly | partly † | Both hide it until there is an `account-server.json`, and no build brings one |
| **Install and updates** | | | |
| Opens without a warning from the system | yes | no | The Mac app is notarized. [Signing](README.md#signing) has the choices for Windows |
| Updates itself | yes | yes † | 0.1.0 doesn't look for updates, so the next version has to be installed by hand |
| Uninstaller | no | yes | The guide has commands for the Mac |
| Older or other processors | yes | no | Intel Macs have a version of their own. There is no build for Windows on ARM |
| **First start and help** | | | |
| Setup: folder and models | yes | yes | |
| Walkthrough | yes | yes † | |
| Guide | yes | no | Windows opens the Mac's |
| Report a problem with the version filled in | yes | yes † | 0.1.0 opens the page without it |
| **Accessibility** | | | |
| Names for a screen reader, and less motion | yes | yes | |
| Larger text in the reader | yes | yes | |

## The gaps, in the order to close them

1. **Changing the recordings folder on Windows.** A recording that still waits in the old folder is no longer transcribed. Settings says only that what is there stays.
2. **Another microphone on the Mac.** When one is unplugged, the rest of the lecture is only recorded if somebody answers the question.
3. **Signing on Windows.** The warning is the first thing a new user sees, and Smart App Control allows no exception. It costs money or an application, so it takes time.
4. **A guide for Windows.** Much of the Mac's fits, but its menus and folders are others. It goes online with the release it describes.
5. **Rename, move and delete on the Mac.** In Finder a lecture is several files, and it is easy to miss one.
6. **Class times without a Google client on Windows.** To make one is too much for most students. A timetable works meanwhile.
7. **Word lists in the Mac app.** A text file works, but its rules have to be known.
8. **Sorting by meaning on Windows.** It only decides when timetable and word list don't, and then the lecture stays unsorted.
9. **The accurate pass in other languages on Windows.** The draft stands there until then. Few lectures need it, and the download is large.
10. **The small ones on the Mac:** night hours, class times by hand, `record-meeting` in the app, an uninstaller.
11. **The small ones on Windows:** hints for Parakeet, which is not the default, and the choice for speaker labels.

The account and the link to the iPhone and iPad are not in this order: they wait for a server and for an app. Nobody has decided about Windows on ARM and about the link on Windows.

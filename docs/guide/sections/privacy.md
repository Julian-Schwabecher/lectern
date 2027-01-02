# Privacy

See what stays on the Mac, and which optional extras send data elsewhere.

By default, no transcription service gets your audio. Recording, transcription, speaker labels, lecture naming, and sorting all run on your Mac. Recordings and transcripts stay on it, or in your own iCloud Drive if you keep them there. The [first question](install.html) offers iCloud Drive first. **This Mac only** puts them in `Documents/Lectern`, which iCloud copies too if it syncs your Documents folder. Lectern has no server of its own for those files, unless you connect [Lectern Cloud](#lectern-cloud). It needs no subscription and no account. The [link to your iPhone and iPad](#the-link-to-your-iphone-and-ipad), which can't be turned on in 0.0.22 yet, will also store data in your private iCloud database.

<span id="default-everything-stays-on-this-mac"></span>

## Default: everything runs on this Mac

With the defaults, every step from the microphone to the transcript runs on this Mac:

- Recording writes the audio into Lectern's folder. If that folder is in iCloud Drive, as it is by default, your iCloud holds a copy of everything in it: recordings, transcripts, word lists, Canvas documents, and slide decks. The same goes for a Dropbox or Google Drive folder you chose with **Another folder**: that service gets a copy. If you change the folder later, new recordings go to the new one. What is already transcribed stays in the old one, and Lectern shows only what is in the new one. To see your old lectures in Lectern again, move the files from each old folder (`Transcripts`, `Processed` and so on, but not `Vocab`) into the folder of the same name in the new one. If Finder finds a folder with the same name there, such as a class's, don't choose **Replace**: that deletes the new one with everything in it. The lectures can take about ten minutes to show up. Then look at the word lists in the new `Vocab` folder. If your own words are missing, copy your old lists over them.
- **Soften my typing**, which is off by default, notes when keys are pressed during a microphone recording, never which keys. The times stay in memory until the softened copy is made after Stop. They are not saved and not sent. The copy stays on this Mac, outside iCloud Drive.
- The live draft, the fast draft, and the overnight accurate pass all run here. See [How transcription works](pipeline.html).
- Speaker labels run here, including when a cloud client writes the words.
- Lecture naming uses Qwen3-0.6B on this Mac. Nothing leaves the Mac for that topic line.
- Sorting uses the timetable and the class word lists. Unsure files stay unsorted.
- Canvas documents, once downloaded, stay in `Meetings/Canvas/`, beside your recordings.
- A PDF or PowerPoint deck you attach to a recording stays beside that recording. Lectern uses it as extra context for that lecture.

Lectern downloads the programs it works with, and the models the current choice needs: Python from GitHub, ffmpeg from `ffmpeg.martin-riedl.de`, other tools from PyPI, and the models from Hugging Face. That needs no Hugging Face token, and none of your recordings or text is sent. A released Lectern also checks `https://julian-schwabecher.github.io/lectern/appcast.xml` (on an Intel Mac `appcast-intel.xml`) about once an hour for a newer GitHub release. Those checks fetch an update feed, and a newer version is downloaded from GitHub by itself. They do not send recordings.

A new Lectern doesn't look at your calendar. When you choose **Use calendar**, it reads the calendars in the macOS Calendar app, and macOS asks you first. On a Mac with a Google Calendar MCP sign-in in `~/.config/google-calendar-mcp/`, **Use calendar** reads that Google account through Google's API instead. Up to version 0.0.21, Lectern read it from the first launch on. A Mac where it already does keeps doing so, until you choose **Clear schedule** on **Schedule**. The calendar is used for names and reminders. Its classes leave this Mac only if you turn on the [link to your iPhone and iPad](#the-link-to-your-iphone-and-ipad).

## Optional features that send data

Each of these is off until you turn it on.

| Choice in the app | What leaves the Mac |
|---|---|
| Settings → General → Accurate pass → Another machine | The recording goes over SSH to your own GPU machine for the accurate pass, with its draft transcript, the class's language, up to 120 terms of its word list, and the distinctive words of an attached deck |
| Settings → Models → Lectern Cloud | The whole recording goes to Lectern Cloud for the draft, with the class's language, up to 40 terms of its word list, and your account number. [What is kept](#lectern-cloud) |
| Settings → Models → Cloud clients | Audio for the assigned pass goes to that transcription API, with the class's language and up to 40 terms: the class's word list first and then, for the accurate pass, words from an attached deck. Speaker labels still run on this Mac |
| Settings → General → Claude → Sort recordings with Claude Haiku | About 1,000 words of an unsorted transcript go to Claude Haiku, through the Claude Code CLI, and only when the folder and file name do not already name a class. With them go the recording's title, start time and length, which classes met in that weekly slot before, and each class's name, `@about:` line and first 25 terms |
| Settings → General → Claude → Write study notes | The whole transcript goes to Claude to write study notes, with its speakers' names and times, the slide markers, the class's name, the name of the folder its course folder is in, and the lecture's date and time (or its name, without a date). The audio stays here |
| Settings → Integrations → iPhone and iPad (not in 0.0.22 yet) | The transcript and state of each recording from your iPhone or iPad, this Mac's name, and the names, times and rooms of your classes and one-off events, also those from Google Calendar, go to your private iCloud database. [What is stored](#the-link-to-your-iphone-and-ipad) |
| Settings → Integrations → Canvas | The access token goes to your school's Canvas. Lectern reads your classes and their documents, then keeps the files and word lists beside your recordings |
| Schedule → Timetable → Google Calendar…, with a Google client of your own | A sign-in to Google, then read-only requests for the account's calendars and their events. Calendars in the macOS Calendar app need no such sign-in |

A GPU machine is a computer you name. The audio travels over SSH. A VPN such as Tailscale keeps it off the open internet. If you set `SLIDE_TERMS` to `1` in [Advanced settings…](settings.html#advanced-settings), words from the course's slides go to that machine or to the cloud client too. See [How transcription works](pipeline.html).

A cloud client is a transcription API: OpenAI, Groq, Deepgram, AssemblyAI, or a custom OpenAI-compatible server. The draft and the accurate pass each stay **On this Mac** until you assign a client. The draft of a long recording is sent in pieces of up to ten minutes, the accurate pass in pieces of up to 30 seconds. Until the draft is saved, what the client has read of a long recording is kept on this Mac, in `~/Library/Caches/meeting-transcriber-cloud-draft/`. With OpenAI's `gpt-transcribe`, which gives no times, that goes for every recording, and the words this Mac heard itself are kept there too. The file is removed when the draft is saved or has failed. One that is left behind, because its recording was deleted, say, is removed when a recording is sent more than 7 days later. What the client has read for the accurate pass is kept on this Mac, in `~/Library/Caches/meeting-transcriber-cloud/`, until that lecture is done, or until no cloud client does the accurate pass any more. See [Models](models.html).

Haiku sorting and study notes run on the claude.ai login that Claude Code uses. Any `ANTHROPIC_API_KEY` in the environment is removed for the call, so it cannot bill per token. If Claude cannot be reached or gives no usable answer, the rules sort instead.

Study notes never send the audio. A 50-minute lecture takes about 25 seconds. Unticking **Write study notes** turns them off.

Both boxes hold for everything Lectern does: recordings, imported transcripts, the accurate pass, and commands you run in Terminal, unless you type `CLASSIFIER=haiku` or `NOTES=1` for one of them. A setting that is missing or can't be read counts as unticked. When you untick a box while Lectern is working, the lecture Claude is reading at that moment is the last one it gets. An unticked box also holds when macOS still runs one of Lectern's background agents with the settings it had before.

In 0.0.18 two things could still reach Claude with the boxes unticked, on a Mac that has Claude Code installed: an imported transcript whose title named no class (about 1,000 words of it), and commands run in Terminal. Later versions send neither. If you still have 0.0.18, [Running a script by hand](settings.html#running-a-script-by-hand) has the line that keeps Terminal commands on the Mac.

Canvas keeps the access token in `~/Library/Application Support/Lectern/canvas-token.json`, readable only by you, and only after Canvas accepts it. Disconnect forgets the token. Word lists already written stay.


## Lectern Cloud

[Lectern Cloud](models.html#lectern-cloud) is being tested and hidden for everyone but its testers. It is off until you enter an account number. An account is only that number: no name, email address or password.

- **The recording** goes to Lectern's server, which passes it to a graphics card rented from Runpod. The server deletes it when the job ends, after an hour at the latest.
- **The text** isn't kept on Lectern's server. Runpod keeps the result of a job for up to 30 minutes.
- **The account number and the class's terms** reach Lectern's server with the recording. It doesn't use the terms, and passes neither on to Runpod.
- **For each recording** the server notes the account, the length and a fingerprint of the sound, for about two hours. One fingerprint of account and sound together stays for 30 days, so that a recording is paid for once.

Speaker labels run on this Mac. Lectern also asks the server how much time is left when you open **Settings → Models**.

## The link to your iPhone and iPad

> **Not in Lectern 0.0.22 yet.** The switch for this is there but can't be turned on, and the iPhone and iPad app isn't out. It is planned for a later update.

**Settings → Integrations → iPhone and iPad → Recordings and class times** is off until you turn it on. While it is off, Lectern makes no call to iCloud for it at all. While it is on, this is stored in your private iCloud database:

| What is stored | When it is removed |
|---|---|
| A recording that waits for this Mac: the audio with its file name, start time and time zone, length, class slot in the timetable, and marks | This Mac deletes it once it has the recording |
| Then the state of the recording and its transcript (JSON), written by this Mac, with a number that stands for this Mac | When you delete the lecture on your iPhone or iPad |
| This Mac's name and when it was last seen, written at most once a day | This Mac deletes them when you turn the link off |
| The classes on your timetable, from the first day of last month to 8 weeks ahead: names, course codes, times and rooms, also those from Google Calendar and the other calendars Lectern reads, and whether this Mac has a recording of each. An event that is not a class is sent the same way once it has a word list of its own, with `@noclass`. With them, the names of your word lists and the names on their `@match:` lines, but not the words in them. Written when it changes, and otherwise once a day | This Mac deletes it when you turn the link off. **Clear schedule** empties the list of classes |

The link does not use iCloud Drive. The transcripts go back through iCloud even if your recordings folder is **This Mac only**. The timetable's own text or file is not sent.

It is your own private database. It takes up your iCloud space, and Lectern's makers can't read it. Apple holds it as it holds your other iCloud data: encrypted in transit and on Apple's servers, with Apple holding the keys. If you use [Advanced Data Protection](https://support.apple.com/guide/security/sec973254c5f/web), all that says something about you or your classes is end-to-end encrypted, and Apple can't read it: the audio, the transcripts, file names, start times, lengths, the class, marks, this Mac's name, and your classes and one-off events with their times and rooms. What stays readable is how big a recording is, how far it is, when that changed or a Mac was last seen, and the numbers that stand for recordings and Macs.

To delete all of it:

1. Get the recordings that still wait onto this Mac first.
2. Turn the link off.
3. Open **System Settings → your name → iCloud → Storage** (**Manage…**) **→ Lectern**, and delete it.

If the link is still on somewhere, that device writes its part again. Recordings that still wait are lost when you delete, unless your iPhone or iPad still has them.

If you ever reset the encrypted data of your Apple Account, nobody can read what was there before. Lectern then deletes it and starts again. What is on this Mac stays.

## Files you hand to a study tool

[**Hand Over Lectures…**](study-tools.html) makes a text file of a class's transcripts, for tools such as Gemini Notebook, ChatGPT and Claude. Lectern sends it nowhere. When you upload it, the words of your lecturer and of other students leave this Mac, and some courses forbid that.

## Reporting a problem

**Report a problem…** and **Suggest something…** in the **Help** menu, and the button at the bottom of **Activity**, open a form on GitHub in your browser. The link says which form to open, and these facts. GitHub gets them when the page opens, before you submit anything:

- the version of Lectern, for example `0.0.22 (21)`
- for a problem, also the version of macOS, the chip, and the memory, for example `27.3` and `Apple M1 Max, 64 GB`

Nothing about your lectures, classes or files is in the link, nor your name, the name of your Mac, or anything from the log. Lectern itself sends nothing, and nothing is posted until you submit the form. It becomes a public page on GitHub then, under the name of your GitHub account.

## Recording permission

> **Record responsibly.** Many schools require the instructor's permission to record a class, and some courses forbid uploading course material to AI services. Check your school's and your instructors' rules before recording, and before turning on Claude sorting or study notes, or before assigning a cloud client.

Lectern never starts a recording on its own. The record reminder is a quiet banner that asks; **Record** starts only if you choose it. The first microphone recording asks for microphone permission. **Record system audio** asks for Screen & System Audio Recording. Lectern saves only that app's audio.

Check the same rules before you drop a lecture into a cloud client, or before you turn on Haiku sorting or study notes. Those extras send class audio or class text off the Mac.

## This website

This part is about lecternrecord.app, not the app. Julian Schwabecher, who makes Lectern, is responsible for the site.

- **No tracking.** The site sets no cookies, stores nothing in your browser, and has no analytics, ads, forms or embeds from other companies.
- **GitHub hosts it.** When you open a page, GitHub gets your IP address and what a browser normally sends, such as its name and version. It needs the address to send you the page, and it [logs and stores it for security](https://docs.github.com/en/pages/getting-started-with-github-pages/what-is-github-pages#data-collection), whether or not you have a GitHub account. Lectern's maintainer can't see those logs. GitHub is a company in the United States, and its [privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement) says how long it keeps data and where.
- **Downloads and reports** are on GitHub too, and the same statement covers them. What you write in a problem report or a suggestion is public.

Where the GDPR applies, the reason for this is a legitimate interest: showing the site and keeping it safe.

**Your rights.** Depending on where you live, you can ask what is stored about you, have it corrected or deleted, or object to its use. You can also complain to your data protection authority. For GitHub's logs, ask GitHub. For anything else, write to the maintainer through the [private form on GitHub](https://github.com/Julian-Schwabecher/lectern/security/advisories/new), which needs a free account. Only you and the maintainer can read it. Don't put personal data in a public issue.

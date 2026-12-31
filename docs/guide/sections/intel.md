# Lectern on an Intel Mac

Record by day and read the transcript the next morning: what is different on an Intel Mac, and what to do each night.

Transcribing takes an Intel Mac much longer than a Mac with an M chip. So the version for Intel Macs only records during the day. At night, while the Mac is awake and plugged in, it makes the transcripts.

## Which download

Choose **Apple menu → About This Mac** and look at the line with the chip or processor.

| About This Mac says | Download |
|---|---|
| **Chip**: Apple M1, M2 or a later one | [Lectern.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern.dmg) |
| **Processor**: a name with Intel in it | [Lectern-Intel.dmg](https://github.com/Julian-Schwabecher/lectern/releases/latest/download/Lectern-Intel.dmg) |

The same window shows the version of macOS. Both downloads need macOS 14 or later.

- **On an Intel Mac**, Lectern.dmg does not work.
- **On a Mac with Apple Silicon**, the Intel version can run, but it transcribes only at night there too. It then says `There is a faster Lectern for this Mac`. Download Lectern.dmg and let it replace the one in **Applications**. Your recordings and settings stay.

Each version updates itself to the next one of its own kind.

## Set it up

1. Open Lectern-Intel.dmg and drag **Lectern** into **Applications**. The first time you open it, macOS says that it was downloaded from the Internet: click **Open**.
2. Choose where recordings go.
3. On the page **Transcripts are made at night**, turn on **Would you like this Mac to wake at 1:30 am?** macOS asks for your password when you click **Continue**. The wake replaces any other scheduled wake.
4. Lectern downloads what it needs, about 0.8 GB: 105 MB of tools, 662 MB for the speech model and 33 MB for the speaker labels. You can record meanwhile.

If you skipped the wake, it is in **Settings → General** under **When this Mac is asleep**.

## Each night

1. **Plug the Mac in.** On battery nothing is transcribed.
2. **Leave the lid open.** Whether an Intel MacBook goes on with the lid shut has not been tested.
3. **Leave it awake, or let it wake at 1:30.** It can go to sleep by itself in the evening if the wake is on. Don't shut it down.
4. **Stay logged in, with Lectern's downloads finished.** **Today** says if something is still missing.

Between 1:00 and 7:00 Lectern transcribes the waiting recordings one after the other, and keeps the Mac awake while it works. The display can sleep. After 7:00 it starts no new one, but the one it has begun may finish later. In the morning the transcripts are under **All Lectures**.

A recording that didn't get its turn stays in the Inbox and is tried again the next night. **Today** then says, for example:

> 1 recording was not transcribed last night. This Mac has to be awake and plugged in between 1:00 and 7:00. It is tried again tonight.

### How long it takes

Lectern has been measured on one Intel Mac, a test machine at GitHub with a desktop processor (Core i7-8700B):

- 20 minutes of sound were transcribed in 160 to 223 seconds.
- Telling the speakers apart in a 90-minute recording took 429 seconds.
- A 5-minute recording took 177 seconds from start to end.

By that, five hours of lectures should take one to three hours on that machine. **No laptop has been measured, and a slower one takes longer.** If a night is too short for all your recordings, the rest wait for the next.

## What an Intel Mac doesn't have

Recording, reminders, the timetable, word lists, sorting into classes, search, playback and imports work as in the rest of this guide. These are different:

| Elsewhere in this guide | On an Intel Mac |
|---|---|
| A live draft while you record, and a draft a few minutes after class | Neither. The recording waits for the night. So do imported files, imported text, and recordings that a [cloud client](models.html#cloud-clients) transcribes |
| A choice of when the draft is written, and **Fast drafts only** | Always at night. **Settings → General** says so |
| A second, more accurate pass overnight | None on this Mac. The night's transcript is the only one, and is marked **Final** |
| A choice of speech models | One: Parakeet v2, for lectures in English only |
| Word lists that help with the sound of a term | A word list replaces only the misheard versions you list after a colon |
| A choice of speaker models | One. The setting for NVIDIA Nemotron 3 changes nothing |
| A short topic in a lecture's name | Only from [study notes](transcripts.html#study-notes), when they are on |

The transcript has times for its words, and labels the voices **Speaker 1**, **Speaker 2**, and so on. What the accurate pass adds is missing:

- chapters, and the list of questions students asked
- the **Instructor** and **Student** labels
- `[unclear]` marks, and the rating of the audio
- slide markers from the PDFs in your course folder (a deck you attach to the recording is matched)
- the check for two recordings of one lecture

**Study notes do work.** Once you [turn them on](transcripts.html#study-notes), Claude writes them from the night's transcript, for lectures of 10 minutes or longer in a class with an `@folder:` line.

The accuracy of this version has not been measured on lectures. The figures on [Accuracy](accuracy.html) are for other models.

### Getting the accurate pass from another machine

A [GPU machine](pipeline.html#a-gpu-machine) of yours, or a [cloud client](models.html#cloud-clients) assigned to the accurate pass, can go over each transcript after the night has made it. That brings back what is in the list above. The recording leaves this Mac for that, so read [Privacy](privacy.html) first.

## Transcribe one file now

A file that you name in Terminal is transcribed at once, at any hour and on battery too. [Running a script by hand](settings.html#running-a-script-by-hand) has the lines to paste first. Then:

```sh
./transcribe_meetings.py ~/Downloads/lecture.m4a
```

Keep the Mac awake until it is done.

## Build it from source

Building needs Swift 6.3, which comes with Xcode 26.4 and needs macOS 26.2. On an Intel Mac with macOS 14 or 15, use the download. The steps are on [Install](install.html#build-from-source).

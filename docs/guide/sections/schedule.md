<!--
  Writer: this file is the source for schedule.html.
  Fill the headings, remove the waiting note, then run:
    python3 tools/build_docs.py
-->

# Schedule and reminders

Give Lectern a timetable so it can name lectures and remind you to record.

The timetable names **Record for class**, fills **Today** on Overview, and lets Lectern ask you to record when a class starts. After a class ends, Overview and Schedule show **Missed** as a month calendar of slots that have no recording. Class names on that timetable come from each class's `@match:` list. See [Classes and word lists](classes.html). How to start the recording itself is on [Recording](recording.html).

**Open Lectern → Schedule** shows where the class times come from and the next class. **Class times from** names the current source. **Next up** is the next class in the next 14 days, or `None in the next 14 days`. If there is no timetable, **Missed** stays empty.

## Calendar

At launch and every 6 hours, Lectern reads the next 14 days of the calendars in the macOS Calendar app (iCloud, Google, Exchange: whatever you have added there). It asks for access once. A class you move or cancel is followed.

An event counts when its title is a vocab class's `@match:` name, like `Calc` or `MATH101` (a lecture; `Calc Lecture` too), or that plus `Tut`/`Tutorial` (a tutorial, kept only when the class's vocab file has `@remind: lectures, tutorials`). `Calc Lab`, `Physics Practical`, `Calc Office hours`, all-day events, and cancelled events are left out.

A title that names a one-off recording already made with **One-off recording** (a `Vocab/<name>.txt` with `@noclass`) is kept as that event. The recording is named after that vocab class (`Calc` → `Calculus`).

The last schedule is cached in `~/Library/Application Support/Lectern/classes.json`. Ended slots from this calendar month and the previous month stay in `past-classes.json`, so a missed class is still listed after the forward cache moves on. If the calendar cannot be read, the cache stays. If Calendar access was refused, allow Lectern in System Settings → Privacy & Security → Calendars.

The **Class list** on the Schedule page names the courses from the calendar or an uploaded schedule. If it is empty: "Classes appear here when the calendar or an uploaded schedule has them."

## Uploaded timetable

If the class times are not on the calendar, upload a timetable. **Open Lectern** takes a photo or screenshot, a PDF, an `.ics`, a `.csv`, a `.json`, or plain text.

On the Schedule page:

- Drop a file on **Drop a timetable here**.
- **Upload schedule…** chooses a file.
- **Paste schedule** reads a copied image or the text of a timetable.

A drop on Overview works the same way: audio or video goes into the Inbox; a photo, PDF, or calendar file is read as a timetable.

Lectern reads the courses it knows (a code like `MATH101`, or a name from that class's `@match:` list) and a start time. Labs, practicals, studios, and tutorials you did not ask for are left out, same as the calendar. If nothing is recognised, Lectern says so and looks for a course it knows together with a start time.

The next 14 days are kept, and the file is read again every 6 hours, so a weekly timetable moves forward and later dates in a term list come up on their own.

A successful import opens **Lecture schedule**. That window lists the classes it detected and the week. You can set **Start of classes** and **End of classes**. Reminders wait until the start, and the uploaded schedule stops after the end. Click a cell to correct a lecture the photo got wrong, or to add one it missed. After that window closes, **Show** on the Schedule card's **Lecture schedule** row opens it again.

While an upload is loaded it replaces the calendar. **Use calendar** goes back. **Clear schedule** forgets the upload and the class times: no reminders until you upload or paste a schedule, or choose **Use calendar**. The calendar is not read in the meantime.

## Record reminder

Ten minutes after a lecture is due to start (10 past the hour, by default), this Mac asks whether to record it. Tutorials count only for classes that ask for them. Labs, office hours, and the like are left out.

The banner stays up for 7 minutes after that delay. With the default 10-minute delay, that is 10 to 17 minutes after the class's start. If you have used the Mac in the last 2 minutes, the lid is open, the screen is unlocked, and nothing is recording, a banner in the top-right corner asks `Record the MATH101 lecture?`. A named one-off event asks `Record Career fair?`. **Record** starts recording under the class's name. **Not now**, or ignoring it, skips.

The banner makes no sound, does not take the keyboard from your notes, and closes by itself at the end of the window or when a recording starts. Each class is asked about once. It is the app's own banner, not a system notification: macOS refuses notifications to this ad-hoc signed app.

**Settings → Record reminder** can turn **Ask to record on this Mac when a class starts** off. **Ask** can be at the start, or 2, 5, 10, or 15 minutes after it starts. The default is 10 minutes after it starts.

Log lines start with `record-reminder:` in `~/Library/Logs/meeting-transcriber.log`.

To show a sample banner for 20 seconds:

```sh
open -a Lectern --args --test-reminder
```

Its Record button only writes a log line.

## Missed classes

A missed class is a timetable slot that has already ended and has no matching lecture recording. Lectern waits until the slot is over. If the calendar or the uploaded timetable has an end time, that is the end. If it does not, the slot stays open for two hours after the start, the same window Lectern already uses for the class on now. A class still in progress, a future class, and a slot whose recording is still running are not listed.

**Missed** is a calendar month. Days with a missed class are marked. Click a day to see those classes. **Previous month** and **Next month** move between this month and last month. Labs, practicals, office hours, cancelled events, and all-day events stay out, same as the rest of the timetable. Tutorials count only when that class's vocab file has `@remind: lectures, tutorials`. Named one-off events that already get a record reminder count too.

A recording matches when the `lecture.slot.json` sidecar beside it names that slot, or when its start time and class name line up with the slot. The class name can be the vocab name, a `@match:` name, **Record for class**, or the course code. A file still in the Inbox, still being transcribed, failed, or unsorted still counts. A recording saved as **Meeting** at that time counts as well. Two recordings of one lecture still count. The gap is a missing recording, not a missing transcript.

Classes from before Lectern was first opened on this Mac are not listed, unless you already had recordings from then.

The selected day's rows name the class and when it was. **Add recording…** chooses a file, or drop the file on that row. Overview still accepts a dropped recording into the Inbox. Lectern does not start a recording for a missed class.

## Google Calendar and other sources

**Google Calendar…** on the Schedule page connects Google Calendar and can add a repeating event as a lecture of one class, even when the event title is not one of that class's `@match:` names.

1. Click **Google Calendar…**.
2. Click **Connect Google Calendar**. If no Google Calendar client is set up on this Mac, add the Google account in System Settings → Internet Accounts, then connect again.
3. Choose a repeating event and the class it belongs to, then **Add as lecture**.
4. **Remove** takes a lecture off that list. **Refresh events** reloads the repeating events.

If `~/.config/google-calendar-mcp/` holds a [Google Calendar MCP](https://github.com/nspady/google-calendar-mcp) sign-in, Lectern reads your primary Google Calendar through Google's API instead of the Calendar app's calendars.

`CANVAS_MCP_URL` can name an MCP server with a `class_schedule` tool. That is used only when there is no schedule at all yet.

Canvas word lists are a separate step on **Integrations → Canvas**. They do not replace the timetable. See [Classes and word lists](classes.html).

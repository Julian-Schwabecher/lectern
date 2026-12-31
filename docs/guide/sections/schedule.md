# Schedule and reminders

Give Lectern a timetable so it can name lectures and remind you to record.

The timetable names **Record for class**, fills **Today** with the day's classes, and lets Lectern ask you to record ten minutes into a class. After a class ends without a recording, **Today** and **Schedule** say so. A class is called by its course code, or by your own name for it once it has a word list with that code on the `@match:` line. See [Classes and word lists](classes.html). How to start the recording itself is on [Recording](recording.html).

A new Lectern has no class times. Give it a [timetable](#uploaded-timetable), which can also go on the first picture of the [first launch's](install.html) walkthrough, or let it read your [calendar](#calendar).

**Schedule** in the sidebar shows the week, each class in its own colour. Click a class that was recorded to open its transcript. A dashed outline is a class with no recording: click it to add one. The arrows move between last month and the next two weeks, as far as the timetable is known. Below the week are **Missed**, the **Class list**, and **Timetable**, where **Class times from** names the current source.

Every class has one colour, in the sidebar, the lecture list, and the week. To change it, right-click the class in the sidebar and choose **Colour**.

The sidebar, the lecture list, and the menus show that colour as a dot. **Icon** in the same menu puts an icon in its place, in the same colour: a function sign, an atom, a book and others. **Dot** brings the dot back.

## Calendar

**Use calendar** on the Schedule page lets Lectern read the calendars in the macOS Calendar app (iCloud, Google, Exchange: whatever you have added there). macOS asks for access the first time. Lectern then reads the next 14 days at launch and every 6 hours. A class you move or cancel is followed.

An event counts only for a class that has a [word list](classes.html). A new Lectern has none, so use a [timetable](#uploaded-timetable), or write the list first. A class you have recorded once has one.

The event's title is one of the class's `@match:` names, like `Calc` or `MATH101` (a lecture; `Calc Lecture` too), or that plus `Tut`/`Tutorial` (a tutorial, kept only when the class's vocab file has `@remind: lectures, tutorials`). `Calc Lab`, `Physics Practical`, `Calc Office hours`, all-day events, and cancelled events are left out. The recording is named after the class, not after the event (`Calc` → `Calculus`).

An event that is not a class counts once it has a word list of its own: `Vocab/<name>.txt` with the line `@noclass`. It keeps its own name. See [One-off recordings](recording.html#one-off-recordings).

The last schedule is cached in `~/Library/Application Support/Lectern/classes.json`. Ended slots from this calendar month and the previous month stay in `past-classes.json`, so a missed class is still listed after the forward cache moves on. If the calendar cannot be read, the cache stays. If Calendar access was refused, **Today** and **Schedule** say so. Allow Lectern in **System Settings → Privacy & Security → Calendars** then.

With the [link to your iPhone and iPad](settings.html#iphone-and-ipad) on, the names, times and rooms of these classes go through your private iCloud, up to 8 weeks ahead.

The **Class list** on the Schedule page names the courses from the calendar or an uploaded schedule, each with its course code, weekly times, and rooms. If it is empty: "Classes appear here when the calendar or an uploaded schedule has them."

## Uploaded timetable

If the class times are not on the calendar, upload a timetable. **Open Lectern** takes a photo or screenshot, a PDF, an `.ics`, a `.csv`, a `.json`, or plain text.

On the Schedule page:

- Drop the file anywhere on the window.
- **Upload schedule…** chooses a file.
- **Paste schedule** reads a copied image or the text of a timetable.

A drop works the same on every page: audio or video goes into the Inbox; a photo, PDF, or calendar file is read as a timetable.

Lectern looks for a class next to a start time. A class is a course code, such as `MATH101`, `MATH 1300`, `MATH-1300-01`, or `Math 101`, or a name from a class's `@match:` list. The class comes before its room, as on most timetables. Labs, practicals, studios, seminars, workshops, and tutorials you did not ask for are left out. If nothing is recognised, or the last class is over, Lectern says so. Try your school's `.ics` download, or a sharper screenshot of the whole week.

Days can be written `Monday`, `Mon`, `MWF`, `MoWeFr`, or `T/Th`, and hours `14:00`, `2-3 pm`, `9-9:50`, `9:00-9:50`, or `1100-1215`. A first and a last day beside them, as in `08/24/2026 - 12/11/2026`, are when the class begins and ends. In a table, each class needs its days and hours on its own row, as in a Workday export saved as `.csv`. A weekly grid works too, saved as `.csv` or copied from a spreadsheet, with the days along the top and the hours at the side, or the other way round. The class list of a PeopleSoft site can be selected, copied, and pasted.

A class and its times can also stand on different lines: the class with its days, hours, and room below it, as in Banner's schedule details, or each time with its class below it, as in the day view of many calendars. Every class in the list has to be written the same way.

You can also type the timetable: a line for each class, such as `Mon 10:00 MATH101` or `MWF 9:00-9:50 PHYS110 SCI 205`. Copy the lines and click **Paste schedule**.

A code that is also a building, such as `BA 101` or `MS 205`, is read as a room in a picture or in text. An `.ics` file that gives the room in a field of its own works for those courses too, when the event's title starts with the code. Otherwise give the class a [word list](classes.html) with that code (`@match: BA101`) and import the timetable again, or add it by hand, as below, if other classes were found.

A class that has no word list yet gets one with its first recording: a lecture of `MATH101` writes `Vocab/MATH101.txt`, so it is filed in a folder of its own. See [Classes and word lists](classes.html).

The next 14 days are kept, or the first two weeks of a term that is still ahead. Lectern saves a copy of what it read and goes through it again every 6 hours, so a weekly timetable moves forward and later dates in a term list come up on their own. If the timetable itself changes, upload it again.

After an import on the Schedule page, **Lecture schedule** opens. In the walkthrough, **Check the week…** opens it. That window lists the classes it detected and the week. You can set **Start of classes** and **End of classes**. Reminders wait until the start, and the uploaded schedule stops after the end. The timetable of the next term starts without those dates. Click a cell to correct a lecture the photo got wrong, or to add one it missed. **Add a lecture…** under the week takes any other day and time. If the course is not in the list, type its code. After that window closes, **Show** on the **Lecture schedule** row under **Timetable** opens it again.

Corrections are kept beside the upload, which stays as it was. A calendar keeps its breaks, its classes of every second week, and those that start later. A lecture you add ends with the timetable's own. The next import starts without corrections.

While an upload is loaded it replaces the calendar. **Use calendar** forgets the upload and goes back. **Clear schedule** forgets the upload and the class times: no reminders until you upload or paste a schedule, or choose **Use calendar**. The calendar is not read in the meantime.

## Record reminder

Ten minutes after a lecture is due to start (10 past the hour, by default), this Mac asks whether to record it. Tutorials count only for classes that ask for them. Labs, office hours, and the like are left out.

The banner stays up for 7 minutes after that delay. With the default 10-minute delay, that is 10 to 17 minutes after the class's start. If you have used the Mac in the last 2 minutes, the lid is open (or the input is a microphone that works with it closed), the screen is unlocked, and nothing is recording, a banner in the top-right corner asks `Record the MATH101 lecture?`. A named one-off event asks `Record Career fair?`. **Record** starts recording under the class's name. **Not now**, or ignoring it, skips.

The banner makes no sound, does not take the keyboard from your notes, and closes by itself at the end of the window or when a recording starts. Each class is asked about once. It is the app's own banner, not a system notification: macOS refuses notifications to this ad-hoc signed app.

**Settings → Recording → Record reminder** can turn **Ask to record on this Mac when a class starts** off. **Ask** can be at the start, or 2, 5, 10, or 15 minutes after it starts. The default is 10 minutes after it starts.

Log lines start with `record-reminder:` in `~/Library/Logs/meeting-transcriber.log`.

To show a sample banner for 20 seconds, quit Lectern, then run this in Terminal:

```sh
open -a Lectern --args --test-reminder
```

Its Record button only writes a log line.

## Missed classes

A missed class is a timetable slot that has already ended and has no matching lecture recording. Lectern waits until the slot is over. If the calendar or the uploaded timetable has an end time, that is the end. If it does not, the slot stays open for two hours after the start, the same window Lectern already uses for the class on now. A class still in progress, a future class, and a slot whose recording is still running are not listed.

**Missed** is a calendar month. Days with a missed class are marked. Click a day to see those classes. The arrows above the calendar move between this month and last month, and the count beside them is for the month shown. Labs, practicals, office hours, cancelled events, and all-day events stay out, same as the rest of the timetable. Tutorials count only when that class's vocab file has `@remind: lectures, tutorials`. Named one-off events that already get a record reminder count too.

A recording matches when the `<name>.slot.json` file beside it names that slot, or when its start time and class name line up with the slot. The class name can be the vocab name, a `@match:` name, **Record for class**, or the course code. A file still in the Inbox, still being transcribed, failed, or unsorted still counts. A recording saved as **Meeting** at that time counts as well, unless you picked **New recording** on **Today** while the class was on. Two recordings of one lecture still count. The gap is a missing recording, not a missing transcript.

Classes from before the day Lectern was first opened on this Mac are not listed, unless you already had recordings from then. After a change of the recordings folder, only classes from then on are listed, because earlier recordings are in the old folder.

The selected day's rows name the class and when it was. **Add recording…** chooses a file, or drop the file on that row. A class of today is on **Today** as well, with the same button. Lectern does not start a recording for a missed class.

## Google Calendar and other sources

For a Google calendar, add the Google account in **System Settings → Internet Accounts**. Its events then come through the Calendar app like any others, and you need nothing on this page.

**Google Calendar…** under **Timetable** can sign in to Google directly instead. That needs a Google client on this Mac: the one of a [Google Calendar MCP](https://github.com/nspady/google-calendar-mcp) in `~/.config/google-calendar-mcp/`, or your own as `google-oauth.keys.json` in `~/Library/Application Support/Lectern/`. Once you are signed in there, or in that MCP, Lectern reads only that Google account and no longer the Calendar app. Class names are matched on the account's primary calendar.

With a Google sign-in, the same window can make a repeating event a lecture of one class, even when its title is not one of that class's `@match:` names:

1. Choose the event, from any calendar of the account, and the class it belongs to. The menu lists the classes already on the timetable.
2. Click **Add as lecture**. **Remove** takes it off the list, and **Refresh events** reads the repeating events again.

Without a Google sign-in the window shows the repeating events of the Calendar app, but **Add as lecture** has no effect on them. Put the event's title on the class's `@match:` line instead.

`CANVAS_MCP_URL` can name an MCP server with a `class_schedule` tool. Lectern asks it only when it takes the class times from a calendar, cannot read that calendar, and has no schedule yet. A new Lectern does not read the calendar, so choose **Use calendar** first. [Advanced settings…](settings.html#advanced-settings) says how to set it.

Canvas word lists are a separate step in **Settings → Integrations → Canvas**. They do not replace the timetable. See [Classes and word lists](classes.html).

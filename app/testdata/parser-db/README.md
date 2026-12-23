# Schedule parser testing database

This folder holds sample schedules and the classes Lectern should keep from each one.

`catalog.json` lists every case: the source file, the date to parse from, the vocab set, and the expected class keys. `sources/` holds the schedules. `vocab/` holds the class lists those cases need. `lists/` holds about a thousand small timetables, see below.

Run it after building the app:

```
python3 app/testdata/parser-db/run.py
```

The runner writes each parser result under `results/` and prints pass, fail, gap, or record. A case marked record has no expected list yet; its parser output is still saved. A known gap is a real timetable the parser does not yet read; it is reported and does not fail the suite. The full suite, including lecture recordings, is `python3 app/testdata/run.py`.

Rules used for the expected lists: keep lectures, keep tutorials only when that class asks for them, and leave out labs, practicals, workshops, seminars, exams, and office hours. A class that is left out is less bad than a class with another one's time.

## Small timetables

`lists/` holds timetables of one line up to a page, as people copy them from a portal, a calendar, a mail or a chat, and what a person reads in each. The people, rooms and section numbers in them are made up. All are read as if on Monday, 14 September 2026. `app/testbed.sh 'parser-lists*'` reads every file in one run:

| File | Holds |
|---|---|
| `lines.txt` | One class in one line, then ` => ` and what a person reads in it. `<tab>` is a tab. |
| `lists.txt` | A timetable, a line of `-----` and what a person reads in it. Lines of `=====` stand between two of them. |
| `names.txt` | The same, where a class is called by a name from the word lists in `vocab/names`. |
| `open.txt` | The same, for timetables that are **not read right yet**. Once one is, its case fails until the timetable is moved to `lists.txt`. |

A class is written as `MWF 9:00-9:50 MATH101 tutorial [Calculus] @ Hall 1130`: the days (`R` is Thursday, `S` Saturday, `U` Sunday), the hours, the code, the kind if it is no lecture, the word list if it has another name, and the room. `@ ?` is a room that isn't compared, because the parser shortens it or because it can be read in two ways. `-` stands for no class.

`parser-lists-on-a-page` reads those of `lists.txt` four more times: with a term over them, a total and a copyright line under them, a margin of spaces, and a page that ends in the middle. None of that may change what is read.

`parser-big-and-odd-files` reads tables with a thousand empty rows, six hundred classes, lines of dots, and files of an unknown kind that are one long line. The app reads its timetable again at each launch and waits for it, so none of them may take longer than 15 seconds. A line of 4,000 characters or more is not looked at, unless it is a row of a table with commas.

## Formats that are still open

What a later version could learn. Those marked `open.txt` have a sample there.

**Course codes**

- Codes with a space or a letter in the subject are shortened: `COMP SCI 300` gives SCI300, `MATH UN1201` UN1201, `CSCI-UA 101` UA101.
- Codes that are left out: `MATH-M 211`, `C S 312`, `COMS W1004`, `18.06`, `15-112`, `21M.301`, `4CCS1PRP`, `CSSE1001_S2_2026`, `FIT1045_CL_S2_DAY`, `159.101`, `252-0027-00L`, `CS-A1110`, `2IP90`, `1803ICT`, `CSE1OOF`, Ontario's codes with the letter O (`GLC2O1`), and one-digit numbers (`MATH 1A`).
- Codes with other letters than A to Z are left out: `BİL 101`, `MÜH 104`.
- An unknown four-digit subject in brackets behind its title, in a list with several lines per class.
- An unusual subject over a room that is named like a subject, each on a line of its own (`QRS 205`, then `MATH 120`): the room is taken for the class.
- Two-letter building codes that look like subjects (`MS 205`, `BA 101`), and `LT 20`, can be read as a class.
- A title in capitals before a section number is taken for the room: `CHEM 101`, then `CHEMISTRY 001`.
- A building's code in one piece with its room, where the class is written with a space: `9:00 AM ENG 1101 LIB335` gives LIB335 in the room ENG 1101. On a line of its own such a room is no class any more, but it isn't shown as the room either.

**Days and times**

- `09h00`, `Mon 9-10`, `Mon 14-15`, and `9.30` alone.
- Dates with dots, and names of days in other languages. `M-TH` is read as Monday to Thursday.
- Days in short behind the time and before the class: `9:00am-9:50am We, Fr MATH 101` keeps only the first, and `9:00am-9:50am Fr MATH 101` gives nothing.
- Days with dots between them: `M . W . F` is read as Friday.
- A day's letter at the end of the line, behind the title, under the date the page was printed: `3:30-4:50 ENGL3255 Writing about Literature F` under `9/14/2026` is read as Monday, the day of that date.
- `U` for Sunday alone, or as `SU`: `U 2:00PM-2:50PM` gives nothing. In `MTWRFSU` Saturday is lost.
- `Days: Mo We Fr` over `Times: 9:00AM to 9:50AM`; with the full names of the days it is read (`open.txt`).
- One letter as a heading for each day over classes in one line (`M`, then `9:00 - 9:50 MATH 1300`), or two days over one class (`open.txt`).
- The agenda of Google Calendar when the day is written as `14` and `SEP, MON` (`open.txt`).
- `Mon Tue Wed Thu Fri` over `MATH101 9:00-9:50` gives nothing.

**The order of a page**

- Columns that were torn apart, such as all classes, then all days, then all hours, with only two classes or with the classes last (`open.txt`).
- Two entries side by side that were copied across, so that a line of the one follows a line of the other (`open.txt`).
- A week as columns that were copied one after the other (`open.txt`).
- A list that mixes classes in one line with classes in two gives only those in one line.
- A weekly grid that was copied as text: hours that stand alone, one class per line under the names of all days, cells of several lines, and cells over several rows. This is also how Banner's week at a glance is copied.
- Banner 9's detailed view, where the days are drawings and not text.
- Banner 8's detailed schedule that was copied without its tabs, for a class on one day (`6:00 pm - 8:45 pm W Olin Hall 192 …`).
- Rooms in front of the class: `SCI 205`, then `ENG 101` (`open.txt`), and `SCI 205 (Mon, Wed)`.
- Classes by name only, with a room and a teacher behind each time.
- A line of other text over a table with commas (`Jane Doe`, then `Subject,Start Date,…`): the ends of its classes are lost.
- `.xlsx` files.

**What is a class, and what isn't**

- A class without a title among classes that have one, such as `ENG 101`, is taken for a room (`open.txt`).
- A kind over its class (`Computer Practical` over `COMP1000`), `Computer Lab 2` as a room under a class, and a code with only an L or a C for a lab or a clinical (`open.txt`).
- `Lab 02` right behind a class, before its days, is taken for a lab section, so the class is left out. Behind its time it is the room. Portals write both for both.
- A kind in brackets between a class's name and its room: `Algorithms (Lecture) Room 012`.
- Recitations and discussions count as lectures.
- A heading that names another class, and a list of the codes over the timetable itself (`open.txt`). `CS 2028`, a programme and the year it ends, is a class where the last class of the list is online.
- A teacher who is called like a day, where a real day stands beside the name: `MWF, Maria Monday, 4:00-5:15PM` is read as Monday, and `6:10-7:25PM, M, Thu Nguyen` as Monday and Thursday. The same goes for an initial in front of the days: `SOC 379 - Brown M - T/Th` adds Monday.
- `Fall 2026` or the number of a page in the middle of a class, between two of its lines.
- Sentences, chats and pages of opening hours that name a class can give a class that nobody has (`open.txt`).
- A one-time event with a spaced code and other words is left out.
- A class whose word list has another name and no code gets a second word list.

**A lecture that is typed in** (Add a lecture…, and a click on a cell)

- Only the start counts. An end behind it (`9:00-10:15`) is not kept.
- A class whose word list has a name like a code of two words: `Data Science 101` becomes SCIENCE101.
- In the last week of a term it can carry its code where the rest of the class has the name of its word list.

**Calendar files**

- A lecture that was moved (`RECURRENCE-ID`) also stays at its old time, and extra days (`RDATE`) are not read.
- A weekly class without an end is followed for 500 days.

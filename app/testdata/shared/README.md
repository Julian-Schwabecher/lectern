# Cases for both apps

Some rules are written twice, in Swift for the Mac and in C# for Windows. These files hold what goes in and what has to come out, and the tests of both apps read them:

| File | Holds | Why both have to agree |
|---|---|---|
| `account.json` | the ids, sealed records and recovery keys of an account | one app could no longer read what the other one put on the server |
| `calendar.json` | events of a calendar, and the classes kept of them | a lecture would get no reminder, or the name of another class |
| `recordings.json` | a timetable, a Meetings folder, and which classes were recorded | a recorded lecture would be listed as missed, or a missed one as recorded |

`app/testbed/suites/shared.py` runs them on a Mac (`app/testbed.sh shared`), and `windows/app/Lectern.Tests/SharedCasesTests.cs` for Windows, also on Linux (`dotnet test windows/app/Lectern.Tests --filter SharedCases`). A change here starts the tests of both on GitHub.

## Adding a case

Add it to the file, and both apps have it. Neither test needs a change. Names, rooms and what is said are made up. All times are those of Toronto.

What to expect is what the Mac app does, unless that is clearly wrong. The expected bytes in `account.json` are of neither app: they were made with Node's crypto from the description at the top of `app/account_crypto.swift`. A record that has been sealed once has to open for good, so a row of `opens` is never changed.

**`account.json`**: every row is made with the key at the top.

- `ids`: the id on the server of a `kind` and an `id`.
- `seals`: an item, and its record when the random parts are 32 bytes `11`, 12 bytes `22` and 12 bytes `33`. Only items of less than 256 bytes: above that they are compressed, and each system does that in its own way.
- `opens`: a record, asked for as `kind`, `id` and `rev`. `want` is the item in it, `"damaged"` or `"newer"`.
- `typed`: a recovery key as somebody types it. `want` is `"key"`, `"typing"`, `"length 55"` (so many characters) or `"character 3"` (the group that has a wrong one).

**`calendar.json`**: `lists` are the word lists, `events` is what Google Calendar answers, and `picks` are the events that somebody chose as a class. A line of `want` is `MATH101 lecture 2026-10-19 08:00 | Calculus | Hall 1130`: course, kind and start, the class, and the room if it has one.

**`recordings.json`**: `lists`, `slots` (the timetable), `files` in the Meetings folder with what is in them, and the time it is `now`. `recording` is one that runs at that time. `want` has the classes that are `recorded` (without the running one), those that were `missed`, and in `record_for` which class a new recording would be for, by the name that was picked.

Windows looks for missed classes from the day of the first recording, and the Mac from the day Lectern was first opened, if that was earlier. So a case about `missed` has a recording from before, such as the choir's.

## When the two differ

Don't leave the case out. `want` stays what is right, and the case says which app is not there yet:

```json
"known": {"app": "windows", "got": [], "why": "what is wrong, and where"}
```

`got` is what that app answers now. On the Mac the case is a known bug of the test bed (`app/testbed.sh --known`). The Windows test wants exactly `got`. Once the app is put right, its test fails until the mark is taken away.

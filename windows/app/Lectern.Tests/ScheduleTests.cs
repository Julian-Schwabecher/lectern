using System.Text.Json;
using Lectern.Core;
using Xunit;

/// <summary>A clock that stands where a test puts it, in a zone of its own.</summary>
sealed class ScheduleTestClock(DateTime local, string zone = "America/Toronto") : TimeProvider
{
    public DateTime Local { get; set; } = local;
    public override TimeZoneInfo LocalTimeZone { get; } = TimeZoneInfo.FindSystemTimeZoneById(zone);
    public override DateTimeOffset GetUtcNow() => new(TimeZoneInfo.ConvertTimeToUtc(Local, LocalTimeZone));
}

sealed class ScheduleTestFolder : IDisposable
{
    readonly string _root = Directory.CreateTempSubdirectory("lectern-schedule-").FullName;
    public LecternPaths Paths => new(Path.Combine(_root, "support"), Path.Combine(_root, "meetings"), Path.Combine(_root, "engine"));
    public void List(string name, string text) => File($"Vocab/{name}.txt", text);

    public string File(string relative, string text)
    {
        var path = Path.Combine(Paths.Meetings, relative);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        System.IO.File.WriteAllText(path, text);
        return path;
    }

    public void Dispose() => Directory.Delete(_root, recursive: true);

    /// <summary>app/testdata, found by walking up from the test's folder.</summary>
    public static string TestData
    {
        get
        {
            for (var at = new DirectoryInfo(AppContext.BaseDirectory); at is not null; at = at.Parent)
                if (Directory.Exists(Path.Combine(at.FullName, "app", "testdata", "parser-db"))) return Path.Combine(at.FullName, "app", "testdata");
            throw new DirectoryNotFoundException("app/testdata");
        }
    }
}

public sealed class ScheduleTests : IDisposable
{
    readonly ScheduleTestFolder _folder = new();
    public void Dispose() => _folder.Dispose();

    // MARK: the Mac's parser database

    static JsonDocument Catalog() => JsonDocument.Parse(File.ReadAllText(Path.Combine(ScheduleTestFolder.TestData, "parser-db", "catalog.json")));

    public static TheoryData<string> Cases()
    {
        var data = new TheoryData<string>();
        using var catalog = Catalog();
        foreach (var c in catalog.RootElement.GetProperty("cases").EnumerateArray())
            if (c.GetProperty("source").GetString()!.EndsWith(".ics", StringComparison.Ordinal))
                data.Add(c.GetProperty("id").GetString()!);
        return data;
    }

    [Theory]
    [MemberData(nameof(Cases))]
    public async Task KeepsWhatTheMacKeeps(string id)
    {
        using var catalog = Catalog();
        var c = catalog.RootElement.GetProperty("cases").EnumerateArray().Single(c => c.GetProperty("id").GetString() == id);
        await Check(Path.Combine("parser-db", c.GetProperty("source").GetString()!), c);
    }

    [Theory]
    [InlineData("schedule-week.ics", "fixture-ics")]
    [InlineData("schedule-acorn.ics", "fixture-acorn")]
    public async Task KeepsTheSameFromTheFixtures(string file, string id)
    {
        using var catalog = Catalog();
        await Check(file, catalog.RootElement.GetProperty("cases").EnumerateArray().Single(c => c.GetProperty("id").GetString() == id));
    }

    async Task Check(string source, JsonElement c)
    {
        var vocab = Path.Combine(ScheduleTestFolder.TestData, "parser-db", "vocab", c.GetProperty("vocab").GetString()!, "Vocab");
        if (Directory.Exists(vocab))
            foreach (var list in Directory.GetFiles(vocab, "*.txt"))
                _folder.List(Path.GetFileNameWithoutExtension(list), File.ReadAllText(list));
        var asOf = DateTime.ParseExact(c.GetProperty("asOf").GetString()!, "yyyy-MM-dd", null);
        var schedule = new Schedule(_folder.Paths, new ScheduleTestClock(asOf));
        schedule.Save(await schedule.ReadAsync(Path.Combine(ScheduleTestFolder.TestData, source)));
        var got = schedule.Slots.Where(s => s.Start >= asOf && s.Start < asOf.AddDays(14)).Select(s => s.Key).Order(StringComparer.Ordinal);
        var expected = c.GetProperty("expect").EnumerateArray().Select(e => e.GetString()!).Order(StringComparer.Ordinal);
        Assert.Equal(expected, got);
    }

    // MARK: the schedule

    const string Term = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        UID:1
        SUMMARY:MATH101 lecture
        LOCATION:Hall 1130
        DTSTART:20260907T100000
        DTEND:20260907T110000
        RRULE:FREQ=WEEKLY;UNTIL=20261207T235959
        EXDATE:20261012T100000
        END:VEVENT
        BEGIN:VEVENT
        UID:2
        SUMMARY:PHYS110 lecture
        DTSTART:20260908T130000
        DTEND:20260908T140000
        RRULE:FREQ=WEEKLY;COUNT=13
        END:VEVENT
        END:VCALENDAR
        """;

    static DateTime At(int month, int day, int hour = 0, int minute = 0) => new(2026, month, day, hour, minute, 0);

    async Task<(Schedule Schedule, ScheduleTestClock Clock)> WithTerm(DateTime? now = null)
    {
        var clock = new ScheduleTestClock(now ?? At(9, 14, 9));
        var schedule = new Schedule(_folder.Paths, clock);
        schedule.Save(await schedule.ReadAsync(_folder.File("term.ics", Term)));
        return (schedule, clock);
    }

    [Fact]
    public async Task RowsAreTheWeeklyPatternAndTheWholeTermIsAnswered()
    {
        var (schedule, _) = await WithTerm();
        Assert.Equal(
            [new ClassTime("MATH101", DayOfWeek.Monday, new(10, 0), new(11, 0), "Hall 1130", "lecture", new(2026, 9, 7), new(2026, 12, 7)),
             new ClassTime("PHYS110", DayOfWeek.Tuesday, new(13, 0), new(14, 0), null, "lecture", new(2026, 9, 8), new(2026, 12, 1))],
            schedule.Times);
        var all = schedule.Between(At(9, 1), At(12, 31));
        Assert.Equal(13 + 13, all.Count);
        Assert.DoesNotContain(all, s => s.Start == At(10, 12, 10));
    }

    [Fact]
    public async Task UntouchedRowsKeepTheirHolidaysAndChangedOnesAreWeekly()
    {
        var (schedule, clock) = await WithTerm();
        var rows = schedule.Times.ToList();
        rows[1] = rows[1] with { Start = new(15, 0), End = new(16, 0), Until = new(2026, 9, 22) };
        rows.Add(new("Seminar", DayOfWeek.Friday, new(9, 0), new(10, 0), "Room 3", null, new(2026, 10, 2), new(2026, 10, 9)));
        schedule.Save(rows);

        // A new start reads what was stored.
        var again = new Schedule(_folder.Paths, clock);
        var all = again.Between(At(9, 1), At(12, 31));
        Assert.Equal(13, all.Count(s => s.Class == "MATH101"));
        Assert.DoesNotContain(all, s => s.Start == At(10, 12, 10));
        Assert.Equal([At(9, 8, 15), At(9, 15, 15), At(9, 22, 15)], all.Where(s => s.Class == "PHYS110").Select(s => s.Start));
        Assert.Equal([At(10, 2, 9), At(10, 9, 9)], all.Where(s => s.Class == "Seminar").Select(s => s.Start));
        Assert.Equal(3, again.Times.Count);

        // A typed row without a first day starts today and stays there.
        again.Save([.. again.Times, new("Club", DayOfWeek.Wednesday, new(18, 0), new(19, 0), null, null, null, null)]);
        clock.Local = clock.Local.AddDays(14);
        again.Save(again.Times);
        Assert.Equal(At(9, 16, 18), again.Between(At(9, 1), At(12, 31)).First(s => s.Class == "Club").Start);

        // Narrowing the dates of a row keeps its holiday.
        rows = [.. again.Times];
        var math = rows.FindIndex(r => r.Class == "MATH101");
        rows[math] = rows[math] with { From = new(2026, 10, 5), Until = new(2026, 10, 19) };
        again.Save(rows);
        Assert.Equal([At(10, 5, 10), At(10, 19, 10)], again.Between(At(9, 1), At(12, 31)).Where(s => s.Class == "MATH101").Select(s => s.Start));
    }

    [Fact]
    public async Task AWordListRenamesTheClassOfTheFile()
    {
        var (schedule, clock) = await WithTerm();
        _folder.List("Calculus", "@match: Calc, MATH101\n");
        clock.Local = clock.Local.AddMinutes(1);
        Assert.Equal("Calculus", schedule.ForRecording("Calculus", At(9, 14, 10, 5))!.ClassName);
        Assert.Equal("Calculus", schedule.Times[0].Class);
        Assert.Equal(13, schedule.Between(At(9, 1), At(12, 31)).Count(s => s.Class == "Calculus"));
    }

    [Fact]
    public async Task ACalendarMovesWithThePcToAnotherTimeZone()
    {
        var term = Term.Replace("DTSTART:20260907T100000", "DTSTART;TZID=America/Toronto:20260907T100000")
            .Replace("DTEND:20260907T110000", "DTEND;TZID=America/Toronto:20260907T110000")
            .Replace("EXDATE:20261012T100000", "EXDATE;TZID=America/Toronto:20261012T100000");
        var here = new Schedule(_folder.Paths, new ScheduleTestClock(At(9, 14, 9)));
        here.Save(await here.ReadAsync(_folder.File("term.ics", term)));
        var there = new Schedule(_folder.Paths, new ScheduleTestClock(At(9, 14, 22), "Asia/Tokyo"));
        var math = there.Between(At(9, 1), At(12, 31)).Where(s => s.Class == "MATH101").ToList();
        Assert.Equal(13, math.Count);
        Assert.Equal(At(9, 7, 23), math[0].Start);
        Assert.Equal(new TimeOnly(23, 0), there.Times.Single(t => t.Class == "MATH101").Start);
        // What has no zone is at the same hour everywhere.
        Assert.Equal(At(9, 8, 13), there.Between(At(9, 8), At(9, 9)).Single(s => s.Class == "PHYS110").Start);
    }

    [Fact]
    public async Task AnEventThatGetsItsListLaterShowsUp()
    {
        var term = Term.Replace("END:VCALENDAR", "BEGIN:VEVENT\nUID:3\nSUMMARY:Career Fair\nDTSTART:20260916T100000\nEND:VEVENT\nEND:VCALENDAR");
        var clock = new ScheduleTestClock(At(9, 14, 9));
        var schedule = new Schedule(_folder.Paths, clock);
        schedule.Save(await schedule.ReadAsync(_folder.File("term.ics", term)));
        var rows = schedule.Times.Where(t => t.Class == "MATH101").ToList();
        schedule.Save(rows);
        schedule.EnsureEvent("Career Fair");
        Assert.Contains(schedule.Slots, s => s.IsEvent);
        // The row that was taken out stays out.
        Assert.DoesNotContain(schedule.Slots, s => s.ClassName == "PHYS110");
    }

    [Fact]
    public async Task TheMacsFilesAreWritten()
    {
        await WithTerm();
        var support = _folder.Paths.Support;
        using var coming = JsonDocument.Parse(File.ReadAllText(Path.Combine(support, "classes.json")));
        var first = coming.RootElement[0];
        // 14 September 2026, 10:00 in Toronto, in seconds since 2001 began.
        Assert.Equal((At(9, 14, 14) - new DateTime(2001, 1, 1)).TotalSeconds, first.GetProperty("start").GetDouble());
        Assert.Equal("MATH101", first.GetProperty("className").GetString());
        Assert.Equal(3600, first.GetProperty("end").GetDouble() - first.GetProperty("start").GetDouble());
        Assert.Equal(4, coming.RootElement.GetArrayLength());
        using var past = JsonDocument.Parse(File.ReadAllText(Path.Combine(support, "past-classes.json")));
        Assert.Equal(2, past.RootElement.GetArrayLength());
        Assert.Equal("""["MATH101","PHYS110"]""", File.ReadAllText(Path.Combine(support, "class-list.json")));
        using var upload = JsonDocument.Parse(File.ReadAllText(Path.Combine(support, "schedule-upload.json")));
        Assert.Equal("term.ics", upload.RootElement.GetProperty("fileName").GetString());
        Assert.StartsWith("BEGIN:VCALENDAR", upload.RootElement.GetProperty("text").GetString());
    }

    [Fact]
    public void AnUploadOfTheMacIsReadWithItsTerm()
    {
        Directory.CreateDirectory(_folder.Paths.Support);
        File.WriteAllText(Path.Combine(_folder.Paths.Support, "schedule-upload.json"),
            JsonSerializer.Serialize(new { fileName = "term.ics", text = Term, startDate = "2026-09-14", endDate = "2026-09-22" }));
        var schedule = new Schedule(_folder.Paths, new ScheduleTestClock(At(9, 14, 9)));
        Assert.Equal([At(9, 14, 10), At(9, 15, 13), At(9, 21, 10), At(9, 22, 13)], schedule.Between(At(1, 1), At(12, 31)).Select(s => s.Start));
    }

    [Fact]
    public async Task NothingIsSavedBeforeSaveAndAnEmptyTableClears()
    {
        var schedule = new Schedule(_folder.Paths, new ScheduleTestClock(At(9, 14, 9)));
        var changed = 0;
        schedule.Changed += () => changed++;
        var rows = await schedule.ReadAsync(_folder.File("term.ics", Term));
        Assert.Empty(schedule.Times);
        schedule.Save(rows);
        Assert.Equal(2, schedule.Times.Count);
        schedule.Save([]);
        Assert.Empty(schedule.Between(At(1, 1), At(12, 31)));
        Assert.False(File.Exists(Path.Combine(_folder.Paths.Support, "schedule-upload.json")));
        Assert.Equal(2, changed);
    }

    [Fact]
    public async Task OtherFilesAndTermsThatAreOverAreRefused()
    {
        var schedule = new Schedule(_folder.Paths, new ScheduleTestClock(new(2027, 3, 1)));
        var words = await Assert.ThrowsAsync<NotSupportedException>(() => schedule.ReadAsync(_folder.File("notes.txt", "Buy milk on Monday at 9:00")));
        Assert.Contains("MATH 101", words.Message);
        var over = await Assert.ThrowsAsync<NotSupportedException>(() => schedule.ReadAsync(_folder.File("term.ics", Term)));
        Assert.Contains("December 7, 2026", over.Message);
    }

    [Fact]
    public async Task CodesOfAnotherShapeAreClassesInACalendarToo()
    {
        var calendar = "BEGIN:VCALENDAR\n" + string.Concat(new[] { "18.06 Linear Algebra", "6.1200 Lecture", "Pay 12.50 back" }.Select((title, i) =>
            $"BEGIN:VEVENT\nUID:{i}\nSUMMARY:{title}\nLOCATION:Room {i}\nDTSTART:2026090{7 + i}T100000\nDTEND:2026090{7 + i}T110000\n{(i < 2 ? "RRULE:FREQ=WEEKLY;COUNT=10\n" : "")}END:VEVENT\n")) + "END:VCALENDAR\n";
        var schedule = new Schedule(_folder.Paths, new ScheduleTestClock(At(9, 14, 9)));
        var read = await schedule.ReadAsync(_folder.File("term.ics", calendar));
        Assert.Equal(["18.06", "6.1200"], read.Select(t => t.Class));
    }

    [Fact]
    public async Task NowAndTheSlotForARecording()
    {
        var (schedule, clock) = await WithTerm(At(9, 14, 10, 30));
        Assert.Equal(new Session("MATH101", At(9, 14, 10), At(9, 14, 11), "Hall 1130", false), schedule.Now);
        Assert.Equal("MATH101", schedule.OnNow(clock.Local)!.Course);
        Assert.Null(schedule.OnNow(At(9, 14, 11)));
        Assert.Equal(At(9, 15, 13), schedule.ForRecording("phys110", At(9, 15, 12, 40))!.Start);
        Assert.Equal(At(9, 15, 13), schedule.ForRecording("PHYS110", At(9, 15, 8))!.Start);
        var slot = schedule.OnNow(clock.Local)!;
        Assert.True(schedule.LinesUp(At(9, 14, 9, 35), slot));
        Assert.False(schedule.LinesUp(At(9, 14, 9, 34), slot));
        Assert.False(schedule.LinesUp(At(9, 14, 11), slot));
    }

    [Fact]
    public async Task ARecordingCoversItsClass()
    {
        var (schedule, clock) = await WithTerm(At(9, 16, 12));
        bool Recorded(DateTime start) => schedule.Between(start, start.AddMinutes(1)).Single().Recorded;
        Assert.False(Recorded(At(9, 14, 10)));

        _folder.File("Processed/MATH101/2026-09-14 09.50 MATH101.m4a", "");
        // By its slot.json, whatever it is called.
        _folder.File("Inbox/talk.m4a", "");
        _folder.File("Inbox/talk.slot.json", """{"class":"PHYS110","course":"PHYS110","kind":"lecture","scheduled_start":"2026-09-15T13:00:00-04:00"}""");
        // A transcript alone counts too, and one of another class does not.
        _folder.File("Transcripts/MATH101/2026-09-07 10.02 Meeting.json", """{"class":"MATH101","started_at":"2026-09-07T10:02:00","audio":""}""");
        _folder.File("Failed/2026-09-08 13.00 CHEM.m4a", "");
        clock.Local = clock.Local.AddSeconds(16);

        Assert.True(Recorded(At(9, 14, 10)));
        Assert.True(Recorded(At(9, 15, 13)));
        Assert.True(Recorded(At(9, 7, 10)));
        Assert.False(Recorded(At(9, 8, 13)));
    }

    [Fact]
    public async Task AMeetingAtTheTimeAndTheOneThatRunsCount()
    {
        var (schedule, clock) = await WithTerm(At(9, 14, 10, 5));
        Assert.False(schedule.Now!.Recorded);
        var changed = 0;
        schedule.Changed += () => changed++;
        schedule.RecordingIs(At(9, 14, 10, 1), null, null);
        Assert.True(schedule.Now!.Recorded);
        schedule.RecordingIs(null, null, null);
        Assert.False(schedule.Now!.Recorded);
        Assert.Equal(2, changed);
        _folder.File("Inbox/2026-09-14 10.01 Meeting.wav", "");
        clock.Local = clock.Local.AddSeconds(16);
        Assert.True(schedule.Now!.Recorded);
    }

    [Fact]
    public async Task EventsAreTheirOwnKind()
    {
        _folder.List("Career Fair", "@noclass\n");
        var clock = new ScheduleTestClock(At(9, 14, 9));
        var schedule = new Schedule(_folder.Paths, clock);
        schedule.Save(await schedule.ReadAsync(_folder.File("fair.ics", "BEGIN:VCALENDAR\nBEGIN:VEVENT\nSUMMARY:Career Fair: day one\nDTSTART:20260916T100000\nEND:VEVENT\nEND:VCALENDAR")));
        var slot = Assert.Single(schedule.Slots);
        Assert.Equal(("Career Fair", "event"), (slot.ClassName, slot.Kind));
        Assert.True(schedule.IsEvent("career fair"));
        Assert.False(schedule.IsEvent("MATH101"));
        _folder.File("Transcripts/Guest talk/x.md", "");
        clock.Local = clock.Local.AddSeconds(16);
        Assert.True(schedule.IsEvent("Guest talk"));
        schedule.EnsureEvent("Hackathon");
        Assert.True(schedule.IsEvent("Hackathon"));
        Assert.False(schedule.EnsureClass("MATH101", "MATH101"));
        Assert.Equal("@match: MATH101\n", schedule.Lists.ReadText("MATH101"));
    }

    // MARK: the reminder

    static readonly ClassSlot Lecture = new(At(9, 14, 10), "MATH101", "lecture", "", "Calculus");

    [Theory]
    [InlineData(9, false)]
    [InlineData(10, true)]
    [InlineData(17, true)]
    [InlineData(18, false)]
    public void AsksFromTenToSeventeenMinutesIn(int minutes, bool asks) =>
        Assert.Equal(asks, new RecordReminder().Due(Lecture.Start.AddMinutes(minutes), [Lecture], recording: false, inUse: true) is not null);

    [Fact]
    public void AsksOnceAndOnlyWhereItCanBeSeen()
    {
        var file = Path.Combine(_folder.Paths.Support, "asked.json");
        var reminder = new RecordReminder(file);
        var now = Lecture.Start.AddMinutes(11);
        Assert.Null(reminder.Due(now, [Lecture], recording: true, inUse: true));
        Assert.Null(reminder.Due(now, [Lecture], recording: false, inUse: false));
        Assert.Null(reminder.Due(now, [Lecture], false, true, recorded: _ => true));
        Assert.Equal(Lecture, reminder.Due(now, [Lecture], false, true));
        Assert.Null(reminder.Due(now, [Lecture], false, true));
        Assert.Null(new RecordReminder(file).Due(now, [Lecture], false, true));
    }
}

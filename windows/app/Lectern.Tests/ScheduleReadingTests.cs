using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

/// <summary>Timetables that were pasted or read from a picture, on their way into the table and through a restart.</summary>
public sealed class ScheduleReadingTests : IDisposable
{
    readonly ScheduleTestFolder _folder = new();
    readonly ScheduleTestClock _clock = new(new(2026, 9, 16, 12, 0, 0));   // a Wednesday
    public void Dispose() => _folder.Dispose();

    static DateTime At(int month, int day, int hour = 0, int minute = 0) => new(2026, month, day, hour, minute, 0);
    Schedule New(IPageReader? pages = null) => new(_folder.Paths, _clock, pages);

    const string Weekly = "MATH 101 Lecture MWF 10:00-10:50 Hall 1130\nPHYS 110 Lecture TR 13:00-14:15 Tech 205";

    [Fact]
    public async Task APastedWeekIsOnEveryWeekAndAlsoBeforeToday()
    {
        var schedule = New();
        var read = await schedule.ReadTextAsync(Weekly);
        Assert.Equal(5, read.Count);
        Assert.All(read, t => Assert.Null(t.From ?? t.Until));
        Assert.Empty(schedule.Times);   // nothing is kept before Save
        schedule.Save(read);
        Assert.Equal("Pasted text", schedule.Source);

        var again = New();
        var week = again.Between(At(9, 14), At(9, 21));
        Assert.Equal([At(9, 14, 10), At(9, 15, 13), At(9, 16, 10), At(9, 17, 13), At(9, 18, 10)], week.Select(s => s.Start));
        Assert.Equal(At(9, 14, 10, 50), week[0].End);
        Assert.Equal(5, again.Between(At(8, 3), At(8, 10)).Count);        // last month, for what was missed
        Assert.Equal(5, again.Between(At(12, 7), At(12, 14)).Count);
    }

    [Fact]
    public async Task AClassOfSomeDaysKeepsThemThroughAChange()
    {
        // Three dates with a break between them: not every week.
        const string dated = "MATH 101 Lecture\nMonday September 21, 2026 10:00-10:50 Hall 1130\nMonday September 28, 2026 10:00-10:50 Hall 1130\nMonday October 19, 2026 10:00-10:50 Hall 1130";
        var schedule = New();
        var read = await schedule.ReadTextAsync(dated);
        schedule.Save(read);
        DateTime[] days = [At(9, 21, 10), At(9, 28, 10), At(10, 19, 10)];
        Assert.Equal(days, schedule.Between(At(9, 1), At(12, 31)).Select(s => s.Start));
        // Another room, and an hour later.
        schedule.Save([.. schedule.Times.Select(t => t with { Room = "Hall 2", Start = t.Start.AddHours(1), End = t.End.AddHours(1) })]);
        Assert.Equal(days.Select(d => d.AddHours(1)), New().Between(At(9, 1), At(12, 31)).Select(s => s.Start));
    }

    [Fact]
    public async Task APastedClassIsAddedBesideACalendarFile()
    {
        var schedule = New();
        schedule.Save(await schedule.ReadAsync(_folder.File("term.ics", """
            BEGIN:VCALENDAR
            BEGIN:VEVENT
            UID:1
            SUMMARY:CHEM102 lecture
            DTSTART:20260907T100000
            DTEND:20260907T110000
            RRULE:FREQ=WEEKLY;UNTIL=20261207T235959
            EXDATE:20261012T100000
            END:VEVENT
            END:VCALENDAR
            """)));
        var added = await schedule.ReadTextAsync("MATH 101 Lecture TR 13:00-13:50 Hall 1130");
        schedule.Add(added, added);
        var all = New().Between(At(9, 1), At(12, 31));
        Assert.DoesNotContain(all, s => s.Start == At(10, 12, 10));      // the holiday of the file stays
        Assert.Equal(13, all.Count(s => s.Class == "CHEM102"));
        Assert.Contains(all, s => s.Class == "MATH101" && s.Start == At(9, 17, 13));
    }

    const string Holiday = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        UID:1
        SUMMARY:MATH101 lecture
        LOCATION:Hall 1130
        DTSTART:20260914T100000
        DTEND:20260914T105000
        RRULE:FREQ=WEEKLY;UNTIL=20261026T235959
        EXDATE:20261012T100000
        END:VEVENT
        END:VCALENDAR
        """;
    const string Dates = "MATH 101 Lecture\nMonday September 21, 2026 10:00-10:50 Hall 1130\nMonday September 28, 2026 10:00-10:50 Hall 1130\nMonday October 19, 2026 10:00-10:50 Hall 1130";

    /// <summary>What the review does when somebody moves the first or the last day.</summary>
    static List<ClassTime> Moved(IReadOnlyList<ClassTime> read, DateOnly? from, DateOnly? until) => [.. read.Select(t => t with { From = from ?? t.From, Until = until ?? t.Until })];

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task AFirstOrLastDayThatWasMovedCountsAndHolidaysStay(bool asFile)
    {
        var schedule = New();
        var read = asFile ? await schedule.ReadAsync(_folder.File("term.ics", Holiday)) : await schedule.ReadTextAsync(Dates);
        schedule.Save(Moved(read, new(2026, 9, 7), new(2026, 11, 9)), read);
        int[] october = asFile ? [5, 19, 26] : [19, 26];
        DateTime[] want = [At(9, 7, 10), At(9, 14, 10), At(9, 21, 10), At(9, 28, 10), .. october.Select(d => At(10, d, 10)), At(11, 2, 10), At(11, 9, 10)];
        Assert.Equal(want, New().Between(At(9, 1), At(12, 31)).Select(s => s.Start));
        Assert.Equal((new DateOnly(2026, 9, 7), new DateOnly(2026, 11, 9)), (New().Times[0].From, New().Times[0].Until));
        // Also later, in the table that is in use, and back again.
        schedule.Save(Moved(schedule.Times, null, new(2026, 11, 16)));
        Assert.Equal([.. want, At(11, 16, 10)], New().Between(At(9, 1), At(12, 31)).Select(s => s.Start));
        schedule.Save(Moved(schedule.Times, new(2026, 9, 21), new(2026, 10, 19)));
        Assert.Equal(want.Where(d => d >= At(9, 21) && d < At(10, 20)), New().Between(At(9, 1), At(12, 31)).Select(s => s.Start));
    }

    [Fact]
    public async Task AReadingThatWasCancelledOrCameLateChangesNothing()
    {
        var schedule = New();
        schedule.Save([new("MATH101", DayOfWeek.Monday, new(10, 0), new(10, 50), "Hall 1130", "lecture", new(2026, 9, 14), new(2026, 11, 9))]);
        await schedule.ReadTextAsync(Dates);   // cancelled
        schedule.Save([.. schedule.Times.Select(t => t with { Room = "Hall 2" })]);
        Assert.Equal(9, New().Between(At(9, 1), At(12, 31)).Count);
        Assert.Null(schedule.Source);

        // The one that is reviewed was asked for last, and the other one is done after it.
        var reviewed = await schedule.ReadTextAsync("MATH 101 Lecture MW 10:00-10:50 Hall 1130");
        await schedule.ReadAsync(_folder.File("term.ics", Holiday));
        schedule.Save([.. reviewed], reviewed);
        Assert.Equal("Pasted text", schedule.Source);
        Assert.Contains(New().Between(At(9, 1), At(12, 31)), s => s.Start == At(10, 12, 10));
    }

    [Theory]
    [InlineData("MATH 101 Lecture\nMonday November 2, 2026 15:00-15:50 Sci 2\nMonday November 16, 2026 15:00-15:50 Sci 2")]
    [InlineData("MATH 101 Lecture MWF 15:00-15:50 Sci 2")]
    [InlineData(Holiday)]
    public async Task AddingChangesNoClassThatWasThere(string more)
    {
        var schedule = New();
        schedule.Save([new("MATH101", DayOfWeek.Monday, new(10, 0), new(10, 50), "Hall 1130", "lecture", new(2026, 9, 14), new(2026, 12, 7)),
            new("Seminar", DayOfWeek.Friday, new(9, 0), new(10, 0), null, "lecture", new(2026, 9, 18), null)]);
        var (times, slots) = (schedule.Times, schedule.Slots);
        var read = await schedule.ReadTextAsync(more);
        schedule.Add([.. read], read);
        var after = New();
        Assert.Equal(times, after.Times.Take(times.Count));
        Assert.Empty(slots.Except(after.Slots));
        Assert.True(after.Times.Count > times.Count);
    }

    [Fact]
    public async Task AddingToACalendarFileLeavesItsHolidays()
    {
        var schedule = New();
        schedule.Save(await schedule.ReadAsync(_folder.File("term.ics", Holiday)));
        var slots = schedule.Slots;
        var read = await schedule.ReadAsync(_folder.File("other.ics", Holiday.Replace("MATH101", "CHEM102").Replace("T10", "T13")));
        schedule.Add(read, read);
        var after = New();
        Assert.Empty(slots.Except(after.Slots));
        Assert.Equal(6, after.Slots.Count(s => s.Course == "CHEM102"));
        Assert.Equal("term.ics", after.Source);
    }

    [Fact]
    public async Task AWordListMadeLaterNamesAPastedClass()
    {
        var schedule = New();
        schedule.Save(await schedule.ReadTextAsync(Weekly));
        _folder.List("Calculus", "@match: MATH 101\n");
        _clock.Local = _clock.Local.AddMinutes(1);
        Assert.Contains(schedule.Between(At(9, 14), At(9, 21)), s => s.Class == "Calculus");
        Assert.Equal(new ClassSummary("Calculus", "MATH101", "Mon, Wed, Fri 10:00", "Hall 1130"), schedule.Classes[0]);
    }

    sealed class Pages(params ReadPage[] pages) : IPageReader
    {
        public Task<ReadPage> PictureAsync(string file, CancellationToken stop = default) => Task.FromResult(pages[0]);
        public Task<ReadPage> PictureAsync(CopiedPicture picture, CancellationToken stop = default) => Task.FromResult(pages[0]);
        public Task<IReadOnlyList<ReadPage>> PdfAsync(string file, CancellationToken stop = default) => Task.FromResult<IReadOnlyList<ReadPage>>(pages);
    }

    /// <summary>A week drawn as a grid: weekdays over the columns, hours at the left.</summary>
    static ReadPage Grid(params (int Column, int Row, string Text)[] classes)
    {
        List<OcrBox> boxes = [.. new[] { "Monday", "Tuesday", "Wednesday", "Thursday", "Friday" }.Select((d, i) => new OcrBox(d, 0.2 + i * 0.16, 0.92, 0.1, 0.03)),
            .. Enumerable.Range(0, 6).Select(i => new OcrBox($"{9 + i}:00", 0.02, 0.82 - i * 0.12, 0.06, 0.03)),
            .. classes.Select(c => new OcrBox(c.Text, 0.2 + c.Column * 0.16, 0.82 - c.Row * 0.12, 0.12, 0.03))];
        return new(boxes, null, TimetableText.ReadingOrder(boxes));
    }

    [Fact]
    public async Task APictureOfAWeekIsReadAsAGrid()
    {
        var schedule = New(new Pages(Grid((0, 0, "MATH101 LEC"), (2, 0, "MATH101 LEC"), (1, 3, "PHYS110 LEC"))));
        var read = await schedule.ReadPictureAsync(new(1, 1, new byte[4]));
        Assert.Equal(["MATH101 Monday 09:00", "PHYS110 Tuesday 12:00", "MATH101 Wednesday 09:00"], read.Select(t => $"{t.Class} {t.Day} {t.Start:HH:mm}"));
        schedule.Save(read);
        Assert.Equal(3, New().Between(At(9, 21), At(9, 28)).Count);
    }

    [Fact]
    public async Task APdfWithoutAGridIsReadAsText()
    {
        var schedule = New(new Pages(new([], null, "Fall 2026\nMATH 101 Lecture MWF 10:00-10:50 Hall 1130"), new([], null, "PHYS 110 Lecture TR 13:00-14:15 Tech 205")));
        Assert.Equal(5, (await schedule.ReadAsync("plan.pdf")).Count);
    }

    [Fact]
    public async Task ClearForgetsEverything()
    {
        var schedule = New();
        schedule.Save(await schedule.ReadTextAsync(Weekly));
        schedule.Clear();
        Assert.Empty(schedule.Times);
        Assert.Null(schedule.Source);
        Assert.Empty(New().Slots);
        Assert.False(File.Exists(Path.Combine(_folder.Paths.Support, "classes.json")));
    }

    // MARK: missed classes

    [Fact]
    public async Task MissedAreTheClassesSinceTheFirstRecordingThatHaveNone()
    {
        var schedule = New();
        schedule.Save(await schedule.ReadTextAsync(Weekly));
        Assert.Empty(schedule.Missed);                                  // nothing was ever recorded
        _folder.File("Inbox/2026-09-11 10.01 MATH101.m4a", "x");
        _clock.Local = _clock.Local.AddMinutes(1);
        Assert.Equal([At(9, 14, 10), At(9, 15, 13), At(9, 16, 10)], schedule.Missed.Select(s => s.Start));
        // One that is still on is not missed.
        _clock.Local = At(9, 17, 13, 30);
        Assert.Equal(3, schedule.Missed.Count);
        // Older than last month is no longer said.
        _clock.Local = At(11, 2, 8);
        Assert.Equal(At(10, 1, 13), schedule.Missed[0].Start);
    }

    [Fact]
    public async Task ARecordingAddedForAMissedClassClearsIt()
    {
        var schedule = New();
        schedule.Save(await schedule.ReadTextAsync(Weekly));
        _folder.File("Inbox/2026-09-14 10.01 MATH101.m4a", "x");
        _clock.Local = _clock.Local.AddMinutes(1);
        var missed = schedule.Missed[0];
        Assert.Equal("PHYS110", missed.Class);

        using var library = new Library(_folder.Paths, new NoBin());
        var told = 0;
        library.Imported += () => told++;
        var (slot, elsewhere) = schedule.Prepare(missed);
        await library.ImportForAsync(_folder.File("from a friend/voice memo.m4a", "sound"), slot, elsewhere);

        Assert.Equal(1, told);
        var audio = Path.Combine(_folder.Paths.Inbox, "2026-09-15 13.00 PHYS110.m4a");
        Assert.Equal("sound", File.ReadAllText(audio));
        var said = JsonNode.Parse(File.ReadAllText(Path.ChangeExtension(audio, ".slot.json")))!;
        Assert.Equal("PHYS110", (string?)said["class"]);
        Assert.StartsWith("2026-09-15T13:00:00", (string?)said["scheduled_start"]);
        Assert.True(File.Exists(Path.Combine(_folder.Paths.Vocab, "PHYS110.txt")));

        // Another one of the same class does not replace it.
        await library.ImportForAsync(_folder.File("from a friend/other.m4a", "other"), slot, elsewhere);
        Assert.Equal("sound", File.ReadAllText(audio));
        Assert.True(File.Exists(Path.Combine(_folder.Paths.Inbox, "2026-09-15 13.00 PHYS110 (2).m4a")));
        await Assert.ThrowsAsync<InvalidOperationException>(() => library.ImportForAsync(_folder.File("from a friend/list.txt", "x"), slot, elsewhere));
    }

    sealed class NoBin : IRecycleBin { public void Recycle(IReadOnlyList<string> files) { } }
}

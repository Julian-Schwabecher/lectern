using Lectern.Core;
using Xunit;

public sealed class IcsTests
{
    static readonly TimeZoneInfo Toronto = TimeZoneInfo.FindSystemTimeZoneById("America/Toronto");

    static IReadOnlyList<IcsOccurrence> Read(string events, TimeZoneInfo? local = null, string before = "") =>
        IcsCalendar.Parse($"BEGIN:VCALENDAR\r\n{before}{events}\r\nEND:VCALENDAR\r\n")
            .Occurrences(new(2026, 1, 1), new(2028, 1, 1), local ?? Toronto);

    static string Event(string lines) => $"BEGIN:VEVENT\n{lines}\nEND:VEVENT";

    static string[] Starts(IEnumerable<IcsOccurrence> found) => [.. found.OrderBy(o => o.Start).Select(o => o.Start.ToString("yyyy-MM-dd HH:mm"))];

    [Fact]
    public void LinesAreUnfoldedAndTextUnescaped()
    {
        var one = Assert.Single(Read(Event("SUMMARY:Cockell\\, A\\; B\r\n  and C\nLOCATION;ALTREP=\"http://x:1;y\":Hall 11\r\n 30\nDTSTART:20260907T100000\nDTEND:20260907T110000\nBEGIN:VALARM\nSUMMARY:reminder\nEND:VALARM")));
        Assert.Equal("Cockell, A; B and C", one.Summary);
        Assert.Equal("Hall 1130", one.Location);
        Assert.Equal(new DateTime(2026, 9, 7, 11, 0, 0), one.End);
    }

    [Theory]
    [InlineData("DTSTART:20260907T140000Z", "2026-09-07 10:00")]
    [InlineData("DTSTART;TZID=Europe/London:20260907T090000", "2026-09-07 04:00")]
    [InlineData("DTSTART;TZID=GMT Standard Time:20260907T090000", "2026-09-07 04:00")]
    [InlineData("DTSTART;TZID=\"/mozilla.org/20050126_1/Europe/London\":20260907T090000", "2026-09-07 04:00")]
    [InlineData("DTSTART:20260907T090000", "2026-09-07 09:00")]
    [InlineData("DTSTART;TZID=Nowhere/Known:20260907T090000", "2026-09-07 09:00")]
    public void TimesBecomeThisPcsTime(string start, string local) =>
        Assert.Equal([local], Starts(Read(Event(start))));

    [Fact]
    public void AZoneThatOnlyTheFileKnows()
    {
        const string zone = """
            BEGIN:VTIMEZONE
            TZID:Campus
            BEGIN:STANDARD
            DTSTART:16010101T020000
            TZOFFSETFROM:+0200
            TZOFFSETTO:+0100
            RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU
            END:STANDARD
            BEGIN:DAYLIGHT
            DTSTART:16010101T020000
            TZOFFSETFROM:+0100
            TZOFFSETTO:+0200
            RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU
            END:DAYLIGHT
            END:VTIMEZONE

            """;
        var found = Read(Event("DTSTART;TZID=Campus:20260907T100000") + "\n" + Event("DTSTART;TZID=Campus:20261207T100000"), TimeZoneInfo.Utc, zone);
        Assert.Equal(["2026-09-07 08:00", "2026-12-07 09:00"], Starts(found));
    }

    [Fact]
    public void AWeeklyClassKeepsItsHourAcrossTheChangeOfClocks()
    {
        var events = Event("DTSTART;TZID=America/Toronto:20261026T100000\nDURATION:PT1H30M\nRRULE:FREQ=WEEKLY;COUNT=2");
        var here = Read(events);
        Assert.Equal(["2026-10-26 10:00", "2026-11-02 10:00"], Starts(here));
        Assert.All(here, o => Assert.Equal(TimeSpan.FromMinutes(90), o.End - o.Start));
        // Toronto leaves summer time on 1 November, Tokyo never had it: the hour there moves.
        Assert.Equal(["2026-10-26 23:00", "2026-11-03 00:00"], Starts(Read(events, TimeZoneInfo.FindSystemTimeZoneById("Asia/Tokyo"))));
    }

    [Theory]
    [InlineData("FREQ=DAILY;COUNT=3", "2026-09-07,2026-09-08,2026-09-09")]
    [InlineData("FREQ=DAILY;INTERVAL=3;UNTIL=20260913", "2026-09-07,2026-09-10,2026-09-13")]
    [InlineData("FREQ=WEEKLY;BYDAY=MO,WE;COUNT=4", "2026-09-07,2026-09-09,2026-09-14,2026-09-16")]
    [InlineData("FREQ=WEEKLY;INTERVAL=2;UNTIL=20261005T140000Z", "2026-09-07,2026-09-21,2026-10-05")]
    [InlineData("FREQ=WEEKLY;INTERVAL=2;BYDAY=SU,MO;WKST=SU;COUNT=4", "2026-09-07,2026-09-20,2026-09-21,2026-10-04")]
    [InlineData("FREQ=MONTHLY;COUNT=3", "2026-09-07,2026-10-07,2026-11-07")]
    [InlineData("FREQ=MONTHLY;BYDAY=1MO;COUNT=3", "2026-09-07,2026-10-05,2026-11-02")]
    [InlineData("FREQ=MONTHLY;BYDAY=-1FR;COUNT=3", "2026-09-07,2026-09-25,2026-10-30")]
    [InlineData("FREQ=MONTHLY;BYMONTHDAY=-1;COUNT=3", "2026-09-07,2026-09-30,2026-10-31")]
    [InlineData("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;COUNT=3", "2026-09-07,2026-09-30,2026-10-30")]
    [InlineData("FREQ=YEARLY;COUNT=2", "2026-09-07,2027-09-07")]
    [InlineData("FREQ=YEARLY;BYMONTH=11;BYDAY=4TH;COUNT=2", "2026-09-07,2026-11-26")]
    public void Rules(string rule, string days) =>
        Assert.Equal(days.Split(','), Starts(Read(Event($"DTSTART:20260907T100000\nRRULE:{rule}"))).Select(s => s[..10]));

    [Fact]
    public void ExceptionsMovedAndCancelledTimes()
    {
        var series = Event("UID:a\nSUMMARY:x\nDTSTART:20260907T100000\nRRULE:FREQ=WEEKLY;COUNT=4\nEXDATE:20260914T100000\nRDATE:20260910T150000");
        var moved = Event("UID:a\nSUMMARY:moved\nRECURRENCE-ID:20260921T100000\nDTSTART:20260922T130000");
        var off = Event("UID:a\nSUMMARY:off\nSTATUS:CANCELLED\nRECURRENCE-ID:20260928T100000\nDTSTART:20260928T100000");
        var found = Read($"{series}\n{moved}\n{off}");
        Assert.Equal(["2026-09-07 10:00", "2026-09-10 15:00", "2026-09-22 13:00", "2026-09-28 10:00"], Starts(found));
        Assert.Equal("CANCELLED", found.Single(o => o.Summary == "off").Status);
    }

    [Fact]
    public void AllDayIsMarkedAndARuleWithoutEndStops()
    {
        Assert.True(Assert.Single(Read(Event("DTSTART;VALUE=DATE:20260907"))).AllDay);
        var endless = Read(Event("DTSTART:19700101T100000\nRRULE:FREQ=DAILY"));
        Assert.Equal(730, endless.Count);
        Assert.All(endless, o => Assert.True(o.Endless));
        Assert.Single(Read(Event("DTSTART:20260907T100000\nRRULE:FREQ=MONTHLY;BYMONTHDAY=30;BYMONTH=2")));
    }

    [Theory]
    [InlineData("")]
    [InlineData("BEGIN:VEVENT\nDTSTART:nonsense\nEND:VEVENT")]
    [InlineData("BEGIN:VEVENT\nSUMMARY:no start\nEND:VEVENT")]
    [InlineData("BEGIN:VEVENT\nDTSTART:99991231T230000\nRRULE:FREQ=YEARLY\nDURATION:P99999999999W\nEND:VEVENT")]
    [InlineData("END:VEVENT\nDTSTART\n;:\n\"\nBEGIN:VEVENT")]
    public void OddInputIsSkipped(string odd) =>
        Assert.Single(Read($"{odd}\n{Event("DTSTART:20260907T100000")}"));
}

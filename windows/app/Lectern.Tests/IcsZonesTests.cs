using Lectern.Core;
using Xunit;

/// <summary>A zone that only the calendar file knows gives the same hours as the one this computer has, whichever year is asked first.</summary>
public sealed class IcsZonesTests
{
    const string Campus = """
        BEGIN:VTIMEZONE
        TZID:Campus
        BEGIN:DAYLIGHT
        DTSTART:20070311T020000
        RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU
        TZOFFSETFROM:-0500
        TZOFFSETTO:-0400
        END:DAYLIGHT
        BEGIN:STANDARD
        DTSTART:20071104T020000
        RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU
        TZOFFSETFROM:-0400
        TZOFFSETTO:-0500
        END:STANDARD
        END:VTIMEZONE
        """;

    static List<(DateTime Start, DateTime? End)> Read(string zone) =>
    [
        .. IcsCalendar.Parse($"""
            BEGIN:VCALENDAR
            {Campus}
            BEGIN:VEVENT
            UID:late
            SUMMARY:MATH 101
            DTSTART;TZID={zone}:20280110T090000
            DTEND;TZID={zone}:20280110T095000
            RRULE:FREQ=WEEKLY;UNTIL=20280601T000000Z
            END:VEVENT
            BEGIN:VEVENT
            UID:early
            SUMMARY:PHYS 110
            DTSTART;TZID={zone}:20240902T140000
            DTEND;TZID={zone}:20240902T150000
            RRULE:FREQ=DAILY;INTERVAL=3
            END:VEVENT
            END:VCALENDAR
            """).Occurrences(new(2024, 1, 1), new(2029, 1, 1), TimeZoneInfo.Utc).Select(o => (o.Start, o.End)),
    ];

    [Fact]
    public void ItsHoursAreThoseOfTheSameZoneHere()
    {
        var here = Read("America/Toronto");
        Assert.True(here.Count > 500);
        Assert.Contains(here, t => t.Start.Hour == 13);
        Assert.Contains(here, t => t.Start.Hour == 14);
        Assert.Equal(here, Read("Campus"));
    }
}

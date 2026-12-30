using System.Globalization;
using System.Text.RegularExpressions;

namespace Lectern.App.Pages;

/// <summary>A time of day as people type it: 14:00, 2 pm, 2:30pm, 1400.</summary>
public static partial class ScheduleTime
{
    [GeneratedRegex(@"^(\d{1,2})(?:[:.h]?(\d{2}))?\s*(?:([ap])\.?(?:m\.?)?)?$", RegexOptions.IgnoreCase)]
    private static partial Regex Typed();

    /// <summary>Null when it is no time.</summary>
    public static TimeOnly? Read(string text)
    {
        if (Typed().Match(text.Trim()) is not { Success: true } m) return null;
        var hour = int.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture);
        var minute = m.Groups[2].Success ? int.Parse(m.Groups[2].Value, CultureInfo.InvariantCulture) : 0;
        if (m.Groups[3].Success)
        {
            if (hour is < 1 or > 12) return null;
            hour = hour % 12 + (m.Groups[3].Value is "p" or "P" ? 12 : 0);
        }
        // "2" and "2:30" are in the afternoon, as on a timetable. With a zero in front it is the night.
        else if (hour is >= 1 and < 7 && m.Groups[1].Value[0] != '0') hour += 12;
        return hour < 24 && minute < 60 ? new TimeOnly(hour, minute) : null;
    }
}

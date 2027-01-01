// The clock times, dates and weekdays of a line, and the days on which a weekly class takes place.
using System.Globalization;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>When a class meets, and where the line says so.</summary>
internal sealed record ClockSpan(Span Range, Hm Start, Hm? End = null);

/// <summary>What the dates on the line of a class say.</summary>
internal abstract record LineDates
{
    /// <summary>Nothing about it: "no class Oct 12", "Final Exam Dec 14, 8:00 AM".</summary>
    internal sealed record None : LineDates;
    /// <summary>"08/24/2026 - 12/11/2026", "starts Aug 24", "until Dec 11", and "3/8 - 21/9, 5/10 - 2/11" with a break.</summary>
    internal sealed record Terms(List<(DateTime? First, DateTime? Last)> Items) : LineDates;
    /// <summary>It is on these days only.</summary>
    internal sealed record Days(List<DateTime> Items) : LineDates;
}

internal sealed partial class OneLineEach
{
    static ClockSpan? ClockSpan(string text) => TimetableText.ClockSpan(text);
    static LineDates LineDates(string line, DateTime start, List<(Span Range, List<int> Days)> days) => TimetableText.LineDates(line, start, days);
}

internal static partial class TimetableText
{
    /// <summary>How long after its start a class is still asked about.</summary>
    internal static readonly TimeSpan ReminderUntil = TimeSpan.FromSeconds(1020);

    internal static string Stamp(DateTime d, string format) => d.ToString(format, CultureInfo.InvariantCulture);

    /// <summary>Swift's Int(_:): null when it is no number in the digits 0 to 9.</summary>
    internal static int? ToInt(string s) => int.TryParse(s, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var n) ? n : null;

    /// <summary>"am" or "p.m.", but not the first letters of "PM301" or "Amphitheatre".</summary>
    internal const string DayHalf = """[ap]\.?m\.?(?![a-z0-9])""";
    /// <summary>The same after minutes, where an "a" or "p" right at them is enough: "7:00P-8:29P".</summary>
    internal const string DayHalfOrLetter = """(?:[ap]\.?m\.?|(?<=\d)[ap])(?![a-z0-9])""";

    internal static int Minutes(Hm t) => t.H * 60 + t.M;

    internal const string MonthNames = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?";

    /// <summary>"9.30-10.20" and "2.30pm" as other lines write them, 9:30. Where a line has 9:30 already, "3.00" is something else. "10am until 11"
    /// gets a dash. The line keeps its length.</summary>
    internal static string ColonTimes(string text)
    {
        var line = text;
        // Each dash is as long as its word: with a longer one, places behind it lie past the end of the line.
        if (text.Contains("til", StringComparison.OrdinalIgnoreCase))
            foreach (var (word, dash) in new[] { ("until", "  -  "), ("till", "  - "), ("untill", "  -   ") })
                line = Replace("""(?i)(?<=\d|m) """ + word + """ (?=\d{1,2}(?:[:.]\d{2}|\s*""" + DayHalf + "))", line, $" {dash} ");
        if (!(line.Contains('.') && !Has(line, """\d:\d{2}"""))) return line;
        const string clock = """([01]?\d|2[0-3])\.([0-5]\d)(?![\d.])""";
        // The first time of "10am, Hall 2, ends 11.30am" is 10.
        if (Has(line, """(?i)^[^.]*?(?<![\d:])\d{1,2}\s*""" + DayHalf + """(?!\s*(?:-|to)\s*\d)[^.]*\d\.\d""")) return line;
        var starts = Replace("""(?i)(?<![\d.])""" + clock + """(?=\s*(?:""" + DayHalf + """|(?:-|to)\s*\d{1,2}\.[0-5]\d(?![\d.])))""", line, "$1:$2");
        return Replace("""(?i)(\d:[0-5]\d\s*(?:-|to)\s*)""" + clock, starts, "$1$2:$3");
    }

    /// <summary>"1100-1215" is a time when a class can be that long. "2026-2027" and "1331-1332" are not.</summary>
    internal static bool IsClockRange(string text)
    {
        if (FirstMatch("""^([01]\d|2[0-3])([0-5]\d)\s*(?:-|to)\s*([01]\d|2[0-3])([0-5]\d)(?![\d-])""", text) is not { } m
            || ToInt(m[1]) is not { } h || ToInt(m[2]) is not { } min || ToInt(m[3]) is not { } eh || ToInt(m[4]) is not { } em) return false;
        return eh * 60 + em - h * 60 - min is >= 20 and <= 720;
    }

    /// <summary>Ranges without the minutes of their start: "MWF 9 - 9:50 AM", "TTh 2-3pm", "10 AM - 10:50 AM". The number before a dash can be a
    /// date, a section or a room ("Sep 14 - 9:00 AM", "PHYS110-01 - 9:00 AM"). So it is an hour only with its own am or pm, after a
    /// weekday or another number, at the start of a field or right at the dash, and when a class can be that long. "MWF 9-9:50" and "9-9:50 MWF"
    /// have neither am nor pm, so they need the weekday or the start of a field.</summary>
    internal static List<ClockSpan> HourRanges(string line)
    {
        var re = Re("""(?i)(?<![\d:./-])(\d{1,2})(\s*""" + DayHalf + """)?(\s*(?:-|to)\s*)(\d{1,2})(?::(\d{2})(?![:\d]))?\s*(""" + DayHalf + ")?");
        const string day = "(?:(?:mon|tues?|wed(?:s|nes)?|thu(?:rs?)?|fri|sat(?:ur)?|sun)(?:day)?s?|(?:mo|tu|we|th|fr|sa|su|[mtwrf])+)";
        const string field = """(?i)(?:^|[\t|,;(\[]|:\s|\b(?:at|from|time)\b|(?<![a-z])""" + day + """[.:]?)\s*$""";
        var found = new List<ClockSpan>();
        foreach (Match m in re.Matches(line))
        {
            var part = Enumerable.Range(0, 7).Select(i => TrimSpaces(m.Groups[i].Value)).ToArray();
            string before = line[..m.Index], after = line[(m.Index + m.Length)..];
            var tight = m.Groups[3].Length == part[3].Length;
            var numbered = Has(before, """(?i)\b(?:""" + MonthNames + """)\.?\s*$""") || (part[5].Length > 0 && Has(before, """(?i)\b(?:sec(?:t(?:ion)?)?|lec|tut|room|rm|hall|week|unit|no)\.?\s*#?$"""));
            if (!(part[6].Length > 0 || part[5].Length > 0)) continue;
            // "PHYS110 01 - 2:00 PM" has its section first.
            if (part[1].StartsWith('0') && part[2].Length == 0 && !part[4].StartsWith('0') && part[4].Length == 1) continue;
            if (!(part[2].Length > 0 || Has(before, field) || (part[6].Length == 0 ? tight && Has(after, """(?i)^\s*""" + day + "(?![a-z])") : Has(before, """(?:\d[A-Z]?|\b[A-Z])\s+$""") || (tight && !numbered)))) continue;
            if (ToInt(part[1]) is not { } h || h > (part[6].Length == 0 ? 23 : 12) || ToInt(part[4]) is not { } eh
                || Clock(h, 0, part[2], eh, part[6]) is not { } start
                || Clock(eh, ToInt(part[5]) ?? 0, part[6], null, null) is not { } end) continue;
            var length = Minutes(end) - Minutes(start);
            if (!(length >= 20 && length <= (part[2].Length == 0 ? 360 : 720))) continue;
            found.Add(new ClockSpan(new Span(m.Index, m.Length), start, end));
        }
        return found;
    }

    /// <summary>"TR 1100-1215", and after a weekday "TTh 930-1045".</summary>
    internal static ClockSpan? BareRange(string line)
    {
        var re = Re("""(?i)(?<![\d:./-])(\d{1,2})([0-5]\d)\s*(?:-|to)\s*(\d{1,2})([0-5]\d)(?![\d:./-])\s*(""" + DayHalf + ")?");
        foreach (Match m in re.Matches(line))
        {
            var part = Enumerable.Range(1, 5).Select(i => m.Groups[i].Value).ToArray();
            var before = line[..m.Index];
            var afterDay = Has(before, """(?i)(?<![a-z])(?:(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*|(?:mo|tu|we|th|fr|sa|su|[mtwrf])+)[.,:]?\s*$""");
            // Not the years of "HIST 3330 Europe 1914-1945".
            if (!(afterDay || part[0].Length + part[2].Length == 4 && Has($"{part[1]} {part[3]}", "^[0-5][05] [0-5][05]$") && !(Has(part[0] + part[2], "^(?:1[6-9]|20){2}$") && Has(before, "[A-Za-z]{4} $")))
                || ToInt(part[0]) is not { } h || ToInt(part[2]) is not { } eh || Clock(h, ToInt(part[1]) ?? 0, null, eh, part[4]) is not { } start
                || Clock(eh, ToInt(part[3]) ?? 0, part[4], null, null) is not { } end || Minutes(end) - Minutes(start) is not (>= 20 and <= 360)) continue;
            return new ClockSpan(new Span(m.Index, m.Length), start, end);
        }
        return null;
    }

    /// <summary>The first time or time range on the line: "14:00-15:00", "2:00 PM", "9am-11am", "10 AM - 10:50 AM", "2-3pm", "1100-1215".</summary>
    internal static ClockSpan? ClockSpan(string text) => clocks.Has(text, out var found) ? (ClockSpan?)found : (ClockSpan?)clocks.Keep(text, FindClockSpan(text));

    static readonly Answers<object?> clocks = new();

    static ClockSpan? FindClockSpan(string text)
    {
        var line = ColonTimes(text);
        (Span Range, Hm? Start)? plain = null;
        if (Re("""(?i)(?<!\d)(\d{1,2}):(\d{2})\s*(""" + DayHalfOrLetter + """)?(?:\s*(?:-|to)\s*(\d{1,2}):(\d{2})\s*(""" + DayHalfOrLetter + ")?)?").Match(line) is { Success: true } c)
            plain = (new Span(c.Index, c.Length), Clock(ToInt(c.Groups[1].Value) ?? 99, ToInt(c.Groups[2].Value) ?? 99, c.Groups[3].Value, ToInt(c.Groups[4].Value), c.Groups[6].Value));
        else if (Re("""(?i)(?<!\d)(\d{1,2})\s*(""" + DayHalf + """)(?:\s*(?:-|to)\s*(\d{1,2})(?::(\d{2}))?\s*(""" + DayHalf + ")?)?").Match(line) is { Success: true } d)
            plain = (new Span(d.Index, d.Length), Clock(ToInt(d.Groups[1].Value) ?? 99, 0, d.Groups[2].Value, ToInt(d.Groups[3].Value), d.Groups[5].Value));
        if (HourRanges(line).FirstOrDefault() is { } hours && hours.Range.At <= (plain?.Range.At ?? int.MaxValue)) return hours;
        if (plain is { } p) return p.Start is { } s ? new ClockSpan(p.Range, s) : null;
        return BareRange(line);
    }

    internal static Hm? StartTime(string line) => ClockSpan(line)?.Start;

    /// <summary>All times and ranges on the line.</summary>
    internal static List<Span> ClockSpans(string line)
    {
        var found = new List<Span>();
        var rest = line;
        // Each one is a new search of the line. Nothing with a hundred is a class.
        while (found.Count < 100 && ClockSpan(rest)?.Range is { Length: > 0 } time)
        {
            found.Add(time);
            rest = Blanked(rest, [time], "|");
        }
        return found;
    }

    /// <summary>The end of a printed range on the line, when there is one. A table can have it in the next cell ("9:00 AM,9:50 AM").</summary>
    internal static Hm? EndTime(string text)
    {
        if (ClockSpan(text)?.End is { } end) return end;
        var line = ColonTimes(text);
        const string colon = """(?i)(?<!\d)(\d{1,2}):(\d{2})\s*(""" + DayHalfOrLetter + """)?(?:(?:\s*(?:-|to)\s*|"?[\t,]"?)(\d{1,2}):(\d{2})\s*(""" + DayHalfOrLetter + ")?)";
        if (FirstMatch(colon, line) is { } m && ToInt(m[4]) is { } h && ToInt(m[5]) is { } min && ToInt(m[1]) is { } from)
        {
            // "14:00", and then "1:00": how long it takes.
            if (from > 12 && h < from) return null;
            return Clock(h, min, m.Length > 6 ? m[6] : m[3], null, null);
        }
        const string ampm = """(?i)(?<!\d)(\d{1,2})\s*(""" + DayHalf + """)(?:\s*(?:-|to)\s*(\d{1,2})(?::(\d{2}))?\s*(""" + DayHalf + ")?)";
        if (FirstMatch(ampm, line) is { } a && ToInt(a[3]) is { } h2)
            return Clock(h2, ToInt(a[4]) ?? 0, (a.Length > 5 && a[5].Length > 0) ? a[5] : a[2], null, null);
        return null;
    }

    /// <summary>End of a slot on `day`, from a printed range or from a known end clock.</summary>
    internal static DateTime? SlotEnd(DateTime day, string range, DateTime start)
    {
        if ((EndTime(range) ?? EndTime(range.Replace("–", "-"))) is not { } t || AtTime(day, t) is not { } end) return null;
        // "5:00-7:00" starts at 17:00 here, so its end is the evening too, not the next morning.
        if (end <= start && t.H < 12 && end.AddHours(12) is var evening && evening > start) return evening;
        if (end <= start) end = end.AddDays(1);
        return end;
    }

    /// <summary>A printed range ("9:00-12:00", "1:00 - 2:00"), not a bare row label ("9:00").</summary>
    internal static Hm? TimeRange(string line)
    {
        var span = ClockSpan(line);
        return span?.End is not null || Has(line, """(?i)\d{1,2}:\d{2}\s*(?:a\.?m\.?|p\.?m\.?)?\s*(?:-|to)\s*\d{1,2}:\d{2}""") ? span?.Start : null;
    }

    internal static int? MonthNumber(string name)
    {
        var key = name.ToLowerInvariant();
        return (key.Length > 3 ? key[..3] : key) switch
        {
            "jan" => 1, "feb" => 2, "mar" => 3, "apr" => 4, "may" => 5, "jun" => 6,
            "jul" => 7, "aug" => 8, "sep" => 9, "oct" => 10, "nov" => 11, "dec" => 12,
            _ => null,
        };
    }

    /// <summary>A calendar day from a date written on the line. With no year, a date well before `from` is next year
    /// (the December → January case parseSchedule already handles).</summary>
    internal static DateTime? ExplicitDate(string line, DateTime start)
    {
        DateTime? day(int? year, int month, int dayOfMonth, bool yearWritten)
        {
            if (month is < 1 or > 12 || dayOfMonth is < 1 or > 31) return null;
            var y = year ?? start.Year;
            if (y < 100) y += 2000;
            if (y is < 1 or > 9998) return null;
            var d = new DateTime(y, month, 1).AddDays(dayOfMonth - 1);
            if (!yearWritten && d < start.AddSeconds(-7 * 86_400)) d = d.AddYears(1);
            return d.Date;
        }
        // (?!\d) rather than a word boundary: "2026-10-22T14:00" has no boundary between the day and T.
        if (FirstMatch("""\b(\d{4})[-/](\d{2})[-/](\d{2})(?!\d)""", line) is { } m && ToInt(m[2]) is { } month && ToInt(m[3]) is { } d && ToInt(m[1]) is { } y
            && day(y, month, d, true) is { } date) return date;
        const string named = """(?i)\b(?:(?:mon|tues?|wed(?:nesday)?|thu(?:rs(?:day)?)?|fri|sat(?:urday)?|sun(?:day)?),?\s+)?(""" + MonthNames + """)\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?\b""";
        if (FirstMatch(named, line) is { } n && MonthNumber(n[1]) is { } nm && ToInt(n[2]) is { } nd)
        {
            var ny = ToInt(n[3]);
            return day(ny, nm, nd, ny is not null);
        }
        if (FirstMatch("""\b(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?\b""", line) is { } s && ToInt(s[1]) is { } a && ToInt(s[2]) is { } b)
        {
            // US month/day, unless the first number can't be a month.
            if (a > 12 && b <= 12) (a, b) = (b, a);
            if (a > 12) return null;
            var sy = ToInt(s[3]);
            return day(sy, a, b, sy is not null);
        }
        return null;
    }

    /// <summary>"3/8-21/9, 5/10-2/11" begins on 3 August, because the 21 can only be a day, and no other number says that the month comes first.</summary>
    internal static string WeeksMonthFirst(string text)
    {
        const string week = """(?<![\d/])(\d{1,2})/(\d{1,2})(\s*-\s*)(\d{1,2})/(\d{1,2})(?![\d/])""";
        var found = Matches(week, text).Select(w => FirstMatch(week, w)).Where(g => g is not null).Select(g => g!.Select(ToInt).OfType<int>().ToList()).ToList();
        if (!(found.Any(f => f[0] > 12 || f[2] > 12) && !found.Any(f => f[1] > 12 || f[3] > 12))) return text;
        return Replace(week, text, "$2/$1$3$5/$4");
    }

    /// <summary>"04/09/2026" is 4 September when another date of the timetable can only have its day first, or when the term would end before it
    /// begins. Returns the text with the month first, which is how the rest reads a date. A timetable that is new, on `day`, also has its
    /// day first when only that makes an ordinary term ("05/10/2026 - 11/12/2026"), or when neither does or both do, and its term is over the
    /// other way round, and isn't this way.</summary>
    internal static string MonthFirst(string text, DateTime? day = null)
    {
        text = WeeksMonthFirst(text);
        const string date = """(?<![\d/])(\d{1,2})/(\d{1,2})/(\d{4}|\d{2})(?![\d/])""";
        if (!Has(text, date)) return text;
        static int number(string year, string month, string d) => (ToInt(year) ?? 0) % 100 * 10_000 + (ToInt(month) ?? 0) * 100 + (ToInt(d) ?? 0);
        // A term in autumn, in winter and spring, or in summer.
        static bool isUsual((int First, int Last) term)
        {
            int first = term.First % 10_000, last = term.Last % 10_000;
            return term.First / 10_000 == term.Last / 10_000
                && (first is >= 815 and <= 1015 && last is >= 1115 and <= 1231 || first is >= 101 and <= 215 && last is >= 401 and <= 531 || first is >= 425 and <= 710 && last is >= 601 and <= 831);
        }
        var today = day is { } when ? ToInt(Stamp(when, "yyMMdd")) : null;
        var dayFirst = false;
        foreach (var written in Matches(date, text))
        {
            if (FirstMatch(date, written) is not { } m) continue;
            if ((ToInt(m[2]) ?? 0) > 12) return text;
            if ((ToInt(m[1]) ?? 0) > 12) dayFirst = true;
        }
        if (!dayFirst)
        {
            const string both = date + """\s*-\s*""" + date;
            foreach (var term in Matches(both, text))
            {
                if (FirstMatch(both, term) is not { } m) continue;
                var us = (First: number(m[3], m[1], m[2]), Last: number(m[6], m[4], m[5]));
                var other = (First: number(m[3], m[2], m[1]), Last: number(m[6], m[5], m[4]));
                if (other.First > other.Last) return text;
                if (us.First > us.Last) { dayFirst = true; continue; }
                if (isUsual(us) && !isUsual(other)) return text;
                if (today is not null && isUsual(other) && !isUsual(us)) dayFirst = true;
                else if (today is { } now && other.Last >= now && (us.Last < now || (us.First > now && other.First <= now))) dayFirst = true;
            }
        }
        return dayFirst ? Replace(date, text, "$2/$1/$3") : text;
    }

    internal const string WrittenDate = """(?:\d{4}[-/]\d{2}[-/]\d{2}(?!\d)|\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b|\b(?:""" + MonthNames + """)\.?\s+\d{1,2}(?:st|nd|rd|th)?(?:,?\s+\d{4})?\b)""";

    internal static LineDates LineDates(string line, DateTime start, List<(Span Range, List<int> Days)> days)
    {
        var places = Re("(?i)" + WrittenDate).Matches(line).Select(m => new Span(m.Index, m.Length)).ToList();
        string between(Span a, Span b) => line[a.End..b.At];
        // Without a year, a day weeks ago looks like next year's.
        DateTime? date(Span place, double? atMost = null)
        {
            var written = Sub(line, place);
            if (ExplicitDate(written, start) is not { } d || atMost is not { } limit || Has(written, """\d{4}|/\d+/""") || d <= start.AddSeconds(limit * 86_400)) return ExplicitDate(written, start);
            return d.AddYears(-1);
        }
        // "15/09/2026, 29/09/2026, 13/10/2026" are three days, and two can be the first and the last of a term.
        if (places.Count > 2 && places.Zip(places.Skip(1)).All(p => Has(between(p.First, p.Second), """(?i)^\s*(?:[,;&]|and)\s*$""")))
            return new LineDates.Days([.. places.Select(p => date(p)).OfType<DateTime>()]);
        // Two dates with nothing between them. "Sep 15 10:00, slides due Sep 29" is one lecture.
        var terms = new List<(DateTime? First, DateTime? Last)>();
        var next = 0;
        for (var i = 0; i < places.Count - 1; i++)
        {
            if (!(i >= next && Has(between(places[i], places[i + 1]), """(?i)^[\s"|,;:()-]*(?:(?:to|until|till|through|thru|(?:(?:class|course|term) )?ends?|end date)\b[\s"|,;:-]*)?$"""))) continue;
            // After the first two only what is written as a range is one.
            if (date(places[i + 1]) is not { } last || date(places[i]) is not { } first || !(terms.Count == 0 || Has(between(places[i], places[i + 1]), """^\s*-\s*$"""))) continue;
            if (first > last && !Has(Sub(line, places[i]), """\d{4}|/\d+/""")) first = first.AddYears(-1);
            if (first >= last) return new LineDates.Days([first]);
            terms.Add((first, last));
            next = i + 2;
        }
        if (terms.Count > 0) return new LineDates.Terms(terms);
        foreach (var place in places)
        {
            // The words right before it, in brackets, a field or a part of the line of their own. "starts Thu, Sep 17" says no more than "starts Sep 17".
            var before = Replace("""(?i)(?<=[a-z] )(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*\.?,?\s*$""", line[..place.At], "");
            var words = Replace("""(?s)^.*[\t|;,(]""", before, "");
            if (Has(words, """(?i)\b(?:start(?:s|ing|ed)?|begin(?:s|ning)?|began|from|since|first (?:class|day|lecture))\b[\s:]*(?:on )?$""")) return new LineDates.Terms([(date(place, 180), null)]);
            if (Has(words, """(?i)\b(?:until|till|through|thru|ends?|ending|last (?:class|day|lecture))\b[\s:]*(?:on )?$""")) return new LineDates.Terms([(null, date(place, 300))]);
            if (Has(words, """(?i)\b(?:no|not|except|skip\w*|due|exams?|tests?|finals?|mid-?terms?|quiz\w*|projects?|homework|assignments?|breaks?|holidays?|cancel\w*|off|updated|printed|moved|drop\w*|deadline)\b""")) continue;
            // The time of an exam, in a field of its own.
            if (ClockSpan(line)?.Range is { } time && time.End <= place.At && Has(line[place.End..], """(?i)^[\s,|;(]*(?:at )?(?:\d{1,2}[:.]\d\d|\d{1,2}\s*""" + DayHalf + ")")) continue;
            if (date(place) is not { } day) continue;
            // "MWF 08/24/2026" is the first day of three. "Mon, Sep 14" is one.
            (Span Range, List<int> Days)? named = null;
            for (var i = days.Count - 1; i >= 0; i--)
                if (days[i].Range.End <= place.At && !Has(between(days[i].Range, place), """[^\s,.]""")) { named = days[i]; break; }
            var first = days.Any(d => d.Days.Count > 1 && IsBesideTime(d.Range, line)) || (days.Count > 1 && places.Count == 1 && named?.Days.Count != 1);
            return first ? new LineDates.Terms([(day, null)]) : new LineDates.Days([day]);
        }
        return new LineDates.None();
    }

    internal static readonly (string Name, int Day)[] WeekdayNames =
    [
        ("thursday", 5), ("wednesday", 4), ("tuesday", 3), ("saturday", 7), ("monday", 2), ("friday", 6), ("sunday", 1),
        ("thurs", 5), ("tues", 3), ("thur", 5), ("weds", 4), ("thu", 5), ("tue", 3), ("wed", 4), ("mon", 2), ("fri", 6), ("sat", 7), ("sun", 1),
    ];

    /// <summary>Weekdays on the line, and where. "Monday", "Tue", "Mon/Wed", "Mon-Fri", glued campus codes "MWF", "TTh" and "MoWeFr", and the
    /// same with something between ("M/W/F", "M W F"). A letter alone can be a section, so it counts only next to the time or, with `alone`, in
    /// a field of its own, when the line has no other day. Days before a number can be a course or a room ("WR 121", "MW 205"), so those
    /// of "MWF 205 SCI" need the `course` of the line, and count when they are not that and the line has no other day. Where days stand `behind` every
    /// time of a list, what follows them is a room.</summary>
    internal static List<(Span Range, List<int> Days)> WeekdaySpans(string line, bool alone = true, bool underDay = false, bool behind = false, string? course = null)
    {
        if (course is not null) return FindWeekdaySpans(line, alone, underDay, behind, course);
        var answers = weekdays[(alone ? 1 : 0) + (underDay ? 2 : 0) + (behind ? 4 : 0)];
        if (!answers.Has(line, out var found)) found = answers.Keep(line, FindWeekdaySpans(line, alone, underDay, behind, null));
        return new((List<(Span Range, List<int> Days)>)found!);   // some who ask add to it
    }

    static readonly Answers<object?>[] weekdays = [new(), new(), new(), new(), new(), new(), new(), new()];

    static List<(Span Range, List<int> Days)> FindWeekdaySpans(string line, bool alone, bool underDay, bool behind, string? course)
    {
        var spans = new List<(Span Range, List<int> Days)>();
        var numbered = new List<(Span Range, List<int> Days)>();
        void add(string pattern, Func<Span, List<int>> daysOf)
        {
            foreach (Match m in Re(pattern).Matches(line))
            {
                var range = new Span(m.Index, m.Length);
                if (spans.Any(s => Intersects(s.Range, range))) continue;
                var found = daysOf(range);
                if (found.Count > 0) spans.Add((range, found));
            }
        }
        add("""(?i)(?<![a-z])mon(?:day)?s?\.?\s*(?:-|to|thru|through)\s*(?:fri|thu(?:rs?)?)(?:day)?s?(?![a-z])""", r => Has(Sub(line, r), "(?i)fri") ? [2, 3, 4, 5, 6] : [2, 3, 4, 5]);
        add("""(?<![A-Za-z])M ?- ?(?:F|Th|TH|R)(?![A-Za-z])""", r => Sub(line, r).EndsWith('F') ? [2, 3, 4, 5, 6] : [2, 3, 4, 5]);
        foreach (var (name, weekday) in WeekdayNames) add($"(?i)(?<![A-Za-z]){name}s?(?![A-Za-z])", _ => [weekday]);
        const string glued = "(?<![A-Za-z])(?:(?i:(?:Th|Tu|Sa|Su|[MTWRF]){2,})|(?:Mo|Tu|We|Th|Fr|Sa|Su){2,}|(?:MO|TU|WE|TH|FR|SA|SU){2,})(?![A-Za-z])";
        Span? time = ClockSpan(line)?.Range;
        add(glued, range =>
        {
            string token = Sub(line, range), after = line[range.End..];
            // The subjects MTH and WRT, whose number can be in the next field.
            var subject = token == token.ToUpperInvariant() && !DayWords.Contains(token);
            // "TUT" is a section and "Mr" a person.
            if (token.ToUpperInvariant() is "TUT" or "TUTR" or "RM" or "SUM" || token is "Mr" or "Mt" or "Ft" or "mt" or "ft") return [];
            var days = DecodeGlued(token);
            if (days.Count <= 1) return [];
            // Not the hour of "MWF 10:00", nor the date of "MWF 08/24/2026".
            var at = time?.At ?? -1;
            if (FirstMatch("^" + (subject ? """(?:_[A-Z])?[ \t*-]?""" : "[ -]?") + """(\d{2,4})(?![\d/]|-\d\d-)""", after) is not { } f || (at >= range.End && at <= range.End + 1)) return days;
            var number = f[1];
            if (course is not null && !course.StartsWith(token.ToUpperInvariant() + number, StringComparison.Ordinal)) numbered.Add((range, days));
            return [];
        });
        var written = spans.ToList();
        spans = [.. spans.Where(s => s.Days.Count > 1 || !IsName(s.Range, line, time, underDay))];
        // "W 6:00 PM - 8:45 PM Olin 192 Wei Sun" is on Wednesday. In "Mon BIO 101 Lab F 10:00" the letter is a section.
        var isNamed = spans.Count > 0;
        bool isLed() => spans.Any(s =>
        {
            string before = line[..s.Range.At], after = line[s.Range.End..];
            return s.Range.At < (time?.At ?? 0) && (Has(before, """^\W*$""") && !Has(after, """^ [A-Z][a-z]+ *[\t|;]""") || Has(before, """[\t|;]\s*$""") && Has(after, """^\s*[\t|;]"""));
        });
        if (isNamed)
        {
            if (time is not { } t || DaysBeside(t, [.. spans.Where(s => s.Range.At < t.At).OrderBy(s => s.Range.At)], line).Count > 0) return spans;
        }
        // "MW Jones T 9:00" and "Wed, Jones T, 9:00" are taught by T. Jones, and "Thu Nguyen F 9:00" is on Friday.
        bool isInitial(Span range)
        {
            var others = spans.Where(s => s.Range.End <= range.At).ToList();
            return Has(line[..range.At], """\b[A-Z][a-z]+,? $""") && (others.Sum(s => s.Days.Count) > 1 || others.Any(s => Has(line[s.Range.End..], """^\s*[,;|\t]""")));
        }
        const string day = "(?:Mo|Tu|We|Th|Fr|Sa|Su|TH|TU|FR|[MTWRF])";
        // Letters right before or after the time, or in a field of their own, also one between two dashes. "Lecture T/F questions" and "Smith M, T Jones" have
        // other ones.
        bool inPlace(Span range, bool fields = true)
        {
            string before = line[..range.At], after = line[range.End..];
            var ends = Has(after, """^\s*(?:$|[\t|,;])""");
            var field = ends && Has(before, """(?:^|[\t|,;])\s*$""") || Has(before, """ [-·•] $""") && Has(after, """^ [-·•] """);
            var first = time is { } a && range.End <= a.At && !Has(line[range.End..a.At], """[^\s,|;:]""");
            var last = time is { } b && b.End <= range.At && (ends || behind) && !Has(line[b.End..range.At], """[^\s,|;]""");
            return first || last || fields && field || Has(before, """(?i)^\W*(?:(?:class |meeting )?days?|when|meets)\b\W*$""");
        }
        // "Friday Hall 389" and "FTF" are no days.
        bool isDayBefore(Span d, Span range) => d.At < range.At && !Has(line[d.At..], BuildingLikeADay) && Sub(line, d) != "FTF";
        add($@"(?<![A-Za-z/&-]){day}(?:\s*[/,&+-]\s*{day})+(?![A-Za-z/&-])", range =>
        {
            var letters = Sub(line, range);
            var days = DecodeGlued(letters);
            // Behind "MWF" an "F/T" is full time, and "T/F" and "M/F" are something else as well.
            if (isNamed) return inPlace(range, false) && !(letters is "T/F" or "M/F" or "F/T" && spans.Any(s => isDayBefore(s.Range, range))) ? days : [];
            var pair = Has(letters, """^\S+(?:/| ?& ?)\S+$""") && letters is not ("T/F" or "M/F") && days[0] < days[^1];   // not the "R&W Building"
            return days.Count > 2 || pair || inPlace(range) || Has(line[..range.At], """^\W*$""") ? days : [];
        });
        if (!(isNamed || spans.Count == 0)) return spans;
        // In "MWF F2F 9:00", "MWF P/F 9:00" and "MW Sec. 2F 9:00" the F is no Friday, but in "MW/F 9:00" it is one.
        add($"(?<!F2)(?<![A-Za-z{(isNamed || underDay ? "0-9" : "")}]){day}(?: +{day})*(?![A-Za-z.])", range =>
        {
            var before = line[..range.At];
            var days = DecodeGlued(Sub(line, range));
            if (isNamed && Has(before, "[/-]$") && !spans.Any(s => s.Range.End == range.At - 1)) return [];
            if (!(inPlace(range, alone && !isNamed) && !Has(before, """(?i)\b(?:sec(?:t(?:ion)?)?|room|rm|hall|building|bldg|block|group|grp)\.?\s*$""") && (!isNamed || days.Count > 1 || !isLed() && !isInitial(range)))) return [];
            return days;
        });
        if (spans.Count > 0 || !alone) return spans;
        return numbered.Count == 0 && time is not null ? written : numbered;   // "6:00 PM, Sun, Olin Hall 177" is on Sunday all the same
    }

    /// <summary>"Friday Building" and "Monday Hall", from the start of the text</summary>
    internal const string BuildingLikeADay = """(?i)^\w+day (?:building|bldg|hall|annex|cent(?:er|re)|library|auditorium)\b""";

    /// <summary>"Wei Sun", "Sun, Wei" and "The Sun and the Stars": a word like a day in the name of a person or a class. Under a day of its own (`underDay`) a line
    /// has "Thu Nguyen" and "Friday Building" behind its time too. What stands right before the time is a day.</summary>
    internal static bool IsName(Span range, string line, Span? time, bool underDay)
    {
        string written = Sub(line, range), after = line[range.End..];
        var isLate = time is { } x && range.At >= x.End;
        var from = isLate ? time?.End ?? 0 : 0;
        var before = line[from..range.At];   // without the PM of "6:00 PM Sun"
        if (underDay && (isLate || time is null) && Has(line[range.At..], BuildingLikeADay)) return true;
        // "TR 9:00 AM - 9:50 AM Thu Nguyen", but not "Tue Thu Do"
        const string family = "(?:Nguyen|Tran|Pham|Hoang|Huynh|Phan|Vu|Vo|Dang|Bui|Ngo|Duong|Trinh|Dinh|Truong|Le|Do|Ho|Ly)";
        if (written == "Thu" && !Has(before, """(?i)\b(?:mon|tue|wed|fri)[a-z]*\W*$""")
            && (Has(after, "^ " + family + """\b(?! ?\d)""") || isLate && Has(before, """\b""" + family + " $") && !Has(after, """(?i)^\s*(?:[,/&+-]|and\b)?\s*(?:mon|tue|wed|fri|sat|sun)"""))) return true;
        // "Nguyen, Thu, MW, 9:00", "(Nguyen, Thu) Monday 9:00" and "Nguyen, Thu, 9:00, MW", but not "Tran, Thu, Fri, 9:00"
        const string days = """(?:(?i:mon|tue|wed)[a-z]*|[A-Z][a-z]+day|(?:Mo|Tu|We|Th|Fr|[MTWRF])+)\b(?!\.)""";
        if (written == "Thu" && !isLate && Has(before, """\b""" + family + ",? $")
            && (Has(after, """^\)?[\s,;|]*""" + days) || time is { } y && Has(line[y.End..], "^\"?" + """[\s,;|]*""" + days + """\s*(?:$|[\t|,;])"""))) return true;
        // So it is in one field between "|", tabs or dashes, under a day of its own, and with another field between it and the days of the time.
        if (written == "Thu" && Has(before, """\b""" + family + ", $"))
        {
            const string token = """(?:(?i:mon|tue|wed|thu|fri|sat|sun)[a-z]*|(?:Mo|Tu|We|Th|TH|Fr|Sa|Su|[MTWRF])+)""", other = token + "(?:[/&+-]" + token + ")*";
            if (underDay || !Has(after, "^ *,") && !Has(before, ",.*" + family + ", $")) return true;
            if (time is { } z && !isLate && Has(line[range.End..z.At], "^ *, (?!" + other + """\b)[^,]*\w[^,]*,(?:.*,)? *""" + other + """[\s,]*$""")) return true;
        }
        if (!(underDay && isLate || written.ToLowerInvariant() == "sun" && (isLate || written != "SUN"))) return false;
        const string name = "(?!(?i:mon|tue|wed|thu|fri|sat|sun|every|online|lec|tut|lab|sem|class|sect|room|hall|" + MonthNames + """)[a-z]*\b)(?:[A-Z](?>[A-Za-z'-]+)|[A-Z]\b\.?)""";
        // "Sun, Wei", but not the "Sun, Calculus, 9:00" that begins a line, nor "Sun, MATH 101"
        if ((isLate || time is null || Has(before, """\w""")) && Has(after, "^, " + name + """(?! ?\d)""")) return true;
        if (underDay && isLate && Has(after, "^ " + name + """(?! ?\d)""")) return true;
        if (time is { } t && range.End <= t.At && !Has(line[range.End..t.At], """[^\s,|;:]""")) return false;
        return Has(before, """(?:^|[^\w'-])""" + name + (underDay && isLate ? ",? $" : " $")) && !Has(after, """(?i)^\s*(?:[,/&+-]|and\b)?\s*(?:mon|tue|wed|thu|fri|sat)""");
    }

    /// <summary>The days beside a time of the line, when there are any. What stands elsewhere is something else then: the R of "M 6:00 PM - 8:45 PM HUM 130, Roe, R",
    /// the building of "TR 9:00 AM - 9:50 AM Friday 132", a time zone (MT) or a way of teaching (FTF).</summary>
    internal static List<(Span Range, List<int> Days)> DaysOfTime(List<(Span Range, List<int> Days)> all, string line)
    {
        if (all.Count <= 1) return all;
        // "Friday Building 399" is a place where the line has its days elsewhere, also right behind them: "Tue Friday Building 399". In "Monday and Friday Hall 12"
        // and "Tuesday Thursday Library 186" it is one of them.
        var spans = all.Where(s => !Has(line[s.Range.At..], BuildingLikeADay)
            || Has(line[..s.Range.At], """(?i)\b(?:(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*,? *(?:[,/&]|\band\b) *|[a-z]+day )$""")).ToList();
        var sorted = spans.OrderBy(s => s.Range.At).ToList();
        var found = new List<(Span Range, List<int> Days)>();
        foreach (var time in ClockSpans(line))
        {
            var more = DaysBeside(time, sorted, line).Where(n => !found.Any(o => o.Range == n.Range)).ToList();
            found.AddRange(more);
        }
        return found.Count == 0 ? spans : found;
    }

    /// <summary>The days right before one time of the line, or else right after it. "Mon, Wed and Fri" go together, and "FTF", "MW" in two fields don't.</summary>
    internal static List<(Span Range, List<int> Days)> DaysBeside(Span time, List<(Span Range, List<int> Days)> sorted, string line)
    {
        bool touch(Span a, Span b, bool together)
        {
            if (a.End > b.At) return false;
            var gap = line[a.End..b.At];
            return Has(gap, """(?i)^(?:[\s,|;:&/+().-]|\b(?:and|at|from|to|weekly|every)\b)*$""") && (together || Has(gap, "[,&/+]|and"));
        }
        var run = new List<(Span Range, List<int> Days)>();
        var next = time;
        // The "T" before a field with "Friday Building", or behind "(Sun)", goes with no other day.
        bool isNext((Span Range, List<int> Days) span)
        {
            if (run.Count == 0) return true;
            var last = run[^1];
            var (a, b) = last.Range.At < span.Range.At ? (last.Range, span.Range) : (span.Range, last.Range);
            return last.Days.Count == 1 && span.Days.Count == 1
                && ((a.Length > 2) == (b.Length > 2) || !Has(line[a.End..b.At], """[\t|;()]"""));
        }
        foreach (var span in Enumerable.Reverse(sorted).Where(s => s.Range.End <= time.At))
        {
            if (!touch(span.Range, next, isNext(span))) break;
            run.Add(span);
            next = span.Range;
        }
        // "Fri Olsen", "Friday, A." and "Sun" behind a time can be who teaches there, and "(Wed online)" and "Thu lab" are remarks. "Mon, HUM 200" and "Mon Olin
        // Hall 200" are a day.
        bool isPerson(Span day)
        {
            var after = line[day.End..];
            if (Has(line[..day.At], """\($""") || Has(after, """^ (?!(?:and|in|at|to|on|from|until|till|by|every|weekly|starting|beginning|with)\b)[a-z]""")) return true;
            const string other = "mon|tue|wed|thu|fri|sat|sun|and|online|remote|zoom|staff|lec|tut|lab|sem|class|sect";
            if (!(day.Length > 2 && !Has(after, """^,? (?:[A-Z][\w'.-]* )?(?i:""" + RoomNames + """)\b"""))) return false;
            return Sub(line, day).ToLowerInvariant() == "sun" || Has(after, "^,? (?!(?i:" + other + """)[a-z]*\b)[A-Z](?:[a-z'-]|\.|,|$)""");
        }
        // In "MATH 151 F 9:00-9:50 MWF" the F is a section, unless the days go with another time. MT can be the zone of the time, FTF is face to face, and TH over
        // a number a building.
        if (run.Count == 1 && run[0].Range.Length == 1)
        {
            var i = sorted.FindIndex(s => s.Range.At >= time.End);
            if (i >= 0 && sorted[i] is var behind && behind.Range.Length > 1 && touch(time, behind.Range, true)
                && Sub(line, behind.Range) is not ("MT" or "FTF" or "FT") && !Has(line[behind.Range.At..], """^TH\s*[\t|,;]\s*\d""")
                && (behind.Days.Count > 1 || !isPerson(behind.Range)) && !ClockSpans(line).Any(c => touch(behind.Range, c, true))) run = [];
        }
        if (run.Count == 0)
        {
            next = time;
            foreach (var span in sorted.Where(s => s.Range.At >= time.End))
            {
                if (!touch(next, span.Range, isNext(span))) break;
                run.Add(span);
                next = span.Range;
            }
        }
        return run;
    }

    /// <summary>"MWF" right before or after a date or a time. With a date, the FT of "BUS7001 Strategy (FT)" and the room "MW 2001" are no days.</summary>
    internal static bool IsBesideTime(Span range, string line)
    {
        const string clock = """(?i)(?:\d[:.]\d\d\s*(?:""" + DayHalf + """)?|\d\s*""" + DayHalf + """|\d[-/]\d{2,4})""";
        return Has(line[..range.At], clock + """[\s,|;]*$""")
            || Has(line[range.End..], """(?i)^[\s,|;:.]*(?:\d{1,2}[:.]\d\d|\d{1,2}\s*""" + DayHalf + """|\d{1,4}[-/]\d|(?:""" + MonthNames + """)\b)""");
    }

    internal static List<int> DecodeGlued(string token)
    {
        var found = new List<int>();
        var rest = token;
        while (rest.Length > 0)
        {
            var two = (rest.Length > 2 ? rest[..2] : rest).ToLowerInvariant();
            var d = two switch { "mo" => 2, "tu" => 3, "we" => 4, "th" => 5, "fr" => 6, "sa" => 7, "su" => 1, _ => 0 };
            if (d > 0)
            {
                found.Add(d);
                rest = rest[2..];
            }
            else
            {
                var one = char.ToLowerInvariant(rest[0]) switch { 'm' => 2, 't' => 3, 'w' => 4, 'r' => 5, 'f' => 6, _ => 0 };
                if (one > 0) found.Add(one);
                rest = rest[1..];
            }
        }
        return found;
    }

    /// <summary>The line is only a weekday heading ("Monday", "Mon/Wed/Fri"), so the lines under it use that day.</summary>
    internal static List<int>? WeekdayHeading(string line)
    {
        if (StartTime(line) is not null || ExplicitDate(line, DateTime.Now) is not null) return null;
        var spans = WeekdaySpans(line, alone: false);
        if (!(spans.Count > 0 && Blanked(line, spans.Select(s => s.Range)).Count(char.IsLetter) <= 1)) return null;
        return [.. spans.SelectMany(s => s.Days).Distinct()];
    }

    internal static string Blanked(string line, IEnumerable<Span> ranges, string mark = " ")
    {
        var s = line.ToCharArray();
        foreach (var r in ranges) s.AsSpan(r.At, r.Length).Fill(mark[0]);
        return new string(s);
    }

    /// <summary>The hour as the clock says it, or null. `ap` is "am" or "pm" as written, `endAP` that of the end of the range.</summary>
    internal static Hm? Clock(int hour, int minute, string? ap, int? endHour, string? endAP)
    {
        if (minute is < 0 or >= 60 || hour is < 0 or > 23) return null;
        static string? marker(string? s)
        {
            if (string.IsNullOrEmpty(s)) return null;
            var t = s.ToLowerInvariant().Replace(".", "");
            if (t.StartsWith('p')) return "pm";
            if (t.StartsWith('a')) return "am";
            return null;
        }
        var h = hour;
        var mark = marker(ap);
        if (mark is null && marker(endAP) is { } endMark && endHour is { } eh && h <= 12)
        {
            // "2:00-3:00 PM" is both PM; "11:00-1:00 PM" and "11:00-12:15 PM" leave 11 in the morning; "12:00-1:00 PM" stays noon.
            if (endMark == "pm" && h < 12 && h <= eh && eh != 12) mark = "pm";
            else if (endMark == "am" && (h == 12 || h == 6)) mark = "am";
        }
        if (mark is not null)
        {
            // "14:00 PM" says it twice.
            if (!(h is >= 0 and <= 12 || (mark == "pm" && h < 24))) return null;
            if (mark == "pm" && h < 12) h += 12;
            if (mark == "am" && h == 12) h = 0;
        }
        else if (h is >= 1 and <= 6)
        {
            // A timetable row "1:00" under a 9:00 is 1pm. 7:00 is left alone: it may be a morning class.
            h += 12;
        }
        return new Hm(h, minute);
    }

    /// <summary>What begins before this is in the next 14 days.</summary>
    internal static DateTime InTwoWeeks(DateTime? now = null) => (now ?? DateTime.Now).Date.AddDays(14);

    internal static (DateTime Begin, DateTime End) ScheduleWindow(DateTime start, DateTime? lastDay = null)
    {
        var begin = start.Date - ReminderUntil;
        var end = InTwoWeeks(start);
        if (lastDay is { } l)
        {
            var after = l.Date.AddDays(1);
            if (after < end) end = after;
        }
        return (begin, end);
    }

    internal static List<ClassSlot> InWindow(IEnumerable<ClassSlot> slots, DateTime start, DateTime? lastDay = null)
    {
        var w = ScheduleWindow(start, lastDay);
        return [.. slots.Where(s => s.Start >= w.Begin && s.Start < w.End)];
    }

    internal static List<ClassSlot> Dedupe(IEnumerable<ClassSlot> slots)
    {
        var seen = new Dictionary<string, ClassSlot>(StringComparer.Ordinal);
        foreach (var s in slots)
        {
            if (seen.TryGetValue(s.Key, out var old))
            {
                if (old.Room.Length == 0 && s.Room.Length > 0) seen[s.Key] = s;
            }
            else seen[s.Key] = s;
        }
        return [.. seen.Values.OrderBy(s => s.Start)];
    }

    internal static DateTime? AtTime(DateTime day, Hm t) => t.H is >= 0 and <= 23 && t.M is >= 0 and <= 59 ? day.Date.AddHours(t.H).AddMinutes(t.M) : null;

    internal static List<DateTime> Occurrences(int weekday, Hm time, DateTime start, DateTime? lastDay = null)
    {
        var w = ScheduleWindow(start, lastDay);
        var day = start.Date;
        var found = new List<DateTime>();
        while (day < w.End)
        {
            if ((int)day.DayOfWeek + 1 == weekday && AtTime(day, time) is { } t && t >= w.Begin && t < w.End) found.Add(t);
            day = day.AddDays(1);
        }
        return found;
    }

    internal static readonly string[] DayNames = ["", "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];

    internal static string WeekdayName(int day) => DayNames[day];
}

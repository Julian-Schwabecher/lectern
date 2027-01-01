// A reader for calendar files (RFC 5545): events, their repeats and their time zones. What it cannot make sense of
// is left out, so one bad event does not take the timetable with it.
using System.Globalization;
using System.Text;

namespace Lectern.Core;

/// <summary>One time an event takes place, in the local time it was asked for. End is null when the file gives none.
/// Repeats: it is of a series. Endless: that series has no last time. Written: the clock as the file has it, which stays
/// when this PC moves to another time zone.</summary>
public sealed record IcsOccurrence(DateTime Start, DateTime? End, string Summary, string Location, string Status, string Uid,
    bool AllDay, bool Repeats, bool Endless, DateTime Written);

public sealed class IcsCalendar
{
    /// <summary>No file or rule may make Lectern work or remember without end.</summary>
    const int MostEvents = 20_000, MostOfOne = 5_000, MostPeriods = 40_000;

    readonly List<Event> _events = [];

    sealed class Event
    {
        public string Uid = "", Summary = "", Location = "", Status = "";
        public Moment Start = null!;
        public TimeSpan? Length;
        public Rule? Rule;
        public List<Moment> Extra = [];
        public List<Moment> Except = [];
        public Moment? Replaces;
    }

    /// <summary>A time as written: the clock of a zone. Zone null is the clock of this PC.</summary>
    sealed record Moment(DateTime Wall, Zone? Zone, bool DateOnly)
    {
        public DateTime Utc(TimeZoneInfo local) => Zone?.Utc(Wall) ?? SystemZone.Utc(Wall, local);
    }

    abstract class Zone
    {
        public abstract DateTime Utc(DateTime wall);
    }

    sealed class UtcZone : Zone
    {
        public override DateTime Utc(DateTime wall) => DateTime.SpecifyKind(wall, DateTimeKind.Utc);
    }

    sealed class SystemZone(TimeZoneInfo zone) : Zone
    {
        public override DateTime Utc(DateTime wall) => Utc(wall, zone);

        public static DateTime Utc(DateTime wall, TimeZoneInfo zone)
        {
            wall = DateTime.SpecifyKind(wall, DateTimeKind.Unspecified);
            // The hour that the clocks skip in spring counts as the one after it.
            if (zone.IsInvalidTime(wall)) wall = wall.AddHours(1);
            // The hour that they repeat in autumn is the first of the two.
            var offset = zone.IsAmbiguousTime(wall) ? zone.GetAmbiguousTimeOffsets(wall).Max() : zone.GetUtcOffset(wall);
            return DateTime.SpecifyKind(wall - offset, DateTimeKind.Utc);
        }
    }

    /// <summary>A zone that only the file knows, from its VTIMEZONE.</summary>
    sealed class FileZone(List<(DateTime Start, TimeSpan From, TimeSpan To, Rule? Rule, List<DateTime> Extra)> parts) : Zone
    {
        /// <summary>The onsets that count for the times of a year. A term asks for the same few hundreds of times.</summary>
        readonly Dictionary<int, List<(DateTime At, TimeSpan To, bool Ruled)>> _years = [];

        public override DateTime Utc(DateTime wall)
        {
            if (!_years.TryGetValue(wall.Year, out var onsets))
                _years[wall.Year] = onsets = [.. parts.SelectMany(part => (part.Rule is null ? part.Extra.Prepend(part.Start)
                    : part.Rule.Walls(part.Start, new DateTime(wall.Year, 1, 1).AddYears(-2), new DateTime(wall.Year, 12, 31, 23, 59, 59), null))
                    .Select(at => (at, part.To, part.Rule is not null)))];
            DateTime? latest = null;
            var offset = parts.MinBy(p => p.Start).From;
            // Only the onsets of the last two years matter, however long ago the rule began.
            var from = wall.AddYears(-2);
            foreach (var (at, to, ruled) in onsets)
                if (at <= wall && (!ruled || at >= from) && (latest is null || at > latest)) (latest, offset) = (at, to);
            return DateTime.SpecifyKind(wall - offset, DateTimeKind.Utc);
        }
    }

    enum Frequency { Daily, Weekly, Monthly, Yearly, Unknown }

    sealed class Rule
    {
        public Frequency Freq = Frequency.Unknown;
        public int Interval = 1;
        public int? Count;
        public Moment? Until;
        public List<(int Nth, DayOfWeek Day)> ByDay = [];
        public List<int> ByMonthDay = [], ByMonth = [], BySetPos = [];
        public DayOfWeek WeekStart = DayOfWeek.Monday;

        /// <summary>The wall times of the rule from `after` to `before`, the first being `start`. `past` says that a time is
        /// behind the rule's UNTIL.</summary>
        public IEnumerable<DateTime> Walls(DateTime start, DateTime after, DateTime before, Func<DateTime, bool>? past)
        {
            var count = 0;
            var given = 0;
            if (Allowed(start)) yield return start;
            if (Freq == Frequency.Unknown) yield break;
            count = 1;
            for (var period = 0; period < MostPeriods; period++)
            {
                List<DateTime> days;
                DateTime first;
                try { (first, days) = Period(start, period); }
                catch (ArgumentOutOfRangeException) { yield break; }
                if (first > before) yield break;
                days.Sort();
                if (BySetPos.Count > 0)
                    days = [.. BySetPos.Select(p => p > 0 ? p - 1 : days.Count + p).Where(i => i >= 0 && i < days.Count).Distinct().Order().Select(i => days[i])];
                foreach (var day in days)
                {
                    var wall = day.Date + start.TimeOfDay;
                    if (wall <= start) continue;
                    if (Count is { } most && count >= most || past?.Invoke(wall) == true || wall > before) yield break;
                    count++;
                    if (wall < after) continue;
                    if (++given > MostOfOne) yield break;
                    yield return wall;
                }
            }

            // The start is the first time even when the rule would not give it.
            bool Allowed(DateTime wall) => wall >= after && wall <= before;
        }

        (DateTime First, List<DateTime> Days) Period(DateTime start, int n)
        {
            var step = checked(n * Interval);
            switch (Freq)
            {
                case Frequency.Daily:
                {
                    var day = start.Date.AddDays(step);
                    var fits = (ByMonth.Count == 0 || ByMonth.Contains(day.Month)) && (ByMonthDay.Count == 0 || IsMonthDay(day))
                        && (ByDay.Count == 0 || ByDay.Any(d => d.Day == day.DayOfWeek));
                    return (day, fits ? [day] : []);
                }
                case Frequency.Weekly:
                {
                    var week = start.Date.AddDays(-(((int)start.DayOfWeek - (int)WeekStart + 7) % 7)).AddDays(7L * step);
                    IEnumerable<DayOfWeek> days = ByDay.Count > 0 ? ByDay.Select(d => d.Day).Distinct() : [start.DayOfWeek];
                    return (week, [.. days.Select(d => week.AddDays(((int)d - (int)WeekStart + 7) % 7))
                        .Where(d => ByMonth.Count == 0 || ByMonth.Contains(d.Month))]);
                }
                case Frequency.Monthly:
                {
                    var month = new DateTime(start.Year, start.Month, 1).AddMonths(step);
                    return (month, ByMonth.Count == 0 || ByMonth.Contains(month.Month) ? InMonth(month, start.Day) : []);
                }
                default:
                {
                    var year = new DateTime(checked(start.Year + step), 1, 1);
                    if (ByMonth.Count == 0 && ByDay.Count > 0 && ByMonthDay.Count == 0)
                        return (year, Weekdays(year, year.AddYears(1)));
                    IEnumerable<int> months = ByMonth.Count > 0 ? ByMonth : ByMonthDay.Count > 0 ? Enumerable.Range(1, 12) : [start.Month];
                    return (year, [.. months.Distinct().Where(m => m is >= 1 and <= 12).SelectMany(m => InMonth(new DateTime(year.Year, m, 1), start.Day))]);
                }
            }
        }

        bool IsMonthDay(DateTime day) =>
            ByMonthDay.Any(d => (d > 0 ? d : DateTime.DaysInMonth(day.Year, day.Month) + 1 + d) == day.Day);

        List<DateTime> InMonth(DateTime month, int ownDay)
        {
            var length = DateTime.DaysInMonth(month.Year, month.Month);
            if (ByMonthDay.Count > 0)
                return [.. Enumerable.Range(0, length).Select(i => month.AddDays(i))
                    .Where(d => IsMonthDay(d) && (ByDay.Count == 0 || ByDay.Any(b => b.Day == d.DayOfWeek)))];
            if (ByDay.Count > 0) return Weekdays(month, month.AddMonths(1));
            return ownDay <= length ? [month.AddDays(ownDay - 1)] : [];
        }

        /// <summary>BYDAY within a month or year: every such weekday, or the nth from its start or end.</summary>
        List<DateTime> Weekdays(DateTime from, DateTime to)
        {
            var found = new HashSet<DateTime>();
            foreach (var (nth, day) in ByDay)
            {
                var all = new List<DateTime>();
                for (var d = from.AddDays(((int)day - (int)from.DayOfWeek + 7) % 7); d < to; d = d.AddDays(7)) all.Add(d);
                if (nth == 0) found.UnionWith(all);
                else if (Math.Abs(nth) <= all.Count) found.Add(all[nth > 0 ? nth - 1 : all.Count + nth]);
            }
            return [.. found];
        }
    }

    // MARK: reading

    sealed record Property(string Name, Dictionary<string, string> Parameters, string Value);

    sealed class Component(string name)
    {
        public readonly string Name = name;
        public readonly List<Property> Properties = [];
        public readonly List<Component> Parts = [];
        public Property? First(string property) => Properties.FirstOrDefault(p => p.Name == property);
    }

    public static IcsCalendar Parse(string text)
    {
        var root = Tree(text);
        var calendar = new IcsCalendar();
        var defined = new Dictionary<string, Component>(StringComparer.Ordinal);
        foreach (var zone in All(root, "VTIMEZONE"))
            if (zone.First("TZID") is { } id) defined.TryAdd(id.Value, zone);
        var zones = new Dictionary<string, Zone?>(StringComparer.Ordinal);
        foreach (var part in All(root, "VEVENT"))
        {
            if (calendar._events.Count >= MostEvents) break;
            try
            {
                if (ReadEvent(part, Zoned) is { } read) calendar._events.Add(read);
            }
            catch (Exception e) when (e is FormatException or ArgumentException or OverflowException) { }
        }
        return calendar;

        Zone? Zoned(string id)
        {
            if (zones.TryGetValue(id, out var known)) return known;
            return zones[id] = System(id) is { } system ? new SystemZone(system)
                : defined.TryGetValue(id, out var own) ? Defined(own) : null;
        }
    }

    static IEnumerable<Component> All(Component part, string name) =>
        part.Parts.SelectMany(p => p.Name == name ? [p] : All(p, name));

    static Component Tree(string text)
    {
        var root = new Component("");
        var open = new Stack<Component>();
        open.Push(root);
        foreach (var line in Unfold(text))
        {
            if (Split(line) is not { } property) continue;
            if (property.Name == "BEGIN")
            {
                var part = new Component(property.Value.Trim().ToUpperInvariant());
                // Events don't hold events: one that never ended must not take the next one with it.
                if (part.Name == "VEVENT" && open.Any(p => p.Name == "VEVENT")) while (open.Pop().Name != "VEVENT") { }
                open.Peek().Parts.Add(part);
                // Nothing in a calendar lies deeper. A file of BEGINs alone must not run the stack out.
                if (open.Count < 16) open.Push(part);
            }
            else if (property.Name == "END")
            {
                var name = property.Value.Trim().ToUpperInvariant();
                if (open.Any(p => p.Name == name)) while (open.Pop().Name != name) { }
            }
            else open.Peek().Properties.Add(property);
        }
        return root;
    }

    static IEnumerable<string> Unfold(string text)
    {
        var line = new StringBuilder();
        foreach (var raw in text.TrimStart('\uFEFF').Replace("\r\n", "\n").Replace('\r', '\n').Split('\n'))
        {
            if (raw.StartsWith(' ') || raw.StartsWith('\t'))
            {
                if (line.Length < 100_000) line.Append(raw, 1, raw.Length - 1);
                continue;
            }
            if (line.Length > 0) yield return line.ToString();
            line.Clear().Append(raw);
        }
        if (line.Length > 0) yield return line.ToString();
    }

    /// <summary>NAME;PARAMETER="a:b";OTHER=c:value. A colon or semicolon in quotes ends nothing.</summary>
    static Property? Split(string line)
    {
        var quoted = false;
        var pieces = new List<string>();
        var from = 0;
        for (var i = 0; i < line.Length; i++)
        {
            var c = line[i];
            if (c == '"') quoted = !quoted;
            else if (!quoted && c is ';' or ':')
            {
                pieces.Add(line[from..i]);
                from = i + 1;
                if (c != ':') continue;
                var parameters = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                foreach (var piece in pieces.Skip(1))
                    if (piece.IndexOf('=') is var at and > 0) parameters[piece[..at]] = piece[(at + 1)..].Trim().Trim('"');
                return new(pieces[0].Trim().ToUpperInvariant(), parameters, line[from..]);
            }
        }
        return null;
    }

    static string Unescape(string value)
    {
        var text = new StringBuilder(value.Length);
        for (var i = 0; i < value.Length; i++)
        {
            if (value[i] == '\\' && i + 1 < value.Length) text.Append(value[++i] is 'n' or 'N' ? ' ' : value[i]);
            else text.Append(value[i] switch { '–' or '—' or '−' => '-', '\u00a0' => ' ', var c => c });
        }
        return text.ToString().Trim();
    }

    static Event? ReadEvent(Component part, Func<string, Zone?> zone)
    {
        if (part.First("DTSTART") is not { } begins || Time(begins, begins.Value, zone) is not { } start) return null;
        string Text(string name) => part.First(name) is { } p ? Unescape(p.Value) : "";
        var read = new Event { Start = start, Uid = Text("UID"), Summary = Text("SUMMARY"), Location = Text("LOCATION"), Status = Text("STATUS").ToUpperInvariant() };
        if (part.First("DTEND") is { } ends && Time(ends, ends.Value, zone) is { } end)
            read.Length = end.Utc(TimeZoneInfo.Utc) - start.Utc(TimeZoneInfo.Utc);
        else if (part.First("DURATION") is { } lasts) read.Length = Duration(lasts.Value);
        if (read.Length is { } length && (length < TimeSpan.Zero || length > TimeSpan.FromDays(366))) read.Length = null;
        if (part.First("RRULE") is { } rule) read.Rule = ReadRule(rule.Value, start, zone);
        foreach (var property in part.Properties)
        {
            if (property.Name is not ("RDATE" or "EXDATE")) continue;
            var list = property.Name == "RDATE" ? read.Extra : read.Except;
            // A period, "start/end" or "start/duration", counts by its start.
            foreach (var value in property.Value.Split(',').Take(MostOfOne))
                if (Time(property, value.Split('/')[0], zone) is { } moment) list.Add(moment);
        }
        if (part.First("RECURRENCE-ID") is { } replaces) read.Replaces = Time(replaces, replaces.Value, zone);
        return read;
    }

    static Moment? Time(Property property, string value, Func<string, Zone?> zone)
    {
        value = value.Trim();
        var culture = CultureInfo.InvariantCulture;
        if (value.Length == 8 && DateTime.TryParseExact(value, "yyyyMMdd", culture, DateTimeStyles.None, out var day))
            return Sane(day) ? new(day, null, true) : null;
        var utc = value.EndsWith('Z');
        if (utc) value = value[..^1];
        if (!DateTime.TryParseExact(value, ["yyyyMMdd'T'HHmmss", "yyyyMMdd'T'HHmm"], culture, DateTimeStyles.None, out var wall) || !Sane(wall)) return null;
        return new(wall, utc ? new UtcZone() : property.Parameters.TryGetValue("TZID", out var id) ? zone(id) : null, false);

        // Outlook starts its zones in 1601. Near the ends of what a date can be the sums break.
        static bool Sane(DateTime t) => t.Year is >= 1601 and <= 2999;
    }

    /// <summary>A zone this computer knows, by its IANA or Windows name, also behind a prefix such as "/mozilla.org/x/".</summary>
    static TimeZoneInfo? System(string id)
    {
        var pieces = id.Trim().Split('/', StringSplitOptions.RemoveEmptyEntries);
        for (var from = 0; from < pieces.Length; from++)
        {
            var name = string.Join('/', pieces[from..]);
            if (from > 0 && !name.Contains('/')) break;
            if (TimeZoneInfo.TryFindSystemTimeZoneById(name, out var zone)) return zone;
        }
        return null;
    }

    static FileZone? Defined(Component zone)
    {
        var parts = new List<(DateTime, TimeSpan, TimeSpan, Rule?, List<DateTime>)>();
        foreach (var part in zone.Parts.Where(p => p.Name is "STANDARD" or "DAYLIGHT").Take(50))
        {
            if (part.First("DTSTART") is not { } begins || Time(begins, begins.Value, _ => null) is not { } start
                || Offset(part.First("TZOFFSETFROM")?.Value) is not { } from || Offset(part.First("TZOFFSETTO")?.Value) is not { } to) continue;
            var rule = part.First("RRULE") is { } r ? ReadRule(r.Value, start, _ => null) : null;
            var extra = part.Properties.Where(p => p.Name == "RDATE").SelectMany(p => p.Value.Split(',').Select(v => Time(p, v, _ => null)?.Wall))
                .OfType<DateTime>().ToList();
            parts.Add((start.Wall, from, to, rule, extra));
        }
        return parts.Count > 0 ? new FileZone(parts) : null;
    }

    static TimeSpan? Offset(string? value)
    {
        value = value?.Trim();
        if (value is not { Length: 5 or 7 } || value[0] is not ('+' or '-') || !int.TryParse(value[1..], NumberStyles.None, CultureInfo.InvariantCulture, out var n)) return null;
        if (value.Length == 5) n *= 100;
        var offset = new TimeSpan(n / 10000, n / 100 % 100, n % 100);
        return offset > TimeSpan.FromHours(18) ? null : value[0] == '-' ? -offset : offset;
    }

    /// <summary>"P1DT2H30M", "P2W" or "PT0H120M".</summary>
    static TimeSpan? Duration(string value)
    {
        long number = 0, seconds = 0;
        var time = false;
        foreach (var c in value.Trim().TrimStart('+').ToUpperInvariant())
        {
            if (char.IsAsciiDigit(c)) { number = checked(number * 10 + (c - '0')); continue; }
            if (c == 'T') { time = true; continue; }
            if (c == 'P') continue;
            long unit = c switch { 'W' => 604800, 'D' => 86400, 'H' => 3600, 'M' when time => 60, 'S' => 1, _ => -1 };
            if (unit < 0) return null;
            seconds = checked(seconds + number * unit);
            number = 0;
        }
        return seconds < 400L * 86400 ? TimeSpan.FromSeconds(seconds) : null;
    }

    static Rule ReadRule(string value, Moment start, Func<string, Zone?> zone)
    {
        var rule = new Rule();
        foreach (var piece in value.Trim().ToUpperInvariant().Split(';'))
        {
            var at = piece.IndexOf('=');
            if (at < 0) continue;
            var (key, said) = (piece[..at], piece[(at + 1)..]);
            List<int> Numbers() => [.. said.Split(',').Select(n => int.TryParse(n, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var v) ? v : 0)
                .Where(v => v is not 0 and > -367 and < 367)];
            switch (key)
            {
                case "FREQ":
                    rule.Freq = said switch { "DAILY" => Frequency.Daily, "WEEKLY" => Frequency.Weekly, "MONTHLY" => Frequency.Monthly, "YEARLY" => Frequency.Yearly, _ => Frequency.Unknown };
                    break;
                case "INTERVAL": rule.Interval = int.TryParse(said, out var i) && i > 0 ? Math.Min(i, 10_000) : 1; break;
                case "COUNT": rule.Count = int.TryParse(said, out var c) && c > 0 ? c : null; break;
                case "UNTIL":
                    // A date alone takes its whole day. A clock time without Z is in the event's zone.
                    if (Time(new("UNTIL", [], said), said, zone) is { } until)
                        rule.Until = until.DateOnly ? until with { Wall = until.Wall.AddDays(1).AddSeconds(-1), Zone = start.Zone }
                            : until.Zone is null ? until with { Zone = start.Zone } : until;
                    break;
                case "BYDAY":
                    foreach (var day in said.Split(','))
                    {
                        if (day.Length < 2 || Weekday(day[^2..]) is not { } weekday) continue;
                        rule.ByDay.Add((int.TryParse(day[..^2], NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var nth) ? nth : 0, weekday));
                    }
                    break;
                case "BYMONTHDAY": rule.ByMonthDay = Numbers(); break;
                case "BYMONTH": rule.ByMonth = Numbers(); break;
                case "BYSETPOS": rule.BySetPos = Numbers(); break;
                case "WKST": rule.WeekStart = Weekday(said) ?? DayOfWeek.Monday; break;
                // Rules by the number of the day or week in the year are too rare to get right. Only the start is kept.
                case "BYYEARDAY" or "BYWEEKNO": return new Rule();
            }
        }
        return rule;

        static DayOfWeek? Weekday(string s) => s switch
        {
            "SU" => DayOfWeek.Sunday, "MO" => DayOfWeek.Monday, "TU" => DayOfWeek.Tuesday, "WE" => DayOfWeek.Wednesday,
            "TH" => DayOfWeek.Thursday, "FR" => DayOfWeek.Friday, "SA" => DayOfWeek.Saturday, _ => null,
        };
    }

    // MARK: expanding

    /// <summary>Every time an event takes place with its start from `from` up to `to`, in the clock of `local`. Cancelled
    /// and all-day events are in it, marked; excluded and replaced times of a series are not.</summary>
    public IReadOnlyList<IcsOccurrence> Occurrences(DateTime from, DateTime to, TimeZoneInfo local)
    {
        var found = new List<IcsOccurrence>();
        var replaced = _events.Where(e => e.Replaces is not null && e.Uid.Length > 0)
            .ToLookup(e => e.Uid, e => e.Replaces!.Utc(local));
        foreach (var e in _events)
        {
            if (found.Count >= MostEvents * 5) break;
            var repeats = e.Replaces is not null || e.Rule is not null || e.Extra.Count > 0;
            var endless = e.Rule is { Count: null, Until: null, Freq: not Frequency.Unknown };
            void Add(DateTime utc, bool allDay, DateTime wall)
            {
                var start = allDay ? wall : TimeZoneInfo.ConvertTimeFromUtc(utc, local);
                if (start < from || start >= to) return;
                // An end equal to the start is a deadline, and no end at all says nothing.
                DateTime? end = e.Length is not { } length ? null
                    : allDay ? wall + length : TimeZoneInfo.ConvertTimeFromUtc(utc + length, local);
                found.Add(new(start, end, e.Summary, e.Location, e.Status, e.Uid, allDay, repeats, endless, wall));
            }
            try
            {
                if (e.Replaces is not null || (e.Rule is null && e.Extra.Count == 0))
                {
                    Add(e.Start.Utc(local), e.Start.DateOnly, e.Start.Wall);
                    continue;
                }
                var gone = e.Except.Where(x => !x.DateOnly).Select(x => x.Utc(local)).Concat(replaced[e.Uid]).ToList();
                var goneDays = e.Except.Where(x => x.DateOnly).Select(x => x.Wall.Date).ToHashSet();
                var seen = new HashSet<DateTime>();
                void One(DateTime wall, Moment like)
                {
                    var utc = (like with { Wall = wall }).Utc(local);
                    if (!seen.Add(utc) || goneDays.Contains(wall.Date) || gone.Any(g => Math.Abs((g - utc).TotalSeconds) < 90)) return;
                    Add(utc, e.Start.DateOnly, wall);
                }
                // A day on either side covers any difference between the event's zone and this one.
                Func<DateTime, bool>? past = e.Rule?.Until is { } until ? wall => (e.Start with { Wall = wall }).Utc(local) > until.Utc(local) : null;
                if (e.Rule is null) One(e.Start.Wall, e.Start);
                else
                    foreach (var wall in e.Rule.Walls(e.Start.Wall, Shift(from, -2), Shift(to, 2), past)) One(wall, e.Start);
                foreach (var extra in e.Extra) One(extra.Wall, extra);
            }
            catch (Exception x) when (x is ArgumentException or OverflowException) { }
        }
        return found;

        static DateTime Shift(DateTime t, int days) =>
            t < DateTime.MinValue.AddDays(3) || t > DateTime.MaxValue.AddDays(-3) ? t : t.AddDays(days);
    }
}

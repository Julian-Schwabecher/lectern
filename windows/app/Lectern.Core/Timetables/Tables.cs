// Calendar events as the codes of other shapes need them, and tables: CSV, grids from a spreadsheet, JSON and HTML
// (schedule.swift, unfoldICS … stripHTML; main.swift, calendarSlots and eventSlot).
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>An event as the calendar has it. The dates come from Ics.cs; this is what reading its title needs.</summary>
internal sealed record CalendarEvent
{
    public string Summary { get; set; } = "";
    public string Location { get; set; } = "";
    public string Rrule { get; set; } = "";
}

internal static partial class TimetableText
{
    internal static string UnfoldICS(string text)
    {
        var lines = new List<StringBuilder>();
        foreach (var s in NormalizeSchedule(text).Split('\n'))
        {
            if ((s.StartsWith(' ') || s.StartsWith('\t')) && lines.Count > 0) lines[^1].Append(s, 1, s.Length - 1);
            else lines.Add(new StringBuilder(s));
        }
        return string.Join("\n", lines);
    }

    internal static string IcsUnescape(string s)
    {
        var @out = new StringBuilder(s.Length);
        var esc = false;
        foreach (var ch in s)
        {
            if (esc) { @out.Append(ch is 'n' or 'N' ? '\n' : ch); esc = false; }
            else if (ch == '\\') esc = true;
            else @out.Append(ch);
        }
        return @out.ToString();
    }

    internal static (string Key, Dictionary<string, string> Params, string Value) SplitICSProperty(string line)
    {
        // Not the colon in TZID="(UTC+00:00) Dublin, Edinburgh, Lisbon, London".
        var quoted = false;
        var colon = -1;
        for (var i = 0; i < line.Length && colon < 0; i++)
        {
            if (line[i] == '"') quoted = !quoted;
            if (line[i] == ':' && !quoted) colon = i;
        }
        if (colon < 0) colon = line.IndexOf(':');
        if (colon < 0) return (line.ToUpperInvariant(), [], "");
        var value = IcsUnescape(line[(colon + 1)..]);
        var bits = line[..colon].Split(';', StringSplitOptions.RemoveEmptyEntries);
        var @params = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var b in bits.Skip(1))
        {
            var kv = b.Split('=', 2, StringSplitOptions.RemoveEmptyEntries);
            if (kv.Length == 2) @params[kv[0].ToUpperInvariant()] = kv[1];
        }
        return ((bits.Length > 0 ? bits[0] : "").ToUpperInvariant(), @params, value);
    }

    internal static List<CalendarEvent> CalendarEvents(string text)
    {
        var @out = new List<CalendarEvent>();
        foreach (var part in UnfoldICS(text).Split("BEGIN:VEVENT").Skip(1))
        {
            // The reminder of an event has a title of its own.
            var block = Replace("(?s)BEGIN:VALARM.*?END:VALARM", part.Split("END:VEVENT")[0]);
            var e = new CalendarEvent();
            foreach (var raw in block.Split('\n', StringSplitOptions.RemoveEmptyEntries))
            {
                var p = SplitICSProperty(raw);
                switch (p.Key)
                {
                    case "SUMMARY": e.Summary = p.Value; break;
                    case "LOCATION": e.Location = p.Value.Replace("\\", ""); break;
                    case "RRULE": e.Rrule = p.Value; break;
                }
            }
            @out.Add(e);
        }
        return @out;
    }

    /// <summary>A class read from a title that could be something else, when it is, whether it repeats, and which slots it gave.</summary>
    internal sealed record Unsure(string Course, DateTime Start, bool Repeats, int From, int To);

    /// <summary>Without "UA 1234", a flight, and "FIFA 2026": a class comes every week or many times, and the number of an unknown one is not the hour, nor the year.
    /// "COMP 2011 group project" goes too, and the lectures of COMP2011 stay.</summary>
    internal static List<ClassSlot> WithoutStrangers(List<ClassSlot> slots, List<Unsure> unsure)
    {
        var strangers = new HashSet<int>();
        foreach (var found in unsure.GroupBy(u => u.Course, StringComparer.Ordinal))
        {
            var number = string.Concat(found.Key.SkipWhile(char.IsLetter));
            var odd = !Subjects.Contains(string.Concat(found.Key.TakeWhile(char.IsLetter))) && found.Any(u =>
                number == u.Start.ToString("HHmm", CultureInfo.InvariantCulture)
                    || !u.Repeats && Math.Abs((long)(int.TryParse(number, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var n) ? n : 0) - u.Start.Year) < 2);
            if (odd || found.Count() == 1 && !found.First().Repeats)
                foreach (var e in found)
                    for (var i = e.From; i < e.To; i++) strangers.Add(i);
        }
        return [.. slots.Where((_, i) => !strangers.Contains(i))];
    }

    internal static List<List<string>> CsvTable(string text)
    {
        var sample = text.Length > 4000 ? text[..4000] : text;
        var delim = sample.Count(c => c == '\t') > sample.Count(c => c == ',') ? '\t' : ',';
        var rows = new List<List<string>>();
        var row = new List<string>();
        var field = new StringBuilder();
        var quotes = false;
        var i = 0;
        void EndRow()
        {
            row.Add(field.ToString());
            field.Clear();
            if (row.Any(f => TrimSpaces(f).Length > 0)) rows.Add(row);
            row = [];
        }
        while (i < text.Length)
        {
            var c = text[i];
            if (c == '\r' && i + 1 < text.Length && text[i + 1] == '\n')
            {
                // One character on the Mac, which is neither of the two that end a row.
                field.Append("\r\n"); i += 2; continue;
            }
            if (quotes)
            {
                if (c == '"')
                {
                    if (i + 1 < text.Length && text[i + 1] == '"') { field.Append('"'); i += 1; }
                    else quotes = false;
                }
                else field.Append(c);
            }
            else if (c == '"') quotes = true;
            else if (c == delim) { row.Add(field.ToString()); field.Clear(); }
            else if (c is '\n' or '\r') EndRow();
            else field.Append(c);
            i += 1;
        }
        if (field.Length > 0 || row.Count > 0) EndRow();
        return rows;
    }

    /// <summary>A table whose cells are in quotes, as one line for each row: a cell can hold a comma or a new line. Any other text stays as it is.</summary>
    internal static string TableRows(string text)
    {
        if (!(Has(text, """(?m)(?:^|[,\t])"[^"\n]*"(?:[,\t]|$)""") && text.Count(c => c == '"') % 2 == 0)) return text;
        return string.Join("\n", CsvTable(text).Select(row => string.Join("\t", row.Select(f => f.Replace("\n", " ")))));
    }

    /// <summary>A table whose heading has a column for the course behind others ("Day", "Time", "Room", "Class"), with that column in front, because the first
    /// code on a line is the class. Any other text stays as it is.</summary>
    internal static string CourseFirst(string text)
    {
        string[] courses = ["course", "class", "code", "course code", "class code", "course number", "module", "module code"];
        string[] others = ["day", "days", "time", "times", "start", "start time", "room", "location", "building", "where", "when", "days & times", "days and times"];
        if (!Has(text, """(?i)[,\t][^\w,\t\n]*(?:course|class|code|module)\b""")) return text;
        var rows = CsvTable(text);
        static string Name(string cell) => TrimSpaces(cell.ToLowerInvariant());
        var top = rows.FindIndex(row =>
        {
            var names = row.Select(Name).ToList();
            return names.Count > 2 && !courses.Contains(names[0]) && names.Any(courses.Contains) && names.Any(others.Contains);
        });
        if (top < 0) return text;
        var place = rows[top].FindIndex(c => courses.Contains(Name(c)));
        if (place < 0) return text;
        return string.Join("\n", rows.Select((cells, i) =>
        {
            List<string> row = [.. cells];
            if (i > top && row.Count == rows[top].Count && Has(row[place], """[A-Za-z]{2}[^A-Za-z]{0,2}\d"""))
            {
                var course = row[place];
                row.RemoveAt(place);
                row.Insert(0, course);
            }
            return string.Join("\t", row).Replace("\n", " ");
        }));
    }

    internal sealed class WeekBlock { public int Day; public string Text = ""; public string Hours = ""; public int Row; }

    /// <summary>A weekly grid from a spreadsheet or a web page, with the days over its columns and the hours in front of its rows, or the other way round, as one
    /// line for each class ("Monday 9:00 MATH 1300 SCI 205"). Without hours in front, what stands under a day follows it ("Monday", "MATH101 9:00-9:50").
    /// null for any other text.</summary>
    internal static string? WeekTable(string text)
    {
        static int? Day(string cell) => WeekdayToken(Replace("""(?i)\d+(?:st|nd|rd|th)?\b|\b(?:""" + MonthNames + """)\b|[/.,]""", cell, ""));
        List<List<string>> rows = [.. CsvTable(text).Select(r => r.Select(c => TrimSpaces(Replace("""\s+""", c, " "))).ToList())];
        static bool IsHour(string cell) => ClockSpan(cell) != null && !Has(cell, "[A-Za-z]{3}");
        static string Two(int v) => v.ToString("00", CultureInfo.InvariantCulture);
        var top = rows.FindIndex(row => row.Count(IsHour) > 2 && row.Count(c => c.Length > 0 && !IsHour(c)) < 2);
        if (top >= 0)
        {
            var lines = new List<string>();
            foreach (var row in rows.Skip(top + 1).Where(r => r.Count == rows[top].Count))
            {
                if (rows[top].Zip(row).Where(p => !IsHour(p.First) && Day(p.Second) != null).Select(p => Day(p.Second)).FirstOrDefault() is not { } day) continue;
                var i = 0;
                while (i < row.Count)
                {
                    // The second hour of a class has its name again.
                    var from = i;
                    while (i + 1 < row.Count && row[i + 1] == row[from]) i += 1;
                    if (IsHour(rows[top][from]) && row[from].Length > 0 && ClockSpan(rows[top][from])?.Start is { } first)
                    {
                        var end = EndTime(rows[top][i]) is { } e ? $" - {e.H}:{Two(e.M)}" : "";
                        lines.Add($"{WeekdayName(day)} {first.H}:{Two(first.M)}{end} {row[from]}");
                    }
                    i += 1;
                }
            }
            return lines.Count == 0 ? null : string.Join("\n", lines);
        }
        top = rows.FindIndex(row => row.Count(c => Day(c) != null) > 2 && row.Count(c => c.Length > 0 && Day(c) == null) < 2);
        if (top < 0) return null;
        List<int?> days = [.. rows[top].Select(Day)];
        var below = rows.Skip(top + 1).ToList();
        var under = below.Where(r => r.Count == days.Count).ToList();
        var above = rows.Take(top).SelectMany(r => r).ToList();
        // "Monday, Wednesday, Friday" over a list is no table, nor under the last time of one, with "Aug 24, 2026 - Dec 11, 2026" or "MATH 151, CHEM 121, PHYS 110"
        // under it.
        bool HasCode(List<string> cells) => cells.Any(c => CourseCode(c, new Dictionary<string, string>()) != null);
        static bool HasHour(List<string> cells) => cells.Any(c => ClockSpan(c) != null);
        if (!(under.Count > 0 && (text.Contains('\t') || under.Count * 2 > below.Count && !(above.Any(c => EndTime(c) != null) && HasCode(above) && !under.Any(r => HasCode(r) && HasHour(r)))))) return null;
        if (!under.Any(row => days.Zip(row).Any(p => p.First == null && ClockSpan(p.Second) != null)))
            return string.Join("\n\n", Enumerable.Range(0, days.Count).Where(i => days[i] != null)
                .Select(i => string.Join("\n", [WeekdayName(days[i]!.Value), .. under.Select(r => r[i]).Where(c => c.Length > 0)])));
        var blocks = new List<WeekBlock>();
        var hours = "";
        for (var i = top + 1; i < rows.Count; i++)
        {
            var row = rows[i];
            // A cell over several rows is missing in the later ones of a copied page, and then the others are not under their days.
            if (row.Count != days.Count) continue;
            var label = days.Zip(row).Where(p => p.First == null && ClockSpan(p.Second) != null).Select(p => p.Second).FirstOrDefault();
            var before = hours;
            if (label != null) hours = label;
            foreach (var (dayOf, cell) in days.Zip(row))
            {
                if (cell.Length == 0 || dayOf is not { } day) continue;
                if (blocks.FindLastIndex(b => b.Day == day && b.Row == i - 1) is var last and >= 0 && (label == null || blocks[last].Text == cell))
                {
                    // The room under its class, or the second hour of a class.
                    blocks[last].Row = i;
                    if (label == null) { blocks[last].Text += " " + cell; continue; }
                    if (!(ClockSpan(blocks[last].Hours)?.Start is { } first && ClockSpan(before)?.Start is { } was && ClockSpan(hours)?.Start is { } now)) continue;
                    // Rows without an end are as long as the way to the next.
                    var end = EndTime(hours) is { } e ? Minutes(e) : 2 * Minutes(now) - Minutes(was);
                    blocks[last].Hours = $"{first.H}:{Two(first.M)} - {end / 60}:{Two(end % 60)}";
                }
                else if (ClockSpan(cell) != null || hours.Length > 0) blocks.Add(new WeekBlock { Day = day, Text = cell, Hours = ClockSpan(cell) == null ? hours : "", Row = i });
            }
        }
        return string.Join("\n", blocks.Select(b => $"{WeekdayName(b.Day)} {b.Hours} {b.Text}"));
    }

    /// <summary>A table with bars between its cells, as Markdown has it, with tabs. null for any other text.</summary>
    internal static string? BarTable(string text)
    {
        if (!text.Contains('|')) return null;
        return string.Join("\n", text.Split('\n').Where(l => !Has(l, """^[\s|:-]*--[\s|:-]*$""")).Select(line => Replace("""\|\s*$|^\s*\|""", line, "").Replace("|", "\t")));
    }

    internal static int? Column(List<string> header, string[] names) => header.FindIndex(names.Contains) is var at and >= 0 ? at : null;

    internal static List<ClassSlot>? ParseCSV(string text, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes, IReadOnlyList<EventName>? events = null)
    {
        var rows = CsvTable(text);
        if (rows.Count == 0 || rows[0].Count < 2) return null;
        var keys = rows[0].Select(k => TrimSpaces(k.ToLowerInvariant())).ToList();
        if (Column(keys, ["subject", "summary", "title", "course", "class", "name", "code"]) is not { } titleCol) return null;
        // One row for a whole term, with its days: the dates are only its first and its last. Such rows are read as lines.
        if (Column(keys, ["days", "meeting days", "weekdays", "days of week", "meeting pattern", "meeting patterns", "days & times", "days and times"]) != null) return null;
        var dateCol = Column(keys, ["start date", "date", "day"]);
        var timeCol = Column(keys, ["start time", "time"]);
        var startCol = Column(keys, ["start", "datetime", "start datetime"]);
        var endCol = Column(keys, ["end time", "end"]);
        var roomCol = Column(keys, ["location", "room", "where"]);
        var kindCol = Column(keys, ["kind", "type"]);
        var allDayCol = Column(keys, ["all day event", "all day", "all-day"]);
        static string Cell(List<string> row, int? i) => i is { } at && at < row.Count ? TrimSpaces(row[at]) : "";
        var @out = new List<ClassSlot>();
        var unsure = new List<Unsure>();
        var dated = false;
        events ??= [];
        foreach (var row in rows.Skip(1))
        {
            var allDay = Cell(row, allDayCol).ToLowerInvariant();
            if (allDay is "true" or "yes" or "1") continue;
            var title = Cell(row, titleCol);
            var kindWord = Cell(row, kindCol);
            var room = Cell(row, roomCol);
            var whenText = string.Join(" ", new[] { Cell(row, dateCol), Cell(row, timeCol), Cell(row, startCol) }.Where(s => s.Length > 0));
            if (FlexibleDate(whenText, start) is not { } when) continue;
            dated = true;
            // The title is matched as a calendar title ("Calc TUT") before the looser line parser, so a section
            // word isn't mistaken for a weekday code.
            var titled = string.Join(" ", new[] { title, kindWord }.Where(s => s.Length > 0));
            if (MeetingKind(titled) == "skip") continue;
            string course, kind, className, meetRoom;
            if (ClassMeeting(titled, nicknames) is { } m)
                (course, kind, className, meetRoom) = (m.Course, m.Kind, m.ClassName, room);
            else if (Meeting($"{titled} {room}", room.Length == 0 ? null : titled, nicknames, classes) is { } found)
            {
                (course, kind, className, meetRoom) = (found.Course, found.Kind, found.ClassName, found.Room);
                // A column called Course says what it has.
                if (!found.Sure && keys[titleCol] is not ("course" or "class" or "code")) unsure.Add(new(found.Course, when, false, @out.Count, @out.Count + 1));
            }
            else if (EventSlot(when, titled, room, events) is { } slot) { @out.Add(slot); continue; }
            else continue;
            var where = meetRoom.Length == 0 ? room : meetRoom;
            var until = Cell(row, endCol);
            var last = EndTime(whenText) == null ? until : "";
            // "2026-09-14T09:50:00-04:00" is a time by itself.
            var end = Has(until, """\dT\d""") ? FlexibleDate(until, start) : SlotEnd(when, last.Length == 0 ? whenText : $"{whenText}-{last}", when);
            @out.Add(new ClassSlot(when, course, kind, where, className, end));
        }
        // A table of a week has a day and no date in each row.
        return dated ? WithoutStrangers(@out, unsure) : null;
    }

    /// <summary>What the Mac's ISO8601DateFormatter reads: a zone is needed, and what stands behind it is not looked at.</summary>
    internal static DateTime? IsoDate(string s)
    {
        var m = Re("""^(\d{4})-(\d{1,2})-(\d{1,2})T(\d{1,2}):(\d{1,2}):(\d{1,2})(Z|[+-]\d\d(?::?\d\d)?)""").Match(s);
        if (!m.Success) return null;
        int N(int g) => int.Parse(m.Groups[g].Value, CultureInfo.InvariantCulture);
        var written = m.Groups[7].Value;
        var offset = TimeSpan.Zero;
        if (written != "Z")
        {
            var digits = written[1..].Replace(":", "");
            offset = new TimeSpan(int.Parse(digits[..2], CultureInfo.InvariantCulture), digits.Length > 2 ? int.Parse(digits[2..], CultureInfo.InvariantCulture) : 0, 0);
            if (written[0] == '-') offset = -offset;
        }
        try
        {
            var there = new DateTimeOffset(N(1), N(2), N(3), N(4), N(5), N(6), offset);
            return DateTime.SpecifyKind(TimeZoneInfo.ConvertTime(there, Zone).DateTime, DateTimeKind.Unspecified);
        }
        catch (ArgumentException) { return null; }
    }

    internal static DateTime? FlexibleDate(string text, DateTime start)
    {
        var s = TrimSpaces(text);
        if (s.Contains('T'))
        {
            if (s.Contains('+') || s.EndsWith('Z') || Has(s, """T\d{2}:\d{2}:\d{2}-"""))
                if (IsoDate(s) is { } d) return d;
            // "2026-10-22T14:00:00" has no timezone. The day and the clock are local.
            var m = Re("""^(\d{1,4})-(\d{1,2})-(\d{1,2})T *(\d{1,2}):(\d{1,2})(?::(\d{1,2}))?$""").Match(s);
            if (m.Success)
            {
                int N(int g) => m.Groups[g].Success ? int.Parse(m.Groups[g].Value, CultureInfo.InvariantCulture) : 0;
                if (N(1) >= 1 && N(2) is >= 1 and <= 12 && N(3) >= 1 && N(3) <= DateTime.DaysInMonth(N(1), N(2)) && N(4) < 24 && N(5) < 60 && N(6) < 60)
                {
                    var local = new DateTime(N(1), N(2), N(3), N(4), N(5), N(6), DateTimeKind.Unspecified);
                    if (!Zone.IsInvalidTime(local)) return local;
                }
            }
        }
        if (!(ExplicitDate(s, start) is { } day && StartTime(s) is { } t)) return null;
        return AtTime(day, t);
    }

    internal static List<ClassSlot>? ParseJSONSchedule(string text, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes, IReadOnlyList<EventName>? events = null)
    {
        JsonDocument doc;
        try { doc = JsonDocument.Parse(text.TrimStart('\uFEFF'), new JsonDocumentOptions { MaxDepth = 512 }); }
        catch (JsonException) { return null; }
        using var _ = doc;
        static List<JsonElement>? Objects(JsonElement e) =>
            e.ValueKind == JsonValueKind.Array && e.EnumerateArray().All(i => i.ValueKind == JsonValueKind.Object) ? [.. e.EnumerateArray()] : null;
        var items = Objects(doc.RootElement)
            ?? (doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty("items", out var list) ? Objects(list) : null);
        if (items == null) return null;
        var calendarShaped = items.Any(i => i.TryGetProperty("start", out var s) && s.ValueKind == JsonValueKind.Object);
        if (calendarShaped) return CalendarSlots(items, nicknames, events);
        var @out = new List<ClassSlot>();
        var unsure = new List<Unsure>();
        events ??= [];
        foreach (var e in items)
        {
            var course = JsonText(e, "course") ?? JsonText(e, "class") ?? "";
            var kind = JsonText(e, "kind") ?? JsonText(e, "type") ?? "";
            var title = JsonText(e, "title") ?? JsonText(e, "summary") ?? "";
            var room = TrimSpaces(JsonText(e, "room") ?? JsonText(e, "location") ?? "");
            var startText = JsonText(e, "start") ?? "";
            if (FlexibleDate(startText, start) is not { } when) continue;
            var line = $"{title} {course} {kind} {room}";
            if (Meeting(line, room.Length == 0 ? null : $"{title} {course} {kind}", nicknames, classes) is { } meet)
            {
                if (!meet.Sure && course.Length == 0) unsure.Add(new(meet.Course, when, false, @out.Count, @out.Count + 1));
                var endText = JsonText(e, "end") ?? "";
                var end = endText.Length == 0 ? null : FlexibleDate(endText, start);
                @out.Add(new ClassSlot(when, meet.Course, meet.Kind, meet.Room.Length == 0 ? room : meet.Room, meet.ClassName, end));
            }
            else if (EventSlot(when, title.Length == 0 ? line : title, room, events) is { } slot) @out.Add(slot);
        }
        return WithoutStrangers(@out, unsure);
    }

    /// <summary>The text under a name, or null when it is not there or is no text.</summary>
    internal static string? JsonText(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    /// <summary>Calendar events (Google's API items: summary, location, status, start.dateTime) → the classes to remind about. A title that is a
    /// nickname alone, or plus "Lecture"/"Lec", is a lecture; the nickname plus "Tut"/"Tutorial" a tutorial; anything else, all-day and cancelled
    /// events aren't. A title that names a known one-off event is kept as that event.</summary>
    internal static List<ClassSlot> CalendarSlots(IReadOnlyList<JsonElement> items, IReadOnlyList<Nickname> nicknames, IReadOnlyList<EventName>? events = null)
    {
        events ??= [];
        var @out = new List<ClassSlot>();
        static string? Time(JsonElement e, string name) => e.TryGetProperty(name, out var v) ? JsonText(v, "dateTime") : null;
        foreach (var e in items)
        {
            if (JsonText(e, "status") == "cancelled") continue;
            if (JsonText(e, "summary") is not { } summary || Time(e, "start") is not { } startText || IsoDate(startText) is not { } start) continue;
            var title = TrimSpaces(summary);
            var room = TrimSpaces(JsonText(e, "location") ?? "");
            var end = Time(e, "end") is { } endText ? IsoDate(endText) : null;
            if (ClassMeeting(title, nicknames) is { } m) @out.Add(new ClassSlot(start, m.Course, m.Kind, room, m.ClassName, end));
            else if (EventSlot(start, title, room, events) is { } slot) @out.Add(slot with { End = end });
        }
        return [.. @out.OrderBy(s => s.Start)];
    }

    /// <summary>A calendar title that is a known event, or that event's name followed by more words. The events come longest first.</summary>
    internal static string? EventMeeting(string title, IReadOnlyList<EventName> events)
    {
        var folded = TrimSpaces(Replace("""\s+""", LibraryNames.Nfc(title), " "));
        if (folded.Length == 0) return null;
        var lower = folded.ToLowerInvariant();
        return events.FirstOrDefault(e =>
        {
            var w = e.Word.ToLowerInvariant();
            return lower == w || lower.StartsWith(w + " ", StringComparison.Ordinal) || lower.StartsWith(w + ",", StringComparison.Ordinal) || lower.StartsWith(w + ":", StringComparison.Ordinal);
        })?.Name;
    }

    internal static ClassSlot? EventSlot(DateTime start, string title, string room, IReadOnlyList<EventName> events) =>
        EventMeeting(title, events) is { } name ? new ClassSlot(start, name, "event", room, name) : null;

    internal static string StripHTML(string s)
    {
        var t = s;
        t = Replace("""(?is)<script\b[^>]*>.*?</script>""", t);
        t = Replace("""(?is)<style\b[^>]*>.*?</style>""", t);
        // Source newlines between table cells would otherwise split a row into one field per line.
        t = t.Replace("\r\n", "\n").Replace("\n", " ");
        t = Replace("""(?i)</\s*(?:td|th)\s*>""", t, " ");
        t = Replace("""(?i)<\s*(?:br|p|div|tr|li|h[1-6])\b[^>]*>""", t, "\n");
        t = Replace("""(?i)</\s*(?:p|div|tr|li|h[1-6])\s*>""", t, "\n");
        t = Replace("""<[^>]+>""", t);
        foreach (var (k, v) in new[] { ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&#160;", " "), ("&mdash;", "—") })
            t = t.Replace(k, v);
        return t;
    }
}

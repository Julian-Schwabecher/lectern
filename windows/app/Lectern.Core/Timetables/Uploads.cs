// Whatever a file held, read as classes (schedule.swift, parseUploadedSchedule … timetableText). Windows keeps its table
// differently from the Mac, so nothing here knows of corrections, and it reads calendar files with Ics.cs.
using System.Globalization;

namespace Lectern.Core;

internal static partial class TimetableText
{
    /// <summary>Whatever the file held, as the classes to remind about in the 14 days from `start`, or through `lastDay` if that is sooner.
    /// A start of classes still ahead opens that window on the first day.</summary>
    internal static List<ClassSlot> ParseUploadedSchedule(string text, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
        IReadOnlyList<OcrBox>? boxes = null, Picture? image = null, DateTime? lastDay = null, DateTime? firstDay = null, IReadOnlyList<EventName>? events = null) =>
        ParseUpload(new UploadedText(text), GridText(boxes ?? [], image, classes), start, nicknames, classes, lastDay, firstDay, events);

    // "Fall 2026", "Semester 1", "2026/27": only a term, a week or a year. The repeated groups here and in `FrameLine` take each part once, or a
    // line of dots before "100 points" would be tried in every way there is.
    const string Term = """(?:(?:fall|winter|spring|summer|autumn|semester|sem|term|trimester|quarter|session|year|week|ay|sy|first|second|third)\b(?: \d{1,2}\b)?|\d(?:st|nd|rd|th)\b|20\d\d\b(?: ?[-/–] ?(?:20)?\d\d\b)?)""";
    internal const string TermWords = "(?>(?:" + Term + "[ ,/()–-]*)+)";

    /// <summary>"© 2026 Example University" and "Printed on 9/14/2026": the foot of a page.</summary>
    const string PageFoot = """(?:copyright\W*)?(?:©|\(c\) ?20\d\d).*|copyright\W*20\d\d.*|.*\ball rights reserved\b.*|(?:last )?(?:updated|modified|generated|printed|exported)(?: on| at)?[ :]*(?:(?:mon|tue|wed|thu|fri|sat|sun)\w*,? )?(?:\d|(?:"""
        + MonthNames + """)\b).*""";

    /// <summary>A line over or under a whole timetable that says nothing about its classes: "Fall 2026", "My schedule", "Student ID 1234567", "Total credits: 15",
    /// "Page 1 of 1", "Print".</summary>
    internal const string FrameLine = """(?i)^\W*(?:"""
        + TermWords + "|" + PageFoot + "|" + """class of 20\d\d""" + "|"
        + """(?:[\w.'’-]+ ){0,5}(?:schedules?|timetables?|time table)(?:[ :–-]+(?:(?:for|of) .+|""" + TermWords + "))?" + "|"
        + "(?:" + TermWords + """)(?:[\w'’-]+ ){0,3}(?:schedule|timetable)""" + "|"
        + """(?=.*\d)(?>(?:(?:total|registered|enrolled|attempted|earned|number|of|semester|term|current|cumulative|overall|max(?:imum)?|min(?:imum)?|scheduled|credits?|hours?|hrs?|units?|gpa|classes|courses?|load)\b(?>\W*)|\d(?>[\d.]*)(?>\W*))+)""" + "|"
        + """.*\b(?:student|matric\w*|registration|reg)\b.{0,12}\b(?:id|no|number|nbr)\b.*|(?:id|net ?id|uid)\b\W*(?:\d{5,}|[a-z]\w+)""" + "|"
        + """(?:name|student|program(?:me)?|major|minor|degree|level|college|faculty|school|department|dept|advis[oe]r|status|term|semester|year|e-?mail|phone|tel|grade|version|release)(?: name)?\s*:.*""" + "|"
        + """(?:page )?\d{1,2}(?: ?(?:of|/) ?\d{1,2})?""" + "|" + """\S+@\S+\.\w+|powered by .*""" + "|"
        + """print(?:er)?(?:[ -]friendly)?(?: (?:this )?(?:page|schedule|version|view))?|(?:back|return|go|skip)(?: to .*)?|(?:save|export|download|subscribe|share)(?: .{1,30})?|add to .*calendar.*""" + "|"
        + """close|done|ok|cancel|log ?(?:out|off)|sign ?(?:out|off)|home|(?:main )?menu|help|next|prev(?:ious)?|search|settings|feedback|submit|refresh|(?:expand|collapse|show|view) (?:all|more|less)""" + "|"
        + """(?:terms|conditions)(?: of (?:use|service))?|privacy(?: (?:policy|notice|statement))?|accessibility|contact(?: us)?"""
        + """)\W*$""";

    /// <summary>"9/14/26, 3:12 PM My Class Schedule": when a browser printed the page, and its title.</summary>
    const string PrintedAt = """(?i)^\W*(?:\d+ (?:of|/) \d+ )?(?:(?:mon|tues?|wed(?:nes)?|thu(?:rs)?|fri|sat(?:ur)?|sun)(?:day)?,? )?(?:\d{1,2}[/.-]\d{1,2}[/.-](?:20)?\d\d|20\d\d-\d\d-\d\d|(?:""" + MonthNames
        + """)\.? \d{1,2},? 20\d\d|\d{1,2} (?:""" + MonthNames + """)\.?,? 20\d\d)(?:,| at)? \d{1,2}:\d\d(?::\d\d)?(?: ?[ap]\.?m\b\.?)?(.*)$""";

    /// <summary>A timetable without the lines around it and between its pages. Its first and its last line say what stands where in it: "Total credits: 15" under the
    /// last time would be a room, and with it the code of a class under another time.</summary>
    internal static string WithoutFrame(string text)
    {
        static string Alone(string pattern) => $"(?i)^\\W*(?:{pattern})\\W*$";
        static bool HasCode(string line) =>
            Has(Replace("(?i)(?:" + MonthNames + """|fall|winter|spring|summer|autumn|sem|term|year|of|ay|sy)\W*20\d\d|\b(?:student|matric\w*|registration|reg)\b.{0,12}\b(?:id|no|number|nbr)\b\W*\w+|https?://\S+""", line),
                """\b[A-Za-z]{2,8}[ -]?\d{3,4}[A-Z]?\b""");
        // "1/2" and "2/2" are the pages of a list that has its days. "14/9" and "9/14" are days themselves.
        const string number = """^\W*(\d{1,2}) ?/ ?(\d{1,2})\W*$""";
        var all = text.Split('\n').ToList();
        var pages = all.Select(l => FirstMatch(number, l)?.Select(ToInt).OfType<int>().ToList()).OfType<List<int>>().ToList();
        var arePages = pages.Select(p => p[1]).Distinct().Count() == 1 && pages.All(p => p[0] <= p[1] && p[1] < 10)
            && all.Any(l => !Has(l, number) && (WeekdaySpans(l).Count > 0 || Has(l, "(?i)" + WrittenDate)));
        // "Schedule for Monday, September 14" gives the day of what follows, and "Calculus (3 credits) MWF 9:00" is a class.
        bool IsFrame(string line) =>
            IsFrameLine(line) && !HasCode(line) && (arePages || !Has(line, number))
                && (Has(line, Alone(PageFoot + """|(?:page )?\d{1,2}(?: ?(?:of|/) ?\d{1,2})?""")) || ClockSpan(line) == null && WeekdaySpans(line).Count == 0 && !Has(line, "(?i)" + WrittenDate));
        // It has a class, a day or a time.
        bool IsPart(string line) => !IsFrame(line) && (ClockSpan(line) != null || WeekdaySpans(line).Count > 0 || HasCode(line));
        // The foot of a page is nothing of a class anywhere: "Page 1 of 2", or the page's address and perhaps its title.
        bool IsFoot(string line)
        {
            if (Has(line, Alone(PageFoot))) return !HasCode(line);
            if (Has(line, """(?i)\bpage \d+ ?(?:of|/) ?\d+\b""")) return !IsPart(line);
            if (!Has(line, """(?i)https?://\S+(?: \d+/\d+)?\s*$|^\W*about:blank\b""") || Has(line, "(?i)zoom|teams|meet|webex|online")) return false;
            var title = Replace("""(?i)(?:https?://|about:blank)\S*(?: \d+/\d+)?""", line);
            return !Has(title, """\w""") || IsFrame(title);
        }
        var lines = all.Where(l => !IsFoot(l)).ToList();
        // When it was printed is no class: one such line, and on every page, over a schedule, or on top as a browser writes it.
        var printed = lines.Where(l => Has(l, PrintedAt)).ToList();
        if (printed.Count > 0 && printed.Distinct(StringComparer.Ordinal).Count() == 1 && lines.Count(l => ClockSpan(l) != null) > printed.Count + 1)
        {
            var line = printed[0];
            var title = Replace(PrintedAt, line, "$1");
            var isOnTop = Has(line, """\d, \d{1,2}:\d\d""") && lines.FirstOrDefault(l => Has(l, """\w""")) == line;
            if (!HasCode(title) && (printed.Count > 1 || isOnTop || !Has(title, """\w""") || IsFrameLine(title))) lines.RemoveAll(l => l == line);
        }
        int first = lines.FindIndex(IsPart), last = lines.FindLastIndex(IsPart);
        if (first < 0 || last < 0) return text;
        var list = lines.GetRange(first, last - first + 1);
        var over = lines.GetRange(0, first);
        // "CS 2028" under "Class of 2028" is what someone studies.
        if (over.Select(l => FirstMatch("""(?i)^\W*class of (20\d\d)\W*$""", l)?[1]).FirstOrDefault(y => y != null) is { } year && list.Count > 1
            && Has(list[0], $"^\\W*[A-Za-z]{{2,8}}[ -]?{year}\\W*$")) list.RemoveAt(0);
        // "14620" and "15-112" over the first class are of it, and so is "1." where "2." is over the second.
        const string rowNumber = """^\W*\d{1,2}[.)]?\W*$""";
        var areNumbered = list.Any(l => Has(l, rowNumber));
        bool IsKept(string line) => Has(line, rowNumber) ? areNumbered : !Has(line, "[A-Za-z/]");
        // The next page has the same head, up to the last line of this kind: a class can come again too.
        var heads = over.Select(l => IsFrame(l) && !IsKept(l) && !Has(l, Alone(TermWords))).ToList();
        if (heads.Contains(true))
        {
            var i = 1;
            while (i < list.Count)
            {
                var same = over.Zip(list.Skip(i)).TakeWhile(p => p.First == p.Second).Count();
                var end = same == 0 ? -1 : heads.LastIndexOf(true, same - 1);
                if (end >= 0) list.RemoveRange(i, end + 1); else i++;
            }
        }
        // "Name: Calculus I" is a class where "Name: Physics" follows.
        static string Label(string line) => line.Contains(':') ? TrimSpaces(line[..line.IndexOf(':')]).ToLowerInvariant() : "";
        var labels = list.Select(Label).Where(l => l.Length > 0).ToHashSet(StringComparer.Ordinal);
        // "Example University" and "Jane Doe" over "Fall 2026 Class Schedule" are nothing of the first class, whose name stands under that.
        var top = over.FindLastIndex(l => IsFrame(l) && !list.Contains(l) && Has(l, """(?i)\b(?:schedules?|timetables?|student (?:id|no|number))\b"""));
        var isNamedUnder = (top + 1 < over.Count || HasCode(list[0]))
            && !(top > 0 && top + 1 < over.Count && Has(over[top - 1], ColumnName) && Has(over[top + 1], ColumnName));     // "Module", "Class Schedule", "Where"
        return string.Join("\n", over.Skip(isNamedUnder ? top + 1 : 0).Where(l => !IsFrame(l) || labels.Contains(Label(l)) || IsKept(l))
            .Concat(list)
            .Concat(lines.Skip(last + 1).Where(l => !IsFrame(l) || labels.Contains(Label(l)))));
    }

    /// <summary>`ParseUploadedSchedule` for a text that is read for more than one start.</summary>
    internal static List<ClassSlot> ParseUpload(UploadedText text, string? grid, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
        DateTime? lastDay = null, DateTime? firstDay = null, IReadOnlyList<EventName>? events = null)
    {
        if (StandIns(text, grid, start, nicknames, classes, events) is not { } lent)
            return ReadUpload(text, grid, start, nicknames, classes, lastDay, firstDay, events);
        return lent.Read(text, grid, start, nicknames, classes, lastDay, firstDay);
    }

    /// <summary>The same for a timetable whose codes are all usual ones.</summary>
    static List<ClassSlot> ReadUpload(UploadedText text, string? grid, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
        DateTime? lastDay, DateTime? firstDay, IReadOnlyList<EventName>? events)
    {
        start = ScheduleAnchor(start, firstDay);
        if (grid != null)
        {
            var gridSlots = Dedupe(InWindow(ParseLoose(grid, start, nicknames, classes, lastDay), start, lastDay));
            if (gridSlots.Count > 0) return gridSlots;
        }
        var plain = text.Plain;
        List<ClassSlot> parsed;
        if (text.Calendar != null) throw new NotSupportedException("Calendar files are read by the calendar reader.");
        else if (ParseJSONSchedule(plain, start, nicknames, classes, events) is { } json) parsed = json;
        else if (plain.Contains("· class ·", StringComparison.Ordinal)) parsed = ParseSchedule(plain, start, nicknames, classes);
        else
        {
            // A spreadsheet has the seconds too, "9:00:00 AM". "2026-09-14T09:00:00Z" needs them.
            plain = Replace("""(?<![\dT:])(\d{1,2}:\d\d):\d\d(?![\d:])""", plain, "$1");
            var list = WithoutFrame(plain);
            parsed = ParseCSV(plain, start, nicknames, classes, events) ?? ParseCSV(list, start, nicknames, classes, events)
                ?? ParseLoose(WeekTable(list) ?? (BarTable(list) is { } bars ? WeekTable(bars) : null) ?? CourseFirst(TableRows(list)), start, nicknames, classes, lastDay);
        }
        // End of classes stops the lectures; a career fair after that day still counts, inside the 14 days.
        var lectures = parsed.Where(s => !s.IsEvent).ToList();
        var oneOffs = InWindow(parsed.Where(s => s.IsEvent), start, null);
        return Dedupe(InWindow(lectures, start, lastDay).Concat(oneOffs));
    }

    /// <summary>class_schedule's text ("## Thu Oct 22 (today)", then "- 14:00–15:00 · class · MATH101 lecture LEC0101 · Calculus I ·
    /// Hall 1130") → the classes to remind about: every lecture, and tutorials of classes with `@remind: lectures, tutorials` (main.swift).</summary>
    static List<ClassSlot> ParseSchedule(string text, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes)
    {
        var tutorials = new HashSet<string>(StringComparer.Ordinal);
        foreach (var n in nicknames.Where(n => n.Tutorials))
        {
            tutorials.Add(n.ClassName);
            if (n.Code.Length > 0) tutorials.Add(n.Code);
        }
        DateTime? day = null;
        var @out = new List<ClassSlot>();
        foreach (var line in text.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            if (line.StartsWith("## ", StringComparison.Ordinal))
            {
                // "## Thu Oct 22 (today)" → Oct 22 of the start's year (the next year if that is well before the start)
                var words = line[3..].Split(' ', StringSplitOptions.RemoveEmptyEntries);
                if (words.Length < 3 || !DateTime.TryParseExact($"{words[1]} {words[2]} {start.Year}", ["MMM d yyyy", "MMMM d yyyy"], CultureInfo.InvariantCulture, DateTimeStyles.None, out var d))
                {
                    day = null;
                    continue;
                }
                if (d < start.AddDays(-7)) d = d.AddYears(1);
                day = d;
                continue;
            }
            if (day is not { } on || !line.StartsWith("- ", StringComparison.Ordinal)) continue;
            var parts = line[2..].Split(" · ");
            if (parts.Length < 3 || parts[1] != "class") continue;
            var who = parts[2].Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (who.Length < 2) continue;
            string course = who[0], kind = who[1];
            if (!(kind == "lecture" || kind == "tutorial" && (tutorials.Contains(course) || tutorials.Contains(classes.GetValueOrDefault(course, course))))) continue;
            var hm = parts[0][..Math.Min(5, parts[0].Length)].Split(':', StringSplitOptions.RemoveEmptyEntries).Select(ToInt).OfType<int>().ToList();
            if (hm.Count != 2 || AtTime(on, new Hm(hm[0], hm[1])) is not { } t) continue;
            @out.Add(new ClassSlot(t, course, kind, parts.Length >= 5 ? parts[4] : "", classes.GetValueOrDefault(course, course), SlotEnd(on, parts[0], t)));
        }
        return @out;
    }

    /// <summary>The last lecture of a timetable that has none to come, if it was within half a year.</summary>
    internal static DateTime? LastLecture(string text, DateTime now, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes, IReadOnlyList<EventName>? events = null)
    {
        var uploaded = new UploadedText(text);
        for (var weeks = 1; weeks <= 13; weeks++)
        {
            var from = now.AddDays(-14 * weeks);
            var dates = ParseUpload(uploaded, null, from, nicknames, classes, events: events).Where(s => !s.IsEvent).Select(s => s.Start).ToList();
            if (dates.Count > 0 && dates.Max() < now) return dates.Max();
        }
        return null;
    }

    /// <summary>Classes for an upload. A dated term that has not entered the next 14 days is still found, so the import can open and the start
    /// can be set.</summary>
    internal static List<ClassSlot> UploadedScheduleSlots(UploadedText text, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
        IReadOnlyList<OcrBox>? boxes = null, Picture? image = null, DateTime? lastDay = null, DateTime? firstDay = null, IReadOnlyList<EventName>? events = null) =>
        FirstSlots(text, GridText(boxes ?? [], image, classes), start, nicknames, classes, lastDay, firstDay, events);

    static List<ClassSlot> FirstSlots(UploadedText text, string? grid, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
        DateTime? lastDay = null, DateTime? firstDay = null, IReadOnlyList<EventName>? events = null)
    {
        List<ClassSlot> Read(DateTime day, DateTime? since) => ParseUpload(text, grid, day, nicknames, classes, lastDay, since, events);
        // Two weeks that end in the first week of a term have only some of its classes, as if the others were missing. These are its own first two.
        List<ClassSlot> FromTheFirst(List<ClassSlot> found, DateTime day)
        {
            if (found.FirstOrDefault(s => !s.IsEvent) is not { } lecture || (lecture.Start - day.Date).Days < 7) return found;
            return Dedupe(found.Concat(Read(lecture.Start, null)));
        }
        var from = ScheduleAnchor(start, firstDay);
        var slots = Read(start, firstDay);
        if (slots.Count > 0) return FromTheFirst(slots, from);
        if (lastDay is { } end && from.Date > end.Date) return [];
        for (var week = 1; week <= 26; week++)
        {
            var later = from.AddDays(week * 7);
            if (lastDay is { } last && later.Date > last.Date) break;
            var next = Read(later, null);
            if (next.Count > 0) return FromTheFirst(next, later);
        }
        return [];
    }

    /// <summary>What to keep of a timetable (the Mac's timetableText): the lines of a weekly grid, so it still parses after the picture itself is gone, or the
    /// text as it was. null when there is no class in it. A large picture takes seconds, so call this off the window's thread.</summary>
    internal static string? TextToKeep(string text, IReadOnlyList<OcrBox> boxes, Picture? image, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
        IReadOnlyList<EventName>? events = null) =>
        TextToKeep(text, GridText(boxes, image, classes), start, nicknames, classes, events);

    /// <summary>The same where the grid is known already, or known to be none.</summary>
    internal static string? TextToKeep(string text, string? grid, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
        IReadOnlyList<EventName>? events = null)
    {
        text = MonthFirst(NormalizeSchedule(text), start);
        if (FirstSlots(new UploadedText(text), grid, start, nicknames, classes, events: events).Count == 0) return null;
        var lent = grid is null ? null : StandIns(new UploadedText(grid, null), null, start, nicknames, classes, events);
        if (grid != null && ParseLoose(lent?.Lent(grid) ?? grid, start, lent?.Lent(nicknames) ?? nicknames, lent?.Lent(classes) ?? classes).Count > 0) return grid;
        return text;
    }
}

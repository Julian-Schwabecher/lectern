// Lines of a timetable with a time on each (schedule.swift, eachDay … parseLoose).
namespace Lectern.Core;

internal static partial class TimetableText
{
    internal static string EachDay(string text)
    {
        var days = new List<string>();
        return string.Join("\n", text.Split('\n').SelectMany(line =>
        {
            if (ClockSpan(line)?.Range is not { } time)
            {
                if (WeekdayHeading(line) != null) days = [.. WeekdaySpans(line, alone: false).OrderBy(s => s.Range.At).Select(s => Sub(line, s.Range))];
                return [line];
            }
            var rest = Blanked(line, [time]);
            List<Span> codes = [.. Re("""\b[A-Z]{2,5} ?\d{2,4}[A-Z]?\d?\b""").Matches(rest).Select(m => new Span(m.Index, m.Length))];
            if (!(days.Count > 2 && codes.Count == days.Count && !Has(Blanked(rest, codes), "[A-Za-z0-9]"))) return [line];
            return days.Zip(codes, (day, code) => $"{day} {Sub(line, time)} {Sub(rest, code)}").ToArray();
        }));
    }

    /// <summary>How each line begins in a week that Lectern read off a picture.</summary>
    internal const string StoredLine = """^(?:Mon|Tues|Wednes|Thurs|Fri|Satur|Sun)day \d\d:\d\d """;
    internal static bool IsStoredWeek(string text) => text.Split('\n', StringSplitOptions.RemoveEmptyEntries).All(line => Has(line, StoredLine));

    /// <summary>"Monday 09:20 AM 10 - 01": Lectern writes the times of a picture with 24 hours, so AM and PM are subjects there. Any other text stays as it is.</summary>
    internal static string OwnTimes(string text)
    {
        if (!(Has(text, "(?m)" + StoredLine + """[AP]M \d""") && IsStoredWeek(text))) return text;
        return Replace("(?m)(" + StoredLine + """)(?=[AP]M \d{1,3}[A-Z]?\b(?!:| ?- ?\d{1,2}(?::\d\d)? ?[AaPp]\.?[Mm]))""", text, "$1, ");
    }

    /// <summary>The lines of a timetable as the rest reads them: one blank between two words, a class without the signs of a heading in Markdown ("## CS 1331 Intro"),
    /// and the date over a day with its month first ("Monday 14 September 2026").</summary>
    internal static string Tidied(string text, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes)
    {
        // "S M T W T F S" is every week. Banner marks its days only with a color. Google Calendar has "14" over "SEP, MON".
        text = Replace("""(?m)^(\d{1,2})\n(""" + MonthNames + "), ([A-Z]{3})$", Replace("""(?<![A-Za-z])S([\s|,]*)M\1T\1W\1T\1F\1S(?![A-Za-z])""", text), "$3, $2 $1");
        return string.Join("\n", text.Split('\n').Select(raw =>
        {
            var line = raw.Contains("  ", StringComparison.Ordinal) ? Replace("""(?<=\S) {2,}(?=\S)""", raw) : raw;
            // "Mon 14 Sep 18:00" and "14-Sep-26". The 14 of "Room 14 Sep 18" is no day.
            line = Replace("""(?i)\b(\d{1,2})-(""" + MonthNames + """)-(?:20)?(\d{2})\b""", line, "$2 $1, 20$3");
            line = Replace("""(?i)(?<![\w:./-])(\d{1,2})(?:st|nd|rd|th)?(?: of)? (""" + MonthNames + """)\b\.?,?(?! \d{1,2}\b(?![:.]\d|-\d| ?""" + DayHalf + "))", line, "$2 $1");
            if (ClockSpan(line) != null) return line;
            if (line.StartsWith('#') && FirstMatch("^#{1,6} +(.*)", line)?[1] is { } name && (CourseCode(name, classes) != null || ClassMeeting(TitleWords(name), nicknames) != null)) line = name;
            return line;
        }));
    }

    /// <summary>"MATH101 MWF 9:00-9:50, T 14:00-14:50 SCI 205" as one line for each time with its days, and "Monday: MATH101 9:00-9:50, CS133 11:00-12:15" as one for
    /// each class. Any other line stays as it is.</summary>
    internal static List<string> Meetings(string line, IReadOnlyDictionary<string, string> classes)
    {
        string Between(int a, int b) => a < b ? line[a..b] : "";
        static string Words(string text) => Replace("""\b(?i:and)\b""", text);
        // The start and the end of a class can stand in two cells.
        var times = new List<Span>();
        foreach (var time in ClockSpans(line).OrderBy(t => t.At))
        {
            if (times.Count > 0 && times[^1] is var last && !Has(Replace("""\bto\b""", Between(last.End, time.At)), "[A-Za-z0-9]") && EndTime(Between(last.At, last.End)) == null)
                times[^1] = last with { Length = time.End - last.At };
            else times.Add(time);
        }
        if (times.Count <= 1) return [line];
        int? Hour(Span time) => ClockSpan(Between(time.At, time.End)) is { } c ? Minutes(c.Start) : null;
        var spans = WeekdaySpans(line);
        // The T of "MWF 9:00-9:50, T 14:00-14:50" is a day beside its own time.
        for (var i = 0; i < times.Count; i++)
        {
            var time = times[i];
            foreach (var (from, to) in new[] { (i > 0 ? times[i - 1].End : 0, time.End), (time.At, i + 1 < times.Count ? times[i + 1].At : line.Length) })
                foreach (var span in WeekdaySpans(Between(from, to)))
                {
                    var range = new Span(from + span.Range.At, span.Range.Length);
                    if (!spans.Any(s => Math.Min(s.Range.End, range.End) > Math.Max(s.Range.At, range.At))) spans.Add((range, span.Days));
                }
        }
        spans = [.. spans.OrderBy(s => s.Range.At)];
        var starts = new List<int>();
        var ends = new List<int>();
        var days = "";
        // "9:00-9:50 MWF, 14:00-14:50 T" has the days after each time.
        var first = DaysBeside(times[0], spans, line);
        var after = first.Count > 0 && first[0].Range.At > times[0].At;
        for (var i = 0; i < times.Count; i++)
        {
            var time = times[i];
            List<Span> run = [.. DaysBeside(time, [.. spans.Where(s => (s.Range.At > time.At) == after)], line).Select(s => s.Range)];
            var start = Math.Min(time.At, run.Count > 0 ? run.Min(r => r.At) : time.At);
            if (i > 0)
            {
                // What kind of class the next one is stands before its days. A room is of the class before it, and any other word can change what the line says.
                var gap = Between(ends[i - 1], start);
                var kind = Re(KindBefore).Match(gap);
                if (kind.Success) start = ends[i - 1] + kind.Index;
                var rest = Words(Between(ends[i - 1], start));
                // "Tuesday 11:00 MATH101 Discussion 11:00AM - 12:15PM" is one class.
                if (!(start >= ends[i - 1]
                        && (run.Count == 0 ? kind.Success && !Has(Between(start, time.At), "(?i)^lec") && Hour(time) != Hour(times[0]) || !kind.Success && !Has(rest, "[A-Za-z0-9]") : !Has(rest, """^\s*(?:-|to)\s*$"""))
                        && (!Has(Replace(RoomWords + """|\b(?i:online|room|hall|in|at)\b""", rest), "[A-Za-z]{2}") || CourseCode(rest, classes) != null)))
                {
                    starts = [];
                    break;
                }
            }
            else if (run.Count == 0) break;
            starts.Add(start);
            ends.Add(Math.Max(time.End, run.Count > 0 ? run.Max(r => r.End) : 0));
            if (i == 0) days = Between(run.Count > 0 ? run.Min(r => r.At) : 0, run.Count > 0 ? run.Max(r => r.End) : 0);
        }
        if (starts.Count == times.Count)
        {
            var name = Between(0, starts[0]);
            var last = Between(ends[^1], line.Length);
            var isNamed = CourseCode(name, classes) != null;
            List<string> pieces = [.. starts.Select((from, i) => Between(from, i + 1 < starts.Count ? starts[i + 1] : line.Length))];
            // "Mon 9:00 MATH101, Tue 10:00 PHY101"
            if (!isNamed && pieces.All(p => CourseCode(p, classes) != null)) return pieces;
            if (!(isNamed || !pieces.SkipLast(1).Any(p => CourseCode(p, classes) != null))) return [line];
            return [.. pieces.Select((piece, i) =>
            {
                // "Mon 9:00-9:50, 11:00-11:50" is twice on Monday, and the room of "MWF 9:00-9:50, T 14:00-14:50 Hall 1130" is for both.
                var isSameDay = i > 0 && !Has(piece, KindBefore) && WeekdaySpans(piece).Count == 0;
                return name + (isSameDay ? days + " " : "") + piece + (i + 1 < pieces.Count && !Has(Words(Between(ends[i], starts[i + 1])), """[A-Za-z]{3}|\d""") ? " " + last : "");
            })];
        }
        var parts = Replace("""\s*[,;]\s*""", line, "\n").Split('\n');
        if (!(parts.Length > 1 && parts.All(p => ClockSpans(p).Count == 1 && CourseCode(p, classes) != null))) return [line];
        var day = string.Join(", ", WeekdaySpans(parts[0]).Select(s => Sub(parts[0], s.Range)));
        return [.. parts.Select(p => WeekdaySpans(p).Count == 0 ? $"{day} {p}" : p)];
    }

    /// <summary>What kind of class the next time on a line is for: "MATH101 LEC MWF 9:00-9:50, TUT T 14:00-14:50".</summary>
    internal const string KindBefore = """(?i)\b(?:lectures?|lec|tutorials?|tut|laborator(?:y|ies)|labs?|practicals?|pra|seminars?|sem|discussions?|dis|recitations?|rec|workshops?|studios?|office hours?|(?:final |mid-?term )?exams?|finals?|mid-?terms?|tests?|quiz(?:zes)?|review)\b[\s\w.,#:(-]*$""";

    /// <summary>The list of a phone's calendar, where a class has its start on one line and its end on the next ("9:00 AM MATH101", "9:50 AM Hall 1130"), with both on
    /// the first. Any other text stays as it is.</summary>
    internal static string StartAndEnd(string text, IReadOnlyDictionary<string, string> classes)
    {
        List<string> lines = [.. text.Split('\n')];
        List<int> timed = [.. Enumerable.Range(0, lines.Count).Where(i => ClockSpan(lines[i]) != null)];
        if (!(timed.Count > 1 && timed.Count % 2 == 0 && timed.All(i => ClockSpans(lines[i]).Count == 1 && EndTime(lines[i]) == null && WeekdaySpans(lines[i]).Count == 0))) return text;
        List<(int A, int B)> pairs = [.. Enumerable.Range(0, timed.Count / 2).Select(i => (timed[2 * i], timed[2 * i + 1]))];
        foreach (var (a, b) in pairs)
        {
            if (!(b == a + 1 && ClockSpan(lines[a]) is { } from && ClockSpan(lines[b]) is { } to && Minutes(to.Start) - Minutes(from.Start) is >= 1 and <= 300
                  && CourseCode(lines[a], classes) is { } course)) return text;
            // "9:50 AM SCI 205" is no class where the others are "MATH101" or "MATH 1300".
            if (CourseCode(lines[b], classes) is { } other)
            {
                if (!(other.Loose && !Subjects.Contains(string.Concat(other.Code.TakeWhile(char.IsLetter))) && (!course.Loose || course.Code.Count(char.IsNumber) != other.Code.Count(char.IsNumber)))) return text;
            }
        }
        foreach (var (a, b) in Enumerable.Reverse(pairs))
        {
            if (!(ClockSpan(lines[a])?.Range is { } from && ClockSpan(lines[b])?.Range is { } to)) continue;
            string end = Sub(lines[b], to), start = Sub(lines[a], from);
            lines[a] = lines[a][..from.At] + $"{TrimSpaces(start)} - {TrimSpaces(end)} " + lines[a][from.End..] + " " + lines[b][..to.At] + " " + lines[b][to.End..];
            lines.RemoveAt(b);
        }
        return string.Join("\n", lines);
    }

    /// <summary>"Statistics", "MWF 1:00 PM - 2:15 PM", "SCI 306": where a word list has a class by its name, each time has a name over it or before it, and all that looks
    /// like a code stands right behind a time and is of no subject, these are rooms, also those of classes that no list has. They get "Room:" before them.</summary>
    internal static string WithRoomsMarked(string text, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes)
    {
        if (nicknames.Count == 0) return text;
        var lines = text.Split('\n');
        var rooms = new List<(int Line, int At)>();
        var isKnown = false;
        var names = new List<string>();    // since the last class
        int? under = null;                 // how many lines are under a time that has no room yet
        var isBelow = false;               // a room stands on a line of its own
        for (var i = 0; i < lines.Length; i++)
        {
            var line = lines[i];
            if (!Has(line, """\w""")) continue;
            var code = CourseCode(line, classes) is { } c && !IsTerm(string.Concat(c.Code.TakeWhile(char.IsLetter)), string.Concat(c.Code.SkipWhile(char.IsLetter))) ? c : null;
            if (code != null && (classes.ContainsKey(code.Code) || Subjects.Contains(string.Concat(code.Code.TakeWhile(char.IsLetter))))) return text;
            static bool Words(string part) => Has(Replace(MeetingWords, Scrub(part)), "[A-Za-z]{3}");
            if (ClockSpan(line)?.Range is { } time)
            {
                var lead = line[..time.At];
                if (Words(lead)) names = [lead];
                if (!(names.Count > 0 && (code == null || code.Range.At >= time.End))) return text;
                isKnown = isKnown || names.Any(n => ClassNamed(n, nicknames) != null);
                if (code != null)
                {
                    var behind = line[code.Range.End..];
                    if (!(CourseCode(behind, classes) == null && !Has(behind, """(?i)\b(?:hall|room|rm|theat(?:re|er)|auditorium)\W*[A-Z]?\d"""))) return text;
                    rooms.Add((i, code.Range.At));
                }
                names = [];
                under = code == null && !Words(line[time.End..]) ? 0 : null;
            }
            else if (code != null)
            {
                // Right under the time, or under who teaches there
                if (!(under != null && !Words(line[..code.Range.At] + " " + line[code.Range.End..]))) return text;
                rooms.Add((i, code.Range.At)); isBelow = true;
                names = []; under = null;
            }
            else if (Words(line))
            {
                names.Add(line);
                under = under == 0 && !IsOnlyPlace(line) ? 1 : null;
            }
        }
        if (!(isKnown && !(isBelow && under == 0) && !names.Any(n => ClassNamed(n, nicknames) != null))) return text;
        foreach (var room in rooms)
        {
            if (Has(lines[room.Line][..room.At], """(?i)\b(?:room|rm|location|where)\W*$""")) continue;
            lines[room.Line] = lines[room.Line].Insert(room.At, "Room: ");
        }
        return string.Join("\n", lines);
    }

    /// <summary>Lines of a timetable: a date or weekday heading, then "14:00 MATH101 lecture Hall 1130". A weekday with no date
    /// ("Monday", "MWF") is every such day in the next 14 days, stopping on `lastDay` when one is set.</summary>
    internal static List<ClassSlot> ParseLoose(string text, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes, DateTime? lastDay = null)
    {
        // "HIST 201, World History, Lecture" gives a word list the name "Lecture", which every class has.
        nicknames = [.. nicknames.Where(n => Has(Replace(MeetingWords, n.Word), "[A-Za-z0-9]"))];
        // A line this long is a file of some other kind without line breaks, and to read it takes a minute.
        text = string.Join("\n", text.Split('\n').Where(l => l.Length < 4000));
        DateTime? carriedDay = null;
        List<int>? carriedDays = null;
        var isUnderDay = false;   // its day is over it, so a day behind its time is a name
        List<int>? rowDays = null;     // of the row above in a table, whose day stands only in its first row
        var @out = new List<ClassSlot>();
        var listed = ClassList(EachDay(Tidied(MonthFirst(NormalizeSchedule(OwnTimes(text))), nicknames, classes)), nicknames, classes);
        var tidy = StartAndEnd(WithRoomsMarked(listed, nicknames, classes), classes);
        List<string> lines = [.. OneLinePerClass(tidy, start, nicknames, classes).Split('\n').SelectMany(l => Meetings(ColonTimes(l), classes))];
        // "Monday Tuesday Wednesday Thursday Friday" is over a grid where an hour stands alone, several classes beside one, or a class before its time. Over
        // "9:00 SPAN101" it is for every class.
        var isGrid = new Lazy<bool>(() => lines.Any(line =>
        {
            if (ClockSpan(line) is not { } time) return false;
            var rest = Blanked(line, [time.Range]);
            var codes = Matches("""\b[A-Z]{2,5} ?\d{2,4}""", rest);
            return !Has(rest, "[A-Za-z0-9]") || codes.Count > 2 || codes.Distinct(StringComparer.Ordinal).Count() < codes.Count || Has(line[..time.Range.At], """\d""");
        }));
        // "Monday", "Monday, September 14" and "2026-09-14" have the classes of that day under them. "Classes start 8/24/2026" and "First day:
        // Monday, August 24" do not.
        bool IsDay(string line) =>
            ClockSpan(line) == null && !Has(line, """(?i)\b(?:first|last|begin\w*|start\w*|end\w*|until|till|through)\b""")
                && (WeekdayHeading(line) != null || Has(line, "(?i)" + WrittenDate) && (WeekdaySpans(line).Count > 0 || !Has(Replace("(?i)" + WrittenDate, line), """\w""")));
        bool IsClass(string line) => ClockSpan(line) != null && CourseCode(line, classes) != null;
        // Every class has letters for its days behind its time, and one of them several: "9:00 AM - 9:50 AM MWF Olin Hall 110". So the W in "1:00 PM - 3:50 PM W
        // Science 210" is no initial.
        var areDaysBehind = new Lazy<bool>(() =>
        {
            var letters = lines.Where(IsClass).Select(line =>
                (ClockSpan(line) is { } time ? FirstMatch("""^ ?((?:Mo|Tu|We|Th|Fr|Sa|Su|TH|TU|FR|SA|SU|[MTWRF]| (?=[MTWRF]))+)(?![A-Za-z.])""", line[time.Range.End..])?[1] : null) is { } token
                    ? DecodeGlued(token) : []).ToList();
            return !letters.Any(l => l.Count == 0) && letters.Any(l => l.Count > 1);
        });
        // The list goes from day to day, or its classes have no day of their own. Where all of them have one beside their time, one "Wednesday, September 16" over
        // them is today or when the mail was sent, and "Fri Tom Brown" is no name.
        var isByDay = new Lazy<bool>(() =>
        {
            var full = lines.Where(l => Has(l, """\S""")).ToList();
            var days = full.Where(IsDay).ToList();
            var timed = full.Where(IsClass).ToList();
            // "MW 110 Olin Hall" has days as well, and so has "1:00 PM - 2:15 PM - T - PHYS 110".
            var own = timed.Select(line =>
            {
                var spans = WeekdaySpans(line, alone: false, behind: areDaysBehind.Value);
                bool IsBetweenDashes(Span range) => Has(line[..range.At], """(?:^| [-·•]) ?$""") && Has(line[range.End..], """^ [-·•] """);
                if (spans.Count == 0) spans = [.. WeekdaySpans(line, course: CourseCode(line, classes)?.Code).Where(s => s.Days.Count > 1 || IsBetweenDashes(s.Range))];
                return (Line: line, Spans: spans.OrderBy(s => s.Range.At).ToList());
            }).ToList();
            // The date of the page, "September 14, 2026", over classes that mostly have days, says nothing about the one of "F 12 Wheeler". With a weekday in it
            // it could be the day of all classes, and "Thu Nguyen" teach one: there most of them need several days.
            var isPrinted = days.All(d => WeekdaySpans(d).Count == 0);
            var isOne = days.Distinct(StringComparer.Ordinal).Count() == 1 && days.All(d => Has(d, """\b20\d\d\b"""));
            if (isPrinted && own.Count(o => o.Spans.Count == 0) * 2 < own.Count || isOne && own.Count(o => o.Spans.SelectMany(s => s.Days).Count() > 1) * 2 > own.Count)
                own.RemoveAll(o => o.Spans.Count == 0);
            if (own.Any(o => o.Spans.Count == 0) || full.Zip(full.Skip(1)).Where(p => IsDay(p.First) && IsClass(p.Second)).Select(p => p.First).Distinct(StringComparer.Ordinal).Count() > 1) return true;
            return (days.Distinct(StringComparer.Ordinal).Count() > 1 || days.Any(d => !Has(d, """\b20\d\d\b""")))
                && (timed.Count < 2 || !own.All(o => ClockSpan(o.Line) is { } time && DaysBeside(time.Range, o.Spans, o.Line).Count > 0));
        });
        // Every class has a day beside its time, and the first has none over it. Then "Friday, A." and "Sun" over the next are who teaches.
        var haveDays = new Lazy<bool>(() =>
        {
            var first = lines.FindIndex(IsClass);
            if (first < 0 || lines.Take(first).Any(IsDay)) return false;
            return lines.Skip(first).Where(IsClass).All(line =>
            {
                List<(Span Range, List<int> Days)> spans = [.. WeekdaySpans(line, alone: false).OrderBy(s => s.Range.At)];
                return ClockSpan(line) is { } time && DaysBeside(time.Range, spans, line).Count > 0;
            });
        });
        var isOneDay = new Lazy<bool>(() => lines.Where(IsDay).Distinct(StringComparer.Ordinal).Count() == 1);
        // The classes have their days on their lines: one has "MWF", or each has a letter under a date without its weekday.
        var haveWeek = new Lazy<bool>(() =>
        {
            var spans = lines.Where(IsClass).Select(l => WeekdaySpans(l, behind: areDaysBehind.Value)).ToList();
            return spans.SelectMany(s => s).Any(s => s.Range.Length > 1) || !spans.Any(s => s.Count == 0) && lines.Where(IsDay).All(l => WeekdaySpans(l).Count == 0);
        });
        // "MATH 151 A 9:00 AM" says that the F of "CHEM 101 F 10:00 AM" is a section too.
        var haveSections = new Lazy<bool>(() => lines.Any(line =>
            IsClass(line) && ClockSpan(line) is { } time && Has(line[..time.Range.At], """\d[\s|,;]+[A-EG-LNOPQSUVXYZ][\s|,;]*$""")));
        // The classes this is sure of have three digits. Then "Tuesday 12:00 ART 2100" in a stored week is the room at the foot of a tall block.
        var fourIsRoom = new Lazy<bool>(() =>
        {
            if (!IsStoredWeek(text)) return false;
            var sure = lines.Select(l => Meeting(ColonTimes(l), nicknames, classes)).Where(m => m is { Sure: true }).Select(m => m!.Course.Count(char.IsNumber)).ToList();
            return sure.Count > 0 && !sure.Contains(4);
        });
        // "MATH 151 F" and "CHEM 121 F" have their section behind the code under "Mon/Wed/Fri". There it is a day where all three are among the classes.
        var areLettersDays = true;
        for (var at = 0; at < lines.Count; at++)
        {
            var raw = lines[at];
            var line = ColonTimes(TrimSpaces(raw));
            if (line.Length == 0 || line.StartsWith('#') || line.StartsWith('>')) continue;
            var time = StartTime(line);
            var date = ExplicitDate(line, start);
            var meet = Meeting(line, nicknames, classes);
            // "MBA 2026 - Monday 14/09/2026" and "MODULE 10 - 14/09/2026" are a day, not a class.
            if (time == null && (meet == null || date != null && !line.Contains(meet.Course, StringComparison.Ordinal) && (!WordLists.IsCourseCode(meet.Course) || Has(meet.Course, """\d{4}$"""))))
            {
                if (date != null)
                {
                    carriedDay = date;
                    carriedDays = null;
                    isUnderDay = IsDay(line) && isByDay.Value;
                }
                else if (WeekdayHeading(line) is { } heading)
                {
                    isUnderDay = isByDay.Value;
                    carriedDays = Has(line, """^\W*(?:[A-Za-z]{2,9}\.?[ \t]+){3,}[A-Za-z]{2,9}\.?\W*$""") && isGrid.Value ? null : heading;
                    carriedDay = null;
                    areLettersDays = heading.Count < 2 || lines.Skip(at + 1).TakeWhile(l => !IsDay(l)).Where(IsClass).SelectMany(under =>
                    {
                        List<int> own = [.. WeekdaySpans(under, alone: false, underDay: true, behind: areDaysBehind.Value).SelectMany(s => s.Days)];
                        return own.Count == 0 ? heading : own;
                    }).ToHashSet().IsSupersetOf(heading);
                }
                if (date != null || !line.Contains('\t')) rowDays = null;
                continue;
            }
            if (!(time is { } clock && meet != null)) continue;
            if (!meet.Sure && !Subjects.Contains(string.Concat(meet.Course.TakeWhile(char.IsLetter))) && Has(Scrub(line), """^\s*[A-Z]{2,5} \d{4}\s*$""") && fourIsRoom.Value) continue;
            // Under "Monday" the F of "MATH 151 | F | 9:00-9:50" is a section. Under "Mon/Wed" the W is its day, and so is any under the one date of the page,
            // where another class has "MWF".
            List<(Span Range, List<int> Days)> spans = [.. DaysOfTime(WeekdaySpans(line, alone: !isUnderDay, underDay: isUnderDay, behind: areDaysBehind.Value, course: meet.Course), line).Where(span =>
            {
                if (!isUnderDay || haveDays.Value || span.Range.Length > 1) return true;
                var isBehindCode = Has(line[..span.Range.At], """\d[\s|,;]+$""");
                return (carriedDays is { } over ? isBehindCode && span.Days.All(over.Contains) : isOneDay.Value && haveWeek.Value)
                    && !((haveSections.Value || carriedDays != null && !areLettersDays) && isBehindCode);
            })];
            List<int> days = [.. spans.SelectMany(s => s.Days).Distinct()];
            // "MW 110 Olin Hall" has its days there, and no room "MW 110".
            var room = date == null && spans.Any(s => line[s.Range.At..].StartsWith(meet.Room, StringComparison.Ordinal)) ? "" : meet.Room;
            // The day of a merged cell is for the rows under it, which begin with an empty one or with their time.
            if (raw.Contains('\t') && days.Count > 0 && spans.Count > 0 && spans[0].Range.At == 0) rowDays = days;
            else if (!(days.Count == 0 && raw.Contains('\t') && Has(raw, """^\s*[\t\d]"""))) rowDays = null;
            var weekly = days.Count > 0 ? days : rowDays ?? (carriedDay == null ? carriedDays ?? [] : []);
            var dates = LineDates(line, start, spans);
            List<DateTime> when;
            if (dates is LineDates.Terms { Items: var terms } && weekly.Count > 0)
            {
                // "MWF 08/24/2026 - 12/11/2026": every week of the term.
                var last = terms.Any(t => t.Last == null) ? null : terms.Max(t => t.Last);
                var until = new[] { last, lastDay }.Min();
                when = [.. weekly.SelectMany(w => Occurrences(w, clock, start, until)).Where(day =>
                    terms.Any(t => (t.First ?? DateTime.MinValue) <= day && day < (t.Last is { } l ? l.AddDays(1) : DateTime.MaxValue)))];
            }
            else if (dates is LineDates.Terms { Items: var ranges } && ranges.Any(t => t.First != null))
                when = [.. ranges.Take(1).Select(t => t.First is { } f ? AtTime(f, clock) : null).OfType<DateTime>()];
            else if (dates is LineDates.Days { Items: var dated })
                when = [.. dated.Select(d => AtTime(d, clock)).OfType<DateTime>()];
            else
                when = weekly.Count == 0 && carriedDay is { } carried ? [.. new[] { AtTime(carried, clock) }.OfType<DateTime>()]
                    : [.. weekly.SelectMany(w => Occurrences(w, clock, start, lastDay))];
            foreach (var t in when)
                @out.Add(new ClassSlot(t, meet.Course, meet.Kind, room, meet.ClassName, SlotEnd(t, line, t)));
        }
        return @out;
    }
}

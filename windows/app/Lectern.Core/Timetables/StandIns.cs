// Codes of another shape (schedule.swift, "codes of another shape"). "MATH 1A", "18.06" and "15-112" are read by lending them a usual code: where a timetable has one,
// "MATH 151" stands in its place while the timetable is read, and what is found gets its own code back. A timetable without such a code never comes here.
using System.Text;
using System.Text.RegularExpressions;

namespace Lectern.Core;

internal static partial class TimetableText
{
    /// <summary>A code of another shape, and where it stands.</summary>
    internal record struct Spot(int Line, Span Range, string Code, bool IsInPlace = true);

    /// <summary>Subjects of six letters and more, and a few short ones, that have classes with one digit: "PHYSICS 7A".</summary>
    static readonly HashSet<string> LongSubjects = new((
        "PHYSICS HISTORY ENGLISH FRENCH SPANISH GERMAN ITALIAN CHINESE JAPANESE KOREAN RUSSIAN ARABIC HEBREW LATIN GREEK COMPSCI BIOLOGY MUSIC DANCE THEATER ANTHRO " +
        "ASTRON PHILOS POLSCI POLISCI LINGUIS RHETOR CLASSICS SOCIOL ARTHIST SLAVIC INTEGBI MCELLBI MATSCI INDENG ELENG CIVENG MECENG BIOENG PLANTBI NUCENG ETHSTD " +
        "AFRICAM LEGALST MEDIAST LIFESCI HUMBIO SYMSYS EE ME CEE LIGN COGS BILD PSTAT").Split(' ', StringSplitOptions.RemoveEmptyEntries), StringComparer.Ordinal);

    /// <summary>Words before one digit that are no subject, besides those before a longer number: "PART 2", "LT 1", "ZOOM 1".</summary>
    static readonly HashSet<string> CountedWords = new(StringComparer.Ordinal)
    {
        "PART", "PAGE", "PHASE", "STAGE", "STEP", "TEST", "EXAM", "QUIZ", "CALC", "DAY", "DAYS", "WEEKS", "MODULE", "TOPIC", "ZOOM", "DOOR", "GRADE", "TRACK", "LOT", "BAY",
        "ZONE", "WING", "PIER", "BUS", "ROUTE", "LINE", "SHIFT", "TEAM", "CLUB", "POOL", "STUDIO", "CLASS", "GRP", "GR", "SET", "CH", "VOL", "NO", "NR", "LT", "LH", "LR", "AUD",
        "SR", "CR", "BOX", "LAB", "LABS", "DIS", "REC", "DISC", "OPT", "OPTION", "AREA", "REQ", "PRIORITY", "RANK", "AM", "PM", "AT", "IN", "TO", "OF", "OR", "AND", "THE", "FOR",
        "CREDIT", "UNITS", "ROW", "SEAT", "FL", "BLK", "PERIOD", "PER", "SESSION", "CYCLE", "WK", "TBA", "TBD", "NOTE", "ITEM", "VERSION", "COHORT", "STREAM", "SCHOOL",
    };

    internal static bool IsKnownSubject(string letters) => Subjects.Contains(letters) || LongSubjects.Contains(letters);

    /// <summary>"WEEK 1", "HALL 1A", "LEC 1" and "MWF 9" are no classes.</summary>
    internal static bool IsCounted(string letters) =>
        CountedWords.Contains(letters) || PlaceWords.Contains(letters) || SectionWords.Contains(letters) || MonthWords.Contains(letters) || DayWords.Contains(letters) || LongWords.Contains(letters)
            || WeekdayToken(letters) != null || IsTerm(letters, "26") || Has(letters, "^(?:MO|TU|WE|TH|FR|SA|SU|[MTWRF])+$");

    /// <summary>What stands right behind a number that is an hour, a number of credits or one of several: "9 - 9:50 AM", "3 units", "1 of 2".</summary>
    static bool IsAmount(string after)
    {
        if (Has(after, """(?i)^(?:\s?[ap]\.?m\b|\s?-?\s?(?:credits?|cr|units?|hours?|hrs?|pts|points|seats?|students?|gpa)\b|\s?(?:of|/)\s?\d|\s?(?:%|°))""")) return true;
        // "MATH 1 - 9:00 AM - 9:50 AM" has its whole time behind the dash.
        if (FirstMatch("""(?i)^\s?(?:-|to)\s?((?!0)\d{1,2}(?:[:.]\d\d|\s?[ap]\.?m\b|(?![\w-])).*)""", after) is not { } range) return false;
        return EndTime(range[1]) == null;
    }

    /// <summary>The codes with one digit on a line: "MATH 1A", "CHEM 1AL", "MATH1", "Math 1A". Their number can be in the next column, and a section behind a dot.</summary>
    internal static List<(Span Range, string Code)> OneDigitCodes(string line)
    {
        var @out = new List<(Span Range, string Code)>();
        foreach (Match m in Re("""(?<![\w&./:-])([A-Z]{2,8}|[A-Z][a-z]{2,7})(?: ?|-|(?:\t| +)(?=\d[A-Z]))([1-9](?!AM\b|PM\b|ST\b|ND\b|RD\b|TH\b)[A-Z]{0,2})(?![\w'’]|/\d|(?<![A-Z])\.\d|:\d(?!\d\d\b)|,\d(?![\d:/-]))""").Matches(line))
        {
            string word = m.Groups[1].Value, letters = word.ToUpperInvariant();
            if (!(word == letters || IsKnownSubject(letters)) || IsCounted(letters) || IsAmount(line[(m.Index + m.Length)..])) continue;
            @out.Add((new Span(m.Index, m.Length), letters + m.Groups[2].Value));
        }
        return @out;
    }

    /// <summary>The codes with a dot on a line, "18.06", "21M.301" and "6.S081", and what else is written that way and is no hour, date or number of credits.</summary>
    internal static List<(Span Range, string Code)> DottedCodes(string line) =>
        Numbers("""(?<![\w.:/$€£#-])[1-9]\d?[A-Z]{0,3}\.(?:\d{2,4}|[A-Z]{1,2}\d{2,3})[A-Z]{0,2}(?![\w%]|[./]\d|:\d(?!\d\d\b))""", line);

    /// <summary>The codes with a dash, "15-112". A section can stand behind one, "15-112-01", and its twin, "15-213/15-513". "412-555-0142" is a phone number.</summary>
    internal static List<(Span Range, string Code)> DashedCodes(string line) =>
        Numbers("""(?<![\w.:/$€£#-])\d{2}-\d{3}[A-Z]?(?:/\d{2}-\d{3}[A-Z]?)?(?![\w%]|-\d{3}|[./]\d|:\d(?!\d\d\b))""", line);

    static List<(Span Range, string Code)> Numbers(string pattern, string line)
    {
        var @out = new List<(Span Range, string Code)>();
        foreach (Match m in Re(pattern).Matches(line))
        {
            if (IsAmount(line[(m.Index + m.Length)..]) || Has(line[..m.Index], """(?i)(?<!\d)\d{1,2}\s?(?:[ap]\.?m\.?)?\s?(?:-|to)\s?$""")) continue;
            var slash = m.Value.IndexOf('/');
            @out.Add((new Span(m.Index, m.Length), slash < 0 ? m.Value : m.Value[..slash]));
        }
        return @out;
    }

    /// <summary>All codes of other shapes on a line.</summary>
    internal static List<(Span Range, string Code)> OtherCodes(string line) => [.. OneDigitCodes(line), .. DottedCodes(line), .. DashedCodes(line)];

    /// <summary>For a line read from a picture.</summary>
    internal static bool HasOtherCode(string line) => OtherCodes(line).Count > 0;

    /// <summary>For each line of a table the names of its columns, from the last line over it that has nothing else.</summary>
    static List<List<string>> ColumnNames(List<string> lines)
    {
        var names = new List<string>();
        return [.. lines.Select(line =>
        {
            var cells = TableCells(line);
            if (cells.Count <= 2) return [];
            if (!Has(line, """\d""") && cells.Count(c => Has(c, ColumnName) || WeekdayToken(c) != null) * 2 > cells.Count) { names = cells; return []; }
            return names.Count == cells.Count || cells.Count > names.Count / 2 && line.Contains('\t') ? names : new List<string>();
        })];
    }

    static List<string> TableCells(string line)
    {
        var mark = line.Contains('\t') ? '\t' : line.Contains('|') ? '|' : ',';
        var cells = new List<StringBuilder> { new() };
        var isQuoted = false;
        foreach (var c in line)
        {
            if (c == '"') isQuoted = !isQuoted;
            else if (c == mark && !isQuoted) cells.Add(new());
            else cells[^1].Append(c);
        }
        return [.. cells.Select(c => c.ToString())];
    }

    /// <summary>Whether what stands here can name the class: it is first on its line, behind a day, a time or "Course:", or in the column of the classes.</summary>
    static bool IsPlaceOfClass(Span range, string line, List<string> names)
    {
        var before = line[..range.At];
        var column = TableCells(before).Count - 1;
        if (column < names.Count)
        {
            var name = TrimSpaces(names[column]);
            if (WeekdayToken(name) != null || Has(name, """(?i)^\W*(?:course|module|subject|catalog|paper)\b(?!.*(?:title|section|credits?|units?))|\bnumber & section\b|^\W*(?:class|code|title|name|summary|event|what)\W*$""")) return true;
            if (Has(name, """\w""")) return false;
        }
        if (Has(before, RoomLabel) || Has(before, """(?i)\b(?:section|sect?|crn)\b\.?\s*[:#]?\s*$""")) return false;
        if (Has(before, CourseLabel)) return true;
        if (!Has(Replace(WordsBefore, Scrub(before)), "[A-Za-z]{2}")) return true;
        // "Calculus (MATH 1A)", "Calculus - MATH 1A"
        return Has(before, """[A-Za-z]{3}.*(?:[(\[]| - )$""") && ClockSpan(before) == null && !IsOnlyPlace(before);
    }

    static int? IndexOfFirst(int from, int to, Func<int, bool> fits)
    {
        for (var i = from; i < to; i++) if (fits(i)) return i;
        return null;
    }

    static int? IndexOfLast(int from, int to, Func<int, bool> fits)
    {
        for (var i = to - 1; i >= from; i--) if (fits(i)) return i;
        return null;
    }

    /// <summary>The lines of a timetable, and what they say about a code of another shape on one of them.</summary>
    sealed class CodePage
    {
        public readonly List<string> Lines;               // without the codes in question
        public List<Spot> Spots = [];                     // those that stand where a class does
        public List<Spot> Others = [];                    // and the rest, with no usual code of a known subject before them
        public readonly List<bool> Times, Days;
        public readonly List<CourseCode?> Usual;          // the usual codes that stand where a class does
        public readonly List<bool> IsUnderDays;           // a row of a grid with the days over its columns
        public readonly List<bool> IsDated;               // a day or a date
        public readonly int From;                         // the first line under the head of the page
        public bool IsTimesFirst, IsByName, HasTimeEach;  // see `Settle`

        public CodePage(List<string> text, Func<string, List<(Span Range, string Code)>> find)
        {
            var found = text.Select(find).ToList();
            Lines = [.. text.Zip(found, (t, f) => Blanked(t, f.Select(c => c.Range)))];
            Times = [.. Lines.Select(l => ClockSpan(l) != null)];
            Days = [.. Lines.Select(l => WeekdaySpans(l).Count > 0)];
            IsDated = [.. Lines.Zip(Days, (l, d) => d || Has(l, "(?i)" + WrittenDate))];
            var heads = ColumnNames(Lines);
            IsUnderDays = [.. heads.Select(h => h.Count(c => WeekdayToken(c) != null) > 1)];
            Usual = [.. Lines.Select((line, i) => CourseCode(line, NoClasses) is { } c && IsPlaceOfClass(c.Range, line, heads[i]) ? c : null)];
            for (var i = 0; i < found.Count; i++)
            {
                foreach (var one in found[i])
                {
                    var before = Usual[i] is { } u && u.Range.At < one.Range.At ? u : null;
                    if (before == null && IsPlaceOfClass(one.Range, Lines[i], heads[i])) Spots.Add(new Spot(i, one.Range, one.Code));
                    else if (before != null ? !IsKnownSubject(LetterPrefix(before.Code)) : heads[i].Count == 0 && CourseCode(Lines[i][..one.Range.At], NoClasses) == null)
                        Others.Add(new Spot(i, one.Range, one.Code, false));
                }
            }
            var first = IndexOfFirst(0, Lines.Count, i => Times[i] || HasClass(i)) ?? Lines.Count;
            From = (IndexOfLast(0, first, i => Has(Lines[i], FrameLine) || WeekdayHeading(Lines[i]) != null) ?? -1) + 1;
            Settle();
        }

        /// <summary>What the whole timetable says, once for the numbers that it has now.</summary>
        public void Settle()
        {
            IsTimesFirst = AreTimesFirst;
            IsByName = AreNamesFirst;
            HasTimeEach = IsTimeUnderEach;
        }

        bool IsBlank(int i) => !Has(Lines[i], """\w""");
        bool HasSpot(int i) => Spots.Any(s => s.Line == i);
        /// <summary>A class of a subject this knows, or a code of another shape.</summary>
        bool HasClass(int i) => HasSpot(i) || Usual[i] is { } u && IsKnownSubject(LetterPrefix(u.Code));
        /// <summary>Words that could be the name of a class: no code, day, time or place.</summary>
        bool IsName(int i) =>
            !HasSpot(i) && Usual[i] == null && Has(Replace(MeetingWords, Scrub(Lines[i])), "[A-Za-z]{3}") && !Has(Lines[i], FrameLine) && !IsOnlyPlace(Lines[i]);

        int? LastFilledBefore(int i) => IndexOfLast(0, i, k => !IsBlank(k));
        int? FirstFilledFrom(int i) => IndexOfFirst(i, Lines.Count, k => !IsBlank(k));
        string Before(Spot spot) => Lines[spot.Line][..spot.Range.At];
        string After(Spot spot) => Lines[spot.Line][spot.Range.End..];

        /// <summary>A title or a section stands behind the code on its line.</summary>
        public bool IsTitled(Spot spot) => Has(Before(spot), """[A-Za-z]{3}.*[(\[-]\s*$""") || IsTitledBehind(spot);

        public bool IsTitledBehind(Spot spot)
        {
            var after = After(spot);
            if (Has(after, SectionAfter)) return true;
            return Has(Scrub(after), "[A-Za-z]{3}") && !IsOnlyPlace(after) && !Has(after, """(?i)^\W*(?:or|and|required|recommended|prereq\w*)\b""");
        }

        /// <summary>The line with the time of this code: its own, or the first one under it before the next class.</summary>
        public int? TimeUnder(Spot spot)
        {
            if (Times[spot.Line]) return spot.Line;
            for (var i = spot.Line + 1; i < Lines.Count; i++) { if (HasClass(i)) return null; else if (Times[i]) return i; }
            return null;
        }

        /// <summary>The last time over it, when no class stands between them.</summary>
        public int? TimeOver(Spot spot)
        {
            for (var i = spot.Line - 1; i >= 0; i--) { if (HasClass(i)) return null; else if (Times[i]) return i; }
            return null;
        }

        /// <summary>Another class, or a name, stands over it in the same group: under the last time, or under the head of the page.</summary>
        bool IsSecond(Spot spot, bool orName = false)
        {
            for (var i = spot.Line - 1; i >= 0 && i >= From; i--)
            {
                if (Times[i] || WeekdayHeading(Lines[i]) != null) return false;
                if (Usual[i] != null && !IsRoom(i) || HasSpot(i) || orName && IsName(i)) return true;
            }
            return false;
        }

        /// <summary>"SCI 205" and "Reed 104" right under a time, where the codes stand over theirs.</summary>
        bool IsRoom(int i)
        {
            if (HasClass(i) || IsTimesFirst || LastFilledBefore(i) is not { } over) return false;
            return Times[over] || Days[over];
        }

        /// <summary>The code is first on its line, and its time stands behind it there.</summary>
        public bool IsBeforeTime(Spot spot) => ClockSpan(Lines[spot.Line]) is { } t && t.Range.At > spot.Range.At && !Has(Before(spot), "[A-Za-z]");

        /// <summary>The times stand over their classes, and nothing but a room is under the last one of those.</summary>
        bool AreTimesFirst
        {
            get
            {
                var time = Times.IndexOf(true);
                if (time < 0 || !Spots.Any(s => TimeUnder(s) == null)) return false;
                return !Enumerable.Range(0, time + 1).Any(i => HasSpot(i) || Usual[i] != null);
            }
        }

        /// <summary>The classes go by their names, so what stands under a time is its room. "Alex Doe" over the first time only is whose timetable it is.</summary>
        bool AreNamesFirst
        {
            get
            {
                if (!IsTimesFirst) return false;
                var time = Times.IndexOf(true);
                if (time < 0 || !Enumerable.Range(From, Math.Max(From, time) - From + 1).Any(IsName)) return false;
                var all = Enumerable.Range(0, Lines.Count).Where(i => Times[i]).ToList();
                return all.Zip(all.Skip(1)).All(p => Enumerable.Range(p.First, p.Second - p.First).Any(IsName) || p.First + 1 == p.Second);
            }
        }

        /// <summary>The code names a class here, and is no room: "CHEM 5" can be one under or behind a time.</summary>
        public bool IsClass(Spot spot)
        {
            if (IsTitled(spot)) return true;
            if (Times[spot.Line])
            {
                var isBehind = ClockSpan(Lines[spot.Line]) is { } t && t.Range.At < spot.Range.At;
                return !isBehind || !IsSecond(spot, orName: true);
            }
            if (IsTimesFirst)
            {
                var next = FirstFilledFrom(spot.Line + 1);
                return !IsByName && TimeOver(spot) != null && !IsSecond(spot) && (next is not { } n || !HasClass(n) || Times[n]);
            }
            return TimeUnder(spot) != null && !IsSecond(spot);
        }

        /// <summary>"Physics 1A" is the title behind or under "8.01", and beside usual codes "Chem 1A" is a room where it has neither a title nor its own line with the time.</summary>
        public bool IsWordOfOther(Spot spot, List<string> text)
        {
            var line = text[spot.Line];
            if (!Has(Sub(line, spot.Range), "^[A-Z][a-z]")) return false;
            static bool HasNumber(string part) => DottedCodes(part).Count > 0 || DashedCodes(part).Count > 0;
            var before = line[..spot.Range.At];
            if (HasNumber(before) || !Has(before, """\w""") && IndexOfLast(0, spot.Line, i => Has(Lines[i], """\w""")) is { } over && HasNumber(Lines[over]) && ClockSpan(Lines[over]) == null) return true;
            return HasUsualClass && !IsTitled(spot) && !Times[spot.Line];
        }

        /// <summary>"Physics 2A" under "PHYS 1100" is its title, and behind "Room:" a code is a room.</summary>
        public bool IsTitle(Spot spot, List<string> text)
        {
            var line = text[spot.Line];
            if (Has(line[..spot.Range.At], RoomLabel)) return true;
            if (Has(Sub(line, spot.Range), "^[A-Z][a-z]")) return IsSecond(spot);
            return LastFilledBefore(spot.Line) is { } over && Usual[over] is { } u && Prefix3(u.Code) == Prefix3(spot.Code) && IsSecond(spot);
        }

        /// <summary>It could be the room of the time right over it, "SCI 5": alone on its line, and other times have something under them.</summary>
        public bool IsUnderTime(Spot spot)
        {
            if (Times[spot.Line] || IsTitled(spot) || IsTimesFirst || LastFilledBefore(spot.Line) is not { } over
                || IndexOfLast(0, Lines.Count, i => !IsBlank(i) && !Has(Lines[i], FrameLine)) is not { } last) return false;
            return (Times[over] || Days[over]) && WeekdayHeading(Lines[over]) == null && !Times[last] && !Days[last];
        }

        /// <summary>A usual code stands where a class does. Then a number with a dot or a dash is rather a room or an hour. "DH 2210" under or behind the time of
        /// such a number is its room, and so is "CHEM 210" between the number and its time.</summary>
        public bool HasUsualClass
        {
            get
            {
                if (Spots.Count == 0) return false;
                var first = Spots.Min(s => s.Line);
                return Enumerable.Range(0, Usual.Count).Any(i =>
                {
                    // "SUNY 2026", "FA26 Schedule"
                    if (Usual[i] is not { } code
                        || !(!(i < From || Has(code.Code, """20[23]\d$""") || IsTerm(LetterPrefix(code.Code), string.Concat(code.Code.Where(char.IsNumber)))) || Times[i])
                        || Spots.Any(s => s.Line == i && s.Range.At < code.Range.At)) return false;
                    var spot = new Spot(i, code.Range, code.Code);
                    var titled = IsTitledBehind(spot);
                    if (!titled && !Times[i] && (IsSecond(spot) || TimeUnder(spot) == null && IsUnder(i, orDays: true))) return false;
                    // "BSIT 201 Section A" over a whole timetable is a group of students.
                    return IsKnownSubject(LetterPrefix(code.Code)) || i < first && (Usual.Count(u => u != null) > 1 || Spots.Count(IsTitled) < 2) || titled && !IsRoom(i);
                });
            }
        }

        /// <summary>The last class has its time on its line or under it. Where it has none, the times could stand over their classes.</summary>
        public bool EndsWithTime => IndexOfLast(0, Lines.Count, IsClassLine) is { } last && Times.Skip(last).Contains(true);

        /// <summary>Beside usual codes a number is a class with its own title and time, "15-112 Programming" over "TR 2:00", or first on a line like theirs, "15-112 TR 2:00".</summary>
        public bool IsSure(Spot spot)
        {
            var after = After(spot);
            // "DH 2210" behind the number and its time is the room.
            bool isRoomBehind(CourseCode code) => !IsKnownSubject(LetterPrefix(code.Code)) && IsBeforeTime(spot) && ClockSpan(Lines[spot.Line]) is { } t && t.Range.At < code.Range.At;
            if (TimeUnder(spot) is not { } time || Enumerable.Range(spot.Line, time - spot.Line + 1).Any(i => Usual[i] is { } u && (i != spot.Line || !isRoomBehind(u)))
                || IsBelowClass(spot) || IsUnderName(spot) || Has(Before(spot), """\w""")) return false;
            if (Has(Replace(MeetingWords, Scrub(after)), "[A-Za-z]{4}") && !IsOnlyPlace(after)) return true;
            return IsBeforeTime(spot) && Enumerable.Range(0, Usual.Count).Any(i => Usual[i] is { } u && IsBeforeTime(new Spot(i, u.Range, u.Code)));
        }

        /// <summary>Another class stands over it, and no time between them. "DH 2210" is the room of the one before.</summary>
        bool IsBelowClass(Spot spot) => IndexOfLast(0, spot.Line, i => Times[i] || IsClassLine(i)) is { } over && !Times[over];

        bool IsClassLine(int i) => HasClass(i) || Usual[i] is { } u && IsTitledBehind(new Spot(i, u.Range, u.Code));

        /// <summary>"Calculus" stands right over it. The name of a student does so on every page.</summary>
        bool IsUnderName(Spot spot)
        {
            if (LastFilledBefore(spot.Line) is not { } over || over < From || !IsName(over)) return false;
            return Lines.Count(l => l == Lines[over]) == 1;
        }

        /// <summary>The line right over this one has a time.</summary>
        bool IsUnder(int i, bool orDays = false) => LastFilledBefore(i) is { } over && (Times[over] || orDays && Days[over]);

        /// <summary>The number of the registrar, a section or a room: "CRN 12-345", "12-345 MATH 101 Calculus" and "9:00 - 9:50 26-100 KIN 216". Right behind it is the class.</summary>
        public bool IsBeforeCode(Spot spot)
        {
            var line = Lines[spot.Line];
            var end = spot.Range.End;
            if (Has(line[..spot.Range.At], """(?i)\bcrn\W*$""")) return true;
            if (CourseCode(line[end..], NoClasses) is not { } code || Buildings.Contains(LetterPrefix(code.Code))) return false;
            return !Has(line.Substring(end, code.Range.At), """\w""");
        }

        /// <summary>Three numbers and more, each another one with its own time under it: none of them is the room of the one before.</summary>
        bool IsTimeUnderEach => Spots.Count > 2 && Spots.Select(s => s.Code).Distinct(StringComparer.Ordinal).Count() == Spots.Count && Spots.All(s => TimeUnder(s) != null);

        /// <summary>The number names a class with a time, and is not the room of one.</summary>
        public bool IsNumberClass(Spot spot)
        {
            if ((TimeUnder(spot) ?? (IsTimesFirst ? TimeOver(spot) : null)) == null || !IsClass(spot)) return false;
            if (Spots.Any(s => s.Line == spot.Line && s.Range.At < spot.Range.At) && TableCells(Lines[spot.Line]).Count < 3) return false;
            return IsTitled(spot) || Times[spot.Line] || !IsUnderTime(spot) || HasTimeEach;
        }

        /// <summary>Each number that is alone on its line has a name over it, "Calculus", "2.105" and then the time, and no other line can be the room.</summary>
        public bool AreRoomsOfNames(List<Spot> classes) => classes.All(spot =>
        {
            if (IsTitled(spot) || Times[spot.Line] || LastFilledBefore(spot.Line) is not { } over || !IsName(over) || TimeUnder(spot) is not { } time) return false;
            return !(FirstFilledFrom(time + 1) is { } next && (IsOnlyPlace(Lines[next]) || Usual[next] != null));
        });

        /// <summary>What is a class beside these: one with a title and no time, "6.1010 Programming" and "TBA", and where they stand behind their times each number that does.</summary>
        public List<Spot> OthersLike(List<Spot> classes)
        {
            bool isBehindTime(Spot spot) => ClockSpan(Lines[spot.Line]) is { } t && t.Range.At < spot.Range.At;
            var areBehind = classes.Any(isBehindTime);
            // "8.02-001"
            bool hasSection(Spot spot) => Has(After(spot), """^-\d{3}\b""");
            return [.. Spots.Where(s => IsTitled(s) && (!CouldBeWhen(s.Code) || hasSection(s) || IsTimesFirst && TimeOver(s) == null) || areBehind && isBehindTime(s))];
        }

        /// <summary>"Monday 14.09", "14.09 Mon 9:00 Calculus", and "14.09" over "Mon 9:00 Calculus"</summary>
        bool IsDate(Spot spot)
        {
            var before = Before(spot);
            static bool hasWords(string text) => Has(Replace(MeetingWords, Scrub(text)), "[A-Za-z]{4}") && !IsOnlyPlace(text);
            static bool beginsWithDay(string text) => WeekdaySpans(text) is [var first, ..] && first.Days.Count == 1 && !Has(text[..first.Range.At], """\w""");
            if (WeekdaySpans(before).Any(d => d.Days.Count == 1 && !Has(before[d.Range.End..], """\w"""))) return true;
            var after = After(spot);
            if (Has(after, """\w""")) return beginsWithDay(after) && hasWords(after);
            return FirstFilledFrom(spot.Line + 1) is { } next && Times[next] && beginsWithDay(Lines[next]) && hasWords(Lines[next]);
        }

        /// <summary>The dates among the numbers. "Mon 18.06" and "Tue 18.06" are no dates, as no year has both.</summary>
        public List<Spot> Dates
        {
            get
            {
                static List<int> parts(Spot spot) => [.. spot.Code.Split('.', StringSplitOptions.RemoveEmptyEntries).Select(ToInt).OfType<int>()];
                var all = Spots.Where(s => CouldBeWhen(s.Code) && IsDate(s)).ToList();
                var dates = all.Where(s => parts(s)[1] < 13).ToList();
                var written = new List<(int Day, int Month, int Weekday)>();
                foreach (var spot in dates)
                {
                    var spans = WeekdaySpans(Lines[spot.Line]);
                    if (spans.Count == 0 && FirstFilledFrom(spot.Line + 1) is { } next) spans = WeekdaySpans(Lines[next]);
                    if (spans.Count == 0 || spans[0].Days.Count == 0) continue;
                    written.Add((parts(spot)[0], parts(spot)[1], spans[0].Days[0]));
                }
                // The year of classes that begin in August.
                bool fits(int year) => written.All(one =>
                {
                    var date = new DateTime(one.Month < 8 ? year + 1 : year, 1, 1).AddMonths(one.Month - 1).AddDays(one.Day - 1);
                    return date.Day == one.Day && (int)date.DayOfWeek + 1 == one.Weekday;
                });
                return Enumerable.Range(2020, 28).Any(fits) ? all : [.. all.Where(s => parts(s)[1] > 12)];
            }
        }

        /// <summary>The timetable says that "18.06" is no hour and no day: its class has a day of the week or a date, and a time besides.</summary>
        public bool IsNoTime(Spot spot)
        {
            if ((TimeUnder(spot) ?? TimeOver(spot)) == null) return false;
            if (IsUnderDays[spot.Line]) return true;
            // Its own lines go from the class before it to the one behind it.
            var earlier = Spots.FindLastIndex(s => s.Line < spot.Line);
            var later = Spots.FindIndex(s => s.Line > spot.Line);
            int first = earlier < 0 ? 0 : Spots[earlier].Line + 1, last = later < 0 ? Lines.Count : Spots[later].Line;
            int low = Math.Min(first, spot.Line), high = Math.Max(last, spot.Line + 1);
            return Enumerable.Range(low, high - low).Any(i => IsDated[i])
                || Enumerable.Range(0, spot.Line).Any(i => !Times[i] && IsDated[i]);
        }
    }

    static readonly Dictionary<string, string> NoClasses = [];

    static string Prefix3(string s) => s.Length > 3 ? s[..3] : s;

    /// <summary>The classes of a timetable whose codes have one digit. "PWR 1", of a subject this doesn't know, needs a second class like it.</summary>
    static HashSet<string> OneDigitClasses(List<string> text)
    {
        if (!text.Any(l => OneDigitCodes(l).Count > 0)) return [];
        var page = new CodePage(text, OneDigitCodes);
        page.Spots = [.. page.Spots.Where(s => !page.IsWordOfOther(s, text))];
        page.Others = [.. page.Others.Where(s => !page.IsWordOfOther(s, text))];
        page.Settle();
        static bool isLettered(Spot spot) => Has(spot.Code, """\d[A-Z]""");
        static bool isKnown(Spot spot) => IsKnownSubject(LetterPrefix(spot.Code));
        // "Math 1" is mostly the name of a class: as a code it begins a line that has the time too.
        bool isWord(Spot spot) => !isLettered(spot) && Has(Sub(text[spot.Line], spot.Range), "^[A-Z][a-z]");
        // "EWRT 1A Composition MW 1:30 PM" says all of a class in one line.
        bool isWhole(Spot spot) => isLettered(spot) && page.IsTitled(spot) && page.IsBeforeTime(spot);
        var classes = page.Spots.Where(page.IsClass).ToList();
        // With a letter behind its digit a code of a known subject is hardly a room, and where it is one the rest tells it from a class, as "MATH 151".
        List<Spot> lettered = page.IsByName ? [] : [.. page.Spots.Concat(page.Others).Where(s => isKnown(s) && isLettered(s) && !page.IsTitle(s, text))];
        var known = classes.Where(s => isKnown(s) && !isWord(s)).Concat(lettered).Concat(classes.Where(s => !isKnown(s) && isWhole(s)))
            .Select(s => s.Code).ToHashSet(StringComparer.Ordinal);
        var others = classes.Where(s => isKnown(s) ? isWord(s) && page.IsBeforeTime(s) : s.Code.Length < 9 && !page.IsUnderTime(s) && (page.TimeUnder(s) ?? page.TimeOver(s)) != null)
            .Select(s => s.Code).ToHashSet(StringComparer.Ordinal);
        HashSet<string> both = new(known.Union(others), StringComparer.Ordinal);
        return both.Count > 1 ? both : known;
    }

    /// <summary>"18.06" and "9.40" could be an hour or a day too, and "21M.301", "6.1010" and "2.75" could not.</summary>
    static bool CouldBeWhen(string code)
    {
        if (FirstMatch("""^(\d{1,2})\.(\d\d)$""", code) is not { } m || ToInt(m[1]) is not { } a || ToInt(m[2]) is not { } b) return false;
        return a < 24 && b < 60 || a < 32 && b < 13;
    }

    /// <summary>The classes of a timetable whose codes have a dot, or a dash. Where all of them could be hours or days, each has to have its own time.</summary>
    static HashSet<string> NumberClasses(List<string> text, Func<string, List<(Span Range, string Code)>> codes)
    {
        if (!text.Any(l => codes(l).Count > 0)) return [];
        var page = new CodePage(text, codes);
        // "3.00" and "1.50" are numbers of credits, and "9.00 Introduction to Psychology" a class.
        var dates = page.Dates.Select(s => s.Line).ToHashSet();
        page.Spots = [.. page.Spots.Where(s => !(Has(s.Code, """\.(?:0+|50)$""") && !page.IsTitled(s) || CouldBeWhen(s.Code) && dates.Contains(s.Line) || page.IsBeforeCode(s)))];
        page.Settle();
        var classes = page.Spots.Where(page.IsNumberClass).ToList();
        if (classes.Count == 0 || page.AreRoomsOfNames(classes)) return [];
        if (page.HasUsualClass)
            return !page.EndsWithTime ? [] : classes.Where(s => page.IsSure(s) && (!CouldBeWhen(s.Code) || page.IsNoTime(s))).Select(s => s.Code).ToHashSet(StringComparer.Ordinal);
        if (classes.All(s => CouldBeWhen(s.Code)))
        {
            classes = [.. classes.Where(page.IsNoTime)];
            if (classes.All(s => Has(s.Code, "[05]$")) && page.Spots.Any(s => page.TimeUnder(s) == null && !page.IsUnderTime(s))) return [];
        }
        return classes.Count == 0 ? [] : classes.Concat(page.OthersLike(classes)).Select(s => s.Code).ToHashSet(StringComparer.Ordinal);
    }

    /// <summary>A usual code is the class of a title, "Physics 1 PHYS 2425". "DH 2210" behind "15-112 Lecture" is its room.</summary>
    internal static bool HasUsualCode(string title)
    {
        if (CourseCode(title, NoClasses) is not { } code) return false;
        var letters = LetterPrefix(code.Code);
        var before = title[..code.Range.At];
        return IsKnownSubject(letters) && letters != "SCI" || OtherCodes(before).Any(c => !Has(before[c.Range.End..], """\w"""));
    }

    /// <summary>The same for the titles of a calendar or a JSON file, "MATH 1A Lecture". `Count` is 2 for what comes every week, and `IsCourse` says that "course" is written before it.</summary>
    static HashSet<string> ClassesOfTitles(IEnumerable<(string Text, int Count, bool IsCourse)> all)
    {
        var titles = all.Where(t => !HasUsualCode(t.Text)).ToList();
        List<(string Code, bool IsFirst, bool IsSure, int Count)> inPlace(Func<string, List<(Span Range, string Code)>> find)
        {
            var found = new List<(string, bool, bool, int)>();
            foreach (var title in titles)
            {
                foreach (var one in find(title.Text))
                {
                    string before = title.Text[..one.Range.At], after = title.Text[one.Range.End..];
                    var isFirst = !Has(WithoutKind(before + "x"), """\w\w""");
                    if (!(isFirst || Has(before, """[(\[]$| (?:-|::?) $"""))) continue;
                    var hasKind = Has(after, SectionAfter) || Has(after, """(?i)^\W*(?:lec|rec|lab|dis|recitation|discussion|seminar)\b""") || isFirst && Has(before, "[A-Za-z]{3}") || Has(before, " :: $");
                    found.Add((one.Code, isFirst, hasKind || isFirst && title.IsCourse, title.Count));
                }
            }
            return found;
        }
        // "SOCCER 2" is a team, and "PWR 1 Lecture" a class.
        var digits = inPlace(OneDigitCodes).Where(f => IsKnownSubject(LetterPrefix(f.Code)) || f.IsSure).ToList();
        // "9.30 Gym" and "Chess club (12-205)" are no classes, also when they come every week. "18.06 Lecture" is one, and then "8.02 Physics" is too. So are two
        // titles that begin with a number which is no hour, and "6.S081 Operating Systems" alone.
        var numbers = inPlace(DottedCodes).Concat(inPlace(DashedCodes)).ToList();
        var sure = numbers.Where(f => f.IsSure).Select(f => f.Code).ToHashSet(StringComparer.Ordinal);
        var counts = numbers.GroupBy(f => f.Code, StringComparer.Ordinal).ToDictionary(g => g.Key, g => g.Sum(f => f.Count), StringComparer.Ordinal);
        var likely = numbers.Where(f => f.IsFirst && !IsLikeHour(f.Code) && counts[f.Code] > 1).Select(f => f.Code).ToHashSet(StringComparer.Ordinal);
        var lettered = likely.Where(c => Has(c, "[A-Z]"));
        return new(digits.Select(f => f.Code).Union(sure).Union(sure.Count == 0 && likely.Count < 2 ? lettered : likely), StringComparer.Ordinal);
    }

    /// <summary>"9.30" and "18.15", as people write hours. "18.06" is none of those.</summary>
    static bool IsLikeHour(string code) => CouldBeWhen(code) && Has(code, "[05]$");

    /// <summary>"Monday 14:00 MATH1A lecture": a class as it is typed in.</summary>
    static string? TypedCode(string line)
    {
        if (FirstMatch("""(?i)^\w+day \d{1,2}:\d\d(?: am)? (\S+(?: \S+)?) (?:lecture|tutorial)$""", line)?[1] is not { } code) return null;
        return IsOtherCode(code) ? string.Concat(code.Where(c => !char.IsWhiteSpace(c))) : null;
    }

    /// <summary>"MATH1A", "PWR 1", "18.06" and "15-112", but not "WEEK 1".</summary>
    internal static bool IsOtherCode(string code) => IsOneDigitCourseCode(code) && !IsCounted(LetterPrefix(code)) || IsNumberCourseCode(code);

    /// <summary>The usual codes that stand for others while a timetable is read (the Mac's StandIns).</summary>
    internal sealed class LentCodes
    {
        readonly Dictionary<string, string> codes = new(StringComparer.Ordinal);   // "MATH1A": "MATH151"
        readonly HashSet<string> written;                                          // those that are on the timetable itself
        readonly IReadOnlyList<EventName> events;

        /// <summary>`texts` are the timetable, and `more` what else can have a usual code.</summary>
        public LentCodes(HashSet<string> written, IEnumerable<string> texts, IEnumerable<string> more, IReadOnlyList<EventName>? events = null)
        {
            this.written = written;
            this.events = events ?? [];
            var all = written.Order(StringComparer.Ordinal).ToList();
            if (all.Count == 0) return;
            var taken = texts.Concat(more).SelectMany(t => Matches("""(?<!\d)\d{3}(?!\d)""", t)).ToHashSet(StringComparer.Ordinal);
            using var free = Enumerable.Range(151, 849).Select(n => n.ToString(System.Globalization.CultureInfo.InvariantCulture)).Where(n => !taken.Contains(n)).GetEnumerator();
            foreach (var code in all)
            {
                var letters = LetterPrefix(code);
                if (!free.MoveNext()) return;
                codes[code] = (Subjects.Contains(letters) ? letters : "MATH") + free.Current;
            }
        }

        /// <summary>A class of the word lists called "MATH151" keeps its name, so no stand-in has its number.</summary>
        public static LentCodes For(HashSet<string> written, UploadedText text, string? grid, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
            IReadOnlyList<EventName>? events = null)
        {
            var more = nicknames.SelectMany(n => new[] { n.Word, n.Code, n.ClassName }).ToList();
            foreach (var (code, name) in classes) { more.Add(code); more.Add(name); }
            foreach (var one in events ?? []) { more.Add(one.Word); more.Add(one.Name); }
            return new(written, new[] { grid, text.Plain }.OfType<string>(), more, events);
        }

        /// <summary>A text with the stand-ins. A blank stays, as rooms are told apart from classes by it.</summary>
        public string Lent(string text, bool all = false) => string.Join("\n", text.Split('\n').Select(original =>
        {
            // "MATH-001A-03" is a section of MATH 1A.
            var line = original;
            foreach (var code in codes.Keys)
                if (line.Contains('0') && char.IsLetter(code[0]))
                    line = Replace($"\\b({LetterPrefix(code)}[ -]?)0{{1,2}}(?={string.Concat(code.SkipWhile(char.IsLetter))}\\b)", line, "$1");
            var @out = new StringBuilder(line);
            foreach (var one in OtherCodes(line).OrderByDescending(c => c.Range.At))
            {
                if (!(all || written.Contains(one.Code)) || !codes.TryGetValue(one.Code, out var code)) continue;
                var letters = LetterPrefix(code);
                var was = Sub(line, one.Range);
                var gap = was.Contains('\t') ? "\t" : Has(was, """[ -]|^\d""") ? " " : "";
                @out.Remove(one.Range.At, one.Range.Length).Insert(one.Range.At, letters + gap + code[letters.Length..]);
            }
            return @out.ToString();
        }));

        public List<Nickname> Lent(IReadOnlyList<Nickname> nicknames) =>
            [.. nicknames.Select(n => new Nickname(Lent(n.Word, all: true), n.ClassName, Lent(n.Code, all: true), n.Tutorials))];

        public Dictionary<string, string> Lent(IReadOnlyDictionary<string, string> classes)
        {
            var @out = new Dictionary<string, string>(classes, StringComparer.Ordinal);
            foreach (var (code, stand) in codes) if (classes.TryGetValue(code, out var name)) @out[stand] = name;
            return @out;
        }

        /// <summary>A one-off event with such a code in its name ("CS 1 Review") keeps it: its word list has it that way.</summary>
        public List<CalendarEvent> Lent(List<CalendarEvent> calendar) =>
            [.. calendar.Select(e => EventMeeting(e.Summary, events) == null && !HasUsualCode(e.Summary) ? e with { Summary = Lent(e.Summary) } : e with { })];

        /// <summary>What was read, with its own codes again.</summary>
        public string Returned(string text)
        {
            foreach (var (key, value) in codes)
            {
                string letters = LetterPrefix(key), stand = LetterPrefix(value), number = value[stand.Length..];
                if (!text.Contains(number, StringComparison.Ordinal)) continue;
                text = Replace($"\\b{stand} {number}\\b", Replace($"\\b{value}\\b", text, key), letters.Length == 0 ? key : $"{letters} {key[letters.Length..]}");
            }
            return text;
        }

        public List<ClassSlot> Returned(List<ClassSlot> slots)
        {
            // A class comes again each week.
            var known = new Dictionary<string, string>(StringComparer.Ordinal);
            string own(string text)
            {
                if (known.TryGetValue(text, out var one)) return one;
                return known[text] = Returned(text);
            }
            return [.. slots.Select(s => new ClassSlot(s.Start, own(s.Course), s.Kind, own(s.Room), own(s.ClassName), s.End))];
        }

        /// <summary>The classes of these two weeks, read with the stand-ins.</summary>
        public List<ClassSlot> Read(UploadedText text, string? grid, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
            DateTime? lastDay = null, DateTime? firstDay = null) =>
            Returned(ReadUpload(new UploadedText(Lent(text.Plain), text.Calendar is { } calendar ? Lent(calendar) : null), grid is null ? null : Lent(grid), start,
                Lent(nicknames), Lent(classes), lastDay, firstDay, events));
    }

    /// <summary>The codes of another shape that a timetable was found to have. It is asked for every two weeks of a term, and the answer is the same for all.</summary>
    internal sealed class KeptCodes
    {
        readonly Lock gate = new();
        readonly Dictionary<string, HashSet<string>> codes = new(StringComparer.Ordinal);

        public HashSet<string> Codes(string key, Func<HashSet<string>> find)
        {
            lock (gate)
            {
                if (codes.TryGetValue(key, out var known)) return known;
                return codes[key] = find();
            }
        }
    }

    /// <summary>The stand-ins for a timetable, or null for one without such codes, which is nearly every one.</summary>
    internal static LentCodes? StandIns(UploadedText text, string? grid, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
        IReadOnlyList<EventName>? events = null)
    {
        var key = string.Join("\n", grid ?? "", string.Join("|", nicknames.Select(n => $"{n.Word}={n.ClassName}={n.Code}")),
            string.Join("|", classes.Select(c => $"{c.Key}={c.Value}").Order(StringComparer.Ordinal)));
        var written = text.Kept.Codes(key, () =>
        {
            var found = WrittenCodes([.. new[] { grid, text.Plain }.OfType<string>()], text.Calendar, nicknames);
            return found.Count == 0 || text.Calendar != null ? found : Harmless(found, text, grid, start, nicknames, classes, events);
        });
        if (written.Count == 0) return null;
        return LentCodes.For(written, text, grid, nicknames, classes, events);
    }

    /// <summary>The codes among these that cost no class with a usual code: read without them, the timetable has no class that is gone with them. "SCI 5 MATH 101" is
    /// MATH 101 in the room SCI 5. Those at the time of a class that is gone go first, and where that doesn't bring it back, all do.</summary>
    static HashSet<string> Harmless(HashSet<string> found, UploadedText text, string? grid, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes,
        IReadOnlyList<EventName>? events)
    {
        var joined = string.Join("\n", new[] { grid, text.Plain }.OfType<string>());
        var starts = FirstDays(joined, start);
        var lines = joined.Split('\n').ToList();
        var before = starts.SelectMany(s => ReadUpload(text, grid, s, nicknames, classes, null, null, events)).ToList();
        if (before.Count == 0) return found;
        var usual = before.Select(s => s.Course).ToHashSet(StringComparer.Ordinal);
        // Only looked for when a class is gone, as a long timetable has many codes.
        var rooms = new Lazy<HashSet<string>>(() => AreAllRooms(usual, found, lines) ? usual
            : new(RoomsUnderTitles(found, lines).Union(UntimedCodes(usual, found, lines)), StringComparer.Ordinal));
        var known = new Dictionary<string, bool>(StringComparer.Ordinal);
        bool isNone(string code)
        {
            if (known.TryGetValue(code, out var isIt)) return isIt;
            return known[code] = rooms.Value.Contains(code) || IsNoClass(code, found, lines);
        }
        var codes = new HashSet<string>(found, StringComparer.Ordinal);
        for (var round = 0; round < 3; round++)
        {
            var lent = LentCodes.For(codes, text, grid, nicknames, classes, events);
            var after = starts.SelectMany(s => lent.Read(text, grid, s, nicknames, classes)).ToLookup(s => s.Start);
            // The new codes at the time of a class that is gone or has one of them for its room. null where it is as it was.
            HashSet<string>? fault(ClassSlot s)
            {
                var now = after[s.Start].ToList();
                if (now.FirstOrDefault(n => n.Course == s.Course && n.ClassName == s.ClassName || s.ClassName != s.Course && n.ClassName == s.ClassName) is { } same)
                {
                    var inRoom = OtherCodes(same.Room).Select(c => c.Code).Where(codes.Contains).ToHashSet(StringComparer.Ordinal);
                    return inRoom.Count == 0 || same.Room == s.Room ? null : inRoom;
                }
                var @new = now.Select(n => n.Course).Where(codes.Contains).ToHashSet(StringComparer.Ordinal);
                // "TECH 144" is the room of MATH 1A, as MATH 1A can be none.
                if (@new.Count > 0 && @new.All(IsDigitClass) && (!IsKnownSubject(LetterPrefix(s.Course)) || Buildings.Contains(LetterPrefix(s.Course)))) return null;
                return isNone(s.Course) ? null : @new;
            }
            var faults = before.Select(fault).OfType<HashSet<string>>().ToList();
            if (faults.Count == 0) return codes;
            var bad = faults.SelectMany(f => f).ToHashSet(StringComparer.Ordinal);
            if (bad.Count == 0) return [];
            codes.ExceptWith(bad);
            if (codes.Count == 0) return [];
        }
        return [];
    }

    /// <summary>Buildings, none of them a usual subject as POS is, that are written right behind a number with a dash: "2:00 PM - 3:20 PM 15-112 DH 2210". "26-100 KIN 216" is a room and a class.</summary>
    static readonly HashSet<string> Buildings = new(StringComparer.Ordinal) { "SCI", "DH", "WEH", "GHC", "BH", "HH", "SH", "MM", "CFA", "HBH", "TEP", "NSH" };

    /// <summary>"MATH1A", which is never a room.</summary>
    static bool IsDigitClass(string code) => Has(code, """^[A-Z]+\d[A-Z]""") && IsKnownSubject(LetterPrefix(code));

    /// <summary>The places of a code in a text, "DH 2210" for DH2210.</summary>
    static List<Span> Places(string code, string line)
    {
        var letters = LetterPrefix(code);
        var number = code[letters.Length..];
        if (!line.Contains(number, StringComparison.Ordinal)) return [];
        // Not kept with the other patterns: there is one for each code.
        return [.. Regex.Matches(line, $"(?<!\\w){letters}[ -]?{Regex.Escape(number)}(?!\\w)", RegexOptions.CultureInvariant, Patience).Select(m => new Span(m.Index, m.Length))];
    }

    /// <summary>What stands behind a code is its title, and no kind of meeting or place.</summary>
    static bool IsTitle(string after) => Has(Replace(MeetingWords, Scrub(after)), "[A-Za-z]{4}") && !IsOnlyPlace(after);

    static (Span Range, string Code)? FirstFound(string line, HashSet<string> found)
    {
        foreach (var one in OtherCodes(line)) if (found.Contains(one.Code)) return one;
        return null;
    }

    /// <summary>The code on this line is the room of the class over it: "15-112", "TR 2:00" and "LH 102" without a time of its own, "15-112 Programming" and "LH 102", or
    /// "MATH 1A", "Calculus" and "HUMN 112". "26-100" right over "KIN 216" is a room itself, but MATH 1A never is. `isKnown`: the code is of a subject this knows.</summary>
    static bool IsUnderClass(int i, bool isKnown, HashSet<string> found, List<string> lines)
    {
        static bool isName(string line) => IsTitle(line) && ClockSpan(line) == null && WeekdaySpans(line).Count == 0 && CourseCode(line, NoClasses) == null;
        if (FirstFound(lines[i], found) is { } own) return !isKnown || IsDigitClass(own.Code);
        if (IndexOfLast(0, i, k => FirstFound(lines[k], found) != null) is not { } over) return false;
        var one = FirstFound(lines[over], found)!.Value;
        var isSure = IsDigitClass(one.Code);
        if (isKnown && !isSure) return false;
        var between = lines.GetRange(over, i - over);
        if (between.Any(l => ClockSpan(l) != null))
            return !lines.Skip(i + 1).TakeWhile(l => FirstFound(l, found) == null).Any(l => ClockSpan(l) != null);
        if (IsTitle(lines[over][one.Range.End..])) return true;
        // The next name under the code would be its own title.
        return isSure && between.Any(isName) && !(isKnown && lines.Skip(i + 1).FirstOrDefault(l => Has(l, """\w""")) is { } next && isName(next));
    }

    /// <summary>"SCI 110" alone on its line has the time under it, and nothing stands under that: a class. As the room of "18.06" over it, it would have the time above
    /// it, and the second time its own room.</summary>
    static bool HasLastTime(int i, Span place, HashSet<string> found, List<string> lines)
    {
        if (Has(lines[i][..place.At] + lines[i][place.End..], """\w""")) return false;
        var under = lines.Skip(i + 1).TakeWhile(line => FirstFound(line, found) == null).Where(l => Has(l, """\w""")).ToList();
        if (under.Count == 0 || ClockSpan(under[0]) == null) return false;
        return !under.Skip(1).Any(l => ClockSpan(l) == null && (IsOnlyPlace(l) || CourseCode(l, NoClasses) != null));
    }

    /// <summary>The class that was read with a usual code is none, now that the class of its line is known: "DIS 104", "MW 110", "Physics II 12.0 units", "MATH-001A" for
    /// MATH1A, and the room of a class, "15-112" over its time and "DH 2210".</summary>
    static bool IsNoClass(string code, HashSet<string> found, List<string> lines)
    {
        var letters = LetterPrefix(code);
        var isBuilding = Buildings.Contains(letters);
        var isKnown = IsKnownSubject(letters) && !isBuilding;
        if (IsCounted(letters) || Has(letters, "^I{1,3}$") || found.Contains(letters + code[letters.Length..].TrimStart('0'))) return true;
        // "PHYSICS 1A" is a title of PHYS 2425.
        if (isKnown && found.Any(f => Prefix3(LetterPrefix(f)) == Prefix3(letters))) return false;
        return Enumerable.Range(0, lines.Count).All(i =>
        {
            var line = lines[i];
            return Places(code, line).All(place =>
            {
                string before = line[..place.At], after = line[place.End..];
                var earlier = OtherCodes(before);
                var at = earlier.FindLastIndex(c => found.Contains(c.Code));
                if (at >= 0)
                {
                    var last = earlier[at];
                    var between = before[last.Range.End..];
                    // "SCI 5 SCI 110" is a room and its class.
                    if (Buildings.Contains(LetterPrefix(last.Code)) && !Has(between, """\w""")) return false;
                    if (ClockSpan(between) != null) return !isKnown || IsUnderClass(i, true, found, lines);
                    // "CS 2A TECH 144", as CS 2A is no room.
                    if (isKnown || !Has(between, """\w""") && !isBuilding && !Has(last.Code, """^[A-Z]+\d[A-Z]""")) return false;
                }
                if (isBuilding && FirstFound(after, found) != null) return true;
                return !IsTitle(after) && (isBuilding ? !HasLastTime(i, place, found, lines) : IsUnderClass(i, isKnown, found, lines));
            });
        });
    }

    /// <summary>All classes that were read with a usual code are rooms: each stands under the time of a class of another shape that has a title, "18.06 Linear Algebra",
    /// "MWF 9:00", "CHEM 205", and no time is under it.</summary>
    static bool AreAllRooms(HashSet<string> codes, HashSet<string> found, List<string> lines)
    {
        bool hasTitle = false, hasTime = false, isRoomLast = false;
        var rooms = 0;
        foreach (var line in lines)
        {
            if (FirstFound(line, found) is { } one)
            {
                var after = line[one.Range.End..];
                (hasTitle, hasTime, isRoomLast) = (IsTitle(after), ClockSpan(after) != null, false);
            }
            else if (codes.Any(c => Places(c, line).Count > 0))
            {
                if (!hasTitle || !hasTime || !codes.All(code => Places(code, line).All(p => !IsTitle(line[p.End..])))) return false;
                isRoomLast = true;
                rooms++;
            }
            else if (ClockSpan(line) != null)
            {
                // A second time has its own room under it, or MATH 101 is a class over its time.
                if (isRoomLast) return false;
                hasTime = true;
            }
        }
        return rooms > 0;
    }

    /// <summary>The rooms of a timetable that has a code, its title, a room and a time for each class, the first with a code of another shape: "15-112", "Programming",
    /// "HUMN 112", "MWF 9:00". None if a single class has another order, or if the name of a class could be under one of the rooms.</summary>
    static HashSet<string> RoomsUnderTitles(HashSet<string> found, List<string> lines)
    {
        HashSet<string> rooms = new(StringComparer.Ordinal), heads = new(StringComparer.Ordinal);
        bool isOpen = false, hasTitle = false;
        int? room = null;
        var count = 0;
        for (var i = 0; i < lines.Count; i++)
        {
            var line = lines[i];
            var rest = line;
            var number = FirstFound(line, found);
            if ((number?.Code ?? CourseCode(line, NoClasses)?.Code) is { } code)
            {
                var range = number?.Range ?? Places(code, line).FirstOrDefault();
                rest = line[range.End..];
                if (number == null && isOpen)
                {
                    if (!hasTitle || room != null || ClockSpan(line) != null || IsTitle(rest)) return [];
                    (room, count) = (i, count + 1);
                    rooms.Add(code);
                    continue;
                }
                // The first class has the other shape, and each class has its time before the next one.
                if (isOpen || heads.Count == 0 && number == null) return [];
                heads.Add(code);
                (isOpen, hasTitle, room) = (true, IsTitle(rest), null);
            }
            if (ClockSpan(rest) != null) isOpen = false;
            else if (isOpen && IsTitle(rest) && WeekdaySpans(rest).Count == 0)
            {
                if (room == i - 1 && !Has(rest, PersonLine)) return [];
                hasTitle = true;
            }
        }
        if (!(count > 1 && !isOpen)) return [];
        rooms.ExceptWith(heads);
        return rooms;
    }

    /// <summary>A code or a time of a timetable, in the order they are written.</summary>
    sealed record Mark(int Line, int Place, string? Code, bool IsNew, bool IsTitled);

    static List<Mark> Marks(HashSet<string> usual, HashSet<string> found, List<string> lines)
    {
        // By their numbers, as a long timetable has too many codes to look for each on every line.
        var codes = usual.ToLookup(c => c[LetterPrefix(c).Length..], StringComparer.Ordinal);
        return [.. lines.SelectMany((line, i) =>
        {
            var numbers = new HashSet<string>(StringComparer.Ordinal);
            var word = 0;
            for (var k = 0; k <= line.Length; k++)
            {
                if (k < line.Length && (char.IsLetter(line[k]) || char.IsNumber(line[k]))) continue;
                if (k > word) numbers.Add(string.Concat(line[word..k].SkipWhile(char.IsLetter)));
                word = k + 1;
            }
            Mark mark(Span range, string code, bool isNew) => new(i, range.At, code, isNew, IsTitle(line[range.End..]));
            var all = OtherCodes(line).Where(c => found.Contains(c.Code)).Select(c => mark(c.Range, c.Code, true)).ToList();
            all.AddRange(numbers.SelectMany(n => codes[n]).SelectMany(code => Places(code, line).Select(p => mark(p, code, false))));
            if (ClockSpan(line) is { } time) all.Add(new Mark(i, time.Range.At, null, false, false));
            return all.OrderBy(m => m.Place);
        })];
    }

    /// <summary>The usual codes that have no time of their own beside classes of another shape that have one: "TECH 144" in "2:00pm", "10-301 Lecture", "Intro to OOP",
    /// "TECH 144", and "PSYC 1101 Psychology", "Online" under the last class. Only where a class of another shape stands at a time alone, so that these are no rooms.</summary>
    static HashSet<string> UntimedCodes(HashSet<string> usual, HashSet<string> found, List<string> lines)
    {
        var all = Marks(usual, found, lines);
        var isTimeFirst = all.Count > 0 && all[0].Code == null;
        var groups = new List<List<Mark>>();
        for (var i = 0; i < all.Count; i++)
        {
            var mark = all[i];
            var isTime = mark.Code == null;
            var isTimed = groups.Count > 0 && groups[^1].Any(m => m.Code == null);
            // Behind its time a class has only its room, and that has no time and no title.
            var isRoom = !mark.IsTitled && (i + 1 == all.Count || all[i + 1].Code != null);
            var isNext = isTimeFirst ? isTime : !isTime && isTimed && !isRoom;
            if (groups.Count == 0 || isNext) groups.Add([mark]); else groups[^1].Add(mark);
        }
        if (!groups.Any(group => group.Any(m => m.Code == null) && group.Any(m => m.IsNew) && group.All(m => m.Code == null || m.IsNew))) return [];
        // What stands between two codes.
        string between(Mark a, Mark b)
        {
            var end = lines[b.Line][..b.Place];
            var start = a.Place + a.Code!.Length;
            if (a.Line == b.Line) return end[Math.Min(start, b.Place)..];
            return string.Join("\n", [lines[a.Line][Math.Min(start, lines[a.Line].Length)..], .. lines.GetRange(a.Line + 1, b.Line - a.Line - 1), end]);
        }
        var @out = new HashSet<string>(usual, StringComparer.Ordinal);
        foreach (var group in groups)
        {
            var isTimed = group.Any(m => m.Code == null);
            for (var i = 0; i < group.Count; i++)
            {
                var mark = group[i];
                if (mark.Code == null || mark.IsNew) continue;
                var at = i == 0 ? -1 : group.FindLastIndex(i - 1, i, m => m.IsNew);
                var over = at >= 0 ? group[at] : null;
                // "26-100" right before "KIN 216" is the room of a class.
                var isBeside = over != null && !Has(between(over, mark), "[A-Za-z]{3}");
                var isRoom = over != null && !isBeside && !mark.IsTitled;
                if (isTimed ? !isRoom : isTimeFirst) @out.Remove(mark.Code);
            }
        }
        return @out;
    }

    /// <summary>Days from which two weeks have classes of each part of a timetable: the days that are written in it, or just `start`.</summary>
    static List<DateTime> FirstDays(string text, DateTime start)
    {
        var lines = text.Split('\n');
        var most = Math.Max(1, Math.Min(12, 6000 / Math.Max(1, lines.Length)));
        var days = lines.Select(l => Has(l, "(?i)" + WrittenDate) ? ExplicitDate(l, start) : null).OfType<DateTime>().Distinct().Order().ToList();
        var firsts = new List<DateTime>();
        foreach (var day in days) if (firsts.Count == 0 || (day - firsts[^1]).TotalSeconds >= 13 * 86_400) firsts.Add(day);
        if (firsts.Count == 0) return [start];
        return firsts.Count <= most ? firsts : [.. Enumerable.Range(0, most).Select(i => firsts[i * firsts.Count / most])];
    }

    /// <summary>The codes of another shape that seem to be classes of a timetable.</summary>
    internal static HashSet<string> WrittenCodes(IReadOnlyList<string> texts, List<CalendarEvent>? calendar, IReadOnlyList<Nickname> nicknames)
    {
        var written = new HashSet<string>(StringComparer.Ordinal);
        if (calendar != null) written = ClassesOfTitles(calendar.Select(e => (e.Summary, e.Rrule.Length == 0 ? 1 : 2, false)));
        else
            foreach (var text in texts)
                if (Has(text, """[A-Za-z]{2}[ \t-]*[1-9][A-Z]{0,2}\b|\b\d{1,2}[A-Z]{0,3}\.[\dA-Z]|\b\d\d-\d{3}""") && !text.Contains("· class ·", StringComparison.Ordinal))
                    written.UnionWith(OtherClasses(text));
        // A class that a word list calls "Math 1", without a code, is read by that name.
        return new(written.Where(code => !nicknames.Any(n => n.Code.Length == 0 && PlainName(n.Word) == code && PlainName(n.ClassName) != code && n.Word != n.Word.ToUpperInvariant())),
            StringComparer.Ordinal);
    }

    static HashSet<string> OtherClasses(string text)
    {
        if (TypedCode(text.Trim()) is { } typed) return new(StringComparer.Ordinal) { typed };
        if (Has(text, """^\s*[\[{]"""))
        {
            var titles = Re(@"""(title|summary|course|class|name|code)""\s*:\s*""([^""\n]*)""").Matches(text)
                .Select(m => (m.Groups[2].Value, 1, Has(m.Groups[1].Value, "^c")));
            return ClassesOfTitles(titles);
        }
        // A line this long is no class (parseLoose).
        var lines = text.Split('\n').Where(l => l.Length < 4000).ToList();
        var found = new HashSet<string>(StringComparer.Ordinal);
        Func<List<string>, HashSet<string>>[] kinds = [OneDigitClasses, l => NumberClasses(l, DottedCodes), l => NumberClasses(l, DashedCodes)];
        foreach (var kind in kinds)
        {
            var classes = kind(lines);
            // For the next kind these are usual codes.
            if (classes.Count > 0) lines = [.. new LentCodes(classes, lines, []).Lent(string.Join("\n", lines)).Split('\n')];
            found.UnionWith(classes);
        }
        return found;
    }
}

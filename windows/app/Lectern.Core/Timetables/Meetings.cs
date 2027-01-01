// The class that a line names, and its room.
using System.Text.RegularExpressions;

namespace Lectern.Core;

internal static partial class TimetableText
{
    /// <summary>What is left of a line without its days, dates and times, with blanks or a `mark` in their place.</summary>
    internal static string Scrub(string text, string mark = " ")
    {
        var answers = scrubbed.GetOrAdd(mark, static _ => new());
        return answers.Has(text, out var found) ? (string)found! : (string)answers.Keep(text, WithoutTimes(text, mark))!;
    }

    static readonly System.Collections.Concurrent.ConcurrentDictionary<string, Answers<object?>> scrubbed = new(StringComparer.Ordinal);

    static string WithoutTimes(string text, string mark)
    {
        var line = ColonTimes(text);
        var ranges = WeekdaySpans(line).Select(s => s.Range).Concat(HourRanges(line).Select(h => h.Range)).ToList();
        if (ClockSpan(line) is { } clock) ranges.Add(clock.Range);
        var s = $" {Blanked(line, ranges, mark)} ";
        const string half = "(?:" + DayHalfOrLetter + ")?";
        string[] patterns =
        [
            """(?i)\d{1,2}:\d{2}\s*""" + half + """(?:\s*(?:-|to)\s*\d{1,2}:\d{2}\s*""" + half + ")?",
            """(?i)\d{1,2}\s*""" + DayHalf + """(?:\s*(?:-|to)\s*\d{1,2}(?::\d{2})?\s*""" + half + ")?",
            """\d{4}[-/]\d{2}[-/]\d{2}""",
            """(?i)\b(""" + MonthNames + """)\.?\s+\d{1,2}(?:st|nd|rd|th)?(?:,?\s+\d{4})?\b""",
            """\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b""",
            """(?i)\b(?:LEC|TUT|PRA|LAB|SEM)\d{4}\b""",
        ];
        foreach (var p in patterns) s = Replace(p, s, mark);
        return s;
    }

    /// <summary>The name on a line: without its days and times, its room, its number ("CRN: 17413") and its section ("LEC 001", "001", "Section 2").</summary>
    internal static string TitleWords(string line)
    {
        line = Replace("""(?i)\b(?:class (?:nbr|number|no|id)|crn|nbr|call (?:number|no))\b\W{0,3}\d{4,6}\b""", line);
        var s = Replace("""[|•·]|(?<=\s\s)(?:and|&|\+|/|-)(?=\s\s)|(?i:\bsect?(?:ion)?\.? ?\d{1,3}\b)|\b0\d{1,3}\b""",
            Replace(RoomWords, Replace("""\b(?!(?i:""" + RoomNames + """)\b)([A-Z][a-z]+|[IVX]+)\s+0\d{1,3}\b""", Scrub(line), "$1")));
        return TrimSpaces(Replace("""\s+""", s, " "));
    }

    /// <summary>The class of a word list that a line names. "Year 12 Physics" is one as a whole, and in "Calculus Section 001" and "Physics Group 01" its section
    /// stands behind it.</summary>
    internal static (string Course, string Kind, string ClassName)? ClassNamed(string text, IReadOnlyList<Nickname> nicknames)
    {
        var line = Replace("""^\W*\d{5,6}\b""", text);    // "21340 Statistics": its number at the registrar
        // "Physics Building 205" is no Physics.
        if (FirstMatch("""(?i)^\W*(\w.*?) (?:buildings?|bldg|cent(?:re|er)|library|tower|annexe?|complex|pavilion)\b.*\d""", line)?[1] is { } building && ClockSpan(line) is null
            && nicknames.Any(n => string.Equals(n.Word, building, StringComparison.OrdinalIgnoreCase))) return null;
        var whole = TrimSpaces(Replace("""\s+""", Scrub(line)));
        // "Calculus I, Section 001" and "Calculus I, Fall 2026" on Canvas give the class a second name, which every class has.
        var noName = """(?i)\b(?:""" + SectionNames + """)\b|""" + TermWords;
        foreach (var words in (string[])[whole, WithoutKind(whole)])
        {
            foreach (var n in nicknames)
            {
                if (!(Has(n.Word, """\d\d""") && !IsCourseCode(n.Word) && (words + " ").ToLowerInvariant().StartsWith(n.Word.ToLowerInvariant() + " ", StringComparison.Ordinal)
                    && Has(Replace(noName, n.Word), "[A-Za-z]{2}"))) continue;
                if (ClassMeeting(n.Word + " " + TitleWords(Drop(words, n.Word.Length)), nicknames) is { } found) return found;
            }
        }
        if (ClassMeeting(TitleWords(line), nicknames) is { } titled) return titled;
        // "Spanish Literature 001" is another class, and "Calculus Tutorial 003" and "Calculus Exam 01" are no lectures.
        if (WithoutSection(line) is var bare && bare != line && MeetingKind(line) is null or "lecture" && ClassMeeting(TitleWords(bare), nicknames) is { } sectionless) return sectionless;
        if (ClockSpan(line)?.Range is not { } time) return null;
        var ns = Blanked(line, WeekdaySpans(line).Select(s => s.Range));
        var before = ns[..time.At];
        var behind = Replace("""^(?:[\s,/&+-]|\band\b)+""", Scrub(ns[time.End..]));    // the days can stand there: "Monday, Wednesday"
        // "Music Theory MW 10:00 AM - 10:50 AM Olin Hall 210", or "Online": behind the time stands only a place.
        if (IsOnlyPlace(behind) && ClassNamed(before, nicknames) is { } early) return early;
        // "MW 10:00 AM - 10:50 AM Music Theory Olin Hall 210", but not "Music Building 210"
        var said = TrimSpaces(Replace("""\s+""", behind));
        if (Has(before, "[A-Za-z]{2}") || nicknames.FirstOrDefault(x => said.ToLowerInvariant().StartsWith(x.Word.ToLowerInvariant() + " ", StringComparison.Ordinal)) is not { } name) return null;
        // Its section says nothing, but "Business Analytics 001" is another class. "Hall 012" is a room.
        var place = Replace("^ (?:(?i:" + SectionNames + """)\.? ?)?0\d{1,3}\b""", Drop(said, name.Word.Length), "");
        if (place.Length == 0) return ClassMeeting(name.Word, nicknames);
        // "Physics 205" can be a room as well. The class is "Physics" in a field of its own, and before "205 Olin Hall", "2nd Floor", "#205" and "12-204".
        if ((IsOnlyPlace(place) || Has(place, """^ #\d+$""")) && !Has(place, """[A-Za-z]{2,} ?\d.*\d{3}|\d.*[A-Za-z]{2,}[ -]?\d{3}""")
            && (Has(behind, """(?i)^\s*""" + Regex.Escape(name.Word) + """ *\t""") || Has(place, """^ (?:#\d|\d+-\d|[A-Z]\d-\d|\d+(?:st|nd|rd|th)\b|\d+[A-Z]?(?: [A-Z][A-Za-z]*)+$)""")))
        {
            return ClassMeeting(name.Word, nicknames);
        }
        return IsOnlyPlace(place) && Has(place, "^ [A-Za-z]")
            && !Has(place, "^ (?:[^ ]+ )?(?:" + TitleGoesOn + """)|(?<!\b(?i:hall|room|rm|building|bldg|block|library|cent(?:re|er)|theat(?:re|er)|auditorium) )\b0\d\d\b""")
            && !Has(place, "(?i)^ (?:" + BuildingNames + """|gallery|studios?|labs?|house|pavilion|complex|school|college)\b""") ? ClassMeeting(name.Word, nicknames) : null;
    }

    /// <summary>Words that go on with the title of another class: "Calculus II", "Business Law", "Music for Film". "Law Building" and "Science Hall" are buildings.</summary>
    internal const string TitleGoesOn = """(?:[IVX]+|and|of|for|in|with|to)\b|(?i:law|literature|theory|history|lab(?:oratory)?|methods?|analysis|analytics|design|writing|composition|ethics|management|systems?|principles|practice|studies|sciences?|engineering|education|economics|finance|marketing|accounting|psychology|sociology|philosophy|politics|policy|culture|society|languages?|grammar|conversation|appreciation|performance|ensemble|mechanics|dynamics|chemistry|physics|biology|algebra|geometry|calculus|statistics|programming|computing|informatics|technology|networks?|security|communications?|research|skills|foundations|introduction|advanced|applications?|techniques|structures?|materials|processes|development|planning|administration|therapy|nursing|medicine|anatomy|physiology|ecology|genetics|organic|modern|world)\b"""
        + """(?! (?i:buildings?|bldg|cent(?:re|er)|library|annexe?|complex|tower|pavilion|house|school|institute)\b)(?<!\b(?i:sciences?|engineering|chemistry|physics|biology|psychology|philosophy|nursing)(?= (?i:hall|theat(?:re|er)|auditorium)\b)|(?i:sciences?)(?= \d))""";

    /// <summary>"Olin Hall 210", "Sidney Smith 1069", "Main Gym" or "TBA", but not "Help session, Hall 210".</summary>
    internal static bool IsOnlyPlace(string text)
    {
        var place = Replace("""(?i)\b\d+(?:\.\d+)? (?:credits?|credit hours?|cr|units?)\b""", Scrub(text));
        var rest = Replace(WhereWords, place);
        return (rest != place || Has(place, """\b[A-Z]?\d{3,4}[A-Z]?\b""")) && !Has(rest, AsideWords) && !Has(rest, OtherWords)
            && !Has(rest, """\b(?!(?:of|the|and)\b)[a-z]|(?i)\b(?:help|sessions?|discussions?|recitations?|tutoring|mentoring|prep|hours|groups?|meetings?|problems?|projects?|reviews?|society|team|party|social(?! sciences?\b)|orientation|info)\b""");
    }

    /// <summary>"World History Section 001" without its section</summary>
    internal static string WithoutSection(string line) => Replace("""(?i)\b(?:""" + SectionNames + """)\.? 0\d{1,3}\b""", line);

    /// <summary>Words before the number of a section.</summary>
    internal const string SectionNames = "sect?(?:ion)?|groupe?|gruppe|grupo|grp|class|period|stream|set|cohort|div(?:ision)?|batch|track|lec(?:ture)?";

    /// <summary>"21340" alone on a line is the number of a class at the registrar.</summary>
    internal const string RegistrarNumber = """^\W*\d{5,6}\W*$""";

    /// <summary>"Room 012" is a room and "Algebra 012" a title with its section.</summary>
    internal const string RoomNames = "hall|room|block|building|theat(?:re|er)|auditorium|amphi|aula|raum|salle|floor|level|wing";

    internal static readonly HashSet<string> NoRoomWords = ["lecture", "tutorial", "practical", "practicle", "laboratory", "seminar", "workshop", "office", "lec", "tut", "pra", "lab", "sem",
        "sec", "sect", "section", "crn", "fall", "winter", "spring", "summer", "term", "week", "year", "semester", "quarter", "session", "intersession", "max"];

    internal static string Room(string line, string course)
    {
        var s = Scrub(line);
        var from = 0;
        var letters = LetterPrefix(course);
        var digits = course[letters.Length..].TrimStart(' ');
        if (letters.Length > 0 && digits.Length > 0)
        {
            // A class without a code goes by its name here, such as "C++" or "Stats (A)".
            var written = $@"\b{letters}(?:&|_[A-Z])?[ \t*-]?{Regex.Escape(digits)}";
            // "Math 101" can be the course, when it is nowhere in capitals.
            var places = Re(written).Matches(s).Select(m => new Span(m.Index, m.Length)).ToList();
            if (places.Count > 0) { s = Blanked(s, places); from = places[0].At; }
            else
            {
                var spaced = $"{letters} {digits}";
                var at = s.IndexOf(spaced, StringComparison.OrdinalIgnoreCase);
                if (at >= 0) s = s[..at] + " " + s[(at + spaced.Length)..];
            }
        }
        else if (course.Length > 0)
        {
            s = s.Replace(course, " ");
        }
        var re = Re("""\b([A-Z][A-Za-z]{1,12})\s+([A-Z]?\d{2,4}[A-Z]?|(?<=Room )\d{5})\b""");
        string twin = "", late = "";
        var timeEnd = new Lazy<int?>(() => ClockSpan(line)?.Range.End);
        foreach (Match m in re.Matches(s))
        {
            string building = m.Groups[1].Value, number = m.Groups[2].Value;
            var at = line.LastIndexOf($"{building} {number}", StringComparison.Ordinal);
            var isLate = at >= 0 && timeEnd.Value is { } end && end <= at;
            var isLab = building.ToLowerInvariant() == "lab" && number.StartsWith('0') && isLate;
            if (MonthNumber(building) is not null || NoRoomWords.Contains(building.ToLowerInvariant()) && !isLab || IsTerm(building, number) || building is "OPEN" or "FULL" or "WAIT" or "SEATS") continue;
            if (Has(number + s[(m.Index + m.Length)..], """^(?:1[5-9]|20)\d\d ?- ?(?:1[5-9]|20)?\d\d\b""")) continue;
            // "UGRD", "25", "MATH101": in fields of their own before the course they are something else.
            if (m.Index < from && m.Value.Contains('\t')) continue;
            // "MWF 205 SCI" has its days first.
            if (building.Length > 2 && DayWords.Contains(building.ToUpperInvariant())) continue;
            // "Algebra 001" and "Calculus II 001" are a title and its section, "Hall 08" is a room, and so is "Boyd 0306" after the time.
            if (number.StartsWith('0') && Has(building, "^[IVX]+$")) continue;
            if (number.StartsWith('0') && building != building.ToUpperInvariant() && !Has(building, "(?i)^(?:" + RoomNames + "|lab)$"))
            {
                if (late.Length == 0 && isLate) late = $"{building} {number}";
                continue;
            }
            // "CS 1331/ECE 2031" is one class of two courses.
            if (Has(s[..m.Index], """/\s*$""")) { twin = twin.Length == 0 ? $"{building} {number}" : twin; continue; }
            return $"{building} {number}";
        }
        return twin.Length == 0 ? late : twin;
    }

    /// <summary>The class on a line. Sure is false when only its place says that it is a class (CourseCode).</summary>
    internal sealed record FoundMeeting(string Course, string Kind, string ClassName, string Room, bool Sure = true);

    internal static FoundMeeting? Meeting(string line, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes) => Meeting(line, null, nicknames, classes);

    /// <summary>The class on a line. `title` is the part that names it, for a source that keeps the room in a field of its own.</summary>
    internal static FoundMeeting? Meeting(string line, string? title, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes)
    {
        var said = MeetingKind(line, roomApart: title is not null && title != line);
        if (said == "skip") return null;
        var read = CourseCode(title ?? line, classes, roomApart: title is not null);
        // "Calculus TUT 0101" is a tutorial, though "TUT 0101" looks like a room behind the name.
        FoundMeeting? found((string Course, string Kind, string ClassName) m, string course, string room)
        {
            if (!(said != "tutorial" || nicknames.Any(n => n.ClassName == m.ClassName && n.Tutorials))) return null;
            // The room of "TR 11:00 AM - 12:15 PM Spanish 001" is only its section.
            var isSection = FirstMatch("""^(.+) 0\d{1,2}$""", room) is { } own
                && nicknames.Any(n => n.ClassName == m.ClassName && $" {n.Word}".ToLowerInvariant().EndsWith(" " + own[1].ToLowerInvariant(), StringComparison.Ordinal));
            return new FoundMeeting(course, said == "tutorial" ? "tutorial" : m.Kind, m.ClassName, isSection ? "" : room);
        }
        // "Calc Lecture SCI 205" is the class a word list calls Calc.
        var named = read is { Loose: false } || nicknames.Count == 0 ? null : ClassNamed(line, nicknames);
        if (named is { } m)
        {
            var listed = PlainCourseCode(m.Course.Replace(" ", ""));
            var name = nicknames.Where(n => n.ClassName == m.ClassName && n.Word.Length > 0).Select(n => line.IndexOf(n.Word, StringComparison.OrdinalIgnoreCase))
                .Where(i => i >= 0).Select(i => (int?)i).Min();
            // "MATH 101 Calc" has the class's own code before its name. "9:00 SCI 205 Calc" has the room first.
            bool isBeforeName(CourseCode own)
            {
                if (name is not { } at || own.Range.End > at) return false;
                return Subjects.Contains(LetterPrefix(own.Code)) || ClockSpan(line) is not { } c || own.Range.At < c.Range.At || Room(line, own.Code).Length > 0;
            }
            if (IsCourseCode(listed))
            {
                // "CHEM 102 Chemistry" is not the Chemistry whose list has CHEM 101.
                var same = Matches($@"\b{LetterPrefix(listed)}[ \t*-]?\d{{2,4}}[A-Z]?\d?\b(?!(?<=\D\d\d):\d)", title ?? line)
                    .Select(x => PlainCourseCode(string.Concat(x.Where(c => char.IsLetter(c) || char.IsNumber(c))))).ToList();
                // "Orgo CHEM 1800" is the CHEM 241 whose list asks for Orgo, in a room.
                var length = listed.Count(char.IsNumber);
                var isAfter = name is { } nm && (read is null || read.Range.At > nm);
                var other = same.FirstOrDefault(x => isAfter ? x.Count(char.IsNumber) == length : x.Count(char.IsNumber) <= length);
                if (other is not null && !same.Contains(listed)) { read = new CourseCode(other, true); named = null; }
                // Nor is "MAT 185 Linear Algebra" the Linear Algebra whose list has MAT188. "9:00 SCI 205 Calculus" has the room first.
                else if (read is { } own && PlainCourseCode(own.Code) != listed && same.Count == 0 && isBeforeName(own)) named = null;
            }
            else if (read is { } own)
            {
                var code = own.Code;
                // "PHYS 110 Physics" is the Physics whose list has no code, and "MATH 101 Calc" the Calc. "MATH 151" in "Physics Building 205" is in a building.
                var isBuilding = !nicknames.Any(n => n.ClassName == m.ClassName && Has(line, """(?i)(?<!\w)""" + Regex.Escape(n.Word) + """(?!\w)(?! (?:""" + BuildingNames + """)\b)"""));
                if (m.ClassName.ToUpperInvariant().StartsWith(LetterPrefix(code), StringComparison.Ordinal) || !isBuilding && isBeforeName(own)) return found(m, code, Room(line, code));
                // "Calculus (MATH 151)" and "Calculus - MATH 151" have it behind the name.
                if (!isBuilding && Subjects.Contains(LetterPrefix(code)) && own.Range.At < (ClockSpan(line)?.Range.At ?? int.MaxValue) && Has(line[..own.Range.At], """(?:[(\[]| - )$"""))
                {
                    return found(m, code, Room(line, code));
                }
                if (isBuilding) named = null;
            }
        }
        if (named is null && read is not null)
        {
            string code = read.Code, kind = said ?? "lecture";
            var name = classes.TryGetValue(code, out var listedName) ? listedName
                : nicknames.FirstOrDefault(n => string.Concat(n.Word.ToUpperInvariant().Where(c => !char.IsWhiteSpace(c))) == code)?.ClassName ?? code;
            if (kind == "tutorial" && !nicknames.Any(n => (n.Code == code || n.ClassName == name) && n.Tutorials)) return null;
            return new FoundMeeting(code, kind, name, Room(line, code), read.Sure || said is not null || classes.ContainsKey(code));
        }
        if (named is not { } last) return null;
        var place = read is null ? "" : Room(line, read.Code);
        return found(last, last.Course, place.Length == 0 ? Room(line, last.Course) : place);
    }
}

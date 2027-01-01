// The first part of app/schedule.swift: the text as it is read, the kinds of a class and its course code.
namespace Lectern.Core;

/// <summary>A piece of text in a picture, as Vision gives it: the rectangle is normalized, its origin at the bottom left.</summary>
public sealed record OcrBox(string Text, double X, double Y, double W, double H)
{
    public double MinX => X;
    public double MidX => X + W / 2;
    public double MaxX => X + W;
    public double MinY => Y;
    public double MidY => Y + H / 2;
    public double MaxY => Y + H;
}

public sealed class ScheduleReadError(string message) : Exception(message);

// These two, and LineDates, stand outside TimetableText, which has methods of the same names.

/// <summary>A course code on a line, and where. Loose: it is not in one piece, so a room can be written the same way. Sure is false
/// when nothing says that it is a class: "UA 1234" is a flight.</summary>
internal sealed record CourseCode(string Code, bool Loose, bool Sure = true, Span Range = default);

internal sealed partial class OneLineEach
{
    static CourseCode? CourseCode(string text, IReadOnlyDictionary<string, string> classes, bool roomApart = false) => TimetableText.CourseCode(text, classes, roomApart);
}

internal static partial class TimetableText
{
    /// <summary>A lecture as the class that the timetable has under its code, or under its name when it has none. "PHYS 110 Physics" is the Physics whose word list has
    /// no code, and so is a "PHYS110" that someone types.</summary>
    internal static ClassSlot Known(ClassSlot s, IReadOnlyList<ClassSlot> lectures)
    {
        var same = lectures.Where(l => !l.IsEvent).FirstOrDefault(l => PlainName(l.Course) == PlainName(s.Course))
            ?? (IsAnyCode(PlainName(s.Course)) ? null : lectures.FirstOrDefault(l => !l.IsEvent && l.ClassName == s.ClassName));
        return same is null ? s : new ClassSlot(s.Start, same.Course, s.Kind, s.Room, same.ClassName, s.End);
    }

    /// <summary>A class as it repeats: weekday, start, course and kind, "5 14:00 MATH101 lecture".</summary>
    internal static string WeeklyKey(ClassSlot s) =>
        $"{(int)s.Start.DayOfWeek + 1} {Stamp(s.Start, "HH:mm")} {string.Concat(s.Course.Where(c => !char.IsWhiteSpace(c)))} {s.Kind}";

    internal static string PlainName(string name) => PlainCourseCode(string.Concat(name.ToUpperInvariant().Where(c => !char.IsWhiteSpace(c))));
    internal static bool IsAnyCode(string name) => IsCourseCode(name) || IsLongCourseCode(name) || IsOtherCode(name);

    /// <summary>Every name of a lecture's class: its code, with and without a campus, its name, and what its word list calls it.</summary>
    internal static List<string> ClassNames(ClassSlot s, IReadOnlyList<Nickname> nicknames)
    {
        List<string> names = [s.Course, PlainCourseCode(s.Course), s.ClassName];
        foreach (var n in nicknames)
            if (n.ClassName == s.ClassName) names.AddRange([n.Code, n.Word]);
        return [.. names.Where(x => x.Length > 0).Distinct()];
    }

    /// <summary>A course code: letters then digits ("MATH101", "MATH 101", "CS110A").</summary>
    internal static bool IsCourseCode(string t) => WordLists.IsCourseCode(t);

    /// <summary>A course code with one digit: "MATH1", "MATH 1A", "CHEM 1AL". Many other words stand before one ("WEEK 1", "CALC 1"), so who asks
    /// has to rule those out.</summary>
    internal static bool IsOneDigitCourseCode(string t) => Has(t, """^[A-Z]{2,8} ?[1-9][A-Z]{0,2}$""");

    /// <summary>A course code that begins with a number and keeps its dot or dash: "18.06", "21M.301", "6.S081", "15-112". A time, a date, a room
    /// and a number of credits can be written like one, so who asks has to rule those out.</summary>
    internal static bool IsNumberCourseCode(string t) => Has(t, """^(?:[1-9]\d?[A-Z]{0,3}\.(?:\d{2,4}|[A-Z]{1,2}\d{2,3})[A-Z]{0,2}|\d{2}-\d{3}[A-Z]?)$""");

    internal static string NormalizeSchedule(string text)
    {
        // A stored timetable is read many times, and mostly has none of these.
        if (!text.Any(c => c == '\r' || c > 127)) return WithoutMargin(text);
        return WithoutMargin(text.Replace("\uFEFF", "")
            .Replace('\u00a0', ' ')
            .Replace("\r\n", "\n")
            .Replace("\r", "\n")
            .Replace("–", "-")
            .Replace("—", "-")
            .Replace("−", "-"));
    }

    /// <summary>The same spaces before every line, as in text out of a mail or a chat, say nothing.</summary>
    internal static string WithoutMargin(string text)
    {
        if (text.FirstOrDefault(c => c != '\n') != ' ') return text;
        var lines = text.Split('\n');
        var margin = lines.Where(l => l.Any(c => c != ' ')).Select(l => l.TakeWhile(c => c == ' ').Count()).DefaultIfEmpty(0).Min();
        return margin == 0 ? text : string.Join("\n", lines.Select(l => l[Math.Min(margin, l.TakeWhile(c => c == ' ').Count())..]));
    }

    /// <summary>"Lecture: Calculus", "LEC 3 - Calculus" → "Calculus"</summary>
    internal static string WithoutKind(string title) => Replace("""(?i)^(?:lecture|lec|class) ?\d{0,3}[ :–—|-]+(?=\w)""", title, "");

    /// <summary>A calendar title ("Calc", "Calc - Lecture 3", "Lecture: Calc", "Calc Tut") → the class to record, or null when the rest of the
    /// title is something else ("Calc Lab", "Calc Office hours", "Praxis group work time").
    /// The names are in one form (WordLists), and a calendar from a Mac can have an accent as a letter and a mark.</summary>
    internal static (string Course, string Kind, string ClassName)? ClassMeeting(string title, IReadOnlyList<Nickname> nicknames)
    {
        var folded = TrimSpaces(Replace("""\s+""", Replace("""[,:;]+""", LibraryNames.Nfc(title)), " "));
        if (folded.Length == 0) return null;
        string name = "";
        Nickname? n = null;
        foreach (var candidate in (string[])[folded, WithoutKind(folded)])
        {
            n = nicknames.FirstOrDefault(x => (candidate + " ").ToLowerInvariant().StartsWith(x.Word.ToLowerInvariant() + " ", StringComparison.Ordinal));
            if (n is null) continue;
            name = candidate;
            break;
        }
        if (n is null) return null;
        var rest = Drop(name, n.Word.Length).ToLowerInvariant().Trim([' ', '-', '–', '—', '(', ')', '[', ']', '|']);
        string kind;
        // "Lecture (LEC)" says it twice.
        if (rest.Length == 0 || Has(rest, """^(?:lecture|lec|class)\.?(?: \((?:lecture|lec))? ?#?\d{0,3}$""")) kind = "lecture";
        else if (Has(rest, """^(?:tutorial|tut)\.?(?: \((?:tutorial|tut))? ?#?\d{0,3}$""")) kind = "tutorial";
        else return null;
        if (kind == "tutorial" && !n.Tutorials) return null;
        return (n.Code.Length == 0 ? n.ClassName : n.Code, kind, n.ClassName);
    }

    /// <summary>s without its first n characters, or "".</summary>
    internal static string Drop(string s, int n) => s[Math.Min(n, s.Length)..];

    /// <summary>Spaces and tabs off both ends, but no line ends.</summary>
    internal static string TrimSpaces(string s)
    {
        static bool space(char c) => c == '\t' || char.GetUnicodeCategory(c) == System.Globalization.UnicodeCategory.SpaceSeparator;
        int from = 0, to = s.Length;
        while (from < to && space(s[from])) from++;
        while (to > from && space(s[to - 1])) to--;
        return s[from..to];
    }

    internal static string LetterPrefix(string code) => string.Concat(code.TakeWhile(char.IsLetter));

    /// <summary>A timetable section code, read before room stripping: "LEC 0101" or "LEC 001" is a lecture, "TUT 0102" a tutorial,
    /// "PRA 01", "LAB 001", "LAB M09A" or "LAB B01" a lab. A room called "Lab 102" is not a lab session, nor "Lab 012" after the time when no
    /// other room follows, or at the end of a title whose room is in a field of its own (`roomApart`), and a lecture can be in "Computer Lab 02".</summary>
    internal static string? SectionKind(string text, bool roomApart)
    {
        var l = text.ToLowerInvariant();
        if (Has(l, """\b(?:pra|lab)\s*\d{4}\b|\btlb\b""")) return "skip";
        // Its place is looked for in the text itself: a letter like "İ" gets longer in lower case.
        var lab = Re("""(?i)\b(?:lab\s*(?:0\d{1,2}|[a-z]\d\d[a-z]?)|pra\s*(?:\d{1,2}|0\d\d|[a-z]\d\d[a-z]?))\b""").Match(text);
        if (lab.Success && !Has(l, """\b(?:lecture|lec)(?:\b|\d)"""))
        {
            string written = lab.Value, after = text[(lab.Index + lab.Length)..];
            // "9:00 MATH 1300 LAB 01" has its section behind the course, as in "LEC 01", and "MATH 1300 9:00 LAB 012" its room behind the time.
            bool isRoomBehind(Span time)
            {
                if (!(time.End <= lab.Index && !Has(Scrub(after), RoomWords))) return false;
                if (!written.StartsWith("LAB", StringComparison.Ordinal)) return true;
                var between = text[time.End..lab.Index];
                return !Has(between, """\b\p{Lu}{2,}(?:&|_[A-Z])?[ \t*-]?\d{2,4}""") && Has(Replace(MeetingWords, Scrub(text[..time.At])), """\p{L}{2}""");
            }
            var isRoom = roomApart ? !Has(after, """\w""") : ClockSpan(text) is { } span ? isRoomBehind(span.Range) : Has(written, """[A-Za-z]\d\d$""");
            if (!isRoom || Has(written, "(?i)^pra")) return "skip";
        }
        if (Has(l, """\btut\s*[a-z]?\d{2,4}[a-z]?\b""")) return "tutorial";
        if (Has(l, """\blec\s*\d{2,4}\b""")) return "lecture";
        // "Tutorial 07", "Tutorial W01" and "Practical 02" are numbered like a room.
        if (!Has(l, """\b(?:lectures?|lec)\b"""))
        {
            if (Has(l, """\btutorial\s+(?:\d{2}|[a-z]0\d)\b""")) return "tutorial";
            if (Has(l, """\b(?:practical|laboratory|workshop|seminar)\s+(?:\d{2}|[a-z]0\d)\b""")) return "skip";
        }
        // Newcastle titles are "CSC8312/L01/01" (lecture) and "CSC8312/P01/01" (practical).
        if (Has(l, """/p\d{2}(?:/|\b)""")) return "skip";
        if (Has(l, """/t\d{2}(?:/|\b)""")) return "tutorial";
        if (Has(l, """/l\d{2}(?:/|\b)""")) return "lecture";
        return null;
    }

    /// <summary>A building and its room number, as in "Hall 1130". A course can be written the same way.</summary>
    internal const string RoomWords = """\b[A-Za-z][A-Za-z]{1,12}\s+[A-Z]?\d{2,4}[A-Z]?\b""";

    /// <summary>"lecture", "tutorial", or "skip" (a lab, practical, studio, test, office hour, deadline). Building names followed by a
    /// room number ("Lab 102", "Studio 150") are not a kind: the session type is whatever word is left.</summary>
    internal static string? MeetingKind(string text, bool roomApart = false)
    {
        if (SectionKind(text, roomApart) is { } kind) return kind;
        // Without rooms, days and times. These leave a mark: the 14 of "Lab 14:00" is no room number, nor the 1695 of "LAB Fri 1:00PM-3:00PM 1695 BBB".
        static string words(string t)
        {
            var s = Replace(RoomWords, Replace("""(?i)\btest (?=cent(?:re|er)\b)""", Scrub(t, "|")));   // "Test Centre 205" is a place
            return Has(s, """(?i)\b(?:lectures?|lec)\b""") ? Replace("""(?i)\b(?:computer|computing|pc|mac|media|language) labs?\b""", s) : s;
        }
        string all = words(text), l = all.ToLowerInvariant();
        var isLecture = Has(l, """\b(?:lectures?|lec)\b""");
        if (Has(l, """\boffice h(?:ou)?rs?\b|\bterm test|\b(?:laboratory|practical|practicle|studio|seminar|workshop|participation|labs?|study(?! of\b))\b""")) return "skip";
        // OH is Ohio in "Columbus, OH 43210", and a name in "Lecture LT15 OH MARY ANN".
        if (!isLecture && (Has(l, """\b(?:pracs?|tst|prj)\b""") || Has(all, """(?<![a-z], )\bOH\b(?! \d{5}\b| +[a-z])"""))) return "skip";
        // The line without what is only a note there. Behind the days and the time of a class nothing makes it an exam: "MATH101 MWF 9:00-9:50 (homework
        // due Fridays)", "final: TBA". No exam is on several days, and what stands in brackets behind the time of one day can be either.
        var told = new Lazy<(string Exam, string Homework, string Final)>(() =>
        {
            if (ClockSpan(text)?.Range is not { } time) return (l, l, l);
            var spans = DaysOfTime(WeekdaySpans(text), text);
            var end = Math.Max(time.End, spans.Count == 0 ? 0 : spans.Max(s => s.Range.End));
            string head = text[..end], plain = words(head + Replace("""\([^)]*\)?""", text[end..])).ToLowerInvariant();
            if (spans.Sum(s => s.Days.Count) <= 1) return (l, plain, l);
            var near = Has(Replace(MeetingWords, Scrub(head)), "[A-Za-z]{2}") ? words(head).ToLowerInvariant() : plain;
            return (plain, near, near);
        });
        const string exam = """\b(?:midterm|exam|quiz|assignment)\b""", homework = """\b(?:midterms|exams|quizzes|assignments|homework|problem sets?|deadline)\b""";
        if (Has(l, exam) && Has(told.Value.Exam, exam) || !isLecture && Has(l, homework) && Has(told.Value.Homework, homework)) return "skip";
        // "Lectures and Tutorials", "Lecture (tutorials start in week 2)"
        if (Has(l, isLecture ? """\btut(?:orial)?\b""" : """\btut(?:orials?|s|r)?\b""")) return "tutorial";
        if (isLecture) return "lecture";
        // "Test 1" and "MATH101 Final", but not "Test Construction", "Test-Driven Development", "Design and Test" or "Final Project", which can be the name of a course, and not "(no final)".
        const string final = """\btest\b *#?\d\d?\b|(?:^|[^a-z ]|\d[a-z]|\b[iv]+) *\b(?:test|final)\b *(?:$|[^a-z -]|-(?![a-z]))""";
        return Has(l, final) && Has(told.Value.Final, final) ? "skip" : null;
    }

    /// <summary>Two-letter building codes on a timetable ("MB 128", "MY 150") look like course codes and are not.</summary>
    internal static readonly HashSet<string> BuildingCodes = ["AB", "BA", "BL", "GB", "MB", "MC", "MP", "MS", "MY", "NL", "PB", "RW", "SF", "SS", "SU", "TF", "UC", "WB", "WI", "WW"];

    /// <summary>"MATH101H1" is the course MATH101 on one campus, for half a year.</summary>
    internal static string PlainCourseCode(string code) => FirstMatch("""^([A-Z]{2,5}\d{2,4})[HY]\d$""", code)?[1] ?? code;

    /// <summary>"MATH101H1" is the vocab course MATH101. A code the vocab file names wins; a building code does not.</summary>
    internal static string CanonicalCourse(string code, IReadOnlyDictionary<string, string> classes) => classes.ContainsKey(code) ? code : PlainCourseCode(code);

    internal static bool IsBuildingCode(string code)
    {
        var letters = LetterPrefix(code);
        return letters.Length == 2 && BuildingCodes.Contains(letters);
    }

    /// <summary>Words before a number that are no course: a section of one ("LEC 0101"), or a place or a time of the year ("HALL 1130").</summary>
    internal static readonly HashSet<string> SectionWords = ["LEC", "TUT", "PRA", "LAB", "SEM", "SEC", "SECT"];
    internal static readonly HashSet<string> PlaceWords = ["HALL", "ROOM", "RM", "BLDG", "FLOOR", "LEVEL", "SUITE", "UNIT", "APT", "CRN", "WEEK", "TERM", "YEAR", "FALL", "OPEN", "FULL", "WAIT", "SEATS", "MAX",
        "BLOCK", "GROUP", "GATE", "TOWER", "GYM", "AULA", "RAUM", "SAAL", "SALLE", "SALA", "ZAAL", "AMPHI"];
    internal static readonly HashSet<string> MonthWords = ["JAN", "FEB", "MAR", "MARCH", "APR", "APRIL", "MAY", "JUN", "JUNE", "JUL", "JULY", "AUG", "SEP", "SEPT", "OCT", "NOV", "DEC"];
    internal static readonly HashSet<string> DayWords = ["MWF", "MW", "WF", "MF", "TTH", "TR", "TUTH", "MTW", "MTWR", "MTWTH", "MTWRF", "TWR", "TWTH"];

    /// <summary>Subjects that hardly any building is named after. "Calculus I MATH 1300" has the course after the title, and "Calculus I SCI 2050" a room.</summary>
    internal static readonly HashSet<string> Subjects = new((
        "ACC ACCT ACG ACTG AERO AFAM AFST AGRO AMH AMST ANSC ANT ANTH APPH APPM APSC ARAB ARTH ASEN ASTR ASTU ATLS BADM BCHM BCIS BIO BIOC BIOE BIOL BIOS BLAW BMED " +
        "BMEN BUAD BUSI BUSN CBIO CGSC CHBE CHEG CHEM CHEN CHIN CHM CINE CIS CIVE CIVL CJUS CMPE CMPT CMPUT CMSC CMST COGS COMM COMP COMS COP COSC CPSC CRCJ CRIJ " +
        "CRIM CRJU CRWR CS CSC CSCE CSCI CSE CVEN CYBR DANC DATA DRAM DSCI EBIO ECE ECED ECEN ECN ECO ECON ECOR ECSE EDCI EDPS EECE EECS EEL EESC EGN ELEC ELED " +
        "ELEN EML ENC ENEE ENGE ENGG ENGL ENGR ENSC ENTO ENTR ENVE ENVR ENVS EOSC EPID ESCI ETHN EXSC FDSC FILM FIN FINA FNCE FRE FREN FRN GEB GEEN GENE GEOG GEOL " +
        "GEOS GER GERM GNDR GOVT GREK GWST HDFS HIS HIST HNFE HORT HSCI HUMA INFO INTA IPHY ISEN ISOM ISTM ISYE ITAL ITEC JAPN JOUR JPNS JRMC KINE KINS KNES KORE " +
        "LATN LAWS LEGL LING LIT MA MAC MAT MATH MATHS MBIO MCDB MCEN MCRO MECH MEEN METR MGF MGMT MGT MIBO MICR MIST MKT MKTG MTH MUSC MUSI NATS NESC NEUR NSCI " +
        "NURS NUTR OPIM ORIE PHAR PHI PHIL PHRM PHY PHYS PLSC POL POLI POLS PORT PSC PSCI PSY PSYC PSYCH PSYO PUBH PUBP REL RELG RELI RELS RUSS SOC SOCI SOCW SOCY " +
        "SOSA SOWK SPA SPAN SPCH SPED SPN STA STAT STATS SWRK SYG SYSC THEA THEO WGSS WGST WMST WRIT WRTG ZOOL").Split(' ', StringSplitOptions.RemoveEmptyEntries));

    internal static readonly HashSet<string> TermLetters = ["FA", "SP", "SPR", "AU", "AUT", "WI", "WN", "WIN", "SU", "SUM", "FS", "SS", "WS", "FW", "AY"];

    /// <summary>"FA26", "SP 2027": a term, written like a course. "FA 101" is Fine Arts, "SP2001" Spanish, and "FA 26" can be a course.</summary>
    internal static bool IsTerm(string letters, string digits) =>
        TermLetters.Contains(letters) && (digits.Length == 2 || Has(digits, """^20[23]\d$"""));

    /// <summary>"2026-2027" and "2026/27", but not the "2010-01" of a class with its section, nor "PHYS 2010/2011".</summary>
    internal static bool IsSchoolYear(string text) =>
        FirstMatch("""^(20[2-9]\d) ?[-/] ?(?:20)?(\d\d)\b""", text) is { } m && ((ToInt(m[1]) ?? 0) + 1) % 100 == ToInt(m[2]);

    /// <summary>"HALL 1130", "OCT 22", "FA 2026" and "MWF 205" are written like a course code. RM2100, MW 205 and MAR 2011 are courses.</summary>
    internal static bool IsNoCourse(string letters, string digits, string gap = " ")
    {
        if (PlaceWords.Contains(letters)) return letters != "RM" || gap.Length > 0;
        // "CLASS OF 2030", but THE 114 is a class on theatre.
        if (letters is "OF" or "AND" or "THE" or "FOR") return Has(digits, """^20[2-9]\d$""");
        if (WeekdayToken(letters) is not null) return true;
        if (DayWords.Contains(letters)) return digits.Length == 2 || letters.Length > 2;
        if (MonthWords.Contains(letters)) return digits.Length == 2 || Has(digits, """^(?:19\d|20[2-9])\d$""");
        return IsTerm(letters, digits) && digits.Length == 4;
    }

    /// <summary>The course code in the line ("MATH101", "MATH 101", "MATH 1300", "MATH-1300-01", "CS110A", "MATH101H1", "MATH_V 100",
    /// "CIS*1300"). A section (LEC0101), a room (HALL 1130, MB 128) and a date or time in capitals (OCT 22, MWF 10:00) are not codes.
    /// A code the vocab file names wins over one that merely looks like one.
    ///
    /// "MATH 1300" is written like the room "SCI 2050". It is the course when it comes first, because a timetable names the class,
    /// then the section, then the room. "BA 101" is a building on a line. It is a course at the start of a title whose room is in a
    /// field of its own (`roomApart`), and in a saved week, which has it as "BA101 lecture". "Math 101" is written like the room
    /// "Sci 102", so it is the course only as the first words of the class.</summary>
    internal static CourseCode? CourseCode(string text, IReadOnlyDictionary<string, string> classes, bool roomApart = false)
    {
        // The hour of a clock time is not a course number. The 001 of "MATH 101:001" is a section.
        var re = Re("""\b([A-Z]{2,5})(?:&|(_[A-Z]))?([ \t*-]?)(\d{2,4})([A-Z]?\d?)\b(?!(?<=\D\d\d):\d)""");
        var lead = text.TakeWhile(char.IsWhiteSpace).Count();
        Span? time = ClockSpan(text)?.Range;
        var @long = LongCourse(text);
        // What stands right before a code. A label is no longer than this.
        string label(Span range) => text.Substring(Math.Max(0, range.At - 40), Math.Min(40, range.At));
        // "Title: SPANISH 101" behind "Course: SPAN 101" is only its title.
        if (@long is not null && Has(label(@long.Range), CourseLabel) && CourseCode(text[..@long.Range.At], classes) is null) return @long;
        CourseCode? found = null;
        bool first = true, weak = false;
        foreach (System.Text.RegularExpressions.Match m in re.Matches(text))
        {
            var here = new Span(m.Index, m.Length);
            string letters = m.Groups[1].Value, gap = m.Groups[3].Value, digits = m.Groups[4].Value, tail = m.Groups[5].Value;
            var marked = m.Groups[2].Success;
            string before = text[..here.At], after = text[here.End..];
            if (Has(label(here), RoomLabel)) continue;
            // "TEL 416-555-0199" and "SMITH 416-555-0199" are phone numbers, "MATH 201-221-1234" and "KIN 241 201 4567" a class with its section and its number.
            if (!Subjects.Contains(letters) && !(letters == "ID" && here.At == lead && time is not null)
                && Has(digits + tail + after, "^" + (letters == "ID" ? ZoomNumber : PhoneWords.Contains(letters) ? PhoneNumber : PhoneWithSigns))) continue;
            // "TR" and then 77610, the number of a class, in the next column
            if (DayWords.Contains(letters) && (digits + tail).Count(char.IsNumber) > 4) continue;
            // The 10 of "MWF 10-10:50 AM", and "AM 205" in "9:00 AM 205".
            if (time is { } t && Intersects(t, here)) continue;
            if (gap.Length > 0)
            {
                if ((letters == "AM" || letters == "PM") && Has(before, """\d ?$""")) continue;
                if (digits.Length == 2 && tail.Length == 0 && Has(after, """^ ?[AaPp]\.?[Mm]\b""")) continue;
            }
            var code = CanonicalCourse(letters + digits + tail, classes);
            if (!(IsCourseCode(code) || IsCourseCode(letters + digits + tail))) continue;
            // "MATH 1300 SEC 110" is a section, even where a word list has the course SEC 110.
            if (classes.ContainsKey(code) && (first || !SectionWords.Contains(letters))) return new CourseCode(code, false, Range: here);
            // "SEC 110" is a course on Security, unless a course came first.
            if (SectionWords.Contains(letters) && (letters != "SEC" || !first || digits.StartsWith('0'))) { first = false; continue; }
            // "BLDG 341 Hall 1130" is a class on buildings, and "BLDG 12 Room 204" is one.
            var onBuildings = first && letters is "BLDG" or "APT" && digits.Length == 3 && !Has(Scrub(before), "[A-Za-z]{2}")
                && (Has(after, """(?i)^[\s|,:(\[-]*(?:lecture|class|section|lec|sect?|tut|tutorial)\b""") || Has(Scrub(after), RoomWords) && !Has(after, """(?i)^\W*(?:room|rm|floor|level|suite|unit)\b"""));
            // "SY 2026-2027" is a school year.
            if (IsNoCourse(letters, digits, gap) && !onBuildings || (letters == "ID" && digits.Length + tail.Length > 4) || IsSchoolYear(digits + after)) continue;
            // "BA101 lecture", but not the room of "SF1101 lecture CSC108".
            if (IsBuildingCode(code) && !(roomApart && here.At == lead) && !(gap.Length == 0 && Has(after, """^ (?:lecture|tutorial)\b(?!.*\b[A-Z]{2,5}\d{3})"""))) continue;
            if (gap == "-" && digits.Length < 3) continue;
            var four = gap.Length > 0 && gap != "*" && !marked && digits.Length == 4 && tail.Length == 0;
            // Written like a room or some other number, so it counts only in the place of a course.
            var doubtful = four || (gap == "-" && !marked);
            if (doubtful && (IsClockRange(digits + after) || Has(before, """(?i)(?:\b(?:in|at|room|rm|bldg|building)\.?|@)\s*$"""))) continue;
            // "Introduction to Engineering - ECOR 1101 - B" has a letter for its section.
            var isLabelled = Has(label(here), CourseLabel);
            var named = isLabelled || Has(after, SectionAfter) || (Has(before, " - $") && Has(after, """^ - [A-Z0-9]{1,4}\s*$"""));
            var known = Subjects.Contains(letters);
            // A title that is only "MATH 1300" is a class, and one that is only "UA 1234" a flight.
            var whole = known && !Has(before + after, """\w""");
            var next = new CourseCode(code, gap.Length > 0 && gap != "*" && !marked, !doubtful || named || whole, here);
            // In "SCI-205, Course: MATH 151" the first is a room.
            if (isLabelled && !IsTerm(letters, digits) && (found is null || !found.Sure && !Subjects.Contains(LetterPrefix(found.Code)))) return next;
            if (found is { } was)
            {
                var between = text[was.Range.End..here.At];
                var close = !Has(between, """[A-Za-z0-9/&]""");
                var written = Sub(text, was.Range);
                var wasFour = Has(written, """[ \t]\d{4}$""");
                var apart = Has(written, "[\t-]");
                var unknown = !Subjects.Contains(LetterPrefix(was.Code));
                // "FA26 MATH101" and "SEC 110 MATH 101": the first is no course.
                if (weak)
                {
                    if (close) { found = next; weak = false; }
                }
                // "OPEN | 25 | MATH101", "LH-101 CS 110" and "9:00 SCI 2050 Calculus MATH101" have something else first, "APMA 3080 MWF 9:00 CHEM 102" the course.
                else if ((wasFour || apart) && unknown && !Has(between, """(?i)\b(?:pre|co)-?req""")
                    && ((gap.Length == 0 && (known || digits.Length + tail.Length > 4)) || (known && !doubtful && time is { } tm && tm.End <= was.Range.At)
                        || (apart && close && (known || gap.Length == 0 || Has(written, """\t\d\d$"""))))) found = next;
                // "SCI 2050 QRS101" and "SCI 2050 MATH 101": the second is surer.
                // In "HIST 1133 LIB335" it is the room.
                else if (wasFour && !doubtful && (unknown || known) && (gap.Length == 0 ? close || (named && !Has(Scrub(between), "[A-Za-z0-9]"))
                    : close && (named || (tail.Length > 0 && digits.Length != 3) || (known && !was.Sure && unknown)))) found = next;
                continue;
            }
            if (doubtful && !first && !known) continue;
            // "Calculus I Lecture SCI 2050" names no course, and "Calculus I (MATH 1300) SCI 205" does.
            if (doubtful && !known && !roomApart && !named && Has(Replace(WordsBefore, Scrub(before)), "[A-Za-z]{3}") && !Has(Scrub(after), """\b[A-Z][A-Za-z]{1,12} ?[A-Z]?\d{2,4}""")) continue;
            // In "PHYSICS 140 LEC WEIS 170" and "PHYSICS 140 MWF 9:00 WEIS 170" the second is the room.
            if (gap.Length > 0 && @long is not null && @long.Range.At < here.At)
            {
                var between = text[@long.Range.End..here.At];
                if (doubtful || @long.Sure || Has(between, """(?i)\blec""") || (!known && !named && ClockSpan(between) is not null)) return @long;
            }
            first = false;
            weak = letters == "SEC" || letters == "RM" || IsTerm(letters, digits);
            found = next;
        }
        if (found is null && FirstMatch("""^\W*([A-Z][a-z]{2,4}) ?([1-9]\d{2,3}[A-Z]?)\b(.*)""", Scrub(text)) is { } f && !IsNoCourse(f[1].ToUpperInvariant(), f[2])
            // "Bus 504 home", "Work 1700-2100" and "Call 555-123-4567" are no classes.
            && !IsClockRange(f[2] + f[3]) && !Has(f[2] + f[3], "^" + PhoneNumber) && !Has(f[3], """^ *(?!(?:lecture|lec|class|section|sec|with|in|at|online|tutorial|tut)\b)[a-z]"""))
        {
            var spaced = $"{f[1]} {f[2]}";
            var at = text.IndexOf(spaced, StringComparison.Ordinal);
            var joined = f[1] + f[2];
            var at2 = text.IndexOf(joined, StringComparison.Ordinal);
            var place = at >= 0 ? new Span(at, spaced.Length) : new Span(at2, joined.Length);
            if (place.At < 0)
            {
                // In "Calc9:75 1204" something stood between the two that Scrub() took away.
                var word = text.IndexOf(f[1], StringComparison.Ordinal);
                var number = word < 0 ? -1 : text.IndexOf(f[2], word + f[1].Length, StringComparison.Ordinal);
                if (number < 0) return @long;
                place = new Span(word, number + f[2].Length - word);
            }
            return new CourseCode(f[1].ToUpperInvariant() + f[2], true, Has(f[3], SectionAfter) || (Subjects.Contains(f[1].ToUpperInvariant()) && !Has(f[3], """\w""")), place);
        }
        return found ?? @long;
    }

    internal static bool Intersects(Span a, Span b) => Math.Max(a.At, b.At) < Math.Min(a.End, b.End);

    /// <summary>What stands right after a course: its section, or the kind of class.</summary>
    internal const string SectionAfter = """(?i)^[\s|,:(\[-]*(?:(?:lecture|class|section|lec|sect?|tut|tutorial)\b|(?:lec|sec|tut)\d|0\d{1,3}\b(?!:\d|\s*-\s*\d{4})|\d{3}\b|[a-z]0\d\b)""";
    /// <summary>"Course Name: HLTH-462" and "Subject : ISYS 4805" say what the code is, and so does "Code:", but not "Building name:".</summary>
    internal const string CourseLabel = """(?i)(?:(?<!requisite )\b(?:course|class|subject|module|unit|paper|event|what)(?: (?:name|code|title|number|id|no\.?))?|(?:^|\t|\s\s|[^\w\s])\s*(?:code|name|title)) ?[:=]\s*$""";
    /// <summary>And "Room No.: MUSC190" says that it is no class.</summary>
    internal const string RoomLabel = """(?i)\b(?:(?:class)?room|rm|loc|location|where|building|bldg|venue|place)(?: (?:name|code|number|no\.?))? ?[:=]\s*$""";
    /// <summary>What can stand before the course on its line: a place, a term, a number, or that it is a class.</summary>
    internal const string WordsBefore = """(?i)\b(?:(?:hall|room|rm|bldg|building|floor|level|suite|unit|crn|week|period|block)\b\.?\s*[a-z]?\d+[a-z]?|(?:fa|spr?|aut?|wi?n|wi|sum?|[fsw]s) ?(?:20)?\d\d|fall|winter|spring|summer|autumn|term|semester|crn|enrolled|registered|waitlisted|status|course|class|section|sect?|lecture|lec)\b""";
    /// <summary>Words of six letters and more before a number that are no subject.</summary>
    internal static readonly HashSet<string> LongWords = ["LECTURE", "TUTORIAL", "SECTION", "SEMINAR", "LABORATORY", "PRACTICAL", "WORKSHOP", "BUILDING", "CLASSROOM", "AUDITORIUM", "THEATRE", "THEATER",
        "CENTRE", "CENTER", "LIBRARY", "STUDIO", "OFFICE", "CAMPUS", "MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY", "SUNDAY",
        "JANUARY", "FEBRUARY", "AUGUST", "SEPTEMBER", "OCTOBER", "NOVEMBER", "DECEMBER", "WINTER", "SPRING", "SUMMER", "AUTUMN", "SEMESTER",
        "COURSE", "MODULE", "SESSION", "PERIOD", "FLIGHT", "CHAPTER", "READING", "REVIEW", "NUMBER", "MEETING", "PROJECT", "ENROLLED", "CREDITS"];

    /// <summary>A subject that is longer than most, or a number of another shape: "PHYSICS 140", "COMPSCI 1026A", "MATH 1ZA3", "MHF4U1". Such a class
    /// goes by its code in one piece. A picture can give MATH1O10 for MATH1010, so in a short one the letters are not only O and I.</summary>
    internal static CourseCode? LongCourse(string text)
    {
        var re = Re("""\b([A-Z]{6,12}[ \t*-]?\d{2,4}[A-Z]?\d?|[A-Z]{2,12}[ \t*-]?[1-7](?:[A-Z]\d\d|[A-Z]{2}\d)|[A-Z]{3}[1-4][C-ELMPUW]1)\b(?!(?<=\D\d\d):\d)""");
        foreach (System.Text.RegularExpressions.Match m in re.Matches(text))
        {
            var code = string.Concat(m.Value.Where(c => char.IsLetter(c) || char.IsNumber(c)));
            var letters = LetterPrefix(code);
            if (letters.Length < 6 && !Has(code[letters.Length..], "[A-HJ-NP-Z]")) continue;
            if (LongWords.Contains(letters) || PlaceWords.Contains(letters) || SectionWords.Contains(letters) || MonthWords.Contains(letters) || WeekdayToken(letters) is not null) continue;
            var named = Has(text[(m.Index + m.Length)..], SectionAfter) || Has(text[..m.Index], CourseLabel);
            // After a title it can be a room, unless its section follows.
            if (!(named || !Has(Replace(WordsBefore, Scrub(text[..m.Index])), "[A-Za-z]{3}"))) continue;
            return new CourseCode(code, false, named, new Span(m.Index, m.Length));
        }
        return null;
    }

    /// <summary>"COMPSCI1026A" and "MATH1ZA3".</summary>
    internal static bool IsLongCourseCode(string code) => LongCourse(code)?.Range.Length == code.Length;
}

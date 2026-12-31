// The list of PeopleSoft and lists with a class and its times on lines of their own (schedule.swift, classList … tornColumns).
namespace Lectern.Core;

internal static partial class TimetableText
{
    /// <summary>The list of classes in PeopleSoft, which many schools use: the course is a heading, and every cell of its meetings stands on a
    /// line of its own or after a tab ("MATH 1300 - Calculus I", then "Lecture", "MoWeFr 9:00AM - 9:50AM", "SCI 205", "08/24/2026 -
    /// 12/11/2026"). As one line for each meeting, with the course in front. Any other text stays as it is.</summary>
    internal static string ClassList(string text, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes)
    {
        if (!Has(text, """(?i)\bclass nbr\b""")) return text;
        string course = "", kind = "";
        var cells = new List<string>();
        var @out = new List<string>();
        var isUnread = false;
        foreach (var cell in text.Split(['\n', '\t']).Select(TrimSpaces).Where(c => c.Length > 0))
        {
            // "ENGLISH 1110.01 - First-Year English", "CSCI-UA 101 - Intro to Computer Science"
            if (FirstMatch("""^([A-Z][A-Z_&-]*(?: [A-Z]+)* ?\d\w*(?:[.-]\w+)?) - \S""", cell) is { } heading)
            {
                // "MATH-M 211" can't be read, and its room would be the class.
                course = CourseCode(heading[1], classes) != null || ClassMeeting(TitleWords(cell), nicknames) != null ? heading[1] : "";
                isUnread = isUnread || course.Length == 0;
                kind = ""; cells = [];
            }
            else if (Has(cell, """(?i)^(?:class nbr|start/end date)""")) cells = [];
            else
            {
                // The number of the class begins a section, whose kind follows.
                if (Has(cell, """^\d{4,6}$""")) kind = "";
                if (FirstMatch("""(?i)(?:^|\s)(lecture|lec|laboratory|lab|tutorial|tut|discussion|dis|recitation|rec|seminar|sem|studio|practicum|tst|prj)(?:\s|$)""", cell) is { } m) kind = m[1];
                cells.Add(cell);
            }
            if (!(course.Length > 0 && Has(cell, """\d/\d{1,4}\s*-\s*\d{1,4}/\d{1,2}/\d{1,4}$"""))) continue;
            // The second meeting of a section has no kind of its own. (No cell contains an empty kind, as on the Mac.)
            var hasKind = kind.Length > 0 && cells.Any(c => c.Contains(kind, StringComparison.Ordinal));
            @out.Add(string.Join("\t", [course, .. hasKind ? Array.Empty<string>() : [kind], .. cells]));
            cells = [];
        }
        return @out.Count == 0 && !isUnread ? text : string.Join("\n", @out);
    }

    /// <summary>Words that say what a meeting is, or only name what follows, in front of its day and time or on a line of their own.</summary>
    internal const string MeetingWords = """(?i)\b(?:class(?:es)?|lectures?|tutorials?|lab(?:oratory)?s?|practicals?|seminars?|workshops?|studios?|discussions?|recitations?|meets?|meetings?|scheduled?|sections?|groups?|(?:live )?sessions?|days?|dates?|times?|when|weekly|every|from|and|on|at)\b|\b(?!tuth[a-z]?\b)(?:lec|tut|pra|lab|sem|sect?|dis|rec|gr)\.? ?[a-z]?\d{0,4}[a-z]?\b""";
    internal const string TeacherWords = """(?i)\b(?:instructors?|taught by|professor|prof|dr|staff|offices?)\b""";
    internal const string BuildingNames = "buildings?|bldg|hall|theat(?:re|er)|auditorium|cent(?:re|er)|tower|wing|block|library|annexe?";
    /// <summary>Words of a place, which can have no number, and of who teaches there.</summary>
    internal const string WhereWords = """(?i)\b(?:instructors?|taught by|professor|prof|dr|staff|hall|rooms?|rm|theat(?:re|er)|auditorium|building|bldg|block|floor|level|wing|tower|campus|cent(?:re|er)|gym|library|location|where|online|remote|virtual|zoom|tba|tbd)\b""";

    /// <summary>A label of a place at the start of a line, and a word or sign right before a place.</summary>
    internal const string PlaceLabel = """(?i)^\W*(?:(?:home|class)?rooms?|rm|locations?|where|buildings?|bldg|venue|offices?)\b[^:\d]{0,20}:""";
    internal const string PlaceBefore = """(?i)(?:\b(?:(?<!enrolled |registered )in|at|office|venue)\b[.:]?|@|\uD83D\uDCCD\uFE0F?)[\s*_]*$""";
    /// <summary>"SCI 205 (Science Building)" and "SCI 205 - Main Campus": what follows the code says that it is a room. "SCI 205, Smith" can be one.</summary>
    internal const string PlaceAfter = """(?i)^[\s(,-]*(?:[\w&'.]+ ){0,3}(?:buildings?|bldg|hall|campus|cent(?:re|er)|tower|wing|floor|level|theat(?:re|er)|auditorium)\b\W*$|^, (?-i:[A-Z][a-z]+)$""";
    /// <summary>What else is on in a week.</summary>
    internal const string OtherWords = """(?i)\b(?:practice|training|work|shift|gym|club|job|rehearsal|dentist|doctor|appointment|dinner|lunch|breakfast|commute|sleep|study(?:ing)?|soccer|football|basketball|volleyball|swim(?:ming)?|yoga|church)\b""";

    /// <summary>"8/12/26, 11:02 AM  Student Detail Schedule", which a browser prints over every page.</summary>
    internal const string PrintStamp = """(?i)^\W*(?:\d{1,2}[/.]\d{1,2}[/.]\d{2,4}|\d{4}-\d{2}-\d{2}), \d{1,2}:\d{2}(?::\d{2})?\s?(?:""" + DayHalf + """)?(?!\s*(?:-|to)\s*\d)(?:\s|$)""";
    /// <summary>Subjects by their full names, which are more often a class than a building.</summary>
    internal const string PersonLine = """^(?:[A-Z][\w'’-]*\.? ){1,2}[A-Z][\w'’-]+(?:[,;] (?:[A-Z][\w'’-]*\.? ){1,2}[A-Z][\w'’-]+)*$|^[A-Z][\w'’-]+, [A-Z]""";
    internal const string SubjectNames = """(?i)\b(?:accounting|algebra|anthropology|astronomy|biology|calculus|chemistry|chinese|economics|english|french|geography|geology|geometry|german|history|italian|japanese|korean|literature|mathematics|philosophy|physics|psychology|sociology|spanish|statistics)\b""";

    /// <summary>What stands under a list: "Waitlist position: 3", "Records: 5", "Registered: 15 | Billing: 15 | CEU: 0" in Banner, "Questions? Call 555-0100" and "Example City, EX 12345"</summary>
    internal const string FootLine = """(?i)^\W*(?:wait-?list(?:ed)? (?:position|rank|total|number|no\.?)|records?|holds?|(?:cumulative |term )?gpa|(?:items|rows|results) per page)\b\W*\d[\d.]*\W*$|\b(?:billing|ceu): *\d|\b(?:call|phone|tel|fax)\b\D{0,12}\d{3}[-. ]\d{4}(?!\d)|, (?-i:[A-Z]{2}) \d{5}(?:-\d{4})?\W*$""";

    /// <summary>"Main Building 204", "Hall 12" and "Science 205" are rooms. "Physics 101", "Science 10" and "Chess club, room 204" say what is on.</summary>
    internal static bool IsAddress(string line)
    {
        var parts = line.Split(',');
        var room = parts[^1];
        const string end = """(?: \([\w ]+\))?$""";
        return parts.SkipLast(1).All(p => Has(p, WhereWords)) && (Has(room, """^\s*(?:[A-Z][\w'&.-]* )*(?:""" + WhereWords + """) [A-Z]?\d{1,4}[A-Z]?""" + end)
            || Has(room, """^\s*(?:[A-Z][\w'&.-]* ){1,4}[A-Z]?\d{3,4}[A-Z]?""" + end) && !Has(room, SubjectNames));
    }

    /// <summary>"Hall 1130", "Online", "LT1" and "54-100" are where a class is. "3 credits", "Weeks 10-12", "Fall 2026" and "CRN 12345" only have a number.</summary>
    internal static bool IsRoomLike(string line) =>
        !Has(line, ListWords) && !Has(line, """(?i)\b(?:20[23]\d|credits?|units|weeks?|crn|id|nbr|gpa|total|page|seats?)\b|\blevel:|\bmax(?:imum)? \d|\d students\b""")
            && (Has(line, RoomWords) || Has(line, WhereWords) || Has(line, """^[A-Za-z]{0,5}[ .-]?\d{1,4}[A-Za-z]?(?:[ .-][A-Za-z]{0,3}\d{1,4}[A-Za-z]?)?$"""));

    internal const string CodeInBrackets = """[A-Za-z]{3}.* \([A-Z]{2,8}[ -]?\d{3,4}[A-Z]?\)$""";
    /// <summary>Words of a line that is over a list ("BSIT 201 class schedule").</summary>
    internal const string ListWords = """(?i)\b(?:schedule|timetable|classes|courses|fall|winter|spring|summer|autumn|term|semester|quarter|trimester|week|year|group|section|batch|plan)\b""";
    /// <summary>Part of a programme: "Section A", "Year 3", "2nd Semester", "Fall 2026".</summary>
    internal const string PartName = """(?i)\b(?:section|group|batch|semester|term|trimester|quarter|year) ?(?:[a-z]|\d{1,2})\b|\b(?:first|second|third|fourth|fifth|\d(?:st|nd|rd|th)) (?:semester|term|trimester|quarter)\b|\b(?:second|third|fourth|fifth|[2-5](?:nd|rd|th))[- ]year\b|\b(?:fall|winter|spring|summer|autumn) (?:semester|term|20\d\d)\b""";
    /// <summary>Words of a line that only speaks of a class ("Waitlist: MATH 101"), and of a class that has no times.</summary>
    internal const string AsideWords = """(?i)\b(?:pre-?req\w*|co-?req\w*|wait-?list\w*|exams?|mid-?terms?|finals?|tests?|quiz\w*|textbooks?|office hours|drop\w*|full|closed|cancel+ed|need|e-?mail|or|due|homework|assignments?|swap|instead|not)\b""";
    /// <summary>A line about a class that is none of its meetings. "Assignments due" alone has its time on the next line.</summary>
    internal const string NoteWords = """(?i)^\W*(?:(?:weekly|daily|all) )?(?:mid-?terms|exams|quizzes|tests|assignments|homework|problem sets?)\b.* (?:every|each|on|via|due|in|are|is|at|by|per) +\w|^\W*(?:synchronous|in[- ]person|face[- ]to[- ]face|f2f|hybrid|hy-?flex|blended|live)\W*$|^\W*no (?:finals?|mid-?terms?|exams?|labs?|tutorials?)\b|^\W*(?:(?:final|mid-?term) )?(?:exams?|labs?|office hours?|tutorials?)\W+(?:tb[ad]|none|n/a)\W*$|\bfees?\b[\W\d]*$""";
    /// <summary>"General Biology with Lab" and "Lecture and Lab" name a whole class.</summary>
    internal const string WithLab = """(?i)(?:\b(?:with|and|plus|incl\w*)|[&+/])\s*(?:a |the )?lab(?:s|oratory)?\b""";
    internal const string Unarranged = """(?i)\b(?:async\w*|tb[ad]|arranged|no (?:(?:set|meeting|class|scheduled) )?times?|self-paced)\b""";
    internal const string NoTime = """(?i)^\W*(?:(?:online|fully online|web|remote)\W+)?(?:async\w*|no (?:(?:set|meeting|class|scheduled) )?times?|self-paced)\W*$""";
    internal const string TimelessWords = """(?i)\b(?:online|web(?![ -](?:registered|enrolled|enhanced|dropped|wait))|remote|virtual|async\w*|tb[ad]|arranged|appointment|no (?:(?:set|meeting|class|scheduled) )?times?|self-paced)\b""";

    /// <summary>"Work", "Library shift" and "Soccer practice" are on in a week as well, and are no class.</summary>
    internal const string NoTitle = """(?i)^\W*(?:work|(?:\w+ )?(?:shift|job)|lunch|dinner|breakfast|commute|sleep|gym|church|dentist|doctor|(?:[\w'-]+ )*club|(?:soccer|football|basketball|volleyball|baseball|softball|hockey|tennis|rugby|track|swim(?:ming)?|band|choir|dance|team) practice)\W*$""";
    /// <summary>Whether someone is in a class, alone on a line, and "Waitlist: 0" or "Seats: 12/40"</summary>
    internal const string StatusLine = """(?i)^\W*(?:status\W+)?(?:(?:web )?(?:registered|enrolled|dropped|wait(?:ing|[- ]?list(?:ed)?))|withdrawn|open|closed|full|pending|confirmed)\W*$""";

    // What else a registrar says of a class, and the buttons on its page: its department, its level, how it is graded, what it is for, its books and its part of the term
    internal const string Aside0 = """(?i)^\W*(?:""" + """(?:department|dept\.?|school|college|faculty|division) of [\w ,&'’/.-]+|[\w ,&'’/-]+ (?:department|dept\.?)""" + """)\W*$""";
    internal const string Aside1 = """(?i)^\W*(?:""" + """(?:academic )?(?:level\W+)?(?:under|post)?graduate(?: (?:level|studies|program(?:me)?|course))?|(?:[1-9]00|upper|lower)[ -](?:level|division)""" + """)\W*$""";
    internal const string Aside2 = """(?i)^\W*(?:""" + """(?:grad(?:e|ing)(?: (?:mode|basis|option|type|scale))?\W+)?(?:graded|(?:standard|normal|regular|pass\W*fail)(?: letter)?(?: grad(?:es?|ing))?|letter(?: grad(?:es?|ed|ing))?(?: only)?|pass\W*(?:no ?(?:pass|credit)|fail)|credit\W*no ?credit|student option|p/np|s/u)""" + """)\W*$""";
    internal const string Aside3 = """(?i)^\W*(?:""" + """(?:(?:free|open|major|minor|core|general|technical|degree|university|program(?:me)?) )?(?:required|requirement|elective|optional|mandatory|compulsory|honou?rs)(?: (?:course|class|section|credit))?|major|minor|repeatable|general education|core(?: (?:course|class|curriculum))?""" + """)\W*$""";
    internal const string Aside4 = """(?i)^\W*(?:""" + """(?:writing|reading|speaking|language)[ -]intensive|service[ -]learning""" + """)\W*$""";
    internal const string Aside5 = """(?i)^\W*(?:""" + """(?:(?:view|see|show|print|buy|get) (?:the )?)?(?:(?:course|class|section|more|full|low[ -]cost|no|zero) )?(?:syllabus|details|textbooks?|books?|book ?(?:list|store)|info(?:rmation)?|materials)(?: (?:required|cost))?(?:\W+\d{1,2})?""" + """)\W*$""";
    internal const string Aside6 = """(?i)^\W*(?:""" + """(?:drop|swap|edit|add|remove)(?: (?:class|course|section))?|(?:no )?(?:pre|co)-?req(?:uisite)?s?\b.*|traditional|web[ -]enhanced""" + """)\W*$""";
    // "Full Term", "1st 8 Weeks", "8W1", "Second Half Term", "Eight Week - First", "Late Start Session"
    internal const string Aside7 = """(?i)^\W*(?:""" + """part of term\b.*|(?:(?:1st|2nd|3rd|first|second|third|last|full|half|late|early|main|mini|regular|academic)[ -]+)*(?:(?:\d{1,2}|four|five|six|seven|eight|ten|twelve)[ -]?)?(?:weeks?|wks?|half|term|semester|session|start)\b(?:\W+(?:1st|2nd|3rd|first|second|third|[A-D]|[1-4]|session|term|half))*|\d{1,2}W(?:[1-4]|K)?""" + """)\W*$""";
    internal static string[] AsideLines => [Aside0, Aside1, Aside2, Aside3, Aside4, Aside5, Aside6, Aside7];
    internal const string AsideLine = Aside0 + "|" + Aside1 + "|" + Aside2 + "|" + Aside3 + "|" + Aside4 + "|" + Aside5 + "|" + Aside6 + "|" + Aside7;
    internal static int? AsideKind(string line) => Array.FindIndex(AsideLines, a => Has(line, a)) is var at and >= 0 ? at : null;
    internal const string SeatsLine = """(?i)^\W*(?:(?:(?:open |available )?seats?|open|closed|enroll(?:ed|ment)|registered|wait-?list(?:ed)?|capacity|cap)\b\W*(?:$|\d)|\d+ ?(?:of|/) ?\d+ seats?\b)""";
    /// <summary>"Introduction to Theatre" and "History of the Library" are titles, though they end with a place.</summary>
    internal const string TitleStart = """(?i)^\W*(?:intro(?:duction)?|history|foundations?|principles|fundamentals|elements|basics|survey|theory|topics|methods) (?:to|of|in)\b""";

    // The name of a column, alone on its line. A table that was copied cell by cell starts with all of them.
    internal const string CampusName = """(?i)\bcampus$|^campus:|^\W*(?:north|south|east|west|uptown|downtown)\W*$""";
    internal const string WholeTerm = """(?i)^\W*full[- ](?:year|term)\W*$""";
    internal const string InPerson = """(?i)^\W*(?:in[- ]person|face[- ]to[- ]face|f2f)\W*$""";
    /// <summary>"Online" and "Off Campus" stand where the other classes of a list have their campus or their room.</summary>
    internal const string OnlineLine = """(?i)^\W*(?:online|remote|virtual|web|zoom)(?: (?:meeting|class|course|lecture|only))?\W*$""";
    /// <summary>"Field House", "Student Center" and "Olin Hall", and no number</summary>
    internal const string PlaceName = """(?i)^(?:[\w'’&.-]+ ){1,3}(?:""" + BuildingNames + """|gym(?:nasium)?|house|pavilion|stadium|arena)$""";
    internal const string OtherOnline = """(?i)^\W*(?:web(?:[- ]based)?|internet|distance (?:learning|education)|(?:fully|live|a?synchronous) online|(?:online|remote|virtual)[ ,/(-]+(?:live|a?sync(?:hronous)?|instruction|learning|delivery)|virtual classroom|(?:microsoft |ms )?teams|google meet|webex)\W*$""";
    internal const string ModeLine = """(?i)^\W*(?:in[- ]person|face[- ]to[- ]face|f2f|hybrid|hy-?flex|blended|synchronous|live|on[- ]campus)\W*$""";
    internal const string NoRoom = OnlineLine + """|(?i)^\W*(?:off[- ]campus|arranged|tb[ad]|to be (?:announced|determined|arranged))\W*$""";
    /// <summary>Nobody knows yet where, or who teaches it.</summary>
    internal const string NotYetKnown = """(?i)^\W*(?:tb[ad]\W*)+$""";
    internal const string PhoneNumber = """(?<!\d)\(?[2-9]\d\d\)?[-. ] ?[1-9]\d\d[-. ]\d{4}(?!\d)""";
    /// <summary>"ID 912 3456 7890"</summary>
    internal const string ZoomNumber = """[2-9]\d\d[- ]\d{3,4}[- ]\d{4}(?!\d)""";
    /// <summary>Not "241 201 4567", which can be a course with its section and the number of the class.</summary>
    internal const string PhoneWithSigns = """(?<!\d)(?:\([2-9]\d\d\) ?|[2-9]\d\d[-.]|[2-9]\d\d (?=\d{3}[-.]))[2-9]\d\d[-.]\d{4}(?!\d)""";
    internal static readonly HashSet<string> PhoneWords = ["TEL", "PHONE", "PH", "CALL", "CELL", "FAX", "TEXT", "SMS", "TTY", "MOB", "HOME", "WORK", "DEPT", "EXT", "ID"];
    internal const string ColumnName = """(?i)^\W*(?>(?:(?:crn|code|course|class|module|subject|title|name|description|section|sec|component|credits?|units?|days?|dates?|times?|hours?|periods?|sessions?|terms?|semester|start|end|schedule|when|meets|meetings?|instructors?(?:\(s)?|teacher|professor|faculty|lecturers?|status|type|campus|building|room|classroom|location|venue|where|number|no|nbr|pattern|and)\b(?>\W*))+)$""";

    /// <summary>Whether the codes beside the times of a list are rooms: "MATH 101 Calculus I", then "Tue 14:00 Sci 205". They are where every time has
    /// its class on a line of its own. After "Prereqs MATH 101", "Tue 14:00 EAR 201" and "Wed 10:00 ZOO 252" are the classes themselves.</summary>
    internal static bool AreRooms(List<(string Line, CourseCode? Course, bool IsTime, bool IsOnline)> rows, Func<CourseCode, bool> known)
    {
        var timeFirst = rows[0].IsTime;
        bool? TimeFollows(int i) => i + 1 < rows.Count ? rows[i + 1].IsTime : null;
        var heads = Enumerable.Range(0, rows.Count).Where(i => !rows[i].IsTime && TimeFollows(i) == true).Select(i => rows[i].Course).OfType<CourseCode>().ToList();
        var timed = heads.Select(c => c.Code).ToHashSet();
        // One line that could be anything ("BSCS 21") is no class over all of them.
        if (!timeFirst && timed.Count == 1 && !heads.Any(known) && rows.Where(r => r.IsTime && r.Course != null).Select(r => r.Course!.Code).Distinct().Count() > 1) return false;
        // What stands before the code of a class.
        string Lead(int i) => rows[i].Course is { } c ? rows[i].Line[..c.Range.At] : rows[i].Line;
        bool IsAside(int i, string words) => Has(words, AsideWords) || Has(Lead(i), """(?i)\b(?:for|about|to|of|in|see|after|before|than|like)\s*$""");
        // "CS 499 Final Year Project" beside "MATH 101 Calculus" is a class like it.
        var isPlain = !timeFirst && Enumerable.Range(0, rows.Count).Any(i => !rows[i].IsTime && TimeFollows(i) == true && rows[i].Course != null && !IsAside(i, rows[i].Line));
        var rooms = new HashSet<string>();
        var named = false;
        for (var i = 0; i < rows.Count; i++)
        {
            var row = rows[i];
            if (row.IsTime)
            {
                if (row.Course is { } course)
                {
                    rooms.Add(course.Code);
                    named = named || Has(row.Line[course.Range.End..], """(?i)^[\s,(-]*(?:lecture|lec|class|sect?|section|tut|tutorial)(?:\b|\d)""");
                }
                // A class can have two rooms, but hardly three, and not "EAR 201 lecture" and "ZOO 252 lecture".
                if (timeFirst ? TimeFollows(i) != false : rooms.Count > (named ? 1 : 2)) return false;
                continue;
            }
            rooms = []; named = false;
            var timeless = Has(Replace(""" - [A-Z0-9]{1,4}$""", row.Line), TimelessWords);    // "Accounting - MGT 2101 - WEB" has WEB for its section
            if (timeFirst || TimeFollows(i) == true) { if (IsAside(i, isPlain ? Lead(i) : row.Line) || timeless) return false; }
            else if (!IsAside(i, row.Line) && !timeless && !row.IsOnline && (row.Course is { } c ? timed.Contains(c.Code) : (bool?)null) != true) return false;
        }
        return true;
    }

    /// <summary>All classes and then as many times, or the other way round: columns that a copy tore apart, as one line for each. Two of each can also be a class
    /// without a time and one with two, so these give none. null for any other list.</summary>
    internal static List<string>? TornColumns(List<(string Line, bool IsCourse, bool IsTime, bool Bare, int Days, bool IsPlace)> rows)
    {
        var marks = rows.Where(r => r.IsTime || r.IsCourse && !Has(r.Line, TimelessWords)).ToList();
        if (marks.Count > 0 && marks[0].IsCourse) while (marks.Count > 0 && marks[^1].Bare) marks.RemoveAt(marks.Count - 1);   // their rooms
        var half = marks.Count / 2;
        var one = marks.Take(half).ToList();
        var other = marks.TakeLast(half).ToList();
        var courses = one.Count > 0 && one[0].IsCourse ? one : other;
        if (!(half > 1 && marks.Count == 2 * half && one.Select(r => r.IsTime).Distinct().Count() == 1 && other.Select(r => r.IsTime).Distinct().Count() == 1
            && one[0].IsTime != marks[half].IsTime && courses.Select(r => r.Bare).Distinct().Count() == 1)) return null;
        var times = one[0].IsTime ? one : other;
        if (half == 2 && !one[0].IsTime && rows.FindIndex(r => r.IsTime) is var at and >= 0 && at + 1 < rows.Count && !rows[at + 1].IsTime) return null;
        if (!(half > 2 && times.All(r => r.Days > 0))) return [];
        var places = rows.TakeLast(half).All(r => r.Bare || r.IsPlace) ? rows.TakeLast(half).Select(r => r.Line).ToList() : [.. Enumerable.Repeat("", half)];
        return [.. courses.Zip(times).Zip(places, (pair, place) => $"{pair.First.Line}\t{pair.Second.Line}\t{place}")];
    }

    internal static string OneLinePerClass(string text, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes) =>
        new OneLineEach(text, start, nicknames, classes).Read();
}

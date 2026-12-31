// `oneLineEach` of app/schedule.swift: a timetable as copied text, with the parts of each class on lines of their own. One object per text; what the
// Swift declares at the top of that function is a member here under the same name, and the function is cut into Slice1 … Slice4.
using System.Globalization;
using System.Text.RegularExpressions;
using static Lectern.Core.TimetableText;

namespace Lectern.Core;

internal sealed partial class OneLineEach
{
    internal enum Part { course, time, days, kind, place, dates, stranger, other, note }

    internal sealed record Row
    {
        public string line = "";
        public ClockSpan? time;
        public CourseCode? course;
        public Part part = Part.other;
        public int days;
        public bool bare, last, isTerm, isTitle, isNumber, isOutside;
    }

    readonly string text;
    readonly DateTime start;
    readonly IReadOnlyList<Nickname> nicknames;
    readonly IReadOnlyDictionary<string, string> classes;

    public OneLineEach(string text, DateTime start, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes)
    {
        this.text = text;
        this.start = start;
        this.nicknames = nicknames;
        this.classes = classes;
    }

    public string Read() => Slice1() ?? Slice2() ?? Slice3() ?? Slice4()!;

    /// <summary>The last row before `end` that fits, or -1.</summary>
    int d2LastIndex(int end, Func<Row, bool> fits)
    {
        for (var i = end - 1; i >= 0; i--) if (fits(rows[i])) return i;
        return -1;
    }

    /// <summary>The rows from a to before b.</summary>
    List<Row> d2Rows(int a, int b) => rows.GetRange(a, b - a);

    /// <summary>Spaces and tabs off both ends, but no line breaks.</summary>
    static string d2Trim(string s)
    {
        static bool isSpace(char c) => c == '\t' || char.GetUnicodeCategory(c) == UnicodeCategory.SpaceSeparator;
        int a = 0, b = s.Length;
        while (a < b && isSpace(s[a])) a++;
        while (b > a && isSpace(s[b - 1])) b--;
        return s[a..b];
    }

    List<Row> rows = [];
    bool inTwo;
    HashSet<int> lengths = [];
    Dictionary<string, bool> asked = [];     // a long outline has many lines, and each is asked for more than once
    List<int> labelled = [];
    string offCampus = "", partlyOnline = "", code = "";
    bool haveCampuses;
    List<int> times = [];
    List<(int code, int mode, int room)> roomed = [];
    bool isBanner;
    HashSet<string> rooms = [];
    int year;
    bool isDated;
    List<int> marks = [];
    bool isTimeFirst;
    List<(int, int)> pairs = [];
    HashSet<int> owned = [];
    bool areLettersOver;
    HashSet<string> usual = [];
    string isOfClass = "", credited = "";
    List<int> coded = [], inWords = [];
    HashSet<string> roomLines = [];
    List<string> gone = [];
    bool isTitleOverGone;
    List<int> overTimes = [];
    HashSet<int> likeNamed = [];
    List<int> dashed = [], lettered = [], sections = [], rightUnder = [], headings = [], whole = [], glued = [];
    HashSet<string> names = [];
    bool areNumberedUnder, areSectionsOver;
    string labRoom = "";
    Dictionary<string, List<int>> columnNames = [];
    int past;
    bool timeLeads;
    List<int?> unders = [];
    bool areAllRoomed, areClasses, isSecondRoom, arePairs;

    bool isNamed(int i) => Has(rows[i].line, """(?i)^\W*(?:(?:course|class) )?(?:title|name) ?[:=]""");

    /// <summary>"MATH 101" with a blank or a dash. The one that a word list has isn't `loose`, but is written like the others.</summary>
    bool isInTwo(Row row) =>
        row.course is not { } c || c.Loose || classes.ContainsKey(c.Code) && Has(Sub(row.line, c.Range), """^[A-Za-z]+[ \t-]\d""");

    bool subject(CourseCode course) =>
        classes.ContainsKey(course.Code) || Subjects.Contains(string.Concat(course.Code.TakeWhile(char.IsLetter))) && (lengths.Count != 1 || !course.Loose || lengths.Contains(course.Code.Count(char.IsNumber)));

    bool named(string line)
    {
        if (nicknames.Count == 0) return false;
        if (asked.TryGetValue(line, out var known)) return known;
        var isName = ClassNamed(line, nicknames) is not null;
        asked[line] = isName;
        return isName;
    }

    /// <summary>"MWF 9:00 Physics Building 205" under "MATH 151", "Calculus I", where a class is called Physics too</summary>
    bool isBuilding(int i, Span time)
    {
        var above = d2LastIndex(i, r => r.time != null || r.course != null);
        if (above < 0 || rows[above].time != null || d2Rows(above, i).Any(r => r.last)) return false;
        return !Has(Replace(MeetingWords, Scrub(rows[i].line[..time.At])), "[A-Za-z]{2}");
    }

    /// <summary>"08/24/2026" on a line of its own, without a day of the week.</summary>
    bool isDate(int i) =>
        i >= 0 && i < rows.Count && rows[i].time == null && rows[i].course == null && ExplicitDate(rows[i].line, start) != null && !Has(Scrub(rows[i].line), "[A-Za-z]{2}") && WeekdaySpans(rows[i].line).Count == 0;

    /// <summary>The first and the last day of a class, on two lines. In a list that goes from date to date, two of one week are two days, with nothing on at the
    /// first, and two on top are the date of a mail and the first day.</summary>
    bool isFirstOrLast(int i)
    {
        if (!isDate(i) || ExplicitDate(rows[i].line, start) is not { } day) return false;
        return !(isDated && rows.Take(i).All(r => r.time == null && r.course == null)) && new[] { i - 1, i + 1 }.Any(j =>
            isDate(j) && (!isDated || Math.Abs(ExplicitDate(rows[j].line, start) is { } other ? (other - day).TotalSeconds : 0) > 6.5 * 86_400));
    }

    bool isMark(Row row) => row.time != null || row.course != null;

    /// <summary>"Calculus I" under or over "MATH 1300" is its title where a word list has both, also with a section between them.</summary>
    bool isTitleOfCode(int i)
    {
        if (nicknames.Count == 0 || isMark(rows[i]) || ClassNamed(rows[i].line, nicknames)?.ClassName is not { } name) return false;
        return new[] { rows.Take(i).LastOrDefault(isMark), rows.Skip(i + 1).FirstOrDefault(isMark) }
            .Any(row => row != null && row.time == null && classes.TryGetValue(row.course!.Code, out var other) && other == name);
    }

    /// <summary>The words after a time, without its room and its kind</summary>
    List<string> besides(int i, ClockSpan time)
    {
        var rest = Replace(RoomWords, rows[i].line[time.Range.End..]);
        return [.. Regex.Split(Replace(WhereWords, Replace(MeetingWords, Scrub(rest))), @"[^\p{L}\p{M}]+").Where(w => w.Length > 2)];
    }

    /// <summary>Between "Statistics", which has no code, and "MWF 1:00 PM", also over "Section 1" or "Mon"</summary>
    bool isUnderName(int i)
    {
        if (!(i > 0 && !rows[i - 1].last && rows.Skip(i + 1).FirstOrDefault(r => isMark(r) || Has(Replace(MeetingWords, Scrub(r.line)), "[A-Za-z]{2}"))?.time != null)) return false;
        return named(rows[i - 1].line) || Has(rows[i - 1].line, "[A-Za-z]{3}") && !rows.Take(i).Reverse().TakeWhile(r => r.time == null).Any(r => r.course != null);
    }

    /// <summary>"15 weeks", or "1st 8 Weeks" over "LEC 001"</summary>
    bool isWeeks(int i) =>
        Has(rows[i].line, """(?i)^\W*\d{1,2} ?(?:weeks?|wks?)\W*$""")
            || AsideKind(rows[i].line) == AsideLines.Count() - 1 && i + 1 < rows.Count && Has(rows[i + 1].line, """(?i)^\W*(?:lec(?:ture)?|lab|tut(?:orial)?|sem(?:inar)?|sect?(?:ion)?|dis(?:cussion)?|rec(?:itation)?)\W*\d{1,4}[A-Z]?\W*$""");

    /// <summary>A line like this one, "Sec 101", stands between the first class and its time, and that class is no "SEC 110".</summary>
    bool isUnderFirstCode(int i)
    {
        static string letters(Row row) => string.Concat((row.course?.Code ?? "").TakeWhile(char.IsLetter));
        var first = rows.FindIndex(r => r.course != null);
        if (first < 0 || letters(rows[first]) == letters(rows[i])) return false;
        return rows.Skip(first + 1).TakeWhile(r => r.time == null).Any(r => letters(r) == letters(rows[i]));
    }

    bool hasOwnWords(int i) =>
        i + 1 < rows.Count && rows[i + 1].part == Part.other && !isTeacher(rows[i + 1]) && !Has(rows[i + 1].line, StatusLine) || Has(Replace(MeetingWords, Scrub(Replace(code, rows[i].line))), "[A-Za-z]{3}");

    /// <summary>What a line says of its class, without its words. null for a time, its days and a room, and for "TBA" or "In Person"</summary>
    string? sense(int i, bool haveModes)
    {
        var row = rows[i];
        var line = row.line;
        if (row.part == Part.time || row.part == Part.days || Has(line, NotYetKnown + "|" + NoTime)) return null;
        if (Has(line, OnlineLine + "|" + ModeLine + "|" + partlyOnline)) return haveModes ? "mode" : null;
        if (Has(line, CampusName + """|(?i)^\W*main\W*$""")) return "campus";
        if (Has(line, StatusLine)) return "status";
        if (row.part == Part.dates) return "dates";
        if (AsideKind(line) is { } kind) return $"aside {kind}";
        if (isTeacher(row)) return "name";
        if (Has(line, RegistrarNumber)) return "number";
        if (row.part == Part.kind || row.part == Part.note || Has(line, isOfClass)) return Replace("""\d+""", line, "#");
        return row.part == Part.place ? null : isSomebody(row) && !Has(line, SubjectNames) ? "name" : "title";
    }

    /// <summary>"SCI 169" is a room where "SCI 142" stands between another class and its time.</summary>
    bool isRoomOfOthers(int i, int own)
    {
        string letters(int k) => string.Concat((rows[k].course?.Code ?? "").TakeWhile(char.IsLetter));
        var marks = Enumerable.Range(0, rows.Count).Where(k => rows[k].part is Part.course or Part.time).ToList();
        return rows[i].bare && Enumerable.Range(0, marks.Count).Skip(2).Any(n =>
        {
            var (a, b) = (marks[n - 2], marks[n - 1]);
            return rows[marks[n]].part == Part.time && rows[a].part == Part.course && rows[b].part == Part.course && b != i && a != own && (n == 2 || rows[marks[n - 3]].part == Part.time) && letters(b) == letters(i) && letters(a) != letters(b);
        });
    }

    /// <summary>The lines of the class at `a`, if it has no time: they are those of the next class, or of the first one where it is the last, but for a room and a time.</summary>
    (int Lower, int Upper)? withoutTime(int a, int? next, bool haveModes)
    {
        var end = next ?? rows.Count;
        var other = next ?? rows.FindIndex(r => r.part == Part.course);
        if (other < 0 || other == a || rows[a].course == null || rows[other].course == null || d2Rows(a, end).Any(r => r.part is Part.time or Part.stranger)) return null;
        bool isTitle(int i) => i >= 0 && i < rows.Count && rows[i].part == Part.other && Has(rows[i].line, "[A-Za-z]{3}") && !isTeacher(rows[i]) && !Has(rows[i].line, StatusLine + "|" + CampusName + "|" + AsideLine + """|(?i)^\W*main\W*$""");
        bool isOver(int i) => isTitle(i - 1) && !rows[i - 1].last;
        // "Smith" and "Jane Smith" could be who teaches.
        bool isSureTitle(int i) => isTitle(i) && (Has(rows[i].line, SubjectNames + """|(?i:(?:ology|ics|tion|ment|istry|atomy|onomy|ography|osophy)\b)""") || rows[i].line.Contains(' ') && !isSomebody(rows[i]));
        var areOver = isOver(a) && isOver(other) && other - 1 > a || isOver(a) && isOver(other) && next == null;
        int from = areOver ? a - 1 : a, to = areOver && next != null ? end - 1 : end;
        // "3 units" and "005" behind the last code are taken for the foot of the list.
        var lines = new List<(string Sense, int At, bool CanMiss)>();
        for (var i = a + 1; i < Math.Max(a + 1, to); i++)
            if (sense(i, haveModes) is { } said) lines.Add((said, i, rows[i].isNumber || Has(rows[i].line, credited)));
        if (lines.Count == 0 || roomLines.Contains(rows[a].line) || next != null && (roomLines.Contains(rows[other].line) || isRoomOfOthers(other, a))) return null;
        // Right under a time it can be the room of that.
        var above = a - 1;
        while (above >= 0 && rows[above].part is not (Part.course or Part.time or Part.days) && sense(above, haveModes) == null && !(rows[above].part == Part.place && Has(rows[above].line, """\d"""))) above -= 1;
        var isUnderTime = above >= 0 && rows[above].part is Part.time or Part.days || next == null && rows.Take(a).LastOrDefault(r => r.part is Part.course or Part.time)?.part == Part.time;
        // So can the last code of the list, "SCI 257", "3 credits", unless it has a title, is of a subject this knows, or another one under a time has the same lines
        // and a time of its own.
        bool isLike(int c)
        {
            if (c == a || rows[c].part != Part.course || rows.Take(c).LastOrDefault(r => r.part is Part.course or Part.time)?.part != Part.time) return false;
            var end = rows.FindIndex(c + 1, r => r.part is Part.course or Part.time);
            if (end < 0 || rows[end].part != Part.time) return false;
            var said = Enumerable.Range(c + 1, end - c - 1).Select(k => sense(k, haveModes)).OfType<string>().ToList();
            return said.Count >= lines.Count && said.Take(lines.Count).SequenceEqual(lines.Select(l => l.Sense));
        }
        if (next == null && (isUnderTime && rows[a].bare && !areOver && !isSureTitle(a + 1) && !Enumerable.Range(0, rows.Count).Any(isLike)
            || !isOver(a) && isOver(other) && Enumerable.Range(0, rows.Count).Any(k => k != other && rows[k].part == Part.course && isOver(k)))) return null;
        // All classes can stand over all times, each time under the one before.
        var start = d2LastIndex(a, r => r.part == Part.time) is var s && s >= 0 ? s : 0;
        var first = rows.FindIndex(other, r => r.part == Part.time) is var f && f >= 0 ? f : rows.Count;
        var after = rows.FindIndex(first, r => r.part == Part.course) is var g && g >= 0 ? g : rows.Count;
        if (next != null && after == rows.Count)
        {
            var count = d2Rows(first, after).Count(r => r.part == Part.time);
            if (count > 1 && count >= d2Rows(start, first).Count(r => r.part == Part.course)) return null;
        }
        // "Aug 24 - Dec 11", "Jane Smith" and "Baker 126" under a time are over the next one of the same class. "Arranged" stands where the others have a time and a room.
        bool againHasAll()
        {
            var again = Enumerable.Range(after + 1, rows.Skip(after + 1).TakeWhile(r => r.part != Part.course).Count()).Select(k => sense(k, haveModes)).ToList();
            return lines.All(l => l.CanMiss || again.Contains(l.Sense));
        }
        var isOwnUnder = after == rows.Count || rows.Skip(after + 1).FirstOrDefault(r => r.part is Part.course or Part.time)?.part != Part.time || againHasAll();
        var left = new List<(string Sense, int At, bool CanMiss)>(lines);
        bool isTimed = false, isRoomed = false, isSure = d2Rows(a + 1, Math.Max(a + 1, to)).Any(r => Has(r.line, NoTime + """|(?i)^\W*(?:to be )?arranged\W*$"""));
        int over = 0, found = 0, codesOver = 0, codesUnder = 0;
        List<string> under = [];
        var isShared = false;
        var lastTime = d2LastIndex(rows.Count, r => r.part == Part.time) is var t && t >= 0 ? t : 0;
        var atEnd = Enumerable.Range(0, rows.Count).SkipWhile(k => k <= lastTime).Select(k => sense(k, haveModes)).OfType<string>().ToHashSet();
        for (var i = other + 1; i < (next == null ? from : rows.Count); i++)
        {
            var row = rows[i];
            if (row.part == Part.stranger) return null;
            if (row.part == Part.time) isTimed = true;
            else if (row.part == Part.course)
            {
                if (left.Count == 0 && isTimed) break;
                if (isTimed) codesUnder += 1; else codesOver += 1;
                if (!(codesOver + codesUnder < 2 && row.course?.Range.Length == row.line.Length)) return null;
            }
            else if (sense(i, haveModes) is { } now)
            {
                if (next == null && (left.Count == 0 || now != left[0].Sense) && (row.isNumber || Has(row.line, credited))) continue;
                if (after == rows.Count && next != null) left = left.SkipWhile(l => l.Sense != now && l.CanMiss).ToList();
                if (left.Count == 0) { if (isTimed) break; else continue; }
                var wanted = left[0];
                // "Modern Art" could be who teaches, as "Nutrition and Health" could not.
                if (!(now == wanted.Sense || i - other == wanted.At - a && isTitle(i) && isTitle(wanted.At))) return null;
                left.RemoveAt(0);
                found += 1;
                if (now is not ("name" or "title" or "campus" or "mode") && (!isTimed || atEnd.Contains(now))) isShared = true;
                if (!isTimed) over += 1; else if (codesUnder == 0 && !isUnderTime && isOwnUnder) under.Add(now);
                if (isTimed ? codesUnder == 0 && !isUnderTime && isOwnUnder && Has(row.line, credited) : now is not ("name" or "title" or "campus" or "mode")) isSure = true;
            }
            else if (row.part == Part.place && Has(row.line, """[A-Za-z]{3}.*\d""") && codesUnder == 0 && (!isTimed || rows.Skip(i + 1).FirstOrDefault(r => r.part is Part.course or Part.time)?.part != Part.time)) isRoomed = true;
        }
        if (!(isTimed && found > 0 && left.All(l => l.CanMiss && next != null && after == rows.Count))) return null;
        // "HUM 313" right over another time is a room where the classes have something over theirs, and this class shows what.
        if (over > 0 && Enumerable.Range(0, rows.Count).Any(i =>
            i != other && rows[i].part == Part.course && !(areOver && isOver(i)) && rows.Skip(i + 1).FirstOrDefault(r => r.part != Part.days)?.part == Part.time && rows.Take(i).LastOrDefault(r => r.part is Part.course or Part.time)?.part == Part.time)) return null;
        var areTitled = isTitle(a + 1) && isSureTitle(other + 1) && rows[a + 1].line != rows[other + 1].line && (lines.Count > 1 && (!isUnderTime || isSureTitle(a + 1)) || isSureTitle(a + 1) && (codesOver > 0 || !rows[other].bare) && (!isUnderTime || new[] { a, other }.All(k => Has(rows[k + 1].line, SubjectNames))));
        // Where each time has two codes over it, the second one can be the room: "ENG 323", "Fundamentals of Design", "EDUC307", "Smith".
        var times = Enumerable.Range(0, rows.Count).Where(k => rows[k].part == Part.time).ToList();
        var areAllPaired = times.Count > 1 && times.Select((time, n) => (time, n)).All(x => d2Rows(x.n == 0 ? 0 : times[x.n - 1], x.time).Count(r => r.part == Part.course) == 2);
        // "KIN 385", "Physical Fitness" is a class as "MATH 392", "Calculus I" is, which has no time either.
        var isAsGone = gone.Count > 0 && over + under.Count == lines.Count && gone.SequenceEqual(lines.Select(l => $"{l.At - a} {(l.Sense == "name" ? "title" : l.Sense)}"));
        // "Inclusive Classrooms" could be who teaches, but not over a code with "3.00" or "Enrolled" under it, as the next class has.
        if (areOver && next != null && (new[] { a, other }.All(k => sense(k - 1, haveModes) == "title") || isShared && (isSureTitle(a - 1) || isSureTitle(other - 1)))) return (from, to);
        return isSure || over > 1 || under.Count > 1 && !under.All(u => u is "name" or "title") || over > 0 && found > 2 || isAsGone || !areAllPaired && (areTitled || isRoomed && !isUnderTime) ? (from, to) : null;
    }

    // "Jane Doe" over the first class says whose timetable this is, where the titles stand under the codes.
    bool isTitleOnly(int i)
    {
        if (!(i >= 0 && i < rows.Count && rows[i].part == Part.other && Has(rows[i].line, "[A-Za-z]{3}") && !isTeacher(rows[i]) && !Has(rows[i].line, StatusLine + "|" + CampusName))) return false;
        return Has(rows[i].line, SubjectNames + """|(?i:(?:ology|ics|tion|ment|istry|atomy|onomy|ography|osophy)\b)""") || rows[i].line.Contains(' ') && !isSomebody(rows[i]);
    }

    string? ending(Row row) =>
        FirstMatch("""^[A-Z][\w&',:-]*(?: [\w&',:-]+)*?((?i: 0\d{1,2}| ?\((?:(?:section|sec|lecture|lec)\.? ?)?[a-z]?\d{1,3}\)|(?: ?[-–,:])? (?:section|sec|lecture|lec|group)\.?(?: [a-z]?\d{1,3}| [a-z])?))$""", row.line) is { } m
            ? Replace("""\d+""", m[1], "#").ToLowerInvariant() : null;

    /// <summary>"Jane Doe" or "Staff"</summary>
    bool isSomebody(Row row) => isTeacher(row) || row.part == Part.other && Has(row.line, PersonLine);

    bool isUnderCode(int i) => i > 0 && rows[i - 1].part == Part.course;
    bool isOverCode(int i) => i + 1 < rows.Count && rows[i + 1].part == Part.course;

    bool isWhole(int i) => rows[i].part == Part.course && Has(rows[i].line, """^[A-Za-z]+\d+[A-Za-z]?$""");
    bool isUnlike(int i) => rows[i].part == Part.course && !isWhole(i);

    /// <summary>"SCIENCE 205" is read as one piece, and can be such a room as well.</summary>
    bool isLong(int i) => rows[i].part == Part.course && rows[i].course?.Loose == false && Has(rows[i].line, """^[A-Z]{6,12}[ \t]\d{2,4}[A-Z]?$""");

    // The title of a class, its section or who teaches it can stand between them. "EDUC383", "TBA", "TR", "11:00 AM" is a class.
    bool isTitleOrTeacher(Row row) => !timeLeads && (row.part == Part.other || isTeacher(row) || row.part == Part.note && Has(row.line, AsideLine) && !Has(row.line, """\d"""));
    bool isBeside(Row row) => !timeLeads && (isTitleOrTeacher(row) || row.part == Part.kind || Has(row.line, NotYetKnown + "|" + WholeTerm + "|" + InPerson));
    bool isFirstUnlike => rows.FindIndex(r => r.part == Part.course) is var f && f >= 0 && isUnlike(f);

    /// <summary>Under a time, or under the days that follow it. Who teaches can stand between them where the first class is "KIN 216" or has a title.</summary>
    bool isUnder(int i)
    {
        if (rows[i - 1].part == Part.time) return true;
        if (!(!timeLeads && isFirstUnlike)) return false;
        var above = d2LastIndex(i, r => !isBeside(r));
        if (above < 0) return false;
        return rows[above].part == Part.time || rows[above].part == Part.days && above > 0 && rows[above - 1].part == Part.time;
    }

    int below(int i)
    {
        var next = rows.FindIndex(i + 1, r => !isBeside(r)) is var n && n >= 0 ? n : past;
        if (!(next < past && rows[next].part == Part.days)) return next;
        return rows.FindIndex(i + 1, r => !isTitleOrTeacher(r) && !Has(r.line, WholeTerm)) is var m && m >= 0 ? m : past;
    }

    /// <summary>Its time or its days come next, also after "Face to Face", "Enrolled" or "Lecture", or nothing does.</summary>
    bool isRightOver(int i)
    {
        var next = rows.FindIndex(i + 1, r => !Has(r.line, InPerson + "|" + StatusLine) && !(r.part == Part.kind && !Has(r.line, """\d"""))) is var n && n >= 0 ? n : past;
        return next >= past || rows[next].part is Part.days or Part.time;
    }

    bool isRoomName(int? i) => i is { } k && rows[k].part == Part.place && !isTeacher(rows[k]);

    string? Slice1()
    {
        foreach (var raw in text.Split('\n'))
        {
            var line = ColonTimes(d2Trim(Replace("""^\s*\d{1,2}[.)]\s+(?=[A-Za-z]{2})""", raw, "")));   // "2. PHYS 110"
            if (line.StartsWith('#') || line.StartsWith('>') || Has(line, PrintStamp) || Has(line, """^[-=_*~]{3,}$""")) continue;
            if (line.Length > 0) rows.Add(new Row { line = line, time = ClockSpan(line) }); else if (rows.Count > 0) rows[^1].last = true;
        }
        // An empty line ends a group, unless there is one after every line, or after all but one of many.
        var tight = rows.SkipLast(1).Count(r => !r.last);
        if (tight == 0 || tight == 1 && rows.Count > 4) foreach (var r in rows) r.last = false;
        // A row of hours is over a grid, and none of them is a class's.
        if (!rows.Any(r => r.time != null) || rows.Any(r => r.time != null && ClockSpans(r.line).Count > 2 && WeekdaySpans(r.line).Count == 0)) return text;
        foreach (var r in rows) r.course = CourseCode(r.line, classes);
        // Where the lines of the classes begin with "Course Code:", "CS 101 class schedule" over them is none.
        labelled = Enumerable.Range(0, rows.Count).Where(i => rows[i].course is { } c && Has(rows[i].line[..c.Range.At], """^\W*""" + CourseLabel)).ToList();
        if (labelled.Count > 1 && (!rows.Take(labelled[0]).Any(r => r.time != null) || !rows.Skip(labelled[^1]).Any(r => r.time != null)))
            for (var i = 0; i < labelled[0]; i++) if (Has(rows[i].line, ListWords)) rows[i].course = null;
        // "Title: ENGLISH 101" beside "Course: ENG 101" is its title.
        foreach (var (a, b) in labelled.Zip(labelled.Skip(1)))
        {
            if (!(b == a + 1 && isNamed(a) != isNamed(b) && rows[a].time == null && rows[b].time == null)) continue;
            var title = isNamed(a) ? a : b;
            rows[title].course = null;
            rows[title].isTitle = true;
        }
        inTwo = rows.All(r => r.time != null || isInTwo(r));
        // How many digits the classes with a title have. "CHEM 205" beside "MATH 1300 Calculus I" is a room.
        foreach (var row in rows)
        {
            if (!(row.time == null && row.course is { } course)) continue;
            var after = row.line[course.Range.End..];
            if (Has(after, "[A-Za-z]{4}") && !Has(after, WhereWords)) lengths.Add(course.Code.Count(char.IsNumber));
        }
        // "Main" is the campus where a class is online, unless "110" under it says that it is a building.
        // An online class without a time says nothing of the lines of the others.
        if (Enumerable.Range(0, rows.Count).Any(i =>
            (Has(rows[i].line, OnlineLine) || Has(rows[i].line, OtherOnline)) && (rows.Skip(i + 1).FirstOrDefault(r => r.time != null || r.course != null)?.time != null || rows.Take(i).LastOrDefault(r => r.time != null || r.course != null)?.time != null)))
        {
            for (var i = 0; i < rows.Count; i++)
                if (Has(rows[i].line, """(?i)^\W*main\W*$""") && !named(rows[i].line) && !(i + 1 < rows.Count && Has(rows[i + 1].line, """^\W*(?:[A-Z]\W?)?\d{1,4}[A-Z]?\W*$"""))) rows[i].line = "Main Campus";
        }
        // "Web Based" and "Internet" say what "Online" says, and "To Be Announced" is "TBA". So does "Off Campus" where no class has a line like "Main Campus".
        offCampus = """(?i)^\W*off[- ]campus\W*$""";
        haveCampuses = rows.Any(r => Has(r.line, CampusName) && !Has(r.line, offCampus));
        for (var i = 0; i < rows.Count; i++)
        {
            if (!(rows[i].time == null && !named(rows[i].line))) continue;
            rows[i].isOutside = Has(rows[i].line, """(?i)^\W*(?:off[- ]campus|to be \w+)\W*$""");
            if (Has(rows[i].line, OtherOnline) || !haveCampuses && Has(rows[i].line, offCampus)) rows[i].line = "Online";
            else if (Has(rows[i].line, """(?i)^\W*(?:arranged|to be (?:announced|determined|arranged|assigned))\W*$""")) rows[i].line = "TBA";
        }
        // "Online" or "Partially Online" between a class and "Baker 261" over its time says no more than "Hybrid" does: the others have such a line and a room there too,
        // or the room is written in another way than the code.
        partlyOnline = """(?i)^\W*(?:(?:partial(?:ly)?|mostly|hybrid|blended|mixed|live|a?synchronous|in[- ]person|(?:on[- ])?campus)[ /&+,-]+){0,2}(?:online|remote|virtual|web)(?:[ /&+,-]+(?:hybrid|blended|mixed|live|a?synchronous|in[- ]person|(?:on[- ])?campus|enhanced)){0,2}\W*$""";
        times = Enumerable.Range(0, rows.Count).Where(i => rows[i].time != null).ToList();
        foreach (var (before, time) in times.Prepend(-1).Zip(times))
        {
            var codes = Enumerable.Range(before + 1, time - before - 1).Where(i => rows[i].course != null).ToList();
            var modes = Enumerable.Range(before + 1, time - before - 1).Where(i => Has(rows[i].line, partlyOnline + "|" + ModeLine) && !named(rows[i].line)).ToList();
            if (codes.Count == 2 && modes.Count == 1 && codes[0] < modes[0] && modes[0] < codes[1] && rows[codes[1]].course?.Range.Length == rows[codes[1]].line.Length) roomed.Add((codes[0], modes[0], codes[1]));
        }
        if (roomed.Count > 0)
        {
            var haveModes = roomed.Count > 1 && roomed.Any(one => !Has(rows[one.mode].line, partlyOnline));
            foreach (var one in roomed)
            {
                if (!Has(rows[one.mode].line, partlyOnline)) continue;
                var isUnlikeCode = Has(rows[one.room].line, """^[A-Z][a-z]+ \d{2,4}[A-Z]?$""") && Has(rows[one.code].line, """^\W*[A-Z]{2,}\W?\d""") && !subject(rows[one.room].course!);
                // "HUM 435", "Online", "NUR 261" without titles can be two classes, and the first one has no time.
                var isTitled = one.mode > one.code + 1 || Has(rows[one.code].line, """\d\W+[A-Za-z]{3}""");
                if (haveModes && isTitled || isUnlikeCode) rows[one.mode].line = "Hybrid";
            }
        }
        code = """[A-Za-z]+[ -]?\d+[A-Z]?""";
        // The page of Banner that has a table with the times under each class
        isBanner = rows.Any(r => Has(r.line, """(?i)^\W*scheduled meeting times\W*$"""));
        year = start.Year;
        for (var i = 0; i < rows.Count; i++)
        {
            if (rows[i].time is not { } time)
            {
                // "FA26 Schedule" and "SY2026" stand over a list, and "Columbus, OH 43210" under it. They are no class of it.
                if (rows[i].course is { } c1 && !classes.ContainsKey(c1.Code))
                {
                    string letters = string.Concat(c1.Code.TakeWhile(char.IsLetter)), number = string.Concat(c1.Code.SkipWhile(char.IsLetter));
                    var isTitled = Has(rows[i].line[c1.Range.End..], """[A-Za-z]{3}|^ ?- ?[A-Z]?\d{2,3}[A-Z]?$""") && !Has(rows[i].line, ListWords);
                    var value = int.TryParse(number, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var parsed) ? parsed : 0;
                    if (IsTerm(letters, number) || Has(rows[i].line, """, [A-Z]{2} \d{5}(?:-\d{4})?\W*$""") || (!subject(c1) && !isTitled && Math.Abs((long)value - year) < 2)) { rows[i].course = null; rows[i].isTerm = true; }
                }
                continue;
            }
            if (rows[i].course is { } course)
            {
                // "Tue 14:00 Sci 205" can have the room of the class above, and so can "Tue 14:00 SCI205". "Tue 14:00 QRS 110 Sci 205" has a class.
                var after = rows[i].line[course.Range.End..];
                var isLabelled = Has(rows[i].line[..course.Range.At], CourseLabel);
                if (!((course.Loose || inTwo && (isBanner || !Has(after, "[A-Za-z]"))) && !subject(course) && !isLabelled && course.Range.At > time.Range.At && !Has(Scrub(after), RoomWords))) return text;
                rooms.Add(course.Code);
            }
            if (named(rows[i].line) && !isBuilding(i, time.Range)) return text;
        }
        if (rows.Any(r => r.time == null && r.course is { } c && rooms.Contains(c.Code))) return text;
        if (nicknames.Count == 0 && !rows.Any(r => r.course != null)) return text;

        isDated = Enumerable.Range(0, rows.Count).Any(i => isDate(i) && !isDate(i - 1) && !isDate(i + 1));
        // The words after a time are its room and who teaches it: it stands right over its class in a list whose times come first, or it is the first one under
        // its class where each class has an empty line there.
        marks = Enumerable.Range(0, rows.Count).Where(i => isMark(rows[i]) || named(rows[i].line) && !isTitleOfCode(i)).ToList();
        isTimeFirst = marks.Count > 0 && rows[marks[0]].time != null;
        pairs = marks.Zip(marks.Skip(1)).Where(p => rows[p.First].time == null && rows[p.Second].time != null).Select(p => (p.First, p.Second)).ToList();
        owned = isTimeFirst ? marks.Zip(marks.Skip(1)).Where(p => p.Second == p.First + 1 && rows[p.First].time != null && rows[p.Second].time == null && !rows[p.First].last).Select(p => p.First).ToHashSet()
            : (pairs.Count > 1 || marks.Count == 2) && pairs.All(p => d2Rows(p.Item1, p.Item2).Any(r => r.last)) ? pairs.Select(p => p.Item2).ToHashSet() : [];
        // "L01" stands over the first class, so "L02" is of the next one.
        areLettersOver = rows.FindIndex(r => r.course != null) is var withCode && withCode > 0 && Has(rows[withCode - 1].line, """^[A-Z]0\d$""");
        // "Main Campus" and "Jane Doe" are after another time of a class too.
        usual = Enumerable.Range(0, rows.Count).SelectMany(i => rows[i].time is { } time && (owned.Contains(i) || i == 0 || !rows[i - 1].last) ? besides(i, time) : []).ToHashSet();
        for (var i = 0; i < rows.Count; i++)
        {
            var line = rows[i].line;
            var spans = WeekdaySpans(line);
            var dated = ExplicitDate(line, start) != null;
            rows[i].days = dated ? 1 : spans.SelectMany(s => s.Days).Count();
            if (rows[i].time is { } time)
            {
                // "Dentist Tue 14:00" is no meeting of the class above, nor "Mon 17:00-21:00 Work", nor any other word after an empty line. Right under a class
                // "TR 11:00-12:15 Gym" has a place.
                var lead = Scrub(line[..Math.Min(time.Range.At, spans.Count > 0 ? spans.Min(s => s.Range.At) : int.MaxValue)]);
                var rest = Replace(RoomWords, line[time.Range.End..]);
                var above = d2LastIndex(i, r => r.part is not (Part.other or Part.kind or Part.note or Part.dates) && !Has(r.line, WholeTerm));
                var isUnderClass = above >= 0 && rows[above].part == Part.course && !d2Rows(above, i).Any(r => r.last);
                var strange = Has(rest, OtherWords) && !isUnderClass || (i > 0 && rows[i - 1].last && !owned.Contains(i) && !Has(lead, MeetingWords) && besides(i, time).Any(w => !usual.Contains(w)));
                if (!Has(Replace(MeetingWords, lead), "[A-Za-z]{2}") && !strange) rows[i].part = Part.time;
            }
            else if (rows[i].course == null && Has(line, SeatsLine) && Has(line, """\d"""))
            {
                rows[i].part = Part.note;
            }
            else if (rows[i].isTitle || isTitleOfCode(i) || (i > 0 && rows[i - 1].part == Part.course || i + 1 < rows.Count && rows[i + 1].course != null) && !isMark(rows[i]) && Has(line, TitleStart) && !named(line))
            {
                rows[i].part = Part.other;
            }
            else if (rows[i].course == null && IsAddress(line) && Has(line, WhereWords) && named(line) && i > 0 && !rows[i - 1].last && rows.Take(i).LastOrDefault(isMark) is { time: null }
                     && rows.Skip(i + 1).FirstOrDefault(isMark)?.time != null)
            {
                rows[i].part = Part.place;   // "Physics Building 205" between "MATH 151" and its time, where a class is called Physics too
            }
            else if (rows[i].course is { } c1 && (Has(line, PlaceLabel) || c1.Loose && !subject(c1)
                         && (Has(line[..c1.Range.At], WhereWords + "|" + PlaceBefore) && !Has(line, TitleStart)
                             && !Has(line[c1.Range.End..], """^ - [A-Z]?\d{2,3}[A-Z]?$""") || i > 0 && Has(rows[i - 1].line, """(?i)^\W*(?:room|location|where|building|office)\W*$""")
                             && !(i > 1 && Has(rows[i - 2].line, ColumnName) && i + 1 < rows.Count && !Has(rows[i + 1].line, ColumnName)))))
            {
                rows[i].part = Part.place;   // "Room: SCI 205", or "Room" and then "SCI 205", but not under "Days", "Time", "Room", the names of columns
            }
            else if (rows[i].course is { } c2 && c2.Loose && !subject(c2) && i > 0 && rows[i - 1].part == Part.course
                     && Has(line[..c2.Range.At], """(?i)^\W*(?:lecture|lab|tutorial|seminar|discussion|recitation|class)\W+$|^(?-i:[A-Z][a-z]+), $"""))
            {
                rows[i].part = Part.place;   // "Lecture - SCI 205" or "Smith, SCI 205" under its class
            }
            else if (rows[i].course is { } c3 && c3.Loose && Has(c3.Code, """^(?:DIS|REC)(?:0\d*|\d{2,3})$""") && !Has(Replace(MeetingWords, Scrub(line)), "[A-Za-z]{2}")
                     && !Has(line[c3.Range.End..], """\d""") && rows.Take(i).Any(r => r.part == Part.course) && !rows.Skip(i + 1).TakeWhile(r => !isMark(r)).Any(r => Has(r.line, """(?i)^\W*lec(?:ture)?\b""")))
            {
                rows[i].part = Part.kind;    // "DIS 101" under a class is its section. "REC 7391" is a class, and so is "REC 333" over "LEC".
            }
            else if (rows[i].course is { } c4 && c4.Loose && Has(c4.Code, """^(?:SECT?|GRP|CLASS|NBR|REF|ID)\d+$""") && c4.Range.Length == line.Length
                     && d2LastIndex(i, r => r.part is Part.course or Part.time or Part.days or Part.stranger) is var own && own >= 0 && rows[own].part == Part.course
                     && !d2Rows(own + 1, i).Any(r => Has(r.line, TimelessWords) && !Has(r.line, NotYetKnown))
                     && (!rows[own].bare || own == 0 || rows[own - 1].part != Part.time || isUnderFirstCode(i)))
            {
                // So is "Sec 101", though "SEC 110" can be a course on Security, and "Ref 1234" is its number.
                rows[i].part = Has(c4.Code, "^(?:SECT?|GRP)") ? Part.kind : Part.note;
            }
            else if (rows[i].course != null || named(line))
            {
                // Several classes are no heading, and those that one asks for, or is the same as, say nothing.
                var lead = rows[i].course is { } c5 ? line[..c5.Range.At] : line;
                rows[i].part = Has(line, "(?i)requisite|exclusion|equivalent") || Has(lead, """(?i)cross-? ?list|same as|also (?:listed|offered)|combined with|formerly""") ? Part.other
                    : FirstMatch("""(?:[,;&+]|\band\b) *(?!(?:LEC|TUT|PRA|LAB|SEM|SECT?|DIS|REC|CRN|ROOM|RM|HALL)\b)([A-Z]{2,5})[ -]?\d{2,4}\b""", line) is { } m1
                        // "MATH 1300, SCI 205" has its room there.
                        && (Subjects.Contains(m1[1]) || !(rows[i].course is { } c6 && subject(c6))) ? Part.stranger : Part.course;
                // "SCI 205" alone on a line can be the room of the time above, or the next class.
                var isBare = false;
                if (rows[i].course is { } c7)
                {
                    var after = line[c7.Range.End..];
                    isBare = c7.Loose && !subject(c7) && !Has(line[..c7.Range.At], """\w""") && (!Has(after, """\w""") || Has(after, PlaceAfter) && !Has(after, TitleStart));
                }
                rows[i].bare = isBare;
            }
            else if (LineDates(line, start, spans) is LineDates.Terms && spans.Count == 0)
            {
                rows[i].part = Part.dates;   // "8/24/2026 - 12/11/2026" and "(begins Aug 24)" are of the time beside them, and no day over a list
            }
            else if (Has(line, """(?i)^\W*(?:online|remote|virtual|web)[ -]+(?:lecture|lec|tutorial|tut|lab(?:oratory)?|seminar|discussion|recitation)\W*$"""))
            {
                rows[i].part = Part.kind;
            }
            else if (isFirstOrLast(i))
            {
                rows[i].part = Part.dates;
            }
            else if (Replace("""(?i)\b(?:course|instruction(?:al)?|event|type|components?|format|activity|kind|nbr|number)\b|\bcomput(?:er|ing) (?=practical)""", Replace(MeetingWords, Scrub(line))) is var words
                     && !Has(dated ? Replace(WhereWords, Replace(RoomWords, words)) : words, "[A-Za-z]{2}") && (rows[i].days > 0 || Has(line, MeetingWords)))
            {
                rows[i].part = rows[i].days > 0 ? Part.days : Has(line, WithLab) ? Part.note : Part.kind;
            }
            else if (i > 0 && (rows[i - 1].part == Part.course || rows[i - 1].part == Part.time && (i + 1 == rows.Count || rows[i + 1].time == null)) && !Has(line, WithLab)
                     && Has(line, """(?i)^(?:[\w&'-]+ ){1,6}(?:lab(?:oratory)?|practical)(?: (?:class|session))?$"""))
            {
                rows[i].part = Part.kind;    // "General Chemistry Lab" under the class
            }
            else if (Has(line, WholeTerm))
            {
                rows[i].part = Part.place;   // as "Fall 2026" is
            }
            else if (Has(line, NoTime))
            {
                rows[i].part = Part.note;    // "No meeting times" is no title
            }
            else if (dated || Has(line, NoteWords) || Has(line, PhoneNumber) || Has(line, FootLine) || (Has(line, """\d""") && Has(line, AsideWords) && MeetingKind(line) == "skip"))
            {
                rows[i].part = Part.note;    // "Midterm: Oct 14", "4 credits, no final", "Quizzes every Friday", "Questions? Call 555-123-4567"
            }
            else if (rows[i].isTerm || Has(line, RegistrarNumber) && isUnderName(i))
            {
                rows[i].part = Part.note;
            }
            else if (Has(line, """^[A-Z]0\d$""") && i > 0 && (rows[i - 1].part is Part.course or Part.kind || rows[i - 1].part == Part.other && i > 1 && rows[i - 2].part == Part.course && !areLettersOver))
            {
                rows[i].part = Part.kind;    // "L01"
            }
            else if (Has(line, """^0\d{1,2}$""") && !(i > 0 && rows[i - 1].part == Part.place && !Has(rows[i - 1].line, """\d""" + "|" + CampusName + "|" + WholeTerm)))
            {
                rows[i].part = i > 0 && rows[i - 1].part == Part.time ? Part.note : Part.kind;   // "001" is a section, unless "Olin Hall" is over it
                rows[i].line = "Section " + line;
                rows[i].isNumber = true;
            }
            else if (Has(line, """^\d\d-\d{3}[A-Z]?$""") && rows.Take(i).LastOrDefault(r => r.part != Part.kind) is { part: Part.course, course: null })
            {
                rows[i].part = Part.place;   // "12-204" under "Nursing Practice"
            }
            else if (!Has(line, """(?i)^\d{1,2}\.(?:00|25|50|75)0?(?: ?(?:cr|credits?|units?|credit hours?|hours?|hrs?)\.?)?$""") && Has(line, """^(?:\d\d-\d{3}|\d{1,2}[A-Z]{0,3}\.[A-Z]{0,2}\d{2,4}[A-Z]?|[A-Z]{2,5} [A-Z]\d{3,4}|(?:[A-Z] ){1,2}[A-Z]? ?\d{3}|[A-Z]{2,5}[-_][A-Z]+ \d{3})[A-Z]?\b(?:-\d)?(?![:.])"""))
            {
                rows[i].part = Part.stranger;    // "15-112", "18.06", "COMS W1004", "C S 312", "MATH-M 211": classes this can't read. "3.00" is a number of credits.
            }
            else if (FirstMatch("""^([A-Za-z]{2,12})[ -]?(\d+)""", line) is { } m && !Has(line, WhereWords) && !Has(line, MeetingWords) && !Has(line, ListWords) && (Subjects.Contains(m[1].ToUpperInvariant()) || m[2].Length == 1)
                     && !(m[0] == line && !Subjects.Contains(m[1].ToUpperInvariant()) && rows.Take(i).LastOrDefault(r => r.part is not (Part.other or Part.days or Part.kind or Part.dates) && !isTeacher(r) && !Has(r.line, NotYetKnown))?.part == Part.time
                         && rows.Skip(i + 1).FirstOrDefault(r => isMark(r) || named(r.line))?.time == null))
            {
                // "BIOL 3 Cells" is a class this can't read. "Calculus 2" can be one, and "Units 4" is none. "LT9" alone under a time is its room, unless its own
                // comes next.
                rows[i].part = m[1] == m[1].ToUpperInvariant() || Subjects.Contains(m[1].ToUpperInvariant()) ? Part.stranger : Part.other;
            }
            else if (Has(line, """(?i)^[a-z].* (?:to|since|from|before|after|until) 1\d{3}$"""))
            {
                rows[i].part = Part.other;   // "US History to 1877"
            }
            else if ((Has(line, """\d""") || Has(line, WhereWords)) && (!Has(line, AsideLine) || isWeeks(i)))
            {
                // "Engineering Economy (ISYE 3025)" is a class too, of a subject this doesn't know. "Department of Theatre" and "1st 8 Weeks" are no places, but "15 weeks" ends no meeting.
                rows[i].part = Has(line, CodeInBrackets) && !Has(line, WhereWords) ? Part.stranger : Part.place;
            }
        }
        // "Department of Mathematics", "Standard Letter" and "jsmith@example.edu" are no title, and what is said of two classes, as "Evening Program", is the title of neither.
        // "Jane Smith" can teach both, and what stands behind a time parts two classes. "Acting" is the title of two where "Ballet" stands in the same place in a third.
        {
            List<HashSet<string>> codes = [];
            Dictionary<int, int> ofClass = [];
            var isTimed = true;
            for (var i = 0; i < rows.Count; i++)
            {
                if (rows[i].part == Part.course)
                {
                    if (isTimed) codes.Add([]);
                    codes[^1].Add(rows[i].course?.Code ?? rows[i].line);
                    isTimed = false;
                }
                else if (rows[i].part == Part.time) isTimed = true;
                else if ((rows[i].part == Part.other || rows[i].part == Part.place && Has(rows[i].line, AsideLine)) && codes.Count > 0 && (!isTimed || Has(rows[i].line, """\w@\w"""))) ofClass[i] = codes.Count - 1;
            }
            string look(int i)
            {
                if (!(i >= 0 && i < rows.Count)) return "";
                return rows[i].part is Part.course or Part.time or Part.days or Part.other ? rows[i].part.ToString() : Replace("""\d+""", rows[i].line, "#");
            }
            var places = ofClass.Keys.Order().Where(k => !Has(rows[k].line, AsideLine)).GroupBy(k => look(k - 1) + "/" + look(k + 1)).Select(g => g.ToList()).ToList();
            var classesOf = ofClass.Keys.Order().GroupBy(k => rows[k].line).ToDictionary(g => g.Key, g => g.Where(ofClass.ContainsKey).Select(k => ofClass[k]).ToList());
            // Another line stands in the place of this one, in a class that lacks it.
            bool isTitleOfTwo(string line)
            {
                var own = (classesOf.TryGetValue(line, out var list) ? list : []).ToHashSet();
                return places.Any(p => p.Any(k => rows[k].line == line) && p.Any(k => rows[k].line != line && !own.Contains(ofClass.GetValueOrDefault(k, 0))));
            }
            foreach (var (line, own) in classesOf)
            {
                if (Has(line, "^[A-Z]$|" + StatusLine + "|" + CampusName + "|" + NotYetKnown + "|" + TimelessWords + "|" + ModeLine + """|(?i)^\W*main\W*$|\boffice hours\b""")) continue;
                var isPerson = Has(line, PersonLine) && !Has(line, OtherWords + """|(?i)\b(?:grad(?:e|ed|ing)|letter|standard|basis|session)\b""");
                if (!(Has(line, AsideLine + """|^\W*\S+@\S+\W*$""") || !isPerson && own.Any(k => !codes[k].Overlaps(codes[own[0]])) && !isTitleOfTwo(line))) continue;
                foreach (var i in ofClass.Keys) if (rows[i].line == line) rows[i].part = Part.note;
            }
        }
        // Nor are "Graded", "Enrolled" and "Class Nbr 11278" under a time and over the code of its class, where the times come first.
        if (rows.FirstOrDefault(r => r.part is Part.course or Part.time or Part.stranger)?.part == Part.time)
        {
            for (var i = 0; i < rows.Count; i++)
                if ((rows[i].part == Part.place && Has(rows[i].line, WholeTerm) || rows[i].part == Part.other && Has(rows[i].line, AsideLine + "|" + StatusLine + "|" + CampusName + "|" + ModeLine) || rows[i].part == Part.kind && Has(rows[i].line, """(?i)^\W*class (?:nbr|no|num(?:ber)?)\b\W*\d+\W*$"""))
                    && rows.Take(i).LastOrDefault(r => r.part is Part.course or Part.time or Part.stranger)?.part == Part.time
                    && rows.Skip(i).FirstOrDefault(r => r.part is Part.course or Part.time or Part.stranger or Part.days)?.part == Part.course) rows[i].part = Part.note;
        }
        // "WLD 102" under a time is no room of it but the next class where "Graduate" is right under that code and "Undergraduate" under the first one.
        if (rows.FindIndex(r => r.part == Part.course) is var top && top >= 0)
        {
            static bool isMark(Row row) => row.part is Part.course or Part.time or Part.stranger;
            IEnumerable<Row> own(int i) => rows.Skip(i + 1).TakeWhile(r => !isMark(r));
            HashSet<int> kinds(int i) => own(i).Select(r => AsideKind(r.line)).Where(k => k != null).Select(k => k!.Value).ToHashSet();
            bool isUnderTime(int i) => rows.Take(i).LastOrDefault(isMark)?.part == Part.time;
            Part? next(int i) => rows.Skip(i + 1).FirstOrDefault(isMark)?.part;
            var first = kinds(top);
            // "ARTS 402", "Traditional", "HUM 303" and a time, where the word is under the first code too, and no room: the room of that class.
            bool hasRoom(int i)
            {
                if (!(next(top) == Part.time && kinds(i).Overlaps(first))) return false;
                var room = rows.FindIndex(i + 1, isMark);
                if (!(room >= 0 && room + 1 < rows.Count)) return false;
                return rows[room].bare && !rows[room - 1].last && AsideKind(rows[room - 1].line) != null && rows[room + 1].part is Part.time or Part.days;
            }
            // "LIB 153" under the last time of a class: the word can be over each time, and "TECH 332" over it the room of the time above.
            var roomsUnder = Enumerable.Range(0, rows.Count).Where(k => k > top && rows[k].bare && isUnderTime(k) && (next(top) == Part.time ? next(k) != Part.time : next(k) == null) && !kinds(k).Overlaps(first)).ToList();
            var areRoomsUnder = roomsUnder.Count > 0;
            // The room of the first class is "Room 142" or "Olin Hall", so "KIN 108" is no room.
            var isRoomInWords = next(top) == Part.time && own(top).Any(r => r.part == Part.place && !isTeacher(r) && Has(r.line, WhereWords) && !Has(r.line, TimelessWords + "|" + CampusName + "|" + AsideLine));
            // "Music 207" is a room where the first class is "MUS 101".
            bool isInWords(int i) => Has(rows[i].line, """^(?:[A-Z][a-z]{2,} )+[A-Z]?\d{1,4}[A-Z]?$""") && Has(rows[top].line, """^\W*[A-Z]{2,}""");
            // "GYM 275" is right under a time, and nothing is between "SCI 383" and the time over it: that can be a room too.
            var isAnyUnder = Enumerable.Range(0, rows.Count).Any(k => k > 1 && rows[k].part == Part.place && Has(rows[k].line, """^\W*[A-Z]{2,5}[ -]?\d{2,4}\b""") && (rows[k - 1].part == Part.time || rows[k - 1].part == Part.days && rows[k - 2].part == Part.time));
            bool isRightUnderTime(int i) => !rows.Take(i).Reverse().TakeWhile(r => !isMark(r)).Any(r => r.part == Part.place);
            // Where a code stands over the time of the first class ("OLIN 307"), only a word right under the later code counts.
            bool isOverTime(int i) => next(top) == Part.time && next(i) == Part.time && !(isAnyUnder && isRightUnderTime(i)) || AsideKind(rows[i + 1].line) is { } k && first.Contains(k);
            // "NUR 109", "Graduate" and "LEC 002" have the same lines over their time as "MKTM 414", "Graduate" and "LEC 001": a class, also where the rooms are
            // under the times, but "SCI 205" is no class where "SCI 206" is such a room. "Motor Learning" could be who teaches there, so it says nothing.
            List<string> shape(int i) => own(i).Where(r => r.part != Part.days).Select(row =>
            {
                if (AsideKind(row.line) is { } kind) return kind.ToString(CultureInfo.InvariantCulture);
                return Has(row.line, CampusName) ? "campus" : row.part == Part.other && Has(row.line, PersonLine) && !Has(row.line, SubjectNames) ? "name" : row.part.ToString();
            }).ToList();
            string letters(int i) => string.Concat((rows[i].course?.Code ?? "").TakeWhile(char.IsLetter));
            var isTopAlone = areRoomsUnder && next(top) == Part.time && rows[top].course?.Range.Length == rows[top].line.Length;
            var ofTop = isTopAlone ? shape(top) : [];
            var buildings = roomsUnder.Select(letters).ToHashSet();
            bool isLikeTop(int i) => ofTop.Count > 0 && !ofTop.Contains("name") && next(i) == Part.time && !buildings.Contains(letters(i)) && shape(i).SequenceEqual(ofTop);
            for (var i = 0; i < rows.Count - 1; i++)
            {
                if (!(i > top && rows[i].bare && !rows[i].last && isUnderTime(i) && isOverTime(i) && !isInWords(i) && (!areRoomsUnder || isLikeTop(i)))) continue;
                if (!areRoomsUnder && hasRoom(i) && rows.FindIndex(i + 1, isMark) is var room && room >= 0) { rows[room].part = Part.place; rows[room].bare = false; }
                if (kinds(i).Overlaps(first) || isRoomInWords && kinds(i).Count > 0) rows[i].bare = false;
            }
        }
        // "KIN 216", "Motor Learning", "Online" and "Section 001" over "NUR 310", "Nursing Ethics" and its time: the first class has no time, and says nothing of where
        // the rooms of the others are.
        while (true)
        {
            static bool isStop(Row r) => r.part is Part.course or Part.stranger or Part.time or Part.days;
            var own = rows.FindIndex(isStop);
            if (!(own >= 0 && rows[own].part == Part.course && rows[own].course != null)) break;
            var next = rows.FindIndex(own + 1, isStop);
            if (!(next >= 0 && rows[next].part == Part.course && rows[next].course != null)) break;
            if (!(d2Rows(own, next).Any(r => r.line == "Online" || Has(r.line, NoTime)) && hasOwnWords(own) && hasOwnWords(next))) break;
            rows.RemoveRange(own, next - own);
        }
        // "Fall 2026", "3 credits", "3.0", "14620" and "Main Campus" are of the class over them.
        isOfClass = """(?i)^\W*(?:(?:(?:term|semester|session): *)?""" + TermWords + """|full[- ](?:year|term)|(?:\d(?>[\d.]*)(?>\W*))?(?:credits?(?: hours?)?|cr|units?|hours?|hrs?|ects|crn|weeks?)(?>\W*)(?:\d(?>[\d. -]*))?|\d{1,2}(?:\.\d{1,3})?|\d{5,6}|[\w'-]+ campus|campus: *[\w'-]+)\W*$""";
        credited = """(?i)\b(?:credits?|cr|units?|crn|class (?:nbr|number|no))\b|^\W*(?:\d\.\d{1,3}|\d{5,6})\W*$""";
        // "Baker 391" is a room where the classes are "HIST 327" and "MATH 320".
        coded = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.course && rows[i].course != null).ToList();
        inWords = coded.Where(i => rows[i].bare && Has(rows[i].line, """^(?:[A-Z][a-z]{2,} )+[A-Z]?\d{1,4}[A-Z]?$""")).ToList();
        roomLines = coded.Count > 0 && !inWords.Contains(coded[0]) && coded.All(i => inWords.Contains(i) || Has(rows[i].line, """^\W*[A-Z]{2,}""")) ? inWords.Select(i => rows[i].line).ToHashSet() : [];
        if (rows.Count > 3 && isSomebody(rows[0]) && !Has(rows[0].line, SubjectNames) && rows[1].part == Part.course && isTitleOnly(2)
            && Enumerable.Range(0, rows.Count).Skip(3).Any(i => rows[i].part == Part.course && isTitleOnly(i + 1) && !isTitleOnly(i - 1))) rows.RemoveAt(0);
        // Any class without a time gives nothing, and only blurs what stands where for the others: "PSYC 487", "Child Development", "Section 008" between two others that
        // have "SCI 296" or "SCI 260" and a time.
        if (rows.FirstOrDefault(r => r.part is Part.course or Part.time)?.part == Part.course)
        {
            int? next = null;
            foreach (var a in Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.course).Reverse().ToList())
            {
                if ((withoutTime(a, next, false) ?? withoutTime(a, next, true)) is not { } own) { next = a; continue; }
                gone = [];
                if (own.Lower == a)
                    for (var i = own.Lower + 1; i < own.Upper; i++)
                        if (sense(i, false) is { } said) gone.Add($"{i - a} {(said == "name" ? "title" : said)}");
                if (own.Lower < a) isTitleOverGone = true;
                if (own.Lower > 0 && rows[own.Upper - 1].last) rows[own.Lower - 1].last = true;
                rows.RemoveRange(own.Lower, own.Upper - own.Lower);
                if (next != null) next = a;
            }
        }
        // "KIN 243" and "MKTM 166" stand under "In-Person" and right over their times, and the list ends with "In-Person": each begins a class there, and none is the room of
        // the time above.
        overTimes = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.course && rows.Skip(i + 1).FirstOrDefault(r => r.part is Part.course or Part.stranger or Part.time)?.part == Part.time).ToList();
        if (overTimes.Count > 2 && overTimes[0] == rows.FindIndex(r => r.part is Part.course or Part.stranger or Part.time) && sense(rows.Count - 1, true) is { } end && end is not ("title" or "name"))
        {
            List<string> over(int i) => Enumerable.Range(i + 1, rows.Skip(i + 1).TakeWhile(r => r.part != Part.time).Count()).Select(k => sense(k, true)).OfType<string>().ToList();
            string letters(int i) => string.Concat((rows[i].course?.Code ?? "").TakeWhile(char.IsLetter));
            var others = overTimes.Skip(1).ToList();
            if (others.All(k => sense(k - 1, true) == end && over(k).SequenceEqual(over(overTimes[0]))) && others.Select(letters).Distinct().Count() > 1 && overTimes.Select(k => rows[k].course?.Range.Length == rows[k].line.Length).Distinct().Count() == 1)
                foreach (var i in others) rows[i].bare = false;
        }
        // "Art 002" beside "Psychology 001", which a word list has, is a class as well. So are "Art (002)", "Art Section 002" and "Art - Lecture" beside one that
        // is written like them.
        if (rows.All(r => r.part != Part.course || r.course == null || r.bare)
            && rows.Where(r => r.part == Part.course && r.course == null).Select(ending).OfType<string>().ToHashSet() is { Count: > 0 } endings)
        {
            var alike = Enumerable.Range(0, rows.Count).Where(i =>
                rows[i].part is Part.place or Part.other or Part.kind && !(i > 0 && rows[i - 1].bare) && !Has(rows[i].line, WhereWords) && ending(rows[i]) is { } e && endings.Contains(e)
                    && Has(Replace(MeetingWords, rows[i].line), "[A-Za-z]{3}")).ToList();
            // "Olin 012" under a time, with the next class or nothing after it, is a room.
            if (!alike.Any(k => k > 0 && rows[k - 1].part == Part.time && (k + 1 == rows.Count || rows[k + 1].part == Part.course)))
                foreach (var i in alike) { rows[i].part = Part.stranger; likeNamed.Add(i); }
        }
        // So is "101" or "A" under a code, where "001" or "B01" stands beside any, and "101" over a code where "001" stands over one.
        // "14-312" is a room where each one stands under a time and over the next class. "15-112" is a class that has its time under it.
        dashed = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.stranger && Has(rows[i].line, """^\d\d-\d{3}[A-Z]?$""")).ToList();
        if (rows.FindIndex(r => r.part is Part.course or Part.time) is var head && head >= 0 && rows[head].course != null && !rows.Skip(head + 1).TakeWhile(r => r.part != Part.time).Any(r => r.course != null)
            && dashed.All(i => rows.Take(i).LastOrDefault(r => r.part is not (Part.days or Part.kind) && !isSomebody(r))?.part == Part.time
                && rows.Skip(i + 1).FirstOrDefault(r => r.part is Part.course or Part.stranger or Part.time or Part.days)?.part is null or Part.course))
            foreach (var i in dashed) rows[i].part = Part.place;
        // "W01" under a time is a section and no room, where "001" stands under the time of another class, or "W02" with another one.
        lettered = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.place && Has(rows[i].line, """^[A-Z]0\d$""")).ToList();
        names = lettered.Select(i => rows[i].line).ToHashSet();
        areNumberedUnder = Enumerable.Range(0, rows.Count).Skip(1).Any(i => rows[i].isNumber && rows[i - 1].part == Part.time);
        foreach (var i in lettered)
            if (areNumberedUnder && rows[Math.Max(0, i - 1)].part == Part.time || !areLettersOver && names.Count > 1 && names.Count == lettered.Count && names.Select(n => n[0]).Distinct().Count() == 1) rows[i].part = Part.note;
        sections = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.kind && Has(rows[i].line, """^(?:Section 0\d{1,2}|[A-Z]0\d)$""")).ToList();
        areSectionsOver = sections.Any(i => isOverCode(i) && !isUnderCode(i));
        for (var i = 0; i < rows.Count; i++)
        {
            if (!(sections.Count > 0 && (rows[i].part == Part.place && Has(rows[i].line, """^\d{2,3}$""") && (isUnderCode(i) || areSectionsOver && isOverCode(i) && !rows[i].last)
                || rows[i].part == Part.other && Has(rows[i].line, "^[A-Z]$") && isUnderCode(i) && i + 1 < rows.Count && rows[i + 1].part == Part.kind))) continue;
            rows[i].part = Part.kind;
            rows[i].line = "Section " + rows[i].line;
        }
        // "Lab 02" right under a time is a room, where "LT 2" stands there under another one and "Lecture" under none.
        rightUnder = Enumerable.Range(0, rows.Count).Skip(1).Where(i => rows[i - 1].part == Part.time).ToList();
        labRoom = """^(?i:lab|laboratory) \d{1,3}[A-Z]?$""";
        if (rightUnder.Any(i => rows[i].part == Part.place && Has(rows[i].line, """^(?:[A-Z]{1,4} ?\d{1,4}|\d{1,2}-\d{3})[A-Z]?$"""))
            && !rightUnder.Any(i => rows[i].part == Part.kind && !Has(rows[i].line, labRoom + """|^Section \d""")))
        {
            foreach (var i in rightUnder) if (rows[i].part == Part.kind && Has(rows[i].line, labRoom)) rows[i].part = Part.place;
        }
        // "Studio 4" right under or over a time is a room too, and so is "Lab 4" where the class has "Section 002" over it, but the words read like a kind of class.
        for (var i = 0; i < rows.Count; i++)
        {
            if (!(rows[i].part == Part.kind && Has(rows[i].line, """^(?i:studio|lab) (?:\d|[A-Z])$"""))) continue;
            var at = d2LastIndex(i, r => r.part is not (Part.other or Part.note or Part.dates) && !isTeacher(r));
            int? time = at < 0 ? null : rows[at].part == Part.time ? at : at > 0 && rows[at].part == Part.days && rows[at - 1].part == Part.time ? at - 1 : null;
            var isNumbered = new[] { rows.Take(time ?? i).LastOrDefault(r => r.part is not (Part.other or Part.note or Part.dates) && !isTeacher(r) && !Has(r.line, """(?i)^\W*(?:credits?\W*)?\d[\d.]*\W*(?:credits?(?: hours?)?|cr|units?|hours?)?\W*$""") && !Has(r.line, CampusName)), i + 1 < rows.Count ? rows[i + 1] : null }
                .Any(r => r != null && Has(r.line, """^(?i:(?:section|sect?\.?|lec(?:ture)?) \d{1,3}|lec(?:ture)?)$"""));
            if (time != null ? !rightUnder.Any(k => Has(rows[k].line, """(?i)^\W*lec""")) && (isNumbered || Has(rows[i].line, "^(?i:studio)"))
                : isNumbered && rows.Skip(i + 1).FirstOrDefault(r => r.part is not (Part.other or Part.note or Part.dates) && !isTeacher(r)) is { part: Part.time or Part.days }) rows[i].part = Part.note;
        }
        // "Scheduled Meeting Times" stands over the times of a class in Banner, and between its name and that are "CRN:", "14620", "Campus:", "Main" and the like.
        for (var i = 0; i < rows.Count; i++)
        {
            if (!(isBanner && Has(rows[i].line, """(?i)^\W*scheduled meeting times\W*$"""))) continue;
            var own = d2LastIndex(i, r => r.part is Part.course or Part.stranger or Part.time);
            if (!(own >= 0 && rows[own].part != Part.time)) continue;
            for (var at = own + 1; at <= i; at++) rows[at].part = Part.note;
        }
        // "Days" between "9:00 AM - 9:50 AM" and "MWF", in each class of a list with such lines
        columnNames = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.kind && Has(rows[i].line, ColumnName)).GroupBy(i => rows[i].line).ToDictionary(g => g.Key, g => g.ToList());
        // So are "Time", "Days", "Where" and "Instructors", each on a line of its own under the other. "Where" is no room there.
        headings = Enumerable.Range(0, rows.Count).Where(i => rows[i].time == null && rows[i].course == null && Has(rows[i].line, ColumnName)).ToList();
        foreach (var i in headings) if (rows[i].part == Part.place && (headings.Contains(i - 1) || headings.Contains(i + 1))) rows[i].part = Part.note;
        foreach (var i in columnNames.Values.Where(v => v.Count > 1).SelectMany(v => v)) rows[i].part = Part.note;
        // "SCI238" and "HUM114" are rooms where the classes are written "BIO 101" and "ENG 101", or "BIO101 Cells": each stands right under a time or a class.
        whole = Enumerable.Range(0, rows.Count).Where(isWhole).ToList();
        glued = Enumerable.Range(0, rows.Count).Where(i => (isWhole(i) || isLong(i)) && rows[i].course is { } c && !subject(c)).ToList();
        // Right under a time that comes before every class it is the class, unless the title is with the next code.
        past = d2LastIndex(rows.Count, r => r.part is not (Part.other or Part.note)) is var p && p >= 0 ? p + 1 : 1;
        timeLeads = rows.FirstOrDefault(r => r.part is Part.course or Part.time)?.part == Part.time;
        // "Online" is under one time, such a code or a room under each other, and only one day follows a code: they are rooms, and a class has two times.
        unders = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.time)
            .Select(i => rows.FindIndex(i + 1, r => r.part is not (Part.time or Part.days or Part.kind or Part.dates)) is var n && n >= 0 ? (int?)n : null).ToList();
        areAllRoomed = unders.All(i => isRoomName(i) || i is { } k && glued.Contains(k)) && unders.Any(i => isRoomName(i) && !Has(rows[i!.Value].line, """\d"""))
            && glued.All(i => rows.Skip(i + 1).TakeWhile(r => r.part is Part.time or Part.days or Part.kind or Part.dates).Sum(r => r.days) < 2);
        // "MATH151" alone on its line over its days is a class, so "KIN216" is one too, unless they are such rooms, the list ends with one, or an empty line is
        // over the others only.
        areClasses = !glued.Any(i => below(i) >= past || i > 0 && !rows[i - 1].last && rows.SkipLast(1).Any(r => r.last))
            && whole.Any(i => !glued.Contains(i) && i + 1 < rows.Count && rows[i + 1].part is Part.days or Part.time)
            && !areAllRoomed;
        // No class that this knows is written like that, nor is the first of all, and some code can only be a room, under a time and over a class: then "ENG 101",
        // "MWF 9:00", "HUM114", "TR 11:00" has the room of the first time.
        isSecondRoom = !timeLeads && whole.Count == glued.Count && rows.FindIndex(r => r.part == Part.course) is var lead1 && lead1 >= 0 && isUnlike(lead1)
            && Enumerable.Range(0, rows.Count).Skip(1).Any(i => rows[i - 1].part == Part.time && (rows[i].bare || glued.Contains(i)) && (i + 1 == rows.Count || rows[i + 1].part == Part.course));
        // Each time has two codes over it, and the second is the one in one piece: the room, whatever stands between it and the time. Some classes can have none.
        bool computePairs()
        {
            var pairs = 0;
            List<int> codes = [];
            for (var i = 0; i < rows.Count; i++)
            {
                if (!(rows[i].part == Part.course || rows[i].part == Part.time && codes.Count > 0)) continue;
                if (rows[i].part == Part.course) { codes.Add(i); continue; }
                if (!(!glued.Contains(codes[0]) && (codes.Count == 1 || codes.Count == 2 && glued.Contains(codes[1])))) return false;
                pairs += codes.Count - 1;
                codes = [];
            }
            return !timeLeads && codes.Count == 0 && pairs > 1;
        }
        arePairs = computePairs();
        return null;
    }
}

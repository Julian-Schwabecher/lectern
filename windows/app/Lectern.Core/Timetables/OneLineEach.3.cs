// oneLineEach of app/schedule.swift, third part: what stands over what, and the rooms under the times.
using static Lectern.Core.TimetableText;

namespace Lectern.Core;

internal sealed partial class OneLineEach
{
    bool areCreditsNamed, isCampusOverAll, isGrid, inPairs, found, met, kindUnder, areNumbersOver, kindsOver, areLetters, isByDate, isWeek, daysUnder, areLecturesUnder;
    int last, headAt, lastHead = -1;
    List<int> clocks = null!, whens = null!;
    HashSet<int> steps = null!, ownNames = [], roomsUnderNames = [];
    List<string> @out = [];
    Row? head;
    List<Row> before = [], meeting = [];
    /// <summary>The days over this class are its days, and this is what their line calls it ("Lab: Monday").</summary>
    string? carried;
    string kindOver = "";
    const string labNumber = """(?i)^\W*lab\W*\d+\W*$""";
    HashSet<string> labRooms = null!;
    (bool Kind, HashSet<int?> Lines)? underFirst;
    List<int> roomsUnderEach = null!, campusesOver = null!;
    bool areCampusesUnderRooms, areLectures, areSectioned, areRoomsOverSections, areCampusesOver, isFirstRoomed, areNamesUnder, isEachUnknown, isOnlyClass, isCodeOverFirst, areTopTitled,
        areModesOver, roomsOver, areModesUnder, haveModes, roomsUnder, areRightUnder;
    int? untimed, firstOfAll;

    /// <summary>Every row, or those from one on.</summary>
    IEnumerable<int> d3From(int a) => Enumerable.Range(a, Math.Max(0, rows.Count - a));
    /// <summary>The last row before <paramref name="end"/> that fits, or -1.</summary>
    int d3Last(int end, Predicate<Row> fits) => end > 0 ? rows.FindLastIndex(end - 1, fits) : -1;
    Row? d3LastRow(int end, Predicate<Row> fits) => d3Last(end, fits) is var at and >= 0 ? rows[at] : null;
    /// <summary>The rows from a up to, not with, b.</summary>
    IEnumerable<Row> d3Rows(int a, int b) => rows.Skip(a).Take(b - a);

    /// <summary>Only a start or an end: "9:00 AM".</summary>
    bool isClock(Row row) => row.part == Part.time && row.days == 0 && EndTime(row.line) == null;
    /// <summary>How many classes with a title, or times, have a room right under them.</summary>
    int roomsUnderPart(Part part) => d3From(1).Count(i => rows[i - 1].part == part && !rows[i - 1].bare && isPlace(i) && !Has(rows[i].line, isOfClass));
    // "Hall 1130", "MATH 1300 Calculus I", "MWF 9:00": each class has its room over it, and none under its time. "Main Campus" over the first is no room
    // where the others have a number.
    bool isNumbered(int i) => i > 0 && Has(rows[i - 1].line, """\d""");

    /// <summary>A time is next, and there is a class for each. Rooms like "Olin 1819" don't count.</summary>
    bool areTimesFirst(int i)
    {
        var marks = rows.Skip(i + 1).Where(r => r.part == Part.course || r.part == Part.time).ToList();
        return marks.FirstOrDefault()?.part == Part.time && new[] { marks, marks.Where(r => !r.bare).ToList() }.Any(m => m.Count(r => r.part == Part.time) * 2 == m.Count);
    }

    /// <summary>"BSCS 21" over classes that all have a title, and "CS 2028", with the year it ends, are what someone studies. A class looks the same where the last
    /// one of the list has no time, so this is only for a list with a heading for each day: some day has two classes, or three days follow each other.</summary>
    bool isProgramme(int i)
    {
        if (rows[i].course is not { } course || course.Range.Length != rows[i].line.Length || rows.Skip(last).Any(r => Has(r.line, TimelessWords))) return false;
        var marks = rows.Skip(i + 1).Where(r => r.part is Part.course or Part.time or Part.days).ToList();
        var headings = marks.Where(r => r.part == Part.days).Select(r => WeekdaySpans(r.line).SelectMany(s => s.Days).ToList()).ToList();
        if (!(marks.FirstOrDefault()?.part == Part.days && (marks.Zip(marks.Skip(1)).Any(p => p.First.part == Part.course && p.Second.part == Part.time && p.Second.days == 0)
                || headings.Count > 2 && headings.All(h => h.Count == 1) && headings.Zip(headings.Skip(1)).All(p => p.First[0] < p.Second[0])))) return false;
        var year = start.Year;
        var others = rows.Skip(i + 1).Where(r => r.part == Part.course && !r.bare).ToList();
        if (FirstMatch("""\d{4}$""", course.Code) is { } m && int.TryParse(m[0], System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out var ends)
            && ends >= year && ends <= year + 6) return true;
        return !subject(course) && others.Count > 1 && others.All(row => row.course is { } c && Has(row.line[c.Range.End..], "[A-Za-z]{3}"));
    }

    /// <summary>"BSIT 201 class schedule" over times that have their classes under them, and "BSIT 201 Section A, College of Computing" where no other class has a
    /// section or the classes have their rooms under them. "KIN 216 Group Fitness" and "JPN 201 Second-Year Japanese" are classes.</summary>
    bool isHeading(int i)
    {
        HashSet<string> words(string line) => [.. Matches(ListWords, line).Select(w => w.ToLowerInvariant())];
        if (rows[i].course is not { } course || subject(course)) return false;
        var own = words(rows[i].line);
        if (own.Count == 0 || !(i + 1 < rows.Count) || isPlace(i + 1)) return false;
        if (own.Overlaps(["schedule", "timetable", "classes", "courses"]) || roomsUnderPart(Part.course) > Math.Max(1, roomsUnderPart(Part.time))) return true;
        var rest = rows[i].line[..course.Range.At] + " " + rows[i].line[course.Range.End..];
        return (Has(rest, """^\W*(?:""" + PartName + """)\W*(?:$|(?<=[,(|–-] ?))""")
                || !Has(Replace("""(?i)\b(?:first|second|third|fourth|fifth|\d+(?:st|nd|rd|th)|code|name)\b""", Replace(ListWords, rest)), "[A-Za-z]{3}"))
            && !rows.Skip(i + 1).Any(r => r.part == Part.course && words(r.line).Overlaps(own));
    }

    // "Online" stands under this class, before the next.
    /// <summary>"KIN 216" over "Group Fitness" and "TBA" is a class without a time. Under "SCI 205" a "TBA" alone only says that nobody knows yet who teaches there.</summary>
    bool isUntimed(int i) => isOnline(i) && !rows.Skip(i + 1).TakeWhile(r => r.part is not (Part.time or Part.days or Part.course or Part.stranger)).All(r => Has(r.line, NotYetKnown) || isTeacher(r));
    bool isOnline(int i) => rows.Skip(i + 1).TakeWhile(r => r.part != Part.course && r.part != Part.time).Any(r => Has(r.line, TimelessWords));
    /// <summary>"TECH 210" alone under a time that has no room is that room, and not a class without a time.</summary>
    bool isItsRoom(int i)
    {
        if (first != Part.course || d3LastRow(i, r => r.part != Part.kind) is not { } time || time.part != Part.time || time.course != null || rows[i].course is not { } own
            || !(rows[i].bare || !Has(rows[i].line[..own.Range.At] + rows[i].line[own.Range.End..], """\w"""))) return false;
        return rows.Skip(i + 1).FirstOrDefault(r => r.part == Part.course || r.part == Part.time)?.part != Part.time;
    }

    bool isOfNext(int i) => areNumbersOver && rows[i].part == Part.kind && !rows[i].last && i + 1 < rows.Count && rows[i + 1].part == Part.course && !rows[i + 1].bare;
    bool isDay(int i) => ExplicitDate(rows[i].line, start) != null;
    bool hasDate(Row row) => row.part == Part.days && ExplicitDate(row.line, start) != null;

    /// <summary>Where each day of these lines comes in its week, or nothing if one is for several days.</summary>
    List<int> order(List<Row> rows)
    {
        var days = rows.Select(r => WeekdaySpans(r.line).SelectMany(s => s.Days).ToList()).ToList();
        if (!days.All(d => d.Count == 1)) return [];
        foreach (var shift in new[] { 5, 6 })
        {
            var at = days.Select(d => (d[0] + shift) % 7).ToList();
            if (at.Zip(at.Skip(1)).All(p => p.First < p.Second)) return at;
        }
        return [];
    }

    void end()
    {
        if (head is { } h && meeting.Count > 0 && (carried != null || meeting.Prepend(h).Any(r => r.days > 0)))
        {
            // A number that begins a line is not the room number of a building that ends the line before it.
            // Behind "Calculus" alone, "SCI205" would be the class.
            if (first == Part.time && meeting.FindIndex(r => r.part == Part.course) is var mine and >= 0 && mine + 1 < meeting.Count && (meeting[mine + 1].bare || meeting[mine + 1].course != null)
                && meeting.FindIndex(r => isNumberedSection(r) || r.part == Part.kind && Has(r.line, """\d{4}""")) is var at && at > mine + 1)
            {
                var moved = meeting[at];     // behind the room it would make a class of that one
                meeting.RemoveAt(at);
                meeting.Insert(mine + 1, moved);
            }
            // The same goes for "Lecture" or "001" under a room.
            if (first == Part.course && h.course != null)
            {
                var under = Enumerable.Range(1, meeting.Count - 1).Where(i => meeting[i].part == Part.kind
                    && (meeting[i - 1].bare || meeting[i - 1].part == Part.place && Has(meeting[i - 1].line, """^[A-Za-z]+\d+[A-Za-z]?$"""))).Cast<int?>().FirstOrDefault();
                if (under is { } u)
                {
                    var moved = meeting[u];
                    meeting.RemoveAt(u);
                    meeting.Insert(0, moved);
                }
            }
            List<Row> all = [ownNames.Contains(headAt) ? rows[headAt - 1] : h, .. meeting];
            var name = all.FindIndex(r => r.part == Part.course && r.course == null) is var n and >= 0 ? n : all.Count;
            // So it would behind "WLD 3113", which reads like a room itself.
            var isLikeRoom = h.course is { } hc && hc.Loose && !subject(hc) && Has(h.line, """^[A-Za-z]+ \d{4}""");
            var own = all.Select((row, i) => (row, i))
                .Where(p => !(isLikeRoom && p.i > 0 && p.row.time == null && p.row.part != Part.kind && Has(p.row.line, """^[A-Za-z]{1,12}\d{1,4}[A-Za-z]?$""")))
                .Where(p => p.i <= name || p.row.time != null || !Has(p.row.line, """^[A-Za-z]{1,12}\d{1,4}[A-Za-z]?$""") && !(Has(p.row.line, isOfClass) && !Has(p.row.line, CampusName))
                    && !Has(p.row.line, SeatsLine) || p.row.part == Part.kind && MeetingKind(p.row.line) is "skip" or "tutorial")
                .Select(p => p.row).ToList();
            // "Lab 02" is the room of a class, unless it has another room, or "Lecture" or "LEC 001" is under a time as well. Under the second time of a class it
            // says what is on then, where the only time of another one has no such line.
            var isLab = own.Any(r => r.part == Part.kind && Has(r.line, labNumber))
                && (own.Any(r => r.part != Part.course && r.time == null && (r.bare || r.part == Part.place) && Has(r.line, """^[^:$]*[A-Za-z][^:$]*\d[^:$]*$|""" + PlaceName) && !Has(r.line, isOfClass))
                    || headAt == lastHead && !own.Any(r => labRooms.Contains(r.line)) || areLecturesUnder && !own.Any(r => MeetingKind(r.line) == "lecture"));
            lastHead = headAt;
            var lines = own.Select(row => row.time == null && row.line.Length > 0 && char.IsNumber(row.line[0]) ? "| " + row.line : isLab && row.part == Part.kind && Has(row.line, labNumber) ? "Lab" : row.line);
            @out.Add(string.Join("\t", new[] { carried ?? "", kindOver }.Concat(lines)));
            found = true;
        }
        meeting = [];
    }

    /// <summary>"SCI 205" or "Hall 1130", with no title and nobody who teaches there under it</summary>
    bool isNumberedRoom(int i)
    {
        if (!(rows[i].bare || rows[i].part == Part.place && !isTeacher(rows[i]) && Has(rows[i].line, """\d""") && !Has(rows[i].line, isOfClass))) return false;
        return i + 1 == rows.Count || rows[i].last || rows[i + 1].part != Part.other && !isTeacher(rows[i + 1]);
    }

    /// <summary>"Jane Doe", "T. Smith" and "Garcia, Maria", but "Cell Biology" as well</summary>
    bool isLikePerson(Row row) => Has(row.line, PersonLine);
    bool isSomeone(Row row) => row.part == Part.other || isTeacher(row) || Has(row.line, NotYetKnown);
    /// <summary>The room of a time or the next class stands right under it, or under who teaches it.</summary>
    bool isRoomed(int time)
    {
        if (!(time + 1 < rows.Count) || rows[time].last) return true;
        if (isNumberedRoom(time + 1) || rows[time + 1].part == Part.course && !rows[time + 1].bare) return true;
        if (time + 2 == rows.Count || rows[time + 1].last) return isSomeone(rows[time + 1]);
        return isSomeone(rows[time + 1]) && (rows[time + 2].part == Part.course || isNumberedRoom(time + 2));
    }
    string building(int i) => string.Concat((rows[i].course?.Code ?? "").TakeWhile(char.IsLetter));
    string style(int i) => sign(i) + (Has(rows[i].line, "^[A-Z][a-z]") ? "a" : "A");
    bool isUnderTime(int i) => d3LastRow(i, r => r.part is not (Part.kind or Part.note) && !(daysUnder && r.part == Part.days))?.part == Part.time;
    /// <summary>"SCI 205" right under each time, or under its days or its campus, also under the last one: the first line there</summary>
    int? roomUnder(int time)
    {
        foreach (var i in d3From(time + 1))
        {
            if (rows[i].part is Part.time or Part.days || Has(rows[i].line, CampusName)) continue;
            return (rows[i].bare || rows[i].part == Part.place && !isTeacher(rows[i]) && !Has(rows[i].line, isOfClass)) && Has(rows[i].line, """[A-Za-z].*\d""") ? i : null;
        }
        return null;
    }

    bool isOver(int i, Part[] parts)
    {
        if (rows[i].last) return false;
        var next = rows.FindIndex(i + 1, r => !isTeacher(r) && r.part != Part.note);
        if (next < 0 || !parts.Contains(rows[next].part)) return false;
        // The dates, the campus or "LEC 101" under "SCI 205" are those of the time over it, unless another time follows. Under "GEO 102" they are its own, where
        // the first class has such a line under its code.
        if ((rows[next].part == Part.dates || (rows[next].part == Part.kind || Has(rows[next].line, isOfClass)) && !isUnderFirst(rows[next]))
            && rows.Skip(next + 1).FirstOrDefault(r => r.part is not (Part.dates or Part.note or Part.other) && !isTeacher(r))?.part is null or Part.course) return false;
        // "Tuesday" over the next class is not the day of this one.
        return rows[next].part != Part.days || rows.Skip(next + 1).FirstOrDefault(r => r.part is not (Part.days or Part.kind or Part.note))?.part != Part.course;
    }

    /// <summary>Or "Composition", "In Person" and a time are under it: a class with its title.</summary>
    bool ownsNext(int i) =>
        isOver(i, [Part.time, Part.days, Part.kind, Part.place, Part.dates]) || i + 3 < rows.Count && !rows[i].last && rows[i + 1].part == Part.other && !isTeacher(rows[i + 1])
            && (!isLikePerson(rows[i + 1]) || Has(rows[i + 1].line, SubjectNames)) && Has(rows[i + 2].line, OnlineLine + "|" + ModeLine) && rows[i + 3].part is Part.time or Part.days;

    /// <summary>"Section 001", "A", and "LEC 001" where a class has it right under its code</summary>
    bool isNumberedSection(Row row) =>
        row.part == Part.other ? Has(row.line, "^[A-Z]$") : row.part == Part.kind && Has(row.line, """(?i)^\W*(?:(?:section|sect?|group""" + (areLectures ? "|lec(?:ture)?" : "") + """)\W*\d+|[a-z]0\d)\W*$""");

    /// <summary>"HLTH 223" over "LEC 002", or over "Lecture" and "Public Health", is a class where the first one has such lines under it.</summary>
    List<Row> linesOf(int i) => [.. linesUnder(i).TakeWhile(r => r.part != Part.place || Has(r.line, isOfClass))];
    bool hasNumberUnder(int i) => rows[i].part == Part.course && linesOf(i).Any(r => r.part == Part.kind && Has(r.line, """\d"""));
    bool hasTitleUnder(int i) => rows[i].part == Part.course && linesOf(i).Any(r => r.part == Part.kind) && linesOf(i).Any(r => r.part == Part.other && !isTeacher(r));
    bool isLikeTop(int i, Func<int, bool> holds) => holds(top) && holds(i);
    /// <summary>The code of a class, or "Lecture" or "Lab", stands over this room, with nothing but a title or who teaches between them.</summary>
    bool isUnderHead(int i) =>
        d3LastRow(i, r => r.part is not (Part.other or Part.dates or Part.note) && !isTeacher(r) && !Has(r.line, isOfClass)) is { } r && (r.part == Part.course || r.part == Part.kind && !isNumberedSection(r));

    /// <summary>"SCI 205" between "MUS 120 Music Theory" and its "Section 002" is a room where the first class has "Online" or such a room over its section.</summary>
    bool isOverItsSection(int i)
    {
        if (areRoomsOverSections) return true;
        // Under the only class, or without a title where each class has one, "SCI 205" is the room of the class over it. The head of the next page is no title.
        var at = d3Last(i, r => r.part is not (Part.other or Part.kind or Part.dates or Part.note) && !isTeacher(r));
        int? above = at >= 0 && rows[at].part == Part.course ? at : null;
        var codes = d3From(0).Where(k => rows[k].part == Part.course).ToList();
        bool hasTitle(int i) => titleUnder(i) is { } t && !Has(t.line, NotYetKnown + "|" + StatusLine) && !linesUnder(i).TakeWhile(r => r.part != Part.other).Any(r => Has(r.line, """(?i)^\W*page \d"""));
        // The titles don't stand over the codes: over the first one is nothing, "Fall 2026 Class Schedule", or a line as over no other, "Example University".
        var others = codes.Where(k => k != top && (!rows[k].bare || hasTitle(k) && hasTimeNext(k))).ToList();
        var areTitlesUnder = !(titleOver(top) is { } over) || Has(over.line, ListWords) || others.Count > 0 && others.All(k => titleOver(k) == null);
        if (above == top && codes.Count == 2 && !d3Rows(top, i).Any(isNumberedSection) && (areTitlesUnder || titleOver(i) == null || rows.Count(r => r.part == Part.time) == 1)) return true;
        if (above is { } a && areTitlesUnder && hasTitle(a) && !hasTitle(i) && codes.All(k => rows[k].bare && k != top || hasTitle(k)) && !d3Rows(a, i).Any(isNumberedSection)) return true;
        if (rows.Count(r => r.part == Part.time) == 1 && classOver(i) == top && !d3Rows(top, i).Any(isNumberedSection) && (titleOver(top) == null || titleOver(i) == null)) return true;
        if (rows[top].part != Part.course) return false;
        var own = rows.FindIndex(top + 1, isNumberedSection);
        if (own < 0 || !d3Rows(top + 1, own).All(r => r.part is not (Part.time or Part.days or Part.stranger)) || !isPlace(own - 1) || !(own - 1 > top) || classOver(i) is not { } c) return false;
        return rows[c].course?.Range.Length != rows[c].line.Length && !d3Rows(c, i).Any(r => r.part == Part.kind);
    }

    /// <summary>"ABX 110" over "Science 205" is a class, and so is "KIN 216" over "Section 001". A room has its time right under it, or what kind of class it is and
    /// then its time.</summary>
    bool ownsTime(int i)
    {
        var isName = Has(rows[i].line, "^[A-Z][a-z]") && Has(rows[top].line, "^[A-Z]{2}");
        if (!isOver(i, [Part.time, Part.days, Part.kind, Part.dates])
            || rows[i].bare && !isName && (under(i) is { } next && isNumberedSection(next) && !isOverItsSection(i) || i != top && isLikeTop(i, hasTitleUnder))) return false;
        var own = rows.Skip(i + 1).TakeWhile(r => r.part is Part.kind or Part.dates or Part.note or Part.other || isTeacher(r) || Has(r.line, isOfClass) || Has(r.line, SeatsLine)).ToList();
        if (!isName && own.Any(r => r.part == Part.kind) && own.Any(r => r.part == Part.other && !isTeacher(r) && !Has(r.line, """^(?:[A-Z]\. ?)+[A-Z][\w'’-]+$""")) && own.Any(r => Has(r.line, isOfClass))) return false;
        var after = i + 1 + own.Count;
        return after < rows.Count && rows[after].part is Part.time or Part.days;
    }

    /// <summary>"001" between a time and this</summary>
    bool isUnderSection(int i) => i > 1 && !rows[i - 1].last && rows[i - 2].part == Part.time && Has(rows[i - 1].line, """^Section 0\d{1,2}$""");
    /// <summary>The first class has a room over its time.</summary>
    bool isTopRoomed => d3From(top + 1).TakeWhile(i => rows[i].part is not (Part.time or Part.days)).Any(i => isPlace(i) && Has(rows[i].line, """\d""") && !Has(rows[i].line, isOfClass));
    /// <summary>"EET 500" and "EET 434" under a time each, where the first class is "EET 332": so these letters are not those of a building.</summary>
    bool areLikeTop => d3From(0).Count(i => i != top && rows[i].bare && building(i) == building(top) && isUnderTime(i)) > 1;
    /// <summary>The last time has a room under it.</summary>
    bool isLastRoomed => rows.FindLastIndex(r => r.part == Part.time) is var time and >= 0 && d3From(time + 1).Any(i => isPlace(i) && !Has(rows[i].line, isOfClass));
    /// <summary>The class right over a line, if only its title, its kind or who teaches it stands between them.</summary>
    int? classOver(int i)
    {
        if (!(i > 0) || rows[i - 1].last) return null;
        var above = d3Last(i, r => r.part is not (Part.other or Part.kind or Part.dates or Part.note) && !isTeacher(r) && !Has(r.line, WholeTerm));
        if (above < 0) return null;
        // "Chemistry", "3 credits" or "101", "Olin 210": a class with a title only
        if (rows[above].part == Part.place && classLines(i).Count == 0
            && d3Last(i, r => r.part is not (Part.other or Part.kind or Part.dates or Part.note) && !isTeacher(r) && (classLine(r) == null || Has(r.line, CampusName))) is var name and >= 0
            && (rows[name].part == Part.stranger || rows[name].part == Part.course && rows[name].course == null) && !d3Rows(name, i).Any(r => r.last)) return name;
        if (d3Rows(above, i).Any(r => r.last || Has(r.line, NoTime))) return null;
        return rows[above].part == Part.stranger || rows[above].part == Part.course && (!rows[above].bare || above == top
            || building(above) == building(top) && (isTopRoomed || !isUnderTime(above) || !isLastRoomed && (style(i) != style(above) || areLikeTop)) && (building(i) != building(top) || style(i) != style(top))
            || isLikeTop(above, hasNumberUnder) || isLikeTop(above, hasTitleUnder)) ? above : null;
    }

    /// <summary>"EDUC 383" under "SCI205", where the first class is "MATH 151": it is written like that one, and the code over it isn't.</summary>
    bool isLikeFirst(int i)
    {
        if (!rows[i].bare) return false;
        var own = rows.FindIndex(r => r.part == Part.course && r.course != null);
        if (own < 0 || classOver(i) is not { } above || above == own || rows[above].course == null
            || rows.Skip(own + 1).FirstOrDefault(r => r.part is Part.course or Part.time)?.part != Part.time) return false;
        return sign(i) == sign(own) && sign(above) != sign(own) && sign(above) != "?";
    }

    /// <summary>"Online" is right under one code and "In Person" under the other, each over its time, or "Class Nbr 29960" and "Class Nbr 10503": these are two classes.</summary>
    bool isHeldLike(int first, int i)
    {
        if (rows[first].last || rows[i].last || !(first + 2 < rows.Count) || !(i + 2 < rows.Count)) return false;
        string own = rows[first + 1].line, line = rows[i + 1].line;
        if (new[] { own, line }.All(l => Has(l, ModeLine) || Has(l, partlyOnline))) return new[] { first, i }.All(k => rows[k + 2].part is Part.time or Part.days);
        // "002-LEC (12342)" again under "Olin 210" is of the class above.
        return !rows.Take(i).Any(r => r.line == line) && Has(own, """\b\d{5}\W*$""") && Replace("""\d+""", own, "#") == Replace("""\d+""", line, "#");
    }

    /// <summary>"SCI 205" between a class and its first time.</summary>
    bool isOverFirst(int i) =>
        isPlace(i) && ownsTime(i) && !isLikeFirst(i) && (rows[i].bare || Has(rows[i].line, """\d{3}""") || Has(rows[i].line, WhereWords)) && !Has(rows[i].line, isOfClass)
            && (classOver(i) != null || areCampusesOver && campusesOver.Contains(i - 1) || areRoomsOverSections && isUnderHead(i));

    bool isNoRoom(int i) => areModesOver && Has(rows[i].line, partlyOnline) || rows[i].bare && firstOfAll is { } f && f != i && isHeldLike(f, i);

    /// <summary>"Lecture" stands under the time and again under the code after it, over the next class or at the end: that code is a class without a time.</summary>
    bool hasOwnKind(int i) =>
        i > 1 && i + 1 < rows.Count && !rows[i].last && rows[i - 1].part == Part.kind && rows[i + 1].part == Part.kind && rows[i - 2].part == Part.time
            && Replace("""\d+""", rows[i - 1].line, "#") == Replace("""\d+""", rows[i + 1].line, "#") && after(i) is null or Part.course or Part.stranger;

    bool isRoomUnder(int i) => isPlace(i) && IsRoomLike(rows[i].line) && !(haveModes && Has(rows[i].line, TimelessWords));

    string? Slice3()
    {
        areCreditsNamed = rows.FindIndex(r => r.part == Part.course) is var fc and >= 0 && linesUnder(fc).Any(r => Has(r.line, """(?i)\d\W*(?:credits?|units?)\b"""));
        // "Campus: Main" is over "NUR 172" as well, which this doesn't know yet: it is the campus of each class, and no room.
        isCampusOverAll = titled.All(i => i > 0 && Has(rows[i - 1].line, CampusName))
            && d3From(1).Any(i => rows[i].bare && !titled.Contains(i) && Has(rows[i - 1].line, CampusName));
        if (titled.Count > 1 && !isCampusOverAll && (isNumbered(titled[0]) || !titled.Any(isNumbered)) && rows.LastOrDefault(r => r.part is not (Part.other or Part.note))?.part == Part.time
            && titled.All(i => i > 0 && isPlace(i - 1) && (i == titled[0] ? !rows.Take(i - 1).Any(r => r.part == Part.time) : rows[i - 2].part == Part.time)))
        {
            foreach (var i in titled) (rows[i - 1], rows[i]) = (rows[i], rows[i - 1]);
            top = titled[0] - 1;
            first = Part.course;
        }
        // The last line that is not the room or the days of another, nor stands under the last class as its title or its teacher does.
        last = d3From(0).Cast<int?>().LastOrDefault(k =>
        {
            var i = k!.Value;
            return rows[i].part is not (Part.days or Part.kind or Part.dates or Part.note) && !(isPlace(i) && (Has(rows[i].line, """\d""") || Has(rows[i].line, TimelessWords)))
                && !(rows[i].part == Part.other && d3LastRow(i, r => r.part is not (Part.other or Part.note or Part.kind or Part.place) && !r.bare)?.part == Part.course);
        }) ?? top;
        if (first == Part.time)
        {
            // "World History" over the first time is a class this can't read. Each class has its time under it, where the list ends with a time.
            // "Jane Doe" is none, where the last time has as many codes under it as the others, or a room besides, nor is "Main Campus" or the name of a column.
            var groups = new List<List<bool>>();
            foreach (var r in rows.Skip(top))
            {
                if (r.part == Part.time) groups.Add([]);
                else if (r.part == Part.course) groups[^1].Add(r.bare);
            }
            var codes = groups.Select(g => g.Count).ToList();
            // "MATH 151", then "SCI 205" under a time: so "KIN 216" alone under the last one is a class as well.
            var isClassLast = codes[^1] > 0 && groups.Any(g => g.Count > 0 && !g[0] && g.Contains(true)) && !groups.Any(g => g.Count > 0 && g[0] && g.Contains(false));
            var isRoomed = codes[^1] > 0 && rows.Skip(Math.Max(rows.FindLastIndex(r => r.part == Part.time), 0)).Any(r => r.part == Part.place && IsRoomLike(r.line));
            var isShort = codes[^1] < codes.Max() && !isRoomed && !isClassLast;
            // The days can stand between the two, as over the other times.
            var areDaysOver = isShort && codes.Count > 1 && top > 1 && d3From(top).All(k => rows[k].part != Part.time || rows[k - 1].part == Part.days);
            var name = top - (areDaysOver ? 2 : 1);
            // "3 credits" or "Main Campus", with such a line right under another class
            bool isUnderClasses(int i) => classLine(rows[i]) is { } kind && d3From(i + 1).Any(k => rows[k - 1].part == Part.course && classLine(rows[k]) == kind);
            // "World History", "001" or "In Person", "TR 3:30 PM"
            while (name > 0 && !rows[name - 1].last && (rows[name].part == Part.kind && (Has(rows[name].line, """\d""")
                    || rows[name - 1].part == Part.other && d3From(0).Any(k => k > top && rows[k].part == Part.course && k + 1 < rows.Count && rows[k + 1].line == rows[name].line))
                || rows[name].part == Part.note && Has(rows[name].line, NoteWords + "|" + RegistrarNumber) || isUnderClasses(name))) name -= 1;
            // "F 1:00 PM", "TBA", "Tom Brown" at the end: who teaches stands under the room of the last time.
            var isTaughtLast = rows[last].part == Part.other && last > 0 && rows[last - 1].part == Part.time && d3From(3).Any(c =>
                rows[c].part == Part.course && rows[c].course == null && rows[c - 1].part == Part.other && rows[c - 2].part == Part.place && !isTeacher(rows[c - 2]) && rows[c - 3].part == Part.time);
            var isTimeLast = rows[last].part == Part.time || isTaughtLast || rows[last].part == Part.other && last > 1 && rows[last - 1].part == Part.place && !isTeacher(rows[last - 1])
                && d3LastRow(last - 1, r => r.part is not (Part.kind or Part.note or Part.dates))?.part == Part.time;
            // "MWF 9:00", "Jane Smith", "Calculus", "TR 11:00", "Wei Chen": what stands under the last time stands under each other one as well, over the next class.
            // Classes with a code can have their title there, and the last one can be a club.
            List<bool> lines(int a, int b) => [.. d3Rows(a + 1, b).Where(r => r.part != Part.note).Select(r => r.part == Part.place && !isTeacher(r))];
            var times = d3From(top).Where(k => rows[k].part == Part.time).ToList();
            var own = lines(times[^1], rows.Count);
            var isUnderEach = times.Count > 1 && own.Count > 0 && !rows.Any(r => r.part == Part.course && r.course != null) && times.Zip(times.Skip(1)).All(p =>
                !(rows.FindIndex(p.First, p.Second - p.First, r => r.part == Part.course) is var c and >= 0) || lines(p.First, c).Count == own.Count);
            // "Hall 101" or "TBA" right over the first time: each class has its room over its time.
            var isRoomOver = top > 0 && isPlace(name) && (Has(rows[name].line, """\d""") && IsRoomLike(rows[name].line) || Has(rows[name].line, NotYetKnown + "|" + WhereWords));
            if (top > 0 && (codes.Count < 2 || codes[0] == 0 || isShort || Has(rows[name].line, OtherWords)) && rows[name].part is Part.other or Part.stranger or Part.place
                && (name > 0 || !Has(rows[name].line, """^\W*\d{1,2}\W*$""")) && !Has(title(name), ListWords + "|" + CampusName) && !Has(rows[name].line, ColumnName)
                && (isTimeLast || isUnderEach) && (isRoomOver || roomsUnderPart(Part.course) <= roomsUnderPart(Part.time))) first = Part.course;
        }
        else if ((isHeading(top) || isProgramme(top) || rows.Take(top + 1).TakeLast(2).Any(r => Has(r.line, Unarranged))) && rows[last].part == Part.course && !Has(rows[last].line, TimelessWords)
            && areTimesFirst(top))
        {
            // "BSIT 201 class schedule", or "Online, no set time: PSYC 1101", over times that have their classes under them
            rows[top].part = Part.note;
            top = rows.FindIndex(r => r.part == Part.time) is var t and >= 0 ? t : top;
            first = Part.time;
        }
        if (rooms.Count > 0 && !AreRooms(d3From(top).Where(k => rows[k].part == Part.time || rows[k].part == Part.course && !isItsRoom(k))
                .Select(k => (rows[k].line, rows[k].course, rows[k].part == Part.time, isOnline(k))).ToList(), subject)) return text;
        // "Engineering Economy (ISYE 3025)" over the first time is a class this can't read, so the times are not over their classes, unless the list ends with one.
        if (first == Part.time && (rows[last].part != Part.course || Has(rows[last].line, TimelessWords)) && rows.Take(top).Any(r =>
            !r.isTerm && (r.part == Part.stranger || Has(r.line, """\b(?!(?:FALL|WINTER|SPRING|SUMMER|AUTUMN|TERM|YEAR|WEEK|CRN|AY|SY|FA|SP|SU|WI)\b)[A-Z]{2,8}[ -]?\d{3,4}[A-Z]?\b(?! ?[-/] ?20\d\d)"""))))
            return text;
        if (TornColumns(rows.Select(r => (r.line, r.part == Part.course, r.part == Part.time, r.bare, r.days, r.part == Part.place)).ToList()) is { } columns)
            return columns.Count == 0 ? text : string.Join("\n", columns);

        // "9:00 AM", "MATH 1300", "9:50 AM": the end of a class under it.
        if (first == Part.time)
        {
            var marks = d3From(top).Where(k => rows[k].part == Part.time || rows[k].part == Part.course && !rows[k].bare).ToList();
            if (marks.Count % 3 == 0 && marks.Select((mark, n) => (mark, n)).All(p => (rows[p.mark].part == Part.course) == (p.n % 3 == 1) && (rows[p.mark].part == Part.course || isClock(rows[p.mark]))))
                for (var at = 0; at < marks.Count; at += 3)
                {
                    var moved = rows[marks[at + 2]];
                    rows.RemoveAt(marks[at + 2]);
                    rows.Insert(marks[at] + 1, moved);
                }
        }
        clocks = [.. rows.Skip(top).Where(isClock).Select(r => Minutes(r.time!.Start))];
        steps = [.. clocks.Zip(clocks.Skip(1)).Select(p => p.Second - p.First).Where(d => d > 0)];
        // The hours of a grid are all as long.
        isGrid = first == Part.time && clocks.Count > 3 && steps.Count == 1;
        // Each class has its start and its end over it.
        inPairs = first == Part.time && !isGrid && d3From(top).All(i =>
            rows[i].part != Part.time || isClock(rows[i]) && ((i > 0 && rows[i - 1].part == Part.time) != (i + 1 < rows.Count && rows[i + 1].part == Part.time)));

        // "Section 002" or "LEC 002" over the code of the next class, where "Section 001" or "B01" stands over the first one, is not of the class above.
        areNumbersOver = first == Part.course && top > 0 && Has(rows[top - 1].line, """^(?:Section \d{1,3}|[A-Z]\d\d)$""");
        // "Lectures" over the first class is over every class until "Labs".
        kindsOver = top > 0 && rows[top - 1].part == Part.kind && MeetingKind(rows[top - 1].line) != null;
        // "8:00 AM - 8:50 AM", then "Monday, Wednesday, Friday", down to the last class. The one date over such a list says when the page was made.
        whens = [.. d3From(0).Where(k => rows[k].part == Part.days || rows[k].part == Part.time)];
        if (first == Part.course && whens.Count > 2 && whens.Count % 2 == 1 && whens[0] < top && isDay(whens[0]) && !whens.Skip(1).Any(isDay)
            && Enumerable.Range(0, whens.Count).All(k => (rows[whens[k]].part == Part.time) == (k % 2 == 1)))
        {
            rows[whens[0]].part = Part.note;
            whens.RemoveAt(0);
        }
        // Under "Monday" an "F" is the section of a class, but not under "Monday, September 14, 2026" where another line has "MWF".
        areLetters = !rows.Any(r => r.part == Part.days && Has(r.line, """(?i)day\b""") && !(hasDate(r) && rows.Any(x => x.part == Part.days && x.days > 1)));
        // Each day of the list has its date, on its line or beside it.
        isByDate = d3From(0).All(i => rows[i].part != Part.days || d3Rows(Math.Max(0, i - 1), Math.Min(i + 1, rows.Count - 1) + 1).Any(hasDate));
        // A heading for each day of one week, and some of them after a class. All five over a grid are over everything in it.
        isWeek = order(rows.Where(r => r.part == Part.days && !hasDate(r)).ToList()).Count > 0
            && Math.Max(rows.FindLastIndex(r => r.part == Part.days), 0) > (rows.FindIndex(r => r.part == Part.time) is var ft and >= 0 ? ft : int.MaxValue);
        daysUnder = first == Part.course && whens.Count > 0 && rows[whens[0]].part == Part.time && rows[whens[^1]].part == Part.days;
        labRooms = [.. d3From(0).Where(i =>
        {
            if (!(rows[i].part == Part.kind && Has(rows[i].line, labNumber))) return false;
            var own = Math.Max(d3Last(i, r => r.part == Part.course && !r.bare), 0);
            if (Enumerable.Range(own, i - own).Count(k => rows[k].part == Part.time && (k == 0 || rows[k - 1].part != Part.time)) != 1) return false;
            return rows.Skip(i + 1).TakeWhile(r => r.part != Part.course || r.bare).Any(r => r.line == rows[i].line)
                || d3From(0).Any(k => isUnderTime(k) && rows[k].part == Part.place && !isTeacher(rows[k]) && Has(rows[k].line, """\d""") && !Has(rows[k].line, isOfClass));
        }).Select(i => rows[i].line)];
        areLecturesUnder = rows.Any(r => r.part == Part.kind && Has(r.line, labNumber))
            && d3From(1).Any(k => rows[k].part == Part.kind && rows[k - 1].part is Part.time or Part.days && MeetingKind(rows[k].line) == "lecture");

        // "MWF 9:00", "Jane Smith", "SCI 205": who teaches stands between a time and its room, and is no class.
        if (first == Part.course && d3From(0).Where(k => rows[k].part == Part.time).ToList() is { Count: > 1 } allTimes && allTimes.All(isRoomed))
        {
            // "CHEM 1458", "SCI 103", "TR 1:00 PM", "Tom Brown", "KIN 1010": the room of this time is over it.
            bool isRoomedOver(int time)
            {
                var at = time > 0 && rows[time - 1].part == Part.days ? time - 1 : time;
                return at > 1 && isNumberedRoom(at - 1) && classOver(at - 1) != null;
            }
            // Such rooms with the next class, an empty line or nothing under them can be no classes.
            var sure = allTimes.Where(t => !isRoomedOver(t)).Select(t => t + 2).Where(i =>
                i < rows.Count && isSomeone(rows[i - 1]) && isNumberedRoom(i)
                    && (rows[i].last || rows.Skip(i + 1).FirstOrDefault(r => !Has(r.line, isOfClass + """|^\d+$"""))?.part is null or Part.course)).ToList();
            // Another one is a room too where it has a name, or a building or a way of writing that those have, or the classes have a title.
            var areTitled = rows[top].part == Part.course && (rows[top].course?.Range.Length != rows[top].line.Length || top + 1 < rows.Count && rows[top + 1].part == Part.other);
            HashSet<string> buildings = [.. sure.Select(building)], styles = [.. sure.Select(style)], names = [.. sure.Select(k => rows[k - 1].line)];
            styles.Remove(style(top));
            // "Dr. Lee", "SCI 259", "KIN 447": a room and the next class stand under who teaches.
            var areBoth = allTimes.Any(t => t + 3 < rows.Count && isSomeone(rows[t + 1]) && isNumberedRoom(t + 2) && rows[t + 3].part == Part.course);
            // "W. Chen", "HPE 461", "Mo 4:00 PM", "T. Brown": someone else teaches at the time under the code, so it is no second time of the class above.
            bool isOthers(int i)
            {
                if (areBoth) return false;
                var time = rows.FindIndex(i + 1, r => r.part != Part.days);
                if (time < 0 || rows[time].part != Part.time) return false;
                return time + 1 < rows.Count && isSomeone(rows[time + 1]) && rows[time + 1].line != rows[i - 1].line;
            }
            foreach (var i in allTimes)
            {
                if (!(i + 2 < rows.Count && !rows[i].last && isPlace(i + 2) && isSomeone(rows[i + 1]) && sure.Count > 0
                    && (rows[i + 2].part == Part.place && !Has(rows[i + 1].line, NotYetKnown) || areTitled && isNumberedRoom(i + 2)
                        || isNumberedRoom(i + 2) && names.Contains(rows[i + 1].line) && styles.Count == 0 && !isOthers(i + 2) && !Has(rows[i + 1].line, """(?i)^\W*(?:staff|tb[ad])\W*$""")
                        || buildings.Contains(building(i + 2)) || styles.Contains(style(i + 2))))) continue;
                rows[i + 1].part = Part.note;
                roomsUnderNames.Add(i + 2);
            }
        }
        {
            var times = d3From(0).Where(k => rows[k].part == Part.time && (k == 0 || rows[k - 1].part != Part.time)).ToList();
            var found = times.Select(roomUnder).Where(r => r != null).Select(r => r!.Value).ToList();
            roomsUnderEach = found.Count == times.Count && found.Distinct().Count() == found.Count ? found : [];
        }
        // "Main Campus" stands under each of them, or over each, so "101" between a class and its time is a section.
        areCampusesUnderRooms = roomsUnderEach.Count > 0 && roomsUnderEach.All(i =>
                i + 1 < rows.Count && Has(rows[i + 1].line, CampusName) && !(i + 2 < rows.Count && Has(rows[i + 2].line, """^\W*\d{1,3}\W*$""")))
            || roomsUnderEach.Count > 0 && roomsUnderEach.All(i => Has(rows[i - 1].line, CampusName) && !(i + 1 < rows.Count && Has(rows[i + 1].line, """^\W*\d{1,3}\W*$""")));
        areLectures = d3From(0).Take(rows.Count - 1).Any(k => (k == top || rows[k].part == Part.course && !rows[k].bare) && Has(rows[k + 1].line, """(?i)^\W*lec(?:ture)?\W*\d+\W*$"""));
        // The first class is its code alone, and has a number like "Section 001" right under it or none before its time.
        areSectioned = rows[top].course?.Range.Length == rows[top].line.Length
            && !rows.Skip(top + 1).TakeWhile(r => r.part is not (Part.time or Part.days or Part.course)).Skip(1).Any(r => r.part == Part.kind && Has(r.line, """\d"""));
        // "SCI 205" or "Online" stands right over "Section 001", and such a room over every section of the list. Where the first class has its title, that can be
        // another section of the class above, right under its time.
        bool roomsOverSections()
        {
            var own = d3From(0).Where(k => k > top && isNumberedSection(rows[k])).ToList();
            if (!(rows[top].part == Part.course && own.Count > 1)) return false;
            var time = rows.FindIndex(top, r => r.part == Part.time);
            if (time < 0 || !Enumerable.Range(top, time - top).Any(k => own.Contains(k) || k > top && isPlace(k) && Has(rows[k].line, """\d""") && !Has(rows[k].line, isOfClass))) return false;
            return own.All(k => isPlace(k - 1) && !Has(rows[k - 1].line, isOfClass) && k - 1 > top && (isUnderHead(k - 1) || titleUnder(top) != null && isUnderTime(k - 1)));
        }
        areRoomsOverSections = roomsOverSections();
        // "Main Campus" stands over each time, also over the first of a class.
        campusesOver = [.. d3From(0).Where(k => rows[k].part == Part.place && Has(rows[k].line, CampusName))];
        areCampusesOver = campusesOver.Count > 1 && classOver(campusesOver[0]) != null && campusesOver.All(i =>
            rows.Skip(i + 1).FirstOrDefault(r => r.part is Part.course or Part.time or Part.days or Part.stranger && !r.bare)?.part is Part.time or Part.days);
        isFirstRoomed = d3From(rows.FindIndex(r => r.part == Part.course) is var f1 and >= 0 ? f1 : top).TakeWhile(k => rows[k].part != Part.time).Any(isOverFirst);
        // Each time has the code of a class and that of a room over it, "MUS 313" and "BOYD 167", so "COM 123" under the last one is a class without a time.
        int? untimedOne()
        {
            List<List<int>> groups = [[]];
            foreach (var i in d3From(top))
            {
                if (rows[i].part == Part.time) groups.Add([]);
                else if (rows[i].part == Part.course) groups[^1].Add(i);
            }
            var lastGroup = groups[^1];
            groups.RemoveAt(groups.Count - 1);
            if (lastGroup.Count == 0) return null;
            var end = lastGroup[0];
            if (!(rows[end].bare && groups.Count(g => g.Count == 2) > 1 && groups[0].Count == 2 && style(end) == style(groups[0][0])
                && groups.All(g => g.Count is 1 or 2 && rows[g[^1]].bare && ownsTime(g[^1])))) return null;
            return end;
        }
        untimed = untimedOne();
        // Times in this list have their rooms over them: none has one under it that can only be its own. "TBA" there can be who teaches it, where the first class
        // has its room over its time or each time has "TBA" under it, and "11938" is the number of the next class.
        areNamesUnder = d3From(1).Any(k => rows[k - 1].part == Part.time && (isTeacher(rows[k]) || rows[k].part == Part.other && isLikePerson(rows[k])));
        isEachUnknown = d3From(0).All(k => rows[k].part != Part.time || k + 1 < rows.Count && Has(rows[k + 1].line, NotYetKnown));
        // "SCI 276" is over the first time, and the first class has a title. "Main Campus" under a time says nothing about rooms then.
        isOnlyClass = rows.Count(r => r.part == Part.course) == 2 && rows.Count(r => r.part == Part.time) == 1;
        isCodeOverFirst = rows.FindIndex(r => r.part == Part.course) is var c1 and >= 0
            && (isOnlyClass || titleUnder(c1) is { } u1 && !Has(u1.line, NotYetKnown) || titleOver(c1) is { } o1 && !Has(o1.line, ListWords)
                || Has(Replace(MeetingWords, Scrub(Replace(code, rows[c1].line))), "[A-Za-z]{3}"))
            && d3From(c1 + 1).TakeWhile(k => rows[k].part != Part.time).Any(k => isOverFirst(k) && Has(rows[k].line, """\d|""" + PlaceName) && !Has(rows[k].line, """^\W*\d{1,3}\W*$"""));
        areTopTitled = rows.FindIndex(r => r.part == Part.course) is var c2 and >= 0 && titleOver(c2) is { } o2 && !Has(o2.line, ListWords);
        // "In Person" is right under a code and right over its time, so "Online" over the first time is no room either. Nor is the code of a class.
        areModesOver = d3From(1).SkipLast(1).Any(k => rows[k - 1].part == Part.course && Has(rows[k].line, ModeLine) && rows[k + 1].part is Part.time or Part.days);
        firstOfAll = rows.FindIndex(r => r.part == Part.course) is var f2 and >= 0 ? f2 : null;
        roomsOver = first == Part.course && !areTailsRoomed
            && d3From(0).Any(k => isOverFirst(k) && !isNoRoom(k) && !(areCampusesUnderRooms && Has(rows[k].line, """^\W*\d{1,3}\W*$""")))
            && !d3From(0).Any(i =>
                i != untimed && (isUnderTime(i) || i > 1 && isNumberedRoom(i) && Has(rows[i - 1].line, NotYetKnown) && isUnderTime(i - 1)) && isPlace(i)
                    && !((isFirstRoomed || isEachUnknown || areNamesUnder) && Has(rows[i].line, NotYetKnown)) && !(Has(rows[i].line, isOfClass) && (!Has(rows[i].line, CampusName) || isCodeOverFirst))
                    && (rows[i].last || i + 1 == rows.Count || rows[i + 1].part == Part.course && !rows[i + 1].bare
                        || areTopTitled && !rows[i].bare && rows[i + 1].part == Part.other && !rows[i + 1].last && i + 2 < rows.Count && rows[i + 2].part == Part.course
                        || !rows[i - 1].last && rows.Skip(i + 1).TakeWhile(r => Has(r.line, isOfClass) || isTeacher(r)).Any(r => r.last)));
        // "In Person", "Remote" or "Online" stands right under each of three times or more. Of two, the second can be of the same class.
        areModesUnder = rows.Count(r => r.part == Part.time) > 2 && d3From(0).All(k => rows[k].part != Part.time || k + 1 < rows.Count && Has(rows[k + 1].line, OnlineLine + "|" + ModeLine));
        // "Online" beside an "In Person" with no room under it says how a class meets, and not that rooms stand there.
        haveModes = d3From(0).Any(i =>
            rows[i].part == Part.note && Has(rows[i].line, ModeLine) && (rows[i].last || i + 1 == rows.Count || !isPlace(i + 1)
                || rows[i + 1].bare && hasTimeNext(i + 1) && (areModesUnder || rows.Count(r => r.part == Part.course && !r.bare) > 1)));
        // Or under them.
        roomsUnder = !roomsOver && d3From(0).Any(k => isUnderTime(k) && (rows[k].bare ? !ownsNext(k) && !hasOwnKind(k) && !(isOver(k, [Part.other]) && isUntimed(k)) : isRoomUnder(k)));
        areRightUnder = d3From(0).Any(k => !roomsUnderNames.Contains(k) && isUnderTime(k) && (rows[k].bare ? !ownsNext(k) && !hasOwnKind(k) : isRoomUnder(k)));
        if (first == Part.course && !roomsOver)
        {
            // "Physics 101" and "Library shift" over a time are what is on then, unless rooms stand under the times here, and this is the first there.
            bool isNamed(string line) =>
                !IsAddress(line) && !Has(line, PlaceLabel) && (Has(line, OtherWords) || Has(Has(line, WhereWords) ? Replace(WhereWords, Replace(MeetingWords, line)) : line, "[A-Za-z]{3}"));
            bool isWords(int i) => rows[i].part == Part.place && !isTeacher(rows[i]);
            var roomed = d3From(0).Any(i =>
                isPlace(i) && i > 0 && rows[i - 1].part == Part.time && (i + 1 == rows.Count || rows[i].last || rows[i + 1].part == Part.course && !(rows[i].bare && rows[i + 1].bare)));
            bool hasNumber(int i) => Has(rows[i].line, """\d""");
            // "Main Campus" and then "Natural Sciences 205", also where another class is next or none
            var isCampusOver = d3From(2).Any(i =>
                isPlace(i) && hasNumber(i) && isPlace(i - 1) && !hasNumber(i - 1) && rows[i - 2].part == Part.time && (i + 1 == rows.Count || rows[i].last || rows[i + 1].part == Part.course));
            var firstLines = rows.FindIndex(r => r.part == Part.course) is var f3 and >= 0 ? linesUnder(f3) : [];
            bool isUnderLines(int i)
            {
                var own = d3Last(i, r => r.part == Part.course);
                if (own < 0 || !(own + 1 < i) || d3Rows(own, i).Any(r => r.last || r.part == Part.time)) return false;
                return d3Rows(own + 1, i).All(row => firstLines.Any(x => x.line == row.line || isTeacher(x) && isTeacher(row) || classLine(x) != null && classLine(x) == classLine(row)));
            }
            bool hasRoomBeside(int time) => rows[time].time is { } clock && Has(rows[time].line[clock.Range.End..], """[A-Za-z]{2}.*\d|""" + WhereWords);
            bool isNumberedPlace(int i) => isPlace(i) && hasNumber(i) && !Has(rows[i].line, isOfClass);
            // "Animal Care Sec 002" and "Animal Care 002" without the section
            string unnumbered(string line) =>
                WithoutSection(Replace("""^((?:[\w'’&,-]+ )+(?!(?i:""" + RoomNames + """)\b)(?:[A-Z][a-z]+|[IVX]+)) 0\d{1,3}$""", line, "$1"));
            // The code over "Sports Nutrition 2" or "Introduction to Theatre", its title, and the time of that class: "KIN 216", also with "Seats: 12/40" between
            // them. The time above has its room under it or beside it, or something else stands there and the last time of the list has no room.
            int? codeOver(int i)
            {
                var own = d3Last(i, r => r.part is not (Part.other or Part.place or Part.kind or Part.note or Part.dates));
                if (own < 0 || !rows[own].bare || d3Rows(own, i).Any(r => r.last)
                    || !Enumerable.Range(own + 1, i - own).All(k => !IsRoomLike(unnumbered(rows[k].line)) || Has(rows[k].line, SeatsLine) || k == i && !hasNumber(i) && isNamed(rows[i].line))
                    || Has(Replace("""\d+""", rows[i].line), NoTitle)) return null;
                var time = d3Last(own, r => r.part == Part.time);
                var lastTime = rows.FindLastIndex(r => r.part == Part.time);
                if (time < 0 || lastTime < 0) return null;
                if (titleOver(top) != null && titleOver(own) != null) return null;     // its title is over the code, as that of the first class
                var isRoomless = own > time + 1 && rows[top + 1].part != Part.time && !hasRoomBeside(lastTime) && !d3From(lastTime + 1).Any(isPlace);
                return isRoomless || hasRoomBeside(time) || Enumerable.Range(time + 1, own - time - 1).Any(isNumberedPlace) ? own : null;
            }
            // "Main Campus" and "Baker Hall" under one time, "Main Campus" and "Wheeler Hall" under another: each has its room there.
            var blocks = d3From(0).Where(k => rows[k].part == Part.time).Select(time =>
                d3From(time + 1).TakeWhile(k => rows[k].part is not (Part.time or Part.days or Part.course or Part.stranger)).Where(k => !Has(rows[k].line, isOfClass) || Has(rows[k].line, CampusName)).ToList()).ToList();
            bool isRoomAsElsewhere(int i)
            {
                if (!Has(rows[i].line, WhereWords) || isTeacher(rows[i]) || rows[i - 1].part == Part.time) return false;
                var own = blocks.FirstOrDefault(b => b.Count > 0 && b[^1] == i);
                if (own == null) return false;
                return blocks.Any(other =>
                    !other.SequenceEqual(own) && other.Count >= own.Count && Has(rows[other[own.Count - 1]].line, WhereWords)
                        && own.Zip(other).SkipLast(1).All(p => rows[p.First].line == rows[p.Second].line || isTeacher(rows[p.First]) && isTeacher(rows[p.Second])));
            }
            // "Olin Hall" over the time of a class, so "Baker Hall" over another time is a place too.
            string? buildingWord(int i) => FirstMatch("""(?i)^(?:[\w'’&.-]+ ){1,3}(""" + BuildingNames + """|gym)$""", rows[i].line) is { } m ? m[1].ToLowerInvariant() : null;
            var placesOver = d3From(0).Take(rows.Count - 1).Where(i =>
                buildingWord(i) != null && rows.Skip(i + 1).FirstOrDefault(r => r.part != Part.kind && !Has(r.line, "^[A-Z]$|" + isOfClass + "|" + StatusLine))?.part == Part.time
                    && d3Last(i, r => r.part is Part.course or Part.time or Part.stranger) is var k and >= 0 && rows[k].part == Part.course && (!rows[k].bare || k == top)).ToList();
            for (var i = 1; i < rows.Count - 1; i++)
            {
                if (!(!pairedRooms.Contains(i) && isWords(i) && rows[i + 1].part == Part.time && !Has(rows[i].line, isOfClass) && !isUnderLines(i))) continue;
                if (codeOver(i) is { } own)
                {
                    for (var j = own + 1; j <= i; j++) if (isWords(j)) rows[j].part = Part.other;
                    continue;
                }
                if (isRoomAsElsewhere(i) || rows[i - 1].part == Part.time && buildingWord(i) != null && !Has(rows[i].line, OtherWords) || placesOver.Any(k => k != i && buildingWord(k) == buildingWord(i))) continue;
                // After "Online" comes no room, and "Library shift" is none.
                var isInCampus = isCampusOver && !hasNumber(i - 1) && !Has(rows[i - 1].line, TimelessWords) && (IsAddress(rows[i].line) || rows[i].course != null && Has(rows[i - 1].line, CampusName));
                var isSecond = (isPlace(i - 1) || !hasNumber(i) && d3LastRow(i, r => !isTeacher(r) && r.part != Part.note) is { } b && (b.bare || b.part == Part.place)) && !isInCampus
                    && Enumerable.Range(0, i).Cast<int?>().LastOrDefault(k => !isPlace(k!.Value) && !isTeacher(rows[k.Value]) && rows[k.Value].part != Part.note) is { } p && rows[p].part == Part.time;
                // "Quality Management 301" can be a room, but not where the time above has one.
                if (!(isNamed(rows[i].line) || isSecond && Has(rows[i].line, """[A-Za-z]{4}.* \d{3,4}[A-Z]?$""") && !Has(rows[i].line, WhereWords))) continue;
                if (rows[i - 1].last || isSecond || rows[i - 1].part == Part.time && !roomed) rows[i].part = Part.stranger;
            }
        }
        return null;
    }
}

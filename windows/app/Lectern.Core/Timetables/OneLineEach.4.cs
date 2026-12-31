// oneLineEach of app/schedule.swift, last part: which codes are rooms, and the lines that come out.
using static Lectern.Core.TimetableText;

namespace Lectern.Core;

internal sealed partial class OneLineEach
{
    bool roomsApart, isUnderLast, areRoomsLone, isTaughtUnderTime, isTaughtTwice, areTaught, areTitledUnder, areBothUnknown, haveRoomsUnder, haveSecondTimes, isTopTitled,
        areUnderCredits, haveRooms, areNextClasses, areWordsRooms, areNamesOverCodes, areRoomsUnderTimes, isOneWithRooms, areRoomsMarked, areNamesUnderCodes, haveTimesNext, areTaughtUnderRooms;
    HashSet<string> fields = [], buildings = null!, roomStyles = null!, codeStyles = null!, underTimes = null!;
    const string loneRoom = "^[A-Za-z]{2,12}[ -]?#[A-Z]?$";
    List<int> taught = null!, sureRooms = null!, known = null!, underLines = null!, words = null!, upper = null!, betweenRoomAndTime = null!;
    HashSet<int> common = null!, topLines = null!;
    int? firstCode;
    List<List<string>> namesUnder = null!;

    /// <summary>What stands between the last time of a class and the next class: a room this doesn't know ("LT1"), its weeks, who teaches it. The same under another
    /// time, or the like with a number, is no class either.</summary>
    string shape(string line) => Has(line, SubjectNames) || Subjects.Contains(string.Concat(line.TakeWhile(char.IsLetter)).ToUpperInvariant()) ? line : Replace("""\d+""", line, "#");
    bool isField(int i) => met && !likeNamed.Contains(i) && (fields.Contains(shape(rows[i].line)) || areRoomsLone && rows[i - 1].part == Part.time && Has(shape(rows[i].line), loneRoom));
    Row? under(int i) => rows[i].last ? null : rows.Skip(i + 1).FirstOrDefault(r => r.part != Part.note);
    List<Row> linesUnder(int i) => [.. rows.Skip(i + 1).TakeWhile(r => r.part is not (Part.time or Part.days or Part.course or Part.stranger))];
    /// <summary>What a line says of the class over it: its campus, its number, its credits, its section or its term</summary>
    int? classLine(Row row)
    {
        if (!Has(row.line, isOfClass + """|^\d{3}$""") || areCreditsNamed && Has(row.line, """^\d{1,2}$""")) return null;
        string[] kinds = [CampusName, """(?i)\bcrn\b|^\W*\d{5,6}\W*$""", """(?i)\b(?:credits?|cr|units?|hours?|hrs?|ects)\b|^\W*\d{1,2}(?:\.\d+)?\W*$""", """^\d{3}$"""];
        var at = Array.FindIndex(kinds, k => Has(row.line, k));
        return at >= 0 ? at : 4;
    }
    bool isUnderFirst(Row row)
    {
        if (underFirst is null)
        {
            var lines = linesUnder(rows.FindIndex(r => r.part == Part.course) is var f and >= 0 ? f : top);
            underFirst = (lines.Any(r => r.part == Part.kind), [.. lines.Select(classLine)]);
        }
        var own = underFirst.Value;
        return row.part == Part.kind ? own.Kind : own.Lines.Contains(classLine(row));
    }
    /// <summary>"BIO 110" over "General Biology", "Staff" or "Section 001", but not "SCI 205" over "Work"</summary>
    bool hasTitle(int i)
    {
        if (under(i) is not { } next) return false;
        // "Enrolled" says nothing of a room, unless it stands under the first class too, or under one this knows.
        if (Has(next.line, StatusLine) && !d3From(0).Any(k => (k == top || k == top + 1 && rows[top].course == null && rows[k].part == Part.course || rows[k].part == Part.course && !rows[k].bare)
            && linesUnder(k).Any(r => Has(r.line, StatusLine)))) return false;
        return isTeacher(next) && !isTaughtUnderTime || isNumberedSection(next) && areSectioned || next.part == Part.other && !Has(next.line, NoTitle);
    }
    bool isTitled(int i) => rows[i].bare && hasTitle(i);
    bool isLikeRooms(int i) => buildings.Contains(building(i)) || roomStyles.Contains(style(i));
    /// <summary>Under a time, whatever stands between them, but for another class or another time</summary>
    bool isBelowTime(int i) => d3LastRow(i, r => r.part is Part.time or Part.days or Part.course or Part.stranger) is { } r && (r.part == Part.time || daysUnder && r.part == Part.days);

    /// <summary>"SCI 205", "Jane Smith", "Choir", "TR 11:00": the room of the time above, and what is on next. Another time has "SCI 220" and "Wei Chen" under it, and the
    /// classes have a title only.</summary>
    bool isOverActivity(int i)
    {
        int lines(int i) => rows.Skip(i + 1).TakeWhile(r => r.part == Part.other || isTeacher(r)).Count();
        return isUnderTime(i) && !rows[i - 1].last && lines(i) > Math.Max(1, lines(top)) && rows.Skip(i + 1).FirstOrDefault(r => r.part != Part.other && !isTeacher(r))?.part is Part.time or Part.days
            && d3From(0).Any(other =>
                other != i && (taught.Contains(other) && !isUntimed(other) || isUnderTime(other) && rows[other].part == Part.place && !isTeacher(rows[other]) && Has(rows[other].line, """\d""") && !Has(rows[other].line, isOfClass))
                    && lines(other) == lines(i) - 1 && after(other) is null or Part.course);
    }

    /// <summary>"SCI 205" over "Jane Smith" is a room and who teaches there, also in another room. Then the next class comes after one of them, right under a time.
    /// The last class of a list can also have no time, unless it would be the only one of its kind, and an online one has none anywhere.</summary>
    Part? after(int i) => rows.Skip(i + 1).FirstOrDefault(r => r.part is Part.course or Part.time or Part.days or Part.stranger)?.part;
    /// <summary>An empty line stands over this code, and none over another one with a title or a name under it: here the next class begins.</summary>
    bool isApart(int i) => rows[i - 1].last && taught.Any(k => k != i && !rows[k - 1].last);
    /// <summary>The kinds of such lines under a code, over what comes next: "Main Campus", "CRN 14620", "3 credits", "Fall 2026"</summary>
    HashSet<int> classLines(int i) => [.. linesUnder(i).Select(classLine).Where(k => k != null).Select(k => k!.Value)];
    Row? titleUnder(int i) => linesUnder(i).FirstOrDefault(r => r.part == Part.other && r.course == null && !isNumberedSection(r) && !Has(r.line, """^[A-Z][\w'’-]+, [A-Z][\w'’.-]*$"""));
    Row? titleOver(int i) => i > 0 && rows[i - 1].part == Part.other && !rows[i - 1].last ? rows[i - 1] : null;
    /// <summary>What stands beside a code, each with a number of its own: such lines, its section, its title under it, over it or on its line, and over it an empty line
    /// or a line like "3 credits", with which the class above ends</summary>
    HashSet<int> beside(int i)
    {
        var start = titleOver(i) == null ? i : i - 1;
        var words = Replace(MeetingWords, Scrub(Replace(code, rows[i].line)));
        bool[] others = [linesUnder(i).Any(r => r.part == Part.kind && Has(r.line, """\d""") || Has(r.line, """^(?:\d{3}|[A-Z])$""")), titleUnder(i) != null, titleOver(i) != null, Has(words, "[A-Za-z]{3}"),
            i == firstCode || start == 0 || rows[start - 1].last,
            i == firstCode || start == 0 || d3LastRow(start, r => r.part != Part.kind && !isTeacher(r) && !Has(r.line, NotYetKnown)) is { } b && Has(b.line, isOfClass)];
        var all = classLines(i);
        all.UnionWith(Enumerable.Range(0, others.Length).Where(k => others[k]).Select(k => k + 5));
        if (linesUnder(i).Any(r => Has(r.line, """^\d{4}$"""))) all.Add(1);
        return all;
    }
    /// <summary>"Jane Smith", but not "World History"</summary>
    bool canBePerson(Row row) => isLikePerson(row) && !Has(row.line, SubjectNames);
    bool isNoTitle(Row row) => canBePerson(row) || Has(row.line, NotYetKnown);
    /// <summary>"SCI 205" without its title or its campus is a room, also over the number of the next section.</summary>
    bool isWithout(int i)
    {
        // "Online" or "TBA" stands where the others have their campus: under this code, or under the time over it.
        var start = titleOver(i) == null ? i : i - 1;
        var own = beside(i);
        if (linesUnder(i).Any(r => Has(r.line, NoRoom))) own.Add(0);
        if (!areBothUnknown && start > 1 && rows[start - 2].part == Part.time && Has(rows[start - 1].line, NoRoom)) own.Add(10);
        if (known.Count < 2 && (linesUnder(i).Count > 0 || !own.IsSubsetOf([3, 10]))) return false;
        HashSet<int> lacks = [.. common.Except(own)];
        var isUntitled = lacks.Overlaps([6, 7, 8]);
        if (!(haveRoomsUnder || carried == null && (lacks.Overlaps(areCreditsNamed ? [0, 1, 4, 5, 10, 2] : [0, 1, 4, 5, 10]) || isUntitled && (haveSecondTimes || lacks.Contains(9))))) return false;
        return lacks.Count > 0 && !(lacks.SetEquals([10]) && (known.Count(k => !(glued.Contains(k) && isBelowTime(k))) < 3 && isTitled(i) || rows[i - 1].part == Part.kind && ownsTime(i)))
            && common.Intersect(own).All((titleOver(i) is { } t && isLikePerson(t) ? new[] { 1, 3, 5, 7, 10 } : [1, 3, 5, 10]).Contains);
    }
    /// <summary>"HUM 154" over "CRN: 10008" and the next time, where each time has a room under it and each class its title: the class above has two numbers.</summary>
    bool isOverNextNumber(int i)
    {
        if (!roomsUnderEach.Contains(i)) return false;
        var time = rows.FindIndex(i + 1, r => r.part is Part.time or Part.days or Part.course or Part.stranger);
        if (time < 0 || rows[time].part is not (Part.time or Part.days)) return false;
        var own = d3Rows(i + 1, time).ToList();
        if (!own.Any(r => Has(r.line, """(?i)^\W*(?:crn|class (?:nbr|number|no))\b\W*\d+\W*$""")) || !own.All(r => !isTeacher(r) && !r.last && (r.part == Part.dates || Has(r.line, isOfClass)))) return false;
        return d3From(0).All(k => rows[k].part != Part.course || rows[k].bare && k != firstCode || titleUnder(k) != null || hasOwnWords(k));
    }
    bool isUntitled(int i) => isTopTitled && haveRoomsUnder && titleOver(i) == null && !(titleUnder(i) is { } t && !isLikePerson(t));
    /// <summary>"SCI 129" over "Section 002", where "Section 001" has the time above and "TECH 305" is under the time of the next: another section of the same class.
    /// "002" alone is under the code of another one.</summary>
    bool isOverNextSection(int i)
    {
        int? number(Row? row) => row != null && isNumberedSection(row) && !row.isNumber && FirstMatch("""\d+""", row.line) is { } m
            && int.TryParse(m[0], System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out var n) ? n : null;
        if (!isUnderTime(i) || number(under(i)) is not { } next || number(d3LastRow(i, isNumberedSection)) is not { } own || !(own < next)
            || !(titleUnder(i) == null || titleUnder(i)?.line == (firstCode is { } f ? titleUnder(f)?.line : null))) return false;
        var time = rows.FindIndex(i + 1, r => r.part == Part.time);
        if (time < 0 || !(time + 1 < rows.Count)) return false;
        return sureRooms.Contains(time + 1) || rows[time + 1].bare && isOverNextSection(time + 1);
    }
    /// <summary>What is under the second of two codes is under the first as well: its section, its title or who teaches it. "Section 001" alone under "MATH 151" says
    /// nothing about "SCI 205" over "Jane Smith", nor does "Staff" about "SCI 205" over "Robotics Club".</summary>
    bool areAlike(int a, int b)
    {
        int? kind(Row row) => isNumberedSection(row) ? 0 : isTeacher(row) || Has(row.line, """^[A-Z][\w'’-]+, [A-Z][\w.'’-]*$""") ? 1 : row.part == Part.other ? 2 : null;
        if (under(b) is not { } own || kind(own) is not { } first) return false;
        var kinds = linesUnder(a).Select(kind).ToHashSet();
        // "Jane Smith" and "Prof. Chen" are the same, but not where "Choir" stands under the second one, or can.
        return kinds.Contains(first) || first == 2 && kinds.Contains(1) && !haveRooms && !Has(own.line, OtherWords)
            || first == 1 && kinds.Contains(2) && !linesUnder(b).Any(r => kind(r) == 2 || Has(r.line, OtherWords));
    }
    /// <summary>"Olin 173" is a room where the classes are "LAW186" and "CS406", and so is "Music 223" beside "Music 283".</summary>
    bool isWord(int i) => rows[i].bare && Has(rows[i].line, "^[A-Z][a-z]");
    /// <summary>A title over a code, and no line that stands elsewhere too: "Main" is over each room, and "Enrolled" over each class.</summary>
    bool isAlone(Row title) => !Has(title.line, NotYetKnown) && rows.Count(r => r.line == title.line) == 1;
    /// <summary>The kinds of the lines under a code that say something of a class, its dates among them</summary>
    HashSet<int> ownLines(int i)
    {
        var all = classLines(i);
        if (linesUnder(i).Any(r => r.part == Part.dates)) all.Add(11);
        return all;
    }
    bool isAloneOnLine(int i) => rows[i].course?.Range.Length == rows[i].line.Length;
    /// <summary>"Example University" over a list, and again at the head of its next page</summary>
    bool isOfHead(int i) => firstCode is { } first && (i < first - 1 || rows.Take(Math.Max(first - 1, 0)).Any(r => r.line == rows[i].line));
    bool isMarkedLike(int first, int i)
    {
        List<string> marks(int i) => rows[i].last ? [] : [.. rows.Skip(i + 1).TakeWhile(r => r.part == Part.kind && Has(r.line, """\d""") || Has(r.line, InPerson)).Select(r => Replace("""\d+""", r.line, "#"))];
        var own = marks(first);
        return own.SequenceEqual(marks(i)) && (own.Count > 1 || own.Count > 0 && Has(own[0], InPerson));
    }
    /// <summary>"CRN 11938" right over a code, with # for the number</summary>
    string? numberOver(int i)
    {
        if (!(i > 0) || rows[i - 1].last || rows[i - 1].part == Part.course
            || !Has(rows[i - 1].line, """(?i)^\W*(?:(?:crn|(?:class )?(?:nbr|number|no|id)\b\.?|call (?:number|no)\b\.?|class)\W*)?\d{5}\W*$""")) return null;
        return Replace("""\d+""", rows[i - 1].line, "#");
    }
    /// <summary>"Lec" and "CRN: 11938" right under a code</summary>
    List<string> linesOfClass(int i) => rows[i].last ? []
        : [.. rows.Skip(i + 1).TakeWhile(r => r.part == Part.kind || r.part == Part.note && Has(r.line, """\d""") || Has(r.line, isOfClass) && !Has(r.line, CampusName)).Select(r => r.line)];
    /// <summary>A code alone on its line, and right under it the title by which a word list knows the class</summary>
    bool isOverName(int i) => i + 1 < rows.Count && !rows[i].last && rows[i].course != null && isAloneOnLine(i) && rows[i + 1].part == Part.course && rows[i + 1].course == null;
    bool isOverTitle(int i) => i + 1 < rows.Count && !rows[i].last && isAloneOnLine(i) && rows[i + 1].part == Part.other && !isTeacher(rows[i + 1]) && !Has(rows[i + 1].line, NoTitle);

    /// <summary>A bare code under a time is its room, unless what follows is its own. It is a room all the same where other times have theirs
    /// there, under a class with a title, and where the next time has the same.</summary>
    bool isRoom(int i)
    {
        // "HUM 378" over "No meeting times" is a class.
        if (!rows[i].bare || i + 1 < rows.Count && !rows[i].last && Has(rows[i + 1].line, NoTime)) return false;
        if (roomLines.Contains(rows[i].line) && !rows.Any(r => r.part != Part.course && Has(r.line, """(?i)^\W*REC[ -]?\d"""))) return true;     // "REC 262" can be the class
        if (roomsOver && ownsTime(i) && classOver(i) is { } over && rows[over].part == Part.stranger) return true;
        if (head is not { } h)
            return isUnderTime(i) && !rows[i - 1].last && Has(rows[i].line, "^[A-Z][a-z]+ ") && d3From(0).Any(k => isUnderTime(k) && rows[k].part == Part.place && Has(rows[k].line, """^[A-Z][a-z]+ \d{3,4}$"""));
        // "Class Nbr 11938" is over it, as "Class Nbr 10007" is over the first class. Right under a time, a code without such a line is a room.
        if (first == Part.course && firstCode is { } fc0 && numberOver(fc0) is { } number && i != fc0)
        {
            if (numberOver(i) == number) return false;
            if (met && isUnderTime(i) && d3From(0).Count(k => rows[k].part == Part.course && numberOver(k) == number) > 1) return true;
        }
        if (met && isBehindTail(i)) return false;
        if (met && isInTail(i)) return true;
        if (isOneWithRooms && met && firstCode is { } fc1 && (!rows[fc1].bare || hasOwnWords(fc1)) && building(i) != building(fc1) && !hasOwnWords(i)
            && !(titleUnder(i) is { } t1 && !canBePerson(t1)) && !classLines(i).Overlaps(classLines(fc1))) return true;
        // "Tue 14:00", "SCI 205", "PHYS 110"
        if (first == Part.time)
            return !met && !rows[i].last && !rows.Skip(i + 1).Take(1).Any(isNumberedSection)
                && d3From(i + 1).Cast<int?>().FirstOrDefault(k => rows[k!.Value].part != Part.kind && !isTeacher(rows[k.Value]) && !isTitleOfCode(k.Value)) is { } n && rows[n].part == Part.course && !rows[n].bare;
        // Under "3.00", "Fall 2026" or an empty line the next class begins, where it is written like the first one and the rooms of the list are not: "Hall 1130".
        if (roomsOver && met && (rows[i - 1].last || Has(rows[i - 1].line, isOfClass) && !Has(rows[i - 1].line, CampusName)) && firstCode is { } fc2 && style(i) == style(fc2)
            && (areNextClasses || !d3From(0).Any(k => k != i && rows[k].bare && isOverFirst(k)))) return false;
        // So it does with "Teaching and Learning" over "EDUC-325", where "Mechanics" is over "PHYS-333".
        if (roomsOver && met && firstCode is { } fc3 && titleOver(fc3) is { } t3 && isAlone(t3) && titleOver(i) is { } u3 && isAlone(u3) && (!isLikePerson(u3) || areNamesOverCodes)) return false;
        // "Nursing Ethics" over "NUR 310", "Laptop required" and its time, where "Calculus I" is over "MATH 151": no other code comes before the time.
        if (!roomsOver && met && firstCode is { } fc4 && isAloneOnLine(fc4) && isAloneOnLine(i) && titleOver(fc4) is { } t4 && isAlone(t4) && !Has(t4.line, ListWords)
            && titleOver(i) is { } u4 && isAlone(u4) && (!isLikePerson(u4) || areNamesOverCodes) && !Has(u4.line, OtherWords)
            && rows.Skip(i + 1).FirstOrDefault(r => r.part is Part.time or Part.days or Part.course or Part.stranger)?.part is Part.time or Part.days) return false;
        // After an empty line, with the dates or the campus that the first class has under it
        if (roomsOver && met && rows[i - 1].last && firstCode is { } fc5 && ownLines(fc5).Count > 0 && ownLines(fc5).IsSubsetOf(ownLines(i)) && style(i) == style(fc5)) return false;
        // "Face to Face" stands right under it, as under the first class, and so do "Sec 01" and "Class Number: 11938".
        // Right under a time it can be the room of that one, where the others have theirs there: "In Person" is over the next time of the class.
        var isUnderOwnTime = rows[i - 1].part is Part.time or Part.days && isOneWithRooms || rows[i - 1].part is Part.time or Part.days && areRoomsUnderTimes && !meeting.Any(r => Has(r.line, TimelessWords))
            && (isLikeRooms(i) || roomStyles.Count == 0 && areRoomsMarked
                || firstCode is { } fc6 && (hasOwnWords(fc6) || titleUnder(fc6) != null || titleOver(fc6) != null) && !(hasOwnWords(i) || titleUnder(i) != null));
        if (firstCode is { } fc7 && isMarkedLike(fc7, i) && !isUnderOwnTime && !(isBelowTime(i) && codeStyles.Contains(style(i))) && !(areWordsRooms && isWord(i))) return false;
        // Right under a time it can be the room of that one, and what is under it is of the next meeting.
        if (met && firstCode is { } fc8 && i != fc8 && !isUnderTime(i) && isHeldLike(fc8, i) && !(isBelowTime(i) && codeStyles.Contains(style(i)))) return false;
        if (met && firstCode is { } fc9 && style(i) == style(fc9) && linesOfClass(fc9) is { Count: > 1 } lines9
            && lines9.Select(l => Replace("""\d+""", l, "#")).SequenceEqual(linesOfClass(i).Select(l => Replace("""\d+""", l, "#")))
            && linesOfClass(i).Any(line => Has(line, """\d""") && !rows.Take(i).Any(r => r.line == line))) return false;
        // "KIN 216", "Motor Learning" and its time are a class as "MATH 151" and "Calculus I" are, where a word list has only that title.
        var hasRoom = meeting.Any(r => (r.bare || r.part == Part.place && !isTeacher(r)) && Has(r.line, """\d""") && !Has(r.line, isOfClass));
        if (met && areNamesUnderCodes && (isOverName(i) ? hasTimeNext(i + 1) : !roomsOver && (haveTimesNext || hasRoom) && isOverTitle(i) && isAlone(rows[i + 1]))) return false;
        if (roomsOver) return ownsTime(i) && (met || !rows[i - 1].last && !before.Any(r => r.part == Part.place && !isTeacher(r) && !Has(r.line, WholeTerm)));
        if (!met) return areWordsRooms && isWord(i) && under(i)?.part is Part.time or Part.days;
        if (areWordsRooms && isWord(i) && (!isTitled(i) || rows.Count(r => r.line == under(i)?.line) > 1)) return true;
        // The class above has its day over it, and so does this one.
        if (carried != null && rows[i - 1].part == Part.days) return false;
        if (carried == null && codeStyles.Contains(style(i)) && isBelowTime(i)) return true;
        if (hasOwnKind(i)) return false;
        if (!isLikeRooms(i) && firstCode is { } fd && i + 1 < rows.Count && rows[fd + 1].part == Part.dates && rows[i + 1].part == Part.dates && hasTimeNext(i) && !haveRooms
            && (isAloneOnLine(fd) || !isAloneOnLine(i))) return false;
        // "Main Campus" under the time is its place, and over the time of the class.
        var isOnCampus = d3LastRow(i, r => r.part != Part.other && !isTeacher(r)) is { } oc && (Has(oc.line, CampusName) || campuses.Count > 0 && Has(oc.line, OnlineLine));
        // "TBA" over the time is who teaches, and under it the room.
        var isUnknown = !d3Rows(Math.Max(d3Last(i, r => r.part == Part.time), 0), i).Any(r => Has(r.line, NotYetKnown));
        var isRoomed = meeting.LastOrDefault(r => !isTeacher(r) && !Has(r.line, isOfClass + """|^\d{3}$|^[A-Z]0\d$""") && !(isUnknown && Has(r.line, NotYetKnown))) is { } rm && (rm.bare || rm.part == Part.place);
        if (!isOnCampus && !meeting.Any(r => r.time != null ? r.course != null : (r.bare || r.part == Part.place) && !isTeacher(r) && !Has(r.line, isOfClass + """|^\d{3}$|""" + NotYetKnown))
            && isWithout(i)) return true;
        // "NUR 210" over "Main Campus" and "Section 002", where the first class has such a number
        if (!isLikeRooms(i) && isLikeTop(i, hasNumberUnder) && under(i)?.part == Part.place) return false;
        // "NUR 220" over "CRN: 14733" is a class like the first one, which has such a line too. "SCI 113" over "10008" and "Discussion" is the room of the time
        // above, where the last of all is one in that building, someone teaches in both, or the first class has its title beside its code.
        if (classLines(i).Overlaps(topLines) && !(isUnderTime(i) && (isTaughtTwice || isLikeRooms(i) || isUntitled(i))) && !isOverNextNumber(i)) return false;
        var isAfterGap = !roomsApart && (rows[i - 1].last || i > 1 && rows[i - 1].part is Part.kind or Part.note && rows[i - 2].last);
        var isNoClass = isUnderTime(i) && !isApart(i) && (areTaught || isLikeRooms(i));
        if (isTitled(i) && linesUnder(i).Any(isNumberedSection) && (isAfterGap || !isNoClass && under(i)?.part == Part.other && linesUnder(firstCode ?? top).Any(isNumberedSection))) return false;
        // "SCI 205", "Jane Smith" and an empty line: the room of the time above, and who teaches there.
        if (isUnderTime(i) && !rows[i - 1].last && !isOnline(i) && rows.FindIndex(i, r => r.last) is var end and >= 0 && end + 1 < rows.Count
            && !d3Rows(i, end + 2).Any(r => r.part is Part.time or Part.days)) return true;
        // "Dr. Smith" is over the first time and over the second one, and each time has its room under it, also the last.
        if (isUnderTime(i) && !rows[i - 1].last && under(i) is { } who && isTeacher(who) && titleUnder(i) == null && linesUnder(headAt).Any(r => r.line == who.line) && sureRooms.Count > 0
            && d3From(0).All(k => rows[k].part != Part.time || k + 1 < rows.Count && isPlace(k + 1))) return true;
        // Its title stands under it, as under the class above. That can be "General Chemistry 1", but not "3 credits", where the rooms are under the times. The
        // same two lines under another time are a room and who teaches there, unless a time follows both: "KIN 216", "Group Fitness", "2:00 PM" on two days.
        if (isTitled(i) && !isNoClass && !isOverActivity(i) && !isOverNextSection(i) && d3Last(i, r => r.line == h.line) is var above and >= 0
            && (isRoomed && (hasTitle(above) || areAlike(firstCode ?? top, i)) || hasTitle(above) && areAlike(above, i)
                || !roomsOver && isOver(above, [Part.place]) && !Has(rows[above + 1].line, isOfClass) && !Has(rows[above + 1].line, """(?i)^\W*\d[\d.]*\W*(?:credits?|cr|units?|hours?|hrs?|ects|points?|seats?)\b"""))
            && !taught.Any(k => k != i && isUnderTime(k) && rows[k].line == rows[i].line && rows[k + 1].line == rows[i + 1].line
                && !new[] { after(k), after(i) }.All(p => p is Part.time or Part.days))) return false;
        // Two times on one day are two classes, where no time has a room under it.
        if (carried != null && !roomsUnder && ownsTime(i)) return false;
        if (isUnderSection(i) && ownsTime(i) && !d3From(0).Any(k => isUnderSection(k) && isPlace(k) && !ownsNext(k))) return false;
        // "Lecture", "GYM 118" and its time, and then "Lecture", "TECH 173" and its time: the first class has its title, and this has none.
        if (rows[i - 1].part == Part.kind && ownsTime(i) && firstCode is { } fe && (titleUnder(fe) != null || hasOwnWords(fe)) && titleUnder(i) == null && !hasOwnWords(i)
            && d3From(1).Any(k => rows[k].part == Part.place && isNumberedRoom(k) && ownsTime(k) && rows[k - 1].line == rows[i - 1].line)) return true;
        // After an empty line, or where the time above has its room.
        if (isAfterGap || isOnCampus || isRoomed) return !ownsNext(i) && !(isRoomed && hasTimeNext(i));
        return !ownsNext(i) || roomsUnder && isUnderTime(i) && (areRightUnder || roomsUnderNames.Contains(i))
            || (areUnderCredits || !Has(rows[i - 1].line, isOfClass)) && Has(Replace(MeetingWords, Scrub(Replace(code, h.line))), "[A-Za-z]{3}")
            || d3From(i + 1).Cast<int?>().FirstOrDefault(k => rows[k!.Value].part != Part.time && rows[k.Value].part != Part.days) is { } nx && rows[nx].line == rows[i].line && (daysUnder || rows[nx - 1].part != Part.days);
    }

    /// <summary>What stands between a line and the time over it, with "SCI 205" and "Hall 1130" as a room each</summary>
    List<string>? linesOver(int i)
    {
        var time = d3Last(i, r => r.part == Part.time);
        if (time < 0) return null;
        return [.. d3Rows(time + 1, i).Select(r => r.last ? "end" : r.bare || r.part == Part.place && !Has(r.line, isOfClass) ? "room" : r.part == Part.course ? "class"
            : Replace("""\d+""", r.part == Part.days ? "" : r.line, "#"))];
    }
    /// <summary>"Wei Chen" between two times of a class is who teaches, and no club, where another class has a name as many lines under its time.</summary>
    bool isWhoTeaches(int i) =>
        first == Part.course && !rows.Skip(i + 1).TakeWhile(r => r.part is not (Part.time or Part.course or Part.stranger))
                .Any(r => Has(r.line, OtherWords) && !Has(r.line, """\d""") || rows[i].last && r.part is not (Part.days or Part.dates or Part.kind))
            && canBePerson(rows[i]) && !Has(rows[i].line, OtherWords) && !rows[i - 1].last
            && linesOver(i) is { } l && !l.Contains("class") && !l.Contains("end") && namesUnder.Any(n => n.SequenceEqual(l));
    /// <summary>"Lab" right under the second time of a class, where no other time of the class follows: it says what is on then.</summary>
    bool isOfSecondTime(int i)
    {
        if (!(i > 0) || d3LastRow(i, r => r.part != Part.place && !r.bare && r.part != Part.note) is not { } time || rows[i - 1].last || time.part is not (Part.time or Part.days)
            || meeting.Count == 0 || MeetingKind(rows[i].line) is not ("skip" or "tutorial")) return false;
        var times = d3Rows(headAt, i).Count(r => r.part == Part.time);
        var next = d3From(i + 1).Cast<int?>().FirstOrDefault(k => rows[k!.Value].part == Part.time || rows[k.Value].part == Part.stranger
            || rows[k.Value].part == Part.course && (!rows[k.Value].bare || rows[k.Value - 1].last || isTitled(k.Value)));
        return times > 1 && !(next is { } n && rows[n].part == Part.time);
    }
    /// <summary>"Maria Garcia" alone between a time and "TECH 368", which is over the next time. The first class has its title and "Jane Smith" over its room, so another
    /// class would have both.</summary>
    bool isNextTeacher(int i)
    {
        if (!roomsOver || !met || !isLikePerson(rows[i]) || Has(rows[i].line, OtherWords) || rows[i - 1].last || rows[i - 1].part is not (Part.time or Part.days) || !(i + 1 < rows.Count)
            || firstCode is not { } fc) return false;
        var isOverRoom = isPlace(i + 1) && ownsTime(i + 1);
        var own = rows.Skip(fc + 1).TakeWhile(r => r.part == Part.other || r.part == Part.note && Has(r.line, isOfClass)).ToList();
        if (isOverRoom && own.Count == 2 && isLikePerson(own[^1]) && fc + 3 < rows.Count && isPlace(fc + 3)) return true;
        // "NUR 474", "Wei Chen" and the room: so these are names where the title is beside the code, or where the same name stands under another code.
        if (own.Count != 1 || !canBePerson(own[0]) || !canBePerson(rows[i])) return false;
        return Has(Replace(MeetingWords, Scrub(Replace(code, rows[fc].line))), "[A-Za-z]{3}") && (isOverRoom || rows[i + 1].part is Part.time or Part.days)
            || isOverRoom && d3From(1).Any(k => rows[k].line == rows[i].line && rows[k - 1].part == Part.course && !rows[k - 1].bare);
    }
    /// <summary>"Hall 1130" or "Online", then "Jane Smith" and the time of the class: who teaches, and not the next class, where two classes have such lines.</summary>
    bool isBetweenRoomAndTime(int i)
    {
        bool isAside(Row row) => (row.part is Part.kind or Part.dates or Part.note || Has(row.line, isOfClass + "|" + StatusLine)) && !Has(row.line, ModeLine);
        if (!(rows[i].part == Part.other && isLikePerson(rows[i]))) return false;
        var above = d3Last(i, r => !isAside(r));
        if (above < 0 || d3Rows(above, i).Any(r => r.last) || !(rows[above].part == Part.place && !isTeacher(rows[above]) || Has(rows[above].line, NoRoom + "|" + ModeLine))) return false;
        var below = rows.Skip(i + 1).SkipWhile(r => isAside(r) || r.part == Part.note).ToList();
        var isRoomNext = below.Count > 0 && (below[0].part == Part.place && !isTeacher(below[0]) || below[0].bare);     // "Zoom" or "SCI 205" under the name
        return !rows[i].last && below.Skip(isRoomNext ? 1 : 0).FirstOrDefault(r => !isAside(r) && r.part != Part.note)?.part is Part.time or Part.days;
    }
    /// <summary>"Art Appreciation" between "3 credits" and "Boyd 442", which is over a time: the next class of a list with titles only. So is "Organic Chemistry" there
    /// under "Tue/Thu" or under a time.</summary>
    bool isNextTitle(int i)
    {
        if (!roomsOver || !met || head?.course != null) return false;
        var isLikeHead = i + 1 < rows.Count && !rows[i].last && rows[i + 1].part == Part.kind && rows[headAt + 1].part == Part.kind;
        var own = classLines(i);
        var hasSubject = Has(rows[i].line, SubjectNames);
        var isUnderDays = rows[i - 1].part == Part.days && (hasSubject || !isLikePerson(rows[i]) || rows.Take(top).Any(r => r.part == Part.days));
        var isAlone = !d3From(0).Any(k => k != i && rows[k].line == rows[i].line);
        if (!(isUnderDays || isAlone && (Has(rows[i - 1].line, isOfClass) && !Has(rows[i - 1].line, CampusName) || hasSubject || isLikeHead
            || !own.IsSubsetOf([0, 3]) || own.Overlaps(classLines(headAt))))) return false;
        return d3From(i + 1).Cast<int?>().FirstOrDefault(k => rows[k!.Value].part is Part.course or Part.time or Part.stranger && !(rows[k.Value].bare && ownsTime(k.Value))) is { } n && rows[n].part == Part.time;
    }
    /// <summary>"Linear Algebra" over "MATH 387" under a time that comes first, also with "LEC 001" between them. "TECH 1130" under "Cell Biology" and "LEC 001" can be
    /// its room: it is a class where a room stands under it or another one is of a subject this knows, and none where a word list has the title of another class.</summary>
    bool isTitleOver(int i)
    {
        var found = d3From(i + 1).Cast<int?>().FirstOrDefault(k => rows[k!.Value].part is not (Part.other or Part.kind or Part.note));
        if (found is not { } next || rows[next].part != Part.course) return false;
        var kinds = d3Rows(i + 1, next).Where(r => r.part == Part.kind).ToList();
        if (kinds.Count == 0) return true;
        if (rows[next].course is not { } course) return false;
        if (subject(course)) return true;
        if (rows.Any(r => r.part == Part.course && r.course == null)) return false;
        return kinds.All(r => r.isNumber) || next + 1 < rows.Count && !rows[next].last && isPlace(next + 1) || rows.Any(r => r.part == Part.course && r.course is { } c && subject(c));
    }
    // "Calculus I", "SCI 205", "MWF 9:00", and then "Creative Writing" over "SCI 118" and its time: the first class has its room right under its title, so the second
    // is a class of its own, which no word list has.
    bool isOverRoom(int i) => i + 1 < rows.Count && !rows[i].last && rows[i + 1].bare && ownsTime(i + 1);

    string? Slice4()
    {
        // An empty line stands between the times and their rooms.
        roomsApart = d3From(0).Any(k => isUnderTime(k) && rows[k - 1].last && isPlace(k) && !rows[k].bare);
        isUnderLast = true;
        for (var i = rows.Count - 1; i >= 0; i--)
        {
            var row = rows[i];
            if (row.part == Part.course) isUnderLast = true;
            else if (row.part is Part.time or Part.days || row.part == Part.kind && !isNumberedSection(row)) isUnderLast = false;
            else if (isUnderLast && row.part != Part.kind && !Has(row.line, CodeInBrackets) && !likeNamed.Contains(i)) fields.Add(shape(row.line));
        }
        areRoomsLone = fields.Any(f => Has(f, loneRoom));
        // Who teaches stands under a time, so the name under "SCI 205" can't be that of a class.
        isTaughtUnderTime = d3From(0).Any(i =>
        {
            if (!isTeacher(rows[i])) return false;
            var above = d3Last(i, r => r.part is not (Part.place or Part.kind or Part.other or Part.note or Part.dates));
            if (above < 0) return false;
            return rows[above].part == Part.time || rows[above].part == Part.days && above > 0 && rows[above - 1].part == Part.time;
        });
        taught = [.. d3From(0).Where(k => rows[k].bare && isUnderTime(k) && (hasTitle(k) || under(k) is { } u && Has(u.line, StatusLine)))];
        // Someone teaches in two rooms, and the last of all is one. "Enrolled" under the first class is under every class.
        isTaughtTwice = taught.Count > 0 && taught[^1] is var t && !isOnline(t) && !rows.Skip(t).Any(r => r.part == Part.time) && !(under(t) is { } n && isNumberedSection(n))
            && !taught.Any(k => rows[k + 1].line == rows[top + 1].line && !isTeacher(rows[top + 1])
                && !(isLikePerson(rows[top + 1]) && !Has(rows[top + 1].line, """(?i)\b(?:registered|enrolled|wait-?list\w*|open|closed)\b""")))
            && taught.Select(k => rows[k + 1].line).Distinct().Count() < taught.Select(k => rows[k].line).Distinct().Count();
        // "SCI 220" under a time and over the next class, or at the end, can only be a room. Then "SCI 205" is one, and so is "Boyd 210" beside "Olin 1150" where
        // the classes are "MATH151" and "CHEM151".
        sureRooms = [.. d3From(0).Where(k => rows[k].bare && isUnderTime(k) && (k + 1 == rows.Count || rows[k + 1].part == Part.course && !rows[k + 1].bare))];
        buildings = [.. sureRooms.Select(building)];
        firstCode = rows.FindIndex(r => r.part == Part.course) is var fc and >= 0 ? fc : null;
        roomStyles = [.. sureRooms.Select(style)];
        roomStyles.ExceptWith(d3From(0).Where(k => rows[k].part == Part.course && (!rows[k].bare || k == firstCode)).Select(style));
        // "HUMN-114" and "LIB-401" under the times of "PHYS 283" and "PSYC 301", and one of them over the next class or at the end: no class of the list is written so.
        HashSet<string> stylesOfCodes()
        {
            var below = d3From(0).Where(k => rows[k].bare && isBelowTime(k) && k != firstCode).ToList();
            if (!below.Any(i => !(rows.Skip(i + 1).FirstOrDefault(r => r.part is Part.time or Part.days or Part.course or Part.stranger) is { } r) || r.part == Part.course && !r.bare)) return [];
            HashSet<string> styles = [.. below.Select(style)];
            styles.ExceptWith(d3From(0).Where(k => rows[k].part == Part.course && (!rows[k].bare || k == firstCode || !isBelowTime(k))).Select(style));
            return styles;
        }
        codeStyles = stylesOfCodes();
        areTaught = isTaughtTwice || taught.Any(i =>
        {
            if (isOnline(i) || building(i) == building(top) || under(i) is { } u && isNumberedSection(u)
                || under(i) is { } v && v.part == Part.other && Has(v.line, """(?i)\b(?:to|of|in|for|and|the|with|on)\b|&""") && firstCode is { } f && titleUnder(f) != null) return false;   // "NUR 220" over "Pharmacology" is a class where the first one is "NUR 210"
            var next = after(i);
            return next == Part.course || next == Part.stranger || next == null && taught.Count == 1;
        });
        // The classes this is sure of: the first, those of a subject this knows, and those with a line like "CRN 14620" where the first has one
        {
            var sure = d3From(0).Where(k => rows[k].part == Part.course && !rows[k].bare).ToList();
            areTitledUnder = sure.Count > 1 && sure.All(k => titleUnder(k) != null);
        }
        areBothUnknown = d3From(0).Any(k => k > 1 && rows[k - 2].part == Part.time && Has(rows[k - 1].line, NotYetKnown) && Has(rows[k].line, NotYetKnown));
        known = [.. d3From(0).Where(i =>
        {
            if (!(rows[i].part == Part.course && rows[i].bare && firstCode is { } f && i != f)) return rows[i].part == Part.course;
            return !rows[f].bare && !(areTitledUnder && titleUnder(i) == null) && classLines(i).Intersect(classLines(f)).Any(k => k != 3);
        })];
        // What each of them has. Where only names stand under them, or over them, that can be who teaches, and one class can have nobody there.
        if (known.Count < 2)
        {
            common = [];
            foreach (var k in known.Where(i => !linesUnder(i).Any(r => Has(r.line, NoTime))
                && !(after(i) == Part.course && d3From(0).Any(j => rows[j].part == Part.time && classLines(j).Overlaps(classLines(i))))))
                common.UnionWith(beside(k).Intersect([0, 1, 4]));
        }
        else
        {
            common = [.. Enumerable.Range(0, 11)];
            foreach (var one in known.Select(beside).ToList()) common.IntersectWith(one);
            if (known.Select(titleUnder).OfType<Row>().All(isNoTitle)) common.Remove(6);
            if (known.Select(titleOver).OfType<Row>().All(isNoTitle)) common.Remove(7);
        }
        // Under a time of this list, or under who teaches there, stands a room that can be nothing else: the next class follows, or nothing.
        haveRoomsUnder = d3From(0).Any(i =>
            isPlace(i) && !isUntimed(i) && !Has(rows[i].line, isOfClass + "|" + NotYetKnown + "|" + TimelessWords) && after(i) is null or Part.course or Part.stranger
                && (isUnderTime(i) || isNumberedRoom(i) && d3LastRow(i, r => r.part is not (Part.kind or Part.note or Part.other or Part.dates) && !isTeacher(r) && !Has(r.line, NotYetKnown)
                    && !(daysUnder && r.part == Part.days))?.part == Part.time));
        // Who teaches under two times
        underTimes = [.. d3From(1).Where(k => rows[k].part == Part.other && rows[k - 1].part is Part.time or Part.days).GroupBy(k => rows[k].line, StringComparer.Ordinal).Where(g => g.Count() > 1).Select(g => g.Key)];
        // A class of this list has a time under another one, without a room between them. Where each has one time, "JPN 1010" can be a class that lacks its title.
        haveSecondTimes = d3From(0).Any(i =>
        {
            if (rows[i].part != Part.time || EndTime(rows[i].line) == null) return false;
            return d3LastRow(i, r => r.part is not (Part.days or Part.kind or Part.note or Part.dates) && !isTeacher(r) && !underTimes.Contains(r.line) && !Has(r.line, isOfClass + "|" + NotYetKnown))
                is { } r && r.part == Part.time && EndTime(r.line) != null;
        });
        topLines = classLines(top);
        isTopTitled = firstCode is { } ft && beside(ft).Contains(8);
        // "SCI 210" under "3 credits", with the next class or nothing after it: so "SCI 205" there is a room too.
        areUnderCredits = d3From(1).Any(k => isPlace(k) && !Has(rows[k].line, isOfClass) && Has(rows[k - 1].line, isOfClass) && after(k) is null or Part.course or Part.stranger);
        // A room stands under a time and over the next class, or at the end.
        haveRooms = d3From(0).Any(k => isUnderTime(k) && isNumberedRoom(k) && (k + 1 == rows.Count || rows[k + 1].part == Part.course && !rows[k + 1].bare));
        // "MKTM 1541", "ISM 2866" and "RHET 2230", each under a line like "CRN: 14778", are classes, though one more class has such a code over its time.
        underLines = [.. d3From(1).Where(k => rows[k].bare && !isOverFirst(k) && ownsTime(k) && Has(rows[k - 1].line, isOfClass) && !Has(rows[k - 1].line, CampusName))];
        areNextClasses = !isFirstRoomed && underLines.Count > 2 && underLines.Select(building).Distinct().Count() == underLines.Count && d3From(0).Count(k => rows[k].bare && isOverFirst(k)) < 2;
        words = [.. d3From(0).Where(isWord)];
        upper = [.. d3From(0).Where(k => rows[k].part == Part.course && rows[k].course != null && !Has(rows[k].line, "^[A-Z][a-z]"))];
        areWordsRooms = firstCode is { } fw && upper.Contains(fw) && (upper.Count > 1 || words.Count > 1 && words.Select(building).Distinct().Count() == 1);
        // All that looks like a name stands right over a code: these are the titles, and nobody is said to teach.
        areNamesOverCodes = d3From(0).All(k => rows[k].part != Part.other || !isLikePerson(rows[k]) || isOfHead(k) || k + 1 < rows.Count && rows[k + 1].part == Part.course && !rows[k].last
            && rows.Skip(k + 2).FirstOrDefault(r => r.part is Part.time or Part.days or Part.course or Part.stranger && !r.bare)?.part is Part.time or Part.days
            && !(d3Last(k, r => r.part is Part.time or Part.days or Part.course or Part.stranger) is var p and >= 0 && !(rows[p].part != Part.course || rows[p].bare && isUnderTime(p))));
        // A room is right under a time, and the code of the next class follows it, or its title and then its code.
        areRoomsUnderTimes = d3From(0).Any(i =>
            isUnderTime(i) && isPlace(i) && Has(rows[i].line, """\d""") && !Has(rows[i].line, isOfClass)
                && (rows.Skip(i + 1).All(r => r.part is not (Part.time or Part.days or Part.course or Part.stranger) && !Has(r.line, ModeLine)) || rows[i + 1].part == Part.course
                    || rows[i + 1].part == Part.other && i + 2 < rows.Count && rows[i + 2].part == Part.course));
        // "HUM 452", its time, "LIB 308", its next time and "ART 280": one class with a room under each time, right there or after "Enrolled"
        bool oneWithRooms()
        {
            var times = d3From(0).Where(k => rows[k].part == Part.time).ToList();
            var codes = d3From(0).Where(k => rows[k].part == Part.course).ToList();
            bool isNumbered(int i) => linesUnder(i).Any(r => Has(r.line, """\d""") && r.part != Part.dates);
            if (firstCode is not { } f || !codes.Skip(1).All(k => rows[k].bare && !rows[k - 1].last && !(isNumbered(f) && isNumbered(k)))) return false;
            return times.Count > 1 && f < times[0] && rows.LastOrDefault()?.part == Part.course && codes.Count == times.Count + 1
                && times.All(time => rows.Skip(time + 1).FirstOrDefault(r => r.part != Part.days && !Has(r.line, StatusLine))?.part == Part.course);
        }
        isOneWithRooms = oneWithRooms();
        // "OLIN 311" is right under a time, and "In Person" and the next time of the class are under it. So are the codes of classes where one of them is of the subject
        // of the first class.
        areRoomsMarked = firstCode is { } fm && !d3From(0).Any(k => k > fm && isUnderTime(k) && rows[k].part == Part.course && building(k) == building(fm) && isMarkedLike(fm, k));
        areNamesUnderCodes = d3From(0).Any(isOverName) && rows.FindIndex(r => r.part is Part.course or Part.time) is var fo and >= 0 && (isOverName(fo) || isOverTitle(fo));
        haveTimesNext = d3From(0).All(k => !rows[k].bare || hasTimeNext(isOverName(k) ? k + 1 : k));

        // "HUM 462" under "Peace Studies", which a word list has, in a list with its titles over the codes: the class goes by that name, unless the code has a list too.
        if (rows.FindIndex(r => r.part == Part.course) is var mine and >= 0
            && (rows[mine].course == null && mine + 1 < rows.Count && rows[mine + 1].part == Part.course && rows[mine + 1].course != null && !rows[mine].last
                || titleOver(mine) is { } tm && !Has(tm.line, ListWords)))
        {
            ownNames = [.. d3From(1).Where(i =>
                rows[i].part == Part.course && rows[i].course is { } c && !classes.ContainsKey(c.Code) && isAloneOnLine(i) && rows[i - 1].part == Part.course && rows[i - 1].course == null && !rows[i - 1].last)];
        }
        // "Maria Lopez" under a time and over the next class, and the lines between them
        namesUnder = first != Part.course || (firstCode ?? 0) > 0 && rows[(firstCode ?? 1) - 1].part == Part.other ? [] : [.. d3From(0).Where(i =>
            rows[i].part == Part.other && canBePerson(rows[i]) && rows.Skip(i + 1).FirstOrDefault(r => r.part is Part.time or Part.days or Part.course or Part.stranger)?.part is null or Part.course)
            .Select(linesOver).OfType<List<string>>()];
        betweenRoomAndTime = first != Part.course ? [] : [.. d3From(0).Where(isBetweenRoomAndTime)];
        areTaughtUnderRooms = betweenRoomAndTime.Count > 1
            || betweenRoomAndTime.Any(k => canBePerson(rows[k]) && !Has(rows[k].line, OtherWords)) && rows.Count(r => r.part == Part.time) == 1
                && d3From(0).Where(k => rows[k].part == Part.course).Skip(1).All(k => linesUnder(k).Any(r => Has(r.line, NoTime + "|" + NotYetKnown)))
            // "Staff" or "Dr. Park" says who teaches another class.
            || betweenRoomAndTime.Count > 0 && rows.Any(isTeacher) && betweenRoomAndTime.All(i =>
                canBePerson(rows[i]) && !Has(rows[i].line, OtherWords) && !rows.Take(i).Reverse().TakeWhile(r => r.part != Part.course).Any(isTeacher));
        if (roomsOver && rows[top].part == Part.course && rows[top].course == null && isOverRoom(top))
        {
            for (var i = 0; i < rows.Count; i++)
                if (i > top && rows[i].part == Part.other && isOverRoom(i) && rows.Count(r => r.line == rows[i].line) == 1)
                {
                    rows[i].part = Part.stranger;
                    likeNamed.Add(i);
                }
        }
        for (var i = 0; i < rows.Count; i++)
        {
            var row = rows[i] with { };
            var part = isRoom(i) ? Part.place : row.part;
            if (part == Part.time && row.days == 0 && i > 0 && rows[i - 1].part == Part.time && !(first == Part.course && EndTime(row.line) != null && EndTime(rows[i - 1].line) != null))
            {
                // "10:00 AM", then "10:50 AM". Before its class it can also be the next hour of a grid.
                if (first == Part.course) { if (meeting.Count > 0) meeting.Add(row); }
                else if (isGrid) head = row;
                else if (inPairs) { if (head != null) head.line += "\t" + row.line; }
                else head = null;
            }
            else if (part == first)
            {
                end();
                // Days over a class are for every class under them. The five days over a grid are not. After a day comes an empty line when nothing is on.
                var over = before.Where(r => r.part == Part.days).ToList();
                if (over.Count > 1 && over.SkipLast(1).All(r => r.last)) over = [.. over.TakeLast(1)];
                if (over.Count > 1 && over.FindLastIndex(hasDate) is var at and >= 0)
                {
                    // "Monday", then "14 Sept", or the other way round. "Mon, Sep 14" over "Tue, Sep 15" had nothing on, and one date over a week says when the page
                    // was printed.
                    List<int> named = at + 2 == over.Count ? [.. WeekdaySpans(over[at + 1].line).SelectMany(s => s.Days)] : [];
                    int? day = ExplicitDate(over[at].line, start) is { } d ? (int)d.DayOfWeek + 1 : null;
                    if (at + 1 == over.Count || isByDate && named.Count == 1 && (named[0] == day || rows.Count(hasDate) > 1)) over = [over[at]];
                    else over.RemoveRange(0, at + 1);
                }
                // Each day has its heading, and nothing is on at the ones before this.
                if (over.Count > 1 && isWeek && !over.Any(hasDate) && order(over).Zip(order(over).Skip(1)).All(p => p.Second - p.First == 1)) over = [.. over.TakeLast(1)];
                if (over.Count > 0)
                {
                    carried = null;
                    if (over.Count == 1 && WeekdaySpans(over[0].line, alone: false).Count < 4)
                    {
                        var line = over[0].line;
                        List<int> letters = areLetters && WeekdaySpans(line, alone: false).Count == 0 && ExplicitDate(line, start) == null ? [.. WeekdaySpans(line).SelectMany(s => s.Days)] : [];
                        carried = MeetingKind(line) == null ? "" : FirstMatch(MeetingWords, line)?[0] ?? "";
                        // "F" alone is a day here, and would be no heading for what reads these lines.
                        var names = new List<string>();
                        foreach (var day in letters)
                            foreach (var w in WeekdayNames)
                                if (w.Item2 == day)
                                {
                                    names.Add(w.Item1[..1].ToUpperInvariant() + w.Item1[1..].ToLowerInvariant());
                                    break;
                                }
                        @out.Add(letters.Count == 0 || letters.Count > 3 ? Replace(MeetingWords, line).Trim(' ', '\t', ':', '-', '–') : string.Join(", ", names));
                    }
                }
                if (kindsOver && i > 0 && rows[i - 1].part == Part.kind) kindOver = rows[i - 1].line;
                else if (first == Part.time) kindOver = "";
                head = row; headAt = i; before = []; met = false;
                // Under it, where every time of this class has one. "Section 001" over a time is none.
                bool open = false, each = true;
                string? lastKind = null;
                var stop = d3From(i + 1).Cast<int?>().FirstOrDefault(k => rows[k!.Value].part == Part.stranger
                    || rows[k.Value].part == Part.course && !isInTail(k.Value) && (!rows[k.Value].bare || isOver(k.Value, [Part.time, Part.days]) && !(roomsOver && ownsTime(k.Value)))) ?? rows.Count;
                for (var k = i + 1; k < stop; k++)
                {
                    if (isOfNext(k)) continue;
                    var other = rows[k];
                    if (other.part == Part.time) open = true;
                    else if (other.part == Part.kind && (open || !Has(other.line, """^Section \d{2,3}$""")))
                    {
                        var isLecture = Has(other.line, """(?i)^\W*lec(?:ture)?\b""");
                        each = each && (open || isLecture && lastKind == "lecture"); open = false; lastKind = isLecture ? "lecture" : null;
                    }
                }
                kindUnder = !kindsOver && (first == Part.time || each && !open);
            }
            else if (part is Part.time or Part.course)
            {
                // "World History", "MWF", "9:00 AM": the days of a class this can't read are not those of the next.
                if (head == null && row.part == Part.time && i > 0 && rows[i - 1].part == Part.days && d3LastRow(i - 1, r => r.part is not (Part.kind or Part.note))?.part == Part.other) before = [];
                if (head == null) continue;
                // The room of the class under a time, unless it has days of its own.
                if (first == Part.time && met && row.days == 0)
                {
                    if (row.bare) meeting.Add(row);
                    else { end(); head = null; }
                    continue;
                }
                end();
                // The room comes last: "TECH 144 Lecture" reads like a class.
                meeting = [.. before.Where(r => !r.bare && r.part != Part.place), row, .. before.Where(r => r.bare || r.part == Part.place)];
                before = []; met = true;
            }
            else if (part == Part.days && daysUnder && meeting.LastOrDefault(r => r.part is not (Part.place or Part.dates) && !r.bare)?.part == Part.time && !meeting.Any(r => r.days > 0 && r.part != Part.dates))
            {
                var at = meeting.FindLastIndex(r => r.part == Part.time);
                meeting.Insert((at >= 0 ? at : meeting.Count - 1) + 1, row);     // and not behind the room that stands over it
            }
            else if (part == Part.days && daysUnder && head == null && d3LastRow(i, r => r.part is Part.days or Part.time)?.part == Part.time) { }     // of a class this can't read
            else if (part == Part.days)
            {
                end();
                if (i > 0 && (rows[i - 1].part == Part.other && !Has(rows[i - 1].line, StatusLine) || rows[i - 1].part == Part.stranger)) before = [];
                else if (i > 0 && rows[i - 1].part == Part.other) before.RemoveAll(r => r.part == Part.other);
                // "F", "Work", "3:00 PM", "Library": the next day is not on Friday.
                if (head == null && d3LastRow(i, r => r.part is Part.days or Part.time)?.part == Part.time) before.RemoveAll(r => r.part is Part.days or Part.place);
                before.Add(row);
            }
            else if (part == Part.kind && (kindUnder || first == Part.time && Has(row.line, """^Section \d{2,3}$""")) && meeting.Count > 0 && !isOfNext(i)) meeting.Add(row);
            else if (part == Part.kind && first == Part.course && !kindsOver && isOfSecondTime(i))
            {
                meeting.RemoveAll(r => r.part == Part.kind && MeetingKind(r.line) == "lecture");     // "LEC 003" is of the time above
                meeting.Add(row);
            }
            else if (part == Part.kind)
            {
                end();
                // "LEC 001" at the end of a lecture, and then "Lab": the first says nothing of the time under both.
                if (MeetingKind(row.line) is { } kind && before.Where(r => r.part == Part.kind).Select(r => r.line).Any(l => MeetingKind(l) is { } k && k != kind)) before.RemoveAll(r => r.part == Part.kind);
                before.Add(row);
            }
            else if (part == Part.place && (roomsOver && !isTeacher(row) || pairedRooms.Contains(i) && !eitherRooms.Contains(i))) { end(); before.Add(row); }
            else if (part is Part.place or Part.dates) { if (meeting.Count == 0) before.Add(row); else meeting.Add(row); }
            else if (part == Part.other && first == Part.course && !met && MeetingKind(row.line) == "skip" && !Has(row.line, WithLab)) before.Add(row);   // "Office Hours", and then their time
            else if (part == Part.other && first == Part.course && (isNextTeacher(i) || areTaughtUnderRooms && !met && isBetweenRoomAndTime(i)
                || Has(row.line, NotYetKnown + "|" + StatusLine + """|(?-i)^[A-Z]$|(?i)^\W*main\W*$""") || !met && isTitleOfCode(i))) { }
            else if (part == Part.other && first == Part.course && head != null && d3Rows(headAt, i).Any(r => r.line == row.line)) { }     // who teaches both times
            else if (part == Part.other && met && isWhoTeaches(i)) { }
            else if (part == Part.other && first == Part.course && isNextTitle(i))
            {
                rows[i].part = Part.stranger; end(); head = null; before = [.. before.Where(r => r.part == Part.days)]; met = false;
            }
            // Its title, or who teaches it. After "Online" the next name with a time is another class, and so is one under a time.
            else if (part == Part.other && first == Part.course && (!met && !(head is { } h ? before.Prepend(h) : before).Any(r => !r.isOutside
                    && Has(Replace("""(?i)\b(?:room|rm|location|where|building|instructor|professor)\W{1,3}tb[ad]\b""", r.line), TimelessWords))
                || rows.Skip(i + 1).FirstOrDefault(r => r.part is Part.course or Part.time or Part.stranger)?.part != Part.time)) { }
            else if (part == Part.other && first == Part.time && (met || isTitleOver(i))) { }
            // "200 Level" between "HPE 2263" and "BOYD 139", under their time: it parts the class and its room.
            else if (part == Part.note && first == Part.time && met && Has(row.line, """^[1-9]00\b""") && Has(row.line, AsideLine) && i + 1 < rows.Count && rows[i + 1].bare
                && meeting.Count(r => r.part == Part.course) == 1) meeting.Add(row);
            else if (part == Part.note) { }
            else if (part is Part.stranger or Part.other && first == Part.course && isField(i)) { }
            else if (part is Part.stranger or Part.other) { end(); head = null; before = [.. before.Where(r => r.part == Part.days)]; met = false; }
        }
        end();
        return found ? string.Join("\n", @out) : text;
    }
}

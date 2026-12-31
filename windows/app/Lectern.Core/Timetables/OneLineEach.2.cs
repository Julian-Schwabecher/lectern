// `oneLineEach`, second part: whether a code is a class or the room of one. See OneLineEach.1.cs.
using System.Globalization;
using static Lectern.Core.TimetableText;

namespace Lectern.Core;

internal sealed partial class OneLineEach
{
    bool areBetweenTimes;
    HashSet<int> codesOverNames = [];
    HashSet<string> signs = [], others = [];
    List<int> same = [], codesUnderTitles = [], campuses = [], codes = [], titled = [], underCodes = [];
    HashSet<int> ownCodes = [], pairedRooms = [], eitherRooms = [], someone = [];
    bool areRoomsOfCampus, isFirstRoomOver, isCampusOverEach, haveNoRooms;
    int top;
    Part first;
    string numbered = "";
    bool areNumbered, isFirstOver, isTopUnderTitle, areCodesTogether, areTailsRoomed, areNamesUnderEach;
    List<string> tail = [];

    bool isAloneOver(int i) => i + 1 < rows.Count && !rows[i].last && rows[i].part == Part.course && rows[i].course?.Range.Length == rows[i].line.Length;

    // "KIN-216" is written like the classes this knows, and "SCI 205" isn't. Over a room no time follows, but a room can be written like that too.
    string sign(int i) => FirstMatch("""^[A-Za-z]+([ -]?)\d""", rows[i].line)?[1] ?? "?";

    /// <summary>Its time or its days come next, after its title, its section, "TBA" or "3 credits".</summary>
    bool hasTimeNext(int i) =>
        rows.Skip(i + 1).FirstOrDefault(r => r.part is not (Part.other or Part.kind or Part.dates or Part.note) && !isTeacher(r) && !Has(r.line, isOfClass + "|" + NotYetKnown + """|^\d+$"""))
            is { part: Part.time or Part.days };

    /// <summary>What comes after a line, but not the title of a class or who teaches it</summary>
    Row? next(int i) => rows.Skip(i + 1).FirstOrDefault(r => r.part != Part.other && !isTeacher(r));

    /// <summary>The next class is under this line. Where the times come first, "EDUC135" can be the room of the class over it.</summary>
    bool isOverClass(int i)
    {
        var at = rows.FindIndex(i + 1, r => r.part != Part.other && !isTeacher(r));
        if (!(at >= 0 && rows[at].part == Part.course)) return false;
        return !timeLeads || !rows[at].bare && !glued.Contains(at);
    }

    /// <summary>"NUR 172" under "Campus: Main", with which the class above ends, is the next class: an empty line is over it, or its title and then its time are under it, as
    /// under the first class.</summary>
    bool isNextClass(int i)
    {
        if (!hasTimeNext(i)) return false;
        var top = rows.FindIndex(r => r.part == Part.course);
        if (top < 0) return false;
        return rows[i - 1].last || i + 2 < rows.Count && rows.Count(r => r.line == rows[i + 1].line) < 2
            && new[] { top, i }.All(k => k + 2 < rows.Count && rows[k + 1].part == Part.other && !isTeacher(rows[k + 1]) && rows[k + 2].part is Part.time or Part.days);
    }

    // "Aug 21, 2026 at 10:32 AM" beside times on weekdays says when the page was printed or the mail was sent.
    bool isStamp(Row row) => row.part == Part.time && EndTime(row.line) == null && ExplicitDate(row.line, start) != null;

    string title(int i) => WithoutSection(areNumbered ? Replace(numbered, rows[i].line) : rows[i].line);
    bool isTeacher(Row row) => row.part == Part.place && Has(row.line, TeacherWords);
    bool isPlace(int i) => rows[i].bare || rows[i].part == Part.place && !isTeacher(rows[i]);

    string look(Row row) =>
        Has(row.line, NotYetKnown) ? "TBA" : row.part == Part.course || row.part == Part.place && !isTeacher(row) && !Has(row.line, isOfClass) ? "room" : row.part == Part.other || isTeacher(row) ? "other"
            : row.part is Part.days or Part.dates ? row.part.ToString() : Replace("""\d+""", row.line, "#");

    /// <summary>"Motor Learning" under a code</summary>
    bool hasOwnTitle(int i) => i + 1 < rows.Count && !rows[i].last && rows[i + 1].part == Part.other && !Has(rows[i + 1].line, StatusLine);

    /// <summary>Behind the same lines under another time the next class begins, with its title over it where the first class has one.</summary>
    bool isBehindTail(int i)
    {
        if (tail.Count == 0) return false;
        var time = d2LastIndex(i, r => r.part == Part.time);
        var own = rows.FindIndex(r => r.part == Part.course);
        if (time < 0 || own < 0) return false;
        var under = d2Rows(time + 1, i).Select(look).ToList();
        // Where the last time has no room, "SCI 205" behind the same lines can be the room of this one, but not with "Conflict and Peace" under it, as "Nursing Ethics" is under the first class.
        return under.SequenceEqual(tail) && (tail.Contains("room") || !tail.All(t => t is "other" or "days" or "dates") && hasOwnTitle(own) && hasOwnTitle(i))
            || isTopUnderTitle && rows[i - 1].part == Part.other && !rows[i - 1].last && under.SkipLast(1).SequenceEqual(tail);
    }

    /// <summary>"SCI 205" in such lines, with the next class behind them, or the next time where "In Person" is under the rooms only</summary>
    bool isInTail(int i)
    {
        if (!tail.Contains("room")) return false;
        var time = d2LastIndex(i, r => r.part == Part.time);
        if (!(time >= 0 && i - time <= tail.Count && tail[i - time - 1] == "room")) return false;
        var next = time + 1 + tail.Count;
        if (!(next < rows.Count && d2Rows(time + 1, next).Select(look).SequenceEqual(tail) && !d2Rows(time + 1, next - 1).Any(r => r.last))) return false;
        if (rows[next].part == Part.course || isTopUnderTitle && rows[next].part == Part.other && next + 1 < rows.Count && rows[next + 1].part == Part.course) return true;
        var own = rows.FindIndex(r => r.part == Part.course);
        var first = rows.FindIndex(r => r.part == Part.time);
        if (!(own >= 0 && first >= 0 && own < first)) return false;
        var over = d2Rows(own + 1, first).Select(look).Where(w => w != "days").ToList();
        var rest = tail.Skip(i - time).ToList();
        if (!(over.Count == 0 || !(rest.Count >= over.Count && rest.Take(over.Count).SequenceEqual(over)))) return false;   // "Main Campus" under this code as under the first one
        var marks = (areCodesTogether && rows[next].part is Part.time or Part.days ? tail : rest).Where(w => w is not ("room" or "other" or "days" or "dates")).ToHashSet();
        if (marks.Count == 0) return false;
        return !marks.Overlaps(d2Rows(own + 1, first).Select(look)) && rows.Skip(next).FirstOrDefault(r => r.part is Part.time or Part.days or Part.course or Part.stranger) is { part: Part.time or Part.days };
    }

    bool isNamedTeacher(Row row) => isTeacher(row) && !Has(row.line, NotYetKnown);
    bool isSomeone(int i) => someone.Contains(i) && !rows[i - 1].last && (someone.Any(k => rows[k].line != rows[i].line) || rows.Any(isNamedTeacher));

    string? Slice2()
    {
        // "TECH205" between "TuTh 1:00 PM" and "Th 3:30 PM" is the room of one of them, where two such codes can only be rooms, between a class and its time or under a
        // time and over a class, or where one of these is in the same building. With a title under it, it is a class.
        bool computeBetween()
        {
            if (timeLeads) return false;
            var own = rows.FindIndex(r => r.part == Part.course);
            if (own < 0 || glued.Contains(own)) return false;
            static bool isMarked(Row row) => row.part is Part.time or Part.days or Part.course or Part.stranger;
            string letters(int i) => string.Concat((rows[i].course?.Code ?? "").TakeWhile(char.IsLetter));
            bool hasName(int i) => rows.Skip(i + 1).TakeWhile(r => !isMarked(r)).Any(r => r.part == Part.other && !Has(r.line, StatusLine));
            // The lines over a code up to the mark above it, and those under it: "Section 008" and "3 credits" as "# #"
            List<List<string>> around(int i)
            {
                static List<string> kinds(IEnumerable<Row> some) => some.Select(r => r.part == Part.other ? "other" : Replace("""\d+""", r.line, "#")).ToList();
                return [kinds(rows.Take(i).Reverse().TakeWhile(r => !isMarked(r))), kinds(rows.Skip(i + 1).TakeWhile(r => !isMarked(r)))];
            }
            // "LEC 003" under a code
            string? lecture(int i) => rows.Skip(i + 1).TakeWhile(r => !isMarked(r)).FirstOrDefault(r => Has(r.line, """(?i)^\W*lec(?:ture)?\W*\d+\W*$"""))?.line;
            List<string> lectures = lecture(own) == null ? [] : Enumerable.Range(0, rows.Count).Where(k => rows[k].part == Part.course && !glued.Contains(k)).Select(lecture).OfType<string>().ToList();
            // "Choir Practice" or "Media and Society", and no name
            bool isTitle(Row row) => row.part == Part.other && Has(row.line, "[A-Za-z]{3}") && !Has(row.line, StatusLine) && (!Has(row.line, PersonLine) || Has(row.line, OtherWords + "|" + SubjectNames)) && rows.Count(r => r.line == row.line) < 2;
            // The first class has a line over it, and no title under it.
            var areTitlesOver = own > 0 && !isMarked(rows[own - 1]) && !rows[own - 1].last && !rows.Skip(own + 1).TakeWhile(r => !isMarked(r)).Any(isTitle);
            List<int> sure = [], between = [];
            for (var i = 1; i < rows.Count; i++)
            {
                if (!(glued.Contains(i) || rows[i].part == Part.place && Has(rows[i].line, """^[A-Za-z]+\d+$"""))) continue;     // "GYM118" as well
                var code = d2LastIndex(i, isMarked);
                if (code < 0) return false;
                var above = rows[code].part;
                var next = rows.FindIndex(i + 1, isMarked);
                var isUnderTime = above is Part.time or Part.days;
                var isTimeNext = next >= 0 && rows[next].part is Part.time or Part.days;
                // The classes have "LEC 001", "LEC 002" and "LEC 004" under them, and this one "LEC 003". Its dates stand under a class as well as under the code above.
                var below = d2Rows(i + 1, next >= 0 ? next : rows.Count);
                if (glued.Contains(i) && (!isUnderTime && below.Any(r => r.part == Part.dates) && d2Rows(code, i).Any(r => r.part == Part.dates)
                    || lectures.Count > 1 && lectures.Distinct().Count() == lectures.Count && lecture(i) is { } mine && !lectures.Contains(mine))) return false;
                // With "Public Health" under it, its title, it is no example of a room. Right over the next code that can be the title of the next class.
                var isTitled = below.Any(isTitle) && !(areTitlesOver && next >= 0 && rows[next].part == Part.course && !below.SkipLast(1).Any(isTitle));
                if (isUnderTime ? !(next >= 0) || rows[next].part == Part.course && !glued.Contains(next) : above == Part.course && !glued.Contains(code) && isTimeNext) { if (!isTitled) sure.Add(i); }
                else if (isUnderTime && isTimeNext)
                {
                    // "Choir Practice" over it is what is on there, and "Media and Society" the title of a class.
                    if (d2Rows(code + 1, i).Any(row =>
                        row.part == Part.other && !Has(row.line, StatusLine) && (!Has(row.line, PersonLine) || Has(row.line, OtherWords + "|" + SubjectNames))
                            && (Has(row.line, OtherWords + "|" + SubjectNames) || rows.Count(r => r.line == row.line) < 2))) return false;
                    between.Add(i);
                }
                else if (glued.Contains(i)) return false;
            }
            return between.Any(glued.Contains) && between.All(i =>
                (sure.Count > 1 || sure.Any(k => letters(k) == letters(i) || around(k).Zip(around(i)).Any(z => z.First.Count > 0 && z.First.SequenceEqual(z.Second)))) && (!hasName(i) || sure.Any(hasName)));
        }
        areBetweenTimes = computeBetween();
        bool isGluedRoom(int i)
        {
            if (!(i > 0)) return false;
            var next = below(i);
            var above = d2LastIndex(i, r => !isBeside(r)) is var a && a >= 0 ? a : 0;
            if (isSecondRoom && rows[i - 1].part == Part.time && i + 1 < rows.Count && rows[i + 1].part == Part.time) return true;
            // "Robotics Club" and "SCI205" under a time that comes first, where other classes have such rooms
            if (timeLeads && i > 1 && rows[i - 1].part == Part.other && rows[i - 2].part is Part.time or Part.days && (i + 1 == past || rows[i + 1].part is Part.days or Part.time)
                && glued.Any(k => k > 0 && isUnlike(d2LastIndex(k, r => r.part != Part.other && !isTeacher(r)) is var u && u >= 0 ? u : 0))) return true;
            return isUnder(i) && (next >= past || rows[next].part == Part.days ? !timeLeads : isUnlike(next) && !(timeLeads && rows[next].bare)) || isUnlike(above) && isRightOver(i);
        }
        if (glued.Count > 0 && (areBetweenTimes || !areClasses && (arePairs || glued.All(isGluedRoom)))) foreach (var i in glued) rows[i].bare = true;
        // "MKTM 314" over "Consumer Behavior", which a word list has, is the code of that class where the first one is a code over its title as well.
        codesOverNames = Enumerable.Range(0, rows.Count).Where(i => isAloneOver(i) && rows[i + 1].part == Part.course && rows[i + 1].course == null).ToHashSet();
        if (rows.FindIndex(r => r.part is Part.course or Part.time) is var lead && lead >= 0 && isAloneOver(lead)
            && (codesOverNames.Contains(lead) || rows[lead + 1].part == Part.other && !isTeacher(rows[lead + 1]) && !Has(rows[lead + 1].line, NoTitle)))
            foreach (var i in codesOverNames) rows[i].bare = false;
        signs = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.course && !rows[i].bare && rows[i].course is { } c && subject(c)).Select(sign).ToHashSet();
        // Of classes that this doesn't know, the first one says how they are written beside rooms like "SCI205".
        if (signs.Count == 0 && !timeLeads && rows.FindIndex(r => r.part == Part.course) is var head && head >= 0 && rows[head].bare && isUnlike(head)
            && (glued.Any(k => rows[k].bare) || sign(head) == "-" && rows.Any(r => r.bare && Has(r.line, "^[A-Za-z]+ ")))) signs = [sign(head)];
        others = Enumerable.Range(0, rows.Count).Where(i => rows[i].bare).Select(sign).ToHashSet();
        same = Enumerable.Range(0, rows.Count).Where(i => rows[i].bare && signs.Contains(sign(i)) && rows.Take(i).LastOrDefault(r => r.part == Part.time || r.part == Part.course && !r.bare)?.part != Part.course).ToList();
        if (signs.Count == 1 && !others.IsSubsetOf(signs) && (timeLeads || same.All(i => hasTimeNext(i) && rows[i].course?.Range.Length == rows[i].line.Length))) foreach (var i in same) rows[i].bare = false;
        // "Motor Learning", "KIN 216", "F 9:00" where a word list has the title: "KIN 216" can be a room. It is the code of the class where the rooms stand under the
        // times, "Online" and "Hall 1130", where another title has a code that this knows under it, or where "Registered" or "3 credits" is under each code.
        codesUnderTitles = Enumerable.Range(0, rows.Count).Skip(1).Where(i => rows[i].bare && !rows[i - 1].last && (rows[i - 1].part == Part.other || rows[i - 1].part == Part.course && rows[i - 1].course == null) && hasTimeNext(i)).ToList();
        if (!timeLeads && rows.FindIndex(r => r.part == Part.course) is var named1 && named1 >= 0 && rows[named1].course == null && codesUnderTitles.Count > 0 && codesUnderTitles[0] == named1 + 1)
        {
            var blocks = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.time).Select(time =>
                d2Rows(time + 1, Math.Max(time + 1, codesUnderTitles.FindIndex(k => k > time) is var n && n >= 0 ? codesUnderTitles[n] - 1 : rows.Count))).ToList();
            bool isRoomLine(Row row) => (row.bare || row.part == Part.place && !isTeacher(row) && IsRoomLike(row.line) && !Has(row.line, isOfClass)) && Has(row.line, """\d""");
            var areRoomsUnder = blocks.Any(b => b.Any(isRoomLine)) && blocks.All(b => b.Any(r => isRoomLine(r) || Has(r.line, NoRoom)))
                || rows.All(row => row.part != Part.time || row.time is { } t && Has(row.line[t.Range.End..], """[A-Za-z]{2}.*\d|""" + WhereWords));
            var isKnownAmong = Enumerable.Range(0, rows.Count).Skip(1).Any(i => rows[i].course is { } c && subject(c) && rows[i].part == Part.course && !rows[i - 1].last && rows[i - 1].part == Part.other && hasTimeNext(i));
            var areOfClass = codesUnderTitles.All(i =>
                rows.Skip(i + 1).TakeWhile(r => r.part is not (Part.time or Part.days)).Any(r => Has(r.line, StatusLine) || Has(r.line, isOfClass) && !Has(r.line, CampusName) || r.part == Part.kind && Has(r.line, """\d""")));
            if (areRoomsUnder || isKnownAmong || areOfClass) foreach (var i in codesUnderTitles) { rows[i].bare = false; ownCodes.Add(i); }
        }
        if (rows.FindIndex(r => r.part == Part.course) is var bareFirst && bareFirst >= 0 && rows[bareFirst].bare && !timeLeads)
        {
            string letters(int i) => string.Concat((rows[i].course?.Code ?? "").TakeWhile(char.IsLetter));
            var alikeCodes = Enumerable.Range(0, rows.Count).Where(i => rows[i].bare && letters(i) == letters(bareFirst)).ToList();
            var timed = alikeCodes.Where(hasTimeNext).ToList();
            var areAlone = alikeCodes.All(i => d2LastIndex(i, r => r.part is Part.course or Part.stranger or Part.time) is var at && (at < 0 || rows[at].part == Part.time || alikeCodes.Contains(at)));
            if (areAlone && timed.Select(k => rows[k].line).Distinct().Count() > 2
                && alikeCodes.All(i => timed.Contains(i) || rows.Skip(i + 1).FirstOrDefault(r => r.part is Part.time or Part.days or Part.course or Part.stranger)?.part is null or Part.time or Part.days))
                foreach (var i in alikeCodes) rows[i].bare = false;
        }
        // "Main Campus" and then "SCI 205" under each time: the room of that campus. There are more codes than times and one is over the next class, so they
        // are not all classes.
        campuses = Enumerable.Range(0, rows.Count).SkipWhile(i => rows[i].part is not (Part.course or Part.time)).Where(i => rows[i].part == Part.place && Has(rows[i].line, CampusName)).ToList();
        areRoomsOfCampus = campuses.All(i => i + 2 >= rows.Count || rows[i + 2].part is Part.time or Part.days);
        // "LAW 449", "Business Law", "MH 401" and its time: the rooms of this list are over the times.
        var mark = rows.FindIndex(r => r.part is Part.course or Part.time);
        isFirstRoomOver = mark >= 0 && rows[mark].part == Part.course
            && Enumerable.Range(mark + 1, rows.Skip(mark + 1).TakeWhile(r => r.part != Part.time).Count()).Any(k => rows[k].bare && !Has(rows[k - 1].line, CampusName));
        // "Campus: Main" is over the code of the first class, and not under the last time: it is over the code of each.
        isCampusOverEach = mark >= 0 && mark > 0 && rows[mark].part == Part.course && Has(rows[mark - 1].line, CampusName) && campuses.Count < rows.Count(r => r.part == Part.time)
            && !rows.Skip(d2LastIndex(rows.Count, r => r.part == Part.time) is var lt && lt >= 0 ? lt : mark).Any(r => Has(r.line, CampusName));
        if (campuses.Count > 1 && !isFirstRoomOver && !isCampusOverEach && rows.Count(r => r.part == Part.course) > rows.Count(r => r.part == Part.time)
            && campuses.Any(i => i + 1 < rows.Count && isOverClass(i + 1) || !timeLeads && areRoomsOfCampus && i + 2 == rows.Count)
            && campuses.All(i => i + 1 < rows.Count && (rows[i + 1].bare || glued.Contains(i + 1) || rows[i + 1].part == Part.place && Has(rows[i + 1].line, """\d"""))))
        {
            foreach (var i in campuses) if (!isNextClass(i + 1)) { rows[i + 1].part = Part.place; rows[i + 1].bare = false; }
        }
        // "Schedule for CS 101 students", or "CS 1331" alone, over the line with its title
        for (var i = 0; i < rows.Count - 1; i++)
            if (rows[i].part == Part.course && rows[i + 1].part == Part.course && rows[i].course is { } c && c.Code == rows[i + 1].course?.Code) rows[i].part = Part.note;
        if (rows.Any(r => r.part == Part.time && !isStamp(r) && WeekdaySpans(r.line).Count > 0)) foreach (var r in rows) if (isStamp(r)) r.part = Part.note;
        // The clock of a screenshot stands over everything. The times of the list say more, or it ends with one, as no list does whose times are first.
        if (rows.FindIndex(r => r.part is Part.course or Part.stranger or Part.time or Part.days) is var clock && clock >= 0 && rows[clock].part == Part.time && rows[clock].days == 0 && EndTime(rows[clock].line) == null
            && rows.Skip(clock + 1).Where(r => r.part == Part.time).ToList() is { Count: > 0 } later
            && (later.All(r => r.days > 0 || EndTime(r.line) != null) || rows.LastOrDefault(r => r.part is not (Part.place or Part.kind))?.part == Part.time)) rows[clock].part = Part.other;
        // "Calculus II", "Olin 205", "10:00-10:50", "Organic Chemistry", "Olin 205": the same code under two titles is a room, and so are the others, unless the
        // times have their rooms elsewhere.
        codes = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.course).ToList();
        haveNoRooms = !rows.Any(row =>
            row.part == Part.place && !isTeacher(row) && Has(row.line, """\d""") && !Has(row.line, isOfClass)
                || row.part == Part.time && row.time is { } t && Has(row.line[t.Range.End..], """[A-Za-z]{2}.*\d|""" + WhereWords));
        if (haveNoRooms && codes.All(i => rows[i].bare && i > 0 && rows[i - 1].part == Part.other && !rows[i - 1].last && !Has(rows[i - 1].line, NotYetKnown))
            && codes.GroupBy(i => rows[i].line).Any(g => g.Select(i => string.Concat(rows[i - 1].line.TakeWhile(char.IsLetter))).Distinct().Count() > 1 && g.Any(i => Has(rows[i - 1].line, SubjectNames))))
        {
            foreach (var i in codes) { rows[i].part = Part.place; rows[i].bare = false; }
        }
        top = rows.FindIndex(r => r.part is Part.course or Part.time);
        if (top < 0) return text;
        first = rows[top].part;
        // "English Section 1" is a class where "Calculus Section 2" is one, and no heading over the list.
        numbered = """(?i)\b(?:section|sec|group)\.? \d{1,3}$""";
        areNumbered = rows.Any(r => r.part == Part.course && r.course == null && Has(r.line, numbered));
        // "Section 2 of 3" or "Registered: 3 classes" over the first class. "Calculus, 3 credits" right over the first time is a class itself.
        for (var i = 0; i < top; i++)
            if (rows[i].part == Part.place && !IsRoomLike(rows[i].line)
                && (first == Part.course || i + 1 < top || Has(title(i), ListWords) || !Has(Replace("""(?i)\b(?:registered|enrolled|total|credits?|units?|hours?|weeks?|page|seats?|level|status)\b""", rows[i].line), "[A-Za-z]{4}"))) rows[i].part = Part.note;
        // "EDUC 110", "Jane Smith", "Boyd 223" and its time, and then "KIN 216", "TBA", "Boyd 881" and its time: this is who teaches there, and a class.
        if (first == Part.course && rows.FindIndex(top, r => r.part == Part.time) is var at1 && at1 >= 0 && at1 > top + 1 && rows[top + 1].part == Part.other && Has(rows[top + 1].line, PersonLine) && !Has(rows[top + 1].line, SubjectNames))
        {
            var time = at1;
            string form(int i) => rows[i].bare || rows[i].part == Part.place && Has(rows[i].line, """[A-Za-z].*\d""") ? "room" : rows[i].part.ToString();
            string letters(int i) => string.Concat((rows[i].course?.Code ?? "").TakeWhile(char.IsLetter));
            for (var c = 0; c < rows.Count; c++)
            {
                if (!(c > time && c + time - top < rows.Count && rows[c].part == Part.course && Has(rows[c + 1].line, NotYetKnown) && rows[c + time - top].part == Part.time)) continue;
                if (!(Enumerable.Range(c + 2, time - top - 2).All(k => form(k) == form(top + k - c))
                    && !Enumerable.Range(0, rows.Count).Any(k => k != c && k > top && (rows[k].bare || glued.Contains(k)) && letters(k) == letters(c) && rows[k - 1].part is Part.time or Part.days))) continue;
                rows[c].bare = false;
                rows[c + 1].part = Part.other;
            }
        }
        titled = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.course && !rows[i].bare).ToList();
        // The first class has its room over its time.
        var firstCourse = rows.FindIndex(r => r.part == Part.course);
        isFirstOver = firstCourse >= 0 && Enumerable.Range(firstCourse + 1, rows.Skip(firstCourse + 1).TakeWhile(r => r.part != Part.time).Count()).Any(k => isPlace(k) && !Has(rows[k].line, NotYetKnown));
        // "001", "3.0", "US History to 1877" and "Main Campus" between a class and the room over its time are not its room. "Olin Hall" over "110" is. "SCI205"
        // right under a time is no class where the first one is "KIN 216", so what follows it isn't its room.
        if (first == Part.course)
        {
            List<int> places(int c)
            {
                List<int> found = [];
                for (var i = c + 1; i < rows.Count; i++)
                {
                    if (!(rows[i].part is not (Part.time or Part.days or Part.stranger) && !(rows[i].part == Part.course && !rows[i].bare) && !rows[i - 1].last)) break;
                    if (isPlace(i)) found.Add(i);
                }
                return found;
            }
            // "DSGN 284", "Graphic Design", "CRN 13467", "OLIN 203" and its time: also where this doesn't know the subject of the only class.
            var isOnlyClass = rows.Count(r => r.part == Part.course) == 2 && rows.Count(r => r.part == Part.time) == 1;
            // "VET-461", "CRN: 28284", "SCI 314" and its time: another class would have its number too, as each class of the list has it.
            bool computeTopNumbered()
            {
                var over = places(top);
                if (!(rows[top].bare && over.Count > 0)) return false;
                var room = over[^1];
                string? prefix(int i) => rows[i].course is { } c ? string.Concat(c.Code.TakeWhile(char.IsLetter)) : null;
                if (!(room > top + 1 && rows[room].bare && !hasOwnWords(room) && prefix(top) != prefix(room) && over.SkipLast(1).All(k => Has(rows[k].line, isOfClass)))) return false;
                HashSet<string> forms(IEnumerable<int> range) => range.Where(k => rows[k].part == Part.note || rows[k].part == Part.kind && Has(rows[k].line, """\d""") || Has(rows[k].line, isOfClass)).Select(k => Replace("""\d""", rows[k].line, "#")).ToHashSet();
                HashSet<string> formsUnder(int c) => forms(Enumerable.Range(c + 1, rows.Skip(c + 1).TakeWhile(r => r.part != Part.course).Count()));
                var own = forms(Enumerable.Range(top + 1, room - top - 1));
                own.ExceptWith(formsUnder(room));
                var classGroups = Enumerable.Range(0, rows.Count).Where(k => rows[k].part == Part.course && k > room).ToList();
                return own.Count > 0 && (classGroups.Count == 0 || classGroups.Any(k => own.Overlaps(formsUnder(k)))) || hasOwnWords(top) && classGroups.Any(hasOwnWords);
            }
            var isTopNumbered = computeTopNumbered();
            foreach (var c in titled.Concat(isTopNumbered || isOnlyClass && rows[top].bare && hasOwnWords(top) ? [top] : Array.Empty<int>()).ToList())
            {
                if (isFirstUnlike && glued.Contains(c) && c > 0 && rows[c - 1].part == Part.time) continue;
                var over = places(c);
                if (!(over.Count > 0)) continue;
                var room = over[^1];
                if (!(over.Count > 1 && (!rows[c].bare || !hasOwnWords(room))
                    && (rows[room].bare || Has(rows[room].line, """^(?!(?i:suite|floor|level|crn|class|sect?|section|credits?|units?|hours?|seats?|cap|capacity|enrolled|enrollment|waitlist|id|ref|index|fall|winter|spring|summer|autumn|term|semester|weeks?|page|year|group)\b)[A-Za-z].*\d"""))
                    && next(room) is { part: Part.time or Part.days })) continue;
                // "TBA" over "Hall 1130" and its time is who teaches there. Over "KIN 216" it can be the time of the class above, unless that one has a title, or
                // the room of another class stands as many lines under its code.
                var isLikeOthers = rows[c + 1].part == Part.other || Has(Replace(MeetingWords, Scrub(Replace(code, rows[c].line))), "[A-Za-z]{3}")
                    || titled.Any(other => other != c && places(other) is { Count: > 0 } theirs && theirs[^1] == other + room - c && !d2Rows(other, other + room - c).Any(r => Has(r.line, NotYetKnown)));
                var isTaughtThere = isFirstOver && (!rows[room].bare || isLikeOthers) && rows[room + 1].part is Part.time or Part.days;
                // "NURS 163", "Health Assessment", "Online", "SCI 317" and the only time of the list: another class would have a title too.
                var isOnlyTitled = isOnlyClass && hasOwnWords(c) && !hasOwnWords(room);
                var isOnline = over.Any(k => Has(rows[k].line, TimelessWords) && !Has(rows[k].line, NotYetKnown));
                foreach (var i in over.SkipLast(1))
                {
                    if (!(!rows[i].bare && (isOnlyTitled || !Has(rows[i].line, TimelessWords) || isTaughtThere && Has(rows[i].line, NotYetKnown)))) continue;
                    rows[i].part = Has(rows[i].line, isOfClass) && (!Has(rows[i].line, CampusName) || isOnline) || isOnline && Has(rows[i].line, """^\W*\d{3}\W*$""") ? Part.note : Part.other;
                }
            }
        }
        // "MATH 151", "Calculus I", "SCI 205", "Jane Smith", "MWF 9:00": who teaches there looks like a title, so the room looks like a class. It is the room where
        // each class of the list has such a code before its time, or a room with a number; one can have none where the others are of subjects this knows. Where a
        // room stands under the time, "CHEMISTRY 001" is a title.
        // "Jane Smith", in a list with another name that is no title right under a code. "Swim Team", "World History" and "Free Period" are what is on.
        isTopUnderTitle = rows.FindIndex(r => r.part == Part.course) is var tc && tc > 0 && rows[tc - 1].part == Part.other && !rows[tc - 1].last && !Has(rows[tc - 1].line, ListWords);
        // What stands under the last time, down to the end: "SCI 205", "LEC 003", "Jane Smith". Nothing where the first class has a room over its time, or where the last
        // code has its title as the first one has: that can be a class without a time.
        List<string> computeTail()
        {
            if (first != Part.course) return [];
            var own = rows.FindIndex(r => r.part == Part.course);
            var time = rows.FindIndex(r => r.part == Part.time);
            var last = d2LastIndex(rows.Count, r => r.part == Part.time);
            if (!(own >= 0 && time >= 0 && last >= 0 && own < time && time < last)) return [];
            if (d2Rows(own + 1, time).Any(r => r.part == Part.course || look(r) == "room" && Has(r.line, """\d"""))) return [];
            var under = d2Rows(last + 1, rows.Count);
            if (!(!under.SkipLast(1).Any(r => r.last)
                && under.Count(r => r.part == Part.course) < 2 && !under.Any(r => r.part == Part.stranger || Has(r.line, NotYetKnown) || r.part == Part.course && r.course is { } c && subject(c))
                && !Enumerable.Range(last + 1, under.Count).Any(k => rows[k].part == Part.course && (hasOwnTitle(own) && hasOwnTitle(k) || isTopUnderTitle && rows[k - 1].part == Part.other)))) return [];
            // "Waitlist position: 3" at the end of the list is no line that each class has.
            var lines = under.Select(look).ToList();
            while (lines.Count > 0 && lines[^1] is var end && end is not ("room" or "other" or "TBA" or "days" or "dates") && !rows.Take(last).Any(r => look(r) == end)) lines.RemoveAt(lines.Count - 1);
            return lines;
        }
        tail = computeTail();
        // A room and the next class stand between two times somewhere. Where each code has its own time but the last one, that is a class whose time isn't known yet.
        {
            var at = Enumerable.Range(0, rows.Count).Where(i => rows[i].part == Part.time).ToList();
            areCodesTogether = at.Zip(at.Skip(1)).Any(p => d2Rows(p.First, p.Second).Count(r => r.part == Part.course) > 1);
        }
        foreach (var i in glued) if (!rows[i].bare && isInTail(i)) rows[i].bare = true;
        areTailsRoomed = Enumerable.Range(0, rows.Count).Any(isInTail);
        underCodes = Enumerable.Range(0, rows.Count).Skip(1).Where(i => (rows[i].part == Part.other || isNamedTeacher(rows[i])) && rows[i - 1].part == Part.course && !rows[i - 1].last).ToList();
        areNamesUnderEach = underCodes.Count > 1 && underCodes.All(i => isTeacher(rows[i]) || isLikePerson(rows[i]) && !Has(rows[i].line, OtherWords + "|" + SubjectNames));
        someone = Enumerable.Range(0, rows.Count).Skip(1).Where(i => rows[i].part == Part.other && (areNamesUnderEach || Has(rows[i].line, """^[A-Z][\w'’-]+, [A-Z][\w'’.-]*(?: [A-Z]\.?)?$""") || rows[i - 1].part != Part.course) && (rows[i - 1].part == Part.course || rows[i - 1].part != Part.other || Has(rows[i - 1].line, StatusLine) || i > 1 && rows[i - 2].part == Part.course) && isLikePerson(rows[i]) && !Has(rows[i].line, OtherWords + "|" + SubjectNames)).ToHashSet();
        if (first == Part.course) codesBeforeTimes();
        return null;
    }

    /// <summary>Where the classes come first: of two codes over a time, the second one can be the room.</summary>
    void codesBeforeTimes()
    {
        List<(List<int> Codes, int Time)> groups = [];
        List<int> codes = [];
        bool hasRoom(int a, int b) => d2Rows(a, b).Any(r => r.part == Part.place && !isTeacher(r) && Has(r.line, """\d""") && !Has(r.line, isOfClass + "|" + SeatsLine + "|^[A-Z]0\\d$"));
        bool hasNumber(int a, int b) => d2Rows(a, b).Any(r => r.part == Part.place && !isTeacher(r) && Has(r.line, """\d"""));
        static bool isSection(Row row) => Has(row.line, "^[A-Z]$");
        string? lineOfClass(int i) => rows[i].part == Part.course || !Has(rows[i].line, isOfClass) ? null : Has(rows[i].line, CampusName) ? "campus" : Replace("""\d+""", rows[i].line, "#");
        // "TBA" in the place of the time of a class: under it comes another class, with its room or a title on its line, or nothing does.
        bool isNoTime(int i)
        {
            if (!(Has(rows[i].line, NotYetKnown) && codes.Count is >= 1 and <= 2)) return false;
            var end = rows.FindIndex(i + 1, r => r.part is Part.time or Part.stranger) is var e && e >= 0 ? e : rows.Count;
            var next = Enumerable.Range(i + 1, end - i - 1).Where(k => rows[k].part == Part.course).ToList();
            if (next.Count == 0) return end == rows.Count;
            var c = next[0];
            return next.Count == 2 || next.Count == 1 && (!isRoomCode(c) || hasRoom(c, end) || isSureTitle(c + 1) && isSureTitle(codes[0] + 1));
        }
        List<int> untimedClasses = [];
        HashSet<string> numbered(int a, int b) => d2Rows(a, b).Where(r => r.part != Part.course && Has(r.line, """\d""") && (r.part == Part.kind || Has(r.line, isOfClass) && !Has(r.line, CampusName))).Select(r => Replace("""\d+""", r.line, "#")).ToHashSet();
        for (var i = top; i < rows.Count; i++)
        {
            if (rows[i].part == Part.course && !codesOverNames.Contains(i - 1)) codes.Add(i);
            else if ((rows[i].part == Part.time || isNoTime(i)) && codes.Count > 0)
            {
                // The first of three is online, or has "Main Campus" under it as the second one has, and has no time.
                if (codes.Count == 3 && (d2Rows(codes[0], codes[1]).Any(r => Has(r.line, TimelessWords)) || codes[2] > codes[1] + 1 && lineOfClass(codes[0] + 1) is { } shared && shared == lineOfClass(codes[1] + 1))) codes.RemoveAt(0);
                // "Section 002" is under it, and "Section 007" under the second one: a class that has no time.
                while (codes.Count > 1 && numbered(codes[0], codes[1]).Overlaps(numbered(codes[1], codes.Count > 2 ? codes[2] : i))) { untimedClasses.Add(codes[0]); codes.RemoveAt(0); }
                groups.Add((codes, i));
                codes = [];
            }
        }
        // "Credits: 3" or the dates of a class, under each of two codes: neither is a room.
        bool haveSame(int a, int b, int c, int d)
        {
            string? shape(Row row) => row.part == Part.dates ? "dates" : row.part == Part.place && Has(row.line, isOfClass) && !Has(row.line, CampusName) ? Replace("""\d+""", row.line, "#") : null;
            return d2Rows(a, b).Select(shape).OfType<string>().ToHashSet().Overlaps(d2Rows(c, d).Select(shape).OfType<string>());
        }
        string letters(int i) => string.Concat((rows[i].course?.Code ?? "").TakeWhile(char.IsLetter));
        string kind(int i) => Replace("""\d+""", rows[i].line, "#");
        // The code is all there is on the line, and of no subject this knows.
        bool isRoomCode(int i) => rows[i].course is { } c && !subject(c) && c.Range.Length == rows[i].line.Length;
        HashSet<string> shapes(int a, int b) => d2Rows(a, b).Where(r => r.part == Part.place && !isTeacher(r) && Has(r.line, """\d""")).Select(r => Replace("""\d+""", r.line, "#")).ToHashSet();
        // The lines with a number that the first class has under it stand under the first of two codes each time, and never under the second.
        bool areNumbered(List<(List<int> Codes, int Time)> pairsOfCodes)
        {
            if (groups.Count == 0) return false;
            var own = shapes(groups[0].Codes[0], groups[0].Time);
            if (own.Count == 0) return false;
            return pairsOfCodes.All(g => own.IsSubsetOf(shapes(g.Codes[0], g.Codes[1])) && !own.Overlaps(shapes(g.Codes[1], g.Time)));
        }
        var twos = groups.Where(g => g.Codes.Count == 2).ToList();
        var areSure = groups.Count > 0 && groups[0].Codes.Count == 2 || twos.Any(g => !rows[g.Codes[0]].bare && !isRoomCode(g.Codes[0])) || areNumbered(twos);
        var areKnown = twos.Count > 1 && twos.All(g => rows[g.Codes[0]].course is { } c && subject(c));
        // An empty line stands between the classes, so what is over it is the room of the class above: "LIB 106", "", "HOSP 272", "MWF 9:00".
        bool isParted(int a, int b) => d2Rows(a, b).Any(r => r.last);
        var arePartedInside = groups.All(g => isParted(g.Codes[0], g.Time));
        // Whether a line stands between the room, or this code, and the time: who teaches there. null without a room
        bool? isTaught((List<int> Codes, int Time) group, int? under = null)
        {
            var at = under ?? (d2LastIndex(group.Time, r => r.part == Part.place && !isTeacher(r) && Has(r.line, """\d""")) is var l && l >= group.Codes[0] ? l : -1);
            if (at < 0) return null;
            return d2Rows(at + 1, group.Time).Any(r => r.part is Part.other or Part.place && !isSection(r) && (Has(r.line, """(?i)\btb[ad]\b""") || !Has(r.line, isOfClass + "|" + TimelessWords)));
        }
        // A time has a room under it that is not over the next one. "3 credits" and "14620" are none.
        var isAnyUnder = Enumerable.Range(0, rows.Count).Skip(1).Any(k =>
            rows[k - 1].part == Part.time && rows[k].part == Part.place && !isTeacher(rows[k]) && Has(rows[k].line, """\d""") && Has(rows[k].line, "[A-Za-z]") && !Has(rows[k].line, isOfClass + "|^0\\d{1,2}[A-Z]$")
                && (k + 1 == rows.Count || rows[k + 1].part is not (Part.time or Part.days)));
        // "Online" or "TBA" stands in the place of its room: as many lines under this code as a room under the code of another class. "TBA" can also be who
        // teaches: "ECON 101", "TBA", "MWF 9:00", "SCI 210" and then "EDUC 383", "TBA", where what follows the second code is what follows the first class.
        // So does "Main Campus" where no class with a room has a line for its campus.
        var haveNoCampus = !twos.Any(two => d2Rows(two.Codes[0], two.Time).Any(r => Has(r.line, CampusName)));
        bool isElsewhere((List<int> Codes, int Time) group)
        {
            var own = group.Codes[^1];
            bool isNone(int i) => Has(rows[i].line, NoRoom) || haveNoCampus && Has(rows[i].line, CampusName);
            string mark(int i) => isNone(i) ? "none" : rows[i].part.ToString();
            // "HUM 435", "Open", "Online", "Main Campus" beside "MKTM 133", "Open", "In Person", "Main Campus", "SCI 353"
            List<string> held((List<int> Codes, int Time) g, int? without = null) =>
                Enumerable.Range(g.Codes[0], g.Time - g.Codes[0]).Where(k => k != without).Zip(marks(g, without))
                    .Select(z => rows[z.First].part != Part.course && Has(rows[z.First].line, OnlineLine + "|" + ModeLine) ? "mode" : z.Second).ToList();
            if (!isAnyUnder && group.Codes.Count == 1 && d2Rows(own, group.Time) is var lines && lines.Any(r => Has(r.line, OnlineLine)) && !lines.Any(r => Has(r.line, ModeLine))
                && twos.Any(two => d2Rows(two.Codes[0], two.Time).Any(r => Has(r.line, ModeLine)) && held(two, two.Codes[1]).SequenceEqual(held(group)))) return true;
            return !isAnyUnder && Enumerable.Range(own + 1, group.Time - own - 1).Any(at =>
                isNone(at) && twos.Any(two =>
                {
                    var (a, b) = (two.Codes[0], two.Codes[1]);
                    // "In Person" over the room of the one class, where the other one has "Online"
                    if (b - a == at - own + 1 && Has(rows[b - 1].line, ModeLine) && two.Time - a == group.Time - own + 1) return true;
                    return b - a == at - own && (two.Time - a == group.Time - own || mark(b + 1) != mark(own + 1));
                }));
        }
        // A title or a name stands beside a code or right under it.
        bool isTitledLine(int c) => Has(Replace(MeetingWords, Scrub(Replace(code, rows[c].line))), "[A-Za-z]{3}");
        bool isNamedCode(int c) => codesOverNames.Contains(c) || c + 1 < rows.Count && !rows[c].last && rows[c + 1].part == Part.other && !Has(rows[c + 1].line, StatusLine + "|" + isOfClass) || isTitledLine(c);
        // What stands on each line from the code of a class to its time, but for one of them
        List<string> marks((List<int> Codes, int Time) group, int? without = null) =>
            Enumerable.Range(group.Codes[0], group.Time - group.Codes[0]).Where(k => k != without).Select(i =>
            {
                var row = rows[i];
                return row.part == Part.course ? "code" : isTeacher(row) ? Part.other.ToString() : Has(row.line, CampusName) ? "campus" : Has(row.line, isOfClass) ? Replace("""\d+""", row.line, "#") : row.part.ToString();
            }).ToList();
        // "SCI 210" where "SCI 205" is the room of a class, and no class of the list is of that subject
        bool isInBuilding(int i) => twos.Any(g => letters(g.Codes[1]) == letters(i)) && !groups.Any(g => g.Codes[0] != i && letters(g.Codes[0]) == letters(i));
        // "Olin 1130" is written like "Baker 205" and "Boyd 304", and not like "ECON 209" and "PSYC 206" over those.
        bool isLikeRooms(int i) => rows[i].bare && twos.Count > 1 && twos.All(g => style(g.Codes[1]) == style(i) && style(g.Codes[0]) != style(i));
        // "TECH 385" over "Jane Smith", who teaches the class above: another room of that class
        bool isTaughtAbove((List<int> Codes, int Time) group)
        {
            if (!(group.Codes.Count == 1 && isRoomCode(group.Codes[0]))) return false;
            var found = groups.FindLastIndex(g => g.Time < group.Codes[0]);
            if (found < 0) return false;
            var above = groups[found];
            if (!(above.Codes.Count == 2 && !groups.Any(g => g.Codes[0] != group.Codes[0] && letters(g.Codes[0]) == letters(group.Codes[0]))
                && (style(group.Codes[0]) != style(above.Codes[0]) || style(group.Codes[0]) == style(above.Codes[1]) || Has(rows[above.Codes[1]].line, "^[A-Z][a-z]") && !rows[group.Codes[0] - 1].last && !d2Rows(group.Codes[0], group.Time).Any(r => r.part == Part.place && !isTeacher(r))))) return false;
            return d2Rows(group.Codes[0], group.Time).Any(row =>
                (isTeacher(row) || row.part == Part.other && isLikePerson(row) && !Has(row.line, OtherWords + "|" + SubjectNames)) && !Has(row.line, StatusLine + "|" + NotYetKnown) && d2Rows(above.Codes[1], above.Time).Any(r => r.line == row.line));
        }
        // "Tutorial" stands between the time above and this code, which has no title. "LAB 01" can be of the time above, and "Wei Chen" be a title: such a room has the
        // lines under it that another one has under the code of its class, and no kind stands under the last time.
        var areKindsUnder = d2LastIndex(rows.Count, r => r.part == Part.time) is var lastTime && lastTime >= 0 && rows.Skip(lastTime + 1).Any(r => r.part == Part.kind && MeetingKind(r.line) != null);
        var underRooms = twos.Select(g => string.Join('\n', marks((new List<int> { g.Codes[1] }, g.Time)).Skip(1))).ToHashSet();
        bool isUnderKind(int i)
        {
            if (!(i > 0 && !rows[i - 1].last && rows[i - 1].part == Part.kind && MeetingKind(rows[i - 1].line) is "skip" or "tutorial")) return false;
            return !Has(rows[i - 1].line, """\d""") && !isNamedCode(i)
                || !areKindsUnder && !isTitledLine(i) && !isSureTitle(i + 1) && groups.Any(g => g.Codes.Count == 1 && g.Codes[0] == i && underRooms.Contains(string.Join('\n', marks(g).Skip(1))));
        }
        // A class has the lines of another one but for its room, or "Natatorium" and "Main Campus" in the place of that. Where the first class is such a one, the
        // first of two codes can also be its room under its time, unless that has a title too, or what stands under the second one is something else.
        var arePartedTwos = twos.Count > 1 && twos.All(g => g.Codes[0] == groups[0].Codes[0] || rows[g.Codes[0] - 1].last) && !arePartedInside;
        bool isUnparted(int i) => arePartedTwos && i > groups[0].Codes[0] && !rows[i - 1].last && isRoomCode(i);
        bool isWithoutCode((List<int> Codes, int Time) group)
        {
            var own = group.Codes[0];
            if (isUnparted(own)) return false;
            var isNamedPlace = d2Rows(own, group.Time).Any(r => !isTeacher(r) && Has(r.line, PlaceName));
            if (!(group.Codes.Count == 1 && !isAnyUnder && !isLikeRooms(own) && (isNamedPlace || !isInBuilding(own)) && !isTaughtAbove(group) && !isUnderKind(own))) return false;
            var lines = marks(group);
            return twos.Any(two =>
            {
                var (a, b) = (two.Codes[0], two.Codes[1]);
                var theirs = marks(two, b);
                var at = own + b - a;
                if (!(isTitledLine(a) == isTitledLine(own) && !(own > 0 && isSureTitle(groups[0].Codes[0] - 1) && isSureTitle(a - 1) && !Has(rows[a - 1].line, ListWords) && rows[own - 1].part != Part.other) && (!rows[a].bare || isNamedCode(a) == isNamedCode(own)) && (groups[0].Codes.Count == 2 || !rows[a].bare || isNamedCode(own) || !marks((new List<int> { b }, two.Time)).SequenceEqual(lines)))) return false;
                return theirs.SequenceEqual(lines) && (isNamedCode(own) || theirs.Any(m => m == "campus" || m == "kind" || m == "note" || m == Part.other.ToString() || Has(m, """(?i)\b(?:credits?|units?)\b""")))
                    || at < group.Time && rows[at].part is Part.other or Part.place or Part.note or Part.stranger && theirs.SequenceEqual(marks(group, at));
            });
        }
        // What each class of the list has: a title, who teaches, "3 credits", its number or its dates. "LIB 304" over another time of a class lacks the first two, or
        // all of them.
        HashSet<string> own(int n)
        {
            var group = groups[n];
            int from = group.Codes[0], to = n + 1 < groups.Count ? groups[n + 1].Codes[0] : codes.Count > 0 ? codes[0] : rows.Count;
            return d2Rows(from, to).Select(r => r.part == Part.dates ? "dates" : r.part != Part.course && Has(r.line, isOfClass) && !Has(r.line, CampusName) ? Replace("""\d+""", r.line, "#") : null).OfType<string>()
                .Concat(d2Rows(group.Codes[0], group.Time).Where(r => r.part == Part.kind && Has(r.line, """\d""") || Has(r.line, InPerson)).Select(r => Replace("""\d+""", r.line, "#")))
                .Concat(isNamedCode(group.Codes[0]) ? ["title"] : Array.Empty<string>())
                .Concat(d2Rows(group.Codes[0], group.Time).Any(r => (r.part == Part.other || isTeacher(r)) && !Has(r.line, StatusLine + "|" + isOfClass)) ? ["name"] : Array.Empty<string>())
                .ToHashSet();
        }
        HashSet<string> inEach(Func<int, HashSet<string>> of)
        {
            HashSet<string>? all = null;
            for (var n = 0; n < groups.Count; n++)
            {
                if (!(groups[n].Codes.Count == 2 || !rows[groups[n].Codes[0]].bare)) continue;
                var one = of(n);
                if (all == null) all = one; else all.IntersectWith(one);
            }
            return all ?? [];
        }
        var ofEach = inEach(own);
        // The lines with a number that stand between each code and its time: "Class #"
        HashSet<string> numbers(int n) => d2Rows(groups[n].Codes[0], groups[n].Time).Where(r => r.part != Part.course && Has(r.line, """\d""") && (r.part == Part.kind || Has(r.line, isOfClass) && !Has(r.line, CampusName))).Select(r => Replace("""\d+""", r.line, "#")).ToHashSet();
        var overEach = inEach(numbers);
        // "Pharmacology" is under this code and nowhere else, and "Genetics" under the first one: this is no room.
        bool isTitledAsFirst(int i) => !rows[i].last && isSureTitle(i + 1) && isSureTitle(groups[0].Codes[0] + 1) && !Enumerable.Range(0, rows.Count).Any(k => k != i + 1 && rows[k].line == rows[i + 1].line);
        // "North Campus" and the dates stand over "Baker 334" and its time, as they stand over the first room: the class has a title and more under its code, and this none.
        bool isOverAgain(int n)
        {
            string shape(Row row) => row.part == Part.dates ? "dates" : Replace("""\d+""", row.line, "#");
            var over = d2Rows(groups[n - 1].Time + 1, groups[n].Codes[0]).Where(r => r.part != Part.days).Select(shape).ToList();
            var firstLines = d2Rows(groups[0].Codes[0] + 1, groups[0].Time).Select(shape).ToList();
            return own(n).Count == 0 && own(0).Count > 0 && over.Count > 0 && hasRoom(groups[0].Codes[0], groups[0].Time) && over.All(firstLines.Contains);
        }
        // Not under "Monday" as a heading, where each time is of another class
        bool hasOwnDays(int n)
        {
            var time = groups[n].Time;
            return rows[time].days != 0 || d2Rows(groups[n].Codes[0], time).Any(r => r.part == Part.days) || time + 1 < rows.Count && rows[time + 1].part == Part.days;
        }
        bool isSecondRoom(int n) =>
            n > 0 && groups[n].Codes.Count == 1 && isRoomCode(groups[n].Codes[0]) && !isTitledAsFirst(groups[n].Codes[0])
                && (isUnparted(groups[n].Codes[0]) || isOverAgain(n) || ofEach.Count(e => !Has(e, InPerson)) > 1 && hasOwnDays(n) && own(n).All(e => Has(e, InPerson)) || isLikeRooms(groups[n].Codes[0]) || isUnderKind(groups[n].Codes[0]) || isTaughtAbove(groups[n]) || overEach.Count > 0 && !overEach.Overlaps(numbers(n)) && twos.Any(g => style(g.Codes[1]) == style(groups[n].Codes[0])) || (ofEach.Count > 0 && !ofEach.Overlaps(own(n)) || !ofEach.Where(e => e != "dates").All(own(n).Contains)) && twos.Any(g => style(g.Codes[1]) == style(groups[n].Codes[0]))
                    || twos.Count > 1 && isInBuilding(groups[n].Codes[0]) && !own(n).Contains("title"));
        // The group is a class with one code, or the second room of the class above.
        bool isPlain(int n) => rows[groups[n].Time].part != Part.time || isWithoutCode(groups[n]) || isSecondRoom(n);
        // "Online" is right under a room only where the others have their campus there: "SCI 205", "Main".
        bool isOnlineUnder(int c) => Has(rows[c + 1].line, OnlineLine);
        var haveCampusesUnder = twos.Any(g => rows[g.Codes[1] + 1].part is Part.other or Part.place && !isOnlineUnder(g.Codes[1]));
        var areRoomsTaught = twos.Where(g => !haveCampusesUnder || !isOnlineUnder(g.Codes[1]) || g.Time > g.Codes[1] + 2).Select(g => isTaught(g, g.Codes[1])).ToHashSet();
        var isTitledList = groups.Any(g => rows[g.Codes[0] + 1].part == Part.other);
        // All rooms have such a line under them, or none has. Only some do where it is the title of another class, as in "KIN 216", "Group Fitness", unless
        // there is one building, all but one of three or more have it, or each first code is of a subject this knows.
        // "Park, L.", "Main" and "Enrolled" under a room are no title of another class.
        bool canBeTitled((List<int> Codes, int Time) two) =>
            d2Rows(two.Codes[1] + 1, two.Time).Any(r => r.part == Part.other && !isTeacher(r) && !Has(r.line, StatusLine + "|" + CampusName + """|(?i:^\W*main\W*$)|^[A-Z][\w'’-]+, [A-Z][\w'’.-]*(?: [A-Z]\.?)?$"""));
        var areAllUntitled = twos.Count > 0 && !twos.Any(canBeTitled) && (twos.Count > 1 || groups.All(g => g.Codes.Count == 2 || hasRoom(g.Codes[0], g.Time)));
        var areAlike = areAllUntitled || (twos.Count > 1 ? areRoomsTaught.Count == 1 || twos.Select(g => letters(g.Codes[1])).Distinct().Count() == 1 || areKnown && twos.Count == groups.Count
                || twos.Count > 2 && twos.Count(g => isTaught(g, g.Codes[1]) != true) == 1
            : twos.All(g => !isTitledList && g.Codes[1] == g.Codes[0] + 1) || Enumerable.Range(0, groups.Count).All(n => groups[n].Codes.Count == 2 || areRoomsTaught.Contains(isTaught(groups[n])) || isElsewhere(groups[n]) || isPlain(n)));
        int digits(int i) => rows[i].line.Count(char.IsNumber);
        // An empty line stands over each class but the first one, and none between a class and its time: of two codes in such a part, the second one is the room.
        var isEachRoomed = groups.All(g =>
            rows.Skip(g.Time + 1).FirstOrDefault(r => r.part is not (Part.time or Part.days)) is { } r && r.part == Part.place && !isTeacher(r) && Has(r.line, """\d""") && !Has(r.line, isOfClass));
        var areInParts = !isEachRoomed && groups.Skip(1).All(g => rows[g.Codes[0] - 1].last) && !groups.Any(g => isParted(g.Codes[0], g.Time))
            && !(twos.Count == 1 && groups[0].Codes.Count == 2 && digits(groups[0].Codes[0]) != digits(groups[0].Codes[1]) && groups.Skip(1).All(g => digits(g.Codes[0]) == digits(groups[0].Codes[1])));
        var areUntitled = twos.Count > 1 && !twos.Any(two =>
            Enumerable.Range(two.Codes[1] + 1, two.Time - two.Codes[1] - 1).Any(k => rows[k].part == Part.other && !isTeacher(rows[k]) && !Has(rows[k].line, StatusLine + """|\w@\w""") && !Has(rows[k + 1].line, """\w@\w""")));
        // "Main" is over "SCI 242", over "TBA" and over another room, and "Khan, Ali" is over a room as well: neither is the title of it.
        bool isNoTitle(int i) =>
            Has(rows[i].line, CampusName + "|" + AsideLine + """|(?i:^\W*main\W*$)|^[A-Z][\w'’-]+, [A-Z][\w'’.-]*$""") || Enumerable.Range(0, Math.Max(0, rows.Count - 1)).Any(j =>
            {
                if (!(j != i && rows[j].line == rows[i].line)) return false;
                if (!(rows[i + 1].course?.Code is { } one && rows[j + 1].course?.Code is { } other)) return true;
                return !one.StartsWith(other, StringComparison.Ordinal) && !other.StartsWith(one, StringComparison.Ordinal);
            });
        // "Consumer Behavior" alone is between "MKTM 231" and its time, and "Cost Accounting" alone between "ACCY 210", "LIB 204" and theirs: each class has as many
        // lines, so these are the titles, and "Business" over each code is none. Were the titles over the codes, two classes would have one more than one.
        int linesOfClass((List<int> Codes, int Time) group) =>
            d2Rows(group.Codes[0] + 1, group.Time).Count(r => (r.part == Part.other || isTeacher(r)) && !Has(r.line, NotYetKnown + "|" + StatusLine + "|" + isOfClass + "|" + CampusName + "|" + AsideLine));
        bool computeAllTitledAlike()
        {
            var counts = groups.Select(linesOfClass).ToList();
            var most = counts.Count > 0 ? counts.Max() : 0;
            var rest = counts.Count(n => n != most);     // one of three or more can lack its title
            return groups.Count > 1 && most > 0 && rest < (groups.Count > 2 ? 2 : 1) && groups.Zip(counts).Any(z => z.First.Codes.Count == 1 && z.Second == most);
        }
        var areAllTitledAlike = computeAllTitledAlike();
        // "Voice and Movement", "THTR 179", "Biomechanics", "KIN 276", "T 3:30": the titles are over the codes, and the first class has no time.
        var areTitlesOver = twos.Count < groups.Count && twos.Any(two =>
        {
            bool isTitle(int i) => i >= 0 && rows[i].part == Part.other && Has(rows[i].line, "[A-Za-z]{3}") && !rows[i].last && !isTeacher(rows[i]) && !Has(rows[i].line, NotYetKnown + "|" + StatusLine + "|" + isOfClass + "|" + AsideLine);
            return isTitle(two.Codes[0] - 1) && !isNoTitle(two.Codes[0] - 1) && !Has(rows[two.Codes[0] - 1].line, ListWords) && isTitle(two.Codes[1] - 1) && !isNoTitle(two.Codes[1] - 1) && groups.All(g => isTitle(g.Codes[0] - 1) && (g.Codes[0] == two.Codes[0] || rows[g.Codes[0] + 1].line != rows[two.Codes[1] - 1].line))
                && !(isLikePerson(rows[two.Codes[1] - 1]) && groups.Any(g => g.Codes.Count == 1 && d2Rows(g.Codes[0], g.Time).Any(r => r.part == Part.other && isLikePerson(r))));
        }) && !areAllTitledAlike && !groups.Any(group =>     // "Calculus I" under "MATH 300" is its title, so "Business" over it is none.
            group.Codes.Count == 1 && d2Rows(group.Codes[0] + 1, group.Time).Any(r => r.part == Part.other && !isTeacher(r) && (!isLikePerson(r) || Has(r.line, SubjectNames)) && !Has(r.line, NotYetKnown + "|" + StatusLine + "|" + isOfClass + "|" + CampusName + "|" + AsideLine))
        ) && !rows.Any(r => r.part == Part.stranger) && groups.Any(group => group.Codes.Count == 1 && !twos.Any(g => letters(g.Codes[1]) == letters(group.Codes[0])));
        // "Tom Brown" over "HUM 153" can be who teaches there. "Classroom Management" is a title where the other classes have nothing under their codes.
        if (areTitlesOver)
        {
            var areBare = twos.Count == 1 && groups.All(g => g.Codes.Count == 2 || d2Rows(g.Codes[0] + 1, g.Time).All(r => r.part == Part.days));
            foreach (var i in groups.SelectMany(g => g.Codes))
                if (rows[i - 1].part == Part.other && !isNoTitle(i - 1) && (isSureTitle(i - 1) || areBare)) rows[i].bare = false;
        }
        List<List<string>> lines = twos.Count == 0 ? [] : groups.Select(g => marks(g)).ToList();
        // "Acting" and "Teaching and Learning" are titles. "Physical Fitness" could be a name.
        bool isSureTitle(int i) => i >= 0 && i < rows.Count && rows[i].part == Part.other && !isTeacher(rows[i]) && (!isLikePerson(rows[i]) || Has(rows[i].line, SubjectNames)) && !Has(rows[i].line, NotYetKnown + "|" + StatusLine + "|" + isOfClass + "|" + AsideLine);
        var areTitled = groups.Any(g => isSureTitle(g.Codes[0] + 1));
        // "Business Law" is under the first of two codes, and at most "Section 003" and "Jane Smith", who teaches there, under the second one. Both can be names or
        // titles where each time has two codes over it, with the same lines.
        var areOnlyFirstTitled = (twos.Any(g => isSureTitle(g.Codes[0] + 1)) || twos.Count == groups.Count && codes.Count == 0 && lines.Select(l => string.Join('\n', l)).Distinct().Count() == 1) && twos.All(two =>
            isNamedCode(two.Codes[0]) && !isTitledLine(two.Codes[1]) && d2Rows(two.Codes[1] + 1, two.Time).All(r => r.part != Part.other || isLikePerson(r) && !Has(r.line, OtherWords + "|" + SubjectNames) || Has(r.line, StatusLine)));
        // "PHYS202", "Electricity and Magnetism" or "001" over "PHYS 325" and its time: the second of two codes is the room each time, also where this knows the subject
        // it is called like. Each class has its title, its number or "Lecture" over that code, and none has them under it. Or only the classes are written in one way.
        bool computeSecondsRooms()
        {
            var seconds = twos.Select(g => g.Codes[1]).ToList();
            // Not where a room stands under a time, or "MATH 151" right under "Calculus I", which a word list has.
            if (!(twos.Count > 0 && groups.Count > 1 && !isAnyUnder && twos.All(g => rows[g.Codes[0]].course != null || g.Codes[1] > g.Codes[0] + 1) && seconds.All(i =>
                rows[i].course?.Range.Length == rows[i].line.Length && !named(rows[i].line) && !groups.Any(g => rows[g.Codes[0]].course?.Code == rows[i].course?.Code)))) return false;
            HashSet<string> ofClass(int a, int b) =>
                d2Rows(a, b).Select(row =>
                    row.part == Part.kind || Has(row.line, """^(?:\d{2,3}|[A-Z]|[A-Z]\d{2})$""") || !Has(row.line, CampusName) && (Has(row.line, isOfClass) || row.part == Part.note && Has(row.line, """\d""")) ? Replace("""\d+""", row.line, "#") : null
                ).OfType<string>().ToHashSet();
            HashSet<string>? shared = null;
            HashSet<string> under = [];
            foreach (var g in twos)
            {
                var one = ofClass(g.Codes[0] + 1, g.Codes[1]);
                if (shared == null) shared = one; else shared.IntersectWith(one);
                under.UnionWith(ofClass(g.Codes[1] + 1, g.Time));
            }
            var over = shared ?? [];
            bool isPerson(Row row) => isTeacher(row) || isLikePerson(row) && !Has(row.line, OtherWords + "|" + SubjectNames) || Has(row.line, StatusLine) || Has(row.line, """(?i)^\W*main\W*$""");
            if (!twos.All(two => !isSureTitle(two.Codes[1] + 1) && d2Rows(two.Codes[1] + 1, two.Time).All(r => r.part != Part.other || isPerson(r)))) return false;
            // A code alone over a time is a class too, or another room of the class above. Where the first class has neither a room over its time nor its title under its
            // code, and is not online, the rooms can stand under the times.
            var classGroups = groups.Where(g => g.Codes.Count == 2 || !isRoomCode(g.Codes[0]) || isTitledLine(g.Codes[0]) || isSureTitle(g.Codes[0] + 1)).ToList();
            if (!(classGroups.Count > 1)) return false;
            var topCode = groups[0].Codes[0];
            if (!(groups[0].Codes.Count == 2 || isTitledLine(topCode) || isSureTitle(topCode + 1) || hasRoom(topCode, groups[0].Time)
                || d2Rows(topCode, groups[0].Time).Any(r => !isTeacher(r) && Has(r.line, NoRoom + "|" + TimelessWords + "|" + PlaceName)))) return false;
            bool isLineOver(int i) => i > 0 && rows[i - 1].part == Part.other && !rows[i - 1].last && !isTeacher(rows[i - 1]) && !Has(rows[i - 1].line, NotYetKnown + "|" + StatusLine);
            // "MATH 100 waived" over "APSC 192", "Human Anatomy": where one time only has two codes over it, both can be classes that have their titles in the same place.
            var haveTitlesBeside = classGroups.All(g => isTitledLine(g.Codes[0]));
            var areTitlesAlone = twos.Count > 1 || haveTitlesBeside
                || !classGroups.Any(g => isTitledLine(g.Codes[0])) && rows[twos[0].Codes[1] + 1].part != Part.other;
            var areUnlike = classGroups.Select(g => style(g.Codes[0])).Distinct().Count() == 1 && seconds.Select(style).Distinct().Count() == 1 && style(seconds[0]) != style(classGroups[0].Codes[0]);
            return areTitlesAlone && classGroups.All(g => isNamedCode(g.Codes[0])) && (areUnlike || over.Count > 0 || twos.Any(g => isTitledLine(g.Codes[0]) || isSureTitle(g.Codes[0] + 1)) || !twos.Any(g => rows[g.Codes[1] + 1].part == Part.other || isTeacher(rows[g.Codes[1] + 1])))
                || over.Count > 0 && !over.Overlaps(under) && classGroups.All(g => g.Codes.Count == 2 || over.IsSubsetOf(ofClass(g.Codes[0] + 1, g.Time)))
                || twos.Any(g => isSureTitle(g.Codes[0] - 1)) && classGroups.All(g => isLineOver(g.Codes[0])) && !twos.Any(g => isLineOver(g.Codes[1]))     // the titles are over the codes
                || twos.Count > 1 && areInParts
                || twos.Count > 1 && under.Count == 0 && classGroups.Select(g => digits(g.Codes[0])).Distinct().Count() == 1 && (areUnlike || classGroups.Select(g => style(g.Codes[0])).Distinct().Count() == 1 && seconds.All(i => digits(i) < digits(classGroups[0].Codes[0])));
        }
        var areSecondsRooms = computeSecondsRooms();
        // One time, and two codes over it: "Linear Algebra" or "3 credits" is of the first one, and no such line is under "SCI 298", which is its room. So is "Baker 219"
        // under "MATH 251". Both are classes, and the first one has no time, where each has its number or who teaches, or "Hall 1209" is the room of the second one.
        void oneTimeTwoCodes()
        {
            if (!(groups.Count == 1 && codes.Count == 0 && !isAnyUnder && twos.Count > 0)) return;
            var two = twos[0];
            var (a, b) = (two.Codes[0], two.Codes[1]);
            if (!(isRoomCode(b) && !named(rows[b].line) && !hasRoom(b + 1, two.Time) && !d2Rows(a, b).Any(r => r.last || Has(r.line, TimelessWords + "|" + NoTime))
                && d2Rows(b + 1, two.Time).All(r => r.part != Part.other || isTeacher(r) || isLikePerson(r) && !Has(r.line, SubjectNames + "|" + OtherWords) || Has(r.line, StatusLine) || Has(r.line, CampusName) || Has(r.line, """(?i)^\W*main\W*$""")))) return;
            HashSet<string> ownLines(int from, int to) =>
                d2Rows(from, to).Select(row =>
                {
                    if (Has(row.line, StatusLine) || Has(row.line, CampusName) || Has(row.line, """(?i)^\W*main\W*$""")) return null;
                    return isTeacher(row) ? "teacher" : row.part == Part.dates ? "dates" : Has(row.line, ModeLine) ? "mode" : row.part == Part.other ? (isLikePerson(row) && !Has(row.line, SubjectNames + "|" + OtherWords) ? "name" : "title") : row.part == Part.kind || Has(row.line, isOfClass) ? Replace("""\d+""", row.line, "#") : null;
                }).OfType<string>().ToHashSet();
            string? numberOver(int i) => i > 0 && !rows[i - 1].last && rows[i - 1].part != Part.course && Has(rows[i - 1].line, rows[i - 1].part == Part.kind ? """\d""" : """\d{4}""") ? Replace("""\d+""", rows[i - 1].line, "#") : null;
            bool isTitleOver(int i) => i > 0 && !rows[i - 1].last && isSureTitle(i - 1) && Has(rows[i - 1].line, "[A-Za-z]{3}") && !Has(rows[i - 1].line, ListWords) && !isNoTitle(i - 1);
            var ownSet = ownLines(a + 1, b);
            var under = ownLines(b + 1, two.Time);
            var after = ownLines(two.Time + 1, rows.Count);
            var areBoth = ownSet.Overlaps(under.Union(after.Where(e => e is not ("name" or "teacher" or "title")))) || numberOver(a) != null && numberOver(a) == numberOver(b) || isTitleOver(a) && b > a + 1 && isTitleOver(b);
            var isNamed = isTitledLine(a) || b > a + 1 && isSureTitle(a + 1) || isTitleOver(a);
            var isOfOther = letters(a) != letters(b) && !ownSet.IsSubsetOf(after);
            var isTaughtHere = d2Rows(b + 1, two.Time).Any(r => r.part == Part.other && isLikePerson(r) && !Has(r.line, StatusLine));
            var areOwn = isTitledLine(a) || ownSet.Any(e => e is not ("name" or "teacher")) || isTitleOver(a);
            // "Child Development" is over "PSYC-428", and right under that is "SCI 242", or "SCI 242" with "Lecture" under it.
            var isRightUnder = b == a + 1 && (!rows[a].bare || isTitleOverGone) && rows[b].bare && (rows[b + 1].part == Part.kind || a > 0 && rows[a - 1].part == Part.other && !rows[a - 1].last && Has(rows[a - 1].line, "[A-Za-z]{3}"));
            if (!areBoth && (!isTaughtHere || areOwn && letters(a) != letters(b) && !after.Overlaps(["name", "teacher"]) && !rows.Skip(two.Time).Any(r => Has(r.line, NotYetKnown)))
                && (isNamed || isOfOther || isRightUnder || Has(rows[b].line, "^[A-Z][a-z]{2}") && Has(rows[a].line, "^[A-Z]{2}")))
            {
                rows[b].part = Part.place;
                foreach (var i in two.Codes) rows[i].bare = false;
                pairedRooms.Add(b);
            }
        }
        oneTimeTwoCodes();
        bool isPairing(int n, (List<int> Codes, int Time) group)
        {
            if (n > 0 && group.Codes.Count == 2 && isBehindTail(group.Codes[1])) return false;
            if (areInParts && twos.Count > 0) return group.Codes.Count == 1 || group.Codes.Count == 2 && (isRoomCode(group.Codes[1]) || areSecondsRooms);
            if (group.Codes.Count != 2) return group.Codes.Count == 1 && (isPlain(n) || areSecondsRooms && !isRoomCode(group.Codes[0]) || areKnown && !isAnyUnder || isElsewhere(group) || hasRoom(group.Codes[0], group.Time) || areSure && hasNumber(group.Codes[0], group.Time));
            int a = group.Codes[0], b = group.Codes[1];
            var names = d2Rows(b + 1, group.Time).Count(row =>
                row.part == Part.other && !isSection(row) && !Has(row.line, StatusLine + """|\w@\w""") && !(twos.Count > 1 && twos.All(g => d2Rows(g.Codes[1], g.Time).Any(r => r.line == row.line))));
            var over = d2Rows(a, b).Count(r => r.part == Part.other);
            // Two people can teach there: each class of the list has such a code, another room, or as many lines without one.
            int words((List<int> Codes, int Time) g) => d2Rows(g.Codes[0], g.Time).Count(r => r.part == Part.other);
            var areTwoTeachers = groups.All(g => g.Codes.Count == 2 || hasRoom(g.Codes[0], g.Time) || words(g) == words(group));
            if (names > 1 && over > 0 && !areTwoTeachers || names > 0 && d2Rows(a, b).Any(r => Has(r.line, NotYetKnown))) return false;   // "TBA" over "KIN 216", "Physical Fitness"
            // "EDUC 344", "Teaching and Learning", "EDUC 110": no class of the list has its room without a title over it.
            var isInOwnBuilding = letters(a) == letters(b) && !(twos.Count > 1 && (names == 0 && twos.All(g => isNamedCode(g.Codes[0]) && !isNamedCode(g.Codes[1])) || areOnlyFirstTitled || names == 0 && twos.All(g => !isNamedCode(g.Codes[0]) && !isNamedCode(g.Codes[1]) && marks(g).SequenceEqual(lines[n]))) && twos.Any(g => letters(g.Codes[0]) != letters(g.Codes[1])));
            var isPair = (isRoomCode(b) || areSecondsRooms) && !ownCodes.Contains(b) && (!isInOwnBuilding || areSecondsRooms) && (!isParted(a, b) || arePartedInside && (n == 0 || isParted(groups[n - 1].Time, a))) && !(rows[a + 1].part == Part.kind && rows[b + 1].part == Part.kind && (twos.Count < 2 ? Has(rows[a + 1].line, """\d""") == Has(rows[b + 1].line, """\d""") : kind(a + 1) == kind(b + 1))) && !hasRoom(a + 1, b) && !hasRoom(b + 1, group.Time) && !haveSame(a + 1, b, b + 1, group.Time) && !(b == a + 2 && Has(rows[a + 1].line, """(?i)\bwait-?list"""))
                && !d2Rows(a, b).Any(r => Has(r.line, TimelessWords) && !(twos.Count > 1 && Has(r.line, NotYetKnown)));
            // "Wells 358" can only be a room where the classes are written like "HIST421".
            if (Has(rows[b].line, "^[A-Z][a-z]") && !groups.Any(g => Has(rows[g.Codes[0]].line, "^[A-Z][a-z]") && g.Codes.Count == 2)) return isPair;
            // "KIN 216", "3 credits", its time, "EDUC281", and then "HPE 235", "3 credits": the first code is the room of the time above.
            var ofFirst = lines[0];
            var under = marks((new List<int> { b }, group.Time));
            if (groups[0].Codes.Count == 1 && b == a + 1 && isRoomCode(a) && under.SequenceEqual(ofFirst) && (ofFirst.Any(m => m is not ("code" or "days" or "place")) || Has(rows[b + 1].line, NotYetKnown) && rows[b + 1].line == rows[groups[0].Codes[0] + 1].line) && !ofFirst.ToHashSet().SetEquals(["code", "other"]) && !ofFirst.ToHashSet().SetEquals(["code", "other", "days"])) return false;
            // "NUR 367", "World History", "ART207", "English II": each has its title, or who teaches it, or "CRN 11938" over it. So the first class has no time.
            string? number(int c) => c > 0 && rows[c - 1].part != Part.course && Has(rows[c - 1].line, """\d""") && (rows[c - 1].part is Part.note or Part.kind || Has(rows[c - 1].line, isOfClass)) ? Replace("""\d""", rows[c - 1].line, "#") : null;
            if (b > a + 1 && (isNamedCode(a) && rows[b + 1].part == Part.other && Has(rows[b + 1].line, SubjectNames) || isTeacher(rows[a + 1]) && isTeacher(rows[b + 1]) || number(b) is { } theirs && theirs == number(a))) return false;
            // "NUR 426", "Main Campus", "ENG 488", "Main Campus", "CRN 11938", "Section 001": the only code of another time has the same lines as the second one.
            // "Main Campus" or "In Person" says so only where the first of the two codes has it too, or doesn't stand as the first class does.
            var between = marks((new List<int> { a }, b));
            var isLikeTop = n == 0 || groups[0].Codes.Count == 2 && between.SequenceEqual(marks((new List<int> { groups[0].Codes[0] }, groups[0].Codes[1])));
            var areMarked = under.Any(m => m.Contains('#') || m is "note" or "campus" && (between.Contains(m) || !isLikeTop)) || d2Rows(b, group.Time).Any(r => r.part == Part.kind && Has(r.line, """\d"""));
            if (b > a + 1 && under.Count > 2 && (areMarked || under.Contains("kind")) && Enumerable.Range(0, groups.Count).Any(k => groups[k].Codes.Count == 1 && lines[k].SequenceEqual(under) && !isUnderKind(groups[k].Codes[0]) && (areMarked || !isSecondRoom(k)))) return false;
            // "Jane Smith" under "LIB 275" is no title where the first class has its room over its time, and "Lee Park" under that.
            int ofTop = groups[0].Codes[0], underTop = groups[0].Time - 1;
            bool isSomeoneAlone(int i) => rows[i].part == Part.other && isLikePerson(rows[i]) && !Has(rows[i].line, OtherWords + "|" + SubjectNames);
            var isTaughtAsTop = groups[0].Codes.Count == 1 && b + 2 == group.Time && isSomeoneAlone(b + 1) && underTop > ofTop + 1 && isSomeoneAlone(underTop) && hasRoom(ofTop + 1, underTop) && !hasRoom(b + 1, group.Time);
            if (!isTaughtAsTop && groups[0].Codes.Count == 1 && isNamedCode(groups[0].Codes[0]) && (areTitled || isSureTitle(b + 1)) && !isNamedCode(a) && isNamedCode(b)) return false;
            // "CS 101 class schedule" over "EDUC 351", or "BSCS 21" over "BANA-369", its title and its time, and then "BUS 351", "CIV-488", "Data Science"
            if (n == 0 && Has(rows[a].line, """(?i)\b(?:schedule|timetable|classes|courses)\b""")) return false;
            if (codes.Count == 1 && twos.Count == groups.Count && twos.All(g => !isNamedCode(g.Codes[0]) && isNamedCode(g.Codes[1])) && twos.Any(g => isSureTitle(g.Codes[1] + 1))) return false;
            // "MATH-196", its time, "OLN128", "IDS-489" and the next time: the classes are written in one way
            if (n > 0 && groups[0].Codes.Count == 1 && !hasRoom(groups[0].Codes[0], groups[0].Time)
                && (isRoomCode(a) || Enumerable.Range(0, groups.Count).All(k => k == n - 1 || groups[k].Time + 1 < rows.Count && rows[groups[k].Time + 1].part == Part.place && !Has(rows[groups[k].Time + 1].line, isOfClass)))
                && b == a + 1 && style(b) == style(groups[0].Codes[0]) && style(a) != style(b)) return false;
            // "Baker 357" under "TBA" is the room of the class above, where the classes are written like "KIN 274".
            if (n > 0 && isRoomCode(a) && Has(rows[a].line, "^[A-Z][a-z]") && !groups.Any(g => g.Codes[0] != a && Has(rows[g.Codes[0]].line, "^[A-Z][a-z]"))) return false;
            // "CS 2028" over "MUS 500", "001", "Lecture", where the other classes have one code and those lines: what someone studies
            if (n == 0 && b == a + 1 && groups.Count > 2 && twos.Count == 1 && under.Count > 2 && lines.Skip(1).All(l => l.SequenceEqual(under))) return false;
            // "ZOO 197", "Human Anatomy", "Alan Turing", "DIET 474", "Data Structures", "TBA": each has a title and who teaches it
            bool isSaid(Row row) => (row.part == Part.other || isTeacher(row)) && !Has(row.line, StatusLine + "|" + CampusName + """|(?i)^\W*main\W*$""");
            if (b > a + 2 && d2Rows(a + 1, b).Count(isSaid) > 1 && d2Rows(a + 1, b).All(r => r.part == Part.other || isTeacher(r)) && d2Rows(b + 1, group.Time).Take(2).Count(r => isSaid(r) || Has(r.line, NotYetKnown)) == 2) return false;
            return isPair;
        }
        if (groups.Count > 1 && !areTitlesOver && (areAlike || areUntitled || areInParts || areSecondsRooms)
            && (codes.Count == 0 || twos.Count == groups.Count && codes.All(k => !rows[k].bare) || codes.Count == 1 && twos.Count > 1 && style(groups[0].Codes[0]) == style(codes[0]) && twos.All(g => style(g.Codes[0]) == style(codes[0]) && style(g.Codes[1]) != style(codes[0])))
            && groups.Select((group, n) => (group, n)).All(x => isPairing(x.n, x.group)))
        {
            // "SCI 210" right over a second time is another room of the class above, and so is "SCI 210", "Jane Smith" where she teaches in the first one. With
            // someone else there it can be a class.
            foreach (var i in untimedClasses) rows[i].bare = false;
            var buildings = twos.Select(g => letters(g.Codes[1])).ToHashSet();
            var areOverTimes = twos.Count > 0 || groups.Any(g => hasRoom(g.Codes[0], g.Time));
            Row? numberLine(int n) => d2Rows(groups[n].Codes[0], groups[n].Time).FirstOrDefault(r => r.part != Part.course && r.part != Part.dates && Has(r.line, """(?:^|\D)\d{5}\W*$"""));
            for (var n = 0; n < groups.Count; n++)
            {
                var group = groups[n];
                var isSecond = isSecondRoom(n);
                // "Class Nbr 11347" under it is the number of a class, as "Class Nbr 14397" is under the first one.
                if (group.Codes.Count == 1 && n > 0 && numberLine(n)?.line is { } number && numberLine(0)?.line is { } firstNumber && Replace("""\d+""", number, "#") == Replace("""\d+""", firstNumber, "#") && !rows.Take(group.Codes[0]).Any(r => r.line == number)
                    && !(Has(rows[group.Codes[0]].line, "^[A-Z][a-z]") && Has(rows[groups[0].Codes[0]].line, "^[A-Z]{2}") && twos.Any(g => letters(g.Codes[1]) == letters(group.Codes[0]))))
                {
                    rows[group.Codes[0]].bare = false;
                    continue;
                }
                if (group.Codes.Count == 1 && (isWithoutCode(group) || areSecondsRooms && !isRoomCode(group.Codes[0]) || ofEach.Contains("title") && ofEach.IsSubsetOf(own(n)) && isNamedCode(group.Codes[0]) && !isUnderKind(group.Codes[0]) && !rows.Take(group.Codes[0]).Any(r => r.line == rows[group.Codes[0] + 1].line)))
                {
                    rows[group.Codes[0]].bare = false;     // a class, though it has no such room
                    continue;
                }
                var last = group.Codes[^1];
                if (!(group.Codes.Count == 2 || n > 0 && isRoomCode(last) && (buildings.Contains(letters(last)) || isSecond))) continue;
                var under = Enumerable.Range(last + 1, group.Time - last - 1).Where(k => rows[k].part is Part.other or Part.place).ToList();
                var isSame = under.Any(i => !Has(rows[i].line, """\d""") && rows.Take(last).Any(r => r.line == rows[i].line));
                if (group.Codes.Count == 1 && (rows[group.Time].part != Part.time || hasRoom(last + 1, group.Time))) continue;     // it has a room or no time
                // "MUS 302" over "Online" is a class, though "MUS 197" is a room.
                if (group.Codes.Count == 1 && isElsewhere(group) && (under.Count > 1 || !under.Any(k => Has(rows[k].line, NotYetKnown)))) continue;
                if (group.Codes.Count == 1 && under.Count > 0 && !isSame && (!areRoomsTaught.Contains(true) || under.Count > 1)) continue;
                var isUnder = d2Rows(group.Time, n + 1 < groups.Count ? groups[n + 1].Codes[0] : rows.Count).Any(r =>
                    r.part == Part.place && !isTeacher(r) && Has(r.line, """\d""") && !Has(r.line, isOfClass + """|^\W*\d[\d.]*\W*$"""));
                rows[last].part = !isUnder ? Part.place : rows[last - 1].part == Part.kind || group.Codes.Count == 1 || d2Rows(group.Codes[0], last).Any(r => Has(r.line, TimelessWords)) ? Part.note : Part.other;
                rows[last].bare = false;
                // Where no time has a room over it, it can be the room of the time above just as well.
                pairedRooms.Add(last);
                if (!areOverTimes && !isUnderKind(last)) eitherRooms.Add(last);
                if (group.Codes.Count != 1) { rows[group.Codes[0]].bare = false; continue; }
                // Who teaches stands under the room, or over it, as in another meeting.
                if (isSame) foreach (var i in under) rows[i].part = Part.note;
                var above = groups[n - 1].Time;
                for (var i = above + 1; i < last; i++)
                    if (rows[i].part == Part.other && !Has(rows[i].line, OtherWords) && (isSecond && isSomeone(i) && twos.All(g => rows[g.Codes[0]].course != null) || rows.Take(above).Any(r => r.line == rows[i].line))) rows[i].part = Part.note;
            }
        }
    }
}

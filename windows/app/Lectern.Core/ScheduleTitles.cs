// Which calendar titles are classes: a port of what app/schedule.swift does with an event's title. A title is a class
// when it has a course code or a name from a class's word list, and is no lab, office hour or exam. The rules for
// timetables written as free text are not here.
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>Sure is false when only its place in the title says that the code is a class: "UA 1234" is a flight.</summary>
internal sealed record Meeting(string Course, string Kind, string ClassName, string Room, bool Sure);

internal static class ScheduleTitles
{
    static readonly TimeSpan Patience = TimeSpan.FromSeconds(1);

    static Regex Re(string pattern) => Cache.GetOrAdd(pattern, static p => new Regex(p, RegexOptions.CultureInvariant, Patience));
    static readonly System.Collections.Concurrent.ConcurrentDictionary<string, Regex> Cache = new();

    static bool Has(string text, string pattern) => Re(pattern).IsMatch(text);
    static string Replace(string pattern, string text, string with = " ") => Re(pattern).Replace(text, with);
    static GroupCollection? First(string pattern, string text) => Re(pattern).Match(text) is { Success: true } m ? m.Groups : null;

    /// <summary>The class an event is, or null. `placed`: the calendar gives the room in a field of its own.</summary>
    public static Meeting? Read(string title, bool placed, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes)
    {
        // A title this long is a description, and to try every pattern on it takes long.
        if (title.Length is 0 or > 300) return null;
        try { return ReadTitle(title, placed, nicknames, classes); }
        catch (RegexMatchTimeoutException) { return null; }
    }

    static Meeting? ReadTitle(string line, bool placed, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes)
    {
        var said = Kind(line);
        if (said == "skip") return null;
        var read = FindCode(line, classes, placed);

        // "Calculus TUT 0101" is a tutorial, though "TUT 0101" looks like a room behind the name.
        Meeting? Found((string Course, string Kind, string ClassName) m, string course, string room)
        {
            if (said == "tutorial" && !nicknames.Any(n => n.ClassName == m.ClassName && n.Tutorials)) return null;
            var own = First(@"^(.+) 0\d{1,2}$", room);
            var isSection = own is not null && nicknames.Any(n => n.ClassName == m.ClassName && (" " + n.Word.ToLowerInvariant()).EndsWith(" " + own[1].Value.ToLowerInvariant(), StringComparison.Ordinal));
            return new(course, said == "tutorial" ? "tutorial" : m.Kind, m.ClassName, isSection ? "" : room, true);
        }

        // "Calc Lecture SCI 205" is the class a word list calls Calc.
        var named = read is { Loose: false } || nicknames.Count == 0 ? null : Named(line, nicknames);
        if (named is { } m)
        {
            var listed = Plain(m.Course.Replace(" ", ""));
            var at = nicknames.Where(n => n.ClassName == m.ClassName).Select(n => line.IndexOf(n.Word, StringComparison.OrdinalIgnoreCase)).Where(i => i >= 0).ToList();
            int? name = at.Count > 0 ? at.Min() : null;
            // "MATH 101 Calc" has the class's own code before its name.
            bool BeforeName(Code own) => name is { } n && own.At + own.Length <= n
                && (Subjects.Contains(Letters(own.Text)) || Time(line) is not { } t || own.At < t.At || Room(line, own.Text).Length > 0);
            if (WordLists.IsCourseCode(listed))
            {
                // "CHEM 102 Chemistry" is not the Chemistry whose list has CHEM 101.
                var same = Re($@"\b{Letters(listed)}[ \t*-]?\d{{2,4}}[A-Z]?\d?\b(?!(?<=\D\d\d):\d)").Matches(line)
                    .Select(x => Plain(string.Concat(x.Value.Where(char.IsLetterOrDigit)))).ToList();
                // "Orgo CHEM 1800" is the CHEM 241 whose list asks for Orgo, in a room.
                var length = listed.Count(char.IsDigit);
                var after = name is { } n && (read is null || read.At > n);
                var other = same.FirstOrDefault(c => after ? c.Count(char.IsDigit) == length : c.Count(char.IsDigit) <= length);
                if (other is not null && !same.Contains(listed)) { read = new(other, true); named = null; }
                // Nor is "MAT 185 Linear Algebra" the Linear Algebra whose list has MAT188.
                else if (read is { } own && Plain(own.Text) != listed && same.Count == 0 && BeforeName(own)) named = null;
            }
            else if (read is { } own)
            {
                var code = own.Text;
                // "PHYS 110 Physics" is the Physics whose list has no code. "MATH 151" in "Physics Building 205" is in a building.
                var building = !nicknames.Any(n => n.ClassName == m.ClassName && Has(line, $@"(?i)(?<!\w){Regex.Escape(n.Word)}(?!\w)(?! (?:{BuildingNames})\b)"));
                if (m.ClassName.ToUpperInvariant().StartsWith(Letters(code), StringComparison.Ordinal) || (!building && BeforeName(own))) return Found(m, code, Room(line, code));
                // "Calculus (MATH 151)" and "Calculus - MATH 151" have it behind the name.
                if (!building && Subjects.Contains(Letters(code)) && own.At < (Time(line)?.At ?? int.MaxValue) && Has(line[..own.At], @"(?:[(\[]| - )$"))
                    return Found(m, code, Room(line, code));
                if (building) named = null;
            }
        }
        if (named is null && read is { } usual)
        {
            var code = usual.Text;
            var kind = said ?? "lecture";
            var name = classes.GetValueOrDefault(code)
                ?? nicknames.FirstOrDefault(n => string.Concat(n.Word.ToUpperInvariant().Where(c => !char.IsWhiteSpace(c))) == code)?.ClassName ?? code;
            if (kind == "tutorial" && !nicknames.Any(n => (n.Code == code || n.ClassName == name) && n.Tutorials)) return null;
            return new(code, kind, name, Room(line, code), usual.Sure || said is not null || classes.ContainsKey(code));
        }
        if (named is not { } found) return null;
        var place = read is { } r ? Room(line, r.Text) : "";
        return Found(found, found.Course, place.Length == 0 ? Room(line, found.Course) : place);
    }

    // MARK: names from the word lists

    /// <summary>A title that is a nickname alone, or with "Lecture"/"Lec", is a lecture; with "Tut"/"Tutorial" a tutorial,
    /// kept only for classes that ask. Anything else behind the name ("Calc Lab") is neither.</summary>
    static (string Course, string Kind, string ClassName)? ClassMeeting(string title, IReadOnlyList<Nickname> nicknames)
    {
        var folded = Replace(@"\s+", Replace(@"[,:;]+", title)).Trim();
        if (folded.Length == 0) return null;
        foreach (var name in (string[])[folded, WithoutKind(folded)])
        {
            var lower = (name + " ").ToLowerInvariant();
            if (nicknames.FirstOrDefault(n => lower.StartsWith(n.Word.ToLowerInvariant() + " ", StringComparison.Ordinal)) is not { } n) continue;
            var rest = name[Math.Min(n.Word.Length, name.Length)..].ToLowerInvariant().Trim(' ', '-', '–', '—', '(', ')', '[', ']', '|');
            string kind;
            // "Lecture (LEC)" says it twice.
            if (rest.Length == 0 || Has(rest, @"^(?:lecture|lec|class)\.?(?: \((?:lecture|lec))? ?#?\d{0,3}$")) kind = "lecture";
            else if (Has(rest, @"^(?:tutorial|tut)\.?(?: \((?:tutorial|tut))? ?#?\d{0,3}$")) kind = "tutorial";
            else return null;
            if (kind == "tutorial" && !n.Tutorials) return null;
            return (n.Code.Length == 0 ? n.ClassName : n.Code, kind, n.ClassName);
        }
        return null;
    }

    static string WithoutKind(string title) => Replace(@"(?i)^(?:lecture|lec|class) ?\d{0,3}[ :–—|-]+(?=\w)", title, "");

    /// <summary>The class of a word list that a title names. "Year 12 Physics" is one as a whole, and in "Calculus Section
    /// 001" its section stands behind it.</summary>
    static (string Course, string Kind, string ClassName)? Named(string text, IReadOnlyList<Nickname> nicknames)
    {
        var line = Replace(@"^\W*\d{5,6}\b", text);   // "21340 Statistics": its number at the registrar
        // "Physics Building 205" is no Physics.
        var building = First(@"(?i)^\W*(\w.*?) (?:buildings?|bldg|cent(?:re|er)|library|tower|annexe?|complex|pavilion)\b.*\d", line);
        if (building is not null && Time(line) is null && nicknames.Any(n => n.Word.Equals(building[1].Value, StringComparison.OrdinalIgnoreCase))) return null;
        var scrubbed = Replace(@"\s+", Scrub(line)).Trim();
        // "Calculus I, Fall 2026" on Canvas gives the class a second name, which every class has.
        var noName = $@"(?i)\b(?:{SectionNames})\b|{TermWords}";
        foreach (var words in (string[])[scrubbed, WithoutKind(scrubbed)])
            foreach (var n in nicknames)
                if (Has(n.Word, @"\d\d") && !WordLists.IsCourseCode(n.Word) && (words + " ").StartsWith(n.Word + " ", StringComparison.OrdinalIgnoreCase)
                    && Has(Replace(noName, n.Word), "[A-Za-z]{2}")
                    && ClassMeeting(n.Word + " " + TitleWords(words[Math.Min(n.Word.Length, words.Length)..]), nicknames) is { } m)
                    return m;
        if (ClassMeeting(TitleWords(line), nicknames) is { } whole) return whole;
        // "Spanish Literature 001" is another class, and "Calculus Exam 01" is no lecture.
        var bare = Replace($@"(?i)\b(?:{SectionNames})\.? 0\d{{1,3}}\b", line);
        return bare != line && Kind(line) is null or "lecture" ? ClassMeeting(TitleWords(bare), nicknames) : null;
    }

    /// <summary>The name in a title: without its times, its room, its number and its section.</summary>
    static string TitleWords(string text)
    {
        var line = Replace(@"(?i)\b(?:class (?:nbr|number|no|id)|crn|nbr|call (?:number|no))\b\W{0,3}\d{4,6}\b", text);
        var s = Replace($@"\b(?!(?i:{RoomNames})\b)([A-Z][a-z]+|[IVX]+)\s+0\d{{1,3}}\b", Scrub(line), "$1");
        s = Replace(@"[|•·]|(?<=\s\s)(?:and|&|\+|/|-)(?=\s\s)|(?i:\bsect?(?:ion)?\.? ?\d{1,3}\b)|\b0\d{1,3}\b", Replace(RoomWords, s));
        return Replace(@"\s+", s).Trim();
    }

    // MARK: what kind of meeting it is

    /// <summary>A section code: "LEC 0101" is a lecture, "TUT 0102" a tutorial, "PRA 01" or "LAB 001" a lab. A room called
    /// "Lab 102" behind a time is not a lab.</summary>
    static string? SectionKind(string text)
    {
        var l = text.ToLowerInvariant();
        if (Has(l, @"\b(?:pra|lab)\s*\d{4}\b|\btlb\b")) return "skip";
        var lab = Re(@"(?i)\b(?:lab\s*(?:0\d{1,2}|[a-z]\d\d[a-z]?)|pra\s*(?:\d{1,2}|0\d\d|[a-z]\d\d[a-z]?))\b").Match(text);
        if (lab.Success && !Has(l, @"\b(?:lecture|lec)(?:\b|\d)"))
        {
            var written = lab.Value;
            var after = text[(lab.Index + lab.Length)..];
            bool isRoom;
            if (Time(text) is not { } time) isRoom = Has(written, @"[A-Za-z]\d\d$");
            else if (time.At + time.Length > lab.Index || Has(Scrub(after), RoomWords)) isRoom = false;
            else if (!written.StartsWith("LAB", StringComparison.Ordinal)) isRoom = true;
            else
                isRoom = !Has(text[(time.At + time.Length)..lab.Index], @"\b\p{Lu}{2,}(?:&|_[A-Z])?[ \t*-]?\d{2,4}")
                    && Has(Replace(MeetingWords, Scrub(text[..time.At])), @"\p{L}{2}");
            if (!isRoom || Has(written, "(?i)^pra")) return "skip";
        }
        if (Has(l, @"\btut\s*[a-z]?\d{2,4}[a-z]?\b")) return "tutorial";
        if (Has(l, @"\blec\s*\d{2,4}\b")) return "lecture";
        // "Tutorial 07" and "Practical 02" are numbered like a room.
        if (!Has(l, @"\b(?:lectures?|lec)\b"))
        {
            if (Has(l, @"\btutorial\s+(?:\d{2}|[a-z]0\d)\b")) return "tutorial";
            if (Has(l, @"\b(?:practical|laboratory|workshop|seminar)\s+(?:\d{2}|[a-z]0\d)\b")) return "skip";
        }
        // Newcastle titles are "CSC8312/L01/01" (lecture) and "CSC8312/P01/01" (practical).
        if (Has(l, @"/p\d{2}(?:/|\b)")) return "skip";
        if (Has(l, @"/t\d{2}(?:/|\b)")) return "tutorial";
        if (Has(l, @"/l\d{2}(?:/|\b)")) return "lecture";
        return null;
    }

    /// <summary>"lecture", "tutorial", or "skip" (a lab, practical, studio, test, office hour, deadline). Building names with
    /// a room number ("Lab 102") are not a kind.</summary>
    static string? Kind(string text)
    {
        if (SectionKind(text) is { } section) return section;
        var all = Replace(RoomWords, Replace(@"(?i)\btest (?=cent(?:re|er)\b)", Scrub(text, "|")));   // "Test Centre 205" is a place
        if (Has(all, @"(?i)\b(?:lectures?|lec)\b")) all = Replace(@"(?i)\b(?:computer|computing|pc|mac|media|language) labs?\b", all);
        var l = all.ToLowerInvariant();
        var lecture = Has(l, @"\b(?:lectures?|lec)\b");
        if (Has(l, @"\boffice h(?:ou)?rs?\b|\bterm test|\b(?:laboratory|practical|practicle|studio|seminar|workshop|participation|labs?|study(?! of\b))\b")) return "skip";
        // OH is Ohio in "Columbus, OH 43210", and a name in "Lecture LT15 OH MARY ANN".
        if (!lecture && (Has(l, @"\b(?:pracs?|tst|prj)\b") || Has(all, @"(?<![a-z], )\bOH\b(?! \d{5}\b| +[a-z])"))) return "skip";
        if (Has(l, @"\b(?:midterm|exam|quiz|assignment)\b") || (!lecture && Has(l, @"\b(?:midterms|exams|quizzes|assignments|homework|problem sets?|deadline)\b"))) return "skip";
        if (Has(l, lecture ? @"\btut(?:orial)?\b" : @"\btut(?:orials?|s|r)?\b")) return "tutorial";
        if (lecture) return "lecture";
        // "Test 1" and "MATH101 Final", but not "Test-Driven Development" or "Final Project".
        return Has(l, @"\btest\b *#?\d\d?\b|(?:^|[^a-z ]|\d[a-z]|\b[iv]+) *\b(?:test|final)\b *(?:$|[^a-z -]|-(?![a-z]))") ? "skip" : null;
    }

    // MARK: times and dates in a title

    const string DayHalf = @"[ap]\.?m\.?(?![a-z0-9])";
    const string DayHalfOrLetter = @"(?:[ap]\.?m\.?|(?<=\d)[ap])(?![a-z0-9])";
    const string Months = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?";

    static (int At, int Length)? Time(string text)
    {
        var m = Re($@"(?i)(?<!\d)\d{{1,2}}:\d{{2}}\s*(?:{DayHalfOrLetter})?(?:\s*(?:-|to)\s*\d{{1,2}}:\d{{2}}\s*(?:{DayHalfOrLetter})?)?|(?<!\d)\d{{1,2}}\s*{DayHalf}").Match(text);
        return m.Success ? (m.Index, m.Length) : null;
    }

    /// <summary>What is left of a title without its days, dates, times and section codes.</summary>
    static string Scrub(string text, string mark = " ")
    {
        var s = $" {text} ";
        string[] patterns =
        [
            @"(?i)\b(?:mon|tues|wednes|thurs|fri|satur|sun)days?\b",
            $@"(?i)\d{{1,2}}:\d{{2}}\s*(?:{DayHalfOrLetter})?(?:\s*(?:-|to)\s*\d{{1,2}}:\d{{2}}\s*(?:{DayHalfOrLetter})?)?",
            $@"(?i)\d{{1,2}}\s*{DayHalf}(?:\s*(?:-|to)\s*\d{{1,2}}(?::\d{{2}})?\s*(?:{DayHalfOrLetter})?)?",
            @"\d{4}[-/]\d{2}[-/]\d{2}",
            $@"(?i)\b({Months})\.?\s+\d{{1,2}}(?:st|nd|rd|th)?(?:,?\s+\d{{4}})?\b",
            @"\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b",
            @"(?i)\b(?:LEC|TUT|PRA|LAB|SEM)\d{4}\b",
        ];
        foreach (var pattern in patterns) s = Replace(pattern, s, mark);
        return s;
    }

    // MARK: course codes

    /// <summary>Loose: it is not in one piece, so a room can be written the same way.</summary>
    sealed record Code(string Text, bool Loose, bool Sure = true, int At = 0, int Length = 0);

    static readonly HashSet<string> Subjects = new(Words("""
        ACC ACCT ACG ACTG AERO AFAM AFST AGRO AMH AMST ANSC ANT ANTH APPH APPM APSC ARAB ARTH ASEN ASTR ASTU ATLS BADM BCHM BCIS BIO BIOC BIOE BIOL BIOS BLAW BMED
        BMEN BUAD BUSI BUSN CBIO CGSC CHBE CHEG CHEM CHEN CHIN CHM CINE CIS CIVE CIVL CJUS CMPE CMPT CMPUT CMSC CMST COGS COMM COMP COMS COP COSC CPSC CRCJ CRIJ
        CRIM CRJU CRWR CS CSC CSCE CSCI CSE CVEN CYBR DANC DATA DRAM DSCI EBIO ECE ECED ECEN ECN ECO ECON ECOR ECSE EDCI EDPS EECE EECS EEL EESC EGN ELEC ELED
        ELEN EML ENC ENEE ENGE ENGG ENGL ENGR ENSC ENTO ENTR ENVE ENVR ENVS EOSC EPID ESCI ETHN EXSC FDSC FILM FIN FINA FNCE FRE FREN FRN GEB GEEN GENE GEOG GEOL
        GEOS GER GERM GNDR GOVT GREK GWST HDFS HIS HIST HNFE HORT HSCI HUMA INFO INTA IPHY ISEN ISOM ISTM ISYE ITAL ITEC JAPN JOUR JPNS JRMC KINE KINS KNES KORE
        LATN LAWS LEGL LING LIT MA MAC MAT MATH MATHS MBIO MCDB MCEN MCRO MECH MEEN METR MGF MGMT MGT MIBO MICR MIST MKT MKTG MTH MUSC MUSI NATS NESC NEUR NSCI
        NURS NUTR OPIM ORIE PHAR PHI PHIL PHRM PHY PHYS PLSC POL POLI POLS PORT PSC PSCI PSY PSYC PSYCH PSYO PUBH PUBP REL RELG RELI RELS RUSS SOC SOCI SOCW SOCY
        SOSA SOWK SPA SPAN SPCH SPED SPN STA STAT STATS SWRK SYG SYSC THEA THEO WGSS WGST WMST WRIT WRTG ZOOL
        """));
    static readonly HashSet<string> BuildingCodes = new(Words("AB BA BL GB MB MC MP MS MY NL PB RW SF SS SU TF UC WB WI WW"));
    static readonly HashSet<string> SectionWords = new(Words("LEC TUT PRA LAB SEM SEC SECT"));
    static readonly HashSet<string> PlaceWords = new(Words("""
        HALL ROOM RM BLDG FLOOR LEVEL SUITE UNIT APT CRN WEEK TERM YEAR FALL OPEN FULL WAIT SEATS MAX BLOCK GROUP GATE TOWER GYM AULA RAUM SAAL SALLE SALA ZAAL AMPHI
        """));
    static readonly HashSet<string> MonthWords = new(Words("JAN FEB MAR MARCH APR APRIL MAY JUN JUNE JUL JULY AUG SEP SEPT OCT NOV DEC"));
    static readonly HashSet<string> DayWords = new(Words("MWF MW WF MF TTH TR TUTH MTW MTWR MTWTH MTWRF TWR TWTH"));
    static readonly HashSet<string> Weekdays = new(Words("SUNDAY SUN MONDAY MON TUESDAY TUE TUES WEDNESDAY WED THURSDAY THU THUR THURS FRIDAY FRI SATURDAY SAT"));
    static readonly HashSet<string> PhoneWords = new(Words("TEL PHONE PH CALL CELL FAX TEXT SMS TTY MOB HOME WORK DEPT EXT ID"));
    static readonly HashSet<string> LongWords = new(Words("""
        LECTURE TUTORIAL SECTION SEMINAR LABORATORY PRACTICAL WORKSHOP BUILDING CLASSROOM AUDITORIUM THEATRE THEATER CENTRE CENTER LIBRARY STUDIO OFFICE CAMPUS
        MONDAY TUESDAY WEDNESDAY THURSDAY FRIDAY SATURDAY SUNDAY JANUARY FEBRUARY AUGUST SEPTEMBER OCTOBER NOVEMBER DECEMBER WINTER SPRING SUMMER AUTUMN SEMESTER
        COURSE MODULE SESSION PERIOD FLIGHT CHAPTER READING REVIEW NUMBER MEETING PROJECT ENROLLED CREDITS
        """));

    static string[] Words(string s) => s.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);

    const string PhoneNumber = @"(?<!\d)\(?[2-9]\d\d\)?[-. ] ?[1-9]\d\d[-. ]\d{4}(?!\d)";
    const string ZoomNumber = @"[2-9]\d\d[- ]\d{3,4}[- ]\d{4}(?!\d)";
    const string PhoneWithSigns = @"(?<!\d)(?:\([2-9]\d\d\) ?|[2-9]\d\d[-.]|[2-9]\d\d (?=\d{3}[-.]))[2-9]\d\d[-.]\d{4}(?!\d)";
    /// <summary>A building and its room number, as in "Hall 1130". A course can be written the same way.</summary>
    const string RoomWords = @"\b[A-Za-z][A-Za-z]{1,12}\s+[A-Z]?\d{2,4}[A-Z]?\b";
    const string SectionAfter = @"(?i)^[\s|,:(\[-]*(?:(?:lecture|class|section|lec|sect?|tut|tutorial)\b|(?:lec|sec|tut)\d|0\d{1,3}\b(?!:\d|\s*-\s*\d{4})|\d{3}\b|[a-z]0\d\b)";
    const string CourseLabel = @"(?i)(?:(?<!requisite )\b(?:course|class|subject|module|unit|paper|event|what)(?: (?:name|code|title|number|id|no\.?))?|(?:^|\t|\s\s|[^\w\s])\s*(?:code|name|title)) ?[:=]\s*$";
    const string RoomLabel = @"(?i)\b(?:(?:class)?room|rm|loc|location|where|building|bldg|venue|place)(?: (?:name|code|number|no\.?))? ?[:=]\s*$";
    const string WordsBefore = @"(?i)\b(?:(?:hall|room|rm|bldg|building|floor|level|suite|unit|crn|week|period|block)\b\.?\s*[a-z]?\d+[a-z]?|(?:fa|spr?|aut?|wi?n|wi|sum?|[fsw]s) ?(?:20)?\d\d|fall|winter|spring|summer|autumn|term|semester|crn|enrolled|registered|waitlisted|status|course|class|section|sect?|lecture|lec)\b";
    const string MeetingWords = @"(?i)\b(?:class(?:es)?|lectures?|tutorials?|lab(?:oratory)?s?|practicals?|seminars?|workshops?|studios?|discussions?|recitations?|meets?|meetings?|scheduled?|sections?|groups?|(?:live )?sessions?|days?|dates?|times?|when|weekly|every|from|and|on|at)\b|\b(?!tuth[a-z]?\b)(?:lec|tut|pra|lab|sem|sect?|dis|rec|gr)\.? ?[a-z]?\d{0,4}[a-z]?\b";
    const string BuildingNames = "buildings?|bldg|hall|theat(?:re|er)|auditorium|cent(?:re|er)|tower|wing|block|library|annexe?";
    const string SectionNames = "sect?(?:ion)?|groupe?|gruppe|grupo|grp|class|period|stream|set|cohort|div(?:ision)?|batch|track|lec(?:ture)?";
    const string RoomNames = "hall|room|block|building|theat(?:re|er)|auditorium|amphi|aula|raum|salle|floor|level|wing";
    const string TermWords = @"(?:(?:(?:fall|winter|spring|summer|autumn|semester|sem|term|trimester|quarter|session|year|week|ay|sy|first|second|third)\b(?: \d{1,2}\b)?|\d(?:st|nd|rd|th)\b|20\d\d\b(?: ?[-/–] ?(?:20)?\d\d\b)?)[ ,/()–-]*)++";

    public static bool IsSubject(string letters) => Subjects.Contains(letters);

    static string Letters(string code) => string.Concat(code.TakeWhile(char.IsLetter));

    /// <summary>"MATH101H1" is the course MATH101 on one campus, for half a year.</summary>
    static string Plain(string code) => First(@"^([A-Z]{2,5}\d{2,4})[HY]\d$", code) is { } g ? g[1].Value : code;

    /// <summary>"FA26", "SP 2027": a term, written like a course.</summary>
    static bool IsTerm(string letters, string digits) =>
        letters is "FA" or "SP" or "SPR" or "AU" or "AUT" or "WI" or "WN" or "WIN" or "SU" or "SUM" or "FS" or "SS" or "WS" or "FW" or "AY"
        && (digits.Length == 2 || Has(digits, @"^20[23]\d$"));

    static bool IsSchoolYear(string text) => First(@"^(20[2-9]\d) ?[-/] ?(?:20)?(\d\d)\b", text) is { } g
        && (int.Parse(g[1].Value) + 1) % 100 == int.Parse(g[2].Value);

    /// <summary>"HALL 1130", "OCT 22", "FA 2026" and "MWF 205" are written like a course code.</summary>
    static bool IsNoCourse(string letters, string digits, string gap = " ")
    {
        if (PlaceWords.Contains(letters)) return letters != "RM" || gap.Length > 0;
        if (letters is "OF" or "AND" or "THE" or "FOR") return Has(digits, @"^20[2-9]\d$");
        if (Weekdays.Contains(letters)) return true;
        if (DayWords.Contains(letters)) return digits.Length == 2 || letters.Length > 2;
        if (MonthWords.Contains(letters)) return digits.Length == 2 || Has(digits, @"^(?:19\d|20[2-9])\d$");
        return IsTerm(letters, digits) && digits.Length == 4;
    }

    /// <summary>"1100-1215" is a time when a class can be that long. "2026-2027" and "1331-1332" are not.</summary>
    static bool IsClockRange(string text)
    {
        if (First(@"^([01]\d|2[0-3])([0-5]\d)\s*(?:-|to)\s*([01]\d|2[0-3])([0-5]\d)(?![\d-])", text) is not { } g) return false;
        var minutes = int.Parse(g[3].Value) * 60 + int.Parse(g[4].Value) - int.Parse(g[1].Value) * 60 - int.Parse(g[2].Value);
        return minutes is >= 20 and <= 720;
    }

    /// <summary>A subject that is longer than most, or a number of another shape: "PHYSICS 140", "COMPSCI 1026A", "MATH 1ZA3".</summary>
    static Code? LongCourse(string text)
    {
        foreach (Match m in Re(@"\b([A-Z]{6,12}[ \t*-]?\d{2,4}[A-Z]?\d?|[A-Z]{2,12}[ \t*-]?[1-7](?:[A-Z]\d\d|[A-Z]{2}\d)|[A-Z]{3}[1-4][C-ELMPUW]1)\b(?!(?<=\D\d\d\d):\d)").Matches(text))
        {
            var code = string.Concat(m.Value.Where(char.IsLetterOrDigit));
            var letters = Letters(code);
            // A picture can give MATH1O10 for MATH1010, so in a short one the letters are not only O and I.
            if (letters.Length < 6 && !Has(code[letters.Length..], "[A-HJ-NP-Z]")) continue;
            if (LongWords.Contains(letters) || PlaceWords.Contains(letters) || SectionWords.Contains(letters) || MonthWords.Contains(letters) || Weekdays.Contains(letters)) continue;
            var named = Has(text[(m.Index + m.Length)..], SectionAfter) || Has(text[..m.Index], CourseLabel);
            // After a title it can be a room, unless its section follows.
            if (!named && Has(Replace(WordsBefore, Scrub(text[..m.Index])), "[A-Za-z]{3}")) continue;
            return new(code, false, named, m.Index, m.Length);
        }
        return null;
    }

    /// <summary>"COMPSCI1026A" and "MATH1ZA3".</summary>
    internal static bool IsLongCourseCode(string code) => LongCourse(code)?.Length == code.Length;

    /// <summary>The course code in a title ("MATH101", "MATH 101", "CS110A", "MATH101H1", "CIS*1300"). A section, a room
    /// and a date in capitals are not codes. A code a word list names wins over one that merely looks like one.
    /// `placed`: the room has a field of its own, so a code at the start of the title is no room.</summary>
    static Code? FindCode(string text, IReadOnlyDictionary<string, string> classes, bool placed)
    {
        var lead = text.Length - text.TrimStart().Length;
        var time = Time(text);
        var longer = LongCourse(text);
        string Label(int at) => text[Math.Max(0, at - 40)..at];
        // "Title: SPANISH 101" behind "Course: SPAN 101" is only its title.
        if (longer is not null && Has(Label(longer.At), CourseLabel) && FindCode(text[..longer.At], classes, false) is null) return longer;
        Code? found = null;
        bool first = true, weak = false;
        foreach (Match m in Re(@"\b([A-Z]{2,5})(?:&|(_[A-Z]))?([ \t*-]?)(\d{2,4})([A-Z]?\d?)\b(?!(?<=\D\d\d):\d)").Matches(text))
        {
            var letters = m.Groups[1].Value;
            var marked = m.Groups[2].Success;
            var gap = m.Groups[3].Value;
            var digits = m.Groups[4].Value;
            var tail = m.Groups[5].Value;
            var before = text[..m.Index];
            var after = text[(m.Index + m.Length)..];
            if (Has(Label(m.Index), RoomLabel)) continue;
            // Phone numbers and the numbers of meetings.
            if (!Subjects.Contains(letters) && !(letters == "ID" && m.Index == lead && time is not null)
                && Has(digits + tail + after, "^" + (letters == "ID" ? ZoomNumber : PhoneWords.Contains(letters) ? PhoneNumber : PhoneWithSigns))) continue;
            // "TR" and then 77610, the number of a class, in the next column
            if (DayWords.Contains(letters) && (digits + tail).Count(char.IsDigit) > 4) continue;
            // The 10 of "10:00", and "AM 205" in "9:00 AM 205".
            if (time is { } t && m.Index < t.At + t.Length && t.At < m.Index + m.Length) continue;
            if (gap.Length > 0)
            {
                if (letters is "AM" or "PM" && Has(before, @"\d ?$")) continue;
                if (digits.Length == 2 && tail.Length == 0 && Has(after, @"^ ?[AaPp]\.?[Mm]\b")) continue;
            }
            var whole_ = letters + digits + tail;
            var code = classes.ContainsKey(whole_) ? whole_ : Plain(whole_);
            if (!WordLists.IsCourseCode(code) && !WordLists.IsCourseCode(whole_)) continue;
            // "MATH 1300 SEC 110" is a section, even where a word list has the course SEC 110.
            if (classes.ContainsKey(code) && (first || !SectionWords.Contains(letters))) return new(code, false, true, m.Index, m.Length);
            // "SEC 110" is a course on Security, unless a course came first.
            if (SectionWords.Contains(letters) && (letters != "SEC" || !first || digits.StartsWith('0'))) { first = false; continue; }
            // "BLDG 341 Hall 1130" is a class on buildings, and "BLDG 12 Room 204" is one.
            var onBuildings = first && letters is "BLDG" or "APT" && digits.Length == 3 && !Has(Scrub(before), "[A-Za-z]{2}")
                && (Has(after, @"(?i)^[\s|,:(\[-]*(?:lecture|class|section|lec|sect?|tut|tutorial)\b")
                    || (Has(Scrub(after), RoomWords) && !Has(after, @"(?i)^\W*(?:room|rm|floor|level|suite|unit)\b")));
            if ((IsNoCourse(letters, digits, gap) && !onBuildings) || (letters == "ID" && digits.Length + tail.Length > 4) || IsSchoolYear(digits + after)) continue;
            // "BA101 lecture", but not the room of "SF1101 lecture CSC108".
            if (code.Count(char.IsLetter) >= 2 && Letters(code) is { Length: 2 } two && BuildingCodes.Contains(two)
                && !(placed && m.Index == lead) && !(gap.Length == 0 && Has(after, @"^ (?:lecture|tutorial)\b(?!.*\b[A-Z]{2,5}\d{3})"))) continue;
            if (gap == "-" && digits.Length < 3) continue;
            var four = gap.Length > 0 && gap != "*" && !marked && digits.Length == 4 && tail.Length == 0;
            // Written like a room or some other number, so it counts only in the place of a course.
            var doubtful = four || (gap == "-" && !marked);
            if (doubtful && (IsClockRange(digits + after) || Has(before, @"(?i)(?:\b(?:in|at|room|rm|bldg|building)\.?|@)\s*$"))) continue;
            var labelled = Has(Label(m.Index), CourseLabel);
            var named = labelled || Has(after, SectionAfter) || (Has(before, " - $") && Has(after, @"^ - [A-Z0-9]{1,4}\s*$"));
            var known = Subjects.Contains(letters);
            // A title that is only "MATH 1300" is a class, and one that is only "UA 1234" a flight.
            var alone = known && !Has(before + after, @"\w");
            var next = new Code(code, gap.Length > 0 && gap != "*" && !marked, !doubtful || named || alone, m.Index, m.Length);
            // In "SCI-205, Course: MATH 151" the first is a room.
            if (labelled && !IsTerm(letters, digits) && (found is null || (!found.Sure && !Subjects.Contains(Letters(found.Text))))) return next;
            if (found is { } was)
            {
                var between = text[(was.At + was.Length)..m.Index];
                var close = !Has(between, @"[A-Za-z0-9/&]");
                var written = text.Substring(was.At, was.Length);
                var wasFour = Has(written, @"[ \t]\d{4}$");
                var apart = Has(written, "[\t-]");
                var unknown = !Subjects.Contains(Letters(was.Text));
                // "FA26 MATH101" and "SEC 110 MATH 101": the first is no course.
                if (weak) { if (close) { found = next; weak = false; } }
                // "OPEN | 25 | MATH101" and "LH-101 CS 110" have something else first.
                else if ((wasFour || apart) && unknown && !Has(between, @"(?i)\b(?:pre|co)-?req")
                    && ((gap.Length == 0 && (known || digits.Length + tail.Length > 4)) || (known && !doubtful && time is { } x && x.At + x.Length <= was.At)
                        || (apart && close && (known || gap.Length == 0 || Has(written, @"\t\d\d$"))))) found = next;
                // "SCI 2050 QRS101": the second is surer. In "HIST 1133 LIB335" it is the room.
                else if (wasFour && !doubtful && (unknown || known)
                    && (gap.Length == 0 ? close || (named && !Has(Scrub(between), "[A-Za-z0-9]"))
                                        : close && (named || (tail.Length > 0 && digits.Length != 3) || (known && !was.Sure && unknown)))) found = next;
                continue;
            }
            if (doubtful && !first && !known) continue;
            // "Calculus I Lecture SCI 2050" names no course, and "Calculus I (MATH 1300) SCI 205" does.
            if (doubtful && !known && !placed && !named && Has(Replace(WordsBefore, Scrub(before)), "[A-Za-z]{3}")
                && !Has(Scrub(after), @"\b[A-Z][A-Za-z]{1,12} ?[A-Z]?\d{2,4}")) continue;
            // In "PHYSICS 140 LEC WEIS 170" the second is the room.
            if (gap.Length > 0 && longer is not null && longer.At < m.Index)
            {
                var between = text[(longer.At + longer.Length)..m.Index];
                if (doubtful || longer.Sure || Has(between, @"(?i)\blec") || (!known && !named && Time(between) is not null)) return longer;
            }
            first = false;
            weak = letters is "SEC" or "RM" || IsTerm(letters, digits);
            found = next;
        }
        // "Math 101" at the start of a title.
        if (found is null && First(@"^\W*([A-Z][a-z]{2,4}) ?([1-9]\d{2,3}[A-Z]?)\b(.*)", Scrub(text)) is { } g)
        {
            var (word, number, rest) = (g[1].Value, g[2].Value, g[3].Value);
            // "Bus 504 home", "Work 1700-2100" and "Call 555-123-4567" are no classes.
            if (!IsNoCourse(word.ToUpperInvariant(), number) && !IsClockRange(number + rest) && !Has(number + rest, "^" + PhoneNumber)
                && !Has(rest, @"^ *(?!(?:lecture|lec|class|section|sec|with|in|at|online|tutorial|tut)\b)[a-z]"))
            {
                var at = text.IndexOf($"{word} {number}", StringComparison.Ordinal);
                var length = word.Length + number.Length + 1;
                if (at < 0) (at, length) = (Math.Max(0, text.IndexOf(word + number, StringComparison.Ordinal)), length - 1);
                return new(word.ToUpperInvariant() + number, true, Has(rest, SectionAfter) || (Subjects.Contains(word.ToUpperInvariant()) && !Has(rest, @"\w")),
                    at, Math.Min(length, text.Length - at));
            }
        }
        return found ?? longer;
    }

    // MARK: rooms

    static string Blank(string s, int at, int length) => s[..at] + new string(' ', length) + s[(at + length)..];

    /// <summary>The building and number in a title, for a calendar that names no place of its own.</summary>
    static string Room(string line, string course)
    {
        var s = Scrub(line);
        var from = 0;
        var letters = Letters(course);
        var digits = course[letters.Length..].TrimStart(' ');
        if (letters.Length > 0 && digits.Length > 0)
        {
            var places = Re($@"\b{letters}(?:&|_[A-Z])?[ \t*-]?{Regex.Escape(digits)}").Matches(s);
            if (places.Count > 0)
            {
                foreach (Match place in places) s = Blank(s, place.Index, place.Length);
                from = places[0].Index;
            }
            else if (s.IndexOf($"{letters} {digits}", StringComparison.OrdinalIgnoreCase) is var at and >= 0)
                s = s[..at] + " " + s[(at + letters.Length + digits.Length + 1)..];
        }
        else if (course.Length > 0) s = s.Replace(course, " ");
        string[] skip = ["lecture", "tutorial", "practical", "practicle", "laboratory", "seminar", "workshop", "office", "lec", "tut", "pra", "lab", "sem",
            "sec", "sect", "section", "crn", "fall", "winter", "spring", "summer", "term", "week", "year", "semester", "quarter", "session", "intersession", "max"];
        string twin = "", late = "";
        var timeEnd = Time(line) is { } t ? t.At + t.Length : (int?)null;
        foreach (Match m in Re(@"\b([A-Z][A-Za-z]{1,12})\s+([A-Z]?\d{2,4}[A-Z]?|(?<=Room )\d{5})\b").Matches(s))
        {
            var building = m.Groups[1].Value;
            var number = m.Groups[2].Value;
            var at = line.LastIndexOf($"{building} {number}", StringComparison.Ordinal);
            var isLate = at >= 0 && timeEnd is { } end && end <= at;
            var isLab = building.ToLowerInvariant() == "lab" && number.StartsWith('0') && isLate;
            if (MonthWords.Contains(building.ToUpperInvariant()[..Math.Min(3, building.Length)])
                || (skip.Contains(building.ToLowerInvariant()) && !isLab) || IsTerm(building, number) || building is "OPEN" or "FULL" or "WAIT" or "SEATS") continue;
            if (Has(number + s[(m.Index + m.Length)..], @"^(?:1[5-9]|20)\d\d ?- ?(?:1[5-9]|20)?\d\d\b")) continue;
            if (m.Index < from && m.Value.Contains('\t')) continue;
            if (building.Length > 2 && DayWords.Contains(building.ToUpperInvariant())) continue;
            // "Calculus II 001" is a title and its section, "Hall 08" is a room.
            if (number.StartsWith('0') && Has(building, "^[IVX]+$")) continue;
            if (number.StartsWith('0') && building != building.ToUpperInvariant() && !Has(building, $"(?i)^(?:{RoomNames}|lab)$"))
            {
                if (late.Length == 0 && isLate) late = $"{building} {number}";
                continue;
            }
            // "CS 1331/ECE 2031" is one class of two courses.
            if (Has(s[..m.Index], @"/\s*$")) { if (twin.Length == 0) twin = $"{building} {number}"; continue; }
            return $"{building} {number}";
        }
        return twin.Length == 0 ? late : twin;
    }
}

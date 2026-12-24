// Reading a class schedule the user uploaded (a photo, PDF, .ics, .csv, .json or text) into the same
// ClassSlots the record reminder already uses. Lectures, and tutorials of classes that ask for them
// (`@remind: lectures, tutorials`); labs, practicals, studios and office hours are left out, as they are
// for the calendar. A weekly timetable has no dates, so it is expanded across the next 14 days and the
// saved text is parsed again every 6 hours, which rolls that window forward. An optional start of
// classes holds that window until term begins, and an optional end of classes stops it.
import AppKit
import Vision
import CoreML
import PDFKit
import ImageIO
import CoreText

struct OcrBox {
    var text: String
    var box: CGRect // Vision's normalized rect, origin at the bottom left
}

struct ScheduleReadError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct StoredUpload: Codable {
    var fileName: String
    var text: String
    var startDate: String? = nil // yyyy-MM-dd, the first day of classes, if one was set
    var endDate: String? = nil // yyyy-MM-dd, the last day of classes, if one was set
    var corrections: [ScheduleCorrection]? = nil // made on the lecture schedule, in that order
}

/// A correction made on the lecture schedule. The text stays as it was uploaded: a calendar has dates, breaks and later classes
/// that no week shows.
struct ScheduleCorrection: Codable, Equatable {
    var wrong: String? = nil // the class that is not so, as its weeklyKey; nil when one was missing
    var right: String? = nil // the line that is, "Thursday 15:00 PHYS110 lecture"; nil when the class is only taken out
    var names: [String]? = nil // every name of that class then: its word list can get another code, or another file name
    var newNames: [String]? = nil // the same for the class of the line; nil when it is still that class, at another time
    var zone: String? = nil // where the Mac was: the hours of a calendar are those of its own time zone
    var first: String? = nil // the days between which a lecture that was missing takes place, "2026-09-08"; nil for every week
    var last: String? = nil
}

/// A class as it repeats: weekday, start, course and kind, "5 14:00 MATH101 lecture".
func weeklyKey(_ s: ClassSlot) -> String {
    "\(Calendar.current.component(.weekday, from: s.start)) \(stamp(s.start, "HH:mm")) \(s.course.filter { !$0.isWhitespace }) \(s.kind)"
}

private func plainName(_ name: String) -> String { plainCourseCode(name.uppercased().filter { !$0.isWhitespace }) }
private func isAnyCode(_ name: String) -> Bool { isCourseCode(name) || isLongCourseCode(name) }

/// A lecture as the class that the timetable has under its code, or under its name when it has none. "PHYS 110 Physics" is the Physics whose word list has
/// no code, and so is a "PHYS110" that someone types.
func known(_ s: ClassSlot, in lectures: [ClassSlot]) -> ClassSlot {
    let same = lectures.filter { !$0.isEvent }.first { plainName($0.course) == plainName(s.course) } ?? (isAnyCode(plainName(s.course)) ? nil : lectures.first { !$0.isEvent && $0.className == s.className })
    return same.map { ClassSlot(start: s.start, course: $0.course, kind: s.kind, room: s.room, className: $0.className, end: s.end) } ?? s
}

/// Every name of a lecture's class: its code, with and without a campus, its name, and what its word list calls it.
func classNames(of s: ClassSlot, _ nicknames: [Nickname]) -> [String] {
    var names = [s.course, plainCourseCode(s.course), s.className]
    for n in nicknames where n.className == s.className { names += [n.code, n.word] }
    return names.enumerated().filter { !$1.isEmpty && names.firstIndex(of: $1) == $0 }.map(\.element)
}

typealias Nickname = (word: String, className: String, code: String, tutorials: Bool)

func normalizeSchedule(_ text: String) -> String {
    // A stored timetable is read many times, and mostly has none of these.
    guard text.utf8.contains(where: { $0 == 13 || $0 > 127 }) else { return withoutMargin(text) }
    return withoutMargin(text.replacingOccurrences(of: "\u{feff}", with: "")
        .replacingOccurrences(of: "\u{00a0}", with: " ")
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
        .replacingOccurrences(of: "–", with: "-")
        .replacingOccurrences(of: "—", with: "-")
        .replacingOccurrences(of: "−", with: "-"))
}

/// The same spaces before every line, as in text out of a mail or a chat, say nothing.
private func withoutMargin(_ text: String) -> String {
    guard text.first(where: { $0 != "\n" }) == " " else { return text }
    let lines = text.components(separatedBy: "\n")
    let margin = lines.filter { $0.contains { $0 != " " } }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
    return margin == 0 ? text : lines.map { String($0.dropFirst(min(margin, $0.prefix { $0 == " " }.count))) }.joined(separator: "\n")
}

private let regexLock = NSLock()
private var regexes: [String: NSRegularExpression] = [:]

/// Every line and event of a timetable is tried against the same patterns, and making one costs far more than using it.
private func regex(_ pattern: String) -> NSRegularExpression? {
    regexLock.lock()
    defer { regexLock.unlock() }
    if let kept = regexes[pattern] { return kept }
    let made = try? NSRegularExpression(pattern: pattern)
    regexes[pattern] = made
    return made
}

private func firstMatch(_ pattern: String, _ text: String) -> [String]? {
    guard let re = regex(pattern) else { return nil }
    let range = NSRange(text.startIndex..., in: text)
    guard let m = re.firstMatch(in: text, range: range) else { return nil }
    return (0..<m.numberOfRanges).map { i in
        let r = m.range(at: i)
        guard r.location != NSNotFound, let span = Range(r, in: text) else { return "" }
        return String(text[span])
    }
}

private func replace(_ pattern: String, in text: String, with template: String = " ") -> String {
    guard let re = regex(pattern) else { return text }
    return re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
}

/// "Lecture: Calculus", "LEC 3 - Calculus" → "Calculus"
private func withoutKind(_ title: String) -> String { replace(#"(?i)^(?:lecture|lec|class) ?\d{0,3}[ :–—|-]+(?=\w)"#, in: title, with: "") }

/// A calendar title ("Calc", "Calc - Lecture 3", "Lecture: Calc", "Calc Tut") → the class to record, or nil when the rest of the
/// title is something else ("Calc Lab", "Calc Office hours", "Praxis group work time").
func classMeeting(title: String, nicknames: [Nickname]) -> (course: String, kind: String, className: String)? {
    let folded = replace(#"[,:;]+"#, in: title)
        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
    guard !folded.isEmpty, let (name, n) = [folded, withoutKind(folded)].lazy.compactMap({ name in
        nicknames.first { (name + " ").lowercased().hasPrefix($0.word.lowercased() + " ") }.map { (name, $0) }
    }).first else { return nil }
    let rest = name.dropFirst(n.word.count).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " -–—()[]|"))
    let kind: String
    if rest.isEmpty || has(rest, #"^(?:lecture|lec|class)\.? ?#?\d{0,3}$"#) { kind = "lecture" }
    else if has(rest, #"^(?:tutorial|tut)\.? ?#?\d{0,3}$"#) { kind = "tutorial" }
    else { return nil }
    if kind == "tutorial" && !n.tutorials { return nil }
    return (n.code.isEmpty ? n.className : n.code, kind, n.className)
}

private func matches(_ pattern: String, _ text: String) -> [String] {
    regex(pattern)?.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { (text as NSString).substring(with: $0.range) } ?? []
}

private func has(_ text: String, _ pattern: String) -> Bool {
    guard let re = regex(pattern) else { return false }
    return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
}

/// A timetable section code, read before room stripping: "LEC 0101" or "LEC 001" is a lecture, "TUT 0102" a tutorial,
/// "PRA 01", "LAB 001", "LAB M09A" or "LAB B01" a lab. A room called "Lab 102" is not a lab session, nor "Lab 012" after the time when no
/// other room follows, or at the end of a title whose room is in a field of its own (`roomApart`), and a lecture can be in "Computer Lab 02".
private func sectionKind(_ text: String, roomApart: Bool) -> String? {
    let l = text.lowercased()
    if has(l, #"\b(?:pra|lab)\s*\d{4}\b|\btlb\b"#) { return "skip" }
    // Its place is looked for in the text itself: a letter like "İ" gets longer in lower case.
    if let lab = regex(#"(?i)\b(?:lab\s*(?:0\d{1,2}|[a-z]\d\d[a-z]?)|pra\s*(?:\d{1,2}|0\d\d|[a-z]\d\d[a-z]?))\b"#)?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.range, !has(l, #"\b(?:lecture|lec)(?:\b|\d)"#) {
        let ns = text as NSString, written = ns.substring(with: lab), after = ns.substring(from: NSMaxRange(lab))
        /// "9:00 MATH 1300 LAB 01" has its section behind the course, as in "LEC 01", and "MATH 1300 9:00 LAB 012" its room behind the time.
        func isRoom(behind time: NSRange) -> Bool {
            guard NSMaxRange(time) <= lab.location, !has(scrub(after), roomWords) else { return false }
            guard written.hasPrefix("LAB") else { return true }
            let between = ns.substring(with: NSRange(location: NSMaxRange(time), length: lab.location - NSMaxRange(time)))
            return !has(between, #"\b\p{Lu}{2,}(?:&|_[A-Z])?[ \t*-]?\d{2,4}"#) && has(replace(meetingWords, in: scrub(ns.substring(to: time.location))), #"\p{L}{2}"#)
        }
        let isRoom = roomApart ? !has(after, #"\w"#) : clockSpan(in: text).map { isRoom(behind: $0.range) } ?? has(written, #"[A-Za-z]\d\d$"#)
        if !isRoom || has(written, "(?i)^pra") { return "skip" }
    }
    if has(l, #"\btut\s*[a-z]?\d{2,4}[a-z]?\b"#) { return "tutorial" }
    if has(l, #"\blec\s*\d{2,4}\b"#) { return "lecture" }
    // "Tutorial 07" and "Practical 02" are numbered like a room.
    if !has(l, #"\b(?:lectures?|lec)\b"#) {
        if has(l, #"\btutorial\s+\d{2}\b"#) { return "tutorial" }
        if has(l, #"\b(?:practical|laboratory|workshop|seminar)\s+\d{2}\b"#) { return "skip" }
    }
    // Newcastle titles are "CSC8312/L01/01" (lecture) and "CSC8312/P01/01" (practical).
    if has(l, #"/p\d{2}(?:/|\b)"#) { return "skip" }
    if has(l, #"/t\d{2}(?:/|\b)"#) { return "tutorial" }
    if has(l, #"/l\d{2}(?:/|\b)"#) { return "lecture" }
    return nil
}

/// A building and its room number, as in "Hall 1130". A course can be written the same way.
private let roomWords = #"\b[A-Za-z][A-Za-z]{1,12}\s+[A-Z]?\d{2,4}[A-Z]?\b"#

/// "lecture", "tutorial", or "skip" (a lab, practical, studio, test, office hour, deadline). Building names followed by a
/// room number ("Lab 102", "Studio 150") are not a kind: the session type is whatever word is left.
private func meetingKind(in text: String, roomApart: Bool = false) -> String? {
    if let kind = sectionKind(text, roomApart: roomApart) { return kind }
    /// Without rooms, days and times. These leave a mark: the 14 of "Lab 14:00" is no room number, nor the 1695 of "LAB Fri 1:00PM-3:00PM 1695 BBB".
    func words(_ text: String) -> String {
        let s = replace(roomWords, in: replace(#"(?i)\btest (?=cent(?:re|er)\b)"#, in: scrub(text, with: "|")))   // "Test Centre 205" is a place
        return has(s, #"(?i)\b(?:lectures?|lec)\b"#) ? replace(#"(?i)\b(?:computer|computing|pc|mac|media|language) labs?\b"#, in: s) : s
    }
    let all = words(text), l = all.lowercased(), isLecture = has(l, #"\b(?:lectures?|lec)\b"#)
    if has(l, #"\boffice h(?:ou)?rs?\b|\bterm test|\b(?:laboratory|practical|practicle|studio|seminar|workshop|participation|labs?|study(?! of\b))\b"#) { return "skip" }
    // OH is Ohio in "Columbus, OH 43210", and a name in "Lecture LT15 OH MARY ANN".
    if !isLecture, has(l, #"\b(?:pracs?|tst|prj)\b"#) || has(all, #"(?<![a-z], )\bOH\b(?! \d{5}\b| +[a-z])"#) { return "skip" }
    /// The line without what is only a note there. Behind the days and the time of a class nothing makes it an exam: "MATH101 MWF 9:00-9:50 (homework
    /// due Fridays)", "final: TBA". No exam is on several days, and what stands in brackets behind the time of one day can be either.
    lazy var told: (exam: String, homework: String, final: String) = {
        guard let time = clockSpan(in: text)?.range else { return (l, l, l) }
        let ns = text as NSString, spans = daysOfTime(weekdaySpans(text), in: text), end = max(NSMaxRange(time), spans.map { NSMaxRange($0.range) }.max() ?? 0)
        let head = ns.substring(to: end), plain = words(head + replace(#"\([^)]*\)?"#, in: ns.substring(from: end))).lowercased()
        guard spans.flatMap(\.days).count > 1 else { return (l, plain, l) }
        let near = has(replace(meetingWords, in: scrub(head)), "[A-Za-z]{2}") ? words(head).lowercased() : plain
        return (plain, near, near)
    }()
    let exam = #"\b(?:midterm|exam|quiz|assignment)\b"#, homework = #"\b(?:midterms|exams|quizzes|assignments|homework|problem sets?|deadline)\b"#
    if has(l, exam) && has(told.exam, exam) || !isLecture && has(l, homework) && has(told.homework, homework) { return "skip" }
    // "Lectures and Tutorials", "Lecture (tutorials start in week 2)"
    if has(l, isLecture ? #"\btut(?:orial)?\b"# : #"\btut(?:orials?|s|r)?\b"#) { return "tutorial" }
    if isLecture { return "lecture" }
    // "Test 1" and "MATH101 Final", but not "Test Construction", "Test-Driven Development", "Design and Test" or "Final Project", which can be the name of a course, and not "(no final)".
    let final = #"\btest\b *#?\d\d?\b|(?:^|[^a-z ]|\d[a-z]|\b[iv]+) *\b(?:test|final)\b *(?:$|[^a-z -]|-(?![a-z]))"#
    return has(l, final) && has(told.final, final) ? "skip" : nil
}

/// Two-letter building codes on a timetable ("MB 128", "MY 150") look like course codes and are not.
private let buildingCodes: Set<String> = ["AB", "BA", "BL", "GB", "MB", "MC", "MP", "MS", "MY", "NL", "PB", "RW", "SF", "SS", "SU", "TF", "UC", "WB", "WI", "WW"]

/// "MATH101H1" is the course MATH101 on one campus, for half a year.
func plainCourseCode(_ code: String) -> String {
    firstMatch(#"^([A-Z]{2,5}\d{2,4})[HY]\d$"#, code)?[1] ?? code
}

/// "MATH101H1" is the vocab course MATH101. A code the vocab file names wins; a building code does not.
private func canonicalCourse(_ code: String, classes: [String: String]) -> String {
    classes[code] != nil ? code : plainCourseCode(code)
}

private func isBuildingCode(_ code: String) -> Bool {
    let letters = String(code.prefix { $0.isLetter })
    return letters.count == 2 && buildingCodes.contains(letters)
}

/// Words before a number that are no course: a section of one ("LEC 0101"), or a place or a time of the year ("HALL 1130").
private let sectionWords: Set<String> = ["LEC", "TUT", "PRA", "LAB", "SEM", "SEC", "SECT"]
private let placeWords: Set<String> = ["HALL", "ROOM", "RM", "BLDG", "FLOOR", "LEVEL", "SUITE", "UNIT", "APT", "CRN", "WEEK", "TERM", "YEAR", "FALL", "OPEN", "FULL", "WAIT", "SEATS",
                                       "BLOCK", "GROUP", "GATE", "TOWER", "GYM", "AULA", "RAUM", "SAAL", "SALLE", "SALA", "ZAAL", "AMPHI"]
private let monthWords: Set<String> = ["JAN", "FEB", "MAR", "MARCH", "APR", "APRIL", "MAY", "JUN", "JUNE", "JUL", "JULY", "AUG",
                                       "SEP", "SEPT", "OCT", "NOV", "DEC"]
private let dayWords: Set<String> = ["MWF", "MW", "WF", "MF", "TTH", "TR", "TUTH", "MTW", "MTWR", "MTWTH", "MTWRF", "TWR", "TWTH"]

/// Subjects that hardly any building is named after. "Calculus I MATH 1300" has the course after the title, and "Calculus I SCI 2050" a room.
private let subjects = Set("""
    ACC ACCT ACG ACTG AERO AFAM AFST AGRO AMH AMST ANSC ANT ANTH APPH APPM APSC ARAB ARTH ASEN ASTR ASTU ATLS BADM BCHM BCIS BIO BIOC BIOE BIOL BIOS BLAW BMED \
    BMEN BUAD BUSI BUSN CBIO CGSC CHBE CHEG CHEM CHEN CHIN CHM CINE CIS CIVE CIVL CJUS CMPE CMPT CMPUT CMSC CMST COGS COMM COMP COMS COP COSC CPSC CRCJ CRIJ \
    CRIM CRJU CRWR CS CSC CSCE CSCI CSE CVEN CYBR DANC DATA DRAM DSCI EBIO ECE ECED ECEN ECN ECO ECON ECOR ECSE EDCI EDPS EECE EECS EEL EESC EGN ELEC ELED \
    ELEN EML ENC ENEE ENGE ENGG ENGL ENGR ENSC ENTO ENTR ENVE ENVR ENVS EOSC EPID ESCI ETHN EXSC FDSC FILM FIN FINA FNCE FRE FREN FRN GEB GEEN GENE GEOG GEOL \
    GEOS GER GERM GNDR GOVT GREK GWST HDFS HIS HIST HNFE HORT HSCI HUMA INFO INTA IPHY ISEN ISOM ISTM ISYE ITAL ITEC JAPN JOUR JPNS JRMC KINE KINS KNES KORE \
    LATN LAWS LEGL LING LIT MA MAC MAT MATH MATHS MBIO MCDB MCEN MCRO MECH MEEN METR MGF MGMT MGT MIBO MICR MIST MKT MKTG MTH MUSC MUSI NATS NESC NEUR NSCI \
    NURS NUTR OPIM ORIE PHAR PHI PHIL PHRM PHY PHYS PLSC POL POLI POLS PORT PSC PSCI PSY PSYC PSYCH PSYO PUBH PUBP REL RELG RELI RELS RUSS SOC SOCI SOCW SOCY \
    SOSA SOWK SPA SPAN SPCH SPED SPN STA STAT STATS SWRK SYG SYSC THEA THEO WGSS WGST WMST WRIT WRTG ZOOL
    """.split(separator: " ").map(String.init))

/// "FA26", "SP 2027": a term, written like a course. "FA 101" is Fine Arts, "SP2001" Spanish, and "FA 26" can be a course.
func isTerm(_ letters: String, _ digits: String) -> Bool {
    ["FA", "SP", "SPR", "AU", "AUT", "WI", "WN", "WIN", "SU", "SUM", "FS", "SS", "WS", "FW", "AY"].contains(letters)
        && (digits.count == 2 || has(digits, #"^20[23]\d$"#))
}

/// "2026-2027" and "2026/27", but not the "2010-01" of a class with its section, nor "PHYS 2010/2011".
private func isSchoolYear(_ text: String) -> Bool {
    firstMatch(#"^(20[2-9]\d) ?[-/] ?(?:20)?(\d\d)\b"#, text).map { ((Int($0[1]) ?? 0) + 1) % 100 == Int($0[2]) } == true
}

/// "HALL 1130", "OCT 22", "FA 2026" and "MWF 205" are written like a course code. RM2100, MW 205 and MAR 2011 are courses.
private func isNoCourse(_ letters: String, _ digits: String, gap: String = " ") -> Bool {
    if placeWords.contains(letters) { return letters != "RM" || !gap.isEmpty }
    // "CLASS OF 2030", but THE 114 is a class on theatre.
    if ["OF", "AND", "THE", "FOR"].contains(letters) { return has(digits, #"^20[2-9]\d$"#) }
    if weekdayToken(letters) != nil { return true }
    if dayWords.contains(letters) { return digits.count == 2 || letters.count > 2 }
    if monthWords.contains(letters) { return digits.count == 2 || has(digits, #"^(?:19\d|20[2-9])\d$"#) }
    return isTerm(letters, digits) && digits.count == 4
}

/// A course code on a line, and where. `loose`: it is not in one piece, so a room can be written the same way. `sure` is false
/// when nothing says that it is a class: "UA 1234" is a flight.
private struct CourseCode { var code: String; var loose: Bool; var sure = true; var range = NSRange(location: 0, length: 0) }

/// The course code in the line ("MATH101", "MATH 101", "MATH 1300", "MATH-1300-01", "CS110A", "MATH101H1", "MATH_V 100",
/// "CIS*1300"). A section (LEC0101), a room (HALL 1130, MB 128) and a date or time in capitals (OCT 22, MWF 10:00) are not codes.
/// A code the vocab file names wins over one that merely looks like one.
///
/// "MATH 1300" is written like the room "SCI 2050". It is the course when it comes first, because a timetable names the class,
/// then the section, then the room. "BA 101" is a building on a line. It is a course at the start of a title whose room is in a
/// field of its own (`roomApart`), and in a saved week, which has it as "BA101 lecture". "Math 101" is written like the room
/// "Sci 102", so it is the course only as the first words of the class.
private func courseCode(in text: String, classes: [String: String], roomApart: Bool = false) -> CourseCode? {
    // The hour of a clock time is not a course number. The 001 of "MATH 101:001" is a section.
    guard let re = regex(#"\b([A-Z]{2,5})(?:&|(_[A-Z]))?([ \t*-]?)(\d{2,4})([A-Z]?\d?)\b(?!(?<=\D\d\d):\d)"#) else { return nil }
    let ns = text as NSString
    let lead = text.prefix { $0.isWhitespace }.utf16.count
    let time = clockSpan(in: text)?.range, long = longCourse(in: text)
    /// What stands right before a code. A label is no longer than this.
    func label(_ range: NSRange) -> String { ns.substring(with: NSRange(location: max(0, range.location - 40), length: min(40, range.location))) }
    // "Title: SPANISH 101" behind "Course: SPAN 101" is only its title.
    if let long, has(label(long.range), courseLabel), courseCode(in: ns.substring(to: long.range.location), classes: classes) == nil { return long }
    var found: CourseCode?
    var first = true, weak = false
    for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        let letters = ns.substring(with: m.range(at: 1)), marked = m.range(at: 2).location != NSNotFound, gap = ns.substring(with: m.range(at: 3))
        let digits = ns.substring(with: m.range(at: 4)), tail = ns.substring(with: m.range(at: 5))
        let before = ns.substring(to: m.range.location), after = ns.substring(from: NSMaxRange(m.range))
        if has(label(m.range), roomLabel) { continue }
        // "TEL 416-555-0199" and "SMITH 416-555-0199" are phone numbers, "MATH 201-221-1234" and "KIN 241 201 4567" a class with its section and its number.
        if !subjects.contains(letters), has(digits + tail + after, "^" + (letters == "ID" ? zoomNumber : phoneWords.contains(letters) ? phoneNumber : phoneWithSigns)) { continue }
        // "TR" and then 77610, the number of a class, in the next column
        if dayWords.contains(letters), (digits + tail).filter(\.isNumber).count > 4 { continue }
        // The 10 of "MWF 10-10:50 AM", and "AM 205" in "9:00 AM 205".
        if let time, NSIntersectionRange(time, m.range).length > 0 { continue }
        if !gap.isEmpty {
            if letters == "AM" || letters == "PM", has(before, #"\d ?$"#) { continue }
            if digits.count == 2, tail.isEmpty, has(after, #"^ ?[AaPp]\.?[Mm]\b"#) { continue }
        }
        let code = canonicalCourse(letters + digits + tail, classes: classes)
        guard isCourseCode(code) || isCourseCode(letters + digits + tail) else { continue }
        // "MATH 1300 SEC 110" is a section, even where a word list has the course SEC 110.
        if classes[code] != nil, first || !sectionWords.contains(letters) { return CourseCode(code: code, loose: false, range: m.range) }
        // "SEC 110" is a course on Security, unless a course came first.
        if sectionWords.contains(letters), letters != "SEC" || !first || digits.hasPrefix("0") { first = false; continue }
        // "BLDG 341 Hall 1130" is a class on buildings, and "BLDG 12 Room 204" is one.
        let onBuildings = first && ["BLDG", "APT"].contains(letters) && digits.count == 3 && !has(scrub(before), "[A-Za-z]{2}")
            && (has(after, #"(?i)^[\s|,:(\[-]*(?:lecture|class|section|lec|sect?|tut|tutorial)\b"#) || has(scrub(after), roomWords) && !has(after, #"(?i)^\W*(?:room|rm|floor|level|suite|unit)\b"#))
        // "SY 2026-2027" is a school year.
        if isNoCourse(letters, digits, gap: gap) && !onBuildings || (letters == "ID" && digits.count + tail.count > 4) || isSchoolYear(digits + after) { continue }
        // "BA101 lecture", but not the room of "SF1101 lecture CSC108".
        if isBuildingCode(code), !(roomApart && m.range.location == lead), !(gap.isEmpty && has(after, "^ (?:lecture|tutorial)\\b(?!.*\\b[A-Z]{2,5}\\d{3})")) { continue }
        if gap == "-", digits.count < 3 { continue }
        let four = !gap.isEmpty && gap != "*" && !marked && digits.count == 4 && tail.isEmpty
        // Written like a room or some other number, so it counts only in the place of a course.
        let doubtful = four || (gap == "-" && !marked)
        if doubtful, isClockRange(digits + after) || has(before, #"(?i)(?:\b(?:in|at|room|rm|bldg|building)\.?|@)\s*$"#) { continue }
        // "Introduction to Engineering - ECOR 1101 - B" has a letter for its section.
        let isLabelled = has(label(m.range), courseLabel), named = isLabelled || has(after, sectionAfter) || (has(before, " - $") && has(after, #"^ - [A-Z0-9]{1,4}\s*$"#)), known = subjects.contains(letters)
        // A title that is only "MATH 1300" is a class, and one that is only "UA 1234" a flight.
        let whole = known && !has(before + after, #"\w"#)
        let next = CourseCode(code: code, loose: !gap.isEmpty && gap != "*" && !marked, sure: !doubtful || named || whole, range: m.range)
        // In "SCI-205, Course: MATH 151" the first is a room.
        if isLabelled, !isTerm(letters, digits), found.map({ !$0.sure && !subjects.contains(String($0.code.prefix { $0.isLetter })) }) ?? true { return next }
        if let was = found {
            let between = ns.substring(with: NSRange(location: NSMaxRange(was.range), length: m.range.location - NSMaxRange(was.range)))
            let close = !has(between, #"[A-Za-z0-9/&]"#), written = ns.substring(with: was.range)
            let four = has(written, #"[ \t]\d{4}$"#), apart = has(written, "[\t-]"), unknown = !subjects.contains(String(was.code.prefix { $0.isLetter }))
            // "FA26 MATH101" and "SEC 110 MATH 101": the first is no course.
            if weak { if close { found = next; weak = false } }
            // "OPEN | 25 | MATH101", "LH-101 CS 110" and "9:00 SCI 2050 Calculus MATH101" have something else first, "APMA 3080 MWF 9:00 CHEM 102" the course.
            else if four || apart, unknown, !has(between, #"(?i)\b(?:pre|co)-?req"#),
                    (gap.isEmpty && (known || digits.count + tail.count > 4)) || (known && !doubtful && time.map { NSMaxRange($0) <= was.range.location } == true)
                        || (apart && close && (known || gap.isEmpty || has(written, #"\t\d\d$"#))) { found = next }
            // "SCI 2050 QRS101" and "SCI 2050 MATH 101": the second is surer.
            // In "HIST 1133 LIB335" it is the room.
            else if four, !doubtful, unknown || known, gap.isEmpty ? close || (named && !has(scrub(between), "[A-Za-z0-9]"))
                                                 : close && (named || (!tail.isEmpty && digits.count != 3) || (known && !was.sure && unknown)) { found = next }
            continue
        }
        if doubtful, !first, !known { continue }
        // "Calculus I Lecture SCI 2050" names no course, and "Calculus I (MATH 1300) SCI 205" does.
        if doubtful, !known, !roomApart, !named, has(replace(wordsBefore, in: scrub(before)), "[A-Za-z]{3}"), !has(scrub(after), #"\b[A-Z][A-Za-z]{1,12} ?[A-Z]?\d{2,4}"#) { continue }
        // In "PHYSICS 140 LEC WEIS 170" and "PHYSICS 140 MWF 9:00 WEIS 170" the second is the room.
        if !gap.isEmpty, let long, long.range.location < m.range.location {
            let between = ns.substring(with: NSRange(location: NSMaxRange(long.range), length: m.range.location - NSMaxRange(long.range)))
            if doubtful || long.sure || has(between, #"(?i)\blec"#) || (!known && !named && clockSpan(in: between) != nil) { return long }
        }
        first = false
        weak = letters == "SEC" || letters == "RM" || isTerm(letters, digits)
        found = next
    }
    if found == nil, let m = firstMatch(#"^\W*([A-Z][a-z]{2,4}) ?([1-9]\d{2,3}[A-Z]?)\b(.*)"#, scrub(text)), !isNoCourse(m[1].uppercased(), m[2]),
       // "Bus 504 home", "Work 1700-2100" and "Call 555-123-4567" are no classes.
       !isClockRange(m[2] + m[3]), !has(m[2] + m[3], "^" + phoneNumber), !has(m[3], #"^ *(?!(?:lecture|lec|class|section|sec|with|in|at|online|tutorial|tut)\b)[a-z]"#) {
        let apart = ns.range(of: "\(m[1]) \(m[2])")
        return CourseCode(code: m[1].uppercased() + m[2], loose: true, sure: has(m[3], sectionAfter) || (subjects.contains(m[1].uppercased()) && !has(m[3], #"\w"#)),
                          range: apart.length > 0 ? apart : ns.range(of: m[1] + m[2]))
    }
    return found ?? long
}

/// What stands right after a course: its section, or the kind of class.
private let sectionAfter = #"(?i)^[\s|,:(\[-]*(?:(?:lecture|class|section|lec|sect?|tut|tutorial)\b|(?:lec|sec|tut)\d|0\d{1,3}\b(?!:\d|\s*-\s*\d{4})|\d{3}\b|[a-z]0\d\b)"#
/// "Course Name: HLTH-462" and "Subject : ISYS 4805" say what the code is, and so does "Code:", but not "Building name:".
private let courseLabel = #"(?i)(?:(?<!requisite )\b(?:course|class|subject|module|unit|paper|event|what)(?: (?:name|code|title|number|id|no\.?))?|(?:^|\t|\s\s|[^\w\s])\s*(?:code|name|title)) ?[:=]\s*$"#
/// And "Room No.: MUSC190" says that it is no class.
private let roomLabel = #"(?i)\b(?:(?:class)?room|rm|loc|location|where|building|bldg|venue|place)(?: (?:name|code|number|no\.?))? ?[:=]\s*$"#
/// What can stand before the course on its line: a place, a term, a number, or that it is a class.
private let wordsBefore = #"(?i)\b(?:(?:hall|room|rm|bldg|building|floor|level|suite|unit|crn|week|period|block)\b\.?\s*[a-z]?\d+[a-z]?|(?:fa|spr?|aut?|wi?n|wi|sum?|[fsw]s) ?(?:20)?\d\d|fall|winter|spring|summer|autumn|term|semester|crn|enrolled|registered|waitlisted|status|course|class|section|sect?|lecture|lec)\b"#
/// Words of six letters and more before a number that are no subject.
private let longWords: Set<String> = ["LECTURE", "TUTORIAL", "SECTION", "SEMINAR", "LABORATORY", "PRACTICAL", "WORKSHOP", "BUILDING", "CLASSROOM", "AUDITORIUM", "THEATRE", "THEATER",
                                      "CENTRE", "CENTER", "LIBRARY", "STUDIO", "OFFICE", "CAMPUS", "MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY", "SUNDAY",
                                      "JANUARY", "FEBRUARY", "AUGUST", "SEPTEMBER", "OCTOBER", "NOVEMBER", "DECEMBER", "WINTER", "SPRING", "SUMMER", "AUTUMN", "SEMESTER",
                                      "COURSE", "MODULE", "SESSION", "PERIOD", "FLIGHT", "CHAPTER", "READING", "REVIEW", "NUMBER", "MEETING", "PROJECT", "ENROLLED", "CREDITS"]

/// A subject that is longer than most, or a number of another shape: "PHYSICS 140", "COMPSCI 1026A", "MATH 1ZA3", "MHF4U1". Such a class
/// goes by its code in one piece. A picture can give MATH1O10 for MATH1010, so in a short one the letters are not only O and I.
private func longCourse(in text: String) -> CourseCode? {
    guard let re = regex(#"\b([A-Z]{6,12}[ \t*-]?\d{2,4}[A-Z]?\d?|[A-Z]{2,12}[ \t*-]?[1-7](?:[A-Z]\d\d|[A-Z]{2}\d)|[A-Z]{3}[1-4][C-ELMPUW]1)\b(?!(?<=\D\d\d):\d)"#) else { return nil }
    let ns = text as NSString
    for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        let code = ns.substring(with: m.range).filter { $0.isLetter || $0.isNumber }, letters = String(code.prefix { $0.isLetter })
        if letters.count < 6, !has(String(code.dropFirst(letters.count)), "[A-HJ-NP-Z]") { continue }
        if longWords.contains(letters) || placeWords.contains(letters) || sectionWords.contains(letters) || monthWords.contains(letters) || weekdayToken(letters) != nil { continue }
        let named = has(ns.substring(from: NSMaxRange(m.range)), sectionAfter) || has(ns.substring(to: m.range.location), courseLabel)
        // After a title it can be a room, unless its section follows.
        guard named || !has(replace(wordsBefore, in: scrub(ns.substring(to: m.range.location))), "[A-Za-z]{3}") else { continue }
        return CourseCode(code: code, loose: false, sure: named, range: m.range)
    }
    return nil
}

/// "COMPSCI1026A" and "MATH1ZA3".
func isLongCourseCode(_ code: String) -> Bool { longCourse(in: code)?.range.length == code.utf16.count }

private func clock(hour: Int, minute: Int, ap: String?, endHour: Int?, endAP: String?) -> (h: Int, m: Int)? {
    guard (0..<60).contains(minute), (0...23).contains(hour) else { return nil }
    func marker(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        let t = s.lowercased().replacingOccurrences(of: ".", with: "")
        if t.hasPrefix("p") { return "pm" }
        if t.hasPrefix("a") { return "am" }
        return nil
    }
    var h = hour
    var mark = marker(ap)
    if mark == nil, let endMark = marker(endAP), let eh = endHour, h <= 12 {
        // "2:00-3:00 PM" is both PM; "11:00-1:00 PM" and "11:00-12:15 PM" leave 11 in the morning; "12:00-1:00 PM" stays noon.
        if endMark == "pm" && h < 12 && h <= eh && eh != 12 { mark = "pm" }
        else if endMark == "am" && (h == 12 || h == 6) { mark = "am" }
    }
    if let mark {
        // "14:00 PM" says it twice.
        guard (0...12).contains(h) || (mark == "pm" && h < 24) else { return nil }
        if mark == "pm" && h < 12 { h += 12 }
        if mark == "am" && h == 12 { h = 0 }
    } else if (1...6).contains(h) {
        // A timetable row "1:00" under a 9:00 is 1pm. 7:00 is left alone: it may be a morning class.
        h += 12
    }
    return (h, minute)
}

/// "am" or "p.m.", but not the first letters of "PM301" or "Amphitheatre".
private let dayHalf = #"[ap]\.?m\.?(?![a-z0-9])"#
/// The same after minutes, where an "a" or "p" right at them is enough: "7:00P-8:29P".
private let dayHalfOrLetter = #"(?:[ap]\.?m\.?|(?<=\d)[ap])(?![a-z0-9])"#

private func minutes(_ t: (h: Int, m: Int)) -> Int { t.h * 60 + t.m }

private let monthNames = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"

/// "9.30-10.20" and "2.30pm" as other lines write them, 9:30. Where a line has 9:30 already, "3.00" is something else. "10am until 11"
/// gets a dash. The line keeps its length.
private func colonTimes(_ text: String) -> String {
    let line = text.range(of: "til", options: .caseInsensitive) == nil ? text
        : replace(#"(?i)(?<=\d|m)( )(?:un)?(?=[ut])(?:until|till)( )(?=\d{1,2}(?:[:.]\d{2}|\s*"# + dayHalf + "))", in: text, with: "$1  -  $2")
    guard line.contains("."), !has(line, #"\d:\d{2}"#) else { return line }
    let clock = #"([01]?\d|2[0-3])\.([0-5]\d)(?![\d.])"#
    // The first time of "10am, Hall 2, ends 11.30am" is 10.
    if has(line, #"(?i)^[^.]*?(?<![\d:])\d{1,2}\s*"# + dayHalf + #"(?!\s*(?:-|to)\s*\d)[^.]*\d\.\d"#) { return line }
    let starts = replace(#"(?i)(?<![\d.])"# + clock + #"(?=\s*(?:"# + dayHalf + #"|(?:-|to)\s*\d{1,2}\.[0-5]\d(?![\d.])))"#, in: line, with: "$1:$2")
    return replace(#"(?i)(\d:[0-5]\d\s*(?:-|to)\s*)"# + clock, in: starts, with: "$1$2:$3")
}

/// When a class meets, and where the line says so.
private struct ClockSpan { var range: NSRange; var start: (h: Int, m: Int); var end: (h: Int, m: Int)? }

/// "1100-1215" is a time when a class can be that long. "2026-2027" and "1331-1332" are not.
private func isClockRange(_ text: String) -> Bool {
    guard let m = firstMatch(#"^([01]\d|2[0-3])([0-5]\d)\s*(?:-|to)\s*([01]\d|2[0-3])([0-5]\d)(?![\d-])"#, text), let h = Int(m[1]), let min = Int(m[2]), let eh = Int(m[3]), let em = Int(m[4]) else { return false }
    return (20...720).contains(eh * 60 + em - h * 60 - min)
}

/// Ranges without the minutes of their start: "MWF 9 - 9:50 AM", "TTh 2-3pm", "10 AM - 10:50 AM". The number before a dash can be a
/// date, a section or a room ("Sep 14 - 9:00 AM", "PHYS110-01 - 9:00 AM"). So it is an hour only with its own am or pm, after a
/// weekday or another number, at the start of a field or right at the dash, and when a class can be that long. "MWF 9-9:50" and "9-9:50 MWF"
/// have neither am nor pm, so they need the weekday or the start of a field.
private func hourRanges(in line: String) -> [ClockSpan] {
    guard let re = regex(#"(?i)(?<![\d:./-])(\d{1,2})(\s*"# + dayHalf + #")?(\s*(?:-|to)\s*)(\d{1,2})(?::(\d{2})(?![:\d]))?\s*("# + dayHalf + ")?") else { return [] }
    let ns = line as NSString
    let day = "(?:(?:mon|tues?|wed(?:s|nes)?|thu(?:rs?)?|fri|sat(?:ur)?|sun)(?:day)?s?|(?:mo|tu|we|th|fr|sa|su|[mtwrf])+)"
    let field = #"(?i)(?:^|[\t|,;(\[]|:\s|\b(?:at|from|time)\b|(?<![a-z])"# + day + #"[.:]?)\s*$"#
    return re.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
        let part = (0...6).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)).trimmingCharacters(in: .whitespaces) }
        let before = ns.substring(to: m.range.location), after = ns.substring(from: NSMaxRange(m.range)), tight = m.range(at: 3).length == part[3].count
        let numbered = has(before, #"(?i)\b(?:"# + monthNames + #")\.?\s*$"#) || (!part[5].isEmpty && has(before, #"(?i)\b(?:sec(?:t(?:ion)?)?|lec|tut|room|rm|hall|week|unit|no)\.?\s*#?$"#))
        guard !part[6].isEmpty || !part[5].isEmpty,
              // "PHYS110 01 - 2:00 PM" has its section first.
              !(part[1].hasPrefix("0") && part[2].isEmpty && !part[4].hasPrefix("0") && part[4].count == 1),
              !part[2].isEmpty || has(before, field) || (part[6].isEmpty ? tight && has(after, "(?i)^\\s*" + day + "(?![a-z])") : has(before, #"(?:\d[A-Z]?|\b[A-Z])\s+$"#) || (tight && !numbered)),
              let h = Int(part[1]), h <= (part[6].isEmpty ? 23 : 12), let eh = Int(part[4]),
              let start = clock(hour: h, minute: 0, ap: part[2], endHour: eh, endAP: part[6]),
              let end = clock(hour: eh, minute: Int(part[5]) ?? 0, ap: part[6], endHour: nil, endAP: nil),
              (20...(part[2].isEmpty ? 360 : 720)).contains(minutes(end) - minutes(start)) else { return nil }
        return ClockSpan(range: m.range, start: start, end: end)
    }
}

/// "TR 1100-1215", and after a weekday "TTh 930-1045".
private func bareRange(in line: String) -> ClockSpan? {
    guard let re = regex(#"(?i)(?<![\d:./-])(\d{1,2})([0-5]\d)\s*(?:-|to)\s*(\d{1,2})([0-5]\d)(?![\d:./-])\s*("# + dayHalf + ")?") else { return nil }
    let ns = line as NSString
    for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
        let part = (1...5).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        let before = ns.substring(to: m.range.location), afterDay = has(before, #"(?i)(?<![a-z])(?:(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*|(?:mo|tu|we|th|fr|sa|su|[mtwrf])+)[.,:]?\s*$"#)
        // Not the years of "HIST 3330 Europe 1914-1945".
        guard afterDay || part[0].count + part[2].count == 4 && has("\(part[1]) \(part[3])", "^[0-5][05] [0-5][05]$") && !(has(part[0] + part[2], "^(?:1[6-9]|20){2}$") && has(before, "[A-Za-z]{4} $")),
              let h = Int(part[0]), let eh = Int(part[2]), let start = clock(hour: h, minute: Int(part[1]) ?? 0, ap: nil, endHour: eh, endAP: part[4]),
              let end = clock(hour: eh, minute: Int(part[3]) ?? 0, ap: part[4], endHour: nil, endAP: nil), (20...360).contains(minutes(end) - minutes(start)) else { continue }
        return ClockSpan(range: m.range, start: start, end: end)
    }
    return nil
}

/// The first time or time range on the line: "14:00-15:00", "2:00 PM", "9am-11am", "10 AM - 10:50 AM", "2-3pm", "1100-1215".
private func clockSpan(in text: String) -> ClockSpan? {
    let line = colonTimes(text)
    func first(_ pattern: String) -> (range: NSRange, parts: [String])? {
        guard let re = regex(pattern), let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        return (m.range, (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : (line as NSString).substring(with: m.range(at: $0)) })
    }
    var plain: (range: NSRange, start: (h: Int, m: Int)?)?
    if let c = first(#"(?i)(?<!\d)(\d{1,2}):(\d{2})\s*("# + dayHalfOrLetter + #")?(?:\s*(?:-|to)\s*(\d{1,2}):(\d{2})\s*("# + dayHalfOrLetter + ")?)?") {
        plain = (c.range, clock(hour: Int(c.parts[1]) ?? 99, minute: Int(c.parts[2]) ?? 99, ap: c.parts[3], endHour: Int(c.parts[4]), endAP: c.parts[6]))
    } else if let c = first(#"(?i)(?<!\d)(\d{1,2})\s*("# + dayHalf + #")(?:\s*(?:-|to)\s*(\d{1,2})(?::(\d{2}))?\s*("# + dayHalf + ")?)?") {
        plain = (c.range, clock(hour: Int(c.parts[1]) ?? 99, minute: 0, ap: c.parts[2], endHour: Int(c.parts[3]), endAP: c.parts[5]))
    }
    if let hours = hourRanges(in: line).first, hours.range.location <= plain?.range.location ?? .max { return hours }
    if let plain { return plain.start.map { ClockSpan(range: plain.range, start: $0) } }
    return bareRange(in: line)
}

func startTime(in line: String) -> (h: Int, m: Int)? { clockSpan(in: line)?.start }

/// All times and ranges on the line.
private func clockSpans(in line: String) -> [NSRange] {
    var out: [NSRange] = [], rest = line
    // Each one is a new search of the line. Nothing with a hundred is a class.
    while out.count < 100, let time = clockSpan(in: rest)?.range, time.length > 0 { out.append(time); rest = blanked(rest, [time], with: "|") }
    return out
}

/// The end of a printed range on the line, when there is one. A table can have it in the next cell ("9:00 AM,9:50 AM").
func endTime(in text: String) -> (h: Int, m: Int)? {
    if let end = clockSpan(in: text)?.end { return end }
    let line = colonTimes(text)
    let colon = #"(?i)(?<!\d)(\d{1,2}):(\d{2})\s*("# + dayHalfOrLetter + #")?(?:(?:\s*(?:-|to)\s*|"?[\t,]"?)(\d{1,2}):(\d{2})\s*("# + dayHalfOrLetter + ")?)"
    if let m = firstMatch(colon, line), let h = Int(m[4]), let min = Int(m[5]), let from = Int(m[1]) {
        // "14:00", and then "1:00": how long it takes.
        if from > 12, h < from { return nil }
        return clock(hour: h, minute: min, ap: m.count > 6 ? m[6] : m[3], endHour: nil, endAP: nil)
    }
    let ampm = #"(?i)(?<!\d)(\d{1,2})\s*("# + dayHalf + #")(?:\s*(?:-|to)\s*(\d{1,2})(?::(\d{2}))?\s*("# + dayHalf + ")?)"
    if let m = firstMatch(ampm, line), let h = Int(m[3]) {
        return clock(hour: h, minute: Int(m[4]) ?? 0, ap: (m.count > 5 && !m[5].isEmpty) ? m[5] : m[2], endHour: nil, endAP: nil)
    }
    return nil
}

/// End of a slot on `day`, from a printed range or from a known end clock.
func slotEnd(on day: Date, range: String, start: Date) -> Date? {
    guard let t = endTime(in: range) ?? endTime(in: range.replacingOccurrences(of: "–", with: "-")),
          var end = atTime(day, t) else { return nil }
    // "5:00-7:00" starts at 17:00 here, so its end is the evening too, not the next morning.
    if end <= start, t.h < 12, let evening = Calendar.current.date(byAdding: .hour, value: 12, to: end), evening > start { return evening }
    if end <= start, let next = Calendar.current.date(byAdding: .day, value: 1, to: end) { end = next }
    return end
}

/// A printed range ("9:00-12:00", "1:00 - 2:00"), not a bare row label ("9:00").
func timeRange(in line: String) -> (h: Int, m: Int)? {
    let span = clockSpan(in: line)
    return span?.end != nil || has(line, #"(?i)\d{1,2}:\d{2}\s*(?:a\.?m\.?|p\.?m\.?)?\s*(?:-|to)\s*\d{1,2}:\d{2}"#) ? span?.start : nil
}

private func monthNumber(_ name: String) -> Int? {
    let key = String(name.lowercased().prefix(3))
    return ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
            "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12][key]
}

/// A calendar day from a date written on the line. With no year, a date well before `from` is next year
/// (the December → January case parseSchedule already handles).
private func explicitDate(in line: String, from start: Date) -> Date? {
    let cal = Calendar.current
    func day(year: Int?, month: Int, day: Int, yearWritten: Bool) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        var y = year ?? cal.component(.year, from: start)
        if y < 100 { y += 2000 }
        guard var d = cal.date(from: DateComponents(year: y, month: month, day: day)) else { return nil }
        if !yearWritten && d < start.addingTimeInterval(-7 * 86_400),
           let next = cal.date(byAdding: .year, value: 1, to: d) { d = next }
        return cal.startOfDay(for: d)
    }
    // (?!\d) rather than a word boundary: "2026-10-22T14:00" has no boundary between the day and T.
    if let m = firstMatch(#"\b(\d{4})[-/](\d{2})[-/](\d{2})(?!\d)"#, line),
       let month = Int(m[2]), let d = Int(m[3]), let y = Int(m[1]),
       let date = day(year: y, month: month, day: d, yearWritten: true) { return date }
    let named = "(?i)\\b(?:(?:mon|tues?|wed(?:nesday)?|thu(?:rs(?:day)?)?|fri|sat(?:urday)?|sun(?:day)?),?\\s+)?(\(monthNames))\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?:,?\\s+(\\d{4}))?\\b"
    if let m = firstMatch(named, line), let month = monthNumber(m[1]), let d = Int(m[2]) {
        let y = Int(m[3])
        return day(year: y, month: month, day: d, yearWritten: y != nil)
    }
    if let m = firstMatch(#"\b(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?\b"#, line),
       var a = Int(m[1]), var b = Int(m[2]) {
        // US month/day, unless the first number can't be a month.
        if a > 12 && b <= 12 { swap(&a, &b) }
        guard a <= 12 else { return nil }
        let y = Int(m[3])
        return day(year: y, month: a, day: b, yearWritten: y != nil)
    }
    return nil
}

/// "3/8-21/9, 5/10-2/11" begins on 3 August, because the 21 can only be a day, and no other number says that the month comes first.
private func weeksMonthFirst(_ text: String) -> String {
    let week = #"(?<![\d/])(\d{1,2})/(\d{1,2})(\s*-\s*)(\d{1,2})/(\d{1,2})(?![\d/])"#
    let found = matches(week, text).compactMap { firstMatch(week, $0)?.compactMap { Int($0) } }
    guard found.contains(where: { $0[0] > 12 || $0[2] > 12 }), !found.contains(where: { $0[1] > 12 || $0[3] > 12 }) else { return text }
    return replace(week, in: text, with: "$2/$1$3$5/$4")
}

/// "04/09/2026" is 4 September when another date of the timetable can only have its day first, or when the term would end before it
/// begins. Returns the text with the month first, which is how the rest reads a date. A timetable that is new, on `day`, also has its
/// day first when only that makes an ordinary term ("05/10/2026 - 11/12/2026"), or when neither does or both do, and its term is over the
/// other way round, and isn't this way.
private func monthFirst(_ text: String, on day: Date? = nil) -> String {
    let text = weeksMonthFirst(text)
    let date = #"(?<![\d/])(\d{1,2})/(\d{1,2})/(\d{4}|\d{2})(?![\d/])"#
    guard has(text, date) else { return text }
    func number(_ year: String, _ month: String, _ day: String) -> Int { (Int(year) ?? 0) % 100 * 10_000 + (Int(month) ?? 0) * 100 + (Int(day) ?? 0) }
    /// A term in autumn, in winter and spring, or in summer.
    func isUsual(_ term: (first: Int, last: Int)) -> Bool {
        let first = term.first % 10_000, last = term.last % 10_000
        return term.first / 10_000 == term.last / 10_000 && [(815...1015, 1115...1231), (101...215, 401...531), (425...710, 601...831)].contains { $0.0.contains(first) && $0.1.contains(last) }
    }
    let today = day.flatMap { Int(stamp($0, "yyMMdd")) }
    var dayFirst = false
    for written in matches(date, text) {
        guard let m = firstMatch(date, written) else { continue }
        if Int(m[2]) ?? 0 > 12 { return text }
        if Int(m[1]) ?? 0 > 12 { dayFirst = true }
    }
    if !dayFirst {
        for term in matches(date + #"\s*-\s*"# + date, text) {
            guard let m = firstMatch(date + #"\s*-\s*"# + date, term) else { continue }
            let us = (first: number(m[3], m[1], m[2]), last: number(m[6], m[4], m[5])), other = (first: number(m[3], m[2], m[1]), last: number(m[6], m[5], m[4]))
            guard other.first <= other.last else { return text }
            if us.first > us.last { dayFirst = true; continue }
            if isUsual(us), !isUsual(other) { return text }
            if today != nil, isUsual(other), !isUsual(us) { dayFirst = true }
            else if let today, other.last >= today, us.last < today || (us.first > today && other.first <= today) { dayFirst = true }
        }
    }
    return dayFirst ? replace(date, in: text, with: "$2/$1/$3") : text
}

/// What the dates on the line of a class say.
private enum LineDates {
    case none                                       // nothing about it: "no class Oct 12", "Final Exam Dec 14, 8:00 AM"
    case terms([(first: Date?, last: Date?)])       // "08/24/2026 - 12/11/2026", "starts Aug 24", "until Dec 11", and "3/8 - 21/9, 5/10 - 2/11" with a break
    case days([Date])                               // it is on these days only
}

private let writtenDate = #"(?:\d{4}[-/]\d{2}[-/]\d{2}(?!\d)|\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b|\b(?:"# + monthNames + #")\.?\s+\d{1,2}(?:st|nd|rd|th)?(?:,?\s+\d{4})?\b)"#

private func lineDates(_ line: String, from start: Date, days: [(range: NSRange, days: [Int])]) -> LineDates {
    let ns = line as NSString, places = regex("(?i)" + writtenDate)?.matches(in: line, range: NSRange(location: 0, length: ns.length)).map(\.range) ?? []
    func between(_ a: NSRange, _ b: NSRange) -> String { ns.substring(with: NSRange(location: NSMaxRange(a), length: b.location - NSMaxRange(a))) }
    /// Without a year, a day weeks ago looks like next year's.
    func date(_ place: NSRange, atMost days: Double? = nil) -> Date? {
        let written = ns.substring(with: place)
        guard let day = explicitDate(in: written, from: start), let days, !has(written, #"\d{4}|/\d+/"#), day > start.addingTimeInterval(days * 86_400) else { return explicitDate(in: written, from: start) }
        return Calendar.current.date(byAdding: .year, value: -1, to: day)
    }
    // "15/09/2026, 29/09/2026, 13/10/2026" are three days, and two can be the first and the last of a term.
    if places.count > 2, zip(places, places.dropFirst()).allSatisfy({ has(between($0, $1), #"(?i)^\s*(?:[,;&]|and)\s*$"#) }) { return .days(places.compactMap { date($0) }) }
    // Two dates with nothing between them. "Sep 15 10:00, slides due Sep 29" is one lecture.
    var terms: [(first: Date?, last: Date?)] = [], next = 0
    for i in places.indices.dropLast() where i >= next && has(between(places[i], places[i + 1]), #"(?i)^[\s"|,;:()-]*(?:(?:to|until|till|through|thru|(?:(?:class|course|term) )?ends?|end date)\b[\s"|,;:-]*)?$"#) {
        // After the first two only what is written as a range is one.
        guard let last = date(places[i + 1]), var first = date(places[i]), terms.isEmpty || has(between(places[i], places[i + 1]), #"^\s*-\s*$"#) else { continue }
        if first > last, !has(ns.substring(with: places[i]), #"\d{4}|/\d+/"#), let before = Calendar.current.date(byAdding: .year, value: -1, to: first) { first = before }
        if first >= last { return .days([first]) }
        terms.append((first, last))
        next = i + 2
    }
    if !terms.isEmpty { return .terms(terms) }
    for place in places {
        // The words right before it, in brackets, a field or a part of the line of their own. "starts Thu, Sep 17" says no more than "starts Sep 17".
        let before = replace(#"(?i)(?<=[a-z] )(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*\.?,?\s*$"#, in: ns.substring(to: place.location), with: "")
        let words = replace(#"(?s)^.*[\t|;,(]"#, in: before, with: "")
        if has(words, #"(?i)\b(?:start(?:s|ing|ed)?|begin(?:s|ning)?|began|from|since|first (?:class|day|lecture))\b[\s:]*(?:on )?$"#) { return .terms([(date(place, atMost: 180), nil)]) }
        if has(words, #"(?i)\b(?:until|till|through|thru|ends?|ending|last (?:class|day|lecture))\b[\s:]*(?:on )?$"#) { return .terms([(nil, date(place, atMost: 300))]) }
        if has(words, #"(?i)\b(?:no|not|except|skip\w*|due|exams?|tests?|finals?|mid-?terms?|quiz\w*|projects?|homework|assignments?|breaks?|holidays?|cancel\w*|off|updated|printed|moved|drop\w*|deadline)\b"#) { continue }
        // The time of an exam, in a field of its own.
        if let time = clockSpan(in: line)?.range, NSMaxRange(time) <= place.location, has(ns.substring(from: NSMaxRange(place)), #"(?i)^[\s,|;(]*(?:at )?(?:\d{1,2}[:.]\d\d|\d{1,2}\s*"# + dayHalf + ")") { continue }
        guard let day = date(place) else { continue }
        // "MWF 08/24/2026" is the first day of three. "Mon, Sep 14" is one.
        let named = days.last { NSMaxRange($0.range) <= place.location && !has(between($0.range, place), #"[^\s,.]"#) }
        let first = days.contains { $0.days.count > 1 && isBesideTime($0.range, in: line) } || (days.count > 1 && places.count == 1 && named?.days.count != 1)
        return first ? .terms([(day, nil)]) : .days([day])
    }
    return .none
}

private let weekdayNames: [(String, Int)] = [
    ("thursday", 5), ("wednesday", 4), ("tuesday", 3), ("saturday", 7), ("monday", 2), ("friday", 6), ("sunday", 1),
    ("thurs", 5), ("tues", 3), ("thur", 5), ("weds", 4), ("thu", 5), ("tue", 3), ("wed", 4), ("mon", 2), ("fri", 6), ("sat", 7), ("sun", 1),
]

/// Weekdays on the line, and where. "Monday", "Tue", "Mon/Wed", "Mon-Fri", glued campus codes "MWF", "TTh" and "MoWeFr", and the
/// same with something between ("M/W/F", "M W F"). A letter alone can be a section, so it counts only next to the time or, with `alone`, in
/// a field of its own, when the line has no other day. Days before a number can be a course or a room ("WR 121", "MW 205"), so those
/// of "MWF 205 SCI" need the `course` of the line, and count when they are not that and the line has no other day. Where days stand `behind` every
/// time of a list, what follows them is a room.
private func weekdaySpans(_ line: String, alone: Bool = true, underDay: Bool = false, behind: Bool = false, course: String? = nil) -> [(range: NSRange, days: [Int])] {
    let ns = line as NSString, all = NSRange(location: 0, length: ns.length)
    var spans: [(range: NSRange, days: [Int])] = [], numbered = spans
    func add(_ pattern: String, _ days: (NSRange) -> [Int]) {
        for m in regex(pattern)?.matches(in: line, range: all) ?? [] where !spans.contains(where: { NSIntersectionRange($0.range, m.range).length > 0 }) {
            let found = days(m.range)
            if !found.isEmpty { spans.append((m.range, found)) }
        }
    }
    add(#"(?i)(?<![a-z])mon(?:day)?s?\.?\s*(?:-|to|thru|through)\s*(?:fri|thu(?:rs?)?)(?:day)?s?(?![a-z])"#) { has(ns.substring(with: $0), "(?i)fri") ? [2, 3, 4, 5, 6] : [2, 3, 4, 5] }
    add(#"(?<![A-Za-z])M ?- ?(?:F|Th|TH|R)(?![A-Za-z])"#) { ns.substring(with: $0).hasSuffix("F") ? [2, 3, 4, 5, 6] : [2, 3, 4, 5] }
    for (name, day) in weekdayNames { add("(?i)(?<![A-Za-z])\(name)s?(?![A-Za-z])") { _ in [day] } }
    let glued = "(?<![A-Za-z])(?:(?i:(?:Th|Tu|Sa|Su|[MTWRF]){2,})|(?:Mo|Tu|We|Th|Fr|Sa|Su){2,}|(?:MO|TU|WE|TH|FR|SA|SU){2,})(?![A-Za-z])"
    let time = clockSpan(in: line)?.range
    add(glued) { range in
        let token = ns.substring(with: range), after = ns.substring(from: NSMaxRange(range))
        // The subjects MTH and WRT, whose number can be in the next field.
        let subject = token == token.uppercased() && !dayWords.contains(token)
        // "TUT" is a section and "Mr" a person.
        if ["TUT", "TUTR", "RM", "SUM"].contains(token.uppercased()) || ["Mr", "Mt", "Ft", "mt", "ft"].contains(token) { return [] }
        let days = decodeGlued(token)
        guard days.count > 1 else { return [] }
        // Not the hour of "MWF 10:00", nor the date of "MWF 08/24/2026".
        guard let number = firstMatch("^" + (subject ? #"(?:_[A-Z])?[ \t*-]?"# : "[ -]?") + #"(\d{2,4})(?![\d/]|-\d\d-)"#, after)?[1], !(NSMaxRange(range)...NSMaxRange(range) + 1).contains(time?.location ?? -1) else { return days }
        if let course, !course.hasPrefix(token.uppercased() + number) { numbered.append((range, days)) }
        return []
    }
    let written = spans
    spans = spans.filter { $0.days.count > 1 || !isName($0.range, in: line, time: time, underDay: underDay) }
    // "W 6:00 PM - 8:45 PM Olin 192 Wei Sun" is on Wednesday. In "Mon BIO 101 Lab F 10:00" the letter is a section.
    let isNamed = !spans.isEmpty
    func isLed() -> Bool {
        spans.contains {
            let before = ns.substring(to: $0.range.location), after = ns.substring(from: NSMaxRange($0.range))
            return $0.range.location < (time?.location ?? 0) && (has(before, #"^\W*$"#) && !has(after, #"^ [A-Z][a-z]+ *[\t|;]"#) || has(before, #"[\t|;]\s*$"#) && has(after, #"^\s*[\t|;]"#))
        }
    }
    if isNamed {
        guard let time, daysBeside(time, spans.filter { $0.range.location < time.location }.sorted { $0.range.location < $1.range.location }, in: line).isEmpty else { return spans }
    }
    /// "MW Jones T 9:00" and "Wed, Jones T, 9:00" are taught by T. Jones, and "Thu Nguyen F 9:00" is on Friday.
    func isInitial(_ range: NSRange) -> Bool {
        let others = spans.filter { NSMaxRange($0.range) <= range.location }
        return has(ns.substring(to: range.location), #"\b[A-Z][a-z]+,? $"#) && (others.flatMap(\.days).count > 1 || others.contains { has(ns.substring(from: NSMaxRange($0.range)), #"^\s*[,;|\t]"#) })
    }
    let day = "(?:Mo|Tu|We|Th|Fr|Sa|Su|TH|TU|FR|[MTWRF])"
    /// Letters right before or after the time, or in a field of their own, also one between two dashes. "Lecture T/F questions" and "Smith M, T Jones" have
    /// other ones.
    func inPlace(_ range: NSRange, fields: Bool = true) -> Bool {
        let before = ns.substring(to: range.location), after = ns.substring(from: NSMaxRange(range))
        let ends = has(after, #"^\s*(?:$|[\t|,;])"#), field = ends && has(before, #"(?:^|[\t|,;])\s*$"#) || has(before, #" [-·•] $"#) && has(after, #"^ [-·•] "#)
        let first = time.map { NSMaxRange(range) <= $0.location && !has(ns.substring(with: NSRange(location: NSMaxRange(range), length: $0.location - NSMaxRange(range))), #"[^\s,|;:]"#) } ?? false
        let last = time.map { NSMaxRange($0) <= range.location && (ends || behind) && !has(ns.substring(with: NSRange(location: NSMaxRange($0), length: range.location - NSMaxRange($0))), #"[^\s,|;]"#) } ?? false
        return first || last || fields && field || has(before, #"(?i)^\W*(?:(?:class |meeting )?days?|when|meets)\b\W*$"#)
    }
    add("(?<![A-Za-z/&-])\(day)(?:\\s*[/,&+-]\\s*\(day))+(?![A-Za-z/&-])") { range in
        let letters = ns.substring(with: range), days = decodeGlued(letters)
        // Beside "MWF" an "F/T" is full time, and "T/F" and "M/F" are something else as well.
        guard !isNamed else { return inPlace(range, fields: false) && !["T/F", "M/F", "F/T"].contains(letters) ? days : [] }
        let pair = has(letters, #"^\S+(?:/| ?& ?)\S+$"#) && !["T/F", "M/F"].contains(letters) && days[0] < days[days.count - 1]   // not the "R&W Building"
        return days.count > 2 || pair || inPlace(range) || has(ns.substring(to: range.location), #"^\W*$"#) ? days : []
    }
    guard isNamed || spans.isEmpty else { return spans }
    // In "MWF F2F 9:00", "MWF P/F 9:00" and "MW Sec. 2F 9:00" the F is no Friday, but in "MW/F 9:00" it is one.
    add("(?<![A-Za-z\(isNamed ? "0-9" : "")])\(day)(?: +\(day))*(?![A-Za-z.])") { range in
        let before = ns.substring(to: range.location), days = decodeGlued(ns.substring(with: range))
        if isNamed, has(before, "[/-]$"), !spans.contains(where: { NSMaxRange($0.range) == range.location - 1 }) { return [] }
        guard inPlace(range, fields: alone && !isNamed), !has(before, #"(?i)\b(?:sec(?:t(?:ion)?)?|room|rm|hall|building|bldg|block|group|grp)\.?\s*$"#), !isNamed || days.count > 1 || !isLed() && !isInitial(range) else { return [] }
        return days
    }
    if !spans.isEmpty || !alone { return spans }
    return numbered.isEmpty && time != nil ? written : numbered   // "6:00 PM, Sun, Olin Hall 177" is on Sunday all the same
}

/// "Friday Building" and "Monday Hall", from the start of the text
private let buildingLikeADay = #"(?i)^\w+day (?:building|bldg|hall|annex|cent(?:er|re)|library|auditorium)\b"#

/// "Wei Sun", "Sun, Wei" and "The Sun and the Stars": a word like a day in the name of a person or a class. Under a day of its own (`underDay`) a line
/// has "Thu Nguyen" and "Friday Building" behind its time too. What stands right before the time is a day.
private func isName(_ range: NSRange, in line: String, time: NSRange?, underDay: Bool) -> Bool {
    let ns = line as NSString, written = ns.substring(with: range), after = ns.substring(from: NSMaxRange(range))
    let isLate = time.map { range.location >= NSMaxRange($0) } ?? false, from = isLate ? time.map { NSMaxRange($0) } ?? 0 : 0
    let before = ns.substring(with: NSRange(location: from, length: range.location - from))   // without the PM of "6:00 PM Sun"
    if underDay, isLate || time == nil, has(ns.substring(from: range.location), buildingLikeADay) { return true }
    // "TR 9:00 AM - 9:50 AM Thu Nguyen", but not "Tue Thu Do"
    let family = "(?:Nguyen|Tran|Pham|Hoang|Huynh|Phan|Vu|Vo|Dang|Bui|Ngo|Duong|Trinh|Dinh|Truong|Le|Do|Ho|Ly)"
    if written == "Thu", !has(before, #"(?i)\b(?:mon|tue|wed|fri)[a-z]*\W*$"#), has(after, "^ " + family + #"\b(?! ?\d)"#) || isLate && has(before, #"\b"# + family + " $") && !has(after, #"(?i)^\s*(?:[,/&+-]|and\b)?\s*(?:mon|tue|wed|fri|sat|sun)"#) { return true }
    // "Nguyen, Thu, MW, 9:00" and "(Nguyen, Thu) Monday 9:00", but not "Tran, Thu, Fri, 9:00"
    if written == "Thu", !isLate, has(before, #"\b"# + family + ",? $"), has(after, #"^\)?[\s,;|]*(?:(?i:mon|tue|wed)[a-z]*|[A-Z][a-z]+day|(?:Mo|Tu|We|Th|Fr|[MTWRF])+)\b(?!\.)"#) { return true }
    guard underDay && isLate || written.lowercased() == "sun" && (isLate || written != "SUN") else { return false }
    let name = "(?!(?i:mon|tue|wed|thu|fri|sat|sun|every|online|lec|tut|lab|sem|class|sect|room|hall|" + monthNames + #")[a-z]*\b)(?:[A-Z][A-Za-z'-]++|[A-Z]\b\.?)"#
    // "Sun, Wei", but not the "Sun, Calculus, 9:00" that begins a line, nor "Sun, MATH 101"
    if isLate || time == nil || has(before, #"\w"#), has(after, "^, " + name + #"(?! ?\d)"#) { return true }
    if underDay && isLate, has(after, "^ " + name + #"(?! ?\d)"#) { return true }
    if let time, NSMaxRange(range) <= time.location, !has(ns.substring(with: NSRange(location: NSMaxRange(range), length: time.location - NSMaxRange(range))), #"[^\s,|;:]"#) { return false }
    return has(before, #"(?:^|[^\w'-])"# + name + (underDay && isLate ? ",? $" : " $")) && !has(after, #"(?i)^\s*(?:[,/&+-]|and\b)?\s*(?:mon|tue|wed|thu|fri|sat)"#)
}

/// The days beside a time of the line, when there are any. What stands elsewhere is something else then: the R of "M 6:00 PM - 8:45 PM HUM 130, Roe, R",
/// the building of "TR 9:00 AM - 9:50 AM Friday 132", a time zone (MT) or a way of teaching (FTF).
private func daysOfTime(_ all: [(range: NSRange, days: [Int])], in line: String) -> [(range: NSRange, days: [Int])] {
    guard all.count > 1 else { return all }
    // "Friday Building 399" is a place where the line has its days elsewhere, also right behind them: "Tue Friday Building 399". In "Monday and Friday Hall 12"
    // and "Tuesday Thursday Library 186" it is one of them.
    let ns = line as NSString, spans = all.filter {
        !has(ns.substring(from: $0.range.location), buildingLikeADay)
            || has(ns.substring(to: $0.range.location), #"(?i)\b(?:(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*,? *(?:[,/&]|\band\b) *|[a-z]+day )$"#)
    }
    let sorted = spans.sorted { $0.range.location < $1.range.location }
    var out: [(range: NSRange, days: [Int])] = []
    for time in clockSpans(in: line) { out += daysBeside(time, sorted, in: line).filter { new in !out.contains { $0.range == new.range } } }
    return out.isEmpty ? spans : out
}

/// The days right before one time of the line, or else right after it. "Mon, Wed and Fri" go together, and "FTF", "MW" in two fields don't.
private func daysBeside(_ time: NSRange, _ sorted: [(range: NSRange, days: [Int])], in line: String) -> [(range: NSRange, days: [Int])] {
    let ns = line as NSString
    func touch(_ a: NSRange, _ b: NSRange, together: Bool) -> Bool {
        guard NSMaxRange(a) <= b.location else { return false }
        let gap = ns.substring(with: NSRange(location: NSMaxRange(a), length: b.location - NSMaxRange(a)))
        return has(gap, #"(?i)^(?:[\s,|;:&/+().-]|\b(?:and|at|from|to|weekly|every)\b)*$"#) && (together || has(gap, "[,&/+]|and"))
    }
    var run: [(range: NSRange, days: [Int])] = [], next = time
    /// The "T" before a field with "Friday Building", or behind "(Sun)", goes with no other day.
    func isNext(_ span: (range: NSRange, days: [Int])) -> Bool {
        guard let last = run.last else { return true }
        let (a, b) = last.range.location < span.range.location ? (last.range, span.range) : (span.range, last.range)
        return last.days.count == 1 && span.days.count == 1
            && ((a.length > 2) == (b.length > 2) || !has(ns.substring(with: NSRange(location: NSMaxRange(a), length: b.location - NSMaxRange(a))), #"[\t|;()]"#))
    }
    for span in sorted.reversed() where NSMaxRange(span.range) <= time.location {
        guard touch(span.range, next, together: isNext(span)) else { break }
        run.append(span); next = span.range
    }
    /// "Fri Olsen", "Friday, A." and "Sun" behind a time can be who teaches there, and "(Wed online)" and "Thu lab" are remarks. "Mon, HUM 200" and "Mon Olin
    /// Hall 200" are a day.
    func isPerson(_ day: NSRange) -> Bool {
        let after = ns.substring(from: NSMaxRange(day))
        if has(ns.substring(to: day.location), #"\($"#) || has(after, "^ (?!and)[a-z]") { return true }
        let other = "mon|tue|wed|thu|fri|sat|sun|and|online|remote|zoom|staff|lec|tut|lab|sem|class|sect"
        guard day.length > 2, !has(after, #"^,? (?:[A-Z][\w'.-]* )?(?i:"# + roomNames + #")\b"#) else { return false }
        return ns.substring(with: day).lowercased() == "sun" || has(after, "^,? (?!(?i:" + other + #")[a-z]*\b)[A-Z](?:[a-z'-]|\.|,|$)"#)
    }
    // In "MATH 151 F 9:00-9:50 MWF" the F is a section, unless the days go with another time. MT can be the zone of the time, FTF is face to face, and TH a
    // building.
    if run.count == 1, run[0].range.length == 1, let behind = sorted.first(where: { $0.range.location >= NSMaxRange(time) }), behind.range.length > 1, touch(time, behind.range, together: true),
       !["MT", "FTF", "FT", "TF", "TH"].contains(ns.substring(with: behind.range)),
       behind.days.count > 1 || !isPerson(behind.range), !clockSpans(in: line).contains(where: { touch(behind.range, $0, together: true) }) { run = [] }
    if run.isEmpty {
        next = time
        for span in sorted where span.range.location >= NSMaxRange(time) {
            guard touch(next, span.range, together: isNext(span)) else { break }
            run.append(span); next = span.range
        }
    }
    return run
}

/// "MWF" right before or after a date or a time. With a date, the FT of "BUS7001 Strategy (FT)" and the room "MW 2001" are no days.
private func isBesideTime(_ range: NSRange, in line: String) -> Bool {
    let ns = line as NSString, clock = #"(?i)(?:\d[:.]\d\d\s*(?:"# + dayHalf + #")?|\d\s*"# + dayHalf + #"|\d[-/]\d{2,4})"#
    return has(ns.substring(to: range.location), clock + #"[\s,|;]*$"#) || has(ns.substring(from: NSMaxRange(range)), #"(?i)^[\s,|;:.]*(?:\d{1,2}[:.]\d\d|\d{1,2}\s*"# + dayHalf + #"|\d{1,4}[-/]\d|(?:"# + monthNames + #")\b)"#)
}

private func decodeGlued(_ token: String) -> [Int] {
    let pairs = ["mo": 2, "tu": 3, "we": 4, "th": 5, "fr": 6, "sa": 7, "su": 1]
    let singles = ["m": 2, "t": 3, "w": 4, "r": 5, "f": 6]
    var out: [Int] = []
    var rest = Substring(token)
    while let ch = rest.first {
        let two = String(rest.prefix(2)).lowercased()
        if two.count == 2, let d = pairs[two] {
            out.append(d)
            rest = rest.dropFirst(2)
        } else {
            if let d = singles[String(ch).lowercased()] { out.append(d) }
            rest = rest.dropFirst()
        }
    }
    return out
}

/// The line is only a weekday heading ("Monday", "Mon/Wed/Fri"), so the lines under it use that day.
private func weekdayHeading(_ line: String) -> [Int]? {
    if startTime(in: line) != nil || explicitDate(in: line, from: Date()) != nil { return nil }
    let spans = weekdaySpans(line, alone: false)
    guard !spans.isEmpty, blanked(line, spans.map(\.range)).filter(\.isLetter).count <= 1 else { return nil }
    return spans.flatMap(\.days).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
}

private func blanked(_ line: String, _ ranges: [NSRange], with mark: String = " ") -> String {
    let s = NSMutableString(string: line)
    for r in ranges { s.replaceCharacters(in: r, with: String(repeating: mark, count: r.length)) }
    return s as String
}

/// What is left of a line without its days, dates and times, with blanks or a `mark` in their place.
private func scrub(_ text: String, with mark: String = " ") -> String {
    let line = colonTimes(text)
    var s = " \(blanked(line, weekdaySpans(line).map(\.range) + hourRanges(in: line).map(\.range) + [clockSpan(in: line)?.range].compactMap { $0 }, with: mark)) "
    let half = "(?:" + dayHalfOrLetter + ")?"
    let patterns = [
        #"(?i)\d{1,2}:\d{2}\s*"# + half + #"(?:\s*(?:-|to)\s*\d{1,2}:\d{2}\s*"# + half + ")?",
        #"(?i)\d{1,2}\s*"# + dayHalf + #"(?:\s*(?:-|to)\s*\d{1,2}(?::\d{2})?\s*"# + half + ")?",
        #"\d{4}[-/]\d{2}[-/]\d{2}"#,
        "(?i)\\b(\(monthNames))\\.?\\s+\\d{1,2}(?:st|nd|rd|th)?(?:,?\\s+\\d{4})?\\b",
        #"\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b"#,
        #"(?i)\b(?:LEC|TUT|PRA|LAB|SEM)\d{4}\b"#,
    ]
    for p in patterns { s = replace(p, in: s, with: mark) }
    return s
}

/// The name on a line: without its days and times, its room, and its section ("LEC 001", "001", "Section 2").
private func titleWords(_ line: String) -> String {
    let s = replace(#"[|•·]|(?i:\bsect?(?:ion)?\.? ?\d{1,3}\b)|\b0\d{1,3}\b"#, in: replace(roomWords, in: replace("\\b(?!(?i:\(roomNames))\\b)([A-Z][a-z]+|[IVX]+)\\s+0\\d{1,3}\\b", in: scrub(line), with: "$1")))
    return s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
}

/// The class of a word list that a line names. "Year 12 Physics" is one as a whole, and in "Calculus Section 001" and "Physics Group 01" its section
/// stands behind it.
private func classNamed(_ text: String, _ nicknames: [Nickname]) -> (course: String, kind: String, className: String)? {
    let line = replace(#"^\W*\d{5,6}\b"#, in: text)    // "21340 Statistics": its number at the registrar
    // "Physics Building 205" is no Physics.
    if let name = firstMatch(#"(?i)^\W*(\w.*?) (?:buildings?|bldg|cent(?:re|er)|library|tower|annexe?|complex|pavilion)\b.*\d"#, line)?[1], clockSpan(in: line) == nil,
       nicknames.contains(where: { $0.word.compare(name, options: .caseInsensitive) == .orderedSame }) { return nil }
    let words = replace(#"\s+"#, in: scrub(line)).trimmingCharacters(in: .whitespaces)
    // "Calculus I, Section 001" and "Calculus I, Fall 2026" on Canvas give the class a second name, which every class has.
    let noName = #"(?i)\b(?:"# + sectionNames + #")\b|"# + termWords
    for words in [words, withoutKind(words)] {
        for n in nicknames where has(n.word, #"\d\d"#) && !isCourseCode(n.word) && (words + " ").lowercased().hasPrefix(n.word.lowercased() + " ") && has(replace(noName, in: n.word), "[A-Za-z]{2}") {
            if let m = classMeeting(title: n.word + " " + titleWords(String(words.dropFirst(n.word.count))), nicknames: nicknames) { return m }
        }
    }
    if let m = classMeeting(title: titleWords(line), nicknames: nicknames) { return m }
    // "Spanish Literature 001" is another class, and "Calculus Tutorial 003" and "Calculus Exam 01" are no lectures.
    if case let bare = withoutSection(line), bare != line, [nil, "lecture"].contains(meetingKind(in: line)), let m = classMeeting(title: titleWords(bare), nicknames: nicknames) { return m }
    guard let time = clockSpan(in: line)?.range else { return nil }
    let ns = blanked(line, weekdaySpans(line).map(\.range)) as NSString, before = ns.substring(to: time.location), behind = scrub(ns.substring(from: NSMaxRange(time)))
    // "Music Theory MW 10:00 AM - 10:50 AM Olin Hall 210", or "Online": behind the time stands only a place.
    if isOnlyPlace(behind), let m = classNamed(before, nicknames) { return m }
    // "MW 10:00 AM - 10:50 AM Music Theory Olin Hall 210", but not "Music Building 210"
    let said = replace(#"\s+"#, in: behind).trimmingCharacters(in: .whitespaces)
    guard !has(before, "[A-Za-z]{2}"), let n = nicknames.first(where: { said.lowercased().hasPrefix($0.word.lowercased() + " ") }) else { return nil }
    let place = String(said.dropFirst(n.word.count))
    return isOnlyPlace(place) && !has(place, "(?i)^ (?:\(buildingNames)|gallery|studios?|labs?|house|pavilion|complex|school|college)\\b") ? classMeeting(title: n.word, nicknames: nicknames) : nil
}

/// "Olin Hall 210", "Sidney Smith 1069", "Main Gym" or "TBA", but not "Help session, Hall 210".
private func isOnlyPlace(_ text: String) -> Bool {
    let place = replace(#"(?i)\b\d+(?:\.\d+)? (?:credits?|credit hours?|cr|units?)\b"#, in: scrub(text)), rest = replace(whereWords, in: place)
    return (rest != place || has(place, #"\b[A-Z]?\d{3,4}[A-Z]?\b"#)) && !has(rest, asideWords) && !has(rest, otherWords)
        && !has(rest, #"\b(?!(?:of|the|and)\b)[a-z]|(?i)\b(?:help|sessions?|discussions?|recitations?|tutoring|mentoring|prep|hours|groups?|meetings?|problems?|projects?|reviews?|society|team|party|social|orientation|info)\b"#)
}

/// "World History Section 001" without its section
private func withoutSection(_ line: String) -> String { replace(#"(?i)\b(?:"# + sectionNames + #")\.? 0\d{1,3}\b"#, in: line) }

/// Words before the number of a section.
private let sectionNames = "sect?(?:ion)?|groupe?|gruppe|grupo|grp|class|period|stream|set|cohort|div(?:ision)?|batch|track|lec(?:ture)?"

/// "21340" alone on a line is the number of a class at the registrar.
private let registrarNumber = #"^\W*\d{5,6}\W*$"#

/// "Room 012" is a room and "Algebra 012" a title with its section.
private let roomNames = "hall|room|block|building|theat(?:re|er)|auditorium|amphi|aula|raum|salle|floor|level|wing"

private func room(in line: String, course: String) -> String {
    var s = scrub(line), from = 0
    let letters = course.prefix { $0.isLetter }, digits = course.drop { $0.isLetter }.drop { $0 == " " }
    if !letters.isEmpty && !digits.isEmpty {
        let written = "\\b\(letters)(?:&|_[A-Z])?[ \\t*-]?\(digits)"
        // "Math 101" can be the course, when it is nowhere in capitals.
        let places = regex(written)?.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)).map(\.range) ?? []
        if let first = places.first { s = blanked(s, places); from = first.location }
        else if let first = s.range(of: "\(letters) \(digits)", options: .caseInsensitive) { s.replaceSubrange(first, with: " ") }
    } else {
        s = s.replacingOccurrences(of: course, with: " ")
    }
    guard let re = regex(#"\b([A-Z][A-Za-z]{1,12})\s+([A-Z]?\d{2,4}[A-Z]?|(?<=Room )\d{5})\b"#) else { return "" }
    let ns = s as NSString
    let skip = ["lecture", "tutorial", "practical", "practicle", "laboratory", "seminar", "workshop", "office", "lec", "tut", "pra", "lab", "sem",
                "sec", "sect", "section", "crn", "fall", "winter", "spring", "summer", "term", "week", "year", "semester", "quarter", "session", "intersession"]
    var twin = "", late = ""
    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
        let building = ns.substring(with: m.range(at: 1)), number = ns.substring(with: m.range(at: 2))
        let at = (line as NSString).range(of: "\(building) \(number)", options: .backwards)
        let isLate = at.length > 0 && clockSpan(in: line).map { NSMaxRange($0.range) <= at.location } == true, isLab = building.lowercased() == "lab" && number.hasPrefix("0") && isLate
        if monthNumber(building) != nil || skip.contains(building.lowercased()) && !isLab || isTerm(building, number) || ["OPEN", "FULL", "WAIT", "SEATS"].contains(building) { continue }
        if has(number + ns.substring(from: NSMaxRange(m.range)), #"^(?:1[5-9]|20)\d\d ?- ?(?:1[5-9]|20)?\d\d\b"#) { continue }
        // "UGRD", "25", "MATH101": in fields of their own before the course they are something else.
        if m.range.location < from, ns.substring(with: m.range).contains("\t") { continue }
        // "MWF 205 SCI" has its days first.
        if building.count > 2, dayWords.contains(building.uppercased()) { continue }
        // "Algebra 001" and "Calculus II 001" are a title and its section, "Hall 08" is a room, and so is "Boyd 0306" after the time.
        if number.hasPrefix("0"), has(building, "^[IVX]+$") { continue }
        if number.hasPrefix("0"), building != building.uppercased(), !has(building, "(?i)^(?:\(roomNames)|lab)$") {
            if late.isEmpty, isLate { late = "\(building) \(number)" }
            continue
        }
        // "CS 1331/ECE 2031" is one class of two courses.
        if has(ns.substring(to: m.range.location), #"/\s*$"#) { twin = twin.isEmpty ? "\(building) \(number)" : twin; continue }
        return "\(building) \(number)"
    }
    return twin.isEmpty ? late : twin
}

private struct FoundMeeting {
    var course: String
    var kind: String
    var className: String
    var room: String
    var sure = true // false when only its place says that it is a class (CourseCode)
}

/// The class on a line. `title` is the part that names it, for a source that keeps the room in a field of its own.
private func meeting(in line: String, title: String? = nil, nicknames: [Nickname], classes: [String: String]) -> FoundMeeting? {
    let said = meetingKind(in: line, roomApart: title != nil && title != line)
    if said == "skip" { return nil }
    var read = courseCode(in: title ?? line, classes: classes, roomApart: title != nil)
    /// "Calculus TUT 0101" is a tutorial, though "TUT 0101" looks like a room behind the name.
    func found(_ m: (course: String, kind: String, className: String), _ course: String, _ room: String) -> FoundMeeting? {
        guard said != "tutorial" || nicknames.contains(where: { $0.className == m.className && $0.tutorials }) else { return nil }
        return FoundMeeting(course: course, kind: said == "tutorial" ? "tutorial" : m.kind, className: m.className, room: room)
    }
    // "Calc Lecture SCI 205" is the class a word list calls Calc.
    var named = read?.loose == false || nicknames.isEmpty ? nil : classNamed(line, nicknames)
    if let m = named {
        let listed = plainCourseCode(m.course.replacingOccurrences(of: " ", with: ""))
        let name = nicknames.filter { $0.className == m.className }.compactMap { line.range(of: $0.word, options: .caseInsensitive) }.map { NSRange($0, in: line).location }.min()
        /// "MATH 101 Calc" has the class's own code before its name. "9:00 SCI 205 Calc" has the room first.
        func isBeforeName(_ own: CourseCode) -> Bool {
            guard let name, NSMaxRange(own.range) <= name else { return false }
            return subjects.contains(String(own.code.prefix { $0.isLetter })) || clockSpan(in: line).map({ own.range.location < $0.range.location }) != false || !room(in: line, course: own.code).isEmpty
        }
        if isCourseCode(listed) {
            // "CHEM 102 Chemistry" is not the Chemistry whose list has CHEM 101.
            let same = matches(#"\b\#(listed.prefix { $0.isLetter })[ \t*-]?\d{2,4}[A-Z]?\d?\b(?!(?<=\D\d\d):\d)"#, title ?? line).map { plainCourseCode($0.filter { $0.isLetter || $0.isNumber }) }
            // "Orgo CHEM 1800" is the CHEM 241 whose list asks for Orgo, in a room.
            let length = listed.filter(\.isNumber).count, isAfter = name.map { name in read.map { $0.range.location > name } ?? true } == true
            if let other = same.first(where: { isAfter ? $0.filter(\.isNumber).count == length : $0.filter(\.isNumber).count <= length }), !same.contains(listed) { read = CourseCode(code: other, loose: true); named = nil }
            // Nor is "MAT 185 Linear Algebra" the Linear Algebra whose list has MAT188. "9:00 SCI 205 Calculus" has the room first.
            else if let own = read, plainCourseCode(own.code) != listed, same.isEmpty, isBeforeName(own) { named = nil }
        } else if let own = read, case let code = own.code {
            // "PHYS 110 Physics" is the Physics whose list has no code, and "MATH 101 Calc" the Calc. "MATH 151" in "Physics Building 205" is in a building.
            let isBuilding = !nicknames.contains { $0.className == m.className && has(line, "(?i)\\b\(NSRegularExpression.escapedPattern(for: $0.word))\\b(?! (?:\(buildingNames))\\b)") }
            if m.className.uppercased().hasPrefix(code.prefix { $0.isLetter }) || !isBuilding && isBeforeName(own) { return found(m, code, room(in: line, course: code)) }
            if isBuilding { named = nil }
        }
    }
    if named == nil, let read {
        let code = read.code, kind = said ?? "lecture"
        let name = classes[code] ?? nicknames.first { $0.word.uppercased().filter { !$0.isWhitespace } == code }?.className ?? code
        if kind == "tutorial" && !nicknames.contains(where: { ($0.code == code || $0.className == name) && $0.tutorials }) {
            return nil
        }
        return FoundMeeting(course: code, kind: kind, className: name, room: room(in: line, course: code), sure: read.sure || said != nil || classes[code] != nil)
    }
    guard let m = named else { return nil }
    let place = read.map { room(in: line, course: $0.code) } ?? ""
    return found(m, m.course, place.isEmpty ? room(in: line, course: m.course) : place)
}

/// What begins before this is in the next 14 days.
func inTwoWeeks(_ now: Date = Date()) -> Date {
    let day = Calendar.current.startOfDay(for: now)
    return Calendar.current.date(byAdding: .day, value: 14, to: day) ?? day.addingTimeInterval(14 * 86_400)
}

private func scheduleWindow(from start: Date, until lastDay: Date? = nil) -> (begin: Date, end: Date) {
    let cal = Calendar.current
    let begin = cal.startOfDay(for: start).addingTimeInterval(-reminderUntil)
    var end = inTwoWeeks(start)
    if let lastDay {
        let last = cal.startOfDay(for: lastDay)
        let after = cal.date(byAdding: .day, value: 1, to: last) ?? last.addingTimeInterval(86_400)
        if after < end { end = after }
    }
    return (begin, end)
}

private func inWindow(_ slots: [ClassSlot], from start: Date, until lastDay: Date? = nil) -> [ClassSlot] {
    let w = scheduleWindow(from: start, until: lastDay)
    return slots.filter { $0.start >= w.begin && $0.start < w.end }
}

private func dedupe(_ slots: [ClassSlot]) -> [ClassSlot] {
    var seen: [String: ClassSlot] = [:]
    for s in slots {
        if let old = seen[s.key] {
            if old.room.isEmpty && !s.room.isEmpty { seen[s.key] = s }
        } else {
            seen[s.key] = s
        }
    }
    return seen.values.sorted { $0.start < $1.start }
}

private func atTime(_ day: Date, _ t: (h: Int, m: Int)) -> Date? {
    Calendar.current.date(bySettingHour: t.h, minute: t.m, second: 0, of: day)
}

private func occurrences(weekday: Int, time: (h: Int, m: Int), from start: Date, until lastDay: Date? = nil) -> [Date] {
    let cal = Calendar.current
    let w = scheduleWindow(from: start, until: lastDay)
    var day = cal.startOfDay(for: start)
    var out: [Date] = []
    while day < w.end {
        if cal.component(.weekday, from: day) == weekday, let t = atTime(day, time), t >= w.begin && t < w.end {
            out.append(t)
        }
        guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
        day = next
    }
    return out
}

func weekdayName(_ day: Int) -> String {
    ["", "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][day]
}

/// The list of classes in PeopleSoft, which many schools use: the course is a heading, and every cell of its meetings stands on a
/// line of its own or after a tab ("MATH 1300 - Calculus I", then "Lecture", "MoWeFr 9:00AM - 9:50AM", "SCI 205", "08/24/2026 -
/// 12/11/2026"). As one line for each meeting, with the course in front. Any other text stays as it is.
private func classList(_ text: String, nicknames: [Nickname], classes: [String: String]) -> String {
    guard has(text, #"(?i)\bclass nbr\b"#) else { return text }
    var course = "", kind = "", cells: [String] = [], out: [String] = [], isUnread = false
    for cell in text.components(separatedBy: CharacterSet(charactersIn: "\n\t")).map({ $0.trimmingCharacters(in: .whitespaces) }) where !cell.isEmpty {
        // "ENGLISH 1110.01 - First-Year English", "CSCI-UA 101 - Intro to Computer Science"
        if let m = firstMatch(#"^([A-Z][A-Z_&-]*(?: [A-Z]+)* ?\d\w*(?:[.-]\w+)?) - \S"#, cell) {
            // "MATH-M 211" can't be read, and its room would be the class.
            course = courseCode(in: m[1], classes: classes) != nil || classMeeting(title: titleWords(cell), nicknames: nicknames) != nil ? m[1] : ""
            isUnread = isUnread || course.isEmpty
            kind = ""; cells = []
        }
        else if has(cell, #"(?i)^(?:class nbr|start/end date)"#) { cells = [] }
        else {
            // The number of the class begins a section, whose kind follows.
            if has(cell, #"^\d{4,6}$"#) { kind = "" }
            if let m = firstMatch(#"(?i)(?:^|\s)(lecture|lec|laboratory|lab|tutorial|tut|discussion|dis|recitation|rec|seminar|sem|studio|practicum|tst|prj)(?:\s|$)"#, cell) { kind = m[1] }
            cells.append(cell)
        }
        guard !course.isEmpty, has(cell, #"\d/\d{1,4}\s*-\s*\d{1,4}/\d{1,2}/\d{1,4}$"#) else { continue }
        // The second meeting of a section has no kind of its own.
        out.append(([course] + (cells.contains { $0.contains(kind) } ? [] : [kind]) + cells).joined(separator: "\t"))
        cells = []
    }
    return out.isEmpty && !isUnread ? text : out.joined(separator: "\n")
}

/// Words that say what a meeting is, or only name what follows, in front of its day and time or on a line of their own.
private let meetingWords = #"(?i)\b(?:class(?:es)?|lectures?|tutorials?|lab(?:oratory)?s?|practicals?|seminars?|workshops?|studios?|discussions?|recitations?|meets?|meetings?|scheduled?|sections?|groups?|(?:live )?sessions?|days?|dates?|times?|when|weekly|every|from|and|on|at)\b|\b(?!tuth[a-z]?\b)(?:lec|tut|pra|lab|sem|sect?|dis|rec|gr)\.? ?[a-z]?\d{0,4}[a-z]?\b"#
private let teacherWords = #"(?i)\b(?:instructors?|taught by|professor|prof|dr|staff|offices?)\b"#
private let buildingNames = "buildings?|bldg|hall|theat(?:re|er)|auditorium|cent(?:re|er)|tower|wing|block|library|annexe?"
/// Words of a place, which can have no number, and of who teaches there.
private let whereWords = #"(?i)\b(?:instructors?|taught by|professor|prof|dr|staff|hall|rooms?|rm|theat(?:re|er)|auditorium|building|bldg|block|floor|level|wing|tower|campus|cent(?:re|er)|gym|library|location|where|online|remote|virtual|zoom|tba|tbd)\b"#

/// A label of a place at the start of a line, and a word or sign right before a place.
private let placeLabel = #"(?i)^\W*(?:(?:home|class)?rooms?|rm|locations?|where|buildings?|bldg|venue|offices?)\b[^:\d]{0,20}:"#
private let placeBefore = #"(?i)(?:\b(?:(?<!enrolled |registered )in|at|office|venue)\b[.:]?|@|\x{1F4CD}\x{FE0F}?)[\s*_]*$"#
/// "SCI 205 (Science Building)" and "SCI 205 - Main Campus": what follows the code says that it is a room. "SCI 205, Smith" can be one.
private let placeAfter = #"(?i)^[\s(,-]*(?:[\w&'.]+ ){0,3}(?:buildings?|bldg|hall|campus|cent(?:re|er)|tower|wing|floor|level|theat(?:re|er)|auditorium)\b\W*$|^, (?-i:[A-Z][a-z]+)$"#
/// What else is on in a week.
private let otherWords = #"(?i)\b(?:practice|training|work|shift|gym|club|job|rehearsal|dentist|doctor|appointment|dinner|lunch|breakfast|commute|sleep|study(?:ing)?|soccer|football|basketball|volleyball|swim(?:ming)?|yoga|church)\b"#

/// "8/12/26, 11:02 AM  Student Detail Schedule", which a browser prints over every page.
private let printStamp = #"(?i)^\W*(?:\d{1,2}[/.]\d{1,2}[/.]\d{2,4}|\d{4}-\d{2}-\d{2}), \d{1,2}:\d{2}(?::\d{2})?\s?(?:"# + dayHalf + #")?(?!\s*(?:-|to)\s*\d)(?:\s|$)"#
/// Subjects by their full names, which are more often a class than a building.
private let subjectNames = #"(?i)\b(?:accounting|algebra|anthropology|astronomy|biology|calculus|chemistry|chinese|economics|english|french|geography|geology|geometry|german|history|italian|japanese|korean|literature|mathematics|philosophy|physics|psychology|sociology|spanish|statistics)\b"#

/// "Main Building 204", "Hall 12" and "Science 205" are rooms. "Physics 101", "Science 10" and "Chess club, room 204" say what is on.
private func isAddress(_ line: String) -> Bool {
    let parts = line.components(separatedBy: ","), room = parts[parts.count - 1], end = #"(?: \([\w ]+\))?$"#
    return parts.dropLast().allSatisfy { has($0, whereWords) } && (has(room, #"^\s*(?:[A-Z][\w'&.-]* )*(?:"# + whereWords + #") [A-Z]?\d{1,4}[A-Z]?"# + end)
        || has(room, #"^\s*(?:[A-Z][\w'&.-]* ){1,4}[A-Z]?\d{3,4}[A-Z]?"# + end) && !has(room, subjectNames))
}
/// "Hall 1130", "Online", "LT1" and "54-100" are where a class is. "3 credits", "Weeks 10-12", "Fall 2026" and "CRN 12345" only have a number.
private func isRoomLike(_ line: String) -> Bool {
    !has(line, listWords) && !has(line, #"(?i)\b(?:20[23]\d|credits?|units|weeks?|crn|id|nbr|gpa|total|page|seats?)\b|\blevel:"#)
        && (has(line, roomWords) || has(line, whereWords) || has(line, #"^[A-Za-z]{0,5}[ .-]?\d{1,4}[A-Za-z]?(?:[ .-][A-Za-z]{0,3}\d{1,4}[A-Za-z]?)?$"#))
}
private let codeInBrackets = #"[A-Za-z]{3}.* \([A-Z]{2,8}[ -]?\d{3,4}[A-Z]?\)$"#
/// Words of a line that is over a list ("BSIT 201 class schedule").
private let listWords = #"(?i)\b(?:schedule|timetable|classes|courses|fall|winter|spring|summer|autumn|term|semester|quarter|trimester|week|year|group|section|batch|plan)\b"#
/// Part of a programme: "Section A", "Year 3", "2nd Semester", "Fall 2026".
private let partName = #"(?i)\b(?:section|group|batch|semester|term|trimester|quarter|year) ?(?:[a-z]|\d{1,2})\b|\b(?:first|second|third|fourth|fifth|\d(?:st|nd|rd|th)) (?:semester|term|trimester|quarter)\b|\b(?:second|third|fourth|fifth|[2-5](?:nd|rd|th))[- ]year\b|\b(?:fall|winter|spring|summer|autumn) (?:semester|term|20\d\d)\b"#
/// Words of a line that only speaks of a class ("Waitlist: MATH 101"), and of a class that has no times.
private let asideWords = #"(?i)\b(?:pre-?req\w*|co-?req\w*|wait-?list\w*|exams?|mid-?terms?|finals?|tests?|quiz\w*|textbooks?|office hours|drop\w*|full|closed|cancel+ed|need|e-?mail|or|due|homework|assignments?|swap|instead|not)\b"#
/// A line about a class that is none of its meetings. "Assignments due" alone has its time on the next line.
private let noteWords = #"(?i)^\W*(?:(?:weekly|daily|all) )?(?:mid-?terms|exams|quizzes|tests|assignments|homework|problem sets?)\b.* (?:every|each|on|via|due|in|are|is|at|by|per) +\w|^\W*(?:synchronous|in[- ]person|hybrid|live)\W*$"#
/// "General Biology with Lab" and "Lecture and Lab" name a whole class.
private let withLab = #"(?i)(?:\b(?:with|and|plus|incl\w*)|[&+/])\s*(?:a |the )?lab(?:s|oratory)?\b"#
private let unarranged = #"(?i)\b(?:async\w*|tb[ad]|arranged|no (?:set )?times?|self-paced)\b"#
private let timelessWords = #"(?i)\b(?:online|web|remote|virtual|async\w*|tb[ad]|arranged|appointment|no (?:set )?times?|self-paced)\b"#

/// The name of a column, alone on its line. A table that was copied cell by cell starts with all of them.
private let campusName = #"(?i)\bcampus$|^campus:"#
/// Nobody knows yet where, or who teaches it.
private let notYetKnown = #"(?i)^\W*(?:tb[ad]\W*)+$"#
private let phoneNumber = #"(?<!\d)\(?[2-9]\d\d\)?[-. ] ?[1-9]\d\d[-. ]\d{4}(?!\d)"#
/// "ID 912 3456 7890"
private let zoomNumber = #"\d{3}[- ]\d{3,4}[- ]\d{4}(?!\d)"#
/// Not "241 201 4567", which can be a course with its section and the number of the class.
private let phoneWithSigns = #"(?<!\d)(?:\([2-9]\d\d\) ?|[2-9]\d\d[-.]|[2-9]\d\d (?=\d{3}[-.]))[2-9]\d\d[-.]\d{4}(?!\d)"#
private let phoneWords: Set<String> = ["TEL", "PHONE", "PH", "CALL", "CELL", "FAX", "TEXT", "SMS", "TTY", "MOB", "HOME", "WORK", "DEPT", "EXT", "ID"]
private let columnName = #"(?i)^\W*(?:(?:crn|code|course|class|module|subject|title|name|description|section|sec|component|credits?|units?|days?|dates?|times?|hours?|periods?|sessions?|terms?|semester|start|end|schedule|when|meets|meetings?|instructors?(?:\(s)?|teacher|professor|faculty|lecturers?|status|type|campus|building|room|classroom|location|venue|where|number|no|nbr|pattern|and)\b\W*+)++$"#

/// Whether the codes beside the times of a list are rooms: "MATH 101 Calculus I", then "Tue 14:00 Sci 205". They are where every time has
/// its class on a line of its own. After "Prereqs MATH 101", "Tue 14:00 EAR 201" and "Wed 10:00 ZOO 252" are the classes themselves.
private func areRooms(_ rows: [(line: String, course: CourseCode?, isTime: Bool, isOnline: Bool)], known: (CourseCode) -> Bool) -> Bool {
    let timeFirst = rows[0].isTime
    func timeFollows(_ i: Int) -> Bool? { i + 1 < rows.count ? rows[i + 1].isTime : nil }
    let heads = rows.indices.filter { !rows[$0].isTime && timeFollows($0) == true }.compactMap { rows[$0].course }, timed = Set(heads.map(\.code))
    // One line that could be anything ("BSCS 21") is no class over all of them.
    if !timeFirst, timed.count == 1, !heads.contains(where: known), Set(rows.compactMap { $0.isTime ? $0.course?.code : nil }).count > 1 { return false }
    /// What stands before the code of a class.
    func lead(_ i: Int) -> String { rows[i].course.map { (rows[i].line as NSString).substring(to: $0.range.location) } ?? rows[i].line }
    func isAside(_ i: Int, _ words: String) -> Bool { has(words, asideWords) || has(lead(i), #"(?i)\b(?:for|about|to|of|in|see|after|before|than|like)\s*$"#) }
    // "CS 499 Final Year Project" beside "MATH 101 Calculus" is a class like it.
    let isPlain = !timeFirst && rows.indices.contains { !rows[$0].isTime && timeFollows($0) == true && rows[$0].course != nil && !isAside($0, rows[$0].line) }
    var rooms: Set<String> = [], named = false
    for (i, row) in rows.enumerated() {
        let line = row.line as NSString
        if row.isTime {
            if let course = row.course {
                rooms.insert(course.code)
                named = named || has(line.substring(from: NSMaxRange(course.range)), #"(?i)^[\s,(-]*(?:lecture|lec|class|sect?|section|tut|tutorial)(?:\b|\d)"#)
            }
            // A class can have two rooms, but hardly three, and not "EAR 201 lecture" and "ZOO 252 lecture".
            if timeFirst ? timeFollows(i) != false : rooms.count > (named ? 1 : 2) { return false }
            continue
        }
        rooms = []; named = false
        let timeless = has(replace(#" - [A-Z0-9]{1,4}$"#, in: row.line), timelessWords)    // "Accounting - MGT 2101 - WEB" has WEB for its section
        if timeFirst || timeFollows(i) == true { if isAside(i, isPlain ? lead(i) : row.line) || timeless { return false } }
        else if !isAside(i, row.line), !timeless, !row.isOnline, row.course.map({ timed.contains($0.code) }) != true { return false }
    }
    return true
}

/// All classes and then as many times, or the other way round: columns that a copy tore apart, as one line for each. Two of each can also be a class
/// without a time and one with two, so these give none. nil for any other list.
private func tornColumns(_ rows: [(line: String, isCourse: Bool, isTime: Bool, bare: Bool, days: Int, isPlace: Bool)]) -> [String]? {
    var marks = rows.filter { $0.isTime || $0.isCourse && !has($0.line, timelessWords) }
    if marks.first?.isCourse == true { while marks.last?.bare == true { marks.removeLast() } }   // their rooms
    let half = marks.count / 2, one = marks.prefix(half), other = marks.suffix(half), courses = one.first?.isCourse == true ? one : other
    guard half > 1, marks.count == 2 * half, Set(one.map(\.isTime)).count == 1, Set(other.map(\.isTime)).count == 1, one[0].isTime != marks[half].isTime, Set(courses.map(\.bare)).count == 1 else { return nil }
    let times = one[0].isTime ? one : other
    guard half > 2, times.allSatisfy({ $0.days > 0 }) else { return [] }
    let places = rows.suffix(half).allSatisfy { $0.bare || $0.isPlace } ? rows.suffix(half).map(\.line) : Array(repeating: "", count: half)
    return zip(zip(courses, times), places).map { "\($0.0.line)\t\($0.1.line)\t\($1)" }
}

/// A list with each class and its times on lines of their own, as one line for each meeting. The class comes first ("MATH 101 Calculus
/// I", then "MWF 10:00-10:50" and "Hall 1130"), or its time does. Where some line has both, the text stays as it is, so this only
/// changes what gives nothing, or gives the room for the class.
private func oneLineEach(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String]) -> String {
    enum Part { case course, time, days, kind, place, dates, stranger, other, note }
    struct Row { var line: String; var time: ClockSpan?; var course: CourseCode?; var part = Part.other; var days = 0; var bare = false, last = false, isTerm = false, isTitle = false }
    var rows: [Row] = []
    for raw in text.components(separatedBy: "\n") {
        let line = colonTimes(replace(#"^\s*\d{1,2}[.)]\s+(?=[A-Za-z]{2})"#, in: raw, with: "").trimmingCharacters(in: .whitespaces))   // "2. PHYS 110"
        if line.hasPrefix("#") || line.hasPrefix(">") || has(line, printStamp) || has(line, #"^[-=_*~]{3,}$"#) { continue }
        if !line.isEmpty { rows.append(Row(line: line, time: clockSpan(in: line))) } else if !rows.isEmpty { rows[rows.count - 1].last = true }
    }
    // An empty line ends a group, unless there is one after every line, or after all but one of many.
    if case let tight = rows.dropLast().filter({ !$0.last }).count, tight == 0 || tight == 1 && rows.count > 4 { for i in rows.indices { rows[i].last = false } }
    // A row of hours is over a grid, and none of them is a class's.
    if !rows.contains(where: { $0.time != nil }) || rows.contains(where: { $0.time != nil && clockSpans(in: $0.line).count > 2 && weekdaySpans($0.line).isEmpty }) { return text }
    for i in rows.indices { rows[i].course = courseCode(in: rows[i].line, classes: classes) }
    // Where the lines of the classes begin with "Course Code:", "CS 101 class schedule" over them is none.
    let labelled = rows.indices.filter { i in rows[i].course.map { has((rows[i].line as NSString).substring(to: $0.range.location), "^\\W*" + courseLabel) } == true }
    if labelled.count > 1, !rows[..<labelled[0]].contains(where: { $0.time != nil }) || !rows[labelled[labelled.count - 1]...].contains(where: { $0.time != nil }) {
        for i in 0..<labelled[0] where has(rows[i].line, listWords) { rows[i].course = nil }
    }
    // "Title: ENGLISH 101" beside "Course: ENG 101" is its title.
    func isNamed(_ i: Int) -> Bool { has(rows[i].line, #"(?i)^\W*(?:(?:course|class) )?(?:title|name) ?[:=]"#) }
    for (a, b) in zip(labelled, labelled.dropFirst()) where b == a + 1 && isNamed(a) != isNamed(b) && rows[a].time == nil && rows[b].time == nil {
        let title = isNamed(a) ? a : b
        rows[title].course = nil
        rows[title].isTitle = true
    }
    /// "MATH 101" with a blank or a dash. The one that a word list has isn't `loose`, but is written like the others.
    func isInTwo(_ row: Row) -> Bool {
        row.course.map { $0.loose || classes[$0.code] != nil && has((row.line as NSString).substring(with: $0.range), #"^[A-Za-z]+[ \t-]\d"#) } != false
    }
    let inTwo = rows.allSatisfy { $0.time != nil || isInTwo($0) }
    /// How many digits the classes with a title have. "CHEM 205" beside "MATH 1300 Calculus I" is a room.
    let lengths = Set(rows.compactMap { row -> Int? in
        guard row.time == nil, let course = row.course else { return nil }
        let after = (row.line as NSString).substring(from: NSMaxRange(course.range))
        return has(after, "[A-Za-z]{4}") && !has(after, whereWords) ? course.code.filter(\.isNumber).count : nil
    })
    func subject(_ course: CourseCode) -> Bool {
        classes[course.code] != nil || subjects.contains(String(course.code.prefix { $0.isLetter })) && (lengths.count != 1 || !course.loose || lengths.contains(course.code.filter(\.isNumber).count))
    }
    var asked: [String: Bool] = [:]     // a long outline has many lines, and each is asked for more than once
    func named(_ line: String) -> Bool {
        if nicknames.isEmpty { return false }
        if let known = asked[line] { return known }
        let isName = classNamed(line, nicknames) != nil
        asked[line] = isName
        return isName
    }
    /// "MWF 9:00 Physics Building 205" under "MATH 151", "Calculus I", where a class is called Physics too
    func isBuilding(_ i: Int, after time: NSRange) -> Bool {
        guard let above = rows[..<i].lastIndex(where: { $0.time != nil || $0.course != nil }), rows[above].time == nil, !rows[above..<i].contains(where: \.last) else { return false }
        return !has(replace(meetingWords, in: scrub((rows[i].line as NSString).substring(to: time.location))), "[A-Za-z]{2}")
    }
    let code = #"[A-Za-z]+[ -]?\d+[A-Z]?"#
    var rooms: Set<String> = []
    let year = Calendar.current.component(.year, from: start)
    for i in rows.indices {
        guard let time = rows[i].time else {
            // "FA26 Schedule" and "SY2026" stand over a list, and are no class of it.
            if let course = rows[i].course, classes[course.code] == nil {
                let letters = String(course.code.prefix { $0.isLetter }), number = String(course.code.drop { $0.isLetter })
                let isTitled = has((rows[i].line as NSString).substring(from: NSMaxRange(course.range)), "[A-Za-z]{3}") && !has(rows[i].line, listWords)
                if isTerm(letters, number) || (!subject(course) && !isTitled && abs((Int(number) ?? 0) - year) < 2) { rows[i].course = nil; rows[i].isTerm = true }
            }
            continue
        }
        if let course = rows[i].course {
            // "Tue 14:00 Sci 205" can have the room of the class above, and so can "Tue 14:00 SCI205". "Tue 14:00 QRS 110 Sci 205" has a class.
            let after = (rows[i].line as NSString).substring(from: NSMaxRange(course.range)), isLabelled = has((rows[i].line as NSString).substring(to: course.range.location), courseLabel)
            guard course.loose || inTwo && !has(after, "[A-Za-z]"), !subject(course), !isLabelled, course.range.location > time.range.location, !has(scrub(after), roomWords) else { return text }
            rooms.insert(course.code)
        }
        if named(rows[i].line), !isBuilding(i, after: time.range) { return text }
    }
    if rows.contains(where: { $0.time == nil && $0.course.map { rooms.contains($0.code) } == true }) { return text }
    if nicknames.isEmpty, !rows.contains(where: { $0.course != nil }) { return text }

    /// "08/24/2026" on a line of its own, without a day of the week.
    func isDate(_ i: Int) -> Bool {
        rows.indices.contains(i) && rows[i].time == nil && rows[i].course == nil && explicitDate(in: rows[i].line, from: start) != nil && !has(scrub(rows[i].line), "[A-Za-z]{2}") && weekdaySpans(rows[i].line).isEmpty
    }
    /// The first and the last day of a class, on two lines. In a list that goes from date to date, two of one week are two days, with nothing on at the
    /// first, and two on top are the date of a mail and the first day.
    let isDated = rows.indices.contains { isDate($0) && !isDate($0 - 1) && !isDate($0 + 1) }
    func isFirstOrLast(_ i: Int) -> Bool {
        guard isDate(i), let day = explicitDate(in: rows[i].line, from: start) else { return false }
        return !(isDated && rows[..<i].allSatisfy { $0.time == nil && $0.course == nil }) && [i - 1, i + 1].contains {
            isDate($0) && (!isDated || abs(explicitDate(in: rows[$0].line, from: start)?.timeIntervalSince(day) ?? 0) > 6.5 * 86_400)
        }
    }
    func isMark(_ row: Row) -> Bool { row.time != nil || row.course != nil }
    /// "Calculus I" under or over "MATH 1300" is its title where a word list has both, also with a section between them.
    func isTitleOfCode(_ i: Int) -> Bool {
        guard !nicknames.isEmpty, !isMark(rows[i]), let name = classNamed(rows[i].line, nicknames)?.className else { return false }
        return [rows[..<i].last(where: isMark), rows[(i + 1)...].first(where: isMark)].contains { row in row.map { $0.time == nil && classes[$0.course!.code] == name } == true }
    }
    /// The words after a time are its room and who teaches it: it stands right over its class in a list whose times come first, or it is the first one under
    /// its class where each class has an empty line there.
    let marks = rows.indices.filter { isMark(rows[$0]) || named(rows[$0].line) && !isTitleOfCode($0) }
    let isTimeFirst = marks.first.map { rows[$0].time != nil } == true
    let pairs = zip(marks, marks.dropFirst()).filter { rows[$0].time == nil && rows[$1].time != nil }
    let owned: Set<Int> = isTimeFirst ? Set(zip(marks, marks.dropFirst()).filter { $1 == $0 + 1 && rows[$0].time != nil && rows[$1].time == nil && !rows[$0].last }.map(\.0))
        : (pairs.count > 1 || marks.count == 2) && pairs.allSatisfy { a, b in rows[a..<b].contains(where: \.last) } ? Set(pairs.map(\.1)) : []
    /// The words after a time, without its room and its kind
    func besides(_ i: Int, _ time: ClockSpan) -> [String] {
        let rest = replace(roomWords, in: (rows[i].line as NSString).substring(from: NSMaxRange(time.range)))
        return replace(whereWords, in: replace(meetingWords, in: scrub(rest))).components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 2 }
    }
    /// Between "Statistics", which has no code, and "MWF 1:00 PM"
    func isUnderName(_ i: Int) -> Bool {
        guard i > 0, !rows[i - 1].last, i + 1 < rows.count, rows[i + 1].time != nil else { return false }
        return named(rows[i - 1].line) || has(rows[i - 1].line, "[A-Za-z]{3}") && !rows[..<i].reversed().prefix { $0.time == nil }.contains { $0.course != nil }
    }
    // "Main Campus" and "Jane Doe" are after another time of a class too.
    let usual = Set(rows.indices.flatMap { i in rows[i].time.map { owned.contains(i) || i == 0 || !rows[i - 1].last ? besides(i, $0) : [] } ?? [] })
    for i in rows.indices {
        let line = rows[i].line, spans = weekdaySpans(line), dated = explicitDate(in: line, from: start) != nil
        rows[i].days = dated ? 1 : spans.flatMap(\.days).count
        if let time = rows[i].time {
            // "Dentist Tue 14:00" is no meeting of the class above, nor "Mon 17:00-21:00 Work", nor any other word after an empty line. Right under a class
            // "TR 11:00-12:15 Gym" has a place.
            let lead = scrub((line as NSString).substring(to: min(time.range.location, spans.map(\.range.location).min() ?? .max)))
            let rest = replace(roomWords, in: (line as NSString).substring(from: NSMaxRange(time.range)))
            let above = rows[..<i].lastIndex { ![.other, .kind, .note, .dates].contains($0.part) }, isUnderClass = above.map { rows[$0].part == .course && !rows[$0..<i].contains(where: \.last) } == true
            let strange = has(rest, otherWords) && !isUnderClass || (i > 0 && rows[i - 1].last && !owned.contains(i) && !has(lead, meetingWords) && besides(i, time).contains { !usual.contains($0) })
            if !has(replace(meetingWords, in: lead), "[A-Za-z]{2}"), !strange { rows[i].part = .time }
        } else if rows[i].isTitle || isTitleOfCode(i) {
            rows[i].part = .other
        } else if rows[i].course == nil, isAddress(line), has(line, whereWords), named(line), i > 0, !rows[i - 1].last, let above = rows[..<i].last(where: isMark), above.time == nil,
                  rows[(i + 1)...].first(where: isMark)?.time != nil {
            rows[i].part = .place   // "Physics Building 205" between "MATH 151" and its time, where a class is called Physics too
        } else if let course = rows[i].course, has(line, placeLabel) || course.loose && !subject(course)
                    && (has((line as NSString).substring(to: course.range.location), whereWords + "|" + placeBefore) || i > 0 && has(rows[i - 1].line, #"(?i)^\W*(?:room|location|where|building|office)\W*$"#)
                        && !(i > 1 && has(rows[i - 2].line, columnName) && i + 1 < rows.count && !has(rows[i + 1].line, columnName))) {
            rows[i].part = .place   // "Room: SCI 205", or "Room" and then "SCI 205", but not under "Days", "Time", "Room", the names of columns
        } else if let course = rows[i].course, course.loose, !subject(course), i > 0, rows[i - 1].part == .course,
                  has((line as NSString).substring(to: course.range.location), #"(?i)^\W*(?:lecture|lab|tutorial|seminar|discussion|recitation|class)\W+$|^(?-i:[A-Z][a-z]+), $"#) {
            rows[i].part = .place   // "Lecture - SCI 205" or "Smith, SCI 205" under its class
        } else if let course = rows[i].course, course.loose, i > 0, has(course.code, #"^(?:DIS|REC)(?:0\d*|\d{2,3})$"#), !has(replace(meetingWords, in: scrub(line)), "[A-Za-z]{2}") {
            rows[i].part = .kind    // "DIS 101" under a class is its section, and "REC 7391" a class
        } else if let course = rows[i].course, course.loose, has(course.code, #"^(?:SECT?|GRP|CLASS|NBR|REF|ID)\d+$"#), course.range.length == (line as NSString).length,
                  rows[..<i].last(where: { [.course, .time, .days, .stranger].contains($0.part) })?.part == .course {
            rows[i].part = .kind    // so is "Sec 101", though "SEC 110" can be a course on Security, and "Ref 1234" is its number
        } else if rows[i].course != nil || named(line) {
            // Several classes are no heading, and those that one asks for, or is the same as, say nothing.
            let lead = rows[i].course.map { (line as NSString).substring(to: $0.range.location) } ?? line
            rows[i].part = has(line, "(?i)requisite|exclusion|equivalent") || has(lead, #"(?i)cross-? ?list|same as|also (?:listed|offered)|combined with|formerly"#) ? .other
                : firstMatch(#"(?:[,;&+]|\band\b) *(?!(?:LEC|TUT|PRA|LAB|SEM|SECT?|DIS|REC|CRN|ROOM|RM|HALL)\b)([A-Z]{2,5})[ -]?\d{2,4}\b"#, line).map { m in
                    // "MATH 1300, SCI 205" has its room there.
                    subjects.contains(m[1]) || !(rows[i].course.map(subject) ?? false) } == true ? .stranger : .course
            // "SCI 205" alone on a line can be the room of the time above, or the next class.
            rows[i].bare = rows[i].course.map { course in
                let after = (line as NSString).substring(from: NSMaxRange(course.range))
                return course.loose && !subject(course) && !has((line as NSString).substring(to: course.range.location), #"\w"#) && (!has(after, #"\w"#) || has(after, placeAfter))
            } == true
        } else if case .terms = lineDates(line, from: start, days: spans), spans.isEmpty {
            rows[i].part = .dates   // "8/24/2026 - 12/11/2026" and "(begins Aug 24)" are of the time beside them, and no day over a list
        } else if isFirstOrLast(i) {
            rows[i].part = .dates
        } else if case let words = replace(#"(?i)\b(?:course|instruction(?:al)?|event|type|components?|format|activity|kind|nbr|number)\b|\bcomput(?:er|ing) (?=practical)"#, in: replace(meetingWords, in: scrub(line))),
                  !has(dated ? replace(whereWords, in: replace(roomWords, in: words)) : words, "[A-Za-z]{2}"), rows[i].days > 0 || has(line, meetingWords) {
            rows[i].part = rows[i].days > 0 ? .days : has(line, withLab) ? .note : .kind
        } else if i > 0, rows[i - 1].part == .course || rows[i - 1].part == .time && (i + 1 == rows.count || rows[i + 1].time == nil), !has(line, withLab),
                  has(line, #"(?i)^(?:[\w&'-]+ ){1,6}(?:lab(?:oratory)?|practical)(?: (?:class|session))?$"#) {
            rows[i].part = .kind    // "General Chemistry Lab" under the class
        } else if dated || has(line, noteWords) || has(line, phoneNumber) || (has(line, #"\d"#) && has(line, asideWords) && meetingKind(in: line) == "skip") {
            rows[i].part = .note    // "Midterm: Oct 14", "4 credits, no final", "Quizzes every Friday", "Questions? Call 555-123-4567"
        } else if rows[i].isTerm || has(line, registrarNumber) && isUnderName(i) {
            rows[i].part = .note
        } else if has(line, #"^0\d{1,2}$"#), !(i > 0 && rows[i - 1].part == .place && !has(rows[i - 1].line, #"\d"# + "|" + campusName)) {
            rows[i].part = i > 0 && rows[i - 1].part == .time ? .note : .kind   // "001" is a section, unless "Olin Hall" is over it
            rows[i].line = "Section " + line
        } else if !has(line, #"(?i)^\d{1,2}\.(?:00|25|50|75)0?(?: ?(?:cr|credits?|units?|credit hours?|hours?|hrs?)\.?)?$"#), has(line, #"^(?:\d\d-\d{3}|\d{1,2}[A-Z]{0,3}\.[A-Z]{0,2}\d{2,4}[A-Z]?|[A-Z]{2,5} [A-Z]\d{3,4}|(?:[A-Z] ){1,2}[A-Z]? ?\d{3}|[A-Z]{2,5}[-_][A-Z]+ \d{3})[A-Z]?\b(?:-\d)?(?!:)"#) {
            rows[i].part = .stranger    // "15-112", "18.06", "COMS W1004", "C S 312", "MATH-M 211": classes this can't read. "3.00" is a number of credits.
        } else if let m = firstMatch(#"^([A-Za-z]{2,12})[ -]?(\d+)"#, line), !has(line, whereWords), !has(line, meetingWords), !has(line, listWords), subjects.contains(m[1].uppercased()) || m[2].count == 1,
                  !(m[0] == line && !subjects.contains(m[1].uppercased()) && rows[..<i].last { ![.other, .days, .kind, .dates].contains($0.part) && !isTeacher($0) && !has($0.line, notYetKnown) }?.part == .time
                    && rows[(i + 1)...].first { isMark($0) || named($0.line) }?.time == nil) {
            // "BIOL 3 Cells" is a class this can't read. "Calculus 2" can be one, and "Units 4" is none. "LT9" alone under a time is its room, unless its own
            // comes next.
            rows[i].part = m[1] == m[1].uppercased() || subjects.contains(m[1].uppercased()) ? .stranger : .other
        } else if has(line, #"(?i)^[a-z].* (?:to|since|from|before|after|until) 1\d{3}$"#) {
            rows[i].part = .other   // "US History to 1877"
        } else if has(line, #"\d"#) || has(line, whereWords) {
            // "Engineering Economy (ISYE 3025)" is a class too, of a subject this doesn't know.
            rows[i].part = has(line, codeInBrackets) && !has(line, whereWords) ? .stranger : .place
        }
    }
    // So is "101" under a code, where "001" stands beside any, and over a code where "001" stands over one.
    let sections = rows.indices.filter { rows[$0].part == .kind && has(rows[$0].line, #"^Section 0\d{1,2}$"#) }
    func isUnderCode(_ i: Int) -> Bool { i > 0 && rows[i - 1].part == .course }
    func isOverCode(_ i: Int) -> Bool { i + 1 < rows.count && rows[i + 1].part == .course }
    let areSectionsOver = sections.contains { isOverCode($0) && !isUnderCode($0) }
    for i in rows.indices where !sections.isEmpty && rows[i].part == .place && has(rows[i].line, #"^\d{2,3}$"#) && (isUnderCode(i) || areSectionsOver && isOverCode(i) && !rows[i].last) {
        rows[i].part = .kind
        rows[i].line = "Section " + rows[i].line
    }
    // "Days" between "9:00 AM - 9:50 AM" and "MWF", in each class of a list with such lines
    let columnNames = Dictionary(grouping: rows.indices.filter { rows[$0].part == .kind && has(rows[$0].line, columnName) }) { rows[$0].line }
    for i in columnNames.values.filter({ $0.count > 1 }).joined() { rows[i].part = .note }
    // "SCI238" and "HUM114" are rooms where the classes are written "BIO 101" and "ENG 101", or "BIO101 Cells": each stands right under a time or a class.
    func isWhole(_ i: Int) -> Bool { rows[i].part == .course && has(rows[i].line, #"^[A-Za-z]+\d+[A-Za-z]?$"#) }
    func isUnlike(_ i: Int) -> Bool { rows[i].part == .course && !isWhole(i) }
    /// "SCIENCE 205" is read as one piece, and can be such a room as well.
    func isLong(_ i: Int) -> Bool { rows[i].part == .course && rows[i].course?.loose == false && has(rows[i].line, #"^[A-Z]{6,12}[ \t]\d{2,4}[A-Z]?$"#) }
    let whole = rows.indices.filter(isWhole), glued = rows.indices.filter { i in (isWhole(i) || isLong(i)) && rows[i].course.map(subject) == false }
    // Right under a time that comes before every class it is the class, unless the title is with the next code.
    let past = (rows.lastIndex { ![.other, .note].contains($0.part) } ?? 0) + 1, timeLeads = rows.first { $0.part == .course || $0.part == .time }?.part == .time
    /// "Fall 2026", "3 credits", "3.0", "14620" and "Main Campus" are of the class over them.
    let isOfClass = #"(?i)^\W*(?:(?:(?:term|semester|session): *)?"# + termWords + #"|(?:\d[\d.]*+\W*+)?(?:credits?|cr|units?|hours?|hrs?|ects|crn|weeks?)\W*+(?:\d[\d. -]*+)?|\d{1,2}(?:\.\d{1,2})?|\d{5,6}|[\w'-]+ campus|campus: *[\w'-]+)\W*$"#
    // The title of a class, its section or who teaches it can stand between them. "EDUC383", "TBA", "TR", "11:00 AM" is a class.
    func isTitleOrTeacher(_ row: Row) -> Bool { !timeLeads && (row.part == .other || isTeacher(row)) }
    func isBeside(_ row: Row) -> Bool { !timeLeads && (isTitleOrTeacher(row) || row.part == .kind || has(row.line, notYetKnown)) }
    var isFirstUnlike: Bool { rows.firstIndex { $0.part == .course }.map(isUnlike) == true }
    /// Under a time, or under the days that follow it. Who teaches can stand between them where the first class is "KIN 216" or has a title.
    func isUnder(_ i: Int) -> Bool {
        if rows[i - 1].part == .time { return true }
        guard !timeLeads, isFirstUnlike, let above = rows[..<i].lastIndex(where: { !isBeside($0) }) else { return false }
        return rows[above].part == .time || rows[above].part == .days && above > 0 && rows[above - 1].part == .time
    }
    func below(_ i: Int) -> Int {
        let next = rows[(i + 1)...].firstIndex { !isBeside($0) } ?? past
        return next < past && rows[next].part == .days ? rows[(i + 1)...].firstIndex { !isTitleOrTeacher($0) } ?? past : next
    }
    // "Online" is under one time, such a code or a room under each other, and only one day follows a code: they are rooms, and a class has two times.
    let unders = rows.indices.filter { rows[$0].part == .time }.map { i in rows[(i + 1)...].firstIndex { ![.time, .days, .kind, .dates].contains($0.part) } }
    func isRoomName(_ i: Int?) -> Bool { i.map { rows[$0].part == .place && !isTeacher(rows[$0]) } == true }
    let areAllRoomed = unders.allSatisfy { i in isRoomName(i) || i.map(glued.contains) == true } && unders.contains { isRoomName($0) && !has(rows[$0!].line, #"\d"#) }
        && glued.allSatisfy { rows[($0 + 1)...].prefix { [.time, .days, .kind, .dates].contains($0.part) }.reduce(0) { $0 + $1.days } < 2 }
    // "MATH151" alone on its line over its days is a class, so "KIN216" is one too, unless they are such rooms, the list ends with one, or an empty line is
    // over the others only.
    let areClasses = !glued.contains { below($0) >= past || $0 > 0 && !rows[$0 - 1].last && rows.dropLast().contains(where: \.last) }
        && whole.contains { !glued.contains($0) && $0 + 1 < rows.count && [.days, .time].contains(rows[$0 + 1].part) }
        && !areAllRoomed
    // No class that this knows is written like that, nor is the first of all, and some code can only be a room, under a time and over a class: then "ENG 101",
    // "MWF 9:00", "HUM114", "TR 11:00" has the room of the first time.
    let isSecondRoom = !timeLeads && whole.count == glued.count && rows.indices.first { rows[$0].part == .course }.map(isUnlike) == true
        && rows.indices.dropFirst().contains { i in rows[i - 1].part == .time && (rows[i].bare || glued.contains(i)) && (i + 1 == rows.count || rows[i + 1].part == .course) }
    if !glued.isEmpty, !areClasses, glued.allSatisfy({ i in
        guard i > 0 else { return false }
        let next = below(i), above = rows[..<i].lastIndex { !isBeside($0) } ?? 0
        if isSecondRoom, rows[i - 1].part == .time, i + 1 < rows.count, rows[i + 1].part == .time { return true }
        // "Robotics Club" and "SCI205" under a time that comes first, where other classes have such rooms
        if timeLeads, i > 1, rows[i - 1].part == .other, [.time, .days].contains(rows[i - 2].part), i + 1 == past || [.days, .time].contains(rows[i + 1].part),
           glued.contains(where: { $0 > 0 && isUnlike(rows[..<$0].lastIndex { $0.part != .other && !isTeacher($0) } ?? 0) }) { return true }
        return isUnder(i) && (next >= past || rows[next].part == .days ? !timeLeads : isUnlike(next) && !(timeLeads && rows[next].bare)) || isUnlike(above) && (i + 1 == past || [.days, .time].contains(rows[i + 1].part))
    }) { for i in glued { rows[i].bare = true } }
    // "KIN-216" is written like the classes this knows, and "SCI 205" isn't. Over a room no time follows, but a room can be written like that too.
    func sign(_ i: Int) -> String { firstMatch(#"^[A-Za-z]+([ -]?)\d"#, rows[i].line)?[1] ?? "?" }
    var signs = Set(rows.indices.filter { rows[$0].part == .course && !rows[$0].bare && rows[$0].course.map(subject) == true }.map(sign))
    // Of classes that this doesn't know, the first one says how they are written beside rooms like "SCI205".
    if signs.isEmpty, !timeLeads, glued.contains(where: { rows[$0].bare }), let top = rows.firstIndex(where: { $0.part == .course }), rows[top].bare, isUnlike(top) { signs = [sign(top)] }
    let others = Set(rows.indices.filter { rows[$0].bare }.map(sign))
    let same = rows.indices.filter { i in rows[i].bare && signs.contains(sign(i)) && rows[..<i].last { $0.part == .time || $0.part == .course && !$0.bare }?.part != .course }
    if signs.count == 1, !others.isSubset(of: signs), timeLeads || same.allSatisfy({ i in
        hasTimeNext(i) && rows[i].course?.range.length == (rows[i].line as NSString).length
    }) { for i in same { rows[i].bare = false } }
    /// Its time or its days come next, after its title, its section, "TBA" or "3 credits".
    func hasTimeNext(_ i: Int) -> Bool {
        rows[(i + 1)...].first { ![.other, .kind, .dates, .note].contains($0.part) && !isTeacher($0) && !has($0.line, isOfClass + "|" + notYetKnown + #"|^\d+$"#) }
            .map { [.time, .days].contains($0.part) } == true
    }
    /// What comes after a line, but not the title of a class or who teaches it
    func next(_ i: Int) -> Row? { rows[(i + 1)...].first { $0.part != .other && !isTeacher($0) } }
    // "Main Campus" and then "SCI 205" under each time: the room of that campus. There are more codes than times and one is over the next class, so they
    // are not all classes.
    let campuses = rows.indices.drop { ![.course, .time].contains(rows[$0].part) }.filter { rows[$0].part == .place && has(rows[$0].line, campusName) }
    if campuses.count > 1, rows.filter({ $0.part == .course }).count > rows.filter({ $0.part == .time }).count,
       campuses.contains(where: { i in i + 1 < rows.count && next(i + 1).map { $0.part == .course && !(timeLeads && $0.bare) } == true }), campuses.allSatisfy({ i in
        i + 1 < rows.count && (rows[i + 1].bare || glued.contains(i + 1) || rows[i + 1].part == .place && has(rows[i + 1].line, #"\d"#))
    }) { for i in campuses { rows[i + 1].part = .place; rows[i + 1].bare = false } }
    // "Schedule for CS 101 students", or "CS 1331" alone, over the line with its title
    for i in rows.indices.dropLast() where rows[i].part == .course && rows[i + 1].part == .course && rows[i].course.map({ $0.code == rows[i + 1].course?.code }) == true { rows[i].part = .note }
    // "Aug 21, 2026 at 10:32 AM" beside times on weekdays says when the page was printed or the mail was sent.
    func isStamp(_ row: Row) -> Bool { row.part == .time && endTime(in: row.line) == nil && explicitDate(in: row.line, from: start) != nil }
    if rows.contains(where: { $0.part == .time && !isStamp($0) && !weekdaySpans($0.line).isEmpty }) { for i in rows.indices where isStamp(rows[i]) { rows[i].part = .note } }
    // The clock of a screenshot stands over everything. The times of the list say more, or it ends with one, as no list does whose times are first.
    if let clock = rows.firstIndex(where: { $0.part != .other }), rows[clock].part == .time, rows[clock].days == 0, endTime(in: rows[clock].line) == nil,
       case let times = rows[(clock + 1)...].filter({ $0.part == .time }), !times.isEmpty,
       times.allSatisfy({ $0.days > 0 || endTime(in: $0.line) != nil }) || rows.last(where: { ![.place, .kind].contains($0.part) })?.part == .time { rows[clock].part = .other }
    guard var top = rows.firstIndex(where: { $0.part == .course || $0.part == .time }) else { return text }
    var first = rows[top].part
    /// "English Section 1" is a class where "Calculus Section 2" is one, and no heading over the list.
    let numbered = #"(?i)\b(?:section|sec|group)\.? \d{1,3}$"#, areNumbered = rows.contains { $0.part == .course && $0.course == nil && has($0.line, numbered) }
    func title(_ i: Int) -> String { withoutSection(areNumbered ? replace(numbered, in: rows[i].line) : rows[i].line) }
    // "Section 2 of 3" or "Registered: 3 classes" over the first class. "Calculus, 3 credits" right over the first time is a class itself.
    for i in 0..<top where rows[i].part == .place && !isRoomLike(rows[i].line)
        && (first == .course || i + 1 < top || has(title(i), listWords) || !has(replace(#"(?i)\b(?:registered|enrolled|total|credits?|units?|hours?|weeks?|page|seats?|level|status)\b"#, in: rows[i].line), "[A-Za-z]{4}")) { rows[i].part = .note }
    func isTeacher(_ row: Row) -> Bool { row.part == .place && has(row.line, teacherWords) }
    func isPlace(_ i: Int) -> Bool { rows[i].bare || rows[i].part == .place && !isTeacher(rows[i]) }
    let titled = rows.indices.filter { rows[$0].part == .course && !rows[$0].bare }
    /// The first class has its room over its time.
    let isFirstOver = rows.firstIndex { $0.part == .course }.map { c in
        rows.indices[(c + 1)...].prefix { rows[$0].part != .time }.contains { isPlace($0) && !has(rows[$0].line, notYetKnown) }
    } == true
    // "001", "3.0", "US History to 1877" and "Main Campus" between a class and the room over its time are not its room. "Olin Hall" over "110" is. "SCI205"
    // right under a time is no class where the first one is "KIN 216", so what follows it isn't its room.
    if first == .course {
        func places(over c: Int) -> [Int] {
            rows.indices[(c + 1)...].prefix { ![.time, .days, .stranger].contains(rows[$0].part) && !(rows[$0].part == .course && !rows[$0].bare) && !rows[$0 - 1].last }.filter { isPlace($0) }
        }
        for c in titled where !(isFirstUnlike && glued.contains(c) && c > 0 && rows[c - 1].part == .time) {
            let over = places(over: c)
            guard let room = over.last, over.count > 1, rows[room].bare || has(rows[room].line, #"^(?!(?i:room|rm|suite|floor|level|crn|class|sect?|section|credits?|units?|hours?|seats?|cap|capacity|enrolled|enrollment|waitlist|id|ref|index|fall|winter|spring|summer|autumn|term|semester|weeks?|page|year|group)\b)[A-Za-z].*\d"#), next(room).map({ [.time, .days].contains($0.part) }) == true else { continue }
            // "TBA" over "Hall 1130" and its time is who teaches there. Over "KIN 216" it can be the time of the class above, unless that one has a title, or
            // the room of another class stands as many lines under its code.
            let isLikeOthers = rows[c + 1].part == .other || has(replace(meetingWords, in: scrub(replace(code, in: rows[c].line))), "[A-Za-z]{3}")
                || titled.contains { other in other != c && places(over: other).last == other + room - c && !rows[other..<(other + room - c)].contains { has($0.line, notYetKnown) } }
            let isTaughtThere = isFirstOver && (!rows[room].bare || isLikeOthers) && [.time, .days].contains(rows[room + 1].part)
            for i in over.dropLast() where !rows[i].bare && (!has(rows[i].line, timelessWords) || isTaughtThere && has(rows[i].line, notYetKnown)) { rows[i].part = .other }
        }
    }
    // "MATH 151", "Calculus I", "SCI 205", "Jane Smith", "MWF 9:00": who teaches there looks like a title, so the room looks like a class. It is the room where
    // each class of the list has such a code before its time, or a room with a number; one can have none where the others are of subjects this knows. Where a
    // room stands under the time, "CHEMISTRY 001" is a title.
    if first == .course {
        var groups: [(codes: [Int], time: Int)] = [], codes: [Int] = []
        for i in rows.indices[top...] {
            if rows[i].part == .course { codes.append(i) } else if rows[i].part == .time, !codes.isEmpty { groups.append((codes, i)); codes = [] }
        }
        func hasRoom(_ range: Range<Int>) -> Bool { rows[range].contains { $0.part == .place && !isTeacher($0) && has($0.line, #"\d"#) } }
        func letters(_ i: Int) -> String { String((rows[i].course?.code ?? "").prefix { $0.isLetter }) }
        /// The code is all there is on the line, and of no subject this knows.
        func isRoomCode(_ i: Int) -> Bool { rows[i].course.map(subject) == false && rows[i].course?.range.length == (rows[i].line as NSString).length }
        let twos = groups.filter { $0.codes.count == 2 }, areKnown = twos.count > 1 && twos.allSatisfy { rows[$0.codes[0]].course.map(subject) == true }
        /// Whether a line stands between the room, or this code, and the time: who teaches there. nil without a room
        func isTaught(_ group: (codes: [Int], time: Int), under code: Int? = nil) -> Bool? {
            (code ?? rows[group.codes[0]..<group.time].lastIndex { $0.part == .place && !isTeacher($0) && has($0.line, #"\d"#) })
                .map { rows[($0 + 1)..<group.time].contains { [.other, .place].contains($0.part) } }
        }
        /// A time has a room under it that is not over the next one. "3 credits" and "14620" are none.
        let isAnyUnder = rows.indices.dropFirst().contains {
            rows[$0 - 1].part == .time && rows[$0].part == .place && !isTeacher(rows[$0]) && has(rows[$0].line, #"\d"#) && has(rows[$0].line, "[A-Za-z]") && !has(rows[$0].line, isOfClass)
                && ($0 + 1 == rows.count || ![.time, .days].contains(rows[$0 + 1].part))
        }
        let areRoomsTaught = Set(twos.map { isTaught($0, under: $0.codes[1]) }), isTitledList = groups.contains { rows[$0.codes[0] + 1].part == .other }
        /// All rooms have such a line under them, or none has. Only some do where it is the title of another class, as in "KIN 216", "Group Fitness", unless
        /// there is one building.
        let areAlike = twos.count > 1 ? areRoomsTaught.count == 1 || Set(twos.map { letters($0.codes[1]) }).count == 1
            : twos.allSatisfy { !isTitledList && $0.codes[1] == $0.codes[0] + 1 } || groups.allSatisfy { $0.codes.count == 2 || areRoomsTaught.contains(isTaught($0)) }
        if groups.count > 1, areAlike, codes.isEmpty, groups.allSatisfy({ group in
            guard group.codes.count == 2 else { return group.codes.count == 1 && (areKnown && !isAnyUnder || hasRoom(group.codes[0]..<group.time)) }
            let a = group.codes[0], b = group.codes[1]
            return isRoomCode(b) && letters(a) != letters(b) && !(rows[a + 1].part == .kind && rows[b + 1].part == .kind) && !hasRoom((a + 1)..<b) && !hasRoom((b + 1)..<group.time) && !(b == a + 2 && has(rows[a + 1].line, #"(?i)\bwait-?list"#))
                && !rows[a..<b].contains { has($0.line, timelessWords) && !(twos.count > 1 && has($0.line, notYetKnown)) }
        }) {
            // "SCI 210" right over a second time is another room of the class above, and so is "SCI 210", "Jane Smith" where she teaches in the first one. With
            // someone else there it can be a class.
            let buildings = Set(twos.map { letters($0.codes[1]) })
            for (n, group) in groups.enumerated() {
                guard let code = group.codes.last, group.codes.count == 2 || n > 0 && isRoomCode(code) && buildings.contains(letters(code)) else { continue }
                let under = rows.indices[(code + 1)..<group.time].filter { [.other, .place].contains(rows[$0].part) }, isSame = under.contains { i in rows[..<code].contains { $0.line == rows[i].line } }
                if group.codes.count == 1, !under.isEmpty, !isSame, !areRoomsTaught.contains(true) || under.count > 1 { continue }
                let isUnder = hasRoom(group.time..<(n + 1 < groups.count ? groups[n + 1].codes[0] : rows.count))
                rows[code].part = isUnder ? .note : .place
                rows[code].bare = false
                guard group.codes.count == 1 else { continue }
                // Who teaches stands under the room, or over it, as in another meeting.
                if isSame { for i in under { rows[i].part = .note } }
                let above = groups[n - 1].time
                for i in (above + 1)..<code where rows[i].part == .other && rows[..<above].contains(where: { $0.line == rows[i].line }) { rows[i].part = .note }
            }
        }
    }
    /// Only a start or an end: "9:00 AM".
    func isClock(_ row: Row) -> Bool { row.part == .time && row.days == 0 && endTime(in: row.line) == nil }
    /// How many classes with a title, or times, have a room right under them.
    func roomsUnder(_ part: Part) -> Int { rows.indices.dropFirst().filter { rows[$0 - 1].part == part && !rows[$0 - 1].bare && isPlace($0) }.count }
    // "Hall 1130", "MATH 1300 Calculus I", "MWF 9:00": each class has its room over it, and none under its time. "Main Campus" over the first is no room
    // where the others have a number.
    func isNumbered(_ i: Int) -> Bool { i > 0 && has(rows[i - 1].line, #"\d"#) }
    if titled.count > 1, isNumbered(titled[0]) || !titled.contains(where: isNumbered), rows.last(where: { ![.other, .note].contains($0.part) })?.part == .time, titled.allSatisfy({ i in
        i > 0 && isPlace(i - 1) && (i == titled[0] ? !rows[..<(i - 1)].contains { $0.part == .time } : rows[i - 2].part == .time)
    }) {
        for i in titled { rows.swapAt(i - 1, i) }
        top = titled[0] - 1
        first = .course
    }
    // The last line that is not the room or the days of another, nor stands under the last class as its title or its teacher does.
    let last = rows.indices.last { i in
        ![.days, .kind, .dates, .note].contains(rows[i].part) && !(isPlace(i) && (has(rows[i].line, #"\d"#) || has(rows[i].line, timelessWords)))
            && !(rows[i].part == .other && rows[..<i].last { ![.other, .note, .kind, .place].contains($0.part) && !$0.bare }?.part == .course)
    } ?? top
    /// A time is next, and there is a class for each. Rooms like "Olin 1819" don't count.
    func areTimesFirst(under i: Int) -> Bool {
        let marks = rows[(i + 1)...].filter { $0.part == .course || $0.part == .time }
        return marks.first?.part == .time && [marks, marks.filter { !$0.bare }].contains { marks in marks.filter { $0.part == .time }.count * 2 == marks.count }
    }
    /// "BSCS 21" over classes that all have a title, and "CS 2028", with the year it ends, are what someone studies. A class looks the same where the last
    /// one of the list has no time, so this is only for a list with a heading for each day: some day has two classes, or three days follow each other.
    func isProgramme(_ i: Int) -> Bool {
        guard let course = rows[i].course, course.range.length == (rows[i].line as NSString).length, !rows[last...].contains(where: { has($0.line, timelessWords) }) else { return false }
        let marks = rows[(i + 1)...].filter { [.course, .time, .days].contains($0.part) }, headings = marks.filter { $0.part == .days }.map { weekdaySpans($0.line).flatMap(\.days) }
        guard marks.first?.part == .days, zip(marks, marks.dropFirst()).contains(where: { $0.part == .course && $1.part == .time && $1.days == 0 })
                || headings.count > 2 && headings.allSatisfy({ $0.count == 1 }) && zip(headings, headings.dropFirst()).allSatisfy({ $0[0] < $1[0] }) else { return false }
        let year = Calendar.current.component(.year, from: start), others = rows[(i + 1)...].filter { $0.part == .course && !$0.bare }
        if let ends = firstMatch(#"\d{4}$"#, course.code).flatMap({ Int($0[0]) }), (year...year + 6).contains(ends) { return true }
        return !subject(course) && others.count > 1 && others.allSatisfy { row in
            row.course.map { has((row.line as NSString).substring(from: NSMaxRange($0.range)), "[A-Za-z]{3}") } == true
        }
    }
    /// "BSIT 201 class schedule" over times that have their classes under them, and "BSIT 201 Section A, College of Computing" where no other class has a
    /// section or the classes have their rooms under them. "KIN 216 Group Fitness" and "JPN 201 Second-Year Japanese" are classes.
    func isHeading(_ i: Int) -> Bool {
        func words(_ line: String) -> Set<String> { Set(regex(listWords)?.matches(in: line, range: NSRange(line.startIndex..., in: line)).map { (line as NSString).substring(with: $0.range).lowercased() } ?? []) }
        guard let course = rows[i].course, !subject(course), case let own = words(rows[i].line), !own.isEmpty, i + 1 < rows.count, !isPlace(i + 1) else { return false }
        if !own.isDisjoint(with: ["schedule", "timetable", "classes", "courses"]) || roomsUnder(.course) > max(1, roomsUnder(.time)) { return true }
        let rest = (rows[i].line as NSString).replacingCharacters(in: course.range, with: " ")
        return (has(rest, #"^\W*(?:"# + partName + #")\W*(?:$|(?<=[,(|–-] ?))"#) || !has(replace(#"(?i)\b(?:first|second|third|fourth|fifth|\d+(?:st|nd|rd|th)|code|name)\b"#, in: replace(listWords, in: rest)), "[A-Za-z]{3}"))
            && !rows[(i + 1)...].contains { $0.part == .course && !words($0.line).isDisjoint(with: own) }
    }
    if first == .time {
        // "World History" over the first time is a class this can't read. Each class has its time under it, where the list ends with a time.
        // "Jane Doe" is none, where the last time has as many codes under it as the others, or a room besides, nor is "Main Campus" or the name of a column.
        let groups = rows[top...].reduce(into: [[Bool]]()) { if $1.part == .time { $0.append([]) } else if $1.part == .course { $0[$0.count - 1].append($1.bare) } }, codes = groups.map(\.count)
        // "MATH 151", then "SCI 205" under a time: so "KIN 216" alone under the last one is a class as well.
        let isClassLast = codes.last! > 0 && groups.contains { $0.first == false && $0.contains(true) } && !groups.contains { $0.first == true && $0.contains(false) }
        let isRoomed = codes.last! > 0 && rows[(rows.lastIndex { $0.part == .time } ?? 0)...].contains { $0.part == .place && isRoomLike($0.line) }
        let isShort = codes.last! < codes.max()! && !isRoomed && !isClassLast
        // The days can stand between the two, as over the other times.
        let areDaysOver = isShort && codes.count > 1 && top > 1 && rows.indices[top...].allSatisfy { rows[$0].part != .time || rows[$0 - 1].part == .days }
        var name = top - (areDaysOver ? 2 : 1)
        // "World History", "001" or "In Person", "TR 3:30 PM"
        while name > 0, !rows[name - 1].last, rows[name].part == .kind && has(rows[name].line, #"\d"#) || rows[name].part == .note && has(rows[name].line, noteWords + "|" + registrarNumber) { name -= 1 }
        // "F 1:00 PM", "TBA", "Tom Brown" at the end: who teaches stands under the room of the last time.
        let isTimeLast = rows[last].part == .time || rows[last].part == .other && last > 1 && rows[last - 1].part == .place && !isTeacher(rows[last - 1]) && rows[..<(last - 1)].last { ![.kind, .note, .dates].contains($0.part) }?.part == .time
        // "MWF 9:00", "Jane Smith", "Calculus", "TR 11:00", "Wei Chen": what stands under the last time stands under each other one as well, over the next class.
        // Classes with a code can have their title there, and the last one can be a club.
        func lines(from a: Int, to b: Int) -> [Bool] { rows[(a + 1)..<b].filter { $0.part != .note }.map { $0.part == .place && !isTeacher($0) } }
        let times = rows.indices[top...].filter { rows[$0].part == .time }, own = lines(from: times.last!, to: rows.count)
        let isUnderEach = !own.isEmpty && !rows.contains { $0.part == .course && $0.course != nil } && zip(times, times.dropFirst()).allSatisfy { a, b in rows[a..<b].firstIndex { $0.part == .course }.map { lines(from: a, to: $0) == own } != false }
        // "Hall 101" or "TBA" right over the first time: each class has its room over its time.
        let isRoomOver = top > 0 && isPlace(name) && (has(rows[name].line, #"\d"#) && isRoomLike(rows[name].line) || has(rows[name].line, notYetKnown))
        if top > 0, codes.count < 2 || codes[0] == 0 || isShort, [.other, .stranger, .place].contains(rows[name].part), !has(title(name), listWords + "|" + campusName), !has(rows[name].line, columnName), isTimeLast || isUnderEach, isRoomOver || roomsUnder(.course) <= roomsUnder(.time) { first = .course }
    } else if isHeading(top) || isProgramme(top) || rows[...top].suffix(2).contains(where: { has($0.line, unarranged) }), rows[last].part == .course, !has(rows[last].line, timelessWords),
              areTimesFirst(under: top) {
        // "BSIT 201 class schedule", or "Online, no set time: PSYC 1101", over times that have their classes under them
        rows[top].part = .note
        top = rows.firstIndex { $0.part == .time } ?? top
        first = .time
    }
    /// "Online" stands under this class, before the next.
    func isOnline(_ i: Int) -> Bool { rows[(i + 1)...].prefix { $0.part != .course && $0.part != .time }.contains { has($0.line, timelessWords) } }
    /// "TECH 210" alone under a time that has no room is that room, and not a class without a time.
    func isItsRoom(_ i: Int) -> Bool {
        guard first == .course, let time = rows[..<i].last(where: { $0.part != .kind }), time.part == .time, time.course == nil, let own = rows[i].course,
              rows[i].bare || !has((rows[i].line as NSString).replacingCharacters(in: own.range, with: ""), #"\w"#) else { return false }
        return rows[(i + 1)...].first { $0.part == .course || $0.part == .time }?.part != .time
    }
    if !rooms.isEmpty, !areRooms(rows.indices[top...].filter { rows[$0].part == .time || rows[$0].part == .course && !isItsRoom($0) }.map { (rows[$0].line, rows[$0].course, rows[$0].part == .time, isOnline($0)) }, known: subject) { return text }
    // "Engineering Economy (ISYE 3025)" over the first time is a class this can't read, so the times are not over their classes, unless the list ends with one.
    if first == .time, rows[last].part != .course || has(rows[last].line, timelessWords), rows[..<top].contains(where: {
        !$0.isTerm && ($0.part == .stranger || has($0.line, #"\b(?!(?:FALL|WINTER|SPRING|SUMMER|AUTUMN|TERM|YEAR|WEEK|CRN|AY|SY|FA|SP|SU|WI)\b)[A-Z]{2,8}[ -]?\d{3,4}[A-Z]?\b(?! ?[-/] ?20\d\d)"#))
    }) { return text }
    if let columns = tornColumns(rows.map { ($0.line, $0.part == .course, $0.part == .time, $0.bare, $0.days, $0.part == .place) }) { return columns.isEmpty ? text : columns.joined(separator: "\n") }

    // "9:00 AM", "MATH 1300", "9:50 AM": the end of a class under it.
    if first == .time {
        let marks = rows.indices[top...].filter { rows[$0].part == .time || rows[$0].part == .course && !rows[$0].bare }
        if marks.count % 3 == 0, marks.enumerated().allSatisfy({ (rows[$1].part == .course) == ($0 % 3 == 1) && (rows[$1].part == .course || isClock(rows[$1])) }) {
            for at in stride(from: 0, to: marks.count, by: 3) { rows.insert(rows.remove(at: marks[at + 2]), at: marks[at] + 1) }
        }
    }
    let clocks = rows[top...].filter(isClock).map { minutes($0.time!.start) }, steps = Set(zip(clocks, clocks.dropFirst()).map { $1 - $0 }.filter { $0 > 0 })
    /// The hours of a grid are all as long.
    let isGrid = first == .time && clocks.count > 3 && steps.count == 1
    /// Each class has its start and its end over it.
    let inPairs = first == .time && !isGrid && rows.indices[top...].allSatisfy { i in
        rows[i].part != .time || isClock(rows[i]) && ((i > 0 && rows[i - 1].part == .time) != (i + 1 < rows.count && rows[i + 1].part == .time))
    }

    var out: [String] = [], found = false
    var head: Row?, before: [Row] = [], meeting: [Row] = []
    var met = false         // the head has had a meeting
    var carried: String?    // the days over this class are its days, and this is what their line calls it ("Lab: Monday")
    var kindUnder = false   // "Lecture" stands under its time, not over it
    // "Lectures" over the first class is over every class until "Labs".
    let kindsOver = top > 0 && rows[top - 1].part == .kind && meetingKind(in: rows[top - 1].line) != nil
    var kindOver = ""
    // "8:00 AM - 8:50 AM", then "Monday, Wednesday, Friday", down to the last class. The one date over such a list says when the page was made.
    var whens = rows.indices.filter { rows[$0].part == .days || rows[$0].part == .time }
    func isDay(_ i: Int) -> Bool { explicitDate(in: rows[i].line, from: start) != nil }
    if first == .course, whens.count > 2, whens.count % 2 == 1, whens[0] < top, isDay(whens[0]), !whens.dropFirst().contains(where: isDay),
       whens.indices.allSatisfy({ (rows[whens[$0]].part == .time) == ($0 % 2 == 1) }) { rows[whens.removeFirst()].part = .note }
    func hasDate(_ row: Row) -> Bool { row.part == .days && explicitDate(in: row.line, from: start) != nil }
    // Under "Monday" an "F" is the section of a class, but not under "Monday, September 14, 2026" where another line has "MWF".
    let areLetters = !rows.contains { $0.part == .days && has($0.line, #"(?i)day\b"#) && !(hasDate($0) && rows.contains { $0.part == .days && $0.days > 1 }) }
    /// Each day of the list has its date, on its line or beside it.
    let isByDate = rows.indices.allSatisfy { i in rows[i].part != .days || rows[max(0, i - 1)...min(i + 1, rows.count - 1)].contains(where: hasDate) }
    /// Where each day of these lines comes in its week, or nothing if one is for several days.
    func order(_ rows: [Row]) -> [Int] {
        let days = rows.map { weekdaySpans($0.line).flatMap(\.days) }
        guard days.allSatisfy({ $0.count == 1 }) else { return [] }
        return [5, 6].map { shift in days.map { ($0[0] + shift) % 7 } }.first { zip($0, $0.dropFirst()).allSatisfy(<) } ?? []
    }
    /// A heading for each day of one week, and some of them after a class. All five over a grid are over everything in it.
    let isWeek = !order(rows.filter { $0.part == .days && !hasDate($0) }).isEmpty && (rows.lastIndex { $0.part == .days } ?? 0) > (rows.firstIndex { $0.part == .time } ?? .max)
    let daysUnder = first == .course && whens.first.map { rows[$0].part } == .time && whens.last.map { rows[$0].part } == .days
    func end() {
        if let head, !meeting.isEmpty, carried != nil || ([head] + meeting).contains(where: { $0.days > 0 }) {
            // A number that begins a line is not the room number of a building that ends the line before it.
            // Behind "Calculus" alone, "SCI205" would be the class.
            let all = [head] + meeting, name = all.firstIndex { $0.part == .course && $0.course == nil } ?? all.count
            let own = all.enumerated().filter { $0 <= name || $1.time != nil || !has($1.line, #"^[A-Za-z]{1,12}\d{1,4}[A-Za-z]?$"#) }.map(\.element)
            let lines = own.map { $0.time == nil && $0.line.first?.isNumber == true ? "| \($0.line)" : $0.line }
            out.append(([carried ?? "", kindOver] + lines).joined(separator: "\t"))
            found = true
        }
        meeting = []
    }
    /// "SCI 205" or "Hall 1130", with no title and nobody who teaches there under it
    func isNumberedRoom(_ i: Int) -> Bool {
        guard rows[i].bare || rows[i].part == .place && !isTeacher(rows[i]) && has(rows[i].line, #"\d"#) && !has(rows[i].line, isOfClass) else { return false }
        return i + 1 == rows.count || rows[i].last || rows[i + 1].part != .other && !isTeacher(rows[i + 1])
    }
    func isSomeone(_ row: Row) -> Bool { row.part == .other || isTeacher(row) || has(row.line, notYetKnown) }
    /// The room of a time or the next class stands right under it, or under who teaches it.
    func isRoomed(under time: Int) -> Bool {
        guard time + 1 < rows.count, !rows[time].last else { return true }
        if isNumberedRoom(time + 1) || rows[time + 1].part == .course && !rows[time + 1].bare { return true }
        if time + 2 == rows.count || rows[time + 1].last { return isSomeone(rows[time + 1]) }
        return isSomeone(rows[time + 1]) && (rows[time + 2].part == .course || isNumberedRoom(time + 2))
    }
    func building(_ i: Int) -> String { String((rows[i].course?.code ?? "").prefix { $0.isLetter }) }
    func style(_ i: Int) -> String { sign(i) + (has(rows[i].line, "^[A-Z][a-z]") ? "a" : "A") }
    var roomsUnderNames: Set<Int> = []
    // "MWF 9:00", "Jane Smith", "SCI 205": who teaches stands between a time and its room, and is no class.
    if first == .course, case let times = rows.indices.filter({ rows[$0].part == .time }), times.count > 1, times.allSatisfy(isRoomed) {
        /// Such rooms with the next class, an empty line or nothing under them can be no classes.
        let sure = times.map { $0 + 2 }.filter { i in
            i < rows.count && isSomeone(rows[i - 1]) && isNumberedRoom(i)
                && (rows[i].last || [nil, .course].contains(rows[(i + 1)...].first { !has($0.line, isOfClass + #"|^\d+$"#) }?.part))
        }
        // Another one is a room too where it has a name, or a building or a way of writing that those have, or the classes have a title.
        let areTitled = rows[top].part == .course && (rows[top].course?.range.length != (rows[top].line as NSString).length || top + 1 < rows.count && rows[top + 1].part == .other)
        let buildings = Set(sure.map(building)), styles = Set(sure.map(style)).subtracting([style(top)]), names = Set(sure.map { rows[$0 - 1].line })
        for i in times where i + 2 < rows.count && isSomeone(rows[i + 1]) && !sure.isEmpty
            && (rows[i + 2].part == .place && !has(rows[i + 1].line, notYetKnown) || areTitled && isNumberedRoom(i + 2) || isNumberedRoom(i + 2) && names.contains(rows[i + 1].line) && styles.isEmpty && !has(rows[i + 1].line, #"(?i)^\W*(?:staff|tb[ad])\W*$"#) || buildings.contains(building(i + 2)) || styles.contains(style(i + 2))) {
            rows[i + 1].part = .note
            roomsUnderNames.insert(i + 2)
        }
    }
    func isUnderTime(_ i: Int) -> Bool { rows[..<i].last { ![.kind, .note].contains($0.part) && !(daysUnder && $0.part == .days) }?.part == .time }
    func isOver(_ i: Int, _ parts: [Part]) -> Bool {
        guard !rows[i].last, let next = rows[(i + 1)...].firstIndex(where: { !isTeacher($0) && $0.part != .note }), parts.contains(rows[next].part) else { return false }
        // The dates, the campus or "LEC 101" under "SCI 205" are those of the time over it, unless another time follows. Under "GEO 102" they are its own, where
        // the first class has such a line under its code.
        if rows[next].part == .dates || (rows[next].part == .kind || has(rows[next].line, isOfClass)) && !isUnderFirst(rows[next]), [nil, .course].contains(rows[(next + 1)...].first { ![.dates, .note, .other].contains($0.part) && !isTeacher($0) }?.part) { return false }
        // "Tuesday" over the next class is not the day of this one.
        return rows[next].part != .days || rows[(next + 1)...].first { ![.days, .kind, .note].contains($0.part) }?.part != .course
    }
    func ownsNext(_ i: Int) -> Bool { isOver(i, [.time, .days, .kind, .place, .dates]) }
    /// "Section 001", "A", and "LEC 001" where a class has it right under its code
    func isNumberedSection(_ row: Row) -> Bool {
        row.part == .other ? has(row.line, "^[A-Z]$") : row.part == .kind && has(row.line, #"(?i)^\W*(?:section|sect?|group\#(areLectures ? "|lec(?:ture)?" : ""))\W*\d+\W*$"#)
    }
    let areLectures = rows.indices.dropLast().contains { ($0 == top || rows[$0].part == .course && !rows[$0].bare) && has(rows[$0 + 1].line, #"(?i)^\W*lec(?:ture)?\W*\d+\W*$"#) }
    /// The first class is its code alone, and has a number like "Section 001" right under it or none before its time.
    let areSectioned = rows[top].course?.range.length == (rows[top].line as NSString).length
        && !rows[(top + 1)...].prefix { ![.time, .days].contains($0.part) }.dropFirst().contains { $0.part == .kind && has($0.line, #"\d"#) }
    /// "ABX 110" over "Science 205" is a class, and so is "KIN 216" over "Section 001". A room has its time right under it, or what kind of class it is and
    /// then its time.
    func ownsTime(_ i: Int) -> Bool {
        guard isOver(i, [.time, .days, .kind, .dates]), !(rows[i].bare && under(i).map(isNumberedSection) == true) else { return false }
        return rows[(i + 1)...].first { ![.kind, .dates, .note, .other].contains($0.part) && !isTeacher($0) }.map { [.time, .days].contains($0.part) } == true
    }
    /// The class right over a line, if only its title, its kind or who teaches it stands between them.
    func classOver(_ i: Int) -> Int? {
        guard i > 0, !rows[i - 1].last, let above = rows[..<i].lastIndex(where: { ![.other, .kind, .dates, .note].contains($0.part) && !isTeacher($0) }) else { return nil }
        return rows[above].part == .stranger || rows[above].part == .course && (!rows[above].bare || above == top) ? above : nil
    }
    /// "SCI 205" between a class and its first time.
    func isOverFirst(_ i: Int) -> Bool {
        isPlace(i) && ownsTime(i) && (rows[i].bare || has(rows[i].line, #"\d{3}"#) || has(rows[i].line, whereWords)) && !has(rows[i].line, isOfClass) && classOver(i) != nil
    }
    let isFirstRoomed = rows.indices[(rows.firstIndex { $0.part == .course } ?? top)...].prefix { rows[$0].part != .time }.contains(where: isOverFirst)
    /// Times in this list have their rooms over them: none has one under it that can only be its own. "TBA" there can be who teaches it, where the first class
    /// has its room over its time.
    let roomsOver = first == .course && rows.indices.contains(where: isOverFirst) && !rows.indices.contains { i in
        isUnderTime(i) && isPlace(i) && !(isFirstRoomed && has(rows[i].line, notYetKnown)) && (rows[i].last || i + 1 == rows.count || rows[i + 1].part == .course && !rows[i + 1].bare)
    }
    /// Or under them.
    let roomsUnder = !roomsOver && rows.indices.contains { isUnderTime($0) && (rows[$0].bare ? !ownsNext($0) : isPlace($0) && isRoomLike(rows[$0].line)) }
    let areRightUnder = rows.indices.contains { !roomsUnderNames.contains($0) && isUnderTime($0) && (rows[$0].bare ? !ownsNext($0) : isPlace($0) && isRoomLike(rows[$0].line)) }
    if first == .course, !roomsOver {
        // "Physics 101" and "Library shift" over a time are what is on then, unless rooms stand under the times here, and this is the first there.
        func isNamed(_ line: String) -> Bool {
            !isAddress(line) && (has(line, otherWords) || has(has(line, whereWords) ? replace(whereWords, in: replace(meetingWords, in: line)) : line, "[A-Za-z]{3}"))
        }
        func isWords(_ i: Int) -> Bool { rows[i].part == .place && !isTeacher(rows[i]) }
        let roomed = rows.indices.contains { i in
            isPlace(i) && i > 0 && rows[i - 1].part == .time && (i + 1 == rows.count || rows[i].last || rows[i + 1].part == .course && !(rows[i].bare && rows[i + 1].bare))
        }
        func hasNumber(_ i: Int) -> Bool { has(rows[i].line, #"\d"#) }
        // "Main Campus" and then "Natural Sciences 205", also where another class is next or none
        let isCampusOver = rows.indices.dropFirst(2).contains { i in
            isPlace(i) && hasNumber(i) && isPlace(i - 1) && !hasNumber(i - 1) && rows[i - 2].part == .time && (i + 1 == rows.count || rows[i].last || rows[i + 1].part == .course)
        }
        for i in rows.indices.dropLast().dropFirst() where isWords(i) && rows[i + 1].part == .time && !has(rows[i].line, isOfClass) {
            // After "Online" comes no room, and "Library shift" is none.
            let isInCampus = isCampusOver && !hasNumber(i - 1) && !has(rows[i - 1].line, timelessWords) && (isAddress(rows[i].line) || rows[i].course != nil && has(rows[i - 1].line, campusName))
            let isSecond = (isPlace(i - 1) || !hasNumber(i) && rows[..<i].last { !isTeacher($0) && $0.part != .note }.map { $0.bare || $0.part == .place } == true) && !isInCampus
                && rows.indices[..<i].last { !isPlace($0) && !isTeacher(rows[$0]) && rows[$0].part != .note }.map { rows[$0].part } == .time
            // "Quality Management 301" can be a room, but not where the time above has one.
            guard isNamed(rows[i].line) || isSecond && has(rows[i].line, #"[A-Za-z]{4}.* \d{3,4}[A-Z]?$"#) && !has(rows[i].line, whereWords) else { continue }
            if rows[i - 1].last || isSecond || rows[i - 1].part == .time && !roomed { rows[i].part = .stranger }
        }
    }
    /// An empty line stands between the times and their rooms.
    let roomsApart = rows.indices.contains { isUnderTime($0) && rows[$0 - 1].last && isPlace($0) && !rows[$0].bare }
    /// What stands between the last time of a class and the next class: a room this doesn't know ("LT1"), its weeks, who teaches it. The same under another
    /// time, or the like with a number, is no class either.
    func shape(_ line: String) -> String { has(line, subjectNames) || subjects.contains(line.prefix { $0.isLetter }.uppercased()) ? line : replace(#"\d+"#, in: line, with: "#") }
    var fields: Set<String> = [], isUnderLast = true
    for row in rows.reversed() {
        if row.part == .course { isUnderLast = true } else if [.time, .days, .kind].contains(row.part) { isUnderLast = false } else if isUnderLast, !has(row.line, codeInBrackets) { fields.insert(shape(row.line)) }
    }
    let loneRoom = "^[A-Za-z]{2,12}[ -]?#[A-Z]?$", areRoomsLone = fields.contains { has($0, loneRoom) }
    func isField(_ i: Int) -> Bool { met && (fields.contains(shape(rows[i].line)) || areRoomsLone && rows[i - 1].part == .time && has(shape(rows[i].line), loneRoom)) }
    /// Who teaches stands under a time, so the name under "SCI 205" can't be that of a class.
    let isTaughtUnderTime = rows.indices.contains { i in
        guard isTeacher(rows[i]), let above = rows[..<i].lastIndex(where: { ![.place, .kind, .other, .note, .dates].contains($0.part) }) else { return false }
        return rows[above].part == .time || rows[above].part == .days && above > 0 && rows[above - 1].part == .time
    }
    func under(_ i: Int) -> Row? { rows[i].last ? nil : rows[(i + 1)...].first { $0.part != .note } }
    func lines(under i: Int) -> ArraySlice<Row> { rows[(i + 1)...].prefix { ![.time, .days, .course, .stranger].contains($0.part) } }
    /// What a line says of the class over it: its campus, its number, its credits, its section or its term
    func classLine(_ row: Row) -> Int? {
        guard has(row.line, isOfClass + #"|^\d{3}$"#) else { return nil }
        return [campusName, #"(?i)\bcrn\b|^\W*\d{5,6}\W*$"#, #"(?i)\b(?:credits?|cr|units?|hours?|hrs?|ects|weeks?)\b|^\W*\d{1,2}(?:\.\d+)?\W*$"#, #"^\d{3}$"#].firstIndex { has(row.line, $0) } ?? 4
    }
    func isUnderFirst(_ row: Row) -> Bool {
        let own = lines(under: rows.firstIndex { $0.part == .course } ?? top)
        return row.part == .kind ? own.contains { $0.part == .kind } : own.contains { classLine($0) == classLine(row) }
    }
    /// "BIO 110" over "General Biology", "Staff" or "Section 001", but not "SCI 205" over "Work"
    func hasTitle(_ i: Int) -> Bool {
        guard let next = under(i) else { return false }
        return isTeacher(next) && !isTaughtUnderTime || isNumberedSection(next) && areSectioned || next.part == .other && !has(next.line, #"(?i)^\W*(?:work|(?:\w+ )?(?:shift|job)|lunch|dinner|breakfast|commute|sleep|gym|church|dentist|doctor|(?:[\w'-]+ )*club|(?:soccer|football|basketball|volleyball|baseball|softball|hockey|tennis|rugby|track|swim(?:ming)?|band|choir|dance|team) practice)\W*$"#)
    }
    func isTitled(_ i: Int) -> Bool { rows[i].bare && hasTitle(i) }
    let taught = rows.indices.filter { isTitled($0) && isUnderTime($0) }
    /// Someone teaches in two rooms, and the last of all is one. "Enrolled" under the first class is under every class.
    let isTaughtTwice = taught.last.map { i in !isOnline(i) && !rows[i...].contains { $0.part == .time } } == true
        && !taught.contains { rows[$0 + 1].line == rows[top + 1].line }
        && Set(taught.map { rows[$0 + 1].line }).count < Set(taught.map { rows[$0].line }).count
    /// "SCI 220" under a time and over the next class, or at the end, can only be a room. Then "SCI 205" is one, and so is "Boyd 210" beside "Olin 1150" where
    /// the classes are "MATH151" and "CHEM151".
    let sureRooms = rows.indices.filter { rows[$0].bare && isUnderTime($0) && ($0 + 1 == rows.count || rows[$0 + 1].part == .course && !rows[$0 + 1].bare) }
    let buildings = Set(sureRooms.map(building)), firstCode = rows.firstIndex { $0.part == .course }
    let roomStyles = Set(sureRooms.map(style)).subtracting(rows.indices.filter { rows[$0].part == .course && (!rows[$0].bare || $0 == firstCode) }.map(style))
    func isLikeRooms(_ i: Int) -> Bool { buildings.contains(building(i)) || roomStyles.contains(style(i)) }
    /// "SCI 205", "Jane Smith", "Choir", "TR 11:00": the room of the time above, and what is on next. Another time has "SCI 220" and "Wei Chen" under it, and the
    /// classes have a title only.
    func isOverActivity(_ i: Int) -> Bool {
        func lines(_ i: Int) -> Int { rows[(i + 1)...].prefix { $0.part == .other || isTeacher($0) }.count }
        return isUnderTime(i) && !rows[i - 1].last && lines(i) > max(1, lines(top)) && [.time, .days].contains(rows[(i + 1)...].first { $0.part != .other && !isTeacher($0) }?.part)
            && rows.indices.contains { other in
                other != i && (taught.contains(other) || isUnderTime(other) && rows[other].part == .place && !isTeacher(rows[other]) && has(rows[other].line, #"\d"#) && !has(rows[other].line, isOfClass))
                    && lines(other) == lines(i) - 1 && [nil, .course].contains(after(other))
            }
    }
    /// "SCI 205" over "Jane Smith" is a room and who teaches there, also in another room. Then the next class comes after one of them, right under a time.
    /// The last class of a list can also have no time, unless it would be the only one of its kind, and an online one has none anywhere.
    func after(_ i: Int) -> Part? { rows[(i + 1)...].first { [.course, .time, .days, .stranger].contains($0.part) }?.part }
    let areTaught = isTaughtTwice || taught.contains { i in
        guard !isOnline(i), building(i) != building(top) else { return false }   // "NUR 220" over "Pharmacology" is a class where the first one is "NUR 210"
        let next = after(i)
        return next == .course || next == .stranger || next == nil && taught.count == 1
    }
    /// An empty line stands over this code, and none over another one with a title or a name under it: here the next class begins.
    func isApart(_ i: Int) -> Bool { rows[i - 1].last && taught.contains { $0 != i && !rows[$0 - 1].last } }
    /// The kinds of such lines under a code, over what comes next: "Main Campus", "CRN 14620", "3 credits", "Fall 2026"
    func classLines(_ i: Int) -> Set<Int> { Set(lines(under: i).compactMap(classLine)) }
    /// "Jane Doe", "T. Smith" and "Garcia, Maria", but "Cell Biology" as well
    func isLikePerson(_ row: Row) -> Bool { has(row.line, #"^(?:[A-Z][\w'’-]*\.? ){1,2}[A-Z][\w'’-]+$|^[A-Z][\w'’-]+, [A-Z]"#) }
    func titleUnder(_ i: Int) -> Row? { lines(under: i).first { $0.part == .other && $0.course == nil && !isNumberedSection($0) } }
    func titleOver(_ i: Int) -> Row? { i > 0 && rows[i - 1].part == .other && !rows[i - 1].last ? rows[i - 1] : nil }
    /// What stands beside a code, each with a number of its own: such lines, its section, its title under it, over it or on its line, and an empty line over it
    func beside(_ i: Int) -> Set<Int> {
        let start = titleOver(i) == nil ? i : i - 1, words = replace(meetingWords, in: scrub(replace(code, in: rows[i].line)))
        let others = [lines(under: i).contains { $0.part == .kind && has($0.line, #"\d"#) || has($0.line, #"^(?:\d{3}|[A-Z])$"#) }, titleUnder(i) != nil, titleOver(i) != nil, has(words, "[A-Za-z]{3}"),
                      i == firstCode || start == 0 || rows[start - 1].last]
        return classLines(i).union(others.indices.filter { others[$0] }.map { $0 + 5 })
    }
    /// The classes this is sure of: the first, those of a subject this knows, and those with a line like "CRN 14620" where the first has one
    let known = rows.indices.filter { i in
        guard rows[i].part == .course, rows[i].bare, let firstCode, i != firstCode else { return rows[i].part == .course }
        return !rows[firstCode].bare && !classLines(i).intersection(classLines(firstCode)).subtracting([3]).isEmpty
    }
    /// What each of them has. Where only names stand under them, or over them, that can be who teaches, and one class can have nobody there.
    let common = known.count < 2 ? [] : known.map(beside).reduce(Set(0...9)) { $0.intersection($1) }
        .subtracting(known.compactMap(titleUnder).allSatisfy(isLikePerson) ? [6] : []).subtracting(known.compactMap(titleOver).allSatisfy(isLikePerson) ? [7] : [])
    /// "SCI 205" without its title or its campus is a room, also over the number of the next section.
    func isWithout(_ i: Int) -> Bool {
        let own = beside(i)
        return !common.isSubset(of: own) && common.intersection(own).isSubset(of: titleOver(i).map(isLikePerson) == true ? [1, 3, 5, 7] : [1, 3, 5])
    }
    /// A room stands under a time and over the next class, or at the end.
    let haveRooms = rows.indices.contains { isUnderTime($0) && isNumberedRoom($0) && ($0 + 1 == rows.count || rows[$0 + 1].part == .course && !rows[$0 + 1].bare) }
    /// What is under the second of two codes is under the first as well: its section, its title or who teaches it. "Section 001" alone under "MATH 151" says
    /// nothing about "SCI 205" over "Jane Smith", nor does "Staff" about "SCI 205" over "Robotics Club".
    func areAlike(_ a: Int, _ b: Int) -> Bool {
        func kind(_ row: Row) -> Int? { isNumberedSection(row) ? 0 : isTeacher(row) || has(row.line, #"^[A-Z][\w'’-]+, [A-Z][\w.'’-]*$"#) ? 1 : row.part == .other ? 2 : nil }
        guard let own = under(b), let first = kind(own), case let kinds = Set(lines(under: a).compactMap(kind)) else { return false }
        // "Jane Smith" and "Prof. Chen" are the same, but not where "Choir" stands under the second one, or can.
        return kinds.contains(first) || first == 2 && kinds.contains(1) && !haveRooms && !has(own.line, otherWords)
            || first == 1 && kinds.contains(2) && !lines(under: b).contains { kind($0) == 2 || has($0.line, otherWords) }
    }
    /// A bare code under a time is its room, unless what follows is its own. It is a room all the same where other times have theirs
    /// there, under a class with a title, and where the next time has the same.
    func isRoom(_ i: Int) -> Bool {
        guard rows[i].bare else { return false }
        if roomsOver, ownsTime(i), let above = classOver(i), rows[above].part == .stranger { return true }
        guard let head else { return false }
        // "Tue 14:00", "SCI 205", "PHYS 110"
        if first == .time { return !met && !rows[i].last && !rows[(i + 1)...].prefix(1).contains(where: isNumberedSection) && rows[(i + 1)...].first { $0.part != .kind && !isTeacher($0) }.map { $0.part == .course && !$0.bare } == true }
        if roomsOver { return ownsTime(i) && (met || !rows[i - 1].last && !before.contains { $0.part == .place && !isTeacher($0) }) }
        guard met else { return false }
        // "Main Campus" under the time is its place, and over the time of the class.
        let isOnCampus = rows[..<i].last { $0.part != .other && !isTeacher($0) }.map { has($0.line, campusName) } == true
        // "TBA" over the time is who teaches, and under it the room.
        let isUnknown = !rows[(rows[..<i].lastIndex { $0.part == .time } ?? 0)..<i].contains { has($0.line, notYetKnown) }
        let isRoomed = meeting.last { !isTeacher($0) && !has($0.line, isOfClass + #"|^\d{3}$"#) && !(isUnknown && has($0.line, notYetKnown)) }.map { $0.bare || $0.part == .place } == true
        if !isOnCampus, !meeting.contains(where: { $0.time != nil ? $0.course != nil : ($0.bare || $0.part == .place) && !isTeacher($0) && !has($0.line, isOfClass + #"|^\d{3}$|"# + notYetKnown) }),
           isWithout(i) { return true }
        // "NUR 220" over "CRN: 14733" is a class like the first one, which has such a line too.
        if !classLines(i).isDisjoint(with: classLines(top)) { return false }
        let isAfterGap = !roomsApart && (rows[i - 1].last || i > 1 && [.kind, .note].contains(rows[i - 1].part) && rows[i - 2].last)
        let isNoClass = isUnderTime(i) && !isApart(i) && (areTaught || isLikeRooms(i))
        if isTitled(i), lines(under: i).contains(where: isNumberedSection), isAfterGap || !isNoClass && under(i)?.part == .other && lines(under: firstCode ?? top).contains(where: isNumberedSection) { return false }
        // "SCI 205", "Jane Smith" and an empty line: the room of the time above, and who teaches there.
        if isUnderTime(i), !rows[i - 1].last, !isOnline(i), let end = rows[i...].firstIndex(where: \.last), end + 1 < rows.count,
           !rows[i...(end + 1)].contains(where: { [.time, .days].contains($0.part) }) { return true }
        // Its title stands under it, as under the class above. That can be "General Chemistry 1", but not "3 credits", where the rooms are under the times. The
        // same two lines under another time are a room and who teaches there, unless a time follows both: "KIN 216", "Group Fitness", "2:00 PM" on two days.
        if isTitled(i), !isNoClass, !isOverActivity(i), let above = rows[..<i].lastIndex(where: { $0.line == head.line }),
           isRoomed && (hasTitle(above) || areAlike(firstCode ?? top, i)) || hasTitle(above) && areAlike(above, i) || !roomsOver && isOver(above, [.place]) && !has(rows[above + 1].line, isOfClass) && !has(rows[above + 1].line, #"(?i)^\W*\d[\d.]*\W*(?:credits?|cr|units?|hours?|hrs?|ects|points?|seats?)\b"#),
           !taught.contains(where: { $0 != i && isUnderTime(i) && rows[$0].line == rows[i].line && rows[$0 + 1].line == rows[i + 1].line
               && ![after($0), after(i)].allSatisfy { $0 == .time || $0 == .days } }) { return false }
        // The class above has its day over it, and so does this one. Two times on one day are two classes, where no time has a room under it.
        if carried != nil, rows[i - 1].part == .days || !roomsUnder && ownsTime(i) { return false }
        // After an empty line, or where the time above has its room.
        if isAfterGap || isOnCampus || isRoomed { return !ownsNext(i) && !(isRoomed && hasTimeNext(i)) }
        return !ownsNext(i) || roomsUnder && isUnderTime(i) && (areRightUnder || roomsUnderNames.contains(i)) || has(replace(meetingWords, in: scrub(replace(code, in: head.line))), "[A-Za-z]{3}")
            || rows.indices[(i + 1)...].first { rows[$0].part != .time && rows[$0].part != .days }.map { rows[$0].line == rows[i].line && (daysUnder || rows[$0 - 1].part != .days) } == true
    }
    for (i, row) in rows.enumerated() {
        switch isRoom(i) ? .place : row.part {
        case .time where row.days == 0 && i > 0 && rows[i - 1].part == .time && !(first == .course && endTime(in: row.line) != nil && endTime(in: rows[i - 1].line) != nil):
            // "10:00 AM", then "10:50 AM". Before its class it can also be the next hour of a grid.
            if first == .course { if !meeting.isEmpty { meeting.append(row) } }
            else if isGrid { head = row } else if inPairs { head?.line += "\t" + row.line } else { head = nil }
        case let part where part == first:
            end()
            // Days over a class are for every class under them. The five days over a grid are not. After a day comes an empty line when nothing is on.
            var over = before.filter { $0.part == .days }
            if over.count > 1, over.dropLast().allSatisfy(\.last) { over = Array(over.suffix(1)) }
            if over.count > 1, let at = over.lastIndex(where: hasDate) {
                // "Monday", then "14 Sept", or the other way round. "Mon, Sep 14" over "Tue, Sep 15" had nothing on, and one date over a week says when the page
                // was printed.
                let named = at + 2 == over.count ? weekdaySpans(over[at + 1].line).flatMap(\.days) : [], day = explicitDate(in: over[at].line, from: start).map { Calendar.current.component(.weekday, from: $0) }
                if at + 1 == over.count || isByDate && named.count == 1 && (named.first == day || rows.filter(hasDate).count > 1) { over = [over[at]] } else { over.removeFirst(at + 1) }
            }
            // Each day has its heading, and nothing is on at the ones before this.
            if over.count > 1, isWeek, !over.contains(where: hasDate), zip(order(over), order(over).dropFirst()).allSatisfy({ $1 - $0 == 1 }) { over = over.suffix(1) }
            if !over.isEmpty {
                carried = nil
                if over.count == 1, weekdaySpans(over[0].line, alone: false).count < 4 {
                    let line = over[0].line, letters = areLetters && weekdaySpans(line, alone: false).isEmpty && explicitDate(in: line, from: start) == nil ? weekdaySpans(line).flatMap(\.days) : []
                    carried = meetingKind(in: line) == nil ? "" : firstMatch(meetingWords, line)?[0] ?? ""
                    // "F" alone is a day here, and would be no heading for what reads these lines.
                    out.append(letters.isEmpty || letters.count > 3 ? replace(meetingWords, in: line).trimmingCharacters(in: CharacterSet(charactersIn: " \t:-–"))
                        : letters.compactMap { day in weekdayNames.first { $0.1 == day }?.0.capitalized }.joined(separator: ", "))
                }
            }
            if kindsOver, i > 0, rows[i - 1].part == .kind { kindOver = rows[i - 1].line } else if first == .time { kindOver = "" }
            head = row; before = []; met = false
            // Under it, where every time of this class has one.
            var open = false, each = true
            for row in rows[(i + 1)..<(rows.indices[(i + 1)...].first { rows[$0].part == .stranger || rows[$0].part == .course && (!rows[$0].bare || isOver($0, [.time, .days])) } ?? rows.count)] {
                if row.part == .time { open = true } else if row.part == .kind { each = each && open; open = false }
            }
            kindUnder = !kindsOver && (first == .time || each && !open)
        case .time, .course:
            // "World History", "MWF", "9:00 AM": the days of a class this can't read are not those of the next.
            if head == nil, row.part == .time, let days = rows[..<i].last, days.part == .days, rows[..<(i - 1)].last(where: { ![.kind, .note].contains($0.part) })?.part == .other { before = [] }
            if head == nil { break }
            // The room of the class under a time, unless it has days of its own.
            if first == .time, met, row.days == 0 { if row.bare { meeting.append(row) } else { end(); head = nil }; break }
            end()
            // The room comes last: "TECH 144 Lecture" reads like a class.
            meeting = before.filter { !$0.bare && $0.part != .place } + [row] + before.filter { $0.bare || $0.part == .place }; before = []; met = true
        case .days where daysUnder && meeting.last(where: { $0.part != .place && !$0.bare })?.part == .time && !meeting.contains { $0.days > 0 }: meeting.append(row)
        case .days:
            end()
            if i > 0, rows[i - 1].part == .other || rows[i - 1].part == .stranger { before = [] }
            // "F", "Work", "3:00 PM", "Library": the next day is not on Friday.
            if head == nil, rows[..<i].last(where: { [.days, .time].contains($0.part) })?.part == .time { before.removeAll { [.days, .place].contains($0.part) } }
            before.append(row)
        case .kind where kindUnder && !meeting.isEmpty: meeting.append(row)
        case .kind: end(); before.append(row)
        case .place where roomsOver && !isTeacher(row): end(); before.append(row)
        case .place, .dates: if meeting.isEmpty { before.append(row) } else { meeting.append(row) }
        case .other where first == .course && !met && meetingKind(in: row.line) == "skip" && !has(row.line, withLab): before.append(row)   // "Office Hours", and then their time
        // Its title, or who teaches it. After "Online" the next name with a time is another class, and so is one under a time.
        case .other where first == .course && (!met && !([head].compactMap { $0 } + before).contains { has(replace(#"(?i)\b(?:room|rm|location|where|building|instructor|professor)\W{1,3}tb[ad]\b"#, in: $0.line), timelessWords) }
            || rows[(i + 1)...].first { [.course, .time, .stranger].contains($0.part) }?.part != .time): break
        case .other where first == .time && (met || rows[(i + 1)...].first { $0.part != .other }?.part == .course): break
        case .note: break
        case .stranger where first == .course && isField(i), .other where first == .course && isField(i): break
        case .stranger, .other: end(); head = nil; before = before.filter { $0.part == .days }; met = false
        }
    }
    end()
    return found ? out.joined(separator: "\n") : text
}

/// "Monday Tuesday Wednesday" over "9:00 MATH101 PHY110 MATH101" with a line for each day, where an hour has a class on every one. Any other text stays as it is.
private func eachDay(_ text: String) -> String {
    var days: [String] = []
    return text.components(separatedBy: "\n").flatMap { line -> [String] in
        guard let time = clockSpan(in: line)?.range else {
            if weekdayHeading(line) != nil { days = weekdaySpans(line, alone: false).sorted { $0.range.location < $1.range.location }.map { (line as NSString).substring(with: $0.range) } }
            return [line]
        }
        let rest = blanked(line, [time]), codes = regex(#"\b[A-Z]{2,5} ?\d{2,4}[A-Z]?\d?\b"#)?.matches(in: rest, range: NSRange(rest.startIndex..., in: rest)).map(\.range) ?? []
        guard days.count > 2, codes.count == days.count, !has(blanked(rest, codes), "[A-Za-z0-9]") else { return [line] }
        return zip(days, codes).map { "\($0) \((line as NSString).substring(with: time)) \((rest as NSString).substring(with: $1))" }
    }.joined(separator: "\n")
}

/// How each line begins in a week that Lectern read off a picture.
private let storedLine = #"^(?:Mon|Tues|Wednes|Thurs|Fri|Satur|Sun)day \d\d:\d\d "#
private func isStoredWeek(_ text: String) -> Bool { text.split(separator: "\n").allSatisfy { has(String($0), storedLine) } }

/// "Monday 09:20 AM 10 - 01": Lectern writes the times of a picture with 24 hours, so AM and PM are subjects there. Any other text stays as it is.
private func ownTimes(_ text: String) -> String {
    guard has(text, "(?m)" + storedLine + #"[AP]M \d"#), isStoredWeek(text) else { return text }
    return replace("(?m)(" + storedLine + #")(?=[AP]M \d{1,3}[A-Z]?\b(?!:| ?- ?\d{1,2}(?::\d\d)? ?[AaPp]\.?[Mm]))"#, in: text, with: "$1, ")
}

/// The lines of a timetable as the rest reads them: one blank between two words, a class without the signs of a heading in Markdown ("## CS 1331 Intro"),
/// and the date over a day with its month first ("Monday 14 September 2026").
private func tidied(_ text: String, nicknames: [Nickname], classes: [String: String]) -> String {
    // "S M T W T F S" is every week. Banner marks its days only with a color. Google Calendar has "14" over "SEP, MON".
    let text = replace("(?m)^(\\d{1,2})\\n(\(monthNames)), ([A-Z]{3})$", in: replace(#"(?<![A-Za-z])S([\s|,]*)M\1T\1W\1T\1F\1S(?![A-Za-z])"#, in: text), with: "$3, $2 $1")
    return text.components(separatedBy: "\n").map { raw in
        var line = raw.contains("  ") ? replace(#"(?<=\S) {2,}(?=\S)"#, in: raw) : raw
        // "Mon 14 Sep 18:00" and "14-Sep-26". The 14 of "Room 14 Sep 18" is no day.
        line = replace("(?i)\\b(\\d{1,2})-(\(monthNames))-(?:20)?(\\d{2})\\b", in: line, with: "$2 $1, 20$3")
        line = replace("(?i)(?<![\\w:./-])(\\d{1,2})(?:st|nd|rd|th)?(?: of)? (\(monthNames))\\b\\.?,?(?! \\d{1,2}\\b(?![:.]\\d|-\\d| ?\(dayHalf)))", in: line, with: "$2 $1")
        guard clockSpan(in: line) == nil else { return line }
        if line.hasPrefix("#"), let name = firstMatch("^#{1,6} +(.*)", line)?[1], courseCode(in: name, classes: classes) != nil || classMeeting(title: titleWords(name), nicknames: nicknames) != nil { line = name }
        return line
    }.joined(separator: "\n")
}

/// "MATH101 MWF 9:00-9:50, T 14:00-14:50 SCI 205" as one line for each time with its days, and "Monday: MATH101 9:00-9:50, CS133 11:00-12:15" as one for
/// each class. Any other line stays as it is.
private func meetings(of line: String, classes: [String: String]) -> [String] {
    let ns = line as NSString
    func between(_ a: Int, _ b: Int) -> String { a < b ? ns.substring(with: NSRange(location: a, length: b - a)) : "" }
    func words(_ text: String) -> String { replace(#"\b(?i:and)\b"#, in: text) }
    // The start and the end of a class can stand in two cells.
    var times: [NSRange] = []
    for time in clockSpans(in: line).sorted(by: { $0.location < $1.location }) {
        if let last = times.last, !has(replace(#"\bto\b"#, in: between(NSMaxRange(last), time.location)), "[A-Za-z0-9]"), endTime(in: between(last.location, NSMaxRange(last))) == nil { times[times.count - 1].length = NSMaxRange(time) - last.location }
        else { times.append(time) }
    }
    guard times.count > 1 else { return [line] }
    func hour(_ time: NSRange) -> Int? { clockSpan(in: between(time.location, NSMaxRange(time))).map { minutes($0.start) } }
    var spans = weekdaySpans(line)
    // The T of "MWF 9:00-9:50, T 14:00-14:50" is a day beside its own time.
    for (i, time) in times.enumerated() {
        for (from, to) in [(i > 0 ? NSMaxRange(times[i - 1]) : 0, NSMaxRange(time)), (time.location, i + 1 < times.count ? times[i + 1].location : ns.length)] {
            for span in weekdaySpans(between(from, to)) {
                let range = NSRange(location: from + span.range.location, length: span.range.length)
                if !spans.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) { spans.append((range, span.days)) }
            }
        }
    }
    spans.sort { $0.range.location < $1.range.location }
    var starts: [Int] = [], ends: [Int] = [], days = ""
    // "9:00-9:50 MWF, 14:00-14:50 T" has the days after each time.
    let after = daysBeside(times[0], spans, in: line).first.map { $0.range.location > times[0].location } == true
    for (i, time) in times.enumerated() {
        let run = daysBeside(time, spans.filter { ($0.range.location > time.location) == after }, in: line).map(\.range)
        var start = min(time.location, run.map(\.location).min() ?? time.location)
        if i > 0 {
            // What kind of class the next one is stands before its days. A room is of the class before it, and any other word can change what the line says.
            let gap = between(ends[i - 1], start), kind = regex(kindBefore)?.firstMatch(in: gap, range: NSRange(location: 0, length: (gap as NSString).length))
            if let kind { start = ends[i - 1] + kind.range.location }
            let rest = words(between(ends[i - 1], start))
            // "Tuesday 11:00 MATH101 Discussion 11:00AM - 12:15PM" is one class.
            guard start >= ends[i - 1], run.isEmpty ? kind != nil && !has(between(start, time.location), "(?i)^lec") && hour(time) != hour(times[0]) || kind == nil && !has(rest, "[A-Za-z0-9]") : !has(rest, #"^\s*(?:-|to)\s*$"#),
                  !has(replace(roomWords + #"|\b(?i:online|room|hall|in|at)\b"#, in: rest), "[A-Za-z]{2}") || courseCode(in: rest, classes: classes) != nil else { starts = []; break }
        } else if run.isEmpty { break }
        starts.append(start); ends.append(max(NSMaxRange(time), run.map { NSMaxRange($0) }.max() ?? 0))
        if i == 0 { days = between(run.map(\.location).min() ?? 0, run.map { NSMaxRange($0) }.max() ?? 0) }
    }
    if starts.count == times.count {
        let name = between(0, starts[0]), last = between(ends[ends.count - 1], ns.length), isNamed = courseCode(in: name, classes: classes) != nil
        let pieces = starts.indices.map { between(starts[$0], $0 + 1 < starts.count ? starts[$0 + 1] : ns.length) }
        // "Mon 9:00 MATH101, Tue 10:00 PHY101"
        if !isNamed, pieces.allSatisfy({ courseCode(in: $0, classes: classes) != nil }) { return pieces }
        guard isNamed || !pieces.dropLast().contains(where: { courseCode(in: $0, classes: classes) != nil }) else { return [line] }
        return pieces.enumerated().map { i, piece in
            // "Mon 9:00-9:50, 11:00-11:50" is twice on Monday, and the room of "MWF 9:00-9:50, T 14:00-14:50 Hall 1130" is for both.
            let isSameDay = i > 0 && !has(piece, kindBefore) && weekdaySpans(piece).isEmpty
            return name + (isSameDay ? days + " " : "") + piece + (i + 1 < pieces.count && !has(words(between(ends[i], starts[i + 1])), #"[A-Za-z]{3}|\d"#) ? " " + last : "")
        }
    }
    let parts = replace(#"\s*[,;]\s*"#, in: line, with: "\n").components(separatedBy: "\n")
    guard parts.count > 1, parts.allSatisfy({ clockSpans(in: $0).count == 1 && courseCode(in: $0, classes: classes) != nil }) else { return [line] }
    let day = weekdaySpans(parts[0]).map { (parts[0] as NSString).substring(with: $0.range) }.joined(separator: ", ")
    return parts.map { weekdaySpans($0).isEmpty ? "\(day) \($0)" : $0 }
}

/// What kind of class the next time on a line is for: "MATH101 LEC MWF 9:00-9:50, TUT T 14:00-14:50".
private let kindBefore = #"(?i)\b(?:lectures?|lec|tutorials?|tut|laborator(?:y|ies)|labs?|practicals?|pra|seminars?|sem|discussions?|dis|recitations?|rec|workshops?|studios?|office hours?|(?:final |mid-?term )?exams?|finals?|mid-?terms?|tests?|quiz(?:zes)?|review)\b[\s\w.,#:(-]*$"#

/// The list of a phone's calendar, where a class has its start on one line and its end on the next ("9:00 AM MATH101", "9:50 AM Hall 1130"), with both on
/// the first. Any other text stays as it is.
private func startAndEnd(_ text: String, classes: [String: String]) -> String {
    var lines = text.components(separatedBy: "\n")
    let timed = lines.indices.filter { clockSpan(in: lines[$0]) != nil }
    guard timed.count > 1, timed.count % 2 == 0, timed.allSatisfy({ clockSpans(in: lines[$0]).count == 1 && endTime(in: lines[$0]) == nil && weekdaySpans(lines[$0]).isEmpty }) else { return text }
    let pairs = stride(from: 0, to: timed.count, by: 2).map { (timed[$0], timed[$0 + 1]) }
    for (a, b) in pairs {
        guard b == a + 1, let from = clockSpan(in: lines[a]), let to = clockSpan(in: lines[b]), (1...300).contains(minutes(to.start) - minutes(from.start)),
              let course = courseCode(in: lines[a], classes: classes) else { return text }
        // "9:50 AM SCI 205" is no class where the others are "MATH101" or "MATH 1300".
        if let other = courseCode(in: lines[b], classes: classes) {
            guard other.loose, !subjects.contains(String(other.code.prefix { $0.isLetter })), !course.loose || course.code.filter(\.isNumber).count != other.code.filter(\.isNumber).count else { return text }
        }
    }
    for (a, b) in pairs.reversed() {
        guard let from = clockSpan(in: lines[a])?.range, let to = clockSpan(in: lines[b])?.range else { continue }
        let end = (lines[b] as NSString).substring(with: to), start = (lines[a] as NSString).substring(with: from)
        lines[a] = (lines[a] as NSString).replacingCharacters(in: from, with: "\(start.trimmingCharacters(in: .whitespaces)) - \(end.trimmingCharacters(in: .whitespaces)) ") + " " + (lines[b] as NSString).replacingCharacters(in: to, with: " ")
        lines.remove(at: b)
    }
    return lines.joined(separator: "\n")
}

/// "Statistics", "MWF 1:00 PM - 2:15 PM", "SCI 306": where a word list has a class by its name, each time has a name over it or before it, and all that looks
/// like a code stands right behind a time and is of no subject, these are rooms, also those of classes that no list has. They get "Room:" before them.
private func withRoomsMarked(_ text: String, nicknames: [Nickname], classes: [String: String]) -> String {
    guard !nicknames.isEmpty else { return text }
    var lines = text.components(separatedBy: "\n"), rooms: [(line: Int, at: Int)] = [], isKnown = false
    var names: [String] = []    // since the last class
    var under: Int?             // how many lines are under a time that has no room yet
    var isBelow = false         // a room stands on a line of its own
    for (i, line) in lines.enumerated() where has(line, #"\w"#) {
        let code = courseCode(in: line, classes: classes).flatMap { isTerm(String($0.code.prefix { $0.isLetter }), String($0.code.drop { $0.isLetter })) ? nil : $0 }
        if let code, classes[code.code] != nil || subjects.contains(String(code.code.prefix { $0.isLetter })) { return text }
        let ns = line as NSString
        func words(_ part: String) -> Bool { has(replace(meetingWords, in: scrub(part)), "[A-Za-z]{3}") }
        if let time = clockSpan(in: line)?.range {
            let lead = ns.substring(to: time.location)
            if words(lead) { names = [lead] }
            guard !names.isEmpty, code == nil || code!.range.location >= NSMaxRange(time) else { return text }
            isKnown = isKnown || names.contains { classNamed($0, nicknames) != nil }
            if let code {
                guard courseCode(in: ns.substring(from: NSMaxRange(code.range)), classes: classes) == nil else { return text }
                rooms.append((i, code.range.location))
            }
            names = []; under = code == nil && !words(ns.substring(from: NSMaxRange(time))) ? 0 : nil
        } else if let code {
            // Right under the time, or under who teaches there
            guard under != nil, !words(ns.replacingCharacters(in: code.range, with: " ")) else { return text }
            rooms.append((i, code.range.location)); isBelow = true
            names = []; under = nil
        } else if words(line) {
            names.append(line)
            under = under == 0 && !isOnlyPlace(line) ? 1 : nil
        }
    }
    guard isKnown, !(isBelow && under == 0) else { return text }
    for room in rooms where !has((lines[room.line] as NSString).substring(to: room.at), #"(?i)\b(?:room|rm|location|where)\W*$"#) {
        lines[room.line] = (lines[room.line] as NSString).replacingCharacters(in: NSRange(location: room.at, length: 0), with: "Room: ")
    }
    return lines.joined(separator: "\n")
}

/// Lines of a timetable: a date or weekday heading, then "14:00 MATH101 lecture Hall 1130". A weekday with no date
/// ("Monday", "MWF") is every such day in the next 14 days, stopping on `lastDay` when one is set.
private func parseLoose(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String], until lastDay: Date? = nil) -> [ClassSlot] {
    // A line this long is a file of some other kind without line breaks, and to read it takes a minute.
    let text = text.components(separatedBy: "\n").filter { $0.utf16.count < 4000 }.joined(separator: "\n")
    var carriedDay: Date?
    var carriedDays: [Int]?
    var isUnderDay = false  // its day is over it, so a day behind its time is a name
    var rowDays: [Int]?     // of the row above in a table, whose day stands only in its first row
    var out: [ClassSlot] = []
    let listed = classList(eachDay(tidied(monthFirst(normalizeSchedule(ownTimes(text))), nicknames: nicknames, classes: classes)), nicknames: nicknames, classes: classes)
    let tidy = startAndEnd(withRoomsMarked(listed, nicknames: nicknames, classes: classes), classes: classes)
    let lines = oneLineEach(tidy, from: start, nicknames: nicknames, classes: classes).components(separatedBy: "\n").flatMap { meetings(of: colonTimes($0), classes: classes) }
    /// "Monday Tuesday Wednesday Thursday Friday" is over a grid where an hour stands alone, several classes beside one, or a class before its time. Over
    /// "9:00 SPAN101" it is for every class.
    lazy var isGrid: Bool = lines.contains { line in
        guard let time = clockSpan(in: line) else { return false }
        let rest = blanked(line, [time.range]), codes = regex(#"\b[A-Z]{2,5} ?\d{2,4}"#)?.matches(in: rest, range: NSRange(rest.startIndex..., in: rest)).map { (rest as NSString).substring(with: $0.range) } ?? []
        return !has(rest, "[A-Za-z0-9]") || codes.count > 2 || Set(codes).count < codes.count || has((line as NSString).substring(to: time.range.location), #"\d"#)
    }
    /// "Monday", "Monday, September 14" and "2026-09-14" have the classes of that day under them. "Classes start 8/24/2026" and "First day:
    /// Monday, August 24" do not.
    func isDay(_ line: String) -> Bool {
        clockSpan(in: line) == nil && !has(line, #"(?i)\b(?:first|last|begin\w*|start\w*|end\w*|until|till|through)\b"#) && (weekdayHeading(line) != nil || has(line, "(?i)" + writtenDate) && (!weekdaySpans(line).isEmpty || !has(replace("(?i)" + writtenDate, in: line), #"\w"#)))
    }
    func isClass(_ line: String) -> Bool { clockSpan(in: line) != nil && courseCode(in: line, classes: classes) != nil }
    /// Every class has letters for its days behind its time, and one of them several: "9:00 AM - 9:50 AM MWF Olin Hall 110". So the W in "1:00 PM - 3:50 PM W
    /// Science 210" is no initial.
    lazy var areDaysBehind: Bool = {
        let letters = lines.filter(isClass).map { line in
            clockSpan(in: line).flatMap { firstMatch(#"^ ?((?:Mo|Tu|We|Th|Fr|Sa|Su|TH|TU|FR|SA|SU|[MTWRF]| (?=[MTWRF]))+)(?![A-Za-z.])"#, (line as NSString).substring(from: NSMaxRange($0.range)))?[1] }.map(decodeGlued) ?? []
        }
        return !letters.contains(where: \.isEmpty) && letters.contains { $0.count > 1 }
    }()
    /// The list goes from day to day, or its classes have no day of their own. Where all of them have one beside their time, one "Wednesday, September 16" over
    /// them is today or when the mail was sent, and "Fri Tom Brown" is no name.
    lazy var isByDay: Bool = {
        let full = lines.filter { has($0, #"\S"#) }, days = full.filter(isDay), timed = full.filter(isClass)
        // "MW 110 Olin Hall" has days as well, and so has "1:00 PM - 2:15 PM - T - PHYS 110".
        var own = timed.map { line in
            let spans = weekdaySpans(line, alone: false, behind: areDaysBehind)
            func isBetweenDashes(_ range: NSRange) -> Bool {
                has((line as NSString).substring(to: range.location), #"(?:^| [-·•]) ?$"#) && has((line as NSString).substring(from: NSMaxRange(range)), #"^ [-·•] "#)
            }
            return (line, (spans.isEmpty ? weekdaySpans(line, course: courseCode(in: line, classes: classes)?.code).filter { $0.days.count > 1 || isBetweenDashes($0.range) } : spans)
                .sorted { $0.range.location < $1.range.location })
        }
        // The date of the page, "September 14, 2026", over classes that mostly have days, says nothing about the one of "F 12 Wheeler". With a weekday in it
        // it could be the day of all classes, and "Thu Nguyen" teach one: there most of them need several days.
        let isPrinted = days.allSatisfy { weekdaySpans($0).isEmpty }, isOne = Set(days).count == 1 && days.allSatisfy { has($0, #"\b20\d\d\b"#) }
        if isPrinted && own.filter({ $0.1.isEmpty }).count * 2 < own.count || isOne && own.filter({ $0.1.flatMap(\.days).count > 1 }).count * 2 > own.count {
            own.removeAll { $0.1.isEmpty }
        }
        if own.contains(where: \.1.isEmpty) || Set(zip(full, full.dropFirst()).filter { isDay($0) && isClass($1) }.map(\.0)).count > 1 { return true }
        return (Set(days).count > 1 || days.contains { !has($0, #"\b20\d\d\b"#) })
            && (timed.count < 2 || !own.allSatisfy { line, spans in clockSpan(in: line).map { !daysBeside($0.range, spans, in: line).isEmpty } == true })
    }()
    /// Every class has a day beside its time, and the first has none over it. Then "Friday, A." and "Sun" over the next are who teaches.
    lazy var haveDays: Bool = {
        guard let first = lines.firstIndex(where: isClass), !lines[..<first].contains(where: isDay) else { return false }
        return lines[first...].filter(isClass).allSatisfy { line in
            let spans = weekdaySpans(line, alone: false).sorted { $0.range.location < $1.range.location }
            return clockSpan(in: line).map { !daysBeside($0.range, spans, in: line).isEmpty } == true
        }
    }()
    lazy var isOneDay: Bool = Set(lines.filter(isDay)).count == 1
    /// The classes this is sure of have three digits. Then "Tuesday 12:00 ART 2100" in a stored week is the room at the foot of a tall block.
    lazy var fourIsRoom: Bool = {
        guard isStoredWeek(text) else { return false }
        let sure = lines.compactMap { meeting(in: colonTimes($0), nicknames: nicknames, classes: classes) }.filter(\.sure).map { $0.course.filter(\.isNumber).count }
        return !sure.isEmpty && !sure.contains(4)
    }()
    for raw in lines {
        let line = colonTimes(raw.trimmingCharacters(in: .whitespaces))
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(">") { continue }
        let time = startTime(in: line)
        let date = explicitDate(in: line, from: start), meet = meeting(in: line, nicknames: nicknames, classes: classes)
        // "MBA 2026 - Monday 14/09/2026" and "MODULE 10 - 14/09/2026" are a day, not a class.
        if time == nil, meet.map({ date != nil && !line.contains($0.course) && (!isCourseCode($0.course) || has($0.course, #"\d{4}$"#)) }) != false {
            if let date {
                carriedDay = date
                carriedDays = nil
                isUnderDay = isDay(line) && isByDay
            } else if let heading = weekdayHeading(line) {
                isUnderDay = isByDay
                carriedDays = has(line, #"^\W*(?:[A-Za-z]{2,9}\.?[ \t]+){3,}[A-Za-z]{2,9}\.?\W*$"#) && isGrid ? nil : heading
                carriedDay = nil
            }
            if date != nil || !line.contains("\t") { rowDays = nil }
            continue
        }
        guard let time, let meet else { continue }
        if !meet.sure, !subjects.contains(String(meet.course.prefix { $0.isLetter })), has(scrub(line), #"^\s*[A-Z]{2,5} \d{4}\s*$"#), fourIsRoom { continue }
        // Under "Monday" the F of "MATH 151 | F | 9:00-9:50" is a section. Under "Mon/Wed" the W is its day, and so is any under the one date of the page.
        let spans = daysOfTime(weekdaySpans(line, alone: !isUnderDay, underDay: isUnderDay, behind: areDaysBehind, course: meet.course), in: line).filter { span in
            !isUnderDay || haveDays || span.range.length > 1 || (carriedDays.map { over in span.days.allSatisfy(over.contains) } ?? isOneDay)
        }
        let days = spans.flatMap(\.days).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
        // "MW 110 Olin Hall" has its days there, and no room "MW 110".
        let room = date == nil && spans.contains { (line as NSString).substring(from: $0.range.location).hasPrefix(meet.room) } ? "" : meet.room
        // The day of a merged cell is for the rows under it, which begin with an empty one or with their time.
        if raw.contains("\t"), !days.isEmpty, spans.first?.range.location == 0 { rowDays = days }
        else if !(days.isEmpty && raw.contains("\t") && has(raw, #"^\s*[\t\d]"#)) { rowDays = nil }
        let when: [Date], weekly = !days.isEmpty ? days : rowDays ?? (carriedDay == nil ? carriedDays ?? [] : [])
        switch lineDates(line, from: start, days: spans) {
        case .terms(let terms) where !weekly.isEmpty:
            // "MWF 08/24/2026 - 12/11/2026": every week of the term.
            let last = terms.contains { $0.last == nil } ? nil : terms.compactMap(\.last).max()
            when = weekly.flatMap { occurrences(weekday: $0, time: time, from: start, until: [last, lastDay].compactMap { $0 }.min()) }.filter { day in
                terms.contains { ($0.first ?? .distantPast) <= day && day < ($0.last.flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) } ?? .distantFuture) }
            }
        case .terms(let terms) where terms.contains { $0.first != nil }:
            when = terms.prefix(1).compactMap { $0.first.flatMap { atTime($0, time) } }
        case .days(let days):
            when = days.compactMap { atTime($0, time) }
        default:
            when = weekly.isEmpty && carriedDay != nil ? [carriedDay.flatMap { atTime($0, time) }].compactMap { $0 }
                : weekly.flatMap { occurrences(weekday: $0, time: time, from: start, until: lastDay) }
        }
        for t in when {
            out.append(ClassSlot(start: t, course: meet.course, kind: meet.kind, room: room, className: meet.className,
                                 end: slotEnd(on: t, range: line, start: t)))
        }
    }
    return out
}

private func unfoldICS(_ text: String) -> String {
    var lines: [String] = []
    for raw in normalizeSchedule(text).split(separator: "\n", omittingEmptySubsequences: false) {
        let s = String(raw)
        if (s.hasPrefix(" ") || s.hasPrefix("\t")), let i = lines.indices.last {
            lines[i] += s.dropFirst()
        } else {
            lines.append(s)
        }
    }
    return lines.joined(separator: "\n")
}

private func icsUnescape(_ s: String) -> String {
    var out = ""
    var esc = false
    for ch in s {
        if esc {
            out.append(ch == "n" || ch == "N" ? "\n" : ch)
            esc = false
        } else if ch == "\\" {
            esc = true
        } else {
            out.append(ch)
        }
    }
    return out
}

private func splitICSProperty(_ line: String) -> (key: String, params: [String: String], value: String) {
    // Not the colon in TZID="(UTC+00:00) Dublin, Edinburgh, Lisbon, London".
    var quoted = false
    guard let colon = line.indices.first(where: { if line[$0] == "\"" { quoted.toggle() }; return line[$0] == ":" && !quoted }) ?? line.firstIndex(of: ":") else { return (line.uppercased(), [:], "") }
    let left = String(line[..<colon])
    let value = icsUnescape(String(line[line.index(after: colon)...]))
    let bits = left.split(separator: ";").map(String.init)
    var params: [String: String] = [:]
    for b in bits.dropFirst() {
        let kv = b.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 { params[kv[0].uppercased()] = kv[1] }
    }
    return ((bits.first ?? "").uppercased(), params, value)
}

private let icsCalendarsLock = NSLock()
private var icsCalendars: [TimeZone: Calendar] = [:]

private func icsCalendar(_ zone: TimeZone) -> Calendar {
    icsCalendarsLock.lock()
    defer { icsCalendarsLock.unlock() }
    if let kept = icsCalendars[zone] { return kept }
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = zone
    icsCalendars[zone] = cal
    return cal
}

/// "20260908T101000", or without the seconds. By hand, because a date formatter takes many times as long and a term has a thousand of these.
private func parseICSTime(_ value: String, tzid: String?) -> Date? {
    var v = value.trimmingCharacters(in: .whitespaces)
    if v.count <= 8 { return nil } // an all-day date
    let utc = v.hasSuffix("Z")
    if utc { v.removeLast() }
    let tz: TimeZone
    if utc { tz = TimeZone(secondsFromGMT: 0) ?? .current }
    else if let tzid, let t = TimeZone(identifier: tzid) { tz = t }
    else { tz = .current }
    let d = Array(v.utf8)
    guard d.count == 13 || d.count == 15, d[8] == UInt8(ascii: "T"), d.indices.allSatisfy({ $0 == 8 || (48...57).contains(d[$0]) }) else { return nil }
    func number(_ at: Range<Int>) -> Int { d[at].reduce(0) { $0 * 10 + Int($1) - 48 } }
    let month = number(4..<6), day = number(6..<8), hour = number(9..<11), minute = number(11..<13), second = d.count == 15 ? number(13..<15) : 0
    guard (1...12).contains(month), hour < 24, minute < 60, second < 61 else { return nil }
    let cal = icsCalendar(tz)
    guard let date = cal.date(from: DateComponents(year: number(0..<4), month: month, day: day, hour: hour, minute: minute, second: second)),
          cal.component(.day, from: date) == day else { return nil }
    return date
}

/// Mondays at 15:00 in Toronto are that also for a Mac in Tokyo, where it is Tuesday by then.
private func expandWeekly(start: Date, rule: String, zone: TimeZone?, from: Date, until lastDay: Date? = nil) -> [Date] {
    let cal = zone.map(icsCalendar) ?? .current
    let w = scheduleWindow(from: from, until: lastDay)
    var parts: [String: String] = [:]
    for bit in rule.uppercased().split(separator: ";") {
        let kv = bit.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 { parts[kv[0]] = kv[1] }
    }
    guard parts["FREQ"] == nil || parts["FREQ"] == "WEEKLY" else { return [start] }
    let interval = max(1, Int(parts["INTERVAL"] ?? "") ?? 1)
    let countCap = Int(parts["COUNT"] ?? "") ?? .max   // a course of a whole year has more than sixty
    let ruleUntil = parts["UNTIL"].flatMap { parseICSTime($0, tzid: nil) }
    let dayMap = ["MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7, "SU": 1]
    var by = (parts["BYDAY"] ?? "").split(separator: ",").compactMap { dayMap[String($0)] }
    if by.isEmpty { by = [cal.component(.weekday, from: start)] }
    let hour = cal.component(.hour, from: start)
    let minute = cal.component(.minute, from: start)
    let seriesStart = cal.startOfDay(for: start)
    var out: [Date] = []
    var seen = 0
    var day = seriesStart
    for daysSince in 0..<500 {
        if seen >= countCap { break }
        if by.contains(cal.component(.weekday, from: day)), (daysSince / 7) % interval == 0,
           let t = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day),
           t >= start.addingTimeInterval(-1) {
            if let ruleUntil, t > ruleUntil { break }
            seen += 1
            if t >= w.begin && t < w.end { out.append(t) }
        }
        guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
        day = next
        if day >= w.end && (ruleUntil.map { day > $0 } ?? true) { break }
    }
    return out
}

private func parseICS(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String], until lastDay: Date? = nil) -> [ClassSlot] {
    var out: [ClassSlot] = [], unsure: [Unsure] = []
    // A term has hundreds of lectures under a few titles, and reading a title takes many patterns.
    var read: [String: FoundMeeting?] = [:]
    func classOf(_ title: String, placed: Bool) -> FoundMeeting? {
        let key = placed ? "@ \(title)" : title
        if let known = read[key] { return known }
        let found = meeting(in: title, title: placed ? title : nil, nicknames: nicknames, classes: classes)
        read[key] = .some(found)
        return found
    }
    let events = vocabEvents()
    for part in unfoldICS(text).components(separatedBy: "BEGIN:VEVENT").dropFirst() {
        // The reminder of an event has a title of its own.
        let block = replace("(?s)BEGIN:VALARM.*?END:VALARM", in: part.components(separatedBy: "END:VEVENT").first ?? part)
        var summary = "", location = "", status = "", rrule = "", uid = ""
        var when: Date?, zone: TimeZone?
        var until: Date?
        var ex: [Date] = []
        for raw in block.split(separator: "\n") {
            let p = splitICSProperty(String(raw))
            switch p.key {
            case "SUMMARY": summary = p.value
            case "LOCATION": location = p.value.replacingOccurrences(of: "\\", with: "")
            case "STATUS": status = p.value.uppercased()
            case "DTSTART":
                when = parseICSTime(p.value, tzid: p.params["TZID"])
                zone = p.value.hasSuffix("Z") ? nil : p.params["TZID"].flatMap { TimeZone(identifier: $0) }
            case "DTEND": until = parseICSTime(p.value, tzid: p.params["TZID"])
            case "RRULE": rrule = p.value
            case "UID": uid = p.value
            case "EXDATE":
                for piece in p.value.split(separator: ",") {
                    if let d = parseICSTime(String(piece), tzid: p.params["TZID"]) { ex.append(d) }
                }
            default: break
            }
        }
        // A deadline in a Canvas feed ends when it starts.
        guard status != "CANCELLED", let when, !uid.hasPrefix("event-assignment") else { continue }
        let room = location.trimmingCharacters(in: .whitespaces)
        // ACORN titles are "CIV102H1 LEC0101": the course code and the section, not a vocab nickname.
        if until != when, let m = classOf(summary, placed: !room.isEmpty) {
            let before = out.count
            let dates = rrule.isEmpty ? [when] : expandWeekly(start: when, rule: rrule, zone: zone, from: start, until: lastDay)
            let length = until.map { $0.timeIntervalSince(when) }
            for d in dates where !ex.contains(where: { abs($0.timeIntervalSince(d)) < 90 }) {
                let end = length.flatMap { $0 > 0 ? d.addingTimeInterval($0) : nil }
                out.append(ClassSlot(start: d, course: m.course, kind: m.kind, room: room.isEmpty ? m.room : room, className: m.className, end: end))
            }
            if !m.sure { unsure.append((m.course, when, !rrule.isEmpty, before..<out.count)) }
        } else if let slot = eventSlot(start: when, title: summary, room: room, events: events) {
            let dates = rrule.isEmpty ? [when] : expandWeekly(start: when, rule: rrule, zone: zone, from: start, until: nil)
            let length = until.map { $0.timeIntervalSince(when) }
            for d in dates where !ex.contains(where: { abs($0.timeIntervalSince(d)) < 90 }) {
                let end = length.flatMap { $0 > 0 ? d.addingTimeInterval($0) : nil }
                out.append(ClassSlot(start: d, course: slot.course, kind: "event", room: room, className: slot.className, end: end))
            }
        }
    }
    return withoutStrangers(out, unsure)
}

/// A class read from a title that could be something else, when it is, whether it repeats, and which slots it gave.
private typealias Unsure = (course: String, start: Date, repeats: Bool, slots: Range<Int>)

/// Without "UA 1234", a flight, and "FIFA 2026": a class comes every week or many times, and the number of an unknown one is not the hour, nor the year.
/// "COMP 2011 group project" goes too, and the lectures of COMP2011 stay.
private func withoutStrangers(_ slots: [ClassSlot], _ unsure: [Unsure]) -> [ClassSlot] {
    var strangers = IndexSet()
    for (course, found) in Dictionary(grouping: unsure, by: \.course) {
        let number = String(course.drop { $0.isLetter })
        let odd = !subjects.contains(String(course.prefix { $0.isLetter })) && found.contains {
            number == stamp($0.start, "HHmm") || !$0.repeats && abs((Int(number) ?? 0) - Calendar.current.component(.year, from: $0.start)) < 2
        }
        if odd || (found.count == 1 && !found[0].repeats) { for event in found { strangers.insert(integersIn: event.slots) } }
    }
    return slots.indices.filter { !strangers.contains($0) }.map { slots[$0] }
}

private func csvTable(_ text: String) -> [[String]] {
    let sample = text.prefix(4000)
    let delim: Character = sample.filter { $0 == "\t" }.count > sample.filter { $0 == "," }.count ? "\t" : ","
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var quotes = false
    let chars = Array(text)
    var i = 0
    func endRow() {
        row.append(field)
        field = ""
        if row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { rows.append(row) }
        row = []
    }
    while i < chars.count {
        let c = chars[i]
        if quotes {
            if c == "\"" {
                if i + 1 < chars.count && chars[i + 1] == "\"" { field.append("\""); i += 1 }
                else { quotes = false }
            } else { field.append(c) }
        } else if c == "\"" {
            quotes = true
        } else if c == delim {
            row.append(field); field = ""
        } else if c == "\n" || c == "\r" {
            if c == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
            endRow()
        } else {
            field.append(c)
        }
        i += 1
    }
    if !field.isEmpty || !row.isEmpty { endRow() }
    return rows
}

/// A table whose cells are in quotes, as one line for each row: a cell can hold a comma or a new line. Any other text stays as it is.
private func tableRows(_ text: String) -> String {
    guard has(text, #"(?m)(?:^|[,\t])"[^"\n]*"(?:[,\t]|$)"#), text.filter({ $0 == "\"" }).count % 2 == 0 else { return text }
    return csvTable(text).map { row in row.map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t") }.joined(separator: "\n")
}

/// A table whose heading has a column for the course behind others ("Day", "Time", "Room", "Class"), with that column in front, because the first
/// code on a line is the class. Any other text stays as it is.
private func courseFirst(_ text: String) -> String {
    let courses = ["course", "class", "code", "course code", "class code", "course number", "module", "module code"]
    let others = ["day", "days", "time", "times", "start", "start time", "room", "location", "building", "where", "when", "days & times", "days and times"]
    guard has(text, #"(?i)[,\t][^\w,\t\n]*(?:course|class|code|module)\b"#) else { return text }
    let rows = csvTable(text)
    guard let top = rows.firstIndex(where: { row in
        let names = row.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        return names.count > 2 && !courses.contains(names[0]) && !Set(names).isDisjoint(with: courses) && !Set(names).isDisjoint(with: others)
    }), let place = rows[top].firstIndex(where: { courses.contains($0.lowercased().trimmingCharacters(in: .whitespaces)) }) else { return text }
    return rows.enumerated().map { i, row in
        var row = row
        if i > top, row.count == rows[top].count, has(row[place], #"[A-Za-z]{2}[^A-Za-z]{0,2}\d"#) { row.insert(row.remove(at: place), at: 0) }
        return row.joined(separator: "\t").replacingOccurrences(of: "\n", with: " ")
    }.joined(separator: "\n")
}

/// A weekly grid from a spreadsheet or a web page, with the days over its columns and the hours in front of its rows, or the other way round, as one
/// line for each class ("Monday 9:00 MATH 1300 SCI 205"). Without hours in front, what stands under a day follows it ("Monday", "MATH101 9:00-9:50").
/// nil for any other text.
private func weekTable(_ text: String) -> String? {
    func day(_ cell: String) -> Int? { weekdayToken(replace("(?i)\\d+(?:st|nd|rd|th)?\\b|\\b(?:\(monthNames))\\b|[/.,]", in: cell, with: "")) }
    let rows = csvTable(text).map { $0.map { $0.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) } }
    func isHour(_ cell: String) -> Bool { clockSpan(in: cell) != nil && !has(cell, "[A-Za-z]{3}") }
    if let top = rows.firstIndex(where: { row in row.filter(isHour).count > 2 && row.filter { !$0.isEmpty && !isHour($0) }.count < 2 }) {
        var out: [String] = []
        for row in rows[(top + 1)...] where row.count == rows[top].count {
            guard let day = zip(rows[top], row).first(where: { !isHour($0) && day($1) != nil }).flatMap({ day($1) }) else { continue }
            var i = 0
            while i < row.count {
                // The second hour of a class has its name again.
                let from = i
                while i + 1 < row.count, row[i + 1] == row[from] { i += 1 }
                if isHour(rows[top][from]), !row[from].isEmpty, let first = clockSpan(in: rows[top][from])?.start {
                    let end = endTime(in: rows[top][i]).map { " - \($0.h):" + String(format: "%02d", $0.m) } ?? ""
                    out.append("\(weekdayName(day)) \(first.h):" + String(format: "%02d", first.m) + "\(end) \(row[from])")
                }
                i += 1
            }
        }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }
    guard let top = rows.firstIndex(where: { row in row.filter { day($0) != nil }.count > 2 && row.filter { !$0.isEmpty && day($0) == nil }.count < 2 }) else { return nil }
    let days = rows[top].map(day), below = rows[(top + 1)...], under = below.filter { $0.count == days.count }, above = rows[..<top].joined()
    // "Monday, Wednesday, Friday" over a list is no table, nor under the last time of one, with "Aug 24, 2026 - Dec 11, 2026" or "MATH 151, CHEM 121, PHYS 110"
    // under it.
    func hasCode(_ cells: [String]) -> Bool { cells.contains { courseCode(in: $0, classes: [:]) != nil } }
    func hasHour(_ cells: [String]) -> Bool { cells.contains { clockSpan(in: $0) != nil } }
    guard !under.isEmpty, text.contains("\t") || under.count * 2 > below.count && !(above.contains { endTime(in: $0) != nil } && hasCode(Array(above)) && !under.contains { hasCode($0) && hasHour($0) }) else { return nil }
    if !under.contains(where: { row in zip(days, row).contains { $0 == nil && clockSpan(in: $1) != nil } }) {
        return days.indices.compactMap { i in days[i].map { day in ([weekdayName(day)] + under.map { $0[i] }.filter { !$0.isEmpty }).joined(separator: "\n") } }.joined(separator: "\n\n")
    }
    struct Block { var day: Int; var text: String; var hours: String; var row: Int }
    var out: [Block] = [], hours = ""
    for (i, row) in rows.enumerated().dropFirst(top + 1) {
        // A cell over several rows is missing in the later ones of a copied page, and then the others are not under their days.
        guard row.count == days.count else { continue }
        let label = zip(days, row).first { $0 == nil && clockSpan(in: $1) != nil }?.1, before = hours
        if let label { hours = label }
        for (day, cell) in zip(days, row) where !cell.isEmpty {
            guard let day else { continue }
            if let last = out.lastIndex(where: { $0.day == day && $0.row == i - 1 }), label == nil || out[last].text == cell {
                // The room under its class, or the second hour of a class.
                out[last].row = i
                guard label != nil else { out[last].text += " " + cell; continue }
                guard let first = clockSpan(in: out[last].hours)?.start, let was = clockSpan(in: before)?.start, let now = clockSpan(in: hours)?.start else { continue }
                // Rows without an end are as long as the way to the next.
                let end = endTime(in: hours).map(minutes) ?? 2 * minutes(now) - minutes(was)
                out[last].hours = String(format: "%d:%02d - %d:%02d", first.h, first.m, end / 60, end % 60)
            } else if clockSpan(in: cell) != nil || !hours.isEmpty { out.append(Block(day: day, text: cell, hours: clockSpan(in: cell) == nil ? hours : "", row: i)) }
        }
    }
    return out.map { "\(weekdayName($0.day)) \($0.hours) \($0.text)" }.joined(separator: "\n")
}

/// A table with bars between its cells, as Markdown has it, with tabs. nil for any other text.
private func barTable(_ text: String) -> String? {
    guard text.contains("|") else { return nil }
    return text.components(separatedBy: "\n").filter { !has($0, #"^[\s|:-]*--[\s|:-]*$"#) }.map { line in
        replace(#"\|\s*$|^\s*\|"#, in: line, with: "").replacingOccurrences(of: "|", with: "\t")
    }.joined(separator: "\n")
}

private func column(_ header: [String], _ names: [String]) -> Int? {
    header.firstIndex { names.contains($0) }
}

private func parseCSV(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String]) -> [ClassSlot]? {
    let rows = csvTable(text)
    guard let header = rows.first, header.count >= 2 else { return nil }
    let keys = header.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
    guard let titleCol = column(keys, ["subject", "summary", "title", "course", "class", "name", "code"]) else { return nil }
    // One row for a whole term, with its days: the dates are only its first and its last. Such rows are read as lines.
    if column(keys, ["days", "meeting days", "weekdays", "days of week", "meeting pattern", "meeting patterns", "days & times", "days and times"]) != nil { return nil }
    let dateCol = column(keys, ["start date", "date", "day"])
    let timeCol = column(keys, ["start time", "time"])
    let startCol = column(keys, ["start", "datetime", "start datetime"])
    let endCol = column(keys, ["end time", "end"])
    let roomCol = column(keys, ["location", "room", "where"])
    let kindCol = column(keys, ["kind", "type"])
    let allDayCol = column(keys, ["all day event", "all day", "all-day"])
    func cell(_ row: [String], _ i: Int?) -> String {
        guard let i, i < row.count else { return "" }
        return row[i].trimmingCharacters(in: .whitespaces)
    }
    var out: [ClassSlot] = [], unsure: [Unsure] = []
    var dated = false
    let events = vocabEvents()
    for row in rows.dropFirst() {
        let allDay = cell(row, allDayCol).lowercased()
        if allDay == "true" || allDay == "yes" || allDay == "1" { continue }
        let title = cell(row, titleCol)
        let kindWord = cell(row, kindCol)
        let room = cell(row, roomCol)
        let whenText = [cell(row, dateCol), cell(row, timeCol), cell(row, startCol)].filter { !$0.isEmpty }.joined(separator: " ")
        guard let when = flexibleDate(whenText, from: start) else { continue }
        dated = true
        // The title is matched as a calendar title ("Calc TUT") before the looser line parser, so a section
        // word isn't mistaken for a weekday code.
        let titled = [title, kindWord].filter { !$0.isEmpty }.joined(separator: " ")
        if meetingKind(in: titled) == "skip" { continue }
        let meet: FoundMeeting
        if let m = classMeeting(title: titled, nicknames: nicknames) {
            meet = FoundMeeting(course: m.course, kind: m.kind, className: m.className, room: room)
        } else if let m = meeting(in: "\(titled) \(room)", title: room.isEmpty ? nil : titled, nicknames: nicknames, classes: classes) {
            meet = m
            // A column called Course says what it has.
            if !m.sure, !["course", "class", "code"].contains(keys[titleCol]) { unsure.append((m.course, when, false, out.count..<out.count + 1)) }
        } else if let slot = eventSlot(start: when, title: titled, room: room, events: events) {
            out.append(slot)
            continue
        } else { continue }
        let where_ = meet.room.isEmpty ? room : meet.room
        let until = cell(row, endCol), last = endTime(in: whenText) == nil ? until : ""
        // "2026-09-14T09:50:00-04:00" is a time by itself.
        let end = has(until, #"\dT\d"#) ? flexibleDate(until, from: start) : slotEnd(on: when, range: last.isEmpty ? whenText : "\(whenText)-\(last)", start: when)
        out.append(ClassSlot(start: when, course: meet.course, kind: meet.kind, room: where_, className: meet.className, end: end))
    }
    // A table of a week has a day and no date in each row.
    return dated ? withoutStrangers(out, unsure) : nil
}

private func flexibleDate(_ text: String, from start: Date) -> Date? {
    let s = text.trimmingCharacters(in: .whitespaces)
    if s.contains("T") {
        if s.contains("+") || s.hasSuffix("Z") || s.range(of: #"T\d{2}:\d{2}:\d{2}-"#, options: .regularExpression) != nil {
            let iso = ISO8601DateFormatter()
            if let d = iso.date(from: s) { return d }
        }
        // "2026-10-22T14:00:00" has no timezone. The day and the clock are local.
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
    }
    guard let day = explicitDate(in: s, from: start), let t = startTime(in: s) else { return nil }
    return atTime(day, t)
}

private func parseJSONSchedule(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String]) -> [ClassSlot]? {
    guard let data = text.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
    let items: [[String: Any]]
    if let arr = obj as? [[String: Any]] { items = arr }
    else if let dict = obj as? [String: Any], let arr = dict["items"] as? [[String: Any]] { items = arr }
    else { return nil }
    let calendarShaped = items.contains { ($0["start"] as? [String: Any]) != nil }
    if calendarShaped { return calendarSlots(items, nicknames: nicknames) }
    var out: [ClassSlot] = [], unsure: [Unsure] = []
    let events = vocabEvents()
    for e in items {
        let course = (e["course"] as? String) ?? (e["class"] as? String) ?? ""
        let kind = (e["kind"] as? String) ?? (e["type"] as? String) ?? ""
        let title = (e["title"] as? String) ?? (e["summary"] as? String) ?? ""
        let room = ((e["room"] as? String) ?? (e["location"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        let startText = (e["start"] as? String) ?? ""
        guard let when = flexibleDate(startText, from: start) else { continue }
        let line = "\(title) \(course) \(kind) \(room)"
        if let meet = meeting(in: line, title: room.isEmpty ? nil : "\(title) \(course) \(kind)", nicknames: nicknames, classes: classes) {
            if !meet.sure, course.isEmpty { unsure.append((meet.course, when, false, out.count..<out.count + 1)) }
            let endText = (e["end"] as? String) ?? ""
            let end = endText.isEmpty ? nil : flexibleDate(endText, from: start)
            out.append(ClassSlot(start: when, course: meet.course, kind: meet.kind,
                                 room: meet.room.isEmpty ? room : meet.room, className: meet.className, end: end))
        } else if let slot = eventSlot(start: when, title: title.isEmpty ? line : title, room: room, events: events) {
            out.append(slot)
        }
    }
    return withoutStrangers(out, unsure)
}

private func stripHTML(_ s: String) -> String {
    var t = s
    t = replace(#"(?is)<script\b[^>]*>.*?</script>"#, in: t)
    t = replace(#"(?is)<style\b[^>]*>.*?</style>"#, in: t)
    // Source newlines between table cells would otherwise split a row into one field per line.
    t = t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: " ")
    t = replace(#"(?i)</\s*(?:td|th)\s*>"#, in: t, with: " ")
    t = replace(#"(?i)<\s*(?:br|p|div|tr|li|h[1-6])\b[^>]*>"#, in: t, with: "\n")
    t = replace(#"(?i)</\s*(?:p|div|tr|li|h[1-6])\s*>"#, in: t, with: "\n")
    t = replace(#"<[^>]+>"#, in: t)
    for (k, v) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&#160;": " ", "&mdash;": "—"] {
        t = t.replacingOccurrences(of: k, with: v)
    }
    return t
}

/// A photo of a weekly grid: a row of weekday names, a column of times, and a course in each cell.
/// Text is left-aligned in its day, so a cell belongs to the column it sits in, not the nearest header.
/// Everything in one column nearest the same time row is one class ("Thursday 14:00 MATH101H1 LEC 0101 BA 1130").
func gridLines(_ items: [OcrBox], image: CGImage? = nil) -> [String]? {
    guard items.count >= 4 else { return nil }
    let sorted = items.sorted { $0.box.midY > $1.box.midY }
    var rows: [[OcrBox]] = []
    for item in sorted {
        if let i = rows.indices.last, abs(rows[i][0].box.midY - item.box.midY) < 0.02 {
            rows[i].append(item)
        } else {
            rows.append([item])
        }
    }
    guard let header = rows.first(where: { row in row.filter { weekdayToken($0.text) != nil }.count >= 3 }) else { return nil }
    let headers: [(day: Int, x: CGFloat)] = header.compactMap { item in
        weekdayToken(item.text).map { ($0, item.box.midX) }
    }.sorted { $0.x < $1.x }
    guard headers.count >= 3 else { return nil }
    let gap = headers.dropFirst().enumerated().map { headers[$0.offset + 1].x - headers[$0.offset].x }.min() ?? 0.2
    func column(for x: CGFloat) -> Int? {
        for i in headers.indices {
            let left = i == 0 ? headers[0].x - gap / 2 : (headers[i - 1].x + headers[i].x) / 2
            let right: CGFloat = i + 1 == headers.count ? 1 : (headers[i].x + headers[i + 1].x) / 2
            if x >= left && x < right { return headers[i].day }
        }
        return nil
    }
    func isTimeLabel(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "")
        guard t.count <= 10, startTime(in: t) != nil else { return false }
        return t.allSatisfy { $0.isNumber || ":.-apmAPM".contains($0) }
    }
    let gutter = headers[0].x - gap / 2
    var times: [(y: CGFloat, t: (h: Int, m: Int))] = []
    for item in items where item.box.midX < gutter && isTimeLabel(item.text) {
        if let t = startTime(in: item.text) { times.append((item.box.midY, t)) }
    }
    // The row label sits at the top of its band. A room printed at the bottom of the cell is
    // closer to the next hour than to its own class, so nearest-neighbour puts it on the wrong row.
    func rowTime(for y: CGFloat) -> (h: Int, m: Int)? {
        // A title can sit a little above its hour label when the label is centred in the row.
        let above = times.filter { $0.y >= y - 0.025 }
        return above.min(by: { $0.y < $1.y })?.t
    }
    let pitch = times.map(\.y).sorted().adjacent().map { $1 - $0 }.filter { $0 > 0.015 }.min() ?? 0.08
    struct Piece { var day: Int; var box: OcrBox }
    var pieces: [Piece] = []
    for item in items {
        if weekdayToken(item.text) != nil && item.text.count < 14 { continue }
        if item.box.midX < gutter && isTimeLabel(item.text) { continue }
        guard let day = column(for: item.box.midX) else { continue }
        pieces.append(Piece(day: day, box: item))
    }
    // "CIVE 319" and the "Tut" under it are one class. A gap smaller than half an hour keeps them together.
    var clusters: [[Piece]] = []
    for day in Set(pieces.map(\.day)) {
        var current: [Piece] = []
        for piece in pieces.filter({ $0.day == day }).sorted(by: { $0.box.box.midY > $1.box.box.midY }) {
            if let bottom = current.map(\.box.box.minY).min(), piece.box.box.maxY >= bottom - pitch * 0.45 {
                current.append(piece)
            } else {
                if !current.isEmpty { clusters.append(current) }
                current = [piece]
            }
        }
        if !current.isEmpty { clusters.append(current) }
    }
    let lines = clusters.compactMap { cluster -> String? in
        let day = cluster[0].day
        let ordered = cluster.sorted { a, b in
            if a.box.box.midY != b.box.box.midY { return a.box.box.midY > b.box.box.midY }
            return a.box.box.minX < b.box.box.minX
        }
        let blob = ordered.map(\.box.text).joined(separator: " ")
        let own = cluster.compactMap { timeRange(in: $0.box.text) }.first
        let top = cluster.map(\.box.box.maxY).max() ?? 0
        let mid = cluster.map(\.box.box.midY).max() ?? top
        // A two-hour block has its title in the middle, so the hour it starts is the top of the colour, not the title.
        let span = image.flatMap { blockSpan($0, around: cluster.map(\.box.box), column: day, headers: headers, gap: gap) }
        let hoursDown = times.sorted { $0.y > $1.y }
        // Without a coloured block, the title's centre sits on its hour. The top of the text can sit above that hour's label.
        var placed = own ?? rowTime(for: span == nil ? mid : top)
        if own == nil, let span, let nearest = hoursDown.min(by: { abs($0.y - span.top) < abs($1.y - span.top) }) {
            var chosen = nearest
            if let later = hoursDown.first(where: { $0.y < nearest.y }), abs(later.y - span.top) <= abs(nearest.y - span.top) + 0.003 {
                chosen = later
            }
            placed = chosen.t
            if let idx = hoursDown.firstIndex(where: { $0.y == chosen.y }), idx > 0, idx + 1 < hoursDown.count {
                let previous = hoursDown[idx - 1]
                let next = hoursDown[idx + 1]
                let titleHour = rowTime(for: top)
                let below = chosen.y < span.top && span.top - chosen.y < 0.0455
                if titleHour?.h == chosen.t.h && titleHour?.m == chosen.t.m && below && span.bottom < next.y - 0.02 && abs(previous.y - span.top) <= abs(chosen.y - span.top) + 0.001 {
                    placed = previous.t
                }
            }
        }
        guard let time = placed else { return nil }
        return "\(weekdayName(day)) \(String(format: "%02d:%02d", time.h, time.m)) \(blob)"
    }
    return lines.isEmpty ? nil : lines
}

private extension Array where Element == CGFloat {
    func adjacent() -> [(CGFloat, CGFloat)] { zip(self, dropFirst()).map { ($0, $1) } }
}

/// The red, green and blue of a pixel, 0 to 255, or nil outside the picture. `colorAt` makes a colour object for each
/// one, which was nearly all the time a picture took, so pixels in the plain layouts are read as they are.
private func pixelReader(_ rep: NSBitmapImageRep) -> (_ x: Int, _ y: Int) -> (Int, Int, Int)? {
    let w = rep.pixelsWide, h = rep.pixelsHigh, samples = rep.samplesPerPixel
    let plain = rep.bitsPerSample == 8 && !rep.isPlanar && rep.colorSpace.colorSpaceModel == .rgb
        && (samples == 3 || (samples == 4 && !rep.bitmapFormat.contains(.alphaFirst)))
    var pixel = [Int](repeating: 255, count: 8)
    return { x, y in
        guard x >= 0, y >= 0, x < w, y < h else { return nil }
        if plain {
            rep.getPixel(&pixel, atX: x, y: y)
            if samples == 3 || pixel[3] == 255 { return (pixel[0], pixel[1], pixel[2]) }
        }
        // Asking a grey or CMYK colour for its red ends the app.
        guard var c = rep.colorAt(x: x, y: y) else { return nil }
        if c.colorSpace.colorSpaceModel != .rgb {
            guard let rgb = c.usingColorSpace(.sRGB) else { return nil }
            c = rgb
        }
        return (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

/// Top edge of the coloured block around a class, in Vision coordinates. Nil when the page has no block there.
private func blockTop(_ image: CGImage, around boxes: [CGRect], column day: Int, headers: [(day: Int, x: CGFloat)], gap: CGFloat) -> CGFloat? {
    guard let header = headers.first(where: { $0.day == day }), let seedBox = boxes.first else { return nil }
    let rep = NSBitmapImageRep(cgImage: image)
    let w = rep.pixelsWide, h = rep.pixelsHigh
    guard w > 8, h > 8 else { return nil }
    let rgb = pixelReader(rep)
    func pale(_ p: (Int, Int, Int)) -> Bool { p.0 > 242 && p.1 > 242 && p.2 > 242 }
    func ink(_ p: (Int, Int, Int)) -> Bool { (p.0 + p.1 + p.2) / 3 < 150 }
    func colored(_ p: (Int, Int, Int)) -> Bool { max(p.0, p.1, p.2) - min(p.0, p.1, p.2) > 28 && !pale(p) && !ink(p) }
    let left = max(0, Int((header.x - gap / 2) * CGFloat(w)))
    let right = min(w - 1, Int((header.x + gap / 2) * CGFloat(w)))
    let sx = min(right - 2, max(left + 2, Int(seedBox.midX * CGFloat(w)) - 8))
    let sy = min(h - 2, max(1, Int((1 - seedBox.midY) * CGFloat(h))))
    var seed: (Int, Int, Int)?
    var start = (sx, sy)
    var best = -1
    for dy in -16...16 {
        for dx in -28...28 {
            guard let p = rgb(sx + dx, sy + dy), colored(p) else { continue }
            let light = p.0 + p.1 + p.2
            if light > best { best = light; seed = p; start = (sx + dx, sy + dy) }
        }
    }
    guard let seed else { return nil }
    func same(_ p: (Int, Int, Int)) -> Bool {
        colored(p) && abs(p.0 - seed.0) < 32 && abs(p.1 - seed.1) < 32 && abs(p.2 - seed.2) < 32
    }
    var seen = [Bool](repeating: false, count: w * h)
    var stack = [start]
    var minPixelY = start.1
    var filled = 0
    while let (x, y) = stack.popLast() {
        let key = y * w + x
        if seen[key] { continue }
        seen[key] = true
        guard let p = rgb(x, y), same(p) else { continue }
        filled += 1
        if filled > 80_000 { return nil }
        minPixelY = min(minPixelY, y)
        if x > left { stack.append((x - 1, y)) }
        if x < right { stack.append((x + 1, y)) }
        if y > 0 { stack.append((x, y - 1)) }
        if y < h - 1 { stack.append((x, y + 1)) }
    }
    guard filled > 40 else { return nil }
    return 1 - CGFloat(minPixelY) / CGFloat(h)
}

/// Top and bottom of the coloured block, Vision coordinates. Nil when the page has no block there.
func blockSpan(_ image: CGImage, around boxes: [CGRect], column day: Int, headers: [(day: Int, x: CGFloat)], gap: CGFloat) -> (top: CGFloat, bottom: CGFloat)? {
    guard blockTop(image, around: boxes, column: day, headers: headers, gap: gap) != nil else { return nil }
    guard let header = headers.first(where: { $0.day == day }), let seedBox = boxes.first else { return nil }
    let rep = NSBitmapImageRep(cgImage: image)
    let w = rep.pixelsWide, h = rep.pixelsHigh
    let rgb = pixelReader(rep)
    func pale(_ p: (Int, Int, Int)) -> Bool { p.0 > 242 && p.1 > 242 && p.2 > 242 }
    func ink(_ p: (Int, Int, Int)) -> Bool { (p.0 + p.1 + p.2) / 3 < 150 }
    func colored(_ p: (Int, Int, Int)) -> Bool { max(p.0, p.1, p.2) - min(p.0, p.1, p.2) > 28 && !pale(p) && !ink(p) }
    let left = max(0, Int((header.x - gap / 2) * CGFloat(w)))
    let right = min(w - 1, Int((header.x + gap / 2) * CGFloat(w)))
    let sx = min(right - 2, max(left + 2, Int(seedBox.midX * CGFloat(w))))
    let sy = min(h - 2, max(1, Int((1 - seedBox.midY) * CGFloat(h))))
    var seed: (Int, Int, Int)?
    var start = (sx, sy)
    var best = -1
    for dy in -16...16 {
        for dx in -28...28 {
            guard let p = rgb(sx + dx, sy + dy), colored(p) else { continue }
            let light = p.0 + p.1 + p.2
            if light > best { best = light; seed = p; start = (sx + dx, sy + dy) }
        }
    }
    guard let seed else { return nil }
    func same(_ p: (Int, Int, Int)) -> Bool {
        colored(p) && abs(p.0 - seed.0) < 32 && abs(p.1 - seed.1) < 32 && abs(p.2 - seed.2) < 32
    }
    var seen = [Bool](repeating: false, count: w * h)
    var stack = [start]
    var minPixelY = start.1, maxPixelY = start.1
    var filled = 0
    while let (x, y) = stack.popLast() {
        let key = y * w + x
        if seen[key] { continue }
        seen[key] = true
        guard let p = rgb(x, y), same(p) else { continue }
        filled += 1
        if filled > 80_000 { return nil }
        minPixelY = min(minPixelY, y)
        maxPixelY = max(maxPixelY, y)
        if x > left { stack.append((x - 1, y)) }
        if x < right { stack.append((x + 1, y)) }
        if y > 0 { stack.append((x, y - 1)) }
        if y < h - 1 { stack.append((x, y + 1)) }
    }
    guard filled > 40 else { return nil }
    return (1 - CGFloat(minPixelY) / CGFloat(h), 1 - CGFloat(maxPixelY) / CGFloat(h))
}

/// A cell whose course title the photo missed ("LEC 0101", "4:00 - 5:00", "SF 1105") takes the
/// course from the one other cell at that time in that room. Two different courses, and it stays blank.
private func fillMissingCourses(_ lines: [String], classes: [String: String]) -> [String] {
    struct Bit { var line: String; var time: String; var room: String; var course: String? }
    var bits: [Bit] = lines.map { line in
        let time = startTime(in: line).map { String(format: "%02d:%02d", $0.h, $0.m) } ?? ""
        let course = courseCode(in: line, classes: classes)?.code
        return Bit(line: line, time: time, room: room(in: line, course: course ?? ""), course: course)
    }
    // "SCI 2050" alone reads like a course. Where it is the room of another cell, this cell's course is what the photo missed.
    let rooms = Set(bits.map(\.room))
    for i in bits.indices where bits[i].course != nil && bits[i].room.isEmpty {
        let alone = room(in: bits[i].line, course: "")
        if rooms.contains(alone), !alone.isEmpty { bits[i].course = nil; bits[i].room = alone }
    }
    return bits.map { bit in
        guard bit.course == nil, !bit.room.isEmpty, !bit.time.isEmpty else { return bit.line }
        let codes = Set(bits.filter { $0.time == bit.time && $0.room == bit.room }.compactMap(\.course))
        guard codes.count == 1, let code = codes.first, let span = bit.line.range(of: bit.time) else { return bit.line }
        var line = bit.line
        line.replaceSubrange(span, with: "\(bit.time) \(code)")
        return line
    }
}

func weekdayToken(_ text: String) -> Int? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet.punctuationCharacters)
        .lowercased()
    return ["sunday": 1, "sun": 1, "monday": 2, "mon": 2, "tuesday": 3, "tue": 3, "tues": 3,
            "wednesday": 4, "wed": 4, "thursday": 5, "thu": 5, "thur": 5, "thurs": 5,
            "friday": 6, "fri": 6, "saturday": 7, "sat": 7][t]
}

func readingOrder(_ items: [OcrBox]) -> String {
    let sorted = items.sorted { a, b in
        if abs(a.box.midY - b.box.midY) > 0.015 { return a.box.midY > b.box.midY }
        return a.box.minX < b.box.minX
    }
    var lines: [String] = []
    var current: [OcrBox] = []
    func flush() {
        if !current.isEmpty {
            lines.append(current.map(\.text).joined(separator: " "))
            current = []
        }
    }
    for item in sorted {
        if let last = current.last, abs(last.box.midY - item.box.midY) > 0.015 { flush() }
        current.append(item)
    }
    flush()
    return lines.joined(separator: "\n")
}

/// The day the 14-day window opens. A start of classes still ahead moves that window forward,
/// so a timetable imported before term shows the first classes.
func scheduleAnchor(_ now: Date, start firstDay: Date?) -> Date {
    guard let firstDay else { return now }
    let cal = Calendar.current
    let first = cal.startOfDay(for: firstDay)
    return first > cal.startOfDay(for: now) ? first : now
}

/// A weekly grid in a picture, as lines. They are the same for every start, and a large picture takes seconds.
private func gridText(_ boxes: [OcrBox], _ image: CGImage?, _ classes: [String: String]) -> String? {
    guard !boxes.isEmpty, let lines = timetableLines(boxes, image: image) else { return nil }
    return fillMissingCourses(lines, classes: classes).joined(separator: "\n")
}

/// Whatever the file held, as the classes to remind about in the 14 days from `start`, or through `lastDay` if that is sooner.
/// A start of classes still ahead opens that window on the first day.
func parseUploadedSchedule(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String], boxes: [OcrBox] = [], image: CGImage? = nil, until lastDay: Date? = nil, since firstDay: Date? = nil, corrections: [ScheduleCorrection] = []) -> [ClassSlot] {
    parseUpload(text, grid: gridText(boxes, image, classes), from: start, nicknames: nicknames, classes: classes, until: lastDay, since: firstDay, corrections: corrections)
}

/// "Fall 2026", "Semester 1", "2026/27": only a term, a week or a year. The repeated groups here and in `frameLine` take each part once (`++`), or a
/// line of dots before "100 points" would be tried in every way there is.
private let termWords: String = {
    let term = #"(?:(?:fall|winter|spring|summer|autumn|semester|sem|term|trimester|quarter|session|year|week|ay|sy|first|second|third)\b(?: \d{1,2}\b)?|\d(?:st|nd|rd|th)\b|20\d\d\b(?: ?[-/–] ?(?:20)?\d\d\b)?)"#
    return "(?:\(term)[ ,/()–-]*)++"
}()

/// "© 2026 Example University" and "Printed on 9/14/2026": the foot of a page.
private let pageFoot = #"(?:copyright\W*)?(?:©|\(c\) ?20\d\d).*|copyright\W*20\d\d.*|.*\ball rights reserved\b.*|(?:last )?(?:updated|modified|generated|printed|exported)(?: on| at)?[ :]*(?:(?:mon|tue|wed|thu|fri|sat|sun)\w*,? )?(?:\d|(?:"#
    + monthNames + #")\b).*"#

/// A line over or under a whole timetable that says nothing about its classes: "Fall 2026", "My schedule", "Student ID 1234567", "Total credits: 15",
/// "Page 1 of 1", "Print".
private let frameLine: String = {
    let parts = [
        termWords, pageFoot, #"class of 20\d\d"#,
        #"(?:[\w.'’-]+ ){0,5}(?:schedules?|timetables?|time table)(?:[ :–-]+(?:(?:for|of) .+|"# + termWords + "))?", "(?:\(termWords))(?:[\\w'’-]+ ){0,3}(?:schedule|timetable)",
        #"(?=.*\d)(?:(?:total|registered|enrolled|attempted|earned|number|of|semester|term|current|cumulative|overall|max(?:imum)?|min(?:imum)?|scheduled|credits?|hours?|hrs?|units?|gpa|classes|courses?|load)\b\W*+|\d[\d.]*+\W*+)++"#,
        #".*\b(?:student|matric\w*|registration|reg)\b.{0,12}\b(?:id|no|number|nbr)\b.*|(?:id|net ?id|uid)\b\W*(?:\d{5,}|[a-z]\w+)"#,
        #"(?:name|student|program(?:me)?|major|minor|degree|level|college|faculty|school|department|dept|advis[oe]r|status|term|semester|year|e-?mail|phone|tel|grade|version|release)(?: name)?\s*:.*"#,
        #"(?:page )?\d{1,2}(?: ?(?:of|/) ?\d{1,2})?"#, #"\S+@\S+\.\w+|powered by .*"#,
        #"print(?:er)?(?:[ -]friendly)?(?: (?:this )?(?:page|schedule|version|view))?|(?:back|return|go|skip)(?: to .*)?|(?:save|export|download|subscribe|share)(?: .{1,30})?|add to .*calendar.*"#,
        #"close|done|ok|cancel|log ?(?:out|off)|sign ?(?:out|off)|home|(?:main )?menu|help|next|prev(?:ious)?|search|settings|feedback|submit|refresh|(?:expand|collapse|show|view) (?:all|more|less)"#,
        #"(?:terms|conditions)(?: of (?:use|service))?|privacy(?: (?:policy|notice|statement))?|accessibility|contact(?: us)?"#,
    ]
    return #"(?i)^\W*(?:"# + parts.joined(separator: "|") + #")\W*$"#
}()

/// "9/14/26, 3:12 PM My Class Schedule": when a browser printed the page, and its title.
private let printedAt = #"(?i)^\W*(?:\d+ (?:of|/) \d+ )?(?:(?:mon|tues?|wed(?:nes)?|thu(?:rs)?|fri|sat(?:ur)?|sun)(?:day)?,? )?(?:\d{1,2}[/.-]\d{1,2}[/.-](?:20)?\d\d|20\d\d-\d\d-\d\d|(?:"# + monthNames
    + #")\.? \d{1,2},? 20\d\d|\d{1,2} (?:"# + monthNames + #")\.?,? 20\d\d)(?:,| at)? \d{1,2}:\d\d(?::\d\d)?(?: ?[ap]\.?m\b\.?)?(.*)$"#

/// A timetable without the lines around it and between its pages. Its first and its last line say what stands where in it: "Total credits: 15" under the
/// last time would be a room, and with it the code of a class under another time.
private func withoutFrame(_ text: String) -> String {
    func alone(_ pattern: String) -> String { "(?i)^\\W*(?:\(pattern))\\W*$" }
    func hasCode(_ line: String) -> Bool {
        has(replace("(?i)(?:\(monthNames)|fall|winter|spring|summer|autumn|sem|term|year|of|ay|sy)\\W*20\\d\\d|\\b(?:student|matric\\w*|registration|reg)\\b.{0,12}\\b(?:id|no|number|nbr)\\b\\W*\\w+|https?://\\S+", in: line),
            #"\b[A-Za-z]{2,8}[ -]?\d{3,4}[A-Z]?\b"#)
    }
    // "1/2" and "2/2" are the pages of a list that has its days. "14/9" and "9/14" are days themselves.
    let number = #"^\W*(\d{1,2}) ?/ ?(\d{1,2})\W*$"#, all = text.components(separatedBy: "\n")
    let pages = all.compactMap { firstMatch(number, $0)?.compactMap { Int($0) } }
    let arePages = Set(pages.map { $0[1] }).count == 1 && pages.allSatisfy { $0[0] <= $0[1] && $0[1] < 10 }
        && all.contains { !has($0, number) && (!weekdaySpans($0).isEmpty || has($0, "(?i)" + writtenDate)) }
    /// "Schedule for Monday, September 14" gives the day of what follows, and "Calculus (3 credits) MWF 9:00" is a class.
    func isFrame(_ line: String) -> Bool {
        has(line, frameLine) && !hasCode(line) && (arePages || !has(line, number))
            && (has(line, alone(pageFoot + #"|(?:page )?\d{1,2}(?: ?(?:of|/) ?\d{1,2})?"#)) || clockSpan(in: line) == nil && weekdaySpans(line).isEmpty && !has(line, "(?i)" + writtenDate))
    }
    /// It has a class, a day or a time.
    func isPart(_ line: String) -> Bool { !isFrame(line) && (clockSpan(in: line) != nil || !weekdaySpans(line).isEmpty || hasCode(line)) }
    /// The foot of a page is nothing of a class anywhere: "Page 1 of 2", or the page's address and perhaps its title.
    func isFoot(_ line: String) -> Bool {
        if has(line, alone(pageFoot)) { return !hasCode(line) }
        if has(line, #"(?i)\bpage \d+ ?(?:of|/) ?\d+\b"#) { return !isPart(line) }
        guard has(line, #"(?i)https?://\S+(?: \d+/\d+)?\s*$|^\W*about:blank\b"#), !has(line, "(?i)zoom|teams|meet|webex|online") else { return false }
        let title = replace(#"(?i)(?:https?://|about:blank)\S*(?: \d+/\d+)?"#, in: line)
        return !has(title, #"\w"#) || isFrame(title)
    }
    var lines = all.filter { !isFoot($0) }
    // When it was printed is no class: one such line, and on every page, over a schedule, or on top as a browser writes it.
    let printed = lines.filter { has($0, printedAt) }
    if let line = printed.first, Set(printed).count == 1, lines.filter({ clockSpan(in: $0) != nil }).count > printed.count + 1 {
        let title = replace(printedAt, in: line, with: "$1"), isOnTop = has(line, #"\d, \d{1,2}:\d\d"#) && lines.first { has($0, #"\w"#) } == line
        if !hasCode(title), printed.count > 1 || isOnTop || !has(title, #"\w"#) || has(title, frameLine) { lines.removeAll { $0 == line } }
    }
    guard let first = lines.firstIndex(where: isPart), let last = lines.lastIndex(where: isPart) else { return text }
    var list = Array(lines[first...last])
    let over = Array(lines[..<first])
    // "CS 2028" under "Class of 2028" is what someone studies.
    if let year = over.lazy.compactMap({ firstMatch(#"(?i)^\W*class of (20\d\d)\W*$"#, $0)?[1] }).first, list.count > 1, has(list[0], "^\\W*[A-Za-z]{2,8}[ -]?\(year)\\W*$") { list.removeFirst() }
    /// "14620" and "15-112" over the first class are of it, and so is "1." where "2." is over the second.
    let rowNumber = #"^\W*\d{1,2}[.)]?\W*$"#, areNumbered = list.contains { has($0, rowNumber) }
    func isKept(_ line: String) -> Bool { has(line, rowNumber) ? areNumbered : !has(line, "[A-Za-z/]") }
    // The next page has the same head, up to the last line of this kind: a class can come again too.
    let heads = over.map { isFrame($0) && !isKept($0) && !has($0, alone(termWords)) }
    if heads.contains(true) {
        var i = 1
        while i < list.count {
            let same = zip(over, list[i...]).prefix { $0 == $1 }.count
            if let end = heads[..<same].lastIndex(of: true) { list.removeSubrange(i...(i + end)) } else { i += 1 }
        }
    }
    /// "Name: Calculus I" is a class where "Name: Physics" follows.
    func label(_ line: String) -> String { line.contains(":") ? line.prefix { $0 != ":" }.trimmingCharacters(in: .whitespaces).lowercased() : "" }
    let labels = Set(list.map(label)).subtracting([""])
    return (over.filter { !isFrame($0) || labels.contains(label($0)) || isKept($0) } + list + lines[(last + 1)...].filter { !isFrame($0) || labels.contains(label($0)) }).joined(separator: "\n")
}

private func parseUpload(_ text: String, grid: String?, from start: Date, nicknames: [Nickname], classes: [String: String], until lastDay: Date?, since firstDay: Date?, corrections: [ScheduleCorrection] = []) -> [ClassSlot] {
    let start = scheduleAnchor(start, start: firstDay)
    let body = normalizeSchedule(text)
    if let grid {
        let gridSlots = dedupe(inWindow(parseLoose(grid, from: start, nicknames: nicknames, classes: classes, until: lastDay), from: start, until: lastDay))
        if !gridSlots.isEmpty { return gridSlots }
    }
    var plain = body
    if plain.range(of: #"<(?:html|body|p|br|div|table|tr|h[1-6])\b"#, options: [.regularExpression, .caseInsensitive]) != nil,
       !plain.contains("BEGIN:VEVENT") {
        plain = stripHTML(plain)
    }
    let parsed: [ClassSlot]
    if plain.contains("BEGIN:VEVENT") {
        parsed = parseICS(plain, from: start, nicknames: nicknames, classes: classes, until: lastDay)
    } else if let json = parseJSONSchedule(plain, from: start, nicknames: nicknames, classes: classes) {
        parsed = json
    } else if plain.contains("· class ·") {
        parsed = parseSchedule(plain, from: start, classes: classes)
    } else {
        // A spreadsheet has the seconds too, "9:00:00 AM". "2026-09-14T09:00:00Z" needs them.
        plain = replace(#"(?<![\dT:])(\d{1,2}:\d\d):\d\d(?![\d:])"#, in: plain, with: "$1")
        let list = withoutFrame(plain)
        parsed = parseCSV(plain, from: start, nicknames: nicknames, classes: classes) ?? parseCSV(list, from: start, nicknames: nicknames, classes: classes)
            ?? parseLoose(weekTable(list) ?? barTable(list).flatMap(weekTable) ?? courseFirst(tableRows(list)), from: start, nicknames: nicknames, classes: classes, until: lastDay)
    }
    // End of classes stops the lectures; a career fair after that day still counts, inside the 14 days.
    let lectures = corrected(parsed.filter { !$0.isEvent }, of: plain, by: corrections, nicknames: nicknames) { parseLoose($0, from: start, nicknames: nicknames, classes: classes) }
    let events = inWindow(parsed.filter { $0.isEvent }, from: start, until: nil)
    return dedupe(inWindow(lectures, from: start, until: lastDay) + events)
}

/// The lectures of a timetable with the corrections. `read` gives what a line says for the same two weeks.
private func corrected(_ lectures: [ClassSlot], of text: String, by corrections: [ScheduleCorrection], nicknames: [Nickname], read: (String) -> [ClassSlot]) -> [ClassSlot] {
    var out = lectures
    lazy var ownHours = hasOwnHours(text)
    lazy var whole = text.replacingOccurrences(of: "\n ", with: "") // a calendar breaks its long lines
    /// The timetable has this code itself, and not only a word list: "MATH 101", "math-101".
    func isWritten(_ code: String) -> Bool {
        let letters = code.prefix { $0.isLetter }
        return has(whole, "(?i)(?<![A-Za-z])\(letters)[^A-Za-z0-9\\n]{0,4}\(code.dropFirst(letters.count))(?![0-9])")
    }
    for change in corrections {
        // On a journey the lectures of a calendar are at other hours, and those of a line at the same ones.
        var cal = Calendar.current
        if let zone = change.zone.flatMap({ TimeZone(identifier: $0) }), zone != cal.timeZone, ownHours { cal.timeZone = zone }
        func there(_ day: DateComponents, _ clock: Date) -> Date? {
            let time = Calendar.current.dateComponents([.hour, .minute], from: clock)
            return cal.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: time.hour, minute: time.minute))
        }
        /// What the line says, also when its class has another name by now.
        func says(_ names: [String]) -> [ClassSlot] {
            guard let line = change.right else { return [] }
            for text in [line] + names.map({ replace(#"^(\w+ [\d:]+(?: am)?) .+? (lecture|tutorial)\b"#, in: line, with: "$1 \(NSRegularExpression.escapedTemplate(for: $0)) $2") }) {
                let found = read(text)
                if !found.isEmpty { return found.map { known($0, in: lectures) } }
            }
            return []
        }
        guard let wrong = change.wrong?.split(separator: " ").map(String.init), wrong.count == 4 else {
            let first = change.first.flatMap(scheduleDay), end = change.last.flatMap(scheduleDay).flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) }
            out += says(change.newNames ?? []).filter { r in first.map { r.start >= $0 } != false && end.map { r.start < $0 } != false }.compactMap { r in
                there(Calendar.current.dateComponents([.year, .month, .day], from: r.start), r.start)
                    .map { ClassSlot(start: $0, course: r.course, kind: r.kind, room: r.room, className: r.className, end: r.end) }
            }
            continue
        }
        // Each one changes on its own day, so a class of every second week stays that, and a break stays a break.
        out = out.compactMap { s in
            let day = cal.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: s.start)
            guard s.kind == wrong[3], String(format: "%d %02d:%02d", day.weekday ?? 0, day.hour ?? 0, day.minute ?? 0) == "\(wrong[0]) \(wrong[1])",
                  isClass(s, wrong[2], change.names ?? [], nicknames, isWritten: isWritten) else { return s }
            guard change.right != nil else { return nil }
            // The same class at another time has the name that it has now.
            let own = change.names != nil && change.newNames == nil
            guard let r = says(own ? [] : change.newNames ?? []).first ?? (own ? says(classNames(of: s, nicknames)).first : nil), let start = there(day, r.start) else {
                // A tutorial, and its class no longer asks for those.
                return change.right.map { has($0, #"\btutorial\b"#) } == true ? nil : s
            }
            return ClassSlot(start: start, course: own ? s.course : r.course, kind: r.kind, room: s.room, className: own ? s.className : r.className,
                             end: s.end.map { start.addingTimeInterval($0.timeIntervalSince(s.start)) })
        }
    }
    return out
}

/// Whether a lecture is of the class that a correction names.
private func isClass(_ s: ClassSlot, _ course: String, _ names: [String], _ nicknames: [Nickname], isWritten: (String) -> Bool) -> Bool {
    let was = plainName(course), its = plainName(s.course)
    if was == its { return true }
    // One word list can have the courses of both halves of the year, by their codes or by a word: "PHYS 120 Physics" is not "PHYS 110 Physics".
    // A code that is not on the timetable comes from the list, which can get another one for the same class.
    if isAnyCode(was), isAnyCode(its), isWritten(its) { return false }
    return !Set(names.map(plainName) + [was]).isDisjoint(with: classNames(of: s, nicknames).map(plainName))
}

/// Whether the lectures of a file are at the hours of a time zone, and not of wherever the Mac is.
private func hasOwnHours(_ text: String) -> Bool {
    guard text.contains("BEGIN:VEVENT") else {
        return has(text, #"(?m)(?:^|,|"(?:start|dateTime)"\s*:\s*")"?\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d(?:\.\d+)?)?(?:Z|[+-]\d\d:?\d\d)"#)
    }
    return text.split(separator: "\n").contains { line in
        guard line.hasPrefix("DTSTART") else { return false }
        let p = splitICSProperty(String(line))
        return p.value.trimmingCharacters(in: .whitespaces).hasSuffix("Z") || p.params["TZID"].map { TimeZone(identifier: $0) != nil } == true
    }
}

/// The last lecture of a timetable that has none to come, if it was within half a year.
func lastLecture(in text: String, before now: Date, nicknames: [Nickname], classes: [String: String]) -> Date? {
    for weeks in 1...13 {
        guard let from = Calendar.current.date(byAdding: .day, value: -14 * weeks, to: now) else { return nil }
        let dates = parseUploadedSchedule(text, from: from, nicknames: nicknames, classes: classes).filter { !$0.isEvent }.map(\.start)
        if let last = dates.max(), last < now { return last }
    }
    return nil
}

/// The days between which a lecture that was added by hand takes place: those of the timetable's own lectures. nil when these have no end
/// within a year, as in a weekly timetable.
func addedTerm(_ text: String, now: Date, nicknames: [Nickname], classes: [String: String]) -> (first: Date, last: Date)? {
    let cal = Calendar.current
    func lectures(_ from: Date) -> [Date] {
        parseUploadedSchedule(text, from: from, nicknames: nicknames, classes: classes).filter { !$0.isEvent }.map(\.start)
    }
    guard let year = cal.date(byAdding: .year, value: 1, to: now), lectures(year).isEmpty else { return nil }
    var days: [Date] = [], from = missedLookbackStart(now)
    while from < year {
        days += lectures(from)
        guard let next = cal.date(byAdding: .day, value: 14, to: from) else { break }
        from = next
    }
    guard let first = days.min(), let last = days.max() else { return nil }
    if last < now { return (now, year) } // that term is over, and this lecture is not in it
    return (first, cal.dateInterval(of: .weekOfYear, for: last).map { max(last, $0.end.addingTimeInterval(-1)) } ?? last)
}

/// Classes for an upload. A dated term that has not entered the next 14 days is still found, so the import can open and the start
/// can be set.
func uploadedScheduleSlots(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String], boxes: [OcrBox] = [], image: CGImage? = nil, until lastDay: Date? = nil, since firstDay: Date? = nil, corrections: [ScheduleCorrection] = []) -> [ClassSlot] {
    firstSlots(text, grid: gridText(boxes, image, classes), from: start, nicknames: nicknames, classes: classes, until: lastDay, since: firstDay, corrections: corrections)
}

private func firstSlots(_ text: String, grid: String?, from start: Date, nicknames: [Nickname], classes: [String: String], until lastDay: Date? = nil, since firstDay: Date? = nil, corrections: [ScheduleCorrection] = []) -> [ClassSlot] {
    let cal = Calendar.current
    func read(_ day: Date, since firstDay: Date?) -> [ClassSlot] {
        parseUpload(text, grid: grid, from: day, nicknames: nicknames, classes: classes, until: lastDay, since: firstDay, corrections: corrections)
    }
    /// Two weeks that end in the first week of a term have only some of its classes, as if the others were missing. These are its own first two.
    func fromTheFirst(_ slots: [ClassSlot], of day: Date) -> [ClassSlot] {
        guard let first = slots.first(where: { !$0.isEvent })?.start,
              let days = cal.dateComponents([.day], from: cal.startOfDay(for: day), to: first).day, days >= 7 else { return slots }
        return dedupe(slots + read(first, since: nil))
    }
    let from = scheduleAnchor(start, start: firstDay)
    let slots = read(start, since: firstDay)
    if !slots.isEmpty { return fromTheFirst(slots, of: from) }
    if let lastDay, cal.startOfDay(for: from) > cal.startOfDay(for: lastDay) { return [] }
    for week in 1...26 {
        guard let later = cal.date(byAdding: .day, value: week * 7, to: from) else { break }
        if let lastDay, cal.startOfDay(for: later) > cal.startOfDay(for: lastDay) { break }
        let next = read(later, since: nil)
        if !next.isEmpty { return fromTheFirst(next, of: later) }
    }
    return []
}

/// What to keep of a timetable: the lines of a weekly grid, so it still parses after the picture itself is gone, or the
/// text as it was. nil when there is no class in it. A large picture takes seconds, so call this off the main thread.
func timetableText(_ text: String, boxes: [OcrBox], image: CGImage?, from start: Date, nicknames: [Nickname], classes: [String: String]) -> String? {
    let grid = gridText(boxes, image, classes), text = monthFirst(normalizeSchedule(text), on: start)
    guard !firstSlots(text, grid: grid, from: start, nicknames: nicknames, classes: classes).isEmpty else { return nil }
    if let grid, !parseLoose(grid, from: start, nicknames: nicknames, classes: classes).isEmpty { return grid }
    return text
}

/// The text Vision finds in an image, or nil when recognition itself failed. Vision can refuse a
/// request on a busy Mac, so one failure is tried again before it counts.
func recognizedText(_ image: CGImage) -> [VNRecognizedTextObservation]? {
    for attempt in 0..<2 {
        if attempt > 0 { Thread.sleep(forTimeInterval: 0.4) }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        if attempt > 0 { useOnlyCPU(request) }
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return request.results ?? []
        } catch {
            NSLog("Lectern could not read the text in a picture: %@", error.localizedDescription)
        }
    }
    return nil
}

/// The Neural Engine is what fails on a busy Mac. The CPU finds the same lines.
private func useOnlyCPU(_ request: VNRecognizeTextRequest) {
    guard let stages = try? request.supportedComputeStageDevices else { return }
    for (stage, devices) in stages {
        for device in devices {
            if case .cpu = device { request.setComputeDevice(device, for: stage) }
        }
    }
}

func ocrBoxes(_ image: CGImage) -> [OcrBox] {
    (recognizedText(image) ?? []).compactMap { obs in
        guard let s = obs.topCandidates(1).first?.string, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return OcrBox(text: s, box: obs.boundingBox)
    }
}

private func cgImage(at url: URL) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

private func pdfText(_ url: URL) -> String {
    guard let doc = PDFDocument(url: url) else { return "" }
    var chunks: [String] = []
    for i in 0..<min(doc.pageCount, 12) {
        guard let page = doc.page(at: i) else { continue }
        let text = page.string ?? ""
        if text.filter({ !$0.isWhitespace && !$0.isNewline }).count >= 40 {
            chunks.append(text)
            continue
        }
        let bounds = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2
        let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        if let image = ctx.makeImage() { chunks.append(readingOrder(ocrBoxes(image))) }
    }
    return chunks.joined(separator: "\n")
}

private let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "webp", "bmp"]

func loadSchedule(at url: URL) throws -> (text: String, boxes: [OcrBox], image: CGImage?) {
    let ext = url.pathExtension.lowercased()
    if imageExtensions.contains(ext) {
        guard let image = cgImage(at: url) else { throw ScheduleReadError(message: "That image couldn't be opened.") }
        let read = readScheduleImage(image)
        if read.boxes.isEmpty { throw ScheduleReadError(message: "No text found in the image. If it shows a timetable, try again in a minute.") }
        return (read.text, read.boxes, read.image)
    }
    let magic = try? Data(contentsOf: url).prefix(4)
    if ext == "pdf" || magic == Data("%PDF".utf8) as Data? {
        let text = pdfText(url)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ScheduleReadError(message: "No text found in the PDF.")
        }
        return (text, [], nil)
    }
    let data = try Data(contentsOf: url)
    if ext == "rtf", let s = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil).string {
        return (s, [], nil)
    }
    if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) {
        if ext == "html" || ext == "htm" { return (stripHTML(text), [], nil) }
        return (text, [], nil)
    }
    if let image = cgImage(at: url) {
        let read = readScheduleImage(image)
        if !read.boxes.isEmpty { return (read.text, read.boxes, read.image) }
    }
    throw ScheduleReadError(message: "Lectern can't read that file. Use a photo, PDF, .ics, .csv, .json or text.")
}

/// A clean list image for the self-test, so the OCR path is the real Vision one.
func scheduleTestImage() -> CGImage {
    let w = 1100, h = 520
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let text = "Thursday Oct 22\n14:00-15:00 MATH101 lecture Hall 1130\n16:00-17:00 PHYS110 lecture Sci 102" as CFString
    let font = NSFont(name: "Menlo", size: 42) ?? NSFont.monospacedSystemFont(ofSize: 42, weight: .regular)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    let attr = NSAttributedString(string: text as String, attributes: attrs)
    let path = CGPath(rect: CGRect(x: 40, y: 40, width: 1020, height: 440), transform: nil)
    let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attr), CFRange(location: 0, length: attr.length), path, nil)
    CTFrameDraw(frame, ctx)
    return ctx.makeImage()!
}

func dayArgument(_ s: String) -> Date {
    scheduleDay(s) ?? Date()
}

/// A calendar day written as yyyy-MM-dd, in the local time zone.
func scheduleDay(_ s: String) -> Date? {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone.current
    f.dateFormat = "yyyy-MM-dd"
    return f.date(from: s).map { Calendar.current.startOfDay(for: $0) }
}

func scheduleDayString(_ d: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone.current
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: d)
}

func endDateArgument(_ args: [String]) -> Date? {
    guard let i = args.firstIndex(of: "--end-date"), i + 1 < args.count else { return nil }
    return scheduleDay(args[i + 1])
}

func startDateArgument(_ args: [String]) -> Date? {
    guard let i = args.firstIndex(of: "--start-date"), i + 1 < args.count else { return nil }
    return scheduleDay(args[i + 1])
}

func writeSlotFile(_ slots: [ClassSlot], _ path: String, text: String = "") {
    var out: [String: Any] = ["slots": slots.map { ["key": $0.key, "label": $0.label, "className": $0.className] }]
    if !text.isEmpty { out["text"] = String(text.prefix(2000)) }
    if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
        try? d.write(to: URL(fileURLWithPath: path))
    }
    exit(0)
}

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
}

typealias Nickname = (word: String, className: String, code: String, tutorials: Bool)

func normalizeSchedule(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{feff}", with: "")
        .replacingOccurrences(of: "\u{00a0}", with: " ")
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
        .replacingOccurrences(of: "–", with: "-")
        .replacingOccurrences(of: "—", with: "-")
        .replacingOccurrences(of: "−", with: "-")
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

/// A calendar title ("Calc", "Calc Lecture", "Calc Tut") → the class to record, or nil when the rest of the
/// title is something else ("Calc Lab", "Calc Office hours", "Praxis group work time").
func classMeeting(title: String, nicknames: [Nickname]) -> (course: String, kind: String, className: String)? {
    let folded = replace(#"[,:;]+"#, in: title)
        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
    guard !folded.isEmpty, let n = nicknames.first(where: {
        folded.compare($0.word, options: .caseInsensitive) == .orderedSame
            || folded.lowercased().hasPrefix($0.word.lowercased() + " ")
    }) else { return nil }
    let rest = folded.dropFirst(n.word.count).trimmingCharacters(in: .whitespaces).lowercased()
    let kind: String
    if rest.isEmpty || rest == "lecture" || rest == "lec" { kind = "lecture" }
    else if rest == "tut" || rest == "tutorial" { kind = "tutorial" }
    else { return nil }
    if kind == "tutorial" && !n.tutorials { return nil }
    return (n.code.isEmpty ? n.className : n.code, kind, n.className)
}

/// A timetable section code, read before room stripping: "LEC 0101" is a lecture, "TUT 0102" a tutorial,
/// "PRA 0101" or "LAB 0101" a lab. Four digits, so a room called "Lab 102" is not a lab session.
private func sectionKind(_ text: String) -> String? {
    let l = text.lowercased()
    if l.range(of: #"\b(?:pra|lab)\s*\d{4}\b"#, options: .regularExpression) != nil { return "skip" }
    if l.range(of: #"\btut\s*\d{4}\b"#, options: .regularExpression) != nil { return "tutorial" }
    if l.range(of: #"\blec\s*\d{4}\b"#, options: .regularExpression) != nil { return "lecture" }
    // Newcastle titles are "CSC8312/L01/01" (lecture) and "CSC8312/P01/01" (practical).
    if l.range(of: #"/p\d{2}(?:/|\b)"#, options: .regularExpression) != nil { return "skip" }
    if l.range(of: #"/t\d{2}(?:/|\b)"#, options: .regularExpression) != nil { return "tutorial" }
    if l.range(of: #"/l\d{2}(?:/|\b)"#, options: .regularExpression) != nil { return "lecture" }
    return nil
}

/// "lecture", "tutorial", or "skip" (a lab, practical, studio, exam, office hour). Building names followed by a
/// room number ("Lab 102", "Studio 150") are not a kind: the session type is whatever word is left.
private func meetingKind(in text: String) -> String? {
    if let kind = sectionKind(text) { return kind }
    let noRooms = replace(#"\b[A-Za-z][A-Za-z]{1,12}\s+[A-Z]?\d{2,4}[A-Z]?\b"#, in: text)
    let l = noRooms.lowercased()
    if l.contains("office hour") || l.contains("term test") { return "skip" }
    let skip = #"\b(midterm|exam|quiz|assignment|laboratory|practical|practicle|studio|seminar|workshop|participation|labs?|study)\b"#
    if l.range(of: skip, options: .regularExpression) != nil { return "skip" }
    if l.range(of: #"\b(?:pra|lab)\d{4}\b"#, options: .regularExpression) != nil { return "skip" }
    if l.range(of: #"\btut(?:orial)?\b"#, options: .regularExpression) != nil
        || l.range(of: #"\btut\d{4}\b"#, options: .regularExpression) != nil { return "tutorial" }
    if l.range(of: #"\b(?:lecture|lec)\b"#, options: .regularExpression) != nil
        || l.range(of: #"\blec\d{4}\b"#, options: .regularExpression) != nil { return "lecture" }
    return nil
}

/// Two-letter building codes on a timetable ("MB 128", "MY 150") look like course codes and are not.
private let buildingCodes: Set<String> = ["AB", "BA", "BL", "GB", "MB", "MC", "MP", "MS", "MY", "NL", "PB", "RW", "SF", "SS", "SU", "TF", "UC", "WB", "WI", "WW"]

/// "MATH101H1" is the vocab course MATH101. A code the vocab file names wins; a building code does not.
private func canonicalCourse(_ code: String, classes: [String: String]) -> String {
    if classes[code] != nil { return code }
    if let base = firstMatch(#"^([A-Z]{2,5}\d{2,4})[HY]\d$"#, code) { return base[1] }
    return code
}

private func isBuildingCode(_ code: String) -> Bool {
    let letters = String(code.prefix { $0.isLetter })
    return letters.count == 2 && buildingCodes.contains(letters)
}

/// Course codes in the line ("MATH101", "MATH 101", "CS110A", "MATH101H1"). Section codes (LEC0101) and a
/// room (HALL 1130, MB 128) are not codes. A code the vocab file names wins over one that merely looks like one.
private func courseCode(in text: String, classes: [String: String]) -> String? {
    let pattern = #"\b([A-Z]{2,5})( ?)(\d{2,4})([A-Z]?\d?)\b"#
    guard let re = regex(pattern) else { return nil }
    let ns = text as NSString
    let skip: Set<String> = ["LEC", "TUT", "PRA", "LAB", "SEM"]
    var found: [String] = []
    for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        let letters = ns.substring(with: m.range(at: 1))
        if skip.contains(letters) { continue }
        let spaced = !ns.substring(with: m.range(at: 2)).isEmpty
        let digits = ns.substring(with: m.range(at: 3))
        let tail = ns.substring(with: m.range(at: 4))
        if spaced && digits.count >= 4 && tail.isEmpty { continue }
        let code = canonicalCourse(letters + digits + tail, classes: classes)
        guard isCourseCode(code) || isCourseCode(letters + digits + tail) else { continue }
        found.append(code)
    }
    if let known = found.first(where: { classes[$0] != nil }) { return known }
    return found.first { !isBuildingCode($0) }
}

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
        // "2:00-3:00 PM" is both PM; "11:00-1:00 PM" leaves 11 in the morning; "12:00-1:00 PM" stays noon.
        if endMark == "pm" && h < 12 && h <= eh { mark = "pm" }
        else if endMark == "am" && h == 12 { mark = "am" }
    }
    if let mark {
        guard (0...12).contains(h) else { return nil }
        if mark == "pm" && h < 12 { h += 12 }
        if mark == "am" && h == 12 { h = 0 }
    } else if (1...6).contains(h) {
        // A timetable row "1:00" under a 9:00 is 1pm. 7:00 is left alone: it may be a morning class.
        h += 12
    }
    return (h, minute)
}

/// The start of the first time or time range on the line. "14:00-15:00", "2:00 PM", "9am-11am".
func startTime(in line: String) -> (h: Int, m: Int)? {
    let colon = #"(?i)(?<!\d)(\d{1,2}):(\d{2})\s*(a\.?m\.?|p\.?m\.?)?(?:\s*(?:-|to)\s*(\d{1,2}):(\d{2})\s*(a\.?m\.?|p\.?m\.?)?)?"#
    if let m = firstMatch(colon, line), let h = Int(m[1]), let min = Int(m[2]) {
        return clock(hour: h, minute: min, ap: m[3], endHour: Int(m[4]), endAP: m.count > 6 ? m[6] : nil)
    }
    let ampm = #"(?i)(?<!\d)(\d{1,2})\s*(a\.?m\.?|p\.?m\.?)(?:\s*(?:-|to)\s*(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)?)?"#
    if let m = firstMatch(ampm, line), let h = Int(m[1]) {
        return clock(hour: h, minute: Int(m[4]) ?? 0, ap: m[2], endHour: Int(m[3]), endAP: m.count > 5 ? m[5] : nil)
    }
    return nil
}

/// The end of a printed range on the line, when there is one.
func endTime(in line: String) -> (h: Int, m: Int)? {
    let colon = #"(?i)(?<!\d)(\d{1,2}):(\d{2})\s*(a\.?m\.?|p\.?m\.?)?(?:\s*(?:-|to)\s*(\d{1,2}):(\d{2})\s*(a\.?m\.?|p\.?m\.?)?)"#
    if let m = firstMatch(colon, line), let h = Int(m[4]), let min = Int(m[5]) {
        return clock(hour: h, minute: min, ap: m.count > 6 ? m[6] : m[3], endHour: nil, endAP: nil)
    }
    let ampm = #"(?i)(?<!\d)(\d{1,2})\s*(a\.?m\.?|p\.?m\.?)(?:\s*(?:-|to)\s*(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)?)"#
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
    guard line.range(of: #"(?i)\d{1,2}:\d{2}\s*(?:a\.?m\.?|p\.?m\.?)?\s*(?:-|to)\s*\d{1,2}:\d{2}"#, options: .regularExpression) != nil else { return nil }
    return startTime(in: line)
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
    if let m = firstMatch(#"\b(\d{4})-(\d{2})-(\d{2})(?!\d)"#, line),
       let month = Int(m[2]), let d = Int(m[3]), let y = Int(m[1]),
       let date = day(year: y, month: month, day: d, yearWritten: true) { return date }
    let months = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"
    let named = "(?i)\\b(?:(?:mon|tues?|wed(?:nesday)?|thu(?:rs(?:day)?)?|fri|sat(?:urday)?|sun(?:day)?),?\\s+)?(\(months))\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?:,?\\s+(\\d{4}))?\\b"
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

private let weekdayNames: [(String, Int)] = [
    ("thursday", 5), ("wednesday", 4), ("tuesday", 3), ("saturday", 7), ("monday", 2), ("friday", 6), ("sunday", 1),
    ("thurs", 5), ("tues", 3), ("thur", 5), ("thu", 5), ("tue", 3), ("wed", 4), ("mon", 2), ("fri", 6), ("sat", 7), ("sun", 1),
]

/// Weekdays named on the line, in order. "Monday", "Tue", "Mon/Wed", and glued campus codes "MWF" and "TTh".
private func weekdayHits(_ line: String) -> [Int] {
    let ns = line as NSString
    var covered: [NSRange] = []
    var days: [Int] = []
    func overlaps(_ r: NSRange) -> Bool { covered.contains { NSIntersectionRange($0, r).length > 0 } }
    for (name, day) in weekdayNames {
        guard let re = regex("(?i)(?<![A-Za-z])\(name)(?![A-Za-z])") else { continue }
        for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) where !overlaps(m.range) {
            covered.append(m.range)
            days.append(day)
        }
    }
    let glued = "(?i)(?<![A-Za-z])((?:Th|Tu|Sa|Su|[MTWRF]){2,})(?![A-Za-z])"
    if let re = regex(glued) {
        for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) where !overlaps(m.range(at: 1)) {
            let token = ns.substring(with: m.range(at: 1))
            // "TUT" / "LAB" are section words, not Tue+Tue or a weekday code.
            if token.uppercased().range(of: #"^(?:TUT|LAB|LEC|PRA|SEM)\d*$"#, options: .regularExpression) != nil { continue }
            days.append(contentsOf: decodeGlued(token))
        }
    }
    var seen: Set<Int> = []
    return days.filter { seen.insert($0).inserted }
}

private func decodeGlued(_ token: String) -> [Int] {
    let pairs = ["th": 5, "tu": 3, "sa": 7, "su": 1]
    let singles = ["m": 2, "t": 3, "w": 4, "r": 5, "f": 6]
    var out: [Int] = []
    var rest = Substring(token)
    while let ch = rest.first {
        let two = String(rest.prefix(2)).lowercased()
        if two.count == 2, let d = pairs[two] {
            out.append(d)
            rest = rest.dropFirst(2)
        } else if let d = singles[String(ch).lowercased()] {
            out.append(d)
            rest = rest.dropFirst()
        } else {
            rest = rest.dropFirst()
        }
    }
    return out
}

/// The line is only a weekday heading ("Monday", "Mon/Wed/Fri"), so the lines under it use that day.
private func weekdayHeading(_ line: String) -> [Int]? {
    if startTime(in: line) != nil || explicitDate(in: line, from: Date()) != nil { return nil }
    let days = weekdayHits(line)
    guard !days.isEmpty else { return nil }
    var rest = " \(line) "
    for (name, _) in weekdayNames {
        rest = replace("(?i)(?<![A-Za-z])\(name)(?![A-Za-z])", in: rest)
    }
    rest = replace("(?i)(?<![A-Za-z])(?:Th|Tu|Sa|Su|[MTWRF]){2,}(?![A-Za-z])", in: rest)
    let leftover = rest.filter { $0.isLetter }
    return leftover.count <= 1 ? days : nil
}

private func scrub(_ line: String) -> String {
    var s = " \(line) "
    let months = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"
    let patterns = [
        #"(?i)\d{1,2}:\d{2}\s*(?:a\.?m\.?|p\.?m\.?)?(?:\s*(?:-|to)\s*\d{1,2}:\d{2}\s*(?:a\.?m\.?|p\.?m\.?)?)?"#,
        #"(?i)\d{1,2}\s*(?:a\.?m\.?|p\.?m\.?)(?:\s*(?:-|to)\s*\d{1,2}(?::\d{2})?\s*(?:a\.?m\.?|p\.?m\.?)?)?"#,
        #"\d{4}-\d{2}-\d{2}"#,
        "(?i)(?:mon|tues?|wed(?:nesday)?|thu(?:rs(?:day)?)?|fri|sat(?:urday)?|sun(?:day)?)\\.?\\s+(\(months))\\.?\\s+\\d{1,2}(?:st|nd|rd|th)?(?:,?\\s+\\d{4})?",
        "(?i)\\b(\(months))\\.?\\s+\\d{1,2}(?:st|nd|rd|th)?(?:,?\\s+\\d{4})?\\b",
        #"\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b"#,
        "(?i)\\b(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tues|tue|wed|thurs|thur|thu|fri|sat|sun)\\b",
        #"(?i)\b(?:LEC|TUT|PRA|LAB|SEM)\d{4}\b"#,
    ]
    for p in patterns { s = replace(p, in: s) }
    // Glued day codes (MWF, TTh), but not a section word like TUT: "Calc TUT" has to stay a tutorial.
    if let re = regex("(?i)(?<![A-Za-z])((?:Th|Tu|Sa|Su|[MTWRF]){2,})(?![A-Za-z])") {
        let ns = s as NSString
        var cut: [NSRange] = []
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: m.range(at: 1))
            if token.uppercased().range(of: #"^(?:TUT|LAB|LEC|PRA|SEM)\d*$"#, options: .regularExpression) != nil { continue }
            cut.append(m.range(at: 1))
        }
        for r in cut.reversed() {
            guard let span = Range(r, in: s) else { continue }
            s.replaceSubrange(span, with: " ")
        }
    }
    return s
}

private func titleWords(_ line: String) -> String {
    var s = scrub(line)
    s = replace(#"\b[A-Za-z][A-Za-z]{1,12}\s+[A-Z]?\d{2,4}[A-Z]?\b"#, in: s)
    s = replace(#"[|•·]"#, in: s)
    return s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
}

private func room(in line: String, course: String) -> String {
    var s = scrub(line)
    s = s.replacingOccurrences(of: course, with: " ")
    let letters = course.prefix { $0.isLetter }
    let digits = course.drop { $0.isLetter }
    if !letters.isEmpty && !digits.isEmpty {
        s = s.replacingOccurrences(of: "\(letters) \(digits)", with: " ")
    }
    let pattern = #"\b([A-Z][A-Za-z]{1,12})\s+([A-Z]?\d{2,4}[A-Z]?)\b"#
    guard let re = regex(pattern) else { return "" }
    let ns = s as NSString
    let skip = ["lecture", "tutorial", "practical", "practicle", "laboratory", "seminar", "workshop", "office", "lec", "tut", "pra", "lab", "sem"]
    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
        let building = ns.substring(with: m.range(at: 1))
        if monthNumber(building) != nil || skip.contains(building.lowercased()) { continue }
        return "\(building) \(ns.substring(with: m.range(at: 2)))"
    }
    return ""
}

private struct FoundMeeting {
    var course: String
    var kind: String
    var className: String
    var room: String
}

private func meeting(in line: String, nicknames: [Nickname], classes: [String: String]) -> FoundMeeting? {
    if meetingKind(in: line) == "skip" { return nil }
    if let code = courseCode(in: line, classes: classes) {
        let kind = meetingKind(in: line) ?? "lecture"
        let name = classes[code] ?? code
        if kind == "tutorial" && !nicknames.contains(where: { ($0.code == code || $0.className == name) && $0.tutorials }) {
            return nil
        }
        return FoundMeeting(course: code, kind: kind, className: name, room: room(in: line, course: code))
    }
    guard let m = classMeeting(title: titleWords(line), nicknames: nicknames) else { return nil }
    return FoundMeeting(course: m.course, kind: m.kind, className: m.className, room: room(in: line, course: m.course))
}

private func scheduleWindow(from start: Date, until lastDay: Date? = nil) -> (begin: Date, end: Date) {
    let cal = Calendar.current
    let day = cal.startOfDay(for: start)
    let begin = day.addingTimeInterval(-reminderUntil)
    var end = cal.date(byAdding: .day, value: 14, to: day) ?? day.addingTimeInterval(14 * 86_400)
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

/// Lines of a timetable: a date or weekday heading, then "14:00 MATH101 lecture Hall 1130". A weekday with no date
/// ("Monday", "MWF") is every such day in the next 14 days, stopping on `lastDay` when one is set.
private func parseLoose(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String], until lastDay: Date? = nil) -> [ClassSlot] {
    var carriedDay: Date?
    var carriedDays: [Int]?
    var out: [ClassSlot] = []
    for raw in normalizeSchedule(text).split(separator: "\n", omittingEmptySubsequences: false) {
        let line = String(raw).trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(">") { continue }
        let time = startTime(in: line)
        let date = explicitDate(in: line, from: start)
        let days = weekdayHits(line)
        if time == nil && meeting(in: line, nicknames: nicknames, classes: classes) == nil {
            if let date {
                carriedDay = date
                carriedDays = nil
            } else if let heading = weekdayHeading(line) {
                carriedDays = heading
                carriedDay = nil
            }
            continue
        }
        guard let time, let meet = meeting(in: line, nicknames: nicknames, classes: classes) else { continue }
        let when: [Date]
        if let date {
            when = [atTime(date, time)].compactMap { $0 }
        } else if !days.isEmpty {
            when = days.flatMap { occurrences(weekday: $0, time: time, from: start, until: lastDay) }
        } else if let carriedDay {
            when = [atTime(carriedDay, time)].compactMap { $0 }
        } else if let carriedDays {
            when = carriedDays.flatMap { occurrences(weekday: $0, time: time, from: start, until: lastDay) }
        } else {
            continue
        }
        for t in when {
            out.append(ClassSlot(start: t, course: meet.course, kind: meet.kind, room: meet.room, className: meet.className,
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
    guard let colon = line.firstIndex(of: ":") else { return (line.uppercased(), [:], "") }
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

private let icsFormattersLock = NSLock()
private var icsFormatters: [String: DateFormatter] = [:]

private func icsFormatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
    icsFormattersLock.lock()
    defer { icsFormattersLock.unlock() }
    let key = "\(zone.identifier) \(format)"
    if let kept = icsFormatters[key] { return kept }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = zone
    f.dateFormat = format
    icsFormatters[key] = f
    return f
}

private func parseICSTime(_ value: String, tzid: String?) -> Date? {
    var v = value.trimmingCharacters(in: .whitespaces)
    if v.count <= 8 { return nil } // an all-day date
    let utc = v.hasSuffix("Z")
    if utc { v.removeLast() }
    let tz: TimeZone
    if utc { tz = TimeZone(secondsFromGMT: 0) ?? .current }
    else if let tzid, let t = TimeZone(identifier: tzid) { tz = t }
    else { tz = .current }
    return icsFormatter(v.count >= 15 ? "yyyyMMdd'T'HHmmss" : "yyyyMMdd'T'HHmm", tz).date(from: v)
}

private func expandWeekly(start: Date, rule: String, from: Date, until lastDay: Date? = nil) -> [Date] {
    let cal = Calendar.current
    let w = scheduleWindow(from: from, until: lastDay)
    var parts: [String: String] = [:]
    for bit in rule.uppercased().split(separator: ";") {
        let kv = bit.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 { parts[kv[0]] = kv[1] }
    }
    guard parts["FREQ"] == nil || parts["FREQ"] == "WEEKLY" else { return [start] }
    let interval = max(1, Int(parts["INTERVAL"] ?? "") ?? 1)
    let countCap = min(60, Int(parts["COUNT"] ?? "") ?? 60)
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
    var out: [ClassSlot] = []
    let events = vocabEvents()
    for part in unfoldICS(text).components(separatedBy: "BEGIN:VEVENT").dropFirst() {
        let block = part.components(separatedBy: "END:VEVENT").first ?? part
        var summary = "", location = "", status = "", rrule = ""
        var when: Date?
        var until: Date?
        var ex: [Date] = []
        for raw in block.split(separator: "\n") {
            let p = splitICSProperty(String(raw))
            switch p.key {
            case "SUMMARY": summary = p.value
            case "LOCATION": location = p.value.replacingOccurrences(of: "\\", with: "")
            case "STATUS": status = p.value.uppercased()
            case "DTSTART": when = parseICSTime(p.value, tzid: p.params["TZID"])
            case "DTEND": until = parseICSTime(p.value, tzid: p.params["TZID"])
            case "RRULE": rrule = p.value
            case "EXDATE":
                for piece in p.value.split(separator: ",") {
                    if let d = parseICSTime(String(piece), tzid: p.params["TZID"]) { ex.append(d) }
                }
            default: break
            }
        }
        guard status != "CANCELLED", let when else { continue }
        let room = location.trimmingCharacters(in: .whitespaces)
        // ACORN titles are "CIV102H1 LEC0101": the course code and the section, not a vocab nickname.
        if let m = meeting(in: summary, nicknames: nicknames, classes: classes) {
            let dates = rrule.isEmpty ? [when] : expandWeekly(start: when, rule: rrule, from: start, until: lastDay)
            let length = until.map { $0.timeIntervalSince(when) }
            for d in dates where !ex.contains(where: { abs($0.timeIntervalSince(d)) < 90 }) {
                let end = length.flatMap { $0 > 0 ? d.addingTimeInterval($0) : nil }
                out.append(ClassSlot(start: d, course: m.course, kind: m.kind, room: room.isEmpty ? m.room : room, className: m.className, end: end))
            }
        } else if let slot = eventSlot(start: when, title: summary, room: room, events: events) {
            let dates = rrule.isEmpty ? [when] : expandWeekly(start: when, rule: rrule, from: start, until: nil)
            let length = until.map { $0.timeIntervalSince(when) }
            for d in dates where !ex.contains(where: { abs($0.timeIntervalSince(d)) < 90 }) {
                let end = length.flatMap { $0 > 0 ? d.addingTimeInterval($0) : nil }
                out.append(ClassSlot(start: d, course: slot.course, kind: "event", room: room, className: slot.className, end: end))
            }
        }
    }
    return out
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

private func column(_ header: [String], _ names: [String]) -> Int? {
    header.firstIndex { names.contains($0) }
}

private func parseCSV(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String]) -> [ClassSlot]? {
    let rows = csvTable(text)
    guard let header = rows.first, header.count >= 2 else { return nil }
    let keys = header.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
    guard let titleCol = column(keys, ["subject", "summary", "title", "course", "class", "name", "code"]) else { return nil }
    let dateCol = column(keys, ["start date", "date", "day"])
    let timeCol = column(keys, ["start time", "time"])
    let startCol = column(keys, ["start", "datetime", "start datetime"])
    let roomCol = column(keys, ["location", "room", "where"])
    let kindCol = column(keys, ["kind", "type"])
    let allDayCol = column(keys, ["all day event", "all day", "all-day"])
    func cell(_ row: [String], _ i: Int?) -> String {
        guard let i, i < row.count else { return "" }
        return row[i].trimmingCharacters(in: .whitespaces)
    }
    var out: [ClassSlot] = []
    let events = vocabEvents()
    for row in rows.dropFirst() {
        let allDay = cell(row, allDayCol).lowercased()
        if allDay == "true" || allDay == "yes" || allDay == "1" { continue }
        let title = cell(row, titleCol)
        let kindWord = cell(row, kindCol)
        let room = cell(row, roomCol)
        let whenText = [cell(row, dateCol), cell(row, timeCol), cell(row, startCol)].filter { !$0.isEmpty }.joined(separator: " ")
        guard let when = flexibleDate(whenText, from: start) else { continue }
        // The title is matched as a calendar title ("Calc TUT") before the looser line parser, so a section
        // word isn't mistaken for a weekday code.
        let titled = [title, kindWord].filter { !$0.isEmpty }.joined(separator: " ")
        if meetingKind(in: titled) == "skip" { continue }
        let meet: FoundMeeting
        if let m = classMeeting(title: titled, nicknames: nicknames) {
            meet = FoundMeeting(course: m.course, kind: m.kind, className: m.className, room: room)
        } else if let m = meeting(in: "\(titled) \(room)", nicknames: nicknames, classes: classes) {
            meet = m
        } else if let slot = eventSlot(start: when, title: titled, room: room, events: events) {
            out.append(slot)
            continue
        } else { continue }
        let where_ = meet.room.isEmpty ? room : meet.room
        out.append(ClassSlot(start: when, course: meet.course, kind: meet.kind, room: where_, className: meet.className,
                             end: slotEnd(on: when, range: whenText, start: when)))
    }
    return out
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
    var out: [ClassSlot] = []
    let events = vocabEvents()
    for e in items {
        let course = (e["course"] as? String) ?? (e["class"] as? String) ?? ""
        let kind = (e["kind"] as? String) ?? (e["type"] as? String) ?? ""
        let title = (e["title"] as? String) ?? (e["summary"] as? String) ?? ""
        let room = ((e["room"] as? String) ?? (e["location"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        let startText = (e["start"] as? String) ?? ""
        guard let when = flexibleDate(startText, from: start) else { continue }
        let line = "\(title) \(course) \(kind) \(room)"
        if let meet = meeting(in: line, nicknames: nicknames, classes: classes) {
            let endText = (e["end"] as? String) ?? ""
            let end = endText.isEmpty ? nil : flexibleDate(endText, from: start)
            out.append(ClassSlot(start: when, course: meet.course, kind: meet.kind,
                                 room: meet.room.isEmpty ? room : meet.room, className: meet.className, end: end))
        } else if let slot = eventSlot(start: when, title: title.isEmpty ? line : title, room: room, events: events) {
            out.append(slot)
        }
    }
    return out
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
    let bits: [Bit] = lines.map { line in
        let time = startTime(in: line).map { String(format: "%02d:%02d", $0.h, $0.m) } ?? ""
        let course = courseCode(in: line, classes: classes)
        return Bit(line: line, time: time, room: room(in: line, course: course ?? ""), course: course)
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

/// Whatever the file held, as the classes to remind about in the 14 days from `start`, or through `lastDay` if that is sooner.
/// A start of classes still ahead opens that window on the first day.
func parseUploadedSchedule(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String], boxes: [OcrBox] = [], image: CGImage? = nil, until lastDay: Date? = nil, since firstDay: Date? = nil) -> [ClassSlot] {
    let start = scheduleAnchor(start, start: firstDay)
    let body = normalizeSchedule(text)
    if !boxes.isEmpty, let lines = timetableLines(boxes, image: image) {
        let filled = fillMissingCourses(lines, classes: classes)
        let gridSlots = dedupe(inWindow(parseLoose(filled.joined(separator: "\n"), from: start, nicknames: nicknames, classes: classes, until: lastDay), from: start, until: lastDay))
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
    } else if let csv = parseCSV(plain, from: start, nicknames: nicknames, classes: classes) {
        parsed = csv
    } else {
        parsed = parseLoose(plain, from: start, nicknames: nicknames, classes: classes, until: lastDay)
    }
    // End of classes stops the lectures; a career fair after that day still counts, inside the 14 days.
    let lectures = inWindow(parsed.filter { !$0.isEvent }, from: start, until: lastDay)
    let events = inWindow(parsed.filter { $0.isEvent }, from: start, until: nil)
    return dedupe(lectures + events)
}

/// Classes for an upload. With no start of classes, a dated term that has not entered the next
/// 14 days is still found, so the import can open and the start can be set.
func uploadedScheduleSlots(_ text: String, from start: Date, nicknames: [Nickname], classes: [String: String], boxes: [OcrBox] = [], image: CGImage? = nil, until lastDay: Date? = nil, since firstDay: Date? = nil) -> [ClassSlot] {
    let slots = parseUploadedSchedule(text, from: start, nicknames: nicknames, classes: classes, boxes: boxes, image: image, until: lastDay, since: firstDay)
    if !slots.isEmpty || firstDay != nil { return slots }
    let cal = Calendar.current
    let from = scheduleAnchor(start, start: firstDay)
    if let lastDay, cal.startOfDay(for: from) > cal.startOfDay(for: lastDay) { return [] }
    for week in 1...26 {
        guard let later = cal.date(byAdding: .day, value: week * 7, to: from) else { break }
        if let lastDay, cal.startOfDay(for: later) > cal.startOfDay(for: lastDay) { break }
        let next = parseUploadedSchedule(text, from: later, nicknames: nicknames, classes: classes, boxes: boxes, image: image, until: lastDay)
        if !next.isEmpty { return next }
    }
    return []
}

/// The timetable lines to keep, so a weekly grid still parses after the image itself is gone.
func storedScheduleText(_ text: String, boxes: [OcrBox], from start: Date, nicknames: [Nickname], classes: [String: String], image: CGImage? = nil) -> String {
    if let lines = timetableLines(boxes, image: image) {
        let joined = fillMissingCourses(lines, classes: classes).joined(separator: "\n")
        if !parseLoose(joined, from: start, nicknames: nicknames, classes: classes).isEmpty { return joined }
    }
    return normalizeSchedule(text)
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

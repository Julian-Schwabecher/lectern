// Lectern.app: the Dock app and the menu bar recorder. The transcriber is inside the app
// (Contents/Resources/Pipeline). Launchd runs that copy. Build with app/build.sh.
import Cocoa
import AVFoundation
import Sparkle
import Darwin
import IOKit
import EventKit
import UniformTypeIdentifiers
import ServiceManagement

let home = FileManager.default.homeDirectoryForCurrentUser
let env = ProcessInfo.processInfo.environment
var meetingsDir = initialMeetingsDirectory()
var inbox = meetingsDir.appendingPathComponent("Inbox")
var transcripts = meetingsDir.appendingPathComponent("Transcripts")
var vocabDir = meetingsDir.appendingPathComponent("Vocab")
let logURL = home.appendingPathComponent("Library/Logs/meeting-transcriber.log")
/// The pipeline shipped in this app. TRANSCRIBER (a path to transcribe_meetings.py) overrides it.
let pipelineDir: URL = {
    if let t = env["TRANSCRIBER"], !t.isEmpty { return URL(fileURLWithPath: t).deletingLastPathComponent() }
    if let res = Bundle.main.resourceURL?.appendingPathComponent("Pipeline"),
       FileManager.default.fileExists(atPath: res.appendingPathComponent("transcribe_meetings.py").path) {
        return res
    }
    return Bundle.main.bundleURL.deletingLastPathComponent()
}()
let script = pipelineDir.appendingPathComponent("transcribe_meetings.py")

// MARK: record reminder
// A nudge to record a class that has just started. The schedule comes from your calendar, read at launch and every
// 6 h, 14 days ahead, and cached: the macOS Calendar app's calendars (EventKit: iCloud, Google, Exchange, whatever
// is added there), or, when GOOGLE_CALENDAR_MCP_DIR (default ~/.config/google-calendar-mcp) holds a Google Calendar
// MCP sign-in, Google Calendar's API directly. An event counts when its title is one of a class's `@match:` names
// ("Calc", "MATH101": a lecture), optionally followed by "Lecture"/"Lec", or by "Tut"/"Tutorial" (a tutorial, only for
// classes whose vocab file says `@remind: lectures, tutorials`); "Calc Lab", "Calc Office hours" and the like don't.
// If the calendar can't be read, the last schedule stays; with none yet and CANVAS_MCP_URL set, a course hub's MCP
// `class_schedule` tool is the fallback. An uploaded schedule (Open Lectern: a photo, PDF, .ics, .csv, .json or text)
// is used instead of the calendar until you choose Use calendar; its text is kept and read again every 6 h.
// Importing can set a start of classes and an end of classes. Reminders wait for the start and stop after the end.
// Clear schedule forgets the upload and the class times until the next upload or Use calendar.
// A one-off recording (a career fair, a guest talk) is filed in its own folder, not as a class.
// After that, a calendar title that names it gets the same reminder.
// Mac: from 10 (a setting) to 17 min after the class's start, if the Mac is in use
// (input in the last 2 min, lid open, screen unlocked) and nothing is recording, a banner asks to record it; Record
// records under the class's vocab name. The banner is the app's own: macOS refuses system notifications to an ad-hoc
// signed app.
let canvasURL: URL? = env["CANVAS_MCP_URL"].flatMap { $0.isEmpty ? nil : URL(string: $0) }
// Settings, from the status window. The reminder window is in seconds after the class's calendar start.
moveSettingsFromOldID()
registerLecternDefaults()
var reminderFrom: TimeInterval { TimeInterval(UserDefaults.standard.integer(forKey: "reminderMinutes") * 60) }
var reminderUntil: TimeInterval { reminderFrom + 420 }
let idleLimit: TimeInterval = 120

struct ClassSlot: Codable, Equatable {
    let start: Date
    let course: String      // MATH101
    let kind: String        // lecture | tutorial | event
    let room: String
    let className: String   // the vocab class the recording is named after: Calculus; for an event, the event's name
    var end: Date? = nil    // calendar or timetable end, when the source had one
    var key: String { "\(course) \(kind) \(stamp(start, "yyyy-MM-dd HH:mm"))" }
    var isEvent: Bool { kind == "event" }
    /// What the reminder asks about: "MATH101 lecture, Hall 1130 (Thu Oct 22 14:00)".
    var label: String {
        if isEvent { return "\(className)\(room.isEmpty ? "" : ", \(room)") (\(stamp(start, "EEE MMM d HH:mm")))" }
        return "\(course) \(kind)\(room.isEmpty ? "" : ", \(room)") (\(stamp(start, "EEE MMM d HH:mm")))"
    }
}

func stamp(_ d: Date, _ format: String) -> String {
    stampFormatter(format).string(from: d)
}

/// The calendar for every date Lectern reads or works out: Gregorian, as the timetables and the names of the files are,
/// in the time zone and with the first weekday of this Mac. With the Buddhist calendar of Thailand, `Calendar.current` takes
/// 2026 for the year 1483.
var localCalendar: Calendar {
    let mine = Calendar.current
    if mine.identifier == .gregorian { return mine }
    var cal = Calendar(identifier: .gregorian)
    cal.locale = mine.locale
    cal.timeZone = mine.timeZone
    cal.firstWeekday = mine.firstWeekday
    return cal
}

/// A course code: letters then digits ("MATH101", "MATH 101", "CS110A").
func isCourseCode(_ t: String) -> Bool {
    t.range(of: #"^[A-Z]{2,5} ?\d{2,4}[A-Z]?\d?$"#, options: .regularExpression) != nil
}

/// A course code with one digit: "MATH1", "MATH 1A", "CHEM 1AL". Many other words stand before one ("WEEK 1", "CALC 1"), so who asks
/// has to rule those out.
func isOneDigitCourseCode(_ t: String) -> Bool {
    t.range(of: #"^[A-Z]{2,8} ?[1-9][A-Z]{0,2}$"#, options: .regularExpression) != nil
}

/// A course code that begins with a number and keeps its dot or dash: "18.06", "21M.301", "6.S081", "15-112". A time, a date, a room
/// and a number of credits can be written like one, so who asks has to rule those out.
func isNumberCourseCode(_ t: String) -> Bool {
    t.range(of: #"^(?:[1-9]\d?[A-Z]{0,3}\.(?:\d{2,4}|[A-Z]{1,2}\d{2,3})[A-Z]{0,2}|\d{2}-\d{3}[A-Z]?)$"#, options: .regularExpression) != nil
}

/// Names Record for class can offer: timetable or vocab classes, not Canvas hubs,
/// orientation modules, or titles too long to scan in the status menu.
func isRecordableClassName(_ raw: String) -> Bool {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty || name.count >= 100 { return false }
    let lower = name.lowercased()
    if lower == "hub" || lower.hasSuffix(" hub") || lower.contains(" hub ") { return false }
    if lower.contains("orientation") { return false }
    if lower.contains("preparatory program") { return false }
    if lower.contains("education module") { return false }
    return true
}

/// The lines of a word list. A file saved on Windows ends its lines with a return and a line feed, which Swift takes for one
/// character that is not "\n", and it can begin with a byte order mark.
func listLines(_ text: String) -> [Substring] {
    (text.hasPrefix("\u{FEFF}") ? text.dropFirst() : text[...]).split(whereSeparator: \.isNewline)
}

/// The vocab file's `@remind:` line asks for tutorials too ("@remind: lectures, tutorials").
func remindsTutorials(_ text: String) -> Bool {
    listLines(text).contains { $0.lowercased().hasPrefix("@remind:") && $0.lowercased().contains("tutorial") }
}

/// Classes (and their course codes) whose tutorials get a reminder as well as their lectures.
func tutorialClasses(_ dir: URL = vocabDir) -> Set<String> {
    var out: Set<String> = []
    for n in vocabNicknames(dir) where n.tutorials { out.insert(n.className); if !n.code.isEmpty { out.insert(n.code) } }
    return out
}

/// A vocab file with `@noclass` is a folder of recordings that isn't a course.
func vocabIsNoClass(_ text: String) -> Bool {
    listLines(text).contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "@noclass" }
}

/// The line of a word list with the names of its class. Somebody can have typed `@Match:`, which the engine and Windows take too.
func matchLine(_ text: String) -> Substring? { listLines(text).first { $0.lowercased().hasPrefix("@match:") } }

/// Course code → the vocab class whose `@match:` names it (MATH101 → Calculus). "MATH 1A" can also be the name of the file.
func vocabClasses(_ dir: URL = vocabDir) -> [String: String] {
    var out: [String: String] = [:]
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".txt") && !f.hasPrefix("_") {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8),
              !vocabIsNoClass(text) else { continue }
        let name = String(f.dropLast(4))
        if isOneDigitCourseCode(name), case let code = name.replacingOccurrences(of: " ", with: ""), out[code] == nil { out[code] = name }
        guard let line = matchLine(text) else { continue }
        for token in line.dropFirst(7).split(separator: ",") {
            var t = token.trimmingCharacters(in: .whitespaces)
            // As it is written: "Calc 1" is a name, and no course CALC1.
            if isOneDigitCourseCode(t) || isNumberCourseCode(t) { for code in [t, t.replacingOccurrences(of: " ", with: "")] { out[code] = name } }
            if t.range(of: "^[A-Z][a-z]", options: .regularExpression) != nil { t = t.uppercased() }   // Math 101
            // A timetable's codes are read in one piece, so MATH 101 is found as MATH101 too.
            if isCourseCode(t) { for code in [t, t.replacingOccurrences(of: " ", with: "")] { out[code] = name } }
        }
    }
    return out
}

/// class_schedule's text ("## Thu Oct 22 (today)", then "- 14:00–15:00 · class · MATH101 lecture LEC0101 · Calculus I ·
/// Hall 1130") → the classes to remind about: every lecture, and tutorials of classes with `@remind: lectures, tutorials`.
func parseSchedule(_ text: String, from start: Date, classes: [String: String], tutorials: Set<String> = tutorialClasses()) -> [ClassSlot] {
    let cal = localCalendar
    let year = cal.component(.year, from: start)
    let md = DateFormatter(); md.locale = Locale(identifier: "en_US_POSIX"); md.dateFormat = "MMM d yyyy"
    var day: Date?
    var out: [ClassSlot] = []
    for raw in text.split(separator: "\n") {
        let line = String(raw)
        if line.hasPrefix("## ") {
            // "## Thu Oct 22 (today)" → Oct 22 of the start's year (the next year if that is well before the start)
            let words = line.dropFirst(3).split(separator: " ")
            guard words.count >= 3, var d = md.date(from: "\(words[1]) \(words[2]) \(year)") else { day = nil; continue }
            if d < start.addingTimeInterval(-7 * 86_400), let next = cal.date(byAdding: .year, value: 1, to: d) { d = next }
            day = d
            continue
        }
        guard let day, line.hasPrefix("- ") else { continue }
        let parts = line.dropFirst(2).components(separatedBy: " · ")
        guard parts.count >= 3, parts[1] == "class" else { continue }
        let who = parts[2].split(separator: " ")
        guard who.count >= 2 else { continue }
        let course = String(who[0]), kind = String(who[1])
        guard kind == "lecture" || (kind == "tutorial" && (tutorials.contains(course) || tutorials.contains(classes[course] ?? course))) else { continue }
        let hm = parts[0].prefix(5).split(separator: ":").compactMap { Int($0) }
        guard hm.count == 2, let t = cal.date(bySettingHour: hm[0], minute: hm[1], second: 0, of: day) else { continue }
        out.append(ClassSlot(start: t, course: course, kind: kind, room: parts.count >= 5 ? parts[4] : "",
                             className: classes[course] ?? course, end: slotEnd(on: day, range: parts[0], start: t)))
    }
    return out
}

/// The vocab classes' `@match:` words with their class, course code and whether tutorials count:
/// ("Calc", "Calculus", "MATH101", true), longest first. A class whose list has only "18.06" or "MATH 1A" goes by its name, as it did
/// before those were read as codes: vocabClasses knows it by them.
private let vocabNickCacheLock = NSLock()
private var vocabNickCache: [String: (stamp: Date, value: [(word: String, className: String, code: String, tutorials: Bool)])] = [:]

func vocabDirStamp(_ dir: URL) -> Date {
    var latest = FileStamp(dir)?.modified ?? .distantPast
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".txt") {
        if let d = FileStamp(dir.appendingPathComponent(f))?.modified, d > latest { latest = d }
    }
    return latest
}

func vocabNicknames(_ dir: URL = vocabDir) -> [(word: String, className: String, code: String, tutorials: Bool)] {
    let stamp = vocabDirStamp(dir)
    vocabNickCacheLock.lock()
    if let hit = vocabNickCache[dir.path], hit.stamp == stamp {
        vocabNickCacheLock.unlock()
        return hit.value
    }
    vocabNickCacheLock.unlock()
    var out: [(word: String, className: String, code: String, tutorials: Bool)] = []
    var whole = true   // a list that iCloud could not bring has the same date when it can, so what is without it is not kept
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".txt") && !f.hasPrefix("_") {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) else { whole = false; continue }
        guard !vocabIsNoClass(text),
              let line = matchLine(text) else { continue }
        let words = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let code = words.first { isCourseCode($0) } ?? ""
        let tut = remindsTutorials(text)
        for w in words { out.append((w, String(f.dropLast(4)), code, tut)) }
    }
    let value = out.sorted { $0.word.count > $1.word.count }
    guard whole else { return value }
    vocabNickCacheLock.lock()
    vocabNickCache[dir.path] = (stamp, value)
    vocabNickCacheLock.unlock()
    return value
}

typealias EventAlias = (word: String, eventName: String)

/// One-off events already recorded, or given a `Vocab/<name>.txt` with `@noclass`. The file name and
/// each `@match:` word can appear on the calendar ("Career Fair", "Fall Career Fair").
func vocabEvents(_ dir: URL = vocabDir) -> [EventAlias] {
    var out: [EventAlias] = []
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".txt") && !f.hasPrefix("_") {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8),
              vocabIsNoClass(text) else { continue }
        let name = String(f.dropLast(4))
        var words = [name]
        if let line = matchLine(text) {
            words += line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        for w in words where !out.contains(where: { $0.word.compare(w, options: .caseInsensitive) == .orderedSame && $0.eventName == name }) {
            out.append((w, name))
        }
    }
    return out.sorted { $0.word.count > $1.word.count }
}

/// A calendar title that is a known event, or that event's name followed by more words.
func eventMeeting(title: String, events: [EventAlias] = vocabEvents()) -> String? {
    let folded = title.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
    guard !folded.isEmpty else { return nil }
    let lower = folded.lowercased()
    return events.first { e in
        let w = e.word.lowercased()
        return lower == w || lower.hasPrefix(w + " ") || lower.hasPrefix(w + ",") || lower.hasPrefix(w + ":")
    }?.eventName
}

func eventSlot(start: Date, title: String, room: String, events: [EventAlias] = vocabEvents()) -> ClassSlot? {
    guard let name = eventMeeting(title: title, events: events) else { return nil }
    return ClassSlot(start: start, course: name, kind: "event", room: room, className: name)
}

/// Names a recording can be filed under as a class: vocab courses, their `@match:` words, and the schedule.
func classFolderNames(_ dir: URL = vocabDir) -> Set<String> {
    var out: Set<String> = []
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".txt") && !f.hasPrefix("_") {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8), !vocabIsNoClass(text) else { continue }
        out.insert(String(f.dropLast(4)))
    }
    for n in vocabNicknames(dir) { out.insert(n.word); out.insert(n.className); if !n.code.isEmpty { out.insert(n.code) } }
    return out
}

func isClassFolderName(_ name: String, dir: URL = vocabDir) -> Bool {
    classFolderNames(dir).contains { $0.compare(name, options: .caseInsensitive) == .orderedSame }
}

/// Folder name for a one-off event: no path separators, nothing hidden.
func safeEventName(_ raw: String) -> String {
    var s = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    while s.hasPrefix(".") { s.removeFirst() }
    return s
}

/// Known events: `@noclass` word lists, and transcript folders that aren't a class.
func knownEventNames() -> [String] {
    var names = Set(vocabEvents().map(\.eventName))
    let fm = FileManager.default
    for folder in [transcripts, inbox] {
        for n in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !n.hasPrefix(".") {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: folder.appendingPathComponent(n).path, isDirectory: &isDir), isDir.boolValue else { continue }
            if !isClassFolderName(n) { names.insert(n) }
        }
    }
    return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

/// First recording of an event writes `Vocab/<name>.txt` with `@noclass`, so later files with that
/// name stay in the folder and the calendar can ask to record it.
func ensureEventVocab(_ name: String) {
    let url = vocabDir.appendingPathComponent("\(name).txt")
    if FileManager.default.fileExists(atPath: url.path) { return }
    try? FileManager.default.createDirectory(at: vocabDir, withIntermediateDirectories: true)
    try? "@noclass\n@match: \(name)\n".write(to: url, atomically: true, encoding: .utf8)
}

/// Recordings with one of these names are in the folder of another class. Someone wrote a list for Calculus without the
/// timetable's MATH101 in it, and the pipeline sorted those by their time of the week, or by what was said. It still
/// does. A list for MATH101 would give them a second class, without the terms of the first. Another class of the `timetable`
/// is not that: one lecture of MATH101 that was sorted into PHYS101 by mistake is no reason to sort them all there.
private func isFiledElsewhere(_ names: [String], timetable: [String]) -> Bool {
    func files(_ folder: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
    let others = Set((names + timetable).map { $0.lowercased() })
    let classes = Set(classFolderNames().map { $0.lowercased() }).subtracting(others)
    let any = names.map(NSRegularExpression.escapedPattern).joined(separator: "|")
    return ["Processed", "Transcripts"].map(meetingsDir.appendingPathComponent).contains { shelf in
        files(shelf).filter { classes.contains($0.lowercased()) }.contains { folder in
            // "2026-12-15 09.43 MATH101.m4a", and its transcript "2026-12-15 09.43 Calculus MATH101.md".
            let title = #"^\d{4}-\d\d-\d\d \d\d\.\d\d (\#(NSRegularExpression.escapedPattern(for: folder)) )?(\#(any))(?![A-Za-z0-9])"#
            return files(shelf.appendingPathComponent(folder)).contains { $0.range(of: title, options: [.regularExpression, .caseInsensitive]) != nil }
        }
    }
}

/// The first recording of a class on the timetable writes `Vocab/<class>.txt`. Without it nothing says that folder
/// is a course, so the transcript stays unsorted and gets no lecture number. Names to listen for can be added to it.
/// No comment in it: the pipeline takes the first one as the description of the class.
/// True when there is none, because the lectures of this class are filed under another one.
func ensureClassVocab(_ name: String, course: String?, timetable: [String]) -> Bool {
    let url = vocabDir.appendingPathComponent("\(name).txt")
    guard sanitizedClassName(name) == name, !isClassFolderName(name), !FileManager.default.fileExists(atPath: url.path) else { return false }
    var words = [name]
    if let course, !course.isEmpty, !course.contains(","), course.caseInsensitiveCompare(name) != .orderedSame { words.append(course) }
    if isFiledElsewhere(words, timetable: timetable) { return true }
    try? FileManager.default.createDirectory(at: vocabDir, withIntermediateDirectories: true)
    try? "@match: \(words.joined(separator: ", "))\n".write(to: url, atomically: true, encoding: .utf8)
    return false
}

/// Calendar events (Google's API items, or EventKit's events in the same shape: summary, location, status,
/// start.dateTime) → the classes to remind about. A title that is a nickname alone, or plus "Lecture"/"Lec", is a
/// lecture; the nickname plus "Tut"/"Tutorial" a tutorial (kept only for classes with `@remind: lectures, tutorials`);
/// anything else ("CS Lab", "Calc Office hours"), all-day and cancelled events aren't. A title that names a
/// known one-off event (`@noclass`) is kept as that event.
func calendarSlots(_ items: [[String: Any]], nicknames: [(word: String, className: String, code: String, tutorials: Bool)]) -> [ClassSlot] {
    let iso = ISO8601DateFormatter()
    let events = vocabEvents()
    var out: [ClassSlot] = []
    for e in items {
        guard (e["status"] as? String) != "cancelled",
              let title = (e["summary"] as? String)?.trimmingCharacters(in: .whitespaces),
              let startText = (e["start"] as? [String: Any])?["dateTime"] as? String,
              let start = iso.date(from: startText) else { continue }
        let room = ((e["location"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        let end = ((e["end"] as? [String: Any])?["dateTime"] as? String).flatMap { iso.date(from: $0) }
        if let m = classMeeting(title: title, nicknames: nicknames) {
            out.append(ClassSlot(start: start, course: m.course, kind: m.kind, room: room, className: m.className, end: end))
        } else if var slot = eventSlot(start: start, title: title, room: room, events: events) {
            slot.end = end
            out.append(slot)
        }
    }
    return out.sorted { $0.start < $1.start }
}

/// Whether macOS refuses to let Lectern read the calendar, as it last said. Asking can wait for a service of macOS for more than half a
/// second, so that is never done on the main thread. Until the first answer nothing is refused.
final class CalendarAnswer {
    private(set) var refused = false
    private var asking = false

    /// On the main thread. `changed` is called there too, when the answer is another one.
    func renew(changed: @escaping () -> Void) {
        guard !asking else { return }
        asking = true
        DispatchQueue.global(qos: .utility).async {
            let now = Self.ask()
            DispatchQueue.main.async {
                self.asking = false
                guard now != self.refused else { return }
                self.refused = now
                changed()
            }
        }
    }

    /// LECTERN_TEST_CALENDAR_ACCESS=<file>: a file that says refused stands in for macOS. Who asked is noted beside it.
    private static func ask() -> Bool {
        if let file = env["LECTERN_TEST_CALENDAR_ACCESS"] {
            let before = (try? String(contentsOfFile: file + ".asked", encoding: .utf8)) ?? ""
            try? (before + (Thread.isMainThread ? "main\n" : "behind\n")).write(toFile: file + ".asked", atomically: true, encoding: .utf8)
            return (try? String(contentsOfFile: file, encoding: .utf8))?.hasPrefix("refused") == true
        }
        return ![.notDetermined, .fullAccess].contains(EKEventStore.authorizationStatus(for: .event))
    }
}

/// The Google Calendar MCP's sign-in: its OAuth client (gcp-oauth.keys.json) and refresh token (tokens.json).
/// Lectern reads them and writes nothing back.
let googleCalendarDir = URL(fileURLWithPath: env["GOOGLE_CALENDAR_MCP_DIR"] ?? home.appendingPathComponent(".config/google-calendar-mcp").path)
/// A Google Calendar MCP sign-in is there: read Google directly instead of the Calendar app's calendars.
var useGoogleCalendar: Bool { FileManager.default.fileExists(atPath: googleCalendarDir.appendingPathComponent("tokens.json").path) }

/// The next `days` of every calendar in the macOS Calendar app (EventKit), as Google-style items for calendarSlots.
/// The first call asks for calendar access.
func eventKitEvents(from start: Date, days: Int, lookbackDays: Int = 0) async throws -> [[String: Any]] {
    let store = EKEventStore()
    let granted: Bool
    if env["LECTERN_TEST_CALENDAR"] == "refused" { granted = false }
    else if #available(macOS 14.0, *) { granted = try await store.requestFullAccessToEvents() }
    else { granted = try await store.requestAccess(to: .event) }
    guard granted else {
        throw NSError(domain: "calendar", code: 4, userInfo: [NSLocalizedDescriptionKey:
            "no access to Calendar: allow it in System Settings → Privacy & Security → Calendars"])
    }
    let lookback = Double(max(0, lookbackDays)) * 86_400
    let pred = store.predicateForEvents(withStart: start.addingTimeInterval(-reminderUntil - lookback),
                                        end: start.addingTimeInterval(Double(days) * 86_400), calendars: nil)
    let iso = ISO8601DateFormatter()
    return store.events(matching: pred).filter { !$0.isAllDay }.map { e in
        ["summary": e.title ?? "", "location": e.location ?? "", "status": e.status == .canceled ? "cancelled" : "confirmed",
         "start": ["dateTime": iso.string(from: e.startDate)],
         "end": ["dateTime": iso.string(from: e.endDate)]]
    }
}

/// The next `days` of the primary Google Calendar, one item per occurrence, with Lectern's own sign-in or the MCP's.
func googleCalendarEvents(from start: Date, days: Int, workDir: URL, lookbackDays: Int = 0) async throws -> [[String: Any]] {
    let access = try await googleAccessToken(workDir: workDir)
    let iso = ISO8601DateFormatter()
    var q = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
    let query = [URLQueryItem(name: "singleEvents", value: "true"), URLQueryItem(name: "orderBy", value: "startTime"),
                    URLQueryItem(name: "maxResults", value: "250"),
                    URLQueryItem(name: "timeMin", value: iso.string(from: start.addingTimeInterval(-reminderUntil - Double(max(0, lookbackDays)) * 86_400))),
                    URLQueryItem(name: "timeMax", value: iso.string(from: start.addingTimeInterval(Double(days) * 86_400)))]
    // Oldest first, so the coming classes are on the last page of a busy calendar.
    var items: [[String: Any]] = []
    var page = ""
    for _ in 0..<20 {
        q.queryItems = query + (page.isEmpty ? [] : [URLQueryItem(name: "pageToken", value: page)])
        var r = URLRequest(url: q.url!, timeoutInterval: 30)
        r.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: r)
        let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let found = reply?["items"] as? [[String: Any]] else {
            throw NSError(domain: "calendar", code: 3, userInfo: [NSLocalizedDescriptionKey: "no events in Google's reply (\(String(data: data, encoding: .utf8)?.prefix(120) ?? ""))"])
        }
        items += found
        page = reply?["nextPageToken"] as? String ?? ""
        if page.isEmpty { break }
    }
    return items
}

/// Every minute of each reminder window → the class's label (the self-test checks the windows with it).
func reminderWindows(_ slots: [ClassSlot]) -> [String: String] {
    var t: [String: String] = [:]
    for s in slots {
        var m = s.start.addingTimeInterval(reminderFrom)
        while m <= s.start.addingTimeInterval(reminderUntil) {
            t[stamp(m, "yyyy-MM-dd HH:mm")] = s.label
            m = m.addingTimeInterval(60)
        }
    }
    return t
}

/// One tool call to a course hub's MCP endpoint (CANVAS_MCP_URL; stateless HTTP: initialize, then the call).
func canvasTool(_ name: String, _ args: [String: Any]) async throws -> String {
    guard let canvasURL else { throw NSError(domain: "canvas", code: 2, userInfo: [NSLocalizedDescriptionKey: "CANVAS_MCP_URL is not set"]) }
    func post(_ body: [String: Any]) async throws -> Data {
        var r = URLRequest(url: canvasURL, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await URLSession.shared.data(for: r).0
    }
    _ = try await post(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                        "params": ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "Lectern", "version": "1"]]])
    var data = try await post(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": name, "arguments": args]])
    if let s = String(data: data, encoding: .utf8), let line = s.split(separator: "\n").first(where: { $0.hasPrefix("data:") }) {
        data = Data(line.dropFirst(5).utf8)   // an event-stream reply
    }
    guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let result = j["result"] as? [String: Any], let content = result["content"] as? [[String: Any]],
          let text = content.first?["text"] as? String else {
        throw NSError(domain: "canvas", code: 1, userInfo: [NSLocalizedDescriptionKey: "no text in the \(name) reply"])
    }
    return text
}

func appendLog(_ line: String) {
    let s = "\(stamp(Date(), "yyyy-MM-dd HH:mm:ss")) \(line)\n"
    if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(Data(s.utf8)); try? h.close() }
}

// MARK: status window
// The window shows what the pipeline already records: health from watchdog.sh --dry-run (the same check that notifies), what waits
// from the status file the fast pass writes and the job records of the GPU host, the newest lectures from Transcripts/.
let cachesDir = URL(fileURLWithPath: env["CACHES_DIR"] ?? home.appendingPathComponent("Library/Caches").path)
let launchAgentsDir = URL(fileURLWithPath: env["LAUNCH_AGENTS_DIR"] ?? home.appendingPathComponent("Library/LaunchAgents").path)

struct PipelineStatus {
    struct Lecture {
        let when: String        // Wed Nov 4, 17:14
        let title: String       // CS – Recursion
        let detail: String      // Audio good
        let rating: String?     // good | fair | poor; nil while a fast draft
        let transcript: URL
        let notes: URL?
        let json: URL
        let cls: String
        let audio: URL?
        let spoken: String      // turn text, for Lectures search
        /// The accurate pass wrote it (Final); otherwise it is the fast pass's draft (Draft).
        var isFinal = false
        var start: Date?        // from the file's name
        var seconds: Double?    // how long the recording is
    }
    /// One Inbox recording or one draft still waiting for the accurate pass.
    struct Waiting {
        let name: String
        let when: Date?
        let seconds: Double?
    }
    /// A file in Failed, and why it is there.
    struct Failed {
        let file: URL
        /// Empty for one that failed before Lectern kept the reason, or that somebody put there.
        let reason: String
        static let job = ".lectern-import.json"
        /// An import of a transcript without sound. It goes by the name Lectern noted for it.
        var isImport: Bool { file.lastPathComponent.hasSuffix(Self.job) }
        var name: String { isImport ? String(file.lastPathComponent.dropLast(Self.job.count)) : file.lastPathComponent }
    }
    /// The lecture a pass is on, from meeting-transcriber.job (draft) or meeting-transcriber-nightly.job.
    struct CurrentJob {
        let kind: String        // draft | accurate
        let name: String
        let started: Date?
        let stage: String
        let detail: String
        let stages: [String]
    }
    /// One accurate-pass job already sent to the GPU host.
    struct RemoteJob {
        let name: String
        let sent: Date?
        let failed: Bool
    }
    /// The last draft that finished, from meeting-transcriber.ready.
    struct ReadyDraft {
        let name: String
        let title: String
        let transcript: URL?
        let failed: String?
        let finished: Date
    }
    var health: [String] = []   // ["All good."] or the problems
    var inbox = 0, drafts = 0, jobs = 0
    var inboxItems: [Waiting] = []
    var draftItems: [Waiting] = []
    var failed: [Failed] = []
    var hostDown = false
    var host = ""               // ACCURATE_HOST of the nightly agent; empty = this Mac overnight
    /// When the accurate pass last worked on a draft or was run by hand.
    var lastRun: Date?
    var lectures: [Lecture] = []
    /// The draft pass and the accurate pass can run at the same time; the draft comes first.
    var currentJobs: [CurrentJob] = []
    var currentJob: CurrentJob? { currentJobs.first }
    var remoteJobs: [RemoteJob] = []
    var readyDraft: ReadyDraft?
    var fastRunning = false
    var accurateRunning = false
    var accurateOpening = false     // it runs, and macOS may still be asking about the folder
    var allGood: Bool { health == ["All good."] }
}

/// Audio and video the Inbox already transcribes. A drop of one of these is a recording, not a schedule.
let recordingFileExts: Set<String> = [
    "m4a", "mp3", "wav", "caf", "aac", "aiff", "aif", "flac", "ogg",
    "opus", "webm", "mp4", "mov", "3gp", "amr", "wma", "mka", "qta",
]

func isRecordingFile(_ url: URL) -> Bool {
    recordingFileExts.contains(url.pathExtension.lowercased())
}

func launchAgentEnv(_ agent: String, _ key: String) -> String {
    let plist = launchAgentsDir.appendingPathComponent("com.\(NSUserName()).\(agent).plist")
    let d = NSDictionary(contentsOf: plist) as? [String: Any]
    return (d?["EnvironmentVariables"] as? [String: Any])?[key] as? String ?? ""
}

/// The GPU host the installed nightly agent hands the accurate pass to, if any.
func accurateHost() -> String { launchAgentEnv("meeting-transcriber.nightly", "ACCURATE_HOST") }

// MARK: model choice
// The catalogue is models.json next to transcribe_meetings.py (the same file models.py reads).
// The choice is a small JSON file the next pipeline run picks up; nothing is written until a menu changes.

struct ModelOption: Decodable {
    let id: String
    let menu: String
    let name: String
    let blurb: String
    let ramGB: Double
    let vramGB: Double?
    let diskMB: Int?
    let mlx: String?
    let cuda: String?
    let minMacOS: Int?
    /// The set in ModelCatalog.languages that this model writes. A model without one was made for English.
    let languages: String?
    /// Which machine this option is for, shown on the menu.
    let forHardware: String?
    enum CodingKeys: String, CodingKey {
        case id, menu, name, blurb, mlx, cuda, languages
        case ramGB = "ram_gb"
        case vramGB = "vram_gb"
        case diskMB = "disk_mb"
        case minMacOS = "min_macos"
        case forHardware = "for"
    }
}

struct HardwareLevel: Decodable {
    let id: String
    let label: String
    let memoryGB: Int?
    let fast: String
    let accurate: String
    enum CodingKeys: String, CodingKey {
        case id, label, fast, accurate
        case memoryGB = "memory_gb"
    }
}

struct ModelCatalog: Decodable {
    let defaultFast: String
    let defaultAccurate: String
    let fast: [ModelOption]
    let accurate: [ModelOption]
    let levels: [HardwareLevel]
    let text: [ModelOption]?
    /// Language codes, in the sets that `ModelOption.languages` names.
    var languages: [String: [String]]? = nil
    /// The models of an Intel Mac, which has another engine and one pass.
    var intel: IntelModels? = nil
    enum CodingKeys: String, CodingKey {
        case defaultFast = "default_fast"
        case defaultAccurate = "default_accurate"
        case fast, accurate, levels, text, languages, intel
    }

    struct IntelModels: Decodable {
        let defaultFast: String
        let fast: [ModelOption]
        enum CodingKeys: String, CodingKey {
            case defaultFast = "default_fast"
            case fast
        }
    }

    /// What an Intel Mac can choose from. The accurate models are then only for a GPU host, and no size of Mac has one.
    func forIntel(host: String) -> ModelCatalog {
        let models = intel?.fast ?? fast.filter { ["cohere-nano", "v2"].contains($0.id) }
        return ModelCatalog(defaultFast: intel?.defaultFast ?? defaultFast, defaultAccurate: host.isEmpty ? "off" : defaultAccurate,
                            fast: models, accurate: accurate, levels: levels.filter { $0.memoryGB == nil }, text: text, languages: languages, intel: intel)
    }
}

func modelCatalogURL() -> URL {
    if let p = env["MODEL_CATALOG"] { return URL(fileURLWithPath: p) }
    return script.deletingLastPathComponent().appendingPathComponent("models.json")
}

func modelChoiceURL() -> URL {
    if let p = env["MODEL_CONFIG"] { return URL(fileURLWithPath: p) }
    return lecternSupportDir.appendingPathComponent("models.json")
}

func loadModelCatalog() -> ModelCatalog? {
    guard let data = try? Data(contentsOf: modelCatalogURL()) else { return nil }
    let catalog = try? JSONDecoder().decode(ModelCatalog.self, from: data)
    return intelMac ? catalog?.forIntel(host: accurateHost()) : catalog
}

func machineMemoryGB() -> Int {
    Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded())
}

func machineMacOSMajor() -> Int {
    ProcessInfo.processInfo.operatingSystemVersion.majorVersion
}

func machineChip() -> String {
    var size = 0
    guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 else { return "This Mac" }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0) == 0 else { return "This Mac" }
    let chip = String(cString: buf)
    return chip.isEmpty ? "This Mac" : chip
}

/// The name macOS has for this model, in its two parts: "MacBook Pro" and "14-inch, Nov 2023". A Mac Studio or a virtual Mac has no second part.
func machineName() -> (model: String, detail: String) {
    if let name = ProcessInfo.processInfo.environment["LECTERN_TEST_MAC_NAME"] { return splitMachineName(name) }
    let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
    guard entry != 0 else { return ("This Mac", "") }
    defer { IOObjectRelease(entry) }
    let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, nil, 0)?.takeRetainedValue() as? Data
    return splitMachineName(String(decoding: data ?? Data(), as: UTF8.self))
}

func splitMachineName(_ raw: String) -> (model: String, detail: String) {
    let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespaces))
    guard !name.isEmpty else { return ("This Mac", "") }
    guard name.hasSuffix(")"), let open = name.firstIndex(of: "(") else { return (name, "") }
    return (name[..<open].trimmingCharacters(in: .whitespaces), String(name[name.index(after: open)...].dropLast()))
}

/// "Golden Gate 27.3". A macOS newer than this list shows its number alone.
func machineMacOS() -> String {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    let names = [14: "Sonoma", 15: "Sequoia", 26: "Tahoe", 27: "Golden Gate"]
    return [names[v.majorVersion], "\(v.majorVersion).\(v.minorVersion)"].compactMap { $0 }.joined(separator: " ")
}

/// Free memory after the model is loaded. Under 4 GB left is too big for this Mac; under 6 GB is tight.
func modelRoom(ramGB: Double, memoryGB: Int) -> String {
    let free = Double(memoryGB) - ramGB
    if free < 4 { return "too big" }
    if free < 6 { return "tight" }
    return "fits"
}

func savedModelChoice() -> (fast: String, accurate: String, level: String?)? {
    guard let data = try? Data(contentsOf: modelChoiceURL()),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let fast = obj["fast"] as? String, let accurate = obj["accurate"] as? String else { return nil }
    // An older choice can name a model or a pass that an Intel Mac doesn't have.
    if intelMac { return (listedDraftModel(fast), accurateHost().isEmpty ? "off" : accurate, nil) }
    return (fast, accurate, obj["level"] as? String)
}

func writeModelChoice(fast: String, accurate: String, level: String?) {
    let url = modelChoiceURL()
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var obj: [String: String] = ["accurate": accurate, "fast": fast]
    if let level { obj["level"] = level }
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return }
    try? data.write(to: url, options: .atomic)
}

/// The Mac-memory row this machine belongs on: the largest listed size it meets.
func thisMacLevelId(_ levels: [HardwareLevel], gb: Int = machineMemoryGB()) -> String? {
    levels.filter { ($0.memoryGB ?? 0) > 0 && ($0.memoryGB ?? 0) <= gb }
        .max { ($0.memoryGB ?? 0) < ($1.memoryGB ?? 0) }?.id
}

/// Which hardware row matches a saved pair. An explicit level wins when it still fits those models.
func recommendedLevelId(fast: String, accurate: String, saved: String?) -> String? {
    guard let catalog = loadModelCatalog() else { return nil }
    if let saved, !saved.isEmpty,
       let level = catalog.levels.first(where: { $0.id == saved }),
       level.fast == fast, level.accurate == accurate {
        return saved
    }
    let matches = catalog.levels.filter { $0.fast == fast && $0.accurate == accurate }
    if let mac = thisMacLevelId(catalog.levels), matches.contains(where: { $0.id == mac }) { return mac }
    return matches.first?.id
}

struct DownloadedModel {
    let id: String
    let name: String
    let role: String
    let status: String
    let size: String
    let canRemove: Bool
    /// False for a naming model whose download was cut off.
    let isComplete: Bool
}

struct ModelInventory {
    let total: String
    let unused: String
    let unusedBytes: Int
    let items: [DownloadedModel]
    let error: String?
}

func modelsScript() -> URL {
    pipelineDir.appendingPathComponent("models.py")
}

func namerScript() -> URL {
    pipelineDir.appendingPathComponent("namer.py")
}

func namingConfigURL() -> URL {
    if let p = env["NAMING_CONFIG"] { return URL(fileURLWithPath: p) }
    return lecternSupportDir.appendingPathComponent("naming.json")
}

struct NamingScheme {
    var preset: String
    var tokens: [String]
}

let namingTokenLabels: [(String, String)] = [
    ("date", "Date"),
    ("time", "Time"),
    ("course_code", "Course code"),
    ("class", "Class name"),
    ("kind", "Lecture kind"),
    ("number", "Lecture number"),
    ("content", "Content"),
    ("content_2", "Content, 2 words"),
    ("content_3", "Content, 3 words"),
    ("content_4", "Content, 4 words"),
    ("sep_dash", "Dash"),
    ("sep_hyphen", "Hyphen"),
    ("sep_comma", "Comma"),
    ("sep_underscore", "Underscore"),
    ("sep_dot", "Period"),
    ("sep_space", "Space"),
    ("fmt_upper", "Uppercase next"),
    ("fmt_lower", "Lowercase next"),
]

let namingRepeatable: Set<String> = [
    "sep_dash", "sep_hyphen", "sep_comma", "sep_underscore", "sep_dot", "sep_space",
    "fmt_upper", "fmt_lower",
]

let namingTextPrefix = "text:"
let namingFieldIDs: Set<String> = [
    "date", "time", "course_code", "class", "kind", "number",
    "content", "content_2", "content_3", "content_4",
]
let currentNamingTokens = ["date", "text: ", "time", "text: ", "class", "text: – ", "content"]

func namingIsText(_ token: String) -> Bool { token.hasPrefix(namingTextPrefix) }
func namingTextValue(_ token: String) -> String { String(token.dropFirst(namingTextPrefix.count)) }
func namingTextToken(_ value: String) -> String { namingTextPrefix + value }

func namingCleanText(_ value: String) -> String {
    value.replacingOccurrences(of: "/", with: " ")
        .replacingOccurrences(of: ":", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
}

func namingIsSeparatorText(_ value: String) -> Bool {
    !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
        CharacterSet.whitespaces.contains(scalar) || "–—-,_.:".unicodeScalars.contains(scalar)
    }
}

func expandNamingTokensForEditor(_ tokens: [String]) -> [String] {
    var out: [String] = []
    for tid in tokens {
        if let sep = namingSeparators[tid] {
            out.append(namingTextToken(sep))
            continue
        }
        if namingFieldIDs.contains(tid), let last = out.last, namingFieldIDs.contains(last) {
            out.append(namingTextToken(" "))
        }
        out.append(tid)
    }
    return out
}

let namingSeparators: [String: String] = [
    "sep_dash": " – ",
    "sep_hyphen": "-",
    "sep_comma": ", ",
    "sep_underscore": "_",
    "sep_dot": ".",
    "sep_space": " ",
]

let namingPresets: [(String, String, [String]?)] = [
    ("current", "Current", nil),
    ("course-number", "Course and lecture number", ["date", "course_code", "number"]),
    ("short-topic", "Date, class, and 3-word topic", ["date", "class", "content_3"]),
    ("custom", "Custom", ["date", "class", "content_2"]),
]

func loadNamingScheme() -> NamingScheme {
    guard let data = try? Data(contentsOf: namingConfigURL()),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return NamingScheme(preset: "current", tokens: ["date", "class", "content_2"])
    }
    let preset = (obj["preset"] as? String).flatMap { id in namingPresets.contains(where: { $0.0 == id }) ? id : nil } ?? "current"
    var seen = Set<String>()
    let saved = (obj["tokens"] as? [String] ?? []).compactMap { id -> String? in
        if namingIsText(id) {
            let lit = namingCleanText(namingTextValue(id))
            return lit.isEmpty ? nil : namingTextToken(lit)
        }
        guard namingTokenLabels.contains(where: { $0.0 == id }) else { return nil }
        if namingRepeatable.contains(id) { return id }
        if seen.contains(id) { return nil }
        seen.insert(id)
        return id
    }
    let tokens: [String]
    if preset == "custom" {
        tokens = saved.isEmpty ? ["date", "class", "content_2"] : saved
    } else {
        tokens = namingPresets.first { $0.0 == preset }?.2 ?? []
    }
    return NamingScheme(preset: preset, tokens: tokens)
}

func saveNamingScheme(_ scheme: NamingScheme) {
    let url = namingConfigURL()
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var obj: [String: Any] = ["preset": scheme.preset]
    if scheme.preset == "custom" { obj["tokens"] = scheme.tokens }
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return }
    try? data.write(to: url, options: .atomic)
}

func namingPreview(_ tokens: [String]) -> String {
    let sample: [String: String] = [
        "date": "2026-10-19", "time": "15.28", "course_code": "MAT101", "class": "Calculus",
        "kind": "Lecture", "number": "04", "content": "Constant multiple rule",
        "content_2": "Constant multiple", "content_3": "Constant multiple rule",
        "content_4": "Constant multiple rule",
    ]
    var chunks: [(String, String)] = []
    var pendingFmt: String?
    for token in tokens {
        if namingIsText(token) {
            chunks.append(("glue", namingTextValue(token)))
            continue
        }
        if let sep = namingSeparators[token] {
            chunks.append(("glue", sep))
            continue
        }
        if token == "fmt_upper" || token == "fmt_lower" {
            pendingFmt = token
            continue
        }
        guard namingFieldIDs.contains(token) else { continue }
        var value = sample[token] ?? ""
        if value.isEmpty {
            if let last = chunks.last, last.0 == "glue", namingIsSeparatorText(last.1) {
                chunks.removeLast()
            }
            pendingFmt = nil
            continue
        }
        if pendingFmt == "fmt_upper" { value = value.uppercased() }
        if pendingFmt == "fmt_lower" { value = value.lowercased() }
        pendingFmt = nil
        chunks.append(("field", value))
    }
    while let first = chunks.first, first.0 == "glue", namingIsSeparatorText(first.1) {
        chunks.removeFirst()
    }
    while let last = chunks.last, last.0 == "glue", namingIsSeparatorText(last.1) {
        chunks.removeLast()
    }
    var parts: [String] = []
    var lastField = false
    for (kind, value) in chunks {
        if kind == "field" {
            if !parts.isEmpty && lastField {
                let prev = parts.joined()
                if let ch = prev.last, !ch.isWhitespace { parts.append(" ") }
            }
            parts.append(value)
            lastField = true
        } else {
            parts.append(value)
            lastField = false
        }
    }
    let name = parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? "2026-10-19 15.28 Calculus – Constant multiple rule" : name
}

/// Download or probe the on-device lecture namer. namer.py finds the Lectern venv.
func runNamer(_ args: [String]) -> (ok: Bool, output: String, error: String) {
    guard let py = pipelinePython() else { return (false, "", noPythonYet) }
    let script = namerScript()
    guard FileManager.default.fileExists(atPath: script.path) else {
        return (false, "", "namer.py is missing (\(script.path))")
    }
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: py)
    p.arguments = [script.path] + args
    var e = env
    e["LECTERN_SUPPORT"] = lecternSupportDir.path
    e["VENV_PYTHON"] = venvPython()
    e["PATH"] = pipelinePATH()
    e["FFMPEG"] = ffmpegBinary()
    e["HF_HUB_DISABLE_TELEMETRY"] = "1"
    p.environment = e
    p.standardOutput = out
    p.standardError = err
    do { try p.run() } catch { return (false, "", error.localizedDescription) }
    p.waitUntilExit()
    let output = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if p.terminationStatus != 0 {
        return (false, output, errText.isEmpty ? "namer.py exited \(p.terminationStatus)" : errText)
    }
    return (true, output, "")
}

/// Run models.py (inventory, remove, prune). Cache folders follow FLUIDAUDIO_MODELS and the Hugging Face hub env.
func runModelsPy(_ args: [String]) -> (ok: Bool, json: [String: Any]?, error: String) {
    guard let py = pipelinePython() else { return (false, nil, noPythonYet) }
    let script = modelsScript()
    guard FileManager.default.fileExists(atPath: script.path) else {
        return (false, nil, "models.py is missing (\(script.path))")
    }
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: py)
    p.arguments = [script.path] + args
    var e = env
    e["MODEL_CATALOG"] = modelCatalogURL().path
    e["MODEL_CONFIG"] = modelChoiceURL().path
    e["PATH"] = pipelinePATH()
    p.environment = e
    p.standardOutput = out
    p.standardError = err
    do { try p.run() } catch { return (false, nil, error.localizedDescription) }
    p.waitUntilExit()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if p.terminationStatus != 0 {
        return (false, nil, errText.isEmpty ? "models.py exited \(p.terminationStatus)" : errText)
    }
    let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    return (true, obj, "")
}

func currentDiarizer() -> String {
    let value = launchAgentEnv("meeting-transcriber", "DIARIZER")
    return value.isEmpty ? "pyannote" : value
}

func modelInventoryArgs(fast: String, accurate: String) -> [String] {
    ["--json", "--fast", fast, "--accurate", accurate, "--diarizer", currentDiarizer(), "--host", accurateHost()]
}

func readModelInventory(fast: String, accurate: String) -> ModelInventory {
    let result = runModelsPy(["inventory"] + modelInventoryArgs(fast: fast, accurate: accurate))
    guard result.ok, let obj = result.json else {
        return ModelInventory(total: "", unused: "", unusedBytes: 0, items: [], error: result.error)
    }
    let items = (obj["items"] as? [[String: Any]] ?? []).compactMap { row -> DownloadedModel? in
        guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
        return DownloadedModel(
            id: id,
            name: name,
            role: row["role"] as? String ?? "",
            status: row["status"] as? String ?? "",
            size: row["size"] as? String ?? "",
            canRemove: row["can_remove"] as? Bool ?? false,
            isComplete: row["complete"] as? Bool ?? true
        )
    }
    return ModelInventory(
        total: obj["total"] as? String ?? "",
        unused: obj["unused"] as? String ?? "",
        unusedBytes: (obj["unused_bytes"] as? Int) ?? (obj["unused_bytes"] as? NSNumber)?.intValue ?? 0,
        items: items,
        error: nil
    )
}

struct RecommendedPair {
    let fast: String
    let accurate: String
    let level: String
    let reason: String
}

/// The pair this machine should run: draft for the fast pass, accurate for overnight or the GPU host.
func recommendedPair(_ catalog: ModelCatalog, host: String = accurateHost(), gb: Int = machineMemoryGB()) -> RecommendedPair {
    let macos = machineMacOSMajor()
    if !host.isEmpty {
        guard let level = catalog.levels.first(where: { $0.id == "gpu8" }) ?? catalog.levels.first else {
            return RecommendedPair(fast: catalog.defaultFast, accurate: catalog.defaultAccurate, level: "", reason: "")
        }
        let fast = macos < 14 ? "v2" : level.fast
        return RecommendedPair(
            fast: fast, accurate: level.accurate, level: level.id,
            reason: "The accurate pass runs on \(host). Cohere Transcribe 2.0 is the default on a GPU with 8 GB; Nano if that GPU has 4 GB."
        )
    }
    if intelMac {
        return RecommendedPair(fast: catalog.defaultFast, accurate: "off", level: "",
                               reason: "An Intel Mac makes one transcript, at night. By day it only records.")
    }
    let levelId = thisMacLevelId(catalog.levels, gb: gb) ?? (gb >= 16 ? "16" : "8")
    let level = catalog.levels.first { $0.id == levelId } ?? catalog.levels[0]
    var fast = level.fast
    var reason: String
    if gb <= 8 {
        reason = "This Mac has \(gb) GB. Nano drafts in minutes; Cohere Transcribe 2.0 in 8 bits makes the accurate version and leaves room for the rest."
    } else {
        reason = "This Mac has \(gb) GB. Nano drafts in minutes; Cohere Transcribe 2.0 makes the accurate version."
    }
    if macos < 14 {
        fast = "v2"
        reason += " Nano needs macOS 14, so the draft is Parakeet v2."
    }
    return RecommendedPair(fast: fast, accurate: level.accurate, level: level.id, reason: reason)
}

func modelFitsMacOS(_ option: ModelOption) -> Bool {
    guard let need = option.minMacOS else { return true }
    return machineMacOSMajor() >= need
}

/// Short marketplace line: task, languages or hardware, memory, disk, and whether it fits this machine.
func modelMarketSubtitle(_ option: ModelOption, accurate: Bool, recommended: Bool) -> String {
    var parts: [String] = []
    if recommended { parts.append("Recommended") }
    if let hw = option.forHardware { parts.append(hw) }
    if accurate {
        if option.id == "off" {
            parts.append("keeps the draft")
        } else if !accurateHost().isEmpty {
            if let vram = option.vramGB { parts.append("GPU \(Int(vram)) GB") }
        } else {
            parts.append(String(format: "%.1f GB memory", option.ramGB))
            let room = modelRoom(ramGB: option.ramGB, memoryGB: machineMemoryGB())
            if option.id != "off" { parts.append(room == "fits" ? "fits this Mac" : room) }
        }
    } else {
        parts.append(String(format: "%.1f GB memory", option.ramGB))
        if let disk = option.diskMB { parts.append("\(disk) MB download") }
        if !modelFitsMacOS(option), let need = option.minMacOS {
            parts.append("needs macOS \(need)")
        } else {
            parts.append("fits this Mac")
        }
    }
    let line = parts.joined(separator: " · ")
    return line.prefix(1).uppercased() + line.dropFirst()
}

func modelMenuTitle(_ option: ModelOption, accurate: Bool, hostIsEmpty: Bool) -> String {
    var title = option.menu
    if let hw = option.forHardware { title += " — \(hw)" }
    if let need = option.minMacOS, ProcessInfo.processInfo.operatingSystemVersion.majorVersion < need {
        title += " — needs macOS \(need)"
    }
    if accurate, option.id != "off", hostIsEmpty {
        let room = modelRoom(ramGB: option.ramGB, memoryGB: machineMemoryGB())
        if room == "too big" { title += " — too big for this Mac" }
        else if room == "tight" { title += " — tight on this Mac" }
    }
    return title
}

func watchdogLines() -> [String] {
    let path = env["WATCHDOG"] ?? script.deletingLastPathComponent().appendingPathComponent("watchdog.sh").path
    guard FileManager.default.fileExists(atPath: path) else { return ["watchdog.sh is missing (\(path))"] }
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-f", path, "--dry-run"]
    var e = env; e["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    p.environment = e
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return ["Could not run the watchdog: \(error.localizedDescription)"] }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    return lines.isEmpty ? ["The watchdog printed nothing"] : lines
}

/// "2026-10-19 18.06 04" is lecture 4 of the class 18.06, and not one at 18:06. Before the class or a title that says nothing it
/// is the time: "2026-10-19 18.06 18.06". As stem_parts in transcribe_meetings.py.
func hasCodeForTime(_ stem: String, cls: String) -> Bool {
    let clock = String(stem.dropFirst(11).prefix(5)), rest = stem.dropFirst(17).lowercased()
    guard !cls.isEmpty, clock.count == 5, clock.dropFirst(2).first == ".", !rest.hasPrefix(cls.lowercased()), !rest.hasPrefix(clock),
          clock == cls || clock == classCourseFolder(cls)?.deletingLastPathComponent().lastPathComponent else { return false }
    let title = rest.components(separatedBy: " – ")[0], noTitle = #"^(?:meeting|one-off|one off|(?:new )?recording(?: \d+)?|\(\d+\)|university of\b.*|.*\bcampus(?: \d+)?|.*otter_ai.*)$"#
    return title.range(of: noTitle, options: .regularExpression) == nil
}

/// "2026-11-04 17.14 CS – Recursion" in Transcripts/CS → ("Wed Nov 4, 17:14", "CS – Recursion").
func lectureHeading(_ stem: String, cls: String) -> (when: String, title: String)? {
    let date = hasCodeForTime(stem, cls: cls) ? #"^\d{4}-\d{2}-\d{2}"# : #"^\d{4}-\d{2}-\d{2}( \d{2}\.\d{2})?"#
    guard let m = stem.range(of: date, options: .regularExpression) else { return nil }
    let parts = stem[m].split(separator: " ").map(String.init)
    guard let day = stampFormatter("yyyy-MM-dd").date(from: parts[0]) else { return nil }
    let when = stamp(day, "EEE MMM d") + (parts.count > 1 ? ", " + parts[1].replacingOccurrences(of: ".", with: ":") : "")
    var rest = stem[m.upperBound...].trimmingCharacters(in: .whitespaces)
    if rest.lowercased().hasPrefix(cls.lowercased()) { rest = String(rest.dropFirst(cls.count)).trimmingCharacters(in: .whitespaces) }
    // Names from before the renames: the place Voice Memos saw, or another of the class's names ("Programming" in CS).
    let isAlias = vocabNicknames().contains { $0.className == cls && $0.word.lowercased() == rest.lowercased() }
    let lower = rest.lowercased()
    if isAlias || lower.hasPrefix("university of") || lower.range(of: #"\bcampus( \d+)?$"#, options: .regularExpression) != nil
        || lower.hasPrefix("new recording") { rest = "" }
    if rest.hasPrefix("–") { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }
    return (when, rest.isEmpty ? cls : "\(cls) – \(rest)")
}

/// The newest transcripts, for callers that still want a short list.
func recentLectures(_ count: Int) -> [PipelineStatus.Lecture] {
    Array(allRecordings().prefix(count))
}

/// Status-file lines: "inbox <arrived> <name>" and "draft <written> <seconds> <name>".
func parseStatusWait(_ text: String) -> (inbox: [PipelineStatus.Waiting], drafts: [PipelineStatus.Waiting]) {
    var inbox: [PipelineStatus.Waiting] = []
    var drafts: [PipelineStatus.Waiting] = []
    var accurateOff = false
    for raw in text.split(separator: "\n") {
        let line = String(raw)
        if line.hasPrefix("inbox ") {
            let rest = line.dropFirst(6)
            let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            let when = Double(parts[0]).map { Date(timeIntervalSince1970: $0) }
            inbox.append(.init(name: String(parts[1]), when: when, seconds: nil))
        } else if line.hasPrefix("draft ") {
            let rest = line.dropFirst(6)
            let parts = rest.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3 else { continue }
            let when = Double(parts[0]).map { Date(timeIntervalSince1970: $0) }
            drafts.append(.init(name: String(parts[2]), when: when, seconds: Double(parts[1])))
        } else if line == "accurate off" {
            accurateOff = true
        }
    }
    // With the accurate pass off, a draft is the finished transcript. Nothing is waiting.
    return (inbox, accurateOff ? [] : drafts)
}

/// What the transcriber noted about the files in Failed, by name.
private func failedNotes() -> [String: Any] {
    (try? Data(contentsOf: cachesDir.appendingPathComponent("meeting-transcriber-failed.json")))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
}

/// What the transcriber noted about one recording in Failed, for phone_inbox.swift. Empty when it noted nothing.
func phoneFailedReason(_ name: String) -> String { (failedNotes()[name] as? [String: Any])?["reason"] as? String ?? "" }

/// What is in Failed: recordings, and imports of a transcript without sound, which left what Lectern noted for them.
func failedRecordings() -> [PipelineStatus.Failed] {
    let dir = meetingsDir.appendingPathComponent("Failed")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    let known = failedNotes()
    return names.filter { name in
        !name.hasPrefix(".") && (recordingFileExts.contains((name as NSString).pathExtension.lowercased()) || name.hasSuffix(PipelineStatus.Failed.job))
    }.map { .init(file: dir.appendingPathComponent($0), reason: (known[$0] as? [String: Any])?["reason"] as? String ?? "") }.sorted { $0.name < $1.name }
}

/// Puts a recording from Failed back in the Inbox, where the next run takes it. The transcriber fetches what lies beside it
/// in Failed: its marks, class and slides. Returns why that could not be done.
func retryFailed(_ file: URL) -> String? {
    // Clicked twice, or a run was quicker.
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    // In a class's folder in the Inbox it was that class.
    var folder = inbox
    if let known = failedNotes()[file.lastPathComponent] as? [String: Any], let was = known["folder"] as? String,
       !was.split(separator: "/").contains("..") { folder.appendPathComponent(was, isDirectory: true) }
    let back = folder.appendingPathComponent(file.lastPathComponent)
    if FileManager.default.fileExists(atPath: back.path) { return "The Inbox already has a recording with this name." }
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: back)
    } catch { return error.localizedDescription }
    kickDraftAgent()
    return nil
}

/// The recordings in the Inbox right now, or nil when the folder can't be read. The status file is
/// only written when a whole run ends, so during a run it is out of date.
func inboxRecordings(known: [PipelineStatus.Waiting]) -> [PipelineStatus.Waiting]? {
    let fm = FileManager.default
    let keys: [URLResourceKey] = [.isDirectoryKey, .attributeModificationDateKey]
    guard let top = try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: keys) else { return nil }
    let arrived = Dictionary(known.map { ($0.name, $0.when) }, uniquingKeysWith: { a, _ in a })
    var found: [PipelineStatus.Waiting] = []
    func add(_ file: URL, under folder: String) {
        var name = file.lastPathComponent
        if name.hasPrefix("."), name.hasSuffix(".icloud") { name = String(name.dropFirst().dropLast(7)) }
        guard !name.hasPrefix("."), isRecordingFile(URL(fileURLWithPath: name)) else { return }
        let path = folder.isEmpty ? name : "\(folder)/\(name)"
        let changed = (try? file.resourceValues(forKeys: [.attributeModificationDateKey]))?.attributeModificationDate
        found.append(.init(name: path, when: (arrived[path] ?? nil) ?? changed, seconds: nil))
    }
    for item in top.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            let inside = (try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: keys)) ?? []
            for file in inside.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                add(file, under: item.lastPathComponent)
            }
        } else {
            add(item, under: "")
        }
    }
    return found
}

/// What a folder holds, without the hidden files. nil when it can't be read.
private func visibleFiles(_ dir: URL) -> [URL]? {
    try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]).filter { !$0.lastPathComponent.hasPrefix(".") }
}

/// A recordings folder without word lists gets copies of the old one's, so classes keep their names.
func takeWordLists(from old: URL, to new: URL) {
    let lists = (visibleFiles(old.appendingPathComponent("Vocab")) ?? []).filter { $0.pathExtension == "txt" }
    let into = new.appendingPathComponent("Vocab")
    if lists.isEmpty || (visibleFiles(into) ?? []).contains(where: { $0.pathExtension == "txt" }) { return }
    try? FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
    for list in lists { try? FileManager.default.copyItem(at: list, to: into.appendingPathComponent(list.lastPathComponent)) }
}

/// The recordings folder has changed. What still waits in the old Inbox comes along, because no job looks there any
/// more: the recordings, what is named after them, and the texts of imports, which can have other names. What is
/// transcribed stays where it is. Another disk takes a while, so call this off the main thread.
/// Returns how many recordings had to stay, or nil when the old folder's disk isn't connected.
/// `only`: the names of this Mac's own files, where another Mac's wait in the same folder. Those stay, and don't count.
@discardableResult
func takeAlong(from old: URL, to new: URL, only: Set<String>? = nil) -> Int? {
    let fm = FileManager.default
    let companions: Set<String> = ["docx", "doc", "rtf", "txt", "md", "srt", "vtt", "sbv", "json", "csv"]   // as in import_transfer.py
    func isFolder(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    func isAudio(_ url: URL) -> Bool { isRecordingFile(url) && !isFolder(url) }
    func isOurs(_ url: URL) -> Bool { only?.contains(url.lastPathComponent) != false }
    /// False when it didn't work. A name that is taken there is no failure.
    @discardableResult
    func move(_ file: URL, _ dir: URL) -> Bool {
        let dest = dir.appendingPathComponent(file.lastPathComponent)
        guard !fm.fileExists(atPath: dest.path), rename(file.path, dest.path) != 0 else { return true }
        // Another disk. Under a hidden name first, or half a recording could be taken for a whole one.
        let part = dir.appendingPathComponent(".lectern-\(UUID().uuidString)")
        do {
            try copyToOtherDisk(file, to: dest, part: part)
            try fm.removeItem(at: file)
            return true
        } catch {
            appendLog("inbox: \(file.lastPathComponent) could not be moved to \(dir.path): \(error.localizedDescription)")
            return false
        }
    }
    /// The word list of the class a recording is for, where the new folder has lists but none of that class. Without it the transcript
    /// would be in no class.
    func takeList(of recording: URL) {
        let slot = fileBeside(recording, SlotFile.ending), into = new.appendingPathComponent("Vocab")
        guard let data = try? Data(contentsOf: slot), let said = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let name = said[SlotFile.Key.class] as? String, !name.isEmpty, sanitizedClassName(name) == name,
              ![name, said[SlotFile.Key.course] as? String ?? name].contains(where: { isClassFolderName($0, dir: into) }) else { return }
        try? fm.createDirectory(at: into, withIntermediateDirectories: true)
        try? fm.copyItem(at: old.appendingPathComponent("Vocab/\(name).txt"), to: into.appendingPathComponent("\(name).txt"))
    }
    /// Which recording of the iPhone or iPad one is stands in one file for its name, whatever its ending: two can't have it.
    func hasOrigin(_ recording: URL, in dir: URL) -> Bool {
        fm.fileExists(atPath: dir.appendingPathComponent(recording.deletingPathExtension().lastPathComponent + FolderShelf.origin).path)
    }
    func empty(_ from: URL, into: URL) {
        let here = (visibleFiles(from) ?? []).filter { isOurs($0) || !isAudio($0) && !$0.lastPathComponent.hasSuffix(PipelineStatus.Failed.job) }
        let audio = here.filter(isAudio)
        let texts = here.filter { companions.contains($0.pathExtension.lowercased()) && !isFolder($0) && isOurs($0) }
        let imports = texts.filter { $0.lastPathComponent.hasSuffix(".lectern-import.json") }   // a text without a recording
        if audio.isEmpty && imports.isEmpty { return }
        try? fm.createDirectory(at: into, withIntermediateDirectories: true)
        // Where the name is taken, the recording stays, with what is named after it.
        let stays = audio.filter { fm.fileExists(atPath: into.appendingPathComponent($0.lastPathComponent).path) || hasOrigin($0, in: from) && hasOrigin($0, in: into) }
        func named(after list: [URL], _ file: URL) -> Bool {
            list.contains { file.lastPathComponent.hasPrefix($0.deletingPathExtension().lastPathComponent + ".") }
        }
        let beside = here.filter { !audio.contains($0) && !imports.contains($0) && (texts.contains($0) || named(after: audio, $0)) && !named(after: stays, $0) }
        let left = beside.filter { !move($0, into) }
        for file in imports { move(file, into) }
        // These last: a transcript can start as soon as they are there. One whose slides didn't fit waits with them.
        for file in audio where !stays.contains(file) && !left.contains(where: { named(after: [file], $0) }) {
            takeList(of: into.appendingPathComponent(file.lastPathComponent))
            move(file, into)
        }
        // One there was no room for keeps its slides, marks and class.
        let stuck = audio.filter { !stays.contains($0) && fm.fileExists(atPath: $0.path) }
        for file in beside where named(after: stuck, file) { move(into.appendingPathComponent(file.lastPathComponent), from) }
    }
    takeWordLists(from: old, to: new)
    let from = old.appendingPathComponent("Inbox"), into = new.appendingPathComponent("Inbox"), failed = old.appendingPathComponent("Failed")
    if !diskIsConnected(old) { return nil }
    // After Try again a recording is in the Inbox and its marks, class and origin are still in Failed. The run that would have fetched
    // them looks in the new folder.
    let retried = (visibleFiles(from) ?? []) + (visibleFiles(from) ?? []).filter(isFolder).flatMap { visibleFiles($0) ?? [] }
    let waiting = Set(retried.filter { isAudio($0) && isOurs($0) }.map { $0.deletingPathExtension().lastPathComponent })
    let failedHere = visibleFiles(failed) ?? [], stillFailed = Set(failedHere.filter(isAudio).map { $0.deletingPathExtension().lastPathComponent })
    let theirs = failedHere.filter { file in
        guard let end = (recorderFileEndings + [".slides.json", ".slides", FolderShelf.origin]).first(where: file.lastPathComponent.hasSuffix) else { return false }
        let stem = String(file.lastPathComponent.dropLast(end.count))
        return waiting.contains(stem) && !stillFailed.contains(stem)
    }
    if !theirs.isEmpty {   // before the recordings, which can be taken as soon as they are there
        let into = new.appendingPathComponent("Failed")
        try? fm.createDirectory(at: into, withIntermediateDirectories: true)
        for file in theirs { move(file, into) }
    }
    makePhoneShelf(root: old).tidy(keeping: [])   // what was still on its way comes again, to the new folder
    func events() -> [URL] { (visibleFiles(from) ?? []).filter(isFolder) }
    empty(from, into: into)
    for event in events() { empty(event, into: into.appendingPathComponent(event.lastPathComponent)) }
    empty(failed, into: new.appendingPathComponent("Failed"))   // not transcribed either, and Activity lists only those of the folder in use
    return ([from, failed] + events()).reduce(0) { $0 + (visibleFiles($1) ?? []).filter { isAudio($0) && isOurs($0) }.count }
}

/// The files that wait in this folder, where takeAlong looks for them.
func waitingFiles(in dir: URL) -> [URL] {
    func isFolder(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    let from = dir.appendingPathComponent("Inbox")
    return ([from, dir.appendingPathComponent("Failed")] + (visibleFiles(from) ?? []).filter(isFolder)).flatMap { visibleFiles($0) ?? [] }.filter { !isFolder($0) }
}

/// How many recordings and imports takeAlong would find in this folder, without those called `but`.
func waitingRecordings(in dir: URL, but: Set<String> = []) -> Int {
    waitingFiles(in: dir).filter { (isRecordingFile($0) || $0.lastPathComponent.hasSuffix(PipelineStatus.Failed.job)) && !but.contains($0.lastPathComponent) }.count
}

/// False for a folder on a disk that is unplugged now.
func diskIsConnected(_ dir: URL) -> Bool {
    let parts = dir.standardizedFileURL.pathComponents
    return parts.count < 3 || parts[1] != "Volumes" || FileManager.default.fileExists(atPath: "/Volumes/\(parts[2])")
}

/// The watchdog waits a day before it speaks of a recording in the Inbox. An Intel Mac's page says it the morning after, and
/// what that Mac needs.
func nightHealth(_ health: [String], _ inbox: [PipelineStatus.Waiting], night: Night = .saved(), now: Date = Date(),
                 wakes: Bool = loadSetup()?.overnight == "wake") -> [String] {
    let late = inbox.filter { $0.when.map { night.missed($0, now) } == true }.count
    guard let line = night.missedLine(late, wakes: wakes) else { return health }
    return health.filter { $0 != "All good." && !$0.contains("waited in Meetings/Inbox") } + [line]
}

func readPipelineStatus() -> PipelineStatus {
    var s = PipelineStatus()
    s.health = watchdogLines()
    let file = cachesDir.appendingPathComponent("meeting-transcriber.status")
    if let text = try? String(contentsOf: file, encoding: .utf8) {
        let wait = parseStatusWait(text)
        s.inboxItems = wait.inbox
        s.draftItems = wait.drafts
        s.drafts = wait.drafts.count
    }
    if let now = inboxRecordings(known: s.inboxItems) { s.inboxItems = now }
    s.inbox = s.inboxItems.count
    if intelMac { s.health = nightHealth(s.health, s.inboxItems) }
    s.failed = failedRecordings()
    let ran = cachesDir.appendingPathComponent("meeting-transcriber-nightly.ran")
    s.lastRun = (try? FileManager.default.attributesOfItem(atPath: ran.path))?[.modificationDate] as? Date
    let remote = readRemoteJobs()
    s.remoteJobs = remote.jobs
    s.hostDown = remote.hostDown
    s.jobs = remote.jobs.filter { !$0.failed }.count
    s.host = accurateHost()
    s.lectures = allRecordings()
    s.fastRunning = fastLockHeld() && !opensFolder(fastLockPath())
    s.accurateRunning = nightlyLockHeld()
    s.accurateOpening = opensFolder(nightlyLockPath())
    s.currentJobs = readCurrentJobs()
    s.readyDraft = readReadyDraft()
    return s
}

/// Lectures by the name a draft line uses ("Calculus/2026-11-04 14.10 Limits", or only the last part).
func lecturesByDraftName(_ lectures: [PipelineStatus.Lecture]) -> [String: PipelineStatus.Lecture] {
    var found: [String: PipelineStatus.Lecture] = [:]
    for lecture in lectures {
        let stem = lecture.json.deletingPathExtension()
        let name = stem.lastPathComponent
        for key in ["\(stem.deletingLastPathComponent().lastPathComponent)/\(name)", name] where found[key] == nil {
            found[key] = lecture
        }
    }
    return found
}

/// The key `lecturesByDraftName` uses for a draft line such as "Calculus/2026-11-04 14.10 Limits.json".
func draftNameKey(_ name: String) -> String {
    (name as NSString).deletingPathExtension.split(separator: "/").suffix(2).joined(separator: "/")
}

func ago(_ d: Date, now: Date = Date()) -> String {
    let m = Int(now.timeIntervalSince(d) / 60)
    if m < 1 { return "just now" }
    if m < 60 { return "\(m) min ago" }
    if m < 48 * 60 { return "\(m / 60) h ago" }
    return "\(m / 1440) days ago"
}


// MARK: pipeline inside the app
// The draft, the overnight pass and the watchdog are launchd agents whose programs live in this
// app bundle. A launch rewrites only the program path and the paths that move with the app
// (FluidAudio, the accurate-pass venv). Choices already on an agent stay.

func runtimeDir() -> URL {
    lecternSupportDir.appendingPathComponent("runtime")
}

func fluidAudioModelsDir() -> URL {
    if let p = env["FLUIDAUDIO_MODELS"], !p.isEmpty { return URL(fileURLWithPath: p) }
    return home.appendingPathComponent("Library/Application Support/FluidAudio/Models")
}

func huggingFaceHubDir() -> URL {
    if let p = env["HUGGINGFACE_HUB_CACHE"], !p.isEmpty { return URL(fileURLWithPath: p) }
    if let p = env["HF_HUB_CACHE"], !p.isEmpty { return URL(fileURLWithPath: p) }
    if let p = env["HF_HOME"], !p.isEmpty { return URL(fileURLWithPath: p).appendingPathComponent("hub") }
    return home.appendingPathComponent(".cache/huggingface/hub")
}

func draftModelFolder(_ id: String) -> String {
    switch id {
    case "cohere-nano": return "cohere-transcribe-2.0-nano"
    case "v2": return "parakeet-tdt-0.6b-v2"
    case "v3": return "parakeet-tdt-0.6b-v3"
    case "ultra": return "parakeet-ultra"
    case "redux": return "parakeet-redux"
    case "110m": return "parakeet-tdt-ctc-110m"
    case "cohere2": return "cohere-transcribe-2.0"
    default: return id
    }
}

/// The model an Intel Mac uses: `id`, or its usual one when `id` is a model of the other kind of Mac.
func listedDraftModel(_ id: String) -> String {
    guard let catalog = loadModelCatalog(), !catalog.fast.contains(where: { $0.id == id }) else { return id }
    return catalog.defaultFast
}

/// The draft that actually downloads on this Mac. Redux needs macOS 15; Cohere Nano needs 14.
func resolvedDraftModelId(_ id: String) -> String {
    if intelMac { return listedDraftModel(id) }
    guard let option = loadModelCatalog()?.fast.first(where: { $0.id == id }),
          let need = option.minMacOS, machineMacOSMajor() < need else { return id }
    return id == "redux" ? "v3" : "v2"
}

/// The size of a file, or of everything in a folder. `url` itself can be a link; links inside don't count.
func setupFolderBytes(_ url: URL) -> Int64 {
    let url = url.resolvingSymlinksInPath()
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
    if !isDir.boolValue {
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: []) else { return 0 }
    var total: Int64 = 0
    for case let item as URL in enumerator {
        let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        if values?.isRegularFile == true {
            total += Int64(values?.fileSize ?? 0)
        }
    }
    return total
}

func runtimePython() -> String {
    runtimeDir().appendingPathComponent("python/bin/python3").path
}

/// Lectern's private Python, for the tools the app starts itself. Nil while it is not installed: Apple's
/// /usr/bin/python3 does not stand in for it, because on a Mac without the Command Line Tools that only opens a dialog
/// which offers to install them. A test copy has no private Python and uses LECTERN_TEST_PYTHON, or Apple's. Empty
/// means none.
func pipelinePython() -> String? {
    let runtime = runtimePython()
    if FileManager.default.isExecutableFile(atPath: runtime) { return runtime }
    guard env["WORK_DIR"] != nil || env["LAUNCH_AGENTS_DIR"] != nil else { return nil }
    let forTests = env["LECTERN_TEST_PYTHON"] ?? "/usr/bin/python3"
    return forTests.isEmpty ? nil : forTests
}

/// Said by a tool that was asked for before the private Python is here.
let noPythonYet = "Lectern's Python is missing. Lectern downloads it after it opens, which takes a few minutes and needs the network."

/// On an Intel Mac the speech engine is part of it. install-runtime.sh puts that there last, so without it the installer
/// was cut off, or is an older one.
func runtimeReady() -> Bool {
    (!intelMac || (try? runtimeDir().appendingPathComponent("python/lib/python3.12/site-packages/sherpa_onnx").resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true)
        && runsHere(runtimePython())
        && runsHere(runtimeDir().appendingPathComponent("bin/ffmpeg").path)
        && runsHere(runtimeDir().appendingPathComponent("bin/ffprobe").path)
}

/// A program, and not one for the other kind of Mac: those stay when Lectern is moved to a new Mac, or its version for Intel
/// Macs is replaced. install-runtime.sh reads the same and replaces them.
func runsHere(_ path: String) -> Bool {
    guard FileManager.default.isExecutableFile(atPath: path) else { return false }
    let head = (try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)).read(upToCount: 8)).map { [UInt8]($0) } ?? []
    return head != [0xcf, 0xfa, 0xed, 0xfe, intelMac ? 0x0c : 0x07, 0, 0, 1]
}

func pipelinePATH() -> String {
    let runtimeBin = runtimeDir().appendingPathComponent("bin").path
    return "\(runtimeBin):/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
}

func runtimeTool(_ name: String, fallbacks: [String]) -> String {
    let privateCopy = runtimeDir().appendingPathComponent("bin/\(name)").path
    if FileManager.default.isExecutableFile(atPath: privateCopy) { return privateCopy }
    for path in fallbacks where FileManager.default.isExecutableFile(atPath: path) { return path }
    return name
}

func fluidBinary() -> String {
    Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/fluidaudiocli").path
}

func venvPython() -> String {
    lecternSupportDir.appendingPathComponent("venv/bin/python").path
}

func lockHeld(_ path: String) -> Bool {
    let fd = open(path, O_RDONLY)
    if fd < 0 { return false }
    defer { close(fd) }
    return flock(fd, LOCK_SH | LOCK_NB) != 0   // the account shares it while it writes a lecture, and is no pass
}

/// The nightly accurate pass holds this while it runs, including a run launchd started.
func nightlyLockPath() -> String {
    cachesDir.appendingPathComponent("meeting-transcriber-nightly.lock").path
}

func nightlyLockHeld() -> Bool { lockHeld(nightlyLockPath()) }

func fastLockPath() -> String {
    cachesDir.appendingPathComponent("meeting-transcriber.lock").path
}

func fastLockHeld() -> Bool { lockHeld(fastLockPath()) }

/// The pass with this lock is still opening the recordings folder, for longer than `seconds`. macOS may be asking about
/// it, and there is no draft before the answer. watchdog.sh says so after half a minute. The file counts while it is locked.
func opensFolder(_ lock: String, longerThan seconds: TimeInterval = 0) -> Bool {
    let mark = (lock as NSString).deletingPathExtension + ".opening"
    guard lockHeld(mark), let since = (try? FileManager.default.attributesOfItem(atPath: mark))?[.modificationDate] as? Date else { return false }
    return Date().timeIntervalSince(since) >= seconds
}

/// Why nothing can be transcribed now, as the last draft pass wrote it down. nil when it could.
func draftsBlocked() -> String? {
    let file = cachesDir.appendingPathComponent("meeting-transcriber.status")
    return (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").first { $0.hasPrefix("blocked ") }.map { String($0.dropFirst(8)) }
}

/// What a draft waits for when everything it needs is here, or nil when it starts now. The hours are those of
/// transcribe_meetings.py, which asks the same before it looks at a recording.
func draftWaits(hour: Int = Calendar.current.component(.hour, from: Date()), mains: Bool = onMainsPower()) -> String? {
    let agent = "meeting-transcriber"
    let when = launchAgentEnv(agent, "TRANSCRIBE_WHEN")
    if when.isEmpty { return nil }   // no agent yet
    if draftsBlocked() != nil || opensFolder(fastLockPath(), longerThan: 30) || !agentLoaded("com.\(NSUserName()).\(agent)") {
        return "It waits. Today says why, under Needs attention."
    }
    if when == "overnight" {
        return mains && (1..<7).contains(hour) ? nil : "It is transcribed tonight between 1:00 and 7:00, while this Mac is awake and plugged in."
    }
    return !mains && (when == "plugged" || launchAgentEnv(agent, "ONLY_ON_AC") == "1") ? "It is transcribed when this Mac is plugged in." : nil
}

/// A lecture name has a dot in its time ("14.10 Limits"), so only a real file ending is dropped.
func jobDisplayName(_ path: String) -> String {
    let url = URL(fileURLWithPath: path)
    let ext = url.pathExtension.lowercased()
    let known = recordingFileExts.contains(ext) || ["json", "txt", "md", "srt", "vtt", "pdf", "docx"].contains(ext)
    let stem = known ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    return stem.isEmpty ? path : stem
}

/// What each pass is on now. A file only counts while the pass that writes it holds its lock.
func readCurrentJobs() -> [PipelineStatus.CurrentJob] {
    [("meeting-transcriber.job", fastLockPath()), ("meeting-transcriber-nightly.job", nightlyLockPath())]
        .compactMap { lockHeld($0.1) ? readJob($0.0) : nil }
}

func readJob(_ file: String) -> PipelineStatus.CurrentJob? {
    let url = cachesDir.appendingPathComponent(file)
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let kind = obj["kind"] as? String, let name = obj["name"] as? String,
          !kind.isEmpty, !name.isEmpty else { return nil }
    let started = (obj["started"] as? Double).map { Date(timeIntervalSince1970: $0) }
        ?? (obj["started"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
    let stages = (obj["stages"] as? [String]) ?? []
    return .init(kind: kind, name: name, started: started,
                 stage: obj["stage"] as? String ?? "",
                 detail: obj["detail"] as? String ?? "",
                 stages: stages)
}

func jobStageTitle(_ id: String) -> String {
    switch id {
    case "preparing": return "Preparing audio"
    case "transcribing": return "Transcribing"
    case "sorting": return "Sorting the class"
    case "naming": return "Naming the lecture"
    case "labeling": return "Labeling speakers"
    case "slides": return "Matching slides"
    case "writing": return "Writing the transcript"
    case "rereading": return "Rereading the draft"
    case "checking": return "Checking against the draft"
    case "reading": return "Reading the import"
    default: return id
    }
}

func readReadyDraft() -> PipelineStatus.ReadyDraft? {
    let url = cachesDir.appendingPathComponent("meeting-transcriber.ready")
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let name = obj["name"] as? String, !name.isEmpty else { return nil }
    let finishedRaw = (obj["finished"] as? Double) ?? (obj["finished"] as? NSNumber)?.doubleValue
    guard let finishedRaw else { return nil }
    let transcript = (obj["transcript"] as? String).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    return .init(name: name,
                 title: (obj["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? jobDisplayName(name),
                 transcript: transcript,
                 failed: (obj["failed"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                 finished: Date(timeIntervalSince1970: finishedRaw))
}

func readRemoteJobs() -> (jobs: [PipelineStatus.RemoteJob], hostDown: Bool) {
    let dir = cachesDir.appendingPathComponent("meeting-transcriber-remote")
    var jobs: [PipelineStatus.RemoteJob] = []
    var hostDown = false
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
        if f == "unreachable" { hostDown = true }
        guard f.hasSuffix(".json"), let d = try? Data(contentsOf: dir.appendingPathComponent(f)),
              let job = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
        let draft = (job["draft"] as? String) ?? (job["job"] as? String) ?? f
        let sent = (job["sent"] as? Double).map { Date(timeIntervalSince1970: $0) }
            ?? (job["sent"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        jobs.append(.init(name: jobDisplayName(draft), sent: sent, failed: job["failed"] != nil))
    }
    return (jobs.sorted { $0.name < $1.name }, hostDown)
}

/// A log line from the accurate pass, without the timestamp, as a status sentence.
func accuratePassLine(_ raw: String) -> String? {
    let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let r = line.range(of: "accurate pass") else { return nil }
    let rest = String(line[r.lowerBound...])
    return rest.prefix(1).uppercased() + rest.dropFirst()
}

/// How the nightly agent last ended, from what `launchctl list <label>` says: 0 when it went well. Nil while it runs, or when that is not known.
func agentExit(_ said: String) -> Int32? {
    func number(_ key: String) -> Int32? {
        said.range(of: "\"\(key)\" = ").flatMap { Int32(said[$0.upperBound...].prefix { $0 == "-" || $0.isNumber }) }
    }
    return number("PID") == nil ? number("LastExitStatus") : nil
}

private func accurateAgentExit() -> Int32? {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = ["list", "com.\(NSUserName()).meeting-transcriber.nightly"]
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let said = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return agentExit(String(decoding: said, as: UTF8.self))
}

/// What Today says after a manual accurate pass: skips, upgrades, or the last line it wrote.
func accuratePassSummary(_ output: String, exitCode: Int32) -> String {
    let lines = output.split(whereSeparator: \.isNewline).map(String.init)
    let messages = lines.compactMap(accuratePassLine)
    let skips = messages.filter { $0.contains("no audio for") }.count
    let upgraded = messages.last { $0.contains("upgraded") }
    if let fail = messages.last(where: { $0.contains("FAILED") || $0.contains("skipped") || $0.contains("is off") }) {
        if upgraded == nil && skips == 0 { return fail }
    }
    if let upgraded { return upgraded }
    if exitCode != 0 { return "Accurate pass failed: see the log" }   // its last line is about the lecture it was on
    if skips > 0 {
        return skips == 1 ? "Accurate pass finished: no audio for 1 draft" : "Accurate pass finished: no audio for \(skips) drafts"
    }
    if let last = messages.last { return last }
    return "Accurate pass finished"
}

func stringEnv(_ raw: Any?) -> [String: String] {
    guard let e = raw as? [String: Any] else { return [:] }
    var out: [String: String] = [:]
    for (k, v) in e { out[k] = v as? String ?? "\(v)" }
    return out
}

/// Runs launchctl and says how it ended. nil in a test copy (LAUNCH_AGENTS_DIR), which leaves launchd alone unless the
/// test has a stand-in for it.
private func launchctl(_ args: String...) -> Int32? {
    let standIn = env["LECTERN_TEST_LAUNCHCTL"]
    if env["LAUNCH_AGENTS_DIR"] != nil, standIn == nil { return nil }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: standIn ?? "/bin/launchctl")
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

/// Whether launchd has this agent. A test copy without launchd counts its agents as loaded.
func agentLoaded(_ label: String) -> Bool {
    (launchctl("print", "gui/\(getuid())/\(label)") ?? 0) == 0
}

/// Somebody turned this agent off in System Settings → Login Items & Extensions. launchctl doesn't tell, and would load it
/// all the same (seen on macOS 27.2). A test copy says it with a file that has the agent's name.
func turnedOff(_ plist: URL) -> Bool {
    if env["LAUNCH_AGENTS_DIR"] != nil {
        return env["LECTERN_TEST_TURNED_OFF"].map { FileManager.default.fileExists(atPath: $0 + "/" + plist.deletingPathExtension().lastPathComponent) } == true
    }
    return SMAppService.statusForLegacyPlist(at: plist) == .requiresApproval
}

/// Asks once. One that is turned off stays off, and Today says that it is not loaded.
private func loadAgent(_ plist: URL) -> Bool {
    !turnedOff(plist) && (launchctl("bootstrap", "gui/\(getuid())", plist.path) ?? 0) == 0
}

/// Loads an agent that has changed. When that fails, Today says that it is not loaded.
func bootAgent(_ label: String, _ plist: URL) {
    let out = launchctl("bootout", "gui/\(getuid())/\(label)")
    if loadAgent(plist) || turnedOff(plist) { return }
    // The run that was at work can take a moment to end, and until then there is no room for the new one. 3: there was none.
    if out != 3 { Thread.sleep(forTimeInterval: 1) }
    _ = loadAgent(plist)
}

/// When Set up… wakes this Mac. launchd's interval stands still while a Mac sleeps, so one that wakes at 1:30 would be
/// asleep again before the next run was due. A time of day also starts the run at the wake it slept through.
let nightlyWakeTime = ["Hour": 1, "Minute": 30]

/// Write one transcriber agent. True when a run had the lock, so this launch left that agent as it was.
func installPipelineAgent(suffix: String, args: [String], interval: Int, nice: Int, watch: Bool, defaults: [String: String]) -> Bool {
    let label = "com.\(NSUserName()).\(suffix)"
    let plist = launchAgentsDir.appendingPathComponent("\(label).plist")
    var envVars = stringEnv((NSDictionary(contentsOf: plist) as? [String: Any])?["EnvironmentVariables"])
    if envVars.isEmpty { envVars = defaults }
    for (k, v) in defaults where envVars[k] == nil { envVars[k] = v }
    envVars["PATH"] = pipelinePATH()
    envVars["FLUIDAUDIO_BIN"] = intelMac ? nil : fluidBinary()   // an Intel Mac has another engine
    if intelMac, suffix == "meeting-transcriber" {   // also over what an older file says: by day this Mac only records
        envVars["TRANSCRIBE_WHEN"] = "overnight"
        envVars["ONLY_ON_AC"] = "1"
    }
    envVars["LECTERN_INTEL"] = intelMac ? "1" : nil   // for Python, and for comeFromIntel()
    envVars["VENV_PYTHON"] = venvPython()
    envVars["FFMPEG"] = ffmpegBinary()
    envVars["FFPROBE"] = runtimeTool("ffprobe", fallbacks: ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"])
    envVars["LECTERN_SUPPORT"] = lecternSupportDir.path
    let inbox = URL(fileURLWithPath: envVars["MEETINGS_DIR"] ?? defaults["MEETINGS_DIR"] ?? "").appendingPathComponent("Inbox").path
    var root: [String: Any] = [
        "Label": label,
        "ProgramArguments": args,
        "EnvironmentVariables": envVars,
        "StartInterval": interval,
        "StartCalendarInterval": nightlyWakeTime,
        "Nice": nice,
        "StandardOutPath": logURL.path,
        "StandardErrorPath": logURL.path,
    ]
    if watch {
        root["WatchPaths"] = [inbox]
        root["RunAtLoad"] = true
    }
    let tracked = ["PATH": envVars["PATH"]!, "FLUIDAUDIO_BIN": envVars["FLUIDAUDIO_BIN"], "LECTERN_INTEL": envVars["LECTERN_INTEL"],
                   "VENV_PYTHON": envVars["VENV_PYTHON"]!, "FFMPEG": envVars["FFMPEG"]!,
                   "FFPROBE": envVars["FFPROBE"]!, "LECTERN_SUPPORT": envVars["LECTERN_SUPPORT"]!]
    let unchanged: Bool = {
        guard let old = NSDictionary(contentsOf: plist) as? [String: Any],
              (old["ProgramArguments"] as? [String]) == args,
              (old["StartCalendarInterval"] as? [String: Int]) == nightlyWakeTime else { return false }
        let have = stringEnv(old["EnvironmentVariables"])
        if tracked.contains(where: { have[$0.key] != $0.value }) { return false }
        if intelMac, ["TRANSCRIBE_WHEN", "ONLY_ON_AC"].contains(where: { have[$0] != envVars[$0] }) { return false }
        if watch { return (old["WatchPaths"] as? [String]) == [inbox] }
        return true
    }()
    if unchanged {
        if !agentLoaded(label) { _ = loadAgent(plist) }
        return false
    }
    let lock = suffix == "meeting-transcriber" ? "meeting-transcriber.lock" : "meeting-transcriber-nightly.lock"
    if lockHeld(cachesDir.appendingPathComponent(lock).path) { return true }
    try? FileManager.default.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
    guard (root as NSDictionary).write(to: plist, atomically: true) else { return false }
    bootAgent(label, plist)
    return false
}

func installWatchdog() {
    let dog = pipelineDir.appendingPathComponent("watchdog.sh")
    guard FileManager.default.fileExists(atPath: dog.path) else { return }
    let plist = launchAgentsDir.appendingPathComponent("com.\(NSUserName()).meeting-transcriber.watchdog.plist")
    if let root = NSDictionary(contentsOf: plist) as? [String: Any],
       let args = root["ProgramArguments"] as? [String], args.contains(dog.path) {
        if !agentLoaded("com.\(NSUserName()).meeting-transcriber.watchdog") { _ = loadAgent(plist) }
        return
    }
    if env["LAUNCH_AGENTS_DIR"] != nil || turnedOff(plist) { return }   // --install would load it
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-f", dog.path, "--install"]
    var e = env
    e["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    p.environment = e
    try? p.run()
    p.waitUntilExit()
}

func appIsInApplications() -> Bool {
    let path = Bundle.main.bundlePath
    return path.hasPrefix("/Applications/") || path.hasPrefix(home.appendingPathComponent("Applications").path + "/")
}

/// This copy is on a disk image, or in the read-only place macOS runs a new download from (its path then names
/// neither the image nor Downloads). Both are gone after a restart.
func appRunsFromDiskImage() -> Bool {
    (try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
}

func appShouldMoveToApplications() -> Bool {
    if appIsInApplications() { return false }
    let path = Bundle.main.bundlePath
    return appRunsFromDiskImage() || path.hasPrefix("/Volumes/") || path.contains("/Downloads/")
}

/// Keep Lectern in the menu bar after login. A DMG install has no install.sh to write this.
/// The file is enough: launchd reads it at the next login. Loading it now would start a second Lectern.
func installLoginItem() {
    if env["LAUNCH_AGENTS_DIR"] != nil || appRunsFromDiskImage() { return }
    guard let label = Bundle.main.bundleIdentifier, !label.isEmpty else { return }
    let plist = launchAgentsDir.appendingPathComponent("\(label).plist")
    let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/Lectern").path
    if let root = NSDictionary(contentsOf: plist) as? [String: Any],
       let args = root["ProgramArguments"] as? [String], args == [binary] {
        removeOldLoginItems(in: launchAgentsDir)
        return
    }
    let root: [String: Any] = [
        "Label": label,
        "ProgramArguments": [binary],
        "RunAtLoad": true,
        "KeepAlive": false,
    ]
    try? FileManager.default.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
    if (root as NSDictionary).write(to: plist, atomically: true) { removeOldLoginItems(in: launchAgentsDir) }
}

/// Open the copy in Applications once this one has quit. With both running, macOS brings this one forward instead.
/// The copy is the app that was just allowed to run, so macOS need not ask about it a second time.
private func reopen(_ app: URL) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "while /bin/kill -0 \(getpid()) 2>/dev/null; do /bin/sleep 0.1; done; "
                   + "/usr/bin/xattr -dr com.apple.quarantine \"$0\"; /usr/bin/open \"$0\"", app.path]
    try? p.run()
}

/// Copy a DMG or Downloads launch into Applications, then reopen that copy.
/// Returns true when this process should quit: the Applications copy opens next, or this one is on a disk image and
/// can't stay. The transcriber and the login item run from inside the app, so they would stop when it is ejected.
func offerMoveToApplications() -> Bool {
    if env["LAUNCH_AGENTS_DIR"] != nil { return false }
    if !appShouldMoveToApplications() { return false }
    let onDiskImage = appRunsFromDiskImage()
    let alert = NSAlert()
    alert.messageText = "Move Lectern to Applications?"
    alert.informativeText = onDiskImage
        ? "Lectern transcribes in the background, so it has to be in the Applications folder. It opens again from there."
        : "Lectern works best from the Applications folder, so microphone and calendar permission stay with that copy."
    alert.addButton(withTitle: "Move to Applications")
    alert.addButton(withTitle: onDiskImage ? "Quit" : "Not now")
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return onDiskImage }
    let dest = URL(fileURLWithPath: "/Applications/Lectern.app")
    let source = Bundle.main.bundleURL
    do {
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: source, to: dest)
    } catch {
        let fallback = home.appendingPathComponent("Applications/Lectern.app")
        do {
            try FileManager.default.createDirectory(at: fallback.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: fallback.path) {
                try FileManager.default.removeItem(at: fallback)
            }
            try FileManager.default.copyItem(at: source, to: fallback)
            reopen(fallback)
            return true
        } catch {
            let fail = NSAlert()
            fail.messageText = "Could not move Lectern to Applications"
            fail.informativeText = error.localizedDescription + (onDiskImage ? " Drag Lectern into the Applications folder, then open it there." : "")
            fail.runModal()
            return onDiskImage
        }
    }
    reopen(dest)
    return true
}

/// Point the draft, the overnight pass and the watchdog at this copy of Lectern. Empty when nothing is wrong.
func refreshPipelineAgents() -> [String] {
    if env["LAUNCH_AGENTS_DIR"] != nil { return [] }
    guard runtimeReady() else {
        return ["Lectern is still installing its Python and ffmpeg."]
    }
    let py = runtimePython()
    guard FileManager.default.fileExists(atPath: script.path) else {
        return ["The transcriber is missing from the Lectern app."]
    }
    let meetings = initialMeetingsDirectory().path
    // First: the draft pass starts as soon as its agent is loaded, and looks for them.
    let root = URL(fileURLWithPath: meetings)
    for name in ["Inbox", "Transcripts", "Processed", "Vocab"] {
        try? FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    let busy = installPipelineAgents(py, meetings)
    installWatchdog()
    var notes: [String] = []
    if !intelMac, !FileManager.default.isExecutableFile(atPath: fluidBinary()) {
        notes.append("The draft model is missing from the Lectern app.")
    }
    if busy {
        notes.append("A transcript is in progress. Lectern switches that pass to the app when it finishes.")
    }
    return notes
}

/// The draft and the overnight pass. True when one of them was running and stays as it was.
func installPipelineAgents(_ py: String, _ meetings: String) -> Bool {
    let busy = installPipelineAgent(
        suffix: "meeting-transcriber",
        args: [py, script.path],
        interval: 600, nice: 5, watch: true,
        defaults: ["DIARIZER": "pyannote", "CLASSIFIER": "rules", "NOTES": "0",
                   "ASR_MODEL": "cohere-nano", "ONLY_ON_AC": "0", "TRANSCRIBE_WHEN": "soon",
                   "MEETINGS_DIR": meetings])
    let nightBusy = installPipelineAgent(
        suffix: "meeting-transcriber.nightly",
        args: [py, script.path, "--nightly"],
        interval: 1800, nice: 10, watch: false,
        defaults: ["DIARIZER": "pyannote", "CLASSIFIER": "rules", "NOTES": "0",
                   "NIGHT_START": "1", "NIGHT_END": "7", "ACCURATE_HOST": "",
                   "MEETINGS_DIR": meetings])
    return busy || nightBusy
}

/// The 1:30 wake, for Set up… and Settings. It waits for the password, so not on the main thread.
private func askForNightlyWake(_ on: Bool, _ done: @escaping (String) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
        let problem = setNightlyWake(on)
        DispatchQueue.main.async { done(problem) }
    }
}

/// The version for Intel Macs was here before this one, on this Mac or on the one it was set up from. Its answers would keep
/// a Mac with Apple Silicon to one transcript a night, so the time and the models become what a new install gets. Its mark is
/// in setup.json, which can be there before any job, and in the job, which goes last: being quit halfway changes nothing.
func comeFromIntel() {
    let job = "meeting-transcriber", night = "meeting-transcriber.nightly"
    guard !intelMac else { return }
    let inJob = launchAgentEnv(job, "LECTERN_INTEL") == "1"
    var setup = loadSetup()
    // Once: a choice made here since then stays, also while the job still has its mark.
    if setup?.intel ?? inJob, let catalog = loadModelCatalog() {
        let chosen = savedModelChoice()   // Settings → Models can have changed the pair since setup.json was written
        let host = accurateHost().isEmpty ? setup?.host ?? "" : accurateHost()
        let pair = recommendedPair(catalog, host: host)
        let kept = host.isEmpty ? nil : [chosen?.accurate, setup?.accurateModel].compactMap { $0 }.first { !$0.isEmpty }   // that machine's model was a choice
        let accurate = kept ?? pair.accurate, level = accurate == pair.accurate ? pair.level : ""
        if chosen != nil || setup?.completed == true { writeModelChoice(fast: pair.fast, accurate: accurate, level: level.isEmpty ? nil : level) }
        if var s = setup {
            // Questions that are still open recommend what fits this Mac.
            (s.fastModel, s.accurateModel, s.modelLevel) = s.completed ? (pair.fast, accurate, level) : ("", kept ?? "", "")
            (s.when, s.host, s.intel) = ("soon", host, false)
            writeSetup(s)
            setup = s
        }
    }
    // A new job ends the one at work. toolsArrived() comes back: the tools wait for that transcript as well.
    guard inJob, !lockHeld(cachesDir.appendingPathComponent("meeting-transcriber.lock").path), !lockHeld(nightlyLockPath()) else { return }
    let now = pipelineChoices(setup ?? Setup())
    _ = patchLaunchAgent(night, updates: [:], removing: ["LECTERN_INTEL"], inbox: nil)
    _ = patchLaunchAgent(job, updates: ["TRANSCRIBE_WHEN": now.transcribeWhen, "ONLY_ON_AC": now.onlyOnAC], removing: ["LECTERN_INTEL"], inbox: nil)
}

/// The Intel version on a Mac with Apple Silicon: say once that there is another one.
private func offerOtherVersion() {
    guard let notice = otherVersionNotice() else { return }
    UserDefaults.standard.set(true, forKey: "otherVersionSaid")
    let alert = NSAlert()
    alert.messageText = notice.title
    alert.informativeText = notice.detail
    alert.addButton(withTitle: "Open download page")
    alert.addButton(withTitle: "Not now")
    NSApp.activate(ignoringOtherApps: true)
    if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(downloadPage) }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var recorder: LectureRecorder?
    private var keyWatcher: KeyWatcher?
    private var systemRecorder: SystemAudioRecorder?
    private var recordSource: RecordSource?
    /// Capture facts written beside the saved audio, then copied into the transcript JSON.
    private var captureMode = CaptureFile.ModeValue.mic
    private var captureInputName: String?
    private var captureInputUID: String?
    private var captureAutomatic = true
    private var captureBuiltIn = true       // the microphone in the Mac, which the lid cuts off
    private var captureVolume: Double?
    private var silentSpans: [(start: Double, end: Double)] = []
    private var silentOpen: Double?
    private var systemAudioStarting = false
    private var systemAudioBundleID = ""
    private var systemAudioAppName = ""
    private var skipSystemAudioPicker = false   // self-test picks the app itself
    private var systemStartID = UUID()
    private var startedAt: Date?
    var isRecording: Bool { recorder != nil || systemRecorder != nil || systemAudioStarting }
    /// Self-test: draw the menu bar as if this source were recording, without the microphone.
    private var menuBarLook: RecordSource?
    var tempURL: URL?
    var name = "Meeting"
    /// The timetable slot this recording matched, if one is on now.
    var recordingSlot: ClassSlot? { didSet { notThisClass = false } }
    /// New recording was chosen while a class is on, so this one does not count as that class.
    private var notThisClass = false
    /// Marks made while this recording is running. Each is a timestamp beside the audio.
    private var marks: [(t: TimeInterval, label: String)] = []
    private var timer: Timer?
    var status = ""
    private var worker: Process?
    private var accurateOutput = ""
    private var accurateWatch: Timer?
    private var accurateLockSeen = false
    private var liveWorker: Process?
    private var liveAudio: URL?
    private var liveCache: URL?
    private var livePublished: URL?    // where other tools can read those words, until the worker has ended
    private var liveStopFile: URL?
    private var activity: NSObjectProtocol?
    var saveDirOverride: URL?
    /// Set while a one-off event is recording: the Inbox subfolder the file is saved into.
    private var recordingEvent: String?
    private var saveDir: URL {
        if let o = saveDirOverride { return o }
        if let e = recordingEvent { return inbox.appendingPathComponent(e) }
        return inbox
    }
    private lazy var onboarding: OnboardingWindow = {
        let w = OnboardingWindow()
        w.onFolder = { [unowned self] chosen, now, done in self.useSetupFolder(chosen, now: now, done) }
        w.onWake = askForNightlyWake
        w.onFinish = { [unowned self] chosen, kind in self.finishSetup(chosen, kind) }
        w.readDownloads = { [unowned self] in self.setupDownloads() }
        w.onRetryDownloads = { [unowned self] in self.downloads.askAgain() }
        w.folderWithRecordings = { [unowned self] in self.mayLook && self.mayTakeAlong && recordingsOnDisk() ? meetingsDir : nil }
        w.folderThatKeeps = { [unowned self] in self.staysBehind().map { (meetingsDir, $0) } }
        // Also in a break or after the term: a timetable dropped on the walkthrough would replace the one there is.
        w.hasClassTimes = { [unowned self] in self.uploadedName != nil || !self.timetableSlots().isEmpty }
        w.pickTimetable = { [unowned self] in self.pickSchedule() }
        w.onTimetable = { [unowned self] url, done in self.importTimetable(url, done) }
        w.onShowWeek = { [unowned self] in self.showLectureSchedule() }
        w.onOpenLectern = { [unowned self] in self.statusWindow().show() }
        w.onClosed = { [unowned self] in self.setupClosed() }
        return w
    }()
    private lazy var advancedWindow = AdvancedWindow()
    /// Lectern's own tools and models, one after the other (downloads.swift).
    private lazy var downloads: Downloads = {
        let d = Downloads()
        d.onDone = { [unowned self] step in
            if step == .tools { self.toolsArrived() }
            if step == .draft { self.draftModelArrived() }
            if !step.forDrafts { self.unsaySkipped() }
            self.statusWindowCache?.noteChange()
        }
        return d
    }()
    private var setupOpen = false
    private var asksNow: Bool { setupOpen && onboarding.kind != .tour }   // and not only the walkthrough is
    private var folderPending = false               // the first Set up… is open: no folder has been chosen
    private var savedThere = false                  // and something was recorded all the same
    /// So it waits for the answer. There are no jobs before that: a transcript would be in iCloud Drive before anyone can
    /// pick This Mac only.
    private var waitsForAnswer: Bool { folderPending && savedThere }
    /// Lectern may look into the recordings folder. Before it is chosen that would be the moment macOS asks about it.
    private var mayLook: Bool { !folderPending || savedThere }
    /// What waits in the folder in use may go along when another one is chosen. Until setup is finished, only when something was
    /// recorded or dropped here, or the folder is this Mac's alone: a new account finds the recordings of another Mac in iCloud
    /// Drive, and those stay there. notNow is nil in a file of version 0.0.18, which recorded there before it asked.
    private var mayTakeAlong: Bool {
        savedThere || loadSetup().map { $0.completed || $0.notNow == nil } == true
            || UserDefaults.standard.string(forKey: Self.ownFolder) == meetingsDir.standardizedFileURL.path || !isSharedFolder(meetingsDir)
    }
    /// The folder with what was recorded here before setup was finished. Empty: nothing was, and this version has been here from
    /// the start. Not there at all: an older version opened that setup, and did not write this down.
    private static let ownFolder = "savedBeforeSetup"
    private func ownWaits(in folder: URL) { UserDefaults.standard.set(folder.standardizedFileURL.path, forKey: Self.ownFolder) }
    /// The names of what was recorded, dropped or imported here before setup was finished. Not there at all: an older version did
    /// not write them down.
    private static let ownFiles = "filesBeforeSetup"
    private var ownNames: [String]? {
        get { UserDefaults.standard.stringArray(forKey: Self.ownFiles) }
        set { UserDefaults.standard.set(newValue, forKey: Self.ownFiles) }
    }
    /// What may leave this folder, or nil for everything: another Mac's recordings can wait in a shared one. notNow is nil in a
    /// file of version 0.0.18, whose recordings have no list. After setup the whole folder is this Mac's to move.
    private func ownOnly(in folder: URL) -> Set<String>? {
        guard let s = loadSetup(), !s.completed, s.notNow != nil, let names = ownNames, isSharedFolder(folder) else { return nil }
        return Set(names)
    }
    /// Recordings that may be this Mac's or another one's: from an older version's unfinished setup, or beside this Mac's own
    /// in a shared folder. They stay, and that is said.
    private func staysBehind() -> String? {
        guard mayLook else { return nil }
        let own = ownOnly(in: meetingsDir) ?? []
        guard !own.isEmpty || UserDefaults.standard.string(forKey: Self.ownFolder) == nil && !mayTakeAlong else { return nil }
        let n = waitingRecordings(in: meetingsDir, but: own), place = iCloudDisplayPath(meetingsDir)
        return n == 0 ? nil : n == 1 ? "1 recording waits in \(place) and stays there." : "\(n) recordings wait in \(place) and stay there."
    }
    private var saidStays = ""
    private var setupFolder: (dir: URL, made: [URL])?   // chosen in this setup, and what choosing it made
    /// The files of the pair Set up… just saved are still arriving.
    var setupIsDownloading: Bool { setupOpen && downloads.running != nil }
    // In-progress recordings live here (not in the system temp folder, which can be purged).
    private let workDir = lecternSupportDir
    // record reminder: the classes ahead, which ones were already asked about (kept 3 days), and self-test hooks
    private var slots: [ClassSlot] = [] { didSet { keptTimetable = nil } }
    /// Timetable slots from this calendar month and the previous one that have already ended. Missed classes read this plus `slots`.
    private var pastSlots: [ClassSlot] = [] { didSet { keptTimetable = nil } }
    private var keptTimetable: [ClassSlot]?
    private var asked: [String: Date] = (UserDefaults.standard.dictionary(forKey: "reminderAsked") as? [String: Date]) ?? [:]
    private var reminderTimers: [Timer] = []
    private var notifier: ((ClassSlot) -> Void)?   // self-test: stands in for the banner
    private var banner: NSPanel?
    private var bannerSlot: ClassSlot?
    private var draftWatch: Timer?
    private var passesSeen: [String] = []
    private var sawDraftJob = false
    private var draftJobName = ""
    private var dismissedDraftRun = ""
    private var dismissedDraftReady: Date?
    private var shownDraftReady: Date?
    private var draftReadyTranscript: URL?
    /// When the first draft this launch saw had started. Anything finished before that is old.
    private var draftsSince: Date?
    private var draftReadyUntil = Date.distantPast
    private var draftPopupTitle = ""
    private var draftPopupBody = ""
    private var draftPopupOpen: String?
    private var inUseOverride: Bool?               // self-test: stands in for "is someone at the Mac"
    private var uploadedName: String?
    private var uploadedStart: Date?
    private var uploadedEnd: Date?
    private var calendarWasRefused = false          // at the last read: it is read again once macOS allows it
    private let calendarAnswer = CalendarAnswer()
    private var googleLectures: GoogleLecturesWindow?
    private var statusWindowCache: StatusWindow?
    private var scheduleReview: ScheduleReviewWindow?
    private var uploadFile: URL { workDir.appendingPathComponent("schedule-upload.json") }

    func statusWindow() -> StatusWindow {
        if let w = statusWindowCache { return w }
        let w = StatusWindow()
        w.live = { [unowned self] in
            let now = Date()
            let next = slots.filter { $0.start > now }.min { $0.start < $1.start }
            let asks = UserDefaults.standard.bool(forKey: "reminderOn") && next != nil
                ? ", asks at \(stamp(next!.start.addingTimeInterval(reminderFrom), "HH:mm"))" : ""
            // What is downloading, when there is nothing else to say, and under the name of the last recording. Not while
            // one is running: what the window says then is about the recording.
            let said = self.message
            if !isRecording { readRoom() }
            let open = waitsForAnswer && !said.contains(Self.whenAnswered) ? "Recordings are transcribed when you have chosen where they go." : nil
            let coming = isRecording ? "" : [open, downloads.line()].compactMap { $0 }.joined(separator: "\n")
            let both = !coming.isEmpty && ["Saved", "Could not move", "Could not look for waiting", "Accurate pass skipped", noPythonYet].contains(where: said.hasPrefix)
            let news = said.isEmpty ? coming : (both ? said + "\n" + coming : said)
            let message = [isRecording ? nil : roomWarning, news.isEmpty ? nil : news].compactMap { $0 }.joined(separator: "\n")
            return (isRecording ? recordingCaption() : "", message, next.map { $0.label + asks } ?? "")
        }
        w.downloadWaits = { [unowned self, unowned w] in    // while that is what the message says
            self.downloads.stoppedBy == .metered && w.live().message.hasSuffix(downloadSentence(night: true, .metered))
        }
        w.folderWaits = { [unowned self] in self.waitsForAnswer }
        w.folderIsOpen = { [unowned self] in self.folderPending }
        w.onDownloadNow = { [unowned self] in
            self.downloads.askAgain()
            self.statusWindowCache?.noteChange()
        }
        w.passMessage = { [unowned self] in self.status == noPythonYet || self.status.localizedCaseInsensitiveContains("accurate pass") ? self.status : "" }
        w.upcomingSlots = { [unowned self] in
            let now = Date()
            // A class that is over has nothing left to record. It is missed or it is in Lectures.
            return self.slots.filter { $0.start > now || !slotEnded($0, now: now) }.sorted { $0.start < $1.start }
        }
        w.classScan = { [unowned self] in self.classScan() }
        w.timetable = { [unowned self] in self.timetableSlots() }
        w.recordingSlot = { [unowned self] in self.isRecording ? self.recordingSlot ?? self.recordingEventSlot() : nil }
        w.liveLevel = { [unowned self] in self.recorder?.takeLevel() ?? self.systemRecorder?.takeLevel() ?? -160 }
        w.liveClass = { [unowned self] in
            guard self.isRecording else { return LiveClass() }
            let draft = self.readLiveDraft()
            let source = self.recordSource == .systemAudio
                ? (self.systemAudioAppName.isEmpty ? "this Mac" : self.systemAudioAppName) : (self.recorder?.deviceName ?? "")
            return LiveClass(name: self.name, source: source, seconds: self.recordingElapsed(), marks: self.marks,
                             drafting: self.liveWorker?.isRunning == true, drafted: draft.committed, words: draft.words)
        }
        w.onAddMissedRecording = { [unowned self] slot in self.chooseMissedRecording(slot) }
        w.onMissedFile = { [unowned self] url, slot in
            if isRecordingFile(url) { self.importRecording(from: url, for: slot) }
            else { self.importSchedule(from: url) }   // the row lies on a window that takes a timetable anywhere
        }
        w.liveDraftLine = { [unowned self] in
            guard self.isRecording else { return "" }
            if intelMac { return "This Mac transcribes it \(Night.saved().when())." }
            let committed = self.readLiveDraft().committed
            if committed > 0 { return "Drafted \(clockStamp(committed)) of this lecture" }
            return self.liveWorker?.isRunning == true ? "Transcribing finished stretches while the class is going."
                : "No live draft this time. The recording is transcribed later."
        }
        w.scheduleSummary = { [unowned self] in
            if self.scheduleCleared && self.uploadedName == nil { return "None yet" }
            guard let name = self.uploadedName else { return self.calendarRefusedAsLastSaid ? "The Calendar app, but macOS doesn't let Lectern read it" : "Calendar" }
            let today = localCalendar.startOfDay(for: Date())
            if let start = self.uploadedStart, today < start {
                return "\(name) · starts \(stamp(start, "MMM d")) · \(self.slots.count) classes"
            }
            if let end = self.uploadedEnd, today > end {
                return "\(name) · ended \(stamp(end, "MMM d"))"
            }
            // Before a term these are its first two weeks, and just before it only some of them are near.
            let soon = self.slots.filter { $0.start < inTwoWeeks() }
            if let first = self.slots.first(where: { !$0.isEvent })?.start, first >= inTwoWeeks() {
                return "\(name) · starts \(stamp(first, "MMM d")) · \(self.slots.count) classes"
            }
            var s = "\(name) · \(soon.count) in the next 14 days"
            if let end = self.uploadedEnd { s += " · through \(stamp(end, "MMM d"))" }
            return s
        }
        w.hasUpload = { [unowned self] in self.uploadedName != nil }
        w.scheduleCleared = { [unowned self] in self.scheduleCleared && self.uploadedName == nil }
        w.scheduleIsNew = { UserDefaults.standard.bool(forKey: "scheduleIsNew") }
        w.calendarRefused = { [unowned self] in self.calendarRefusedAsLastSaid }
        w.onRefresh = { [unowned self] in self.renewCalendarAnswer() }
        w.onClear = { [unowned self] in self.clearSchedule() }
        w.onUpload = { [unowned self] in self.chooseSchedule() }
        w.onPaste = { [unowned self] in self.pasteSchedule() }
        w.onUseCalendar = { [unowned self] in self.useCalendar() }
        w.onGoogleCalendar = { [unowned self] in self.showGoogleCalendar() }
        w.onShowSchedule = { [unowned self] in self.showLectureSchedule() }
        w.onFile = { [unowned self] in self.handleDroppedFile($0) }
        w.classNames = { [unowned self] in self.classNames() }
        w.onRecord = { [unowned self] cls in
            guard !self.isRecording else { return }
            if let cls {
                if self.namesEvent(cls) {
                    self.startEvent(cls, system: false)
                } else {
                    self.recordingEvent = nil; self.name = cls
                    self.recordingSlot = self.matchedSlot(named: cls)
                    self.start()
                }
            } else { self.startAutomatic(system: false) }
        }
        w.onRecordSystem = { [unowned self] cls in
            guard !self.isRecording else { return }
            if let cls {
                if self.namesEvent(cls) {
                    self.startEvent(cls, system: true)
                } else {
                    self.recordingEvent = nil; self.name = cls
                    self.recordingSlot = self.matchedSlot(named: cls)
                    self.startSystemAudio()
                }
            } else { self.startAutomatic(system: true) }
        }
        w.onRecordNew = { [unowned self] system in
            guard !self.isRecording else { return }
            self.startUnnamed(system: system)
        }
        w.onRecordEvent = { [unowned self] system in
            guard !self.isRecording else { return }
            self.startOneOff(system: system)
        }
        w.unsaved = { [unowned self] in self.unsavedRows() }
        w.savingSlots = { [unowned self] in Set(self.saving.compactMap { $0.slot?.key }) }
        w.onUnsaved = { [unowned self] id in self.unsavedClicked(id) }
        w.onStop = { [unowned self] in if self.isRecording { self.stop() } }
        w.onMark = { [unowned self] label in self.mark(label) }
        w.onAddSlides = { [unowned self] in self.addSlidesWhileRecording() }
        w.recordingSlides = { [unowned self] in self.recordingSlideLine() }
        w.onSetup = { [unowned self] in self.showSetup() }
        w.onReplayOnboarding = { [unowned self] in self.showOnboardingTour() }
        w.onMenuBarChange = { [unowned self] in self.applyMenuBar() }
        w.more.onWake = askForNightlyWake
        w.more.apply = { [unowned self] change, wakes in self.changeSetup(change, wakes: wakes) }
        w.more.applyTimes = { [unowned self] times in self.changeClassTimes(times) }
        w.onAdvanced = { [unowned self] in self.showAdvanced() }
        w.onFactoryReset = { [unowned self] in self.confirmFactoryReset() }
        w.onRunAccurate = { [unowned self] in self.runAccurate() }
        w.accurateRunning = { [unowned self] in self.accuratePassRunning() }
        w.onOpenTranscripts = { [unowned self] in self.openTranscripts() }
        w.onOpenInbox = { [unowned self] in self.openInbox() }
        w.onOpenLog = { [unowned self] in self.openLog() }
        w.onFilesChanged = { [unowned self] in self.phoneLink?.folderChanged() }
        w.onDraftToastOpen = { [unowned self] in self.openDraftReady() }
        w.onDraftToastClose = { [unowned self] in self.closeDraftPopup(dismiss: true) }
        w.onWindowClosed = { [unowned self] in self.placeDraftPopup() }
        w.onWindowShown = { [unowned self] in
            self.placeDraftPopup()
            self.findUnsaved()   // one can have been taken away in Finder
        }
        statusWindowCache = w
        return w
    }

    func applicationDidFinishLaunching(_: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = NSMenu()
        item.menu?.delegate = self
        applyMenuBar()
        NotificationCenter.default.addObserver(forName: AppIcon.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        if !CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }) {
            LecternUpdates.shared.isRecording = { [weak self] in self.map { $0.isRecording || $0.converting || $0.isSaving || $0.cutShort != nil || SoftenedCopies.working > 0 } ?? false }
            let launched = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { SoftenedCopies.tidy(recordings: meetingsDir, launched: launched) }
            LecternUpdates.shared.start()
            AppIcon.start()   // the colour chosen in Settings
        }
        NSApp.mainMenu = mainMenu()
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        for recording in finishCutSaves() { removeDraftFiles(of: recording) }
        clearSavedCopies()
        findUnsaved()
        watchForTermination()
        // Closing the lid ends the recording (see tick()). This covers the other way the
        // Mac can go to sleep mid-recording: save what we have first.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { _ in
            guard self.isRecording else { return }
            self.offerRestLater("the Mac went to sleep")
            self.stop(because: "the Mac went to sleep")
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {   // the lid and the screen know by then
                self.offerRest()
                self.phoneLink?.check()
            }
        }
        refresh()

        // `--selftest <folder>`: record 3 s, stop, quit. Proves the main thread stays
        // free while recording and that the file is finalised and moved.
        // `--selftest-lid <folder>`: pretend the lid closes 2 s in; the recording must
        // stop and save by itself before the 6 s watchdog.
        // `--selftest-marks <folder>`: record, place the three marks, stop; the sidecar
        // beside the audio must hold those three timestamps.
        let args = CommandLine.arguments
        if let i = args.firstIndex(where: { $0 == "--selftest" || $0 == "--selftest-lid" || $0 == "--selftest-marks" || $0 == "--selftest-slot" }), i + 1 < args.count {
            let lidTest = args[i] == "--selftest-lid"
            let marksTest = args[i] == "--selftest-marks"
            let slotTest = args[i] == "--selftest-slot"
            saveDirOverride = URL(fileURLWithPath: args[i + 1])
            name = lidTest ? "selftest-lid" : marksTest ? "selftest-marks" : slotTest ? "Calculus" : "selftest"
            if slotTest {
                recordingSlot = ClassSlot(start: Date(), course: "MATH101", kind: "lecture", room: "Hall 1130", className: "Calculus")
            }
            beginRecording()   // straight in: the test is about threading and file handling, not permission
            if lidTest { fakeLidCloseAt = Date().addingTimeInterval(2) }
            if marksTest {
                // The 1 s clock stops a mic recording when the lid is shut. The deadline
                // mark is at 1.2 s, so a closed lid would end the take first and drop it.
                fakeLidCloseAt = Date.distantFuture
                Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in self.mark("didn't follow") }
                Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { _ in self.mark("this matters") }
                Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { _ in self.mark("deadline") }
            }
            Timer.scheduledTimer(withTimeInterval: lidTest ? 6 : 3, repeats: false) { _ in
                if !lidTest {
                    self.stop()
                } else if self.recorder != nil {
                    self.stop()
                    self.status = "FAILED: lid close did not stop the recording"
                }
                self.afterSaves {
                    if marksTest { self.checkSavedMarks() }
                    if slotTest { self.checkSavedSlot() }
                    try? self.status.write(to: self.saveDir.appendingPathComponent("\(self.name)-status.txt"),
                                           atomically: true, encoding: .utf8)
                    NSApp.terminate(nil)
                }
            }
        }

        // `--selftest-schedule <in.txt> <yyyy-MM-dd> <out.json>`: parse a class_schedule text as of that day; write the
        // classes kept and the reminder windows. `--selftest-reminder <folder>`: the reminder's decisions with made-up classes
        // and a stand-in banner; "OK" or what failed goes to <folder>/reminder-status.txt. `--test-reminder`: also show
        // one sample banner for 20 s (its Record button only logs).
        if let i = args.firstIndex(of: "--selftest-schedule"), i + 3 < args.count {
            selftestSchedule(args[i + 1], args[i + 2], args[i + 3]); return
        }
        // `--selftest-google-lectures <events.json> <picks.json> <out.json>`: chosen repeating events become lectures.
        if let i = args.firstIndex(of: "--selftest-google-lectures"), i + 3 < args.count {
            let items = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[i + 1])))) as? [[String: Any]] ?? []
            let picks = (try? JSONDecoder().decode([LecturePick].self, from: Data(contentsOf: URL(fileURLWithPath: args[i + 2])))) ?? []
            let s = calendarLectures(named: items, all: items, picks: picks, source: "google")
            let out: [String: Any] = ["slots": s.map { ["key": $0.key, "label": $0.label, "className": $0.className] }]
            if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: args[i + 3]))
            }
            exit(0)
        }
        // `--selftest-google-ui <events.json> <folder>`: the window that adds a repeating event as a lecture.
        if let i = args.firstIndex(of: "--selftest-google-ui"), i + 2 < args.count {
            let items = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[i + 1])))) as? [[String: Any]] ?? []
            let out = URL(fileURLWithPath: args[i + 2])
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let window = GoogleLecturesWindow(workDir: out, classes: classNames())
            window.fill(events: repeatingEvents(from: items, source: "google"), picks: [])
            window.dump(to: out.appendingPathComponent("google.txt"))
            exit(0)
        }
        // `--selftest-calendar <events.json> <out.json>`: calendar items (Google's API "items" shape) → the classes kept
        if let i = args.firstIndex(of: "--selftest-calendar"), i + 2 < args.count {
            let items = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[i + 1])))) as? [[String: Any]] ?? []
            let s = calendarSlots(items, nicknames: vocabNicknames())
            let out: [String: Any] = ["slots": s.map { ["key": $0.key, "label": $0.label, "className": $0.className, "kind": $0.kind] }]
            if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: args[i + 2]))
            }
            exit(0)
        }
        // `--selftest-event <name> <out.json>`: prepare a one-off event (safe name, class-name refusal, `@noclass` vocab).
        if let i = args.firstIndex(of: "--selftest-event"), i + 2 < args.count {
            let raw = args[i + 1]
            let event = safeEventName(raw)
            var out: [String: Any] = ["name": event, "class": isClassFolderName(event)]
            if !event.isEmpty && !isClassFolderName(event) {
                ensureEventVocab(event)
                let vocab = (try? String(contentsOf: vocabDir.appendingPathComponent("\(event).txt"), encoding: .utf8)) ?? ""
                out["vocab"] = vocab
                out["folder"] = inbox.appendingPathComponent(event).path
                out["events"] = knownEventNames()
            }
            if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: args[i + 2]))
            }
            exit(0)
        }
        // `--selftest-agents`: write the two transcriber agents into LAUNCH_AGENTS_DIR, without launchd. What it says
        // is whether a running pass kept one of them as it was.
        if args.contains("--selftest-agents") {
            guard env["LAUNCH_AGENTS_DIR"] != nil else { exit(1) }
            print(installPipelineAgents(runtimePython(), initialMeetingsDirectory().path) ? "busy" : "written")
            // `--selftest-agents setup`: and then what finishing Set up… with the defaults does to them.
            if args.contains("setup") {
                var s = Setup()   // for the folder they work in already
                s.save = isInICloudDrive(initialMeetingsDirectory()) ? "icloud" : "folder"
                s.meetingsDir = initialMeetingsDirectory().path
                patchAgents(s)
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--selftest-reminder"), i + 1 < args.count {
            selftestReminder(URL(fileURLWithPath: args[i + 1])); return
        }
        // `--selftest-icons <folder>`: the icon colours in the app bundle and what the Dock is given, as icons.txt.
        if let i = args.firstIndex(of: "--selftest-icons"), i + 1 < args.count {
            AppIcon.selftest(URL(fileURLWithPath: args[i + 1])); exit(0)
        }
        // `--selftest-missed <folder> <out.json>`: match timetable slots to recordings and list the misses.
        if let i = args.firstIndex(of: "--selftest-missed"), i + 2 < args.count {
            selftestMissed(URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]))
        }
        // `--selftest-status <folder>`: fill the status window from the real files (MEETINGS_DIR, CACHES_DIR, WATCHDOG, ...
        // say where), write its text to <folder>/status.txt and a picture of it to <folder>/status.png. No mic, no window shown.
        if let i = args.firstIndex(of: "--selftest-status"), i + 1 < args.count {
            let out = URL(fileURLWithPath: args[i + 1])
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            if let d = try? Data(contentsOf: slotsFile), let s = try? JSONDecoder().decode([ClassSlot].self, from: d) { slots = s }
            pastSlots = decodeSlots(pastSlotsFile)
            if let up = loadUpload() {
                uploadedName = up.fileName
                uploadedStart = up.startDate.flatMap(scheduleDay)
                uploadedEnd = up.endDate.flatMap(scheduleDay)
                let read = classes(of: up)
                if slots.isEmpty { slots = read.coming }
                if pastSlots.isEmpty { pastSlots = read.past }
            }
            rememberPastSlots()
            statusWindow().fill(PipelineStatus(health: ["Checking…"]))   // as show() does, then filled again as refresh() does
            let statusStarted = CFAbsoluteTimeGetCurrent()
            let status = readPipelineStatus()
            let statusMs = Int((CFAbsoluteTimeGetCurrent() - statusStarted) * 1000)
            try? "\(statusMs)\n".write(to: out.appendingPathComponent("status-ms.txt"), atomically: true, encoding: .utf8)
            statusWindow().fill(status)
            statusWindow().fillNow(readPipelineStatus())
            statusWindow().setAppIconPickerOpen(true)
            if let job = readCurrentJobs().first(where: { $0.kind == "draft" }) {
                let stage = jobStageTitle(job.stage)
                let body = job.detail.isEmpty ? jobDisplayName(job.name) : "\(jobDisplayName(job.name)) · \(job.detail)"
                statusWindow().showDraftToast(title: stage.isEmpty ? "Drafting transcript" : stage,
                                              body: body, openTitle: nil)
            } else if let ready = readReadyDraft(), ready.failed == nil {
                statusWindow().showDraftToast(title: "Draft transcript ready", body: ready.title, openTitle: "Open")
            }
            statusWindow().dump(toText: out.appendingPathComponent("status.txt"), image: out.appendingPathComponent("status.png"))
            NamingSchemeEditorWindow().dump(toText: out.appendingPathComponent("naming.txt"),
                                            image: out.appendingPathComponent("naming.png"))
            statusWindow().selftestLectureActions(to: out.appendingPathComponent("lecture-actions.txt"))
            // A draft job on the fixture cache: the toast's words, without showing a window.
            if statusWindow().draftToastDump().isEmpty == false {
                try? statusWindow().draftToastDump().write(to: out.appendingPathComponent("draft-toast.txt"),
                                                           atomically: true, encoding: .utf8)
                statusWindow().hideDraftToast()
            }
            statusWindow().setClassListOpen(false)
            statusWindow().setAppIconPickerOpen(false)
            statusWindow().dump(toText: out.appendingPathComponent("status-collapsed.txt"), image: out.appendingPathComponent("status-collapsed.png"))
            try? menuDump().write(to: out.appendingPathComponent("menu.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
        // `--selftest-onboarding <folder>`: page text, a word list from a syllabus, and the launchd
        // environment a finished setup would write. Needs LAUNCH_AGENTS_DIR, SETUP_FILE and MODEL_CONFIG.
        if let i = args.firstIndex(of: "--selftest-onboarding"), i + 1 < args.count {
            runOnboardingSelftest(URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        // `--selftest-intel <folder>`: what an Intel Mac does and says instead. With LECTERN_INTEL=0 only the rules.
        if let i = args.firstIndex(of: "--selftest-intel"), i + 1 < args.count {
            runIntelSelftest(URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        // `--selftest-first-launch <folder> <finish|again|not-now|later>`: a new Mac's first launches, in a home folder
        // of their own. Needs a copy with its own bundle ID: see selftest.sh.
        if let i = args.firstIndex(of: "--selftest-first-launch"), i + 2 < args.count {
            selftestFirstLaunch(URL(fileURLWithPath: args[i + 1]), args[i + 2])
            exit(0)
        }
        if let i = args.firstIndex(of: "--selftest-import"), i + 3 < args.count {
            let url = URL(fileURLWithPath: args[i + 1])
            let day = dayArgument(args[i + 2])
            let loaded = (try? loadSchedule(at: url)) ?? (text: "", boxes: [], image: nil)
            let slots = parseUploadedSchedule(loaded.text, from: day, nicknames: vocabNicknames(), classes: vocabClasses(), boxes: loaded.boxes, image: loaded.image, until: endDateArgument(args), since: startDateArgument(args))
            writeSlotFile(slots, args[i + 3], text: loaded.text)
        }
        // `--selftest-lists <file> <yyyy-MM-dd> <out>`: many small timetables in one run, divided by lines of "=====", and what is read in each: a line
        // for every class and weekday, with its day, start, end, course, kind, class and room between tabs.
        if let i = args.firstIndex(of: "--selftest-lists"), i + 3 < args.count {
            guard let all = try? String(contentsOfFile: args[i + 1], encoding: .utf8) else { exit(1) }
            let day = dayArgument(args[i + 2]), nicknames = vocabNicknames(), classes = vocabClasses()
            let read = all.components(separatedBy: "\n=====\n").map { text -> String in
                let slots = parseUploadedSchedule(text, from: day, nicknames: nicknames, classes: classes)
                let lines = slots.map { [stamp($0.start, "EEE"), stamp($0.start, "HH:mm"), $0.end.map { stamp($0, "HH:mm") } ?? "", $0.course, $0.kind, $0.className, $0.room].joined(separator: "\t") }
                return Set(lines).sorted().joined(separator: "\n")
            }
            try? read.joined(separator: "\n=====\n").write(toFile: args[i + 3], atomically: true, encoding: .utf8)
            exit(0)
        }
        // `--selftest-upload <schedule-upload.json> <yyyy-MM-dd> <file>`: what a launch on that day reads from a kept timetable. The classes to
        // come and those of this month and last month, and then the days a lecture added by hand would have.
        if let i = args.firstIndex(of: "--selftest-upload"), i + 3 < args.count {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: args[i + 1])), let up = try? JSONDecoder().decode(StoredUpload.self, from: data) else { exit(1) }
            let day = dayArgument(args[i + 2]), read = classes(of: up, now: day)
            let term = addedTerm(up.text, now: day, nicknames: vocabNicknames(), classes: vocabClasses())
            func line(_ s: ClassSlot) -> String { s.key + (s.end.map { stamp($0, "-HH:mm") } ?? "") + (s.room.isEmpty ? "" : ", \(s.room)") }
            let lines = read.coming.map(line) + ["past"] + read.past.map(line) + [term.map { "\(scheduleDayString($0.first)) to \(scheduleDayString($0.last))" } ?? "no end"]
            try? lines.joined(separator: "\n").write(toFile: args[i + 3], atomically: true, encoding: .utf8)
            exit(0)
        }
        // `--selftest-import-ui <file> <yyyy-MM-dd> <folder>`: the window a successful upload shows
        // (the timetable and the classes it kept), then Schedule with the Show row. Nothing is written
        // to the real schedule file.
        if let i = args.firstIndex(of: "--selftest-import-ui"), i + 3 < args.count {
            let url = URL(fileURLWithPath: args[i + 1])
            let day = dayArgument(args[i + 2])
            let out = URL(fileURLWithPath: args[i + 3])
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let loaded = (try? loadSchedule(at: url)) ?? (text: "", boxes: [], image: nil)
            let slots = parseUploadedSchedule(loaded.text, from: day, nicknames: vocabNicknames(), classes: vocabClasses(), boxes: loaded.boxes, image: loaded.image)
            let review = ScheduleReviewWindow()
            review.fill(slots: slots, source: url.lastPathComponent)
            review.dump(toText: out.appendingPathComponent("import.txt"), image: out.appendingPathComponent("import.png"))
            review.onCorrect = { parseUploadedSchedule(loaded.text, from: day, nicknames: vocabNicknames(), classes: vocabClasses(), corrections: [$0]) }
            // Thursday 14:00 on the loose fixture is MATH101. A correction has to stick in the window.
            review.correct(day: 5, time: "14:00", course: "PHYS110", kind: "lecture")
            review.dump(toText: out.appendingPathComponent("edit.txt"), image: out.appendingPathComponent("edit.png"))
            /// The correction that is kept, "what was wrong > what is right".
            func saved(_ week: [(weekday: Int, hour: Int, course: String)], _ change: (ScheduleReviewWindow) -> String?) -> String {
                let review = ScheduleReviewWindow()
                var saved = "nothing"
                review.onCorrect = {
                    saved = "\($0.wrong ?? "-") > \($0.right ?? "-")" + ($0.names?.contains("Choir") == true ? $0.newNames.map { ", now \($0[0])" } ?? ", in Choir" : "")
                    return []
                }
                review.fill(slots: week.compactMap { c in
                    guard let start = localCalendar.nextDate(after: Date(), matching: DateComponents(hour: c.hour, minute: 0, weekday: c.weekday), matchingPolicy: .nextTime) else { return nil }
                    return ClassSlot(start: start, course: c.course, kind: "lecture", room: "Hall 1130", className: c.course == "MUS110" ? "Choir" : c.course, end: start.addingTimeInterval(3000))
                }, source: "")
                return change(review) == nil ? saved : "refused, saved \(saved)"
            }
            // The class on Thursday at 14:00 is corrected, or taken out with nil.
            func lines(_ week: [(weekday: Int, hour: Int, course: String)], _ course: String?, _ kind: String = "lecture", at newTime: String? = nil) -> String {
                saved(week) { $0.correct(day: 5, time: "14:00", course: course, kind: kind, newTime: newTime) }
            }
            let two = [(5, 14, "MATH101"), (5, 14, "CS110"), (4, 6, "PHYS110")]   // two at the same time, and one before 07:00
            let choir = [(5, 14, "MUS110")]   // "MUS 110 Concert Choir": its word list, Choir, has no code
            let corrected = [lines(two, "PHYS110", at: "15:00"), lines(two, nil), lines(two, "PHYS110"), lines(two, "MATH101", at: "14:00"),
                             lines(two, "MATH101", at: "14"), lines(two, "PHYS110", "tutorial"), lines(two, "MATH101", at: "6 am"),
                             lines(two, "MATH-101-01"), lines(two, "MATH 1ZA3"), lines(two, "MATH101", at: " "),
                             lines(choir, "MUS110", at: "15:00"), lines(choir, "PHYS110")]
            try? corrected.joined(separator: "\n").write(to: out.appendingPathComponent("edit-lines.txt"), atomically: true, encoding: .utf8)
            // A class that was missed, on a day and at a time without a cell. Three of them cannot be read, one has no time.
            let missed = [("Saturday", "9 am", "math 1300"), ("Thursday", "14:00", "BA 101"), ("Thursday", "14:00", "MATH101"), ("Monday", "10:00", "MATH101  Calculus"),
                          ("Monday", "10:00", "Lab 101"), ("Monday", "10:00", " "), ("Monday", "", "MATH101"), ("Monday", "10:00", "calculus")]
            // Choir has a word list without a code, and it is called something else there.
            let added = missed.map { day, time, course in saved([(5, 14, "MATH101")]) { $0.addForTest(day, time, course) } }
                + [saved([(5, 14, "MATH101"), (4, 9, "Choir")]) { $0.addForTest("Monday", "10:00", "Choir") }]
            try? added.joined(separator: "\n").write(to: out.appendingPathComponent("add-lines.txt"), atomically: true, encoding: .utf8)
            // After the review window closes, Schedule still has to offer Show.
            uploadedName = url.lastPathComponent
            self.slots = slots
            statusWindow().fill(PipelineStatus(health: ["Checking…"]))
            statusWindow().fillNow(readPipelineStatus())
            statusWindow().dump(toText: out.appendingPathComponent("schedule.txt"),
                                image: out.appendingPathComponent("schedule.png"))
            exit(0)
        }
        if let i = args.firstIndex(of: "--selftest-grid"), i + 2 < args.count {
            let day = dayArgument(args[i + 1])
            let boxes = [
                OcrBox(text: "Mon", box: CGRect(x: 0.30, y: 0.90, width: 0.08, height: 0.04)),
                OcrBox(text: "Tue", box: CGRect(x: 0.50, y: 0.90, width: 0.08, height: 0.04)),
                OcrBox(text: "Thu", box: CGRect(x: 0.70, y: 0.90, width: 0.08, height: 0.04)),
                OcrBox(text: "14:00", box: CGRect(x: 0.02, y: 0.70, width: 0.10, height: 0.04)),
                OcrBox(text: "10:00", box: CGRect(x: 0.02, y: 0.50, width: 0.10, height: 0.04)),
                OcrBox(text: "MATH101 lecture Hall 1130", box: CGRect(x: 0.66, y: 0.70, width: 0.20, height: 0.05)),
                OcrBox(text: "MATH101 tutorial Hall B025", box: CGRect(x: 0.46, y: 0.50, width: 0.20, height: 0.05)),
                OcrBox(text: "DSGN100 practical", box: CGRect(x: 0.26, y: 0.70, width: 0.16, height: 0.05)),
            ]
            let slots = parseUploadedSchedule("", from: day, nicknames: vocabNicknames(), classes: vocabClasses(), boxes: boxes, until: endDateArgument(args), since: startDateArgument(args))
            writeSlotFile(slots, args[i + 2])
        }
        if let i = args.firstIndex(of: "--selftest-ocr"), i + 2 < args.count {
            let day = dayArgument(args[i + 1])
            let boxes = ocrBoxes(scheduleTestImage())
            let text = readingOrder(boxes)
            let slots = parseUploadedSchedule(text, from: day, nicknames: vocabNicknames(), classes: vocabClasses(), boxes: boxes, until: endDateArgument(args), since: startDateArgument(args))
            writeSlotFile(slots, args[i + 2], text: text)
        }
        // `--selftest-advanced <folder>`: Advanced settings… rows and a save. Needs LAUNCH_AGENTS_DIR and SETUP_FILE.
        if let i = args.firstIndex(of: "--selftest-advanced"), i + 1 < args.count {
            runAdvancedSelftest(URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        // `--selftest-factory-reset <folder>`: seed non-default choices, reset, and write what remains.
        if let i = args.firstIndex(of: "--selftest-factory-reset"), i + 1 < args.count {
            runFactoryResetSelftest(URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        // `--selftest-system-audio <folder>`: the Inbox file format, the lid rule for this mode,
        // the menu, and a real capture when Screen & System Audio Recording is already allowed
        // and a display or app window is available.
        if let i = args.firstIndex(of: "--selftest-system-audio"), i + 1 < args.count {
            selftestSystemAudio(URL(fileURLWithPath: args[i + 1]))
            return
        }
        // `--selftest-mic-input <folder>`: which microphone a lecture recording would use.
        // Ranking fixtures need no hardware. Live devices are listed; nothing is recorded.
        if let i = args.firstIndex(of: "--selftest-mic-input"), i + 1 < args.count {
            selftestMicInput(URL(fileURLWithPath: args[i + 1]))
            return
        }
        // `--selftest-key-clicks <folder>`: finds and turns down made-up typing. Needs no microphone and reads no keys.
        if let i = args.firstIndex(of: "--selftest-key-clicks"), i + 1 < args.count {
            let folder = URL(fileURLWithPath: args[i + 1])
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let problems = keyClickSelftestProblems(folder)
            let result = problems.isEmpty ? "OK" : "FAILED: " + problems.joined(separator: "; ")
            try? result.write(to: folder.appendingPathComponent("key-clicks-status.txt"), atomically: true, encoding: .utf8)
            exit(problems.isEmpty ? 0 : 1)
        }
        // `--selftest-menubar <folder>`: what the menu bar shows idle and while a recording is drawn.
        if let i = args.firstIndex(of: "--selftest-menubar"), i + 1 < args.count {
            selftestMenuBar(URL(fileURLWithPath: args[i + 1]))
            return
        }
        // `--selftest-bundle-id <folder>`: settings and login item kept under the app's old ID.
        if let i = args.firstIndex(of: "--selftest-bundle-id"), i + 1 < args.count {
            selftestBundleID(URL(fileURLWithPath: args[i + 1]))
            NSApp.terminate(nil)
            return
        }
        // `--selftest-hotkey <folder>`: store and read the start-recording shortcut, dump Settings, try Carbon.
        if let i = args.firstIndex(of: "--selftest-hotkey"), i + 1 < args.count {
            selftestHotKey(URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        // `--selftest-transcript <json> <out>`: word start times a click in Lectures would seek to.
        if let i = args.firstIndex(of: "--selftest-transcript"), i + 2 < args.count {
            selftestTranscript(URL(fileURLWithPath: args[i + 1]), URL(fileURLWithPath: args[i + 2]))
            exit(0)
        }
        // `--selftest-languages <out>`: the language in a class's word list, and which languages the models have together.
        if let i = args.firstIndex(of: "--selftest-languages"), i + 1 < args.count {
            selftestLanguages(URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        // `--selftest-downloads <out>`: the order of the downloads, and what happens when one fails. Nothing is fetched.
        if let i = args.firstIndex(of: "--selftest-downloads"), i + 1 < args.count {
            runDownloadsSelftest(URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        // `--selftest-feedback <folder>`: the links of Help → Report a problem… and Suggest something…. Opens no browser.
        if let i = args.firstIndex(of: "--selftest-feedback"), i + 1 < args.count {
            Feedback.selftest(URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        // The optional account's own checks (account_client.swift, account_sync_tests.swift, account_shelf.swift).
        for (flag, check) in [("--selftest-account-client", accountClientSelftest), ("--selftest-account-sync", accountSyncSelftest),
                              ("--selftest-account-shelf", accountShelfSelftest)] {
            if let i = args.firstIndex(of: flag), i + 1 < args.count { exit(check(URL(fileURLWithPath: args[i + 1]))) }
        }
        // `--selftest-math <out>`: spoken maths → LaTeX, and the notation Lectures would show.
        if let i = args.firstIndex(of: "--selftest-math"), i + 1 < args.count {
            selftestMath(URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        // `--selftest-lecture-search <query> <out>`: Lectures titles that match the query, including spoken text.
        if let i = args.firstIndex(of: "--selftest-lecture-search"), i + 2 < args.count {
            selftestLectureSearch(args[i + 1], URL(fileURLWithPath: args[i + 2]))
            exit(0)
        }
        // `--selftest-cloud-check <base> <key> <out>`: check a mock OpenAI-compatible key.
        if let i = args.firstIndex(of: "--selftest-cloud-check"), i + 3 < args.count {
            selftestCloudCheck(base: args[i + 1], key: args[i + 2], out: URL(fileURLWithPath: args[i + 3]))
            exit(0)
        }
        // `--selftest-lectern-cloud <server> <number> <folder>`: connect an account, and dump the Models page.
        if let i = args.firstIndex(of: "--selftest-lectern-cloud"), i + 3 < args.count {
            let out = URL(fileURLWithPath: args[i + 3]), shown = statusWindow()
            selftestLecternCloud(shown.lecternCloud, server: args[i + 1], number: args[i + 2], folder: out)
            shown.fill(PipelineStatus(health: ["Checking…"]))
            shown.dump(toText: out.appendingPathComponent("models.txt"), image: out.appendingPathComponent("models.png"))
            exit(0)
        }
        // `--selftest-cloud <folder>`: save a cloud client, assign it, and dump the Models page.
        if let i = args.firstIndex(of: "--selftest-cloud"), i + 1 < args.count {
            let out = URL(fileURLWithPath: args[i + 1])
            selftestCloudClients(out)
            statusWindow().fill(PipelineStatus(health: ["Checking…"]))
            statusWindow().dump(toText: out.appendingPathComponent("models.txt"),
                                image: out.appendingPathComponent("models.png"))
            selftestCloudClientsRemoved(out)
            exit(0)
        }
        // `--selftest-word-offer <cases.json> <out.json>`: what a correction offers the class's word list.
        if let i = args.firstIndex(of: "--selftest-word-offer"), i + 2 < args.count {
            selftestWordOffer(URL(fileURLWithPath: args[i + 1]), URL(fileURLWithPath: args[i + 2]))
            exit(0)
        }
        // `--selftest-dictionary <folder>`: list each class dictionary, refresh from documents, dump the Dictionary page.
        if let i = args.firstIndex(of: "--selftest-dictionary"), i + 1 < args.count {
            let out = URL(fileURLWithPath: args[i + 1])
            selftestDictionary(out)
            statusWindow().fill(PipelineStatus(health: ["Checking…"]))
            statusWindow().select(.dictionary)
            statusWindow().dump(toText: out.appendingPathComponent("dictionary.txt"),
                                image: out.appendingPathComponent("dictionary.png"))
            exit(0)
        }
        // `--selftest-canvas <base> <token> <folder>`: connect to a mock Canvas, write unique word lists, dump Integrations.
        if let i = args.firstIndex(of: "--selftest-canvas"), i + 3 < args.count {
            let out = URL(fileURLWithPath: args[i + 3])
            selftestCanvas(base: args[i + 1], token: args[i + 2], folder: out)
            statusWindow().fill(PipelineStatus(health: ["Checking…"]))
            statusWindow().dump(toText: out.appendingPathComponent("integrations.txt"),
                                image: out.appendingPathComponent("integrations.png"))
            statusWindow().setCanvasClassListOpen(false)
            statusWindow().dump(toText: out.appendingPathComponent("integrations-collapsed.txt"),
                                image: out.appendingPathComponent("integrations-collapsed.png"))
            exit(0)
        }
        // `--selftest-canvas-remove <class> <folder>`: drop a pulled Canvas course that is not a class.
        if let i = args.firstIndex(of: "--selftest-canvas-remove"), i + 2 < args.count {
            let out = URL(fileURLWithPath: args[i + 2])
            selftestCanvasRemove(className: args[i + 1], folder: out)
            statusWindow().fill(PipelineStatus(health: ["Checking…"]))
            statusWindow().setCanvasClassListOpen(true)
            statusWindow().dump(toText: out.appendingPathComponent("integrations-removed.txt"),
                                image: out.appendingPathComponent("integrations-removed.png"))
            exit(0)
        }
        // `--selftest-transfer <export> <folder>`: preview an export on Integrations and dump that page.
        if let i = args.firstIndex(of: "--selftest-transfer"), i + 2 < args.count {
            let export = URL(fileURLWithPath: args[i + 1])
            let out = URL(fileURLWithPath: args[i + 2])
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            statusWindow().fill(PipelineStatus(health: ["Checking…"]))
            statusWindow().select(.integrations)
            statusWindow().loadTransferPreviewNow(paths: [export], source: "auto")
            statusWindow().dump(toText: out.appendingPathComponent("integrations.txt"),
                                image: out.appendingPathComponent("integrations.png"))
            exit(0)
        }
        // `--selftest-phone-card <folder>`: Integrations with the link to the iPhone and iPad in each of its states, one file for each.
        if let i = args.firstIndex(of: "--selftest-phone-card"), i + 1 < args.count {
            selftestPhoneCard(URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        // What ended as it should and could not get to the Inbox: there may be a way now. A crash is for the user to save.
        if !args.contains(where: { $0.hasPrefix("--selftest") }) {
            for x in unsaved where x.ticket?.stopped == true && x.ticket?.saved == false && x.seconds > 0 { saveUnsaved(x.id) }
        }
        // `--uitest-flow <audio> <folder>`: play a file through the mic recorder, save, write flow.json.
        // `--uitest-ui <folder>`: click through the window off screen, with pictures and timings.
        if let i = args.firstIndex(of: "--uitest-flow"), i + 2 < args.count {
            uitestFlow(audio: URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]),
                       fast: args.contains("--fast"), className: uitestClassName(args))
            return
        }
        if let i = args.firstIndex(of: "--uitest-ui"), i + 1 < args.count {
            startDraftWatch()
            uitestUI(out: URL(fileURLWithPath: args[i + 1]),
                     script: args.firstIndex(of: "--script").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil },
                     repeats: uitestRepeats(args))
            return
        }
        if args.contains(where: { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }) { return }
        if offerMoveToApplications() {
            NSApp.terminate(nil)
            return
        }
        offerOtherVersion()
        // Classes from before Lectern was on this Mac are not missed ones.
        if UserDefaults.standard.object(forKey: "missedSince") == nil {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "missedSince")
        }
        RecordHotKeyCenter.shared.onPress = { [weak self] in self?.recordFromHotKey() }
        RecordHotKeyCenter.shared.applyFromDefaults()
        migrateLecternSupport()
        moveOldCloudModels()   // before the pipeline and the Models page read them
        installLoginItem()
        comeFromIntel()      // before setup.json and the models are read
        decideOnboarding()   // before the agents: a new install has no folder for them yet
        if runtimeReady() { installPipeline() }
        if loadSetup()?.completed == true {
            // The model that names lectures comes right after these tools, so a first setup has not come to it yet.
            downloads.naming = !accurateToolsReady()
            startDownloads(savedPlan(), recheck: true)
        }
        accountParts = .real
        MainActor.assumeIsolated {
            AccountController.shared.busy = { [unowned self] in self.isRecording || self.converting || self.isSaving || !self.mayLook }
            AccountController.shared.start()
        }
        startReminders(test: args.contains("--test-reminder"))
        startDraftWatch()
        startPhoneLink()
    }

    // MARK: the link to the iPhone and iPad (phone_link.swift)

    /// The link, once this launch has started it. Never in a test run: nothing below reaches it then.
    private(set) var phoneLink: PhoneLinkController?
    /// The recording that was on its way when the link last said so.
    private var phoneArriving: String?

    /// With the link off this asks iCloud nothing.
    func startPhoneLink() {
        let link = PhoneLinkController.shared
        phoneLink = link
        link.shelf = { [unowned self] in self.phoneShelf() }
        link.timetable = { [unowned self] in self.phoneTimetable() }
        phoneTimes.onRead = { [unowned self] in self.phoneLink?.folderChanged() }
        link.onChange = { [unowned self] in self.phoneLinkChanged() }
        phoneArrived = { [unowned self] name, folder in self.arrivedFromPhone(name, in: folder) }
        link.start()
        phoneLinkChanged()
    }

    /// The recordings folder as it is now. nil until someone has said where recordings go, because looking there is the moment macOS asks
    /// about it, and nil while what waits is still being moved to another folder: it would seem to be gone.
    private func phoneShelf() -> PhoneShelf? {
        guard mayLook, !folderPending, movesLeft == 0 else { return nil }
        return makePhoneShelf(root: meetingsDir)
    }

    /// The classes for the iPhone and iPad. Read apart from the reminder's list, which goes only two weeks ahead.
    private lazy var phoneTimes = PhoneTimetableDesk(read: { [unowned self] in
        guard let source = self.phoneClassSource() else { return nil }
        let workDir = self.workDir, root = meetingsDir, vocab = vocabDir
        return { try await readPhoneClassTimes(source, root: root, vocab: vocab, workDir: workDir) }
    }, failed: { appendLog("phone-link: keeping the timetable that was sent last (\($0.localizedDescription))") })

    private let phoneLibrary = PhoneLibrary()

    /// nil on a Mac that never had class times. That is no empty timetable: nobody cleared one.
    private func phoneClassSource() -> PhoneClassSource? {
        if let up = loadUpload() { return .upload(up) }
        // One that is there and can't be read is not a calendar.
        if FileManager.default.fileExists(atPath: uploadFile.path) { return nil }
        if scheduleCleared { return UserDefaults.standard.bool(forKey: "scheduleIsNew") ? nil : .cleared }
        return .calendar(google: googleCalendarConnected(workDir: workDir))
    }

    /// Taken now, on the main thread. What it answers with reads the word lists and the library, after the recordings of that pass.
    private func phoneTimetable() -> (() -> PhoneTimetableDraft?)? {
        guard phoneShelf() != nil, let times = phoneTimes.current(lists: vocabDirStamp(vocabDir)) else { return nil }
        let root = meetingsDir, vocab = vocabDir
        // One made just before a class can be of that one, and not of the class before it.
        let begun = times.slots.filter { $0.start < Date().addingTimeInterval(86_400) }
        let scan = classScan(in: begun, now: Date()), library = phoneLibrary
        return {
            guard let lists = try? phoneClassLists(root: root, vocab: vocab) else { return nil }
            let now = Date(), found = library.recordings(root).map(scan) ?? ClassScan()
            return PhoneTimetableDraft(made: now, times: times, recorded: phoneRecorded(begun, found, now: now), classes: lists)
        }
    }

    /// A recording from the iPhone or iPad is in the Inbox of `folder`, under this name. It is this Mac's, like one made here, and
    /// goes along when another folder was chosen while it arrived.
    func arrivedFromPhone(_ name: String, in folder: URL) {
        savedBeforeSetup([name])   // after Not now nobody has fetched what a draft needs
        moveWaiting(from: folder, only: [name])
    }

    private func phoneLinkChanged() {
        let was = phoneArriving
        phoneArriving = phoneLink?.status.arriving
        if was != nil, phoneArriving != was {
            // It is in the Inbox now, or it did not come. launchd sees the Inbox itself and not the folder of a one-off, so the job is
            // started as after every other arrival. It ends at once when there is nothing.
            kickDraftAgent()
            statusWindowCache?.noteChange()
        }
        statusWindowCache?.phoneLinkChanged()
    }

    /// A new Mac gets the setup window, also when iCloud brought recordings from another one. An unfinished setup
    /// comes back until something is recorded. After that the menu offers it.
    private func decideOnboarding() {
        let saved = loadSetup()
        if saved == nil, UserDefaults.standard.string(forKey: Self.ownFolder) == nil {
            UserDefaults.standard.set("", forKey: Self.ownFolder)
            ownNames = []
        }
        switch setupAtLaunch(saved: saved, installed: lecternWasInstalled(workDir), used: folderIsKnown(saved) && recordingsOnDisk()) {
        case .finished: break
        case .existing: seedExistingSetup()
        case .asks: openSetup(saved ?? Setup())
        case .waits: downloadForUnfinishedSetup()
        }
    }

    /// Someone said where recordings go, or a transcriber works there already. Until then nothing looks into that
    /// folder: in iCloud Drive and Documents that is the moment macOS asks, and the page that explains it comes first.
    private func folderIsKnown(_ s: Setup?) -> Bool {
        s?.meetingsDir.isEmpty == false || !launchAgentEnv("meeting-transcriber", "MEETINGS_DIR").isEmpty
    }

    /// Nobody has said where class times come from: no upload, no Google sign-in in Lectern, and macOS has never been asked
    /// about the calendar. Start with none. macOS asks when someone picks the calendar, not over the first launch.
    /// The sign-in of a Google Calendar MCP is no answer: it was made for another program. Use calendar is what reads it.
    /// An update makes macOS forget what it was told, so class times that were read before count as an answer too.
    private func startWithoutSchedule(neverAsked: Bool = EKEventStore.authorizationStatus(for: .event) == .notDetermined) {
        guard neverAsked, loadUpload() == nil, !FileManager.default.fileExists(atPath: lecternGoogleTokenURL(workDir).path),
              !FileManager.default.fileExists(atPath: slotsFile.path) else { return }
        scheduleCleared = true
        UserDefaults.standard.set(true, forKey: "scheduleIsNew")   // and nobody cleared one
    }

    private func openSetup(_ s: Setup, _ wanted: OnboardingWindow.Kind = .setup) {
        // The questions are open already, and the answers so far stay. So does a page that waits for macOS.
        if setupOpen, (asksNow && !s.completed) || onboarding.busy {
            NSApp.activate(ignoringOtherApps: true)
            onboarding.window.makeKeyAndOrderFront(nil)
            return
        }
        setupOpen = true
        var now = s
        // After Not now the walkthrough plays too, and leaves the answers open.
        let asks = !s.completed && !(wanted == .tour && s.notNow == true)
        if asks {
            savedThere = s.folderOpen == true
            folderPending = savedThere || !folderIsKnown(s)
            startWithoutSchedule()
            // iCloud Drive is the choice to start with only where there is one.
            if s.meetingsDir.isEmpty, s.save == "icloud", !iCloudDriveOn() { now.save = "local" }
            // Someone changed the jobs by hand, and setup was never finished. The answers go into those jobs, so they start from them.
            if s.host.isEmpty { now.host = accurateHost() }
            let when = launchAgentEnv("meeting-transcriber", "TRANSCRIBE_WHEN")
            if s.when == "soon", when == "plugged" || when == "overnight" { now.when = when }
            if now.host.isEmpty, s.overnight == "leave", nightHours() == "0 0" {   // that is never
                now.overnight = "skip"
                now.accurateModel = "off"   // Draft only, unless a pair was picked on the Models page
            }
            writeSetup(now)   // the file says setup is not finished, so the next launch opens this window again
            downloadForUnfinishedSetup()
        }
        // The Models page can have changed the pair since setup.json was written.
        if let saved = savedModelChoice() {
            now.fastModel = saved.fast
            now.accurateModel = saved.accurate
            now.modelLevel = saved.level ?? ""
        }
        onboarding.present(now, asks ? .first : wanted)
    }

    private func setupClosed() {
        setupOpen = false
        // A folder that was tried and not used after all.
        if let tried = setupFolder, !sameFolder(tried.dir, meetingsDir) { removeMadeFolders(tried.made) }
        setupFolder = nil
        guard var s = loadSetup(), !s.completed else { return }
        // Not now still leaves a Lectern that records and transcribes, in the folder it starts with.
        moveFromBeforeTheQuestion(s)
        if s.notNow == nil { ownWaits(in: meetingsDir) }   // the file doesn't tell any more that version 0.0.18 recorded
        s.notNow = true
        let start = folderPending
        if start { s = withFolderInUse(s) }
        s.folderOpen = nil
        writeSetup(s)
        guard start else { folderIsChosen(); return }
        // As with Continue: macOS may ask Lectern about the folder now, so not on the main thread, and nothing else looks
        // into it before the answer. The transcriber, which is asked for itself, comes after that.
        let dir = meetingsDir
        DispatchQueue.global(qos: .userInitiated).async {
            let problem = makeMeetingsFolders(dir).problem
            DispatchQueue.main.async {
                guard sameFolder(dir, meetingsDir) else { return }   // another one was chosen meanwhile
                self.folderIsChosen()
                if let problem, self.status.isEmpty { self.status = problem }
                if runtimeReady() { self.installPipeline() }
                self.statusWindowCache?.noteChange()
            }
        }
    }

    /// Nobody has chosen the folder in use. The file says which it is all the same, or turning iCloud Drive on or off
    /// would move the app and leave the transcriber and the recordings behind.
    private func withFolderInUse(_ s: Setup) -> Setup {
        var s = s
        s.save = isInICloudDrive(meetingsDir) ? "icloud" : "local"
        s.meetingsDir = meetingsDir.standardizedFileURL.path
        return s
    }

    /// An import has put these files in the Inbox of `folder`, the recordings folder when it began.
    func imported(_ names: [String], into folder: URL) {
        savedBeforeSetup(names)
        moveWaiting(from: folder, only: Set(names))
    }

    /// A recording is in the Inbox, and setup isn't finished: now there is something to fetch a draft's files for. While
    /// the first question is open, the next launch would not know of that recording, so the file says where it is.
    private func savedBeforeSetup(_ names: [String]) {
        guard !names.isEmpty, let s = loadSetup(), !s.completed else { return }   // an import can bring nothing
        // Without a list, what was there before is this Mac's as far as it might have gone along until now.
        let before = ownNames ?? (mayTakeAlong ? waitingFiles(in: meetingsDir).map(\.lastPathComponent) : [])
        ownNames = before + names.filter { !before.contains($0) }
        ownWaits(in: meetingsDir)
        if folderPending {
            savedThere = true
            var kept = withFolderInUse(s)
            kept.folderOpen = true
            writeSetup(kept)
        }
        downloadForUnfinishedSetup()
    }

    /// All that a recording can still wait for is a download.
    private func folderIsChosen() {
        folderPending = false
        unsay(Self.whenAnswered, waitsForDownload ? Self.whenDownloaded : "")
    }

    /// Continue on the folder page. Making the folder is where macOS asks about Documents, iCloud Drive or a disk,
    /// so that happens off the main thread and the page waits. `now`: a first setup uses the folder from here on.
    /// Later, Set up… only learns whether it can, and changes it with Save.
    private func useSetupFolder(_ chosen: Setup, now: Bool, _ done: @escaping (String?) -> Void) {
        let dir = resolvedMeetingsDirectory(normalizedSetup(chosen))
        // The folder in use isn't tried again. Its disk may be unplugged, and the model can be changed all the same.
        guard now || !sameFolder(dir, meetingsDir) else { done(nil); return }
        // Its folders would be taken for classes there.
        if (dir.resolvingSymlinksInPath().path + "/").hasPrefix(inbox.resolvingSymlinksInPath().path + "/") {
            done("Choose a folder outside Lectern's Inbox.")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let (made, problem) = makeMeetingsFolders(dir)
            DispatchQueue.main.async {
                if let problem {
                    removeMadeFolders(made)
                    done(problem)
                    return
                }
                var left: [URL] = []
                if let last = self.setupFolder, !sameFolder(last.dir, dir) {
                    left = last.made
                    removeMadeFolders(left)
                    self.setupFolder = nil
                }
                self.setupFolder = (dir, (self.setupFolder?.made ?? []) + made)
                if now {
                    let takes = self.mayLook && self.mayTakeAlong
                    let old = takes ? meetingsDir : dir
                    let stays = sameFolder(meetingsDir, dir) ? nil : self.staysBehind()
                    let only = self.ownOnly(in: old)
                    // Before the move, or the next change would leave them there. One that is still under way brings some, too.
                    if takes, !sameFolder(old, dir) {
                        if self.movesLeft > 0 || waitingRecordings(in: old) > 0 { self.ownWaits(in: dir) }
                        // All of it goes, so all of it is this Mac's, also where another Mac's will be beside it.
                        if only == nil { self.ownNames = Array(Set(self.ownNames ?? []).union(waitingFiles(in: old).map(\.lastPathComponent))) }
                    }
                    var s = chosen
                    s.meetingsDir = dir.path
                    s.folderOpen = nil
                    writeSetup(s)
                    self.folderIsChosen()
                    setMeetingsDirectory(dir)
                    for agent in ["meeting-transcriber", "meeting-transcriber.nightly"] where launchAgentEnv(agent, "MEETINGS_DIR") != dir.path {
                        patchLaunchAgent(agent, updates: ["MEETINGS_DIR": dir.path], inbox: inbox)
                    }
                    if runtimeReady() { self.installPipeline() }
                    self.folderChanged(from: old, only: only, left)
                    self.moveFromBeforeTheQuestion(chosen)
                    if !self.saidStays.isEmpty { self.unsay(self.saidStays) }
                    self.saidStays = stays ?? ""
                    if let stays { self.status = stays }
                    self.statusWindowCache?.noteChange()
                }
                done(nil)
            }
        }
    }

    /// Version 0.0.18 saved in iCloud Drive before anyone had answered, and its setup.json doesn't say so. Not looked for until
    /// there is an answer, because macOS may ask about iCloud Drive then.
    private func moveFromBeforeTheQuestion(_ s: Setup) {
        guard s.notNow == nil, FileManager.default.fileExists(atPath: iCloudMeetingsDirectory().path) else { return }
        moveWaiting(from: iCloudMeetingsDirectory())
    }

    /// One after the other: a folder that is changed twice gets everything the first move is still copying.
    private let moves = DispatchQueue(label: "Lectern.moves", qos: .userInitiated)
    /// How many folders are still being emptied.
    private var movesLeft = 0

    /// The folder has changed, and the jobs with it. What was recorded so far stays in the old one, and is not missing because of that.
    private func folderChanged(from old: URL, only: Set<String>?, _ made: [URL] = []) {
        if !sameFolder(old, meetingsDir) {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "folderSince")
            // One from the iPhone or iPad can still land in the old Inbox, where no job looks. So that is emptied again after it.
            phoneLink?.folderMoved { [weak self] in self?.moveWaiting(from: old, only: only) }
        }
        moveWaiting(from: old, only: only, made)
    }

    /// What waits in `old` comes along to the folder in use. `made` are folders there that this setup made. They go too, once
    /// they are empty. `only`: as in takeAlong.
    private func moveWaiting(from old: URL, only: Set<String>? = nil, _ made: [URL] = []) {
        let new = meetingsDir
        guard !sameFolder(old, new) else { return }
        movesLeft += 1
        moves.async {
            let left = takeAlong(from: old, to: new, only: only)
            DispatchQueue.main.async {
                self.movesLeft -= 1
                self.phoneLink?.folderChanged()
                if !sameFolder(old, meetingsDir) {
                    // The words of the last lecture. Its transcript is made in the new folder, and nothing takes them away here.
                    if only?.contains("live-draft.json") != false, !(self.endingDrafts + [self.livePublished].compactMap { $0 }).contains(where: { sameFolder($0.deletingLastPathComponent(), old) }) { removeLiveWords(old.appendingPathComponent("live-draft.json")) }
                    removeMadeFolders(made)
                }
                switch left {
                case 0?: break
                case nil: self.status = "Could not look for waiting recordings and word lists in \(iCloudDisplayPath(old)), because its disk is not connected."
                case 1?: self.status = "Could not move 1 recording. It is still in \(iCloudDisplayPath(old))."
                case let n?: self.status = "Could not move \(n) recordings. They are still in \(iCloudDisplayPath(old))."
                }
                kickDraftAgent()
                self.statusWindowCache?.noteChange()
            }
        }
    }

    /// Until the models are chosen: Lectern's own tools, and what a draft needs once there is something to transcribe.
    /// Someone who has picked a model on the Models page gets that one.
    private func downloadForUnfinishedSetup() {
        var plan = savedPlan()
        if savedModelChoice() == nil { plan.upTo = isRecording || (mayLook && recordingsOnDisk()) ? .draft : .tools }
        startDownloads(plan)
    }

    @objc private func showSetup() { openSetup(loadSetup() ?? Setup()) }
    /// Help → How Lectern works, and Settings → Rerun onboarding…. Only the walkthrough.
    @objc private func showOnboardingTour() { openSetup(loadSetup() ?? Setup(), .tour) }
    @objc private func showAdvanced() { advancedWindow.show() }

    /// Settings → Factory reset…. Asks first, then puts every choice back to a new install.
    private func confirmFactoryReset() {
        if isRecording || isSaving {
            let busy = NSAlert()
            busy.messageText = isRecording ? "Stop the recording first" : "The last recording is still being saved"
            busy.informativeText = isRecording ? "Factory reset waits until the current recording is saved." : "Try again in a moment."
            busy.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            busy.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Factory reset Lectern?"
        alert.informativeText = factoryResetQuestion(phoneLinkOn: phoneLinkUse.status().isOn)
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        if let account = MainActor.assumeIsolated({ AccountController.shared.resetWarning }) { alert.informativeText += " " + account }
        if #available(macOS 11, *) { alert.buttons.first?.hasDestructiveAction = true }
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        MainActor.assumeIsolated { AccountController.shared.forgetThisMac() }
        applyFactoryReset()
    }

    /// The link to the iPhone and iPad goes first, while it still knows what this Mac is called in iCloud.
    private func applyFactoryReset() {
        guard !resetWaits else { return }
        guard phoneLinkUse.status().isOn else { putFactorySettingsBack(); return }
        resetWaits = true
        status = Self.leavingPhoneLink
        statusWindowCache?.noteChange()
        turnPhoneLinkOff { [weak self] problem in
            guard let self else { return }
            self.resetWaits = false
            if self.status == Self.leavingPhoneLink { self.status = "" }
            // One can have begun while iCloud was asked. It is not disturbed.
            guard !self.isRecording else {
                self.status = "The factory reset was not done, because a recording has started. The link to your iPhone and iPad is off."
                self.statusWindowCache?.noteChange()
                return
            }
            self.putFactorySettingsBack(phoneProblem: problem)
            if !problem.isEmpty { self.status = problem }
        }
    }
    private var resetWaits = false
    private static let leavingPhoneLink = "The factory reset begins when this Mac is removed from your iCloud."

    private func putFactorySettingsBack(phoneProblem: String = "") {
        _ = factoryResetLectern()
        // A Mac that was never asked about its calendar starts without class times again, and isn't asked by a reset.
        startWithoutSchedule()
        if scheduleCleared, var s = loadSetup() {
            s.schedule = "later"
            writeSetup(s)
        }
        asked = [:]
        slots = []
        pastSlots = []
        uploadedName = nil
        uploadedStart = nil
        uploadedEnd = nil
        applyMenuBar()
        RecordHotKeyCenter.shared.applyFromDefaults()
        fetchSchedule()
        statusWindowCache?.reloadAfterFactoryReset(phoneProblem: phoneProblem)
        refresh()
    }

    // MARK: what install.sh leaves to the app
    // install.sh builds Lectern.app. After that, the app installs its private Python and ffmpeg
    // in Application Support/Lectern/runtime, downloads the models the current choice needs, and
    // installs the accurate pass's tools (mlx-audio) when that pass runs on this Mac.

    /// The library's folders and the agents that work in it. While the first Set up… is open nobody has said where
    /// that is, and making it early left an empty Meetings folder in iCloud Drive whatever the answer was.
    private func installPipeline(_ install: () -> [String] = refreshPipelineAgents) {
        guard !folderPending else { return }
        let new = launchAgentEnv("meeting-transcriber", "MEETINGS_DIR").isEmpty
        let notes = install()
        if status.isEmpty, !notes.isEmpty { status = notes.joined(separator: " ") }
        // New agents have the defaults. What was chosen before there were any, in Set up…, Settings or Advanced
        // settings…, reaches them now.
        if new, let s = loadSetup(), !s.meetingsDir.isEmpty { patchAgents(s) }
    }

    /// The agents run on Lectern's Python, so they are written when it is here. Another machine for the overnight pass is
    /// read from its agent, so the plan can be a different one now.
    private func toolsArrived(_ install: () -> [String] = refreshPipelineAgents) {
        if status == noPythonYet { status = "" }
        comeFromIntel()   // what had to wait for a transcript when Lectern opened
        installPipeline(install)
        if loadSetup()?.completed == true { startDownloads(savedPlan()) }
    }

    /// Something may be waiting for it, from this launch or an earlier one.
    private func draftModelArrived() {
        unsay(Self.whenDownloaded)
        if mayLook, inboxRecordings(known: [])?.isEmpty == false { kickDraftAgent() }
    }

    private static let whenDownloaded = intelMac ? "It is transcribed at night, once the downloads are done." : "It is transcribed when the downloads are done."
    private static let whenAnswered = intelMac ? "It is transcribed the night after you have chosen where recordings go." : "It is transcribed when you have chosen where recordings go."
    private var waitsForDownload: Bool { downloads.plan != nil && !downloads.draftsReady }
    /// What the recording that was just saved waits for, or nil when it is transcribed now.
    private var waitsFor: String? { folderPending ? Self.whenAnswered : waitsForDownload ? Self.whenDownloaded : draftWaits() }

    /// Takes that out of what the app said last. It can go on: "(stopped because the lid was closed)".
    private func unsay(_ sentence: String, _ instead: String = "") {
        if !instead.isEmpty { status = status.replacingOccurrences(of: sentence, with: instead) }
        else if status.hasSuffix(sentence) { status = "" }
        else { status = status.replacingOccurrences(of: " " + sentence, with: "") }
    }

    /// Why the accurate pass did not start when someone asked for it, once a model is chosen or what was missing has come.
    func unsaySkipped() {
        if status.hasPrefix("Accurate pass skipped") || status.hasPrefix("Accurate pass is off") { status = "" }
    }

    /// Fetch what `plan` needs, in the background. A test copy (LAUNCH_AGENTS_DIR) downloads nothing.
    /// `anyNetwork`: someone picked it just now, so it comes over a hotspot too.
    private func startDownloads(_ plan: DownloadPlan, recheck: Bool = false, anyNetwork: Bool = false) {
        unsaySkipped()
        guard env["LAUNCH_AGENTS_DIR"] == nil else { return }
        downloads.want(plan, recheck: recheck, anyNetwork: anyNetwork)
    }

    /// The saved pair, as the pipeline reads it. Start and the Models page write it.
    private func savedPlan() -> DownloadPlan {
        let saved = savedModelChoice(), catalog = loadModelCatalog()
        return DownloadPlan(fast: saved?.fast ?? catalog?.defaultFast ?? "cohere-nano",
                            accurate: saved?.accurate ?? catalog?.defaultAccurate ?? "cohere2", host: accurateHost())
    }

    /// Download what the current choice needs, after the Models page changed it. An overnight model comes over a hotspot
    /// only when it was the one that was picked.
    func downloadChosenModels(overnight: Bool) {
        startDownloads(savedPlan(), recheck: true, anyNetwork: overnight)
    }

    /// How far they are, for the line under the walkthrough.
    private func setupDownloads() -> SetupDownloads {
        if env["LAUNCH_AGENTS_DIR"] != nil { return SetupDownloads(ready: true) }
        let held = downloads.stoppedBy == .metered
        return SetupDownloads(part: downloads.current, ready: downloads.allReady, draftsReady: downloads.draftsReady,
                              failed: downloads.stoppedBy != nil && !held, held: held, line: downloads.line(exact: true))
    }

    /// The questions are answered. Everything is applied here, and what is still missing downloads by itself.
    private func finishSetup(_ chosen: Setup, _ kind: OnboardingWindow.Kind) -> [String] {
        let before = loadSetup(), folder = meetingsDir, pair = savedModelChoice(), only = ownOnly(in: meetingsDir)
        var s = normalizedSetup(chosen)
        s.completed = true
        // The first setup doesn't ask where class times come from. Settings → General then shows Not yet.
        if kind == .first, scheduleCleared { s.schedule = "later" }
        // Nothing changed. Settings → Models can have changed the pair since setup.json was written.
        if let pair, pair.fast == s.fastModel, pair.accurate == s.accurateModel, let before, before.completed, normalizedSetup(before) == s { return [] }
        s.folderOpen = nil
        writeSetup(s)   // first: the agents' folder and the next launch are read from it
        folderIsChosen()
        // Without its Python there is nothing to run yet. The agents follow when it has arrived.
        var notes = runtimeReady() ? refreshPipelineAgents() : []
        takeWordLists(from: folder, to: expandPath(s.meetingsDir))   // before applySetup writes new ones there
        notes += applySetup(s)
        folderChanged(from: folder, only: only)
        if kind == .first { downloads.naming = true }
        // Set up… closes, so nothing there could say that a model waits for another network.
        startDownloads(savedPlan(), anyNetwork: kind == .setup && (pair?.fast != s.fastModel || pair?.accurate != s.accurateModel))
        NSApp.setActivationPolicy(.regular)
        statusWindowCache?.noteChange()
        guard kind == .first else { return notes }
        if status.isEmpty { status = notes.joined(separator: " ") }   // the walkthrough goes on
        return []
    }

    /// One of the choices on Settings → General. It counts at once.
    private func changeSetup(_ change: (inout Setup) -> Void, wakes: Bool?) {
        guard let before = loadSetup(), before.completed else { return }
        var s = before
        // Settings → Models can have changed the pair since setup.json was written. A machine for a pass that was off then stays.
        if let saved = savedModelChoice() {
            s.fastModel = saved.fast
            s.accurateModel = saved.accurate
            s.modelLevel = saved.level ?? ""
        }
        change(&s)
        s = normalizedSetup(s)
        // An Intel Mac has an accurate pass only while another machine does it, so that choice comes and goes with the machine.
        if intelMac, !s.fastModel.isEmpty, s.accurateModel != before.accurateModel || s.host != before.host {
            writeModelChoice(fast: s.fastModel, accurate: s.accurateModel, level: nil)
        }
        writeSetup(s)
        if setupOpen { onboarding.follow(change, wakes: wakes) }
        // Writing the jobs starts them again, so only for what they read.
        if s.when != before.when || s.host != before.host || (s.overnight == "skip") != (before.overnight == "skip")
            || s.claudeSort != before.claudeSort || s.claudeNotes != before.claudeNotes {
            patchAgents(s)
            startDownloads(savedPlan())   // the overnight tools, once that pass runs on this Mac
        }
        statusWindowCache?.noteChange()
    }

    /// Where class times come from, on Settings → General. Only an answer that changed: Recording has a switch of its own for the
    /// reminder. After Clear schedule the calendar is a new answer too.
    private func changeClassTimes(_ times: String) {
        guard let before = loadSetup(), before.completed, times != before.schedule || (times == "calendar" && scheduleCleared) else { return }
        UserDefaults.standard.set(times == "calendar", forKey: "reminderOn")
        if times == "calendar", scheduleCleared {
            scheduleCleared = false
            fetchSchedule()
        }
        changeSetup({ $0.schedule = times }, wakes: nil)
    }

    /// Downloads stop with the app. What has arrived stays, and the next launch goes on from there.
    func applicationWillTerminate(_: Notification) {
        Conversions.end()
        downloads.stop()
    }

    /// Someone may come back from System Settings, where the calendar can be allowed.
    func applicationDidBecomeActive(_: Notification) {
        phoneLink?.check()
        renewCalendarAnswer()
        // Back from System Settings, perhaps. The next run by itself could be 10 minutes away.
        if draftsBlocked()?.hasPrefix("macOS does not let") == true { kickDraftAgent() }
        guard calendarWasRefused, !calendarRefused else { return }
        calendarWasRefused = false
        fetchSchedule()
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag || statusWindowCache?.onlySettingsShown == true { statusWindow().show() }
        return true
    }

    // MARK: record reminder

    private var slotsFile: URL { workDir.appendingPathComponent("classes.json") }
    /// Ended slots from this calendar month and the previous one, so a missed class still shows after the forward cache rolls on.
    private var pastSlotsFile: URL { workDir.appendingPathComponent("past-classes.json") }
    /// Class names taken from the current schedule. Record for class reads this, not the word lists.
    private var classListFile: URL { workDir.appendingPathComponent("class-list.json") }

    /// The last schedule, so reminders work before (or without) the first fetch.
    func readSavedSchedule() {
        if let d = try? Data(contentsOf: slotsFile), let s = try? JSONDecoder().decode([ClassSlot].self, from: d) {
            slots = s
            writeClassList(s)
        }
        pastSlots = decodeSlots(pastSlotsFile)
        rememberPastSlots()
    }

    private func startReminders(test: Bool) {
        if test {
            showBanner(ClassSlot(start: Date(), course: "MATH101", kind: "lecture", room: "Hall 1130", className: "Calculus"), test: true)
        }
        readSavedSchedule()
        fetchSchedule()
        renewCalendarAnswer()
        reminderTimers = [
            Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in self.fetchSchedule() },
            Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
                self.offerRest()
                self.checkReminder()
            },
        ]
    }

    private func loadUpload() -> StoredUpload? {
        guard let data = try? Data(contentsOf: uploadFile) else { return nil }
        return try? JSONDecoder().decode(StoredUpload.self, from: data)
    }

    /// The classes of an upload, with the corrections made on the lecture schedule: those to come, and those of this month and last month.
    private func classes(of up: StoredUpload, now: Date = Date()) -> (coming: [ClassSlot], past: [ClassSlot]) {
        let nicks = vocabNicknames(), codes = vocabClasses(), text = UploadedText(up.text)
        let first = up.startDate.flatMap(scheduleDay), last = up.endDate.flatMap(scheduleDay), corrections = up.corrections ?? []
        return (uploadedScheduleSlots(text, from: now, nicknames: nicks, classes: codes, until: last, since: first, corrections: corrections),
                uploadedPastSlots(text, now: now, nicknames: nicks, classes: codes, until: last, since: first, corrections: corrections))
    }

    private func applySchedule(_ s: [ClassSlot], source: String, past: [ClassSlot]? = nil) {
        rememberPastSlots(extra: past)
        slots = s
        if let data = try? JSONEncoder().encode(s) { try? data.write(to: slotsFile, options: .atomic) }
        writeClassList(s)
        rememberPastSlots(extra: past, replace: past != nil)
        phoneTimesChanged()
        let soon = s.filter { $0.start < inTwoWeeks() }, events = soon.filter(\.isEvent).count
        appendLog("record-reminder: \(soon.count - events) classes\(events == 0 ? "" : ", \(events) events") in the next 14 days, from \(source)"
            + (soon.isEmpty ? s.first.map { ". The first is on \(stamp($0.start, "MMM d"))" } ?? "" : ""))
        statusWindowCache?.noteChange()
    }

    /// The class times were read again, or could not be. The link reads its own the next time it looks.
    private func phoneTimesChanged() {
        phoneTimes.waits = false
        phoneTimes.outdated()
        phoneLink?.folderChanged()
    }

    /// Keep ended slots from this calendar month and the previous one. A successful lookback replaces the cache; otherwise ended slots roll off the forward list into it.
    private func rememberPastSlots(extra: [ClassSlot]? = nil, replace: Bool = false) {
        let now = Date()
        let rolled = endedLookbackSlots(from: slots + pastSlots + (extra ?? []), now: now)
        pastSlots = replace ? endedLookbackSlots(from: (extra ?? []) + slots, now: now) : rolled
        encodeSlots(pastSlots, to: pastSlotsFile)
    }

    /// Merged once per change. The window asks every second.
    private func timetableSlots() -> [ClassSlot] {
        if let keptTimetable { return keptTimetable }
        let merged = mergedSlots(slots + pastSlots)
        keptTimetable = merged
        return merged
    }

    /// The live draft's cache, read again only when it was written: the window asks every second, and by the end of a
    /// lecture the file holds thousands of words. A read in the middle of a write keeps what was there.
    private var liveRead: (file: URL?, modified: Date, committed: Double, words: String) = (nil, .distantPast, 0, "")
    private func readLiveDraft() -> (committed: Double, words: String) {
        guard let cache = liveCache else { return (0, "") }
        if liveRead.file != cache { liveRead = (cache, .distantPast, 0, "") }
        let modified = (try? FileManager.default.attributesOfItem(atPath: cache.path)[.modificationDate] as? Date) ?? .distantPast
        if modified != liveRead.modified, let data = try? Data(contentsOf: cache),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let words = (obj["words"] as? [[String: Any]] ?? []).suffix(60).compactMap { $0["text"] as? String }
            let text = joinedWords(words.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }, obj["language"] as? String ?? englishCode)
            liveRead = (cache, modified, (obj["committed"] as? NSNumber)?.doubleValue ?? 0, (words.count == 60 ? "… " : "") + text)
        }
        return (liveRead.committed, liveRead.words)
    }

    /// What the week, Today and Missed need, taken now on the main thread. The closure reads the library and can run anywhere.
    private func classScan(of slots: [ClassSlot]? = nil, now: Date = Date()) -> () -> ClassScan {
        let scan = classScan(in: slots ?? timetableSlots(), now: now)
        return { scan(nil) }
    }

    /// With nil it reads the recordings itself.
    private func classScan(in timetable: [ClassSlot], now: Date) -> ([LibraryRecording]?) -> ClassScan {
        if timetable.isEmpty { return { _ in ClassScan() } }
        let first = UserDefaults.standard.object(forKey: "missedSince") == nil ? now
            : Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "missedSince"))
        let folder = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "folderSince"))   // long ago where it never changed
        let active: ActiveLecture? = isRecording && !notThisClass   // "New recording" made during a class is not a recording of it
            ? ActiveLecture(slot: recordingSlot, name: name, startedAt: startedAt ?? now) : nil
        return { scanClasses(timetable: timetable, recordings: $0 ?? libraryRecordings(), now: now, since: first, folderSince: folder, active: active) }
    }

    /// One name per class on the schedule, the name a recording is filed under.
    private func writeClassList(_ slots: [ClassSlot]) {
        let names = Array(Set(slots.filter { !$0.isEvent }.map(\.className).filter { !$0.isEmpty })).sorted()
        if let data = try? JSONEncoder().encode(names) { try? data.write(to: classListFile, options: .atomic) }
    }

    /// Clear schedule: no class times at all (no reminders) until an upload, a paste or Use calendar.
    /// Class times come from the Calendar app, and macOS was told not to let Lectern read it.
    private var calendarRefused: Bool {
        guard asksTheCalendar else { return false }
        if let test = env["LECTERN_TEST_CALENDAR"] { return test == "refused" }
        return ![.notDetermined, .fullAccess].contains(EKEventStore.authorizationStatus(for: .event))
    }

    private var asksTheCalendar: Bool { !scheduleCleared && uploadedName == nil && !googleCalendarConnected(workDir: workDir) }

    /// What the window shows. It asks every second, and macOS can take long to answer, so this is the last answer.
    private var calendarRefusedAsLastSaid: Bool {
        guard asksTheCalendar else { return false }
        if let test = env["LECTERN_TEST_CALENDAR"] { return test == "refused" }
        return calendarAnswer.refused
    }
    /// At launch, when Lectern comes to the front and with every refresh of the window. Another answer than before is shown at once.
    private func renewCalendarAnswer() {
        guard asksTheCalendar, env["LECTERN_TEST_CALENDAR"] == nil else { return }
        calendarAnswer.renew { [weak self] in self?.statusWindowCache?.noteChange() }
    }

    private var scheduleCleared: Bool {
        get { UserDefaults.standard.bool(forKey: "scheduleCleared") }
        set { UserDefaults.standard.set(newValue, forKey: "scheduleCleared") }
    }

    /// Class times have a source from now on: a timetable, or a calendar. Settings → General said Not yet until then.
    private func scheduleFound() {
        scheduleCleared = false
        guard var s = loadSetup(), s.schedule == "later" else { return }
        s.schedule = "calendar"
        writeSetup(s)
    }

    @objc private func clearSchedule() {
        let a = NSAlert()
        a.messageText = "Clear the class schedule?"
        a.informativeText = "Lectern forgets \(uploadedName.map { "“\($0)” and " } ?? "")the class times it has, and won't ask to record until you upload or paste a schedule, or choose Use calendar."
        a.addButton(withTitle: "Clear")
        a.addButton(withTitle: "Cancel")
        if #available(macOS 11, *) { a.buttons.first?.hasDestructiveAction = true }
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        try? FileManager.default.removeItem(at: uploadFile)
        try? FileManager.default.removeItem(at: pastSlotsFile)
        clearScheduleOcrCache()
        uploadedName = nil
        uploadedStart = nil
        uploadedEnd = nil
        scheduleCleared = true
        UserDefaults.standard.removeObject(forKey: "scheduleIsNew")
        pastSlots = []
        scheduleReview?.window.close()
        applySchedule([], source: "nothing: the schedule was cleared", past: [])
    }

    private func fetchSchedule() {
        if let up = loadUpload() {
            let read = classes(of: up)
            uploadedName = up.fileName
            uploadedStart = up.startDate.flatMap(scheduleDay)
            uploadedEnd = up.endDate.flatMap(scheduleDay)
            applySchedule(read.coming, source: "uploaded \(up.fileName)", past: read.past)
            return
        }
        uploadedName = nil
        uploadedStart = nil
        uploadedEnd = nil
        if scheduleCleared { phoneTimes.outdated(); return }   // its days have moved on
        let today = Date()
        let haveSchedule = !slots.isEmpty
        phoneTimes.waits = true
        Task {
            var s: [ClassSlot]?
            var past: [ClassSlot]?
            let google = googleCalendarConnected(workDir: self.workDir)
            var source = google ? "Google Calendar" : "the Calendar app"
            do {
                // The same calendar read as the forward cache, widened to this month and the previous one.
                let lookback = missedLookbackDayCount(today)
                let merged = try await calendarClasses(google: google, from: today, days: 14, lookbackDays: lookback, workDir: self.workDir)
                s = forwardSlots(from: merged, now: today)
                past = endedLookbackSlots(from: merged, now: today)
            } catch {
                appendLog("record-reminder: could not read \(source) (\(error.localizedDescription))")
                DispatchQueue.main.async {
                    self.calendarWasRefused = self.calendarRefused
                    self.statusWindowCache?.noteChange()
                }
                if !haveSchedule && canvasURL != nil {
                    // nothing cached yet: the course hub's timetable, which may not match the calendar
                    source = "the course hub's timetable"
                    if let text = try? await canvasTool("class_schedule", ["start": stamp(today, "yyyy-MM-dd"), "days": 14]) {
                        s = parseSchedule(text, from: today, classes: vocabClasses())
                    }
                }
            }
            guard let s else {
                appendLog("record-reminder: keeping the last schedule (\(haveSchedule ? "cached" : "none yet"))")
                DispatchQueue.main.async { self.phoneTimesChanged() }
                return
            }
            DispatchQueue.main.async {
                // A timetable was added in the meantime, or the class times were cleared.
                guard self.uploadedName == nil, !self.scheduleCleared else { self.phoneTimes.waits = false; return }
                self.applySchedule(s, source: source, past: past)
            }
        }
    }

    private func tell(_ title: String, _ body: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = body
        a.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    @objc private func chooseSchedule() {
        guard let url = pickSchedule() else { return }
        importSchedule(from: url)
    }

    private func pickSchedule() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Class schedule"
        panel.message = "A photo, screenshot, PDF, or a calendar file (.ics, .csv, .json, .txt)."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowsOtherFileTypes = true
        var types: [UTType] = [.image, .pdf, .plainText, .commaSeparatedText, .json, .html, .rtf]
        for ext in ["ics", "tsv", "md", "markdown"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        panel.allowedContentTypes = types
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    @objc private func pasteSchedule() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], let url = urls.first {
            importSchedule(from: url)
            return
        }
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let image = images.first, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            DispatchQueue.global(qos: .userInitiated).async {
                let read = readScheduleImage(cg)
                DispatchQueue.main.async {
                    if read.boxes.isEmpty {
                        self.tell("No text in the image", "The paste didn't contain any words Lectern could read.")
                        return
                    }
                    self.finishImport(text: read.text, boxes: read.boxes, name: "Pasted image", image: read.image)
                }
            }
            return
        }
        if let s = pb.string(forType: .string), s.count > 12 {
            finishImport(text: s, boxes: [], name: "Pasted text")
            return
        }
        tell("Nothing to paste", "Copy a schedule image, or the text of a timetable, first.")
    }

    /// A drop on the window: audio or video into the Inbox, anything else as a schedule.
    private func handleDroppedFile(_ url: URL) {
        if isRecordingFile(url) { importRecording(from: url) }
        else { importSchedule(from: url) }
    }

    /// Copy a dropped recording into the Inbox. The transcriber picks it up from there.
    /// A file added for a missed class keeps that slot beside it, so the gap can clear before the transcript is filed.
    private func importRecording(from url: URL, for slot: ClassSlot? = nil) {
        let fm = FileManager.default
        try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        var destName = url.lastPathComponent
        if let slot, recordingStart(fromName: destName) == nil {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm"
            let ext = url.pathExtension
            destName = ext.isEmpty ? "\(f.string(from: slot.start)) \(slot.className)"
                                   : "\(f.string(from: slot.start)) \(slot.className).\(ext)"
        }
        var dest = inbox.appendingPathComponent(destName)
        let stem = dest.deletingPathExtension().lastPathComponent
        let ext = dest.pathExtension
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            let name = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            dest = inbox.appendingPathComponent(name)
            n += 1
        }
        let elsewhere = slot.map { !$0.isEvent && ensureClassVocab($0.className, course: $0.course, timetable: classNames()) } ?? false
        do {
            try fm.copyItem(at: url, to: dest)
            if let slot { writeSlot(slot, notThisClass: false, beside: dest, elsewhere: elsewhere) }
            status = "Saved \(dest.lastPathComponent) into the Inbox" + (waitsFor.map { ". " + $0 } ?? "")
            appendLog("inbox: dropped \(url.lastPathComponent)")
            savedBeforeSetup([dest.lastPathComponent])
            kickDraftAgent()
            refresh()
            statusWindowCache?.noteChange()
        } catch {
            tell("Couldn't add \(url.lastPathComponent)", error.localizedDescription)
        }
    }

    private func chooseMissedRecording(_ slot: ClassSlot) {
        let panel = NSOpenPanel()
        panel.title = "Add a recording"
        panel.message = "A classmate's file for \(slot.className), \(slot.label)."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = recordingFileExts.compactMap { UTType(filenameExtension: $0) }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importRecording(from: url, for: slot)
    }

    private func importSchedule(from url: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let loaded = try loadSchedule(at: url)
                DispatchQueue.main.async { self.finishImport(text: loaded.text, boxes: loaded.boxes, name: url.lastPathComponent, image: loaded.image) }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { self.tell("Couldn't read \(url.lastPathComponent)", message) }
            }
        }
    }

    /// A timetable dropped on the walkthrough, or chosen there. `done` gets the classes it has, or nil when it
    /// can't be used, which an alert has said by then.
    private func importTimetable(_ url: URL, _ done: @escaping (SetupTimetable?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = Result { try loadSchedule(at: url) }
            DispatchQueue.main.async {
                let name = url.lastPathComponent
                switch loaded {
                case .failure(let error):
                    self.tell("Couldn't read \(name)", error.localizedDescription)
                    done(nil)
                case .success(let read):
                    self.findClasses(read.text, read.boxes, read.image) { kept in
                        if let problem = self.keepSchedule(kept, read: read.text, name: name) {
                            self.tell(problem.title, problem.detail)
                            done(nil)
                        } else {
                            // The week can still be open from the picture before this one.
                            if let week = self.scheduleReview, week.window.isVisible {
                                week.show(slots: self.slots, since: self.uploadedStart, until: self.uploadedEnd)
                            }
                            done(SetupTimetable(classes: self.classNames(), hasDates: url.pathExtension.lowercased() == "ics"))
                        }
                    }
                }
            }
        }
    }

    /// A parsed upload is kept and the lecture schedule opens. Start and end of classes are set there.
    private func finishImport(text: String, boxes: [OcrBox], name: String, image: CGImage? = nil) {
        findClasses(text, boxes, image) { kept in
            if let problem = self.keepSchedule(kept, read: text, name: name) {
                self.tell(problem.title, problem.detail)
            } else {
                self.showLectureSchedule()
            }
        }
    }

    /// The part of a timetable to keep, or nil without a class in it (timetableText). Off the main thread, because a
    /// large picture takes seconds. `then` gets it on the main thread.
    private func findClasses(_ text: String, _ boxes: [OcrBox], _ image: CGImage?, _ then: @escaping (String?) -> Void) {
        let nicks = vocabNicknames(), classes = vocabClasses()
        DispatchQueue.global(qos: .userInitiated).async {
            let kept = timetableText(text, boxes: boxes, image: image, from: Date(), nicknames: nicks, classes: classes)
            DispatchQueue.main.async { then(kept) }
        }
    }

    /// Use a timetable from now on. What was wrong with it, or nil. `text` is all that was read.
    private func keepSchedule(_ kept: String?, read text: String, name: String) -> (title: String, detail: String)? {
        guard let kept else {
            appendLog("record-reminder: upload \(name) had no classes. text: \(text.prefix(400))")
            if let last = lastLecture(in: text, before: Date(), nicknames: vocabNicknames(), classes: vocabClasses()) {
                return ("The classes in \(name) are over", "The last one was on \(stamp(last, "MMMM d")). Import the timetable of your next term.")
            }
            return ("No classes in \(name)", "Lectern looks for a course code, such as MATH 101 or Math 101, or a name from a class's word list, next to a start time. Labs, practicals, studios, tutorials, seminars and workshops are left out. Try your school's .ics download, or a sharper screenshot of the whole week. Or type a line for each class, like Mon 10:00 MATH101, copy them, and click Paste schedule on the Schedule page.")
        }
        var previous = loadUpload()
        // The dates of a term that is over are not those of the next timetable.
        if let last = previous?.endDate.flatMap(scheduleDay), last < localCalendar.startOfDay(for: Date()) { previous = nil }
        var up = StoredUpload(fileName: name, text: kept, startDate: previous?.startDate, endDate: previous?.endDate)
        var read = classes(of: up)
        // Nor are those of this term the dates of a timetable that begins after it.
        if read.coming.isEmpty, up.startDate != nil || up.endDate != nil {
            up = StoredUpload(fileName: name, text: kept, startDate: nil, endDate: nil)
            read = classes(of: up)
        }
        if read.coming.isEmpty {
            return ("No classes in that term", "The start or end of classes leaves no class on this schedule. Import again and widen those dates, or leave them unset.")
        }
        if let data = try? JSONEncoder().encode(up) {
            try? data.write(to: uploadFile, options: .atomic)
        }
        UserDefaults.standard.set(true, forKey: "reminderOn")
        scheduleFound()
        uploadedName = name
        uploadedStart = up.startDate.flatMap(scheduleDay)
        uploadedEnd = up.endDate.flatMap(scheduleDay)
        applySchedule(read.coming, source: "uploaded \(name)", past: read.past)
        return nil
    }

    /// Reopen the imported lecture schedule: the week, corrections, and the start and end of classes.
    private func showLectureSchedule() {
        guard let up = loadUpload() else { return }
        let review = scheduleReview ?? ScheduleReviewWindow()
        scheduleReview = review
        review.onCorrect = { [unowned self] in try self.saveCorrection($0) }
        review.onTerm = { [unowned self] start, end in self.saveTerm(start: start, end: end) }
        review.present(slots: slots, source: up.fileName, since: uploadedStart, until: uploadedEnd)
    }

    /// The lecture schedule's term dates. A range with no class in it is refused.
    private func saveTerm(start: Date?, end: Date?) {
        guard var up = loadUpload() else { return }
        if let start, let end, start > end {
            tell("Those dates don't meet", "The start of classes is after the end of classes. Pick an earlier start, or a later end.")
            scheduleReview?.present(slots: self.slots, source: up.fileName, since: uploadedStart, until: uploadedEnd)
            return
        }
        up.startDate = start.map(scheduleDayString)
        up.endDate = end.map(scheduleDayString)
        let read = classes(of: up)
        if read.coming.isEmpty {
            tell("No classes in that term", "The start or end of classes leaves no class on this schedule. Widen those dates, or leave them unset.")
            scheduleReview?.present(slots: self.slots, source: up.fileName, since: uploadedStart, until: uploadedEnd)
            return
        }
        if let data = try? JSONEncoder().encode(up) { try? data.write(to: uploadFile, options: .atomic) }
        uploadedStart = start
        uploadedEnd = end
        applySchedule(read.coming, source: "uploaded \(up.fileName)", past: read.past)
        if setupOpen { onboarding.timetableChanged(classNames()) }
        scheduleReview?.show(slots: read.coming, since: start, until: end)
    }

    /// A correction on the lecture schedule is kept beside the upload, so every later read has it too. The classes with it, or why it can't be kept.
    private func saveCorrection(_ correction: ScheduleCorrection) throws -> [ClassSlot] {
        guard var up = loadUpload() else { throw ScheduleReadError(message: "The timetable is no longer there. Import it again.") }
        var correction = correction
        if correction.wrong == nil, let term = addedTerm(up.text, now: Date(), nicknames: vocabNicknames(), classes: vocabClasses()) {
            correction.first = scheduleDayString(term.first)
            correction.last = scheduleDayString(term.last)
        }
        up.corrections = (up.corrections ?? []) + [correction]
        let read = classes(of: up)
        if correction.wrong == nil, Set(read.coming.map(weeklyKey)).isSubset(of: slots.map(weeklyKey)) {
            throw ScheduleReadError(message: uploadedEnd.map { "The end of classes is \(stamp($0, "MMM d")), and there is no such lecture before that. Set a later end of classes first." }
                ?? "The classes on this timetable end before there is another such lecture.")
        }
        try JSONEncoder().encode(up).write(to: uploadFile, options: .atomic)
        applySchedule(read.coming, source: "corrected \(up.fileName)", past: read.past)
        if setupOpen { onboarding.timetableChanged(classNames()) }
        return read.coming
    }

    private func useCalendar() {
        try? FileManager.default.removeItem(at: uploadFile)
        uploadedName = nil
        uploadedStart = nil
        uploadedEnd = nil
        scheduleFound()
        scheduleReview?.window.close()
        fetchSchedule()
    }

    private func showGoogleCalendar() {
        let window = googleLectures ?? GoogleLecturesWindow(workDir: workDir, classes: classNames())
        window.onChange = { [weak self] in
            guard let self else { return }
            // Someone who signs in, or picks lectures there, wants class times.
            if googleCalendarConnected(workDir: self.workDir) { self.scheduleFound() }
            self.fetchSchedule()
        }
        googleLectures = window
        window.present()
    }

    /// The class in its reminder window (10 to 17 min after its calendar start) not asked about yet.
    private func dueSlot(at now: Date) -> ClassSlot? {
        slots.first { now >= $0.start.addingTimeInterval(reminderFrom)
            && now <= $0.start.addingTimeInterval(reminderUntil) && asked[$0.key] == nil }
    }

    /// Someone is at the Mac: input in the last 2 minutes, the screen unlocked, and the lid open unless there is a microphone that works without.
    private func macInUse() -> Bool {
        if let o = inUseOverride { return o }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        return idle < idleLimit && !locked && (!lidClosed() || MicInput.selected().map(lidCutsOff) == false)
    }

    private func checkReminder(now: Date = Date()) {
        guard UserDefaults.standard.bool(forKey: "reminderOn"), !isRecording,
              let s = dueSlot(at: now), macInUse() else { return }
        if bannerAction != nil {
            guard let cut = cutShort, s.key != cut.slot?.key, s.start > cut.at else { return }
            cutShort = nil   // the next class has begun
        }
        asked[s.key] = now
        if let n = notifier { n(s); return }
        asked = asked.filter { now.timeIntervalSince($0.value) < 3 * 86_400 }
        UserDefaults.standard.set(asked, forKey: "reminderAsked")
        showBanner(s)
        appendLog("record-reminder: asked about the \(s.key)")
    }

    /// A banner like a notification, top right: Record or Not now. No sound and no focus taken (it shows up in
    /// lectures); it closes by itself when the reminder window ends, or when a recording starts.
    private func showBanner(_ s: ClassSlot, test: Bool = false) {
        let saved = s.isEvent ? "saved in “\(s.className)”" : "saved as “\(s.className)”"
        showBanner(s.isEvent ? "Record \(s.className)?" : "Record the \(s.course) \(s.kind)?",
                   "Started \(stamp(s.start, "HH:mm"))\(s.room.isEmpty ? "" : " in \(s.room)") · \(saved)",
                   until: test ? Date().addingTimeInterval(20) : s.start.addingTimeInterval(reminderUntil))
        bannerSlot = test ? nil : s
    }

    private func showBanner(_ question: String, _ about: String, until: Date) {
        closeBanner()
        guard let screen = NSScreen.main else { return }
        let title = label(question, weight: .semibold)
        let body = label(about, size: 12, color: .secondaryLabelColor)
        let buttons = hstack([spacer(), glassButton("Not now", target: self, action: #selector(bannerNotNow)),
                              glassButton("Record", symbol: "record.circle", role: .destructive, target: self, action: #selector(bannerRecord))])
        let content = vstack([title, body, buttons], spacing: 3)
        content.setCustomSpacing(10, after: body)
        // A long room or class name shortens instead of widening the banner.
        for line in [title, body] { line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        for row in content.arrangedSubviews { row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        let w: CGFloat = 360, h = ceil(content.fittingSize.height) + 28, vf = screen.visibleFrame
        let p = NSPanel(contentRect: NSRect(x: vf.maxX - w - 12, y: vf.maxY - h - 12, width: w, height: h),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        let fx = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        fx.material = .popover; fx.state = .active
        fx.wantsLayer = true; fx.layer?.cornerRadius = 16; fx.layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: fx.topAnchor, constant: 14),
            content.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -14),
        ])
        p.contentView = fx
        p.orderFrontRegardless()
        banner = p
        Timer.scheduledTimer(withTimeInterval: max(5, until.timeIntervalSinceNow), repeats: false) { [weak p] _ in
            if p != nil && self.banner === p { self.closeBanner(); self.letUpdateInstall() }
        }
    }

    @objc private func bannerRecord() {
        let s = bannerSlot, rest = bannerAction
        closeBanner()
        if let rest { rest(); return }
        guard let s else { appendLog("record-reminder: test banner: Record clicked"); return }
        guard !isRecording else { return }
        if s.isEvent { startEvent(s.className, system: false) }
        else { recordingEvent = nil; name = s.className; recordingSlot = s; start() }
        appendLog("record-reminder: recording “\(s.className)” from the reminder")
    }

    @objc private func closeBanner() {
        banner?.orderOut(nil)
        banner = nil
        bannerSlot = nil
        bannerAction = nil
    }

    @objc private func bannerNotNow() {
        if bannerAction != nil {
            if let slot = cutShort?.slot {   // nor does the reminder ask, when it has not come to that yet
                asked[slot.key] = Date()
                UserDefaults.standard.set(asked, forKey: "reminderAsked")
            }
            cutShort = nil
        }
        closeBanner()
        letUpdateInstall()
    }

    // MARK: the rest of a class whose recording was cut short

    /// A recording that the lid, sleep or an unplugged microphone ended before its class was over. The reminder does not
    /// come back for a class that it has asked about.
    private var cutShort: (was: RecordingTicket, source: RecordSource, app: (id: String, name: String), at: Date, why: String, slot: ClassSlot?, until: Date)?
    private var bannerAction: (() -> Void)?

    /// Call this before `stop`, which forgets what was recorded.
    private func offerRestLater(_ why: String) {
        guard isRecording, let source = recordSource else { return }
        let was = ticket(), now = Date()
        let slot = slotBeingRecorded()
        let until = slot.map(slotClose) ?? was.startedAt.addingTimeInterval(defaultLectureLength)
        guard until > now else { cutShort = nil; return }
        cutShort = (was: was, source: source, app: (id: systemAudioBundleID, name: systemAudioAppName), at: now, why: why, slot: slot, until: until)
    }

    /// Ask once somebody is back at the Mac while the class goes on.
    private func offerRest() {
        guard let cut = cutShort, bannerAction == nil else { return }
        guard Date() < cut.until else { cutShort = nil; letUpdateInstall(); return }
        guard !isRecording, macInUse() else { return }
        let name = cut.was.name == "Meeting" ? "" : cut.was.name
        showBanner(name.isEmpty ? "Record the rest?" : "Record the rest of \(name)?",
                   "Stopped at \(stamp(cut.at, "HH:mm")) because \(cut.why)", until: cut.until)
        guard banner != nil else { return }   // no screen yet
        bannerAction = { [unowned self] in self.recordRest(cut.was, cut.source, cut.app) }
        appendLog("record: offered the rest of \(cut.was.name)")
    }

    private func recordRest(_ was: RecordingTicket, _ source: RecordSource, _ app: (id: String, name: String)) {
        guard !isRecording else { return }
        name = was.name
        recordingEvent = was.event
        recordingSlot = was.slot
        notThisClass = was.notThisClass
        guard source == .systemAudio else { start(); return }
        if refusedInTest() { return }
        systemAudioBundleID = app.id
        systemAudioAppName = app.name
        beginSystemAudioRecording()
    }

    /// Watch the fast pass so a draft popup can say when the transcript is ready.
    private func startDraftWatch() {
        draftWatch?.invalidate()
        checkDraftJob()
        draftWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkDraftJob()
        }
    }

    private static let draftIsReady = intelMac ? "Transcript ready" : "Draft transcript ready"
    private static let draftFailed = intelMac ? "Transcript failed" : "Draft failed"

    private func checkDraftJob() {
        let jobs = readCurrentJobs(), job = jobs.first { $0.kind == "draft" }
        let ready = readReadyDraft()
        // A pass that began, ended or went on to the next lecture: the state of one from the iPhone or iPad can be another.
        let passes = jobs.map { "\($0.kind) \($0.name)" } + (ready.map { ["\($0.finished)"] } ?? [])
        if passes != passesSeen {
            passesSeen = passes
            phoneLink?.folderChanged()
        }
        if let job, draftsSince == nil { draftsSince = job.started ?? Date() }
        restoreDraftPopup()
        // Only a draft that finished after the first one this launch saw is news. A file left from
        // days ago is not, even when a new draft was just stopped.
        let news = ready.map { r in
            Date().timeIntervalSince(r.finished) < 90 || (draftsSince.map { r.finished >= $0 } ?? false)
        } ?? false
        if let ready, news, shownDraftReady != ready.finished, dismissedDraftReady != ready.finished {
            sawDraftJob = job != nil
            draftJobName = job?.name ?? ""
            shownDraftReady = ready.finished
            draftReadyTranscript = ready.transcript
            if status.hasPrefix("Saved “\(ready.name)”"), !status.contains(Self.slidesLeft) { status = "" }   // it says that this is still to come
            // With another recording already being drafted, the news stays up for a minute first.
            draftReadyUntil = Date().addingTimeInterval(60)
            if let failed = ready.failed {
                showDraftPopup(title: Self.draftFailed, body: "\(jobDisplayName(ready.name)): \(failed)", openTitle: nil)
            } else {
                showDraftPopup(title: Self.draftIsReady, body: ready.title, openTitle: "Open")
            }
            statusWindowCache?.noteChange()
            appendLog("draft-ready: \(ready.failed == nil ? ready.title : "failed \(ready.name)")")
            return
        }
        if let job {
            sawDraftJob = true
            let showingNews = [Self.draftIsReady, Self.draftFailed].contains(draftPopupTitle)
            if showingNews, Date() < draftReadyUntil { return }
            if draftJobName != job.name {
                draftJobName = job.name
                dismissedDraftRun = ""
            }
            if dismissedDraftRun != job.name {
                let stage = jobStageTitle(job.stage)
                let title = stage.isEmpty ? (intelMac ? "Transcribing" : "Drafting transcript") : stage
                let body = job.detail.isEmpty ? jobDisplayName(job.name) : "\(jobDisplayName(job.name)) · \(job.detail)"
                let changed = draftPopupTitle != title || draftPopupBody != body
                showDraftPopup(title: title, body: body, openTitle: nil)
                if changed { statusWindowCache?.noteChange() }
            }
            return
        }
        if sawDraftJob {
            // The job ended and no ready file arrived: drop the running popup.
            sawDraftJob = false
            draftJobName = ""
            if draftPopupOpen == nil, !draftPopupTitle.isEmpty, ![Self.draftIsReady, Self.draftFailed].contains(draftPopupTitle) {
                closeDraftPopup(dismiss: false)
            }
        }
    }

    private func showDraftPopup(title: String, body: String, openTitle: String?) {
        if draftPopupTitle == title, draftPopupBody == body, draftPopupOpen == openTitle {
            return
        }
        draftPopupTitle = title
        draftPopupBody = body
        draftPopupOpen = openTitle
        placeDraftPopup()
    }

    /// A hidden or minimised window drops the card. Put it back once the window is on screen again.
    private func restoreDraftPopup() {
        guard !draftPopupTitle.isEmpty, let w = statusWindowCache, w.window.isVisible, !w.hasDraftToast else { return }
        placeDraftPopup()
    }

    /// The card lives in the Lectern window. Nothing is posted to the screen or to Notification Center.
    private func placeDraftPopup() {
        guard !draftPopupTitle.isEmpty else { return }
        guard statusWindowCache?.window.isVisible == true else {
            statusWindowCache?.hideDraftToast()
            return
        }
        statusWindow().showDraftToast(title: draftPopupTitle, body: draftPopupBody, openTitle: draftPopupOpen)
    }

    private func closeDraftPopup(dismiss: Bool) {
        if dismiss {
            if draftPopupOpen != nil || [Self.draftIsReady, Self.draftFailed].contains(draftPopupTitle) {
                dismissedDraftReady = shownDraftReady
            } else if !draftJobName.isEmpty {
                dismissedDraftRun = draftJobName
            }
        }
        draftPopupTitle = ""
        draftPopupBody = ""
        draftPopupOpen = nil
        statusWindowCache?.hideDraftToast()
    }

    private func openDraftReady() {
        // A later pass can rename the lecture while the card is up; the ready file follows the rename.
        let latest = readReadyDraft().flatMap { $0.finished == shownDraftReady ? $0.transcript : nil }
        let json = latest ?? draftReadyTranscript
        closeDraftPopup(dismiss: true)
        statusWindow().show(.lectures)
        if let json, FileManager.default.fileExists(atPath: json.path) { statusWindow().openLecture(json) }
    }

    private func selftestSchedule(_ input: String, _ day: String, _ output: String) {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let text = (try? String(contentsOfFile: input, encoding: .utf8)) ?? ""
        let s = parseSchedule(text, from: f.date(from: day) ?? Date(), classes: vocabClasses())
        let out: [String: Any] = ["slots": s.map { ["key": $0.key, "label": $0.label, "className": $0.className] }, "windows": reminderWindows(s)]
        if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: URL(fileURLWithPath: output))
        }
        exit(0)
    }

    private func selftestReminder(_ folder: URL) {
        var shown: [String] = []
        var problems: [String] = []
        notifier = { shown.append($0.key) }
        asked = [:]
        _ = macInUse()   // the real check runs (idle time, lid, lock state) without crashing
        inUseOverride = true
        let now = Date()
        let soon = ClassSlot(start: now.addingTimeInterval(-reminderFrom - 60), course: "MATH101", kind: "lecture", room: "Hall 1130", className: "Calculus")
        let later = ClassSlot(start: now.addingTimeInterval(3600), course: "PHYS110", kind: "lecture", room: "Sci 102", className: "Physics")
        let last = ClassSlot(start: now.addingTimeInterval(7200), course: "ENGR120", kind: "lecture", room: "Eng 1105", className: "Structures")
        slots = [soon, later, last]
        checkReminder(now: now)
        if shown != [soon.key] { problems.append("expected one reminder for the class 1 min into its window, got \(shown)") }
        checkReminder(now: now.addingTimeInterval(30))
        if shown.count != 1 { problems.append("asked twice about one class") }
        checkReminder(now: later.start)
        if shown.count != 1 { problems.append("asked on the hour, at the class's calendar start") }
        checkReminder(now: later.start.addingTimeInterval(reminderFrom - 60))
        if shown.count != 1 { problems.append("asked before the window") }
        inUseOverride = false
        checkReminder(now: later.start.addingTimeInterval(reminderFrom))
        if shown.count != 1 { problems.append("asked while nobody was at the Mac") }
        inUseOverride = true
        checkReminder(now: later.start.addingTimeInterval(reminderFrom))
        if shown.last != later.key { problems.append("did not ask at the start of the window") }
        checkReminder(now: last.start.addingTimeInterval(reminderUntil + 60))
        if shown.count != 2 { problems.append("asked after the window") }
        checkReminder(now: last.start.addingTimeInterval(reminderUntil))
        if shown.last != last.key { problems.append("did not ask at the end of the window") }
        showBanner(soon)   // the real banner opens and closes
        if banner == nil || bannerSlot != soon { problems.append("the banner did not open") }
        closeBanner()
        if banner != nil { problems.append("the banner did not close") }
        let status = problems.isEmpty ? "OK" : "FAILED: " + problems.joined(separator: "; ")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? status.write(to: folder.appendingPathComponent("reminder-status.txt"), atomically: true, encoding: .utf8)
        exit(0)
    }

    /// What a new Mac goes through, with the code a launch runs and the buttons a person has. Three home folders with two
    /// launches each, `finish` then `again`, `not-now` then `later`, and `quits` then `returns`, and `early`, `older`, `shared`, `shared-later`, `shared-own`, `shared-first`, `updated-local`,
    /// `updated-cloud`, `older-not-now` and `changes` in one each.
    /// <folder>/<part>.txt has a line per check, then "done".
    private func selftestFirstLaunch(_ folder: URL, _ part: String) {
        let fm = FileManager.default
        let report = folder.appendingPathComponent("\(part).txt")
        fm.createFile(atPath: report.path, contents: nil)
        func say(_ line: String) {
            guard let file = try? FileHandle(forWritingTo: report) else { return }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: Data((line + "\n").utf8))
            try? file.close()
        }
        // Everything this writes has to be the copy's own: its preferences, its home folder, its background jobs.
        guard let id = Bundle.main.bundleIdentifier, ["com.lectern.selftest.", "com.lectern.testbed."].contains(where: id.hasPrefix),
              let own = env["CFFIXED_USER_HOME"],
              sameFolder(home, URL(fileURLWithPath: own)),
              env["LAUNCH_AGENTS_DIR"] != nil, setupFile.path.hasPrefix(home.path), workDir.path.hasPrefix(home.path) else {
            say("FAILED this is not a copy with a home folder of its own")
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
            say("FAILED still busy after a minute: an alert waits for an answer, or a step never ended")
            exit(1)
        }
        let cloud = "Library/Mobile Documents/com~apple~CloudDocs", local = "Documents/Lectern"
        let reallySynced = isSynced
        isSynced = { _ in true }
        func shows(_ text: String) -> Bool { onboarding.plainText().contains(text) }
        let modelPage = intelMac ? "Transcripts are made at night" : "Which model?"
        func check(_ name: String, _ ok: Bool) {
            say("\(ok ? "ok" : "FAILED") \(name)" + (ok ? "" : ": \(onboarding.plainText().replacingOccurrences(of: "\n", with: " | "))"))
        }
        /// The folder and the timetable are read off the main thread, and their answers come back to it.
        func wait(_ done: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(10)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return done()
        }
        func there(_ path: String) -> Bool { fm.fileExists(atPath: home.appendingPathComponent(path).path) }
        /// Recordings go there, and the library's folders are there for them.
        func savesIn(_ path: String) -> Bool {
            sameFolder(meetingsDir, home.appendingPathComponent(path)) && meetingsFolders.allSatisfy { there("\(path)/\($0)") }
        }
        /// A new Mac has no ffmpeg before the tools are here, and a recording then stays the sound as it was recorded.
        let asRecorded = fm.isExecutableFile(atPath: ffmpegBinary()) ? ".m4a" : ".caf"
        func recordings(_ path: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: home.appendingPathComponent(path + "/Inbox").path)) ?? []).filter { $0.hasSuffix(".m4a") || $0.hasSuffix(asRecorded) }
        }
        var open: Bool { onboarding.window.isVisible }
        /// Changes whenever one of these files is written, also with the same words in it.
        func written() -> [String] {
            [setupFile, modelChoiceURL(), uploadFile, slotsFile].map { url in
                let now = try? fm.attributesOfItem(atPath: url.path)
                return "\(url.lastPathComponent) \(now?[.systemFileNumber] ?? "none") \(now?[.modificationDate] ?? "")"
            }
        }
        /// Record in the menu bar, a second of sound from a file, and Stop. `waits`: until it is saved.
        func record(waits: Bool = true) -> String {
            let tone = folder.appendingPathComponent("tone.m4a")
            try? LectureAudioFile.writeTone(to: tone)
            uitestFileMic = tone
            recordFromMenu()
            let started = isRecording ? name : "nothing"
            let end = Date().addingTimeInterval(1.2)
            _ = wait { Date() > end }
            stop()
            if waits { _ = wait { !isSaving } }
            return started
        }
        /// Stands in for a download.
        func shell(_ line: String) -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", line]
            return p
        }
        let goesAlong = "New recordings, and any still waiting, go in the new folder."
        /// Version 0.0.18 was opened once, recorded in iCloud Drive, and setup was never finished.
        func beforeTheQuestion(_ recordings: [String]) {
            let into = home.appendingPathComponent(cloud + "/Meetings/Inbox")
            for dir in [into, setupFile.deletingLastPathComponent()] { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            for name in recordings { try? Data("x".utf8).write(to: into.appendingPathComponent(name)) }
            try? Data(#"{"completed": false, "meetingsDir": "", "save": "icloud", "schedule": "calendar"}"#.utf8).write(to: setupFile)
        }
        let job = launchAgentsDir.appendingPathComponent("com.\(NSUserName()).meeting-transcriber.plist")
        /// The draft's job as the app writes it, with the defaults.
        func freshJob() -> [String] {
            let fresh: NSDictionary = ["EnvironmentVariables": ["MEETINGS_DIR": meetingsDir.path, "TRANSCRIBE_WHEN": "soon"]]
            fresh.write(to: job, atomically: true)
            return []
        }
        func words(_ view: NSView?) -> String {
            guard let view else { return "" }
            return (view as? NSTextField)?.stringValue ?? view.subviews.map(words).joined(separator: " ")
        }
        func activityPage() -> String {
            statusWindow().select(.activity)
            return words(statusWindow().window.contentView)
        }
        var installs = 0
        /// Whether the jobs can be made now. As every launch does, and once more when the downloads are done.
        func makesJobs() -> Bool {
            let before = installs
            installPipeline { installs += 1; return [] }
            return installs > before
        }
        let waitsHere = "Recordings are transcribed when you have chosen where they go."

        switch part {
        case "finish":
            decideOnboarding()
            check("a new Mac gets the first question", open && shows("Where should recordings go?") && shows("Not now"))
            check("nothing is made before it is answered", !makesJobs()
                  && !there(local) && !there(cloud + "/Meetings") && loadSetup()?.completed == false && savedModelChoice() == nil)
            // The app that started this test may be allowed to read the calendar, and macOS counts that as an answer.
            check("there are no class times, and macOS isn't asked for the calendar",
                  scheduleCleared || EKEventStore.authorizationStatus(for: .event) != .notDetermined)
            scheduleCleared = true
            startReminders(test: false)
            onboarding.pick("This Mac only")
            onboarding.press("Continue")
            check("the chosen folder is made, and only that one",
                  wait { shows(modelPage) } && savesIn(local) && !there(cloud + "/Meetings"))
            check("the jobs can be written, and setup isn't finished by then", makesJobs() && loadSetup()?.completed == false && loadSetup()?.save == "local")
            onboarding.press("Continue")
            let saved = loadSetup()
            check("the second answer finishes it, and the walkthrough starts",
                  shows("Add your timetable") && saved?.completed == true && saved?.schedule == "later" && savedModelChoice()?.accurate == saved?.accurateModel)

            UserDefaults.standard.set(false, forKey: "reminderOn")
            let now = Date(), day = DateFormatter()
            day.locale = Locale(identifier: "en_US_POSIX")
            day.dateFormat = "yyyyMMdd'T'HHmm'00'"
            func lecture(_ course: String, _ start: Date) -> String {
                "BEGIN:VEVENT\nSUMMARY:\(course)H1 LEC0101\nDTSTART;TZID=\(TimeZone.current.identifier):\(day.string(from: start))\n"
                    + "RRULE:FREQ=WEEKLY;COUNT=3\nLOCATION:Hall 1130\nEND:VEVENT\n"
            }
            let week = folder.appendingPathComponent("week.ics")
            let running = max(localCalendar.startOfDay(for: now), now.addingTimeInterval(-300))   // since last week, and nobody recorded that one
            try? ("BEGIN:VCALENDAR\n" + lecture("MATH101", localCalendar.date(byAdding: .day, value: -7, to: running) ?? running)
                + lecture("PHYS110", now.addingTimeInterval(86_400)) + "END:VCALENDAR\n").write(to: week, atomically: true, encoding: .utf8)
            let taken = onboarding.stage?.take(.file(week)) == true
            check("a timetable dropped on the first scene is read",
                  taken && wait { shows("Your classes are in") } && shows("MATH101 and PHYS110.") && classNames() == ["MATH101", "PHYS110"])
            check("the reminder is on, Settings → General knows, and no other window came up",
                  UserDefaults.standard.bool(forKey: "reminderOn") && loadSetup()?.schedule == "calendar" && scheduleReview == nil)
            onboarding.press("Check the week…")
            let first = words(scheduleReview?.window.contentView)
            let other = folder.appendingPathComponent("other.ics")
            try? ("BEGIN:VCALENDAR\n" + lecture("CHEM110", now.addingTimeInterval(86_400)) + "END:VCALENDAR\n").write(to: other, atomically: true, encoding: .utf8)
            _ = onboarding.stage?.take(.file(other))
            let follows = wait { shows("CHEM110.") } && words(scheduleReview?.window.contentView).contains("CHEM110")
            _ = onboarding.stage?.take(.file(week))
            check("the week that is open follows the next timetable", first.contains("MATH101") && !first.contains("CHEM110") && follows
                  && wait { shows("MATH101 and PHYS110.") } && !words(scheduleReview?.window.contentView).contains("CHEM110"))
            // Tomorrow's class is corrected there and back, and one is added and taken out, each followed by what a later launch reads.
            let calendar = loadUpload()?.text, tomorrow = slots.first { $0.course == "PHYS110" }?.start ?? now
            let weekday = localCalendar.component(.weekday, from: tomorrow), at = stamp(tomorrow, "HH:mm")
            func after(_ change: (ScheduleReviewWindow) -> String?) -> String {
                let problem = scheduleReview.map(change) ?? "no window"
                fetchSchedule()
                return problem ?? "\(classNames().joined(separator: " ")), \(slots.count)" + (loadUpload()?.text == calendar ? "" : ", another text")
            }
            let corrected = after { $0.correct(day: weekday, time: at, course: "chem 110", kind: "lecture") }, told = shows("CHEM110 and MATH101.")
            let steps = [after { $0.correct(day: weekday, time: at, course: "PHYS110", kind: "lecture") }, after { $0.addForTest(weekdayName(weekday), "23:59", "CS110") },
                         after { $0.correct(day: weekday, time: "23:59", course: nil, kind: "lecture") }]
            check("a correction there is kept beside the calendar, and the walkthrough knows: \(corrected); \(steps.joined(separator: "; "))",
                  corrected == "CHEM110 MATH101, 4" && told && steps == ["MATH101 PHYS110, 4", "CS110 MATH101 PHYS110, 6", "MATH101 PHYS110, 4"])
            // This calendar has an end, and a class without a code has only the name of its word list.
            let list = vocabDir.appendingPathComponent("Heat.txt")
            try? FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "@match: Thermo\n".write(to: list, atomically: true, encoding: .utf8)
            let named = [after { $0.addForTest(weekdayName(weekday), "23:58", "Thermo") }, after { $0.correct(day: weekday, time: "23:58", course: nil, kind: "lecture") }]
            try? FileManager.default.removeItem(at: list)
            check("a class without a code can be added to a calendar that has an end: \(named.joined(separator: "; "))", named == ["Heat MATH101 PHYS110, 6", "MATH101 PHYS110, 4"])
            scheduleReview?.window.close()

            let started = record()
            let file = recordings(local).first ?? "", stem = String(file.dropLast(4))
            let slot = (try? JSONSerialization.jsonObject(with: Data(contentsOf: inbox.appendingPathComponent("\(stem).slot.json")))) as? [String: Any]
            check("Record starts at once, for the class that is on: \(started), \(file)",
                  started == "MATH101" && recordings(local).count == 1 && stem.hasSuffix(" MATH101") && slot?["class"] as? String == "MATH101")
            check("and the class has its word list from the first recording", there(local + "/Vocab/MATH101.txt") && !there(local + "/Vocab/PHYS110.txt"))
            onboarding.press("Skip tour")
            check("Skip tour closes the walkthrough and opens Lectern", !open && !setupOpen && statusWindowCache?.window.isVisible == true)
            check("the empty folders are still there", savesIn(local))
            let menu = menuDump()
            check("the menu has the classes, and nothing left to set up", menu.contains("Record for class\n  MATH101") && !menu.contains("Finish setting up"))

        case "again":
            decideOnboarding()
            startReminders(test: false)
            check("the next launch asks nothing", !open && !setupOpen)
            check("and still has the folder and the classes", savesIn(local) && recordings(local).count == 1 && classNames() == ["MATH101", "PHYS110"] && !slots.isEmpty)
            UserDefaults.standard.set(false, forKey: "reminderOn")
            let before = written()
            showSetup()
            check("Set up… starts with the answers there are", open && onboarding.setup.save == "local" && shows("Cancel"))
            onboarding.press("Continue")
            check("Save with nothing changed writes nothing", wait { shows(modelPage) } && onboarding.press("Save") && !open && written() == before)
            showOnboardingTour()
            check("the replay asks for no timetable where there is one", open && shows("Change yours on the Schedule page.") && onboarding.stage?.onFile == nil)
            for _ in 0..<4 { onboarding.press("Continue") }
            check("and writes nothing", onboarding.press("Done") && !open && written() == before)

            showSetup()
            onboarding.pick("iCloud Drive")
            onboarding.press("Continue")
            check("another folder is tried before it is saved", wait { shows(modelPage) } && there(cloud + "/Meetings/Inbox") && savesIn(local))
            onboarding.cancel()
            check("and gone again after Esc", !open && !there(cloud + "/Meetings") && savesIn(local) && written() == before)
            showSetup()
            onboarding.setup.save = "folder"
            onboarding.setup.meetingsDir = inbox.appendingPathComponent("Fall").path
            onboarding.press("Continue")
            check("a folder in the Inbox is refused", shows("Choose a folder outside Lectern's Inbox.") && !there(local + "/Inbox/Fall"))
            onboarding.cancel()
            let waiting = recordings(local), beside = "Inbox/\(waiting.first?.dropLast(4) ?? "none").slot.json", moved = cloud + "/Meetings"
            let lecture = "Processed/MATH101/2026-12-01 10.00 MATH101.m4a"
            /// A file with a line in it, in a recordings folder.
            func put(_ path: String, _ text: String = "") {
                let file = home.appendingPathComponent(path)
                try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? text.write(to: file, atomically: true, encoding: .utf8)
            }
            put("\(local)/\(lecture)")
            for text in ["Calc_transcript.docx", "Lecture 5_transcript.csv"] { put("\(local)/Inbox/\(text)") }
            let failed = "Failed/2026-11-30 09.00 MATH101"
            for ending in ["m4a", "marks.json"] { put("\(local)/\(failed).\(ending)") }
            UserDefaults.standard.set(1.0, forKey: "missedSince")
            let wereMissed = classScan()().missed.count
            showSetup()
            let quiet = !shows(goesAlong)
            onboarding.pick("iCloud Drive")
            check("the page says what another folder means for the recordings there are", quiet && shows(goesAlong))
            onboarding.press("Continue")
            _ = wait { shows(modelPage) }
            onboarding.pick("Draft only")
            onboarding.press("Save")
            check("Save moves on to the new folder, and takes along what still waits, with what belongs to it",
                  !open && savesIn(moved) && loadSetup()?.save == "icloud" && wait { recordings(moved) == waiting }
                      && recordings(local).isEmpty && there("\(moved)/\(beside)") && !there("\(local)/\(beside)") && there(moved + "/Vocab/MATH101.txt"))
            check("the text of an import comes too, whatever its name",
                  ["Calc_transcript.docx", "Lecture 5_transcript.csv"].allSatisfy { there("\(moved)/Inbox/\($0)") && !there("\(local)/Inbox/\($0)") })
            check("what is transcribed stays", there("\(local)/\(lecture)") && !there("\(moved)/\(lecture)"))
            check("a recording that failed comes too, for Activity shows only those of the folder in use",
                  wait { ["m4a", "marks.json"].allSatisfy { there("\(moved)/\(failed).\($0)") && !there("\(local)/\(failed).\($0)") } })   // they move after the Inbox
            check("the classes until now are not missed, though the new folder has no recording of them, and an old one that failed",
                  wereMissed > 0 && classScan()().missed.isEmpty)
            let changed = UserDefaults.standard.double(forKey: "folderSince")
            UserDefaults.standard.set(Date().timeIntervalSince1970 + 86_400, forKey: "folderSince")
            check("nor does the change hide any while the clock says that it is still to come", classScan()().missed.count == wereMissed)
            UserDefaults.standard.set(changed, forKey: "folderSince")
            check("the model changed too, and the reminder stays off",
                  loadSetup()?.accurateModel == "off" && savedModelChoice()?.accurate == "off" && !UserDefaults.standard.bool(forKey: "reminderOn"))
            // Settings → Models takes an overnight model, and Set up… goes back to what setup.json still says.
            writeModelChoice(fast: loadSetup()?.fastModel ?? "", accurate: "cohere2", level: nil)
            showSetup()
            onboarding.press("Continue")
            let other = wait { shows(modelPage) } && onboarding.setup.accurateModel == (intelMac ? "off" : "cohere2")
            onboarding.pick("Draft only")
            onboarding.press("Save")
            check("a model picked in Set up… is used, also after another one was picked in Settings", other && !open && savedModelChoice()?.accurate == "off")

            // Word lists from course files, chosen long ago in setup, and lists written by hand since.
            let mine = "@match: MATH101, Calc\nsqueeze theorem\n", third = "Lectures"
            put(moved + "/Vocab/MATH101.txt", mine)
            put(moved + "/Vocab/Reading group.txt", "@noclass\n")
            put(moved + "/Inbox/2026-12-02 09.00 MATH101.m4a")
            put(moved + "/Inbox/2026-12-02 09.00 MATH101.slot.json", "{}")
            put(third + "/Inbox/2026-12-02 09.00 MATH101.m4a", "another one")
            if var s = loadSetup() {
                s.useWordBank = true
                s.classes = [SetupClass(name: "MATH101", match: "Calculus")]
                s.save = "folder"
                s.meetingsDir = home.appendingPathComponent(third).path
                status = ""
                _ = finishSetup(s, .setup)
            }
            let theirs = try? String(contentsOf: home.appendingPathComponent(third + "/Vocab/MATH101.txt"), encoding: .utf8)
            check("another folder gets the lists there are, not new ones", theirs == mine && there(third + "/Vocab/Reading group.txt"))
            put("Others/Vocab/Chess.txt", "@match: Chess\n")
            takeWordLists(from: meetingsDir, to: home.appendingPathComponent("Others"))
            check("a folder with lists of its own gets no others", !there("Others/Vocab/MATH101.txt") && !there("Others/Vocab/Reading group.txt"))
            check("a recording whose name is taken stays with its files, and that is said",
                  wait { status == "Could not move 1 recording. It is still in iCloud Drive/Meetings." }
                      && recordings(third).contains(waiting[0]) && recordings(moved) == ["2026-12-02 09.00 MATH101.m4a"] && there(moved + "/Inbox/2026-12-02 09.00 MATH101.slot.json"))
            let gone = "/Volumes/\(UUID().uuidString)/Meetings"
            moveWaiting(from: URL(fileURLWithPath: gone))
            check("so is a disk that is not connected",
                  wait { status == "Could not look for waiting recordings and word lists in \(gone), because its disk is not connected." })
            for n in 1...300 { put("\(third)/Inbox/2026-12-03 09.00 Part \(n).m4a") }
            let all = recordings(third).count
            for next in ["Fourth", "Fifth"] {
                guard var s = loadSetup() else { break }
                s.meetingsDir = home.appendingPathComponent(next).path
                _ = finishSetup(s, .setup)
            }
            check("a folder changed twice in a row gets what the first change is still moving",
                  wait { recordings("Fifth").count == all } && recordings("Fourth").isEmpty && recordings(third).isEmpty)

            // A disk with room for one of two recordings.
            let image = folder.appendingPathComponent("small.dmg"), disk = home.appendingPathComponent("Small")
            func hdiutil(_ arguments: String...) -> Bool {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                p.arguments = arguments + ["-quiet"]
                guard (try? p.run()) != nil else { return false }
                p.waitUntilExit()
                return p.terminationStatus == 0
            }
            try? fm.createDirectory(at: disk, withIntermediateDirectories: true)
            let mounted = hdiutil("create", "-size", "2m", "-fs", "HFS+", "-volname", "Small", image.path)
                && hdiutil("attach", "-nobrowse", "-mountpoint", disk.path, image.path)
            let long = String(repeating: "long ", count: 1_000_000)
            for (name, text) in [("Short", "short"), ("Long", long)] {
                for ending in ["m4a", "slot.json", "marks.json"] { put("Full/Inbox/\(name).\(ending)", ending == "m4a" ? text : "{}") }
            }
            put("Full/Inbox/Slides.m4a", "short")
            put("Full/Inbox/Slides.marks.json", "{}")
            put("Full/Inbox/Slides.slides/deck.pdf", long)
            let free = freeDiskBytes(at: disk)
            let stayed = takeAlong(from: home.appendingPathComponent("Full"), to: disk.appendingPathComponent("Meetings"))
            // What is on that disk at this moment, as if it was pulled out.
            let pulled = folder.appendingPathComponent("pulled.dmg"), pulledAt = home.appendingPathComponent("Pulled")
            try? fm.createDirectory(at: pulledAt, withIntermediateDirectories: true)
            try? fm.copyItem(at: image, to: pulled)
            let looked = hdiutil("attach", "-nobrowse", "-mountpoint", pulledAt.path, pulled.path)
            let onIt = ["m4a", "marks.json"].map { try? String(contentsOf: pulledAt.appendingPathComponent("Meetings/Inbox/Short.\($0)"), encoding: .utf8) }
            if looked { _ = hdiutil("detach", "-force", pulledAt.path) }
            check("what was taken along is on the other disk before it goes here: \(onIt)", looked && onIt == ["short", "{}"])
            put("Refused/Inbox/Short.m4a", "short")
            put("Refused/Inbox/Short.marks.json", "{}")
            flushFailsInTest = disk.path
            let refused = takeAlong(from: home.appendingPathComponent("Refused"), to: disk.appendingPathComponent("Refused"))
            flushFailsInTest = nil
            check("and stays here when that disk does not take it", refused == 1 && recordings("Refused").count == 1 && there("Refused/Inbox/Short.marks.json") && recordings("Small/Refused").isEmpty)
            func inboxOf(_ path: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: home.appendingPathComponent(path + "/Inbox").path)) ?? []).sorted() }
            let (kept, went) = (inboxOf("Full"), inboxOf("Small/Meetings"))
            if mounted { _ = hdiutil("detach", "-force", disk.path) }
            check("a recording that a disk has no room for keeps its marks and its class, and so does one whose slides don't fit: \(mounted ? "" : "no disk, ")\(kept), \(went)",
                  mounted && stayed == 2 && kept == ["Long.m4a", "Long.marks.json", "Long.slot.json", "Slides.m4a", "Slides.marks.json", "Slides.slides"]
                      && went == ["Short.m4a", "Short.marks.json", "Short.slot.json"])
            check("the room on another disk than the startup disk is known: \(free)", mounted && (500_000...2_000_000).contains(free))

            // A folder that has lists of other classes gets the one a recording was made for, unless it knows that class.
            for (name, course) in [("Biology", "BIOL1107"), ("Algebra", "MATH220"), ("Chess", "Chess")] {
                put("Own/Vocab/\(name).txt", "@match: \(name), \(course)\nfrom the old folder\n")
                put("Own/Inbox/2026-12-04 09.00 \(name).m4a")
                put("Own/Inbox/2026-12-04 09.00 \(name).slot.json", #"{"class": "\#(name)", "course": "\#(course)"}"#)
            }
            put("Others/Vocab/Linear.txt", "@match: MATH220\n")
            takeAlong(from: home.appendingPathComponent("Own"), to: home.appendingPathComponent("Others"))
            let lists = ((try? fm.contentsOfDirectory(atPath: home.appendingPathComponent("Others/Vocab").path)) ?? []).sorted()
            let chess = try? String(contentsOf: home.appendingPathComponent("Others/Vocab/Chess.txt"), encoding: .utf8)
            check("a folder with lists of other classes gets that of a class it doesn't know: \(lists)",
                  lists == ["Biology.txt", "Chess.txt", "Linear.txt"] && chess == "@match: Chess\n" && recordings("Others").count == 3 && recordings("Own").isEmpty)

            // What the main window says about a download, and what quitting does to it.
            downloads.toolsReady = { true }
            downloads.onDisk = { _, _, _ in 0 }
            downloads.freeBytes = { .max }
            downloads.isMetered = { false }
            downloads.command = { _, _, _ in shell("exit 75") }
            status = "Saved “a.m4a”. " + Self.whenDownloaded
            downloads.want(DownloadPlan(fast: "cohere-nano"))
            check("what stops a download is said under the last recording", wait { downloads.trouble != nil }
                  && statusWindow().live().message == status + "\nWaiting for the network to download what transcripts need.")
            downloads.command = { _, _, _ in shell("true") }
            downloads.retryNow()
            check("and nothing is said any more when the model is here", wait { downloads.allReady } && statusWindow().live().message.isEmpty)
            status = "Saved “b.m4a”. \(Self.whenDownloaded) (stopped because the lid was closed)"
            draftModelArrived()
            check("only the part about the download goes", status == "Saved “b.m4a”. (stopped because the lid was closed)")
            status = ""
            if !intelMac {   // no accurate model comes to an Intel Mac
                downloads.isMetered = { true }
                downloads.overnightToolsReady = { true }
                downloads.want(DownloadPlan(fast: "cohere-nano", accurate: "cohere2"))
                let held = wait { downloads.stoppedBy == .metered } && statusWindow().downloadWaits() && statusWindow().live().message.hasPrefix("The overnight model waits")
                statusWindow().select(.activity)
                check("Activity says that a model waits, where Run now would find none", words(statusWindow().window.contentView).contains("The overnight model waits, because this Mac is on a hotspot"))
                let waits = accurateModelWaits
                let groq = CloudClient(id: "c", name: "Groq", kind: "openai", baseURL: "https://127.0.0.1", model: "whisper-large-v3", language: "")
                saveCloudStore(CloudStore(accurate: groq.id, clients: [groq]))
                statusWindow().select(.activity)
                check("a cloud service that does the pass waits for no model", waits && !accurateModelWaits && !words(statusWindow().window.contentView).contains("The overnight model waits"))
                saveCloudStore(.empty)
                status = "Accurate pass skipped: its model is not on this Mac"
                statusWindow().onDownloadNow()
                check("a model that waits for another network than a hotspot comes when asked", held && wait { downloads.allReady } && !statusWindow().downloadWaits())
                check("and that the pass was skipped without it is not said any more: \(status)", status.isEmpty)
            }
            downloads.command = { _, _, _ in shell("sleep 67") }
            downloads.want(DownloadPlan(fast: "v2"))
            let busy = downloads.running == .draft
            applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            check("a download stops when Lectern quits", busy && wait { downloads.running == nil } && downloads.plan == nil)

        case "not-now":
            // Version 0.0.18 made its folder where iCloud Drive would be.
            isSynced = reallySynced
            beforeTheQuestion(["2026-12-01 10.00 Meeting.m4a"])
            setMeetingsDirectory(initialMeetingsDirectory())
            decideOnboarding()
            check("without iCloud Drive the first choice is this Mac", open && shows("iCloud Drive is turned off on this Mac.") && onboarding.setup.save == "local")
            onboarding.press("Not now")
            let madeAtOnce = makesJobs()
            check("and what version 0.0.18 recorded there comes out of that folder", wait { recordings(local).count == 1 } && recordings(cloud + "/Meetings").isEmpty)
            check("the jobs come when the folder is made, which happens in the background", !madeAtOnce && wait { makesJobs() } && savesIn(local))
            for file in ["Library/Mobile Documents", local + "/Inbox/2026-12-01 10.00 Meeting.m4a"] { try? fm.removeItem(at: home.appendingPathComponent(file)) }
            let left = loadSetup()
            check("Not now leaves setup unfinished, with a folder in the file, and the jobs can be made",
                  !open && left?.completed == false && left?.notNow == true && left?.folderOpen == nil && makesJobs() && left?.meetingsDir == home.appendingPathComponent(local).path && savedModelChoice() == nil)
            check("the menu offers the rest", menuDump().hasPrefix("Finish setting up Lectern…"))
            let cleared = scheduleCleared
            scheduleCleared = true
            func today() -> String { statusWindow().select(.today); return words(statusWindow().window.contentView) }
            let before = today()
            UserDefaults.standard.set(15, forKey: "reminderMinutes")
            let after = today()
            UserDefaults.standard.removeObject(forKey: "reminderMinutes")
            scheduleCleared = cleared
            check("Today says when the reminder comes, as it is set now", before.contains("No timetable yet") && !before.contains("15 minutes into a class") && after.contains("15 minutes into a class"))
            let started = record()
            check("Record works without an answer: \(started)", started == "Meeting" && recordings(local).count == 1)
            _ = saveAdvanced(["SETTLE_SECONDS": "90"])
            status = noPythonYet
            check("Activity says why Run now did nothing", activityPage().contains(noPythonYet))
            toolsArrived(freshJob)
            check("that Python is missing is not said any more when it is here", status.isEmpty)
            check("Advanced settings… from before there were jobs reach them", launchAgentEnv("meeting-transcriber", "SETTLE_SECONDS") == "90")
            // What a recording that was just saved is said to wait for.
            let blocked = cachesDir.appendingPathComponent("meeting-transcriber.status")
            func saved(_ when: String, _ hour: Int, _ mains: Bool) -> String {
                (["EnvironmentVariables": ["TRANSCRIBE_WHEN": when]] as NSDictionary).write(to: job, atomically: true)
                return draftWaits(hour: hour, mains: mains) ?? "now"
            }
            let waits = [saved("soon", 14, false), saved("plugged", 14, true), saved("plugged", 14, false), saved("overnight", 3, true),
                         saved("overnight", 3, false), saved("overnight", 14, true)].map { $0.hasPrefix("It is transcribed tonight") ? "tonight" : $0 }
            check("a saved recording waits for power or for the night only when that was chosen: \(waits)",
                  waits == ["now", "now", "It is transcribed when this Mac is plugged in.", "now", "tonight", "tonight"])
            _ = saved("soon", 14, true)
            let free = saidSaved(job)
            try? Data("# a run\nblocked macOS does not let the transcriber open it.\n".utf8).write(to: blocked)
            check("and is not said to be transcribed while macOS keeps the folder closed", free.hasSuffix(intelMac ? "; transcribed \(Night.saved().when())" : "; transcribing in the background")
                  && saidSaved(job).hasSuffix("”. It waits. Today says why, under Needs attention."))
            for file in [blocked, job] { try? fm.removeItem(at: file) }

        case "later":
            // iCloud Drive was turned on in between.
            decideOnboarding()
            check("after a recording the questions don't come back by themselves", !open && !setupOpen && loadSetup()?.completed == false)
            check("and the folder is the one with the recording in it",
                  there(cloud) && sameFolder(meetingsDir, home.appendingPathComponent(local)) && recordings(local).count == 1)
            rebuild()
            let night = launchAgentsDir.appendingPathComponent("com.\(NSUserName()).meeting-transcriber.nightly.plist")
            (["EnvironmentVariables": ["ACCURATE_HOST": "lab@gpu"]] as NSDictionary).write(to: night, atomically: true)
            (["EnvironmentVariables": ["TRANSCRIBE_WHEN": "overnight"]] as NSDictionary).write(to: job, atomically: true)
            let offer = item.menu?.items.first { $0.title == "Finish setting up Lectern…" }
            if let offer, let action = offer.action { NSApp.sendAction(action, to: offer.target, from: offer) }
            check("the menu opens them again, with that folder", open && shows("Where should recordings go?") && onboarding.setup.save == "local")
            let waiting = recordings(local)
            onboarding.pick("iCloud Drive")
            let told = shows(goesAlong)
            onboarding.press("Continue")
            check("another folder is said to take the recording along, and does",
                  told && wait { shows(modelPage) && recordings(cloud + "/Meetings") == waiting } && recordings(local).isEmpty)
            status = "Accurate pass skipped: no model is chosen yet. Choose Finish setting up Lectern… in the menu bar."
            onboarding.press("Continue")
            check("a pass that was skipped because no model was chosen says so no longer", !status.contains("skipped"))
            check("and they can be finished",
                  shows("Add your timetable") && loadSetup()?.completed == true && savesIn(cloud + "/Meetings") && !menuDump().contains("Finish setting up"))
            check("jobs that were changed by hand keep their GPU machine and when they run", accurateHost() == "lab@gpu"
                  && launchAgentEnv("meeting-transcriber", "TRANSCRIBE_WHEN") == "overnight" && loadSetup()?.host == "lab@gpu")
            for file in [night, job] { try? fm.removeItem(at: file) }
            // A choice in Settings before the tools had arrived, so before there was a job to tell.
            if var s = loadSetup() {
                s.when = "plugged"
                writeSetup(s)
            }
            toolsArrived(freshJob)
            check("what was chosen before the jobs were there reaches them", launchAgentEnv("meeting-transcriber", "TRANSCRIBE_WHEN") == (intelMac ? "overnight" : "plugged"))

        case "early":
            // Lectern 0.0.18 read the calendar on its first launch, and setup was never finished.
            try? fm.createDirectory(at: workDir, withIntermediateDirectories: true)
            try? Data("[]".utf8).write(to: slotsFile)
            scheduleCleared = false
            startWithoutSchedule(neverAsked: true)
            let kept = !scheduleCleared
            try? fm.removeItem(at: slotsFile)
            startWithoutSchedule(neverAsked: true)
            check("a calendar that was read before an update stays the source of class times", kept && scheduleCleared)
            let mcp = googleCalendarDir.appendingPathComponent("tokens.json"), own = lecternGoogleTokenURL(workDir)
            if !useGoogleCalendar {
                try? fm.createDirectory(at: googleCalendarDir, withIntermediateDirectories: true)
                try? Data("{}".utf8).write(to: mcp)
                scheduleCleared = false
                startWithoutSchedule(neverAsked: true)
                check("the Google sign-in of another program is not read until someone asks for the calendar", useGoogleCalendar && scheduleCleared)
                try? fm.removeItem(at: mcp)
            }
            try? Data("{}".utf8).write(to: own)
            scheduleCleared = false
            startWithoutSchedule(neverAsked: true)
            check("a Google sign-in in Lectern is an answer", !scheduleCleared)
            try? fm.removeItem(at: own)
            scheduleCleared = true
            decideOnboarding()
            check("nothing is said about recordings while there are none", open && !shows(goesAlong))
            /// A text without a recording, imported as Integrations does it.
            func text(_ name: String) -> String {
                let export = home.appendingPathComponent("Export \(name)")
                try? fm.createDirectory(at: export, withIntermediateDirectories: true)
                try? "WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nToday we do related rates.\n".write(to: export.appendingPathComponent("\(name).vtt"), atomically: true, encoding: .utf8)
                let (report, error, _) = importTransfer(paths: [export], source: "word", pairings: nil, later: statusWindow().folderIsOpen())
                return report + error
            }
            let quiet = !statusWindow().live().message.contains(waitsHere) && !statusWindow().folderWaits()
            let report = text("Week 1"), landed = (try? fm.subpathsOfDirectory(atPath: meetingsDir.path)) ?? []
            check("a text is imported into the Inbox, and no lecture is made of it yet: \(report)", landed.contains("Inbox/Week 1.lectern-import.json") && landed.contains("Inbox/Week 1.vtt")
                  && !landed.contains { $0.hasPrefix("Transcripts/") || $0.hasPrefix("Processed/") })
            imported(["Week 1.lectern-import.json", "Week 1.vtt"], into: meetingsDir)
            check("after an import the file says where it is, too", loadSetup()?.meetingsDir == home.appendingPathComponent(cloud + "/Meetings").path)
            check("an import waits for the answer, and that is said on each page and on Activity", quiet && !makesJobs() && statusWindow().folderWaits()
                  && statusWindow().live().message.hasPrefix(waitsHere) && activityPage().contains("Where should recordings go? Recordings are transcribed when you have chosen."))
            let started = record()
            check("Record works while the first question is open: \(started)", started == "Meeting" && recordings(cloud + "/Meetings").count == 1)
            let waiting = recordings(cloud + "/Meetings"), saved = "Saved “\(waiting.first ?? "none")”. "
            check("after Stop that is said too, once: \(status)", status == saved + Self.whenAnswered && !statusWindow().live().message.contains(waitsHere) && !makesJobs())
            ownNames?.append("live-draft.json")   // as when the live draft starts
            try? "every word".write(to: home.appendingPathComponent(cloud + "/Meetings/live-draft.json"), atomically: true, encoding: .utf8)
            onboarding.pick("This Mac only")
            let told = shows(goesAlong)
            onboarding.press("Continue")
            check("and the recording goes where the answer says",
                  told && wait { shows(modelPage) && recordings(local) == waiting } && recordings(cloud + "/Meetings").isEmpty && savesIn(local))
            check("nothing waits for an answer any more, and the words of the lecture are not left behind: \(status)",
                  makesJobs() && !statusWindow().folderWaits() && !status.contains("chosen") && !statusWindow().live().message.contains("chosen")
                      && !activityPage().contains("Where should recordings go?") && loadSetup()?.folderOpen == nil && wait { !there(cloud + "/Meetings/live-draft.json") })
            // This one began before the answer.
            try? fm.createDirectory(at: home.appendingPathComponent(cloud + "/Meetings/Inbox"), withIntermediateDirectories: true)
            for file in ["Week 2.vtt", "Week 2.lectern-import.json"] { try? "{}".write(to: home.appendingPathComponent(cloud + "/Meetings/Inbox/" + file), atomically: true, encoding: .utf8) }
            imported(["Week 2.lectern-import.json", "Week 2.vtt"], into: home.appendingPathComponent(cloud + "/Meetings"))
            check("so do the import, and one that was still under way when the answer came",
                  wait { [1, 2].allSatisfy { there(local + "/Inbox/Week \($0).vtt") && there(local + "/Inbox/Week \($0).lectern-import.json") } })

        case "quits":
            // Recorded instead of answering, and a file was dropped on the window. Then Lectern quits.
            decideOnboarding()
            _ = record()
            handleDroppedFile(folder.appendingPathComponent("tone.m4a"))
            let left = loadSetup()
            check("two recordings from before the first answer, and the file says where they are",
                  open && recordings(cloud + "/Meetings").count == 2 && left?.completed == false && left?.notNow == false && left?.folderOpen == true && !makesJobs()
                      && left?.meetingsDir == home.appendingPathComponent(cloud + "/Meetings").path)

        case "returns":
            decideOnboarding()
            let waiting = recordings(cloud + "/Meetings")
            check("the question nobody has answered comes back", open && shows("Where should recordings go?") && waiting.count == 2)
            check("and the recordings still wait for it", !makesJobs() && statusWindow().folderWaits() && statusWindow().live().message.hasPrefix(waitsHere))
            onboarding.pick("This Mac only")
            let told = shows(goesAlong)
            onboarding.press("Continue")
            check("and both recordings go where the answer says",
                  told && wait { shows(modelPage) && recordings(local) == waiting } && recordings(cloud + "/Meetings").isEmpty && savesIn(local))
            check("and can be transcribed", makesJobs() && !statusWindow().folderWaits() && loadSetup()?.folderOpen == nil)
            onboarding.press("Back")
            onboarding.pick("iCloud Drive")
            moves.async { Thread.sleep(forTimeInterval: 1) }   // the save takes that much longer
            _ = record(waits: false)
            onboarding.press("Continue")
            check("a folder chosen while a recording is saved gets that one too",
                  isSaving && wait { !isSaving && shows(modelPage) && recordings(cloud + "/Meetings").count == 3 } && recordings(local).isEmpty)

        case "older":
            let waiting = ["2026-12-01 10.00 Meeting.m4a", "2026-12-02 10.00 Meeting.m4a"]
            beforeTheQuestion(waiting)
            decideOnboarding()
            check("a setup that version 0.0.18 never finished asks its question", open && shows("Where should recordings go?") && !shows(goesAlong))
            onboarding.pick("This Mac only")
            onboarding.press("Continue")
            check("and what that version recorded goes where the answer says",
                  wait { shows(modelPage) && recordings(local).sorted() == waiting } && recordings(cloud + "/Meetings").isEmpty && savesIn(local))

        case "shared", "shared-later", "shared-own", "shared-first":
            // A new account, or a second Mac, with the iCloud Drive of a Mac that is at work.
            let theirs = ["Inbox/2026-12-03 09.00 Physics.m4a", "Inbox/2026-12-03 09.00 Physics.marks.json", "Failed/2026-12-02 09.00 Physics.m4a", "live-draft.json"]
            for file in theirs {
                let url = home.appendingPathComponent("\(cloud)/Meetings/\(file)")
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data("x".utf8).write(to: url)
            }
            /// After everything that a change of the folder starts in the background.
            func untouched() -> Bool {
                moves.sync {}
                let end = Date().addingTimeInterval(0.3)
                _ = wait { Date() > end }
                return theirs.allSatisfy { there("\(cloud)/Meetings/\($0)") }
            }
            func goesOn(_ path: String) -> Bool {
                let told = shows(goesAlong)
                onboarding.press("Continue")
                return !told && wait { shows(modelPage) } && savesIn(path)
            }
            decideOnboarding()
            if part == "shared" {
                onboarding.pick("This Mac only")
                check("another Mac's recordings stay in iCloud Drive after This Mac only", goesOn(local) && untouched())
                onboarding.press("Back")
                onboarding.pick("iCloud Drive")
                check("and when their folder is chosen", goesOn(cloud + "/Meetings") && untouched())
                onboarding.press("Back")
                onboarding.setup.save = "folder"
                onboarding.setup.meetingsDir = home.appendingPathComponent(cloud + "/Lectures").path
                check("and when that is changed to another folder in iCloud Drive", goesOn(cloud + "/Lectures") && untouched() && recordings(cloud + "/Lectures").isEmpty)
            } else if part == "shared-own" || part == "shared-first" {
                // This Mac has recorded too, and its recording waits beside theirs.
                let place = cloud + "/Meetings", stay = "2 recordings wait in iCloud Drive/Meetings and stay there."
                func choose(_ row: String, _ path: String, _ mine: [String]) -> Bool {
                    onboarding.setup.meetingsDir = ""
                    onboarding.pick(row)
                    onboarding.press("Continue")
                    return wait { shows(modelPage) } && savesIn(path) && untouched() && mine.allSatisfy { recordings(path).contains($0) }
                }
                var mine: [String] = []
                if part == "shared-own" {
                    _ = choose("This Mac only", local, [])
                    _ = record()
                    mine = recordings(local)
                    onboarding.press("Back")
                    check("this Mac's recording goes into the shared folder", mine.count == 1 && choose("iCloud Drive", place, mine) && recordings(local).isEmpty)
                    onboarding.press("Back")
                } else {
                    let theirs = recordings(place)
                    _ = record()
                    mine = recordings(place).filter { !theirs.contains($0) }
                    check("this Mac's recording is saved beside another Mac's before the first answer", mine.count == 1)
                }
                onboarding.setup.meetingsDir = ""
                onboarding.pick("This Mac only")
                let told = shows(goesAlong) && shows(stay)
                check("only this Mac's recording leaves the shared folder again, and that is said: \(status)",
                      choose("This Mac only", local, mine) && told && status == stay && recordings(local) == mine && !mine.contains { recordings(place).contains($0) })
                onboarding.press("Back")
                onboarding.press("Not now")
                showSetup()
                check("and the same after Not now", choose("iCloud Drive", place, mine))
                onboarding.press("Back")
                check("and back", choose("This Mac only", local, mine) && recordings(local) == mine)
            } else {
                onboarding.press("Not now")
                check("another Mac's recordings stay in iCloud Drive after Not now", wait { makesJobs() } && savesIn(cloud + "/Meetings") && untouched())
                showSetup()
                onboarding.pick("This Mac only")
                check("and when setup is finished later with another folder", goesOn(local) && untouched() && recordings(local).isEmpty)
                // The iPhone's recordings are this Mac's, and one can still be on its way into the folder that was just left.
                func fromPhone(_ name: String) {
                    let folder = home.appendingPathComponent(cloud + "/Meetings")
                    try? Data("x".utf8).write(to: folder.appendingPathComponent("Inbox/\(name)"))
                    arrivedFromPhone(name, in: folder)
                }
                let phone = ["2026-12-04 09.00 Physics.m4a", "2026-12-05 09.00 Physics.m4a"]
                onboarding.press("Back")
                onboarding.setup.meetingsDir = ""
                onboarding.pick("iCloud Drive")
                let back = goesOn(cloud + "/Meetings")
                fromPhone(phone[0])
                onboarding.press("Back")
                onboarding.setup.meetingsDir = ""
                onboarding.pick("This Mac only")
                onboarding.press("Continue")
                check("a recording from the iPhone leaves the shared folder, another Mac's stay",
                      back && wait { recordings(local) == [phone[0]] } && untouched() && !recordings(cloud + "/Meetings").contains(phone[0]))
                fromPhone(phone[1])
                check("and so does one that arrives there after the change", wait { recordings(local).sorted() == phone } && untouched()
                      && !recordings(cloud + "/Meetings").contains(phone[1]))
            }

        case "updated-local", "updated-cloud", "older-not-now", "changes":
            isSynced = { $0.path.contains("/Library/Mobile Documents") }   // and Documents is this Mac's alone
            let mine = ["2026-12-04 09.00 Physics.m4a", "2026-12-05 09.00 Physics.m4a"], shared = cloud + "/Meetings", other = cloud + "/Lectures"
            /// An unfinished setup of version 0.0.21 after Not now, with two recordings that wait.
            func updated(_ save: String, _ path: String) {
                let into = home.appendingPathComponent(path + "/Inbox")
                for dir in [into, setupFile.deletingLastPathComponent()] { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
                for name in mine { try? Data("x".utf8).write(to: into.appendingPathComponent(name)) }
                var s = Setup()
                s.notNow = true
                s.save = save
                s.meetingsDir = home.appendingPathComponent(path).path
                writeSetup(s)
                setMeetingsDirectory(initialMeetingsDirectory())
                decideOnboarding()
                showSetup()
            }
            func choose(_ path: String) {
                if path == other {
                    onboarding.setup.save = "folder"
                    onboarding.setup.meetingsDir = home.appendingPathComponent(other).path
                } else {
                    onboarding.setup.meetingsDir = ""   // or iCloud Drive would mean the folder there that was picked before
                    onboarding.pick(path == local ? "This Mac only" : "iCloud Drive")
                }
            }
            func arrive(_ path: String, _ from: String) -> Bool {
                onboarding.press("Continue")
                return wait { shows(modelPage) && recordings(path).sorted() == mine } && recordings(from).isEmpty && savesIn(path)
            }
            switch part {
            case "updated-local":
                updated("local", local)
                choose(shared)
                let told = shows(goesAlong)
                check("after an update, what waits on this Mac goes along to another folder", told && arrive(shared, local))
                onboarding.press("Back")
                choose(local)
                check("and back again", shows(goesAlong) && arrive(local, shared))
            case "updated-cloud":
                updated("icloud", shared)
                savedBeforeSetup([])   // an import for which there was no room
                let stay = "2 recordings wait in iCloud Drive/Meetings and stay there."
                let before = shows(stay)
                choose(local)
                let told = shows(stay) && !shows(goesAlong)
                onboarding.press("Continue")
                check("after an update, what waits in iCloud Drive may be another Mac's: it stays, and the page and the status say so: \(status)",
                      !before && told && wait { shows(modelPage) } && status == stay && recordings(shared).sorted() == mine && recordings(local).isEmpty && savesIn(local))
                onboarding.press("Back")
                choose(shared)
                onboarding.press("Continue")
                check("which is not said any more when that folder is chosen after all: \(status)", wait { shows(modelPage) } && savesIn(shared) && status.isEmpty)
            case "older-not-now":
                beforeTheQuestion(mine)
                setMeetingsDirectory(initialMeetingsDirectory())
                decideOnboarding()
                onboarding.press("Not now")
                check("Not now leaves what version 0.0.18 recorded where it is", wait { makesJobs() } && loadSetup()?.notNow == true && recordings(shared).sorted() == mine)
                showSetup()
                choose(local)
                check("and it still goes along when another folder is chosen later", shows(goesAlong) && arrive(local, shared))
            default:
                decideOnboarding()
                onboarding.press("Not now")
                _ = wait { makesJobs() }
                for name in mine { try? Data("x".utf8).write(to: inbox.appendingPathComponent(name)) }
                savedBeforeSetup(mine)
                showSetup()
                choose(local)
                check("what was recorded after Not now goes along", arrive(local, shared))
                onboarding.press("Back")
                choose(other)
                check("and again when the folder is changed again", arrive(other, local))
                onboarding.press("Back")
                onboarding.press("Not now")
                showSetup()
                choose(shared)
                check("also when setup was closed in between", arrive(shared, other))
                // Both changes before the first move has begun.
                onboarding.press("Back")
                let hold = DispatchSemaphore(value: 0)
                moves.async { hold.wait() }
                choose(local)
                onboarding.press("Continue")
                let first = wait { shows(modelPage) }
                onboarding.press("Back")
                choose(other)
                onboarding.press("Continue")
                let second = wait { shows(modelPage) }
                hold.signal()
                check("and when the first move is still under way", first && second && wait { recordings(other).sorted() == mine } && recordings(local).isEmpty && recordings(shared).isEmpty)
            }

        default: say("FAILED unknown part \(part)")
        }
        UserDefaults.standard.synchronize()
        say("done")
    }

    /// File format, lid rule, menu titles, and a capture when permission is already granted.
    /// A closed lid or a missing display is reported in capture.txt; the writer, lid rule and menu still have to pass.
    private func selftestSystemAudio(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var problems: [String] = []
        let tone = folder.appendingPathComponent("tone.m4a")
        do {
            try LectureAudioFile.writeTone(to: tone)
            let size = (try FileManager.default.attributesOfItem(atPath: tone.path)[.size] as? NSNumber)?.intValue ?? 0
            if size < 1000 { problems.append("tone file too small (\(size) bytes)") }
            let read = try AVAudioFile(forReading: tone)
            if read.length < 40_000 { problems.append("tone file has \(read.length) frames") }
        } catch {
            problems.append("could not write the Inbox m4a: \(error.localizedDescription)")
        }
        if !RecordSource.microphone.stopsWhenLidCloses(builtIn: true) {
            problems.append("recordings from the built-in microphone must still stop when the lid closes")
        }
        if RecordSource.microphone.stopsWhenLidCloses(builtIn: false) {
            problems.append("another microphone must keep recording when the lid closes")
        }
        let mics = [("BuiltInMicrophoneDevice", "MacBook Pro Microphone", "bltn"), ("BuiltInHeadphoneInputDevice", "External Microphone", "bltn"),
                    ("usb-1", "Yeti", "usb"), ("airpods", "AirPods", "blue")]
        if mics.map({ lidCutsOff(MicInputDevice(uid: $0.0, name: $0.1, transport: $0.2, manufacturer: "")) }) != [true, false, false, false] {
            problems.append("the lid cuts off the microphone in the Mac, and only that one")
        }
        if RecordSource.systemAudio.stopsWhenLidCloses(builtIn: true) {
            problems.append("system audio must keep recording when the lid closes")
        }
        let listed = SystemAudioApps.listed([
            ("com.apple.Safari", "Safari"),
            ("com.apple.Safari", "Safari"),
            ("com.google.Chrome", "Google Chrome"),
            (Bundle.main.bundleIdentifier ?? lecternBundleID, "Lectern"),
            ("", "No ID"),
            ("us.zoom.xos", "zoom.us"),
        ])
        try? listed.map { "\($0.bundleID)\t\($0.name)" }.joined(separator: "\n")
            .write(to: folder.appendingPathComponent("apps.txt"), atomically: true, encoding: .utf8)
        if listed.map(\.bundleID) != ["com.google.Chrome", "com.apple.Safari", "us.zoom.xos"] {
            problems.append("app list should drop Lectern, blanks and duplicates, got \(listed.map(\.bundleID))")
        }
        if SystemAudioApps.preferred(in: listed, frontBundleID: "com.apple.Safari", lastBundleID: "us.zoom.xos")?.bundleID != "us.zoom.xos" {
            problems.append("the last chosen app should win when it is still open")
        }
        if SystemAudioApps.preferred(in: listed, frontBundleID: "com.apple.Safari", lastBundleID: "com.missing.app")?.bundleID != "com.apple.Safari" {
            problems.append("the front app should be the default when the last choice is gone")
        }
        if SystemAudioApps.preferred(in: listed, frontBundleID: Bundle.main.bundleIdentifier, lastBundleID: nil)?.bundleID != "com.apple.Safari" {
            problems.append("a lecture app should be the default when Lectern itself is front")
        }
        // Saving a recording deletes its own live copy, and never what a crash left of another one.
        let saved = workDir.appendingPathComponent("meeting-saved.m4a"), crashed = workDir.appendingPathComponent("meeting-crashed.m4a")
        for url in [saved, crashed] { try? FileManager.default.copyItem(at: tone, to: liveCopy(of: url)) }
        removeLiveSidecars(of: saved)
        if FileManager.default.fileExists(atPath: liveCopy(of: saved).path) { problems.append("the live copy of a saved recording stays") }
        if unsavedRecordings() != ["meeting-crashed"] { problems.append("unsaved after a save: \(unsavedRecordings())") }
        if readableRecording(tone) != tone { problems.append("a whole recording is not what gets saved") }
        try? Data(count: 5000).write(to: crashed)   // no index
        if readableRecording(crashed) != liveCopy(of: crashed) { problems.append("a recording that can't be read is saved, and not its live copy") }
        try? FileManager.default.removeItem(at: crashed)
        removeLiveSidecars(of: crashed)
        // This Mac may have hidden the item; the self-test checks the menu as the app ships, without saving that.
        var menuArgs = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        menuArgs[MenuBarPref.showKey] = true
        menuArgs[MenuBarPref.recordKey] = true
        menuArgs[MenuBarPref.systemAudioKey] = true
        menuArgs[MenuBarPref.oneOffKey] = true
        menuArgs[MenuBarPref.openKey] = true
        menuArgs[MenuBarPref.quitKey] = true
        menuArgs[MenuBarPref.orderKey] = MenuBarPref.defaultOrder.joined(separator: ",")
        UserDefaults.standard.setVolatileDomain(menuArgs, forName: UserDefaults.argumentDomain)
        applyMenuBar()
        let menu = menuDump()
        try? menu.write(to: folder.appendingPathComponent("menu.txt"), atomically: true, encoding: .utf8)
        if !menu.contains("Record system audio") {
            problems.append("the menu is missing Record system audio")
        }
        if !menu.contains("●  Record") {
            problems.append("the microphone Record item is missing")
        }
        try? (SystemAudioCapture.allowed ? "allowed" : "needed")
            .write(to: folder.appendingPathComponent("permission.txt"), atomically: true, encoding: .utf8)

        func finish(_ extra: [String] = []) {
            let all = problems + extra
            let status = all.isEmpty ? "OK" : "FAILED: " + all.joined(separator: "; ")
            try? status.write(to: folder.appendingPathComponent("system-audio-status.txt"), atomically: true, encoding: .utf8)
            exit(all.isEmpty ? 0 : 1)
        }

        func skipCapture(_ reason: String) {
            try? "skipped: \(reason)"
                .write(to: folder.appendingPathComponent("capture.txt"), atomically: true, encoding: .utf8)
            finish()
        }

        func captureBlocked(_ text: String) -> Bool {
            let s = text.lowercased()
            return s.contains("no display") || s.contains("no window") || s.contains("not allowed")
                || s.contains("permission") || s.contains("no app available")
                || s.contains("connection being interrupted")   // macOS dropped the capture itself, as on a busy cloud Mac
        }

        guard SystemAudioCapture.allowed else {
            skipCapture("Screen & System Audio Recording is not allowed yet")
            return
        }
        // The rest records what this Mac plays, which can be someone's call. So only when asked for.
        guard env["LECTERN_TEST_CAPTURE"] == "1" else {
            skipCapture("LECTERN_TEST_CAPTURE is not 1")
            return
        }

        saveDirOverride = folder
        name = "selftest-system-audio"
        fakeLidCloseAt = Date().addingTimeInterval(1.5)
        skipSystemAudioPicker = true
        Task { @MainActor in
            do {
                let content = try await SystemAudioCapture.shareableContent()
                let apps = SystemAudioCapture.apps(from: content)
                let pool = SystemAudioCapture.hasDisplay(content)
                    ? apps
                    : apps.filter { SystemAudioCapture.hasWindow(content, bundleID: $0.bundleID) }
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                let pick = SystemAudioApps.preferred(in: pool, frontBundleID: front, lastBundleID: nil)
                    ?? SystemAudioApps.preferred(in: apps, frontBundleID: front, lastBundleID: nil)
                guard let pick else {
                    self.status = content.displays.isEmpty
                        ? "no display to capture system audio from"
                        : "no app available to capture"
                    return
                }
                if !SystemAudioCapture.canCapture(content, bundleID: pick.bundleID) {
                    self.status = "no display to capture system audio from"
                    return
                }
                self.systemAudioBundleID = pick.bundleID
                self.systemAudioAppName = pick.name
                self.beginSystemAudioRecording()
            } catch {
                self.status = SystemAudioCapture.isUnavailable(error) || !SystemAudioCapture.allowed
                    ? error.localizedDescription
                    : "Could not record system audio: \(error.localizedDescription)"
            }
        }
        Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { _ in
            if self.systemAudioStarting {
                self.stop()
                finish(["capture did not start"])
                return
            }
            if self.systemRecorder == nil {
                if captureBlocked(self.status) {
                    skipCapture(self.status.isEmpty ? "no display to capture system audio from" : self.status)
                    return
                }
                finish(["lid close stopped system audio, or capture never started: \(self.status)"])
                return
            }
            self.stop()
            self.afterSaves {
                let saved = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                    .filter { $0.hasSuffix(".m4a") && $0 != "tone.m4a" }
                if saved.isEmpty { finish(["capture saved no m4a: \(self.status)"]); return }
                let url = folder.appendingPathComponent(saved[0])
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
                var extra: [String] = []
                if size < 1000 { extra.append("captured file too small (\(size) bytes)") }
                if let read = try? AVAudioFile(forReading: url), read.length < 8_000 {
                    extra.append("captured file has \(read.length) frames")
                }
                try? "saved \(saved[0]) (\(size) bytes)"
                    .write(to: folder.appendingPathComponent("capture.txt"), atomically: true, encoding: .utf8)
                finish(extra)
            }
        }
    }

    /// Ranking fixtures, then this Mac's inputs and the one a lecture would use. Does not record.
    private func selftestMicInput(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var problems = micInputSelftestProblems()
        let live = MicInput.devices()
        let preferred = preferredMicInput(live)
        var lines = ["preferred: \(preferred?.name ?? "none")"]
        for d in rankedMicInputs(live) {
            lines.append("\(d.name)\t\(d.transport)\t\(micInputKind(d))")
        }
        try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("inputs.txt"), atomically: true, encoding: .utf8)
        if live.contains(where: { micInputKind($0) == .builtIn }),
           live.contains(where: { $0.transport == "blue" || $0.transport == "blea" }),
           let preferred, micInputKind(preferred) == .wearable {
            problems.append("built-in microphone is connected, but preferred input is \(preferred.name)")
        }
        if preferred == nil, !live.isEmpty {
            problems.append("inputs are present but none was preferred")
        }
        let status = problems.isEmpty ? "OK" : "FAILED: " + problems.joined(separator: "; ")
        try? status.write(to: folder.appendingPathComponent("mic-input-status.txt"), atomically: true, encoding: .utf8)
        exit(problems.isEmpty ? 0 : 1)
    }

    // MARK: menu

    /// The menu bar while the Lectern window is open. The status item stays record, Open Lectern, and Quit.
    private func mainMenu() -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            holder.submenu = m
            bar.addItem(holder)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command,
                  target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        func find(_ title: String, _ key: String, _ mods: NSEvent.ModifierFlags, _ what: NSTextFinder.Action) -> NSMenuItem {
            let i = item(title, #selector(findInTranscript(_:)), key, mods, target: self)
            i.tag = what.rawValue
            return i
        }
        menu("Lectern", [
            item("About Lectern", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(showSettingsPage), ",", target: self),
            item("Set up…", #selector(showSetup), target: self),
            item("Advanced settings…", #selector(showAdvanced), target: self),
            .separator(),
            item("Check for Updates…", #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                 target: LecternUpdates.shared.updaterController),
            .separator(),
            item("Hide Lectern", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Lectern", #selector(quit), "q", target: self),
        ])
        menu("File", [
            item("Record", #selector(recordFromMenu), "r", target: self),
            item("Record System Audio", #selector(recordSystemFromMenu), "r", [.command, .shift], target: self),
            item("One-off Recording", #selector(recordEventFromMenu), target: self),
            item("Stop & Save", #selector(stopFromMenu), "s", target: self),
            .separator(),
            item("Mark: Didn't Follow", #selector(markDidntFollow), "1", [.command, .option], target: self),
            item("Mark: This Matters", #selector(markThisMatters), "2", [.command, .option], target: self),
            item("Mark: Deadline", #selector(markDeadline), "3", [.command, .option], target: self),
            .separator(),
            item("Add Recording or Timetable…", #selector(chooseFileFromMenu), "o", target: self),
            item("Upload Schedule…", #selector(chooseSchedule), "u", target: self),
            item("Paste Schedule", #selector(pasteSchedule), target: self),
            item("Clear Schedule…", #selector(clearSchedule), target: self),
            .separator(),
            item("Open Transcripts", #selector(openTranscripts), "t", [.command, .shift], target: self),
            item("Open Inbox", #selector(openInbox), "i", [.command, .shift], target: self),
            item("Open Log", #selector(openLog), target: self),
            .separator(),
            item("Run Accurate Pass Now", #selector(runAccurate), target: self),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        menu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Search Lectures", #selector(searchFromMenu), "f", [.command, .option], target: self),
            find("Find in Transcript…", "f", .command, .showFindInterface),
            find("Find Next", "g", .command, .nextMatch),
            find("Find Previous", "g", [.command, .shift], .previousMatch),
        ])
        var view: [NSMenuItem] = Page.main.enumerated().map { n, p in
            let i = item(p == .lectures ? "All Lectures" : p.title, #selector(showPage(_:)), "\(n + 1)", target: self)
            i.tag = p.rawValue
            return i
        }
        view += [.separator(),
                 item("Bigger Text", #selector(biggerText), "+", target: self),
                 item("Smaller Text", #selector(smallerText), "-", target: self),
                 item("Default Text Size", #selector(defaultText), target: self),
                 .separator(),
                 item("Contents", #selector(toggleContents), "c", [.command, .control], target: self),
                 item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
                 .separator(),
                 item("Refresh", #selector(refreshWindow), target: self)]
        menu("View", view)
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!), right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        menu("Lecture", [
            item("Play", #selector(playLecture), "p", [.command, .option], target: self),
            item("Back 15 Seconds", #selector(skipBack), left, [.command, .option], target: self),
            item("Forward 15 Seconds", #selector(skipForward), right, [.command, .option], target: self),
            .separator(),
            item("Next Mark", #selector(nextMark), down, [.command, .option], target: self),
            item("Previous Mark", #selector(previousMark), up, [.command, .option], target: self),
            .separator(),
            item("Copy Transcript", #selector(copyLecture), "c", [.command, .shift], target: self),
            item("Correct Paragraph…", #selector(correctParagraph), "e", target: self),
            item("Hand Over Lectures…", #selector(handOverLectures), target: self),
        ])
        let window = [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                      item("Zoom", #selector(NSWindow.performZoom(_:))),
                      .separator(),
                      item("Lectern", #selector(showStatus), "0", target: self),
                      .separator(),
                      item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))]
        menu("Window", window)
        NSApp.windowsMenu = bar.items.last?.submenu
        menu("Help", [item("How Lectern works…", #selector(showOnboardingTour), target: self),
                      item("Lectern Guide", #selector(openGuide), target: self),
                      .separator(),
                      item("Report a problem…", #selector(Feedback.reportProblem), target: Feedback.shared),
                      item("Suggest something…", #selector(Feedback.suggestSomething), target: Feedback.shared)])
        NSApp.helpMenu = bar.items.last?.submenu
        return bar
    }

    @objc private func showSettingsPage() { statusWindow().showSettings() }
    @objc private func showPage(_ sender: NSMenuItem) {
        let page = Page(rawValue: sender.tag) ?? .today
        if page == .lectures { statusWindow().show(); statusWindow().showLectures(nil) } else { statusWindow().show(page) }
    }
    // The Lecture and View menus act on the transcript that is open.
    private var reader: RecordingBrowser? {
        guard let w = statusWindowCache, w.window.isVisible, w.current == .lectures, w.recordings.hasLecture else { return nil }
        return w.recordings
    }
    /// What plays can always be paused, and a minimised window can also start it again.
    private var playing: RecordingBrowser? {
        guard let w = statusWindowCache else { return nil }
        return w.recordings.isPlaying || (w.window.isMiniaturized && w.current == .lectures) ? w.recordings : reader
    }
    @objc private func chooseFileFromMenu() { statusWindow().show(); statusWindow().chooseFile() }
    @objc private func searchFromMenu() { statusWindow().focusSearch() }
    @objc private func refreshWindow() { statusWindow().refresh() }
    @objc private func findInTranscript(_ sender: NSMenuItem) { reader?.findInTranscript(sender) }
    @objc private func biggerText() { reader?.stepTextSize(1) }
    @objc private func smallerText() { reader?.stepTextSize(-1) }
    @objc private func defaultText() { reader?.stepTextSize(0) }
    @objc private func toggleContents() { reader?.toggleContents() }
    @objc private func playLecture() { playing?.togglePlay() }
    @objc private func skipBack() { playing?.skipBack() }
    @objc private func skipForward() { playing?.skipForward() }
    @objc private func nextMark() { reader?.jumpMark(1) }
    @objc private func previousMark() { reader?.jumpMark(-1) }
    @objc private func copyLecture() { reader?.copyShown() }
    @objc private func correctParagraph() { reader?.correctParagraph() }
    @objc private func handOverLectures() { statusWindow().show(); statusWindow().handOver() }
    @objc private func recordFromMenu() { if !isRecording { startAutomatic(system: false) } }
    /// Global shortcut: start a microphone recording, or stop and save if one is already running.
    private func recordFromHotKey() {
        if isRecording { stop() } else { startAutomatic(system: false) }
    }
    @objc private func recordSystemFromMenu() { if !isRecording { startAutomatic(system: true) } }
    @objc private func recordEventFromMenu() { if !isRecording { startOneOff(system: false) } }
    @objc private func stopFromMenu() { if isRecording { stop() } }
    @objc private func markDidntFollow() { mark("didn't follow") }
    @objc private func markThisMatters() { mark("this matters") }
    @objc private func markDeadline() { mark("deadline") }
    @objc private func openGuide() {
        // A development build lives at app/build/Lectern.app, three folders under the checkout.
        let root = Bundle.main.bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let docs = root.appendingPathComponent("docs/guide/index.html")
        if FileManager.default.fileExists(atPath: docs.path) {
            NSWorkspace.shared.open(docs)
            return
        }
        let guide = root.appendingPathComponent("docs/GUIDE.md")
        if FileManager.default.fileExists(atPath: guide.path) {
            NSWorkspace.shared.open(guide)
            return
        }
        if let url = URL(string: "https://lecternrecord.app/guide/") {
            NSWorkspace.shared.open(url)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(recordFromMenu): return !isRecording
        case #selector(recordSystemFromMenu): return !isRecording
        case #selector(recordEventFromMenu): return !isRecording
        case #selector(stopFromMenu): return isRecording
        case #selector(markDidntFollow), #selector(markThisMatters), #selector(markDeadline):
            return isRecording
        case #selector(runAccurate): return !onlyTranscript() && !accuratePassRunning()
        case #selector(findInTranscript(_:)), #selector(biggerText), #selector(smallerText), #selector(defaultText):
            return reader != nil
        case #selector(copyLecture):   // it copies the text that is showing
            menuItem.title = reader?.showingNotes == true ? "Copy Notes" : "Copy Transcript"
            return reader != nil
        case #selector(correctParagraph): return reader?.canCorrect ?? false
        case #selector(handOverLectures): return statusWindowCache.map { !$0.lastStatus.lectures.isEmpty } ?? true
        case #selector(toggleContents):
            return reader?.hasContents ?? false
        case #selector(playLecture):
            menuItem.title = playing?.isPlaying == true ? "Pause" : "Play"
            return playing?.hasPlayer ?? false
        case #selector(skipBack), #selector(skipForward): return playing?.hasPlayer ?? false
        case #selector(nextMark), #selector(previousMark): return reader?.hasMarks ?? false
        default: return true
        }
    }

    func menuWillOpen(_ menu: NSMenu) { rebuild() }

    /// The menu bar records and opens the app. Schedule, settings, folders, the log and the accurate pass are in the window.
    /// Settings → Menu bar chooses which of these commands appear, and in which order.
    private func rebuild() {
        fillStatusMenu(item.menu!, recording: isRecording)
    }

    private func fillStatusMenu(_ m: NSMenu, recording: Bool) {
        m.removeAllItems()
        var lastGroup: MenuBarPref.Group?
        let classes = classNames()
        for id in MenuBarPref.shownIDs(recording: recording) {
            if id == MenuBarPref.classID, classes.isEmpty { continue }
            if id == MenuBarPref.problemID, !statusIsProblem { continue }
            guard let cmd = MenuBarPref.command(id) else { continue }
            if let lastGroup, lastGroup != cmd.group, !m.items.isEmpty { m.addItem(.separator()) }
            lastGroup = cmd.group
            switch id {
            case MenuBarPref.stopID:
                let mode = recordSource == .systemAudio ? "\(systemAudioAppName.isEmpty ? "system audio" : systemAudioAppName), " : ""
                m.addItem(withTitle: "■  Stop & save “\(name)”  (\(mode)\(elapsed()))", action: #selector(stopFromMenu), keyEquivalent: "s")
            case MenuBarPref.recordID:
                m.addItem(withTitle: "●  Record", action: #selector(recordFromMenu), keyEquivalent: "r")
            case MenuBarPref.systemAudioID:
                m.addItem(withTitle: "Record system audio", action: #selector(recordSystemFromMenu), keyEquivalent: "")
            case MenuBarPref.classID:
                let sub = NSMenu()
                for c in classes {
                    let mi = NSMenuItem(title: c, action: #selector(recordClass(_:)), keyEquivalent: "")
                    mi.target = self; mi.representedObject = c
                    sub.addItem(mi)
                }
                let holder = NSMenuItem(title: "Record for class", action: nil, keyEquivalent: "")
                m.addItem(holder); m.setSubmenu(sub, for: holder)
            case MenuBarPref.oneOffID:
                m.addItem(withTitle: "One-off recording", action: #selector(recordEventFromMenu), keyEquivalent: "")
            case MenuBarPref.markFollowID:
                m.addItem(withTitle: "Didn't follow", action: #selector(markDidntFollow), keyEquivalent: "")
            case MenuBarPref.markMattersID:
                m.addItem(withTitle: "This matters", action: #selector(markThisMatters), keyEquivalent: "")
            case MenuBarPref.markDeadlineID:
                m.addItem(withTitle: "Deadline", action: #selector(markDeadline), keyEquivalent: "")
            case MenuBarPref.problemID:
                let problem = m.addItem(withTitle: "⚠  " + problemMenuTitle(),
                                        action: #selector(showStatus), keyEquivalent: "")
                problem.toolTip = messageIsProblem ? message : "Lectern can still save them: open Today."
            case MenuBarPref.openID:
                m.addItem(withTitle: "Open Lectern", action: #selector(showStatus), keyEquivalent: "")
            case MenuBarPref.quitID:
                m.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
            default: break
            }
        }
        if let savingLine {
            m.insertItem(withTitle: savingLine, action: nil, keyEquivalent: "", at: 0)
            m.insertItem(.separator(), at: 1)
        }
        // Closed with Not now, and used since: the window doesn't come back by itself any more.
        if !recording, !asksNow, loadSetup()?.completed == false {
            m.insertItem(withTitle: "Finish setting up Lectern…", action: #selector(showSetup), keyEquivalent: "", at: 0)
            m.insertItem(.separator(), at: 1)
        }
        for mi in m.items where mi.target == nil { mi.target = self }
    }

    /// Menu titles, for the self-test. Submenus are indented; separators are skipped.
    private func menuDump(recording: Bool = false) -> String {
        fillStatusMenu(item.menu!, recording: recording)
        func lines(_ menu: NSMenu, _ indent: String) -> [String] {
            menu.items.flatMap { item -> [String] in
                if item.isSeparatorItem { return [] }
                var out = [indent + item.title]
                if let sub = item.submenu { out += lines(sub, indent + "  ") }
                return out
            }
        }
        let dump = lines(item.menu!, "").joined(separator: "\n")
        rebuild()
        return dump
    }

    /// Show or hide the status item, then draw its icon and title from Settings.
    private func applyMenuBar() {
        item.isVisible = MenuBarPref.on(MenuBarPref.showKey)
        rebuild()
        refresh()
    }

    func refresh() {
        guard let b = item.button else { return }
        b.imagePosition = .imageLeading
        let recording = isRecording || menuBarLook != nil
        let source = recordSource ?? menuBarLook
        let label: String
        if recording {
            label = source == .systemAudio ? "Recording system audio" : "Recording"
        } else {
            label = "Record meeting"
        }
        // The red mark stays whenever a take is running and the idle display is simplified:
        // both the dot and the time turned off would otherwise leave the idle mic and no title.
        let showDot = recording && (MenuBarPref.on(MenuBarPref.dotKey) || !MenuBarPref.on(MenuBarPref.timeKey))
        let showTime = recording && MenuBarPref.on(MenuBarPref.timeKey)
        if showDot {
            // The red is baked into the symbol. Tinting the status-item button was ignored
            // in the dark menu bar, which left a black dot on a black background.
            let red = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
            let dot = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: label)?
                .withSymbolConfiguration(red)
            dot?.isTemplate = false
            b.image = dot
        } else {
            b.image = MenuBarPref.idleImage(label: label)
        }
        if showTime {
            let prefix = source == .systemAudio ? " Mac " : " "
            let text = (silentSeconds >= 10 ? " ⚠ no audio " : roomLeft < RecordingRoom.soon ? " ⚠ \(Int(roomLeft / 60)) min left " : prefix) + elapsed()
            b.attributedTitle = NSAttributedString(string: text, attributes: [
                .foregroundColor: NSColor.systemRed,
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
            ])
        } else if recording && silentSeconds >= 10 && showDot {
            b.attributedTitle = NSAttributedString(string: " ⚠ no audio ", attributes: [
                .foregroundColor: NSColor.systemRed,
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
            ])
        } else {
            b.attributedTitle = NSAttributedString(string: "")
        }
    }

    /// `--selftest-menubar`: idle, microphone recording, and system audio, as the status item shows them.
    private func selftestMenuBar(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        applyMenuBar()
        func line(_ tag: String) -> String {
            refresh()
            let image = item.button?.image?.accessibilityDescription ?? ""
            let title = item.button?.attributedTitle.string ?? ""
            let visible = item.isVisible ? "visible" : "hidden"
            let recording = tag != "idle"
            let mark = recording && item.button?.image?.isTemplate == false ? "red" : "idle"
            return "\(tag)\t\(image)\t\(title)\t\(visible)\t\(MenuBarPref.iconID)\t\(mark)"
        }
        var lines = [line("idle")]
        startedAt = Date()
        menuBarLook = .microphone
        lines.append(line("recording"))
        menuBarLook = .systemAudio
        lines.append(line("system"))
        try? menuDump(recording: true).write(to: folder.appendingPathComponent("menu-recording.txt"),
                                             atomically: true, encoding: .utf8)
        menuBarLook = nil
        startedAt = nil
        applyMenuBar()
        try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("menubar.txt"),
                                                 atomically: true, encoding: .utf8)
        try? menuDump().write(to: folder.appendingPathComponent("menu.txt"), atomically: true, encoding: .utf8)
        let order = MenuBarPref.orderedMembers().joined(separator: ",")
        let idle = MenuBarPref.shownIDs(recording: false).joined(separator: ",")
        let recording = MenuBarPref.shownIDs(recording: true).joined(separator: ",")
        try? "order\t\(order)\nidle\t\(idle)\nrecording\t\(recording)\n"
            .write(to: folder.appendingPathComponent("menu-order.txt"), atomically: true, encoding: .utf8)
        MenuBarEditorWindow().dump(toText: folder.appendingPathComponent("editor.txt"),
                                   image: folder.appendingPathComponent("editor.png"))
        status = "16 unsaved recording(s) in Application Support/Lectern: see “Recovering an unsaved recording” in Help"
        try? menuDump().write(to: folder.appendingPathComponent("menu-problem.txt"), atomically: true, encoding: .utf8)
        status = "Accurate pass running"
        try? menuDump().write(to: folder.appendingPathComponent("menu-progress.txt"), atomically: true, encoding: .utf8)
        status = ""
        exit(0)
    }

    // MARK: recording

    /// The class on the timetable, when this recording was named for it.
    private func matchedSlot(named className: String, at now: Date = Date()) -> ClassSlot? {
        slotForRecording(named: className, in: slots, now: now)
    }

    /// Sidecar beside the audio: `lecture.m4a` → `lecture.slot.json`.
    private func slotURL(for audio: URL) -> URL {
        fileBeside(audio, SlotFile.ending)
    }

    private func writeSlot(_ slot: ClassSlot?, notThisClass: Bool, beside audio: URL, elsewhere: Bool) {
        write(slotFile(slot, notThisClass: notThisClass, elsewhere: elsewhere), to: slotURL(for: audio))
    }

    /// Nil takes the file away.
    private func write(_ data: Data?, to url: URL) {
        if let data { try? data.write(to: url, options: .atomic) } else { try? FileManager.default.removeItem(at: url) }
    }

    /// `elsewhere`: no word list has its class, and its lectures are filed under another one. The pipeline then sorts this one as it did those.
    private func slotFile(_ slot: ClassSlot?, notThisClass: Bool, elsewhere: Bool) -> Data? {
        guard let slot else { return notThisClass ? Data(#"{"\#(SlotFile.Key.kind)": "\#(SlotFile.KindValue.none)"}"#.utf8) : nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = .current
        var payload: [String: Any] = [
            SlotFile.Key.class: slot.className,
            SlotFile.Key.course: slot.course,
            SlotFile.Key.kind: slot.kind,
            SlotFile.Key.room: slot.room,
            SlotFile.Key.scheduledStart: iso.string(from: slot.start),
        ]
        if elsewhere { payload[SlotFile.Key.filed] = SlotFile.FiledValue.elsewhere }
        return Self.sidecar(payload)
    }

    private static func sidecar(_ payload: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }

    /// Start at once. The class or event on now names it; otherwise the transcript does.
    private func startAutomatic(system: Bool) {
        if let slot = slotOnNow(slots) {
            if slot.isEvent { startEvent(slot.className, system: system); return }
            recordingEvent = nil
            name = slot.className
            recordingSlot = slot
        } else {
            recordingEvent = nil
            name = "Meeting"
            recordingSlot = nil
        }
        if system { startSystemAudio() } else { start() }
    }

    /// New recording, chosen by hand: the transcript names it, also while a class is on.
    private func startUnnamed(system: Bool) {
        let now = Date()
        recordingEvent = nil
        name = "Meeting"
        recordingSlot = nil
        notThisClass = slots.contains { recordingStartLinesUp(now, slot: $0) }
        if system { startSystemAudio() } else { start() }
    }

    /// A one-off starts at once and stays out of the course folders. A calendar event on now
    /// names it; otherwise the transcript does.
    private func startOneOff(system: Bool) {
        if let slot = slotOnNow(slots), slot.isEvent { startEvent(slot.className, system: system); return }
        startEvent("One-off", system: system)
    }

    /// A one-off made before, or an event on the timetable.
    private func namesEvent(_ name: String) -> Bool {
        // Its folder of transcripts does not make a class of the timetable an event.
        if slots.contains(where: { !$0.isEvent && namesMatch($0.className, name) }) { return false }
        return knownEventNames().contains { namesMatch($0, name) }
            || (slots.contains { $0.isEvent && namesMatch($0.className, name) } && !isClassFolderName(safeEventName(name)))
    }

    /// An event is not in recordingSlot. Its own folder and name say which one it is.
    private func recordingEventSlot() -> ClassSlot? {
        guard recordingEvent != nil else { return nil }
        let began = startedAt ?? Date()
        return timetableSlots().first { $0.isEvent && namesMatch($0.className, name) && recordingStartLinesUp(began, slot: $0) }
    }

    /// A start that was cancelled or failed leaves nothing behind for the next one.
    private func dropStart() {
        guard !isRecording else { return }   // another start won while the app picker was open
        recordingEvent = nil
        recordingSlot = nil
    }

    @objc private func recordClass(_ sender: NSMenuItem) {
        recordingEvent = nil
        name = sender.representedObject as? String ?? "Meeting"
        recordingSlot = matchedSlot(named: name)
        start()
    }

    /// File the recording in Inbox/<name>/ so it stays out of the course folders.
    private func startEvent(_ raw: String, system: Bool) {
        let event = safeEventName(raw)
        guard !event.isEmpty else { return }
        if isClassFolderName(event) { return }
        ensureEventVocab(event)
        recordingEvent = event
        recordingSlot = nil
        name = event
        if system { startSystemAudio() } else { start() }
    }

    /// macOS shows one question at a time. While the transcriber's is open, the one about the microphone is not to be seen.
    private static func micAsked() -> String {
        opensFolder(fastLockPath(), longerThan: 2) || opensFolder(nightlyLockPath(), longerThan: 2)
            ? "Nothing is recorded yet. First answer macOS's question about \(transcriberProgram), then Allow the microphone."
            : "macOS asks whether Lectern may use the microphone. Click Allow to start recording."
    }

    private func start() {
        if fileMicSource() != nil { beginRecording(); return }
        if refusedInTest() { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: beginRecording()
        case .notDetermined:
            let asked = Self.micAsked()
            status = asked
            statusWindow().show(.today)   // the only page that shows it, and nothing is recorded before the answer
            statusWindowCache?.noteChange()
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async {
                    if self.status == asked { self.status = "" }
                    ok ? self.beginRecording() : self.micDenied()
                }
            }
        default: micDenied()
        }
    }

    /// A click-through test records from a file or not at all. A script that hits Record by mistake must not listen to
    /// the room or to this Mac, and must not make macOS ask for either.
    private func refusedInTest() -> Bool {
        guard uitestClicking else { return false }
        dropStart()
        status = "A click-through test records only from LECTERN_FILE_MIC"
        return true
    }

    private func micDenied() {
        dropStart()
        status = "Microphone access denied: System Settings → Privacy & Security → Microphone"
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    func beginRecording() {
        guard !isRecording, !converting else { return }   // Record pressed twice while macOS asked about the microphone
        // PCM CAF stays readable while the lecture is still being written. Stop converts it to the Inbox m4a.
        // Settings → Audio picks the input. Automatic uses this Mac's mic, or a desk mic, while AirPods are connected.
        // `--file-mic` / LECTERN_FILE_MIC plays a saved file through this same path.
        let url = workDir.appendingPathComponent("meeting-\(UUID().uuidString).caf")
        let shut = lidClosed()
        if let source = fileMicSource() {
            let builtIn = env["LECTERN_TEST_INPUT"] != "usb"   // what the file stands for
            if shut, builtIn { refuseClosedLid(); return }
            do {
                let made = try FileMicRecorder(url: url, source: source)
                made.realtime = !CommandLine.arguments.contains("--fast") && env["LECTERN_FILE_MIC_FAST"] != "1"
                made.silenceAfterFile = !CommandLine.arguments.contains("--uitest-flow")
                made.onStopped = { [weak self] error in
                    guard let self, self.recorder === made else { return }
                    if error is MicDisconnected { self.microphoneStopped(error); return }
                    self.stop()
                    if let error {
                        self.status = "File mic stopped: \(error.localizedDescription)"
                    } else {
                        self.status = "File mic stopped"
                    }
                    self.refresh()
                }
                made.onFinished = { [weak self] in
                    guard let self, self.recorder === made else { return }
                    if CommandLine.arguments.contains("--uitest-flow") { self.stop() }
                }
                try made.start()
                keyWatcher = nil
                recorder = made; recordSource = .microphone; tempURL = url; startedAt = Date(); status = ""; silentSeconds = 0
                captureMode = CaptureFile.ModeValue.mic
                captureInputName = made.deviceName
                captureInputUID = "file-mic"
                captureBuiltIn = builtIn
                captureAutomatic = false
                captureVolume = nil
                silentSpans = []
                silentOpen = nil
                marks = []
                closeBanner()
                startRecordingClock()
                startLiveDraft(audio: url)
                refresh()
            } catch {
                status = "Could not start recording: \(error.localizedDescription)"
                dropStart()
                refresh()
            }
            return
        }
        var devices = MicInput.rankedCaptureDevices()
        let inTheMac = Set(MicInput.devices().filter(lidCutsOff).map(\.uid))
        if shut {
            if let first = devices.first, inTheMac.contains(first.uniqueID) { refuseClosedLid(); return }
            devices.removeAll { inTheMac.contains($0.uniqueID) }   // nor as a way out when the chosen one does not start
        }
        guard !devices.isEmpty else {
            status = "No microphone found"
            dropStart()
            refresh()
            return
        }
        var lastError: Error?
        var started: MicRecorder?
        var startedUID: String?
        for device in devices {
            var r: MicRecorder?
            do {
                let made = try MicRecorder(url: url, device: device)
                r = made
                made.onStopped = { [weak self] error in
                    guard let self, self.recorder === made else { return }
                    self.microphoneStopped(error)
                }
                try made.start()
                started = made
                startedUID = device.uniqueID
                break
            } catch {
                r?.onStopped = nil
                r?.stop()
                lastError = error
            }
        }
        guard let r = started else {
            status = "Could not start recording" + (lastError.map { ": \($0.localizedDescription)" } ?? "")
            dropStart()
            refresh()
            return
        }
        keyWatcher = KeyClickPref.on ? KeyWatcher() : nil
        keyWatcher?.start()
        recorder = r; recordSource = .microphone; tempURL = url; startedAt = Date(); status = ""; silentSeconds = 0
        captureMode = CaptureFile.ModeValue.mic
        captureInputName = r.deviceName
        captureInputUID = startedUID ?? MicInput.selected()?.uid
        captureBuiltIn = startedUID.map(inTheMac.contains) ?? true
        captureAutomatic = MicInput.chosenUID().isEmpty
        captureVolume = MicInput.inputVolume().map(Double.init)
        silentSpans = []
        silentOpen = nil
        marks = []
        closeBanner()   // a record reminder is answered once anything records
        startRecordingClock()
        startLiveDraft(audio: url)
        refresh()
    }

    /// What was recorded until then is saved. A lid that closes can disconnect the microphone before `tick` sees it.
    private func microphoneStopped(_ error: Error?) {
        if captureBuiltIn, lidClosed() { stopForLid(); return }
        if error is MicDisconnected { offerRestLater("the microphone was disconnected") }
        stop()
        status = "Microphone stopped" + (error.map { ": \($0.localizedDescription)" } ?? "")
        refresh()
        offerRest()
    }

    private func stopForLid() {
        offerRestLater("the lid was closed")
        stop(because: "the lid was closed")
        refresh()
    }

    /// Nothing but silence would be recorded.
    private func refuseClosedLid() {
        status = "The lid is closed, and that switches off this Mac's own microphone. Open it, or choose another input."
        dropStart()
        refresh()
    }

    @objc private func recordSystemPrompt() {
        startAutomatic(system: true)
    }

    private func startSystemAudio() {
        if refusedInTest() { return }
        if SystemAudioCapture.allowed {
            chooseSystemAudioApp()
            return
        }
        // First use asks. A previous denial is not re-prompted.
        if SystemAudioCapture.request() {
            chooseSystemAudioApp()
            return
        }
        systemAudioDenied()
    }

    /// Lists apps, then asks which one to record. Self-tests skip the dialog and set the app first.
    private func chooseSystemAudioApp() {
        if skipSystemAudioPicker {
            beginSystemAudioRecording()
            return
        }
        Task {
            do {
                let apps = try await SystemAudioCapture.shareableApps()
                await MainActor.run { self.promptSystemAudioApp(apps) }
            } catch {
                await MainActor.run {
                    if SystemAudioCapture.isDeclined(error) || !SystemAudioCapture.allowed {
                        self.systemAudioDenied()
                    } else {
                        self.dropStart()
                        self.status = "Could not list apps to record: \(error.localizedDescription)"
                        self.refresh()
                    }
                }
            }
        }
    }

    private func promptSystemAudioApp(_ apps: [SystemAudioApp]) {
        guard !apps.isEmpty else {
            dropStart()
            status = "No app is open to record. Open the class in a browser or call app, then try again."
            refresh()
            return
        }
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 24), pullsDown: false)
        for app in apps {
            popup.addItem(withTitle: app.name)
            popup.lastItem?.representedObject = app.bundleID
        }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let pick = SystemAudioApps.preferred(in: apps, frontBundleID: front, lastBundleID: SystemAudioApps.lastBundleID),
           let i = apps.firstIndex(of: pick) {
            popup.selectItem(at: i)
        }
        let alert = NSAlert()
        alert.messageText = "Record system audio"
        alert.informativeText = "Lectern records one app, not everything this Mac is playing. Pick the browser, player, or call that has the class."
        alert.addButton(withTitle: "Record")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = popup
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn,
              let bundleID = popup.selectedItem?.representedObject as? String else {
            dropStart()
            return
        }
        systemAudioBundleID = bundleID
        systemAudioAppName = popup.selectedItem?.title ?? bundleID
        SystemAudioApps.lastBundleID = bundleID
        beginSystemAudioRecording()
    }

    private func systemAudioDenied() {
        dropStart()
        status = SystemAudioCapture.deniedMessage
        SystemAudioCapture.openSettings()
        refresh()
    }

    /// Starts ScreenCaptureKit on a background task so the menu bar stays free. The red dot
    /// appears as soon as the user asked, so this mode never records without showing it.
    private func beginSystemAudioRecording() {
        guard !isRecording, !converting else { return }
        guard !systemAudioBundleID.isEmpty else {
            dropStart()
            status = "Pick an app to record"
            refresh()
            return
        }
        let url = workDir.appendingPathComponent("meeting-\(UUID().uuidString).m4a")
        let rec = SystemAudioRecorder(url: url)
        rec.bundleID = systemAudioBundleID
        rec.liveURL = liveCopy(of: url)
        rec.onStopped = { [weak self] error in
            guard let self, self.systemRecorder === rec, let error else { return }
            self.stop()
            self.status = "System audio stopped: \(error.localizedDescription)"
            self.refresh()
        }
        systemRecorder = rec
        recordSource = .systemAudio
        systemAudioStarting = true
        tempURL = url
        startedAt = Date()
        marks = []
        status = ""
        silentSeconds = 0
        captureMode = CaptureFile.ModeValue.systemAudio
        captureInputName = nil
        captureInputUID = nil
        captureAutomatic = true
        captureVolume = nil
        silentSpans = []
        silentOpen = nil
        closeBanner()
        let cut = cutShort
        startRecordingClock()
        refresh()
        let id = UUID()
        systemStartID = id
        Task {
            do {
                try await rec.start()
                await MainActor.run {
                    guard self.systemStartID == id, self.systemRecorder === rec else {
                        rec.stop()
                        return
                    }
                    self.systemAudioStarting = false
                    if let live = rec.liveURL { self.startLiveDraft(audio: live) }
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    rec.stop()
                    guard self.systemStartID == id else { return }
                    self.systemRecorder = nil
                    self.cutShort = cut   // the app may be there in a moment
                    self.systemAudioStarting = false
                    self.recordSource = nil
                    self.systemAudioBundleID = ""
                    self.systemAudioAppName = ""
                    self.tempURL = nil
                    self.dropStart()
                    self.timer?.invalidate(); self.timer = nil
                    if let a = self.activity { ProcessInfo.processInfo.endActivity(a); self.activity = nil }
                    try? FileManager.default.removeItem(at: url)
                    clearWorkFiles(of: url)
                    self.removeLiveSidecars(of: url)
                    if SystemAudioCapture.isDeclined(error) || !SystemAudioCapture.allowed {
                        self.systemAudioDenied()
                    } else {
                        self.status = "Could not record system audio: \(error.localizedDescription)"
                        self.refresh()
                    }
                }
            }
        }
    }

    private func startRecordingClock() {
        cutShort = nil
        quitsWhenSaved = false   // Quit was chosen while the last one was being saved, and then Record
        roomRead = .distantPast
        readRoom()
        statusWindowCache?.recordings.pause()   // the microphone would hear the lecture that is playing
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in self.tick() }
        // Keep the Mac from idle-sleeping while recording. beginActivity returns a token
        // immediately; the block form (performActivity) runs synchronously and would
        // freeze the menu bar for the whole recording.
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated], reason: "Recording a meeting")
        }
        if let tempURL { writeTicket(ticket(), for: tempURL); writeCapture(beside: tempURL) }
        // Recording before the questions are answered: what its transcript needs can come meanwhile.
        if loadSetup()?.completed == false { downloadForUnfinishedSetup() }
        statusWindowCache?.recordingStarted()
    }

    private func recordingCaption() -> String {
        let mode: String
        if recordSource == .systemAudio {
            mode = (systemAudioAppName.isEmpty ? "system audio" : systemAudioAppName) + ", "
        } else {
            mode = ""
        }
        return "“\(name)”, \(mode)\(elapsed())"
    }

    // A MacBook disconnects its built-in mic when the lid is closed, and a muted or wrong
    // input looks the same: digital silence (about -160 dB; a quiet room is around -60).
    // Warn once after 10 s of it, because that recording would otherwise be empty.
    private var silentSeconds = 0
    private var fakeLidCloseAt: Date?   // self-test only

    /// True when the laptop lid is shut (IOPMrootDomain's AppleClamshellState).
    /// LECTERN_TEST_LID=open or closed, or a file that says so, pins the answer for the test bed.
    private func lidClosed() -> Bool {
        if let t = fakeLidCloseAt { return Date() >= t }
        if let forced = env["LECTERN_TEST_LID"], !forced.isEmpty {
            return (forced.hasPrefix("/") ? (try? String(contentsOfFile: forced, encoding: .utf8)) ?? "" : forced).hasPrefix("closed")
        }
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let v = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return (v?.takeRetainedValue() as? Bool) ?? false
    }

    private func tick() {
        readRoom()
        // Closing the lid ends a recording from the built-in mic: it is cut off with the
        // lid shut, and the Mac doesn't always sleep (so the sleep hook alone isn't enough).
        // Another microphone keeps going, and so does system audio.
        if recordSource?.stopsWhenLidCloses(builtIn: captureBuiltIn) == true, recorder != nil, lidClosed() {
            stopForLid()
            return
        }
        // Said again every second, over whatever else was said meanwhile: the rest of the lecture is being lost.
        var lost = recorder?.writeError.map { "Could not write the microphone: \($0)" }
        if let s = systemRecorder, !systemAudioStarting { lost = s.writeError.map { "Could not write system audio: \($0)" } }
        if lost == nil, status.hasPrefix("Could not write") { status = "Recording again. Some of the sound is missing." }
        if let r = recorder {
            let silent = r.averagePower < -100 && r.writeError == nil   // what cannot be written is no silence
            silentSeconds = silent ? silentSeconds + 1 : 0
            noteSilence(silent)
            if silentSeconds == 10 {
                status = r.gap > 5 ? "No audio is coming from \(r.deviceName). Plug it in again, or stop and record with another input."
                    : "No audio is reaching the mic: is the lid closed or the input muted?"
            } else if silentSeconds == 0, status.hasPrefix("No audio") {
                status = ""
            }
        } else if let s = systemRecorder, !systemAudioStarting {
            let silent = s.averagePower < -100 && s.writeError == nil
            silentSeconds = silent ? silentSeconds + 1 : 0
            noteSilence(silent)
            if silentSeconds == 10 {
                status = systemAudioAppName.isEmpty
                    ? "No audio is playing in the app being recorded"
                    : "No audio is playing in \(systemAudioAppName)"
            } else if silentSeconds == 0, status.hasPrefix("No audio") {
                status = ""
            }
        }
        if let lost { status = lost }
        refresh()
    }

    /// What Today and the menu bar say: `status`, or that Voice Isolation is on while a microphone records. That is
    /// not put into `status`, where it would keep out worse news.
    private var said: String { MicMode.shown(status, isolated: recorder != nil && MicMode.current == .voiceIsolation) }

    /// And how much sound still fits on the disk, when that is little. It is said beside the rest, not instead of it.
    private var message: String {
        guard isRecording else { return said }
        // Sound that is being lost says so by itself.
        let room = status.hasPrefix("Could not write") ? nil : roomWarning
        return [room, said.isEmpty ? nil : said].compactMap { $0 }.joined(separator: "\n")
    }

    /// The class or event this recording is of. One picked by hand can carry a class of another time that day.
    private func slotBeingRecorded() -> ClassSlot? {
        (recordingSlot ?? recordingEventSlot()).flatMap { recordingStartLinesUp(startedAt ?? Date(), slot: $0) ? $0 : nil }
    }

    private var roomWarning: String?
    private var roomLeft = Double.infinity
    private var roomRead = Date.distantPast

    /// Asked for every ten seconds: at the start of a recording, while it runs, and on Today before it.
    private func readRoom() {
        guard Date().timeIntervalSince(roomRead) >= 10 else { return }
        roomRead = Date()
        // To the end of the class, or two hours, and a quarter of an hour more.
        let begun = isRecording ? startedAt ?? Date() : Date()
        let slot = isRecording ? slotBeingRecorded() : slotOnNow(slots)
        let end = max(slot.map(slotClose) ?? .distantPast, begun.addingTimeInterval(defaultLectureLength))
        let needed = max(0, end.timeIntervalSinceNow) + 15 * 60
        // What macOS would clear away is only ever more, and another process has to work it out. So it is asked for when
        // what is free without it could be too little.
        let plain = env["LECTERN_TEST_FREE"]?.isEmpty == false ? nil
            : (try? URL(fileURLWithPath: lecternSupportDir.path).resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
        roomLeft = plain.map { secondsThatFit(free: Int64($0)) } ?? 0
        if roomLeft < max(needed, RecordingRoom.soon) { roomLeft = secondsThatFit() }
        roomWarning = RecordingRoom.warning(fits: roomLeft, needed: needed)
        // The m4a of the last recording must not take the room that this one needs.
        if isRecording, isSaving, roomLeft < 60 { Conversions.makeRoom() }
    }

    /// Sidecar beside the audio: `lecture.m4a` → `lecture.marks.json`.
    private func marksURL(for audio: URL) -> URL {
        fileBeside(audio, MarksFile.ending)
    }

    /// Sidecar beside the audio: `lecture.m4a` → `lecture.capture.json`.
    private func captureURL(for audio: URL) -> URL {
        fileBeside(audio, CaptureFile.ending)
    }

    private func recordingElapsed() -> Double {
        recorder?.currentTime ?? Date().timeIntervalSince(startedAt ?? Date())
    }

    /// Keep contiguous stretches quieter than the silence threshold.
    private func noteSilence(_ silent: Bool) {
        let t = recordingElapsed()
        if silent {
            if silentOpen == nil { silentOpen = t }
        } else {
            closeSilentSpan(at: t)
        }
    }

    private func closeSilentSpan(at t: Double? = nil) {
        guard let start = silentOpen else { return }
        let end = t ?? recordingElapsed()
        if end > start {
            silentSpans.append((start, end))
        }
        silentOpen = nil
    }

    /// Mode, input, bitrate, volume, and silent spans, for the transcript JSON.
    private func capture() -> [String: Any] {
        var input: Any = NSNull()
        if captureMode == CaptureFile.ModeValue.mic, let name = captureInputName {
            input = [
                CaptureFile.InputKey.name: name,
                CaptureFile.InputKey.uid: captureInputUID ?? "",
                CaptureFile.InputKey.automatic: captureAutomatic,
            ] as [String: Any]
        }
        return [
            CaptureFile.Key.mode: captureMode,
            CaptureFile.Key.input: input,
            CaptureFile.Key.bitrate: AudioPref.bitRate,
            CaptureFile.Key.volume: captureVolume ?? NSNull(),
            CaptureFile.Key.silentSpans: silentSpans.map { [CaptureFile.SilentSpansKey.start: $0.start, CaptureFile.SilentSpansKey.end: $0.end] },
        ]
    }

    private func writeCapture(beside audio: URL) { write(Self.sidecar(capture()), to: captureURL(for: audio)) }

    /// The marks made so far. Nil when nothing was marked.
    private func marksFile() -> Data? {
        marks.isEmpty ? nil : Self.sidecar([MarksFile.Key.marks: marks.map { [MarksFile.MarksKey.t: $0.t, MarksFile.MarksKey.label: $0.label] }])
    }

    private func writeMarks(beside audio: URL) { write(marksFile(), to: marksURL(for: audio)) }

    /// PDF or PowerPoint attached while this recording is running, copied beside the temp audio.
    private func addSlidesWhileRecording() {
        guard isRecording, let tmp = tempURL else { return }
        let urls = chooseSlideDecks()
        guard !urls.isEmpty else { return }
        if let error = attachSlideDecks(urls, beside: tmp) {
            tell("Couldn't add slides", error)
            return
        }
        statusWindowCache?.noteChange()
        refresh()
    }

    private func recordingSlideLine() -> String {
        guard isRecording, let tmp = tempURL else { return "" }
        let names = attachedSlideNames(beside: tmp)
        return names.isEmpty ? "" : names.joined(separator: ", ")
    }

    /// A mark during class: timestamp from the recorder, or from the start of this Mac's audio.
    func mark(_ label: String) {
        guard isRecording, let tmp = tempURL else { return }
        let t = recorder?.currentTime ?? Date().timeIntervalSince(startedAt ?? Date())
        marks.append((t, label))
        writeMarks(beside: tmp)
    }

    /// `--selftest-marks`: the saved sidecar must hold the three marks, in order.
    private func checkSavedMarks() {
        let files = ((try? FileManager.default.contentsOfDirectory(at: saveDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "m4a" }
        guard let audio = files.first else {
            status = "FAILED: marks self-test saved no recording"
            return
        }
        let url = marksURL(for: audio)
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let saved = obj["marks"] as? [[String: Any]] else {
            status = "FAILED: marks sidecar missing beside \(audio.lastPathComponent)"
            return
        }
        let labels = saved.compactMap { $0["label"] as? String }
        if labels != ["didn't follow", "this matters", "deadline"] {
            status = "FAILED: marks sidecar has \(labels)"
        }
    }

    /// `--selftest-slot`: the saved sidecar must hold the matched class slot.
    private func checkSavedSlot() {
        let files = ((try? FileManager.default.contentsOfDirectory(at: saveDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "m4a" }
        guard let audio = files.first else {
            status = "FAILED: slot self-test saved no recording"
            return
        }
        let url = slotURL(for: audio)
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            status = "FAILED: slot sidecar missing beside \(audio.lastPathComponent)"
            return
        }
        let course = obj["course"] as? String
        let kind = obj["kind"] as? String
        let room = obj["room"] as? String
        let className = obj["class"] as? String
        if course != "MATH101" || kind != "lecture" || room != "Hall 1130" || className != "Calculus" {
            status = "FAILED: slot sidecar has \(obj)"
        }
    }

    /// Burst-transcribe finished CAF chunks while recording. Self-tests skip this so they stay short.
    private func startLiveDraft(audio: URL) {
        stopLiveDraft(wait: false)
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") }) { return }
        if intelMac || env["LIVE_DRAFT"] == "0" { return }   // an Intel Mac transcribes at night only
        guard runtimeReady() else { return }
        let py = runtimePython()
        let cache = workDir.appendingPathComponent(audio.deletingPathExtension().lastPathComponent + ".draft.json")
        let stopFile = workDir.appendingPathComponent(audio.deletingPathExtension().lastPathComponent + ".stop")
        try? FileManager.default.removeItem(at: cache)
        try? FileManager.default.removeItem(at: stopFile)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: py)
        let started = ISO8601DateFormatter().string(from: startedAt ?? Date())
        // Before anyone has said where recordings go, that folder can be iCloud Drive, and the words stay out of it.
        let published = (folderPending ? workDir : meetingsDir).appendingPathComponent("live-draft.json")
        p.arguments = [script.path, "--live", audio.path, "--cache", cache.path, "--stop-file", stopFile.path,
                       "--publish", published.path,
                       "--title", name, "--started-at", started]
        if !name.isEmpty { p.arguments?.append(contentsOf: ["--class", name]) }
        var e = env
        let plist = launchAgentsDir.appendingPathComponent("com.\(NSUserName()).meeting-transcriber.plist")
        if let agent = (NSDictionary(contentsOf: plist) as? [String: Any])?["EnvironmentVariables"] as? [String: String] {
            e.merge(agent) { _, b in b }
        }
        e["PATH"] = pipelinePATH()
        e["FFMPEG"] = ffmpegBinary()
        e["FLUIDAUDIO_BIN"] = e["FLUIDAUDIO_BIN"] ?? fluidBinary()
        e["MEETINGS_DIR"] = meetingsDir.path
        p.environment = e
        if let log = FileHandle(forWritingAtPath: logURL.path) {
            log.seekToEndOfFile()
            p.standardOutput = log
            p.standardError = log
        }
        do {
            try p.run()
            liveWorker = p
            liveAudio = audio
            liveCache = cache
            liveStopFile = stopFile
            livePublished = published
            if let names = ownNames, !names.contains("live-draft.json") { ownNames = names + ["live-draft.json"] }   // so its own words don't stay behind
        } catch {
            liveWorker = nil
        }
    }

    private func stopLiveDraft(wait: Bool) {
        if let stop = liveStopFile {
            FileManager.default.createFile(atPath: stop.path, contents: Data())
        }
        if wait, let p = liveWorker, p.isRunning {
            let deadline = Date().addingTimeInterval(180)
            while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
            if p.isRunning { p.terminate() }
        }
        liveWorker = nil
    }

    /// The copy the draft read of the recording that was just saved, and nothing else: another `.live.caf` can be all
    /// that is readable of a recording that ended in a crash.
    private func removeLiveSidecars(of recording: URL) {
        try? FileManager.default.removeItem(at: liveCopy(of: recording))
        try? FileManager.default.removeItem(at: savedMark(for: recording))
    }

    /// The words of a draft that was cut off. The transcriber starts again from the sound.
    private func removeDraftFiles(of recording: URL) {
        removeLiveSidecars(of: recording)
        for audio in [recording, liveCopy(of: recording)] {
            for end in ["draft.json", "stop"] {
                try? FileManager.default.removeItem(at: audio.deletingPathExtension().appendingPathExtension(end))
            }
        }
    }

    /// The draft of one recording. After Stop it goes with the save of that recording: the next one can have a draft of its own by then.
    private struct LiveDraft { var worker: Process?, cache: URL?, stop: URL?, published: URL? }
    /// Where the drafts of recordings that have ended may still write their words.
    private var endingDrafts: [URL] = []

    private func takeLiveDraft() -> LiveDraft {
        let draft = LiveDraft(worker: liveWorker, cache: liveCache, stop: liveStopFile, published: livePublished)
        if let livePublished { endingDrafts.append(livePublished) }
        (liveWorker, liveCache, liveStopFile, liveAudio, livePublished) = (nil, nil, nil, nil, nil)
        return draft
    }

    /// Call this once for each draft, when it writes no more. True when no other one writes its words into the same file.
    private func ended(_ draft: LiveDraft) -> Bool {
        if let i = endingDrafts.firstIndex(where: { $0 == draft.published }) { endingDrafts.remove(at: i) }
        return livePublished != draft.published && !endingDrafts.contains { $0 == draft.published }
    }

    /// The recording is not in the Inbox, so its draft has nowhere to go.
    private func drop(_ draft: LiveDraft) {
        if let p = draft.worker, p.isRunning { p.terminate() }
        if ended(draft), let published = draft.published { removeLiveWords(published) }
        for file in [draft.cache, draft.stop].compactMap({ $0 }) { try? FileManager.default.removeItem(at: file) }
    }

    /// `folder`: the recordings folder when the recording was stopped.
    private func finishLiveDraft(_ draft: LiveDraft, beside dest: URL, of recording: URL, folder: URL) {
        let cache = draft.cache, stop = draft.stop, worker = draft.worker, published = draft.published
        guard let cache, worker != nil else {
            _ = ended(draft)
            try? Data().write(to: readySidecar(for: dest))
            kickDraftAgent()
            removeLiveSidecars(of: recording)
            return
        }
        try? Data().write(to: draftPendingSidecar(for: dest))
        try? Data().write(to: readySidecar(for: dest))
        DispatchQueue.global(qos: .utility).async {
            if let worker, worker.isRunning {
                let deadline = Date().addingTimeInterval(180)
                while worker.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
                if worker.isRunning { worker.terminate() }
            }
            DispatchQueue.main.async {
                let again = !self.ended(draft)   // by the next recording
                let now = meetingsDir
                // The recordings folder can be another one by now. Then the recording moves there first, and its words follow it.
                self.moves.async {
                    let fm = FileManager.default
                    let moved = now.appendingPathComponent(String(dest.path.dropFirst(folder.path.count)))
                    let dest = fm.fileExists(atPath: dest.path) || !fm.fileExists(atPath: moved.path) ? dest : moved
                    let destCache = draftSidecar(for: dest)
                    if fm.fileExists(atPath: cache.path) {
                        try? fm.removeItem(at: destCache)
                        try? fm.moveItem(at: cache, to: destCache)
                    }
                    try? fm.removeItem(at: draftPendingSidecar(for: dest))
                    if let stop { try? fm.removeItem(at: stop) }
                    if let published, !again, !sameFolder(published.deletingLastPathComponent(), now) { removeLiveWords(published) }
                    self.removeLiveSidecars(of: recording)
                    kickDraftAgent()
                }
            }
        }
    }

    /// What a recording ends with. A Mac that shuts down waits only seconds for its apps.
    enum Ending { case stop, quit, shutdown }

    /// Quit during a recording waits for ffmpeg, which lets other events in. A recording that began then would be lost.
    private var converting = false
    private var quitsWhenSaved = false

    /// A recording that has ended, with all that its save needs. The next one can be running by then, with another name, class and marks.
    private struct Save {
        let recording: URL
        var ticket: RecordingTicket
        let dir: URL, folder: URL       // where it goes, and the recordings folder that is in
        let slot: ClassSlot?            // the class or event it is of, for the window
        var beside: [(ending: String, file: Data)] = []   // also kept here, for a disk that had no room for them beside the recording
        var capture: [String: Any] = [:]
        var keys: [Double] = []         // when keys were pressed. In memory only
        var draft: LiveDraft?           // nil for one that a crash or a failed save left
        var because: String?            // what stopped it, if nobody did
        var firstEver = false
        var id: String { recording.deletingPathExtension().lastPathComponent }
    }

    func stop() { endRecording(.stop) }
    private func stop(because why: String) { endRecording(.stop, because: why) }

    private func endRecording(_ ending: Ending, because why: String? = nil) {
        guard isRecording, let tmp = tempURL else { return }
        converting = true
        defer {
            converting = false
            if quitsWhenSaved { DispatchQueue.main.async { self.allSaved() } }
        }
        systemStartID = UUID()
        closeSilentSpan()
        var keys: [Double] = []
        if let r = recorder {
            r.onStopped = nil
            r.stop()
            let pressed = keyWatcher?.stop() ?? []
            keyWatcher = nil
            if KeyClickPref.on { keys = r.seconds(at: pressed) }
            recorder = nil
        }
        if let s = systemRecorder {
            s.onStopped = nil
            s.stop()
            systemRecorder = nil
        }
        if let stop = liveStopFile {
            FileManager.default.createFile(atPath: stop.path, contents: Data())
        }
        systemAudioStarting = false
        recordSource = nil
        systemAudioBundleID = ""
        systemAudioAppName = ""
        timer?.invalidate(); timer = nil
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        var kept = ticket()
        kept.stopped = true
        kept.saving = true
        // Before the file lands in the Inbox: the transcriber can start on it at once, and sorts by these lists.
        let elsewhere = isElsewhere(kept)
        // Should Lectern be ended before it is saved, the next launch goes on with this.
        keepBeside(tmp, kept, elsewhere: elsewhere)
        let files = [(MarksFile.ending, marksFile()), (SlotFile.ending, slotFile(kept.slot, notThisClass: kept.notThisClass, elsewhere: elsewhere)),
                     (CaptureFile.ending, Self.sidecar(capture()))]
        let draft = takeLiveDraft()
        let s = Save(recording: tmp, ticket: kept, dir: saveDir, folder: meetingsDir, slot: recordingSlot ?? recordingEventSlot(),
                     beside: files.compactMap { end, file in file.map { (end, $0) } }, capture: capture(), keys: keys, draft: draft,
                     because: why, firstEver: !recordingsOnDisk())
        // The next recording starts with nothing of this one.
        tempURL = nil
        marks = []
        silentSpans = []
        silentOpen = nil
        recordingSlot = nil
        recordingEvent = nil
        status = s.because.map(Self.stopped) ?? ""
        if ending == .stop {
            save(s)
            findUnsaved()
            refresh()
            return
        }
        saving.append(s)   // so that Today says so while ffmpeg works
        defer { saving.removeAll { $0.id == s.id } }
        do {
            // An hour of sound takes seconds to convert, and more to copy to another disk. Within one disk it only gets
            // another name. What has to be copied waits for the next launch, which saves it by itself.
            if ending == .shutdown, !onSameVolume(tmp, s.dir) { throw ShuttingDown() }
            // Within one disk, and without ffmpeg, nothing has to be waited for.
            let (dest, whole, _) = try ending == .shutdown ? Self.put(s, convert: false, soften: false)
                                                           : Self.awaited { try Self.put(s, soften: false) }
            if !whole { appendLog("record: no room for the slides of \(dest.lastPathComponent)") }
            drop(draft)   // nobody would be left to hand over the draft that is still being written
            removeLiveSidecars(of: tmp)
            try? Data().write(to: readySidecar(for: dest))
            kickDraftAgent()
            savedBeforeSetup([dest.lastPathComponent])
            moveWaiting(from: s.folder, only: [dest.lastPathComponent])   // another one was chosen while it was saved
            status = saidSaved(dest, whole: whole)
        } catch {
            keepUnsaved(s, because: error)
        }
    }

    /// Done on another thread. Until then events come in, as while a program is waited for: a slow disk must not look like a hang.
    private static func awaited<T>(_ work: @escaping () throws -> T) throws -> T {
        var result: Result<T, Error>?
        let done = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: done) { result = Result { try work() } }
        while done.wait(timeout: .now()) == .timedOut { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
        return try result!.get()
    }

    private static func stopped(because why: String) -> String { "The recording was stopped because \(why)." }

    /// Bring a recording to the Inbox beside everything else. One after the other, and each in the order it was stopped.
    private func save(_ s: Save) {
        saving.append(s)
        moves.async {
            crashInTest("waiting")
            let result = Result { try Self.put(s, soften: !s.keys.isEmpty) }
            if s.draft == nil, let (dest, _, _) = try? result.get() {
                try? Data().write(to: readySidecar(for: dest))
                self.removeDraftFiles(of: s.recording)
                kickDraftAgent()
            }
            DispatchQueue.main.async { self.saved(s, result) }
        }
    }

    /// The sound of a recording and what belongs beside it, to the Inbox. On any thread. The sound as it was recorded goes
    /// last, when all of the rest is there. When this throws, the recording is where it was. `softened`: the copy to be made of it.
    private static func put(_ s: Save, convert: Bool = true, soften: Bool) throws -> (dest: URL, whole: Bool, softened: String?) {
        let fm = FileManager.default
        var ticket = s.ticket, whole: Bool?, softened: String?
        func rest(_ dest: URL) -> Bool {
            let moved = moveRecordingSidecars(from: s.recording, to: dest, by: { try moveWhole($0, to: $1) })
            for (end, file) in s.beside where (try? Data(contentsOf: fileBeside(dest, end))) != file {
                try? file.write(to: fileBeside(dest, end), options: .atomic)
            }
            return moved
        }
        func cutOff() throws -> URL? {
            guard let dest = placeOfCutSave(s.recording, ticket) else { return nil }
            try flushToDisk(dest)
            try flushNames(in: dest.deletingLastPathComponent())
            let sound = readableRecording(s.recording)
            whole = rest(dest)
            try? fm.removeItem(at: sound)
            return dest
        }
        let dest = try cutOff() ?? fileRecording(s.recording, as: fileName(ticket), in: s.dir, convert: convert, goes: {
            ticket.goesTo = $0.path
            writeTicket(ticket, for: s.recording)
        }) { sound, dest in
            whole = rest(dest)
            crashInTest("beside")
            // Its typing is softened in a copy after this. Not when Lectern is being quit: nobody would be left to do it.
            if soften { softened = SoftenedCopies.take(sound) }
            guard let softened else { try? fm.removeItem(at: sound); return }
            try? sidecar(s.capture.merging([CaptureFile.Key.softened: softened]) { $1 })?.write(to: fileBeside(dest, CaptureFile.ending), options: .atomic)
        }
        crashInTest("let go")
        let all = whole ?? rest(dest)
        // Should Lectern end now, the live copy is not a recording to save.
        if fm.fileExists(atPath: liveCopy(of: s.recording).path) { fm.createFile(atPath: savedMark(for: s.recording).path, contents: Data()) }
        (ticket.saving, ticket.goesTo) = (nil, nil)
        clearWorkFiles(of: s.recording, ticket: ticket, keeping: !all)
        return (dest, all, softened)
    }

    private func saved(_ s: Save, _ result: Result<(dest: URL, whole: Bool, softened: String?), Error>) {
        saving.removeAll { $0.id == s.id }
        switch result {
        case .success(let (dest, whole, softened)):
            if !whole { appendLog("record: no room for the slides of \(dest.lastPathComponent)") }
            whyUnsaved[s.id] = nil
            statusWindowCache?.recordingSaved(s.slot)
            if let draft = s.draft { finishLiveDraft(draft, beside: dest, of: s.recording, folder: s.folder) }
            savedBeforeSetup([dest.lastPathComponent])
            moveWaiting(from: s.folder, only: [dest.lastPathComponent])   // another one was chosen while it was saved
            // What was said since it was stopped stays, such as why the microphone did.
            let quiet = s.draft == nil || status.isEmpty || status.hasPrefix("Saved “") || status == s.because.map(Self.stopped)
            if !isRecording && quiet || !whole { status = saidSaved(dest, whole: whole) + (s.because.map { " (stopped because \($0))" } ?? "") }
            if let softened { SoftenedCopies.make(softened, keys: s.keys) { [weak self] in self?.letUpdateInstall() } }
            // The first recording: show where it is and that a draft is on its way. After that the menu bar is enough.
            if s.firstEver, !isRecording, !CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }) {
                statusWindow().show()
            }
        case .failure(let error): keepUnsaved(s, because: error)
        }
        findUnsaved()
        refresh()
        letUpdateInstall()
        allSaved()
    }

    /// What waits for the saves: a quit, and the tests.
    private func allSaved() {
        guard !isSaving, !converting else { return }
        let waiting = whenSaved
        whenSaved = []
        waiting.forEach { $0() }
        if quitsWhenSaved {
            quitsWhenSaved = false
            NSApp.terminate(nil)
        }
    }
    private var whenSaved: [() -> Void] = []
    private func afterSaves(_ work: @escaping () -> Void) {
        whenSaved.append(work)
        allSaved()
    }

    /// Not while a recording is being saved, nor before the rest of a class was recorded or declined: the relaunch forgets that.
    private func letUpdateInstall() {
        guard !isRecording, !converting, !isSaving, cutShort == nil, SoftenedCopies.working == 0 else { return }
        LecternUpdates.shared.recordingFinished()
    }

    // MARK: recordings that are not in the Inbox yet

    /// They stay here until they are saved, however often that fails and Lectern is opened.
    private var unsaved: [UnsavedRecording] = []
    /// On their way to the Inbox now, in that order.
    private var saving: [Save] = []
    var isSaving: Bool { !saving.isEmpty }
    private var whyUnsaved: [String: String] = [:]

    /// What has to be known to save the recording that is running, should Lectern not get to it.
    private func ticket() -> RecordingTicket {
        RecordingTicket(name: name, startedAt: startedAt ?? Date(), event: recordingEvent, slot: recordingSlot, notThisClass: notThisClass)
    }

    /// "2026-11-04 14.10 Calculus"
    private static func fileName(_ t: RecordingTicket) -> String {
        stamp(t.startedAt, "yyyy-MM-dd HH.mm") + " " + t.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
    }

    private func isElsewhere(_ t: RecordingTicket) -> Bool {
        let listed = classNames()
        return t.event == nil && listed.contains(t.name) && ensureClassVocab(t.name, course: t.slot?.course, timetable: listed)
    }

    private static let slidesLeft = "There was no room for its slides"

    private func saidSaved(_ dest: URL, whole: Bool = true) -> String {
        "Saved “\(dest.lastPathComponent)”" + (whole ? "" : ". \(Self.slidesLeft): they are still in Application Support/Lectern") + (waitsFor.map { ". " + $0 } ?? (intelMac ? "; transcribed \(Night.saved().when())" : "; transcribing in the background"))
    }

    private func findUnsaved() {
        unsaved = listUnsaved(except: tempURL)
        whyUnsaved = whyUnsaved.filter { why in unsaved.contains { $0.id == why.key } }
        statusWindowCache?.noteChange()
    }

    /// Everything about a recording that has ended goes beside it, for the next try.
    private func keepBeside(_ tmp: URL, _ ticket: RecordingTicket, elsewhere: Bool) {
        writeTicket(ticket, for: tmp)
        writeMarks(beside: tmp)
        writeSlot(ticket.slot, notThisClass: ticket.notThisClass, beside: tmp, elsewhere: elsewhere)
        writeCapture(beside: tmp)
    }

    private func keepUnsaved(_ s: Save, because error: Error) {
        if let draft = s.draft { drop(draft) }
        var ticket = s.ticket
        ticket.saving = nil
        writeTicket(ticket, for: s.recording)
        whyUnsaved[s.id] = error.localizedDescription
        // One that was tried again says so in its row. During the next recording they all do.
        if !isRecording { status = s.draft == nil ? "" : "Could not save: \(error.localizedDescription) The recording is kept, and Today can try again." }
        appendLog("record: could not save \(s.recording.lastPathComponent): \(error.localizedDescription)")
    }

    /// The menu's word on it.
    private var savingLine: String? {
        guard let first = saving.first else { return nil }
        let what = saving.count > 1 ? "\(saving.count) recordings" : first.ticket.name == "Meeting" ? "the last recording" : "“\(first.ticket.name)”"
        return "Saving \(what)" + (quitsWhenSaved ? ", then Lectern quits" : "…")
    }

    /// What a recording is saved as. One without a ticket is from an older version: the timetable says which class was on.
    private func ticket(of x: UnsavedRecording) -> RecordingTicket {
        if let t = x.ticket { return t }
        let slot = slotOnNow(timetableSlots(), now: x.startedAt)
        return RecordingTicket(name: slot?.className ?? "Meeting", startedAt: x.startedAt, event: slot?.isEvent == true ? slot?.className : nil,
                               slot: slot?.isEvent == true ? nil : slot)
    }

    private func unsavedRows() -> [UnsavedRow] {
        unsaved.map { x in
            let t = ticket(of: x), title = "\(t.name == "Meeting" ? "Recording" : t.name), \(stamp(x.startedAt, "EEE MMM d, HH:mm"))"
            let detail: String, action: UnsavedRow.Action
            if t.saved {
                detail = "Saved up to the moment it was cut off. This file cannot be opened, but it can hold a little more: see “Recovering an unsaved recording” in Help."
                action = .trash
            } else if x.seconds <= 0 {
                detail = "It was cut off, and macOS cannot open the file: see “Recovering an unsaved recording” in Help."
                action = .show
            } else if saving.contains(where: { $0.id == x.id }) {
                (detail, action) = ("Saving\(quitsWhenSaved ? ", then Lectern quits" : "") · \(lengthInWords(x.seconds))", .saving)
            } else if let why = whyUnsaved[x.id] {
                (detail, action) = ("\(lengthInWords(x.seconds)) · Could not save: \(why)", .retry)
            } else {
                (detail, action) = ("\(lengthInWords(x.seconds)) · Not saved yet" + (t.stopped ? "" : ": Lectern was cut off while it recorded"), .save)
            }
            return UnsavedRow(id: x.id, title: title, detail: detail, action: action)
        }
    }

    private func unsavedClicked(_ id: String) {
        guard let row = unsavedRows().first(where: { $0.id == id }), let x = unsaved.first(where: { $0.id == id }) else { return }
        switch row.action {
        case .save, .retry: saveUnsaved(id)
        case .saving: break
        case .show: NSWorkspace.shared.activateFileViewerSelecting([x.recording])
        case .trash:
            try? FileManager.default.trashItem(at: x.recording, resultingItemURL: nil)
            clearWorkFiles(of: x.recording, keeping: true)   // slides that found no room in the Inbox
            findUnsaved()
        }
    }

    /// Bring a recording that a crash or a failed save left into the Inbox, with its marks, slides, date and class. An hour
    /// of sound takes a while to convert, so not on the main thread.
    private func saveUnsaved(_ id: String) {
        guard let x = unsaved.first(where: { $0.id == id }), x.seconds > 0, !saving.contains(where: { $0.id == id }) else { return }
        var t = ticket(of: x)
        if let event = t.event { ensureEventVocab(event) }
        writeSlot(t.slot, notThisClass: t.notThisClass, beside: x.recording, elsewhere: isElsewhere(t))
        // Somebody wants it saved, so the next launch tries too. And it is this Lectern that does. goesTo stays: its sound can be there.
        (t.stopped, t.saving, t.pid) = (true, true, getpid())
        writeTicket(t, for: x.recording)
        save(Save(recording: x.recording, ticket: t, dir: saveDirOverride ?? t.event.map { inbox.appendingPathComponent($0) } ?? inbox,
                  folder: meetingsDir, slot: t.slot))
        statusWindowCache?.noteChange()
    }

    // MARK: helpers

    private func elapsed() -> String {
        let s = Int(Date().timeIntervalSince(startedAt ?? Date()))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// Record for class: the class list written from the calendar or an uploaded schedule.
    /// Canvas hubs, orientation modules and unmatched Canvas titles stay off that submenu.
    /// Canvas courses stay on the Canvas card.
    private func classNames() -> [String] {
        var names: [String] = []
        if let data = try? Data(contentsOf: classListFile),
           let listed = try? JSONDecoder().decode([String].self, from: data) {
            names = listed
        } else if let data = try? Data(contentsOf: slotsFile),
                  let cached = try? JSONDecoder().decode([ClassSlot].self, from: data) {
            names = Array(Set(cached.filter { !$0.isEvent }.map(\.className).filter { !$0.isEmpty })).sorted()
        }
        return names.filter { isRecordableClassName($0) }
    }

    /// A message that needs seeing gets its own menu item; the rest wait in the status window. Unsaved recordings, no
    /// mic, a failed save and a recording cut short by the lid would otherwise go unnoticed. A running accurate pass
    /// is progress, not a warning.
    private var statusIsProblem: Bool {
        messageIsProblem || unsavedNeedsYou
    }

    private var unsavedNeedsYou: Bool { unsaved.contains { $0.seconds > 0 && $0.ticket?.saved != true && !saving.map(\.id).contains($0.id) } }

    private var messageIsProblem: Bool {
        saidIsProblem || (isRecording && roomWarning != nil)
    }

    private var saidIsProblem: Bool {
        let s = said
        guard !s.isEmpty else { return false }
        if s.contains("stopped because") || s.contains(Self.slidesLeft) { return true }
        if s.hasPrefix("Saved") { return false }
        if s.hasPrefix("Accurate pass running") || s.hasPrefix("Accurate pass already running") { return false }
        if s.hasPrefix("Accurate pass finished") { return false }
        if s.hasPrefix("Installing ") || s.hasPrefix("A transcript is in progress") { return false }
        if s.localizedCaseInsensitiveContains("accurate pass") {
            return s.localizedCaseInsensitiveContains("fail")
                || s.localizedCaseInsensitiveContains("could not")
                || s.localizedCaseInsensitiveContains("did not install")
        }
        let needles = [
            "unsaved recording", "access denied", "needs permission", "No microphone",
            "Microphone stopped", "The lid is closed", "Could not", "No app is open", "Pick an app to record",
            "No audio is reaching", "No audio is coming", "No audio is playing", "Voice Isolation is on", "FAILED", "failed",
            "did not install", "Python is missing", "transcriber is missing",
            "no app available", "System audio stopped",
        ]
        return needles.contains { s.localizedCaseInsensitiveContains($0) }
    }

    /// Short status-menu title. The full sentence stays in the window.
    private func problemMenuTitle() -> String {
        let s = said
        let soundIsLost = s.hasPrefix("Could not write") || (roomLeft >= 60 && s.hasPrefix("No audio"))
        if isRecording, roomWarning != nil, !saidIsProblem || (roomLeft < RecordingRoom.soon && !soundIsLost) { return roomLeft < 60 ? "Disk full" : "Room for \(lengthInWords(roomLeft)) of sound" }
        if s.contains("unsaved recording") || !messageIsProblem { return "Unsaved recordings…" }
        if s.hasPrefix("Microphone access denied") { return "Microphone access needed" }
        if s.hasPrefix("System audio needs permission") { return "System audio access needed" }
        if s == "No microphone found" { return "No microphone found" }
        if s.hasPrefix("Microphone stopped") { return "Microphone stopped" }
        if s.hasPrefix("The lid is closed") { return "Lid closed: no microphone" }
        if s == MicMode.warning { return "Voice Isolation is on" }
        if s.hasPrefix("Could not start recording") { return "Could not start recording" }
        if s.hasPrefix("Could not list apps") { return "Could not list apps" }
        if s.hasPrefix("No app is open") { return "No app to record" }
        if s == "Pick an app to record" { return "Pick an app to record" }
        if s.hasPrefix("System audio stopped") { return "System audio stopped" }
        if s.hasPrefix("Could not record system audio") { return "Could not record system audio" }
        if s.hasPrefix("No audio is reaching the mic") || s.hasPrefix("No audio is coming") { return "No audio reaching the mic" }
        if s.hasPrefix("No audio is playing") { return "No audio playing" }
        if s.hasPrefix("Could not write") { return "Could not write recording" }
        if s.hasPrefix("Could not save") { return "Could not save recording" }
        if s.contains(Self.slidesLeft) { return "No room for the slides" }
        if s.contains("stopped because the lid") { return "Recording stopped: lid closed" }
        if s.contains("stopped because the Mac went to sleep") { return "Recording stopped: Mac slept" }
        if s.hasPrefix("Could not start accurate pass") || s.hasPrefix("Accurate pass failed") {
            return "Accurate pass failed"
        }
        if s.contains("tools did not install") { return "Accurate pass tools missing" }
        if s.hasPrefix("Lectern's Python is missing") { return "Python needed" }
        if s.hasPrefix("The transcriber is missing") { return "Transcriber missing" }
        if s.hasPrefix("FAILED:") { return "Something failed…" }
        let head = s.split(separator: ":").first.map(String.init) ?? s
        return head.count > 40 ? String(head.prefix(37)) + "…" : head
    }

    @objc private func showStatus() { statusWindow().show() }
    @objc private func openTranscripts() { NSWorkspace.shared.open(transcripts) }
    @objc private func openInbox() { NSWorkspace.shared.open(inbox) }
    @objc private func openLog() { NSWorkspace.shared.open(logURL) }

    /// The app's own run, or a nightly run that already holds the lock.
    private func accuratePassRunning() -> Bool {
        if let worker, worker.isRunning { return true }
        if accurateWatch != nil { return true }   // the agent was just asked to start
        return nightlyLockHeld()
    }

    private func appendAccurateLog(_ data: Data) {
        guard !data.isEmpty else { return }
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        if let log = try? FileHandle(forWritingTo: logURL) {
            log.seekToEndOfFile()
            log.write(data)
            try? log.close()
        }
    }

    /// Latest accurate-pass line, shown on Today while the job is active.
    private func noteAccurateOutput(_ text: String) {
        accurateOutput += text
        guard worker?.isRunning == true else { return }
        if let line = text.split(whereSeparator: \.isNewline).reversed().compactMap({ accuratePassLine(String($0)) }).first {
            status = line
            statusWindowCache?.noteChange()
        }
    }

    private func finishAccuratePass(output: String, exitCode: Int32) {
        worker = nil
        accurateWatch?.invalidate(); accurateWatch = nil
        status = accuratePassSummary(output, exitCode: exitCode)
        refresh()
        statusWindowCache?.noteChange()
    }

    /// GPU host: launchd owns the process. Watch the lock, then read the log the agent writes.
    private func watchAccurateAgent(logStart: UInt64) {
        accurateWatch?.invalidate()
        accurateLockSeen = nightlyLockHeld()
        let started = Date()
        var released: Date?
        accurateWatch = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let held = nightlyLockHeld()
            if held { self.accurateLockSeen = true }
            if self.accurateLockSeen && !held {
                // launchd knows how the agent ended a moment after its lock is free.
                let since = released ?? Date()
                released = since
                let exit = accurateAgentExit()
                if exit == nil && Date().timeIntervalSince(since) < 3 { return }
                timer.invalidate(); self.accurateWatch = nil
                let output = self.readLog(from: logStart)
                self.finishAccuratePass(output: output, exitCode: exit ?? 0)
                return
            }
            if !self.accurateLockSeen && Date().timeIntervalSince(started) > 4 {
                timer.invalidate(); self.accurateWatch = nil
                let output = self.readLog(from: logStart)
                self.finishAccuratePass(output: output, exitCode: output.isEmpty ? 1 : 0)
            }
        }
    }

    private func readLog(from offset: UInt64) -> String {
        guard let h = try? FileHandle(forReadingFrom: logURL) else { return "" }
        defer { try? h.close() }
        try? h.seek(toOffset: offset)
        let data = h.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func logSize() -> UInt64 {
        (try? FileManager.default.attributesOfItem(atPath: logURL.path)[.size] as? UInt64) ?? 0
    }

    /// The model of the accurate pass waits for another network than this hotspot. A cloud service that does the pass needs none.
    private var accurateModelWaits: Bool { downloads.stoppedBy == .metered && cloudClient(id: loadCloudStore().accurate) == nil }

    @objc private func runAccurate() {
        if accuratePassRunning() {
            status = "Accurate pass already running"
            statusWindowCache?.noteChange()
            return
        }
        // Its model waits for another network. The message about that has a Download now button.
        if accurateModelWaits {
            status = ""
            statusWindowCache?.noteChange()
            return
        }
        status = "Accurate pass running"
        statusWindowCache?.noteChange()
        // With a GPU host, the nightly agent is the one that knows it: this process has no ACCURATE_HOST and `python3`
        // on PATH is Apple's, so running the script from here would grind through the drafts on the Mac. A cloud client
        // goes before the host, and only a run by hand asks it again about a lecture in which it heard next to nothing.
        let onClient = loadCloudStore().accurate.map(cloudHasKey) ?? false
        if !accurateHost().isEmpty && !onClient {
            let start = logSize()
            let k = Process()
            k.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            k.arguments = ["kickstart", "gui/\(getuid())/com.\(NSUserName()).meeting-transcriber.nightly"]
            do {
                try k.run()
                watchAccurateAgent(logStart: start)
            } catch {
                status = "Could not start accurate pass: \(error.localizedDescription)"
                statusWindowCache?.noteChange()
            }
            return
        }
        guard let py = pipelinePython() else {
            status = noPythonYet
            statusWindowCache?.noteChange()
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: py)
        p.arguments = [script.path, "--nightly", "--force"]
        // The nightly agent's settings (Claude, the folder, advanced values), so a run by hand does what it would.
        var e = env
        let nightly = launchAgentsDir.appendingPathComponent("com.\(NSUserName()).meeting-transcriber.nightly.plist")
        if let agent = (NSDictionary(contentsOf: nightly) as? [String: Any])?["EnvironmentVariables"] as? [String: String] {
            e.merge(agent) { _, b in b }
        }
        e["PATH"] = pipelinePATH()
        e["FFMPEG"] = ffmpegBinary()
        e["PYTHONUNBUFFERED"] = "1"
        if !intelMac { e["FLUIDAUDIO_BIN"] = e["FLUIDAUDIO_BIN"] ?? fluidBinary() }
        e["MEETINGS_DIR"] = e["MEETINGS_DIR"] ?? meetingsDir.path
        p.environment = e
        accurateOutput = ""
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let reading = NSLock()   // else the end can come before the last lines, which say why it was skipped
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            reading.lock()
            defer { reading.unlock() }
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self?.appendAccurateLog(data)
            let text = String(decoding: data, as: UTF8.self)   // a piece can end inside an "é"
            DispatchQueue.main.async { self?.noteAccurateOutput(text) }
        }
        p.terminationHandler = { proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            reading.lock()
            defer { reading.unlock() }
            let rest = pipe.fileHandleForReading.readDataToEndOfFile()
            self.appendAccurateLog(rest)
            let extra = String(decoding: rest, as: UTF8.self)
            DispatchQueue.main.async {
                self.accurateOutput += extra
                self.finishAccuratePass(output: self.accurateOutput, exitCode: proc.terminationStatus)
            }
        }
        do { try p.run(); worker = p }
        catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            status = "Could not start accurate pass: \(error.localizedDescription)"
            statusWindowCache?.noteChange()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    /// Every way out but a crash: Quit here and in the Dock, an update, logout, restart and shutdown.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        // The event that quits an app says when the whole session ends.
        let why = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        let ends = [kAELogOut, kAEReallyLogOut, kAERestart, kAEShutDown, kAEShowRestartDialog, kAEShowShutdownDialog].map { OSType($0) }
        // A recording is still being saved: wait for that, unless the Mac does not. Nor when the next one is running: that is saved
        // now, and the next launch saves the one before it.
        let shutdown = why.map { ends.contains($0.typeCodeValue) || ends.contains($0.enumCodeValue) } == true
        if converting || (isSaving && !isRecording), !shutdown {
            // Not .terminateLater: this can run inside the wait for ffmpeg, which could then never end. And Record still works.
            quitsWhenSaved = true
            statusWindowCache?.noteChange()
            return .terminateCancel
        }
        phoneLink?.stop()
        endRecording(shutdown ? .shutdown : .quit)
        return .terminateNow
    }

    /// `kill`, and the last seconds of a shutdown that did not wait for the quit event.
    private func watchForTermination() {
        signal(SIGTERM) { _ in }   // not SIG_IGN: the programs Lectern starts would inherit that, and could not be ended
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            self?.phoneLink?.stop()
            self?.endRecording(.shutdown)
            Conversions.end()
            exit(0)
        }
        source.resume()
        terminated = source
    }
    private var terminated: DispatchSourceSignal?

    private struct ShuttingDown: LocalizedError { var errorDescription: String? { "the Mac was shutting down." } }
}

// App lives on the main thread; the reminder's network fetch hands its result back with DispatchQueue.main.
extension App: @unchecked Sendable {}

// `--install-pipeline`: point the launchd agents at this app, then quit. build.sh runs it; no window opens.
// `--apply-setup`: put setup.json's choices on those agents, then quit.
migrateLecternSupport()
if CommandLine.arguments.contains("--install-pipeline") {
    for note in refreshPipelineAgents() { print(note) }
    exit(0)
}
if CommandLine.arguments.contains("--apply-setup") {
    guard let s = loadSetup(), s.completed else { exit(0) }
    for note in applySetup(s) { print(note) }
    exit(0)
}
// The link to the iPhone and iPad, against an iCloud in a folder. No window, and nothing of the real iCloud.
for (flag, run) in [("--selftest-phone-link", phoneLinkSelftest), ("--selftest-phone-inbox", phoneInboxSelftest)] {
    if let i = CommandLine.arguments.firstIndex(of: flag), i + 1 < CommandLine.arguments.count {
        exit(run(URL(fileURLWithPath: CommandLine.arguments[i + 1])))
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
/// What a script in uitest.swift needs of the parts that only this file can reach.
extension App {
    /// What the 30 s timer does, with somebody at the Mac: the banner that asks to record, if one is up.
    func uitestReminder() -> NSView? {
        inUseOverride = !lidClosed() || env["LECTERN_TEST_INPUT"] == "usb"
        offerRest()
        checkReminder()
        return banner?.contentView
    }

    /// What the global shortcut does.
    func uitestHotKey() { recordFromHotKey() }

    /// The menu bar item's menu, as a click on it would show it now.
    func uitestMenu() -> NSMenu? {
        if let menu = item.menu { fillStatusMenu(menu, recording: isRecording) }
        return item.menu
    }
}

stayingOutOfTheWay = uitestStayOutOfTheWay()         // only in a test run
app.setActivationPolicy(.regular)   // Dock app; the mic stays in the menu bar
app.run()

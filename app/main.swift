// Lectern.app: the Dock app and the menu bar recorder. The transcriber is inside the app
// (Contents/Resources/Pipeline). Launchd runs that copy. Build with app/build.sh.
import Cocoa
import AVFoundation
import Sparkle
import Darwin
import IOKit
import EventKit
import UniformTypeIdentifiers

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

/// A course code: letters then digits ("MATH101", "MATH 101", "CS110A").
func isCourseCode(_ t: String) -> Bool {
    t.range(of: #"^[A-Z]{2,5} ?\d{2,4}[A-Z]?\d?$"#, options: .regularExpression) != nil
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

/// The vocab file's `@remind:` line asks for tutorials too ("@remind: lectures, tutorials").
func remindsTutorials(_ text: String) -> Bool {
    text.split(separator: "\n").contains { $0.lowercased().hasPrefix("@remind:") && $0.lowercased().contains("tutorial") }
}

/// Classes (and their course codes) whose tutorials get a reminder as well as their lectures.
func tutorialClasses(_ dir: URL = vocabDir) -> Set<String> {
    var out: Set<String> = []
    for n in vocabNicknames(dir) where n.tutorials { out.insert(n.className); if !n.code.isEmpty { out.insert(n.code) } }
    return out
}

/// A vocab file with `@noclass` is a folder of recordings that isn't a course.
func vocabIsNoClass(_ text: String) -> Bool {
    text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "@noclass" }
}

/// Course code → the vocab class whose `@match:` names it (MATH101 → Calculus).
func vocabClasses(_ dir: URL = vocabDir) -> [String: String] {
    var out: [String: String] = [:]
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".txt") && !f.hasPrefix("_") {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8),
              !vocabIsNoClass(text),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("@match:") }) else { continue }
        for token in line.dropFirst(7).split(separator: ",") {
            let t = token.trimmingCharacters(in: .whitespaces)
            if isCourseCode(t) { out[t] = String(f.dropLast(4)) }
        }
    }
    return out
}

/// class_schedule's text ("## Thu Oct 22 (today)", then "- 14:00–15:00 · class · MATH101 lecture LEC0101 · Calculus I ·
/// Hall 1130") → the classes to remind about: every lecture, and tutorials of classes with `@remind: lectures, tutorials`.
func parseSchedule(_ text: String, from start: Date, classes: [String: String], tutorials: Set<String> = tutorialClasses()) -> [ClassSlot] {
    let cal = Calendar.current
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
/// ("Calc", "Calculus", "MATH101", true), longest first.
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
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".txt") && !f.hasPrefix("_") {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8),
              !vocabIsNoClass(text),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("@match:") }) else { continue }
        let words = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let code = words.first { isCourseCode($0) } ?? ""
        let tut = remindsTutorials(text)
        for w in words { out.append((w, String(f.dropLast(4)), code, tut)) }
    }
    let value = out.sorted { $0.word.count > $1.word.count }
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
        if let line = text.split(separator: "\n").first(where: { $0.lowercased().hasPrefix("@match:") }) {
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
    if #available(macOS 14.0, *) { granted = try await store.requestFullAccessToEvents() }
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
    var failed: [String] = []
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
    /// Which machine this option is for, shown on the menu.
    let forHardware: String?
    enum CodingKeys: String, CodingKey {
        case id, menu, name, blurb, mlx, cuda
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
    enum CodingKeys: String, CodingKey {
        case defaultFast = "default_fast"
        case defaultAccurate = "default_accurate"
        case fast, accurate, levels, text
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
    return try? JSONDecoder().decode(ModelCatalog.self, from: data)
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
    let trimmed = String(cString: buf).replacingOccurrences(of: "Apple ", with: "")
    return trimmed.isEmpty ? "This Mac" : trimmed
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
func thisMacLevelId(_ levels: [HardwareLevel]) -> String? {
    let gb = machineMemoryGB()
    return levels.filter { ($0.memoryGB ?? 0) > 0 && ($0.memoryGB ?? 0) <= gb }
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
            canRemove: row["can_remove"] as? Bool ?? false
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
func recommendedPair(_ catalog: ModelCatalog, host: String = accurateHost()) -> RecommendedPair {
    let macos = machineMacOSMajor()
    let gb = machineMemoryGB()
    if !host.isEmpty {
        let level = catalog.levels.first { $0.id == "gpu8" } ?? catalog.levels[0]
        let fast = macos < 14 ? "v2" : level.fast
        return RecommendedPair(
            fast: fast, accurate: level.accurate, level: level.id,
            reason: "The accurate pass runs on \(host). Cohere Transcribe 2.0 is the default on a GPU with 8 GB; Nano if that GPU has 4 GB."
        )
    }
    let levelId = thisMacLevelId(catalog.levels) ?? (gb >= 16 ? "16" : "8")
    let level = catalog.levels.first { $0.id == levelId } ?? catalog.levels[0]
    var fast = level.fast
    var reason: String
    if gb <= 8 {
        reason = "This Mac has \(gb) GB. Cohere Nano for the draft and the accurate pass keeps both jobs inside memory."
    } else {
        reason = "This Mac has \(gb) GB. Nano drafts in minutes; Cohere Transcribe 2.0 runs overnight."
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

/// "2026-11-04 17.14 CS – Recursion" in Transcripts/CS → ("Wed Nov 4, 17:14", "CS – Recursion").
func lectureHeading(_ stem: String, cls: String) -> (when: String, title: String)? {
    guard let m = stem.range(of: #"^\d{4}-\d{2}-\d{2}( \d{2}\.\d{2})?"#, options: .regularExpression) else { return nil }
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

/// What is in Failed: recordings, and imports of a transcript without sound, which left what Lectern noted for them.
func failedRecordings() -> [String] {
    let dir = meetingsDir.appendingPathComponent("Failed")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    let job = ".lectern-import.json"
    return names.filter { name in
        !name.hasPrefix(".") && (recordingFileExts.contains((name as NSString).pathExtension.lowercased()) || name.hasSuffix(job))
    }.map { $0.hasSuffix(job) ? String($0.dropLast(job.count)) : $0 }.sorted()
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
    s.failed = failedRecordings()
    let ran = cachesDir.appendingPathComponent("meeting-transcriber-nightly.ran")
    s.lastRun = (try? FileManager.default.attributesOfItem(atPath: ran.path))?[.modificationDate] as? Date
    let remote = readRemoteJobs()
    s.remoteJobs = remote.jobs
    s.hostDown = remote.hostDown
    s.jobs = remote.jobs.filter { !$0.failed }.count
    s.host = accurateHost()
    s.lectures = allRecordings()
    s.fastRunning = fastLockHeld()
    s.accurateRunning = nightlyLockHeld()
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

/// The draft that actually downloads on this Mac. Redux needs macOS 15; Cohere Nano needs 14.
func resolvedDraftModelId(_ id: String) -> String {
    guard let option = loadModelCatalog()?.fast.first(where: { $0.id == id }),
          let need = option.minMacOS, machineMacOSMajor() < need else { return id }
    return id == "redux" ? "v3" : "v2"
}

func setupFolderBytes(_ url: URL) -> Int64 {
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

func runtimeReady() -> Bool {
    FileManager.default.isExecutableFile(atPath: runtimePython())
        && FileManager.default.isExecutableFile(atPath: runtimeDir().appendingPathComponent("bin/ffmpeg").path)
        && FileManager.default.isExecutableFile(atPath: runtimeDir().appendingPathComponent("bin/ffprobe").path)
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
    return flock(fd, LOCK_EX | LOCK_NB) != 0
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
    if skips > 0 {
        return skips == 1 ? "Accurate pass finished: no audio for 1 draft" : "Accurate pass finished: no audio for \(skips) drafts"
    }
    if let last = messages.last { return last }
    if exitCode != 0 { return "Accurate pass failed: see the log" }
    return "Accurate pass finished"
}

func stringEnv(_ raw: Any?) -> [String: String] {
    guard let e = raw as? [String: Any] else { return [:] }
    var out: [String: String] = [:]
    for (k, v) in e { out[k] = v as? String ?? "\(v)" }
    return out
}

func bootAgent(_ label: String, _ plist: URL) {
    if env["LAUNCH_AGENTS_DIR"] != nil { return }
    let uid = getuid()
    let bootout = Process()
    bootout.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    bootout.arguments = ["bootout", "gui/\(uid)/\(label)"]
    try? bootout.run(); bootout.waitUntilExit()
    let boot = Process()
    boot.executableURL = bootout.executableURL
    boot.arguments = ["bootstrap", "gui/\(uid)", plist.path]
    try? boot.run(); boot.waitUntilExit()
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
    envVars["FLUIDAUDIO_BIN"] = fluidBinary()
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
    let tracked = ["PATH": envVars["PATH"]!, "FLUIDAUDIO_BIN": envVars["FLUIDAUDIO_BIN"]!,
                   "VENV_PYTHON": envVars["VENV_PYTHON"]!, "FFMPEG": envVars["FFMPEG"]!,
                   "FFPROBE": envVars["FFPROBE"]!, "LECTERN_SUPPORT": envVars["LECTERN_SUPPORT"]!]
    let unchanged: Bool = {
        guard let old = NSDictionary(contentsOf: plist) as? [String: Any],
              (old["ProgramArguments"] as? [String]) == args,
              (old["StartCalendarInterval"] as? [String: Int]) == nightlyWakeTime else { return false }
        let have = stringEnv(old["EnvironmentVariables"])
        if tracked.contains(where: { have[$0.key] != $0.value }) { return false }
        if watch { return (old["WatchPaths"] as? [String]) == [inbox] }
        return true
    }()
    if unchanged { return false }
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
        return
    }
    if env["LAUNCH_AGENTS_DIR"] != nil { return }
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

func appShouldMoveToApplications() -> Bool {
    if appIsInApplications() { return false }
    let path = Bundle.main.bundlePath
    return path.hasPrefix("/Volumes/") || path.contains("/Downloads/")
}

/// Keep Lectern in the menu bar after login. A DMG install has no install.sh to write this.
func installLoginItem() {
    if env["LAUNCH_AGENTS_DIR"] != nil { return }
    guard let label = Bundle.main.bundleIdentifier, !label.isEmpty else { return }
    let plist = launchAgentsDir.appendingPathComponent("\(label).plist")
    let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/Lectern").path
    if let root = NSDictionary(contentsOf: plist) as? [String: Any],
       let args = root["ProgramArguments"] as? [String], args == [binary] {
        return
    }
    let root: [String: Any] = [
        "Label": label,
        "ProgramArguments": [binary],
        "RunAtLoad": true,
        "KeepAlive": false,
    ]
    try? FileManager.default.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
    guard (root as NSDictionary).write(to: plist, atomically: true) else { return }
    bootAgent(label, plist)
}

/// Copy a DMG or Downloads launch into Applications, then reopen that copy.
/// Returns true when this process should quit because the Applications copy is opening.
func offerMoveToApplications() -> Bool {
    if env["LAUNCH_AGENTS_DIR"] != nil { return false }
    if !appShouldMoveToApplications() { return false }
    let alert = NSAlert()
    alert.messageText = "Move Lectern to Applications?"
    alert.informativeText = "Lectern works best from the Applications folder, so microphone and calendar permission stay with that copy."
    alert.addButton(withTitle: "Move to Applications")
    alert.addButton(withTitle: "Not now")
    guard alert.runModal() == .alertFirstButtonReturn else { return false }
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
            NSWorkspace.shared.openApplication(at: fallback, configuration: NSWorkspace.OpenConfiguration())
            return true
        } catch {
            let fail = NSAlert()
            fail.messageText = "Could not move Lectern to Applications"
            fail.informativeText = error.localizedDescription
            fail.runModal()
            return false
        }
    }
    NSWorkspace.shared.openApplication(at: dest, configuration: NSWorkspace.OpenConfiguration())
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
    let busy = installPipelineAgents(py, meetings)
    let root = URL(fileURLWithPath: meetings)
    for name in ["Inbox", "Transcripts", "Processed", "Vocab"] {
        try? FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    installWatchdog()
    var notes: [String] = []
    if !FileManager.default.isExecutableFile(atPath: fluidBinary()) {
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

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var recorder: LectureRecorder?
    private var systemRecorder: SystemAudioRecorder?
    private var recordSource: RecordSource?
    /// Capture facts written beside the saved audio, then copied into the transcript JSON.
    private var captureMode = "mic"
    private var captureInputName: String?
    private var captureInputUID: String?
    private var captureAutomatic = true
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
    private lazy var onboarding = OnboardingWindow()
    private lazy var advancedWindow = AdvancedWindow()
    private var installer: Process?                // install-accurate.sh, one at a time
    private var queuedInstalls: [(URL, (Bool) -> Void)] = []
    private var modelDownload: Process?
    private var modelDownloadAgain = false
    private var modelDownloadAccurate = false
    private var setupDownloads: Setup?              // Set up… is waiting on these files
    private var downloadReading: DownloadReading?
    private var readingDownloads = false
    /// Set up… is fetching a pair that is not saved yet.
    var setupIsDownloading: Bool { setupDownloads != nil }
    private var runtimeInstallFailed = false
    private var modelDownloadFailed = false
    private var accurateToolsFailed = false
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
            return (isRecording ? recordingCaption() : "", message, next.map { $0.label + asks } ?? "")
        }
        w.passMessage = { [unowned self] in self.status.localizedCaseInsensitiveContains("accurate pass") ? self.status : "" }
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
            let committed = self.readLiveDraft().committed
            if committed > 0 { return "Drafted \(clockStamp(committed)) of this lecture" }
            return self.liveWorker?.isRunning == true ? "Transcribing finished stretches while the class is going."
                : "No live draft this time. The recording is transcribed later."
        }
        w.scheduleSummary = { [unowned self] in
            if self.scheduleCleared && self.uploadedName == nil { return "None (cleared)" }
            guard let name = self.uploadedName else { return "Calendar" }
            let today = Calendar.current.startOfDay(for: Date())
            if let start = self.uploadedStart, today < start {
                return "\(name) · starts \(stamp(start, "MMM d")) · \(self.slots.count) classes"
            }
            if let end = self.uploadedEnd, today > end {
                return "\(name) · ended \(stamp(end, "MMM d"))"
            }
            var s = "\(name) · \(self.slots.count) in the next 14 days"
            if let end = self.uploadedEnd { s += " · through \(stamp(end, "MMM d"))" }
            return s
        }
        w.hasUpload = { [unowned self] in self.uploadedName != nil }
        w.scheduleCleared = { [unowned self] in self.scheduleCleared && self.uploadedName == nil }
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
        w.onStop = { [unowned self] in if self.isRecording { self.stop() } }
        w.onMark = { [unowned self] label in self.mark(label) }
        w.onAddSlides = { [unowned self] in self.addSlidesWhileRecording() }
        w.recordingSlides = { [unowned self] in self.recordingSlideLine() }
        w.onSetup = { [unowned self] in self.showSetup() }
        w.onReplayOnboarding = { [unowned self] in self.showOnboardingTour() }
        w.onMenuBarChange = { [unowned self] in self.applyMenuBar() }
        w.onMore = { [unowned self] in self.showMoreSettings() }
        w.onAdvanced = { [unowned self] in self.showAdvanced() }
        w.onCheckForUpdates = { LecternUpdates.shared.updaterController?.checkForUpdates(nil) }
        w.onFactoryReset = { [unowned self] in self.confirmFactoryReset() }
        w.onRunAccurate = { [unowned self] in self.runAccurate() }
        w.accurateRunning = { [unowned self] in self.accuratePassRunning() }
        w.onOpenTranscripts = { [unowned self] in self.openTranscripts() }
        w.onOpenInbox = { [unowned self] in self.openInbox() }
        w.onOpenLog = { [unowned self] in self.openLog() }
        w.onDraftToastOpen = { [unowned self] in self.openDraftReady() }
        w.onDraftToastClose = { [unowned self] in self.closeDraftPopup(dismiss: true) }
        w.onWindowClosed = { [unowned self] in self.placeDraftPopup() }
        w.onWindowShown = { [unowned self] in self.placeDraftPopup() }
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
            LecternUpdates.shared.isRecording = { [weak self] in self?.isRecording ?? false }
            LecternUpdates.shared.start()
            AppIcon.start()   // the colour chosen in Settings
        }
        NSApp.mainMenu = mainMenu()
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let leftovers = unsavedRecordings()
        if !leftovers.isEmpty {
            status = "\(leftovers.count) unsaved recording(s) in Application Support/Lectern: see “Recovering an unsaved recording” in Help"
        }
        // Closing the lid ends the recording (see tick()). This covers the other way the
        // Mac can go to sleep mid-recording: save what we have first.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { _ in
            guard self.isRecording else { return }
            self.stop()
            self.status += " (stopped because the Mac went to sleep)"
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
                if marksTest { self.checkSavedMarks() }
                if slotTest { self.checkSavedSlot() }
                try? self.status.write(to: self.saveDir.appendingPathComponent("\(self.name)-status.txt"),
                                       atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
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
            let s = mergeSchedule(calendarSlots(items, nicknames: vocabNicknames()),
                                  extra: assignedLectureSlots(items, picks: picks, classes: vocabClasses(), source: "google"))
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
                if slots.isEmpty {
                    slots = uploadedScheduleSlots(up.text, from: Date(), nicknames: vocabNicknames(), classes: vocabClasses(),
                                                  until: uploadedEnd, since: uploadedStart)
                }
                if pastSlots.isEmpty {
                    pastSlots = uploadedPastSlots(up.text, now: Date(), nicknames: vocabNicknames(), classes: vocabClasses(),
                                                  until: uploadedEnd, since: uploadedStart)
                }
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
        if let i = args.firstIndex(of: "--selftest-import"), i + 3 < args.count {
            let url = URL(fileURLWithPath: args[i + 1])
            let day = dayArgument(args[i + 2])
            let loaded = (try? loadSchedule(at: url)) ?? (text: "", boxes: [], image: nil)
            let slots = parseUploadedSchedule(loaded.text, from: day, nicknames: vocabNicknames(), classes: vocabClasses(), boxes: loaded.boxes, image: loaded.image, until: endDateArgument(args), since: startDateArgument(args))
            writeSlotFile(slots, args[i + 3], text: loaded.text)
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
            // Thursday 14:00 on the loose fixture is MATH101. A correction has to stick in the window.
            review.correct(day: 5, time: "14:00", course: "PHYS110", kind: "lecture")
            review.dump(toText: out.appendingPathComponent("edit.txt"), image: out.appendingPathComponent("edit.png"))
            // What is saved when the class on Thursday at 14:00 is corrected, or taken out with nil.
            func lines(_ week: [(weekday: Int, hour: Int, course: String, room: String)], _ course: String?, _ kind: String = "lecture", at newTime: String? = nil) -> String {
                let review = ScheduleReviewWindow()
                var saved = "nothing"
                review.onSave = { _, text in saved = text.replacingOccurrences(of: "\n", with: " | ") }
                review.fill(slots: week.compactMap { c in
                    guard let start = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: c.hour, minute: 0, weekday: c.weekday), matchingPolicy: .nextTime) else { return nil }
                    return ClassSlot(start: start, course: c.course, kind: "lecture", room: c.room, className: c.course, end: start.addingTimeInterval(3000))
                }, source: "")
                let refused = review.correct(day: 5, time: "14:00", course: course, kind: kind, newTime: newTime) != nil
                return refused ? "refused, saved \(saved)" : saved
            }
            let rooms = [(5, 14, "MATH101", "Hall 1130"), (6, 9, "PHYS110", "Chem Lab")]
            let two = [(5, 14, "MATH101", ""), (5, 14, "CS110", ""), (4, 6, "PHYS110", "")]   // two at the same time, and one before 07:00
            let corrected = [lines(rooms, "PHYS110", at: "15:00"), lines(two, nil), lines(two, "PHYS110"), lines(two, "MATH101", at: "14:00"),
                             lines(two, "MATH101", at: "14"), lines(two, "PHYS110", "tutorial")]
            try? corrected.joined(separator: "\n").write(to: out.appendingPathComponent("edit-lines.txt"), atomically: true, encoding: .utf8)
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
        // `--selftest-menubar <folder>`: what the menu bar shows idle and while a recording is drawn.
        if let i = args.firstIndex(of: "--selftest-menubar"), i + 1 < args.count {
            selftestMenuBar(URL(fileURLWithPath: args[i + 1]))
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
        // Classes from before Lectern was on this Mac are not missed ones.
        if UserDefaults.standard.object(forKey: "missedSince") == nil {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "missedSince")
        }
        RecordHotKeyCenter.shared.onPress = { [weak self] in self?.recordFromHotKey() }
        RecordHotKeyCenter.shared.applyFromDefaults()
        migrateLecternSupport()
        installLoginItem()
        ensureRuntime()
        if runtimeReady() {
            let pipelineNotes = refreshPipelineAgents()
            if status.isEmpty, !pipelineNotes.isEmpty { status = pipelineNotes.joined(separator: " ") }
        }
        decideOnboarding()
        if let s = loadSetup(), s.completed {
            downloadChosenModels(includeAccurate: false)
            ensureAccurateTools(s)
            downloadChosenModels(includeAccurate: true)
        }
        startReminders(test: args.contains("--test-reminder"))
        startDraftWatch()
        // `--record-demo <folder>`: drive the window through a short session and write PNG frames.
        // Used to film the GitHub lander; fixtures come from the environment, as in the self-tests.
        if let i = args.firstIndex(of: "--record-demo"), i + 1 < args.count {
            recordDemo(to: URL(fileURLWithPath: args[i + 1]))
        }
    }

    /// A new Meetings folder gets the setup window. An install that already has recordings does not,
    /// and neither does one that chose Not now and has recorded since: it still has to install the
    /// accurate pass's tools. Set up… in the app opens it either way.
    private func decideOnboarding() {
        if let s = loadSetup() {
            if s.completed { return }
            if skippedSetupInUse(s) { seedExistingSetup() } else { openSetup(s) }
            return
        }
        if meetingsHaveRecordings(workDir) {
            seedExistingSetup()
            return
        }
        openSetup(Setup())
    }

    private func openSetup(_ s: Setup, more: Bool = false, tour: Bool = false) {
        onboarding.onFinish = { [unowned self] chosen in self.finishSetup(chosen) }
        onboarding.onPrepareDownloads = { [unowned self] chosen in self.beginSetupDownloads(chosen) }
        onboarding.readDownloadStatus = { [unowned self] chosen in self.setupDownloadStatus(chosen) }
        onboarding.onClosed = { [unowned self] in self.setupDownloads = nil }
        // Until Start, the file says setup is not finished, so the next launch opens this window again.
        if !s.completed { writeSetup(s) }
        // The Models page can have changed the pair since setup.json was written.
        var now = s
        if let saved = savedModelChoice() {
            now.fastModel = saved.fast
            now.accurateModel = saved.accurate
            now.modelLevel = saved.level ?? ""
        }
        onboarding.present(now, more: more, tour: tour)
    }

    @objc private func showSetup() { openSetup(loadSetup() ?? Setup()) }
    /// Settings → Rerun onboarding…. Plays the walkthrough even after setup is finished.
    @objc private func showOnboardingTour() {
        openSetup(loadSetup() ?? Setup(), tour: true)
    }
    @objc private func showMoreSettings() { openSetup(loadSetup() ?? Setup(), more: true) }
    @objc private func showAdvanced() { advancedWindow.show() }

    /// Settings → Factory reset…. Asks first, then puts every choice back to a new install.
    private func confirmFactoryReset() {
        if isRecording {
            let busy = NSAlert()
            busy.messageText = "Stop the recording first"
            busy.informativeText = "Factory reset waits until the current recording is saved."
            busy.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            busy.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Factory reset Lectern?"
        alert.informativeText = "Settings, models, naming, the menu bar, integrations, and Advanced settings go back to their defaults. Canvas, cloud keys, and Lectern's Google Calendar sign-in are forgotten. Recordings, transcripts, word lists, downloaded models, and the recordings folder stay."
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        if #available(macOS 11, *) { alert.buttons.first?.hasDestructiveAction = true }
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        applyFactoryReset()
    }

    private func applyFactoryReset() {
        _ = factoryResetLectern()
        asked = [:]
        slots = []
        pastSlots = []
        uploadedName = nil
        uploadedStart = nil
        uploadedEnd = nil
        applyMenuBar()
        RecordHotKeyCenter.shared.applyFromDefaults()
        fetchSchedule()
        statusWindowCache?.reloadAfterFactoryReset()
        refresh()
    }

    // MARK: what install.sh leaves to the app
    // install.sh builds Lectern.app. After that, the app installs its private Python and ffmpeg
    // in Application Support/Lectern/runtime, downloads the models the current choice needs, and
    // installs the accurate pass's tools (mlx-audio) when that pass runs on this Mac.

    /// Fetch Lectern's private Python and ffmpeg if this copy does not have them yet.
    private func ensureRuntime() {
        guard !runtimeReady() else { return }
        runtimeInstallFailed = false
        _ = runInstaller(pipelineDir.appendingPathComponent("install-runtime.sh"), done: { [unowned self] ok in
            self.runtimeInstallFailed = !ok
            if self.status == noPythonYet { self.status = "" }   // now it is here, or the line below says why not
            if ok {
                let notes = refreshPipelineAgents()
                if self.status.isEmpty, !notes.isEmpty { self.status = notes.joined(separator: " ") }
                if let pending = self.setupDownloads {
                    self.continueSetupDownloads(pending)
                } else {
                    self.downloadChosenModels(includeAccurate: false)
                }
            } else if self.status.isEmpty {
                self.status = "Lectern's private Python and ffmpeg did not install: see the log."
            }
        })
    }

    /// mlx-audio with Cohere Transcribe 2 in Application Support/Lectern/venv, as install-accurate.sh leaves it.
    private var accurateToolsReady: Bool {
        let lib = lecternSupportDir.appendingPathComponent("venv/lib")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: lib.path)) ?? []
        return versions.contains {
            FileManager.default.fileExists(atPath: lib.appendingPathComponent("\($0)/site-packages/mlx_audio/stt/models/cohere_asr_v2").path)
        }
    }

    @discardableResult
    private func ensureAccurateTools(_ s: Setup) -> [String] {
        guard s.accurateModel != "off", normalizedSetup(s).host.isEmpty, !accurateToolsReady else { return [] }
        accurateToolsFailed = false
        let started = runInstaller(pipelineDir.appendingPathComponent("install-accurate.sh"), done: { [unowned self] ok in
            self.accurateToolsFailed = !ok
            self.status = ok ? "" : "The accurate pass's tools did not install: see the log. Lectern tries again at the next launch."
            if ok { self.downloadChosenModels(includeAccurate: true) }
        })
        return started ? ["Installing the accurate pass's tools in the background (a few minutes). Drafts work meanwhile."] : []
    }

    /// Download the draft, speaker labels, and (when asked) the accurate model for the current choice.
    func downloadChosenModels(includeAccurate: Bool) {
        guard env["LAUNCH_AGENTS_DIR"] == nil, runtimeReady() else { return }
        modelDownloadAccurate = modelDownloadAccurate || includeAccurate
        if modelDownload != nil {
            modelDownloadAgain = true
            return
        }
        let script = modelsScript()
        guard FileManager.default.fileExists(atPath: script.path) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: runtimePython())
        var args = [script.path, "download"]
        if !modelDownloadAccurate { args.append("--draft") }
        // Set up… saves its pair at Start. Until then the downloader is told which models to fetch.
        if let s = setupDownloads {
            args += ["--fast", s.fastModel, "--accurate", s.accurateModel, "--host", normalizedSetup(s).host]
        }
        p.arguments = args
        p.currentDirectoryURL = lecternSupportDir
        var e = env
        e["PATH"] = pipelinePATH()
        e["LECTERN_SUPPORT"] = lecternSupportDir.path
        e["MODEL_CATALOG"] = modelCatalogURL().path
        e["MODEL_CONFIG"] = modelChoiceURL().path
        e["FLUIDAUDIO_BIN"] = fluidBinary()
        e["VENV_PYTHON"] = venvPython()
        e["DIARIZER"] = currentDiarizer()
        e["ACCURATE_HOST"] = accurateHost()
        e["HF_HUB_DISABLE_TELEMETRY"] = "1"
        p.environment = e
        if !FileManager.default.fileExists(atPath: logURL.path) { FileManager.default.createFile(atPath: logURL.path, contents: nil) }
        if let log = try? FileHandle(forWritingTo: logURL) {
            log.seekToEndOfFile()
            p.standardOutput = log
            p.standardError = log
        }
        p.terminationHandler = { proc in
            DispatchQueue.main.async {
                self.modelDownload = nil
                self.downloadReading = nil   // from before the last files landed
                self.modelDownloadFailed = proc.terminationStatus != 0
                if proc.terminationStatus != 0, self.status.isEmpty {
                    self.status = "A model did not download: see the log. Lectern tries again at the next launch."
                }
                if self.modelDownloadAgain {
                    self.modelDownloadAgain = false
                    let again = self.modelDownloadAccurate
                    self.modelDownloadAccurate = false
                    self.downloadChosenModels(includeAccurate: again)
                } else {
                    self.modelDownloadAccurate = false
                }
            }
        }
        do {
            try p.run()
            modelDownload = p
            modelDownloadFailed = false
        } catch {
            modelDownloadFailed = true
            if status.isEmpty { status = "A model did not download: see the log." }
        }
    }

    /// The pair on the Models page, or the one recommended for this Mac, where Set up… has none yet.
    private func withModelDefaults(_ chosen: Setup) -> Setup {
        var s = chosen
        guard s.fastModel.isEmpty || s.accurateModel.isEmpty else { return s }
        let saved = savedModelChoice()
        let rec = loadModelCatalog().map { recommendedPair($0, host: normalizedSetup(s).host) }
        if s.fastModel.isEmpty { s.fastModel = saved?.fast ?? rec?.fast ?? "cohere-nano" }
        if s.accurateModel.isEmpty { s.accurateModel = saved?.accurate ?? rec?.accurate ?? "cohere2" }
        return s
    }

    /// Set up… fetches Python, ffmpeg, the models, and the accurate-pass tools. Start saves the choice.
    private func beginSetupDownloads(_ chosen: Setup) {
        // Quitting here keeps the answers so far, and the next launch comes back to this window.
        if !chosen.completed { writeSetup(chosen) }
        let s = withModelDefaults(chosen)
        setupDownloads = s
        runtimeInstallFailed = false
        modelDownloadFailed = false
        accurateToolsFailed = false
        ensureRuntime()
        continueSetupDownloads(s)
    }

    private func continueSetupDownloads(_ s: Setup) {
        guard runtimeReady() else { return }
        let notes = refreshPipelineAgents()
        if status.isEmpty, !notes.isEmpty { status = notes.joined(separator: " ") }
        downloadChosenModels(includeAccurate: false)
        if s.accurateModel != "off", normalizedSetup(s).host.isEmpty {
            _ = ensureAccurateTools(s)
            if accurateToolsReady { downloadChosenModels(includeAccurate: true) }
        } else {
            downloadChosenModels(includeAccurate: true)
        }
    }

    private func needsLocalAccurate(_ s: Setup) -> Bool {
        s.accurateModel != "off" && normalizedSetup(s).host.isEmpty
    }

    /// What the Set up… download page shows. Required files must be ready before Start.
    private func setupDownloadStatus(_ chosen: Setup) -> SetupDownloadStatus {
        let s = withModelDefaults(chosen)
        let runtimeOK = runtimeReady()
        let draftId = resolvedDraftModelId(s.fastModel)
        let reading = readDownloads(s, draftId: draftId)
        let runtimeWorking = installer != nil && !runtimeOK
        let runtimeState: SetupDownloadState = runtimeOK ? .ready : (runtimeInstallFailed ? .failed : (runtimeWorking || installer != nil ? .working : .waiting))
        let runtimeProgress = runtimeState == .working ? (file: reading?.runtimeFile ?? "", bytes: reading?.runtimeBytes ?? 0) : (file: "", bytes: Int64(0))
        var items = [
            SetupDownloadItem(id: "runtime", title: "Python and ffmpeg",
                              detail: runtimeOK ? "In Lectern's folder" : "Private tools for transcription",
                              state: runtimeState,
                              bytes: runtimeProgress.bytes,
                              currentFile: runtimeProgress.file),
        ]
        let models = runtimeOK ? reading?.models : nil
        let draftReady = models?.fastReady == true
        let speakersReady = models?.diarizerReady == true
        let downloading = modelDownload != nil
        let draftState: SetupDownloadState = !runtimeOK ? .waiting : (draftReady ? .ready : (modelDownloadFailed ? .failed : (downloading ? .working : .waiting)))
        let speakersState: SetupDownloadState = !runtimeOK ? .waiting : (speakersReady ? .ready : (modelDownloadFailed ? .failed : (downloading && draftReady ? .working : .waiting)))
        items.append(SetupDownloadItem(
            id: "draft", title: "Draft model",
            detail: catalogModelName(kind: "fast", id: s.fastModel),
            state: draftState,
            sizeMB: catalogDownloadSizeMB(id: "draft", fast: draftId, accurate: s.accurateModel),
            bytes: draftState == .working ? reading?.draftBytes ?? 0 : 0,
            currentFile: draftState == .working ? catalogModelName(kind: "fast", id: draftId) : ""))
        let speakerName = currentDiarizer() == "nemotron" ? "Nemotron" : "Pyannote"
        items.append(SetupDownloadItem(
            id: "speakers", title: "Speaker labels",
            detail: speakerName,
            state: speakersState,
            bytes: speakersState == .working ? reading?.speakerBytes ?? 0 : 0,
            currentFile: speakersState == .working ? "\(speakerName) speaker labels" : ""))
        if needsLocalAccurate(s) {
            let toolsOK = accurateToolsReady
            let toolsWorking = installer != nil && runtimeOK && !toolsOK
            let toolsState: SetupDownloadState = !runtimeOK ? .waiting : (toolsOK ? .ready : (accurateToolsFailed ? .failed : (toolsWorking ? .working : .waiting)))
            items.append(SetupDownloadItem(
                id: "accurate-tools", title: "Accurate pass tools",
                detail: "mlx-audio for the overnight reread",
                state: toolsState,
                bytes: toolsState == .working ? reading?.toolsBytes ?? 0 : 0,
                currentFile: toolsState == .working ? "mlx-audio" : ""))
            let accurateReady = models?.accurateReady == true
            let accurateState: SetupDownloadState = !toolsOK ? .waiting : (accurateReady ? .ready : (modelDownloadFailed ? .failed : (downloading && speakersReady && modelDownloadAccurate ? .working : .waiting)))
            items.append(SetupDownloadItem(
                id: "accurate", title: "Accurate model",
                detail: catalogModelName(kind: "accurate", id: s.accurateModel),
                state: accurateState,
                sizeMB: catalogDownloadSizeMB(id: "accurate", fast: s.fastModel, accurate: s.accurateModel),
                bytes: accurateState == .working ? reading?.accurateBytes ?? 0 : 0,
                currentFile: accurateState == .working ? catalogModelName(kind: "accurate", id: s.accurateModel) : ""))
        } else {
            items.append(SetupDownloadItem(id: "accurate-tools", title: "Accurate pass tools",
                                          detail: s.accurateModel == "off" ? "The accurate pass is off" : "The accurate pass runs on another machine",
                                          state: .skipped))
            items.append(SetupDownloadItem(id: "accurate", title: "Accurate model",
                                          detail: s.accurateModel == "off" ? "The accurate pass is off" : "The accurate pass runs on another machine",
                                          state: .skipped))
        }
        let required = items.filter { $0.state != .skipped }
        let failed = required.contains { $0.state == .failed }
        // Files can look finished while the downloader still has some to fetch or check.
        let ready = modelDownload == nil && required.allSatisfy { $0.state == .ready }
        let working = modelDownload != nil || reading == nil || required.contains { $0.state == .working }
        let summary: String
        if failed {
            summary = "A download did not finish. Check the network, then try again. Details are in the log."
        } else if ready {
            summary = "Everything Lectern needs is on this Mac."
        } else if let line = downloadWorkingSummary(items) {
            summary = line
        } else if !runtimeOK {
            summary = "Fetching Python and ffmpeg first. The models follow."
        } else {
            summary = "Downloading the models this Mac will use. Keep Lectern open until this finishes."
        }
        return SetupDownloadStatus(items: items, ready: ready, failed: failed, working: working, summary: summary)
    }

    private func downloadWorkingSummary(_ items: [SetupDownloadItem]) -> String? {
        let active = items.filter { $0.state == .working }
        guard !active.isEmpty else { return nil }
        if active.count > 1 {
            return "Downloading \(active.map(\.title).joined(separator: " and ")). Keep Lectern open until this finishes."
        }
        let item = active[0]
        var line = "Downloading \(item.title)"
        if !item.currentFile.isEmpty, item.currentFile != item.title {
            line += ": \(item.currentFile)"
        } else if !item.detail.isEmpty {
            line += ": \(item.detail)"
        }
        if let mb = item.sizeMB, mb > 0, item.bytes > 0 {
            line += " · \(formatDownloadBytes(item.bytes)) of \(formatDiskMB(mb))"
        } else if item.bytes > 0 {
            line += " · \(formatDownloadBytes(item.bytes))"
        }
        line += ". Keep Lectern open until this finishes."
        return line
    }

    /// What is on disk so far. Asking models.py and adding up folders takes a tenth of a second or
    /// more, so it runs off the main thread and the page shows the last answer.
    private struct DownloadReading {
        var pair: String
        var models: ModelReadyFlags?
        var runtimeFile = "", runtimeBytes: Int64 = 0
        var draftBytes: Int64 = 0, speakerBytes: Int64 = 0, toolsBytes: Int64 = 0, accurateBytes: Int64 = 0
    }

    private func readDownloads(_ s: Setup, draftId: String) -> DownloadReading? {
        let host = normalizedSetup(s).host
        let pair = [s.fastModel, s.accurateModel, host].joined(separator: "\n")
        if !readingDownloads {
            readingDownloads = true
            let asked = modelDownload
            let runtimeOK = runtimeReady()
            let tools = needsLocalAccurate(s) && !accurateToolsReady
            DispatchQueue.global(qos: .userInitiated).async {
                var r = DownloadReading(pair: pair)
                if runtimeOK {
                    r.models = self.readModelDownloadStatus(fast: s.fastModel, accurate: s.accurateModel, host: host)
                    r.draftBytes = setupFolderBytes(fluidAudioModelsDir().appendingPathComponent(draftModelFolder(draftId)))
                    r.speakerBytes = self.speakerLabelBytes()
                    if tools { r.toolsBytes = setupFolderBytes(lecternSupportDir.appendingPathComponent("venv")) }
                    r.accurateBytes = self.accurateModelBytes(s.accurateModel)
                } else {
                    (r.runtimeFile, r.runtimeBytes) = self.runtimeDownloadProgress()
                }
                DispatchQueue.main.async {
                    self.readingDownloads = false
                    // A download that ended meanwhile makes this answer old.
                    if self.modelDownload === asked { self.downloadReading = r }
                }
            }
        }
        return downloadReading?.pair == pair ? downloadReading : nil
    }

    private func runtimeDownloadProgress() -> (file: String, bytes: Int64) {
        let cache = runtimeDir().appendingPathComponent("cache")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []).sorted()
        if let part = names.first(where: { $0.hasSuffix(".part") }) {
            let url = cache.appendingPathComponent(part)
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return (String(part.dropLast(5)), size)
        }
        let bytes = setupFolderBytes(runtimeDir())
        if bytes > 0 { return ("Python and ffmpeg", bytes) }
        return ("Python and ffmpeg", 0)
    }

    private func speakerLabelBytes() -> Int64 {
        let root = fluidAudioModelsDir()
        let folders = currentDiarizer() == "nemotron"
            ? ["nemotron-3-diarization", "nemotron-3-diarization-coreml"]
            : ["speaker-diarization", "speaker-diarization-coreml"]
        return folders.reduce(0) { $0 + setupFolderBytes(root.appendingPathComponent($1)) }
    }

    private func accurateModelBytes(_ id: String) -> Int64 {
        guard let repo = loadModelCatalog()?.accurate.first(where: { $0.id == id })?.mlx, !repo.isEmpty else { return 0 }
        let folder = "models--" + repo.replacingOccurrences(of: "/", with: "--")
        return setupFolderBytes(huggingFaceHubDir().appendingPathComponent(folder))
    }

    private func catalogModelName(kind: String, id: String) -> String {
        guard let catalog = loadModelCatalog() else { return id }
        if kind == "fast" { return catalog.fast.first { $0.id == id }?.name ?? id }
        return catalog.accurate.first { $0.id == id }?.name ?? id
    }

    private struct ModelReadyFlags {
        var fastReady = false
        var diarizerReady = false
        var accurateReady = false
    }

    private func readModelDownloadStatus(fast: String, accurate: String, host: String) -> ModelReadyFlags {
        let result = runModelsPy(["status", "--json", "--fast", fast, "--accurate", accurate,
                                  "--diarizer", currentDiarizer(), "--host", host])
        guard result.ok, let obj = result.json else { return ModelReadyFlags() }
        return ModelReadyFlags(
            fastReady: obj["fast_ready"] as? Bool ?? false,
            diarizerReady: obj["diarizer_ready"] as? Bool ?? false,
            accurateReady: obj["accurate_ready"] as? Bool ?? false)
    }

    /// Runs install-accurate.sh from this app, its output into the log; after the one running, if any.
    /// False if the script is missing, already waiting, or this is a test copy (LAUNCH_AGENTS_DIR set).
    private func runInstaller(_ url: URL, done: @escaping (Bool) -> Void) -> Bool {
        guard env["LAUNCH_AGENTS_DIR"] == nil, FileManager.default.isExecutableFile(atPath: url.path) else { return false }
        if installer?.arguments?.first == url.path || queuedInstalls.contains(where: { $0.0 == url }) { return false }
        if installer != nil {
            queuedInstalls.append((url, done))
            return true
        }
        return startInstaller(url, done: done)
    }

    private func startInstaller(_ url: URL, done: @escaping (Bool) -> Void) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [url.path]
        p.currentDirectoryURL = lecternSupportDir
        var e = env
        e["PATH"] = pipelinePATH()
        e["LECTERN_SUPPORT"] = lecternSupportDir.path
        p.environment = e
        if !FileManager.default.fileExists(atPath: logURL.path) { FileManager.default.createFile(atPath: logURL.path, contents: nil) }
        if let log = try? FileHandle(forWritingTo: logURL) {
            log.seekToEndOfFile()
            p.standardOutput = log
            p.standardError = log
        }
        p.terminationHandler = { proc in
            let ok = proc.terminationStatus == 0
            DispatchQueue.main.async {
                self.installer = nil
                done(ok)
                while !self.queuedInstalls.isEmpty {
                    let (next, then) = self.queuedInstalls.removeFirst()
                    if self.startInstaller(next, done: then) { break }
                    then(false)
                }
            }
        }
        do { try p.run() } catch { return false }
        installer = p
        return true
    }

    private func finishSetup(_ chosen: Setup) -> [String] {
        var s = normalizedSetup(chosen)
        s.completed = true
        var notes = refreshPipelineAgents()
        notes += applySetup(s, attemptWake: s.overnight == "wake")
        setupDownloads = nil
        notes += ensureAccurateTools(s)
        downloadChosenModels(includeAccurate: true)
        UserDefaults.standard.set(s.schedule == "calendar", forKey: "reminderOn")
        NSApp.setActivationPolicy(.regular)
        return notes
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

    private func startReminders(test: Bool) {
        if test {
            showBanner(ClassSlot(start: Date(), course: "MATH101", kind: "lecture", room: "Hall 1130", className: "Calculus"), test: true)
        }
        // the last schedule, so reminders work before (or without) the first fetch
        if let d = try? Data(contentsOf: slotsFile), let s = try? JSONDecoder().decode([ClassSlot].self, from: d) {
            slots = s
            writeClassList(s)
        }
        pastSlots = decodeSlots(pastSlotsFile)
        rememberPastSlots()
        fetchSchedule()
        reminderTimers = [
            Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in self.fetchSchedule() },
            Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in self.checkReminder() },
        ]
    }

    private func loadUpload() -> StoredUpload? {
        guard let data = try? Data(contentsOf: uploadFile) else { return nil }
        return try? JSONDecoder().decode(StoredUpload.self, from: data)
    }

    private func applySchedule(_ s: [ClassSlot], source: String, past: [ClassSlot]? = nil) {
        rememberPastSlots(extra: past)
        slots = s
        if let data = try? JSONEncoder().encode(s) { try? data.write(to: slotsFile, options: .atomic) }
        writeClassList(s)
        rememberPastSlots(extra: past, replace: past != nil)
        let events = s.filter(\.isEvent).count
        appendLog("record-reminder: \(s.count - events) classes\(events == 0 ? "" : ", \(events) events") in the next 14 days, from \(source)")
        statusWindowCache?.noteChange()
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
            let text = words.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            liveRead = (cache, modified, (obj["committed"] as? NSNumber)?.doubleValue ?? 0, (words.count == 60 ? "… " : "") + text)
        }
        return (liveRead.committed, liveRead.words)
    }

    /// What the week, Today and Missed need, taken now on the main thread. The closure reads the library and can run anywhere.
    private func classScan(now: Date = Date()) -> () -> ClassScan {
        let timetable = timetableSlots()
        if timetable.isEmpty { return { ClassScan() } }
        let first = UserDefaults.standard.object(forKey: "missedSince") == nil ? now
            : Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "missedSince"))
        let active: ActiveLecture? = isRecording && !notThisClass   // "New recording" made during a class is not a recording of it
            ? ActiveLecture(slot: recordingSlot, name: name, startedAt: startedAt ?? now) : nil
        return { scanClasses(timetable: timetable, recordings: libraryRecordings(), now: now, since: first, active: active) }
    }

    /// One name per class on the schedule, the name a recording is filed under.
    private func writeClassList(_ slots: [ClassSlot]) {
        let names = Array(Set(slots.filter { !$0.isEvent }.map(\.className).filter { !$0.isEmpty })).sorted()
        if let data = try? JSONEncoder().encode(names) { try? data.write(to: classListFile, options: .atomic) }
    }

    /// Clear schedule: no class times at all (no reminders) until an upload, a paste or Use calendar.
    private var scheduleCleared: Bool {
        get { UserDefaults.standard.bool(forKey: "scheduleCleared") }
        set { UserDefaults.standard.set(newValue, forKey: "scheduleCleared") }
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
        pastSlots = []
        scheduleReview?.window.close()
        applySchedule([], source: "nothing: the schedule was cleared", past: [])
    }

    private func fetchSchedule() {
        if let up = loadUpload() {
            let start = up.startDate.flatMap(scheduleDay)
            let end = up.endDate.flatMap(scheduleDay)
            let now = Date()
            let s = uploadedScheduleSlots(up.text, from: now, nicknames: vocabNicknames(), classes: vocabClasses(), until: end, since: start)
            let past = uploadedPastSlots(up.text, now: now, nicknames: vocabNicknames(), classes: vocabClasses(), until: end, since: start)
            uploadedName = up.fileName
            uploadedStart = start
            uploadedEnd = end
            applySchedule(s, source: "uploaded \(up.fileName)", past: past)
            return
        }
        uploadedName = nil
        uploadedStart = nil
        uploadedEnd = nil
        if scheduleCleared { return }
        let today = Date()
        let haveSchedule = !slots.isEmpty
        Task {
            var s: [ClassSlot]?
            var past: [ClassSlot]?
            let google = googleCalendarConnected(workDir: self.workDir)
            var source = google ? "Google Calendar" : "the Calendar app"
            do {
                // The same calendar read as the forward cache, widened to this month and the previous one.
                let lookback = missedLookbackDayCount(today)
                let events = google ? try await googleCalendarOccurrences(from: today, days: 14, workDir: self.workDir, lookbackDays: lookback)
                                    : try await eventKitEvents(from: today, days: 14, lookbackDays: lookback)
                // Nickname matching stays on the primary Google calendar, as before. A chosen repeating
                // event can live on any calendar.
                let named = google ? try await googleCalendarEvents(from: today, days: 14, workDir: self.workDir, lookbackDays: lookback) : events
                let matched = calendarSlots(named, nicknames: vocabNicknames())
                let chosen = assignedLectureSlots(events, picks: loadLecturePicks(self.workDir),
                                                  classes: vocabClasses(), source: google ? "google" : "calendar")
                let merged = mergeSchedule(matched, extra: chosen)
                s = forwardSlots(from: merged, now: today)
                past = endedLookbackSlots(from: merged, now: today)
            } catch {
                appendLog("record-reminder: could not read \(source) (\(error.localizedDescription))")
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
                return
            }
            DispatchQueue.main.async { self.applySchedule(s, source: source, past: past) }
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
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importSchedule(from: url)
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
        do {
            try fm.copyItem(at: url, to: dest)
            if let slot { writeSlot(slot, beside: dest) }
            status = "Saved \(dest.lastPathComponent) into the Inbox"
            appendLog("inbox: dropped \(url.lastPathComponent)")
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

    /// A parsed upload is kept and the lecture schedule opens. Start and end of classes are set there.
    private func finishImport(text: String, boxes: [OcrBox], name: String, image: CGImage? = nil) {
        let nicks = vocabNicknames()
        let classes = vocabClasses()
        let parsed = uploadedScheduleSlots(text, from: Date(), nicknames: nicks, classes: classes, boxes: boxes, image: image)
        if parsed.isEmpty {
            appendLog("record-reminder: upload \(name) had no classes. text: \(text.prefix(400))")
            tell("No classes in \(name)", "Lectern looks for a course it knows — a code like MATH101, or a name from that class's @match: list — together with a start time. Labs, practicals, studios and tutorials you didn't ask to record are left out.")
            return
        }
        let kept = storedScheduleText(text, boxes: boxes, from: Date(), nicknames: nicks, classes: classes, image: image)
        let previous = loadUpload()
        let firstDay = previous?.startDate.flatMap(scheduleDay)
        let lastDay = previous?.endDate.flatMap(scheduleDay)
        let slots = uploadedScheduleSlots(kept, from: Date(), nicknames: nicks, classes: classes, until: lastDay, since: firstDay)
        if slots.isEmpty {
            tell("No classes in that term", "The start or end of classes leaves no class on this schedule. Import again and widen those dates, or leave them unset.")
            return
        }
        let stored = StoredUpload(fileName: name, text: kept, startDate: firstDay.map(scheduleDayString), endDate: lastDay.map(scheduleDayString))
        if let data = try? JSONEncoder().encode(stored) {
            try? data.write(to: uploadFile, options: .atomic)
        }
        UserDefaults.standard.set(true, forKey: "reminderOn")
        scheduleCleared = false
        uploadedName = name
        uploadedStart = firstDay
        uploadedEnd = lastDay
        let past = uploadedPastSlots(kept, now: Date(), nicknames: nicks, classes: classes, until: lastDay, since: firstDay)
        applySchedule(slots, source: "uploaded \(name)", past: past)
        showLectureSchedule()
    }

    /// Reopen the imported lecture schedule: the week, corrections, and the start and end of classes.
    private func showLectureSchedule() {
        guard let up = loadUpload() else { return }
        let review = scheduleReview ?? ScheduleReviewWindow()
        scheduleReview = review
        review.onSave = { [unowned self] slots, text in self.saveCorrection(slots, text: text) }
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
        let slots = parseUploadedSchedule(up.text, from: Date(), nicknames: vocabNicknames(), classes: vocabClasses(), until: end, since: start)
        if slots.isEmpty {
            tell("No classes in that term", "The start or end of classes leaves no class on this schedule. Widen those dates, or leave them unset.")
            scheduleReview?.present(slots: self.slots, source: up.fileName, since: uploadedStart, until: uploadedEnd)
            return
        }
        up.startDate = start.map(scheduleDayString)
        up.endDate = end.map(scheduleDayString)
        if let data = try? JSONEncoder().encode(up) { try? data.write(to: uploadFile, options: .atomic) }
        uploadedStart = start
        uploadedEnd = end
        let past = uploadedPastSlots(up.text, now: Date(), nicknames: vocabNicknames(), classes: vocabClasses(), until: end, since: start)
        applySchedule(slots, source: "uploaded \(up.fileName)", past: past)
        scheduleReview?.show(slots: slots, since: start, until: end)
    }

    /// A correction on the lecture schedule replaces the stored weekly lines, so the next read keeps it.
    private func saveCorrection(_ slots: [ClassSlot], text: String) {
        guard var up = loadUpload() else { return }
        up.text = text
        if let data = try? JSONEncoder().encode(up) { try? data.write(to: uploadFile, options: .atomic) }
        let events = parseUploadedSchedule(up.text, from: Date(), nicknames: vocabNicknames(), classes: vocabClasses(), until: uploadedEnd, since: uploadedStart).filter(\.isEvent)
        let past = uploadedPastSlots(up.text, now: Date(), nicknames: vocabNicknames(), classes: vocabClasses(), until: uploadedEnd, since: uploadedStart)
        applySchedule((slots.filter { !$0.isEvent } + events).sorted { $0.start < $1.start }, source: "corrected \(up.fileName)", past: past)
    }

    private func useCalendar() {
        try? FileManager.default.removeItem(at: uploadFile)
        uploadedName = nil
        uploadedStart = nil
        uploadedEnd = nil
        scheduleCleared = false
        scheduleReview?.window.close()
        fetchSchedule()
    }

    private func showGoogleCalendar() {
        let window = googleLectures ?? GoogleLecturesWindow(workDir: workDir, classes: classNames())
        window.onChange = { [weak self] in self?.fetchSchedule() }
        googleLectures = window
        window.present()
    }

    /// The class in its reminder window (10 to 17 min after its calendar start) not asked about yet.
    private func dueSlot(at now: Date) -> ClassSlot? {
        slots.first { now >= $0.start.addingTimeInterval(reminderFrom)
            && now <= $0.start.addingTimeInterval(reminderUntil) && asked[$0.key] == nil }
    }

    /// Someone is at the Mac: input in the last 2 minutes, the lid open, the screen unlocked.
    private func macInUse() -> Bool {
        if let o = inUseOverride { return o }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        return idle < idleLimit && !lidClosed() && !locked
    }

    private func checkReminder(now: Date = Date()) {
        guard UserDefaults.standard.bool(forKey: "reminderOn"), !isRecording,
              let s = dueSlot(at: now), macInUse() else { return }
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
        closeBanner()
        guard let screen = NSScreen.main else { return }
        let title = label(s.isEvent ? "Record \(s.className)?" : "Record the \(s.course) \(s.kind)?", weight: .semibold)
        let saved = s.isEvent ? "saved in “\(s.className)”" : "saved as “\(s.className)”"
        let body = label("Started \(stamp(s.start, "HH:mm"))\(s.room.isEmpty ? "" : " in \(s.room)") · \(saved)",
                         size: 12, color: .secondaryLabelColor)
        let buttons = hstack([spacer(), glassButton("Not now", target: self, action: #selector(closeBanner)),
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
        bannerSlot = test ? nil : s
        let until = test ? Date().addingTimeInterval(20) : s.start.addingTimeInterval(reminderUntil)
        Timer.scheduledTimer(withTimeInterval: max(5, until.timeIntervalSinceNow), repeats: false) { [weak p] _ in
            if p != nil && self.banner === p { self.closeBanner() }
        }
    }

    @objc private func bannerRecord() {
        let s = bannerSlot
        closeBanner()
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
    }

    /// Watch the fast pass so a draft popup can say when the transcript is ready.
    private func startDraftWatch() {
        draftWatch?.invalidate()
        checkDraftJob()
        draftWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkDraftJob()
        }
    }

    private func checkDraftJob() {
        let job = readCurrentJobs().first { $0.kind == "draft" }
        let ready = readReadyDraft()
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
            if status.hasPrefix("Saved “\(ready.name)”") { status = "" }   // it says that this is still to come
            // With another recording already being drafted, the news stays up for a minute first.
            draftReadyUntil = Date().addingTimeInterval(60)
            if let failed = ready.failed {
                showDraftPopup(title: "Draft failed", body: "\(jobDisplayName(ready.name)): \(failed)", openTitle: nil)
            } else {
                showDraftPopup(title: "Draft transcript ready", body: ready.title, openTitle: "Open")
            }
            statusWindowCache?.noteChange()
            appendLog("draft-ready: \(ready.failed == nil ? ready.title : "failed \(ready.name)")")
            return
        }
        if let job {
            sawDraftJob = true
            let showingNews = draftPopupTitle == "Draft transcript ready" || draftPopupTitle == "Draft failed"
            if showingNews, Date() < draftReadyUntil { return }
            if draftJobName != job.name {
                draftJobName = job.name
                dismissedDraftRun = ""
            }
            if dismissedDraftRun != job.name {
                let stage = jobStageTitle(job.stage)
                let title = stage.isEmpty ? "Drafting transcript" : stage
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
            if draftPopupOpen == nil, !draftPopupTitle.isEmpty, draftPopupTitle != "Draft transcript ready",
               draftPopupTitle != "Draft failed" {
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
            if draftPopupOpen != nil || draftPopupTitle == "Draft failed" || draftPopupTitle == "Draft transcript ready" {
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
        if RecordSource.microphone.stopsWhenLidCloses != true {
            problems.append("microphone recordings must still stop when the lid closes")
        }
        if RecordSource.systemAudio.stopsWhenLidCloses != false {
            problems.append("system audio must keep recording when the lid closes")
        }
        let listed = SystemAudioApps.listed([
            ("com.apple.Safari", "Safari"),
            ("com.apple.Safari", "Safari"),
            ("com.google.Chrome", "Google Chrome"),
            (Bundle.main.bundleIdentifier ?? "com.example.meeting-recorder", "Lectern"),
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
            item("More settings…", #selector(showMoreSettings), target: self),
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
        ])
        let window = [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                      item("Zoom", #selector(NSWindow.performZoom(_:))),
                      .separator(),
                      item("Lectern", #selector(showStatus), "0", target: self),
                      .separator(),
                      item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))]
        menu("Window", window)
        NSApp.windowsMenu = bar.items.last?.submenu
        menu("Help", [item("Lectern Guide", #selector(openGuide), target: self)])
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
        if let url = URL(string: "https://julian-schwabecher.github.io/lectern/guide/") {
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
        case #selector(runAccurate): return !accuratePassRunning()
        case #selector(findInTranscript(_:)), #selector(biggerText), #selector(smallerText), #selector(defaultText):
            return reader != nil
        case #selector(copyLecture):   // it copies the text that is showing
            menuItem.title = reader?.showingNotes == true ? "Copy Notes" : "Copy Transcript"
            return reader != nil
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
                m.addItem(withTitle: "■  Stop & save “\(name)”  (\(mode)\(elapsed()))", action: #selector(stop), keyEquivalent: "s")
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
                problem.toolTip = message
            case MenuBarPref.openID:
                m.addItem(withTitle: "Open Lectern", action: #selector(showStatus), keyEquivalent: "")
            case MenuBarPref.quitID:
                m.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
            default: break
            }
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
            let text = (silentSeconds >= 10 ? " ⚠ no audio " : prefix) + elapsed()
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
        audio.deletingPathExtension().appendingPathExtension("slot.json")
    }

    private func writeSlot(beside audio: URL) {
        guard let slot = recordingSlot else {
            if notThisClass { try? Data(#"{"kind": "none"}"#.utf8).write(to: slotURL(for: audio), options: .atomic) }
            else { try? FileManager.default.removeItem(at: slotURL(for: audio)) }
            return
        }
        writeSlot(slot, beside: audio)
    }

    private func writeSlot(_ slot: ClassSlot, beside audio: URL) {
        let url = slotURL(for: audio)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = .current
        let payload: [String: Any] = [
            "class": slot.className,
            "course": slot.course,
            "kind": slot.kind,
            "room": slot.room,
            "scheduled_start": iso.string(from: slot.start),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: url, options: .atomic)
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

    private func start() {
        if fileMicSource() != nil { beginRecording(); return }
        if refusedInTest() { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: beginRecording()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { ok ? self.beginRecording() : self.micDenied() }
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
        guard !isRecording else { return }   // Record pressed twice while macOS asked about the microphone
        // PCM CAF stays readable while the lecture is still being written. Stop converts it to the Inbox m4a.
        // Settings → Audio picks the input. Automatic uses this Mac's mic, or a desk mic, while AirPods are connected.
        // `--file-mic` / LECTERN_FILE_MIC plays a saved file through this same path.
        let url = workDir.appendingPathComponent("meeting-\(UUID().uuidString).caf")
        if let source = fileMicSource() {
            do {
                let made = try FileMicRecorder(url: url, source: source)
                made.realtime = !CommandLine.arguments.contains("--fast") && env["LECTERN_FILE_MIC_FAST"] != "1"
                made.silenceAfterFile = !CommandLine.arguments.contains("--uitest-flow")
                made.onStopped = { [weak self] error in
                    guard let self, self.recorder === made else { return }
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
                recorder = made; recordSource = .microphone; tempURL = url; startedAt = Date(); status = ""; silentSeconds = 0
                captureMode = "mic"
                captureInputName = made.deviceName
                captureInputUID = "file-mic"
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
        let devices = MicInput.rankedCaptureDevices()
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
                    self.stop()
                    if let error {
                        self.status = "Microphone stopped: \(error.localizedDescription)"
                    } else {
                        self.status = "Microphone stopped"
                    }
                    self.refresh()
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
        recorder = r; recordSource = .microphone; tempURL = url; startedAt = Date(); status = ""; silentSeconds = 0
        captureMode = "mic"
        captureInputName = r.deviceName
        captureInputUID = startedUID ?? MicInput.selected()?.uid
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
        guard !isRecording else { return }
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
        captureMode = "system_audio"
        captureInputName = nil
        captureInputUID = nil
        captureAutomatic = true
        captureVolume = nil
        silentSpans = []
        silentOpen = nil
        closeBanner()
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
                    self.systemAudioStarting = false
                    self.recordSource = nil
                    self.systemAudioBundleID = ""
                    self.systemAudioAppName = ""
                    self.tempURL = nil
                    self.dropStart()
                    self.timer?.invalidate(); self.timer = nil
                    if let a = self.activity { ProcessInfo.processInfo.endActivity(a); self.activity = nil }
                    try? FileManager.default.removeItem(at: url)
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
    /// LECTERN_TEST_LID=open or closed pins the answer for the test bed.
    private func lidClosed() -> Bool {
        if let t = fakeLidCloseAt { return Date() >= t }
        if let forced = env["LECTERN_TEST_LID"], !forced.isEmpty {
            return forced == "closed"
        }
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let v = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return (v?.takeRetainedValue() as? Bool) ?? false
    }

    private func tick() {
        // Closing the lid ends a microphone recording: the built-in mic is cut off with the
        // lid shut, and the Mac doesn't always sleep (so the sleep hook alone isn't enough).
        // System audio is a separate mode and keeps going.
        if recordSource?.stopsWhenLidCloses == true, recorder != nil, lidClosed() {
            stop()
            status += " (stopped because the lid was closed)"
            return
        }
        // Said again every second, over whatever else was said meanwhile: the rest of the lecture is being lost.
        var lost = recorder?.writeError.map { "Could not write the microphone: \($0)" }
        if let s = systemRecorder, !systemAudioStarting { lost = s.writeError.map { "Could not write system audio: \($0)" } }
        if lost == nil, status.hasPrefix("Could not write") { status = "Recording again. Some of the sound is missing." }
        if let r = recorder {
            let silent = r.averagePower < -100
            silentSeconds = silent ? silentSeconds + 1 : 0
            noteSilence(silent)
            if silentSeconds == 10 {
                status = "No audio is reaching the mic: is the lid closed or the input muted?"
            } else if silentSeconds == 0, status.hasPrefix("No audio") {
                status = ""
            }
        } else if let s = systemRecorder, !systemAudioStarting {
            let silent = s.averagePower < -100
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
    private var message: String { MicMode.shown(status, isolated: recorder != nil && MicMode.current == .voiceIsolation) }

    /// Sidecar beside the audio: `lecture.m4a` → `lecture.marks.json`.
    private func marksURL(for audio: URL) -> URL {
        audio.deletingPathExtension().appendingPathExtension("marks.json")
    }

    /// Sidecar beside the audio: `lecture.m4a` → `lecture.capture.json`.
    private func captureURL(for audio: URL) -> URL {
        audio.deletingPathExtension().appendingPathExtension("capture.json")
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
    private func writeCapture(beside audio: URL) {
        var input: Any = NSNull()
        if captureMode == "mic", let name = captureInputName {
            input = [
                "name": name,
                "uid": captureInputUID ?? "",
                "automatic": captureAutomatic,
            ] as [String: Any]
        }
        let payload: [String: Any] = [
            "mode": captureMode,
            "input": input,
            "bitrate": AudioPref.bitRate,
            "volume": captureVolume ?? NSNull(),
            "silent_spans": silentSpans.map { ["start": $0.start, "end": $0.end] },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: captureURL(for: audio), options: .atomic)
    }

    /// Write the marks made so far next to `audio`. Empty when nothing was marked.
    private func writeMarks(beside audio: URL) {
        let url = marksURL(for: audio)
        if marks.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let payload: [String: Any] = ["marks": marks.map { ["t": $0.t, "label": $0.label] }]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// PDF or PowerPoint attached while this recording is running, copied beside the temp audio.
    private func addSlidesWhileRecording() {
        guard isRecording, let tmp = tempURL else { return }
        let urls = chooseSlideDecks()
        guard !urls.isEmpty else { return }
        if let error = attachSlideDecks(urls, beside: tmp) {
            tell("Couldn't add slides", error)
            return
        }
        if urls.contains(where: { $0.pathExtension.lowercased() == "pdf" }) && !pdftotextInstalled() {
            tell("Slides added", "PDF pages need pdftotext (brew install poppler) before Lectern can read them. PowerPoint decks work without it.")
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
        if env["LIVE_DRAFT"] == "0" { return }
        guard runtimeReady() else { return }
        let py = runtimePython()
        let cache = workDir.appendingPathComponent(audio.deletingPathExtension().lastPathComponent + ".draft.json")
        let stopFile = workDir.appendingPathComponent(audio.deletingPathExtension().lastPathComponent + ".stop")
        try? FileManager.default.removeItem(at: cache)
        try? FileManager.default.removeItem(at: stopFile)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: py)
        let started = ISO8601DateFormatter().string(from: startedAt ?? Date())
        p.arguments = [script.path, "--live", audio.path, "--cache", cache.path, "--stop-file", stopFile.path,
                       "--publish", meetingsDir.appendingPathComponent("live-draft.json").path,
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

    private func finishLiveDraft(beside dest: URL, of recording: URL) {
        let cache = liveCache
        let stop = liveStopFile
        let worker = liveWorker
        liveWorker = nil
        liveCache = nil
        liveStopFile = nil
        liveAudio = nil
        guard let cache, worker != nil else {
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
            let destCache = draftSidecar(for: dest)
            if FileManager.default.fileExists(atPath: cache.path) {
                try? FileManager.default.removeItem(at: destCache)
                try? FileManager.default.moveItem(at: cache, to: destCache)
            }
            try? FileManager.default.removeItem(at: draftPendingSidecar(for: dest))
            if let stop { try? FileManager.default.removeItem(at: stop) }
            self.removeLiveSidecars(of: recording)
            kickDraftAgent()
        }
    }

    @objc func stop() {
        guard isRecording, let tmp = tempURL else { return }
        systemStartID = UUID()
        closeSilentSpan()
        if let r = recorder {
            r.onStopped = nil
            r.stop()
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
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm"
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        var dest = saveDir.appendingPathComponent("\(f.string(from: startedAt ?? Date())) \(safe).m4a")
        do {
            try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
            var n = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                dest = saveDir.appendingPathComponent("\(f.string(from: startedAt ?? Date())) \(safe) (\(n)).m4a"); n += 1
            }
            if tmp.pathExtension.lowercased() == "caf" {
                let m4a = tmp.deletingPathExtension().appendingPathExtension("m4a")
                do {
                    try cafToM4a(tmp, m4a)
                    try FileManager.default.moveItem(at: m4a, to: dest)
                    try? FileManager.default.removeItem(at: tmp)
                } catch {
                    try? FileManager.default.removeItem(at: m4a)   // what a full disk left of it
                    dest = dest.deletingPathExtension().appendingPathExtension("caf")
                    try FileManager.default.moveItem(at: tmp, to: dest)
                }
            } else {
                // When that is the live copy, tmp stays as an unsaved recording: its last minutes can still be rebuilt.
                let sound = readableRecording(tmp)
                if sound != tmp { dest = dest.deletingPathExtension().appendingPathExtension("caf") }
                try FileManager.default.moveItem(at: sound, to: dest)
            }
            if FileManager.default.fileExists(atPath: liveCopy(of: tmp).path) {
                FileManager.default.createFile(atPath: savedMark(for: tmp).path, contents: Data())
            }
            writeMarks(beside: dest)
            writeSlot(beside: dest)
            writeCapture(beside: dest)
            moveSlideDecks(from: tmp, to: dest)
            try? FileManager.default.removeItem(at: marksURL(for: tmp))
            try? FileManager.default.removeItem(at: slotURL(for: tmp))
            try? FileManager.default.removeItem(at: captureURL(for: tmp))
            try? FileManager.default.removeItem(at: slidesSidecar(for: tmp))
            try? FileManager.default.removeItem(at: slidesFolder(for: tmp))
            marks = []
            silentSpans = []
            silentOpen = nil
            statusWindowCache?.recordingSaved(recordingSlot ?? recordingEventSlot())
            recordingSlot = nil
            tempURL = nil
            finishLiveDraft(beside: dest, of: tmp)
            status = "Saved “\(dest.lastPathComponent)”; transcribing in the background"
        } catch {
            status = "Could not save: \(error.localizedDescription)"
        }
        recordingEvent = nil
        refresh()
        statusWindowCache?.noteChange()
        LecternUpdates.shared.recordingFinished()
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
        let s = message
        guard !s.isEmpty else { return false }
        if s.contains("stopped because") { return true }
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
            "Microphone stopped", "Could not", "No app is open", "Pick an app to record",
            "No audio is reaching", "No audio is playing", "Voice Isolation is on", "FAILED", "failed",
            "did not install", "Python is missing", "transcriber is missing",
            "no app available", "System audio stopped",
        ]
        return needles.contains { s.localizedCaseInsensitiveContains($0) }
    }

    /// Short status-menu title. The full sentence stays in the window.
    private func problemMenuTitle() -> String {
        let s = message
        if s.contains("unsaved recording") { return "Unsaved recordings…" }
        if s.hasPrefix("Microphone access denied") { return "Microphone access needed" }
        if s.hasPrefix("System audio needs permission") { return "System audio access needed" }
        if s == "No microphone found" { return "No microphone found" }
        if s.hasPrefix("Microphone stopped") { return "Microphone stopped" }
        if s == MicMode.warning { return "Voice Isolation is on" }
        if s.hasPrefix("Could not start recording") { return "Could not start recording" }
        if s.hasPrefix("Could not list apps") { return "Could not list apps" }
        if s.hasPrefix("No app is open") { return "No app to record" }
        if s == "Pick an app to record" { return "Pick an app to record" }
        if s.hasPrefix("System audio stopped") { return "System audio stopped" }
        if s.hasPrefix("Could not record system audio") { return "Could not record system audio" }
        if s.hasPrefix("No audio is reaching the mic") { return "No audio reaching the mic" }
        if s.hasPrefix("No audio is playing") { return "No audio playing" }
        if s.hasPrefix("Could not write") { return "Could not write recording" }
        if s.hasPrefix("Could not save") { return "Could not save recording" }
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
        accurateWatch = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let held = nightlyLockHeld()
            if held { self.accurateLockSeen = true }
            if self.accurateLockSeen && !held {
                timer.invalidate(); self.accurateWatch = nil
                let output = self.readLog(from: logStart)
                self.finishAccuratePass(output: output, exitCode: 0)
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

    @objc private func runAccurate() {
        if accuratePassRunning() {
            status = "Accurate pass already running"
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
        e["FLUIDAUDIO_BIN"] = e["FLUIDAUDIO_BIN"] ?? fluidBinary()
        e["MEETINGS_DIR"] = e["MEETINGS_DIR"] ?? meetingsDir.path
        p.environment = e
        accurateOutput = ""
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self?.appendAccurateLog(data)
            if let text = String(data: data, encoding: .utf8) {
                DispatchQueue.main.async { self?.noteAccurateOutput(text) }
            }
        }
        p.terminationHandler = { proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            let rest = pipe.fileHandleForReading.readDataToEndOfFile()
            self.appendAccurateLog(rest)
            let extra = String(data: rest, encoding: .utf8) ?? ""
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
        if isRecording { stop() }
        NSApp.terminate(nil)
    }

    /// Opens the window, records Calculus, stops, and walks Lectures and Schedule. Frames land in `folder`.
    private func recordDemo(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let window = statusWindow()
        NSApp.appearance = NSAppearance(named: .aqua)
        window.window.appearance = NSAppearance(named: .aqua)
        window.show(.today)
        window.window.setContentSize(NSSize(width: 1080, height: 720))
        window.window.center()
        window.demoScrollTop()

        let fps = 12.0
        var frame = 0
        var elapsed = 0.0
        var startedMic = false

        func snap() {
            window.window.displayIfNeeded()
            guard let image = snapshotDemoFrame(window: window.window, statusButton: item.button, sidebar: window.demoSidebar()) else { return }
            let url = folder.appendingPathComponent(String(format: "frame-%04d.png", frame))
            try? image.write(to: url)
            frame += 1
        }

        func beginTake() {
            Timer.scheduledTimer(withTimeInterval: 1.0 / fps, repeats: true) { timer in
                elapsed += 1.0 / fps
                // 0.0–1.4 today, 1.4 pick Calculus, 2.2 record, 6.4 stop, 7.4 lectures, 10.0 schedule, 12.4 today
                if elapsed >= 1.4 && elapsed < 1.4 + 1.0 / fps { window.demoChooseClass("Calculus") }
                if elapsed >= 2.2 && !startedMic {
                    startedMic = true
                    window.demoRecord()
                }
                if elapsed >= 6.4 && self.isRecording { window.demoStop() }
                if elapsed >= 7.4 && elapsed < 7.4 + 1.0 / fps { window.show(.lectures); window.demoScrollTop() }
                if elapsed >= 10.0 && elapsed < 10.0 + 1.0 / fps { window.show(.schedule); window.demoScrollTop() }
                if elapsed >= 12.4 && elapsed < 12.4 + 1.0 / fps { window.show(.today); window.demoScrollTop() }
                snap()
                if elapsed >= 14.2 {
                    timer.invalidate()
                    if self.isRecording { self.stop() }
                    NSApp.terminate(nil)
                }
            }
        }

        // Give the first pipeline read a moment, and the mic prompt if this build has not been allowed yet.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { _ in
                    DispatchQueue.main.async { beginTake() }
                }
            default:
                beginTake()
            }
        }
    }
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
    for note in applySetup(s, attemptWake: false) { print(note) }
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
/// What a script in uitest.swift needs of the parts that only this file can reach.
extension App {
    /// What the 30 s timer does, with somebody at the Mac: the banner that asks to record, if one is up.
    func uitestReminder() -> NSView? {
        inUseOverride = true
        checkReminder()
        return banner?.contentView
    }

    /// The menu bar item's menu, as a click on it would show it now.
    func uitestMenu() -> NSMenu? {
        if let menu = item.menu { fillStatusMenu(menu, recording: isRecording) }
        return item.menu
    }
}

stayingOutOfTheWay = uitestStayOutOfTheWay()         // only in a test run
app.setActivationPolicy(.regular)   // Dock app; the mic stays in the menu bar
app.run()

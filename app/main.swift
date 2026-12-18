// Lectern (built as MeetingRecorder.app): a menu bar Record/Stop button that saves into iCloud Drive/Meetings/Inbox,
// where transcribe_meetings.py picks the file up. Build with app/build.sh.
import Cocoa
import AVFoundation
import IOKit
import EventKit

let home = FileManager.default.homeDirectoryForCurrentUser
let env = ProcessInfo.processInfo.environment
let meetingsDir = URL(fileURLWithPath: env["MEETINGS_DIR"]
    ?? home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Meetings").path)
let inbox = meetingsDir.appendingPathComponent("Inbox")
let transcripts = meetingsDir.appendingPathComponent("Transcripts")
let vocabDir = meetingsDir.appendingPathComponent("Vocab")
let logURL = home.appendingPathComponent("Library/Logs/meeting-transcriber.log")
let script = URL(fileURLWithPath: env["TRANSCRIBER"]
    ?? home.appendingPathComponent("claude/meeting-transcriber/transcribe_meetings.py").path)

// MARK: record reminder
// A nudge to record a class that has just started. The schedule comes from your calendar, read at launch and every
// 6 h, 14 days ahead, and cached: the macOS Calendar app's calendars (EventKit: iCloud, Google, Exchange, whatever
// is added there), or, when GOOGLE_CALENDAR_MCP_DIR (default ~/.config/google-calendar-mcp) holds a Google Calendar
// MCP sign-in, Google Calendar's API directly. An event counts when its title is one of a class's `@match:` names
// ("Calc", "MATH101": a lecture), optionally followed by "Lecture"/"Lec", or by "Tut"/"Tutorial" (a tutorial, only for
// classes whose vocab file says `@remind: lectures, tutorials`); "Calc Lab", "Calc Office hours" and the like don't.
// If the calendar can't be read, the last schedule stays; with none yet and CANVAS_MCP_URL set, a course hub's MCP
// `class_schedule` tool is the fallback. Mac: from 10 (a setting) to 17 min after the class's start, if the Mac is in use
// (input in the last 2 min, lid open, screen unlocked) and nothing is recording, a banner asks to record it; Record
// records under the class's vocab name. The banner is the app's own: macOS refuses system notifications to an ad-hoc
// signed app. iPad: the same windows, minute by minute, go to iCloud Drive/Meetings/record-reminder.json for a Shortcuts
// automation (README "Record reminder").
let canvasURL: URL? = env["CANVAS_MCP_URL"].flatMap { $0.isEmpty ? nil : URL(string: $0) }
// Settings, from the status window. The reminder window is in seconds after the class's calendar start.
UserDefaults.standard.register(defaults: ["reminderOn": true, "reminderMinutes": 10])
var reminderFrom: TimeInterval { TimeInterval(UserDefaults.standard.integer(forKey: "reminderMinutes") * 60) }
var reminderUntil: TimeInterval { reminderFrom + 420 }
let idleLimit: TimeInterval = 120

struct ClassSlot: Codable, Equatable {
    let start: Date
    let course: String      // MATH101
    let kind: String        // lecture | tutorial
    let room: String
    let className: String   // the vocab class the recording is named after: Calculus
    var key: String { "\(course) \(kind) \(stamp(start, "yyyy-MM-dd HH:mm"))" }
    /// What the reminder asks about, dated so the iPad can remember it already asked: "MATH101 lecture, Hall 1130 (Thu Oct 22 14:00)".
    var label: String { "\(course) \(kind)\(room.isEmpty ? "" : ", \(room)") (\(stamp(start, "EEE MMM d HH:mm")))" }
}

func stamp(_ d: Date, _ format: String) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = format
    return f.string(from: d)
}

/// A course code: letters then digits ("MATH101", "MATH 101", "CS110A").
func isCourseCode(_ t: String) -> Bool {
    t.range(of: #"^[A-Z]{2,5} ?\d{2,4}[A-Z]?\d?$"#, options: .regularExpression) != nil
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

/// Course code → the vocab class whose `@match:` names it (MATH101 → Calculus).
func vocabClasses(_ dir: URL = vocabDir) -> [String: String] {
    var out: [String: String] = [:]
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".txt") && !f.hasPrefix("_") {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8),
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
                             className: classes[course] ?? course))
    }
    return out
}

/// The vocab classes' `@match:` words with their class, course code and whether tutorials count:
/// ("Calc", "Calculus", "MATH101", true), longest first.
func vocabNicknames(_ dir: URL = vocabDir) -> [(word: String, className: String, code: String, tutorials: Bool)] {
    var out: [(word: String, className: String, code: String, tutorials: Bool)] = []
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".txt") && !f.hasPrefix("_") {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("@match:") }) else { continue }
        let words = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let code = words.first { isCourseCode($0) } ?? ""
        let tut = remindsTutorials(text)
        for w in words { out.append((w, String(f.dropLast(4)), code, tut)) }
    }
    return out.sorted { $0.word.count > $1.word.count }
}

/// Calendar events (Google's API items, or EventKit's events in the same shape: summary, location, status,
/// start.dateTime) → the classes to remind about. A title that is a nickname alone, or plus "Lecture"/"Lec", is a
/// lecture; the nickname plus "Tut"/"Tutorial" a tutorial (kept only for classes with `@remind: lectures, tutorials`);
/// anything else ("CS Lab", "Calc Office hours"), all-day and cancelled events aren't.
func calendarSlots(_ items: [[String: Any]], nicknames: [(word: String, className: String, code: String, tutorials: Bool)]) -> [ClassSlot] {
    let iso = ISO8601DateFormatter()
    var out: [ClassSlot] = []
    for e in items {
        guard (e["status"] as? String) != "cancelled",
              let title = (e["summary"] as? String)?.trimmingCharacters(in: .whitespaces),
              let startText = (e["start"] as? [String: Any])?["dateTime"] as? String,
              let start = iso.date(from: startText) else { continue }
        guard let n = nicknames.first(where: { title.lowercased() == $0.word.lowercased()
            || title.lowercased().hasPrefix($0.word.lowercased() + " ") }) else { continue }
        let rest = title.dropFirst(n.word.count).trimmingCharacters(in: .whitespaces).lowercased()
        let kind: String
        if rest.isEmpty || rest == "lecture" || rest == "lec" { kind = "lecture" }
        else if rest == "tut" || rest == "tutorial" { kind = "tutorial" }
        else { continue }
        if kind == "tutorial" && !n.tutorials { continue }
        let room = ((e["location"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        out.append(ClassSlot(start: start, course: n.code.isEmpty ? n.className : n.code, kind: kind, room: room, className: n.className))
    }
    return out.sorted { $0.start < $1.start }
}

/// The next `days` of the primary Google Calendar, one item per occurrence, with the Google Calendar MCP's
/// sign-in: its OAuth client (gcp-oauth.keys.json) and refresh token (tokens.json). The access token is refreshed in
/// memory when it has expired; nothing is written back.
let googleCalendarDir = URL(fileURLWithPath: env["GOOGLE_CALENDAR_MCP_DIR"] ?? home.appendingPathComponent(".config/google-calendar-mcp").path)
/// A Google Calendar MCP sign-in is there: read Google directly instead of the Calendar app's calendars.
var useGoogleCalendar: Bool { FileManager.default.fileExists(atPath: googleCalendarDir.appendingPathComponent("tokens.json").path) }

/// The next `days` of every calendar in the macOS Calendar app (EventKit), as Google-style items for calendarSlots.
/// The first call asks for calendar access.
func eventKitEvents(from start: Date, days: Int) async throws -> [[String: Any]] {
    let store = EKEventStore()
    let granted: Bool
    if #available(macOS 14.0, *) { granted = try await store.requestFullAccessToEvents() }
    else { granted = try await store.requestAccess(to: .event) }
    guard granted else {
        throw NSError(domain: "calendar", code: 4, userInfo: [NSLocalizedDescriptionKey:
            "no access to Calendar: allow it in System Settings → Privacy & Security → Calendars"])
    }
    let pred = store.predicateForEvents(withStart: start.addingTimeInterval(-reminderUntil),
                                        end: start.addingTimeInterval(Double(days) * 86_400), calendars: nil)
    let iso = ISO8601DateFormatter()
    return store.events(matching: pred).filter { !$0.isAllDay }.map { e in
        ["summary": e.title ?? "", "location": e.location ?? "", "status": e.status == .canceled ? "cancelled" : "confirmed",
         "start": ["dateTime": iso.string(from: e.startDate)]]
    }
}

func googleCalendarEvents(from start: Date, days: Int) async throws -> [[String: Any]] {
    let dir = googleCalendarDir
    func json(_ name: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent(name))) as? [String: Any] ?? [:]
    }
    let client = (try json("gcp-oauth.keys.json"))["installed"] as? [String: Any] ?? [:]
    let accounts = try json("tokens.json")
    guard let tok = (accounts["normal"] ?? accounts.values.first) as? [String: Any] else {
        throw NSError(domain: "calendar", code: 1, userInfo: [NSLocalizedDescriptionKey: "no sign-in in \(dir.path)/tokens.json"])
    }
    var access = tok["access_token"] as? String ?? ""
    let expiry = (tok["expiry_date"] as? Double ?? 0) / 1000
    if access.isEmpty || expiry < Date().timeIntervalSince1970 + 120 {
        var r = URLRequest(url: URL(string: client["token_uri"] as? String ?? "https://oauth2.googleapis.com/token")!, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "client_id", value: client["client_id"] as? String),
                           URLQueryItem(name: "client_secret", value: client["client_secret"] as? String),
                           URLQueryItem(name: "refresh_token", value: tok["refresh_token"] as? String),
                           URLQueryItem(name: "grant_type", value: "refresh_token")]
        r.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
        let (data, _) = try await URLSession.shared.data(for: r)
        guard let t = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["access_token"] as? String else {
            throw NSError(domain: "calendar", code: 2, userInfo: [NSLocalizedDescriptionKey: "Google refused the refresh (\(String(data: data, encoding: .utf8)?.prefix(120) ?? "")): sign the Google Calendar MCP in again"])
        }
        access = t
    }
    let iso = ISO8601DateFormatter()
    var q = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
    q.queryItems = [URLQueryItem(name: "singleEvents", value: "true"), URLQueryItem(name: "orderBy", value: "startTime"),
                    URLQueryItem(name: "maxResults", value: "250"),
                    URLQueryItem(name: "timeMin", value: iso.string(from: start.addingTimeInterval(-reminderUntil))),
                    URLQueryItem(name: "timeMax", value: iso.string(from: start.addingTimeInterval(Double(days) * 86_400)))]
    var r = URLRequest(url: q.url!, timeoutInterval: 30)
    r.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
    let (data, _) = try await URLSession.shared.data(for: r)
    guard let items = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["items"] as? [[String: Any]] else {
        throw NSError(domain: "calendar", code: 3, userInfo: [NSLocalizedDescriptionKey: "no events in Google's reply (\(String(data: data, encoding: .utf8)?.prefix(120) ?? ""))"])
    }
    return items
}

/// The iPad's lookup table: every minute of each reminder window → the class's label.
func ipadTable(_ slots: [ClassSlot]) -> [String: String] {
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
    }
    var health: [String] = []   // ["All good."] or the problems
    var inbox = 0, drafts = 0, jobs = 0
    var hostDown = false
    var host = ""               // ACCURATE_HOST of the nightly agent; empty = this Mac overnight
    var lastRun: Date?
    var lectures: [Lecture] = []
    var allGood: Bool { health == ["All good."] }
}

/// The GPU host the installed nightly agent hands the accurate pass to, if any.
func accurateHost() -> String {
    let plist = launchAgentsDir.appendingPathComponent("com.\(NSUserName()).meeting-transcriber.nightly.plist")
    let d = NSDictionary(contentsOf: plist) as? [String: Any]
    return (d?["EnvironmentVariables"] as? [String: Any])?["ACCURATE_HOST"] as? String ?? ""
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
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    guard let day = f.date(from: parts[0]) else { return nil }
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

/// The newest transcripts across the class folders.
func recentLectures(_ count: Int) -> [PipelineStatus.Lecture] {
    let fm = FileManager.default
    var found: [(stem: String, file: URL, cls: String)] = []
    for cls in (try? fm.contentsOfDirectory(atPath: transcripts.path)) ?? [] {
        let folder = transcripts.appendingPathComponent(cls)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { continue }
        for f in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where f.hasSuffix(".json") && !f.hasSuffix(".fast.json") {
            found.append((String(f.dropLast(5)), folder.appendingPathComponent(f), cls))
        }
    }
    let newest = found.filter { $0.stem.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil }
        .sorted { $0.stem > $1.stem }.prefix(count)
    return newest.compactMap { item in
        guard let head = lectureHeading(item.stem, cls: item.cls) else { return nil }
        let folder = item.file.deletingLastPathComponent()
        let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: item.file))) as? [String: Any] ?? [:]
        let rating = (d["quality"] as? [String: Any])?["rating"] as? String
        let detail: String
        if d["alternate_of"] != nil { detail = "Second recording" }
        else if let rating { detail = "Audio \(rating)" }
        else { detail = (d["engine"] as? String) == "qwen3-asr" ? "Accurate" : "Fast draft" }
        let notes = folder.appendingPathComponent("\(item.stem).notes.md")
        return .init(when: head.when, title: head.title, detail: detail, rating: rating,
                     transcript: folder.appendingPathComponent("\(item.stem).md"),
                     notes: fm.fileExists(atPath: notes.path) ? notes : nil)
    }
}

func readPipelineStatus() -> PipelineStatus {
    var s = PipelineStatus()
    s.health = watchdogLines()
    let file = cachesDir.appendingPathComponent("meeting-transcriber.status")
    if let text = try? String(contentsOf: file, encoding: .utf8) {
        for line in text.split(separator: "\n") {
            if line.hasPrefix("inbox ") { s.inbox += 1 }
            if line.hasPrefix("draft ") { s.drafts += 1 }
        }
    }
    s.lastRun = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    let jobs = cachesDir.appendingPathComponent("meeting-transcriber-remote")
    for f in (try? FileManager.default.contentsOfDirectory(atPath: jobs.path)) ?? [] {
        if f == "unreachable" { s.hostDown = true }
        guard f.hasSuffix(".json"), let d = try? Data(contentsOf: jobs.appendingPathComponent(f)),
              let job = try? JSONSerialization.jsonObject(with: d) as? [String: Any], job["failed"] == nil else { continue }
        s.jobs += 1
    }
    s.host = accurateHost()
    s.lectures = recentLectures(6)
    return s
}

func ago(_ d: Date, now: Date = Date()) -> String {
    let m = Int(now.timeIntervalSince(d) / 60)
    if m < 1 { return "just now" }
    if m < 60 { return "\(m) min ago" }
    if m < 48 * 60 { return "\(m / 60) h ago" }
    return "\(m / 1440) days ago"
}

final class LinkButton: NSButton { var url: URL? }

final class StatusWindow: NSObject, NSWindowDelegate, @unchecked Sendable {
    let window: NSWindow
    private let root = NSStackView()
    private let dynamic = NSStackView()
    private var timer: Timer?
    private let reminderCheck = NSButton(checkboxWithTitle: "Ask to record on this Mac when a class starts", target: nil, action: nil)
    private let reminderDelay = NSPopUpButton()
    private static let delays = [0, 2, 5, 10, 15]
    /// What only the app knows: the recording in progress, its last message, the next class.
    var live: () -> (recording: String, message: String, next: String) = { ("", "", "") }
    var onDelayChange: () -> Void = {}
    private let width: CGFloat = 520

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 480), styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Lectern"
        window.isReleasedWhenClosed = false
        window.delegate = self
        for s in [root, dynamic] { s.orientation = .vertical; s.alignment = .leading; s.spacing = 8 }
        root.spacing = 18
        root.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        root.translatesAutoresizingMaskIntoConstraints = false
        root.addArrangedSubview(dynamic)
        root.addArrangedSubview(settings())
        let holder = NSView()
        holder.addSubview(root)
        NSLayoutConstraint.activate([root.topAnchor.constraint(equalTo: holder.topAnchor), root.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                                     root.trailingAnchor.constraint(equalTo: holder.trailingAnchor), root.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                                     holder.widthAnchor.constraint(equalToConstant: width)])
        window.contentView = holder
    }

    private func heading(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 11, weight: .semibold); l.textColor = .secondaryLabelColor
        return l
    }

    private func settings() -> NSView {
        reminderCheck.target = self; reminderCheck.action = #selector(toggleReminder)
        reminderDelay.target = self; reminderDelay.action = #selector(pickDelay)
        reminderDelay.addItems(withTitles: Self.delays.map { $0 == 0 ? "at the start" : "\($0) min after it starts" })
        let label = NSTextField(labelWithString: "Ask")
        let row = NSStackView(views: [label, reminderDelay])
        row.spacing = 6
        let note = NSTextField(labelWithString: "The iPad's reminder (record-reminder.json) follows the same time.")
        note.font = .systemFont(ofSize: 11); note.textColor = .secondaryLabelColor
        let box = NSStackView(views: [heading("SETTINGS"), reminderCheck, row, note])
        box.orientation = .vertical; box.alignment = .leading; box.spacing = 8
        return box
    }

    private func syncSettings() {
        let d = UserDefaults.standard
        reminderCheck.state = d.bool(forKey: "reminderOn") ? .on : .off
        reminderDelay.selectItem(at: Self.delays.firstIndex(of: d.integer(forKey: "reminderMinutes")) ?? 3)
        reminderDelay.isEnabled = d.bool(forKey: "reminderOn")
    }

    @objc private func toggleReminder() {
        UserDefaults.standard.set(reminderCheck.state == .on, forKey: "reminderOn")
        syncSettings()
    }

    @objc private func pickDelay() {
        UserDefaults.standard.set(Self.delays[reminderDelay.indexOfSelectedItem], forKey: "reminderMinutes")
        onDelayChange()
    }

    @objc private func openLink(_ sender: LinkButton) {
        if let u = sender.url { NSWorkspace.shared.open(u) }
    }

    /// Fill the window from a status just read (it can take a moment, so that happens off the main thread).
    func fill(_ s: PipelineStatus) {
        let l = live()
        dynamic.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let dot = NSTextField(labelWithString: "●")
        dot.textColor = s.allGood ? .systemGreen : .systemOrange
        let first = NSTextField(wrappingLabelWithString: s.allGood ? "All good" : s.health.joined(separator: "\n"))
        first.font = s.allGood ? .systemFont(ofSize: 15, weight: .semibold) : .systemFont(ofSize: 13)
        first.preferredMaxLayoutWidth = width - 70
        let top = NSStackView(views: [dot, first])
        top.alignment = .firstBaseline; top.spacing = 6
        dynamic.addArrangedSubview(top)
        if !l.message.isEmpty {
            let m = NSTextField(wrappingLabelWithString: l.message)
            m.preferredMaxLayoutWidth = width - 40
            dynamic.addArrangedSubview(m)
        }

        addSection("PIPELINE")
        var accurate = s.host.isEmpty ? "On this Mac, overnight on power" : "On the GPU host (\(s.host))"
        if !s.host.isEmpty && s.hostDown { accurate = "GPU host unreachable, drafts wait (\(s.host))" }
        if s.jobs > 0 { accurate += ", \(s.jobs) out" }
        let rows: [(String, String)] = [
            ("Recording", l.recording.isEmpty ? "Not recording" : l.recording),
            ("Inbox", s.inbox == 0 ? "Empty" : "\(s.inbox) waiting"),
            ("Drafts", s.drafts == 0 ? "None waiting" : "\(s.drafts) waiting for the accurate pass"),
            ("Accurate pass", accurate),
            ("Last run", s.lastRun.map { ago($0) } ?? "Never"),
            ("Next class", l.next.isEmpty ? "None in the next 14 days" : l.next),
        ]
        let grid = NSGridView(views: rows.map { row in
            let k = NSTextField(labelWithString: row.0); k.textColor = .secondaryLabelColor
            let v = NSTextField(labelWithString: row.1); v.lineBreakMode = .byTruncatingMiddle
            return [k, v]
        })
        grid.rowSpacing = 4; grid.columnSpacing = 12
        grid.column(at: 1).width = width - 40 - 100
        dynamic.addArrangedSubview(grid)

        addSection("RECENT LECTURES")
        if s.lectures.isEmpty { dynamic.addArrangedSubview(NSTextField(labelWithString: "None yet")) }
        let lectureRows: [[NSView]] = s.lectures.map { x in
            let when = NSTextField(labelWithString: x.when); when.textColor = .secondaryLabelColor
            let open = LinkButton(title: x.title, target: self, action: #selector(openLink(_:)))
            open.url = x.transcript; open.isBordered = false; open.contentTintColor = .linkColor; open.alignment = .left
            open.lineBreakMode = .byTruncatingTail
            let detail = NSTextField(labelWithString: x.detail)
            detail.textColor = x.rating == "good" ? .systemGreen : x.rating == "poor" ? .systemRed : x.rating == "fair" ? .systemOrange : .secondaryLabelColor
            let notes = LinkButton(title: x.notes == nil ? "" : "Notes", target: self, action: #selector(openLink(_:)))
            notes.url = x.notes; notes.isBordered = false; notes.contentTintColor = .linkColor; notes.isEnabled = x.notes != nil
            return [when, open, detail, notes]
        }
        if !lectureRows.isEmpty {
            let table = NSGridView(views: lectureRows)
            table.rowSpacing = 4; table.columnSpacing = 10
            table.column(at: 1).width = 210
            dynamic.addArrangedSubview(table)
        }
        syncSettings()
        window.layoutIfNeeded()
        window.setContentSize(NSSize(width: width, height: root.fittingSize.height))
    }

    /// A section heading: more room above it than below (custom spacing needs the view already in the stack).
    private func addSection(_ title: String) {
        if let prev = dynamic.arrangedSubviews.last { dynamic.setCustomSpacing(14, after: prev) }
        let h = heading(title)
        dynamic.addArrangedSubview(h)
        dynamic.setCustomSpacing(4, after: h)
    }

    private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let s = readPipelineStatus()
            DispatchQueue.main.async { self.fill(s) }
        }
    }

    func show() {
        if !window.isVisible {
            fill(PipelineStatus(health: ["Checking…"]))
            window.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func windowWillClose(_: Notification) { timer?.invalidate(); timer = nil }

    /// Self-test: every piece of text in the window, and the window as an image (no screen-recording permission needed).
    func dump(toText text: URL, image: URL) {
        var lines: [String] = []
        func walk(_ v: NSView) {
            if let t = v as? NSTextField { lines.append(t.stringValue); return }
            if let b = v as? NSPopUpButton { lines.append("[popup] \(b.titleOfSelectedItem ?? "")"); return }
            if let b = v as? NSButton { if !b.title.isEmpty { lines.append(b.title) }; return }
            v.subviews.forEach(walk)
        }
        walk(window.contentView!)
        try? lines.joined(separator: "\n").write(to: text, atomically: true, encoding: .utf8)
        // Off screen this draws on a white canvas without the window's background, so draw it light (dark mode's white
        // text would vanish). The colours are the system's own and follow the real window's appearance.
        window.appearance = NSAppearance(named: .aqua)
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: image)
        }
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var recorder: AVAudioRecorder?
    private var startedAt: Date?
    private var tempURL: URL?
    private var name = "Meeting"
    private var timer: Timer?
    private var status = ""
    private var worker: Process?
    private var activity: NSObjectProtocol?
    private var saveDir = inbox
    // In-progress recordings live here (not in the system temp folder, which can be purged).
    private let workDir = URL(fileURLWithPath: env["WORK_DIR"] ?? home.appendingPathComponent("Library/Application Support/MeetingRecorder").path)
    // record reminder: the classes ahead, which ones were already asked about (kept 3 days), and self-test hooks
    private var slots: [ClassSlot] = []
    private var asked: [String: Date] = (UserDefaults.standard.dictionary(forKey: "reminderAsked") as? [String: Date]) ?? [:]
    private var reminderTimers: [Timer] = []
    private var notifier: ((ClassSlot) -> Void)?   // self-test: stands in for the banner
    private var banner: NSPanel?
    private var bannerSlot: ClassSlot?
    private var inUseOverride: Bool?               // self-test: stands in for "is someone at the Mac"
    private lazy var statusWindow: StatusWindow = {
        let w = StatusWindow()
        w.live = { [unowned self] in
            let now = Date()
            let next = slots.filter { $0.start > now }.min { $0.start < $1.start }
            let asks = UserDefaults.standard.bool(forKey: "reminderOn") && next != nil
                ? ", asks at \(stamp(next!.start.addingTimeInterval(reminderFrom), "HH:mm"))" : ""
            return (recorder == nil ? "" : "“\(name)”, \(elapsed())", status, next.map { $0.label + asks } ?? "")
        }
        w.onDelayChange = { [unowned self] in writeIpadTable(slots) }
        return w
    }()

    func applicationDidFinishLaunching(_: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = NSMenu()
        item.menu?.delegate = self
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: workDir.path)) ?? [])
            .filter { $0.hasSuffix(".m4a") }
        if !leftovers.isEmpty {
            status = "\(leftovers.count) unsaved recording(s) in Application Support/MeetingRecorder: see README “Recovering”"
        }
        // Closing the lid ends the recording (see tick()). This covers the other way the
        // Mac can go to sleep mid-recording: save what we have first.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { _ in
            guard self.recorder != nil else { return }
            self.stop()
            self.status += " (stopped because the Mac went to sleep)"
        }
        refresh()

        // `--selftest <folder>`: record 3 s, stop, quit. Proves the main thread stays
        // free while recording and that the file is finalised and moved.
        // `--selftest-lid <folder>`: pretend the lid closes 2 s in; the recording must
        // stop and save by itself before the 6 s watchdog.
        let args = CommandLine.arguments
        if let i = args.firstIndex(where: { $0 == "--selftest" || $0 == "--selftest-lid" }), i + 1 < args.count {
            let lidTest = args[i] == "--selftest-lid"
            saveDir = URL(fileURLWithPath: args[i + 1]); name = lidTest ? "selftest-lid" : "selftest"
            beginRecording()   // straight in: the test is about threading and file handling, not permission
            if lidTest { fakeLidCloseAt = Date().addingTimeInterval(2) }
            Timer.scheduledTimer(withTimeInterval: lidTest ? 6 : 3, repeats: false) { _ in
                if !lidTest {
                    self.stop()
                } else if self.recorder != nil {
                    self.stop()
                    self.status = "FAILED: lid close did not stop the recording"
                }
                try? self.status.write(to: self.saveDir.appendingPathComponent("\(self.name)-status.txt"),
                                       atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
        }

        // `--selftest-schedule <in.txt> <yyyy-MM-dd> <out.json>`: parse a class_schedule text as of that day; write the
        // classes kept and the iPad table. `--selftest-reminder <folder>`: the reminder's decisions with made-up classes
        // and a stand-in banner; "OK" or what failed goes to <folder>/reminder-status.txt. `--test-reminder`: also show
        // one sample banner for 20 s (its Record button only logs).
        if let i = args.firstIndex(of: "--selftest-schedule"), i + 3 < args.count {
            selftestSchedule(args[i + 1], args[i + 2], args[i + 3]); return
        }
        // `--selftest-calendar <events.json> <out.json>`: calendar items (Google's API "items" shape) → the classes kept
        if let i = args.firstIndex(of: "--selftest-calendar"), i + 2 < args.count {
            let items = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[i + 1])))) as? [[String: Any]] ?? []
            let s = calendarSlots(items, nicknames: vocabNicknames())
            let out: [String: Any] = ["slots": s.map { ["key": $0.key, "label": $0.label, "className": $0.className] }]
            if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: args[i + 2]))
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--selftest-reminder"), i + 1 < args.count {
            selftestReminder(URL(fileURLWithPath: args[i + 1])); return
        }
        // `--selftest-status <folder>`: fill the status window from the real files (MEETINGS_DIR, CACHES_DIR, WATCHDOG, ...
        // say where), write its text to <folder>/status.txt and a picture of it to <folder>/status.png. No mic, no window shown.
        if let i = args.firstIndex(of: "--selftest-status"), i + 1 < args.count {
            let out = URL(fileURLWithPath: args[i + 1])
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            if let d = try? Data(contentsOf: slotsFile), let s = try? JSONDecoder().decode([ClassSlot].self, from: d) { slots = s }
            statusWindow.fill(PipelineStatus(health: ["Checking…"]))   // as show() does, then filled again as refresh() does
            statusWindow.fill(readPipelineStatus())
            statusWindow.fill(readPipelineStatus())
            statusWindow.dump(toText: out.appendingPathComponent("status.txt"), image: out.appendingPathComponent("status.png"))
            exit(0)
        }
        if args.contains(where: { $0.hasPrefix("--selftest") }) { return }
        startReminders(test: args.contains("--test-reminder"))
    }

    // MARK: record reminder

    private var slotsFile: URL { workDir.appendingPathComponent("classes.json") }

    private func startReminders(test: Bool) {
        if test {
            showBanner(ClassSlot(start: Date(), course: "MATH101", kind: "lecture", room: "Hall 1130", className: "Calculus"), test: true)
        }
        // the last schedule, so reminders work before (or without) the first fetch
        if let d = try? Data(contentsOf: slotsFile), let s = try? JSONDecoder().decode([ClassSlot].self, from: d) { slots = s }
        fetchSchedule()
        reminderTimers = [
            Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in self.fetchSchedule() },
            Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in self.checkReminder() },
        ]
    }

    private func fetchSchedule() {
        let today = Date()
        let haveSchedule = !slots.isEmpty
        Task {
            var s: [ClassSlot]?
            var source = useGoogleCalendar ? "Google Calendar" : "the Calendar app"
            do {
                let events = useGoogleCalendar ? try await googleCalendarEvents(from: today, days: 14)
                                               : try await eventKitEvents(from: today, days: 14)
                s = calendarSlots(events, nicknames: vocabNicknames())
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
            DispatchQueue.main.async {
                self.slots = s
                if let d = try? JSONEncoder().encode(s) { try? d.write(to: self.slotsFile, options: .atomic) }
                self.writeIpadTable(s)
                appendLog("record-reminder: \(s.count) classes in the next 14 days, from \(source)")
            }
        }
    }

    private func writeIpadTable(_ s: [ClassSlot]) {
        if let d = try? JSONSerialization.data(withJSONObject: ipadTable(s), options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: meetingsDir.appendingPathComponent("record-reminder.json"), options: .atomic)
        }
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
        guard UserDefaults.standard.bool(forKey: "reminderOn"), recorder == nil,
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
        let w: CGFloat = 360, h: CGFloat = 92, vf = screen.visibleFrame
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
        fx.wantsLayer = true; fx.layer?.cornerRadius = 14; fx.layer?.masksToBounds = true
        let title = NSTextField(labelWithString: "Record the \(s.course) \(s.kind)?")
        title.font = .boldSystemFont(ofSize: 13)
        title.frame = NSRect(x: 16, y: h - 30, width: w - 32, height: 18)
        let body = NSTextField(labelWithString: "Started \(stamp(s.start, "HH:mm"))\(s.room.isEmpty ? "" : " in \(s.room)") · saved as “\(s.className)”")
        body.font = .systemFont(ofSize: 12); body.textColor = .secondaryLabelColor
        body.frame = NSRect(x: 16, y: h - 50, width: w - 32, height: 16)
        let rec = NSButton(title: "Record", target: self, action: #selector(bannerRecord))
        rec.bezelColor = .systemRed
        rec.frame = NSRect(x: w - 16 - 96, y: 10, width: 96, height: 30)
        let skip = NSButton(title: "Not now", target: self, action: #selector(closeBanner))
        skip.frame = NSRect(x: w - 16 - 96 - 8 - 96, y: 10, width: 96, height: 30)
        for v in [title, body, rec, skip] as [NSView] { fx.addSubview(v) }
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
        guard recorder == nil else { return }
        name = s.className
        start()
        appendLog("record-reminder: recording “\(s.className)” from the reminder")
    }

    @objc private func closeBanner() {
        banner?.orderOut(nil)
        banner = nil
        bannerSlot = nil
    }

    private func selftestSchedule(_ input: String, _ day: String, _ output: String) {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let text = (try? String(contentsOfFile: input, encoding: .utf8)) ?? ""
        let s = parseSchedule(text, from: f.date(from: day) ?? Date(), classes: vocabClasses())
        let out: [String: Any] = ["slots": s.map { ["key": $0.key, "label": $0.label, "className": $0.className] }, "ipad": ipadTable(s)]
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

    // MARK: menu

    func menuWillOpen(_ menu: NSMenu) { rebuild() }

    private func rebuild() {
        let m = item.menu!
        m.removeAllItems()
        if recorder != nil {
            m.addItem(withTitle: "■  Stop & save “\(name)”  (\(elapsed()))", action: #selector(stop), keyEquivalent: "s")
        } else {
            m.addItem(withTitle: "●  Record…", action: #selector(recordPrompt), keyEquivalent: "r")
            let classes = classNames()
            if !classes.isEmpty {
                let sub = NSMenu()
                for c in classes {
                    let mi = NSMenuItem(title: c, action: #selector(recordClass(_:)), keyEquivalent: "")
                    mi.target = self; mi.representedObject = c
                    sub.addItem(mi)
                }
                let holder = NSMenuItem(title: "Record for class", action: nil, keyEquivalent: "")
                m.addItem(holder); m.setSubmenu(sub, for: holder)
            }
        }
        m.addItem(.separator())
        if statusIsProblem {
            m.addItem(withTitle: "⚠  " + (status.count > 60 ? String(status.prefix(57)) + "…" : status),
                      action: #selector(showStatus), keyEquivalent: "")
        }
        m.addItem(withTitle: "Status…", action: #selector(showStatus), keyEquivalent: ",")
        m.addItem(withTitle: "Open Transcripts", action: #selector(openTranscripts), keyEquivalent: "t")
        m.addItem(withTitle: "Open Inbox", action: #selector(openInbox), keyEquivalent: "i")
        m.addItem(withTitle: "Open log", action: #selector(openLog), keyEquivalent: "")
        m.addItem(.separator())
        let acc = NSMenuItem(title: worker == nil ? "Run accurate pass now" : "Accurate pass running…",
                             action: #selector(runAccurate), keyEquivalent: "")
        acc.isEnabled = worker == nil
        m.addItem(acc)
        m.addItem(.separator())
        m.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
        for mi in m.items where mi.target == nil { mi.target = self }
    }

    private func refresh() {
        let b = item.button!
        b.imagePosition = .imageLeading
        if recorder != nil {
            // The red is baked into the symbol. Tinting the status-item button was ignored
            // in the dark menu bar, which left a black dot on a black background.
            let red = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
            let dot = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")?
                .withSymbolConfiguration(red)
            dot?.isTemplate = false
            b.image = dot
            let text = (silentSeconds >= 10 ? " ⚠ no audio " : " ") + elapsed()
            b.attributedTitle = NSAttributedString(string: text, attributes: [
                .foregroundColor: NSColor.systemRed,
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
            ])
        } else {
            let mic = NSImage(systemSymbolName: "mic", accessibilityDescription: "Record meeting")
            mic?.isTemplate = true   // follows the menu bar's light/dark appearance
            b.image = mic
            b.attributedTitle = NSAttributedString(string: "")
        }
    }

    // MARK: recording

    @objc private func recordPrompt() {
        let a = NSAlert()
        a.messageText = "Record a meeting"
        a.informativeText = "Name it; add the class and headcount if you know them, e.g. “Praxis (3 people)”."
        a.addButton(withTitle: "Record"); a.addButton(withTitle: "Cancel")
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        tf.stringValue = name; tf.placeholderString = "Meeting"
        a.accessoryView = tf; a.window.initialFirstResponder = tf
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        name = tf.stringValue.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "Meeting" }
        start()
    }

    @objc private func recordClass(_ sender: NSMenuItem) {
        name = sender.representedObject as? String ?? "Meeting"
        start()
    }

    private func start() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: beginRecording()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { ok ? self.beginRecording() : self.micDenied() }
            }
        default: micDenied()
        }
    }

    private func micDenied() {
        status = "Microphone access denied: System Settings → Privacy & Security → Microphone"
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    private func beginRecording() {
        let url = workDir.appendingPathComponent("meeting-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
        ]
        do {
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else { status = "Could not start recording"; return }
            recorder = r; tempURL = url; startedAt = Date(); status = ""; silentSeconds = 0
            closeBanner()   // a record reminder is answered once anything records
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in self.tick() }
            // Keep the Mac from idle-sleeping while recording. beginActivity returns a token
            // immediately; the block form (performActivity) runs synchronously and would
            // freeze the menu bar for the whole recording.
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated], reason: "Recording a meeting")
        } catch {
            status = "Recording failed: \(error.localizedDescription)"
        }
        refresh()
    }

    // A MacBook disconnects its built-in mic when the lid is closed, and a muted or wrong
    // input looks the same: digital silence (about -160 dB; a quiet room is around -60).
    // Warn once after 10 s of it, because that recording would otherwise be empty.
    private var silentSeconds = 0
    private var fakeLidCloseAt: Date?   // self-test only

    /// True when the laptop lid is shut (IOPMrootDomain's AppleClamshellState).
    private func lidClosed() -> Bool {
        if let t = fakeLidCloseAt { return Date() >= t }
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let v = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return (v?.takeRetainedValue() as? Bool) ?? false
    }

    private func tick() {
        // Closing the lid ends the session: the built-in mic is cut off with the lid shut,
        // and the Mac doesn't always sleep (so the sleep hook alone isn't enough).
        if recorder != nil, lidClosed() {
            stop()
            status += " (stopped because the lid was closed)"
            return
        }
        if let r = recorder {
            r.updateMeters()
            silentSeconds = r.averagePower(forChannel: 0) < -100 ? silentSeconds + 1 : 0
            if silentSeconds == 10 {
                NSSound(named: "Funk")?.play()
                status = "No audio is reaching the mic: is the lid closed or the input muted?"
            } else if silentSeconds == 0, status.hasPrefix("No audio") {
                status = ""
            }
        }
        refresh()
    }

    @objc private func stop() {
        guard let r = recorder, let tmp = tempURL else { return }
        r.stop(); recorder = nil; timer?.invalidate(); timer = nil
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
            try FileManager.default.moveItem(at: tmp, to: dest)
            status = "Saved “\(dest.lastPathComponent)”; transcribing in the background"
        } catch {
            status = "Could not save: \(error.localizedDescription)"
        }
        refresh()
    }

    // MARK: helpers

    private func elapsed() -> String {
        let s = Int(Date().timeIntervalSince(startedAt ?? Date()))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func classNames() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: vocabDir.path)) ?? []
        return files.filter { f in
            guard f.hasSuffix(".txt"), !f.hasPrefix("_") else { return false }
            // `@noclass`: vocabulary for something that isn't a course, as in class_files().
            let text = (try? String(contentsOf: vocabDir.appendingPathComponent(f), encoding: .utf8)) ?? ""
            return !text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("@noclass") }
        }.map { String($0.dropLast(4)) }.sorted()
    }

    /// A message that needs seeing gets its own menu item; the rest wait in the status window. Unsaved recordings, no
    /// mic, a failed save and a recording cut short by the lid would otherwise go unnoticed.
    private var statusIsProblem: Bool {
        !status.isEmpty && (!status.hasPrefix("Saved") || status.contains("stopped because"))
    }

    @objc private func showStatus() { statusWindow.show() }
    @objc private func openTranscripts() { NSWorkspace.shared.open(transcripts) }
    @objc private func openInbox() { NSWorkspace.shared.open(inbox) }
    @objc private func openLog() { NSWorkspace.shared.open(logURL) }

    @objc private func runAccurate() {
        // With a GPU host, the nightly agent is the one that knows it: this process has no ACCURATE_HOST and `python3`
        // on PATH is Apple's, so running the script from here would grind through the drafts on the Mac.
        if !accurateHost().isEmpty {
            let k = Process()
            k.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            k.arguments = ["kickstart", "gui/\(getuid())/com.\(NSUserName()).meeting-transcriber.nightly"]
            do { try k.run() } catch { status = "Could not start accurate pass: \(error.localizedDescription)" }
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", script.path, "--nightly", "--force"]
        var e = env; e["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (e["PATH"] ?? "/usr/bin:/bin")
        p.environment = e
        p.terminationHandler = { _ in DispatchQueue.main.async { self.worker = nil; self.status = "" } }
        do { try p.run(); worker = p }
        catch { status = "Could not start accurate pass: \(error.localizedDescription)" }
    }

    @objc private func quit() {
        if recorder != nil { stop() }
        NSApp.terminate(nil)
    }
}

// App lives on the main thread; the reminder's network fetch hands its result back with DispatchQueue.main.
extension App: @unchecked Sendable {}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
app.run()

// Connect Google Calendar, list repeating events, and keep the ones chosen as lectures
// for a vocab class. Those occurrences join the record-reminder schedule even when the
// event title is not one of the class's @match names.
import Cocoa
import CryptoKit
import EventKit
import Network

struct LecturePick: Codable, Equatable {
    var eventId: String
    var calendarId: String
    var title: String
    var className: String
    var kind: String
    var source: String // google | calendar
}

struct RepeatingEvent: Equatable {
    var eventId: String
    var calendarId: String
    var calendarName: String
    var title: String
    var when: String
    var room: String
    var source: String
}

private let googleScope = "https://www.googleapis.com/auth/calendar.readonly"

func lecternGoogleTokenURL(_ workDir: URL) -> URL {
    workDir.appendingPathComponent("google-calendar-tokens.json")
}

func lecturePicksURL(_ workDir: URL) -> URL {
    workDir.appendingPathComponent("google-lectures.json")
}

func loadLecturePicks(_ workDir: URL) -> [LecturePick] {
    guard let data = try? Data(contentsOf: lecturePicksURL(workDir)) else { return [] }
    return (try? JSONDecoder().decode([LecturePick].self, from: data)) ?? []
}

func saveLecturePicks(_ picks: [LecturePick], workDir: URL) {
    guard let data = try? JSONEncoder().encode(picks) else { return }
    try? data.write(to: lecturePicksURL(workDir), options: .atomic)
}

/// Lectern's own Google sign-in, or the Google Calendar MCP sign-in already on this Mac.
func googleCalendarConnected(workDir: URL) -> Bool {
    FileManager.default.fileExists(atPath: lecternGoogleTokenURL(workDir).path) || useGoogleCalendar
}

private func googleClient() -> [String: Any] {
    let candidates = [
        googleCalendarDir.appendingPathComponent("gcp-oauth.keys.json"),
        URL(fileURLWithPath: env["WORK_DIR"] ?? home.appendingPathComponent("Library/Application Support/Lectern").path)
            .appendingPathComponent("google-oauth.keys.json"),
    ]
    for url in candidates {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
        if let installed = json["installed"] as? [String: Any] { return installed }
        if let web = json["web"] as? [String: Any] { return web }
    }
    return [:]
}

func googleClientReady() -> Bool {
    let client = googleClient()
    return (client["client_id"] as? String)?.isEmpty == false
}

private func readJSON(_ url: URL) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
}

private func googleAccount(workDir: URL) -> [String: Any] {
    let lectern = readJSON(lecternGoogleTokenURL(workDir))
    if lectern["refresh_token"] != nil || lectern["access_token"] != nil { return lectern }
    let accounts = readJSON(googleCalendarDir.appendingPathComponent("tokens.json"))
    return (accounts["normal"] ?? accounts.values.first) as? [String: Any] ?? [:]
}

func googleAccessToken(workDir: URL) async throws -> String {
    let tok = googleAccount(workDir: workDir)
    var access = tok["access_token"] as? String ?? ""
    let expiry = (tok["expiry_date"] as? Double ?? 0) / 1000
    if !access.isEmpty && expiry >= Date().timeIntervalSince1970 + 120 { return access }
    let client = googleClient()
    guard let refresh = tok["refresh_token"] as? String, !refresh.isEmpty else {
        throw NSError(domain: "calendar", code: 1, userInfo: [NSLocalizedDescriptionKey: "Google Calendar is not connected"])
    }
    var r = URLRequest(url: URL(string: client["token_uri"] as? String ?? "https://oauth2.googleapis.com/token")!, timeoutInterval: 30)
    r.httpMethod = "POST"
    r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    var form = URLComponents()
    form.queryItems = [
        URLQueryItem(name: "client_id", value: client["client_id"] as? String),
        URLQueryItem(name: "client_secret", value: client["client_secret"] as? String),
        URLQueryItem(name: "refresh_token", value: refresh),
        URLQueryItem(name: "grant_type", value: "refresh_token"),
    ]
    r.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
    let (data, _) = try await URLSession.shared.data(for: r)
    guard let next = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["access_token"] as? String else {
        throw NSError(domain: "calendar", code: 2, userInfo: [NSLocalizedDescriptionKey:
            "Google refused the refresh. Connect Google Calendar again."])
    }
    access = next
    if FileManager.default.fileExists(atPath: lecternGoogleTokenURL(workDir).path) {
        var saved = tok
        saved["access_token"] = access
        saved["expiry_date"] = (Date().timeIntervalSince1970 + 3500) * 1000
        if let data = try? JSONSerialization.data(withJSONObject: saved, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: lecternGoogleTokenURL(workDir), options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lecternGoogleTokenURL(workDir).path)
        }
    }
    return access
}

private func googleGET(_ path: String, query: [URLQueryItem], token: String) async throws -> [String: Any] {
    var q = URLComponents(string: "https://www.googleapis.com/calendar/v3/\(path)")!
    q.queryItems = query
    var r = URLRequest(url: q.url!, timeoutInterval: 30)
    r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let (data, _) = try await URLSession.shared.data(for: r)
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw NSError(domain: "calendar", code: 3, userInfo: [NSLocalizedDescriptionKey: "Google Calendar returned no JSON"])
    }
    if let err = json["error"] as? [String: Any] {
        throw NSError(domain: "calendar", code: 3, userInfo: [NSLocalizedDescriptionKey:
            (err["message"] as? String) ?? "Google Calendar refused the request"])
    }
    return json
}

private func googlePages(_ path: String, query: [URLQueryItem], token: String) async throws -> [[String: Any]] {
    var items: [[String: Any]] = []
    var page: String?
    repeat {
        var q = query
        if let page { q.append(URLQueryItem(name: "pageToken", value: page)) }
        let json = try await googleGET(path, query: q, token: token)
        items.append(contentsOf: json["items"] as? [[String: Any]] ?? [])
        page = json["nextPageToken"] as? String
    } while page != nil
    return items
}

/// Occurrences on every Google calendar, with the repeating series id kept on each one.
func googleCalendarOccurrences(from start: Date, days: Int, workDir: URL, lookbackDays: Int = 0) async throws -> [[String: Any]] {
    let token = try await googleAccessToken(workDir: workDir)
    let calendars = try await googlePages("users/me/calendarList", query: [
        URLQueryItem(name: "maxResults", value: "250"),
    ], token: token)
    let iso = ISO8601DateFormatter()
    var out: [[String: Any]] = []
    for cal in calendars {
        guard let id = cal["id"] as? String else { continue }
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let items = try await googlePages("calendars/\(encoded)/events", query: [
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "maxResults", value: "250"),
            URLQueryItem(name: "timeMin", value: iso.string(from: start.addingTimeInterval(-reminderUntil - Double(max(0, lookbackDays)) * 86_400))),
            URLQueryItem(name: "timeMax", value: iso.string(from: start.addingTimeInterval(Double(days) * 86_400))),
        ], token: token)
        for var item in items {
            item["calendarId"] = id
            out.append(item)
        }
    }
    return out
}

func googleRepeatingEvents(workDir: URL, days: Int = 56) async throws -> [RepeatingEvent] {
    let items = try await googleCalendarOccurrences(from: Date(), days: days, workDir: workDir)
    return repeatingEvents(from: items, source: "google")
}

func calendarRepeatingEvents(days: Int = 56) async throws -> [RepeatingEvent] {
    let store = EKEventStore()
    let granted: Bool
    if #available(macOS 14.0, *) { granted = try await store.requestFullAccessToEvents() }
    else { granted = try await store.requestAccess(to: .event) }
    guard granted else {
        throw NSError(domain: "calendar", code: 4, userInfo: [NSLocalizedDescriptionKey:
            "no access to Calendar: allow it in System Settings → Privacy & Security → Calendars"])
    }
    let start = Date()
    let pred = store.predicateForEvents(withStart: start, end: start.addingTimeInterval(Double(days) * 86_400), calendars: nil)
    let iso = ISO8601DateFormatter()
    let items: [[String: Any]] = store.events(matching: pred).compactMap { e in
        guard !e.isAllDay, e.hasRecurrenceRules, let series = e.calendarItemExternalIdentifier, !series.isEmpty else { return nil }
        let source = e.calendar.source.title
        let google = source.localizedCaseInsensitiveContains("google") || source.localizedCaseInsensitiveContains("gmail")
            || (e.calendar.source.sourceType == .calDAV && source.contains("@"))
        guard google else { return nil }
        return [
            "summary": e.title ?? "",
            "location": e.location ?? "",
            "status": e.status == .canceled ? "cancelled" : "confirmed",
            "recurringEventId": series,
            "calendarId": e.calendar.calendarIdentifier,
            "calendarName": e.calendar.title,
            "start": ["dateTime": iso.string(from: e.startDate)],
        ]
    }
    return repeatingEvents(from: items, source: "calendar")
}

func repeatingEvents(from items: [[String: Any]], source: String) -> [RepeatingEvent] {
    let iso = ISO8601DateFormatter()
    var seen: [String: RepeatingEvent] = [:]
    for e in items {
        guard (e["status"] as? String) != "cancelled",
              let series = e["recurringEventId"] as? String, !series.isEmpty,
              let title = (e["summary"] as? String)?.trimmingCharacters(in: .whitespaces), !title.isEmpty,
              let startText = (e["start"] as? [String: Any])?["dateTime"] as? String,
              let start = iso.date(from: startText) else { continue }
        if seen[series] != nil { continue }
        seen[series] = RepeatingEvent(
            eventId: series,
            calendarId: e["calendarId"] as? String ?? "",
            calendarName: e["calendarName"] as? String ?? "Google Calendar",
            title: title,
            when: stamp(start, "EEE HH:mm"),
            room: ((e["location"] as? String) ?? "").trimmingCharacters(in: .whitespaces),
            source: source)
    }
    return seen.values.sorted {
        let title = $0.title.localizedStandardCompare($1.title)
        if title != .orderedSame { return title == .orderedAscending }
        return $0.when < $1.when
    }
}

/// Occurrences of the chosen repeating events, as lectures (or tutorials) of the class they were added to.
func assignedLectureSlots(_ items: [[String: Any]], picks: [LecturePick], classes: [String: String], source: String) -> [ClassSlot] {
    let iso = ISO8601DateFormatter()
    let wanted = picks.filter { $0.source == source }
    var out: [ClassSlot] = []
    for e in items {
        guard (e["status"] as? String) != "cancelled",
              let series = e["recurringEventId"] as? String,
              let pick = wanted.first(where: { $0.eventId == series }),
              let startText = (e["start"] as? [String: Any])?["dateTime"] as? String,
              let start = iso.date(from: startText) else { continue }
        let course = classes.filter { $0.value == pick.className && isCourseCode($0.key) && !$0.key.contains(" ") }.keys.min() ?? pick.className
        let room = ((e["location"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        let end = ((e["end"] as? [String: Any])?["dateTime"] as? String).flatMap { iso.date(from: $0) }
        out.append(ClassSlot(start: start, course: course, kind: pick.kind, room: room, className: pick.className, end: end))
    }
    return out
}

/// The classes in a calendar, from `lookbackDays` before `today` to `days` after it. For the reminder, and for the timetable of the iPhone and iPad.
func calendarClasses(google: Bool, from today: Date, days: Int, lookbackDays: Int, workDir: URL) async throws -> [ClassSlot] {
    let test = env["LECTERN_TEST_CALENDAR"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
    let events: [[String: Any]], named: [[String: Any]]
    if let test {
        events = try testCalendarEvents(test, from: today, days: days, lookbackDays: lookbackDays)
        named = events
    } else if google {
        events = try await googleCalendarOccurrences(from: today, days: days, workDir: workDir, lookbackDays: lookbackDays)
        // Nickname matching stays on the primary Google calendar, as before. A chosen repeating
        // event can live on any calendar.
        named = try await googleCalendarEvents(from: today, days: days, workDir: workDir, lookbackDays: lookbackDays)
    } else {
        events = try await eventKitEvents(from: today, days: days, lookbackDays: lookbackDays)
        named = events
    }
    return calendarLectures(named: named, all: events, picks: loadLecturePicks(workDir), source: google ? "google" : "calendar")
}

/// The classes of `named` by their titles, and the chosen events of `all`. An event that was chosen as a class is of that class only,
/// whatever its title says.
func calendarLectures(named: [[String: Any]], all: [[String: Any]], picks: [LecturePick], source: String) -> [ClassSlot] {
    let chosen = Set(picks.filter { $0.source == source }.map(\.eventId))
    let others = named.filter { !chosen.contains($0["recurringEventId"] as? String ?? "") }
    return mergeSchedule(calendarSlots(others, nicknames: vocabNicknames()),
                         extra: assignedLectureSlots(all, picks: picks, classes: vocabClasses(), source: source))
}

/// LECTERN_TEST_CALENDAR=<file>: a calendar for the tests, in the shape of Google's API. One that is not there can't be read.
private func testCalendarEvents(_ file: URL, from start: Date, days: Int, lookbackDays: Int) throws -> [[String: Any]] {
    guard let all = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
    let iso = ISO8601DateFormatter(), first = start.addingTimeInterval(-reminderUntil - Double(lookbackDays) * 86_400), last = start.addingTimeInterval(Double(days) * 86_400)
    return all.filter { (($0["start"] as? [String: Any])?["dateTime"] as? String).flatMap { iso.date(from: $0) }.map { $0 >= first && $0 < last } == true }
}

func mergeSchedule(_ base: [ClassSlot], extra: [ClassSlot]) -> [ClassSlot] {
    var out = base
    for slot in extra where !out.contains(where: { $0.start == slot.start && $0.className == slot.className && $0.kind == slot.kind }) {
        out.append(slot)
    }
    return out.sorted { $0.start < $1.start }
}

private func pkceVerifier() -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    return Data(bytes).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func pkceChallenge(_ verifier: String) -> String {
    let digest = SHA256.hash(data: Data(verifier.utf8))
    return Data(digest).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// Sign in with Google in the browser, then keep the refresh token in Lectern's work folder.
func connectGoogleCalendar(workDir: URL) async throws {
    let client = googleClient()
    guard let clientId = client["client_id"] as? String, !clientId.isEmpty else {
        throw NSError(domain: "calendar", code: 5, userInfo: [NSLocalizedDescriptionKey:
            "No Google Calendar client is set up on this Mac. Add the Google account in System Settings → Internet Accounts, then connect again."])
    }
    let verifier = pkceVerifier()
    let (code, redirect) = try await waitForOAuthCode(client: client, clientId: clientId, verifier: verifier)
    var r = URLRequest(url: URL(string: client["token_uri"] as? String ?? "https://oauth2.googleapis.com/token")!, timeoutInterval: 30)
    r.httpMethod = "POST"
    r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    var form = URLComponents()
    form.queryItems = [
        URLQueryItem(name: "client_id", value: clientId),
        URLQueryItem(name: "client_secret", value: client["client_secret"] as? String),
        URLQueryItem(name: "code", value: code),
        URLQueryItem(name: "code_verifier", value: verifier),
        URLQueryItem(name: "grant_type", value: "authorization_code"),
        URLQueryItem(name: "redirect_uri", value: redirect),
    ]
    r.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
    let (data, _) = try await URLSession.shared.data(for: r)
    guard var tok = try JSONSerialization.jsonObject(with: data) as? [String: Any], tok["access_token"] != nil else {
        throw NSError(domain: "calendar", code: 6, userInfo: [NSLocalizedDescriptionKey: "Google did not finish the sign-in"])
    }
    tok["expiry_date"] = (Date().timeIntervalSince1970 + ((tok["expires_in"] as? Double) ?? 3600)) * 1000
    try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    let out = try JSONSerialization.data(withJSONObject: tok, options: [.prettyPrinted, .sortedKeys])
    try out.write(to: lecternGoogleTokenURL(workDir), options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lecternGoogleTokenURL(workDir).path)
}

private final class RedirectBox: @unchecked Sendable {
    var value = ""
}

private func waitForOAuthCode(client: [String: Any], clientId: String, verifier: String) async throws -> (String, String) {
    try await withCheckedThrowingContinuation { cont in
        do {
            let listener = try NWListener(using: .tcp, on: .any)
            var finished = false
            let redirect = RedirectBox()
            func finish(_ result: Result<(String, String), Error>) {
                guard !finished else { return }
                finished = true
                listener.cancel()
                cont.resume(with: result)
            }
            listener.newConnectionHandler = { conn in
                conn.start(queue: .global())
                conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                    let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let line = text.split(separator: "\r\n").first.map(String.init) ?? ""
                    let target = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    let code = URLComponents(string: "http://localhost\(target)")?.queryItems?.first(where: { $0.name == "code" })?.value
                    let body = code == nil ? "Lectern could not read the Google sign-in." : "Google Calendar is connected. You can close this tab."
                    let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nConnection: close\r\n\r\n\(body)"
                    conn.send(content: Data(reply.utf8), completion: .contentProcessed { _ in conn.cancel() })
                    if let code { finish(.success((code, redirect.value))) }
                    else { finish(.failure(NSError(domain: "calendar", code: 7, userInfo: [NSLocalizedDescriptionKey: "Google sign-in was cancelled"]))) }
                }
            }
            listener.stateUpdateHandler = { state in
                if case .ready = state, let port = listener.port?.rawValue {
                    redirect.value = "http://localhost:\(port)"
                    var auth = URLComponents(string: client["auth_uri"] as? String ?? "https://accounts.google.com/o/oauth2/auth")!
                    auth.queryItems = [
                        URLQueryItem(name: "client_id", value: clientId),
                        URLQueryItem(name: "redirect_uri", value: redirect.value),
                        URLQueryItem(name: "response_type", value: "code"),
                        URLQueryItem(name: "scope", value: googleScope),
                        URLQueryItem(name: "access_type", value: "offline"),
                        URLQueryItem(name: "prompt", value: "consent"),
                        URLQueryItem(name: "code_challenge", value: pkceChallenge(verifier)),
                        URLQueryItem(name: "code_challenge_method", value: "S256"),
                    ]
                    if let url = auth.url {
                        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                    }
                } else if case .failed(let error) = state {
                    finish(.failure(error))
                }
            }
            listener.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 180) {
                finish(.failure(NSError(domain: "calendar", code: 8, userInfo: [NSLocalizedDescriptionKey: "Google sign-in timed out"])))
            }
        } catch {
            cont.resume(throwing: error)
        }
    }
}

/// Pick repeating Google Calendar events and add each one as a lecture of a class.
final class GoogleLecturesWindow: NSObject {
    let window: NSWindow
    private let page = PageView()
    /// The class menu of each event row, in the order of `events`.
    private var classPopups: [NSPopUpButton] = []
    private var workDir: URL
    private var classes: [String]
    private var events: [RepeatingEvent] = []
    var onChange: () -> Void = {}

    init(workDir: URL, classes: [String]) {
        self.workDir = workDir
        self.classes = classes
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Google Calendar"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 560, height: 360)
        styleDialogWindow(window)
        window.contentView = page.scroll
    }

    func present() {
        reload(message: googleCalendarConnected(workDir: workDir) ? "Reading your repeating events…" : "Connect Google Calendar to choose repeating events.")
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        refreshEvents()
    }

    /// Self-test: show a fixed list of repeating events and the lectures already added.
    func fill(events: [RepeatingEvent], picks: [LecturePick]) {
        self.events = events
        saveLecturePicks(picks, workDir: workDir)
        reload(message: "Choose a repeating event and the class it belongs to.")
    }

    func dump(to text: URL) {
        var lines: [String] = []
        func walk(_ v: NSView) {
            if let t = v as? NSTextField { lines.append(t.stringValue); return }
            if let b = v as? NSButton { if !b.title.isEmpty { lines.append(b.title) }; return }
            if let p = v as? NSPopUpButton { lines.append(p.titleOfSelectedItem ?? ""); return }
            v.subviews.forEach(walk)
        }
        walk(page.column)
        try? lines.joined(separator: "\n").write(to: text, atomically: true, encoding: .utf8)
    }

    private func refreshEvents() {
        Task {
            do {
                let found: [RepeatingEvent]
                if googleCalendarConnected(workDir: workDir) {
                    found = try await googleRepeatingEvents(workDir: workDir)
                } else {
                    found = try await calendarRepeatingEvents()
                }
                await MainActor.run {
                    self.events = found
                    self.reload(message: found.isEmpty ? "No repeating events in the next 8 weeks." : "Choose a repeating event and the class it belongs to.")
                }
            } catch {
                await MainActor.run { self.reload(message: error.localizedDescription) }
            }
        }
    }

    private func reload(message: String) {
        page.clear()
        classPopups = []
        let connected = googleCalendarConnected(workDir: workDir)
        let account = CardView()
        // Without a Google sign-in, events can still come from a Google account in the Mac's own Calendar.
        let fromMac = !connected && !events.isEmpty
        let refreshes = connected || (fromMac && !googleClientReady())
        account.add(formRow(connected ? "Connected" : fromMac ? "From the Calendar app" : "Not connected", subtitle: message,
                            icon: IconTile("calendar", color: connected || fromMac ? .systemGreen : .systemGray),
                            accessory: glassButton(refreshes ? "Refresh events" : "Connect Google Calendar",
                                                   role: refreshes ? .normal : .primary, target: self, action: #selector(connectClicked))),
                    separatorInset: 48, minHeight: 48)
        page.section(nil, account)

        let repeating = CardView()
        if events.isEmpty {
            repeating.add(formRow("None loaded yet", icon: IconTile("repeat", color: .systemGray)), separatorInset: 48)
        }
        for (i, event) in events.enumerated() { repeating.add(eventRow(event, index: i), separatorInset: 48, minHeight: 48) }
        page.section("Repeating events", repeating, footnote: wrappingLabel(
            "An event's title does not have to match the class's name.",
            size: 11, color: .secondaryLabelColor))

        let lectures = CardView()
        let picks = loadLecturePicks(workDir)
        if picks.isEmpty {
            lectures.add(formRow("None added yet", icon: IconTile("book.closed.fill", color: .systemGray)), separatorInset: 48)
        }
        for (i, pick) in picks.enumerated() {
            let remove = glassButton("Remove", role: .remove, size: .small, target: self, action: #selector(removeClicked(_:)))
            remove.tag = i
            lectures.add(formRow(pick.className, subtitle: pick.title, icon: IconTile("book.closed.fill", color: .systemBlue),
                                 accessory: remove, truncatesTitle: true), separatorInset: 48)
        }
        page.section("Lectures", lectures)
    }

    private func eventRow(_ event: RepeatingEvent, index: Int) -> NSView {
        let popup = NSPopUpButton()
        popup.addItems(withTitles: classes.isEmpty ? ["No classes"] : classes)
        popup.isEnabled = !classes.isEmpty
        popup.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
        glassify(popup)
        classPopups.append(popup)
        let add = glassButton("Add as lecture", target: self, action: #selector(addClicked(_:)))
        add.tag = index
        add.isEnabled = !classes.isEmpty
        return formRow(event.title, subtitle: event.room.isEmpty ? event.when : "\(event.when) · \(event.room)",
                       icon: IconTile("repeat", color: .systemRed), accessory: hstack([popup, add], spacing: 8), truncatesTitle: true)
    }

    @objc private func connectClicked() {
        if googleCalendarConnected(workDir: workDir) {
            refreshEvents()
            return
        }
        if googleClientReady() {
            reload(message: "Waiting for Google sign-in…")
            Task {
                do {
                    try await connectGoogleCalendar(workDir: workDir)
                    await MainActor.run { self.refreshEvents(); self.onChange() }
                } catch {
                    await MainActor.run { self.reload(message: error.localizedDescription) }
                }
            }
            return
        }
        refreshEvents()
    }

    @objc private func addClicked(_ sender: NSButton) {
        guard events.indices.contains(sender.tag), classPopups.indices.contains(sender.tag) else { return }
        let event = events[sender.tag]
        guard let className = classPopups[sender.tag].titleOfSelectedItem, classes.contains(className) else { return }
        var picks = loadLecturePicks(workDir)
        picks.removeAll { $0.eventId == event.eventId && $0.source == event.source }
        picks.append(LecturePick(eventId: event.eventId, calendarId: event.calendarId, title: event.title,
                                 className: className, kind: "lecture", source: event.source))
        saveLecturePicks(picks, workDir: workDir)
        reload(message: "Added \(event.title) as a \(className) lecture.")
        onChange()
    }

    @objc private func removeClicked(_ sender: NSButton) {
        var picks = loadLecturePicks(workDir)
        guard picks.indices.contains(sender.tag) else { return }
        picks.remove(at: sender.tag)
        saveLecturePicks(picks, workDir: workDir)
        reload(message: "Removed that lecture.")
        onChange()
    }
}

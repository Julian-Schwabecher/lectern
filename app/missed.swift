// Missed classes: timetable slots that have already ended and have no matching recording.
// The lookback is the current calendar month and the month before it, so the month view
// can page back once. A slot with no end time uses the two-hour recording window Lectern
// already uses for the class on now.
import Foundation

/// When the timetable has no end time: the window `currentSlot` already treats as the class.
let defaultLectureLength: TimeInterval = 2 * 3600
/// A recording may start this long before the slot, matching Record for class.
let missedMatchLead: TimeInterval = 25 * 60

/// One recording already on this Mac: Inbox, Processed, Failed, or a transcript.
struct LibraryRecording {
    var url: URL
    var start: Date?
    var names: [String]
    var sidecar: [String: String]
}

struct ActiveLecture {
    var slot: ClassSlot?
    var name: String
    var startedAt: Date
}

func startOfMonth(_ date: Date) -> Date {
    let cal = Calendar.current
    return cal.date(from: cal.dateComponents([.year, .month], from: date)) ?? cal.startOfDay(for: date)
}

/// First day of the previous calendar month. The month view can page back that far.
func missedLookbackStart(_ now: Date) -> Date {
    Calendar.current.date(byAdding: .month, value: -1, to: startOfMonth(now)) ?? startOfMonth(now)
}

/// Days from the lookback start through `now`, for the calendar read that already runs.
func missedLookbackDayCount(_ now: Date = Date()) -> Int {
    let days = Calendar.current.dateComponents([.day], from: missedLookbackStart(now), to: Calendar.current.startOfDay(for: now)).day ?? 31
    return max(1, days)
}

func missedMonthTitle(_ month: Date) -> String {
    stamp(month, "MMMM yyyy")
}

/// When the slot is over. Calendar end if the source had one, otherwise two hours after the start.
func slotClose(_ slot: ClassSlot) -> Date {
    if let end = slot.end, end > slot.start { return end }
    return slot.start.addingTimeInterval(defaultLectureLength)
}

func slotEnded(_ slot: ClassSlot, now: Date) -> Bool {
    now >= slotClose(slot)
}

func inMissedLookback(_ slot: ClassSlot, now: Date) -> Bool {
    slot.start >= missedLookbackStart(now) && slot.start <= now
}

/// Names that mean this class: vocab name, course code, `@match:` words, and the event name.
func slotIdentityNames(_ slot: ClassSlot, dir: URL = vocabDir) -> [String] {
    var names = [slot.className, slot.course]
    if slot.isEvent {
        names += vocabEvents(dir).filter { $0.eventName.compare(slot.className, options: .caseInsensitive) == .orderedSame }.map(\.word)
    } else {
        for n in vocabNicknames(dir) where n.className.compare(slot.className, options: .caseInsensitive) == .orderedSame
            || (!n.code.isEmpty && n.code.compare(slot.course, options: .caseInsensitive) == .orderedSame) {
            names.append(n.word)
            names.append(n.className)
            if !n.code.isEmpty { names.append(n.code) }
        }
    }
    var seen = Set<String>()
    return names.compactMap { raw in
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let key = t.lowercased()
        if seen.contains(key) { return nil }
        seen.insert(key)
        return t
    }
}

func namesMatch(_ a: String, _ b: String) -> Bool {
    a.compare(b, options: .caseInsensitive) == .orderedSame
}

func recordingNamesClass(_ recording: LibraryRecording, slot: ClassSlot, dir: URL = vocabDir) -> Bool {
    let wanted = slotIdentityNames(slot, dir: dir)
    if recording.names.contains(where: { name in wanted.contains(where: { namesMatch(name, $0) }) }) {
        return true
    }
    let hay = ([recording.url.deletingPathExtension().lastPathComponent, recording.url.deletingLastPathComponent().lastPathComponent]
               + recording.names).joined(separator: " ")
    return textNamesClass(hay, words: wanted)
}

/// A class name or `@match:` word in a file or folder name. Short codes need a word boundary.
func textNamesClass(_ text: String, words: [String]) -> Bool {
    let folded = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    for word in words.sorted(by: { $0.count > $1.count }) {
        let w = word.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { continue }
        if w.count <= 3 {
            let escaped = NSRegularExpression.escapedPattern(for: w)
            if folded.range(of: "\\b\(escaped)\\b", options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
        } else if folded.range(of: w, options: .caseInsensitive) != nil {
            return true
        }
    }
    return false
}

func parseFlexibleDate(_ text: String) -> Date? {
    let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return nil }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime]
    if let d = iso.date(from: s) { return d }
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = iso.date(from: s) { return d }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = .current
    for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH.mm"] {
        f.dateFormat = format
        if let d = f.date(from: s) { return d }
    }
    return nil
}

/// Start from a Lectern file name: `2026-11-04 14.10 Calculus`.
func recordingStart(fromName name: String) -> Date? {
    let stem = (name as NSString).deletingPathExtension
    guard stem.count >= 16 else { return nil }
    return parseFlexibleDate(String(stem.prefix(16)))
}

func slotSidecar(beside audio: URL) -> URL {
    audio.deletingPathExtension().appendingPathExtension("slot.json")
}

func loadSlotSidecar(_ audio: URL) -> [String: String] {
    let url = slotSidecar(beside: audio)
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    var out: [String: String] = [:]
    for key in ["class", "course", "kind", "room", "scheduled_start"] {
        if let v = obj[key] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty {
            out[key] = v.trimmingCharacters(in: .whitespaces)
        }
    }
    return out
}

func sidecarMatches(_ sidecar: [String: String], slot: ClassSlot) -> Bool {
    guard !sidecar.isEmpty else { return false }
    let klass = sidecar["class"] ?? ""
    let course = sidecar["course"] ?? ""
    let named = (!klass.isEmpty && (namesMatch(klass, slot.className) || namesMatch(klass, slot.course)))
        || (!course.isEmpty && (namesMatch(course, slot.course) || namesMatch(course, slot.className)))
    guard named else { return false }
    if let kind = sidecar["kind"], !kind.isEmpty, kind != slot.kind { return false }
    guard let startText = sidecar["scheduled_start"], let start = parseFlexibleDate(startText) else { return false }
    return abs(start.timeIntervalSince(slot.start)) < 60
}

func recordingStartLinesUp(_ start: Date, slot: ClassSlot) -> Bool {
    let dt = start.timeIntervalSince(slot.start)
    return dt >= -missedMatchLead && start < slotClose(slot)
}

/// Sidecar from the recorder, or start time and class name without one.
func recordingMatches(_ recording: LibraryRecording, slot: ClassSlot, dir: URL = vocabDir) -> Bool {
    if sidecarMatches(recording.sidecar, slot: slot) { return true }
    if !recording.sidecar.isEmpty { return false }
    guard recordingNamesClass(recording, slot: slot, dir: dir), let start = recording.start else { return false }
    return recordingStartLinesUp(start, slot: slot)
}

func activeRecordingCovers(_ active: ActiveLecture?, slot: ClassSlot, dir: URL = vocabDir) -> Bool {
    guard let active else { return false }
    if let s = active.slot, s.key == slot.key { return true }
    if let s = active.slot, sidecarMatches(["class": s.className, "course": s.course, "kind": s.kind,
                                            "scheduled_start": ISO8601DateFormatter().string(from: s.start)], slot: slot) {
        return true
    }
    let rec = LibraryRecording(url: URL(fileURLWithPath: active.name), start: active.startedAt,
                               names: [active.name], sidecar: [:])
    return recordingMatches(rec, slot: slot, dir: dir)
}

func walkFiles(_ folder: URL) -> [URL] {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                  options: [.skipsHiddenFiles]) else { return [] }
    var out: [URL] = []
    for url in items {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
        if isDir.boolValue { out += walkFiles(url) }
        else { out.append(url) }
    }
    return out
}

func namesFromJSON(_ obj: [String: Any], folder: String) -> [String] {
    var names: [String] = []
    if let c = obj["class"] as? String, !c.isEmpty { names.append(c) }
    if let c = obj["course"] as? String, !c.isEmpty { names.append(c) }
    if !folder.isEmpty { names.append(folder) }
    if let source = obj["source"] as? String, !source.isEmpty { names.append(source) }
    return names
}

func sidecarFromJSON(_ obj: [String: Any]) -> [String: String] {
    var out: [String: String] = [:]
    if let c = obj["class"] as? String, !c.isEmpty { out["class"] = c }
    if let c = obj["course"] as? String, !c.isEmpty { out["course"] = c }
    if let k = obj["meeting"] as? String, !k.isEmpty { out["kind"] = k }
    if let s = obj["scheduled_start"] as? String, !s.isEmpty { out["scheduled_start"] = s }
    if let r = obj["room"] as? String, !r.isEmpty { out["room"] = r }
    return out["scheduled_start"] == nil ? [:] : out
}

/// Recordings in Inbox, Processed, Failed, and Transcripts. A file still waiting or failed still counts.
func libraryRecordings(root: URL = meetingsDir) -> [LibraryRecording] {
    var out: [LibraryRecording] = []
    var seen = Set<String>()
    func add(_ rec: LibraryRecording) {
        let key = rec.url.path
        if seen.contains(key) { return }
        seen.insert(key)
        out.append(rec)
    }
    for name in ["Inbox", "Processed", "Failed"] {
        let folder = root.appendingPathComponent(name)
        for url in walkFiles(folder) where isRecordingFile(url) {
            let sidecar = loadSlotSidecar(url)
            var names: [String] = []
            if let c = sidecar["class"] { names.append(c) }
            if let c = sidecar["course"] { names.append(c) }
            let parent = url.deletingLastPathComponent().lastPathComponent
            if parent != name { names.append(parent) }
            names.append(url.deletingPathExtension().lastPathComponent)
            let start = sidecar["scheduled_start"].flatMap(parseFlexibleDate) ?? recordingStart(fromName: url.lastPathComponent)
            add(LibraryRecording(url: url, start: start, names: names, sidecar: sidecar))
        }
    }
    let transcripts = root.appendingPathComponent("Transcripts")
    for url in walkFiles(transcripts) where url.pathExtension == "json" && !url.lastPathComponent.hasSuffix(".fast.json")
        && url.lastPathComponent != "index.json" && !url.lastPathComponent.hasSuffix(".slot.json") {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
        let folder = url.deletingLastPathComponent().lastPathComponent
        let clsFolder = folder == "Transcripts" ? "" : folder
        var sidecar = sidecarFromJSON(obj)
        let audioGuess = url.deletingPathExtension().appendingPathExtension("m4a")
        let beside = loadSlotSidecar(audioGuess)
        if sidecar.isEmpty { sidecar = beside }
        var names = namesFromJSON(obj, folder: clsFolder)
        names += beside.values
        let start = sidecar["scheduled_start"].flatMap(parseFlexibleDate)
            ?? (obj["started_at"] as? String).flatMap(parseFlexibleDate)
            ?? recordingStart(fromName: url.lastPathComponent)
        add(LibraryRecording(url: url, start: start, names: names, sidecar: sidecar))
        if let audio = obj["audio"] as? String, !audio.isEmpty {
            let audioURL = audio.hasPrefix("/") ? URL(fileURLWithPath: audio) : root.appendingPathComponent(audio)
            if FileManager.default.fileExists(atPath: audioURL.path) {
                let side = loadSlotSidecar(audioURL)
                add(LibraryRecording(url: audioURL, start: start ?? recordingStart(fromName: audioURL.lastPathComponent),
                                     names: names, sidecar: side.isEmpty ? sidecar : side))
            }
        }
    }
    return out
}

func mergedSlots(_ slots: [ClassSlot]) -> [ClassSlot] {
    var seen: [String: ClassSlot] = [:]
    for s in slots {
        if let old = seen[s.key] {
            if old.room.isEmpty && !s.room.isEmpty { seen[s.key] = s }
            else if old.end == nil, s.end != nil { seen[s.key] = s }
        } else {
            seen[s.key] = s
        }
    }
    return seen.values.sorted { $0.start < $1.start }
}

/// Past timetable slots with no matching recording. Empty when there is no timetable.
func missedClasses(timetable: [ClassSlot], recordings: [LibraryRecording], now: Date = Date(),
                   active: ActiveLecture? = nil, dir: URL = vocabDir) -> [ClassSlot] {
    guard !timetable.isEmpty else { return [] }
    return mergedSlots(timetable).filter { slot in
        guard slotEnded(slot, now: now), inMissedLookback(slot, now: now) else { return false }
        if activeRecordingCovers(active, slot: slot, dir: dir) { return false }
        return !recordings.contains { recordingMatches($0, slot: slot, dir: dir) }
    }
}

/// Reconstruct this calendar month and the previous one from an uploaded timetable.
/// `parseUploadedSchedule` keeps 14 days from its start, so the range is read in 14-day steps.
func uploadedPastSlots(_ text: String, now: Date, nicknames: [Nickname], classes: [String: String],
                       until lastDay: Date? = nil, since firstDay: Date? = nil) -> [ClassSlot] {
    let cal = Calendar.current
    var cursor = missedLookbackStart(now)
    var all: [ClassSlot] = []
    while cursor < now {
        all += parseUploadedSchedule(text, from: cursor, nicknames: nicknames, classes: classes, until: lastDay, since: firstDay)
        guard let next = cal.date(byAdding: .day, value: 14, to: cursor) else { break }
        cursor = next
    }
    all += parseUploadedSchedule(text, from: now, nicknames: nicknames, classes: classes, until: lastDay, since: firstDay)
    return mergedSlots(all).filter { slotEnded($0, now: now) && inMissedLookback($0, now: now) }
}

func endedLookbackSlots(from all: [ClassSlot], now: Date) -> [ClassSlot] {
    mergedSlots(all).filter { slotEnded($0, now: now) && inMissedLookback($0, now: now) }
}

func forwardSlots(from all: [ClassSlot], now: Date) -> [ClassSlot] {
    all.filter { $0.start >= now.addingTimeInterval(-reminderUntil) }.sorted { $0.start < $1.start }
}

func encodeSlots(_ slots: [ClassSlot], to url: URL) {
    if let data = try? JSONEncoder().encode(slots) { try? data.write(to: url, options: .atomic) }
}

func decodeSlots(_ url: URL) -> [ClassSlot] {
    guard let data = try? Data(contentsOf: url) else { return [] }
    return (try? JSONDecoder().decode([ClassSlot].self, from: data)) ?? []
}

/// `--selftest-missed <folder> <out.json>`: ISO slots in folder/case.json, recordings under folder/meetings.
func selftestMissed(_ folder: URL, out: URL) {
    let caseURL = folder.appendingPathComponent("case.json")
    guard let data = try? Data(contentsOf: caseURL),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        try? "{\"error\":\"no case.json\"}\n".write(to: out, atomically: true, encoding: .utf8)
        exit(1)
    }
    let now = (obj["now"] as? String).flatMap(parseFlexibleDate) ?? Date()
    var slots: [ClassSlot] = []
    for raw in obj["slots"] as? [[String: Any]] ?? [] {
        guard let startText = raw["start"] as? String, let start = parseFlexibleDate(startText) else { continue }
        let end = (raw["end"] as? String).flatMap(parseFlexibleDate)
        slots.append(ClassSlot(start: start,
                               course: raw["course"] as? String ?? "",
                               kind: raw["kind"] as? String ?? "lecture",
                               room: raw["room"] as? String ?? "",
                               className: raw["className"] as? String ?? "",
                               end: end))
    }
    var active: ActiveLecture?
    if let rec = obj["recording"] as? [String: Any] {
        let start = (rec["start"] as? String).flatMap(parseFlexibleDate) ?? now
        var slot: ClassSlot?
        if let startText = rec["slotStart"] as? String, let slotStart = parseFlexibleDate(startText) {
            slot = ClassSlot(start: slotStart, course: rec["course"] as? String ?? "",
                             kind: rec["kind"] as? String ?? "lecture", room: rec["room"] as? String ?? "",
                             className: rec["className"] as? String ?? "")
        }
        active = ActiveLecture(slot: slot, name: rec["className"] as? String ?? rec["name"] as? String ?? "", startedAt: start)
    }
    let root = folder.appendingPathComponent("meetings")
    let missed = missedClasses(timetable: slots, recordings: libraryRecordings(root: root), now: now, active: active)
    let matched = slots.filter { slot in
        libraryRecordings(root: root).contains { recordingMatches($0, slot: slot) }
    }
    let payload: [String: Any] = [
        "missed": missed.map { ["key": $0.key, "className": $0.className, "label": $0.label] },
        "matched": matched.map(\.key),
        "lookback": "month",
        "lookbackStart": stamp(missedLookbackStart(now), "yyyy-MM-dd"),
    ]
    if let d = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
        try? d.write(to: out)
    }
    encodeSlots(endedLookbackSlots(from: slots, now: now), to: folder.appendingPathComponent("past-classes.json"))
    exit(0)
}

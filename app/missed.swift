// Missed classes: timetable slots that have already ended and have no matching recording.
// The lookback is the current calendar month and the month before it, so the month view
// can page back once. A slot with no end time counts as on for two hours.
import Foundation

/// When the timetable has no end time, a class counts as on this long.
let defaultLectureLength: TimeInterval = 2 * 3600
/// A recording may start this long before the slot, matching Record for class.
let missedMatchLead: TimeInterval = 25 * 60

/// One recording already on this Mac: Inbox, Processed, Failed, or a transcript.
struct LibraryRecording {
    let url: URL
    let start: Date?
    let names: [String]
    let sidecar: [String: String]
    /// When it could have started: the recorded time, then the local time in the file name. The name
    /// still lines up with an uploaded timetable after the Mac moved to another time zone.
    /// Read once here, because every class of a term is compared with every recording.
    let starts: [Date]
    /// The class time its sidecar names.
    let scheduled: Date?
    /// The transcript made from it, when there is one.
    let transcript: URL?
    /// It could not be transcribed, and lies in Failed.
    let failed: Bool

    init(url: URL, start: Date?, names: [String], sidecar: [String: String], transcript: URL? = nil, failed: Bool = false) {
        self.url = url
        self.start = start
        self.names = names
        self.sidecar = sidecar
        let stem = url.deletingPathExtension().lastPathComponent, clock = String(stem.dropFirst(11).prefix(5)), isCode = names.contains(clock) && hasCodeForTime(stem, cls: clock)
        starts = [start, isCode ? nil : recordingStart(fromName: url.lastPathComponent)].compactMap { $0 }
        scheduled = sidecar["scheduled_start"].flatMap(parseFlexibleDate)
        self.transcript = transcript
        self.failed = failed
    }

    /// Saved by plain Record outside any class: "2026-11-04 13.57 Meeting". It says nothing about the class.
    var unnamed: Bool {
        sidecar.isEmpty && ([url.lastPathComponent] + names).allSatisfy(saysNoClass)
    }
}

/// "Meeting", "2026-11-04 13.57 Meeting.m4a" and "Unsorted" name no class.
func saysNoClass(_ name: String) -> Bool {
    let stem = isRecordingFile(URL(fileURLWithPath: name)) || name.hasSuffix(".json") ? (name as NSString).deletingPathExtension : name
    let title = (recordingStart(fromName: stem + ".x") == nil ? stem : String(stem.dropFirst(16))).trimmingCharacters(in: .whitespaces)
    guard let first = title.first, "mMuU".contains(first) else { return false }   // most names are of a class, and need no pattern
    return title.range(of: #"^(meeting|unsorted)( \(\d+\))?$"#, options: [.regularExpression, .caseInsensitive]) != nil
}

struct ActiveLecture {
    var slot: ClassSlot?
    var name: String
    var startedAt: Date
}

func startOfMonth(_ date: Date) -> Date {
    let cal = localCalendar
    return cal.date(from: cal.dateComponents([.year, .month], from: date)) ?? cal.startOfDay(for: date)
}

/// First day of the previous calendar month. The month view can page back that far.
func missedLookbackStart(_ now: Date) -> Date {
    localCalendar.date(byAdding: .month, value: -1, to: startOfMonth(now)) ?? startOfMonth(now)
}

/// Days from the lookback start through `now`, for the calendar read that already runs.
func missedLookbackDayCount(_ now: Date = Date()) -> Int {
    let days = localCalendar.dateComponents([.day], from: missedLookbackStart(now), to: localCalendar.startOfDay(for: now)).day ?? 31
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

/// The class or known event on now. With two at once it is the one that started last, so Record, the reminder and
/// Today all name the same one.
func slotOnNow(_ slots: [ClassSlot], now: Date = Date()) -> ClassSlot? {
    slots.filter { $0.start <= now && !slotEnded($0, now: now) }.max { $0.start < $1.start }
}

/// The slot of a class to record under: on now, else 25 min before its start to 2 h after, else the nearest that day.
func slotForRecording(named name: String, in slots: [ClassSlot], now: Date = Date()) -> ClassSlot? {
    let own = slots.filter { $0.className == name || $0.course == name }
    if let on = slotOnNow(own, now: now) { return on }
    let close = own.filter {
        let dt = now.timeIntervalSince($0.start)
        return dt >= -missedMatchLead && dt < 2 * 3600
    }
    return close.max { $0.start < $1.start } ?? own.filter { localCalendar.isDate($0.start, inSameDayAs: now) }
        .min { abs($0.start.timeIntervalSince(now)) < abs($1.start.timeIntervalSince(now)) }
}

/// Whether a choice made by hand on Today still counts. It ends with the day, with its own class, and when another class starts.
func pickHolds(_ name: String, since picked: Date, slots: [ClassSlot], now: Date = Date()) -> Bool {
    guard localCalendar.isDate(picked, inSameDayAs: now) else { return false }
    return !slots.contains { slot in
        let turn = slot.className == name ? slotClose(slot) : slot.start
        return turn > picked && turn <= now
    }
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

func recordingNamesClass(_ recording: LibraryRecording, wanted: [String]) -> Bool {
    if recording.names.contains(where: { name in wanted.contains(where: { namesMatch(name, $0) }) }) {
        return true
    }
    let hay = ([recording.url.deletingPathExtension().lastPathComponent, recording.url.deletingLastPathComponent().lastPathComponent]
               + recording.names).joined(separator: " ")
    return textNamesClass(hay, words: wanted)
}

/// A class name or `@match:` word in a file or folder name. Short codes need a word boundary, and MATH1 and 18.06 are looked for
/// as `names_class` in transcribe_meetings.py does: not in "MATH101" or "18.06.2026", and not in the time a name begins with.
func textNamesClass(_ text: String, words: [String]) -> Bool {
    let folded = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    for word in words.sorted(by: { $0.count > $1.count }) {
        let w = word.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { continue }
        if isOneDigitCourseCode(w) || isNumberCourseCode(w) {
            let untimed = folded.replacingOccurrences(of: #"\b\d{4}-\d\d-\d\d \d\d\.\d\d(?!\.?\d)"#, with: " ", options: .regularExpression)
            let name = NSRegularExpression.escapedPattern(for: w).replacingOccurrences(of: "^([A-Z]+) ?(?=[1-9])", with: "$1 ?", options: .regularExpression)
            let end = isOneDigitCourseCode(w) ? "(?![A-Za-z0-9])" : #"(?!\.?\d)"#
            if untimed.range(of: "(?<![A-Za-z0-9])\(name)\(end)", options: [.regularExpression, .caseInsensitive]) != nil { return true }
        } else if w.count <= 3 {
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

/// Making a formatter costs far more than using one, and a scan reads hundreds of dates.
/// They are never changed after this, so any thread can parse with them.
private let isoDateFormatters: [ISO8601DateFormatter] = {
    let plain = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return [plain, fractional]
}()
private let localDateFormatters: [DateFormatter] =
    ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH.mm"].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = format
        return f
    }

private let stampFormattersLock = NSLock()
private var stampFormatters: [String: DateFormatter] = [:]

/// The formatter `stamp` uses for this format, made once.
func stampFormatter(_ format: String) -> DateFormatter {
    stampFormattersLock.lock()
    defer { stampFormattersLock.unlock() }
    if let kept = stampFormatters[format] { return kept }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = .autoupdatingCurrent
    f.dateFormat = format
    stampFormatters[format] = f
    return f
}

func parseFlexibleDate(_ text: String) -> Date? {
    let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return nil }
    return keptDate(s) {
        for iso in isoDateFormatters { if let d = iso.date(from: s) { return d } }
        for local in localDateFormatters { if let d = local.date(from: s) { return d } }
        return nil
    }
}

private let keptDatesLock = NSLock()
private var keptDates: (zone: TimeZone, dates: [String: Date?]) = (.current, [:])

/// A date that was read before. The window looks at the names of all recordings every 15 seconds, and a formatter takes longer
/// over them than everything else does. A local time is another moment in another time zone, so nothing is kept across a change.
private func keptDate(_ text: String, _ read: () -> Date?) -> Date? {
    let zone = TimeZone.current
    keptDatesLock.lock()
    if keptDates.zone != zone || keptDates.dates.count > 20_000 { keptDates = (zone, [:]) }
    let kept = keptDates.dates[text]
    keptDatesLock.unlock()
    if let kept { return kept }
    let date = read()
    keptDatesLock.lock()
    if keptDates.zone == zone { keptDates.dates[text] = .some(date) }
    keptDatesLock.unlock()
    return date
}

/// Start from a Lectern file name: `2026-11-04 14.10 Calculus`.
func recordingStart(fromName name: String) -> Date? {
    let stem = (name as NSString).deletingPathExtension
    // "2026-10-19 15-112 04" is a lecture of the class 15-112, not one at 15:11.
    guard stem.count >= 16, stem.dropFirst(16).first?.isNumber != true else { return nil }
    let text = String(stem.prefix(16))
    // Lectern's own names are in the last format parseFlexibleDate would try.
    // Kept apart from what parseFlexibleDate keeps, whose texts never begin with a line break.
    return keptDate("\n" + text) { localDateFormatters.last?.date(from: text) ?? parseFlexibleDate(text) }
}

func slotSidecar(beside audio: URL) -> URL {
    fileBeside(audio, SlotFile.ending)
}

func loadSlotSidecar(_ audio: URL) -> [String: String] {
    let url = slotSidecar(beside: audio)
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    var out: [String: String] = [:]
    for key in [SlotFile.Key.class, SlotFile.Key.course, SlotFile.Key.kind, SlotFile.Key.room, SlotFile.Key.scheduledStart] {
        if let v = obj[key] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty {
            out[key] = v.trimmingCharacters(in: .whitespaces)
        }
    }
    return out
}

/// `scheduled` is the sidecar's `scheduled_start`, already read.
func sidecarMatches(_ sidecar: [String: String], scheduled: Date?, slot: ClassSlot) -> Bool {
    guard let scheduled, abs(scheduled.timeIntervalSince(slot.start)) < 60 else { return false }
    let klass = sidecar["class"] ?? ""
    let course = sidecar["course"] ?? ""
    let named = (!klass.isEmpty && (namesMatch(klass, slot.className) || namesMatch(klass, slot.course)))
        || (!course.isEmpty && (namesMatch(course, slot.course) || namesMatch(course, slot.className)))
    guard named else { return false }
    if let kind = sidecar["kind"], !kind.isEmpty, kind != slot.kind { return false }
    return true
}

func recordingStartLinesUp(_ start: Date, slot: ClassSlot) -> Bool {
    let dt = start.timeIntervalSince(slot.start)
    return dt >= -missedMatchLead && start < slotClose(slot)
}

/// Sidecar from the recorder, or start time and class name without one. `wanted` is `slotIdentityNames(slot)`,
/// read once per class because it opens the word lists. A sidecar for a slot the timetable no longer has, such as
/// a corrected start time, falls back to name and time. So does the kind "none", which New recording writes.
func recordingMatches(_ recording: LibraryRecording, slot: ClassSlot, wanted: [String]) -> Bool {
    if sidecarMatches(recording.sidecar, scheduled: recording.scheduled, slot: slot) { return true }
    if let kind = recording.sidecar["kind"], !kind.isEmpty, kind != "none", kind != slot.kind { return false }
    guard recording.starts.contains(where: { recordingStartLinesUp($0, slot: slot) }) else { return false }
    return recording.unnamed || recordingNamesClass(recording, wanted: wanted)
}

/// How far the recording's start is from the start of the class.
private func startGap(_ recording: LibraryRecording, _ slot: ClassSlot) -> TimeInterval {
    recording.starts.map { abs($0.timeIntervalSince(slot.start)) }.min() ?? .infinity
}

/// The one slot this recording is of: the one its sidecar names, so a tutorial does not clear the lecture before it, else the nearest that fits.
func slotIndex(of recording: LibraryRecording, slots: [ClassSlot], wanted: [[String]]) -> Int? {
    slots.firstIndex { sidecarMatches(recording.sidecar, scheduled: recording.scheduled, slot: $0) }
        ?? slots.indices.filter { recordingMatches(recording, slot: slots[$0], wanted: wanted[$0]) }
            .min { startGap(recording, slots[$0]) < startGap(recording, slots[$1]) }
}

func activeRecordingCovers(_ active: ActiveLecture?, slot: ClassSlot, wanted: [String]) -> Bool {
    guard let active else { return false }
    if let s = active.slot, s.key == slot.key { return true }
    if let s = active.slot, sidecarMatches(["class": s.className, "course": s.course, "kind": s.kind],
                                           scheduled: s.start, slot: slot) {
        return true
    }
    let rec = LibraryRecording(url: URL(fileURLWithPath: active.name), start: active.startedAt,
                               names: [active.name], sidecar: [:])
    return recordingMatches(rec, slot: slot, wanted: wanted)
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

/// What `libraryRecordings` needs from one transcript, kept until the file changes. A term of
/// transcripts is hundreds of megabytes of JSON, and the window asks every 15 seconds.
private struct ReadTranscript {
    var modified: Date
    var size: Int
    var names: [String]
    var sidecar: [String: String]
    var started: Date?
    var audio: String
}

private let readTranscriptsLock = NSLock()
private var readTranscripts: [String: ReadTranscript] = [:]

private func readTranscript(_ url: URL, folder: String) -> ReadTranscript? {
    let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey])
    if values?.ubiquitousItemDownloadingStatus == .notDownloaded {
        // iCloud moved it off this Mac. Its name and folder are enough, and reading it would download it.
        return ReadTranscript(modified: .distantPast, size: 0, names: folder.isEmpty ? [] : [folder], sidecar: [:], started: nil, audio: "")
    }
    let modified = values?.contentModificationDate ?? .distantPast
    let size = values?.fileSize ?? 0
    readTranscriptsLock.lock()
    let kept = readTranscripts[url.path]
    readTranscriptsLock.unlock()
    if let kept, kept.modified == modified, kept.size == size { return kept }
    guard let obj = lectureFields(url) else { return nil }   // the Lectures list has read it, or will
    let read = ReadTranscript(modified: modified, size: size, names: namesFromJSON(obj, folder: folder),
                              sidecar: sidecarFromJSON(obj),
                              started: (obj["started_at"] as? String).flatMap(parseFlexibleDate),
                              audio: obj["audio"] as? String ?? "")
    readTranscriptsLock.lock()
    readTranscripts[url.path] = read
    readTranscriptsLock.unlock()
    return read
}

/// Recordings in Inbox, Processed, Failed, and Transcripts. A file still waiting or failed still counts.
/// Reads files, so call it off the main thread.
func libraryRecordings(root: URL = meetingsDir) -> [LibraryRecording] {
    var out: [LibraryRecording] = []
    var seen: [String: Int] = [:]
    func add(_ rec: LibraryRecording) {
        // Listing a folder can put /private in front of the same path.
        let key = rec.url.path.hasPrefix("/private/") ? String(rec.url.path.dropFirst(8)) : rec.url.path
        guard let i = seen[key] else {
            seen[key] = out.count
            out.append(rec)
            return
        }
        guard rec.transcript != nil else { return }
        // Its transcript also says which class it was sorted into.
        let old = out[i]
        out[i] = LibraryRecording(url: old.url, start: rec.start ?? old.start, names: old.names + rec.names,
                                  sidecar: rec.sidecar.isEmpty ? old.sidecar : rec.sidecar, transcript: rec.transcript)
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
            add(LibraryRecording(url: url, start: start, names: names, sidecar: sidecar, failed: name == "Failed"))
        }
    }
    let transcripts = root.appendingPathComponent("Transcripts"), real = root.resolvingSymlinksInPath()
    for url in walkFiles(transcripts) where url.pathExtension == "json" && !url.lastPathComponent.hasSuffix(".fast.json")
        && url.lastPathComponent != "index.json" && !url.lastPathComponent.hasSuffix(SlotFile.ending) {
        let folder = url.deletingLastPathComponent().lastPathComponent
        guard let read = autoreleasepool(invoking: { readTranscript(url, folder: folder == "Transcripts" ? "" : folder) }) else { continue }
        var sidecar = read.sidecar
        let audioGuess = url.deletingPathExtension().appendingPathExtension("m4a")
        let beside = loadSlotSidecar(audioGuess)
        if sidecar.isEmpty { sidecar = beside }
        let audio = read.audio.hasPrefix("/") ? URL(fileURLWithPath: read.audio) : real.appendingPathComponent(read.audio)
        let side = read.audio.isEmpty ? [:] : loadSlotSidecar(audio)
        if sidecar.isEmpty { sidecar = side }
        var names = read.names
        names += beside.values
        let start = sidecar["scheduled_start"].flatMap(parseFlexibleDate)
            ?? read.started
            ?? recordingStart(fromName: url.lastPathComponent)
        add(LibraryRecording(url: url, start: start, names: names, sidecar: sidecar, transcript: url))
        if !read.audio.isEmpty, FileManager.default.fileExists(atPath: audio.path) {
            add(LibraryRecording(url: audio, start: start ?? recordingStart(fromName: audio.lastPathComponent),
                                 names: names, sidecar: side.isEmpty ? sidecar : side, transcript: url))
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

/// Past timetable slots with no matching recording. Empty when there is no timetable. `since` is when
/// Lectern was first opened here: classes before that, and before the first recording, are not missed.
/// `folderSince` is when the recordings folder last changed: what was recorded before that is in the old one.
func missedClasses(timetable: [ClassSlot], recordings: [LibraryRecording], now: Date = Date(),
                   since: Date? = nil, active: ActiveLecture? = nil, dir: URL = vocabDir) -> [ClassSlot] {
    scanClasses(timetable: timetable, recordings: recordings, now: now, since: since, active: active, dir: dir).missed
}

/// The classes that ended with no recording, and the keys of those that have one.
struct ClassScan: Equatable {
    var missed: [ClassSlot] = []
    var recorded: Set<String> = []
    /// The transcript of each class that has one, by the key of its slot.
    var transcripts: [String: URL] = [:]
    /// The file of each class whose recordings are all in Failed, by the key of its slot.
    var failed: [String: String] = [:]
    /// Every class it looked for. Until a class is in here, nothing is known about its recording.
    var looked: Set<String> = []
}

func scanClasses(timetable: [ClassSlot], recordings: [LibraryRecording], now: Date = Date(),
                 since: Date? = nil, folderSince: Date? = nil, active: ActiveLecture? = nil, dir: URL = vocabDir) -> ClassScan {
    let matched = matchClasses(timetable: timetable, recordings: recordings, dir: dir)
    let floor = since.map { first in
        localCalendar.startOfDay(for: ([first] + recordings.compactMap(\.start)).min() ?? first)
    }
    let missed = matched.filter { slot, recorded, wanted, _, _ in
        guard !recorded, slotEnded(slot, now: now), inMissedLookback(slot, now: now) else { return false }
        if let floor, slot.start < floor { return false }
        if let folderSince, folderSince <= now, slot.start < folderSince { return false }
        return !activeRecordingCovers(active, slot: slot, wanted: wanted)
    }.map(\.slot)
    var scan = ClassScan(missed: missed)
    for (slot, recorded, _, transcript, failed) in matched {
        let key = slot.key
        if recorded || slotEnded(slot, now: now) { scan.looked.insert(key) }   // a class still ahead is looked up once it is over
        if recorded { scan.recorded.insert(key) }
        scan.transcripts[key] = transcript
        scan.failed[key] = failed
    }
    return scan
}

/// Every slot, whether a recording covers it, the names that mean its class, the transcript of that recording, and its
/// file when it failed.
func matchClasses(timetable: [ClassSlot], recordings: [LibraryRecording],
                  dir: URL = vocabDir) -> [(slot: ClassSlot, recorded: Bool, wanted: [String], transcript: URL?, failed: String?)] {
    let slots = mergedSlots(timetable)
    guard !slots.isEmpty else { return [] }
    var names: [String: [String]] = [:]
    let wanted = slots.map { slot -> [String] in
        let key = "\(slot.className)|\(slot.course)|\(slot.kind)"
        let known = names[key] ?? slotIdentityNames(slot, dir: dir)
        names[key] = known
        return known
    }
    var found = [[LibraryRecording]](repeating: [], count: slots.count)
    for rec in recordings {
        if let i = slotIndex(of: rec, slots: slots, wanted: wanted) { found[i].append(rec) }
    }
    return slots.indices.map { i in
        // Two recordings of one class: the one that started nearest to it, then the first by name.
        // The time in the name, because a sidecar puts the class's own time in `start`.
        func gap(_ r: LibraryRecording) -> TimeInterval {
            recordingStart(fromName: r.url.lastPathComponent).map { abs($0.timeIntervalSince(slots[i].start)) } ?? .infinity
        }
        let best = found[i].filter { $0.transcript != nil }.min {
            (gap($0), $0.url.lastPathComponent) < (gap($1), $1.url.lastPathComponent)
        }
        // One that waits or was transcribed says more about the class than another try at it that failed.
        let failed = found[i].allSatisfy(\.failed) ? found[i].map(\.url.lastPathComponent).min() : nil
        return (slots[i], !found[i].isEmpty, wanted[i], best?.transcript, failed)
    }
}

/// Reconstruct this calendar month and the previous one from an uploaded timetable.
/// `parseUpload` keeps 14 days from its start, so the range is read in 14-day steps.
func uploadedPastSlots(_ text: UploadedText, now: Date, nicknames: [Nickname], classes: [String: String],
                       until lastDay: Date? = nil, since firstDay: Date? = nil, corrections: [ScheduleCorrection] = []) -> [ClassSlot] {
    let cal = localCalendar
    var cursor = missedLookbackStart(now)
    var all: [ClassSlot] = []
    while cursor < now {
        all += parseUpload(text, from: cursor, nicknames: nicknames, classes: classes, until: lastDay, since: firstDay, corrections: corrections)
        guard let next = cal.date(byAdding: .day, value: 14, to: cursor) else { break }
        cursor = next
    }
    all += parseUpload(text, from: now, nicknames: nicknames, classes: classes, until: lastDay, since: firstDay, corrections: corrections)
    return mergedSlots(all).filter { slotEnded($0, now: now) && inMissedLookback($0, now: now) }
}

func endedLookbackSlots(from all: [ClassSlot], now: Date) -> [ClassSlot] {
    mergedSlots(all).filter { slotEnded($0, now: now) && inMissedLookback($0, now: now) }
}

/// The schedule from now on. A class that is still going stays in it, so Record is named after it.
func forwardSlots(from all: [ClassSlot], now: Date) -> [ClassSlot] {
    all.filter { slotClose($0) > now || $0.start >= now.addingTimeInterval(-reminderUntil) }.sorted { $0.start < $1.start }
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
    let began = ProcessInfo.processInfo.systemUptime
    let recordings = libraryRecordings(root: root)
    let scan = scanClasses(timetable: slots, recordings: recordings, now: now,
                           since: (obj["since"] as? String).flatMap(parseFlexibleDate), active: active)
    let picks = (obj["picks"] as? [[String: String]] ?? []).map { pick -> Bool in
        func date(_ key: String) -> Date? { pick[key].flatMap(parseFlexibleDate) }
        return pickHolds(pick["name"] ?? "", since: date("at") ?? now, slots: slots, now: date("now") ?? now)
    }
    let matched = matchClasses(timetable: slots, recordings: recordings).filter(\.recorded).map(\.slot)
    var payload: [String: Any] = [
        "seconds": ProcessInfo.processInfo.systemUptime - began,
        "recordings": recordings.count,
        "missed": scan.missed.map { ["key": $0.key, "className": $0.className, "label": $0.label] },
        "matched": matched.map(\.key),
        "transcripts": mergedSlots(slots).compactMap { slot in scan.transcripts[slot.key].map { "\(slot.key): \($0.lastPathComponent)" } },
        "recordFor": (obj["recordNamed"] as? String).flatMap { slotForRecording(named: $0, in: slots, now: now)?.key } ?? "",
        "picks": picks,
        "forward": forwardSlots(from: slots, now: now).map(\.key),
        "lines": forwardSlots(from: slots, now: now).map { slotLine($0, now: now) },
        "onNow": slotOnNow(slots, now: now)?.key ?? "",
        "todayLines": forwardSlots(from: slots, now: now).map { slotLine($0, now: now, today: true) },
        "lookback": "month",
        "lookbackStart": stamp(missedLookbackStart(now), "yyyy-MM-dd"),
    ]
    encodeSlots(endedLookbackSlots(from: slots, now: now), to: folder.appendingPathComponent("past-classes.json"))
    // The Mac moves to another time zone: the same name is another moment, also when it was read before.
    let name = "2026-10-22 14.10 Calc.m4a", home = TimeZone.current, before = recordingStart(fromName: name)
    setenv("TZ", "Pacific/Kiritimati", 1)
    NSTimeZone.resetSystemTimeZone()
    if let before, let after = recordingStart(fromName: name) {
        let moved = TimeZone.current.secondsFromGMT(for: after) - home.secondsFromGMT(for: before)
        payload["moved"] = moved != 0 && before.timeIntervalSince(after) == Double(moved)
    }
    // Another app writes the start in another way. It is read the first time and when it was read before.
    payload["otherNames"] = ["2026-10-22T14:10 Calc.m4a", "2026-10-22T14:10 Calc.m4a", "2026-10-22 14.10 Calc.m4a"].map { recordingStart(fromName: $0).map { stamp($0, "HH:mm") } ?? "none" }.joined(separator: " ")
    if let d = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
        try? d.write(to: out)
    }
    exit(0)
}

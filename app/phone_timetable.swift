// The timetable for the iPhone and iPad: which classes there are, from the first day of last month to eight weeks from now, and what this Mac
// has a recording of. It goes one way, from the Mac. See phone_link_types.swift.
//
// Reading a calendar can take a minute and can fail, so no pass of the link waits for it: PhoneTimetableDesk reads, and a pass sends what is
// known by then. As long as nothing is known, nothing is sent, and iCloud keeps what it has. "No classes" is only ever said when that is so.
import CryptoKit
import EventKit
import Foundation

/// What is sent, as JSON. Names and times are those of a `.slot.json`.
struct PhoneTimetable: Codable, Equatable, Sendable {
    struct Slot: Codable, Equatable, Sendable {
        var name: String, course: String, kind: String, room: String
        var start: String, end: String?
        var recorded: Bool?             // nil: the class isn't over, or this Mac can't say
        enum CodingKeys: String, CodingKey { case name = "class", course, kind, room, start = "scheduled_start", end = "scheduled_end", recorded }
    }
    /// A word list, without its words.
    struct Class: Codable, Equatable, Sendable {
        var name: String, match: [String], tutorials: Bool, oneOff: Bool
        enum CodingKeys: String, CodingKey { case name, match, tutorials, oneOff = "one_off" }
    }
    var made: String, from: String, until: String, source: String
    var slots: [Slot], classes: [Class]
}

/// One made just now, before it is known how much of it fits.
struct PhoneTimetableDraft: Sendable {
    static let weeksAhead = 8, fewestWeeks = 2
    /// A record in CloudKit may have 1 MB. This leaves room for the encryption.
    static let largest = 500_000

    var made: Date
    var times: PhoneClassTimes
    var recorded: [String: Bool] = [:]  // by the key of the slot
    var classes: [PhoneTimetable.Class]

    /// The JSON to send, and a digest of it that is the same for as long as only `made` changes. Of one that is too large the last weeks are left
    /// out, down to the first two. nil: also that is too large.
    func fitting(_ largest: Int = largest) -> (json: String, digest: String)? {
        for weeks in stride(from: Self.weeksAhead, through: Self.fewestWeeks, by: -1) {
            let until = min(times.until, phoneTimetableEnd(made, weeks: weeks))
            var t = timetable(until: until)
            guard let json = Self.encoded(t), json.count <= largest else { continue }
            t.made = ""
            guard let rest = Self.encoded(t) else { return nil }
            return (String(decoding: json, as: UTF8.self), phoneDigest([rest]))
        }
        return nil
    }

    private func timetable(until: Date) -> PhoneTimetable {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = .current
        let slots = times.slots.filter { $0.start < until }.map { s in
            PhoneTimetable.Slot(name: s.className, course: s.course, kind: s.kind, room: s.room, start: iso.string(from: s.start),
                                end: s.end.flatMap { $0 > s.start ? iso.string(from: $0) : nil }, recorded: recorded[s.key])
        }
        return PhoneTimetable(made: iso.string(from: made), from: iso.string(from: times.from), until: iso.string(from: until), source: times.source,
                              slots: slots, classes: classes)
    }

    private static func encoded(_ t: PhoneTimetable) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(t)
    }
}

/// Midnight, so many weeks after the day of `now`.
func phoneTimetableEnd(_ now: Date, weeks: Int = PhoneTimetableDraft.weeksAhead) -> Date {
    let day = localCalendar.startOfDay(for: now)
    return localCalendar.date(byAdding: .day, value: 7 * weeks, to: day) ?? day.addingTimeInterval(Double(weeks) * 7 * 86_400)
}

// MARK: reading the classes

/// The classes between two days, from a read that worked. `slots` is empty only when there are none.
struct PhoneClassTimes: Equatable, Sendable {
    var from: Date, until: Date
    var source: String                  // what the phone can call it. Never the name of a file: that can say more than it should
    var slots: [ClassSlot]
    var lists: Date                     // the word lists it was read with (vocabDirStamp)

    /// In an order of their own: the same classes have to give the same digest.
    init(from: Date, until: Date, source: String, slots: [ClassSlot], lists: Date) {
        (self.from, self.until, self.source, self.lists) = (from, until, source, lists)
        func order(_ s: ClassSlot) -> [String] { [s.className, s.course, s.kind, s.room] }
        self.slots = mergedSlots(slots).filter { $0.start >= from && $0.start < until }
            .sorted { $0.start == $1.start ? order($0).lexicographicallyPrecedes(order($1)) : $0.start < $1.start }
    }
}

/// Where the class times come from now.
enum PhoneClassSource {
    case cleared                        // Clear schedule
    case upload(StoredUpload)
    case calendar(google: Bool)
}

struct PhoneTimetableError: LocalizedError {
    var errorDescription: String?
    init(_ why: String) { errorDescription = why }
}

/// Every class of the source, with those of last month. Throws when any part can't be read: half a timetable would look like classes that were
/// cancelled. Not for the main thread.
func readPhoneClassTimes(_ source: PhoneClassSource, now: Date = Date(), root: URL = meetingsDir, vocab: URL = vocabDir, workDir: URL) async throws -> PhoneClassTimes {
    let from = missedLookbackStart(now), until = phoneTimetableEnd(now), lists = vocabDirStamp(vocab)
    // A title in a calendar is a class only by its word list. Without the lists a calendar full of classes has none.
    _ = try phoneClassLists(root: root, vocab: vocab)
    func times(_ name: String, _ slots: [ClassSlot]) -> PhoneClassTimes { PhoneClassTimes(from: from, until: until, source: name, slots: slots, lists: lists) }
    switch source {
    case .cleared:
        return times("", [])
    case .upload(let up):
        return times("Imported timetable", uploadedTermSlots(up, now: now))
    case .calendar(let google):
        if !google, env["LECTERN_TEST_CALENDAR"] == nil {
            // Never the one who makes macOS ask. And a Mac always has a calendar: none means that they aren't there yet.
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw PhoneTimetableError("macOS doesn't let Lectern read the calendar") }
            guard !EKEventStore().calendars(for: .event).isEmpty else { throw PhoneTimetableError("the Calendar app has no calendars") }
        }
        // A day more on both ends, for the hour that a change of the clocks takes. PhoneClassTimes cuts it off.
        let slots = try await calendarClasses(google: google, from: now, days: 7 * PhoneTimetableDraft.weeksAhead + 1,
                                              lookbackDays: missedLookbackDayCount(now) + 1, workDir: workDir)
        return times(google ? "Google Calendar" : "Calendar app", slots)
    }
}

/// The classes of an upload that this Mac shows as over, and those of the eight weeks from today. An upload is read two weeks at a time.
func uploadedTermSlots(_ up: StoredUpload, now: Date) -> [ClassSlot] {
    let nicknames = vocabNicknames(), classes = vocabClasses(), text = UploadedText(up.text), corrections = up.corrections ?? []
    let first = up.startDate.flatMap(scheduleDay), last = up.endDate.flatMap(scheduleDay)
    var all = uploadedPastSlots(text, now: now, nicknames: nicknames, classes: classes, until: last, since: first, corrections: corrections)
    for weeks in stride(from: 0, to: PhoneTimetableDraft.weeksAhead, by: 2) {
        guard let day = localCalendar.date(byAdding: .day, value: 7 * weeks, to: now) else { break }
        all += parseUpload(text, from: day, nicknames: nicknames, classes: classes, until: last, since: first, corrections: corrections)
    }
    return all
}

/// The names in the word lists, and nothing else of them: not the words, the folder or the description. Throws when one can't be read.
func phoneClassLists(root: URL = meetingsDir, vocab: URL = vocabDir) throws -> [PhoneTimetable.Class] {
    let fm = FileManager.default
    guard diskIsConnected(root) else { throw PhoneTimetableError("the disk with the recordings folder is not connected") }
    _ = try fm.contentsOfDirectory(atPath: root.path)   // no word lists in a folder that is there, or no folder
    guard fm.fileExists(atPath: vocab.path) else { return [] }
    var out: [PhoneTimetable.Class] = []
    for file in try fm.contentsOfDirectory(atPath: vocab.path).sorted() where file.hasSuffix(".txt") && !file.hasPrefix("_") && !file.hasPrefix(".") {
        let url = vocab.appendingPathComponent(file)
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
        guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else { continue }   // as everywhere else: no word list
        let oneOff = vocabIsNoClass(text)
        // As vocabNicknames and vocabEvents read that line.
        let line = listLines(text).first { oneOff ? $0.lowercased().hasPrefix("@match:") : $0.hasPrefix("@match:") }
        let match = (line?.dropFirst(7).split(separator: ",") ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        out.append(.init(name: String(file.dropLast(4)), match: match, tutorials: !oneOff && remindsTutorials(text), oneOff: oneOff))
    }
    return out
}

// MARK: what this Mac has a recording of

/// Whether every folder with recordings can be listed. A folder that can't would make each class in it a missed one.
func libraryIsReadable(_ root: URL = meetingsDir) -> Bool { PhoneLibrary.look(root) != nil }

/// The recordings of the folder, for the timetable. Reading all their names and side files is most of what a look of the link costs, and
/// hardly ever has one changed since the last look.
final class PhoneLibrary: @unchecked Sendable {
    /// What `stat` says of every file there. `whole` is false where that does not say all: a link leads to files that are not looked at.
    struct Look: Equatable { var digest = Data(), whole = true }

    /// Also without a change they are read again after this long: a transcript can name a recording outside the folder.
    static let longest: TimeInterval = 3600
    private let lock = NSLock()
    private var kept: (root: URL, zone: TimeZone, look: Look, read: Date, recordings: [LibraryRecording])?

    /// nil: a folder can't be listed. Not for the main thread.
    func recordings(_ root: URL, now: Date = Date(), read: (URL) -> [LibraryRecording] = { libraryRecordings(root: $0) }) -> [LibraryRecording]? {
        lock.lock(); defer { lock.unlock() }
        // Looked at before it is read: what changes meanwhile is another look the next time.
        guard let look = Self.look(root) else { kept = nil; return nil }
        // The time in a name is one in the time zone of this Mac.
        if let kept, look.whole, kept.root == root, kept.zone == .current, kept.look == look, abs(now.timeIntervalSince(kept.read)) < Self.longest { return kept.recordings }
        let found = read(root)
        kept = (root, .current, look, now, found)
        return found
    }

    /// nil: a folder can't be listed.
    static func look(_ root: URL) -> Look? {
        let fm = FileManager.default
        guard diskIsConnected(root), (try? fm.contentsOfDirectory(atPath: root.path)) != nil else { return nil }
        var hash = SHA256(), out = Look()
        func add(_ path: String) {
            var s = stat()
            guard lstat(path, &s) == 0 else { out.whole = false; return }
            if s.st_mode & S_IFMT == S_IFLNK { out.whole = false }
            hash.update(data: Data(path.utf8))
            // The flags say whether iCloud has taken the contents away.
            for n in [Int64(s.st_ino), Int64(s.st_size), Int64(s.st_mtimespec.tv_sec), Int64(s.st_mtimespec.tv_nsec), Int64(s.st_ctimespec.tv_sec),
                      Int64(s.st_ctimespec.tv_nsec), Int64(s.st_flags)] { withUnsafeBytes(of: n) { hash.update(bufferPointer: $0) } }
        }
        for name in ["Inbox", "Processed", "Failed", "Transcripts"] {
            let folder = root.appendingPathComponent(name)
            guard fm.fileExists(atPath: folder.path) else { continue }
            add(folder.path)
            var readable = true
            guard let all = fm.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles], errorHandler: { _, _ in readable = false; return false }) else { return nil }
            while let file = all.nextObject() as? URL { add(file.path) }
            if !readable { return nil }
        }
        out.digest = Data(hash.finalize())
        return out
    }
}

/// true: there is a recording. false: Missed lists it. Not in here: the class isn't over, or it was before Lectern or this folder was in use, or
/// it is being recorded still.
func phoneRecorded(_ slots: [ClassSlot], _ scan: ClassScan, now: Date) -> [String: Bool] {
    let missed = Set(scan.missed.map(\.key))
    var out: [String: Bool] = [:]
    for s in slots where slotEnded(s, now: now) {
        if scan.recorded.contains(s.key) { out[s.key] = true } else if missed.contains(s.key) { out[s.key] = false }
    }
    return out
}

// MARK: when it is read

/// Reads the classes when a pass of the link asks for them and they aren't known. Everything on the main thread but the reading. With the link
/// off nobody asks, so nothing is read.
final class PhoneTimetableDesk: @unchecked Sendable {
    /// What is known. nil: nothing yet, or the last read failed.
    private(set) var times: PhoneClassTimes?
    /// The reminder is reading the calendar. It is asked again after that, and not twice at once.
    var waits = false
    /// A read has worked: the link may look.
    var onRead: () -> Void = {}
    /// After one that failed, the next at the earliest after this long.
    var pause: TimeInterval = 900

    private let read: () -> (() async throws -> PhoneClassTimes)?
    private let failed: (Error) -> Void
    private var turn = 0, reading = false, notBefore = Date.distantPast

    /// `read` says how to read what the classes come from now, or nil when there is nothing that could be read.
    init(read: @escaping () -> (() async throws -> PhoneClassTimes)?, failed: @escaping (Error) -> Void = { _ in }) { (self.read, self.failed) = (read, failed) }

    /// The class times are others now, or could not be read. What was known is not said any more.
    func outdated() {
        turn += 1
        (times, reading, notBefore) = (nil, false, .distantPast)
    }

    /// `lists`: the word lists as they are now. With other ones a calendar can have other classes.
    func current(lists: Date) -> PhoneClassTimes? {
        if let times, times.lists != lists { outdated() }
        if times == nil, !reading, !waits, notBefore <= Date() || notBefore.timeIntervalSinceNow > pause, let work = read() {
            reading = true
            let mine = turn
            Task.detached { [weak self] in
                let result: Result<PhoneClassTimes, Error>
                do { result = .success(try await work()) } catch { result = .failure(error) }
                DispatchQueue.main.async { self?.done(result, mine) }
            }
        }
        return times
    }

    private func done(_ result: Result<PhoneClassTimes, Error>, _ mine: Int) {
        guard mine == turn else { return }   // the source is another one since
        reading = false
        switch result {
        case .success(let t): times = t; onRead()
        case .failure(let e): notBefore = Date().addingTimeInterval(pause); failed(e)
        }
    }
}

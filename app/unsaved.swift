// Recordings on their way from the work folder to the Inbox. Each one has a ticket beside it from its first second, so
// that what a crash, a full disk or a disk that was unplugged left behind can still be saved under its own name.
import AppKit
import AVFoundation

/// What the file names of the work folder do not say about a recording.
struct RecordingTicket: Codable, Equatable {
    var name: String
    var startedAt: Date
    var event: String?          // a one-off, which has a folder of its own in the Inbox
    var slot: ClassSlot?
    var notThisClass = false    // New recording was chosen while a class was on
    var pid = getpid()
    var stopped = false         // it ended as it should, and only the way to the Inbox was closed
    var saved = false           // its readable copy is in the Inbox; the file itself cannot be opened
    // Not in the tickets of older versions, so these two can be missing.
    var saving: Bool?           // the Lectern with this pid is bringing it to the Inbox
    var goesTo: String?         // its place in the Inbox, written down just before its sound gets there
}

func ticketSidecar(for recording: URL) -> URL {
    recording.deletingPathExtension().appendingPathExtension("ticket.json")
}

func writeTicket(_ ticket: RecordingTicket, for recording: URL) {
    guard let data = try? JSONEncoder().encode(ticket) else { return }
    try? data.write(to: ticketSidecar(for: recording), options: .atomic)
}

func readTicket(for recording: URL) -> RecordingTicket? {
    (try? Data(contentsOf: ticketSidecar(for: recording))).flatMap { try? JSONDecoder().decode(RecordingTicket.self, from: $0) }
}

/// A recording in the work folder that is not in the Inbox.
struct UnsavedRecording: Equatable {
    let id: String              // the name of its files, without what follows
    let recording: URL          // the file its marks, class and slides are named after
    let startedAt: Date
    let seconds: Double         // 0 when macOS cannot open the sound
    let ticket: RecordingTicket?
}

/// What Today says about one of them.
struct UnsavedRow: Equatable {
    enum Action: String { case save = "Save", retry = "Try again", saving = "Saving…", show = "Show in Finder", trash = "Move to Trash" }
    let id: String
    let title: String
    let detail: String
    let action: Action
}

func soundSeconds(_ url: URL) -> Double {
    guard let audio = try? AVAudioFile(forReading: url), audio.fileFormat.sampleRate > 0 else { return 0 }
    return Double(audio.length) / audio.processingFormat.sampleRate
}

/// Another Lectern that still runs is recording into this file, or saving it.
func heldByAnotherLectern(_ ticket: RecordingTicket?) -> Bool {
    guard let ticket, !ticket.stopped || ticket.saving == true, ticket.pid != getpid() else { return false }
    var path = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(ticket.pid, &path, UInt32(path.count)) > 0 else { return false }
    return (String(cString: path) as NSString).lastPathComponent == (Bundle.main.executablePath as NSString?)?.lastPathComponent
}

/// Every recording in the work folder that is not in the Inbox. `running` is the one being recorded now.
func listUnsaved(except running: URL?) -> [UnsavedRecording] {
    let fm = FileManager.default, dir = lecternSupportDir
    return unsavedRecordings().compactMap { id in
        guard id != running?.deletingPathExtension().lastPathComponent else { return nil }
        let files = ["caf", "m4a"].map { dir.appendingPathComponent("\(id).\($0)") }
        // By the file that is there, not by a live copy that can be read: that one belongs to the m4a of system audio.
        let recording = files.first { soundSeconds($0) > 0 } ?? files.first { fm.fileExists(atPath: $0.path) } ?? files[1]
        let ticket = readTicket(for: recording)
        guard !heldByAnotherLectern(ticket) else { return nil }
        let present = fm.fileExists(atPath: recording.path) ? recording : liveCopy(of: recording)
        let made = (try? fm.attributesOfItem(atPath: present.path)[.creationDate]) as? Date
        return UnsavedRecording(id: id, recording: recording, startedAt: ticket?.startedAt ?? recordingStart(fromName: id + ".caf") ?? made ?? Date(),
                                seconds: soundSeconds(readableRecording(recording)), ticket: ticket)
    }.sorted { $0.startedAt < $1.startedAt }
}

/// A folder that is not there yet will be on the disk of the one it is made in.
func onSameVolume(_ a: URL, _ b: URL) -> Bool {
    func disk(_ url: URL) -> dev_t? {
        var url = url, info = stat()
        while stat(url.path, &info) != 0 {
            guard url.pathComponents.count > 1 else { return nil }
            url.deleteLastPathComponent()
        }
        return info.st_dev
    }
    return disk(a) == disk(b)
}

/// Only in a test: what lies under this path cannot be brought onto its disk.
var flushFailsInTest = env["LECTERN_TEST_FLUSH_FAILS"]

/// A file, or a folder with all that is in it, is on its disk when this returns, and not only in a cache. What it was copied from is
/// deleted after this, so a fault is thrown. Only a disk that doesn't know the strongest way is asked for the next one. This can take
/// a while: never on the main thread.
func flushToDisk(_ url: URL) throws {
    var isFolder: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
        for inside in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) { try flushToDisk(inside) }
    }
    try flushOne(url)
}

/// As above, but of a folder only the names in it.
private func flushOne(_ url: URL) throws {
    func fault(_ code: Int32) -> Error { POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    if let path = flushFailsInTest, url.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: path).resolvingSymlinksInPath().path) { throw fault(EIO) }
    let fd = open(url.path, O_RDONLY)
    guard fd >= 0 else { throw fault(errno) }
    defer { close(fd) }
    let ways: [() -> Int32] = [{ fcntl(fd, F_FULLFSYNC) }, { fsync(fd) }, { fsync_volume_np(fd, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) }]
    for way in ways {
        var result: Int32
        repeat { result = way() } while result == -1 && errno == EINTR
        if result == 0 { return }
        let code = result > 0 ? result : errno
        guard [ENOTSUP, EOPNOTSUPP, EINVAL, ENOTTY, ENOSYS].contains(code) else { throw fault(code) }
    }
    sync()
}

/// The names in a folder are on the disk, and its own name, which can be new as well.
func flushNames(in dir: URL) throws {
    try flushOne(dir)
    try flushOne(dir.deletingLastPathComponent())
}

/// Copy a file or a folder to another disk, and never over another one. It gets its name there when all of it has arrived, and when
/// this returns, both are on that disk. When it throws, nothing of it stays there. `part`: a hidden name in the same folder.
func copyToOtherDisk(_ from: URL, to dest: URL, part: URL) throws {
    let fm = FileManager.default
    do {
        try fm.copyItem(at: from, to: part)
        try flushToDisk(part)
        try fm.moveItem(at: part, to: dest)
    } catch {
        try? fm.removeItem(at: part)
        throw error
    }
    do { try flushNames(in: dest.deletingLastPathComponent()) } catch {
        try? fm.removeItem(at: dest)
        throw error
    }
}

/// Move a file and never over another one. On another disk it only gets its name there when all of it has arrived: the transcriber
/// takes what it finds in the Inbox. And it is only taken away here when it is on that disk, which can be pulled out at any time.
func moveWhole(_ from: URL, to dest: URL) throws {
    let fm = FileManager.default, dir = dest.deletingLastPathComponent()
    if onSameVolume(from, dir) { return try fm.moveItem(at: from, to: dest) }
    // One name for every try, so that the next one takes away what the last one left.
    let part = dir.appendingPathComponent(".\(from.lastPathComponent.prefix { $0 != "." }).part")
    try? fm.removeItem(at: part)
    try copyToOtherDisk(from, to: dest, part: part)
    try? fm.removeItem(at: from)
}

/// Where the m4a is made before it goes to the Inbox.
func savingCopy(of recording: URL) -> URL {
    recording.deletingPathExtension().appendingPathExtension("saving.m4a")
}

/// Only in a test: Lectern ends here as in a crash, in the middle of a save.
func crashInTest(_ step: String) {
    guard env["LECTERN_TEST_CRASH_AT"] == step else { return }
    kill(getpid(), SIGKILL)
    while true { pause() }   // not one line more
}

/// Names that a save has chosen and not reached yet. When Lectern is quit during a recording, two are saved at a time.
private enum ChosenNames {
    private static let lock = NSLock()
    private static var taken: Set<String> = []

    /// `stem`, with a number behind it when that name is taken.
    static func choose(_ stem: String, in dir: URL) -> URL {
        lock.withLock {
            var free = dir.appendingPathComponent(stem), n = 2
            // origin.json: a recording from the iPhone or iPad is on its way to that name.
            // wav: Lectern for Windows saved it in a folder that both use, when it could make no m4a.
            while taken.contains(free.path) || ["m4a", "caf", "wav", "origin.json"].contains(where: { FileManager.default.fileExists(atPath: "\(free.path).\($0)") }) {
                free = dir.appendingPathComponent("\(stem) (\(n))"); n += 1
            }
            taken.insert(free.path)
            return free
        }
    }
    static func free(_ name: URL) { lock.withLock { _ = taken.remove(name.path) } }
}

/// Put the sound of a recording into `dir` as `stem`, with a number behind it when that name is taken. An m4a, or the
/// sound as it was recorded when none can be made or `convert` is off. When this fails, the recording is where it was.
/// `goes` hears where, just before the sound goes there. `letGo` gets the sound as it was recorded once its m4a is in
/// place, and that place, and has to take it out of the work folder.
func fileRecording(_ recording: URL, as stem: String, in dir: URL, convert: Bool = true, goes: (URL) -> Void = { _ in },
                   letGo: (_ sound: URL, _ dest: URL) -> Void = { sound, _ in try? FileManager.default.removeItem(at: sound) }) throws -> URL {
    let fm = FileManager.default
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let sound = readableRecording(recording)
    func place(_ file: URL) throws -> URL {
        let name = ChosenNames.choose(stem, in: dir)
        defer { ChosenNames.free(name) }
        let dest = URL(fileURLWithPath: "\(name.path).\(file.pathExtension)")
        goes(dest)
        try moveWhole(file, to: dest)
        crashInTest("placed")
        return dest
    }
    if convert, sound.pathExtension.lowercased() == "caf" {
        let m4a = savingCopy(of: recording)
        do {
            try cafToM4a(sound, m4a)
            guard soundSeconds(m4a) > soundSeconds(sound) - 2 else { throw CocoaError(.fileWriteUnknown) }
            try flushToDisk(m4a)
            crashInTest("converted")
            let dest = try place(m4a)
            letGo(sound, dest)
            return dest
        } catch {
            try? fm.removeItem(at: m4a)   // what a full disk left of it
            if error is Conversions.Quitting { throw error }
        }
    }
    return try place(sound)
}

/// The place a recording already has in the Inbox, when its save was cut off after its sound got there. When the two are not the
/// same length, or one cannot be read, there is none, and it is saved again: twice is better than not at all.
func placeOfCutSave(_ recording: URL, _ ticket: RecordingTicket) -> URL? {
    guard let dest = ticket.goesTo.map({ URL(fileURLWithPath: $0) }) else { return nil }
    let there = soundSeconds(dest), sound = readableRecording(recording)
    return there > 0 && (!FileManager.default.fileExists(atPath: sound.path) || abs(there - soundSeconds(sound)) < 2) ? dest : nil
}

/// At launch: a save that was cut off after the sound had its place in the Inbox. What belongs beside it follows, and the
/// recording is not saved a second time. Gives those recordings. On another disk that place has to be made sure of before the
/// recording goes, which takes a while: that is left to the save which comes next.
func finishCutSaves() -> [URL] {
    let fm = FileManager.default, dir = lecternSupportDir, ending = ".ticket.json"
    return ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted().filter { $0.hasSuffix(ending) }.compactMap { name in
        let files = ["caf", "m4a"].map { dir.appendingPathComponent("\(name.dropLast(ending.count)).\($0)") }
        let recording = files.first { fm.fileExists(atPath: $0.path) } ?? files[fm.fileExists(atPath: liveCopy(of: files[1]).path) ? 1 : 0]
        guard var ticket = readTicket(for: recording), !ticket.saved, !heldByAnotherLectern(ticket), let dest = placeOfCutSave(recording, ticket) else { return nil }
        let sound = readableRecording(recording)
        guard !fm.fileExists(atPath: sound.path) || onSameVolume(sound, dest) else { return nil }
        let whole = moveRecordingSidecars(from: recording, to: dest)
        try? fm.removeItem(at: sound)
        (ticket.saving, ticket.goesTo) = (nil, nil)
        clearWorkFiles(of: recording, ticket: ticket, keeping: !whole)
        try? Data().write(to: readySidecar(for: dest))
        return recording
    }
}

/// `lecture.m4a` and ".slot.json" → `lecture.slot.json`, in the same folder.
func fileBeside(_ audio: URL, _ ending: String) -> URL {
    audio.deletingPathExtension().appendingPathExtension(String(ending.dropFirst()))
}

/// The marks, class, input and slides of a recording go where its sound went. False when some of it did not get there.
/// `move`: moveWhole, when this is not on the main thread.
func moveRecordingSidecars(from recording: URL, to dest: URL, by move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) -> Bool {
    var all = true
    for end in recorderFileEndings {
        let from = fileBeside(recording, end)
        guard FileManager.default.fileExists(atPath: from.path) else { continue }
        do { try move(from, fileBeside(dest, end)) } catch { all = false }
    }
    return moveSlideDecks(from: recording, to: dest, by: move) && all
}

/// What is left beside a recording that is in the Inbox. When the file itself is still there, because only its live copy
/// could be read, its ticket says so. `keeping` what did not get to the Inbox with it.
func clearWorkFiles(of recording: URL, ticket: RecordingTicket? = nil, keeping: Bool = false) {
    let fm = FileManager.default
    if !keeping {
        for end in recorderFileEndings {
            try? fm.removeItem(at: fileBeside(recording, end))
        }
        try? fm.removeItem(at: slidesSidecar(for: recording))
        try? fm.removeItem(at: slidesFolder(for: recording))
    }
    if var kept = ticket, fm.fileExists(atPath: recording.path) {
        kept.saved = true
        writeTicket(kept, for: recording)
    } else {
        try? fm.removeItem(at: ticketSidecar(for: recording))
    }
}

/// "52 min", "1 h 5 min", "40 s"
func lengthInWords(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    return s < 60 ? "\(s) s" : s < 3600 ? "\(s / 60) min" : "\(s / 3600) h" + (s / 60 % 60 > 0 ? " \(s / 60 % 60) min" : "")
}

// MARK: room on the disk

/// How long the disk of the work folder can take sound. A recording is written as it is heard, 96,000 bytes a second, and
/// becomes an m4a at the end, which needs its room before the sound goes. 200 MB stay for macOS and the draft.
func secondsThatFit(free: Int64 = freeDiskBytes(at: URL(fileURLWithPath: lecternSupportDir.path))) -> Double {
    free == .max ? .infinity : max(0, Double(free - 200_000_000) / 112_000)
}

enum RecordingRoom {
    static let soon: Double = 20 * 60

    /// What to say about it, when `needed` seconds are still to be recorded.
    static func warning(fits: Double, needed: Double) -> String? {
        if fits < 60 { return "This disk is full. Make room now, or the rest of the recording is lost." }
        if fits < soon { return "This disk is almost full: \(lengthInWords(fits)) of sound still fit. Make room, or the end of the recording is lost." }
        return fits < needed ? "Only \(lengthInWords(fits)) of sound fit on this disk. Make room if the recording takes longer." : nil
    }
}

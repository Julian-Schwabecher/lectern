// A recording from your iPhone or iPad on its way into the Inbox, and what has become of it since. See phone_link_types.swift.
//
// Which recording a file is stands beside it, in `<name>.origin.json`. The pipeline moves that file with the recording and copies
// it into the transcript as `origin`. So a recording is found again by its ticket and never by its name, which can be anyone's.
import Foundation

/// The same one for the same folder: it remembers what it has read.
func makePhoneShelf(root: URL) -> PhoneShelf {
    shelves.lock.lock(); defer { shelves.lock.unlock() }
    if let last = shelves.last, last.root == root { return last }
    let new = FolderShelf(root)
    shelves.last = new
    return new
}
private final class Shelves: @unchecked Sendable { let lock = NSLock(); var last: FolderShelf? }
private let shelves = Shelves()

/// Told on the main thread of each recording that `put` has put into the Inbox: its file name, and the recordings folder.
var phoneArrived: (String, URL) -> Void = { _, _ in }

/// Why the recordings folder did not take a recording, or could not be looked at, in a sentence for the person.
struct PhoneShelfError: LocalizedError, Equatable {
    var errorDescription: String?
    var full = false                // the disk is
    init(_ sentence: String, full: Bool = false) { errorDescription = sentence; self.full = full }
}

final class FolderShelf: PhoneShelf, @unchecked Sendable {
    let root: URL
    private let inbox: URL
    /// What is found is kept between two looks, and only one goes on at a time.
    private let lock = NSLock()
    private var kept: [String: Read] = [:]
    /// Called before each change `put` makes. The self-test fails there, or crashes.
    var beforeStep: (String) throws -> Void = { _ in }
    /// Thrown there, it leaves everything as a crash would.
    struct Crash: Error {}

    init(_ root: URL) {
        self.root = root
        inbox = root.appendingPathComponent("Inbox", isDirectory: true)
    }

    // MARK: whether there is room

    func closed(for bytes: Int64) -> String? {
        if let gone = unreachable() { return gone }
        // The Inbox can be made in a folder that is there. The folder itself never is: it would be an empty one in the place of
        // one that was moved, or of a disk.
        let into = isFolder(inbox) ? inbox : root
        if exists(inbox) && !isFolder(inbox) { return "In the recordings folder, a file is in the place of the Inbox." }
        if access(into.path, W_OK) != 0 { return "Lectern may not write into the recordings folder." }
        // Room for the recording, and 500 MB more for macOS and for the draft that is made of it.
        if freeDiskBytes(at: into) < max(0, bytes) + 500_000_000 {
            return "The disk with the recordings folder has no room for a recording of \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))."
        }
        return nil
    }

    private func unreachable() -> String? {
        if !diskIsConnected(root) { return "The disk with the recordings folder is not connected." }
        if !isFolder(root) { return "The recordings folder is not where it was." }
        do { _ = try names(in: root) } catch { return "macOS does not let Lectern look into the recordings folder." }
        return nil
    }

    // MARK: on the way

    /// Hidden, so neither the pipeline nor the app looks at it, and with the ending that iCloud Drive leaves alone: half a recording
    /// is nothing to send to other Macs.
    private static let hidden = ".lectern-phone-"
    private func hiddenName(_ ticket: PhoneTicket, _ what: String = "") throws -> String {
        guard let id = UUID(uuidString: ticket.id) else { throw PhoneShelfError("A recording in iCloud has a name that Lectern does not know.") }
        return "\(Self.hidden)\(id.uuidString)-\(ticket.attempt)\(what).nosync"
    }

    func place(for ticket: PhoneTicket) throws -> URL {
        let name = try hiddenName(ticket)
        try openInbox()
        return inbox.appendingPathComponent(name)
    }

    private func openInbox() throws {
        if let gone = unreachable() { throw PhoneShelfError(gone) }
        if !isFolder(inbox) { try makeFolder(inbox) }
    }

    /// Never with the folders above it: those are the recordings folder, which is gone then.
    private func makeFolder(_ url: URL) throws {
        if mkdir(Self.path(url.deletingLastPathComponent(), url.lastPathComponent.precomposedStringWithCanonicalMapping), 0o755) != 0,
           errno != EEXIST || !isFolder(url) { throw said(errno) }
    }

    func tidy(keeping: [PhoneTicket]) {
        lock.lock(); defer { lock.unlock() }
        let stay = keeping.compactMap { try? hiddenName($0) }
        guard unreachable() == nil else { return }
        for folder in [inbox] + ((try? folders(in: inbox)) ?? []) {
            for name in (try? names(in: folder)) ?? [] where name.hasPrefix(Self.hidden) && !stay.contains(name) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    // MARK: into the Inbox

    func put(_ audio: URL, _ recording: PhoneRecording) throws {
        lock.lock(); defer { lock.unlock() }
        let ticket = PhoneTicket(id: recording.id.uppercased(), attempt: recording.attempt)
        let part = try hiddenName(ticket, "-side")
        try openInbox()
        if try isHere(ticket) {
            for folder in [inbox] + (try folders(in: inbox)) { try flushed { try flushNames(in: folder) } }   // a crash can have come between the move and this
            return
        }
        var info = stat()
        guard lstat(audio.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw PhoneShelfError("The recording did not arrive on this Mac.") }
        guard Int64(info.st_size) == recording.size else { throw PhoneShelfError("The recording did not arrive whole.") }
        try clearHalf(of: ticket)

        var folder = inbox
        if let name = recording.inboxFolder.flatMap(Self.folderName), !exists(inbox.appendingPathComponent(name)) || isFolder(inbox.appendingPathComponent(name)) {
            folder = inbox.appendingPathComponent(name, isDirectory: true)
            try makeFolder(folder)
        }
        // From another disk it is copied first, also under a hidden name. Then only its name changes.
        var sound = audio
        let copy = folder.appendingPathComponent(try hiddenName(ticket, "-copy"))
        defer { if sound == copy { unlink(copy.path) } }
        if device(of: audio) != device(of: folder) {
            try? FileManager.default.removeItem(at: copy)
            sound = copy
            try beforeStep("copy")
            do { try FileManager.default.copyItem(at: audio, to: copy) } catch { throw said(error) }
            guard size(of: copy) == recording.size else { throw PhoneShelfError("The recording could not be copied to the Inbox whole.") }
        }
        chmod(sound.path, 0o644)
        try beforeStep("flush")
        try flushed { try flushToDisk(sound) }

        let sides = Self.sides(of: recording, ticket)
        let given = Self.audioName(recording.fileName), plain = Self.plainStem(recording)
        do {
            try put(sound, sides, named: given.stem ?? plain, given.ending, in: folder, part: part)
        } catch let e as PhoneShelfError where e == Self.nameRefused {   // letters that this disk does not take
            try put(sound, sides, named: plain, given.ending, in: folder, part: part)
        }
        // It has its name, so it is not taken back. But it counts as arrived, and goes from iCloud, only when that is on the disk too.
        try flushed { try flushNames(in: folder) }
        if sound == copy { unlink(audio.path) }
    }

    private static let nameRefused = PhoneShelfError("The disk does not take the name of this recording.")

    /// The side files, and then the recording, whose name is what the pipeline waits for. Whatever fails, none of them stays.
    private func put(_ sound: URL, _ sides: [(ending: String, data: Data)], named wanted: String, _ ending: String, in folder: URL, part: String) throws {
        var given: String?
        while true {
            let stem = try freeStem(wanted, in: folder, after: given)
            given = stem
            var made: [String] = []
            let temp = folder.appendingPathComponent(part)
            do {
                for side in sides {
                    try beforeStep("write \(side.ending)")
                    unlink(temp.path)
                    try write(side.data, to: temp)
                    let file = Self.path(folder, stem + side.ending)
                    try beforeStep("name \(side.ending)")
                    try moveNew(temp, to: file)
                    made.append(file)
                }
                try? flushNames(in: folder)
                try beforeStep("name audio")
                try moveNew(sound, to: Self.path(folder, "\(stem).\(ending)"))
                try? beforeStep("done")
                let root = root
                DispatchQueue.main.async { phoneArrived("\(stem).\(ending)", root) }
                return
            } catch is Crash {
                throw Crash()
            } catch {
                unlink(temp.path)
                for file in made.reversed() { unlink(file) }   // the ticket last: by it the others are known for what they are
                if error is NameTaken { continue }                  // another recording was faster
                throw error
            }
        }
    }

    private struct NameTaken: Error {}

    /// Not a URL's path: that has every accented letter as two, which is another spelling than the one asked for, and can be too long.
    private static func path(_ folder: URL, _ name: String) -> String { folder.path + "/" + name }

    /// A move that never replaces a file.
    private func moveNew(_ from: URL, to dest: String) throws {
        if renamex_np(from.path, dest, UInt32(RENAME_EXCL)) == 0 { return }
        var code = errno
        if code == ENOTSUP || code == EINVAL {   // a disk that has no such move
            var there = stat()
            if lstat(dest, &there) == 0 { throw NameTaken() }
            if rename(from.path, dest) == 0 { return }
            code = errno
        }
        if code == EEXIST { throw NameTaken() }
        if code == EILSEQ || code == ENAMETOOLONG || code == EINVAL { throw Self.nameRefused }
        throw said(code)
    }

    private func write(_ data: Data, to file: URL) throws {
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        if fd < 0 { throw said(errno) }
        defer { close(fd) }
        var done = 0
        try data.withUnsafeBytes { bytes in
            while done < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress! + done, bytes.count - done)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { throw said(n == 0 ? EIO : errno) }
                done += n
            }
        }
        if fcntl(fd, F_FULLFSYNC) != 0 && fsync(fd) != 0 { throw said(errno) }
    }

    private func flushed(_ work: () throws -> Void) throws {
        do { try work() } catch let e as POSIXError { throw said(e.code.rawValue) }
    }

    /// What a crash in the middle of `put` left of this ticket: side files, and no recording.
    private func clearHalf(of ticket: PhoneTicket) throws {
        for folder in [inbox] + (try folders(in: inbox)) {
            let list = try listing(folder)
            for side in list.sides where side.ticket == ticket && side.audio == nil {
                for ending in side.isOthers ? [Self.origin] : [MarksFile.ending, SlotFile.ending, Self.origin] { unlink(folder.appendingPathComponent(side.stem + ending).path) }
            }
            for name in list.names where name.hasPrefix(Self.hidden) && name.hasSuffix("-side.nosync") { unlink(folder.appendingPathComponent(name).path) }
        }
    }

    // MARK: names

    static let origin = OriginFile.ending

    /// ` (2)` after a class and any other title, and ` 2` after `Recording`: with that, the pipeline still knows it for a name that
    /// says nothing, and gives it a topic. Free is a name of which there is nothing at all, for the files of a recording are found
    /// by it. That goes for what a recording left in Failed as well, or it would be taken for this one's.
    private func freeStem(_ wanted: String, in folder: URL, after last: String?) throws -> String {
        func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }
        let failed = try listing(root.appendingPathComponent("Failed", isDirectory: true))
        let left = failed.names.filter { name in !failed.audio.contains { key(name).hasPrefix(key(Self.stem($0)) + ".") } }
        let taken = (try listing(folder).names + left).map(key)
        func free(_ stem: String) -> Bool { !taken.contains { $0.hasPrefix(key(stem) + ".") } }
        var base = wanted, first = 1, sayNothing = false
        if let m = wanted.range(of: #"^(\d{4}-\d\d-\d\d( \d\d\.\d\d)? )?(new )?recording( \d{1,4})?$"#, options: [.regularExpression, .caseInsensitive]) {
            sayNothing = true
            if let digits = wanted[m].range(of: #" \d+$"#, options: .regularExpression) {
                first = Int(wanted[digits].dropFirst()) ?? 1
                base = String(wanted[..<digits.lowerBound])
            }
        }
        var passed = last == nil   // the names up to the last one were found to be taken while we moved
        for n in first..<(first + 10_000) {
            let stem = n == first ? wanted : sayNothing ? "\(base) \(n)" : "\(base) (\(n))"
            if passed && free(stem) { return stem }
            if stem == last { passed = true }
        }
        throw PhoneShelfError("The Inbox has too many recordings with this name.")
    }

    private static func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }

    /// A name from iCloud, without what would make another path, a hidden file or an unreadable name of it.
    private static func cleaned(_ raw: String, longest: Int) -> String {
        var text = ""
        for scalar in String(String.UnicodeScalarView(raw.unicodeScalars.prefix(1000))).precomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar {
            case "/", "\\": text.unicodeScalars.append("-")
            case ":": text.unicodeScalars.append(".")
            case "\u{200E}", "\u{200F}", "\u{202A}"..."\u{202E}", "\u{2066}"..."\u{2069}", "\u{FEFF}": break   // they turn a name around
            default:
                switch scalar.properties.generalCategory {
                case .control, .lineSeparator, .paragraphSeparator: text.unicodeScalars.append(" ")
                case .unassigned, .privateUse, .surrogate: break
                default: text.unicodeScalars.append(scalar)
                }
            }
        }
        // As long as a name can be, there would be no room for the endings of its other files.
        while text.utf16.count > longest { text.removeLast() }
        while let c = text.first, c == "." || c.isWhitespace { text.removeFirst() }
        while let c = text.last, c.isWhitespace { text.removeLast() }
        // "x.fast" would have a transcript that everyone skips, and "x.slot" is another file of x.
        let ours = [".fast", ".slides", ".slot", ".marks", ".capture", ".origin", ".draft", ".draft-pending", ".lectern-import", ".notes",
                    ".otter", ".otter-summary", ".import", ".import-summary"]
        while let end = ours.first(where: { text.lowercased().hasSuffix($0) }) {
            text = String(text.dropLast(end.count)) + " " + end.dropFirst()
            while text.first?.isWhitespace == true { text.removeFirst() }
        }
        return text
    }

    /// The name without its ending, nil when nothing is left of it, and the ending. A file whose ending says nothing gets that of
    /// what the iPhone records: what is in it is found out by reading it.
    static func audioName(_ raw: String) -> (stem: String?, ending: String) {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines), ending = "m4a"
        if let dot = name.lastIndex(of: "."), recordingFileExts.contains(name[name.index(after: dot)...].lowercased()) {
            ending = name[name.index(after: dot)...].lowercased()
            name = String(name[..<dot])
        }
        let stem = cleaned(name, longest: 180)
        // "index.json" is the list of all transcripts.
        return (stem.isEmpty || stem.lowercased() == "index" ? nil : stem, ending)
    }

    static func folderName(_ raw: String) -> String? {
        var name = cleaned(raw, longest: 100)
        // A folder that is called like a file is not looked into.
        if isRecordingFile(URL(fileURLWithPath: name)) || name.lowercased().hasSuffix(".json"), let dot = name.lastIndex(of: ".") {
            name.replaceSubrange(dot...dot, with: " ")
        }
        return name.isEmpty ? nil : name
    }

    /// For a recording whose own name can't be used.
    private static func plainStem(_ r: PhoneRecording) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: r.timeZone) ?? .current
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return f.string(from: r.startedAt) + " Recording"
    }

    /// The ticket first: whatever a crash leaves is known by it. The class and the marks are written anew from what can be read of
    /// them, and one that can't be costs only itself.
    private static func sides(of r: PhoneRecording, _ ticket: PhoneTicket) -> [(ending: String, data: Data)] {
        func object(_ text: String?) -> [String: Any]? {
            guard let data = text?.data(using: .utf8), data.count < 2_000_000 else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        func json(_ value: Any) -> Data? { try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) }
        var out: [(ending: String, data: Data)] = []
        // The size too: after a crash, a recording of this Mac can have come to lie under the name that was meant for this one.
        if let data = json([OriginFile.Key.id: ticket.id, OriginFile.Key.attempt: ticket.attempt, OriginFile.Key.size: r.size] as [String: Any]) { out.append((origin, data)) }
        var slot: [String: String] = [:]
        for key in [SlotFile.Key.class, SlotFile.Key.course, SlotFile.Key.kind, SlotFile.Key.room, SlotFile.Key.scheduledStart] {
            guard let value = object(r.slot)?[key] as? String else { continue }
            // The class becomes a folder.
            let said = key == SlotFile.Key.class ? cleaned(value, longest: 100) : String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
            if !said.isEmpty { slot[key] = said }
        }
        if !slot.isEmpty, let data = json(slot) { out.append((SlotFile.ending, data)) }
        let marks = ((object(r.marks)?[MarksFile.Key.marks] as? [Any]) ?? []).prefix(5000).compactMap { mark -> [String: Any]? in
            guard let mark = mark as? [String: Any], let t = mark[MarksFile.MarksKey.t] as? Double, t.isFinite, t >= 0, t < 1_000_000, let label = mark[MarksFile.MarksKey.label] as? String else { return nil }
            let said = label.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return said.isEmpty ? nil : [MarksFile.MarksKey.t: t, MarksFile.MarksKey.label: String(said.prefix(200))]
        }
        if !marks.isEmpty, let data = json([MarksFile.Key.marks: marks]) { out.append((MarksFile.ending, data)) }
        return out
    }

    // MARK: what has become of it

    func has(_ ticket: PhoneTicket) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        return try isHere(PhoneTicket(id: ticket.id.uppercased(), attempt: ticket.attempt))
    }

    private func isHere(_ ticket: PhoneTicket) throws -> Bool {
        var unread = false
        for _ in 0..<2 {   // it can have moved from where we had yet to look to where we had looked
            let found = try look()
            if found.transcripts[ticket] != nil || found.held[ticket] != nil { return true }
            unread = found.unread
        }
        if unread { throw Self.notAll }
        return false
    }

    private static let notAll = PhoneShelfError("Some files in the recordings folder are still in iCloud or can't be read.")

    func progress(of tickets: [PhoneTicket]) throws -> [PhoneTicket: PhoneProgress] {
        lock.lock(); defer { lock.unlock() }
        var out: [PhoneTicket: PhoneProgress] = [:]
        if tickets.isEmpty { return out }
        for again in [false, true] {
            let found = try look()
            for asked in tickets where out[asked] == nil {
                let ticket = PhoneTicket(id: asked.id.uppercased(), attempt: asked.attempt)
                // A transcript counts for more than the recording: when one is made again, the one there is stays until then.
                if let t = found.transcripts[ticket] {
                    out[asked] = t.ready ? .final(json: t.json, path: t.path) : .draft(json: t.json, path: t.path)
                } else if let state = found.held[ticket], state != .nowhere {
                    out[asked] = state
                } else if again {
                    // Its transcript can be one of those that can't be read now.
                    if found.unread { throw Self.notAll }
                    out[asked] = .nowhere
                }
            }
            if out.count == Set(tickets).count { break }
        }
        return out
    }

    private struct Transcript {
        var json: URL, path: String, ready: Bool, alternate: Bool, changed: Double
        /// Of two with one ticket, because a recording was put in the Inbox a second time: a finished one before a draft, the
        /// clearer one before its alternate, and then the newest.
        func isBetter(than o: Transcript) -> Bool {
            if ready != o.ready { return ready }
            if alternate != o.alternate { return !alternate }
            return changed != o.changed ? changed > o.changed : path < o.path
        }
    }

    private struct Found {
        var transcripts: [PhoneTicket: Transcript] = [:]
        /// `nowhere` for a recording in Processed whose transcript is not there: somebody deleted that one.
        var held: [PhoneTicket: PhoneProgress] = [:]
        var unread = false
    }

    private func look() throws -> Found {
        if let gone = unreachable() { throw PhoneShelfError(gone) }
        var found = Found()
        let transcripts = root.appendingPathComponent("Transcripts", isDirectory: true)
        if !isFolder(inbox) && !isFolder(transcripts) { throw PhoneShelfError("The recordings folder has neither an Inbox nor transcripts.") }
        var seen = Set<String>()
        try read(transcripts, "", &found, &seen)
        kept = kept.filter { seen.contains($0.key) || !$0.key.hasPrefix(transcripts.path + "/") }

        // The Inbox before Failed and Processed, which is the way a recording goes.
        let places = try [inbox] + folders(in: inbox), waiting = try places.map(listing), job = drafting()
        let failed = try listing(root.appendingPathComponent("Failed", isDirectory: true))
        let processed = root.appendingPathComponent("Processed", isDirectory: true)
        let done = try ([processed] + folders(in: processed)).map(listing)
        found.unread = found.unread || (waiting + [failed] + done).contains { $0.unread }
        func inInbox(_ audio: String) -> PhoneProgress { job == audio.precomposedStringWithCanonicalMapping ? .transcribing : .waiting }

        for side in done.flatMap(\.sides) where side.audio != nil {
            // Between the move and the transcript there is a moment, and after a run that was stopped there, all the time until the next.
            found.held[side.ticket] = Date().timeIntervalSince1970 - side.changed < 60 || isBeingSaved(side) != nil ? .transcribing : .nowhere
        }
        for side in failed.sides {
            guard let audio = side.audio else { continue }
            found.held[side.ticket] = .failed(Self.reason(phoneFailedReason(audio)))
        }
        // The recording has moved, and its side files have not yet: after Try again they are in Failed until the next run fetches them,
        // and in Processed when somebody put it back by hand. A recording with a ticket of its own is another one.
        for side in (done + [failed]).flatMap(\.sides) where side.audio == nil && found.held[side.ticket] == nil {
            for (folder, place) in zip(waiting, places) {
                guard let audio = folder.audio.first(where: { Self.stem($0) == side.stem }), fits(audio, in: place, side.size), !folder.sides.contains(where: { $0.stem == side.stem }) else { continue }
                found.held[side.ticket] = inInbox(audio)
            }
            if found.held[side.ticket] == nil, let audio = isBeingSaved(side) { found.held[side.ticket] = inInbox(audio) }
        }
        for side in waiting.flatMap(\.sides) { if let audio = side.audio { found.held[side.ticket] = inInbox(audio) } }
        return found
    }

    /// The transcripts below a folder.
    private func read(_ folder: URL, _ path: String, _ found: inout Found, _ seen: inout Set<String>) throws {
        for raw in try names(in: folder) {
            let away = raw.hasPrefix(".") && raw.hasSuffix(".json.icloud"), name = away ? String(raw.dropFirst().dropLast(7)) : raw
            if name.hasPrefix(".") { continue }
            let file = folder.appendingPathComponent(name), below = path.isEmpty ? name : "\(path)/\(name)"
            guard name.hasSuffix(".json") else {
                var info = stat()
                if (name as NSString).pathExtension != "slides", lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { try read(file, below, &found, &seen) }
                continue
            }
            if name == "index.json" || ([".fast.json", ".slides.json", Self.origin] + recorderFileEndings).contains(where: name.hasSuffix) { continue }
            seen.insert(file.path)
            guard let read = contents(of: file, away: away) else {
                if exists(file) || away { found.unread = true }   // else it was renamed or deleted since
                continue
            }
            guard let ticket = read.ticket, read.isTranscript else { continue }
            let this = Transcript(json: file, path: below, ready: read.ready, alternate: read.alternate, changed: read.mark.changed)
            if found.transcripts[ticket].map({ this.isBetter(than: $0) }) ?? true { found.transcripts[ticket] = this }
        }
    }

    /// One folder with recordings: which they are, and whose side files are there.
    private struct Listing {
        /// `audio` is the recording it is about. One of another size has only its name: that is `isOthers`.
        struct Side { var ticket: PhoneTicket, stem: String, file: URL, audio: String?, changed: Double, size: Int64?, isOthers: Bool }
        var names: [String] = []    // as they would be with their contents here
        var audio: [String] = []
        var sides: [Side] = []
        var unread = false
    }

    private func listing(_ folder: URL) throws -> Listing {
        var out = Listing()
        var away = Set<String>(), sound: [String: String] = [:]
        for raw in try names(in: folder) {
            // ".Name.m4a.icloud" stands for a file whose contents are only in iCloud.
            let isAway = raw.hasPrefix(".") && raw.hasSuffix(".icloud"), name = isAway ? String(raw.dropFirst().dropLast(7)) : raw
            if isAway { away.insert(name) }
            out.names.append(name)
            if !name.hasPrefix("."), isRecordingFile(URL(fileURLWithPath: name)) {
                out.audio.append(name)
                sound[Self.stem(name)] = name
            }
        }
        for name in out.names where name.hasSuffix(Self.origin) && !name.hasPrefix(".") {
            let file = folder.appendingPathComponent(name), stem = String(name.dropLast(Self.origin.count))
            guard let read = contents(of: file, away: away.contains(name)) else {
                if exists(file) || away.contains(name) { out.unread = true }
                continue
            }
            guard let ticket = read.ticket else { continue }
            let isOthers = sound[stem].map { !fits($0, in: folder, read.size) } ?? false
            out.sides.append(.init(ticket: ticket, stem: stem, file: file, audio: isOthers ? nil : sound[stem], changed: read.mark.moved, size: read.size, isOthers: isOthers))
        }
        return out
    }

    /// Whether this can be the recording a side file is about. One whose contents are in iCloud under another name has no size to compare.
    private func fits(_ audio: String, in folder: URL, _ wanted: Int64?) -> Bool {
        guard let wanted, let has = size(of: folder.appendingPathComponent(audio)) else { return true }
        return has == wanted
    }

    // MARK: reading

    /// By what `stat` says a file has not changed. Its date alone does not tell: the pipeline keeps it.
    private struct Mark: Equatable {
        var node: UInt64, size: Int64, changed: Double, moved: Double, isAway: Bool
        init?(_ file: URL) {
            var s = stat()
            guard stat(file.path, &s) == 0 else { return nil }
            func seconds(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
            (node, size, changed, moved) = (UInt64(s.st_ino), Int64(s.st_size), seconds(s.st_mtimespec), seconds(s.st_ctimespec))
            isAway = s.st_flags & 0x4000_0000 != 0   // SF_DATALESS: iCloud has taken the contents away
        }
    }

    private struct Read {
        var mark: Mark, ticket: PhoneTicket? = nil, size: Int64? = nil, ready = false, alternate = false, isTranscript = false
    }

    private static let firstTicket = 1_798_588_800.0   // December 30, 2026

    /// The ticket in a side file or a transcript. nil when the file can't be read now; one that can and has no ticket says so. A
    /// lecture has megabytes of words, so each is read once, and only one with the word in it is taken apart.
    private func contents(of file: URL, away: Bool) -> Read? {
        guard let mark = Mark(file) else {
            if away { fetch(file) }
            return nil
        }
        if var known = kept[file.path] {
            if known.mark == mark { return known }
            if mark.isAway && known.mark.size == mark.size && known.mark.changed == mark.changed {
                known.mark = mark
                kept[file.path] = known
                return known
            }
        }
        if mark.isAway {
            // None of those from before there were tickets has one, and they need not all come back from iCloud to say so.
            if mark.changed < Self.firstTicket { return Read(mark: mark) }
            fetch(file)
            return nil
        }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        var read = Read(mark: mark)
        let isSide = file.path.hasSuffix(Self.origin)
        func whole() -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
        // Nearly all of a transcript is the times of its words, and nothing here needs them. `whole` for one that was moved this moment.
        if isSide || data.range(of: Data(#""origin""#.utf8)) != nil,
           let all = isSide ? whole() : transcriptJSON(file, without: ["words", "all_turns"]) ?? whole() {
            if let said = isSide ? all : all["origin"] as? [String: Any], let id = said[OriginFile.Key.id] as? String, let attempt = said[OriginFile.Key.attempt] as? Int {
                read.ticket = PhoneTicket(id: id.uppercased(), attempt: attempt)
                read.size = (said[OriginFile.Key.size] as? NSNumber)?.int64Value
            }
            read.isTranscript = all["turns"] is [Any]
            read.ready = all["ready"] as? Bool ?? false
            read.alternate = all["alternate_of"] is String
        }
        if Mark(file) == mark { kept[file.path] = read }
        return read
    }

    /// Asks iCloud Drive for a file, for the next look.
    private func fetch(_ file: URL) { try? FileManager.default.startDownloadingUbiquitousItem(at: file) }

    /// The recording the draft pass is on. Its file only counts while the pass runs. The lock is tried last, because trying it is taking it.
    private func drafting() -> String? {
        guard let job = readJob("meeting-transcriber.job"), job.kind == "draft", isRecordingFile(URL(fileURLWithPath: job.name)), fastLockHeld() else { return nil }
        return job.name.precomposedStringWithCanonicalMapping
    }

    /// Whether a save that moves this side file was stopped or is under way, and the name of the recording that moves with it, which
    /// is in the one place or in the other. One of another size only has its name. See save() in transcribe_meetings.py.
    private func isBeingSaved(_ about: Listing.Side) -> String? {
        let side = about.file
        let plans = cachesDir.appendingPathComponent("meeting-transcriber-saves")
        func same(_ path: String) -> Bool {
            let a = URL(fileURLWithPath: path).pathComponents.suffix(2), b = side.pathComponents.suffix(2)
            return a.elementsEqual(b) { $0.precomposedStringWithCanonicalMapping == $1.precomposedStringWithCanonicalMapping }
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: plans.path)) ?? [] {
            guard let text = try? String(contentsOf: plans.appendingPathComponent(name), encoding: .utf8) else { continue }
            let lines = text.components(separatedBy: "\n")
            guard lines.dropFirst().contains("ready"), !lines.contains("over"),
                  let plan = (try? JSONSerialization.jsonObject(with: Data(lines[0].utf8))) as? [String: Any], let moves = plan["moves"] as? [[Any]] else { continue }
            let paths = moves.map { $0.compactMap { $0 as? String } }
            guard paths.contains(where: { $0.contains(where: same) }) else { continue }
            for move in paths where move.count == 2 && isRecordingFile(URL(fileURLWithPath: move[1])) {
                guard let here = move.map({ URL(fileURLWithPath: $0) }).first(where: exists) else { continue }
                if fits(here.lastPathComponent, in: here.deletingLastPathComponent(), about.size) { return (move[0] as NSString).lastPathComponent }
            }
        }
        return nil
    }

    /// Why a recording failed, for someone who is not at the Mac. What a program said is for the log there.
    static func reason(_ raw: String) -> String {
        let low = raw.lowercased()
        if low.contains("no speech") || low.contains("nospeech") { return "No speech was found in this recording." }
        if low.contains("ffmpeg") { return "The recording could not be opened on the Mac." }
        if low.contains("was stopped after") { return "The Mac gave up on this recording because it took too long." }
        return "The recording could not be transcribed. On the Mac, Activity says why and can try again."
    }

    // MARK: files

    /// nil in no case: a folder that is not there is empty, and one that can't be listed is an error.
    private func names(in folder: URL) throws -> [String] {
        do { return try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch {
            if !exists(folder), exists(root) { return [] }
            throw PhoneShelfError("Lectern can't look into the recordings folder.")
        }
    }

    /// Those one level below, without hidden ones and slides.
    private func folders(in folder: URL) throws -> [URL] {
        try names(in: folder).filter { !$0.hasPrefix(".") && !$0.hasSuffix(".slides") && !isRecordingFile(URL(fileURLWithPath: $0)) && !$0.hasSuffix(".json") }
            .map { folder.appendingPathComponent($0, isDirectory: true) }.filter(isFolder)
    }

    private func isFolder(_ url: URL) -> Bool {
        var s = stat()
        return stat(url.path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR
    }

    private func exists(_ url: URL) -> Bool {
        var s = stat()
        return lstat(url.path, &s) == 0
    }

    private func size(of url: URL) -> Int64? {
        var s = stat()
        return lstat(url.path, &s) == 0 ? Int64(s.st_size) : nil
    }

    private func device(of url: URL) -> dev_t? {
        var s = stat()
        return stat(url.path, &s) == 0 ? s.st_dev : nil
    }

    private func said(_ code: Int32) -> PhoneShelfError {
        switch code {
        case ENOSPC, EDQUOT: return PhoneShelfError("The disk with the recordings folder is full.", full: true)
        case EACCES, EPERM, EROFS: return PhoneShelfError("Lectern may not write into the recordings folder.")
        case ENOENT, ENOTDIR, ENXIO, ENODEV: return PhoneShelfError(unreachable() ?? "The Inbox was moved while a recording arrived.")
        case EILSEQ, ENAMETOOLONG: return Self.nameRefused
        default: return PhoneShelfError("The recording could not be put into the Inbox: \(String(cString: strerror(code))).")
        }
    }

    private func said(_ error: Error) -> PhoneShelfError {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError { return said(ENOSPC) }
        let under = e.domain == NSPOSIXErrorDomain ? e : e.userInfo[NSUnderlyingErrorKey] as? NSError
        return said(under?.domain == NSPOSIXErrorDomain ? Int32(under?.code ?? 0) : EIO)
    }
}

// MARK: self-test

/// `--selftest-phone-inbox <folder>`. With a `do.json` in the folder it does what that says to the recordings folder in use and
/// writes the answers into `said.json`: so the test bed can have the pipeline at work in between.
func phoneInboxSelftest(_ folder: URL) -> Int32 {
    let fm = FileManager.default
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    if let data = try? Data(contentsOf: folder.appendingPathComponent("do.json")) { return phoneInboxOrders(data, folder) }
    var problems: [String] = []
    func check(_ what: String, _ ok: Bool) { if !ok { problems.append(what) } }
    var count = 0
    /// A recordings folder of its own for each question.
    func fresh() -> (root: URL, shelf: FolderShelf) {
        count += 1
        let root = folder.appendingPathComponent("\(count)/Meetings")
        try? fm.createDirectory(at: root.appendingPathComponent("Inbox"), withIntermediateDirectories: true)
        return (root, FolderShelf(root))
    }
    func files(_ dir: URL) -> [String] {
        (fm.enumerator(atPath: dir.path)?.compactMap { $0 as? String } ?? []).filter { !isDirectory(dir.appendingPathComponent($0)) }.sorted()
    }
    func isDirectory(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    func lines(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "nothing" }
    func write(_ text: String, _ root: URL, _ path: String) {
        let file = root.appendingPathComponent(path)
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: file)
    }
    let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
    func recording(_ name: String, id: String = id, attempt: Int = 1, in event: String? = nil, slot: String? = nil, marks: String? = nil, size: Int = 5) -> PhoneRecording {
        PhoneRecording(id: id, attempt: attempt, size: Int64(size), fileName: name, inboxFolder: event, slot: slot, marks: marks,
                       startedAt: Date(timeIntervalSince1970: 1_798_567_800), timeZone: "America/Toronto", duration: 1)   // 2026-12-29 13:10 there
    }
    func ticket(_ r: PhoneRecording) -> PhoneTicket { PhoneTicket(id: r.id, attempt: r.attempt) }
    /// As the engine does it: into the hidden place, and from there into the Inbox. Returns why it could not be done.
    @discardableResult
    func arrive(_ r: PhoneRecording, _ shelf: FolderShelf, _ text: String = "sound") -> String {
        do {
            let place = try shelf.place(for: ticket(r))
            try Data(text.utf8).write(to: place)
            try shelf.put(place, r)
            return ""
        } catch { return error is FolderShelf.Crash ? "crash" : error.localizedDescription }
    }
    func state(_ r: PhoneRecording, _ shelf: FolderShelf) -> String {
        do {
            guard let p = try shelf.progress(of: [ticket(r)])[ticket(r)] else { return "no answer" }
            switch p {
            case .waiting: return "waiting"
            case .transcribing: return "transcribing"
            case .draft(_, let path): return "draft \(path)"
            case .final(_, let path): return "final \(path)"
            case .failed(let why): return "failed \(why)"
            case .nowhere: return "nowhere"
            }
        } catch { return "error" }
    }
    let day = "2026-12-29 14.10"
    let slot = #"{"class":"Calculus","course":"MATH101","kind":"lecture","room":"BA 1130","scheduled_start":"2026-12-29T14:00:00-05:00"}"#
    let marks = #"{"marks":[{"t":1.5,"label":"deadline"}]}"#

    // Names
    for (given, want) in [("\(day) Calculus.m4a", "\(day) Calculus.m4a"), ("\(day) Calculus.WAV", "\(day) Calculus.wav"), ("../../\(day) x.m4a", "-..-\(day) x.m4a"),
                          ("/etc/passwd", "-etc-passwd.m4a"), (".hidden.m4a", "hidden.m4a"), ("...", "2026-12-29 13.10 Recording.m4a"), ("", "2026-12-29 13.10 Recording.m4a"),
                          (".m4a", "2026-12-29 13.10 Recording.m4a"), ("index.m4a", "2026-12-29 13.10 Recording.m4a"), ("x.slot.m4a", "x slot.m4a"), ("x.fast.m4a", "x fast.m4a"),
                          ("a\u{0}b\nc.m4a", "a b c.m4a"), ("a:b.m4a", "a.b.m4a"), ("\u{202E}a4m.exe", "a4m.exe.m4a"), ("Cafe\u{301}.m4a", "Caf\u{E9}.m4a"),
                          (String(repeating: "é", count: 400) + ".m4a", String(repeating: "é", count: 180) + ".m4a"), ("\(day) 微積分 🎓.m4a", "\(day) 微積分 🎓.m4a")] {
        let (root, shelf) = fresh()
        let said = arrive(recording(given), shelf), got = files(root).filter { !$0.hasSuffix(".json") }
        check("the name \(given.debugDescription.prefix(60)) becomes \(got) \(said)", got.map { Array($0.unicodeScalars) } == [Array("Inbox/\(want)".unicodeScalars)] && files(folder.appendingPathComponent("\(count)")).count == 2)
    }
    for (given, want) in [("One-off", "One-off/"), ("../../out", "-..-out/"), ("..", ""), (".hidden", "hidden/"), ("a/b", "a-b/"), ("", "")] {
        let (root, shelf) = fresh()
        arrive(recording("a.m4a", in: given), shelf)
        check("the folder \(given) becomes \(files(root))", files(root) == ["Inbox/\(want)a.m4a", "Inbox/\(want)a.origin.json"])
    }

    // Names that are taken
    do {
        let (root, shelf) = fresh()
        for (n, name) in ["Calculus", "Calculus", "calculus", "Recording", "Recording", "Recording", "Recording 2", "Meeting", "Meeting"].enumerated() {
            arrive(recording("\(day) \(name).m4a", id: UUID().uuidString, attempt: n + 1), shelf)
        }
        let got = files(root).filter { $0.hasSuffix(".m4a") }.map { $0.dropFirst("Inbox/\(day) ".count).dropLast(4) }
        check("numbers behind taken names: \(got)", got.sorted() == ["Calculus", "Calculus (2)", "Meeting", "Meeting (2)", "Recording", "Recording 2", "Recording 3", "Recording 4", "calculus (3)"])
        for (path, want) in [("Inbox/b.marks.json", "b (2)"), ("Inbox/.c.m4a.icloud", "c (2)"), ("Inbox/d.wav", "d (2)"), ("Failed/e.marks.json", "e (2)"), ("Failed/f.m4a", "f")] {
            write("{}", root, path)
            let r = recording("\(want.first!).m4a", id: UUID().uuidString)
            arrive(r, shelf)
            check("beside \(path) it is \(want)", files(root).contains("Inbox/\(want).m4a") && files(root).contains("Inbox/\(want).origin.json"))
        }
    }

    // What comes with it
    do {
        let (root, shelf) = fresh()
        check("it arrives", arrive(recording("\(day) Calculus.m4a", slot: slot, marks: marks), shelf).isEmpty)
        let stem = "Inbox/\(day) Calculus"
        check("with its side files: \(files(root))", files(root) == ["\(stem).m4a", "\(stem).marks.json", "\(stem).origin.json", "\(stem).slot.json"])
        check("the ticket", lines(root.appendingPathComponent("\(stem).origin.json")) .hasPrefix(#"{"attempt":1,"id":"\#(id)","size":"#))
        check("the class", lines(root.appendingPathComponent("\(stem).slot.json")) == slot)
        check("the marks: \(lines(root.appendingPathComponent("\(stem).marks.json")))", lines(root.appendingPathComponent("\(stem).marks.json")) == #"{"marks":[{"label":"deadline","t":1.5}]}"#)
        check("the same ticket is put once", arrive(recording("\(day) Calculus.m4a"), shelf).isEmpty && files(root).filter { $0.hasSuffix(".m4a") }.count == 1)
        check("sent again it is another one", arrive(recording("\(day) Calculus.m4a", attempt: 2), shelf).isEmpty && files(root).filter { $0.hasSuffix(".m4a") }.count == 2)
        shelf.tidy(keeping: [])
        check("nothing hidden stays", !files(root).contains { $0.contains("/.") })
    }
    for bad in ["{", "[]", "7", #"{"class": 7}"#, #"{"marks": "x"}"#, #"{"marks": [{"t": "soon"}, 4, {"t": 1e99, "label": "x"}]}"#, "\u{0}"] {
        let (root, shelf) = fresh()
        arrive(recording("a.m4a", slot: bad, marks: bad), shelf)
        check("\(bad) beside it costs only itself: \(files(root))", files(root) == ["Inbox/a.m4a", "Inbox/a.origin.json"])
    }
    do {
        let (root, shelf) = fresh()
        arrive(recording("a.m4a", slot: #"{"class": "../../x", "kind": "lecture"}"#), shelf)
        check("a class is no path", lines(root.appendingPathComponent("Inbox/a.slot.json")) == #"{"class":"-..-x","kind":"lecture"}"#)
        check("half a recording is refused", arrive(recording("b.m4a", attempt: 2, size: 50), shelf) == "The recording did not arrive whole." && !files(root).contains("Inbox/b.m4a"))
        check("so is one that is no UUID", (try? shelf.place(for: PhoneTicket(id: "../x", attempt: 1))) == nil)
        let link = folder.appendingPathComponent("link-\(count)")
        try? fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("Inbox/a.m4a"))
        check("and a link", (try? shelf.put(link, recording("c.m4a", attempt: 3))) == nil)
    }

    // Something breaks, or Lectern crashes, before each change. The recording is somewhere, whole, and the next try ends where an undisturbed one does.
    var steps: [String] = []
    let whole = recording("a.m4a", in: "One-off", slot: slot, marks: marks)
    let (calm, first) = fresh()
    first.beforeStep = { steps.append($0) }
    arrive(whole, first)
    let want = files(calm)
    check("steps: \(steps)", steps.count == 9 && want.count == 4)
    for crash in [true, false] {
        for n in steps.indices where crash || steps[n] != "done" {
            let (root, shelf) = fresh()
            var at = 0
            shelf.beforeStep = { _ in
                at += 1
                if at == n + 1 { if crash { throw FolderShelf.Crash() } else { throw PhoneShelfError("broken") } }
            }
            let said = arrive(whole, shelf), left = files(root)
            let how = "\(crash ? "crash" : "error") before \(steps[n])"
            check("\(how): it says so (\(said))", said == (crash ? (steps[n] == "done" ? "" : "crash") : "broken"))
            let sounds = left.filter { lines(root.appendingPathComponent($0)) == "sound" }
            check("\(how): the recording is there once: \(left)", sounds.count == 1)
            if !crash { check("\(how): nothing is in the Inbox: \(left)", left.allSatisfy { $0.contains("/.") }) }
            let next = FolderShelf(root)   // Lectern starts again
            check("\(how): it is \(steps[n] == "done" ? "waiting" : "nowhere")", state(whole, next) == (steps[n] == "done" ? "waiting" : "nowhere"))
            check("\(how): the next try", arrive(whole, next).isEmpty)
            next.tidy(keeping: [])
            check("\(how): ends as it should: \(files(root))", files(root) == want && state(whole, next) == "waiting")
        }
    }

    // A folder that goes away
    do {
        let (root, shelf) = fresh()
        check("there is room", shelf.closed(for: 5) == nil && shelf.closed(for: .max / 2) != nil)
        arrive(recording("a.m4a"), shelf)
        let place = try? shelf.place(for: PhoneTicket(id: id, attempt: 2))
        if let place { try? Data("sound".utf8).write(to: place) }
        let away = root.deletingLastPathComponent().appendingPathComponent("Away")
        try? fm.moveItem(at: root, to: away)
        check("a folder that is gone is said to be, and not made again", shelf.closed(for: 5) == "The recordings folder is not where it was."
              && (try? shelf.place(for: PhoneTicket(id: id, attempt: 2))) == nil && place.map { (try? shelf.put($0, recording("b.m4a", attempt: 2))) == nil } == true
              && state(recording("a.m4a"), shelf) == "error" && (try? shelf.has(PhoneTicket(id: id, attempt: 1))) == nil && !fm.fileExists(atPath: root.path))
        try? fm.moveItem(at: away, to: root)
        check("and back again it goes on", shelf.closed(for: 5) == nil && state(recording("a.m4a"), shelf) == "waiting" && (try? shelf.has(PhoneTicket(id: id, attempt: 2))) == false)
        try? fm.removeItem(at: root.appendingPathComponent("Inbox"))
        check("an Inbox that is gone is made", arrive(recording("b.m4a", attempt: 3), shelf).isEmpty)
        chmod(root.appendingPathComponent("Inbox").path, 0o555)
        check("a folder that is locked is closed", shelf.closed(for: 5) == "Lectern may not write into the recordings folder.")
        chmod(root.appendingPathComponent("Inbox").path, 0o000)
        check("one that can't be listed says nothing", state(recording("b.m4a", attempt: 3), shelf) == "error")
        chmod(root.appendingPathComponent("Inbox").path, 0o755)
        let far = FolderShelf(URL(fileURLWithPath: "/Volumes/\(UUID().uuidString)/Meetings"))
        check("a disk that is not connected", far.closed(for: 5) == "The disk with the recordings folder is not connected.")
    }

    // What has become of it
    do {
        let (root, shelf) = fresh()
        let r = recording("a.m4a"), side = #"{"id": "\#(id)", "attempt": 1}"#
        func lecture(_ more: String) -> String { #"{"source": "a.m4a", "origin": \#(side), \#(more), "turns": []}"# }
        check("never seen", state(r, shelf) == "nowhere" && (try? shelf.has(ticket(r))) == false)
        write("sound", root, "Failed/a (2).m4a"); write(side, root, "Failed/a (2).origin.json")
        check("failed: \(state(r, shelf))", state(r, shelf).hasPrefix("failed The recording could not be transcribed.") && (try? shelf.has(ticket(r))) == true)
        try? fm.moveItem(at: root.appendingPathComponent("Failed/a (2).m4a"), to: root.appendingPathComponent("Inbox/a (2).m4a"))
        check("after Try again it waits, and its side file is still in Failed", state(r, shelf) == "waiting" && (try? shelf.has(ticket(r))) == true)
        write(#"{"id": "\#(id)", "attempt": 9}"#, root, "Inbox/a (2).origin.json")
        check("unless the one in the Inbox is another one", state(r, shelf) == "nowhere" && (try? shelf.has(ticket(r))) == false)
        try? fm.removeItem(at: root.appendingPathComponent("Failed")); try? fm.removeItem(at: root.appendingPathComponent("Inbox/a (2).origin.json"))
        try? fm.removeItem(at: root.appendingPathComponent("Inbox/a (2).m4a"))
        // A crash left its side files, and then a recording of this Mac took the name.
        write("the Mac's own", root, "Inbox/a.m4a"); write(#"{"id": "\#(id)", "attempt": 1, "size": \#(r.size)}"#, root, "Inbox/a.origin.json")
        check("a recording of another size is not this one", state(r, shelf) == "nowhere" && (try? shelf.has(ticket(r))) == false)
        // The pipeline is just moving that one, and its side files went first.
        let saves = cachesDir.appendingPathComponent("meeting-transcriber-saves"), plan = saves.appendingPathComponent("selftest-\(getpid())")
        try? fm.createDirectory(at: root.appendingPathComponent("Processed"), withIntermediateDirectories: true)
        try? fm.moveItem(at: root.appendingPathComponent("Inbox/a.origin.json"), to: root.appendingPathComponent("Processed/a.origin.json"))
        try? fm.createDirectory(at: saves, withIntermediateDirectories: true)
        let moves = ["a.origin.json", "a.m4a"].map { [root.path + "/Inbox/" + $0, root.path + "/Processed/" + $0] }
        if let line = try? JSONSerialization.data(withJSONObject: ["parts": [String](), "moves": moves] as [String: Any]) {
            try? (String(decoding: line, as: UTF8.self) + "\nready\n").write(to: plan, atomically: true, encoding: .utf8)
        }
        check("nor while it is being moved", state(r, shelf) == "nowhere" && (try? shelf.has(ticket(r))) == false)
        try? Data(count: Int(r.size)).write(to: root.appendingPathComponent("Inbox/a.m4a"))
        check("and one of its size is", (try? shelf.has(ticket(r))) == true)
        try? fm.removeItem(at: plan); try? fm.removeItem(at: root.appendingPathComponent("Processed"))
        try? fm.removeItem(at: root.appendingPathComponent("Inbox/a.m4a")); try? fm.removeItem(at: root.appendingPathComponent("Inbox/a.origin.json"))
        write("sound", root, "Processed/Calculus/a.m4a"); write(side, root, "Processed/Calculus/a.origin.json")
        check("just moved to Processed, its transcript is about to come", state(r, shelf) == "transcribing")
        for (path, text) in [("a.fast.json", lecture(#""ready": true"#)), ("index.json", lecture(#""ready": true"#)), (".b.json", lecture(#""ready": true"#)), ("c.json", "{"),
                             ("d.json", #"{"turns": [{"text": "\"origin\""}], "ready": true}"#)] { write(text, root, "Transcripts/Calculus/" + path) }
        check("none of these is its transcript", state(r, shelf) == "transcribing")
        write(lecture(#""ready": false"#), root, "Transcripts/Calculus/a.json")
        check("a draft", state(r, shelf) == "draft Calculus/a.json")
        write(lecture(#""ready": true "#), root, "Transcripts/Calculus/a.json")   // as long as before
        check("that is finished", state(r, shelf) == "final Calculus/a.json")
        func spoken(_ words: String) -> String { #"{"origin": \#(side), "ready": true, "turns": [{"text": "x", "words": [\#(words)]}]}"# }
        for (words, want) in [(#"{"text": "origin", "origin": {"id": "x", "attempt": 7}}"#, "final Calculus/a.json"), (#"{"text": "é"}"#, "final Calculus/a.json"), (#"{"text": }"#, "transcribing")] {
            write(spoken(words), root, "Transcripts/Calculus/a.json")
            check("with the words \(words) it is \(state(r, shelf))", state(r, shelf) == want)
        }
        write(lecture(#""ready": true "#), root, "Transcripts/Calculus/a.json")
        write(lecture(#""ready": true, "status": "accurate""#), root, "Transcripts/b.json")
        utimes(root.appendingPathComponent("Transcripts/b.json").path, [timeval(tv_sec: 1000, tv_usec: 0), timeval(tv_sec: 1000, tv_usec: 0)])
        check("of two the newer one: \(state(r, shelf))", state(r, shelf) == "final Calculus/a.json")
        write(lecture(#""ready": false"#), root, "Transcripts/Calculus/a.json")
        check("and a finished one before a draft", state(r, shelf) == "final b.json")
        write("sound", root, "Inbox/a.m4a"); write(side, root, "Inbox/a.origin.json")
        check("also while it is made once more", state(r, shelf) == "final b.json")
        try? fm.removeItem(at: root.appendingPathComponent("Transcripts/b.json"))
        chmod(root.appendingPathComponent("Transcripts/Calculus").path, 0)
        check("a class that can't be listed says nothing", state(r, shelf) == "error")
        chmod(root.appendingPathComponent("Transcripts/Calculus").path, 0o755)
        let far = recording("z.m4a", attempt: 7)
        write("", root, "Transcripts/Calculus/.e.json.icloud")
        check("nor does a transcript that is only in iCloud, for one that is not found", state(far, shelf) == "error" && state(r, shelf) == "draft Calculus/a.json")
    }

    // A full disk, and one that is another disk than the place
    do {
        let image = folder.appendingPathComponent("small.dmg"), disk = folder.appendingPathComponent("Small")
        func hdiutil(_ arguments: String...) -> Bool {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = arguments + ["-quiet"]
            guard (try? p.run()) != nil else { return false }
            p.waitUntilExit()
            return p.terminationStatus == 0
        }
        try? fm.createDirectory(at: disk, withIntermediateDirectories: true)
        let mounted = hdiutil("create", "-size", "2m", "-fs", "HFS+", "-volname", "Small", image.path) && hdiutil("attach", "-nobrowse", "-mountpoint", disk.path, image.path)
        let root = disk.appendingPathComponent("Meetings"), shelf = FolderShelf(root), here = folder.appendingPathComponent("elsewhere.m4a")
        try? fm.createDirectory(at: root.appendingPathComponent("Inbox"), withIntermediateDirectories: true)
        try? Data("sound".utf8).write(to: here)
        let came = (try? shelf.put(here, recording("a.m4a"))) != nil
        check("from another disk: \(files(root))", mounted && came && files(root) == ["Inbox/a.m4a", "Inbox/a.origin.json"] && !fm.fileExists(atPath: here.path))
        try? Data("sound".utf8).write(to: here)
        let d = recording("d.m4a", attempt: 4)
        flushFailsInTest = disk.path
        let refused = (try? shelf.put(here, d)) == nil
        flushFailsInTest = nil
        check("what that disk does not take has not arrived, and comes again: \(files(root))", refused && fm.fileExists(atPath: here.path) && !files(root).contains("Inbox/d.m4a")
              && (try? shelf.put(here, d)) != nil && files(root).contains("Inbox/d.m4a"))
        for file in ["d.m4a", "d.origin.json"] { try? fm.removeItem(at: root.appendingPathComponent("Inbox/\(file)")) }
        try? Data(count: 3_000_000).write(to: here)
        var why = ""
        do { try shelf.put(here, recording("b.m4a", attempt: 2, size: 3_000_000)) } catch { why = error.localizedDescription }
        check("too large for it: \(why) \(files(root))", why == "The disk with the recordings folder is full." && files(root) == ["Inbox/a.m4a", "Inbox/a.origin.json"] && fm.fileExists(atPath: here.path))
        check("which is said before", shelf.closed(for: 3_000_000)?.contains("no room") == true)
        // Full once the recording itself is there, so that its side files are what does not fit.
        let r = recording("c.m4a", attempt: 3, slot: slot), place = try? shelf.place(for: ticket(r))
        if let place { try? Data("sound".utf8).write(to: place) }
        var block = 65_536
        if let fill = fopen(root.appendingPathComponent("fill").path, "w") {
            setvbuf(fill, nil, _IONBF, 0)
            while block >= 512 { if fwrite([UInt8](repeating: 1, count: block), 1, block, fill) < block { block /= 2 } }
            fclose(fill)
        }
        why = ""
        if let place { do { try shelf.put(place, r) } catch { why = error.localizedDescription } }
        check("no room for its side files: \(why) \(files(root))", why == "The disk with the recordings folder is full." && !files(root).contains { $0.hasPrefix("Inbox/c") } && place.map { fm.fileExists(atPath: $0.path) } == true)
        try? fm.removeItem(at: root.appendingPathComponent("fill"))
        check("and with room again it comes", place.map { (try? shelf.put($0, r)) != nil } == true && files(root).contains("Inbox/c.slot.json"))
        if mounted { _ = hdiutil("detach", "-force", disk.path) }
    }

    // Another recordings folder
    do {
        let (old, shelf) = fresh(), (new, other) = fresh()
        for (n, name) in ["a", "b", "c", "d"].enumerated() { arrive(recording("\(name).m4a", attempt: n + 1, in: name == "b" ? "One-off" : nil, marks: marks), shelf) }
        try? fm.createDirectory(at: old.appendingPathComponent("Failed"), withIntermediateDirectories: true)
        for end in ["m4a", "origin.json", "marks.json"] { try? fm.moveItem(at: old.appendingPathComponent("Inbox/c.\(end)"), to: old.appendingPathComponent("Failed/c.\(end)")) }
        for end in ["origin.json", "marks.json"] { try? fm.moveItem(at: old.appendingPathComponent("Inbox/d.\(end)"), to: old.appendingPathComponent("Failed/d.\(end)")) }   // Try again
        write("half", old, "Inbox/.lectern-phone-x")
        let left = takeAlong(from: old, to: new)
        let now = (1...4).map { state(recording("", attempt: $0), other) }
        check("they move with what belongs to them: \(now), \(files(old))", left == 0 && files(old).isEmpty && now[0] == "waiting" && now[1] == "waiting" && now[2].hasPrefix("failed") && now[3] == "waiting"
              && files(new).filter { $0.hasSuffix("marks.json") }.count == 4)
        arrive(recording("e.m4a", attempt: 5), shelf); arrive(recording("e.wav", attempt: 6), other)
        check("one whose files have the name of another's stays: \(files(old))", takeAlong(from: old, to: new) == 1 && files(old) == ["Inbox/e.m4a", "Inbox/e.origin.json"]
              && state(recording("", attempt: 6), other) == "waiting" && state(recording("", attempt: 5), other) == "nowhere")
    }

    // Hundreds of lectures
    do {
        let (root, shelf) = fresh()
        let words = String(repeating: #"{"text": "word", "start": 1.0, "end": 2.0},"#, count: 20_000)
        for n in 1...300 { write(#"{"id": "x", "origin": {"id": "\#(id)", "attempt": \#(n)}, "ready": true, "turns": [\#(words)0]}"#, root, "Transcripts/Calculus/\(n).json") }
        let begun = Date(), all = (1...300).map { PhoneTicket(id: id, attempt: $0) }
        let found = (try? shelf.progress(of: all))?.count, slow = Date().timeIntervalSince(begun), again = Date()
        for _ in 0..<10 { _ = try? shelf.progress(of: all) }
        let quick = Date().timeIntervalSince(again) / 10
        check("a lecture that has not changed is not read again: \(slow) s, then \(quick) s", found == 300 && quick < slow / 10)
        try? "\(slow) \(quick)".write(to: folder.appendingPathComponent("speed.txt"), atomically: true, encoding: .utf8)
        try? fm.removeItem(at: root)
    }

    print(problems.isEmpty ? "OK" : "FAILED: " + problems.joined(separator: "\n  "))
    return problems.isEmpty ? 0 : 1
}

/// `{"put": [{"audio": path, "recording": {…}}], "retry": [name in Failed], "progress": [{"id", "attempt"}]}`, in this order.
private func phoneInboxOrders(_ data: Data, _ folder: URL) -> Int32 {
    struct Orders: Decodable {
        struct Put: Decodable { var audio: String, recording: PhoneRecording }
        var put: [Put]?, retry: [String]?, progress: [PhoneTicket]?
    }
    do {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let orders = try decoder.decode(Orders.self, from: data), shelf = makePhoneShelf(root: meetingsDir)
        for one in orders.put ?? [] {
            let place = try shelf.place(for: PhoneTicket(id: one.recording.id, attempt: one.recording.attempt))
            try FileManager.default.copyItem(at: URL(fileURLWithPath: one.audio), to: place)
            try shelf.put(place, one.recording)
        }
        for name in orders.retry ?? [] {
            if let why = retryFailed(meetingsDir.appendingPathComponent("Failed/\(name)")) { throw PhoneShelfError(why) }
        }
        let tickets = orders.progress ?? [], found = try shelf.progress(of: tickets)
        let said = try tickets.map { ticket -> [Any] in
            var row: [Any]
            switch found[ticket] {
            case .waiting?: row = ["waiting", ""]
            case .transcribing?: row = ["transcribing", ""]
            case .draft(_, let path)?: row = ["draft", path]
            case .final(_, let path)?: row = ["final", path]
            case .failed(let why)?: row = ["failed", why]
            case .nowhere?: row = ["nowhere", ""]
            case nil: row = ["no answer", ""]
            }
            row.append(try shelf.has(ticket))
            return row
        }
        try JSONSerialization.data(withJSONObject: said).write(to: folder.appendingPathComponent("said.json"))
        return 0
    } catch {
        print("FAILED: \(error.localizedDescription)")
        return 1
    }
}

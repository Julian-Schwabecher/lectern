// The optional Lectern account: what is synced, as it is on this Mac. Lectures and word lists go through
// account_shelf.py, which stays running for a while; settings are handled here. See account_types.swift.
import Foundation
import CryptoKit

/// Where the shelf finds things. Closures where the value can change while the app runs.
struct ShelfPlace {
    var python: () -> String?
    var script: URL
    var environment: () -> [String: String]     // without MEETINGS_DIR, which comes from `meetings`
    var meetings: () -> URL
    var log: URL?                               // the helper's stderr is added to it
    var defaults: UserDefaults
    var namingFile: URL
    var trashItem: (URL) throws -> Void
    var scratch: URL?                           // goes with the shelf

    /// Where Lectern itself keeps things. `meetings`: another folder than the one in use, for an export.
    static func lectern(meetings: URL? = nil) -> ShelfPlace {
        // What the helper remembers is about one recordings folder. An export has a memory of its own, or each would take the other's.
        let own = meetings.map { _ in FileManager.default.temporaryDirectory.appendingPathComponent("lectern-export-\(UUID().uuidString)") }
        return ShelfPlace(
            python: { pipelinePython() },
            script: pipelineDir.appendingPathComponent("account_shelf.py"),
            environment: {
                var e = env
                e["PATH"] = pipelinePATH()
                e["LECTERN_SUPPORT"] = lecternSupportDir.path
                if let own {
                    for (name, folder) in [("LECTERN_SUPPORT", "support"), ("CACHES_DIR", "caches")] {
                        let folder = own.appendingPathComponent(folder)
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                        e[name] = folder.path
                    }
                }
                return e
            },
            meetings: { meetings ?? meetingsDir },
            log: logURL,
            defaults: .standard,
            namingFile: namingConfigURL(),
            trashItem: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
            scratch: own)
    }
}

final class LecternShelf: AccountShelf, @unchecked Sendable {
    /// Posted on the main queue after settings were written here, for the windows to read them again.
    static let settingsSynced = Notification.Name("LecternSettingsSynced")

    private let place: ShelfPlace
    var listLimit: TimeInterval = 900, limit: TimeInterval = 300   // the self-test shortens them
    /// Well under the time between two looks, so that Python's memory is not held from one to the next.
    var restsAfter: TimeInterval = 60
    private let helperLock = NSLock()
    private var helper: ShelfHelper?
    private var sent = 0
    private var rest: DispatchWorkItem?
    private let settingsLock = NSLock()

    init(_ place: ShelfPlace) { self.place = place }

    convenience init() { self.init(.lectern()) }

    deinit {
        helper?.end()
        if let scratch = place.scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// For the self-test.
    var helperPID: pid_t? {
        helperLock.lock(); defer { helperLock.unlock() }
        return helper?.pid
    }

    // MARK: AccountShelf

    func list() throws -> [AccountRef: String] {
        let answer: ShelfList = try ask("list", within: listLimit)
        discard(answer.to_trash)
        var all: [AccountRef: String] = [:]
        for thing in answer.things {
            guard thing.count == 3, let kind = AccountRef.Kind(rawValue: thing[0]), kind != .settings else { continue }
            all[AccountRef(kind: kind, id: thing[1])] = thing[2]
        }
        all[Self.settingsRef] = Self.stamp(settingsNow())
        return all
    }

    func read(_ ref: AccountRef) throws -> AccountItem? {
        if ref.kind == .settings {
            return ref == Self.settingsRef ? AccountItem(ref: ref, fields: settingsNow()) : nil
        }
        let answer: ShelfRead = try ask("read", ref: ref)
        return answer.item
    }

    func write(_ item: AccountItem, over: AccountItem?) throws -> Bool {
        if item.ref.kind == .settings { return try writeSettings(item, over: over) }
        let answer: ShelfDone = try ask("write", item: item, over: over)
        return answer.done
    }

    func keepBeside(_ item: AccountItem) throws -> AccountRef {
        if item.ref.kind == .settings { throw AccountError.other("Settings can't be kept twice.") }
        let answer: ShelfBeside = try ask("beside", item: item)
        return answer.ref
    }

    func trash(_ ref: AccountRef, over: AccountItem) throws -> Bool {
        if ref.kind == .settings { return false }
        let answer: ShelfTrashed = try ask("trash", ref: ref, over: over)
        discard(answer.to_trash)
        return answer.done
    }

    /// The command for the person: this lecture, or word list, goes to the Trash here and is to be deleted everywhere. `at`: its
    /// transcript JSON. When there is another one with the same id, only this one goes to the Trash.
    @discardableResult
    func deleteEverywhere(_ ref: AccountRef, at file: URL? = nil) throws -> Bool {
        guard ref.kind != .settings else { return false }
        let answer: ShelfTrashed = try ask("delete", ref: ref, path: file?.path)
        discard(answer.to_trash)
        return answer.done
    }

    func deletions() throws -> [AccountRef] {
        let answer: ShelfRefs = try ask("deletions")
        return answer.refs
    }

    func forget(_ deletion: AccountRef) throws {
        let _: ShelfNothing = try ask("forget", ref: deletion)
    }

    /// A folder that can't be moved stays, and the helper names it again next time.
    private func discard(_ folders: [String]) {
        for path in folders where path.hasPrefix("/") {
            try? place.trashItem(URL(fileURLWithPath: path, isDirectory: true))
        }
    }

    // MARK: the helper

    private func ask<Answer: Decodable>(_ op: String, ref: AccountRef? = nil, item: AccountItem? = nil, over: AccountItem? = nil, path: String? = nil,
                                        within: TimeInterval? = nil) throws -> Answer {
        helperLock.lock(); defer { helperLock.unlock() }
        let meetings = place.meetings().standardizedFileURL.path
        if let old = helper, old.meetings != meetings || !old.usable {
            old.end()
            helper = nil
        }
        let running = try helper ?? start(meetings)
        helper = running
        sent += 1
        defer { restLater() }
        do {
            var line = try JSONEncoder().encode(ShelfRequest(n: sent, op: op, ref: ref, item: item, over: over, path: path))
            line.append(10)
            let answer = try running.exchange(line, within: within ?? limit)
            let head = try JSONDecoder().decode(ShelfHead.self, from: answer)
            guard head.n == sent else { throw ShelfTrouble.nonsense }
            if let kind = head.error { throw Self.error(kind) }
            return try JSONDecoder().decode(Answer.self, from: answer)
        } catch let known as AccountError {
            throw known
        } catch {
            // What it would say next can't be trusted. The next call starts another.
            running.stop()
            helper = nil
            if case ShelfTrouble.slow = error { throw AccountError.other("Reading your lectures took too long.") }
            throw AccountError.other("The part of Lectern that reads your lectures stopped unexpectedly.")
        }
    }

    private func start(_ meetings: String) throws -> ShelfHelper {
        guard let python = place.python() else { throw AccountError.other(noPythonYet) }
        guard FileManager.default.fileExists(atPath: place.script.path) else {
            throw AccountError.other("A part of Lectern is missing. Install Lectern again.")
        }
        var environment = place.environment()
        environment["MEETINGS_DIR"] = meetings
        // It starts at each look when nothing was asked in between. quick_start.py keeps the compiled copies outside the signed app. Without
        // that file nothing may be written beside the script.
        let arguments = quickStart(place.script)
        environment["PYTHONDONTWRITEBYTECODE"] = arguments.count > 1 ? nil : "1"
        do {
            return try ShelfHelper(python: python, arguments: arguments, environment: environment, meetings: meetings, log: place.log)
        } catch {
            throw AccountError.other("The part of Lectern that reads your lectures could not be started.")
        }
    }

    /// Called with the lock held. The helper ends when nothing was asked of it for a while.
    private func restLater() {
        rest?.cancel()
        let last = sent
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.helperLock.lock(); defer { self.helperLock.unlock() }
            guard self.sent == last else { return }
            self.helper?.end()
            self.helper = nil
        }
        rest = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + restsAfter, execute: work)
    }

    private static func error(_ kind: String) -> AccountError {
        switch kind {
        case "damaged": return .damaged
        case "newer": return .newer
        case "busy": return .busy(30)
        case "unreachable": return .other("Lectern can't reach your recordings folder right now.")
        case "full": return .other("There is not enough free space for your lectures.")
        case "locked": return .other("Lectern is not allowed to change something in your recordings folder.")
        default: return .other("Something in your recordings folder could not be read or changed.")
        }
    }

    // MARK: settings

    private static let settingsRef = AccountRef(kind: .settings, id: "main")
    private static let plainNames = ["naming", "reminder", "reminderMinutes", "textSize", "contents", "speed"]
    private static let keptKey = "accountKept"
    /// The app's own settings. Its colours and icons are also held in memory, and change on the main thread only.
    private var live: Bool { place.defaults === UserDefaults.standard }

    private static func isSetting(_ name: String) -> Bool {
        if plainNames.contains(name) { return true }
        return ["colour:", "icon:"].contains { name.hasPrefix($0) && name.count > $0.count }
    }

    /// What a name that is not there stands for.
    private static func absent(_ name: String) -> String { name.hasPrefix("icon:") ? "null" : "" }

    private static func json(_ value: Any) -> String {
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// The same on every Mac: 15 and not 15.0, 1.25 and not 1.250000.
    private static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    private static func stamp(_ fields: [String: String]) -> String {
        var hash = SHA256()
        for name in fields.keys.sorted() {
            hash.update(data: Data("\(name)\u{0}\(fields[name]!)\u{0}".utf8))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private var colours: [String: Int] { place.defaults.dictionary(forKey: "classColours") as? [String: Int] ?? [:] }
    private var icons: [String: String] { place.defaults.dictionary(forKey: "classIcons") as? [String: String] ?? [:] }
    private static var knownIcons: Set<String> { Set(ClassIcons.groups.joined().map(\.symbol)) }

    /// A naming scheme as loadNamingScheme reads one, in the shape saveNamingScheme writes.
    private static func scheme(_ saved: [String: Any]?) -> [String: Any] {
        guard let saved else { return ["preset": "current"] }
        let preset = (saved["preset"] as? String).flatMap { id in namingPresets.contains { $0.0 == id } ? id : nil } ?? "current"
        guard preset == "custom" else { return ["preset": preset] }
        var seen = Set<String>()
        let tokens = (saved["tokens"] as? [String] ?? []).compactMap { id -> String? in
            if namingIsText(id) {
                let text = namingCleanText(namingTextValue(id))
                return text.isEmpty ? nil : namingTextToken(text)
            }
            guard namingTokenLabels.contains(where: { $0.0 == id }) else { return nil }
            if namingRepeatable.contains(id) { return id }
            return seen.insert(id).inserted ? id : nil
        }
        return ["preset": preset, "tokens": tokens.isEmpty ? ["date", "class", "content_2"] : tokens]
    }

    /// The settings as this Lectern has them.
    private func localSettings() -> [String: String] {
        let d = place.defaults, colours = self.colours, icons = self.icons, known = Self.knownIcons
        var fields: [String: String] = [:]
        for (cls, i) in colours where !cls.isEmpty && ClassColours.palette.indices.contains(i) {
            fields["colour:" + cls] = Self.json(ClassColours.palette[i].name)
        }
        for cls in Set(colours.keys).union(icons.keys) where !cls.isEmpty {
            fields["icon:" + cls] = icons[cls].flatMap { known.contains($0) ? Self.json($0) : nil } ?? "null"
        }
        let naming = (try? Data(contentsOf: place.namingFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        fields["naming"] = Self.json(Self.scheme(naming))
        // The fallbacks are those of registerLecternDefaults and ReaderPref.
        fields["reminder"] = (d.object(forKey: "reminderOn") == nil || d.bool(forKey: "reminderOn")) ? "true" : "false"
        fields["reminderMinutes"] = String(d.object(forKey: "reminderMinutes") == nil ? 10 : d.integer(forKey: "reminderMinutes"))
        let size = d.double(forKey: "transcriptSize")
        fields["textSize"] = Self.number(ReaderPref.sizes.contains(CGFloat(size)) ? size : 15)
        fields["contents"] = (d.object(forKey: "transcriptContents") as? Bool ?? true) ? "true" : "false"
        let speed = d.float(forKey: "playbackRate")
        fields["speed"] = Self.number(Double(ReaderPref.rates.contains(speed) ? speed : 1))
        return fields
    }

    private func settingsNow() -> [String: String] {
        settingsLock.lock(); defer { settingsLock.unlock() }
        return settingsWithKept()
    }

    /// With the values of a newer Lectern that this one can't use, as long as the person has not changed that setting here.
    private func settingsWithKept() -> [String: String] {
        var fields = localSettings()
        var kept = place.defaults.dictionary(forKey: Self.keptKey) as? [String: [String: String]] ?? [:]
        let before = kept.count
        for (name, entry) in kept {
            if Self.isSetting(name), let raw = entry["raw"], entry["was"] == fields[name] ?? Self.absent(name) {
                fields[name] = raw
            } else {
                kept[name] = nil
            }
        }
        if kept.count != before { place.defaults.set(kept, forKey: Self.keptKey) }
        return fields
    }

    private func writeSettings(_ item: AccountItem, over: AccountItem?) throws -> Bool {
        guard item.ref == Self.settingsRef else { return false }
        // On the main thread for the app's own, so that the person can't change anything between the look and the writing.
        let work = { () throws -> Bool in
            self.settingsLock.lock(); defer { self.settingsLock.unlock() }
            let now = self.settingsWithKept()
            if let over {
                if now != over.fields { return false }
            } else if item.fields.contains(where: { now[$0.key] != nil && now[$0.key] != $0.value }) {
                return false
            }
            var kept = self.place.defaults.dictionary(forKey: Self.keptKey) as? [String: [String: String]] ?? [:]
            // Sorted: the colours come before the icons.
            for name in item.fields.keys.sorted() where Self.isSetting(name) {
                let raw = item.fields[name]!
                guard raw != now[name],
                      let value = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed) else { continue }
                if try self.apply(name, value) {
                    kept[name] = nil
                } else {
                    // A class without a colour would take one when it is first shown, which would count as a change.
                    if name.hasPrefix("colour:") { self.giveColour(String(name.dropFirst("colour:".count))) }
                    kept[name] = ["raw": raw, "was": self.localSettings()[name] ?? Self.absent(name)]
                }
            }
            if kept.isEmpty { self.place.defaults.removeObject(forKey: Self.keptKey) }
            else { self.place.defaults.set(kept, forKey: Self.keptKey) }
            return true
        }
        let wrote: Bool
        do {
            wrote = live && !Thread.isMainThread ? try DispatchQueue.main.sync(execute: work) : try work()
        } catch {
            throw AccountError.other("Lectern could not save a setting.")
        }
        if wrote { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.settingsSynced, object: nil) } }
        return wrote
    }

    /// false: this Lectern can't use the value.
    private func apply(_ name: String, _ value: Any) throws -> Bool {
        let d = place.defaults
        let number = (value as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue }
        let flag = (value as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil }
        if name.hasPrefix("colour:") {
            guard let colour = value as? String, let i = ClassColours.palette.firstIndex(where: { $0.name == colour }) else { return false }
            setColour(String(name.dropFirst("colour:".count)), i)
            return true
        }
        if name.hasPrefix("icon:") {
            let symbol = value as? String
            guard value is NSNull || symbol.map(Self.knownIcons.contains) == true else { return false }
            let cls = String(name.dropFirst("icon:".count))
            if live {
                ClassIcons.set(cls, symbol)
            } else {
                var all = icons
                all[cls] = symbol
                d.set(all, forKey: "classIcons")
            }
            return true
        }
        switch name {
        case "naming":
            guard let object = value as? [String: Any], Self.json(Self.scheme(object)) == Self.json(object) else { return false }
            try FileManager.default.createDirectory(at: place.namingFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
                .write(to: place.namingFile, options: .atomic)
        case "reminder":
            guard let flag else { return false }
            d.set(flag, forKey: "reminderOn")
        case "reminderMinutes":
            guard let number, number == number.rounded(), (0...60).contains(number) else { return false }
            d.set(Int(number), forKey: "reminderMinutes")
        case "textSize":
            guard let number, ReaderPref.sizes.contains(CGFloat(number)) else { return false }
            d.set(number, forKey: "transcriptSize")
        case "contents":
            guard let flag else { return false }
            d.set(flag, forKey: "transcriptContents")
        case "speed":
            guard let number, ReaderPref.rates.contains(where: { Double($0) == number }) else { return false }
            d.set(Float(number), forKey: "playbackRate")
        default:
            return false
        }
        return true
    }

    private func setColour(_ cls: String, _ index: Int) {
        if live { ClassColours.set(cls, index); return }
        var all = colours
        all[cls] = index
        place.defaults.set(all, forKey: "classColours")
    }

    /// The least used colour, as ClassColours.index gives one.
    private func giveColour(_ cls: String) {
        if live { _ = ClassColours.index(cls); return }
        guard colours[cls] == nil else { return }
        var uses = [Int](repeating: 0, count: ClassColours.palette.count)
        for i in colours.values where uses.indices.contains(i) { uses[i] += 1 }
        setColour(cls, uses.firstIndex(of: uses.min()!)!)
    }
}

// MARK: - the helper's process and what goes over its pipes

private enum ShelfTrouble: Error { case gone, slow, nonsense }

/// One running account_shelf.py: a line of JSON to it, a line back. Used by one thread at a time.
private final class ShelfHelper {
    let meetings: String
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let ended = DispatchSemaphore(value: 0)
    private var closed = false

    var pid: pid_t { process.processIdentifier }

    init(python: String, arguments: [String], environment: [String: String], meetings: String, log: URL?) throws {
        self.meetings = meetings
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = arguments + ["--serve"]
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        let logFile = log.map { open($0.path, O_WRONLY | O_APPEND | O_CREAT, 0o644) } ?? -1
        process.standardError = logFile >= 0 ? FileHandle(fileDescriptor: logFile, closeOnDealloc: true) : FileHandle.nullDevice
        process.terminationHandler = { [ended] _ in ended.signal() }
        let to = input.fileHandleForWriting.fileDescriptor
        _ = fcntl(to, F_SETNOSIGPIPE, 1)        // a helper that died must not take the app with it
        _ = fcntl(to, F_SETFL, fcntl(to, F_GETFL) | O_NONBLOCK)
        try process.run()
    }

    /// Still there, and silent: anything to read before something was asked means it ended or talks out of turn.
    var usable: Bool { process.isRunning && !ready(output.fileHandleForReading.fileDescriptor, POLLIN, 0) }

    private func ready(_ fd: Int32, _ what: Int32, _ milliseconds: Int32) -> Bool {
        var wanted = pollfd(fd: fd, events: Int16(what), revents: 0)
        return poll(&wanted, 1, milliseconds) > 0
    }

    private func wait(_ fd: Int32, _ what: Int32, until deadline: UInt64) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline { throw ShelfTrouble.slow }
            if ready(fd, what, Int32(min((deadline - now) / 1_000_000 + 1, 60_000))) { return }
        }
    }

    func exchange(_ request: Data, within seconds: TimeInterval) throws -> Data {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1_000_000_000)
        let to = input.fileHandleForWriting.fileDescriptor, from = output.fileHandleForReading.fileDescriptor
        try request.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var done = 0
            while done < bytes.count {
                let n = Darwin.write(to, bytes.baseAddress! + done, bytes.count - done)
                if n > 0 { done += n }
                else if errno == EAGAIN { try wait(to, POLLOUT, until: deadline) }
                else if errno != EINTR { throw ShelfTrouble.gone }
            }
        }
        var answer = Data()
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            try wait(from, POLLIN, until: deadline)
            let n = chunk.withUnsafeMutableBytes { Darwin.read(from, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { throw ShelfTrouble.gone }
            // Only what has just come is searched, so a long answer is gone through once.
            if let newline = chunk[..<n].firstIndex(of: 10) {
                if newline != n - 1 { throw ShelfTrouble.nonsense }
                answer.append(contentsOf: chunk[..<newline])
                return answer
            }
            answer.append(contentsOf: chunk[..<n])
        }
    }

    /// Closing its input asks it to end.
    func end() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        if ended.wait(timeout: .now() + 2) == .timedOut { kill() }
    }

    /// At once. The helper may be killed at any moment.
    func stop() {
        guard !closed else { return }
        closed = true
        kill()
    }

    private func kill() {
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
        _ = ended.wait(timeout: .now() + 5)
    }
}

private struct ShelfRequest: Encodable {
    var n: Int
    var op: String
    var ref: AccountRef?
    var item: AccountItem?
    var over: AccountItem?
    var path: String?
    enum CodingKeys: String, CodingKey { case n, op = "do", ref, item, over, path }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(n, forKey: .n)
        try c.encode(op, forKey: .op)
        try c.encodeIfPresent(ref, forKey: .ref)
        try c.encodeIfPresent(item, forKey: .item)
        try c.encodeIfPresent(path, forKey: .path)
        if op == "write" || op == "trash" { try c.encode(over, forKey: .over) }   // null when there is none
    }
}

private struct ShelfHead: Decodable { var n: Int; var error: String? }
private struct ShelfList: Decodable { var things: [[String]]; var to_trash: [String] }
private struct ShelfDone: Decodable { var done: Bool }
private struct ShelfTrashed: Decodable { var done: Bool; var to_trash: [String] }
private struct ShelfBeside: Decodable { var ref: AccountRef }
private struct ShelfRefs: Decodable { var refs: [AccountRef] }
private struct ShelfNothing: Decodable {}
private struct ShelfRead: Decodable {
    var item: AccountItem?
    enum CodingKeys: CodingKey { case item }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // "item": null says there is none; an answer without it says nothing.
        item = try c.decodeNil(forKey: .item) ? nil : c.decode(AccountItem.self, forKey: .item)
    }
}

// MARK: - self-test

/// Everything stays in `folder`: its own recordings folders, support and caches folders, settings of its own, a trash of its own.
func accountShelfSelftest(_ folder: URL) -> Int32 {
    var failed = 0
    func check(_ what: String, _ ok: Bool) {
        if !ok { failed += 1; print("account shelf: " + what) }
    }
    func attempt(_ what: String, _ work: () throws -> Void) {
        do { try work() } catch { check("\(what) threw \(error)", false) }
    }
    func thrown(_ work: () throws -> Void) -> AccountError? {
        do { try work(); return nil } catch { return error as? AccountError }
    }
    let fm = FileManager.default
    let root = folder.standardizedFileURL.resolvingSymlinksInPath()
    func dir(_ name: String) -> URL {
        let url = root.appendingPathComponent(name)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    let support = dir("support"), caches = dir("caches"), fakeHome = dir("home"), trashed = dir("trash")
    var suites: [String] = []
    func settings(_ name: String) -> UserDefaults {
        let suite = "lectern-shelftest-\(name)-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }
    defer { for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) } }

    var trashedCount = 0
    func shelf(_ name: String, defaults: UserDefaults, script: URL, meetings: @escaping () -> URL,
               python: @escaping () -> String? = { pipelinePython() }) -> LecternShelf {
        LecternShelf(ShelfPlace(
            python: python,
            script: script,
            environment: {
                ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": fakeHome.path, "LECTERN_SUPPORT": support.path,
                 "CACHES_DIR": caches.path, "LANG": "en_US.UTF-8"]
            },
            meetings: meetings,
            log: root.appendingPathComponent("helper.log"),
            defaults: defaults,
            namingFile: root.appendingPathComponent("naming-\(name).json"),
            trashItem: { url in
                try fm.moveItem(at: url, to: trashed.appendingPathComponent("\(trashedCount)-\(url.lastPathComponent)"))
                trashedCount += 1
            }))
    }
    let main = AccountRef(kind: .settings, id: "main")
    // A helper that misbehaves on request; for the settings it only has nothing to list.
    let fake = root.appendingPathComponent("fake_shelf.py"), writes = root.appendingPathComponent("writes")
    try? fm.removeItem(at: writes)
    attempt("the fake helper") { try fakeShelfHelper.write(to: fake, atomically: true, encoding: .utf8) }

    // Settings.
    attempt("settings") {
        let a = settings("a"), b = settings("b")
        let shelfA = shelf("a", defaults: a, script: fake, meetings: { root })
        let shelfB = shelf("b", defaults: b, script: fake, meetings: { root })
        a.set(["Calculus": 0, "Biology": 1], forKey: "classColours")
        a.set(["Calculus": "function"], forKey: "classIcons")
        for (key, value) in ["micInputUID": "SECRET-mic", "hotkeyKeyCode": "SECRET-key", "menuBarIcon": "SECRET-bar",
                             "meetingsDir": "/Users/SECRET/Meetings", "canvasToken": "SECRET-token", "openaiKey": "SECRET-api"] {
            a.set(value, forKey: key)
        }
        a.set(false, forKey: "reminderOn")
        a.set(5, forKey: "reminderMinutes")
        a.set(18.0, forKey: "transcriptSize")
        a.set(false, forKey: "transcriptContents")
        a.set(Float(1.25), forKey: "playbackRate")
        try #"{"preset":"custom","tokens":["date","text: ","class"]}"#
            .write(to: root.appendingPathComponent("naming-a.json"), atomically: true, encoding: .utf8)

        var itemA = try shelfA.read(main)!
        let allowed: Set<String> = ["colour:Calculus", "colour:Biology", "icon:Calculus", "icon:Biology", "naming", "reminder",
                                    "reminderMinutes", "textSize", "contents", "speed"]
        check("settings hold exactly the allowed fields", Set(itemA.fields.keys) == allowed)
        check("no planted secret is among the settings", !itemA.fields.values.contains { $0.contains("SECRET") })
        check("settings have no text and rank 0", itemA.text == nil && itemA.rank == 0)
        check("values are written the same way everywhere",
              itemA.fields["textSize"] == "18" && itemA.fields["speed"] == "1.25" && itemA.fields["reminderMinutes"] == "5"
              && itemA.fields["reminder"] == "false" && itemA.fields["colour:Calculus"] == #""Blue""#
              && itemA.fields["icon:Biology"] == "null"
              && itemA.fields["naming"] == #"{"preset":"custom","tokens":["date","text: ","class"]}"#)

        let fresh = try shelfB.read(main)!
        check("defaults read as the app has them",
              fresh.fields == ["naming": #"{"preset":"current"}"#, "reminder": "true", "reminderMinutes": "10",
                               "textSize": "15", "contents": "true", "speed": "1"])
        check("over nothing, a different value is not overwritten", try !shelfB.write(itemA, over: nil))
        check("settings are written", try shelfB.write(itemA, over: fresh))
        check("settings travel unchanged", try shelfB.read(main)?.fields == itemA.fields)
        check("the stamp is the same for the same settings", try shelfA.list()[main] != nil && shelfA.list()[main] == shelfB.list()[main])
        check("no secret reached the other settings", (b.string(forKey: "micInputUID") ?? "").isEmpty && b.object(forKey: "canvasToken") == nil)

        let stale = try shelfB.read(main)!
        let stamp = try shelfB.list()[main]
        b.set(23.0, forKey: "transcriptSize")
        check("the stamp changes with a setting", try shelfB.list()[main] != stamp)
        var next = stale
        next.fields["speed"] = "2"
        check("a stale write is refused", try !shelfB.write(next, over: stale))
        check("a refused write changes nothing", b.float(forKey: "playbackRate") == 1.25)

        a.removeObject(forKey: "classIcons")
        itemA = try shelfA.read(main)!
        check("a removed icon is said", itemA.fields["icon:Calculus"] == "null")
        check("the removal is written", try shelfB.write(itemA, over: shelfB.read(main)))
        check("a removed icon travels", (b.dictionary(forKey: "classIcons") ?? [:]).isEmpty)

        var newer = try shelfB.read(main)!
        let sizeBefore = b.double(forKey: "transcriptSize")
        let future: [String: String] = [
            "colour:Calculus": #""Magenta""#, "colour:Physics": #""Magenta""#, "icon:Calculus": #""sparkle.future""#,
            "naming": #"{"preset":"future"}"#, "textSize": "99", "speed": "3", "reminderMinutes": "90", "contents": #""half""#]
        for (name, value) in future { newer.fields[name] = value }
        newer.fields["surprise"] = "1"
        newer.fields["micInputUID"] = #""theirs""#
        check("a newer Lectern's values are accepted", try shelfB.write(newer, over: shelfB.read(main)))
        let after = try shelfB.read(main)!.fields
        check("a newer value survives", future.allSatisfy { after[$0.key] == $0.value })
        check("unknown names are not stored",
              after["surprise"] == nil && b.object(forKey: "surprise") == nil && (b.string(forKey: "micInputUID") ?? "").isEmpty)
        check("an unusable value changes nothing here", b.double(forKey: "transcriptSize") == sizeBefore)
        b.set(16.0, forKey: "transcriptSize")
        let changed = try shelfB.read(main)!.fields
        check("a change by the person wins over a kept value", changed["textSize"] == "16" && changed["speed"] == "3")

        check("settings are not kept twice", thrown { _ = try shelfB.keepBeside(newer) } != nil)
        check("settings are not trashed", try !shelfB.trash(main, over: newer))
        check("settings are not deleted everywhere", try !shelfB.deleteEverywhere(main))
    }
    let empty = settings("empty")
    check("without Python it says so",
          thrown { _ = try shelf("p", defaults: empty, script: fake, meetings: { root }, python: { nil }).list() }
          == .other(noPythonYet))

    // The process handling.
    attempt("the process handling") {
        var meetings = dir("meetings-1")
        let s = shelf("fake", defaults: empty, script: fake, meetings: { meetings })
        defer { s.restsAfter = 0 }
        func ref(_ id: String) -> AccountRef { AccountRef(kind: .lecture, id: id) }
        func gone(_ pid: pid_t) -> Bool { kill(pid, 0) != 0 }
        _ = try s.list()
        let first = s.helperPID!
        _ = try s.list()
        check("the helper is used again", s.helperPID == first)
        kill(first, SIGKILL)
        usleep(500_000)
        _ = try s.list()
        check("a killed helper is started again", s.helperPID != first && gone(first))
        var second = s.helperPID!
        meetings = dir("meetings-2")
        _ = try s.list()
        check("another recordings folder, another helper", s.helperPID != second && gone(second))

        check("a helper's death is an error", thrown { _ = try s.write(AccountItem(ref: ref("die")), over: nil) } != nil)
        check("a write is not sent twice", (try? String(contentsOf: writes, encoding: .utf8)) == "die\n")
        check("after a death the next call works", try s.read(ref("none")) == nil)
        second = s.helperPID!
        check("nonsense is an error", thrown { _ = try s.read(ref("junk")) } != nil && gone(second))
        check("after nonsense the next call works", try s.read(ref("none")) == nil)
        check("busy is busy", thrown { _ = try s.read(ref("busy")) } == .busy(30))
        check("damaged is damaged", thrown { _ = try s.read(ref("damaged")) } == .damaged)
        check("newer is newer", thrown { _ = try s.read(ref("newer")) } == .newer)
        second = s.helperPID!
        check("other errors have a sentence", thrown { _ = try s.read(ref("locked")) }
              == .other("Lectern is not allowed to change something in your recordings folder.") && s.helperPID == second)

        s.limit = 1
        check("a slow helper is given up on", thrown { _ = try s.read(ref("slow")) } != nil && gone(second))
        s.limit = 300
        let start = Date()
        let big = try s.read(ref("big"))
        check("a 20 MB answer arrives whole", big?.text == Data(repeating: 65, count: 15_000_000))
        check("a 20 MB answer arrives fast", Date().timeIntervalSince(start) < 20)
        check("a 20 MB request goes through", try s.write(big!, over: big))

        s.restsAfter = 0.2
        _ = try s.list()
        second = s.helperPID!
        usleep(800_000)
        check("an idle helper ends", s.helperPID == nil && gone(second))
    }

    // Lectures and word lists, with the real helper.
    attempt("the real helper") {
        let script = pipelineDir.appendingPathComponent("account_shelf.py")
        let a = dir("A"), b = dir("B")
        for f in [a, b] {
            for name in ["Inbox", "Transcripts", "Processed", "Vocab", "Failed"] { _ = dir("\(f.lastPathComponent)/\(name)") }
        }
        let shelfA = shelf("A", defaults: empty, script: script, meetings: { a })
        let shelfB = shelf("B", defaults: empty, script: script, meetings: { b })

        let ref = AccountRef(kind: .lecture, id: UUID().uuidString.lowercased())
        let made = AccountItem(
            ref: ref, fields: ["name": #""2026-11-05 14.10 Calculus""#, "class": #""Calculus""#, "marks": #"[{"label":"Exam","t":2}]"#],
            text: Data(#"{"duration":4,"engine":"cohere","id":"\#(ref.id)","source":"calc.m4a","speakers":1,"turns":[{"end":4,"speaker":"Speaker 1","start":0,"text":"A limit."}]}"#.utf8),
            rank: 3)
        check("a new lecture is written", try shelfA.write(made, over: nil))
        check("it is listed", try shelfA.list()[ref] != nil)
        let inA = try shelfA.read(ref)
        check("it is read again", inA != nil)
        guard let inA else { return }
        check("it is written into the other folder", try shelfB.write(inA, over: nil))
        check("it reads the same there", try shelfB.read(ref) == inA)

        let compiled = cachesDir.appendingPathComponent("meeting-transcriber-python")
        check("it starts from a compiled copy in the caches",
              fm.enumerator(atPath: compiled.path)?.contains { ($0 as? String)?.contains("account_shelf.") == true } == true)
        check("nothing compiled is beside the script",
              try fm.contentsOfDirectory(atPath: pipelineDir.path).allSatisfy { $0 != "__pycache__" && !$0.hasSuffix(".pyc") })

        let pid = shelfA.helperPID!
        kill(pid, SIGKILL)
        usleep(500_000)
        check("a killed helper is started again", try shelfA.read(ref) == inA && shelfA.helperPID != pid)

        let lost = shelf("lost", defaults: empty, script: script, meetings: { root.appendingPathComponent("not-there") })
        check("a missing recordings folder throws", thrown { _ = try lost.list() } != nil)

        try "@folder: ~/School/SECRET\nNewton\nLeibniz\n"
            .write(to: a.appendingPathComponent("Vocab/Calculus.txt"), atomically: true, encoding: .utf8)
        let words = AccountRef(kind: .words, id: "Calculus")
        check("the word list is listed", try shelfA.list()[words] != nil)
        let list = try shelfA.read(words)
        let text = list?.text.map { String(decoding: $0, as: UTF8.self) } ?? ""
        check("a word list does not carry its folder", text.contains("Leibniz") && !text.contains("@folder") && !text.contains("SECRET"))

        let copy = try shelfB.read(ref)!
        let before = trashedCount
        check("a lecture goes to the trash", try shelfB.trash(ref, over: copy))
        check("one folder is in the trash", trashedCount == before + 1)
        check("and it is no longer there", try shelfB.read(ref) == nil)

        check("a lecture is deleted everywhere", try shelfA.deleteEverywhere(ref))
        check("the deletion is kept", try shelfA.deletions() == [ref])
        try shelfA.forget(ref)
        check("and forgotten", try shelfA.deletions().isEmpty)
    }

    print(failed == 0 ? "OK" : "NOT OK")
    return failed == 0 ? 0 : 1
}

private let fakeShelfHelper = #"""
import base64, json, os, sys, time

for line in sys.stdin:
    r = json.loads(line)
    a = {"n": r["n"]}
    ref = r.get("ref") or (r.get("item") or {}).get("ref") or {}
    what = ref.get("id")
    if r["do"] == "write" and what == "die":
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "writes"), "a") as f:
            f.write(what + "\n")
    if r["do"] == "list":
        a.update(things=[], to_trash=[])
    elif what == "die":
        os._exit(1)
    elif what == "junk":
        print("junk", flush=True)
        continue
    elif what == "slow":
        time.sleep(30)
    elif what in ("busy", "damaged", "newer", "locked"):
        a["error"] = what
    elif r["do"] == "write":
        a["done"] = True
    elif what == "big":
        a["item"] = {"format": 1, "ref": ref, "fields": {}, "rank": 0, "text": base64.b64encode(b"A" * 15000000).decode()}
    else:
        a["item"] = None
    print(json.dumps(a), flush=True)
"""#

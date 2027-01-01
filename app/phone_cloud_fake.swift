// An iCloud in a folder, for tests. See phone_link_types.swift.
//
//   account                      the id of the account that is signed in. Not there, or empty: nobody is
//   faults.json                  optional, what goes wrong (below)
//   calls.log                    one line for each call: its name, and the id it is about
//   lock                         held with flock while a call reads or writes. Another program that only adds whole files needs no lock
//   <account>/Lectern/           the zone. When the folder is not there, there is no zone
//     Recording/<UUID>.json      the fields as in the contract, without the audio: schema, attempt, size, fileName, inboxFolder, slot, marks,
//                                startedAt, timeZone, duration
//     Recording/<UUID>.audio     the audio. Write it before the .json
//     Result/<UUID>.json         attempt, state, path, message, updatedAt, mac, and version
//     Result/<UUID>.transcript   the transcript, when there is one
//     Mac/<id>.json              name, seenAt
//     Timetable/<id of the Mac>.json   schema, timetable (the JSON as a text)
//
// Dates are seconds since 1970. `version` is a number that is another one after each save: a save based on an older one is refused. Who
// writes a Result by hand gives it any other number. A .json appears by a rename, so nobody reads half of one.
//
// faults.json, all of them optional. They stay until the file is changed, but for lostAnswer:
//   {"offlineAfter": 3}              three more calls are answered, and none after them
//   {"lostAnswer": ["saveResult"]}   the next call of this name does its work, and the caller hears that there is no network. Once
//   {"partialDownload": 1000}        a download brings only this many bytes, and says nothing about it
//   {"breaksOff": ["<UUID>"]}        the download of this one ends without a network each time, and everything else works
//   {"cloudFull": true}              nothing can be saved, only deleted
//   {"busy": 90}                     every call is asked to come back in 90 seconds
//   {"fail": "notSetUp"}             every call fails with this: notSetUp, restricted, accountChanged, diskFull, offline
//   {"failOnly": {"saveTimetable": "offline"}}   only calls of this name fail, with one of those
//   {"keysReset": true}              the encrypted data was reset: no zone answers until makeZone, which deletes what was in it
// The calls: account, makeZone, contents, recording, result, download, saveResult, saveMac, saveTimetable, deleteRecording, deleteResult,
// deleteMac, deleteTimetable.
import CloudKit
import Foundation

final class PhoneCloudFake: PhoneCloud, @unchecked Sendable {
    let folder: URL
    /// Called with the name of each call before it is answered: what another device does at that moment.
    var before: (String) -> Void = { _ in }

    init(_ folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    struct Faults: Codable {
        var offlineAfter: Int?, lostAnswer: [String]?, partialDownload: Int?, breaksOff: [String]?, cloudFull: Bool?, busy: Double?, fail: String?
        var failOnly: [String: String]?, keysReset: Bool?
    }
    private struct Recording: Codable {
        var schema: Int?, attempt: Int, size: Int64, fileName: String, inboxFolder: String?, slot: String?, marks: String?
        var startedAt: Double, timeZone: String, duration: Double?
    }
    private struct Result: Codable {
        var attempt: Int, state: String, path: String?, message: String?, updatedAt: Double, mac: String?, version: Int
    }
    private struct Mac: Codable { var name: String, seenAt: Double }
    private struct Timetable: Codable { var schema: Int, timetable: String }

    var signedIn: String {
        get { ((try? String(contentsOf: folder.appendingPathComponent("account"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        set { try? Data(newValue.utf8).write(to: folder.appendingPathComponent("account"), options: .atomic) }
    }
    var faults: Faults {
        get { read(Faults.self, folder.appendingPathComponent("faults.json")) ?? Faults() }
        set { try? write(newValue, folder.appendingPathComponent("faults.json")) }
    }
    var calls: [String] { ((try? String(contentsOf: folder.appendingPathComponent("calls.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var zone: URL { folder.appendingPathComponent(signedIn).appendingPathComponent(PhoneLinkNames.zone) }

    private func file(_ type: String, _ name: String) -> URL { zone.appendingPathComponent(type).appendingPathComponent(name) }
    private func read<T: Decodable>(_ type: T.Type, _ url: URL) -> T? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) } }
    private func write<T: Encodable>(_ value: T, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    /// One call: written down, refused if a fault says so, and done alone.
    private func call<T>(_ name: String, _ about: String = "", saves: Bool = false, zone needsZone: Bool = true, _ work: () throws -> T) throws -> T {
        before(name)
        let lock = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        flock(lock, LOCK_EX)
        defer { close(lock) }
        let log = open(folder.appendingPathComponent("calls.log").path, O_CREAT | O_WRONLY | O_APPEND | O_CLOEXEC, 0o644)
        let line = Array((about.isEmpty ? name : name + " " + about).utf8) + [10]
        _ = Darwin.write(log, line, line.count)
        close(log)
        var f = faults
        if let left = f.offlineAfter {
            guard left > 0 else { throw PhoneCloudError.offline }
            f.offlineAfter = left - 1
            faults = f
        }
        if let s = f.busy { throw PhoneCloudError.busy(s) }
        switch f.failOnly?[name] ?? f.fail {
        case nil: break
        case "notSetUp": throw PhoneCloudError.notSetUp
        case "restricted": throw PhoneCloudError.restricted
        case "accountChanged": throw PhoneCloudError.accountChanged
        case "diskFull": throw PhoneCloudError.diskFull
        case "offline": throw PhoneCloudError.offline
        case "cloudFull": throw PhoneCloudError.cloudFull
        case "busy": throw PhoneCloudError.busy(300)
        default: throw PhoneCloudError.other(f.failOnly?[name] ?? f.fail ?? "")
        }
        if signedIn.isEmpty { throw PhoneCloudError.signedOut }
        if needsZone, f.keysReset == true { throw PhoneCloudError.zoneMissing }
        if needsZone, !FileManager.default.fileExists(atPath: zone.path) { throw PhoneCloudError.zoneMissing }
        if saves, f.cloudFull == true { throw PhoneCloudError.cloudFull }
        let answer: T
        do { answer = try work() } catch let e as PhoneCloudError { throw e } catch { throw PhoneCloudError.other(error.localizedDescription) }
        if let i = f.lostAnswer?.firstIndex(of: name) {
            f.lostAnswer?.remove(at: i)
            faults = f
            throw PhoneCloudError.offline
        }
        return answer
    }

    func account() async throws -> String { try call("account", zone: false) { signedIn } }
    func makeZone() async throws {
        try call("makeZone", zone: false) {
            if faults.keysReset == true {
                try? FileManager.default.removeItem(at: zone)
                faults.keysReset = nil
            }
            try FileManager.default.createDirectory(at: zone, withIntermediateDirectories: true)
        }
    }

    private func names(_ type: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: zone.appendingPathComponent(type).path)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)) }
    }
    private func readRecording(_ id: String) -> PhoneRecording? {
        guard UUID(uuidString: id)?.uuidString == id, let r = read(Recording.self, file("Recording", id + ".json")) else { return nil }
        return PhoneRecording(id: id, schema: r.schema ?? 1, attempt: r.attempt, size: r.size, fileName: r.fileName, inboxFolder: r.inboxFolder,
                              slot: r.slot, marks: r.marks, startedAt: Date(timeIntervalSince1970: r.startedAt), timeZone: r.timeZone, duration: r.duration)
    }
    private func readResult(_ id: String) -> PhoneResult? {
        guard let r = read(Result.self, file("Result", id + ".json")) else { return nil }
        return PhoneResult(recording: id, attempt: r.attempt, state: PhoneResult.State(rawValue: r.state) ?? .taken, transcript: nil, path: r.path,
                           message: r.message, updatedAt: Date(timeIntervalSince1970: r.updatedAt), mac: r.mac ?? "", version: Data(String(r.version).utf8))
    }

    func contents() async throws -> PhoneCloudContents {
        try call("contents") {
            var c = PhoneCloudContents()
            for id in names("Recording") { c.recordings[id] = readRecording(id) }
            for id in names("Result") { c.results[id] = readResult(id) }
            for id in names("Mac") {
                if let m = read(Mac.self, file("Mac", id + ".json")) { c.macs[id] = PhoneMac(id: id, name: m.name, seenAt: Date(timeIntervalSince1970: m.seenAt)) }
            }
            return c
        }
    }
    func recording(_ id: String) async throws -> PhoneRecording? { try call("recording", id) { readRecording(id) } }
    func result(_ recording: String) async throws -> PhoneResult? { try call("result", recording) { readResult(recording) } }

    func download(_ recording: PhoneRecording, to target: URL) async throws {
        try call("download", recording.id) {
            guard let now = readRecording(recording.id) else { throw PhoneCloudError.missing }
            guard now.attempt == recording.attempt else { throw PhoneCloudError.changed }
            guard !FileManager.default.fileExists(atPath: target.path) else { throw PhoneCloudError.other("There is a file already where the audio should go.") }
            if faults.breaksOff?.contains(recording.id) == true { throw PhoneCloudError.offline }
            var audio = try Data(contentsOf: file("Recording", recording.id + ".audio"))
            if let n = faults.partialDownload { audio = audio.prefix(n) }
            try audio.write(to: target)
        }
    }

    func save(_ result: PhoneResult) async throws -> PhoneResult {
        try call("saveResult", "\(result.recording) \(result.state.rawValue)", saves: true) {
            let url = file("Result", result.recording + ".json"), there = readResult(result.recording)
            if there == nil, result.version != nil { throw PhoneCloudError.missing }
            guard there?.version == result.version else { throw PhoneCloudError.changed }
            let version = (read(Result.self, url)?.version ?? Int.random(in: 1...1_000_000) * 1000) + 1
            let transcript = file("Result", result.recording + ".transcript")
            if let from = result.transcript {
                try Data(contentsOf: from).write(to: transcript, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: transcript)
            }
            try write(Result(attempt: result.attempt, state: result.state.rawValue, path: result.path, message: result.message,
                             updatedAt: result.updatedAt.timeIntervalSince1970, mac: result.mac, version: version), url)
            var saved = result
            saved.version = Data(String(version).utf8)
            return saved
        }
    }
    func save(_ mac: PhoneMac) async throws {
        try call("saveMac", mac.id, saves: true) { try write(Mac(name: mac.name, seenAt: mac.seenAt.timeIntervalSince1970), file("Mac", mac.id + ".json")) }
    }
    func save(_ timetable: PhoneTimetableRecord) async throws {
        try call("saveTimetable", timetable.mac, saves: true) {
            try write(Timetable(schema: PhoneTimetableRecord.schema, timetable: timetable.json), file("Timetable", timetable.mac + ".json"))
        }
    }

    func deleteRecording(_ id: String) async throws { try call("deleteRecording", id) { remove("Recording", id, "audio") } }
    func deleteResult(_ recording: String) async throws { try call("deleteResult", recording) { remove("Result", recording, "transcript") } }
    func deleteMac(_ id: String) async throws { try call("deleteMac", id) { remove("Mac", id, nil) } }
    func deleteTimetable(_ mac: String) async throws { try call("deleteTimetable", mac) { remove("Timetable", mac, nil) } }
    /// What the phone reads. nil when there is none.
    func timetable(_ mac: String) -> String? { read(Timetable.self, file("Timetable", mac + ".json"))?.timetable }
    private func remove(_ type: String, _ name: String, _ asset: String?) {
        try? FileManager.default.removeItem(at: file(type, name + ".json"))
        if let asset { try? FileManager.default.removeItem(at: file(type, name + "." + asset)) }
    }

    // MARK: what the phone does

    func phoneSends(_ id: String, attempt: Int = 1, audio: Data, name: String = "2026-12-29 14.10 Calculus.m4a", schema: Int = 1, size: Int64? = nil) {
        let url = file("Recording", id + ".audio")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? audio.write(to: url, options: .atomic)
        try? write(Recording(schema: schema, attempt: attempt, size: size ?? Int64(audio.count), fileName: name, inboxFolder: nil, slot: nil, marks: nil,
                             startedAt: 1_798_000_000, timeZone: "America/Toronto", duration: 60), file("Recording", id + ".json"))
    }
    func phoneDeletes(_ id: String) {
        remove("Recording", id, "audio")
        remove("Result", id, "transcript")
    }
    func deleteZone() { try? FileManager.default.removeItem(at: zone) }
}

/// A recordings folder for the tests of the engine: Inbox/<UUID>-<attempt>.m4a, and what a test says about its progress. The real one is in
/// phone_inbox.swift and has tests of its own.
final class PhoneShelfFake: PhoneShelf, @unchecked Sendable {
    let root: URL
    var shut: String?, away = false, says: [PhoneTicket: PhoneProgress] = [:], refuses = false

    init(_ root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("Inbox"), withIntermediateDirectories: true)
    }
    private struct Away: Error {}
    private func audio(_ t: PhoneTicket) -> URL { root.appendingPathComponent("Inbox/\(t.id)-\(t.attempt).m4a") }
    var audios: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Inbox").path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }

    func closed(for bytes: Int64) -> String? { away ? "The folder with your recordings can't be reached." : shut }
    func place(for ticket: PhoneTicket) throws -> URL {
        if away { throw Away() }
        return root.appendingPathComponent("Inbox/.arriving-\(ticket.id)-\(ticket.attempt)")
    }
    func put(_ file: URL, _ recording: PhoneRecording) throws {
        let t = PhoneTicket(id: recording.id, attempt: recording.attempt)
        if away || refuses { throw Away() }
        if try has(t) { return }
        try FileManager.default.moveItem(at: file, to: audio(t))
    }
    func has(_ ticket: PhoneTicket) throws -> Bool {
        if away { throw Away() }
        return FileManager.default.fileExists(atPath: audio(ticket).path)
    }
    func progress(of tickets: [PhoneTicket]) throws -> [PhoneTicket: PhoneProgress] {
        if away { throw Away() }
        return try Dictionary(uniqueKeysWithValues: tickets.map { ($0, try says[$0] ?? (has($0) ? .waiting : .nowhere)) })
    }
    func tidy(keeping: [PhoneTicket]) {
        let keep = Set(keeping.compactMap { try? place(for: $0).lastPathComponent }), inbox = root.appendingPathComponent("Inbox")
        for n in (try? FileManager.default.contentsOfDirectory(atPath: inbox.path)) ?? [] where n.hasPrefix(".arriving-") && !keep.contains(n) {
            try? FileManager.default.removeItem(at: inbox.appendingPathComponent(n))
        }
    }
}

// MARK: - the tests

/// `--selftest-phone-link <folder>`: the engine and the controller against an iCloud in that folder. One line for each check.
/// LECTERN_PHONE_PART=<name> runs one part of them.
/// With LECTERN_PHONE_FAKE=<an iCloud in a folder>: one pass with the real recordings folder (MEETINGS_DIR) and the memory in WORK_DIR, and the
/// status as JSON. LECTERN_PHONE_STOP=<a step of PhoneLinkEngine.steps> ends the process there, as a crash does.
func phoneLinkSelftest(_ folder: URL) -> Int32 {
    if let fake = env["LECTERN_PHONE_FAKE"], !fake.isEmpty { return phoneLinkOnePass(PhoneCloudFake(URL(fileURLWithPath: fake))) }
    let t = PhoneLinkTests(folder)
    let part = env["LECTERN_PHONE_PART"], run = t.parts.filter { part == nil || $0.0 == part }
    if run.isEmpty { print("No part has this name. There are: \(t.parts.map(\.0).joined(separator: " "))"); return 2 }
    run.forEach { $0.1() }
    print("\(t.count) checks, \(t.failed) failed")
    return t.failed == 0 ? 0 : 1
}

private func phoneLinkOnePass(_ cloud: PhoneCloudFake) -> Int32 {
    let stop = env["LECTERN_PHONE_STOP"]
    if let stop, !PhoneLinkEngine.steps.contains(stop) { print("No step has the name \(stop)."); return 2 }
    guard let meetings = env["MEETINGS_DIR"], env["WORK_DIR"] != nil else { print("MEETINGS_DIR and WORK_DIR have to be set."); return 2 }
    let engine = PhoneLinkEngine(cloud: cloud, shelf: makePhoneShelf(root: URL(fileURLWithPath: meetings)), folder: lecternSupportDir,
                                 mac: env["LECTERN_PHONE_MAC"] ?? "test-mac", name: "Test Mac", step: { if $0 == stop { _exit(9) } })
    guard case .success(let out) = phoneLinkWait({ try await engine.sync(now: true) }) else { return 1 }
    var said: [String: Any] = ["waiting": out.status.waiting, "note": out.status.note, "turnedOff": out.turnedOff, "checked": out.status.checked != nil]
    switch out.status.phase {
    case .unavailable(let s): said["phase"] = "unavailable"; said["sentence"] = s
    case .off: said["phase"] = "off"
    case .starting: said["phase"] = "starting"
    case .working: said["phase"] = "working"
    case .trouble(let s): said["phase"] = "trouble"; said["sentence"] = s
    }
    print(String(decoding: (try? JSONSerialization.data(withJSONObject: said, options: [.sortedKeys])) ?? Data(), as: UTF8.self))
    return 0
}

private final class PhoneLinkBox<T>: @unchecked Sendable { var value: T?; init() {} }
private func phoneLinkWait<T>(_ work: @escaping @Sendable () async throws -> T) -> Result<T, Error> {
    let done = DispatchSemaphore(value: 0), box = PhoneLinkBox<Result<T, Error>>()
    Task.detached {
        do { box.value = .success(try await work()) } catch { box.value = .failure(error) }
        done.signal()
    }
    done.wait()
    return box.value!
}

private final class PhoneLinkTests: @unchecked Sendable {
    struct Crash: Error {}
    /// One Mac with its folder and memory, and the iCloud it shares with others.
    final class World: @unchecked Sendable {
        let root: URL, cloud: PhoneCloudFake, shelf: PhoneShelfFake, memory: URL
        var id = "mac-a", now = Date(timeIntervalSince1970: 1_800_000_000)
        var hook: (String) throws -> Void = { _ in }
        var engine: PhoneLinkEngine!
        var timetable: PhoneTimetableDraft?   // nil: nothing is known of it
        init(_ root: URL, cloud: PhoneCloudFake? = nil, id: String = "mac-a") {
            (self.root, self.id) = (root, id)
            self.cloud = cloud ?? PhoneCloudFake(root.appendingPathComponent("cloud"))
            if cloud == nil { self.cloud.signedIn = "person" }
            shelf = PhoneShelfFake(root.appendingPathComponent("meetings"))
            memory = root.appendingPathComponent("memory")
            restart()
        }
        /// What a new start of the app is: only the files are left.
        func restart() {
            engine?.release()
            engine = PhoneLinkEngine(cloud: cloud, shelf: shelf, folder: memory, mac: id, name: "Mac", flushes: false, clock: { [unowned self] in now }, step: { [unowned self] in try hook($0) })
            engine.timetable = { [unowned self] in
                timetable?.made = now
                return timetable
            }
        }
        @discardableResult func sync(now: Bool = false) -> PhoneLinkEngine.Outcome? {
            let e = engine!
            return try? phoneLinkWait { try await e.sync(now: now) }.get()
        }
        func off() -> String? {
            let e = engine!
            return try? phoneLinkWait { try await e.turnOff() }.get()
        }
        var there: PhoneCloudContents {
            let c = cloud, f = c.faults, b = c.before
            c.before = { _ in }
            c.faults = .init()
            defer { c.faults = f; c.before = b }
            return (try? phoneLinkWait { try await c.contents() }.get()) ?? PhoneCloudContents()
        }
        func transcript(_ id: String) -> String? { try? String(contentsOf: cloud.zone.appendingPathComponent("Result/\(id).transcript"), encoding: .utf8) }
        func json(_ text: String, _ name: String = "t.json") -> URL {
            let u = root.appendingPathComponent(name)
            try? Data(text.utf8).write(to: u, options: .atomic)
            return u
        }
        func damage() { try? Data("{ \"mac\": ".utf8).write(to: memory.appendingPathComponent("phone-link.json")) }
        func trouble() -> String { if case .trouble(let s)? = sync()?.status.phase { return s } else { return "" } }
    }

    let folder: URL
    var count = 0, failed = 0, worlds = 0
    let a = "0B8E1F7A-3C55-4B0E-9C1D-111111111111", b = "0B8E1F7A-3C55-4B0E-9C1D-222222222222"
    let sound = Data((0..<5000).map { UInt8($0 % 251) }), sound2 = Data((0..<6000).map { UInt8($0 % 241) })
    init(_ folder: URL) { self.folder = folder }

    func world() -> World { worlds += 1; return World(folder.appendingPathComponent("world-\(worlds)")) }
    func ticket(_ id: String, _ attempt: Int = 1) -> PhoneTicket { PhoneTicket(id: id, attempt: attempt) }
    func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        count += 1
        if !ok { failed += 1 }
        print(ok ? "ok   \(what)" : "FAIL \(what): \(detail())")
    }
    func same<T: Equatable>(_ got: T, _ want: T, _ what: String) { check(got == want, what, "got \(got), not \(want)") }

    /// In parts, so that the test bed can run them side by side.
    var parts: [(String, () -> Void)] {
        [("arrives", { self.arrives(); self.twoMacs(); self.twoCopies(); self.notWhole(); self.breaksOff(); self.shut(); self.sentAgain(); self.newer() }),
         ("crashes", { self.crashes("") }), ("crashes-damaged", { self.crashes(" with its memory damaged") }), ("crashes-twice", { self.crashes(" and cut off there twice") }),
         ("network", { self.lostAnswers(); self.wentOffline() }),
         ("results", { self.progress(); self.deletedOnTheDevice(); self.zoneDeleted(); self.damaged() }),
         ("timetable", { self.timetable(); self.timetableFails(); self.timetableTooLarge(); self.timetableOfTwo() }), ("timetable-reads", { self.classLists(); self.classTimes(); self.desk() }),
         ("accounts", { self.accounts(); self.turnedOff() }), ("records", { self.records() }), ("controller", { self.controller() })]
    }

    func arrives() {
        let w = world()
        w.cloud.phoneSends(a, audio: sound)
        w.cloud.phoneSends(b, audio: sound2)   // with the same file name
        var arriving: [String] = []
        w.engine.onStatus = { if let n = $0.arriving { arriving.append(n) } }
        var order = true
        w.cloud.before = { [unowned w] in
            if $0 == "download" { order = order && w.there.results.values.contains { $0.state == .taken && $0.mac == "mac-a" } }
            if $0 == "deleteRecording" { order = order && !w.shelf.audios.isEmpty }
        }
        let out = w.sync()
        w.cloud.before = { _ in }
        same(w.shelf.audios, ["\(a)-1.m4a", "\(b)-1.m4a"], "two recordings with the same name both arrive")
        check(order, "a recording is claimed before it is fetched, and deleted after it is in the Inbox")
        same(w.there.recordings.count, 0, "what is in the Inbox is gone from iCloud")
        same(w.there.results.values.map(\.state), [.taken, .taken], "both are answered with taken")
        same(w.there.macs["mac-a"]?.name, "Mac", "this Mac is in iCloud")
        same(out?.status, PhoneLinkStatus(phase: .working, checked: w.now), "the status says that it works")
        same(arriving, ["2026-12-29 14.10 Calculus", "2026-12-29 14.10 Calculus"], "the status says what is arriving")
        let before = w.cloud.calls.count
        w.sync()
        same(Array(w.cloud.calls.dropFirst(before)), ["account", "contents"], "a pass with nothing to do asks twice and writes nothing")
        w.now += 23 * 3600; w.sync()
        same(w.cloud.calls.filter { $0.hasPrefix("saveMac") }.count, 1, "this Mac's record is not written again within a day")
        w.now += 2 * 3600; w.sync()
        same(w.cloud.calls.filter { $0.hasPrefix("saveMac") }.count, 2, "and is after a day")
    }

    /// What has to hold for the audio of a recording at every moment.
    func safe(_ w: World, _ id: String, _ audio: Data) -> Bool {
        if (try? Data(contentsOf: w.cloud.zone.appendingPathComponent("Recording/\(id).audio"))) == audio { return true }
        return w.shelf.audios.contains { $0.hasPrefix(id) && (try? Data(contentsOf: w.shelf.root.appendingPathComponent("Inbox/\($0)"))) == audio }
    }

    /// Cut off at the first step, then at the second, and so on until a pass gets through. After each, a new start has to get to the same end.
    func crashes(_ how: String) {
        var seen = Set<String>()
        let scenes: [(String, (World) -> Void, Int)] = [
            ("a new recording", { [self] in $0.cloud.phoneSends(a, audio: sound) }, 1),
            ("a recording that was sent again", { [self] w in
                w.cloud.phoneSends(a, audio: sound); w.sync()
                w.shelf.says[ticket(a)] = .final(json: w.json("{1}"), path: "t.json"); w.sync()
                w.cloud.phoneSends(a, attempt: 2, audio: sound)
            }, 2),
            ("a recording beside a zone that was deleted", { [self] w in
                w.cloud.phoneSends(b, audio: sound2); w.sync()
                w.cloud.deleteZone()
                w.cloud.phoneSends(a, audio: sound)
            }, 1),
            ("a zone that is missing", { [self] w in
                w.cloud.phoneSends(a, audio: sound); w.sync()
                w.cloud.deleteZone()
            }, 1),
        ]
        for (name, prepare, attempt) in scenes {
            do {
                var wrong: [String] = [], at = 0, through = false
                while !through, at < 80 {
                    let w = world()
                    w.timetable = classes(w)
                    prepare(w)
                    w.restart()
                    var last = ""
                    for _ in 0..<(how.hasSuffix("twice") ? 2 : 1) {
                        var n = 0
                        w.hook = { [unowned w] in
                            seen.insert($0); last = $0
                            if !self.safe(w, self.a, self.sound) { wrong.append("the audio was nowhere at \($0)") }
                            if n == at { throw Crash() }
                            n += 1
                        }
                        through = w.sync() != nil
                        w.restart()
                    }
                    w.hook = { _ in }
                    let zoneLostToo = how.contains("damaged") && name.contains("zone")   // then nothing says any more that there was something to send
                    if how.contains("damaged") { w.damage() }
                    w.sync(); w.sync()
                    let end = w.there
                    let copies = w.shelf.audios.filter { $0.hasPrefix(a) && $0.hasSuffix("-\(attempt).m4a") }.count
                    if copies != 1 || !end.recordings.isEmpty || !zoneLostToo && end.results[a].map({ "\($0.attempt) \($0.state) \($0.mac)" }) != "\(attempt) taken mac-a" || end.macs["mac-a"] == nil {
                        wrong.append("\(last): \(copies) copies, \(end.recordings.count) in iCloud, \(String(describing: end.results[a]))")
                    }
                    if w.cloud.timetable("mac-a") == nil { wrong.append("\(last): no timetable") }
                    at += 1
                }
                check(wrong.isEmpty && at > 3 && through, "\(name), cut off at each of its steps\(how), ends as one copy in the Inbox", "\(at) steps, \(wrong.prefix(3))")
            }
        }
        guard how.isEmpty else { return }
        // The rest of the steps: a transcript on its way back, and a claim that is taken back.
        var wrong: [String] = [], at = 0, through = false
        while !through, at < 40 {
            let w = world()
            w.cloud.phoneSends(a, audio: sound); w.sync()
            w.shelf.says[ticket(a)] = .draft(json: w.json("{draft}"), path: "Calculus/x.json")
            var n = 0
            w.hook = { seen.insert($0); if n == at { throw Crash() }; n += 1 }
            through = w.sync() != nil
            w.hook = { _ in }; w.restart(); w.sync(); w.sync()
            if w.there.results[a]?.state != .draft || w.transcript(a) != "{draft}" { wrong.append("\(at): \(String(describing: w.there.results[a]))") }
            at += 1
        }
        check(wrong.isEmpty && through, "a transcript that was cut off on its way is sent by the next pass", "\(wrong.prefix(3))")
        (wrong, at, through) = ([], 0, false)
        while !through, at < 40 {
            let w = world()
            w.cloud.phoneSends(a, audio: sound)
            w.hook = { if $0 == "download" { throw Crash() } }
            w.sync()
            w.cloud.deleteRecordingOnly(a)
            var n = 0
            w.hook = { seen.insert($0); if n == at { throw Crash() }; n += 1 }
            w.restart(); through = w.sync() != nil
            w.hook = { _ in }; w.restart(); w.sync()
            if !w.there.results.isEmpty || !w.shelf.audios.isEmpty { wrong.append("\(at)") }
            at += 1
        }
        check(wrong.isEmpty && through, "a recording that vanished before it was here is let go, and the claim is taken back", "\(wrong)")
        same(PhoneLinkEngine.steps.filter { !seen.contains($0) }, [], "every step was cut off")
    }

    func lostAnswers() {
        for call in ["account", "makeZone", "contents", "saveMac", "saveResult", "download", "result", "recording", "deleteRecording"] {
            let w = world()
            if call != "makeZone" { w.cloud.phoneSends(a, audio: sound) }
            w.cloud.faults = .init(lostAnswer: [call])
            w.sync()
            let lost = w.cloud.faults.lostAnswer == []
            if call == "makeZone" { w.cloud.phoneSends(a, audio: sound) }
            w.sync()
            check(lost && w.shelf.audios == ["\(a)-1.m4a"] && w.there.recordings.isEmpty && w.there.results[a]?.mac == "mac-a", "the answer to \(call) was lost, and the next pass goes on",
                  "\(lost) \(w.shelf.audios) \(w.there)")
        }
        let w = world()
        w.cloud.phoneSends(a, audio: sound); w.sync()
        w.shelf.says[ticket(a)] = .final(json: w.json("{f}"), path: "x.json")
        w.cloud.faults = .init(lostAnswer: ["saveResult"])
        w.sync(); w.sync()
        same(w.there.results[a]?.state, .final, "a transcript whose answer was lost is there")
        let n = w.cloud.calls.filter { $0.hasPrefix("saveResult") }.count
        w.sync()
        same(w.cloud.calls.filter { $0.hasPrefix("saveResult") }.count, n, "and is not sent for ever")
    }

    func wentOffline() {
        var wrong: [String] = [], n = 0, through = false
        while !through, n < 40 {
            let w = world()
            w.cloud.phoneSends(a, audio: sound)
            w.cloud.faults = .init(offlineAfter: n)
            let out = w.sync()
            through = out?.status.phase == .working
            let onlyThatOne = w.cloud.calls.last?.hasPrefix("download") == true   // put off, and no reason to look less often
            if !through, out?.status.phase != .trouble(PhoneLinkEngine.sentence(.offline)) || (out?.failed != true && !onlyThatOne) { wrong.append("\(n): \(String(describing: out))") }
            if !safe(w, a, sound) { wrong.append("\(n): the audio is gone") }
            w.cloud.faults = .init()
            w.sync()
            if w.shelf.audios != ["\(a)-1.m4a"] || !w.there.recordings.isEmpty || w.there.results[a]?.mac != "mac-a" { wrong.append("\(n): \(w.there)") }
            n += 1
        }
        check(wrong.isEmpty && n > 5 && through, "the network goes away after each call, and comes back", "\(wrong.prefix(3))")
        let w = world()
        w.cloud.faults = .init(busy: 90)
        let out = w.sync()
        check(out?.wait == 90 && out?.mustWait == true, "iCloud says how long to wait, and that is what is waited", "\(String(describing: out))")
        for (fault, error) in [("restricted", PhoneCloudError.restricted), ("notSetUp", .notSetUp), ("other thing", .other("other thing"))] {
            w.cloud.faults = .init(fail: fault)
            same(w.trouble(), PhoneLinkEngine.sentence(error), "\(fault) is said in a sentence")
        }
        let f = world()
        f.cloud.phoneSends(a, audio: sound)
        f.cloud.faults = .init(cloudFull: true)
        same(f.trouble(), PhoneLinkEngine.sentence(.cloudFull), "a full iCloud is said")
        check(f.shelf.audios.isEmpty && f.there.recordings.count == 1, "nothing is fetched that can't be claimed")
        f.cloud.faults = .init()
        f.sync()
        same(f.shelf.audios, ["\(a)-1.m4a"], "it goes on when there is room again")
    }

    func twoMacs() {
        let w = world(), other = World(folder.appendingPathComponent("world-other"), cloud: w.cloud, id: "mac-b")
        w.cloud.phoneSends(a, audio: sound)
        // The other Mac claims it between the look and the claim of this one.
        var once = true
        w.hook = { if $0 == "claim", once { once = false; other.sync() } }
        w.sync(); w.sync()
        check(w.shelf.audios.isEmpty && other.shelf.audios.count == 1 && w.there.results[a]?.mac == "mac-b", "two Macs at once: only the faster one gets it", "\(w.shelf.audios) \(other.shelf.audios)")
        // The same, while the other one is still fetching it. Its audio would come twice.
        let e = "0B8E1F7A-3C55-4B0E-9C1D-444444444444"
        w.cloud.phoneSends(e, audio: sound)
        other.hook = { if $0 == "download" { throw Crash() } }
        once = true
        w.sync()
        check(w.shelf.audios.isEmpty && w.there.recordings[e] != nil && w.there.results[e]?.mac == "mac-b", "nor does it fetch what the other one has just claimed", "\(w.shelf.audios)")
        other.hook = { _ in }
        other.sync()
        w.hook = { _ in }
        // One that the other Mac has claimed and does not have yet.
        w.cloud.phoneSends(b, audio: sound)
        other.hook = { if $0 == "download" { throw Crash() } }
        other.sync()
        let out = w.sync()
        check(w.shelf.audios.isEmpty && w.there.recordings.count == 1 && out?.status.waiting == 0, "what another Mac claimed is left alone", "\(w.shelf.audios)")
        // A Result without the name of a Mac is not ours either.
        let url = w.cloud.zone.appendingPathComponent("Result/\(b).json")
        try? Data(#"{"attempt": 1, "state": "taken", "updatedAt": 5, "version": 7}"#.utf8).write(to: url)
        w.sync()
        check(w.shelf.audios.isEmpty && w.there.recordings.count == 1, "nor is one that doesn't say whose it is")
        // A Mac that was made from the backup of this one: the same file, another id.
        let m = world(), clone = World(folder.appendingPathComponent("world-clone"), cloud: m.cloud, id: "mac-c")
        m.cloud.phoneSends(a, audio: sound)
        m.hook = { if $0 == "download" { throw Crash() } }
        m.sync()
        try? FileManager.default.createDirectory(at: clone.memory, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: m.memory.appendingPathComponent("phone-link.json"), to: clone.memory.appendingPathComponent("phone-link.json"))
        clone.sync()
        check(clone.shelf.audios.isEmpty && m.there.recordings.count == 1, "a Mac made from another one's backup does not take its claims")
        check(PhoneLinkMac.id(hardware: "1", home: "/a") != PhoneLinkMac.id(hardware: "2", home: "/a") && PhoneLinkMac.id(hardware: "1", home: "/a") != PhoneLinkMac.id(hardware: "1", home: "/b"),
              "another Mac, or another person on it, has another id")
        check(PhoneLinkMac.id == PhoneLinkMac.id && PhoneLinkMac.id.count == 32, "this Mac has an id")
    }

    func twoCopies() {
        let w = world()
        w.cloud.phoneSends(a, audio: sound)
        let second = PhoneLinkEngine(cloud: w.cloud, shelf: w.shelf, folder: w.memory, mac: "mac-a", name: "Mac")
        var said: PhoneLinkStatus.Phase?, calls: (Int, Int) = (0, 0)
        w.hook = { [unowned w] in
            guard $0 == "download" else { return }
            calls.0 = w.cloud.calls.count
            said = try? phoneLinkWait { try await second.sync() }.get().status.phase
            calls.1 = w.cloud.calls.count
        }
        w.sync()
        check(said == .trouble(PhoneLinkEngine.otherCopy) && calls.0 == calls.1, "a second running copy does nothing and says why", "\(String(describing: said))")
        same(w.shelf.audios, ["\(a)-1.m4a"], "and the first one is not disturbed")
    }

    /// The first one keeps breaking off. The others and the answers don't wait for it.
    func breaksOff() {
        let w = world()
        w.cloud.phoneSends(a, audio: sound)
        w.cloud.phoneSends(b, audio: sound2)
        w.cloud.faults = .init(breaksOff: [a])
        check(w.trouble().contains("can't be reached") && w.shelf.audios == ["\(b)-1.m4a"] && w.there.recordings.count == 1, "one that breaks off does not hold up the next one", "\(w.shelf.audios)")
        w.shelf.says[PhoneTicket(id: b, attempt: 1)] = .transcribing
        w.sync()
        same(w.there.results[b]?.state, .transcribing, "nor the answers")
        w.cloud.faults = .init()
        w.now += 1000; w.sync()
        same(w.shelf.audios, ["\(a)-1.m4a", "\(b)-1.m4a"], "and it arrives when the network holds")
    }

    func notWhole() {
        let w = world()
        w.cloud.phoneSends(a, audio: sound)
        w.cloud.faults = .init(partialDownload: 1000)
        check(w.trouble().contains("did not arrive whole") && w.shelf.audios.isEmpty && w.there.recordings.count == 1, "half a recording does not go into the Inbox, and stays in iCloud")
        _ = w.trouble()
        let n = w.cloud.calls.filter { $0.hasPrefix("download") }.count
        check(w.trouble().contains("did not arrive whole") && w.cloud.calls.filter { $0.hasPrefix("download") }.count == n && n == 2, "it is not fetched again and again without a pause", "\(n)")
        w.cloud.faults = .init()
        w.now += 300; w.sync()
        same(w.shelf.audios, ["\(a)-1.m4a"], "it arrives later")
        w.cloud.phoneSends(b, audio: sound)
        w.shelf.refuses = true
        check(w.trouble().contains("could not be put into the Inbox") && w.there.recordings.count == 1, "a folder that refuses a recording loses nothing")
        w.shelf.refuses = false
        w.sync()
        same(w.shelf.audios.count, 2, "and gets it the next time")
    }

    func shut() {
        // Cut off right after the audio was put into the Inbox, and then the disk is full.
        let p = world()
        p.cloud.phoneSends(a, audio: sound)
        p.hook = { if $0 == "arrived" { throw Crash() } }
        p.sync(); p.hook = { _ in }; p.shelf.shut = "The disk is full."; p.restart()
        let done = p.sync()
        check(done?.status.phase == .working && p.there.recordings.isEmpty && p.cloud.calls.filter { $0.hasPrefix("download") }.count == 1, "what is in the Inbox already is not fetched once more", "\(p.cloud.calls)")
        let w = world()
        w.cloud.phoneSends(a, audio: sound)
        w.shelf.shut = "The disk is full."
        let out = w.sync()
        check(out?.status.phase == .trouble("The disk is full.") && out?.status.waiting == 1 && w.there.results.isEmpty, "a full disk: nothing is claimed, and the status says why", "\(String(describing: out))")
        w.shelf.shut = nil
        w.sync()
        w.shelf.says[ticket(a)] = .transcribing
        w.shelf.away = true
        w.cloud.phoneSends(b, audio: sound)
        let n = w.cloud.calls.count
        check(w.trouble().contains("can't be reached"), "a folder that is gone is said")
        same(Array(w.cloud.calls.dropFirst(n)), ["account", "contents"], "nothing is claimed and nothing is said about what was there")
        w.now += 3600; w.sync(); w.now += 3600; w.sync()
        same(w.there.results[a]?.state, .taken, "also after hours")
        w.shelf.away = false
        w.sync()
        check(w.there.results[a]?.state == .transcribing && w.shelf.audios.count == 2, "it goes on when the folder is back")
    }

    func sentAgain() {
        let w = world()
        w.cloud.phoneSends(a, audio: sound); w.sync()
        w.shelf.says[ticket(a)] = .failed("There was no speech in it."); w.sync()
        w.cloud.phoneSends(a, attempt: 2, audio: sound); w.sync()
        check(w.shelf.audios.count == 2 && w.there.recordings.isEmpty && w.there.results[a]?.attempt == 2, "a recording that is sent again is taken again")
        w.shelf.says[ticket(a, 2)] = .transcribing; w.sync()
        check(w.there.results[a]?.attempt == 2 && w.there.results[a]?.state == .transcribing && w.there.results[a]?.message == nil, "the newest one speaks")
        // Sent again after the audio was put into the Inbox and before the recording is deleted.
        for step in ["put", "check", "ask"] {
            let r = world()
            r.cloud.phoneSends(a, audio: sound)
            r.hook = { [unowned r] in if $0 == step { r.hook = { _ in }; r.cloud.phoneSends(self.a, attempt: 2, audio: self.sound2) } }
            r.sync()
            check(r.there.recordings[a]?.attempt == 2, "a recording that is sent again at “\(step)” is not deleted with the first")
            r.sync()
            check(r.shelf.audios.contains("\(a)-2.m4a") && r.there.recordings.isEmpty && r.there.results[a]?.attempt == 2, "and arrives too")
        }
    }

    func progress() {
        let w = world(), t = ticket(a)
        w.cloud.phoneSends(a, audio: sound); w.sync()
        var states: [String] = [], dates: [Date] = []
        func see(_ p: PhoneProgress) {
            w.shelf.says[t] = p
            w.now -= 100   // the clock runs backwards all the while
            w.sync()
            let r = w.there.results[a]!
            states.append([r.state.rawValue, r.path, r.message, w.transcript(a)].compactMap { $0 }.joined(separator: " "))
            dates.append(r.updatedAt)
        }
        see(.waiting); see(.transcribing)
        see(.draft(json: w.json("{d}"), path: "C/x.json"))
        see(.final(json: w.json("{f}"), path: "C/x.json"))
        see(.final(json: w.json("{redone}"), path: "C/x.json"))
        see(.final(json: w.json("{redone}", "y.json"), path: "C/y.json"))
        see(.failed("Why.")); see(.transcribing)
        same(states, ["taken", "transcribing", "draft C/x.json {d}", "final C/x.json {f}", "final C/x.json {redone}", "final C/y.json {redone}", "failed Why.", "transcribing"],
             "each state is sent, also when a transcript is made again or renamed")
        check(zip(dates.dropFirst(), dates.dropFirst(2)).allSatisfy { $0 < $1 }, "each is later than the one before, also when the clock is set back", "\(dates)")
        w.shelf.says[t] = .final(json: w.json("{same}"), path: "x"); w.sync()
        let n = w.cloud.calls.count
        _ = w.json("{same}")   // written again with the same text
        w.sync()
        same(Array(w.cloud.calls.dropFirst(n)), ["account", "contents"], "a transcript that did not change is not sent")
        same((try? FileManager.default.contentsOfDirectory(atPath: w.memory.path))?.sorted(), ["phone-link.json", "phone-link.lock"], "no transcript is left beside the memory")
        // Deleted on the Mac
        w.shelf.says[t] = .nowhere
        w.now += 3600; w.sync(); w.now += 3600; w.sync()
        same(w.there.results[a]?.state, .final, "a transcript that the Mac cleared away stays on the device")
        let d = world()
        d.cloud.phoneSends(a, audio: sound); d.sync()
        d.shelf.says[t] = .nowhere
        d.now += 3600; d.sync(); d.now += 500; d.sync()
        same(d.there.results[a]?.state, .taken, "a recording that is nowhere for a few minutes says nothing")
        d.now += 200; d.sync()
        check(d.there.results[a]?.state == .failed && d.there.results[a]?.message?.contains("isn't on your Mac any more") == true, "after more than ten it was deleted from the Inbox")
        d.shelf.says[t] = .transcribing; d.sync()
        same(d.there.results[a]?.state, .transcribing, "and is followed again when it is back")
    }

    func deletedOnTheDevice() {
        for mode in ["before a pass", "during a pass"] {
            let w = world()
            w.cloud.phoneSends(a, audio: sound); w.sync()
            w.shelf.says[ticket(a)] = .transcribing
            if mode == "during a pass" { w.hook = { [unowned w] in if $0 == "send" { w.cloud.phoneDeletes(self.a) } } } else { w.cloud.phoneDeletes(a) }
            w.sync()
            w.hook = { _ in }
            w.shelf.says[ticket(a)] = .final(json: w.json("{f}"), path: "x"); w.sync(); w.restart(); w.sync()
            check(w.there.results.isEmpty && w.shelf.audios.count == 1, "a lecture that is deleted on the device \(mode) does not come back, and the Mac keeps its own", "\(w.there.results)")
        }
        let w = world()
        w.cloud.phoneSends(a, audio: sound)
        w.hook = { [unowned w] in if $0 == "check" { w.cloud.phoneDeletes(self.a) } }
        w.sync(); w.hook = { _ in }; w.sync()
        check(w.there.results.isEmpty, "nor does one that is deleted while it arrives")
        let v = world()
        v.cloud.phoneSends(a, audio: sound)
        v.hook = { [unowned v] in if $0 == "download" { v.cloud.deleteRecordingOnly(self.a) } }
        v.sync()
        check(v.there.results.isEmpty && v.shelf.audios.isEmpty, "a recording that vanishes while it is fetched is not claimed any more")
    }

    func zoneDeleted() {
        let w = world(), c = "0B8E1F7A-3C55-4B0E-9C1D-333333333333"
        w.cloud.phoneSends(a, audio: sound); w.cloud.phoneSends(b, audio: sound); w.sync()
        w.shelf.says[ticket(a)] = .final(json: w.json("{f}"), path: "x"); w.shelf.says[ticket(b)] = .transcribing; w.sync()
        w.cloud.deleteZone()
        w.sync()
        same(w.there.results.mapValues(\.state), [b: .transcribing], "after the zone was deleted, what is still in work is sent again")
        check(w.there.macs["mac-a"] != nil, "and this Mac is there again")
        // Another device made the new zone.
        w.cloud.deleteZone()
        w.cloud.phoneSends(c, audio: sound)
        w.sync()
        same(w.there.results.mapValues(\.state), [b: .transcribing, c: .taken], "also when another device was faster to make a new one")
        w.cloud.phoneSends(a, attempt: 2, audio: sound)
        w.hook = { [unowned w] in if $0 == "claim" { w.hook = { _ in }; w.cloud.deleteZone() } }
        let out = w.sync()
        check(out?.status.phase == .working && w.there.results[b]?.state == .transcribing && w.there.results[a] == nil, "and when it is deleted in the middle of a pass", "\(String(describing: out))")
    }

    func accounts() {
        let w = world()
        w.cloud.phoneSends(a, audio: sound); w.sync()
        w.shelf.says[ticket(a)] = .transcribing
        w.cloud.signedIn = ""
        same(w.trouble(), PhoneLinkEngine.sentence(.signedOut), "signed out: the status says so")
        w.cloud.signedIn = "person"
        w.sync()
        same(w.there.results[a]?.state, .transcribing, "and it goes on when the same account is back")
        w.cloud.signedIn = "someone"
        w.cloud.phoneSends(b, audio: sound2)
        let n = w.cloud.calls.count
        let out = w.sync()
        check(out?.turnedOff == true && out?.status.phase == .off && out?.status.note.contains("Another Apple Account") == true, "another account turns the link off, with a note", "\(String(describing: out))")
        same(Array(w.cloud.calls.dropFirst(n)), ["account"], "nothing is asked or written there")
        check(w.there.recordings.count == 1 && w.there.results.isEmpty && w.there.macs.isEmpty, "the new account is as it was")
        check(PhoneLinkEngine.lastNote(in: w.memory).contains("Another Apple Account"), "the note outlives a restart")
        w.sync()
        check(w.shelf.audios.count == 2 && w.there.results.keys.sorted() == [b], "turned on again it works with the new account, and says nothing there about the old one", "\(w.there.results.keys)")
        // The account changes after it was asked for, and the zone is missing in the new one.
        let m = world()
        m.sync()
        m.hook = { [unowned m] in if $0 == "contents" { m.cloud.signedIn = "someone" } }
        same(m.sync()?.turnedOff, true, "an account that changes in the middle of a pass turns it off too")
        check(!FileManager.default.fileExists(atPath: m.cloud.zone.path), "and nothing is made there")
    }

    func turnedOff() {
        let w = world()
        w.cloud.phoneSends(a, audio: sound); w.sync()
        w.cloud.phoneSends(b, audio: sound2)
        w.hook = { if $0 == "download" { throw Crash() } }
        w.sync(); w.hook = { _ in }
        same(w.there.results[b]?.state, .taken, "a claim is open")
        same(w.off(), "", "turning off leaves nothing undone")
        check(w.there.results[b] == nil && w.there.recordings[b] != nil && w.there.macs.isEmpty && w.there.results[a] != nil, "the open claim is given back, and this Mac is gone from iCloud", "\(w.there)")
        w.restart(); w.sync()
        check(w.shelf.audios.count == 2 && w.there.macs.count == 1, "turned on again it takes it")
        w.cloud.phoneSends(b, attempt: 2, audio: sound2)
        w.hook = { if $0 == "check" { throw Crash() } }
        w.sync(); w.hook = { _ in }
        _ = w.off()
        check(w.there.recordings.isEmpty && w.there.results[b]?.attempt == 2, "one that is in the Inbox already is not given back")
        let o = world()
        o.cloud.phoneSends(a, audio: sound)
        o.hook = { if $0 == "download" { throw Crash() } }
        o.sync(); o.hook = { _ in }
        o.cloud.faults = .init(offlineAfter: 0)
        same(o.off(), PhoneLinkEngine.stillListed, "turned off without a network, it says that this Mac is still listed")
        same(PhoneLinkEngine.lastNote(in: o.memory), PhoneLinkEngine.stillListed, "also after a restart")
        o.cloud.faults = .init()
        o.restart(); o.sync()
        check(o.shelf.audios.count == 1 && o.there.recordings.isEmpty && PhoneLinkEngine.lastNote(in: o.memory).isEmpty, "turned on again it goes on with what it had claimed")
        let c = world()
        c.sync()
        c.hook = { if $0 == "contents" { throw Crash() } }
        same(c.off(), nil, "Lectern quits while the link is turned off")
        same(PhoneLinkEngine.lastNote(in: c.memory), PhoneLinkEngine.stillListed, "and says afterwards that this Mac is still listed")
        let never = world()
        same(never.off(), "", "turning off what never answered is nothing to do")
        same(never.cloud.calls, [], "and asks iCloud nothing")
    }

    func damaged() {
        let w = world()
        w.cloud.phoneSends(a, audio: sound); w.cloud.phoneSends(b, audio: sound2); w.sync()
        w.shelf.says[ticket(a)] = .final(json: w.json("{f}"), path: "x")
        w.damage(); w.restart(); w.sync()
        check(w.shelf.audios.count == 2 && w.there.results[a]?.state == .final && w.there.results[b]?.state == .taken, "with its memory damaged it still follows what it has")
        try? FileManager.default.removeItem(at: w.memory.appendingPathComponent("phone-link.json"))
        w.shelf.says[ticket(b)] = .transcribing
        w.restart(); w.sync()
        same(w.there.results[b]?.state, .transcribing, "and without any")
    }

    func newer() {
        let w = world()
        w.cloud.phoneSends(a, audio: sound, schema: 2)
        w.cloud.phoneSends(b, audio: sound)
        let out = w.sync()
        check(out?.status.note.contains("newer version of Lectern") == true && w.there.recordings[a] != nil && w.there.results[a] == nil, "a recording of a later version is left alone, and the status says so")
        same(w.shelf.audios, ["\(b)-1.m4a"], "and does not hold up the others")
    }

    // MARK: the timetable

    /// Two lectures that are over and `coming` more, one a day from tomorrow.
    func classes(_ w: World, coming: Int = 3, room: String = "Hall 1130") -> PhoneTimetableDraft {
        func slot(_ days: Double) -> ClassSlot {
            let start = w.now.addingTimeInterval(days * 86_400)
            return ClassSlot(start: start, course: "MATH101", kind: "lecture", room: room, className: "Calculus", end: days == -1 ? nil : start.addingTimeInterval(3600))
        }
        let slots = [slot(-2), slot(-1)] + (0..<coming).map { slot(Double($0) / 20 + 1) }
        return PhoneTimetableDraft(made: w.now, times: PhoneClassTimes(from: missedLookbackStart(w.now), until: phoneTimetableEnd(w.now), source: "Google Calendar", slots: slots, lists: w.now),
                                   recorded: [slots[0].key: true, slots[1].key: false], classes: [.init(name: "Calculus", match: ["MATH101", "Calc"], tutorials: true, oneOff: false)])
    }
    func sent(_ w: World, _ mac: String = "mac-a") -> PhoneTimetable? { w.cloud.timetable(mac).flatMap { try? JSONDecoder().decode(PhoneTimetable.self, from: Data($0.utf8)) } }
    func saves(_ w: World) -> Int { w.cloud.calls.filter { $0.hasPrefix("saveTimetable") }.count }

    func timetable() {
        let w = world()
        w.cloud.phoneSends(a, audio: sound); w.cloud.phoneSends(b, audio: sound2)
        w.sync()
        check(saves(w) == 0 && w.cloud.timetable("mac-a") == nil, "a Mac that knows nothing of its classes yet sends no timetable")
        w.cloud.phoneSends(a, attempt: 2, audio: sound)
        w.timetable = classes(w)
        w.sync()
        let calls = w.cloud.calls.map { String($0.split(separator: " ")[0]) }
        check(calls.last == "saveTimetable" && calls.lastIndex(of: "deleteRecording")! < calls.count - 1 && calls.contains("saveMac"), "it is sent after this Mac's record and after the recordings", "\(calls)")
        let t = sent(w), raw = w.cloud.timetable("mac-a") ?? ""
        same(t?.slots.map(\.recorded), [true, false, nil, nil, nil], "it says what this Mac has a recording of, and nothing of a class to come")
        same(t?.slots.map { $0.end == nil }, [false, true, false, false, false], "a class without an end has none")
        check(!raw.contains("null") && raw.contains(#""class":"Calculus""#) && raw.contains(#""scheduled_start":""#) && raw.contains(#""one_off":false"#) && t?.source == "Google Calendar", "the fields have their names", raw)
        check([t?.made, t?.from, t?.until].allSatisfy { $0.flatMap(parseFlexibleDate) != nil } && t.flatMap { parseFlexibleDate($0.until) } == phoneTimetableEnd(w.now), "and so do the days it is about")

        w.sync(); w.now += 23 * 3600; w.restart(); w.sync()
        same(saves(w), 1, "one that did not change is not sent again within a day")
        w.now += 2 * 3600; w.sync()
        check(saves(w) == 2 && sent(w)?.made != t?.made, "and is after a day")
        w.timetable = classes(w, room: "Hall 7"); w.sync()
        check(saves(w) == 3 && sent(w)?.slots.last?.room == "Hall 7", "one that changed is sent by the next pass")
        w.timetable?.recorded = [:]; w.sync()
        check(saves(w) == 4 && sent(w)?.slots.first?.recorded == nil, "also when only a recording changed")

        let last = w.cloud.timetable("mac-a")
        w.timetable = nil; w.restart(); w.sync(); w.now += 3 * 86_400; w.sync()
        check(saves(w) == 4 && w.cloud.timetable("mac-a") == last, "while nothing is known, after a start or when the calendar can't be read, the last one stays")
        w.timetable = classes(w); w.timetable?.times.slots = []; w.sync()
        same(sent(w)?.slots, [], "one that is known to be empty is sent")

        w.timetable = classes(w); w.sync()
        let before = saves(w)
        w.cloud.deleteZone(); w.sync()
        check(saves(w) == before + 1 && sent(w)?.slots.count == 5, "after the zone was deleted it is there again")
        w.cloud.deleteZone(); w.cloud.phoneSends(b, attempt: 3, audio: sound); w.sync()
        check(sent(w) != nil, "also when another device was faster to make a new one")
        w.now += 2 * 86_400
        w.hook = { [unowned w] in if $0 == "timetable" { w.hook = { _ in }; w.cloud.deleteZone() } }
        same(w.sync()?.status.phase, .working, "the zone is deleted right before it is sent")
        check(sent(w) != nil && w.there.macs["mac-a"] != nil, "and it is there with this Mac")
        w.cloud.faults = .init(keysReset: true)
        w.sync()
        check(sent(w) != nil && w.there.macs["mac-a"] != nil && w.cloud.faults.keysReset == nil, "and after the encrypted data was reset")

        // The answer to it was lost
        w.timetable = classes(w, room: "Hall 9")
        w.cloud.faults = .init(lostAnswer: ["saveTimetable"])
        w.sync(); w.now += 600; w.sync()
        let n = saves(w)
        w.sync()
        check(sent(w)?.slots.last?.room == "Hall 9" && saves(w) == n, "one whose answer was lost is not sent for ever")

        // What an earlier version remembers
        let file = w.memory.appendingPathComponent("phone-link.json")
        var old = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any] ?? [:]
        old["timetable"] = nil; old["timetableSent"] = nil
        try? JSONSerialization.data(withJSONObject: old).write(to: file)
        let macs = w.cloud.calls.filter { $0.hasPrefix("saveMac") }.count
        w.restart(); w.sync()
        check(saves(w) == n + 1 && w.cloud.calls.filter { $0.hasPrefix("saveMac") }.count == macs, "the memory of an earlier version is read, and the timetable sent")

        // Turned off
        let from = w.cloud.calls.count
        same(w.off(), "", "the link is turned off")
        let off = w.cloud.calls.dropFirst(from).map { String($0.split(separator: " ")[0]) }
        check(w.cloud.timetable("mac-a") == nil && w.there.macs.isEmpty && Array(off.suffix(2)) == ["deleteTimetable", "deleteMac"], "the timetable goes, and before this Mac", "\(off)")
        w.restart(); w.sync()
        check(sent(w) != nil, "turned on again it is sent again")
        w.cloud.faults = .init(failOnly: ["deleteTimetable": "offline"])
        same(w.off(), PhoneLinkEngine.stillListed, "one that can't be deleted is said")
        check(w.there.macs["mac-a"] != nil && w.cloud.timetable("mac-a") != nil, "and this Mac stays listed with it")
        w.cloud.faults = .init()
        w.restart(); w.sync()
        w.cloud.signedIn = "someone"
        same(w.sync()?.turnedOff, true, "another account is signed in")
        check(w.cloud.timetable("mac-a") == nil, "and gets no timetable")
    }

    /// Whatever happens to the timetable, a recording comes as soon as it would have without it.
    func timetableFails() {
        for (fault, says) in [("notSetUp", "can't be used by this version"), ("cloudFull", "storage is full"), ("some reason", "some reason"), ("offline", ""), ("busy", "")] {
            let w = world()
            w.timetable = classes(w)
            w.cloud.faults = .init(failOnly: ["saveTimetable": fault])
            w.cloud.phoneSends(a, audio: sound)
            let out = w.sync()
            check(out?.status.phase == .working && out?.failed == false && out?.wait == nil && out?.mustWait == false && w.shelf.audios.count == 1, "\(fault): the link goes on as if nothing were wrong", "\(String(describing: out))")
            check(says.isEmpty ? out?.status.note == "" : out?.status.note.contains("class times could not be sent") == true && out?.status.note.contains(says) == true, "\(fault): what there is to say is said", out?.status.note ?? "")
            w.cloud.phoneSends(b, audio: sound2); w.now += 60
            let next = w.sync()
            check(w.shelf.audios.count == 2 && saves(w) == 1 && next?.status.note == out?.status.note, "\(fault): the next recording arrives, and the timetable waits a little", "\(saves(w))")
            w.sync(now: true)
            same(saves(w), fault == "busy" ? 1 : 2, "\(fault): Check now tries it at once, unless iCloud asked to wait")
            w.cloud.faults = .init()
            w.now += 600
            let last = w.sync()
            check(sent(w) != nil && last?.status.note == "", "\(fault): and it is sent when it can be", "\(String(describing: last))")
        }
        let w = world()
        w.timetable = classes(w)
        w.cloud.faults = .init(failOnly: ["saveTimetable": "notSetUp"])
        for _ in 0..<(24 * 30) { w.sync(); w.now += 120 }
        check((5...12).contains(saves(w)), "it is tried less and less often", "\(saves(w)) times in a day")
        let m = world()
        m.timetable = classes(m)
        m.cloud.faults = .init(failOnly: ["saveMac": "some reason"])
        m.sync()
        same(saves(m), 0, "without this Mac's record there is no timetable")
    }

    func timetableTooLarge() {
        let w = world()
        w.timetable = classes(w); w.sync()
        let small = w.cloud.timetable("mac-a")
        // One each hour or so for eight weeks, with a long room: about 1 KB each.
        var draft = classes(w)
        let long = String(repeating: "x", count: 900)
        func many(_ perDay: Int) -> [ClassSlot] {
            (0..<55 * perDay).map { ClassSlot(start: w.now.addingTimeInterval(Double($0) * 86_400 / Double(perDay)), course: "C\($0)", kind: "lecture", room: long, className: "C") }
        }
        draft.times.slots = many(15)
        w.timetable = draft; w.sync()
        let size = w.cloud.timetable("mac-a")?.utf8.count ?? 0, until = sent(w).flatMap { parseFlexibleDate($0.until) } ?? .distantPast
        check(size <= 500_000 && size > 380_000, "of one that is too large the last weeks are left out", "\(size)")
        check((2...7).contains { phoneTimetableEnd(w.now, weeks: $0) == until } && sent(w)?.slots.compactMap { parseFlexibleDate($0.start) }.allSatisfy { $0 < until } == true, "and it says until when it goes", "\(until)")
        w.timetable = classes(w); w.sync()
        same(sent(w)?.slots.map(\.start), small.flatMap { try? JSONDecoder().decode(PhoneTimetable.self, from: Data($0.utf8)) }?.slots.map(\.start), "it is whole again when it fits")
        draft.times.slots = many(60)
        let before = saves(w)
        w.timetable = draft
        w.cloud.phoneSends(a, audio: sound)
        let out = w.sync()
        check(saves(w) == before && sent(w)?.slots.count == 5, "one that is too large with two weeks is not sent, and the last one stays")
        check(out?.status == PhoneLinkStatus(phase: .working, checked: w.now, note: PhoneLinkEngine.timetableTooLarge) && w.shelf.audios.count == 1, "that is said, and recordings arrive", "\(String(describing: out))")
        w.timetable = classes(w)
        same(w.sync()?.status.note, "", "until it fits again")
    }

    func timetableOfTwo() {
        let w = world(), other = World(folder.appendingPathComponent("world-other-timetable"), cloud: w.cloud, id: "mac-b")
        w.timetable = classes(w); other.timetable = classes(other, coming: 7, room: "Hall 2")
        w.sync(); other.sync(); w.sync(); other.sync()
        check(sent(w)?.slots.count == 5 && sent(w, "mac-b")?.slots.count == 9 && saves(w) == 2, "two Macs each write their own timetable, once", "\(w.cloud.calls)")
        other.timetable = classes(other, coming: 1); other.sync(); w.sync()
        check(sent(w)?.slots.count == 5 && sent(w, "mac-b")?.slots.count == 3 && saves(w) == 3, "and neither answers the other one's")
        same(w.off(), "", "one of them turns the link off")
        check(sent(w) == nil && sent(w, "mac-b")?.slots.count == 3 && w.there.macs.keys.sorted() == ["mac-b"], "and takes only its own away")
    }

    // MARK: the classes of this Mac, in the recordings folder of the test

    func put(_ text: String, _ url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
    }

    func classLists() {
        let root = folder.appendingPathComponent("lists"), vocab = root.appendingPathComponent("Vocab"), fm = FileManager.default
        func names() -> [String]? { (try? phoneClassLists(root: root, vocab: vocab))?.map(\.name) }
        same(names(), nil, "a recordings folder that is not there says nothing about the classes")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        same(names(), [], "one without word lists has none")
        put("# About limits\n@match: MATH101, Calc\n@folder: /Users/someone/Secret\n@remind: lectures, tutorials\nToulmin: Toolman\n", vocab.appendingPathComponent("Calculus.txt"))
        put("@noclass\n@match: Career Fair, Fall Fair\nRecruiter\n", vocab.appendingPathComponent("Fair.txt"))
        put("Everywhere\n", vocab.appendingPathComponent("_all.txt"))
        put("Heat\n", vocab.appendingPathComponent("Physics.txt"))
        let lists = (try? phoneClassLists(root: root, vocab: vocab)) ?? []
        same(lists, [.init(name: "Calculus", match: ["MATH101", "Calc"], tutorials: true, oneOff: false), .init(name: "Fair", match: ["Career Fair", "Fall Fair"], tutorials: false, oneOff: true),
                     .init(name: "Physics", match: [], tutorials: false, oneOff: false)], "the names in the word lists are read")
        let said = String(decoding: (try? JSONEncoder().encode(lists)) ?? Data(), as: UTF8.self)
        check(["Toulmin", "Toolman", "Secret", "Users", "limits", "Recruiter", "Everywhere", "Heat"].allSatisfy { !said.contains($0) }, "and nothing else of them", said)
        let shut = vocab.appendingPathComponent("Physics.txt")
        chmod(shut.path, 0)
        same(names(), nil, "with one that can't be read, nothing is said")
        chmod(shut.path, 0o644); chmod(vocab.path, 0)
        same(names(), nil, "nor with a folder that can't be")
        chmod(vocab.path, 0o755)

        check(libraryIsReadable(root), "a library without folders can be read")
        put("x", root.appendingPathComponent("Processed/Calculus/a.m4a"))
        check(libraryIsReadable(root), "and one with them")
        chmod(root.appendingPathComponent("Processed/Calculus").path, 0)
        check(!libraryIsReadable(root), "one with a folder that can't be listed can't: its classes would be missed")
        chmod(root.appendingPathComponent("Processed/Calculus").path, 0o755)
        check(!libraryIsReadable(root.appendingPathComponent("nowhere")), "nor one that is gone")

        // What is kept of the library between two looks
        let library = PhoneLibrary(), calculus = root.appendingPathComponent("Processed/Calculus"), slot = calculus.appendingPathComponent("a.slot.json")
        var reads = 0, now = Date()
        func look() -> [String]? {
            library.recordings(root, now: now, read: { reads += 1; return libraryRecordings(root: $0) })?.map { "\($0.url.lastPathComponent) \($0.sidecar["class"] ?? "")" }.sorted()
        }
        same([look(), look()], [["a.m4a "], ["a.m4a "]], "the recordings")
        same(reads, 1, "are read once while no file changes")
        put(#"{"class": "One"}"#, slot)
        same(look(), ["a.m4a One"], "a new side file is seen")
        var old = stat(); stat(slot.path, &old)
        put(#"{"class": "Two"}"#, slot)
        utimes(slot.path, [timeval(tv_sec: old.st_mtimespec.tv_sec, tv_usec: 0), timeval(tv_sec: old.st_mtimespec.tv_sec, tv_usec: 0)])
        same(look(), ["a.m4a Two"], "and one that changed and is as long and as old as before")
        put("x", root.appendingPathComponent("Inbox/b.m4a"))
        same(look(), ["a.m4a Two", "b.m4a "], "a new recording is seen")
        try? FileManager.default.removeItem(at: root.appendingPathComponent("Inbox/b.m4a"))
        same(look(), ["a.m4a Two"], "and one that is gone")
        reads = 0
        _ = look(); now += PhoneLibrary.longest + 1; _ = look(); _ = look()
        same(reads, 1, "after an hour they are read again")
        chmod(calculus.path, 0)
        same(look(), nil, "a folder that can't be listed says nothing, also when it was read before")
        chmod(calculus.path, 0o755)
        let other = folder.appendingPathComponent("elsewhere.json")
        put(#"{"class": "One"}"#, other)
        try? FileManager.default.removeItem(at: slot)
        try? FileManager.default.createSymbolicLink(at: slot, withDestinationURL: other)
        same(look(), ["a.m4a One"], "a side file behind a link is read")
        put(#"{"class": "Two"}"#, other)
        same(look(), ["a.m4a Two"], "and read each time, because what changes there is not seen")
    }

    func classTimes() {
        let root = folder.appendingPathComponent("times"), now = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9))!
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func read(_ source: PhoneClassSource) -> PhoneClassTimes? {
            try? phoneLinkWait { try await readPhoneClassTimes(source, now: now, root: root, vocab: root.appendingPathComponent("Vocab"), workDir: root) }.get()
        }
        let week = StoredUpload(fileName: "Secret name.pdf", text: "Monday 10:00-11:00 MATH101 Hall 1130\nThursday 14:00-15:00 PHYS110 Hall 7")
        let t = read(.upload(week))
        same([t?.from, t?.until].map { $0.map(scheduleDayString) }, ["2026-11-01", "2027-02-25"], "from the first day of last month to eight weeks from today")
        same([t?.slots.first, t?.slots.last].map { $0.map { stamp($0.start, "yyyy-MM-dd HH:mm") } }, ["2026-11-02 10:00", "2027-02-22 10:00"], "a weekly timetable is read for all of it")
        same(t?.slots.count, 17 + 16, "each class once")
        same(t?.source, "Imported timetable", "without the name of its file")
        let near = uploadedScheduleSlots(UploadedText(week.text), from: now, nicknames: vocabNicknames(), classes: vocabClasses())
        check(!near.isEmpty && near.allSatisfy { t?.slots.contains($0) == true }, "the reminder's classes are in it")
        var term = week
        (term.startDate, term.endDate) = ("2026-12-10", "2027-01-15")
        let days = read(.upload(term))?.slots.map { scheduleDayString($0.start) } ?? []
        check(days.first == "2026-12-10" && days.last == "2027-01-14", "the term's first and last day hold", "\(days)")
        same(read(.cleared)?.slots, [], "a cleared schedule is empty, and that is known")
        same(read(.calendar(google: true)), nil, "a Google Calendar nobody signed in to is not empty but unknown")
        try? FileManager.default.removeItem(at: root)
        same(read(.cleared), nil, "without the recordings folder nothing is known")

        func slot(_ hours: Double, _ course: String) -> ClassSlot { ClassSlot(start: now.addingTimeInterval(hours * 3600), course: course, kind: "lecture", room: "", className: course, end: now.addingTimeInterval(hours * 3600 + 3600)) }
        let slots = [slot(-50, "A"), slot(-30, "B"), slot(-26, "C"), slot(-0.5, "D"), slot(5, "E")]
        var scan = ClassScan(missed: [slots[1]])
        scan.recorded = [slots[0].key, slots[3].key]
        same(phoneRecorded(slots, scan, now: now), [slots[0].key: true, slots[1].key: false], "recorded, missed, and unknown for one before Lectern was in use, one that goes on and one to come")
        same(phoneRecorded(slots, ClassScan(), now: now), [:], "a Mac that has not looked says nothing")
        same(PhoneClassTimes(from: now, until: now + 9, source: "", slots: [slot(0, "B"), slot(0, "A")], lists: now), PhoneClassTimes(from: now, until: now + 9, source: "", slots: [slot(0, "A"), slot(0, "B")], lists: now),
             "the same classes in another order are the same timetable")
    }

    func desk() {
        func until(_ ok: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(5)
            while !ok(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return ok()
        }
        let lists = Date(timeIntervalSince1970: 5)
        func times(_ source: String) -> PhoneClassTimes { PhoneClassTimes(from: lists, until: lists, source: source, slots: [], lists: lists) }
        var answer: Result<PhoneClassTimes, Error>? = .success(times("one")), reads = 0, failed = 0, told = 0, slow = 0.0
        let d = PhoneTimetableDesk(read: { guard let now = answer else { return nil }; reads += 1; let wait = slow; return { Thread.sleep(forTimeInterval: wait); return try now.get() } }, failed: { _ in failed += 1 })
        d.onRead = { told += 1 }
        d.waits = true
        check(d.current(lists: lists) == nil && reads == 0, "while the reminder reads the calendar, it isn't read a second time")
        d.waits = false
        check(d.current(lists: lists) == nil && d.current(lists: lists) == nil && reads == 1, "a pass does not wait for it, and it is read once")
        check(until { told == 1 } && d.current(lists: lists)?.source == "one" && reads == 1, "then it is known")
        answer = .failure(PhoneTimetableError("no"))
        d.outdated()
        check(d.current(lists: lists) == nil && until { failed == 1 } && d.current(lists: lists) == nil && reads == 2, "a read that failed leaves nothing known, and is not tried again at once")
        d.pause = 0
        d.outdated()
        answer = .success(times("two"))
        _ = d.current(lists: lists)
        check(until { told == 2 } && d.current(lists: lists)?.source == "two", "it is later")
        check(d.current(lists: Date()) == nil, "with other word lists it is read again")
        _ = until { told == 3 }
        slow = 0.3; d.outdated(); _ = d.current(lists: lists)
        slow = 0; answer = .success(times("three")); d.outdated(); _ = d.current(lists: lists)
        check(until { told == 4 } && d.current(lists: lists)?.source == "three", "the source changes while it is read")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        check(d.times?.source == "three" && told == 4, "and what was read of the old one is not used")
        answer = nil; d.outdated()
        check(d.current(lists: lists) == nil && failed == 1, "without a source there is nothing to read")
    }

    /// Records can be made without a container. What is sent to iCloud, and what is read from it.
    func records() {
        let r = CKRecord(recordType: "Recording", recordID: PhoneRecords.recordingID(a))
        same(PhoneRecords.recording(r), nil, "a recording without its fields is none")
        (r["attempt"], r["size"], r["unheardOf"]) = (3, Int64(5_000_000_000), "x")
        same(PhoneRecords.recording(r), nil, "nor is one without an encrypted file name")
        let secret = r.encryptedValues
        secret["fileName"] = "x.m4a"; secret["startedAt"] = Date(timeIntervalSince1970: 7)
        secret["slot"] = "{}"; secret["timeZone"] = "America/Toronto"; secret["duration"] = 61.5
        same(PhoneRecords.recording(r), PhoneRecording(id: a, attempt: 3, size: 5_000_000_000, fileName: "x.m4a", inboxFolder: nil, slot: "{}", marks: nil, startedAt: Date(timeIntervalSince1970: 7),
                                                       timeZone: "America/Toronto", duration: 61.5), "a recording is read, and what is not known is ignored")
        let odd = CKRecord(recordType: "Recording", recordID: PhoneRecords.recordingID("../../x"))
        (odd["attempt"], odd["size"]) = (1, 1)
        odd.encryptedValues["fileName"] = "x"
        same(PhoneRecords.recording(odd), nil, "a name that is no UUID is no recording")
        let later = CKRecord(recordType: "Recording", recordID: PhoneRecords.recordingID(b))
        later["schema"] = 2
        same(PhoneRecords.recording(later)?.schema, 2, "one of a later version is seen, whatever it has")
        let file = folder.appendingPathComponent("asset.json")
        try? Data("{}".utf8).write(to: file)
        var result = PhoneResult(recording: a, attempt: 2, state: .final, transcript: file, path: "C/x.json", message: nil, updatedAt: Date(timeIntervalSince1970: 9), mac: "m", version: nil)
        if let sent = try? PhoneRecords.record(result) {
            same(sent.recordID.recordName, "result-" + a, "a Result has the name of its recording")
            check((sent["transcript"] as? CKAsset)?.fileURL != nil && sent["state"] as? String == "final" && sent.encryptedValues["path"] as? String == "C/x.json" && sent["mac"] as? String == "m", "a Result is sent with its transcript")
            same(Set(sent.encryptedValues.allKeys()), ["path"], "where the transcript is, is encrypted")
            result.version = PhoneRecords.version(of: sent)
            result.transcript = nil
            same(PhoneRecords.result(sent), result, "and read back as it was")
            (result.state, result.path) = (.taken, nil)
            let next = try? PhoneRecords.record(result)
            check(next?.recordID == sent.recordID && next?["transcript"] == nil && next?.changedKeys().contains("transcript") == true, "the transcript of an earlier attempt is taken away", "\(String(describing: next?.changedKeys()))")
            sent["state"] = "something new"; sent["mac"] = nil
            check(PhoneRecords.result(sent)?.state == .taken && PhoneRecords.result(sent)?.mac == "", "a state that is not known is read as taken")
        } else { check(false, "a Result can be made into a record") }
        result.version = Data("nonsense".utf8)
        check((try? PhoneRecords.record(result)) == nil, "a version that can't be read is not written over")
        let mac = PhoneMac(id: "m", name: "Mac", seenAt: Date(timeIntervalSince1970: 3))
        same(PhoneRecords.mac(PhoneRecords.record(mac)), mac, "a Mac is read back as it was")
        same(PhoneRecords.record(mac).encryptedValues.allKeys(), ["name"], "and its name is encrypted")
        let classes = PhoneRecords.record(PhoneTimetableRecord(mac: "m", json: "{}"))
        same([classes.recordType, classes.recordID.recordName], ["Timetable", "timetable-m"], "a Timetable has the name of its Mac")
        check(classes.encryptedValues.allKeys() == ["timetable"] && classes.encryptedValues["timetable"] as? String == "{}" && classes["schema"] as? Int == 1, "and what is in it is encrypted")
        check(PhoneRecords.recording(classes) == nil && PhoneRecords.result(classes) == nil && PhoneRecords.mac(classes) == nil, "no Mac takes it for something else")
        check(!PhoneRecords.light.contains("timetable") && !PhoneRecords.light.contains("audio") && !PhoneRecords.light.contains("transcript"), "a look at the zone fetches no audio and no timetable")

        func error(_ code: CKError.Code, _ info: [String: Any] = [:]) -> Error { NSError(domain: CKErrorDomain, code: code.rawValue, userInfo: info) }
        let want: [(CKError.Code, PhoneCloudError)] = [
            (.networkUnavailable, .offline), (.networkFailure, .offline), (.serverResponseLost, .offline), (.operationCancelled, .offline), (.zoneBusy, .busy(60)), (.serviceUnavailable, .busy(60)),
            (.notAuthenticated, .signedOut), (.accountTemporarilyUnavailable, .signedOut), (.managedAccountRestricted, .restricted), (.quotaExceeded, .cloudFull), (.serverRecordChanged, .changed),
            (.unknownItem, .missing), (.zoneNotFound, .zoneMissing), (.userDeletedZone, .zoneMissing), (.badContainer, .notSetUp), (.missingEntitlement, .notSetUp), (.permissionFailure, .notSetUp),
            (.invalidArguments, .notSetUp)]
        same(want.filter { phoneCloudError(error($0.0)) != $0.1 }.map(\.0.rawValue), [], "each error of CloudKit has its meaning")
        same(phoneCloudError(error(.requestRateLimited, [CKErrorRetryAfterKey: 42.0])), .busy(42), "how long to wait is read from the error")
        let id = PhoneRecords.resultID(a), other = PhoneRecords.macID("m")
        same(phoneCloudError(error(.partialFailure, [CKPartialErrorsByItemIDKey: [id: error(.batchRequestFailed), other: error(.serverRecordChanged)]])), .changed, "an error about one record is taken out of the others")
        same(phoneCloudError(error(.partialFailure, [CKPartialErrorsByItemIDKey: [id: error(.serverRecordChanged), PhoneRecords.zone: error(.userDeletedZone)]])), .zoneMissing, "a zone that is gone matters most")
        let reset = error(.zoneNotFound, [CKErrorUserDidResetEncryptedDataKey: NSNumber(value: true)])
        same(phoneCloudError(reset), .zoneMissing, "after a reset of the encrypted data the zone counts as gone")
        check(phoneKeysWereReset(reset) && phoneKeysWereReset(error(.partialFailure, [CKPartialErrorsByItemIDKey: [PhoneRecords.zone: reset]])), "a reset is told from the rest")
        check(!phoneKeysWereReset(error(.zoneNotFound)) && !phoneKeysWereReset(error(.userDeletedZone)) && !phoneKeysWereReset(error(.networkFailure)), "and a zone that is only missing is never deleted")
        same(phoneCloudError(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)), .diskFull, "a full disk is told from the rest")
        same(phoneCloudError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))), .diskFull, "in both of its forms")
        same(PhoneCloudAccess.missing(container: "c", containers: ["c"], services: ["CloudKit"]), nil, "a build with the entitlement may use iCloud")
        check(PhoneCloudAccess.missing(container: "c", containers: ["d"], services: ["CloudKit"]) != nil && PhoneCloudAccess.missing(container: "c", containers: ["c"], services: []) != nil
              && PhoneCloudAccess.missing(container: "", containers: [""], services: ["CloudKit"]) != nil, "one without it may not")
        check(PhoneCloudAccess.missing() != nil, "this build may not")
    }

    /// The controller, on the main thread and with short waits.
    func controller() {
        func until(_ what: String, _ ok: () -> Bool) {
            let end = Date().addingTimeInterval(10)
            while !ok(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            check(ok(), what)
        }
        let suite = "lectern-phone-link-\(getpid())", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let w = world()
        w.engine.release()
        w.cloud.phoneSends(a, audio: sound)
        var made = 0
        let accountChanged = Notification.Name("lectern-test-account-\(getpid())")
        func link(_ every: TimeInterval = 0.4) -> PhoneLinkController {
            let c = PhoneLinkController(defaults: defaults, folder: w.memory, mac: "mac-a", unavailable: { nil }, cloud: { made += 1; return w.cloud }, accountChanged: accountChanged, every: every)
            c.shelf = { w.shelf }
            return c
        }
        func rest(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

        var c = link()
        c.start(); c.check(); c.folderChanged(); c.turnOff()
        NotificationCenter.default.post(name: accountChanged, object: nil)
        rest(1)
        check(made == 0 && w.cloud.calls.isEmpty && c.status == PhoneLinkStatus(), "while the link is off, iCloud is never called", "\(made) \(w.cloud.calls)")

        var seen: [PhoneLinkStatus.Phase] = [], main = true
        c.onChange = { seen.append(c.status.phase); main = main && Thread.isMainThread }
        c.turnOn()
        until("turned on, it takes what waits") { w.shelf.audios.count == 1 && c.status.phase == .working }
        check(seen.first == .starting && main, "it says that it starts, and says all of it on the main thread", "\(seen)")
        w.cloud.phoneSends(b, audio: sound2)
        until("it looks again by itself") { w.shelf.audios.count == 2 }
        w.shelf.says[ticket(a)] = .transcribing
        until("and sends what changed") { w.there.results[a]?.state == .transcribing }

        // Never two passes at once, however often it is asked.
        var inside = 0, most = 0
        let gate = NSLock()
        w.cloud.before = { name in
            gate.lock(); if name == "account" { inside += 1; most = max(most, inside) }; gate.unlock()
            Thread.sleep(forTimeInterval: 0.02)
            gate.lock(); if name == "contents" { inside -= 1 }; gate.unlock()
        }
        for _ in 0..<20 { c.check(); rest(0.01) }
        rest(0.5)
        same(most, 1, "there are never two passes at once")
        w.cloud.before = { _ in }

        w.cloud.faults = .init(busy: 1.5)
        until("a busy iCloud is said") { c.status.phase == .trouble(PhoneLinkEngine.sentence(.busy(1))) }
        let n = w.cloud.calls.count
        c.check(); rest(0.6)
        same(w.cloud.calls.count, n, "and is not asked again before the time it said")
        w.cloud.faults = .init()
        until("then it goes on") { c.status.phase == .working }

        // The recordings folder becomes another one while the first of two is on its way. The app then empties the old Inbox.
        let other = PhoneShelfFake(w.root.appendingPathComponent("other")), d = "0B8E1F7A-3C55-4B0E-9C1D-444444444444", old = w.shelf.audios.count
        var now: PhoneShelf = w.shelf, emptied: Int?
        c.shelf = { now }
        w.cloud.before = { if $0 == "download" { Thread.sleep(forTimeInterval: 0.3) } }
        let had = w.cloud.calls.count
        w.cloud.phoneSends(a, attempt: 2, audio: sound)
        w.cloud.phoneSends(d, audio: sound2)
        until("two are on their way") { w.cloud.calls.dropFirst(had).contains { $0.hasPrefix("download") } }
        now = other
        c.folderMoved {
            emptied = w.shelf.audios.count - old
            for n in w.shelf.audios where n.hasPrefix(d) || n.hasPrefix("\(self.a)-2") {
                try? FileManager.default.moveItem(at: w.shelf.root.appendingPathComponent("Inbox/\(n)"), to: other.root.appendingPathComponent("Inbox/\(n)"))
            }
        }
        until("both are in the new folder") { other.audios == ["\(self.a)-2.m4a", "\(d)-1.m4a"].sorted() && w.there.recordings.isEmpty }
        check(emptied.map { $0 <= 1 } == true && w.shelf.audios.count == old, "and none came to the old one after it was emptied", "\(emptied ?? -1) \(w.shelf.audios)")
        w.cloud.before = { _ in }
        c.shelf = { w.shelf }

        // The app quits in the middle of a download, and starts again.
        w.cloud.phoneSends(b, attempt: 2, audio: sound2)
        w.cloud.before = { if $0 == "download" { Thread.sleep(forTimeInterval: 0.3) } }
        until("another one is on its way") { w.cloud.calls.last?.hasPrefix("download") == true || w.there.results[b]?.attempt == 2 }
        c.stop()
        rest(0.8)
        let quiet = w.cloud.calls.count
        rest(0.8)
        same(w.cloud.calls.count, quiet, "after it stopped nothing is called")
        w.cloud.before = { _ in }
        c = link()
        c.start()
        until("the next start brings it") { w.shelf.audios.contains("\(self.b)-2.m4a") && w.there.recordings.isEmpty }

        var left: String?
        c.turnOff { left = $0 }
        same(c.status.phase, .off, "turned off, it is off at once")
        until("and this Mac is taken out of iCloud") { left == "" && w.there.macs.isEmpty }
        let still = w.cloud.calls.count
        c.check(); c.folderChanged(); rest(1)
        same(w.cloud.calls.count, still, "after that iCloud is not called any more")

        // On and off faster than iCloud answers
        c.turnOn(); c.turnOff(); c.turnOn(); c.turnOff(); c.turnOn()
        until("switched to and fro, it ends as it was left") { c.isOn && c.status.phase == .working && w.there.macs.count == 1 }
        w.cloud.faults = .init(offlineAfter: 0)
        left = nil
        c.turnOff { left = $0 }
        until("without a network it says that this Mac is still listed") { left == PhoneLinkEngine.stillListed && c.status.note == left }
        w.cloud.faults = .init()
        c = link()
        c.start()
        same(c.status, PhoneLinkStatus(phase: .off, note: PhoneLinkEngine.stillListed), "also after a restart")
        c.turnOn()
        until("turned on again the note is gone") { c.status.phase == .working && c.status.note.isEmpty }
        w.cloud.signedIn = "someone"
        NotificationCenter.default.post(name: accountChanged, object: nil)
        until("another account turns it off by itself") { !c.isOn && c.status.phase == .off && c.status.note.contains("Another Apple Account") }
        c.stop()

        let none = PhoneLinkController(defaults: defaults, folder: w.memory, unavailable: { "Not here." }, cloud: { made = -1; return w.cloud })
        defaults.set(true, forKey: PhoneLinkNames.onKey)
        none.start(); none.check(); none.turnOn(); none.turnOff()
        rest(0.3)
        check(made >= 0 && none.status.phase == .unavailable("Not here."), "a build without iCloud says so and never asks for it")
        // `shared` in a test without an iCloud of its own
        PhoneLinkController.shared.start()
        same(PhoneLinkController.shared.status.phase, .unavailable(PhoneCloudAccess.sentence), "in a test the app's own link does nothing")
    }
}

private extension PhoneCloudFake {
    func deleteRecordingOnly(_ id: String) {
        for end in ["json", "audio"] { try? FileManager.default.removeItem(at: zone.appendingPathComponent("Recording/\(id).\(end)")) }
    }
}

// The account's engine against a server, a key and folders that exist only in memory. No network, made-up data, the same each time.
//   --selftest-account-sync FOLDER      LECTERN_ACCOUNT_PART runs one part of it
import CryptoKit
import Foundation

// MARK: fakes

private struct Cut: Error {}
private let start = Date(timeIntervalSince1970: 1_800_000_000)

/// Follows research_notes/accounts/protocol.md. What goes wrong is set before a pass.
private final class FakeAccountServer: AccountServer, @unchecked Sendable {
    struct State { var epoch: String?, check: Data?, last: Int64 = 0, records: [String: AccountRecord] = [:] }
    private let lock = NSLock()
    private var state = State()
    var epochs = 0
    var allowed: Int64 = 1 << 30, largest = 8 << 20
    var offlineAfter: Int?                          // so many more calls are answered
    var fails: AccountError?                        // every call
    var losePut: Int?, loseStart = false            // the n-th put from now does its work, and its answer is lost
    var refuse: [String: AccountError] = [:]        // puts of this record
    var beforePut: (() -> Void)?, beforeStart: (() -> Void)?   // once
    var meanwhile: (after: Int, work: () async -> Void)?         // before one of the next calls, once: another Mac is at work too
    var calls: [String] = []

    private func locked<T>(_ work: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try work() }
    private func call(_ name: String) throws {
        calls.append(name)
        if let fails { throw fails }
        if let n = offlineAfter {
            if n <= 0 { throw AccountError.offline }
            offlineAfter = n - 1
        }
    }
    private func others() async {
        let work = locked { () -> (() async -> Void)? in
            guard let m = meanwhile else { return nil }
            meanwhile = m.after > 0 ? (m.after - 1, m.work) : nil
            return m.after > 0 ? nil : m.work
        }
        await work?()
    }
    private func newEpoch() -> String { epochs += 1; return "epoch-\(epochs)" }
    private var used: Int64 { state.records.values.reduce(0) { $0 + Int64($1.body?.count ?? 0) } }

    var now: State { get { locked { state } } set { locked { state = newValue } } }
    /// As after a restored backup: a new epoch, and the same key.
    func restore(_ s: State) { locked { state = s; state.epoch = newEpoch() } }
    func count(_ name: String) -> Int { locked { calls.filter { $0 == name }.count } }

    func askForCode(_ email: String) async throws {}
    func signIn(_ email: String, code: String) async throws {}
    func signOut() async {}
    func hello() async throws -> AccountHello {
        await others()
        return try locked {
            try call("hello")
            return AccountHello(protocolVersion: 1, epoch: state.epoch, keyCheck: state.check, lastSeq: state.last, bytesUsed: used, bytesAllowed: allowed)
        }
    }
    func start(keyCheck: Data) async throws -> String? {
        let first = locked { () -> (() -> Void)? in defer { beforeStart = nil }; return beforeStart }
        first?()
        return try locked {
            try call("start")
            if state.epoch != nil { return nil }
            state = State(epoch: newEpoch(), check: keyCheck)
            if loseStart { loseStart = false; throw AccountError.offline }
            return state.epoch
        }
    }
    func put(epoch: String, id: String, baseRev: Int64, writeID: String, body: Data?) async throws -> AccountPut {
        await others()
        let first = locked { () -> (() -> Void)? in defer { beforePut = nil }; return beforePut }
        first?()
        return try locked {
            try call("put")
            guard epoch == state.epoch else { throw AccountError.wrongEpoch }
            if let e = refuse[id] { throw e }
            let old = state.records[id]
            if let old, old.writeID == writeID { return .saved(rev: old.rev, seq: old.seq) }
            guard (old?.rev ?? 0) == baseRev else { return .conflict(rev: old?.rev ?? 0) }
            if (body?.count ?? 0) > largest { throw AccountError.tooBig }
            if let body, used - Int64(old?.body?.count ?? 0) + Int64(body.count) > allowed { throw AccountError.full }
            state.last += 1
            state.records[id] = AccountRecord(id: id, rev: baseRev + 1, seq: state.last, writeID: writeID, deleted: body == nil, body: body)
            if let n = losePut {
                losePut = n > 1 ? n - 1 : nil
                if n <= 1 { throw AccountError.offline }
            }
            return .saved(rev: baseRev + 1, seq: state.last)
        }
    }
    func changes(epoch: String, after: Int64, max: Int) async throws -> AccountChanges {
        await others()
        return try locked {
            try call("changes")
            guard epoch == state.epoch else { throw AccountError.wrongEpoch }
            let all = state.records.values.filter { $0.seq > after }.sorted { $0.seq < $1.seq }
            return AccountChanges(records: Array(all.prefix(max)), more: all.count > max)
        }
    }
    func reset(epoch: String, keyCheck: Data) async throws -> String {
        try locked {
            try call("reset")
            guard epoch == state.epoch else { throw AccountError.wrongEpoch }
            state = State(epoch: newEpoch(), check: keyCheck)
            return state.epoch!
        }
    }
    func deleteAccount() async throws { locked { state = State() } }
}

/// Seals nothing, and checks everything a real one checks.
private struct FakeAccountSealer: AccountSealer {
    struct Sealed: Codable { var key: String, id: String, rev: Int64, item: AccountItem }
    var key: String
    func recordID(_ ref: AccountRef) -> String {
        SHA256.hash(data: Data("\(key)|\(ref.kind.rawValue)|\(ref.id)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func seal(_ item: AccountItem, rev: Int64) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(Sealed(key: key, id: recordID(item.ref), rev: rev, item: item))
    }
    func open(_ body: Data, id: String, rev: Int64) throws -> AccountItem {
        guard let s = try? JSONDecoder().decode(Sealed.self, from: body), s.key == key, s.id == id, s.rev == rev, recordID(s.item.ref) == id
        else { throw AccountError.damaged }
        if s.item.format > 1 { throw AccountError.newer }
        return s.item
    }
    func keyCheck() throws -> Data { Data("check \(key)".utf8) }
    func fits(_ keyCheck: Data) -> Bool { keyCheck == Data("check \(key)".utf8) }
}

private final class FakeAccountShelf: AccountShelf, @unchecked Sendable {
    struct Away: Error {}
    let mac: String
    var items: [AccountRef: AccountItem] = [:], stamps: [AccountRef: Int] = [:]
    var trashed: [AccountItem] = [], deleted: [AccountRef] = []
    var away = false, busy: Set<AccountRef> = [], broken: Set<AccountRef> = []
    var beforeWrite: (() -> Void)?      // once: something changes between the reading and the writing
    var besides = 0, writes = 0, reads = 0
    private var count = 0
    init(_ mac: String) { self.mac = mac }

    func set(_ item: AccountItem) { count += 1; items[item.ref] = item; stamps[item.ref] = count }
    func remove(_ ref: AccountRef) { if let i = items.removeValue(forKey: ref) { trashed.append(i) }; stamps[ref] = nil }
    /// The command that deletes everywhere.
    func delete(_ ref: AccountRef) { remove(ref); if !deleted.contains(ref) { deleted.append(ref) } }

    func list() throws -> [AccountRef: String] {
        if away { throw Away() }
        return stamps.mapValues { "s\($0)" }
    }
    func read(_ ref: AccountRef) throws -> AccountItem? {
        if broken.contains(ref) { throw Away() }
        reads += 1
        return items[ref]
    }
    func write(_ item: AccountItem, over: AccountItem?) throws -> Bool {
        let first = beforeWrite
        beforeWrite = nil
        first?()
        if busy.contains(item.ref) || items[item.ref] != over { return false }
        writes += 1
        set(item)
        return true
    }
    func keepBeside(_ item: AccountItem) throws -> AccountRef {
        besides += 1
        count += 1
        var copy = item
        copy.ref.id = "\(item.ref.id)-\(mac)-\(count)"
        if let n = item.fields["name"] { copy.fields["name"] = String(n.dropLast()) + " (second version)\"" }
        set(copy)
        return copy.ref
    }
    func trash(_ ref: AccountRef, over: AccountItem) throws -> Bool {
        if busy.contains(ref) || items[ref] != over { return false }
        remove(ref)
        return true
    }
    func deletions() throws -> [AccountRef] { deleted }
    func forget(_ deletion: AccountRef) throws { deleted.removeAll { $0 == deletion } }
}

private func ref(_ id: String, _ kind: AccountRef.Kind = .lecture) -> AccountRef { AccountRef(kind: kind, id: id) }
private func lecture(_ id: String, name: String = "Talk", text: String = "words", rank: Int = 1, course: String = "Geometry") -> AccountItem {
    AccountItem(ref: ref(id), fields: ["name": "\"\(name)\"", "class": "\"\(course)\""], text: Data(text.utf8), rank: rank)
}

/// One Mac: its folder, what its engine remembers, and its clock.
private final class Mac {
    let shelf: FakeAccountShelf, folder: URL, server: FakeAccountServer
    var key: String, now = start, engine: AccountEngine!, piece = 100
    var cut: (step: String, n: Int)?, seen: [String: Int] = [:]
    init(_ name: String, _ world: World, shelf: FakeAccountShelf? = nil) {
        (self.shelf, key, server) = (shelf ?? FakeAccountShelf(name), "key", world.server)
        folder = world.folder.appendingPathComponent(name)
        restart()
    }
    var file: URL { folder.appendingPathComponent("account-sync.json") }
    var memory: AccountMemory { (try? JSONDecoder().decode(AccountMemory.self, from: Data(contentsOf: file))) ?? AccountMemory() }
    /// As after a crash: only what is on the disk is left.
    func restart() {
        engine?.release()
        engine = AccountEngine(server: server, sealer: FakeAccountSealer(key: key), shelf: shelf, folder: folder, flushes: false, piece: piece,
                               clock: { [unowned self] in self.now }, step: { [unowned self] name in
            self.seen[name, default: 0] += 1
            if let c = self.cut, c.step == name, self.seen[name] == c.n { self.cut = nil; throw Cut() }
        })
    }
    @discardableResult func sync(now asked: Bool = true) async -> AccountEngine.Outcome? {
        do { return try await engine.sync(now: asked) } catch { restart(); return nil }
    }
    /// Until yes was said and everything went.
    func join() async {
        await sync()
        _ = engine.agreeToUpload()
        await sync()
    }
    func edit(_ id: String, _ work: (inout AccountItem) -> Void) {
        guard var i = shelf.items[ref(id)] else { return }
        work(&i)
        shelf.set(i)
    }
}

private final class World {
    let server = FakeAccountServer(), folder: URL
    var macs: [Mac] = []
    private static var count = 0
    init(_ folder: URL, _ names: [String] = ["a", "b"]) {
        World.count += 1
        self.folder = folder.appendingPathComponent("world-\(World.count)")
        macs = names.map { Mac($0, self) }
    }
    deinit { macs.forEach { $0.engine.release() }; try? FileManager.default.removeItem(at: folder) }

    /// Everybody looks until nothing moves any more. false: it never comes to rest.
    func quiet(_ rounds: Int = 14) async -> Bool {
        var still = 0   // twice, because something can have been put off
        for _ in 0..<rounds {
            let before = server.now.last, writes = macs.map { $0.shelf.writes + $0.shelf.besides + $0.shelf.trashed.count }
            let epoch = server.now.epoch
            for m in macs { m.now += 8 * 3600; await m.sync() }
            if server.now.last == before, server.now.epoch == epoch, writes == macs.map({ $0.shelf.writes + $0.shelf.besides + $0.shelf.trashed.count }) { still += 1 } else { still = 0 }
            if still == 2 { return true }
        }
        return false
    }
    func onServer(_ key: String = "key") -> [AccountRef: AccountItem] {
        var out: [AccountRef: AccountItem] = [:]
        for r in server.now.records.values where !r.deleted {
            if let i = try? FakeAccountSealer(key: key).open(r.body!, id: r.id, rev: r.rev), !i.deleted { out[i.ref] = i }
        }
        return out
    }
    /// What is different between a Mac and the server, or "".
    func differs() -> String {
        let there = onServer()
        for m in macs where m.shelf.items != there {
            let keys = Set(there.keys).union(m.shelf.items.keys).filter { there[$0] != m.shelf.items[$0] }.map(\.id).sorted()
            return "Mac \(m.shelf.mac) and the server differ in \(keys)"
        }
        for m in macs where !m.shelf.deleted.isEmpty { return "Mac \(m.shelf.mac) still has deletions" }
        return ""
    }
    /// The contents of everything, without the ids that the second versions got.
    func contents() -> [String] {
        macs.map { m in
            m.shelf.items.values.map { "\($0.ref.kind)|\($0.fields.sorted { $0.key < $1.key })|\($0.text.map { String(decoding: $0, as: UTF8.self) } ?? "-")|\($0.rank)" }
                .sorted().joined(separator: "\n")
        }
    }
}

/// The same numbers for the same seed.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 &+ 1 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func one(in n: Int) -> Bool { below(n) == 0 }
}

// MARK: the checks

private final class AccountSyncChecks {
    let folder: URL
    var made = 0, failed = 0
    init(_ folder: URL) { self.folder = folder }

    func check(_ ok: Bool, _ what: String) {
        made += 1
        if !ok { failed += 1 }
        print((ok ? "ok   " : "FAIL ") + what)
    }
    func same<T: Equatable>(_ got: T, _ want: T, _ what: String) { check(got == want, got == want ? what : "\(what): expected \(want), got \(got)") }

    var parts: [(String, () async -> Void)] {
        [("basics", basics), ("edits", edits), ("deletions", deletions), ("agreeing", agreeing), ("epochs", epochs), ("records", records), ("lies", lies),
         ("network", network), ("memory", memory), ("cuts", cuts), ("cuts-lost", cutsLost), ("random", random), ("random-restored", randomRestored)]
    }

    /// Two Macs that have the same lectures and are up to date.
    func pair(_ items: [AccountItem] = [lecture("one")], names: [String] = ["a", "b"]) async -> World {
        let w = World(folder, names)
        items.forEach { w.macs[0].shelf.set($0) }
        for m in w.macs { await m.join() }
        _ = await w.quiet()
        return w
    }

    func basics() async {
        var w = World(folder)
        w.macs[0].shelf.set(lecture("one"))
        w.macs[0].shelf.set(AccountItem(ref: ref("Geometry", .words), text: Data("cosine\n".utf8)))
        w.macs[0].shelf.set(AccountItem(ref: ref("main", .settings), fields: ["theme": "1"]))
        await w.macs[0].join()
        same(w.onServer(), w.macs[0].shelf.items, "everything goes up")
        await w.macs[1].sync()
        same(w.macs[1].shelf.items, w.macs[0].shelf.items, "and down to the second Mac")
        let puts = w.server.count("put"), reads = w.macs[0].shelf.reads
        let out = await w.macs[0].sync()
        same(out?.status.phase, .working, "then it is up to date")
        same(w.server.count("put"), puts, "and sends nothing again")
        same(w.macs[0].shelf.reads, reads, "and reads nothing again")

        // The same lecture on both Macs before the first sync
        w = World(folder)
        for m in w.macs { m.shelf.set(lecture("one")) }
        for m in w.macs { await m.join() }
        same(w.server.now.last, 1, "a lecture that both Macs have goes up once")
        same(w.macs.map { $0.shelf.items.count }, [1, 1], "and isn't added twice")

        // Pieces
        w = World(folder)
        for i in 0..<25 { w.macs[0].shelf.set(lecture("l\(i)")) }
        w.macs[0].piece = 10
        w.macs[0].restart()
        await w.macs[0].sync()
        _ = w.macs[0].engine.agreeToUpload()
        let first = await w.macs[0].sync()
        same(w.onServer().count, 10, "a first sync goes in pieces")
        same(first?.status.waiting, 15, "and says how much is left")
        same(first?.wait, 1, "and goes on soon")
        w.macs[0].restart()
        await w.macs[0].sync(); await w.macs[0].sync()
        same(w.onServer().count, 25, "until all is there")
        same(w.server.now.last, 25, "each once")

        var got: [AccountItem] = []
        let exported = try? await w.macs[1].engine.export { got.append($0) }
        same(exported?.items, 25, "an export hands over everything")
        same(Set(got.map(\.ref)), Set(w.macs[0].shelf.items.keys), "with its content")
        same(w.macs[1].shelf.items.count, 0, "and changes nothing on the Mac")

        // Reading is the slow part, so nothing is read that can't go now
        w = World(folder, ["a"])
        let many = w.macs[0]
        many.piece = 10
        many.restart()
        for i in 0..<25 { many.shelf.set(lecture("l\(i)")) }
        await many.sync()
        var before = many.shelf.reads
        same(await many.sync()?.status.phase, .asksToUpload(25), "it goes on asking about all of them")
        same(many.shelf.reads, before, "and reads none of them again for that")
        many.edit("l3") { $0.text = Data("longer".utf8) }
        many.shelf.broken = [ref("l3")]
        same(await many.sync()?.status.phase, .asksToUpload(24), "one that changed is read again, and not asked about when it can't be read")
        many.shelf.broken = []
        _ = many.engine.agreeToUpload()
        before = many.shelf.reads
        let one = await many.sync()
        same(one?.status.waiting, 15, "a piece leaves the rest waiting")
        same(one?.wait, 1, "and the next one comes soon")
        same(many.shelf.reads - before, 10, "and only what is sent was read")
        await many.sync(); await many.sync()
        same(w.onServer(), many.shelf.items, "the next pieces send the rest as it is by then")
        w.server.allowed = 0
        for i in 0..<5 { many.shelf.set(lecture("n\(i)")) }
        await many.sync(now: false)
        before = many.shelf.reads
        let full = await many.sync(now: false)
        same(full?.status.phase, .trouble(AccountEngine.sentence(.full)), "a full account says so at each look")
        same(full?.status.waiting, 5, "and that they wait")
        check(many.shelf.reads - before <= 1, "and does not read them all again: \(many.shelf.reads - before)")
    }

    func edits() async {
        var w = await pair()
        w.macs[0].edit("one") { $0.fields["name"] = "\"Angles\"" }
        w.macs[1].edit("one") { $0.fields["class"] = "\"Algebra\"" }
        check(await w.quiet(), "two edits come to rest")
        same(w.macs[0].shelf.items[ref("one")]?.fields, ["name": "\"Angles\"", "class": "\"Algebra\""], "different fields are merged")
        same(w.differs(), "", "and both have them")
        same(w.macs.map { $0.shelf.besides }, [0, 0], "without a second version")

        for (what, work) in [("name", { (i: inout AccountItem, m: String) in i.fields["name"] = "\"From \(m)\"" }),
                             ("text", { (i: inout AccountItem, m: String) in i.text = Data("text of \(m)".utf8) })] {
            w = await pair(names: ["a", "b", "c"])
            for m in w.macs.prefix(2) { m.edit("one") { work(&$0, m.shelf.mac) } }
            check(await w.quiet(), "two versions of the \(what) come to rest")
            same(w.macs.map { $0.shelf.besides }.reduce(0, +), 1, "both versions of the \(what) are kept, once")
            same(w.macs[2].shelf.items.count, 2, "and every Mac has both of the \(what)")
            same(w.differs(), "", "and the same of the \(what)")
            check(w.macs[1].engine.clearNote(), "a note about the \(what) can be put away")
        }

        w = await pair()
        w.macs[0].edit("one") { $0.text = Data("draft, corrected".utf8) }
        w.macs[1].edit("one") { $0.text = Data("accurate".utf8); $0.rank = 3 }
        _ = await w.quiet()
        same(w.macs[0].shelf.items[ref("one")]?.text, Data("accurate".utf8), "an accurate transcript replaces a draft")
        same(w.macs.map { $0.shelf.items.count }, [1, 1], "without a second version")

        w = await pair([AccountItem(ref: ref("main", .settings), fields: ["theme": "1", "size": "1"])])
        for (i, m) in w.macs.enumerated() { var s = m.shelf.items[ref("main", .settings)]!; s.fields["theme"] = "\(i + 5)"; m.shelf.set(s) }
        _ = await w.quiet()
        same(w.macs[1].shelf.items[ref("main", .settings)]?.fields["theme"], "5", "of a setting the first one counts")
        same(w.macs[1].shelf.besides, 0, "and settings are never put beside")

        // The transcriber is at work on it, or it changes at this moment
        w = await pair()
        w.macs[0].edit("one") { $0.fields["name"] = "\"New\"" }
        await w.macs[0].sync()
        w.macs[1].shelf.busy = [ref("one")]
        let out = await w.macs[1].sync()
        same(w.macs[1].shelf.items[ref("one")]?.fields["name"], "\"Talk\"", "what is in use isn't replaced")
        same(out?.wait, 15, "it comes back later")
        w.macs[1].shelf.busy = []
        let shelf = w.macs[1].shelf
        shelf.beforeWrite = { var i = shelf.items[ref("one")]!; i.fields["class"] = "\"Typed just now\""; shelf.set(i) }
        check(await w.quiet(), "an edit during the writing comes to rest")
        same(w.macs[0].shelf.items[ref("one")]?.fields, ["name": "\"New\"", "class": "\"Typed just now\""], "and neither is lost")

        // The other Mac is faster between reading and sending
        w = await pair()
        let b = w.macs[1], server = w.server, sealer = FakeAccountSealer(key: "key"), id = sealer.recordID(ref("one"))
        b.edit("one") { $0.fields["name"] = "\"From b\"" }
        server.beforePut = {
            var s = server.now, r = s.records[id]!, i = lecture("one", course: "From a")
            i.fields["name"] = "\"Talk\""
            s.last += 1
            (r.rev, r.seq, r.writeID, r.body) = (r.rev + 1, s.last, "other", try! sealer.seal(i, rev: r.rev + 1))
            s.records[id] = r
            server.now = s
        }
        await b.sync()
        same(w.onServer()[ref("one")]?.fields, ["name": "\"From b\"", "class": "\"From a\""], "a write that wasn't based on the newest version is merged first")

        // Another lecture arrives there between looking and sending
        for n in 0..<6 {
            w = await pair()
            let (a, b) = (w.macs[0], w.macs[1])
            b.shelf.set(lecture("from b"))
            a.shelf.set(lecture("from a"))
            a.edit("one") { $0.text = Data("a".utf8) }
            w.server.meanwhile = (n, { await b.sync() })
            await a.sync()
            w.server.meanwhile = nil
            check(await w.quiet() && w.differs().isEmpty && w.onServer().count == 3, "two Macs at work at once, from call \(n)")
        }

        // Two Macs with one shared folder, and one without
        w = World(folder, ["a"])
        let shared = FakeAccountShelf("shared")
        w.macs += [Mac("x", w, shelf: shared), Mac("y", w, shelf: shared)]
        w.macs[0].shelf.set(lecture("one"))
        for m in w.macs { await m.join() }
        w.macs[0].edit("one") { $0.text = Data("from a".utf8) }
        w.macs[1].edit("one") { $0.text = Data("from the folder".utf8) }
        check(await w.quiet(), "a shared folder comes to rest")
        same(shared.besides, 1, "and gets one second version")
        same(w.differs(), "", "that everybody has")
    }

    func deletions() async {
        var w = await pair()
        w.macs[0].shelf.remove(ref("one"))
        let out = await w.macs[0].sync()
        _ = await w.quiet()
        same(w.onServer().count, 1, "a thing that is missing isn't deleted on the server")
        same(w.macs[1].shelf.items.count, 1, "nor on the other Mac")
        same(out?.missing, 1, "it is counted")
        same(w.macs[0].shelf.items.count, 0, "it doesn't come back by itself")
        check(w.macs[0].engine.bringBackMissing(), "it can be asked for")
        await w.macs[0].sync()
        same(w.differs(), "", "and is there again")
        w.macs[0].shelf.items = [:]; w.macs[0].shelf.stamps = [:]
        w.macs[1].edit("one") { $0.fields["name"] = "\"Newer\"" }
        _ = await w.quiet()
        same(w.macs[0].shelf.items.count, 0, "nor when it changes elsewhere")
        w.macs[0].shelf.set(lecture("one"))
        _ = await w.quiet()
        same(w.macs[0].shelf.items[ref("one")]?.fields["name"], "\"Newer\"", "an old file that is back gets what it missed")

        w = await pair()
        w.macs[0].shelf.delete(ref("one"))
        _ = await w.quiet()
        same(w.onServer().count, 0, "a deletion reaches the server")
        same(w.macs[1].shelf.items.count, 0, "and the other Mac")
        same(w.macs[1].shelf.trashed.count, 1, "where it goes to the Trash")
        same(w.macs[0].shelf.deleted, [], "and is done")
        w.macs[1].shelf.set(w.macs[1].shelf.trashed[0])
        _ = await w.quiet()
        same(w.macs[0].shelf.items.count, 1, "from the Trash it comes back everywhere")

        w = await pair()
        w.macs[0].shelf.delete(ref("one"))
        w.macs[1].edit("one") { $0.text = Data("edited".utf8) }
        await w.macs[1].sync()
        let told = await w.macs[0].sync()
        _ = await w.quiet()
        same(w.macs[0].shelf.items[ref("one")]?.text, Data("edited".utf8), "an edit from before wins over a deletion")
        check(told?.status.note.contains("you deleted is back") == true, "and the person is told")
        same(w.differs(), "", "and all have it")

        w = await pair()
        w.macs[0].shelf.delete(ref("one"))
        w.macs[1].edit("one") { $0.text = Data("edited".utf8) }
        await w.macs[0].sync()
        let kept = await w.macs[1].sync()
        _ = await w.quiet()
        same(w.macs[0].shelf.items[ref("one")]?.text, Data("edited".utf8), "also when the deletion was there first")
        check(kept?.status.note.contains("deleted on another Mac") == true, "and that person is told too")

        w = await pair()
        w.macs[0].shelf.away = true
        let away = await w.macs[0].sync()
        same(away?.status.phase, .trouble(AccountEngine.folderAway), "a folder that can't be read is said")
        same(w.onServer().count, 1, "and deletes nothing")
    }

    func agreeing() async {
        var w = await pair([lecture("theirs")], names: ["a"])
        let b = Mac("b", w)
        w.macs.append(b)
        b.shelf.set(lecture("private")); b.shelf.set(lecture("theirs", text: "another version"))
        let puts = w.server.count("put")
        var out = await b.sync()
        same(out?.status.phase, .asksToUpload(2), "it asks before anything goes up")
        out = await b.sync()
        b.restart(); out = await b.sync()
        same(out?.status.phase, .asksToUpload(2), "and goes on asking")
        same(w.server.count("put"), puts, "and sends nothing")
        same(b.shelf.items[ref("theirs")]?.text, Data("another version".utf8), "and leaves what differs")
        check(b.engine.agreeToUpload(), "yes is taken")
        _ = await w.quiet()
        same(w.differs(), "", "then everything goes")
        same(b.shelf.items.count, 3, "with both versions")

        // Nothing here that the account hasn't: what comes later is asked about all the same
        w = await pair([lecture("theirs")], names: ["a"])
        let new = Mac("new", w)
        w.macs.append(new)
        out = await new.sync()
        same(out?.status.phase, .asksToUpload(0), "a Mac with nothing new asks too")
        new.shelf.set(lecture("later"))
        out = await new.sync()
        same(out?.status.phase, .asksToUpload(1), "and again with a new lecture")
        same(w.onServer().count, 1, "which stays here until yes")

        // Another account on the same Mac
        let other = World(folder, [])
        let again = Mac("b", other, shelf: b.shelf)
        try? FileManager.default.createDirectory(at: again.folder, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: b.file, to: again.file)
        again.key = "other key"
        again.restart()
        b.shelf.delete(ref("private"))
        out = await again.sync()
        same(out?.status.phase, .asksToUpload(2), "another account asks again")
        same(other.server.count("put"), 0, "and gets nothing")
        same(again.memory.entries.isEmpty, true, "and what was remembered isn't used for it")
        again.engine.release()

        // Something that can't be compared is no yes
        w = await pair([lecture("one")], names: ["a"])
        let c = Mac("c", w)
        w.macs.append(c)
        c.shelf.set(lecture("one", text: "mine")); c.shelf.broken = [ref("one")]
        await c.sync()
        same(c.memory.agreed, false, "what can't be read isn't taken for agreement")

        // Two Macs start the account at the same time
        w = World(folder)
        let slow = w.macs[1], server = w.server
        slow.key = "slow key"
        slow.restart()
        server.beforeStart = { server.now = FakeAccountServer.State(epoch: "first", check: try? FakeAccountSealer(key: "key").keyCheck()) }
        out = await slow.sync()
        same(out?.status.phase, .needsKey, "the slower Mac is asked for the recovery key")
        slow.key = "key"
        slow.restart()
        out = await slow.sync()
        same(out?.status.phase, .asksToUpload(0), "and goes on with it")

        w = World(folder)
        w.server.loseStart = true
        await w.macs[0].sync(); await w.macs[0].sync()
        same(w.server.epochs, 1, "a lost answer starts the account once")
        w.server.now = FakeAccountServer.State()
        out = await w.macs[0].sync()
        if case .paused? = out?.status.phase { check(true, "a deleted account pauses") } else { check(false, "a deleted account pauses") }
        same(w.server.epochs, 1, "and isn't started again by itself")
        check(w.macs[0].engine.forget(), "it can be forgotten")
        check(!FileManager.default.fileExists(atPath: w.macs[0].file.path), "and leaves no file")
    }

    func epochs() async {
        // A restored backup
        var w = await pair([lecture("one"), lecture("two"), lecture("three")])
        let backup = w.server.now
        w.macs[0].edit("one") { $0.text = Data("after the backup".utf8) }
        w.macs[0].shelf.delete(ref("two"))
        w.macs[0].shelf.set(lecture("four"))
        _ = await w.quiet()
        let want = w.macs[0].shelf.items
        w.server.restore(backup)
        check(await w.quiet(), "a restored backup comes to rest")
        same(w.macs[0].shelf.items, want, "nothing on the Mac is replaced by what is older")
        same(w.differs(), "", "and the server has it all again")
        same(w.macs.map { $0.shelf.besides }, [0, 0], "without second versions")

        // Edited by the first Mac before the second one looked
        w = await pair()
        let old = w.server.now
        for i in 1...4 { w.macs[1].edit("one") { $0.text = Data("b\(i)".utf8) }; await w.macs[1].sync() }
        _ = await w.quiet()
        w.server.restore(old)
        await w.macs[0].sync()
        w.macs[0].edit("one") { $0.text = Data("a, newest".utf8) }
        await w.macs[0].sync()
        _ = await w.quiet()
        check(w.macs.allSatisfy { m in m.shelf.items.values.contains { $0.text == Data("a, newest".utf8) } }, "an edit with a lower rev isn't taken for an old one")
        same(w.differs(), "", "and all agree")

        // In the middle of a pass
        w = await pair()
        let before = w.server.now, server = w.server
        w.macs[0].edit("one") { $0.text = Data("x".utf8) }
        server.beforePut = { server.restore(before) }
        let out = await w.macs[0].sync()
        same(out?.status.phase, .working, "a restore during a pass is taken in it")
        same(w.onServer()[ref("one")]?.text, Data("x".utf8), "and the edit goes up")

        // Reset by another Mac
        w = await pair()
        w.macs[0].key = "new key"
        w.macs[0].restart()
        same(await w.macs[0].sync()?.status.phase, .needsKey, "a key that doesn't fit is said")
        try? await w.macs[0].engine.startOver()
        try? await w.macs[0].engine.startOver()
        same(w.server.count("reset"), 1, "starting over is done once")
        await w.macs[0].join()
        let stopped = await w.macs[1].sync()
        same(stopped?.status.phase, .needsKey, "the other Mac asks for the new key")
        same(w.macs[1].shelf.items.count, 1, "and deletes nothing")
        w.macs[1].key = "new key"
        w.macs[1].restart()
        await w.macs[1].sync()
        same(w.macs[1].shelf.items, w.onServer("new key"), "and goes on with it, without a second copy")
    }

    /// A server that lies, or was put back without a new epoch.
    func lies() async {
        for bare in [true, false] {
            let what = bare ? "a deletion that nobody sealed" : "an old version shown again"
            let w = await pair(), id = FakeAccountSealer(key: "key").recordID(ref("one"))
            let old = w.server.now.records[id]!
            w.macs[0].edit("one") { $0.text = Data("newer".utf8) }
            _ = await w.quiet()
            var s = w.server.now, r = bare ? s.records[id]! : old
            s.last += 1
            r.seq = s.last
            if bare { (r.rev, r.writeID, r.deleted, r.body) = (r.rev + 1, "w", true, nil) }
            s.records[id] = r
            w.server.now = s
            _ = await w.quiet()
            for m in w.macs {
                same(m.shelf.items[ref("one")]?.text, Data("newer".utf8), "\(what) changes nothing")
                same(m.shelf.trashed.count, 0, "\(what) puts nothing in the Trash")
                same(m.memory.notes["damaged"], 1, "\(what) is reported")
            }
        }
        // The number of a write that this Mac sent, without an answer, on an old version
        let p = await pair(), one2 = FakeAccountSealer(key: "key").recordID(ref("one")), a = p.macs[0]
        var olds: [AccountRecord] = [p.server.now.records[one2]!]
        for text in ["second", "third"] {
            a.edit("one") { $0.text = Data(text.utf8) }
            await a.sync()
            olds.append(p.server.now.records[one2]!)
        }
        p.server.refuse[one2] = .other("strange")
        a.edit("one") { $0.text = Data("the newest".utf8) }
        await a.sync()
        let sent = a.memory.entries[one2]?.pending.last?.writeID ?? ""
        check(!sent.isEmpty, "a write is under way")
        for (rev, writeID, body) in [(Int64(1), sent, Data("x".utf8)), (olds[1].rev, olds[1].writeID, olds[1].body!)] {
            var s = p.server.now, r = olds[1]
            s.last += 1
            (r.rev, r.writeID, r.body, r.seq) = (rev, writeID, body, s.last)
            s.records[one2] = r
            p.server.now = s
            await a.sync()
        }
        same(a.shelf.items[ref("one")]?.text, Data("the newest".utf8), "a borrowed write number opens no way back")

        // A real deletion from before the lecture came back
        let w = await pair(), id = FakeAccountSealer(key: "key").recordID(ref("one")), one = w.macs[0].shelf.items[ref("one")]!
        w.macs[0].shelf.delete(ref("one"))
        _ = await w.quiet()
        let deletion = w.server.now.records[id]!
        same(deletion.deleted, false, "a deletion goes sealed")
        w.macs[0].shelf.set(one)
        _ = await w.quiet()
        var s = w.server.now, r = deletion
        s.last += 1
        r.seq = s.last
        s.records[id] = r
        w.server.now = s
        _ = await w.quiet()
        same(w.macs.map { $0.shelf.items.count }, [1, 1], "an old deletion shown again deletes nothing")
    }

    func records() async {
        for (what, body) in [("newer", { (s: FakeAccountSealer, rev: Int64) -> Data in var i = lecture("one"); i.format = 2; return try! s.seal(i, rev: rev) }),
                             ("damaged", { _, _ in Data("rubbish".utf8) })] {
            let w = await pair([lecture("one"), lecture("two")])
            let sealer = FakeAccountSealer(key: "key"), id = sealer.recordID(ref("one"))
            var s = w.server.now, r = s.records[id]!
            s.last += 1
            (r.rev, r.seq, r.writeID, r.body) = (r.rev + 1, s.last, "w", body(sealer, r.rev + 1))
            s.records[id] = r
            w.server.now = s
            w.macs[0].edit("one") { $0.text = Data("edited".utf8) }
            w.macs[1].edit("two") { $0.text = Data("goes on".utf8) }
            _ = await w.quiet()
            same(w.server.now.records[id]?.body, r.body, "a \(what) record stays on the server")
            same(w.macs[0].shelf.items[ref("one")]?.text, Data("edited".utf8), "and what is here stays, \(what)")
            same(w.macs[0].shelf.items[ref("two")]?.text, Data("goes on".utf8), "the rest goes on, \(what)")
            same(w.macs[0].memory.notes[what], 1, "it is reported once, \(what)")
            let calls = w.server.count("changes")
            await w.macs[0].sync()
            same(w.server.count("changes"), calls, "and not fetched each time, \(what)")
        }

        var w = await pair()
        w.server.largest = 3000
        w.macs[0].shelf.set(lecture("big", text: String(repeating: "x", count: 9000)))
        w.macs[0].shelf.set(lecture("small"))
        var out = await w.macs[0].sync()
        same(Set(w.onServer().keys), [ref("one"), ref("small")], "one that is too big doesn't hold up the others")
        same(out?.status.waiting, 1, "and is counted")
        let puts = w.server.count("put")
        await w.macs[0].sync()
        same(w.server.count("put"), puts, "and isn't sent each time")
        w.macs[0].shelf.set(lecture("big", text: "shorter"))
        await w.macs[0].sync()
        same(w.onServer().count, 3, "until it changes")

        w = await pair()
        w.server.allowed = 400
        w.macs[0].shelf.set(lecture("more", text: String(repeating: "y", count: 400)))
        w.macs[1].edit("one") { $0.fields["name"] = "\"Tale\"" }
        await w.macs[1].sync()
        out = await w.macs[0].sync()
        same(out?.status.phase, .trouble(AccountEngine.sentence(.full)), "a full account is said")
        same(w.macs[0].shelf.items[ref("one")]?.fields["name"], "\"Tale\"", "and downloads go on")
        w.server.allowed = 1 << 20
        _ = await w.quiet()
        same(w.differs(), "", "with room it goes on")

        w = await pair()
        let bad = FakeAccountSealer(key: "key").recordID(ref("bad"))
        w.server.refuse[bad] = .other("strange")
        w.macs[0].shelf.set(lecture("bad")); w.macs[0].shelf.set(lecture("good"))
        w.macs[0].shelf.set(lecture("unreadable")); w.macs[0].shelf.broken = [ref("unreadable")]
        _ = await w.quiet()
        same(Set(w.onServer().keys), [ref("one"), ref("good")], "one that fails doesn't hold up the others")
        w.server.refuse = [:]
        w.macs[0].shelf.broken = []
        _ = await w.quiet()
        same(w.differs(), "", "and is tried again")
    }

    func network() async {
        let w = await pair(), a = w.macs[0]
        w.server.fails = .offline
        let waits = [await a.sync()?.wait, await a.sync()?.wait, await a.sync()?.wait]
        same(waits, [60, 120, 240], "without a network it waits longer each time")
        w.server.fails = .busy(90)
        var out = await a.sync()
        same(out?.wait, 90, "the server says how long to wait")
        w.server.fails = nil
        let calls = w.server.calls.count
        out = await a.sync()
        same(w.server.calls.count, calls, "and isn't called before, also when asked")
        check(out?.mustWait == true, "which the page can see")
        a.now += 91
        out = await a.sync()
        same(out?.status.phase, .working, "and then it goes on")
        w.server.fails = .signedOut
        out = await a.sync()
        same(out?.status.phase, .paused(AccountEngine.sentence(.signedOut)), "signed out is a pause")
        same(out?.wait, nil, "without looking again by itself")
        same(a.shelf.items.count, 1, "and the lectures stay")
        w.server.fails = nil

        // Lost answers
        a.edit("one") { $0.text = Data("sent".utf8) }
        w.server.losePut = 1
        await a.sync()
        a.edit("one") { $0.text = Data("sent, and edited".utf8) }
        _ = await w.quiet()
        same(w.macs.map { $0.shelf.besides }, [0, 0], "an edit after a lost answer isn't a second version")
        same(w.onServer()[ref("one")]?.text, Data("sent, and edited".utf8), "and goes on top")
        same(w.server.now.records.values.first?.rev, 3, "each version once")
        a.shelf.delete(ref("one"))
        w.server.losePut = 1
        await a.sync()
        _ = await w.quiet()
        same(w.differs(), "", "the lost answer to a deletion is nothing either")
        same(w.onServer().count, 0, "and it is deleted")

        // The network goes away after each number of calls
        for n in 0..<14 {
            let w = await pair([lecture("one"), lecture("two")])
            w.macs[0].edit("one") { $0.text = Data("a".utf8) }
            w.macs[0].shelf.set(lecture("three"))
            w.macs[1].edit("two") { $0.text = Data("b".utf8) }
            for m in w.macs { w.server.offlineAfter = n; await m.sync() }
            w.server.offlineAfter = nil
            _ = await w.quiet()
            check(w.differs().isEmpty && w.onServer().count == 3 && w.macs.allSatisfy { $0.shelf.besides == 0 }, "offline after \(n) calls ends the same")
        }
    }

    func memory() async {
        for what in ["missing", "damaged", "older"] {
            let w = await pair([lecture("one"), lecture("two"), lecture("three")])
            let a = w.macs[0], old = try? Data(contentsOf: a.file)
            a.edit("one") { $0.text = Data("a1".utf8) }
            w.macs[1].edit("two") { $0.text = Data("b1".utf8) }
            _ = await w.quiet()
            switch what {
            case "missing": try? FileManager.default.removeItem(at: a.file)
            case "damaged": try? Data("{\"entries\":".utf8).write(to: a.file)
            default: try? old?.write(to: a.file)
            }
            a.restart()
            let last = w.server.now.last
            check(await w.quiet(), "a \(what) memory comes to rest")
            same(w.server.now.last, last, "nothing is sent again with a \(what) memory")
            same(w.differs(), "", "and nothing is lost, \(what)")
            same(w.macs.map { $0.shelf.items.count }, [3, 3], "or there twice, \(what)")
            same(a.engine.agreeToUpload(), true, "and it can go on, \(what)")

            // Lost with an edit under way
            w.macs[1].edit("one") { $0.text = Data("b2".utf8) }
            await w.macs[1].sync()
            a.edit("one") { $0.text = Data("a2".utf8) }
            try? FileManager.default.removeItem(at: a.file)
            a.restart()
            await a.join()
            _ = await w.quiet()
            let texts = Set(w.onServer().values.compactMap { $0.text.map { String(decoding: $0, as: UTF8.self) } })
            check(texts.isSuperset(of: ["a2", "b2"]), "both edits are there, \(what)")
            same(w.differs(), "", "on every Mac, \(what)")
        }
        // It says that all was read, and doesn't know of a record
        let w = await pair()
        var holey = w.macs[0].memory
        holey.entries = [:]
        try? JSONEncoder().encode(holey).write(to: w.macs[0].file)
        w.macs[0].edit("one") { $0.fields["name"] = "\"Later\"" }
        _ = await w.quiet()
        check(w.differs().isEmpty && w.onServer().values.contains { $0.fields["name"]?.contains("Later") == true }, "a memory with a hole finds what it doesn't know")
        let second = AccountEngine(server: w.server, sealer: FakeAccountSealer(key: "key"), shelf: w.macs[0].shelf, folder: w.macs[0].folder)
        same(try? await second.sync().status.phase, .trouble(AccountEngine.otherCopy), "only one copy of Lectern does this")
        let mode = (try? FileManager.default.attributesOfItem(atPath: w.macs[0].file.path)[.posixPermissions] as? NSNumber)?.intValue
        same(mode, 0o600, "nobody else can read the memory")
    }

    /// A little of everything: a merge, two versions, a deletion each way, an edit against a deletion, something new.
    func busyPair(restored: Bool) async -> World {
        let w = await pair([lecture("merge"), lecture("both"), lecture("gone"), lecture("gone there"), lecture("edited"), lecture("plain")])
        let backup = w.server.now
        if restored {
            w.macs[0].edit("plain") { $0.text = Data("after the backup".utf8) }
            _ = await w.quiet()
            w.server.restore(backup)
        }
        let (a, b) = (w.macs[0], w.macs[1])
        b.edit("merge") { $0.fields["name"] = "\"From b\"" }
        b.edit("both") { $0.text = Data("b".utf8) }
        b.edit("edited") { $0.text = Data("edited by b".utf8) }
        b.shelf.delete(ref("gone there"))
        b.shelf.set(lecture("new there"))
        await b.sync()
        a.edit("merge") { $0.fields["class"] = "\"From a\"" }
        a.edit("both") { $0.text = Data("a".utf8) }
        a.shelf.delete(ref("gone"))
        a.shelf.delete(ref("edited"))
        a.shelf.set(lecture("new here"))
        a.seen = [:]
        return w
    }

    func cutEverywhere(_ what: String, restored: Bool = false, then: (World) -> Void = { _ in }) async {
        let calm = await busyPair(restored: restored)
        await calm.macs[0].sync()
        let steps = calm.macs[0].seen
        _ = await calm.quiet()
        let want = calm.contents()
        same(calm.differs(), "", "\(what): the undisturbed run agrees")
        var never = AccountEngine.steps.filter { steps[$0] == nil }
        never.removeAll { ["start", "started", "restored"].contains($0) }
        same(never, [], "\(what): it comes by every step")
        for (step, times) in steps.sorted(by: { $0.key < $1.key }) {
            var bad: [String] = []
            for n in 1...times {
                let w = await busyPair(restored: restored)
                w.macs[0].cut = (step, n)
                await w.macs[0].sync()
                if w.macs[0].cut != nil { bad.append("\(n) was never reached") }
                then(w)
                w.macs[0].restart()
                await w.macs[0].join()
                if await !w.quiet() { bad.append("\(n) never rests") }
                if w.contents() != want { bad.append("\(n) ends differently: \(w.contents()[0]) INSTEAD OF \(want[0])") }
                if !w.differs().isEmpty { bad.append("\(n): \(w.differs())") }
            }
            same(bad, [], "\(what): cut off at \(step), \(times) times")
        }
    }

    func cuts() async {
        await cutEverywhere("cut")
        await cutEverywhere("cut after a restore", restored: true)
        // The very first pass
        for step in ["hello", "start", "started", "epoch", "intend", "put", "saved", "tidy"] {
            let w = World(folder)
            w.macs[0].shelf.set(lecture("one"))
            w.macs[0].cut = (step, 1)
            await w.macs[0].join(); await w.macs[0].join()
            _ = await w.quiet()
            check(w.differs().isEmpty && w.server.epochs == 1 && w.server.now.last == 1, "a first pass cut off at \(step)")
        }
    }

    /// The same, and what is remembered is lost with it. A deletion may come back then, but no content is lost or there twice.
    func cutsLost() async {
        let calm = await busyPair(restored: false)
        await calm.macs[0].sync()
        for (step, times) in calm.macs[0].seen.sorted(by: { $0.key < $1.key }) {
            var bad: [String] = []
            for n in 1...times {
                let w = await busyPair(restored: false)
                w.macs[0].cut = (step, n)
                await w.macs[0].sync()
                try? FileManager.default.removeItem(at: w.macs[0].file)
                w.macs[0].restart()
                await w.macs[0].join()
                if await !w.quiet() { bad.append("\(n) never rests") }
                if !w.differs().isEmpty { bad.append("\(n): \(w.differs())") }
                let all = w.onServer().values, texts = all.compactMap { $0.text.map { String(decoding: $0, as: UTF8.self) } }
                for t in ["a", "b", "edited by b"] where texts.filter({ $0 == t }).count != 1 { bad.append("\(n): «\(t)» is there \(texts.filter { $0 == t }.count) times") }
                let names = all.map { $0.fields.values.joined() }.joined()
                if !names.contains("From a") || !names.contains("From b") { bad.append("\(n): a merged field is lost") }
            }
            same(bad, [], "memory lost at \(step), \(times) times")
        }
    }

    // MARK: random

    func random() async { await many(seeds: 1...150, restores: false) }
    func randomRestored() async { await many(seeds: 1001...1100, restores: true) }

    func many(seeds usual: ClosedRange<UInt64>, restores: Bool) async {
        // LECTERN_ACCOUNT_SEEDS=5000: as many others, from there on
        let from = ProcessInfo.processInfo.environment["LECTERN_ACCOUNT_SEEDS"].flatMap { UInt64($0) } ?? usual.lowerBound
        let seeds = from...(from + UInt64(usual.count) - 1)
        var bad: [String] = []
        for seed in seeds {
            let what = await story(seed, restores: restores)
            if !what.isEmpty { bad.append("seed \(seed): \(what)") }
        }
        same(bad.count, 0, "\(seeds.count) random stories on three Macs\(restores ? " with restored backups" : "")")
        bad.prefix(8).forEach { print("     " + $0) }
    }

    /// Every edit writes a word that is nowhere else. In the end each word must be somewhere, but for those that a person replaced
    /// knowingly, and drafts that an accurate transcript replaced.
    func story(_ seed: UInt64, restores: Bool) async -> String {
        var dice = Dice(seed), words = 0, replaced: Set<String> = [], drafts: [String: String] = [:], accurate: Set<String> = [], log: [String] = []
        let w = World(folder, ["a", "b", "c"])
        for m in w.macs { await m.join() }
        var backup = w.server.now, oldMemory: [String: Data] = [:]
        func word() -> String { words += 1; return "w\(words)." }
        /// The words in a version. A second version has a longer name.
        func inside(_ s: String) -> [String] { s.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "." }).map(String.init).filter { $0.hasPrefix("w") && $0.hasSuffix(".") } }
        for _ in 0..<50 {
            let at = dice.below(3), m = w.macs[at], other = w.macs[(at + 1 + dice.below(2)) % 3], refs = m.shelf.items.keys.sorted { $0.id < $1.id }
            let name = m.shelf.mac
            switch dice.below(18) {
            case 0, 1:
                let t = word(), id = "l\(words)"
                var i = lecture(id, name: word(), text: t, course: word())
                i.rank = 1
                drafts[t] = id
                m.shelf.set(i)
                log.append("\(name) new \(id)")
            case 2...4 where !refs.isEmpty:
                let r = refs[dice.below(refs.count)], field = dice.one(in: 2) ? "name" : "class", new = word()
                m.edit(r.id) { replaced.formUnion(inside($0.fields[field] ?? "")); $0.fields[field] = "\"\(new)\"" }
                log.append("\(name) \(field) of \(r.id) is \(new)")
            case 5...6 where !refs.isEmpty:
                let r = refs[dice.below(refs.count)], new = word()
                m.edit(r.id) {
                    replaced.formUnion(inside(String(decoding: $0.text ?? Data(), as: UTF8.self)))
                    $0.text = Data(new.utf8)
                    if $0.rank == 1, dice.one(in: 4) { $0.rank = 3 }
                    if $0.rank == 3 { accurate.insert(r.id) } else { drafts[new] = r.id }
                }
                log.append("\(name) text of \(r.id) is \(new)")
            case 7 where !refs.isEmpty:
                let r = refs[dice.below(refs.count)]
                m.shelf.delete(r)
                log.append("\(name) deletes \(r.id)")
            case 8 where !refs.isEmpty && dice.one(in: 2):
                let r = refs[dice.below(refs.count)]
                m.shelf.remove(r)
                log.append("\(name) misses \(r.id)")
            case 9:
                m.cut = (AccountEngine.steps[dice.below(AccountEngine.steps.count)], 1 + dice.below(3))
                m.seen = [:]
                log.append("\(name) cut at \(m.cut!)")
                await m.sync()
                m.cut = nil
            case 10:
                w.server.offlineAfter = dice.below(6)
                log.append("\(name) offline after \(w.server.offlineAfter!)")
                await m.sync()
                w.server.offlineAfter = nil
            case 11:
                w.server.losePut = 1 + dice.below(2)
                log.append("\(name) loses an answer")
                await m.sync()
                w.server.losePut = nil
            case 12 where dice.one(in: 3):
                log.append("\(name) memory")
                if dice.one(in: 2), let old = oldMemory[name] { try? old.write(to: m.file) } else { try? FileManager.default.removeItem(at: m.file) }
                m.restart()
                await m.join()
            case 13 where dice.one(in: 2):
                if restores, dice.one(in: 2) { w.server.restore(backup); log.append("restore") } else {
                    backup = w.server.now
                    log.append("backup")
                    oldMemory[name] = try? Data(contentsOf: m.file)
                }
            case 14...15:
                let after = dice.below(5)
                log.append("\(name) syncs, and \(other.shelf.mac) before its call \(after)")
                w.server.meanwhile = (after, { await other.sync() })
                await m.sync()
                w.server.meanwhile = nil
            default:
                log.append("\(name) syncs")
                m.now += Double(dice.below(4000))
                await m.sync(now: dice.one(in: 2))
            }
        }
        for m in w.macs { await m.join() }
        guard await w.quiet(25) else { return "never comes to rest\n" + log.joined(separator: "\n") }
        for m in w.macs { _ = m.engine.bringBackMissing() }
        guard await w.quiet(25) else { return "never comes to rest in the end\n" + log.joined(separator: "\n") }
        if !w.differs().isEmpty { return w.differs() + "\n" + log.joined(separator: "\n") }
        var found: Set<String> = []
        for i in w.macs.flatMap({ Array($0.shelf.items.values) + $0.shelf.trashed }) {
            for f in i.fields.values { found.formUnion(inside(f)) }
            found.formUnion(inside(String(decoding: i.text ?? Data(), as: UTF8.self)))
        }
        let lost = (1...max(words, 1)).map { "w\($0)." }.filter { t in
            words > 0 && !found.contains(t) && !replaced.contains(t) && !(drafts[t].map { accurate.contains($0) } ?? false)
        }
        return lost.isEmpty ? "" : "lost \(lost)\n" + log.joined(separator: "\n")
    }
}

/// 0 when all is well. `folder` is used for what the engines remember.
func accountSyncSelftest(_ folder: URL) -> Int32 {
    setvbuf(stdout, nil, _IOLBF, 0)
    let checks = AccountSyncChecks(folder.appendingPathComponent("account-sync-\(ProcessInfo.processInfo.processIdentifier)"))
    let only = ProcessInfo.processInfo.environment["LECTERN_ACCOUNT_PART"]
    let parts = checks.parts.filter { only == nil || $0.0 == only }
    guard !parts.isEmpty else {
        print("There is no such part. There are: " + checks.parts.map(\.0).joined(separator: " "))
        return 2
    }
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        for (_, part) in parts { await part() }
        done.signal()
    }
    done.wait()
    try? FileManager.default.removeItem(at: checks.folder)
    print("\(checks.made) checks, \(checks.failed) failed")
    return checks.failed == 0 ? 0 : 1
}

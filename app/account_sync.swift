// The optional account: what goes where, in which order, and what to remember. See account_types.swift and
// research_notes/accounts/protocol.md.
//
// One pass (AccountEngine.sync) does all there is to do now, and can be cut off anywhere. What makes that safe:
//   - Every write, on the server and on this Mac, says which version it replaces, and is refused if there is another one by then.
//   - What is remembered is the last version that this Mac and the server had in common. It is changed only after both have it.
//   - A write to the server is noted down before it is sent. When its answer is lost, its writeID on the server says that it arrived.
//   - Without the memory, equal content is recognised, and different content counts as changed on both sides. Nothing is lost by that.
//   - A thing that isn't on this Mac says nothing. Only AccountShelf.deletions() does.
// Nothing here writes to a log.
import CryptoKit
import Foundation

/// What the engine remembers between two passes, in one file. `keyCheck` says which account it is about: for another one it isn't used.
struct AccountMemory: Codable, Equatable {
    /// What a version contains, with a hash in place of the text.
    struct Print: Codable, Equatable {
        var fields: [String: String]
        var text: String?
        var rank: Int
        init(_ item: AccountItem) {
            fields = item.fields
            text = item.text.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
            rank = item.rank
        }
    }
    /// A write that was sent, or was about to be.
    struct Pending: Codable, Equatable {
        var writeID: String
        var base: Int64
        var content: Print?             // nil: a deletion
    }
    struct Entry: Codable, Equatable {
        var ref: AccountRef?            // nil: a record that was never opened here
        // The last version that this Mac and the server had in common
        var rev: Int64 = 0              // 0: the server has none
        var writeID = ""
        var base: Print?                // of a deleted thing: what it was before
        var deleted = false
        var mine = false                // deleted by this Mac
        var stamp: String?              // of the thing on this Mac when it was the same as `base`
        // The server's newest version, as far as it was seen
        var seq: Int64 = 0
        var open = false                // it isn't on this Mac yet
        var blocked: Blocked?           // it can't be opened, and stays as it is on both sides
        var needsYes = false            // open, because the person has not agreed to upload yet
        var wanted = false              // it is missing here and the person wants it back
        var history: [String] = []      // the writeIDs of the versions seen, newest last. After a restored backup they tell old from new
        // Since the server was restored from a backup
        var unseen = false              // the server has not shown this one yet
        var adrift = false              // `base` isn't what the server's version was made from
        var resend = false              // the server has an older one, or none
        var pending: [Pending] = []
        // Two versions
        var keeping: Print?             // is about to be put beside
        var kept: Print?                // is beside
        // What the server or this Mac didn't take
        var refused: Print?             // too big. Not sent again until it changes
        var tries = 0
        var tryAfter: Date?
    }
    enum Blocked: String, Codable { case newer, damaged }
    enum Note: String, Codable, CaseIterable { case twoVersions, cameBack, keptFromDeletion, settings, newer, damaged, tooBig }

    var keyCheck: Data?
    var epoch: String?
    var cursor: Int64 = 0               // everything up to this seq was seen
    var agreed = false                  // to upload what is on this Mac
    var entries: [String: Entry] = [:]  // by the id of the record
    var notes: [String: Int] = [:]      // what the person has yet to be told, and how often it happened
}

final class AccountEngine: @unchecked Sendable {
    struct Outcome: Equatable {
        var status = AccountStatus()    // without the email address, which the engine doesn't know
        var wait: TimeInterval?         // look again after this many seconds. nil: at the usual time, or not before the person did something
        var mustWait = false            // and not before, because the server asked for it
        var failed = false              // the server did not answer as it should
        var missing = 0                 // things of the account that aren't on this Mac, see bringBackMissing
    }

    /// The places where a pass can be cut off, for the tests. `step` is called with each name right before or after what it is about.
    static let steps = ["hello", "start", "started", "epoch", "changes", "take", "write", "written", "keep", "kept", "trash", "trashed", "page",
                        "restored", "intend", "put", "saved", "delete", "deleted", "forget", "forgotten", "tidy"]

    private typealias Entry = AccountMemory.Entry
    private typealias Print = AccountMemory.Print
    /// This one thing has to wait. The others go on.
    private struct Later: Error { var why: String }
    /// The pass ends here, for a reason on this Mac.
    private struct Stop: Error { var why: String }

    private let server: AccountServer, sealer: AccountSealer
    var shelf: AccountShelf             // changed only between two passes
    private let folder: URL, flushes: Bool, piece: Int
    private let clock: () -> Date, step: (String) throws -> Void
    /// While a pass is under way.
    var onStatus: (AccountStatus) -> Void = { _ in }

    private var memory = AccountMemory(), damaged = false
    private var status = AccountStatus(phase: .syncing)
    private var lock: Int32 = -1
    private let gate = NSLock()
    private var running = false
    private var failures = 0, notBefore: Date?, pageSize = 50, retriedBlocked = false
    private var fullSince: Date?, fullAt: Int64 = -1
    private var readable: [AccountRef: String] = [:]   // the stamp with which something the account doesn't know could be read

    // Of one pass
    private var here: [AccountRef: String] = [:]    // what is on this Mac, with its stamp. "": just written
    private var gone: Set<AccountRef> = []          // what the person deleted everywhere
    private var trouble: String?, soon = false, again = false, slow = false
    private var tried: Set<String> = []             // waits for the next pass
    private var same: Set<String> = []              // just taken from the server as it is
    private var conflicts: Set<String> = []
    private var prints: [AccountRef: AccountMemory.Print] = [:]   // of things the account doesn't know, so that they are read once
    private var sent = 0, offlines = 0, strange = 0, askFor: Set<String> = []

    /// `sealer` has the person's key. An account that isn't started yet is started with it.
    init(server: AccountServer, sealer: AccountSealer, shelf: AccountShelf, folder: URL, flushes: Bool = true, piece: Int = 100,
         clock: @escaping () -> Date = { Date() }, step: @escaping (String) throws -> Void = { _ in }) {
        (self.server, self.sealer, self.shelf, self.folder) = (server, sealer, shelf, folder)
        (self.flushes, self.piece, self.clock, self.step) = (flushes, max(1, piece), clock, step)
    }
    deinit { release() }

    // MARK: a pass

    /// Throws only when it was cut off: by a test, or because the app quits. `now`: the person asked, so nothing is put off.
    func sync(now: Bool = false) async throws -> Outcome {
        var out = Outcome()
        guard enter() else { out.status = status; out.wait = 2; return out }
        defer { leave() }
        if let t = notBefore, t > clock(), t.timeIntervalSince(clock()) <= Self.longestBusy {
            // Also when the person asked: the server said so.
            status.phase = .trouble(Self.sentence(.busy(0)))
            out.status = status
            (out.wait, out.mustWait) = (t.timeIntervalSince(clock()), true)
            return out
        }
        notBefore = nil
        guard hold() else {
            status.phase = .trouble(Self.otherCopy)
            (out.status, out.wait) = (status, 60)
            return out
        }
        (trouble, soon, slow, sent, offlines, strange) = (nil, false, false, 0, 0, 0)
        (tried, same, conflicts, askFor, prints) = ([], [], [], [], [:])
        if now { fullSince = nil }
        status.phase = .syncing
        onStatus(status)
        var phase: AccountStatus.Phase?
        do {
            try load()
            var rounds = 0
            while true {
                do {
                    phase = try await pass(now: now)
                    break
                } catch AccountError.wrongEpoch where rounds < 2 { rounds += 1 }   // reset or restored while we were at it: from the start
            }
        } catch let e as AccountError {
            switch e {
            case .busy(let s):
                let wait = s.isFinite ? min(max(s, 1), Self.longestBusy) : 60
                (out.wait, out.mustWait) = (wait, true)
                notBefore = clock().addingTimeInterval(wait)
                phase = .trouble(Self.sentence(e))
            case .signedOut, .notAllowed: phase = .paused(Self.sentence(e))
            default:
                slow = true
                phase = .trouble(Self.sentence(e))
            }
        } catch let e as Stop {
            slow = true
            phase = .trouble(e.why)
        }
        failures = slow ? failures + 1 : 0
        out.failed = slow
        if phase == nil, let trouble { phase = .trouble(trouble) }
        if slow, out.wait == nil { out.wait = min(60 * pow(2, Double(min(failures, 6) - 1)), 1800) }
        if out.wait == nil, soon { out.wait = sent >= piece ? 1 : 15 }
        status.phase = phase ?? .working
        status.note = Self.sentence(memory.notes)
        out.missing = memory.entries.values.filter { e in !e.deleted && e.base != nil && e.ref.map { here[$0] == nil && !gone.contains($0) } == true }.count
        out.status = status
        return out
    }
    private static let longestBusy: TimeInterval = 3600

    /// Before each thing that can't be undone, and after it.
    private func at(_ name: String) throws {
        try Task.checkCancellation()
        try step(name)
    }

    /// Answers with what the person has to do, or nil.
    private func pass(now: Bool) async throws -> AccountStatus.Phase? {
        try at("hello")
        var hello = try await server.hello()
        guard hello.protocolVersion <= 1 else { return .paused("Your account needs a newer version of Lectern. Your lectures stay on this Mac.") }
        if hello.epoch == nil {
            if memory.epoch != nil, let check = memory.keyCheck, sealer.fits(check) {
                // Not started again by itself: the person may have deleted it on another Mac.
                return .paused("This account isn't on the server any more. Your lectures are still on this Mac. Sign out, and sign in again to start a new one.")
            }
            let check = try mine { try sealer.keyCheck() }
            try at("start")
            _ = try await server.start(keyCheck: check)   // nil: there is one by now, perhaps ours. The next line tells
            try at("started")
            hello = try await server.hello()
        }
        guard let epoch = hello.epoch, let check = hello.keyCheck else { throw AccountError.other("The account could not be started.") }
        (status.bytesUsed, status.bytesAllowed) = (hello.bytesUsed, hello.bytesAllowed)
        // Another Mac started the account first, or has reset it. What is remembered stays until there is a key that fits.
        guard sealer.fits(check) else { return .needsKey }
        if memory.keyCheck != check {
            memory = AccountMemory(keyCheck: check, epoch: epoch)
            (retriedBlocked, fullSince) = (false, nil)
        } else if memory.epoch != epoch || hello.lastSeq < memory.cursor {
            (memory.epoch, memory.cursor) = (epoch, 0)
            for id in memory.entries.keys {
                memory.entries[id]!.unseen = true
                memory.entries[id]!.adrift = true
            }
        }
        try remember()
        try at("epoch")

        // The deletions first: what is listed after them and is still there was put back since.
        do {
            gone = Set(try shelf.deletions())
            here = try shelf.list()
        } catch {
            try Self.passOn(error)
            throw Stop(why: Self.folderAway)
        }
        (tried, same, conflicts) = ([], [], [])   // the server may have been restored since the pass began
        var reread = false, round = 0
        repeat {
            again = false
            askFor = []
            if hello.lastSeq > memory.cursor || memory.cursor == 0 || round > 0 { try await readChanges(epoch) }
            if !conflicts.isEmpty, !reread {
                // The server has a version of these that it did not show: the memory is older than it should be.
                reread = true
                memory.cursor = 0
                try await readChanges(epoch)
            }
            conflicts = []
            try missingOnServer()
            try await readOpen(epoch, now: now)
            status.checked = clock()
            try await carryOutDeletions(epoch)
            try await upload(epoch, now: now)
            round += 1
        } while again && round < 3
        if again { soon = true }
        retriedBlocked = true
        for e in memory.entries.values where e.needsYes && e.open { if let r = e.ref { askFor.insert(Self.key(r)) } }
        try at("tidy")
        try remember(flush: true)
        // Also when the account has all there is here: what is recorded later would go up without having been asked about.
        // Not when something could not be read or compared: then `trouble` says so, and nothing goes up either.
        let compared = trouble == nil && !memory.entries.values.contains { $0.open || $0.blocked != nil }
        if !memory.agreed, !askFor.isEmpty || compared { return .asksToUpload(askFor.filter { $0.hasPrefix(AccountRef.Kind.lecture.rawValue) }.count) }
        return nil
    }

    private static func key(_ r: AccountRef) -> String { r.kind.rawValue + "/" + r.id }

    // MARK: from the server

    private func readChanges(_ epoch: String) async throws {
        while true {
            try at("changes")
            let page: AccountChanges
            do {
                page = try await server.changes(epoch: epoch, after: memory.cursor, max: pageSize)
            } catch AccountError.offline {
                pageSize = max(1, pageSize / 4)   // on a weak network a smaller piece may arrive
                throw AccountError.offline
            }
            pageSize = min(50, pageSize * 2)
            for r in page.records { try takeOrLeave(r) }
            let last = page.records.map(\.seq).max() ?? memory.cursor
            guard last > memory.cursor || !page.more else { throw AccountError.other("The server's answer makes no sense.") }
            memory.cursor = max(last, memory.cursor)
            try at("page")
            try remember()
            onStatus(status)
            if !page.more { return }
        }
    }

    /// The server's newest versions that could not be taken when they came.
    private func readOpen(_ epoch: String, now: Bool) async throws {
        for (id, e) in memory.entries.sorted(by: { $0.key < $1.key }) where !tried.contains(id) && e.seq > 0 {
            if e.blocked != nil {
                if retriedBlocked { continue }   // once for each start of Lectern, which may be a newer one
            } else {
                guard e.open, !(e.needsYes && !memory.agreed), now || !Self.waits(e, clock()) else { continue }
                // What was here and is missing stays away until it is back or wanted.
                if !e.wanted, let ref = e.ref, here[ref] == nil, e.base != nil, !e.deleted, !gone.contains(ref) { continue }
            }
            try at("changes")
            let found = try await server.changes(epoch: epoch, after: e.seq - 1, max: 1)
            guard let r = found.records.first, r.id == id else { again = true; continue }   // changed since: it comes with the others
            try takeOrLeave(r)
        }
        try remember()
    }

    private func takeOrLeave(_ r: AccountRecord) throws {
        conflicts.remove(r.id)
        do { try take(r) } catch let e as Later {
            trouble = e.why
            leave(r)
            putOff(r.id)
        }
    }

    /// It stays on the server, and is looked at again in the next pass.
    private func leave(_ r: AccountRecord, needsYes: Bool = false) {
        memory.entries[r.id, default: Entry()].open = true
        memory.entries[r.id]!.needsYes = needsYes
        memory.entries[r.id]!.seq = r.seq
        memory.entries[r.id]!.unseen = false
        tried.insert(r.id)
    }

    /// The thing on this Mac was in use, or changed at this moment. Soon again, and then every few minutes.
    private func leaveForNow(_ r: AccountRecord) {
        leave(r)
        putOff(r.id, longest: 600)
        if memory.entries[r.id]!.tries == 1 { soon = true }
    }

    private func take(_ r: AccountRecord) throws {
        var e = memory.entries[r.id] ?? Entry()
        if r.rev == e.rev, r.writeID == e.writeID, !e.wanted {   // known
            (e.seq, e.unseen, e.open, e.needsYes, e.blocked) = (r.seq, false, false, false, nil)
            if !e.resend { e.adrift = false }
            memory.entries[r.id] = e
            return
        }
        if let p = e.pending.first(where: { $0.writeID == r.writeID && r.rev == $0.base + 1 }) {   // ours, and the answer was lost
            settle(&e, r, p.content)
            e.mine = p.content == nil
            memory.entries[r.id] = e
            return
        }
        if e.adrift, !e.wanted, e.history.contains(r.writeID) {   // from the backup, and older than what this Mac has
            olderOnServer(&e, r)
            memory.entries[r.id] = e
            return
        }
        try at("take")
        let item: AccountItem
        do {
            // A version only ever gets a higher number. One that doesn't is an old one, shown again by a server that is broken or
            // lies: opening it would work, and would undo what was changed since. Nor does its bare word count that a thing was deleted.
            if !e.adrift, r.rev < e.rev || (r.rev == e.rev && r.writeID != e.writeID) { throw AccountError.damaged }
            guard !r.deleted, let body = r.body else { throw AccountError.damaged }
            item = try sealer.open(body, id: r.id, rev: r.rev)
            if item.format > 1 { throw AccountError.newer }
        } catch {
            try Self.passOn(error)
            let why: AccountMemory.Blocked = error as? AccountError == .newer ? .newer : .damaged
            if e.blocked != why { tell(why == .newer ? .newer : .damaged) }
            (e.blocked, e.seq, e.open, e.unseen) = (why, r.seq, false, false)
            memory.entries[r.id] = e
            tried.insert(r.id)
            return
        }
        let ref = item.ref, there = Print(item)
        e.ref = ref
        if item.deleted { return try takeDeletion(r, e) }
        guard let local = try read(ref) else { return try takeMissing(r, item, there, e) }
        let mineNow = Print(local)
        if mineNow == there {
            settle(&e, r, there)
            e.stamp = here[ref]
            memory.entries[r.id] = e
            same.insert(r.id)
            return
        }
        let older = e.adrift && r.rev < e.rev
        let merged = Self.merge(base: e.adrift ? nil : e.base, local: local, remote: item, preferLocal: older)
        if merged.conflict {
            if ref.kind != .settings {
                guard memory.agreed else {
                    memory.entries[r.id] = e
                    return leave(r, needsYes: true)
                }
                memory.entries[r.id] = e
                try keepBeside(older ? item : local, id: r.id)
                e = memory.entries[r.id]!
            }
        }
        let result = Print(merged.item)
        if result != mineNow { guard try write(merged.item, over: local, r, e) else { return } }
        if merged.conflict, ref.kind == .settings { tell(.settings) }
        settle(&e, r, there)
        memory.entries[r.id] = e
        if result == there { same.insert(r.id) } else { same.remove(r.id) }
    }

    /// The server has a version, and the thing isn't on this Mac.
    private func takeMissing(_ r: AccountRecord, _ item: AccountItem, _ there: Print, _ entry: Entry) throws {
        var e = entry
        let deletedHere = gone.contains(item.ref)
        if let base = e.base, base == there {
            if e.deleted, e.adrift {   // another Mac sent again what was deleted here before the server was restored
                olderOnServer(&e, r)
                memory.entries[r.id] = e
                return
            }
            if deletedHere || !(e.deleted || e.wanted) {   // the same content as before. A deletion goes on top of it
                settle(&e, r, there)
                memory.entries[r.id] = e
                return
            }
        } else if e.base != nil, !e.deleted, !deletedHere, !e.wanted {
            // It was here and is missing. That is no deletion, and it does not come back by itself either.
            memory.entries[r.id] = e
            return leave(r)
        }
        guard try write(item, over: nil, r, e) else { return }
        if e.deleted, e.mine, !deletedHere { tell(.cameBack) }   // for one that is still in `gone`, carryOutDeletions says it
        settle(&e, r, there)
        memory.entries[r.id] = e
        same.insert(r.id)
    }

    private func takeDeletion(_ r: AccountRecord, _ entry: Entry) throws {
        var e = entry
        guard let ref = e.ref, let local = try read(ref) else {
            settle(&e, r, nil)
            memory.entries[r.id] = e
            return
        }
        if e.adrift, !e.deleted, r.rev <= e.rev {   // perhaps from before what this Mac has. What is here stays
            tell(.keptFromDeletion)
            olderOnServer(&e, r)
        } else if !e.deleted, e.base == Print(local) {
            try at("trash")
            guard try onShelf({ try shelf.trash(ref, over: local) }) else {
                memory.entries[r.id] = e
                leaveForNow(r)
                return
            }
            try at("trashed")
            here[ref] = nil
            settle(&e, r, nil)
        } else {
            // Changed here since, or nobody knows: the edit wins. `upload` sends it on top of the deletion.
            tell(.keptFromDeletion)
            settle(&e, r, nil)
        }
        memory.entries[r.id] = e
    }

    /// The version of the server is what both have in common now. `content` nil: a deletion.
    private func settle(_ e: inout Entry, _ r: AccountRecord, _ content: Print?) {
        common(&e, rev: r.rev, writeID: r.writeID, content)
        e.seq = r.seq
    }

    private func common(_ e: inout Entry, rev: Int64, writeID: String, _ content: Print?) {
        var n = Entry(ref: e.ref, rev: rev, writeID: writeID, base: content ?? e.base, deleted: content == nil)
        n.mine = content == nil && e.mine
        n.seq = e.seq
        n.history = Array((e.history.filter { $0 != writeID } + [writeID]).suffix(12))
        n.refused = e.refused
        e = n
    }

    /// What this Mac has is newer. `upload` and `carryOutDeletions` send it again, on top of the server's.
    private func olderOnServer(_ e: inout Entry, _ r: AccountRecord) {
        (e.rev, e.writeID, e.seq) = (r.rev, r.writeID, r.seq)
        (e.resend, e.unseen, e.open, e.needsYes, e.blocked, e.pending) = (true, false, false, false, nil, [])
    }

    /// After a restored backup, once everything was read: what the server did not show is not there.
    private func missingOnServer() throws {
        guard memory.entries.values.contains(where: \.unseen) else { return }
        try at("restored")
        for (id, e) in memory.entries where e.unseen {
            if e.base == nil { memory.entries[id] = nil; continue }
            var n = e
            (n.rev, n.writeID, n.seq, n.unseen, n.open, n.needsYes, n.wanted, n.blocked, n.pending) = (0, "", 0, false, false, false, false, nil, [])
            n.resend = true
            memory.entries[id] = n
        }
        try remember()
    }

    // MARK: two versions

    struct Merged { var item: AccountItem, conflict: Bool }

    /// Fields one by one, the text as a whole. Where both changed the same, the server's counts (or with `preferLocal` this Mac's), and
    /// `conflict` says that the other one has to be kept. Without a `base` whatever differs was changed on both sides.
    static func merge(base: AccountMemory.Print?, local: AccountItem, remote: AccountItem, preferLocal: Bool = false) -> Merged {
        var out = remote, conflict = false
        for key in Set(local.fields.keys).union(remote.fields.keys) {
            let b = base?.fields[key], l = local.fields[key], r = remote.fields[key]
            if l == r || (base != nil && l == b) { continue }   // as the server has it
            if base != nil && r == b { out.fields[key] = l; continue }
            guard let l else { continue }                       // removed on one side and changed on the other: the change stays
            guard r != nil else { out.fields[key] = l; continue }
            conflict = true
            if preferLocal { out.fields[key] = l }
        }
        let lp = Print(local), rp = Print(remote)
        var takeLocal = false
        if lp.text == rp.text {
            out.rank = max(local.rank, remote.rank)
        } else if let base, lp.text == base.text, lp.rank == base.rank {
        } else if let base, rp.text == base.text, rp.rank == base.rank {
            takeLocal = true
        } else if local.rank != remote.rank {
            takeLocal = local.rank > remote.rank
        } else if remote.text == nil || local.text == nil {
            takeLocal = remote.text == nil
        } else {
            conflict = true
            takeLocal = preferLocal
        }
        if takeLocal { (out.text, out.rank) = (local.text, local.rank) }
        return Merged(item: out, conflict: conflict)
    }

    /// Once for each version, also when the pass is cut off right after it.
    private func keepBeside(_ item: AccountItem, id: String) throws {
        let content = Print(item)
        guard memory.entries[id]!.kept != content else { return }
        let cutOff = memory.entries[id]!.keeping == content
        if cutOff || memory.entries[id]!.base == nil, let ref = try leftBeside(item, content, anyName: cutOff) {
            here[ref] = here[ref] ?? ""
        } else if !memory.entries.contains(where: { $0.key != id && !$0.value.deleted && $0.value.base == content
                                                    && $0.value.ref?.kind == item.ref.kind }) {
            memory.entries[id]!.keeping = content
            try remember()
            try at("keep")
            let ref = try onShelf { try shelf.keepBeside(item) }
            try at("kept")
            here[ref] = ""
        }
        (memory.entries[id]!.keeping, memory.entries[id]!.kept) = (nil, content)
        tell(.twoVersions)
        try remember()
    }

    /// The second version from a pass that was cut off before it could note it down, or from before the memory was lost. The shelf may have
    /// added something to its name.
    private func leftBeside(_ item: AccountItem, _ content: Print, anyName: Bool) throws -> AccountRef? {
        let name = content.fields["name"] ?? "", start = name.hasSuffix("\"") ? String(name.dropLast()) : name
        for ref in here.keys.sorted(by: { $0.id < $1.id }) where ref.kind == item.ref.kind && ref != item.ref {
            guard memory.entries[sealer.recordID(ref)]?.base == nil else { continue }
            if prints[ref] == nil { prints[ref] = try read(ref).map { Print($0) } }
            guard var p = prints[ref], anyName || (p.fields["name"] ?? "").hasPrefix(start) else { continue }
            p.fields["name"] = content.fields["name"]
            if p == content { return ref }
        }
        return nil
    }

    // MARK: to the server

    private func carryOutDeletions(_ epoch: String) async throws {
        for ref in gone.sorted(by: { Self.key($0) < Self.key($1) }) {
            let id = sealer.recordID(ref), e = memory.entries[id]
            do {
                if try read(ref) != nil {
                    tell(.cameBack)   // because it was changed on another Mac, or the person put it back
                } else if let e {
                    if e.open || e.blocked != nil { status.waiting += 1; continue }   // its newest version was not seen here yet
                    if !e.deleted, e.rev > 0 {
                        guard try await putDeletion(id, epoch) else { continue }
                    } else if !e.deleted {
                        (memory.entries[id]!.deleted, memory.entries[id]!.mine) = (true, true)
                    }
                }
                try remember()
                try at("forget")
                try onShelf { try shelf.forget(ref) }
                try at("forgotten")
                gone.remove(ref)
            } catch let e as Later { trouble = e.why }
        }
        // Deleted before the server was restored
        for (id, e) in memory.entries.sorted(by: { $0.key < $1.key }) where e.deleted && e.resend && e.ref.map({ here[$0] == nil }) != false {
            if e.rev > 0 { _ = try await putDeletion(id, epoch) } else { memory.entries[id]!.resend = false }
        }
    }

    private func putDeletion(_ id: String, _ epoch: String) async throws -> Bool {
        do { return try await put(id, epoch, item: nil, stamp: nil) } catch let e as Later {
            trouble = e.why
            return false
        }
    }

    private func upload(_ epoch: String, now: Bool) async throws {
        func order(_ r: AccountRef) -> (Int, Int, String) {
            (memory.entries[ids[r]!]?.tries ?? 0, r.kind == .settings ? 0 : r.kind == .words ? 1 : 2, r.id)
        }
        var ids: [AccountRef: String] = [:]
        for ref in here.keys { ids[ref] = sealer.recordID(ref) }
        var left: [AccountRef] = []
        status.waiting = 0
        for (ref, stamp) in here {
            let id = ids[ref]!
            if same.contains(id) { continue }
            if let e = memory.entries[id] {
                if e.blocked != nil { continue }
                if e.open { status.waiting += 1; continue }
                if !e.deleted, !e.resend, e.rev > 0, e.stamp == stamp, !stamp.isEmpty { continue }
            }
            left.append(ref)
        }
        left.sort { order($0) < order($1) }
        let others = status.waiting + gone.count
        var stays = 0
        for (n, ref) in left.enumerated() {
            let id = ids[ref]!
            status.waiting = others + stays + left.count - n
            // What the account doesn't know goes up whatever is in it. So it isn't read when it can't go now: with 200 lectures that takes
            // longer than sending them. But once it has to be, or the person would be asked about something that can't be read.
            let new = memory.entries[id] == nil
            if new, memory.agreed, sent >= piece { soon = true; stays += 1; continue }
            if new, let stamp = here[ref], !stamp.isEmpty, readable[ref] == stamp {
                guard memory.agreed else { askFor.insert(Self.key(ref)); stays += 1; continue }
                if isFull() { trouble = Self.sentence(.full); stays += 1; continue }
            }
            do {
                guard let item = try read(ref) else { continue }
                if new { readable[ref] = here[ref] }
                let content = Print(item)
                if let e = memory.entries[id] {
                    if !e.deleted, !e.resend, e.rev > 0, e.base == content {
                        memory.entries[id]!.stamp = here[ref]
                        continue
                    }
                    if e.refused == content { stays += 1; continue }
                    if !now, Self.waits(e, clock()) { stays += 1; continue }
                }
                guard memory.agreed else { askFor.insert(Self.key(ref)); stays += 1; continue }
                if sent >= piece { soon = true; stays += 1; continue }
                if isFull() { trouble = Self.sentence(.full); stays += 1; continue }
                if memory.entries[id] == nil { memory.entries[id] = Entry(ref: ref) }
                memory.entries[id]!.ref = ref
                onStatus(status)
                if try await !put(id, epoch, item: item, stamp: here[ref]) { stays += 1 }
            } catch let e as Later {
                trouble = e.why
                stays += 1
                putOff(id)
            }
        }
        status.waiting = others + stays
    }

    /// Asked again after half an hour, or when there is room.
    private func isFull() -> Bool {
        guard let since = fullSince else { return false }
        if status.bytesUsed != fullAt || abs(clock().timeIntervalSince(since)) > 1800 { fullSince = nil; return false }
        return true
    }

    /// `item` nil: a deletion, which goes as a sealed record that says so. false: the server has another version by now, or does not take this one.
    private func put(_ id: String, _ epoch: String, item: AccountItem?, stamp: String?) async throws -> Bool {
        var e = memory.entries[id]!
        let content = item.map { Print($0) }, base = e.rev
        guard let whole = item ?? e.ref.map({ AccountItem(ref: $0, deleted: true) }) else { return false }
        let body: Data
        do { body = try sealer.seal(whole, rev: base + 1) } catch {
            try Self.passOn(error)
            throw Later(why: "Something on this Mac could not be prepared for your account. Lectern tries again by itself.")
        }
        // The same write once more keeps its writeID, so that the server knows it again.
        let write: AccountMemory.Pending
        if let last = e.pending.last, last.base == base, last.content == content { write = last } else {
            write = AccountMemory.Pending(writeID: UUID().uuidString.lowercased(), base: base, content: content)
            e.pending = Array((e.pending + [write]).suffix(8))
            memory.entries[id] = e
        }
        try at("intend")
        try remember()
        try at(item == nil ? "delete" : "put")
        let answer: AccountPut
        do {
            answer = try await server.put(epoch: epoch, id: id, baseRev: base, writeID: write.writeID, body: body)
        } catch let error as AccountError {
            try Task.checkCancellation()
            switch error {
            case .tooBig:
                (memory.entries[id]!.refused, memory.entries[id]!.pending) = (content, [])
                tell(.tooBig)
                return false
            case .full:
                (fullSince, fullAt) = (clock(), status.bytesUsed)
                trouble = Self.sentence(.full)
                return false
            case .offline:
                // Not the end of the pass: one long lecture on a weak network must not hold up the others.
                offlines += 1
                slow = true
                if offlines >= 2 { putOff(id); throw error }
                throw Later(why: Self.sentence(error))
            case .other, .damaged, .newer, .wrongCode:
                strange += 1
                if strange >= 3 { putOff(id); throw error }
                throw Later(why: Self.sentence(error))
            case .busy, .signedOut, .notAllowed, .wrongEpoch: throw error
            }
        }
        (offlines, strange) = (0, 0)
        switch answer {
        case .saved(let rev, let seq):
            try at(item == nil ? "deleted" : "saved")
            common(&e, rev: rev, writeID: write.writeID, content)
            (e.seq, e.stamp, e.mine, e.refused) = (seq, stamp?.isEmpty == true ? nil : stamp, item == nil, nil)
            memory.entries[id] = e
            // Nothing came between, so this Mac's own version need not be fetched again.
            if seq == memory.cursor + 1 { memory.cursor = seq }
            sent += 1
            return true
        case .conflict:
            // Changed since it was read. It comes with the next changes.
            conflicts.insert(id)
            again = true
            return false
        }
    }

    // MARK: this Mac

    private func read(_ ref: AccountRef) throws -> AccountItem? {
        guard here[ref] != nil else { return nil }
        return try onShelf { try shelf.read(ref) }
    }

    /// false: later. It is marked as open then.
    private func write(_ item: AccountItem, over: AccountItem?, _ r: AccountRecord, _ e: Entry) throws -> Bool {
        try at("write")
        guard try onShelf({ try shelf.write(item, over: over) }) else {
            memory.entries[r.id] = e
            leaveForNow(r)
            return false
        }
        try at("written")
        here[item.ref] = ""
        return true
    }

    private func onShelf<T>(_ work: () throws -> T) throws -> T {
        do { return try work() } catch {
            try Self.passOn(error)
            throw Later(why: "Something in your recordings folder can't be read or changed right now. Lectern tries again by itself.")
        }
    }
    private func mine<T>(_ work: () throws -> T) throws -> T {
        do { return try work() } catch {
            try Self.passOn(error)
            throw Stop(why: "The key of your account can't be used on this Mac right now. Lectern tries again by itself.")
        }
    }
    private static func passOn(_ error: Error) throws { if error is CancellationError { throw error } }

    private func putOff(_ id: String, longest: TimeInterval = longest) {
        guard var e = memory.entries[id] else { return }
        e.tries = min(e.tries + 1, 20)
        e.tryAfter = e.tries == 1 ? nil : clock().addingTimeInterval(min(120 * pow(2, Double(e.tries - 1)), longest))
        memory.entries[id] = e
    }
    private static let longest: TimeInterval = 6 * 3600
    private static func waits(_ e: AccountMemory.Entry, _ now: Date) -> Bool {
        guard let t = e.tryAfter else { return false }
        return t > now && t.timeIntervalSince(now) <= longest   // further away only when the clock was set back
    }

    // MARK: what the person asks for. Each of these only between two passes: false when one is under way, or the memory can't be used

    /// The answer to `asksToUpload`. It counts for this account only.
    func agreeToUpload() -> Bool {
        change { $0.agreed = true }
    }

    /// What `status.note` said was read.
    func clearNote() -> Bool {
        let done = change { $0.notes = [:] }
        if done { status.note = "" }
        return done
    }

    /// Fetches again what the account has and this Mac hasn't, in the next pass.
    func bringBackMissing() -> Bool {
        guard let listed = try? shelf.list(), let deleted = try? shelf.deletions() else { return false }
        return change { m in
            for (id, e) in m.entries where !e.deleted && e.seq > 0 {
                guard let ref = e.ref, listed[ref] == nil, !deleted.contains(ref) else { continue }
                (m.entries[id]!.open, m.entries[id]!.wanted, m.entries[id]!.tryAfter) = (true, true, nil)
            }
        }
    }

    /// After the account was deleted. Nothing on this Mac is touched but the engine's own file. After signing out it can stay: it is used
    /// again only for the same account.
    func forget() -> Bool {
        guard enter() else { return false }
        defer { leave() }
        guard hold() else { return false }
        memory = AccountMemory()
        status = AccountStatus(phase: .none)
        (failures, notBefore, fullSince) = (0, nil, nil)
        let file = Self.file(folder)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("account-sync.json.new"))
        try? FileManager.default.removeItem(at: file)
        return !FileManager.default.fileExists(atPath: file.path)
    }

    /// For a lost key: everything on the server is deleted, and the account starts again with the key of this engine. Safe to repeat.
    func startOver() async throws {
        let hello = try await server.hello()
        if let check = hello.keyCheck, sealer.fits(check) { return }   // done before, and the answer was lost
        guard let epoch = hello.epoch else { return }                   // the next pass starts it
        _ = try await server.reset(epoch: epoch, keyCheck: try sealer.keyCheck())
    }

    struct Exported: Equatable { var items = 0, unreadable = 0 }

    /// Everything the server has, opened, one after the other. What is changed meanwhile comes once more, and the later one counts.
    /// Uses nothing that is remembered, so it can run beside a pass.
    func export(_ hand: (AccountItem) throws -> Void) async throws -> Exported {
        let hello = try await server.hello()
        guard let epoch = hello.epoch, let check = hello.keyCheck else { return Exported() }
        guard sealer.fits(check) else { throw AccountError.damaged }
        var out = Exported(), after: Int64 = 0, seen: Set<String> = []
        while true {
            try Task.checkCancellation()
            let page = try await server.changes(epoch: epoch, after: after, max: 10)
            for r in page.records {
                after = max(after, r.seq)
                guard !r.deleted, let body = r.body, let item = try? sealer.open(body, id: r.id, rev: r.rev), item.format <= 1
                else { out.unreadable += 1; continue }
                if item.deleted { continue }
                try hand(item)
                if seen.insert(r.id).inserted { out.items += 1 }
            }
            if !page.more || page.records.isEmpty { return out }
        }
    }

    // MARK: memory

    private static func file(_ folder: URL) -> URL { folder.appendingPathComponent("account-sync.json") }

    private func enter() -> Bool {
        gate.lock()
        defer { gate.unlock() }
        if running { return false }
        running = true
        return true
    }
    private func leave() {
        gate.lock()
        running = false
        gate.unlock()
    }

    private func change(_ work: (inout AccountMemory) -> Void) -> Bool {
        guard enter() else { return false }
        defer { leave() }
        guard hold(), (try? load()) != nil, memory.keyCheck != nil else { return false }
        work(&memory)
        return (try? remember(flush: true)) != nil
    }

    /// One copy of Lectern at a time.
    private func hold() -> Bool {
        if lock >= 0 { return true }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appendingPathComponent("account-sync.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return false }
        lock = fd
        return true
    }
    func release() {
        if lock >= 0 { close(lock); lock = -1 }
    }

    private func load() throws {
        damaged = false
        memory = AccountMemory()
        let file = Self.file(folder)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        guard let data = try? Data(contentsOf: file) else { throw Stop(why: Self.ownFolder) }
        if let known = try? JSONDecoder().decode(AccountMemory.self, from: data) { memory = known } else { damaged = true }
    }

    /// Whole or not at all. `flush`: it also survives a power cut. An older memory only costs work, so that is done once for each pass.
    private func remember(flush: Bool = false) throws {
        let file = Self.file(folder), new = folder.appendingPathComponent("account-sync.json.new")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(memory)
            if !damaged, let old = try? Data(contentsOf: file), old == data { return }
            // It has titles in it, so nobody else may read it.
            try? FileManager.default.removeItem(at: new)
            guard FileManager.default.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw Stop(why: "") }
            if flush, flushes {
                let handle = try FileHandle(forWritingTo: new)
                defer { try? handle.close() }
                if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 { try handle.synchronize() }
            }
            guard rename(new.path, file.path) == 0 else { throw Stop(why: "") }
        } catch { throw Stop(why: Self.ownFolder) }
        damaged = false
    }

    // MARK: sentences

    private func tell(_ note: AccountMemory.Note) { memory.notes[note.rawValue, default: 0] += 1 }

    static func sentence(_ notes: [String: Int]) -> String {
        AccountMemory.Note.allCases.compactMap { note -> String? in
            guard let n = notes[note.rawValue], n > 0 else { return nil }
            let one = n == 1
            switch note {
            case .twoVersions: return (one ? "Something was" : "\(n) things were") + " changed on two Macs at once. Both versions were kept, side by side."
            case .cameBack: return (one ? "Something you deleted is" : "\(n) things you deleted are") + " back, because it may have been changed on another Mac since."
            case .keptFromDeletion: return (one ? "Something was" : "\(n) things were") + " deleted on another Mac and changed on this one, so it was kept."
            case .settings: return "A setting was different on two Macs. The one that reached your account first counts."
            case .newer: return (one ? "Something in your account was" : "\(n) things in your account were") + " made by a newer Lectern. Update Lectern on this Mac to get it."
            case .damaged: return (one ? "Something in your account" : "\(n) things in your account") + " can't be read. What is on this Mac stays as it is."
            case .tooBig: return (one ? "Something on this Mac is" : "\(n) things on this Mac are") + " too big for your account and only here."
            }
        }.joined(separator: " ")
    }

    static func sentence(_ e: AccountError) -> String {
        switch e {
        case .offline: return "Your account can't be reached. Lectern tries again by itself."
        case .busy: return "The server is busy and asked Lectern to wait. It goes on by itself."
        case .signedOut: return "You are signed out of your account. Sign in again to go on. Your lectures are still on this Mac."
        case .notAllowed: return "The server doesn't accept this Mac."
        case .full: return "Your account is full. New lectures stay on this Mac until there is room."
        case .wrongEpoch: return "Your account is being changed on the server. Lectern looks again by itself."
        case .tooBig: return "This is too big for your account."
        case .damaged: return "Something in your account can't be read."
        case .newer: return "Something in your account was made by a newer Lectern."
        case .wrongCode: return "The code is wrong or too old."
        case .other: return "The server did not answer as expected. Lectern tries again by itself."
        }
    }
    static let otherCopy = "Another copy of Lectern is running and looks after your account. Quit one of them."
    static let folderAway = "The folder with your recordings can't be read. Lectern looks again by itself."
    static let ownFolder = "Lectern can't use its own folder on this Mac, so your account waits."
}

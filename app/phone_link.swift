// The link to the iPhone and iPad: what to do, in which order, and what to remember. See phone_link_types.swift.
//
// One pass (PhoneLinkEngine.sync) does all there is to do now, and can be cut off anywhere. What makes that safe:
//   - The audio stays in iCloud until it is in the Inbox. Whether it is there is asked of the folder, never taken from memory.
//   - A Result says which Mac it is from. So a claim is known again after a crash, and also when what is remembered is lost.
//   - What is remembered saves work and repeated messages, and says what can't be seen any more. No recording depends on it.
import Cocoa
import CryptoKit
import IOKit
import SystemConfiguration

/// Of each part with its length, so that two that are cut differently are not the same.
func phoneDigest(_ parts: [Data]) -> String {
    var h = SHA256()
    for part in parts {
        h.update(data: Data("\(part.count):".utf8))
        h.update(data: part)
    }
    return h.finalize().map { String(format: "%02x", $0) }.joined()
}

/// What the link remembers between two passes, in one small file.
struct PhoneLinkMemory: Codable, Equatable {
    struct Entry: Codable, Equatable {
        enum Step: String, Codable {
            case claiming   // this Mac wants it or has claimed it. The audio is not here
            case arrived    // the audio is in the Inbox. The recording may still be in iCloud
            case done       // and gone from iCloud
        }
        var ticket: PhoneTicket
        var step = Step.claiming
        // What was sent last
        var state: PhoneResult.State?
        var digest: String?         // of all of it
        var stamp: String?          // of the file it came from, so that it is not read again each time
        var sentAt: Date?
        var again = false           // the zone was deleted, so it has to be sent once more
        var nowhereSince: Date?
        // An audio that did not arrive whole, or that the folder didn't take
        var tries = 0
        var tryAfter: Date?
        var why: String?
    }
    var mac = ""
    var account = ""                // "" before iCloud answered for the first time
    var macSeen: Date?              // when the Mac record was written last. nil: it is not there
    var entries: [String: Entry] = [:]   // by the id of the recording, each with its newest attempt
    var note = ""                   // for Settings while the link is off
    // Optional, because the file of an earlier version doesn't have them
    var timetable: String?          // the digest of the Timetable that was written last. nil: it is not there
    var timetableSent: Date?
}

final class PhoneLinkEngine: @unchecked Sendable {
    struct Outcome: Equatable {
        var status = PhoneLinkStatus()
        var wait: TimeInterval?     // look again after this many seconds
        var mustWait = false        // and not before, because iCloud asked for it
        var failed = false          // iCloud did not answer as it should: wait longer each time
        var turnedOff = false       // the link turned itself off, and status.note says why
    }

    /// The places where a pass can be cut off, for the tests. `step` is called with each name right before what it is about.
    static let steps = ["account", "contents", "makeZone", "mac", "macSaved", "intend", "claim", "claimed", "download", "downloaded", "put", "arrived",
                        "check", "ask", "delete", "deleted", "takeBack", "send", "sent", "tidy",
                        "timetable", "timetableSaved"]

    private let cloud: PhoneCloud
    var shelf: PhoneShelf           // changed only between two passes
    /// Makes the timetable, off the main thread. nil, or an answer of nil: nothing is known of it now, and what iCloud has stays. As `shelf`.
    var timetable: (() -> PhoneTimetableDraft?)?
    private let folder: URL, mac: String, name: String
    private let clock: () -> Date, step: (String) throws -> Void
    private let flushes: Bool
    /// While a pass is under way: a recording is arriving.
    var onStatus: (PhoneLinkStatus) -> Void = { _ in }

    private var memory = PhoneLinkMemory(), damaged = false
    private var there = PhoneCloudContents()
    private var status = PhoneLinkStatus(phase: .starting)
    private var trouble: String?, soon = false
    // The timetable has troubles of its own. They are no trouble of the link, and nothing else waits for them.
    private var timetableTrouble: String?, timetableTries = 0, timetableAfter: Date?, timetableMustWait = false
    private var lock: Int32 = -1

    init(cloud: PhoneCloud, shelf: PhoneShelf, folder: URL, mac: String, name: String, flushes: Bool = true,
         clock: @escaping () -> Date = { Date() }, step: @escaping (String) throws -> Void = { _ in }) {
        self.flushes = flushes   // false only in tests with hundreds of passes: it guards against a power cut, not against a crash
        (self.cloud, self.shelf, self.folder, self.mac, self.name, self.clock, self.step) = (cloud, shelf, folder, mac, name, clock, step)
    }
    deinit { release() }

    // MARK: a pass

    /// Throws only when it was cut off: by a test, or because the app quits. `now`: the person asked, so nothing is put off.
    func sync(now: Bool = false) async throws -> Outcome {
        var out = Outcome()
        trouble = nil; soon = false
        status.note = ""; status.arriving = nil
        guard hold() else {
            status.phase = .trouble(Self.otherCopy)
            out.status = status
            return out
        }
        do {
            try load()
            var rounds = 0
            while true {
                do {
                    if try await !pass(now: now) {
                        // Nothing of the old account goes to the new one, and nothing there is touched.
                        let note = "Another Apple Account is signed in on this Mac now, so the link to your iPhone and iPad turned itself off. "
                            + "Turn it on again to use it with this account. In the iCloud of the account from before, this Mac is still listed."
                        memory = PhoneLinkMemory(mac: mac, note: note)
                        try remember()
                        release()
                        out.status = PhoneLinkStatus(phase: .off, checked: status.checked, note: note)
                        out.turnedOff = true
                        return out
                    }
                    break
                } catch PhoneCloudError.zoneMissing where rounds < 2 { rounds += 1 }   // deleted while we were at it: from the start
            }
        } catch let e as PhoneCloudError {
            trouble = Self.sentence(e)
            if case .busy(let s) = e { out.wait = max(s, 1); out.mustWait = true } else { out.failed = true }
        }
        if out.wait == nil, soon { out.wait = 15 }
        status.arriving = nil
        status.phase = trouble.map { .trouble($0) } ?? .working
        status.note = [status.note, timetableTrouble ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        out.status = status
        return out
    }

    /// Before each thing that can't be undone, and after it.
    private func at(_ name: String) throws {
        try Task.checkCancellation()
        try step(name)
    }

    /// false: another account is signed in.
    private func pass(now: Bool) async throws -> Bool {
        try at("account")
        let account = try await cloud.account()
        if memory.account.isEmpty {
            memory.account = account
            try remember()
        } else if account != memory.account { return false }

        try at("contents")
        do {
            there = try await cloud.contents()
        } catch PhoneCloudError.zoneMissing {
            // Asked again, because a zone that is missing is also what a change of the account looks like.
            guard try await cloud.account() == memory.account else { return false }
            zoneIsGone()
            try remember()
            try at("makeZone")
            try await cloud.makeZone()
            there = try await cloud.contents()
        }
        status.checked = clock()
        // Nobody else deletes this Mac's record. When it is gone, the zone was deleted, and another device was faster to make a new one.
        if memory.macSeen != nil, there.macs[mac] == nil {
            zoneIsGone()
            try remember()   // before this Mac is there again, which would hide it
        }
        memory.note = ""
        if (memory.macSeen.map { abs(clock().timeIntervalSince($0)) } ?? .infinity) >= 24 * 3600 {
            try at("mac")
            do {
                try await cloud.save(PhoneMac(id: mac, name: name, seenAt: clock()))
                try at("macSaved")
                memory.macSeen = clock()
            } catch let e as PhoneCloudError where Self.isAboutOne(e) { trouble = Self.sentence(e) }
        }
        try remember()

        status.waiting = 0
        for r in there.recordings.values.sorted(by: { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }) {
            if r.schema > PhoneLinkNames.schema {
                status.waiting += 1
                status.note = "A recording from your iPhone or iPad needs a newer version of Lectern. It stays in iCloud until Lectern is updated."
                continue
            }
            if let res = there.results[r.id], res.attempt > r.attempt || (res.attempt == r.attempt && res.mac != mac) { continue }   // another Mac's
            do {
                if try await !take(r, now: now) { status.waiting += 1 }
            } catch let e as PhoneCloudError where Self.isAboutOne(e) {
                status.waiting += 1
                trouble = Self.sentence(e)
            }
            status.arriving = nil
        }
        try await letGo()
        adopt()
        try await tell()
        try at("tidy")
        shelf.tidy(keeping: memory.entries.values.filter { $0.step == .claiming }.map(\.ticket))
        try remember()
        try await sendTimetable(now: now)
        return true
    }

    /// Everything in the zone was deleted. What the person has the end of already is not sent once more, and what never arrived is lost
    /// with it: only its device still has it.
    private func zoneIsGone() {
        memory.macSeen = nil
        (memory.timetable, memory.timetableSent) = (nil, nil)
        for (id, e) in memory.entries {
            if e.step == .claiming || e.state == .final || e.state == .failed { memory.entries[id] = nil } else { memory.entries[id]?.again = true }
        }
    }

    // MARK: a recording on its way here

    /// Whether this Mac is through with it. false: it still waits in iCloud.
    private func take(_ r: PhoneRecording, now: Bool) async throws -> Bool {
        let ticket = PhoneTicket(id: r.id, attempt: r.attempt)
        guard let here = try? shelf.has(ticket) else {
            trouble = shelf.closed(for: r.size) ?? Self.folderAway
            return false
        }
        if !here {
            // Not claimed when there is no room for it: another Mac may have some.
            if let why = shelf.closed(for: r.size) { trouble = why; return false }
            var e = memory.entries[r.id].flatMap { $0.ticket == ticket ? $0 : nil } ?? .init(ticket: ticket)
            if !now, let after = e.tryAfter, after > clock(), after.timeIntervalSince(clock()) <= Self.longest { trouble = e.why; return false }
            status.arriving = (r.fileName as NSString).deletingPathExtension
            onStatus(status)
            e.step = .claiming
            try at("intend")
            memory.entries[r.id] = e
            try remember()
            if there.results[r.id]?.attempt != r.attempt {   // the same one is ours: a claim from before a crash
                guard try await claim(ticket) else { return false }
            }
            let place: URL
            do {
                place = try shelf.place(for: ticket)
                if FileManager.default.fileExists(atPath: place.path) { try FileManager.default.removeItem(at: place) }
            } catch { return try putOff(ticket, Self.notTaken(error)) }
            try at("download")
            do {
                try await cloud.download(r, to: place)
            } catch PhoneCloudError.missing {
                there.recordings[r.id] = nil   // letGo sees to it
                return true
            } catch PhoneCloudError.changed { soon = true; return false   // sent again just now
            } catch let e as PhoneCloudError where e == .offline || Self.isAboutOne(e) {
                // Not the end of the pass: one long recording on a weak network must not hold up the others. Without any network the next call ends it.
                try Task.checkCancellation()
                return try putOff(ticket, Self.sentence(e), longest: e == .offline ? 900 : Self.longest)
            }
            try at("downloaded")
            let size = (try? FileManager.default.attributesOfItem(atPath: place.path)[.size] as? NSNumber)?.int64Value
            guard size == r.size else {
                try? FileManager.default.removeItem(at: place)
                return try putOff(ticket, "A recording from your iPhone or iPad did not arrive whole. It is still in iCloud, and Lectern tries again by itself.")
            }
            try at("put")
            do { try shelf.put(place, r) } catch { return try putOff(ticket, Self.notTaken(error)) }
            try at("arrived")
        }
        var e = memory.entries[r.id].flatMap { $0.ticket == ticket ? $0 : nil } ?? .init(ticket: ticket)
        (e.step, e.tries, e.tryAfter, e.why) = (.arrived, 0, nil, nil)
        memory.entries[r.id] = e
        try remember()
        status.arriving = nil
        onStatus(status)
        return try await finish(ticket)
    }

    /// Saves `taken`, only on top of what is known of the server. false: another Mac was faster, or the person deleted it.
    private func claim(_ ticket: PhoneTicket) async throws -> Bool {
        let before = there.results[ticket.id]
        try at("claim")
        var saved: PhoneResult
        do {
            saved = try await cloud.save(PhoneResult(recording: ticket.id, attempt: ticket.attempt, state: .taken, transcript: nil, path: nil, message: nil,
                                                     updatedAt: later(than: before?.updatedAt), mac: mac, version: before?.version))
        } catch PhoneCloudError.changed {
            // Someone was faster. It can have been this Mac, when the answer to an earlier try was lost.
            guard let now = try await cloud.result(ticket.id), now.mac == mac, now.attempt == ticket.attempt else {
                memory.entries[ticket.id] = nil
                try remember()
                soon = true
                return false
            }
            saved = now
        } catch PhoneCloudError.missing {
            memory.entries[ticket.id] = nil
            try remember()
            soon = true
            return false
        }
        try at("claimed")
        saved.transcript = nil
        there.results[ticket.id] = saved
        memory.entries[ticket.id]?.state = saved.state
        memory.entries[ticket.id]?.digest = saved.state == .taken ? Self.digest(.taken) : nil
        memory.entries[ticket.id]?.stamp = nil
        memory.entries[ticket.id]?.sentAt = saved.updatedAt
        try remember()
        return true
    }

    /// The audio is in the Inbox. Only now the recording goes from iCloud, and only when its Result is there: without one the device would
    /// say that it lost sight of it.
    private func finish(_ ticket: PhoneTicket) async throws -> Bool {
        let id = ticket.id
        try at("check")
        let result = try await cloud.result(id)
        there.results[id] = result
        if let result, result.attempt > ticket.attempt || (result.attempt == ticket.attempt && result.mac != mac) {
            memory.entries[id] = nil   // another Mac's by now. Its audio is not ours to delete
            try remember()
            return true
        }
        if result == nil || result!.attempt < ticket.attempt {
            guard try await cloud.recording(id)?.attempt == ticket.attempt else {   // the person deleted the lecture, or sent it again
                soon = true
                return true
            }
            guard try await claim(ticket) else { return false }
        }
        try at("ask")
        if let r = try await cloud.recording(id) {
            guard r.attempt == ticket.attempt else { soon = true; return true }   // sent again since: that one has not been here
            try at("delete")
            try await cloud.deleteRecording(id)
            try at("deleted")
        }
        there.recordings[id] = nil
        memory.entries[id]?.step = .done
        try remember()
        return true
    }

    /// It stays claimed and in iCloud, and is tried again: at once the first time, and less and less often after that.
    private func putOff(_ ticket: PhoneTicket, _ why: String, longest: TimeInterval = longest) throws -> Bool {
        trouble = why
        guard var e = memory.entries[ticket.id] else { return false }
        e.tries = min(e.tries + 1, 20)
        e.tryAfter = e.tries == 1 ? nil : clock().addingTimeInterval(min(120 * pow(2, Double(e.tries - 1)), longest))
        e.why = why
        memory.entries[ticket.id] = e
        try remember()
        return false
    }
    private static let longest: TimeInterval = 6 * 3600

    /// Claims whose recording is gone from iCloud: the person deleted it before it was here.
    private func letGo() async throws {
        for (id, e) in memory.entries.sorted(by: { $0.key < $1.key }) where there.recordings[id] == nil && e.step != .done {
            if e.step == .claiming {
                guard let here = try? shelf.has(e.ticket) else { continue }
                if !here {
                    if try await giveBack(e.ticket, recordingIsGone: true) { memory.entries[id] = nil }
                    try remember()
                    continue
                }
            }
            memory.entries[id]?.step = .done
            try remember()
        }
    }

    /// Takes back our `taken`, and nothing else. false: the recording is there after all.
    private func giveBack(_ ticket: PhoneTicket, recordingIsGone: Bool) async throws -> Bool {
        try at("takeBack")
        if recordingIsGone, try await cloud.recording(ticket.id) != nil { soon = true; return false }
        if let r = try await cloud.result(ticket.id), r.mac == mac, r.attempt == ticket.attempt, r.state == .taken {
            try await cloud.deleteResult(ticket.id)
            there.results[ticket.id] = nil
        }
        return true
    }

    // MARK: what has become of the others

    /// Results of this Mac that it does not remember: the file was damaged, or the link was off for a while.
    private func adopt() {
        for (id, r) in there.results where r.mac == mac && memory.entries[id] == nil && there.recordings[id]?.attempt != r.attempt {
            memory.entries[id] = .init(ticket: PhoneTicket(id: id, attempt: r.attempt), step: .done, state: r.state, sentAt: r.updatedAt)
        }
    }

    /// Sends what changed since the last time.
    private func tell() async throws {
        for (id, e) in memory.entries where e.step != .claiming || there.recordings[id] == nil {
            if let r = there.results[id] {
                if r.mac != mac || r.attempt > e.ticket.attempt { memory.entries[id] = nil }
            } else if !e.again, e.step != .claiming {
                memory.entries[id] = nil   // the person deleted this lecture on their device. It is not to come back
            }
        }
        try remember()
        let followed = memory.entries.values.filter { $0.step != .claiming }.sorted { $0.ticket.id < $1.ticket.id }
        if followed.isEmpty { return }
        guard let progress = try? shelf.progress(of: followed.map(\.ticket)) else {
            // Nothing is known, so nothing is said.
            if trouble == nil { trouble = shelf.closed(for: 0) ?? Self.folderAway }
            return
        }
        for e in followed {
            guard let p = progress[e.ticket] else { continue }
            do { try await tell(e, p) } catch let e as PhoneCloudError where Self.isAboutOne(e) { trouble = Self.sentence(e) }
        }
    }

    private func tell(_ old: PhoneLinkMemory.Entry, _ progress: PhoneProgress) async throws {
        let id = old.ticket.id
        var e = old, json: URL?
        var result = PhoneResult(recording: id, attempt: e.ticket.attempt, state: .taken, transcript: nil, path: nil, message: nil, updatedAt: Date(), mac: mac, version: there.results[id]?.version)
        if progress != .nowhere, e.nowhereSince != nil { e.nowhereSince = nil; memory.entries[id] = e }
        switch progress {
        case .waiting: break
        case .transcribing: result.state = .transcribing
        case .draft(let file, let path): (result.state, json, result.path) = (.draft, file, path)
        case .final(let file, let path): (result.state, json, result.path) = (.final, file, path)
        case .failed(let why): (result.state, result.message) = (.failed, why)
        case .nowhere:
            // For a moment a recording is nowhere whenever it moves. Only when it stays away it was deleted.
            guard let since = e.nowhereSince, since <= clock() else {
                memory.entries[id]?.nowhereSince = clock()
                return
            }
            guard clock().timeIntervalSince(since) > 600 else { return }
            if let s = e.state, [.draft, .final, .failed].contains(s) {
                // The device has a transcript, or the reason why there is none. That the Mac cleared up takes neither away.
                if e.again { memory.entries[id] = nil }
                return
            }
            (result.state, result.message) = (.failed, "This recording isn't on your Mac any more. It was deleted there before it was transcribed.")
        }
        var stamp = "\(result.state.rawValue)|\(result.path ?? "")|\(result.message ?? "")", data: Data?
        if let json {
            guard let a = try? FileManager.default.attributesOfItem(atPath: json.path) else { return }   // renamed this moment: the next time
            stamp += "|\(a[.size] ?? 0)|\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(a[.systemFileNumber] ?? 0)"
            if e.stamp == stamp, !e.again { return }
            guard let d = try? Data(contentsOf: json) else { return }
            data = d
        }
        let digest = Self.digest(result.state, result.path, result.message, data)
        if e.digest == digest, !e.again {
            e.stamp = stamp
            memory.entries[id] = e
            return
        }
        if let data {
            // A copy: the pipeline may replace the file while it is sent, and then something else would be sent than is remembered.
            let copy = folder.appendingPathComponent("phone-link-outgoing.json")
            do { try data.write(to: copy, options: .atomic) } catch { throw Self.disk(error) }
            result.transcript = copy
        }
        defer { if let copy = result.transcript { try? FileManager.default.removeItem(at: copy) } }
        result.updatedAt = later(than: [e.sentAt, there.results[id]?.updatedAt].compactMap { $0 }.max())
        try at("send")
        do {
            let saved = try await cloud.save(result)
            try at("sent")
            there.results[id] = saved
        } catch PhoneCloudError.changed {
            soon = true   // an answer was lost, or another Mac has it now. What is there says which
            return
        } catch PhoneCloudError.missing {
            memory.entries[id] = nil   // deleted on the device just now
            try remember()
            return
        }
        (e.state, e.digest, e.stamp, e.sentAt, e.again) = (result.state, digest, stamp, result.updatedAt, false)
        memory.entries[id] = e
        try remember()
    }

    /// Now, but always later than the one before, also when the clock of this Mac was set back.
    private func later(than before: Date?) -> Date { max(clock(), before.map { $0.addingTimeInterval(1) } ?? .distantPast) }

    private static func digest(_ state: PhoneResult.State, _ path: String? = nil, _ message: String? = nil, _ transcript: Data? = nil) -> String {
        phoneDigest([Data(state.rawValue.utf8), Data((path ?? "").utf8), Data((message ?? "").utf8), transcript ?? Data()])
    }

    // MARK: the timetable

    /// The last thing of a pass, when every recording has had its turn. Only a zone that is gone and being cut off end the pass here: whatever
    /// else goes wrong is tried again later, less and less often, and the next pass comes as soon as it would have without it.
    private func sendTimetable(now: Bool) async throws {
        guard memory.macSeen != nil, let make = timetable else { return }
        if let after = timetableAfter, after > clock(), after.timeIntervalSince(clock()) <= Self.longest, timetableMustWait || !now { return }
        try Task.checkCancellation()
        guard let draft = make() else { return }
        guard let (json, digest) = draft.fitting() else { timetableTrouble = Self.timetableTooLarge; return }
        if memory.timetable == digest, let sent = memory.timetableSent, abs(clock().timeIntervalSince(sent)) < 24 * 3600 {
            (timetableTrouble, timetableTries, timetableAfter) = (nil, 0, nil)
            return
        }
        try at("timetable")
        do {
            try await cloud.save(PhoneTimetableRecord(mac: mac, json: json))
            try at("timetableSaved")
            (memory.timetable, memory.timetableSent) = (digest, clock())
            try remember()
            (timetableTrouble, timetableTries, timetableAfter, timetableMustWait) = (nil, 0, nil, false)
        } catch let e as PhoneCloudError where e != .zoneMissing {
            try Task.checkCancellation()
            timetableTries = min(timetableTries + 1, 20)
            var wait = min(120 * pow(2, Double(timetableTries - 1)), Self.longest)
            timetableMustWait = false
            if case .busy(let s) = e { wait = min(max(wait, s), Self.longest); timetableMustWait = true }
            timetableAfter = clock().addingTimeInterval(wait)
            timetableTrouble = Self.timetableSentence(e)
        }
    }

    // MARK: turning it off

    /// Gives back what was claimed and is not here, takes this Mac out of iCloud, and forgets the rest. Answers with what could not be done.
    func turnOff() async throws -> String {
        guard hold() else { return Self.otherCopy }
        defer { release() }
        var left = ""
        do {
            try load()
            // Nothing was ever written there.
            if memory.account.isEmpty, !damaged { try forget(""); return "" }
            // Written first: when Lectern quits in the middle, Settings still says how things are.
            memory.note = Self.stillListed
            try remember()
            try at("account")
            let account = try await cloud.account()
            if !memory.account.isEmpty, account != memory.account {
                left = "Another Apple Account is signed in now. In the iCloud of the account from before, this Mac is still listed."
            } else {
                try at("contents")
                there = try await cloud.contents()
                var kept = false
                for (id, r) in there.recordings {
                    guard let res = there.results[id], res.mac == mac, res.attempt == r.attempt else { continue }
                    let ticket = PhoneTicket(id: id, attempt: r.attempt)
                    do {
                        if (try? shelf.has(ticket)) == true { _ = try await finish(ticket) } else { _ = try await giveBack(ticket, recordingIsGone: false) }
                    } catch let e as PhoneCloudError where Self.isAboutOne(e) { kept = true }
                }
                // First, so that a Mac that is no longer listed has left no classes behind.
                try at("timetable")
                try await cloud.deleteTimetable(mac)
                try at("timetableSaved")
                try at("mac")
                try await cloud.deleteMac(mac)
                try at("macSaved")
                if kept { left = "A recording that this Mac had begun to fetch could not be given back. It is still in iCloud. Turn the link on again to get it, or send it again from your iPhone or iPad." }
            }
        } catch PhoneCloudError.zoneMissing {   // then nothing of this Mac is there
        } catch let e as PhoneCloudError {
            left = Self.stillListed
            if case .signedOut = e { left = "This Mac isn't signed in to iCloud. " + left }
        }
        do { try forget(left) } catch { return left.isEmpty ? Self.sentence(phoneCloudError(error)) : left }
        shelf.tidy(keeping: [])
        return left
    }

    private func forget(_ note: String) throws {
        memory = PhoneLinkMemory(mac: mac, note: note)
        try remember()
    }

    // MARK: memory

    private static func file(_ folder: URL) -> URL { folder.appendingPathComponent("phone-link.json") }

    /// What Settings says while the link is off.
    static func lastNote(in folder: URL) -> String {
        (try? Data(contentsOf: file(folder))).flatMap { try? JSONDecoder().decode(PhoneLinkMemory.self, from: $0) }?.note ?? ""
    }

    /// One copy of Lectern at a time, for as long as its link is on.
    private func hold() -> Bool {
        if lock >= 0 { return true }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appendingPathComponent("phone-link.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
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
        let file = Self.file(folder)
        guard FileManager.default.fileExists(atPath: file.path) else { memory = PhoneLinkMemory(mac: mac); return }
        let data: Data
        do { data = try Data(contentsOf: file) } catch { throw Self.disk(error) }
        guard let known = try? JSONDecoder().decode(PhoneLinkMemory.self, from: data) else {
            // What is in iCloud and in the folder says enough to go on.
            damaged = true
            memory = PhoneLinkMemory(mac: mac)
            return
        }
        // A Mac that was set up from the backup of another one has its file too. What that one claimed is not here.
        memory = known.mac == mac ? known : PhoneLinkMemory(mac: mac)
    }

    /// On the disk when it returns, whole or not at all.
    private func remember() throws {
        let file = Self.file(folder), new = folder.appendingPathComponent("phone-link.json.new")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(memory)
            if !damaged, let old = try? Data(contentsOf: file), old == data { return }
            try data.write(to: new)
            let handle = try FileHandle(forWritingTo: new)
            defer { try? handle.close() }
            if flushes, fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 { try handle.synchronize() }
            guard rename(new.path, file.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            let dir = open(folder.path, O_RDONLY | O_CLOEXEC)
            if dir >= 0 { if flushes { fsync(dir) }; close(dir) }
        } catch { throw Self.disk(error) }
        damaged = false
    }

    private static func disk(_ error: Error) -> PhoneCloudError {
        let e = phoneCloudError(error)
        if e == .diskFull { return e }
        return .other("Lectern can't use its own folder on this Mac: \(error.localizedDescription)")
    }

    // MARK: sentences

    /// An error that says nothing about the next record.
    private static func isAboutOne(_ e: PhoneCloudError) -> Bool {
        switch e {
        case .cloudFull, .diskFull, .changed, .missing, .other: return true
        default: return false
        }
    }

    static func sentence(_ e: PhoneCloudError) -> String {
        switch e {
        case .offline: return "iCloud can't be reached. Lectern tries again by itself."
        case .busy: return "iCloud is busy and asked Lectern to wait. It goes on by itself."
        case .signedOut: return "This Mac isn't signed in to iCloud. Sign in under System Settings → Apple Account, and the link goes on by itself."
        case .restricted: return "iCloud isn't allowed on this Mac, by Screen Time or by whoever manages it."
        case .accountChanged: return "The Apple Account of this Mac is changing. Lectern looks again in a moment."
        case .cloudFull: return "Your iCloud storage is full, so this Mac can't answer your iPhone or iPad, and new recordings wait in iCloud. Make some room, and the link goes on by itself."
        case .diskFull: return "This Mac's disk is full. Your recordings stay in iCloud until there is room."
        case .changed, .missing: return "Something in iCloud changed at the same moment. Lectern looks again by itself."
        case .zoneMissing: return "The place for your recordings in iCloud keeps disappearing. Lectern tries again by itself."
        case .notSetUp: return "Lectern's place in iCloud can't be used by this version. Install the latest Lectern."
        case .other(let why): return why.hasSuffix(".") ? why : why + "."
        }
    }
    /// What Settings adds. nil for what passes by itself, and what the link says anyway.
    private static func timetableSentence(_ e: PhoneCloudError) -> String? {
        switch e {
        case .offline, .busy, .accountChanged, .changed, .missing: return nil
        case .cloudFull: return "Your class times could not be sent, because your iCloud storage is full."
        default: return "Your class times could not be sent to your iPhone or iPad. " + sentence(e)
        }
    }
    static let timetableTooLarge = "Your timetable is too large to send to your iPhone or iPad, even with only the next two weeks. Recordings and transcripts are not affected."
    private static func notTaken(_ error: Error) -> String {
        let why = (error as? LocalizedError)?.errorDescription ?? (phoneCloudError(error) == .diskFull ? sentence(.diskFull) : nil)
        return why ?? "A recording from your iPhone or iPad could not be put into the Inbox. It is still in iCloud, and Lectern tries again by itself."
    }
    static let otherCopy = "Another copy of Lectern is running and looks after the link. Quit one of them."
    static let folderAway = "The folder with your recordings can't be read, so your recordings stay in iCloud until it can."
    static let stillListed = "iCloud could not be reached, so this Mac is still listed there with its class times, and your iPhone or iPad may go on sending recordings to it. "
        + "Turn the link on and off again when you are online to remove it."
}

/// While there is no folder to look at: nothing is taken and nothing is said.
struct PhoneShelfAway: PhoneShelf {
    struct Away: Error {}
    func closed(for bytes: Int64) -> String? { PhoneLinkEngine.folderAway }
    func place(for ticket: PhoneTicket) throws -> URL { throw Away() }
    func put(_ audio: URL, _ recording: PhoneRecording) throws { throw Away() }
    func has(_ ticket: PhoneTicket) throws -> Bool { throw Away() }
    func progress(of tickets: [PhoneTicket]) throws -> [PhoneTicket: PhoneProgress] { throw Away() }
    func tidy(keeping: [PhoneTicket]) {}
}

/// This Mac, for the link.
enum PhoneLinkMac {
    /// The same for as long as it is this Mac and this person's account on it. Another Mac has another one, also when it was set up from
    /// this one's backup.
    static let id: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { if service != 0 { IOObjectRelease(service) } }
        let hardware = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
        return id(hardware: hardware ?? "", home: NSHomeDirectory())
    }()
    /// A hash, so that the number of the hardware doesn't leave this Mac.
    static func id(hardware: String, home: String) -> String {
        SHA256.hash(data: Data("lectern|\(hardware)|\(home)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
    static var name: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac" }
}

/// The link as the app sees it. Everything on the main thread.
final class PhoneLinkController {
    static let shared: PhoneLinkController = {
        // A test gets the link only with an iCloud in a folder. Without one it is as in a build that can't have it.
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }) {
            let fake = env["LECTERN_PHONE_FAKE"].map { URL(fileURLWithPath: $0) }
            return PhoneLinkController(unavailable: { fake == nil ? PhoneCloudAccess.sentence : nil }, cloud: { PhoneCloudFake(fake!) })
        }
        return PhoneLinkController(unavailable: { PhoneCloudAccess.missing() }, cloud: { PhoneCloudKit(container: PhoneCloudAccess.container) },
                                   accountChanged: PhoneCloudKit.accountChanged)
    }()

    private(set) var status = PhoneLinkStatus() { didSet { if status != oldValue { onChange() } } }
    var onChange: () -> Void = {}
    /// The recordings folder. The app says so, because only it knows when the folder may be looked at.
    var shelf: () -> PhoneShelf? = { nil }
    /// How to make the timetable, asked for before each pass. nil while nothing is known of it.
    var timetable: () -> (() -> PhoneTimetableDraft?)? = { nil }
    var isOn: Bool { defaults.bool(forKey: PhoneLinkNames.onKey) }

    private let defaults: UserDefaults, folder: URL, mac: String, unavailable: () -> String?, cloud: () -> PhoneCloud
    private let accountChanged: Notification.Name?, every: TimeInterval
    private var engine: PhoneLinkEngine?
    private var work: Task<Void, Never>?, again = false, stopped = false
    private var pass: Task<Void, Never>?   // `work`, while it is a pass and not the turning off
    private var timer: Timer?, folderTimer: Timer?, observer: NSObjectProtocol?
    private var failures = 0, notBefore = Date.distantPast, turnings = 0

    /// `cloud` is called only while the link is on, or to turn it off: making one is the first thing that involves CloudKit.
    init(defaults: UserDefaults = .standard, folder: URL = lecternSupportDir, mac: String = PhoneLinkMac.id, unavailable: @escaping () -> String?,
         cloud: @escaping () -> PhoneCloud, accountChanged: Notification.Name? = nil, every: TimeInterval = 120) {
        (self.defaults, self.folder, self.mac, self.unavailable, self.cloud) = (defaults, folder, mac, unavailable, cloud)
        (self.accountChanged, self.every) = (accountChanged, every)
        if let why = unavailable() { status.phase = .unavailable(why) }
    }

    /// At launch: goes on where it was. Without the link turned on this calls nothing of CloudKit.
    func start() {
        if let why = unavailable() { status = PhoneLinkStatus(phase: .unavailable(why)); return }
        if isOn { begin() } else { status = PhoneLinkStatus(phase: .off, note: PhoneLinkEngine.lastNote(in: folder)) }
    }

    func turnOn() {
        guard unavailable() == nil, !isOn else { return }
        defaults.set(true, forKey: PhoneLinkNames.onKey)
        begin()
    }

    private func begin() {
        status = PhoneLinkStatus(phase: .starting)
        (failures, notBefore) = (0, .distantPast)
        if let accountChanged, observer == nil {
            observer = NotificationCenter.default.addObserver(forName: accountChanged, object: nil, queue: .main) { [weak self] _ in self?.check() }
        }
        check()
    }

    private func makeEngine() -> PhoneLinkEngine {
        if let engine { return engine }
        let e = PhoneLinkEngine(cloud: cloud(), shelf: PhoneShelfAway(), folder: folder, mac: mac, name: PhoneLinkMac.name)
        engine = e
        return e
    }

    /// Stops, gives back what this Mac claimed and did not get, and removes this Mac from iCloud. Answers with what could not be done, or "".
    func turnOff(_ done: @escaping (String) -> Void = { _ in }) {
        guard isOn, unavailable() == nil else { defaults.set(false, forKey: PhoneLinkNames.onKey); done(""); return }
        defaults.set(false, forKey: PhoneLinkNames.onKey)
        let e = makeEngine()
        let folderNow = shelf() ?? PhoneShelfAway(), before = work
        rest()
        status = PhoneLinkStatus(phase: .off)
        before?.cancel()
        pass = nil
        turnings += 1
        let turning = turnings
        work = Task { @MainActor [weak self] in
            await before?.value
            e.shelf = folderNow
            // Cut off only when the app quits. The note is on the disk by then.
            let left = (try? await e.turnOff()) ?? PhoneLinkEngine.stillListed
            if let self, self.turnings == turning {   // and not turned on and off once more meanwhile
                self.work = nil
                if self.isOn { self.begin() } else { self.status.note = left }
            }
            done(left)
        }
    }

    /// No more looking by itself.
    private func rest() {
        timer?.invalidate(); timer = nil
        folderTimer?.invalidate(); folderTimer = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        (observer, engine, again) = (nil, nil, false)
    }

    /// Look now: Check now, the Mac woke up, the app came to the front.
    func check() { look(now: true) }

    private func look(now: Bool) {
        guard isOn, !stopped, unavailable() == nil else { return }
        if work != nil { again = true; return }
        let wait = notBefore.timeIntervalSinceNow
        if wait > 0 { later(wait); return }   // iCloud asked for it
        timer?.invalidate()
        let e = makeEngine()
        e.shelf = shelf() ?? PhoneShelfAway()
        e.timetable = timetable()
        e.onStatus = { [weak self, weak e] s in
            DispatchQueue.main.async {
                guard let self, let e, self.engine === e, self.work != nil else { return }
                self.status = PhoneLinkStatus(phase: self.status.phase, checked: s.checked, arriving: s.arriving, waiting: s.waiting, note: self.status.note)
            }
        }
        pass = Task { @MainActor [weak self] in
            // A download can take minutes, and macOS slows down an app that nobody looks at.
            let busy = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Getting recordings from iCloud")
            var out = try? await e.sync(now: now)
            if Task.isCancelled, out?.turnedOff != true { out = nil }   // CloudKit says of a call that was cut off that there is no network
            ProcessInfo.processInfo.endActivity(busy)
            // Turned off meanwhile: turnOff waits for this, and has said already how things are.
            guard let self, self.engine === e else { return }
            (self.work, self.pass) = (nil, nil)
            guard !self.stopped else { return }
            guard let out else {   // cut off, because the folder is another one now
                self.status.arriving = nil
                self.again = false
                self.later(min(2, self.every))
                return
            }
            if out.turnedOff {
                self.defaults.set(false, forKey: PhoneLinkNames.onKey)
                self.rest()
                self.status = out.status
                return
            }
            self.status = out.status
            self.failures = out.failed ? self.failures + 1 : 0
            self.notBefore = out.mustWait ? Date().addingTimeInterval(out.wait ?? 0) : .distantPast
            if self.again {
                self.again = false
                self.later(min(out.wait ?? 2, 2))
            } else {
                self.later(out.wait ?? min(self.every * pow(2, Double(max(0, min(self.failures, 6) - 1))), 1800))
            }
        }
        work = pass
    }

    /// The recordings folder is another one now. A pass under way still puts everything into the one from before, so it is cut off. `done` is
    /// called once nothing goes there any more.
    func folderMoved(_ done: @escaping () -> Void) {
        guard let work else { done(); return }
        pass?.cancel()
        Task { @MainActor in
            await work.value
            done()
        }
    }

    private func later(_ seconds: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: max(seconds, 0.05), repeats: false) { [weak self] _ in self?.look(now: false) }
        t.tolerance = seconds / 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Something in the recordings folder changed. While something is transcribed that is all the time, so it waits a little for more.
    func folderChanged() {
        guard isOn, !stopped, folderTimer == nil, unavailable() == nil else { return }
        let t = Timer(timeInterval: min(15, every / 8), repeats: false) { [weak self] _ in
            self?.folderTimer = nil
            if self?.failures == 0 { self?.look(now: false) }   // without iCloud it changes nothing
        }
        RunLoop.main.add(t, forMode: .common)
        folderTimer = t
    }

    /// The app quits: nothing new is started. What is under way may be cut off anywhere.
    func stop() {
        stopped = true
        work?.cancel()
        rest()
    }
}

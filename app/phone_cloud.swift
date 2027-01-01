// iCloud itself: the only file that talks to CloudKit. See phone_link_types.swift.
//
// No test runs the class at the end of this file, so it decides nothing: it asks, and says what came back. How a record becomes one of our
// structs (PhoneRecords) and what an error means (phoneCloudError) is apart from it, because both can be tested without a container.
import CloudKit
import Security

/// Our structs as records, and back. What has a field missing that it can't do without is no record of ours: nil.
/// What says something about the person or their classes is in encryptedValues: with Advanced Data Protection only their own devices can read it.
/// The rest is numbers, states and random ids, plus when a Result changed and a Mac was seen. A field can't move from one to the other once
/// it is in the schema.
enum PhoneRecords {
    static let zone = CKRecordZone.ID(zoneName: PhoneLinkNames.zone, ownerName: CKCurrentUserDefaultName)
    static let recording = "Recording", result = "Result", mac = "Mac", timetable = "Timetable"
    /// Every field but the audio and the transcripts, which can be a hundred megabytes each time someone asks what is there, and the timetables,
    /// which no Mac reads.
    static let light = ["schema", "attempt", "size", "fileName", "inboxFolder", "slot", "marks", "startedAt", "timeZone", "duration",
                        "state", "path", "message", "updatedAt", "mac", "name", "seenAt"]

    static func recordingID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: id, zoneID: zone) }
    static func resultID(_ recording: String) -> CKRecord.ID { CKRecord.ID(recordName: "result-" + recording, zoneID: zone) }
    static func macID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: "mac-" + id, zoneID: zone) }

    /// The names of files are made from it, so it has to be what it says it is.
    static func isUUID(_ id: String) -> Bool { UUID(uuidString: id)?.uuidString == id }

    static func recording(_ r: CKRecord) -> PhoneRecording? {
        let schema = r["schema"] as? Int ?? 1
        guard r.recordType == recording, isUUID(r.recordID.recordName) else { return nil }
        let secret = r.encryptedValues
        let attempt = r["attempt"] as? Int, size = r["size"] as? Int64, name = secret["fileName"] as? String
        // One of a later version may lack any of them. It is still a recording, so that Settings can say that Lectern is too old for it.
        guard schema > PhoneLinkNames.schema || (attempt != nil && size != nil && name != nil) else { return nil }
        return PhoneRecording(id: r.recordID.recordName, schema: schema, attempt: attempt ?? 1, size: size ?? 0, fileName: name ?? "",
                              inboxFolder: secret["inboxFolder"] as? String, slot: secret["slot"] as? String, marks: secret["marks"] as? String,
                              startedAt: secret["startedAt"] as? Date ?? r.creationDate ?? Date(timeIntervalSince1970: 0),
                              timeZone: secret["timeZone"] as? String ?? "", duration: secret["duration"] as? Double)
    }

    static func result(_ r: CKRecord) -> PhoneResult? {
        let name = r.recordID.recordName
        guard r.recordType == result, name.hasPrefix("result-"), isUUID(String(name.dropFirst(7))), let attempt = r["attempt"] as? Int else { return nil }
        return PhoneResult(recording: String(name.dropFirst(7)), attempt: attempt,
                           state: (r["state"] as? String).flatMap(PhoneResult.State.init) ?? .taken, transcript: nil,
                           path: r.encryptedValues["path"] as? String, message: r.encryptedValues["message"] as? String,
                           updatedAt: r["updatedAt"] as? Date ?? Date(timeIntervalSince1970: 0), mac: r["mac"] as? String ?? "", version: version(of: r))
    }

    static func mac(_ r: CKRecord) -> PhoneMac? {
        guard r.recordType == mac, r.recordID.recordName.hasPrefix("mac-") else { return nil }
        return PhoneMac(id: String(r.recordID.recordName.dropFirst(4)), name: r.encryptedValues["name"] as? String ?? "",
                        seenAt: r["seenAt"] as? Date ?? Date(timeIntervalSince1970: 0))
    }

    /// The record to save. On top of the server's version, if there was one, so that CloudKit can tell whether it is still that one.
    static func record(_ result: PhoneResult) throws -> CKRecord {
        let r: CKRecord
        if let version = result.version {
            guard let known = record(version: version), known.recordID == resultID(result.recording) else { throw PhoneCloudError.changed }
            r = known
        } else {
            r = CKRecord(recordType: self.result, recordID: resultID(result.recording))
        }
        r["attempt"] = result.attempt
        r["state"] = result.state.rawValue
        r.encryptedValues["path"] = result.path
        r.encryptedValues["message"] = result.message
        r["updatedAt"] = result.updatedAt
        r["mac"] = result.mac
        // Also when there is none: the one of an earlier attempt must not stay.
        r["transcript"] = result.transcript.map { CKAsset(fileURL: $0) }
        return r
    }

    static func record(_ mac: PhoneMac) -> CKRecord {
        let r = CKRecord(recordType: self.mac, recordID: macID(mac.id))
        r.encryptedValues["name"] = mac.name
        r["seenAt"] = mac.seenAt
        return r
    }

    static func timetableID(_ mac: String) -> CKRecord.ID { CKRecord.ID(recordName: "timetable-" + mac, zoneID: zone) }

    static func record(_ timetable: PhoneTimetableRecord) -> CKRecord {
        let r = CKRecord(recordType: self.timetable, recordID: timetableID(timetable.mac))
        r["schema"] = PhoneTimetableRecord.schema
        r.encryptedValues["timetable"] = timetable.json
        return r
    }

    /// What CloudKit needs of a record to know later which version it was, without its fields.
    static func version(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    static func record(version: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: version) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }
}

/// What an error of CloudKit, or of the disk, means for the link.
func phoneCloudError(_ error: Error) -> PhoneCloudError {
    if let e = error as? PhoneCloudError { return e }
    if error is CancellationError { return .offline }
    guard let e = error as? CKError else {
        let ns = error as NSError
        if let below = ns.userInfo[NSUnderlyingErrorKey] as? NSError, below.domain == NSPOSIXErrorDomain, [Int(ENOSPC), Int(EDQUOT)].contains(below.code) { return .diskFull }
        if ns.domain == NSPOSIXErrorDomain, [Int(ENOSPC), Int(EDQUOT)].contains(ns.code) { return .diskFull }
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return .diskFull }
        if ns.domain == NSURLErrorDomain { return .offline }
        return .other(ns.localizedDescription)
    }
    switch e.code {
    case .partialFailure:
        // One request about several records. What stands in the way of all of them says more than what one of them met, and "the others
        // failed, so this one was not saved" says nothing.
        let all = (e.partialErrorsByItemID ?? [:]).values.filter { ($0 as? CKError)?.code != .batchRequestFailed }.map(phoneCloudError)
        func one(_ which: (PhoneCloudError) -> Bool) -> PhoneCloudError? { all.first(where: which) }
        return one { $0 == .zoneMissing } ?? one { [.signedOut, .restricted, .accountChanged, .notSetUp].contains($0) }
            ?? one { if case .busy = $0 { return true } else { return false } } ?? one { $0 == .offline } ?? one { $0 == .cloudFull }
            ?? all.first ?? .other(e.localizedDescription)
    case .networkUnavailable, .networkFailure, .serverResponseLost, .operationCancelled: return .offline
    case .serviceUnavailable, .requestRateLimited, .zoneBusy: return .busy(e.retryAfterSeconds ?? 60)
    case .notAuthenticated, .accountTemporarilyUnavailable: return .signedOut
    case .managedAccountRestricted: return .restricted
    case .quotaExceeded: return .cloudFull
    case .serverRecordChanged: return .changed
    case .unknownItem: return .missing
    case .zoneNotFound, .userDeletedZone: return .zoneMissing
    // A record type or a field that is not in the deployed schema is an invalid argument.
    case .badContainer, .badDatabase, .missingEntitlement, .permissionFailure, .invalidArguments: return .notSetUp
    default: return e.retryAfterSeconds.map { .busy($0) } ?? .other(e.localizedDescription)
    }
}

/// Whether the person reset their encrypted data. Nobody can read what is in the zone then, and Apple wants the app to delete it.
func phoneKeysWereReset(_ error: Error) -> Bool {
    guard let e = error as? CKError else { return false }
    if e.code == .partialFailure { return (e.partialErrorsByItemID ?? [:]).values.contains(where: phoneKeysWereReset) }
    return e.code == .zoneNotFound && (e.userInfo[CKErrorUserDidResetEncryptedDataKey] as? NSNumber)?.boolValue == true
}

/// Whether this copy of Lectern may use iCloud. Asking CloudKit for a container without the entitlement ends the process, so this has to be
/// known before.
enum PhoneCloudAccess {
    static var container: String { Bundle.main.object(forInfoDictionaryKey: PhoneLinkNames.containerKey) as? String ?? "" }

    /// nil when it may. Otherwise why not, in one sentence. Read from the running code, not from the file it was started from.
    static func missing() -> String? {
        guard let task = SecTaskCreateFromSelf(nil) else { return sentence }
        func list(_ key: String) -> [String] { SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? [String] ?? [] }
        return missing(container: container, containers: list("com.apple.developer.icloud-container-identifiers"),
                       services: list("com.apple.developer.icloud-services"))
    }

    static func missing(container: String, containers: [String], services: [String]) -> String? {
        !container.isEmpty && containers.contains(container) && services.contains("CloudKit") ? nil : sentence
    }

    static let sentence = "This copy of Lectern was built without iCloud, which the link to your iPhone and iPad needs."
}

/// The person's private database. Only one call at a time is made, by the engine.
actor PhoneCloudKit: PhoneCloud {
    static let accountChanged = Notification.Name.CKAccountChanged

    private let container: CKContainer
    private var database: CKDatabase { container.privateCloudDatabase }
    // What is in the zone, and the server's mark of when that was. Only in memory: a start of the app reads it all once, without the audio.
    private var known = PhoneCloudContents(), token: CKServerChangeToken?, signedIn = ""

    /// Only when PhoneCloudAccess.missing() is nil.
    init(container name: String) { container = CKContainer(identifier: name) }

    /// CloudKit waits up to seven days for a network by itself. The link asks again on its own, so it wants to be told soon.
    private static func patience(_ whole: TimeInterval) -> CKOperation.Configuration {
        let c = CKOperation.Configuration()
        c.qualityOfService = .userInitiated
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = whole
        return c
    }

    private func ask<T: Sendable>(within seconds: TimeInterval = 60, _ body: @Sendable (CKDatabase) async throws -> T) async throws -> T {
        do { return try await database.configuredWith(configuration: Self.patience(seconds), body: body) } catch { throw phoneCloudError(error) }
    }

    func account() async throws -> String {
        do {
            switch try await container.configuredWith(configuration: Self.patience(60), body: { try await $0.accountStatus() }) {
            case .available: break
            case .restricted: throw PhoneCloudError.restricted
            case .noAccount, .temporarilyUnavailable: throw PhoneCloudError.signedOut
            default: throw PhoneCloudError.offline
            }
            let id = try await container.configuredWith(configuration: Self.patience(60), body: { try await $0.userRecordID().recordName })
            if id != signedIn { forget(); signedIn = id }   // what is known is about another person's zone
            return id
        } catch { throw phoneCloudError(error) }
    }

    private func forget() { known = PhoneCloudContents(); token = nil }

    func makeZone() async throws {
        forget()
        // Asked again right before: another device may have made a new zone since, and that one must stay.
        var unreadable = false
        do {
            _ = try await database.configuredWith(configuration: Self.patience(60)) { try await $0.recordZone(for: PhoneRecords.zone) }
        } catch {
            unreadable = phoneKeysWereReset(error)
            if !unreadable, phoneCloudError(error) != .zoneMissing { throw phoneCloudError(error) }
        }
        if unreadable { _ = try await ask { try await $0.deleteRecordZone(withID: PhoneRecords.zone) } }
        _ = try await ask { try await $0.save(CKRecordZone(zoneID: PhoneRecords.zone)) }
    }

    /// What changed since the last time, added to what was known. A query would need indexes in the schema, and could lag behind.
    func contents() async throws -> PhoneCloudContents {
        var more = true
        while more {
            let since = token
            do {
                let page = try await database.configuredWith(configuration: Self.patience(60)) {
                    try await $0.recordZoneChanges(inZoneWith: PhoneRecords.zone, since: since, desiredKeys: PhoneRecords.light)
                }
                var next = known
                for d in page.deletions { Self.drop(d.recordID.recordName, from: &next) }
                for (id, change) in page.modificationResultsByID {
                    Self.drop(id.recordName, from: &next)
                    let record = try change.get().record
                    if let r = PhoneRecords.recording(record) { next.recordings[r.id] = r }
                    if let r = PhoneRecords.result(record) { next.results[r.recording] = r }
                    if let m = PhoneRecords.mac(record) { next.macs[m.id] = m }
                }
                known = next; token = page.changeToken; more = page.moreComing
            } catch let e as CKError where e.code == .changeTokenExpired && since != nil {
                forget()   // the mark is too old, or of a zone that was deleted since: all of it again
            } catch {
                let e = phoneCloudError(error)
                if e == .zoneMissing { forget() }
                throw e
            }
        }
        return known
    }

    private static func drop(_ name: String, from c: inout PhoneCloudContents) {
        c.recordings[name] = nil
        if name.hasPrefix("result-") { c.results[String(name.dropFirst(7))] = nil }
        if name.hasPrefix("mac-") { c.macs[String(name.dropFirst(4))] = nil }
    }

    /// nil when it is not there. Always from the server: CloudKit keeps no copy of records.
    private func fetch(_ id: CKRecord.ID, _ keys: [String], within seconds: TimeInterval = 60) async throws -> CKRecord? {
        do {
            return try await ask(within: seconds) { try await $0.records(for: [id], desiredKeys: keys)[id]?.get() }
        } catch PhoneCloudError.missing { return nil }
    }

    func recording(_ id: String) async throws -> PhoneRecording? {
        try await fetch(PhoneRecords.recordingID(id), PhoneRecords.light).flatMap(PhoneRecords.recording)
    }

    func result(_ recording: String) async throws -> PhoneResult? {
        try await fetch(PhoneRecords.resultID(recording), PhoneRecords.light).flatMap(PhoneRecords.result)
    }

    func download(_ recording: PhoneRecording, to file: URL) async throws {
        guard let r = try await fetch(PhoneRecords.recordingID(recording.id), ["attempt", "audio"], within: 3 * 3600) else { throw PhoneCloudError.missing }
        guard r["attempt"] as? Int == recording.attempt else { throw PhoneCloudError.changed }   // sent again since
        guard let staged = (r["audio"] as? CKAsset)?.fileURL else { throw PhoneCloudError.other("The recording in iCloud has no audio.") }
        // CloudKit deletes its file whenever it wants the room, so this has to have its own before it answers.
        do {
            try FileManager.default.copyItem(at: staged, to: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw phoneCloudError(error)
        }
    }

    private func change(saving: CKRecord? = nil, deleting: CKRecord.ID? = nil, _ policy: CKModifyRecordsOperation.RecordSavePolicy = .ifServerRecordUnchanged,
                        within seconds: TimeInterval = 60) async throws -> CKRecord? {
        try await ask(within: seconds) { database in
            let done = try await database.modifyRecords(saving: saving.map { [$0] } ?? [], deleting: deleting.map { [$0] } ?? [], savePolicy: policy)
            // An error about one record is in the answer and is not thrown.
            for r in done.deleteResults.values { try r.get() }
            return try saving.flatMap { try done.saveResults[$0.recordID]?.get() }
        }
    }

    func save(_ result: PhoneResult) async throws -> PhoneResult {
        guard let saved = try await change(saving: PhoneRecords.record(result), within: 600) else { throw PhoneCloudError.offline }
        var new = result
        new.version = PhoneRecords.version(of: saved)
        return new
    }

    /// Whatever the server has: nobody else writes it.
    func save(_ mac: PhoneMac) async throws {
        guard try await change(saving: PhoneRecords.record(mac), .allKeys) != nil else { throw PhoneCloudError.offline }
    }

    /// With less patience than the rest: a recording may be waiting for the next pass.
    func save(_ timetable: PhoneTimetableRecord) async throws {
        guard try await change(saving: PhoneRecords.record(timetable), .allKeys, within: 30) != nil else { throw PhoneCloudError.offline }
    }

    private func delete(_ id: CKRecord.ID) async throws {
        do { _ = try await change(deleting: id) } catch PhoneCloudError.missing {}
    }
    func deleteRecording(_ id: String) async throws { try await delete(PhoneRecords.recordingID(id)) }
    func deleteResult(_ recording: String) async throws { try await delete(PhoneRecords.resultID(recording)) }
    func deleteMac(_ id: String) async throws { try await delete(PhoneRecords.macID(id)) }
    func deleteTimetable(_ mac: String) async throws { try await delete(PhoneRecords.timetableID(mac)) }
}

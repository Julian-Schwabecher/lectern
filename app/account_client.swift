// The optional Lectern account: the calls to the server, the sign-in, and where secrets are kept. See account_types.swift
// and research_notes/accounts/protocol.md. The sign-in is Supabase Auth's: https://supabase.com/docs/reference/self-hosting-auth
//
// Nothing here prints or logs, and no error says more than a number and a sentence written here: not the address of a person,
// a code, a token or what the server answered.
import Foundation
import Security

// MARK: secrets

enum AccountSecret: String, CaseIterable, Sendable {
    case session                   // the tokens of the sign-in
    case key                       // the 32 bytes of AccountKey
}

/// Where the tokens and the key are kept. Throws only AccountError.
protocol AccountSecrets: Sendable {
    func read(_ secret: AccountSecret) throws -> Data?     // nil: there is none. Throws when there may be one
    func write(_ secret: AccountSecret, _ value: Data) throws
    func remove(_ secret: AccountSecret) throws
}

/// The one to use: the Keychain, but never in a test. LECTERN_ACCOUNT_SECRETS names a folder to use instead.
func accountSecrets() -> AccountSecrets {
    if let folder = ProcessInfo.processInfo.environment["LECTERN_ACCOUNT_SECRETS"], !folder.isEmpty {
        return AccountFolderSecrets(folder: URL(fileURLWithPath: folder))
    }
    if CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }) { return AccountMemorySecrets() }
    return AccountKeychain()
}

/// The person's login keychain, under this app's bundle ID. It stays on this Mac: iCloud doesn't sync what is there.
///
/// The newer data protection keychain needs an entitlement that only a provisioning profile gives, and refuses an app without
/// one (errSecMissingEntitlement). In the login keychain, macOS lets the app that made an item read it, and knows that app by
/// its signature. With a Developer ID that is the same app after an update. An ad hoc signature is another app after each
/// build: macOS then asks for the password of the Mac before it hands out what the version before has stored. Writing over
/// an item needs no such permission, but removing it is refused (errSecInvalidOwnerEdit).
struct AccountKeychain: AccountSecrets {
    var service = (Bundle.main.bundleIdentifier ?? "Lectern") + ".account"

    private func item(_ secret: AccountSecret) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: secret.rawValue, kSecAttrSynchronizable: false]
    }

    func read(_ secret: AccountSecret) throws -> Data? {
        var query = item(secret), found: CFTypeRef?
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let value = found as? Data else { throw Self.failed(status) }
        return value.isEmpty ? nil : value       // emptied by `remove`
    }

    func write(_ secret: AccountSecret, _ value: Data) throws {
        var status = SecItemUpdate(item(secret) as CFDictionary, [kSecValueData: value] as CFDictionary)
        if status == errSecItemNotFound {
            var new = item(secret)
            new[kSecValueData] = value
            new[kSecAttrLabel] = "Lectern account"
            status = SecItemAdd(new as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Self.failed(status) }
    }

    func remove(_ secret: AccountSecret) throws {
        let status = SecItemDelete(item(secret) as CFDictionary)
        if status == errSecInvalidOwnerEdit { return try write(secret, Data()) }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.failed(status) }
    }

    private static func failed(_ status: OSStatus) -> AccountError {
        .other("macOS did not let Lectern use the keychain (\(status)).")
    }
}

/// Files in a folder, for tests that start the app more than once.
struct AccountFolderSecrets: AccountSecrets {
    let folder: URL
    private func file(_ secret: AccountSecret) -> URL { folder.appendingPathComponent("account-\(secret.rawValue)") }

    func read(_ secret: AccountSecret) throws -> Data? {
        guard FileManager.default.fileExists(atPath: file(secret).path) else { return nil }
        guard let value = try? Data(contentsOf: file(secret)) else { throw AccountError.other("A test secret can't be read.") }
        return value
    }

    func write(_ secret: AccountSecret, _ value: Data) throws {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try value.write(to: file(secret), options: .atomic) } catch { throw AccountError.other("A test secret can't be written.") }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(secret).path)
    }

    func remove(_ secret: AccountSecret) throws {
        do { try FileManager.default.removeItem(at: file(secret)) } catch CocoaError.fileNoSuchFile {
        } catch { throw AccountError.other("A test secret can't be removed.") }
    }
}

final class AccountMemorySecrets: AccountSecrets, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [AccountSecret: Data] = [:]
    func read(_ secret: AccountSecret) throws -> Data? { lock.withLock { kept[secret] } }
    func write(_ secret: AccountSecret, _ value: Data) throws { lock.withLock { kept[secret] = value } }
    func remove(_ secret: AccountSecret) throws { _ = lock.withLock { kept.removeValue(forKey: secret) } }
}

// MARK: the client

/// Who is signed in on this Mac.
struct AccountPerson: Codable, Equatable, Sendable {
    var id: String                 // the server's id. The same address gets another one after its account was deleted
    var email: String
}

actor AccountClient: AccountServer {
    private struct Session: Codable, CustomStringConvertible {
        var access: String
        var refresh: String
        var renewAt: Date          // a little before the access token runs out
        var person: AccountPerson
        var description: String { "Session" }
    }

    private let base: URL
    private let appKey: String
    private let secrets: AccountSecrets
    private let wire: AccountWire

    private var session: Session?
    private var loaded = false         // whether `session` is what the keychain has
    private var unsaved = false        // the keychain refused the newest tokens, so try again
    private var turn = 0               // counts sign-ins and sign-outs: an answer for an earlier one no longer counts
    private var renewing: Task<Session, Error>?

    /// Throws when the address isn't one to send a sign-in to. `patience`: seconds without any sign of the server.
    init(config: AccountConfig, secrets: AccountSecrets, patience: TimeInterval = 30) throws {
        let parts = URLComponents(url: config.url, resolvingAgainstBaseURL: true)
        let host = parts?.host?.lowercased() ?? "", scheme = parts?.scheme?.lowercased()
        guard !host.isEmpty, scheme == "https" || scheme == "http" && ["127.0.0.1", "localhost"].contains(host) else {
            throw AccountError.other("The address of the account server has to begin with https.")
        }
        guard parts?.user == nil, parts?.password == nil, parts?.query == nil, parts?.fragment == nil else {
            throw AccountError.other("The address of the account server has more in it than an address.")
        }
        base = config.url
        appKey = config.appKey
        self.secrets = secrets
        wire = AccountWire(patience: patience)
    }

    deinit { wire.close() }

    /// nil: nobody. Doesn't ask the server. Throws when the keychain doesn't answer, which doesn't mean signed out.
    func person() throws -> AccountPerson? { try current()?.person }

    // MARK: signing in

    func askForCode(_ email: String) async throws {
        let answer = try await send("auth/v1/otp", ["email": Self.trimmed(email), "create_user": true])
        guard answer.status != 200 else { return }
        switch answer.reason {
        case "validation_failed", "email_address_invalid": throw AccountError.other("The server doesn't take this email address.")
        case "otp_disabled", "signup_disabled", "email_provider_disabled", "email_address_not_authorized": throw AccountError.notAllowed
        default: throw answer.signInError
        }
    }

    func signIn(_ email: String, code: String) async throws {
        let digits = code.filter { !$0.isWhitespace && $0 != "-" }.map { $0.wholeNumberValue }
        guard digits.count == 6, !digits.contains(nil) else { throw AccountError.wrongCode }
        let token = digits.map { String($0!) }.joined()
        let mine = turn
        let answer = try await send("auth/v1/verify", ["type": "email", "email": Self.trimmed(email), "token": token])
        guard answer.status == 200 else {
            throw ["wrong_code", "otp_expired", "validation_failed"].contains(answer.reason) ? AccountError.wrongCode : answer.signInError
        }
        let new = try Self.session(answer, before: nil)
        guard mine == turn else { throw AccountError.signedOut }     // signed out, or in again, meanwhile
        // Without the keychain the person would be signed out at the next start, and not know why.
        try secrets.write(.session, JSONEncoder().encode(new))
        turn += 1
        (session, loaded, unsaved, renewing) = (new, true, false, nil)
    }

    func signOut() async {
        turn += 1
        let old = try? current(), underway = renewing
        forget()
        // Telling the server is a courtesy: offline, the tokens are gone from this Mac all the same.
        guard let last = (try? await underway?.value) ?? old else { return }
        // "local": the other Macs stay signed in.
        func leave(_ access: String) async -> Bool {
            let answer = try? await send("auth/v1/logout?scope=local", [:], access: access, patience: 10)
            return answer.map { ![401, 403].contains($0.status) } ?? true
        }
        if last.renewAt > Date(), await leave(last.access) { return }
        // The access token has run out, and the server wants one that counts.
        guard let answer = try? await send("auth/v1/token?grant_type=refresh_token", ["refresh_token": last.refresh], patience: 10),
              answer.status == 200, let new = try? Self.session(answer, before: last) else { return }
        _ = await leave(new.access)
    }

    private func forget() {
        (session, loaded, unsaved, renewing) = (nil, true, false, nil)
        try? secrets.remove(.session)
    }

    private static func trimmed(_ email: String) -> String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: tokens

    private func current() throws -> Session? {
        if !loaded {
            session = try Self.read(secrets)
            loaded = true
        }
        return session
    }

    /// One that can't be read as a session is none: signing in again replaces it.
    private static func read(_ secrets: AccountSecrets) throws -> Session? {
        try secrets.read(.session).flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
    }

    /// An access token that should still count. `refused`: one the server has just turned down.
    private func access(not refused: String? = nil) async throws -> String {
        guard let now = try current() else { throw AccountError.signedOut }
        if unsaved { save(now) }
        if now.access != refused, now.renewAt > Date() { return now.access }
        // A refresh token counts once, so everyone who needs a new one waits for the same call. It is a task of its own:
        // when the one who began it is cancelled, the others still get their answer.
        let task = renewing ?? Task { [turn] in try await self.renew(now, turn) }
        renewing = task
        do { return try await task.value.access } catch { throw error as? AccountError ?? .offline }
    }

    /// When the app quits between the server's answer and `save`, the keychain still has the old refresh token. The server takes
    /// the one directly before the newest and hands out the newest again, so nothing is lost. That is also why a new one is
    /// saved before it is used.
    private func renew(_ old: Session, _ mine: Int) async throws -> Session {
        defer { if mine == turn { renewing = nil } }
        let answer = try await send("auth/v1/token?grant_type=refresh_token", ["refresh_token": old.refresh])
        if answer.status == 200 {
            let new = try Self.session(answer, before: old)
            if mine == turn {
                session = new
                save(new)
            }
            return new
        }
        let over: Set = ["refresh_token_not_found", "refresh_token_already_used", "session_not_found", "session_expired",
                         "user_banned", "user_not_found", "bad_jwt", "validation_failed", "invalid_grant"]
        guard over.contains(answer.reason) else {
            // The sign-in itself was not judged. The tokens stay.
            throw answer.signInError
        }
        guard mine == turn else { throw AccountError.signedOut }
        // Another copy of Lectern may have been faster.
        if let other = try? Self.read(secrets), other.refresh != old.refresh, other.person == old.person {
            session = other
            return other
        }
        forget()
        throw AccountError.signedOut
    }

    private func save(_ new: Session) {
        unsaved = (try? secrets.write(.session, JSONEncoder().encode(new))) == nil
    }

    private static func session(_ answer: AccountWire.Answer, before old: Session?) throws -> Session {
        struct Tokens: Decodable {
            struct User: Decodable { var id: String; var email: String? }
            var access_token: String, refresh_token: String
            var expires_in: Double?
            var user: User?
        }
        let got = try answer.read(Tokens.self)
        guard let id = got.user?.id ?? old?.person.id, !got.access_token.isEmpty, !got.refresh_token.isEmpty else { throw AccountWire.unreadable }
        // From how long it counts and not until when: this Mac's clock may be wrong.
        let lasts = max(got.expires_in ?? 3600, 0)
        return Session(access: got.access_token, refresh: got.refresh_token, renewAt: Date() + max(lasts - 60, lasts / 2),
                       person: AccountPerson(id: id, email: got.user?.email ?? old?.person.email ?? ""))
    }

    // MARK: the functions

    private struct Answer: Decodable {
        struct Record: Decodable {
            var id: String, rev: Int64, seq: Int64, write_id: String, deleted: Bool, body: String?
        }
        var status: String?
        var `protocol`: Int?
        var epoch: String?
        var key_check: String?
        var last_seq: Int64?, bytes_used: Int64?, bytes_allowed: Int64?
        var rev: Int64?, seq: Int64?
        var records: [Record]?
        var more: Bool?
    }

    private func call(_ function: String, _ arguments: [String: Any] = [:]) async throws -> Answer {
        // Turned to bytes before the first wait: a dictionary of anything can't be handed from one task to another.
        let body = AccountWire.json(arguments), path = "rest/v1/rpc/" + function
        let token = try await access()
        var answer = try await send(path, body, access: token)
        if answer.status == 401 {      // nothing was done, so it can simply be said again
            answer = try await send(path, body, access: access(not: token))
        }
        guard answer.status == 200 else { throw answer.error }
        let said = try answer.read(Answer.self)
        switch said.status {
        case "wrong_epoch": throw AccountError.wrongEpoch
        case "too_big": throw AccountError.tooBig
        case "full": throw AccountError.full
        default: return said
        }
    }

    /// Higher than any number gets by counting. Near the end of Int64 the next one would crash Lectern, at each start again.
    private static let most: Int64 = 1 << 53

    /// Postgres puts a line break after every 76 characters.
    private static func bytes(_ base64: String) -> Data? { Data(base64Encoded: base64, options: .ignoreUnknownCharacters) }

    func hello() async throws -> AccountHello {
        let said = try await call("hello")
        guard let version = said.protocol, let used = said.bytes_used, let allowed = said.bytes_allowed else { throw AccountWire.unreadable }
        var check: Data?
        if let text = said.key_check {
            check = Self.bytes(text)
            guard check != nil else { throw AccountWire.unreadable }
        }
        return AccountHello(protocolVersion: version, epoch: said.epoch, keyCheck: check, lastSeq: said.last_seq ?? 0, bytesUsed: used, bytesAllowed: allowed)
    }

    func start(keyCheck: Data) async throws -> String? {
        let said = try await call("start_account", ["key_check": keyCheck.base64EncodedString()])
        if said.status == "exists" { return nil }
        guard said.status == "started", let epoch = said.epoch else { throw AccountWire.unreadable }
        return epoch
    }

    func put(epoch: String, id: String, baseRev: Int64, writeID: String, body: Data?) async throws -> AccountPut {
        let said = try await call("put", ["epoch": epoch, "id": id, "base_rev": baseRev, "write_id": writeID, "deleted": body == nil,
                                          "body": body?.base64EncodedString() ?? NSNull()])
        switch (said.status, said.rev, said.seq) {
        case ("saved", let rev?, let seq?) where rev == baseRev + 1 && seq < Self.most: return .saved(rev: rev, seq: seq)
        case ("conflict", let rev?, _): return .conflict(rev: rev)
        default: throw AccountWire.unreadable
        }
    }

    func changes(epoch: String, after: Int64, max: Int) async throws -> AccountChanges {
        let said = try await call("changes", ["epoch": epoch, "after_seq": after, "max_count": max])
        guard said.status == "ok", let records = said.records, let more = said.more, !(more && records.isEmpty) else { throw AccountWire.unreadable }
        var last = after
        return AccountChanges(records: try records.map { record in
            // Out of order, one could be missed for good.
            guard record.seq > last, record.rev > 0, record.seq < Self.most, record.rev < Self.most else { throw AccountWire.unreadable }
            last = record.seq
            // A body that is missing or unreadable is an empty one, which no key opens: one broken record must not hold up the rest.
            return AccountRecord(id: record.id, rev: record.rev, seq: record.seq, writeID: record.write_id, deleted: record.deleted,
                                 body: record.deleted ? nil : record.body.flatMap(Self.bytes) ?? Data())
        }, more: more)
    }

    func reset(epoch: String, keyCheck: Data) async throws -> String {
        let said = try await call("reset_account", ["epoch": epoch, "new_key_check": keyCheck.base64EncodedString()])
        guard said.status == "reset", let epoch = said.epoch else { throw AccountWire.unreadable }
        return epoch
    }

    /// `signedOut` can also mean that an earlier try did it and its answer was lost.
    func deleteAccount() async throws {
        let mine = turn
        guard try await call("delete_account").status == "deleted" else { throw AccountWire.unreadable }
        guard mine == turn else { return }     // someone else has signed in meanwhile
        turn += 1
        forget()
    }

    // MARK: sending

    private func send(_ path: String, _ body: [String: Any], patience: TimeInterval? = nil) async throws -> AccountWire.Answer {
        try await send(path, AccountWire.json(body), access: nil, patience: patience)
    }

    private func send(_ path: String, _ body: [String: Any], access: String, patience: TimeInterval) async throws -> AccountWire.Answer {
        try await send(path, AccountWire.json(body), access: access, patience: patience)
    }

    private func send(_ path: String, _ body: Data, access: String?, patience: TimeInterval? = nil) async throws -> AccountWire.Answer {
        let slash = base.absoluteString.hasSuffix("/") ? "" : "/"
        guard let url = URL(string: base.absoluteString + slash + path) else { throw AccountError.other("The address of the account server can't be used.") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        if let patience { request.timeoutInterval = patience }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(appKey, forHTTPHeaderField: "apikey")
        if let access { request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization") }
        return try await wire.send(request)
    }
}

// MARK: the connection

/// One request, one answer. Keeps nothing on the disk and follows no redirect.
private final class AccountWire: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let unreadable = AccountError.other("The account server gave an answer that Lectern doesn't understand.")
    static let mostAnswered = 64 << 20         // `changes` sends about 11 MB, or one record of that size

    struct Answer {
        var status: Int
        var wait: TimeInterval?                // Retry-After
        var body: Data
        var reason = ""                        // the server's name for what is wrong

        init(_ response: HTTPURLResponse, _ body: Data) {
            status = response.statusCode
            wait = response.value(forHTTPHeaderField: "Retry-After").flatMap(Self.seconds)
            self.body = body
            guard status >= 400, let said = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return }
            // Supabase Auth: error_code, and `error` in older ones. PostgREST: code, which is a number in Auth, or the message.
            let names = ["error_code", "error", "code", "message"].compactMap { said[$0] as? String }
            reason = names.contains("not_allowed") ? "not_allowed" : names.first ?? ""
        }

        /// Seconds, or a date. At least 1 s, and at most a day whatever it says.
        static func seconds(_ text: String) -> TimeInterval? {
            var wait = TimeInterval(text.trimmingCharacters(in: .whitespaces))
            if wait == nil {
                let form = DateFormatter()
                form.locale = Locale(identifier: "en_US_POSIX")
                form.timeZone = TimeZone(identifier: "GMT")
                form.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                wait = form.date(from: text)?.timeIntervalSinceNow
            }
            guard let wait, !wait.isNaN else { return nil }
            return min(max(wait, 1), 86400)
        }

        var error: AccountError {
            switch status {
            case 300..<400: return .other("The account server sent Lectern to another address.")
            case 401: return .signedOut
            case 403: return .notAllowed
            case 408: return .offline
            case 413: return .tooBig
            case 429, 502, 503, 504: return .busy(wait ?? 60)      // Supabase Auth doesn't say how long. It sends a code once a minute
            default: return .other("The account server answered with error \(status).")
            }
        }

        /// For the calls that need no access token: there, 401 is about the app key.
        var signInError: AccountError { status == 401 ? .notAllowed : error }

        func read<T: Decodable>(_ type: T.Type) throws -> T {
            if let value = try? JSONDecoder().decode(type, from: body) { return value }
            // A page instead of an answer: the sign-in of a café's network, or half an answer.
            throw (try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed)) == nil ? AccountError.offline : AccountWire.unreadable
        }
    }

    static func json(_ value: [String: Any]) -> Data {
        // Only strings, numbers and null come here, so it can't fail.
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    }

    private struct Waiting {
        var body = Data()
        var tooLong = false
        var answer: CheckedContinuation<Answer, Error>
    }

    private let lock = NSLock()
    private var waiting: [Int: Waiting] = [:]
    private var session: URLSession!

    init(patience: TimeInterval) {
        super.init()
        let how = URLSessionConfiguration.ephemeral
        how.urlCache = nil
        how.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        how.httpCookieStorage = nil
        how.httpShouldSetCookies = false
        how.httpCookieAcceptPolicy = .never
        how.urlCredentialStorage = nil
        how.tlsMinimumSupportedProtocolVersion = .TLSv12
        how.timeoutIntervalForRequest = patience
        how.timeoutIntervalForResource = max(patience, 600)        // the largest record on a slow connection
        // Otherwise macOS adds its version and the person's languages.
        how.httpAdditionalHeaders = ["User-Agent": "Lectern", "Accept-Language": "en"]
        session = URLSession(configuration: how, delegate: self, delegateQueue: nil)
    }

    /// URLSession holds on to its delegate until this.
    func close() { session.finishTasksAndInvalidate() }

    func send(_ request: URLRequest) async throws -> Answer {
        let task = session.dataTask(with: request)
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { answer in
                    lock.withLock { waiting[task.taskIdentifier] = Waiting(answer: answer) }
                    task.resume()
                }
            } onCancel: { task.cancel() }
        } catch let error as AccountError {
            throw error
        } catch {
            throw Self.meaning(error)
        }
    }

    private static func meaning(_ error: Error) -> AccountError {
        switch (error as? URLError)?.code {
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .appTransportSecurityRequiresSecureConnection:
            return .other("The connection to the account server isn't secure.")
        default: return .offline
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let tooLong = lock.withLock { () -> Bool in
            guard let have = waiting[dataTask.taskIdentifier]?.body.count else { return false }
            guard have + data.count <= Self.mostAnswered else {
                waiting[dataTask.taskIdentifier]?.tooLong = true
                return true
            }
            waiting[dataTask.taskIdentifier]?.body.append(data)
            return false
        }
        if tooLong { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)     // none of the calls has one, and the next address would get the token
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let done = lock.withLock({ waiting.removeValue(forKey: task.taskIdentifier) }) else { return }
        if done.tooLong {
            done.answer.resume(throwing: Self.unreadable)
        } else if let error {
            done.answer.resume(throwing: error)
        } else if let response = task.response as? HTTPURLResponse {
            done.answer.resume(returning: Answer(response, done.body))
        } else {
            done.answer.resume(throwing: AccountError.offline)
        }
    }
}

// MARK: the self-test

/// `--selftest-account-client <folder>`: does the steps in <folder>/steps.json and writes what came of each to answers.json.
/// steps.json: {"url", "app_key", "patience", "secrets": "folder" (default, <folder>/secrets) or "memory", "steps": [["hello"], …]}.
/// app/testbed/suites/account_client.py writes them, and has the server and what is expected.
func accountClientSelftest(_ folder: URL) -> Int32 {
    guard let data = try? Data(contentsOf: folder.appendingPathComponent("steps.json")),
          let plan = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let steps = plan["steps"] as? [[Any]] else { return 2 }
    let done = DispatchSemaphore(value: 0)
    let test = AccountClientSelftest(plan, folder)
    let texts = steps.map { AccountWire.json(["step": $0]) }
    Task.detached {
        var answers: [String] = []
        for step in texts { answers.append(await test.answer(step)) }
        try? Data(("[" + answers.joined(separator: ",\n") + "]").utf8).write(to: folder.appendingPathComponent("answers.json"))
        done.signal()
    }
    done.wait()
    return FileManager.default.fileExists(atPath: folder.appendingPathComponent("answers.json").path) ? 0 : 1
}

private final class AccountClientSelftest: @unchecked Sendable {      // changed only between steps
    private let secrets: AccountSecrets
    private let config: AccountConfig
    private let patience: TimeInterval
    private var client: AccountClient?

    /// A keychain that refuses to write while the file <folder>/locked is there.
    private struct Refusing: AccountSecrets {
        let inside: AccountSecrets, locked: URL
        private func check() throws {
            if FileManager.default.fileExists(atPath: locked.path) { throw AccountError.other("locked") }
        }
        func read(_ secret: AccountSecret) throws -> Data? { try check(); return try inside.read(secret) }
        func write(_ secret: AccountSecret, _ value: Data) throws { try check(); try inside.write(secret, value) }
        func remove(_ secret: AccountSecret) throws { try check(); try inside.remove(secret) }
    }

    init(_ plan: [String: Any], _ folder: URL) {
        let inside: AccountSecrets = plan["secrets"] as? String == "memory" ? AccountMemorySecrets()
            : AccountFolderSecrets(folder: folder.appendingPathComponent("secrets"))
        secrets = Refusing(inside: inside, locked: folder.appendingPathComponent("locked"))
        config = AccountConfig(url: URL(string: plan["url"] as? String ?? "") ?? URL(fileURLWithPath: "/"), appKey: plan["app_key"] as? String ?? "")
        patience = plan["patience"] as? TimeInterval ?? 10
    }

    /// {"ok": …}, or {"error": its name, "about": its number or sentence}
    func answer(_ data: Data) async -> String {
        guard let step = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["step"] as? [Any], let what = step.first as? String else { return "null" }
        var said: [String: Any]
        do {
            said = ["ok": try await perform(what, Array(step.dropFirst()))]
        } catch let error as AccountError {
            switch error {
            case .busy(let seconds): said = ["error": "busy", "about": Int(seconds.rounded())]
            case .other(let text): said = ["error": "other", "about": text]
            default: said = ["error": "\(error)"]
            }
        } catch let mistake as AccountKeyMistake {
            said = ["error": "\(mistake)"]
        } catch {
            said = ["error": "NOT AN ACCOUNT ERROR", "about": "\(type(of: error))"]
        }
        return String(decoding: AccountWire.json(said), as: UTF8.self)
    }

    private func server() throws -> AccountClient {
        if let client { return client }
        let new = try AccountClient(config: config, secrets: secrets, patience: patience)
        client = new
        return new
    }

    private func perform(_ what: String, _ a: [Any]) async throws -> Any {
        func text(_ i: Int) -> String { i < a.count ? a[i] as? String ?? "" : "" }
        func number(_ i: Int) -> Int64 { i < a.count ? (a[i] as? NSNumber)?.int64Value ?? 0 : 0 }
        func bytes(_ i: Int) -> Data { Data(base64Encoded: text(i)) ?? Data() }
        func made(_ i: Int) throws -> AccountKey {
            guard let key = AccountKey(bytes: bytes(i)) else { throw AccountError.other("not a key") }
            return key
        }
        func item(_ i: Int) -> AccountItem {
            let v = i < a.count ? a[i] as? [String: Any] ?? [:] : [:]
            return AccountItem(format: v["format"] as? Int ?? 1,
                               ref: AccountRef(kind: AccountRef.Kind(rawValue: v["kind"] as? String ?? "") ?? .lecture, id: v["id"] as? String ?? ""),
                               fields: v["fields"] as? [String: String] ?? [:],
                               text: (v["text"] as? String).map { Data($0.utf8) }, rank: v["rank"] as? Int ?? 0)
        }
        func shown(_ item: AccountItem) -> [String: Any] {
            ["format": item.format, "kind": item.ref.kind.rawValue, "id": item.ref.id, "fields": item.fields, "rank": item.rank,
             "text": item.text.map { String(decoding: $0, as: UTF8.self) } ?? NSNull()]
        }
        switch what {
        case "again": client = nil; return true        // as after a new start
        case "wait": try? await Task.sleep(nanoseconds: UInt64(number(0)) * 1_000_000); return true
        case "together":                               // the same step so many times at once
            let one = AccountWire.json(["step": Array(a.dropFirst())])
            _ = try server()
            let all = await withTaskGroup(of: String.self) { group in
                for _ in 0..<number(0) { group.addTask { await self.answer(one) } }
                return await group.reduce(into: [String]()) { $0.append($1) }
            }
            return all.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
        case "during":                                 // [ms, step, step]: the second begins so long after the first
            guard a.count == 3, let first = a[1] as? [Any], let second = a[2] as? [Any] else { return false }
            let one = AccountWire.json(["step": first]), two = AccountWire.json(["step": second])
            _ = try server()
            let slow = Task { await self.answer(one) }
            try? await Task.sleep(nanoseconds: UInt64(number(0)) * 1_000_000)
            if second.first as? String == "cancel" { slow.cancel() }
            let quick = second.first as? String == "cancel" ? "null" : await answer(two)
            return [await slow.value, quick].compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) }

        case "person":
            guard let person = try await server().person() else { return NSNull() }
            return ["id": person.id, "email": person.email]
        case "ask": try await server().askForCode(text(0)); return true
        case "sign-in": try await server().signIn(text(0), code: text(1)); return true
        case "sign-out": try await server().signOut(); return true
        case "hello":
            let h = try await server().hello()
            return ["protocol": h.protocolVersion, "epoch": h.epoch ?? NSNull(), "key_check": h.keyCheck?.base64EncodedString() ?? NSNull(),
                    "last_seq": h.lastSeq, "bytes_used": h.bytesUsed, "bytes_allowed": h.bytesAllowed] as [String: Any]
        case "start": return try await server().start(keyCheck: bytes(0)) ?? NSNull()
        case "put":                                    // epoch, id, base_rev, write_id, body or null. "size": a body of so many bytes
            let body = a.count > 4 ? (a[4] as? NSNumber).map { Data(repeating: 7, count: $0.intValue) } ?? (a[4] is String ? bytes(4) : nil) : nil
            switch try await server().put(epoch: text(0), id: text(1), baseRev: number(2), writeID: text(3), body: body) {
            case .saved(let rev, let seq): return ["saved", rev, seq] as [Any]
            case .conflict(let rev): return ["conflict", rev] as [Any]
            }
        case "changes":
            let c = try await server().changes(epoch: text(0), after: number(1), max: Int(number(2)))
            return ["more": c.more, "records": c.records.map { r in
                ["id": r.id, "rev": r.rev, "seq": r.seq, "write_id": r.writeID, "deleted": r.deleted,
                 "body": r.body.map { $0.count > 4096 ? "\($0.count) bytes" : $0.base64EncodedString() } ?? NSNull()] as [String: Any]
            }] as [String: Any]
        case "reset": return try await server().reset(epoch: text(0), keyCheck: bytes(1))
        case "delete-account": try await server().deleteAccount(); return true
        case "retry-after": return AccountWire.Answer.seconds(text(0)).map { Int($0.rounded()) } ?? NSNull()
        case "which-secrets": return "\(type(of: accountSecrets()))"

        case "new-key": let key = AccountKey(); return [key.bytes.base64EncodedString(), key.recoveryText]
        case "keep-key": try made(0).store(in: secrets); return true
        case "kept-key": return try AccountKey.stored(in: secrets)?.bytes.base64EncodedString() ?? NSNull()
        case "recovery": return try made(0).recoveryText
        case "typed": return try AccountKey(recovery: text(0)).bytes.base64EncodedString()
        case "key-shown": let key = try made(0); var out = ""; dump(key, to: &out); return "\(key) \(String(reflecting: key)) \(out)"
        case "record-id": return try made(0).recordID(item(1).ref)
        case "key-check": return try made(0).keyCheck().base64EncodedString()
        case "fits": return try made(0).fits(bytes(1))
        case "seal": return try made(0).seal(item(1), rev: number(2)).base64EncodedString()
        case "seal-fixed": return try made(0).selftestSeal(item(1), rev: number(2)).base64EncodedString()
        case "seal-contents": return try made(0).selftestSeal(contents: bytes(1), ref: item(2).ref, rev: number(3)).base64EncodedString()
        case "open": return shown(try made(0).open(bytes(1), id: text(2), rev: number(3)))
        case "too-much":                               // more than a record may hold
            var big = item(1)
            big.text = Data(count: AccountKey.mostUnpacked)
            return try made(0).seal(big, rev: 1).count
        default: return "no such step"
        }
    }
}

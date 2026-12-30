// The optional Lectern account: what its parts agree on. research_notes/accounts/protocol.md has the server's side.
//
//   account_client.swift   the server: sign-in and the calls            AccountServer
//   account_crypto.swift   the key, the recovery key, sealing records   AccountSealer
//   account_sync.swift     what goes where, merging, what to remember   AccountEngine
//   account_shelf.swift    lectures, word lists and settings on this Mac (with account_shelf.py)   AccountShelf
//   account_page.swift     Settings, the windows, and the controller    AccountController
//
// Without a configured server none of this shows anywhere, and without an account nothing of it calls the server.
import Foundation

/// Where the server is. Read from account-server.json in Lectern's support folder: {"url": …, "app_key": …}. No file: no accounts.
/// No address and no key of a server belongs in the repository.
struct AccountConfig: Codable, Equatable, Sendable {
    var url: URL
    var appKey: String
    enum CodingKeys: String, CodingKey { case url, appKey = "app_key" }
}

enum AccountError: Error, Equatable, Sendable {
    case offline                    // no network, or no answer
    case busy(TimeInterval)         // come back after this many seconds
    case signedOut                  // the tokens no longer count
    case notAllowed                 // the server turns this Mac away
    case wrongCode                  // or too old
    case wrongEpoch                 // see AccountHello.epoch
    case tooBig, full
    case damaged                    // a record that can't be opened with the key, or isn't what it says
    case newer                      // made by a newer Lectern
    case other(String)              // never with a code, a token or content in it
}

// MARK: the server

struct AccountHello: Equatable, Sendable {
    var protocolVersion: Int
    var epoch: String?              // nil: start_account was not called yet. A new one after a reset, and after a restored backup
    var keyCheck: Data?
    var lastSeq: Int64
    var bytesUsed: Int64, bytesAllowed: Int64
}

struct AccountRecord: Equatable, Sendable {
    var id: String                  // 64 hex characters
    var rev: Int64
    var seq: Int64
    var writeID: String
    var deleted: Bool               // never sent by this app: a deletion is a sealed item too, see AccountItem.deleted
    var body: Data?                 // sealed
}

struct AccountChanges: Equatable, Sendable {
    var records: [AccountRecord]
    var more: Bool
}

enum AccountPut: Equatable, Sendable {
    case saved(rev: Int64, seq: Int64)
    case conflict(rev: Int64)       // 0: no such record
}

/// Every call can throw AccountError and nothing else.
protocol AccountServer: Sendable {
    func askForCode(_ email: String) async throws
    func signIn(_ email: String, code: String) async throws
    func signOut() async            // forgets the tokens in any case
    func hello() async throws -> AccountHello
    /// nil: another Mac was faster.
    func start(keyCheck: Data) async throws -> String?
    func put(epoch: String, id: String, baseRev: Int64, writeID: String, body: Data?) async throws -> AccountPut   // nil body: deleted
    func changes(epoch: String, after: Int64, max: Int) async throws -> AccountChanges
    func reset(epoch: String, keyCheck: Data) async throws -> String
    func deleteAccount() async throws
}

// MARK: the key

/// Seals with the person's key. A record can only be opened under the id and the rev it was sealed for.
protocol AccountSealer: Sendable {
    func recordID(_ ref: AccountRef) -> String
    func seal(_ item: AccountItem, rev: Int64) throws -> Data
    func open(_ body: Data, id: String, rev: Int64) throws -> AccountItem   // also checks that the item's ref belongs to the id
    func keyCheck() throws -> Data
    func fits(_ keyCheck: Data) -> Bool
}

// MARK: what is synced

struct AccountRef: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case lecture, words, settings }
    var kind: Kind
    var id: String                  // a lecture's `id`, a class's name, "main"
}

/// One thing that is synced. `fields` are merged one by one, `text` only as a whole.
struct AccountItem: Codable, Equatable, Sendable {
    var format = 1
    var ref: AccountRef
    /// lecture: name, class, marks. settings: one for each setting. words: none. Each value is JSON with sorted keys.
    var fields: [String: String] = [:]
    /// lecture: the transcript's JSON without those fields and without paths of this Mac. words: the list without its @folder and @sources lines.
    var text: Data?
    /// A text with a higher rank replaces one with a lower: 1 draft, 2 draft-only, 3 accurate. 0 for the rest.
    var rank = 0
    /// The thing was deleted, and nothing else is in here. Sealed like everything, so the server can't make one up.
    var deleted = false
}

extension AccountItem {
    /// `deleted` may be left out: account_shelf.py never says it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(format: try c.decode(Int.self, forKey: .format), ref: try c.decode(AccountRef.self, forKey: .ref),
                  fields: try c.decode([String: String].self, forKey: .fields), text: try c.decodeIfPresent(Data.self, forKey: .text),
                  rank: try c.decode(Int.self, forKey: .rank), deleted: try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false)
    }
}

/// Lectures, word lists and settings on this Mac. Called off the main thread.
protocol AccountShelf: Sendable {
    /// Everything there is, each with a stamp that changes when the thing may have changed. Throws when the folder can't be read as a
    /// whole. Something that is missing here was NOT deleted by the person: only `deletions` says that.
    func list() throws -> [AccountRef: String]
    func read(_ ref: AccountRef) throws -> AccountItem?
    /// Writes the item, whole or not at all. `over` is what the engine last read of it, nil for something new here.
    /// false: it has changed since, or the transcriber is at work on it. Nothing was written, and the engine comes back later.
    func write(_ item: AccountItem, over: AccountItem?) throws -> Bool
    /// Puts a second version beside the first, as a lecture (or list) of its own with a new id, and returns that. The person sees both.
    func keepBeside(_ item: AccountItem) throws -> AccountRef
    /// To the Trash, never erased. false as above.
    func trash(_ ref: AccountRef, over: AccountItem) throws -> Bool
    /// What the person deleted everywhere, by the command for it. Kept until `forget`.
    func deletions() throws -> [AccountRef]
    func forget(_ deletion: AccountRef) throws
}

// MARK: what Settings shows

struct AccountStatus: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case hidden                 // no server is configured
        case none                   // no account on this Mac
        case needsKey               // signed in, and the recovery key is missing on this Mac
        case asksToUpload(Int)      // signed in, with this many lectures here that this account has not had. Nothing goes up until yes
        case syncing
        case working                // up to date, or waiting for the next look
        case paused(String)         // stopped until the person does something, with the sentence that says what
        case trouble(String)        // it goes on by itself
    }
    var phase: Phase = .hidden
    var email = ""
    var checked: Date?
    var waiting = 0                 // changes of this Mac that the server does not have
    var bytesUsed: Int64 = 0, bytesAllowed: Int64 = 0
    var note = ""                   // what happened that the person should know, such as that two versions were kept
}

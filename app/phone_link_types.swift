// The link to the iPhone and iPad through iCloud: what its parts agree on. A recording from your iPhone or iPad waits in your
// private iCloud database until this Mac has it in the Inbox. Its state and its transcript go back the same way, and so do the classes on the
// timetable.
//   phone_link.swift         decides what to do and in which order, and remembers it (PhoneLinkEngine, PhoneLinkController)
//   phone_cloud.swift        the only file that talks to CloudKit
//   phone_cloud_fake.swift   an iCloud in a folder, for tests
//   phone_inbox.swift        the way into the Inbox, and what has become of a recording since
//   phone_timetable.swift    the classes that are sent, and when they are read
//   phone_card.swift         what Settings says about it
import Foundation

enum PhoneLinkNames {
    static let zone = "Lectern", schema = 1
    /// The key in app/Info.plist with the name of the iCloud container, the one place where it is set. sign.sh reads it there too.
    static let containerKey = "LecternCloudContainer"
    static let onKey = "phoneLinkOn"   // in UserDefaults
}

/// A `Recording`, without its audio. `id` is its UUID in capitals.
struct PhoneRecording: Codable, Equatable, Sendable {
    var id: String
    var schema = PhoneLinkNames.schema
    var attempt: Int
    var size: Int64
    var fileName: String
    var inboxFolder: String?
    var slot: String?
    var marks: String?
    var startedAt: Date
    var timeZone: String
    var duration: Double?
}

/// A `Result`. This Mac is the only one to write it once it has claimed the recording.
struct PhoneResult: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case taken, transcribing, draft, final, failed }
    var recording: String           // its UUID in capitals. The record's name is "result-" and this
    var attempt: Int
    var state: State
    var transcript: URL?            // to save: the JSON to send. Not filled in when it is read
    var path: String?               // below Transcripts/
    var message: String?
    var updatedAt: Date
    var mac: String                 // the id of the Mac that claimed it. A field of ours, so that a lost answer can be told from another Mac's claim
    var version: Data?              // the server's version this one is based on; nil for one that was never saved
}

struct PhoneMac: Codable, Equatable, Sendable {
    var id: String                  // the record's name is "mac-" and this
    var name: String
    var seenAt: Date
}

/// A `Timetable`. Each Mac has its own, and only writes that one. Nobody but the iPhone and iPad reads it.
struct PhoneTimetableRecord: Equatable, Sendable {
    static let schema = 1
    var mac: String                 // the record's name is "timetable-" and this
    var json: String                // a PhoneTimetable
}

/// What is in the zone now. A Timetable is not in here: no Mac needs one.
struct PhoneCloudContents: Equatable, Sendable {
    var recordings: [String: PhoneRecording] = [:]   // by id
    var results: [String: PhoneResult] = [:]         // by the id of the recording
    var macs: [String: PhoneMac] = [:]
}

enum PhoneCloudError: Error, Equatable, Sendable {
    case offline                    // no network, or iCloud doesn't answer
    case busy(TimeInterval)         // asked to come back after this many seconds
    case signedOut
    case restricted                 // iCloud is not allowed on this Mac, by a profile or Screen Time
    case accountChanged
    case cloudFull
    case diskFull                   // of this Mac
    case changed                    // the server has another version than the one this was based on
    case missing                    // that record is not there (any more)
    case zoneMissing                // nor is the zone
    case notSetUp                   // the container or its schema is not there, or this build may not use it
    case other(String)
}

/// iCloud, or something that behaves like it. Every call can throw PhoneCloudError and nothing else.
protocol PhoneCloud: Sendable {
    /// An id for the iCloud account that is signed in: the same for as long as it is the same account.
    func account() async throws -> String
    func makeZone() async throws
    /// All of the zone. Throws zoneMissing when there is none.
    func contents() async throws -> PhoneCloudContents
    /// Asks the server, never a cache. nil when it is not there.
    func recording(_ id: String) async throws -> PhoneRecording?
    func result(_ recording: String) async throws -> PhoneResult?
    /// Puts the audio at `file`, which is not there yet. What it leaves after an error is cleared away.
    func download(_ recording: PhoneRecording, to file: URL) async throws
    /// Only when the server still has `version`, or nothing where that is nil: `changed` otherwise. Returns it with its new version.
    func save(_ result: PhoneResult) async throws -> PhoneResult
    func save(_ mac: PhoneMac) async throws
    /// Whatever the server has: nobody else writes it.
    func save(_ timetable: PhoneTimetableRecord) async throws
    /// Deleting what is not there is no error.
    func deleteRecording(_ id: String) async throws
    func deleteResult(_ recording: String) async throws
    func deleteMac(_ id: String) async throws
    func deleteTimetable(_ mac: String) async throws
}

/// One transfer: a recording that is sent again has a new attempt.
struct PhoneTicket: Codable, Hashable, Sendable {
    var id: String
    var attempt: Int
}

/// Where a recording is on this Mac.
enum PhoneProgress: Equatable, Sendable {
    case waiting                    // in the Inbox
    case transcribing
    case draft(json: URL, path: String)
    case final(json: URL, path: String)
    case failed(String)             // one sentence for the person
    case nowhere                    // the folder can be read, and it is not there
}

/// The recordings folder. Called off the main thread.
protocol PhoneShelf: Sendable {
    /// nil when the Inbox can take a recording of this size now. Otherwise why not, in one sentence for Settings.
    func closed(for bytes: Int64) -> String?
    /// A place on the Inbox's disk that the pipeline does not look at, to download to. The same one for the same ticket.
    func place(for ticket: PhoneTicket) throws -> URL
    /// Puts the whole audio into the Inbox, with its side files and its ticket, or throws and leaves nothing in the Inbox. When it returns,
    /// the recording is on the disk, has the right size, and can't be lost by a crash. Returns at once when this ticket is there already.
    func put(_ audio: URL, _ recording: PhoneRecording) throws
    /// Whether this ticket is anywhere in the recordings folder: Inbox, Failed, or done.
    func has(_ ticket: PhoneTicket) throws -> Bool
    /// What has become of these. Throws when the folder can't be read, which says nothing about them.
    func progress(of tickets: [PhoneTicket]) throws -> [PhoneTicket: PhoneProgress]
    /// Clears away what `place` holds and is not one of these.
    func tidy(keeping: [PhoneTicket])
}

/// What Settings shows.
struct PhoneLinkStatus: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case unavailable(String)    // this build can't have it. The sentence says why
        case off
        case starting               // on, and iCloud has not answered yet
        case working                // iCloud answers
        case trouble(String)        // on, and it does not work now. What is wrong and what to do about it
    }
    var phase: Phase = .off
    var checked: Date? = nil        // when iCloud answered last
    var arriving: String? = nil     // the recording on its way to this Mac
    var waiting = 0                 // recordings in iCloud that this Mac has yet to take
    var note = ""                   // what happened that the person should know, such as that the link turned itself off
}

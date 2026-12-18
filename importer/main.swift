// VoiceMemoImporter: copy new Voice Memos (synced from iPhone/iPad via iCloud) into
// iCloud Drive/Meetings/Inbox so transcribe_meetings.py picks them up.
//
// Packaged as its own .app so Full Disk Access can be granted to this one tool
// (macOS protects the Voice Memos folder) instead of to Python. Run by launchd
// every few minutes; does nothing if there is nothing new. Build: importer/build.sh
//
//   VoiceMemoImporter [--since YYYY-MM-DD] [--dry-run]
import Foundation
import SQLite3

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
let env = ProcessInfo.processInfo.environment
func path(_ key: String, _ fallback: String) -> URL {
    URL(fileURLWithPath: env[key] ?? home.appendingPathComponent(fallback).path)
}
let source = path("VOICEMEMO_DIR", "Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings")
let inbox = path("MEETINGS_DIR", "Library/Mobile Documents/com~apple~CloudDocs/Meetings").appendingPathComponent("Inbox")
let stateURL = path("VOICEMEMO_STATE", "Library/Application Support/MeetingRecorder/voicememo-import.json")
// Leave a memo alone until it has been untouched this long (still recording or syncing).
let settle = Double(env["VOICEMEMO_SETTLE"] ?? "") ?? 120
let args = CommandLine.arguments
let dryRun = args.contains("--dry-run")

func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    print("\(f.string(from: Date())) voicememo-import: \(s)")
}

struct State: Codable { var since: Date; var imported: [String] }

func loadState() -> State? {
    guard let d = try? Data(contentsOf: stateURL) else { return nil }
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    return try? dec.decode(State.self, from: d)
}

func save(_ s: State) {
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = .prettyPrinted
    try? fm.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? enc.encode(s).write(to: stateURL, options: .atomic)
}

/// Memo titles from Voice Memos' database, keyed by file name. Best effort: the
/// schema is Apple's and may change, so any failure just means no titles.
func titles() -> [String: String] {
    var out: [String: String] = [:]
    let db = source.appendingPathComponent("CloudRecordings.db").path
    for suffix in ["?mode=ro", "?mode=ro&immutable=1"] {
        var h: OpaquePointer?
        let uri = "file:" + (db.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? db) + suffix
        guard sqlite3_open_v2(uri, &h, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(h); continue
        }
        // Column names differ between OS versions: ask, then use the title-like ones that exist.
        var st: OpaquePointer?
        var cols: [String] = []
        if sqlite3_prepare_v2(h, "PRAGMA table_info(ZCLOUDRECORDING)", -1, &st, nil) == SQLITE_OK {
            while sqlite3_step(st) == SQLITE_ROW {
                if let c = sqlite3_column_text(st, 1) { cols.append(String(cString: c)) }
            }
        }
        sqlite3_finalize(st); st = nil
        let wanted = ["ZENCRYPTEDTITLE", "ZTITLE", "ZCUSTOMLABEL"].filter(cols.contains)
        var ok = false
        if cols.contains("ZPATH"), !wanted.isEmpty,
           sqlite3_prepare_v2(h, "SELECT ZPATH, \(wanted.joined(separator: ", ")) FROM ZCLOUDRECORDING",
                              -1, &st, nil) == SQLITE_OK {
            ok = true
            if dryRun { log("title columns found: \(wanted.joined(separator: ", "))") }
            while sqlite3_step(st) == SQLITE_ROW {
                guard let p = sqlite3_column_text(st, 0) else { continue }
                for i in 1...wanted.count {
                    guard let t = sqlite3_column_text(st, Int32(i)) else { continue }
                    let s = String(cString: t).trimmingCharacters(in: .whitespaces)
                    if usableTitle(s) {
                        out[URL(fileURLWithPath: String(cString: p)).lastPathComponent] = s
                        break
                    }
                }
            }
        }
        sqlite3_finalize(st); sqlite3_close(h)
        if ok { break }
    }
    return out
}

/// A real, human title: printable, and not the ISO timestamp Voice Memos stores as
/// the label of an untitled memo ("2026-10-02T03:30:15Z").
func usableTitle(_ s: String) -> Bool {
    guard !s.isEmpty, s.count <= 120 else { return false }
    if s.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0xFFFD }) { return false }
    return s.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}"#, options: .regularExpression) == nil
}

/// "20261001 141530-1A2B3C4D.m4a" -> the recording time; nil if the name isn't in that form.
func recordedAt(_ name: String) -> Date? {
    guard name.count >= 15 else { return nil }
    let f = DateFormatter(); f.dateFormat = "yyyyMMdd HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
    return f.date(from: String(name.prefix(15)))
}

// ---- main

let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .fileSizeKey]
let files: [URL]
do {
    files = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: keys)
} catch {
    log("cannot read \(source.path): \(error.localizedDescription). Grant Full Disk Access to "
        + "VoiceMemoImporter.app (System Settings > Privacy & Security > Full Disk Access).")
    exit(77)
}

var state = loadState() ?? State(since: Date(), imported: [])
if let i = args.firstIndex(of: "--since"), i + 1 < args.count {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
    guard let d = f.date(from: args[i + 1]) else { log("bad --since date: \(args[i + 1])"); exit(2) }
    state.since = d
}
if loadState() == nil {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
    log("first run: will import memos recorded after \(f.string(from: state.since)) (use --since YYYY-MM-DD for older ones)")
}
if !dryRun { save(state) }

let label = titles()
let outName = DateFormatter(); outName.dateFormat = "yyyy-MM-dd HH.mm"
var imported = 0

for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
    let name = file.lastPathComponent
    guard ["m4a", "qta"].contains(file.pathExtension.lowercased()), !state.imported.contains(name) else { continue }
    let v = try? file.resourceValues(forKeys: Set(keys))
    let when = recordedAt(name) ?? v?.creationDate ?? Date.distantPast
    guard when >= state.since, (v?.fileSize ?? 0) > 0 else { continue }
    if let m = v?.contentModificationDate, Date().timeIntervalSince(m) < settle { continue }   // not settled yet

    var title = (label[name] ?? "").trimmingCharacters(in: .whitespaces)
    if title.isEmpty { title = "Voice Memo" }
    title = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
    let base = "\(outName.string(from: when)) \(title)"
    var dest = inbox.appendingPathComponent("\(base).\(file.pathExtension)")
    var n = 2
    while fm.fileExists(atPath: dest.path) {
        dest = inbox.appendingPathComponent("\(base) (\(n)).\(file.pathExtension)"); n += 1
    }
    if dryRun { log("would import \(name) -> \(dest.lastPathComponent)"); continue }
    do {
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        // Copy under a dot-name (the transcriber ignores those), then rename: never a half-copied file.
        let tmp = inbox.appendingPathComponent(".importing-\(UUID().uuidString)")
        try fm.copyItem(at: file, to: tmp)
        try fm.moveItem(at: tmp, to: dest)
        state.imported.append(name); save(state); imported += 1
        log("imported \(name) -> \(dest.lastPathComponent)")
    } catch {
        log("FAILED to import \(name): \(error.localizedDescription)")
    }
}
if imported > 0 { log("\(imported) new memo(s) sent to the Inbox") }

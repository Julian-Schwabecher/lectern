// What a lecture is made of: its files, its words and marks, and its transcript as text to read (library.swift shows it).
// The transcript has the times in a margin, so a turn reads as a paragraph. Student questions and the marks made in class
// sit on a tint. A word carries its time: hover and click it to play from there. Copying a selection keeps the speaker and time.
// Each lecture carries a Draft or Final badge: Final once the accurate pass wrote it.
import Cocoa
import AVFoundation

struct TranscriptWord {
    let text: String
    let start: Double
    let end: Double
}

struct TranscriptTurn {
    let speaker: String
    let start: Double
    let end: Double
    let text: String
    let words: [TranscriptWord]
    var math: String = ""
    var mathSpans: [MathSpan] = []
    /// Lectern's own label for this voice, when somebody gave it a name.
    var label = ""
    /// Which turn of the JSON this is, and its text there. The page leaves out empty turns and can add [unclear].
    var index = 0
    var stored = ""
    /// What Lectern heard, when somebody corrected it.
    var was: String?
    var language = englishCode

    var own: String { label.isEmpty ? speaker : label }
}

/// When the words of a turn were said: one WordTimes over all of them. With an attribute for each word a long lecture is slow
/// to open and to copy.
let transcriptTimeKey = NSAttributedString.Key("lecternTime")
let transcriptSpeakerKey = NSAttributedString.Key("lecternSpeaker")
let transcriptTurnKey = NSAttributedString.Key("lecternTurn")
let transcriptKindKey = NSAttributedString.Key("lecternKind")
/// The tint behind a student's turn or a mark, drawn by TranscriptTextView.
let transcriptBlockKey = NSAttributedString.Key("lecternBlock")
/// What Copy writes instead of the text on screen: a mark reads "This matters" and is saved as "this matters".
let transcriptRawKey = NSAttributedString.Key("lecternRaw")
/// A line from Lectern to the reader above the transcript. It is not copied.
let transcriptNoticeKey = NSAttributedString.Key("lecternNotice")

/// The words of a turn in the order they stand on the page, each with its place in the whole text and when it was said.
final class WordTimes: NSObject {
    private(set) var words: [(start: Double, range: NSRange)] = []

    /// Two pieces with one time and nothing between them are one: a formula and the comma after it.
    func add(_ range: NSRange, _ start: Double) {
        guard range.length > 0 else { return }
        if let last = words.last, NSMaxRange(last.range) == range.location, last.start == start {
            words[words.count - 1].range.length += range.length
        } else { words.append((start, range)) }
    }

    /// The word at a place. Nil between two words.
    func index(at place: Int) -> Int? {
        var lo = 0, hi = words.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if words[mid].range.location <= place { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 && NSLocationInRange(place, words[lo - 1].range) ? lo - 1 : nil
    }

    func time(at place: Int) -> Double? { index(at: place).map { words[$0].start } }

    /// The word at a place, with those that touch it: some languages have no spaces.
    func stretch(at place: Int) -> NSRange? {
        guard let i = index(at: place) else { return nil }
        var from = i, to = i
        while from > 0, NSMaxRange(words[from - 1].range) == words[from].range.location { from -= 1 }
        while to + 1 < words.count, NSMaxRange(words[to].range) == words[to + 1].range.location { to += 1 }
        return NSUnionRange(words[from].range, words[to].range)
    }
}

func jsonSeconds(_ any: Any?) -> Double? {
    if let d = any as? Double { return d }
    if let n = any as? NSNumber { return n.doubleValue }
    if let i = any as? Int { return Double(i) }
    return nil
}

/// A lecture has ten thousand words. They are read as the parser left them: a Swift dictionary for each takes longer than the parsing.
func loadWords(_ raw: Any?) -> [TranscriptWord] {
    guard let arr = raw as? [NSDictionary] else { return [] }
    let textKey = "text" as NSString, startKey = "start" as NSString, endKey = "end" as NSString
    return arr.compactMap { w in
        var text = w.object(forKey: textKey) as? String ?? ""
        // Most words have a plain letter or a full stop at each end, and nothing to trim.
        if let first = text.utf8.first, let last = text.utf8.last, !(0x21...0x7E).contains(first) || !(0x21...0x7E).contains(last) {
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty, let start = (w.object(forKey: startKey) as? NSNumber)?.doubleValue else { return nil }
        return TranscriptWord(text: text, start: start, end: (w.object(forKey: endKey) as? NSNumber)?.doubleValue ?? start)
    }
}

/// When each of the `count` words of a turn starts. A word keeps the time it has in the JSON, also where the text was changed around it.
/// Only the words without one share the room between their neighbours, or the whole turn when it has no times.
func wordStarts(_ turn: TranscriptTurn, count: Int, unclear: Bool) -> [Double] {
    // Nearly every turn is its words with a space between them. Then there is nothing to match, or to split.
    if !unclear, !writesWithoutSpaces(turn.language), turn.words.count == count, turn.text == turn.words.lazy.map(\.text).joined(separator: " ") { return turn.words.map(\.start) }
    let body = Array(spokenWords(turn.text, turn.language).dropFirst(unclear ? 1 : 0))
    var out: [Double] = unclear ? [turn.start] : []
    guard !body.isEmpty else { return out }
    // One entry can hold two words, "New York". Older JSON counted the mark as a word.
    var said: [TranscriptWord] = []
    for w in turn.words where w.text != "[unclear]" {
        let parts = spokenWords(w.text, turn.language), step = (w.end - w.start) / Double(max(1, parts.count))
        for (i, part) in parts.enumerated() {
            said.append(.init(text: part, start: w.start + Double(i) * step, end: w.start + Double(i + 1) * step))
        }
    }
    func plain(_ word: String) -> String {
        let letters = word.lowercased().filter { $0.isLetter || $0.isNumber }
        return letters.isEmpty ? word : letters
    }
    let written = body.map(plain), heard = said.map { plain($0.text) }
    if written == heard { return out + said.map(\.start) }

    var gone = Set<Int>(), new = Set<Int>()
    for change in written.difference(from: heard) {
        switch change {
        case .remove(let i, _, _): gone.insert(i)
        case .insert(let i, _, _): new.insert(i)
        }
    }
    let same = Array(zip(body.indices.filter { !new.contains($0) }, said.indices.filter { !gone.contains($0) }))
    var i = 0, k = 0, from = turn.start
    for (nextWord, nextTime) in same + [(body.count, said.count)] {
        if nextWord - i == nextTime - k {   // as many other words as were heard here: "2" for "two"
            for n in 0..<(nextWord - i) { out.append(said[k + n].start) }
        } else {
            let to = nextTime < said.count ? said[nextTime].start : turn.end
            from = min(from, to)   // times can overlap a little, and the page needs them in order
            for n in i..<nextWord { out.append(from + (to - from) * Double(n - i) / Double(nextWord - i)) }
        }
        guard nextTime < said.count else { break }
        out.append(said[nextTime].start)
        from = said[nextTime].end
        i = nextWord + 1
        k = nextTime + 1
    }
    return out
}

/// The words of a turn, each with its start.
func timedWords(_ turn: TranscriptTurn) -> [(text: String, start: Double)] {
    let tokens = spokenWords(turn.text, turn.language)
    return Array(zip(tokens, wordStarts(turn, count: tokens.count, unclear: tokens.first == "[unclear]"))).map { (text: $0.0, start: $0.1) }
}

/// Where the words of a text are, as `spokenWords` finds them.
func wordRanges(_ text: String, _ language: String = englishCode) -> [NSRange] {
    if writesWithoutSpaces(language) { return spacelessRanges(text) }
    var ranges: [NSRange] = []
    var at = 0, from: Int?
    func endWord() {
        guard let first = from else { return }
        ranges.append(NSRange(location: first, length: at - first))
        from = nil
    }
    // In plain ASCII a byte is a letter. Elsewhere an accent can belong to the space before it.
    if text.utf8.allSatisfy({ $0 < 0x80 }) {
        for byte in text.utf8 {
            if byte == 0x20 || (0x09...0x0D).contains(byte) { endWord() } else if from == nil { from = at }
            at += 1
        }
    } else {
        for ch in text {
            if ch.isWhitespace { endWord() } else if from == nil { from = at }
            at += ch.utf16.count
        }
    }
    endWord()
    return ranges
}

struct TranscriptMark {
    let t: Double
    let label: String
}

struct TranscriptSlide {
    let turn: Int
    let marker: String
}

struct TranscriptChapter {
    let turn: Int
    let heading: String
}

struct TranscriptDoc {
    var title: String
    var when: String
    var detail: String
    var duration: Double?
    var audio: URL?
    var notes: URL?
    var markdown: URL
    var turns: [TranscriptTurn]
    var marks: [TranscriptMark]
    var slides: [TranscriptSlide]
    var chapters: [TranscriptChapter]
    var body: String          // markdown fallback when the JSON has no turns
    var id = ""
    /// The names that the accurate version could not be given without guessing (unplaced_edits in the JSON).
    var unplacedNames: [String] = []
    /// The corrections that found no place there: when each was said, and what was changed.
    var unplacedTexts: [(time: Double, change: String)] = []
}

func clockStamp(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded(.down)))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
    return String(format: "%02d:%02d", s / 60, s % 60)
}

/// A recording's heading: dated names use the class and topic; anything else is the file name.
func recordingHeading(_ stem: String, cls: String) -> (when: String, title: String) {
    if !cls.isEmpty, let head = lectureHeading(stem, cls: cls) { return head }
    guard let m = stem.range(of: #"^\d{4}-\d{2}-\d{2}( \d{2}\.\d{2})?"#, options: .regularExpression) else {
        return ("", stem)
    }
    let parts = stem[m].split(separator: " ").map(String.init)
    guard let day = stampFormatter("yyyy-MM-dd").date(from: parts[0]) else { return ("", stem) }
    let when = stamp(day, "EEE MMM d") + (parts.count > 1 ? ", " + parts[1].replacingOccurrences(of: ".", with: ":") : "")
    let rest = stem[m.upperBound...].trimmingCharacters(in: .whitespaces)
    return (when, rest.isEmpty ? stem : rest)
}

/// The engines of the accurate pass (ACCURATE_ENGINES in transcribe_meetings.py). Any other engine, or none, is a draft.
let accurateEngines: Set<String> = ["qwen3-asr", "cohere-asr", "cloud-asr"]

/// Final: the accurate pass wrote this transcript, so it won't be replaced. Draft: the fast pass's text.
func transcriptIsFinal(_ d: [String: Any]) -> Bool {
    accurateEngines.contains(d["engine"] as? String ?? "")
}

/// Which version of a file this is. The change time is in it because the pipeline puts a transcript's
/// modification time back after adding chapters or maths.
struct FileStamp: Equatable {
    let modified, changed: Date
    let size: Int64

    init?(_ url: URL) {
        var s = stat()
        guard stat(url.path, &s) == 0 else { return nil }
        func date(_ t: timespec) -> Date { Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_nsec) / 1e9) }
        modified = date(s.st_mtimespec)
        changed = date(s.st_ctimespec)
        size = s.st_size
    }
}

/// `text.contains(word)` for long texts. Plain letters are looked for as bytes, 25 times faster. Next to an accent
/// or another mark a match may be part of a character, and K, ; and ` have twins elsewhere in Unicode, so `contains`
/// decides those, and line breaks, which can be one character of two bytes.
func holds(_ text: String, _ word: String) -> Bool {
    guard !word.isEmpty, word.utf8.allSatisfy({ $0 < 0x80 && !"K;`\r\n".utf8.contains($0) }) else { return text.contains(word) }
    var text = text, word = word
    let plain: Bool? = text.withUTF8 { t in
        word.withUTF8 { w in
            guard let base = t.baseAddress, let hit = memmem(base, t.count, w.baseAddress!, w.count) else { return false }
            let from = UnsafeRawPointer(hit) - UnsafeRawPointer(base), to = from + w.count
            return (from == 0 || t[from - 1] < 0x80) && (to == t.count || t[to] < 0x80) ? true : nil
        }
    }
    return plain ?? text.contains(word)
}

/// Goes through JSON without building anything, and copies it except for the values of some keys. Strict, and it gives up
/// on what is rare in a transcript, so that JSONSerialization alone decides what those files hold.
private struct JSONSkipper {
    let bytes: UnsafeBufferPointer<UInt8>
    let skipped: [[UInt8]]
    var i = 0
    var kept = Data()
    var copied = 0
    var skipping = false

    /// The JSON with null in place of each skipped value. Nil when it gave up.
    mutating func rest() -> Data? {
        guard next(is: "{"), value(depth: 0) else { return nil }
        space()
        guard i == bytes.count else { return nil }
        kept.append(contentsOf: bytes[copied...])
        return kept
    }

    private mutating func space() {
        while i < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[i]) { i += 1 }
    }

    private mutating func next(is c: Unicode.Scalar) -> Bool {
        space()
        return i < bytes.count && bytes[i] == UInt8(ascii: c)
    }

    private mutating func take(_ c: Unicode.Scalar) -> Bool {
        guard next(is: c) else { return false }
        i += 1
        return true
    }

    private mutating func value(depth: Int) -> Bool {
        space()
        guard i < bytes.count, depth < 100 else { return false }
        switch bytes[i] {
        case UInt8(ascii: "\""): return string()
        case UInt8(ascii: "{"):
            i += 1
            if take("}") { return true }
            repeat { guard member(depth: depth) else { return false } } while take(",")
            return take("}")
        case UInt8(ascii: "["):
            i += 1
            if take("]") { return true }
            repeat { guard value(depth: depth + 1) else { return false } } while take(",")
            return take("]")
        case UInt8(ascii: "t"): return word("true")
        case UInt8(ascii: "f"): return word("false")
        case UInt8(ascii: "n"): return word("null")
        default: return number()
        }
    }

    private mutating func member(depth: Int) -> Bool {
        guard next(is: "\"") else { return false }
        let from = i
        guard string() else { return false }
        let key = bytes[(from + 1)..<(i - 1)]
        guard !key.contains(UInt8(ascii: "\\")), take(":") else { return false }
        guard !skipping, skipped.contains(where: { $0.elementsEqual(key) }) else { return value(depth: depth + 1) }
        kept.append(contentsOf: bytes[copied..<i])
        kept.append(contentsOf: "null".utf8)
        skipping = true
        defer { skipping = false; copied = i }
        return value(depth: depth + 1)
    }

    private mutating func string() -> Bool {
        i += 1
        while i < bytes.count {
            let c = bytes[i]
            i += 1
            if c == UInt8(ascii: "\"") { return true }
            guard c >= 0x20, c < 0x80 else { return false }
            guard c == UInt8(ascii: "\\") else { continue }
            guard i < bytes.count else { return false }
            let escape = bytes[i]
            i += 1
            if escape == UInt8(ascii: "u") {
                guard let unit = hex() else { return false }
                // Half of a pair is refused, as JSONSerialization does.
                guard unit >> 11 == 0x1B else { continue }
                guard unit < 0xDC00, word("\\u"), let low = hex(), low >> 10 == 0x37 else { return false }
            } else if !"\"\\/bfnrt".utf8.contains(escape) { return false }
        }
        return false
    }

    private mutating func hex() -> Int? {
        guard i + 4 <= bytes.count else { return nil }
        var unit = 0
        for _ in 0..<4 {
            guard let digit = Character(Unicode.Scalar(bytes[i])).hexDigitValue else { return nil }
            unit = unit << 4 | digit
            i += 1
        }
        return unit
    }

    /// A long number, or one with a large exponent, may be more or less than a Double holds, which JSONSerialization refuses.
    private mutating func number() -> Bool {
        let from = i
        if bytes[i] == UInt8(ascii: "-") { i += 1 }
        let zero = i < bytes.count && bytes[i] == UInt8(ascii: "0"), whole = digits()
        guard whole > 0, whole == 1 || !zero else { return false }
        if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
            i += 1
            guard digits() > 0 else { return false }
        }
        if i < bytes.count, bytes[i] | 0x20 == UInt8(ascii: "e") {
            i += 1
            guard word("-"), (1...2).contains(digits()) else { return false }
        }
        return i - from <= 40
    }

    private mutating func digits() -> Int {
        let from = i
        while i < bytes.count, bytes[i] &- 0x30 < 10 { i += 1 }
        return i - from
    }

    private mutating func word(_ w: StaticString) -> Bool {
        let n = w.utf8CodeUnitCount
        guard i + n <= bytes.count, memcmp(bytes.baseAddress! + i, w.utf8Start, n) == 0 else { return false }
        i += n
        return true
    }
}

/// The JSON object in a file, without what these keys hold, wherever they are in it: null is there instead, or still the
/// value when the file has something unusual in it. Nearly all of a transcript is its words, and most readers need none.
/// Nil for what JSONSerialization refuses, also when the damage is in a part left out.
func transcriptJSON(_ file: URL, without keys: [String]) -> [String: Any]? {
    guard let data = try? Data(contentsOf: file) else { return nil }
    let rest = data.withUnsafeBytes {
        var skipper = JSONSkipper(bytes: $0.bindMemory(to: UInt8.self), skipped: keys.map { Array($0.utf8) })
        return skipper.rest()
    }
    return (try? JSONSerialization.jsonObject(with: rest ?? data)) as? [String: Any]
}

private let lectureFieldsLock = NSLock()
private var lectureFieldsCache: [String: (stamp: FileStamp, fields: [String: Any])] = [:]

/// A transcript JSON without its turns, kept until the file changes. A new lecture then costs the
/// Lectures list one file to read, not every one there is. Nil when it cannot be read.
func lectureFields(_ file: URL) -> [String: Any]? {
    let stamp = FileStamp(file)
    lectureFieldsLock.lock()
    let hit = lectureFieldsCache[file.path]
    lectureFieldsLock.unlock()
    if let hit, hit.stamp == stamp { return hit.fields }
    // A file that cannot be read, still downloading from iCloud say, is tried again next time.
    guard let stamp, var fields = autoreleasepool(invoking: { transcriptJSON(file, without: ["turns", "all_turns"]) }) else { return nil }
    fields["turns"] = nil
    fields["all_turns"] = nil
    lectureFieldsLock.lock()
    lectureFieldsCache[file.path] = (stamp, fields)
    lectureFieldsLock.unlock()
    return fields
}

/// Reads the fields of the lectures not read yet on all cores. One after the other, a year of lectures takes a third of a
/// second when the app starts. One new lecture is left to whoever asks for it.
private func readLectureFields(_ files: [URL]) {
    lectureFieldsLock.lock()
    let new = files.filter { lectureFieldsCache[$0.path] == nil }
    lectureFieldsLock.unlock()
    guard new.count > 4 else { return }
    DispatchQueue.concurrentPerform(iterations: new.count) { _ = lectureFields(new[$0]) }
}

func lectureDetail(_ d: [String: Any]) -> (detail: String, rating: String?) {
    let rating = (d["quality"] as? [String: Any])?["rating"] as? String
    if d["alternate_of"] != nil { return ("Second recording", rating) }
    if let rating { return ("Audio \(rating)", rating) }
    if (d["engine"] as? String) == "import" { return ("Imported text", nil) }
    return (transcriptIsFinal(d) ? "Accurate" : "Fast draft", nil)
}

/// A lecture's detail without what its Draft or Final badge already says, so it keeps the audio's quality.
func beyondBadge(_ detail: String) -> String {
    ["Fast draft", "Accurate"].contains(detail) ? "" : detail
}

func resolvedAudioURL(_ path: String) -> URL {
    path.hasPrefix("/") ? URL(fileURLWithPath: path) : meetingsDir.appendingPathComponent(path)
}

func audioURL(from d: [String: Any]) -> URL? {
    guard let path = d["audio"] as? String, !path.isEmpty else { return nil }
    let url = resolvedAudioURL(path)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
}

struct LectureFile {
    let title: String
    let url: URL
}

/// A path as Finder would name it: iCloud Drive, then ~.
func displayPath(_ url: URL) -> String {
    let path = url.path
    let homePath = home.path
    let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs").path
    if path == icloud { return "iCloud Drive" }
    if path.hasPrefix(icloud + "/") { return "iCloud Drive" + String(path.dropFirst(icloud.count)) }
    if path == homePath { return "~" }
    if path.hasPrefix(homePath + "/") { return "~" + String(path.dropFirst(homePath.count)) }
    return path
}

/// The class vocab file's `@folder:` line, if it names a course folder.
func classCourseFolder(_ cls: String) -> URL? {
    guard !cls.isEmpty else { return nil }
    let file = vocabDir.appendingPathComponent("\(cls).txt")
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
    for line in listLines(text) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("@folder:") else { continue }
        let path = trimmed.dropFirst("@folder:".count).trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? nil : URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
    return nil
}

/// Files that belong to this lecture and are still on this Mac.
func lectureFiles(_ lecture: PipelineStatus.Lecture) -> [LectureFile] {
    let fm = FileManager.default
    let folder = lecture.json.deletingLastPathComponent()
    let stem = lecture.json.deletingPathExtension().lastPathComponent
    var files: [LectureFile] = []
    func add(_ title: String, _ url: URL?) {
        guard let url, fm.fileExists(atPath: url.path) else { return }
        files.append(.init(title: title, url: url))
    }
    add("Show transcript", lecture.transcript)
    let d = lectureFields(lecture.json) ?? [:]
    if let audio = lecture.audio ?? audioURL(from: d) {
        add("Show recording", audio)
    } else if let path = d["audio"] as? String, !path.isEmpty {
        let parent = resolvedAudioURL(path).deletingLastPathComponent()
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue {
            files.append(.init(title: "Show recording folder", url: parent))
        }
    }
    add("Show notes", lecture.notes ?? folder.appendingPathComponent("\(stem).notes.md"))
    add("Show subtitles", folder.appendingPathComponent("\(stem).srt"))
    add("Show JSON", lecture.json)
    let anchor = lectureSlideAnchor(lecture)
    for file in attachedSlideFiles(beside: anchor) {
        add("Show \(file.lastPathComponent)", file)
    }
    if let dest = classCourseFolder(lecture.cls) {
        add("Show course copy", dest.appendingPathComponent("\(stem).md"))
    }
    return files
}

func lectureFileURL(_ path: String) -> URL {
    path.hasPrefix("/") ? URL(fileURLWithPath: path) : transcripts.appendingPathComponent(path)
}

/// From the file name. A name with only the day takes the time from the transcript.
private func lectureStart(_ stem: String, _ d: [String: Any], cls: String) -> Date? {
    if !hasCodeForTime(stem, cls: cls), let named = recordingStart(fromName: stem) { return named }
    return ["scheduled_start", "started_at"].compactMap { (d[$0] as? String).flatMap(parseFlexibleDate) }.first {
        stem.hasPrefix(stamp($0, "yyyy-MM-dd")) && $0 != localCalendar.startOfDay(for: $0)
    }
}

func lecture(fromJSON file: URL, cls: String) -> PipelineStatus.Lecture {
    let fm = FileManager.default
    let stem = file.deletingPathExtension().lastPathComponent
    let head = recordingHeading(stem, cls: cls)
    let folder = file.deletingLastPathComponent()
    let d = lectureFields(file) ?? [:]
    let info = lectureDetail(d)
    let notes = folder.appendingPathComponent("\(stem).notes.md")
    let markdown = folder.appendingPathComponent("\(stem).md")
    return .init(when: head.when, title: head.title, detail: info.detail, rating: info.rating,
                 transcript: markdown,
                 notes: fm.fileExists(atPath: notes.path) ? notes : nil,
                 json: file, cls: cls, audio: audioURL(from: d),
                 spoken: "", isFinal: transcriptIsFinal(d) || onlyTranscript(),
                 start: lectureStart(stem, d, cls: cls), seconds: jsonSeconds(d["duration"]))
}

extension PipelineStatus.Lecture {
    /// The day it belongs to. A file name with only a date gives no time to start at.
    var day: Date? { start ?? scheduleDay(String(json.lastPathComponent.prefix(10))) }
    /// The title without the class in front of it, for lists that show the class on its own.
    var topic: String {
        title.hasPrefix(cls + " – ") ? String(title.dropFirst(cls.count + 3)) : title
    }
    /// "48 min", or "1 h 50 min". Empty when the length is not known.
    var length: String { seconds.map(lengthLabel) ?? "" }
}

func lengthLabel(_ seconds: Double) -> String {
    let minutes = Int((seconds / 60).rounded())
    if minutes < 1 { return "\(max(1, Int(seconds.rounded()))) s" }
    if minutes < 60 { return "\(minutes) min" }
    return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
}

/// What was said in a lecture as a search looks at it.
struct SpokenText {
    let text, lowered: String
    /// How many bytes from the start each letter has its place in both, and none is also found as plain letters: "ß" is, as "ss".
    let plain: Int

    init(_ text: String) {
        self.text = text
        lowered = text.lowercased()
        var bytes = 0, known: Set<Unicode.Scalar> = []
        for c in text.unicodeScalars {
            if !c.isASCII, !known.contains(c) {
                let folded = String(c).folding(options: .caseInsensitive, locale: nil)
                if c.properties.lowercaseMapping.utf8.count != UTF8.width(c) || folded.unicodeScalars.contains(where: \.isASCII) { break }
                known.insert(c)
            }
            bytes += UTF8.width(c)
        }
        plain = bytes
    }

    /// `text.range(of: query, options: .caseInsensitive)`, which takes a millisecond for a lecture. Plain letters are
    /// looked for as bytes, as in `holds`. Where that could find another place, the slow way decides.
    func firstMatch(_ query: String) -> Range<String.Index>? {
        if !query.isEmpty, query.utf8.allSatisfy({ $0 < 0x80 && !";`\r\n".utf8.contains($0) }) {
            var lowered = lowered, word = query.lowercased()
            let (sure, bytes): (Bool, Range<Int>?) = lowered.withUTF8 { t in
                word.withUTF8 { w in
                    guard let base = t.baseAddress, let hit = memmem(base, t.count, w.baseAddress!, w.count) else {
                        return (plain == text.utf8.count, nil)
                    }
                    let from = UnsafeRawPointer(hit) - UnsafeRawPointer(base), to = from + w.count
                    return (to <= plain && (from == 0 || t[from - 1] < 0x80) && (to == t.count || t[to] < 0x80), from..<to)
                }
            }
            if sure {
                return bytes.map { text.utf8.index(text.startIndex, offsetBy: $0.lowerBound)..<text.utf8.index(text.startIndex, offsetBy: $0.upperBound) }
            }
        }
        return text.range(of: query, options: .caseInsensitive)
    }
}

/// Spoken search text is built only when Lectures search needs it, then kept until the JSON changes.
private let spokenCacheLock = NSLock()
private var spokenCache: [String: (stamp: FileStamp?, said: SpokenText)] = [:]

/// With `read: false` nil for a lecture that was not read since its JSON changed.
func spokenText(_ lecture: PipelineStatus.Lecture, read: Bool = true) -> SpokenText? {
    if !lecture.spoken.isEmpty { return SpokenText(lecture.spoken) }
    let stamp = FileStamp(lecture.json)
    spokenCacheLock.lock()
    let hit = spokenCache[lecture.json.path]
    spokenCacheLock.unlock()
    if let hit, hit.stamp == stamp { return hit.said }
    guard read else { return nil }
    let said = SpokenText(autoreleasepool {
        lectureSpokenText(transcriptJSON(lecture.json, without: ["words", "math_spans", "all_turns"]) ?? [:], markdown: lecture.transcript)
    })
    spokenCacheLock.lock()
    spokenCache[lecture.json.path] = (stamp, said)
    spokenCacheLock.unlock()
    return said
}

func cachedLectureSpokenText(_ lecture: PipelineStatus.Lecture) -> String { spokenText(lecture)?.text ?? "" }

/// Reads what a search needs of these lectures on all cores, off the main thread. `done` runs on the main thread.
func prepareLectureSearch(_ lectures: [PipelineStatus.Lecture], done: @escaping () -> Void) {
    let cores = ProcessInfo.processInfo.activeProcessorCount, left = DispatchGroup()
    for core in 0..<min(cores, lectures.count) {
        left.enter()
        let t = Thread {
            for i in stride(from: core, to: lectures.count, by: cores) { _ = spokenText(lectures[i]) }
            left.leave()
        }
        t.stackSize = 8 << 20   // as on the main thread, because a long formula nests deep
        t.qualityOfService = .userInitiated
        t.start()
    }
    left.notify(queue: .main, execute: done)
}

/// The catalog at Transcripts/index.json, when the pipeline has written one.
func recordingsFromIndex() -> [PipelineStatus.Lecture]? {
    let index = transcripts.appendingPathComponent("index.json")
    guard let data = try? Data(contentsOf: index),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rows = root["lectures"] as? [[String: Any]] else { return nil }
    readLectureFields(rows.compactMap { ($0["json"] as? String).flatMap { $0.isEmpty ? nil : lectureFileURL($0) } })
    var found: [PipelineStatus.Lecture] = []
    for row in rows {
        guard let rel = row["json"] as? String, !rel.isEmpty else { continue }
        let file = lectureFileURL(rel)
        guard FileManager.default.fileExists(atPath: file.path) else { continue }
        let folder = file.deletingLastPathComponent()
        let cls = (row["class"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (folder.standardizedFileURL == transcripts.standardizedFileURL ? "" : folder.lastPathComponent)
        found.append(lecture(fromJSON: file, cls: cls))
    }
    return found
}

/// Walk Transcripts/ when there is no catalog yet. Skip the catalog and the kept drafts.
func recordingsByWalking() -> [PipelineStatus.Lecture] {
    let fm = FileManager.default
    var found: [(stem: String, file: URL, cls: String)] = []
    func take(_ folder: URL, cls: String) {
        for f in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        where f.hasSuffix(".json") && !f.hasSuffix(".fast.json") && f != "index.json" {
            found.append((String(f.dropLast(5)), folder.appendingPathComponent(f), cls))
        }
    }
    take(transcripts, cls: "")
    for name in (try? fm.contentsOfDirectory(atPath: transcripts.path)) ?? [] where !name.hasPrefix(".") {
        let folder = transcripts.appendingPathComponent(name)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { continue }
        take(folder, cls: name)
    }
    let dated = found.filter { $0.stem.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil }
        .sorted { $0.stem > $1.stem }
    let rest = found.filter { $0.stem.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) == nil }
        .sorted { $0.stem.localizedStandardCompare($1.stem) == .orderedAscending }
    readLectureFields(found.map(\.file))
    return (dated + rest).map { lecture(fromJSON: $0.file, cls: $0.cls) }
}

private let recordingsCacheLock = NSLock()
private var recordingsCache: (stamp: String, lectures: [PipelineStatus.Lecture])?

func recordingsStamp() -> String {
    let index = transcripts.appendingPathComponent("index.json")
    var bits: [String] = []
    if let attrs = try? FileManager.default.attributesOfItem(atPath: index.path),
       let mtime = attrs[.modificationDate] as? Date {
        bits.append("index:\(mtime.timeIntervalSince1970)")
    }
    func take(_ folder: URL) {
        for f in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where f.hasSuffix(".json") && !f.hasSuffix(".fast.json") && f != "index.json" || f.hasSuffix(".notes.md") {
            let url = folder.appendingPathComponent(f)
            bits.append("\(url.path):\(FileStamp(url)?.modified.timeIntervalSince1970 ?? 0)")
        }
    }
    take(transcripts)
    for name in (try? FileManager.default.contentsOfDirectory(atPath: transcripts.path)) ?? [] where !name.hasPrefix(".") {
        let folder = transcripts.appendingPathComponent(name)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { continue }
        take(folder)
    }
    return bits.joined(separator: "|")
}

/// Every finished transcript. Newest first. Reads Transcripts/index.json when it is there.
/// One read at a time: the window asks twice as it opens, and the second then takes what the first has read.
func allRecordings() -> [PipelineStatus.Lecture] {
    recordingsCacheLock.lock()
    defer { recordingsCacheLock.unlock() }
    let stamp = recordingsStamp()
    if let hit = recordingsCache, hit.stamp == stamp { return hit.lectures }
    let lectures = recordingsFromIndex() ?? recordingsByWalking()
    recordingsCache = (stamp, lectures)
    return lectures
}

/// Between the spoken words and their maths, as notation and as LaTeX, so the snippet in a row stays in one of the three.
let spokenTextBreak: Character = "\u{1E}"

/// What was said in a lecture, for search: JSON turns when they exist, otherwise the Markdown body.
func lectureSpokenText(_ d: [String: Any], markdown: URL) -> String {
    var bits: [String] = [], notation: [String] = [], latex: [String] = []
    for raw in d["turns"] as? [[String: Any]] ?? [] {
        let text = (raw["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { bits.append(text) }
        let math = (raw["math"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !math.isEmpty {
            latex.append(math)
            notation.append(renderMathInText(math))
        } else if !text.isEmpty, d["language"] == nil {   // spoken maths is read in English only
            let converted = convertSpokenMath(text)
            if !converted.spans.isEmpty {
                latex.append(converted.text)
                notation.append(renderMathInText(converted.text))
            }
        }
    }
    if bits.isEmpty, let md = try? String(contentsOf: markdown, encoding: .utf8) {
        if let cut = md.range(of: "\n---\n") {
            bits.append(String(md[cut.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            bits.append(md.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
    return [bits, notation, latex].filter { !$0.isEmpty }.map { $0.joined(separator: " ") }.joined(separator: String(spokenTextBreak))
}

/// Lectures search: title, date, class, and the words that were spoken. Only what a row shows: it leaves out "Audio good".
/// With `read: false` the words count only if they have been read already.
func lectureMatchesSearch(_ lecture: PipelineStatus.Lecture, query: String, read: Bool = true) -> Bool {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if q.isEmpty { return true }
    let heading = [lecture.title, lecture.when, lecture.cls, lecture.detail == "Second recording" ? lecture.detail : ""].joined(separator: " ")
    return holds(heading.lowercased() + " " + (spokenText(lecture, read: read)?.lowered ?? ""), q)
}

func loadTranscript(_ lecture: PipelineStatus.Lecture) -> TranscriptDoc {
    let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: lecture.json))) as? [String: Any] ?? [:]
    var turns: [TranscriptTurn] = []
    let language = d["language"] as? String ?? englishCode
    for (index, raw) in (d["turns"] as? [[String: Any]] ?? []).enumerated() {
        var text = (raw["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { continue }
        // Newer JSON keeps the spoken words and sets kept_draft. Older JSON put [unclear] in the text.
        let keptDraft = (raw["kept_draft"] as? Bool) == true && !text.hasPrefix("[unclear]")
        if keptDraft {
            text = "[unclear] " + text
        }
        let start = jsonSeconds(raw["start"]) ?? 0
        let mathVersion = (d["math_version"] as? Int) ?? (d["math_version"] as? NSNumber)?.intValue ?? 0
        var math = keptDraft || mathVersion < spokenMathVersion ? "" : (raw["math"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var spans = keptDraft || mathVersion < spokenMathVersion ? [] : loadMathSpans(raw["math_spans"])
        if math.isEmpty, language == englishCode {
            let converted = convertSpokenMath(text)
            if !converted.spans.isEmpty {
                math = converted.text
                spans = converted.spans
            }
        }
        turns.append(.init(speaker: raw["speaker"] as? String ?? "Speaker",
                           start: start, end: jsonSeconds(raw["end"]) ?? start, text: text,
                           words: loadWords(raw["words"]), math: math, mathSpans: spans,
                           label: raw["label"] as? String ?? "", index: index, stored: raw["text"] as? String ?? "",
                           was: (raw["was"] as? [String: Any])?["text"] as? String, language: language))
    }
    var marks: [TranscriptMark] = []
    for raw in d["marks"] as? [[String: Any]] ?? [] {
        guard let label = raw["label"] as? String, !label.isEmpty else { continue }
        marks.append(.init(t: raw["t"] as? Double ?? 0, label: label))
    }
    var slides: [TranscriptSlide] = []
    for raw in d["slides"] as? [[String: Any]] ?? [] {
        guard let marker = raw["marker"] as? String, !marker.isEmpty else { continue }
        slides.append(.init(turn: raw["turn"] as? Int ?? 0, marker: marker))
    }
    var chapters: [TranscriptChapter] = []
    for raw in d["chapters"] as? [[String: Any]] ?? [] {
        let heading = raw["heading"] as? String ?? ""
        guard !heading.isEmpty else { continue }
        chapters.append(.init(turn: raw["turn"] as? Int ?? 0, heading: heading))
    }
    var body = ""
    if turns.isEmpty, let md = try? String(contentsOf: lecture.transcript, encoding: .utf8) {
        if let cut = md.range(of: "\n---\n") { body = String(md[cut.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) }
        else { body = md.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    return TranscriptDoc(title: lecture.title, when: lecture.when, detail: lecture.detail,
                         duration: d["duration"] as? Double, audio: lecture.audio ?? audioURL(from: d),
                         notes: lecture.notes, markdown: lecture.transcript, turns: turns, marks: marks,
                         slides: slides, chapters: chapters, body: body, id: d["id"] as? String ?? "",
                         unplacedNames: (d["unplaced_edits"] as? [[String: Any]] ?? []).filter { $0["do"] as? String == "name" }.compactMap { $0["name"] as? String },
                         unplacedTexts: (d["unplaced_edits"] as? [[String: Any]] ?? []).filter { $0["do"] as? String == "text" }.map(unplacedText))
}

/// The instructor is the page's normal voice, so only a student's name has a colour.
func speakerColor(_ label: String) -> NSColor {
    isStudent(label) ? studentColor : .secondaryLabelColor
}

/// By Lectern's own label, so a student who got a name is still one.
func isStudent(_ label: String) -> Bool { label.hasPrefix("Student") }
let studentColor = textShade(light: 0x1F63C7, dark: 0x7DB2FF)

private let askWords: Set<Substring> = ["who", "whom", "whose", "which", "what", "when", "where", "why", "how"]
private let askVerbs: Set<Substring> = ["is", "are", "was", "were", "am", "do", "does", "did", "can", "could",
                                        "would", "will", "shall", "should", "may", "might", "have", "has", "had"]
private let askNots: Set<Substring> = ["isn't", "aren't", "wasn't", "weren't", "don't", "doesn't", "didn't", "can't", "couldn't",
                                       "won't", "wouldn't", "shouldn't", "haven't", "hasn't", "hadn't"]
private let askSubjects: Set<Substring> = ["i", "you", "we", "they", "he", "she", "it", "that", "this", "there", "the", "these", "those"]
private let askFillers: Set<Substring> = ["so", "um", "uh", "er", "erm", "hmm", "sorry", "wait", "and", "but", "or", "okay", "ok", "oh", "yeah", "yes",
                                          "no", "well", "like", "then", "also", "actually", "professor", "sir", "miss", "hi", "hey", "unclear"]
private let askPhrases = ["i was wondering", "i'm wondering", "i am wondering", "question about", "have a question", "confused",
                          "i don't understand", "i do not understand", "i didn't understand", "i did not understand", "i don't get",
                          "could you", "can you", "would you", "will you", "can we", "could we", "should we", "does that mean",
                          "do you know", "does anyone know", "what if", "what about", "how about", "how come", "you mean"]

/// The rule of is_question_text in transcribe_meetings.py. Recognition often drops the question mark, so a sentence can also start like a question.
func asksSomething(_ text: String) -> Bool {
    if text.contains("?") { return true }
    var sentence: [Substring] = []
    for word in text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace) {
        sentence += word.split { !$0.isLetter && $0 != "'" }
        guard word.last == "." || word.last == "!" else { continue }
        if sentenceAsks(sentence) { return true }
        sentence = []
    }
    return sentenceAsks(sentence)
}

private func sentenceAsks(_ sentence: [Substring]) -> Bool {
    let words = Array(sentence.drop { askFillers.contains($0) })
    guard let first = words.first else { return false }
    let second = words.count > 1 ? words[1] : ""
    let short = first.hasSuffix("'s")   // what's, who's
    let stem = short ? first.dropLast(2) : first
    if askWords.contains(stem) {
        if short || askVerbs.contains(second) || askNots.contains(second) || second.hasSuffix("'s") { return true }
        switch stem {
        case "when", "where": return false   // "When we did it last time" is not a question
        case "what", "which": return !second.isEmpty && !askSubjects.contains(second) && second != "a" && second != "an"
        default: return true
        }
    }
    if askVerbs.contains(first) { return !(first == "have" && ["a", "an", "the", "fun"].contains(second)) }
    if askNots.contains(first) { return askSubjects.contains(second) }
    let all = words.joined(separator: " ")
    if askPhrases.contains(where: { holds(all, $0) }) { return true }
    return words.count >= 4 && all.hasSuffix(" right") && !["all right", "that's right", "that is right"].contains { all.hasSuffix($0) }
}

/// How a mark made in class looks: its symbol and its colour.
func markLook(_ label: String) -> (symbol: String, color: NSColor) {
    switch label.lowercased() {
    case "didn't follow": return ("questionmark.circle.fill", textShade(light: 0xB45309, dark: 0xFFB45C))
    case "this matters": return ("star.fill", textShade(light: 0x7C3AED, dark: 0xBF9BFF))
    case "deadline": return ("clock.fill", textShade(light: 0xC5221F, dark: 0xFF7B72))
    default: return ("bookmark.fill", textShade(light: 0x7C3AED, dark: 0xBF9BFF))
    }
}

func markTitle(_ label: String) -> String { label.prefix(1).uppercased() + label.dropFirst() }

/// One tint in the transcript. Each is its own object, so two next to each other stay two.
final class TranscriptBlock: NSObject {
    let color: NSColor
    init(_ color: NSColor) { self.color = color }
}

func turnAttributes(_ turn: TranscriptTurn, kind: String) -> [NSAttributedString.Key: Any] {
    [transcriptSpeakerKey: turn.speaker, transcriptTurnKey: NSNumber(value: turn.start), transcriptKindKey: kind]
}

/// Spoken text of a turn: each word carries its start time when the recording can be played.
/// When the turn has maths, formulas are shown as notation and keep the first spoken word's time.
func addTurnSpeech(_ out: NSMutableAttributedString, _ turn: TranscriptTurn,
                   body: [NSAttributedString.Key: Any], timed: Bool) -> WordTimes {
    var speech = body.merging(turnAttributes(turn, kind: "speech")) { _, new in new }
    let said = WordTimes(), from = out.length
    if timed { speech[transcriptTimeKey] = said }
    if !turn.mathSpans.isEmpty {
        let tokens = turn.text.split(whereSeparator: \.isWhitespace)
        let mathFont = NSFont.systemFont(ofSize: (body[.font] as? NSFont)?.pointSize ?? 14)
        var mathAttrs = speech
        mathAttrs[.font] = NSFontManager.shared.convert(mathFont, toHaveTrait: .italicFontMask)
        addTurnMathSpeech(out, turn, tokens: tokens, times: timed ? wordStarts(turn, count: tokens.count, unclear: tokens.first == "[unclear]") : [],
                          speech: speech, math: mathAttrs, said: timed ? said : nil)
        return said
    }
    out.append(NSAttributedString(string: turn.text, attributes: speech))
    if timed {
        let words = wordRanges(turn.text, turn.language)
        let unclear = words.first?.length == 9 && turn.text.drop(while: \.isWhitespace).hasPrefix("[unclear]")
        for (word, start) in zip(words, wordStarts(turn, count: words.count, unclear: unclear)) {
            said.add(NSRange(location: from + word.location, length: word.length), start)
        }
    }
    return said
}

/// Maths turn: spoken words stay the seek targets; each formula is one notation run.
func addTurnMathSpeech(_ out: NSMutableAttributedString, _ turn: TranscriptTurn,
                       tokens: [Substring], times: [Double],
                       speech: [NSAttributedString.Key: Any], math: [NSAttributedString.Key: Any],
                       said: WordTimes?) {
    var i = 0
    var si = 0
    let spans = turn.mathSpans
    // The words between two formulas are added together. Their length is counted along: asking a long text
    // with one accent in it for its length reads it from the start.
    var words = "", length = out.length
    func addWords() {
        out.append(NSAttributedString(string: words, attributes: speech))
        words = ""
    }
    while i < tokens.count {
        if i > 0 { words += " "; length += 1 }
        if si < spans.count, spans[si].from == i, spans[si].to <= tokens.count {
            addWords()
            let sp = spans[si]
            out.append(mathNotation(sp.latex, math))
            if let punct = tokens[sp.to - 1].last, ".,;:!?".contains(punct) { out.append(NSAttributedString(string: String(punct), attributes: math)) }
            said?.add(NSRange(location: length, length: out.length - length), i < times.count ? times[i] : turn.start)
            length = out.length
            i = sp.to
            si += 1
            continue
        }
        let token = tokens[i].utf16.count
        if i < times.count { said?.add(NSRange(location: length, length: token), times[i]) }
        words += tokens[i]
        length += token
        i += 1
    }
    addWords()
}

/// Selected transcript text, rewritten so each turn keeps its speaker and timestamp.
func copiedTranscript(_ attr: NSAttributedString, range: NSRange) -> String? {
    guard range.length > 0, NSMaxRange(range) <= attr.length else { return nil }
    var lines: [String] = []
    var sawTagged = false
    var speaker = ""
    var turnStart = 0.0
    var kind = ""
    var stamp = 0.0
    var speech = ""
    var plain = ""
    func flushPlain() {
        let text = plain.trimmingCharacters(in: .newlines)
        if !text.isEmpty { lines.append(text) }
        plain = ""
    }
    func flushTurn() {
        guard !speaker.isEmpty else { return }
        let body = speech.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = kind == "mark" || speaker == "Mark" ? "Mark" : speaker
        lines.append("**\(label)** [\(clockStamp(stamp))]: \(body)")
        speaker = ""; speech = ""; kind = ""
    }
    attr.enumerateAttributes(in: range, options: []) { attrs, sub, _ in
        let text = (attr.string as NSString).substring(with: sub)
        if attrs[transcriptNoticeKey] != nil { return }
        guard let who = attrs[transcriptSpeakerKey] as? String,
              let start = (attrs[transcriptTurnKey] as? NSNumber)?.doubleValue else {
            flushTurn()
            plain += text
            return
        }
        func time(_ place: Int) -> Double? { (attrs[transcriptTimeKey] as? WordTimes)?.time(at: place) }
        sawTagged = true
        flushPlain()
        let thisKind = attrs[transcriptKindKey] as? String ?? "speech"
        if who != speaker || start != turnStart {
            flushTurn()
            speaker = who
            turnStart = start
            kind = thisKind == "header" ? (who == "Mark" ? "mark" : "speech") : thisKind
            stamp = time(sub.location) ?? start
        }
        if thisKind == "header" { return }
        if speech.isEmpty, let t = time(sub.location) { stamp = t }
        if thisKind == "mark" { kind = "mark" }
        speech += attrs[transcriptRawKey] as? String ?? text
    }
    flushTurn()
    flushPlain()
    guard sawTagged else { return nil }
    return lines.joined(separator: "\n")
}

/// The pipeline's headings are only times, which Contents already shows. Then a chapter is called by its first words.
func chapterTitle(_ heading: String, _ turn: TranscriptTurn) -> String {
    guard heading.allSatisfy({ $0.isNumber || $0 == ":" }) else { return heading }
    let words = turn.text.split(whereSeparator: \.isWhitespace).filter { $0 != "[unclear]" }
    return words.isEmpty ? heading : words.prefix(8).joined(separator: " ") + (words.count > 8 ? "…" : "")
}

/// A place in a lecture worth jumping to: a chapter, a mark made in class, or a student's question.
struct TranscriptAnchor {
    enum Kind { case chapter, mark, question }
    let kind: Kind
    let title: String
    let time: Double
    let location: Int
}

/// A lecture ready to show: the text, the places to jump to, and when each word was said.
struct RenderedTranscript {
    var text = NSAttributedString()
    var anchors: [TranscriptAnchor] = []
    var words: [(start: Double, range: NSRange)] = []

    /// The word being said at a time: the last one that has started.
    func word(at t: Double) -> NSRange? {
        var lo = 0, hi = words.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if words[mid].start <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : words[lo - 1].range
    }

    /// When the letter at a place was said: the time of its word or, without word times, as far into its turn as the letter is.
    /// Nil when no turn starts at or after it.
    func time(at place: Int, in turns: [TranscriptTurn]) -> Double? {
        var found: Double?
        text.enumerateAttribute(transcriptTurnKey, in: NSRange(location: place, length: max(0, text.length - place))) { value, _, stop in
            guard let start = (value as? NSNumber)?.doubleValue, let range = turnRange(start) else { return }
            stop.pointee = true
            let at = max(place, range.location)
            if at == range.location { found = start; return }
            if let word = words.first(where: { NSMaxRange($0.range) > at }), NSLocationInRange(word.range.location, range) { found = word.start; return }
            let end = turns.first { $0.start == start }?.end ?? start
            found = start + (end - start) * Double(at - range.location) / Double(range.length)
        }
        return found
    }

    /// Where the words said at that time are, or the turn that comes nearest.
    func location(of time: Double, in turns: [TranscriptTurn]) -> Int? {
        guard let turn = turns.last(where: { $0.start <= time }) ?? turns.first, let range = turnRange(turn.start) else { return nil }
        if time <= turn.start { return range.location }
        if let word = word(at: time), NSLocationInRange(word.location, range) { return word.location }
        let part = turn.end > turn.start ? min(1, (time - turn.start) / (turn.end - turn.start)) : 0
        return min(range.location + Int(part * Double(range.length)), NSMaxRange(range) - 1)
    }

    /// The text of the turn that starts at this time.
    private func turnRange(_ start: Double) -> NSRange? {
        var found: NSRange?
        text.enumerateAttribute(transcriptTurnKey, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            guard (value as? NSNumber)?.doubleValue == start else { if found != nil { stop.pointee = true }; return }
            found = found.map { NSUnionRange($0, range) } ?? range
        }
        return found
    }
}

/// The transcript as selectable text: speakers, times, slide lines, marks and chapters.
func transcriptAttributed(_ doc: TranscriptDoc, showingNotes: Bool) -> NSAttributedString {
    renderTranscript(doc, showingNotes: showingNotes).text
}

/// Times stand in a margin and the words beside them, so the text has one straight edge to read down.
func renderTranscript(_ doc: TranscriptDoc, showingNotes: Bool, size: CGFloat = 15) -> RenderedTranscript {
    let out = NSMutableAttributedString()
    var anchors: [TranscriptAnchor] = []
    var timedTurns: [WordTimes] = []
    let bodyFont = NSFont.systemFont(ofSize: size)
    let italic = NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
    let stampFont = NSFont.monospacedDigitSystemFont(ofSize: max(10, size - 4), weight: .regular)
    let longest = max(doc.duration ?? 0, doc.turns.last?.end ?? 0, doc.marks.map(\.t).max() ?? 0)
    let gutter = ceil(NSAttributedString(string: clockStamp(longest), attributes: [.font: stampFont]).size().width) + 18

    func paragraph(first: CGFloat, before: CGFloat = 0, after: CGFloat) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = (size * 0.3).rounded()
        p.firstLineHeadIndent = first
        p.headIndent = gutter
        p.tabStops = [NSTextTab(textAlignment: .left, location: gutter)]
        p.paragraphSpacingBefore = before
        p.paragraphSpacing = after
        return p
    }
    let spoken = paragraph(first: 0, after: (size * 0.95).rounded())
    let speakerLine = paragraph(first: gutter, after: 1)
    let chapterLine = paragraph(first: gutter, before: (size * 1.2).rounded(), after: (size * 0.7).rounded())
    let body: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: spoken]
    func add(_ text: String, _ attrs: [NSAttributedString.Key: Any]) {
        out.append(NSAttributedString(string: text, attributes: attrs))
    }
    func done() -> RenderedTranscript {
        var words: [(start: Double, range: NSRange)] = []
        for turn in timedTurns { words += turn.words }
        return RenderedTranscript(text: out, anchors: anchors, words: words.sorted { $0.start < $1.start })
    }

    if showingNotes, let notes = doc.notes, let text = try? String(contentsOf: notes, encoding: .utf8) {
        appendNotes(out, text.trimmingCharacters(in: .whitespacesAndNewlines), size: size)
        return done()
    }
    if doc.turns.isEmpty {
        let plain = NSMutableParagraphStyle()
        plain.lineSpacing = (size * 0.3).rounded()
        plain.paragraphSpacing = (size * 0.8).rounded()
        var text = body
        text[.paragraphStyle] = plain
        if doc.body.isEmpty {
            text[.foregroundColor] = NSColor.secondaryLabelColor
            add("This recording has no transcript text yet.\n", text)
        } else {
            let converted = convertSpokenMath(doc.body)
            var math = text
            math[.font] = italic
            appendRenderedMath(out, (converted.spans.isEmpty ? doc.body : converted.text) + "\n", body: text, math: math)
        }
        return done()
    }

    func stampText(_ t: Double, _ style: NSParagraphStyle, color: NSColor = .secondaryLabelColor) -> [NSAttributedString.Key: Any] {
        [.font: stampFont, .foregroundColor: color, .paragraphStyle: style, .link: URL(string: "lectern://t/\(t)")!]
    }
    var markIndex = 0
    let marks = doc.marks.sorted { $0.t < $1.t }
    func flushMarks(before t: Double) {
        while markIndex < marks.count && marks[markIndex].t < t {
            let m = marks[markIndex]
            markIndex += 1
            let look = markLook(m.label)
            let mark = TranscriptTurn(speaker: "Mark", start: m.t, end: m.t, text: m.label, words: [], math: "", mathSpans: [])
            let start = out.length
            let header = turnAttributes(mark, kind: "header")
            add(clockStamp(m.t), stampText(m.t, spoken).merging(header) { _, new in new })
            add("\t", body.merging(header) { _, new in new })
            let icon = NSTextAttachment()
            icon.image = NSImage(systemSymbolName: look.symbol, accessibilityDescription: "Mark")?
                .withSymbolConfiguration(.init(pointSize: size - 2, weight: .semibold).applying(.init(paletteColors: symbolPalette(look.symbol, look.color))))
            let glyph = NSMutableAttributedString(attachment: icon)
            glyph.append(NSAttributedString(string: "  "))
            glyph.addAttributes(body.merging(header) { _, new in new }, range: NSRange(location: 0, length: glyph.length))
            out.append(glyph)
            var label = body.merging(turnAttributes(mark, kind: "mark")) { _, new in new }
            label[.font] = NSFont.systemFont(ofSize: size - 1, weight: .semibold)
            label[.foregroundColor] = look.color
            label[transcriptRawKey] = m.label
            add(markTitle(m.label), label)
            out.addAttribute(transcriptBlockKey, value: TranscriptBlock(look.color.withAlphaComponent(0.10)),
                             range: NSRange(location: start, length: out.length - start))
            add("\n", body.merging(turnAttributes(mark, kind: "header")) { _, new in new })
            anchors.append(.init(kind: .mark, title: markTitle(m.label), time: m.t, location: start))
        }
    }
    if !doc.unplacedNames.isEmpty {
        let names = doc.unplacedNames.map { "“\($0)”" }.formatted(.list(type: .and))
        let notice: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size - 3), .foregroundColor: NSColor.secondaryLabelColor,
                                                     .paragraphStyle: paragraph(first: gutter, after: (size * 1.2).rounded()), transcriptNoticeKey: true]
        add("Lectern could not tell for sure who \(names) \(doc.unplacedNames.count == 1 ? "is" : "are") in the accurate version. Click a speaker’s name to set it again.  ", notice)
        add("Dismiss", notice.merging([.link: URL(string: "lectern://forget-names")!, .foregroundColor: NSColor.controlAccentColor]) { _, new in new })
        add("\n", notice)
    }
    if !doc.unplacedTexts.isEmpty {
        let notice: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size - 3), .foregroundColor: NSColor.secondaryLabelColor,
                                                     .paragraphStyle: paragraph(first: gutter, after: (size * 1.2).rounded()), transcriptNoticeKey: true]
        let link = NSColor.controlAccentColor
        add("The accurate version says something else where you corrected the draft, so Lectern left it alone. Your " + (doc.unplacedTexts.count == 1 ? "correction: " : "corrections: "), notice)
        for (i, left) in doc.unplacedTexts.enumerated() {
            if i > 0 { add("; ", notice) }
            add(clockStamp(left.time), notice.merging([.link: URL(string: "lectern://t/\(left.time)")!, .foregroundColor: link]) { _, new in new })
            add(" " + left.change, notice)
        }
        add(".  ", notice)
        add("Dismiss", notice.merging([.link: URL(string: "lectern://forget-texts")!, .foregroundColor: link]) { _, new in new })
        add("\n", notice)
    }
    var speaking = ""
    for (i, turn) in doc.turns.enumerated() {
        if let chapter = doc.chapters.first(where: { $0.turn == i }) {
            anchors.append(.init(kind: .chapter, title: chapterTitle(chapter.heading, turn), time: turn.start, location: out.length))
            add(chapter.heading + "\n", [.font: NSFont.systemFont(ofSize: size + 3, weight: .bold),
                                         .foregroundColor: NSColor.labelColor, .paragraphStyle: chapterLine])
            speaking = ""
        }
        for slide in doc.slides where slide.turn == i {
            add(slide.marker + "\n", [.font: NSFont.systemFont(ofSize: size - 3), .foregroundColor: NSColor.secondaryLabelColor,
                                      .paragraphStyle: paragraph(first: gutter, after: (size * 0.7).rounded())])
        }
        flushMarks(before: turn.start)
        let start = out.length
        let header = turnAttributes(turn, kind: "header")
        // The name is written once, until someone else speaks. Clicked, it can be changed.
        if turn.speaker != speaking {
            speaking = turn.speaker
            let name = out.length
            add(turn.speaker + "\n", [.font: NSFont.systemFont(ofSize: size - 3, weight: .semibold),
                                      .foregroundColor: speakerColor(turn.own), .paragraphStyle: speakerLine]
                .merging(header) { _, new in new })
            out.addAttributes([.link: URL(string: "lectern://speaker/\(i)")!, .toolTip: "Change this name"],
                              range: NSRange(location: name, length: out.length - name - 1))
        }
        add(clockStamp(turn.start), stampText(turn.start, spoken).merging(header) { _, new in new })
        add("\t", body.merging(header) { _, new in new })
        timedTurns.append(addTurnSpeech(out, turn, body: body, timed: doc.audio != nil))
        if isStudent(turn.own) {
            out.addAttribute(transcriptBlockKey, value: TranscriptBlock(studentColor.withAlphaComponent(0.09)),
                             range: NSRange(location: start, length: out.length - start))
            if turn.language == englishCode ? asksSomething(turn.text) : turn.text.contains(where: { "?？؟".contains($0) }) { anchors.append(.init(kind: .question, title: turn.text, time: turn.start, location: start)) }
        }
        add("\n", body.merging(turnAttributes(turn, kind: "speech")) { _, new in new })
    }
    flushMarks(before: .greatestFiniteMagnitude)
    return done()
}

/// The notes line by line. A formula that runs over several lines is put on one.
private func noteLines(_ markdown: String) -> [String] {
    var lines: [String] = [], open = false   // a $ that has no partner yet
    for raw in markdown.components(separatedBy: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        let odd = line.filter { $0 == "$" }.count % 2 == 1
        if open, !line.isEmpty, line.range(of: #"^([-*]|#+) "#, options: .regularExpression) == nil {
            lines[lines.count - 1] += " " + line
            if odd { open = false }
        } else {
            lines.append(line)
            open = odd
        }
    }
    return lines
}

/// Study notes, written by the pipeline as Markdown: headings, bullets, **bold**, `code`, $maths$, and [12:34] as a time to play from.
/// The file starts with the lecture's name and its own file name. The page has both above the text already, so they are left out.
func appendNotes(_ out: NSMutableAttributedString, _ markdown: String, size: CGFloat) {
    let bodyFont = NSFont.systemFont(ofSize: size)
    func style(indent: CGFloat, before: CGFloat = 0, after: CGFloat) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = (size * 0.3).rounded()
        p.headIndent = indent
        p.tabStops = [NSTextTab(textAlignment: .left, location: max(indent, 1))]
        p.paragraphSpacingBefore = before
        p.paragraphSpacing = after
        return p
    }
    func inline(_ text: String, _ attrs: [NSAttributedString.Key: Any]) {
        var rest = text[...]
        var bold = false
        func plain(_ part: Substring) {
            guard !part.isEmpty else { return }
            var a = attrs
            if bold { a[.font] = NSFont.systemFont(ofSize: size, weight: .semibold) }
            var math = a
            math[.font] = NSFontManager.shared.convert(a[.font] as? NSFont ?? bodyFont, toHaveTrait: .italicFontMask)
            var left = part
            while let stamp = left.range(of: #"\[\d{1,2}:\d{2}(:\d{2})?\]"#, options: .regularExpression) {
                appendRenderedMath(out, String(left[..<stamp.lowerBound]), body: a, math: math)
                let time = left[stamp].dropFirst().dropLast()
                let seconds = time.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
                var link = a
                link[.font] = NSFont.monospacedDigitSystemFont(ofSize: size - 2, weight: .regular)
                link[.foregroundColor] = NSColor.secondaryLabelColor
                link[.link] = URL(string: "lectern://t/\(seconds)")!
                out.append(NSAttributedString(string: String(time), attributes: link))
                left = left[stamp.upperBound...]
            }
            appendRenderedMath(out, String(left), body: a, math: math)
        }
        while let mark = rest.range(of: #"\*\*|`[^`]+`"#, options: .regularExpression) {
            plain(rest[..<mark.lowerBound])
            if rest[mark] == "**" { bold.toggle() } else {
                var code = attrs
                code[.font] = NSFont.monospacedSystemFont(ofSize: size - 1.5, weight: .regular)
                out.append(NSAttributedString(string: String(rest[mark].dropFirst().dropLast()), attributes: code))
            }
            rest = rest[mark.upperBound...]
        }
        plain(rest)
    }
    let start = out.length
    for line in noteLines(markdown) {
        if line.isEmpty || (out.length == start && line.hasPrefix("# Notes")) { continue }
        if line.hasPrefix("Written by Claude from `"), let name = line.range(of: "`[^`]+`", options: .regularExpression) {
            inline(line.replacingCharacters(in: name, with: "the transcript"),
                   [.font: NSFont.systemFont(ofSize: size - 2), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style(indent: 0, after: size * 0.6)])
            out.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
            continue
        }
        let level = line.prefix { $0 == "#" }.count
        if level > 0, line.dropFirst(level).first == " " {
            let font = NSFont.systemFont(ofSize: size + (level == 1 ? 5 : 3), weight: .bold)
            inline(String(line.dropFirst(level + 1)), [.font: font, .foregroundColor: NSColor.labelColor,
                                                       .paragraphStyle: style(indent: 0, before: out.length == 0 ? 0 : size, after: size * 0.5)])
        } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
            let attrs: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: NSColor.labelColor,
                                                        .paragraphStyle: style(indent: 16, after: size * 0.4)]
            var dot = attrs
            dot[.foregroundColor] = NSColor.tertiaryLabelColor
            out.append(NSAttributedString(string: "•\t", attributes: dot))
            inline(String(line.dropFirst(2)), attrs)
        } else {
            inline(line, [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style(indent: 0, after: size * 0.6)])
        }
        out.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
    }
}

/// Draft or Final, in a small tinted capsule: whether the transcript can still be replaced by the accurate pass.
final class TranscriptBadge: NSView {
    private let text = NSTextField(labelWithString: "")
    private var tint = NSColor.systemOrange
    private static let finalText = textShade(light: 0x14692C, dark: 0x4CD964)
    private static let draftText = textShade(light: 0x8A4500, dark: 0xFFAC40)
    private(set) var isFinal = false

    init(final: Bool = false) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        text.font = .systemFont(ofSize: 10, weight: .semibold)
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        set(final: final)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var title: String { text.stringValue }

    func set(final: Bool) {
        isFinal = final
        text.stringValue = final ? "Final" : "Draft"
        tint = final ? .systemGreen : .systemOrange
        text.textColor = final ? Self.finalText : Self.draftText
        toolTip = final ? (onlyTranscript() ? "Final: this Mac makes one transcript of a lecture, at night." : "Final: the accurate pass wrote this transcript, so it won't change.")
                        : "Draft: the fast pass's text. The accurate pass replaces it when it runs."
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(final ? "Final transcript" : "Draft transcript")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.height / 2
        tint.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()
    }
}

/// The selected recording, with a rounded highlight that still draws off screen.
final class RecordingRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.18 : 0.10).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 3), xRadius: 8, yRadius: 8).fill()
    }
}

/// Transcript text that highlights the word under the pointer and starts playback from that word.
final class TranscriptTextView: NSTextView {
    var seekEnabled = false
    var onSeek: ((Double) -> Void)?
    /// The space bar, as in every player.
    var onSpace: (() -> Void)?
    /// A key or a match of Find moved the page.
    var onScroll: () -> Void = {}
    /// What the search found, and the word being said. Drawn under the text like the tints.
    var foundRanges: [NSRange] = [] { didSet { needsDisplay = true } }
    var nowRange: NSRange? { didSet { if nowRange != oldValue { needsDisplay = true } } }
    /// Correct the paragraph at this place, whether that can be done, and what its right-click menu gets for it.
    var onCorrect: (Int) -> Void = { _ in }
    var canCorrect: (Int) -> Bool = { _ in false }
    var correctionMenu: (Int) -> [NSMenuItem] = { _ in [] }
    /// The words under the editor. The pointer does not find them.
    var covered: NSRange?
    private var hoverRange: NSRange?
    /// Beside the paragraph under the pointer.
    private lazy var pencil: NSButton = {
        let b = quietButton("pencil", tip: "Correct this paragraph", size: 12)
        b.target = self
        b.action = #selector(pencilClicked)
        b.isHidden = true
        addSubview(b)
        return b
    }()
    private var pencilAt: NSRange?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(next)
        tracking = next
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           let onSpace { onSpace(); return }
        if let key = event.specialKey, [.upArrow, .downArrow, .pageUp, .pageDown, .home, .end].contains(key) { onScroll() }
        super.keyDown(with: event)
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        onScroll()
        super.scrollRangeToVisible(range)
    }

    /// Where a stretch of text sits in this view, as one box.
    func box(_ range: NSRange) -> NSRect {
        guard let layoutManager, let textContainer, range.location != NSNotFound,
              NSMaxRange(range) <= (textStorage?.length ?? 0) else { return .zero }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return }
        let origin = textContainerOrigin
        let all = NSRange(location: 0, length: textStorage.length)
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        let visible = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        textStorage.enumerateAttribute(transcriptBlockKey, in: visible) { value, range, _ in
            guard let block = value as? TranscriptBlock else { return }
            var whole = range
            _ = textStorage.attribute(transcriptBlockKey, at: range.location, longestEffectiveRange: &whole, in: all)
            var r = box(whole)
            r.origin.x = origin.x - 10
            r.size.width = textContainer.size.width + 20
            block.color.setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 0, dy: -4), xRadius: 8, yRadius: 8).fill()
        }
        func mark(_ range: NSRange, _ color: NSColor) {
            guard NSIntersectionRange(range, visible).length > 0 else { return }
            color.setFill()
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                                  in: textContainer) { r, _ in
                let line = r.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2, dy: 0)
                NSBezierPath(roundedRect: line, xRadius: 4, yRadius: 4).fill()
            }
        }
        for range in foundRanges { mark(range, NSColor.systemYellow.withAlphaComponent(0.42)) }
        if let nowRange { mark(nowRange, NSColor.controlAccentColor.withAlphaComponent(0.26)) }
    }

    override func cursorUpdate(with event: NSEvent) {
        if hoverRange != nil { NSCursor.pointingHand.set() }
        else { super.cursorUpdate(with: event) }
    }

    func hidePencil() { pencil.isHidden = true; pencilAt = nil }

    @objc private func pencilClicked() {
        guard let at = pencilAt else { return }
        // Its first word is as good as any: the whole paragraph is what the pencil is about.
        var word = at.location
        while word < NSMaxRange(at) - 1, textStorage?.attribute(transcriptKindKey, at: word, effectiveRange: nil) as? String != "speech" { word += 1 }
        onCorrect(word)
    }

    /// The pencil stands at the left of the paragraph the pointer is on, before its time.
    private func movePencil(to point: NSPoint) {
        if !pencil.isHidden, pencil.frame.insetBy(dx: -6, dy: -4).contains(point) { return }
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return hidePencil() }
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y), in: textContainer)
        let at = layoutManager.characterIndexForGlyph(at: min(glyph, layoutManager.numberOfGlyphs - 1))
        guard at < textStorage.length else { return hidePencil() }
        if let pencilAt, NSLocationInRange(at, pencilAt) { return }
        let paragraph = (textStorage.string as NSString).paragraphRange(for: NSRange(location: at, length: 1))
        let last = max(paragraph.location, NSMaxRange(paragraph) - 1)
        guard textStorage.attribute(transcriptKindKey, at: last, effectiveRange: nil) as? String == "speech", canCorrect(last),
              covered.map({ NSIntersectionRange($0, paragraph).length == 0 }) ?? true else { return hidePencil() }
        let line = layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: paragraph.location), effectiveRange: nil)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        pencil.frame = NSRect(x: max(0, textContainerOrigin.x - 25), y: (line.midY - 11).rounded(), width: 22, height: 22)
        pencil.isHidden = false
        pencilAt = paragraph
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        let items = characterIndex(at: convert(event.locationInWindow, from: nil)).map(correctionMenu) ?? []
        guard !items.isEmpty else { return menu }
        let ours = menu?.copy() as? NSMenu ?? NSMenu()
        for item in ([.separator()] + items.reversed()) { ours.insertItem(item, at: 0) }
        return ours
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
        movePencil(to: convert(event.locationInWindow, from: nil))
        if hoverRange != nil { NSCursor.pointingHand.set() }
        else { super.mouseMoved(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
        hidePencil()
        super.mouseExited(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        // Read before the click is handled: a time in the notes puts another text on the page.
        let t = seekEnabled ? time(at: convert(event.locationInWindow, from: nil)) : nil
        super.mouseDown(with: event)
        guard let t, selectedRange().length == 0 else { return }
        onSeek?(t)
    }

    override func copy(_ sender: Any?) {
        if writeCopiedTranscript(to: .general) { return }
        super.copy(sender)
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        if types.contains(.string), writeCopiedTranscript(to: pboard) { return true }
        return super.writeSelection(to: pboard, types: types)
    }

    private func writeCopiedTranscript(to pboard: NSPasteboard) -> Bool {
        guard let textStorage, let text = copiedTranscript(textStorage, range: selectedRange()) else { return false }
        pboard.clearContents()
        return pboard.setString(text, forType: .string)
    }

    func clearHover() {
        if let hoverRange, hoverRange.location + hoverRange.length <= (textStorage?.length ?? 0) {
            layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: hoverRange)
        }
        hoverRange = nil
    }

    private func updateHover(at point: NSPoint) {
        let next = seekEnabled ? wordRange(at: point) : nil
        if next?.location == hoverRange?.location && next?.length == hoverRange?.length { return }
        clearHover()
        guard let next else { return }
        layoutManager?.addTemporaryAttribute(.backgroundColor,
                                             value: NSColor.controlAccentColor.withAlphaComponent(0.18),
                                             forCharacterRange: next)
        hoverRange = next
    }

    private func time(at point: NSPoint) -> Double? {
        guard let range = wordRange(at: point) else { return nil }
        return (textStorage?.attribute(transcriptTimeKey, at: range.location, effectiveRange: nil) as? WordTimes)?.time(at: range.location)
    }

    private func wordRange(at point: NSPoint) -> NSRange? {
        guard let index = characterIndex(at: point), let textStorage, index < textStorage.length,
              covered.map({ !NSLocationInRange(index, $0) }) ?? true else { return nil }
        return (textStorage.attribute(transcriptTimeKey, at: index, effectiveRange: nil) as? WordTimes)?.stretch(at: index)
    }

    private func characterIndex(at point: NSPoint) -> Int? {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return nil }
        let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyph = layoutManager.glyphIndex(for: local, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard rect.insetBy(dx: -1, dy: -2).contains(local) else { return nil }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        return index < textStorage.length ? index : nil
    }
}

/// `--selftest-lecture-search <query> <out>`: titles of lectures whose title, class, or spoken text match.
func selftestLectureSearch(_ query: String, _ out: URL) {
    let titles = allRecordings().filter { lectureMatchesSearch($0, query: query) }.map(\.title)
    try? titles.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
}

/// `--selftest-transcript <json> <out>`: each word and the time a click on it would start from, and the same for what is timed on the page.
func selftestTranscript(_ json: URL, _ out: URL) {
    let lecture = PipelineStatus.Lecture(when: "", title: json.deletingPathExtension().lastPathComponent, detail: "",
                                         rating: nil, transcript: json.deletingPathExtension().appendingPathExtension("md"),
                                         notes: nil, json: json, cls: "", audio: nil, spoken: "")
    let doc = loadTranscript(lecture)
    var lines: [String] = []
    for turn in doc.turns {
        for w in timedWords(turn) {
            lines.append(String(format: "%.2f\t%@", w.start, w.text))
        }
    }
    let attr = transcriptAttributed(doc, showingNotes: false)
    var timed: [String] = []
    var turns = Set<ObjectIdentifier>()   // one is over several runs when its turn has formulas
    attr.enumerateAttribute(transcriptTimeKey, in: NSRange(location: 0, length: attr.length)) { value, _, _ in
        guard let times = value as? WordTimes, turns.insert(ObjectIdentifier(times)).inserted else { return }
        timed += times.words.map { String(format: "%.2f ", $0.start) + (attr.string as NSString).substring(with: $0.range) }
    }
    lines.append("timed-runs \(timed.count)")
    lines.append("timed\t\(timed.joined(separator: " | "))")
    lines.append("preview\t\(attr.string.replacingOccurrences(of: "\n", with: " | "))")
    let ns = attr.string as NSString
    func copyOf(_ needle: String) -> String {
        let range = ns.range(of: needle)
        guard range.location != NSNotFound else { return "missing \(needle)" }
        return copiedTranscript(attr, range: range) ?? "plain \(needle)"
    }
    lines.append("copy-partial\t\(copyOf("limit of a function"))")
    lines.append("copy-later\t\(copyOf("value"))")
    lines.append("copy-mark\t\(copyOf("This matters"))")
    lines.append("copy-all\t\((copiedTranscript(attr, range: NSRange(location: 0, length: attr.length)) ?? "plain all").replacingOccurrences(of: "\n", with: " | "))")
    let whole = ns.range(of: "Instructor")
    if whole.location != NSNotFound {
        let end = ns.range(of: "approaches.")
        if end.location != NSNotFound {
            let span = NSRange(location: whole.location, length: NSMaxRange(end) - whole.location)
            lines.append("copy-turn\t\(copiedTranscript(attr, range: span) ?? "plain turn")")
        }
    }
    if let first = doc.turns.first {
        lines.append("copy-first\t\(copyOf(first.text))")
    }
    // What the page marks at each word's time: "playing <time> <the words marked>".
    let page = renderTranscript(doc, showingNotes: false)
    for word in page.words {
        guard let now = page.word(at: word.start + 0.001) else { continue }
        lines.append(String(format: "playing\t%.2f\t%@", word.start, (page.text.string as NSString).substring(with: now)))
    }
    lines.append("contents\t" + renderTranscript(doc, showingNotes: false).anchors.map { "\($0.kind) \(clockStamp($0.time)) \($0.title)" }.joined(separator: " | "))
    lines.append("searched\t" + (cachedLectureSpokenText(lecture).split(separator: spokenTextBreak).first ?? ""))
    try? (lines.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
}

/// `--selftest-math <out>`: spoken phrases as LaTeX and as the notation Lectures shows.
func selftestMath(_ out: URL) {
    let phrases = [
        "x squared",
        "d by dx of 3x squared",
        "c times f of x",
        "the derivative of f of x",
        "square root of x",
        "sine of x",
        "y equals 2f of x",
        "a plus b all squared",
        "The limit of a function is the value it approaches.",
    ]
    var lines: [String] = []
    for p in phrases {
        let converted = convertSpokenMath(p)
        let latex = converted.spans.isEmpty ? p : converted.text
        let shown = renderMathInText(latex)
        lines.append("spoken\t\(p)")
        lines.append("latex\t\(latex)")
        lines.append("shown\t\(shown)")
        if shown.contains("$") { lines.append("dollars\t\(p)") }
    }
    // Notes are written in the LaTeX Claude chooses, so they have more commands than spoken maths does.
    for latex in [#"g\le f \le h"#, #"\lim_{x\to0}\frac{\sin x}{x}=1"#, #"\int_0^1 x^2\,dx=\tfrac13"#, #"\vec F = m\vec{a}"#, #"\frac{d}{dx}x^n=nx^{n-1}"#,
                  #"C_y=2A_y-3B_y"#, #"\begin{pmatrix}1&2\\3&4\end{pmatrix}"#, #"x\in\mathbb{R},\ x\not\in A"#, #"30\sqrt{2}\approx42.4\text{ kN}"#, #"e^{x\ln b}"#,
                  #"\frac{1}{2\pi}\sqrt{k/m}"#, #"90^\circ"#, #"-3+x"#, #"|\sin\theta|\le1"#] {
        lines.append("command\t\(renderLatex(latex))")
    }
    let notes = NSMutableAttributedString()
    appendNotes(notes, "# Notes: Calculus, 2026-12-20\n\nWritten by Claude from `2026-12-20 Calculus.md` (speech recognition).\n\n## Key terms\n\n- **Speed**: $v_y$ in `m/s` · [01:05] “fast”", size: 15)
    lines.append("notes\t\(notes.string.replacingOccurrences(of: "\n", with: " / ").replacingOccurrences(of: "\t", with: " "))")
    let low = (notes.string as NSString).range(of: "v_y"), at = { (i: Int, key: NSAttributedString.Key) in notes.attribute(key, at: low.location + i, effectiveRange: nil) }
    lines.append("script\t\((at(1, .font) as? NSFont)?.pointSize ?? 0 < 0.1 && (at(2, .baselineOffset) as? CGFloat ?? 0) < 0 ? "small and low" : "plain")")
    try? (lines.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
}

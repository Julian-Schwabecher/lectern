// The Lectures page: every recording on the left, the transcript on the right, so a lecture
// can be read in the window. Times in the transcript jump the player when the audio file is still there.
// Hover a word and click it to start playback from that word. Copying a selection keeps the
// speaker and timestamp. Show file lists the lecture's files on this Mac and reveals the one you pick in Finder.
// Copy puts the transcript's Markdown on the clipboard, Share hands the file to the share menu, and a row dragged out of the list is the .md file.
// Each recording carries a Draft or Final badge: Final once the accurate pass wrote it.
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
}

let transcriptTimeKey = NSAttributedString.Key("lecternTime")
let transcriptSpeakerKey = NSAttributedString.Key("lecternSpeaker")
let transcriptTurnKey = NSAttributedString.Key("lecternTurn")
let transcriptKindKey = NSAttributedString.Key("lecternKind")

func jsonSeconds(_ any: Any?) -> Double? {
    if let d = any as? Double { return d }
    if let n = any as? NSNumber { return n.doubleValue }
    if let i = any as? Int { return Double(i) }
    return nil
}

func loadWords(_ raw: Any?) -> [TranscriptWord] {
    guard let arr = raw as? [[String: Any]] else { return [] }
    return arr.compactMap { w in
        let text = (w["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let start = jsonSeconds(w["start"]) else { return nil }
        return TranscriptWord(text: text, start: start, end: jsonSeconds(w["end"]) ?? start)
    }
}

/// Word starts for a turn: JSON times when they line up with the text, otherwise spread across the turn.
func timedWords(_ turn: TranscriptTurn) -> [(text: String, start: Double)] {
    let tokens = turn.text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !tokens.isEmpty else { return [] }
    var body = tokens
    var prefix: [(text: String, start: Double)] = []
    if body.first == "[unclear]" {
        prefix.append(("[unclear]", turn.start))
        body.removeFirst()
    }
    if !body.isEmpty, turn.words.count == body.count {
        return prefix + zip(body, turn.words).map { (text: $0.0, start: $0.1.start) }
    }
    let end = max(turn.end, turn.start + 0.01)
    let step = (end - turn.start) / Double(tokens.count)
    return tokens.enumerated().map { i, t in (t, turn.start + Double(i) * step) }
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

private let lectureFieldsLock = NSLock()
private var lectureFieldsCache: [String: (stamp: FileStamp, fields: [String: Any])] = [:]

/// A transcript JSON without its turns, kept until the file changes. A new lecture then costs the
/// Lectures list one file to read, not every one there is.
func lectureFields(_ file: URL) -> [String: Any] {
    let stamp = FileStamp(file)
    lectureFieldsLock.lock()
    let hit = lectureFieldsCache[file.path]
    lectureFieldsLock.unlock()
    if let hit, hit.stamp == stamp { return hit.fields }
    // A file that cannot be read, still downloading from iCloud say, is tried again next time.
    guard let stamp, var fields = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any] else { return [:] }
    fields["turns"] = nil
    fields["all_turns"] = nil
    lectureFieldsLock.lock()
    lectureFieldsCache[file.path] = (stamp, fields)
    lectureFieldsLock.unlock()
    return fields
}

func lectureDetail(_ d: [String: Any]) -> (detail: String, rating: String?) {
    let rating = (d["quality"] as? [String: Any])?["rating"] as? String
    if d["alternate_of"] != nil { return ("Second recording", rating) }
    if let rating { return ("Audio \(rating)", rating) }
    if (d["engine"] as? String) == "import" { return ("Imported text", nil) }
    return (transcriptIsFinal(d) ? "Accurate" : "Fast draft", nil)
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
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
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
    let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: lecture.json))) as? [String: Any] ?? [:]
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

func lecture(fromJSON file: URL, cls: String) -> PipelineStatus.Lecture {
    let fm = FileManager.default
    let stem = file.deletingPathExtension().lastPathComponent
    let head = recordingHeading(stem, cls: cls)
    let folder = file.deletingLastPathComponent()
    let d = lectureFields(file)
    let info = lectureDetail(d)
    let notes = folder.appendingPathComponent("\(stem).notes.md")
    let markdown = folder.appendingPathComponent("\(stem).md")
    return .init(when: head.when, title: head.title, detail: info.detail, rating: info.rating,
                 transcript: markdown,
                 notes: fm.fileExists(atPath: notes.path) ? notes : nil,
                 json: file, cls: cls, audio: audioURL(from: d),
                 spoken: "", isFinal: transcriptIsFinal(d))
}

/// Spoken search text is built only when Lectures search needs it, then kept until the JSON changes.
private let spokenCacheLock = NSLock()
private var spokenCache: [String: (mtime: Date, text: String)] = [:]

func cachedLectureSpokenText(_ lecture: PipelineStatus.Lecture) -> String {
    if !lecture.spoken.isEmpty { return lecture.spoken }
    let mtime = (try? FileManager.default.attributesOfItem(atPath: lecture.json.path)[.modificationDate] as? Date) ?? .distantPast
    spokenCacheLock.lock()
    if let hit = spokenCache[lecture.json.path], hit.mtime == mtime {
        spokenCacheLock.unlock()
        return hit.text
    }
    spokenCacheLock.unlock()
    let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: lecture.json))) as? [String: Any] ?? [:]
    let text = lectureSpokenText(d, markdown: lecture.transcript)
    spokenCacheLock.lock()
    spokenCache[lecture.json.path] = (mtime, text)
    spokenCacheLock.unlock()
    return text
}

/// The catalog at Transcripts/index.json, when the pipeline has written one.
func recordingsFromIndex() -> [PipelineStatus.Lecture]? {
    let index = transcripts.appendingPathComponent("index.json")
    guard let data = try? Data(contentsOf: index),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rows = root["lectures"] as? [[String: Any]] else { return nil }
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
        where f.hasSuffix(".json") && !f.hasSuffix(".fast.json") && f != "index.json" {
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
func allRecordings() -> [PipelineStatus.Lecture] {
    let stamp = recordingsStamp()
    recordingsCacheLock.lock()
    if let hit = recordingsCache, hit.stamp == stamp {
        recordingsCacheLock.unlock()
        return hit.lectures
    }
    recordingsCacheLock.unlock()
    let lectures = recordingsFromIndex() ?? recordingsByWalking()
    recordingsCacheLock.lock()
    recordingsCache = (stamp, lectures)
    recordingsCacheLock.unlock()
    return lectures
}

/// What was said in a lecture, for search: JSON turns when they exist, otherwise the Markdown body.
func lectureSpokenText(_ d: [String: Any], markdown: URL) -> String {
    var bits: [String] = []
    for raw in d["turns"] as? [[String: Any]] ?? [] {
        let text = (raw["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { bits.append(text) }
        let math = (raw["math"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !math.isEmpty {
            bits.append(math)
            bits.append(renderMathInText(math))
        } else if !text.isEmpty {
            let converted = convertSpokenMath(text)
            if !converted.spans.isEmpty {
                bits.append(converted.text)
                bits.append(renderMathInText(converted.text))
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
    return bits.joined(separator: " ")
}

/// Lectures search: title, date, class, quality line, and the words that were spoken.
func lectureMatchesSearch(_ lecture: PipelineStatus.Lecture, query: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if q.isEmpty { return true }
    return [lecture.title, lecture.when, lecture.cls, lecture.detail, cachedLectureSpokenText(lecture)]
        .joined(separator: " ").lowercased().contains(q)
}

func loadTranscript(_ lecture: PipelineStatus.Lecture) -> TranscriptDoc {
    let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: lecture.json))) as? [String: Any] ?? [:]
    var turns: [TranscriptTurn] = []
    for raw in d["turns"] as? [[String: Any]] ?? [] {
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
        if math.isEmpty {
            let converted = convertSpokenMath(text)
            if !converted.spans.isEmpty {
                math = converted.text
                spans = converted.spans
            }
        }
        turns.append(.init(speaker: raw["speaker"] as? String ?? "Speaker",
                           start: start, end: jsonSeconds(raw["end"]) ?? start, text: text,
                           words: loadWords(raw["words"]), math: math, mathSpans: spans))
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
                         slides: slides, chapters: chapters, body: body)
}

func speakerColor(_ name: String) -> NSColor {
    if name == "Instructor" { return .systemBlue }
    if name.hasPrefix("Student") { return .systemOrange }
    if name == "Mark" { return .systemPurple }
    return .labelColor
}

func turnAttributes(_ turn: TranscriptTurn, kind: String, time: Double? = nil) -> [NSAttributedString.Key: Any] {
    var attrs: [NSAttributedString.Key: Any] = [
        transcriptSpeakerKey: turn.speaker,
        transcriptTurnKey: NSNumber(value: turn.start),
        transcriptKindKey: kind,
    ]
    if let time { attrs[transcriptTimeKey] = NSNumber(value: time) }
    return attrs
}

/// Spoken text of a turn: each word carries its start time when the recording can be played.
/// When the turn has maths, formulas are shown as notation and keep the first spoken word's time.
func addTurnSpeech(_ out: NSMutableAttributedString, _ turn: TranscriptTurn,
                   body: [NSAttributedString.Key: Any], timed: Bool) {
    let speech = body.merging(turnAttributes(turn, kind: "speech")) { _, new in new }
    if !turn.mathSpans.isEmpty {
        let tokens = turn.text.split(whereSeparator: \.isWhitespace).map(String.init)
        let mathFont = NSFont.systemFont(ofSize: (body[.font] as? NSFont)?.pointSize ?? 14)
        var mathAttrs = speech
        mathAttrs[.font] = NSFontManager.shared.convert(mathFont, toHaveTrait: .italicFontMask)
        addTurnMathSpeech(out, turn, tokens: tokens, times: timedWords(turn), speech: speech, math: mathAttrs, timed: timed)
        return
    }
    // Added whole, with the times set on it after: adding every word by itself takes three times as long.
    let said = NSMutableAttributedString(string: turn.text, attributes: speech)
    if timed {
        var starts = timedWords(turn).makeIterator()
        var at = 0, from: Int?
        func endWord() {
            guard let first = from, let word = starts.next() else { return }
            said.addAttribute(transcriptTimeKey, value: NSNumber(value: word.start), range: NSRange(location: first, length: at - first))
            from = nil
        }
        for ch in turn.text {
            if ch.isWhitespace { endWord() } else if from == nil { from = at }
            at += ch.utf16.count
        }
        endWord()
    }
    out.append(said)
}

/// Maths turn: spoken words stay the seek targets; each formula is one notation run.
func addTurnMathSpeech(_ out: NSMutableAttributedString, _ turn: TranscriptTurn,
                       tokens: [String], times: [(text: String, start: Double)],
                       speech: [NSAttributedString.Key: Any], math: [NSAttributedString.Key: Any],
                       timed: Bool) {
    var i = 0
    var si = 0
    let spans = turn.mathSpans
    // The words between two formulas are added together.
    var said = "", starts: [(at: NSRange, time: Double)] = []
    func addWords() {
        let words = NSMutableAttributedString(string: said, attributes: speech)
        for s in starts { words.addAttribute(transcriptTimeKey, value: NSNumber(value: s.time), range: s.at) }
        out.append(words)
        said = ""
        starts = []
    }
    while i < tokens.count {
        if i > 0 { said += " " }
        if si < spans.count, spans[si].from == i, spans[si].to <= tokens.count {
            addWords()
            let sp = spans[si]
            var shown = renderLatex(sp.latex)
            let last = tokens[sp.to - 1]
            if let punct = last.last, ".,;:!?".contains(punct) { shown.append(punct) }
            var attrs = math
            if timed, i < times.count {
                attrs[transcriptTimeKey] = NSNumber(value: times[i].start)
            } else if timed {
                attrs[transcriptTimeKey] = NSNumber(value: turn.start)
            }
            out.append(NSAttributedString(string: shown, attributes: attrs))
            i = sp.to
            si += 1
            continue
        }
        if timed, i < times.count {
            starts.append((NSRange(location: said.utf16.count, length: tokens[i].utf16.count), times[i].start))
        }
        said += tokens[i]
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
        guard let who = attrs[transcriptSpeakerKey] as? String,
              let start = (attrs[transcriptTurnKey] as? NSNumber)?.doubleValue else {
            flushTurn()
            plain += text
            return
        }
        sawTagged = true
        flushPlain()
        let thisKind = attrs[transcriptKindKey] as? String ?? "speech"
        if who != speaker || start != turnStart {
            flushTurn()
            speaker = who
            turnStart = start
            kind = thisKind == "header" ? (who == "Mark" ? "mark" : "speech") : thisKind
            stamp = (attrs[transcriptTimeKey] as? NSNumber)?.doubleValue ?? start
        }
        if thisKind == "header" { return }
        if speech.isEmpty, let t = (attrs[transcriptTimeKey] as? NSNumber)?.doubleValue { stamp = t }
        if thisKind == "mark" { kind = "mark" }
        speech += text
    }
    flushTurn()
    flushPlain()
    guard sawTagged else { return nil }
    return lines.joined(separator: "\n")
}

/// The transcript as selectable text: speakers, times, slide lines, marks and chapters.
func transcriptAttributed(_ doc: TranscriptDoc, showingNotes: Bool) -> NSAttributedString {
    let out = NSMutableAttributedString()
    let para = NSMutableParagraphStyle()
    para.lineSpacing = 3
    para.paragraphSpacing = 12
    let bodyFont = NSFont.systemFont(ofSize: 14)
    let body: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
    func add(_ text: String, _ attrs: [NSAttributedString.Key: Any]) {
        out.append(NSAttributedString(string: text, attributes: attrs))
    }
    if showingNotes, let notes = doc.notes, let text = try? String(contentsOf: notes, encoding: .utf8) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        let italic = NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
        var math = body
        math[.font] = italic
        appendRenderedMath(out, trimmed, body: body, math: math)
        return out
    }
    if doc.turns.isEmpty {
        if doc.body.isEmpty {
            add("This recording has no transcript text yet.\n",
                [.font: bodyFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
        } else {
            let converted = convertSpokenMath(doc.body)
            let shown = converted.spans.isEmpty ? doc.body : converted.text
            let italic = NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
            var math = body
            math[.font] = italic
            appendRenderedMath(out, shown + "\n", body: body, math: math)
        }
        return out
    }
    var markIndex = 0
    let marks = doc.marks.sorted { $0.t < $1.t }
    func flushMarks(before t: Double) {
        while markIndex < marks.count && marks[markIndex].t < t {
            let m = marks[markIndex]
            let mark = TranscriptTurn(speaker: "Mark", start: m.t, end: m.t, text: m.label, words: [], math: "", mathSpans: [])
            add("Mark  ", [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.systemPurple, .paragraphStyle: para]
                .merging(turnAttributes(mark, kind: "header")) { _, new in new })
            add(clockStamp(m.t) + "  ", [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                                         .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para,
                                         .link: URL(string: "lectern://t/\(m.t)")!]
                .merging(turnAttributes(mark, kind: "header")) { _, new in new })
            add(m.label + "\n", [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
                .merging(turnAttributes(mark, kind: "mark")) { _, new in new })
            markIndex += 1
        }
    }
    for (i, turn) in doc.turns.enumerated() {
        if let chapter = doc.chapters.first(where: { $0.turn == i }) {
            add(chapter.heading + "\n", [.font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                                         .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
        }
        for slide in doc.slides where slide.turn == i {
            add(slide.marker + "\n", [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
        }
        flushMarks(before: turn.start)
        add(turn.speaker + "  ", [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                  .foregroundColor: speakerColor(turn.speaker), .paragraphStyle: para]
            .merging(turnAttributes(turn, kind: "header")) { _, new in new })
        add(clockStamp(turn.start) + "\n", [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                                            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para,
                                            .link: URL(string: "lectern://t/\(turn.start)")!]
            .merging(turnAttributes(turn, kind: "header")) { _, new in new })
        addTurnSpeech(out, turn, body: body, timed: doc.audio != nil)
        add("\n", body.merging(turnAttributes(turn, kind: "speech")) { _, new in new })
    }
    flushMarks(before: .greatestFiniteMagnitude)
    return out
}

/// Draft or Final, in a small tinted capsule: whether the transcript can still be replaced by the accurate pass.
final class TranscriptBadge: NSView {
    private let text = NSTextField(labelWithString: "")
    private var tint = NSColor.systemOrange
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
        text.textColor = tint
        toolTip = final ? "Final: the accurate pass wrote this transcript, so it won't change."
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

/// A Lectures list row. The title wraps once it has a width, so a long name is not cut after a few words.
final class LectureRowCell: NSTableCellView {
    weak var titleField: NSTextField?

    override func layout() {
        super.layout()
        guard let titleField, titleField.bounds.width > 1 else { return }
        if abs(titleField.preferredMaxLayoutWidth - titleField.bounds.width) > 0.5 {
            titleField.preferredMaxLayoutWidth = titleField.bounds.width
            titleField.invalidateIntrinsicContentSize()
        }
    }
}

/// Transcript text that highlights the word under the pointer and starts playback from that word.
final class TranscriptTextView: NSTextView {
    var seekEnabled = false
    var onSeek: ((Double) -> Void)?
    private var hoverRange: NSRange?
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

    override func cursorUpdate(with event: NSEvent) {
        if hoverRange != nil { NSCursor.pointingHand.set() }
        else { super.cursorUpdate(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
        if hoverRange != nil { NSCursor.pointingHand.set() }
        else { super.mouseMoved(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
        super.mouseExited(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
        guard seekEnabled, selectedRange().length == 0, let t = time(at: point) else { return }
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
        return (textStorage?.attribute(transcriptTimeKey, at: range.location, effectiveRange: nil) as? NSNumber)?.doubleValue
    }

    private func wordRange(at point: NSPoint) -> NSRange? {
        guard let index = characterIndex(at: point), let textStorage, index < textStorage.length else { return nil }
        guard textStorage.attribute(transcriptTimeKey, at: index, effectiveRange: nil) != nil else { return nil }
        var start = index, end = index
        while start > 0, textStorage.attribute(transcriptTimeKey, at: start - 1, effectiveRange: nil) != nil { start -= 1 }
        while end + 1 < textStorage.length, textStorage.attribute(transcriptTimeKey, at: end + 1, effectiveRange: nil) != nil {
            end += 1
        }
        return NSRange(location: start, length: end - start + 1)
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

/// Lectures: a list of recordings and the transcript of the one that is selected.
final class RecordingBrowser: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate,
                              NSTextViewDelegate, AVAudioPlayerDelegate {
    private var lectures: [PipelineStatus.Lecture] = []
    private var shown: [PipelineStatus.Lecture] = []
    private var selectedJSON: URL?
    private var showingNotes = false
    private var player: AVAudioPlayer?
    private var playerURL: URL?
    private var tick: Timer?
    private let search = NSSearchField()
    private let classPopup = NSPopUpButton()
    private let table = NSTableView()
    private let titleLabel = label("", size: 20, weight: .semibold)
    private let metaLabel = wrappingLabel("", size: 12, color: .secondaryLabelColor)
    private let playButton = glassButton("Play", symbol: "play.fill", target: nil, action: nil)
    private let timeLabel = label("", size: 12, color: .secondaryLabelColor)
    private let notesButton = glassButton("Notes", target: nil, action: nil)
    private let slidesButton = glassButton("Add slides…", target: nil, action: nil)
    private let fileButton = glassButton("Show file", symbol: "folder", target: nil, action: nil)
    private let copyButton = glassButton("", symbol: "doc.on.doc", target: nil, action: nil)
    private let shareButton = glassButton("", symbol: "square.and.arrow.up", target: nil, action: nil)
    private let headerBadge = TranscriptBadge()
    /// Where Copy writes: the clipboard, or a private pasteboard in the self-test.
    var pasteboard = NSPasteboard.general
    private let emptyLabel = wrappingLabel("Pick a recording to read its transcript.", size: 13, color: .secondaryLabelColor)
    private let textView = TranscriptTextView()
    private let textScroll = NSScrollView()
    private let playRow = NSStackView()
    var onOpenTranscripts: () -> Void = {}

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        search.placeholderString = "Search recordings"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        classPopup.target = self
        classPopup.action = #selector(filterChanged)
        if #available(macOS 26, *) {
            search.controlSize = .regular
            classPopup.bezelStyle = .glass
            classPopup.borderShape = .capsule
        }
        let col = NSTableColumn(identifier: .init("recording"))
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 52
        table.style = .plain
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = false
        table.focusRingType = .none
        table.selectionHighlightStyle = .regular
        table.usesAlternatingRowBackgroundColors = false
        // A row dragged to Finder, a chat or an editor is the transcript file.
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let listScroll = NSScrollView()
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.drawsBackground = false
        listScroll.borderType = .noBorder

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        playButton.target = self
        playButton.action = #selector(togglePlay)
        notesButton.target = self
        notesButton.action = #selector(toggleNotes)
        slidesButton.target = self
        slidesButton.action = #selector(slidesClicked(_:))
        slidesButton.toolTip = "PDF or PowerPoint for this recording"
        fileButton.target = self
        fileButton.action = #selector(showFile(_:))
        fileButton.toolTip = "Show this lecture's files in Finder"
        copyButton.target = self
        copyButton.action = #selector(copyShown)
        copyButton.toolTip = "Copy transcript"
        copyButton.setAccessibilityLabel("Copy transcript")
        shareButton.target = self
        shareButton.action = #selector(shareShown(_:))
        shareButton.toolTip = "Share…"
        shareButton.setAccessibilityLabel("Share")
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        playRow.orientation = .horizontal
        playRow.alignment = .centerY
        playRow.spacing = 8
        playRow.addArrangedSubview(playButton)
        playRow.addArrangedSubview(timeLabel)
        playRow.addArrangedSubview(spacer())
        playRow.addArrangedSubview(notesButton)
        playRow.addArrangedSubview(slidesButton)
        playRow.addArrangedSubview(copyButton)
        playRow.addArrangedSubview(shareButton)
        playRow.addArrangedSubview(fileButton)

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.delegate = self
        textView.onSeek = { [weak self] t in self?.seek(t) }
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isAutomaticLinkDetectionEnabled = false
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.secondaryLabelColor,
            .underlineStyle: 0,
            .cursor: NSCursor.pointingHand,
        ]
        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.drawsBackground = false
        textScroll.borderType = .noBorder
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        let left = NSView()
        let right = NSView()
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        for v in [search, classPopup, listScroll, left, right, titleLabel, metaLabel, playRow, emptyLabel, textScroll, headerBadge] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        left.addSubview(search)
        left.addSubview(classPopup)
        left.addSubview(listScroll)
        right.addSubview(titleLabel)
        right.addSubview(headerBadge)
        right.addSubview(metaLabel)
        right.addSubview(playRow)
        right.addSubview(emptyLabel)
        right.addSubview(textScroll)
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        addSubview(split)
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: topAnchor),
            split.leadingAnchor.constraint(equalTo: leadingAnchor),
            split.trailingAnchor.constraint(equalTo: trailingAnchor),
            split.bottomAnchor.constraint(equalTo: bottomAnchor),
            left.widthAnchor.constraint(greaterThanOrEqualToConstant: 250),
            left.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            search.topAnchor.constraint(equalTo: left.topAnchor, constant: 14),
            search.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -12),
            classPopup.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            classPopup.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            classPopup.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            listScroll.topAnchor.constraint(equalTo: classPopup.bottomAnchor, constant: 8),
            listScroll.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: left.bottomAnchor),
            titleLabel.topAnchor.constraint(equalTo: right.topAnchor, constant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: right.leadingAnchor, constant: 22),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerBadge.leadingAnchor, constant: -8),
            headerBadge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            headerBadge.trailingAnchor.constraint(lessThanOrEqualTo: right.trailingAnchor, constant: -22),
            headerBadge.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            metaLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            metaLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            metaLabel.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -22),
            playRow.topAnchor.constraint(equalTo: metaLabel.bottomAnchor, constant: 10),
            playRow.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            playRow.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -22),
            textScroll.topAnchor.constraint(equalTo: playRow.bottomAnchor, constant: 8),
            textScroll.leadingAnchor.constraint(equalTo: right.leadingAnchor, constant: 14),
            textScroll.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -10),
            textScroll.bottomAnchor.constraint(equalTo: right.bottomAnchor, constant: -10),
            emptyLabel.centerXAnchor.constraint(equalTo: right.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: right.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: right.widthAnchor, constant: -48),
        ])
        split.setHoldingPriority(.defaultLow + 1, forSubviewAt: 0)
        left.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        showEmpty("Transcripts show up here once a recording has been through the fast pass.")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func reload(_ next: [PipelineStatus.Lecture]) {
        let same = next.count == lectures.count && zip(next, lectures).allSatisfy { a, b in
            a.json == b.json && a.title == b.title && a.detail == b.detail && a.cls == b.cls && a.isFinal == b.isFinal
        }
        lectures = next
        if same { return }
        refillClasses()
        applyFilter(keepSelection: true)
    }

    /// Overview: open this transcript, clearing search so the row is in the list.
    func openLecture(_ json: URL) {
        search.stringValue = ""
        classPopup.selectItem(at: 0)
        selectedJSON = json
        applyFilter(keepSelection: true)
    }

    func uitestSearch(_ query: String) {
        search.stringValue = query
        applyFilter(keepSelection: false)
    }

    func uitestOpenRow(_ row: Int) {
        guard row >= 0, row < shown.count else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        open(shown[row], resetNotes: shown[row].json != selectedJSON)
    }

    func uitestSeekFirstWord() -> Double? {
        guard let storage = textView.textStorage, storage.length > 0 else { return nil }
        var found: Double?
        storage.enumerateAttribute(transcriptTimeKey, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
            if let n = value as? NSNumber {
                found = n.doubleValue
                stop.pointee = true
            }
        }
        guard let t = found else { return nil }
        textView.seekEnabled = player != nil
        seek(t)
        return t
    }

    func uitestPlayerTime() -> Double {
        player?.currentTime ?? -1
    }

    /// The strings the self-test reads: the list, then the open transcript.
    func dumpLines() -> [String] {
        var lines = ["Lectures", "Search recordings"]
        if let cls = classPopup.titleOfSelectedItem { lines.append(cls) }
        if shown.isEmpty { lines.append("None yet") }
        for x in shown {
            if !x.when.isEmpty { lines.append(x.when) }
            lines.append(x.title)
            lines.append(x.isFinal ? "Final" : "Draft")
            lines.append(x.detail)
            if x.notes != nil { lines.append("Notes") }
        }
        lines.append(titleLabel.stringValue)
        if !headerBadge.isHidden { lines.append(headerBadge.title) }
        lines.append(metaLabel.stringValue)
        if !playButton.isHidden { lines.append(playButton.title) }
        if !notesButton.isHidden { lines.append(notesButton.title) }
        if !slidesButton.isHidden { lines.append(slidesButton.title) }
        for b in [copyButton, shareButton] where !b.isHidden { lines.append(b.toolTip ?? "") }
        if !fileButton.isHidden {
            lines.append(fileButton.title)
            if let json = selectedJSON, let lecture = lectures.first(where: { $0.json == json }) {
                for file in lectureFiles(lecture) {
                    lines.append(file.title)
                    lines.append(displayPath(file.url))
                }
            }
        }
        if !emptyLabel.isHidden { lines.append(emptyLabel.stringValue) }
        if !textView.string.isEmpty { lines.append(textView.string) }
        return lines.filter { !$0.isEmpty }
    }

    // MARK: list

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    /// Dragging a row out hands over the transcript's Markdown file (the JSON when there is no .md).
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row >= 0, row < shown.count, let url = dragFile(shown[row]) else { return nil }
        return url as NSURL
    }

    private func dragFile(_ lecture: PipelineStatus.Lecture) -> URL? {
        [lecture.transcript, lecture.json].first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        RecordingRow()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let x = shown[row]
        let cell = LectureRowCell()
        let title = wrappingLabel(x.title, weight: .medium)
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let badge = TranscriptBadge(final: x.isFinal)
        let listWidth = max(table.bounds.width, table.enclosingScrollView?.contentView.bounds.width ?? 0, 250)
        let badgeWidth = max(badge.fittingSize.width, badge.intrinsicContentSize.width, 44)
        title.preferredMaxLayoutWidth = max(80, listWidth - 18 - 6 - badgeWidth)
        title.invalidateIntrinsicContentSize()
        let top = NSView()
        top.translatesAutoresizingMaskIntoConstraints = false
        title.translatesAutoresizingMaskIntoConstraints = false
        top.addSubview(title)
        top.addSubview(badge)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            title.topAnchor.constraint(equalTo: top.topAnchor),
            title.bottomAnchor.constraint(equalTo: top.bottomAnchor),
            title.trailingAnchor.constraint(equalTo: badge.leadingAnchor, constant: -6),
            badge.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            badge.topAnchor.constraint(equalTo: top.topAnchor),
            badge.bottomAnchor.constraint(lessThanOrEqualTo: top.bottomAnchor),
        ])
        let named = !x.cls.isEmpty && (x.title == x.cls || x.title.hasPrefix(x.cls + " –"))
        let bits = [x.when, x.cls.isEmpty ? "Unsorted" : (named ? "" : x.cls), x.detail].filter { !$0.isEmpty }
        let sub = label(bits.joined(separator: " · "), size: 11, color: .secondaryLabelColor)
        sub.lineBreakMode = .byTruncatingTail
        sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = vstack([top, sub], spacing: 2)
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        NSLayoutConstraint.activate([
            top.widthAnchor.constraint(equalTo: text.widthAnchor),
            sub.widthAnchor.constraint(equalTo: text.widthAnchor),
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.titleField = title
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, row < shown.count else { return }
        open(shown[row], resetNotes: shown[row].json != selectedJSON)
    }

    func controlTextDidChange(_ obj: Notification) { applyFilter(keepSelection: true) }

    @objc private func filterChanged() { applyFilter(keepSelection: true) }

    private func refillClasses() {
        let picked = classPopup.titleOfSelectedItem
        classPopup.removeAllItems()
        classPopup.addItem(withTitle: "All classes")
        let names = Array(Set(lectures.map { $0.cls.isEmpty ? "Unsorted" : $0.cls })).sorted()
        for n in names { classPopup.addItem(withTitle: n) }
        if let picked, classPopup.indexOfItem(withTitle: picked) >= 0 { classPopup.selectItem(withTitle: picked) }
    }

    private func applyFilter(keepSelection: Bool) {
        let cls = classPopup.titleOfSelectedItem ?? "All classes"
        shown = lectures.filter { x in
            if cls != "All classes" {
                let name = x.cls.isEmpty ? "Unsorted" : x.cls
                if name != cls { return false }
            }
            return lectureMatchesSearch(x, query: search.stringValue)
        }
        table.reloadData()
        if shown.isEmpty {
            selectedJSON = nil
            stopPlayback()
            showEmpty(lectures.isEmpty
                      ? "Transcripts show up here once a recording has been through the fast pass."
                      : "No recordings match that search.")
            return
        }
        let keep = keepSelection ? shown.firstIndex(where: { $0.json == selectedJSON }) : nil
        let row = keep ?? 0
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        open(shown[row], resetNotes: shown[row].json != selectedJSON)
    }

    // MARK: reader

    private var openedMtime: Date?

    private func open(_ lecture: PipelineStatus.Lecture, resetNotes: Bool) {
        if resetNotes { showingNotes = false }
        let switching = lecture.json != selectedJSON
        let mtime = (try? FileManager.default.attributesOfItem(atPath: lecture.json.path)[.modificationDate] as? Date) ?? .distantPast
        if !resetNotes, !switching, openedMtime == mtime {
            headerBadge.set(final: lecture.isFinal)
            return
        }
        selectedJSON = lecture.json
        openedMtime = mtime
        let doc = loadTranscript(lecture)
        titleLabel.stringValue = doc.title
        headerBadge.set(final: lecture.isFinal)
        headerBadge.isHidden = false
        var meta = [doc.when, lecture.cls.isEmpty ? "Unsorted" : lecture.cls, doc.detail]
        if let d = doc.duration { meta.append(clockStamp(d)) }
        let deck = attachedSlideNames(beside: lectureSlideAnchor(lecture))
        if !deck.isEmpty { meta.append("Slides: " + deck.joined(separator: ", ")) }
        metaLabel.stringValue = meta.filter { !$0.isEmpty }.joined(separator: " · ")
        notesButton.isHidden = doc.notes == nil
        slidesButton.isHidden = false
        slidesButton.title = deck.isEmpty ? "Add slides…" : "Slides…"
        notesButton.title = showingNotes ? "Transcript" : "Notes"
        copyButton.toolTip = showingNotes ? "Copy notes" : "Copy transcript"
        copyButton.setAccessibilityLabel(copyButton.toolTip)
        copyButton.isHidden = false
        shareButton.isHidden = false
        fileButton.isHidden = false
        emptyLabel.isHidden = true
        textScroll.isHidden = false
        titleLabel.isHidden = false
        metaLabel.isHidden = false
        playRow.isHidden = false
        let kept = textScroll.contentView.bounds.origin
        textView.clearHover()
        textView.textStorage?.setAttributedString(transcriptAttributed(doc, showingNotes: showingNotes))
        if switching { textView.scrollToBeginningOfDocument(nil) }
        else { textScroll.contentView.scroll(to: kept); textScroll.reflectScrolledClipView(textScroll.contentView) }
        preparePlayer(doc.audio, duration: doc.duration, keep: !switching)
        textView.seekEnabled = player != nil && !showingNotes
    }

    private func showEmpty(_ message: String) {
        titleLabel.isHidden = true
        metaLabel.isHidden = true
        playRow.isHidden = true
        textScroll.isHidden = true
        emptyLabel.isHidden = false
        emptyLabel.stringValue = message
        textView.clearHover()
        textView.seekEnabled = false
        textView.string = ""
        notesButton.isHidden = true
        slidesButton.isHidden = true
        copyButton.isHidden = true
        shareButton.isHidden = true
        headerBadge.isHidden = true
        fileButton.isHidden = true
        playButton.isHidden = true
        playerURL = nil
    }

    private func preparePlayer(_ url: URL?, duration: Double?, keep: Bool) {
        if keep, url == playerURL, player != nil { return }
        stopPlayback()
        playerURL = url
        guard let url, let p = try? AVAudioPlayer(contentsOf: url) else {
            playButton.isHidden = true
            timeLabel.stringValue = ""
            player = nil
            return
        }
        p.delegate = self
        p.prepareToPlay()
        player = p
        playButton.isHidden = false
        playButton.title = "Play"
        playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")
        let total = duration ?? p.duration
        timeLabel.stringValue = "\(clockStamp(0)) / \(clockStamp(total))"
    }

    private func stopPlayback() {
        tick?.invalidate(); tick = nil
        player?.stop()
        player = nil
    }

    @objc private func togglePlay() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            tick?.invalidate(); tick = nil
            playButton.title = "Play"
            playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")
        } else {
            player.play()
            playButton.title = "Pause"
            playButton.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: "Pause")
            tick?.invalidate()
            tick = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.updateTime() }
        }
    }

    private func updateTime() {
        guard let player else { return }
        timeLabel.stringValue = "\(clockStamp(player.currentTime)) / \(clockStamp(player.duration))"
        if !player.isPlaying && player.currentTime >= player.duration - 0.05 {
            playButton.title = "Play"
            playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")
            tick?.invalidate(); tick = nil
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playButton.title = "Play"
        playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")
        tick?.invalidate(); tick = nil
        updateTime()
    }

    private func seek(_ t: Double) {
        guard let player else { return }
        player.currentTime = min(max(0, t), player.duration)
        if !player.isPlaying { togglePlay() }
        updateTime()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let raw = (link as? URL)?.absoluteString ?? (link as? String) ?? ""
        guard raw.hasPrefix("lectern://t/"), let t = Double(raw.dropFirst("lectern://t/".count)) else { return false }
        seek(t)
        return true
    }

    @objc private func slidesClicked(_ sender: NSButton) {
        guard let lecture = selectedLecture else { return }
        let anchor = lectureSlideAnchor(lecture)
        let names = attachedSlideNames(beside: anchor)
        if names.isEmpty {
            addSlides(to: lecture)
            return
        }
        let menu = NSMenu()
        let add = NSMenuItem(title: "Add slides…", action: #selector(addSlidesFromMenu), keyEquivalent: "")
        add.target = self
        menu.addItem(add)
        let remove = NSMenuItem(title: "Remove slides", action: #selector(removeSlidesFromMenu), keyEquivalent: "")
        remove.target = self
        menu.addItem(remove)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func addSlidesFromMenu() {
        guard let lecture = selectedLecture else { return }
        addSlides(to: lecture)
    }

    @objc private func removeSlidesFromMenu() {
        guard let lecture = selectedLecture else { return }
        removeSlideDecks(beside: lectureSlideAnchor(lecture))
        finishSlideChange(lecture)
    }

    private func addSlides(to lecture: PipelineStatus.Lecture) {
        let urls = chooseSlideDecks()
        guard !urls.isEmpty else { return }
        if let error = attachSlideDecks(urls, beside: lectureSlideAnchor(lecture)) {
            let alert = NSAlert()
            alert.messageText = "Couldn't add slides"
            alert.informativeText = error
            alert.runModal()
            return
        }
        if urls.contains(where: { $0.pathExtension.lowercased() == "pdf" }) && !pdftotextInstalled() {
            let alert = NSAlert()
            alert.messageText = "Slides added"
            alert.informativeText = "PDF pages need pdftotext (brew install poppler) before Lectern can read them. PowerPoint decks work without it."
            alert.runModal()
        }
        finishSlideChange(lecture)
    }

    private func finishSlideChange(_ lecture: PipelineStatus.Lecture) {
        slidesButton.isEnabled = false
        slidesButton.title = "Updating…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = refreshLectureSlides(lecture.json)
            DispatchQueue.main.async {
                self.slidesButton.isEnabled = true
                let deck = attachedSlideNames(beside: lectureSlideAnchor(lecture))
                self.slidesButton.title = deck.isEmpty ? "Add slides…" : "Slides…"
                if !result.ok {
                    let alert = NSAlert()
                    alert.messageText = "Slides saved"
                    alert.informativeText = result.error
                    alert.runModal()
                }
                self.openedMtime = nil
                self.open(lecture, resetNotes: false)
            }
        }
    }

    @objc private func toggleNotes() {
        showingNotes.toggle()
        if let json = selectedJSON, let lecture = lectures.first(where: { $0.json == json }) {
            open(lecture, resetNotes: false)
        }
    }

    @objc private func showFile(_ sender: NSButton) {
        guard let json = selectedJSON, let lecture = lectures.first(where: { $0.json == json }) else { return }
        let files = lectureFiles(lecture)
        if files.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting([lecture.transcript])
            return
        }
        if files.count == 1 {
            NSWorkspace.shared.activateFileViewerSelecting([files[0].url])
            return
        }
        let menu = NSMenu()
        for file in files {
            let item = NSMenuItem(title: file.title, action: #selector(revealLectureFile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = file.url
            item.toolTip = displayPath(file.url)
            if #available(macOS 14.4, *) { item.subtitle = displayPath(file.url) }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private var selectedLecture: PipelineStatus.Lecture? {
        guard let json = selectedJSON else { return nil }
        return lectures.first { $0.json == json }
    }

    /// The Markdown file behind what the reader shows: the notes while they are open, else the transcript.
    private func shownFile(_ lecture: PipelineStatus.Lecture) -> URL? {
        let url = showingNotes ? lecture.notes : lecture.transcript
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// What Copy puts on the clipboard: the file's Markdown, or the text on screen when there is no file.
    private func copyText(_ lecture: PipelineStatus.Lecture) -> String {
        if let url = shownFile(lecture), let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty { return text }
        return textView.string
    }

    /// What Share hands over: the file, so the receiving app gets a .md; the text when there is no file.
    private func shareItems(_ lecture: PipelineStatus.Lecture) -> [Any] {
        if let url = shownFile(lecture) { return [url] }
        return textView.string.isEmpty ? [] : [textView.string]
    }

    @objc private func copyShown() {
        guard let lecture = selectedLecture else { return }
        let text = copyText(lecture)
        guard !text.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        copyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        }
    }

    @objc private func shareShown(_ sender: NSButton) {
        guard let lecture = selectedLecture else { return }
        let items = shareItems(lecture)
        guard !items.isEmpty else { return }
        NSSharingServicePicker(items: items).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    /// Self-test: Copy into a private pasteboard (never the user's clipboard), what each row drags out,
    /// each row's badge, and what Share would hand over.
    func selftestActions() -> [String] {
        let board = NSPasteboard(name: NSPasteboard.Name("lectern-selftest-\(getpid())"))
        pasteboard = board
        defer { board.releaseGlobally(); pasteboard = .general }
        var lines: [String] = []
        copyShown()
        lines.append("copy: " + (board.string(forType: .string) ?? "(nothing)"))
        if let lecture = selectedLecture {
            lines.append("share: " + shareItems(lecture).map { ($0 as? URL)?.path ?? "text" }.joined(separator: ", "))
            lines.append("header badge: " + headerBadge.title)
        }
        for (i, x) in shown.enumerated() {
            let dragged = (tableView(table, pasteboardWriterForRow: i) as? NSURL)?.path ?? "(nothing)"
            lines.append("row \(x.title): \(x.isFinal ? "Final" : "Draft"), drags \(dragged)")
        }
        return lines
    }

    @objc private func revealLectureFile(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// `--selftest-lecture-search <query> <out>`: titles of lectures whose title, class, or spoken text match.
func selftestLectureSearch(_ query: String, _ out: URL) {
    let titles = allRecordings().filter { lectureMatchesSearch($0, query: query) }.map(\.title)
    try? titles.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
}

/// `--selftest-transcript <json> <out>`: each word and the time a click on it would start from.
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
    var timed = 0
    attr.enumerateAttribute(transcriptTimeKey, in: NSRange(location: 0, length: attr.length)) { value, _, _ in
        if value != nil { timed += 1 }
    }
    lines.append("timed-runs \(timed)")
    lines.append("preview\t\(attr.string.replacingOccurrences(of: "\n", with: " | "))")
    let ns = attr.string as NSString
    func copyOf(_ needle: String) -> String {
        let range = ns.range(of: needle)
        guard range.location != NSNotFound else { return "missing \(needle)" }
        return copiedTranscript(attr, range: range) ?? "plain \(needle)"
    }
    lines.append("copy-partial\t\(copyOf("limit of a function"))")
    lines.append("copy-later\t\(copyOf("value"))")
    lines.append("copy-mark\t\(copyOf("this matters"))")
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
    try? (lines.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
}

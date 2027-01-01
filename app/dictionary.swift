// Per-class dictionaries. Each class keeps its jargon in Meetings/Vocab/<Class>.txt, which
// the pipeline already reads when a lecture of that class is parsed. Documents (Canvas
// files, a syllabus, course files) add terms to that list. The Dictionary page shows what
// was gathered and where each term came from when that is known.
import Cocoa

enum DictionarySource: String {
    case canvas = "Canvas documents"
    case syllabus = "syllabus"
    case hand = "hand-edited word list"

    static func parse(_ raw: String) -> DictionarySource? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s == "canvas documents" || s == "canvas" { return .canvas }
        if s == "syllabus" || s == "course files" { return .syllabus }
        if s == "hand-edited word list" || s == "hand-edited" || s == "word list" { return .hand }
        return nil
    }
}

struct DictionaryTerm: Equatable {
    var term: String
    var aliases: [String]
    var source: DictionarySource
    var line: String
}

struct ClassDictionary: Equatable {
    var name: String
    var file: URL
    var terms: [DictionaryTerm]
    var about: String
    var language: String
    var hasFile: Bool
    var documentNote: String
}

struct DocumentChunk {
    var source: DictionarySource
    var name: String
    var text: String
}

func classVocabURL(_ name: String) -> URL {
    vocabDir.appendingPathComponent("\(name).txt")
}

func canvasDocumentsDir(_ className: String) -> URL {
    meetingsDir.appendingPathComponent("Canvas").appendingPathComponent(className)
}

/// `@sources:` in the word list, the folder Set up… read for that class.
func classSourcesFolder(_ className: String) -> URL? {
    let file = classVocabURL(className)
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
    for line in listLines(text) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("@sources:") else { continue }
        let path = trimmed.dropFirst("@sources:".count).trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? nil : expandPath(String(path))
    }
    return nil
}

func dictionaryClassNames(extra: [String] = []) -> [String] {
    var names = Set<String>()
    for f in (try? FileManager.default.contentsOfDirectory(atPath: vocabDir.path)) ?? []
    where f.hasSuffix(".txt") && !f.hasPrefix("_") {
        let text = (try? String(contentsOf: vocabDir.appendingPathComponent(f), encoding: .utf8)) ?? ""
        if vocabIsNoClass(text) { continue }
        names.insert(String(f.dropLast(4)))
    }
    if let courses = loadCanvasAccount()?.courses {
        for course in courses where !course.className.isEmpty { names.insert(course.className) }
    }
    for name in extra where !name.isEmpty { names.insert(name) }
    return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
}

func parseVocabTerms(_ text: String) -> [(term: String, aliases: [String], line: String, marked: DictionarySource?)] {
    var out: [(term: String, aliases: [String], line: String, marked: DictionarySource?)] = []
    var marked: DictionarySource?
    for raw in listLines(text) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { continue }
        if line.hasPrefix("#") {
            let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
            if body.lowercased().hasPrefix("from:") {
                marked = DictionarySource.parse(String(body.dropFirst(5)))
            }
            continue
        }
        if line.hasPrefix("@") { continue }
        let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let term = parts.first ?? ""
        if term.isEmpty { continue }
        let aliases = parts.count > 1
            ? parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            : []
        out.append((term, aliases, line, marked))
    }
    return out
}

func vocabAbout(_ text: String) -> String {
    for line in listLines(text) {
        let s = line.trimmingCharacters(in: .whitespaces)
        if s.lowercased().hasPrefix("@about:") {
            return s.dropFirst(7).trimmingCharacters(in: .whitespaces)
        }
    }
    return ""
}

/// `documents` have their text in lower case, so it is lowered once and not once for every term.
func inferTermSource(_ term: String, documents: [DocumentChunk]) -> DictionarySource {
    let needle = term.lowercased()
    if needle.isEmpty { return .hand }
    for source in [DictionarySource.syllabus, .canvas] where documents.contains(where: { $0.source == source && holds($0.text, needle) }) {
        return source
    }
    return .hand
}

private let documentTextsLock = NSLock()
private var documentTexts: [String: (stamp: FileStamp, text: String)] = [:]
/// The documents asked for since the Dictionary page was last put together. What it no longer shows is let go.
private var documentsInUse: Set<String> = []

/// The text of a course document, kept until the file changes: a word added to one list is no reason to read the PDFs of every
/// class again. One without text is tried again, because iCloud may bring it later.
func documentText(_ url: URL) -> String {
    let stamp = FileStamp(url)
    documentTextsLock.lock()
    documentsInUse.insert(url.path)
    let hit = documentTexts[url.path]
    documentTextsLock.unlock()
    if let hit, hit.stamp == stamp { return hit.text }
    let text = autoreleasepool { canvasFileText(url) }
    if let stamp, !text.isEmpty {
        documentTextsLock.lock()
        documentTexts[url.path] = (stamp, text)
        documentTextsLock.unlock()
    }
    return text
}

/// The first `limit` documents that have text, in the order `next` gives them, read on all cores.
private func readDocuments(_ limit: Int, next: () -> URL?) -> [(file: URL, text: String)] {
    var out: [(file: URL, text: String)] = []
    while out.count < limit {
        var batch: [URL] = []
        while batch.count < limit - out.count, let file = next() { batch.append(file) }
        if batch.isEmpty { break }
        var texts = [String](repeating: "", count: batch.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: batch.count) { i in
            let text = documentText(batch[i])
            lock.lock()
            texts[i] = text
            lock.unlock()
        }
        out += zip(batch, texts).filter { !$0.1.isEmpty }.map { (file: $0.0, text: $0.1) }
    }
    return out
}

func localCanvasChunks(_ className: String) -> [DocumentChunk] {
    let root = canvasDocumentsDir(className)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return [] }
    var chunks: [DocumentChunk] = []
    let syllabus = root.appendingPathComponent("syllabus.html")
    if FileManager.default.fileExists(atPath: syllabus.path) {
        let html = (try? String(contentsOf: syllabus, encoding: .utf8)) ?? ""
        let text = canvasStripHTML(html)
        if !text.isEmpty { chunks.append(DocumentChunk(source: .syllabus, name: "syllabus.html", text: text)) }
    }
    guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey],
                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return chunks }
    let read = readDocuments(40) {
        while let item = en.nextObject() as? URL {
            if item.lastPathComponent == "syllabus.html" { continue }
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath: item.path, isDirectory: &dir), dir.boolValue { continue }
            let ext = item.pathExtension.lowercased()
            guard canvasDocExt(item.lastPathComponent, contentType: "") != nil || ["pdf", "txt", "md", "html", "htm", "docx", "pptx", "rtf", "csv"].contains(ext) else { continue }
            let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size <= 15_000_000 { return item }
        }
        return nil
    }
    for (file, text) in read {
        let syllabusName = file.lastPathComponent.lowercased().contains("syllabus")
        chunks.append(DocumentChunk(source: syllabusName ? .syllabus : .canvas, name: file.lastPathComponent, text: text))
    }
    return chunks
}

func sourcesFolderChunks(_ className: String) -> [DocumentChunk] {
    guard let folder = classSourcesFolder(className) else { return [] }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) else { return [] }
    if !isDir.boolValue {
        let text = documentText(folder)
        return text.isEmpty ? [] : [DocumentChunk(source: .syllabus, name: folder.lastPathComponent, text: text)]
    }
    guard let en = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey],
                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
    let exts = ["txt", "md", "text", "pdf", "html", "htm", "docx", "pptx", "rtf"]
    return readDocuments(30) {
        while let item = en.nextObject() as? URL {
            guard exts.contains(item.pathExtension.lowercased()) else { continue }
            let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size <= 15_000_000 { return item }
        }
        return nil
    }.map { DocumentChunk(source: .syllabus, name: $0.file.lastPathComponent, text: $0.text) }
}

func classDocumentChunks(_ className: String) -> [DocumentChunk] {
    localCanvasChunks(className) + sourcesFolderChunks(className)
}

/// `documents` is everything `classDocumentChunks` read for the class.
func classDocumentNote(_ className: String, documents: [DocumentChunk]) -> String {
    var bits: [String] = []
    if documents.contains(where: { $0.source == .syllabus }) { bits.append("syllabus") }
    if documents.contains(where: { $0.source == .canvas }) { bits.append("Canvas documents") }
    if bits.isEmpty {
        if canvasConnected(), loadCanvasAccount()?.courses.contains(where: { $0.className == className }) == true {
            return "Canvas is connected. Refresh reads this class's documents."
        }
        return "No documents on this Mac yet."
    }
    return "Documents on this Mac: \(bits.joined(separator: " and "))."
}

func loadClassDictionary(_ className: String, documents: [DocumentChunk]? = nil) -> ClassDictionary {
    let file = classVocabURL(className)
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    let docs = documents ?? classDocumentChunks(className)
    let parsed = parseVocabTerms(text)
    let lowered = docs.map { DocumentChunk(source: $0.source, name: $0.name, text: $0.text.lowercased()) }
    let terms = parsed.map { row -> DictionaryTerm in
        let source = row.marked ?? inferTermSource(row.term, documents: lowered)
        return DictionaryTerm(term: row.term, aliases: row.aliases, source: source, line: row.line)
    }
    return ClassDictionary(name: className, file: file, terms: terms, about: vocabAbout(text), language: vocabLanguage(text),
                           hasFile: FileManager.default.fileExists(atPath: file.path),
                           documentNote: classDocumentNote(className, documents: docs))
}

private let dictionaryCacheLock = NSLock()
private var dictionaryCache: (stamp: String, extra: [String], value: [ClassDictionary])?

func dictionaryStamp() -> String {
    var bits: [String] = [vocabDir.path]
    for f in (try? FileManager.default.contentsOfDirectory(atPath: vocabDir.path)) ?? [] where f.hasSuffix(".txt") {
        let url = vocabDir.appendingPathComponent(f)
        let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        bits.append("\(f):\(mtime)")
    }
    // The newest date anywhere below: a file added to a class's folder leaves the date of Canvas itself alone.
    let canvas = meetingsDir.appendingPathComponent("Canvas")
    func changed(_ url: URL) -> Date? { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
    if var newest = changed(canvas) {
        let below = FileManager.default.enumerator(at: canvas, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        while let url = below?.nextObject() as? URL { newest = max(newest, changed(url) ?? newest) }
        bits.append("canvas:\(newest.timeIntervalSince1970)")
    }
    return bits.joined(separator: "|")
}

func loadClassDictionaries(extra: [String] = []) -> [ClassDictionary] {
    let stamp = dictionaryStamp()
    dictionaryCacheLock.lock()
    if let hit = dictionaryCache, hit.stamp == stamp, hit.extra == extra {
        dictionaryCacheLock.unlock()
        return hit.value
    }
    dictionaryCacheLock.unlock()
    documentTextsLock.lock()
    documentsInUse = []
    documentTextsLock.unlock()
    let value = dictionaryClassNames(extra: extra).map { loadClassDictionary($0) }
    documentTextsLock.lock()
    documentTexts = documentTexts.filter { documentsInUse.contains($0.key) }
    documentTextsLock.unlock()
    dictionaryCacheLock.lock()
    dictionaryCache = (stamp, extra, value)
    dictionaryCacheLock.unlock()
    return value
}

func otherClassTermKeys(_ className: String) -> Set<String> {
    var keys = Set<String>()
    for name in dictionaryClassNames() where name != className {
        let text = (try? String(contentsOf: classVocabURL(name), encoding: .utf8)) ?? ""
        for row in parseVocabTerms(text) { keys.insert(row.term.lowercased()) }
    }
    return keys
}

func gatheredTerms(from chunks: [DocumentChunk], limit: Int = 120) -> [(term: String, source: DictionarySource)] {
    var out: [(term: String, source: DictionarySource)] = []
    var seen = Set<String>()
    let ordered = chunks.sorted { a, b in
        if a.source == b.source { return a.name < b.name }
        return a.source == .syllabus && b.source != .syllabus
    }
    for chunk in ordered {
        for term in courseTerms(in: chunk.text, limit: limit) {
            let key = term.lowercased()
            if seen.contains(key) { continue }
            seen.insert(key)
            out.append((term, chunk.source))
            if out.count >= limit { return out }
        }
    }
    return out
}

func sourceComment(_ source: DictionarySource) -> String {
    "# from: \(source.rawValue)"
}

/// Add gathered terms to Vocab/<Class>.txt. Existing terms, aliases and @ lines stay.
func mergeDictionaryTerms(_ className: String, gathered: [(term: String, source: DictionarySource)],
                          match: [String] = [], about: String = "") throws -> String {
    try FileManager.default.createDirectory(at: vocabDir, withIntermediateDirectories: true)
    let dest = classVocabURL(className)
    let others = otherClassTermKeys(className)
    let incoming = gathered.filter { !others.contains($0.term.lowercased()) }
    if FileManager.default.fileExists(atPath: dest.path) {
        var text = (try? String(contentsOf: dest, encoding: .utf8)) ?? ""
        if vocabIsNoClass(text) { return "\(className): a one-off list, left as it is." }
        var have = existingVocabTerms(text)
        if let own = bareClassNames(dest) {
            // Lectern wrote this file when the class was first recorded. The course's names join the ones in it.
            text = "@match: \(mergedNames(own, match).joined(separator: ", "))\n"
        } else if !text.contains("@match:"), !match.isEmpty {
            text = "@match: \(match.joined(separator: ", "))\n" + text
        }
        if !text.contains("@about:"), !about.isEmpty {
            text += (text.hasSuffix("\n") ? "" : "\n") + "@about: \(about)\n"
        }
        var added = 0
        var lastSource: DictionarySource?
        if !text.hasSuffix("\n") { text += "\n" }
        for item in incoming where !have.contains(item.term.lowercased()) {
            if lastSource != item.source {
                text += sourceComment(item.source) + "\n"
                lastSource = item.source
            }
            text += item.term + "\n"
            have.insert(item.term.lowercased())
            added += 1
        }
        try text.write(to: dest, atomically: true, encoding: .utf8)
        return added == 0 ? "\(className): already had these words." : "\(className): \(added) new words."
    }
    var body = "# \(className). Dictionary started on \(stamp(Date(), "yyyy-MM-dd")).\n"
    body += "# Guesses. Delete ordinary words, and any term another class would also say.\n"
    if !match.isEmpty { body += "@match: \(match.joined(separator: ", "))\n" }
    if !about.isEmpty { body += "@about: \(about)\n" }
    body += "\n"
    var lastSource: DictionarySource?
    for item in incoming {
        if lastSource != item.source {
            body += sourceComment(item.source) + "\n"
            lastSource = item.source
        }
        body += item.term + "\n"
    }
    try body.write(to: dest, atomically: true, encoding: .utf8)
    return "\(className): \(incoming.count) words."
}

func canvasCourse(named className: String) -> CanvasCourse? {
    loadCanvasAccount()?.courses.first { $0.className.compare(className, options: .caseInsensitive) == .orderedSame }
}

/// Re-read this class's documents and add any new terms to its word list.
func refreshClassDictionary(_ className: String) throws -> String {
    var chunks: [DocumentChunk] = []
    if canvasConnected(), let course = canvasCourse(named: className),
       let account = loadCanvasAccount(), let origin = canvasOrigin(account.url) {
        let token = loadCanvasToken()
        if token.isEmpty { throw CanvasError.message("Connect Canvas first.") }
        chunks.append(contentsOf: canvasCourseDocuments(origin: origin, token: token, course: course))
    } else {
        chunks.append(contentsOf: localCanvasChunks(className))
    }
    chunks.append(contentsOf: sourcesFolderChunks(className))
    if chunks.isEmpty {
        if canvasConnected() {
            throw CanvasError.message("\(className): no documents to read. Make word lists on Integrations, or add a syllabus folder.")
        }
        throw CanvasError.message("\(className): no documents on this Mac. Connect Canvas, or put course files in Meetings/Canvas/\(className)/.")
    }
    let gathered = gatheredTerms(from: chunks)
    let course = canvasCourse(named: className)
    return try mergeDictionaryTerms(className, gathered: gathered,
                                    match: course.map(canvasMatchLine) ?? [],
                                    about: course?.name ?? "")
}

/// `--selftest-dictionary <folder>`: list each class dictionary, then refresh from documents.
func selftestDictionary(_ folder: URL) {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var lines: [String] = []
    for dict in loadClassDictionaries() {
        lines.append("class: \(dict.name)")
        lines.append("file: \(dict.file.path)")
        lines.append("terms: \(dict.terms.count)")
        for term in dict.terms {
            lines.append("\(term.term)\t\(term.source.rawValue)")
        }
    }
    try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("before.txt"), atomically: true, encoding: .utf8)
    var notes: [String] = []
    for name in dictionaryClassNames() {
        do { notes.append(try refreshClassDictionary(name)) }
        catch { notes.append("error: \(error.localizedDescription)") }
    }
    try? notes.joined(separator: "\n").write(to: folder.appendingPathComponent("refresh.txt"), atomically: true, encoding: .utf8)
    var after: [String] = []
    for dict in loadClassDictionaries() {
        after.append("class: \(dict.name)")
        after.append("terms: \(dict.terms.count)")
        for term in dict.terms {
            after.append("\(term.term)\t\(term.source.rawValue)")
        }
    }
    try? after.joined(separator: "\n").write(to: folder.appendingPathComponent("after.txt"), atomically: true, encoding: .utf8)
}

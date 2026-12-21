// First-run setup, and "Set up…" from the app afterwards. Choices land in the places the
// rest of Lectern already reads: setup.json (`--apply-setup`, which
// install.sh runs), the launchd agents' environment, and the model-choice file the pipeline
// reads on its next run. install.sh has no options: every choice is made here or in
// Advanced settings… (advanced.swift).
import Cocoa
import Darwin

// MARK: choices

struct SetupClass: Codable, Equatable {
    var name: String = ""
    var match: String = ""      // comma-separated nicknames, the @match: line
    var folder: String = ""     // course files to read once; not the transcript destination
}

struct Setup: Codable, Equatable {
    var completed = false
    var save = "icloud"         // icloud | local | folder
    var meetingsDir = ""
    var sources = ["mac", "files"]  // mac, files
    var fastModel = ""
    var accurateModel = ""
    var modelLevel = ""      // hardware row id, when the pair still matches it
    var schedule = "calendar"   // calendar | later | none
    var useWordBank = false
    var classes: [SetupClass] = []
    var appearance = "menubar"  // menubar | app
    var when = "soon"           // soon | plugged | overnight
    var overnight = "leave"     // leave | wake | skip
    var host = ""
    /// Claude through the Claude Code CLI: CLASSIFIER=haiku and NOTES=1. nil = never chosen here,
    /// so the agents keep whatever they have (an install from before these keys: the script's own defaults).
    var claudeSort: Bool? = nil
    var claudeNotes: Bool? = nil
    /// Advanced settings…: environment variables set on top of the defaults (see advancedKnobs).
    var advanced: [String: String] = [:]

    private enum CodingKeys: String, CodingKey {
        case completed, save, meetingsDir, sources, fastModel, accurateModel, modelLevel
        case schedule, useWordBank, classes, appearance, when, overnight, host
        case claudeSort, claudeNotes, advanced
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        completed = try c.decodeIfPresent(Bool.self, forKey: .completed) ?? false
        save = try c.decodeIfPresent(String.self, forKey: .save) ?? "icloud"
        meetingsDir = try c.decodeIfPresent(String.self, forKey: .meetingsDir) ?? ""
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? ["mac", "files"]
        fastModel = try c.decodeIfPresent(String.self, forKey: .fastModel) ?? ""
        accurateModel = try c.decodeIfPresent(String.self, forKey: .accurateModel) ?? ""
        modelLevel = try c.decodeIfPresent(String.self, forKey: .modelLevel) ?? ""
        schedule = try c.decodeIfPresent(String.self, forKey: .schedule) ?? "calendar"
        useWordBank = try c.decodeIfPresent(Bool.self, forKey: .useWordBank) ?? false
        classes = try c.decodeIfPresent([SetupClass].self, forKey: .classes) ?? []
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? "menubar"
        when = try c.decodeIfPresent(String.self, forKey: .when) ?? "soon"
        overnight = try c.decodeIfPresent(String.self, forKey: .overnight) ?? "leave"
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        claudeSort = try c.decodeIfPresent(Bool.self, forKey: .claudeSort)
        claudeNotes = try c.decodeIfPresent(Bool.self, forKey: .claudeNotes)
        advanced = try c.decodeIfPresent([String: String].self, forKey: .advanced) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(completed, forKey: .completed)
        try c.encode(save, forKey: .save)
        try c.encode(meetingsDir, forKey: .meetingsDir)
        try c.encode(sources, forKey: .sources)
        try c.encode(fastModel, forKey: .fastModel)
        try c.encode(accurateModel, forKey: .accurateModel)
        try c.encode(modelLevel, forKey: .modelLevel)
        try c.encode(schedule, forKey: .schedule)
        try c.encode(useWordBank, forKey: .useWordBank)
        try c.encode(classes, forKey: .classes)
        try c.encode(appearance, forKey: .appearance)
        try c.encode(when, forKey: .when)
        try c.encode(overnight, forKey: .overnight)
        try c.encode(host, forKey: .host)
        try c.encodeIfPresent(claudeSort, forKey: .claudeSort)
        try c.encodeIfPresent(claudeNotes, forKey: .claudeNotes)
        if !advanced.isEmpty { try c.encode(advanced, forKey: .advanced) }
    }
}

enum OnboardPage {
    static let save = 0, schedule = 1, words = 2, when = 3
    static let host = 4, overnight = 5, claude = 6, review = 7
    static let models = 8, wake = 9
    static let count = 10
    /// Set up…, and the first launch after the tour: one question per page.
    static func setupFlow(accurateOff: Bool) -> [Int] {
        accurateOff ? [save, models] : [save, models, wake]
    }
    /// More settings…: everything else, then a summary. Lectern is always the Dock app with a menu bar.
    static let moreFlow = [schedule, words, when, host, overnight, claude, review]
    static func isSetup(_ page: Int) -> Bool { page == save || page == models || page == wake }
}

struct PipelineChoices: Codable {
    var meetingsDir: String
    var onlyOnAC: String
    var transcribeWhen: String
    var host: String
    var nightStart: String
    var nightEnd: String
    var inbox: String
}

/// Recordings in progress, setup, the model choice and the accurate-pass venv. WORK_DIR overrides it for tests.
let lecternSupportDir: URL = {
    if let p = env["WORK_DIR"], !p.isEmpty { return URL(fileURLWithPath: p) }
    return home.appendingPathComponent("Library/Application Support/Lectern")
}()

/// An install from before the app was renamed keeps MeetingRecorder/. Move it once. A self-test must not:
/// it creates the new folder, and an empty new folder must not hide the old files.
func migrateLecternSupport() {
    if env["WORK_DIR"] != nil { return }
    if CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }) { return }
    let fm = FileManager.default
    let old = home.appendingPathComponent("Library/Application Support/MeetingRecorder")
    guard fm.fileExists(atPath: old.path) else { return }
    if !fm.fileExists(atPath: lecternSupportDir.path) {
        try? fm.moveItem(at: old, to: lecternSupportDir)
        return
    }
    for name in (try? fm.contentsOfDirectory(atPath: old.path)) ?? [] where !name.hasPrefix(".") {
        let dest = lecternSupportDir.appendingPathComponent(name)
        if !fm.fileExists(atPath: dest.path) {
            try? fm.moveItem(at: old.appendingPathComponent(name), to: dest)
        }
    }
}

var setupFile: URL {
    if let p = env["SETUP_FILE"], !p.isEmpty { return URL(fileURLWithPath: p) }
    return lecternSupportDir.appendingPathComponent("setup.json")
}

func loadSetup() -> Setup? {
    guard let data = try? Data(contentsOf: setupFile) else { return nil }
    return try? JSONDecoder().decode(Setup.self, from: data)
}

func writeSetup(_ s: Setup) {
    try? FileManager.default.createDirectory(at: setupFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? enc.encode(s).write(to: setupFile, options: .atomic)
}

func iCloudDriveRoot() -> URL {
    home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
}

func iCloudMeetingsDirectory() -> URL {
    iCloudDriveRoot().appendingPathComponent("Meetings")
}

/// A folder iCloud Drive syncs: anything under ~/Library/Mobile Documents, so app folders such as
/// Obsidian's count too. The containers themselves don't.
func isInICloudDrive(_ url: URL) -> Bool {
    let root = home.appendingPathComponent("Library/Mobile Documents").standardizedFileURL.path
    let p = url.standardizedFileURL.path
    guard p.hasPrefix(root + "/") else { return false }
    return p.dropFirst(root.count + 1).contains("/")
}

/// The folder a person picked for iCloud Drive. iCloud Drive itself, or an app's container, gets a
/// Meetings folder inside, so Inbox, Transcripts and the rest don't land at the top of iCloud Drive.
func iCloudSaveFolder(_ picked: URL) -> URL {
    let url = picked.standardizedFileURL
    let mobile = home.appendingPathComponent("Library/Mobile Documents").standardizedFileURL.path
    let rel = url.path.hasPrefix(mobile + "/") ? String(url.path.dropFirst(mobile.count + 1)) : ""
    let parts = rel.split(separator: "/")
    let top = parts.count == 1 || (parts.count == 2 && parts[1] == "Documents" && parts[0] != "com~apple~CloudDocs")
    return top ? url.appendingPathComponent("Meetings") : url
}

/// iCloud Drive/Lectures/Meetings, the way Finder names it.
func iCloudDisplayPath(_ url: URL) -> String {
    let root = iCloudDriveRoot().standardizedFileURL.path
    let p = url.standardizedFileURL.path
    if p == root { return "iCloud Drive" }
    if p.hasPrefix(root + "/") { return "iCloud Drive/" + p.dropFirst(root.count + 1) }
    return shortHomePath(url)
}

func localMeetingsDirectory() -> URL {
    home.appendingPathComponent("Documents/Lectern")
}

func iCloudDriveOn() -> Bool {
    FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs").path)
}

func expandPath(_ raw: String) -> URL {
    URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
}

func resolvedMeetingsDirectory(_ s: Setup) -> URL {
    switch s.save {
    case "local": return localMeetingsDirectory().standardizedFileURL
    case "folder":
        let p = s.meetingsDir.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? localMeetingsDirectory().standardizedFileURL : expandPath(p)
    default:
        let p = s.meetingsDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !p.isEmpty, isInICloudDrive(expandPath(p)) { return expandPath(p) }
        return iCloudMeetingsDirectory().standardizedFileURL
    }
}

func initialMeetingsDirectory() -> URL {
    if let e = env["MEETINGS_DIR"], !e.isEmpty { return expandPath(e) }
    if let s = loadSetup(), s.completed { return resolvedMeetingsDirectory(s) }
    return iCloudMeetingsDirectory()
}

func setMeetingsDirectory(_ url: URL) {
    let cleaned = url.standardizedFileURL
    meetingsDir = cleaned
    inbox = cleaned.appendingPathComponent("Inbox")
    transcripts = cleaned.appendingPathComponent("Transcripts")
    vocabDir = cleaned.appendingPathComponent("Vocab")
    for name in ["Inbox", "Transcripts", "Processed", "Vocab", "Failed"] {
        try? FileManager.default.createDirectory(at: cleaned.appendingPathComponent(name), withIntermediateDirectories: true)
    }
}

func shortHomePath(_ url: URL) -> String {
    let h = home.standardizedFileURL.path
    let p = url.standardizedFileURL.path
    if p == h { return "~" }
    if p.hasPrefix(h + "/") { return "~" + p.dropFirst(h.count) }
    return p
}

func validHost(_ raw: String) -> Bool {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.range(of: #"^[A-Za-z0-9._:-]+@[A-Za-z0-9._:-]+$"#, options: .regularExpression) != nil
}

/// The Claude Code CLI, where transcribe_meetings.py looks for it (CLAUDE_BIN, PATH, ~/.local/bin).
func claudeCLIPath() -> String? {
    var paths: [String] = []
    let custom = launchAgentEnv("meeting-transcriber", "CLAUDE_BIN")
    if !custom.isEmpty { paths.append(custom) }
    paths += [home.appendingPathComponent(".local/bin/claude").path, "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// What the installed agents do now. A key that is missing means the script's own default, which is on
/// (installs from before Set up… had a Claude page); no agent at all means a new install, which is off.
func agentClaudeState() -> (sort: Bool, notes: Bool) {
    let plist = launchAgentsDir.appendingPathComponent("com.\(NSUserName()).meeting-transcriber.plist")
    guard FileManager.default.fileExists(atPath: plist.path) else { return (false, false) }
    let sort = launchAgentEnv("meeting-transcriber", "CLASSIFIER")
    let notes = launchAgentEnv("meeting-transcriber", "NOTES")
    return (sort.isEmpty ? true : sort == "haiku", notes.isEmpty ? true : notes == "1")
}

func sanitizedClassName(_ raw: String) -> String? {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty || s.hasPrefix(".") || s.contains("/") || s.contains(":") || s.contains("\\") { return nil }
    return s
}

func normalizedSetup(_ raw: Setup) -> Setup {
    var s = raw
    let host = s.host.trimmingCharacters(in: .whitespacesAndNewlines)
    s.host = validHost(host) ? host : ""
    if s.accurateModel == "off" { s.host = "" }
    s.meetingsDir = resolvedMeetingsDirectory(s).path
    s.appearance = "app"   // Lectern is the Dock app; the mic stays in the menu bar
    s.sources = ["mac", "files"].filter { s.sources.contains($0) }   // "phone" (Voice Memos) is gone for now
    if s.sources.isEmpty { s.sources = ["mac"] }
    s.classes = s.classes.map { c in
        var c = c
        c.name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
        c.match = c.match.trimmingCharacters(in: .whitespacesAndNewlines)
        c.folder = c.folder.trimmingCharacters(in: .whitespacesAndNewlines)
        return c
    }
    return s
}

func pipelineChoices(_ raw: Setup) -> PipelineChoices {
    let s = normalizedSetup(raw)
    let when = (s.when == "plugged" || s.when == "overnight") ? s.when : "soon"
    let skipNight = s.overnight == "skip" && s.host.isEmpty
    let dir = s.meetingsDir
    return PipelineChoices(
        meetingsDir: dir,
        onlyOnAC: (when == "plugged" || when == "overnight") ? "1" : "0",
        transcribeWhen: when,
        host: s.host,
        nightStart: skipNight ? "0" : "1",
        nightEnd: skipNight ? "0" : "7",
        inbox: URL(fileURLWithPath: dir).appendingPathComponent("Inbox").path)
}

func modelName(_ id: String, accurate: Bool) -> String {
    if id == "off" { return "off, the draft is the transcript" }
    guard let catalog = loadModelCatalog() else { return id }
    let list = accurate ? catalog.accurate : catalog.fast
    return list.first { $0.id == id }?.name ?? id
}

func setupWarnings(_ s: Setup) -> [String] {
    var lines: [String] = []
    if !s.host.isEmpty {
        lines.append("The accurate pass copies the recording to \(s.host) over SSH.")
    }
    if s.overnight == "wake" {
        lines.append("Waking at 1:30 replaces any other scheduled wake. macOS asks for your password.")
    }
    if s.meetingsDir != meetingsDir.standardizedFileURL.path {
        lines.append("Recordings already on disk stay where they are. New ones go in the folder above.")
    }
    return lines
}

func reviewText(_ raw: Setup) -> String {
    let s = normalizedSetup(raw)
    var lines: [String] = []
    switch s.save {
    case "local": lines.append("Recordings and transcripts stay on this Mac, in \(shortHomePath(expandPath(s.meetingsDir))).")
    case "folder": lines.append("Recordings and transcripts go in \(shortHomePath(expandPath(s.meetingsDir))).")
    default: lines.append("Recordings and transcripts go in \(iCloudDisplayPath(expandPath(s.meetingsDir))), backed up by iCloud.")
    }
    let names = s.sources.map { ["mac": "this Mac", "files": "files dropped in the Inbox"][$0] ?? $0 }
    lines.append("Audio from \(englishList(names)).")
    if !s.fastModel.isEmpty {
        lines.append("Draft: \(modelName(s.fastModel, accurate: false)). Accurate pass: \(modelName(s.accurateModel, accurate: true)).")
    }
    switch s.schedule {
    case "later": lines.append("No class reminder yet.")
    case "none": lines.append("No class schedule. Meetings only.")
    default: lines.append("Ask to record when a class on the calendar starts.")
    }
    if s.useWordBank {
        let named = s.classes.compactMap { sanitizedClassName($0.name) == nil ? nil : $0 }
        if named.isEmpty {
            lines.append("No class named, so no word list.")
        } else {
            for c in named {
                let name = sanitizedClassName(c.name)!
                if c.folder.isEmpty { lines.append("\(name): a word list, with no course files chosen.") }
                else { lines.append("\(name): a word list from \(shortHomePath(expandPath(c.folder))).") }
            }
        }
    } else {
        lines.append("No word list from course files.")
    }
    lines.append("Lectern is the Dock app. The mic stays in the menu bar.")
    switch s.when {
    case "plugged": lines.append("Transcribes while this Mac is plugged in.")
    case "overnight": lines.append("Transcribes overnight, between 1:00 and 7:00, on power.")
    default: lines.append("Transcribes soon after a recording lands, while this Mac is awake.")
    }
    if !s.host.isEmpty {
        lines.append("The accurate pass runs on \(s.host). This Mac can sleep once the file has been sent.")
    } else if s.accurateModel == "off" {
        lines.append("No accurate pass. The draft is the transcript.")
    } else if s.overnight == "skip" {
        lines.append("No overnight pass on this Mac. Fast drafts only.")
    } else if s.overnight == "wake" {
        lines.append("Wake this Mac at 1:30 for the overnight pass.")
    } else {
        lines.append("The accurate pass runs on this Mac overnight, if you leave it awake and plugged in.")
    }
    let sort = s.claudeSort ?? agentClaudeState().sort
    let notes = s.claudeNotes ?? agentClaudeState().notes
    switch (sort, notes) {
    case (true, true): lines.append("Claude sorts recordings that don't name a class, and writes study notes.")
    case (true, false): lines.append("Claude sorts recordings that don't name a class. No study notes.")
    case (false, true): lines.append("Claude writes study notes. Sorting stays on this Mac.")
    default: lines.append("Nothing goes to Claude.")
    }
    lines.append(contentsOf: setupWarnings(s))
    return lines.joined(separator: "\n")
}

func englishList(_ parts: [String]) -> String {
    switch parts.count {
    case 0: return "nowhere yet"
    case 1: return parts[0]
    case 2: return "\(parts[0]) and \(parts[1])"
    default: return parts.dropLast().joined(separator: ", ") + ", and " + parts.last!
    }
}

/// An existing install (transcripts, an inbox, or a cached schedule) is not a new user.
/// Seeded vocab files alone are not enough: install.sh copies those in before anyone records.
func meetingsHaveRecordings(_ work: URL) -> Bool {
    let fm = FileManager.default
    if fm.fileExists(atPath: work.appendingPathComponent("classes.json").path) { return true }
    for name in ["Transcripts", "Processed", "Inbox"] {
        let dir = meetingsDir.appendingPathComponent(name)
        guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
        if items.contains(where: { !$0.hasPrefix(".") }) { return true }
    }
    return false
}

func seedExistingSetup() {
    var s = Setup()
    s.completed = true
    s.sources = ["mac", "files"]
    s.schedule = UserDefaults.standard.bool(forKey: "reminderOn") ? "calendar" : "none"
    s.appearance = "app"
    s.when = "soon"
    s.overnight = "leave"
    s.host = accurateHost()
    let current = meetingsDir.standardizedFileURL.path
    if isInICloudDrive(meetingsDir) { s.save = "icloud" }
    else if current == localMeetingsDirectory().standardizedFileURL.path { s.save = "local" }
    else { s.save = "folder" }
    s.meetingsDir = current
    if let saved = savedModelChoice() {
        s.fastModel = saved.fast
        s.accurateModel = saved.accurate
        s.modelLevel = saved.level ?? ""
    }
    writeSetup(s)
}

// MARK: word lists from course files

private let courseStop: Set<String> = [
    "the", "a", "an", "of", "and", "or", "to", "for", "in", "on", "with", "from", "by", "at", "as",
    "is", "are", "was", "were", "be", "this", "that", "these", "those", "into", "over", "under",
    "about", "your", "our", "their", "its", "week", "lecture", "lectures", "chapter", "notes", "note",
    "introduction", "intro", "summary", "example", "examples", "homework", "assignment", "question",
    "questions", "page", "slides", "slide", "class", "course", "today", "agenda", "overview", "review",
    "practice", "problem", "problems", "solution", "part", "section", "unit", "module", "reading",
    "readings", "due", "date", "office", "hours", "syllabus", "schedule", "outline", "appendix",
    "figure", "table", "lab", "tutorial", "practical", "studio", "welcome", "hello", "important",
    "please", "students", "student", "instructor", "professor", "exam", "midterm", "final", "quiz",
    "grade", "grades", "policy", "policies", "academic", "integrity", "textbook", "required",
    "recommended", "learning", "objectives", "objective", "goal", "goals", "topic", "topics",
]

func courseTerms(in text: String, limit: Int = 40) -> [String] {
    var found: [String] = []
    var seen = Set<String>()
    let code = try? NSRegularExpression(pattern: #"^[A-Za-z]{2,5}\d{2,4}[A-Za-z]?$"#)
    func consider(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let markers: Set<Character> = ["#", "-", "*", "•", "·"]
        while let c = s.first, markers.contains(c) { s.removeFirst() }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: ".:;,"))
        if s.isEmpty || s.count > 60 || s.contains("?") || s.contains(". ") { return }
        let words = s.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
        if words.isEmpty || words.count > 5 { return }
        let cores = words.map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() }
        let meaningful = cores.filter { !courseStop.contains($0) && $0.count >= 3 }
        if meaningful.isEmpty { return }
        if words.count == 1 {
            let core = cores[0]
            if courseStop.contains(core) { return }
            let whole = words[0].trimmingCharacters(in: .punctuationCharacters)
            if let code, code.firstMatch(in: whole, range: NSRange(whole.startIndex..., in: whole)) != nil { return }
            if !whole.contains("-") && core.count < 8 { return }
        }
        let key = cores.joined(separator: " ")
        if seen.contains(key) { return }
        seen.insert(key)
        found.append(words.joined(separator: " "))
    }
    for lineSub in text.split(whereSeparator: { $0.isNewline }) {
        let line = lineSub.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.contains("http") || line.contains("www.") { continue }
        let bullet = line.hasPrefix("#") || line.hasPrefix("-") || line.hasPrefix("*") || line.hasPrefix("•")
        let nWords = line.split(whereSeparator: { $0.isWhitespace }).count
        let short = line.count <= 70 && !line.contains(". ") && nWords <= 6
        if bullet || short { consider(String(line)) }
        if found.count >= limit { break }
    }
    return found
}

func pdftotextPath() -> String? {
    for p in ["/opt/homebrew/bin/pdftotext", "/usr/local/bin/pdftotext"] {
        if FileManager.default.isExecutableFile(atPath: p) { return p }
    }
    return nil
}

func textOfCourseFile(_ url: URL) -> String? {
    if url.pathExtension.lowercased() == "pdf" {
        guard let bin = pdftotextPath() else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["-q", "-f", "1", "-l", "12", "-layout", url.path, "-"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
    return try? String(contentsOf: url, encoding: .utf8)
}

func termsFromCourseFolder(_ url: URL) -> [String] {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
    if !isDir.boolValue { return courseTerms(in: textOfCourseFile(url) ?? "") }
    guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
    var chunks: [String] = []
    var n = 0
    let exts = ["txt", "md", "text", "pdf"]
    while let item = en.nextObject() as? URL {
        if n >= 30 { break }
        guard exts.contains(item.pathExtension.lowercased()) else { continue }
        let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > 15_000_000 { continue }
        guard let text = textOfCourseFile(item), !text.isEmpty else { continue }
        chunks.append(text)
        n += 1
    }
    return courseTerms(in: chunks.joined(separator: "\n"))
}

func writeWordLists(_ s: Setup, root: URL) -> [String] {
    guard s.useWordBank else { return [] }
    var notes: [String] = []
    let vocab = root.appendingPathComponent("Vocab")
    for c in s.classes {
        guard let name = sanitizedClassName(c.name) else { continue }
        let dest = vocab.appendingPathComponent("\(name).txt")
        if FileManager.default.fileExists(atPath: dest.path) {
            notes.append("\(name): already has a word list, left as it is.")
            continue
        }
        let folder = c.folder.isEmpty ? nil : expandPath(c.folder)
        let terms = folder.map { termsFromCourseFolder($0) } ?? []
        var body = "# \(name). Started from course files on \(stamp(Date(), "yyyy-MM-dd")).\n"
        body += "# Guesses. Delete ordinary words, and any term another class would also say.\n"
        let match = c.match.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !match.isEmpty { body += "@match: \(match.joined(separator: ", "))\n" }
        if !c.folder.isEmpty { body += "@sources: \(c.folder)\n" }
        body += "\n"
        if !terms.isEmpty {
            body += "# from: syllabus\n"
            body += terms.joined(separator: "\n") + "\n"
        }
        do {
            try body.write(to: dest, atomically: true, encoding: .utf8)
            if terms.isEmpty && folder != nil && pdftotextPath() == nil && folder!.pathExtension.lowercased() == "pdf" {
                notes.append("\(name): no words read. PDFs need pdftotext (brew install poppler).")
            } else {
                notes.append("\(name): \(terms.count) words.")
            }
        } catch {
            notes.append("\(name): could not write the word list (\(error.localizedDescription)).")
        }
    }
    return notes
}

// MARK: apply

@discardableResult
func patchLaunchAgent(_ suffix: String, updates: [String: String], removing: [String] = [], inbox: URL?) -> Bool {
    let plist = launchAgentsDir.appendingPathComponent("com.\(NSUserName()).\(suffix).plist")
    guard FileManager.default.fileExists(atPath: plist.path),
          var root = NSDictionary(contentsOf: plist) as? [String: Any] else { return false }
    var environment = root["EnvironmentVariables"] as? [String: Any] ?? [:]
    for k in removing { environment.removeValue(forKey: k) }
    for (k, v) in updates { environment[k] = v }
    root["EnvironmentVariables"] = environment
    if let inbox, root["WatchPaths"] != nil { root["WatchPaths"] = [inbox.path] }
    guard (root as NSDictionary).write(to: plist, atomically: true) else { return false }
    if env["LAUNCH_AGENTS_DIR"] == nil {
        let label = "com.\(NSUserName()).\(suffix)"
        let uid = getuid()
        let bootout = Process()
        bootout.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        bootout.arguments = ["bootout", "gui/\(uid)/\(label)"]
        try? bootout.run(); bootout.waitUntilExit()
        let boot = Process()
        boot.executableURL = bootout.executableURL
        boot.arguments = ["bootstrap", "gui/\(uid)", plist.path]
        try? boot.run(); boot.waitUntilExit()
    }
    return true
}

func scheduleNightlyWake() -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "do shell script \"/usr/bin/pmset repeat wakeorpoweron MTWRFSU 01:30:00\" with administrator privileges"]
    let err = Pipe()
    p.standardError = err
    p.standardOutput = Pipe()
    do { try p.run() } catch { return error.localizedDescription }
    p.waitUntilExit()
    if p.terminationStatus == 0 { return "" }
    let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return msg.isEmpty ? "osascript exited \(p.terminationStatus)" : msg
}

func applySetup(_ raw: Setup, attemptWake: Bool) -> [String] {
    var s = normalizedSetup(raw)
    s.completed = raw.completed
    let dir = expandPath(s.meetingsDir)
    s.meetingsDir = dir.path
    var notes: [String] = []
    setMeetingsDirectory(dir)
    let choices = pipelineChoices(s)
    // Both passes classify and write notes, so both get the Claude choice and the advanced pipeline values.
    var both = pipelineAdvanced(s.advanced)
    if let sort = s.claudeSort { both["CLASSIFIER"] = sort ? "haiku" : "rules" }
    if let n = s.claudeNotes { both["NOTES"] = n ? "1" : "0" }
    // No agents yet: patching does nothing. The app writes them (refreshPipelineAgents) before this runs.
    patchLaunchAgent("meeting-transcriber", updates: both.merging([
        "MEETINGS_DIR": choices.meetingsDir,
        "ONLY_ON_AC": choices.onlyOnAC,
        "TRANSCRIBE_WHEN": choices.transcribeWhen,
    ]) { _, b in b }, inbox: dir.appendingPathComponent("Inbox"))
    _ = patchLaunchAgent("meeting-transcriber.nightly", updates: both.merging([
        "MEETINGS_DIR": choices.meetingsDir,
        "ACCURATE_HOST": choices.host,
        "NIGHT_START": choices.nightStart,
        "NIGHT_END": choices.nightEnd,
    ]) { _, b in b }, inbox: nil)
    let dog = watchdogAdvanced(s.advanced)
    if !dog.isEmpty { _ = patchLaunchAgent("meeting-transcriber.watchdog", updates: dog, inbox: nil) }
    notes.append(contentsOf: writeWordLists(s, root: dir))
    if !s.fastModel.isEmpty && !s.accurateModel.isEmpty {
        writeModelChoice(fast: s.fastModel, accurate: s.accurateModel, level: s.modelLevel.isEmpty ? nil : s.modelLevel)
    }
    if attemptWake && s.overnight == "wake" {
        let err = scheduleNightlyWake()
        notes.append(err.isEmpty ? "This Mac will wake at 1:30." : "The wake was not set (\(err)).")
    }
    writeSetup(s)
    return notes
}

// MARK: window

final class OnboardingWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: NSWindow
    private let root = NSStackView()
    private let body = NSStackView()
    private let back = NSButton(title: "Back", target: nil, action: nil)
    private let skipButton = NSButton(title: "Skip", target: nil, action: nil)
    private let nextButton = NSButton(title: "Continue", target: nil, action: nil)
    private let pageLabel = NSTextField(labelWithString: "")
    private let width: CGFloat = 560
    var setup = Setup()
    var onFinish: (Setup) -> [String] = { _ in [] }
    private var page = 0
    private var flow = OnboardPage.setupFlow(accurateOff: false)
    private var hostOn = false
    private var didFinish = false
    private var applying = false
    private var hostField: NSTextField?
    private var classNameFields: [NSTextField] = []
    private var classMatchFields: [NSTextField] = []
    private var classFolders: [String] = []
    private var fastPopup: NSPopUpButton?
    private var accuratePopup: NSPopUpButton?
    private var levelButtons: [NSButton] = []
    private var modelBlurb: NSTextField?
    private var inTour = false
    private var tourStep = 0
    private var tourStage: TourStage?

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 540),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Set up Lectern"
        window.isReleasedWhenClosed = false
        window.delegate = self
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 16, right: 24)
        root.translatesAutoresizingMaskIntoConstraints = false
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 12
        back.target = self
        back.action = #selector(goBack)
        skipButton.target = self
        skipButton.action = #selector(skipToChoices)
        skipButton.bezelStyle = .recessed
        skipButton.isBordered = false
        skipButton.font = .systemFont(ofSize: 13)
        skipButton.contentTintColor = .secondaryLabelColor
        skipButton.setContentHuggingPriority(.required, for: .horizontal)
        skipButton.isHidden = true
        nextButton.target = self
        nextButton.action = #selector(goNext)
        nextButton.keyEquivalent = "\r"
        pageLabel.font = .systemFont(ofSize: 12)
        pageLabel.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [back, skipButton, spacer, pageLabel, nextButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.detachesHiddenViews = true
        let line = NSBox()
        line.boxType = .separator
        root.addArrangedSubview(body)
        root.addArrangedSubview(line)
        root.addArrangedSubview(footer)
        let holder = NSView()
        holder.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: holder.topAnchor),
            root.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            root.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            holder.widthAnchor.constraint(equalToConstant: width),
            body.widthAnchor.constraint(equalToConstant: width - 48),
            line.widthAnchor.constraint(equalToConstant: width - 48),
            footer.widthAnchor.constraint(equalToConstant: width - 48),
        ])
        glassify(footer, primary: nextButton)
        window.contentView = holder
    }

    /// more: false is Set up… (folder and models), true is More settings… (the rest).
    /// A setup that isn't finished yet starts with the tour. Set up… after that goes straight to the choices.
    /// tour: true replays the walkthrough even after setup is finished.
    func present(_ s: Setup, more: Bool, tour: Bool = false) {
        setup = s
        hostOn = validHost(s.host)
        didFinish = false
        applying = false
        flow = more ? OnboardPage.moreFlow : OnboardPage.setupFlow(accurateOff: s.accurateModel == "off")
        if !more && (tour || !s.completed) {
            showTour(0)
        } else {
            showPage(flow[0])
        }
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func showPage(_ n: Int) {
        inTour = false
        tourStage?.stop()
        tourStage = nil
        page = min(max(0, n), OnboardPage.count - 1)
        window.title = OnboardPage.isSetup(page) ? "Set up Lectern" : "More settings"
        hostField = nil
        classNameFields = []
        classMatchFields = []
        classFolders = []
        fastPopup = nil
        accuratePopup = nil
        levelButtons = []
        modelBlurb = nil
        prepare(page)
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        fillPage(page)
        glassify(body)
        refreshFooter()
        fit()
    }

    private func prepare(_ n: Int) {
        if n == OnboardPage.models {
            let saved = savedModelChoice()
            if setup.fastModel.isEmpty {
                setup.fastModel = saved?.fast ?? loadModelCatalog()?.defaultFast ?? ""
                setup.accurateModel = saved?.accurate ?? loadModelCatalog()?.defaultAccurate ?? ""
                setup.modelLevel = saved?.level ?? ""
            }
            if setup.modelLevel.isEmpty, let catalog = loadModelCatalog() {
                let matches = catalog.levels.filter { $0.fast == setup.fastModel && $0.accurate == setup.accurateModel }
                if let mac = thisMacLevelId(catalog.levels), matches.contains(where: { $0.id == mac }) {
                    setup.modelLevel = mac
                } else {
                    setup.modelLevel = matches.first?.id ?? ""
                }
            }
        }
        if n == OnboardPage.claude {
            let now = agentClaudeState()
            if setup.claudeSort == nil { setup.claudeSort = now.sort }
            if setup.claudeNotes == nil { setup.claudeNotes = now.notes }
        }
        if n == OnboardPage.overnight {
            let localNight = setup.accurateModel != "off" && setup.host.isEmpty
            let fastAtNight = setup.when == "overnight"
            if !localNight && !fastAtNight { setup.overnight = "leave" }
        }
    }

    private func fit() {
        window.layoutIfNeeded()
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let h = min(screen - 48, max(360, root.fittingSize.height))
        window.setContentSize(NSSize(width: width, height: h))
    }

    private var step: Int { flow.firstIndex(of: page) ?? 0 }

    private func refreshFooter() {
        if inTour {
            back.isHidden = false
            back.title = tourStep == 0 ? "Not now" : "Back"
            back.keyEquivalent = tourStep == 0 ? "\u{1b}" : ""
            skipButton.isHidden = tourStep == TourScene.count - 1
            nextButton.title = tourStep == TourScene.count - 1 ? "Set it up" : "Continue"
            nextButton.isEnabled = true
            pageLabel.stringValue = "\(tourStep + 1) of \(TourScene.count)"
            return
        }
        back.keyEquivalent = ""
        skipButton.isHidden = true
        let last = didFinish || step == flow.count - 1
        back.isHidden = didFinish
        back.title = step == 0 ? (OnboardPage.isSetup(flow.first ?? -1) ? "Not now" : "Cancel") : "Back"
        nextButton.title = didFinish ? "Close" : (last ? (OnboardPage.isSetup(flow.first ?? -1) ? "Start" : "Finish") : "Continue")
        nextButton.isEnabled = canContinue()
        pageLabel.stringValue = didFinish || flow.count < 2 ? "" : "\(step + 1) of \(flow.count)"
    }

    private func canContinue() -> Bool {
        if didFinish { return true }
        switch page {
        case OnboardPage.save:
            if setup.save == "icloud" && !iCloudDriveOn() { return false }
            if setup.save == "folder" && setup.meetingsDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        case OnboardPage.host:
            if hostOn && !validHost(hostField?.stringValue ?? setup.host) { return false }
        default: break
        }
        return true
    }

    func plainText() -> String {
        var lines: [String] = []
        func walk(_ v: NSView) {
            if v.isHiddenOrHasHiddenAncestor { return }
            if let t = v as? NSTextField { lines.append(t.stringValue); return }
            if let b = v as? NSPopUpButton { lines.append("[popup] \(b.titleOfSelectedItem ?? "")"); return }
            if let b = v as? NSButton { if !b.title.isEmpty { lines.append(b.title) }; return }
            v.subviews.forEach(walk)
        }
        walk(window.contentView!)
        return lines.joined(separator: "\n")
    }

    func dumpImage(_ url: URL) { dumpWindowImage(window, url) }

    func windowWillClose(_ notification: Notification) { tourStage?.stop() }

    /// Settled frames, plus a few mid-animation ones, for the self-test.
    func dumpTour(_ out: URL) {
        var text = ""
        for i in 0..<TourScene.count {
            showTour(i, playing: false, progress: 1)
            text += "--- tour \(i)\n\(plainText())\n"
            dumpImage(out.appendingPathComponent("tour-\(i).png"))
        }
        let mids: [(String, Int, CGFloat)] = [
            ("tour-schedule-fall.png", TourScene.schedule, 0.18),
            ("tour-schedule-drop.png", TourScene.schedule, 0.46),
            ("tour-schedule-read.png", TourScene.schedule, 0.60),
            ("tour-schedule-week.png", TourScene.schedule, 0.86),
            ("tour-0-ask.png", TourScene.record, 0.34),
            ("tour-0-live.png", TourScene.record, 0.88),
            ("tour-1-mid.png", TourScene.draft, 0.68),
            ("tour-2-mid.png", TourScene.filed, 0.58),
            ("tour-3-mid.png", TourScene.overnight, 0.50),
        ]
        for (name, scene, progress) in mids {
            showTour(scene, playing: false, progress: progress)
            dumpImage(out.appendingPathComponent(name))
        }
        try? text.write(to: out.appendingPathComponent("tour.txt"), atomically: true, encoding: .utf8)
    }
}

/// A PNG of a window, for the self-tests.
func dumpWindowImage(_ window: NSWindow, _ url: URL) {
    // cacheDisplay of a window that was never on screen comes out black. A PDF of the
    // view draws the text anyway. Aqua so it isn't white on white.
    let aqua = NSAppearance(named: .aqua)
    window.appearance = aqua
    window.contentView?.appearance = aqua
    window.layoutIfNeeded()
    let view = window.contentView!
    view.layoutSubtreeIfNeeded()
    let bounds = view.bounds
    guard bounds.width > 1, bounds.height > 1 else { return }
    let pdf = view.dataWithPDF(inside: bounds)
    guard let provider = CGDataProvider(data: pdf as CFData),
          let doc = CGPDFDocument(provider), let page = doc.page(at: 1) else { return }
    let box = page.getBoxRect(.mediaBox)
    let scale: CGFloat = 2
    let pixels = NSSize(width: box.width * scale, height: box.height * scale)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
    rep.size = box.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill()
    NSRect(origin: .zero, size: box.size).fill()
    NSGraphicsContext.current!.cgContext.drawPDFPage(page)
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
}

extension OnboardingWindow {

    private func wrap(_ text: String, size: CGFloat = 13, color: NSColor = .labelColor) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: size)
        l.textColor = color
        l.preferredMaxLayoutWidth = width - 48
        return l
    }

    private func heading(_ text: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: 20, weight: .semibold)
        l.preferredMaxLayoutWidth = width - 48
        return l
    }

    @discardableResult
    private func choice(_ title: String, _ detail: String, on: Bool, action: Selector, tag: Int) -> NSButton {
        let b = NSButton(radioButtonWithTitle: title, target: self, action: action)
        b.tag = tag
        b.state = on ? .on : .off
        b.font = .systemFont(ofSize: 13, weight: .medium)
        let d = wrap(detail, size: 12, color: .secondaryLabelColor)
        d.preferredMaxLayoutWidth = width - 48 - 22   // the indent
        let indent = NSStackView()
        indent.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 4, right: 0)
        indent.addArrangedSubview(d)
        let col = NSStackView(views: [b, indent])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 2
        body.addArrangedSubview(col)
        return b
    }

    private func fillPage(_ n: Int) {
        switch n {
        case OnboardPage.save: fillSavePage()
        case OnboardPage.models: fillModelsPage()
        case OnboardPage.wake: fillWakePage()
        case OnboardPage.schedule: fillSchedule()
        case OnboardPage.words: fillWords()
        case OnboardPage.when: fillWhen()
        case OnboardPage.host: fillHost()
        case OnboardPage.overnight: fillOvernight()
        case OnboardPage.claude: fillClaude()
        default: fillReview()
        }
    }

    private func section(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 15, weight: .semibold)
        return l
    }

    /// The first-run setup: one question per page. Everything else starts at its default
    /// and lives in More settings… and Advanced settings….
    private func fillSavePage() {
        body.addArrangedSubview(heading("Set up Lectern"))
        body.addArrangedSubview(wrap("Where recordings go. The next pages pick the models and the overnight wake.", size: 12, color: .secondaryLabelColor))
        fillSave()
    }

    private func fillModelsPage() {
        body.addArrangedSubview(heading("Set up Lectern"))
        fillModels()
    }

    private func fillWakePage() {
        body.addArrangedSubview(heading("Set up Lectern"))
        fillWake()
    }

    /// The accurate pass runs on this Mac between 1:00 and 7:00, and only on power. Ask once, here.
    private func fillWake() {
        guard setup.accurateModel != "off" else { return }
        body.addArrangedSubview(section("Would you like this Mac to wake at 1:30?"))
        body.addArrangedSubview(wrap("That is when the more accurate pass runs, and only while this Mac is plugged in. A sleeping Mac doesn't run it."))
        choice("Wake it at 1:30", "Every night, and only on power. macOS asks for your password. This replaces any other scheduled wake.",
               on: setup.overnight == "wake", action: #selector(pickOnboardWake(_:)), tag: 1)
        choice("Don't wake this Mac", "The pass runs if you leave the Mac awake and plugged in overnight.",
               on: setup.overnight != "wake", action: #selector(pickOnboardWake(_:)), tag: 0)
    }

    private func fillSave() {
        body.addArrangedSubview(section("Where should recordings go?"))
        let icloudOn = iCloudDriveOn()
        let icloud = choice("iCloud Drive", icloudOn
            ? "Backed up by iCloud. Transcripts go in the same folder."
            : "iCloud Drive is not turned on on this Mac.",
            on: setup.save == "icloud", action: #selector(pickSave(_:)), tag: 0)
        icloud.isEnabled = icloudOn
        if setup.save == "icloud" && icloudOn {
            folderRow(iCloudDisplayPath(resolvedMeetingsDirectory(setup)), action: #selector(chooseICloudFolder))
        }
        choice("This Mac only", "Documents/Lectern.",
               on: setup.save == "local", action: #selector(pickSave(_:)), tag: 1)
        choice("Another folder", "Dropbox, Google Drive, a disk, or any other folder.",
               on: setup.save == "folder", action: #selector(pickSave(_:)), tag: 2)
        if setup.save == "folder" {
            folderRow(setup.meetingsDir.isEmpty ? "No folder chosen yet." : shortHomePath(expandPath(setup.meetingsDir)),
                      action: #selector(chooseSaveFolder))
        }
    }

    /// "Choose folder…" and the folder now chosen, indented under a choice.
    private func folderRow(_ path: String, action: Selector) {
        let pick = NSButton(title: "Choose folder…", target: self, action: action)
        let label = wrap(path, size: 12, color: .secondaryLabelColor)
        label.preferredMaxLayoutWidth = width - 48 - 22 - 130
        let row = NSStackView(views: [pick, label])
        row.alignment = .centerY
        row.spacing = 8
        let indent = NSStackView()
        indent.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 4, right: 0)
        indent.addArrangedSubview(row)
        body.addArrangedSubview(indent)
    }

    private func fillModels() {
        body.addArrangedSubview(section("Which model?"))
        guard let catalog = loadModelCatalog() else {
            body.addArrangedSubview(wrap("The model list is missing (\(modelCatalogURL().path)). The pipeline will keep its current models."))
            return
        }
        body.addArrangedSubview(wrap("A quick draft runs on this Mac, then a slower, more accurate pass. Pick the machine that runs the accurate pass. The one that fits this Mac is marked."))
        let mac = thisMacLevelId(catalog.levels)
        for level in catalog.levels {
            var title = level.label
            if level.id == mac { title += " · this Mac" }
            let b = NSButton(radioButtonWithTitle: title, target: self, action: #selector(pickOnboardLevel(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(level.id)
            b.state = setup.modelLevel == level.id ? .on : .off
            b.font = .systemFont(ofSize: 13)
            levelButtons.append(b)
            body.addArrangedSubview(b)
        }
        let blurb = wrap(modelBlurbText(), size: 12, color: .secondaryLabelColor)
        modelBlurb = blurb
        body.addArrangedSubview(blurb)
    }

    private func modelBlurbText() -> String {
        guard let catalog = loadModelCatalog() else { return "" }
        let fast = catalog.fast.first { $0.id == setup.fastModel }
        let acc = catalog.accurate.first { $0.id == setup.accurateModel }
        let also = "Other pairs, or no accurate pass, are in the status window's menus: Parakeet, Qwen3-ASR, and Off."
        return ([fast?.blurb, acc?.blurb].compactMap { $0 } + [also]).joined(separator: " ")
    }

    private func fillSchedule() {
        body.addArrangedSubview(heading("Class schedule"))
        body.addArrangedSubview(wrap("A class is a word list. If a lecture is on a calendar this Mac already has, Lectern can ask whether to record it. A photo, PDF or calendar file can be the schedule instead: upload it from the status window."))
        choice("Use my calendar", "Ask a few minutes after a lecture starts. The status window sets how long after.",
               on: setup.schedule == "calendar", action: #selector(pickSchedule(_:)), tag: 0)
        choice("Not yet", "Add classes when you have them. Reminders can be turned on later in the status window.",
               on: setup.schedule == "later", action: #selector(pickSchedule(_:)), tag: 1)
        choice("No classes", "Meetings only. No reminder before a class.",
               on: setup.schedule == "none", action: #selector(pickSchedule(_:)), tag: 2)
    }

    private func fillWords() {
        body.addArrangedSubview(heading("Word lists from course files"))
        body.addArrangedSubview(wrap("Names the models don't know (Toulmin, Jourawski) get misheard. A list per class is passed to the accurate pass as hints. Lectern can start one from a syllabus, slides, or notes. Delete ordinary words afterwards. A word two courses share doesn't help tell them apart."))
        let check = NSButton(checkboxWithTitle: "Make a word list from course files", target: self, action: #selector(toggleWords(_:)))
        check.state = setup.useWordBank ? .on : .off
        body.addArrangedSubview(check)
        guard setup.useWordBank else { return }
        if setup.classes.isEmpty { setup.classes = [SetupClass()] }
        for (i, c) in setup.classes.enumerated() {
            let name = textField("Class name", c.name, 160)
            let match = textField("Nicknames, e.g. PHYS110", c.match, 200)
            classNameFields.append(name)
            classMatchFields.append(match)
            classFolders.append(c.folder)
            let row = NSStackView(views: [name, match])
            row.spacing = 8
            row.alignment = .centerY
            if setup.classes.count > 1 {
                let remove = NSButton(title: "Remove", target: self, action: #selector(removeClass(_:)))
                remove.tag = i
                row.addArrangedSubview(remove)
            }
            let pick = NSButton(title: "Course files…", target: self, action: #selector(chooseCourse(_:)))
            pick.tag = i
            let path = c.folder.isEmpty ? "No folder yet." : shortHomePath(expandPath(c.folder))
            let label = wrap(path, size: 12, color: .secondaryLabelColor)
            let files = NSStackView(views: [pick, label])
            files.spacing = 8
            files.alignment = .centerY
            let col = NSStackView(views: [row, files])
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 4
            body.addArrangedSubview(col)
        }
        if setup.classes.count < 8 {
            body.addArrangedSubview(NSButton(title: "Add a class", target: self, action: #selector(addClass)))
        }
    }

    private func textField(_ placeholder: String, _ value: String, _ width: CGFloat) -> NSTextField {
        let t = NSTextField()
        t.placeholderString = placeholder
        t.stringValue = value
        t.font = .systemFont(ofSize: 13)
        t.delegate = self
        t.translatesAutoresizingMaskIntoConstraints = false
        t.widthAnchor.constraint(equalToConstant: width).isActive = true
        return t
    }

    private func fillWhen() {
        body.addArrangedSubview(heading("When should a recording be transcribed?"))
        body.addArrangedSubview(wrap("This is the fast draft. The accurate pass has its own timing, on the next pages."))
        choice("Soon", "Within a few minutes of it landing, whenever this Mac is awake.",
               on: setup.when != "plugged" && setup.when != "overnight", action: #selector(pickWhen(_:)), tag: 0)
        choice("Only when plugged in", "The draft waits until this Mac is on power.",
               on: setup.when == "plugged", action: #selector(pickWhen(_:)), tag: 1)
        choice("Overnight", "Between 1:00 and 7:00, and only on power.",
               on: setup.when == "overnight", action: #selector(pickWhen(_:)), tag: 2)
    }

    private func fillHost() {
        body.addArrangedSubview(heading("An always-on machine"))
        if setup.accurateModel == "off" {
            body.addArrangedSubview(wrap("The accurate pass is off, so there is nothing to send to another machine. The draft stays on this Mac."))
            hostOn = false
            setup.host = ""
            return
        }
        body.addArrangedSubview(wrap("The accurate pass can run on another computer you leave on, if it has an NVIDIA GPU. The recording is copied there over SSH, and this Mac can sleep once it has been sent. The account, the key and the model on that machine are a one-time setup."))
        choice("This Mac", "The accurate pass runs here.",
               on: !hostOn, action: #selector(pickHostMode(_:)), tag: 0)
        choice("Another machine", "An SSH login, such as me@192.168.1.20 or me@gpu.",
               on: hostOn, action: #selector(pickHostMode(_:)), tag: 1)
        if hostOn {
            let field = textField("name@host", setup.host, 280)
            hostField = field
            let indent = NSStackView()
            indent.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 0)
            indent.addArrangedSubview(field)
            body.addArrangedSubview(indent)
        }
    }

    private func fillOvernight() {
        body.addArrangedSubview(heading("When this Mac is asleep"))
        let host = validHost(setup.host) ? setup.host.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let accurateOff = setup.accurateModel == "off"
        if accurateOff && setup.when != "overnight" {
            body.addArrangedSubview(wrap("There is no accurate pass, and the draft runs while this Mac is awake\(setup.when == "plugged" ? " and plugged in" : ""). Nothing has to run overnight."))
            return
        }
        if !host.isEmpty && setup.when != "overnight" {
            let plugged = setup.when == "plugged" ? " and plugged in" : ""
            body.addArrangedSubview(wrap("\(host) runs the accurate pass whenever a draft is ready. This Mac can sleep once the recording has been sent. The draft still needs this Mac awake\(plugged)."))
            return
        }
        if !host.isEmpty {
            body.addArrangedSubview(wrap("\(host) runs the accurate pass, so this Mac can sleep after it sends the file. The draft still waits for 1:00–7:00 on this Mac."))
            choice("Don't wake this Mac", "The draft runs when you leave it open overnight.",
                   on: setup.overnight != "wake", action: #selector(pickOvernight(_:)), tag: 0)
            choice("Wake it at 1:30", "So the draft runs even if the lid is shut. This replaces any other scheduled wake, and macOS asks for your password.",
                   on: setup.overnight == "wake", action: #selector(pickOvernight(_:)), tag: 1)
            return
        }
        if accurateOff {
            body.addArrangedSubview(wrap("The draft is set to run overnight, between 1:00 and 7:00, and only while plugged in. A sleeping Mac doesn't transcribe."))
        } else {
            body.addArrangedSubview(wrap("The accurate pass runs on this Mac between 1:00 and 7:00, and only while it is plugged in. A sleeping Mac doesn't transcribe. One night awake and plugged in clears a backlog."))
        }
        choice("I'll leave it awake", "Plug it in and leave the lid open on a night you want it to catch up.",
               on: setup.overnight != "wake" && setup.overnight != "skip", action: #selector(pickOvernight(_:)), tag: 0)
        choice("Wake it at 1:30", "Every night. macOS asks for your password. This replaces any other scheduled wake.",
               on: setup.overnight == "wake", action: #selector(pickOvernight(_:)), tag: 1)
        if !accurateOff {
            choice("Fast drafts only", "No second pass on this Mac.",
                   on: setup.overnight == "skip", action: #selector(pickOvernight(_:)), tag: 2)
        }
    }

    private func fillClaude() {
        body.addArrangedSubview(heading("Claude (optional)"))
        body.addArrangedSubview(wrap("Two steps can ask Claude, through the Claude Code CLI on this Mac and your own Claude account. Both are off unless you tick them. With both off, nothing leaves this Mac for Claude."))
        claudeBox("Sort recordings with Claude Haiku",
                  "When a recording's name and folder don't say its class, about 1,000 words of its transcript go to Claude to pick one. Without it, the timetable and the word lists sort on their own.",
                  on: setup.claudeSort ?? false, tag: 0)
        claudeBox("Write study notes",
                  "After the accurate pass, the transcript goes to Claude Sonnet, which writes notes next to it.",
                  on: setup.claudeNotes ?? false, tag: 1)
        if claudeCLIPath() == nil {
            body.addArrangedSubview(wrap("The Claude Code CLI isn't on this Mac yet (claude.com/claude-code). Until it is, sorting uses the timetable and word lists, and no notes are written.", size: 12, color: .systemOrange))
        }
    }

    private func claudeBox(_ title: String, _ detail: String, on: Bool, tag: Int) {
        let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(toggleClaude(_:)))
        b.tag = tag
        b.state = on ? .on : .off
        b.font = .systemFont(ofSize: 13, weight: .medium)
        let indent = NSStackView()
        indent.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 4, right: 0)
        let d = wrap(detail, size: 12, color: .secondaryLabelColor)
        d.preferredMaxLayoutWidth = width - 48 - 22   // the indent
        indent.addArrangedSubview(d)
        let col = NSStackView(views: [b, indent])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 2
        body.addArrangedSubview(col)
    }

    @objc private func toggleClaude(_ sender: NSButton) {
        if sender.tag == 0 { setup.claudeSort = sender.state == .on } else { setup.claudeNotes = sender.state == .on }
    }

    private func fillReview() {
        body.addArrangedSubview(heading(didFinish ? "Done" : "Ready"))
        let text = didFinish ? "" : reviewText(setup)
        if !text.isEmpty {
            for line in text.split(separator: "\n") {
                body.addArrangedSubview(wrap(String(line)))
            }
        }
    }

    func showDone(_ notes: [String]) {
        didFinish = true
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        body.addArrangedSubview(heading("Done"))
        let lines = notes.isEmpty ? ["Lectern will use these choices."] : notes
        for line in lines { body.addArrangedSubview(wrap(line)) }
        refreshFooter()
        fit()
    }

    private func commitFields() {
        if page == OnboardPage.host {
            setup.host = hostOn ? (hostField?.stringValue ?? setup.host) : ""
        }
        if !classNameFields.isEmpty {
            for i in classNameFields.indices where setup.classes.indices.contains(i) {
                setup.classes[i].name = classNameFields[i].stringValue
                setup.classes[i].match = classMatchFields[i].stringValue
                setup.classes[i].folder = classFolders[i]
            }
        }
        if let fast = fastPopup?.selectedItem?.representedObject as? String { setup.fastModel = fast }
        if let acc = accuratePopup?.selectedItem?.representedObject as? String { setup.accurateModel = acc }
        if !setup.modelLevel.isEmpty,
           let level = loadModelCatalog()?.levels.first(where: { $0.id == setup.modelLevel }),
           level.fast != setup.fastModel || level.accurate != setup.accurateModel {
            setup.modelLevel = ""
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        commitFields()
        refreshFooter()
    }

    @objc private func pickSave(_ sender: NSButton) {
        setup.save = ["icloud", "local", "folder"][sender.tag]
        showPage(OnboardPage.save)
    }

    @objc private func chooseSaveFolder() {
        guard let url = chooseFolder("Where recordings and transcripts should go") else { return }
        useSaveFolder(url)
    }

    @objc private func chooseICloudFolder() {
        let current = resolvedMeetingsDirectory(setup)
        let start = FileManager.default.fileExists(atPath: current.path) ? current : iCloudDriveRoot()
        guard let url = chooseFolder("A folder in iCloud Drive for recordings and transcripts", start: start) else { return }
        useSaveFolder(url)
    }

    /// A folder in iCloud Drive is the iCloud choice, whichever button picked it; any other is "Another folder".
    private func useSaveFolder(_ url: URL) {
        if isInICloudDrive(url.appendingPathComponent("Meetings")) {
            setup.save = "icloud"
            setup.meetingsDir = iCloudSaveFolder(url).path
        } else {
            setup.save = "folder"
            setup.meetingsDir = url.standardizedFileURL.path
        }
        showPage(OnboardPage.save)
    }

    @objc private func pickOnboardLevel(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let level = loadModelCatalog()?.levels.first(where: { $0.id == id }) else { return }
        setup.fastModel = level.fast
        setup.accurateModel = level.accurate
        setup.modelLevel = id
        if let item = fastPopup?.itemArray.first(where: { ($0.representedObject as? String) == level.fast }) {
            fastPopup?.select(item)
        }
        if let item = accuratePopup?.itemArray.first(where: { ($0.representedObject as? String) == level.accurate }) {
            accuratePopup?.select(item)
        }
        for b in levelButtons { b.state = b.identifier?.rawValue == id ? .on : .off }
        modelBlurb?.stringValue = modelBlurbText()
        if OnboardPage.isSetup(flow.first ?? -1) {
            flow = OnboardPage.setupFlow(accurateOff: setup.accurateModel == "off")
            refreshFooter()
        }
        fit()
    }

    @objc private func pickOnboardModel() {
        commitFields()
        if let level = loadModelCatalog()?.levels.first(where: { $0.id == setup.modelLevel }),
           level.fast != setup.fastModel || level.accurate != setup.accurateModel {
            setup.modelLevel = ""
        }
        let selected = recommendedLevelId(fast: setup.fastModel, accurate: setup.accurateModel,
                                          saved: setup.modelLevel.isEmpty ? nil : setup.modelLevel)
        for b in levelButtons { b.state = b.identifier?.rawValue == selected ? .on : .off }
        modelBlurb?.stringValue = modelBlurbText()
        fit()
    }

    @objc private func pickSchedule(_ sender: NSButton) {
        setup.schedule = ["calendar", "later", "none"][sender.tag]
        showPage(OnboardPage.schedule)
    }

    @objc private func toggleWords(_ sender: NSButton) {
        commitFields()
        setup.useWordBank = sender.state == .on
        if setup.useWordBank && setup.classes.isEmpty { setup.classes = [SetupClass()] }
        showPage(OnboardPage.words)
    }

    @objc private func addClass() {
        commitFields()
        guard setup.classes.count < 8 else { return }
        setup.classes.append(SetupClass())
        showPage(OnboardPage.words)
    }

    @objc private func removeClass(_ sender: NSButton) {
        commitFields()
        if setup.classes.indices.contains(sender.tag) { setup.classes.remove(at: sender.tag) }
        if setup.classes.isEmpty { setup.classes = [SetupClass()] }
        showPage(OnboardPage.words)
    }

    @objc private func chooseCourse(_ sender: NSButton) {
        commitFields()
        guard let url = chooseFolder("Syllabus, slides, or notes for this class") else { return }
        if setup.classes.indices.contains(sender.tag) { setup.classes[sender.tag].folder = url.path }
        showPage(OnboardPage.words)
    }

    @objc private func pickWhen(_ sender: NSButton) {
        setup.when = ["soon", "plugged", "overnight"][sender.tag]
        showPage(OnboardPage.when)
    }

    @objc private func pickHostMode(_ sender: NSButton) {
        commitFields()
        hostOn = sender.tag == 1
        if !hostOn { setup.host = "" }
        showPage(OnboardPage.host)
    }

    @objc private func pickOvernight(_ sender: NSButton) {
        setup.overnight = ["leave", "wake", "skip"][sender.tag]
        showPage(OnboardPage.overnight)
    }

    @objc private func pickOnboardWake(_ sender: NSButton) {
        setup.overnight = sender.tag == 1 ? "wake" : "leave"
        showPage(OnboardPage.wake)
    }

    private func chooseFolder(_ message: String, start: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        if let start { panel.directoryURL = start }
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = message
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// First launch, before the choices. `playing` is false for the self-test stills.
    fileprivate func showTour(_ step: Int, playing: Bool = true, progress: CGFloat = 1) {
        let step = min(max(0, step), TourScene.count - 1)
        inTour = true
        tourStep = step
        window.title = "Lectern"
        hostField = nil
        classNameFields = []
        classMatchFields = []
        classFolders = []
        fastPopup = nil
        accuratePopup = nil
        levelButtons = []
        modelBlurb = nil
        tourStage?.stop()
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let stage = TourStage()
        stage.picture = tourCopy(step).picture
        stage.translatesAutoresizingMaskIntoConstraints = false
        body.addArrangedSubview(stage)

        let copy = tourCopy(step)
        body.addArrangedSubview(heading(copy.title))
        let detail = wrap(copy.detail)
        detail.translatesAutoresizingMaskIntoConstraints = false
        body.addArrangedSubview(detail)

        let dots = TourDots()
        dots.index = step
        dots.onPick = { [weak self] i in self?.showTour(i) }
        dots.translatesAutoresizingMaskIntoConstraints = false
        body.addArrangedSubview(dots)
        NSLayoutConstraint.activate([
            stage.widthAnchor.constraint(equalTo: body.widthAnchor),
            stage.heightAnchor.constraint(equalToConstant: 252),
            detail.heightAnchor.constraint(greaterThanOrEqualToConstant: 68),
            dots.widthAnchor.constraint(equalTo: body.widthAnchor),
            dots.heightAnchor.constraint(equalToConstant: 28),
        ])
        tourStage = stage
        glassify(body)
        refreshFooter()
        fit()
        if playing { stage.play(scene: step) } else { stage.seek(scene: step, to: progress) }
    }

    @objc private func skipToChoices() {
        showPage(flow.first ?? OnboardPage.save)
    }

    @objc private func goBack() {
        if didFinish { return }
        if inTour {
            if tourStep == 0 { window.close() } else { showTour(tourStep - 1) }
            return
        }
        commitFields()
        if step == 0 { window.close(); return }
        showPage(flow[step - 1])
    }

    @objc private func goNext() {
        if didFinish { window.close(); return }
        if inTour {
            if tourStep < TourScene.count - 1 { showTour(tourStep + 1) } else { showPage(OnboardPage.save) }
            return
        }
        commitFields()
        guard canContinue() else { return }
        if step < flow.count - 1 {
            showPage(flow[step + 1])
            return
        }
        if applying { return }
        applying = true
        let notes = onFinish(setup)
        applying = false
        // Nothing to say: close. The tour already showed how it works.
        if notes.isEmpty { window.close() } else { showDone(notes) }
    }
}

// MARK: self-test

func runOnboardingSelftest(_ out: URL) {
    let fm = FileManager.default
    try? fm.createDirectory(at: out, withIntermediateDirectories: true)
    func fail(_ msg: String) {
        try? "FAILED: \(msg)\n".write(to: out.appendingPathComponent("FAILED"), atomically: true, encoding: .utf8)
    }
    guard env["LAUNCH_AGENTS_DIR"] != nil, env["SETUP_FILE"] != nil, env["MODEL_CONFIG"] != nil else {
        fail("LAUNCH_AGENTS_DIR, SETUP_FILE and MODEL_CONFIG are required")
        return
    }
    let fixture = """
    # Rotational kinematics
    - moment of inertia
    - parallel axis theorem
    epsilon-delta
    Jourawski
    Introduction to the course
    PHYS110
    the and of
    """
    let terms = courseTerms(in: fixture)
    try? terms.joined(separator: "\n").write(to: out.appendingPathComponent("terms.txt"), atomically: true, encoding: .utf8)

    let window = OnboardingWindow()
    var pages = ""
    for i in 0..<OnboardPage.count {
        window.showPage(i)
        pages += "--- page \(i)\n\(window.plainText())\n"
        if i == OnboardPage.save { window.dumpImage(out.appendingPathComponent("save.png")) }
        if i == OnboardPage.models { window.dumpImage(out.appendingPathComponent("models.png")) }
        if i == OnboardPage.wake { window.dumpImage(out.appendingPathComponent("wake.png")) }
        if i == OnboardPage.claude { window.dumpImage(out.appendingPathComponent("claude.png")) }
    }
    try? pages.write(to: out.appendingPathComponent("pages.txt"), atomically: true, encoding: .utf8)
    window.dumpTour(out)

    // A folder chosen in iCloud Drive: kept when it is in iCloud Drive, the default when it is not,
    // a Meetings folder when it is iCloud Drive itself.
    let cloud = iCloudDriveRoot()
    func cloudDir(_ dir: String) -> String {
        var s = Setup()
        s.save = "icloud"
        s.meetingsDir = dir
        return iCloudDisplayPath(resolvedMeetingsDirectory(s))
    }
    let icloudLines = [
        "custom: " + cloudDir(cloud.appendingPathComponent("School/Lectures").path),
        "outside: " + cloudDir(out.appendingPathComponent("elsewhere").path),
        "empty: " + cloudDir(""),
        "root: " + iCloudDisplayPath(iCloudSaveFolder(cloud)),
        "app: " + shortHomePath(iCloudSaveFolder(home.appendingPathComponent("Library/Mobile Documents/iCloud~md~obsidian/Documents"))),
        "review: " + reviewText({ var s = Setup(); s.save = "icloud"; s.meetingsDir = cloud.appendingPathComponent("School").path; return s }()).components(separatedBy: "\n")[0],
    ]
    try? icloudLines.joined(separator: "\n").write(to: out.appendingPathComponent("icloud.txt"), atomically: true, encoding: .utf8)

    let course = out.appendingPathComponent("course")
    try? fm.createDirectory(at: course, withIntermediateDirectories: true)
    try? fixture.write(to: course.appendingPathComponent("syllabus.txt"), atomically: true, encoding: .utf8)

    var sample = Setup()
    sample.completed = true
    sample.save = "folder"
    sample.meetingsDir = out.appendingPathComponent("meetings").path
    sample.sources = ["mac", "files"]
    sample.fastModel = "cohere-nano"
    sample.accurateModel = "cohere2"
    sample.schedule = "calendar"
    sample.useWordBank = true
    sample.classes = [SetupClass(name: "Physics", match: "PHYS110, Physics", folder: course.path)]
    sample.appearance = "app"
    sample.when = "plugged"
    sample.overnight = "leave"
    sample.host = "lab@gpu"
    sample.claudeSort = true
    sample.claudeNotes = false
    sample.advanced = ["DIARIZER": "nemotron", "STUCK_MINUTES": "200"]
    try? reviewText(sample).write(to: out.appendingPathComponent("review.txt"), atomically: true, encoding: .utf8)
    window.setup = sample
    window.showPage(OnboardPage.review)
    window.dumpImage(out.appendingPathComponent("review.png"))

    var skip = Setup()
    skip.overnight = "skip"
    skip.host = ""
    skip.when = "soon"
    skip.save = "local"
    if let data = try? JSONEncoder().encode(pipelineChoices(skip)) {
        try? data.write(to: out.appendingPathComponent("skip.json"))
    }
    var offHost = Setup()
    offHost.accurateModel = "off"
    offHost.host = "lab@gpu"
    offHost.save = "local"
    if let data = try? JSONEncoder().encode(pipelineChoices(offHost)) {
        try? data.write(to: out.appendingPathComponent("offhost.json"))
    }

    func stub(_ suffix: String, envVars: [String: String], watch: String? = nil) {
        var root: [String: Any] = [
            "Label": "com.\(NSUserName()).\(suffix)",
            "EnvironmentVariables": envVars,
        ]
        if let watch { root["WatchPaths"] = [watch] }
        let plist = launchAgentsDir.appendingPathComponent("com.\(NSUserName()).\(suffix).plist")
        try? fm.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
        (root as NSDictionary).write(to: plist, atomically: true)
    }
    stub("meeting-transcriber", envVars: ["DIARIZER": "pyannote"], watch: "/tmp/old-inbox")
    stub("meeting-transcriber.nightly", envVars: ["ACCURATE_HOST": "old@host", "NIGHT_START": "1", "NIGHT_END": "7"])
    stub("meeting-transcriber.watchdog", envVars: ["STUCK_MINUTES": "120"])

    let choices = pipelineChoices(sample)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? enc.encode(choices) {
        try? data.write(to: out.appendingPathComponent("expect.json"))
    }
    let notes = applySetup(sample, attemptWake: false)
    try? notes.joined(separator: "\n").write(to: out.appendingPathComponent("apply.txt"), atomically: true, encoding: .utf8)
}

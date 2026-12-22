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
    static let models = 8, wake = 9, download = 10
    static let count = 11
    /// Set up…, and the first launch after the tour: one question per page, then the downloads.
    static func setupFlow(accurateOff: Bool) -> [Int] {
        accurateOff ? [save, models, download] : [save, models, wake, download]
    }
    /// More settings…: everything else, then a summary. Lectern is always the Dock app with a menu bar.
    static let moreFlow = [schedule, words, when, host, overnight, claude, review]
    static func isSetup(_ page: Int) -> Bool { page == save || page == models || page == wake || page == download }
}

enum SetupDownloadState: String {
    case waiting, working, ready, failed, skipped
}

struct SetupDownloadItem {
    var id: String
    var title: String
    var detail: String
    var state: SetupDownloadState
    /// Catalog disk_mb, or a size parsed from the model list when that is all we have.
    var sizeMB: Int? = nil
    /// Bytes already on disk for this item, when a download is in flight.
    var bytes: Int64 = 0
    /// The file or package currently being fetched, if known.
    var currentFile: String = ""
}

struct SetupDownloadStatus {
    var items: [SetupDownloadItem]
    var ready: Bool
    var failed: Bool
    var working: Bool
    var summary: String

    static let testReady = SetupDownloadStatus(
        items: [
            SetupDownloadItem(id: "runtime", title: "Python and ffmpeg", detail: "Private tools for transcription", state: .ready),
            SetupDownloadItem(id: "draft", title: "Draft model", detail: "Cohere Transcribe 2.0 Nano", state: .ready),
            SetupDownloadItem(id: "speakers", title: "Speaker labels", detail: "Pyannote", state: .ready),
            SetupDownloadItem(id: "accurate-tools", title: "Accurate pass tools", detail: "mlx-audio for the overnight reread", state: .ready),
            SetupDownloadItem(id: "accurate", title: "Accurate model", detail: "Cohere Transcribe 2.0", state: .ready),
        ],
        ready: true, failed: false, working: false,
        summary: "Everything Lectern needs is on this Mac.")
}

func formatDownloadBytes(_ n: Int64) -> String {
    if n < 1000 { return "\(n) B" }
    if n < 1_000_000 {
        let kb = Double(n) / 1000
        return kb >= 10 ? String(format: "%.0f KB", kb) : String(format: "%.1f KB", kb)
    }
    if n < 1_000_000_000 {
        let mb = Double(n) / 1_000_000
        return mb >= 10 ? String(format: "%.0f MB", mb) : String(format: "%.1f MB", mb)
    }
    return String(format: "%.1f GB", Double(n) / 1_000_000_000)
}

func formatDiskMB(_ mb: Int) -> String {
    if mb >= 1000 {
        let gb = Double(mb) / 1000
        if abs(gb - gb.rounded()) < 0.05 { return "\(Int(gb.rounded())) GB" }
        return String(format: "%.1f GB", gb)
    }
    return "\(mb) MB"
}

func sizeMBFromLabel(_ text: String) -> Int? {
    let pattern = #"~?\s*([0-9]+(?:\.[0-9]+)?)\s*(GB|MB)"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
    let range = NSRange(text.startIndex..., in: text)
    guard let match = regex.firstMatch(in: text, range: range),
          let valueRange = Range(match.range(at: 1), in: text),
          let unitRange = Range(match.range(at: 2), in: text),
          let value = Double(text[valueRange]) else { return nil }
    let unit = text[unitRange].uppercased()
    return unit == "GB" ? Int((value * 1000).rounded()) : Int(value.rounded())
}

/// A determinate installer bar. Drawn in draw(_:) so the self-test pictures show it.
final class DownloadProgressBar: NSView {
    var progress: Double = 0 {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 8) }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
        NSColor.labelColor.withAlphaComponent(0.10).setFill()
        track.fill()
        let clamped = min(1, max(0, progress))
        guard clamped > 0 else { return }
        let width = max(bounds.height, bounds.width * CGFloat(clamped))
        let fill = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: bounds.height), xRadius: 4, yRadius: 4)
        lecternAmber.setFill()
        fill.fill()
    }
}

// More settings… draws its radio buttons and checkboxes in the same amber as Set up….

private func setupChoiceRadio(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
    SetupRadioButton(title: title, target: target, action: action)
}

private func setupChoiceCheck(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
    SetupCheckButton(title: title, target: target, action: action)
}

private class SetupGlyphButton: NSButton {
    override init(frame frameRect: NSRect) { super.init(frame: frameRect) }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    convenience init(title: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        imagePosition = .imageLeading
        setButtonType(glyphButtonType)
        font = .systemFont(ofSize: 13, weight: .medium)
    }

    var glyphButtonType: NSButton.ButtonType { .radio }

    override var title: String {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }
    override var state: NSControl.StateValue {
        didSet { needsDisplay = true }
    }
    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }
    override var font: NSFont? {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize {
        let face = font ?? .systemFont(ofSize: 13, weight: .medium)
        let text = (title as NSString).size(withAttributes: [.font: face])
        return NSSize(width: 22 + ceil(text.width), height: max(18, ceil(text.height)))
    }

    override func draw(_ dirtyRect: NSRect) {
        let side: CGFloat = 16
        let box = NSRect(x: 0.5, y: (bounds.height - side) / 2, width: side, height: side)
        drawGlyph(in: box)
        let face = font ?? .systemFont(ofSize: 13, weight: .medium)
        let color = NSColor.labelColor.withAlphaComponent(isEnabled ? 1 : 0.45)
        let attrs: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: color]
        let text = title as NSString
        let size = text.size(withAttributes: attrs)
        text.draw(at: NSPoint(x: 22, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }

    func drawGlyph(in box: NSRect) {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: -2, dy: -1), xRadius: 4, yRadius: 4).fill()
    }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: -2, dy: -1) }
}

private final class SetupRadioButton: SetupGlyphButton {
    override var glyphButtonType: NSButton.ButtonType { .radio }

    override func drawGlyph(in box: NSRect) {
        if state == .on {
            lecternAmber.withAlphaComponent(isEnabled ? 1 : 0.45).setFill()
            NSBezierPath(ovalIn: box).fill()
            let p = NSBezierPath()
            p.move(to: NSPoint(x: box.minX + box.width * 0.24, y: box.minY + box.height * 0.50))
            p.line(to: NSPoint(x: box.minX + box.width * 0.42, y: box.minY + box.height * 0.70))
            p.line(to: NSPoint(x: box.minX + box.width * 0.76, y: box.minY + box.height * 0.32))
            p.lineWidth = 1.8
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            lecternAmberInk.withAlphaComponent(isEnabled ? 1 : 0.45).setStroke()
            p.stroke()
        } else {
            NSColor.secondaryLabelColor.withAlphaComponent(isEnabled ? 1 : 0.45).setStroke()
            let ring = NSBezierPath(ovalIn: box.insetBy(dx: 0.7, dy: 0.7))
            ring.lineWidth = 1.2
            ring.stroke()
        }
    }
}

private final class SetupCheckButton: SetupGlyphButton {
    override var glyphButtonType: NSButton.ButtonType { .switch }

    override func drawGlyph(in box: NSRect) {
        let rounded = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        if state == .on {
            lecternAmber.withAlphaComponent(isEnabled ? 1 : 0.45).setFill()
            rounded.fill()
            let p = NSBezierPath()
            p.move(to: NSPoint(x: box.minX + box.width * 0.22, y: box.minY + box.height * 0.50))
            p.line(to: NSPoint(x: box.minX + box.width * 0.42, y: box.minY + box.height * 0.70))
            p.line(to: NSPoint(x: box.minX + box.width * 0.78, y: box.minY + box.height * 0.30))
            p.lineWidth = 1.8
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            lecternAmberInk.withAlphaComponent(isEnabled ? 1 : 0.45).setStroke()
            p.stroke()
        } else {
            NSColor.secondaryLabelColor.withAlphaComponent(isEnabled ? 1 : 0.45).setStroke()
            rounded.lineWidth = 1.2
            rounded.stroke()
        }
    }
}

/// Capsule primary action in the tour amber.
private final class SetupPrimaryButton: NSButton {
    override init(frame frameRect: NSRect) { super.init(frame: frameRect) }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    convenience init(title: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        font = .systemFont(ofSize: 13, weight: .semibold)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    override var title: String {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }
    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }
    override var isHighlighted: Bool {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize {
        let face = font ?? .systemFont(ofSize: 13, weight: .semibold)
        let text = (title as NSString).size(withAttributes: [.font: face])
        return NSSize(width: ceil(text.width) + 28, height: 28)
    }

    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor
        if !isEnabled {
            fill = lecternAmber.withAlphaComponent(0.38)
        } else if isHighlighted {
            fill = lecternAmber.blended(withFraction: 0.12, of: .black) ?? lecternAmber
        } else {
            fill = lecternAmber
        }
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let face = font ?? .systemFont(ofSize: 13, weight: .semibold)
        let color = lecternAmberInk.withAlphaComponent(isEnabled ? 1 : 0.55)
        let attrs: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: color]
        let text = title as NSString
        let size = text.size(withAttributes: attrs)
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
    override var focusRingMaskBounds: NSRect { bounds }
}

func catalogDownloadSizeMB(id: String, fast: String, accurate: String) -> Int? {
    let catalog = loadModelCatalog()
    switch id {
    case "draft":
        let model = fast.isEmpty ? (catalog?.defaultFast ?? "cohere-nano") : fast
        if let mb = catalog?.fast.first(where: { $0.id == model })?.diskMB { return mb }
        return catalog?.fast.first(where: { $0.id == model }).flatMap { sizeMBFromLabel($0.menu) ?? sizeMBFromLabel($0.blurb) }
    case "accurate":
        let model = accurate.isEmpty ? (catalog?.defaultAccurate ?? "cohere2") : accurate
        guard model != "off" else { return nil }
        if let mb = catalog?.accurate.first(where: { $0.id == model })?.diskMB { return mb }
        return catalog?.accurate.first(where: { $0.id == model }).flatMap { sizeMBFromLabel($0.menu) ?? sizeMBFromLabel($0.blurb) }
    default:
        return nil
    }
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
    FileManager.default.fileExists(atPath: work.appendingPathComponent("classes.json").path) || recordingsOnDisk()
}

/// Something was recorded, dropped in, or transcribed. A calendar that was read does not count, and
/// neither does index.json: the pipeline writes that catalog on its first run, over an empty Inbox.
func recordingsOnDisk(_ root: URL = meetingsDir) -> Bool {
    ["Transcripts", "Processed", "Inbox"].contains { name in
        let items = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(name).path)) ?? []
        return items.contains { !$0.hasPrefix(".") && $0 != "index.json" }
    }
}

/// Setup was closed with Not now, nothing in it was answered, and Lectern has been used since. Then it
/// counts as set up, or the window would open at every login. Answers already given are never replaced.
func skippedSetupInUse(_ s: Setup, root: URL = meetingsDir) -> Bool {
    s == Setup() && recordingsOnDisk(root)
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
    private let bodyScroll = NSScrollView()
    private var bodyScrollHeight: NSLayoutConstraint!
    private let back = NSButton(title: "Back", target: nil, action: nil)
    private let skipButton = NSButton(title: "Skip", target: nil, action: nil)
    private let nextButton = SetupPrimaryButton(title: "Continue", target: nil, action: nil)
    private let pageLabel = NSTextField(labelWithString: "")
    private let setupDots = TourDots()
    private let width: CGFloat = 560
    var setup = Setup()
    var onFinish: (Setup) -> [String] = { _ in [] }
    var onPrepareDownloads: (Setup) -> Void = { _ in }
    /// The window closed, with Start or without it.
    var onClosed: () -> Void = {}
    var readDownloadStatus: (Setup) -> SetupDownloadStatus = { _ in .testReady }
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
    private var downloadTimer: Timer?
    private var downloadStatus = SetupDownloadStatus.testReady
    private var downloadCard: CardView?
    private var downloadCurrent: NSTextField?
    private var downloadSummary: NSTextField?
    private var downloadBar: DownloadProgressBar?
    private var downloadRetry: NSButton?

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Set up Lectern"
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true   // each page replaces the views, so Tab must find the new ones
        window.delegate = self
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 16, right: 24)
        root.translatesAutoresizingMaskIntoConstraints = false
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 12
        body.translatesAutoresizingMaskIntoConstraints = false
        bodyScroll.translatesAutoresizingMaskIntoConstraints = false
        bodyScroll.drawsBackground = false
        bodyScroll.borderType = .noBorder
        bodyScroll.hasVerticalScroller = true
        bodyScroll.hasHorizontalScroller = false
        bodyScroll.autohidesScrollers = true
        bodyScroll.automaticallyAdjustsContentInsets = false
        let clip = NSClipView()
        clip.drawsBackground = false
        bodyScroll.contentView = clip
        bodyScroll.documentView = body
        bodyScrollHeight = bodyScroll.heightAnchor.constraint(equalToConstant: 360)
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
        root.addArrangedSubview(bodyScroll)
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
            bodyScroll.widthAnchor.constraint(equalToConstant: width - 48),
            bodyScrollHeight,
            body.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            body.topAnchor.constraint(equalTo: clip.topAnchor),
            body.widthAnchor.constraint(equalTo: clip.widthAnchor),
            line.widthAnchor.constraint(equalToConstant: width - 48),
            footer.widthAnchor.constraint(equalToConstant: width - 48),
        ])
        glassify(footer, primary: nextButton)
        setupDots.interactive = false
        setupDots.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            setupDots.widthAnchor.constraint(equalToConstant: width - 48),
            setupDots.heightAnchor.constraint(equalToConstant: 28),
        ])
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
        stopDownloadTimer()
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
        downloadCard = nil
        downloadCurrent = nil
        downloadSummary = nil
        downloadBar = nil
        downloadRetry = nil
        prepare(page)
        // A pick rebuilds the cards. Someone using the keyboard stays on the card they chose.
        let onCard = window.firstResponder is ClickRow
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        fillPage(page)
        applySetupChrome(OnboardPage.isSetup(page))
        glassify(body)
        refreshFooter()
        fit()
        scrollToTop()
        if onCard, let card = chosenCard(in: body) { window.makeFirstResponder(card) }
    }

    private func chosenCard(in view: NSView) -> ClickRow? {
        if let row = view as? ClickRow, row.chosen == true { return row }
        return view.subviews.lazy.compactMap { self.chosenCard(in: $0) }.first
    }

    private func scrollToTop() {
        bodyScroll.contentView.scroll(to: .zero)
        bodyScroll.reflectScrolledClipView(bodyScroll.contentView)
    }

    private func prepare(_ n: Int) {
        if n == OnboardPage.models {
            let saved = savedModelChoice()
            if let catalog = loadModelCatalog() {
                let rec = recommendedPair(catalog, host: setup.host)
                if setup.fastModel.isEmpty { setup.fastModel = saved?.fast ?? rec.fast }
                if setup.accurateModel.isEmpty { setup.accurateModel = saved?.accurate ?? rec.accurate }
                if setup.modelLevel.isEmpty { setup.modelLevel = saved?.level ?? "" }
                if setup.modelLevel.isEmpty {
                    let matches = catalog.levels.filter { $0.fast == setup.fastModel && $0.accurate == setup.accurateModel }
                    if let mac = thisMacLevelId(catalog.levels), matches.contains(where: { $0.id == mac }) {
                        setup.modelLevel = mac
                    } else {
                        setup.modelLevel = matches.first?.id ?? rec.level
                    }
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

    private func fit(expand: Bool = false) {
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let maxH = expand ? CGFloat.greatestFiniteMagnitude : screen - 48
        body.layoutSubtreeIfNeeded()
        let bodyH = max(body.fittingSize.height, 1)
        let chrome = root.fittingSize.height - bodyScrollHeight.constant
        // Set up… keeps one height from page to page.
        let floor: CGFloat = (!inTour && OnboardPage.isSetup(page)) || didFinish ? 500 : 360
        let height = min(maxH, max(floor, chrome + bodyH))
        let scroll = max(240, min(bodyH, height - chrome))
        // The download page asks twice a second. Nothing moves unless the page really changed.
        guard abs(scroll - bodyScrollHeight.constant) > 0.5
                || abs((window.contentView?.frame.height ?? 0) - height) > 0.5 else { return }
        bodyScrollHeight.constant = scroll
        window.setContentSize(NSSize(width: width, height: height))
        window.layoutIfNeeded()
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
        refreshSetupDots()
    }

    /// Setup uses the tour dots as the stepper. The footer count stays as a caption.
    private func refreshSetupDots() {
        guard setupDots.superview != nil else { return }
        setupDots.count = max(flow.count, 1)
        setupDots.index = didFinish ? max(flow.count - 1, 0) : min(step, setupDots.count - 1)
    }

    /// Taller, quieter chrome on Set up… pages. The tour keeps the window as it was.
    private func applySetupChrome(_ on: Bool) {
        if on {
            root.spacing = 16
            root.edgeInsets = NSEdgeInsets(top: 28, left: 24, bottom: 20, right: 24)
            body.spacing = 14
            if setupDots.superview == nil {
                root.insertArrangedSubview(setupDots, at: 1)
            }
        } else {
            root.spacing = 14
            root.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 16, right: 24)
            body.spacing = 12
            setupDots.removeFromSuperview()
        }
    }

    private func lecternIconImage() -> NSImage? {
        if let url = Bundle.main.url(forResource: "Lectern", withExtension: "icns"),
           let bundled = NSImage(contentsOf: url) {
            if let live = NSApp.applicationIconImage, live.size.width > 1 { return live }
            return bundled
        }
        return NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)
    }

    private func setupWelcomeIcon() -> NSView {
        let view = NSImageView()
        view.image = lecternIconImage()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 72),
            view.heightAnchor.constraint(equalToConstant: 72),
        ])
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel("Lectern")
        return view
    }

    private func canContinue() -> Bool {
        if didFinish { return true }
        switch page {
        case OnboardPage.save:
            if setup.save == "icloud" && !iCloudDriveOn() { return false }
            if setup.save == "folder" && setup.meetingsDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        case OnboardPage.host:
            if hostOn && !validHost(hostField?.stringValue ?? setup.host) { return false }
        case OnboardPage.download:
            return downloadStatus.ready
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

    func dumpImage(_ url: URL) {
        fit(expand: true)
        dumpWindowImage(window, url)
        fit()
    }

    func windowWillClose(_ notification: Notification) {
        tourStage?.stop()
        stopDownloadTimer()
        onClosed()
    }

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
    let view = window.contentView!
    let looks = (window.appearance, view.appearance)
    defer { (window.appearance, view.appearance) = looks }
    window.appearance = aqua
    view.appearance = aqua
    window.layoutIfNeeded()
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
        let b = setupChoiceRadio(title, target: self, action: action)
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
        case OnboardPage.download: fillDownloadPage()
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
        body.addArrangedSubview(setupWelcomeIcon())
        body.addArrangedSubview(heading("Where should recordings go?"))
        body.addArrangedSubview(wrap("Recordings and transcripts go in the folder you pick.", size: 12, color: .secondaryLabelColor))
        fillSave()
    }

    private func fillModelsPage() {
        body.addArrangedSubview(heading("Which model?"))
        fillModels()
    }

    private func fillWakePage() {
        body.addArrangedSubview(heading("Would you like this Mac to wake at 1:30?"))
        fillWake()
    }

    /// Last Set up… page: fetch Python, ffmpeg, and the models before Start.
    private func fillDownloadPage() {
        body.addArrangedSubview(heading("Downloading what Lectern needs"))
        body.addArrangedSubview(wrap("These files stay on this Mac. Start waits until they are ready."))
        let testCopy = env["LAUNCH_AGENTS_DIR"] != nil
        if testCopy {
            downloadStatus = .testReady
        } else {
            onPrepareDownloads(setup)
            downloadStatus = readDownloadStatus(setup)
        }
        let current = wrappingLabel(downloadCurrentLine(downloadStatus), size: 13, weight: .medium)
        current.preferredMaxLayoutWidth = width - 48
        current.widthAnchor.constraint(equalToConstant: width - 48).isActive = true
        downloadCurrent = current
        body.addArrangedSubview(current)
        let bar = DownloadProgressBar()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(equalToConstant: width - 48).isActive = true
        bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
        downloadBar = bar
        body.addArrangedSubview(bar)
        let summary = wrap(downloadStatus.summary, size: 12, color: .secondaryLabelColor)
        downloadSummary = summary
        body.addArrangedSubview(summary)
        let card = CardView()
        card.widthAnchor.constraint(equalToConstant: width - 48).isActive = true
        downloadCard = card
        body.addArrangedSubview(card)
        let retry = NSButton(title: "Try again", target: self, action: #selector(retryDownloads))
        retry.isHidden = !downloadStatus.failed
        downloadRetry = retry
        body.addArrangedSubview(retry)
        applyDownloadStatus(downloadStatus)
        if !testCopy { startDownloadTimer() }
    }

    private func downloadStateLabel(_ item: SetupDownloadItem) -> String {
        switch item.state {
        case .waiting: return "Waiting"
        case .working: return downloadWorkingLabel(item)
        case .ready: return "Ready"
        case .failed: return "Failed"
        case .skipped: return "Not needed"
        }
    }

    private func downloadWorkingLabel(_ item: SetupDownloadItem) -> String {
        if let mb = item.sizeMB, mb > 0, item.bytes > 0 {
            return "\(formatDownloadBytes(item.bytes)) of \(formatDiskMB(mb))"
        }
        if item.bytes > 0 { return formatDownloadBytes(item.bytes) }
        if !item.currentFile.isEmpty { return item.currentFile }
        return "Downloading"
    }

    private func downloadStateColor(_ state: SetupDownloadState) -> NSColor {
        switch state {
        case .ready: return .systemGreen
        case .failed: return .systemRed
        case .working: return .labelColor
        default: return .secondaryLabelColor
        }
    }

    private func downloadCurrentLine(_ status: SetupDownloadStatus) -> String {
        if status.ready { return status.summary }
        if status.failed { return "A download did not finish" }
        let active = status.items.filter { $0.state == .working }
        if active.count == 1, let item = active.first {
            if !item.currentFile.isEmpty { return "Downloading \(item.currentFile)" }
            if !item.detail.isEmpty { return "Downloading \(item.title): \(item.detail)" }
            return "Downloading \(item.title)"
        }
        if active.count > 1 {
            return "Downloading \(active.map(\.title).joined(separator: " and "))"
        }
        return status.summary
    }

    private func downloadSizeText(_ item: SetupDownloadItem) -> String {
        if let mb = item.sizeMB ?? catalogDownloadSizeMB(id: item.id, fast: setup.fastModel, accurate: setup.accurateModel) {
            return formatDiskMB(mb)
        }
        if item.state == .ready, item.bytes > 0 {
            return formatDownloadBytes(item.bytes)
        }
        return ""
    }

    private func downloadIcon(_ item: SetupDownloadItem, complete: Bool) -> IconTile {
        if complete && item.state != .skipped {
            return IconTile("checkmark.circle.fill", color: .systemGreen)
        }
        let symbol: String
        switch item.id {
        case "runtime": symbol = "shippingbox.fill"
        case "draft": symbol = "hare.fill"
        case "speakers": symbol = "person.2.fill"
        case "accurate-tools": symbol = "wrench.and.screwdriver.fill"
        default: symbol = "sparkles"
        }
        let color: NSColor
        switch item.state {
        case .ready: color = .systemGreen
        case .failed: color = .systemRed
        case .working:
            switch item.id {
            case "runtime": color = .systemBlue
            case "draft": color = .systemTeal
            case "speakers": color = .systemIndigo
            case "accurate-tools": color = .systemGray
            default: color = .systemPurple
            }
        default: color = .systemGray
        }
        return IconTile(symbol, color: color)
    }

    private func downloadRowSubtitle(_ item: SetupDownloadItem, complete: Bool) -> String {
        if item.state == .working, !item.currentFile.isEmpty, item.currentFile != item.detail,
           !item.detail.localizedCaseInsensitiveContains(item.currentFile) {
            return item.detail.isEmpty ? item.currentFile : "\(item.detail) · \(item.currentFile)"
        }
        if complete, item.state == .skipped { return item.detail }
        return item.detail
    }

    private func rebuildDownloadCard(_ status: SetupDownloadStatus) {
        guard let card = downloadCard else { return }
        card.removeAllRows()
        if status.ready {
            card.add(formRow("Everything Lectern needs is on this Mac",
                             subtitle: "Python, ffmpeg, and the models are in Lectern's folder.",
                             icon: IconTile("checkmark.seal.fill", color: .systemGreen)),
                     separatorInset: 48, minHeight: 52)
        }
        for item in status.items {
            var accessoryViews: [NSView] = []
            let size = downloadSizeText(item)
            if !size.isEmpty, item.state != .working { accessoryViews.append(valueLabel(size)) }
            if !status.ready {
                let state = label(downloadStateLabel(item), size: 12, color: downloadStateColor(item.state))
                state.alignment = .right
                accessoryViews.append(state)
            } else if item.state == .skipped {
                let state = label("Not needed", size: 12, color: .secondaryLabelColor)
                state.alignment = .right
                accessoryViews.append(state)
            }
            let accessory: NSView? = accessoryViews.isEmpty ? nil : (accessoryViews.count == 1 ? accessoryViews[0] : hstack(accessoryViews, spacing: 10))
            card.add(formRow(item.title, subtitle: downloadRowSubtitle(item, complete: status.ready),
                             icon: downloadIcon(item, complete: status.ready),
                             accessory: accessory, truncatesTitle: true),
                     separatorInset: 48, minHeight: 48)
        }
    }

    private func downloadOverallProgress(_ status: SetupDownloadStatus) -> Double {
        let required = status.items.filter { $0.state != .skipped }
        guard !required.isEmpty else { return 1 }
        var score = 0.0
        for item in required {
            switch item.state {
            case .ready: score += 1
            case .working:
                if let mb = item.sizeMB, mb > 0 {
                    score += min(0.99, Double(item.bytes) / (Double(mb) * 1_000_000))
                } else if item.bytes > 0 {
                    score += 0.2
                }
            default: break
            }
        }
        return min(1, score / Double(required.count))
    }

    private func applyDownloadStatus(_ status: SetupDownloadStatus) {
        downloadStatus = status
        downloadCurrent?.stringValue = downloadCurrentLine(status)
        downloadCurrent?.isHidden = status.ready
        if status.ready {
            downloadSummary?.stringValue = status.summary
        } else if status.failed {
            downloadSummary?.stringValue = status.summary
        } else if status.working {
            downloadSummary?.stringValue = "Keep Lectern open until this finishes."
        } else {
            downloadSummary?.stringValue = status.summary
        }
        downloadSummary?.isHidden = status.ready
        downloadRetry?.isHidden = !status.failed
        downloadBar?.isHidden = status.ready
        downloadBar?.progress = downloadOverallProgress(status)
        rebuildDownloadCard(status)
        refreshFooter()
    }

    private func startDownloadTimer() {
        stopDownloadTimer()
        downloadTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            self?.pollDownloads()
        }
        if let timer = downloadTimer { RunLoop.main.add(timer, forMode: .common) }
    }

    private func stopDownloadTimer() {
        downloadTimer?.invalidate()
        downloadTimer = nil
    }

    private func pollDownloads() {
        guard page == OnboardPage.download, !inTour, !didFinish else { return }
        var status = readDownloadStatus(setup)
        if !status.ready && !status.working && !status.failed {
            onPrepareDownloads(setup)
            status = readDownloadStatus(setup)
        }
        applyDownloadStatus(status)
        fit()
    }

    @objc private func retryDownloads() {
        onPrepareDownloads(setup)
        pollDownloads()
    }

    /// The accurate pass runs on this Mac between 1:00 and 7:00, and only on power. Ask once, here.
    private struct ChoiceRow {
        var title: String
        var detail: String
        var symbol: String
        var color: NSColor
        var on: Bool
        var enabled: Bool = true
        var click: () -> Void
    }

    private func choiceCheck(_ on: Bool) -> NSImageView {
        let v = NSImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: on ? "Selected" : nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        v.contentTintColor = lecternAmber
        v.isHidden = !on
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 16),
            v.heightAnchor.constraint(equalToConstant: 16),
        ])
        return v
    }

    private func addChoiceCard(_ rows: [ChoiceRow], extra: NSView? = nil) {
        let card = CardView()
        for row in rows {
            let form = formRow(row.title, subtitle: row.detail,
                               icon: IconTile(row.symbol, color: row.color),
                               accessory: choiceCheck(row.on),
                               titleWeight: .medium)
            if row.enabled {
                let choice = clickableRow(form, click: row.click)
                (choice as? ClickRow)?.chosen = row.on
                card.add(choice, separatorInset: 48, minHeight: 48)
            } else {
                form.alphaValue = 0.5
                card.add(form, separatorInset: 48, minHeight: 48)
            }
        }
        if let extra {
            card.add(extra, separatorInset: 48, minHeight: 48)
        }
        body.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
    }

    private func fillWake() {
        guard setup.accurateModel != "off" else { return }
        body.addArrangedSubview(wrap("The accurate pass runs overnight, only while this Mac is plugged in. A sleeping Mac doesn't run it."))
        addChoiceCard([
            ChoiceRow(title: "Wake it at 1:30",
                      detail: "Every night, and only on power. macOS asks for your password. This replaces any other scheduled wake.",
                      symbol: "alarm.fill", color: lecternAmber,
                      on: setup.overnight == "wake",
                      click: { [weak self] in self?.applyOnboardWake(true) }),
            ChoiceRow(title: "Don't wake this Mac",
                      detail: "The pass runs if you leave the Mac awake and plugged in overnight.",
                      symbol: "moon.zzz.fill", color: .systemIndigo,
                      on: setup.overnight != "wake",
                      click: { [weak self] in self?.applyOnboardWake(false) }),
        ])
    }

    private func fillSave() {
        let icloudOn = iCloudDriveOn()
        var extra: NSView?
        if setup.save == "icloud" && icloudOn {
            extra = folderChoiceRow(iCloudDisplayPath(resolvedMeetingsDirectory(setup)), action: #selector(chooseICloudFolder))
        } else if setup.save == "folder" {
            extra = folderChoiceRow(setup.meetingsDir.isEmpty ? "No folder chosen yet." : shortHomePath(expandPath(setup.meetingsDir)),
                                    action: #selector(chooseSaveFolder))
        }
        addChoiceCard([
            ChoiceRow(title: "iCloud Drive",
                      detail: icloudOn
                        ? "Backed up by iCloud. Transcripts go in the same folder."
                        : "iCloud Drive is not turned on on this Mac.",
                      symbol: "icloud.fill", color: .systemBlue,
                      on: setup.save == "icloud", enabled: icloudOn,
                      click: { [weak self] in self?.applySave("icloud") }),
            ChoiceRow(title: "This Mac only", detail: "Documents/Lectern.",
                      symbol: "laptopcomputer", color: .systemGray,
                      on: setup.save == "local",
                      click: { [weak self] in self?.applySave("local") }),
            ChoiceRow(title: "Another folder", detail: "Dropbox, Google Drive, a disk, or any other folder.",
                      symbol: "folder.fill", color: lecternAmber,
                      on: setup.save == "folder",
                      click: { [weak self] in self?.applySave("folder") }),
        ], extra: extra)
    }

    private func folderChoiceRow(_ path: String, action: Selector) -> NSView {
        let pick = NSButton(title: "Choose folder…", target: self, action: action)
        return formRow("Folder", subtitle: path,
                       icon: IconTile("folder.fill", color: .systemBlue),
                       accessory: pick)
    }

    private func fillModels() {
        guard let catalog = loadModelCatalog() else {
            body.addArrangedSubview(wrap("The model list is missing (\(modelCatalogURL().path)). The pipeline will keep its current models."))
            return
        }
        let rec = recommendedPair(catalog, host: setup.host)
        body.addArrangedSubview(wrap("The highlighted model is recommended for this Mac."))
        addChoiceCard(setupModelRows(catalog: catalog, recommended: rec))
        body.addArrangedSubview(wrap("Parakeet, Qwen3-ASR, and the other models are on the Models page.", size: 12, color: .secondaryLabelColor))
    }

    /// Setup shows the model pairs, named by the models. The full catalog stays on Models.
    private func setupModelRows(catalog: ModelCatalog, recommended: RecommendedPair) -> [ChoiceRow] {
        var rows: [ChoiceRow] = []
        var seen = Set<String>()
        let pairs = catalog.levels.filter { $0.memoryGB != nil }.sorted { a, b in
            let aRec = a.fast == recommended.fast && a.accurate == recommended.accurate
            let bRec = b.fast == recommended.fast && b.accurate == recommended.accurate
            if aRec != bRec { return aRec }
            return (a.memoryGB ?? 0) < (b.memoryGB ?? 0)
        }
        for level in pairs {
            let key = "\(level.fast)|\(level.accurate)"
            if seen.contains(key) { continue }
            seen.insert(key)
            rows.append(setupPairRow(fast: level.fast, accurate: level.accurate, catalog: catalog,
                                     recommended: level.fast == recommended.fast && level.accurate == recommended.accurate))
        }
        let current = "\(setup.fastModel)|\(setup.accurateModel)"
        if setup.accurateModel != "off", !setup.fastModel.isEmpty, !seen.contains(current) {
            rows.append(setupPairRow(fast: setup.fastModel, accurate: setup.accurateModel, catalog: catalog, recommended: false))
        }
        let offOn = setup.accurateModel == "off"
        rows.append(ChoiceRow(title: "Off, keep the draft",
                              detail: "No overnight pass.",
                              symbol: "pause.circle.fill",
                              color: .systemGray,
                              on: offOn,
                              click: { [weak self] in self?.applyAccurateModel("off") }))
        return rows
    }

    private func setupPairRow(fast: String, accurate: String, catalog: ModelCatalog, recommended: Bool) -> ChoiceRow {
        let fastName = catalog.fast.first { $0.id == fast }?.name ?? fast
        let accName = catalog.accurate.first { $0.id == accurate }?.name ?? accurate
        let title = accName
        var bits: [String] = []
        if recommended { bits.append("Recommended for this Mac") }
        if fast == accurate {
            bits.append("Draft and accurate pass")
        } else {
            bits.append("\(fastName) draft, then this model overnight")
        }
        return ChoiceRow(title: title,
                         detail: bits.joined(separator: " · "),
                         symbol: recommended ? "star.fill" : "waveform",
                         color: recommended ? lecternAmber : .systemIndigo,
                         on: setup.fastModel == fast && setup.accurateModel == accurate,
                         click: { [weak self] in self?.applyModelPair(fast: fast, accurate: accurate) })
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
        let check = setupChoiceCheck("Make a word list from course files", target: self, action: #selector(toggleWords(_:)))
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
        let b = setupChoiceCheck(title, target: self, action: #selector(toggleClaude(_:)))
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
        stopDownloadTimer()
        didFinish = true
        setup.completed = true
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        body.addArrangedSubview(heading("Done"))
        let lines = notes.isEmpty ? ["Lectern will use these choices."] : notes
        for line in lines { body.addArrangedSubview(wrap(line)) }
        applySetupChrome(true)
        refreshFooter()
        fit()
        scrollToTop()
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

    private func applySave(_ value: String) {
        setup.save = value
        showPage(OnboardPage.save)
    }

    private func applyModelPair(fast: String, accurate: String) {
        setup.fastModel = fast
        setup.accurateModel = accurate
        setup.modelLevel = loadModelCatalog()?.levels.first { $0.fast == fast && $0.accurate == accurate }?.id ?? ""
        if OnboardPage.isSetup(flow.first ?? -1) {
            flow = OnboardPage.setupFlow(accurateOff: setup.accurateModel == "off")
        }
        showPage(OnboardPage.models)
    }

    private func applyAccurateModel(_ id: String) {
        setup.accurateModel = id
        setup.modelLevel = loadModelCatalog()?.levels.first { $0.fast == setup.fastModel && $0.accurate == setup.accurateModel }?.id ?? ""
        if OnboardPage.isSetup(flow.first ?? -1) {
            flow = OnboardPage.setupFlow(accurateOff: setup.accurateModel == "off")
        }
        showPage(OnboardPage.models)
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

    private func applyOnboardWake(_ wake: Bool) {
        setup.overnight = wake ? "wake" : "leave"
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
        stopDownloadTimer()
        applySetupChrome(false)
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
            if page == OnboardPage.models || page == OnboardPage.wake { onPrepareDownloads(setup) }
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
        if i == OnboardPage.download { window.dumpImage(out.appendingPathComponent("download.png")) }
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

    // An unfinished setup at the next launch: skipped or answered, with an empty library, only the
    // catalog the pipeline writes, and a recording.
    let library = out.appendingPathComponent("library")
    var answered = Setup()
    answered.save = "local"
    answered.accurateModel = "off"
    func launch(_ label: String) -> String {
        "\(label): skipped \(skippedSetupInUse(Setup(), root: library) ? "in use" : "asks"), answered \(skippedSetupInUse(answered, root: library) ? "in use" : "asks")"
    }
    var launches = [launch("empty")]
    try? fm.createDirectory(at: library.appendingPathComponent("Transcripts"), withIntermediateDirectories: true)
    try? "{}".write(to: library.appendingPathComponent("Transcripts/index.json"), atomically: true, encoding: .utf8)
    launches.append(launch("catalog"))
    try? fm.createDirectory(at: library.appendingPathComponent("Processed"), withIntermediateDirectories: true)
    try? "audio".write(to: library.appendingPathComponent("Processed/2026-11-04 14.10 Physics.m4a"), atomically: true, encoding: .utf8)
    launches.append(launch("recording"))
    try? launches.joined(separator: "\n").write(to: out.appendingPathComponent("launch.txt"), atomically: true, encoding: .utf8)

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

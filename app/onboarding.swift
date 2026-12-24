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
    var notNow: Bool? = false   // the first questions were closed without an answer. nil: version 0.0.18 or older wrote the file
    var save = "icloud"         // icloud | local | folder
    var meetingsDir = ""
    var folderOpen: Bool? = nil // something was recorded before anyone said where: meetingsDir is where that is, and the question stays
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
    /// so the agents keep whatever they have (an install from before these keys: off).
    var claudeSort: Bool? = nil
    var claudeNotes: Bool? = nil
    /// Advanced settings…: environment variables set on top of the defaults (see advancedKnobs).
    var advanced: [String: String] = [:]

    private enum CodingKeys: String, CodingKey {
        case completed, save, meetingsDir, sources, fastModel, accurateModel, modelLevel
        case schedule, useWordBank, classes, appearance, when, overnight, host
        case claudeSort, claudeNotes, advanced, notNow, folderOpen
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
        notNow = try c.decodeIfPresent(Bool.self, forKey: .notNow)
        folderOpen = try c.decodeIfPresent(Bool.self, forKey: .folderOpen)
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
        try c.encodeIfPresent(notNow, forKey: .notNow)
        try c.encodeIfPresent(folderOpen, forKey: .folderOpen)
    }
}

enum OnboardPage {
    static let save = 0, schedule = 1, words = 2, when = 3
    static let host = 4, overnight = 5, claude = 6, review = 7
    static let models = 8
    static let count = 9
    /// Set up…, and a new Mac before the walkthrough: one question per page.
    static let setupFlow = [save, models]
    /// More settings…: everything else, then a summary. Lectern is always the Dock app with a menu bar.
    static let moreFlow = [schedule, words, when, host, overnight, claude, review]
    static func isSetup(_ page: Int) -> Bool { page == save || page == models }
}

/// How far the downloads are, for the line under the walkthrough.
struct SetupDownloads {
    var part = DownloadPart()
    var ready = false           // everything is here
    var draftsReady = false     // a recording can become a transcript
    var failed = false
    var held = false            // it waits for another network than this hotspot
    var line: String? = nil     // what is on its way, or what stopped it
}

/// A timetable that was dropped on the walkthrough.
struct SetupTimetable {
    var classes: [String]
    var hasDates: Bool          // an .ics file says when classes start. A picture of a week doesn't.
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

/// A determinate bar. Drawn in draw(_:) so the self-test pictures show it.
final class DownloadProgressBar: NSView {
    var progress: Double = 0 {
        didSet { if progress != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 4) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .progressIndicator }
    override func accessibilityLabel() -> String? { "Download" }
    override func accessibilityMinValue() -> Any? { 0 }
    override func accessibilityMaxValue() -> Any? { 100 }
    override func accessibilityValue() -> Any? { Int(progress * 100) }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        guard progress > 0 else { return }
        let width = max(bounds.height, bounds.width * CGFloat(min(1, progress)))
        lecternAmber.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: bounds.height), xRadius: radius, yRadius: radius).fill()
    }
}

/// Under the walkthrough on a new Mac: what works already, and what is still on its way.
private final class DownloadStrip: NSView {
    let retry = NSButton(title: "Try again", target: nil, action: nil)
    private let icon = NSImageView()
    private let now = label("", size: 12, weight: .medium)
    private let next = NSTextField(wrappingLabelWithString: "")
    private let bar = DownloadProgressBar()
    private var clear: NSLayoutConstraint!      // the words end before the button

    init() {
        super.init(frame: .zero)
        retry.controlSize = .small
        retry.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        retry.setContentCompressionResistancePriority(.required, for: .horizontal)
        retry.isHidden = true
        for v in [icon, now, next, bar, retry] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        next.font = .systemFont(ofSize: 11)
        next.textColor = .secondaryLabelColor
        next.maximumNumberOfLines = 2
        next.isSelectable = false
        next.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        clear = next.trailingAnchor.constraint(lessThanOrEqualTo: retry.leadingAnchor, constant: -8)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: now.bottomAnchor, constant: 1),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
            now.topAnchor.constraint(equalTo: topAnchor),
            now.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            next.topAnchor.constraint(equalTo: now.bottomAnchor, constant: 1),
            next.leadingAnchor.constraint(equalTo: now.leadingAnchor),
            next.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            retry.trailingAnchor.constraint(equalTo: trailingAnchor),
            retry.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            bar.topAnchor.constraint(equalTo: next.bottomAnchor, constant: 7),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 4),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `width` is the strip's own. A page that was never on screen has no layout to ask.
    func show(_ d: SetupDownloads, width: CGFloat) {
        now.stringValue = d.draftsReady || d.ready ? "Ready to record and transcribe." : "You can record now."
        if d.ready {
            next.stringValue = "Everything Lectern needs is on this Mac."
        } else if let line = d.line {
            next.stringValue = line
        } else if next.stringValue.isEmpty {
            next.stringValue = "Looking at what this Mac has already."
        }
        next.toolTip = next.stringValue
        let (symbol, color): (String, NSColor) = d.failed ? ("exclamationmark.triangle.fill", .systemOrange)
            : d.held ? ("pause.circle.fill", lecternAmber)
            : (d.ready || d.draftsReady ? ("checkmark.circle.fill", .systemGreen) : ("arrow.down.circle.fill", lecternAmber))
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: d.failed ? "Warning" : nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold))
        icon.cell?.setAccessibilityElement(d.failed)
        icon.contentTintColor = color
        bar.progress = d.ready ? 1 : d.part.fraction
        bar.isHidden = d.ready
        let stopped = d.failed || d.held
        retry.title = d.held ? "Download now" : "Try again"
        retry.isHidden = !stopped
        clear.isActive = stopped
        next.preferredMaxLayoutWidth = width - 28 - (stopped ? retry.fittingSize.width + 8 : 0)
    }

    /// The message is longer than its two lines. The self-test shows every message there is.
    var cut: Bool {
        let room = NSSize(width: next.preferredMaxLayoutWidth - 4, height: .greatestFiniteMagnitude)
        return next.attributedStringValue.boundingRect(with: room, options: .usesLineFragmentOrigin).height > next.fittingSize.height + 1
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

/// The mark of one choice among several: an amber disc with a tick, or an empty ring. For a flipped view.
private func drawRadioMark(in box: NSRect, on: Bool, enabled: Bool = true) {
    if on {
        lecternAmber.withAlphaComponent(enabled ? 1 : 0.45).setFill()
        NSBezierPath(ovalIn: box).fill()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: box.minX + box.width * 0.24, y: box.minY + box.height * 0.50))
        p.line(to: NSPoint(x: box.minX + box.width * 0.42, y: box.minY + box.height * 0.70))
        p.line(to: NSPoint(x: box.minX + box.width * 0.76, y: box.minY + box.height * 0.32))
        p.lineWidth = 1.8
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        lecternAmberInk.withAlphaComponent(enabled ? 1 : 0.45).setStroke()
        p.stroke()
    } else {
        NSColor.secondaryLabelColor.withAlphaComponent(enabled ? 1 : 0.45).setStroke()
        let ring = NSBezierPath(ovalIn: box.insetBy(dx: 0.7, dy: 0.7))
        ring.lineWidth = 1.2
        ring.stroke()
    }
}

private final class SetupRadioButton: SetupGlyphButton {
    override var glyphButtonType: NSButton.ButtonType { .radio }
    override func drawGlyph(in box: NSRect) { drawRadioMark(in: box, on: state == .on, enabled: isEnabled) }
}

/// The mark at the end of a card's row. The row is what is clicked.
private final class ChoiceMark: NSView {
    let on: Bool
    init(on: Bool) {
        self.on = on
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 16).isActive = true
        heightAnchor.constraint(equalToConstant: 16).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { drawRadioMark(in: bounds, on: on) }
}

/// A light amber ground behind the recommended row. `top`: it is the card's first, so its corners are round.
private final class RowTint: NSView {
    let top: Bool
    init(top: Bool) {
        self.top = top
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let r = CardView.radius
        let shape = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height + (top ? r : 0)),
                                 xRadius: top ? r : 0, yRadius: top ? r : 0)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()
        lecternAmber.withAlphaComponent(0.14).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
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
            fill = NSColor.labelColor.withAlphaComponent(0.10)
        } else if isHighlighted {
            fill = lecternAmber.blended(withFraction: 0.12, of: .black) ?? lecternAmber
        } else {
            fill = lecternAmber
        }
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let face = font ?? .systemFont(ofSize: 13, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: isEnabled ? lecternAmberInk : NSColor.secondaryLabelColor]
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

/// iCloud Drive is turned on. Version 0.0.18 made its Meetings folder there on a Mac without it too, and that is a plain folder
/// which iCloud copies nowhere.
func iCloudDriveOn() -> Bool {
    let root = iCloudDriveRoot()
    guard FileManager.default.fileExists(atPath: root.path) else { return false }
    return !FileManager.default.fileExists(atPath: iCloudMeetingsDirectory().path) || isSynced(root)
}

/// macOS made this folder and syncs it. A self-test can only make a plain one, and says so here.
var isSynced: (URL) -> Bool = { root in
    FileManager.default.isUbiquitousItem(at: root)
        || getxattr(root.deletingLastPathComponent().path, "com.apple.file-provider-domain-id", nil, 0, 0, 0) >= 0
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
    let saved = loadSetup()
    if let saved, saved.completed { return resolvedMeetingsDirectory(saved) }
    // Not finished: the folder the transcriber works in already, or the answer so far. This runs before the
    // globals of main.swift are there, so it reads the job's file itself.
    let jobs = env["LAUNCH_AGENTS_DIR"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("Library/LaunchAgents")
    let job = NSDictionary(contentsOf: jobs.appendingPathComponent("com.\(NSUserName()).meeting-transcriber.plist"))
    if let dir = (job?["EnvironmentVariables"] as? [String: Any])?["MEETINGS_DIR"] as? String, !dir.isEmpty { return expandPath(dir) }
    if let saved, !saved.meetingsDir.isEmpty { return resolvedMeetingsDirectory(saved) }
    // Without iCloud Drive its folder would be a plain one, deep in Library, where nobody finds it.
    return iCloudDriveOn() ? iCloudMeetingsDirectory() : localMeetingsDirectory()
}

let meetingsFolders = ["Inbox", "Transcripts", "Processed", "Vocab", "Failed"]

func setMeetingsDirectory(_ url: URL) {
    let cleaned = url.standardizedFileURL
    meetingsDir = cleaned
    inbox = cleaned.appendingPathComponent("Inbox")
    transcripts = cleaned.appendingPathComponent("Transcripts")
    vocabDir = cleaned.appendingPathComponent("Vocab")
    for name in meetingsFolders {
        try? FileManager.default.createDirectory(at: cleaned.appendingPathComponent(name), withIntermediateDirectories: true)
    }
}

/// Makes the library's folders in `dir` and writes one file there. macOS asks about Documents, iCloud Drive and
/// other disks at this point, so it waits for that answer: call it off the main thread. Returns the folders that
/// were new, or what went wrong.
func makeMeetingsFolders(_ dir: URL) -> (made: [URL], problem: String?) {
    let fm = FileManager.default
    var made: [URL] = []
    // Making a folder for it would fail with "permission denied".
    if !diskIsConnected(dir) { return ([], "The disk “\(dir.standardizedFileURL.pathComponents[2])” is not connected. Connect it, or choose another folder.") }
    do {
        for url in [dir] + meetingsFolders.map({ dir.appendingPathComponent($0) }) where !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            made.append(url)
        }
        let probe = dir.appendingPathComponent("Inbox/.lectern-\(UUID().uuidString)")
        try Data("Lectern can write here.".utf8).write(to: probe)
        try fm.removeItem(at: probe)
        return (made, nil)
    } catch {
        let code = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? (error as NSError).code
        return (made, code == Int(EPERM) || code == Int(EACCES)
            ? "Lectern can't save in this folder. Choose another one, or allow it in System Settings, under Privacy & Security, Files & Folders."
            : "Lectern can't save in this folder: \(error.localizedDescription)")
    }
}

/// The same place. Two URLs of one folder can differ: one made after the folder is there ends in a slash.
func sameFolder(_ a: URL, _ b: URL) -> Bool { a.standardizedFileURL.path == b.standardizedFileURL.path }

/// A folder picked a moment ago and then changed again. Only folders that pick made go, and only while they are empty.
func removeMadeFolders(_ made: [URL]) {
    for url in made.reversed() { rmdir(url.path) }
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

/// What the installed agents do now, true when either one says so. Only these exact values send anything
/// to Claude (CLAUDE_ON in transcribe_meetings.py): no agent, no key and any other value mean off.
func agentClaudeState() -> (sort: Bool, notes: Bool) {
    func says(_ name: String, _ on: String) -> Bool {
        ["meeting-transcriber", "meeting-transcriber.nightly"].contains { launchAgentEnv($0, name) == on }
    }
    return (says("CLASSIFIER", "haiku"), says("NOTES", "1"))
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

func setupWarnings(_ s: Setup, cloud: CloudStore = .empty) -> [String] {
    var lines: [String] = []
    if !s.host.isEmpty, cloud.accurate == nil {
        lines.append("The accurate pass copies the recording to \(s.host) over SSH.")
    }
    let wakes = wakeIsSet() == true
    if s.overnight == "wake", !wakes {
        lines.append("Waking at 1:30 replaces any other scheduled wake. macOS asks for your password.")
    } else if s.overnight != "wake", wakes {
        lines.append("This Mac still wakes at 1:30. macOS asks for your password to stop that.")
    }
    if s.meetingsDir != meetingsDir.standardizedFileURL.path {
        lines.append("What is transcribed already stays where it is. New recordings, and any still waiting, go in the folder above.")
    }
    return lines
}

func reviewText(_ raw: Setup, cloud: CloudStore = .empty) -> String {
    let s = normalizedSetup(raw)
    var lines: [String] = []
    switch s.save {
    case "local": lines.append("Recordings and transcripts go in \(shortHomePath(expandPath(s.meetingsDir))). iCloud copies them too if it syncs your Documents folder.")
    case "folder": lines.append("Recordings and transcripts go in \(shortHomePath(expandPath(s.meetingsDir))).")
    default: lines.append("Recordings and transcripts go in \(iCloudDisplayPath(expandPath(s.meetingsDir))), backed up by iCloud.")
    }
    let names = s.sources.map { ["mac": "this Mac", "files": "files dropped in the Inbox"][$0] ?? $0 }
    lines.append("Audio from \(englishList(names)).")
    if !s.fastModel.isEmpty {
        lines.append("Draft: \(cloud.name(cloud.draft) ?? modelName(s.fastModel, accurate: false)). Accurate pass: \(cloud.name(cloud.accurate) ?? modelName(s.accurateModel, accurate: true)).")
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
    if let client = cloud.name(cloud.accurate) {
        lines.append("\(client) makes the accurate version as soon as a draft is ready.")
    } else if !s.host.isEmpty {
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
    lines.append(contentsOf: setupWarnings(s, cloud: cloud))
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

/// Something was recorded, dropped in, or transcribed. A calendar that was read does not count, and
/// neither does index.json: the pipeline writes that catalog on its first run, over an empty Inbox.
func recordingsOnDisk(_ root: URL = meetingsDir) -> Bool {
    ["Transcripts", "Processed", "Inbox"].contains { name in
        let items = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(name).path)) ?? []
        return items.contains { !$0.hasPrefix(".") && $0 != "index.json" }
    }
}

/// What a launch does about Set up….
enum SetupAtLaunch: String {
    case finished       // nothing
    case existing       // Lectern worked on this Mac before setup.json did: write one from what it does now
    case asks           // open the window
    case waits          // the menu offers the rest
}

/// `saved` is setup.json. `installed`: the draft agent or a schedule was here before that file. `used`: something was recorded.
func setupAtLaunch(saved: Setup?, installed: Bool, used: @autoclosure () -> Bool) -> SetupAtLaunch {
    guard let saved else { return installed ? .existing : .asks }
    if saved.completed { return .finished }
    // Not now, and recordings since. Lectern is a login item, so the window would come up at every login. Someone who
    // recorded and quit without an answer is asked again.
    return saved.notNow == true && used() ? .waits : .asks
}

/// Lectern has worked on this Mac before. Recordings alone don't say so: iCloud brings those from another Mac.
func lecternWasInstalled(_ work: URL) -> Bool {
    FileManager.default.fileExists(atPath: work.appendingPathComponent("classes.json").path)
        || FileManager.default.fileExists(atPath: launchAgentsDir.appendingPathComponent("com.\(NSUserName()).meeting-transcriber.plist").path)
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

/// The names in a class file that holds nothing else: the one Lectern writes when a class is first recorded
/// (ensureClassVocab). nil when there is no file, or when there is more in it.
func bareClassNames(_ url: URL) -> [String]? {
    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard lines.count == 1, lines[0].hasPrefix("@match:") else { return nil }
    return lines[0].dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

/// The names in `own`, then those in `more` that are new.
func mergedNames(_ own: [String], _ more: [String]) -> [String] {
    more.reduce(into: own) { all, name in
        if !all.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { all.append(name) }
    }
}

func writeWordLists(_ s: Setup, root: URL) -> [String] {
    guard s.useWordBank else { return [] }
    var notes: [String] = []
    let vocab = root.appendingPathComponent("Vocab")
    for c in s.classes {
        guard let name = sanitizedClassName(c.name) else { continue }
        let dest = vocab.appendingPathComponent("\(name).txt"), own = bareClassNames(dest)
        if own == nil, FileManager.default.fileExists(atPath: dest.path) {
            notes.append("\(name): already has a word list, left as it is.")
            continue
        }
        let folder = c.folder.isEmpty ? nil : expandPath(c.folder)
        let terms = folder.map { termsFromCourseFolder($0) } ?? []
        var body = "# \(name). Started from course files on \(stamp(Date(), "yyyy-MM-dd")).\n"
        body += "# Guesses. Delete ordinary words, and any term another class would also say.\n"
        let match = mergedNames(own ?? [], c.match.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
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

/// The hours of the night job, "1 7", or "" without one.
func nightHours() -> String {
    ["NIGHT_START", "NIGHT_END"].map { launchAgentEnv("meeting-transcriber.nightly", $0) }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
}

/// setup.json's answers, on the background jobs there are. The app writes the jobs (refreshPipelineAgents), with the defaults.
func patchAgents(_ s: Setup) {
    let choices = pipelineChoices(s)
    // Both passes classify and write notes, so both get the Claude choice and the advanced pipeline values.
    var both = pipelineAdvanced(s.advanced)
    if let sort = s.claudeSort { both["CLASSIFIER"] = sort ? "haiku" : "rules" }
    if let n = s.claudeNotes { both["NOTES"] = n ? "1" : "0" }
    patchLaunchAgent("meeting-transcriber", updates: both.merging([
        "MEETINGS_DIR": choices.meetingsDir,
        "ONLY_ON_AC": choices.onlyOnAC,
        "TRANSCRIBE_WHEN": choices.transcribeWhen,
    ]) { _, b in b }, inbox: URL(fileURLWithPath: choices.inbox))
    var night = ["MEETINGS_DIR": choices.meetingsDir, "ACCURATE_HOST": choices.host]
    // Lectern writes 1 to 7, and 0 to 0 for never. Other hours are someone's own, and stay unless the answer is never.
    if choices.nightEnd == "0" || ["", "1 7", "0 0"].contains(nightHours()) { night["NIGHT_START"] = choices.nightStart; night["NIGHT_END"] = choices.nightEnd }
    patchLaunchAgent("meeting-transcriber.nightly", updates: both.merging(night) { _, b in b }, inbox: nil)
    let dog = watchdogAdvanced(s.advanced)
    if !dog.isEmpty { patchLaunchAgent("meeting-transcriber.watchdog", updates: dog, inbox: nil) }
}

/// What macOS does every night already.
enum NightlyWake { case none, ours, other }

/// Reads `pmset -g sched`: "Repeating power events:", then lines such as "  wakepoweron at 1:30AM every day".
func nightlyWake(_ report: String) -> NightlyWake {
    let lines = report.components(separatedBy: "\n")
    guard let head = lines.firstIndex(where: { $0.hasPrefix("Repeating power events") }) else { return .none }
    let events = lines[(head + 1)...].prefix { $0.hasPrefix(" ") }.map { $0.trimmingCharacters(in: .whitespaces) }
    if events.isEmpty { return .none }
    return events == ["wakepoweron at 1:30AM every day"] ? .ours : .other
}

private func run(_ tool: String, _ args: [String]) -> (status: Int32, out: String, err: String) {
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    p.standardOutput = out
    p.standardError = err
    do { try p.run() } catch { return (-1, "", error.localizedDescription) }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let said = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    return (p.terminationStatus, text, said.trimmingCharacters(in: .whitespacesAndNewlines))
}

/// This Mac wakes at 1:30 now. That can differ from what was saved: a password was refused, or an older Lectern left
/// the wake on. nil in a test copy.
func wakeIsSet() -> Bool? {
    env["LAUNCH_AGENTS_DIR"] == nil ? nightlyWake(run("/usr/bin/pmset", ["-g", "sched"]).out) == .ours : nil
}

/// Sets the 1:30 wake, or takes it back. macOS asks for the password only when something has to change. It keeps one
/// repeating wake: setting ours replaces another, and taking ours back leaves another alone. Returns "" when it is
/// as wanted. Waits for the password, so call it off the main thread.
func setNightlyWake(_ on: Bool) -> String {
    env["LAUNCH_AGENTS_DIR"] == nil ? setNightlyWake(on, run) : ""   // a test copy leaves the Mac as it is
}

private func setNightlyWake(_ on: Bool, _ run: (_ tool: String, _ args: [String]) -> (status: Int32, out: String, err: String)) -> String {
    let now = nightlyWake(run("/usr/bin/pmset", ["-g", "sched"]).out)
    if on ? now == .ours : now != .ours { return "" }
    let command = on ? "/usr/bin/pmset repeat wakeorpoweron MTWRFSU 01:30:00" : "/usr/bin/pmset repeat cancel"
    let prompt = on ? "Lectern wants to wake this Mac at 1:30 a.m. every night." : "Lectern wants to stop waking this Mac at 1:30 a.m."
    let done = run("/usr/bin/osascript", ["-e", "do shell script \"\(command)\" with prompt \"\(prompt)\" with administrator privileges"])
    if done.status == 0 { return "" }
    if done.err.contains("-128") { return "cancelled" }
    return done.err.isEmpty ? "osascript exited \(done.status)" : done.err
}

func applySetup(_ raw: Setup) -> [String] {
    var s = normalizedSetup(raw)
    s.completed = raw.completed
    let dir = expandPath(s.meetingsDir)
    s.meetingsDir = dir.path
    var notes: [String] = []
    setMeetingsDirectory(dir)
    patchAgents(s)
    notes.append(contentsOf: writeWordLists(s, root: dir))
    if !s.fastModel.isEmpty && !s.accurateModel.isEmpty {
        writeModelChoice(fast: s.fastModel, accurate: s.accurateModel, level: s.modelLevel.isEmpty ? nil : s.modelLevel)
    }
    writeSetup(s)
    return notes
}

// MARK: window

/// The arrow keys turn the walkthrough's scenes, and Esc leaves. A field or a button that wants a key gets it first.
private final class OnboardPanel: NSWindow {
    var onArrow: (Int) -> Bool = { _ in false }
    var onEscape: () -> Void = {}
    override func keyDown(with event: NSEvent) {
        let step = event.keyCode == 123 ? -1 : (event.keyCode == 124 ? 1 : 0)
        if step == 0 || !onArrow(step) { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { onEscape() }
}

/// A page shorter than its scroll area sits at the top of it.
private final class TopClip: NSClipView {
    override var isFlipped: Bool { true }
}

final class OnboardingWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    enum Kind {
        case first      // a new Mac: two questions, then the walkthrough while the files arrive
        case setup      // Set up…: the same two questions, and Save
        case more       // More settings…
        case tour       // How Lectern works…: only the walkthrough
    }
    let window: NSWindow
    private let root = NSStackView()
    private let body = NSStackView()
    private let bodyScroll = NSScrollView()
    private var bodyScrollHeight: NSLayoutConstraint!
    private let back = NSButton(title: "Back", target: nil, action: nil)
    private let skipButton = NSButton(title: "Skip tour", target: nil, action: nil)
    private let nextButton = SetupPrimaryButton(title: "Continue", target: nil, action: nil)
    private let waiting = NSProgressIndicator()
    private let dots = TourDots()
    private let strip = DownloadStrip()
    private let width: CGFloat = 560
    /// The questions and the walkthrough are one size from the first page to the last, so Continue never moves.
    private let steadyHeight: CGFloat = 556
    var setup = Setup()
    private var inUse: Setup?   // the choices there were, once setup was finished

    // What the app does with the answers. A self-test leaves these as they are.
    /// Can the folder be used? Answers with what is wrong, or nil. `now`: and use it from here on.
    var onFolder: (Setup, _ now: Bool, @escaping (String?) -> Void) -> Void = { _, _, done in done(nil) }
    /// Set or remove the 1:30 wake. Answers with what went wrong, or "".
    var onWake: (Bool, @escaping (String) -> Void) -> Void = { _, done in done("") }
    /// Apply everything. What is worth saying about it comes back.
    var onFinish: (Setup, Kind) -> [String] = { _, _ in [] }
    var readDownloads: () -> SetupDownloads = { SetupDownloads(ready: true) }
    var onRetryDownloads: () -> Void = {}
    /// Where the recordings are that there are already.
    var folderWithRecordings: () -> URL? = { nil }
    var hasClassTimes: () -> Bool = { false }
    var pickTimetable: () -> URL? = { nil }
    var onTimetable: (URL, @escaping (SetupTimetable?) -> Void) -> Void = { _, done in done(nil) }
    var onShowWeek: () -> Void = {}
    var onOpenLectern: () -> Void = {}
    var onClosed: () -> Void = {}
    var iCloudOn: () -> Bool = iCloudDriveOn
    var freeBytes: () -> Int64 = { freeDiskBytes() }
    var roomFor: (_ fast: String, _ accurate: String) -> Int64 = downloadRoom
    var memoryGB: () -> Int = machineMemoryGB
    var wakesNow: () -> Bool? = wakeIsSet
    var cloudClients: () -> CloudStore = loadCloudStore
    /// The self-test counts these: AppKit reports no close for a window that was never shown.
    lazy var closeWindow: () -> Void = { [unowned self] in self.window.close() }

    private(set) var kind = Kind.setup
    private var page = 0
    private var flow = OnboardPage.setupFlow
    private var hostOn = false
    private var didFinish = false
    private(set) var busy = false           // macOS is asking about the folder, or for the password
    private var problem: String?            // what the last Continue ran into, on the page it happened on
    private(set) var wakeOn = false         // this Mac wakes at 1:30 now
    private var wantsWake = false           // the switch. It starts as the Mac is, so only a change asks for the password
    private var noWake = "leave"            // the answer with the switch off. Fast drafts only stays that
    private weak var wakeSwitch: NSSwitch?
    private var hostField: NSTextField?
    private var classNameFields: [NSTextField] = []
    private var classMatchFields: [NSTextField] = []
    private var classFolders: [String] = []
    private var inTour = false
    private var tourStep = 0
    private var tourStage: TourStage?
    private var timetable: SetupTimetable?
    private var readingFile: String?        // a timetable that is being read
    private var stripTimer: Timer?

    override init() {
        let panel = OnboardPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: steadyHeight),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window = panel
        super.init()
        panel.onArrow = { [weak self] in self?.turnTour(by: $0) ?? false }
        panel.onEscape = { [weak self] in self?.escape() }
        window.title = "Set up Lectern"
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true   // each page replaces the views, so Tab must find the new ones
        window.delegate = self
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 18, right: 24)
        root.translatesAutoresizingMaskIntoConstraints = false
        root.detachesHiddenViews = true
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
        let clip = TopClip()
        clip.drawsBackground = false
        bodyScroll.contentView = clip
        bodyScroll.documentView = body
        bodyScrollHeight = bodyScroll.heightAnchor.constraint(equalToConstant: 360)
        back.target = self
        back.action = #selector(goBack)
        skipButton.target = self
        skipButton.action = #selector(leaveTour)
        skipButton.isBordered = false
        skipButton.font = .systemFont(ofSize: 13)
        skipButton.contentTintColor = .secondaryLabelColor
        skipButton.setContentHuggingPriority(.required, for: .horizontal)
        nextButton.target = self
        nextButton.action = #selector(goNext)
        nextButton.keyEquivalent = "\r"
        nextButton.ignoresMultiClick = true     // it stays in one place, and a double click would answer the next page too
        waiting.style = .spinning
        waiting.controlSize = .small
        waiting.isDisplayedWhenStopped = false
        strip.retry.target = self
        strip.retry.action = #selector(retryDownloads)
        strip.translatesAutoresizingMaskIntoConstraints = false
        // Back on the left, the steps in the middle of the window, the way on at the right.
        let leading = hstack([back, skipButton], spacing: 12)
        leading.detachesHiddenViews = true
        let trailing = hstack([waiting, nextButton])
        dots.onPick = { [weak self] i in self?.showTour(i) }
        let footer = NSView()
        for v in [leading, dots, trailing] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(v)
        }
        let line = NSBox()
        line.boxType = .separator
        root.addArrangedSubview(bodyScroll)
        root.addArrangedSubview(strip)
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
            strip.widthAnchor.constraint(equalToConstant: width - 48),
            line.widthAnchor.constraint(equalToConstant: width - 48),
            footer.widthAnchor.constraint(equalToConstant: width - 48),
            footer.heightAnchor.constraint(equalToConstant: 28),
            leading.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            leading.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            dots.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
            dots.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            trailing.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])
        glassify(footer, primary: nextButton)
        glassify(strip)
        window.contentView = holder
    }

    func present(_ s: Setup, _ kind: Kind) {
        begin(s, kind)
        // In front first: the walkthrough's first scene should not play behind other windows.
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if kind == .tour { showTour(0) } else { showPage(flow[0]) }
    }

    /// Everything `present` sets, without showing the window. The self-test uses it too.
    func begin(_ s: Setup, _ kind: Kind) {
        setup = s
        inUse = s.completed ? s : nil
        self.kind = kind
        hostOn = validHost(s.host)
        didFinish = false
        busy = false
        problem = nil
        timetable = nil
        noWake = s.overnight == "skip" ? "skip" : "leave"
        wakeOn = kind != .tour && (wakesNow() ?? (s.completed && s.overnight == "wake"))
        wantsWake = wakeOn || (!s.completed && s.overnight == "wake")
        if kind != .tour { setup.overnight = overnightAnswer }
        if kind == .tour { prepare(OnboardPage.models) }   // its last scene depends on them, also before anyone has chosen
        flow = kind == .more ? OnboardPage.moreFlow : OnboardPage.setupFlow
    }

    /// The switch as setup.json has it. Fast drafts only stays that, also on a Mac that still wakes, until someone turns
    /// the wake on.
    private var overnightAnswer: String { wantsWake && !(wakeOn && noWake == "skip") ? "wake" : noWake }

    /// Not while macOS asks for the password: the answer finishes setup, and that needs someone to see it.
    func windowShouldClose(_: NSWindow) -> Bool { !busy || page == OnboardPage.save }

    func showPage(_ n: Int) {
        let turned = inTour || n != page
        if turned { problem = nil }
        leaveScene()
        page = min(max(0, n), OnboardPage.count - 1)
        window.title = OnboardPage.isSetup(page) ? "Set up Lectern" : "More settings"
        prepare(page)
        // A pick rebuilds the cards. Someone using the keyboard stays on the card they chose, or on the switch.
        let onCard = window.firstResponder is ClickRow, onSwitch = window.firstResponder is NSSwitch
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        fillPage(page)
        glassify(body)
        refreshFooter()
        fit()
        if turned { scrollToTop() }
        if onCard, let card = chosenCard(in: body) { window.makeFirstResponder(card) }
        if onSwitch, let wakeSwitch { window.makeFirstResponder(wakeSwitch) }
        if turned || problem != nil { announce() }
    }

    /// Whatever the last page or scene was using.
    private func leaveScene() {
        inTour = false
        tourStage?.stop()
        tourStage = nil
        stripTimer?.invalidate()
        stripTimer = nil
        strip.isHidden = true
        hostField = nil
        classNameFields = []
        classMatchFields = []
        classFolders = []
    }

    /// VoiceOver says nothing by itself when a page is replaced.
    private func announce() {
        guard window.isVisible else { return }
        let words = body.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }.prefix(2)
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: ([problem].compactMap { $0 } + words).joined(separator: " "),
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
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
                let rec = recommendedPair(catalog, host: setup.host, gb: memoryGB())
                if setup.fastModel.isEmpty { setup.fastModel = saved?.fast ?? rec.fast }
                if setup.accurateModel.isEmpty { setup.accurateModel = saved?.accurate ?? rec.accurate }
                if setup.modelLevel.isEmpty { setup.modelLevel = saved?.level ?? "" }
                if setup.modelLevel.isEmpty {
                    let matches = catalog.levels.filter { $0.fast == setup.fastModel && $0.accurate == setup.accurateModel }
                    if let mac = thisMacLevelId(catalog.levels, gb: memoryGB()), matches.contains(where: { $0.id == mac }) {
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
            let localNight = setup.accurateModel != "off" && setup.host.isEmpty && !(setup.overnight == "wake" && cloudClients().accurate != nil)
            let fastAtNight = setup.when == "overnight"
            if !localNight && !fastAtNight && !wakeOn { setup.overnight = "leave" }
        }
    }

    private func fit(expand: Bool = false) {
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let maxH = expand ? CGFloat.greatestFiniteMagnitude : screen - 48
        body.layoutSubtreeIfNeeded()
        let bodyH = max(body.fittingSize.height, 1)
        let chrome = root.fittingSize.height - bodyScrollHeight.constant
        let steady = inTour || didFinish || OnboardPage.isSetup(page)
        let height = min(maxH, max(steady ? steadyHeight : 360, chrome + bodyH))
        // The page takes all the room above the footer, so a short page doesn't pull the footer up.
        let scroll = max(240, height - chrome)
        guard abs(scroll - bodyScrollHeight.constant) > 0.5
                || abs((window.contentView?.frame.height ?? 0) - height) > 0.5 else { return }
        bodyScrollHeight.constant = scroll
        window.setContentSize(NSSize(width: width, height: height))
        window.layoutIfNeeded()
    }

    private var step: Int { flow.firstIndex(of: page) ?? 0 }

    /// The scenes that are true with these answers.
    private var scenes: [Int] {
        let night = cloudClients().accurate != nil || setup.accurateModel != "off" && !skipsNight
        return (0..<TourScene.count).filter { $0 != TourScene.overnight || night }
    }

    private func refreshFooter() {
        refreshDots()
        let first = inTour ? tourStep == 0 : step == 0
        let last = inTour ? tourStep == scenes.count - 1 : step == flow.count - 1
        skipButton.isHidden = !(inTour && kind == .first && !last)
        back.isHidden = didFinish
        back.title = !first || (inTour && kind == .first) ? "Back" : (inTour ? "Close" : (kind == .first ? "Not now" : "Cancel"))
        if didFinish {
            nextButton.title = "Close"
        } else if inTour {
            nextButton.title = !last ? "Continue" : (kind == .first ? "Open Lectern" : "Done")
        } else {
            nextButton.title = !last || kind == .first ? "Continue" : (kind == .setup ? "Save" : "Finish")
        }
        back.isEnabled = !busy
        nextButton.isEnabled = !busy && canContinue()
    }

    /// Which page this is. In the walkthrough a dot can be clicked; the questions go in order.
    private func refreshDots() {
        dots.count = inTour ? scenes.count : flow.count
        dots.index = inTour ? tourStep : step
        dots.interactive = inTour
        dots.isHidden = didFinish || dots.count < 2
    }

    /// macOS is asking something, and the page waits for the answer.
    private func setBusy(_ on: Bool) {
        busy = on
        refreshFooter()
        if on { waiting.startAnimation(nil) } else { waiting.stopAnimation(nil) }
    }

    private func lecternIconImage() -> NSImage? {
        if let url = Bundle.main.url(forResource: "Lectern", withExtension: "icns"),
           let bundled = NSImage(contentsOf: url) {
            if let live = NSApp.applicationIconImage, live.size.width > 1 { return live }
            return bundled
        }
        return NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)
    }

    private func canContinue() -> Bool {
        if didFinish { return true }
        switch page {
        case OnboardPage.save:
            // The folder in use can stay, or the model could not be changed without it.
            if setup.save == "icloud" && !iCloudOn() { return inUse?.save == "icloud" }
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

    func dumpImage(_ url: URL, dark: Bool = false) {
        fit(expand: true)
        dumpWindowImage(window, url, dark: dark)
        fit()
    }

    func windowWillClose(_ notification: Notification) {
        leaveScene()
        onClosed()
    }

    /// The scenes as they end, and a few moments on the way, for the self-test.
    func dumpTour(_ out: URL) {
        var text = ""
        for i in scenes.indices {
            showTour(i, playing: false)
            text += "--- tour \(i)\n\(plainText())\n"
            dumpImage(out.appendingPathComponent("tour-\(i).png"))
        }
        for (name, scene, progress) in TourScene.moments {
            showTour(scene, playing: false, progress: progress)
            dumpImage(out.appendingPathComponent("tour-\(name).png"))
        }
        try? text.write(to: out.appendingPathComponent("tour.txt"), atomically: true, encoding: .utf8)
    }
}

/// A PNG of a window, for the self-tests, which never show it. Only on screen does a glass button have its glass and
/// the right colour for its title, and a switch its accent colour, so those are drawn here by hand.
func dumpWindowImage(_ window: NSWindow, _ url: URL, dark: Bool = false) {
    guard let view = window.contentView else { return }
    let look = NSAppearance(named: dark ? .darkAqua : .aqua)
    let looks = (window.appearance, view.appearance)
    defer { (window.appearance, view.appearance) = looks }
    window.appearance = look
    view.appearance = look
    window.layoutIfNeeded()
    view.layoutSubtreeIfNeeded()
    let size = view.bounds.size, scale: CGFloat = 2
    guard size.width > 1, size.height > 1,
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
    rep.size = size
    func onto(_ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        look?.performAsCurrentDrawingAppearance(draw)
        NSGraphicsContext.restoreGraphicsState()
    }
    onto {
        NSColor.windowBackgroundColor.setFill()
        NSRect(origin: .zero, size: size).fill()
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    func stand(_ v: NSView) {
        guard !v.isHiddenOrHasHiddenAncestor else { return }
        let box = v.convert(v.bounds, to: nil), shape = NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2)
        if #available(macOS 26, *), let b = v as? NSButton, b.isBordered, b.bezelStyle == .glass {
            NSColor(white: dark ? 0.26 : 0.92, alpha: 1).setFill()
            shape.fill()
            let title = NSAttributedString(string: b.title, attributes: [
                .font: b.font ?? .systemFont(ofSize: 13), .foregroundColor: b.isEnabled ? NSColor.labelColor : .disabledControlTextColor])
            title.draw(at: NSPoint(x: box.midX - title.size().width / 2, y: box.midY - title.size().height / 2))
        } else if let s = v as? NSSwitch, s.state == .on {
            NSGraphicsContext.current?.cgContext.setBlendMode(dark ? .screen : .multiply)
            NSColor.controlAccentColor.withAlphaComponent(0.8).setFill()
            shape.fill()
            NSGraphicsContext.current?.cgContext.setBlendMode(.normal)
        }
        v.subviews.forEach(stand)
    }
    onto { stand(view) }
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

    /// Small grey text under a card.
    private func note(_ text: String) {
        body.addArrangedSubview(wrap(text, size: 11, color: .secondaryLabelColor))
    }

    /// Something in the way, under the cards. The sign is orange and the words are not: orange text is hard to read.
    private func warn(_ text: String) {
        let sign = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning") ?? NSImage())
        sign.contentTintColor = .systemOrange
        let words = wrap(text, size: 12)
        words.preferredMaxLayoutWidth = width - 48 - 26
        body.addArrangedSubview(hstack([sign, words], spacing: 8, align: .top))
    }

    // Two questions on a new Mac. Everything else starts at its default, and is in the app's own pages,
    // More settings… and Advanced settings….

    private func fillSavePage() {
        if kind == .first {
            let icon = NSImageView()
            icon.image = lecternIconImage()
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.cell?.setAccessibilityElement(false)   // the title says the same
            NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 64), icon.heightAnchor.constraint(equalToConstant: 64)])
            body.addArrangedSubview(icon)
        }
        body.addArrangedSubview(heading("Where should recordings go?"))
        body.addArrangedSubview(wrap((kind == .first ? "Lectern records your lectures and turns them into text on this Mac. " : "")
            + "Recordings and transcripts go in the folder you pick."))
        let cloud = iCloudOn()
        addChoiceCard([
            ChoiceRow(title: "iCloud Drive",
                      detail: cloud ? "iCloud keeps a copy too, and it uses your iCloud storage." : "iCloud Drive is turned off on this Mac.",
                      symbol: "icloud.fill", color: .systemBlue, on: setup.save == "icloud", enabled: cloud,
                      click: { [weak self] in self?.applySave("icloud") }),
            ChoiceRow(title: "This Mac only", detail: "In Documents/Lectern. iCloud copies it too if it syncs your Documents folder.",
                      symbol: "laptopcomputer", color: .systemGray, on: setup.save == "local",
                      click: { [weak self] in self?.applySave("local") }),
            ChoiceRow(title: "Another folder", detail: "Dropbox, Google Drive, an external disk, or any other folder.",
                      symbol: "folder.fill", color: lecternAmber, on: setup.save == "folder",
                      click: { [weak self] in self?.chooseSaveFolder() }),
        ], extra: savingToRow(cloud))
        if let problem {
            warn(problem)
            return
        }
        if kind == .first {
            note("If macOS asks to let Lectern or python3 use this folder, click Allow. python3 writes the transcripts.")
        }
        if let old = folderWithRecordings(), !sameFolder(old, resolvedMeetingsDirectory(normalizedSetup(setup))) {
            note("What is transcribed already stays where it is. New recordings, and any still waiting, go in the new folder.")
        }
    }

    /// Where the choice above leads. No icon and no mark, so it doesn't look like a fourth choice.
    private func savingToRow(_ cloud: Bool) -> NSView? {
        if setup.save == "icloud" && !cloud { return nil }
        let dir = resolvedMeetingsDirectory(normalizedSetup(setup))
        let indent = NSView()
        indent.translatesAutoresizingMaskIntoConstraints = false
        indent.widthAnchor.constraint(equalToConstant: 24).isActive = true
        let pick = setup.save == "local" ? nil
            : NSButton(title: "Choose folder…", target: self, action: setup.save == "icloud" ? #selector(chooseICloudFolder) : #selector(chooseSaveFolder))
        return hstack([indent, formRow("Saving to", subtitle: iCloudDisplayPath(dir), accessory: pick)], spacing: 10)
    }

    private func fillModelsPage() {
        body.addArrangedSubview(heading("Which model?"))
        guard let catalog = loadModelCatalog() else {
            body.addArrangedSubview(wrap("The model list is missing (\(modelCatalogURL().path)). Lectern keeps its current models."))
            return
        }
        body.addArrangedSubview(wrap("A model turns speech into text. The highlighted one is recommended for this Mac."))
        addChoiceCard(modelRows(catalog, recommended: recommendedPair(catalog, host: setup.host, gb: memoryGB())))
        // The choice is for this Mac. A cloud client keeps the pass it was given.
        let cloud = cloudClients()
        func client(_ id: String?, _ does: String) -> String? { cloud.name(id).map { "\($0) \(does)" } }
        if case let sent = [client(cloud.draft, "writes the draft"), client(cloud.accurate, "makes the accurate version")].compactMap({ $0 }), !sent.isEmpty {
            body.addArrangedSubview(wrap("\(sent.joined(separator: " and ")), so the sound of every lecture goes there, whatever you pick here. Change that in Settings → Models, under Cloud clients."))
        }
        if wakeHelps || wakeOn {
            let toggle = NSSwitch()
            toggle.state = wantsWake ? .on : .off
            toggle.target = self
            toggle.action = #selector(flipWake(_:))
            toggle.setAccessibilityLabel("Wake this Mac at 1:30 am")
            wakeSwitch = toggle
            let about = wakeOn && !wantsWake ? "macOS asks for your password to remove the 1:30 wake."
                : !wakeHelps ? "Nothing runs at night with this choice, so you can switch it off. macOS asks for your password."
                : "The overnight version is made only while this Mac is awake and plugged in."
                    + (wakeOn ? "" : " macOS asks for your password. This replaces any other scheduled wake.")
            let card = CardView()
            card.add(formRow("Would you like this Mac to wake at 1:30 am?", subtitle: about,
                             icon: IconTile("alarm.fill", color: .systemIndigo), accessory: toggle, titleWeight: .medium),
                     separatorInset: 48, minHeight: 48)
            body.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
        if let problem {
            warn(problem)
        } else if kind == .first, let short = missingSpace() {
            warn(short)
        }
        note(kind == .first
            ? "The models download in the background when you click Continue. You can change this later, and Lectern has more models to choose from."
            : "Lectern has more models to choose from.")
    }

    /// Fast drafts only, from More settings…: this Mac makes no overnight version, whichever model is saved for it.
    private var skipsNight: Bool { setup.overnight == "skip" && setup.host.isEmpty }
    /// The overnight version is made on this Mac, or the draft waits for the night. A cloud client makes the accurate one at any hour.
    private var wakeHelps: Bool { (setup.accurateModel != "off" && setup.host.isEmpty && cloudClients().accurate == nil && !skipsNight) || setup.when == "overnight" }

    private func missingSpace() -> String? {
        let need = roomFor(setup.fastModel, setup.accurateModel), free = freeBytes()
        guard free < need else { return nil }
        return "This Mac has \(formatDownloadBytes(roundedRoom(free, .down))) free. This choice needs about \(roundedSize(roundedRoom(need, .up)))."
    }

    /// The model pairs, named by the model that listens last. The full list stays on Models.
    private func modelRows(_ catalog: ModelCatalog, recommended: RecommendedPair) -> [ChoiceRow] {
        func isRecommended(_ fast: String, _ accurate: String) -> Bool { fast == recommended.fast && accurate == recommended.accurate }
        func row(_ fast: String, _ accurate: String) -> ChoiceRow {
            let name = catalog.accurate.first { $0.id == accurate }?.name ?? accurate
            let draft = catalog.fast.first { $0.id == fast }?.name ?? fast
            let needs = catalog.levels.filter { $0.fast == fast && $0.accurate == accurate }.compactMap(\.memoryGB).min()
            var text: String
            if isRecommended(fast, accurate) {
                text = "Recommended for this Mac. A quick draft after class, then \(fast == accurate ? "a second look" : "a more accurate version") \(setup.host.isEmpty ? "overnight" : "from your GPU machine")."
            } else if let needs, needs > memoryGB() {
                text = "More accurate, but made for Macs with \(needs) GB of memory."
            } else if needs != nil {
                text = "The same two steps with a smaller, less accurate model."
            } else {
                text = "\(draft) writes the draft, and this model the \(setup.host.isEmpty ? "overnight" : "accurate") version."
            }
            let size = needs == nil ? 0 : downloadTotal(fast: fast, accurate: accurate, host: setup.host)
            if size > 0 { text += " About \(roundedSize(size))." }
            return ChoiceRow(title: name, detail: text, symbol: isRecommended(fast, accurate) ? "star.fill" : "waveform",
                             color: isRecommended(fast, accurate) ? lecternAmber : .systemIndigo,
                             on: setup.fastModel == fast && setup.accurateModel == accurate && !skipsNight, tinted: isRecommended(fast, accurate),
                             click: { [weak self] in self?.applyModels(fast: fast, accurate: accurate) })
        }
        var pairs: [(fast: String, accurate: String)] = [(recommended.fast, recommended.accurate)]
        for level in catalog.levels where level.memoryGB != nil { pairs.append((level.fast, level.accurate)) }
        // A pair picked earlier, from all the models there are.
        if setup.accurateModel != "off", !setup.fastModel.isEmpty { pairs.append((setup.fastModel, setup.accurateModel)) }
        var rows: [ChoiceRow] = []
        for (i, pair) in pairs.enumerated() where !pairs[..<i].contains(where: { $0 == pair }) { rows.append(row(pair.fast, pair.accurate)) }
        let fast = setup.fastModel.isEmpty ? recommended.fast : setup.fastModel
        rows.append(ChoiceRow(title: "Draft only",
                              detail: "The quick draft after class, nothing overnight\(cloudClients().accurate == nil ? "" : " on this Mac"). About \(roundedSize(downloadTotal(fast: fast, accurate: "off"))).",
                              symbol: "hare.fill", color: .systemGray, on: setup.accurateModel == "off" || skipsNight,
                              click: { [weak self] in self?.applyModels(fast: fast, accurate: "off") }))
        return rows
    }

    private struct ChoiceRow {
        var title: String
        var detail: String
        var symbol: String
        var color: NSColor
        var on: Bool
        var enabled = true
        var tinted = false
        var click: () -> Void
    }

    /// The whole row is the button, up to the edges of the card.
    private func addChoiceCard(_ rows: [ChoiceRow], extra: NSView? = nil) {
        let card = CardView()
        for (i, row) in rows.enumerated() {
            let form = formRow(row.title, subtitle: row.detail, icon: IconTile(row.symbol, color: row.color),
                               accessory: ChoiceMark(on: row.on), titleWeight: .medium, truncatesTitle: true)
            guard row.enabled else {
                form.alphaValue = 0.5
                card.add(form, separatorInset: 48, minHeight: 48)
                continue
            }
            let ground = row.tinted ? RowTint(top: i == 0) : NSView()
            form.translatesAutoresizingMaskIntoConstraints = false
            ground.addSubview(form)
            let button = clickableRow(ground, chevron: false, click: row.click)
            (button as? ClickRow)?.chosen = row.on
            NSLayoutConstraint.activate([
                form.leadingAnchor.constraint(equalTo: ground.leadingAnchor, constant: 14),
                form.trailingAnchor.constraint(equalTo: ground.trailingAnchor, constant: -14),
                form.topAnchor.constraint(greaterThanOrEqualTo: ground.topAnchor, constant: 8),
                form.bottomAnchor.constraint(lessThanOrEqualTo: ground.bottomAnchor, constant: -8),
                form.centerYAnchor.constraint(equalTo: ground.centerYAnchor),
                ground.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            ])
            card.add(button, separatorInset: 48, vertical: 0, horizontal: 0, minHeight: 48)
        }
        if let extra { card.add(extra, separatorInset: 48, minHeight: 48) }
        body.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
    }

    private func fillSchedule() {
        body.addArrangedSubview(heading("Class schedule"))
        body.addArrangedSubview(wrap("A class is a word list. If a lecture is on a calendar this Mac already has, Lectern can ask whether to record it. A photo, PDF or calendar file can be the schedule instead: upload it on the Schedule page."))
        choice("Use my calendar", "Ask a few minutes after a lecture starts. Settings → Recording sets how long after.",
               on: setup.schedule == "calendar", action: #selector(pickSchedule(_:)), tag: 0)
        choice("Not yet", "Add classes when you have them. Reminders can be turned on later in Settings → Recording.",
               on: setup.schedule == "later", action: #selector(pickSchedule(_:)), tag: 1)
        choice("No classes", "Meetings only. No reminder before a class.",
               on: setup.schedule == "none", action: #selector(pickSchedule(_:)), tag: 2)
    }

    private func fillWords() {
        body.addArrangedSubview(heading("Word lists from course files"))
        body.addArrangedSubview(wrap("Names the models don't know (Toulmin, Jourawski) get misheard. A word list per class helps Lectern tell which class a recording belongs to, and corrects the misspellings you add to it. Parakeet, Qwen3-ASR and cloud services also listen for its words. Lectern can start one from a syllabus, slides, or notes. Delete ordinary words afterwards. A word two courses share doesn't help tell them apart."))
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
        let cloud = cloudClients(), client = cloud.name(cloud.accurate)
        if setup.accurateModel == "off" {
            body.addArrangedSubview(wrap("\(client.map { "\($0) makes the accurate version" } ?? "The accurate pass is off"), so there is nothing to send to another machine."))
            hostOn = false
            setup.host = ""
            return
        }
        body.addArrangedSubview(wrap("The accurate pass can run on another computer you leave on, if it has an NVIDIA GPU. The recording is copied there over SSH, and this Mac can sleep once it has been sent. The account, the key and the model on that machine are a one-time setup."))
        choice("This Mac", client.map { "\($0) makes the accurate version, without another machine." } ?? "The accurate pass runs here.",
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
        let accurateOff = setup.accurateModel == "off", cloud = cloudClients(), client = cloud.name(cloud.accurate)
        if let client, setup.when != "overnight" {
            body.addArrangedSubview(wrap("\(client) makes the accurate version as soon as a draft is ready, by day too. The draft runs while this Mac is awake\(setup.when == "plugged" ? " and plugged in" : ""). Nothing has to run overnight."))
            return
        }
        if accurateOff && setup.when != "overnight" {
            body.addArrangedSubview(wrap("There is no accurate pass, and the draft runs while this Mac is awake\(setup.when == "plugged" ? " and plugged in" : ""). Nothing has to run overnight."))
            return
        }
        if !host.isEmpty && setup.when != "overnight" {
            let plugged = setup.when == "plugged" ? " and plugged in" : ""
            body.addArrangedSubview(wrap("\(host) runs the accurate pass whenever a draft is ready. This Mac can sleep once the recording has been sent. The draft still needs this Mac awake\(plugged)."))
            return
        }
        if client != nil || !host.isEmpty {
            body.addArrangedSubview(wrap(client.map { "\($0) makes the accurate version once there is a draft, and the draft waits for 1:00–7:00 on this Mac." }
                ?? "\(host) runs the accurate pass, so this Mac can sleep after it sends the file. The draft still waits for 1:00–7:00 on this Mac."))
            choice("Don't wake this Mac", "Lectern sets no wake. The draft runs on a night this Mac is left awake and plugged in.",
                   on: setup.overnight != "wake", action: #selector(pickOvernight(_:)), tag: 0)
            choice("Wake it at 1:30", "Lectern then keeps this Mac awake until the work is done, if it is plugged in. Leave the lid open to be sure. This replaces any other scheduled wake, and macOS asks for your password.",
                   on: setup.overnight == "wake", action: #selector(pickOvernight(_:)), tag: 1)
            return
        }
        if accurateOff {
            body.addArrangedSubview(wrap("The draft is set to run overnight, between 1:00 and 7:00, and only while plugged in. A sleeping Mac can miss it."))
        } else {
            body.addArrangedSubview(wrap("The accurate pass runs on this Mac between 1:00 and 7:00, and only while it is plugged in. A sleeping Mac can miss it. One night awake and plugged in clears a backlog."))
        }
        choice("I'll leave it awake", "Lectern sets no wake. Plug it in and leave the lid open on a night you want it to catch up.",
               on: setup.overnight != "wake" && setup.overnight != "skip", action: #selector(pickOvernight(_:)), tag: 0)
        choice("Wake it at 1:30", "Every night, and Lectern then keeps this Mac awake until the work is done, if it is plugged in. Leave the lid open to be sure. This replaces any other scheduled wake, and macOS asks for your password.",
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
        let text = didFinish ? "" : reviewText(setup, cloud: cloudClients())
        if !text.isEmpty {
            for line in text.split(separator: "\n") {
                body.addArrangedSubview(wrap(String(line)))
            }
        }
    }

    func showDone(_ notes: [String]) {
        didFinish = true
        problem = nil
        setup.completed = true
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        body.addArrangedSubview(heading("Done"))
        let lines = notes.isEmpty ? ["Lectern will use these choices."] : notes
        for line in lines { body.addArrangedSubview(wrap(line)) }
        refreshFooter()
        fit()
        scrollToTop()
        announce()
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

    @objc private func chooseSaveFolder() {
        problem = nil
        let start = setup.save == "folder" && !setup.meetingsDir.isEmpty ? expandPath(setup.meetingsDir) : nil
        guard let url = chooseFolder("Where recordings and transcripts should go", start: start) else { return }
        useSaveFolder(url)
    }

    @objc private func chooseICloudFolder() {
        problem = nil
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
        guard !busy else { return }
        problem = nil
        setup.save = value
        showPage(OnboardPage.save)
    }

    private func applyModels(fast: String, accurate: String) {
        guard !busy else { return }
        problem = nil
        // An overnight version is wanted now, so it is no longer Fast drafts only.
        if accurate != "off", accurate != setup.accurateModel || skipsNight { noWake = "leave"; setup.overnight = overnightAnswer }
        setup.fastModel = fast
        setup.accurateModel = accurate
        setup.modelLevel = loadModelCatalog()?.levels.first { $0.fast == fast && $0.accurate == accurate }?.id ?? ""
        showPage(OnboardPage.models)
    }

    @objc private func flipWake(_ sender: NSSwitch) {
        if !busy {      // while macOS asks, drawing the page again puts the switch back
            problem = nil
            wantsWake = sender.state == .on
            setup.overnight = overnightAnswer
        }
        showPage(OnboardPage.models)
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

    // MARK: walkthrough

    private func tourFacts() -> TourFacts {
        let cloud = cloudClients()
        return TourFacts(minutes: Int(reminderFrom / 60), hasClasses: timetable == nil && hasClassTimes(),
                         soon: setup.when != "plugged" && setup.when != "overnight", draftHere: cloud.draft == nil, nightHere: setup.host.isEmpty && cloud.accurate == nil,
                         better: cloud.draft != nil || cloud.accurate != nil || setup.fastModel != setup.accurateModel,
                         chosen: kind != .tour || setup.completed || savedModelChoice() != nil,
                         classes: timetable?.classes ?? [], hasDates: timetable?.hasDates ?? true)
    }

    /// `playing` is false for the self-test's stills.
    fileprivate func showTour(_ step: Int, playing: Bool = true, progress: CGFloat = 1) {
        let step = min(max(0, step), scenes.count - 1)
        problem = nil
        leaveScene()
        inTour = true
        tourStep = step
        window.title = "Lectern"
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let scene = scenes[step], facts = tourFacts(), copy = tourCopy(scene, facts)
        let stage = TourStage()
        stage.facts = facts
        stage.picture = copy.picture
        stage.toolTip = "Click to play it again."
        stage.translatesAutoresizingMaskIntoConstraints = false
        body.addArrangedSubview(stage)
        body.addArrangedSubview(heading(copy.title))
        body.addArrangedSubview(wrap(copy.detail))
        NSLayoutConstraint.activate([
            stage.widthAnchor.constraint(equalTo: body.widthAnchor),
            stage.heightAnchor.constraint(equalToConstant: TourStage.height),
        ])
        // The first picture takes a real timetable. Not where there are class times already: they would be replaced.
        if scene == TourScene.schedule, !facts.hasClasses {
            stage.onFile = { [weak self] in self?.useTimetable($0) }
            stage.reading = readingFile
            if facts.classes.isEmpty {
                stage.onClick = { [weak self] in self?.chooseTimetable() }
                stage.toolTip = "Drop your timetable here, or click to choose it."
                body.addArrangedSubview(NSButton(title: "Choose file…", target: self, action: #selector(chooseTimetable)))
            } else {
                stage.toolTip = nil
                body.addArrangedSubview(NSButton(title: "Check the week…", target: self, action: #selector(showWeek)))
            }
        }
        tourStage = stage
        glassify(body)
        if kind == .first {
            strip.isHidden = false
            refreshStrip()
            if playing {
                let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refreshStrip() }
                RunLoop.main.add(timer, forMode: .common)
                stripTimer = timer
            }
        }
        refreshFooter()
        fit()
        scrollToTop()
        if playing, facts.classes.isEmpty || scene != TourScene.schedule { stage.play(scene: scene) } else { stage.seek(scene: scene, to: progress) }
        announce()
    }

    private func refreshStrip() {
        strip.show(readDownloads(), width: width - 48)
        fit()   // what stopped a download can take a second line
    }

    @objc private func retryDownloads() {
        onRetryDownloads()
        refreshStrip()
    }

    @objc private func chooseTimetable() {
        guard readingFile == nil, let url = pickTimetable() else { return }
        useTimetable(url)
    }

    /// Read a file someone dropped or chose. The walkthrough can go on meanwhile.
    private func useTimetable(_ url: URL) {
        readingFile = url.lastPathComponent
        tourStage?.reading = readingFile
        onTimetable(url) { [weak self] found in
            TourStage.discard(url)
            guard let self else { return }
            self.readingFile = nil
            self.tourStage?.reading = nil
            guard let found else { return }
            self.timetable = found
            if self.inTour, self.scenes[self.tourStep] == TourScene.schedule { self.showTour(self.tourStep) }
        }
    }

    @objc private func showWeek() { onShowWeek() }

    /// The classes were corrected in the week's own window.
    func timetableChanged(_ classes: [String]) {
        guard timetable != nil else { return }
        timetable?.classes = classes
        if inTour, scenes[tourStep] == TourScene.schedule { showTour(tourStep) }
    }

    /// The left and right arrows. The last scene stops there: what comes next is a choice, not a page turn.
    private func turnTour(by step: Int) -> Bool {
        guard inTour else { return false }
        let to = tourStep + step
        if scenes.indices.contains(to) { showTour(to) }
        return true
    }

    /// Skip tour, Open Lectern and Done.
    @objc private func leaveTour() {
        closeWindow()
        if kind == .first { onOpenLectern() }
    }

    private func escape() {
        if busy { return }
        if inTour { leaveTour() } else if didFinish || step == 0 || OnboardPage.isSetup(page) { closeWindow() }
    }

    @objc private func goBack() {
        if didFinish || busy { return }
        if inTour {
            if tourStep > 0 { showTour(tourStep - 1) } else if kind == .first { showPage(OnboardPage.models) } else { closeWindow() }
            return
        }
        commitFields()
        if step == 0 { closeWindow(); return }
        showPage(flow[step - 1])
    }

    @objc private func goNext() {
        // Return held down would run through the pages.
        if let key = NSApp.currentEvent, key.type == .keyDown, key.isARepeat { return }
        if didFinish { closeWindow(); return }
        if busy { return }
        if inTour {
            if tourStep < scenes.count - 1 { showTour(tourStep + 1) } else { leaveTour() }
            return
        }
        commitFields()
        guard canContinue() else { return }
        switch page {
        case OnboardPage.save: askForFolder()
        case OnboardPage.models: askForWake()
        default: if step < flow.count - 1 { showPage(flow[step + 1]) } else { saveMore() }
        }
    }

    private func askForFolder() {
        setBusy(true)
        onFolder(setup, kind == .first) { [weak self] wrong in
            guard let self else { return }
            self.setBusy(false)
            self.problem = wrong
            self.showPage(wrong == nil ? OnboardPage.models : OnboardPage.save)
        }
    }

    /// The password is only for a wake that changes.
    private func askForWake() {
        if !wakeHelps, !wakeOn { wantsWake = false }    // nothing to wake for, so the switch isn't there
        setup.overnight = overnightAnswer
        let wake = wantsWake
        guard wake != wakeOn else { finish(); return }
        setBusy(true)
        onWake(wake) { [weak self] wrong in
            guard let self else { return }
            self.setBusy(false)
            if wrong.isEmpty {
                self.wakeOn = wake
                self.finish()
                return
            }
            self.wantsWake = self.wakeOn
            self.setup.overnight = self.overnightAnswer
            let why = wrong == "cancelled" ? ", because macOS did not get your password." : ": \(wrong)."
            self.problem = wake ? "The wake was not set\(why) Turn the switch on to try again, or click \(self.nextButton.title)."
                                : "This Mac still wakes at 1:30\(why) Turn the switch off to try again, or click \(self.nextButton.title)."
            self.showPage(OnboardPage.models)
        }
    }

    /// More settings… saves the rest also without the password, and says so.
    private func saveMore() {
        let wake = setup.overnight == "wake"
        guard wake != wakeOn else { finish(); return }
        setBusy(true)
        onWake(wake) { [weak self] wrong in
            guard let self else { return }
            self.setBusy(false)
            if wrong.isEmpty { self.wakeOn = wake }
            self.finish(wrong.isEmpty ? [] : [wake ? "The 1:30 wake was not set (\(wrong))." : "This Mac still wakes at 1:30 (\(wrong))."])
        }
    }

    private func finish(_ said: [String] = []) {
        let notes = onFinish(setup, kind) + said
        setup.completed = true
        if kind == .first { showTour(0) } else if notes.isEmpty { closeWindow() } else { showDone(notes) }
    }
}

// MARK: self-test

/// The buttons a person has, for the self-tests here and in main.swift.
extension OnboardingWindow {
    private func find<T: NSView>(in view: NSView? = nil, _ wanted: (T) -> Bool) -> T? {
        guard let view = view ?? window.contentView, !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let hit = view as? T, wanted(hit) { return hit }
        for v in view.subviews { if let hit = find(in: v, wanted) { return hit } }
        return nil
    }

    /// Clicks the button with this title. False when it isn't there, or can't be clicked now.
    @discardableResult
    func press(_ title: String) -> Bool {
        guard let button: NSButton = find({ $0.title == title }), button.isEnabled, let action = button.action else { return false }
        return NSApp.sendAction(action, to: button.target, from: button)
    }

    /// Clicks the choice that starts with this title.
    @discardableResult
    func pick(_ title: String) -> Bool {
        let row: ClickRow? = find { $0.accessibilityLabel()?.hasPrefix(title) == true }
        return row?.accessibilityPerformPress() ?? false
    }

    fileprivate func isPicked(_ title: String) -> Bool {
        let row: ClickRow? = find { $0.accessibilityLabel()?.hasPrefix(title) == true }
        return row?.chosen == true
    }

    fileprivate var stateOfSwitch: NSControl.StateValue? {
        let toggle: NSSwitch? = find { _ in true }
        return toggle?.state
    }

    fileprivate func flip() {
        guard let toggle: NSSwitch = find({ _ in true }) else { return }
        toggle.state = toggle.state == .on ? .off : .on
        if let action = toggle.action { NSApp.sendAction(action, to: toggle.target, from: toggle) }
    }

    var stage: TourStage? { tourStage }
    fileprivate var stripCut: Bool { strip.cut }
    /// Esc and the arrow keys, as the window gets them.
    func cancel() { window.cancelOperation(nil) }
    fileprivate func arrow(_ step: Int) {
        guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                         characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: step < 0 ? 123 : 124) else { return }
        window.keyDown(with: key)
    }
}

func runOnboardingSelftest(_ out: URL) {
    let fm = FileManager.default
    try? fm.createDirectory(at: out, withIntermediateDirectories: true)
    func save(_ name: String, _ text: String) { try? text.write(to: out.appendingPathComponent(name), atomically: true, encoding: .utf8) }
    guard env["LAUNCH_AGENTS_DIR"] != nil, env["SETUP_FILE"] != nil, env["MODEL_CONFIG"] != nil else {
        save("FAILED", "FAILED: LAUNCH_AGENTS_DIR, SETUP_FILE and MODEL_CONFIG are required\n")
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
    save("terms.txt", courseTerms(in: fixture).joined(separator: "\n"))

    // MARK: pages
    // As a new Mac, Set up… and More settings… show them, on Macs that differ. The first pages have a picture each.
    let window = OnboardingWindow()
    var pages = "", heights: [String] = []
    func fresh() {
        window.iCloudOn = { true }
        window.freeBytes = { .max }
        window.roomFor = { downloadTotal(fast: $0, accurate: $1) + 700_000_000 }   // as if nothing were here
        window.memoryGB = { 16 }
        window.hasClassTimes = { false }
        window.folderWithRecordings = { nil }
        window.cloudClients = { .empty }
    }
    let groq = CloudClient(id: "groq", name: "Groq", kind: "openai", baseURL: "", model: "whisper-large-v3", language: "")
    let service = CloudStore(draft: nil, accurate: groq.id, clients: [groq])
    func page(_ name: String, _ kind: OnboardingWindow.Kind, _ n: Int, _ s: Setup = Setup(), _ more: () -> Void = {}) {
        window.begin(s, kind)
        window.showPage(n)
        more()
        pages += "--- \(name)\n\(window.plainText())\n"
        heights.append("\(name) \(Int(window.window.contentView?.frame.height ?? 0))")
        window.dumpImage(out.appendingPathComponent("\(name).png"))
        fresh()
    }
    func setup(_ change: (inout Setup) -> Void) -> Setup {
        var s = Setup()
        change(&s)
        return s
    }
    fresh()
    page("first-save", .first, OnboardPage.save)
    window.iCloudOn = { false }
    page("first-save-no-icloud", .first, OnboardPage.save, setup { $0.save = "local" })
    page("first-save-refused", .first, OnboardPage.save) {
        window.onFolder = { _, _, done in done("Lectern can't save in this folder. Choose another one, or allow it in System Settings, under Privacy & Security, Files & Folders.") }
        window.press("Continue")
        window.onFolder = { _, _, done in done(nil) }
    }
    window.folderWithRecordings = { iCloudMeetingsDirectory() }
    page("first-save-moved", .first, OnboardPage.save) { window.pick("This Mac only") }
    page("first-models", .first, OnboardPage.models)
    window.memoryGB = { 8 }
    page("first-models-8gb", .first, OnboardPage.models)
    window.freeBytes = { 3_100_000_000 }
    page("first-models-little-space", .first, OnboardPage.models)
    page("first-models-no-password", .first, OnboardPage.models) {
        window.onWake = { _, done in done("cancelled") }
        window.flip()
        window.press("Continue")
        window.onWake = { _, done in done("") }
    }
    let used = setup { $0.completed = true; $0.save = "folder"; $0.meetingsDir = "/Users/Shared/Lectures" }
    let shelves = { URL(fileURLWithPath: "/Users/Shared/Lectures") }
    window.folderWithRecordings = shelves
    page("setup-save", .setup, OnboardPage.save, used)
    window.folderWithRecordings = shelves
    page("setup-save-moved", .setup, OnboardPage.save, used) { window.pick("This Mac only") }
    page("setup-models", .setup, OnboardPage.models, used)
    window.cloudClients = { service }
    page("setup-models-cloud", .setup, OnboardPage.models, used)
    page("setup-models-own-pair", .setup, OnboardPage.models, setup { $0.completed = true; $0.fastModel = "v2"; $0.accurateModel = "qwen17-8bit" })
    page("setup-models-wake", .setup, OnboardPage.models, setup { $0.completed = true; $0.overnight = "wake" })
    page("setup-models-wake-off", .setup, OnboardPage.models, setup { $0.completed = true; $0.overnight = "wake" }) { window.flip() }
    page("setup-models-wake-useless", .setup, OnboardPage.models, setup { $0.completed = true; $0.overnight = "wake"; $0.accurateModel = "off" })
    page("setup-models-gpu", .setup, OnboardPage.models, setup { $0.completed = true; $0.host = "lab@gpu" })
    for n in OnboardPage.moreFlow { page("more-\(n)", .more, n) }
    save("pages.txt", pages)

    // MARK: walkthrough
    window.begin(Setup(), .first)
    window.showPage(OnboardPage.models)   // it follows that page
    window.readDownloads = { SetupDownloads(part: DownloadPart(bytes: 310_000_000, total: 626_000_000), line: "Downloading what transcripts need: 310 MB of 626 MB, about 2 minutes left.") }
    window.dumpTour(out)
    var tour = (try? String(contentsOf: out.appendingPathComponent("tour.txt"), encoding: .utf8)) ?? ""
    func scene(_ name: String, _ step: Int) {
        window.showTour(step, playing: false)
        tour += "--- \(name)\n\(window.plainText())\n"
        heights.append("\(name) \(Int(window.window.contentView?.frame.height ?? 0))")
        window.dumpImage(out.appendingPathComponent("\(name).png"))
    }
    window.readDownloads = { SetupDownloads(part: DownloadPart(bytes: 1_200_000_000, total: 4_773_000_000), draftsReady: true, line: "Downloading the overnight model: 1.2 GB of 4.8 GB, about 9 minutes left.") }
    scene("tour-drafts-ready", TourScene.draft)
    window.readDownloads = { SetupDownloads(part: DownloadPart(bytes: 40_000_000, total: 626_000_000), failed: true, line: "Waiting for the network to download what transcripts need.") }
    scene("tour-no-network", TourScene.record)
    window.readDownloads = { SetupDownloads(part: DownloadPart(bytes: 90_000_000, total: 626_000_000), failed: true, line: downloadSentence(night: false, .other)) }
    scene("tour-failed", TourScene.schedule)
    window.readDownloads = { SetupDownloads(part: DownloadPart(bytes: 0, total: 4_773_000_000), draftsReady: true, held: true, line: downloadSentence(night: true, .metered)) }
    scene("tour-hotspot", TourScene.record)
    var cut: [String] = window.stripCut ? ["on a hotspot"] : []
    for night in [false, true] {
        let waits = ["waiting for the network", downloadTimeText(20), downloadTimeText(3000)].map { ["\(formatDownloadBytes(575_000_000)) of \(formatDownloadBytes(626_000_000))", $0] }
        let lines = [.network, .disk(4_816_000_000), .other].map { downloadSentence(night: night, $0, free: 990_000_000) } + waits.map { downloadSentence(night: night, nil, how: $0) }
        for (i, line) in lines.enumerated() {
            window.readDownloads = { SetupDownloads(part: DownloadPart(bytes: 575_000_000, total: 626_000_000), draftsReady: night, failed: i < 3, line: line) }
            window.showTour(TourScene.schedule, playing: false)
            if window.stripCut { cut.append(line) }
        }
    }
    save("cut.txt", cut.joined(separator: "\n"))
    window.readDownloads = { SetupDownloads(ready: true) }
    scene("tour-all-here", TourScene.filed)
    window.memoryGB = { 8 }
    window.begin(Setup(), .tour)
    scene("tour-8gb", TourScene.overnight)
    fresh()

    // MARK: clicks
    // What the app is asked to do on each way through, with the buttons a person has.
    var lines: [String] = [], asked: [String] = []
    func check(_ name: String, _ ok: Bool) { lines.append("\(ok ? "ok" : "FAILED") \(name)\(ok ? "" : ": \(asked)")") }
    func shows(_ text: String) -> Bool { window.plainText().contains(text) }
    var folderSays: String?, wakeSays = "", notes: [String] = [], found: SetupTimetable?
    window.onFolder = { s, now, done in asked.append("folder \(s.save) \(now ? "now" : "with Save")"); done(folderSays) }
    window.onWake = { on, done in asked.append(on ? "wake" : "don't wake"); done(wakeSays) }
    window.onFinish = { s, _ in asked.append("finish \(s.accurateModel) \(s.overnight)"); return notes }
    window.onOpenLectern = { asked.append("open Lectern") }
    window.closeWindow = { asked.append("closed") }
    window.onTimetable = { url, done in asked.append("read \(url.lastPathComponent)"); done(found) }
    window.onShowWeek = { asked.append("week") }
    func start(_ kind: OnboardingWindow.Kind, _ s: Setup = Setup()) {
        asked = []
        window.begin(s, kind)
        if kind == .tour { window.showTour(0, playing: false) } else { window.showPage(OnboardPage.save) }
    }

    start(.first)
    folderSays = "Lectern can't save in this folder."
    window.press("Continue")
    check("a folder that can't be used keeps the page", asked == ["folder icloud now"] && shows("Lectern can't save in this folder.") && shows("Where should recordings go?"))
    folderSays = nil
    window.press("Continue")
    check("then the models", shows("Which model?") && !shows("Lectern can't save"))
    window.press("Continue")
    check("the second Continue applies everything, and the walkthrough starts", asked == ["folder icloud now", "folder icloud now", "finish cohere2 leave"] && shows("Add your timetable"))
    window.press("Back")
    check("Back from the first scene is the models", shows("Which model?") && window.setup.completed)
    window.press("Continue")
    asked = []
    window.press("Skip tour")
    check("Skip tour closes and opens Lectern", asked == ["closed", "open Lectern"])

    start(.first)
    window.press("Continue"); window.press("Continue")
    asked = []
    for title in ["Click the microphone to record", "A draft a few minutes after class", "Filed under its class", "A more accurate version overnight"] {
        window.press("Continue")
        check("next scene: \(title)", shows(title))
    }
    check("the last scene has no Continue and no Skip tour", !window.press("Continue") && !window.press("Skip tour"))
    window.press("Open Lectern")
    check("Open Lectern closes and opens it", asked == ["closed", "open Lectern"])

    start(.first)
    window.press("Not now")
    check("Not now only closes", asked == ["closed"])
    start(.first)
    window.press("Continue")
    window.cancel()
    check("so does Esc on the second page", asked == ["folder icloud now", "closed"])
    start(.first)
    window.press("Continue"); window.press("Continue")
    asked = []
    window.cancel()
    check("Esc in the walkthrough is Skip tour", asked == ["closed", "open Lectern"])

    start(.first)
    window.press("Continue")
    window.pick("Draft only")
    check("Draft only has no wake to ask about", !shows("wake at 1:30"))
    window.press("Continue")
    for _ in 0..<3 { window.press("Continue") }
    check("and four scenes", shows("Filed under its class") && window.press("Open Lectern") && asked.contains("finish off leave"))

    start(.first)
    window.press("Continue")
    window.flip()
    wakeSays = "cancelled"
    window.press("Continue")
    check("without the password there is no wake, and the page says so",
          asked == ["folder icloud now", "wake"] && shows("macOS did not get your password") && window.setup.overnight == "leave")
    window.press("Continue")
    check("and Continue goes on without it", asked.last == "finish cohere2 leave" && shows("Add your timetable"))
    wakeSays = ""
    start(.first)
    window.press("Continue")
    window.flip()
    window.press("Continue")
    check("with it the wake is set before setup is saved", asked == ["folder icloud now", "wake", "finish cohere2 wake"])
    start(.first)
    window.press("Continue")
    window.flip()
    window.pick("Draft only")
    window.press("Continue")
    check("a wake that Draft only has no use for isn't asked for", asked == ["folder icloud now", "finish off leave"])

    start(.setup, setup { $0.completed = true; $0.overnight = "wake" })
    window.press("Continue"); window.press("Save")
    check("Set up… with nothing changed asks for nothing and closes", asked == ["folder icloud with Save", "finish cohere2 wake", "closed"])
    window.iCloudOn = { false }
    start(.first, setup { $0.save = "icloud" })
    let stuck = !window.press("Continue")
    start(.setup, setup { $0.completed = true })
    check("without iCloud Drive a new Mac can't choose it, and one that saves there can still change its model",
          stuck && shows("iCloud Drive is turned off on this Mac.") && window.press("Continue") && shows("Which model?"))
    window.iCloudOn = { true }
    start(.setup, setup { $0.completed = true; $0.overnight = "wake" })
    window.press("Continue")
    window.flip()
    notes = ["The transcriber's agents were not installed."]
    window.press("Save")
    check("switching the wake off removes it, and what is worth saying is said",
          asked == ["folder icloud with Save", "don't wake", "finish cohere2 leave"] && shows("The transcriber's agents were not installed.") && window.press("Close"))
    notes = []
    start(.setup, setup { $0.completed = true; $0.overnight = "wake" })
    window.press("Continue")
    window.pick("Draft only")
    check("a wake that is set keeps its switch with Draft only", shows("Nothing runs at night with this choice") && window.stateOfSwitch == .on)
    window.press("Save")
    check("and Save asks for no password", asked == ["folder icloud with Save", "finish off wake", "closed"])
    start(.setup, setup { $0.completed = true; $0.overnight = "wake" })
    window.press("Continue")
    window.pick("Draft only")
    window.flip()
    wakeSays = "cancelled"
    window.press("Save")
    check("switched off without the password it stays on", asked.last == "don't wake" && shows("This Mac still wakes at 1:30") && window.stateOfSwitch == .on)
    window.press("Save")
    check("and the next Save goes on", asked.suffix(2) == ["finish off wake", "closed"])
    start(.setup, setup { $0.completed = true; $0.overnight = "skip" })
    window.press("Continue")
    check("Fast drafts only is Draft only on this page, with no wake to ask about", window.isPicked("Draft only") && window.stateOfSwitch == nil)
    window.press("Save")
    check("and Save leaves it as it was", asked == ["folder icloud with Save", "finish cohere2 skip", "closed"])
    start(.setup, setup { $0.completed = true; $0.overnight = "skip" })
    window.press("Continue")
    window.pick("Cohere Transcribe 2.0")
    let again = window.isPicked("Cohere Transcribe 2.0") && !window.isPicked("Draft only")
    window.flip()
    window.press("Save"); window.press("Save")
    check("the model it was saved with brings the overnight version back, also without the password for the wake",
          again && asked == ["folder icloud with Save", "wake", "finish cohere2 leave", "closed"])
    wakeSays = ""
    window.cloudClients = { service }
    start(.setup, setup { $0.completed = true })
    window.press("Continue")
    window.pick("Draft only")
    check("a cloud client keeps its pass whatever is picked, and the page says so",
          shows("Groq makes the accurate version, so the sound of every lecture goes there, whatever you pick here.") && shows("nothing overnight on this Mac"))
    window.pick("Cohere Transcribe 2.0")
    let noWake = window.isPicked("Cohere Transcribe 2.0") && window.stateOfSwitch == nil
    window.begin(setup { $0.completed = true }, .more)
    window.showPage(OnboardPage.overnight)
    let byDay = shows("Groq makes the accurate version as soon as a draft is ready, by day too.") && !window.press("Wake it at 1:30")
    window.showPage(OnboardPage.host)
    let elsewhere = shows("Groq makes the accurate version, without another machine.") && !shows("The accurate pass runs here.")
    window.showPage(OnboardPage.review)
    check("it works by day, so nothing asks to wake this Mac for it", noWake && byDay && shows("Groq makes the accurate version as soon as a draft is ready."))
    window.begin(setup { $0.completed = true; $0.accurateModel = "off" }, .more)
    window.showPage(OnboardPage.host)
    check("and no page says that the accurate pass runs here, or that there is none",
          elsewhere && shows("Groq makes the accurate version, so there is nothing to send to another machine."))
    window.begin(setup { $0.completed = true; $0.when = "overnight" }, .more)
    window.showPage(OnboardPage.overnight)
    check("except for a draft that waits for the night", shows("the draft waits for 1:00–7:00 on this Mac") && window.press("Wake it at 1:30"))
    window.showPage(OnboardPage.when)
    let soon = window.press("Soon")
    window.showPage(OnboardPage.overnight)
    check("a draft that no longer waits takes that wake back", soon && window.setup.overnight == "leave")
    window.begin(setup { $0.completed = true; $0.fastModel = "cohere-nano"; $0.accurateModel = "cohere2"; $0.host = "lab@gpu" }, .more)
    window.showPage(OnboardPage.review)
    check("and no recording is said to go to a GPU machine that has nothing to do", shows("Accurate pass: Groq.") && !shows("over SSH"))
    window.cloudClients = { .empty }
    // A Mac that still wakes: the password was refused in More settings…, or an older Lectern left the wake on.
    window.wakesNow = { true }
    let drafts = setup { $0.completed = true; $0.overnight = "skip" }
    start(.setup, drafts)
    window.press("Continue")
    check("Fast drafts only doesn't hide a wake that is still on", window.stateOfSwitch == .on)
    window.press("Save")
    check("and Save leaves both alone", asked == ["folder icloud with Save", "finish cohere2 skip", "closed"])
    start(.setup, drafts)
    window.press("Continue")
    window.flip()
    window.press("Save")
    check("until it is switched off", asked == ["folder icloud with Save", "don't wake", "finish cohere2 skip", "closed"])
    start(.first)
    window.press("Continue"); window.press("Continue")
    check("a first setup keeps the wake an earlier Lectern left, without the password", asked == ["folder icloud now", "finish cohere2 wake"])
    window.wakesNow = wakeIsSet
    var answer: ((String) -> Void)?
    window.onWake = { _, done in asked.append("asks"); answer = done }
    start(.setup, setup { $0.completed = true })
    window.press("Continue")
    window.flip()
    window.press("Save")
    window.flip()
    window.cancel()
    check("while macOS asks for the password, the switch stays and the window can't be closed",
          asked == ["folder icloud with Save", "asks"] && window.stateOfSwitch == .on && !window.press("Save") && !window.press("Back") && !window.windowShouldClose(window.window))
    answer?("")
    check("and the answer finishes it", asked.suffix(2) == ["finish cohere2 wake", "closed"] && window.windowShouldClose(window.window))
    /// The night's page of More settings…, and on to the summary.
    func more(_ s: Setup, _ choice: String) {
        asked = []
        window.begin(setup { $0 = s; $0.completed = true; $0.accurateModel = "cohere2" }, .more)
        window.showPage(OnboardPage.overnight)
        window.press(choice)
        window.press("Continue"); window.press("Continue")
    }
    more(Setup(), "Wake it at 1:30")
    window.press("Finish")
    let waiting = asked == ["asks"] && !window.press("Finish") && !window.windowShouldClose(window.window)
    answer?("")
    check("More settings… waits for the password too, before it saves", waiting && asked == ["asks", "finish cohere2 wake", "closed"])
    window.onWake = { on, done in asked.append(on ? "wake" : "don't wake"); done(wakeSays) }
    wakeSays = "cancelled"
    more(setup { $0.overnight = "wake" }, "I'll leave it awake")
    window.press("Finish")
    check("without it the rest is saved, and it says what is not",
          asked == ["don't wake", "finish cohere2 leave"] && shows("This Mac still wakes at 1:30 (cancelled).") && window.press("Close"))
    wakeSays = ""
    more(setup { $0.overnight = "wake" }, "Wake it at 1:30")
    window.press("Finish")
    check("a wake that stays as it is asks for none", asked == ["finish cohere2 wake", "closed"])

    start(.tour, setup { $0.completed = true; $0.overnight = "skip" })
    for _ in 0..<3 { window.press("Continue") }
    check("a replay without an overnight pass has no scene about it", shows("Filed under its class") && window.press("Done"))
    window.hasClassTimes = { true }
    start(.tour, setup { $0.completed = true })
    check("a replay with class times takes no file", shows("Change yours on the Schedule page.") && !shows("Choose file…") && window.stage?.onFile == nil)
    for _ in 0..<4 { window.press("Continue") }
    window.press("Done")
    check("and ends with Done, with nothing written", asked == ["closed"])
    start(.tour, setup { $0.completed = true })
    window.press("Close")
    check("Close leaves it at once", asked == ["closed"])
    start(.tour, setup { $0.completed = true })
    window.arrow(1); window.arrow(1); window.arrow(-1)
    check("the arrow keys turn the scenes", shows("Click the microphone to record"))
    window.arrow(-1); window.arrow(-1)
    check("and stop at the first", shows("Add your timetable") && asked.isEmpty)
    window.arrow(1); window.arrow(1)
    let soonTitle = shows("A draft a few minutes after class")
    start(.tour, setup { $0.completed = true; $0.when = "overnight" })
    window.arrow(1); window.arrow(1)
    check("a draft that is written at night is not promised after class", soonTitle && shows("First a draft") && !shows("a few minutes after class"))
    for _ in 0..<6 { window.arrow(1) }
    check("and at the last", shows("A more accurate version overnight") && asked.isEmpty)
    window.hasClassTimes = { false }
    let ready = !shows("Finish setting up")
    start(.tour)
    for _ in 0..<4 { window.press("Continue") }
    check("a replay after Not now says what the overnight version waits for",
          ready && shows("It needs a model first: choose Finish setting up Lectern… in the menu bar.") && window.press("Done") && asked == ["closed"])
    // Who gets the audio, and who marks the speakers.
    window.cloudClients = { service }
    start(.tour, setup { $0.completed = true; $0.accurateModel = "off" })
    window.press("Continue"); window.press("Continue")
    let written = shows("Lectern writes out the lecture on this Mac") && !shows("No transcription service")
    window.press("Continue"); window.press("Continue")
    check("with a cloud service for the accurate pass, no scene says that none gets the audio", written && shows("on the machine or service you chose"))
    window.cloudClients = { CloudStore(draft: groq.id, accurate: nil, clients: [groq]) }
    start(.tour, setup { $0.completed = true })
    window.press("Continue"); window.press("Continue")
    check("and a service that writes the draft doesn't mark who spoke", shows("The service you chose writes out the lecture, and Lectern marks who spoke on this Mac."))
    window.cloudClients = { .empty }

    // MARK: a timetable
    start(.first)
    window.press("Continue"); window.press("Continue")
    asked = []
    let ics = out.appendingPathComponent("week.ics")
    save("week.ics", "BEGIN:VCALENDAR")
    let png = Data([0x89, 0x50, 0x4E, 0x47])
    func kind(_ dropped: DroppedTimetable?) -> String {
        switch dropped {
        case .file(let url)?: return url.lastPathComponent
        case .picture(let name, _)?: return name
        case .promise?: return "promise"
        case nil: return "nothing"
        }
    }
    func only(_ types: NSPasteboard.PasteboardType...) -> (NSPasteboard.PasteboardType) -> Data? { { types.contains($0) ? png : nil } }
    check("a drag can bring a file, the thumbnail of a screenshot or a picture, in that order",
          [kind(DroppedTimetable(file: ics, promise: NSFilePromiseReceiver(), data: only(.png))), kind(DroppedTimetable(file: nil, promise: NSFilePromiseReceiver(), data: only(.tiff))),
           kind(DroppedTimetable(file: nil, promise: nil, data: only(.tiff, .png))), kind(DroppedTimetable(file: nil, promise: nil, data: only(.pdf))),
           kind(DroppedTimetable(file: nil, promise: nil, data: only(.string)))] == ["week.ics", "promise", "timetable.png", "timetable.pdf", "nothing"])
    let board = NSPasteboard(name: NSPasteboard.Name("lectern-selftest-\(getpid())"))
    defer { board.releaseGlobally() }
    board.clearContents()
    if board.setData(png, forType: .png), board.data(forType: .png) != nil {    // no pasteboard in the test bed's sandbox
        var kinds = [kind(DroppedTimetable(board))]
        board.clearContents()
        board.writeObjects([ics as NSURL])
        kinds.append(kind(DroppedTimetable(board)))
        board.clearContents()
        board.setString("MATH101 Monday 10:00", forType: .string)
        kinds.append(kind(DroppedTimetable(board)))
        check("and they are found on a pasteboard", kinds == ["timetable.png", "week.ics", "nothing"])
    }
    _ = window.stage?.take(.file(ics))
    check("a file without classes leaves the scene as it is", asked == ["read week.ics"] && shows("Add your timetable") && fm.fileExists(atPath: ics.path))
    var later: ((SetupTimetable?) -> Void)?, picture: URL?
    window.onTimetable = { url, done in picture = url; later = done }
    _ = window.stage?.take(.picture("timetable.png", png))
    check("a picture without a file gets one", picture?.lastPathComponent == "timetable.png" && picture.map { fm.fileExists(atPath: $0.path) } == true)
    scene("tour-reading", TourScene.schedule)
    check("one timetable at a time", window.stage?.reading == "timetable.png" && window.stage?.take(.file(ics)) == false)
    window.press("Continue")
    check("and the walkthrough goes on meanwhile", shows("Click the microphone to record"))
    later?(SetupTimetable(classes: ["CS110", "MATH101", "PHYS110"], hasDates: false))
    check("the picture is gone again", picture.map { fm.fileExists(atPath: $0.path) } == false && shows("Click the microphone to record"))
    window.press("Back")
    scene("tour-classes", TourScene.schedule)
    check("the classes are there on the way back", shows("Your classes are in") && shows("CS110, MATH101, and PHYS110.") && shows("set the first day"))
    window.press("Check the week…")
    check("Check the week… opens it", asked.last == "week")
    window.timetableChanged(["MATH101", "PHYS110"])
    check("and what is corrected there is corrected here", shows("MATH101 and PHYS110.") && !shows("CS110"))
    let mine = out.appendingPathComponent("lectern-timetable-2026/week.ics")
    try? fm.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data().write(to: mine)
    TourStage.discard(mine)
    check("only a folder Lectern made is removed", fm.fileExists(atPath: mine.path))
    start(.tour, setup { $0.completed = true })
    window.onTimetable = { _, done in window.hasClassTimes = { true }; done(SetupTimetable(classes: ["MATH101"], hasDates: false)) }
    _ = window.stage?.take(.file(ics))
    check("after a timetable in a replay the week can be checked, and a better file is taken", shows("Check the week…") && window.stage?.onFile != nil)
    window.hasClassTimes = { false }

    // MARK: class files
    let lists = out.appendingPathComponent("lists/Vocab"), read = out.appendingPathComponent("lists/course")
    for dir in [lists, read] { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    save("lists/course/syllabus.txt", fixture)
    save("lists/Vocab/MATH101.txt", "@match: MATH101\n")
    save("lists/Vocab/Calculus.txt", "@match: Calc, MATH 102\nlimit\n")
    let made = writeWordLists(setup {
        $0.useWordBank = true
        $0.classes = [SetupClass(name: "MATH101", match: "Linear Algebra, math101", folder: read.path), SetupClass(name: "Calculus", match: "Calc", folder: read.path)]
    }, root: lists.deletingLastPathComponent())
    let words = (try? String(contentsOf: lists.appendingPathComponent("MATH101.txt"), encoding: .utf8)) ?? ""
    check("a class that was only recorded gets its word list, and keeps its name: \(made)",
          words.contains("@match: MATH101, Linear Algebra\n") && words.contains("moment of inertia"))
    check("a list somebody wrote stays as it is",
          (try? String(contentsOf: lists.appendingPathComponent("Calculus.txt"), encoding: .utf8)) == "@match: Calc, MATH 102\nlimit\n")
    check("a course code is found with and without its space", vocabClasses(lists)["MATH102"] == "Calculus" && vocabClasses(lists)["MATH 102"] == "Calculus")

    // MARK: what surrounds them
    let same = Set(heights.filter { !$0.hasPrefix("more-") }.compactMap { $0.split(separator: " ").last })
    check("one height from the first page to the last scene: \(heights.filter { !$0.hasPrefix("more-") }.joined(separator: ", "))", same.count == 1)
    let every = "Repeating power events:\n  wakepoweron at 1:30AM every day\n"
    check("a wake is told apart from somebody else's",
          [nightlyWake("Scheduled power events:\n [0]  wake at 12/22/2026 03:12:00 by 'com.apple.alarm'\n"), nightlyWake(every),
           nightlyWake("Repeating power events:\n  wakepoweron at 7:00AM weekdays only\n"), nightlyWake(every + "  sleep at 11:00PM every day\n")] == [.none, .ours, .other, .other])
    // Setting it, with stand-ins for pmset and the password.
    func wake(_ on: Bool, now: String, _ status: Int32 = 0, _ err: String = "") -> (said: String, asked: [String]) {
        var asked: [String] = []
        let said = setNightlyWake(on) { tool, args in
            if tool == "/usr/bin/pmset" { return (0, now, "") }
            asked.append(args.last ?? "")
            return (status, "", err)
        }
        return (said, asked)
    }
    let six = "Repeating power events:\n  wakepoweron at 6:00AM every day\n"
    let set = wake(true, now: ""), over = wake(true, now: six), back = wake(false, now: every)
    check("the wake is set and taken back, with one password each",
          [set, over, back].allSatisfy { $0.said.isEmpty && $0.asked.count == 1 && $0.asked[0].hasSuffix("with administrator privileges") }
              && set.asked[0].contains("\"/usr/bin/pmset repeat wakeorpoweron MTWRFSU 01:30:00\"") && set.asked == over.asked
              && back.asked[0].contains("\"/usr/bin/pmset repeat cancel\""))
    check("no password when it is as wanted, or the wake is somebody else's",
          [wake(true, now: every), wake(false, now: ""), wake(false, now: six)].allSatisfy { $0.said.isEmpty && $0.asked.isEmpty })
    check("a refused password is told apart from another problem",
          [wake(true, now: "", 1, "execution error: User canceled. (-128)").said, wake(false, now: every, 1, "pmset: not permitted").said, wake(true, now: "", 3).said]
              == ["cancelled", "pmset: not permitted", "osascript exited 3"])
    let library = out.appendingPathComponent("library")
    _ = makeMeetingsFolders(library)
    var counts = [recordingsOnDisk(library)]
    save("library/Transcripts/index.json", "[]")
    save("library/Inbox/.DS_Store", "")
    counts.append(recordingsOnDisk(library))
    save("library/Processed/lecture.m4a", "audio")
    counts.append(recordingsOnDisk(library))
    check("the empty catalog of a first run is no recording", counts == [false, false, true])
    let shelf = out.appendingPathComponent("shelf/Lectures")
    let first = makeMeetingsFolders(shelf), second = makeMeetingsFolders(shelf)
    save("shelf/Lectures/Inbox/kept.m4a", "audio")
    removeMadeFolders(first.made)
    check("trying a folder makes the library's folders, and takes back the empty ones",
          first.problem == nil && first.made.count == 6 && second.made.isEmpty
              && fm.fileExists(atPath: shelf.appendingPathComponent("Inbox/kept.m4a").path) && !fm.fileExists(atPath: shelf.appendingPathComponent("Vocab").path))
    let locked = out.appendingPathComponent("locked")
    try? fm.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
    check("a folder on a disk that isn't connected is no matter of permission",
          makeMeetingsFolders(URL(fileURLWithPath: "/Volumes/No such disk/Lectures")).problem == "The disk “No such disk” is not connected. Connect it, or choose another folder.")
    check("a folder that can't be written is named as one", makeMeetingsFolders(locked.appendingPathComponent("Lectures")).problem?.hasPrefix("Lectern can't save in this folder. Choose another one") == true)
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
    save("flow.txt", lines.joined(separator: "\n") + "\n")
    save("tour.txt", tour)

    // The same in dark mode, where a colour that is right on white can disappear.
    window.readDownloads = { SetupDownloads(part: DownloadPart(bytes: 310_000_000, total: 626_000_000), line: "Downloading what transcripts need: 310 MB of 626 MB, about 2 minutes left.") }
    for (name, page) in [("dark-save", OnboardPage.save), ("dark-models", OnboardPage.models)] {
        window.begin(Setup(), .first)
        window.showPage(page)
        window.dumpImage(out.appendingPathComponent("\(name).png"), dark: true)
    }
    window.showTour(TourScene.record, playing: false)
    window.dumpImage(out.appendingPathComponent("dark-tour.png"), dark: true)

    // Which launch asks, for a Mac with no setup.json, an unfinished one, and a finished one.
    func launch(_ saved: Setup?) -> String {
        [false, true].flatMap { installed in [false, true].map { setupAtLaunch(saved: saved, installed: installed, used: $0).rawValue } }.joined(separator: " ")
    }
    save("launch.txt", "none: \(launch(nil))\nunfinished: \(launch(Setup()))\nnot now: \(launch(setup { $0.notNow = true }))\n"
        + "finished: \(launch(setup { $0.completed = true }))\n")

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
    window.begin(sample, .more)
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
    save("apply.txt", applySetup(sample).joined(separator: "\n"))
}

// Advanced settings…: the tuning knobs that used to be environment variables passed to install.sh.
// A value lands in the launchd agents' environment (both transcriber passes, or the watchdog) and in
// setup.json's "advanced", so `--apply-setup` puts it back after a reinstall. An empty field, or the
// default, removes the key: the scripts then use their own default.
import Cocoa

struct AdvancedKnob {
    enum Kind { case int, number, text, choice([String]) }
    let key: String
    let fallback: String
    let label: String
    let help: String
    let kind: Kind
    var watchdog = false
}

struct AdvancedSection {
    let title: String
    let knobs: [AdvancedKnob]
}

let advancedSections: [AdvancedSection] = [
    AdvancedSection(title: "Transcription", knobs: [
        AdvancedKnob(key: "DIARIZER", fallback: "pyannote", label: "Speaker labels",
                     help: "pyannote: any number of speakers, and it uses a headcount in the file name (\"4 people\"). nemotron: NVIDIA Nemotron 3, at most 8 speakers, ignores the headcount.",
                     kind: .choice(["pyannote", "nemotron"])),
        AdvancedKnob(key: "SETTLE_SECONDS", fallback: "60", label: "Wait for a file to finish (seconds)",
                     help: "A file must be unchanged this long before it is transcribed, so a recording still being written or synced is left alone.",
                     kind: .int),
        AdvancedKnob(key: "VOCAB_MIN_SIM", fallback: "0.85", label: "Word list match (0–1)",
                     help: "How closely a heard word must match a word-list term before it is swapped for it.",
                     kind: .number),
        AdvancedKnob(key: "SLIDE_TERMS", fallback: "0", label: "Slide words as hints",
                     help: "1: the matched slides' distinctive words are added to the accurate pass's hints.",
                     kind: .choice(["0", "1"])),
    ]),
    AdvancedSection(title: "Sorting into classes", knobs: [
        AdvancedKnob(key: "CLASSIFY_MARGIN", fallback: "2.0", label: "Margin over the runner-up",
                     help: "How clearly the best class must beat the next one before a recording is sorted by what was said.",
                     kind: .number),
        AdvancedKnob(key: "CLASSIFY_MIN_SCORE", fallback: "0.8", label: "Least score",
                     help: "The least a class must score at all before a recording is sorted into it.",
                     kind: .number),
        AdvancedKnob(key: "CLASSIFY_BREADTH", fallback: "10", label: "Terms for a full score",
                     help: "Different class terms that must be heard for a full score.",
                     kind: .int),
        AdvancedKnob(key: "SEM_MIN", fallback: "0.55", label: "Semantic similarity",
                     help: "How close what was said must be to a class, from 0 to 1, before that class is chosen. The Mac's own sentence embedding; nothing is uploaded.",
                     kind: .number),
        AdvancedKnob(key: "SEM_GAP", fallback: "0.05", label: "Semantic gap",
                     help: "How far the nearest class must be ahead of the next one. Below this, the recording stays unsorted.",
                     kind: .number),
        AdvancedKnob(key: "TIMETABLE_WINDOW", fallback: "25", label: "Timetable window (minutes)",
                     help: "Minutes either side of a start time that count as the same weekly slot.",
                     kind: .int),
        AdvancedKnob(key: "TIMETABLE_MIN", fallback: "2", label: "Recordings to learn a slot",
                     help: "Earlier recordings of a class needed in a weekly slot before the slot alone sorts a recording.",
                     kind: .int),
    ]),
    AdvancedSection(title: "Claude", knobs: [
        AdvancedKnob(key: "CLASSIFIER_MODEL", fallback: "haiku", label: "Sorting model",
                     help: "The model `claude -p` uses to sort (Settings → General turns sorting on).",
                     kind: .text),
        AdvancedKnob(key: "CLASSIFIER_MIN_CONFIDENCE", fallback: "0.7", label: "Least confidence (0–1)",
                     help: "Below this, Claude's answer counts as \"don't know\" and the recording stays unsorted.",
                     kind: .number),
        AdvancedKnob(key: "CLASSIFIER_TIMEOUT", fallback: "90", label: "Sorting timeout (seconds)",
                     help: "How long to wait for Claude before sorting with the timetable and word lists.",
                     kind: .int),
        AdvancedKnob(key: "NOTES_MODEL", fallback: "sonnet", label: "Notes model",
                     help: "The model that writes study notes (Settings → General turns notes on).",
                     kind: .text),
        AdvancedKnob(key: "NOTES_PER_RUN", fallback: "4", label: "Notes per run",
                     help: "How many lectures get notes in one run.",
                     kind: .int),
        AdvancedKnob(key: "NOTES_TIMEOUT", fallback: "420", label: "Notes timeout (seconds)",
                     help: "How long one lecture's notes may take.",
                     kind: .int),
        AdvancedKnob(key: "CLAUDE_BIN", fallback: "", label: "Claude Code CLI",
                     help: "Where the claude program is. Empty: found on its own (~/.local/bin/claude, or PATH).",
                     kind: .text),
    ]),
    AdvancedSection(title: "GPU machine", knobs: [
        AdvancedKnob(key: "ACCURATE_REMOTE_DIR", fallback: "meeting-asr", label: "Folder on the machine",
                     help: "The folder under its home that holds venv/ and jobs/.",
                     kind: .text),
        AdvancedKnob(key: "ACCURATE_WAIT_MINUTES", fallback: "10", label: "Wait for results (minutes)",
                     help: "How long one run keeps collecting the jobs it sent before the next scheduled run takes over.",
                     kind: .int),
    ]),
    AdvancedSection(title: "Watchdog", knobs: [
        AdvancedKnob(key: "STUCK_MINUTES", fallback: "120", label: "Stuck in the Inbox (minutes)",
                     help: "How long a recording may wait in the Inbox before a notification.",
                     kind: .int, watchdog: true),
        AdvancedKnob(key: "STALE_MINUTES", fallback: "60", label: "Transcriber quiet (minutes)",
                     help: "How long this Mac may be awake without the draft pass finishing a run.",
                     kind: .int, watchdog: true),
        AdvancedKnob(key: "DRAFT_DAYS", fallback: "3", label: "Draft for too long (days)",
                     help: "Days a lecture may stay a draft before a notification.",
                     kind: .int, watchdog: true),
        AdvancedKnob(key: "REPEAT_HOURS", fallback: "6", label: "Repeat after (hours)",
                     help: "Hours between notifications about the same problem (drafts: once a day).",
                     kind: .int, watchdog: true),
    ]),
]

let advancedKnobs: [AdvancedKnob] = advancedSections.flatMap { $0.knobs }

/// The advanced values for the transcriber's two agents.
func pipelineAdvanced(_ values: [String: String]) -> [String: String] {
    let keys = Set(advancedKnobs.filter { !$0.watchdog }.map { $0.key })
    return values.filter { keys.contains($0.key) }
}

/// The advanced values for the watchdog's agent.
func watchdogAdvanced(_ values: [String: String]) -> [String: String] {
    let keys = Set(advancedKnobs.filter { $0.watchdog }.map { $0.key })
    return values.filter { keys.contains($0.key) }
}

/// What a knob is set to now: the installed agent first (it is what runs), then setup.json. "" = the default.
func currentAdvancedValue(_ knob: AdvancedKnob) -> String {
    let agent = knob.watchdog ? "meeting-transcriber.watchdog"
        : (knob.key.hasPrefix("ACCURATE_") ? "meeting-transcriber.nightly" : "meeting-transcriber")
    var v = launchAgentEnv(agent, knob.key)
    if v.isEmpty { v = loadSetup()?.advanced[knob.key] ?? "" }
    return v == knob.fallback ? "" : v
}

/// Checks the values; nil means they are fine, otherwise what is wrong.
func advancedProblem(_ values: [String: String]) -> String? {
    for knob in advancedKnobs {
        guard let v = values[knob.key], !v.isEmpty else { continue }
        switch knob.kind {
        case .int: if Int(v) == nil || Int(v)! < 0 { return "\(knob.label): a whole number, please." }
        case .number: if Double(v) == nil { return "\(knob.label): a number, please." }
        case .choice(let options): if !options.contains(v) { return "\(knob.label): one of \(options.joined(separator: ", "))." }
        case .text: if v.contains("\n") { return "\(knob.label): one line, please." }
        }
    }
    return nil
}

/// Saves the values (key → raw field text) to setup.json and the agents. Returns what to tell the user.
func saveAdvanced(_ raw: [String: String]) -> [String] {
    var chosen: [String: String] = [:]
    for knob in advancedKnobs {
        let v = (raw[knob.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !v.isEmpty && v != knob.fallback { chosen[knob.key] = v }
    }
    let before = Dictionary(uniqueKeysWithValues: advancedKnobs.map { ($0.key, currentAdvancedValue($0)) })
    var s = loadSetup() ?? Setup()
    s.advanced = chosen
    writeSetup(s)
    func changed(_ watchdog: Bool) -> Bool {
        advancedKnobs.contains { $0.watchdog == watchdog && (before[$0.key] ?? "") != (chosen[$0.key] ?? "") }
    }
    let pipelineKeys = advancedKnobs.filter { !$0.watchdog }.map { $0.key }
    let watchdogKeys = advancedKnobs.filter { $0.watchdog }.map { $0.key }
    var notes: [String] = []
    if changed(false) {
        let updates = pipelineAdvanced(chosen)
        let removing = pipelineKeys.filter { updates[$0] == nil }
        let fast = patchLaunchAgent("meeting-transcriber", updates: updates, removing: removing, inbox: nil)
        _ = patchLaunchAgent("meeting-transcriber.nightly", updates: updates, removing: removing, inbox: nil)
        if !fast { notes.append("Saved. The transcriber isn't installed yet: it gets these when Lectern installs it.") }
    }
    if changed(true) {
        let updates = watchdogAdvanced(chosen)
        let ok = patchLaunchAgent("meeting-transcriber.watchdog", updates: updates,
                                  removing: watchdogKeys.filter { updates[$0] == nil }, inbox: nil)
        if !ok { notes.append("Saved. The watchdog isn't installed yet: it gets these when Lectern installs it.") }
    }
    return notes
}

final class AdvancedWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    private var fields: [String: NSTextField] = [:]
    private var popups: [String: NSPopUpButton] = [:]
    private let message = NSTextField(labelWithString: "")
    private let width: CGFloat = 600

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 620),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Advanced settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: width, height: 360)
        build()
    }

    private func wrap(_ text: String, size: CGFloat, color: NSColor = .labelColor, weight: NSFont.Weight = .regular) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.preferredMaxLayoutWidth = width - 60
        return l
    }

    private func build() {
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 10
        list.edgeInsets = NSEdgeInsets(top: 18, left: 24, bottom: 18, right: 24)
        list.addArrangedSubview(wrap("Most people never need these. Set up… has the everyday choices. An empty field uses the default shown in grey.", size: 12, color: .secondaryLabelColor))
        list.setCustomSpacing(18, after: list.arrangedSubviews.last!)
        for section in advancedSections {
            let title = hstack([sectionTitle(section.title)], spacing: 0)
            title.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
            list.addArrangedSubview(title)
            list.setCustomSpacing(6, after: title)
            let card = CardView()
            for knob in section.knobs {
                let control: NSView
                if case .choice(let options) = knob.kind {
                    let p = NSPopUpButton()
                    p.addItems(withTitles: options.map { $0 == knob.fallback ? "\($0) (default)" : $0 })
                    for (i, o) in options.enumerated() { p.item(at: i)?.representedObject = o }
                    let now = currentAdvancedValue(knob)
                    p.selectItem(at: options.firstIndex(of: now.isEmpty ? knob.fallback : now) ?? 0)
                    if #available(macOS 26, *) { p.bezelStyle = .glass; p.borderShape = .capsule }
                    popups[knob.key] = p
                    control = p
                } else {
                    let t = NSTextField()
                    t.placeholderString = knob.fallback.isEmpty ? "automatic" : knob.fallback
                    t.stringValue = currentAdvancedValue(knob)
                    t.font = .systemFont(ofSize: 13)
                    t.alignment = knob.kind.isText ? .left : .right
                    t.bezelStyle = .roundedBezel
                    t.translatesAutoresizingMaskIntoConstraints = false
                    t.widthAnchor.constraint(equalToConstant: knob.kind.isText ? 200 : 90).isActive = true
                    fields[knob.key] = t
                    control = t
                }
                card.add(formRow(knob.label, subtitle: knob.help + "  (\(knob.key))", accessory: control, titleWeight: .medium),
                         vertical: 10)
            }
            list.addArrangedSubview(card)
            card.widthAnchor.constraint(equalToConstant: width - 48).isActive = true
            list.setCustomSpacing(22, after: card)
        }
        list.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let defaults = glassButton("Use defaults", target: self, action: #selector(useDefaults))
        let cancel = glassButton("Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let save = glassButton("Save", role: .primary, target: self, action: #selector(saveClicked))
        save.keyEquivalent = "\r"
        message.font = .systemFont(ofSize: 12)
        message.lineBreakMode = .byTruncatingTail
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let gap = NSView()
        gap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [defaults, message, gap, cancel, save])
        footer.alignment = .centerY
        footer.spacing = 8
        footer.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 14, right: 20)
        footer.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(scroll)
        content.addSubview(line)
        content.addSubview(footer)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: line.topAnchor),
            line.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            list.topAnchor.constraint(equalTo: doc.topAnchor),
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        window.contentView = content
    }

    func show() {
        reload()
        message.stringValue = ""
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The fields as the agents have them now.
    func reload() {
        for knob in advancedKnobs {
            if let t = fields[knob.key] { t.stringValue = currentAdvancedValue(knob) }
            if let p = popups[knob.key], case .choice(let options) = knob.kind {
                let now = currentAdvancedValue(knob)
                p.selectItem(at: options.firstIndex(of: now.isEmpty ? knob.fallback : now) ?? 0)
            }
        }
    }

    func values() -> [String: String] {
        var out: [String: String] = [:]
        for (k, t) in fields { out[k] = t.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        for (k, p) in popups { out[k] = p.selectedItem?.representedObject as? String ?? "" }
        return out
    }

    func set(_ key: String, _ value: String) {
        fields[key]?.stringValue = value
        if let p = popups[key], let i = p.itemArray.firstIndex(where: { ($0.representedObject as? String) == value }) { p.selectItem(at: i) }
    }

    func plainText() -> String {
        var lines: [String] = []
        func walk(_ v: NSView) {
            if let t = v as? NSTextField { lines.append(t.stringValue.isEmpty ? "[\(t.placeholderString ?? "")]" : t.stringValue); return }
            if let b = v as? NSPopUpButton { lines.append("[popup] \(b.titleOfSelectedItem ?? "")"); return }
            if let b = v as? NSButton { if !b.title.isEmpty { lines.append(b.title) }; return }
            v.subviews.forEach(walk)
        }
        walk(window.contentView!)
        return lines.joined(separator: "\n")
    }

    @objc private func useDefaults() {
        for knob in advancedKnobs { set(knob.key, knob.kind.isChoice ? knob.fallback : "") }
        message.textColor = .secondaryLabelColor
        message.stringValue = "Defaults filled in. Save to use them."
    }

    @objc private func cancel() { window.close() }

    @objc private func saveClicked() {
        let v = values()
        if let problem = advancedProblem(v) {
            message.textColor = .systemRed
            message.stringValue = problem
            return
        }
        let notes = saveAdvanced(v)
        if notes.isEmpty {
            window.close()
        } else {
            message.textColor = .systemOrange
            message.stringValue = notes.joined(separator: " ")
        }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

extension AdvancedKnob.Kind {
    var isText: Bool { if case .text = self { return true } else { return false } }
    var isChoice: Bool { if case .choice = self { return true } else { return false } }
}

// MARK: self-test

/// `--selftest-advanced <folder>`: the window's rows, a bad value refused, and a save that reaches
/// setup.json and the stub agents. Needs LAUNCH_AGENTS_DIR and SETUP_FILE.
func runAdvancedSelftest(_ out: URL) {
    let fm = FileManager.default
    try? fm.createDirectory(at: out, withIntermediateDirectories: true)
    try? fm.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
    for (suffix, envVars) in [("meeting-transcriber", ["DIARIZER": "pyannote", "CLASSIFY_MARGIN": "3.0"]),
                              ("meeting-transcriber.nightly", ["DIARIZER": "pyannote", "CLASSIFY_MARGIN": "3.0"]),
                              ("meeting-transcriber.watchdog", ["STUCK_MINUTES": "120"])] {
        let root: [String: Any] = ["Label": "com.\(NSUserName()).\(suffix)", "EnvironmentVariables": envVars]
        (root as NSDictionary).write(to: launchAgentsDir.appendingPathComponent("com.\(NSUserName()).\(suffix).plist"), atomically: true)
    }
    let w = AdvancedWindow()
    w.reload()
    try? w.plainText().write(to: out.appendingPathComponent("advanced.txt"), atomically: true, encoding: .utf8)
    dumpWindowImage(w.window, out.appendingPathComponent("advanced.png"))
    w.set("SETTLE_SECONDS", "soon")
    let refused = advancedProblem(w.values()) ?? "accepted"
    w.set("SETTLE_SECONDS", "90")
    w.set("DIARIZER", "nemotron")
    w.set("CLASSIFY_MARGIN", "")
    w.set("DRAFT_DAYS", "5")
    let notes = saveAdvanced(w.values())
    try? ([refused] + notes).joined(separator: "\n").write(to: out.appendingPathComponent("advanced-save.txt"), atomically: true, encoding: .utf8)
}

// Settings → Integrations: the card about the link to the iPhone and iPad. See phone_link_types.swift.
import Cocoa

/// What the card and Factory reset ask of the link. A script of the test bed puts an answer of its own here, so that no test turns the
/// link of this Mac on.
struct PhoneLinkUse {
    var status: () -> PhoneLinkStatus = { PhoneLinkController.shared.status }
    var turnOn: () -> Void = { PhoneLinkController.shared.turnOn() }
    var turnOff: (@escaping (String) -> Void) -> Void = { PhoneLinkController.shared.turnOff($0) }
    var check: () -> Void = { PhoneLinkController.shared.check() }
}
var phoneLinkUse = PhoneLinkUse()

extension PhoneLinkStatus {
    /// The person turned the link on, whether or not it works just now.
    var isOn: Bool {
        switch phase {
        case .unavailable, .off: return false
        case .starting, .working, .trouble: return true
        }
    }
}

/// The card's own words. The guide says the same, in settings.md and privacy.md.
enum PhoneLinkText {
    static let title = "iPhone and iPad"
    static let row = "Recordings and class times"
    static let off = "Recordings from your iPhone or iPad come to this Mac through your private iCloud and wait there until this Mac has them. Their transcripts go back the same way. " + classes
    static let on = "Recordings from your iPhone or iPad arrive in the Inbox while Lectern is open. Their transcripts go back. " + classes
    private static let classes = "The names, times and rooms of your classes and one-off events are sent through iCloud too, including those from Google Calendar."
    static let turningOff = "Turning off. This Mac is being removed from your iCloud."
    static let ifOff = "Turning this off removes this Mac and its class times from your iCloud. Recordings that still wait there stay, and so do the transcripts that were sent, until the lecture is deleted on your iPhone or iPad."
    static let isOff = "The link is off, and this Mac and its class times are no longer in your iCloud. Recordings that still wait there stay, and so do the transcripts that were sent, until the lecture is deleted on your iPhone or iPad."
    static let startsOff = "Off until you turn it on. Until then Lectern asks iCloud nothing."
}

/// The section with its title, as one view that stays on the page. A new status redraws only this, so a field someone is typing in
/// elsewhere on the page keeps its words and the cursor.
final class PhoneCard: NSObject {
    let view = NSStackView()
    private let toggle = NSSwitch()
    private let checkButton = glassButton("Check now", target: nil, action: nil)
    private var turningOff = false
    /// It was turned off here, and what could not be done then. Until it is turned on again.
    private var answer: String?

    override init() {
        super.init()
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 6
        toggle.target = self
        toggle.action = #selector(flip)
        toggle.setAccessibilityLabel("Link to your iPhone and iPad")
        checkButton.target = self
        checkButton.action = #selector(checkNow)
        checkButton.setAccessibilityLabel("Check iCloud now")
        fill()
    }

    /// After Factory reset: nothing is left of what was said before, but for what could not be done.
    func reset(_ problem: String = "") {
        turningOff = false
        answer = problem.isEmpty ? nil : problem
        fill()
    }

    func fill() { fill(phoneLinkUse.status()) }

    func fill(_ s: PhoneLinkStatus) {
        // Both controls stay the same objects, but taking them off the page takes the keyboard from them.
        let focus = ([toggle, checkButton] as [NSControl]).first { $0.window != nil && $0.window?.firstResponder === $0 }
        view.arrangedSubviews.forEach { $0.removeFromSuperview() }

        var canSwitch = !turningOff
        if case .unavailable = s.phase { canSwitch = false }
        toggle.state = s.isOn && !turningOff ? .on : .off
        toggle.isEnabled = canSwitch

        let card = CardView()
        card.add(formRow(PhoneLinkText.row, subtitle: turningOff ? PhoneLinkText.turningOff : about(s.phase),
                         icon: IconTile("iphone", color: canSwitch || turningOff ? .systemBlue : .systemGray), accessory: toggle), separatorInset: 48)
        if s.isOn, !turningOff {
            card.add(cloudRow(s), separatorInset: 48)
            if let name = s.arriving {
                card.add(formRow("On its way to this Mac", subtitle: name, icon: IconTile("arrow.down", color: .systemBlue)), separatorInset: 48)
            }
            if s.waiting > 0 {
                card.add(formRow("Waiting in iCloud", icon: IconTile("tray.full.fill", color: .systemBlue),
                                 accessory: valueLabel("\(s.waiting) recording\(s.waiting == 1 ? "" : "s")")), separatorInset: 48)
            }
        }

        let (note, warns) = footnote(s)
        let title = hstack([sectionTitle(PhoneLinkText.title)], spacing: 0)
        title.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        let words = wrappingLabel(note, size: 12, color: warns ? .systemOrange : .secondaryLabelColor)
        let foot = hstack([words], spacing: 0)
        foot.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        for part in note.isEmpty ? [title, card] : [title, card, foot] {
            view.addArrangedSubview(part)
            part.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
        if !note.isEmpty { words.widthAnchor.constraint(equalTo: foot.widthAnchor, constant: -8).isActive = true }
        if let focus, focus.isEnabled, focus.superview != nil { focus.window?.makeFirstResponder(focus) }
    }

    private func about(_ phase: PhoneLinkStatus.Phase) -> String {
        switch phase {
        case .unavailable(let why): return why
        case .off: return PhoneLinkText.off
        case .starting, .working, .trouble: return PhoneLinkText.on
        }
    }

    /// Whether iCloud answers, and when it did last.
    private func cloudRow(_ s: PhoneLinkStatus) -> NSView {
        let last = s.checked.map { "iCloud last answered \(ago($0))." }
        checkButton.isEnabled = s.phase != .starting
        if case .trouble(let what) = s.phase {
            return formRow("The link does not work now", subtitle: [what, last].compactMap { $0 }.joined(separator: " "),
                           icon: IconTile("exclamationmark.triangle.fill", color: .systemOrange), accessory: checkButton)
        }
        return formRow("iCloud", subtitle: s.phase == .starting ? "Connecting. iCloud has not answered yet." : last ?? "Connected.",
                       icon: IconTile("icloud.fill", color: .systemBlue), accessory: checkButton)
    }

    /// What happened, if something did, or else what the switch would do.
    private func footnote(_ s: PhoneLinkStatus) -> (String, warns: Bool) {
        if turningOff { return ("", false) }
        if s.isOn { return s.note.isEmpty ? (PhoneLinkText.ifOff, false) : (s.note, true) }
        // Both can say the same.
        let problems = [answer ?? "", s.note].filter { !$0.isEmpty }
        if let first = problems.first { return (problems.dropFirst().filter { $0 != first }.reduce(first) { $0 + " " + $1 }, true) }
        if case .unavailable = s.phase { return ("", false) }
        return (answer == nil ? PhoneLinkText.startsOff : PhoneLinkText.isOff, false)
    }

    @objc private func flip() {
        if toggle.state == .on {
            answer = nil
            phoneLinkUse.turnOn()
            fill()
            return
        }
        turningOff = true
        fill()
        phoneLinkUse.turnOff { [weak self] problem in
            guard let self, self.turningOff else { return }
            self.turningOff = false
            self.answer = problem
            self.fill()
        }
    }

    @objc private func checkNow() { phoneLinkUse.check() }
}

// MARK: for tests

/// A status in words, for the test bed: `working | checked=300 | waiting=2 | arriving=2026-11-04 14.10 Calculus.m4a`. `checked` is so
/// many seconds ago, and `says` the sentence of a phase that has one.
func phoneLinkStatus(fromTest text: String) -> PhoneLinkStatus? {
    let parts = text.components(separatedBy: " | ")
    var s = PhoneLinkStatus(), says = ""
    for part in parts.dropFirst() {
        guard let cut = part.firstIndex(of: "=") else { return nil }
        let value = String(part[part.index(after: cut)...])
        switch part[..<cut] {
        case "says": says = value
        case "note": s.note = value
        case "arriving": s.arriving = value
        case "waiting": s.waiting = Int(value) ?? 0
        case "checked": s.checked = Date().addingTimeInterval(-(Double(value) ?? 0))
        default: return nil
        }
    }
    switch parts[0] {
    case "unavailable": s.phase = .unavailable(says)
    case "off": s.phase = .off
    case "starting": s.phase = .starting
    case "working": s.phase = .working
    case "trouble": s.phase = .trouble(says)
    default: return nil
    }
    return s
}

/// The states the self-test shows, by the name of their file.
private let phoneCardStates = [
    ("unavailable", "unavailable | says=This copy of Lectern can't use the link."),
    ("off", "off"),
    ("turned-itself-off", "off | note=Another Apple Account is signed in, so the link was turned off."),
    ("starting", "starting"),
    ("working", "working | checked=300"),
    ("arriving", "working | checked=0 | arriving=2026-11-04 14.10 Calculus.m4a | waiting=3"),
    ("trouble", "trouble | says=This Mac is offline. | checked=7200 | waiting=1"),
]

extension App {
    func selftestPhoneCard(_ out: URL) {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let w = statusWindow()
        w.fill(PipelineStatus(health: ["Checking…"]))
        w.select(.integrations)
        for (name, text) in [("this-build", nil)] + phoneCardStates.map({ ($0.0, Optional($0.1)) }) {
            UItestPhoneLink.shown = text.flatMap(phoneLinkStatus(fromTest:))
            w.phoneLinkChanged()
            w.dump(toText: out.appendingPathComponent("\(name).txt"), image: out.appendingPathComponent("\(name).png"))
        }
        try? [true, false].map(factoryResetQuestion).joined(separator: "\n").write(to: out.appendingPathComponent("reset.txt"), atomically: true, encoding: .utf8)
    }
}

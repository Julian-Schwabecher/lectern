// Correcting a paragraph of a transcript, right where it stands (library.swift puts these on the page).
// The editor covers its paragraph, and the text after it makes room. The recording can be played meanwhile.
// Saving goes through the pipeline (--edit), which writes the .md, .srt and .json together. The card at the foot of the
// page then says so, and offers the word list the changed term when it is one (word_offer.swift).
import Cocoa

/// What somebody typed and has not saved: which paragraph it is about, as it was on the page then, and the new text.
struct PendingCorrection {
    let turn: TranscriptTurn
    var text: String
}

/// A correction the accurate version had no place for (unplaced_edits in the JSON), in a few words.
func unplacedText(_ edit: [String: Any]) -> (time: Double, change: String) {
    let seen = edit["seen"] as? [String: Any] ?? [:]
    let changes = wordChanges(from: seen["text"] as? String ?? "", to: edit["text"] as? String ?? "").prefix(3).map { change in
        let (heard, said) = (change.heard.joined(separator: " "), change.said.joined(separator: " "))
        return heard.isEmpty ? "“\(said)” added" : said.isEmpty ? "“\(heard)” taken out" : "“\(heard)” to “\(said)”"
    }
    return (jsonSeconds(seen["start"]) ?? 0, changes.isEmpty ? "punctuation" : changes.joined(separator: ", "))
}

/// The paragraph as a field, with Save and Cancel under it.
final class CorrectionEditor: NSView, NSTextViewDelegate {
    let turn: TranscriptTurn
    var onSave: (String) -> Void = { _ in }
    var onCancel: () -> Void = {}
    /// The text got longer or shorter.
    var onResize: () -> Void = {}
    private let field = NSTextView()
    private let hint = label("", size: 11.5, color: .secondaryLabelColor)
    private let save = glassButton("Save", role: .primary, target: nil, action: nil)
    private let cancel = glassButton("Cancel", target: nil, action: nil)
    /// Its own, so that ⌘Z in here takes back typing and not the last correction.
    private let typing = UndoManager()
    private static let inset = NSSize(width: 10, height: 5), foot: CGFloat = 40
    private static let help = "Return saves, Esc cancels"

    var text: String {
        get { field.string.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        set { field.string = newValue; textDidChange(Notification(name: NSText.didChangeNotification)) }
    }
    var isChanged: Bool { text != turn.stored.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    var isSaving = false {
        didSet {
            field.isEditable = !isSaving
            hint.stringValue = isSaving ? "Saving…" : Self.help
            hint.textColor = .secondaryLabelColor
            cancel.isEnabled = !isSaving
            refresh()
        }
    }

    init(_ turn: TranscriptTurn, text: String, size: CGFloat) {
        self.turn = turn
        super.init(frame: .zero)
        wantsLayer = true
        field.isRichText = false
        field.allowsUndo = true
        field.isContinuousSpellCheckingEnabled = true
        // What is typed is what is saved.
        field.isAutomaticSpellingCorrectionEnabled = false
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticTextCompletionEnabled = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: size)
        field.textColor = .labelColor
        let lines = NSMutableParagraphStyle()
        lines.lineSpacing = (size * 0.3).rounded()
        field.defaultParagraphStyle = lines
        field.typingAttributes = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: lines]
        field.textContainerInset = Self.inset
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = true
        field.isVerticallyResizable = false
        field.isHorizontallyResizable = false
        field.delegate = self
        field.setAccessibilityLabel("Paragraph at \(clockStamp(turn.start))")
        field.string = text
        field.textStorage?.addAttribute(.paragraphStyle, value: lines, range: NSRange(location: 0, length: field.textStorage?.length ?? 0))
        hint.stringValue = Self.help
        for (b, action) in [(save, #selector(saveClicked)), (cancel, #selector(cancelClicked))] { b.target = self; b.action = action; b.controlSize = .small }
        for v in [field, hint, save, cancel] as [NSView] { addSubview(v) }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    /// The height the paragraph needs at this width, with the buttons.
    func height(for width: CGFloat) -> CGFloat {
        guard let manager = field.layoutManager, let container = field.textContainer else { return 80 }
        field.setFrameSize(NSSize(width: width, height: max(field.frame.height, 20)))
        manager.ensureLayout(for: container)
        let last = manager.extraLineFragmentRect.isEmpty ? 0 : manager.extraLineFragmentRect.height
        return ceil(max(manager.usedRect(for: container).height, last, 18)) + 2 * Self.inset.height + Self.foot
    }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - Self.foot))
        var x = bounds.width - 8
        for b in [save, cancel] {
            let size = b.fittingSize
            x -= size.width
            b.frame = NSRect(x: x, y: bounds.height - Self.foot + (Self.foot - 6 - size.height) / 2, width: size.width, height: size.height)
            x -= 8
        }
        hint.frame = NSRect(x: Self.inset.width, y: bounds.height - Self.foot + 9, width: max(0, x - Self.inset.width), height: 16)
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = 1.5
        layer?.cornerRadius = 9
    }
    override var wantsUpdateLayer: Bool { true }

    func focus() {
        window?.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: 0, length: 0))
    }

    /// Put the cursor before the word that was said then.
    func select(word n: Int) {
        let words = wordRanges(field.string, turn.language)
        guard words.indices.contains(n) else { return }
        field.setSelectedRange(words[n])
    }

    func fail(_ why: String) {
        isSaving = false
        hint.stringValue = why
        hint.textColor = .systemRed
        hint.toolTip = why
    }

    private func refresh() { save.isEnabled = !isSaving && isChanged && text.split(separator: " ").contains { $0 != "[unclear]" } }

    func textDidChange(_ notification: Notification) {
        refresh()
        onResize()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { typing }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            saveClicked()   // a paragraph has no lines of its own
        case #selector(NSResponder.cancelOperation(_:)):
            if !isSaving { onCancel() }
        case #selector(NSResponder.insertTab(_:)): window?.selectNextKeyView(nil)
        default: return false
        }
        return true
    }

    @objc private func saveClicked() {
        if save.isEnabled { onSave(text) } else if !isSaving, !isChanged { onCancel() } else { NSSound.beep() }
    }
    @objc private func cancelClicked() { onCancel() }
}

/// The card at the foot of the page after a correction: that it is saved, and what the word list could get.
final class CorrectionCard: NSView {
    var onUndo: () -> Void = {}
    var onClose: () -> Void = {}
    /// The card says something else now and may need another height.
    var onResize: () -> Void = {}
    private let stack = NSStackView()
    private var offers: [WordOffer] = []
    private var change: WordListChange?

    init(_ said: String, canUndo: Bool, offers: [WordOffer]) {
        self.offers = offers
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let surface = glassSurface(stack, radius: 14, padding: 14)
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: topAnchor), surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: leadingAnchor), surface.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        let close = quietButton("xmark", tip: "Close", size: 11)
        close.target = self
        close.action = #selector(closeClicked)
        add(row([wrappingLabel(said, size: 12.5)], [canUndo ? button("Undo", #selector(undoClicked)) : nil, close]))
        showOffer()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func button(_ title: String, _ action: Selector, _ role: ButtonRole = .normal) -> NSButton {
        glassButton(title, role: role, size: .small, target: self, action: action)
    }

    /// Text on the left, buttons on the right.
    private func row(_ words: [NSView], _ buttons: [NSView?]) -> NSView {
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let r = NSStackView(views: words + [gap] + buttons.compactMap { $0 })
        r.alignment = .centerY
        r.spacing = 8
        for b in buttons { b?.setContentCompressionResistancePriority(.required, for: .horizontal) }
        return r
    }

    private func add(_ view: NSView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    /// Only the first line, which says that the correction is saved.
    private func clear() { for v in stack.arrangedSubviews.dropFirst() { v.removeFromSuperview() } }

    private func showOffer() {
        clear()
        defer { onResize() }
        guard let offer = offers.first else { return }
        let line = NSBox()
        line.boxType = .separator
        add(line)
        add(wrappingLabel(offer.replaces == nil ? "Add this to the \(offer.cls) word list?" : "Change this line in the \(offer.cls) word list?", size: 12.5, weight: .semibold))
        let written = wrappingLabel(offer.both ?? offer.termOnly ?? "", size: 12.5)
        written.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        written.isSelectable = true
        add(written)
        if let before = offer.replaces { add(wrappingLabel("Now: \(before)", size: 11.5, color: .secondaryLabelColor)) }
        add(wrappingLabel(offer.note, size: 11.5, color: .secondaryLabelColor))
        let both = offer.both.map { _ in button(offer.replaces == nil ? "Add" : "Change", #selector(addBoth), .primary) }
        let only = offer.termOnly.map { _ in button(offer.both == nil ? "Add" : "Only “\(offer.term)”", #selector(addTerm), offer.both == nil ? .primary : .normal) }
        add(row([], [button("Not now", #selector(skip)), only, both]))
    }

    private func write(_ line: String?, replacing: String?) {
        guard let offer = offers.first, let line else { return }
        clear()
        defer { onResize() }
        do {
            change = try addToWordList(offer.cls, line: line, replacing: replacing)
            offers.removeFirst()
            var buttons = [button("Take back", #selector(takeBack))]
            if !offers.isEmpty { buttons.append(button("Next word", #selector(next), .primary)) }
            add(row([wrappingLabel("In the \(offer.cls) word list now: \(line)", size: 12.5)], buttons))
        } catch {
            add(wrappingLabel(error.localizedDescription, size: 12.5, color: .systemRed))
        }
    }

    @objc private func addBoth() { write(offers.first?.both, replacing: offers.first?.replaces) }
    @objc private func addTerm() { write(offers.first?.termOnly, replacing: nil) }
    @objc private func skip() { offers.removeFirst(); showOffer() }
    @objc private func next() { showOffer() }
    @objc private func takeBack() {
        guard let change else { return }
        clear()
        add(wrappingLabel(undoWordList(change) ? "Taken out of the word list again." : "The word list was changed since. Take the line out by hand: \(change.line)", size: 12.5))
        self.change = nil
        if !offers.isEmpty { add(row([], [button("Next word", #selector(next), .primary)])) }
        onResize()
    }
    @objc private func undoClicked() { onUndo() }
    @objc private func closeClicked() { onClose() }

    func height(for width: CGFloat) -> CGFloat {
        let wide = widthAnchor.constraint(equalToConstant: width)
        wide.isActive = true
        defer { wide.isActive = false }
        setFrameSize(NSSize(width: width, height: frame.height))
        layoutSubtreeIfNeeded()   // a label wraps at the width it was given
        return ceil(fittingSize.height)
    }
}

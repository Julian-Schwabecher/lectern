// The lecture naming scheme editor. Settings and Models open it from Naming scheme → Edit naming scheme….
// The name is a string: type static text, drag dynamic blocks in. Changes apply at once.
// A title the user typed stays; editing the string switches the scheme to Custom.
import Cocoa

private let namingDragType = NSPasteboard.PasteboardType("com.lectern.namingToken")

func namingSchemeTokens(_ scheme: NamingScheme) -> [String] {
    if scheme.preset == "current" { return currentNamingTokens }
    let raw = scheme.tokens.isEmpty ? (namingPresets.first { $0.0 == scheme.preset }?.2 ?? []) : scheme.tokens
    return expandNamingTokensForEditor(raw)
}

func namingSchemePreviewText(_ scheme: NamingScheme) -> String {
    scheme.preset == "current"
        ? "2026-10-19 15.28 Calculus – Constant multiple rule"
        : namingPreview(namingSchemeTokens(scheme))
}

func namingSchemeTitle(_ scheme: NamingScheme) -> String {
    namingPresets.first { $0.0 == scheme.preset }?.1 ?? "Current"
}

func setNamingPreset(_ id: String) {
    let previous = loadNamingScheme()
    var scheme = previous
    scheme.preset = id
    if id == "custom" {
        scheme.tokens = previous.tokens.isEmpty ? namingSchemeTokens(previous) : expandNamingTokensForEditor(previous.tokens)
        if scheme.tokens.isEmpty { scheme.tokens = ["date", "text: ", "class", "text: ", "content_2"] }
    }
    if id == "current" {
        scheme.tokens = currentNamingTokens
    } else if id != "custom", let tokens = namingPresets.first(where: { $0.0 == id })?.2 {
        scheme.tokens = tokens
    }
    saveNamingScheme(scheme)
}

func saveCustomNamingTokens(_ tokens: [String]) {
    var cleaned: [String] = []
    var seen = Set<String>()
    for id in tokens {
        if namingIsText(id) {
            let lit = namingCleanText(namingTextValue(id))
            if lit.isEmpty { continue }
            if let last = cleaned.last, namingIsText(last) {
                cleaned[cleaned.count - 1] = namingTextToken(namingTextValue(last) + lit)
            } else {
                cleaned.append(namingTextToken(lit))
            }
            continue
        }
        if namingRepeatable.contains(id) || !seen.contains(id) {
            if !namingRepeatable.contains(id) { seen.insert(id) }
            cleaned.append(id)
        }
    }
    if cleaned.isEmpty { cleaned = ["date"] }
    saveNamingScheme(NamingScheme(preset: "custom", tokens: cleaned))
}

enum NamingPiece: Equatable {
    case token(String)
    case text(String)
}

func namingPieces(from tokens: [String]) -> [NamingPiece] {
    var pieces: [NamingPiece] = [.text("")]
    for tid in tokens {
        if namingIsText(tid) {
            if case .text(let existing) = pieces.last {
                pieces[pieces.count - 1] = .text(existing + namingTextValue(tid))
            } else {
                pieces.append(.text(namingTextValue(tid)))
            }
        } else {
            if case .token = pieces.last { pieces.append(.text("")) }
            pieces.append(.token(tid))
            pieces.append(.text(""))
        }
    }
    if case .token = pieces.last { pieces.append(.text("")) }
    return pieces
}

func namingTokens(from pieces: [NamingPiece]) -> [String] {
    pieces.compactMap { piece in
        switch piece {
        case .token(let id): return id
        case .text(let value): return value.isEmpty ? nil : namingTextToken(value)
        }
    }
}

/// A dynamic block: a field, or a casing mark for the next field.
final class NamingBlockChip: NSView, NSDraggingSource {
    let id: String
    var allowDrag = true
    var onRemove: (() -> Void)?
    var onClick: (() -> Void)?
    var onDragEnd: (() -> Void)?
    private let title: NSTextField
    private let remove: NSButton?
    private var dragStart: NSPoint?
    private let removable: Bool

    init(id: String, removable: Bool) {
        self.id = id
        self.removable = removable
        title = label(namingTokenLabels.first { $0.0 == id }?.1 ?? id, size: 12, weight: .medium)
        title.lineBreakMode = .byClipping
        title.alphaValue = 0
        if removable {
            let button = NSButton(title: "", target: nil, action: nil)
            button.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove")
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.toolTip = "Remove"
            remove = button
        } else {
            remove = nil
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        addSubview(title)
        if let remove {
            remove.target = self
            remove.action = #selector(removeClicked)
            addSubview(remove)
        }
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        frame.size = fittingSize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
        let text = (title.stringValue as NSString).size(withAttributes: [.font: title.font ?? .systemFont(ofSize: 12, weight: .medium)])
        let extra: CGFloat = removable ? 34 : 18
        return NSSize(width: ceil(text.width) + extra, height: 22)
    }

    override func layout() {
        super.layout()
        let text = (title.stringValue as NSString).size(withAttributes: [.font: title.font ?? .systemFont(ofSize: 12, weight: .medium)])
        title.frame = NSRect(x: 8, y: max(0, (bounds.height - text.height) / 2), width: ceil(text.width) + 1, height: text.height)
        if let remove {
            remove.frame = NSRect(x: bounds.width - 18, y: (bounds.height - 14) / 2, width: 14, height: 14)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let fill = namingFieldIDs.contains(id) ? NSColor.controlAccentColor.withAlphaComponent(0.16) : NSColor.systemPurple.withAlphaComponent(0.16)
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
        let font = title.font ?? .systemFont(ofSize: 12, weight: .medium)
        let text = title.stringValue as NSString
        let size = text.size(withAttributes: [.font: font])
        text.draw(at: NSPoint(x: 8, y: max(0, (bounds.height - size.height) / 2)),
                  withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard allowDrag, let start = dragStart else { return }
        let now = convert(event.locationInWindow, from: nil)
        if hypot(now.x - start.x, now.y - start.y) < 3 { return }
        dragStart = nil
        let item = NSPasteboardItem()
        item.setString(id, forType: namingDragType)
        let drag = NSDraggingItem(pasteboardWriter: item)
        drag.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if dragStart != nil { onClick?() }
        dragStart = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .move
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragEnd?()
    }

    @objc private func removeClicked() { onRemove?() }

    private func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        image.lockFocus()
        draw(bounds)
        image.unlockFocus()
        return image
    }
}

/// The name as a string: typed gaps, with dynamic blocks between them.
final class NamingStringView: NSView, NSTextFieldDelegate {
    var onChange: () -> Void = {}
    private(set) var pieces: [NamingPiece] = [.text("")]
    private var insertGap = 0
    private var hovering = false
    private var dropGap: Int?
    private var fields: [NSTextField] = []
    private var chips: [NamingBlockChip] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        registerForDraggedTypes([namingDragType])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func load(_ tokens: [String]) {
        pieces = namingPieces(from: tokens)
        insertGap = max(0, pieces.count / 2)
        rebuild()
    }

    var tokens: [String] { namingTokens(from: pieces) }

    var usedFieldIDs: Set<String> {
        Set(pieces.compactMap { piece in
            if case .token(let id) = piece, namingFieldIDs.contains(id) { return id }
            return nil
        })
    }

    func insertToken(_ id: String, at gap: Int? = nil) {
        if namingFieldIDs.contains(id), usedFieldIDs.contains(id) { return }
        pieces = namingPieces(from: namingTokens(from: pieces))
        let g = min(max(gap ?? insertGap, 0), pieces.count / 2)
        pieces.insert(.token(id), at: min(g * 2 + 1, pieces.count))
        pieces.insert(.text(""), at: min(g * 2 + 2, pieces.count))
        pieces = namingPieces(from: namingTokens(from: pieces))
        insertGap = g + 1
        rebuild()
        onChange()
    }

    func removeToken(at chipIndex: Int) {
        let tokenIndexes = pieces.indices.filter { if case .token = pieces[$0] { return true }; return false }
        guard tokenIndexes.indices.contains(chipIndex) else { return }
        pieces.remove(at: tokenIndexes[chipIndex])
        pieces = namingPieces(from: namingTokens(from: pieces))
        rebuild()
        onChange()
    }

    func moveToken(from chipIndex: Int, to gap: Int) {
        let tokenIndexes = pieces.indices.filter { if case .token = pieces[$0] { return true }; return false }
        guard tokenIndexes.indices.contains(chipIndex), case .token(let id) = pieces[tokenIndexes[chipIndex]] else { return }
        pieces.remove(at: tokenIndexes[chipIndex])
        pieces = namingPieces(from: namingTokens(from: pieces))
        let adjusted = gap > chipIndex ? gap - 1 : gap
        insertToken(id, at: adjusted)
    }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        fields = []
        chips = []
        var gap = 0
        for piece in pieces {
            switch piece {
            case .text(let value):
                let field = NSTextField(string: value)
                field.isBordered = false
                field.drawsBackground = false
                field.focusRingType = .none
                field.font = .systemFont(ofSize: 13)
                field.placeholderString = chips.isEmpty && pieces.count == 1 ? "Type a name" : ""
                field.delegate = self
                field.tag = gap
                field.lineBreakMode = .byClipping
                addSubview(field)
                fields.append(field)
                gap += 1
            case .token(let id):
                let chip = NamingBlockChip(id: id, removable: true)
                let index = chips.count
                chip.onRemove = { [weak self] in self?.removeToken(at: index) }
                addSubview(chip)
                chips.append(chip)
            }
        }
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override func layout() {
        super.layout()
        place()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: contentHeight(for: bounds.width > 1 ? bounds.width : 560))
    }

    private func fieldWidth(_ field: NSTextField) -> CGFloat {
        let text = field.stringValue.isEmpty ? (field.placeholderString ?? "") : field.stringValue
        let size = (text as NSString).size(withAttributes: [.font: field.font ?? .systemFont(ofSize: 13)])
        return max(18, ceil(size.width) + 8)
    }

    private func contentHeight(for width: CGFloat) -> CGFloat {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 22
        let maxW = max(width, 1)
        for view in orderedItems() {
            let size = itemSize(view)
            if x > 0, x + size.width > maxW {
                x = 0
                y += rowH + 6
                rowH = 22
            }
            x += size.width
            rowH = max(rowH, size.height)
        }
        return max(36, y + rowH + 8)
    }

    private func orderedItems() -> [NSView] {
        var items: [NSView] = []
        var f = 0, c = 0
        for piece in pieces {
            switch piece {
            case .text:
                if fields.indices.contains(f) { items.append(fields[f]); f += 1 }
            case .token:
                if chips.indices.contains(c) { items.append(chips[c]); c += 1 }
            }
        }
        return items
    }

    private func itemSize(_ view: NSView) -> NSSize {
        if let field = view as? NSTextField { return NSSize(width: fieldWidth(field), height: 22) }
        return view.fittingSize
    }

    private func place() {
        var x: CGFloat = 4, y: CGFloat = 6, rowH: CGFloat = 22
        let maxW = max(bounds.width - 4, 1)
        for view in orderedItems() {
            let size = itemSize(view)
            if x > 4, x + size.width > maxW {
                x = 4
                y += rowH + 6
                rowH = 22
            }
            view.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            view.layoutSubtreeIfNeeded()
            x += size.width
            rowH = max(rowH, size.height)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let gap = field.tag
        let index = gap * 2
        guard pieces.indices.contains(index), case .text = pieces[index] else { return }
        pieces[index] = .text(namingCleanText(field.stringValue))
        if field.stringValue != namingCleanText(field.stringValue) {
            field.stringValue = namingCleanText(field.stringValue)
        }
        insertGap = gap
        needsLayout = true
        invalidateIntrinsicContentSize()
        onChange()
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField { insertGap = field.tag }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hovering = true
        dropGap = gap(at: convert(sender.draggingLocation, from: nil))
        needsDisplay = true
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropGap = gap(at: convert(sender.draggingLocation, from: nil))
        needsDisplay = true
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        hovering = false
        dropGap = nil
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hovering = false
        needsDisplay = true
        guard let id = sender.draggingPasteboard.string(forType: namingDragType) else { return false }
        let gap = dropGap ?? self.gap(at: convert(sender.draggingLocation, from: nil))
        dropGap = nil
        if let chipIndex = chips.firstIndex(where: { $0.id == id && namingFieldIDs.contains(id) }), usedFieldIDs.contains(id) {
            moveToken(from: chipIndex, to: gap)
            return true
        }
        insertToken(id, at: gap)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        (hovering ? NSColor.controlAccentColor.withAlphaComponent(0.08) : NSColor.labelColor.withAlphaComponent(0.04)).setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
        if let dropGap, hovering {
            let x = caretX(for: dropGap)
            NSColor.controlAccentColor.setFill()
            NSRect(x: x, y: 8, width: 2, height: max(22, bounds.height - 16)).fill()
        }
    }

    private func gap(at point: NSPoint) -> Int {
        var best = pieces.count / 2
        var bestDist = CGFloat.greatestFiniteMagnitude
        for gap in 0...(pieces.count / 2) {
            let x = caretX(for: gap)
            let dist = abs(point.x - x) + abs(point.y - bounds.midY) * 0.15
            if dist < bestDist {
                bestDist = dist
                best = gap
            }
        }
        return best
    }

    private func caretX(for gap: Int) -> CGFloat {
        layoutSubtreeIfNeeded()
        if gap <= 0 { return fields.first?.frame.minX ?? 6 }
        if gap >= fields.count { return (fields.last?.frame.maxX ?? chips.last?.frame.maxX ?? 6) }
        return fields[gap].frame.minX
    }
}

/// Blocks the user can drag into the name.
final class NamingPaletteView: NSView {
    weak var stringView: NamingStringView?
    private var chips: [NamingBlockChip] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func reload(used: Set<String>) {
        subviews.forEach { $0.removeFromSuperview() }
        chips = []
        let ids = namingTokenLabels.map(\.0).filter { namingFieldIDs.contains($0) || $0 == "fmt_upper" || $0 == "fmt_lower" }
        for id in ids {
            let chip = NamingBlockChip(id: id, removable: false)
            let taken = namingFieldIDs.contains(id) && used.contains(id)
            chip.allowDrag = !taken
            chip.alphaValue = taken ? 0.55 : 1
            chip.toolTip = taken ? "Already in the name" : "Drag into the name"
            chip.onClick = { [weak self] in
                guard chip.allowDrag else { return }
                self?.stringView?.insertToken(id)
            }
            addSubview(chip)
            chips.append(chip)
        }
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        let maxW = max(bounds.width, 1)
        for chip in chips {
            let size = chip.fittingSize
            if x > 0, x + size.width > maxW {
                x = 0
                y += rowH + 8
                rowH = 0
            }
            chip.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            chip.layoutSubtreeIfNeeded()
            x += size.width + 8
            rowH = max(rowH, size.height)
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: paletteHeight(for: bounds.width > 1 ? bounds.width : 560))
    }

    private func paletteHeight(for width: CGFloat) -> CGFloat {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        let maxW = max(width, 1)
        for chip in chips {
            let size = chip.fittingSize
            if x > 0, x + size.width > maxW {
                x = 0
                y += rowH + 8
                rowH = 0
            }
            x += size.width + 8
            rowH = max(rowH, size.height)
        }
        return max(28, y + rowH)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let chip = chips.first(where: { $0.frame.contains(point) }), chip.allowDrag else { return }
        stringView?.insertToken(chip.id)
    }
}

/// The editor itself: presets, the name string, and the block palette.
final class NamingSchemeEditor: NSObject {
    let view = NSStackView()
    var onChange: () -> Void = {}
    private let popup = NSPopUpButton()
    private let preview = wrappingLabel(" ", size: 12, color: .secondaryLabelColor)
    private let schemeCard = CardView()
    private let stringCard = CardView()
    private let paletteCard = CardView()
    private let stringView = NamingStringView()
    private let palette = NamingPaletteView()
    private var filling = false

    override init() {
        super.init()
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 10
        view.translatesAutoresizingMaskIntoConstraints = false
        popup.target = self
        popup.action = #selector(pickPreset)
        if #available(macOS 26, *) { popup.bezelStyle = .glass; popup.borderShape = .capsule }
        palette.stringView = stringView
        stringView.onChange = { [weak self] in self?.stringChanged() }
        stringCard.add(stringView, separatorInset: 14, vertical: 10, horizontal: 12, minHeight: 56)
        paletteCard.add(palette, separatorInset: 14, vertical: 10, horizontal: 12, minHeight: 56)
        let blocks = sectionTitle("Blocks")
        let hint = wrappingLabel("Type static text in the name. Drag a block in, or click one to add it. Drag a block to move it.",
                                 size: 12, color: .secondaryLabelColor)
        for v in [schemeCard, hint, stringCard, blocks, paletteCard] as [NSView] {
            view.addArrangedSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
        preview.translatesAutoresizingMaskIntoConstraints = false
        sync()
    }

    func sync() {
        filling = true
        let scheme = loadNamingScheme()
        popup.removeAllItems()
        for preset in namingPresets {
            popup.addItem(withTitle: preset.1)
            popup.lastItem?.representedObject = preset.0
        }
        if let i = namingPresets.firstIndex(where: { $0.0 == scheme.preset }) {
            popup.selectItem(at: i)
        }
        schemeCard.removeAllRows()
        schemeCard.add(formRow("Scheme", subtitle: "Pick a default, or Custom to edit the name below.",
                               icon: IconTile("textformat", color: .systemIndigo),
                               accessory: popup),
                       separatorInset: 48)
        schemeCard.add(formRow("Preview", subtitle: namingSchemePreviewText(scheme),
                               icon: IconTile("eye", color: .systemBlue),
                               accessory: valueLabel(scheme.preset == "current" ? "Current" : "Strict")),
                       separatorInset: 48)
        schemeCard.add(formRow("Course and lecture number",
                               subtitle: namingPreview(["date", "course_code", "number"]),
                               icon: IconTile("number", color: .systemTeal),
                               accessory: scheme.preset == "course-number" ? valueLabel("In use") : useButton("course-number")),
                       separatorInset: 48)
        schemeCard.add(formRow("Date, class, and 3-word topic",
                               subtitle: namingPreview(["date", "class", "content_3"]),
                               icon: IconTile("text.alignleft", color: .systemPurple),
                               accessory: scheme.preset == "short-topic" ? valueLabel("In use") : useButton("short-topic")),
                       separatorInset: 48)
        let tokens = namingSchemeTokens(scheme)
        if stringView.tokens != tokens { stringView.load(tokens) }
        palette.reload(used: stringView.usedFieldIDs)
        preview.stringValue = namingSchemePreviewText(scheme)
        filling = false
    }

    private func useButton(_ id: String) -> NSButton {
        let b = glassButton("Use", size: .small, target: self, action: #selector(usePreset(_:)))
        b.identifier = NSUserInterfaceItemIdentifier(id)
        return b
    }

    private func stringChanged() {
        guard !filling else { return }
        saveCustomNamingTokens(stringView.tokens)
        palette.reload(used: stringView.usedFieldIDs)
        let scheme = loadNamingScheme()
        preview.stringValue = namingSchemePreviewText(scheme)
        if let i = namingPresets.firstIndex(where: { $0.0 == scheme.preset }) {
            popup.selectItem(at: i)
        }
        onChange()
    }

    private func changed() {
        sync()
        onChange()
    }

    @objc private func usePreset(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        setNamingPreset(id)
        changed()
    }

    @objc private func pickPreset() {
        let id = popup.selectedItem?.representedObject as? String ?? "current"
        setNamingPreset(id)
        changed()
    }
}

/// The editor window Settings and Models open. Changes apply at once.
final class NamingSchemeEditorWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    var onChange: () -> Void = {}
    private let editor = NamingSchemeEditor()
    private let note = wrappingLabel("A title you typed stays. Editing the name switches the scheme to Custom.",
                                     size: 11, color: .secondaryLabelColor)
    private let width: CGFloat = 640

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 680),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Naming scheme"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 560, height: 480)
        styleDialogWindow(window)
        editor.onChange = { [weak self] in self?.onChange() }
        build()
    }

    private func build() {
        let title = pageTitle("Naming scheme")
        let help = wrappingLabel("Build the lecture name as a string. Type anything that should stay the same, and drag in blocks such as Date or Content.",
                                 size: 12, color: .secondaryLabelColor)
        help.preferredMaxLayoutWidth = width - 48
        note.preferredMaxLayoutWidth = width - 48
        let list = NSStackView(views: [title, help, editor.view, note])
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 12
        list.edgeInsets = NSEdgeInsets(top: 18, left: 24, bottom: 18, right: 24)
        list.translatesAutoresizingMaskIntoConstraints = false
        editor.view.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -48).isActive = true
        help.widthAnchor.constraint(equalTo: editor.view.widthAnchor).isActive = true
        note.widthAnchor.constraint(equalTo: editor.view.widthAnchor).isActive = true

        let doc = TopDownView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let done = glassButton("Done", role: .primary, target: self, action: #selector(closeWindow))
        done.keyEquivalent = "\r"
        let footer = NSStackView(views: [spacer(), done])
        footer.alignment = .centerY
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
        sync()
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func sync() {
        editor.sync()
    }

    @objc private func closeWindow() { window.close() }

    /// Self-test: the window's text, and a picture of it.
    func dump(toText text: URL, image: URL) {
        sync()
        var lines: [String] = []
        func walk(_ v: NSView) {
            if v.isHidden { return }
            if let t = v as? NSTextField { lines.append(t.stringValue); return }
            if let b = v as? NSPopUpButton { lines.append("[popup] \(b.titleOfSelectedItem ?? "")"); return }
            if let b = v as? NSButton {
                if !b.title.isEmpty { lines.append(b.title) }
                else if let tip = b.toolTip, !tip.isEmpty { lines.append(tip) }
                return
            }
            v.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        try? lines.joined(separator: "\n").write(to: text, atomically: true, encoding: .utf8)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView?.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        guard let view = window.contentView, view.bounds.width > 1, view.bounds.height > 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            view.bounds.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: image)
    }
}

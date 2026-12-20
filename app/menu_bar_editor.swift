// The menu bar customization window: a palette of commands and live previews of the idle and
// recording menus. Settings opens it from Menu bar → Customize menu…. Drag a button from the
// palette onto a preview to add it, drag to reorder, drag off (or use Remove) to take it away.
import Cocoa

private let menuBarDragType = NSPasteboard.PasteboardType("com.lectern.menubarItem")

/// The drag-and-drop editor itself. `onChange` fires after a drop or a Remove.
final class MenuBarEditor: NSStackView {
    var onChange: () -> Void = {}
    private let help = wrappingLabel("Drag a button from Available buttons onto a menu. Drag to reorder. Drag a button off the menu, or use Remove, to take it away.",
                                     size: 12, color: .secondaryLabelColor)
    private let paletteTitle = sectionTitle("Available buttons")
    private let idleTitle = sectionTitle("Idle menu")
    private let recordingTitle = sectionTitle("While recording")
    private let paletteCard = CardView()
    private let idleCard = CardView()
    private let recordingCard = CardView()
    private let palette = MenuBarPaletteView()
    private let idlePreview = MenuBarMenuPreview(recording: false)
    private let recordingPreview = MenuBarMenuPreview(recording: true)
    private let openNote = wrappingLabel("", size: 11, color: .secondaryLabelColor)
    private let previewNote = wrappingLabel("Record for class appears when a class is on the schedule. The problem warning appears when something needs seeing. Stop & save stays on the recording menu.",
                                            size: 11, color: .secondaryLabelColor)
    private var enabled = true
    private var snapshot = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        palette.editor = self
        idlePreview.editor = self
        recordingPreview.editor = self
        paletteCard.add(palette, separatorInset: 14, vertical: 10, horizontal: 12, minHeight: 56)
        idleCard.add(idlePreview, separatorInset: 14, vertical: 10, horizontal: 12, minHeight: 72)
        recordingCard.add(recordingPreview, separatorInset: 14, vertical: 10, horizontal: 12, minHeight: 72)

        let idleCol = vstack([idleTitle, idleCard], spacing: 6)
        let recordingCol = vstack([recordingTitle, recordingCard], spacing: 6)
        idleCol.alignment = .leading
        recordingCol.alignment = .leading
        let previews = hstack([idleCol, recordingCol], spacing: 12, align: .top)
        previews.distribution = .fillEqually
        idleCard.widthAnchor.constraint(equalTo: idleCol.widthAnchor).isActive = true
        recordingCard.widthAnchor.constraint(equalTo: recordingCol.widthAnchor).isActive = true

        for v in [help, paletteTitle, paletteCard, previews, previewNote, openNote] as [NSView] {
            addArrangedSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        setCustomSpacing(6, after: paletteTitle)
        setCustomSpacing(14, after: paletteCard)
        sync()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setEnabled(_ on: Bool) {
        let changed = enabled != on
        enabled = on
        palette.allowDrag = on
        idlePreview.allowDrag = on
        recordingPreview.allowDrag = on
        alphaValue = on ? 1 : 0.55
        if changed { snapshot = ""; sync() }
    }

    func sync() {
        let next = MenuBarPref.orderedMembers().joined(separator: ",") + "|" + MenuBarPref.paletteIDs().joined(separator: ",")
        if next == snapshot, palette.subviews.count + idlePreview.itemCount + recordingPreview.itemCount > 0 {
            refreshNotes()
            return
        }
        snapshot = next
        palette.reload()
        idlePreview.reload()
        recordingPreview.reload()
        refreshNotes()
    }

    fileprivate func commit() {
        snapshot = ""
        sync()
        onChange()
    }

    fileprivate var dragEnabled: Bool { enabled }

    private func refreshNotes() {
        if let note = MenuBarPref.openReachableNote {
            openNote.stringValue = note
            openNote.isHidden = false
        } else {
            openNote.stringValue = ""
            openNote.isHidden = true
        }
    }
}

/// The customization window Settings opens. Changes apply at once.
final class MenuBarEditorWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    var onChange: () -> Void = {}
    private let editor = MenuBarEditor()
    private let width: CGFloat = 720

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 620),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Menu bar"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 640, height: 420)
        styleDialogWindow(window)
        editor.onChange = { [weak self] in self?.onChange() }
        build()
    }

    private func build() {
        let title = pageTitle("Menu bar")
        let list = NSStackView(views: [title, editor])
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 12
        list.edgeInsets = NSEdgeInsets(top: 18, left: 24, bottom: 18, right: 24)
        list.translatesAutoresizingMaskIntoConstraints = false
        editor.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -48).isActive = true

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
        editor.setEnabled(MenuBarPref.on(MenuBarPref.showKey))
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

/// Palette of commands that are not on the menu. Dropping a menu row here removes it.
final class MenuBarPaletteView: NSView {
    weak var editor: MenuBarEditor?
    var allowDrag = true
    private var hovering = false
    private let empty = wrappingLabel("Every button is on the menu.", size: 12, color: .secondaryLabelColor)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        registerForDraggedTypes([menuBarDragType])
        empty.translatesAutoresizingMaskIntoConstraints = false
        addSubview(empty)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func reload() {
        subviews.filter { $0 !== empty }.forEach { $0.removeFromSuperview() }
        let ids = MenuBarPref.paletteIDs()
        empty.isHidden = !ids.isEmpty
        for id in ids {
            let chip = MenuBarDragChip(id: id, style: .palette)
            chip.editor = editor
            chip.allowDrag = allowDrag
            addSubview(chip)
        }
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override func layout() {
        super.layout()
        placeChips()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: paletteHeight(for: bounds.width > 1 ? bounds.width : 560))
    }

    private func paletteHeight(for width: CGFloat) -> CGFloat {
        let chips = subviews.compactMap { $0 as? MenuBarDragChip }
        if chips.isEmpty { return max(18, empty.intrinsicContentSize.height) }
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

    private func placeChips() {
        let chips = subviews.compactMap { $0 as? MenuBarDragChip }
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
            x += size.width + 8
            rowH = max(rowH, size.height)
        }
        if chips.isEmpty {
            empty.preferredMaxLayoutWidth = maxW
            empty.frame = NSRect(x: 0, y: 0, width: maxW, height: empty.intrinsicContentSize.height)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard allowDrag, canRemove(sender) else { return [] }
        hovering = true
        needsDisplay = true
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { hovering = false; needsDisplay = true }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        allowDrag && canRemove(sender) ? .move : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hovering = false
        needsDisplay = true
        guard allowDrag, let id = dragID(sender), MenuBarPref.command(id)?.locked != true else { return false }
        MenuBarPref.remove(id)
        editor?.commit()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovering {
            NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
            bounds.fill()
        }
    }

    private func canRemove(_ sender: NSDraggingInfo) -> Bool {
        guard let id = dragID(sender) else { return false }
        return MenuBarPref.command(id)?.locked != true && MenuBarPref.orderedMembers().contains(id)
    }
}

/// One preview of the status menu. Idle and recording share the saved order.
final class MenuBarMenuPreview: NSView {
    weak var editor: MenuBarEditor?
    var allowDrag = true
    let recording: Bool
    private var insertAt: Int?
    private let empty = wrappingLabel("", size: 12, color: .secondaryLabelColor)
    var itemCount: Int { subviews.compactMap { $0 as? MenuBarDragChip }.count }

    init(recording: Bool) {
        self.recording = recording
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        registerForDraggedTypes([menuBarDragType])
        empty.stringValue = recording ? "Stop & save stays here while recording." : "Drag buttons here to build the idle menu."
        empty.translatesAutoresizingMaskIntoConstraints = false
        addSubview(empty)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func reload() {
        subviews.filter { $0 !== empty }.forEach { $0.removeFromSuperview() }
        let ids = MenuBarPref.shownIDs(recording: recording)
        empty.isHidden = !ids.isEmpty
        var lastGroup: MenuBarPref.Group?
        for id in ids {
            if let cmd = MenuBarPref.command(id) {
                if let lastGroup, lastGroup != cmd.group {
                    addSubview(Hairline())
                }
                lastGroup = cmd.group
            }
            let row = MenuBarDragChip(id: id, style: .menu)
            row.editor = editor
            row.allowDrag = allowDrag
            row.onRemove = { [weak self] in
                MenuBarPref.remove(id)
                self?.editor?.commit()
            }
            addSubview(row)
        }
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override func layout() {
        super.layout()
        placeRows()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: previewHeight())
    }

    private func previewHeight() -> CGFloat {
        var y: CGFloat = 0
        var sawRow = false
        for v in subviews where v !== empty {
            if v is Hairline { y += 7 }
            else { y += v.fittingSize.height; sawRow = true }
        }
        if !sawRow { return max(28, empty.intrinsicContentSize.height) }
        return max(28, y)
    }

    private func placeRows() {
        var y: CGFloat = 0
        let w = max(bounds.width, 1)
        var sawRow = false
        for v in subviews where v !== empty {
            if v is Hairline {
                v.frame = NSRect(x: 8, y: y + 3, width: max(0, w - 16), height: 1)
                y += 7
            } else {
                let h = v.fittingSize.height
                v.frame = NSRect(x: 0, y: y, width: w, height: h)
                y += h
                sawRow = true
            }
        }
        if !sawRow {
            empty.preferredMaxLayoutWidth = w
            empty.frame = NSRect(x: 0, y: 0, width: w, height: empty.intrinsicContentSize.height)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { updateInsert(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { updateInsert(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { insertAt = nil; needsDisplay = true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { insertAt = nil; needsDisplay = true }
        guard allowDrag, let id = dragID(sender) else { return false }
        let index = insertAt ?? insertionIndex(at: convert(sender.draggingLocation, from: nil))
        let visible = MenuBarPref.shownIDs(recording: recording)
        if visible.contains(id) {
            var next = visible.filter { $0 != id }
            let dest = min(index > (visible.firstIndex(of: id) ?? index) ? index - 1 : index, next.count)
            next.insert(id, at: max(0, dest))
            MenuBarPref.reorder(visible: next, recording: recording)
        } else {
            MenuBarPref.insert(id, atVisible: index, recording: recording)
        }
        editor?.commit()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let insertAt else { return }
        let rows = orderedRows()
        let y: CGFloat
        if rows.isEmpty { y = 0 }
        else if insertAt >= rows.count { y = rows.last!.frame.maxY }
        else { y = rows[insertAt].frame.minY }
        NSColor.controlAccentColor.setFill()
        NSRect(x: 0, y: y - 1, width: bounds.width, height: 2).fill()
    }

    private func updateInsert(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard allowDrag, dragID(sender) != nil else { return [] }
        insertAt = insertionIndex(at: convert(sender.draggingLocation, from: nil))
        needsDisplay = true
        return .move
    }

    private func orderedRows() -> [MenuBarDragChip] {
        subviews.compactMap { $0 as? MenuBarDragChip }.sorted { $0.frame.minY < $1.frame.minY }
    }

    private func insertionIndex(at point: NSPoint) -> Int {
        let rows = orderedRows()
        for (i, row) in rows.enumerated() where point.y < row.frame.midY { return i }
        return rows.count
    }
}

enum MenuBarChipStyle { case palette, menu }

/// A palette chip or a menu row. Both start a drag of their command id.
final class MenuBarDragChip: NSView, NSDraggingSource {
    let id: String
    weak var editor: MenuBarEditor?
    var allowDrag = true
    var onRemove: (() -> Void)?
    private let style: MenuBarChipStyle
    private let title: NSTextField
    private let subtitle: NSTextField?
    private var dragStart: NSPoint?

    init(id: String, style: MenuBarChipStyle) {
        self.id = id
        self.style = style
        let cmd = MenuBarPref.command(id)
        title = label(style == .menu ? MenuBarPref.previewTitle(id) : (cmd?.title ?? id),
                      size: 13, weight: style == .menu ? .regular : .medium)
        if style == .menu, let sub = MenuBarPref.previewSubtitle(id) {
            subtitle = label(sub, size: 11, color: .secondaryLabelColor)
        } else {
            subtitle = nil
        }
        super.init(frame: .zero)
        wantsLayer = true
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: cmd?.symbol ?? "circle", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(title)
        var trailing: NSView = title
        if style == .menu {
            let handle = NSImageView()
            handle.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "Reorder")
            handle.contentTintColor = .tertiaryLabelColor
            handle.translatesAutoresizingMaskIntoConstraints = false
            addSubview(handle)
            NSLayoutConstraint.activate([
                handle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                handle.centerYAnchor.constraint(equalTo: centerYAnchor),
                handle.widthAnchor.constraint(equalToConstant: 14),
                icon.leadingAnchor.constraint(equalTo: handle.trailingAnchor, constant: 6),
            ])
            if cmd?.locked == true {
                let lock = NSImageView()
                lock.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Always on the menu")
                lock.contentTintColor = .tertiaryLabelColor
                lock.translatesAutoresizingMaskIntoConstraints = false
                lock.toolTip = "Stop & save stays on the menu while recording."
                addSubview(lock)
                NSLayoutConstraint.activate([
                    lock.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                    lock.centerYAnchor.constraint(equalTo: centerYAnchor),
                    lock.widthAnchor.constraint(equalToConstant: 12),
                ])
                trailing = lock
            } else {
                let remove = NSButton(title: "", target: self, action: #selector(removeClicked))
                remove.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove")
                remove.imagePosition = .imageOnly
                remove.isBordered = false
                remove.toolTip = "Remove"
                remove.translatesAutoresizingMaskIntoConstraints = false
                addSubview(remove)
                NSLayoutConstraint.activate([
                    remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                    remove.centerYAnchor.constraint(equalTo: centerYAnchor),
                    remove.widthAnchor.constraint(equalToConstant: 18),
                    remove.heightAnchor.constraint(equalToConstant: 18),
                ])
                trailing = remove
            }
        } else {
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            ])
        }
        NSLayoutConstraint.activate([
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            heightAnchor.constraint(equalToConstant: subtitle == nil ? (style == .menu ? 28 : 26) : 40),
        ])
        if let subtitle {
            subtitle.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subtitle)
            NSLayoutConstraint.activate([
                title.topAnchor.constraint(equalTo: topAnchor, constant: 4),
                subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
                subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
                title.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -8),
            ])
        } else if style == .palette {
            NSLayoutConstraint.activate([
                title.centerYAnchor.constraint(equalTo: centerYAnchor),
                title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            ])
        } else {
            NSLayoutConstraint.activate([
                title.centerYAnchor.constraint(equalTo: centerYAnchor),
                title.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -8),
            ])
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(cmd?.title ?? id)
        toolTip = cmd?.subtitle
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var fittingSize: NSSize {
        if style == .palette {
            let w = 8 + 14 + 6 + title.intrinsicContentSize.width + 10
            return NSSize(width: ceil(w), height: 26)
        }
        return NSSize(width: superview?.bounds.width ?? 280, height: subtitle == nil ? 28 : 40)
    }

    override func draw(_ dirtyRect: NSRect) {
        if style == .palette {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 13, yRadius: 13)
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            path.fill()
            NSColor.separatorColor.withAlphaComponent(0.7).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }

    override func resetCursorRects() {
        if allowDrag { addCursorRect(bounds, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard allowDrag, editor?.dragEnabled == true, let start = dragStart else { return }
        let now = convert(event.locationInWindow, from: nil)
        if hypot(now.x - start.x, now.y - start.y) < 4 { return }
        dragStart = nil
        let pb = NSPasteboardItem()
        pb.setString(id, forType: menuBarDragType)
        let item = NSDraggingItem(pasteboardWriter: pb)
        item.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if style == .palette, dragStart != nil, allowDrag, editor?.dragEnabled == true {
            MenuBarPref.add(id, before: nil)
            editor?.commit()
        }
        dragStart = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .move
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation == [], style == .menu, MenuBarPref.command(id)?.locked != true {
            MenuBarPref.remove(id)
            editor?.commit()
        }
    }

    @objc private func removeClicked() {
        onRemove?()
    }

    private func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        image.lockFocus()
        draw(bounds)
        title.draw(title.bounds)
        image.unlockFocus()
        return image
    }
}

private func dragID(_ sender: NSDraggingInfo) -> String? {
    sender.draggingPasteboard.string(forType: menuBarDragType)
}

// The app's look: Liquid Glass controls on macOS 26 and later, the closest older look before that.
// Everything else (the windows) builds from these, so a window never styles a control by hand.
//   glassButton    a capsule glass button; .primary takes the accent colour, .destructive red.
//                  .record is plain glass with a red symbol and .remove has red text, so a page of rows
//                  has at most one filled red button
//   CardView       a grouped box of rows, like System Settings, with hairlines between the rows
//   formRow        title (and a line under it) on the left, a control or value on the right
//   IconTile       a small coloured rounded square with a white symbol, as in System Settings' sidebar
//   textColumn     a title over wrapping text that takes a row's free width
//   glassSurface   a floating glass panel (the draft card at the top right of the window)
// Cards and tiles draw themselves in draw(_:) rather than with layers, so the self-tests' off-screen
// PDF pictures of a window show them too.
import Cocoa

var hasLiquidGlass: Bool {
    if #available(macOS 26, *) { return true }
    return false
}

enum ButtonRole { case normal, primary, destructive, record, remove }

/// The colours of a symbol drawn in one colour. The question mark is a layer of its own: in the circle's colour it is gone.
func symbolPalette(_ name: String, _ color: NSColor) -> [NSColor] {
    name == "questionmark.circle.fill" ? [.textBackgroundColor, color] : [color]
}

/// A symbol for a button that also has a title. AppKit sets the two almost touching, so the image carries its own gap.
/// `color` draws the symbol in that colour instead of the title's.
func buttonSymbol(_ name: String, size: NSControl.ControlSize = .regular, color: NSColor? = nil) -> NSImage? {
    var config = NSImage.SymbolConfiguration(pointSize: NSFont.systemFontSize(for: size), weight: .medium)
    if let color { config = config.applying(.init(paletteColors: symbolPalette(name, color))) }
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return nil }
    // A tall symbol, such as the clipboard, would make its button taller than the ones beside it.
    let scale = min(1, (NSFont.systemFontSize(for: size) + 3) / symbol.size.height)
    let drawn = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
    let image = NSImage(size: NSSize(width: drawn.width + 2, height: drawn.height), flipped: false) { _ in
        symbol.draw(in: NSRect(origin: .zero, size: drawn))
        return true
    }
    image.isTemplate = color == nil
    return image
}

func glassButton(_ title: String, symbol: String? = nil, role: ButtonRole = .normal, size: NSControl.ControlSize = .regular,
                 target: AnyObject?, action: Selector?) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    if let symbol, let image = title.isEmpty ? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        : buttonSymbol(symbol, size: size, color: role == .record ? .systemRed : nil) {
        b.image = image
        b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        b.imageHugsTitle = true
    }
    b.controlSize = size
    if #available(macOS 26, *) {
        b.bezelStyle = .glass
        b.borderShape = .capsule
        switch role {
        case .normal, .record: break
        case .remove: b.attributedTitle = removeTitle(title, size: size)
        case .primary: b.tintProminence = .primary
        case .destructive: b.bezelColor = .systemRed; b.tintProminence = .primary
        }
    } else {
        b.bezelStyle = .push
        switch role {
        case .normal, .record: break
        case .remove: b.attributedTitle = removeTitle(title, size: size)
        case .primary: b.bezelColor = .controlAccentColor
        case .destructive: b.bezelColor = .systemRed
        }
    }
    return b
}

/// Red text. A glass button ignores contentTintColor, so the colour goes on the title itself.
/// Colour for small text. The system colours are too pale on a light window and too dark on a dark one.
func textShade(light: UInt32, dark: UInt32) -> NSColor {
    func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) }
}

private let removeRed = textShade(light: 0xC5221F, dark: 0xFF7B72)

private func removeTitle(_ title: String, size: NSControl.ControlSize) -> NSAttributedString {
    let center = NSMutableParagraphStyle()
    center.alignment = .center
    return NSAttributedString(string: title, attributes: [
        .foregroundColor: removeRed, .font: NSFont.systemFont(ofSize: NSFont.systemFontSize(for: size)), .paragraphStyle: center,
    ])
}

/// A small button with only a symbol. `tip` is its tooltip and its accessibility label.
func iconButton(_ symbol: String, tip: String, target: AnyObject?, action: Selector?) -> NSButton {
    let b = glassButton("", symbol: symbol, target: target, action: action)
    b.toolTip = tip
    b.setAccessibilityLabel(tip)
    // An image-only glass button is as small as its symbol, so a row of them would be uneven.
    b.widthAnchor.constraint(equalToConstant: 34).isActive = true
    b.heightAnchor.constraint(equalToConstant: 24).isActive = true
    return b
}

func quietSymbol(_ name: String, size: CGFloat = 14) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .regular))
}

/// A symbol with no shape of its own until the pointer is on it. For actions beside something to read:
/// glass is for what floats over a page, not for what is on it.
func quietButton(_ symbol: String, tip: String, size: CGFloat = 14) -> NSButton {
    let b = NSButton(title: "", target: nil, action: nil)
    b.bezelStyle = .accessoryBarAction
    b.showsBorderOnlyWhileMouseInside = true
    b.image = symbol.isEmpty ? nil : quietSymbol(symbol, size: size)
    b.imagePosition = symbol.isEmpty ? .noImage : .imageOnly
    b.contentTintColor = .secondaryLabelColor
    b.toolTip = tip
    b.setAccessibilityLabel(tip)
    return b
}

/// A text-only button that opens something, in the accent colour.
func linkButton(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    b.isBordered = false
    b.contentTintColor = .linkColor
    b.alignment = .left
    b.lineBreakMode = .byTruncatingTail
    return b
}

func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    return l
}

/// A wrapping label that wraps at the width it is given: Auto Layout alone would size it for one long line.
final class WrapLabel: NSTextField {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // The text has a 2 pt inset on each side. Wrapping at the full frame counts one line too few near the edge.
        let width = max(0, newSize.width - alignmentRectInsets.left - alignmentRectInsets.right)
        if abs(preferredMaxLayoutWidth - width) > 0.5 {
            preferredMaxLayoutWidth = width
            invalidateIntrinsicContentSize()
        }
    }
}

func wrappingLabel(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let l = WrapLabel(wrappingLabelWithString: text)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return l
}

/// The title above a card.
func sectionTitle(_ text: String) -> NSTextField {
    label(text, size: 13, weight: .semibold)
}

func spacer() -> NSView {
    let v = NSView()
    v.setContentHuggingPriority(.init(1), for: .horizontal)
    v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    return v
}

func hstack(_ views: [NSView], spacing: CGFloat = 8, align: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .horizontal
    s.alignment = align
    s.spacing = spacing
    return s
}

func vstack(_ views: [NSView], spacing: CGFloat = 8, align: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .vertical
    s.alignment = align
    s.spacing = spacing
    return s
}

/// Text stacked in a row, taking whatever width the row has left. The wrapping labels follow the column's width: one
/// left to choose its own keeps the narrowest width it ever had, and stays wrapped after the window grows.
func textColumn(_ views: [NSView], spacing: CGFloat = 2) -> NSStackView {
    let column = vstack(views, spacing: spacing)
    column.setHuggingPriority(.init(1), for: .horizontal)
    column.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for v in views where v is WrapLabel {
        v.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        // The text takes the spare width. At the default priority it ties with the buttons beside it, and they stretch.
        v.setContentHuggingPriority(.init(1), for: .horizontal)
    }
    return column
}

/// A small coloured rounded square with a white symbol.
final class IconTile: NSView {
    let color: NSColor
    private let image = NSImageView()

    init(_ symbol: String, color: NSColor, side: CGFloat = 24) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: side * 0.5, weight: .semibold))
        image.contentTintColor = .white
        image.cell?.setAccessibilityElement(false)   // the words beside it say it; VoiceOver would read the symbol's name
        image.translatesAutoresizingMaskIntoConstraints = false
        addSubview(image)
        NSLayoutConstraint.activate([image.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     image.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.width * 0.28
        let path = NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r)
        // Lighter at the top, as the system's tiles are. Both ends are opaque: a gradient with
        // transparency comes out solid white in the off-screen PDF pictures.
        let base = color.usingColorSpace(.sRGB) ?? color
        let light = base.blended(withFraction: 0.22, of: .white) ?? base
        if let gradient = NSGradient(starting: base, ending: light) {
            gradient.draw(in: path, angle: 90)
        } else {
            base.setFill()
            path.fill()
        }
    }
}

/// A grouped box of rows with hairlines between them. Add rows with add(_:).
final class CardView: NSView {
    static let radius: CGFloat = 12
    private let stack = NSStackView()
    private var rows: [NSView] = []
    private let inset: NSEdgeInsets

    init(inset: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)) {
        self.inset = inset
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: inset.top),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset.left),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset.right),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset.bottom),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    /// Adds a row across the card's full width, padded by `vertical` and `horizontal`, at least `minHeight` tall.
    /// separatorInset: where the hairline above it starts.
    func add(_ row: NSView, separatorInset: CGFloat = 14, vertical: CGFloat = 8, horizontal: CGFloat = 14, minHeight: CGFloat = 40) {
        if !rows.isEmpty {
            let line = Hairline()
            line.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(line)
            NSLayoutConstraint.activate([
                line.heightAnchor.constraint(equalToConstant: 1),
                line.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: separatorInset),
                line.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -14),
            ])
        }
        // A plain box with required constraints: a stack view's own insets let tall content spill out of the row.
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        row.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(row)
        let hug = box.heightAnchor.constraint(equalTo: row.heightAnchor, constant: 2 * vertical)
        hug.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: horizontal),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -horizontal),
            row.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor, constant: vertical),
            row.bottomAnchor.constraint(lessThanOrEqualTo: box.bottomAnchor, constant: -vertical),
            row.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight),
            hug,
        ])
        stack.addArrangedSubview(box)
        box.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        rows.append(box)
    }

    func removeAllRows() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rows = []
    }

    var isEmpty: Bool { rows.isEmpty }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // Grey in light mode: the window and the glass buttons are both white, so a white card hides its own edges.
        (dark ? NSColor.white.withAlphaComponent(0.05) : NSColor.black.withAlphaComponent(0.035)).setFill()
        path.fill()
        (dark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// The line between two rows of a card.
final class Hairline: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        bounds.fill()
    }
}

/// A card row: [icon] title / subtitle … accessory. The accessory is a value label, a control, or several in a stack.
/// keepsTitle: the title stays whole beside a control that can get narrower.
/// truncatesTitle: the title yields first so a short trailing status (Audio good, Fast draft) keeps its width.
/// A button accessory always keeps its size: a long course name must not squash Remove into a sliver.
func formRow(_ title: String, subtitle: String? = nil, icon: IconTile? = nil, accessory: NSView? = nil,
             titleWeight: NSFont.Weight = .regular, truncatesTitle: Bool = false, keepsTitle: Bool = false) -> NSView {
    let keepAccessory = truncatesTitle || accessory is NSControl || accessory is NSStackView
    let t = label(title, weight: titleWeight)
    t.lineBreakMode = .byTruncatingTail
    t.setContentCompressionResistancePriority(keepAccessory && !keepsTitle ? .defaultLow : .defaultHigh, for: .horizontal)
    let hasSubtitle = !(subtitle ?? "").isEmpty
    let text = textColumn(hasSubtitle ? [t, wrappingLabel(subtitle!, size: 11, color: .secondaryLabelColor)] : [t])
    var views: [NSView] = []
    if let icon { views.append(icon) }
    views.append(text)
    if let accessory { views.append(accessory) }
    let row = hstack(views, spacing: 10)
    row.distribution = .fill
    // Between the title (kept whole) and the subtitle (wraps first): a long value truncates, a control keeps its size.
    if let accessory {
        accessory.setContentCompressionResistancePriority(keepAccessory ? .required : .init(500), for: .horizontal)
        if keepAccessory { accessory.setContentHuggingPriority(.required, for: .horizontal) }
        // A stack has its own hugging priority. Without it the stack stretches and its controls stop short of the edge.
        (accessory as? NSStackView)?.setHuggingPriority(.required, for: .horizontal)
    }
    return row
}

/// A dictionary word, drawn as a wrapping chip instead of a full-width row.
final class TermChip: NSView {
    private let text: NSTextField

    init(_ title: String) {
        text = label(title, size: 12)
        text.alignment = .center
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var fittingSize: NSSize {
        let s = text.fittingSize
        return NSSize(width: ceil(s.width) + 16, height: max(22, ceil(s.height) + 6))
    }

    override var intrinsicContentSize: NSSize { fittingSize }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}

/// Lays views left to right and wraps onto the next line: the chips of a word list, or a row of buttons too wide
/// for a narrow window. `justified` puts the last view at the trailing edge while everything fits on one line.
final class FlowView: NSView {
    private let spacing: CGFloat
    private let lineSpacing: CGFloat
    private let justified: Bool
    private var lastWidth: CGFloat = 0

    override var isFlipped: Bool { true }

    init(spacing: CGFloat = 6, justified: Bool = false) {
        self.spacing = spacing
        self.lineSpacing = spacing
        self.justified = justified
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func add(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = true
        addSubview(view)
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// Call after a view in here changed its size: a button with a new title, or one that was hidden.
    func contentChanged() {
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - lastWidth) > 0.5 {
            lastWidth = newSize.width
            contentChanged()
        }
    }

    override func layout() {
        super.layout()
        place(in: bounds.width)
    }

    override var intrinsicContentSize: NSSize {
        let width = bounds.width > 1 ? bounds.width : 600
        return NSSize(width: NSView.noIntrinsicMetric, height: height(for: width))
    }

    private func height(for width: CGFloat) -> CGFloat {
        frames(for: width).map(\.maxY).max() ?? 0
    }

    private func place(in width: CGFloat) {
        for (view, frame) in zip(subviews, frames(for: width)) { view.frame = frame }
    }

    /// Where each view goes at this width. Views on one line are centred on it.
    private func frames(for width: CGFloat) -> [NSRect] {
        let maxW = max(width, 1)
        var out: [NSRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineStart = 0
        func endLine() -> CGFloat {
            let height = out[lineStart...].map(\.height).max() ?? 0
            for i in lineStart..<out.count { out[i].origin.y = y + ((height - out[i].height) / 2).rounded() }
            return height
        }
        for view in subviews {
            let size = view.fittingSize
            if x > 0 && x + size.width > maxW {
                y += endLine() + lineSpacing
                x = 0
                lineStart = out.count
            }
            out.append(NSRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + spacing
        }
        _ = endLine()
        if justified, lineStart == 0, out.count > 1 { out[out.count - 1].origin.x = maxW - out[out.count - 1].width }
        return out
    }
}

/// The value at the right of a row, in grey.
func valueLabel(_ text: String) -> NSTextField {
    let v = label(text, color: .secondaryLabelColor)
    v.alignment = .right
    v.lineBreakMode = .byTruncatingMiddle
    return v
}

/// A floating glass panel holding `content`, with the content inset by `padding`.
func glassSurface(_ content: NSView, radius: CGFloat, padding: CGFloat = 0) -> NSView {
    let holder = NSView()
    content.translatesAutoresizingMaskIntoConstraints = false
    holder.addSubview(content)
    NSLayoutConstraint.activate([
        content.topAnchor.constraint(equalTo: holder.topAnchor, constant: padding),
        content.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: padding),
        content.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -padding),
        content.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -padding),
    ])
    if #available(macOS 26, *) {
        let glass = NSGlassEffectView()
        glass.cornerRadius = radius
        holder.autoresizingMask = [.width, .height]   // follows the glass view's size
        glass.contentView = holder
        return glass
    }
    let fx = NSVisualEffectView()
    fx.material = .popover
    fx.state = .active
    fx.blendingMode = .behindWindow
    fx.wantsLayer = true
    fx.layer?.cornerRadius = radius
    fx.layer?.masksToBounds = true
    holder.translatesAutoresizingMaskIntoConstraints = false
    fx.addSubview(holder)
    NSLayoutConstraint.activate([
        holder.topAnchor.constraint(equalTo: fx.topAnchor), holder.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
        holder.trailingAnchor.constraint(equalTo: fx.trailingAnchor), holder.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
    ])
    return fx
}

/// A view whose origin is at the top, for scrolling documents.
final class TopDownView: NSView {
    override var isFlipped: Bool { true }
}

/// A row that runs `onClick`. Used where a lecture or a waiting file can be opened.
final class ClickRow: NSView {
    var onClick: (() -> Void)?
    /// Set on a row that is one of several choices. VoiceOver then reads it as a radio button.
    var chosen: Bool?
    /// Above 0, the row gets a tint with these corners while the pointer is on it.
    var hoverRadius: CGFloat = 0 { didSet { updateTrackingAreas() } }
    /// How far the tint reaches past the row's own edges, so it lines up with the card around it.
    var hoverOutset = NSSize.zero
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard hoverRadius > 0 else { return }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        guard hovering, hoverRadius > 0 else { return }
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: -hoverOutset.width, dy: -hoverOutset.height), xRadius: hoverRadius, yRadius: hoverRadius).fill()
    }
    override func mouseDown(with event: NSEvent) { onClick?() }
    // The whole row is one target. A wrapping label in it would keep the click for itself.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit == nil || onClick == nil ? hit : self
    }
    // Tab reaches the row when keyboard navigation is on, the same as a system button.
    override var acceptsFirstResponder: Bool { onClick != nil && NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { onClick != nil && super.canBecomeKeyView }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", let onClick { onClick() } else { super.keyDown(with: event) }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func isAccessibilityElement() -> Bool { onClick != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { chosen == nil ? .button : .radioButton }
    override func accessibilityValue() -> Any? { chosen.map { $0 ? 1 : 0 } }
    override func accessibilityChildren() -> [Any]? { chosen == nil ? super.accessibilityChildren() : [] }   // the label has it all
    override func accessibilityLabel() -> String? {
        var words: [String] = []
        func walk(_ v: NSView) {
            if v.isHidden { return }
            if let t = v as? NSTextField, !t.stringValue.isEmpty { words.append(t.stringValue) }
            v.subviews.forEach(walk)
        }
        walk(self)
        return words.isEmpty ? nil : words.joined(separator: ", ")
    }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }
}

/// The chevron says the row opens something, as in System Settings.
func clickableRow(_ row: NSView, chevron showsChevron: Bool = true, click: @escaping () -> Void) -> NSView {
    let wrap = ClickRow()
    wrap.onClick = click
    // Text that can be selected shows the I-beam where the row shows a hand.
    func plain(_ v: NSView) {
        (v as? NSTextField)?.isSelectable = false
        v.subviews.forEach(plain)
    }
    plain(row)
    guard showsChevron else {
        for v in [wrap, row] { v.translatesAutoresizingMaskIntoConstraints = false }
        wrap.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            row.topAnchor.constraint(equalTo: wrap.topAnchor),
            row.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        return wrap
    }
    let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)!
        .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))!)
    chevron.contentTintColor = .tertiaryLabelColor
    chevron.setContentHuggingPriority(.required, for: .horizontal)
    chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
    for v in [wrap, row, chevron] { v.translatesAutoresizingMaskIntoConstraints = false }
    wrap.addSubview(row)
    wrap.addSubview(chevron)
    NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
        row.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -8),
        chevron.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
        chevron.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
        row.topAnchor.constraint(equalTo: wrap.topAnchor),
        row.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
    ])
    return wrap
}

/// A window style shared by the dialogs (Set up…, Advanced settings…): content runs under a transparent title bar.
func styleDialogWindow(_ window: NSWindow) {
    window.styleMask.insert(.fullSizeContentView)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .visible
    window.isMovableByWindowBackground = true
}

/// Gives the push buttons and pop-up menus under `view` the glass look (macOS 26 and later); `primary` gets the
/// accent colour. Radio buttons, checkboxes and borderless buttons stay as they are. For windows built before glass.swift.
func glassify(_ view: NSView, primary: NSButton? = nil) {
    guard #available(macOS 26, *) else { return }
    // What a button starts with: .push, and .automatic when the app is built with the macOS 27 SDK.
    let plain: [NSButton.BezelStyle] = [.push, .automatic]
    func walk(_ v: NSView) {
        if let p = v as? NSPopUpButton {
            if p.isBordered && plain.contains(p.bezelStyle) { p.bezelStyle = .glass; p.borderShape = .capsule }
            return
        }
        if let b = v as? NSButton {
            if b.isBordered && plain.contains(b.bezelStyle) { b.bezelStyle = .glass; b.borderShape = .capsule }
            if b === primary { b.tintProminence = .primary }
            return
        }
        v.subviews.forEach(walk)
    }
    walk(view)
}

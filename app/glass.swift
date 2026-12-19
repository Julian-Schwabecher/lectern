// The app's look: Liquid Glass controls on macOS 26 and later, the closest older look before that.
// Everything else (the windows) builds from these, so a window never styles a control by hand.
//   glassButton    a capsule glass button; .primary takes the accent colour, .destructive red
//   CardView       a grouped box of rows, like System Settings, with hairlines between the rows
//   formRow        title (and a line under it) on the left, a control or value on the right
//   IconTile       a small coloured rounded square with a white symbol, as in System Settings' sidebar
//   glassSurface   a floating glass panel (the record reminder's banner)
// Cards and tiles draw themselves in draw(_:) rather than with layers, so the self-tests' off-screen
// PDF pictures of a window show them too.
import Cocoa

var hasLiquidGlass: Bool {
    if #available(macOS 26, *) { return true }
    return false
}

enum ButtonRole { case normal, primary, destructive }

func glassButton(_ title: String, symbol: String? = nil, role: ButtonRole = .normal, size: NSControl.ControlSize = .regular,
                 target: AnyObject?, action: Selector?) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
        b.image = image
        b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        b.imageHugsTitle = true
    }
    b.controlSize = size
    if #available(macOS 26, *) {
        b.bezelStyle = .glass
        b.borderShape = .capsule
        switch role {
        case .normal: break
        case .primary: b.tintProminence = .primary
        case .destructive: b.bezelColor = .systemRed; b.tintProminence = .primary
        }
    } else {
        b.bezelStyle = .push
        switch role {
        case .normal: break
        case .primary: b.bezelColor = .controlAccentColor
        case .destructive: b.bezelColor = .systemRed
        }
    }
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
        if abs(preferredMaxLayoutWidth - newSize.width) > 0.5 {
            preferredMaxLayoutWidth = newSize.width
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

/// A page's title, at the top of the scrolling content.
func pageTitle(_ text: String) -> NSTextField {
    label(text, size: 26, weight: .bold)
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
        image.translatesAutoresizingMaskIntoConstraints = false
        addSubview(image)
        NSLayoutConstraint.activate([image.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     image.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.width * 0.28
        let path = NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r)
        color.setFill()
        path.fill()
        // A soft top light, as the system's tiles have.
        NSGradient(starting: NSColor.white.withAlphaComponent(0.22), ending: NSColor.white.withAlphaComponent(0))?
            .draw(in: path, angle: -90)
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
        (dark ? NSColor.white.withAlphaComponent(0.05) : NSColor.white.withAlphaComponent(0.75)).setFill()
        path.fill()
        (dark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.07)).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// The line between two rows of a card.
final class Hairline: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.withAlphaComponent(0.6).setFill()
        NSRect(x: 0, y: bounds.midY - 0.25, width: bounds.width, height: 0.5).fill()
    }
}

/// A card row: [icon] title / subtitle … accessory. The accessory is a value label, a control, or several in a stack.
/// truncatesTitle: the title yields first so a short trailing status (Audio good, Fast draft) keeps its width.
func formRow(_ title: String, subtitle: String? = nil, icon: IconTile? = nil, accessory: NSView? = nil,
             titleWeight: NSFont.Weight = .regular, truncatesTitle: Bool = false) -> NSView {
    let t = label(title, weight: titleWeight)
    t.lineBreakMode = .byTruncatingTail
    t.setContentCompressionResistancePriority(truncatesTitle ? .defaultLow : .defaultHigh, for: .horizontal)
    if truncatesTitle { t.setContentHuggingPriority(.defaultLow, for: .horizontal) }
    var text: NSView = t
    if let subtitle, !subtitle.isEmpty {
        let s = wrappingLabel(subtitle, size: 11, color: .secondaryLabelColor)
        text = vstack([t, s], spacing: 2)
        if truncatesTitle {
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
    }
    var views: [NSView] = []
    if let icon { views.append(icon) }
    views.append(text)
    views.append(spacer())
    if let accessory { views.append(accessory) }
    let row = hstack(views, spacing: 10)
    // Between the title (kept whole) and the subtitle (wraps first): a long value truncates, a control keeps its size.
    if let accessory {
        accessory.setContentCompressionResistancePriority(truncatesTitle ? .required : .init(500), for: .horizontal)
    }
    return row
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

/// A row that runs `onClick`. Used on Overview so a lecture or a waiting file can be opened.
final class ClickRow: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func isAccessibilityElement() -> Bool { onClick != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }
}

func clickableRow(_ row: NSView, click: @escaping () -> Void) -> NSView {
    let wrap = ClickRow()
    wrap.onClick = click
    wrap.translatesAutoresizingMaskIntoConstraints = false
    row.translatesAutoresizingMaskIntoConstraints = false
    wrap.addSubview(row)
    NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
        row.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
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
    func walk(_ v: NSView) {
        if let p = v as? NSPopUpButton {
            if p.isBordered && p.bezelStyle == .push { p.bezelStyle = .glass; p.borderShape = .capsule }
            return
        }
        if let b = v as? NSButton {
            if b.isBordered && b.bezelStyle == .push { b.bezelStyle = .glass; b.borderShape = .capsule }
            if b === primary { b.tintProminence = .primary }
            return
        }
        v.subviews.forEach(walk)
    }
    walk(view)
}

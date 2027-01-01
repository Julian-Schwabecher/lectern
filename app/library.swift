// All Lectures and each class: the recordings on the left, newest first, and the one that is picked to read on the right.
// The reader has the lecture's title, a player with the whole lecture on one line (chapters, student questions, marks),
// and the transcript. While it plays, the word being said is marked and the page follows until it is scrolled by hand.
// Contents lists the chapters, the marks made in class and the questions, to jump to.
// Search looks through everything that was said: a row shows the words around the match, and the reader opens at it.
import Cocoa
import AVFoundation

/// What the reader keeps from one lecture to the next.
enum ReaderPref {
    static let sizes: [CGFloat] = [12, 13, 14, 15, 16, 18, 20, 23]
    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    static var size: CGFloat {
        get { let v = UserDefaults.standard.double(forKey: "transcriptSize"); return sizes.contains(v) ? v : 15 }
        set { UserDefaults.standard.set(Double(newValue), forKey: "transcriptSize") }
    }
    static var contents: Bool {
        get { UserDefaults.standard.object(forKey: "transcriptContents") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "transcriptContents") }
    }
    static var rate: Float {
        get { let v = UserDefaults.standard.float(forKey: "playbackRate"); return rates.contains(v) ? v : 1 }
        set { UserDefaults.standard.set(newValue, forKey: "playbackRate") }
    }
    static func rateTitle(_ r: Float) -> String { (r == r.rounded() ? String(Int(r)) : String(r)) + "×" }
}

/// The whole lecture on one line: a gap at each chapter, student questions in blue, the marks made in class above it.
/// Click or drag to move. The arrow keys move 5 seconds.
final class TimelineView: NSView {
    struct Mark { let time: Double; let color: NSColor; let title: String }
    var duration = 0.0 { didSet { needsDisplay = true } }
    var questions: [(start: Double, end: Double)] = [] { didSet { needsDisplay = true } }
    var chapters: [(time: Double, title: String)] = [] { didSet { needsDisplay = true } }
    var marks: [Mark] = [] { didSet { needsDisplay = true } }
    /// Nil until something moves it. Without audio the line is still a way to move through the text.
    var time: Double? { didSet { if time != oldValue { needsDisplay = true } } }
    var onSeek: (Double) -> Void = { _ in }
    /// The time under the pointer, and nil when it leaves.
    var onHover: (Double?) -> Void = { _ in }
    private var hover: Double?

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 28) }

    private func x(_ t: Double) -> CGFloat { duration > 0 ? CGFloat(min(max(t / duration, 0), 1)) * bounds.width : 0 }
    private func moment(_ event: NSEvent) -> Double {
        let p = convert(event.locationInWindow, from: nil)
        return Double(min(max(p.x / max(bounds.width, 1), 0), 1)) * duration
    }

    override func draw(_ dirtyRect: NSRect) {
        guard duration > 0, bounds.width > 4 else { return }
        let track = NSRect(x: 0, y: bounds.midY - 3, width: bounds.width, height: 6)
        let cuts = [0] + chapters.map(\.time).filter { $0 > duration * 0.005 }.sorted() + [duration]
        for (a, b) in zip(cuts, cuts.dropFirst()) where b > a {
            let left = x(a) + (a == 0 ? 0 : 1.5), right = x(b) - (b == duration ? 0 : 1.5)
            guard right > left else { continue }
            let part = NSRect(x: left, y: track.minY, width: right - left, height: track.height)
            let shape = NSBezierPath(roundedRect: part, xRadius: 3, yRadius: 3)
            NSColor.labelColor.withAlphaComponent(0.13).setFill()
            shape.fill()
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            if let time, time > a {
                NSColor.labelColor.withAlphaComponent(0.38).setFill()
                NSRect(x: part.minX, y: part.minY, width: x(time) - part.minX, height: part.height).fill()
            }
            studentColor.withAlphaComponent(0.85).setFill()
            for q in questions where q.end > a && q.start < b {
                NSRect(x: x(q.start), y: part.minY, width: max(2.5, x(q.end) - x(q.start)), height: part.height).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        for m in marks {
            m.color.setFill()
            NSBezierPath(ovalIn: NSRect(x: min(max(x(m.time) - 2.5, 0), bounds.width - 5), y: track.minY - 8, width: 5, height: 5)).fill()
        }
        if let hover {
            NSColor.labelColor.withAlphaComponent(0.5).setFill()
            NSRect(x: x(hover) - 0.5, y: track.minY - 3, width: 1, height: track.height + 6).fill()
        }
        if let time {
            NSColor.controlAccentColor.setFill()
            let head = NSRect(x: min(max(x(time) - 2, 0), bounds.width - 4), y: track.midY - 8, width: 4, height: 16)
            NSBezierPath(roundedRect: head, xRadius: 2, yRadius: 2).fill()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    private func setHover(_ t: Double?) { hover = t; needsDisplay = true; onHover(t) }
    override func mouseMoved(with event: NSEvent) { setHover(moment(event)) }
    override func mouseExited(with event: NSEvent) { setHover(nil) }
    override func mouseDown(with event: NSEvent) { guard duration > 0 else { return }; onSeek(moment(event)) }
    override func mouseDragged(with event: NSEvent) { guard duration > 0 else { return }; setHover(moment(event)); onSeek(moment(event)) }
    override func mouseUp(with event: NSEvent) { if !bounds.contains(convert(event.locationInWindow, from: nil)) { setHover(nil) } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow?: onSeek(max(0, (time ?? 0) - 5))
        case .rightArrow?: onSeek(min(duration, (time ?? 0) + 5))
        default: super.keyDown(with: event)
        }
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "Position in the lecture" }
    override func accessibilityValue() -> Any? { "\(clockStamp(time ?? 0)) of \(clockStamp(duration))" }
    override func accessibilityPerformIncrement() -> Bool { onSeek(min(duration, (time ?? 0) + 15)); return true }
    override func accessibilityPerformDecrement() -> Bool { onSeek(max(0, (time ?? 0) - 15)); return true }
}

/// The widest line of transcript that is still comfortable to read, and where it sits in a pane.
private func readerColumn(_ width: CGFloat) -> (x: CGFloat, width: CGFloat) {
    let side: CGFloat = width < 440 ? 18 : width < 560 ? 24 : 32
    let column = min(720, max(0, width - 2 * side))
    return (((width - column) / 2).rounded(), column)
}

/// Above the transcript: the title, what lecture it is, what can be done with it, and the player.
/// Laid out by hand. The parts move to a line of their own when the pane is narrow.
final class ReaderHeader: NSView {
    let title = wrappingLabel("", size: 21, weight: .bold)
    let dot = NSImageView()
    let meta = label("", size: 12, color: .secondaryLabelColor)
    let badge = TranscriptBadge()
    let tabs = NSSegmentedControl(labels: ["Transcript", "Notes"], trackingMode: .selectOne, target: nil, action: nil)
    let slides = quietButton("rectangle.on.rectangle.angled", tip: "Add slides…")
    let copy = quietButton("doc.on.doc", tip: "Copy transcript")
    let share = quietButton("square.and.arrow.up", tip: "Share…")
    let file = quietButton("folder", tip: "Show file")
    let contents = quietButton("list.bullet.indent", tip: "Contents")
    let back = quietButton("gobackward.15", tip: "Back 15 seconds")
    let play = quietButton("play.circle.fill", tip: "Play", size: 26)
    let forward = quietButton("goforward.15", tip: "Forward 15 seconds")
    let time = label("", size: 12, color: .secondaryLabelColor)
    let total = label("", size: 12, color: .secondaryLabelColor)
    let timeline = TimelineView()
    let rate = quietButton("", tip: "Speed")
    /// A lecture without turns or a length has nothing to move through.
    var hasTimeline = true

    static func playSymbol(_ playing: Bool) -> NSImage? {
        quietSymbol(playing ? "pause.circle.fill" : "play.circle.fill", size: 26)?.withSymbolConfiguration(.init(paletteColors: [.white, .controlAccentColor])
            .applying(.init(pointSize: 26, weight: .regular)))
    }

    private var actions: [NSButton] { [slides, copy, share, file, contents].filter { !$0.isHidden } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.maximumNumberOfLines = 2
        title.cell?.truncatesLastVisibleLine = true
        title.isSelectable = true
        tabs.controlSize = .small
        tabs.selectedSegment = 0
        #if compiler(>=6.4)   // comes with the SDK of macOS 27, and app/build.sh also works with that of 26
        if #available(macOS 27, *) { tabs.role = .tabs }
        #endif
        play.image = Self.playSymbol(false)
        for l in [time, total] { l.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular) }
        total.alignment = .right
        rate.title = "1×"
        rate.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        for v in [title, dot, meta, badge, tabs, slides, copy, share, file, contents, back, play, forward, time, total, timeline, rate] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = true
            addSubview(v)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The height at this width. `apply` also puts everything in its place.
    @discardableResult
    func arrange(_ width: CGFloat, apply: Bool) -> CGFloat {
        func put(_ v: NSView, _ r: NSRect) { if apply { v.frame = r } }
        let column = readerColumn(width)
        let left = column.x, right = column.x + column.width
        let buttonSize = NSSize(width: 28, height: 26)
        let actionsWidth = CGFloat(actions.count) * buttonSize.width
        let wide = column.width >= 470
        func placeActions(at y: CGFloat) {
            var x = right - actionsWidth + 6
            for b in actions { put(b, NSRect(origin: NSPoint(x: x, y: y), size: buttonSize)); x += buttonSize.width }
        }
        var y: CGFloat = 16
        let titleWidth = wide ? column.width - actionsWidth - 14 : column.width
        let titleHeight = min(56, ceil(title.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: titleWidth, height: 1000)).height ?? 26))
        put(title, NSRect(x: left - 2, y: y, width: titleWidth, height: titleHeight))
        if wide { placeActions(at: y + 1) }
        y += titleHeight + 5
        // What lecture this is, and on its right the choice between its two texts.
        let tabsSize = tabs.isHidden ? .zero : tabs.fittingSize
        let badgeSize = badge.isHidden ? .zero : badge.fittingSize
        // Without that choice the buttons fit on the same line, unless the pane is very narrow.
        let mark = dot.image?.size.width ?? 9   // a dot, or a class's icon
        let metaNeeds = (dot.isHidden ? 0 : mark + 5) + ceil(meta.fittingSize.width) + 2 + (badgeSize.width > 0 ? badgeSize.width + 8 : 0)
        let oneLine = !wide && tabsSize.width == 0 && metaNeeds + actionsWidth + 4 <= column.width
        var x = left
        if !dot.isHidden { put(dot, NSRect(x: x, y: y + 9.5 - mark / 2, width: mark, height: mark)); x += mark + 5 }
        let metaRoom = right - x - (wide && tabsSize.width > 0 ? tabsSize.width + 12 : 0) - (badgeSize.width > 0 ? badgeSize.width + 8 : 0)
        let metaWidth = min(ceil(meta.fittingSize.width) + 2, max(metaRoom, 0))
        put(meta, NSRect(x: x, y: y + 1, width: metaWidth, height: 17))
        if badgeSize.width > 0 { put(badge, NSRect(x: x + metaWidth + 6, y: y + 1, width: badgeSize.width, height: badgeSize.height)) }
        if wide, tabsSize.width > 0 { put(tabs, NSRect(x: right - tabsSize.width, y: y - 2, width: tabsSize.width, height: tabsSize.height)) }
        if oneLine { placeActions(at: y - 4) }
        y += 18
        if !wide, !oneLine {
            y += 8
            if tabsSize.width > 0 { put(tabs, NSRect(x: left, y: y + 2, width: tabsSize.width, height: tabsSize.height)) }
            if tabsSize.width > 0, tabsSize.width + 8 + actionsWidth > column.width { y += tabsSize.height + 8 }   // under the tabs
            placeActions(at: y)
            y += buttonSize.height
        }
        if hasTimeline {
            y += 10
            let row: CGFloat = 30
            let plays = !play.isHidden
            let roomy = column.width >= 400
            var x = left - 5
            for b in [back, forward] { if apply { b.isHidden = !(plays && roomy) } }
            if plays {
                if roomy { put(back, NSRect(x: x, y: y + 1, width: 28, height: 28)); x += 28 }
                put(play, NSRect(x: x, y: y - 2, width: 34, height: 34)); x += 34
                if roomy { put(forward, NSRect(x: x, y: y + 1, width: 28, height: 28)); x += 28 }
                x += 8
            } else { x = left }
            let digits = ceil(NSAttributedString(string: clockStamp(max(timeline.duration, 0)).map { $0.isNumber ? "0" : String($0) }.joined(),
                                                 attributes: [.font: time.font!]).size().width) + 6
            put(time, NSRect(x: x, y: y + 7, width: digits, height: 16)); x += digits + 8
            var end = right
            if plays {
                put(rate, NSRect(x: end - 38 + 6, y: y, width: 38, height: 26)); end -= 38
            }
            if apply { total.isHidden = !roomy; rate.isHidden = !plays }
            if roomy { put(total, NSRect(x: end - digits, y: y + 7, width: digits, height: 16)); end -= digits + 8 }
            put(timeline, NSRect(x: x, y: y + 1, width: max(0, end - x), height: 28))
            y += row
        }
        if apply {
            for v in [time, timeline] as [NSView] { v.isHidden = !hasTimeline }
            if !hasTimeline { for v in [back, play, forward, total, rate] as [NSView] { v.isHidden = true } }
        }
        return y + 10
    }

    override func layout() {
        super.layout()
        arrange(bounds.width, apply: true)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

/// The rows of Contents, placed by hand: a tutorial has hundreds of questions, and NSStackView takes seconds over those.
private final class ContentsRows: NSView {
    var arrangedSubviews: [NSView] { subviews }
    override var isFlipped: Bool { true }

    /// A heading is a label. Every other row has its time and its text in it.
    func arrange(_ width: CGFloat) {
        guard width > 100 else { return }
        let inner = width - 22
        var y: CGFloat = 18
        for view in subviews {
            guard view is ClickRow, let stamp = view.subviews.first as? NSTextField, let text = view.subviews.last as? NSTextField else {
                if y > 18 { y += 15 }
                view.frame = NSRect(x: 16, y: y, width: inner - 4, height: 14)
                y += 18
                continue
            }
            let left = 6 + stamp.frame.width - 4 + 6
            text.preferredMaxLayoutWidth = inner - left - 4
            let height = ceil(text.intrinsicContentSize.height)
            view.frame = NSRect(x: 12, y: y, width: inner, height: height + 8)
            text.frame = NSRect(x: left - 2, y: 4, width: inner - left, height: height)
            stamp.frame.origin = NSPoint(x: 4, y: text.frame.maxY - text.firstBaselineOffsetFromTop + stamp.firstBaselineOffsetFromTop - stamp.frame.height)
            y += height + 9
        }
        frame = NSRect(x: 0, y: 0, width: width, height: y + 17)
    }
}

/// Chapters, marks and questions, each with its time. Clicking one goes there.
final class ContentsList: NSView {
    private let stack = ContentsRows()
    private let scroll = NSScrollView()
    var onPick: (TranscriptAnchor) -> Void = { _ in }
    private(set) var titles: [String] = []

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.documentView = stack
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        stack.arrange(scroll.contentSize.width)
        // A scroller that is always shown takes its room once the rows are there.
        if scroll.contentSize.width != stack.frame.width { stack.arrange(scroll.contentSize.width) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 0.5, height: bounds.height).fill()
    }

    /// Another lecture: its list starts at the top.
    func toTop() { stack.scroll(.zero) }

    func fill(_ anchors: [TranscriptAnchor]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        titles = []
        let wide = (anchors.map(\.time).max() ?? 0) >= 3600
        for (kind, heading) in [(TranscriptAnchor.Kind.chapter, "Chapters"), (.mark, "Your marks"), (.question, "Questions")] {
            let found = anchors.filter { $0.kind == kind }
            guard !found.isEmpty else { continue }
            titles.append(heading)
            stack.addSubview(label(heading, size: 11, weight: .semibold, color: .secondaryLabelColor))
            for a in found {
                titles.append(a.title)
                let stamp = label(clockStamp(a.time), size: 10.5, color: .secondaryLabelColor)
                stamp.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
                stamp.setFrameSize(NSSize(width: wide ? 50 : 38, height: ceil(stamp.intrinsicContentSize.height)))
                let text = wrappingLabel(a.title, size: 12, weight: kind == .chapter ? .medium : .regular)
                text.maximumNumberOfLines = kind == .question ? 2 : 3
                text.cell?.truncatesLastVisibleLine = true
                text.isSelectable = false   // it would show the I-beam where the row shows a hand
                if kind == .mark { text.textColor = markLook(a.title).color }
                let row = ClickRow()
                row.onClick = { [weak self] in self?.onPick(a) }
                row.hoverRadius = 6
                row.addSubview(stamp)
                row.addSubview(text)
                stack.addSubview(row)
            }
        }
        needsLayout = true
    }
}

/// The reader's three parts, laid out by hand: the header, the text under it, and Contents down the right side.
final class ReaderPane: NSView {
    let header = ReaderHeader()
    let scroll = NSScrollView()
    let contents = ContentsList()
    weak var text: TranscriptTextView?
    /// At the foot of the page, over the text: what came of a correction.
    var card: CorrectionCard? {
        didSet {
            oldValue?.removeFromSuperview()
            if let card { card.translatesAutoresizingMaskIntoConstraints = true; addSubview(card) }
            needsLayout = true
        }
    }
    static let contentsWidth: CGFloat = 224
    /// Contents is on and there is something in it. It still needs a pane wide enough to leave the text its room.
    var wantsContents = false { didSet { if wantsContents != oldValue { needsLayout = true } } }
    var hasRoomForContents: Bool { bounds.width >= 470 + Self.contentsWidth }
    var showsContents: Bool { wantsContents && hasRoomForContents }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for v in [scroll, header, contents] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = true
            addSubview(v)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let side = showsContents ? Self.contentsWidth : 0
        contents.isHidden = side == 0 || header.isHidden
        contents.frame = NSRect(x: bounds.width - side, y: 0, width: side, height: bounds.height)
        let width = bounds.width - (contents.isHidden ? 0 : side)
        let top = header.isHidden ? 0 : header.arrange(width, apply: false)
        header.frame = NSRect(x: 0, y: 0, width: width, height: top)
        header.needsLayout = true
        let place = scroll.frame.width == width ? nil : text?.topLine()
        scroll.frame = NSRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
        if let text {
            // The column's width is set here and nowhere else, so the lines break once for a new width.
            let column = readerColumn(scroll.contentSize.width), inset = NSSize(width: column.x, height: 18)
            let rewrapped = text.textContainer?.size.width != column.width
            if rewrapped { text.textContainer?.size = NSSize(width: column.width, height: .greatestFiniteMagnitude) }
            if text.textContainerInset != inset { text.textContainerInset = inset }
            if let place { text.keep(place, rewrapped: rewrapped) }
        }
        let foot = card.map { card -> CGFloat in
            let wide = min(560, max(200, width - 32)), tall = card.height(for: wide)
            card.frame = NSRect(x: ((width - wide) / 2).rounded(), y: bounds.height - tall - 14, width: wide, height: tall)
            return tall + 20
        } ?? 0
        // The last paragraph can be scrolled out from under it.
        if scroll.contentInsets.bottom != foot { scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: foot, right: 0) }
    }
}

extension TranscriptTextView {
    /// The line at the top edge of the page, and how far it sits below that edge. Nil at the start of the text.
    func topLine() -> (at: Int, below: CGFloat)? {
        guard let clip = enclosingScrollView?.contentView, clip.bounds.minY > 1, let layoutManager, let textContainer, let length = textStorage?.length, length > 0 else { return nil }
        let at = layoutManager.characterIndex(for: NSPoint(x: 0, y: clip.bounds.minY - textContainerOrigin.y), in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        guard at < length else { return nil }
        return (at, box(NSRange(location: at, length: 1)).minY - clip.bounds.minY)
    }

    /// Lay the text out as far as a page that shows this stretch, or the page there is now, reaches. The rest follows on its
    /// own a moment later, as after a lecture is opened: a long one takes too long to wait for.
    func layOut(around range: NSRange) {
        guard let layoutManager, let textContainer, let length = textStorage?.length else { return }
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(length, NSMaxRange(range) + 4000)))
        let page = enclosingScrollView?.contentView.bounds ?? .zero
        if layoutManager.usedRect(for: textContainer).maxY < max(box(range).minY, page.minY) + page.height { layoutManager.ensureLayout(for: textContainer) }
        sizeToFit()
    }

    /// Put that line back where it was.
    func keep(_ place: (at: Int, below: CGFloat), rewrapped: Bool) {
        guard let scroll = enclosingScrollView, let layoutManager, let textContainer, place.at < textStorage?.length ?? 0 else { return }
        if rewrapped { layoutManager.ensureLayout(for: textContainer); sizeToFit() }
        let clip = scroll.contentView
        let y = box(NSRange(location: place.at, length: 1)).minY - place.below
        clip.setBoundsOrigin(NSPoint(x: 0, y: min(max(0, y), max(0, frame.height - clip.bounds.height))))
        scroll.reflectScrolledClipView(clip)
    }
}

/// A page with nothing on it yet: what it is for, and the way to fill it.
final class EmptyState: NSView {
    private let icon = NSImageView()
    private let title = label("", size: 17, weight: .semibold)
    private let detail = wrappingLabel("", size: 13, color: .secondaryLabelColor)
    private let button = glassButton("", target: nil, action: nil)
    private var onButton: () -> Void = {}
    private var detailWidth: NSLayoutConstraint?
    var words: [String] { [title.stringValue, detail.stringValue, button.isHidden ? "" : button.title].filter { !$0.isEmpty } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        icon.contentTintColor = .tertiaryLabelColor
        detail.alignment = .center
        button.target = self
        button.action = #selector(clicked)
        let stack = vstack([icon, title, detail, button], spacing: 8, align: .centerX)
        stack.setCustomSpacing(14, after: icon)
        stack.setCustomSpacing(16, after: detail)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // Set from the pane's width in layout. Tied to it by a constraint, the text would hold the pane open, also while
        // hidden, and stop the divider beside it.
        let width = detail.widthAnchor.constraint(equalToConstant: 340)
        detailWidth = width
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            width,
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        let fit = max(140, min(340, bounds.width - 40))
        if let detailWidth, detailWidth.constant != fit { detailWidth.constant = fit }
        super.layout()
    }

    func set(_ symbol: String, _ heading: String, _ text: String, button name: String? = nil, action: @escaping () -> Void = {}) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 40, weight: .light))
        title.stringValue = heading
        detail.stringValue = text
        button.isHidden = name == nil
        button.title = name ?? ""
        onButton = action
    }
    @objc private func clicked() { onButton() }
}

/// Which listed lecture to show: the one another page asked for, else (also while that one is not listed yet) the open one, else the first.
func lectureToShow(_ listed: [URL], open: URL?, wanted: URL?) -> Int? {
    wanted.flatMap(listed.firstIndex(of:)) ?? open.flatMap(listed.firstIndex(of:)) ?? (listed.isEmpty ? nil : 0)
}

/// The lecture list and the reader.
final class RecordingBrowser: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSMenuDelegate, AVAudioPlayerDelegate {
    private enum Row { case header(String), lecture(Int) }
    private var lectures: [PipelineStatus.Lecture] = []
    private var shown: [PipelineStatus.Lecture] = []
    private var rows: [Row] = []
    private var selectedJSON: URL?
    /// Asked for by another page. Kept until the list has it: a new draft can be opened before it is listed.
    private var wantedJSON: URL?
    /// The list is being filled, so its selection moves without a click.
    private var filling = false
    /// The day the headings were worked out for.
    private var listedDay: Date?
    private(set) var showingNotes = false
    private var player: AVAudioPlayer?
    private var softenedURL: URL?   // the copy of this recording with the typing turned down
    private var playerURL: URL?
    private var tick: Timer?
    /// The page keeps the word being said in view until it is scrolled by hand.
    private var following = false
    private var query = ""
    /// The search the rows are of. An earlier one than `query` while the lectures for that are being read.
    private var listedQuery = ""
    /// The words around the match in each row, from the first time a row needs them until the list is filled again.
    private var snippets: [URL: NSAttributedString?] = [:]
    /// The list is not filled yet because lectures are being read: whether it will keep the open one (`applyFilter`).
    private var waiting: Bool?
    private var reading = false
    /// The class whose lectures are listed, or nil for all of them. "" is the lectures without a class.
    private(set) var classFilter: String?
    private let table = NSTableView()
    private let listScroll = NSScrollView()
    private let pane = ReaderPane()
    private var header: ReaderHeader { pane.header }
    private let readerEmpty = EmptyState()
    private let empty = EmptyState()
    private let textView = TranscriptTextView()
    private var textScroll: NSScrollView { pane.scroll }
    private var rendered = RenderedTranscript()
    private var openDoc: TranscriptDoc? { didSet { openTexts = nil } }
    /// What each turn of it says, and its maths as LaTeX, for a search. Made for the first one.
    private var openTexts: [(start: Double, text: SpokenText, math: SpokenText)]?
    private let split = NSSplitView()
    private var firstListWidth: NSLayoutConstraint?
    private var contentsPopover: NSPopover?
    /// The paragraph being corrected, and the text of others that was typed and left, by lecture. Kept until it is saved or cancelled.
    private var editor: CorrectionEditor?
    private var unsaved: [URL: [PendingCorrection]] = [:]   // one for each paragraph, the last one typed in at the end
    /// Where Copy writes: the clipboard, or a private pasteboard in the self-test.
    var pasteboard = NSPasteboard.general
    var onRecord: () -> Void = {}
    var onDeleted: () -> Void = {}

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        table.addTableColumn(NSTableColumn(identifier: .init("recording")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = false
        table.focusRingType = .none
        table.selectionHighlightStyle = .regular
        table.floatsGroupRows = false
        // A row dragged to Finder, a chat or an editor is the transcript file.
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.drawsBackground = false
        listScroll.borderType = .noBorder

        func wire(_ b: NSButton, _ action: Selector) { b.target = self; b.action = action }
        wire(header.play, #selector(togglePlay))
        wire(header.back, #selector(skipBack))
        wire(header.forward, #selector(skipForward))
        wire(header.rate, #selector(pickRate(_:)))
        wire(header.slides, #selector(slidesClicked(_:)))
        wire(header.file, #selector(showFile(_:)))
        wire(header.copy, #selector(copyShown))
        wire(header.share, #selector(shareShown(_:)))
        wire(header.contents, #selector(toggleContents))
        header.tabs.target = self
        header.tabs.action = #selector(tabPicked)
        header.timeline.onSeek = { [weak self] t in self?.move(to: t) }
        header.timeline.onHover = { [weak self] t in self?.showHover(t) }
        pane.contents.onPick = { [weak self] a in self?.jump(to: a) }

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.delegate = self
        textView.onSeek = { [weak self] t in self?.seek(t) }
        textView.onSpace = { [weak self] in self?.togglePlay() }
        textView.onScroll = { [weak self] in self?.following = false }
        textView.onCorrect = { [weak self] at in self?.correct(at: at) }
        textView.correctionMenu = { [weak self] at in self?.correctionItems(at: at) ?? [] }
        textView.canCorrect = { [weak self] at in self?.turn(at: at) != nil }
        textView.postsFrameChangedNotifications = true
        textView.isAutomaticLinkDetectionEnabled = false
        textView.linkTextAttributes = [.underlineStyle: 0, .cursor: NSCursor.pointingHand]
        textView.textContainer?.lineFragmentPadding = 0
        pane.text = textView
        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.drawsBackground = false
        textScroll.borderType = .noBorder
        textScroll.automaticallyAdjustsContentInsets = false
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = false   // ReaderPane sets the width of the column

        let left = NSView()
        split.isVertical = true
        split.dividerStyle = .thin
        for v in [split, listScroll, left, pane] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        left.addSubview(listScroll)
        pane.addSubview(readerEmpty)
        split.addArrangedSubview(left)
        split.addArrangedSubview(pane)
        addSubview(split)
        addSubview(empty)
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: topAnchor),
            split.leadingAnchor.constraint(equalTo: leadingAnchor),
            split.trailingAnchor.constraint(equalTo: trailingAnchor),
            split.bottomAnchor.constraint(equalTo: bottomAnchor),
            empty.topAnchor.constraint(equalTo: topAnchor),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor),
            empty.bottomAnchor.constraint(equalTo: bottomAnchor),
            left.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            left.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            pane.widthAnchor.constraint(greaterThanOrEqualToConstant: 239),
            listScroll.topAnchor.constraint(equalTo: left.topAnchor),
            listScroll.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: left.bottomAnchor),
            readerEmpty.topAnchor.constraint(equalTo: pane.topAnchor),
            readerEmpty.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            readerEmpty.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            readerEmpty.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
        ])
        // Start with a list wide enough for most titles. The window keeps its own size at 500, so stay below that.
        firstListWidth = left.widthAnchor.constraint(equalToConstant: 264)
        firstListWidth?.priority = .init(255)
        firstListWidth?.isActive = true
        listScroll.contentView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(listResized), name: NSView.frameDidChangeNotification, object: listScroll.contentView)
        center.addObserver(self, selector: #selector(scrolledByHand), name: NSScrollView.willStartLiveScrollNotification, object: textScroll)
        center.addObserver(self, selector: #selector(placeEditor), name: NSView.frameDidChangeNotification, object: textView)
        // A wheel mouse sends only this one.
        center.addObserver(self, selector: #selector(scrolledByHand), name: NSScrollView.didLiveScrollNotification, object: textScroll)
        split.setHoldingPriority(.defaultLow + 1, forSubviewAt: 0)
        left.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        showEmpty()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Another page took this one's place.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { pause() }
    }

    // MARK: what is listed

    func reload(_ next: [PipelineStatus.Lecture]) {
        let same = next.count == lectures.count && zip(next, lectures).allSatisfy { a, b in
            a.json == b.json && a.title == b.title && a.detail == b.detail && a.cls == b.cls && a.isFinal == b.isFinal
        }
        lectures = next
        followRename()
        if same, listedDay == Calendar.current.startOfDay(for: Date()) {
            // The rows are as they were. The open lecture may still have been written again, or have got its notes.
            guard let lecture = selectedLecture, lecture.json == openedJSON, openedStamp != Self.written(lecture) else { return }
            if query.isEmpty { open(lecture, fresh: false) } else { applyFilter(keepSelection: true, keepOpen: true) }
            return
        }
        applyFilter(keepSelection: true, keepOpen: true)
    }

    /// The name a lecture has now, by its place in Transcripts, as in "Calculus/2026-11-05 14.10 Calculus". Nil when it was not renamed.
    private func newName(_ old: URL) -> String? {
        guard let data = try? Data(contentsOf: meetingsDir.appendingPathComponent("renames.json")),
              let names = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
        return names[placeInTranscripts(old)]
    }
    private func placeInTranscripts(_ json: URL) -> String {
        let path = json.deletingPathExtension().path
        return path.range(of: "/Transcripts/", options: .backwards).map { String(path[$0.upperBound...]) } ?? path
    }
    private func listed(_ name: String) -> URL? { lectures.first { placeInTranscripts($0.json) == name }?.json }

    /// The open lecture got its topic, and with it another name. It is still the same one, and so is what was typed in it.
    private func followRename() {
        for (old, typed) in unsaved where !lectures.contains(where: { $0.json == old }) {
            guard let now = newName(old).flatMap(listed) else { continue }
            unsaved[old] = nil
            unsaved[now, default: []].insert(contentsOf: typed, at: 0)
        }
        guard let old = selectedJSON, !lectures.contains(where: { $0.json == old }), let name = newName(old) else { return }
        guard let now = listed(name) else {
            // The list does not have the new name yet. It opens again as soon as it does.
            if wantedJSON == nil { wantedJSON = lectureFileURL(name + ".json") }
            return
        }
        if openedJSON == old { openedJSON = now }
        selectedJSON = now
    }

    /// A class got another colour or icon.
    func recolour() {
        guard !lectures.isEmpty else { return }
        openedStamp = nil
        applyFilter(keepSelection: true, keepOpen: true)
    }

    /// A class from the sidebar, or nil for all of them.
    func setClass(_ cls: String?) {
        guard cls != classFilter else { return }
        wantedJSON = nil
        classFilter = cls
        applyFilter(keepSelection: true)
    }

    func setQuery(_ text: String) {
        let next = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard next != query else { return }
        if selectedJSON != nil { wantedJSON = nil }
        query = next
        applyFilter(keepSelection: true)
        markFound(scroll: true)
    }

    /// Open this transcript from another page, whatever was searched for before.
    func openLecture(_ json: URL) {
        query = ""
        if let classFilter, lectures.first(where: { $0.json == json })?.cls != classFilter { self.classFilter = nil }
        wantedJSON = json
        applyFilter(keepSelection: true)
    }

    /// The list's headings: today, yesterday, the last week, then by month.
    private static func section(_ start: Date?, now: Date) -> String {
        guard let start else { return "No date" }
        let cal = localCalendar
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: start), to: cal.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2...6: return "Last 7 days"
        default: return stamp(start, cal.isDate(start, equalTo: now, toGranularity: .year) ? "MMMM" : "MMMM yyyy")
        }
    }

    /// When a lecture was, as short as its heading allows.
    private static func rowWhen(_ lecture: PipelineStatus.Lecture, now: Date) -> String {
        guard let start = lecture.start else { return lecture.when }
        switch section(start, now: now) {
        case "Today", "Yesterday": return stamp(start, "HH:mm")
        case "Last 7 days": return stamp(start, "EEE HH:mm")
        default: return stamp(start, "EEE MMM d")
        }
    }

    /// With `keepOpen` the open lecture stays in what a search found, also when its new words no longer match: nobody searched again.
    private func applyFilter(keepSelection: Bool, keepOpen: Bool = false) {
        let inClass = lectures.filter { classFilter == nil || $0.cls == classFilter }
        let unread = query.isEmpty ? [] : inClass.filter { spokenText($0, read: false) == nil }
        guard unread.isEmpty else {
            waiting = keepOpen && waiting != false
            if !keepOpen { fillMeanwhile(inClass) }
            readForSearch(unread)
            return
        }
        waiting = nil
        shown = inClass.filter { lectureMatchesSearch($0, query: query) || keepOpen && $0.json == openedJSON }
        rows = []
        listedQuery = query
        snippets = [:]
        let now = Date()
        var heading = ""
        if !query.isEmpty, !shown.isEmpty {
            rows.append(.header(shown.count == 1 ? "1 lecture" : "\(shown.count) lectures"))
        }
        for (i, x) in shown.enumerated() {
            if query.isEmpty, case let section = Self.section(x.day, now: now), section != heading {
                heading = section
                rows.append(.header(section))
            }
            rows.append(.lecture(i))
        }
        listedDay = Calendar.current.startOfDay(for: now)
        let keep = lectureToShow(shown.map(\.json), open: keepSelection ? selectedJSON : nil, wanted: wantedJSON)
        // reloadData moves the selection to the first lecture and reports it like a click.
        filling = true
        defer { filling = false }
        table.allowsEmptySelection = false
        table.reloadData()
        guard let keep else {
            if !query.isEmpty, wantedJSON == nil { wantedJSON = selectedJSON }   // open again once the search has it
            selectedJSON = nil
            stopPlayback()
            showEmpty()
            return
        }
        empty.isHidden = true
        split.isHidden = false
        let row = tableRow(keep)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row == 1 ? 0 : row)   // the first lecture with its heading
        if shown[keep].json == wantedJSON { wantedJSON = nil }
        open(shown[keep], fresh: shown[keep].json != selectedJSON)
    }

    /// One read at a time, however fast someone types. After it the list is filled for the search there is by then.
    private func readForSearch(_ unread: [PipelineStatus.Lecture]) {
        guard !reading else { return }
        reading = true
        prepareLectureSearch(unread) { [weak self] in
            guard let self else { return }
            self.reading = false
            if let keepOpen = self.waiting { self.applyFilter(keepSelection: true, keepOpen: keepOpen) }
        }
    }

    /// While lectures are read: those whose title matches, and those that were read before. The reader stays as it is.
    /// The list too when there are none yet, unless it is of another class.
    private func fillMeanwhile(_ inClass: [PipelineStatus.Lecture]) {
        let found = inClass.filter { lectureMatchesSearch($0, query: query, read: false) }
        guard !found.isEmpty || shown.contains(where: { classFilter != nil && $0.cls != classFilter }) else { return }
        shown = found
        rows = [.header("Searching…")] + found.indices.map { .lecture($0) }
        listedQuery = query
        snippets = [:]
        filling = true
        defer { filling = false }
        table.allowsEmptySelection = true   // the open lecture may not be among them
        table.reloadData()
        empty.isHidden = true
        split.isHidden = false
        guard let open = found.firstIndex(where: { $0.json == selectedJSON }) else {
            table.deselectAll(nil)
            table.scrollRowToVisible(0)
            return
        }
        table.selectRowIndexes(IndexSet(integer: tableRow(open)), byExtendingSelection: false)
        table.scrollRowToVisible(open == 0 ? 0 : tableRow(open))
    }

    private func tableRow(_ index: Int) -> Int {
        rows.firstIndex { if case .lecture(index) = $0 { return true } else { return false } } ?? 0
    }
    private func lecture(atRow row: Int) -> PipelineStatus.Lecture? {
        guard rows.indices.contains(row), case .lecture(let i) = rows[row] else { return nil }
        return shown[i]
    }

    // MARK: list

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { lecture(atRow: row) == nil }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { lecture(atRow: row) != nil }

    /// Dragging a row out hands over the transcript's Markdown file (the JSON when there is no .md).
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        lecture(atRow: row).flatMap(dragFile).map { $0 as NSURL }
    }

    /// Hand Over Lectures…, with this one ticked.
    var onHandOver: (PipelineStatus.Lecture) -> Void = { _ in }
    /// The class of the lecture that is open.
    var openClass: String? { selectedLecture?.cls }
    @objc private func handOverClickedRow() {
        if let x = lecture(atRow: menuRow) { onHandOver(x) }
    }
    /// The row the right-click menu is for. A test has no mouse and names it.
    private var uitestRow: Int?
    private var menuRow: Int { uitestRow ?? table.clickedRow }
    func uitestRowMenu(_ index: Int, _ menu: NSMenu) {
        uitestRow = shown.indices.contains(index) ? tableRow(index) : -1
        menuNeedsUpdate(menu)
    }

    private func dragFile(_ lecture: PipelineStatus.Lecture) -> URL? {
        [lecture.transcript, lecture.json].first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static let rowTitleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let rowTitleProbe = wrappingLabel("", weight: .medium)
    private static let badgeWidth = TranscriptBadge(final: false).fittingSize.width
    private static let headerHeight: CGFloat = 30
    private static let snippetHeight: CGFloat = 32
    private var measuredListWidth: CGFloat = 0

    /// What a row's title has to itself: the list's width without the cell's margins, and without the Draft badge if it has one.
    private func rowTitleWidth(_ lecture: PipelineStatus.Lecture) -> CGFloat {
        let list = max(listScroll.contentView.bounds.width, 220)
        return list - table.intercellSpacing.width - 28 - (lecture.isFinal ? 0 : 6 + Self.badgeWidth)
    }

    /// One line of title or two, with the same room above and below either. A search adds the words around the match.
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard let x = lecture(atRow: row) else { return Self.headerHeight }
        let extra = snippet(x) == nil ? 0 : Self.snippetHeight
        let room = rowTitleWidth(x)
        let line = NSAttributedString(string: x.topic, attributes: [.font: Self.rowTitleFont]).size().width
        if abs(line - room) > 6 { return (line > room ? 66 : 50) + extra }
        // Too close to tell from the text alone: ask a label like the row's own how many lines it takes.
        Self.rowTitleProbe.stringValue = x.topic
        Self.rowTitleProbe.preferredMaxLayoutWidth = room
        return (Self.rowTitleProbe.intrinsicContentSize.height > 24 ? 66 : 50) + extra
    }

    /// A title that no longer fits on one line needs a taller row, and the other way round.
    @objc private func listResized() {
        let width = listScroll.contentView.bounds.width
        // The list has its first width, so from here the split view holds it. Left on, the constraint would pull the
        // divider back after every drag. Not during layout: the split view would go back to the narrowest list.
        if let first = firstListWidth, width > 1 {
            firstListWidth = nil
            DispatchQueue.main.async { [split] in
                split.setPosition(split.arrangedSubviews[0].frame.width, ofDividerAt: 0)
                first.isActive = false
            }
        }
        guard abs(width - measuredListWidth) > 0.5 else { return }
        measuredListWidth = width   // also while the list is empty, or the next rows would be measured against an old width
        guard !rows.isEmpty else { return }
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RecordingRow() }

    /// The words around the first match in what was said. Nil when nothing is searched for, or only the title matches.
    private func snippet(_ lecture: PipelineStatus.Lecture) -> NSAttributedString? {
        guard !listedQuery.isEmpty else { return nil }
        if let made = snippets[lecture.json] { return made }
        let made = makeSnippet(lecture)
        snippets.updateValue(made, forKey: lecture.json)
        return made
    }

    private func makeSnippet(_ lecture: PipelineStatus.Lecture) -> NSAttributedString? {
        guard let said = spokenText(lecture, read: waiting == nil), let hit = said.firstMatch(listedQuery) else { return nil }
        let text = said.text
        // A little before the match and more after it, cut between words.
        var from = text.index(hit.lowerBound, offsetBy: -24, limitedBy: text.startIndex) ?? text.startIndex
        if from != text.startIndex, let space = text[from..<hit.lowerBound].firstIndex(of: " ") { from = text.index(after: space) }
        var to = text.index(hit.upperBound, offsetBy: 90, limitedBy: text.endIndex) ?? text.endIndex
        if let end = text[from..<hit.lowerBound].lastIndex(of: spokenTextBreak) { from = text.index(after: end) }
        if let end = text[hit.upperBound..<to].firstIndex(of: spokenTextBreak) { to = end }
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p]
        var strong = plain
        strong[.font] = NSFont.systemFont(ofSize: 11, weight: .bold)
        strong[.foregroundColor] = NSColor.labelColor
        let out = NSMutableAttributedString(string: (from == text.startIndex ? "" : "…") + text[from..<hit.lowerBound], attributes: plain)
        out.append(NSAttributedString(string: String(text[hit]), attributes: strong))
        out.append(NSAttributedString(string: String(text[hit.upperBound..<to]), attributes: plain))
        return out
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        guard let x = lecture(atRow: row) else {
            guard case .header(let text) = rows[row] else { return nil }
            let l = label(text, size: 11, weight: .semibold, color: .secondaryLabelColor)
            l.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(l)
            NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 14),
                                         l.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -14),
                                         l.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -5)])
            return cell
        }
        let title = wrappingLabel(x.topic, weight: .medium)
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.font = Self.rowTitleFont
        title.preferredMaxLayoutWidth = rowTitleWidth(x)
        title.invalidateIntrinsicContentSize()
        let top = NSView()
        for v in [top, title] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        top.addSubview(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            title.topAnchor.constraint(equalTo: top.topAnchor),
            title.bottomAnchor.constraint(equalTo: top.bottomAnchor),
        ])
        // Most lectures are final. Only the one that will still change says so.
        if x.isFinal {
            title.trailingAnchor.constraint(equalTo: top.trailingAnchor).isActive = true
        } else {
            let badge = TranscriptBadge(final: false)
            top.addSubview(badge)
            NSLayoutConstraint.activate([
                title.trailingAnchor.constraint(equalTo: badge.leadingAnchor, constant: -6),
                badge.trailingAnchor.constraint(equalTo: top.trailingAnchor),
                badge.topAnchor.constraint(equalTo: top.topAnchor),
                badge.bottomAnchor.constraint(lessThanOrEqualTo: top.bottomAnchor),
            ])
        }
        var bits = [Self.rowWhen(x, now: Date()), x.length, x.detail == "Second recording" ? x.detail : ""]
        if classFilter == nil { bits.insert(x.cls.isEmpty ? "Unsorted" : x.cls, at: 0) }
        let sub = label(bits.filter { !$0.isEmpty }.joined(separator: " · "), size: 11, color: .secondaryLabelColor)
        sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let dot = NSImageView(image: classMark(x.cls, size: 8))
        dot.setContentHuggingPriority(.required, for: .horizontal)
        let line = hstack(classFilter == nil ? [dot, sub] : [sub], spacing: 5)
        if x.rating == "poor" {   // as a sign: the words would be the first thing cut off
            let sign = NSImageView(image: NSImage(systemSymbolName: "waveform.badge.exclamationmark", accessibilityDescription: "Audio poor")!
                .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))!)
            sign.contentTintColor = textShade(light: 0xB45309, dark: 0xFFB45C)
            sign.toolTip = "Audio poor"
            sign.setContentHuggingPriority(.required, for: .horizontal)
            sign.setContentCompressionResistancePriority(.required, for: .horizontal)
            line.addArrangedSubview(sign)
        }
        var parts: [NSView] = [top, line]
        if let words = snippet(x) {
            let found = NSTextField(labelWithAttributedString: words)
            found.maximumNumberOfLines = 2
            found.cell?.truncatesLastVisibleLine = true
            found.cell?.wraps = true
            found.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            parts.append(found)
        }
        let text = vstack(parts, spacing: 2)
        if parts.count > 2 { text.setCustomSpacing(3, after: line) }
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        for v in parts { v.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 14),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -14),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.toolTip = [x.title, [x.when, x.detail, x.isFinal ? "Final" : "Draft"].filter { !$0.isEmpty }.joined(separator: " · ")].joined(separator: "\n")
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !filling, let x = lecture(atRow: table.selectedRow) else { return }
        wantedJSON = nil
        open(x, fresh: x.json != selectedJSON)
    }

    /// Right-click a lecture.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let x = lecture(atRow: menuRow) else { return }
        defer { addDeleteEverywhere(x, to: menu) }
        for (title, action) in [("Copy Transcript", #selector(copyClickedRow)), ("Hand Over Lectures…", #selector(handOverClickedRow)), ("Show in Finder", #selector(revealClickedRow))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
    }
    @objc private func copyClickedRow() {
        guard let x = lecture(atRow: table.clickedRow), let text = try? String(contentsOf: x.transcript, encoding: .utf8) else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
    @objc private func revealClickedRow() {
        guard let x = lecture(atRow: table.clickedRow) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dragFile(x) ?? x.json])
    }

    /// Only while a Lectern account is in use.
    private func addDeleteEverywhere(_ x: PipelineStatus.Lecture, to menu: NSMenu) {
        guard AccountController.shared.inUse else { return }
        menu.addItem(.separator())
        let item = NSMenuItem(title: "Delete everywhere…", action: #selector(deleteEverywhere(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = x.json
        menu.addItem(item)
    }
    @objc private func deleteEverywhere(_ sender: NSMenuItem) {
        guard let json = sender.representedObject as? URL, let x = lectures.first(where: { $0.json == json }), confirmDeleteEverywhere(x.title) else { return }
        Task {
            var problem = ""
            do { if try await !AccountController.shared.deleteEverywhere(json) { problem = "Lectern is working on it just now. Try again in a few minutes." } }
            catch { problem = AccountText.problem(error) }
            if !problem.isEmpty {
                let alert = NSAlert()
                alert.messageText = "The lecture was not deleted"
                alert.informativeText = problem
                alert.runModal()
            }
            onDeleted()
        }
    }
    /// Tests: what a right click on this row offers about the account.
    func uitestAccountMenu(row: Int) -> NSMenu {
        let menu = NSMenu()
        let all = (0..<table.numberOfRows).compactMap { lecture(atRow: $0) }
        if all.indices.contains(row) { addDeleteEverywhere(all[row], to: menu) }
        return menu
    }

    // MARK: reader

    /// When the files of the open lecture were written: its transcript, and its study notes if it has any. Nil: read them again.
    private var openedStamp: [Date?]?
    private static func written(_ lecture: PipelineStatus.Lecture) -> [Date?] {
        [lecture.json, lecture.notes].map { file in
            file.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
        }
    }
    private var openedJSON: URL?
    private var placing = false
    /// Where the text that is not showing was left: the notes, or the transcript while the notes are up.
    private var otherOffset = NSPoint.zero
    /// The moment of the lecture at the top of the transcript while the notes are up, for when it is written again meanwhile.
    private var otherPlace: (time: Double, below: CGFloat, written: Date?)?

    private func open(_ lecture: PipelineStatus.Lecture, fresh: Bool) {
        let switching = lecture.json != openedJSON
        if switching { leaveEditor(); pane.card = nil; window?.undoManager?.removeAllActions(withTarget: self) }
        // Written again while somebody types: the page waits until that is saved or cancelled.
        else if editor != nil { header.badge.set(final: lecture.isFinal); return }
        if fresh || switching {
            showingNotes = false
            otherOffset = .zero
            otherPlace = nil
        }
        let now = Self.written(lecture)
        if !fresh, !switching, openedStamp == now {
            header.badge.set(final: lecture.isFinal)
            return
        }
        selectedJSON = lecture.json
        openedJSON = lecture.json
        openedStamp = now
        let doc = loadTranscript(lecture)
        let place = switching ? nil : spokenPlace()
        if doc.notes == nil { showingNotes = false }
        openDoc = doc
        header.title.stringValue = lecture.topic
        header.title.toolTip = doc.title
        header.badge.set(final: lecture.isFinal)
        header.badge.isHidden = false
        header.dot.image = classMark(lecture.cls)
        var meta = [lecture.cls.isEmpty ? "Unsorted" : lecture.cls, doc.when, doc.duration.map(lengthLabel) ?? "", beyondBadge(doc.detail)]
        if lecture.topic == lecture.cls { meta.removeFirst() }
        let deck = attachedSlideNames(beside: lectureSlideAnchor(lecture))
        if !deck.isEmpty { meta.append("Slides: " + deck.joined(separator: ", ")) }
        header.meta.stringValue = meta.filter { !$0.isEmpty }.joined(separator: " · ")
        header.meta.toolTip = header.meta.stringValue
        header.tabs.isHidden = doc.notes == nil
        header.tabs.selectedSegment = showingNotes ? 1 : 0
        setTip(header.slides, deck.isEmpty ? "Add slides…" : "Slides…")
        setTip(header.copy, showingNotes ? "Copy notes" : "Copy transcript")
        header.isHidden = false
        readerEmpty.isHidden = true
        textScroll.isHidden = false
        let kept = textScroll.contentView.bounds.origin
        let text = textView.string, selected = textView.selectedRanges
        render()
        if !switching, textView.string == text { textView.selectedRanges = selected }
        if switching { textView.scroll(.zero); pane.contents.toTop() }
        else if let place, !showingNotes { show(place) }
        else { textScroll.contentView.scroll(to: kept); textScroll.reflectScrolledClipView(textScroll.contentView) }
        preparePlayer(doc.audio, duration: doc.duration, keep: !switching)
        textView.seekEnabled = player != nil && !showingNotes
        pane.needsLayout = true
        markFound(scroll: switching)
        if !showingNotes, let left = unsaved[lecture.json]?.last { edit(left) }
    }

    /// Put the open lecture's text on the page at the size that is set.
    private func render() {
        guard let doc = openDoc else { return }
        textView.clearHover()
        textView.nowRange = nil
        textView.foundRanges = []
        rendered = renderTranscript(doc, showingNotes: showingNotes, size: ReaderPref.size)
        if let storage = textView.textStorage {
            // Replacing one long transcript with another moves every old run once per new one. Emptied first, none move.
            storage.beginEditing()
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
            storage.setAttributedString(rendered.text)
            storage.endEditing()
        }
        if !showingNotes {
            pane.contents.fill(rendered.anchors)
            anchors = rendered.anchors
        }
        header.contents.isHidden = anchors.isEmpty
        pane.wantsContents = ReaderPref.contents && !anchors.isEmpty
        contentsPopover?.close()
        let t = header.timeline
        t.duration = max(doc.duration ?? 0, doc.turns.last?.end ?? 0)
        t.questions = doc.turns.filter { isStudent($0.own) }.map { ($0.start, $0.end) }
        t.chapters = anchors.filter { $0.kind == .chapter }.map { ($0.time, $0.title) }
        t.marks = doc.marks.map { .init(time: $0.t, color: markLook($0.label).color, title: markTitle($0.label)) }
        header.hasTimeline = t.duration > 0
        textView.hidePencil()
        placeEditor()   // at another size of the text
    }
    /// The moment of the lecture at the top edge of the page, and how far its line sits below that edge. Other words may
    /// take its place, so a moment says where the reader was and a count of letters does not. Nil at the start, and in the notes.
    private func spokenPlace() -> (time: Double, below: CGFloat)? {
        guard let top = textView.topLine() else { return nil }
        return rendered.time(at: top.at, in: openDoc?.turns ?? []).map { ($0, top.below) }
    }

    private func show(_ place: (time: Double, below: CGFloat)) {
        guard let at = rendered.location(of: place.time, in: openDoc?.turns ?? []) else { return }
        textView.keep((at, place.below), rewrapped: true)
    }

    /// The transcript's own places, also while the notes are showing.
    private var anchors: [TranscriptAnchor] = []

    private func setTip(_ button: NSButton, _ tip: String) {
        button.toolTip = tip
        button.setAccessibilityLabel(tip)
    }

    private func setPlaying(_ playing: Bool) {
        header.play.image = ReaderHeader.playSymbol(playing)
        setTip(header.play, playing ? "Pause" : "Play")
    }

    private func showEmpty() {
        leaveEditor()
        pane.card = nil
        openedJSON = nil
        openDoc = nil
        header.isHidden = true
        textScroll.isHidden = true
        pane.wantsContents = false
        pane.needsLayout = true
        textView.clearHover()
        textView.seekEnabled = false
        textView.string = ""
        playerURL = nil
        // No lectures at all is a page of its own. A search with no match keeps the list where it was.
        let searching = !query.isEmpty
        split.isHidden = !searching
        empty.isHidden = searching
        readerEmpty.isHidden = !searching
        if searching {
            readerEmpty.set("magnifyingglass", "No matches", "Nothing in \(classFilter.map { $0.isEmpty ? "the unsorted lectures" : $0 } ?? "your lectures") says “\(query)”.")
        } else if let classFilter, !lectures.isEmpty {
            empty.set("waveform", "No lectures yet", "Record \(classFilter.isEmpty ? "a class" : classFilter), or drop a recording on this window.", button: "Record", action: onRecord)
        } else {
            empty.set("waveform", "No lectures yet",
                      "Record a class, or drop a recording on this window. Its transcript shows up here \(intelMac ? "after the next night" : "a few minutes later").")
        }
    }

    /// Search: mark every match in the open transcript, and go to the first.
    private func markFound(scroll: Bool) {
        textView.foundRanges = []
        guard !query.isEmpty, let doc = openDoc else { return }
        let text = textView.string as NSString
        var found: [NSRange] = [], from = 0
        while from < text.length, found.count < 500 {
            let hit = text.range(of: query, options: .caseInsensitive, range: NSRange(location: from, length: text.length - from))
            if hit.location == NSNotFound { break }
            found.append(hit)
            from = NSMaxRange(hit)
        }
        if !showingNotes, found.count < 500 {
            // Maths is drawn as notation, so what was said is not always on the page. Then mark the formulas of the turn that says it.
            let texts = openTexts ?? doc.turns.map { ($0.start, SpokenText($0.text), SpokenText($0.math)) }
            openTexts = texts
            var said = Set(texts.filter { $0.text.firstMatch(query) != nil }.map(\.start))
            if said.isEmpty, found.isEmpty { said = Set(texts.filter { $0.math.firstMatch(query) != nil }.map(\.start)) }   // typed as LaTeX
            said.formIntersection(doc.turns.filter { !$0.mathSpans.isEmpty }.map(\.start))
            rendered.text.enumerateAttribute(transcriptTurnKey, in: NSRange(location: 0, length: said.isEmpty ? 0 : text.length)) { value, range, _ in
                guard let start = (value as? NSNumber)?.doubleValue, said.contains(start),
                      !found.contains(where: { NSLocationInRange($0.location, range) }) else { return }
                rendered.text.enumerateAttribute(mathNotationKey, in: range) { latex, formula, _ in
                    if latex != nil { found.append(formula) }
                }
            }
            found.sort { $0.location < $1.location }
        }
        textView.foundRanges = found
        if scroll, let first = found.first {
            following = false
            reveal(first, animated: false)
        }
    }

    /// Bring a stretch of text into view: a third of the way down the page, or this far under its top edge.
    private func reveal(_ range: NSRange, animated: Bool, below top: CGFloat? = nil) {
        window?.contentView?.layoutSubtreeIfNeeded()
        let clip = textScroll.contentView
        textView.layOut(around: range)
        let box = textView.box(range)
        let bottom = max(0, textView.frame.height - clip.bounds.height)
        let to = NSPoint(x: 0, y: min(max(0, box.minY - (top ?? clip.bounds.height * 0.3)), bottom))
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.3; clip.animator().setBoundsOrigin(to) }
        } else { clip.scroll(to: to) }
        textScroll.reflectScrolledClipView(clip)
    }

    /// A chapter, a mark or a question: show it, and play from there if there is something to play.
    private func jump(to anchor: TranscriptAnchor) {
        var anchor = anchor
        if showingNotes {
            showNotes(false)
            // The transcript may have been written again meanwhile. Then the place is another one.
            anchor = anchors.filter { $0.kind == anchor.kind }.min { abs($0.time - anchor.time) < abs($1.time - anchor.time) } ?? anchor
        }
        reveal(NSRange(location: anchor.location, length: 1), animated: true)
        following = true
        if let player { player.currentTime = min(anchor.time, player.duration); updateTime(scroll: false) } else { showPlace(anchor.time) }
        contentsPopover?.close()
    }

    /// Next or previous of the marks made in class (Lecture menu).
    func jumpMark(_ step: Int) {
        let marks = anchors.filter { $0.kind == .mark }
        let now = player?.currentTime ?? header.timeline.time ?? 0
        let next = step > 0 ? marks.first { $0.time > now + 0.5 } : marks.last { $0.time < now - 0.5 }
        guard let next else { return }
        jump(to: next)
    }

    // MARK: playing

    private func preparePlayer(_ url: URL?, duration: Double?, keep: Bool) {
        if keep, url == playerURL, player != nil || url == nil { updateTime(scroll: false); return }
        stopPlayback()
        playerURL = url
        let shownLength = clockStamp(duration ?? 0)
        softenedURL = url.flatMap { SoftenedCopies.url(for: $0) }
        let softened = KeyClickPref.play ? softenedURL.flatMap { try? AVAudioPlayer(contentsOf: $0) } : nil
        guard let url, let p = softened ?? (try? AVAudioPlayer(contentsOf: url)) else {
            header.play.isHidden = true
            header.timeline.time = nil
            header.time.stringValue = header.hasTimeline ? clockStamp(0) : ""
            header.total.stringValue = shownLength
            player = nil
            return
        }
        p.delegate = self
        p.enableRate = true
        p.rate = ReaderPref.rate
        p.prepareToPlay()
        player = p
        header.play.isHidden = false
        showRate()
        setPlaying(false)
        header.timeline.duration = max(header.timeline.duration, duration ?? p.duration)
        header.hasTimeline = true
        header.timeline.time = 0
        header.time.stringValue = clockStamp(0)
        header.total.stringValue = clockStamp(header.timeline.duration)
    }

    private func stopPlayback() {
        tick?.invalidate(); tick = nil
        player?.stop()
        player = nil
        textView.nowRange = nil
    }

    func pause() { if isPlaying { togglePlay() } }

    @objc func togglePlay() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            tick?.invalidate(); tick = nil
            setPlaying(false)
        } else {
            following = true
            player.rate = ReaderPref.rate
            player.play()
            setPlaying(true)
            tick?.invalidate()
            tick = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.updateTime(scroll: true) }
        }
    }

    private func updateTime(scroll: Bool) {
        guard let player else { return }
        header.timeline.time = player.currentTime
        if !hovering { header.time.stringValue = clockStamp(player.currentTime) }
        if !showingNotes {
            let word = player.isPlaying || player.currentTime > 0 ? rendered.word(at: player.currentTime) : nil
            textView.nowRange = word
            if scroll, following, player.isPlaying, let word {
                let box = textView.box(word), seen = textScroll.contentView.bounds
                if box.minY < seen.minY + 20 || box.maxY > seen.maxY - 70 { reveal(word, animated: true) }
            }
        }
        if !player.isPlaying && player.currentTime >= player.duration - 0.05 {
            setPlaying(false)
            tick?.invalidate(); tick = nil
        }
    }

    @objc private func scrolledByHand() { following = false }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        setPlaying(false)
        tick?.invalidate(); tick = nil
        updateTime(scroll: false)
    }

    /// A word or a time in the text: play from there.
    private func seek(_ t: Double) {
        guard let player else { return }
        player.currentTime = min(max(0, t), player.duration)
        following = true
        if !player.isPlaying { togglePlay() }
        updateTime(scroll: false)
    }

    /// The timeline: go there, playing or not. The text comes along.
    private func move(to t: Double) {
        if let player {
            player.currentTime = min(max(0, t), max(0, player.duration - 0.05))
            following = true
            updateTime(scroll: false)
        } else { showPlace(t) }
        guard !showingNotes else { return }
        if let word = rendered.word(at: t) { reveal(word, animated: false) }
        else if let i = openDoc?.turns.lastIndex(where: { $0.start <= t }), let turn = openDoc?.turns[i] {
            // Without audio the words carry no times, so go to the turn.
            var at = NSRange(location: NSNotFound, length: 0)
            rendered.text.enumerateAttribute(transcriptTurnKey, in: NSRange(location: 0, length: rendered.text.length)) { value, range, stop in
                if (value as? NSNumber)?.doubleValue == turn.start { at = range; stop.pointee = true }
            }
            if at.location != NSNotFound { reveal(NSRange(location: at.location, length: 1), animated: false) }
        }
    }

    /// Without audio nothing else moves the line's place: the next arrow key goes on from here.
    private func showPlace(_ t: Double) {
        header.timeline.time = t
        header.time.stringValue = clockStamp(t)
    }

    private var hovering = false
    /// Over the timeline, the time at the left is the one under the pointer.
    private func showHover(_ t: Double?) {
        hovering = t != nil
        header.time.stringValue = clockStamp(t ?? header.timeline.time ?? 0)
        header.time.textColor = t == nil ? .secondaryLabelColor : .controlAccentColor
        header.timeline.toolTip = t.flatMap { t in
            let mark = header.timeline.marks.first { abs($0.time - t) < header.timeline.duration * 0.008 }?.title
            return mark ?? header.timeline.chapters.last { $0.time <= t }?.title
        }
    }

    @objc func skipBack() { move(to: (player?.currentTime ?? 0) - 15) }
    @objc func skipForward() { move(to: (player?.currentTime ?? 0) + 15) }

    @objc private func pickRate(_ sender: NSButton) {
        let menu = NSMenu()
        for r in ReaderPref.rates {
            let item = NSMenuItem(title: ReaderPref.rateTitle(r), action: #selector(ratePicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = r
            item.state = r == ReaderPref.rate ? .on : .off
            menu.addItem(item)
        }
        if softenedURL != nil {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Soften My Typing", action: #selector(softenPicked), keyEquivalent: "")
            item.target = self
            item.state = KeyClickPref.play ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }
    /// The other of the two, from the same moment on.
    @objc private func softenPicked() {
        KeyClickPref.play.toggle()
        guard let player, let playerURL else { return }
        let at = player.currentTime, playing = player.isPlaying, follow = following
        preparePlayer(playerURL, duration: header.timeline.duration, keep: false)
        self.player?.currentTime = at
        if playing { togglePlay() }
        following = follow
        updateTime(scroll: false)
    }
    @objc private func ratePicked(_ sender: NSMenuItem) {
        guard let r = sender.representedObject as? Float else { return }
        ReaderPref.rate = r
        player?.rate = r
        showRate()
    }
    private func showRate() {
        header.rate.title = ReaderPref.rateTitle(ReaderPref.rate)
        header.rate.setAccessibilityLabel("Speed, " + header.rate.title)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let raw = (link as? URL)?.absoluteString ?? (link as? String) ?? ""
        if raw.hasPrefix("lectern://speaker/"), let turn = Int(raw.dropFirst("lectern://speaker/".count)) { nameSpeaker(turn, at: charIndex); return true }
        if raw == "lectern://forget-names" { forgetUnplaced("name"); return true }
        if raw == "lectern://forget-texts" { forgetUnplaced("text"); return true }
        guard raw.hasPrefix("lectern://t/"), let t = Double(raw.dropFirst("lectern://t/".count)) else { return false }
        if showingNotes {   // a time in the notes: back to the transcript, at that moment
            showNotes(false)
            move(to: t)
        }
        seek(t)
        return true
    }

    // MARK: correct a paragraph

    /// The paragraph whose words are at this place of the page.
    private func turn(at place: Int) -> TranscriptTurn? {
        guard !showingNotes, editor?.isSaving != true, let storage = textView.textStorage, place >= 0, place < storage.length,
              storage.attribute(transcriptSpeakerKey, at: place, effectiveRange: nil) as? String != "Mark",
              let start = (storage.attribute(transcriptTurnKey, at: place, effectiveRange: nil) as? NSNumber)?.doubleValue else { return nil }
        return openDoc?.turns.first { $0.start == start && $0.speaker == storage.attribute(transcriptSpeakerKey, at: place, effectiveRange: nil) as? String }
    }

    /// Where the words of a paragraph are, without its time and the speaker's name.
    private func speech(of turn: TranscriptTurn) -> NSRange? {
        guard let storage = textView.textStorage else { return nil }
        var found: NSRange?
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, range, stop in
            let same = (attrs[transcriptTurnKey] as? NSNumber)?.doubleValue == turn.start && attrs[transcriptSpeakerKey] as? String == turn.speaker
                && attrs[transcriptKindKey] as? String == "speech"
            if same { found = found.map { NSUnionRange($0, range) } ?? range } else if found != nil { stop.pointee = true }
        }
        return found
    }

    private func correct(at place: Int) {
        guard let turn = turn(at: place) else { return }
        if editor?.turn.index == turn.index { editor?.focus(); return }
        leaveEditor()
        let left = openedJSON.flatMap { unsaved[$0] }?.first { $0.turn.start == turn.start && $0.turn.speaker == turn.speaker }
        edit(left ?? PendingCorrection(turn: turn, text: turn.stored))
        if left != nil { return }
        // The word that was clicked is the one to correct. Maths is one piece on the page and many words in the field.
        if turn.mathSpans.isEmpty, let speech = speech(of: turn), place >= speech.location, let storage = textView.textStorage {
            let before = storage.attributedSubstring(from: NSRange(location: speech.location, length: place - speech.location)).string
            let extra = turn.text.hasPrefix("[unclear]") && !turn.stored.hasPrefix("[unclear]") ? 1 : 0
            editor?.select(word: max(0, wordRanges(before + (writesWithoutSpaces(turn.language) ? "字" : "x"), turn.language).count - 1 - extra))
        }
    }

    /// The Lecture menu: the paragraph that is selected, being said, or at the top of the page.
    func correctParagraph() {
        guard !showingNotes, let doc = openDoc, !doc.turns.isEmpty else { return }
        let selected = textView.selectedRange()
        let now = player?.isPlaying == true || (player?.currentTime ?? 0) > 0 ? textView.nowRange?.location : nil
        pause()
        let place = selected.length > 0 ? selected.location : now ?? selected.location
        if turn(at: place) != nil { correct(at: place) } else if let first = doc.turns.first, let at = speech(of: first) { correct(at: at.location) }
        if let turn = editor?.turn, let at = speech(of: turn) {
            let box = textView.box(at), seen = textScroll.contentView.bounds
            if box.minY < seen.minY || box.minY > seen.maxY - 100 { reveal(at, animated: false) }
        }
    }
    var canCorrect: Bool { !showingNotes && openDoc?.turns.isEmpty == false && editor?.isSaving != true }

    /// Right-click on a paragraph.
    private func correctionItems(at place: Int) -> [NSMenuItem] {
        guard let turn = turn(at: place) else { return [] }
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.representedObject = NSNumber(value: place)
            return i
        }
        return [item("Correct Paragraph…", #selector(correctFromMenu(_:)))]
            + (turn.was == nil ? [] : [item("Put Back What Lectern Heard", #selector(putBackFromMenu(_:)))])
    }
    @objc private func correctFromMenu(_ sender: NSMenuItem) {
        if let place = (sender.representedObject as? NSNumber)?.intValue { correct(at: place) }
    }
    @objc private func putBackFromMenu(_ sender: NSMenuItem) {
        guard let place = (sender.representedObject as? NSNumber)?.intValue, let turn = turn(at: place), let was = turn.was else { return }
        change(turn, to: was)
    }

    private func edit(_ what: PendingCorrection) {
        let e = CorrectionEditor(what.turn, text: what.text, size: ReaderPref.size)
        e.onCancel = { [weak self] in self?.closeEditor() }
        e.onSave = { [weak self, weak e] text in self?.change(what.turn, to: text, from: e) }
        e.onResize = { [weak self] in self?.placeEditor() }
        editor = e
        textView.hidePencil()
        textView.clearHover()
        textView.addSubview(e)
        placeEditor()
        DispatchQueue.global(qos: .utility).async(execute: readDictionary)   // for the offer after it is saved
        e.focus()
    }

    /// Over its paragraph, which takes as much room as the editor needs.
    @objc private func placeEditor() {
        guard let e = editor, let storage = textView.textStorage, let container = textView.textContainer, !placing else { return }
        // Written again meanwhile, its paragraph may be another one: then the one that is said at that time.
        guard let turn = openDoc?.turns.first(where: { $0.start == e.turn.start && $0.speaker == e.turn.speaker })
            ?? openDoc?.turns.last(where: { $0.start <= e.turn.start }) ?? openDoc?.turns.first, let range = speech(of: turn) else { return }
        placing = true
        defer { placing = false }
        let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle ?? .default
        let usual = (ReaderPref.size * 0.95).rounded(), left = style.headIndent
        let words = NSRange(location: range.location, length: max(1, range.length - 1))
        let x = textView.textContainerOrigin.x + left - 10, width = container.size.width - left + 20
        let height = e.height(for: width), box = textView.box(words)
        let room = max(usual, height - box.height - 5 + usual)
        if abs(style.paragraphSpacing - room) > 0.5, let wider = style.mutableCopy() as? NSMutableParagraphStyle {
            wider.paragraphSpacing = room
            storage.addAttribute(.paragraphStyle, value: wider, range: (storage.string as NSString).paragraphRange(for: words))
            textView.layOut(around: words)
        }
        e.frame = NSRect(x: x, y: box.minY - 5, width: width, height: height)
        textView.covered = words
    }

    /// Nothing is lost when another lecture or another paragraph is opened: what was typed is there again when this one is.
    private func leaveEditor() {
        guard let e = editor, let json = openedJSON else { return }
        forgetTyped(e.turn, in: json)
        if e.isChanged { unsaved[json, default: []].append(PendingCorrection(turn: e.turn, text: e.text)) }
        removeEditor()
    }

    private func forgetTyped(_ turn: TranscriptTurn, in json: URL) {
        unsaved[json]?.removeAll { $0.turn.start == turn.start && $0.turn.speaker == turn.speaker }
        if unsaved[json]?.isEmpty == true { unsaved[json] = nil }
    }

    private func removeEditor() {
        editor?.removeFromSuperview()
        editor = nil
        textView.covered = nil
    }

    /// The paragraph is saved or was cancelled. What was typed in another one is there again.
    private func closeEditor() {
        if let e = editor, let json = openedJSON { forgetTyped(e.turn, in: json) }
        removeEditor()
        openedStamp = nil   // the room the editor took, and what was written meanwhile
        if let lecture = selectedLecture { open(lecture, fresh: false) }
        if editor == nil { window?.makeFirstResponder(textView) }
    }

    /// Save a paragraph's new text to every file of the lecture. `from` is the editor it was typed in. Undo and the menu
    /// have none, and what is being typed meanwhile has nothing to do with them: it is put aside and comes back.
    private func change(_ turn: TranscriptTurn, to text: String, undoing: Bool = false, from typed: CorrectionEditor? = nil) {
        guard let doc = openDoc, let lecture = selectedLecture, let id = openedJSON else { return }
        if let typed { typed.isSaving = true } else if editor?.isSaving != true { leaveEditor() }
        pane.card = nil
        let old = turn.stored
        saveEdit(lecture.json, editRequest("text", doc, turn, ["text": text])) { [weak self] answer in
            guard let self else { return }
            let id = self.openedJSON == id ? id : self.newName(id).flatMap(self.listed) ?? id   // renamed while it was saved
            let problem = answer.ok ? nil : answer.problem
            if problem == nil, typed != nil { self.forgetTyped(turn, in: id) }
            guard self.openedJSON == id else { return }   // another lecture is open now
            if let problem, let typed, typed === self.editor { typed.fail(problem); return }
            if problem == nil, let typed, typed === self.editor { self.closeEditor() } else {
                if self.editor?.isSaving != true { self.leaveEditor() }
                self.openedStamp = nil
                if let lecture = self.selectedLecture { self.open(lecture, fresh: false) }
            }
            if let problem { self.show(CorrectionCard(problem, canUndo: false, offers: [])); return }
            // The accurate version may have come meanwhile. Then the paragraph has other words around the correction.
            let now = self.openDoc?.turns.first { $0.stored == text && abs($0.start - turn.start) < 0.01 }
            if let now {
                // Typed in this very paragraph before it was undone: it is about the text that is there now.
                if let i = self.unsaved[id]?.firstIndex(where: { $0.turn.start == turn.start && $0.turn.speaker == turn.speaker }), let left = self.unsaved[id]?[i] {
                    let again = PendingCorrection(turn: now, text: left.text)
                    self.unsaved[id]?[i] = again
                    if let e = self.editor, !e.isSaving, e.turn.start == turn.start, e.turn.speaker == turn.speaker { self.removeEditor(); self.edit(again) }
                }
                self.window?.undoManager?.registerUndo(withTarget: self) { me in me.change(now, to: old, undoing: !undoing) }
                self.window?.undoManager?.setActionName("Correction")
            }
            let card = CorrectionCard(undoing ? "Put back in the transcript, the subtitles and the JSON." : "Corrected in the transcript, the subtitles and the JSON.",
                                      canUndo: now != nil && !undoing, offers: undoing || turn.language != englishCode ? [] : wordOffers(from: old, to: text, cls: lecture.cls))
            card.onUndo = { [weak self] in if let now { self?.window?.undoManager?.removeAllActions(withTarget: self as Any); self?.change(now, to: old, undoing: true) } }
            self.show(card)
        }
    }

    private func show(_ card: CorrectionCard) {
        card.onClose = { [weak self] in self?.pane.card = nil }
        card.onResize = { [weak self] in self?.pane.needsLayout = true }
        pane.card = card
    }

    // MARK: who speaks

    private var nameEditor: (popover: NSPopover, editor: SpeakerNameEditor)?

    private func nameSpeaker(_ row: Int, at place: Int) {
        guard let doc = openDoc, doc.turns.indices.contains(row), let json = openedJSON else { return }
        let turn = doc.turns[row]
        nameEditor?.popover.close()
        let popover = NSPopover()
        let editor = SpeakerNameEditor(turn, namesakes: doc.namesakes(turn)) { [weak self] name, all in
            saveEdit(json, editRequest("name", doc, turn, ["name": name, "all": all])) { answer in
                guard let self else { return }
                guard answer.ok else { self.nameEditor?.editor.failed(answer.problem); return }
                popover.close()
                self.nameEditor = nil
                self.wasEdited(json, answer)
            }
        }
        popover.contentViewController = editor
        popover.behavior = .transient
        nameEditor = (popover, editor)
        var name = NSRange(location: place, length: 1)
        _ = textView.textStorage?.attribute(.link, at: place, longestEffectiveRange: &name, in: NSRange(location: 0, length: rendered.text.length))
        popover.show(relativeTo: textView.box(name), of: textView, preferredEdge: .maxY)
    }

    private func forgetUnplaced(_ kind: String) {
        guard let doc = openDoc, let json = openedJSON else { return }
        var request: [String: Any] = ["do": "forget", "kind": kind]
        if !doc.id.isEmpty { request["id"] = doc.id }
        saveEdit(json, request) { [weak self] answer in if answer.ok { self?.wasEdited(json, answer) } else { NSSound.beep() } }
    }

    /// The open lecture was changed here. Its files keep their dates, so nothing else would show that.
    private func wasEdited(_ json: URL, _ answer: EditAnswer) {
        guard openedJSON == json, let lecture = lectures.first(where: { $0.json == json }) else { return }
        guard answer.json == nil || answer.json == json || FileManager.default.fileExists(atPath: json.path) else { return }   // renamed: the list follows
        openedStamp = nil
        open(lecture, fresh: false)
    }

    // MARK: what can be done with a lecture

    @objc private func tabPicked() { showNotes(header.tabs.selectedSegment == 1) }

    private func showNotes(_ notes: Bool) {
        guard notes != showingNotes, let lecture = selectedLecture else { return }
        leaveEditor()
        let leaving = textScroll.contentView.bounds.origin, back = otherOffset
        let place = notes ? spokenPlace().map { ($0.time, $0.below, openedStamp?.first ?? nil) } : otherPlace
        showingNotes = notes
        openedStamp = nil   // the same file, but the other text
        open(lecture, fresh: false)
        // Lay the text out first: until then the page is only as long as the one it replaces.
        if let text = textView.textContainer { textView.layoutManager?.ensureLayout(for: text) }
        textView.sizeToFit()
        if !notes, let place, place.written != openedStamp?.first ?? nil {
            show((place.time, place.below))   // it was written again while the notes were up
        } else {
            textScroll.contentView.scroll(to: back)
            textScroll.reflectScrolledClipView(textScroll.contentView)
        }
        otherOffset = leaving
        otherPlace = notes ? place : nil
        markFound(scroll: false)
    }

    /// Down the right side when there is room for it, otherwise over the text.
    @objc func toggleContents() {
        guard !anchors.isEmpty else { return }
        if pane.hasRoomForContents {
            ReaderPref.contents.toggle()
            pane.wantsContents = ReaderPref.contents
            return
        }
        if let contentsPopover, contentsPopover.isShown { contentsPopover.close(); return }
        let list = ContentsList(frame: NSRect(x: 0, y: 0, width: 260, height: 340))
        list.fill(anchors)
        list.onPick = { [weak self] a in self?.jump(to: a) }
        let popover = NSPopover()
        let controller = NSViewController()
        controller.view = list
        popover.contentViewController = controller
        popover.contentSize = list.frame.size
        popover.behavior = .transient
        contentsPopover = popover
        popover.show(relativeTo: header.contents.bounds, of: header.contents, preferredEdge: .maxY)
    }

    /// View menu: bigger or smaller text. The place on the page stays.
    func stepTextSize(_ step: Int) {
        let i = ReaderPref.sizes.firstIndex(of: ReaderPref.size) ?? 3
        let next = step == 0 ? 15 : ReaderPref.sizes[min(max(0, i + step), ReaderPref.sizes.count - 1)]
        guard next != ReaderPref.size else { return }
        ReaderPref.size = next
        let seen = textScroll.contentView.bounds
        let top = textView.layoutManager.flatMap { lm in textView.textContainer.map { lm.characterIndex(for: NSPoint(x: 0, y: seen.minY), in: $0, fractionOfDistanceBetweenInsertionPoints: nil) } } ?? 0
        let line = NSRange(location: top, length: 1)
        let below = textView.box(line).minY - seen.minY
        render()
        pane.needsLayout = true
        if top > 0, top < rendered.text.length { reveal(line, animated: false, below: below) }
        updateTime(scroll: false)
        markFound(scroll: false)
    }

    func findInTranscript(_ sender: Any?) {
        following = false
        window?.makeKeyAndOrderFront(nil)   // Settings can be in front
        window?.makeFirstResponder(textView)
        textView.performTextFinderAction(sender)
    }

    var hasPlayer: Bool { player != nil }
    var isPlaying: Bool { player?.isPlaying ?? false }
    var hasLecture: Bool { openDoc != nil }
    var hasContents: Bool { !anchors.isEmpty }
    var hasMarks: Bool { anchors.contains { $0.kind == .mark } }

    @objc private func slidesClicked(_ sender: NSButton) {
        guard let lecture = selectedLecture else { return }
        if attachedSlideNames(beside: lectureSlideAnchor(lecture)).isEmpty {
            addSlides(to: lecture)
            return
        }
        let menu = NSMenu()
        for (title, action) in [("Add slides…", #selector(addSlidesFromMenu)), ("Remove slides", #selector(removeSlidesFromMenu))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func addSlidesFromMenu() {
        if let lecture = selectedLecture { addSlides(to: lecture) }
    }

    @objc private func removeSlidesFromMenu() {
        guard let lecture = selectedLecture else { return }
        removeSlideDecks(beside: lectureSlideAnchor(lecture))
        finishSlideChange(lecture)
    }

    private func addSlides(to lecture: PipelineStatus.Lecture) {
        let urls = chooseSlideDecks()
        guard !urls.isEmpty else { return }
        if let error = attachSlideDecks(urls, beside: lectureSlideAnchor(lecture)) {
            let alert = NSAlert()
            alert.messageText = "Couldn't add slides"
            alert.informativeText = error
            alert.runModal()
            return
        }
        finishSlideChange(lecture)
    }

    private func finishSlideChange(_ lecture: PipelineStatus.Lecture) {
        header.slides.isEnabled = false
        setTip(header.slides, "Updating…")
        // Reading a deck can take a while. open() writes this line again when it is done.
        if selectedJSON == lecture.json { header.meta.stringValue += " · Updating slides…"; pane.needsLayout = true }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = refreshLectureSlides(lecture.json)
            DispatchQueue.main.async {
                self.header.slides.isEnabled = true
                if !result.ok {
                    let alert = NSAlert()
                    alert.messageText = "Slides saved"
                    alert.informativeText = result.error
                    alert.runModal()
                }
                guard self.selectedJSON == lecture.json else { return }   // another lecture is open now
                self.openedStamp = nil
                self.open(lecture, fresh: false)
            }
        }
    }

    @objc private func showFile(_ sender: NSButton) {
        guard let lecture = selectedLecture else { return }
        let files = lectureFiles(lecture)
        if files.count < 2 {
            NSWorkspace.shared.activateFileViewerSelecting([files.first?.url ?? lecture.transcript])
            return
        }
        let menu = NSMenu()
        for file in files {
            let item = NSMenuItem(title: file.title, action: #selector(revealLectureFile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = file.url
            item.toolTip = displayPath(file.url)
            if #available(macOS 14.4, *) { item.subtitle = displayPath(file.url) }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func revealLectureFile(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private var selectedLecture: PipelineStatus.Lecture? {
        selectedJSON.flatMap { json in lectures.first { $0.json == json } }
    }

    /// The Markdown file behind what the reader shows: the notes while they are open, else the transcript.
    private func shownFile(_ lecture: PipelineStatus.Lecture) -> URL? {
        let url = showingNotes ? lecture.notes : lecture.transcript
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// What Copy puts on the clipboard: the file's Markdown, or the text on screen when there is no file.
    private func copyText(_ lecture: PipelineStatus.Lecture) -> String {
        if let url = shownFile(lecture), let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty { return text }
        return textView.string
    }

    /// What Share hands over: the file, so the receiving app gets a .md; the text when there is no file.
    private func shareItems(_ lecture: PipelineStatus.Lecture) -> [Any] {
        if let url = shownFile(lecture) { return [url] }
        return textView.string.isEmpty ? [] : [textView.string]
    }

    @objc func copyShown() {
        guard let lecture = selectedLecture else { return }
        let text = copyText(lecture)
        guard !text.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        header.copy.image = quietSymbol("checkmark")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.header.copy.image = quietSymbol("doc.on.doc") }
    }

    @objc private func shareShown(_ sender: NSButton) {
        guard let lecture = selectedLecture else { return }
        let items = shareItems(lecture)
        guard !items.isEmpty else { return }
        NSSharingServicePicker(items: items).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    // MARK: tests

    /// Self-test: Copy into a private pasteboard (never the user's clipboard), what each row drags out,
    /// each row's badge, and what Share would hand over.
    func selftestActions() -> [String] {
        let board = NSPasteboard(name: NSPasteboard.Name("lectern-selftest-\(getpid())"))
        pasteboard = board
        defer { board.releaseGlobally(); pasteboard = .general }
        var lines: [String] = []
        copyShown()
        lines.append("copy: " + (board.string(forType: .string) ?? "(nothing)"))
        if let lecture = selectedLecture {
            lines.append("share: " + shareItems(lecture).map { ($0 as? URL)?.path ?? "text" }.joined(separator: ", "))
            lines.append("header badge: " + header.badge.title)
        }
        for (i, x) in shown.enumerated() {
            let dragged = (tableView(table, pasteboardWriterForRow: tableRow(i)) as? NSURL)?.path ?? "(nothing)"
            lines.append("row \(x.title): \(x.isFinal ? "Final" : "Draft"), drags \(dragged)")
        }
        // Open is b, then nothing, then one that is gone. Asked for is c, then one that is not listed yet.
        let (a, b, c, other) = (URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b"), URL(fileURLWithPath: "/c"), URL(fileURLWithPath: "/d"))
        let kept = [lectureToShow([a, b, c], open: b, wanted: nil), lectureToShow([a, b, c], open: nil, wanted: nil),
                    lectureToShow([a, b, c], open: other, wanted: nil), lectureToShow([a, b, c], open: b, wanted: c),
                    lectureToShow([a, b, c], open: b, wanted: other), lectureToShow([], open: b, wanted: c)]
        lines.append("kept: " + kept.map { $0.map { ["a", "b", "c"][$0] } ?? "none" }.joined(separator: " "))
        if shown.count > 1 {
            openLecture(shown[shown.count - 1].json)
            recolour()
            lines.append("open after the list was filled again: " + header.title.stringValue)
            openLecture(shown[0].json)
        }
        return lines
    }

    func uitestSearch(_ text: String) { setQuery(text) }

    /// Waits until the list is filled for the search there is now.
    func uitestFinishSearch() {
        while waiting != nil { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    func uitestOpenRow(_ index: Int) {
        guard shown.indices.contains(index) else { return }
        table.selectRowIndexes(IndexSet(integer: tableRow(index)), byExtendingSelection: false)
        table.scrollRowToVisible(tableRow(index))
        open(shown[index], fresh: shown[index].json != selectedJSON)
    }

    /// Drag the list's divider across its range, a point at a time. The list has to stay where it is put, also after
    /// another page was shown, and every title has to fit its row.
    func uitestSweepList(reopen: () -> Void) -> [String] {
        guard let window else { return ["Lectures is not in a window"] }
        var problems: [String] = []
        let list = split.arrangedSubviews[0]
        func settle() {
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            window.layoutIfNeeded()
        }
        func title(in view: NSView) -> WrapLabel? {
            (view as? WrapLabel) ?? view.subviews.lazy.compactMap { title(in: $0) }.first
        }
        func check(_ x: Int, _ when: String) {
            if abs(list.frame.width - CGFloat(x)) > 1 { problems.append("\(when): list is \(Int(list.frame.width)) wide, put at \(x)") }
            for row in rows.indices {
                guard let lecture = lecture(atRow: row),
                      let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false), let label = title(in: cell) else { continue }
                let tall = table.rect(ofRow: row).height - (snippet(lecture) == nil ? 0 : Self.snippetHeight) > 55
                if (label.frame.height > 24) != tall { problems.append("\(when), list \(x): “\(lecture.topic)” does not fit its row") }
            }
        }
        settle()
        // The list lets go of its first width a moment after it is first shown, sooner than anyone can drag it.
        let limit = Date().addingTimeInterval(2)
        while list.constraints.contains(where: { $0.priority == .init(255) }), Date() < limit { settle() }
        let widest = min(340, Int(split.bounds.width) - 240)
        for x in Array(220...widest) + Array((220...widest).reversed()) {
            split.setPosition(CGFloat(x), ofDividerAt: 0)
            settle()
            check(x, "dragged")
        }
        split.setPosition(CGFloat(widest - 20), ofDividerAt: 0)
        settle()
        reopen()
        settle()
        check(widest - 20, "after another page")
        return problems
    }

    /// A click on a word after the first second, so a player that never moved does not count as there.
    func uitestSeekWord() -> Double? {
        guard let player, let t = rendered.words.first(where: { $0.start >= 1 && $0.start < player.duration - 0.1 })?.start else { return nil }
        textView.onSeek?(t)
        return t
    }

    /// A right click on these words and the line of its menu, or without one the pencil beside them. What the menu says.
    func uitestCorrect(_ words: String, menu line: String? = nil) -> [String]? {
        let at = (textView.string as NSString).range(of: words)
        guard at.location != NSNotFound else { return nil }
        guard let line else { correct(at: at.location); return [] }
        let items = correctionItems(at: at.location)
        if let item = items.first(where: { $0.title == line }) { _ = item.target?.perform(item.action, with: item) }
        return items.map(\.title)
    }
    /// Types in the open paragraph: this text in the place of that one. False when that is not there.
    func uitestRetype(_ old: String, _ new: String) -> Bool {
        guard let editor, editor.text.contains(old) else { return false }
        editor.text = editor.text.replacingOccurrences(of: old, with: new)
        window?.contentView?.layoutSubtreeIfNeeded()
        return true
    }
    /// Where the open paragraph's field is, and that the next paragraph starts under it.
    func uitestEditorFits() -> Bool? {
        guard let editor, let i = openDoc?.turns.firstIndex(where: { $0.index == editor.turn.index }) else { return nil }
        guard let doc = openDoc, doc.turns.indices.contains(i + 1), let next = speech(of: doc.turns[i + 1]) else { return true }
        return textView.box(next).minY >= editor.frame.maxY
    }

    /// Click a speaker's name on the page, type another and press the button. Returns what the small window said when it
    /// was not saved. Without a name to type, the window stays open.
    func uitestNameSpeaker(_ row: Int, _ name: String?, reset: Bool) -> String {
        var at: Int?
        rendered.text.enumerateAttribute(.link, in: NSRange(location: 0, length: rendered.text.length)) { value, range, stop in
            if (value as? URL)?.absoluteString == "lectern://speaker/\(row)" { at = range.location; stop.pointee = true }
        }
        guard let at, let link = rendered.text.attribute(.link, at: at, effectiveRange: nil) else { return "no name to click at turn \(row)" }
        _ = textView(textView, clickedOnLink: link, at: at)
        guard let editor = nameEditor?.editor else { return "nothing opened" }
        guard name != nil || reset else { return "" }
        if let name {
            editor.field.stringValue = name
            editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        }
        let button = reset ? editor.reset : editor.save
        guard button.isEnabled, !button.isHidden else { return "“\(button.title)” can't be clicked" }
        button.performClick(nil)
        let limit = Date().addingTimeInterval(30)
        while nameEditor != nil, editor.problem.isHidden, Date() < limit { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        return nameEditor == nil ? "" : editor.problem.isHidden ? "no answer after 30 s" : editor.problem.stringValue
    }

    func uitestForgetNames() {
        forgetUnplaced("name")
        let limit = Date().addingTimeInterval(30)
        while openDoc?.unplacedNames.isEmpty == false, Date() < limit { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }

    func uitestPlayerTime() -> Double { player?.currentTime ?? -1 }
    func uitestPlaying() -> Bool { player?.isPlaying == true }

    /// The strings the self-test reads: the list, then the open transcript.
    func dumpLines() -> [String] {
        var lines = [classFilter.map { $0.isEmpty ? "Unsorted" : $0 } ?? "All Lectures"]
        for row in rows {
            switch row {
            case .header(let text): lines.append(text)
            case .lecture(let i):
                let x = shown[i]
                lines += [x.when, x.title, x.isFinal ? "Final" : "Draft", beyondBadge(x.detail), x.length]
                if let words = snippet(x) { lines.append(words.string) }
                if x.notes != nil { lines.append("Notes") }
            }
        }
        if !empty.isHidden { lines += empty.words }
        if !readerEmpty.isHidden { lines += readerEmpty.words }
        guard openDoc != nil else { return lines.filter { !$0.isEmpty } }
        lines += [header.title.stringValue, header.badge.title, header.meta.stringValue]
        if !header.tabs.isHidden { lines += ["Transcript", "Notes"] }
        for b in [header.play, header.slides, header.copy, header.share, header.file, header.contents] where !b.isHidden { lines.append(b.toolTip ?? "") }
        if let lecture = selectedLecture {
            for file in lectureFiles(lecture) { lines += [file.title, displayPath(file.url)] }
        }
        lines += pane.contents.titles
        lines.append(textView.string)
        return lines.filter { !$0.isEmpty }
    }
}

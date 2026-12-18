// Shown after a schedule file or paste is imported: that it worked, the classes that were
// kept, and those meetings as one week. A class that repeats in the next 14 days is one cell.
// Anything the parser dropped (a lab, a practical, a tutorial the class didn't ask for) is
// already gone from the slots.
import Cocoa

private struct DetectedCourse {
    var className: String
    var course: String
    var lectures = 0
    var tutorials = 0
}

/// One row per course the upload kept, lectures and tutorials counted. Class name, then code.
private func detectedCourses(_ slots: [ClassSlot]) -> [DetectedCourse] {
    var byKey: [String: DetectedCourse] = [:]
    for s in slots {
        let key = "\(s.className)\u{0}\(s.course)"
        var row = byKey[key] ?? DetectedCourse(className: s.className, course: s.course)
        if s.kind == "tutorial" { row.tutorials += 1 } else { row.lectures += 1 }
        byKey[key] = row
    }
    return byKey.values.sorted { a, b in
        let name = a.className.localizedStandardCompare(b.className)
        if name != .orderedSame { return name == .orderedAscending }
        return a.course.localizedStandardCompare(b.course) == .orderedAscending
    }
}

private func kindSummary(_ c: DetectedCourse) -> String {
    func part(_ n: Int, _ word: String) -> String? {
        guard n > 0 else { return nil }
        return "\(n) \(word)\(n == 1 ? "" : "s")"
    }
    return [part(c.lectures, "lecture"), part(c.tutorials, "tutorial")].compactMap { $0 }.joined(separator: ", ")
}

/// One weekly meeting. The same class on the same weekday and time over the next 14 days is one cell.
private struct WeekMeeting: Equatable {
    var className: String
    var course: String
    var kind: String
    var room: String
}

/// The same class keeps the same color in the list and on the week. Order follows the class list.
private let classPalette: [NSColor] = [
    .systemBlue, .systemOrange, .systemPurple, .systemTeal,
    .systemPink, .systemIndigo, .systemGreen, .systemBrown,
]

private func classColors(_ slots: [ClassSlot]) -> [String: NSColor] {
    var names: [String] = []
    for course in detectedCourses(slots) where !names.contains(course.className) {
        names.append(course.className)
    }
    var map: [String: NSColor] = [:]
    for (i, name) in names.enumerated() { map[name] = classPalette[i % classPalette.count] }
    return map
}

/// Monday through Sunday. A timetable reads that way; Sunday stays at the end.
private let weekOrder = [2, 3, 4, 5, 6, 7, 1]

private func weekdayShort(_ day: Int) -> String {
    ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][day]
}

/// The days from the first weekday that has a class through the last, and the times down the side.
/// Days in between stay, empty, so a Monday and a Thursday still read as one week.
private func weekLayout(_ slots: [ClassSlot]) -> (days: [Int], times: [String], at: [Int: [String: [WeekMeeting]]]) {
    let cal = Calendar.current
    var at: [Int: [String: [WeekMeeting]]] = [:]
    var timeSeen: [String] = []
    for s in slots.sorted(by: { $0.start < $1.start }) {
        let day = cal.component(.weekday, from: s.start)
        let time = stamp(s.start, "HH:mm")
        let meeting = WeekMeeting(className: s.className, course: s.course, kind: s.kind, room: s.room)
        var row = at[day] ?? [:]
        var list = row[time] ?? []
        if !list.contains(meeting) { list.append(meeting) }
        row[time] = list
        at[day] = row
        if !timeSeen.contains(time) { timeSeen.append(time) }
    }
    let occupied = weekOrder.filter { at[$0] != nil }
    guard let first = occupied.first, let last = occupied.last,
          let i = weekOrder.firstIndex(of: first), let j = weekOrder.firstIndex(of: last) else {
        return ([], [], [:])
    }
    return (Array(weekOrder[i...j]), timeSeen.sorted(), at)
}

/// A rounded block behind the class list. Drawn in `draw` so the self-test picture,
/// which asks the view to paint into a bitmap, actually includes the fill.
private final class ScheduleCard: NSView {
    let rows = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 4
        rows.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { rows.fittingSize }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.alternatingContentBackgroundColors.last?.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
}

/// A class's color, drawn (not a layer) so the self-test picture keeps it.
private final class ClassSwatch: NSView {
    let color: NSColor
    init(_ color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 12),
            heightAnchor.constraint(equalToConstant: 12),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: NSSize { NSSize(width: 12, height: 12) }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
    }
}

/// One cell of the week grid. A class cell is tinted in that class's color, with a bar down the
/// leading edge. Header cells stay plain. Every cell draws its right and bottom edge.
private final class TimetableCell: NSView {
    let inner = NSStackView()
    let header: Bool
    let accent: NSColor?

    init(header: Bool, align: NSLayoutConstraint.Attribute, accent: NSColor? = nil) {
        self.header = header
        self.accent = accent
        super.init(frame: .zero)
        inner.orientation = .vertical
        inner.alignment = align
        inner.spacing = 1
        inner.edgeInsets = NSEdgeInsets(top: 6, left: accent == nil ? 5 : 10, bottom: 6, right: 5)
        inner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: topAnchor),
            inner.leadingAnchor.constraint(equalTo: leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: trailingAnchor),
            inner.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
        ])
        setContentHuggingPriority(.defaultLow, for: .vertical)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func add(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, mono: Bool) {
        let label = NSTextField(labelWithString: text)
        label.font = mono ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.alignment = inner.alignment == .centerX ? .center : inner.alignment == .trailing ? .right : .left
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        inner.addArrangedSubview(label)
    }

    override var intrinsicContentSize: NSSize {
        let fit = inner.fittingSize
        return NSSize(width: NSView.noIntrinsicMetric, height: max(fit.height, 28))
    }

    override func draw(_ dirtyRect: NSRect) {
        if let accent {
            accent.withAlphaComponent(0.22).setFill()
            bounds.fill()
            accent.setFill()
            NSRect(x: bounds.minX, y: bounds.minY, width: 4, height: bounds.height).fill()
        } else if header {
            NSColor.alternatingContentBackgroundColors.last?.setFill()
            bounds.fill()
        }
        NSColor.separatorColor.setStroke()
        let p = NSBezierPath()
        p.lineWidth = 1
        p.move(to: NSPoint(x: bounds.maxX - 0.5, y: bounds.minY))
        p.line(to: NSPoint(x: bounds.maxX - 0.5, y: bounds.maxY))
        p.move(to: NSPoint(x: bounds.minX, y: bounds.minY + 0.5))
        p.line(to: NSPoint(x: bounds.maxX, y: bounds.minY + 0.5))
        p.stroke()
    }
}

/// The week grid plus its top and left edges. The cells draw the other two.
private final class TimetableFrame: NSView {
    init(grid: NSGridView) {
        super.init(frame: .zero)
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        guard let grid = subviews.first else { return NSSize(width: NSView.noIntrinsicMetric, height: 28) }
        return grid.fittingSize
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setStroke()
        let p = NSBezierPath()
        p.lineWidth = 1
        p.move(to: NSPoint(x: 0.5, y: bounds.minY))
        p.line(to: NSPoint(x: 0.5, y: bounds.maxY))
        p.move(to: NSPoint(x: bounds.minX, y: bounds.maxY - 0.5))
        p.line(to: NSPoint(x: bounds.maxX, y: bounds.maxY - 0.5))
        p.stroke()
    }
}

/// Document view whose origin is the top, so the timetable starts at the top of the scroll view.
/// It paints the window background: an off-screen picture has none of its own, and a scroll view
/// otherwise leaves a black field behind the labels.
private final class FlippedDocument: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

final class ScheduleReviewWindow: NSObject {
    let window: NSWindow
    private let scroll = NSScrollView()
    private let document = FlippedDocument()
    private let stack = NSStackView()
    private let width: CGFloat = 600
    /// Past this, the timetable scrolls instead of running off the screen.
    private let maxHeight: CGFloat = 640

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 420),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Schedule imported"
        window.isReleasedWhenClosed = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
        ])
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = true
        scroll.backgroundColor = .windowBackgroundColor
        scroll.borderType = .noBorder
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let holder = NSView()
        holder.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: holder.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        window.contentView = holder
    }

    func present(slots: [ClassSlot], source: String, through: String? = nil) {
        fill(slots: slots, source: source, through: through)
        let h = layoutDocument(capped: true)
        window.setContentSize(NSSize(width: width, height: h))
        layoutDocument(capped: true)
        scroll.contentView.scroll(to: .zero)
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func fill(slots: [ClassSlot], source: String, through: String? = nil) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stack.addArrangedSubview(fullWidth(header(source)))
        let noun = slots.count == 1 ? "class" : "classes"
        let when = through.map { " through \($0)" } ?? " in the next 14 days"
        let next = NSTextField(wrappingLabelWithString:
            "\(slots.count) \(noun)\(when). A banner will ask you to record when each one starts.")
        next.font = .systemFont(ofSize: 13)
        next.preferredMaxLayoutWidth = width - 40
        stack.addArrangedSubview(fullWidth(next))

        addSection("DETECTED CLASSES")
        let colors = classColors(slots)
        let classes = ScheduleCard()
        for course in detectedCourses(slots) {
            classes.rows.addArrangedSubview(span(classLine(course, color: colors[course.className] ?? .labelColor)))
        }
        stack.addArrangedSubview(fullWidth(classes))

        addSection("SCHEDULE")
        if let table = weekTimetable(slots, colors: colors) { stack.addArrangedSubview(fullWidth(table)) }
    }

    /// The inset width of the timetable, so a row stretches across the window instead of hugging its text.
    private func fullWidth(_ view: NSView) -> NSView {
        view.widthAnchor.constraint(equalToConstant: width - 40).isActive = true
        return view
    }

    /// A row inside a card. The card already insets by 12, and a stack's width alignment is too weak
    /// to stretch a label (the label keeps its own width and can end up on the trailing edge).
    private func span(_ view: NSView) -> NSView {
        view.widthAnchor.constraint(equalToConstant: width - 40 - 24).isActive = true
        return view
    }

    /// Self-test: the words in the window, and the whole timetable as an image (the on-screen
    /// window scrolls, so this sizes to the content instead of the clipped viewport).
    func dump(toText text: URL, image: URL) {
        // Light appearance first: the picture is taken off screen, where a dark window background
        // would hide the title. Then size to the whole timetable, not the scrolled viewport.
        window.appearance = NSAppearance(named: .aqua)
        document.appearance = window.appearance
        scroll.backgroundColor = .windowBackgroundColor
        let full = layoutDocument(capped: false)
        window.setContentSize(NSSize(width: width, height: full))
        layoutDocument(capped: false)
        var lines: [String] = []
        func walk(_ v: NSView) {
            if let t = v as? NSTextField { lines.append(t.stringValue); return }
            if let b = v as? NSButton { if !b.title.isEmpty { lines.append(b.title) }; return }
            v.subviews.forEach(walk)
        }
        walk(document)
        try? lines.joined(separator: "\n").write(to: text, atomically: true, encoding: .utf8)
        document.layoutSubtreeIfNeeded()
        if let rep = document.bitmapImageRepForCachingDisplay(in: document.bounds) {
            document.cacheDisplay(in: document.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: image)
        }
    }

    private func header(_ source: String) -> NSView {
        let mark = NSImageView()
        let config = NSImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemGreen]))
        mark.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Imported")?
            .withSymbolConfiguration(config)
        mark.imageScaling = .scaleProportionallyDown
        mark.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: 26),
            mark.heightAnchor.constraint(equalToConstant: 26),
        ])
        let title = NSTextField(labelWithString: "Schedule imported")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let file = NSTextField(labelWithString: source)
        file.font = .systemFont(ofSize: 12)
        file.textColor = .secondaryLabelColor
        file.lineBreakMode = .byTruncatingMiddle
        let words = NSStackView(views: [title, file])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 1
        let row = NSStackView(views: [mark, words])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func classLine(_ c: DetectedCourse, color: NSColor) -> NSView {
        let name = NSTextField(labelWithString: c.className)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.textColor = color
        name.setContentHuggingPriority(.required, for: .horizontal)
        let code = NSTextField(labelWithString: c.course)
        code.font = .systemFont(ofSize: 13)
        code.textColor = .secondaryLabelColor
        code.setContentHuggingPriority(.required, for: .horizontal)
        let kinds = NSTextField(labelWithString: kindSummary(c))
        kinds.font = .systemFont(ofSize: 13)
        kinds.textColor = .secondaryLabelColor
        kinds.alignment = .right
        return spread([ClassSwatch(color), name, code], trailing: kinds)
    }

    /// Columns are the weekdays from the first class to the last. Rows are start times.
    /// A class that repeats inside the 14 days is drawn once, in that class's color.
    private func weekTimetable(_ slots: [ClassSlot], colors: [String: NSColor]) -> NSView? {
        let layout = weekLayout(slots)
        guard !layout.days.isEmpty, !layout.times.isEmpty else { return nil }
        let timeWidth: CGFloat = 52
        let dayWidth = (width - 40 - timeWidth) / CGFloat(layout.days.count)
        var rows: [[NSView]] = []
        var header: [NSView] = [timetableHeader("")]
        header.append(contentsOf: layout.days.map { timetableHeader(weekdayShort($0)) })
        rows.append(header)
        for time in layout.times {
            var row: [NSView] = [timetableTime(time)]
            for day in layout.days {
                row.append(timetableMeetings(layout.at[day]?[time] ?? [], colors: colors))
            }
            rows.append(row)
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 0
        grid.columnSpacing = 0
        grid.xPlacement = .fill
        grid.yPlacement = .fill
        grid.rowAlignment = .none
        grid.column(at: 0).width = timeWidth
        for i in layout.days.indices { grid.column(at: i + 1).width = dayWidth }
        let frame = TimetableFrame(grid: grid)
        return frame
    }

    private func timetableHeader(_ title: String) -> NSView {
        let cell = TimetableCell(header: true, align: .centerX)
        if !title.isEmpty { cell.add(title, size: 12, weight: .semibold, color: .labelColor, mono: false) }
        return cell
    }

    private func timetableTime(_ time: String) -> NSView {
        let cell = TimetableCell(header: false, align: .trailing)
        cell.add(time, size: 12, weight: .medium, color: .labelColor, mono: true)
        return cell
    }

    private func timetableMeetings(_ meetings: [WeekMeeting], colors: [String: NSColor]) -> NSView {
        let color = meetings.first.flatMap { colors[$0.className] }
        let cell = TimetableCell(header: false, align: .leading, accent: color)
        for (i, m) in meetings.enumerated() {
            if i > 0 { cell.inner.setCustomSpacing(8, after: cell.inner.arrangedSubviews.last!) }
            let hue = colors[m.className] ?? .labelColor
            cell.add(m.course, size: 11, weight: .semibold, color: hue, mono: false)
            cell.add(m.kind, size: 11, weight: .regular, color: .secondaryLabelColor, mono: false)
            if !m.room.isEmpty { cell.add(m.room, size: 11, weight: .regular, color: .secondaryLabelColor, mono: false) }
        }
        return cell
    }

    /// Leading labels, then a gap, then the trailing one.
    private func spread(_ leading: [NSView], trailing: NSView) -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: leading + [spacer, trailing])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func heading(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = .secondaryLabelColor
        return l
    }

    private func addSection(_ title: String) {
        if let prev = stack.arrangedSubviews.last { stack.setCustomSpacing(16, after: prev) }
        let h = heading(title)
        stack.addArrangedSubview(h)
        stack.setCustomSpacing(6, after: h)
    }

    /// Height of the timetable. Capped, the window scrolls; uncapped, the self-test picture
    /// includes every day.
    @discardableResult
    private func layoutDocument(capped: Bool) -> CGFloat {
        window.layoutIfNeeded()
        stack.layoutSubtreeIfNeeded()
        let full = max(ceil(stack.fittingSize.height), 1)
        document.frame = NSRect(x: 0, y: 0, width: width, height: full)
        stack.layoutSubtreeIfNeeded()
        let fitted = max(ceil(stack.fittingSize.height), full)
        document.frame = NSRect(x: 0, y: 0, width: width, height: fitted)
        scroll.reflectScrolledClipView(scroll.contentView)
        return capped ? min(fitted, maxHeight) : fitted
    }
}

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

/// The same class keeps the same color in the list, on the week and in the rest of Lectern.
private func classColors(_ slots: [ClassSlot]) -> [String: NSColor] {
    var map: [String: NSColor] = [:]
    for course in detectedCourses(slots) { map[course.className] = ClassColours.color(course.className) }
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
    let cal = localCalendar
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
    var onClick: (() -> Void)?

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

    override func mouseDown(with event: NSEvent) {
        if let onClick { onClick() } else { super.mouseDown(with: event) }
    }

    override func resetCursorRects() {
        if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) }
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
        window.title = "Lecture schedule"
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

    /// Keeps a correction. Returns the classes with it, or says why it can't be kept.
    var onCorrect: (ScheduleCorrection) throws -> [ClassSlot] = { _ in throw ScheduleReadError(message: "There is no timetable to correct.") }
    /// Start and end of classes. Either is nil when that end of the term is unset.
    var onTerm: (Date?, Date?) -> Void = { _, _ in }
    private var firstDay: Date?
    private var lastDay: Date?
    /// Course code and class name, for the correction menu.
    var courses: [(code: String, name: String)] = []
    private var slots: [ClassSlot] = []

    func present(slots: [ClassSlot], source: String, through: String? = nil, since: Date? = nil, until: Date? = nil) {
        firstDay = since
        lastDay = until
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
        _ = source
        _ = through
        let slots = slots.filter { !$0.isEvent }
        self.slots = slots
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        addSection("Classes")
        let colors = classColors(slots)
        let classes = ScheduleCard()
        for course in detectedCourses(slots) {
            classes.rows.addArrangedSubview(span(classLine(course, color: colors[course.className] ?? .labelColor)))
        }
        stack.addArrangedSubview(fullWidth(classes))

        addSection("Lecture schedule")
        if let table = weekTimetable(slots, colors: colors) { stack.addArrangedSubview(fullWidth(table)) }
        let add = NSButton(title: "Add a lecture…", target: self, action: #selector(addLecture))
        add.toolTip = "For a class that is missing, on any day and at any time."
        stack.addArrangedSubview(add)
        stack.setCustomSpacing(14, after: add)
        stack.addArrangedSubview(fullWidth(termRows()))
    }

    /// Refill after a correction or new term dates, without moving the window.
    func show(slots: [ClassSlot], since: Date?, until: Date?) {
        firstDay = since
        lastDay = until
        fill(slots: slots, source: "", through: nil)
        _ = layoutDocument(capped: true)
    }

    private func termRows() -> NSView {
        let today = localCalendar.startOfDay(for: Date())
        let start = dayRow(title: "Start of classes", day: firstDay, checkID: "startDayCheck", pickerID: "startDayPicker",
                           fallback: today, minimum: nil)
        let endFallback = localCalendar.date(byAdding: .month, value: 3, to: today) ?? today
        let endMin = firstDay ?? today
        let end = dayRow(title: "End of classes", day: lastDay, checkID: "endDayCheck", pickerID: "endDayPicker",
                         fallback: endFallback, minimum: endMin)
        let rows = NSStackView(views: [start, end])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 6
        return rows
    }

    private func dayRow(title: String, day: Date?, checkID: String, pickerID: String, fallback: Date, minimum: Date?) -> NSView {
        let check = NSButton(checkboxWithTitle: title, target: self, action: #selector(termChanged(_:)))
        check.state = day == nil ? .off : .on
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .yearMonthDay
        picker.target = self
        picker.action = #selector(termChanged(_:))
        picker.dateValue = day ?? fallback
        if let minimum {
            picker.minDate = minimum
            if let day, day < minimum { picker.minDate = day }
        }
        picker.isEnabled = day != nil
        picker.isHidden = day == nil
        check.identifier = .init(checkID)
        picker.identifier = .init(pickerID)
        let unset = label("Not set", color: .secondaryLabelColor)
        unset.isHidden = day != nil
        let row = NSStackView(views: [check, picker, unset])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    @objc private func termChanged(_ sender: NSControl) {
        guard let row = sender.superview as? NSStackView,
              let check = row.views.compactMap({ $0 as? NSButton }).first,
              let picker = row.views.compactMap({ $0 as? NSDatePicker }).first else { return }
        picker.isEnabled = check.state == .on
        picker.isHidden = check.state != .on
        row.views.compactMap { $0 as? NSTextField }.first?.isHidden = check.state == .on
        let box = row.superview
        firstDay = chosenDay(in: box, checkID: "startDayCheck", pickerID: "startDayPicker")
        lastDay = chosenDay(in: box, checkID: "endDayCheck", pickerID: "endDayPicker")
        onTerm(firstDay, lastDay)
    }

    private func chosenDay(in box: NSView?, checkID: String, pickerID: String) -> Date? {
        guard let box else { return nil }
        let check = box.subviews.compactMap { $0 as? NSStackView }.flatMap(\.views).compactMap { $0 as? NSButton }
            .first { $0.identifier?.rawValue == checkID }
        let picker = box.subviews.compactMap { $0 as? NSStackView }.flatMap(\.views).compactMap { $0 as? NSDatePicker }
            .first { $0.identifier?.rawValue == pickerID }
        guard check?.state == .on, let picker else { return nil }
        return localCalendar.startOfDay(for: picker.dateValue)
    }

    /// Correct one class: a course code and a start time, or nil to take it out. Of two classes in a cell it is the first, which the dialog
    /// names. With an empty `time` this adds one at `newTime`, every week. When it can't be read or kept, nothing is saved and this says why.
    @discardableResult
    func correct(day: Int, time: String, course: String?, kind: String, newTime: String? = nil) -> String? {
        // Sorted by start, as the week is, so that both have the same class first.
        let week = slots.sorted { $0.start < $1.start }, was = week.first { weeklyKey($0).hasPrefix("\(day) \(time) ") }
        let typed = course?.trimmingCharacters(in: .whitespaces) ?? "", nicknames = vocabNicknames()
        var correction = ScheduleCorrection(wrong: was.map(weeklyKey), names: was.map { classNames(of: $0, nicknames) }, zone: TimeZone.current.identifier)
        if !typed.isEmpty {
            var clock = time
            if let newTime, newTime != time {
                guard let read = startTime(in: newTime) else { return "Lectern can't read the time “\(newTime)”. Write it like 14:00 or 2 pm." }
                clock = String(format: "%02d:%02d", read.h, read.m)
            }
            let code = inOnePiece(typed.uppercased())
            func line(_ kind: String) -> String { "\(weekdayName(day)) \(written(clock)) \(code) \(kind)" }
            /// The class a line gives, when all it gives is that class, at that time on that day.
            func reads(_ kind: String) -> ClassSlot? {
                let read = parseUploadedSchedule(line(kind), from: Date(), nicknames: nicknames, classes: vocabClasses())
                return Set(read.map(weeklyKey)).count == 1 ? read.first { $0.kind == kind && weeklyKey($0).hasPrefix("\(day) \(clock) ") } : nil
            }
            guard let new = reads(kind).map({ known($0, in: (was.map { [$0] } ?? []) + slots) }) else {
                return kind == "tutorial" && reads("lecture") != nil
                    ? "Lectern leaves out the tutorials of this class. To keep them, add the line “@remind: lectures, tutorials” to its word list."
                    : "Lectern can't read “\(typed)” as a course. Write its code, like MATH101, or the name of a class that has a word list."
            }
            if was == nil ? week.map(weeklyKey).contains(weeklyKey(new)) : weeklyKey(new) == correction.wrong { return nil }
            correction.right = line(kind)
            if new.className != was?.className || new.course != was?.course { correction.newNames = classNames(of: new, nicknames) }
        }
        if correction.wrong == nil, correction.right == nil { return nil }
        do {
            show(slots: try onCorrect(correction), since: firstDay, until: lastDay)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The inset width of the timetable, so a row stretches across the window instead of hugging its text.
    private func fullWidth(_ view: NSView) -> NSView {
        view.widthAnchor.constraint(equalToConstant: width - 40).isActive = true
        return view
    }

    /// A row inside a card. The card already insets by 12, and a stack's width alignment is too weak
    /// to stretch a label (the label keeps its own width and can end up on the trailing edge).
    private func span(_ view: NSView) -> NSView {
        view.widthAnchor.constraint(equalToConstant: width - 40 - 28).isActive = true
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
                let meetings = layout.at[day]?[time] ?? []
                let cell = timetableMeetings(meetings, colors: colors)
                cell.onClick = { [weak self] in self?.editCell(day: day, time: time, meeting: meetings.first) }
                cell.toolTip = meetings.isEmpty ? "Add a lecture" : "Correct this lecture"
                row.append(cell)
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
        let cell = TimetableCell(header: false, align: .centerX)
        cell.add(time, size: 12, weight: .medium, color: .labelColor, mono: true)
        return cell
    }

    private func timetableMeetings(_ meetings: [WeekMeeting], colors: [String: NSColor]) -> TimetableCell {
        let color = meetings.first.flatMap { colors[$0.className] }
        let cell = TimetableCell(header: false, align: .leading, accent: color)
        for (i, m) in meetings.enumerated() {
            if i > 0 { cell.inner.setCustomSpacing(8, after: cell.inner.arrangedSubviews.last!) }
            let hue = colors[m.className] ?? .labelColor
            cell.add(m.course, size: 11, weight: .semibold, color: hue, mono: false)
            cell.add(m.kind, size: 11, weight: .regular, color: .secondaryLabelColor, mono: false)
        }
        return cell
    }

    /// Without am, a line's 1:00 to 6:59 are read as the afternoon.
    private func written(_ time: String) -> String { time >= "01:00" && time < "07:00" ? "\(time) am" : time }

    /// "MATH 1300", "MATH-1300" and "MATH-1300-01" are the course MATH1300. A class's name stays as it is.
    private func inOnePiece(_ code: String) -> String {
        let joined = code.replacingOccurrences(of: #"^([A-Z]+)[ -]?(\d[A-Z\d]*)(?:[ -]\d{1,3})?$"#, with: "$1$2", options: .regularExpression)
        if isCourseCode(joined) || isLongCourseCode(joined) { return joined }
        // "MATH 1A" is MATH1A, but a name in a word list stays as it is there: "CALC 1" is the class with the name "Calc 1".
        let isName = vocabNicknames().contains { $0.word.caseInsensitiveCompare(code) == .orderedSame }
        return isOneDigitCourseCode(joined) && !isName ? joined : code
    }

    /// What a line calls a class, so that it is read as that class again: its code, or a name from the word list of one without a code.
    private func lineName(_ course: String) -> String {
        let words = vocabNicknames().filter { $0.className == course && $0.code.isEmpty }.map(\.word)
        return words.isEmpty || words.contains { $0.caseInsensitiveCompare(course) == .orderedSame } ? course : words[0]
    }

    private func courseChoices() -> [(code: String, name: String)] {
        if !courses.isEmpty { return courses }
        var seen: Set<String> = []
        var out: [(code: String, name: String)] = []
        for n in vocabNicknames() {
            // A class with only "18.06" in its list goes by that on a timetable that has it.
            let read = slots.first { $0.className == n.className && (isOneDigitCourseCode($0.course) || isNumberCourseCode($0.course)) }?.course
            let code = n.code.isEmpty ? read ?? lineName(n.className) : inOnePiece(n.code)
            if seen.insert(code).inserted { out.append((code, n.className)) }
        }
        for s in slots where seen.insert(s.course).inserted { out.append((s.course, s.className)) }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// What the dialog asks for. A course that isn't in the list is typed.
    final class LectureForm {
        let day = NSPopUpButton(), time = NSTextField(), course = NSComboBox(), kind = NSPopUpButton()
        let box = NSStackView()
        private let choices: [(code: String, name: String, title: String)]

        /// `days`: to choose from, when the class goes into no cell of the week.
        fileprivate init(days: [String], time clock: String, meeting: WeekMeeting?, choices all: [(code: String, name: String)]) {
            choices = all.map { ($0.code, $0.name, $0.code == $0.name ? $0.name : "\($0.code)  \($0.name)") }
            day.addItems(withTitles: days)
            time.stringValue = clock
            time.placeholderString = "14:00"
            course.addItems(withObjectValues: choices.map(\.title))
            course.completes = true
            course.placeholderString = "MATH101"
            if let meeting { course.stringValue = choices.first { $0.code == meeting.course }?.title ?? meeting.course }
            kind.addItems(withTitles: ["lecture", "tutorial"])
            if meeting?.kind == "tutorial" { kind.selectItem(withTitle: "tutorial") }
            box.orientation = .vertical
            box.alignment = .leading
            box.spacing = 6
            for (title, field) in [("Day", day), ("Time", time), ("Course", course), ("Kind", kind)] as [(String, NSView)] where !(days.isEmpty && field === day) {
                let label = NSTextField(labelWithString: title)
                label.textColor = .secondaryLabelColor
                label.alignment = .right
                field.setAccessibilityLabel(title)
                let line = NSStackView(views: [label, field])
                line.spacing = 8
                NSLayoutConstraint.activate([label.widthAnchor.constraint(equalToConstant: 48), field.widthAnchor.constraint(equalToConstant: 214)])
                box.addArrangedSubview(line)
            }
            box.frame = NSRect(origin: .zero, size: box.fittingSize)
        }

        /// The code of the class that was chosen or named, or what was typed.
        var code: String {
            let typed = course.stringValue.trimmingCharacters(in: .whitespaces)
            return choices.first { $0.title == typed || $0.name.caseInsensitiveCompare(typed) == .orderedSame }?.code ?? typed
        }
    }

    @objc private func addLecture() { editCell(day: nil, time: "", meeting: nil) }

    private func lectureForm(day: Int?, time: String, meeting: WeekMeeting?) -> LectureForm {
        LectureForm(days: day == nil ? weekOrder.map(weekdayName) : [], time: time, meeting: meeting, choices: courseChoices())
    }

    /// Click a cell to put the right lecture there, or to clear one the photo got wrong. Without a day it is one the week has no cell for.
    private func editCell(day: Int?, time: String, meeting: WeekMeeting?) {
        let alert = NSAlert()
        alert.messageText = meeting == nil ? "Add a lecture" : "Correct this lecture"
        alert.informativeText = day.map { "\(weekdayName($0)) \(time)" } ?? "It repeats every week."
        alert.addButton(withTitle: "Save")
        if meeting != nil { alert.addButton(withTitle: "Remove") }
        alert.addButton(withTitle: "Cancel")
        let form = lectureForm(day: day, time: time, meeting: meeting)
        alert.accessoryView = form.box
        alert.layout()
        alert.window.initialFirstResponder = day == nil ? form.time : form.course
        NSApp.activate(ignoringOtherApps: true)
        let answer = alert.runModal()
        if answer == .alertFirstButtonReturn {
            guard let problem = save(form, day: day, time: time) else { return }
            let sorry = NSAlert()
            sorry.messageText = "The timetable did not change"
            sorry.informativeText = problem
            sorry.runModal()
        } else if let day, meeting != nil, answer == .alertSecondButtonReturn {
            correct(day: day, time: time, course: nil, kind: "lecture")
        }
    }

    /// What kept it from being saved, or nil.
    private func save(_ form: LectureForm, day: Int?, time: String) -> String? {
        if form.code.isEmpty { return "Write the code of the course, like MATH101." }
        if form.time.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { return "Write the start time, like 14:00 or 2 pm." }
        return correct(day: day ?? weekOrder[max(0, form.day.indexOfSelectedItem)], time: time, course: form.code,
                       kind: form.kind.titleOfSelectedItem ?? "lecture", newTime: form.time.stringValue)
    }

    /// Self-test: a lecture added with the button, on a day and at a time that have no cell. What was wrong with it, or nil.
    func addForTest(_ dayName: String, _ time: String, _ course: String, kind: String = "lecture") -> String? {
        let form = lectureForm(day: nil, time: "", meeting: nil)
        form.day.selectItem(withTitle: dayName)
        form.time.stringValue = time
        form.course.stringValue = course
        form.kind.selectItem(withTitle: kind)
        return save(form, day: nil, time: "")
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

    private func heading(_ text: String) -> NSTextField { sectionTitle(text) }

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

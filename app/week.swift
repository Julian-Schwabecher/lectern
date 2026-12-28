// The week on Schedule: every class as a block in its own colour, at its time.
// A recorded class opens its transcript. A missed one is an outline and takes a recording. The red line is now.
import Cocoa

func startOfWeek(_ date: Date) -> Date {
    Calendar.current.dateInterval(of: .weekOfYear, for: date)?.start ?? Calendar.current.startOfDay(for: date)
}

/// One class in the week.
final class SlotBlock: NSView {
    let slot: ClassSlot
    private let state: SlotState
    var onClick: (SlotBlock) -> Void = { _ in }
    private var hovering = false { didSet { needsDisplay = true } }

    init(_ slot: ClassSlot, _ state: SlotState) {
        self.slot = slot
        self.state = state
        super.init(frame: .zero)
        toolTip = [slotName(slot), hours, slot.room, words].filter { !$0.isEmpty }.joined(separator: "\n")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    private var cls: String { slot.className.isEmpty ? slot.course : slot.className }
    private var hours: String { stamp(slot.start, "HH:mm") + (slot.end.map { "–" + stamp($0, "HH:mm") } ?? "") }
    /// What there is of this class, in words.
    var words: String {
        switch state {
        case .upcoming: return ""
        case .onNow: return "On now"
        case .recording: return "Recording"
        case .recorded(let lecture): return lecture == nil ? "Recorded, not transcribed yet" : "Recorded"
        case .failed: return "Recorded, but not transcribed: it failed"
        case .missed: return "No recording"
        case .past: return "Over"
        case .unknown: return ""
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = ClassColours.color(cls)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 6, yRadius: 6)
        var fill: CGFloat = 0.16, outlined = false, faded = false
        var symbol = ""
        switch state {
        case .upcoming: break
        case .onNow, .recording: fill = 0.30
        case .recorded(let lecture): symbol = lecture == nil ? "" : "text.alignleft"
        case .failed: symbol = "exclamationmark.triangle.fill"
        case .missed: fill = 0; outlined = true
        case .past, .unknown: fill = 0.07; faded = true
        }
        if hovering { fill += 0.10 }
        // The hour lines stop at a class instead of running through its name.
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        color.withAlphaComponent(fill).setFill()
        shape.fill()
        if outlined {
            shape.lineWidth = 1
            shape.setLineDash([3, 2.5], count: 2, phase: 0)
            color.withAlphaComponent(0.8).setStroke()
            shape.stroke()
        } else {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            color.withAlphaComponent(faded ? 0.4 : 1).setFill()
            NSRect(x: 0, y: 0, width: 3.5, height: bounds.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        let left: CGFloat = 8
        let mark: CGFloat = symbol.isEmpty ? 0 : 14
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        let name = NSAttributedString(string: slotName(slot), attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: faded ? NSColor.secondaryLabelColor : .labelColor, .paragraphStyle: p])
        name.draw(with: NSRect(x: left, y: 4, width: bounds.width - left - 4 - mark, height: 14), options: [.usesLineFragmentOrigin])
        if mark > 0, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold).applying(.init(paletteColors: [color]))) {
            image.draw(in: NSRect(x: bounds.width - image.size.width - 5, y: 6, width: image.size.width, height: image.size.height), from: .zero,
                       operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        var under = [hours, slot.room]
        if case .missed = state { under = ["No recording", hours] }
        var y: CGFloat = 18
        for line in under where !line.isEmpty && y + 13 <= bounds.height - 2 {
            NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p])
                .draw(with: NSRect(x: left, y: y, width: bounds.width - left - 4, height: 13), options: [.usesLineFragmentOrigin])
            y += 13
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { onClick(self) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { onClick(self) } else { super.keyDown(with: event) }
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        ["\(slotName(slot)), \(stamp(slot.start, "EEEE")) \(hours)", slot.room, words].filter { !$0.isEmpty }.joined(separator: ", ")
    }
    override func accessibilityPerformPress() -> Bool { onClick(self); return true }
}

/// Monday to Friday, or the whole week when something is on at the weekend.
final class WeekView: NSView {
    private var days: [Date] = []
    private var blocks: [SlotBlock] = []
    private var hours = 9...17
    private static let hour: CGFloat = 44, top: CGFloat = 40, gutter: CGFloat = 46

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.top + CGFloat(hours.count - 1) * Self.hour + 12)
    }

    init(week: Date, slots: [(slot: ClassSlot, state: SlotState)], onClick: @escaping (SlotBlock, SlotState) -> Void) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let cal = Calendar.current
        days = Self.days(of: week, with: slots.map(\.slot))
        let starts = slots.map { cal.component(.hour, from: $0.slot.start) }
        let ends = slots.map { slot -> Int in
            let end = slotClose(slot.slot)
            guard cal.isDate(end, inSameDayAs: slot.slot.start) else { return 24 }
            return cal.component(.hour, from: end) + (cal.component(.minute, from: end) > 0 ? 1 : 0)
        }
        hours = max(0, min(starts.min() ?? 9, 9))...min(24, max(ends.max() ?? 17, 17))
        for (slot, state) in slots {
            let block = SlotBlock(slot, state)
            block.onClick = { onClick($0, state) }
            blocks.append(block)
            addSubview(block)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The days this week shows.
    static func days(of week: Date, with slots: [ClassSlot]) -> [Date] {
        let cal = Calendar.current
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: startOfWeek(week)) }
            .filter { day in !cal.isDateInWeekend(day) || slots.contains { cal.isDate($0.start, inSameDayAs: day) } }
    }

    private var dayWidth: CGFloat { (bounds.width - Self.gutter - 8) / CGFloat(max(days.count, 1)) }
    private func y(_ date: Date) -> CGFloat {
        let cal = Calendar.current
        let minutes = CGFloat(cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date))
        return Self.top + (minutes / 60 - CGFloat(hours.lowerBound)) * Self.hour
    }

    override func layout() {
        super.layout()
        let cal = Calendar.current
        for (i, day) in days.enumerated() {
            let here = blocks.filter { cal.isDate($0.slot.start, inSameDayAs: day) }.sorted { $0.slot.start < $1.slot.start }
            // Classes at the same time share the column.
            var groups: [[SlotBlock]] = [], end = Date.distantPast
            for block in here {
                if block.slot.start < end, !groups.isEmpty { groups[groups.count - 1].append(block) } else { groups.append([block]) }
                end = max(end, slotClose(block.slot))
            }
            for group in groups {
                let width = (dayWidth - 4) / CGFloat(group.count)
                for (n, block) in group.enumerated() {
                    let from = y(block.slot.start)
                    let close = slotClose(block.slot)
                    let to = cal.isDate(close, inSameDayAs: day) ? y(close) : Self.top + CGFloat(hours.count - 1) * Self.hour
                    block.frame = NSRect(x: Self.gutter + CGFloat(i) * dayWidth + 2 + CGFloat(n) * width, y: from,
                                         width: width - (n < group.count - 1 ? 2 : 0), height: max(22, to - from - 1)).integral
                }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let cal = Calendar.current
        for (i, day) in days.enumerated() {
            let x = Self.gutter + CGFloat(i) * dayWidth
            let today = cal.isDateInToday(day)
            if today {
                NSColor.controlAccentColor.withAlphaComponent(0.06).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: 6, width: dayWidth, height: bounds.height - 12), xRadius: 8, yRadius: 8).fill()
            }
            let text = NSMutableAttributedString(string: stamp(day, "EEE") + " ", attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: today ? NSColor.controlAccentColor : .secondaryLabelColor])
            text.append(NSAttributedString(string: stamp(day, "d"), attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: today ? NSColor.controlAccentColor : .labelColor]))
            let size = text.size()
            text.draw(at: NSPoint(x: x + (dayWidth - size.width) / 2, y: 14))
        }
        for hour in hours {
            let at = Self.top + CGFloat(hour - hours.lowerBound) * Self.hour
            NSColor.separatorColor.setFill()
            NSRect(x: Self.gutter, y: at, width: bounds.width - Self.gutter - 8, height: 1).fill()
            guard hour < 24 else { continue }
            let text = NSAttributedString(string: String(format: "%02d:00", hour), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor])
            let size = text.size()
            text.draw(at: NSPoint(x: Self.gutter - size.width - 7, y: at - size.height / 2))
        }
    }

    /// Over the blocks, so it is not hidden by the class that is on.
    private final class NowLine: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: bounds.midY - 3, width: 6, height: 6)).fill()
            NSRect(x: 3, y: bounds.midY - 0.75, width: bounds.width - 3, height: 1.5).fill()
        }
    }
    private let nowLine = NowLine()
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        placeNow()
    }
    func placeNow(_ now: Date = Date()) {
        guard let i = days.firstIndex(where: { Calendar.current.isDate($0, inSameDayAs: now) }) else { nowLine.isHidden = true; return }
        let at = y(now)
        nowLine.isHidden = at < Self.top || at > Self.top + CGFloat(hours.count - 1) * Self.hour
        if nowLine.superview == nil { addSubview(nowLine, positioned: .above, relativeTo: nil) }
        nowLine.frame = NSRect(x: Self.gutter + CGFloat(i) * dayWidth - 3, y: at - 4, width: dayWidth + 3, height: 8)
    }
}

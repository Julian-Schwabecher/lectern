// Today: what is on now, and the way to record it.
// The console at the top is the one place that records. It names the class that is on, says which input it will use, and has
// the page's one red button. While a lecture records it shows the time, the sound arriving, the marks made and the words as
// they are transcribed. Under it are today's classes in order, each with its transcript, its gap or its Record button.
import Cocoa

/// What the app knows about the recording in progress.
struct LiveClass {
    var name = ""
    /// The microphone, or the app whose sound is recorded.
    var source = ""
    var seconds = 0.0
    var marks: [(t: Double, label: String)] = []
    /// Whether a live draft is being written, how far it has got, and the last words of it.
    var drafting = false
    var drafted = 0.0
    var words = ""
}

/// Where one class of the timetable stands.
enum SlotState {
    case upcoming, onNow, recording
    /// There is a recording of it. The lecture is nil until its transcript is written.
    case recorded(PipelineStatus.Lecture?)
    /// Its recording could not be transcribed, and lies in Failed under this name.
    case failed(String)
    case missed
    /// It is over, and from before Lectern was in use here.
    case past
    /// It is over, and the recordings have not been looked through yet.
    case unknown

    /// Short, to compare what a page shows with what it should show.
    var key: String {
        switch self {
        case .upcoming: return "upcoming"
        case .onNow: return "now"
        case .recording: return "recording"
        case .recorded(let x): return "recorded \(x.map { "\($0.json.path)\($0.topic)\($0.isFinal)" } ?? "")"
        case .failed(let file): return "failed \(file)"
        case .missed: return "missed"
        case .past: return "past"
        case .unknown: return "unknown"
        }
    }
}

/// "Today 17:45" in the middle of a line.
private func inline(_ when: String) -> String {
    when.hasPrefix("Today") || when.hasPrefix("Tomorrow") ? when.prefix(1).lowercased() + when.dropFirst() : when
}

/// The sound arriving, one bar for each tenth of a second, the newest on the right.
final class LevelView: NSView {
    static let step: CGFloat = 5, bar: CGFloat = 3
    private(set) var levels: [CGFloat] = []
    private var strip: LevelStrip?
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 40) }

    func clear() { levels = []; strip = nil; needsDisplay = true }
    /// dB of the loudest moment since the bar before. A quiet room is about -60, someone talking nearby about -20.
    func add(_ db: Float) {
        levels.append(CGFloat(min(max((db + 58) / 50, 0), 1)))
        if levels.count > 600 { levels.removeFirst(levels.count - 600) }
        strip?.push(levels.last!)
        needsDisplay = true
    }

    /// The bar at a place, counted from the right. The newest is at 0.
    static func place(_ i: Int, _ level: CGFloat, in size: NSSize) -> NSRect {
        let height = max(bar, level * size.height)
        return NSRect(x: size.width - CGFloat(i + 1) * step, y: size.height / 2 - height / 2, width: bar, height: height)
    }
    /// Older bars are paler. A place that no sound has reached yet is grey.
    static func shade(_ i: Int, of count: Int, heard: Bool) -> NSColor {
        heard ? NSColor.systemRed.withAlphaComponent(0.85 * (1 - 0.75 * CGFloat(i) / CGFloat(max(count, 1)))) : NSColor.labelColor.withAlphaComponent(0.10)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, Int(bounds.width / Self.step) > 0, bounds.height > 0 else { return }
        let space = [context.colorSpace, window?.colorSpace?.cgColorSpace].compactMap { $0 }.first { $0.model == .rgb && $0.supportsOutput } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let scale = max(1, abs(context.ctm.a).rounded(.up), window?.backingScaleFactor ?? 1), look = NSAppearance.currentDrawing().name
        if strip?.fits(bounds.size, scale, space, look) != true { strip = LevelStrip(levels, bounds.size, scale, space, look) }
        strip?.draw(in: context, heard: levels.count)
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .levelIndicator }
    override func accessibilityLabel() -> String? { "Sound level" }
    override func accessibilityValue() -> Any? { levels.last.map { "\(Int(($0 * 100).rounded()))%" } ?? "0%" }
}

/// The bars of the sound level as a picture. Every tenth of a second all of them move on by one place and get paler. Drawing each again was
/// most of what Lectern cost during a recording, so their shapes are kept and moved, and only the newest is drawn.
private final class LevelStrip {
    private let size: NSSize, scale: CGFloat, space: CGColorSpace, look: NSAppearance.Name
    private let w: Int, h: Int, step: Int
    /// How much of each pixel the bars cover, and the picture with their colours.
    private let shapes: CGContext, picture: CGContext
    /// One row of pixels: the colour at each place where sound was heard, and where none was.
    private var red: [UInt8] = [], grey: [UInt8] = []

    init?(_ levels: [CGFloat], _ size: NSSize, _ scale: CGFloat, _ space: CGColorSpace, _ look: NSAppearance.Name) {
        (self.size, self.scale, self.space, self.look) = (size, scale, space, look)
        (w, h, step) = (Int((size.width * scale).rounded(.up)), Int((size.height * scale).rounded(.up)), Int(LevelView.step * scale))
        guard let shapes = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue), let picture = Self.colours(w, h, space) else { return nil }
        (self.shapes, self.picture) = (shapes, picture)
        shapes.scaleBy(x: scale, y: scale)
        shapes.setFlatness(0.6)   // what NSBezierPath fills with
        let count = Int(size.width / LevelView.step)
        for i in 0..<count { add(i, i < levels.count ? levels[levels.count - 1 - i] : 0) }
        for heard in [true, false] {
            guard let row = Self.colours(w, 1, space), let data = row.data else { return nil }
            for i in 0..<count {
                row.setFillColor(LevelView.shade(i, of: count, heard: heard).cgColor)
                row.fill(CGRect(x: left(i), y: 0, width: step, height: 1))
            }
            let bytes = Array(UnsafeRawBufferPointer(start: data, count: w * 4))
            if heard { red = bytes } else { grey = bytes }
        }
    }

    func fits(_ size: NSSize, _ scale: CGFloat, _ space: CGColorSpace, _ look: NSAppearance.Name) -> Bool {
        self.size == size && self.scale == scale && self.look == look && self.space == space
    }

    private static func colours(_ w: Int, _ h: Int, _ space: CGColorSpace) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    /// The first pixel of a place. The gap after a bar is wide enough that the next one never shares a pixel with it.
    private func left(_ i: Int) -> Int { Int((LevelView.place(i, 0, in: size).minX * scale).rounded(.down)) }

    private func add(_ i: Int, _ level: CGFloat) {
        shapes.addPath(CGPath(roundedRect: LevelView.place(i, level, in: size), cornerWidth: LevelView.bar / 2, cornerHeight: LevelView.bar / 2, transform: nil))
        shapes.fillPath()
    }

    func push(_ level: CGFloat) {
        guard let data = shapes.data else { return }
        for y in 0..<h {
            let row = data + y * w
            memmove(row, row + step, w - step)
            memset(row + w - step, 0, step)
        }
        add(0, level)
    }

    func draw(in context: CGContext, heard: Int) {
        guard let from = shapes.data?.assumingMemoryBound(to: UInt8.self), let to = picture.data?.assumingMemoryBound(to: UInt8.self) else { return }
        let silent = min(max(heard == 0 ? w : left(heard - 1), 0), w) * 4
        let row = Array(grey[..<silent] + red[silent...])
        row.withUnsafeBufferPointer { row in
            for y in 0..<h {
                let covered = from + y * w, pixels = to + y * w * 4
                for x in 0..<w {
                    let cover = UInt16(covered[x])
                    for k in x * 4..<x * 4 + 4 {
                        let v = UInt16(row[k]) &* cover &+ 128   // divided by 255, rounded
                        pixels[k] = UInt8(truncatingIfNeeded: (v &+ (v >> 8)) >> 8)
                    }
                }
            }
        }
        guard let image = picture.makeImage() else { return }
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(w) / scale, height: CGFloat(h) / scale))
    }
}

/// A pop-up menu that is as wide as the choice it shows, so it reads as a heading with an arrow behind it.
final class TitlePopUp: NSPopUpButton {
    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        guard let title = titleOfSelectedItem, let font else { return size }
        size.width = min(size.width, ceil(NSAttributedString(string: title, attributes: [.font: font]).size().width) + 30)
        return size
    }
    /// The title starts a little inside the button. This puts it in line with the text above and below.
    override var alignmentRectInsets: NSEdgeInsets {
        var insets = super.alignmentRectInsets
        insets.left += 3
        return insets
    }
    override func selectItem(at index: Int) { super.selectItem(at: index); invalidateIntrinsicContentSize() }
    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        invalidateIntrinsicContentSize()
    }
}

/// The card that records. Its views stay the same ones while the page around it is rebuilt, so a menu that is open and the
/// moving level are never cut off.
final class RecordConsole: NSObject {
    static let automatic = "New recording", oneOff = "One-off recording"
    private static let systemTag = 1
    let card = CardView()
    private unowned let owner: StatusWindow
    private var recordingShown: Bool?
    /// A choice made by hand, until something was recorded or `pickHolds` says it is over. Without one, the class that is on now is chosen.
    private var picked: (name: String, at: Date)?
    private var systemAudio = false
    private var systemAudioPicked = Date.distantPast
    private var sourcesRead = Date.distantPast
    private var meter: Timer?

    private let lead = label("", size: 12, weight: .medium, color: .secondaryLabelColor)
    private let classes = TitlePopUp()
    private let detail = wrappingLabel("", size: 12, color: .secondaryLabelColor)
    private let source = NSPopUpButton()
    private let message = wrappingLabel("", size: 12, color: .secondaryLabelColor)
    private lazy var micMode = linkButton("Microphone mode…", target: self, action: #selector(micModeClicked))

    private let name = label("", size: 22, weight: .semibold)
    private let clock = label("", size: 22, weight: .medium)
    private let level = LevelView()
    private let made = FlowView(spacing: 6)
    private var madeCount = -1
    private let slides = label("", size: 12, color: .secondaryLabelColor)
    private let draftHead = label("", size: 11, weight: .semibold, color: .secondaryLabelColor)
    private let draft = wrappingLabel("", size: 13)

    init(owner: StatusWindow) {
        self.owner = owner
        super.init()
        lead.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        classes.isBordered = false
        classes.font = .systemFont(ofSize: 22, weight: .semibold)
        classes.target = self
        classes.action = #selector(classPicked)
        classes.setAccessibilityLabel("What to record")
        classes.setContentHuggingPriority(.required, for: .horizontal)
        classes.setContentCompressionResistancePriority(.init(300), for: .horizontal)
        source.isBordered = false
        source.font = .systemFont(ofSize: 12)
        source.target = self
        source.action = #selector(sourcePicked)
        source.setAccessibilityLabel("Where the sound comes from")
        source.setContentCompressionResistancePriority(.init(300), for: .horizontal)
        clock.font = .monospacedDigitSystemFont(ofSize: 22, weight: .medium)
        clock.setContentCompressionResistancePriority(.required, for: .horizontal)
        clock.setContentHuggingPriority(.required, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        draft.maximumNumberOfLines = 4
        draft.lineBreakMode = .byWordWrapping
        slides.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    /// Bring the card up to date. Cheap enough for once a second.
    func sync() {
        let recording = !owner.live().recording.isEmpty
        if recordingShown != recording {
            recordingShown = recording
            card.removeAllRows()
            recording ? buildRecording() : buildIdle()
        }
        recording ? syncRecording() : syncIdle()
        runMeter(recording)
    }

    // MARK: ready to record

    private func buildIdle() {
        let record = glassButton("Record", symbol: "record.circle", role: .destructive, size: .large, target: self, action: #selector(recordClicked))
        if #available(macOS 26, *) { record.controlSize = .extraLarge }
        record.setContentHuggingPriority(.required, for: .horizontal)
        record.setContentCompressionResistancePriority(.required, for: .horizontal)
        let words = textColumn([lead, classes, detail], spacing: 3)
        // The popup's own text starts a little to the right of its edge.
        words.setCustomSpacing(1, after: lead)
        let row = hstack([words, record], spacing: 16)
        row.distribution = .fill
        card.add(row, vertical: 16, horizontal: 18)
        let mic = NSImageView(image: quietSymbol("mic", size: 12)!)
        mic.contentTintColor = .secondaryLabelColor
        mic.setContentHuggingPriority(.required, for: .horizontal)
        let from = hstack([mic, source, spacer()], spacing: 4)
        from.distribution = .fill
        card.add(from, separatorInset: 18, vertical: 6, horizontal: 18, minHeight: 36)
    }

    private func syncIdle() {
        madeCount = -1
        // Not while the menu is open: the items would change under the pointer.
        guard classes.menu?.highlightedItem == nil, source.menu?.highlightedItem == nil else { return }
        if let choice = picked, !pickHolds(choice.name, since: choice.at, slots: owner.timetable()) { picked = nil }
        if systemAudio, !Calendar.current.isDateInToday(systemAudioPicked) { systemAudio = false }
        let upcoming = owner.upcomingSlots()
        let now = slotOnNow(upcoming)
        // A class about to start is what the button is for as well.
        let soon = now ?? upcoming.first { $0.start.timeIntervalSinceNow < missedMatchLead }
        var names = owner.classNames()
        // An event on the calendar is not a class, but while it is on it is what gets recorded.
        if let soon, !soon.className.isEmpty, !names.contains(soon.className) { names.append(soon.className) }
        let titles = [Self.automatic] + names + [Self.oneOff]
        if classes.itemArray.filter({ !$0.isSeparatorItem }).map(\.title) != titles {
            classes.removeAllItems()
            classes.addItem(withTitle: Self.automatic)
            if !names.isEmpty { classes.menu?.addItem(.separator()) }
            for name in names {
                classes.addItem(withTitle: name)
                classes.lastItem?.image = classMark(name)
                classes.lastItem?.keepImage()
            }
            classes.menu?.addItem(.separator())
            classes.addItem(withTitle: Self.oneOff)
        }
        if let picked, titles.contains(picked.name) { classes.selectItem(withTitle: picked.name) }
        else if let soon, names.contains(soon.className) { classes.selectItem(withTitle: soon.className) }
        else { classes.selectItem(withTitle: Self.automatic) }
        classes.invalidateIntrinsicContentSize()
        let choice = classes.titleOfSelectedItem ?? Self.automatic
        let own = upcoming.filter { $0.className == choice }
        let on = slotOnNow(own)
        let slot = on ?? own.first
        lead.textColor = .secondaryLabelColor
        if let on {
            lead.stringValue = "On now, since \(stamp(on.start, "HH:mm"))"
            detail.stringValue = Self.about(on)
        } else if let slot {
            lead.stringValue = "Next: \(inline(slotWhen(slot)))"
            detail.stringValue = Self.about(slot)
        } else if choice != Self.automatic, choice != Self.oneOff {
            lead.stringValue = "Ready"
            detail.stringValue = "Saved as \(choice)."
        } else if let next = upcoming.first(where: { $0.start > Date() }) {
            lead.stringValue = "Next: \(slotName(next)), \(inline(slotWhen(next)))"
            detail.stringValue = choice == Self.oneOff ? "Kept in a folder of its own, away from your classes." : "Named after what is said in it."
        } else {
            lead.stringValue = "Ready"
            detail.stringValue = choice == Self.oneOff ? "Kept in a folder of its own, away from your classes." : "Named after what is said in it."
        }
        if let next = slot ?? (names.contains(choice) ? nil : upcoming.first { $0.start > Date() }), UserDefaults.standard.bool(forKey: "reminderOn") {
            let asks = next.start.addingTimeInterval(reminderFrom)
            if asks > Date(), Calendar.current.isDateInToday(asks) {
                detail.stringValue += (detail.stringValue.isEmpty ? "" : " · ") + "Asks to record at \(stamp(asks, "HH:mm"))"
            }
        }
        detail.isHidden = detail.stringValue.isEmpty
        syncSource()
    }

    /// "MATH101 lecture · Hall 1130", without the time and without repeating the class's name.
    private static func about(_ slot: ClassSlot) -> String {
        let what = slot.isEvent ? "" : [slotName(slot) == slot.course ? "" : slot.course, slot.kind].filter { !$0.isEmpty }.joined(separator: " ")
        return [what, slot.room].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Asking for the devices goes to the audio system, so not every second.
    private func syncSource() {
        guard Date().timeIntervalSince(sourcesRead) > 4 else { return }
        sourcesRead = Date()
        let devices = MicInput.devices().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let automatic = (Film.microphone ?? MicInput.preferred()?.name).map { "Automatic (\($0))" } ?? "Automatic"
        let titles = [automatic] + devices.map(\.name) + ["System audio from one app"]
        if source.itemArray.filter({ !$0.isSeparatorItem }).map(\.title) != titles {
            source.removeAllItems()
            source.addItem(withTitle: automatic)
            source.lastItem?.representedObject = ""
            for d in devices {
                source.menu?.addItem(withTitle: d.name, action: nil, keyEquivalent: "").representedObject = d.uid
            }
            source.menu?.addItem(.separator())
            let mac = source.menu?.addItem(withTitle: "System audio from one app", action: nil, keyEquivalent: "")
            mac?.tag = Self.systemTag
            mac?.toolTip = "A browser or a call. Not the microphone."
        }
        if systemAudio { source.selectItem(withTag: Self.systemTag) }
        else if let i = source.itemArray.firstIndex(where: { ($0.representedObject as? String) == MicInput.chosenUID() }) { source.selectItem(at: i) }
        else { source.selectItem(at: 0) }
    }

    @objc private func classPicked() {
        picked = classes.titleOfSelectedItem.map { ($0, Date()) }
        syncIdle()
    }

    /// The choices were for the recording that starts now.
    func forgetChoices() {
        picked = nil
        systemAudio = false
    }

    @objc private func sourcePicked() {
        systemAudio = source.selectedItem?.tag == Self.systemTag
        systemAudioPicked = Date()
        if !systemAudio { MicInput.setChosenUID(source.selectedItem?.representedObject as? String ?? "") }
        sourcesRead = .distantPast
    }

    @objc func recordClicked() {
        guard !owner.justPressedRecord else { return }
        let choice = classes.titleOfSelectedItem ?? Self.automatic
        if choice == Self.oneOff { owner.onRecordEvent(systemAudio) }
        else if choice == Self.automatic { owner.onRecordNew(systemAudio) }
        else if systemAudio { owner.onRecordSystem(choice) }
        else { owner.onRecord(choice) }
        owner.notePressedRecord()
        DispatchQueue.main.async { self.owner.updateLive() }
    }

    /// What the two menus offer, for the self-test.
    var choices: String { (classes.itemArray + source.itemArray).filter { !$0.isSeparatorItem }.map(\.title).joined(separator: ", ") }

    // MARK: recording

    private func buildRecording() {
        forgetChoices()
        level.clear()
        // Here and not every second: a colour that is set is a label that is drawn again.
        lead.textColor = textShade(light: 0xC5221F, dark: 0xFF7B72)
        message.textColor = textShade(light: 0xB45309, dark: 0xFFB45C)
        madeCount = -1
        let stop = glassButton("Stop & save", symbol: "stop.fill", role: .destructive, size: .large, target: self, action: #selector(stopClicked))
        if #available(macOS 26, *) { stop.controlSize = .extraLarge }
        stop.setContentHuggingPriority(.required, for: .horizontal)
        stop.setContentCompressionResistancePriority(.required, for: .horizontal)
        let words = textColumn([lead, name], spacing: 2)
        let top = hstack([words, clock, stop], spacing: 16)
        top.distribution = .fill
        level.setContentHuggingPriority(.init(1), for: .horizontal)
        let head = vstack([top, level, message, micMode], spacing: 12)
        head.setCustomSpacing(4, after: message)
        for v in [top, level, message] as [NSView] { v.widthAnchor.constraint(equalTo: head.widthAnchor).isActive = true }
        card.add(head, vertical: 16, horizontal: 18)

        let buttons = FlowView(spacing: 8)
        for mark in ["didn't follow", "this matters", "deadline"] {
            let look = markLook(mark)
            let b = glassButton(markTitle(mark), target: self, action: #selector(markClicked(_:)))
            b.image = buttonSymbol(look.symbol, color: look.color)
            b.imagePosition = .imageLeading
            b.imageHugsTitle = true
            b.identifier = .init(mark)
            b.toolTip = "Mark this moment. The mark shows up in the transcript."
            buttons.add(b)
        }
        let marks = vstack([buttons, made], spacing: 8)
        for v in [buttons, made] { v.widthAnchor.constraint(equalTo: marks.widthAnchor).isActive = true }
        card.add(marks, separatorInset: 18, vertical: 12, horizontal: 18)

        let text = vstack([draftHead, draft], spacing: 4)
        draft.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        card.add(text, separatorInset: 18, vertical: 12, horizontal: 18)

        let deck = NSImageView(image: quietSymbol("rectangle.on.rectangle.angled", size: 12)!)
        deck.contentTintColor = .secondaryLabelColor
        deck.setContentHuggingPriority(.required, for: .horizontal)
        slides.setContentHuggingPriority(.init(1), for: .horizontal)
        let add = linkButton("Add slides…", target: self, action: #selector(addSlidesClicked))
        add.setContentHuggingPriority(.required, for: .horizontal)
        add.setContentCompressionResistancePriority(.required, for: .horizontal)
        let decks = hstack([deck, slides, add], spacing: 8)
        decks.distribution = .fill
        card.add(decks, separatorInset: 18, vertical: 6, horizontal: 18, minHeight: 36)
    }

    private func syncRecording() {
        let l = owner.live(), now = owner.liveClass()
        lead.stringValue = now.source.isEmpty ? "● Recording" : "● Recording from \(now.source)"
        name.stringValue = now.name.isEmpty || now.name == "Meeting" ? Self.automatic : now.name
        clock.stringValue = clockStamp(now.seconds)
        clock.setAccessibilityLabel("Recorded so far")
        message.stringValue = l.message
        message.isHidden = l.message.isEmpty
        micMode.isHidden = !l.message.hasSuffix(MicMode.warning)
        if now.marks.count != madeCount {
            madeCount = now.marks.count
            made.subviews.forEach { $0.removeFromSuperview() }
            for m in now.marks.suffix(8) { made.add(TermChip("\(clockStamp(m.t))  \(markTitle(m.label))")) }
            made.isHidden = now.marks.isEmpty
            made.contentChanged()
        }
        let deck = owner.recordingSlides()
        slides.stringValue = deck.isEmpty ? "No slides added. A PDF or PowerPoint helps with names and formulas." : deck
        if intelMac {
            draftHead.stringValue = "Transcript"
            draft.stringValue = "Made at night on this Mac: \(Night.saved().when())."
            draft.textColor = .secondaryLabelColor
            return
        }
        draftHead.stringValue = now.drafted > 0 ? "Live transcript, up to \(clockStamp(now.drafted))" : "Live transcript"
        draft.stringValue = !now.words.isEmpty ? now.words
            : now.drafting ? "The first words show up here after about two minutes." : "No live transcript this time. The recording is transcribed later."
        draft.textColor = now.words.isEmpty ? .secondaryLabelColor : .labelColor
    }

    @objc private func markClicked(_ sender: NSButton) {
        guard let label = sender.identifier?.rawValue else { return }
        owner.onMark(label)
        syncRecording()
    }
    @objc private func micModeClicked() { MicMode.choose() }
    @objc private func addSlidesClicked() { owner.onAddSlides(); syncRecording() }
    @objc func stopClicked() {
        guard !owner.justPressedRecord else { return }
        owner.onStop()
        owner.notePressedRecord(stop: true)
        DispatchQueue.main.async { self.owner.updateLive() }
    }

    /// Ten times a second, only while the card is on screen. `sync` starts it again once the card is back.
    private func runMeter(_ recording: Bool) {
        guard recording, onScreen else { return stopMeter() }
        guard meter == nil else { return }
        _ = owner.liveLevel()   // the loudest moment since it stopped is not the sound of now
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self, self.onScreen else {
                self?.stopMeter()
                timer.invalidate()
                return
            }
            self.level.add(self.owner.liveLevel())
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)   // also while a menu is open or the page scrolls
        meter = timer
    }
    /// Not on another page, not behind another window, not in the Dock. What covers a test's window, which nobody can
    /// see, is up to whoever is using the Mac, so there it only has to be open.
    private var onScreen: Bool {
        card.window != nil && (stayingOutOfTheWay ? owner.window.isVisible : owner.window.occlusionState.contains(.visible))
    }
    func stopMeter() { meter?.invalidate(); meter = nil }
    /// For the tests: the bars so far, and whether more are coming.
    var levels: (bars: [CGFloat], moving: Bool) { (level.levels, meter != nil) }
    /// A class got another colour or icon.
    func recolour() { for item in classes.itemArray where item.image != nil { item.image = classMark(item.title) } }
}

/// The page around the console.
final class TodayPage: NSObject {
    private unowned let owner: StatusWindow
    let page = PageView()
    let console: RecordConsole
    /// What the page shows now. The window refreshes every 15 seconds, and most of the time nothing changed.
    private var shown = ""

    init(owner: StatusWindow) {
        self.owner = owner
        console = RecordConsole(owner: owner)
        super.init()
    }

    func fill(_ s: PipelineStatus) {
        let slots = owner.slots(on: Date())
        let states = slots.map { owner.state(of: $0) }
        let missed = owner.scan.missed.filter { localCalendar.isDate($0.start, equalTo: Date(), toGranularity: .month) && !Calendar.current.isDateInToday($0.start) }
        let next = owner.upcomingSlots().first { !Calendar.current.isDateInToday($0.start) }
        let running = owner.live().recording.isEmpty ? "" : "recording"
        let left = owner.unsaved()
        let key = [running, left.map { "\($0)" }.joined(), "\(Calendar.current.startOfDay(for: Date()))", owner.live().message, s.health.joined(), s.failed.map(\.name).joined(), "\(s.inbox) \(missed.count) \(owner.classNames())",
                   zip(slots, states).map { "\($0)\($1.key)" }.joined(), next.map { "\($0)" } ?? "",
                   s.currentJobs.map { "\($0.name)\($0.stage)\($0.detail)" }.joined(), nightWaits(s), "\(s.fastRunning)\(s.accurateRunning)\(s.accurateOpening)\(owner.accurateRunning())",
                   s.lectures.prefix(4).map { "\($0.json.path)\($0.title)\($0.isFinal)" }.joined(),
                   "\(owner.calendarRefused()) \(owner.hasUpload()) \(StatusWindow.reminderTime())"].joined(separator: "\n")
        console.sync()
        guard key != shown else { return }
        shown = key
        page.clear()

        if !s.allGood, s.health != ["Checking…"], !s.health.isEmpty { page.add(attention(s), after: 14) }
        let saving = left.filter { $0.action == .saving }, waiting = left.filter { $0.action != .saving }
        if !waiting.isEmpty { page.add(unsaved(waiting), after: 14) }
        page.add(console.card, after: 14)
        if let work = working(s, saving) { page.add(work, after: 14) }
        page.add(spacerView(8), after: 0)

        page.header("Classes", link: "Schedule") { [weak self] in self?.owner.select(.schedule) }
        page.add(day(slots, states, next: next), after: missed.isEmpty ? 24 : 6)
        if !missed.isEmpty {
            let count = missed.count == 1 ? "1 class earlier this month has no recording." : "\(missed.count) classes earlier this month have no recording."
            page.note(count, link: "Show") { [weak self] in self?.owner.showMissed() }
        }

        if !s.lectures.isEmpty {
            page.header("Latest lectures", link: "All lectures") { [weak self] in self?.owner.showLectures(nil) }
            let card = CardView()
            for x in s.lectures.prefix(4) { card.add(lectureRow(x), separatorInset: 32, minHeight: 46) }
            page.add(card, after: 24)
        }
        page.note("Drop a recording or a timetable anywhere on this window to add it.", link: "Choose a file…") { [weak self] in self?.owner.chooseFile() }
    }

    /// Fill again even when nothing changed.
    func reset() { shown = ""; console.recolour() }

    private func spacerView(_ height: CGFloat) -> NSView {
        let v = NSView()
        v.heightAnchor.constraint(equalToConstant: height).isActive = true
        return v
    }

    private func attention(_ s: PipelineStatus) -> NSView {
        let card = CardView()
        card.add(formRow("Needs attention", subtitle: s.health.joined(separator: "\n"),
                         icon: IconTile("exclamationmark.triangle.fill", color: .systemOrange),
                         accessory: glassButton("Activity", target: owner, action: #selector(StatusWindow.openActivity)),
                         titleWeight: .semibold), separatorInset: 48, minHeight: 48)
        return card
    }

    /// Recordings that a crash or a failed save kept out of the Inbox. They stay here until they are saved.
    private func unsaved(_ rows: [UnsavedRow]) -> NSView {
        let card = CardView()
        for row in rows {
            let button = glassButton(row.action.rawValue, target: self, action: #selector(unsavedClicked(_:)))
            button.identifier = .init(row.id)
            card.add(formRow(row.title, subtitle: row.detail, icon: IconTile("waveform.badge.exclamationmark", color: .systemOrange), accessory: button,
                             titleWeight: .medium), separatorInset: 48, minHeight: 48)
        }
        return card
    }

    @objc private func unsavedClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        owner.onUnsaved(id)
    }

    /// The recordings being saved, the transcript being written, and what failed. Nothing when there is nothing to say.
    private func working(_ s: PipelineStatus, _ saving: [UnsavedRow]) -> NSView? {
        let card = CardView()
        for row in saving { card.add(statusRow(row.title, row.detail, busy: true), separatorInset: 44, minHeight: 46) }
        let open: () -> Void = { [weak self] in self?.owner.select(.activity) }
        if let job = s.currentJob {
            let step = job.stages.firstIndex(of: job.stage).map { "Step \($0 + 1) of \(job.stages.count) · " } ?? ""
            let stage = jobStageTitle(job.stage)
            card.add(clickableRow(statusRow(jobDisplayName(job.name), step + (stage.isEmpty ? "Processing" : stage) + (job.detail.isEmpty ? "" : " · \(job.detail)"),
                                            busy: true), click: open), separatorInset: 44, minHeight: 46)
        } else if s.fastRunning {
            card.add(clickableRow(statusRow(intelMac ? "Transcribing" : "Drafting transcript", intelMac ? "Tonight's recordings, one after the other." : "The draft pass is running.", busy: true), click: open), separatorInset: 44, minHeight: 46)
        } else if !s.accurateOpening, s.accurateRunning || owner.accurateRunning() {
            card.add(clickableRow(statusRow("Accurate pass", "Listening to the recordings again.", busy: true), click: open), separatorInset: 44, minHeight: 46)
        }
        let waits = nightWaits(s)
        if !waits.isEmpty {
            card.add(clickableRow(formRow(s.inbox == 1 ? "1 recording waits for the night" : "\(s.inbox) recordings wait for the night", subtitle: waits,
                                          icon: IconTile("moon.fill", color: .systemIndigo)), click: open), separatorInset: 48, minHeight: 48)
        }
        if !s.failed.isEmpty {
            card.add(clickableRow(statusRow(s.failed.count == 1 ? "1 recording failed" : "\(s.failed.count) recordings failed",
                                            s.failed.prefix(2).map(\.name).joined(separator: ", "), busy: false), click: open), separatorInset: 44, minHeight: 46)
        }
        let message = owner.live().message
        if owner.live().recording.isEmpty, !message.isEmpty { card.add(owner.messageLine(message), separatorInset: 14, minHeight: 36) }
        return card.isEmpty ? nil : card
    }

    /// When an Intel Mac gets to what is in the Inbox, or "" while it works on it and when there is nothing.
    private func nightWaits(_ s: PipelineStatus) -> String {
        intelMac && s.inbox > 0 && s.currentJob == nil && !s.fastRunning ? capitalized(Night.saved().when()) : ""
    }

    private func statusRow(_ title: String, _ detail: String, busy: Bool) -> NSView {
        let sign: NSView
        if busy {
            let wheel = NSProgressIndicator()
            wheel.style = .spinning
            wheel.controlSize = .small
            wheel.startAnimation(nil)
            sign = wheel
        } else {
            let image = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Failed")!)
            image.contentTintColor = .systemOrange
            sign = image
        }
        sign.translatesAutoresizingMaskIntoConstraints = false
        sign.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let t = label(title, weight: .medium)
        t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = hstack([sign, textColumn([t, wrappingLabel(detail, size: 11, color: .secondaryLabelColor)])], spacing: 12)
        row.distribution = .fill
        return row
    }

    // MARK: today's classes

    private func day(_ slots: [ClassSlot], _ states: [SlotState], next: ClassSlot?) -> NSView {
        let card = CardView()
        for (slot, state) in zip(slots, states) { card.add(slotRow(slot, state), separatorInset: 82, vertical: 9, minHeight: 50) }
        if slots.isEmpty {
            // A timetable without a class to come is still one: its last day has passed, or it is winter break.
            let refused = next == nil && owner.calendarRefused()
            if refused || (owner.classNames().isEmpty && next == nil && !owner.hasUpload() && owner.timetable().isEmpty) {
                card.add(formRow(refused ? StatusWindow.calendarClosed.title : "No timetable yet",
                                 subtitle: refused ? StatusWindow.calendarClosed.about
                                     : "With one, recordings are named after your classes, and Lectern asks to record \(StatusWindow.reminderTime()).",
                                 icon: IconTile("calendar.badge.plus", color: .systemBlue),
                                 accessory: glassButton("Add timetable…", target: owner, action: #selector(StatusWindow.openSchedule))), separatorInset: 48, minHeight: 52)
            } else {
                card.add(formRow("No classes today", subtitle: next.map { "Next: \(slotName($0)), \(inline(slotWhen($0)))" } ?? "None in the next 14 days",
                                 icon: IconTile("calendar", color: .systemGray)), separatorInset: 48, minHeight: 48)
            }
        } else if slots.allSatisfy({ slotEnded($0, now: Date()) }), let next {
            card.add(wrappingLabel("Done for today. Next: \(slotName(next)), \(inline(slotWhen(next))).", size: 12, color: .secondaryLabelColor), separatorInset: 14, minHeight: 36)
        }
        return card
    }

    /// 09:10–10:00, the class in its colour, and what there is of it.
    private func slotRow(_ slot: ClassSlot, _ state: SlotState) -> NSView {
        let over: Bool
        switch state { case .upcoming, .onNow, .recording: over = false; default: over = true }
        let from = label(stamp(slot.start, "HH:mm"), weight: .medium, color: over ? .secondaryLabelColor : .labelColor)
        let to = label(slot.end.map { stamp($0, "HH:mm") } ?? "", size: 11, color: .secondaryLabelColor)
        for l in [from, to] { l.font = .monospacedDigitSystemFont(ofSize: l.font!.pointSize, weight: l === from ? .medium : .regular) }
        let times = vstack(slot.end == nil ? [from] : [from, to], spacing: 1, align: .trailing)
        times.translatesAutoresizingMaskIntoConstraints = false
        times.widthAnchor.constraint(equalToConstant: 42).isActive = true
        let title = label(slotName(slot), weight: .medium)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var about = [slot.isEvent || slotName(slot) == slot.course ? "" : slot.course, slot.isEvent ? "" : slot.kind].filter { !$0.isEmpty }.joined(separator: " ")
        about = [about, slot.room].filter { !$0.isEmpty }.joined(separator: " · ")
        var trailing: NSView?
        var click: (() -> Void)?
        switch state {
        case .upcoming: break
        case .onNow:
            // The console has this class's Record button already, unless another class is being recorded.
            trailing = label("On now", size: 12, weight: .medium, color: .controlAccentColor)
        case .recording:
            trailing = label("● Recording", size: 12, weight: .medium, color: textShade(light: 0xC5221F, dark: 0xFF7B72))
        case .recorded(let lecture):
            if let lecture {
                if lecture.topic != lecture.cls { about = lecture.topic }
                trailing = lecture.isFinal ? nil : TranscriptBadge(final: false)
                click = { [weak self] in self?.owner.openLecture(lecture.json) }
            } else {
                trailing = label(intelMac ? "Transcribed tonight" : "Recorded, not transcribed yet", size: 12, color: .secondaryLabelColor)
            }
        case .failed(let file):
            about = [about, "Transcribing it failed"].filter { !$0.isEmpty }.joined(separator: " · ")
            trailing = owner.retryButton(file)
            click = { [weak self] in self?.owner.select(.activity) }   // which says why
        case .missed:
            about = [about, "No recording"].filter { !$0.isEmpty }.joined(separator: " · ")
            let add = glassButton("Add recording…", target: owner, action: #selector(StatusWindow.addMissedClicked(_:)))
            add.identifier = .init(slot.key)
            trailing = add
        case .past: trailing = label("Over", size: 12, color: .secondaryLabelColor)
        case .unknown: break
        }
        let words = textColumn([title, wrappingLabel(about, size: 11, color: .secondaryLabelColor)].filter { !($0.stringValue.isEmpty) })
        let bar = ClassBar(slot.className.isEmpty ? slot.course : slot.className)
        if over { bar.alphaValue = 0.55 }
        var parts: [NSView] = [times, bar, words]
        if let trailing {
            trailing.setContentHuggingPriority(.required, for: .horizontal)
            trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
            parts.append(trailing)
        }
        let row = hstack(parts, spacing: 12)
        row.distribution = .fill
        if let click { return clickableRow(row, click: click) }
        if case .missed = state { return owner.dropRow(row, for: slot) }
        return row
    }

    private func lectureRow(_ x: PipelineStatus.Lecture) -> NSView {
        let dot = NSImageView(image: classMark(x.cls))
        dot.setContentHuggingPriority(.required, for: .horizontal)
        let title = label(x.topic, weight: .medium)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let when = x.start.map { Calendar.current.isDateInToday($0) ? "Today \(stamp($0, "HH:mm"))" : Calendar.current.isDateInYesterday($0) ? "Yesterday \(stamp($0, "HH:mm"))" : stamp($0, "EEE MMM d") } ?? x.when
        let sub = label([x.topic == x.cls ? "" : x.cls.isEmpty ? "Unsorted" : x.cls, when, x.length].filter { !$0.isEmpty }.joined(separator: " · "), size: 11, color: .secondaryLabelColor)
        sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var parts: [NSView] = [dot, textColumn([title, sub])]
        if !x.isFinal { parts.append(TranscriptBadge(final: false)) }
        let row = hstack(parts, spacing: 10)
        row.distribution = .fill
        return clickableRow(row) { [weak self] in self?.owner.openLecture(x.json) }
    }
}

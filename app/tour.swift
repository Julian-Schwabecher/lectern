// The walkthrough: five short scenes that follow one lecture, MATH101 on Thursday at 14:00. Its timetable, the
// recording, the draft, the class's folder, and the overnight version. On a new Mac it plays after the two
// questions of Set up…, while the files download. Help → How Lectern works… plays it again.
// The pictures are drawn, so the self-test can draw any moment of them. Their colours are the icon's, not the
// system appearance's, so they look the same in light and dark mode.
import Cocoa

enum TourScene {
    static let schedule = 0, record = 1, draft = 2, filed = 3, overnight = 4
    static let count = 5
    /// How long each one plays, in seconds.
    static let seconds: [Double] = [6, 7, 2.9, 2.9, 3.5]
    /// The one moment that says the most, for Reduce Motion.
    static let still: [CGFloat] = [0.33, 0.33, 1, 1, 1]
    /// Moments that have gone by when a scene ends, for the self-test.
    static let moments: [(name: String, scene: Int, at: CGFloat)] = [
        ("schedule-fall", schedule, 0.13), ("schedule-still", schedule, still[schedule]), ("schedule-week", schedule, 0.64),
        ("record-menu", record, still[record]), ("record-allow", record, 0.55),
        ("draft-recording", draft, 0.30), ("draft-mid", draft, 0.68), ("filed-mid", filed, 0.56), ("overnight-mid", overnight, 0.50),
    ]
}

/// What the words depend on. A scene only says what is true on this Mac.
struct TourFacts {
    var minutes = 10            // how far into a class the reminder comes
    var hasClasses = false      // a replay, and Lectern has class times already
    var soon = true             // drafts are written right after class, not at night or once plugged in
    var atNight = false         // an Intel Mac: the only transcript is made at night
    var draftHere = true        // no cloud service writes the draft
    var nightHere = true        // this Mac makes the overnight version
    var better = true           // with another model than the draft's. The same one gets no more of the words right
    var chosen = true           // and it is known which. After Not now nothing runs overnight
    var classes: [String] = []  // from a timetable that was dropped on the first scene
    var hasDates = true         // and that file says when classes start
}

struct TourCopy {
    var title: String
    var detail: String
    var picture: String         // what VoiceOver says for it
}

func tourCopy(_ scene: Int, _ facts: TourFacts = TourFacts()) -> TourCopy {
    let into = facts.minutes == 0 ? "when one starts" : "\(facts.minutes) minutes into one"
    switch scene {
    case TourScene.schedule where !facts.classes.isEmpty:
        let some = facts.classes.count > 4 ? facts.classes.prefix(3) + ["\(facts.classes.count - 3) more"] : facts.classes[...]
        return TourCopy(
            title: "Your classes are in",
            detail: "\(englishList(Array(some))). If you are using this Mac "
                + (facts.minutes == 0 ? "when a lecture starts" : "\(facts.minutes) minutes into a lecture")
                + " and not recording, Lectern asks. Labs, tutorials and seminars are left out."
                + (facts.hasDates ? "" : " Check the week, and set the first day if classes haven't started yet."),
            picture: "Classes Lectern found: \(englishList(facts.classes)).")
    case TourScene.schedule:
        return TourCopy(
            title: "Add your timetable",
            detail: facts.hasClasses
                ? "A screenshot of your timetable, or its .ics file, gives Lectern your lectures. \(into.prefix(1).uppercased() + into.dropFirst()), it can ask to record it, if you haven't started. Change yours on the Schedule page."
                : "Drop a screenshot of your timetable here, or its .ics file. Lectern finds your lectures, and \(into) it can ask to record it, if you haven't started. You can also add it later, on the Schedule page.",
            picture: "A timetable screenshot or an .ics file becomes a week of classes. "
                + (facts.minutes == 0 ? "When MATH101 starts" : "\(facts.minutes) minutes into MATH101") + ", Lectern asks to record it.")
    case TourScene.draft where facts.atNight:
        return TourCopy(
            title: "A transcript the next morning",
            detail: "After class, click the red dot and choose Stop & save. At night, while this Mac is awake and plugged in, "
                + (facts.draftHere ? "Lectern writes out the lecture and marks who spoke." + (facts.nightHere ? " No transcription service gets the audio." : "")
                                   : "the service you chose writes out the lecture, and Lectern marks who spoke on this Mac.")
                + " In the morning it is in Lectern, under Lectures.",
            picture: "At night a recording becomes a transcript\(facts.draftHere ? " on this Mac" : ""). Speaker 1 and Speaker 2 each have a line.")
    case TourScene.draft:
        return TourCopy(
            title: facts.soon ? "A draft a few minutes after class" : "First a draft",
            detail: "After class, click the red dot and choose Stop & save. "
                + (facts.draftHere ? "Lectern writes out the lecture on this Mac and marks who spoke." + (facts.nightHere ? " No transcription service gets the audio." : "")
                                   : "The service you chose writes out the lecture, and Lectern marks who spoke on this Mac.")
                + " The draft is in Lectern, under Lectures.",
            picture: "A recording becomes a draft\(facts.draftHere ? " on this Mac" : ""). Speaker 1 and Speaker 2 each have a line.")
    case TourScene.filed:
        return TourCopy(
            title: "Filed under its class",
            detail: "With your timetable, Lectern knows which class is on. The lecture is named after it and goes into that class's folder. A recording it can't place stays unsorted.",
            picture: "Thursday at 14:00 is MATH101 in the timetable, so the \(facts.atNight ? "transcript" : "draft") goes into the MATH101 folder.")
    case TourScene.overnight:
        return TourCopy(
            title: facts.nightHere ? (facts.better ? "A more accurate version overnight" : "A second look overnight")
                                   : (facts.better ? "Then a more accurate version" : "Then a second look"),
            detail: (facts.nightHere
                        ? "At night, while this Mac is awake and plugged in, Lectern listens to the recording again" + (facts.better ? " and corrects the draft." : ".")
                        : "The recording is listened to again on the machine or service you chose" + (facts.better ? ", and the draft is corrected." : "."))
                + " Where it can't make out a sentence, it keeps the draft's words and marks them [unclear]."
                + (facts.nightHere && !facts.chosen ? " It needs a model first: choose Finish setting up Lectern… in the menu bar." : ""),
            picture: "\(facts.nightHere ? "At night, dozen" : "The word dozen") is corrected to doesn't, and one sentence is marked unclear.")
    default:
        return TourCopy(
            title: "Click the microphone to record",
            detail: "Click the microphone at the top right of your screen, then Record. Try it there once before your first class: macOS asks to use the microphone the first time. Keep the lid open while you record, and check that your instructor allows recording.",
            picture: "Click the microphone in the menu bar, then Record. macOS asks to use the microphone. A red dot and the time show that MATH101 is being recorded.")
    }
}

// MARK: - stage

/// What was dropped on the first scene: a file as it is, a picture dragged out of a browser, or the thumbnail of a
/// new screenshot, which only becomes a file when it is asked for.
enum DroppedTimetable {
    case file(URL), picture(String, Data), promise(NSFilePromiseReceiver)

    init?(_ board: NSPasteboard) {
        self.init(file: (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first,
                  promise: (board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver])?.first,
                  data: board.data(forType:))
    }

    /// The same without a pasteboard, for the self-test.
    init?(file: URL?, promise: NSFilePromiseReceiver?, data: (NSPasteboard.PasteboardType) -> Data?) {
        if let file {
            self = .file(file)
            return
        }
        if let promise {
            self = .promise(promise)
            return
        }
        for (type, name) in [(NSPasteboard.PasteboardType.pdf, "timetable.pdf"), (.png, "timetable.png"), (.tiff, "timetable.tiff")] {
            if let data = data(type) {
                self = .picture(name, data)
                return
            }
        }
        return nil
    }
}

final class TourStage: NSView {
    static let height: CGFloat = 252

    private(set) var scene = TourScene.schedule
    var facts = TourFacts() { didSet { needsDisplay = true } }
    var picture = ""
    /// The first scene takes a real timetable: a file, a picture, or the thumbnail of a new screenshot. nil: it only shows how.
    var onFile: ((URL) -> Void)? {
        didSet {
            if onFile == nil { unregisterDraggedTypes(); return }
            registerForDraggedTypes([.fileURL, .png, .tiff, .pdf] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        }
    }
    /// The file being read.
    var reading: String? { didSet { needsDisplay = true; run() } }
    /// What a click does. nil plays the scene again.
    var onClick: (() -> Void)? { didSet { window?.invalidateCursorRects(for: self) } }

    private var progress: CGFloat = 0
    private var clock: CGFloat = 0          // seconds, also after the end
    private var playing = false
    private var ticked: CFTimeInterval = 0
    private var timer: Timer?
    private var seen: NSObjectProtocol?
    private var over = false { didSet { if over != oldValue { needsDisplay = true } } }     // a file hovers here

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { picture }

    // MARK: time

    func play(scene: Int) {
        stop()
        self.scene = scene
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            seek(scene: scene, to: TourScene.still[scene])
            return
        }
        progress = 0
        clock = 0
        playing = true
        needsDisplay = true
        run()
    }

    /// A still, for the self-test and for Reduce Motion. `clock` is a moment at which the waveform looks busy.
    func seek(scene: Int, to progress: CGFloat, clock: CGFloat = 0.15) {
        stop()
        self.scene = scene
        self.progress = min(1, max(0, progress))
        self.clock = clock
        needsDisplay = true
    }

    func stop() {
        playing = false
        timer?.invalidate()
        timer = nil
    }

    override func removeFromSuperview() {
        stop()
        super.removeFromSuperview()
    }

    /// Time runs only while someone can see it: a scene waits behind another window and goes on when it is back.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let seen { NotificationCenter.default.removeObserver(seen) }
        seen = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in self?.run() }
        }
        run()
    }

    deinit { if let seen { NotificationCenter.default.removeObserver(seen) } }

    private func run() {
        guard playing || reading != nil, window?.occlusionState.contains(.visible) == true else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        ticked = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 1.0 / 120.0
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let now = CACurrentMediaTime()
        clock += CGFloat(min(0.1, now - ticked))
        ticked = now
        needsDisplay = true
        guard playing else { return }
        progress = min(1, clock / CGFloat(TourScene.seconds[scene]))
        // Recording goes on while its text is read. The other scenes end and hold.
        if progress >= 1, scene != TourScene.record {
            playing = false
            run()
        }
    }

    // MARK: a timetable from outside

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // One timetable: of several files all but the first would be left out without a word.
        guard onFile != nil, reading == nil, (sender.draggingPasteboard.pasteboardItems?.count ?? 1) == 1 else { return [] }
        over = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { over = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { over = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        over = false
        return take(DroppedTimetable(sender.draggingPasteboard))
    }

    /// What is no file yet gets one, in a folder of its own.
    func take(_ dropped: DroppedTimetable?) -> Bool {
        guard let onFile, reading == nil, let dropped else { return false }
        if case .file(let url) = dropped {
            onFile(url)
            return true
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(Self.received + UUID().uuidString)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return false }
        switch dropped {
        case .file: break
        case .picture(let name, let data):
            let url = folder.appendingPathComponent(name)
            try? data.write(to: url)
            onFile(url)
        case .promise(let promise):
            reading = promise.fileNames.first ?? "the picture"
            // One that never arrives is reported by whoever reads it, like any other file that can't be read.
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { url, _ in onFile(url) }
        }
        return true
    }

    private static let received = "lectern-timetable-"
    /// Whoever read a file calls this. It removes one that `take` made, and leaves everyone else's alone.
    static func discard(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix(received),
              sameFolder(folder.deletingLastPathComponent().resolvingSymlinksInPath(), FileManager.default.temporaryDirectory.resolvingSymlinksInPath()) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)), reading == nil else { return }
        if let onClick { onClick() } else if scene != TourScene.schedule || facts.classes.isEmpty { play(scene: scene) }
    }

    override func resetCursorRects() {
        if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2, bounds.height > 2 else { return }
        let night: CGFloat = scene == TourScene.overnight && facts.nightHere ? easeOut(span(progress, 0, 0.30)) : 0
        NSGraphicsContext.saveGraphicsState()
        let clip = NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16)
        let top = Palette.top.mix(Palette.topNight, night).color
        let bot = Palette.bot.mix(Palette.botNight, night).color
        NSGradient(starting: top, ending: bot)?.draw(in: clip, angle: -90)
        clip.addClip()
        switch scene {
        case TourScene.schedule: drawSchedule(progress)
        case TourScene.draft: drawDraft(progress)
        case TourScene.filed: drawFiled(progress)
        case TourScene.overnight: drawOvernight(progress)
        default: drawRecord(progress)
        }
        NSColor.white.withAlphaComponent(0.10).setStroke()
        clip.lineWidth = 1
        clip.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: schedule

    /// The area is there from the first frame to the last, because it takes a file at any moment.
    private func drawSchedule(_ t: CGFloat) {
        let zone = bounds.insetBy(dx: 16, dy: 14)
        if let reading { drawReading(reading, zone); return }
        if over { drawOpen(zone); return }
        if !facts.classes.isEmpty { drawFound(zone); return }
        let files = 1 - easeInOut(span(t, 0.36, 0.44))
        drawZone(zone, hot: easeOut(span(t, 0.22, 0.30)) * files)
        if files > 0.02 {
            // One from the left and one from the right, so they read as either, not as both.
            let shot = easeOut(span(t, 0.03, 0.17)), ics = easeOut(span(t, 0.10, 0.24))
            withAlpha(files) {
                let a = NSPoint(x: lerp(-90, 200, shot), y: lerp(-60, 112, shot))
                withRotation(a, lerp(-26, -3, shot)) { self.drawTimetableShot(NSRect(x: a.x - 80, y: a.y - 60, width: 160, height: 120)) }
                let b = NSPoint(x: lerp(self.bounds.width + 60, 352, ics), y: lerp(-60, 114, ics))
                withRotation(b, lerp(24, 4, ics)) { self.drawICS(NSRect(x: b.x - 38, y: b.y - 49, width: 76, height: 98)) }
            }
        }
        let week = easeOut(span(t, 0.42, 0.50))
        if week > 0.02 {
            withAlpha(week) { self.drawWeek(zone, t) }
        }
        let ask = easeOut(span(t, 0.74, 0.86))
        if ask > 0.01 {
            let size = NSSize(width: 344, height: 88)
            drawNotice(NSRect(x: lerp(bounds.width + 20, bounds.width - size.width - 10, ask), y: 10, width: size.width, height: size.height))
        }
    }

    /// The edge of the area, and what it is for. `hot`: something is over it.
    private func drawZone(_ zone: NSRect, hot: CGFloat, words: String? = nil) {
        let border = NSBezierPath(roundedRect: zone, xRadius: 14, yRadius: 14)
        Palette.amber.alpha(0.08 * hot).color.setFill()
        border.fill()
        border.setLineDash([6, 5], count: 2, phase: 0)
        border.lineWidth = 1.5
        Palette.cream.alpha(0.38).mix(Palette.amber, hot).color.setStroke()
        border.stroke()
        guard words == nil else { return }
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        drawCentered(facts.hasClasses ? "Your timetable" : "Drop your timetable here", font, Palette.cream.color,
                     NSRect(x: zone.minX, y: zone.maxY - 27, width: zone.width, height: 20), alpha: 0.75)
    }

    /// Someone holds a file over the area.
    private func drawOpen(_ zone: NSRect) {
        drawZone(zone, hot: 1, words: "")
        drawSymbol("square.and.arrow.down", Palette.amber.color, size: 30, at: NSPoint(x: zone.midX, y: zone.midY - 18))
        drawCentered("Drop your timetable here", NSFont.systemFont(ofSize: 15, weight: .semibold), Palette.cream.color,
                     NSRect(x: zone.minX, y: zone.midY + 12, width: zone.width, height: 24))
    }

    private func drawReading(_ name: String, _ zone: NSRect) {
        drawZone(zone, hot: 1, words: "")
        let ring = NSBezierPath()
        let from = clock * 300
        ring.appendArc(withCenter: NSPoint(x: zone.midX, y: zone.midY - 16), radius: 11, startAngle: from, endAngle: from + 260)
        ring.lineWidth = 2.5
        ring.lineCapStyle = .round
        Palette.amber.color.setStroke()
        ring.stroke()
        let font = NSFont.systemFont(ofSize: 14, weight: .medium)
        let words = "Reading \(name)…"
        drawText(words, font, Palette.cream.color, x: max(zone.minX + 16, zone.midX - measure(words, font).width / 2), y: zone.midY + 12, width: zone.width - 32)
    }

    /// The classes a file had. No second animation: the news is the names.
    private func drawFound(_ zone: NSRect) {
        let border = NSBezierPath(roundedRect: zone, xRadius: 14, yRadius: 14)
        Palette.amber.alpha(0.08).color.setFill()
        border.fill()
        border.lineWidth = 2
        Palette.amber.color.setStroke()
        border.stroke()
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold), gap: CGFloat = 8
        func chip(_ name: String) -> CGFloat { min(150, ceil(measure(name, font).width)) + 24 }
        var rows: [[String]] = [[]], used: CGFloat = 0
        for (i, name) in facts.classes.enumerated() {
            // The third row is the last, and keeps room to say how many are left.
            if used + chip(name) > zone.width - 40 - (rows.count == 3 ? 90 : 0) {
                if rows.count == 3 { rows[2].append("\(facts.classes.count - i) more"); break }
                rows.append([])
                used = 0
            }
            rows[rows.count - 1].append(name)
            used += chip(name) + gap
        }
        let height = 38 + 18 + CGFloat(rows.count) * 28 + CGFloat(rows.count - 1) * gap
        var y = zone.midY - height / 2
        drawCheck(NSRect(x: zone.midX - 19, y: y, width: 38, height: 38), amount: 1)
        y += 38 + 18
        for row in rows {
            var x = zone.midX - (row.map(chip).reduce(0, +) + gap * CGFloat(row.count - 1)) / 2
            for name in row {
                let rect = NSRect(x: x, y: y, width: chip(name), height: 28)
                Palette.amber.color.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
                drawText(name, font, Palette.nightInk.color, x: rect.minX + 12, y: rect.minY + 6, width: rect.width - 23)
                x += rect.width + gap
            }
            y += 28 + gap
        }
    }

    private func drawTimetableShot(_ rect: NSRect) {
        drawCard(rect, fill: Palette.cream.color, radius: 9)
        let days = ["M", "T", "W", "T", "F"], font = NSFont.systemFont(ofSize: 9, weight: .semibold)
        let left = rect.minX + 10, col = (rect.width - 20) / 5
        for (i, day) in days.enumerated() {
            drawCentered(day, font, Palette.muted.color, NSRect(x: left + CGFloat(i) * col, y: rect.minY + 9, width: col, height: 12))
        }
        for r in 0..<4 {
            Palette.ink.alpha(0.10).color.setFill()
            NSRect(x: left, y: rect.minY + 26 + CGFloat(r) * 27, width: rect.width - 20, height: 1).fill()
        }
        for lecture in Self.week {
            Palette.amber.alpha(0.9).color.setFill()
            NSBezierPath(roundedRect: NSRect(x: left + CGFloat(lecture.day) * col + 2, y: rect.minY + 31 + CGFloat(lecture.row) * 27, width: col - 4, height: 18),
                         xRadius: 3, yRadius: 3).fill()
        }
    }

    private func drawICS(_ rect: NSRect) {
        drawDoc(rect)
        drawCentered(".ics", NSFont.systemFont(ofSize: 16, weight: .semibold), Palette.ink.color,
                     NSRect(x: rect.minX, y: rect.midY + 4, width: rect.width, height: 22))
    }

    private static let week: [(day: Int, row: Int, code: String, room: String)] = [
        (0, 1, "CS110", "Bell 114"), (1, 0, "PHYS110", "Sci 102"), (2, 1, "CS110", "Bell 114"),
        (3, 2, "MATH101", "Hall 1130"), (4, 1, "CS110", "Bell 114"),
    ]

    private func drawWeek(_ zone: NSRect, _ t: CGFloat) {
        let left = zone.minX + 52, top = zone.minY + 9, col = (zone.maxX - 10 - left) / 5, rowH: CGFloat = 55
        // Once Lectern asks, only the class it asks about stays bright.
        let rest = 1 - 0.62 * easeOut(span(t, 0.74, 0.84))
        let dayFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        for (i, day) in ["Mon", "Tue", "Wed", "Thu", "Fri"].enumerated() {
            drawCentered(day, dayFont, Palette.cream.color, NSRect(x: left + CGFloat(i) * col, y: top, width: col, height: 16), alpha: 0.8 * rest)
        }
        for (r, time) in ["10:00", "12:00", "14:00"].enumerated() {
            let y = top + 20 + CGFloat(r) * rowH
            Palette.cream.alpha(0.10).color.setFill()
            NSRect(x: left, y: y, width: col * 5, height: 1).fill()
            drawText(time, NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), Palette.cream.color, x: zone.minX + 12, y: y + 20, alpha: 0.6 * rest)
        }
        for (i, lecture) in Self.week.enumerated() {
            let start = 0.46 + CGFloat(i) * 0.04
            let a = easeOutBack(span(t, start, start + 0.08))
            if a < 0.02 { continue }
            let asked = lecture.code == "MATH101"
            let rect = NSRect(x: left + CGFloat(lecture.day) * col + 4, y: top + 20 + CGFloat(lecture.row) * rowH + 7, width: col - 8, height: 42)
            withAlpha(min(1, max(0, a)) * (asked ? 1 : rest)) {
                withScale(NSPoint(x: rect.midX, y: rect.midY), min(1.06, max(0.7, a))) {
                    Palette.amber.alpha(0.94).color.setFill()
                    let shape = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
                    shape.fill()
                    drawText(lecture.code, NSFont.systemFont(ofSize: 12, weight: .semibold), Palette.nightInk.color, x: rect.minX + 8, y: rect.minY + 5)
                    drawText(lecture.room, NSFont.systemFont(ofSize: 10.5, weight: .medium), Palette.nightInk.color, x: rect.minX + 8, y: rect.minY + 22, alpha: 0.75)
                    let ring = asked ? easeOut(span(t, 0.68, 0.76)) : 0
                    if ring > 0.01 {
                        Palette.cream.alpha(ring).color.setStroke()
                        shape.lineWidth = 2.5
                        shape.stroke()
                    }
                }
            }
        }
    }

    /// The reminder, with the app's own words.
    private func drawNotice(_ rect: NSRect) {
        drawCard(rect, fill: Palette.notice.color, radius: 14)
        drawText("Record the MATH101 lecture?", NSFont.systemFont(ofSize: 13, weight: .bold), Palette.ink.color, x: rect.minX + 16, y: rect.minY + 11)
        drawText("Started 14:00 in Hall 1130 · saved as “MATH101”", NSFont.systemFont(ofSize: 12), Palette.muted.color, x: rect.minX + 16, y: rect.minY + 30)
        let record = NSRect(x: rect.maxX - 14 - 92, y: rect.maxY - 10 - 26, width: 92, height: 26)
        drawButton("Not now", record.offsetBy(dx: -100, dy: 0), fill: Palette.ink.alpha(0.08), ink: Palette.ink)
        drawButton("Record", record, fill: Palette.red, ink: Palette.white)
    }

    private func drawButton(_ title: String, _ rect: NSRect, fill: RGB, ink: RGB) {
        fill.color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
        drawCentered(title, NSFont.systemFont(ofSize: 12.5, weight: .medium), ink.color, rect)
    }

    // MARK: record

    /// The clicks a first recording takes, in the real menu and with the real question, then the recording itself.
    private func drawRecord(_ t: CGFloat) {
        let mic = NSPoint(x: bounds.width - 176, y: 14)
        let menu = NSRect(x: bounds.width - 8 - 216, y: 31, width: 216, height: 160)
        let item = NSRect(x: menu.minX + 5, y: menu.minY + 5, width: menu.width - 10, height: 22)
        let ask = NSRect(x: (bounds.width - 276) / 2, y: 56, width: 276, height: 160)
        let allow = NSRect(x: ask.midX + 4, y: ask.maxY - 14 - 28, width: ask.width / 2 - 18, height: 28)

        let open = easeOut(span(t, 0.16, 0.19)) * (1 - span(t, 0.36, 0.39))
        let asking = easeOut(span(t, 0.38, 0.44)) * (1 - span(t, 0.58, 0.61))
        let going = easeOut(span(t, 0.60, 0.66))
        drawMenuBar(mic, open: open, going: going)

        let wave = easeOut(span(t, 0.62, 0.74))
        if wave > 0.01 { drawWave(alpha: wave, grow: span(t, 0.62, 0.92)) }
        let name = easeOut(span(t, 0.84, 0.94))
        if name > 0.01 {
            drawCentered("MATH101", NSFont.systemFont(ofSize: 15, weight: .medium), Palette.cream.color,
                         NSRect(x: 0, y: bounds.height * 0.52 + 50, width: bounds.width, height: 20), alpha: name)
        }
        if open > 0.01 { withAlpha(open) { self.drawMenu(menu, on: span(t, 0.29, 0.30) > 0 ? item : nil) } }
        if asking > 0.01 {
            withAlpha(asking) {
                withScale(NSPoint(x: ask.midX, y: ask.midY), lerp(0.94, 1, asking)) { self.drawQuestion(ask, allow: allow, pressed: t > 0.555) }
            }
        }

        // The pointer rests on what it clicked, then goes on to the next thing.
        let stops = [NSPoint(x: bounds.midX - 60, y: 205), NSPoint(x: mic.x, y: mic.y + 2),
                     NSPoint(x: item.minX + 74, y: item.midY + 1), NSPoint(x: allow.midX + 6, y: allow.midY + 2)]
        var at = lerpPt(stops[0], stops[1], easeInOut(span(t, 0.02, 0.14)))
        at = lerpPt(at, stops[2], easeInOut(span(t, 0.22, 0.31)))
        at = lerpPt(at, stops[3], easeInOut(span(t, 0.46, 0.54)))
        let shown = easeOut(span(t, 0, 0.03)) * (1 - span(t, 0.63, 0.69))
        guard shown > 0.01 else { return }
        var press: CGFloat = 0
        for (moment, spot) in [(0.15, stops[1]), (0.34, stops[2]), (0.555, stops[3])] as [(CGFloat, NSPoint)] {
            let u = span(t, moment, moment + 0.07)
            if u > 0, u < 1 { drawClick(at: spot, u) }
            press = max(press, sin(span(t, moment - 0.012, moment + 0.02) * .pi))
        }
        withAlpha(shown) { self.drawPointer(at: at, press: press) }
    }

    /// The right end of the menu bar. Lectern's item grows to the left when it shows the time.
    private func drawMenuBar(_ mic: NSPoint, open: CGFloat, going: CGFloat) {
        let bar = NSRect(x: 0, y: 0, width: bounds.width, height: 28)
        Palette.menu.color.setFill()
        bar.fill()
        NSColor.white.withAlphaComponent(0.08).setFill()
        NSRect(x: 0, y: bar.maxY - 1, width: bar.width, height: 1).fill()
        let font = NSFont.systemFont(ofSize: 12.5, weight: .medium), quiet: CGFloat = 0.55
        let clockText = "Thu 14:00"
        drawText(clockText, font, Palette.cream.color, x: bar.maxX - 14 - measure(clockText, font).width, y: 6, alpha: quiet)
        for (symbol, x) in [("switch.2", 96), ("wifi", 121), ("battery.75percent", 149)] as [(String, CGFloat)] {
            drawSymbol(symbol, Palette.cream.color, size: 13, at: NSPoint(x: bar.maxX - x, y: 14), alpha: quiet)
        }
        if open > 0.01 {
            NSColor.white.withAlphaComponent(0.20 * open).setFill()
            NSBezierPath(roundedRect: NSRect(x: mic.x - 14, y: 3, width: 28, height: 21), xRadius: 5, yRadius: 5).fill()
        }
        if going < 0.99 { drawSymbol("mic", Palette.cream.color, size: 15, at: mic, weight: .medium, alpha: 1 - going) }
        guard going > 0.01 else { return }
        let since = max(progress * CGFloat(TourScene.seconds[TourScene.record]), clock) - 0.60 * CGFloat(TourScene.seconds[TourScene.record])
        let seconds = max(0, Int(since))
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        let time = String(format: "%02d:%02d", seconds / 60, seconds % 60)
        let x = mic.x + 9 - measure(time, timeFont).width
        drawText(time, timeFont, Palette.live.color, x: x, y: 6, alpha: going)
        let dot = NSRect(x: x - 20, y: 7, width: 14, height: 14)
        drawSymbol("record.circle.fill", Palette.live.color, size: 14, at: NSPoint(x: dot.midX, y: dot.midY), alpha: going)
        if going > 0.9 { drawPulse(around: dot) }
    }

    /// Lectern's menu as a Mac with a timetable has it. `on` is the item under the pointer.
    private func drawMenu(_ menu: NSRect, on: NSRect?) {
        drawCard(menu, fill: Palette.notice.color, radius: 8)
        let font = NSFont.systemFont(ofSize: 13), items: [(String, String)] = [
            ("●  Record", "⌘R"), ("Record system audio", ""), ("Record for class", "›"), ("One-off recording", ""), ("", ""),
            ("Open Lectern", ""), ("", ""), ("Quit", "⌘Q"),
        ]
        var y = menu.minY + 5
        for (title, key) in items {
            if title.isEmpty {
                Palette.ink.alpha(0.12).color.setFill()
                NSRect(x: menu.minX + 12, y: y + 4, width: menu.width - 24, height: 1).fill()
                y += 9
                continue
            }
            let row = NSRect(x: menu.minX + 5, y: y, width: menu.width - 10, height: 22)
            let lit = on == row
            if lit {
                Palette.blue.color.setFill()
                NSBezierPath(roundedRect: row, xRadius: 5, yRadius: 5).fill()
            }
            drawText(title, font, (lit ? Palette.white : Palette.ink).color, x: row.minX + 9, y: row.minY + 3)
            drawText(key, font, (lit ? Palette.white : Palette.muted).color, x: row.maxX - 9 - measure(key, font).width, y: row.minY + 3)
            y += 22
        }
    }

    /// The question macOS asks at the first recording.
    private func drawQuestion(_ rect: NSRect, allow: NSRect, pressed: Bool) {
        drawCard(rect, fill: Palette.notice.color, radius: 14)
        let tile = NSRect(x: rect.midX - 18, y: rect.minY + 16, width: 36, height: 36)
        Palette.bot.color.setFill()
        NSBezierPath(roundedRect: tile, xRadius: 9, yRadius: 9).fill()
        drawSymbol("mic.fill", Palette.amber.color, size: 18, at: NSPoint(x: tile.midX, y: tile.midY))
        let font = NSFont.systemFont(ofSize: 13, weight: .bold)
        for (i, line) in ["“Lectern” would like to access", "the microphone."].enumerated() {
            drawCentered(line, font, Palette.ink.color, NSRect(x: rect.minX, y: tile.maxY + 9 + CGFloat(i) * 17, width: rect.width, height: 17))
        }
        drawButton("Don't Allow", NSRect(x: rect.minX + 14, y: allow.minY, width: allow.width, height: allow.height), fill: Palette.ink.alpha(0.10), ink: Palette.ink)
        drawButton("Allow", allow, fill: Palette.ink.alpha(pressed ? 0.28 : 0.10), ink: Palette.ink)
    }

    private func drawPointer(at tip: NSPoint, press: CGFloat) {
        withScale(tip, 1.3 - 0.12 * press) {
            let p = NSBezierPath()
            p.move(to: tip)
            for (x, y) in [(0, 16.2), (3.7, 12.7), (6.1, 18.4), (8.6, 17.3), (6.2, 11.8), (11.3, 11.8)] as [(CGFloat, CGFloat)] {
                p.line(to: NSPoint(x: tip.x + x, y: tip.y + y))
            }
            p.close()
            p.lineJoinStyle = .round
            p.lineWidth = 2
            NSColor.white.setStroke()
            p.stroke()
            NSColor.black.setFill()
            p.fill()
        }
    }

    private func drawClick(at spot: NSPoint, _ u: CGFloat) {
        let r = 5 + 15 * easeOut(u)
        let ring = NSBezierPath(ovalIn: NSRect(x: spot.x - r, y: spot.y - r, width: 2 * r, height: 2 * r))
        ring.lineWidth = 2.5
        Palette.amber.alpha(1 - u).color.setStroke()
        ring.stroke()
    }

    private func drawWave(alpha: CGFloat, grow: CGFloat) {
        let n = 47
        let barW: CGFloat = 3.1
        let gap: CGFloat = 2.3
        let total = CGFloat(n) * barW + CGFloat(n - 1) * gap
        let x0 = (bounds.width - total) / 2
        let mid = bounds.height * 0.52
        let maxH: CGFloat = 78
        // Scroll a lecture-like trace slowly: speech bursts, short pauses, uneven peaks.
        let scroll = clock * 2.6
        for i in 0..<n {
            let appear = easeOut(span(grow, CGFloat(i) / CGFloat(n) * 0.28, 0.42 + CGFloat(i) / CGFloat(n) * 0.40))
            let sample = CGFloat(i) * 0.92 + scroll
            let level = lectureLevel(sample)
            let up = maxH * 0.52 * level * (0.78 + 0.28 * waveNoise(sample + 2.4))
            let down = maxH * 0.48 * level * (0.76 + 0.30 * waveNoise(sample + 8.1))
            let shown = max(0, appear)
            let top = max(1.6, up * shown)
            let bot = max(1.6, down * shown)
            let rect = NSRect(x: x0 + CGFloat(i) * (barW + gap), y: mid - top, width: barW, height: top + bot)
            Palette.amber.alpha(alpha * (0.72 + 0.28 * level)).color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.2, yRadius: 1.2).fill()
        }
    }

    /// A looping amplitude trace that reads as someone talking, not a drawn icon.
    private func lectureLevel(_ sample: CGFloat) -> CGFloat {
        let trace: [CGFloat] = [
            0.18, 0.74, 0.41, 0.93, 0.28, 0.62, 0.15, 0.08, 0.11, 0.49,
            0.86, 0.33, 0.71, 0.97, 0.38, 0.14, 0.25, 0.58, 0.19, 0.07,
            0.12, 0.44, 0.81, 0.29, 0.66, 0.91, 0.35, 0.17, 0.09, 0.53,
            0.78, 0.24, 0.88, 0.46, 0.13, 0.31, 0.69, 0.22, 0.10, 0.57,
            0.84, 0.39, 0.95, 0.27, 0.16, 0.48, 0.73, 0.21, 0.08, 0.36,
            0.64, 0.90, 0.32, 0.18, 0.55, 0.76, 0.26, 0.11, 0.43, 0.68,
        ]
        let n = CGFloat(trace.count)
        var x = sample.truncatingRemainder(dividingBy: n)
        if x < 0 { x += n }
        let i = Int(x)
        let f = x - CGFloat(i)
        let eased = f * f * (3 - 2 * f)
        let base = trace[i] + (trace[(i + 1) % trace.count] - trace[i]) * eased
        let grit = 0.78 + 0.22 * waveNoise(sample * 1.6)
        return min(1, max(0.06, base * grit))
    }

    private func waveNoise(_ x: CGFloat) -> CGFloat {
        let s = sin(x * 12.9898 + 78.233) * 43758.5453
        return s - floor(s)
    }

    // MARK: draft

    private func drawDraft(_ t: CGFloat) {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let place = facts.atNight ? "At night" : facts.draftHere ? "On this Mac" : "Transcribing"
        let width = ceil(measure(place, font).width) + 32
        let pill = NSRect(x: (bounds.width - width) / 2, y: 14, width: width, height: 28)
        Palette.cream.alpha(0.12).color.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 14, yRadius: 14).fill()
        drawCentered(place, font, Palette.cream.alpha(0.9).color, pill)

        // The recording lands where its transcript will be, and opens into it.
        let page = NSRect(x: (bounds.width - 440) / 2, y: 54, width: 440, height: 176)
        let drop = easeOutBack(span(t, 0, 0.26)), appear = easeOut(span(t, 0.34, 0.50))
        let file = NSRect(x: page.midX - 31, y: lerp(bounds.height + 10, page.midY - 40, drop), width: 62, height: 80)
        if appear < 0.99 { withAlpha(1 - appear) { self.drawRecording(file) } }

        if appear < 0.01 { return }
        let card = NSRect(x: lerp(file.minX, page.minX, appear), y: lerp(file.minY, page.minY, appear),
                          width: lerp(file.width, page.width, appear), height: lerp(file.height, page.height, appear))
        withAlpha(appear) {
            self.drawCard(card, fill: Palette.cream.color, radius: 12)
            let x = card.minX + 18, width = card.width - 36
            let next = self.drawTurn(card, x: x, y: card.minY + 16, width: width, speaker: "Speaker 1", time: "0:00",
                                     line: "Okay, last time we finished the epsilon-delta definition.",
                                     spoken: easeOut(span(t, 0.48, 0.66)))
            self.drawTurn(card, x: x, y: next + 14, width: width, speaker: "Speaker 2", time: "4:12",
                          line: "Does the squeeze theorem need both bounds?", spoken: easeOut(span(t, 0.66, 0.84)))
            self.drawPill(facts.atNight ? "Transcript" : "Draft", card, alpha: easeOut(span(t, 0.84, 0.98)))
        }
    }

    /// Who spoke, when, and what. Returns the bottom of it.
    @discardableResult
    private func drawTurn(_ card: NSRect, x: CGFloat, y: CGFloat, width: CGFloat, speaker: String, time: String, line: String, spoken: CGFloat) -> CGFloat {
        let lineY = y + 19
        guard spoken > 0 else { return lineY + 20 }
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        withAlpha(min(1, spoken * 2.2)) {
            drawText(speaker, NSFont.systemFont(ofSize: 12, weight: .semibold), Palette.ink.color, x: x, y: y)
            drawText(time, timeFont, Palette.muted.color, x: x + width - measure(time, timeFont).width, y: y + 1)
        }
        if !line.isEmpty { drawTyped(line, NSFont.systemFont(ofSize: 14), Palette.ink.color, x: x, y: lineY, width: width, amount: spoken) }
        return lineY + 20
    }

    // MARK: filed

    /// The timetable's class at that time lights up, and the draft goes into the folder with the same name.
    private func drawFiled(_ t: CGFloat) {
        let classes = [("PHYS110", "Tue 10:00"), ("MATH101", "Thu 14:00"), ("CS110", "Fri 12:00")]
        let width: CGFloat = 124, gap: CGFloat = 18, folderH: CGFloat = 84
        let x0 = (bounds.width - width * 3 - gap * 2) / 2, folderY = bounds.height - 18 - folderH
        let match = easeOut(span(t, 0.26, 0.40))
        for (i, (code, when)) in classes.enumerated() {
            let x = x0 + CGFloat(i) * (width + gap), a = easeOut(span(t, 0.02 + CGFloat(i) * 0.04, 0.18 + CGFloat(i) * 0.04))
            let cell = NSRect(x: x, y: 14, width: width, height: 38), lit = i == 1 ? match : 0
            withAlpha(a) {
                Palette.cream.alpha(0.12).mix(Palette.amber, lit).color.setFill()
                NSBezierPath(roundedRect: cell, xRadius: 8, yRadius: 8).fill()
                let ink = Palette.cream.alpha(i == 1 ? 1 : 0.6).mix(Palette.nightInk, lit).color
                drawText(when, NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), ink, x: cell.minX + 11, y: cell.minY + 4, alpha: 0.85)
                drawText(code, NSFont.systemFont(ofSize: 12, weight: .semibold), ink, x: cell.minX + 11, y: cell.minY + 18)
            }
            let rise = easeOutBack(span(t, 0.08 + CGFloat(i) * 0.05, 0.36 + CGFloat(i) * 0.05))
            let folder = NSRect(x: x, y: lerp(folderY + 20, folderY, max(0, min(1.15, rise))), width: width, height: folderH)
            let hot: CGFloat = i == 1 ? easeOut(span(t, 0.58, 0.82)) : 0
            drawFolder(folder, fill: Palette.folder.mix(Palette.folderOn, hot).color,
                       stroke: hot > 0.05 ? Palette.amber.alpha(hot).color : nil, alpha: min(1, max(0, rise)))
            drawCentered(code, NSFont.systemFont(ofSize: 12, weight: .semibold), Palette.cream.alpha(i == 1 ? 1 : 0.6).color,
                         NSRect(x: folder.minX, y: folder.maxY - 25, width: width, height: 18), alpha: min(1, max(0, rise)))
        }

        let target = NSRect(x: x0 + width + gap, y: folderY, width: width, height: folderH)
        let flight = easeInOut(span(t, 0.42, 0.78))
        let shown = (1 - span(t, 0.64, 0.80)) * easeOut(span(t, 0.14, 0.26))
        if shown > 0.02 {
            let center = lerpPt(NSPoint(x: bounds.midX, y: 108), NSPoint(x: target.midX, y: target.minY + 38), flight)
            withAlpha(shown) {
                withScale(center, lerp(1, 0.34, flight)) {
                    let card = NSRect(x: center.x - 140, y: center.y - 44, width: 280, height: 88)
                    self.drawCard(card, fill: Palette.cream.color, radius: 10)
                    let bold = NSFont.systemFont(ofSize: 12, weight: .semibold), time = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
                    drawText("Speaker 1", bold, Palette.ink.color, x: card.minX + 14, y: card.minY + 11)
                    drawText("Thu 14:00", time, Palette.muted.color, x: card.maxX - 14 - measure("Thu 14:00", time).width, y: card.minY + 12)
                    drawText("…the epsilon-delta definition.", NSFont.systemFont(ofSize: 13), Palette.ink.color, x: card.minX + 14, y: card.minY + 29)
                    drawText("Speaker 2", bold, Palette.ink.color, x: card.minX + 14, y: card.minY + 58)
                }
            }
        }
        let doc = easeOut(span(t, 0.70, 0.88))
        if doc > 0.01 {
            withAlpha(doc) { self.drawDoc(NSRect(x: target.midX - 14, y: target.minY + 18, width: 28, height: 37)) }
        }
        let check = easeOutBack(span(t, 0.80, 1))
        if check > 0.02 { drawCheck(NSRect(x: target.maxX - 16, y: target.minY + 2, width: 26, height: 26), amount: check) }
    }

    // MARK: overnight

    private func drawOvernight(_ t: CGFloat) {
        let chrome = facts.nightHere ? easeOut(span(t, 0.06, 0.26)) : 0
        if chrome > 0.01 {
            let font = NSFont.systemFont(ofSize: 12, weight: .medium), plugged = "Plugged in"
            drawSymbol("moon.fill", Palette.cream.color, size: 12, at: NSPoint(x: 44, y: 25), alpha: 0.8 * chrome)
            drawText("Overnight", font, Palette.cream.color, x: 56, y: 17, alpha: 0.8 * chrome)
            let plug = NSRect(x: bounds.width - 50, y: 16, width: 14, height: 17)
            drawPlug(plug, Palette.amber.alpha(chrome).color)
            drawText(plugged, font, Palette.cream.color, x: plug.minX - 8 - measure(plugged, font).width, y: 17, alpha: 0.8 * chrome)
        }
        let cardIn = easeOut(span(t, 0, 0.18))
        if cardIn < 0.01 { return }
        let card = NSRect(x: (bounds.width - 440) / 2, y: lerp(56, 48, cardIn), width: 440, height: 176)
        withAlpha(cardIn) {
            self.drawCard(card, fill: Palette.cream.color, radius: 12)
            let x = card.minX + 18, width = card.width - 36
            let next = self.drawTurn(card, x: x, y: card.minY + 16, width: width, speaker: "Speaker 1", time: "9:41", line: "", spoken: 1)
            self.drawCorrection(x: x, y: next - 20, t: t)
            let second = self.drawTurn(card, x: x, y: next + 14, width: width, speaker: "Speaker 2", time: "9:58", line: "", spoken: 1)
            // Kept from the draft, and marked.
            let font = NSFont.systemFont(ofSize: 14), kept = easeInOut(span(t, 0.58, 0.76)), mark = "[unclear] "
            drawText(mark, font, Palette.muted.color, x: x, y: second - 20, alpha: span(kept, 0.5, 1))
            drawText("Does this hold for both sides?", font, Palette.ink.mix(Palette.muted, kept).color, x: x + measure(mark, font).width * kept, y: second - 20)
            self.drawPill("Final", card, Palette.green.color, alpha: easeOut(span(t, 0.80, 0.96)))
        }
    }

    /// The draft misheard one word.
    private func drawCorrection(x: CGFloat, y: CGFloat, t: CGFloat) {
        let font = NSFont.systemFont(ofSize: 14), before = "The limit ", heard = "dozen", said = "doesn't"
        let swap = easeInOut(span(t, 0.40, 0.58)), strike = easeOut(span(t, 0.28, 0.42))
        drawText(before, font, Palette.ink.color, x: x, y: y)
        let wordX = x + measure(before, font).width, heardW = measure(heard, font).width, saidW = measure(said, font).width
        let height = measure(heard, font).height
        if swap < 0.98 {
            let wordY = y - 3 * swap
            drawText(heard, font, Palette.ink.color, x: wordX, y: wordY, alpha: 1 - swap)
            if strike > 0.01 {
                let line = NSBezierPath()
                line.move(to: NSPoint(x: wordX - 1, y: wordY + height * 0.56))
                line.line(to: NSPoint(x: wordX - 1 + (heardW + 2) * strike, y: wordY + height * 0.56))
                line.lineWidth = 1.6
                Palette.red.alpha(1 - swap).color.setStroke()
                line.stroke()
            }
        }
        if swap > 0.02 {
            let wordY = y + lerp(4, 0, swap)
            Palette.amber.alpha(0.42 * swap).color.setFill()
            NSBezierPath(roundedRect: NSRect(x: wordX - 3, y: wordY - 1, width: saidW + 6, height: height + 2), xRadius: 4, yRadius: 4).fill()
            drawText(said, font, Palette.ink.color, x: wordX, y: wordY, alpha: swap)
        }
        drawText(" exist at zero.", font, Palette.ink.color, x: wordX + lerp(heardW, saidW, swap), y: y)
    }

    // MARK: pieces

    private func drawPill(_ title: String, _ card: NSRect, _ color: NSColor = Palette.amber.color, alpha: CGFloat) {
        guard alpha > 0.01 else { return }
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let width = ceil(measure(title, font).width) + 20
        let rect = NSRect(x: card.maxX - 14 - width, y: card.maxY - 12 - 22, width: width, height: 22)
        withAlpha(alpha) {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 11, yRadius: 11).fill()
            drawCentered(title, font, Palette.nightInk.color, rect)
        }
    }

    private func drawCard(_ rect: NSRect, fill: NSColor, radius: CGFloat) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 16,   // down: a shadow doesn't follow the flipped view
                      color: NSColor.black.withAlphaComponent(0.28).cgColor)
        fill.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        ctx.restoreGState()
        Palette.ink.alpha(0.06).color.setStroke()
        let edge = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        edge.lineWidth = 1
        edge.stroke()
    }

    /// A sound file: the page of `drawDoc` with a piece of the lecture's trace on it.
    private func drawRecording(_ rect: NSRect) {
        drawDoc(rect, lines: false)
        Palette.amber.color.setFill()
        for i in 0..<7 {
            let half = max(2, rect.height * 0.27 * lectureLevel(CGFloat(i) * 0.92 + 11 + clock * 1.3))
            NSBezierPath(roundedRect: NSRect(x: rect.midX - 20 + CGFloat(i) * 6, y: rect.midY + 3 - half, width: 4, height: half * 2), xRadius: 2, yRadius: 2).fill()
        }
    }

    private func drawDoc(_ rect: NSRect, lines: Bool = true) {
        let fold = min(8, rect.width * 0.32)
        let p = NSBezierPath()
        p.move(to: NSPoint(x: rect.minX, y: rect.minY))
        p.line(to: NSPoint(x: rect.maxX - fold, y: rect.minY))
        p.line(to: NSPoint(x: rect.maxX, y: rect.minY + fold))
        p.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
        p.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        p.close()
        Palette.cream.color.setFill()
        p.fill()
        Palette.amber.alpha(0.9).color.setFill()
        NSBezierPath(rect: NSRect(x: rect.maxX - fold, y: rect.minY, width: fold, height: fold)).fill()
        Palette.ink.alpha(0.35).color.setFill()
        let lineY = rect.minY + fold + 6
        if lines, rect.height > 24 {
            for i in 0..<3 {
                let y = lineY + CGFloat(i) * 6
                if y > rect.maxY - 4 { break }
                NSRect(x: rect.minX + 4, y: y, width: rect.width - 8 - (i == 2 ? 6 : 0), height: 1.5).fill()
            }
        }
    }

    private func drawFolder(_ rect: NSRect, fill: NSColor, stroke: NSColor?, alpha: CGFloat) {
        withAlpha(alpha) {
            let tabH: CGFloat = 8
            fill.setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.minY, width: rect.width * 0.48, height: tabH + 8), xRadius: 4, yRadius: 4).fill()
            let body = NSRect(x: rect.minX, y: rect.minY + tabH, width: rect.width, height: rect.height - tabH)
            NSBezierPath(roundedRect: body, xRadius: 8, yRadius: 8).fill()
            if let stroke {
                stroke.setStroke()
                let edge = NSBezierPath(roundedRect: body, xRadius: 8, yRadius: 8)
                edge.lineWidth = 1.5
                edge.stroke()
            }
        }
    }

    private func drawCheck(_ rect: NSRect, amount: CGFloat) {
        let scale = lerp(0.55, 1, min(1.08, max(0, amount)))
        withAlpha(min(1, amount * 1.3)) {
            withScale(NSPoint(x: rect.midX, y: rect.midY), scale) {
                Palette.amber.color.setFill()
                NSBezierPath(ovalIn: rect).fill()
                let p = NSBezierPath()
                p.move(to: NSPoint(x: rect.minX + rect.width * 0.24, y: rect.minY + rect.height * 0.50))
                p.line(to: NSPoint(x: rect.minX + rect.width * 0.42, y: rect.minY + rect.height * 0.70))
                p.line(to: NSPoint(x: rect.minX + rect.width * 0.76, y: rect.minY + rect.height * 0.32))
                p.lineWidth = 2
                p.lineCapStyle = .round
                p.lineJoinStyle = .round
                Palette.nightInk.color.setStroke()
                p.stroke()
            }
        }
    }

    private func drawPulse(around rect: NSRect) {
        let frac = clock - floor(clock)
        let grow = 3 + frac * 9
        Palette.red.alpha((1 - frac) * 0.40).color.setStroke()
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: -grow, dy: -grow))
        ring.lineWidth = 1.2
        ring.stroke()
    }

    private func drawPlug(_ rect: NSRect, _ color: NSColor) {
        color.setFill()
        color.setStroke()
        // Two prongs on top, a body, and a short cord, so it doesn't read as a battery.
        let prongH = rect.height * 0.28
        NSBezierPath(roundedRect: NSRect(x: rect.minX + 2.5, y: rect.minY, width: 2, height: prongH), xRadius: 1, yRadius: 1).fill()
        NSBezierPath(roundedRect: NSRect(x: rect.maxX - 4.5, y: rect.minY, width: 2, height: prongH), xRadius: 1, yRadius: 1).fill()
        let body = NSRect(x: rect.minX, y: rect.minY + prongH - 1, width: rect.width, height: rect.height * 0.46)
        NSBezierPath(roundedRect: body, xRadius: 2.5, yRadius: 2.5).fill()
        let cord = NSBezierPath()
        cord.move(to: NSPoint(x: rect.midX, y: body.maxY))
        cord.line(to: NSPoint(x: rect.midX, y: rect.maxY))
        cord.lineWidth = 1.6
        cord.lineCapStyle = .round
        cord.stroke()
    }

    private func drawTyped(_ text: String, _ font: NSFont, _ color: NSColor, x: CGFloat, y: CGFloat, width: CGFloat, amount: CGFloat) {
        let amount = min(1, max(0, amount))
        if amount <= 0 { return }
        let size = measure(text, font)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: x, y: y - 1, width: max(1, min(width, size.width) * amount + 1), height: size.height + 4)).addClip()
        drawText(text, font, color, x: x, y: y, width: width)
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - dots

final class TourDots: NSView {
    var count = TourScene.count {
        didSet { if count != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } }
    }
    var index = 0 { didSet { needsDisplay = true } }
    var onPick: (Int) -> Void = { _ in }
    /// Setup uses the same dots as a stepper. The tour keeps them clickable.
    var interactive = true {
        didSet { if interactive != oldValue { window?.invalidateCursorRects(for: self) } }
    }
    private let gap: CGFloat = 8

    /// Room for the wide dot, and a margin to click in.
    override var intrinsicContentSize: NSSize {
        NSSize(width: 18 + CGFloat(max(0, count - 1)) * (6 + gap) + 16, height: 28)
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Step \(index + 1) of \(count)" }

    private func frames() -> [NSRect] {
        let widths: [CGFloat] = (0..<count).map { $0 == index ? 18 : 6 }
        let total = widths.reduce(0, +) + gap * CGFloat(max(0, count - 1))
        var x = (bounds.width - total) / 2
        return widths.map { w in
            defer { x += w + gap }
            return NSRect(x: x, y: (bounds.height - 6) / 2, width: w, height: 6)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, rect) in frames().enumerated() {
            (i == index ? NSColor.labelColor : NSColor.tertiaryLabelColor).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard interactive else { return }
        let p = convert(event.locationInWindow, from: nil)
        for (i, rect) in frames().enumerated() where rect.insetBy(dx: -8, dy: -12).contains(p) {
            onPick(i)
            return
        }
    }

    override func resetCursorRects() {
        if interactive { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

// MARK: - drawing

private struct RGB {
    var r, g, b, a: CGFloat
    init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }
    var color: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    func alpha(_ value: CGFloat) -> RGB { RGB(r, g, b, a * value) }
    func mix(_ other: RGB, _ t: CGFloat) -> RGB {
        let t = min(1, max(0, t))
        return RGB(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t, a + (other.a - a) * t)
    }
}

private enum Palette {
    static let top = RGB(0.149, 0.196, 0.290)
    static let bot = RGB(0.078, 0.102, 0.153)
    static let topNight = RGB(0.055, 0.070, 0.100)
    static let botNight = RGB(0.030, 0.038, 0.055)
    static let amber = RGB(0.949, 0.639, 0.227)
    static let cream = RGB(0.984, 0.965, 0.925)
    static let notice = RGB(0.965, 0.966, 0.972)
    static let ink = RGB(0.145, 0.145, 0.165)
    static let nightInk = RGB(0.110, 0.125, 0.165)
    static let muted = RGB(0.42, 0.40, 0.38)
    static let white = RGB(1, 1, 1)
    static let red = RGB(0.855, 0.220, 0.200)
    static let green = RGB(0.420, 0.780, 0.490)
    static let live = RGB(1, 0.271, 0.227)      // systemRed as a dark menu bar shows it
    static let blue = RGB(0.110, 0.440, 0.930)  // a menu's highlight
    static let folder = RGB(0.20, 0.26, 0.36)
    static let folderOn = RGB(0.29, 0.37, 0.52)
    static let menu = RGB(0, 0, 0, 0.28)
}

/// Tour Palette amber, the same colour the walkthrough and the shipped icon use.
let lecternAmber = Palette.amber.color
/// Dark ink the tour draws on amber fills, so labels stay readable in light and dark mode.
let lecternAmberInk = Palette.ink.color

private func span(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
    let d = b - a
    if d <= 0 { return t >= b ? 1 : 0 }
    return min(1, max(0, (t - a) / d))
}

private func easeOut(_ t: CGFloat) -> CGFloat {
    let x = min(1, max(0, t))
    return 1 - (1 - x) * (1 - x) * (1 - x)
}

private func easeInOut(_ t: CGFloat) -> CGFloat {
    let x = min(1, max(0, t))
    return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
}

private func easeOutBack(_ t: CGFloat) -> CGFloat {
    let x = min(1, max(0, t))
    let c = 1.70158
    let u = x - 1
    return 1 + u * u * ((c + 1) * u + c)
}

private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

private func lerpPt(_ a: NSPoint, _ b: NSPoint, _ t: CGFloat) -> NSPoint {
    NSPoint(x: lerp(a.x, b.x, t), y: lerp(a.y, b.y, t))
}

private func measure(_ text: String, _ font: NSFont) -> NSSize {
    (text as NSString).size(withAttributes: [.font: font])
}

@discardableResult
private func drawText(_ text: String, _ font: NSFont, _ color: NSColor, x: CGFloat, y: CGFloat, width: CGFloat = 800, alpha: CGFloat = 1) -> NSSize {
    let size = measure(text, font)
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color.withAlphaComponent(color.alphaComponent * alpha),
        .paragraphStyle: style,
    ]
    (text as NSString).draw(with: NSRect(x: x, y: y, width: width, height: ceil(size.height) + 2),
                            options: [.usesLineFragmentOrigin], attributes: attrs)
    return size
}

private func drawCentered(_ text: String, _ font: NSFont, _ color: NSColor, _ rect: NSRect, alpha: CGFloat = 1) {
    let size = measure(text, font)
    drawText(text, font, color, x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, alpha: alpha)
}

private func withAlpha(_ alpha: CGFloat, _ draw: () -> Void) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { draw(); return }
    ctx.saveGState()
    ctx.setAlpha(alpha)
    draw()
    ctx.restoreGState()
}

private func withRotation(_ center: NSPoint, _ degrees: CGFloat, _ draw: () -> Void) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { draw(); return }
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: degrees * .pi / 180)
    ctx.translateBy(x: -center.x, y: -center.y)
    draw()
    ctx.restoreGState()
}

/// An SF Symbol in one colour, around a point.
private func drawSymbol(_ name: String, _ color: NSColor, size: CGFloat, at center: NSPoint, weight: NSFont.Weight = .regular, alpha: CGFloat = 1) {
    let look = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color]))
    guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return }
    let at = NSRect(x: center.x - image.size.width / 2, y: center.y - image.size.height / 2, width: image.size.width, height: image.size.height)
    image.draw(in: at, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
}

private func withScale(_ center: NSPoint, _ scale: CGFloat, _ draw: () -> Void) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { draw(); return }
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: -center.x, y: -center.y)
    draw()
    ctx.restoreGState()
}

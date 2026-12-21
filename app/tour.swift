// The first launch, before Set up…. Short scenes of how a timetable gets in and how a recording
// becomes a transcript: the screenshot or .ics, the menu-bar reminder, the draft, sorting into a
// class, the overnight pass. The picture is drawn, not a stack of fading icons, so a frame can be
// seeked for the self-test. Colours are the icon's, not the system appearance, so the stage reads
// the same in light and dark mode.
import Cocoa

enum TourScene {
    static let schedule = 0, record = 1, draft = 2, filed = 3, overnight = 4
    static let count = 5
}

struct TourCopy {
    var title: String
    var detail: String
    var picture: String
}

func tourCopy(_ scene: Int) -> TourCopy {
    switch scene {
    case TourScene.schedule:
        return TourCopy(
            title: "Add your timetable",
            detail: "Drop a screenshot of the course timetable, or an .ics download. Lectern reads the classes it knows. Click a cell to correct it.",
            picture: "A timetable screenshot and an .ics file dropping in, then the week of classes.")
    case TourScene.draft:
        return TourCopy(
            title: "A draft, in about a minute",
            detail: "An hour of lecture comes back in about a minute and a half, with who spoke. It runs on this Mac. The audio is not uploaded.",
            picture: "A transcript draft. The instructor and a student each have a line.")
    case TourScene.filed:
        return TourCopy(
            title: "Sorted into the class",
            detail: "Lectern files it under the course, using your calendar and each class's word list. A lecture it isn't sure of stays unsorted.",
            picture: "The transcript filed in Calculus, beside Physics and Praxis.")
    case TourScene.overnight:
        return TourCopy(
            title: "A second pass overnight",
            detail: "Overnight, while plugged in, the accurate pass rereads the draft. Unsure stretches keep the draft wording and are marked unclear.",
            picture: "The same transcript after the overnight pass. Toolman has been corrected to Toulmin.")
    default:
        return TourCopy(
            title: "Record from the menu bar",
            detail: "When a class on your calendar starts, Lectern can ask you to record it. Record for class names the file. Leave the lid open: closing it turns the microphone off.",
            picture: "Recording Calculus from the menu bar. The waveform is moving.")
    }
}

// MARK: - stage

final class TourStage: NSView {
    private(set) var scene = TourScene.schedule
    private var progress: CGFloat = 0
    private var clock: CGFloat = 0
    private var started: CFTimeInterval = 0
    private var timer: Timer?
    var picture = ""

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 252) }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { picture }

    func play(scene: Int) {
        self.scene = scene
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            seek(scene: scene, to: 1)
            return
        }
        stop()
        progress = 0
        clock = 0
        started = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 1.0 / 120.0
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        needsDisplay = true
    }

    /// A still, for the self-test and for reduced motion. `clock` is a waveform phase that looks occupied.
    func seek(scene: Int, to progress: CGFloat, clock: CGFloat = 0.15) {
        stop()
        self.scene = scene
        self.progress = min(1, max(0, progress))
        self.clock = clock
        needsDisplay = true
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    override func removeFromSuperview() {
        stop()
        super.removeFromSuperview()
    }

    private func tick() {
        let elapsed = CACurrentMediaTime() - started
        clock = CGFloat(elapsed)
        let length: Double = scene == TourScene.record ? 3.6 : (scene == TourScene.overnight || scene == TourScene.schedule ? 3.5 : 2.9)
        progress = min(1, CGFloat(elapsed / length))
        needsDisplay = true
        // Recording keeps the waveform moving while the caption is read. The other scenes finish and hold.
        if progress >= 1 && scene != TourScene.record { stop() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2, bounds.height > 2 else { return }
        let night: CGFloat = scene == TourScene.overnight ? easeOut(span(progress, 0, 0.30)) : 0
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

    /// A screenshot and an .ics fall into the drop area, then the week they describe appears.
    private func drawSchedule(_ t: CGFloat) {
        let zone = NSRect(x: 36, y: 28, width: bounds.width - 72, height: bounds.height - 48)
        let files = 1 - easeInOut(span(t, 0.52, 0.66))
        let grid = easeOut(span(t, 0.66, 0.80))
        if files > 0.02 {
            let hot = easeOut(span(t, 0.40, 0.52))
            withAlpha(files) {
                let border = NSBezierPath(roundedRect: zone, xRadius: 14, yRadius: 14)
                border.setLineDash([5, 4], count: 2, phase: 0)
                border.lineWidth = 1.5
                (hot > 0.4 ? Palette.amber.color : Palette.cream.alpha(0.35).color).setStroke()
                border.stroke()
                let label = "Drop a timetable here"
                let font = NSFont.systemFont(ofSize: 12, weight: .medium)
                let size = measure(label, font)
                drawText(label, font, Palette.cream.color, x: zone.midX - size.width / 2, y: zone.maxY - 28, alpha: 0.7)
            }
            let shotFall = easeInOut(span(t, 0.02, 0.36))
            let icsFall = easeInOut(span(t, 0.10, 0.44))
            let shot = NSRect(x: zone.midX - 168, y: lerp(-120, zone.minY + 42, shotFall), width: 156, height: 118)
            let ics = NSRect(x: zone.midX + 28, y: lerp(-130, zone.minY + 50, icsFall), width: 72, height: 92)
            withAlpha(files) {
                self.drawTimetableShot(shot)
                self.drawICS(ics)
            }
        }
        if grid > 0.02 {
            withAlpha(grid) { self.drawWeek(t) }
        }
    }

    private func drawTimetableShot(_ rect: NSRect) {
        drawCard(rect, fill: Palette.cream.color, radius: 10)
        drawText("Screenshot", NSFont.systemFont(ofSize: 10, weight: .semibold), Palette.muted.color, x: rect.minX + 10, y: rect.minY + 8)
        let days = ["M", "T", "W", "T", "F"]
        let left = rect.minX + 10
        let top = rect.minY + 26
        let col = (rect.width - 20) / 5
        for (i, day) in days.enumerated() {
            drawText(day, NSFont.systemFont(ofSize: 9, weight: .semibold), Palette.muted.color, x: left + CGFloat(i) * col + 8, y: top)
        }
        let marks: [(Int, Int)] = [(0, 1), (1, 0), (2, 1), (3, 2), (4, 1)]
        for (day, row) in marks {
            let chip = NSRect(x: left + CGFloat(day) * col + 2, y: top + 18 + CGFloat(row) * 20, width: col - 4, height: 14)
            Palette.amber.alpha(0.85).color.setFill()
            NSBezierPath(roundedRect: chip, xRadius: 3, yRadius: 3).fill()
        }
    }

    private func drawICS(_ rect: NSRect) {
        drawDoc(rect)
        drawCentered("ics", NSFont.systemFont(ofSize: 13, weight: .semibold), Palette.ink.color,
                     NSRect(x: rect.minX, y: rect.midY + 6, width: rect.width, height: 18))
    }

    private func drawWeek(_ t: CGFloat) {
        let days = ["Mon", "Tue", "Wed", "Thu", "Fri"]
        let times = ["10:00", "12:00", "14:00"]
        let left: CGFloat = 58
        let top: CGFloat = 28
        let col = (bounds.width - left - 18) / 5
        let rowH: CGFloat = 58
        for (i, day) in days.enumerated() {
            let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            let size = measure(day, font)
            drawText(day, font, Palette.cream.color, x: left + CGFloat(i) * col + (col - size.width) / 2, y: top, alpha: 0.8)
        }
        for (r, time) in times.enumerated() {
            let y = top + 22 + CGFloat(r) * rowH
            drawText(time, NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), Palette.cream.color, x: 16, y: y + 16, alpha: 0.55)
            Palette.cream.alpha(0.08).color.setFill()
            NSRect(x: left, y: y + rowH - 1, width: col * 5, height: 1).fill()
        }
        let chips: [(Int, Int, String, String, CGFloat)] = [
            (1, 0, "MATH101", "tutorial", 0.78),
            (0, 1, "CS110", "lecture", 0.82),
            (2, 1, "CS110", "lecture", 0.86),
            (4, 1, "CS110", "lecture", 0.90),
            (3, 2, "MATH101", "lecture", 0.94),
        ]
        for (day, row, code, kind, start) in chips {
            let a = easeOutBack(span(t, start, start + 0.12))
            if a < 0.02 { continue }
            let y = top + 22 + CGFloat(row) * rowH
            let rect = NSRect(x: left + CGFloat(day) * col + 4, y: y + 6, width: col - 8, height: 40)
            withAlpha(min(1, a)) {
                withScale(NSPoint(x: rect.midX, y: rect.midY), min(1.06, max(0.7, a))) {
                    Palette.amber.alpha(0.92).color.setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
                    drawText(code, NSFont.systemFont(ofSize: 11, weight: .semibold), Palette.nightInk.color, x: rect.minX + 8, y: rect.minY + 6)
                    drawText(kind, NSFont.systemFont(ofSize: 10, weight: .medium), Palette.nightInk.color, x: rect.minX + 8, y: rect.minY + 21, alpha: 0.75)
                }
            }
        }
    }

    // MARK: record

    private func drawRecord(_ t: CGFloat) {
        drawMenuBar(t)
        drawBanner(t)
        let wave = easeOut(span(t, 0.64, 0.84))
        if wave > 0.01 { drawWave(alpha: wave, grow: span(t, 0.62, 1)) }
        let name = easeOut(span(t, 0.84, 0.98))
        if name > 0.01 {
            let font = NSFont.systemFont(ofSize: 15, weight: .medium)
            let size = measure("Calculus", font)
            drawText("Calculus", font, Palette.cream.color, x: (bounds.width - size.width) / 2, y: bounds.height * 0.52 + 50, alpha: name)
        }
    }

    private func drawMenuBar(_ t: CGFloat) {
        Palette.menu.color.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: bounds.width, height: 38)).fill()
        NSColor.white.withAlphaComponent(0.08).setFill()
        NSRect(x: 0, y: 37, width: bounds.width, height: 1).fill()

        let record = easeOut(span(t, 0.62, 0.78))
        let seconds = Int((span(t, 0.64, 1) * 42).rounded())
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        let time = String(format: "0:%02d", seconds)
        let timeW = measure(time, timeFont).width
        let timeX = bounds.width - 16 - timeW
        if record > 0.01 {
            drawText(time, timeFont, Palette.red.color, x: timeX, y: 11, alpha: record)
            let dot = NSRect(x: timeX - 22, y: 12, width: 14, height: 14)
            drawRecordDot(dot, alpha: record)
            if record > 0.85 { drawPulse(around: dot) }
        }
        let idle = 1 - span(t, 0.58, 0.74)
        if idle > 0.01 {
            drawMic(NSRect(x: bounds.width - 34, y: 10, width: 16, height: 18), Palette.cream.alpha(0.85 * idle).color)
        }
    }

    /// The real reminder, then it shrinks into the menu-bar dot as recording starts.
    private func drawBanner(_ t: CGFloat) {
        let bw: CGFloat = min(340, bounds.width - 48)
        let bh: CGFloat = 92
        let rest = NSRect(x: (bounds.width - bw) / 2, y: 54, width: bw, height: bh)
        let drop = easeOutBack(span(t, 0.06, 0.30))
        var center = NSPoint(x: rest.midX, y: rest.midY + lerp(-32, 0, drop))
        var alpha = easeOut(span(t, 0.06, 0.20))
        var scale: CGFloat = 1
        if span(t, 0.50, 0.76) > 0 {
            let leave = easeInOut(span(t, 0.50, 0.76))
            let dot = menuDotCenter()
            center = lerpPt(NSPoint(x: rest.midX, y: rest.midY), dot, leave)
            scale = lerp(1, 0.12, leave)
            alpha *= 1 - span(t, 0.60, 0.76)
        }
        if alpha <= 0.02 { return }
        let press = sin(span(t, 0.38, 0.50) * .pi)
        withAlpha(alpha) {
            withScale(center, scale) {
                self.drawNotice(rest, press: press)
            }
        }
    }

    private func menuDotCenter() -> NSPoint {
        let timeW = measure("0:42", NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)).width
        let timeX = bounds.width - 16 - timeW
        return NSPoint(x: timeX - 22 + 7, y: 19)
    }

    private func drawNotice(_ rect: NSRect, press: CGFloat) {
        drawCard(rect, fill: Palette.notice.color, radius: 14)
        drawText("Record the MATH101 lecture?", NSFont.systemFont(ofSize: 13, weight: .semibold), Palette.ink.color, x: rect.minX + 16, y: rect.minY + 12)
        drawText("Saved as “Calculus”", NSFont.systemFont(ofSize: 12, weight: .regular), Palette.muted.color, x: rect.minX + 16, y: rect.minY + 32)
        let record = NSRect(x: rect.maxX - 16 - 88, y: rect.maxY - 14 - 26, width: 88, height: 26)
        let skip = NSRect(x: record.minX - 8 - 88, y: record.minY, width: 88, height: 26)
        Palette.ink.alpha(0.06).color.setFill()
        NSBezierPath(roundedRect: skip, xRadius: 6, yRadius: 6).fill()
        drawCentered("Not now", NSFont.systemFont(ofSize: 12, weight: .medium), Palette.ink.color, skip)
        let buttonScale = 1 - 0.07 * press
        withScale(NSPoint(x: record.midX, y: record.midY), buttonScale) {
            Palette.red.color.setFill()
            NSBezierPath(roundedRect: record, xRadius: 6, yRadius: 6).fill()
            drawCentered("Record", NSFont.systemFont(ofSize: 12, weight: .semibold), .white, record)
        }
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
        let pill = NSRect(x: (bounds.width - 96) / 2, y: 16, width: 96, height: 28)
        Palette.cream.alpha(0.10).color.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 14, yRadius: 14).fill()
        drawCentered("Inbox", NSFont.systemFont(ofSize: 12, weight: .medium), Palette.cream.alpha(0.85).color, pill)

        let drop = easeOutBack(span(t, 0, 0.36))
        let fileAlpha = 1 - span(t, 0.30, 0.44)
        if fileAlpha > 0.02 && drop > 0 {
            let file = NSRect(x: pill.midX - 10, y: lerp(-28, pill.midY - 13, drop), width: 20, height: 26)
            withAlpha(fileAlpha) { self.drawDoc(file) }
        }

        let appear = easeOut(span(t, 0.32, 0.50))
        if appear < 0.01 { return }
        let card = NSRect(x: (bounds.width - min(420, bounds.width - 48)) / 2, y: lerp(64, 54, appear), width: min(420, bounds.width - 48), height: 176)
        withAlpha(appear) {
            self.drawCard(card, fill: Palette.cream.color, radius: 12)
            self.drawTranscript(card, t, correct: false)
            let badge = easeOut(span(t, 0.84, 0.98))
            if badge > 0.01 { self.drawPill("draft", card, alpha: badge) }
        }
    }

    /// The two turns from a real transcript. `correct` swaps Toolman for Toulmin on the overnight scene.
    private func drawTranscript(_ card: NSRect, _ t: CGFloat, correct: Bool) {
        let x = card.minX + 16
        let width = card.width - 32
        var y = card.minY + 14
        y = drawTurn(card, x: x, y: y, width: width, speaker: "Instructor", time: "0:00",
                     line: "Okay, last time we finished the epsilon-delta definition.",
                     spoken: correct ? 1 : easeOut(span(t, 0.48, 0.66)))
        if correct {
            y += 8
            drawCorrection(x: x, y: y, t: t)
        } else {
            _ = drawTurn(card, x: x, y: y + 10, width: width, speaker: "Student 1", time: "4:12",
                         line: "Does the squeeze theorem need both bounds?",
                         spoken: easeOut(span(t, 0.66, 0.84)))
        }
    }

    @discardableResult
    private func drawTurn(_ card: NSRect, x: CGFloat, y: CGFloat, width: CGFloat, speaker: String, time: String, line: String, spoken: CGFloat) -> CGFloat {
        if spoken <= 0 { return y + 36 }
        let speakerFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let bodyFont = NSFont.systemFont(ofSize: 13, weight: .regular)
        withAlpha(min(1, spoken * 2.2)) {
            drawText(speaker, speakerFont, Palette.ink.color, x: x, y: y)
            let timeW = measure(time, timeFont).width
            drawText(time, timeFont, Palette.muted.color, x: card.maxX - 16 - timeW, y: y + 1)
        }
        let lineY = y + 18
        drawTyped(line, bodyFont, Palette.ink.color, x: x, y: lineY, width: width, amount: spoken)
        return lineY + 20
    }

    // MARK: filed

    private func drawFiled(_ t: CGFloat) {
        let labelA = easeOut(span(t, 0.02, 0.18))
        if labelA > 0.01 {
            let font = NSFont.systemFont(ofSize: 11, weight: .medium)
            let s = measure("word list", font)
            drawText("word list", font, Palette.cream.color, x: (bounds.width - s.width) / 2, y: 14, alpha: 0.55 * labelA)
        }
        let words = ["epsilon-delta", "squeeze theorem", "limit"]
        let chipFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        var widths: [CGFloat] = []
        for w in words { widths.append(measure(w, chipFont).width + 16) }
        let gap: CGFloat = 8
        let total = widths.reduce(0, +) + gap * 2
        var x = (bounds.width - total) / 2
        for (i, w) in words.enumerated() {
            let a = easeOut(span(t, 0.06 + CGFloat(i) * 0.05, 0.24 + CGFloat(i) * 0.05))
            let rect = NSRect(x: x, y: lerp(28, 34, a), width: widths[i], height: 22)
            if a > 0.01 {
                withAlpha(a) {
                    Palette.cream.alpha(0.10).color.setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 11, yRadius: 11).fill()
                    drawCentered(w, chipFont, Palette.cream.color, rect)
                }
            }
            x += widths[i] + gap
        }

        let names = ["Physics", "Calculus", "Praxis"]
        let folderW: CGFloat = 116
        let folderH: CGFloat = 96
        let folderGap: CGFloat = 16
        let row = folderW * 3 + folderGap * 2
        let x0 = (bounds.width - row) / 2
        let yRest = bounds.height - 24 - folderH
        var folders: [NSRect] = []
        for i in 0..<3 {
            let a = easeOutBack(span(t, 0.08 + CGFloat(i) * 0.05, 0.36 + CGFloat(i) * 0.05))
            let rect = NSRect(x: x0 + CGFloat(i) * (folderW + folderGap), y: lerp(yRest + 20, yRest, max(0, min(1.15, a))), width: folderW, height: folderH)
            folders.append(NSRect(x: rect.minX, y: yRest, width: folderW, height: folderH))
            let hot: CGFloat = i == 1 ? easeOut(span(t, 0.55, 0.82)) : 0
            let fill = Palette.folder.mix(Palette.folderOn, hot)
            drawFolder(rect, fill: fill.color, stroke: hot > 0.05 ? Palette.amber.alpha(hot).color : nil, alpha: min(1, max(0, a)))
            let nameFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
            let nameW = measure(names[i], nameFont).width
            let nameColor = Palette.cream.alpha(i == 1 ? 0.95 : 0.45).color
            drawText(names[i], nameFont, nameColor, x: rect.midX - nameW / 2, y: rect.maxY - 22, alpha: min(1, max(0, a)))
        }

        guard folders.count == 3 else { return }
        let calculus = folders[1]
        let flight = easeInOut(span(t, 0.32, 0.76))
        let cardAlpha = (1 - span(t, 0.60, 0.80)) * easeOut(span(t, 0.22, 0.36))
        if cardAlpha > 0.02 {
            let start = NSPoint(x: bounds.midX, y: 118)
            let end = NSPoint(x: calculus.midX, y: calculus.minY + 46)
            let center = lerpPt(start, end, flight)
            let scale = lerp(1, 0.36, flight)
            withAlpha(cardAlpha) {
                withScale(center, scale) {
                    let card = NSRect(x: center.x - 132, y: center.y - 40, width: 264, height: 80)
                    self.drawCard(card, fill: Palette.cream.color, radius: 10)
                    drawText("Instructor", NSFont.systemFont(ofSize: 11, weight: .semibold), Palette.ink.color, x: card.minX + 12, y: card.minY + 10)
                    drawText("epsilon-delta definition…", NSFont.systemFont(ofSize: 12, weight: .regular), Palette.ink.color, x: card.minX + 12, y: card.minY + 28)
                    drawText("Student 1", NSFont.systemFont(ofSize: 11, weight: .semibold), Palette.ink.color, x: card.minX + 12, y: card.minY + 48)
                }
            }
        }
        let docA = easeOut(span(t, 0.68, 0.88))
        if docA > 0.01 {
            let doc = NSRect(x: calculus.midX - 16, y: calculus.minY + 22, width: 32, height: 42)
            withAlpha(docA) { self.drawDoc(doc) }
        }
        let check = easeOutBack(span(t, 0.78, 1))
        if check > 0.02 {
            let mark = NSRect(x: calculus.maxX - 16, y: calculus.minY + 8, width: 26, height: 26)
            drawCheck(mark, amount: check)
        }
    }

    // MARK: overnight

    private func drawOvernight(_ t: CGFloat) {
        let chrome = easeOut(span(t, 0.06, 0.26))
        if chrome > 0.01 {
            drawText("Overnight", NSFont.systemFont(ofSize: 12, weight: .medium), Palette.cream.color, x: 18, y: 16, alpha: 0.55 * chrome)
            let plug = NSRect(x: bounds.width - 34, y: 14, width: 16, height: 18)
            drawPlug(plug, Palette.amber.alpha(chrome).color)
            let caption = "Plugged in"
            let font = NSFont.systemFont(ofSize: 12, weight: .medium)
            let w = measure(caption, font).width
            drawText(caption, font, Palette.cream.color, x: plug.minX - 8 - w, y: 16, alpha: 0.8 * chrome)
        }
        let cardIn = easeOut(span(t, 0, 0.18))
        let card = NSRect(x: (bounds.width - min(420, bounds.width - 48)) / 2, y: lerp(56, 48, cardIn), width: min(420, bounds.width - 48), height: 168)
        if cardIn < 0.01 { return }
        withAlpha(cardIn) {
            self.drawCard(card, fill: Palette.cream.color, radius: 12)
            self.drawTranscript(card, t, correct: true)
            let badge = easeOut(span(t, 0.76, 0.94))
            if badge > 0.01 { self.drawPill("Accurate", card, alpha: badge) }
        }
    }

    private func drawCorrection(x: CGFloat, y: CGFloat, t: CGFloat) {
        let font = NSFont.systemFont(ofSize: 13, weight: .regular)
        let prefix = "We use the "
        let suffix = " model here."
        drawText(prefix, font, Palette.ink.color, x: x, y: y)
        let prefixW = measure(prefix, font).width
        let toolW = measure("Toolman", font).width
        let toulW = measure("Toulmin", font).width
        let wordW = max(toolW, toulW)
        let swap = easeInOut(span(t, 0.46, 0.72))
        let strike = easeOut(span(t, 0.34, 0.50))
        let wordX = x + prefixW
        if swap < 0.98 {
            let wordY = y + lerp(0, -3, swap)
            drawText("Toolman", font, Palette.ink.color, x: wordX, y: wordY, alpha: 1 - swap)
            if strike > 0.01 {
                Palette.red.alpha((1 - swap) * strike).color.setStroke()
                let line = NSBezierPath()
                let h = measure("Toolman", font).height
                line.move(to: NSPoint(x: wordX - 1, y: wordY + h * 0.55))
                line.line(to: NSPoint(x: wordX - 1 + toolW * strike, y: wordY + h * 0.55))
                line.lineWidth = 1.4
                line.stroke()
            }
        }
        if swap > 0.02 {
            let wordY = y + lerp(4, 0, swap)
            let h = measure("Toulmin", font).height
            Palette.amber.alpha(0.28 * swap).color.setFill()
            NSBezierPath(roundedRect: NSRect(x: wordX - 3, y: wordY - 1, width: toulW + 6, height: h + 2), xRadius: 3, yRadius: 3).fill()
            drawText("Toulmin", font, Palette.ink.color, x: wordX, y: wordY, alpha: swap)
        }
        drawText(suffix, font, Palette.ink.color, x: wordX + wordW, y: y)
    }

    // MARK: pieces

    private func drawPill(_ title: String, _ card: NSRect, alpha: CGFloat) {
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let s = measure(title, font)
        let rect = NSRect(x: card.maxX - 16 - s.width - 16, y: card.maxY - 14 - s.height - 6, width: s.width + 16, height: s.height + 6)
        Palette.amber.alpha(0.18 * alpha).color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        drawCentered(title, font, Palette.amber.color, rect, alpha: alpha)
    }

    private func drawCard(_ rect: NSRect, fill: NSColor, radius: CGFloat) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 8), blur: 16, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        fill.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        ctx.restoreGState()
        Palette.ink.alpha(0.06).color.setStroke()
        let edge = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        edge.lineWidth = 1
        edge.stroke()
    }

    private func drawDoc(_ rect: NSRect) {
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
        if rect.height > 24 {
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

    private func drawMic(_ rect: NSRect, _ color: NSColor) {
        color.setFill()
        let head = NSRect(x: rect.midX - 3.2, y: rect.minY + 1, width: 6.4, height: 9)
        NSBezierPath(roundedRect: head, xRadius: 3.2, yRadius: 3.2).fill()
        color.setStroke()
        let cradle = NSBezierPath(roundedRect: NSRect(x: rect.midX - 5.5, y: rect.minY + 4, width: 11, height: 11), xRadius: 5.5, yRadius: 5.5)
        cradle.lineWidth = 1.4
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: rect.minX - 2, y: rect.minY + 8, width: rect.width + 4, height: 12)).addClip()
        cradle.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let stem = NSBezierPath()
        stem.move(to: NSPoint(x: rect.midX, y: rect.minY + 14))
        stem.line(to: NSPoint(x: rect.midX, y: rect.maxY - 2.5))
        stem.move(to: NSPoint(x: rect.midX - 3.2, y: rect.maxY - 2.5))
        stem.line(to: NSPoint(x: rect.midX + 3.2, y: rect.maxY - 2.5))
        stem.lineWidth = 1.4
        stem.lineCapStyle = .round
        stem.stroke()
    }

    private func drawRecordDot(_ rect: NSRect, alpha: CGFloat) {
        Palette.red.alpha(alpha).color.setStroke()
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.6, dy: 0.6))
        ring.lineWidth = 1.3
        ring.stroke()
        Palette.red.alpha(alpha).color.setFill()
        NSBezierPath(ovalIn: rect.insetBy(dx: 3.4, dy: 3.4)).fill()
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
    var count = TourScene.count
    var index = 0 { didSet { needsDisplay = true } }
    var onPick: (Int) -> Void = { _ in }
    /// Setup uses the same dots as a stepper. The tour keeps them clickable.
    var interactive = true
    private let gap: CGFloat = 8

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 28) }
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
    static let red = RGB(0.855, 0.220, 0.200)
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

private func withScale(_ center: NSPoint, _ scale: CGFloat, _ draw: () -> Void) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { draw(); return }
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: -center.x, y: -center.y)
    draw()
    ctx.restoreGState()
}

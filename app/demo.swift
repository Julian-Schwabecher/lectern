// Films the real window for the demo videos (tools/demo). Only a test copy (`--uitest-ui --script`) does this: the window
// is drawn by macOS as on any screen, with its glass, but 30,000 points away from every screen. An app may take pictures
// of its own windows, so this needs no permission and nothing else on the Mac can get into the film.
import Cocoa
import AVFoundation
import ObjectiveC

/// One take: a ProRes film with the window's own round corners, and a list of where the pointer went and when.
/// The pointer, the camera and the captions are put in afterwards by tools/demo/compose.swift.
final class Film {
    static var rolling: Film?
    /// What the film calls the microphone. The real name can have a person's name in it.
    static let microphone = uitestClicking ? env["FILM_MICROPHONE"] : nil
    private static let far = NSPoint(x: -30_000, y: -30_000)

    private let window: NSWindow, name: String, out: URL
    /// What the window's own timer does every second while it is open.
    private let second: () -> Void
    private let queue = DispatchQueue(label: "lectern.film", qos: .userInitiated)
    private let writing = DispatchQueue(label: "lectern.film.writing", qos: .userInitiated), waiting = DispatchSemaphore(value: 4)
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private var taking = 0.0
    private var timer: DispatchSourceTimer?, keepers: [Timer] = []
    private var writer: AVAssetWriter?, input: AVAssetWriterInput?, adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private let number: Int
    private var began = 0.0, frames = 0, dropped = 0
    private var events: [[String: Any]] = []

    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    /// The SDK no longer lists it. ScreenCaptureKit, which it points to, asks for permission even for one's own windows.
    private static let capture: Capture? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
        .map { unsafeBitCast($0, to: Capture.self) }

    init(_ window: NSWindow, name: String, size: NSSize, dark: Bool, out: URL, second: @escaping () -> Void) {
        (self.window, self.name, self.out, self.second) = (window, name, out, second)
        Self.lookActive
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.appearance = nil
        window.contentView?.appearance = nil
        window.orderFrontRegardless()   // a test copy makes it see-through here
        window.setFrame(NSRect(origin: Self.far, size: size), display: true)
        number = window.windowNumber
        sharpen()
        show()
    }

    /// Four pixels to a point, twice what a screen has, so that a close view of the film is as sharp as the window itself.
    /// AppKit's own way of telling a window about its screen's pixels, with a number no screen has. Without it the film has two.
    private static let pixels = Double(env["FILM_PIXELS"] ?? "") ?? 4
    private func sharpen() {
        let set = NSSelectorFromString("_setWindowResolution:")
        guard Self.pixels > 2, let m = class_getInstanceMethod(NSWindow.self, set) else { return }
        unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, Double) -> Void).self)(window, set, Self.pixels)
        for view in uitestViews(window.contentView?.superview) {   // what was drawn before is drawn again
            view.viewDidChangeBackingProperties()
            view.needsDisplay = true
        }
    }

    /// A window that is not in front has grey buttons. This one is the subject of the film. And AppKit would keep a
    /// corner of it on the screen.
    private static let lookActive: Void = {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        for name in ["_hasActiveAppearance", "_hasActiveAppearanceIgnoringKeyFocus", "_hasKeyAppearance", "hasKeyAppearance",
                     "_hasMainAppearance", "hasMainAppearance", "isKeyWindow", "isMainWindow"] {
            if let m = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) { method_setImplementation(m, imp_implementationWithBlock(yes)) }
        }
        if pixels > 2 {
            let count = CGFloat(pixels), many: @convention(block) (AnyObject) -> CGFloat = { (_: AnyObject) -> CGFloat in return count }
            for kind in [NSWindow.self, NSScreen.self, NSView.self] as [AnyClass] {
                for name in ["backingScaleFactor", "_backingScaleFactorForDrawing"] {
                    if let m = class_getInstanceMethod(kind, NSSelectorFromString(name)) { method_setImplementation(m, imp_implementationWithBlock(many)) }
                }
            }
        }
        let anywhere: @convention(block) (AnyObject, NSRect, NSScreen?) -> NSRect = { _, frame, _ in frame }
        if let m = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.constrainFrameRect(_:to:))) { method_setImplementation(m, imp_implementationWithBlock(anywhere)) }
    }()

    /// Opaque only while it is far from every screen.
    private var away: Bool { !NSScreen.screens.contains { $0.frame.intersects(window.frame) } }
    private func show() { window.alphaValue = away ? 1 : 0 }

    private func picture() -> CGImage? {
        // 8: this window alone. 1 | 8: without its shadow, at full resolution.
        Self.capture?(.null, 8, UInt32(number), 1 | 8)?.takeRetainedValue()
    }

    func roll() -> String? {
        guard away else { return "the window would be on the screen, at \(window.frame)" }
        guard let first = picture() else { return "macOS gave no picture of the window" }
        let url = out.appendingPathComponent("\(name).mov"), (w, h) = (first.width, first.height)
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return "\(url.path) cannot be written" }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes4444, AVVideoWidthKey: w, AVVideoHeightKey: h])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        guard writer.startWriting() else { return writer.error?.localizedDescription ?? "the film did not start" }
        writer.startSession(atSourceTime: .zero)
        (self.writer, self.input, self.adaptor) = (writer, input, adaptor)
        began = CACurrentMediaTime()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(1))
        timer.setEventHandler { [unowned self] in frame(w, h) }
        timer.resume()
        self.timer = timer
        // Whatever orders the window front makes it see-through again.
        keepers = [Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.show() },
                   Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.second() }]
        keepers.forEach { RunLoop.main.add($0, forMode: .common) }
        return nil
    }

    /// One picture is taken while the ones before it are still being written.
    private func frame(_ w: Int, _ h: Int) {
        let t = CACurrentMediaTime() - began
        guard waiting.wait(timeout: .now()) == .success else { dropped += 1; return }
        guard let image = picture() else { waiting.signal(); dropped += 1; return }
        taking += CACurrentMediaTime() - began - t
        writing.async { [self] in
            defer { waiting.signal() }
            var made: CVPixelBuffer?
            guard let input, input.isReadyForMoreMediaData, let adaptor, let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made else { dropped += 1; return }
            // In bands, one for each core, because a picture has 14 million points. Not with Core Image: at this size it sometimes
            // put smaller copies of the window into the picture (macOS 27.3).
            CVPixelBufferLockBaseAddress(buffer, [])
            let row = CVPixelBufferGetBytesPerRow(buffer), bands = 8, start = CVPixelBufferGetBaseAddress(buffer)!
            DispatchQueue.concurrentPerform(iterations: bands) { n in
                let top = h * n / bands, high = h * (n + 1) / bands - top
                guard let band = CGContext(data: start + top * row, width: w, height: high, bitsPerComponent: 8, bytesPerRow: row, space: Self.sRGB,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
                band.setBlendMode(.copy)
                band.interpolationQuality = .none
                band.draw(image, in: CGRect(x: 0, y: top + high - h, width: w, height: h))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            if adaptor.append(buffer, withPresentationTime: CMTime(seconds: t, preferredTimescale: 6000)) { frames += 1 } else { dropped += 1 }
        }
    }

    /// Something for the edit: a click, a key, the start of a part. `box` is in the window, in points from its top left.
    func note(_ kind: String, _ text: String, box: NSRect? = nil, in later: Double = 0) {
        var event: [String: Any] = ["t": CACurrentMediaTime() - began + later, "kind": kind, "text": text]
        if let box { event["box"] = [box.minX, window.frame.height - box.maxY, box.width, box.height] }
        events.append(event)
    }

    func cut() -> (String, String?) {
        keepers.forEach { $0.invalidate() }
        timer?.cancel()
        queue.sync {}
        writing.sync {}
        let length = CACurrentMediaTime() - began
        window.alphaValue = 0
        input?.markAsFinished()
        var done = false
        writer?.finishWriting { done = true }
        while !done { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        writeJSON(["name": name, "seconds": length, "frames": frames, "dropped": dropped, "taking": taking / Double(max(1, frames)), "events": events,
                   "size": [window.frame.width, window.frame.height]], to: out.appendingPathComponent("\(name).json"))
        let said = String(format: "%.1f s, %d frames, %d dropped", length, frames, dropped)
        return (said, writer?.status == .completed ? nil : writer?.error?.localizedDescription ?? "the film was not finished")
    }
}

/// What the live card says in the middle of a lecture. A film cannot wait 40 minutes for it.
private struct Staged: Decodable {
    var offset = 0.0, drafted = 0.0
    var words = "", source = ""
    var marks: [Mark] = []
    /// Whether these are all the marks: the ones made in the film are among them, at the time they had then.
    var all = false
    struct Mark: Decodable { let t: Double; let label: String }
}
private var unstaged: (() -> LiveClass)?

/// The steps only a film has. nil: not one of them.
///   film NAME = 1200x760 [dark]     starts a take
///   cut                             ends it
///   part NAME                       names the moment, for the edit
///   aim TEXT                        the pointer goes to this button, field, row or word, and presses 0.7 s later
///   move TEXT                       the pointer goes there and presses nothing
///   keys TEXT                       types into the search field
///   glide 400 2                     scrolls the open transcript by so many points in so many seconds
///   seek 41.5                       plays the open lecture from there, as a click on a word does
///   stage FILE, stage off           shows the recording as if it had run for longer
func filmStep(_ cmd: String, _ arg: String, status: StatusWindow, out: URL) -> (String, String?)? {
    let window = status.window
    func spin(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    var views: [NSView] { uitestViews(window.contentView?.superview) }
    var reader: TranscriptTextView? { views.lazy.compactMap { $0 as? TranscriptTextView }.first }
    switch cmd {
    case "film":
        let parts = arg.components(separatedBy: " = "), look = (parts.last ?? "").split(separator: " ")
        let size = (look.first ?? "").split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2, size.count == 2, Film.rolling == nil else { return ("", "film needs NAME = WIDTHxHEIGHT, after a cut") }
        let film = Film(window, name: parts[0], size: NSSize(width: size[0], height: size[1]), dark: look.contains("dark"), out: out, second: status.updateLive)
        spin(0.8)
        if let problem = film.roll() { return ("", problem) }
        Film.rolling = film
        return ("", nil)
    case "cut":
        guard let film = Film.rolling else { return ("", "nothing is being filmed") }
        Film.rolling = nil
        return film.cut()
    case "part":
        Film.rolling?.note("part", arg)
        return ("", nil)
    case "aim", "move":
        guard let box = filmBox(arg, in: views, reader: reader) else { return ("", "nothing on the window says \(arg)") }
        Film.rolling?.note(cmd == "aim" ? "click" : "move", arg, box: box, in: 0.7)
        spin(0.75)
        return ("\(box)", nil)
    case "keys":
        guard let field = views.lazy.compactMap({ $0 as? NSSearchField }).first else { return ("", "the window has no search field") }
        for end in arg.indices {
            Film.rolling?.note("key", String(arg[end]))
            guard status.uitestFind(String(arg[...end])) else { return ("", "the search field took no text") }
            spin(0.075)
        }
        return (field.stringValue, nil)
    case "glide":
        let n = arg.split(separator: " ").compactMap { Double($0) }
        guard n.count == 2, let scroll = reader?.enclosingScrollView else { return ("", "glide needs POINTS SECONDS and an open lecture") }
        let from = scroll.contentView.bounds.origin.y, start = CACurrentMediaTime()
        while true {
            let x = min(1, (CACurrentMediaTime() - start) / n[1])
            scroll.contentView.scroll(to: NSPoint(x: 0, y: from + n[0] * x * x * x * (x * (x * 6 - 15) + 10)))
            scroll.reflectScrolledClipView(scroll.contentView)
            if x == 1 { break }
            spin(1.0 / 120)
        }
        return ("", nil)
    case "seek":
        guard let reader, let t = Double(arg) else { return ("", "no lecture is open") }
        reader.onSeek?(t)
        return ("", nil)
    case "stage":
        if let real = unstaged { status.liveClass = real; unstaged = nil }
        guard arg != "off" else { return ("", nil) }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: arg)), let set = try? JSONDecoder().decode(Staged.self, from: data) else {
            return ("", "\(arg) cannot be read")
        }
        let real = status.liveClass
        unstaged = real
        status.liveClass = {
            var now = real()
            guard !now.source.isEmpty else { return now }
            now.source = set.source
            now.seconds += set.offset
            now.marks = set.marks.map { ($0.t, $0.label) } + (set.all ? [] : now.marks.map { ($0.t + set.offset, $0.label) })
            (now.drafting, now.drafted, now.words) = (true, set.drafted, set.words)
            return now
        }
        status.updateLive()
        return ("", nil)
    default:
        return nil
    }
}

/// Where something is in the window. `word: Only near it` is in the open transcript, everything else is a control or a line of text.
private func filmBox(_ text: String, in views: [NSView], reader: TranscriptTextView?) -> NSRect? {
    if text.hasPrefix("word: ") {
        guard let reader, let window = reader.window else { return nil }
        let at = (reader.string as NSString).range(of: String(text.dropFirst(6)))
        guard at.location != NSNotFound else { return nil }
        return window.convertFromScreen(reader.firstRect(forCharacterRange: at, actualRange: nil))
    }
    let view = views.first { ($0 as? NSButton).map { uitestName($0) == text } == true }
        ?? views.first { $0 is NSSearchField && text == "Search" }
        ?? views.first { ($0 as? SlotBlock)?.accessibilityLabel()?.hasPrefix(text) == true }
        ?? views.first { ($0 as? NSTextField)?.stringValue.hasPrefix(text) == true }
    return view.map { $0.convert($0.bounds, to: nil) }
}

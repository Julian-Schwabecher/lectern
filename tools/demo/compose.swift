// compose <edit.json> <takes folder> <out.mp4>: cuts the takes into a video, with the pointer, the camera and the captions.
// Frames go to ffmpeg as they are drawn. tools/demo/README.md has the format of the edit.
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Cocoa

struct Take: Decodable {
    struct Event: Decodable { let t: Double; let kind: String; let text: String; let box: [Double]? }
    let size: [Double], seconds: Double, events: [Event]
}
/// A moment of a take: a part's name, "name+1.5", or "end".
struct Edit: Decodable {
    struct Shot: Decodable {
        var card: String?, under: String?, address: String?, small: String?, seconds: Double?          // a title on its own
        var take: String?, from: String?, to: String?, speed: Double?
        var caption: String?
        /// [moment, words], in order, for a shot that needs more than one
        var captions: [[String]]?
        /// [moment, what to look at]: "all", or "x y width" in the window's points
        var camera: [[String]]?
        /// how long it takes to come in over the shot before it
        var fade: Double?
        /// a card with only its words, in the middle, without the icon
        var plain: Bool?
    }
    var width = 1920, height = 1080, fps = 60
    var icon: String?
    /// One dark colour behind the window instead of the sky. A GIF is smaller and cleaner with it.
    var flat = false
    /// Only the window, as large as the frame. The website's story moves the camera and has the words itself.
    var bare = false
    /// Over so many seconds the end turns into the first picture again.
    var loop = 0.0
    /// How much closer the camera creeps in a second.
    var drift = 0.006
    /// How large words, pointer and margins are. Without it, as large as the frame allows for.
    var unit: Double?
    /// How hard the video is pressed (lower is better and larger), and after how many pictures there is a whole one, for winding back.
    var crf = 23, whole: Int?
    var shots: [Shot]
    enum CodingKeys: String, CodingKey { case width, height, fps, icon, flat, bare, loop, drift, unit, crf, whole, shots }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1920
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 1080
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 60
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        flat = try c.decodeIfPresent(Bool.self, forKey: .flat) ?? false
        bare = try c.decodeIfPresent(Bool.self, forKey: .bare) ?? false
        loop = try c.decodeIfPresent(Double.self, forKey: .loop) ?? 0
        drift = try c.decodeIfPresent(Double.self, forKey: .drift) ?? 0.006
        unit = try c.decodeIfPresent(Double.self, forKey: .unit)
        crf = try c.decodeIfPresent(Int.self, forKey: .crf) ?? 23
        whole = try c.decodeIfPresent(Int.self, forKey: .whole)
        shots = try c.decode([Shot].self, forKey: .shots)
    }
}

func fail(_ text: String) -> Never { FileHandle.standardError.write(Data((text + "\n").utf8)); exit(1) }
guard CommandLine.arguments.count == 4 else { fail("compose <edit.json> <takes folder> <out.mp4>") }
let editURL = URL(fileURLWithPath: CommandLine.arguments[1]), takesURL = URL(fileURLWithPath: CommandLine.arguments[2])
let edit: Edit
do { edit = try JSONDecoder().decode(Edit.self, from: Data(contentsOf: editURL)) } catch { fail("\(editURL.path): \(error)") }
let W = CGFloat(edit.width), H = CGFloat(edit.height), unit = edit.unit.map { CGFloat($0) } ?? min(W / 1920, H / 1080)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])

// MARK: pictures that stay the same

func drawn(_ w: CGFloat, _ h: CGFloat, _ draw: (CGContext) -> Void) -> CIImage {
    let c = CGContext(data: nil, width: Int(w.rounded(.up)), height: Int(h.rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    draw(c)
    NSGraphicsContext.restoreGraphicsState()
    return CIImage(cgImage: c.makeImage()!)
}
func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
/// The night sky and the first light of the website's top.
let sky = drawn(W, H) { c in
    if edit.flat {
        rgb(0x0F1326).setFill()
        NSRect(x: 0, y: 0, width: W, height: H).fill()
        return
    }
    NSGradient(colorsAndLocations: (rgb(0x0A0D16), 0), (rgb(0x0F1326), 0.42), (rgb(0x2A2145), 0.68), (rgb(0x74455F), 0.87), (rgb(0xC87A55), 1))!
        .draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -90)
}
let serif = NSFont.systemFont(ofSize: 10).fontDescriptor.withDesign(.serif)!
func words(_ text: String, _ size: CGFloat, _ color: NSColor, serif isSerif: Bool = true) -> CIImage {
    let font = isSerif ? NSFont(descriptor: serif, size: size * unit)! : .systemFont(ofSize: size * unit, weight: .medium)
    let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .kern: isSerif ? -0.4 * unit : 0])
    let box = line.size()
    return drawn(box.width + 8, box.height + 4) { _ in line.draw(at: NSPoint(x: 4, y: 2)) }
}
/// The pointer of macOS, with its tip at the picture's origin.
let pointer: CIImage = {
    let s = 5 * unit, path = NSBezierPath()
    path.move(to: .init(x: 0, y: 0))
    for p in [(0.0, -17.0), (3.9, -13.3), (6.6, -19.4), (9.3, -18.2), (6.7, -12.2), (12.0, -12.0)] { path.line(to: .init(x: p.0, y: p.1)) }
    path.close()
    path.transform(using: AffineTransform(scale: s))
    let pad = 28 * unit, h = 22 * s
    let image = drawn(16 * s + 2 * pad, h + 2 * pad) { c in
        c.translateBy(x: pad, y: pad + h - 2 * s)
        c.setShadow(offset: CGSize(width: 0, height: -5 * unit), blur: 12 * unit, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        NSColor.black.setFill()
        path.lineJoinStyle = .round
        path.fill()
        c.setShadow(offset: .zero, blur: 0)
        NSColor.white.setStroke()
        path.lineWidth = 1.5 * s
        path.stroke()
        path.fill()
    }
    return image.transformed(by: .init(translationX: -pad, y: -(pad + h - 2 * s)))
}()
/// White with a dark edge, so that it shows on a red button and on a white page.
func ring(_ radius: CGFloat, _ alpha: CGFloat) -> CIImage {
    let side = radius + 8 * unit
    return drawn(side * 2, side * 2) { _ in
        let circle = NSBezierPath(ovalIn: NSRect(x: side - radius, y: side - radius, width: radius * 2, height: radius * 2))
        rgb(0xF5A83C, alpha * 0.25).setFill()
        circle.fill()
        circle.lineWidth = 10 * unit
        rgb(0x0A0D16, alpha * 0.55).setStroke()
        circle.stroke()
        circle.lineWidth = 6 * unit
        rgb(0xFFFFFF, alpha).setStroke()
        circle.stroke()
    }.transformed(by: .init(translationX: -side, y: -side))
}

// MARK: time

func ease(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * x * (x * (x * 6 - 15) + 10) }
/// Quick to start and slow to settle, as a hand on a camera is.
func glide(_ x: Double) -> Double { let x = min(1, max(0, x)); return 1 - pow(1 - pow(x, 1.6), 3.4) }
extension CIImage {
    func faded(_ a: Double) -> CIImage {
        a >= 0.999 ? self : applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: a)])
    }
    func at(_ x: CGFloat, _ y: CGFloat) -> CIImage { transformed(by: .init(translationX: x.rounded(), y: y.rounded())) }
}

/// The pictures of a take in order. The film has a picture only when the screen had a new one, so the last one stays.
final class Pictures {
    private let output: AVAssetReaderTrackOutput, reader: AVAssetReader
    private var now: CIImage?, next: (t: Double, image: CIImage)?
    init(_ url: URL, from: Double) {
        let asset = AVURLAsset(url: url)
        var tracks: [AVAssetTrack] = []
        let wait = DispatchSemaphore(value: 0)
        asset.loadTracks(withMediaType: .video) { found, _ in tracks = found ?? []; wait.signal() }
        wait.wait()
        guard let track = tracks.first, let reader = try? AVAssetReader(asset: asset) else { fail("\(url.path) cannot be read") }
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, from - 0.3), preferredTimescale: 6000), end: .positiveInfinity)
        reader.add(output)
        reader.startReading()
        self.reader = reader
        step()
    }
    private func step() {
        next = nil
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            next = (CMSampleBufferGetPresentationTimeStamp(sample).seconds, CIImage(cvPixelBuffer: buffer, options: [.colorSpace: space]))
            return
        }
    }
    func at(_ t: Double) -> CIImage {
        while let n = next, n.t <= t || now == nil { now = n.image; step() }
        return now ?? CIImage.empty()
    }
}

let top = edit.bare ? 0 : 168 * unit          // the caption's strip
let edge = edit.bare ? 0 : 56 * unit          // around the window when all of it shows

final class Scene {
    let shot: Edit.Shot, length: Double
    /// The captions, with the second of the shot each one starts.
    private(set) var says: [(at: Double, text: String)] = []
    private let card: [(line: CIImage, down: CGFloat)]
    private var take: Take?, pictures: Pictures?, from = 0.0, speed = 1.0, whole = 1.0
    private var path: [(t: Double, x: Double, y: Double)] = [], presses: [Double] = [], shown: [(from: Double, to: Double)] = []
    private var looks: [(t: Double, cx: Double, cy: Double, scale: Double)] = []

    init(_ shot: Edit.Shot) {
        self.shot = shot
        card = [shot.card.map { (words($0, shot.plain == true ? 80 : 112, rgb(0xF4F1EA)), 0) }, shot.under.map { (words($0, 54, rgb(0xDAD4CC), serif: false), 96) },
                shot.address.map { (words($0, 54, rgb(0xFFC46B), serif: false), 192) }, shot.small.map { (words($0, 36, rgb(0xC9C3BC), serif: false), 262) }]
            .compactMap { $0 }.map { ($0.0, $0.1 * unit) }
        guard let name = shot.take else { length = shot.seconds ?? 2; return }
        guard let data = try? Data(contentsOf: takesURL.appendingPathComponent("\(name).json")), let take = try? JSONDecoder().decode(Take.self, from: data) else {
            fail("there is no take \(name)")
        }
        func moment(_ text: String) -> Double {
            let cut = text.dropFirst().firstIndex { $0 == "+" || $0 == "-" } ?? text.endIndex, bits = [String(text[..<cut])] + (cut == text.endIndex ? [] : [String(text[cut...])])
            let more = bits.count > 1 ? Double(bits[1]) ?? 0 : 0
            if let n = Double(text) { return n }
            if bits[0] == "end" { return take.seconds + more }
            guard let part = take.events.first(where: { $0.kind == "part" && $0.text == bits[0] }) else { fail("\(name) has no part \(bits[0])") }
            return part.t + more
        }
        from = shot.from.map(moment) ?? 0
        speed = shot.speed ?? 1
        let to = shot.to.map(moment) ?? take.seconds
        length = (to - from) / speed
        self.take = take
        says = shot.captions?.map { (max(0, (moment($0[0]) - from) / speed), $0[1]) } ?? shot.caption.map { [(0, $0)] } ?? []
        pictures = Pictures(takesURL.appendingPathComponent("\(name).mov"), from: from)

        let size = (w: take.size[0], h: take.size[1])
        var place = (x: size.w * 0.62, y: size.h * 0.8)
        path = [(0, place.x, place.y)]
        for e in take.events where e.kind == "click" || e.kind == "move" {
            guard let b = e.box else { continue }
            // Not the middle of a wide row: people click its words. And low, so that what it says stays readable.
            let aim = (x: b[0] + min(b[2] * 0.6, 50), y: b[1] + b[3] * 0.72)
            let idle = e.t - 1.6 > path.last!.t || path.count == 1
            if idle {   // it was away, and comes back near where it is needed
                let far = hypot(aim.x - place.x, aim.y - place.y), near = min(1, 210 / max(1, far))
                place = (aim.x - (aim.x - place.x) * near, aim.y - (aim.y - place.y) * near)
            }
            let far = hypot(aim.x - place.x, aim.y - place.y), took = min(0.7, 0.35 + far / 1600)
            path.append((e.t - took - 0.06, place.x, place.y))
            path.append((e.t - 0.06, aim.x, aim.y))
            let seen = (from: e.t - took - 0.2, to: e.t + 0.55)
            if let last = shown.last, seen.from < last.to + 0.6 { shown[shown.count - 1].to = seen.to } else { shown.append(seen) }
            if e.kind == "click" { presses.append(e.t) }
            place = aim
        }
        whole = min((W - 2 * edge) / size.w, (H - top - edge * 0.8) / size.h)
        for look in shot.camera ?? [["0", "all"]] {
            let t = look[0].hasPrefix("+") ? from + (Double(look[0].dropFirst()) ?? 0) : look[0] == "0" ? from : moment(look[0])
            let n = look[1].split(separator: " ").compactMap { Double($0) }
            if n.count == 3 {
                let scale = max(whole, (W - 2 * edge) / n[2])
                looks.append((t, n[0] + n[2] / 2, n[1] + (H - top - edge * 0.8) / scale / 2, scale))
            } else {
                looks.append((t, size.w / 2, size.h / 2, whole))
            }
        }
    }

    private func camera(_ t: Double) -> (cx: Double, cy: Double, scale: Double) {
        var now = looks[0]
        let creep = 1 + edit.drift * max(0, t - from)
        for next in looks.dropFirst() where t > next.t {
            let x = glide((t - next.t) / 0.95)
            now = (next.t, now.cx + (next.cx - now.cx) * x, now.cy + (next.cy - now.cy) * x, now.scale * pow(next.scale / now.scale, x))
        }
        return (now.cx, now.cy, now.scale * creep)
    }
    private func pointerAt(_ t: Double) -> (x: Double, y: Double) {
        for (a, b) in zip(path, path.dropFirst()) where t < b.t {
            let x = t <= a.t ? 0 : ease((t - a.t) / (b.t - a.t))
            // A hand does not draw straight lines.
            let bend = sin(x * .pi) * 0.06
            return (a.x + (b.x - a.x) * x + (b.y - a.y) * bend, a.y + (b.y - a.y) * x - (b.x - a.x) * bend)
        }
        return (path.last!.x, path.last!.y)
    }

    /// How far things move on the screen in 1/60 of a second.
    func pace(_ s: Double) -> Double {
        guard take != nil else { return 0 }
        func spots(_ t: Double) -> [(Double, Double)] {
            let look = camera(t), p = pointerAt(t)
            return [(0, 0), (look.cx, look.cy), (p.x, p.y)].map { (($0.0 - look.cx) * look.scale, ($0.1 - look.cy) * look.scale) } + [(look.cx * look.scale, look.cy * look.scale)]
        }
        let t = from + s * speed
        return zip(spots(t), spots(t + speed / 60)).map { hypot($0.0 - $1.0, $0.1 - $1.1) }.max() ?? 0
    }

    /// What is above the sky, `s` seconds into the shot. `film`: the second its picture is from, if that is another one.
    func layer(_ s: Double, film: Double? = nil) -> CIImage {
        var out = CIImage.empty()
        guard let take, let pictures else {
            let rise = (1 - ease(s / 0.7)) * 14 * unit, y = H * 0.5 + (shot.plain == true ? (shot.under == nil ? -60 : -10) : 30) * unit
            if let icon = appIcon, shot.plain != true {
                out = icon.at((W - icon.extent.width) / 2, H * 0.5 + 170 * unit - rise).composited(over: out)
            }
            for (i, part) in card.enumerated() {
                out = part.line.at((W - part.line.extent.width) / 2, y - part.down - rise).faded(ease((s - 0.1 * Double(i)) / 0.5)).composited(over: out)
            }
            return out
        }
        let t = from + s * speed, look = camera(t)
        let picture = pictures.at(from + (film ?? s) * speed)
        let k = look.scale * take.size[0] / picture.extent.width
        // The window's top left corner in the frame. y goes up here.
        let left = W / 2 - look.cx * look.scale, upper = (H - top) - ((H - top - edge * 0.8) / 2 - look.cy * look.scale)
        func spot(_ x: Double, _ y: Double) -> (CGFloat, CGFloat) { (left + x * look.scale, upper - y * look.scale) }
        let scaled = picture.samplingLinear().applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": k, "inputAspectRatio": 1])
        let window = scaled.transformed(by: .init(translationX: left, y: upper - take.size[1] * look.scale))
        func shadow(_ blur: Double, _ down: Double, _ dark: Double) -> CIImage {
            window.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                                                              "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: dark)])
                .applyingGaussianBlur(sigma: blur * unit).transformed(by: .init(translationX: 0, y: -down * unit))
        }
        out = window.composited(over: shadow(4, 2, 0.35)).composited(over: shadow(34, 22, 0.5))
        for p in presses where t >= p && t < p + 0.45 {
            let e = path.last { $0.t <= p } ?? path[0], (x, y) = spot(e.x, e.y), a = (t - p) / 0.45
            out = ring((16 + 44 * ease(a)) * unit, 0.95 * (1 - a)).at(x, y).composited(over: out)
        }
        let seen = shown.map { min(ease((t - $0.from) / 0.2), ease(($0.to - t) / 0.3)) }.max() ?? 0
        if seen > 0 {
            let p = pointerAt(t), (x, y) = spot(p.x, p.y), closer = (look.scale / whole).squareRoot()
            let size = 0.54 * closer * (presses.contains { t >= $0 - 0.06 && t < $0 + 0.12 } ? 0.88 : 1.0)
            out = pointer.transformed(by: .init(scaleX: size, y: size)).transformed(by: .init(translationX: x, y: y)).faded(seen).composited(over: out)
        }
        return out
    }
}
/// The top of the sky, solid behind the caption and gone below it.
let strip: CIImage = {
    let mask = drawn(W, H) { _ in
        NSGradient(colorsAndLocations: (.white, 0), (.white, (top - 26 * unit) / H), (.clear, (top + 2 * unit) / H), (.clear, 1))!
            .draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -90)
    }
    return sky.applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": mask])
}()
let appIcon: CIImage? = edit.icon.flatMap { NSImage(contentsOf: URL(fileURLWithPath: $0, relativeTo: editURL)) }.map { image in
    let side = 200 * unit
    return drawn(side, side) { c in c.interpolationQuality = .high; image.draw(in: NSRect(x: 0, y: 0, width: side, height: side)) }
}

// MARK: the video

let ffmpeg = Process(), pipe = Pipe()
ffmpeg.executableURL = URL(fileURLWithPath: ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.fileExists(atPath: $0) } ?? "/usr/bin/ffmpeg")
ffmpeg.arguments = ["-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(edit.width)x\(edit.height)", "-r", "\(edit.fps)", "-i", "-",
                    "-vf", "scale=out_color_matrix=bt709:out_range=tv", "-c:v", "libx264", "-preset", "slow", "-crf", "\(edit.crf)", "-pix_fmt", "yuv420p", "-profile:v", "high",
                    "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "iec61966-2-1", "-movflags", "+faststart"]
    + (edit.whole.map { ["-g", "\($0)", "-bf", "0"] } ?? []) + [CommandLine.arguments[3]]
ffmpeg.standardInput = pipe
do { try ffmpeg.run() } catch { fail("ffmpeg: \(error)") }

let scenes = edit.shots.map(Scene.init)
var buffer = [UInt8](repeating: 0, count: edit.width * edit.height * 4)
let frame = CGRect(x: 0, y: 0, width: W, height: H)
var count = 0
// Every shot comes in over the end of the one before it, so it starts a little before that one ends.
let fades = scenes.enumerated().map { $0.offset == 0 ? 0 : $0.element.shot.fade ?? 0.15 }
var starts: [Double] = []
for (i, _) in scenes.enumerated() { starts.append(i == 0 ? 0 : starts[i - 1] + scenes[i - 1].length - fades[i]) }
let total = starts.last! + scenes.last!.length

/// The captions, with when each is there. Shots with the same words share one, and two are never there at once.
let captions: [(image: CIImage, from: Double, to: Double)] = {
    var runs: [(text: String, from: Double, to: Double)] = []
    for (i, scene) in scenes.enumerated() {
        let end = i + 1 < scenes.count ? starts[i + 1] : edit.loop > 0 ? total - edit.loop : total + 1
        for (k, say) in scene.says.enumerated() {
            let from = starts[i] + say.at, to = k + 1 < scene.says.count ? starts[i] + scene.says[k + 1].at : end
            if let last = runs.last, last.text == say.text, last.to == from { runs[runs.count - 1].to = to } else { runs.append((say.text, from, to)) }
        }
    }
    return runs.map { (words($0.text, 70, rgb(0xF4F1EA)), $0.from, $0.to) }
}()

func picture(_ t: Double) -> CIImage {
    var image = sky, isCard = 0.0
    for (i, scene) in scenes.enumerated() where t >= starts[i] && t < starts[i] + scene.length + 0.001 {
        let s = t - starts[i], a = i == 0 ? 1 : ease(s / fades[i]), pace = scene.pace(s)
        var shot: CIImage
        // What moves fast is blurred, as with a camera whose shutter is open for 1/120 of a second. Not on the website: people stop there.
        if pace > 3, !edit.bare {
            let n = min(8, Int(pace / 3) + 2)
            shot = CIImage.empty()
            for k in 0..<n {   // each one over the ones before it, so that all of them count the same
                shot = scene.layer(s + Double(k) / Double(n) / 120, film: s).composited(over: sky).faded(1 / Double(k + 1)).composited(over: shot)
            }
        } else {
            shot = scene.layer(s).composited(over: sky)
        }
        image = shot.faded(a).composited(over: image)
        isCard = scene.shot.card == nil ? isCard * (1 - a) : a
    }
    // The caption stays readable when the camera is close: the sky covers the window's upper part.
    if !edit.bare { image = strip.faded(1 - isCard).composited(over: image) }
    for c in captions where t >= c.from && t < c.to {
        let show = min(c.from == 0 ? 1 : ease((t - c.from - 0.05) / 0.3), ease((c.to - t) / 0.2))
        image = c.image.at((W - c.image.extent.width) / 2, H - top + 40 * unit - (1 - show) * 8 * unit).faded(show).composited(over: image)
    }
    return image
}
var first: CIImage?
while Double(count) / Double(edit.fps) < total {
    autoreleasepool {
        let t = Double(count) / Double(edit.fps)
        var image = picture(t)
        if edit.loop > 0 {
            if count == 0 { first = context.createCGImage(image, from: frame, format: .BGRA8, colorSpace: space).map { CIImage(cgImage: $0) } }
            if let first, t > total - edit.loop { image = first.faded(ease((t - total + edit.loop) / edit.loop)).composited(over: image) }
        }
        buffer.withUnsafeMutableBytes { context.render(image, toBitmap: $0.baseAddress!, rowBytes: edit.width * 4, bounds: frame, format: .BGRA8, colorSpace: space) }
        try? pipe.fileHandleForWriting.write(contentsOf: Data(buffer))
        count += 1
    }
}
try? pipe.fileHandleForWriting.close()
ffmpeg.waitUntilExit()
print(String(format: "%@: %.1f s, %d frames", (CommandLine.arguments[3] as NSString).lastPathComponent, total, count))
exit(ffmpeg.terminationStatus)

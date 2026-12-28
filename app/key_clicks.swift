// Turns down the clicks of this Mac's own keyboard in a copy of a microphone recording.
// While a lecture records, macOS says how often a key has gone down or up, and how long ago the last time was. It does
// not say which key, and asks for no permission. Those times stay in memory. After Stop they show where to look for a
// click, the click itself is found in the sound, and only what is louder than the sound around it is turned down.
// The recording is not changed, and transcripts are made from it: see "What was tried on the sound" in the guide.
import Accelerate
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

enum KeyClickPref {
    static let onKey = "softenTyping", playKey = "playSoftened"
    static let defaults: [String: Any] = [onKey: false, playKey: true]
    static var on: Bool { UserDefaults.standard.bool(forKey: onKey) }
    /// Which of the two is played, for a lecture that has a softened copy.
    static var play: Bool {
        get { UserDefaults.standard.bool(forKey: playKey) }
        set { UserDefaults.standard.set(newValue, forKey: playKey) }
    }
}

func hostSeconds() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

/// Where in the recording a moment of the Mac's clock is. The microphone can start late or skip, so one offset for the
/// whole lecture is not enough.
struct RecordingClock {
    private var points: [(host: Double, seconds: Double)] = []

    /// The sound at `seconds` of the recording was heard at `host`. One a second is kept.
    mutating func heard(at host: Double, seconds: Double) {
        guard host.isFinite else { return }
        if let last = points.last, seconds - last.seconds < 1, abs((host - last.host) - (seconds - last.seconds)) < 0.005 { return }
        points.append((host, seconds))
    }

    func seconds(at host: Double) -> Double? {
        guard let first = points.first, host >= first.host else { return nil }
        var low = 0, high = points.count
        while high - low > 1 { let mid = (low + high) / 2; if points[mid].host <= host { low = mid } else { high = mid } }
        let at = points[low].seconds + host - points[low].host
        return low + 1 < points.count ? min(at, points[low + 1].seconds) : at
    }
}

/// When keys went down or up, on the Mac's clock. Never which.
final class KeyWatcher {
    private let queue = DispatchQueue(label: "lectern.keys", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var times: [Double] = []
    private var counts: [UInt32] = []
    private static let kinds: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]   // the last for Shift, Command and the like
    private static let every = 0.025

    func start() {
        counts = Self.kinds.map { CGEventSource.counterForEventType(.combinedSessionState, eventType: $0) }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + Self.every, repeating: Self.every, leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in self?.look() }
        t.resume()
        timer = t
    }

    private func look() {
        for (i, kind) in Self.kinds.enumerated() {
            let count = CGEventSource.counterForEventType(.combinedSessionState, eventType: kind)
            guard count != counts[i] else { continue }
            let last = hostSeconds() - CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: kind)
            // Only the last one has a time. Another since the last look is at most a few hundredths of a second before it.
            if count &- counts[i] > 1 { times.append(last - Self.every / 2) }
            times.append(last)
            counts[i] = count
        }
    }

    func stop() -> [Double] {
        timer?.cancel()
        timer = nil
        return queue.sync { defer { times = [] }; return times.sorted() }
    }
}

/// Finds the clicks in 48 kHz sound and turns them down.
final class ClickSoftener {
    static let rate = 48_000.0
    /// How long before (and after) macOS reports a key its click can be, in seconds. `learnLag` narrows it for a recording.
    static let widest = -0.12...0.03
    var reach = ClickSoftener.widest
    /// How much louder than its surroundings a click has to be, and a part of it to be turned down. A consonant is often
    /// 8 times as loud as what is around it, and taking one for a click does more harm than leaving a soft click in.
    static var loud: Float = 20, over: Float = 6
    private static let step = 128       // of the search, 2.7 ms
    private static let size = 1024, hop = 256, bins = 513   // of the repair, 21 ms

    private let window: [Float]
    private let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(ClickSoftener.size), .FORWARD)!
    private let inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(ClickSoftener.size), .INVERSE)!

    init() {
        window = (0..<Self.size).map { sin(Float.pi * (Float($0) + 0.5) / Float(ClickSoftener.size)) }
    }

    deinit {
        vDSP_DFT_DestroySetup(forward)
        vDSP_DFT_DestroySetup(inverse)
    }

    /// The clicks near these times (samples of `x`), each with the key it belongs to. A key that made no sound has none.
    func find(in x: [Float], near keys: [Int], loud: Float = ClickSoftener.loud) -> [(key: Int, peak: Int, range: Range<Int>)] {
        let step = Self.step, count = x.count / step
        guard count > 8, !keys.isEmpty else { return [] }
        // Speech is mostly low. The difference between samples brings a click out.
        var level = [Float](repeating: 0, count: count)
        for f in 0..<count {
            var sum: Float = 1e-9
            for i in max(1, f * step)..<((f + 1) * step) { let d = x[i] - x[i - 1]; sum += d * d }
            level[f] = sum
        }
        var found: [(key: Int, peak: Int, range: Range<Int>)] = []
        var taken = [Bool](repeating: false, count: count)
        for key in keys {
            let low = max(0, (key + Int(reach.lowerBound * Self.rate)) / step), high = min(count - 1, (key + Int(reach.upperBound * Self.rate)) / step)
            guard low < high else { continue }
            let around = level[max(0, low - 40)...min(count - 1, high + 40)].sorted()
            let usual = around[around.count / 2]
            // A press and its release are two clicks, so each is taken once.
            guard let peak = (low...high).filter({ !taken[$0] }).max(by: { level[$0] < level[$1] }), level[peak] > usual * loud else { continue }
            var a = peak, b = peak
            while a > 0, peak - a < 5, level[a - 1] > usual * 2 { a -= 1 }
            while b + 1 < count, b - peak < 12, level[b + 1] > usual * 2 { b += 1 }
            for f in a...b { taken[f] = true }
            found.append((key, peak * step, max(0, a * step - step / 2)..<min(x.count, (b + 1) * step + step / 2)))
        }
        return found
    }

    func clicks(in x: [Float], near keys: [Int]) -> [Range<Int>] {
        var merged: [Range<Int>] = []
        for r in find(in: x, near: keys).map(\.range).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else { merged.append(r) }
        }
        return merged
    }

    /// One keyboard on one Mac is about equally late every time. The clicks that stand out say how late, and then a
    /// consonant a tenth of a second away is no longer in question.
    static func reach(of lags: [Double]) -> ClosedRange<Double> {
        guard lags.count >= 30 else { return widest }
        let l = lags.sorted()
        let low = max(widest.lowerBound, l[l.count / 10] - 0.012), high = min(widest.upperBound, l[l.count * 9 / 10] + 0.012)
        return low < high ? low...high : widest
    }

    func lags(in x: [Float], near keys: [Int]) -> [Double] {
        reach = Self.widest
        return find(in: x, near: keys, loud: Self.loud * 2).map { Double($0.peak - $0.key) / Self.rate }
    }

    /// Turn the clicks down to the sound just before and after them. Every other sample stays exactly as it was.
    func soften(_ x: inout [Float], clicks: [Range<Int>]) {
        let size = Self.size, hop = Self.hop, bins = Self.bins, frames = (x.count - size) / hop + 1
        guard frames > 2, !clicks.isEmpty else { return }
        var hit = [Bool](repeating: false, count: frames)
        for c in clicks {
            // A window is faint at its ends. A click that only reaches those is no reason to touch the speech in the rest.
            let low = max(0, (c.lowerBound + 192 - size) / hop + 1), high = min(frames - 1, (c.upperBound - 193) / hop)
            if low <= high { for f in low...high { hit[f] = true } }
        }
        let source = x
        var spectra: [Int: (re: [Float], im: [Float])] = [:]
        func spectrum(_ f: Int) -> (re: [Float], im: [Float]) {
            if let s = spectra[f] { return s }
            let input = vDSP.multiply(window, source[(f * hop)..<(f * hop + size)])
            let zero = [Float](repeating: 0, count: size)
            var re = zero, im = zero
            vDSP_DFT_Execute(forward, input, zero, &re, &im)
            spectra[f] = (re, im)
            return (re, im)
        }
        /// Log power, evened out over five bins.
        func shape(_ list: [Int]) -> [Float] {
            var power = [Float](repeating: 1e-12, count: bins)
            for f in list { let s = spectrum(f); for k in 0..<bins { power[k] += (s.re[k] * s.re[k] + s.im[k] * s.im[k]) / Float(list.count) } }
            return (0..<bins).map { k in
                let near = max(0, k - 2)...min(bins - 1, k + 2)
                return log(near.reduce(Float(0)) { $0 + power[$1] } / Float(near.count))
            }
        }
        var f = 0
        while f < frames {
            guard hit[f] else { f += 1; continue }
            var end = f
            while end + 1 < frames, hit[end + 1] { end += 1 }
            // Two untouched frames on either side, no further than a fifth of a second away.
            let left = Array(stride(from: f - 1, through: max(0, f - 40), by: -1).lazy.filter { !hit[$0] }.prefix(2))
            let right = end + 1 < frames ? Array((end + 1...min(frames - 1, end + 40)).lazy.filter { !hit[$0] }.prefix(2)) : []
            let a = left.isEmpty ? nil : shape(left), b = right.isEmpty ? nil : shape(right)
            if let from = a ?? b, let to = b ?? a {
                for g in f...end {
                    let t = Float(g - f + 1) / Float(end - f + 2)
                    var (re, im) = spectrum(g)
                    for k in 0..<bins {
                        let power = re[k] * re[k] + im[k] * im[k]
                        let wanted = exp(from[k] * (1 - t) + to[k] * t) * 1.5
                        // How much to take away. Nothing where the click is no louder than its surroundings.
                        let gain = power > wanted * Self.over ? max(0.03, (wanted / power).squareRoot()) - 1 : 0
                        re[k] *= gain; im[k] *= gain
                        if k > 0, k < bins - 1 { re[size - k] = re[k]; im[size - k] = -im[k] }
                    }
                    var out = [Float](repeating: 0, count: size), rest = out
                    vDSP_DFT_Execute(inverse, re, im, &out, &rest)
                    let scale = 0.5 / Float(size)   // four windows overlap, and add up to two
                    for i in 0..<size { x[g * hop + i] += out[i] * window[i] * scale }
                }
            }
            spectra.removeAll(keepingCapacity: true)
            f = end + 1
        }
    }

    /// Writes `source` to `dest` with its clicks turned down, and says how many there were. In pieces, so that three hours
    /// need no more memory than one minute. Each piece is worked out with a second on both sides, so none has a seam.
    func soften(_ source: URL, keys: [Double], to dest: URL) throws -> Int {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard input.fileFormat.sampleRate == Self.rate, input.fileFormat.channelCount == 1 else {
            throw NSError(domain: "lectern", code: 40, userInfo: [NSLocalizedDescriptionKey: "not a 48 kHz mono recording"])
        }
        let output = try LectureAudioFile.makeWriter(at: dest)
        // The margin is a whole number of steps of both the search and the repair.
        let margin = 48_128, core = 20 * 48_128, total = Int(input.length)
        let keys = keys.map { Int($0 * Self.rate) }.sorted()
        func read(_ start: Int, _ stop: Int) throws -> [Float] {
            var x = [Float](repeating: 0, count: stop - start)
            input.framePosition = AVAudioFramePosition(start)
            var got = 0
            while got < x.count {
                guard let piece = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(x.count - got)) else { break }
                try input.read(into: piece, frameCount: AVAudioFrameCount(x.count - got))
                guard piece.frameLength > 0, let data = piece.floatChannelData else { break }
                for i in 0..<Int(piece.frameLength) { x[got + i] = data[0][i] }
                got += Int(piece.frameLength)
            }
            guard got == x.count else {
                throw NSError(domain: "lectern", code: 41, userInfo: [NSLocalizedDescriptionKey: "could not read all of the recording"])
            }
            return x
        }
        var at = 0, next = 0, count = 0, lags: [Double] = []
        while at < total, lags.count < 200 {
            try autoreleasepool {
                let end = min(total, at + core), here = keys.filter { (at..<end).contains($0) }.map { $0 - at }
                if !here.isEmpty { lags += self.lags(in: try read(at, end), near: here) }
                at = end
            }
        }
        reach = Self.reach(of: lags)
        at = 0
        while at < total {
            try autoreleasepool {
                let start = max(0, at - margin), stop = min(total, at + core + margin), end = min(total, at + core)
                var x = try read(start, stop)
                while next < keys.count, keys[next] < start { next += 1 }
                let here = keys[next...].prefix { $0 < stop }.map { $0 - start }
                let clicks = clicks(in: x, near: here)
                count += clicks.filter { (at..<end).contains($0.lowerBound + start) }.count
                soften(&x, clicks: clicks)
                guard let piece = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: AVAudioFrameCount(end - at)),
                      let data = piece.floatChannelData else {
                    throw NSError(domain: "lectern", code: 42, userInfo: [NSLocalizedDescriptionKey: "no memory for the softened copy"])
                }
                piece.frameLength = AVAudioFrameCount(end - at)
                for i in 0..<(end - at) { data[0][i] = max(-1, min(1, x[at - start + i])) }
                try output.write(from: piece)
                at = end
            }
        }
        return count
    }
}

/// The softened copies. They are in Lectern's own folder and not beside the recordings, where the transcriber would take
/// one for another lecture and iCloud would store it. The recording's .capture.json, which goes wherever the recording
/// goes, says which copy is its own.
enum SoftenedCopies {
    static let field = "softened"
    static var folder: URL { lecternSupportDir.appendingPathComponent("Softened") }
    private static let queue = DispatchQueue(label: "lectern.soften", qos: .utility)
    /// Copies being made. Main thread only.
    private(set) static var working = 0

    private static func file(_ id: String) -> URL { folder.appendingPathComponent(id + ".m4a") }

    static func url(for audio: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: folder.path), let id = id(in: audio.deletingPathExtension().appendingPathExtension("capture.json")),
              FileManager.default.fileExists(atPath: file(id).path) else { return nil }
        return file(id)
    }

    private static func id(in capture: URL) -> String? {
        let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: capture))) as? [String: Any]
        return (d?[field] as? String).flatMap(UUID.init(uuidString:))?.uuidString
    }

    /// Takes the lossless recording once its m4a is saved, instead of deleting it. Nil when the disk is nearly full: then
    /// its room is needed for the marks and the class, which are saved next.
    static func take(_ recording: URL) -> String? {
        let id = UUID().uuidString
        guard freeDiskBytes(at: recording.deletingLastPathComponent()) > 1_000_000_000 else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: recording, to: folder.appendingPathComponent(id + ".caf"))
            return id
        } catch { return nil }
    }

    static func make(_ id: String, keys: [Double], done: @escaping () -> Void) {
        working += 1
        queue.async {
            let source = folder.appendingPathComponent(id + ".caf"), part = folder.appendingPathComponent(id + ".part.m4a")
            var line = "", clicks = 0
            do {
                clicks = try ClickSoftener().soften(source, keys: keys, to: part)
                if clicks > 0 { try FileManager.default.moveItem(at: part, to: file(id)) }
                line = "softened \(clicks) clicks near \(keys.count) key presses and releases"
            } catch { line = "could not soften the typing: \(error.localizedDescription)" }
            for left in [source, part] { try? FileManager.default.removeItem(at: left) }
            NSLog("Lectern: %@", line)
            DispatchQueue.main.async { working -= 1; done() }
        }
    }

    /// Deletes what a crash left, and copies whose recording is gone. When it can't read every recording's file, it deletes
    /// no copy: iCloud may be offline, or the folder on a disk that is not connected. Copies from before the recordings
    /// folder was changed stay as well, because transcribed recordings stay in the old one.
    static func tidy(recordings: URL, launched: Date) {
        queue.async {
            let fm = FileManager.default, keys: [URLResourceKey] = [.contentModificationDateKey]
            guard let all = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys), !all.isEmpty else { return }
            func old(_ url: URL) -> Bool { ((try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? launched) < launched }
            for url in all where url.pathExtension == "caf" || url.lastPathComponent.hasSuffix(".part.m4a") {
                if old(url) { try? fm.removeItem(at: url) }
            }
            let since = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "folderSince"))
            func here(_ url: URL) -> Bool { ((try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast) > since }
            let copies = all.filter { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil && $0.pathExtension == "m4a" && old($0) && here($0) }
            guard !copies.isEmpty else { return }
            var complete = true, used: Set<String> = [], seen = 0
            let walk = fm.enumerator(at: recordings, includingPropertiesForKeys: nil) { _, _ in complete = false; return true }
            while let url = walk?.nextObject() as? URL {
                guard url.lastPathComponent.hasSuffix(".capture.json") else { continue }
                seen += 1
                guard (try? Data(contentsOf: url)) != nil else { complete = false; continue }
                let audio = url.deletingPathExtension().deletingPathExtension()
                let there = ["m4a", "caf"].contains { fm.fileExists(atPath: audio.appendingPathExtension($0).path) }
                if there, let id = id(in: url) { used.insert(id) }
            }
            guard complete, seen > 0 else { return }
            for url in copies where !used.contains(url.deletingPathExtension().lastPathComponent) { try? fm.removeItem(at: url) }
        }
    }
}

/// `--selftest-key-clicks <folder>`: clicks at known places in made-up speech, with key times that are late by 5 to 60 ms.
func keyClickSelftestProblems(_ folder: URL) -> [String] {
    var problems: [String] = []
    func check(_ ok: Bool, _ what: @autoclosure () -> String) { if !ok { problems.append(what()) } }
    var seed: UInt64 = 7
    func random() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) * 2 - 1 }
    let rate = 48_000, seconds = 45
    // A voice: a 140 Hz buzz that rises and falls four times a second, over the noise of a room.
    var clean = (0..<(rate * seconds)).map { i -> Float in
        let t = Double(i) / Double(rate), swell = 0.5 + 0.5 * sin(2 * .pi * 4 * t)
        let voice = (1...12).reduce(0.0) { $0 + sin(2 * .pi * 140 * Double($1) * t) / Double($1) }
        return Float(voice * swell * 0.03) + random() * 0.002
    }
    clean = clean.map { ($0 * 32768).rounded() / 32768 }
    var noisy = clean, keys: [Double] = [], places: [Range<Int>] = []
    var t = 0.7
    while t < Double(seconds) - 1 {
        // One lies on the seam between two pieces, at 20 × 48,128 samples.
        let at = abs(t - 20.05) < 0.15 ? 20 * 48_128 - 200 : Int(t * Double(rate))
        for i in 0..<720 { noisy[at + i] += random() * 0.25 * exp(-Float(i) / 180) }
        for i in 0..<720 { noisy[at + 3600 + i] += random() * 0.12 * exp(-Float(i) / 180) }   // letting go is softer
        for place in [at, at + 3600] {
            places.append(place..<(place + 720))
            keys.append(Double(place) / Double(rate) + 0.005 + Double(abs(random())) * 0.055)
        }
        t += 0.23 + Double(abs(random())) * 0.3
    }
    noisy = noisy.map { (max(-1, min(1, $0)) * 32768).rounded() / 32768 }
    func power(_ x: [Float], _ ranges: [Range<Int>]) -> Double {
        ranges.reduce(0) { $0 + $1.reduce(0.0) { $0 + pow(Double(x[$1] - clean[$1]), 2) } }
    }
    let softener = ClickSoftener()
    var out = noisy
    let found = softener.clicks(in: noisy, near: keys.map { Int($0 * Double(rate)) })
    let hits = places.filter { p in found.contains { $0.overlaps(p) } }.count
    check(hits >= places.count * 95 / 100, "found \(hits) of \(places.count) clicks")
    softener.soften(&out, clicks: found)
    let drop = 10 * log10(power(noisy, places) / power(out, places))
    check(drop > 10, "clicks are only \(drop) dB quieter")
    var near = [Bool](repeating: false, count: out.count)
    for c in found { for i in max(0, c.lowerBound - 1024)..<min(out.count, c.upperBound + 1024) { near[i] = true } }
    check(!out.indices.contains { !near[$0] && out[$0] != noisy[$0] }, "sound away from the clicks changed")
    check(softener.clicks(in: clean, near: keys.map { Int($0 * Double(rate)) }).isEmpty, "found clicks where keys made no sound")
    check(softener.clicks(in: noisy, near: []).isEmpty, "found clicks without a key")

    for length in [0, 1, 500, 1024, 1400, 5000, 48_000] {   // a click at the very start and the very end
        var short = (0..<length).map { _ in random() * 0.001 }
        for i in short.indices where i < 300 || i > length - 90 { short[i] += random() * 0.3 }
        softener.soften(&short, clicks: softener.clicks(in: short, near: [0, 200, length - 1, length + 900]))
        check(short.count == length && short.allSatisfy(\.isFinite), "\(length) samples came back broken")
        if length > 0 { softener.soften(&short, clicks: [max(0, length - 90)..<length, 0..<min(length, 90)]) }
    }

    var clock = RecordingClock()
    check(clock.seconds(at: 5) == nil, "a clock that has not started gives a time")
    for i in 0..<500 { clock.heard(at: 100 + Double(i) / 100, seconds: Double(i) / 100) }
    for i in 0..<500 { clock.heard(at: 107 + Double(i) / 100, seconds: 5 + Double(i) / 100) }   // the microphone skipped 2 s
    for (host, want) in [(99.0, nil), (103.5, 3.5), (106, 5), (108.25, 6.25)] as [(Double, Double?)] {
        let got = clock.seconds(at: host)
        check(got == nil && want == nil || abs((got ?? -9) - (want ?? 9)) < 0.006, "at \(host) the recording is at \(String(describing: got)), not \(String(describing: want))")
    }

    // The same in pieces, through files.
    do {
        let caf = folder.appendingPathComponent("typing.caf"), copy = folder.appendingPathComponent("softened.m4a")
        do {
            let w = try LiveCafWriter(url: caf)
            let b = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!, frameCapacity: AVAudioFrameCount(noisy.count))!
            b.frameLength = AVAudioFrameCount(noisy.count)
            for i in noisy.indices { b.floatChannelData![0][i] = noisy[i] }
            try w.write(b)
            w.close()
        }
        let count = try softener.soften(caf, keys: keys, to: copy)
        check(abs(count - found.count) <= 1, "\(count) clicks in pieces, \(found.count) in one")
        let read = try AVAudioFile(forReading: copy)
        check(abs(Int(read.length) - noisy.count) < 2400, "the copy has \(read.length) samples, the recording \(noisy.count)")
        let b = AVAudioPCMBuffer(pcmFormat: read.processingFormat, frameCapacity: AVAudioFrameCount(read.length))!
        try read.read(into: b)
        let back = (0..<min(Int(b.frameLength), noisy.count)).map { b.floatChannelData![0][$0] }
        // Also proves that the copy is not shifted against the recording, or a word would play at the wrong place.
        let inside = places.filter { $0.upperBound < back.count }
        let fileDrop = 10 * log10(power(noisy, inside) / power(back, inside))
        check(fileDrop > 8, "in the saved copy the clicks are only \(fileDrop) dB quieter")
    } catch { problems.append("files: \(error.localizedDescription)") }
    return problems
}

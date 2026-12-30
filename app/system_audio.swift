// One app's playback, not the microphone and not the whole Mac mix: a class in a browser, a
// lecture video, a call on headphones. ScreenCaptureKit captures that app; Lectern writes the
// same AAC .m4a the mic path writes, so the Inbox and the two transcription passes stay unchanged.
import AVFoundation
import Cocoa
import CoreGraphics
import CoreMedia
import ScreenCaptureKit

/// A recording from the microphone in a MacBook stops when the lid closes, because that cuts it off in hardware. One from
/// another microphone goes on, and so does system audio.
enum RecordSource: String {
    case microphone
    case systemAudio

    func stopsWhenLidCloses(builtIn: Bool) -> Bool { self == .microphone && builtIn }
}

/// Recording settings from the Audio card in Settings.
enum AudioPref {
    static let qualityKey = "audioQuality"

    static let defaults: [String: Any] = [
        qualityKey: "standard",
    ]

    static let qualities: [(id: String, title: String)] = [
        ("compact", "Compact (64 kbps)"),
        ("standard", "Standard (96 kbps)"),
        ("high", "High (160 kbps)"),
    ]

    static var quality: String {
        let id = UserDefaults.standard.string(forKey: qualityKey) ?? "standard"
        return qualities.contains(where: { $0.id == id }) ? id : "standard"
    }

    static var bitRate: Int {
        switch quality {
        case "compact": return 64_000
        case "high": return 160_000
        default: return 96_000
        }
    }

    static var ffmpegBitRate: String { "\(bitRate / 1000)k" }
}

/// An app ScreenCaptureKit can take audio from. One recording uses one of these.
struct SystemAudioApp: Equatable {
    var bundleID: String
    var name: String
}

enum SystemAudioApps {
    static let lastKey = "systemAudioApp"
    /// Lectern itself, including the old bundle id, is never a capture target.
    static var excludedBundleIDs: Set<String> {
        var ids: Set<String> = Set([lecternBundleID] + oldLecternBundleIDs)
        if let id = Bundle.main.bundleIdentifier, !id.isEmpty { ids.insert(id) }
        return ids
    }

    /// Apps that often play a class, used when the front app is Lectern and nothing was chosen yet.
    static let lectureBundleIDs = [
        "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac",
        "company.thebrowser.Browser", "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams",
        "com.apple.QuickTimePlayerX", "org.videolan.vlc", "com.colliderli.iina",
    ]

    static func listed(_ raw: [(bundleID: String, name: String)],
                       excluding: Set<String> = excludedBundleIDs) -> [SystemAudioApp] {
        var seen: Set<String> = []
        var out: [SystemAudioApp] = []
        for item in raw {
            let id = item.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !name.isEmpty, !excluding.contains(id), seen.insert(id).inserted else { continue }
            out.append(SystemAudioApp(bundleID: id, name: name))
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func preferred(in apps: [SystemAudioApp], frontBundleID: String?, lastBundleID: String?) -> SystemAudioApp? {
        if let lastBundleID, let match = apps.first(where: { $0.bundleID == lastBundleID }) { return match }
        if let frontBundleID, let match = apps.first(where: { $0.bundleID == frontBundleID }) { return match }
        for id in lectureBundleIDs {
            if let match = apps.first(where: { $0.bundleID == id }) { return match }
        }
        return apps.first
    }

    static var lastBundleID: String? {
        get { UserDefaults.standard.string(forKey: lastKey) }
        set { UserDefaults.standard.set(newValue, forKey: lastKey) }
    }
}

enum SystemAudioCapture {
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    static func shareableContent() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    static func shareableApps() async throws -> [SystemAudioApp] {
        apps(from: try await shareableContent())
    }

    static func apps(from content: SCShareableContent) -> [SystemAudioApp] {
        let raw = content.applications.map { (bundleID: $0.bundleIdentifier, name: $0.applicationName) }
        return SystemAudioApps.listed(raw)
    }

    /// Closing the lid sleeps the built-in display, and ScreenCaptureKit then lists no displays.
    /// Windows and apps are still listed, so a window of the chosen app can carry the audio stream.
    static func hasDisplay(_ content: SCShareableContent) -> Bool { !content.displays.isEmpty }

    static func captureWindows(in content: SCShareableContent, bundleID: String) -> [SCWindow] {
        content.windows.filter {
            $0.owningApplication?.bundleIdentifier == bundleID && $0.frame.width >= 2 && $0.frame.height >= 2
        }
    }

    static func hasWindow(_ content: SCShareableContent, bundleID: String) -> Bool {
        !captureWindows(in: content, bundleID: bundleID).isEmpty
    }

    static func canCapture(_ content: SCShareableContent, bundleID: String) -> Bool {
        hasDisplay(content) || hasWindow(content, bundleID: bundleID)
    }

    static func isUnavailable(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == "lectern" && (e.code == 2 || e.code == 8) { return true }
        let text = error.localizedDescription.lowercased()
        return text.contains("no display") || text.contains("no window")
    }

    /// Display filter when a display is awake; otherwise a window of that app, so lid close does not block this mode.
    static func contentFilter(content: SCShareableContent, app: SCRunningApplication) throws -> SCContentFilter {
        if let display = content.displays.first {
            return SCContentFilter(display: display, including: [app], exceptingWindows: [])
        }
        let windows = captureWindows(in: content, bundleID: app.bundleIdentifier)
        guard let window = windows.max(by: {
            $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
        }) else {
            throw NSError(domain: "lectern", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "no display to capture system audio from",
            ])
        }
        return SCContentFilter(desktopIndependentWindow: window)
    }

    /// Shows the Screen & System Audio Recording prompt when macOS still asks. A previous
    /// denial is not re-prompted; the user has to allow Lectern in System Settings.
    @discardableResult
    static func request() -> Bool {
        if allowed { return true }
        return CGRequestScreenCaptureAccess()
    }

    static let deniedMessage =
        "System audio needs permission: System Settings → Privacy & Security → Screen & System Audio Recording. Allow Lectern, then quit and reopen it."

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func isDeclined(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == (SCStreamErrorDomain as String) && e.code == SCStreamError.Code.userDeclined.rawValue
    }
}

/// Writes 48 kHz mono AAC, matching the microphone recorder's file.
enum LectureAudioFile {
    static let sampleRate: Double = 48_000
    static var bitRate: Int { AudioPref.bitRate }

    static var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]
    }

    static func makeWriter(at url: URL) throws -> AVAudioFile {
        try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    /// A short tone, used by the self-test to prove the Inbox file format without capturing.
    static func writeTone(to url: URL, seconds: Double = 1, hz: Double = 440) throws {
        try? FileManager.default.removeItem(at: url)
        let file = try makeWriter(at: url)
        let frames = AVAudioFrameCount(seconds * sampleRate)
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            throw NSError(domain: "lectern", code: 1, userInfo: [NSLocalizedDescriptionKey: "could not make a tone buffer"])
        }
        buf.frameLength = frames
        if let ch = buf.floatChannelData {
            let step = Float(2 * Double.pi * hz / sampleRate)
            for i in 0..<Int(frames) { ch[0][i] = sin(Float(i) * step) * 0.2 }
        }
        try file.write(from: buf)
    }
}

/// Captures one app's audio until `stop()`, writing `url`. Video frames are discarded:
/// ScreenCaptureKit still wants a display stream, and nothing from the screen is saved.
final class SystemAudioRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let url: URL
    var bundleID: String = ""
    var liveURL: URL?
    var onStopped: ((Error?) -> Void)?

    private var stream: SCStream?
    private var file: AVAudioFile?
    private var liveWriter: LiveCafWriter?
    private var converter: AVAudioConverter?
    private let audioQueue = DispatchQueue(label: "lectern.system-audio")
    private let screenQueue = DispatchQueue(label: "lectern.system-audio.screen")
    private let lock = NSLock()
    private var accepting = false
    private var level = SoundLevel()
    private var lastWriteError: WriteFault?

    init(url: URL) {
        self.url = url
        super.init()
    }

    /// Average power of the last buffer, in dB, same scale as `AVAudioRecorder`.
    var averagePower: Float {
        lock.lock(); defer { lock.unlock() }
        return level.now
    }

    /// The loudest sound since the last call, for the bars on Today.
    func takeLevel() -> Float {
        lock.lock(); defer { lock.unlock() }
        return level.take()
    }

    var writeError: String? {
        lock.lock(); defer { lock.unlock() }
        return lastWriteError?.current
    }

    func start() async throws {
        try? FileManager.default.removeItem(at: url)
        file = try LectureAudioFile.makeWriter(at: url)
        if let liveURL {
            liveWriter = try? LiveCafWriter(url: liveURL)
        }
        let content = try await SystemAudioCapture.shareableContent()
        guard !bundleID.isEmpty else {
            throw NSError(domain: "lectern", code: 6, userInfo: [NSLocalizedDescriptionKey: "pick an app to record"])
        }
        guard let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }) else {
            throw NSError(domain: "lectern", code: 7, userInfo: [NSLocalizedDescriptionKey: "that app is not available to record"])
        }
        // Audio is filtered by application: this takes that app only, not the rest of the Mac.
        // ScreenCaptureKit still wants a display or a window; the screen itself is discarded.
        let filter = try SystemAudioCapture.contentFilter(content: content, app: app)
        let config = SCStreamConfiguration()
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        config.capturesAudio = true
        config.sampleRate = Int(LectureAudioFile.sampleRate)
        config.channelCount = 1
        config.excludesCurrentProcessAudio = true
        if #available(macOS 15.0, *) { config.captureMicrophone = false }
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: screenQueue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        self.stream = stream
        setAccepting(true)
        do {
            try await stream.startCapture()
        } catch {
            setAccepting(false)
            self.stream = nil
            file = nil
            throw error
        }
    }

    private func setAccepting(_ value: Bool) {
        lock.lock()
        accepting = value
        if value { level = SoundLevel(); lastWriteError = nil }
        lock.unlock()
    }

    func stop() {
        lock.lock(); accepting = false; lock.unlock()
        if let stream {
            let done = DispatchSemaphore(value: 0)
            stream.stopCapture { _ in done.signal() }
            _ = done.wait(timeout: .now() + 5)
        }
        stream = nil
        audioQueue.sync {
            file = nil
            liveWriter?.close()
            liveWriter = nil
            converter = nil
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        lock.lock(); let go = accepting; lock.unlock()
        guard go, CMSampleBufferIsValid(sampleBuffer), CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { return }
        do {
            guard let pcm = Self.pcmBuffer(from: sampleBuffer), let file else { return }
            let converted = try convert(pcm, to: file.processingFormat)
            try file.write(from: converted)
            try? liveWriter?.write(converted)
            let db = Self.powerDB(converted)
            lock.lock(); level.heard(db); lock.unlock()
        } catch {
            lock.lock(); lastWriteError = WriteFault(error); lock.unlock()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock(); accepting = false; lock.unlock()
        DispatchQueue.main.async { self.onStopped?(error) }
    }

    private func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if buffer.format.sampleRate == format.sampleRate,
           buffer.format.channelCount == format.channelCount,
           buffer.format.commonFormat == format.commonFormat,
           buffer.format.isInterleaved == format.isInterleaved {
            return buffer
        }
        if converter == nil || converter?.inputFormat != buffer.format || converter?.outputFormat != format {
            converter = AVAudioConverter(from: buffer.format, to: format)
        }
        guard let converter else {
            throw NSError(domain: "lectern", code: 3, userInfo: [NSLocalizedDescriptionKey: "could not convert system audio"])
        }
        let ratio = format.sampleRate / max(buffer.format.sampleRate, 1)
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(capacity, 1)) else {
            throw NSError(domain: "lectern", code: 4, userInfo: [NSLocalizedDescriptionKey: "could not convert system audio"])
        }
        var consumed = false
        var convError: NSError?
        let status = converter.convert(to: out, error: &convError) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        if status == .error {
            throw convError ?? NSError(domain: "lectern", code: 5, userInfo: [NSLocalizedDescriptionKey: "could not convert system audio"])
        }
        return out
    }

    private static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else { return nil }
        var stream = asbd.pointee
        guard let format = AVAudioFormat(streamDescription: &stream) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }

    private static func powerDB(_ buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return -160 }
        var peak: Float = 0
        if let data = buffer.floatChannelData {
            if buffer.format.isInterleaved {
                let ptr = data[0]
                for i in 0..<(frames * channels) { peak = max(peak, abs(ptr[i])) }
            } else {
                for c in 0..<channels {
                    let ptr = data[c]
                    for i in 0..<frames { peak = max(peak, abs(ptr[i])) }
                }
            }
        } else if let data = buffer.int16ChannelData {
            let scale: Float = 1 / 32768
            if buffer.format.isInterleaved {
                let ptr = data[0]
                for i in 0..<(frames * channels) { peak = max(peak, abs(Float(ptr[i]) * scale)) }
            } else {
                for c in 0..<channels {
                    let ptr = data[c]
                    for i in 0..<frames { peak = max(peak, abs(Float(ptr[i]) * scale)) }
                }
            }
        }
        if peak <= 1e-8 { return -160 }
        return 20 * log10(peak)
    }
}

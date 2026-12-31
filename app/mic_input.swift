// Microphone input for a lecture: pick a mic that hears the room, then record from that
// device. AirPods, smart glasses and other headsets stay available for playback; they are not used as
// the lecture mic while this Mac's own microphone, or a desk mic, is connected.
import AVFoundation
import CoreAudio
import CoreMedia
import Foundation

/// One Core Audio input. `transport` is the four-character code without padding (`bltn`, `blue`, `usb`).
struct MicInputDevice: Equatable {
    let uid: String
    let name: String
    let transport: String
    let manufacturer: String
}

enum MicInputKind: Int {
    case virtual = 0
    case wearable = 1
    case continuity = 2
    case otherRoom = 3
    case builtIn = 4
    case desk = 5
}

/// Headset, earbud and similar names. A USB headset is still a wearable, not a desk mic.
func micLooksLikeWearable(_ name: String) -> Bool {
    let n = name.lowercased()
    let needles = ["airpod", "beats", "headset", "headphone", "earpod", "earbud", "buds", "hands-free", "handsfree"]
    return needles.contains { n.contains($0) }
}

/// Display glasses connect over USB, so the transport alone would make them a desk mic. Their microphones are for the
/// voice of whoever wears them. The maker counts too: the name can be as plain as "USB Audio".
func micLooksLikeGlasses(_ device: MicInputDevice) -> Bool {
    let n = (device.name + " " + device.manufacturer).lowercased()
    return ["glasses", "nreal", "xreal", "viture", "rayneo", "tcl air", "rokid"].contains { n.contains($0) }
}

func micInputKind(_ device: MicInputDevice) -> MicInputKind {
    let transport = device.transport.trimmingCharacters(in: .whitespaces)
    let name = device.name.lowercased()
    if ["virt", "grup", "fgrp"].contains(transport) { return .virtual }
    if micLooksLikeWearable(device.name) || micLooksLikeGlasses(device) { return .wearable }
    if transport == "blue" || transport == "blea" {
        if name.contains("speakerphone") || name.contains("conference") { return .desk }
        return .wearable
    }
    if transport == "bltn" { return .builtIn }
    if ["usb", "thun", "pci", "1394"].contains(transport) { return .desk }
    if transport == "ccwd" || transport == "ccwl" { return .continuity }
    if device.uid == "BuiltInMicrophoneDevice" || name.contains("macbook") || name.contains("imac")
        || name.contains("mac mini") || name.contains("mac studio") || name.contains("mac pro") {
        return .builtIn
    }
    return .otherRoom
}

/// The lid switches off the microphone inside the Mac. A headset in the headphone socket is not that one.
func lidCutsOff(_ device: MicInputDevice) -> Bool {
    micInputKind(device) == .builtIn && device.uid != "BuiltInHeadphoneInputDevice"
}

/// Highest score first. Same kind keeps a stable name order.
func rankedMicInputs(_ devices: [MicInputDevice]) -> [MicInputDevice] {
    devices.sorted { a, b in
        let ka = micInputKind(a).rawValue, kb = micInputKind(b).rawValue
        if ka != kb { return ka > kb }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}

func preferredMicInput(_ devices: [MicInputDevice]) -> MicInputDevice? {
    rankedMicInputs(devices).first
}

/// The Settings choice if that input is connected, otherwise Automatic.
func chosenMicInput(_ devices: [MicInputDevice], uid: String) -> MicInputDevice? {
    if !uid.isEmpty, let match = devices.first(where: { $0.uid == uid }) { return match }
    return preferredMicInput(devices)
}

enum MicInput {
    static let defaultsKey = "micInputUID"

    static func chosenUID() -> String {
        UserDefaults.standard.string(forKey: defaultsKey) ?? ""
    }

    static func setChosenUID(_ uid: String) {
        UserDefaults.standard.set(uid, forKey: defaultsKey)
    }

    static func devices() -> [MicInputDevice] {
        coreAudioInputs()
    }

    static func preferred() -> MicInputDevice? {
        preferredMicInput(devices())
    }

    /// The input a recording will use: the Settings choice if it is connected, otherwise Automatic.
    static func selected() -> MicInputDevice? {
        chosenMicInput(devices(), uid: chosenUID())
    }

    /// Input volume of the mic a recording would use, 0…1. Nil when that device has no volume control.
    static func inputVolume() -> Float? {
        guard let uid = selected()?.uid, let id = coreAudioDeviceID(uid: uid) else { return nil }
        return readInputVolume(id)
    }

    static func inputVolumeSettable() -> Bool {
        guard let uid = selected()?.uid, let id = coreAudioDeviceID(uid: uid) else { return false }
        return inputVolumeElement(id) != nil
    }

    static func setInputVolume(_ value: Float) {
        guard let uid = selected()?.uid, let id = coreAudioDeviceID(uid: uid),
              let element = inputVolumeElement(id) else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: element)
        var v = max(0, min(1, value))
        AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    /// Capture device for this input, matching Core Audio's UID to AVCaptureDevice.uniqueID.
    static func captureDevice(for input: MicInputDevice) -> AVCaptureDevice? {
        audioCaptureDevices().first { $0.uniqueID == input.uid }
    }

    /// Capture devices Lectern can open. The Settings choice comes first when it is connected,
    /// then Automatic's ranking. Falls back to the system default.
    static func rankedCaptureDevices() -> [AVCaptureDevice] {
        let capture = audioCaptureDevices()
        var inputs = rankedMicInputs(devices())
        let uid = chosenUID()
        if !uid.isEmpty, let i = inputs.firstIndex(where: { $0.uid == uid }) {
            let chosen = inputs.remove(at: i)
            inputs.insert(chosen, at: 0)
        }
        var out: [AVCaptureDevice] = []
        for input in inputs {
            if let match = capture.first(where: { $0.uniqueID == input.uid }), !out.contains(where: { $0.uniqueID == match.uniqueID }) {
                out.append(match)
            }
        }
        for device in capture where !out.contains(where: { $0.uniqueID == device.uniqueID }) {
            out.append(device)
        }
        if out.isEmpty, let fallback = AVCaptureDevice.default(for: .audio) {
            out.append(fallback)
        }
        return out
    }

    static func audioCaptureDevices() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType]
        if #available(macOS 14.0, *) {
            types = [.microphone, .external]
        } else {
            types = [.builtInMicrophone, .externalUnknown]
        }
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .audio, position: .unspecified).devices
    }
}

/// How loud the sound is, in dB: the last buffer, and the loudest one since somebody last looked. A microphone hands over
/// a hundred buffers a second and Today draws ten bars, so without the second a syllable between two bars would not show.
/// When no more buffers come it is silent: the last one would otherwise count for the rest of the lecture.
/// Kept under the lock of its recorder.
struct SoundLevel {
    private var last: Float = -160
    private var loudest: Float?
    private var at = ProcessInfo.processInfo.systemUptime

    /// How long nothing has come, not even silence.
    var gap: TimeInterval { ProcessInfo.processInfo.systemUptime - at }
    var now: Float { gap < 1 ? last : -160 }

    mutating func heard(_ db: Float) {
        last = db
        at = ProcessInfo.processInfo.systemUptime
        loudest = max(loudest ?? db, db)
    }

    /// The loudest buffer since the last call. The last one again when none came in between.
    mutating func take() -> Float {
        defer { loudest = nil }
        return loudest ?? now
    }
}

/// Sound that could not be written. It counts for five seconds, because the recording goes on once there is room again.
/// (A write that works is no sign of that: on a full disk the AAC encoder still takes every second one.)
struct WriteFault {
    private let text: String
    private let at = ProcessInfo.processInfo.systemUptime

    init(_ error: Error) { text = error.localizedDescription }

    var current: String? { ProcessInfo.processInfo.systemUptime - at < 5 ? text : nil }
}

struct MicDisconnected: LocalizedError {
    let name: String
    var errorDescription: String? { "\(name) was disconnected." }
}

/// The microphone recorder, or a file standing in for it. Both write the same 48 kHz CAF.
protocol LectureRecorder: AnyObject {
    var deviceName: String { get }
    var averagePower: Float { get }
    /// The loudest sound since the last call, for the bars on Today.
    func takeLevel() -> Float
    var currentTime: TimeInterval { get }
    var writeError: String? { get }
    /// Seconds since the microphone last delivered anything. A muted one still delivers silence.
    var gap: TimeInterval { get }
    var onStopped: ((Error?) -> Void)? { get set }
    func start() throws
    func stop()
    /// Where in the recording these moments of the Mac's clock are.
    func seconds(at host: [Double]) -> [Double]
}

/// Records one microphone to a 48 kHz mono PCM CAF, metering like `AVAudioRecorder`.
final class MicRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, LectureRecorder {
    let url: URL
    let deviceName: String
    var onStopped: ((Error?) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "lectern.mic.session")
    private let captureQueue = DispatchQueue(label: "lectern.mic.capture")
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var accepting = false
    private var level = SoundLevel()
    private var framesWritten: Int64 = 0
    private var clock = RecordingClock()
    private var lastWriteError: WriteFault?
    private var processingFormat: AVAudioFormat

    init(url: URL, device: AVCaptureDevice) throws {
        self.url = url
        self.deviceName = device.localizedName
        guard let placeholder = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                              channels: 1, interleaved: false) else {
            throw NSError(domain: "lectern", code: 20,
                          userInfo: [NSLocalizedDescriptionKey: "could not make the microphone audio format"])
        }
        self.processingFormat = placeholder
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        super.init()
        try? FileManager.default.removeItem(at: url)
        // AVAudioFile writes through its processing format (float, deinterleaved), not the 16-bit CAF settings.
        let writer = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        file = writer
        processingFormat = writer.processingFormat
        session.beginConfiguration()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw NSError(domain: "lectern", code: 21,
                          userInfo: [NSLocalizedDescriptionKey: "could not open \(device.localizedName)"])
        }
        session.addInput(input)
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: captureQueue)
        guard session.canAddOutput(output) else {
            throw NSError(domain: "lectern", code: 22,
                          userInfo: [NSLocalizedDescriptionKey: "could not read \(device.localizedName)"])
        }
        session.addOutput(output)
        session.commitConfiguration()
        NotificationCenter.default.addObserver(
            self, selector: #selector(sessionFailed(_:)),
            name: Self.runtimeErrorNotification, object: session)
        // A session goes on without a word when its microphone is unplugged.
        NotificationCenter.default.addObserver(
            self, selector: #selector(deviceGone(_:)), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        uid = device.uniqueID
    }
    private var uid = ""

    @objc private func deviceGone(_ note: Notification) {
        guard (note.object as? AVCaptureDevice)?.uniqueID == uid else { return }
        lock.lock(); let was = accepting; accepting = false; lock.unlock()
        guard was else { return }
        DispatchQueue.main.async { self.onStopped?(MicDisconnected(name: self.deviceName)) }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private static let runtimeErrorNotification = Notification.Name("AVCaptureSessionRuntimeErrorNotification")

    var averagePower: Float {
        lock.lock(); defer { lock.unlock() }
        return level.now
    }

    func takeLevel() -> Float {
        lock.lock(); defer { lock.unlock() }
        return level.take()
    }

    var currentTime: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return Double(framesWritten) / 48_000
    }

    var writeError: String? {
        lock.lock(); defer { lock.unlock() }
        return lastWriteError?.current
    }

    var gap: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return level.gap
    }

    func start() throws {
        try sessionQueue.sync {
            lock.lock(); accepting = true; level = SoundLevel(); lastWriteError = nil; framesWritten = 0; clock = RecordingClock(); lock.unlock()
            session.startRunning()
            if !session.isRunning {
                lock.lock(); accepting = false; lock.unlock()
                throw NSError(domain: "lectern", code: 23,
                              userInfo: [NSLocalizedDescriptionKey: "could not start \(deviceName)"])
            }
        }
    }

    func stop() {
        lock.lock(); accepting = false; lock.unlock()
        sessionQueue.sync {
            if session.isRunning { session.stopRunning() }
        }
        captureQueue.sync {
            file = nil
            converter = nil
        }
        NotificationCenter.default.removeObserver(self, name: Self.runtimeErrorNotification, object: session)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock(); let go = accepting; lock.unlock()
        guard go, CMSampleBufferIsValid(sampleBuffer), CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { return }
        do {
            guard let pcm = Self.pcmBuffer(from: sampleBuffer), let file else { return }
            let converted = try convert(pcm, to: processingFormat)
            try file.write(from: converted)
            let db = Self.powerDB(converted)
            // The microphone's clock is its own, and runs a little faster or slower than the Mac's.
            var heard = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if let own = session.synchronizationClock { heard = CMSyncConvertTime(heard, from: own, to: CMClockGetHostTimeClock()) }
            lock.lock()
            level.heard(db)
            clock.heard(at: heard.seconds, seconds: Double(framesWritten) / 48_000)
            framesWritten += Int64(converted.frameLength)
            lock.unlock()
        } catch {
            lock.lock(); lastWriteError = WriteFault(error); lock.unlock()
        }
    }

    func seconds(at host: [Double]) -> [Double] {
        lock.lock(); defer { lock.unlock() }
        return host.compactMap { clock.seconds(at: $0) }
    }

    @objc private func sessionFailed(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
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
            throw NSError(domain: "lectern", code: 24,
                          userInfo: [NSLocalizedDescriptionKey: "could not convert microphone audio"])
        }
        let ratio = format.sampleRate / max(buffer.format.sampleRate, 1)
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(capacity, 1)) else {
            throw NSError(domain: "lectern", code: 25,
                          userInfo: [NSLocalizedDescriptionKey: "could not convert microphone audio"])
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
            throw convError ?? NSError(domain: "lectern", code: 26,
                                       userInfo: [NSLocalizedDescriptionKey: "could not convert microphone audio"])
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

/// Peak dB of a PCM buffer, same scale as `MicRecorder.averagePower`.
func lectureMicPowerDB(_ buffer: AVAudioPCMBuffer) -> Float {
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

/// Plays a saved audio file into the same 48 kHz CAF the microphone writes.
/// Realtime pacing matches a live mic; `--fast` writes as soon as the file can be read.
final class FileMicRecorder: NSObject, LectureRecorder {
    let url: URL
    let source: URL
    let deviceName: String
    var onStopped: ((Error?) -> Void)?
    var onFinished: (() -> Void)?
    var realtime = true
    var silenceAfterFile = true

    private let feedQueue = DispatchQueue(label: "lectern.file-mic")
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var accepting = false
    private var level = SoundLevel()
    private var framesWritten: Int64 = 0
    private var lastWriteError: WriteFault?
    private var processingFormat: AVAudioFormat
    private var finishedFile = false

    init(url: URL, source: URL) throws {
        self.url = url
        self.source = source
        self.deviceName = "File: \(source.lastPathComponent)"
        guard FileManager.default.isReadableFile(atPath: source.path) else {
            throw NSError(domain: "lectern", code: 30,
                          userInfo: [NSLocalizedDescriptionKey: "could not read \(source.lastPathComponent)"])
        }
        guard let placeholder = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                              channels: 1, interleaved: false) else {
            throw NSError(domain: "lectern", code: 31,
                          userInfo: [NSLocalizedDescriptionKey: "could not make the file-mic audio format"])
        }
        self.processingFormat = placeholder
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        super.init()
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        file = writer
        processingFormat = writer.processingFormat
        _ = try AVAudioFile(forReading: source)
    }

    var averagePower: Float {
        lock.lock(); defer { lock.unlock() }
        return level.now
    }

    func takeLevel() -> Float {
        lock.lock(); defer { lock.unlock() }
        return level.take()
    }

    var currentTime: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return Double(framesWritten) / 48_000
    }

    var writeError: String? {
        lock.lock(); defer { lock.unlock() }
        return lastWriteError?.current
    }

    var gap: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return level.gap
    }

    var fileDidFinish: Bool {
        lock.lock(); defer { lock.unlock() }
        return finishedFile
    }

    func start() throws {
        lock.lock()
        accepting = true
        level = SoundLevel()
        lastWriteError = nil
        framesWritten = 0
        finishedFile = false
        lock.unlock()
        feedQueue.async { [weak self] in self?.feed() }
    }

    func stop() {
        lock.lock(); accepting = false; lock.unlock()
        feedQueue.sync {
            file = nil
            converter = nil
        }
    }

    /// A file is not typed over. The test bed says where its keys are.
    func seconds(at host: [Double]) -> [Double] {
        guard let list = env["LECTERN_TEST_KEYS"], let text = try? String(contentsOfFile: list, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
    }

    private func feed() {
        let reader: AVAudioFile
        do {
            reader = try AVAudioFile(forReading: source)
        } catch {
            fail(error)
            return
        }
        let chunk: AVAudioFrameCount = 4096
        var begun = ProcessInfo.processInfo.systemUptime
        var played = 0.0
        /// Wait until the next piece is due. A pause as long as each piece would add up, because on a busy Mac every
        /// pause lasts longer than asked, and a lecture would take twice its time.
        func keepPace(_ seconds: Double) {
            guard realtime else { return }
            played += seconds
            let wait = played - (ProcessInfo.processInfo.systemUptime - begun)
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        }
        while true {
            lock.lock(); let go = accepting; lock.unlock()
            guard go else { return }
            // A microphone that stops delivering sound, or is unplugged, while such a file says so, for the test bed.
            if let gone = env["LECTERN_TEST_MIC_GONE"], let how = try? String(contentsOfFile: gone, encoding: .utf8) {
                if how.hasPrefix("unplugged") { fail(MicDisconnected(name: "The USB microphone")); return }
                Thread.sleep(forTimeInterval: 0.1)
                begun += 0.1
                continue
            }
            guard let input = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: chunk) else {
                fail(NSError(domain: "lectern", code: 32,
                             userInfo: [NSLocalizedDescriptionKey: "could not read \(source.lastPathComponent)"]))
                return
            }
            if reader.framePosition >= reader.length {
                input.frameLength = 0
            } else {
                do {
                    try reader.read(into: input, frameCount: chunk)
                } catch {
                    // AVAudioFile throws eofErr (-39) at the end of some files.
                    input.frameLength = 0
                }
            }
            if input.frameLength == 0 {
                lock.lock()
                let firstEnd = !finishedFile
                finishedFile = true
                let keepGoing = silenceAfterFile && accepting
                lock.unlock()
                if firstEnd { DispatchQueue.main.async { self.onFinished?() } }
                if !keepGoing { return }
                writeSilence(frames: 4800)
                keepPace(0.1)
                continue
            }
            do {
                try write(input)
            } catch {
                lock.lock(); lastWriteError = WriteFault(error); lock.unlock()
            }
            keepPace(Double(input.frameLength) / max(reader.processingFormat.sampleRate, 1))
        }
    }

    private func writeSilence(frames: AVAudioFrameCount) {
        guard let silent = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: frames) else { return }
        silent.frameLength = frames
        if let data = silent.floatChannelData {
            memset(data[0], 0, Int(frames) * MemoryLayout<Float>.size)
        }
        do { try writeConverted(silent) } catch {
            lock.lock(); lastWriteError = WriteFault(error); lock.unlock()
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer) throws {
        let converted = try convert(buffer, to: processingFormat)
        try writeConverted(converted)
    }

    private func writeConverted(_ converted: AVAudioPCMBuffer) throws {
        guard let file, converted.frameLength > 0 else { return }
        // A disk that is full for as long as there is such a file, for the test bed.
        if let full = env["LECTERN_TEST_MIC_ERROR"], currentTime > 3, let fault = try? String(contentsOfFile: full, encoding: .utf8) {
            throw NSError(domain: "lectern", code: 34, userInfo: [NSLocalizedDescriptionKey: fault])
        }
        try file.write(from: converted)
        let db = lectureMicPowerDB(converted)
        lock.lock()
        level.heard(db)
        framesWritten += Int64(converted.frameLength)
        lock.unlock()
    }

    private func fail(_ error: Error) {
        lock.lock(); accepting = false; lastWriteError = WriteFault(error); lock.unlock()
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
            throw NSError(domain: "lectern", code: 33,
                          userInfo: [NSLocalizedDescriptionKey: "could not convert file-mic audio"])
        }
        let ratio = format.sampleRate / max(buffer.format.sampleRate, 1)
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(capacity, 1)) else {
            throw NSError(domain: "lectern", code: 34,
                          userInfo: [NSLocalizedDescriptionKey: "could not convert file-mic audio"])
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
            throw convError ?? NSError(domain: "lectern", code: 35,
                                       userInfo: [NSLocalizedDescriptionKey: "could not convert file-mic audio"])
        }
        return out
    }
}

/// The microphone mode of macOS. Only the user can change it, in Control Center or the menu bar, and macOS keeps one
/// choice for each app. Voice Isolation is made for a call: it keeps the voice nearest to the Mac and filters out the rest,
/// which in a class is the lecturer. macOS applies it to plain recordings too, not only to calls.
enum MicMode: String {
    case standard, wideSpectrum = "wide_spectrum", voiceIsolation = "voice_isolation"

    static let warning = "Voice Isolation is on. It can filter out a lecturer across the room. Switch to Standard or Wide Spectrum."

    var title: String {
        switch self {
        case .standard: return "Standard"
        case .wideSpectrum: return "Wide Spectrum"
        case .voiceIsolation: return "Voice Isolation"
        }
    }

    /// The mode to show and to warn about. What is in use can differ from what was chosen when the microphone does not
    /// support it. Voice Isolation counts as on when either says so: a warning too many costs less than a lost lecture.
    static func deciding(chosen: MicMode, inUse: MicMode) -> MicMode {
        chosen == .voiceIsolation || inUse == .voiceIsolation ? .voiceIsolation : chosen
    }

    static var current: MicMode {
        if let test = testFile { return MicMode(rawValue: (try? String(contentsOf: test, encoding: .utf8)) ?? "") ?? .standard }
        return deciding(chosen: MicMode(AVCaptureDevice.preferredMicrophoneMode), inUse: MicMode(AVCaptureDevice.activeMicrophoneMode))
    }

    /// What Today and the menu bar say during a microphone recording. The warning goes before a message that something
    /// was saved or about the accurate pass, which Activity shows as well. It stays behind any other: a disk that is
    /// full is worse news.
    static func shown(_ message: String, isolated: Bool) -> String {
        isolated && (message.isEmpty || message.hasPrefix("Saved ") || message.hasPrefix("Accurate pass")) ? warning : message
    }

    /// Opens the choice in Control Center. An app cannot make it itself.
    static func choose() {
        if let test = testFile { try? Data().write(to: test.appendingPathExtension("asked")) }
        guard !stayingOutOfTheWay else { return }
        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
    }

    /// LECTERN_TEST_MIC_MODE names a file with the mode in it, so that a test can change it.
    private static var testFile: URL? { env["LECTERN_TEST_MIC_MODE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } }

    init(_ mode: AVCaptureDevice.MicrophoneMode) {
        switch mode {
        case .wideSpectrum: self = .wideSpectrum
        case .voiceIsolation: self = .voiceIsolation
        default: self = .standard
        }
    }
}

/// Ranking cases that need no hardware. Used by `--selftest-mic-input`.
func micInputSelftestProblems() -> [String] {
    func d(_ uid: String, _ name: String, _ transport: String) -> MicInputDevice {
        MicInputDevice(uid: uid, name: name, transport: transport, manufacturer: "Test")
    }
    let airpods = d("ap", "Julian's AirPods Pro", "blue")
    let builtIn = d("BuiltInMicrophoneDevice", "MacBook Pro Microphone", "bltn")
    let usb = d("usb-mic", "Yeti", "usb")
    let usbHeadset = d("usb-hs", "USB Headset", "usb")
    let glasses = d("usb-gl", "Nreal Air", "usb")
    let plainGlasses = MicInputDevice(uid: "usb-gl2", name: "USB Audio", transport: "usb", manufacturer: "XREAL")
    let metaGlasses = d("meta", "Ray-Ban Meta", "blue")
    let blackhole = d("bh", "BlackHole 2ch", "virt")
    let phone = d("iphone", "iPhone Microphone", "ccwl")
    let speaker = d("jabra", "Jabra Speakerphone", "blue")
    var problems: [String] = []
    func expect(_ devices: [MicInputDevice], _ name: String, _ label: String) {
        let got = preferredMicInput(devices)?.name ?? "none"
        if got != name { problems.append("\(label): expected \(name), got \(got)") }
    }
    var level = SoundLevel()
    for db in [-60, -12, -58] as [Float] { level.heard(db) }
    let read = [level.now, level.take(), level.take()]
    if read != [-58, -12, -58] { problems.append("a loud moment between two looks at the level: got \(read)") }
    expect([airpods, builtIn], builtIn.name, "AirPods connected")
    expect([airpods], airpods.name, "AirPods only")
    expect([builtIn], builtIn.name, "built-in only")
    expect([airpods, builtIn, usb], usb.name, "USB desk mic")
    expect([usbHeadset, builtIn, airpods], builtIn.name, "USB headset")
    expect([glasses, builtIn], builtIn.name, "USB display glasses")
    expect([plainGlasses, builtIn], builtIn.name, "USB glasses known by their maker")
    expect([metaGlasses, builtIn], builtIn.name, "Bluetooth glasses")
    expect([glasses, usb, builtIn], usb.name, "USB desk mic beside glasses")
    expect([glasses], glasses.name, "glasses only")
    expect([blackhole, builtIn, airpods], builtIn.name, "virtual device")
    expect([phone, builtIn], builtIn.name, "iPhone microphone")
    expect([airpods, speaker], speaker.name, "Bluetooth speakerphone")
    expect([blackhole], blackhole.name, "virtual only")
    expect([], "none", "no inputs")
    let chosenAirPods = chosenMicInput([airpods, builtIn], uid: airpods.uid)?.name ?? "none"
    if chosenAirPods != airpods.name {
        problems.append("Settings choice of AirPods: expected \(airpods.name), got \(chosenAirPods)")
    }
    let chosenGlasses = chosenMicInput([glasses, builtIn], uid: glasses.uid)?.name ?? "none"
    if chosenGlasses != glasses.name {
        problems.append("Settings choice of glasses: expected \(glasses.name), got \(chosenGlasses)")
    }
    let missing = chosenMicInput([airpods, builtIn], uid: "gone")?.name ?? "none"
    if missing != builtIn.name {
        problems.append("missing Settings choice should fall back to Automatic, got \(missing)")
    }
    let automatic = chosenMicInput([airpods, builtIn], uid: "")?.name ?? "none"
    if automatic != builtIn.name {
        problems.append("Automatic with AirPods connected: expected \(builtIn.name), got \(automatic)")
    }
    let modes: [(chosen: MicMode, inUse: MicMode, want: MicMode)] = [
        (.standard, .standard, .standard), (.wideSpectrum, .wideSpectrum, .wideSpectrum),
        (.wideSpectrum, .standard, .wideSpectrum), (.voiceIsolation, .voiceIsolation, .voiceIsolation),
        (.voiceIsolation, .standard, .voiceIsolation), (.standard, .voiceIsolation, .voiceIsolation),
    ]
    for m in modes where MicMode.deciding(chosen: m.chosen, inUse: m.inUse) != m.want {
        problems.append("microphone mode \(m.chosen.title), in use \(m.inUse.title): expected \(m.want.title)")
    }
    let failed = "Could not write the microphone: disk full"
    for (message, isolated, want) in [
        ("", true, MicMode.warning), ("", false, ""), (failed, true, failed), ("Accurate pass running", true, MicMode.warning),
        ("Accurate pass failed: see the log", true, MicMode.warning), ("Accurate pass finished", false, "Accurate pass finished"),
        ("Saved a.m4a into the Inbox", true, MicMode.warning), ("Saved a.m4a into the Inbox", false, "Saved a.m4a into the Inbox"),
    ] where MicMode.shown(message, isolated: isolated) != want {
        problems.append("microphone mode: with \(isolated ? "Voice Isolation" : "Standard") and “\(message)” Today says “\(MicMode.shown(message, isolated: isolated))”")
    }
    if MicMode(.voiceIsolation) != .voiceIsolation || MicMode(.wideSpectrum) != .wideSpectrum || MicMode(.standard) != .standard {
        problems.append("a microphone mode of macOS is read as another one")
    }
    return problems
}

// MARK: Core Audio

private func coreAudioInputs() -> [MicInputDevice] {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
        return []
    }
    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var ids = [AudioDeviceID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
        return []
    }
    return ids.compactMap { id in
        guard inputChannelCount(id) > 0 else { return nil }
        let uid = cfString(id, kAudioDevicePropertyDeviceUID) ?? ""
        let name = cfString(id, kAudioObjectPropertyName) ?? uid
        guard !uid.isEmpty else { return nil }
        return MicInputDevice(
            uid: uid,
            name: name,
            transport: fourCC(u32(id, kAudioDevicePropertyTransportType)),
            manufacturer: cfString(id, kAudioObjectPropertyManufacturer) ?? "")
    }
}

private func coreAudioDeviceID(uid: String) -> AudioDeviceID? {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
        return nil
    }
    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var ids = [AudioDeviceID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
        return nil
    }
    return ids.first { cfString($0, kAudioDevicePropertyDeviceUID) == uid }
}

private func inputVolumeElement(_ id: AudioDeviceID) -> UInt32? {
    for element: UInt32 in [kAudioObjectPropertyElementMain, 1] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: element)
        var settable: DarwinBoolean = false
        if AudioObjectHasProperty(id, &address),
           AudioObjectIsPropertySettable(id, &address, &settable) == noErr, settable.boolValue {
            return element
        }
    }
    return nil
}

private func readInputVolume(_ id: AudioDeviceID) -> Float? {
    guard let element = inputVolumeElement(id) else { return nil }
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyVolumeScalar,
        mScope: kAudioDevicePropertyScopeInput,
        mElement: element)
    var value: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
    return value
}

private func inputChannelCount(_ id: AudioDeviceID) -> Int {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreamConfiguration,
        mScope: kAudioDevicePropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
    let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
}

private func cfString(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
    return value.takeRetainedValue() as String
}

private func u32(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> UInt32 {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
    return value
}

private func fourCC(_ value: UInt32) -> String {
    let chars: [UInt8] = [
        UInt8((value >> 24) & 255),
        UInt8((value >> 16) & 255),
        UInt8((value >> 8) & 255),
        UInt8(value & 255),
    ]
    return String(bytes: chars, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
}

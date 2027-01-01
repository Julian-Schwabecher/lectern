// Readable audio for the draft that runs while a lecture is still recording.
// A growing .m4a has no index until Stop, so the microphone writes PCM CAF and
// system audio writes a PCM CAF sidecar. ffmpeg can read either file mid-class.
import AVFoundation
import Foundation

func ffmpegBinary() -> String {
    runtimeTool("ffmpeg", fallbacks: ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"])
}

/// The ffmpegs that make an m4a at the moment. They run beside the main thread, which can end them.
enum Conversions {
    struct Quitting: LocalizedError { var errorDescription: String? { "Lectern was quitting." } }
    private static let lock = NSLock()
    private static var running: [Process] = []
    private static var quitting = false
    static var ended: Bool { lock.withLock { quitting } }

    static func run(_ p: Process) throws {
        try lock.withLock {
            if quitting { throw Quitting() }
            try p.run()
            running.append(p)
        }
        p.waitUntilExit()
        lock.withLock { running.removeAll { $0 === p } }
        if ended { throw Quitting() }
    }

    /// The recording that is running needs the last room on the disk. What is being converted is saved as it was recorded, which takes none.
    static func makeRoom() { lock.withLock { running.forEach { $0.terminate() } } }

    /// Lectern ends. The next launch converts again, so nothing may take the ending of ffmpeg for a fault.
    static func end() {
        lock.withLock { quitting = true }
        makeRoom()
    }
}

/// Inbox archive: 48 kHz mono AAC, same as the old AVAudioRecorder file.
func cafToM4a(_ caf: URL, _ m4a: URL) throws {
    try? FileManager.default.removeItem(at: m4a)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: ffmpegBinary())
    p.arguments = ["-nostdin", "-y", "-i", caf.path, "-ac", "1", "-ar", "48000",
                   "-c:a", "aac", "-b:a", AudioPref.ffmpegBitRate, m4a.path]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try Conversions.run(p)
    guard p.terminationStatus == 0, FileManager.default.fileExists(atPath: m4a.path) else {
        throw NSError(domain: "lectern", code: 10,
                      userInfo: [NSLocalizedDescriptionKey: "could not write the Inbox m4a"])
    }
}

/// Empty headers left when a recording crashes on the first write are not recoverable audio.
func leftoverRecordingHasAudio(_ url: URL) -> Bool {
    if let audio = try? AVAudioFile(forReading: url), audio.length > 0 { return true }
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
    // A killed system-audio m4a can be unreadable until the index is rebuilt, so keep a
    // file that is larger than an empty header.
    if url.pathExtension.lowercased() == "m4a" { return size > 64 }
    return size > 4096
}

/// The readable copy that is written beside a system-audio recording. After a crash the recording itself has no index.
func liveCopy(of recording: URL) -> URL {
    recording.deletingPathExtension().appendingPathExtension("live.caf")
}

/// What to save of a recording: the file itself, or its live copy when only that can be read. A disk that is full at
/// the end leaves a system-audio recording without its index.
func readableRecording(_ recording: URL) -> URL {
    func reads(_ url: URL) -> Bool { ((try? AVAudioFile(forReading: url))?.length ?? 0) > 0 }
    let live = liveCopy(of: recording)
    return !reads(recording) && reads(live) ? live : recording
}

/// Says that the recording is in the Inbox, while its live copy is still being read for the draft.
func savedMark(for recording: URL) -> URL {
    recording.deletingPathExtension().appendingPathExtension("live.saved")
}

/// At launch: the live copies whose recordings were saved before Lectern quit, and an m4a that was not finished. Not one
/// that another Lectern is making.
func clearSavedCopies() {
    for name in (try? FileManager.default.contentsOfDirectory(atPath: lecternSupportDir.path)) ?? [] {
        if name.hasSuffix(".live.saved") {
            removeWork(String(name.dropLast("saved".count)) + "caf")
            removeWork(name)
        } else if name.hasSuffix(".saving.m4a"), !heldByAnotherLectern(readTicket(for: lecternSupportDir.appendingPathComponent(name.dropLast(".saving.m4a".count) + ".caf"))) {
            removeWork(name)
        }
    }
    func removeWork(_ name: String) { try? FileManager.default.removeItem(at: lecternSupportDir.appendingPathComponent(name)) }
}

/// What a crash left in the work folder, by name. A system-audio recording and its live copy are one recording. A live
/// copy whose recording was saved is not one.
func unsavedRecordings() -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: lecternSupportDir.path)) ?? []
    let saved = Set(names.filter { $0.hasSuffix(".live.saved") }.map { String($0.dropLast("saved".count)) + "caf" })
    let left = names.filter { ($0.hasSuffix(".m4a") || $0.hasSuffix(".caf")) && !$0.hasSuffix(".saving.m4a") && !saved.contains($0) }
        .filter { leftoverRecordingHasAudio(lecternSupportDir.appendingPathComponent($0)) }
        .map { ($0.hasSuffix(".live.caf") ? String($0.dropLast(".live.caf".count)) : ($0 as NSString).deletingPathExtension) }
    return Array(Set(left)).sorted()
}

/// 48 kHz mono PCM CAF. The header stays readable while samples are still arriving.
final class LiveCafWriter {
    let url: URL
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private let format: AVAudioFormat

    init(url: URL) throws {
        self.url = url
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        try? FileManager.default.removeItem(at: url)
        // AVAudioFile writes through its processing format (float, deinterleaved), not the 16-bit CAF settings.
        let writer = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        file = writer
        format = writer.processingFormat
    }

    func write(_ buffer: AVAudioPCMBuffer) throws {
        guard let file, buffer.frameLength > 0 else { return }
        let converted = try convert(buffer)
        guard converted.frameLength > 0 else { return }
        try file.write(from: converted)
    }

    func close() {
        file = nil
        converter = nil
    }

    private func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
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
            throw NSError(domain: "lectern", code: 12,
                          userInfo: [NSLocalizedDescriptionKey: "could not convert live audio"])
        }
        let ratio = format.sampleRate / max(buffer.format.sampleRate, 1)
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(capacity, 1)) else {
            throw NSError(domain: "lectern", code: 13,
                          userInfo: [NSLocalizedDescriptionKey: "could not convert live audio"])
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
            throw convError ?? NSError(domain: "lectern", code: 14,
                                       userInfo: [NSLocalizedDescriptionKey: "could not convert live audio"])
        }
        return out
    }
}

func readySidecar(for audio: URL) -> URL {
    audio.appendingPathExtension("ready")
}

func draftSidecar(for audio: URL) -> URL {
    audio.deletingPathExtension().appendingPathExtension("draft.json")
}

func draftPendingSidecar(for audio: URL) -> URL {
    audio.deletingPathExtension().appendingPathExtension("draft-pending")
}

/// The file with the words so far, which other tools can read. The transcriber takes it away, but only in the folder it works in.
func removeLiveWords(_ file: URL) {
    for url in [file, file.appendingPathExtension("tmp")] { try? FileManager.default.removeItem(at: url) }
}

func kickDraftAgent() {
    // A UI or flow test writes into a temp Meetings folder, and a test copy has background jobs of its own or none.
    // Do not wake the installed agent.
    if CommandLine.arguments.contains(where: { $0.hasPrefix("--uitest") }) || env["LAUNCH_AGENTS_DIR"] != nil { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = ["kickstart", "gui/\(getuid())/com.\(NSUserName()).meeting-transcriber"]
    try? p.run()
}

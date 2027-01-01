// What Lectern downloads for itself, in this order: its tools (Python and ffmpeg), the models a draft
// needs, the overnight pass's tools, and the overnight model. Set up… starts it, and every launch
// checks it again. One process runs at a time. One that stops is tried again by itself: after a
// while, when the network is back, and when the Mac wakes.
import Cocoa
import IOKit.ps
import Network

/// The models this Mac should have. An Intel Mac needs only the first two steps.
struct DownloadPlan: Equatable {
    var fast = ""
    var accurate = "off"
    var host = ""
    /// The last step to take. Before the models are chosen that is the tools.
    var upTo = DownloadStep.overnight
    /// The overnight pass runs on this Mac, so it needs its tools and its model here.
    var overnightHere: Bool { upTo == .overnight && accurate != "off" && host.isEmpty && !intelMac }
}

enum DownloadStep: Int, CaseIterable {
    case tools, draft, overnightTools, overnight
    /// Recordings can become transcripts once these two are done.
    var forDrafts: Bool { self == .tools || self == .draft }
}

enum DownloadTrouble: Equatable {
    case network        // nothing answers
    case metered        // a phone's hotspot or Low Data Mode: the overnight part is gigabytes, so it waits
    case disk(Int64)    // the free space it needs, in bytes
    case gone           // Hugging Face no longer has the version of a model that this Lectern uses
    case other          // the log says what
}

/// One of the two things that arrive: what a draft needs, and what the overnight pass needs.
struct DownloadPart: Equatable {
    var bytes: Int64 = 0
    var total: Int64 = 0
    var ready = false
    var fraction: Double { ready ? 1 : (total > 0 ? min(0.99, Double(bytes) / Double(total)) : 0) }
}

private let megabyte: Int64 = 1_000_000
/// Measured downloads that are not in the model catalogue: Python with ffmpeg and ffprobe, the
/// speaker labels, mlx-audio with what it needs (615 MB once installed), and the lecture namer.
private let toolsSize = (intelMac ? 105 : 80) * megabyte, speakersSize = (intelMac ? 33 : 36) * megabyte
private let overnightToolsSize = 106 * megabyte, namerSize = 351 * megabyte
private let overnightToolsInstalled = 750 * megabyte
/// With its downloads, which stay. The speech engine makes it too big for what is spared elsewhere.
private let toolsInstalled = intelMac ? 426 * megabyte : toolsSize
/// What a download leaves free: four hours of recording, which is about 0.4 GB an hour until it is saved.
private let spare = 2_000 * megabyte

/// mlx-audio with Cohere Transcribe 2 in Application Support/Lectern/venv, as install-accurate.sh leaves it.
/// While that script works, or after it was cut off, its marker says the tools are not complete. Neither are they
/// without the Python they were made with, such as Homebrew's.
func accurateToolsReady() -> Bool {
    if FileManager.default.fileExists(atPath: lecternSupportDir.appendingPathComponent("venv/.installing").path) { return false }
    guard FileManager.default.isExecutableFile(atPath: venvPython()) else { return false }
    let lib = lecternSupportDir.appendingPathComponent("venv/lib")
    let versions = (try? FileManager.default.contentsOfDirectory(atPath: lib.path)) ?? []
    return versions.contains {
        FileManager.default.fileExists(atPath: lib.appendingPathComponent("\($0)/site-packages/mlx_audio/stt/models/cohere_asr_v2").path)
    }
}

func freeDiskBytes(at folder: URL = home) -> Int64 {
    // LECTERN_TEST_FREE is a number of bytes, or a file with one, for the test bed.
    if let test = env["LECTERN_TEST_FREE"], !test.isEmpty {
        return Int64((test.hasPrefix("/") ? (try? String(contentsOfFile: test, encoding: .utf8)) ?? "" : test).trimmingCharacters(in: .whitespacesAndNewlines)) ?? .max
    }
    let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
    return freeSpace(values?.volumeAvailableCapacityForImportantUsage, values?.volumeAvailableCapacity)
}

/// `important` counts what macOS would clear away for a download. It knows that only for the startup disk, and says 0 on every other.
func freeSpace(_ important: Int64?, _ plain: Int?) -> Int64 {
    guard important != nil || plain != nil else { return .max }
    return max(important ?? 0, Int64(plain ?? 0))
}

/// Plugged in, or a Mac with no battery.
func onMainsPower() -> Bool {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
    return type as String != kIOPSBatteryPowerValue
}

/// How many bytes a step fetches. Model sizes come from the catalogue.
func downloadSize(_ step: DownloadStep, _ plan: DownloadPlan, naming: Bool) -> Int64 {
    let catalog = loadModelCatalog()
    func model(_ list: [ModelOption]?, _ id: String) -> Int64 {
        Int64(list?.first { $0.id == id }?.diskMB ?? 0) * megabyte
    }
    switch step {
    case .tools: return toolsSize
    case .draft: return model(catalog?.fast, resolvedDraftModelId(plan.fast)) + speakersSize
    case .overnightTools: return plan.overnightHere ? overnightToolsSize : 0
    case .overnight: return plan.overnightHere ? model(catalog?.accurate, plan.accurate) + (naming ? namerSize : 0) : 0
    }
}

/// What a step takes on the disk in the end.
private func unpackedSize(_ step: DownloadStep, _ plan: DownloadPlan, naming: Bool) -> Int64 {
    step == .overnightTools ? overnightToolsInstalled : step == .tools ? toolsInstalled : downloadSize(step, plan, naming: naming)
}

/// Everything a choice of models fetches on a Mac that has none of it. Another machine that does the overnight
/// pass has its own copy of that model.
func downloadTotal(fast: String, accurate: String, host: String = "") -> Int64 {
    let plan = DownloadPlan(fast: fast, accurate: accurate, host: host)
    return DownloadStep.allCases.reduce(0) { $0 + downloadSize($1, plan, naming: true) }
}

/// What a step still brings. The sizes in the catalogue are rounded, and a complete overnight model from another program can be
/// some files short of it, so a small rest is nothing.
private func rest(_ step: DownloadStep, _ size: Int64, here: Int64) -> Int64 {
    size - here > (step == .overnight ? 100 : 20) * megabyte ? size - here : 0
}

/// The room it still takes on this disk, unpacked and with some to spare. 0 when it is all here.
func downloadRoom(fast: String, accurate: String) -> Int64 {
    let plan = DownloadPlan(fast: fast, accurate: accurate)
    var room: Int64 = 0
    for step in DownloadStep.allCases {
        if step == .tools && runtimeReady() || step == .overnightTools && (!plan.overnightHere || accurateToolsReady()) { continue }
        let size = unpackedSize(step, plan, naming: true)
        room += rest(step, size, here: bytesOnDisk(step, plan, naming: true))
    }
    return room > 0 ? room + spare + 200 * megabyte : 0
}

/// "5.4 GB", "2 GB", "0.6 GB".
func roundedSize(_ bytes: Int64) -> String {
    let gb = (Double(bytes) / 100_000_000).rounded() / 10
    return gb == gb.rounded() ? "\(Int(gb)) GB" : "\(gb) GB"
}

/// Room that is needed is rounded up and room there is down, or a Mac could read that it needs 1.0 GB and has 1.0 GB.
func roundedRoom(_ bytes: Int64, _ rule: FloatingPointRoundingRule) -> Int64 {
    if bytes == .max { return bytes }
    let unit = bytes < 1_000_000_000 ? 1_000_000.0 : 100_000_000.0
    return Int64((Double(bytes) / unit).rounded(rule) * unit)
}

/// The files of a model in Hugging Face's folder, unfinished ones too. They can be links into a folder that all
/// models share. What is in snapshots/ is only names for them.
private func hubFiles(_ repo: String?, _ hub: URL) -> [URL] {
    guard let repo, !repo.isEmpty else { return [] }
    let blobs = hub.appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))/blobs")
    return (try? FileManager.default.contentsOfDirectory(at: blobs, includingPropertiesForKeys: nil)) ?? []
}

func hubBytes(_ repo: String?, hub: URL = huggingFaceHubDir()) -> Int64 {
    hubFiles(repo, hub).reduce(0) { $0 + setupFolderBytes($1) }
}

/// What stopped downloads of the other overnight models left. models.py deletes it before it fetches this one,
/// so it counts as free.
func hubLeftovers(_ plan: DownloadPlan, hub: URL = huggingFaceHubDir()) -> Int64 {
    (loadModelCatalog()?.accurate ?? []).filter { $0.id != plan.accurate }
        .flatMap { hubFiles($0.mlx, hub) }.filter { $0.pathExtension == "part" }
        .reduce(0) { $0 + setupFolderBytes($1) }
}

/// What a step has put on disk so far, unfinished files included.
private func bytesOnDisk(_ step: DownloadStep, _ plan: DownloadPlan, naming: Bool) -> Int64 {
    let fluid = fluidAudioModelsDir()
    switch step {
    case .tools:
        return setupFolderBytes(runtimeDir().appendingPathComponent("cache"))
    case .draft:
        // An Intel Mac's files are in a folder of their own, beside those a Mac with Apple Silicon can have left here.
        if intelMac {
            return [draftModelFolder(resolvedDraftModelId(plan.fast)), "speaker-diarization"]
                .reduce(0) { $0 + setupFolderBytes(fluid.appendingPathComponent("\($1)/onnx")) }
        }
        let speakers = currentDiarizer() == "nemotron"
            ? ["nemotron-3-diarization", "nemotron-3-diarization-coreml"] : ["speaker-diarization", "speaker-diarization-coreml"]
        return ([draftModelFolder(resolvedDraftModelId(plan.fast))] + speakers)
            .reduce(0) { $0 + setupFolderBytes(fluid.appendingPathComponent($1)) }
    case .overnightTools:
        return 0   // pip installs everything at the end, so there is nothing to watch
    case .overnight:
        return hubBytes(loadModelCatalog()?.accurate.first { $0.id == plan.accurate }?.mlx)
            + (naming ? hubBytes("mlx-community/Qwen3-0.6B-4bit") : 0)
    }
}

/// The command for one step, writing into Lectern's log.
private func downloadCommand(_ step: DownloadStep, _ plan: DownloadPlan, naming: Bool) -> Process {
    let p = Process()
    var e = env
    e["PATH"] = pipelinePATH()
    e["LECTERN_SUPPORT"] = lecternSupportDir.path
    switch step {
    case .tools, .overnightTools:
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [pipelineDir.appendingPathComponent(step == .tools ? "install-runtime.sh" : "install-accurate.sh").path]
    case .draft, .overnight:
        p.executableURL = URL(fileURLWithPath: runtimePython())
        p.arguments = [modelsScript().path, "download", step == .draft ? "--draft" : "--overnight",
                       "--fast", plan.fast, "--accurate", plan.accurate, "--host", plan.host]
            + (naming && step == .overnight && plan.overnightHere ? ["--namer"] : [])
        e["MODEL_CATALOG"] = modelCatalogURL().path
        e["MODEL_CONFIG"] = modelChoiceURL().path
        if !intelMac { e["FLUIDAUDIO_BIN"] = fluidBinary() }
        e["VENV_PYTHON"] = venvPython()
        e["DIARIZER"] = currentDiarizer()
        e["ACCURATE_HOST"] = plan.host
        e["HF_HUB_DISABLE_TELEMETRY"] = "1"
        e["PYTHONUNBUFFERED"] = "1"
        e["ROOM_CHECKED"] = "1"     // the step has room. Without this models.py looks at every file itself.
    }
    p.environment = e
    p.currentDirectoryURL = lecternSupportDir
    if !FileManager.default.fileExists(atPath: logURL.path) { FileManager.default.createFile(atPath: logURL.path, contents: nil) }
    if let log = try? FileHandle(forWritingTo: logURL) {
        log.seekToEndOfFile()
        p.standardOutput = log
        p.standardError = log
    }
    return p
}

final class Downloads {
    private(set) var plan: DownloadPlan?
    private(set) var running: DownloadStep?
    private(set) var trouble: DownloadTrouble?
    /// Fetch the model that names lectures too. Only for a first setup: later someone may have removed it.
    var naming = false
    /// A step has finished.
    var onDone: (DownloadStep) -> Void = { _ in }

    // The self-test replaces these.
    var toolsReady: () -> Bool = runtimeReady
    var overnightToolsReady: () -> Bool = accurateToolsReady
    var command: (DownloadStep, DownloadPlan, Bool) -> Process = downloadCommand
    var onDisk: (DownloadStep, DownloadPlan, Bool) -> Int64 = bytesOnDisk
    var freeBytes: () -> Int64 = { freeDiskBytes() }
    var leftovers: (DownloadPlan) -> Int64 = { hubLeftovers($0) }
    lazy var isOnline: () -> Bool = { [unowned self] in self.online }
    lazy var isMetered: () -> Bool = { [unowned self] in self.metered }
    /// Seconds before each new try. The last one repeats.
    var retryAfter: [TimeInterval] = [15, 60, 300, 1800]

    private var process: Process?
    private var done: Set<DownloadStep> = []
    private var stopping = false
    private var tries = 0
    private var hadAtStart: Int64 = 0           // on disk when this try began
    private var retryTimer: Timer?
    private var startedAt = Date.distantPast
    private var grewAt = Date.distantPast
    private var awake: NSObjectProtocol?
    private var powerTimer: Timer?
    private var wakeWatch: NSObjectProtocol?
    private let network = NWPathMonitor()
    private var watching = false
    private var online = true
    private var metered = false
    private var anyNetwork = false              // someone said to go on over this hotspot
    private var counted: [DownloadStep: Int64] = [:]
    private var counting = false
    private var samples: [(at: Date, bytes: Int64)] = []

    deinit {
        if let wakeWatch { NSWorkspace.shared.notificationCenter.removeObserver(wakeWatch) }
        network.cancel()
    }

    // MARK: what is wanted

    /// Fetch what this choice needs. What is here already is not fetched again, and a model that was just
    /// unchosen stops arriving. `recheck`: its files may have been removed since it was last looked at.
    /// `anyNetwork`: someone picked a model just now, so it comes over a hotspot too.
    func want(_ new: DownloadPlan, recheck: Bool = false, anyNetwork: Bool = false) {
        let old = plan
        if anyNetwork, isMetered() { self.anyNetwork = true }   // for this hotspot, not for one later on
        let fastChanged = old?.fast != new.fast
        let nightChanged = old?.accurate != new.accurate || old?.host != new.host
        plan = new
        if recheck || fastChanged { done.remove(.draft) }
        if recheck || nightChanged { done.remove(.overnight) }
        if fastChanged || nightChanged { counted = [:]; samples = [] }
        watch()
        // A new draft model goes first. What has arrived of the overnight model stays, and goes on after it.
        let unwanted = (running == .draft && fastChanged) || (running == .overnight && (nightChanged || fastChanged))
            || (running == .overnightTools && !new.overnightHere) || (running?.rawValue ?? 0) > new.upTo.rawValue
        if unwanted { stopProcess() } else { retryNow() }
    }

    /// Someone asked, the network is back, or the Mac woke: don't wait for the timer.
    func retryNow() {
        tries = 0
        advance()
    }

    /// Try again, or Download now while it waits for another network.
    func askAgain() {
        if trouble == .metered { anyNetwork = true }
        retryNow()
    }

    /// The app quits. What has arrived stays, and the next launch goes on from there.
    func stop() {
        plan = nil
        retryTimer?.invalidate(); retryTimer = nil
        stopProcess()
        keepAwake()
    }

    var draftsReady: Bool { toolsReady() && done.contains(.draft) }
    var allReady: Bool { process == nil && plan.map { nextStep($0) == nil } ?? false }

    // MARK: one step after the other

    private func nextStep(_ plan: DownloadPlan) -> DownloadStep? {
        if !toolsReady() { return .tools }
        if plan.upTo == .tools { return nil }
        if !done.contains(.draft) { return .draft }
        if plan.upTo == .draft || intelMac { return nil }   // an Intel Mac has no pass after that one
        if plan.overnightHere, !overnightToolsReady() { return .overnightTools }
        return done.contains(.overnight) ? nil : .overnight
    }

    private func advance() {
        guard process == nil, let plan else { return }
        retryTimer?.invalidate(); retryTimer = nil
        guard let step = nextStep(plan) else {
            trouble = nil
            naming = false
            keepAwake()
            return
        }
        if !step.forDrafts, isMetered(), !anyNetwork, missing(step, plan) > 0 { fail(.metered); return }
        if let short = missingSpace(step, plan) { fail(.disk(short)); return }
        hadAtStart = onDisk(step, plan, naming)
        let p = command(step, plan, naming)
        p.terminationHandler = { [weak self] p in DispatchQueue.main.async { self?.ended(step, p) } }
        do { try p.run() } catch { fail(.other); return }
        process = p
        running = step
        startedAt = Date()
        grewAt = startedAt
        samples = []
        keepAwake()
    }

    private func ended(_ step: DownloadStep, _ p: Process) {
        guard process === p else { return }
        process = nil
        running = nil
        if stopping {
            stopping = false
            advance()
            return
        }
        let came = step == .tools ? toolsReady() : (step == .overnightTools ? overnightToolsReady() : true)
        guard p.terminationReason == .exit, p.terminationStatus == 0, came else {
            // Something arrived before it was cut off, so the next try doesn't have to wait longer than the last.
            if let plan, onDisk(step, plan, naming) > hadAtStart { tries = 0 }
            fail(reason(step, p))
            return
        }
        done.insert(step)
        trouble = nil
        tries = 0
        onDone(step)
        advance()
    }

    /// It may have ended by itself a moment ago. That counts as stopped too: what it fetched is not what is wanted now.
    private func stopProcess() {
        guard let p = process, !stopping else { return }
        stopping = true
        // Its curl or pip too. Process gives every child a group of its own.
        if p.isRunning, kill(-p.processIdentifier, SIGTERM) != 0 { p.terminate() }
    }

    // MARK: trouble

    private func fail(_ why: DownloadTrouble) {
        trouble = why
        var wait = retryAfter[min(tries, retryAfter.count - 1)]
        // Space is made by hand and a hotspot is left by hand. Looking is free.
        switch why {
        case .disk, .metered: wait = min(retryAfter.last ?? 60, 60)
        default: break
        }
        tries += 1
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in self?.advance() }
        keepAwake()
    }

    /// The installers and models.py end with 75 when nothing answers and 28 when the disk is full, and models.py with 69 when
    /// the version of a model that it wants is gone.
    private func reason(_ step: DownloadStep, _ p: Process) -> DownloadTrouble {
        if let plan, let short = missingSpace(step, plan) { return .disk(short) }
        if p.terminationReason == .exit, p.terminationStatus == 28, let plan { return .disk(missing(step, plan) + spare) }
        if p.terminationReason == .exit, p.terminationStatus == 75 { return .network }
        if p.terminationReason == .exit, p.terminationStatus == 69 { return .gone }
        return isOnline() ? .other : .network
    }

    /// What a step still brings, unpacked. 0 when it only checks what is here already, or has nothing to fetch, and then it
    /// takes neither room nor a network.
    private func missing(_ step: DownloadStep, _ plan: DownloadPlan) -> Int64 {
        let size = unpackedSize(step, plan, naming: naming)
        return rest(step, size, here: onDisk(step, plan, naming))
    }

    /// The room a step needs, with some to spare, when this Mac doesn't have it.
    private func missingSpace(_ step: DownloadStep, _ plan: DownloadPlan) -> Int64? {
        let left = missing(step, plan)
        guard left > 0 else { return nil }
        return freeBytes() < left + spare - (step == .overnight ? leftovers(plan) : 0) ? left + spare : nil
    }

    private func watch() {
        guard !watching else { return }
        watching = true
        network.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let wasOnline = self.online, wasMetered = self.metered
            self.online = path.status == .satisfied
            self.metered = path.isExpensive || path.isConstrained
            if self.online, !self.metered { self.anyNetwork = false }   // that was about the hotspot
            if self.online, !wasOnline || (wasMetered && !self.metered) { self.tryAgainSoon(2) }
            if self.metered, !wasMetered { self.leaveMetered() }
        }
        network.start(queue: .main)
        wakeWatch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.tryAgainSoon(5)
        }
    }

    /// The Mac moved to a hotspot while the overnight part was arriving.
    func leaveMetered() {
        if let running, !running.forDrafts, !anyNetwork { stopProcess() }
    }

    private func tryAgainSoon(_ seconds: TimeInterval) {
        guard trouble != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.trouble != nil else { return }
            self.retryNow()
        }
    }

    /// A sleeping Mac downloads nothing. The overnight model is large, so on battery it doesn't hold the Mac awake.
    private func keepAwake() {
        let hold = process != nil && (running?.forDrafts == true || onMainsPower())
        if hold, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Downloading what Lectern needs")
        } else if !hold, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
        if process == nil {
            powerTimer?.invalidate(); powerTimer = nil
        } else if powerTimer == nil {
            powerTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.keepAwake() }
        }
    }

    // MARK: how far it is

    /// Both parts as they are on disk; nil when the overnight pass needs nothing here. Adding up folders takes
    /// a moment, so that happens off the main thread and this answers with the last count.
    func parts() -> (drafts: DownloadPart, overnight: DownloadPart?) {
        count()
        guard let plan else { return (DownloadPart(), nil) }
        func part(_ steps: [DownloadStep], ready: Bool) -> DownloadPart {
            let total = steps.reduce(0) { $0 + downloadSize($1, plan, naming: naming) }
            return DownloadPart(bytes: ready ? total : min(total, steps.reduce(0) { $0 + bytes($1, plan) }), total: total, ready: ready)
        }
        let drafts = part([.tools, .draft], ready: draftsReady)
        guard plan.overnightHere else { return (drafts, nil) }
        return (drafts, part([.overnightTools, .overnight], ready: draftsReady && nextStep(plan) == nil))
    }

    private func bytes(_ step: DownloadStep, _ plan: DownloadPlan) -> Int64 {
        let size = downloadSize(step, plan, naming: naming)
        if done.contains(step) || (step == .tools && toolsReady()) || (step == .overnightTools && overnightToolsReady()) { return size }
        return min(size, counted[step] ?? 0)
    }

    private func count() {
        guard !counting, let plan else { return }
        counting = true
        let naming = naming, onDisk = onDisk, step = running
        let steps = DownloadStep.allCases.filter { !done.contains($0) }
        DispatchQueue.global(qos: .utility).async {
            let found = Dictionary(uniqueKeysWithValues: steps.map { ($0, onDisk($0, plan, naming)) })
            DispatchQueue.main.async {
                self.counting = false
                guard self.plan == plan else { return }
                let before = step.flatMap { self.counted[$0] } ?? 0
                self.counted.merge(found) { _, new in new }
                guard let step, step == self.running, let now = found[step] else { return }
                if now > before {
                    self.grewAt = Date()
                    self.trouble = nil   // it moves again
                }
                self.samples = self.samples.filter { $0.at.timeIntervalSinceNow > -40 } + [(Date(), now)]
            }
        }
    }

    /// Nothing has arrived for a while. pip is silent until it is done, and at the end of a model its files are
    /// checked and tried, so those moments don't count.
    var stalled: Bool {
        guard let running, let plan, running != .overnightTools else { return false }
        let size = downloadSize(running, plan, naming: naming)
        return Date().timeIntervalSince(grewAt) > 15 && Double(bytes(running, plan)) < 0.97 * Double(size)
    }

    /// Seconds until the part that is arriving is complete, from the last half minute.
    var secondsLeft: Double? {
        guard let running, let plan, !stalled else { return nil }
        let steps: [DownloadStep] = running.forDrafts ? [.tools, .draft] : [.overnightTools, .overnight]
        let left = steps.reduce(0) { $0 + downloadSize($1, plan, naming: naming) - bytes($1, plan) }
        return downloadSecondsLeft(samples.map { ($0.at.timeIntervalSinceReferenceDate, $0.bytes) }, left: left)
    }

    /// The part on its way, or still to come: what a transcript needs, then the overnight pass's files.
    var current: DownloadPart {
        let both = parts()
        return draftsReady ? both.overnight ?? both.drafts : both.drafts
    }

    /// What stopped it, until it moves again. pip shows nothing before it is done, so for its next try that is over at once.
    var stoppedBy: DownloadTrouble? { running == .overnightTools ? nil : trouble }

    /// One sentence on what is on its way. nil when there is nothing to say: checking what is here already takes a
    /// second at every launch, and that is not worth a line. `exact` adds the amount, which changes all the time.
    func line(exact: Bool = false) -> String? {
        guard plan != nil, trouble != nil || (running != nil && Date().timeIntervalSince(startedAt) > (exact ? 0.5 : 4)) else { return nil }
        let part = current   // counts, for the time left and to see that a new try moves
        if let stoppedBy {
            // The window asks every second, and macOS can take a tenth of a second to add up what it could clear away.
            var free: Int64 = 0
            if case .disk = stoppedBy { free = freeBytes() }
            return downloadSentence(night: draftsReady, stoppedBy, free: free)
        }
        var how: [String] = []
        if exact, part.bytes > 0 { how.append("\(formatDownloadBytes(part.bytes)) of \(formatDownloadBytes(part.total))") }
        if stalled { how.append("waiting for the network") } else if let left = secondsLeft { how.append(downloadTimeText(left)) }
        return downloadSentence(night: draftsReady, nil, how: how)
    }
}

/// `night`: what transcripts need is here, and the overnight part is next.
func downloadSentence(night: Bool, _ trouble: DownloadTrouble?, free: Int64 = 0, how: [String] = []) -> String {
    let what = night ? "the overnight model" : "what transcripts need"
    switch trouble {
    case .network: return "Waiting for the network to download \(what)."
    case .metered: return "The overnight model waits, because this Mac is on a hotspot or in Low Data Mode."
    case .disk(let needed):
        return "\(night ? "The overnight model needs" : "Transcripts need") \(formatDownloadBytes(roundedRoom(needed, .up))) of free space, and this Mac has \(formatDownloadBytes(roundedRoom(free, .down)))."
    case .gone: return "Lectern could not download \(what), because Hugging Face no longer has the version that this Lectern uses. An update of Lectern can bring another one."
    case .other: return "Lectern could not download \(what), and tries again by itself. Details are in the log."
    case nil: return "Downloading \(what)" + (how.isEmpty ? "." : ": \(how.joined(separator: ", ")).")
    }
}

/// Seconds left at the pace of these counts. nil until there are ten seconds of them, or when nothing arrives.
func downloadSecondsLeft(_ samples: [(at: TimeInterval, bytes: Int64)], left: Int64) -> Double? {
    guard let first = samples.first, let last = samples.last, last.at - first.at >= 10, last.bytes > first.bytes else { return nil }
    return Double(left) / (Double(last.bytes - first.bytes) / (last.at - first.at))
}

func downloadTimeText(_ seconds: Double) -> String {
    let minutes = Int((seconds / 60).rounded(.up))
    if minutes <= 1 { return "less than a minute left" }
    if minutes < 55 { return "about \(minutes) minutes left" }
    let hours = Int((seconds / 3600).rounded())
    return hours <= 1 ? "about an hour left" : "about \(hours) hours left"
}

// MARK: self-test

/// The order of the steps, and what happens when one fails, is not wanted any more, or has no room. The
/// steps are small shell commands here, so nothing is downloaded.
func runDownloadsSelftest(_ out: URL) {
    var lines: [String] = []
    func check(_ name: String, _ ok: Bool) { lines.append("\(ok ? "ok" : "FAILED") \(name)") }
    let box = FileManager.default.temporaryDirectory.appendingPathComponent("downloads-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: box) }
    func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: box.appendingPathComponent(name).path) }
    func wait(_ seconds: TimeInterval = 5, _ done: () -> Bool) {
        let end = Date() + seconds
        while !done(), Date() < end { RunLoop.main.run(until: Date() + 0.02) }
    }
    /// `says` maps a step to its shell line. Each one leaves a file named after what it fetched.
    func fresh(_ says: @escaping (DownloadStep, DownloadPlan) -> String = { "touch \($0)-\($1.accurate)" }) -> Downloads {
        let d = Downloads()
        d.toolsReady = { has("tools") }
        d.overnightToolsReady = { has("night-tools") }
        d.onDisk = { _, _, _ in 0 }
        d.freeBytes = { .max }
        d.leftovers = { _ in 0 }
        d.isOnline = { true }
        d.isMetered = { false }
        d.retryAfter = [0.1, 0.1, 30]
        d.command = { step, plan, _ in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            let also = step == .tools ? "touch tools; " : (step == .overnightTools ? "touch night-tools; " : "")
            p.arguments = ["-fc", also + says(step, plan)]
            p.currentDirectoryURL = box
            return p
        }
        return d
    }
    func clean() { for f in (try? FileManager.default.contentsOfDirectory(atPath: box.path)) ?? [] { try? FileManager.default.removeItem(at: box.appendingPathComponent(f)) } }
    let plan = DownloadPlan(fast: "cohere-nano", accurate: "cohere2", host: "")

    var order: [DownloadStep] = [], readyAt: [Bool] = []
    var d = fresh()
    d.onDone = { [unowned d] in order.append($0); readyAt.append(d.draftsReady) }
    d.want(plan)
    wait { d.allReady }
    check("the steps run in order", order == DownloadStep.allCases)
    check("drafts are ready before the overnight part", readyAt == [false, true, true, true])
    order = []
    d.want(plan)
    wait(0.3) { false }
    check("what is here is not fetched again", order.isEmpty && d.allReady)
    d.want(plan, recheck: true)
    wait { d.allReady }
    check("a recheck looks at the models again", order == [.draft, .overnight])
    clean()

    order = []
    d = fresh()
    d.onDone = { order.append($0) }
    d.want(DownloadPlan(fast: "cohere-nano", accurate: "cohere2", upTo: .tools))
    wait { d.allReady }
    check("before a model is chosen only the tools are fetched", order == [.tools] && !d.draftsReady)
    clean()

    d = fresh { step, _ in step == .draft ? "[[ -e twice ]] && exit 0; [[ -e once ]] && touch twice; touch once; exit 75" : "true" }
    d.retryAfter = [1, 1, 30]   // long enough to be seen on a busy Mac
    d.want(plan)
    wait { d.trouble != nil }
    check("no answer is called the network", d.trouble == .network && d.running == nil)
    var looked = 0
    d.freeBytes = { looked += 1; return .max }
    check("and its line does not ask for the free space, which takes macOS a while", d.line() == "Waiting for the network to download what transcripts need." && looked == 0)
    wait { d.allReady }
    check("and is tried again by itself", d.allReady && d.trouble == nil && has("twice"))
    clean()

    d = fresh { step, _ in step == .overnightTools ? "exit 1" : "true" }
    d.want(plan)
    wait { d.trouble != nil }
    check("another failure is not called the network", d.trouble == .other)
    check("and leaves drafts working", d.draftsReady)
    check("with a line for the main window", d.line()?.hasPrefix("Lectern could not download the overnight model") == true)
    d.want(DownloadPlan(fast: "cohere-nano", accurate: "off", host: ""))
    wait { d.allReady }
    check("without the overnight pass there is nothing left", d.allReady && d.parts().overnight == nil)
    clean()

    // A step that would run for a minute, with a child of its own, as curl is.
    d = fresh { step, plan in step == .overnight && plan.accurate == "cohere2" ? "echo $$ > pid.new; /bin/mv pid.new pid; /bin/sleep 61; true" : "touch \(step)-\(plan.accurate)" }
    d.want(plan)
    wait { d.running == .overnight && has("pid") }
    let pid = Int32((try? String(contentsOf: box.appendingPathComponent("pid"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
    d.want(DownloadPlan(fast: "cohere-nano", accurate: "cohere-nano", host: ""))
    wait { d.allReady }
    check("a model that was unchosen stops, with its child", pid > 0 && kill(-pid, 0) != 0)
    check("and the other one is fetched", has("overnight-cohere-nano") && d.trouble == nil)
    clean()

    // The old draft model's step has ended, and nobody has heard of it yet, when another one is picked.
    d = fresh { step, plan in "touch \(step)-\(plan.fast)" }
    try? Data().write(to: box.appendingPathComponent("tools"))
    d.want(DownloadPlan(fast: "v3", accurate: "off", host: ""))
    let end = Date() + 5
    while !has("draft-v3"), Date() < end { usleep(20_000) }
    usleep(300_000)
    d.want(DownloadPlan(fast: "v2", accurate: "off", host: ""))
    wait { d.allReady }
    check("a model picked just as the last one arrived is fetched too", has("draft-v3") && has("draft-v2"))
    clean()

    d = fresh { step, _ in step == .draft ? "echo $$ > pid.new; /bin/mv pid.new pid; /bin/sleep 62; true" : "true" }
    d.want(plan)
    wait { has("pid") }
    let last = Int32((try? String(contentsOf: box.appendingPathComponent("pid"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
    d.stop()
    wait { d.running == nil }
    wait(0.3) { false }
    check("quitting stops it", last > 0 && kill(-last, 0) != 0 && d.running == nil)
    clean()

    // A new draft model while the overnight one is arriving.
    d = fresh { step, plan in step == .overnight && !has("draft-v2") ? "touch night-began; /bin/sleep 63; true" : "touch \(step)-\(plan.fast)" }
    d.want(plan)
    wait { has("night-began") }
    d.want(DownloadPlan(fast: "v2", accurate: "cohere2", host: ""))
    wait { d.allReady }
    check("a new draft model goes before the overnight one", d.allReady && has("draft-v2") && has("overnight-v2"))
    clean()

    // Every try brings something and is cut off. The third wait would be 30 seconds.
    var arrived: Int64 = 0
    d = fresh { step, _ in step == .draft ? "for n in 1 2 3 4 5; do [[ -e try$n ]] || { touch try$n; exit 75; }; done" : "true" }
    d.onDisk = { step, _, _ in step == .draft ? arrived : 0 }
    d.command = { [make = d.command] step, plan, naming in arrived += 40_000_000; return make(step, plan, naming) }
    d.want(plan)
    wait { d.allReady }
    check("a try that brought something doesn't make the next one wait longer", d.allReady && has("try5"))
    clean()

    // The first try fails, and the second is under way.
    let began = Date()
    d = fresh { step, _ in step == .draft ? "[[ -e once ]] && /bin/sleep 64; touch once; exit 75" : "true" }
    d.onDisk = { step, _, _ in step == .draft ? Int64(Date().timeIntervalSince(began) * 20_000_000) : 0 }
    d.want(plan)
    wait { d.line(exact: true) == "Waiting for the network to download what transcripts need." }
    let waited = d.trouble == .network
    wait { d.running == .draft && has("once") && d.line(exact: true)?.hasPrefix("Downloading what transcripts need") == true }
    check("what stopped a try is forgotten when the next one moves", waited && d.trouble == nil && d.line(exact: true)?.hasPrefix("Downloading what transcripts need: ") == true)
    d.stop()
    wait { d.running == nil }
    clean()

    var hotspot = true
    d = fresh { step, plan in step == .overnight && has("slow") ? "rm slow; /bin/sleep 65; true" : "touch \(step)-\(plan.accurate)" }
    d.isMetered = { hotspot }
    d.want(plan)
    wait { d.trouble != nil }
    check("on a hotspot the overnight part waits", d.trouble == .metered && d.draftsReady && !has("night-tools"))
    check("and says so", d.line() == "The overnight model waits, because this Mac is on a hotspot or in Low Data Mode.")
    d.askAgain()
    wait { d.allReady }
    check("until someone wants it anyway", has("overnight-cohere2") && d.trouble == nil)
    clean()
    d = fresh()
    d.isMetered = { hotspot }
    d.want(plan)
    wait { d.trouble != nil }
    d.want(DownloadPlan(fast: "v2", accurate: plan.accurate))   // the draft model is changed, and nobody asked for the other one
    wait { has("draft-\(plan.accurate)") && d.trouble != nil }
    let still = d.trouble == .metered && !has("overnight-cohere2")
    d.want(DownloadPlan(fast: "v2", accurate: "cohere-nano"), anyNetwork: true)
    wait { d.allReady }
    check("picking a draft model leaves it waiting, picking an overnight model does not", still && has("overnight-cohere-nano") && d.trouble == nil)
    clean()
    try? Data().write(to: box.appendingPathComponent("slow"))
    hotspot = false
    d = fresh { step, plan in step == .overnight && has("slow") ? "rm slow; /bin/sleep 65; true" : "touch \(step)-\(plan.accurate)" }
    d.isMetered = { hotspot }
    d.want(plan)
    wait { d.running == .overnight && !has("slow") }
    hotspot = true
    d.leaveMetered()
    wait { d.trouble != nil }
    check("moving to a hotspot stops it", d.trouble == .metered && d.running == nil)
    clean()
    try? Data().write(to: box.appendingPathComponent("slow"))
    hotspot = false
    d = fresh { step, plan in step == .overnight && has("slow") ? "rm slow; /bin/sleep 65; true" : "touch \(step)-\(plan.accurate)" }
    d.isMetered = { hotspot }
    d.want(plan, anyNetwork: true)
    wait { d.running == .overnight && !has("slow") }
    hotspot = true
    d.leaveMetered()
    wait { d.trouble != nil }
    check("also one that was picked before that", d.trouble == .metered && d.running == nil)
    hotspot = false
    d.retryNow()
    wait { d.allReady }
    check("and it goes on elsewhere", has("overnight-cohere2"))
    clean()
    // Every launch looks at the files again. Nothing is missing here, so there is nothing to wait for.
    for (what, accurate, here) in [("is here already", "cohere2", Int64(9_000_000_000)), ("nobody chose", "off", 0)] {
        d = fresh()
        d.isMetered = { true }
        d.onDisk = { _, _, _ in here }
        if here > 0 { try? Data().write(to: box.appendingPathComponent("night-tools")) }
        d.want(DownloadPlan(fast: "cohere-nano", accurate: accurate))
        wait { d.allReady || d.trouble != nil }
        check("a hotspot is no reason to wait for a model that \(what)", d.allReady && d.trouble == nil && d.line() == nil)
        clean()
    }

    var free: Int64 = 3_500_000_000
    d = fresh()
    d.freeBytes = { free }
    d.want(plan)
    wait { d.trouble != nil }
    check("too little room is noticed before it starts", d.trouble == .disk(6_316_000_000) && d.draftsReady && !has("overnight-cohere2"))
    check("with both numbers", d.line() == "The overnight model needs 6.4 GB of free space, and this Mac has 3.5 GB.")
    check("which are never the same", downloadSentence(night: false, .disk(1_046_000_000), free: 1_020_000_000)
        == "Transcripts need 1.1 GB of free space, and this Mac has 1.0 GB.")
    d.leftovers = { $0.accurate == "cohere-nano" ? 3_900_000_000 : 0 }
    free = 800_000_000
    d.want(DownloadPlan(fast: "cohere-nano", accurate: "cohere-nano", host: ""))
    wait { d.allReady }
    check("a smaller model takes the place of what the larger one left", has("overnight-cohere-nano"))
    d.want(plan)
    wait { d.trouble != nil }
    free = .max
    d.retryNow()
    wait { d.allReady }
    check("and it goes on when there is room", has("overnight-cohere2"))
    check("macOS knows what it can clear away only on the startup disk, and says 0 elsewhere", freeSpace(0, 21_000_000_000) == 21_000_000_000
          && freeSpace(64, 10) == 64 && freeSpace(nil, 10) == 10 && freeSpace(0, 0) == 0 && freeSpace(nil, nil) == .max)
    clean()

    // Hugging Face's folder: a finished model as links into a shared folder, and an unfinished one.
    let hub = box.appendingPathComponent("hub"), fm = FileManager.default
    func put(_ path: String, _ count: Int) {
        let url = hub.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(count: count).write(to: url)
    }
    func link(_ path: String, _ to: String) {
        let url = hub.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: url.path, withDestinationPath: to)
    }
    let large = "models--CohereLabs--cohere-transcribe-2.0", small = "models--CohereLabs--cohere-transcribe-2.0-nano"
    put("blobs/a5/weights", 5000)
    link("\(large)/blobs/a5", "../../blobs/a5/weights")
    link("\(large)/snapshots/rev/model.safetensors", "../../blobs/a5")
    put("\(large)/blobs/config", 40)
    put("\(small)/blobs/b6.part", 700)
    check("a model's links count as its files, once", hubBytes("CohereLabs/cohere-transcribe-2.0", hub: hub) == 5040)
    check("and only what another model left unfinished is as good as free",
          hubLeftovers(plan, hub: hub) == 700 && hubLeftovers(DownloadPlan(accurate: "cohere-nano"), hub: hub) == 0)
    clean()

    let steady = (0...12).map { (at: TimeInterval($0), bytes: Int64($0) * 4_000_000) }
    check("the time left follows the pace", downloadSecondsLeft(steady, left: 480_000_000).map { Int($0) } == 120)
    check("and waits for enough of it", downloadSecondsLeft(Array(steady.prefix(5)), left: 1) == nil)
    let asksForNaming = [plan, DownloadPlan(fast: "v2"), DownloadPlan(fast: "v2", accurate: "cohere2", host: "gpu")].map { plan in
        [true, false].map { downloadCommand(.overnight, plan, naming: $0).arguments?.contains("--namer") == true }
    }
    check("the naming model comes with a first overnight model on this Mac, and never by itself", asksForNaming == [[true, false], [false, false], [false, false]])
    check("in words", [40, 121, 3000, 9000].map(downloadTimeText) == ["less than a minute left", "about 3 minutes left", "about 50 minutes left", "about 3 hours left"])
    try? lines.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
}

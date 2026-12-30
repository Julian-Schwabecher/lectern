// Activity: what is being transcribed now, what waits, what failed, and the accurate pass.
// It is the page to open when something seems stuck. On an ordinary day the sidebar's spinner is all there is to see of it.
import Cocoa

// MARK: an Intel Mac
// The draft and the accurate pass need Apple Silicon. On an Intel Mac another engine makes one transcript, and that takes
// this Mac so long that it only happens at night. Python asks the same question in runtime.intel_mac().

/// LECTERN_INTEL=1 or 0 stands in for the other kind of Mac in a test.
let intelMac: Bool = {
    switch ProcessInfo.processInfo.environment["LECTERN_INTEL"] {
    case "1": return true
    case "0": return false
    default:
        #if arch(x86_64)
        return true
        #else
        return false
        #endif
    }
}()

/// The hours in which an Intel Mac transcribes: what its draft job has, or 1 to 7. As in_night_window() in transcribe_meetings.py.
struct Night: Equatable {
    var start = 1, end = 7

    static func saved() -> Night {
        func hour(_ key: String, _ usual: Int) -> Int {
            Int(launchAgentEnv("meeting-transcriber", key)).flatMap { (0...24).contains($0) ? $0 : nil } ?? usual
        }
        return Night(start: hour("NIGHT_START", 1), end: hour("NIGHT_END", 7))
    }

    var from: String { "\(start % 24):00" }
    /// "between 1:00 and 7:00"
    var hours: String { "between \(from) and \(end % 24):00" }

    func isOn(_ now: Date, _ calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: now)
        return start > end ? hour >= start || hour < end : (start..<end).contains(hour)
    }

    /// When a recording that waits is transcribed, after "Transcribed " or on its own with a capital.
    func when(_ now: Date = Date(), plugged: Bool = onMainsPower()) -> String {
        if !isOn(now) { return "tonight, from \(from), when this Mac is plugged in" }
        return plugged ? "tonight, in turn" : "tonight, as soon as this Mac is plugged in"
    }

    /// A whole night has gone by since then, so this Mac was asleep, on battery, or busy with others.
    func missed(_ arrived: Date, _ now: Date = Date(), _ calendar: Calendar = .current) -> Bool {
        guard start != end,
              let over = calendar.nextDate(after: now, matching: DateComponents(hour: end % 24, minute: 0), matchingPolicy: .nextTime, direction: .backward),
              let began = calendar.nextDate(after: over, matching: DateComponents(hour: start % 24, minute: 0), matchingPolicy: .nextTime, direction: .backward)
        else { return false }
        return arrived <= began
    }

    /// What Today and Activity say about those recordings under Needs attention. `wakes`: this Mac wakes for the night.
    func missedLine(_ count: Int, wakes: Bool) -> String? {
        guard count > 0 else { return nil }
        let one = count == 1
        return "\(one ? "1 recording was" : "\(count) recordings were") not transcribed last night. This Mac has to be awake and plugged in \(hours). "
            + (one ? "It is tried again tonight." : "They are tried again tonight. If this Mac was awake, the night was too short for all of them.")
            + (wakes ? "" : " Settings → General can wake it at 1:30.")
    }
}

/// "Tonight, …" at the start of a line.
func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

/// Nothing goes over an Intel Mac's transcript again: no GPU host and no cloud client does an accurate pass.
func onlyTranscript(host: String = accurateHost()) -> Bool {
    intelMac && host.isEmpty && cloudClient(id: loadCloudStore().accurate) == nil
}

/// An Intel Mac's answers. It has one time to transcribe and no accurate pass of its own, whatever an older file says.
func onThisKindOfMac(_ setup: Setup, intel: Bool = intelMac) -> Setup {
    guard intel else { return setup }
    var s = setup
    s.when = "overnight"
    if s.overnight == "skip" { s.overnight = "leave" }
    if s.host.isEmpty, !s.accurateModel.isEmpty { s.accurateModel = "off" }
    if intelMac, !s.fastModel.isEmpty { s.fastModel = listedDraftModel(s.fastModel) }
    return s
}

/// The Intel app also runs on Apple Silicon, through Rosetta, and then transcribes only at night for no reason. Said once.
let runsTranslated: Bool = {
    var on: Int32 = 0, size = MemoryLayout<Int32>.size
    return sysctlbyname("sysctl.proc_translated", &on, &size, nil, 0) == 0 && on == 1
}()

let downloadPage = URL(string: "https://julian-schwabecher.github.io/lectern/")!

/// The words, or nil when they were said before or this is the right version.
func otherVersionNotice(translated: Bool = runsTranslated, said: Bool = UserDefaults.standard.bool(forKey: "otherVersionSaid")) -> (title: String, detail: String)? {
    guard translated, !said else { return nil }
    return ("There is a faster Lectern for this Mac",
            "This is the version for Intel Macs, which transcribes only at night. This Mac has Apple Silicon, and the version for that has a draft ready a few minutes after class. Your recordings and settings stay.")
}

// MARK: the accurate pass

/// Where the accurate pass runs, and when. A cloud client does it before the GPU host or this Mac would.
func accuratePlace(cloud: String?, host: String, hostDown: Bool, out: Int) -> String {
    if let cloud { return "On \(cloud), as soon as a draft is ready" }
    let place = host.isEmpty ? "On this Mac, overnight on power" : hostDown ? "GPU host unreachable, drafts wait (\(host))" : "On the GPU host (\(host))"
    return out > 0 ? "\(place), \(out) out" : place
}

/// Fast drafts only, from Settings → General: the night job of this Mac has no hours. drafts_only() in transcribe_meetings.py says the same.
func draftsOnly(host: String) -> Bool { host.isEmpty && nightHours() == "0 0" }

/// Why there is no accurate pass, if there is none: it is switched off, or nobody has chosen a model yet, because the
/// questions of the first launch are still open (setup_unanswered() in transcribe_meetings.py says the same).
func noAccuratePass(host: String) -> (title: String, detail: String)? {
    let chosen = savedModelChoice()?.accurate
    if intelMac, host.isEmpty { return ("None on this Mac", "The transcript made at night is the only one. A GPU host or a cloud client can make a more accurate one: see Settings.") }
    if chosen == "off" { return ("Off", "The draft is the transcript.") }
    if draftsOnly(host: host) { return ("Fast drafts only", "The accurate version is made only when you press Run now.") }
    guard chosen == nil, host.isEmpty, let setup = loadSetup(), !setup.completed, setup.host.isEmpty, !accurateToolsReady() else { return nil }
    return ("Waits until setup is finished", "Choose Finish setting up Lectern… in the menu bar.")
}

final class ActivityPage: NSObject {
    private unowned let owner: StatusWindow
    let page = PageView()
    /// How far the live draft was when the page was filled, or nil when nothing was recording.
    private(set) var liveShown: String?
    /// What the card of the accurate pass was drawn from.
    private var passShown = ""

    init(owner: StatusWindow) {
        self.owner = owner
        super.init()
    }

    func fill(_ s: PipelineStatus) {
        page.clear()
        let l = owner.live()
        let night = Night.saved(), waitsUntil = night.when()
        let recording = !l.recording.isEmpty
        passShown = passState()
        let accurateOn = s.accurateRunning || owner.accurateRunning()
        let currentNames = Set(s.currentJobs.map { jobDisplayName($0.name) })
        let cloud = cloudClient(id: loadCloudStore().accurate)?.name
        liveShown = recording ? owner.liveDraftLine() : nil

        if !s.allGood, s.health != ["Checking…"], !s.health.isEmpty {
            let card = CardView()
            card.add(formRow("Needs attention", subtitle: s.health.joined(separator: "\n"),
                             icon: IconTile("exclamationmark.triangle.fill", color: .systemOrange),
                             accessory: glassButton("Open log", target: owner, action: #selector(StatusWindow.logClicked)), titleWeight: .semibold),
                     separatorInset: 48, minHeight: 48)
            page.add(card, after: 22)
        }

        if owner.folderWaits() {
            let card = CardView()
            card.add(formRow("Where should recordings go?", subtitle: "Recordings are transcribed when you have chosen.",
                             icon: IconTile("folder.fill", color: .systemBlue),
                             accessory: glassButton("Choose…", target: owner, action: #selector(StatusWindow.setupClicked)), titleWeight: .semibold),
                     separatorInset: 48, minHeight: 48)
            page.add(card, after: 22)
        }

        let now = CardView()
        if recording {
            let elapsed = valueLabel(l.recording)
            elapsed.identifier = .init("elapsed")
            now.add(formRow(intelMac ? "Recording" : "Live draft", subtitle: owner.liveDraftLine(),
                            icon: IconTile("waveform", color: .systemTeal), accessory: elapsed), separatorInset: 48, minHeight: 48)
        }
        for job in s.currentJobs {
            let kind = job.kind == "accurate" ? "Accurate pass" : intelMac ? "Transcript" : "Draft"
            let started = job.started.map { "Started \(ago($0))" } ?? "Running"
            let stage = jobStageTitle(job.stage)
            now.add(formRow(jobDisplayName(job.name), subtitle: "\(kind) · \(started)", icon: tile(accurate: job.kind == "accurate"),
                            accessory: valueLabel(stage.isEmpty ? "Processing" : stage)), separatorInset: 48, minHeight: 48)
            if !job.stages.isEmpty { now.add(steps(job), separatorInset: 48, vertical: 10, horizontal: 14) }
        }
        if s.currentJobs.isEmpty, s.fastRunning {
            now.add(formRow(intelMac ? "Tonight's recordings" : "Draft pass", subtitle: "The transcriber is running.", icon: tile(accurate: false),
                            accessory: valueLabel("Processing")), separatorInset: 48)
        } else if s.currentJobs.isEmpty, accurateOn, !s.accurateOpening {
            now.add(formRow("Accurate pass", subtitle: cloud.map { "On \($0)" } ?? (s.host.isEmpty ? "On this Mac" : "On the GPU host (\(s.host))"), icon: tile(accurate: true),
                            accessory: valueLabel("Processing")), separatorInset: 48)
        }
        for job in s.remoteJobs where !job.failed && !currentNames.contains(job.name) {
            now.add(formRow(job.name, subtitle: job.sent.map { "Sent \(ago($0))" } ?? "Accurate pass", icon: tile(accurate: true),
                            accessory: valueLabel("On the GPU host")), separatorInset: 48, minHeight: 48)
        }
        if now.isEmpty {
            now.add(formRow("Nothing is processing", subtitle: intelMac ? "This Mac transcribes at night, \(night.hours), while it is awake and plugged in."
                                : "A recording shows up here while its transcript is being written.",
                            icon: IconTile("checkmark", color: .systemGreen)), separatorInset: 48, minHeight: 48)
        }
        page.section("Now", now)

        let waiting = CardView()
        for item in s.inboxItems {
            if s.currentJobs.contains(where: { $0.kind == "draft" && jobDisplayName($0.name) == jobDisplayName(item.name) }) { continue }
            let late = intelMac && item.when.map { night.missed($0) } == true
            let about = !intelMac ? item.when.map { "Arrived \(ago($0))" } ?? "In the Inbox"
                : (late ? "Not transcribed last night. Next try " + waitsUntil : capitalized(waitsUntil))
            let row = formRow(URL(fileURLWithPath: item.name).lastPathComponent, subtitle: about,
                              icon: late ? IconTile("exclamationmark.triangle.fill", color: .systemOrange) : IconTile("tray.fill", color: .systemIndigo),
                              accessory: valueLabel(intelMac ? (late ? "Missed a night" : "For tonight") : "For its draft"))
            waiting.add(clickableRow(row) { [weak self] in self?.owner.onOpenInbox() }, separatorInset: 48)
        }
        let written = s.draftItems.isEmpty ? [:] : lecturesByDraftName(s.lectures)
        for item in s.draftItems {
            let name = jobDisplayName(item.name)
            if s.currentJobs.contains(where: { $0.kind == "accurate" && jobDisplayName($0.name) == name }) { continue }
            if s.remoteJobs.contains(where: { !$0.failed && $0.name == name }) { continue }
            let lecture = written[draftNameKey(item.name)]
            let row = formRow(lecture?.title ?? name, subtitle: item.when.map { "Draft \(ago($0))" } ?? "Waiting for the accurate pass",
                              icon: IconTile("doc.badge.clock.fill", color: .systemOrange), accessory: valueLabel("For the accurate pass"))
            waiting.add(lecture.map { lecture in clickableRow(row) { [weak self] in self?.owner.openLecture(lecture.json) } } ?? row, separatorInset: 48)
        }
        if !waiting.isEmpty { page.section("Waiting", waiting) }

        if !s.failed.isEmpty || s.remoteJobs.contains(where: \.failed) {
            let failed = CardView()
            for item in s.failed {
                let about = item.reason.isEmpty ? "Moved to Failed" : "Moved to Failed: \(item.reason)"
                failed.add(clickableRow(formRow(item.name, subtitle: about, icon: IconTile("exclamationmark.triangle.fill", color: .systemRed),
                                                accessory: item.isImport ? valueLabel("Failed") : owner.retryButton(item.file.lastPathComponent))) {
                    NSWorkspace.shared.open(meetingsDir.appendingPathComponent("Failed"))
                }, separatorInset: 48)
            }
            for job in s.remoteJobs where job.failed {
                failed.add(formRow(job.name, subtitle: "The GPU host did not finish this lecture.",
                                   icon: IconTile("exclamationmark.triangle.fill", color: .systemRed), accessory: valueLabel("Failed")), separatorInset: 48)
            }
            page.section("Failed", failed)
        }

        let pass = CardView()
        let none = cloud == nil ? noAccuratePass(host: s.host) : nil
        let about = none?.title ?? accuratePlace(cloud: cloud, host: s.host, hostDown: s.hostDown, out: s.jobs)
        // An Intel Mac has nothing to run here itself.
        let run: NSButton? = none != nil && intelMac ? nil : glassButton(accurateOn ? "Running…" : "Run now", target: owner, action: #selector(StatusWindow.runAccurateClicked))
        run?.isEnabled = !accurateOn
        pass.add(formRow(about, subtitle: none?.detail, icon: IconTile("sparkles", color: s.hostDown && cloud == nil ? .systemRed : .systemPurple), accessory: run),
                 separatorInset: 48, minHeight: 48)
        let message = passMessage()
        if !message.isEmpty { pass.add(owner.messageLine(message), separatorInset: 48, minHeight: 36) }
        // A pass from before Lectern kept this time leaves its transcripts, but not when it ran.
        let never = s.lectures.contains(where: \.isFinal) ? "Not known" : "Never"
        if run != nil { pass.add(formRow("Last run", icon: IconTile("clock.fill", color: .systemGray), accessory: valueLabel(s.lastRun.map { ago($0) } ?? never)), separatorInset: 48) }
        page.section("Accurate pass", pass, footnote: wrappingLabel(intelMac ? "A second look at each transcript, on another machine." : "A second look at each draft. It also writes the final names and the notes.",
                                                                     size: 11, color: .secondaryLabelColor))

        page.add(hstack([glassButton("Transcripts", symbol: "folder", target: owner, action: #selector(StatusWindow.transcriptsClicked)),
                         glassButton("Inbox", symbol: "tray", target: owner, action: #selector(StatusWindow.inboxClicked)),
                         glassButton("Log", symbol: "list.bullet.rectangle", target: owner, action: #selector(StatusWindow.logClicked)),
                         glassButton("Report a problem…", symbol: "exclamationmark.bubble", target: Feedback.shared, action: #selector(Feedback.reportProblem)),
                         spacer()], spacing: 8))
    }

    /// What the app last said about the accurate pass: that it runs, how it ended, or why it did not start.
    private func passMessage() -> String {
        if owner.downloadWaits(), cloudClient(id: loadCloudStore().accurate) == nil {
            return owner.live().message.components(separatedBy: "\n").last ?? ""   // that its model waits for another network
        }
        return owner.passMessage()
    }
    private func passState() -> String { "\(owner.accurateRunning())\n\(owner.folderWaits())\n\(passMessage())" }

    /// Once a second while the window is open.
    func tick(_ s: PipelineStatus) {
        let recording = !owner.live().recording.isEmpty
        if liveShown != (recording ? owner.liveDraftLine() : nil) || passShown != passState() { fill(s); return }
        guard recording else { return }
        func find(_ v: NSView) -> NSTextField? {
            if let t = v as? NSTextField, t.identifier?.rawValue == "elapsed" { return t }
            return v.subviews.lazy.compactMap { find($0) }.first
        }
        find(page.column)?.stringValue = owner.live().recording
    }

    private func tile(accurate: Bool) -> IconTile {
        IconTile(accurate ? "sparkles" : "doc.badge.clock.fill", color: accurate ? .systemPurple : .systemOrange)
    }

    /// A thin bar and a quiet step list, the way Software Update and Finder show a transfer.
    private func steps(_ job: PipelineStatus.CurrentJob) -> NSView {
        let current = job.stages.firstIndex(of: job.stage) ?? 0
        let bar = NSProgressIndicator()
        bar.isIndeterminate = false
        bar.style = .bar
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = Double(max(job.stages.count, 1))
        bar.doubleValue = Double(current) + 0.45
        bar.translatesAutoresizingMaskIntoConstraints = false
        let count = label("\(current + 1) of \(job.stages.count)", size: 11, color: .secondaryLabelColor)
        count.setContentHuggingPriority(.required, for: .horizontal)
        let meter = hstack([bar, count], spacing: 8)
        bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        bar.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 5
        for (i, id) in job.stages.enumerated() {
            let symbol = i < current ? "checkmark" : i == current ? "circle.fill" : "circle"
            let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
            image.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            image.contentTintColor = i < current ? .secondaryLabelColor : i == current ? .controlAccentColor : .tertiaryLabelColor
            image.translatesAutoresizingMaskIntoConstraints = false
            image.widthAnchor.constraint(equalToConstant: 14).isActive = true
            var bits: [NSView] = [image, label(jobStageTitle(id), size: 12, weight: i == current ? .medium : .regular,
                                               color: i <= current ? .labelColor : .secondaryLabelColor)]
            if i == current, !job.detail.isEmpty { bits.append(label(job.detail, size: 11, color: .secondaryLabelColor)) }
            list.addArrangedSubview(hstack(bits, spacing: 6))
        }
        let block = vstack([meter, list], spacing: 10)
        block.alignment = .leading
        meter.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true
        return block
    }
}

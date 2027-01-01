// Programmatic tests that do not take over the Mac: a saved file can stand in
// for the microphone, and the window can be clicked off screen with pictures
// and timings written to a folder.
import Cocoa
import AVFoundation
import Darwin

// MARK: staying out of the way

/// A test run must not disturb whoever is using the Mac: no window or menu bar icon to see, no Dock icon, no focus
/// taken and no sound. The windows still open, so what is in them can be checked. True when this is a test run.
func uitestStayOutOfTheWay() -> Bool {
    guard CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }) else { return false }
    phoneLinkUse = UItestPhoneLink.use
    func swap(_ type: AnyClass, _ real: Selector, _ quiet: Selector) {
        guard let a = class_getInstanceMethod(type, real), let b = class_getInstanceMethod(type, quiet) else { return }
        method_exchangeImplementations(a, b)
    }
    // Each of the names below then runs instead of the real one, and calls the real one by its own name.
    swap(NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(NSWindow.quietMakeKeyAndOrderFront(_:)))
    swap(NSWindow.self, #selector(NSWindow.orderFront(_:)), #selector(NSWindow.quietOrderFront(_:)))
    swap(NSWindow.self, #selector(NSWindow.orderFrontRegardless), #selector(NSWindow.quietOrderFrontRegardless))
    swap(NSWindow.self, #selector(NSWindow.order(_:relativeTo:)), #selector(NSWindow.quietOrder(_:relativeTo:)))
    swap(NSWindow.self, #selector(NSWindow.beginSheet(_:completionHandler:)), #selector(NSWindow.quietBeginSheet(_:completionHandler:)))
    swap(NSApplication.self, #selector(NSApplication.runModal(for:)), #selector(NSApplication.quietRunModal(for:)))
    swap(NSApplication.self, #selector(NSApplication.activate(ignoringOtherApps:)), #selector(NSApplication.quietActivate(ignoringOtherApps:)))
    swap(NSApplication.self, #selector(NSApplication.setActivationPolicy(_:)), #selector(NSApplication.quietSetActivationPolicy(_:)))
    swap(NSStatusItem.self, #selector(setter: NSStatusItem.isVisible), #selector(NSStatusItem.quietSetVisible(_:)))
    swap(NSStatusItem.self, #selector(getter: NSStatusItem.isVisible), #selector(NSStatusItem.quietIsVisible))
    swap(AVAudioPlayer.self, #selector(AVAudioPlayer.play as (AVAudioPlayer) -> () -> Bool), #selector(AVAudioPlayer.quietPlay))
    swap(NSMenu.self, #selector(NSMenu.popUp(positioning:at:in:)), #selector(NSMenu.quietPopUp(positioning:at:in:)))
    swap(NSSharingServicePicker.self, #selector(NSSharingServicePicker.show(relativeTo:of:preferredEdge:)),
         #selector(NSSharingServicePicker.quietShow(relativeTo:of:preferredEdge:)))
    MainActor.assumeIsolated { UItestAccount.connect() }
    return true
}

/// Set at launch, before anything can open: true in a test run.
var stayingOutOfTheWay = false

/// Waits until the windows have heard of a setting that was just written, however slow the Mac is, and then lays this one out.
/// They hear of it in a later turn of the main loop, so it is soon enough to listen after the write. Until the next update of the
/// screen a table that was reloaded has no rows, and nobody sees that: macOS lays the window out before it shows it. What
/// the app would only fill in later is still missing here. False when nothing was heard.
private func uitestSettingShown(in window: NSWindow) -> Bool {
    var heard = false
    let listener = NotificationCenter.default.addObserver(forName: LecternShelf.settingsSynced, object: nil, queue: nil) { _ in heard = true }
    defer { NotificationCenter.default.removeObserver(listener) }
    let end = Date().addingTimeInterval(10)
    while !heard, Date() < end { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
    window.layoutIfNeeded()
    return heard
}

private extension NSWindow {
    func hideFromTheScreen() {
        animationBehavior = .none
        alphaValue = 0
        ignoresMouseEvents = true
    }
    @objc func quietMakeKeyAndOrderFront(_ sender: Any?) { hideFromTheScreen(); quietMakeKeyAndOrderFront(sender) }
    @objc func quietOrderFront(_ sender: Any?) { hideFromTheScreen(); quietOrderFront(sender) }
    @objc func quietOrderFrontRegardless() { hideFromTheScreen(); quietOrderFrontRegardless() }
    @objc func quietOrder(_ place: NSWindow.OrderingMode, relativeTo other: Int) {
        if place != .out { hideFromTheScreen() }
        quietOrder(place, relativeTo: other)
    }
    @objc func quietBeginSheet(_ sheet: NSWindow, completionHandler done: ((NSApplication.ModalResponse) -> Void)?) {
        sheet.hideFromTheScreen()
        quietBeginSheet(sheet, completionHandler: done)
    }
}

private extension NSApplication {
    @objc func quietRunModal(for window: NSWindow) -> NSApplication.ModalResponse {
        window.hideFromTheScreen()
        return quietRunModal(for: window)
    }
    @objc func quietActivate(ignoringOtherApps _: Bool) {}
    // Not .accessory: macOS can still bring such an app to the front, and one test copy took the focus that way.
    @objc func quietSetActivationPolicy(_: NSApplication.ActivationPolicy) -> Bool { quietSetActivationPolicy(.prohibited) }
}

/// What the app asked for. A test reads this, and the icon stays out of the menu bar.
private var uitestIconShown = true

private extension NSStatusItem {
    @objc func quietSetVisible(_ shown: Bool) {
        uitestIconShown = shown
        quietSetVisible(false)
    }
    @objc func quietIsVisible() -> Bool { uitestIconShown }
}

private extension AVAudioPlayer {
    @objc func quietPlay() -> Bool {
        volume = 0
        return quietPlay()
    }
}

// An open menu holds the app until someone picks from it.
private extension NSMenu {
    @objc func quietPopUp(positioning _: NSMenuItem?, at _: NSPoint, in _: NSView?) -> Bool { false }
}

private extension NSSharingServicePicker {
    @objc func quietShow(relativeTo _: NSRect, of _: NSView, preferredEdge _: NSRectEdge) {}
}

/// Stands in for the link to the iPhone and iPad, so that a click on its switch in a test never reaches iCloud.
enum UItestPhoneLink {
    /// What the card shows. nil: what the link of this copy says about itself.
    static var shown: PhoneLinkStatus?
    static var asked: [String] = []
    /// What turning it off answers. nil: iCloud never does.
    static var says: String? = ""
    static let use = PhoneLinkUse(
        status: { shown ?? PhoneLinkController.shared.status },
        turnOn: { asked.append("on"); shown = PhoneLinkStatus(phase: .starting) },
        turnOff: { done in
            asked.append(UserDefaults.standard.bool(forKey: PhoneLinkNames.onKey) ? "off" : "off without its key")
            guard let says else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {   // as iCloud, not at once
                shown = PhoneLinkStatus()
                done(says)
            }
        },
        check: { asked.append("check") })
}

/// `--uitest-ui`: a script is clicking through the windows.
let uitestClicking = CommandLine.arguments.contains("--uitest-ui")

/// Set by `--uitest-flow` so the recorder sees the file even though `env` was snapshotted at launch.
var uitestFileMic: URL?

func fileMicSource() -> URL? {
    if let uitestFileMic { return uitestFileMic }
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--file-mic"), i + 1 < args.count {
        return URL(fileURLWithPath: args[i + 1])
    }
    if let p = getenv("LECTERN_FILE_MIC"), let s = String(validatingUTF8: p), !s.isEmpty {
        return URL(fileURLWithPath: s)
    }
    return nil
}

func uitestClassName(_ args: [String]) -> String {
    if let i = args.firstIndex(of: "--class"), i + 1 < args.count { return args[i + 1] }
    return env["LECTERN_UITEST_CLASS"].flatMap { $0.isEmpty ? nil : $0 } ?? "Calculus"
}

func uitestRepeats(_ args: [String]) -> Int {
    if let i = args.firstIndex(of: "--repeats"), i + 1 < args.count, let n = Int(args[i + 1]), n > 0 {
        return n
    }
    return 1
}

/// Script lines, plus named cases when the file uses `case <id>` markers.
/// A script with no `case` lines keeps the old flat `--script` behavior.
func parseUItestScript(_ text: String) -> (steps: [String], cases: [(id: String, steps: [String])]) {
    let lines = text.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    var steps: [String] = []
    var cases: [(id: String, steps: [String])] = []
    var current: (id: String, steps: [String])?
    for line in lines {
        if line == "case" || line.hasPrefix("case ") {
            if let current { cases.append(current) }
            let raw = line.hasPrefix("case ") ? String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) : ""
            let id = raw.isEmpty ? "case-\(cases.count + 1)" : raw
            current = (id, [])
        } else if var item = current {
            item.steps.append(line)
            current = item
        } else {
            steps.append(line)
        }
    }
    if let current { cases.append(current) }
    return (steps, cases)
}

func uitestCaseFolder(_ id: String) -> String {
    let safe = id.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
    return safe.isEmpty ? "case" : safe
}

func audioDuration(_ url: URL) -> Double {
    guard let file = try? AVAudioFile(forReading: url) else { return 0 }
    return Double(file.length) / max(file.processingFormat.sampleRate, 1)
}

func writeJSON(_ obj: [String: Any], to url: URL) {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return }
    try? data.write(to: url, options: .atomic)
}

extension App {
    /// `--uitest-flow <audio> <folder>`: play the file through the mic recorder and save it.
    func uitestFlow(audio: URL, out: URL, fast: Bool, className: String) {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        uitestFileMic = audio
        name = className
        recordingSlot = ClassSlot(start: Date(), course: "MATH101", kind: "lecture",
                                  room: "Hall 1130", className: className)
        let sourceSeconds = audioDuration(audio)
        let started = Date()
        beginRecording()
        if !isRecording {
            writeJSON([
                "ok": false,
                "error": status.isEmpty ? "recording did not start" : status,
                "audio": audio.path,
            ], to: out.appendingPathComponent("flow.json"))
            try? "FAILED: recording did not start\n".write(to: out.appendingPathComponent("flow.txt"),
                                                           atomically: true, encoding: .utf8)
            exit(1)
        }
        mark("this matters")
        let limit = (fast ? 20.0 : sourceSeconds + 8.0)
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { timer in
            let timedOut = Date().timeIntervalSince(started) >= limit
            if self.isRecording, !timedOut { return }
            if self.isRecording { self.stop() }
            // The file is made after stop(), and nobody ends Lectern before that: Quit waits for it too.
            if self.isSaving, !timedOut { return }
            if SoftenedCopies.working > 0, !timedOut { return }
            timer.invalidate()
            self.finishUItestFlow(audio: audio, out: out, sourceSeconds: sourceSeconds,
                                  elapsed: Date().timeIntervalSince(started), className: className)
        }
    }

    private func finishUItestFlow(audio: URL, out: URL, sourceSeconds: Double, elapsed: Double, className: String) {
        let files = ((try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "m4a" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let saved = files.last else {
            writeJSON(["ok": false, "error": status.isEmpty ? "no m4a saved" : status,
                       "inbox": inbox.path, "status": status],
                      to: out.appendingPathComponent("flow.json"))
            try? "FAILED: no m4a saved\n".write(to: out.appendingPathComponent("flow.txt"),
                                                atomically: true, encoding: .utf8)
            exit(1)
        }
        let savedSeconds = audioDuration(saved)
        let captureURL = saved.deletingPathExtension().appendingPathExtension("capture.json")
        let marksURL = saved.deletingPathExtension().appendingPathExtension("marks.json")
        let slotURL = saved.deletingPathExtension().appendingPathExtension("slot.json")
        let capture = (try? JSONSerialization.jsonObject(with: Data(contentsOf: captureURL))) as? [String: Any]
        let marks = (try? JSONSerialization.jsonObject(with: Data(contentsOf: marksURL))) as? [String: Any]
        let slot = (try? JSONSerialization.jsonObject(with: Data(contentsOf: slotURL))) as? [String: Any]
        let input = capture?["input"] as? [String: Any]
        let inputName = input?["name"] as? String ?? ""
        var problems: [String] = []
        if savedSeconds < max(0.4, sourceSeconds * 0.7) {
            problems.append(String(format: "saved audio is %.2fs, source is %.2fs", savedSeconds, sourceSeconds))
        }
        if (capture?["mode"] as? String) != "mic" { problems.append("capture.json mode is not mic") }
        if !inputName.hasPrefix("File:") { problems.append("capture.json input is not the file mic") }
        let labels = (marks?["marks"] as? [[String: Any]])?.compactMap { $0["label"] as? String } ?? []
        if !labels.contains("this matters") { problems.append("marks.json is missing this matters") }
        if (slot?["class"] as? String) != className { problems.append("slot.json class is not \(className)") }
        for src in [saved, captureURL, marksURL, slotURL] where FileManager.default.fileExists(atPath: src.path) {
            try? FileManager.default.copyItem(at: src, to: out.appendingPathComponent(src.lastPathComponent))
        }
        let report: [String: Any] = [
            "ok": problems.isEmpty,
            "problems": problems,
            "source": audio.path,
            "sourceSeconds": sourceSeconds,
            "saved": saved.path,
            "savedSeconds": savedSeconds,
            "elapsedSeconds": elapsed,
            "status": status,
            "input": inputName,
            "marks": labels,
            "class": className,
        ]
        writeJSON(report, to: out.appendingPathComponent("flow.json"))
        let line = problems.isEmpty ? "OK" : "FAILED: " + problems.joined(separator: "; ")
        try? (line + "\n").write(to: out.appendingPathComponent("flow.txt"), atomically: true, encoding: .utf8)
        exit(problems.isEmpty ? 0 : 1)
    }

    /// `--uitest-ui <folder>`: click through the window off screen.
    /// `--script` may be a flat step list, or named cases:
    ///   case ui-page-today
    ///   page Today
    ///   sees Record
    /// Each named case writes `<folder>/<id>/steps.json` with its own pass/fail and timings.
    func uitestUI(out: URL, script: URL?, repeats: Int) {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let window = statusWindow()
        window.uitestPrepare()
        uitestAnswerDialogs(main: window.window)
        NSApp.appearance = NSAppearance(named: .aqua)   // until `appearance` says otherwise, whatever this Mac is set to
        var steps = defaultUItestScript()
        var named: [(id: String, steps: [String])] = []
        if let script, let text = try? String(contentsOf: script, encoding: .utf8) {
            let parsed = parseUItestScript(text)
            if !parsed.cases.isEmpty {
                named = parsed.cases
            } else if !parsed.steps.isEmpty {
                steps = parsed.steps
            }
        }
        var runs: [[String: Any]] = []
        var fail = 0
        for run in 1...repeats {
            let runDir = repeats == 1 ? out : out.appendingPathComponent("run-\(run)")
            try? FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
            if named.isEmpty {
                let result = runUItestSteps(steps, window: window, out: runDir)
                runs.append(result)
                if (result["ok"] as? Bool) != true { fail += 1 }
            } else {
                let result = runUItestCases(named, window: window, out: runDir)
                runs.append(result)
                if (result["ok"] as? Bool) != true { fail += 1 }
            }
        }
        let summary: [String: Any] = [
            "ok": fail == 0,
            "repeats": repeats,
            "failedRuns": fail,
            "runs": runs,
        ]
        // As Quit does. exit() asks nobody.
        let limit = Date().addingTimeInterval(60)
        while isSaving, Date() < limit { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        writeJSON(summary, to: out.appendingPathComponent("ui.json"))
        try? ((fail == 0 ? "OK" : "FAILED") + "\n").write(to: out.appendingPathComponent("ui.txt"),
                                                          atomically: true, encoding: .utf8)
        exit(fail == 0 ? 0 : 1)
    }

    /// Run every named case in this process. Later cases still run after a failure.
    private func runUItestCases(_ cases: [(id: String, steps: [String])], window: StatusWindow, out: URL) -> [String: Any] {
        var reports: [[String: Any]] = []
        var fail = 0
        for item in cases {
            let caseDir = out.appendingPathComponent(uitestCaseFolder(item.id))
            try? FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
            var report = runUItestSteps(item.steps, window: window, out: caseDir)
            report["id"] = item.id
            let ms = (report["steps"] as? [[String: Any]] ?? []).reduce(0) { $0 + (($1["ms"] as? Int) ?? 0) }
            report["ms"] = ms
            writeJSON(report, to: caseDir.appendingPathComponent("steps.json"))
            reports.append(report)
            if (report["ok"] as? Bool) != true { fail += 1 }
        }
        let summary: [String: Any] = [
            "ok": fail == 0,
            "failedCases": fail,
            "cases": reports,
        ]
        writeJSON(summary, to: out.appendingPathComponent("cases.json"))
        return summary
    }

    private func defaultUItestScript() -> [String] {
        [
            "page Today",
            "sees Latest lectures",
            "snapshot today",
            "page Activity",
            "sees Nothing is processing",
            "find derivative",
            "sees Calculus",
            "class Calculus",
            "sees Limits and continuity",
            "class Physics",
            "refute Limits and continuity",
            "class ",
            "page Lectures",
            "sees Calculus",
            "open-lecture 0",
            "snapshot lectures",
            "search derivative",
            "snapshot search",
            "search ",
            "seek-word",
            "sweep-list",
            "page Schedule",
            "snapshot schedule",
            "page Dictionary",
            "page Models",
            "page Integrations",
            "page Recording",
            "sees Record reminder",
            "snapshot recording",
            "page General",
            "sees Factory reset",
            "snapshot general",
            "page Today",
            "snapshot today-end",
        ]
    }

    private func runUItestSteps(_ steps: [String], window: StatusWindow, out: URL) -> [String: Any] {
        var log: [[String: Any]] = []
        var problems: [String] = []
        var held: NSView?
        for (i, raw) in steps.enumerated() {
            let started = CFAbsoluteTimeGetCurrent()
            let cpuStarted = clock()
            let parts = raw.split(separator: " ", maxSplits: 1).map(String.init)
            let cmd = parts[0]
            let arg = parts.count > 1 ? parts[1] : ""
            var note = ""
            if cmd != "dialog" { uitestDialogsBefore = uitestDialogs.count }
            switch cmd {
            case "page":
                if let page = Page.allCases.first(where: { $0.title.compare(arg, options: .caseInsensitive) == .orderedSame }) {
                    window.uitestSelect(page)
                } else {
                    problems.append("unknown page \(arg)")
                }
            case "search":
                window.uitestSelect(.lectures)
                window.uitestSearch(arg)
                window.recordings.uitestFinishSearch()
                note = window.uitestLectureText()
            case "start-search":
                // The steps after it see the list as it is while the lectures are read: nothing here lets the main thread go on.
                window.uitestSearch(arg)
                note = window.uitestLectureText()
            case "finish-search":
                window.recordings.uitestFinishSearch()
                note = window.uitestLectureText()
            case "find":
                if !window.uitestFind(arg) { problems.append("the toolbar has no search field") }
                window.recordings.uitestFinishSearch()
                note = window.uitestPageText()
            case "class":
                if !window.uitestClass(arg) { problems.append("the sidebar has no \(arg.isEmpty ? "All Lectures" : arg)") }
                window.recordings.uitestFinishSearch()
                note = window.uitestLectureText()
            case "class-choose", "class-chosen":
                // The right-click menu of a class: `class-choose Calculus = Icon > Atom` picks, `class-chosen …` checks the tick.
                let (cls, line) = uitestPair(arg)
                let path = line.components(separatedBy: " > ")
                let ticked = window.uitestClassMenu(cls, path, pick: cmd == "class-choose")
                if ticked != path.last { problems.append("\(cls)'s menu has \(ticked ?? "nothing") for \(line)") }
                note = ticked ?? ""
            case "synced":
                // synced colour:Calculus = "Teal" · the account brings this setting from another Mac. The value is JSON.
                let (name, value) = uitestPair(arg)
                let wrote = try? LecternShelf().write(AccountItem(ref: AccountRef(kind: .settings, id: "main"), fields: [name: value]), over: nil)
                if wrote != true { problems.append("the setting \(name) was not taken") }
                else if !uitestSettingShown(in: window.window) { problems.append("the window was not told of the setting \(name)") }
            case "dot":
                let (cls, colour) = uitestPair(arg)
                note = window.uitestDot(cls)
                if note != colour { problems.append("the dot of \(cls) is \(note), not \(colour)") }
            case "hand-over":
                // `hand-over Calculus` from the right-click menu of the class, `hand-over 0` from that of a lecture, `hand-over toolbar`.
                if !window.uitestHandOver(arg) { problems.append("Hand Over Lectures… is not there for \(arg)") }
                RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            case "open-lecture":
                window.uitestSelect(.lectures)
                window.uitestOpenLecture(row: Int(arg) ?? 0)
                note = window.uitestLectureText()
            case "name-speaker", "refused-speaker":   // name-speaker 1 = Alex · name-speaker 1 = (its own label) · name-speaker 1 (leaves the small window open)
                let parts = arg.components(separatedBy: " = ")
                let said = window.uitestNameSpeaker(Int(parts[0]) ?? 0, parts.count > 1 && parts[1] != "(own)" ? parts[1].replacingOccurrences(of: "(nothing)", with: "") : nil, reset: parts.last == "(own)")
                note = said
                if said.isEmpty == (cmd == "refused-speaker") { problems.append("naming the speaker of turn \(arg): “\(said)”") }
            case "forget-names":
                window.uitestForgetNames()
            case "seek-word":
                window.uitestSelect(.lectures)
                if let t = window.uitestSeekWord() {
                    let at = window.uitestPlayerTime()
                    note = String(format: "seek %.2f player %.2f", t, at)
                    if abs(at - t) > 0.3 { problems.append("a click on the word at \(t) s left the player at \(at) s") }
                } else { problems.append("no word to click after the first second, or no audio") }
            case "correct":
                // `correct words` is the pencil beside them, `correct words = Put Back What Lectern Heard` a line of the right-click menu.
                let (words, line) = uitestPair(arg)
                if let menu = window.uitestCorrect(words, menu: line.isEmpty ? nil : line) {
                    note = menu.joined(separator: " | ")
                    if !line.isEmpty, !menu.contains(line) { problems.append("the menu has no \(line)") }
                } else { problems.append("the open lecture does not say \(words)") }
            case "retype":
                let (old, new) = uitestPair(arg)
                if !window.uitestRetype(old, new) { problems.append("no open paragraph says \(old)") }
                else if window.uitestEditorFits() == false { problems.append("the field lies over the next paragraph") }
            case "sweep-list":
                let found = window.uitestSweepList()
                problems += found.prefix(5)
                note = found.isEmpty ? "the list held at every width" : "\(found.count) problems"
            case "record":
                window.demoRecord()
                refresh()
                note = isRecording ? "recording" : status
                if !isRecording { problems.append("Record did not start") }
            case "stop":
                window.demoStop()
                refresh()
                note = isRecording ? "still recording" : status
                if isRecording { problems.append("Stop did not stop the recording") }   // Stop ignores the first second: wait 1100 after record
            case "hotkey":
                // The global shortcut: it starts a recording, or stops the one that is running.
                uitestHotKey()
                note = isRecording ? "recording" : status
            case "mark":
                mark(arg.isEmpty ? "this matters" : arg)
            case "level":
                // The bars of the sound on Today. The note is how many there are and how many are loud.
                let level = window.uitestLevels()
                note = "\(level.bars.count) bars, \(level.bars.filter { $0 > 0.7 }.count) loud"
                if (arg == "moving") != level.moving { problems.append("the sound level is \(level.moving ? "moving" : "still")") }
            case "wait":
                let ms = Int(arg) ?? 100
                RunLoop.current.run(until: Date().addingTimeInterval(Double(ms) / 1000))
            case "quit-event":
                // What the Dock sends, and with a reason (`rsdn` for Shut Down…) what macOS sends at the end of the session.
                let quit = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
                                                  targetDescriptor: .init(processIdentifier: getpid()),
                                                  returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
                if !arg.isEmpty { quit.setAttribute(.init(typeCode: arg.utf8.reduce(0) { $0 << 8 + OSType($1) }), forKeyword: AEKeyword(kAEQuitReason)) }
                _ = try? quit.sendEvent(options: .noReply, timeout: 5)
                RunLoop.current.run(until: Date().addingTimeInterval(20))
                problems.append("Lectern did not quit")
            case "phone-link":
                // What the card about the iPhone and iPad shows: `phone-link working | checked=300 | waiting=2`. See phoneLinkStatus(fromTest:).
                // `phone-link itself` goes back to what the link says.
                let s = phoneLinkStatus(fromTest: arg)
                if s == nil, arg != "itself" { problems.append("no such status") }
                UItestPhoneLink.shown = s
                window.phoneLinkChanged()
                RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            case "phone-link-answers":
                // What turning it off will answer: nothing to say, a sentence, or `never`, for an iCloud that doesn't.
                UItestPhoneLink.says = arg == "never" ? nil : arg
                phoneLinkPatience = 0.5
            case "phone-link-asked":
                // What the card has asked of the link so far: `phone-link-asked on, check, off`.
                note = UItestPhoneLink.asked.joined(separator: ", ")
                if note != arg { problems.append("the link was asked: \(note)") }
            case "phone-link-started":
                // A launch for a test does not start the link. `phone-link-started now` does what any other launch does, with the real one.
                // `phone-link-started look` is Check now for that one, because the button asks the stand-in.
                if arg == "now" { startPhoneLink(); RunLoop.current.run(until: Date().addingTimeInterval(1)) }
                else if arg == "look" { phoneLink?.check(); RunLoop.current.run(until: Date().addingTimeInterval(1)) }
                else if phoneLink != nil { problems.append("a test run started the link") }
            case "quit-soon":
                // Quits after so many ms, whatever Lectern is waiting for by then: `quit-soon 500`, then `stop`.
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(arg) ?? 100)) { NSApp.terminate(nil) }
            case "account":
                // The stand-in for the Lectern account, see UItestAccount.step.
                let (said, problem) = MainActor.assumeIsolated { UItestAccount.step(arg) }
                note = said
                if let problem { problems.append(problem) }
            case "delete-everywhere":
                // The line of a lecture's right-click menu: `delete-everywhere 0` picks it for the first one, `delete-everywhere none` finds it gone.
                let menu = window.recordings.uitestAccountMenu(row: Int(arg) ?? 0)
                let at = menu.indexOfItem(withTitle: "Delete everywhere…")
                if (at < 0) != (arg == "none") { problems.append("the menu of a lecture says \(menu.items.map(\.title))") }
                if at >= 0, arg != "none" { menu.performActionForItem(at: at) }
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            case "shell":
                // Something that happens on the disk meanwhile: `shell mv Inbox away`.
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = ["-c", arg]
                try? p.run()
                p.waitUntilExit()
                if p.terminationStatus != 0 { problems.append("exit \(p.terminationStatus)") }
            case "record-menu":
                // The menu beside Record in the toolbar. The note is what it says.
                let titles = window.toolbarMenu()
                if !arg.isEmpty, !titles.contains(arg) { problems.append("the Record menu has no \(arg)") }
                note = titles.joined(separator: " | ")
            case "snapshot":
                let stem = arg.isEmpty ? String(format: "step-%02d", i + 1) : arg
                window.uitestSnapshot(image: out.appendingPathComponent("\(stem).png"))
                try? window.uitestPageText().write(to: out.appendingPathComponent("\(stem).txt"),
                                                   atomically: true, encoding: .utf8)
            case "menu":
                // The note is what it says. `menu Deadline` also picks that line.
                let lines = (uitestMenu()?.items ?? []).filter { !$0.isSeparatorItem }
                note = lines.map(\.title).joined(separator: " | ")
                if !arg.isEmpty {
                    if let line = lines.first(where: { $0.title.localizedCaseInsensitiveContains(arg) }), let menu = line.menu {
                        menu.performActionForItem(at: menu.index(of: line))
                    } else {
                        problems.append("the menu has no \(arg)")
                    }
                }
            case "remind":
                // The note is the banner. `remind Record` also clicks that button.
                let banner = uitestReminder()
                note = uitestTexts(banner).joined(separator: " | ")
                if !arg.isEmpty {
                    if let button = uitestViews(banner).compactMap({ $0 as? NSButton }).first(where: { $0.title == arg }) {
                        button.performClick(nil)
                    } else {
                        problems.append("no reminder with \(arg)")
                    }
                }
            case "open-window":
                // As a click on the Dock icon does: the window is on screen (with nothing to see) and keeps itself up to date.
                window.show()
                RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            case "close-main":
                // The red button of the main window. What else is open stays, and keeps itself up to date.
                window.window.close()
            case "timetable":
                // The classes that were kept, which a test copy otherwise leaves alone.
                readSavedSchedule()
                window.fillNow(readPipelineStatus())
            case "refresh":
                // What the 15 s timer does while the window is on screen.
                window.fillNow(readPipelineStatus())
                RunLoop.current.run(until: Date().addingTimeInterval(0.06))
                window.recordings.uitestFinishSearch()
            case "level-picture":
                if let wrong = levelPictures() { problems.append(wrong) }
            case "record-item":
                note = window.uitestRecordItem()
            case "hold-page":
                held = window.uitestPageTop()
            case "same-page", "new-page":
                // Whether the page is still the one of `hold-page`, or was built again since.
                if (held === window.uitestPageTop()) != (cmd == "same-page") { problems.append("the page was \(cmd == "same-page" ? "" : "not ")built again") }
            default:
                let (said, problem) = filmStep(cmd, arg, status: window, out: out) ?? uitestControl(cmd, arg, window: window.window, out: out)
                note = said
                if let problem { problems.append(problem) }
            }
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            // Other work on the Mac stretches ms. The time this process spent computing hardly moves.
            let cpuMs = Int(Double(clock() - cpuStarted) * 1000 / Double(CLOCKS_PER_SEC))
            log.append(["step": raw, "ms": ms, "cpuMs": cpuMs, "note": String(note.prefix(400))])
        }
        let report: [String: Any] = [
            "ok": problems.isEmpty,
            "problems": problems,
            "steps": log,
        ]
        writeJSON(report, to: out.appendingPathComponent("steps.json"))
        return report
    }
}

// MARK: controls

/// Dialogs the app opened during a script, by what they said. Nobody is there to answer, so each is closed at once:
/// with the button named by the last `answer` step, or cancelled. Before that its fields get what the `fill` steps gave them.
private var uitestDialogs: [String] = []
/// How many there had been when the last step other than `dialog` began. `dialog` is about the ones since then.
private var uitestDialogsBefore = 0
private var uitestAnswer = ""
private var uitestFields: [(name: String, value: String)] = []

private func uitestAnswerDialogs(main: NSWindow) {
    let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
        uitestHideOthers(main)
        guard let modal = NSApp.modalWindow else { return }
        // On a busy Mac this can run again while a dialog that was answered is still closing. That is not another dialog.
        if modal.isVisible { uitestDialogs.append(uitestTexts(modal.contentView).joined(separator: "\n")) }
        let all = uitestViews(modal.contentView), buttons = all.compactMap { $0 as? NSButton }
        // What fits nowhere stays, and the next `dialog` step says so.
        uitestFields.removeAll { name, value in
            let named = all.filter { uitestSame($0.accessibilityLabel() ?? "", name) }
            if let menu = named.lazy.compactMap({ $0 as? NSPopUpButton }).first {
                guard menu.item(withTitle: value) != nil else { return false }
                menu.selectItem(withTitle: value)
                return true
            }
            guard let field = named.lazy.compactMap({ $0 as? NSTextField }).first(where: \.isEditable) else { return false }
            field.stringValue = value
            return true
        }
        if !uitestAnswer.isEmpty, let button = buttons.first(where: { $0.title == uitestAnswer }) {
            button.performClick(nil)
        } else {
            NSApp.abortModal()
        }
        modal.orderOut(nil)
    }
    RunLoop.main.add(timer, forMode: .common)
    RunLoop.main.add(timer, forMode: .modalPanel)
}

/// What had to be hidden here. uitestStayOutOfTheWay should have done that before anyone could see it, so `hidden` reports it.
private var uitestSeen: [String] = []

/// Windows a click opens stay readable to the script and off the user's screen.
private func uitestHideOthers(_ main: NSWindow) {
    for other in NSApp.windows where other !== main && other.isVisible && other.alphaValue > 0 {
        uitestSeen.append(uitestWindowName(other))
        other.alphaValue = 0
        other.ignoresMouseEvents = true
    }
}

private func uitestWindowName(_ window: NSWindow) -> String { window.title.isEmpty ? "a window without a title" : window.title }

/// Every view that is showing, front window first, but none of `left` or what is in them.
func uitestViews(_ root: NSView?, without left: [NSView] = []) -> [NSView] {
    guard let root, !root.isHidden, root.alphaValue > 0, !left.contains(root) else { return [] }
    return [root] + root.subviews.flatMap { uitestViews($0, without: left) }
}

private func uitestTexts(_ root: NSView?, without left: [NSView] = []) -> [String] {
    uitestViews(root, without: left).compactMap { view in
        // A class in the week draws its own words, and a day of the Missed calendar its dot.
        if view is SlotBlock || view is MonthDayButton { return view.accessibilityLabel() }
        if let popup = view as? NSPopUpButton { return popup.titleOfSelectedItem }
        if let tabs = view as? NSSegmentedControl { return (0..<tabs.segmentCount).compactMap { tabs.label(forSegment: $0) }.joined(separator: "\n") }
        if let button = view as? NSButton { return uitestName(button) }
        if let field = view as? NSTextField {
            // Once a button has been drawn, macOS keeps its title in a field inside it. The button already said it.
            return (field.superview as? NSButton)?.title == field.stringValue ? nil : field.stringValue
        }
        return (view as? NSTextView)?.string
    }.filter { !$0.isEmpty }
}

/// What a control is called: its title, else its tooltip, else what VoiceOver says.
func uitestName(_ view: NSView) -> String {
    if let button = view as? NSButton, !(view is NSPopUpButton), !button.title.isEmpty { return button.title }
    if let tip = view.toolTip, !tip.isEmpty { return tip }
    return view.accessibilityLabel() ?? ""
}

/// The words beside a switch, menu or field: the nearest row around it that has any.
private func uitestRowLabel(_ control: NSView) -> String {
    var parent = control.superview
    while let row = parent {
        let words = uitestViews(row).filter { !$0.isDescendant(of: control) }.compactMap { view -> String? in
            guard let field = view as? NSTextField, !field.isEditable, !field.stringValue.isEmpty else { return nil }
            return field.stringValue
        }
        if let first = words.first { return first }
        parent = row.superview
    }
    return ""
}

private func uitestSame(_ a: String, _ b: String) -> Bool { a.compare(b, options: .caseInsensitive) == .orderedSame }

/// "Row = value" steps. The row may itself hold no " = ". "Row =" is an empty value.
private func uitestPair(_ arg: String) -> (String, String) {
    if arg.hasSuffix(" =") { return (String(arg.dropLast(2)), "") }
    guard let cut = arg.range(of: " = ") else { return (arg, "") }
    return (String(arg[..<cut.lowerBound]), String(arg[cut.upperBound...]))
}

/// What the app shows, front first: a sheet, a window that was opened, Settings, and the main window behind them.
private func uitestRoots(_ main: NSWindow) -> [NSView] {
    let settings = uitestSettings(main).flatMap { $0.isVisible ? $0 : nil }
    let opened = NSApp.windows.filter { $0 !== main && $0 !== settings && $0.isVisible && $0.styleMask.contains(.titled) }
    let slot = (main.delegate as? StatusWindow)?.uitestSlot
    return ([main.attachedSheet] + opened).compactMap { $0?.contentView } + [slot].compactMap { $0 } + [settings, main].compactMap { $0?.contentView }
}

private func uitestSettings(_ main: NSWindow) -> NSWindow? { (main.delegate as? StatusWindow)?.uitestSettings }

private func uitestControl(_ cmd: String, _ arg: String, window: NSWindow, out: URL) -> (String, String?) {
    let views = uitestRoots(window).flatMap { uitestViews($0) }
    let status = window.delegate as? StatusWindow
    let sidebar = status.map { [$0.uitestSidebar as NSView] } ?? []
    let table = views.compactMap { $0 as? NSTableView }.first { !sidebar.contains($0) }
    func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        uitestHideOthers(window)
        uitestRoots(window).forEach { $0.layoutSubtreeIfNeeded() }
    }
    /// What a table says, line by line. A heading starts with "# ".
    func list(_ table: NSTableView?) -> [String] {
        guard let table else { return [] }
        return (0..<table.numberOfRows).map { row in
            let heading = table.delegate?.tableView?(table, isGroupRow: row) == true
            return (heading ? "# " : "") + uitestTexts(table.view(atColumn: 0, row: row, makeIfNecessary: true)).joined(separator: " | ")
        }
    }
    func rows() -> [String] { list(table).filter { !$0.hasPrefix("# ") } }
    /// The words a search shows in each row of the list, with the bold ones «like this».
    func found() -> [String] {
        guard let table else { return [] }
        return (0..<table.numberOfRows).flatMap { row in
            uitestViews(table.view(atColumn: 0, row: row, makeIfNecessary: true)).compactMap { view -> String? in
                guard let text = (view as? NSTextField)?.attributedStringValue, text.length > 0 else { return nil }
                var said = "", bold = false
                text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, range, _ in
                    let strong = (font as? NSFont) == NSFont.systemFont(ofSize: 11, weight: .bold)
                    said += (strong ? "«" : "") + text.attributedSubstring(from: range).string + (strong ? "»" : "")
                    bold = bold || strong
                }
                return bold ? said : nil
            }
        }
    }
    /// "Use #3" is the third button called Use, from the top.
    func button(_ asked: String) -> NSButton? {
        var name = asked, nth = 1
        if let mark = asked.range(of: " #", options: .backwards), let n = Int(asked[mark.upperBound...]), n > 0 {
            name = String(asked[..<mark.lowerBound])
            nth = n
        }
        // The window in front first: a row called Record there is meant, not the Record button of the window behind it.
        for root in uitestRoots(window) {
            let all = uitestViews(root).compactMap { $0 as? NSButton }.filter { !($0 is NSPopUpButton) }
            let named = all.filter { uitestSame(uitestName($0), name) }
            let found = named.isEmpty ? all.filter { uitestSame(uitestRowLabel($0), name) } : named
            if nth <= found.count { return found[nth - 1] }
        }
        return nil
    }
    /// A row that is clicked as a whole, such as a choice in Set up…, by its first line.
    func clickRow(_ name: String) -> ClickRow? {
        views.compactMap { $0 as? ClickRow }.first { row in
            row.onClick != nil && uitestTexts(row).first.map { uitestSame($0, name) } == true
        }
    }
    /// A tab such as Notes, and the switch it is on.
    func tab(_ name: String) -> (tabs: NSSegmentedControl, index: Int)? {
        for case let tabs as NSSegmentedControl in views {
            if let i = (0..<tabs.segmentCount).first(where: { tabs.label(forSegment: $0) == name }) { return (tabs, i) }
        }
        return nil
    }
    /// The window in front. The sidebar is left out: it says the same beside every page.
    func text() -> String { uitestTexts(uitestRoots(window).first, without: sidebar).joined(separator: "\n") }

    /// The open lecture's line at the top edge of the page. Empty while its start is there.
    func readerTop() -> String {
        guard let reader = views.lazy.compactMap({ $0 as? TranscriptTextView }).first, let top = reader.topLine() else { return "" }
        let text = reader.string as NSString
        return text.substring(from: top.at).components(separatedBy: .newlines).first.map { String($0.prefix(60)) } ?? ""
    }

    /// What the search marked on the page, from the top.
    func marked() -> [String] {
        guard let reader = views.lazy.compactMap({ $0 as? TranscriptTextView }).first else { return [] }
        return reader.foundRanges.map { (reader.string as NSString).substring(with: $0) }
    }

    switch cmd {
    case "scroll-reader":
        guard let reader = views.lazy.compactMap({ $0 as? TranscriptTextView }).first else { return ("", "no lecture is open") }
        let at = (reader.string as NSString).range(of: arg)
        guard at.location != NSNotFound else { return ("", "the open lecture does not say \(arg)") }
        reader.keep((at.location, 0), rewrapped: true)
        reader.onScroll()   // as the wheel does: playback no longer moves the page
        settle()
        return (readerTop(), nil)
    case "click":
        // A class in the week, by the start of what VoiceOver says: "Calculus, Monday 10:00".
        if button(arg) == nil, let block = views.lazy.compactMap({ $0 as? SlotBlock }).first(where: { $0.accessibilityLabel()?.hasPrefix(arg) == true }) {
            _ = block.accessibilityPerformPress()
            settle()
            return ("", nil)
        }
        if button(arg) == nil, let (tabs, i) = tab(arg) {
            tabs.selectedSegment = i
            tabs.sendAction(tabs.action, to: tabs.target)
            settle()
            return ("", nil)
        }
        if button(arg) == nil, let row = clickRow(arg) {
            row.onClick?()
            settle()
            return ("", nil)
        }
        guard let target = button(arg) else {
            return (views.compactMap { ($0 as? NSButton).map(uitestName) }.joined(separator: " | "), "no button \(arg)")
        }
        guard target.isEnabled else { return ("", "\(arg) is disabled") }
        target.performClick(nil)
        settle()
        return ("", nil)
    case "picked":
        if let (tabs, i) = tab(arg) { return ("", tabs.selectedSegment == i ? nil : "\(arg) is not the tab that shows") }
        guard let row = clickRow(arg) else { return ("", "no choice \(arg)") }
        return ("", row.chosen == true ? nil : "\(arg) is not the one picked")
    case "enabled", "disabled":
        guard let target = button(arg) else { return ("", "no button \(arg)") }
        return ("", target.isEnabled == (cmd == "enabled") ? nil : "\(arg) is not \(cmd)")
    case "switch", "switched":
        let (name, value) = uitestPair(arg)
        let on = value == "on"
        let state: () -> Bool?
        let flip: () -> Void
        if let s = views.compactMap({ $0 as? NSSwitch }).first(where: { uitestSame(uitestRowLabel($0), name) }) {
            state = { s.state == .on }; flip = { s.performClick(nil) }
        } else if let b = button(name) {
            state = { b.state == .on }; flip = { b.performClick(nil) }
        } else { return ("", "no switch \(name)") }
        if cmd == "switch", state() != on { flip(); settle() }
        return ("", state() == on ? nil : "\(name) is not \(value)")
    case "choose", "chosen":
        let (name, value) = uitestPair(arg)
        guard let popup = views.compactMap({ $0 as? NSPopUpButton }).first(where: {
            uitestSame(uitestRowLabel($0), name) || uitestSame(uitestName($0), name) || $0.titleOfSelectedItem == name
        }) else { return ("", "no menu \(name)") }
        if cmd == "choose" {
            guard popup.isEnabled else { return ("", "\(name) is disabled") }
            guard popup.item(withTitle: value) != nil else {
                return (popup.itemTitles.joined(separator: " | "), "\(name) has no \(value)")
            }
            popup.selectItem(withTitle: value)
            popup.sendAction(popup.action, to: popup.target)
            settle()
        }
        let now = popup.titleOfSelectedItem ?? ""
        return (now, now == value ? nil : "\(name) is \(now), not \(value)")
    case "type":
        let (name, value) = uitestPair(arg)
        // A date beside its checkbox: `type End of classes = 2026-12-18`.
        if let picker = views.compactMap({ $0 as? NSDatePicker }).first(where: { picker in
            uitestSame(picker.accessibilityLabel() ?? "", name) || picker.superview.map { uitestViews($0) }?.contains { ($0 as? NSButton).map { uitestSame($0.title, name) } == true } == true
        }) {
            guard picker.isEnabled else { return ("", "\(name) is disabled") }
            guard let day = scheduleDay(value) else { return ("", "\(value) is no date") }
            picker.dateValue = day
            picker.sendAction(picker.action, to: picker.target)
            settle()
            return ("", nil)
        }
        guard let field = views.compactMap({ $0 as? NSTextField }).first(where: {
            $0.isEditable && (uitestSame($0.placeholderString ?? "", name) || uitestSame(uitestRowLabel($0), name)
                || uitestSame(uitestName($0), name))
        }) else { return ("", "no field \(name)") }
        guard field.isEnabled else { return ("", "\(name) is disabled") }
        field.stringValue = value
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        field.sendAction(field.action, to: field.target)
        settle()
        return ("", nil)
    case "drop":
        // What dropping a file from Finder does. The row is the smallest drop target that says all of these words.
        let (words, path) = uitestPair(arg)
        let targets = views.compactMap { $0 as? DropView }.filter { target in
            let said = uitestTexts(target).joined(separator: " ")
            return words.components(separatedBy: " · ").allSatisfy { said.localizedCaseInsensitiveContains($0) }
        }
        guard let target = targets.min(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else {
            return ("", "nothing to drop on says \(words)")
        }
        guard FileManager.default.fileExists(atPath: path) else { return ("", "there is no file \(path)") }
        target.onDrop(URL(fileURLWithPath: path))
        settle()
        return ("", nil)
    case "drag-out":
        // What a drag of the file in Hand Over Lectures gives to another app, copied into this folder. The note is their names.
        guard let tile = views.lazy.compactMap({ $0 as? HandOverTile }).first else { return ("", "there is no file to drag") }
        guard tile.ready else { return ("", "the file can't be dragged now") }
        let files = tile.files()
        settle()
        for file in files { try? FileManager.default.copyItem(at: file, to: URL(fileURLWithPath: arg).appendingPathComponent(file.lastPathComponent)) }
        return (files.map(\.lastPathComponent).joined(separator: " | "), nil)
    case "answer":
        uitestAnswer = arg
        return ("", nil)
    case "fill":
        uitestFields.append(uitestPair(arg))
        return ("", nil)
    case "dialog":
        // One about a file comes when that has been read.
        let end = Date().addingTimeInterval(5)
        func said() -> String { uitestDialogs.dropFirst(uitestDialogsBefore).last ?? "" }
        while !said().localizedCaseInsensitiveContains(arg), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        if let left = uitestFields.first { return (said(), "the dialog has no \(left.name) that can be \(left.value)") }
        return (said(), said().localizedCaseInsensitiveContains(arg) ? nil : "no dialog said \(arg)")
    case "sees", "refute":
        // What should not be there is looked for in every window.
        let said = cmd == "sees" ? text() : uitestRoots(window).flatMap { uitestTexts($0, without: sidebar) }.joined(separator: "\n")
        let has = said.localizedCaseInsensitiveContains(arg)
        return (said, has == (cmd == "sees") ? nil : cmd == "sees" ? "nothing says \(arg)" : "\(arg) should not be there")
    case "until":
        // until 5 text: waits up to 5 s for the words, and goes on as soon as they are there.
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let limit = Double(parts[0]) else { return ("", "until needs SECONDS TEXT") }
        let end = Date().addingTimeInterval(limit)
        while !text().localizedCaseInsensitiveContains(parts[1]) {
            if Date() > end { return (text(), "after \(parts[0]) s nothing says \(parts[1])") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            uitestHideOthers(window)
        }
        return ("", nil)
    case "gone":
        // gone 5 text: waits up to 5 s until no window says the words any more.
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let limit = Double(parts[0]) else { return ("", "gone needs SECONDS TEXT") }
        let end = Date().addingTimeInterval(limit)
        func said() -> String { uitestRoots(window).flatMap { uitestTexts($0, without: sidebar) }.joined(separator: "\n") }
        while said().localizedCaseInsensitiveContains(parts[1]) {
            if Date() > end { return (said(), "after \(parts[0]) s something still says \(parts[1])") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            uitestHideOthers(window)
        }
        return ("", nil)
    case "hidden":
        // The promise of uitestStayOutOfTheWay: whoever is using the Mac sees nothing of this and keeps the focus.
        let seen = uitestSeen + NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0 }.map(uitestWindowName)
        let faults = (seen.isEmpty ? [] : ["on the screen: \(seen.joined(separator: ", "))"])
            + (NSApp.isActive ? ["it took the focus"] : []) + (NSApp.activationPolicy() == .regular ? ["it is in the Dock"] : [])
        return (NSApp.windows.filter(\.isVisible).map(\.title).joined(separator: " | "), faults.isEmpty ? nil : faults.joined(separator: "; "))
    case "picture":
        // The window in front. `snapshot` is the page. Both are always light.
        guard let front = uitestRoots(window).first?.window else { return ("", "no window") }
        settle()
        dumpWindowImage(front, out.appendingPathComponent("\(arg.isEmpty ? "front" : arg).png"))
        return ("", nil)
    case "picture-dark":
        guard let front = uitestRoots(window).first?.window else { return ("", "no window") }
        settle()
        dumpWindowImage(front, out.appendingPathComponent("\(arg).png"), dark: true)
        return ("", nil)
    case "rows":
        let all = rows()
        return (all.joined(separator: "\n"), all.count == Int(arg) ? nil : "\(all.count) rows, not \(arg)")
    case "row":
        let all = rows()
        return (all.joined(separator: "\n"), all.contains { $0.localizedCaseInsensitiveContains(arg) } ? nil : "no row says \(arg)")
    case "close":
        // The red button of the window in front. The main window stays: every script needs it.
        guard let front = uitestRoots(window).first?.window, front !== window else { return ("", "no other window is open") }
        front.performClose(nil)
        settle()
        return (uitestWindowName(front), front.isVisible ? "\(uitestWindowName(front)) did not close" : nil)
    case "resize":
        let size = arg.split(separator: "x").compactMap { Double($0) }
        guard size.count == 2 else { return ("", "resize needs WIDTHxHEIGHT") }
        // The window in front: Settings has a size of its own. A window on screen gets no taller than the screen.
        // The note is the size it took.
        let front = uitestRoots(window).first?.window ?? window
        front.setContentSize(NSSize(width: size[0], height: size[1]))
        settle()
        var frame = front.frameRect(forContentRect: NSRect(x: 0, y: 0, width: size[0], height: size[1]))
        if front.isVisible { frame = front.constrainFrameRect(frame, to: front.screen ?? NSScreen.main) }
        let want = uitestSize(front.contentRect(forFrameRect: frame)), got = uitestSize(front.contentView?.bounds ?? .zero)
        return (got, got == want ? nil : "the window is \(got), not \(want)")
    case "appearance":
        // The app's own look, which every window that opens from now on takes over, also from a Mac in dark mode.
        NSApp.appearance = NSAppearance(named: arg == "dark" ? .darkAqua : .aqua)
        for shown in uitestRoots(window) {
            shown.appearance = nil
            shown.window?.appearance = nil
        }
        // Settings may be closed now and still have the light look of an earlier picture.
        uitestSettings(window)?.appearance = nil
        settle()
        return ("", nil)
    case "dump":
        let roots = uitestRoots(window), card = status?.uitestCard
        let windows = roots.map { ["title": $0.window?.title ?? "", "text": uitestTexts($0, without: sidebar + [card].compactMap { $0 }).joined(separator: "\n")] }
        writeJSON(["windows": windows, "sidebar": list(status?.uitestSidebar), "card": uitestTexts(card).joined(separator: "\n"),
                   "reader": views.lazy.compactMap { $0 as? NSTextView }.first?.string ?? "", "rows": rows(), "list": list(table), "found": found(),
                   "readerTop": readerTop(), "marked": marked(), "playing": status?.uitestPlaying() ?? false, "player": status?.uitestPlayerTime() ?? -1,
                   "dialogs": uitestDialogs, "controls": uitestControls(uitestViews(roots.first))],
                  to: out.appendingPathComponent("\(arg.isEmpty ? "dump" : arg).dump.json"))
        return ("", nil)
    case "audit":
        guard let content = uitestRoots(window).first else { return ("", "no window") }
        // Wrapped text settles over a few passes, as it does on screen, and a page may still be filling itself.
        // So the last two passes have to agree.
        var report: [String: Any] = [:]
        for pass in 1...20 {
            uitestViews(content).forEach { $0.needsLayout = true }
            settle()
            let now = uitestAudit(content)
            if pass > 4, NSDictionary(dictionary: now).isEqual(to: report) { break }
            report = now
        }
        writeJSON(report, to: out.appendingPathComponent("\(arg.isEmpty ? "page" : arg).audit.json"))
        return ("", nil)
    default:
        return ("", "unknown step \(cmd)")
    }
}

private func uitestSize(_ rect: NSRect) -> String { "\(Int(rect.width))x\(Int(rect.height))" }

private func uitestControls(_ views: [NSView]) -> [[String: Any]] {
    views.compactMap { view in
        guard let control = view as? NSControl, !(view is NSTextField) || (view as? NSTextField)?.isEditable == true else { return nil }
        return ["kind": String(describing: type(of: view)), "name": uitestName(view), "row": uitestRowLabel(view),
                "enabled": control.isEnabled, "value": (view as? NSPopUpButton)?.titleOfSelectedItem ?? control.stringValue]
    }
}

/// Layout faults a person would notice: text cut off, two things on top of each other, a control past the window's
/// edge, and a button with no words for VoiceOver.
private func uitestAudit(_ content: NSView) -> [String: Any] {
    var cut: [String] = [], shortened: [String] = [], faint: [String] = []
    var outside: [String] = [], overlapping: [String] = [], unnamed: [String] = []
    var placed: [(name: String, frame: NSRect, view: NSView)] = []
    for view in uitestViews(content) {
        let isText = (view as? NSTextField).map { !$0.stringValue.isEmpty } ?? false
        guard isText || view is NSButton || view is NSSwitch else { continue }
        // A control inside a table cell or a button belongs to that control.
        if sequence(first: view.superview, next: { $0?.superview }).contains(where: { $0 is NSButton || $0 is NSTableView }) { continue }
        let frame = view.convert(view.bounds, to: content)
        let name = isText ? (view as! NSTextField).stringValue : uitestName(view)
        let short = String(name.prefix(70))
        if let field = view as? NSTextField, isText, !field.isEditable, let cell = field.cell {
            let need = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: field.maximumNumberOfLines == 1 || !cell.wraps
                                                       ? .greatestFiniteMagnitude : field.bounds.width, height: .greatestFiniteMagnitude))
            let ellipsis = !cell.wraps && [.byTruncatingTail, .byTruncatingMiddle, .byTruncatingHead].contains(field.lineBreakMode)
            if need.width > field.bounds.width + 1.5, ellipsis {
                shortened.append(short)   // ends in "…", which says there is more
            } else if need.width > field.bounds.width + 1.5 || need.height > field.bounds.height + 1.5 {
                cut.append(String(format: "%@ (needs %.0fx%.0f, has %.0fx%.0f)", short, need.width, need.height,
                                  field.bounds.width, field.bounds.height))
            }
        }
        if let field = view as? NSTextField, isText, field.isEnabled {
            let ratio = uitestContrast(field)
            if ratio < 2 { faint.append(String(format: "%@ (contrast %.1f)", short, ratio)) }
        }
        if frame.minX < -1 || frame.maxX > content.bounds.width + 1 { outside.append(short) }
        if !isText, !(view is NSPopUpButton), !(view is NSSwitch), name.isEmpty { unnamed.append(String(describing: type(of: view))) }
        // A label's frame has a margin around its words, and two labels side by side share it. That is not one on top of the other.
        let drawn = view.superview.map { content.convert(view.alignmentRect(forFrame: view.frame), from: $0) } ?? frame
        placed.append((short.isEmpty ? String(describing: type(of: view)) : short, drawn, view))
    }
    for (i, a) in placed.enumerated() {
        for b in placed[(i + 1)...] where !b.view.isDescendant(of: a.view) && !a.view.isDescendant(of: b.view) {
            // A page scrolls under the toolbar; only things on the same page can collide.
            guard a.view.enclosingScrollView === b.view.enclosingScrollView else { continue }
            let both = a.frame.intersection(b.frame)
            if both.width > 3, both.height > 3 { overlapping.append("\(a.name) / \(b.name)") }
        }
    }
    let look = content.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? "dark" : "light"
    return ["cut": cut, "shortened": shortened, "faint": faint, "outside": outside, "overlapping": overlapping, "unnamed": unnamed,
            "checked": placed.count, "look": look, "size": uitestSize(content.bounds), "window": content.window?.title ?? ""]
}

/// Contrast of a label against the window behind it, in the appearance it is drawn in (1 is invisible, 21 black on white).
private func uitestContrast(_ field: NSTextField) -> Double {
    var ratio = 21.0
    field.effectiveAppearance.performAsCurrentDrawingAppearance {
        guard let back = NSColor.windowBackgroundColor.usingColorSpace(.sRGB),
              let front = (field.textColor ?? .labelColor).usingColorSpace(.sRGB) else { return }
        func light(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> Double {
            let c = [r, g, b].map { $0 <= 0.03928 ? Double($0) / 12.92 : pow((Double($0) + 0.055) / 1.055, 2.4) }
            return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
        }
        let a = front.alphaComponent
        func over(_ f: CGFloat, _ b: CGFloat) -> CGFloat { f * a + b * (1 - a) }
        let x = light(over(front.redComponent, back.redComponent), over(front.greenComponent, back.greenComponent),
                      over(front.blueComponent, back.blueComponent))
        let y = light(back.redComponent, back.greenComponent, back.blueComponent)
        ratio = (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    return ratio
}

/// The sound level keeps its bars and moves them. Here next to each bar drawn on its own, in every look, at two scales and through changes of
/// the width, as a resize does it: what differs first, or nil.
private func levelPictures() -> String? {
    func pixels(_ size: NSSize, _ scale: CGFloat, _ look: NSAppearance.Name, _ drawing: () -> Void) -> [UInt8] {
        let w = Int((size.width * scale).rounded(.up)), h = Int(size.height * scale)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = c.data else { return [] }
        c.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        NSAppearance(named: look)?.performAsCurrentDrawingAppearance(drawing)
        return Array(UnsafeRawBufferPointer(start: data, count: w * h * 4))
    }
    let view = LevelView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
    for heard in [0, 90, 300, 700] {
        while view.levels.count < min(heard, 600) { view.add(Float(view.levels.count * 37 % 71) - 66) }
        if heard > 600 { for k in 0..<100 { view.add(Float(k * 29 % 67) - 63) } }
        for look in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            for width in [3, 404, 611.5, 903.3] as [CGFloat] {
                if heard == 0 { view.clear() }
                for scale in [1, 2] as [CGFloat] {
                    view.frame.size.width = width
                    let size = view.bounds.size, count = Int(size.width / LevelView.step)
                    for moved in [false, true] {   // as it is first drawn at this size, and after another bar came
                        if moved { view.add(-30) }
                        let plain = pixels(size, scale, look) {
                            for i in 0..<count {
                                let level = i < view.levels.count ? view.levels[view.levels.count - 1 - i] : 0
                                LevelView.shade(i, of: count, heard: i < view.levels.count).setFill()
                                NSBezierPath(roundedRect: LevelView.place(i, level, in: size), xRadius: LevelView.bar / 2, yRadius: LevelView.bar / 2).fill()
                            }
                        }
                        let kept = pixels(size, scale, look) { view.draw(view.bounds) }
                        guard kept.count == plain.count, !kept.isEmpty else { return "no picture of the sound level" }
                        let off = zip(plain, kept).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        if off > 1 { return "the sound level differs by \(off) of 255 from its bars: \(view.levels.count) bars, \(look.rawValue), \(width) wide, scale \(scale), moved \(moved)" }
                    }
                }
            }
        }
    }
    return nil
}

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
    return true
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
            // stop() clears the recorder first, then converts and moves the file.
            if self.tempURL != nil, !timedOut { return }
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
    ///   expect Record
    /// Each named case writes `<folder>/<id>/steps.json` with its own pass/fail and timings.
    func uitestUI(out: URL, script: URL?, repeats: Int) {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let window = statusWindow()
        window.uitestPrepare()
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
            "expect Latest lectures",
            "snapshot today",
            "page Activity",
            "expect Nothing is processing",
            "find derivative",
            "expect Calculus",
            "class Calculus",
            "expect Limits and continuity",
            "class Physics",
            "expect-not Limits and continuity",
            "class ",
            "page Lectures",
            "expect Calculus",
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
            "expect Record reminder",
            "snapshot recording",
            "page General",
            "expect Factory reset",
            "snapshot general",
            "page Today",
            "snapshot today-end",
        ]
    }

    private func runUItestSteps(_ steps: [String], window: StatusWindow, out: URL) -> [String: Any] {
        var log: [[String: Any]] = []
        var problems: [String] = []
        for (i, raw) in steps.enumerated() {
            let started = CFAbsoluteTimeGetCurrent()
            let parts = raw.split(separator: " ", maxSplits: 1).map(String.init)
            let cmd = parts[0]
            let arg = parts.count > 1 ? parts[1] : ""
            var note = ""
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
                note = window.uitestLectureText()
            case "find":
                window.uitestFind(arg)
                note = window.uitestPageText()
            case "class":
                window.uitestClass(arg)
                note = window.uitestLectureText()
            case "open-lecture":
                window.uitestSelect(.lectures)
                window.uitestOpenLecture(row: Int(arg) ?? 0)
                note = window.uitestLectureText()
            case "seek-word":
                window.uitestSelect(.lectures)
                if let t = window.uitestSeekWord() {
                    let at = window.uitestPlayerTime()
                    note = String(format: "seek %.2f player %.2f", t, at)
                    if abs(at - t) > 0.3 { problems.append("a click on the word at \(t) s left the player at \(at) s") }
                } else { problems.append("no word to click after the first second, or no audio") }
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
            case "mark":
                mark(arg.isEmpty ? "this matters" : arg)
            case "wait":
                let ms = Int(arg) ?? 100
                RunLoop.current.run(until: Date().addingTimeInterval(Double(ms) / 1000))
            case "expect":
                let text = window.uitestPageText()
                if !text.localizedCaseInsensitiveContains(arg) {
                    problems.append("expected \(arg)")
                }
                note = text
            case "expect-not":
                let text = window.uitestPageText()
                if text.localizedCaseInsensitiveContains(arg) { problems.append("did not expect \(arg)") }
                note = text
            case "expect-menu":
                let titles = window.toolbarMenu()
                if !titles.contains(arg) { problems.append("expected \(arg) in the Record menu") }
                note = titles.joined(separator: ", ")
            case "snapshot":
                let stem = arg.isEmpty ? String(format: "step-%02d", i + 1) : arg
                window.uitestSnapshot(image: out.appendingPathComponent("\(stem).png"))
                try? window.uitestPageText().write(to: out.appendingPathComponent("\(stem).txt"),
                                                   atomically: true, encoding: .utf8)
            default:
                problems.append("unknown step \(cmd)")
            }
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            log.append(["step": raw, "ms": ms, "note": String(note.prefix(400))])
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

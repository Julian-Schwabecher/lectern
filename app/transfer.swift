// Transfer assistant: pick a source, drop an export, preview the pairing, import into the Inbox.
// Scanning and pairing live in import_transfer.py so the CLI and the window agree.
import Cocoa

let transferSources: [(id: String, label: String)] = [
    ("auto", "Automatic"),
    ("otter", "Otter.ai"),
    ("descript", "Descript"),
    ("rev", "Rev"),
    ("fireflies", "Fireflies.ai"),
    ("notta", "Notta"),
    ("trint", "Trint"),
    ("sonix", "Sonix"),
    ("happy-scribe", "Happy Scribe"),
    ("temi", "Temi"),
    ("macwhisper", "MacWhisper"),
    ("word", "Microsoft Word"),
    ("onenote", "OneNote"),
    ("teams", "Microsoft Teams"),
    ("zoom", "Zoom"),
    ("meet", "Google Meet"),
    ("recorder", "Google Recorder"),
    ("grain", "Grain"),
    ("tldv", "tl;dv"),
    ("fathom", "Fathom"),
]

func transferSourceLabel(_ id: String) -> String {
    transferSources.first(where: { $0.id == id })?.label ?? id
}

struct TransferLecture {
    var id: String
    var title: String
    var date: String
    var source: String
    var sourceLabel: String
    var audio: String
    var audioPath: String
    var transcript: String
    var transcriptPath: String
    var plannedPath: String  // the transcript that was found for it, before one was picked by hand
    var summary: String
    var summaryPath: String
    var note: String
    var skip: Bool
    var textOnly: Bool
    var audioOnly: Bool
    var picked: Bool { transcriptPath != plannedPath }
}

struct TransferUnmatched {
    var name: String
    var kind: String
    var path: String
    var why: String
}

struct TransferPlan {
    var source: String
    var sourceLabel: String
    var lectures: [TransferLecture]
    var unmatched: [TransferUnmatched]

    /// The transcripts picked for a recording. They are shown there and nowhere else.
    var given: Set<String> { Set(lectures.filter { $0.picked && !$0.transcriptPath.isEmpty }.map { transferFile($0.transcriptPath) }) }

    /// The transcripts that were found for a recording and taken away from it, and no other has.
    var taken: [(name: String, path: String)] {
        let given = given
        return lectures.filter { $0.picked && !$0.plannedPath.isEmpty && !given.contains(transferFile($0.plannedPath)) }
            .map { (URL(fileURLWithPath: $0.plannedPath).lastPathComponent, $0.plannedPath) }
    }

    /// The transcripts a recording can be given: those that fit nowhere, those that would be a lecture without
    /// sound, and those taken away from a recording.
    func choices(for lec: TransferLecture) -> [(name: String, path: String)] {
        var all = unmatched.filter { $0.kind == "transcript" }.map { (name: $0.name, path: $0.path) }
        all += lectures.filter(\.textOnly).map { (name: $0.transcript, path: $0.transcriptPath) }
        let given = given
        return all.filter { !given.contains(transferFile($0.path)) } + taken
    }
}

/// Which file of an export a path means. What is in a zip lies in another temporary folder after each look at it.
func transferFile(_ path: String) -> String {
    guard let folder = path.range(of: #"/lectern-import-\d+-[^/]*/"#, options: .regularExpression) else { return path }
    return String(path[folder.upperBound...])
}

func transferScript() -> URL {
    pipelineDir.appendingPathComponent("transcribe_meetings.py")
}

/// Somebody waits for these runs, so Python keeps its compiled copy of the script, outside the signed app (quick_start.py).
func quickStart(_ script: URL) -> [String] {
    let starter = script.deletingLastPathComponent().appendingPathComponent("quick_start.py")
    guard FileManager.default.fileExists(atPath: starter.path) else { return [script.path] }
    return [starter.path, cachesDir.appendingPathComponent("meeting-transcriber-python").path, script.path]
}

func runTransferPython(_ args: [String], input: Data? = nil) -> (ok: Bool, output: String, error: String) {
    let script = transferScript()
    guard FileManager.default.fileExists(atPath: script.path) else {
        return (false, "", "transcribe_meetings.py is missing (\(script.path))")
    }
    guard let py = pipelinePython() else { return (false, "", noPythonYet) }
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: py)
    p.arguments = quickStart(script) + args
    var e = env
    e["MEETINGS_DIR"] = meetingsDir.path
    e["PATH"] = pipelinePATH()
    e["LECTERN_SUPPORT"] = lecternSupportDir.path
    p.environment = e
    p.standardOutput = out
    p.standardError = err
    let given = input.map { _ in Pipe() }
    if let given { p.standardInput = given }
    do { try p.run() } catch { return (false, "", error.localizedDescription) }
    if let given, let input {
        try? given.fileHandleForWriting.write(contentsOf: input)
        try? given.fileHandleForWriting.close()
    }
    // Both are read before the wait. The plan of a big export is more than a pipe holds (64 KB), and Python
    // cannot finish until someone takes it.
    var errData = Data()
    let errRead = DispatchGroup()
    DispatchQueue.global().async(group: errRead) { errData = err.fileHandleForReading.readDataToEndOfFile() }
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    errRead.wait()
    p.waitUntilExit()
    let output = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if p.terminationStatus != 0 {
        return (false, output, errText.isEmpty ? "import exited \(p.terminationStatus)" : errText)
    }
    return (true, output, errText)
}

func parseTransferPlan(_ raw: String) -> TransferPlan? {
    guard let data = raw.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    let lectures = (obj["lectures"] as? [[String: Any]] ?? []).map { row -> TransferLecture in
        TransferLecture(
            id: row["id"] as? String ?? "",
            title: row["title"] as? String ?? "Lecture",
            date: row["date"] as? String ?? "",
            source: row["source"] as? String ?? "auto",
            sourceLabel: row["source_label"] as? String ?? transferSourceLabel(row["source"] as? String ?? "auto"),
            audio: (row["audio"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "",
            audioPath: row["audio"] as? String ?? "",
            transcript: (row["transcript"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "",
            transcriptPath: row["transcript"] as? String ?? "",
            plannedPath: row["transcript"] as? String ?? "",
            summary: (row["summary"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "",
            summaryPath: row["summary"] as? String ?? "",
            note: row["note"] as? String ?? "",
            skip: row["skip"] as? Bool ?? false,
            textOnly: row["text_only"] as? Bool ?? false,
            audioOnly: row["audio_only"] as? Bool ?? false
        )
    }
    let unmatched = (obj["unmatched"] as? [[String: Any]] ?? []).map { row in
        TransferUnmatched(name: row["name"] as? String ?? "",
                          kind: row["kind"] as? String ?? "other",
                          path: row["path"] as? String ?? "",
                          why: row["why"] as? String ?? "")
    }
    return TransferPlan(
        source: obj["source"] as? String ?? "auto",
        sourceLabel: obj["source_label"] as? String ?? "Automatic",
        lectures: lectures,
        unmatched: unmatched
    )
}

func previewTransfer(paths: [URL], source: String, pairings: URL?) -> (TransferPlan?, String) {
    var args = ["--preview-import", "--from", source]
    if let pairings { args += ["--pairings", pairings.path] }
    args += paths.map(\.path)
    let result = runTransferPython(args)
    if !result.ok { return (nil, result.error.isEmpty ? result.output : result.error) }
    guard let plan = parseTransferPlan(result.output) else {
        return (nil, "The export could not be read.")
    }
    return (plan, "")
}

/// `later`: nobody has chosen the recordings folder yet, so a text without a recording stays in the Inbox too, and becomes a lecture where the answer says.
func importTransfer(paths: [URL], source: String, pairings: URL?, later: Bool = false) -> (report: String, error: String, files: [String]) {
    var args = ["--import-inbox", "--from", source] + (later ? ["--later"] : [])
    if let pairings { args += ["--pairings", pairings.path] }
    args += paths.map(\.path)
    let result = runTransferPython(args)
    if !result.ok { return ("", result.error.isEmpty ? result.output : result.error, []) }
    guard let data = result.output.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return (result.output, "", [])
    }
    let landed = obj["landed"] as? [[String: Any]] ?? []
    let skipped = obj["skipped"] as? [[String: Any]] ?? []
    let failed = obj["failed"] as? [[String: Any]] ?? []
    var lines: [String] = []
    if landed.isEmpty {
        lines.append("Nothing landed in the Inbox.")
    } else {
        lines.append("Imported \(landed.count) lecture\(landed.count == 1 ? "" : "s").")
        for row in landed {
            let title = row["title"] as? String ?? "Lecture"
            if row["text_only"] as? Bool == true {
                lines.append("\(title): imported text, no audio to re-transcribe.")
            } else if (row["transcript"] as? String)?.isEmpty == false {
                lines.append("\(title): copied into the Inbox with its transcript.")
            } else {
                lines.append("\(title): audio copied into the Inbox.")
            }
        }
    }
    for row in failed {
        let title = row["title"] as? String ?? "Lecture"
        let moved = row["moved"] as? Bool == true ? " Its file is in the Failed folder." : ""
        lines.append("Could not import \(title): \(row["why"] as? String ?? "no reason was given").\(moved)")
    }
    for row in skipped {
        let title = row["title"] as? String ?? "File"
        let why = row["why"] as? String ?? "skipped"
        lines.append("Skipped \(title): \(why).")
    }
    return (lines.joined(separator: " "), "", landed.flatMap { $0["files"] as? [String] ?? [] })
}

func writeTransferPairings(_ lectures: [TransferLecture], to url: URL) {
    let rows: [[String: Any]] = lectures.map { lec in
        var row: [String: Any] = ["id": lec.id, "skip": lec.skip, "title": lec.title]
        if lec.picked { row["transcript"] = lec.transcriptPath.isEmpty ? NSNull() : lec.transcriptPath }
        return row
    }
    let data = try? JSONSerialization.data(withJSONObject: ["lectures": rows], options: [.prettyPrinted])
    try? data?.write(to: url)
}
